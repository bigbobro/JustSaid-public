import Foundation

/// 中英以外语言的会议(日语、韩语)同一份音频提交两次后的合并(2026-11-29)。
///
/// 火山单次调用做不到「各语言用各自的文字返回」:不传 language 时中英准、日语出罗马字;
/// 开 `enable_auto_lang` 时日语准,但会丢掉部分中英文(owner 78 分钟中日英会议实测:
/// 中文多丢 13/87 句、英文多丢 13/46 句)。这里以不传 language 的结果为主稿,只在
/// 自动判语种的结果出现假名或谚文的时段换成它的句子,说话人编号统一用主稿的。
public enum MixedLanguageTranscriptMerger {
  /// - Parameters:
  ///   - primary: 不传 language 的结果(中英与说话人分离以它为准)。
  ///   - detected: `enable_auto_lang` 的结果。
  public static func merge(
    primary: [BatchTranscriptSegment],
    detected: [BatchTranscriptSegment]
  ) -> [BatchTranscriptSegment] {
    let replacements = detected.filter { isKanaOrHangulText($0.text) }
    guard !replacements.isEmpty else { return primary }

    // 主稿里被替换掉的句子:中点落在替换句里(火山会吐零时长的罗马字幻觉句),
    // 或一半以上时长被替换句盖住。只比同一声道。
    let kept = primary.filter { segment in
      let midpoint = (segment.t0 + segment.t1) / 2
      if replacements.contains(where: {
        $0.source == segment.source && $0.t0 <= midpoint && midpoint <= $0.t1
      }) {
        return false
      }
      let covered = replacements.reduce(0) { $0 + overlap(segment, $1) }
      return covered < 0.5 * max(segment.t1 - segment.t0, 0.001)
    }

    let speakerMap = speakerMapping(from: detected, to: primary)
    // 和主稿一秒都不重叠的说话人,按出场顺序接在主稿最大编号后面。
    var nextSpeaker = (primary.compactMap { Int($0.speaker) }.max() ?? 0) + 1
    var unmatched: [SpeakerKey: String] = [:]
    let mapped = replacements.map { segment in
      let key = SpeakerKey(source: segment.source, speaker: segment.speaker)
      let speaker: String
      if segment.speaker.isEmpty {
        // 火山没给说话人:保持空,下游按「我/其他人」处理。
        speaker = ""
      } else if let matched = speakerMap[key] {
        speaker = matched
      } else if let assigned = unmatched[key] {
        speaker = assigned
      } else {
        speaker = String(nextSpeaker)
        unmatched[key] = speaker
        nextSpeaker += 1
      }
      return BatchTranscriptSegment(
        t0: segment.t0,
        t1: segment.t1,
        speaker: speaker,
        text: segment.text,
        source: segment.source,
        volumeDB: segment.volumeDB,
        gender: segment.gender
      )
    }

    return (kept + mapped).sorted {
      $0.t0 != $1.t0 ? $0.t0 < $1.t0 : sourceOrder($0.source) < sourceOrder($1.source)
    }
  }

  /// 主稿失败只剩分段结果时,把带段号前缀的说话人按出场顺序重新编成 1、2、3…。
  /// 跨段对不上,宁可多分几个人(用户可合并),不把不同段的同号当成一个人。
  public static func renumberingSpeakers(
    _ segments: [BatchTranscriptSegment]
  ) -> [BatchTranscriptSegment] {
    var numbers: [SpeakerKey: String] = [:]
    return segments.map { segment in
      let key = SpeakerKey(source: segment.source, speaker: segment.speaker)
      let speaker: String
      if segment.speaker.isEmpty {
        speaker = ""
      } else {
        speaker = numbers[key] ?? String(numbers.count + 1)
        numbers[key] = speaker
      }
      return BatchTranscriptSegment(
        t0: segment.t0,
        t1: segment.t1,
        speaker: speaker,
        text: segment.text,
        source: segment.source,
        volumeDB: segment.volumeDB,
        gender: segment.gender
      )
    }
  }

  /// 假名或谚文至少两个、且占可读字符(汉字、拉丁字母、假名、谚文)两成以上。
  /// 只认这两种文字:拉丁字母语种(西语等)与英文分不开,火山在中英段落里偶尔会判成它们。
  static func isKanaOrHangulText(_ text: String) -> Bool {
    var special = 0
    var readable = 0
    for scalar in text.unicodeScalars {
      let value = scalar.value
      if isKanaOrHangul(value) {
        special += 1
        readable += 1
      } else if (0x4E00...0x9FFF).contains(value)
        || (0x41...0x5A).contains(value)
        || (0x61...0x7A).contains(value)
      {
        readable += 1
      }
    }
    return special >= 2 && Double(special) >= 0.2 * Double(readable)
  }

  private static func isKanaOrHangul(_ value: UInt32) -> Bool {
    (0x1100...0x11FF).contains(value)
      || (0x3040...0x30FF).contains(value)
      || (0x3130...0x318F).contains(value)
      || (0x31F0...0x31FF).contains(value)
      || (0xAC00...0xD7AF).contains(value)
  }

  private struct SpeakerKey: Hashable {
    let source: AudioSource?
    let speaker: String
  }

  /// 两次任务各自做说话人分离,编号互不相干。按同声道重叠总时长,把自动判语种结果里的
  /// 每个说话人对到主稿里重叠最多的那个,整场统一,不逐句各对各的。
  private static func speakerMapping(
    from detected: [BatchTranscriptSegment],
    to primary: [BatchTranscriptSegment]
  ) -> [SpeakerKey: String] {
    var totals: [SpeakerKey: [String: TimeInterval]] = [:]
    for segment in detected where !segment.speaker.isEmpty {
      let key = SpeakerKey(source: segment.source, speaker: segment.speaker)
      for candidate in primary where !candidate.speaker.isEmpty {
        let shared = overlap(segment, candidate)
        if shared > 0 {
          totals[key, default: [:]][candidate.speaker, default: 0] += shared
        }
      }
    }
    return totals.compactMapValues { overlaps in
      overlaps.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }
  }

  private static func overlap(
    _ lhs: BatchTranscriptSegment,
    _ rhs: BatchTranscriptSegment
  ) -> TimeInterval {
    guard lhs.source == rhs.source else { return 0 }
    return max(0, min(lhs.t1, rhs.t1) - max(lhs.t0, rhs.t0))
  }

  private static func sourceOrder(_ source: AudioSource?) -> Int {
    switch source {
    case .me: return 0
    case .others: return 1
    case nil: return 2
    }
  }
}

import Foundation

/// 转写里的一段发言,说话人已按「全局映射 + 单段覆盖」结算成最终显示名。
public struct TranscriptSpeechLine: Equatable, Sendable {
  /// 在 `transcript.md` 里的行序(从 0 起),同时是单段覆盖键的一半。
  public let index: Int
  public let timestamp: String
  /// 转写原文里的说话人字段(`我` / `发言人 2` / `其他人（…）`),永远是原始值。
  public let originalSpeaker: String
  /// 结算后的显示名:单段覆盖 > 全局映射 > 原始标签。
  public let speaker: String
  /// 这段有没有单段覆盖。「撤销这段的更正」只对它有意义:只做过全局改名时 speaker 也不等于原始标签。
  public let hasOverride: Bool
  /// 去掉单段覆盖后的显示名(全局映射 > 原始标签),即撤销这段更正后会回到的名字。
  public let speakerWithoutOverride: String
  public let text: String

  public var isMe: Bool { speaker == TranscriptSpeakerNaming.selfSpeakerLabel }

  public var overrideKey: String {
    TranscriptSpeakerNaming.overrideKey(timestamp: timestamp, index: index)
  }
}

/// 详情页要渲染的一行:能解析成发言的走 `speech`,空行与非标准行原样走 `plain`。
public enum TranscriptDisplayRow: Equatable, Sendable {
  case speech(TranscriptSpeechLine)
  case plain(String)
  /// 睡眠暂停的接缝分隔行。只由呈现层按 `sleepPauses` 插入(`SleepPause.insertingSeams`),
  /// 不来自 `transcript.md`,没有行序。
  case sleepPauseSeam(String)
  /// 录音或转写缺口发生处的分隔行(capture-source-exit 票 04 第二轮):和暂停接缝同一种样子、
  /// 同一套插入机制,只由呈现层按 `TranscriptGapNote` 插入,不来自 `transcript.md`,没有行序。
  case captureGapSeam(String)
}

/// 说话人命名的**纯呈现层**改写(F2 + N2)。
///
/// 权威转写 `transcript.md` 落盘内容永不改写——它由母带重生成,是证据。真名只在
/// 会议库详情页的转写呈现(以及由它复制出去的全文)里生效,映射存在
/// `meeting.json.speakerNames` / `speakerOverrides`。发给模型的那一份不套真名
/// (local-voiceprint-naming 票 01,见 `modelOverrideLabels`)。
///
/// 两条路必须分开、不可互相喂食:
/// - **抽标签**永远读原始转写。若从改过名的文本里再抽一次,`发言人 2` 会变成 `张三`,
///   下一次编辑就会往 `meeting.json` 里写一个新键,原键成孤儿、映射再也对不上。
/// - **渲染**才套映射。
public enum TranscriptSpeakerNaming {
  /// 「我」不参与**全局**命名:会后精转只有在供应商没给 speaker 时才按麦克风来源降级到
  /// 这个标签,有 speaker 的麦克风片段会保留为「发言人 N」并允许用户命名。单段覆盖仍能
  /// 修正「我」——不戴耳机或同麦多人时,来源本身不能证明真人身份。
  public static let selfSpeakerLabel = "我"

  /// 单段覆盖的键:时间戳 + 行序。
  ///
  /// 时间戳与行序只定位同一份转写中的行，重新精转可能仍产生相同键。
  /// 版本失效由 MeetingStore.publishTranscript 在替换正文前归档并清空旧覆盖保证。
  public static func overrideKey(timestamp: String, index: Int) -> String {
    "\(timestamp)#\(index)"
  }

  /// 可整体改名的原始标签，按首次出现顺序去重。
  public static func speakerLabels(
    in transcript: String, source: VerifiedTranscriptSource = .uncertain
  ) -> [String] {
    var seen: Set<String> = []
    var ordered: [String] = []
    for line in transcript.components(separatedBy: "\n") {
      guard let range = speakerRange(in: line) else { continue }
      let speaker = String(line[range])
      guard speaker != selfSpeakerLabel, seen.insert(speaker).inserted else { continue }
      ordered.append(speaker)
    }
    return nameableLabels(ordered, source: source)
  }

  /// 有编号的速记稿里，「其他人」是没能归属的散句。云端稿与旧稿仍允许整体命名。
  package static func nameableLabels(_ labels: [String], source: VerifiedTranscriptSource) -> [String] {
    guard source.isLocal,
      labels.contains(where: isNumbered)
    else { return labels }
    return labels.filter { $0 != "其他人" }
  }

  /// 「发言人 N」。
  package static func isNumbered(_ label: String) -> Bool { label.wholeMatch(of: /发言人 [1-9][0-9]*/) != nil }

  /// 不带任何自由文字的会内编号:「我」「其他人」「发言人 N」。「其他人（…）」括号里是服务商给的文字,不算。
  public static func isBareSpeakerLabel(_ value: String) -> Bool {
    value == selfSpeakerLabel || value == "其他人" || speakerNumber(value) != nil
  }

  private static func speakerNumber(_ value: String) -> Int? {
    value.wholeMatch(of: /发言人 ([1-9][0-9]*)/).flatMap { Int($0.1) }
  }

  /// 发给模型的单段更正(local-voiceprint-naming 票 01):值从称呼换成会内编号,返回「覆盖键 → 编号」。
  /// - 值与这份转写里实际出现的某个原始标签完全相同的,原样用那个标签。
  /// - 其余一律给这一段自己的匿名编号「发言人 N」:N 从本场原始标签的最大编号往后、按行序逐段递增,
  ///   跳过已有编号;更正里手填的数字不参与,免得发出去的编号透露手填内容,也不会因此溢出。
  ///   只看格式不算数(「我」「发言人 9」「其他人（…）」这本场没有的,照样匿名);同名不代表同一人,
  ///   所以不按称呼字符串合并不同段,也不把称呼对回某个编号的全局改名。
  /// 只由转写和更正决定,同样的输入总得到同样的编号;不写盘,`transcript.md` 的原始标签与行键不动。
  public static func modelOverrideLabels(
    in transcript: String,
    overrides: [String: String]
  ) -> [String: String] {
    modelOverrideLabels(in: transcript, overrides: overrides, corrections: [:], mine: [])
  }

  /// `mine` 是属于「我」的句子（`LocalSpeakerNames.linesOfMe`），直接写「我」，不占匿名编号。
  static func modelOverrideLabels(
    in transcript: String, overrides: [String: String],
    corrections: [String: LocalSpeakerNames.Correction], mine: Set<String>
  ) -> [String: String] {
    guard !overrides.isEmpty || !corrections.isEmpty || !mine.isEmpty else { return [:] }
    let lines = rows(in: transcript).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    let labels = Set(lines.map(\.originalSpeaker))
    func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    let taken = Set(labels.compactMap(speakerNumber))
    var candidate = taken.max() ?? 0
    func nextNumber() -> Int {
      repeat {
        // 原始标签已到 Int.max 时从 1 找空号,不加溢出。
        candidate = candidate == Int.max ? 1 : candidate + 1
      } while taken.contains(candidate)
      return candidate
    }
    var result: [String: String] = [:]
    for line in lines {
      if mine.contains(line.overrideKey) {
        result[line.overrideKey] = selfSpeakerLabel
        continue
      }
      let value: String
      switch corrections[line.overrideKey] {
      case .cleared: continue
      case .label(let target): value = target
      case .text, .profile:
        // A typed label lookalike is still free text. A profile ID is local only.
        result[line.overrideKey] = "发言人 \(nextNumber())"
        continue
      case nil:
        guard let raw = overrides[line.overrideKey], !trimmed(raw).isEmpty else { continue }
        value = raw
      }
      if labels.contains(value) {
        result[line.overrideKey] = value
      } else {
        result[line.overrideKey] = "发言人 \(nextNumber())"
      }
    }
    return result
  }

  /// 结算后的逐行结构:详情页渲染、筛选与配色都从这里取,不再各自去拆字符串。
  public static func rows(
    in transcript: String,
    names: [String: String] = [:],
    overrides: [String: String] = [:]
  ) -> [TranscriptDisplayRow] {
    transcript.components(separatedBy: "\n").enumerated().map { index, line in
      guard let parsed = parse(line, index: index) else {
        return .plain(line)
      }
      let key = overrideKey(timestamp: parsed.timestamp, index: index)
      return .speech(
        TranscriptSpeechLine(
          index: index,
          timestamp: parsed.timestamp,
          originalSpeaker: parsed.speaker,
          speaker: effectiveSpeaker(
            original: parsed.speaker,
            key: key,
            names: names,
            overrides: overrides
          ),
          hasOverride: !(overrides[key] ?? "").isEmpty,
          speakerWithoutOverride: effectiveSpeaker(
            original: parsed.speaker,
            key: key,
            names: names,
            overrides: [:]
          ),
          text: parsed.text
        )
      )
    }
  }

  /// 这份转写里出现过的**最终显示名**,按首次出场顺序去重(含「我」)。
  /// 配色与筛选都按它建桶:两个原始标签被更正成同一个真名,就该是同一个人。
  public static func displaySpeakers(
    in transcript: String,
    names: [String: String] = [:],
    overrides: [String: String] = [:]
  ) -> [String] {
    var seen: Set<String> = []
    var ordered: [String] = []
    for case .speech(let line) in rows(in: transcript, names: names, overrides: overrides)
    where seen.insert(line.speaker).inserted {
      ordered.append(line.speaker)
    }
    return ordered
  }

  /// 按映射改写转写正文的说话人字段。
  ///
  /// 只替换行首 `[时间戳] 说话人：` 里的那一段,不做全文字符串替换——否则正文里
  /// 提到「发言人 2」的那句话也会被一起改掉。映射里没有的标签原样保留。
  public static func applyingNames(
    _ names: [String: String],
    overrides: [String: String] = [:],
    to transcript: String
  ) -> String {
    guard !names.isEmpty || !overrides.isEmpty else { return transcript }
    return
      rows(in: transcript, names: names, overrides: overrides)
      .map { row in
        switch row {
        case .plain(let line), .sleepPauseSeam(let line), .captureGapSeam(let line):
          return line
        case .speech(let line):
          return "[\(line.timestamp)] \(line.speaker)：\(line.text)"
        }
      }
      .joined(separator: "\n")
  }

  private static func effectiveSpeaker(
    original: String,
    key: String,
    names: [String: String],
    overrides: [String: String]
  ) -> String {
    if let override = overrides[key], !override.isEmpty {
      return override
    }
    guard original != selfSpeakerLabel, let name = names[original], !name.isEmpty else {
      return original
    }
    return name
  }

  private struct ParsedLine {
    let timestamp: String
    let speaker: String
    let text: String
  }

  /// `[00:03:25] 发言人 2：……`;格式不符返回 nil,由调用方按普通文本处理。
  private static func parse(_ line: String, index: Int) -> ParsedLine? {
    guard
      line.hasPrefix("["),
      let close = line.firstIndex(of: "]"),
      let range = speakerRange(in: line)
    else {
      return nil
    }
    let separator = line[range.upperBound...].firstIndex(of: "：")
    guard let separator else { return nil }
    return ParsedLine(
      timestamp: String(line[line.index(after: line.startIndex)..<close]),
      speaker: String(line[range]),
      text: String(line[line.index(after: separator)...])
    )
  }

  /// `[00:03:25] 发言人 2：……` 里 `发言人 2` 所在的区间(已去掉两侧空白);格式不符返回 nil。
  private static func speakerRange(in line: String) -> Range<String.Index>? {
    guard
      line.hasPrefix("["),
      let close = line.firstIndex(of: "]")
    else {
      return nil
    }
    let afterClose = line.index(after: close)
    guard let separator = line[afterClose...].firstIndex(of: "：") else { return nil }
    var start = afterClose
    while start < separator, line[start].isWhitespace {
      start = line.index(after: start)
    }
    var end = separator
    while end > start, line[line.index(before: end)].isWhitespace {
      end = line.index(before: end)
    }
    return start < end ? start..<end : nil
  }
}

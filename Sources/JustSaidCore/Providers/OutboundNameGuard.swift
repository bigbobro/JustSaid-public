import Foundation
import os

/// 出站署名的结构检查(local-voiceprint-naming 票 01 规则 S7,Shaobo e2962)。
///
/// 自动请求在组装时只把会内编号写进说话人字段,署名(全局改名、单段更正里的称呼、自动署名、档案、候选、
/// 声纹)一律不读进请求。唯一的例外:纪要和会后问答里,用户标成「我」的句子写「我」。正文(转写原文、笔记、名册、提问、问答历史、话题、
/// 文字认名建议、往期纪要)照发,不扫描、不因同名拦截或改写。
///
/// 这里只核对结构:请求里每个发言段的说话人字段,必须等于该段按来源算出的应发编号(原始标签,改过人的字
/// 换成的编号,会中「我」、定稿编号或「其他人」)。纪要和会后问答还逐段核对原话,防止边界挪了、漏了字。只查格式或全场编号集合分不出「本段应为 1、却发成了 2」,
/// 所以逐段对照。不通过就抛 `OutboundNameGuardError`(请求未发出,不记账、不重试、不降级重发),
/// 记一条不含正文和署名的诊断。
public enum OutboundSpeakerCheck {
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "outbound-guard")

  /// 组装期记录了每段实际说话人字段区间的转写(会中总结、标记提炼、会中问答)。
  /// 每段在拼进 `text` 的当下把说话人字段的位置记下来,校验时直接按区间从 `text` 取回字段,
  /// 不从成品正文按换行重建段边界——段内换行(含形似 `[提示] 某人：`、`[#1] [00:02] 我：` 的行)照发。
  public struct RenderedTranscript: Sendable, Equatable {
    public enum Line: Sendable {
      case plain(String)
      case speech(prefix: String, speaker: String, suffix: String)
    }

    public let text: String
    /// 按发言段顺序,每个实际保留段的说话人字段在 `text` 里的区间。
    public let speakerRanges: [Range<String.Index>]

    public init(text: String, speakerRanges: [Range<String.Index>] = []) {
      self.text = text
      self.speakerRanges = speakerRanges
    }

    /// 按行(非发言行或发言段)一次拼出 `text`,再按最终字符串的 UTF-8 偏移算出每段说话人字段区间。
    public static func render(_ lines: [Line]) -> RenderedTranscript {
      var text = ""
      var offsets: [Range<Int>] = []
      for (index, line) in lines.enumerated() {
        if index > 0 { text.append("\n") }
        switch line {
        case .plain(let content):
          text.append(content)
        case .speech(let prefix, let speaker, let suffix):
          text.append(prefix)
          let start = text.utf8.count
          text.append(speaker)
          let end = text.utf8.count
          offsets.append(start..<end)
          text.append(suffix)
        }
      }
      let ranges = offsets.map { offset in
        let start = text.utf8.index(text.startIndex, offsetBy: offset.lowerBound)
        let end = text.utf8.index(text.startIndex, offsetBy: offset.upperBound)
        return start..<end
      }
      return RenderedTranscript(text: text, speakerRanges: ranges)
    }

    /// 从 `text` 按记录的区间取回各段说话人字段。区间越界、乱序或未对齐标量边界时返回 nil。
    func speakers() -> [String]? {
      var result: [String] = []
      result.reserveCapacity(speakerRanges.count)
      var cursor = text.startIndex
      for range in speakerRanges {
        guard range.lowerBound >= cursor, range.lowerBound <= range.upperBound,
          range.upperBound <= text.endIndex,
          range.lowerBound.samePosition(in: text.unicodeScalars) != nil,
          range.upperBound.samePosition(in: text.unicodeScalars) != nil
        else { return nil }
        result.append(String(text[range]))
        cursor = range.upperBound
      }
      return result
    }
  }

  /// 逐段对照:段数相同,且每段的说话人字段等于应发编号。
  public static func verify(
    sent: [String],
    expected: [String],
    context: LLMCallDiagnosticContext,
    diagnostics: DiagnosticEventLedger = .shared
  ) throws {
    guard sent != expected else { return }
    try block(context: context, diagnostics: diagnostics)
  }

  /// 组装期已记录说话人字段区间的转写(会中总结、标记提炼、会中问答):请求的用户消息里确实带着这份转写,
  /// 且每个实际保留段记录的说话人字段等于该段应发编号。不从正文按换行重拆段。
  public static func verify(
    transcript sent: RenderedTranscript,
    in request: LLMRequest,
    expected: [String],
    context: LLMCallDiagnosticContext,
    diagnostics: DiagnosticEventLedger = .shared
  ) throws {
    guard request.userPrompt.contains(sent.text), let speakers = sent.speakers() else {
      try block(context: context, diagnostics: diagnostics)
      return
    }
    try verify(sent: speakers, expected: expected, context: context, diagnostics: diagnostics)
  }

  /// 转写格式(`[时间] 说话人：正文`)的那一段:请求的用户消息里确实带着这份转写,且它逐段的说话人字段
  /// 等于应发编号。只看这一段,不看笔记、名册等正文(笔记里写的「[时间] 某人：」不算发言段)。
  public static func verify(
    transcript sent: String,
    in request: LLMRequest,
    expected: [String],
    context: LLMCallDiagnosticContext,
    diagnostics: DiagnosticEventLedger = .shared
  ) throws {
    guard request.userPrompt.contains(sent) else {
      try block(context: context, diagnostics: diagnostics)
      return
    }
    try verify(
      sent: speakers(inTranscript: sent), expected: expected, context: context, diagnostics: diagnostics)
  }

  private static func block(context: LLMCallDiagnosticContext, diagnostics: DiagnosticEventLedger) throws {
    diagnostics.append(
      event: "llm.outboundGuard.blocked", severity: .error, source: "outbound-guard",
      fields: DiagnosticEventFields(
        family: "llm", operation: "outboundGuard", role: context.role, purpose: context.purpose,
        origin: context.origin, meetingHash: context.meetingHash, outcome: "blocked"))
    logger.error(
      "出站闸门拒发:说话人字段与应发编号不符 purpose=\(context.purpose, privacy: .public) origin=\(context.origin, privacy: .public)"
    )
    throw OutboundNameGuardError()
  }

  /// `[时间] 说话人：正文` 格式的转写里,逐个发言行的说话人字段(省略行、暂停接缝、标题行不算)。
  public static func speakers(inTranscript text: String) -> [String] {
    TranscriptSpeakerNaming.rows(in: text).compactMap { row in
      if case .speech(let line) = row { return line.originalSpeaker }
      return nil
    }
  }

  /// 稿子里不归本机昵称管的转写（认名、起名）：按原文行序去掉排除段，说话人写原来的编号。
  static func expectedSpeakers(transcript: String, exclusion: ExclusionPolicy) -> [String] {
    let rows = TranscriptSpeakerNaming.rows(in: transcript)
    return exclusion.filterTranscriptWithLineIndices(transcript).originalLineIndices.compactMap { index in
      guard let index, case .speech(let line) = rows[index] else { return nil }
      return line.originalSpeaker
    }
  }

  /// 应发的一段原话。
  package struct Speech: Equatable, Sendable {
    /// 在原稿第几行。一句里有几个人的，几段同一行。
    let row: Int
    let stamp: String
    let speaker: String
    let text: String
  }

  /// 纪要和会后问答逐段应发的内容。直接从昵称库的原始记录算，不看组装用的 `ModelAttribution`：
  /// 那边标签换了、边界挪了、把谁错当成「我」，和这份一比就不同。
  package static func expectedSpeech(
    _ snapshot: MeetingTranscriptSnapshot, exclusion: ExclusionPolicy
  ) -> [Speech] {
    let transcript = snapshot.transcript ?? "", records = snapshot.speakerRecords
    let kept = Set(exclusion.filterTranscriptWithLineIndices(transcript).originalLineIndices.compactMap(\.self))
    let rows = TranscriptSpeakerNaming.rows(in: transcript).enumerated().compactMap { index, row -> (Int, TranscriptSpeechLine)? in
      if case .speech(let line) = row { return (index, line) }
      return nil
    }
    let labels = Set(rows.map(\.1.originalSpeaker)), me = TranscriptSpeakerNaming.selfSpeakerLabel
    let isMine = { (label: String) in label == me || records.mine.contains(label) }
    var spare = AnonymousNumbers(labels)
    var numbers: [SpeakerRecords.Speaker: String] = [:]
    func label(_ speaker: SpeakerRecords.Speaker) -> String {
      switch speaker {
      case .label(let label): return isMine(label) ? me : label
      case .person(let id):
        let own = records.bound.filter { $0.value == id && labels.contains($0.key) && !isMine($0.key) }.keys
        if own.count == 1 { return own.first! }
      case .once: break
      }
      if let number = numbers[speaker] { return number }
      let number = spare.next()
      numbers[speaker] = number
      return number
    }
    var speech: [Speech] = []
    for (index, line) in rows {
      let bytes = Array(line.text.utf8)
      let parts = records.lines[line.overrideKey] ?? [.init(end: bytes.count, speaker: .label(line.originalSpeaker))]
      var spoken: [(label: String, end: Int)] = []
      // 排除的句子也要走一遍：编号按整份稿子排，排除了谁不影响别人是几号。
      for part in parts {
        let label = label(part.speaker)
        if spoken.last?.label == label { spoken[spoken.count - 1].end = part.end }
        else { spoken.append((label, part.end)) }
      }
      guard kept.contains(index) else { continue }
      var start = 0
      for (label, end) in spoken {
        speech.append(.init(
          row: index, stamp: line.timestamp, speaker: label, text: String(decoding: bytes[start..<end], as: UTF8.self)))
        start = end
      }
    }
    return speech
  }

  /// 纪要的转写（`[时间] 说话人：正文`）：逐段的时间、说话人和原话都和应发的一样。
  package static func verify(
    transcript sent: String, in request: LLMRequest, expected: [Speech], context: LLMCallDiagnosticContext,
    diagnostics: DiagnosticEventLedger = .shared
  ) throws {
    let rows = TranscriptSpeakerNaming.rows(in: sent).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    guard request.userPrompt.contains(sent), rows.count == expected.count,
      zip(rows, expected).allSatisfy({ row, speech in
        same(row.timestamp, speech.stamp) && same(row.originalSpeaker, speech.speaker) && same(row.text, speech.text)
      })
    else { return try block(context: context, diagnostics: diagnostics) }
  }

  /// 会后问答的转写：每段从行首到行尾正好是应发的那一行。
  static func verify(
    transcript sent: RenderedTranscript, in request: LLMRequest, expected: [Speech],
    context: LLMCallDiagnosticContext, diagnostics: DiagnosticEventLedger = .shared
  ) throws {
    let bytes = Array(sent.text.utf8), newline = UInt8(ascii: "\n")
    guard request.userPrompt.contains(sent.text), sent.speakers() != nil, sent.speakerRanges.count == expected.count,
      zip(sent.speakerRanges, expected).allSatisfy({ range, speech in
        guard let time = MeetingQATimeLabel.parse(speech.stamp) else { return false }
        let head = Array("[\(MeetingQATimeLabel.format(time))] ".utf8)
        let line = head + Array("\(speech.speaker)：\(speech.text)".utf8)
        let start = sent.text.utf8.distance(from: sent.text.startIndex, to: range.lowerBound) - head.count
        let end = start + line.count
        return start > 0 && end <= bytes.count && bytes[start - 1] == newline
          && (end == bytes.count || bytes[end] == newline) && bytes[start..<end].elementsEqual(line)
      })
    else { return try block(context: context, diagnostics: diagnostics) }
  }

  /// 逐字节比。`String` 相等会把写法不同的同一个字算成一样。
  private static func same(_ left: String, _ right: String) -> Bool { left.utf8.elementsEqual(right.utf8) }

  /// 从原段和定稿编号独立生成预期值，不信任已拼接的说话人字段。
  public static func liveSpeaker(_ segment: TranscriptSegment, number: Int? = nil) -> String {
    if segment.source == .me { return TranscriptSpeakerNaming.selfSpeakerLabel }
    guard segment.isFinal, let number, (1...8).contains(number) else { return "其他人" }
    return "发言人 \(number)"
  }
}

/// 结构检查不通过。请求没有发出,不产生用量。
public struct OutboundNameGuardError: LocalizedError, LLMRequestNotSentError, Equatable, Sendable {
  /// Shaobo 2026-12-14 e2946 定稿。纪要、问答、会中总结的失败提示都经 `LLMRecoveryAdvice` 显示这一句。
  public static let message = "内容含本机昵称，已停止发送。"

  public init() {}

  public var errorDescription: String? { Self.message }
}

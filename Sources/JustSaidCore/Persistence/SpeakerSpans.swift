import Foundation

/// 原句里单独改过人的一段，存在本机署名库。范围是原句正文的 UTF-8 字节，含起点不含终点。
package struct SpeakerSpan: Codable, Equatable, Sendable {
  package enum Target: Codable, Equatable, Sendable {
    case label(String)
    case text(String)
    /// `name` 是选的时候的名字，名册里查不到这个人时用它。
    case person(UUID, name: String)
  }

  package let start: Int
  package let end: Int
  package private(set) var target: Target
  /// 同一次修改被后来的修改切成几段，编号不变。同名的两次手填靠它分开。
  package let edit: UUID

  package init(_ range: Range<Int>, target: Target, edit: UUID) {
    start = range.lowerBound
    end = range.upperBound
    self.target = target
    self.edit = edit
  }

  mutating func keepPicked(of id: UUID, as name: String) -> Bool {
    guard case .person(id, _) = target else { return false }
    target = .text(name)
    return true
  }

  /// 去掉 `range` 以后剩下的左右两头。
  fileprivate func removing(_ range: Range<Int>) -> [SpeakerSpan] {
    guard start < range.upperBound, range.lowerBound < end else { return [self] }
    var rest: [SpeakerSpan] = []
    if start < range.lowerBound { rest.append(.init(start..<range.lowerBound, target: target, edit: edit)) }
    if range.upperBound < end { rest.append(.init(range.upperBound..<end, target: target, edit: edit)) }
    return rest
  }

  /// 两头都落在完整字符的边上才算数，不取整。
  package static func fits(start: Int, end: Int, in text: String) -> Bool {
    guard 0 <= start, start < end, end <= text.utf8.count else { return false }
    return [start, end].allSatisfy { String.Index(text.utf8.index(text.startIndex, offsetBy: $0), within: text) != nil }
  }

  /// 越界、交叠、乱序或切进字符里的，整句的记录都不用。
  static func areUsable(_ spans: [SpeakerSpan], in text: String) -> Bool {
    spans.allSatisfy { fits(start: $0.start, end: $0.end, in: text) }
      && zip(spans, spans.dropFirst()).allSatisfy { $0.end <= $1.start }
  }
}

/// 一句原话按原文先后分成的几段，和每段算谁说的。各段相接，拼起来就是原句。
public struct LineAttribution: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// 没有手改，跟随原编号。
    case original
    case label(String)
    case text(String)
    case person(UUID, name: String)
    /// 以前采纳声音建议时写在单句上的档案。
    case profile(UUID)
  }

  public enum Source: Hashable, Sendable {
    case original
    /// 整句更正。被切开的左右两段都是它。
    case line
    case span(UUID)
  }

  public struct Part: Equatable, Sendable {
    /// 原句正文的 UTF-8 字节。
    public let range: Range<Int>
    public let target: Target
    public let source: Source
    /// 本机显示名，不发给模型。
    public let name: String

    fileprivate var isSpan: Bool {
      if case .span = source { return true }
      return false
    }
  }

  public let originalLabel: String
  public let lineKey: String
  public let parts: [Part]

  public var isMixed: Bool { parts.contains(where: \.isSpan) }

  /// 说的是谁。同名的两个人、两次手填各是各的。
  public enum Person: Hashable, Sendable {
    case label(String), known(UUID), typed(Source)
  }

  /// 同一个人连着说的字。
  public struct Run: Equatable, Sendable {
    public let person: Person
    public let name: String
    public let target: Target
    public fileprivate(set) var range: Range<Int>

    /// 选的是哪个编号，同名时靠它分。手填的和名册的人没有。
    public var label: String? {
      if case .label(let label) = person { return label }
      return nil
    }
  }

  private func person(_ part: Part) -> Person {
    switch part.target {
    case .original: .label(originalLabel)
    case .label(let label): .label(label)
    case .person(let id, _), .profile(let id): .known(id)
    case .text: .typed(part.source)
    }
  }

  /// 相邻两段确定是同一个人的并成一段。只是同名的不并，名字不一样的也不并。
  private func joined(_ parts: some Sequence<Part>) -> [Run] {
    parts.reduce(into: []) { result, part in
      let person = person(part)
      if let last = result.last, last.range.upperBound == part.range.lowerBound, last.name == part.name, last.person == person {
        result[result.count - 1].range = last.range.lowerBound..<part.range.upperBound
      } else {
        result.append(.init(person: person, name: part.name, target: part.target, range: part.range))
      }
    }
  }

  /// 给人看的分段。
  public var runs: [Run] { joined(parts) }

  /// 整段记在谁名下：没单独改过的字归谁。每个字都改过时是第一部分的人。
  var hostName: String? { (parts.first { !$0.isSpan } ?? parts.first)?.name }

  /// 单独改过几处。连着的几次改给同一个人算一处。
  public var changedPlaces: Int { joined(parts.filter(\.isSpan)).count }
}

extension TranscriptSpeechLine {
  /// 一段连续的原话和说的人。
  public struct Segment: Equatable, Sendable {
    public let speaker: String
    public let text: String
    /// 在 `line.text` 里的 UTF-16 范围，给 AppKit 用。
    public let utf16Range: Range<Int>
  }

  /// 正文里这些 UTF-8 字节。范围来自核对过的更正，两头都在字符边上。
  func text(in range: Range<Int>) -> String {
    let start = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
    return String(text[start..<text.utf8.index(start, offsetBy: range.count)])
  }

  /// 没有局部更正的只有一段。
  public var segments: [Segment] {
    guard let attribution, attribution.isMixed else {
      return [Segment(speaker: speaker, text: text, utf16Range: 0..<text.utf16.count)]
    }
    return attribution.runs.map { part in
      let start = text.utf8.index(text.startIndex, offsetBy: part.range.lowerBound)
      let end = text.utf8.index(text.startIndex, offsetBy: part.range.upperBound)
      return Segment(
        speaker: part.name, text: String(text[start..<end]),
        utf16Range: text.utf16.distance(from: text.startIndex, to: start)..<text.utf16.distance(from: text.startIndex, to: end))
    }
  }

  /// 这句话里有谁，按先后，同名只列一次。
  public var speakers: [String] {
    guard let attribution, attribution.isMixed else { return [speaker] }
    var seen: Set<String> = []
    return attribution.parts.map(\.name).filter { seen.insert($0).inserted }
  }

  /// 这句里有没有他说的字。五万行的稿子会逐行问，没有局部更正的不建数组。
  public func isSpoken(by name: String) -> Bool {
    attribution == nil ? speaker == name : speakers.contains(name)
  }

  /// 整段记在谁名下。
  public var columnSpeaker: String { attribution?.hostName ?? speaker }

  /// 单独改过几处。
  public var changedPlaces: Int { attribution?.changedPlaces ?? 0 }

  /// 几个人连着写成一行时怎么写。
  public var speakerTitle: String { speakers.joined(separator: "、") }

  /// 和 `transcript.md` 一样的写法。几个人说的逐段写，共用原来的时间。
  var rendered: String {
    segments.map { "[\(timestamp)] \($0.speaker)：\($0.text)" }.joined(separator: "\n")
  }
}

/// 这份稿子上用户亲手改过的全部内容。打开编辑时留一份，写入时在锁内比，自动认出来的不算。
package struct SpeakerHandEdits: Equatable, Sendable {
  private let names: [String: String]
  private let pickedLabels: [String: UUID]
  private let selfLabels: Set<String>
  private let notSelfLabels: Set<String>
  private let corrections: [String: LocalSpeakerNames.Correction]
  private let pickedLines: [String: UUID]
  private let spans: [String: [SpeakerSpan]]
  private let legacyNames: [String: String]
  private let legacyOverrides: [String: String]

  init(_ entry: LocalSpeakerNames, _ metadata: MeetingMetadata) {
    names = entry.names
    pickedLabels = entry.pickedLabels
    selfLabels = entry.selfLabels
    notSelfLabels = entry.notSelfLabels
    corrections = entry.corrections
    pickedLines = entry.pickedLines
    spans = entry.spans
    legacyNames = metadata.speakerNames ?? [:]
    legacyOverrides = metadata.speakerOverrides ?? [:]
  }
}

package enum SpeakerSpanEdit: Equatable, Sendable {
  case assign(SpeakerSpan.Target)
  /// 选中的部分改回跟随整句。
  case restore

  package enum Failure: LocalizedError {
    case invalidRange
    case invalidTarget
    /// 这段已存的局部更正对不上原话。
    case unusableSpans

    package var errorDescription: String? {
      switch self {
      case .invalidRange: "选中的文字不完整，请重新选择。"
      case .invalidTarget: "请选择发言人或填写昵称。"
      case .unusableSpans: "这段改过发言人，但记录坏了。"
      }
    }
  }
}

extension LocalSpeakerNames {
  /// 整句改人时换掉这句坏了的局部更正，好的留着。
  mutating func dropUnusableSpans(of line: TranscriptSpeechLine) {
    let key = line.overrideKey
    if let saved = spans[key], !SpeakerSpan.areUsable(saved, in: line.text) { setSpans([], for: key) }
  }

  /// `target` 就是整句现在的人。整句的编号从名册选定了人的，选这个人也算。手填的不比字，同名不当成同一个人。
  private func isWholeLine(_ target: SpeakerSpan.Target, of line: TranscriptSpeechLine, correction: Correction?) -> Bool {
    let label: String
    switch correction {
    case .cleared, nil:
      if let person = automaticPerson(of: line) {
        if case .person(person, _) = target { return true }
        return false
      }
      label = line.originalSpeaker
    case .label(let corrected): label = corrected
    case .profile(let id):
      if case .person(id, _) = target { return true }
      return false
    case .text:
      guard let id = pickedLines[line.overrideKey], case .person(id, _) = target else { return false }
      return true
    }
    return switch target {
    case .label(let picked): picked == label
    case .person(let id, _): pickedLabels[label] == id
    case .text: false
    }
  }

  /// 只换选中的部分。选中整句改人时写成整句更正并清掉局部，点回原来的编号记什么见 `correctionToOriginal`，选中整句恢复时只清局部。
  /// 改回整句的人就是恢复，不留下看不见的局部记录。这句的记录坏了就换掉。`correction` 是整句现在的更正。
  mutating func apply(
    _ edit: SpeakerSpanEdit, to range: Range<Int>, of line: TranscriptSpeechLine, correction: Correction?
  ) throws {
    let text = line.text, key = line.overrideKey
    guard SpeakerSpan.fits(start: range.lowerBound, end: range.upperBound, in: text) else {
      throw SpeakerSpanEdit.Failure.invalidRange
    }
    let start = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
    let end = text.utf8.index(text.startIndex, offsetBy: range.upperBound)
    guard !text[start..<end].allSatisfy(\.isWhitespace) else { throw SpeakerSpanEdit.Failure.invalidRange }

    var edit = edit
    if case .assign(let target) = edit, isWholeLine(target, of: line, correction: correction) { edit = .restore }
    let saved = spans[key] ?? []
    guard range != 0..<text.utf8.count else {
      if case .assign(let target) = edit {
        switch target {
        case .label(line.originalSpeaker): setCorrection(correctionToOriginal(of: line, from: correction), for: key)
        case .label(let label): setCorrection(.label(label), for: key)
        case .text(let name): setCorrection(.text(name), for: key)
        case .person(let id, let name): setCorrection(.text(name), for: key, person: id)
        }
      }
      if spans[key] != nil { setSpans([], for: key) }
      return
    }
    let current = SpeakerSpan.areUsable(saved, in: text) ? saved : []
    // 剩下的只有空白就不留：看起来没改过，却还算几个人说的。
    var next = current.flatMap { $0.removing(range) }.filter {
      !line.text(in: $0.start..<$0.end).allSatisfy(\.isWhitespace)
    }
    if case .assign(let target) = edit { next.append(.init(range, target: target, edit: UUID())) }
    guard next != saved else { return }
    setSpans(next.sorted { $0.start < $1.start }, for: key)
  }

  /// 这句的分段。没有手改的返回 nil，记录对不上原话的抛错。
  func attribution(
    of line: TranscriptSpeechLine, spans: [SpeakerSpan], correction: Correction?, baseName: String,
    nameOf: (SpeakerSpan.Target) -> String
  ) throws -> LineAttribution? {
    guard correction != nil || !spans.isEmpty else { return nil }
    guard SpeakerSpan.areUsable(spans, in: line.text) else { throw SpeakerSpanEdit.Failure.unusableSpans }
    let base: (target: LineAttribution.Target, source: LineAttribution.Source) =
      switch correction {
      case .cleared, nil: (.original, .original)
      case .label(let label): (.label(label), .line)
      case .text(let text): (pickedLines[line.overrideKey].map { .person($0, name: text) } ?? .text(text), .line)
      case .profile(let id): (.profile(id), .line)
      }
    var parts: [LineAttribution.Part] = []
    var cursor = 0
    func fill(to end: Int) {
      guard cursor < end else { return }
      parts.append(.init(range: cursor..<end, target: base.target, source: base.source, name: baseName))
    }
    for span in spans {
      fill(to: span.start)
      let target: LineAttribution.Target =
        switch span.target {
        case .label(let label): .label(label)
        case .text(let text): .text(text)
        case .person(let id, let name): .person(id, name: name)
        }
      parts.append(.init(range: span.start..<span.end, target: target, source: .span(span.edit), name: nameOf(span.target)))
      cursor = span.end
    }
    fill(to: line.text.utf8.count)
    // 只剩空白的一段不单独算谁说的：跟着前一段，句首的跟着后一段。
    let bytes = Array(line.text.utf8)
    func isBlank(_ part: LineAttribution.Part) -> Bool {
      String(decoding: bytes[part.range], as: UTF8.self).allSatisfy(\.isWhitespace)
    }
    var spoken: [LineAttribution.Part] = []
    for part in parts {
      guard let last = spoken.last, isBlank(last) || isBlank(part) else { spoken.append(part); continue }
      let owner = isBlank(last) ? part : last
      spoken[spoken.count - 1] = .init(
        range: last.range.lowerBound..<part.range.upperBound, target: owner.target, source: owner.source, name: owner.name)
    }
    return .init(originalLabel: line.originalSpeaker, lineKey: line.overrideKey, parts: spoken)
  }
}

extension MeetingStore {
  /// 改或恢复一句里选中的几个字。会议、稿子、原句和打开编辑时的手改有一样对不上就不写。
  @discardableResult
  package func editSpeakerSpan(
    _ edit: SpeakerSpanEdit, line key: String, range: Range<Int>, at paths: MeetingPaths, meetingID: UUID,
    expectedTranscriptFingerprint: String, expectedEdits: SpeakerHandEdits
  ) throws -> MeetingMetadata {
    try synchronized {
      let raw = try readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == expectedTranscriptFingerprint
      else { throw MeetingStoreError.transcriptChanged }
      let lines = TranscriptSpeakerNaming.rows(in: raw.transcript ?? "").compactMap { row -> TranscriptSpeechLine? in
        if case .speech(let line) = row { return line }
        return nil
      }
      guard let line = lines.first(where: { $0.overrideKey == key }) else { throw MeetingStoreError.transcriptChanged }
      var edit = edit
      if case .assign(let target) = edit {
        func trimmed(_ name: String) throws -> String {
          let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !name.isEmpty else { throw SpeakerSpanEdit.Failure.invalidTarget }
          return name
        }
        switch target {
        case .label(let label):
          guard lines.contains(where: { $0.originalSpeaker == label }) else { throw SpeakerSpanEdit.Failure.invalidTarget }
        case .text(let name): edit = .assign(.text(try trimmed(name)))
        case .person(let id, let name): edit = .assign(.person(id, name: try trimmed(name)))
        }
      }
      return try updateLocalNames(at: paths, expected: expectedTranscriptFingerprint, meetingID: meetingID) {
        guard SpeakerHandEdits($0, raw.metadata) == expectedEdits else { throw MeetingStoreError.transcriptChanged }
        let whole = $0.correction(
          for: line, legacy: raw.metadata.speakerOverrides ?? [:], labels: Set(lines.map(\.originalSpeaker)))
        try $0.apply(edit, to: range, of: line, correction: whole)
      }
    }
  }
}

import Foundation

/// 本次提问带上的一场历史会议(同客户、同项目)。`index` 是提示词里的编号:M1 是最近的一场。
public struct MeetingQAPastMeeting: Hashable, Sendable {
  public let index: Int
  public let meetingID: UUID
  public let directory: URL
  public let title: String
  public let startedAt: Date

  public init(index: Int, meetingID: UUID, directory: URL, title: String, startedAt: Date) {
    self.index = index
    self.meetingID = meetingID
    self.directory = directory
    self.title = title
    self.startedAt = startedAt
  }
}

/// 回答末尾「来源：」行里的一个标记,已按本次提供的上下文校验过。
public enum MeetingQASource: Hashable, Sendable {
  /// 本场转写里的时刻(会议计时,秒)。
  case thisMeeting(TimeInterval)
  case pastMeeting(MeetingQAPastMeeting)
  /// 会后读 `qa.jsonl` 时找不到的往期会议:会已经删了,或旧行没记是哪场。不能点。
  case missingPastMeeting
  /// 用户自己记的或标记重点提炼的,不是会上原话;不带时刻,哪一条由正文说。
  case notes
  case generalKnowledge
  case web(LLMWebCitation?)

  /// 写进 `qa.jsonl` 的形式,与提示词约定的标记同形。
  public var token: String {
    switch self {
    case .thisMeeting(let seconds):
      return "本场 \(MeetingQATimeLabel.format(seconds))"
    case .pastMeeting(let meeting):
      return "会议 M\(meeting.index)"
    case .missingPastMeeting:
      return "往期会议"
    case .notes:
      return "补充记录"
    case .generalKnowledge:
      return "通用知识"
    case .web:
      return "网上"
    }
  }
}

/// 一轮已经答完的问答,供下一问理解指代和沿用其中明确从网上查到的内容。
public struct MeetingQAExchange: Equatable, Sendable {
  public let question: String
  public let answer: String
  public let hasWebCitations: Bool
  var directImage = false
  /// 回答的来源点到的本场时刻，整秒。
  public let citedTimes: [TimeInterval]
  var pastVersions: Set<String>?

  package init(question: String, answer: MeetingQAAnswer) {
    self.init(
      question: question, answer: answer.body, hasWebCitations: !answer.webCitations.isEmpty,
      citedTimes: answer.sources.compactMap { source in
        if case .thisMeeting(let seconds) = source { seconds } else { nil }
      })
    directImage = answer.image != nil
    pastVersions = answer.pastVersions
  }

  public init(
    question: String, answer: String, hasWebCitations: Bool = false, citedTimes: [TimeInterval] = []
  ) {
    self.question = question
    self.answer = answer
    self.hasWebCitations = hasWebCitations
    self.citedTimes = citedTimes
  }
}

/// 一场会一段问答。「新问题」之后,之前的问答不再随提问发出。
public struct MeetingQASession: Sendable {
  /// 每次提问带上的最近轮数。
  public static let historyWindow = 5

  public private(set) var exchangesSinceReset: [MeetingQAExchange] = []

  public init() {}

  public var recentHistory: [MeetingQAExchange] {
    Array(exchangesSinceReset.suffix(Self.historyWindow))
  }

  public mutating func record(_ exchange: MeetingQAExchange) {
    exchangesSinceReset.append(exchange)
  }

  public mutating func reset() {
    exchangesSinceReset.removeAll()
  }
}

/// 会议计时的显示形式:不到一小时 `mm:ss`,满一小时 `h:mm:ss`。提示词里的转写行与来源标记同一口径。
public enum MeetingQATimeLabel {
  public static func format(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let secs = total % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%02d:%02d", minutes, secs)
  }

  /// 接受 `m:ss`、`mm:ss`、`h:mm:ss`;分、秒超过 59 或不是数字时返回 nil。
  public static func parse(_ text: String) -> TimeInterval? {
    let parts = text.trimmingCharacters(in: .whitespaces).split(
      separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    var values: [Int] = []
    for part in parts {
      guard !part.isEmpty, part.count <= 2, let value = Int(part), value >= 0 else { return nil }
      values.append(value)
    }
    if values.count == 2 {
      guard values[1] < 60 else { return nil }
      return TimeInterval(values[0] * 60 + values[1])
    }
    guard values[1] < 60, values[2] < 60 else { return nil }
    return TimeInterval(values[0] * 3_600 + values[1] * 60 + values[2])
  }
}

extension MeetingPaths {
  /// 会中问答记录(10-09 实验性)。会议包导出按名单挑文件,不在名单里;纪要、笔记、待办都不读它。
  public var meetingQALog: URL { directory.appendingPathComponent("qa.jsonl") }
}

/// `qa.jsonl` 的一行。只追加,不改写。
public struct MeetingQALogEntry: Codable, Equatable, Sendable {
  public static let turnKind = "turn"
  public static let resetKind = "reset"

  public let kind: String
  /// 提问时的会议计时(秒)。
  public let askedAt: TimeInterval?
  /// 「新问题」分隔时的会议计时(秒)。
  public let at: TimeInterval?
  public let question: String?
  public let answer: String?
  public let sources: [String]?
  public let model: String?
  /// nil = 答完;`CloudUsageRecord.failedOutcome` = 没答完。
  public let outcome: String?
  public let web: MeetingQAWebLog?
  /// 来源里的「会议 M1」是哪一场。编号是那一问现排的,离开这一行就没有意义。旧行没有。
  public let pastMeetings: [String: UUID]?
  /// 来源行里有认不出的,或根本没有完整的来源行。旧行没有,会后按「有」处理,只写编号。
  public let hasUnresolvedSources: Bool?
  public let recordedAt: Date
  var image: QAImageReference?
  public var afterMeeting: Bool?
  public var transcriptFingerprint: String?
  public var exclusionFingerprint: String?
  /// 提问时哪几句当「我」发出去，只有指纹。
  public var selfLinesFingerprint: String?
  /// 提问时哪几个字归了谁，只有指纹。以前的没有这个键。
  public var attributionFingerprint: String?
  /// nil 表示旧行无法证明来源，空集合表示确实没带往期。与来源栏里模型引用了哪些会议无关。
  var pastVersions: Set<String>?

  /// `answer` 为 nil = 没答完。
  static func turn(
    askedAt: TimeInterval?, question: String, answer: MeetingQAAnswer?,
    model: String, web: MeetingQAWebLog? = nil, recordedAt: Date = Date()
  ) -> Self {
    let sources = answer?.sources ?? []
    var seenWeb = false
    let tokens = sources.compactMap { source -> String? in
      if case .web = source {
        guard !seenWeb else { return nil }
        seenWeb = true
      }
      return source.token
    }
    var past: [String: UUID] = [:]
    for case .pastMeeting(let meeting) in sources { past["M\(meeting.index)"] = meeting.meetingID }
    return Self(
      kind: turnKind, askedAt: askedAt, at: nil, question: question, answer: answer?.body ?? "",
      sources: tokens, model: model,
      outcome: answer == nil ? CloudUsageRecord.failedOutcome : nil, web: web,
      pastMeetings: past.isEmpty ? nil : past, hasUnresolvedSources: answer?.hasUnresolvedSource,
      recordedAt: recordedAt)
  }

  public static func reset(at: TimeInterval, recordedAt: Date = Date()) -> Self {
    Self(
      kind: resetKind, askedAt: nil, at: at, question: nil, answer: nil, sources: nil, model: nil,
      outcome: nil, web: nil, pastMeetings: nil, hasUnresolvedSources: nil, recordedAt: recordedAt)
  }
}

extension MeetingQALogEntry {
  /// 联网结果以后可能多出这一版不认识的写法。认不出就当没有联网信息,不丢这一问。
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    pastVersions = try? container.decode(Set<String>.self, forKey: .pastVersions)
    image = try? container.decode(QAImageReference.self, forKey: .image)
    afterMeeting = try container.decodeIfPresent(Bool.self, forKey: .afterMeeting)
    exclusionFingerprint = try container.decodeIfPresent(String.self, forKey: .exclusionFingerprint)
    selfLinesFingerprint = try container.decodeIfPresent(String.self, forKey: .selfLinesFingerprint)
    attributionFingerprint = try container.decodeIfPresent(String.self, forKey: .attributionFingerprint)
    transcriptFingerprint = try container.decodeIfPresent(String.self, forKey: .transcriptFingerprint)
    kind = try container.decode(String.self, forKey: .kind)
    askedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .askedAt)
    at = try container.decodeIfPresent(TimeInterval.self, forKey: .at)
    question = try container.decodeIfPresent(String.self, forKey: .question)
    answer = try container.decodeIfPresent(String.self, forKey: .answer)
    sources = try container.decodeIfPresent([String].self, forKey: .sources)
    model = try container.decodeIfPresent(String.self, forKey: .model)
    outcome = try container.decodeIfPresent(String.self, forKey: .outcome)
    web = try? container.decodeIfPresent(MeetingQAWebLog.self, forKey: .web)
    pastMeetings = try container.decodeIfPresent([String: UUID].self, forKey: .pastMeetings)
    hasUnresolvedSources = try container.decodeIfPresent(Bool.self, forKey: .hasUnresolvedSources)
    recordedAt = try container.decode(Date.self, forKey: .recordedAt)
  }
}

public enum MeetingQALog {
  private static let lock = NSLock()

  public static func append(_ entry: MeetingQALogEntry, to paths: MeetingPaths, meetingID: UUID? = nil) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    var line = try encoder.encode(entry)
    line.append(0x0A)
    lock.lock()
    defer { lock.unlock() }
    if let meetingID { try MeetingIdentity.verify(directory: paths.directory, expected: meetingID) }
    let url = paths.meetingQALog
    if !FileManager.default.fileExists(atPath: url.path) {
      try line.write(to: url, options: .atomic)
      return
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: line)
  }

  /// 这场答完的问答,先后和当时屏幕上一样。没答完的和「新问题」不在里面;坏了一行只少那一行。
  /// 没有文件时为空;读不出来、一行都认不出、目录已经是另一场会时抛错。只读,在后台调用。
  package static func read(_ paths: MeetingPaths, meetingID: UUID) throws -> [MeetingQARecord] {
    guard FileManager.default.fileExists(atPath: paths.meetingQALog.path) else { return [] }
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    return try records(in: Data(contentsOf: paths.meetingQALog))
  }

  /// 「会中记录」有没有问答可看;读不出来也算有,页面会写明。
  package static func hasContent(_ paths: MeetingPaths) -> Bool {
    guard FileManager.default.fileExists(atPath: paths.meetingQALog.path) else { return false }
    guard let data = try? Data(contentsOf: paths.meetingQALog) else { return true }
    // 会议库每次扫盘都问,找到第一问能看的就停。
    let decoder = decoder()
    let lines = data.split(separator: 0x0A)
    var isReadable = lines.isEmpty
    for (index, line) in lines.enumerated() {
      guard let entry = try? decoder.decode(MeetingQALogEntry.self, from: line) else { continue }
      if MeetingQARecord(id: index, entry) != nil { return true }
      isReadable = true
    }
    return !isReadable
  }

  static func history(
    _ paths: MeetingPaths, fingerprint: String, exclusionFingerprint: String, selfLinesFingerprint: String,
    attribution: ModelAttribution, pastVersions: Set<String>
  ) throws -> [MeetingQAExchange] {
    guard FileManager.default.fileExists(atPath: paths.meetingQALog.path) else { return [] }
    let decoder = decoder()
    let lines = try Data(contentsOf: paths.meetingQALog).split(separator: 0x0A)
    var recent: [MeetingQAExchange] = []
    for line in lines.reversed() {
      guard let entry = try? decoder.decode(MeetingQALogEntry.self, from: line),
        entry.kind != MeetingQALogEntry.resetKind, entry.transcriptFingerprint == fingerprint else { break }
      // 排除、「我」或发言人变化时略过这一轮，继续找撤销后重新匹配的历史。旧记录缺指纹，只供回看。
      guard entry.exclusionFingerprint == exclusionFingerprint,
        entry.selfLinesFingerprint == selfLinesFingerprint,
        attribution.continues(entry.attributionFingerprint),
        entry.pastVersions?.isSubset(of: pastVersions) == true,
        let record = MeetingQARecord(id: 0, entry), let answer = entry.answer else { continue }
      var exchange = MeetingQAExchange(
        question: record.question, answer: answer, hasWebCitations: entry.web?.citations.isEmpty == false)
      exchange.directImage = entry.image != nil
      recent.append(exchange)
      if recent.count == MeetingQASession.historyWindow { break }
    }
    return recent.reversed()
  }

  private static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }

  private static func records(in data: Data) throws -> [MeetingQARecord] {
    let decoder = decoder()
    let lines = data.split(separator: 0x0A)
    let entries = lines.map { try? decoder.decode(MeetingQALogEntry.self, from: $0) }
    guard lines.isEmpty || entries.contains(where: { $0 != nil }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    // 重试答完的那一行记在后面,提问时刻还是原来的;同一时刻按写入先后。
    return entries.enumerated()
      .compactMap { index, entry in entry.flatMap { MeetingQARecord(id: index, $0) } }
      .sorted {
        if $0.afterMeeting != $1.afterMeeting { return $1.afterMeeting }
        if $0.afterMeeting { return $0.id < $1.id }
        return ($0.askedAt, $0.id) < ($1.askedAt, $1.id)
      }
  }
}

/// 会后读回的一问一答。
package struct MeetingQARecord: Identifiable, Equatable, Sendable {
  /// 在文件里的第几行。
  package let id: Int
  package let askedAt: TimeInterval
  package let question: String
  /// 联网降级过的,原因照会中写出来。
  package let webOutcome: MeetingQAWebOutcome?
  private let entry: MeetingQALogEntry
  package var afterMeeting: Bool { entry.afterMeeting == true }
  package var recordedAt: Date { entry.recordedAt }
  package var referenceKey: String? {
    entry.transcriptFingerprint.map {
      MeetingTranscriptSnapshot.referenceKey($0, attribution: entry.attributionFingerprint)
    }
  }

  init?(id: Int, _ entry: MeetingQALogEntry) {
    guard entry.kind == MeetingQALogEntry.turnKind, entry.outcome == nil,
      entry.askedAt != nil || entry.afterMeeting == true, let question = entry.question, entry.answer != nil
    else { return nil }
    self.id = id
    self.askedAt = entry.askedAt ?? 0
    self.question = question
    webOutcome = entry.web?.outcome
    self.entry = entry
  }

  /// 往期会议的名字和目录不存盘,每次按 ID 现查;查不到就只写「往期会议」。
  /// 角标位置没有存,正文不画角标,网页来源也就不带编号。
  package func answer(pastMeeting: (UUID) -> MeetingQAPastMeeting?) -> MeetingQAAnswer {
    var sources: [MeetingQASource] = []
    var unresolved = entry.hasUnresolvedSources ?? true
    for token in entry.sources ?? [] {
      let found: [MeetingQASource]
      if token == MeetingQASource.notes.token {
        found = [.notes]
      } else if token == MeetingQASource.generalKnowledge.token {
        found = [.generalKnowledge]
      } else if token == MeetingQASource.web(nil).token {
        found = MeetingQAAnswerParser.storedWebSources(
          (entry.web?.citations ?? []).map { LLMWebCitation(title: $0.title, url: $0.url) })
      } else if let seconds = token.wholeMatch(of: /本场 (.+)/).flatMap({ MeetingQATimeLabel.parse(String($0.1)) }) {
        found = [.thisMeeting(seconds)]
      } else if let index = token.wholeMatch(of: /会议 (M[0-9]+)/).map({ String($0.1) }) {
        found = [entry.pastMeetings?[index].flatMap(pastMeeting).map { .pastMeeting($0) } ?? .missingPastMeeting]
      } else {
        found = []
        unresolved = true
      }
      for source in found where !sources.contains(source) { sources.append(source) }
    }
    var answer = MeetingQAAnswer(
      body: entry.answer ?? "", sources: sources, hasUnresolvedSource: unresolved)
    answer.image = entry.image
    return answer
  }
}

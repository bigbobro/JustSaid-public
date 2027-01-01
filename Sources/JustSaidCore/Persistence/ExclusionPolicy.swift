import Foundation

/// 一段不进入总结与纪要的会议时间。时间轴与转写里的 `[HH:MM:SS]` 同轴。
public struct ExcludedRange: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public var start: TimeInterval
  /// nil 表示会中仍未封口；执行过滤时按开区间处理到正无穷。
  public var end: TimeInterval?
  /// nil 保留时间语义；非 nil 时转写只匹配原文行键（时间戳 + 行序）。
  public var transcriptLineKeys: [String]?
  public var reason: String?
  public var origin: String
  public let createdAt: Date
  /// 右键整块排除一个话题，或排除一条要点时才有。有它时按 `topic.chat` 逐段判，`start`/`end` 只是首尾，留给不认识它的旧版。
  public var topic: ExcludedTopic?

  public init(
    id: UUID = UUID(),
    start: TimeInterval,
    end: TimeInterval? = nil,
    reason: String? = nil,
    origin: String,
    createdAt: Date = Date(),
    transcriptLineKeys: [String]? = nil,
    topic: ExcludedTopic? = nil
  ) {
    self.id = id
    self.start = start
    self.end = end
    self.reason = reason
    self.origin = origin
    self.createdAt = createdAt
    self.transcriptLineKeys = transcriptLineKeys
    self.topic = topic
  }

  /// 只有整秒的时刻（转写 `[HH:MM:SS]`、替你记、标记重点）按这个范围比。
  /// 右键标的从某一句起，那一句写进转写时去掉了小数，起点也要去掉，不然它自己留在外面。
  /// 按开关标的不去，免得误伤按下时正在说的那句。
  package var wholeSecondBounds: [ClosedRange<TimeInterval>] {
    if let topic {
      return topic.chat.reduce(into: []) { result, span in
        // 整秒是一格一格的，前一段到 39、后一段从 40 起就是连着的。
        guard let last = result.last, span.wholeSeconds.lowerBound <= last.upperBound + 1 else {
          result.append(span.wholeSeconds)
          return
        }
        result[result.count - 1] = last.lowerBound...max(last.upperBound, span.wholeSeconds.upperBound)
      }
    }
    guard origin == "liveRetro" || origin == "bulletMark" else { return exactBounds }
    return exactBounds.map { $0.lowerBound.rounded(.down)...$0.upperBound }
  }

  package var exactBounds: [ClosedRange<TimeInterval>] {
    if let topic { return topic.chat.map(\.exact) }
    guard start.isFinite else { return [] }
    let lower = max(0, start)
    guard let end else { return [lower...(.infinity)] }
    // 整段落在会前(end < 0)的区间不产生排除;钳成 0...0 会误删 t=0 的首行。
    guard end.isFinite, end >= 0 else { return [] }
    return [lower...max(lower, end)]
  }
}

/// 右键「这个话题是闲聊，整块排除」记下的那一个话题，或「这段是闲聊，排除」记下的那一条。
/// 用户点的是它，结果就只该少它。规则见 `docs/specs/core/exclusion-ranges-contract.md`「右键排除一个话题或一条」。
public struct ExcludedTopic: Codable, Equatable, Sendable {
  /// 一段原话：从开口到说完，不含说完的那一刻，那可能就是下一句的开口。
  public struct Span: Codable, Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    package init(start: TimeInterval, end: TimeInterval) {
      self.start = start
      self.end = end
    }

    fileprivate var exact: ClosedRange<TimeInterval> { start...max(start, end.nextDown) }
    /// 开口的那一秒算，说完的那一秒不算：整秒的转写里，那一秒写的是下一句。
    package var wholeSeconds: ClosedRange<TimeInterval> {
      let first = start.rounded(.down)
      return first...max(first, end.rounded(.down) - 1)
    }
  }

  /// 点的是哪个话题。同一个话题以后又写了新内容，新内容照常显示。
  public let id: UUID
  /// 只排除话题里的一条时，是那一条。nil 是整个话题。
  public let itemID: UUID?
  /// 点的那一刻的话题名，只给本机的撤回菜单写。
  public let title: String?
  /// 只归它的原话，算闲聊。都和别的内容共用时是空的。
  public let chat: [Span]
  /// 点的那一刻归它的全部原话，含共用的。照这几句再写一遍的不算新内容。
  public let quotes: [Span]

  /// 整个话题。`others` 是这时还显示着的别的话题，`organizedThrough` 是会中整理到哪，`current` 是已有的排除。
  /// 没有来源、时间标签也读不出时返回 nil。
  public init?(
    _ topic: SummaryTopic, others: [SummaryTopic], segments: [TranscriptSegment],
    organizedThrough: TimeInterval? = nil, current: ExclusionPolicy = .none
  ) {
    let spoken = Spoken(segments)
    let owners = ([topic] + others).map { TopicClaim($0, in: spoken) }
    guard owners[0].range != nil || !owners[0].cited.isEmpty else { return nil }
    var lines = Set(spoken.starts).union(owners[0].cited)
    // 旧话题没有来源，时间段里一句转写也对不上：退回时间段本身。
    var fallbackEnd: TimeInterval?
    if let range = owners[0].range, owners[0].cited.isEmpty, !lines.contains(where: owners[0].contains) {
      lines.insert(range.lowerBound)
      fallbackEnd = range.upperBound
    }
    func claims(_ line: TimeInterval) -> [Int] {
      let citing = owners.indices.filter { owners[$0].cited.contains(line) }
      guard citing.isEmpty else { return citing }
      // 没人引用的：还没整理到的、已经排除的不归谁。
      if let organizedThrough, line >= organizedThrough { return [] }
      guard !current.isExcluded(time: line) else { return [] }
      let around = owners.indices.filter { owners[$0].contains(line) }
      guard around.count > 1 else { return around }
      // 缺口卡那段没整理上，只归缺口卡。
      if let gap = around.first(where: { owners[$0].isGap }) { return [gap] }
      // 时间段最窄的；一样窄，开始更晚的；两头都一样，就是共用。
      let narrowest = around.min { owners[$0].isInside(owners[$1]) }.map { inner in
        around.filter { owners[$0].range == owners[inner].range }
      } ?? []
      // 先跟前面最近一句被引用的走，只要还在那个话题的时间段里。那句之后又开始了一段更窄的，是换了话题，归更窄的。
      guard let last = owners.compactMap({ $0.cited.filter { $0 < line }.max() }).max() else { return narrowest }
      let following = around.filter { owners[$0].cited.contains(last) }
      let hasMovedOn = around.contains { other in
        !following.contains(other) && (owners[other].range?.lowerBound ?? 0) >= last.rounded(.down)
          && following.allSatisfy { owners[other].isInside(owners[$0]) }
      }
      return following.isEmpty || hasMovedOn ? narrowest : following
    }
    let claimed = Dictionary(uniqueKeysWithValues: lines.map { ($0, claims($0)) })
    self.init(
      topic, itemID: nil, own: lines.filter { claimed[$0]?.contains(0) == true },
      alone: lines.filter { claimed[$0] == [0] },
      citedElsewhere: owners.dropFirst().reduce(into: []) { $0.formUnion($1.cited) },
      spoken: spoken, fallbackEnd: fallbackEnd)
  }

  /// 只排除一条：只看它引用的原话，没人引用的不动。`topics` 是这时还显示着的全部话题，同一个话题里的别的条目也算别的内容。
  public init?(item: UUID, in topics: [SummaryTopic], segments: [TranscriptSegment]) {
    guard let topic = topics.first(where: { $0.currentBlocks.contains { $0.id == item } }),
      let block = topic.currentBlocks.first(where: { $0.id == item })
    else { return nil }
    let spoken = Spoken(segments)
    let own = spoken.starts(citedBy: Citations(block))
    guard !own.isEmpty else { return nil }
    let elsewhere = spoken.starts(citedBy: Citations(topics, except: item))
    self.init(
      topic, itemID: item, own: own, alone: own.subtracting(elsewhere), citedElsewhere: elsewhere, spoken: spoken,
      fallbackEnd: nil)
  }

  private init(
    _ topic: SummaryTopic, itemID: UUID?, own: Set<TimeInterval>, alone: Set<TimeInterval>,
    citedElsewhere: Set<TimeInterval>, spoken: Spoken, fallbackEnd: TimeInterval?
  ) {
    // 转写只写整秒，同一秒开口的分不开，会中和会后要判成同一批：和别处引用的同一秒，留下；没人引用的和闲聊同一秒，跟着走。
    let keptSeconds = Set(citedElsewhere.map { $0.rounded(.down) })
    let mine = alone.filter { !keptSeconds.contains($0.rounded(.down)) }
    let chatSeconds = Set(mine.map { $0.rounded(.down) })
    let lines = Set(spoken.starts).union(mine)
    let isChat = { (line: TimeInterval) in mine.contains(line) || chatSeconds.contains(line.rounded(.down)) }
    let kept = lines.filter { !isChat($0) }.sorted()

    var chat: [Span] = []
    var run: (start: TimeInterval, end: TimeInterval)?
    // 挨着的闲聊并成一段，中间的停顿也算。另一路同时在说、要留下的那句从中挖出来。
    func close() {
      guard let ended = run else { return }
      run = nil
      var from = ended.start
      for other in kept where other > ended.start && other < ended.end && other >= from {
        if other.rounded(.down) > from.rounded(.down) { chat.append(Span(start: from, end: other)) }
        from = min(ended.end, max(other.rounded(.down) + 1, (spoken.end(of: other) ?? other).rounded(.up)))
      }
      if from < ended.end || from == ended.start { chat.append(Span(start: from, end: ended.end)) }
    }
    for line in lines.sorted() {
      guard isChat(line) else { close(); continue }
      let end = spoken.end(of: line) ?? max(line, fallbackEnd ?? line)
      run = (run?.start ?? line, max(run?.end ?? end, end))
    }
    close()
    id = topic.id
    self.itemID = itemID
    title = topic.title
    self.chat = chat
    quotes = own.sorted().map { Span(start: $0, end: max($0, spoken.end(of: $0) ?? fallbackEnd ?? $0)) }
  }

  /// 引用了它当时的任一句原话。
  fileprivate func covers(_ citations: Citations) -> Bool {
    quotes.contains { citations.times.contains($0.start) || citations.seconds.contains($0.start.rounded(.down)) }
  }

  package func covers(second time: TimeInterval) -> Bool {
    let second = time.rounded(.down)
    return quotes.contains { $0.wholeSeconds.contains(second) }
  }
}

/// 这场会的定稿原话，按开口时间。
private struct Spoken {
  let starts: [TimeInterval]
  private let ends: [TimeInterval: TimeInterval]

  init(_ segments: [TranscriptSegment]) {
    let final = segments.filter { $0.isFinal && $0.t0.isFinite && $0.t1.isFinite && $0.t0 >= 0 }
    var ends: [TimeInterval: TimeInterval] = [:]
    // 同一路里下一句已经开口，这一句就到那里为止。
    for lines in Dictionary(grouping: final, by: \.source).values {
      let sorted = lines.sorted { $0.t0 < $1.t0 }
      for (index, line) in sorted.enumerated() {
        let next = sorted[(index + 1)...].first { $0.t0 > line.t0 }?.t0
        ends[line.t0] = max(ends[line.t0] ?? line.t0, min(line.t1, next ?? line.t1))
      }
    }
    self.ends = ends
    starts = ends.keys.sorted()
  }

  func end(of start: TimeInterval) -> TimeInterval? { ends[start] }

  /// 条目按精确时间对；只有整秒的，对上那一秒里开口的。
  func starts(citedBy citations: Citations) -> Set<TimeInterval> {
    citations.times.union(starts.filter { citations.seconds.contains($0.rounded(.down)) })
  }
}

/// 一个话题在原话里占着什么：引用了哪几句，时间段从哪到哪。
private struct TopicClaim {
  let cited: Set<TimeInterval>
  /// 标签上的整秒。终点那一秒多半是下一个话题开口，不算。
  let range: ClosedRange<TimeInterval>?
  /// 整理失败留下的缺口卡。
  let isGap: Bool

  init(_ topic: SummaryTopic, in spoken: Spoken) {
    cited = spoken.starts(citedBy: Citations([topic]))
    range = ExclusionPolicy.topicRange(topic.timeRangeLabel)
    isGap = topic.title == LiveSummaryFeed.slowGapTopicTitle
  }

  /// 时间段比另一个窄；一样窄时，开始得更晚。
  func isInside(_ other: TopicClaim) -> Bool {
    guard let range, let outer = other.range else { return range != nil }
    let (width, outerWidth) = (range.upperBound - range.lowerBound, outer.upperBound - outer.lowerBound)
    return width != outerWidth ? width < outerWidth : range.lowerBound > outer.lowerBound
  }

  func contains(_ line: TimeInterval) -> Bool {
    guard let range else { return false }
    let second = line.rounded(.down)
    return second >= range.lowerBound && second < max(range.upperBound, range.lowerBound + 1)
  }
}

/// 一批内容引用了哪些原话：条目记着精确时间，图的节点和边、改口和分歧只有整秒。
private struct Citations {
  private(set) var times: Set<TimeInterval> = []
  private(set) var seconds: Set<TimeInterval> = []
  var isEmpty: Bool { times.isEmpty && seconds.isEmpty }

  init(_ item: SummaryBlock) { add(item) }

  init(_ topics: [SummaryTopic], except item: UUID? = nil) {
    for topic in topics {
      topic.currentBlocks.filter { $0.id != item }.forEach { add($0) }
      let anchors = topic.revisions.map(\.revisedAt)
        + topic.disagreements.flatMap { [$0.resolvedAt] + $0.positions.map(\.anchor) }
      seconds.formUnion(anchors.compactMap { $0?.seconds })
    }
  }

  private mutating func add(_ item: SummaryBlock) {
    if let source = item.source {
      times.formUnion(source.lines.isEmpty ? [source.transcriptAnchor] : source.lines.map(\.timestamp))
    }
    seconds.formUnion(item.visualization?.flowSourceStarts.map { $0.rounded(.down) } ?? [])
  }
}

/// `meeting.json` 排除记录的纯值投影。执行入口共用这一份确定性判定。
public struct ExclusionPolicy: Equatable, Sendable {
  public static let none = ExclusionPolicy()

  public let normalizedRanges: [ClosedRange<TimeInterval>]
  /// 见 `ExcludedRange.wholeSecondBounds`。
  private let wholeSecondRanges: [ClosedRange<TimeInterval>]
  /// 会后选段记的两头都是整秒，说的是这些秒里开头的句子。
  private let selectedSeconds: [ClosedRange<TimeInterval>]
  private let transcriptTimeRanges: [ClosedRange<TimeInterval>]
  private let transcriptLineKeys: Set<String>
  private let excludedSpeakerLabels: Set<String>
  private let excludedTopics: [ExcludedTopic]

  public init(
    excludedRanges: [ExcludedRange] = [],
    excludedSpeakers: [String] = []
  ) {
    normalizedRanges = Self.merged(excludedRanges.flatMap(\.exactBounds))
    wholeSecondRanges = Self.merged(excludedRanges.flatMap(\.wholeSecondBounds))
    selectedSeconds = Self.merged(
      excludedRanges.filter { $0.origin == "postSelect" }.flatMap(\.exactBounds))
    transcriptTimeRanges = Self.merged(
      excludedRanges.filter { $0.transcriptLineKeys == nil }.flatMap(\.wholeSecondBounds))
    excludedTopics = excludedRanges.compactMap(\.topic)
    transcriptLineKeys = Set(excludedRanges.flatMap { $0.transcriptLineKeys ?? [] })
    excludedSpeakerLabels = Set(
      excludedSpeakers.compactMap { label in
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
      }
    )
  }

  public init(metadata: MeetingMetadata) {
    self.init(
      excludedRanges: metadata.excludedRanges ?? [],
      excludedSpeakers: metadata.excludedSpeakers ?? []
    )
  }

  /// 有没有要藏的内容。话题引用的原话都和别的话题共用时，没有一段时间被排除，话题照样要藏。
  public var hidesContent: Bool { !normalizedRanges.isEmpty || !excludedTopics.isEmpty }

  public func isExcluded(time: TimeInterval) -> Bool {
    guard time.isFinite else { return false }
    return normalizedRanges.contains { $0.contains(time) }
  }

  /// 只有整秒的时刻。调用方不用先取整。
  public func isExcluded(second time: TimeInterval) -> Bool {
    guard time.isFinite else { return false }
    let second = time.rounded(.down)
    return wholeSecondRanges.contains { $0.contains(second) }
  }

  private func isExcluded(anchor: TranscriptAnchor?) -> Bool {
    anchor?.seconds.map(isExcluded(second:)) ?? false
  }

  /// 条目引用的原话时间，精确到小数。会后选段只有整秒，先取整再比。
  func isExcluded(quoted time: TimeInterval) -> Bool {
    isExcluded(time: time) || selectedSeconds.contains { $0.contains(time.rounded(.down)) }
  }

  /// 有没有整人排除。整轨录音没法按人裁，回听据此收窄到单句。
  public var excludesSpeakers: Bool { !excludedSpeakerLabels.isEmpty }

  /// 这场会有没有任何排除。`hidesContent` 不含整个排除的人。
  package var hasExclusions: Bool { hidesContent || excludesSpeakers || !transcriptLineKeys.isEmpty }

  /// 会中转写的一句，从开口到说完只要碰到任何一段排除就算。会后选段只记整秒，所以按整秒比，两头都算。
  /// 小数时间另比一次，右键排除的话题说完的那一秒不会漏。
  package func overlaps(from start: TimeInterval, to end: TimeInterval) -> Bool {
    // 时间坏了就没法证明它在外面。
    guard start.isFinite, end.isFinite else { return hidesContent }
    let end = max(start, end)
    let seconds = start.rounded(.down)...end.rounded(.down)
    return normalizedRanges.contains { $0.overlaps(start...end) }
      || wholeSecondRanges.contains { ($0.lowerBound.rounded(.down)...$0.upperBound.rounded(.down)).overlaps(seconds) }
  }

  public func isExcluded(speakerLabel: String) -> Bool {
    excludedSpeakerLabels.contains(
      speakerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  /// 这段发言会不会被转写出口删掉：时间段（无行键的记录）、行键或整人排除，与 `filterTranscript` 同一判据。
  public func isExcluded(line: TranscriptSpeechLine) -> Bool {
    let excludedByTime =
      TranscriptAnchor(timecode: line.timestamp).seconds.map { time in
        transcriptTimeRanges.contains { $0.contains(time) }
      } ?? false
    return excludedByTime || transcriptLineKeys.contains(line.overrideKey)
      || isExcluded(speakerLabel: line.originalSpeaker)
  }

  /// 被排除的是哪几句，取成一个指纹：同样这几句，不管是按段、按句还是按人排除的，指纹都一样，撤销后回到原值。
  /// 不能改用过滤后的全文算：以后换了过滤的写法，所有旧纪要会一起被当成改过排除。
  package func excludedLinesFingerprint(in transcript: String) -> String {
    let keys = TranscriptSpeakerNaming.rows(in: transcript).compactMap { row -> String? in
      guard case .speech(let line) = row, isExcluded(line: line) else { return nil }
      return line.overrideKey
    }
    return MinutesFingerprint.hex(of: Data(keys.sorted().joined(separator: "\n").utf8))
  }

  /// 哪几句当「我」发出去。排除的句子没有发，不算。只有几个字是「我」的，带上从哪到哪。
  func selfLines(in snapshot: MeetingTranscriptSnapshot) -> [String] {
    let me = TranscriptSpeakerNaming.selfSpeakerLabel
    return TranscriptSpeakerNaming.rows(in: snapshot.transcript ?? "").flatMap { row -> [String] in
      guard case .speech(let line) = row, !isExcluded(line: line) else { return [] }
      let key = line.overrideKey
      guard let segments = snapshot.modelAttribution.segments[key] else { return line.originalSpeaker == me ? [key] : [] }
      guard segments.count > 1 else { return segments.first?.label == me ? [key] : [] }
      return segments.filter { $0.label == me }.map { "\(key)@\($0.range.lowerBound)-\($0.range.upperBound)" }
    }
  }

  /// 上面那几句取成一个指纹，改回去就回到原值。
  func selfLinesFingerprint(in snapshot: MeetingTranscriptSnapshot) -> String {
    MinutesFingerprint.hex(of: Data(selfLines(in: snapshot).sorted().joined(separator: "\n").utf8))
  }

  /// 怎么排除的，取成一个指纹：两次的指纹一样，对同一份转写、补充记录和话题的过滤结果就一样。
  /// 换一种排除方式、去掉的还是同几句时，`excludedLinesFingerprint` 不变，这个会变。
  /// 记录的编号、创建时间、备注和话题名不影响过滤，不算，所以撤销后重新加同样的一段能对上。
  /// `ExcludedRange` 加了会影响过滤的字段，要加到这里。
  package static func rulesFingerprint(of metadata: MeetingMetadata) throws -> String {
    struct Rule: Encodable {
      // 时间写成文字：没有封口是 nil，小数也不会因为编码方式不同而变。
      let start: String
      let end: String?
      let origin: String
      let lineKeys: [String]?
      let topic: Topic?
    }
    struct Topic: Encodable {
      let id: UUID
      let itemID: UUID?
      let chat: [String]
      let quotes: [String]
    }
    func spans(_ spans: [ExcludedTopic.Span]) -> [String] { Set(spans.map { "\($0.start) \($0.end)" }).sorted() }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let rules = try (metadata.excludedRanges ?? []).map { range in
      let rule = Rule(
        start: "\(range.start)", end: range.end.map { "\($0)" }, origin: range.origin,
        lineKeys: range.transcriptLineKeys.map { Set($0).sorted() },
        topic: range.topic.map {
          Topic(id: $0.id, itemID: $0.itemID, chat: spans($0.chat), quotes: spans($0.quotes))
        })
      return String(decoding: try encoder.encode(rule), as: UTF8.self)
    }
    let speakers = ExclusionPolicy(metadata: metadata).excludedSpeakerLabels
    let parts = [Set(rules).sorted(), speakers.sorted()]
    return MinutesFingerprint.hex(of: try encoder.encode(parts))
  }

  /// 只删能由固定行格式确定归属的发言；普通行与解析失败的行逐字保留。
  public func filterTranscript(_ content: String) -> String {
    filterTranscriptWithLineIndices(content).text
  }

  /// 输出行对应的原文行序；省略占位行没有原文行序，供复制出口保留逐句改名。
  public func filterTranscriptWithLineIndices(
    _ content: String
  ) -> (text: String, originalLineIndices: [Int?]) {
    guard
      !transcriptTimeRanges.isEmpty || !transcriptLineKeys.isEmpty
        || !excludedSpeakerLabels.isEmpty
    else {
      return (content, content.components(separatedBy: "\n").indices.map { Optional($0) })
    }

    let rawLines = content.components(separatedBy: "\n")
    let rows = TranscriptSpeakerNaming.rows(in: content)
    var output: [String] = []
    var originalLineIndices: [Int?] = []
    var omittedStart: String?
    var omittedEnd: String?

    func flushOmission() {
      guard let omittedStart, let omittedEnd else { return }
      output.append("[已省略闲聊 \(omittedStart)–\(omittedEnd)]")
      originalLineIndices.append(nil)
    }

    for (index, (rawLine, row)) in zip(rawLines, rows).enumerated() {
      if case .speech(let line) = row, isExcluded(line: line) {
        omittedStart = omittedStart ?? line.timestamp
        omittedEnd = line.timestamp
        continue
      }

      if omittedStart != nil {
        flushOmission()
        omittedStart = nil
        omittedEnd = nil
      }
      output.append(rawLine)
      originalLineIndices.append(index)
    }
    flushOmission()
    return (output.joined(separator: "\n"), originalLineIndices)
  }

  /// 先删排除段，再套全局改名与逐句更正。
  /// 逐句更正的键是「时间戳#原文行序」，删行后行序会前移，所以按原文行序把键重映射到输出行序；
  /// 纪要与复制两个出口共用这一份，不然排除段之后的逐句更正会对不上行、悄悄丢掉。
  public func filterTranscriptApplyingNames(
    _ content: String,
    names: [String: String],
    overrides: [String: String],
    attributions: [String: LineAttribution] = [:]
  ) -> String {
    let filtered = filterTranscriptWithLineIndices(content)
    var remapped: [String: String] = [:]
    var remappedAttributions: [String: LineAttribution] = [:]
    if !overrides.isEmpty || !attributions.isEmpty {
      let originalRows = TranscriptSpeakerNaming.rows(in: content)
      for (index, originalIndex) in filtered.originalLineIndices.enumerated() {
        guard let originalIndex, case .speech(let line) = originalRows[originalIndex] else { continue }
        let key = TranscriptSpeakerNaming.overrideKey(timestamp: line.timestamp, index: index)
        remapped[key] = overrides[line.overrideKey]
        remappedAttributions[key] = attributions[line.overrideKey]
      }
    }
    return TranscriptSpeakerNaming.applyingNames(names, overrides: remapped, attributions: remappedAttributions, to: filtered.text)
  }

  /// 发给模型的转写：先按原来的编号、原句和时间删掉排除的，再照归属写会内编号，不套称呼。
  /// 一句里有几个人的逐段写，共用原来的时间。已经排除的句子不因为改了人又发出去。
  package func filterTranscriptForModel(_ snapshot: MeetingTranscriptSnapshot) -> String {
    let content = snapshot.transcript ?? "", segments = snapshot.modelAttribution.segments
    let filtered = filterTranscriptWithLineIndices(content)
    guard !segments.isEmpty else { return filtered.text }
    let rows = TranscriptSpeakerNaming.rows(in: content)
    return zip(filtered.text.components(separatedBy: "\n"), filtered.originalLineIndices).map { raw, index in
      guard let index, case .speech(let line) = rows[index], let segments = segments[line.overrideKey] else { return raw }
      return segments.map { "[\(line.timestamp)] \($0.label)：\(line.text(in: $0.range))" }.joined(separator: "\n")
    }.joined(separator: "\n")
  }

  // MARK: - 从闲聊写出来的内容（票 product-skeleton/02 表一）
  // 只在读的时候过滤，不改盘上的数据；撤销标记后同样的输入原样返回。

  /// 一条引用里有一句在闲聊里就整条拿掉，避免断章取义；没有来源的留下。
  /// 话题看剩下的条目：都没有来源时，时间段全在闲聊里才拿掉。
  public func filterTopics(_ topics: [SummaryTopic]) -> [SummaryTopic] {
    guard hidesContent else { return topics }
    return topics.compactMap { topic in
      let excluded = excludedTopics.filter { $0.id == topic.id && $0.itemID == nil }
      let items = topic.currentBlocks
      let kept = items.filter { item in
        !excludes(item) && !excludedTopics.contains { $0.itemID == item.id } && !excluded.contains { !Self.hasSource(item) || $0.covers(Citations(item)) }
      }
      // 整块排除的话题整个拿掉，除非后来又聊到、写出了新内容。
      if !excluded.isEmpty, kept.isEmpty { return nil }
      func isExcluded(anchor: TranscriptAnchor?) -> Bool {
        self.isExcluded(anchor: anchor)
          || anchor?.seconds.map { time in excluded.contains { $0.covers(second: time) } } ?? !excluded.isEmpty
      }
      let isTimeExcluded = Self.topicRange(topic.timeRangeLabel).map { range in
        wholeSecondRanges.contains {
          $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound
        }
      } ?? false
      if !kept.contains(where: Self.hasSource) {
        guard !isTimeExcluded else { return nil }
        // 没有来源的图跟着话题：话都拿掉了，不单留一张图。
        guard kept.count == items.count || kept.contains(where: { $0.bullet != nil }) else { return nil }
      }
      let filtered = SummaryTopic(
        id: topic.id, title: topic.title, timeRangeLabel: topic.timeRangeLabel,
        bullets: topic.bullets.filter { bullet in kept.contains { $0.id == bullet.id } },
        visualizations: topic.visualizations.filter { !excludes($0) },
        annotations: topic.annotations,
        revisions: topic.revisions.filter { !isExcluded(anchor: $0.revisedAt) },
        disagreements: topic.disagreements.filter { disagreement in
          !isExcluded(anchor: disagreement.resolvedAt)
            && !disagreement.positions.contains { isExcluded(anchor: $0.anchor) }
        },
        // 自己名下的那几条，话题在就都在，不用再看话题名。
        actionItems: filterActionItems(topic.actionItems, topics: []).filter { item in
          !excluded.contains { Self.belongs(item, to: $0) }
        }, blocks: topic.blocks == nil ? nil : kept)
      return filtered == topic ? topic : filtered
    }
  }

  /// 替你记：记下的那一刻或任一次更新在闲聊里，整条拿掉。
  /// 挂在整块排除的话题名下、又出自它那几句原话的，跟着话题走。
  /// 留下的若挂在 `topics` 里一个被拿掉的话题名下，话题名也拿掉，不然闲聊从这里漏出去。
  public func filterActionItems(
    _ items: [SummaryActionItem], topics: [SummaryTopic]
  ) -> [SummaryActionItem] {
    guard hidesContent else { return items }
    let hidden = Set(topics.map(\.title)).subtracting(filterTopics(topics).map(\.title))
    let excluded = excludedTopics.filter { $0.itemID == nil }.compactMap { topic in
      topics.first { $0.id == topic.id }.map { (title: $0.title, topic: topic) }
    }
    return items.filter { item in
      !isExcluded(anchor: item.recordedAt) && !item.updates.contains { isExcluded(anchor: $0.anchor) }
        && !excluded.contains { $0.title == item.topicTitle && Self.belongs(item, to: $0.topic) }
    }.map { item in
      item.topicTitle.map(hidden.contains) == true ? item.replacingTopicTitle(nil) : item
    }
  }

  private static func belongs(_ item: SummaryActionItem, to topic: ExcludedTopic) -> Bool {
    ([item.recordedAt] + item.updates.map(\.anchor)).contains { $0?.seconds.map(topic.covers(second:)) ?? false }
  }

  /// 共用的原话还会再发给模型。它照着又写了一遍的不收：新话题里只引用排除过的那几句的条目；
  /// 排除过一条的话题里，只引用那一条那几句的新条目。
  /// 由看得到的几条合并来的图除外：那几条已经撤下，再不收图，它们就没了。
  /// 别的已有话题照旧更新，分不清它是不是在说自己那一半。
  package func droppingRewrites(
    _ topics: [SummaryTopic], existing: [SummaryTopic]
  ) -> [SummaryTopic] {
    guard !excludedTopics.isEmpty else { return topics }
    return topics.compactMap { topic in
      let previous = existing.first { $0.id == topic.id }
      let excluded = previous == nil
        ? excludedTopics : excludedTopics.filter { $0.id == topic.id && $0.itemID != nil }
      guard !excluded.isEmpty else { return topic }
      let known = Set(previous?.currentBlocks.map(\.id) ?? [])
      let quotes = excluded.flatMap(\.quotes).map(\.start)
      let items = topic.currentBlocks
      let removed = (previous?.currentBlocks ?? []).filter { old in
        !items.contains { $0.id == old.id } && !excluded.contains { $0.itemID == old.id }
      }.map(Citations.init)
      let kept = items.filter { item in
        let cited = Citations(item)
        let replacesVisible = removed.contains { !$0.isEmpty && $0.times.isSubset(of: cited.times) }
        return known.contains(item.id) || replacesVisible || cited.isEmpty || !cited.times.isSubset(of: quotes)
          || !cited.seconds.isSubset(of: quotes.map { $0.rounded(.down) })
      }
      guard kept.count < items.count else { return topic }
      return kept.isEmpty ? nil : topic.keeping(kept)
    }
  }

  /// 整块排除的话题名，连同它引用过的原话，对得上「当前」的哪几轮。
  package func isAboutExcludedTopic(
    title: String?, starts: [TimeInterval], among topics: [SummaryTopic]
  ) -> Bool {
    excludedTopics.contains { excluded in
      excluded.itemID == nil && topics.contains { $0.id == excluded.id && $0.title == title }
        && excluded.quotes.contains { starts.contains($0.start) }
    }
  }

  package enum MarkedNoteExclusion {
    case none, partial, full
  }

  /// 标记重点只记了按下的时刻，提炼的是它之前 75 秒，整段都在闲聊里才算闲聊。
  package func exclusion(ofMarkPressedAt time: TimeInterval) -> MarkedNoteExclusion {
    let end = time.rounded(.down)
    let start = max(0, end - NotesWriter.markWindow)
    if wholeSecondRanges.contains(where: { $0.lowerBound <= start && $0.upperBound >= end }) { return .full }
    return wholeSecondRanges.contains { $0.lowerBound <= end && $0.upperBound >= start } ? .partial : .none
  }

  /// 补充记录：手写的不动，全在闲聊里的标记重点拿掉。
  /// `forModel` 时，只有一部分在闲聊里的换成提炼失败那一行：说得出这一刻标了重点，带不出提炼的那句。
  package func filterNotes(_ content: String, forModel: Bool) -> String {
    guard !wholeSecondRanges.isEmpty else { return content }
    return NotesWriter.mapMarks(in: content) { mark in
      switch exclusion(ofMarkPressedAt: mark.seconds) {
      case .none: mark.text
      case .partial: forModel ? NotesWriter.failedMarkLine(mark.timestamp) : mark.text
      case .full: nil
      }
    }
  }

  /// 待认名的线索连同引文。没有时刻的，引文只在闲聊里出现过才拿掉。
  package func filterSuggestions(
    _ suggestions: [SpeakerNameSuggestion], transcript: String
  ) -> [SpeakerNameSuggestion] {
    guard !wholeSecondRanges.isEmpty else { return suggestions }
    let visible = filterTranscript(transcript)
    return suggestions.filter { suggestion in
      if suggestion.anchor?.seconds != nil { return !isExcluded(anchor: suggestion.anchor) }
      return visible.contains(suggestion.evidenceQuote) || !transcript.contains(suggestion.evidenceQuote)
    }
  }

  private func excludes(_ item: SummaryBlock) -> Bool {
    if let source = item.source {
      let times = source.lines.isEmpty ? [source.transcriptAnchor] : source.lines.map(\.timestamp)
      if times.contains(where: isExcluded(quoted:)) { return true }
    }
    return item.visualization.map(excludes) ?? false
  }

  /// 图的节点和边只有整秒，有一处在闲聊里就整张拿掉，不拆图。
  private func excludes(_ visualization: SummaryVisualization) -> Bool {
    visualization.flowSourceStarts.contains(where: isExcluded(second:))
  }

  private static func hasSource(_ item: SummaryBlock) -> Bool {
    item.source != nil || item.visualization?.flowSourceStarts.isEmpty == false
  }

  private static func merged(
    _ ranges: [ClosedRange<TimeInterval>]
  ) -> [ClosedRange<TimeInterval>] {
    let ordered = ranges.sorted {
      if $0.lowerBound != $1.lowerBound {
        return $0.lowerBound < $1.lowerBound
      }
      return $0.upperBound < $1.upperBound
    }

    var merged: [ClosedRange<TimeInterval>] = []
    for range in ordered {
      guard let last = merged.last else {
        merged.append(range)
        continue
      }
      guard range.lowerBound <= last.upperBound else {
        merged.append(range)
        continue
      }
      merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
    }
    return merged
  }

  fileprivate static func topicRange(
    _ label: String
  ) -> ClosedRange<TimeInterval>? {
    let parts =
      label
      .components(separatedBy: CharacterSet(charactersIn: "–—-~至"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard
      parts.count == 2,
      let start = TranscriptAnchor(timecode: parts[0]).seconds,
      let end = TranscriptAnchor(timecode: parts[1]).seconds,
      start <= end
    else {
      return nil
    }
    return start...end
  }
}

extension SummaryTopic {
  /// 只留这几条，其余照旧。
  fileprivate func keeping(_ kept: [SummaryBlock]) -> SummaryTopic {
    SummaryTopic(
      id: id, title: title, timeRangeLabel: timeRangeLabel,
      bullets: bullets.filter { bullet in kept.contains { $0.id == bullet.id } },
      visualizations: kept.compactMap(\.visualization),
      annotations: annotations, revisions: revisions, disagreements: disagreements,
      actionItems: actionItems, blocks: blocks == nil ? nil : kept)
  }
}

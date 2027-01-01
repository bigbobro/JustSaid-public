import Foundation

/// 一次提问实际带给模型的材料。来源校验只认这里列出的转写范围与历史会议。
public struct MeetingQAContext: Sendable {
  /// 本场转写部分(含标题行),已按上限截取。
  public let transcriptSection: String
  /// 本场话题部分;没有话题时为空串。
  public let topicsSection: String
  /// 历史会议纪要部分;没有可带的历史会议时为空串。
  public let pastMeetingsSection: String
  /// 补充记录部分(手写的和标记重点提炼的);没有时为空串。
  public let notesSection: String
  /// 本次提供的转写覆盖的会议计时;没有转写时为 nil。
  public let transcriptRange: ClosedRange<TimeInterval>?
  public let pastMeetings: [MeetingQAPastMeeting]
  /// 转写超过上限,开头被截去。
  public let transcriptTruncated: Bool
  /// 本场转写部分实际带上的速记段,按时间顺序;出站署名结构检查按它算每段应发的编号(票 01 S7)。
  public let transcriptSegments: [TranscriptSegment]
  /// 与 `transcriptSegments` 一一对应:每个实际保留段的说话人字段在 `transcriptSection` 里的区间。
  public let transcriptSpeakerRanges: [Range<String.Index>]

  /// 会中问答每段应发的编号。
  var expectedSpeakers: [String] = []
  /// 会后问答每段应发的内容，连原话一起核对。
  var expectedSpeech: [OutboundSpeakerCheck.Speech]?
  var fingerprint: String?
  var exclusionFingerprint: String?
  var selfLinesFingerprint: String?
  var attributionFingerprint: String?
  var duration: TimeInterval?
  var history: [MeetingQAExchange] = []
  var pastVersions: Set<String> = []

  var renderedTranscript: OutboundSpeakerCheck.RenderedTranscript {
    OutboundSpeakerCheck.RenderedTranscript(
      text: transcriptSection, speakerRanges: transcriptSpeakerRanges)
  }

  public init(
    transcriptSection: String, topicsSection: String, pastMeetingsSection: String,
    notesSection: String = "", transcriptRange: ClosedRange<TimeInterval>?, pastMeetings: [MeetingQAPastMeeting],
    transcriptTruncated: Bool, transcriptSegments: [TranscriptSegment] = [],
    transcriptSpeakerRanges: [Range<String.Index>] = []
  ) {
    self.transcriptSection = transcriptSection
    self.topicsSection = topicsSection
    self.pastMeetingsSection = pastMeetingsSection
    self.notesSection = notesSection
    self.transcriptRange = transcriptRange
    self.pastMeetings = pastMeetings
    self.transcriptTruncated = transcriptTruncated
    self.transcriptSegments = transcriptSegments
    self.transcriptSpeakerRanges = transcriptSpeakerRanges
  }
}

/// 组装上下文:本场转写 + 本场话题 + 补充记录 + 同客户同项目最近 3 场的纪要。会读盘,不要在主线程调用。
public enum MeetingQAContextBuilder {
  /// 转写超过这个字符数时只保留最近的部分(一小时中文会议约 2 到 3 万字)。
  public static let transcriptCharacterLimit = 120_000
  public static let pastMeetingLimit = 3
  /// 单场历史纪要的字符上限,防止一份异常长的纪要挤掉本场。
  public static let pastMinutesCharacterLimit = 20_000
  /// 补充记录的字符上限,超了按条丢最早的,最新一条自己超了就只留开头;单独算,不占转写的。
  public static let notesCharacterLimit = 20_000

  public static func build(
    segments: [TranscriptSegment],
    topics: [SummaryTopic],
    meetingPaths: MeetingPaths?,
    store: MeetingStore
  ) -> MeetingQAContext {
    build(segments: segments, topics: topics, meetingPaths: meetingPaths, store: store, speakers: .init())
  }

  static func build(
    segments: [TranscriptSegment], topics: [SummaryTopic], meetingPaths: MeetingPaths?,
    store: MeetingStore, speakers: LivePromptSpeakers, history: [MeetingQAExchange] = []
  ) -> MeetingQAContext {
    let metadata = meetingPaths.flatMap { try? store.read(from: $0) }
    let exclusion = metadata.map(ExclusionPolicy.init(metadata:)) ?? .none
    let lines =
      segments
      .filter { $0.isFinal && !exclusion.isExcluded(time: $0.t0) }
      .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .sorted { $0.t0 < $1.t0 }
    var context = assemble(
      lines: lines.enumerated().map { Line(row: $0, segment: $1, speaker: speakers.speaker(for: $1)) },
      topics: exclusion.filterTopics(topics), meetingPaths: meetingPaths, store: store, metadata: metadata, exclusion: exclusion)
    context.expectedSpeakers = context.transcriptSegments.map {
      OutboundSpeakerCheck.liveSpeaker($0, number: speakers.number(for: $0))
    }
    let versions = context.pastVersions
    context.history = history.reversed().lazy.filter {
      $0.pastVersions?.isSubset(of: versions) == true
        && !$0.citedTimes.contains(where: exclusion.isExcluded(second:))
    }.prefix(MeetingQASession.historyWindow).reversed()
    return context
  }

  private struct Line {
    /// 第几句。一句里有几个人的，几行同一个数。
    let row: Int
    let segment: TranscriptSegment
    let speaker: String
  }

  static func finished(paths: MeetingPaths, meetingID: UUID, store: MeetingStore) throws -> MeetingQAContext {
    try finished(snapshot: store.readNamedTranscript(at: paths), paths: paths, meetingID: meetingID, store: store)
  }

  // Real 回放的计划阶段只读合成稿，不访问署名库。
  package static func finished(
    snapshot: MeetingTranscriptSnapshot, paths: MeetingPaths, meetingID: UUID, store: MeetingStore
  ) throws -> MeetingQAContext {
    guard snapshot.metadata.id == meetingID, let raw = snapshot.transcript,
      !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let fingerprint = snapshot.transcriptFingerprint
    else { throw MeetingStoreError.transcriptChanged }
    let exclusion = ExclusionPolicy(metadata: snapshot.metadata)
    let filtered = exclusion.filterTranscriptForModel(snapshot)
    let expected = OutboundSpeakerCheck.expectedSpeech(snapshot, exclusion: exclusion)
    let spoken = TranscriptSpeakerNaming.rows(in: filtered).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    guard spoken.count == expected.count else { throw OutboundNameGuardError() }
    let lines = zip(spoken, expected).compactMap { line, expected -> Line? in
      guard let time = MeetingQATimeLabel.parse(line.timestamp) else { return nil }
      let segment = TranscriptSegment(
        t0: time, t1: time, text: line.text, isFinal: true, source: line.isMe ? .me : .others)
      return Line(row: expected.row, segment: segment, speaker: line.originalSpeaker)
    }
    guard lines.count == expected.count else { throw OutboundNameGuardError() }
    // 会中声道和完整稿的发言人无法可靠对应，只有会中闲聊标记能直接过滤话题。
    let ranges = snapshot.metadata.excludedRanges ?? []
    let speakers = snapshot.metadata.excludedSpeakers ?? []
    var topics: [SummaryTopic] = []
    if speakers.isEmpty && ranges.allSatisfy({ ["liveToggle", "liveRetro", "bulletMark"].contains($0.origin) }) {
      let snapshots = MeetingArtifacts.readSnapshots(in: paths.summaryHistory, fileManager: .default)
      topics = exclusion.filterTopics(SummaryMarkdownRenderer.topics(fromHistorySnapshots: snapshots))
    }
    var context = assemble(
      lines: lines, topics: topics,
      meetingPaths: paths, store: store,
      metadata: snapshot.metadata, exclusion: exclusion,
      stripNumbers: snapshot.verifiedSource != .liveTranscript)
    context.expectedSpeech = expected.suffix(context.transcriptSegments.count)
    context.duration = snapshot.metadata.recordedDuration ?? lines.last?.segment.t0 ?? 0
    context.fingerprint = fingerprint
    let state = ExclusionState(ranges: ranges.sorted { $0.id.uuidString < $1.id.uuidString }, speakers: speakers.sorted())
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let exclusionFingerprint = MinutesFingerprint.hex(of: try encoder.encode(state))
    context.exclusionFingerprint = exclusionFingerprint
    let selfLinesFingerprint = exclusion.selfLinesFingerprint(in: snapshot)
    context.selfLinesFingerprint = selfLinesFingerprint
    context.attributionFingerprint = snapshot.modelAttribution.digest
    context.history = try MeetingQALog.history(
      paths, fingerprint: fingerprint, exclusionFingerprint: exclusionFingerprint,
      selfLinesFingerprint: selfLinesFingerprint, attribution: snapshot.modelAttribution, pastVersions: context.pastVersions)
    return context
  }

  private struct ExclusionState: Encodable {
    let ranges: [ExcludedRange]
    let speakers: [String]
  }

  private static func assemble(
    lines: [Line], topics: [SummaryTopic], meetingPaths: MeetingPaths?,
    store: MeetingStore, metadata: MeetingMetadata?, exclusion: ExclusionPolicy,
    stripNumbers: Bool = false
  ) -> MeetingQAContext {
    let transcript = transcriptSection(lines, sleepPauses: metadata?.sleepPauses)
    let outline = topicsSection(topics)
    let past = metadata.map { pastMeetings(for: $0, store: store) } ?? ([], "", [])
    var context = MeetingQAContext(
      transcriptSection: transcript.rendered.text,
      topicsSection: stripNumbers ? outline.replacing(/\{\{发言人 [0-9]+\}\}|发言人 [0-9]+/, with: "发言人") : outline,
      pastMeetingsSection: past.1,
      notesSection: notesSection(meetingPaths, exclusion: exclusion, store: store, meetingID: metadata?.id),
      transcriptRange: transcript.range,
      pastMeetings: past.0,
      transcriptTruncated: transcript.truncated,
      transcriptSegments: transcript.segments,
      transcriptSpeakerRanges: transcript.rendered.speakerRanges
    )
    context.pastVersions = past.2
    return context
  }

  private static func transcriptSection(
    _ segments: [Line], sleepPauses: [SleepPause]? = nil
  )
    -> (
      rendered: OutboundSpeakerCheck.RenderedTranscript,
      range: ClosedRange<TimeInterval>?,
      truncated: Bool,
      segments: [TranscriptSegment]
    )
  {
    guard !segments.isEmpty else {
      return (.init(text: "【本场转写】\n（还没有转写内容）"), nil, false, [])
    }
    // 从最新往前取,直到上限;保留的是最近的部分。
    var kept: [(segment: TranscriptSegment, line: OutboundSpeakerCheck.RenderedTranscript.Line)] = []
    var total = 0
    var end = segments.endIndex
    while end > segments.startIndex {
      // 一句里有几个人的整句一起留、一起截。
      var start = end - 1
      while start > segments.startIndex, segments[start - 1].row == segments[start].row { start -= 1 }
      let lines = segments[start..<end].map { line in
        (prefix: "[\(MeetingQATimeLabel.format(line.segment.t0))] ", line: line, suffix: "：\(line.segment.text)")
      }
      let count = lines.reduce(lines.count) { $0 + $1.prefix.count + $1.line.speaker.count + $1.suffix.count }
      if total + count - 1 > transcriptCharacterLimit, !kept.isEmpty { break }
      kept += lines.reversed().map {
        ($0.line.segment, .speech(prefix: $0.prefix, speaker: $0.line.speaker, suffix: $0.suffix))
      }
      total += count
      end = start
    }
    kept.reverse()
    let truncated = kept.count < segments.count
    let first = kept.first!.segment
    let last = kept.last!.segment
    var header = "【本场转写】到 \(MeetingQATimeLabel.format(last.t1)) 为止"
    if truncated {
      header += "；会议较长，\(MeetingQATimeLabel.format(first.t0)) 之前的部分没有带上"
    }
    // 继续记录过的睡眠暂停在接缝处插一行,模型不会把睡前睡后的话接成一句;
    // 截掉的开头之前的接缝不带。
    let body = SleepPause.insertingSeams(
      into: kept.map { (Optional($0.segment.t0), $0.line) },
      pauses: SleepPause.resumed(sleepPauses).filter { !truncated || $0.meetingTime > first.t0 },
      time: { $0.0 },
      seam: { pause in pause.modelSeamLine.map { (nil, .plain($0)) } }
    ).map(\.1)
    let rendered = OutboundSpeakerCheck.RenderedTranscript.render([.plain(header)] + body)
    return (rendered, first.t0...max(first.t0, last.t1), truncated, kept.map(\.segment))
  }

  /// 每问现读 `notes.md`:盘上那份就是已保存的,输入框里没保存的字不在里面。
  /// 「提炼中」「提炼失败」的占位行跳过;读不出来就不带,下一问再读。
  /// 先去掉闲聊里的标记重点再按上限截,闲聊不占别的记录的位置。
  private static func notesSection(
    _ paths: MeetingPaths?, exclusion: ExclusionPolicy, store: MeetingStore, meetingID: UUID?
  ) -> String {
    guard let paths else { return "" }
    let images = meetingID.map { store.noteImages(at: paths, meetingID: $0) } ?? []
    let stored = NoteImage.text(MeetingArtifacts.notes(at: paths), images: images) ?? ""
    let text = exclusion.filterNotes(stored, forModel: true)
    var entries: [(time: String?, text: String)] = []
    for raw in text.split(separator: "\n") {
      let line = String(raw)
      if NotesWriter.unresolvedMarkTimestamp(in: line) != nil { continue }
      if let match = line.wholeMatch(of: /- \[([0-9]{2,}:[0-9]{2}:[0-9]{2})\] (.*)/) {
        let stamp = String(match.1)
        let time = MeetingQATimeLabel.parse(stamp).map(MeetingQATimeLabel.format) ?? stamp
        entries.append((time, "- [\(time)] \(match.2)"))
      } else if entries.isEmpty {
        entries.append((nil, "- \(line)"))
      } else {
        // 一条里换了行:续行缩进,跟着上一条走,不和转写行混在一起。
        entries[entries.count - 1].text += "\n  \(line)"
      }
    }
    guard !entries.isEmpty else { return "" }
    var kept: [(time: String?, text: String)] = []
    var total = 0
    var clipped = false
    for var entry in entries.reversed() {
      if total + entry.text.count > notesCharacterLimit {
        guard kept.isEmpty else { break }
        // 最新一条自己就超了:只带开头,不然每问都整条发。
        entry.text = String(entry.text.prefix(notesCharacterLimit)) + "…"
        clipped = true
      }
      kept.append(entry)
      total += entry.text.count + 1
    }
    kept.reverse()
    var header = "【补充记录】用户自己记的，或从会上内容提炼的，不是会上原话"
    if kept.count < entries.count { header += "；记录较多，更早的 \(entries.count - kept.count) 条没有带上" }
    if clipped { header += "；最新一条太长，只带了开头" }
    return ([header] + kept.map(\.text)).joined(separator: "\n")
  }

  private static func topicsSection(_ topics: [SummaryTopic]) -> String {
    let lines = topics.map { topic -> String in
      let bullets = topic.bullets.map(\.text.plainText).filter { !$0.isEmpty }
        + topic.visualizations.map(SummaryMarkdownRenderer.outline)
      let range = topic.timeRangeLabel.isEmpty ? "" : "（\(topic.timeRangeLabel)）"
      return "- \(topic.title)\(range)" + (bullets.isEmpty ? "" : "：" + bullets.joined(separator: "；"))
    }
    guard !lines.isEmpty else { return "" }
    return (["【本场话题】会中总结整理的，只帮你定位；回答以转写原话为准"] + lines).joined(separator: "\n")
  }

  /// 这一问会带上的往期会议。问答页据此决定显示不显示「上次会留了哪些事没了结？」,
  /// 和 `build` 用同一个判断。会读盘,不要在主线程调用。
  public static func pastMeetings(meetingPaths: MeetingPaths?, store: MeetingStore)
    -> [MeetingQAPastMeeting]
  {
    guard let metadata = meetingPaths.flatMap({ try? store.read(from: $0) }) else { return [] }
    return pastMeetings(for: metadata, store: store).0
  }

  /// 同客户且同项目(两者都填了)、开始得比本场早的会议,按开始时间倒序取有纪要的 3 场。
  /// 只取带「未注入署名」标记的纪要(local-voiceprint-naming 票 01、prd R4):旧纪要可能带着当时映射进去的
  /// 称呼,看文字分不出来,一律不发;没有「照旧」开关。
  private static func pastMeetings(for metadata: MeetingMetadata, store: MeetingStore)
    -> ([MeetingQAPastMeeting], String, Set<String>)
  {
    guard let client = nonEmpty(metadata.client), let project = nonEmpty(metadata.project) else {
      return ([], "", [])
    }
    var versions = Set<String>()
    var meetings: [MeetingQAPastMeeting] = []
    var blocks: [String] = []
    let dateFormatter = DateFormatter()
    dateFormatter.locale = Locale(identifier: "zh_CN")
    dateFormatter.dateFormat = "yyyy-MM-dd"
    for record in store.listMeetings() {
      guard meetings.count < pastMeetingLimit else { break }
      let candidate = record.metadata
      guard candidate.id != metadata.id, candidate.startedAt < metadata.startedAt,
        nonEmpty(candidate.client) == client, nonEmpty(candidate.project) == project,
        let (minutes, version) = currentMinutes(record, client: client, project: project, store: store)
      else { continue }
      let meeting = MeetingQAPastMeeting(
        index: meetings.count + 1, meetingID: candidate.id, directory: record.paths.directory,
        title: candidate.title, startedAt: candidate.startedAt)
      meetings.append(meeting)
      versions.insert(version)
      // 会议标题可能是旧版从带映射的纪要回包采纳的,不能证明不含本机昵称:标题行和会议名都不发,
      // 界面上的标题照旧(local-voiceprint-naming 票 01)。
      let content = withoutTitleLine(minutes)
      let body =
        content.count > pastMinutesCharacterLimit
        ? String(content.prefix(pastMinutesCharacterLimit)) + "\n（纪要较长，后面的部分没有带上）"
        : content
      blocks.append(
        "[会议 M\(meeting.index) · \(dateFormatter.string(from: candidate.startedAt))]\n"
          + body.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard !meetings.isEmpty else { return ([], "", []) }
    let header =
      "【历史会议纪要】同客户「\(client)」、同项目「\(project)」之前的 \(meetings.count) 场，M1 最近；"
      + "和本场说法不一致时以本场为准"
    return (meetings, ([header] + blocks).joined(separator: "\n\n"), versions)
  }

  /// 与换稿、排除和纪要写入同锁。匿名标记只证明产物字节，不能替代对当前输入的核对。
  private static func currentMinutes(
    _ record: MeetingRecord, client: String, project: String, store: MeetingStore
  ) -> (String, String)? {
    store.synchronized {
      let metadata = record.metadata
      guard let mark = metadata.minutesInputFingerprints?[record.paths.minutes.lastPathComponent],
        let minutes = store.minutesWithheldSpeakerNames(at: record.paths),
        !minutes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let snapshot = try? store.readNamedTranscript(at: record.paths),
        !snapshot.localNamesUnavailable, let text = snapshot.transcript,
        snapshot.transcriptFingerprint == mark.transcript,
        metadata.transcriptSource == nil || metadata.transcriptSource?.transcriptFingerprint == mark.transcript,
        let rules = try? ExclusionPolicy.rulesFingerprint(of: metadata),
        store.fileOfAnotherMeeting(at: record.paths) == nil,
        (try? store.read(from: record.paths)) == metadata
      else { return nil }
      let policy = ExclusionPolicy(metadata: metadata)
      let excluded = policy.excludedLinesFingerprint(in: text)
      let mine = policy.selfLinesFingerprint(in: snapshot)
      // 旧版缺项逐个判。查原始排除列表，不能把未命中当前稿的规则当成没有排除。
      let noExclusions = (metadata.excludedRanges ?? []).isEmpty && (metadata.excludedSpeakers ?? []).isEmpty
      // 用户标的编号和单句都算，麦克风原稿中本来就写的「我」不算。
      let noSelfMarks = snapshot.selfLabels.isEmpty
        && !snapshot.modelAttribution.segments.values.joined()
          .contains { $0.label == TranscriptSpeakerNaming.selfSpeakerLabel }
      guard mark.exclusionRules.map({ $0 == rules }) ?? noExclusions,
        mark.excludedLines.map({ $0 == excluded }) ?? noExclusions,
        mark.selfLines.map({ $0 == mine }) ?? noSelfMarks,
        snapshot.modelAttribution.matches(mark.attribution)
      else { return nil }
      if mark.exclusionRules == nil || mark.excludedLines == nil || mark.selfLines == nil
        || mark.attribution == nil {
        // 可选字段解码时 null 和缺键都是 nil。旧版省略键，显式 null 不走兼容。
        guard let data = try? Data(contentsOf: record.paths.metadata),
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let inputs = raw["minutesInputFingerprints"] as? [String: [String: Any]],
          let fields = inputs[record.paths.minutes.lastPathComponent],
          !(raw["excludedRanges"] is NSNull), !(raw["excludedSpeakers"] is NSNull),
          !(fields["exclusionRules"] is NSNull), !(fields["excludedLines"] is NSNull),
          !(fields["selfLines"] is NSNull), !(fields["attribution"] is NSNull)
        else { return nil }
      }
      // 只存摘要，不在问答行复制客户、项目、会议 ID 或正文。编号 M1 等随每问重排。
      let fields = [metadata.id.uuidString, client, project, String(metadata.startedAt.timeIntervalSince1970),
        mark.transcript, mark.artifact, rules, excluded, mine]
        + (mark.attribution != nil && snapshot.modelAttribution.hasCorrections ? [snapshot.modelAttribution.digest] : [])
      guard let encoded = try? JSONEncoder().encode(fields) else { return nil }
      return (minutes, MinutesFingerprint.hex(of: encoded))
    }
  }

  /// 生成纪要的第一行是「# 会议标题 · 会议纪要」,去掉它。
  private static func withoutTitleLine(_ minutes: String) -> String {
    let trimmed = minutes.drop { $0.isWhitespace || $0.isNewline }
    guard trimmed.hasPrefix("# ") else { return minutes }
    return trimmed.firstIndex(of: "\n").map { String(trimmed[$0...]) } ?? ""
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}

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

  public init(
    id: UUID = UUID(),
    start: TimeInterval,
    end: TimeInterval? = nil,
    reason: String? = nil,
    origin: String,
    createdAt: Date = Date(),
    transcriptLineKeys: [String]? = nil
  ) {
    self.id = id
    self.start = start
    self.end = end
    self.reason = reason
    self.origin = origin
    self.createdAt = createdAt
    self.transcriptLineKeys = transcriptLineKeys
  }

  /// 只有整秒的时刻（转写 `[HH:MM:SS]`、替你记、标记重点）按这个范围比。
  /// 右键标的从某一句起，那一句写进转写时去掉了小数，起点也要去掉，不然它自己留在外面。
  /// 按开关标的不去，免得误伤按下时正在说的那句。
  package var wholeSecondBounds: ClosedRange<TimeInterval>? {
    guard let bounds = exactBounds else { return nil }
    guard origin == "liveRetro" || origin == "bulletMark" else { return bounds }
    return bounds.lowerBound.rounded(.down)...bounds.upperBound
  }

  fileprivate var exactBounds: ClosedRange<TimeInterval>? {
    guard start.isFinite else { return nil }
    let lower = max(0, start)
    guard let end else { return lower...(.infinity) }
    // 整段落在会前(end < 0)的区间不产生排除;钳成 0...0 会误删 t=0 的首行。
    guard end.isFinite, end >= 0 else { return nil }
    return lower...max(lower, end)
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

  public init(
    excludedRanges: [ExcludedRange] = [],
    excludedSpeakers: [String] = []
  ) {
    normalizedRanges = Self.merged(excludedRanges.compactMap(\.exactBounds))
    wholeSecondRanges = Self.merged(excludedRanges.compactMap(\.wholeSecondBounds))
    selectedSeconds = Self.merged(
      excludedRanges.filter { $0.origin == "postSelect" }.compactMap(\.exactBounds))
    transcriptTimeRanges = Self.merged(
      excludedRanges.filter { $0.transcriptLineKeys == nil }.compactMap(\.wholeSecondBounds))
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
  private func isExcluded(quoted time: TimeInterval) -> Bool {
    isExcluded(time: time) || selectedSeconds.contains { $0.contains(time.rounded(.down)) }
  }

  /// 有没有整人排除。整轨录音没法按人裁，回听据此收窄到单句。
  public var excludesSpeakers: Bool { !excludedSpeakerLabels.isEmpty }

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
    overrides: [String: String]
  ) -> String {
    let filtered = filterTranscriptWithLineIndices(content)
    var remapped: [String: String] = [:]
    if !overrides.isEmpty {
      let originalRows = TranscriptSpeakerNaming.rows(in: content)
      for (index, originalIndex) in filtered.originalLineIndices.enumerated() {
        guard let originalIndex, case .speech(let line) = originalRows[originalIndex],
          let name = overrides[line.overrideKey]
        else { continue }
        remapped[TranscriptSpeakerNaming.overrideKey(timestamp: line.timestamp, index: index)] = name
      }
    }
    return TranscriptSpeakerNaming.applyingNames(names, overrides: remapped, to: filtered.text)
  }

  /// 发给模型的转写(local-voiceprint-naming 票 01):先删排除段,不套称呼;
  /// 单段更正换成 `TranscriptSpeakerNaming.modelOverrideLabels` 给的会内编号。
  func filterTranscriptForModel(_ content: String, labelsByLine: [String: String]) -> String {
    filterTranscriptApplyingNames(
      content,
      names: [:],
      overrides: labelsByLine
    )
  }

  // MARK: - 从闲聊写出来的内容（票 product-skeleton/02 表一）
  // 只在读的时候过滤，不改盘上的数据；撤销标记后同样的输入原样返回。

  /// 一条引用里有一句在闲聊里就整条拿掉，避免断章取义；没有来源的留下。
  /// 话题看剩下的条目：都没有来源时，时间段全在闲聊里才拿掉。
  public func filterTopics(_ topics: [SummaryTopic]) -> [SummaryTopic] {
    guard !normalizedRanges.isEmpty else { return topics }
    return topics.compactMap { topic in
      let items = topic.currentBlocks
      let kept = items.filter { !excludes($0) }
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
        actionItems: filterActionItems(topic.actionItems, topics: []), blocks: topic.blocks == nil ? nil : kept)
      return filtered == topic ? topic : filtered
    }
  }

  /// 替你记：记下的那一刻或任一次更新在闲聊里，整条拿掉。
  /// 留下的若挂在 `topics` 里一个被拿掉的话题名下，话题名也拿掉，不然闲聊从这里漏出去。
  public func filterActionItems(
    _ items: [SummaryActionItem], topics: [SummaryTopic]
  ) -> [SummaryActionItem] {
    guard !wholeSecondRanges.isEmpty else { return items }
    let hidden = Set(topics.map(\.title)).subtracting(filterTopics(topics).map(\.title))
    return items.filter { item in
      !isExcluded(anchor: item.recordedAt) && !item.updates.contains { isExcluded(anchor: $0.anchor) }
    }.map { item in
      item.topicTitle.map(hidden.contains) == true ? item.replacingTopicTitle(nil) : item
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
  func filterSuggestions(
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
      let times = source.lines.isEmpty ? [source.transcriptAnchor].compactMap { $0 } : source.lines.map(\.timestamp)
      if times.contains(where: isExcluded(quoted:)) { return true }
    }
    return item.visualization.map(excludes) ?? false
  }

  /// 图的节点和边只有整秒，有一处在闲聊里就整张拿掉，不拆图。
  private func excludes(_ visualization: SummaryVisualization) -> Bool {
    visualization.flowSourceStarts.contains(where: isExcluded(second:))
  }

  private static func hasSource(_ item: SummaryBlock) -> Bool {
    if let source = item.source, !source.lines.isEmpty || source.transcriptAnchor != nil { return true }
    return item.visualization?.flowSourceStarts.isEmpty == false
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

  private static func topicRange(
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

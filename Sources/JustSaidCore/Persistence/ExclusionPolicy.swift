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
}

/// `meeting.json` 排除记录的纯值投影。执行入口共用这一份确定性判定。
public struct ExclusionPolicy: Equatable, Sendable {
  public static let none = ExclusionPolicy()

  public let normalizedRanges: [ClosedRange<TimeInterval>]
  private let transcriptTimeRanges: [ClosedRange<TimeInterval>]
  private let transcriptLineKeys: Set<String>
  private let excludedSpeakerLabels: Set<String>

  public init(
    excludedRanges: [ExcludedRange] = [],
    excludedSpeakers: [String] = []
  ) {
    normalizedRanges = Self.normalized(excludedRanges)
    transcriptTimeRanges = Self.normalized(excludedRanges.filter { $0.transcriptLineKeys == nil })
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

  /// 章节视图只按可靠锚点删除；无锚点要点保守保留，整块时间完全命中时才删。
  public func filterTopics(_ topics: [SummaryTopic]) -> [SummaryTopic] {
    guard !normalizedRanges.isEmpty else { return topics }

    return topics.compactMap { topic in
      if let topicRange = Self.topicRange(topic.timeRangeLabel),
        normalizedRanges.contains(where: {
          $0.lowerBound <= topicRange.lowerBound && $0.upperBound >= topicRange.upperBound
        })
      {
        return nil
      }

      if let blocks = topic.blocks {
        let kept = blocks.filter { !$0.cites(excludedBy: self) }
        guard !kept.isEmpty else { return nil }
        guard kept != blocks else { return topic }
        return SummaryTopic(
          id: topic.id, title: topic.title, timeRangeLabel: topic.timeRangeLabel, bullets: [],
          annotations: topic.annotations, revisions: topic.revisions,
          disagreements: topic.disagreements, actionItems: topic.actionItems, blocks: kept)
      }
      let bullets = topic.bullets.filter { bullet in
        guard let anchor = bullet.sourceRef?.transcriptAnchor else { return true }
        return !isExcluded(time: anchor)
      }
      guard topic.bullets.isEmpty || !bullets.isEmpty else { return nil }
      guard bullets != topic.bullets else { return topic }
      return SummaryTopic(
        id: topic.id,
        title: topic.title,
        timeRangeLabel: topic.timeRangeLabel,
        bullets: bullets,
        visualizations: topic.visualizations,
        annotations: topic.annotations,
        revisions: topic.revisions,
        disagreements: topic.disagreements,
        actionItems: topic.actionItems
      )
    }
  }

  private static func normalized(
    _ ranges: [ExcludedRange]
  ) -> [ClosedRange<TimeInterval>] {
    let ordered = ranges.compactMap { range -> ClosedRange<TimeInterval>? in
      guard range.start.isFinite else { return nil }
      let lower = max(0, range.start)
      let upper: TimeInterval
      if let end = range.end {
        // 整段落在会前(end < 0)的区间不产生排除;钳成 0...0 会误删 t=0 的首行。
        guard end.isFinite, end >= 0 else { return nil }
        upper = max(lower, end)
      } else {
        upper = .infinity
      }
      return lower...upper
    }.sorted {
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

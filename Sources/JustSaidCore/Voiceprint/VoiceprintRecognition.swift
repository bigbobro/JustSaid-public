import Foundation

/// 无署名库副作用。整号与行的候选互斥，只有写入者能在提交时核对手工状态。
package enum VoiceprintRecognition {
  package enum Verdict: Equatable, Sendable { case insufficient, conflict, match(UUID) }
  package struct Decision: Sendable {
    package internal(set) var labels: [String: UUID] = [:]
    package internal(set) var lines: [String: UUID] = [:]
  }

  private static let rules = VoiceprintQuality.uncalibratedV1

  package static func evaluate(_ vectors: [[Float]], profiles: [VoiceprintProfile]) -> Verdict {
    let profiles = profiles.filter(\.participates)
    guard !vectors.isEmpty, !profiles.isEmpty else { return .insufficient }
    do {
      try rules.checkConsistency(vectors)
      var winners = Set<UUID>()
      var incomplete = false
      for vector in vectors {
        let scores = try profiles.map { (id: $0.id, score: try VoiceprintFusion.cosine(vector, $0.fused)) }
          .sorted { $0.score > $1.score }
        guard let first = scores.first, first.score >= rules.minimumMatch,
          scores.count == 1 || first.score - scores[1].score >= rules.minimumMargin
        else { incomplete = true; continue }
        winners.insert(first.id)
      }
      if winners.count > 1 { return .conflict }
      guard !incomplete, let id = winners.first else { return .insufficient }
      return .match(id)
    } catch VoiceprintFailure.inconsistent { return .conflict }
    catch { return .insufficient }
  }

  package struct Evidence: Sendable {
    package let label: String
    package let key: String
    package let vector: [Float]?
    package init(label: String, key: String, vector: [Float]?) {
      self.label = label
      self.key = key
      self.vector = vector
    }
  }

  package static func decide(
    _ evidence: [Evidence], profiles: [VoiceprintProfile], blockedLabels: Set<String> = [],
    blockedLines: Set<String> = [], rejected: [String: Set<UUID>] = [:],
    rejectedLines: [String: Set<UUID>] = [:]
  ) -> Decision {
    var result = Decision()
    for (label, rows) in Dictionary(grouping: evidence, by: \.label) {
      guard !blockedLabels.contains(label) else { continue }
      let vectors = rows.compactMap(\.vector)
      let verdict = evaluate(vectors, profiles: profiles)
      // 未通过质量门的行不能随整号被带上。拒绝在排名之后生效，不让次名递补。
      if case .match(let id) = verdict, vectors.count == rows.count,
        rows.allSatisfy({ !blockedLines.contains($0.key) && rejectedLines[$0.key]?.contains(id) != true }) {
        if rejected[label]?.contains(id) != true { result.labels[label] = id }
      } else if verdict != .insufficient {
        for row in rows where !blockedLines.contains(row.key) {
          if let vector = row.vector, case .match(let id) = evaluate([vector], profiles: profiles),
            rejected[label]?.contains(id) != true, rejectedLines[row.key]?.contains(id) != true {
            result.lines[row.key] = id
          }
        }
      }
    }
    return result
  }

  /// 正文不包含结束时刻。取段与写入都要匹配发布时的两份原始输入。
  package struct ImportInputs: Sendable {
    let jsonl: String
    let timeline: String

    package init(jsonl: String, timeline: String) {
      self.jsonl = jsonl
      self.timeline = timeline
    }

    func matches(_ paths: MeetingPaths) -> Bool {
      guard let raw = try? Data(contentsOf: paths.localTranscript),
        let speakers = try? Data(contentsOf: paths.localSpeakers) else { return false }
      return MinutesFingerprint.hex(of: raw) == jsonl && MinutesFingerprint.hex(of: speakers) == timeline
    }
  }

  /// 仅由本机导入发布调用。重放同一发布函数对齐行，不用 Markdown 秒级时间戳切音频。
  package static func imported(
    inputs: ImportInputs, paths: MeetingPaths, fingerprint: String, snapshot: VoiceprintSnapshot,
    engine: VoiceprintExtractor
  ) async throws -> [Evidence] {
    guard !snapshot.active.isEmpty else { return [] }
    let bytes = try Data(contentsOf: paths.localSpeakers)
    let prepared = try LiveTranscriptRoute.prepare(Data(contentsOf: paths.localTranscript), speakers: bytes)
    let publication = prepared.publication
    guard prepared.speakerFallback == nil, prepared.fingerprint == inputs.jsonl,
      prepared.speakerFingerprint == inputs.timeline,
      MinutesFingerprint.hex(of: Data(publication.content.utf8)) == fingerprint,
      try MinutesFingerprint.hex(of: Data(contentsOf: paths.transcript)) == fingerprint
    else { throw VoiceprintStore.Error.stale }
    guard publication.segments.allSatisfy({ $0.source == .others }) else { return [] }
    return try await evidence(prepared: prepared, timeline: bytes, systemAudio: paths.systemAudio,
      engine: engine, allowMultipleSpans: true)
  }

  /// 区间已按起点排序。即使已找到可用段，也要检查句内剩余区间是否有异槽或重叠。
  static func cleanSampleRange(
    _ spans: [SpeakerTimeline.Interval], slot: Int, sentence: Range<TimeInterval>
  ) -> Range<Int>? {
    var best: Range<Int>?
    var previousEnd: TimeInterval = 0
    for span in spans {
      guard span.slot == slot, span.t0 >= previousEnd else { return nil }
      previousEnd = span.t1
      let start = max(sentence.lowerBound, span.t0 + rules.edgeSeconds)
      let end = min(sentence.upperBound, span.t1 - rules.edgeSeconds)
      let duration = end - start
      guard duration >= rules.minimumSeconds,
        duration <= LocalOfflineTranscriptionPolicy.maximumSpeechSegmentDuration else { continue }
      // 先按秒检查资格，再按实际读取的采样数比较，避免浮点尾差让等长的后段胜出。
      guard let lo = Int(exactly: (start * 16_000).rounded()),
        let hi = Int(exactly: (end * 16_000).rounded()) else { return nil }
      if let best, hi - lo <= best.count { continue }
      best = lo..<hi
    }
    return best
  }

  /// 共享取段逻辑，不触发发布。调用方校验正文和来源，这里核对时间线与重放输入相同。
  package static func evidence(
    prepared: LiveTranscriptRoute.Prepared, timeline bytes: Data, systemAudio: URL,
    engine: VoiceprintExtractor, allowMultipleSpans: Bool = false
  ) async throws -> [Evidence] {
    guard prepared.speakerFallback == nil,
      prepared.speakerFingerprint == MinutesFingerprint.hex(of: bytes)
    else { throw VoiceprintStore.Error.stale }
    let publication = prepared.publication
    let timeline = try JSONDecoder().decode(SpeakerTimeline.self, from: bytes)
    guard timeline.uncovered.allSatisfy({ $0.t0 >= 0 && $0.t1 > $0.t0 }) else { return [] }
    let reader = try ImportAudioReader(file: systemAudio, primeMethod: .normal)
    var block: [Float] = []
    var result: [Evidence] = []
    let intervals = timeline.intervals.sorted { $0.t0 < $1.t0 }
    var cursor = 0
    for (index, segment) in publication.segments.enumerated() {
      try Task.checkCancellation()
      guard segment.source == .others else { continue }
      guard let slot = timeline.numbers.first(where: { segment.speaker == "发言人 \($0.number)" })?.slot
      else { continue }
      let key = TranscriptSpeakerNaming.overrideKey(
        timestamp: TranscriptPublisher.elapsedLabel(segment.t0), index: index)
      while cursor < intervals.count, intervals[cursor].t1 <= segment.t0 { cursor += 1 }
      let spans = intervals[cursor...].prefix { $0.t0 < segment.t1 }.filter { $0.t1 > segment.t0 }
      var vector: [Float]?
      if allowMultipleSpans || spans.count == 1,
        segment.t1 <= timeline.coveredUntil,
        !timeline.uncovered.contains(where: { $0.t0 < segment.t1 && $0.t1 > segment.t0 }) {
        if let range = cleanSampleRange(spans, slot: slot, sentence: segment.t0..<segment.t1),
          range.lowerBound >= reader.sampleCount - block.count {
          var samples: [Float] = []
          while true {
            let offset = reader.sampleCount - block.count
            let slice = range.clamped(to: offset..<reader.sampleCount)
            samples += block[(slice.lowerBound - offset)..<(slice.upperBound - offset)]
            if reader.sampleCount >= range.upperBound { break }
            try Task.checkCancellation()
            guard let next = try reader.next() else { throw VoiceprintFailure.unavailable }
            block = next
          }
          do { vector = try await engine.extract(mono16k: samples) }
          catch VoiceprintFailure.unavailable { throw VoiceprintFailure.unavailable }
          catch is VoiceprintFailure { vector = nil }
        }
      }
      result.append(Evidence(label: segment.speaker, key: key, vector: vector))
    }
    try Task.checkCancellation()
    return result
  }
}

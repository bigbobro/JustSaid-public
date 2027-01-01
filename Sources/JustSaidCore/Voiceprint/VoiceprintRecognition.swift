import Foundation

/// 无署名库副作用。整号与行的候选互斥，只有写入者能在提交时核对手工状态。
package enum VoiceprintRecognition {
  package enum Verdict: Equatable, Sendable { case insufficient, conflict, match(UUID) }
  package struct Decision: Sendable {
    package internal(set) var labels: [String: UUID] = [:]
    package internal(set) var lines: [String: UUID] = [:]
  }

  private static let rules = VoiceprintQuality.uncalibratedV1
  private static let keeping = VoiceprintKeeping.uncalibratedV1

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
    /// 取不到能认人的声音时，整句听着什么样，一小段一份。只当反证，不当证据。
    package let sounds: [[Float]]
    /// 时间上和它压着的句子。
    let overlapping: Set<String>
    package init(
      label: String, key: String, vector: [Float]?, sounds: [[Float]] = [], overlapping: Set<String> = []
    ) {
      self.overlapping = overlapping
      self.label = label
      self.key = key
      self.vector = vector
      self.sounds = sounds
    }
  }

  /// 会中这个编号写着他，全场听下来有没有相反的证据：有一句认成了另一个登记过的人，
  /// 或者听着明显是别人的句子占到一定比例。取不到声音、分数不够、没听成的都不算。
  static func contradicts(_ rows: [Evidence], profile: VoiceprintProfile, profiles: [VoiceprintProfile]) -> Bool {
    for vector in rows.compactMap(\.vector) {
      if case .match(let id) = evaluate([vector], profiles: profiles), id != profile.id { return true }
    }
    let known = known(profile, rows: rows, profiles: profiles)
    let heard = rows.compactMap { likeness($0, known) }
    let others = heard.count { $0 < keeping.clearlyOther }
    return others > 0 && Double(others) >= keeping.otherShare * Double(heard.count)
  }

  /// 他登记的声音，和本场认出他的句子。登记可能是另一场、另一个麦克风，和哪个像都算像他。
  static func known(_ profile: VoiceprintProfile, rows: [Evidence], profiles: [VoiceprintProfile]) -> [[Float]] {
    let own = rows.compactMap(\.vector).filter { evaluate([$0], profiles: profiles) == .match(profile.id) }
    guard !own.isEmpty, let here = try? VoiceprintFusion.fuse(meetings: [own]) else { return [profile.fused] }
    return [profile.fused, here]
  }

  /// 这一句最不像他的一小段有多像。没听成的句子没有。
  static func likeness(_ row: Evidence, _ known: [[Float]]) -> Float? {
    (row.vector.map { [$0] } ?? row.sounds).map { sound in
      known.map { (try? VoiceprintFusion.cosine(sound, $0)) ?? -1 }.max() ?? -1
    }.min()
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

  /// 仅由本机稿发布后调用，导入的和自己录的都走这里。重放同一发布函数对齐行，不用 Markdown 秒级时间戳切音频。
  package static func imported(
    inputs: ImportInputs, paths: MeetingPaths, fingerprint: String,
    microphone: MicrophoneSpeakers? = nil, mixed: Set<String> = [], snapshot: VoiceprintSnapshot,
    engine: VoiceprintExtractor
  ) async throws -> [Evidence] {
    try await imported(inputs: inputs, paths: paths, fingerprint: fingerprint, microphone: microphone,
      mixed: mixed, snapshot: snapshot, listening: engine)
  }

  static func imported(
    inputs: ImportInputs, paths: MeetingPaths, fingerprint: String,
    microphone: MicrophoneSpeakers? = nil, mixed: Set<String> = [], snapshot: VoiceprintSnapshot,
    listening engine: any VoiceprintListening
  ) async throws -> [Evidence] {
    guard !snapshot.active.isEmpty else { return [] }
    let (prepared, timeline) = try republished(
      inputs: inputs, paths: paths, fingerprint: fingerprint, microphone: microphone)
    return try await evidence(prepared: prepared, timeline: timeline, audio: paths.audio,
      engine: engine, mixed: mixed, allowMultipleSpans: true)
  }

  /// 重算一遍，和发布时的输入、盘上的正文都对得上才用。
  static func republished(
    inputs: ImportInputs, paths: MeetingPaths, fingerprint: String, microphone: MicrophoneSpeakers?
  ) throws -> (LiveTranscriptRoute.Prepared, timeline: Data) {
    let source = try LocalTranscriptInputs.read(
      sentences: paths.localTranscript, speakers: paths.localSpeakers, microphone: microphone)
    let prepared = try LiveTranscriptRoute.prepare(source)
    guard let timeline = source.speakers, prepared.speakerFallback == nil, prepared.fingerprint == inputs.jsonl,
      prepared.speakerFingerprint == inputs.timeline,
      MinutesFingerprint.hex(of: Data(prepared.publication.content.utf8)) == fingerprint,
      try MinutesFingerprint.hex(of: Data(contentsOf: paths.transcript)) == fingerprint
    else { throw VoiceprintStore.Error.stale }
    return (prepared, timeline)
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

  /// 一路的分人结果和录音。
  private struct Track {
    let timeline: SpeakerTimeline
    let intervals: [SpeakerTimeline.Interval]
    var cursor = 0
    var audio: ForwardAudio
    var reference: ForwardAudio?

    init(_ timeline: SpeakerTimeline, file: URL, reference: URL?) {
      self.timeline = timeline
      intervals = timeline.intervals.sorted { $0.t0 < $1.t0 }
      audio = ForwardAudio(file: file)
      self.reference = reference.map(ForwardAudio.init)
    }
  }

  /// 共享取段逻辑，不触发发布。调用方校验正文和来源，这里核对时间线与重放输入相同。
  /// 每句到它来的那一路取声音。选了「只有我」时麦克风里都是「我」，没有编号，不参与。
  /// `mixed` 是有几个字改过人的句子，整句不听，时间和它压着的也不听。
  /// `listening` 是会中写着名字的编号：它们取不到声音的句子也整句听一遍，看是不是别人。
  static func evidence(
    prepared: LiveTranscriptRoute.Prepared, timeline bytes: Data, audio: @Sendable (AudioSource) -> URL,
    engine: any VoiceprintListening, mixed: Set<String> = [], allowMultipleSpans: Bool = false, listening: Set<String> = []
  ) async throws -> [Evidence] {
    guard prepared.speakerFallback == nil, let speakers = prepared.speakers,
      prepared.speakerFingerprint == MinutesFingerprint.hex(of: bytes)
    else { throw VoiceprintStore.Error.stale }
    guard speakers.tracks.allSatisfy({ $0.timeline.uncovered.allSatisfy { $0.t0 >= 0 && $0.t1 > $0.t0 } })
    else { return [] }
    var tracks: [AudioSource: Track] = [:]
    for track in speakers.tracks {
      tracks[track.source] = Track(
        track.timeline, file: audio(track.source), reference: ForwardAudio.reference(for: track.source, in: audio))
    }
    let overlapping = prepared.overlappingKeys
    var result: [Evidence] = []
    for (index, segment) in prepared.publication.segments.enumerated() {
      try Task.checkCancellation()
      guard var track = tracks[segment.source],
        let slot = track.timeline.numbers.first(where: { segment.speaker == "发言人 \($0.number)" })?.slot
      else { continue }
      let timeline = track.timeline
      let key = segment.overrideKey(at: index)
      guard !mixed.contains(key) else { continue }
      let neighbours = overlapping[key] ?? []
      while track.cursor < track.intervals.count, track.intervals[track.cursor].t1 <= segment.t0 { track.cursor += 1 }
      let spans = track.intervals[track.cursor...].prefix { $0.t0 < segment.t1 }.filter { $0.t1 > segment.t0 }
      var vector: [Float]?
      var sounds: [[Float]] = []
      if neighbours.isDisjoint(with: mixed), segment.t1 <= timeline.coveredUntil,
        !timeline.uncovered.contains(where: { $0.t0 < segment.t1 && $0.t1 > segment.t0 }) {
        let clip = allowMultipleSpans || spans.count == 1
          ? cleanSampleRange(spans, slot: slot, sentence: segment.t0..<segment.t1) : nil
        // 有人插话的整句不听，听到的可能是插话的人。
        var whole: Range<Int>?
        if listening.contains(segment.speaker), !spans.isEmpty, spans.allSatisfy({ $0.slot == slot }),
          let start = Int(exactly: (segment.t0 * 16_000).rounded()), let end = Int(exactly: (segment.t1 * 16_000).rounded()) {
          whole = start..<end
        }
        if let range = whole ?? clip, let samples = try track.audio.read(range) {
          if let clip {
            guard clip.upperBound <= range.lowerBound + samples.count else { throw VoiceprintFailure.unavailable }
            let own = samples[(clip.lowerBound - range.lowerBound)..<(clip.upperBound - range.lowerBound)]
            let reference = try track.reference?.read(clip, padded: true)
            // 该对照却读不到对照的，不用这一段。
            if track.reference == nil || reference != nil {
              do { vector = try await engine.vector(mono16k: Array(own), reference: reference) }
              catch VoiceprintFailure.unavailable { throw VoiceprintFailure.unavailable }
              catch is VoiceprintFailure { vector = nil }
            }
          }
          if vector == nil, whole != nil { sounds = try await engine.sounds(mono16k: samples) }
        }
      }
      tracks[segment.source] = track
      result.append(Evidence(label: segment.speaker, key: key, vector: vector, sounds: sounds, overlapping: neighbours))
    }
    try Task.checkCancellation()
    return result
  }
}

/// 一路录音，用到才打开，只顺着读一遍。
struct ForwardAudio {
  private let file: URL
  private var reader: ImportAudioReader?
  private var block: [Float] = []

  init(file: URL) { self.file = file }

  /// 麦克风里可能有外放的回声，取麦克风的声音时拿电脑里的声音对照：同一刻那边有人说话就不用这一段。
  static func reference(for source: AudioSource, in audio: (AudioSource) -> URL) -> URL? {
    let system = audio(.others)
    return source == .me && FileManager.default.fileExists(atPath: system.path) ? system : nil
  }

  /// 已经读过去的取不回来，返回 nil。录音比要的短，返回读得到的；`padded` 时补静音到一样长。
  mutating func read(_ range: Range<Int>, padded: Bool = false) throws -> [Float]? {
    let reader = try reader ?? ImportAudioReader(file: file, primeMethod: .normal)
    self.reader = reader
    guard range.lowerBound >= reader.sampleCount - block.count else { return nil }
    var samples: [Float] = []
    while true {
      let offset = reader.sampleCount - block.count
      let slice = range.clamped(to: offset..<reader.sampleCount)
      samples += block[(slice.lowerBound - offset)..<(slice.upperBound - offset)]
      if reader.sampleCount >= range.upperBound { return samples }
      try Task.checkCancellation()
      guard let next = try reader.next() else {
        return padded ? samples + [Float](repeating: 0, count: range.count - samples.count) : samples
      }
      block = next
    }
  }
}

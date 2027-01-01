import CryptoKit
import Foundation
import Synchronization

/// 合成验收只代替模型。取音、挑段、复核和存盘走同一路。
protocol EnrollmentAudition: Actor {
  func audition(mono16k: [Float], reference: [Float]?) throws -> (vector: [Float]?, passed: Bool)
}
/// 认人时听一段声音。合成验收同样只代替模型。
protocol VoiceprintListening: Actor {
  func vector(mono16k: [Float], reference: [Float]?) throws -> [Float]
  func sounds(mono16k: [Float]) throws -> [[Float]]
  func sound(mono16k: [Float]) throws -> SelfVoiceQuestion.Sound?
  func voiced(mono16k: [Float]) throws -> [Float]
  func embedding(voiced: [Float]) throws -> [Float]
  func audition(mono16k: [Float], reference: [Float]?) throws -> (vector: [Float]?, passed: Bool)
}
extension VoiceprintExtractor: EnrollmentAudition {}
extension VoiceprintExtractor: VoiceprintListening {
  func vector(mono16k samples: [Float], reference: [Float]?) throws -> [Float] {
    try extract(mono16k: samples, reference: reference)
  }
}

/// 一次选段。调用方只能用这次的 ID 操作，不能自行指定录音、时间或昵称。
package struct EnrollmentSelection: Sendable {
  package struct Candidate: Identifiable, Sendable {
    package let id = UUID()
    package let range: Range<Double>
    package let lineIndex: Int
    // AAC 再解码的浮点低位可能不同。只保留已通过筛选的短窗，试听和复检共用。
    fileprivate let samples: [Float]
    fileprivate let reference: [Float]?
  }

  package struct Preview: Sendable {
    package let range: Range<Double>
    /// 16 kHz 单声道。播放结束或取消时释放租约。
    package let samples: [Float]
    package let lease: MeetingAudioReadLease
  }

  package enum Error: Swift.Error { case needsName, invalidSelection, outdated(UUID) }
  package let nickname: String
  package let person: UUID?
  package let candidates: [Candidate]
  package private(set) var selected: [Candidate] = []
  private let source: AcquaintanceEnrollment
  private let meetings: MeetingStore
  private let store: VoiceprintStore
  private let extractor: any EnrollmentAudition
  private let audio: [Recording]

  // 复制出的异步操作持有当时的版本。换段使所有先前版本失效。
  private final class Revision: Sendable {
    let current = Mutex(0)
  }
  private let revision = Revision()
  private var version = 0

  private mutating func advance() throws {
    let previous = version
    version = try revision.current.withLock { value in
      guard value == previous else { throw VoiceprintStore.Error.stale }
      value += 1
      return value
    }
  }

  private func validate() throws {
    try Task.checkCancellation()
    guard revision.current.withLock({ $0 == version }), audio.allSatisfy(\.current)
    else { throw VoiceprintStore.Error.stale }
  }

  /// 选段开始与提交前在锁外分块核对原文件，试听与写锁内只查文件代次。
  private struct Recording: Sendable {
    let url: URL
    let stamp: CompletenessScanInputs.FileStamp
    let digest: SHA256.Digest

    init(_ url: URL) throws {
      guard let stamp = CompletenessScanInputs.FileStamp(url) else { throw VoiceprintStore.Error.stale }
      self.url = url
      self.stamp = stamp
      digest = try Self.hash(url)
      guard current else { throw VoiceprintStore.Error.stale }
    }

    var current: Bool { stamp == CompletenessScanInputs.FileStamp(url) }

    func verify() throws {
      guard current, try Self.hash(url) == digest, current else { throw VoiceprintStore.Error.stale }
    }

    private static func hash(_ url: URL) throws -> SHA256.Digest {
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var hash = SHA256()
      while try autoreleasepool(invoking: {
        try Task.checkCancellation()
        guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
        hash.update(data: data)
        return true
      }) {}
      return hash.finalize()
    }
  }

  @concurrent package static func prepare(paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    label: String, meetings: MeetingStore, store: VoiceprintStore, engine: @Sendable () async throws -> VoiceprintExtractor
  ) async throws -> Self {
    try await prepare(paths: paths, meetingID: meetingID, fingerprint: fingerprint,
      label: label, meetings: meetings, store: store, extractor: try await engine())
  }

  @concurrent static func prepare(paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    label: String, meetings: MeetingStore, store: VoiceprintStore,
    extractor: @autoclosure @Sendable () async throws -> any EnrollmentAudition
  ) async throws -> Self {
    let snapshot = try await store.namedSnapshot()
    // 旧版本声音怎么选段都加不进去，先说这一条，再加载模型和取样。读不到署名时由下面取样照常报错。
    if let names = try? meetings.readLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint),
      let person = EnrollmentScope.person(for: label, in: names),
      let profile = snapshot.profiles.first(where: { $0.id == person }),
      !profile.isSelf, !profile.deletionPending, !profile.compatible
    { throw Error.outdated(person) }
    let extractor = try await extractor()
    let source = try await AcquaintanceEnrollment.prepare(paths: paths, meetingID: meetingID,
      fingerprint: fingerprint, label: label, meetings: meetings, snapshot: snapshot, selecting: true)
    guard let scope = source.scope else { throw VoiceprintStore.Error.stale }
    let nickname: String
    if let person = scope.person {
      if let profile = snapshot.profiles.first(where: { $0.id == person }) {
        guard !profile.isSelf, !profile.deletionPending else { throw VoiceprintStore.Error.invalid }
        guard profile.compatible else { throw Error.outdated(person) }
        nickname = profile.nickname
      } else {
        guard scope.automaticLabel == nil, let entry = try store.roster.load().people.first(where: { $0.id == person })
        else { throw VoiceprintStore.Error.stale }
        nickname = entry.name
      }
    } else {
      nickname = scope.nickname
    }
    guard nickname != TranscriptSpeakerNaming.selfSpeakerLabel, !nickname.isEmpty else { throw Error.needsName }
    // 沿用名册已有的唯一无声音记录，仅决定落档 ID，不用来扩展取样范围。
    let owner: UUID? = if let person = scope.person { person } else { await store.silentPerson(named: nickname) }
    let lease = try source.playbackLease(meetings: meetings)
    defer { lease.release() }
    let audio = try [source.file, source.reference].compactMap { $0 }.map(Recording.init)
    let result = try await source.audition(extractor)
    let clips = try result.sampling.recommendations()
    let candidates = try clips.map { clip in
      guard let index = source.ranges.firstIndex(of: clip.range),
        let line = source.lineIndices[clip.range]
      else { throw VoiceprintStore.Error.stale }
      return Candidate(range: clip.range, lineIndex: line, samples: result.samples[index],
        reference: result.others?[index])
    }
    try await store.withCurrentGeneration(source.generation) {
      try source.validateEnrollment(meetings: meetings)
    }
    guard audio.allSatisfy(\.current) else { throw VoiceprintStore.Error.stale }
    return Self(nickname: nickname, person: owner, candidates: candidates, source: source,
      meetings: meetings, store: store, extractor: extractor, audio: audio)
  }

  package var canConfirm: Bool {
    let frames = selected.reduce(0) { $0 + (($1.range.upperBound - $1.range.lowerBound) * 16_000).rounded() }
    return frames >= VoiceprintQuality.uncalibratedV1.clipSeconds * 16_000
  }

  package mutating func add(_ id: UUID) throws {
    guard selected.count < VoiceprintSampling.clips, !selected.contains(where: { $0.id == id }),
      let clip = candidates.first(where: { $0.id == id }) else { throw Error.invalidSelection }
    try advance()
    selected.append(clip)
  }

  package mutating func replace(_ id: UUID, with next: UUID) throws {
    guard let index = selected.firstIndex(where: { $0.id == id }),
      !selected.contains(where: { $0.id == next }), let clip = candidates.first(where: { $0.id == next })
    else { throw Error.invalidSelection }
    try advance()
    selected[index] = clip
  }

  package mutating func remove(_ id: UUID) {
    guard let index = selected.firstIndex(where: { $0.id == id }), (try? advance()) != nil else { return }
    selected.remove(at: index)
  }

  @concurrent package func preview(_ id: UUID) async throws -> Preview {
    guard let clip = candidates.first(where: { $0.id == id }) else { throw Error.invalidSelection }
    let lease = try source.playbackLease(meetings: meetings)
    try validate()
    try await store.withCurrentGeneration(source.generation) {
      try source.validateEnrollment(meetings: meetings)
    }
    try validate()
    return Preview(range: clip.range, samples: clip.samples, lease: lease)
  }

  /// 仅由用户确认后调用。重新质检选中的每一段，任何一段不再合格都拒绝整次提交。
  @concurrent package func confirm(addingTo id: UUID?) async throws -> UUID {
    guard canConfirm else { throw Error.invalidSelection }
    try validate()
    let chosen = source.limited(to: selected.map(\.range))
    let lease = try chosen.playbackLease(meetings: meetings)
    defer { lease.release() }
    try await store.withCurrentGeneration(source.generation) {}
    let sampling = try await chosen.screen(extractor, samples: selected.map(\.samples),
      others: selected.map(\.reference))
    let clips = try sampling.choose().clips
    guard clips.count == selected.count else { throw VoiceprintStore.Error.insufficient }
    try validate()
    for recording in audio { try recording.verify() }
    let meeting = VoiceprintMeeting(meetingID: source.meetingID, date: source.date,
      track: source.track == .me ? .microphone : .system, ranges: chosen.ranges,
      vector: try VoiceprintFusion.fuse(meetings: [clips.map(\.vector)]))
    return try await store.saveAcquaintance(meeting, nickname: nickname, addingTo: id,
      person: id == nil ? person : nil, source: chosen, meetings: meetings, validateSelection: { try validate() })
  }
}

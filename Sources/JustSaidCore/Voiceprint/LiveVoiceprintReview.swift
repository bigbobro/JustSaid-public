import Foundation
import Observation
import Synchronization

/// 速记稿或本机稿发布后还欠的那次声音核对，记在本机（`MeetingStore.voiceprintReviews`）。没有名字、档案和分数。
package struct VoiceprintReviewDebt: Codable, Equatable, Sendable {
  /// 先欠的先核，重开 App 后仍按它排。
  let order: Int64
  /// 欠的是哪一份转写。
  let fingerprint: String
  /// 真的核失败过几次。正常退出和为录音让开不算。
  package internal(set) var failures = 0
  /// 开核前记下，停手时撤掉。启动时还在，就是上次核到一半 App 没了，算一次失败。
  package internal(set) var hasStarted = false
  /// 逐句的名字已经写好，只差合起来认。以前记的没有这一项。
  package internal(set) var hasNamedSentences: Bool? = nil
}

extension VoiceprintReviewDebt {
  init(fingerprint: String) {
    self.init(order: Int64(Date().timeIntervalSince1970 * 1_000_000), fingerprint: fingerprint)
  }
}

/// 散会后从原音频重新核一次是谁。一次一场，先来先做；录音时让开，电脑忙或发烫就等。
/// 本机重转和导入的稿子由 `VoiceprintImportQueue` 先逐句认，剩下的也在这里做。
@MainActor @Observable
package final class LiveVoiceprintReview {
  package static let shared: LiveVoiceprintReview = .init()

  /// 验证从这里换掉本机的档案库、模型、负载和诊断账本。
  struct Environment: Sendable {
    var store = VoiceprintStore.shared
    var isBusy: @Sendable () -> Bool = LiveVoiceprintQueue.busy
    var isHot: @Sendable () -> Bool = VoiceprintImportQueue.isHot
    var hasModel: @Sendable () -> Bool = VoiceprintExtractor.isInstalled
    var makeEngine: @Sendable () throws -> any VoiceprintListening = { try VoiceprintExtractor.installed() }
    var beforeCommit: @Sendable () async -> Void = {}
    var importsSettled: @Sendable () async -> Void = { await VoiceprintImportQueue.shared.settled() }
    var pause: Duration = .seconds(5)
    var ledger = DiagnosticEventLedger.shared
  }

  private struct Job: Sendable {
    let meeting: MeetingStore
    let dictionary: DictionaryStore
    let paths: MeetingPaths
    let meetingID: UUID
    var id: String { paths.directory.standardizedFileURL.path }
  }

  /// 逐句认名先写，不等后面一步。合起来认较慢，被打断了只重做这一步。
  enum Step { case sentences, pooled }

  private enum Outcome { case settled, failed, yielded }

  private nonisolated static let maximumFailures = 3

  private struct Progress: Sendable {
    var isQuitting = false
    var current: (meeting: MeetingStore, id: UUID)?
  }
  /// 记「开始了」和退出时撤掉走同一把锁，退出以后不会再记上。
  private nonisolated static let progress = Mutex(Progress())

  private var running: Job?
  private var waiting: [Job] = []
  @ObservationIgnored var environment = Environment()
  @ObservationIgnored private var attempt: Task<Void, Never>?
  @ObservationIgnored private var isRecording = false
  @ObservationIgnored private var library: (meeting: MeetingStore, dictionary: DictionaryStore)?

  var isRunning: Bool { running != nil }

  /// 这场在排队或正在核。只说接下来会做的，模型没装时留着的标记不算。
  package func isPending(_ paths: MeetingPaths) -> Bool {
    let id = paths.directory.standardizedFileURL.path
    return running?.id == id || waiting.contains { $0.id == id }
  }

  // MARK: 什么时候做

  /// 发布前问一次：有启用的熟人才欠。调用方和正文同一把锁记下，记完再排队看忙不忙。
  func debt(transcript: String) async -> VoiceprintReviewDebt? {
    guard VoiceprintMode.current.includesAcquaintances,
      let snapshot = try? await environment.store.snapshot(), !snapshot.acquaintances.isEmpty
    else { return nil }
    return VoiceprintReviewDebt(
      fingerprint: MinutesFingerprint.hex(of: Data(transcript.utf8)))
  }

  func enqueue(meeting: MeetingStore, dictionary: DictionaryStore, paths: MeetingPaths, meetingID: UUID) {
    add(Job(meeting: meeting, dictionary: dictionary, paths: paths, meetingID: meetingID))
  }

  /// 把欠下的都接着排上。启动、接上盘和录音结束时调用。没有欠的就不读会议目录。
  @discardableResult
  package func resume(meeting: MeetingStore, dictionary: DictionaryStore) -> Task<Void, Never> {
    library = (meeting, dictionary)
    let environment = environment
    return Task {
      let owed = await Task.detached(priority: .utility) { () -> [MeetingRecord] in
        let owed = Self.owed(in: meeting)
        // 模型没装的先留着，不排进来，免得会议页一直说还没核完。
        return owed.isEmpty || !environment.hasModel() ? [] : owed
      }.value
      for record in owed where !isPending(record.paths) {
        waiting.append(
          Job(meeting: meeting, dictionary: dictionary, paths: record.paths, meetingID: record.metadata.id))
      }
      pump()
    }
  }

  /// 打开了这场会：还欠着就排到最前。不打断正在核的那场。
  package func open(meeting: MeetingStore, dictionary: DictionaryStore, paths: MeetingPaths, meetingID: UUID) {
    let job = Job(meeting: meeting, dictionary: dictionary, paths: paths, meetingID: meetingID)
    guard running?.id != job.id else { return }
    guard !isPending(paths) else { return add(job, first: true) }
    let environment = environment
    Task {
      let owes = await Task.detached(priority: .utility) {
        meeting.voiceprintReviews()[meetingID.uuidString] != nil && environment.hasModel()
      }.value
      if owes, running?.id != job.id { add(job, first: true) }
    }
  }

  func recordingChanged(_ busy: Bool) {
    guard busy != isRecording else { return }
    isRecording = busy
    if busy {
      attempt?.cancel()
    } else {
      if let library { resume(meeting: library.meeting, dictionary: library.dictionary) }
      pump()
    }
  }

  /// App 正常退出前同步调用：撤掉「开始了」，下次启动不当成崩溃。
  package nonisolated static func willQuit() {
    progress.withLock {
      $0.isQuitting = true
      guard let (meeting, id) = $0.current else { return }
      try? meeting.editVoiceprintReviews { $0[id.uuidString]?.hasStarted = false }
    }
  }

  // MARK: 一次一场

  private func add(_ job: Job, first: Bool = false) {
    if first {
      waiting.removeAll { $0.id == job.id }
      waiting.insert(job, at: 0)
    } else if !waiting.contains(where: { $0.id == job.id }) {
      waiting.append(job)
    }
    pump()
  }

  private func pump() {
    guard !isRecording, attempt == nil, !waiting.isEmpty else { return }
    let environment = environment
    attempt = Task.detached(priority: .utility) { [self] in
      // 忙或发烫就等，不放弃。这时还没选定哪一场，打开别的会仍能提到前面。
      while !Task.isCancelled, environment.isBusy() || environment.isHot() { try? await Task.sleep(for: environment.pause) }
      await environment.importsSettled()
      guard let job = await take() else { return }
      await finish(job, Self.run(job, environment))
    }
  }

  private func take() -> Job? {
    guard !Task.isCancelled, !waiting.isEmpty else {
      attempt = nil
      pump()
      return nil
    }
    let job = waiting.removeFirst()
    running = job
    return job
  }

  private func finish(_ job: Job, _ outcome: Outcome) {
    running = nil
    attempt = nil
    switch outcome {
    case .settled: pump()
    case .failed: add(job)
    case .yielded: add(job, first: true)
    }
  }

  private nonisolated static func run(_ job: Job, _ environment: Environment) async -> Outcome {
    let (meeting, paths, id) = (job.meeting, job.paths, job.meetingID)
    // 盘断开、还在转写、文件夹混了两场会、档案库打不开：现在做不了，标记原样留着。
    guard let debt = meeting.voiceprintReviews()[id.uuidString], meeting.fileOfAnotherMeeting(at: paths) == nil,
      let transcript = try? meeting.readTranscriptSnapshot(at: paths), transcript.metadata.id == id,
      transcript.metadata.status != .processing, let snapshot = try? await environment.store.snapshot()
    else { return .settled }
    // 换了稿、录音或分人记录没了、没有启用的熟人：再也核不成，清掉。
    guard !snapshot.acquaintances.isEmpty, [.liveTranscript, .localOffline].contains(transcript.verifiedSource),
      transcript.transcriptFingerprint == debt.fingerprint,
      FileManager.default.fileExists(atPath: paths.systemAudio.path),
      let source = try? LocalTranscriptInputs.load(paths, metadata: transcript.metadata),
      let prepared = try? LiveTranscriptRoute.prepare(source), prepared.speakerFallback == nil,
      let timeline = prepared.speakerFingerprint,
      MinutesFingerprint.hex(of: Data(prepared.publication.content.utf8)) == debt.fingerprint
    else {
      replace(debt, of: id, with: nil, in: meeting)
      return .settled
    }
    let inputs = transcript.verifiedSource == .localOffline
      ? VoiceprintRecognition.ImportInputs(jsonl: prepared.fingerprint, timeline: timeline) : nil
    // 固定会让 App 崩的录音不能每次启动都再崩一次。
    guard !debt.hasStarted else { return fail(debt, of: id, in: meeting, ledger: environment.ledger) }
    guard var current = begin(debt, of: id, in: meeting) else { return .settled }
    defer { progress.withLock { $0.current = nil } }
    guard let engine = try? environment.makeEngine() else {
      replace(current, of: id, with: debt, in: meeting)
      return .settled
    }
    let roster = Set(((try? job.dictionary.loadEntries()) ?? []).flatMap(\.allSpokenForms))
    do {
      for step in current.hasNamedSentences == true ? [Step.pooled] : [.sentences, .pooled] {
        try Task.checkCancellation()
        try await review(step, prepared: prepared, inputs: inputs, meeting: meeting, paths: paths, meetingID: id,
          snapshot: snapshot, store: environment.store, engine: engine, roster: roster,
          beforeCommit: environment.beforeCommit)
        guard step == .sentences else { continue }
        var named = current
        named.hasNamedSentences = true
        guard replace(current, of: id, with: named, in: meeting) else { throw VoiceprintStore.Error.stale }
        current = named
      }
      replace(current, of: id, with: nil, in: meeting)
      return .settled
    } catch {
      guard !Task.isCancelled else {
        var rested = current
        rested.hasStarted = false
        replace(current, of: id, with: rested, in: meeting)
        return .yielded
      }
      return fail(current, of: id, in: meeting, ledger: environment.ledger)
    }
  }

  // MARK: 欠账

  private nonisolated static func begin(
    _ debt: VoiceprintReviewDebt, of id: UUID, in meeting: MeetingStore
  ) -> VoiceprintReviewDebt? {
    progress.withLock {
      var started = debt
      started.hasStarted = true
      guard !$0.isQuitting, replace(debt, of: id, with: started, in: meeting) else { return nil }
      $0.current = (meeting, id)
      return started
    }
  }

  private nonisolated static func fail(
    _ debt: VoiceprintReviewDebt, of id: UUID, in meeting: MeetingStore, ledger: DiagnosticEventLedger
  ) -> Outcome {
    var failed = debt
    failed.hasStarted = false
    failed.failures += 1
    guard failed.failures >= maximumFailures else {
      return replace(debt, of: id, with: failed, in: meeting) ? .failed : .settled
    }
    if replace(debt, of: id, with: nil, in: meeting) {
      ledger.append(
        event: "voiceprint.reviewAbandoned", severity: .notice, source: "LiveVoiceprintReview",
        fields: .init(
          family: "audio", operation: "voiceprintReview",
          meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: id),
          attempt: failed.failures, stage: "postMeeting", outcome: "abandoned"))
    }
    return .settled
  }

  /// 只动刚读到的那一条。核的时候又发布了一遍，新欠的要留着。
  @discardableResult
  private nonisolated static func replace(
    _ old: VoiceprintReviewDebt, of id: UUID, with new: VoiceprintReviewDebt?, in meeting: MeetingStore
  ) -> Bool {
    (try? meeting.editVoiceprintReviews {
      guard $0[id.uuidString] == old else { throw VoiceprintStore.Error.stale }
      $0[id.uuidString] = new
    }) != nil
  }

  /// 还欠着的会议，先欠的在前。会议删了、换了稿的顺手清掉，在另一台删了或换了再同步过来也一样。
  private nonisolated static func owed(in meeting: MeetingStore) -> [MeetingRecord] {
    let debts = meeting.voiceprintReviews().sorted { $0.value.order < $1.value.order }
    guard !debts.isEmpty, meeting.isStorageReachable() else { return [] }
    let listing = meeting.meetingListing()
    // 完整读过一遍、哪里都没有，才算删了。目录读不到、有一场打不开、或混了两场会时不下结论。
    let isWhole = listing.unreadable == 0 && (listing.complete || !listing.records.isEmpty)
      && !listing.records.contains { meeting.fileOfAnotherMeeting(at: $0.paths) != nil }
    return debts.compactMap { key, debt in
      guard let id = UUID(uuidString: key) else { return nil }
      let copies = listing.records.filter { $0.metadata.id == id }
      if let record = copies.first(where: { $0.metadata.transcriptSource?.transcriptFingerprint == debt.fingerprint }) {
        return record
      }
      if !copies.isEmpty || isWhole {
        // 正核着的那头会改「开始了」和次数。只要还是这一笔就清，又发布出来的新一笔留着。
        try? meeting.editVoiceprintReviews { if $0[key]?.order == debt.order { $0[key] = nil } }
      }
      return nil
    }
  }

  /// `inputs` 是本机稿发布时的输入；会中速记稿没有。
  nonisolated static func review(_ step: Step, prepared: LiveTranscriptRoute.Prepared,
    inputs: VoiceprintRecognition.ImportInputs? = nil, meeting: MeetingStore,
    paths: MeetingPaths, meetingID: UUID, snapshot: VoiceprintSnapshot,
    store: VoiceprintStore, engine: any VoiceprintListening, roster: Set<String> = [],
    beforeCommit: @Sendable () async -> Void = {}
  ) async throws {
    let fingerprint = MinutesFingerprint.hex(of: Data(prepared.publication.content.utf8))
    let lease = try meeting.acquireAudioReadLease(at: paths)
    defer { lease.release() }
    let audio = await LocalOfflineAudio.tracks(at: paths)
    guard !audio.isEmpty else { throw VoiceprintFailure.unavailable }
    let speakers = inputs == nil ? paths.liveSpeakers : paths.localSpeakers
    let timeline = try Data(contentsOf: speakers)
    let names = try meeting.readLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint)
    func ready() async throws {
      try Task.checkCancellation()
      guard audio.allSatisfy({ $0.matches(paths) }), try Data(contentsOf: speakers) == timeline else { throw VoiceprintStore.Error.stale }
      await beforeCommit()
    }
    switch step {
    case .sentences:
      let shown = names.automaticLabels.filter { $0.value.source == LocalSpeakerNames.duringMeeting }
      let evidence = try await VoiceprintRecognition.evidence(prepared: prepared, timeline: timeline,
        audio: paths.audio, engine: engine, mixed: names.mixedLines, allowMultipleSpans: inputs != nil, listening: Set(shown.keys))
      try await ready()
      try await store.commit(evidence, snapshot: snapshot, meeting: meeting, paths: paths,
        meetingID: meetingID, fingerprint: fingerprint, inputs: inputs, roster: roster)
    case .pooled:
      // 本机稿里可能有本人，也参加比较，免得把他认成熟人。会中速记的本人在麦克风那一路。
      let pooled = try await VoiceprintRecognition.pooled(prepared: prepared, source: .others,
        audio: paths.systemAudio, profiles: inputs == nil ? snapshot.acquaintances : snapshot.active, mixed: names.mixedLines, engine: engine)
      try await ready()
      try await store.fill(pooled, snapshot: snapshot, meeting: meeting, paths: paths,
        meetingID: meetingID, fingerprint: fingerprint, inputs: inputs, roster: roster)
    }
  }
}

extension VoiceprintStore {
  /// 会中现在写着的名字，每变一次存一次。和忘记、手改同一个写入者，已忘记的不会写回去。
  func saveLiveNames(meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID, names: [Int: UUID]) throws {
    let current = try snapshot()
    let aliases = current.profileAliases
    let labels = names.compactMap { number, id in
      current.acquaintances.first { $0.id == (aliases[id] ?? id) }.map {
        ("发言人 \(number)", LocalSpeakerNames.Automatic(profileID: id, source: LocalSpeakerNames.duringMeeting,
          generation: current.generation, modelVersion: $0.modelVersion))
      }
    }
    try meeting.saveLiveNames(at: paths, meetingID: meetingID, labels: Dictionary(uniqueKeysWithValues: labels),
      roster: try? roster.load())
  }

  /// 与忘记共用同一个写入者，已忘记的 ID 不能由迟到的拒绝重新写回。
  func saveLiveCorrection(meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID,
    number: Int, nickname: String?, person: UUID? = nil, rejected: UUID?
  ) throws {
    guard (1...8).contains(number) else { throw Error.invalid }
    if let rejected {
      guard try snapshot().profiles.contains(where: { ($0.id == rejected || $0.previousIDs?.contains(rejected) == true) && !$0.deletionPending })
      else { throw Error.stale }
    }
    try meeting.saveLiveCorrection(at: paths, meetingID: meetingID,
      label: "发言人 \(number)", nickname: nickname, person: person, rejected: rejected)
  }
}

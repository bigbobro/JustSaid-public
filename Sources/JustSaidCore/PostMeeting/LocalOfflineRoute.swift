import Combine
import Foundation

public enum LocalOfflineProgress: Equatable, Sendable {
  case queued
  case waitingForRecording
  case running(percent: Int)
}

/// AVFoundation 在准入前异步读轨道。同步准入及发布时只需核对同一份文件。
public struct LocalOfflineAudio: Equatable, Sendable {
  private let file: URL
  private let inode: UInt64
  private let size: UInt64
  private let modified: Date

  private init?(_ url: URL) {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let inode = attributes[.systemFileNumber] as? UInt64,
      let size = attributes[.size] as? UInt64, size > 0,
      let modified = attributes[.modificationDate] as? Date
    else { return nil }
    self.file = url.standardizedFileURL
    self.inode = inode
    self.size = size
    self.modified = modified
  }

  public static func probe(at paths: MeetingPaths) async -> Self? {
    guard let input = Self(paths.systemAudio),
      await PostMeetingAudioCompressor.hasReadableAudioTrack(at: paths.systemAudio)
    else { return nil }
    return input
  }

  func matches(_ paths: MeetingPaths) -> Bool { Self(paths.systemAudio) == self }
}

package struct LocalOfflinePending: Codable, Equatable, Sendable {
  let id: UUID
  let order: Int64
  package var running: Bool
  let previousFingerprint: String?
}

/// 每轮从设置与资产管理器重新取值。导入固定使用 Qwen，与本场会中速记渠道无关。
public struct LocalOfflinePlan: Sendable {
  let models: URL
  package let pro: URL?
  package let speakers: SpeakerDiarizationPlan?
  let requested: Bool
  package var ortConfig = OnnxRuntimeSessionConfig.bundledFileURL

  @MainActor
  public init(assets: LocalModelAssetManager, proEnabled: Bool, speakersEnabled: Bool) {
    models = assets.modelsRoot
    if case .pro(let url) = assets.liveProPlan(
      proModeEnabled: proEnabled, liveProviderID: LocalModelKnownIDs.qwenProvider)
    { pro = url } else { pro = nil }
    requested = speakersEnabled
    speakers = assets.speakerDiarizationPlan(enabled: speakersEnabled)
  }
}

package enum LocalOfflineRoute {
  static func rejection(
    _ snapshot: MeetingTranscriptSnapshot, at paths: MeetingPaths, audio: LocalOfflineAudio?,
    running: Bool = false
  ) -> PostMeetingStartRejection? {
    let metadata = snapshot.metadata
    guard metadata.importedRecording == true else { return .notImportedRecording }
    if metadata.finalized { return .finalized }
    if metadata.status == .recording { return .recording }
    if PostMeetingRecoveryBinding(metadata: metadata) != nil { return .pendingCloudRecovery }
    if (metadata.status == .processing) != running { return .processing }
    if snapshot.transcriptFingerprint != nil, snapshot.verifiedSource != .localOffline {
      return .existingTranscript
    }
    guard audio?.matches(paths) == true else { return .unreadableAudio }
    return nil
  }

  struct Request: Sendable {
    let paths: MeetingPaths
    let audio: LocalOfflineAudio
    let initial: MeetingMetadata
    let pending: LocalOfflinePending
    let lease: MeetingAudioReadLease

    // 只清理本次准入的临时目录。重转时上一份已发布的两份旁路直到成功一直可读。
    var staging: MeetingPaths { LocalOfflineRoute.staging(paths, pending) }

    func validate(_ store: MeetingStore, running: Bool) throws {
      guard let latest = try? store.readTranscriptSnapshot(at: paths),
        PostMeetingRecoveryRun(latest.metadata) == PostMeetingRecoveryRun(initial),
        latest.metadata.localOfflinePending?.id == pending.id,
        latest.metadata.localOfflinePending?.running == running,
        latest.metadata.postMeetingRecoveryJobs == initial.postMeetingRecoveryJobs,
        latest.metadata.postMeetingPendingSubmissions == initial.postMeetingPendingSubmissions,
        latest.metadata.transcriptSource == initial.transcriptSource,
        latest.transcriptFingerprint == pending.previousFingerprint,
        rejection(latest, at: paths, audio: audio, running: running) == nil
      else { throw LiveTranscriptUnavailable.inputsChanged }
    }

    func begin(_ store: MeetingStore) throws {
      try store.synchronized {
        try validate(store, running: false)
        try store.mutateMetadata(at: paths) {
          $0.localOfflinePending?.running = true
          $0.status = .processing
          $0.clearPostMeetingFailureBanner()
          $0.postMeetingStageHistory = nil
          $0.postMeetingRunIntent = nil
          $0.appendPostMeetingStage("processingStarted", detail: TranscriptSource.localOffline)
        }
      }
    }

    func settle(_ store: MeetingStore, requeue: Bool = false, error: Error? = nil) throws {
      try store.synchronized {
        let current: MeetingMetadata
        do { current = try store.read(from: paths) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        guard current.localOfflinePending?.id == pending.id, current.id == initial.id else { return }
        // 解码期间若已换稿，只结清本轮标记，不把旧结果挂到新稿上。
        let noWords = (error as? LiveTranscriptUnavailable) == .noWords
          && (try? validate(store, running: true)) != nil
        let failure = error as? LocalOfflineTranscription.Failure
        try store.mutateMetadata(at: paths) {
          if requeue {
            $0.localOfflinePending?.running = false
          } else {
            $0.localOfflinePending = nil
            $0.localOfflineInterruptions = nil
            if noWords { $0.localOfflineNoWords = true }
            if failure != nil { $0.localOfflineNoWords = nil }
          }
          if $0.status == .processing && $0.startedFromLocalTranscript {
            $0.status = pending.previousFingerprint == nil ? .interrupted : .completed
          }
        }
        if let failure, !current.finalized, current.status != .recording,
          PostMeetingRecoveryBinding(metadata: current) == nil
        {
          try store.failPostMeetingProcessing(
            reason: failure.localizedDescription, at: paths, ifCurrentRun: PostMeetingRecoveryRun(initial))
        }
      }
    }

    @concurrent
    func prepare(
      plan: LocalOfflinePlan, pipeline: PostMeetingPipeline, ledger: DiagnosticEventLedger,
      beforeDecode: (@Sendable () -> Void)?, progress: AsyncStream<LocalOfflineTranscription.Progress>.Continuation
    ) async throws -> Result {
      let start = ContinuousClock.now
      let worker = LocalOfflineTranscription(
        models: plan.models, ortConfig: plan.ortConfig, ledger: ledger,
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: initial.id))
      let summary = try await worker.run(
        file: paths.systemAudio, language: initial.language, proModel: plan.pro,
        diarization: plan.requested ? .requested(plan.speakers) : .off,
        output: staging.directory, progress: progress)
      try Task.checkCancellation()
      let prepared = try pipeline.prepareLocalTranscript(
        transcript: staging.localTranscript, speakerFile: staging.localSpeakers,
        meetingID: initial.id, beforeDecode: beforeDecode, diagnosticLedger: ledger)
      let engine = summary.transcriber
      let source = TranscriptSource(
        kind: TranscriptSource.localOffline, provider: engine.providerID, model: engine.displayName)
      return Result(
        prepared: prepared, source: source, started: start,
        speakers: prepared.speakerFallback == nil ? summary.speakers : nil)
    }

    func publish(_ result: Result, store: MeetingStore) throws {
      try store.synchronized {
        try validate(store, running: true)
        let speakers = try? Data(contentsOf: staging.localSpeakers)
        guard let bytes = try? Data(contentsOf: staging.localTranscript),
          MinutesFingerprint.hex(of: bytes) == result.prepared.fingerprint,
          speakers.map(MinutesFingerprint.hex) == result.prepared.speakerFingerprint
        else { throw LiveTranscriptUnavailable.inputsChanged }
        let history = TranscriptHistoryWriter(paths: paths, fileManager: .default)
        try history.requireMissingOrRegular(paths.localTranscript)
        try history.requireMissingOrRegular(paths.localSpeakers)
        _ = try TranscriptPublisher.write(
          result.prepared.publication, source: result.source, at: paths, meetingStore: store)
        try complete(at: paths, store: store, text: bytes, speakers: speakers, summary: result.speakers)
      }
    }
  }

  /// 正文和来源已经发布。两份旁路在暂存中保留到最后一次 metadata 写入完成。
  private static func complete(
    at paths: MeetingPaths, store: MeetingStore, text: Data?, speakers: Data?, summary: SpeakerDiarizationSummary?
  ) throws {
    // 补结算时若暂存无法重建已发布的正文，两份旁路都不能沿用上一轮的内容。
    for (url, bytes) in [(paths.localTranscript, text), (paths.localSpeakers, speakers)] {
      if let bytes {
        try bytes.write(to: url, options: .atomic)
      } else if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
    try store.mutateMetadata(at: paths) {
      $0.speakerDiarization = summary
      $0.localOfflineNoWords = nil
      $0.localOfflinePending = nil
      $0.localOfflineInterruptions = nil
      $0.status = .completed
      $0.appendPostMeetingStage("done")
    }
  }

  /// 正文已替换、标记还在的崩溃窗口。只补齐能重建该正文的旁路，不重复转写或请求认名。
  @concurrent
  static func recoverPublication(
    _ record: MeetingRecord, marker: LocalOfflinePending, store: MeetingStore
  ) async throws -> Bool {
    let paths = record.paths
    guard marker.running, let source = record.metadata.transcriptSource,
      source.kind == TranscriptSource.localOffline, let fingerprint = source.transcriptFingerprint,
      fingerprint != marker.previousFingerprint
    else { return false }
    let stage = staging(paths, marker)
    let history = TranscriptHistoryWriter(paths: paths, fileManager: .default)
    var text: Data?
    var speakers: Data?
    var summary: SpeakerDiarizationSummary?
    if (try? history.requireDirectory(stage.directory)) != nil,
      let bytes = try history.readRegularIfPresent(stage.localTranscript)
    {
      let labels = try history.readRegularIfPresent(stage.localSpeakers)
      if let prepared = try? LiveTranscriptRoute.prepare(bytes, speakers: labels),
        MinutesFingerprint.hex(of: Data(prepared.publication.content.utf8)) == fingerprint
      {
        text = bytes
        speakers = labels
        if prepared.speakerFallback == nil, let labels {
          let timeline = try JSONDecoder().decode(SpeakerTimeline.self, from: labels)
          summary = SpeakerDiarizationSummary(
            model: timeline.model.id, preset: timeline.model.preset, assetRevision: timeline.model.assetRevision,
            numberCount: timeline.numbers.count, coveredSeconds: timeline.coveredUntil)
        }
      }
    }
    return try store.synchronized {
      let latest = try store.readTranscriptSnapshot(at: paths)
      guard latest.metadata.id == record.metadata.id, latest.metadata.localOfflinePending == marker,
        latest.metadata.transcriptSource == source, latest.verifiedSource == .localOffline,
        latest.metadata.status == .processing, !latest.metadata.finalized,
        PostMeetingRecoveryBinding(metadata: latest.metadata) == nil
      else { return false }
      try history.requireMissingOrRegular(paths.localTranscript)
      try history.requireMissingOrRegular(paths.localSpeakers)
      try complete(at: paths, store: store, text: text, speakers: speakers, summary: summary)
      try? FileManager.default.removeItem(at: stage.directory)
      return true
    }
  }

  static func cleanOrphanStages(_ record: MeetingRecord, store: MeetingStore) {
    let paths = record.paths
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: paths.directory.path) else { return }
    for name in names where name.hasPrefix(".offline-") {
      guard let id = UUID(uuidString: String(name.dropFirst(".offline-".count))),
        name == ".offline-" + id.uuidString else { continue }
      let url = paths.directory.appendingPathComponent(name)
      store.synchronized {
        guard let current = try? store.read(from: paths), current.id == record.metadata.id,
          current.localOfflinePending?.id != id,
          (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        else { return }
        try? fm.removeItem(at: url)
      }
    }
  }

  struct Result: Sendable {
    let prepared: LiveTranscriptRoute.Prepared
    let source: TranscriptSource
    let started: ContinuousClock.Instant
    let speakers: SpeakerDiarizationSummary?
  }

  package static func staging(_ paths: MeetingPaths, _ pending: LocalOfflinePending) -> MeetingPaths {
    MeetingPaths(directory: paths.directory.appendingPathComponent(".offline-" + pending.id.uuidString))
  }
}

/// 外层任务始终持有会议身份与 runID。只取消内部这一遍模型计算，等它释放后才让下一遍进槽。
@MainActor
final class LocalOfflineQueue {
  @MainActor
  final class Job {
    let request: LocalOfflineRoute.Request
    let identity: String
    var channel: PostMeetingProgressChannel?
    var wake: CheckedContinuation<Void, Never>?
    var attempt: Task<LocalOfflineRoute.Result, Error>?
    var cancelled = false

    init(_ request: LocalOfflineRoute.Request) {
      self.request = request
      identity = PostMeetingTaskCoordinator.identity(for: request.paths.directory)
    }

    func signal() {
      wake?.resume()
      wake = nil
    }
  }

  var plan: (() -> LocalOfflinePlan)?
  private var observation: AnyCancellable?
  private var jobs: [Job] = []
  private var recording = false
  private var recovering = false

  func observe(_ session: RecordingSession) {
    observation = session.$phase.map(\.isBusy).removeDuplicates().sink { [weak self] busy in
      guard let self else { return }
      self.recording = busy
      if VoiceprintMode.current.includesSelf { VoiceprintImportQueue.shared.setBusy(busy) }
      if busy { self.jobs.first?.attempt?.cancel() }
      self.update()
    }
  }

  func state(for identity: String) -> LocalOfflineProgress? {
    guard let job = jobs.first(where: { $0.identity == identity }) else { return nil }
    return state(of: job)
  }

  private func state(of job: Job) -> LocalOfflineProgress {
    if recording { return .waitingForRecording }
    if job === jobs.first && !recovering { return .running(percent: 0) }
    return .queued
  }

  private func update() {
    for job in jobs {
      // 取消后排任务不能把正跑着的队首进度归零。
      if !recording, job.attempt?.isCancelled == false { continue }
      job.channel?.yield(.localOffline(state(of: job)))
    }
    if !recording && !recovering { jobs.first?.signal() }
  }

  func enqueue(_ request: LocalOfflineRoute.Request) -> Job {
    let job = Job(request)
    jobs.append(job)
    return job
  }

  func cancel(_ identity: String) {
    guard let job = jobs.first(where: { $0.identity == identity }) else { return }
    job.cancelled = true
    job.attempt?.cancel()
    job.signal()
  }

  func run(
    _ job: Job, store: MeetingStore, pipeline: PostMeetingPipeline,
    channel: PostMeetingProgressChannel, ledger: DiagnosticEventLedger,
    beforeDecode: (@Sendable () -> Void)?
  ) async throws -> LocalOfflineRoute.Result {
    let request = job.request
    job.channel = channel
    channel.yield(.localOffline(state(of: job)))
    defer {
      jobs.removeAll { $0 === job }
      request.lease.release()
      update()
    }
    do {
      while true {
        while !job.cancelled && (recording || recovering || jobs.first !== job) {
          await withCheckedContinuation { job.wake = $0 }
        }
        guard !job.cancelled else { throw CancellationError() }
        guard let plan = plan?() else { throw LiveTranscriptUnavailable.inputsChanged }
        let progress = AsyncStream<LocalOfflineTranscription.Progress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let attempt = Task {
          // 开工重验也可能抛错，此时执行体还没有接手进度流。
          defer { progress.continuation.finish() }
          try Task.checkCancellation()
          try request.begin(store)
          return try await request.prepare(
            plan: plan, pipeline: pipeline, ledger: ledger, beforeDecode: beforeDecode,
            progress: progress.continuation)
        }
        job.attempt = attempt
        defer {
          job.attempt = nil
          try? FileManager.default.removeItem(at: request.staging.directory)
        }
        for await value in progress.stream {
          guard !attempt.isCancelled, value.totalSeconds > 0 else { continue }
          let fraction = min(1, max(0, value.seconds / value.totalSeconds))
          let percent = value.stage == .diarization
            ? 90 + 10 * fraction : (plan.speakers == nil ? 100 : 90) * fraction
          channel.yield(.localOffline(.running(percent: Int(percent))))
        }
        let outcome = await attempt.result
        guard !job.cancelled else { throw CancellationError() }
        if attempt.isCancelled {
          try request.settle(store, requeue: true)
          continue
        }
        let result = try outcome.get()
        try request.publish(result, store: store)
        return result
      }
    } catch {
      let failed = !(error is LiveTranscriptUnavailable || error is CancellationError)
      let reported = failed ? (error as? LocalOfflineTranscription.Failure) ?? .output : error
      // 目录不可写时结算也会抛错，不能盖掉本轮已经归类的原因。
      try? request.settle(store, error: reported)
      throw reported
    }
  }

  func beginRecovery() -> Bool {
    guard !recovering else { return false }
    recovering = true
    return true
  }

  func endRecovery() {
    // 启动扫描期间已有的手动计算仍占槽，只给尚未开工的任务排序。
    let active = jobs.first?.attempt != nil ? jobs.removeFirst() : nil
    jobs.sort { $0.request.pending.order < $1.request.pending.order }
    if let active { jobs.insert(active, at: 0) }
    recovering = false
    update()
  }
}

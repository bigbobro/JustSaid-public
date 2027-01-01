import Combine
import Foundation

public enum LocalOfflineProgress: Equatable, Sendable {
  case queued
  case waitingForRecording
  case running(percent: Int)
}

/// AVFoundation 在准入前异步读轨道。同步准入及发布时只需核对同一份文件。
public struct LocalOfflineAudio: Encodable, Equatable, Sendable {
  private let source: AudioSource
  private let file: URL
  private let inode: UInt64
  private let size: UInt64
  private let modified: Date

  init?(_ paths: MeetingPaths, _ source: AudioSource) {
    let url = paths.audio(of: source)
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let inode = attributes[.systemFileNumber] as? UInt64,
      let size = attributes[.size] as? UInt64, size > 0,
      let modified = attributes[.modificationDate] as? Date
    else { return nil }
    self.source = source
    self.file = url.standardizedFileURL
    self.inode = inode
    self.size = size
    self.modified = modified
  }

  public static func probe(at paths: MeetingPaths, source: AudioSource = .others) async -> Self? {
    guard let input = Self(paths, source),
      await PostMeetingAudioCompressor.hasReadableAudioTrack(at: paths.audio(of: source))
    else { return nil }
    return input
  }

  /// 读得到的几路。导入的录音只有电脑里的声音那一路。
  static func tracks(at paths: MeetingPaths) async -> [Self] {
    var found: [Self] = []
    for source in AudioSource.allCases {
      if let audio = await probe(at: paths, source: source) { found.append(audio) }
    }
    return found
  }

  func matches(_ paths: MeetingPaths) -> Bool { Self(paths, source) == self }
}

/// 1.14.1 及以前写在 meeting.json 里的待完成标记。只在启动时接手一次，见 `LocalOfflineRoute.adopt`。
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
  /// 验证用它让消回声失败。
  package var makeEchoCanceller = LocalOfflineTranscription.defaultEchoCanceller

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
  enum Input: Sendable {
    case imported(LocalOfflineAudio?)
    case recorded(LocalOfflineRecording, MicrophoneSpeakers)

    var microphone: MicrophoneSpeakers? {
      if case .recorded(_, let answer) = self { answer } else { nil }
    }

    func matchesConfirmation(_ confirmed: String?, snapshot: MeetingTranscriptSnapshot, store: MeetingStore) throws -> Bool {
      guard case .recorded(let recording, _) = self else { return confirmed == nil }
      return try store.confirmation(for: snapshot, recording: recording, preferred: .several).confirmed == confirmed
    }

    static func probe(at paths: MeetingPaths, microphone: MicrophoneSpeakers?) async -> Self {
      guard let microphone else { return .imported(await LocalOfflineAudio.probe(at: paths)) }
      return .recorded(await LocalOfflineRecording.probe(at: paths), microphone)
    }
  }

  static func rejection(
    _ snapshot: MeetingTranscriptSnapshot, at paths: MeetingPaths, input: Input
  ) -> PostMeetingStartRejection? {
    let metadata = snapshot.metadata
    let imported = metadata.importedRecording == true
    guard imported == (input.microphone == nil) else {
      return imported ? .importedRecording : .notImportedRecording
    }
    if metadata.finalized { return .finalized }
    if metadata.status == .recording { return .recording }
    if PostMeetingRecoveryBinding(metadata: metadata) != nil { return .pendingCloudRecovery }
    // 旧标记还没接手，先等启动扫描。
    if metadata.status == .processing || metadata.localOfflinePending != nil { return .processing }
    if snapshot.verifiedSource != .noTranscript, snapshot.verifiedSource != .localOffline,
      imported || snapshot.verifiedSource != .liveTranscript
    { return .existingTranscript }
    switch input {
    case .imported(let audio):
      return audio?.matches(paths) == true ? nil : .unreadableAudio
    case .recorded(let recording, let answer):
      guard recording.matches(paths) else { return .unreadableAudio }
      return recording.rejection(metadata, answer: answer)
    }
  }

  struct Request: Sendable {
    let paths: MeetingPaths
    let input: Input
    let initial: MeetingMetadata
    let task: LocalTranscriptionTask
    let ledger: LocalTranscriptionLedger
    let lease: MeetingAudioReadLease

    /// 用户的回答跟着任务走，重排和恢复都用原来那个。
    var microphone: MicrophoneSpeakers? { task.microphone }

    // 只清理本次准入的临时目录。重转时上一份已发布的两份旁路直到成功一直可读。
    var staging: MeetingPaths { ledger.staging(task.id) }

    @discardableResult
    func validate(_ store: MeetingStore) throws -> MeetingTranscriptSnapshot {
      guard let latest = try? store.readTranscriptSnapshot(at: paths),
        PostMeetingRecoveryRun(latest.metadata) == PostMeetingRecoveryRun(initial),
        ledger.task(for: initial.id)?.id == task.id,
        latest.metadata.postMeetingRecoveryJobs == initial.postMeetingRecoveryJobs,
        latest.metadata.postMeetingPendingSubmissions == initial.postMeetingPendingSubmissions,
        latest.metadata.transcriptSource == initial.transcriptSource,
        latest.transcriptFingerprint == task.replacing,
        rejection(latest, at: paths, input: input) == nil,
        try input.matchesConfirmation(task.confirmed, snapshot: latest, store: store)
      else { throw LiveTranscriptUnavailable.inputsChanged }
      return latest
    }

    func begin(_ store: MeetingStore) throws {
      try store.synchronized {
        try validate(store)
        try ledger.move(task, to: .running)
      }
    }

    /// 开会让路。散会后从头再转，不算没跑完。
    func requeue() throws {
      try ledger.move(task, to: .queued)
      ledger.removeStaging(task.id)
    }

    func settle(_ store: MeetingStore, error: Error) throws {
      try store.synchronized {
        var result: LocalTranscriptionResult?
        if (error as? LiveTranscriptUnavailable) == .noWords {
          // 解码期间若已换稿，只结清本轮任务，不把旧结果挂到新稿上。
          if (try? validate(store)) != nil { result = .init(outcome: .noWords) }
        } else if microphone != nil, (error as? LiveTranscriptUnavailable) == .inputsChanged {
          result = .init(outcome: .failed, reason: LocalOfflineTranscription.Failure.changed.localizedDescription)
        } else if let failure = error as? LocalOfflineTranscription.Failure {
          let current = try? store.read(from: paths)
          if current.map({
            !$0.finalized && $0.status != .recording && PostMeetingRecoveryRun($0) == PostMeetingRecoveryRun(initial)
              && PostMeetingRecoveryBinding(metadata: $0) == nil
          }) != false {
            result = .init(outcome: .failed, reason: failure.localizedDescription)
          }
        }
        try ledger.settle(task, result)
      }
    }

    @concurrent
    func prepare(
      plan: LocalOfflinePlan, pipeline: PostMeetingPipeline, ledger: DiagnosticEventLedger,
      beforeDecode: (@Sendable () -> Void)?, progress: AsyncStream<LocalOfflineTranscription.Progress>.Continuation
    ) async throws -> Result {
      let start = ContinuousClock.now
      let began = Date()
      var worker = LocalOfflineTranscription(
        models: plan.models, ortConfig: plan.ortConfig, ledger: ledger,
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: initial.id))
      worker.makeEchoCanceller = plan.makeEchoCanceller
      let audio: LocalOfflineTranscription.Input
      switch input {
      case .imported: audio = .imported(paths.systemAudio)
      case .recorded(let recording, let answer):
        guard plan.pro != nil else { throw LocalOfflineTranscription.Failure.pro }
        // 几个人用一个麦克风，分不了人就谁也不知道是谁。
        if answer == .several, plan.speakers == nil { throw LocalOfflineTranscription.Failure.speakers }
        audio = .recorded(.init(
          microphone: recording.file(of: .me, at: paths), system: recording.file(of: .others, at: paths),
          answer: answer, systemStats: initial.captureLossStats?.systemAudio,
          requiresSpeakers: answer == .several || task.replacing != nil))
      }
      // 每轮开工都重新读，让路后重跑用的是新词典。读不出就不带词典照转。
      var hotwords: [String] = []
      if plan.pro != nil {
        do { hotwords = DictionaryEntry.hotwords(try pipeline.outboundNames.entries()) }
        catch {
          ledger.append(
            event: "import.localTranscription", severity: .notice, source: "LocalOfflineRoute",
            fields: .init(
              family: "audio", operation: "localTranscription",
              meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: initial.id),
              stage: "dictionary", outcome: "unreadable"))
        }
      }
      let summary = try await worker.run(
        audio, language: initial.language, proModel: plan.pro, hotwords: hotwords,
        diarization: plan.requested ? .requested(plan.speakers) : .off,
        output: staging.directory, progress: progress)
      try Task.checkCancellation()
      let prepared = try pipeline.prepareLocalTranscript(
        .read(sentences: staging.localTranscript, speakers: staging.localSpeakers, microphone: microphone),
        meetingID: initial.id, beforeDecode: beforeDecode, diagnosticLedger: ledger)
      let engine = summary.transcriber
      let source = TranscriptSource(
        kind: TranscriptSource.localOffline, provider: engine.providerID, model: engine.displayName,
        microphone: microphone)
      return Result(
        prepared: prepared, source: source, started: start, began: began,
        speakers: prepared.speakerFallback == nil ? summary.speakers : nil)
    }

    private static func speechLength(_ text: String) -> Int {
      TranscriptSpeakerNaming.rows(in: text).reduce(0) { count, row in
        guard case .speech(let line) = row else { return count }
        return count + line.text.filter { !$0.isWhitespace }.count
      }
    }

    /// 抛错时旧稿和旧资料都在原处。例外是 `transcriptPublicationRecoveryFailed`：退不回原样，
    /// 账本和暂存留着，下次启动照 `recover` 办。
    func publish(_ result: Result, store: MeetingStore, diagnostics: DiagnosticEventLedger) throws {
      try store.synchronized {
        let latest = try validate(store)
        let speakers = try? Data(contentsOf: staging.localSpeakers)
        guard let bytes = try? Data(contentsOf: staging.localTranscript),
          MinutesFingerprint.hex(of: bytes) == result.prepared.fingerprint,
          speakers.map(MinutesFingerprint.hex) == result.prepared.speakerFingerprint
        else { throw LiveTranscriptUnavailable.inputsChanged }
        if initial.transcriptSource?.kind == TranscriptSource.liveTranscript,
          let old = latest.transcript,
          Self.speechLength(result.prepared.publication.content) * 10 < Self.speechLength(old) * 7
        { throw LocalOfflineTranscription.Failure.tooShort }
        let history = TranscriptHistoryWriter(paths: paths, fileManager: .default)
        try history.requireMissingOrRegular(paths.localTranscript)
        try history.requireMissingOrRegular(paths.localSpeakers)
        let publication = result.prepared.publication
        try store.publishTranscript(
          publication.content, source: result.source, at: paths,
          local: .init(willReplace: { try ledger.move(task, to: .publishing($0)) }) {
            $0.speakerChannelStats = publication.channelStats.isEmpty ? nil : publication.channelStats
            $0.speakerAcousticObservations =
              publication.acousticObservations.isEmpty ? nil : publication.acousticObservations
            $0.finishLocalOffline(speakers: result.speakers, began: result.began)
          })
        // 正文已经换上，剩下的没写成也算完成，下次启动再补。
        do { try finish(task, at: paths, store: store, ledger: ledger, sidecars: (bytes, speakers)) }
        catch { LocalOfflineRoute.log("publication", "deferred", to: diagnostics) }
      }
    }
  }

  /// 正文和来源已经换上，补两份旁路和收尾。不写 meeting.json。
  private static func finish(
    _ task: LocalTranscriptionTask, at paths: MeetingPaths, store: MeetingStore,
    ledger: LocalTranscriptionLedger, sidecars: (text: Data, speakers: Data?)?
  ) throws {
    // 没有暂存可用时旧旁路原样留着。它对不上新稿，用的地方会自己停下。
    if let sidecars {
      for (url, bytes) in [(paths.localTranscript, sidecars.text), (paths.localSpeakers, sidecars.speakers)] {
        if let bytes {
          try bytes.write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
          try FileManager.default.removeItem(at: url)
        }
      }
    }
    if try !store.read(from: paths).finalized { try store.markQuickDraftTranscriptReady(at: paths) }
    try ledger.settle(task, .init(outcome: .published))
  }

  /// 暂存里的两份旁路。按当时的回答重算不出 `transcript` 那份正文时当作没有。
  private static func staged(
    at stage: MeetingPaths, microphone: MicrophoneSpeakers?, reproducing transcript: String
  ) -> (content: Data, sidecars: (text: Data, speakers: Data?), summary: SpeakerDiarizationSummary?)? {
    guard let inputs = try? LocalTranscriptInputs.read(
        sentences: stage.localTranscript, speakers: stage.localSpeakers, microphone: microphone),
      let prepared = try? LiveTranscriptRoute.prepare(inputs)
    else { return nil }
    let content = Data(prepared.publication.content.utf8)
    guard MinutesFingerprint.hex(of: content) == transcript else { return nil }
    return (content, (inputs.sentences, inputs.speakers), prepared.speakers?.summary)
  }

  enum Recovery { case finished, interrupted, stopped }

  /// 上次停在换稿途中。比整份字节，从上往下，对上哪种按哪种(prd 5.2 的表)，不重复转写或请求认名。
  /// `.interrupted`：稿子和资料都是换之前那份，可以重排。`.stopped`：对不上，两个文件一个字节不动。
  @concurrent
  static func recover(
    _ task: LocalTranscriptionTask, _ publishing: LocalTranscriptionTask.Publishing, at paths: MeetingPaths,
    store: MeetingStore, ledger: LocalTranscriptionLedger
  ) async throws -> Recovery {
    let staged = staged(
      at: ledger.staging(task.id), microphone: task.microphone, reproducing: publishing.transcript)
    return try store.synchronized {
      try store.requireSingleMeeting(at: paths)
      guard ledger.task(for: task.meetingID) == task else { throw LiveTranscriptUnavailable.inputsChanged }
      let history = TranscriptHistoryWriter(paths: paths, fileManager: .default)
      try history.requireMissingOrRegular(paths.localTranscript)
      try history.requireMissingOrRegular(paths.localSpeakers)
      let metadata = try history.readRegularIfPresent(paths.metadata).map(MinutesFingerprint.hex)
      let transcript = try history.readRegularIfPresent(paths.transcript).map(MinutesFingerprint.hex)
      // 两稿一字不差时，没写过的 meeting.json 也可能早就指着这份正文，所以先认它。
      if transcript == task.replacing, metadata == publishing.metadataBefore,
        publishing.metadataBefore != publishing.metadataAfter
      { return .interrupted }
      let current = try store.read(from: paths)
      if transcript == publishing.transcript, let source = current.transcriptSource,
        source.kind == TranscriptSource.localOffline, source.transcriptFingerprint == publishing.transcript
      {
        let answerLost = source.microphone == nil && task.microphone == .onlyMe && current.importedRecording != true
        if current.microphoneSpeakers == task.microphone || answerLost {
          try finish(task, at: paths, store: store, ledger: ledger, sidecars: staged?.sidecars)
          return .finished
        }
      }
      guard transcript == task.replacing else { return .stopped }
      guard metadata == publishing.metadataAfter else { return .stopped }
      if let staged {
        store.noteReturnedEdits(meetingID: current.id, fingerprint: publishing.transcript)
        try staged.content.write(to: paths.transcript, options: .atomic)
        try finish(task, at: paths, store: store, ledger: ledger, sidecars: staged.sidecars)
        return .finished
      }
      guard let original = try publishing.archive.flatMap({ try history.archivedMetadata($0) }),
        MinutesFingerprint.hex(of: original) == publishing.metadataBefore
      else { return .stopped }
      try original.write(to: paths.metadata, options: .atomic)
      return .interrupted
    }
  }

  /// 接手旧版写在 meeting.json 里的标记：先记进账本，再清掉。中途退出时按同一个任务编号重来，不会接手两次。
  static func adopt(
    _ marker: LocalOfflinePending, of record: MeetingRecord, store: MeetingStore, ledger: LocalTranscriptionLedger
  ) throws {
    let paths = record.paths
    let old = MeetingPaths(directory: paths.directory.appendingPathComponent(".offline-" + marker.id.uuidString))
    try store.synchronized {
      let latest = try store.readTranscriptSnapshot(at: paths)
      guard latest.metadata.id == record.metadata.id, latest.metadata.localOfflinePending == marker else { return }
      let existing = try ledger.load().tasks[latest.metadata.id.uuidString]
      guard existing == nil || existing?.id == marker.id else { return }
      // 旧版已经换上正文，只差收尾。
      var published: String?
      if marker.running, latest.verifiedSource == .localOffline,
        latest.transcriptFingerprint != marker.previousFingerprint
      { published = latest.transcriptFingerprint }
      // 有这种标记的只有导入的录音，没有麦克风。
      let staged = published.flatMap { staged(at: old, microphone: nil, reproducing: $0) }
      if existing == nil {
        var task = LocalTranscriptionTask(
          id: marker.id, meetingID: latest.metadata.id, order: marker.order, replacing: marker.previousFingerprint,
          phase: marker.running ? .running : .queued,
          interruptions: min(latest.metadata.localOfflineInterruptions ?? 0, 1))
        if let published {
          let bytes = MinutesFingerprint.hex(of: try Data(contentsOf: paths.metadata))
          task.phase = .publishing(
            .init(archive: nil, metadataBefore: bytes, metadataAfter: bytes, transcript: published))
        }
        try ledger.put(task)
      }
      if let staged {
        let stage = ledger.staging(marker.id)
        try FileManager.default.createDirectory(at: stage.directory, withIntermediateDirectories: true)
        try staged.sidecars.text.write(to: stage.localTranscript, options: .atomic)
        try staged.sidecars.speakers?.write(to: stage.localSpeakers, options: .atomic)
      }
      try store.mutateMetadata(at: paths) {
        $0.localOfflinePending = nil
        $0.localOfflineInterruptions = nil
        if published != nil {
          $0.finishLocalOffline(speakers: staged?.summary)
        } else if marker.running, $0.status == .processing || $0.status == .interrupted {
          // 启动修复会先把它标成中断。有旧稿的，转写仍算完成。
          $0.status = marker.previousFingerprint == nil ? .interrupted : .completed
        }
      }
    }
  }

  /// 旧版留在会议文件夹里、已经没有标记的暂存。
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

  static func log(_ stage: String, _ outcome: String, to ledger: DiagnosticEventLedger) {
    ledger.append(
      event: "import.localTranscription", severity: .notice, source: "LocalOfflineRoute",
      fields: .init(family: "audio", operation: "localTranscription", stage: stage, outcome: outcome))
  }

  struct Result: Sendable {
    let prepared: LiveTranscriptRoute.Prepared
    let source: TranscriptSource
    let started: ContinuousClock.Instant
    let began: Date
    let speakers: SpeakerDiarizationSummary?
  }
}

extension MeetingMetadata {
  /// 本机稿换上时，连同新来源一次写进 meeting.json。
  fileprivate mutating func finishLocalOffline(speakers: SpeakerDiarizationSummary?, began: Date? = nil) {
    speakerDiarization = speakers
    clearPostMeetingFailureBanner()
    localOfflineNoWords = nil
    localOfflineInterruptions = nil
    status = .completed
    if let began {
      postMeetingRunIntent = nil
      postMeetingStageHistory = nil
      appendPostMeetingStage("processingStarted", at: began, detail: TranscriptSource.localOffline)
    }
    appendPostMeetingStage("done")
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

  func cancel(_ identity: String, meetingID: UUID? = nil) {
    guard let job = jobs.first(where: { $0.identity == identity }),
      meetingID == nil || job.request.task.meetingID == meetingID
    else { return }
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
        defer { job.attempt = nil }
        for await value in progress.stream {
          guard !attempt.isCancelled, value.totalSeconds > 0 else { continue }
          let fraction = min(1, max(0, value.seconds / value.totalSeconds))
          // 自己录的会多一步还原和消回声。
          let prepared = request.microphone == nil ? 0.0 : 5
          let transcribed = plan.speakers == nil ? 100.0 : 90
          let percent = switch value.stage {
          case .preparation: prepared * fraction
          case .transcription: prepared + (transcribed - prepared) * fraction
          case .diarization: 90 + 10 * fraction
          }
          channel.yield(.localOffline(.running(percent: Int(percent))))
        }
        let outcome = await attempt.result
        guard !job.cancelled else { throw CancellationError() }
        if attempt.isCancelled {
          try request.requeue()
          continue
        }
        let result = try outcome.get()
        try request.publish(result, store: store, diagnostics: ledger)
        return result
      }
    } catch {
      let failed = !(error is LiveTranscriptUnavailable || error is CancellationError)
      let reported = failed ? (error as? LocalOfflineTranscription.Failure) ?? .output : error
      if case MeetingStoreError.transcriptPublicationRecoveryFailed = error { throw reported }
      // 账本写不进时结算也会抛错，不能盖掉本轮已经归类的原因。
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
    jobs.sort { $0.request.task.order < $1.request.task.order }
    if let active { jobs.insert(active, at: 0) }
    recovering = false
    update()
  }
}

import Accelerate
import FluidAudio
import Foundation

extension MeetingPaths {
  var localTranscript: URL { directory.appendingPathComponent("transcript-local.jsonl") }
  var localSpeakers: URL { directory.appendingPathComponent("speakers-local.json") }
}

/// 导入的录音只有 system 一路，自己录的会两路一起转。调用方决定模型与分人计划，独占本轮输出目录。
@_spi(Verification) public struct LocalOfflineTranscription: Sendable {
  public enum Stage: String, Sendable { case preparation, transcription, diarization }

  public struct Progress: Sendable {
    public let stage: Stage
    public let seconds: Double
    public let totalSeconds: Double
  }

  /// 自己录的会。
  struct Recording: Sendable {
    /// 没有录到的那一路是 nil。
    let microphone: URL?
    let system: URL?
    let answer: MicrophoneSpeakers
    /// 采集时记下的数，用来判断电脑里的声音要不要先还原速度。
    let systemStats: CaptureLossStats?
    /// 跑到一半分不出人就停下。不要求时照样出稿，对方都写「其他人」。
    let requiresSpeakers: Bool
  }

  enum Input: Sendable {
    case imported(URL)
    case recorded(Recording)
  }

  /// 真正送去听写和分人的一路。自己录的会，麦克风是消过回声的那份，电脑里的声音是还原过速度的那份。
  struct Track: Sendable {
    let source: AudioSource
    let file: URL
  }

  public enum Diarization: Sendable {
    case off
    /// 调用方请求分人，但管理器没有给出可用计划时传 nil。
    case requested(SpeakerDiarizationPlan?)
  }

  public enum SpeakerOutcome: String, Codable, Sendable {
    case off, notReady, loadFailed, inferenceFailed, success
  }

  public struct Summary: Codable, Sendable {
    public let transcriber: LiveTranscriberRecord
    public let audioSeconds: Double
    public let transcriptionSeconds: Double
    public let diarizationSeconds: Double
    public let wallSeconds: Double
    public let speakerOutcome: SpeakerOutcome
    public let speakers: SpeakerDiarizationSummary?
    public let sentenceCount: Int
    public let labeledCount: Int
    public let hotwordCount: Int
    public let hotwordRetries: Int
  }

  /// `echo`、`pro`、`speakers` 只有自己录的会才报：没消掉回声、中途换成了小模型、分不出人。
  enum Failure: String, Error, CaseIterable { case engine, decode, output, echo, pro, speakers, tooShort, changed, incomplete }

  /// 回放只取实际抛出的分类。保持 Failure 在 Core 内部，供会议页的 LocalizedError 实现使用。
  package static func failureCode(for error: any Error) -> String? {
    (error as? Failure)?.rawValue
  }

  private let models: URL
  private let ortConfig: URL?
  private let ledger: DiagnosticEventLedger
  private let meetingHash: String?
  static let defaultEchoCanceller: @Sendable () throws -> any AcousticEchoCancelling = {
    WebRTCEchoCanceller(sampleRateHz: PostMeetingMicrophoneAEC.sampleRate)
  }
  var makeEchoCanceller = LocalOfflineTranscription.defaultEchoCanceller

  public init(
    models: URL, ortConfig: URL? = OnnxRuntimeSessionConfig.bundledFileURL,
    ledger: DiagnosticEventLedger = .shared, meetingHash: String? = nil
  ) {
    self.models = models
    self.ortConfig = ortConfig
    self.ledger = ledger
    self.meetingHash = meetingHash
  }

  public func run(
    file: URL, language: MeetingLanguage, proModel: URL?, hotwords: [String] = [], diarization: Diarization,
    output: URL, progress: AsyncStream<Progress>.Continuation
  ) async throws -> Summary {
    try await run(
      .imported(file), language: language, proModel: proModel, hotwords: hotwords, diarization: diarization,
      output: output, progress: progress)
  }

  func run(
    _ input: Input, language: MeetingLanguage, proModel: URL?, hotwords: [String] = [], diarization: Diarization,
    output: URL, progress: AsyncStream<Progress>.Continuation
  ) async throws -> Summary {
    defer { progress.finish() }
    // 每轮独占一条与会中分人同配置的 utility 串行队列，两遍解码和推理都在这里排队。
    return try await withTaskExecutorPreference(SpeakerExecutor()) {
      try await execute(
        input, language: language, proModel: proModel, hotwords: hotwords, diarization: diarization,
        paths: MeetingPaths(directory: output), progress: progress)
    }
  }

  private func execute(
    _ input: Input, language: MeetingLanguage, proModel: URL?, hotwords: [String], diarization: Diarization,
    paths: MeetingPaths, progress: AsyncStream<Progress>.Continuation
  ) async throws -> Summary {
    let start = ProcessInfo.processInfo.systemUptime
    let fm = FileManager.default
    let recording: Recording? = if case .recorded(let recording) = input { recording } else { nil }
    var stage = recording == nil ? Stage.transcription : .preparation
    var stageStart = start
    var model: String? = proModel == nil
      ? Qwen3ASRTranscriberEngine.standardModelAssetID : Qwen3ASRTranscriberEngine.proModelAssetID
    var fellBack = false
    var hotwordUse: (count: Int, retries: Int)?
    func log(_ outcome: String, seconds: Double, count: Int? = nil) {
      var fields = DiagnosticEventFields(
        family: "audio", operation: "localTranscription", purpose: recording == nil ? "import" : "recording", origin: "app",
        meetingHash: meetingHash, providerID: LocalModelKnownIDs.qwenProvider, model: model,
        stage: stage.rawValue, outcome: outcome, latencyMs: Int(seconds * 1000))
      fields.localPro = proModel != nil
      fields.localFellBack = fellBack
      if stage == .transcription, let hotwordUse {
        fields.localHotwordCount = hotwordUse.count
        fields.localHotwordRetries = hotwordUse.retries
      }
      fields.diarizationNumberCount = count
      ledger.append(event: "import.localTranscription", source: "LocalOfflineTranscription", fields: fields)
    }

    // 还原和消过回声的声音放在本轮输出目录里，用完就删。中途崩溃时跟着暂存一起清。
    let prepared = paths.directory.appendingPathComponent("audio", isDirectory: true)
    defer { try? fm.removeItem(at: prepared) }
    var wroteText = false
    var wroteSpeakers = false
    var failure = Failure.output
    do {
      try Task.checkCancellation()
      // 不把上一轮的完整文件当成本轮半成品删除，也不把旧编号配给新稿。
      guard paths.directory.isFileURL,
        !fm.fileExists(atPath: paths.localTranscript.path), !fm.fileExists(atPath: paths.localSpeakers.path)
      else { throw Failure.output }
      try fm.createDirectory(at: paths.directory, withIntermediateDirectories: true)
      let tracks: [Track]
      switch input {
      case .imported(let file): tracks = [Track(source: .others, file: file)]
      case .recorded(let recording):
        failure = .echo
        try fm.createDirectory(at: prepared, withIntermediateDirectories: true)
        tracks = try await prepare(recording, in: prepared, progress: progress)
        log("success", seconds: ProcessInfo.processInfo.systemUptime - start)
        stage = .transcription
        stageStart = ProcessInfo.processInfo.systemUptime
      }
      failure = .decode
      let (segments, sampleCounts, record, used) = try await transcribe(
        tracks, language: language, proModel: proModel, hotwords: hotwords, progress: progress)
      if proModel != nil { hotwordUse = used }
      model = record.model
      fellBack = record.fellBack
      // Pro 中途出错，不拿小模型的稿子顶替。
      if recording != nil, fellBack { throw Failure.pro }
      let duration = Double(sampleCounts.max() ?? 0) / 16_000
      let transcriptionSeconds = ProcessInfo.processInfo.systemUptime - stageStart
      log("success", seconds: transcriptionSeconds)
      stage = .diarization
      model = nil
      stageStart = ProcessInfo.processInfo.systemUptime
      let outcome: SpeakerOutcome
      var speakers: LocalSpeakers?
      switch diarization {
      case .off: outcome = .off
      case .requested(nil):
        if recording?.requiresSpeakers == true { throw Failure.speakers }
        outcome = .notReady
      case .requested(let plan?):
        model = SpeakerTimeline.Model(assetRevision: plan.assetRevision).id
        // 只有我时麦克风不用分。一句话都没有的那一路也不用。
        let wanted = zip(tracks, sampleCounts).filter { track, _ in
          guard let recording else { return true }
          return (track.source == .others || recording.answer == .several)
            && segments.contains { $0.source == track.source }
        }
        let timelines: [LocalSpeakers.Track]
        (timelines, outcome) = try await diarize(wanted, plan: plan, progress: progress)
        if outcome != .success, recording?.requiresSpeakers == true { throw Failure.speakers }
        if let first = timelines.first {
          speakers = recording == nil
            ? Self.numberedImport(segments, first.timeline) : .numbered(segments, tracks: timelines)
        }
      }
      try Task.checkCancellation()
      let seconds = ProcessInfo.processInfo.systemUptime - stageStart
      let summary = speakers?.summary
      // 只在两遍处理完成后落盘。写第二份失败或写盘期间取消时撤回本轮已写的文件。
      failure = .output
      try LiveTranscriptWriter.writeFinals(segments, to: paths.localTranscript)
      wroteText = true
      if let speakers {
        try Task.checkCancellation()
        try speakers.encoded().write(to: paths.localSpeakers, options: .atomic)
        wroteSpeakers = true
      }
      try Task.checkCancellation()
      log(outcome.rawValue, seconds: seconds, count: summary?.numberCount)
      return Summary(
        transcriber: record, audioSeconds: duration, transcriptionSeconds: transcriptionSeconds,
        diarizationSeconds: seconds, wallSeconds: ProcessInfo.processInfo.systemUptime - start,
        speakerOutcome: outcome, speakers: summary, sentenceCount: segments.count,
        labeledCount: speakers?.tracks.reduce(0) { $0 + ($1.timeline.finalLabels?.count ?? 0) } ?? 0,
        hotwordCount: used.count, hotwordRetries: used.retries)
    } catch {
      if wroteText { try? fm.removeItem(at: paths.localTranscript) }
      if wroteSpeakers { try? fm.removeItem(at: paths.localSpeakers) }
      let cancelled = Task.isCancelled || error is CancellationError
      if error is TranscriberEngineError { failure = .engine }
      log(cancelled ? "cancelled" : ((error as? Failure) ?? failure).rawValue,
          seconds: ProcessInfo.processInfo.systemUptime - stageStart)
      if cancelled { throw CancellationError() }
      throw (error as? Failure) ?? failure
    }
  }

  /// 先还原旧录音的速度，再从麦克风里消掉电脑里的声音。哪一步没做成都不出稿：
  /// 带着回声转，对方的话会写成「我」。
  func prepare(
    _ recording: Recording, in directory: URL, progress: AsyncStream<Progress>.Continuation
  ) async throws -> [Track] {
    var system = recording.system
    if let file = system,
      let rate = await PostMeetingSystemAudioRestoration.fileSampleRate(of: file),
      let plan = PostMeetingSystemAudioRestoration.plan(for: recording.systemStats, fileSampleRate: rate)
    {
      let restored = directory.appendingPathComponent("system.caf")
      _ = try await PostMeetingSystemAudioRestoration.restore(file, plan: plan, to: restored)
      system = restored
    }
    var microphone = recording.microphone
    if let file = microphone, let system, try Self.hasSound(system) {
      guard let length = ImportAudioReader.seconds(of: file) else { throw Failure.decode }
      let clean = directory.appendingPathComponent("mic.caf")
      var report = PostMeetingMicrophoneAEC.Report()
      try await PostMeetingMicrophoneAEC.makeCopy(
        microphoneURL: file, systemURL: system, outputURL: clean, makeCanceller: makeEchoCanceller,
        report: &report
      ) { progress.yield(.init(stage: .preparation, seconds: $0, totalSeconds: length)) }
      // 两边用的解码器不同。少读一截不会报错，那一截的话就没了。
      guard let cleaned = ImportAudioReader.seconds(of: clean), abs(cleaned - length) < 0.1
      else { throw Failure.echo }
      microphone = clean
    }
    return [(AudioSource.me, microphone), (.others, system)].compactMap { source, file in
      file.map { Track(source: source, file: $0) }
    }
  }

  /// 有没有出过声。门槛和会中判断「一直没声音」的一样，只有数字静音才会低于它。
  private static func hasSound(_ file: URL) throws -> Bool {
    let reader = try ImportAudioReader(file: file, primeMethod: .normal)
    while let samples = try reader.next() {
      if vDSP.rootMeanSquare(samples) >= SystemAudioScopePlanner.silenceThreshold { return true }
    }
    return false
  }

  /// 返回前卸载 GPU 并放掉热备，分人不与识别模型叠加。
  private func transcribe(
    _ tracks: [Track], language: MeetingLanguage, proModel: URL?, hotwords: [String],
    progress: AsyncStream<Progress>.Continuation
  ) async throws -> ([TranscriptSegment], [Int], LiveTranscriberRecord, (count: Int, retries: Int)) {
    var pro = proModel.map { ProRecognizerConfiguration(proModelURL: $0) }
    pro?.hotwords = hotwords
    let engine = Qwen3ASRTranscriberEngine(
      modelDirectory: models.appendingPathComponent("Qwen3-ASR-0.6B"),
      vadModelURL: models.appendingPathComponent("Silero-VAD/silero_vad.onnx"),
      pro: pro,
      onnxRuntimeSessionConfig: ortConfig)
    do {
      let (segments, counts) = try await engine.transcribeFiles(tracks, language: language) { seconds, total in
        progress.yield(.init(stage: .transcription, seconds: seconds, totalSeconds: total))
      }
      let used = await engine.hotwordUse()
      await engine.stop()
      return (segments, counts, LiveTranscriberRecord(
        providerID: LocalModelKnownIDs.qwenProvider, report: engine.liveEngineReport), used)
    } catch {
      await engine.stop()
      throw error
    }
  }

  /// 算出每一路谁在什么时候说话，还不发编号。哪一路没做成都当整场没做成。
  private func diarize(
    _ tracks: [(Track, Int)], plan: SpeakerDiarizationPlan, progress: AsyncStream<Progress>.Continuation
  ) async throws -> ([LocalSpeakers.Track], SpeakerOutcome) {
    guard !tracks.isEmpty else { return ([], .success) }
    try Task.checkCancellation()
    let models: Nemotron3Models
    do { models = try await plan.loadModels() }
    catch { return ([], .loadFailed) }
    let total = Double(tracks.reduce(0) { $0 + $1.1 }) / 16_000
    var done = 0.0
    var timelines: [LocalSpeakers.Track] = []
    for (track, sampleCount) in tracks {
      let timeline = try timeline(
        of: track.file, models: models, revision: plan.assetRevision, sampleCount: sampleCount
      ) { progress.yield(.init(stage: .diarization, seconds: done + $0, totalSeconds: total)) }
      guard let timeline else { return ([], .inferenceFailed) }
      timelines.append(.init(source: track.source, timeline: timeline))
      done += Double(sampleCount) / 16_000
    }
    return (timelines, .success)
  }

  /// 推理失败是 nil。
  private func timeline(
    of file: URL, models: Nemotron3Models, revision: String, sampleCount: Int, progress: (Double) -> Void
  ) throws -> SpeakerTimeline? {
    try Task.checkCancellation()
    let stream = Nemotron3Diarizer(config: .fast32, models: models)
    var clock = SpeakerStreamClock()
    var timeline = SpeakerTimeline(model: .init(assetRevision: revision))
    let reader = try ImportAudioReader(file: file, primeMethod: .none)
    while let samples = try reader.next() {
      try Task.checkCancellation()
      clock.registerFileSamples(samples.count)
      stream.appendAudio(samples)
      do {
        for chunk in try stream.processBufferedAudio() { clock.append(chunk, to: &timeline) }
      } catch { return nil }
      progress(reader.seconds)
    }
    try Task.checkCancellation()
    guard reader.sampleCount == sampleCount else { throw Failure.decode }
    do {
      for chunk in try stream.finishStream() { clock.append(chunk, to: &timeline) }
    } catch { return nil }
    // 最后不足一帧的尾样本也已送入 finishStream。
    timeline.coveredUntil = Double(sampleCount) / 16_000
    return timeline
  }

  /// 导入的录音照会中的规则发号，写第 1 版。
  private static func numberedImport(
    _ segments: [TranscriptSegment], _ timeline: SpeakerTimeline
  ) -> LocalSpeakers {
    var timeline = timeline
    var labeler = LiveSpeakerLabeler()
    _ = labeler.refresh(segments: segments, timeline: timeline)
    timeline.numbers = labeler.numbering.table
    timeline.finalLabels = labeler.finalLabels
    return LocalSpeakers(version: 1, tracks: [.init(source: .others, timeline: timeline)])
  }
}

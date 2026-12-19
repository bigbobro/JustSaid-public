import FluidAudio
import Foundation

extension MeetingPaths {
  var localTranscript: URL { directory.appendingPathComponent("transcript-local.jsonl") }
  var localSpeakers: URL { directory.appendingPathComponent("speakers-local.json") }
}

/// 一次导入只处理 system 路。调用方决定模型与分人计划，独占本轮输出目录。
@_spi(Verification) public struct LocalOfflineTranscription: Sendable {
  public enum Stage: String, Sendable { case transcription, diarization }

  public struct Progress: Sendable {
    public let stage: Stage
    public let seconds: Double
    public let totalSeconds: Double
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
  }

  enum Failure: String, Error { case engine, decode, output }

  /// 回放只取实际抛出的分类。保持 Failure 在 Core 内部，供会议页的 LocalizedError 实现使用。
  package static func failureCode(for error: any Error) -> String? {
    (error as? Failure)?.rawValue
  }

  private let models: URL
  private let ortConfig: URL?
  private let ledger: DiagnosticEventLedger
  private let meetingHash: String?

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
    file: URL, language: MeetingLanguage, proModel: URL?, diarization: Diarization,
    output: URL, progress: AsyncStream<Progress>.Continuation
  ) async throws -> Summary {
    defer { progress.finish() }
    // 每轮导入独占一条与会中分人同配置的 utility 串行队列，两遍解码和推理都在这里排队。
    return try await withTaskExecutorPreference(SpeakerExecutor()) {
      try await execute(
        file: file, language: language, proModel: proModel, diarization: diarization,
        paths: MeetingPaths(directory: output), progress: progress)
    }
  }

  private func execute(
    file: URL, language: MeetingLanguage, proModel: URL?, diarization: Diarization,
    paths: MeetingPaths, progress: AsyncStream<Progress>.Continuation
  ) async throws -> Summary {
    let start = ProcessInfo.processInfo.systemUptime
    let fm = FileManager.default
    var stage = Stage.transcription
    var stageStart = start
    var model: String? = proModel == nil
      ? Qwen3ASRTranscriberEngine.standardModelAssetID : Qwen3ASRTranscriberEngine.proModelAssetID
    var fellBack = false
    func log(_ outcome: String, seconds: Double, count: Int? = nil) {
      var fields = DiagnosticEventFields(
        family: "audio", operation: "localTranscription", purpose: "import", origin: "app",
        meetingHash: meetingHash, providerID: LocalModelKnownIDs.qwenProvider, model: model,
        stage: stage.rawValue, outcome: outcome, latencyMs: Int(seconds * 1000))
      fields.localPro = proModel != nil
      fields.localFellBack = fellBack
      fields.diarizationNumberCount = count
      ledger.append(event: "import.localTranscription", source: "LocalOfflineTranscription", fields: fields)
    }

    var wroteText = false
    var wroteSpeakers = false
    var failure = Failure.output
    do {
      try Task.checkCancellation()
      // 不把上一轮的完整文件当成本轮半成品删除，也不把旧编号配给新稿。
      guard file.isFileURL, paths.directory.isFileURL,
        !fm.fileExists(atPath: paths.localTranscript.path), !fm.fileExists(atPath: paths.localSpeakers.path)
      else { throw Failure.output }
      try fm.createDirectory(at: paths.directory, withIntermediateDirectories: true)
      failure = .decode
      let (segments, sampleCount, record) = try await transcribe(
        file, language: language, proModel: proModel, progress: progress)
      model = record.model
      fellBack = record.fellBack
      let duration = Double(sampleCount) / 16_000
      let transcriptionSeconds = ProcessInfo.processInfo.systemUptime - start
      log("success", seconds: transcriptionSeconds)
      stage = .diarization
      model = nil
      stageStart = ProcessInfo.processInfo.systemUptime
      let outcome: SpeakerOutcome
      var timeline: SpeakerTimeline?
      switch diarization {
      case .off: outcome = .off
      case .requested(nil): outcome = .notReady
      case .requested(let plan?):
        model = SpeakerTimeline.Model(assetRevision: plan.assetRevision).id
        (timeline, outcome) = try await diarize(
          file, plan: plan, sampleCount: sampleCount, segments: segments, progress: progress)
      }
      try Task.checkCancellation()
      let seconds = ProcessInfo.processInfo.systemUptime - stageStart
      let summary = timeline.map {
        SpeakerDiarizationSummary(
          model: $0.model.id, preset: $0.model.preset, assetRevision: $0.model.assetRevision,
          numberCount: $0.numbers.count, coveredSeconds: $0.coveredUntil)
      }
      // 只在两遍处理完成后落盘。写第二份失败或写盘期间取消时撤回本轮已写的文件。
      failure = .output
      try LiveTranscriptWriter.writeFinals(segments, to: paths.localTranscript)
      wroteText = true
      if let timeline {
        try Task.checkCancellation()
        try JSONEncoder().encode(timeline).write(to: paths.localSpeakers, options: .atomic)
        wroteSpeakers = true
      }
      try Task.checkCancellation()
      log(outcome.rawValue, seconds: seconds, count: summary?.numberCount)
      return Summary(
        transcriber: record, audioSeconds: duration, transcriptionSeconds: transcriptionSeconds,
        diarizationSeconds: seconds, wallSeconds: ProcessInfo.processInfo.systemUptime - start,
        speakerOutcome: outcome, speakers: summary, sentenceCount: segments.count,
        labeledCount: timeline?.finalLabels?.count ?? 0)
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

  /// 返回前卸载 GPU 并放掉热备，分人不与识别模型叠加。
  private func transcribe(
    _ file: URL, language: MeetingLanguage, proModel: URL?, progress: AsyncStream<Progress>.Continuation
  ) async throws -> ([TranscriptSegment], Int, LiveTranscriberRecord) {
    let engine = Qwen3ASRTranscriberEngine(
      modelDirectory: models.appendingPathComponent("Qwen3-ASR-0.6B"),
      vadModelURL: models.appendingPathComponent("Silero-VAD/silero_vad.onnx"),
      pro: proModel.map { ProRecognizerConfiguration(proModelURL: $0) },
      onnxRuntimeSessionConfig: ortConfig)
    do {
      let (segments, count) = try await engine.transcribeFile(file, language: language) { seconds, total in
        progress.yield(.init(stage: .transcription, seconds: seconds, totalSeconds: total))
      }
      await engine.stop()
      return (segments, count, LiveTranscriberRecord(
        providerID: LocalModelKnownIDs.qwenProvider, report: engine.liveEngineReport))
    } catch {
      await engine.stop()
      throw error
    }
  }

  private func diarize(
    _ file: URL, plan: SpeakerDiarizationPlan, sampleCount: Int, segments: [TranscriptSegment],
    progress: AsyncStream<Progress>.Continuation
  ) async throws -> (SpeakerTimeline?, SpeakerOutcome) {
    try Task.checkCancellation()
    let models: Nemotron3Models
    do { models = try await plan.loadModels() }
    catch { return (nil, .loadFailed) }
    try Task.checkCancellation()
    let stream = Nemotron3Diarizer(config: .fast32, models: models)
    var clock = SpeakerStreamClock()
    var timeline = SpeakerTimeline(model: .init(assetRevision: plan.assetRevision))
    let reader = try ImportAudioReader(file: file, primeMethod: .none)
    let total = Double(sampleCount) / 16_000
    while let samples = try reader.next() {
      try Task.checkCancellation()
      clock.registerFileSamples(samples.count)
      stream.appendAudio(samples)
      do {
        for chunk in try stream.processBufferedAudio() { clock.append(chunk, to: &timeline) }
      } catch { return (nil, .inferenceFailed) }
      progress.yield(.init(stage: .diarization, seconds: reader.seconds, totalSeconds: total))
    }
    try Task.checkCancellation()
    guard reader.sampleCount == sampleCount else { throw Failure.decode }
    do {
      for chunk in try stream.finishStream() { clock.append(chunk, to: &timeline) }
    } catch { return (nil, .inferenceFailed) }
    // 最后不足一帧的尾样本也已送入 finishStream。
    timeline.coveredUntil = total
    var labeler = LiveSpeakerLabeler()
    _ = labeler.refresh(segments: segments, timeline: timeline)
    timeline.numbers = labeler.numbering.table
    timeline.finalLabels = labeler.finalLabels
    return (timeline, .success)
  }
}

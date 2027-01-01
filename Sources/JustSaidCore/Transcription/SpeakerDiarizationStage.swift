import AVFAudio
import FluidAudio
import Foundation
import Synchronization

/// 采集源跨暂停沿用同一回调。只在关门后换段，锁内只读写引用。
final class SpeakerStageSlot: Sendable {
  private let input: Mutex<SpeakerInput?>

  init(_ stage: SpeakerDiarizationStage) {
    input = Mutex(stage.input)
  }

  var current: SpeakerInput? {
    get { input.withLock { $0 } }
    set { input.withLock { $0 = newValue } }
  }
}

/// 只在同一场会议内交接。没有模型、前端、音频或文件编码入口。
struct SpeakerPause: Sendable {
  fileprivate let state: Nemotron3StreamingState
  fileprivate let revision: String
  fileprivate let timeline: SpeakerTimeline
  fileprivate let samples: Int
  fileprivate let slots: [Int]?
  fileprivate let gapFlushes: Int
}

/// 采集线程只交出私有副本。转换不排在模型加载或推理后面，冷加载期间也只攒单声道样本。
final class SpeakerDiarizationStage: Sendable {
  fileprivate let input: SpeakerInput
  private let output: SpeakerOutput
  private let file: SpeakerTimelineFile
  private let result: Task<SpeakerWorker?, Never>
  // 只保留上一段的时间线和计数。重载未完就结束时，不读仍在加载的后台任务。
  private let sealed: SpeakerWorker?

  var voiceprint: LiveVoiceprintQueue? {
    get { input.voiceprint.withLock { $0 } }
    set { input.voiceprint.withLock { $0 = newValue } }
  }

  var progress: AsyncStream<SpeakerTimeline> { output.progress.stream }

  init(
    plan: SpeakerDiarizationPlan, paths: MeetingPaths, meetingID: UUID, ledger: DiagnosticEventLedger,
    meetingHash: String, resuming pause: SpeakerPause? = nil, input: SpeakerInput = SpeakerInput()
  ) {
    let output = SpeakerOutput(ledger: ledger, meetingHash: meetingHash, resuming: pause)
    let file = SpeakerTimelineFile(paths: paths, meetingID: meetingID)
    let initial = SpeakerWorker(
      timeline: pause?.timeline ?? SpeakerTimeline(model: .init(assetRevision: plan.assetRevision)),
      output: output, file: file, resuming: pause)
    sealed = pause == nil ? nil : initial
    self.file = file
    self.input = input
    self.output = output
    result = Task.detached(executorPreference: SpeakerExecutor(), priority: .utility) {
      // 只有本任务接触模型、mel 前端和流式状态。暂停只交接值类型的快照。
      defer { output.progress.continuation.finish() }
      var worker = initial
      return await worker.run(input: input, plan: plan, resuming: pause)
    }
  }

  func push(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
    input.push(buffer, at: time)
  }

  func record(numbers: [SpeakerTimeline.Number]) {
    output.record(numbers)
  }

  /// 追加会中定稿判给编号的行。同一行身份只记第一次。
  func record(finalLabels: [SpeakerTimeline.FinalLabel]) {
    output.record(finalLabels)
  }

  /// 调用方已等到采集收尾。最后一批进度收完后在主线程补判，再写盘、取状态、释放。
  func pause(
    progress: Task<Void, Never>, finalize: @escaping @MainActor @Sendable () async -> Void
  ) async -> SpeakerPause? {
    let start = ProcessInfo.processInfo.systemUptime
    input.pauseFinalizer.withLock { $0 = finalize }
    input.finish()
    defer { input.pauseFinalizer.withLock { $0 = nil } }
    // 暂停通常等在飞的加载。若此时又点了结束，封掉的进度流会唤醒这里，不等同步加载。
    await progress.value
    guard output.loaded, let snapshot = await result.value?.pause else { return nil }
    output.log(input, stage: "pauseRelease", outcome: "released", gapFlushes: snapshot.gapFlushes,
               start: start)
    return snapshot
  }

  /// Core ML 的同步加载无法中断。结束时先封进度流，也让已经开始的暂停收尾不用等它。
  func cancelPendingLoadAtStop() {
    if output.resolveLoad(.cancelled, input: input) {
      cancel()
      output.progress.continuation.finish()
    }
  }

  /// 采集排空后封口。只冲刷模型并结束进度流，留出速记最后几句的归属机会。
  func drain() async -> SpeakerTimeline? {
    cancelPendingLoadAtStop()
    guard output.loaded else { return nil }
    input.finish()
    return await result.value?.timeline
  }

  /// 调用方在 drain 和速记都完成后给出最终编号。此前的限频写已经全部结束。
  func close(
    numbers: [SpeakerTimeline.Number], finalLabels: [SpeakerTimeline.FinalLabel]
  ) async -> SpeakerDiarizationSummary? {
    if !output.loaded {
      guard var previous = sealed else { return nil }
      output.record(numbers)
      output.record(finalLabels)
      return previous.close(input: input)
    }
    guard var worker = await result.value else {
      await keep(numbers: numbers, finalLabels: finalLabels)
      return nil
    }
    output.record(numbers)
    output.record(finalLabels)
    return worker.close(input: input)
  }

  /// 后台任务失败后，把到当时为止的编号表和定稿标注写一次盘，散会发布沿用已有部分。
  /// 时间线停在失败那一刻；还没有任何编号时不写（加载失败的会和以前一样没有旁路文件）。
  func keep(numbers: [SpeakerTimeline.Number], finalLabels: [SpeakerTimeline.FinalLabel]) async {
    output.record(numbers)
    output.record(finalLabels)
    guard var timeline = output.failedTimeline, !output.numbers.isEmpty else { return }
    timeline.numbers = output.numbers
    timeline.finalLabels = output.finalLabels
    let file = file
    // 后台任务已经结束，这里是唯一的写者。不在主线程做 I/O。
    await Task.detached(priority: .utility) {
      try? file.write(timeline)
    }.value
  }

  /// 后台任务没能冲刷到底：加载、转换、推理、写盘失败，或被取消。进度流结束后才有意义。
  /// 没加载成功（含冷加载中结束、加载失败）直接算失败，不等无法中断的 Core ML 加载返回。
  var failed: Bool {
    get async {
      guard output.loaded else { return true }
      return await result.value == nil
    }
  }

  func cancel() {
    result.cancel()
    input.disable()
  }
}

/// 会中分人时间线落盘。每次整份覆盖前核对目录里仍是开录时那一场，换成了另一场就抛错不写。
struct SpeakerTimelineFile: Sendable {
  let paths: MeetingPaths
  let meetingID: UUID

  func write(_ timeline: SpeakerTimeline) throws {
    let data = try JSONEncoder().encode(timeline)
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    try data.write(to: paths.liveSpeakers, options: .atomic)
  }
}

/// 加载和追赶推理都可能长时间同步执行，交给单独的串行队列，不占 Swift 协作线程池。
/// 最低系统为 macOS 15.0，DispatchQueue 从 15.4 才直接遵循 TaskExecutor。
final class SpeakerExecutor: TaskExecutor {
  private let queue = DispatchQueue(label: "com.justsaid.speakers.model", qos: .utility)

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }
}

extension SpeakerDiarizationPlan {
  func loadModels() async throws -> Nemotron3Models {
    try await Nemotron3Models.load(
      config: .fast32, directory: directory, computeUnits: .cpuAndNeuralEngine)
  }
}

struct SpeakerBlock: Sendable {
  let samples: [Float]
  let time: Double
  let duration: Double
}

/// 单段的转换和限长队列。采集先接上它，分离器可等前段释放后再接管。
final class SpeakerInput: Sendable {
  private struct Pending {
    var blocks: ArraySlice<SpeakerBlock> = []
    var samples = 0
    var droppedSeconds = 0.0
    var firstDropped: Double?

    mutating func append(_ block: SpeakerBlock) {
      blocks.append(block)
      samples += block.samples.count
      while samples > 120 * 16_000 {
        let old = removeFirst()
        if firstDropped == nil { firstDropped = old.time }
        droppedSeconds += old.duration
      }
    }

    mutating func removeFirst() -> SpeakerBlock {
      let block = blocks.removeFirst()
      samples -= block.samples.count
      // ArraySlice 保留底层存储，定期放掉已经消费的样本。
      if blocks.isEmpty {
        blocks = []
      } else if blocks.startIndex >= 256 {
        blocks = ArraySlice(Array(blocks))
      }
      return block
    }
  }

  fileprivate let voiceprint = Mutex<LiveVoiceprintQueue?>(nil)
  private let conversion = DispatchQueue(label: "com.justsaid.speakers.pcm", qos: .utility)
  // converter 及其内部的 AVAudioConverter 只在 conversion 串行队列上使用。
  private let converter = PCMBufferConverter(
    outputFormat: AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!,
    primeMethod: .none)
  private let accepting = Atomic(true)
  private let pending = Mutex(Pending())
  fileprivate let pauseFinalizer = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
  // 只合并唤醒信号。实际音频按样本数限长，不按回调次数估算。
  fileprivate let wake = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))

  func push(_ buffer: AVAudioPCMBuffer, at time: Double) {
    guard accepting.load(ordering: .relaxed), buffer.frameLength > 0 else { return }
    let owned = try? SendablePCMBuffer(copying: buffer)
    conversion.async { [self] in
      guard accepting.load(ordering: .relaxed) else { return }
      do {
        guard let owned else { throw TranscriptionAudioError.bufferAllocationFailed }
        let duration = Double(owned.value.frameLength) / owned.value.format.sampleRate
        let mono = try converter.convert(owned.value)
        guard let data = mono.floatChannelData?[0] else {
          throw TranscriptionAudioError.converterUnavailable
        }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(mono.frameLength)))
        let block = SpeakerBlock(samples: samples, time: time, duration: duration)
        pending.withLock { $0.append(block) }
        wake.continuation.yield()
        voiceprint.withLock { $0 }?.push(.pcm(samples, at: time))
      } catch {
        accepting.store(false, ordering: .relaxed)
        wake.continuation.finish(throwing: error)
      }
    }
  }

  func next() -> (SpeakerBlock, Double?)? {
    pending.withLock { state in
      guard !state.blocks.isEmpty else { return nil }
      defer { state.firstDropped = nil }
      return (state.removeFirst(), state.firstDropped)
    }
  }

  var queuedSeconds: Double { pending.withLock { Double($0.samples) / 16_000 } }
  fileprivate var droppedSeconds: Double { pending.withLock { $0.droppedSeconds } }

  fileprivate func finish() {
    conversion.async { [self] in
      accepting.store(false, ordering: .relaxed)
      wake.continuation.finish()
    }
  }

  func disable() {
    accepting.store(false, ordering: .relaxed)
    wake.continuation.finish()
    conversion.async { [self] in pending.withLock { $0 = Pending() } }
  }
}

/// 加载结果只能确定一次。主线程只追加编号，后台交付快照和写文件时取最新值，锁内不做 I/O。
private final class SpeakerOutput: Sendable {
  enum LoadOutcome: String { case success, disabled, cancelled }
  private let loadStart = ProcessInfo.processInfo.systemUptime
  private let load = Mutex<LoadOutcome?>(nil)
  private let ledger: DiagnosticEventLedger
  private let meetingHash: String
  let progress = AsyncStream<SpeakerTimeline>.makeStream(bufferingPolicy: .bufferingNewest(1))
  private let assigned: Mutex<[SpeakerTimeline.Number]>
  private let labels: Mutex<[SpeakerTimeline.FinalLabel]>
  private let failed = Mutex<SpeakerTimeline?>(nil)

  private let isReload: Bool
  private let priorFlushes: Int

  /// 后台任务失败时留下的时间线，只在任务结束后读。
  var failedTimeline: SpeakerTimeline? {
    get { failed.withLock { $0 } }
    set { failed.withLock { $0 = newValue } }
  }

  init(ledger: DiagnosticEventLedger, meetingHash: String, resuming pause: SpeakerPause?) {
    assigned = Mutex(pause?.timeline.numbers ?? [])
    labels = Mutex(pause?.timeline.finalLabels ?? [])
    isReload = pause != nil
    priorFlushes = pause?.gapFlushes ?? 0
    self.ledger = ledger
    self.meetingHash = meetingHash
  }

  var loaded: Bool { load.withLock { $0 == .success } }

  func resolveLoad(_ outcome: LoadOutcome, input: SpeakerInput, detail: String? = nil) -> Bool {
    let first = load.withLock { current in
      guard current == nil else { return false }
      current = outcome
      return true
    }
    if first {
      let result = detail ?? (isReload && outcome == .disabled ? "failed" : outcome.rawValue)
      log(input, stage: isReload ? "pauseReload" : "load", outcome: result, gapFlushes: priorFlushes,
          start: loadStart)
    }
    return first
  }

  func log(
    _ input: SpeakerInput, stage: String, outcome: String, gapFlushes: Int, start: Double? = nil
  ) {
    var fields = DiagnosticEventFields(
      family: "audio", operation: "speakerDiarization", purpose: "recording", origin: "app",
      meetingHash: meetingHash, stage: stage, outcome: outcome,
      latencyMs: start.map { Int((ProcessInfo.processInfo.systemUptime - $0) * 1000) })
    fields.diarizationQueuedSeconds = input.queuedSeconds
    fields.diarizationDroppedSeconds = input.droppedSeconds
    fields.diarizationGapFlushes = gapFlushes
    ledger.append(event: "recording.speakerDiarization", source: "SpeakerDiarizationStage", fields: fields)
  }

  var numbers: [SpeakerTimeline.Number] { assigned.withLock { $0 } }
  var finalLabels: [SpeakerTimeline.FinalLabel] { labels.withLock { $0 } }

  func record(_ finalLabels: [SpeakerTimeline.FinalLabel]) {
    labels.withLock { existing in
      for entry in finalLabels
      where !existing.contains(where: { $0.t0 == entry.t0 && $0.occurrence == entry.occurrence }) {
        existing.append(entry)
      }
    }
  }

  func record(_ numbers: [SpeakerTimeline.Number]) {
    assigned.withLock { existing in
      for entry in numbers {
        guard !existing.contains(where: { $0.slot == entry.slot || $0.number == entry.number })
        else { continue }
        existing.append(entry)
      }
    }
  }
}

private struct SpeakerWorker: Sendable {
  // 时钟按模型的物理槽延长区间。只有恢复失败才需要把本段的槽映射到空闲的会议槽。
  // 映射在交付快照时完成，旧区间不变。八个槽用完后，不给新声音冒用旧编号。
  private var raw: SpeakerTimeline
  var timeline: SpeakerTimeline {
    guard let slots else { return raw }
    var snapshot = raw
    let tail = raw.intervals.dropFirst(firstNewInterval).compactMap { entry -> SpeakerTimeline.Interval? in
      guard slots.indices.contains(entry.slot) else { return nil }
      return .init(slot: slots[entry.slot], t0: entry.t0, t1: entry.t1)
    }
    snapshot.intervals.replaceSubrange(firstNewInterval..., with: tail)
    return snapshot
  }

  let output: SpeakerOutput
  let file: SpeakerTimelineFile
  private var clock = SpeakerStreamClock()
  private var lastWrite: ContinuousClock.Instant?
  private var gapFlushes = 0
  private var sampleCount = 0
  private var operation = "load"
  private(set) var pause: SpeakerPause?
  private var slots: [Int]?
  private let firstNewInterval: Int

  init(timeline: SpeakerTimeline, output: SpeakerOutput, file: SpeakerTimelineFile, resuming pause: SpeakerPause?) {
    sampleCount = pause?.samples ?? 0
    gapFlushes = pause?.gapFlushes ?? 0
    slots = pause?.slots
    self.raw = timeline
    firstNewInterval = timeline.intervals.count
    self.output = output
    self.file = file
  }

  mutating func run(
    input: SpeakerInput, plan: SpeakerDiarizationPlan, resuming previous: SpeakerPause?
  ) async -> SpeakerWorker? {
    do {
      try Task.checkCancellation()
      let models = try await plan.loadModels()
      try Task.checkCancellation()
      var stream: Nemotron3Diarizer
      if let previous {
        let detail: String
        let sameRevision = plan.assetRevision == previous.revision
        if sameRevision,
          let restored = try? Nemotron3Diarizer(config: .fast32, models: models, resuming: previous.state)
        {
          stream = restored
          detail = "restored"
        } else {
          // 新流的物理槽从零开始，不能把新人的活动累加到旧人的编号上。
          let used = Set(previous.timeline.intervals.map(\.slot))
          slots = (0..<Nemotron3Config.fast32.numSpeakers).filter { !used.contains($0) }
          stream = Nemotron3Diarizer(config: .fast32, models: models)
          detail = sameRevision ? "invalidState" : "revisionChanged"
        }
        guard output.resolveLoad(.success, input: input, detail: detail) else { return nil }
      } else {
        guard output.resolveLoad(.success, input: input) else { return nil }
        stream = Nemotron3Diarizer(config: .fast32, models: models)
      }
      operation = "conversion"
      for try await _ in input.wake.stream {
        while let (block, droppedAt) = input.next() {
          try Task.checkCancellation()
          operation = "inference"
          if let end = clock.captureEnd,
            block.time - end > LocalOfflineTimelineTracker.vadFlushGapThreshold || droppedAt != nil
          {
            try consume(stream.finishStream())
            let state = try stream.snapshotStreamingState()
            stream = try Nemotron3Diarizer(config: .fast32, models: models, resuming: state)
            clock = SpeakerStreamClock()
            gapFlushes += 1
          }
          if let droppedAt { raw.miss(from: droppedAt, to: block.time) }
          clock.register(samples: block.samples.count, at: block.time, duration: block.duration)
          sampleCount += block.samples.count
          stream.appendAudio(block.samples)
          try consume(stream.processBufferedAudio())
          operation = "conversion"
        }
      }
      try Task.checkCancellation()
      operation = "inference"
      try consume(stream.finishStream(), draining: true)
      if let finalize = input.pauseFinalizer.withLock({ $0 }) {
        output.progress.continuation.finish()
        await finalize()
        try write()
        pause = SpeakerPause(
          state: try stream.snapshotStreamingState(), revision: plan.assetRevision,
          timeline: timeline, samples: sampleCount, slots: slots, gapFlushes: gapFlushes)
      }
      return self
    } catch {
      if operation == "load" {
        guard output.resolveLoad(Task.isCancelled ? .cancelled : .disabled, input: input) else {
          return nil
        }
      } else {
        output.log(
          input, stage: operation, outcome: Task.isCancelled ? "cancelled" : "disabled",
          gapFlushes: gapFlushes)
      }
      output.failedTimeline = timeline
      input.disable()
      return nil
    }
  }

  mutating func close(input: SpeakerInput) -> SpeakerDiarizationSummary? {
    do {
      try write()
      output.log(input, stage: "finish", outcome: "success", gapFlushes: gapFlushes)
      return SpeakerDiarizationSummary(
        model: timeline.model.id, preset: timeline.model.preset,
        assetRevision: timeline.model.assetRevision, numberCount: timeline.numbers.count,
        coveredSeconds: Double(sampleCount) / 16_000)
    } catch {
      output.log(input, stage: operation, outcome: "disabled", gapFlushes: gapFlushes)
      return nil
    }
  }

  private mutating func consume(_ chunks: [Nemotron3ChunkResult], draining: Bool = false) throws {
    guard !chunks.isEmpty else { return }
    for chunk in chunks {
      clock.append(chunk, to: &raw)
      raw.numbers = output.numbers
      output.progress.continuation.yield(timeline)
    }
    if !draining, lastWrite.map({ $0.duration(to: .now) >= .seconds(10) }) ?? true {
      try write()
    }
  }

  private mutating func write() throws {
    operation = "write"
    raw.numbers = output.numbers
    raw.finalLabels = output.finalLabels
    try file.write(timeline)
    lastWrite = .now
    operation = "inference"
  }
}

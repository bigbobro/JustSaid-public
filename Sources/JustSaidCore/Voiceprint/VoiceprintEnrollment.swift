import AVFAudio
import Foundation
import Synchronization

/// 每次朗读独占一个采集器。麦克风串行交付 PCM，取消可从主线程立即清空。
@MainActor package final class VoiceprintReading {
  package static let limitSeconds = 30
  private let mic: MicrophoneCapture
  private let samples = Mutex<[Float]?>([])
  private var snapshot: VoiceprintSnapshot?
  private let store: VoiceprintStore
  private var cancelled = false

package enum InputError: Error { case noInput, conversion, capture, timeout }

private struct Signal {
  var seconds = 0.0
  var level: Float = 0
  var lastUpdate = ContinuousClock.Instant.now
  var failure: InputError?
}

private let signal = Mutex(Signal())
private var started = false

package var inputDevice: MicrophoneInputDevice? { mic.confirmedReadingDevice }

package var meter: (level: Float, seconds: Double) {
  signal.withLock { value in
    let recent = value.lastUpdate.duration(to: .now) < .milliseconds(300)
    return (recent ? value.level : 0, value.seconds)
  }
}

nonisolated private func observe(_ buffer: AVAudioPCMBuffer) {
  let level = RecordingSession.normalizedLevel(rms: RecordingSession.bufferRMS(buffer))
  let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
  signal.withLock { value in
    value.seconds += seconds
    value.lastUpdate = .now
    value.level = level
  }
}

package func checkInput() throws {
  if let failure = signal.withLock({ $0.failure }) { throw failure }
  if mic.firstCaptureFailure != nil || mic.captureLossStats.droppedByOverload > 0 {
    throw InputError.capture
  }
}

// 测试独占这次采集。既不读档案也不留 PCM，没有可用于 finish 的快照。
package func startTest(target: MicrophoneInputTarget? = nil) async throws {
  guard !started, !cancelled else { throw InputError.capture }
  started = true
  do {
    try await mic.startInMemory(target: target) { [weak self] buffer, _ in
      guard buffer.frameLength > 0 else { return }
      self?.observe(buffer)
    }
    try Task.checkCancellation()
    if cancelled { throw CancellationError() }
  } catch {
    discardCapture()
    throw error
  }
}

package func stopAndWait() async {
  cancel()
  // cancelPendingStart 只排队拆除。等同一采集队列处理完，再允许 UI 开下一次。
  try? await mic.stop()
  await mic.drainCancelledStartAudio()
}

  package init(store: VoiceprintStore = .shared,
    mic: MicrophoneCapture = MicrophoneCapture(aecEnabledProvider: { false }))
  {
    self.store = store
    self.mic = mic
  }

  package func start(
    target: MicrophoneInputTarget? = nil, verificationBeforeCapture: (@MainActor () -> Void)? = nil
  ) async throws {
  guard !started, !cancelled else { throw InputError.capture }
  started = true
    let state = try await store.snapshot()
    guard !cancelled, snapshot == nil, state.profiles.first(where: \.isSelf)?.deletionPending != true,
      let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
    else { throw VoiceprintFailure.unavailable }
    snapshot = state
    let converter = PCMBufferConverter(
      outputFormat: format, primeMethod: .none, downmix: .average)
    let limit = Self.limitSeconds * 16_000
    do {
      verificationBeforeCapture?()
    guard !cancelled else { throw CancellationError() }
      try await mic.startInMemory(target: target) { [weak self] buffer, _ in
      guard buffer.frameLength > 0 else { return }
        let mono = try? converter.convert(SendablePCMBuffer(copying: buffer).value)
      // 流式重采样可能暂时没有输出。真正的转换错误仍使整次录音失效。
      if let mono {
        guard mono.frameLength > 0 else { return }
        self?.observe(mono)
      }
        self?.samples.withLock { values in
          guard let count = values?.count else { return }
          guard let mono, let channel = mono.floatChannelData?[0],
            count + Int(mono.frameLength) <= limit else {
          self?.signal.withLock { $0.failure = mono?.floatChannelData == nil ? .conversion : .timeout }
            values = nil
            return
          }
          values?.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(mono.frameLength)))
        }
      }
      try Task.checkCancellation()
      if cancelled { throw CancellationError() }
    } catch {
      // 外部取消可能早于麦克风创建启动代次。失败时仍须关闭这个独占采集器的最新代次。
      discardCapture()
      throw error
    }
  }

  package func cancel() {
    guard !cancelled else { return }
    discardCapture()
  }

  private func discardCapture() {
    cancelled = true
    samples.withLock { $0 = nil }
    mic.cancelPendingStart()
  }

  package func finish(engine: VoiceprintExtractor) async throws {
    guard let snapshot, !cancelled else { throw CancellationError() }
    self.snapshot = nil
    defer { samples.withLock { $0 = nil } }
  do { try await mic.stop() } catch { throw InputError.capture }
  try Task.checkCancellation()
  guard !cancelled else { throw CancellationError() }
  try checkInput()
  guard samples.withLock({ $0?.isEmpty == false }) else {
    throw mic.captureLossStats.capturedFrames == 0 ? InputError.noInput : InputError.conversion
  }
    guard let pcm = samples.withLock({ $0 }) else { throw VoiceprintFailure.unavailable }
    let vector = try await engine.extract(mono16k: pcm)
    try Task.checkCancellation()
    guard !cancelled else { throw CancellationError() }
    let reading = VoiceprintMeeting(meetingID: UUID(), date: Date(), track: .reading,
      ranges: [0..<(Double(pcm.count) / 16_000)], vector: vector)
    try await store.saveReading(reading, snapshot: snapshot)
  }
}

extension VoiceprintStore {
  // 保存和撤问在同一个 actor 上连续完成，避免撤掉按新声音刚问的问题。
  fileprivate func saveReading(_ reading: VoiceprintMeeting, snapshot: VoiceprintSnapshot) throws {
    let previous = snapshot.profiles.first(where: \.isSelf)
    let person = previous == nil ? selfID() : nil
    try register([reading], nickname: previous?.nickname ?? "我", isSelf: true,
      replacing: previous?.id, person: person, generation: snapshot.generation)
    // 换了声音，照旧声音问的不作数。声音已经存好，撤不掉也不算登记失败。
    if previous != nil { try? MeetingStore.withdrawSelfQuestions() }
  }
}

package enum VoiceprintEnrollment {
  private static let rules = VoiceprintQuality.uncalibratedV1

  /// 熟人登记由调用方先展示并确认整组。
  package static func confirmedMeeting(
    meetingID: UUID, date: Date, track: VoiceprintMeeting.Track, ranges: [Range<Double>],
    file: URL, reference: URL? = nil, engine: VoiceprintExtractor
  ) async throws -> VoiceprintMeeting {
    guard track != .reading, !ranges.isEmpty else { throw VoiceprintStore.Error.invalid }
    var vectors: [[Float]] = []
    for range in ranges {
      vectors.append(try await engine.extract(file: file, seconds: range, reference: reference))
    }
    try rules.checkConsistency(vectors)
    return VoiceprintMeeting(meetingID: meetingID, date: date, track: track, ranges: ranges,
      vector: try VoiceprintFusion.fuse(meetings: [vectors]))
  }
}

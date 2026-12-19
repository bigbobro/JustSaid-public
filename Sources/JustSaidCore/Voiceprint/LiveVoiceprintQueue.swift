import Foundation
import Synchronization

/// 每次开会或继续创建一个消费者，暂停取消并丢弃。只接分人已转换的系统声副本。
final class LiveVoiceprintQueue: Sendable {
  enum Event: Sendable {
    case pcm([Float], at: Double)
    case timeline(SpeakerTimeline)
  }

  enum Outcome { case cancelled, abandoned }

  private let overflow = Atomic(false)
  private let input: AsyncStream<Event>.Continuation
  private let task: Task<Outcome, Never>

  init(
    edge: Double, length: Double, backlogSeconds: Double,
    busy: @escaping @Sendable () -> Bool = LiveVoiceprintQueue.busy,
    makeExtractor: @escaping @Sendable () throws -> VoiceprintExtractor,
    accept: @escaping @Sendable (VoiceprintWindow, [Float]) async -> Void
  ) {
    // 同时限制等待中的事件数和已经消费、仍在等时间线的 PCM 时长。
    let channel = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingOldest(512))
    input = channel.continuation
    task = Task.detached(executorPreference: SpeakerExecutor(), priority: .background) {
      defer { channel.continuation.finish() }
      var audio = VoiceprintPCM()
      var extractor: VoiceprintExtractor?
      do {
        for await event in channel.stream {
          try Task.checkCancellation()
          switch event {
          case .pcm(let samples, let time):
            guard audio.append(samples, at: time, limit: backlogSeconds) else { return .abandoned }
          case .timeline(let timeline):
            guard let start = audio.start else { continue }
            let windows = timeline.voiceprintWindows(edge: edge, length: length, from: start)
            for window in windows {
              guard let samples = audio.take(window.seconds) else { continue }
              while busy() { try await Task.sleep(for: .milliseconds(250)) }
              try Task.checkCancellation()
              let engine = try extractor ?? makeExtractor()
              extractor = engine
              do {
                let vector = try await engine.extract(mono16k: samples)
                try Task.checkCancellation()
                await accept(window, vector)
              } catch let failure as VoiceprintFailure {
                switch failure {
                case .unavailable, .modelIntegrityFailed: return .abandoned
                case .tooShort, .noSpeech, .clipped, .excessSilence, .referenceOverlap, .inconsistent:
                  continue
                }
              }
            }
            // 长时间静音或没人领号也要前移，不让旧 PCM 占满队列。
            audio.discard(before: timeline.coveredUntil - length - 2 * edge - 0.20)
          }
        }
      } catch is CancellationError {
        return .cancelled
      } catch {
        return .abandoned
      }
      return .cancelled
    }
  }

  static func busy() -> Bool {
    var average = 0.0
    return getloadavg(&average, 1) == 1 && average >= Double(ProcessInfo.processInfo.activeProcessorCount)
  }

  func push(_ event: Event) {
    if case .dropped = input.yield(event) {
      overflow.store(true, ordering: .releasing)
      input.finish()
      task.cancel()
    }
  }

  func cancel() {
    input.finish()
    task.cancel()
  }

  var outcome: Outcome {
    get async {
      let result = await task.value
      return overflow.load(ordering: .acquiring) ? .abandoned : result
    }
  }

  deinit { task.cancel() }
}

/// 时钟按块锚定。发现采集断点时只保留新一段，绝不拼接断点两侧的声音。
struct VoiceprintPCM {
  private var samples: ArraySlice<Float> = []
  private(set) var start: Double?
  private static let rate = 16_000.0

  mutating func append(_ block: [Float], at time: Double, limit: Double) -> Bool {
    guard time.isFinite, time >= 0 else { return false }
    if let start,
      abs(time - start - Double(samples.count) / Self.rate) > IncrementalM4AWriter.gapThresholdSeconds
    {
      samples = []
      self.start = nil
    }
    if start == nil { start = time }
    guard Double(samples.count + block.count) <= limit * Self.rate else { return false }
    samples.append(contentsOf: block)
    return true
  }

  mutating func take(_ seconds: Range<Double>) -> [Float]? {
    guard let start,
      let lower = Int(exactly: ((seconds.lowerBound - start) * Self.rate).rounded()),
      let upper = Int(exactly: ((seconds.upperBound - start) * Self.rate).rounded()),
      lower >= 0, upper <= samples.count, upper > lower
    else { return nil }
    let result = Array(samples[(samples.startIndex + lower)..<(samples.startIndex + upper)])
    discard(before: seconds.upperBound)
    return result
  }

  mutating func discard(before time: Double) {
    guard let start, time > start else { return }
    let count = Int(min(Double(samples.count), ((time - start) * Self.rate).rounded()))
    samples = samples.dropFirst(count)
    self.start = start + Double(count) / Self.rate
  }
}

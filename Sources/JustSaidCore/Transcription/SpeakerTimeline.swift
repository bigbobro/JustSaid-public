import FluidAudio
import Foundation

public struct SpeakerDiarizationSummary: Codable, Equatable, Sendable {
  public let model: String
  public let preset: String
  public let assetRevision: String
  public let numberCount: Int
  public let coveredSeconds: TimeInterval
}

/// 会议目录里的 v1 数据。模型状态、逐帧概率和音频不属于这个类型。
struct SpeakerTimeline: Codable, Sendable {
  struct Model: Codable {
    var id = "nemotron-3-diarization"
    var preset = "fast32"
    let assetRevision: String
  }

  struct Gap: Codable {
    let t0: TimeInterval
    var t1: TimeInterval
  }

  struct Number: Codable {
    let slot: Int
    let number: Int
  }

  struct Interval: Codable {
    let slot: Int
    let t0: TimeInterval
    var t1: TimeInterval
  }

  /// 会中已经定稿判给编号的系统声行。行身份同 `LiveTranscriptRowID`（source 固定为系统声）。
  /// 散会发布沿用它，不按完整时间线重判这些行（会中区间要到 0.20 秒才进时间线，重判可能不同）。
  struct FinalLabel: Codable, Equatable, Sendable {
    let t0: TimeInterval
    let occurrence: Int
    let number: Int
  }

  var version = 1
  let model: Model
  var frameSeconds = 0.01
  var coveredUntil: TimeInterval = 0
  var uncovered: [Gap] = []
  var numbers: [Number] = []
  var intervals: [Interval] = []
  /// 票 03 起写入；旧文件没有这个键时为 nil，照常读。
  var finalLabels: [FinalLabel]?

  mutating func miss(from start: Double, to end: Double) {
    guard end > start else { return }
    if let last = uncovered.last, start <= last.t1 + 0.000_001 {
      uncovered[uncovered.count - 1].t1 = max(end, last.t1)
    } else {
      uncovered.append(Gap(t0: start, t1: end))
    }
  }
}

/// 一段连续的 mel 输入。帧只按顺序消费，保留秒级采集锚点，游标只向前走。
/// 每次换流重建本段，外面的时间线仍用会议时钟。
struct SpeakerStreamClock {
  private struct Anchor {
    let sample: Int
    let time: TimeInterval
  }

  private struct Run {
    let start: TimeInterval
    var frames = 0
    var interval: Int?
  }

  private var anchors: [Anchor] = []
  private var cursor = 0
  private var sampleCount = 0
  private var frame = 0
  private var runs = [Run?](repeating: nil, count: Nemotron3Config.fast32.numSpeakers)
  private(set) var captureEnd: TimeInterval?

  /// 导入没有暂停和采集缺口，帧号直接对应从文件起点算起的样本数。
  mutating func registerFileSamples(_ count: Int) {
    sampleCount += count
  }

  mutating func register(samples: Int, at time: Double, duration: Double) {
    if anchors.last.map({ sampleCount - $0.sample >= 16_000 }) ?? true
      || time - (captureEnd ?? time) > IncrementalM4AWriter.gapThresholdSeconds
    {
      anchors.append(Anchor(sample: sampleCount, time: time))
    }
    sampleCount += samples
    captureEnd = time + duration
  }

  mutating func append(_ chunk: Nemotron3ChunkResult, to timeline: inout SpeakerTimeline) {
    // 与 Nemotron3Diarizer.segments 的默认阈值和最短持续时间一致。跨批的活动不能按批截断。
    let count = min(chunk.frameCount, (sampleCount + 159) / 160 - frame)
    guard count > 0 else { return }
    for index in 0..<count {
      let sample = frame * 160
      while cursor + 1 < anchors.count, anchors[cursor + 1].sample <= sample { cursor += 1 }
      let anchor = anchors.isEmpty ? Anchor(sample: 0, time: 0) : anchors[cursor]
      let start = anchor.time + Double(sample - anchor.sample) / 16_000
      let end = min(sample + 160, sampleCount)
      let stop = anchor.time + Double(end - anchor.sample) / 16_000
      if start - timeline.coveredUntil > IncrementalM4AWriter.gapThresholdSeconds {
        timeline.miss(from: timeline.coveredUntil, to: start)
        runs = Array(repeating: nil, count: runs.count)
      }
      for slot in 0..<chunk.numSpeakers {
        guard chunk.probabilities[index * chunk.numSpeakers + slot] > 0.5 else {
          runs[slot] = nil
          continue
        }
        var run = runs[slot] ?? Run(start: start)
        run.frames += 1
        if let interval = run.interval {
          timeline.intervals[interval].t1 = stop
        } else if Float(run.frames) * 0.01 >= 0.2 {
          run.interval = timeline.intervals.count
          timeline.intervals.append(.init(slot: slot, t0: run.start, t1: stop))
        }
        runs[slot] = run
      }
      frame += 1
      timeline.coveredUntil = stop
    }
  }
}

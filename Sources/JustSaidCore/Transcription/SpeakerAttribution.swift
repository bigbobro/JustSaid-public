import Foundation

/// 一句系统声的说话人判定。会中标注和散会发布共用，只看 `t0`、`t1` 和时间线，不看文字。
enum SpeakerAttribution: Equatable, Sendable {
  enum Skip: String, Sendable {
    /// 句内没有任何活动。
    case silent
    /// 句内活动合计不到 0.3 秒。
    case brief
    /// 主讲占全部活动不到七成。
    case mixed
    /// 主讲过线但还没有编号。
    case unnumbered
  }

  /// 时间线还没覆盖到句尾。
  case pending
  case unlabeled(Skip)
  case speaker(Int)
}

enum SpeakerDominance: Equatable, Sendable {
  case slot(Int)
  case skip(SpeakerAttribution.Skip)
}

extension SpeakerTimeline {
  static let dominantShare = 0.7
  static let minimumActivity = 0.3
  static let numberingActivity = 5.0
  /// 与阶段 0 补测 B 的归属脚本同一容差，边界上的浮点误差不改变判定。
  static let tolerance = 1e-9

  /// 各槽在 `[t0, t1]` 内的活动秒数。两人同时说各算各的。
  func activity(from t0: TimeInterval, to t1: TimeInterval) -> [Int: TimeInterval] {
    var seconds: [Int: TimeInterval] = [:]
    for interval in intervals where interval.t0 < t1 && interval.t1 > t0 {
      seconds[interval.slot, default: 0] += min(t1, interval.t1) - max(t0, interval.t0)
    }
    return seconds
  }

  /// 句内的主讲槽位；总活动不足或主讲不过七成时给出不标的原因。不看编号，也不看覆盖。
  func dominantSlot(from t0: TimeInterval, to t1: TimeInterval) -> SpeakerDominance {
    let seconds = activity(from: t0, to: t1)
    let total = seconds.values.reduce(0, +)
    // 同样多时取槽号小的，和脚本里 `v.index(max(v))` 一致。
    guard let top = seconds.min(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key })
    else { return .skip(.silent) }
    if total + Self.tolerance < Self.minimumActivity { return .skip(.brief) }
    if top.value + Self.tolerance < Self.dominantShare * total { return .skip(.mixed) }
    return .slot(top.key)
  }

  /// 按给定编号表判一句。时间线没覆盖到 `t1` 时待定。
  func attribute(from t0: TimeInterval, to t1: TimeInterval, numbers: [Int: Int]) -> SpeakerAttribution {
    guard coveredUntil + Self.tolerance >= t1 else { return .pending }
    switch dominantSlot(from: t0, to: t1) {
    case .skip(let skip): return .unlabeled(skip)
    case .slot(let slot): return numbers[slot].map(SpeakerAttribution.speaker) ?? .unlabeled(.unnumbered)
    }
  }
}

/// 编号表。槽位到句尾累计满 5 秒、并且第一次成为定稿句的主讲时领下一个编号，给出后不变。
struct SpeakerNumbering: Equatable, Sendable {
  private(set) var numbers: [Int: Int] = [:]

  /// 定稿句只判一次。灰字不走这里，所以灰字不领号。两路一起发号时由 `next` 给下一个编号。
  mutating func attributeFinal(
    from t0: TimeInterval, to t1: TimeInterval, in timeline: SpeakerTimeline, next: Int? = nil
  ) -> SpeakerAttribution {
    guard timeline.coveredUntil + SpeakerTimeline.tolerance >= t1 else { return .pending }
    if case .slot(let slot) = timeline.dominantSlot(from: t0, to: t1), numbers[slot] == nil,
      timeline.activity(from: 0, to: t1)[slot, default: 0] + SpeakerTimeline.tolerance
        >= SpeakerTimeline.numberingActivity
    {
      numbers[slot] = next ?? numbers.count + 1
    }
    return timeline.attribute(from: t0, to: t1, numbers: numbers)
  }

  var table: [SpeakerTimeline.Number] {
    numbers.map { SpeakerTimeline.Number(slot: $0.key, number: $0.value) }.sorted { $0.number < $1.number }
  }
}

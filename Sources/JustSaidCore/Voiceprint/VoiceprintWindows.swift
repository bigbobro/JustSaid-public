import Foundation

struct VoiceprintWindow: Equatable, Sendable {
  let number: Int
  let seconds: Range<Double>

}

extension SpeakerTimeline {
  /// 按时间线而非转写切段。尚未领号的槽位也参与重叠判定。
  func voiceprintWindows(edge: Double, length: Double, from cursor: Double,
    within sentences: [VoiceprintWindow]? = nil
  ) -> [VoiceprintWindow] {
    guard edge >= 0, length >= VoiceprintQuality.uncalibratedV1.minimumSeconds,
      coveredUntil.isFinite, coveredUntil > cursor, cursor >= 0
    else { return [] }
    struct Change {
      let time: Double
      let slot: Int?
      let delta: Int
    }
    var changes = [Change]()
    func add(_ start: Double, _ end: Double, slot: Int?) {
      guard start < end, end > cursor - edge, start < coveredUntil else { return }
      changes.append(Change(time: start, slot: slot, delta: 1))
      changes.append(Change(time: min(end, coveredUntil), slot: slot, delta: -1))
    }
    for interval in intervals { add(interval.t0, interval.t1, slot: interval.slot) }
    for gap in uncovered { add(gap.t0, gap.t1, slot: nil) }

    var active = [Int?: Int]()
    var sentence = 0
    var previous = 0.0
    var windows = [VoiceprintWindow]()
    for change in changes.sorted(by: { $0.time < $1.time }) {
      if change.time > previous, active.count == 1, let entry = active.first,
        entry.value == 1, let slot = entry.key,
        let number = numbers.first(where: { $0.slot == slot })?.number
      {
        let start = max(previous + edge, cursor)
        // 新槽位持续 0.20 秒才回填。再留出换人边缘后才使用这一段。
        let end = min(change.time - edge, coveredUntil - 0.20 - edge)
        func emit(_ lower: Double, _ upper: Double) {
          var position = lower
          while position + length <= upper, position + length > position {
            windows.append(VoiceprintWindow(number: number, seconds: position..<(position + length)))
            position += length
          }
        }
        if let sentences {
          while sentence < sentences.count && sentences[sentence].seconds.upperBound <= start { sentence += 1 }
          for row in sentences[sentence...] {
            if row.seconds.lowerBound >= end { break }
            guard row.number == number else { continue }
            // 向内对齐解码帧，绝不四舍五入到上一句。
            emit((max(start, row.seconds.lowerBound) * 16_000).rounded(.up) / 16_000,
              min(end, row.seconds.upperBound))
          }
        } else {
          emit(start, end)
        }
      }
      active[change.slot, default: 0] += change.delta
      if active[change.slot] == 0 { active[change.slot] = nil }
      previous = change.time
    }
    return windows
  }
}

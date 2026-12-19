import Foundation

/// 话题卡时间段的显示写法(设计系统「话题卡的时间段」,walkthrough-1.9-fixes 票 03)。
///
/// 存盘一律是「HH:MM:SS–HH:MM:SS」(`LiveSummaryFeed` 落盘前归一),显示时整场会统一一种写法:
/// 这场会的话题最晚到不了一小时,写分:秒(`05:17–06:28`);到了一小时,所有卡都写时:分:秒
/// (`0:05:17–0:06:28`、`1:02:00–1:03:20`)。同一张卡、同一场会不混用两种写法。
/// 只认两端都是时:分:秒的标签。两段式(1.9.0 及以前模型照 schema 写的时:分,如「00:58–00:59」)
/// 分不出是时:分还是分:秒,原样显示、不参与要不要写小时——否则旧的满一小时会议里,一张过了一小时的
/// 三段式卡会把它改写成「0:00:58–0:00:59」(PR #414 评审)。其余认不出的标签同样原样显示,不猜。
public enum TopicTimeRangeDisplay {
  /// 这场会的卡要不要写小时:任何一张卡的终点到了一小时就要。
  public static func usesHours(_ labels: [String]) -> Bool {
    labels.contains { label in
      guard let range = seconds(label) else { return false }
      return range.upperBound >= 3_600
    }
  }

  public static func label(_ raw: String, usesHours: Bool) -> String {
    guard let range = seconds(raw) else { return raw }
    return "\(clock(range.lowerBound, usesHours: usesHours))–"
      + "\(clock(range.upperBound, usesHours: usesHours))"
  }

  /// 起止秒数,只认两端都是三段式(与 `LiveSummaryFeed.canonicalTimeRange` 同一口径)。
  /// 分隔符与 `ExclusionPolicy`、`LiveSummaryFeed` 的容错集一致。
  static func seconds(_ label: String) -> ClosedRange<TimeInterval>? {
    let parts =
      label
      .components(separatedBy: CharacterSet(charactersIn: "–—-~至"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard
      parts.count == 2,
      parts.allSatisfy({ $0.split(separator: ":", omittingEmptySubsequences: false).count == 3 }),
      let start = TranscriptAnchor(timecode: parts[0]).seconds,
      let end = TranscriptAnchor(timecode: parts[1]).seconds,
      start <= end
    else { return nil }
    return start...end
  }

  /// 会内时码的唯一写法:`usesHours` 为真写 `h:mm:ss`(小时不补零),否则 `mm:ss`。
  /// 界面上所有会内时码都经 `MeetingClock` 走到这里(话题时间段、锚点、计时、补充记录、待办出处)。
  public static func clock(_ seconds: TimeInterval, usesHours: Bool) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let remaining = total % 60
    if usesHours {
      return String(format: "%d:%02d:%02d", hours, minutes, remaining)
    }
    return String(format: "%02d:%02d", minutes, remaining)
  }
}

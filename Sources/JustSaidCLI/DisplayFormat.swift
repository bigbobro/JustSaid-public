import Foundation
import JustSaidCore

/// 日期和时长的写法。时区用 App 里固定的那个，没有才用系统的。
struct DisplayFormat {
  let calendar: Calendar
  private let minute: DateFormatter
  private let day: DateFormatter

  /// 直接读 App 的偏好文件，不经过 `DisplayTimeZone`：它第一次创建会写偏好。
  init() {
    let preferences = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Preferences/com.justsaid.app.plist")
    let values = (try? Data(contentsOf: preferences)).flatMap {
      try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
    }
    let pinned = (values?["justsaid.timeZone.pinned"] as? String).flatMap(TimeZone.init(identifier:))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = pinned ?? .current
    self.calendar = calendar
    func formatter(_ format: String) -> DateFormatter {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.calendar = calendar
      formatter.timeZone = calendar.timeZone
      formatter.dateFormat = format
      return formatter
    }
    minute = formatter("yyyy-MM-dd HH:mm")
    day = formatter("yyyy-MM-dd")
  }

  func minuteText(_ date: Date) -> String { minute.string(from: date) }
  func dayText(_ date: Date) -> String { day.string(from: date) }

  /// 和会议库列表同一个数：有效录音比开会时间短时，报实际录到的。
  static func duration(of reading: MeetingReading) -> String {
    guard let recorded = reading.metadata.recordedDuration, recorded > 0 else {
      return reading.metadata.status == .recording ? "进行中" : "时长未知"
    }
    let seconds = CompletenessReport.load(from: reading.paths)?.shortCoveredSeconds.map(TimeInterval.init) ?? recorded
    return "\(max(1, Int(seconds) / 60)) 分钟"
  }

  /// 「3 分 10 秒」
  static func length(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    let (hours, minutes, rest) = (total / 3_600, total % 3_600 / 60, total % 60)
    let parts = [hours > 0 ? "\(hours) 小时" : nil, minutes > 0 ? "\(minutes) 分" : nil, rest > 0 ? "\(rest) 秒" : nil]
    return total == 0 ? "不到 1 秒" : parts.compactMap(\.self).joined(separator: " ")
  }

  /// 会名里的换行会把一行说明拆开。
  static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
  }
}

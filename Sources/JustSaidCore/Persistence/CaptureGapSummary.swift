import Foundation

/// 一场会的采集缺口，按「缺了哪一路、缺多久」归总（2026-12-07，`docs/features/partial-capture-label/`）。
///
/// 只有两类算「缺」，会议库行和会议页头部据此挂标记、散会黄条和速记纪要据此写一句：
/// - 单路失败（`CaptureLegFailure`）：从首错到散会；
/// - 停止前没恢复的采集中断：从最后一次正常推进到散会。
/// 中断后已恢复的缺口已按等长静音补齐，用户没有能做的事，不挂警示，只在会议页
/// 「会中出过问题」那行中性提示里记一笔（`recoveredNote`）。
public struct CaptureGapSummary: Equatable, Sendable {
  public struct LegGap: Equatable, Sendable {
    public let leg: CaptureLegFailure.Leg
    /// 合计秒数；nil = 起点或散会时刻未知，不编造时长。
    public let seconds: Double?
  }

  /// 缺失的路，麦克风在前。
  public let missing: [LegGap]
  /// 中断后已恢复的路（同一路多段合计），麦克风在前。
  public let recovered: [LegGap]
  /// 每处缺失的完整说法（与会议页悬停同一句），供散会黄条与速记纪要逐条写。
  public let missingDescriptions: [String]

  /// - Parameter meetingDurationSeconds: 散会时刻距开始的秒数；nil = 不知道何时散会。
  public init(
    captureLegFailures: [CaptureLegFailure],
    captureInterruptions: [CaptureInterruption],
    meetingDurationSeconds: Double?
  ) {
    let end = meetingDurationSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    let unrecovered = captureInterruptions.filter { $0.recoveredSecondsIntoMeeting == nil }
    let recoveredIntervals = captureInterruptions.filter { $0.recoveredSecondsIntoMeeting != nil }

    var missingByLeg: [CaptureLegFailure.Leg: [(Double, Double)?]] = [:]
    for failure in captureLegFailures {
      missingByLeg[failure.leg, default: []].append(
        Self.interval(from: failure.firstFailureSecondsIntoMeeting, to: end))
    }
    for interruption in unrecovered {
      missingByLeg[interruption.leg, default: []].append(
        Self.interval(from: interruption.lastGoodSecondsIntoMeeting, to: end))
    }
    var recoveredByLeg: [CaptureLegFailure.Leg: [(Double, Double)?]] = [:]
    for interruption in recoveredIntervals {
      recoveredByLeg[interruption.leg, default: []].append(
        Self.interval(
          from: interruption.lastGoodSecondsIntoMeeting,
          to: interruption.recoveredSecondsIntoMeeting))
    }

    missing = Self.legOrder.compactMap { leg in
      missingByLeg[leg].map { LegGap(leg: leg, seconds: Self.unionLength($0)) }
    }
    recovered = Self.legOrder.compactMap { leg in
      recoveredByLeg[leg].map { LegGap(leg: leg, seconds: Self.unionLength($0)) }
    }
    missingDescriptions =
      captureLegFailures.map(\.missingDescription) + unrecovered.map(\.displayDescription)
  }

  public var hasMissing: Bool { !missing.isEmpty }

  /// 会议库行与会议页头部胶囊上的短标签，例如「麦克风缺 1 小时 40 分」；
  /// 两路都缺用「、」并列。没有缺失时为 nil（不挂标记）。
  public var label: String? {
    guard hasMissing else { return nil }
    return missing.map { gap in
      guard let seconds = gap.seconds else { return "\(Self.shortLegName(gap.leg))有缺失" }
      return "\(Self.shortLegName(gap.leg))缺 \(Self.durationLabel(seconds: seconds))"
    }
    .joined(separator: "、")
  }

  /// 「会中出过问题」中性行里的已恢复中断，每路一项，例如「麦克风中断约 1 分，已恢复」。
  /// 已恢复区间的起止都是非可选的有限秒数（`lastGoodSecondsIntoMeeting` 非可选、进 `recovered` 的
  /// 都有恢复秒数，meeting.json 的 JSONDecoder 拒收 NaN/Inf），所以 `seconds` 不会是 nil；
  /// 万一是 nil 就不写这一项，不另造说法。
  public var recoveredNotes: [String] {
    recovered.compactMap { gap in
      let name = Self.shortLegName(gap.leg)
      guard let seconds = gap.seconds else { return nil }
      if seconds < 60 { return "\(name)中断不到 1 分，已恢复" }
      return "\(name)中断约 \(Self.durationLabel(seconds: seconds))，已恢复"
    }
  }

  /// 标记上的短路名。悬停与黄条里的完整说法（「你的麦克风声音」「系统播放声音」）不变。
  public static func shortLegName(_ leg: CaptureLegFailure.Leg) -> String {
    switch leg {
    case .microphone: return "麦克风"
    case .systemAudio: return "系统声音"
    }
  }

  /// 缺失时长的统一写法：不到 1 分钟写「不到 1 分」；其余四舍五入到分，
  /// 「3 分」「1 小时 40 分」「2 小时」。
  public static func durationLabel(seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 60 else { return "不到 1 分" }
    let minutes = Int((seconds / 60).rounded())
    let hours = minutes / 60
    let remainder = minutes % 60
    if hours == 0 { return "\(minutes) 分" }
    if remainder == 0 { return "\(hours) 小时" }
    return "\(hours) 小时 \(remainder) 分"
  }

  private static let legOrder: [CaptureLegFailure.Leg] = [.microphone, .systemAudio]

  /// 起止都已知才是区间；起点晚于终点（时钟抖动）收成空区间。
  private static func interval(from start: Double?, to end: Double?) -> (Double, Double)? {
    guard let start, let end, start.isFinite, end.isFinite else { return nil }
    let lower = max(0, start)
    return (min(lower, end), end)
  }

  /// 同一路多段取并集再求长度，重叠部分不重复计；任一段未知则整路未知。
  private static func unionLength(_ intervals: [(Double, Double)?]) -> Double? {
    var known: [(Double, Double)] = []
    for interval in intervals {
      guard let interval else { return nil }
      known.append(interval)
    }
    known.sort { $0.0 < $1.0 }
    var total = 0.0
    var current: (Double, Double)?
    for interval in known {
      if let open = current, interval.0 <= open.1 {
        current = (open.0, max(open.1, interval.1))
      } else {
        if let open = current { total += open.1 - open.0 }
        current = interval
      }
    }
    if let open = current { total += open.1 - open.0 }
    return total
  }
}

extension MeetingMetadata {
  /// 本场的采集缺口归总；散会位置取会议时间轴上的录音时长（`recordedDuration`，扣掉睡眠暂停），
  /// 与中断时间码同轴（`docs/features/sleep-pause/`），跨暂停的未恢复中断不多算暂停段。
  public var captureGapSummary: CaptureGapSummary {
    CaptureGapSummary(
      captureLegFailures: captureLegFailures ?? [],
      captureInterruptions: captureInterruptions ?? [],
      meetingDurationSeconds: recordedDuration
    )
  }
}

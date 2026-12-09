import Foundation

/// 一场会的采集缺口，按「缺了哪一路、缺多久」归总（2026-12-07，`docs/features/partial-capture-label/`）。
///
/// 只有两类算「缺」，速记纪要据此写一句、完整转写据此在缺口处插一行（`TranscriptGapNote`）：
/// - 单路失败（`CaptureLegFailure`）：从首错到散会；
/// - 没恢复的采集中断：从最后一次正常推进到来源停止输出或散会。
/// 中断后已恢复的缺口已按等长静音补齐，用户没有能做的事，不挂警示，只在会议页
/// 「会中出过问题」那行中性提示里记一笔（`recoveredNote`）。
/// 2026-12-09 capture-source-exit 票 04 第二轮起缺口不露在外层：会议库行与会议页头部的标签、散会黄条、
/// 完整性说明区都去掉了（`bannerText` 只剩会话层日志与 `partialCaptureNotice` 用，界面不再显示）。
public struct CaptureGapSummary: Equatable, Sendable {
  public struct LegGap: Equatable, Sendable {
    public let leg: CaptureLegFailure.Leg
    /// 合计秒数；nil = 起点或散会时刻未知，不编造时长。
    public let seconds: Double?
    /// 这一路最早一段从会议第几秒起（记录里的起点）；nil = 起点未知，不编造。
    public let startSeconds: Double?
  }

  /// 缺失的路，麦克风在前。
  public let missing: [LegGap]
  /// 中断后已恢复的路（同一路多段合计），麦克风在前。
  public let recovered: [LegGap]
  /// 每处缺失的完整说法（与会议页悬停同一句），供速记纪要逐条写。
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
        Self.interval(
          from: interruption.lastGoodSecondsIntoMeeting,
          to: interruption.sourceIdleAtSeconds ?? end))
    }
    var recoveredByLeg: [CaptureLegFailure.Leg: [(Double, Double)?]] = [:]
    for interruption in recoveredIntervals {
      recoveredByLeg[interruption.leg, default: []].append(
        Self.interval(
          from: interruption.lastGoodSecondsIntoMeeting,
          to: interruption.recoveredSecondsIntoMeeting))
    }

    var missingStartByLeg: [CaptureLegFailure.Leg: [Double?]] = [:]
    for failure in captureLegFailures {
      missingStartByLeg[failure.leg, default: []].append(failure.firstFailureSecondsIntoMeeting)
    }
    for interruption in unrecovered {
      missingStartByLeg[interruption.leg, default: []].append(interruption.lastGoodSecondsIntoMeeting)
    }
    var recoveredStartByLeg: [CaptureLegFailure.Leg: [Double?]] = [:]
    for interruption in recoveredIntervals {
      recoveredStartByLeg[interruption.leg, default: []].append(interruption.lastGoodSecondsIntoMeeting)
    }

    missing = Self.legOrder.compactMap { leg in
      missingByLeg[leg].map {
        LegGap(
          leg: leg, seconds: Self.unionLength($0),
          startSeconds: Self.earliest(missingStartByLeg[leg] ?? []))
      }
    }
    recovered = Self.legOrder.compactMap { leg in
      recoveredByLeg[leg].map {
        LegGap(
          leg: leg, seconds: Self.unionLength($0),
          startSeconds: Self.earliest(recoveredStartByLeg[leg] ?? []))
      }
    }
    missingDescriptions =
      captureLegFailures.map(\.missingDescription) + unrecovered.map(\.displayDescription)
  }

  public var hasMissing: Bool { !missing.isEmpty }

  /// 某一路缺了多久、从哪里开始（capture-source-exit 票 02「缺失口径单点」）。头部与会议库的标签、
  /// 散会黄条、完整性卡的缺口说明行都按它取数，同一缺口三处起点和时长相同。nil = 这一路没有缺失记录
  /// （完整性卡只能回到「比整场短多少、位置不明」）。
  public func missingGap(for leg: CaptureLegFailure.Leg) -> LegGap? {
    missing.first { $0.leg == leg }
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

  /// 散会黄条（capture-source-exit 已批 B1–B3）：说哪场会、哪一路从什么时候起没录到、转写和纪要里少了这段。
  /// 只说缺失，已恢复的不写；没有缺失时为 nil（不出黄条）。
  /// - Parameter otherLegComplete: 只有单路失败、本场没有任何采集中断时为 true，这时另一路录全了，
  ///   照路级失败文案红线说出来（B2「麦克风录全了」）；有过中断（哪怕已恢复）就不说另一路「录全了」。
  public func bannerText(otherLegComplete: Bool) -> String? {
    guard hasMissing else { return nil }
    func part(_ gap: LegGap) -> String {
      let name = Self.shortLegName(gap.leg)
      guard let timecode = CaptureLegFailure.timecode(secondsIntoMeeting: gap.startSeconds) else {
        return "有一段没录到\(name)"
      }
      return "从 \(timecode) 起没录到\(name)"
    }
    if missing.count == 1, let gap = missing.first {
      if otherLegComplete {
        let name = Self.shortLegName(gap.leg)
        let other = Self.shortLegName(gap.leg == .microphone ? .systemAudio : .microphone)
        return "刚才的会议\(part(gap))，\(other)录全了；转写和纪要里会少\(name)这一段。"
      }
      return "刚才的会议\(part(gap))，转写和纪要里会少这一段。"
    }
    return "刚才的会议" + missing.map(part).joined(separator: "、") + "，转写和纪要里会少这些。"
  }

  /// 路名（capture-source-exit 已批文字稿：标记、悬停、黄条、完整性卡与纪要统一用「麦克风」「系统声音」）。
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

  /// 同一路几段里最早的起点；任一段起点未知则整路起点未知。
  private static func earliest(_ starts: [Double?]) -> Double? {
    var known: [Double] = []
    for start in starts {
      guard let start, start.isFinite else { return nil }
      known.append(max(0, start))
    }
    return known.min()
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

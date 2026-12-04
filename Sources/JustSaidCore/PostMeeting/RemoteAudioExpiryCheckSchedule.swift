import Foundation
import os

/// App 运行期间的云端临时录音过期检查调度(remote-audio-cleanup-timing 票 06):让保留期上界在 App 一直开着
/// 不重启时也生效。两种触发:
/// - **周期**:`tick()` 按墙上时间判断距上一次周期检查是否已过 `interval`(默认 1 小时)。App 层用一个低频计时器
///   和系统唤醒通知调 `tick()`;电脑睡眠时计时器不走,醒来后靠墙上时间立刻补上到期的检查。
/// - **任务结束**:协调者任一会后任务或清理任务结束时回调,顺带查一次(跳过一个间隔内已经试过的会议)。
///
/// 同一时刻只跑一个检查;检查进行中又来的请求合并成结束后再跑一次(保留优先级高的周期触发)。
/// 每次检查写一行诊断日志(`com.justsaid.app`/`storage`,「运行期过期检查」)。本类型不持有计时器,验证程序直接调
/// `tick()`/`requestCheck(_:)` 并注入时钟,不靠真等。只由 App 层(`AppCoordinator`)创建一个。
@MainActor
public final class RemoteAudioExpiryCheckSchedule {
  public static let defaultInterval: TimeInterval = 3_600

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "storage")

  private let tasks: PostMeetingTaskCoordinator
  public let interval: TimeInterval
  private var lastPeriodicCheck: Date
  private var running = false
  private var pending: ExpiredRemoteAudioCheckTrigger?
  /// 已跑完的检查次数(给验证程序等待用)。
  public private(set) var completedChecks = 0
  /// 最近跑完的检查的触发方式(最多留 20 条,给验证程序核对合并逻辑)。
  public private(set) var recentTriggers: [ExpiredRemoteAudioCheckTrigger] = []

  public init(tasks: PostMeetingTaskCoordinator, interval: TimeInterval = defaultInterval) {
    self.tasks = tasks
    self.interval = interval
    // 启动时的自动清理已经删过一轮,第一次周期检查从现在起算。
    lastPeriodicCheck = tasks.clock()
  }

  /// 接到协调者的「任务结束」回调上。
  public func attach() {
    tasks.taskSettledHandler = { [weak self] in
      self?.requestCheck(.taskSettled)
    }
  }

  public var isChecking: Bool { running || pending != nil }

  /// 周期检查是否到期:按墙上时间算,睡眠期间计时器停走也不会漏。到期就发起一次周期检查。
  /// 系统时间往回调(现在早于上次周期检查)时当作到期:立刻查一次并从现在重新起算,
  /// 否则周期检查会停到时钟追上为止(票 06 第二轮评审 F1)。
  public func tick() {
    let now = tasks.clock()
    let elapsed = now.timeIntervalSince(lastPeriodicCheck)
    guard elapsed < 0 || elapsed >= interval else { return }
    lastPeriodicCheck = now
    requestCheck(.periodic)
  }

  public func requestCheck(_ trigger: ExpiredRemoteAudioCheckTrigger) {
    if running {
      pending = max(pending ?? trigger, trigger)
      return
    }
    running = true
    Task { @MainActor in
      let report = await tasks.checkExpiredRemoteAudio(
        trigger: trigger, minimumRetryInterval: interval)
      // 每次检查一行(周期检查每小时一行),不记对象地址与凭据:装机后据此确认计时器在跑。
      Self.logger.notice(
        "运行期过期检查 trigger=\(String(describing: trigger), privacy: .public) storage=\(report.storageAvailable ? "ok" : "unavailable", privacy: .public) candidates=\(report.candidates, privacy: .public) started=\(report.started.count, privacy: .public)"
      )
      completedChecks += 1
      recentTriggers = Array((recentTriggers + [trigger]).suffix(20))
      running = false
      if let next = pending {
        pending = nil
        requestCheck(next)
      }
    }
  }
}

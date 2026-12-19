import Combine
import Foundation
import JustSaidCore

/// 暂停提问的内容:哪一条暂停、暂停在哪个钟点、原因。胶囊与主窗提示条读同一份。
/// 合盖暂停醒来叫「醒来提问」;主动暂停满 15 分钟、被跟踪的通话在暂停中结束、主动暂停中合盖醒来
/// 出的是同一块,只少「电脑睡眠，」(`docs/features/manual-pause/prd.md`「忘了继续」)。
public struct PausePrompt: Equatable, Sendable {
  public let pauseID: UUID
  public let sleptAt: Date
  public let cause: SleepPause.Cause

  public init(pauseID: UUID, sleptAt: Date, cause: SleepPause.Cause = .sleep) {
    self.pauseID = pauseID
    self.sleptAt = sleptAt
    self.cause = cause
  }
}

/// 整场暂停时悬浮小窗暂停带、菜单栏图标悬停提示用的那一句(`docs/features/manual-pause/` 票 02、04)。
extension SleepPauseState {
  var surfaceTitle: String { cause == .manual ? "录音已暂停" : "电脑睡眠，已暂停" }
}

/// 录音中整场暂停的接线口:电脑睡眠(`docs/features/sleep-pause/prd.md`「睡前」「醒来」「一直不答」)
/// 与用户主动暂停(`docs/features/manual-pause/prd.md`)。
///
/// 睡眠:App 层只有两个入口:`systemWillSleep()`(IOKit `kIOMessageSystemWillSleep`,返回后才放行睡眠)
/// 与 `systemDidWake()`(`NSWorkspace.didWakeNotification` 与 IOKit `kIOMessageSystemHasPoweredOn`,谁先到用谁)。适配层见 `SystemPowerHook`,
/// 验证程序直接调这两个方法注入睡眠与唤醒,不经 IOKit 与 NSWorkspace。
/// 主动暂停:顶栏、App 菜单、菜单栏右键都调 `toggleRecordingPause(origin:)`。
extension AppCoordinator {
  /// 收到「即将睡眠」后最多等多久就放行睡眠(prd「睡前」:拆采集源加写一次 meeting.json 正常在 1 秒内;
  /// 合盖进包的电脑多醒 30 秒不可取)。
  public static let sleepPauseReleaseCap: TimeInterval = 5

  /// 主动暂停满多久出一次暂停提问(Shaobo 2026-12-08 定,manual-pause prd「忘了继续」)。
  public static let manualPauseReminderDelay: TimeInterval = 15 * 60

  /// 系统即将睡眠:录音中就整场暂停,等睡前收尾做完或满上限后返回,调用方随即放行睡眠。
  /// 不在录音相位时只记 `system.sleep`,立刻返回。
  @discardableResult
  public func systemWillSleep() async -> SleepPauseReleaseOutcome {
    isSystemAsleep = true
    hasHandledWakeSinceSleep = false
    guard let session = recordingSession else { return .notPaused }
    session.noteSystemPowerTransition(.willSleep)
    guard session.beginPause(cause: .sleep) != nil else { return .notPaused }
    return await session.waitForSleepPauseToSettle(cap: Self.sleepPauseReleaseCap)
  }

  /// 系统已唤醒:仍在暂停中(合盖暂停,或主动暂停中合盖)就出暂停提问(胶囊;合盖暂停另有主窗提示条)。
  /// 没答又睡、再醒来,再问一次。
  ///
  /// 幂等:`didWakeNotification` 与 `kIOMessageSystemHasPoweredOn` 都会转进来(睡眠在「即将睡眠」之后
  /// 被中止时可能只收到后者),`system.wake` 每次睡眠只记一次,提问已在场就不重发。
  public func systemDidWake() {
    isSystemAsleep = false
    if !hasHandledWakeSinceSleep {
      hasHandledWakeSinceSleep = true
      recordingSession?.noteSystemPowerTransition(.didWake)
    }
    showPausePromptIfPaused(origin: .wake)
  }

  // MARK: - 主动暂停

  /// 顶栏「暂停录音」/「继续录音」、App 菜单与菜单栏右键「暂停记录」/「继续记录」。
  /// 暂停中(两种原因)点它都是继续:合盖暂停醒来没答时,等于暂停提问上的「继续记录」。
  /// 收尾或继续还没做完时不动:每个入口(含菜单栏右键,它只看相位)都在这里挡住,不会刚暂停就被继续掉。
  public func toggleRecordingPause(origin: PauseControlOrigin) {
    guard let session = recordingSession, session.phase == .recording,
      !isRecordingPauseTransitioning
    else { return }
    if session.sleepPause != nil {
      resumePausedMeeting(origin: origin)
    } else {
      session.beginPause(cause: .manual, origin: origin)
    }
  }

  /// 暂停或继续的那一下还没做完(收尾、起采集):入口按钮不可点、文字不变。
  public var isRecordingPauseTransitioning: Bool {
    guard let session = recordingSession, session.phase == .recording else { return false }
    if let pause = session.sleepPause, !pause.isSettled { return true }
    return pauseResumesInFlight > 0
  }

  // MARK: - 暂停提问

  /// 暂停提问「结束记录」:走胶囊结束提醒同一条结束路径(不弹结束选择,有未封口闲聊先问封口),
  /// 会议结束在暂停那一刻。
  /// 已经在结束了(别的入口先点了结束或首页开了新会议,相位已离开 recording,而 `sleepPause`
  /// 要到收尾快完才清,胶囊这段时间还在)就等于没点:不再走第二遍结束(agent-reliability 票 29)。
  public func endPausedMeetingFromPrompt() {
    guard pausePrompt != nil, recordingSession?.sleepPause != nil,
      recordingSession?.phase == .recording
    else { return }
    pausePrompt = nil
    pendingSleepEndOrigin = .prompt
    endMeetingDirectly?()
  }

  /// 暂停提问「继续记录」(胶囊,或合盖暂停的主窗提示条)。
  public func resumePausedMeetingFromPrompt(origin: PauseControlOrigin = .capsule) {
    guard pausePrompt != nil, recordingSession?.sleepPause != nil else { return }
    resumePausedMeeting(origin: origin)
  }

  /// 接着往同一场录:提问先收起。继续被又一次睡眠打断时(`resumePause` 返回 false、仍在暂停),
  /// 醒着就再问;睡着了由 `systemDidWake` 问。`origin` 只写进主动暂停的 `recording.manualResume`。
  func resumePausedMeeting(origin: PauseControlOrigin) {
    guard let session = recordingSession, session.sleepPause != nil else { return }
    pausePrompt = nil
    pauseResumesInFlight += 1
    Task { @MainActor [weak self] in
      let resumed = await session.resumePause(origin: origin)
      guard let self else { return }
      self.pauseResumesInFlight -= 1
      self.checkPauseInvariants(session)
      // 后一次点击的继续还在起采集源时,前一次被睡眠作废的继续这时才返回:不再问,等后一次的结果。
      guard !resumed, self.pauseResumesInFlight == 0, !self.isSystemAsleep else { return }
      self.showPausePromptIfPaused(origin: .wake)
    }
  }

  /// 协调层一侧的暂停不变量:会话快照补上 `pauseResumesInFlight`,与会话一侧用同一个纯函数
  /// (agent-reliability 票 13)。违反时只报告,不改状态。
  func checkPauseInvariants(_ session: RecordingSession) {
    var snapshot = session.pauseInvariantSnapshot()
    snapshot.pauseResumesInFlight = pauseResumesInFlight
    for invariant in PauseInvariants.violations(in: snapshot) {
      InvariantViolationReporter.report(
        invariant,
        source: "AppCoordinator",
        detail: "pauseResumesInFlight=\(pauseResumesInFlight)",
        ledger: .shared
      )
    }
  }

  /// 「结束记录」遇到未封口闲聊时先弹封口确认;那个框被取消(「返回继续录」)而会议仍在暂停,
  /// 暂停提问回到原处。
  public func restorePausePromptIfStillPaused() {
    // 框是因为选了结束才收起的:结束正在进行,不再问。
    guard finishingMeetingCount == 0 else { return }
    pendingSleepEndOrigin = nil
    guard !isSystemAsleep else { return }
    showPausePromptIfPaused(origin: nil)
  }

  /// 结束时取走本次结束的来源(写进 `recording.sleepEnd`/`manualPauseEnd`);没有提问的结束是结束选择。
  func takeSleepEndOrigin() -> SleepPauseEndOrigin {
    defer { pendingSleepEndOrigin = nil }
    return pendingSleepEndOrigin ?? .endChoice
  }

  /// 被跟踪的通话在暂停中结束:不出「通话已结束，结束记录？」,改出暂停提问。
  func pausedCallEnded() {
    showPausePromptIfPaused(origin: .callEnded)
  }

  /// 仍在暂停中就出暂停提问。已在场不重发、不重记;`origin` 为 nil 是把收起的提问放回来,不记事件。
  func showPausePromptIfPaused(origin: PausePromptOrigin?) {
    guard let session = recordingSession, session.phase == .recording,
      let pause = session.sleepPause
    else {
      pausePrompt = nil
      return
    }
    let next = PausePrompt(pauseID: pause.id, sleptAt: pause.sleptAt, cause: pause.cause)
    guard pausePrompt != next else { return }
    pausePrompt = next
    if let origin { session.notePausePromptShown(origin: origin) }
  }

  /// 暂停结束(继续开了门、结束、开新会议、废弃)时提问一起收起;新的主动暂停开始满 15 分钟提醒的计时。
  func observeSleepPause(of session: RecordingSession) {
    sleepPauseObservation = session.$sleepPause
      .map { $0.map { ($0.id, $0.cause, $0.sleptAt) } }
      .removeDuplicates { $0?.0 == $1?.0 }
      .sink { [weak self] pause in
        guard let self else { return }
        if let prompt = self.pausePrompt, pause?.0 != prompt.pauseID { self.pausePrompt = nil }
        self.scheduleManualPauseReminder(
          for: pause.flatMap { $0.1 == .manual ? ($0.0, $0.2) : nil })
      }
  }

  /// 主动暂停满 15 分钟出一次暂停提问。只出一次:提问在场(通话结束、醒来已经问过)就不再出;
  /// 继续、结束或换了一次暂停就作废。等待与「现在」可注入(验证程序推进假时钟)。
  private func scheduleManualPauseReminder(for pause: (id: UUID, sleptAt: Date)?) {
    manualPauseReminderTask?.cancel()
    manualPauseReminderTask = nil
    guard let pause else { return }
    let due = pause.sleptAt.addingTimeInterval(Self.manualPauseReminderDelay)
    manualPauseReminderTask = Task { @MainActor [weak self] in
      while let self, !Task.isCancelled, self.recordingSession?.sleepPause?.id == pause.id {
        let remaining = due.timeIntervalSince(self.pauseReminderClock.now())
        if remaining <= 0 {
          guard !self.isSystemAsleep, self.pausePrompt == nil else { return }
          self.showPausePromptIfPaused(origin: .elapsed)
          return
        }
        await self.pauseReminderClock.wait(remaining)
      }
    }
  }
}

/// 主动暂停 15 分钟提醒的时钟。验证程序换成假时钟,不真等 15 分钟。
@MainActor
public struct PauseReminderClock {
  public var now: @MainActor () -> Date
  public var wait: @MainActor (TimeInterval) async -> Void

  public init(
    now: @escaping @MainActor () -> Date, wait: @escaping @MainActor (TimeInterval) async -> Void
  ) {
    self.now = now
    self.wait = wait
  }

  // 等待写成具名方法：Swift 6.4 对「静态常量初始化式里的 async 闭包」报 default argument cannot be both
  // main actor-isolated and @concurrent(写成闭包字面量就报，显式标 @MainActor 也报)。
  public static let system = PauseReminderClock(now: Date.init, wait: systemWait)

  private static func systemWait(_ seconds: TimeInterval) async {
    try? await Task.sleep(for: .seconds(seconds))
  }
}

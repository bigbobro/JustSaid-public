import Combine
import Foundation
import JustSaidCore

/// 醒来提问的内容:哪一条暂停、暂停在哪个钟点。胶囊与主窗提示条读同一份。
public struct SleepWakePrompt: Equatable, Sendable {
  public let pauseID: UUID
  public let sleptAt: Date

  public init(pauseID: UUID, sleptAt: Date) {
    self.pauseID = pauseID
    self.sleptAt = sleptAt
  }
}

/// 录音中电脑睡眠的接线口(`docs/features/sleep-pause/prd.md`「睡前」「醒来」「一直不答」)。
///
/// App 层只有两个入口:`systemWillSleep()`(IOKit `kIOMessageSystemWillSleep`,返回后才放行睡眠)
/// 与 `systemDidWake()`(`NSWorkspace.didWakeNotification` 与 IOKit `kIOMessageSystemHasPoweredOn`,谁先到用谁)。适配层见 `SystemPowerHook`,
/// 验证程序直接调这两个方法注入睡眠与唤醒,不经 IOKit 与 NSWorkspace。
extension AppCoordinator {
  /// 收到「即将睡眠」后最多等多久就放行睡眠(prd「睡前」:拆采集源加写一次 meeting.json 正常在 1 秒内;
  /// 合盖进包的电脑多醒 30 秒不可取)。
  public static let sleepPauseReleaseCap: TimeInterval = 5

  /// 系统即将睡眠:录音中就整场暂停,等睡前收尾做完或满上限后返回,调用方随即放行睡眠。
  /// 不在录音相位时只记 `system.sleep`,立刻返回。
  @discardableResult
  public func systemWillSleep() async -> SleepPauseReleaseOutcome {
    isSystemAsleep = true
    hasHandledWakeSinceSleep = false
    guard let session = recordingSession else { return .notPaused }
    session.noteSystemPowerTransition(.willSleep)
    guard session.beginSleepPause() != nil else { return .notPaused }
    return await session.waitForSleepPauseToSettle(cap: Self.sleepPauseReleaseCap)
  }

  /// 系统已唤醒:仍在睡眠暂停中就出醒来提问(胶囊与主窗提示条)。没答又睡、再醒来,再问一次。
  ///
  /// 幂等:`didWakeNotification` 与 `kIOMessageSystemHasPoweredOn` 都会转进来(睡眠在「即将睡眠」之后
  /// 被中止时可能只收到后者),`system.wake` 每次睡眠只记一次,提问已在场就不重发。
  public func systemDidWake() {
    isSystemAsleep = false
    if !hasHandledWakeSinceSleep {
      hasHandledWakeSinceSleep = true
      recordingSession?.noteSystemPowerTransition(.didWake)
    }
    showSleepWakePromptIfPaused()
  }

  /// 醒来提问「结束记录」:走胶囊结束提醒同一条结束路径(不弹结束选择,有未封口闲聊先问封口),
  /// 会议结束在睡前那一刻。
  public func endSleepPausedMeetingFromPrompt() {
    guard sleepWakePrompt != nil, recordingSession?.sleepPause != nil else { return }
    sleepWakePrompt = nil
    pendingSleepEndOrigin = .prompt
    endMeetingDirectly?()
  }

  /// 醒来提问「继续记录」:两处先收起,再接着往同一场录。继续被又一次睡眠打断时
  /// (`resumeAfterSleep` 返回 false、仍在暂停),醒着就再问;睡着了由 `systemDidWake` 问。
  public func resumeSleepPausedMeetingFromPrompt() {
    guard sleepWakePrompt != nil, let session = recordingSession, session.sleepPause != nil
    else { return }
    sleepWakePrompt = nil
    promptResumesInFlight += 1
    Task { @MainActor [weak self] in
      let resumed = await session.resumeAfterSleep()
      guard let self else { return }
      self.promptResumesInFlight -= 1
      // 后一次点击的继续还在起采集源时,前一次被睡眠作废的继续这时才返回:不再问,等后一次的结果。
      guard !resumed, self.promptResumesInFlight == 0, !self.isSystemAsleep else { return }
      self.showSleepWakePromptIfPaused()
    }
  }

  /// 「结束记录」遇到未封口闲聊时先弹封口确认;那个框被取消(「返回继续录」)而会议仍在暂停,
  /// 醒来提问回到两处。
  public func restoreSleepWakePromptIfStillPaused() {
    // 框是因为选了结束才收起的:结束正在进行,不再问。
    guard finishingMeetingCount == 0 else { return }
    pendingSleepEndOrigin = nil
    guard !isSystemAsleep else { return }
    showSleepWakePromptIfPaused()
  }

  /// 结束时取走本次结束的来源(写进 `recording.sleepEnd`);没有醒来提问的结束是结束选择。
  func takeSleepEndOrigin() -> SleepPauseEndOrigin {
    defer { pendingSleepEndOrigin = nil }
    return pendingSleepEndOrigin ?? .endChoice
  }

  func showSleepWakePromptIfPaused() {
    guard let session = recordingSession, session.phase == .recording,
      let pause = session.sleepPause
    else {
      sleepWakePrompt = nil
      return
    }
    let next = SleepWakePrompt(pauseID: pause.id, sleptAt: pause.sleptAt)
    if sleepWakePrompt != next { sleepWakePrompt = next }
  }

  /// 暂停结束(继续开了门、结束、开新会议、废弃)时两处一起收起。
  func observeSleepPause(of session: RecordingSession) {
    sleepPauseObservation = session.$sleepPause
      .removeDuplicates()
      .sink { [weak self] pause in
        guard let self, let prompt = self.sleepWakePrompt else { return }
        if pause?.id != prompt.pauseID { self.sleepWakePrompt = nil }
      }
  }
}

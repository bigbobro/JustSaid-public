import Combine
import Foundation
import JustSaidCore

/// 会议提醒胶囊此刻要显示的内容。
public enum MeetingPrompt: Equatable, Sendable {
  /// 检测到 App 进入通话，问要不要开始记录（没有在记录时）。
  case start(MeetingCallInfo)
  /// 正在记录、被跟踪的 App 通话结束，问要不要结束记录。
  case stop(MeetingCallInfo)
  /// 按 App 录制失败、已改录全部系统声音（信息级，自动收起）。
  case scopeFallback(MeetingCallInfo)
  /// 按 App 录制时 tap 里一直是零，建议改录全部系统声音（要用户处理，不自动改）。
  case scopeSilent(MeetingCallInfo)
  case scopeIdle(MeetingCallInfo)
  /// 改录全局也失败，系统声音可能没在录（警示级，比全零建议更要紧）。
  case scopeFailed(MeetingCallInfo)

  public var info: MeetingCallInfo {
    switch self {
    case .start(let info), .stop(let info), .scopeFallback(let info), .scopeSilent(let info),
      .scopeFailed(let info), .scopeIdle(let info):
      return info
    }
  }
}

/// 会议检测提醒的应用级控制器：把 `MicrophoneUsageMonitor` 的通话事件和录制状态变成唯一的提醒状态，
/// 并接住提醒上的动作。监视器的创建与启停受设置开关控制；提醒的显示由 `MeetingPresenceController` 订阅 `prompt`。
///
/// 规则：
/// - 开始提醒只在空闲（idle/completed/failed）时出现；`.starting`、`.stopping` 期间隐藏，
///   避免点到 `RecordingSession.start` 会静默吞掉的相位（issue #28 的形态）。
/// - 结束提醒只在记录中、被跟踪的 App 通话结束时出现，点「继续」或该 App 再次通话才收起，不会自己消失
///   （owner 常忘记结束，不能让它消失）。
/// - 记录结束后，仍在通话的那个 App 不会马上再弹开始提醒（自动忽略这一次通话）。
/// - 系统声音的范围和无声提示也走这块胶囊，因为由提醒开始的记录主窗在后台。
///   结束提醒优先，点它的「继续记录」则改录全部系统声音。
@MainActor
public final class MeetingDetectionController: ObservableObject {
  public struct Actions {
    /// 开始记录。返回后才解除「正在从提醒开始」的闩锁。
    public var start: (MeetingCallInfo) async -> Void
    /// 结束记录：走既有的结束路径（含聊天范围确认、纪要、跳资料库），不直接 `stop()`。
    public var end: () -> Void
    /// 废弃：走主窗既有的废弃确认（「废弃这场会议？」），不直接删。
    public var discard: () -> Void
    /// 被跟踪的 App 通话在主动暂停中结束：不出结束提醒，改出暂停提问（manual-pause prd「暂停中遇到别的事」）。
    public var pausedCallEnded: () -> Void

    public init(
      start: @escaping (MeetingCallInfo) async -> Void, end: @escaping () -> Void,
      discard: @escaping () -> Void = {}, pausedCallEnded: @escaping () -> Void = {}
    ) {
      self.start = start
      self.end = end
      self.discard = discard
      self.pausedCallEnded = pausedCallEnded
    }
  }

  @Published public private(set) var prompt: MeetingPrompt?

  public let preferences: MeetingDetectionPreferencesStore
  public let monitor: MicrophoneUsageMonitor
  private weak var recordingSession: RecordingSession?
  private let actions: Actions
  private var cancellables: Set<AnyCancellable> = []
  /// `@Published` 的订阅在属性赋值之前收到新值，读 `preferences.excludedKeys` 会拿到旧的，所以自己存一份。
  private var excludedKeys: Set<String>
  private var isEnabled: Bool
  private var phase: RecordingSessionPhase
  /// 已通知监视器「记录中」。`recording → stopping → completed` 要在终态才通知停止，不能只看上一相位。
  private var monitorKnowsRecording = false
  private var stopInfo: MeetingCallInfo?
  /// 回退通知与改录失败通知自动收起的时间。不需要操作，主窗横幅仍留着；10 秒够扫一眼读完一句话，
  /// 又不会像结束提醒那样一直挂在屏幕上。验证可注入更短的值。
  private let scopeFallbackDuration: TimeInterval
  private var scopeNotice: SystemAudioScopeNotice?
  /// 用户已对当前这条通知点过「不用」/「知道了」，或回退通知已自动收起。通知变化时重置。
  private var scopeNoticeHandled = false
  private var scopeFallbackTimer: Task<Void, Never>?
  /// 点了「开始记录」到 `actions.start` 返回之间为真：这段时间开始提醒保持隐藏。
  private var isStartingFromPrompt = false
  /// 这一场是在电脑睡眠暂停中结束的（会议结束在睡前那一刻）。这时仍在通话的 App 照常出开始提醒，
  /// 不按「记录结束时仍在通话、这次不再提醒」处理（Shaobo 2026-12-07）：那通电话不在这场会里。
  private var endedWhileSleepPaused = false
  /// 别处正在「先结束暂停那场、再开新的一场」(首页开始记录):这段空隙开始提醒保持隐藏,
  /// 不然旧会议一结束、新会议还没进 starting,进行中的通话会闪出一下开始提醒。
  private var startsElsewhere = 0
  /// 整场暂停的原因(没在暂停是 nil)。`@Published` 的订阅先于属性赋值收到新值,所以自己存一份。
  private var pauseCause: SleepPause.Cause?

  public init(
    monitor: MicrophoneUsageMonitor,
    recordingSession: RecordingSession,
    preferences: MeetingDetectionPreferencesStore,
    actions: Actions,
    scopeFallbackDuration: TimeInterval = 10
  ) {
    self.scopeFallbackDuration = scopeFallbackDuration
    self.monitor = monitor
    self.recordingSession = recordingSession
    self.preferences = preferences
    self.actions = actions
    phase = recordingSession.phase
    excludedKeys = preferences.excludedKeys
    isEnabled = preferences.isEnabled

    monitor.setUserExcludedAppKeys(preferences.excludedKeys)
    if phase == .recording {
      monitorKnowsRecording = true
      monitor.recordingDidStart(tracking: recordingSession.sourceApp?.app.key)
    }

    recordingSession.$phase
      .removeDuplicates()
      .sink { [weak self] in self?.phaseChanged($0) }
      .store(in: &cancellables)
    // 暂停中结束时 `stop()` 先清暂停态、后置终态相位:清暂停时相位还是 stopping。
    recordingSession.$sleepPause
      .removeDuplicates()
      .sink { [weak self] pause in
        guard let self else { return }
        let enteringManualPause = pause?.cause == .manual && self.pauseCause != .manual
        self.pauseCause = pause?.cause
        // 暂停中进入通话的 App 不认领成这一场的被跟踪 App(面对面开的会休息时,那是另一场会)。
        self.monitor.setRecordingPaused(pause != nil)
        if pause == nil, self.phase == .stopping { self.endedWhileSleepPaused = true }
        // 暂停前胶囊上已有「通话已结束，结束记录？」:进入主动暂停后它的「继续记录」意思含糊,
        // 换成暂停提问(与通话在暂停中结束同一个处理)。订阅先于属性赋值收到新值,协调者下一拍再读暂停。
        if enteringManualPause, self.stopInfo != nil {
          self.stopInfo = nil
          let pausedCallEnded = self.actions.pausedCallEnded
          Task { @MainActor in pausedCallEnded() }
        }
        self.refresh()
      }
      .store(in: &cancellables)
    recordingSession.$systemAudioScopeNotice
      .removeDuplicates()
      .sink { [weak self] in self?.scopeNoticeChanged($0) }
      .store(in: &cancellables)
    preferences.$isEnabled
      .removeDuplicates()
      .sink { [weak self] in self?.applyEnabled($0) }
      .store(in: &cancellables)
    preferences.$excludedApps
      .dropFirst()
      .sink { [weak self] apps in
        self?.excludedKeys = Set(apps.keys)
        self?.monitor.setUserExcludedAppKeys(Set(apps.keys))
        self?.refresh()
      }
      .store(in: &cancellables)
  }

  /// 停掉监视器并收起提醒（验证换宿主、App 退出）。
  public func invalidate() {
    cancellables.removeAll()
    monitor.stop()
    scopeFallbackTimer?.cancel()
    prompt = nil
  }

  private func scopeNoticeChanged(_ notice: SystemAudioScopeNotice?) {
    scopeNotice = notice
    scopeNoticeHandled = false
    scopeFallbackTimer?.cancel()
    scopeFallbackTimer = nil
    // 改录失败同样自动收起(ui-polish A-21):主窗那条警示「系统声音可能没有录上」照留着
    // (有采集恢复提示时由它说同一路的状态),胶囊不必等用户来点。
    if let notice, notice.dismissesItself {
      let seconds = scopeFallbackDuration
      scopeFallbackTimer = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        guard !Task.isCancelled, let self, self.scopeNotice == notice else { return }
        self.scopeNoticeHandled = true
        self.refresh()
      }
    }
    refresh()
  }

  // MARK: - 监视器事件

  private func applyEnabled(_ enabled: Bool) {
    isEnabled = enabled
    if enabled {
      monitor.start { [weak self] events in
        Task { @MainActor in self?.handle(events) }
      }
    } else {
      monitor.stop()
      stopInfo = nil
    }
    refresh()
  }

  private func handle(_ events: [MeetingDetectionEvent]) {
    // 合约：`stop()` 之后已交到回调阶段的一批事件可能仍会送达一次，这里按开关丢弃。
    guard isEnabled else { return }
    for event in events {
      switch event {
      case .stopPromptDue(let info, _) where phase == .recording:
        if pauseCause == .manual {
          // 主动暂停中「继续记录」意思含糊，暂停提问本来就是「结束还是继续」。合盖暂停醒来已经在问，
          // 结束提醒照旧记下、被醒来提问压住，继续以后再出（sleep-pause prd 不变）。
          actions.pausedCallEnded()
        } else {
          stopInfo = info
        }
      case .callStarted(let info) where info.app.key == stopInfo?.app.key:
        // 被跟踪的 App 又进入通话：之前的「通话已结束」作废。
        stopInfo = nil
      default:
        break
      }
    }
    refresh()
  }

  private func phaseChanged(_ newPhase: RecordingSessionPhase) {
    phase = newPhase
    switch newPhase {
    case .recording:
      endedWhileSleepPaused = false
      if !monitorKnowsRecording {
        monitorKnowsRecording = true
        monitor.recordingDidStart(tracking: recordingSession?.sourceApp?.app.key)
      }
    case .idle, .completed, .failed:
      if monitorKnowsRecording {
        monitorKnowsRecording = false
        // 记录结束时仍在通话的 App，这一次通话不再弹开始提醒。
        let tracked = monitor.trackedAppKey
        monitor.recordingDidStop()
        if let tracked, !endedWhileSleepPaused { monitor.ignore(appKey: tracked) }
        endedWhileSleepPaused = false
        stopInfo = nil
      }
    case .starting, .stopping:
      break
    }
    refresh()
  }

  private func refresh() {
    let next = computePrompt()
    if prompt != next { prompt = next }
  }

  private func computePrompt() -> MeetingPrompt? {
    guard isEnabled else { return nil }
    switch phase {
    case .recording:
      if let stopInfo { return .stop(stopInfo) }
      // 主动暂停中只是休息，不挡另一场通话的开始提醒；胶囊上有暂停提问时由面板压住它。
      // 合盖暂停照旧不出（Shaobo 2026-12-07）。
      if pauseCause == .manual, !isStartingFromPrompt, startsElsewhere == 0,
        let info = monitor.pausedPromptCandidates.first(where: { !excludedKeys.contains($0.app.key) })
      {
        return .start(info)
      }
      guard !scopeNoticeHandled, let info = recordingSession?.sourceApp else { return nil }
      switch scopeNotice {
      case .silentTap: return .scopeSilent(info)
      case .sourceIdle: return .scopeIdle(info)
      case .rebuildFailed: return .scopeFailed(info)
      case .fellBackToGlobal: return .scopeFallback(info)
      case nil: return nil
      }
    case .idle, .completed, .failed:
      guard !isStartingFromPrompt, startsElsewhere == 0 else { return nil }
      return monitor.promptCandidates.first { !excludedKeys.contains($0.app.key) }
        .map(MeetingPrompt.start)
    case .starting, .stopping:
      return nil
    }
  }

  /// 首页「开始记录」在电脑睡眠暂停中先结束暂停那场再开新的:开始前后各调一次,成对使用。
  public func beginStartingElsewhere() {
    startsElsewhere += 1
    refresh()
  }

  public func endStartingElsewhere() {
    startsElsewhere = max(0, startsElsewhere - 1)
    refresh()
  }

  // MARK: - 提醒上的动作

  public func startRecording() {
    guard case .start(let info) = prompt else { return }
    monitor.recordPromptAction("start", appKey: info.app.key)
    isStartingFromPrompt = true
    refresh()
    Task { @MainActor in
      await actions.start(info)
      isStartingFromPrompt = false
      // 用户已经对这次通话点过「开始记录」：没开成（失败，或模型没就绪退回了主窗）时不再为它重复弹。
      if phase != .recording && phase != .starting { monitor.ignore(appKey: info.app.key) }
      refresh()
    }
  }

  public func ignore() {
    guard case .start(let info) = prompt else { return }
    monitor.recordPromptAction("ignore", appKey: info.app.key)
    monitor.ignore(appKey: info.app.key)
    refresh()
  }

  /// 「不再提醒此 App」。找不到宿主的 WebKit helper 按 pid 各成一家（key 含 `#`），
  /// 存下来也匹配不到下一个进程，所以提醒上不给这个按钮（见 `canExclude`）。
  public func neverRemind() {
    guard case .start(let info) = prompt, Self.canExclude(info.app) else { return }
    monitor.recordPromptAction("never", appKey: info.app.key)
    preferences.exclude(key: info.app.key, name: info.app.displayName)
  }

  public func endRecording() {
    guard case .stop(let info) = prompt else { return }
    monitor.recordPromptAction("stop-end", appKey: info.app.key)
    stopInfo = nil
    refresh()
    actions.end()
  }

  /// 通话结束后发现这场根本不需要：交给废弃确认，胶囊先收起（与「结束记录」一致）。
  public func discardRecording() {
    guard case .stop(let info) = prompt else { return }
    monitor.recordPromptAction("stop-discard", appKey: info.app.key)
    stopInfo = nil
    refresh()
    actions.discard()
  }

  public func continueRecording() {
    guard case .stop(let info) = prompt else { return }
    monitor.recordPromptAction("stop-continue", appKey: info.app.key)
    stopInfo = nil
    refresh()
    guard let session = recordingSession else { return }
    let directory = session.currentMeetingDirectory
    Task { @MainActor in
      guard session.currentMeetingDirectory == directory else { return }
      await session.continueAfterSourceCallEnded(appKey: info.app.key)
    }
  }

  /// 全零建议上的主按钮：改录全部系统声音。只由用户点击触发，不自动改。
  public func switchScopeToGlobal() {
    switch prompt {
    case .scopeSilent, .scopeIdle: break
    default: return
    }
    guard let info = prompt?.info else { return }
    monitor.recordPromptAction("scope-switch", appKey: info.app.key)
    scopeNoticeHandled = true
    refresh()
    Task { @MainActor [weak self] in await self?.recordingSession?.switchSystemAudioToGlobal() }
  }

  /// 「不用」（全零建议）或「知道了」（回退通知）：只收起胶囊，不改范围；主窗横幅仍在。
  public func dismissScopeNotice() {
    let action: String
    switch prompt {
    case .scopeSilent, .scopeIdle: action = "scope-dismiss"
    case .scopeFallback: action = "scope-ack"
    case .scopeFailed: action = "scope-failed-ack"
    default: return
    }
    if let info = prompt?.info { monitor.recordPromptAction(action, appKey: info.app.key) }
    scopeNoticeHandled = true
    refresh()
  }

  public static func canExclude(_ app: AppIdentity) -> Bool { !app.key.contains("#") }
}

extension SystemAudioScopeNotice {
  /// 已经发生、用户改不了的两种:胶囊到时自己收起。
  fileprivate var dismissesItself: Bool {
    switch self {
    case .fellBackToGlobal, .rebuildFailed: return true
    case .silentTap, .sourceIdle: return false
    }
  }
}

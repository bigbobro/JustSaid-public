import AppKit
import Combine
import JustSaidCore

/// 点名提示音。只由新事件信号驱动一次;暂停提醒、结束或失败时停止。
@MainActor
protocol NameAlertSoundPlaying: AnyObject {
  func play()
  func stop()
}

@MainActor
final class SystemNameAlertSound: NameAlertSoundPlaying {
  private var sound: NSSound?

  func play() {
    sound?.stop()
    let next = NSSound(named: "Glass")
    next?.play()
    sound = next
  }

  func stop() {
    sound?.stop()
    sound = nil
  }
}

/// 会中呈现的应用级唯一宿主(生命周期高于主窗与会议库视图)。
///
/// - 点名:唯一的 `NameAlertSession` 订阅同一个 `RecordingSession` 的解码观察;
///   pending、确认、暂停提醒语义全在会话里,这里只转成呈现与一次性提示音。
/// - 摘要桥接:会议目录 attach、进入录制时 start+ingest、转写更新 ingest、`now` 同步小窗、
///   麦克风暂停同步——从主窗视图迁来,主窗关闭或重建时不中断、也不产生第二份。
/// - 呈现:按 `MeetingPresencePolicy` 选一个悬浮载体,由 `CompactPanelController` 显示。
@MainActor
public final class MeetingPresenceController: ObservableObject {
  /// 主窗失焦后多久才算后台(沿用小窗既有 1.5 秒防抖,短暂切窗不弹)。
  let backgroundDelay: Duration

  public let preferences: NameAlertPreferencesStore
  public let nameAlerts: NameAlertSession
  @Published public private(set) var surface: MeetingPresenceSurface = .none
  @Published public private(set) var isMainForeground = true

  let overlayModel: CompactOverlayViewModel
  let panels: CompactPanelController
  /// 会议提醒胶囊（叠加层，不参与 `surface` 三选一）。
  let promptPanel = MeetingPromptPanelController()
  private var promptCancellable: AnyCancellable?
  private var sleepPromptCancellable: AnyCancellable?
  private var resumeInFlightCancellable: AnyCancellable?
  private var resumeRecording: (() -> Void)?
  /// 会议检测给的提醒与暂停提问各存一份,胶囊上同一时刻只显示一种,暂停提问排在最前。
  private var detectionPrompt: MeetingPrompt?
  private var pausePrompt: PausePrompt?
  private var saveFailure: RecordingSaveFailure?
  /// 胶囊点过「知道了」时坏了几路。只坏一路时收起过,后来两路都坏再出一次。
  private var acknowledgedLostLegs = 0
  private(set) weak var recordingSession: RecordingSession?
  private weak var mainWindow: NSWindow?
  private let sound: NameAlertSoundPlaying
  private var cancellables: Set<AnyCancellable> = []
  private var windowTokens: [NSObjectProtocol] = []
  private var backgroundTask: Task<Void, Never>?
  private var isRecording = false
  /// 整场暂停(录音相位内 `sleepPause != nil`):把手换暂停字形、小窗出暂停带。
  private var isRecordingPaused = false
  private var hasPending = false
  private var displayMode: NameAlertPreferences.DisplayMode
  private var reminderStyle: NameAlertPreferences.ReminderStyle

  struct Actions {
    var mark: () -> Void
    var returnToMain: () -> Void
  }

  init<Feed: SummaryFeed>(
    recordingSession: RecordingSession,
    summaryFeed: Feed,
    preferences: NameAlertPreferencesStore,
    defaults: UserDefaults = .standard,
    sound: NameAlertSoundPlaying? = nil,
    backgroundDelay: Duration = .seconds(1.5),
    actions: Actions
  ) {
    self.backgroundDelay = backgroundDelay
    self.recordingSession = recordingSession
    self.preferences = preferences
    self.sound = sound ?? SystemNameAlertSound()
    let overlayModel = CompactOverlayViewModel()
    self.overlayModel = overlayModel
    panels = CompactPanelController(overlayModel: overlayModel, defaults: defaults)
    nameAlerts = NameAlertSession(preferences: preferences)
    displayMode = preferences.preferences.displayMode
    reminderStyle = preferences.preferences.reminderStyle
    isRecording = recordingSession.phase == .recording

    wireOverlayActions(actions: actions)
    wireSummaryBridge(recordingSession: recordingSession, summaryFeed: summaryFeed)
    wireNameAlerts(recordingSession: recordingSession)
    panels.preferredScreen = { [weak self] in self?.mainWindow?.screen ?? NSScreen.main }
    // 与强提醒同一个选屏规则（把手 / 小窗所在的屏，否则主窗所在屏）。
    promptPanel.preferredScreen = { [weak self] in self?.panels.strongAlertScreen }
    recompute()
  }

  /// 接入会议检测提醒：提示内容由控制器给，按钮回到控制器。传 nil 解除。
  /// 与主窗前后台无关（没有内联形态），空闲和记录中都显示。
  func bindMeetingDetection(_ controller: MeetingDetectionController?) {
    promptCancellable = nil
    promptPanel.bindActions(controller)
    guard let controller else {
      detectionPrompt = nil
      applyPrompt()
      return
    }
    promptCancellable = controller.$prompt
      .sink { [weak self] prompt in
        guard let self else { return }
        self.detectionPrompt = prompt
        self.applyPrompt()
      }
  }

  /// 接入暂停提问(合盖醒来,或主动暂停的 15 分钟、通话结束、醒来):内容由协调者给,两颗按钮回到协调者。
  /// 与会议检测开关无关:检测提醒关着时它也出现。
  func bindPausePrompt(
    _ prompts: AnyPublisher<PausePrompt?, Never>,
    onEnd: @escaping () -> Void,
    onContinue: @escaping () -> Void
  ) {
    promptPanel.model.onSleepEnd = onEnd
    promptPanel.model.onSleepContinue = onContinue
    sleepPromptCancellable = prompts
      .removeDuplicates()
      .sink { [weak self] prompt in
        guard let self else { return }
        self.pausePrompt = prompt
        self.applyPrompt()
      }
  }

  /// 胶囊上「录音没存上」的「结束会议」交给协调者,和结束提醒同一条路。
  func bindSaveFailureEnd(_ end: @escaping () -> Void) { promptPanel.model.onSaveFailureEnd = end }

  /// 小窗暂停带「继续记录」交给协调者(`resumePausedMeeting(origin: .overlay)`),继续进行中按钮不可点。
  func bindRecordingResume(_ resume: @escaping () -> Void, isResuming: AnyPublisher<Bool, Never>) {
    resumeRecording = resume
    resumeInFlightCancellable = isResuming
      .removeDuplicates()
      .sink { [weak self] resuming in self?.overlayModel.isResumingRecording = resuming }
  }

  private func applyPrompt() {
    promptPanel.apply(
      prompt: detectionPrompt, sleepPrompt: pausePrompt,
      saveFailureText: saveFailure.flatMap {
        $0.starts.count > acknowledgedLostLegs ? $0.capsuleText : nil
      },
      belowStrongAlert: surface == .strongAlert)
  }

  isolated deinit {
    windowTokens.forEach(NotificationCenter.default.removeObserver)
  }

  /// 被替换(验证程序换录制会话)时收掉订阅与面板。
  func invalidate() {
    cancellables.removeAll()
    stopObservingWindow()
    backgroundTask?.cancel()
    sound.stop()
    panels.apply(surface: .none, isPending: false, isRecording: false)
    promptCancellable = nil
    sleepPromptCancellable = nil
    resumeInFlightCancellable = nil
    resumeRecording = nil
    promptPanel.invalidate()
  }

  // MARK: - 主窗前后台

  /// 主窗解析或重建时登记;窗口关闭即视为后台,重开的新窗获得焦点后回到前台。
  func observe(mainWindow window: NSWindow?) {
    guard mainWindow !== window else { return }
    stopObservingWindow()
    mainWindow = window
    guard let window else { return }
    if window.isKeyWindow {
      setForeground(true)
    }
    let center = NotificationCenter.default
    windowTokens = [
      center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.scheduleBackground() }
      },
      center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.setForeground(true) }
      },
      center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
        [weak self] _ in
        MainActor.assumeIsolated {
          // 同一个 NSWindow 之后可能被重新前置:清掉身份,下次登记时重新观察。
          self?.stopObservingWindow()
          self?.mainWindow = nil
          self?.setForeground(false)
        }
      },
    ]
  }

  private func stopObservingWindow() {
    windowTokens.forEach(NotificationCenter.default.removeObserver)
    windowTokens.removeAll()
  }

  private func scheduleBackground() {
    backgroundTask?.cancel()
    backgroundTask = Task { [weak self] in
      guard let delay = self?.backgroundDelay else { return }
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.setForeground(false)
    }
  }

  private func setForeground(_ foreground: Bool) {
    backgroundTask?.cancel()
    backgroundTask = nil
    guard isMainForeground != foreground else { return }
    isMainForeground = foreground
    recompute()
  }

  // MARK: - 接线

  private func wireOverlayActions(actions: Actions) {
    overlayModel.onMark = actions.mark
    overlayModel.onReturnToMain = actions.returnToMain
    overlayModel.onResumeMicrophone = { [weak self] in
      self?.recordingSession?.resumeMicrophone()
    }
    // 暂停带「继续记录」:与醒来提问的「继续记录」做同一件事;两路起好、开门以后暂停带自己收起。
    // 协调者接上以后走它(`bindRecordingResume`);没接时(只装呈现宿主的验证)直接继续。
    overlayModel.onResumeRecording = { [weak self] in
      guard let self, !self.overlayModel.isResumingRecording else { return }
      if let resumeRecording = self.resumeRecording {
        resumeRecording()
        return
      }
      guard let session = self.recordingSession else { return }
      self.overlayModel.isResumingRecording = true
      Task { @MainActor [weak self] in
        _ = await session.resumePause(origin: .overlay)
        self?.overlayModel.isResumingRecording = false
      }
    }
    overlayModel.onAcknowledge = { [weak self] eventID in
      self?.nameAlerts.acknowledge(eventID: eventID)
    }
    overlayModel.onClose = { [weak self] in
      self?.preferences.setDisplayMode(.off)
    }
    overlayModel.onKeepOpen = { [weak self] in
      self?.preferences.setDisplayMode(.window)
    }
    overlayModel.onCollapseToSide = { [weak self] in
      self?.preferences.setDisplayMode(.dock)
    }
  }

  private func wireSummaryBridge<Feed: SummaryFeed>(
    recordingSession: RecordingSession,
    summaryFeed: Feed
  ) {
    if let directory = recordingSession.currentMeetingDirectory {
      summaryFeed.attach(meetingDirectory: directory)
    }
    overlayModel.update(from: summaryFeed.now, names: recordingSession.voiceprintReferences)
    overlayModel.sleepPausedDuration = { [weak recordingSession] start, end in
      recordingSession?.sleepPausedDuration(from: start, to: end) ?? 0
    }
    overlayModel.meetingClock = { [weak recordingSession] date in
      recordingSession?.meetingElapsed(at: date) ?? 0
    }
    recordingSession.$startedAt
      .removeDuplicates()
      .sink { [weak self] in self?.overlayModel.startedAt = $0 }
      .store(in: &cancellables)

    recordingSession.$currentMeetingDirectory
      .dropFirst()
      .sink { [weak summaryFeed] directory in
        summaryFeed?.attach(meetingDirectory: directory)
      }
      .store(in: &cancellables)
    recordingSession.$phase
      .dropFirst()
      .removeDuplicates()
      .sink { [weak summaryFeed, weak recordingSession] phase in
        guard phase == .recording, let summaryFeed, let recordingSession else { return }
        summaryFeed.start()
        summaryFeed.ingest(recordingSession.liveSegments, speakerLabels: recordingSession.liveSpeakerLabels)
      }
      .store(in: &cancellables)
    // 整场暂停中会中总结两个通道都不跑,继续时重开(manual-pause 票 01)。
    recordingSession.$sleepPause
      .map { $0 != nil }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak summaryFeed, weak recordingSession] paused in
        // 暂停中结束会议时暂停态也会清掉,那不是继续:不重开通道,由结束路径停掉总结。
        guard paused || recordingSession?.phase == .recording else { return }
        summaryFeed?.setPaused(paused)
      }
      .store(in: &cancellables)
    // 结果任务一次追加会连发 removeAll/append/sort 几次发布;合并到本轮末尾只 ingest 一次,
    // 与原先主窗 onChange 每次视图更新一次的节奏一致(ingest 会读 meeting.json)。
    recordingSession.$liveSegments
      .combineLatest(recordingSession.$liveSpeakerLabels)
      .dropFirst()
      .debounce(for: .zero, scheduler: DispatchQueue.main)
      .sink { [weak summaryFeed] segments, labels in
        summaryFeed?.ingest(segments, speakerLabels: labels)
      }
      .store(in: &cancellables)
    // 小结没变、只是填了或撤了昵称，悬浮窗也要跟着换。
    summaryFeed.objectWillChange.map { _ in }
      .merge(with: recordingSession.$liveVoiceprintNames.dropFirst().removeDuplicates().map { _ in })
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak summaryFeed, weak recordingSession] _ in
        guard let self, let summaryFeed else { return }
        self.overlayModel.update(from: summaryFeed.now, names: recordingSession?.voiceprintReferences ?? [:])
      }
      .store(in: &cancellables)
    recordingSession.$isMicrophonePaused
      .removeDuplicates()
      .sink { [weak self] paused in
        self?.overlayModel.microphonePausedAt = paused ? .now : nil
      }
      .store(in: &cancellables)
    // 录音没存上:胶囊不分主窗前后台,点「知道了」或录音结束才收起。
    promptPanel.model.onSaveFailureAcknowledge = { [weak self] in
      guard let self, let saveFailure = self.saveFailure else { return }
      self.acknowledgedLostLegs = saveFailure.starts.count
      self.applyPrompt()
    }
    recordingSession.$saveFailure
      .combineLatest(recordingSession.$phase)
      .map { failure, phase in phase == .recording ? failure : nil }
      .removeDuplicates()
      .sink { [weak self] failure in
        guard let self, self.saveFailure != failure else { return }
        self.saveFailure = failure
        if failure == nil { self.acknowledgedLostLegs = 0 }
        self.applyPrompt()
        self.overlayModel.saveFailure = failure
        self.recompute()
      }
      .store(in: &cancellables)
    // 整场暂停只在录音相位内有意义(与轨上录制块同一判定)。
    recordingSession.$sleepPause
      .combineLatest(recordingSession.$phase)
      .map { pause, phase in phase == .recording ? pause?.surfaceTitle : nil }
      .removeDuplicates()
      .sink { [weak self] title in
        guard let self else { return }
        if self.overlayModel.recordingPauseTitle != title {
          self.overlayModel.recordingPauseTitle = title
        }
        self.isRecordingPaused = title != nil
        self.recompute()
      }
      .store(in: &cancellables)
  }

  private func wireNameAlerts(recordingSession: RecordingSession) {
    nameAlerts.attach(to: recordingSession)

    recordingSession.$phase
      .removeDuplicates()
      .sink { [weak self] phase in
        guard let self else { return }
        let recording = phase == .recording
        if recording, !self.isRecording {
          self.panels.resetForNewMeeting()
        }
        if !recording {
          self.sound.stop()
        }
        self.isRecording = recording
        self.recompute()
      }
      .store(in: &cancellables)
    nameAlerts.$pendingEvent
      .sink { [weak self] event in
        guard let self else { return }
        if self.overlayModel.pendingEvent != event {
          self.overlayModel.pendingEvent = event
        }
        self.hasPending = event != nil
        self.recompute()
      }
      .store(in: &cancellables)
    nameAlerts.newEvents
      .sink { [weak self] _ in
        guard let self, self.preferences.preferences.soundEnabled else { return }
        self.sound.play()
      }
      .store(in: &cancellables)
    preferences.$preferences
      .sink { [weak self] value in
        guard let self else { return }
        if !value.remindersEnabled || !value.soundEnabled {
          self.sound.stop()
        }
        self.displayMode = value.displayMode
        self.reminderStyle = value.reminderStyle
        self.recompute()
      }
      .store(in: &cancellables)
  }

  private func recompute() {
    let next = MeetingPresencePolicy.surface(
      isRecording: isRecording,
      isMainForeground: isMainForeground,
      hasPending: hasPending,
      displayMode: displayMode,
      reminderStyle: reminderStyle
    )
    if surface != next {
      surface = next
    }
    panels.apply(
      surface: next, isPending: hasPending, isRecording: isRecording,
      isRecordingPaused: isRecordingPaused, isRecordingStopped: saveFailure?.stoppedAt != nil)
    promptPanel.restack(belowStrongAlert: next == .strongAlert)
  }
}

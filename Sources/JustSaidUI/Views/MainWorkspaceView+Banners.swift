import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  /// 非打断类系统横幅。两套 chrome 各挂一份、**都无条件实例化**(红线 6)——
  /// 显隐判断全部收在各自组件内部,调用点不加门。
  ///
  /// 驾驶舱里它们排在舞台之下、整理区之上(R9)。闲聊/暂停在控制轨上另有状态点 +
  /// 悬停卡作为**首要**信号(R2),这里的状态条保留为兜底:忘封口 = 后半场不进纪要,
  /// 是会真丢内容的一类,双通道显眼是 08-14 立的规矩,不在本轮撤销。
  /// 判定用的平铺输入。每一项取自与原组件**同一个**来源,不另算。
  var liveNoticeInputs: LiveNoticeInputs {
    LiveNoticeInputs(
      isRecording: recordingSession.phase == .recording,
      isFailed: recordingSession.phase == .failed,
      isAfterMeeting: recordingSession.phase == .completed
        || recordingSession.phase == .stopping,
      hasIssue: recordingSession.issue != nil && !recordingSession.isIssueClosed,
      saveFailure: recordingSession.saveFailure,
      microphoneRouteNotice: recordingSession.microphoneInputStatus.notice,
      hasLegHealthNotice: recordingSession.startedAt != nil
        && CaptureLeg.allCases.contains { recordingSession.legHealthNotice(for: $0) != nil },
      openChatRangeStart: openChatRange?.start,
      // 整场暂停中(主动或合盖)两路都停了,「对方/系统声仍在录」不成立:这条收起,只留暂停那条;
      // 继续后麦克风仍停着就再出来(manual-pause 票 06)。不动 isMicrophonePaused 本身。
      isMicrophonePaused: recordingSession.isMicrophonePaused && recordingSession.sleepPause == nil,
      exclusionError: exclusionError,
      hasPostMeetingProcess: summaryFeed.postMeetingStage != .none,
      postMeetingStage: isShowingPostMeetingDetail ? .none : summaryFeed.postMeetingStage,
      hasLanguageMismatch: languageMismatch != nil,
      isShowingLowRecognition: showsLowRecognition,
      systemScopeNotice: workspaceSystemScopeNotice,
      liveEngineNotice: recordingSession.liveEngineNotice,
      sleepPausedAt: appCoordinator.pausePrompt.flatMap { $0.cause == .sleep ? $0.sleptAt : nil },
      isRecordingPaused: recordingSession.phase == .recording
        && recordingSession.sleepPause?.cause == .manual
    )
  }

  private var workspaceSystemScopeNotice: SystemAudioScopeNotice? {
    let notice = recordingSession.systemAudioScopeNotice
    if case .rebuildFailed = notice, recordingSession.legHealthNotice(for: .systemAudio) != nil {
      return nil
    }
    return notice
  }

  /// 本场详情已有进度卡;在仲裁前排除重复提示,不占顶部空间或折叠计数。
  /// 选中行不代表打开详情,离开会议库后保留的目录也不代表当前正在显示。
  private var isShowingPostMeetingDetail: Bool {
    guard appCoordinator.workspaceMode == .library,
      let displayedDirectory = appCoordinator.openedMeetingDirectory,
      let noticeDirectory = summaryFeed.postMeetingDirectory
        ?? recordingSession.currentMeetingDirectory
    else { return false }
    return displayedDirectory.standardizedFileURL == noticeDirectory.standardizedFileURL
  }

  /// 非打断类系统横幅。
  ///
  /// 2026-09-20 起走仲裁(README 第 78 行):闲聊中与麦克风已暂停永远显示、不折叠;
  /// 其余按警示 → 信息 → 中性**只露第一条**,剩下的收进「还有 N 条提示」。
  /// 在此之前这九条是一路堆下去的,最坏六条同时压在舞台之下,整理区只剩两三行。
  ///
  /// 显隐判定全部搬进 `LiveNoticeRegistry`——要仲裁就必须先知道哪几条在场,
  /// 而原来这个知识藏在各组件内部,调用点无从判断。仍然只有一个地方决定显隐。
  ///
  /// 驾驶舱里它们排在舞台之下、整理区之上(R9)。闲聊/暂停在控制轨上另有状态点 +
  /// 悬停卡作为**首要**信号(R2),这里的状态条保留为兜底:忘封口 = 后半场不进纪要,
  /// 是会真丢内容的一类,双通道显眼是 08-14 立的规矩,不在本轮撤销。
  /// 条与条之间留缝,由外面的 `NoticeStack` 排;左右边距由放它的页面给。
  ///
  /// 会中页不画「录音已暂停」：首行已经写了「32:18 已暂停」，旁边就是「继续记录」。
  /// 只滤掉画出来的这一条，登记、排序和折叠计数都不变。
  @ViewBuilder
  func systemBanners(inCockpit: Bool = false) -> some View {
    let arbitrated = LiveNoticeRegistry.arbitrate(
      LiveNoticeRegistry.notices(for: liveNoticeInputs),
      isExpanded: isShowingAllNotices
    )
    ForEach(arbitrated.visible.filter { !inCockpit || $0.id != "recording-paused" }) { notice in
      noticeBody(notice.id)
    }
    // 展开/收起是同一颗:点开看全部,再点收回去。刻意做成 toggle 而不是「展开后自己收掉」——
    // 会自己变回去的控件让人不敢点。新提示进来也不自动展开(那等于替用户决定他该被打断)。
    if arbitrated.collapsedCount > 0 || isShowingAllNotices {
      Button {
        isShowingAllNotices.toggle()
      } label: {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(isShowingAllNotices ? "收起提示" : "还有 \(arbitrated.collapsedCount) 条提示")
          Image(systemName: isShowingAllNotices ? "chevron.up" : "chevron.down")
            .font(.system(size: Tokens.FontSize.glyphTiny, weight: .semibold))
          Spacer(minLength: .zero)
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        // 和条内文字同一左缘。
        .padding(.leading, NoticeMetrics.textInset)
        .padding(.vertical, Tokens.V1.Space.s2xs)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(isShowingAllNotices ? "只看最要紧的那条" : "展开其余提示")
      .runtimeAccessibilityIdentifier("cockpit.notices.more")
    }
  }

  /// 一条提示画成什么。显隐已经由 registry 判完,这里只负责渲染。
  @ViewBuilder
  private func noticeBody(_ id: String) -> some View {
    switch id {
    case "save-failure":
      if let failure = recordingSession.saveFailure {
        NoticeShell(
          level: .warn, systemImage: "exclamationmark.triangle.fill", text: failure.noticeText
        ) { EmptyView() }
        .runtimeAccessibilityIdentifier("cockpit.save-failure")
      }
    case "sleep-paused":
      if let prompt = appCoordinator.pausePrompt, prompt.cause == .sleep {
        SleepPauseBanner(
          sleptAt: prompt.sleptAt,
          onEnd: { appCoordinator.endPausedMeetingFromPrompt() },
          onContinue: appCoordinator.workspaceMode == .cockpit ? nil : {
            appCoordinator.resumePausedMeetingFromPrompt(origin: .banner)
          })
      }
    case "recording-paused":
      RecordingPausedBanner(
        showsContinue: appCoordinator.workspaceMode != .cockpit,
        isResuming: appCoordinator.isRecordingPauseTransitioning
      ) {
        appCoordinator.toggleRecordingPause(origin: .banner)
      }
    case "microphone-route":
      MicrophoneInputRouteBanner(
        status: recordingSession.microphoneInputStatus,
        isRecording: recordingSession.phase == .recording,
        devices: recordingSession.microphoneInputDevices,
        onSelect: { recordingSession.selectMicrophoneInput($0) })
    case "leg-health":
      legHealthBanner
    case "chat-open":
      ChatExclusionBanner(openRangeStart: openChatRange?.start) {
        closeChatExclusion()
      }
    case "microphone-paused":
      // 与「闲聊中」可同时激活、上下相邻不合并——暂停=隐私工具(本侧什么都不记),
      // 闲聊=照录但不进纪要,两者定位不同。两条都永不折叠。
      MicrophonePauseBanner(
        isPaused: recordingSession.isMicrophonePaused,
        pausedAt: microphonePausedAt,
        sleepPausedDuration: recordingSession.sleepPausedDuration(from:to:)
      ) {
        recordingSession.resumeMicrophone()
      }
    case "exclusion-error":
      if let exclusionError {
        DegradedBanner(text: exclusionError).runtimeAccessibilityIdentifier("toolbar.exclusion-error")
      }
    case "language-mismatch":
      languageMismatchBanner
    case "low-recognition":
      lowRecognitionBanner
    case "system-scope-fallback":
      NoticeShell(
        level: .info, systemImage: "speaker.wave.2",
        text: "已改为录制全部系统声音"
      ) { EmptyView() }
      .runtimeAccessibilityIdentifier("cockpit.system-scope.fallback")
    case "system-scope-silent":
      if case .silentTap(let name) = recordingSession.systemAudioScopeNotice {
        systemScopeSwitchNotice(appName: name)
        .runtimeAccessibilityIdentifier("cockpit.system-scope.silent")
      }
    case "system-scope-idle":
      if case .sourceIdle(let name) = recordingSession.systemAudioScopeNotice {
        systemScopeSwitchNotice(appName: name)
        .runtimeAccessibilityIdentifier("cockpit.system-scope.idle")
      }
    case "system-scope-failed":
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle.fill",
        text: "系统声音可能没有录上，已重试仍未恢复"
      ) { EmptyView() }
      .runtimeAccessibilityIdentifier("cockpit.system-scope.failed")
    case "pro-standard-needs-repair", "pro-fell-back":
      // Pro 模式那一句:中性级,不自动收起,散会消失(设计系统 README「提示」);
      // 需要修复那句带「去设置」,已改用标准识别那句没有按钮(ProModeNotice 自己判断)。
      ProModeNotice(
        fellBack: id == "pro-fell-back",
        onOpenSettings: { appCoordinator.showSettings(section: .providers) })
    case "post-meeting":
      postMeetingStatusBanner
    case "engine-issue":
      if let issue = recordingSession.issue {
        liveIssueBanner(issue)
      }
    default:
      EmptyView()
    }
  }

  private func systemScopeSwitchNotice(appName: String?) -> some View {
    NoticeShell(
      level: .info, systemImage: "speaker.slash",
      text: SystemAudioScopeNotice.sourceIdleText(appName: appName)
    ) {
      Button("改录全部系统声音") {
        Task { await recordingSession.switchSystemAudioToGlobal() }
      }
      .buttonStyle(.v1Outline)
      .runtimeAccessibilityIdentifier("cockpit.system-scope.switch")
    }
  }

  /// 会后处理进度条：点完「结束会议」之后必须看得见后续在发生什么，以及从哪里看产物。
  /// 2026-07-29 实测反馈「点击结束之后看不到后续的内容了」——原因是会后状态只在
  /// Core 里有字段、界面从不呈现，且没有任何进入本场会议产物的入口。
  ///
  /// **这道 phase 门是承重的,别把横幅挪出去**:`RecordingSession.start()` 会把
  /// `currentMeetingDirectory` 置 nil,`onChange` 因此必然打出一次 `attach(nil)`,
  /// 而 `LiveSummaryFeed.syncPostMeetingState` 的第一道 guard 要求
  /// `meetingPaths?.directory == identity` —— 失配之后这条 feed 对展示门发出的
  /// `.stateChanged` 就失聪,`postMeetingStage` 会**闩在** `.finished` 上没有回头路。
  /// 今天看不见,靠的是两件事叠加:① 本门只在 `.completed`/`.stopping` 开;
  /// ② `phase = .completed` 全仓唯一写点在 `RecordingSession.stop()` 内、且 `stop()`
  /// guard 死 `phase == .recording`——所以门要重开必先经 `.recording`,
  /// 而 `.recording` 必然触发 `summaryFeed.start()` → 把横幅打回 `.none`。
  @ViewBuilder
  private var postMeetingStatusBanner: some View {
    if recordingSession.phase == .completed || recordingSession.phase == .stopping {
      // 「查看本场会议」打开的是**渲染这条横幅时**捕获的那场会议:点下去那一刻再读
      // `currentMeetingDirectory`,拿到的可能已经是新开的下一场。
      let noticeDirectory =
        summaryFeed.postMeetingDirectory ?? recordingSession.currentMeetingDirectory
      // 无条件实例化(红线 6):显隐判断全部收在 `PostMeetingStatusBanner` 内部。
      // `.none` 时整条结构不存在——不再退化成一句永不消失的「本场会议已保存」。
      // 本场会议详情已有进度卡时,liveNoticeInputs 已在仲裁前排除这条重复提示。
      PostMeetingStatusBanner(
        stage: summaryFeed.postMeetingStage,
        actionTitle: "查看本场会议",
        onAction: {
          // 先收提示再导航:成功提示的展示门也有手动触发这一支。
          summaryFeed.dismissPostMeetingNotice()
          appCoordinator.openLibrary(
            focus: noticeDirectory, from: appCoordinator.workspaceMode == .home ? .home : .library)
        }
      )
    }
  }

  /// 会中每路只显示一条停摆、已恢复或恢复失败的状态。一路一条警示级提示,和其余警示同一副长相
  /// (ui-polish A-03:原来自己画了一条直角、整句染色的矮条)。仲裁里仍是「leg-health」一项。
  @ViewBuilder
  private var legHealthBanner: some View {
    if recordingSession.phase == .recording, recordingSession.startedAt != nil {
      let notices = CaptureLeg.allCases.compactMap { recordingSession.legHealthNotice(for: $0) }
      if !notices.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          ForEach(notices, id: \.self) { notice in
            NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: notice) {
              EmptyView()
            }
          }
        }
        .accessibilityElement(children: .contain)
        .runtimeAccessibilityIdentifier("cockpit.leg-health")
      }
    }
  }

  private func liveIssueBanner(_ issue: RecordingSessionIssue) -> some View {
    LiveIssueBanner(
      issue: issue, devices: recordingSession.microphoneInputDevices,
      onSelect: { recordingSession.selectMicrophoneInput($0) })
  }

  /// 语言错配提示(P2-b):开录约 30 秒后速记检测语言与所选不符时出现。
  /// 只提示不自动改;「本场改用」当场换速记语种(owner 2026-10-16),
  /// 引擎不支持会中切换时退回写下一场偏好。「本场忽略」当场收起。两种选择本场都不再出现。
  @ViewBuilder
  private var languageMismatchBanner: some View {
    if recordingSession.phase == .recording, let detected = languageMismatch {
      LanguageMismatchBanner(
        selected: languageForThisMeeting,
        detected: detected,
        switchesThisMeeting: recordingSession.canSwitchLanguageLive,
        onSwitch: {
          applyLanguageChoiceFromBanner(detected)
        },
        onIgnore: {
          languageMismatch = nil
          isLanguageMismatchDismissed = true
        }
      )
    }
  }

  /// 低产出横幅此刻是否显示,横幅和提示仲裁都读它。只在手动选中/英时显示(Shaobo 2026-12-10
  /// item 64):这里再按本场语言挡一次,`.auto` 绝不落进「本场语言选的是中文 / 本场改用英语」。
  var showsLowRecognition: Bool {
    lowRecognition.isShowing && languageForThisMeeting != .auto
  }

  /// 低产出提示:错配横幅的盲区补丁(音译污染场景)。错配横幅优先,两者不叠加。
  @ViewBuilder
  private var lowRecognitionBanner: some View {
    if recordingSession.phase == .recording, showsLowRecognition, languageMismatch == nil {
      LowRecognitionBanner(
        selected: languageForThisMeeting,
        switchesThisMeeting: recordingSession.canSwitchLanguageLive,
        onSwitch: {
          applyLanguageChoiceFromBanner(
            languageForThisMeeting == .english ? .chinese : .english)
        },
        onIgnore: {
          lowRecognition.dismiss()
        }
      )
    }
  }

  /// 录音中两路都没存上：和录音失败同一种红条，同一个位置，录音结束才收起，不弹对话框。
  @ViewBuilder
  func saveFailureBanner(edgeToEdge: Bool) -> some View {
    if recordingSession.phase == .recording, let failure = recordingSession.saveFailure,
      failure.losesBothLegs
    {
      NoticeShell(
        level: .interrupt, systemImage: "exclamationmark.triangle.fill", text: failure.noticeText,
        detail: failure.noticeDetail, edgeToEdge: edgeToEdge
      ) { EmptyView() }
      .runtimeAccessibilityIdentifier("cockpit.save-failure")
    }
  }

  /// 录音异常是唯一允许打断用户的情况（ui-spec §6）：标题栏红色常驻条，
  /// 文案直说哪一路停了、哪一路仍在录；配合 `issueBinding` 的一次性系统提示对话框。
  /// 点「知道了」只收系统框；这一条点 × 才收起，各页一起收，不点就留到下一次开始。
  /// 会中整宽压在首行下面，会议库和会议页跟其他会话级提示同宽。不参与折叠。
  @ViewBuilder
  func recordingFailureBanner(edgeToEdge: Bool) -> some View {
    if recordingSession.phase == .failed, !recordingSession.isIssueClosed,
      let issue = recordingSession.issue
    {
      NoticeShell(
        level: .interrupt, systemImage: "exclamationmark.triangle.fill", text: issue.title,
        // 空行是给系统框排的，条里不留。
        detail: issue.message.replacingOccurrences(of: "\n\n", with: "\n"), edgeToEdge: edgeToEdge,
        onClose: { recordingSession.closeIssue() }
      ) { EmptyView() }
    }
  }
}

/// Visibility belongs to this wrapper, so both cockpit and library render the same route facts.
public struct MicrophoneInputRouteBanner: View {
  public let status: MicrophoneInputStatus
  let isRecording: Bool
  let devices: [MicrophoneInputDevice]
  let onSelect: ((MicrophoneInputPreference) -> Void)?

  public init(
    status: MicrophoneInputStatus,
    isRecording: Bool = false,
    devices: [MicrophoneInputDevice] = [],
    onSelect: ((MicrophoneInputPreference) -> Void)? = nil
  ) {
    self.status = status
    self.isRecording = isRecording
    self.devices = devices
    self.onSelect = onSelect
  }

  /// 没找到麦克风时补上出路和影响(ui-polish A-02,Q1 字样)。核对过:设备目录一变就按你的选择
  /// 重算目标,接上就用回所选那支;录音中另一路照录,所以只有录音中才说「现在只录得到系统声音」。
  /// 没在录时开录会直接失败,那半句不成立,不说。
  static func text(for status: MicrophoneInputStatus, isRecording: Bool) -> String? {
    if case .unready(let reason) = status, reason == RecordingSession.noMicrophoneReason {
      return "\(reason)。接上后会自动用你选的那支" + (isRecording ? "，现在只录得到系统声音。" : "。")
    }
    return status.notice
  }

  public var body: some View {
    if let notice = Self.text(for: status, isRecording: isRecording) {
      NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: notice) {
        if case .unready = status, let onSelect {
          MicrophoneChangeMenu(devices: devices, onSelect: onSelect)
        }
      }
      .runtimeAccessibilityIdentifier("microphone.input.notice")
    }
  }
}

/// 提示条右端的「更换麦克风…」:和首页设备框同一份菜单(自动跟随系统 + 各台设备)。
struct MicrophoneChangeMenu: View {
  let devices: [MicrophoneInputDevice]
  let onSelect: (MicrophoneInputPreference) -> Void

  var body: some View {
    Menu("更换麦克风…") {
      Button("自动跟随系统") { onSelect(.automatic) }
      ForEach(devices) { device in
        Button(device.name) { onSelect(.device(uid: device.uid, name: device.name)) }
      }
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.v1Outline)
    .fixedSize()
    .runtimeAccessibilityIdentifier("notice.microphone.change")
  }
}

/// 驾驶舱顶栏已有「继续记录」，首页和会议库仍从提示条继续。
public struct RecordingPausedBanner: View {
  let showsContinue: Bool
  let isResuming: Bool
  let onContinue: () -> Void

  public init(showsContinue: Bool, isResuming: Bool, onContinue: @escaping () -> Void) {
    self.showsContinue = showsContinue
    self.isResuming = isResuming
    self.onContinue = onContinue
  }

  public var body: some View {
    NoticeShell(level: .warn, systemImage: "pause.fill", text: "录音已暂停") {
      if showsContinue {
        Button("继续记录", action: onContinue)
          .buttonStyle(.v1Outline)
          .fixedSize()
          .disabled(isResuming)
          .runtimeAccessibilityIdentifier("cockpit.recording-paused.continue")
      }
    }
    .runtimeAccessibilityIdentifier("cockpit.recording-paused")
  }
}

/// 醒来提问的主窗提示条(设计系统「电脑睡眠暂停」):保留「结束会议」(ui-polish Q2,原叫「结束记录」)。
/// 驾驶舱从顶栏继续，首页与会议库从提示条继续。10:42 是暂停那一刻的钟点,按显示时区。
public struct SleepPauseBanner: View {
  let sleptAt: Date
  let onEnd: () -> Void
  let onContinue: (() -> Void)?

  public init(sleptAt: Date, onEnd: @escaping () -> Void, onContinue: (() -> Void)?) {
    self.sleptAt = sleptAt
    self.onEnd = onEnd
    self.onContinue = onContinue
  }

  static func text(sleptAt: Date) -> String {
    "电脑睡眠，录音已在 \(ChineseDateText.time(sleptAt)) 暂停。会开完了就结束会议。"
  }

  public var body: some View {
    NoticeShell(level: .warn, systemImage: "moon.fill", text: Self.text(sleptAt: sleptAt)) {
      Button("结束会议", action: onEnd)
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("cockpit.sleep-paused.end")
      if let onContinue {
        Button("继续记录", action: onContinue)
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("cockpit.sleep-paused.continue")
      }
    }
    .runtimeAccessibilityIdentifier("cockpit.sleep-paused")
  }
}

/// 会中 issue 的那一条细带:「发生了什么：影响」一句,警示级给出路(ui-polish A-04)。
/// 对话框(只在录音失败时弹)仍用 issue 自己的完整标题和正文。
public struct LiveIssueBanner: View {
  let issue: RecordingSessionIssue
  let devices: [MicrophoneInputDevice]
  let onSelect: (MicrophoneInputPreference) -> Void

  public init(
    issue: RecordingSessionIssue, devices: [MicrophoneInputDevice],
    onSelect: @escaping (MicrophoneInputPreference) -> Void
  ) {
    self.issue = issue
    self.devices = devices
    self.onSelect = onSelect
  }

  public var body: some View {
    NoticeShell(
      level: .warn, systemImage: "exclamationmark.triangle.fill", text: Self.text(for: issue)
    ) {
      if issue.cause == .capture {
        MicrophoneChangeMenu(devices: devices, onSelect: onSelect)
      }
    }
    .runtimeAccessibilityIdentifier("cockpit.issue.banner")
  }

  /// 录制中会出现的 issue 只有三类:速记起不来(本地速记不可用)、麦克风数字静音重建后仍没声音
  /// (录不到你的声音)、会话账务写盘失败(改名、麦克风暂停区间)。前两类的影响句先核对过实际行为:
  /// 速记停了录音照常(两路采集不经过速记);但散会后会不会转写取决于会后转写方式,选会中速记时
  /// 不会自动改走云端(post-meeting-transcription-modes 原则 5),所以「散会后再转写」不写。
  /// 麦克风那路没声音时系统声音那一路照录(另一路不受影响)。
  static func text(for issue: RecordingSessionIssue) -> String {
    switch issue.cause {
    case .transcriber: return "本地速记停了：录音照常"
    case .capture: return "录不到你的声音：对方和系统声音照录"
    case .session:
      let detail = issue.message.components(separatedBy: "\n").first ?? issue.message
      return "\(issue.title)：\(trimmedFailureReason(detail))"
    }
  }
}

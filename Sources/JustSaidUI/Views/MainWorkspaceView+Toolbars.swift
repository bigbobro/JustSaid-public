import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  // MARK: - Toolbar

  /// 驾驶舱顶栏。2026-08-19 定的是「顶栏=会议身份与终止,左轨=会话开关」;
  /// 2026-09-21 owner 按设计稿 `live.html` 改成「左轨=状态,顶栏=动作」:
  /// 闲聊与暂停麦克风从轨上搬到这里,点名提醒从这里搬到轨上(它带一盏指示灯,
  /// 和录制块的红点是同一类东西)。这一条也和会议页「右上角 ⋯ = 对这场会做什么」对齐。
  ///
  /// 计时仍随红点在轨上,所以这里的会名不带计时器。
  /// 闲聊 ⌥⌘X / 暂停 ⌥⌘P 的全局热键不受位置变动影响。
  /// 2026-12-08 方案 C:「暂停麦克风」回到轨上麦克风格菜单,这里换成暂停整场的「暂停」。
  ///
  /// 2026-11-11 设计走查:这条栏原来 42 高、按钮是旧 `toolbarPill` 家族,其余各页都是
  /// `WorkspaceTopBar` 的 52 高与 V1 按钮,⌘L 在会中与会议库之间切换时底线跳 10 点、
  /// 「结束会议」是墨青而「开始记录」是近黑。几何与按钮层级改成与 `WorkspaceTopBar` 同一套。
  var cockpitToolbar: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      meetingIdentity

      Spacer(minLength: Tokens.V1.Space.sm)

      chatToolbarButton
      recordingPauseToolbarButton
      languageControl
      ContentScaleControl(selection: textScaleSelection)
      primaryActionButton
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Size.barHeight)
    .background(Tokens.V1.Color.paper)
    .runtimeAccessibilityIdentifier("cockpit.toolbar")
  }

  /// 空闲态三选一写下一场偏好;录制中速记引擎支持会中切换时同一个三选一改本场语种
  /// (owner 2026-10-16),不支持或正在结束时只读。两套 chrome 共用。
  @ViewBuilder
  private var languageControl: some View {
    if recordingSession.phase == .recording, recordingSession.canSwitchLanguageLive {
      V1SegmentedPicker(
        "本场说话语言", selection: liveLanguageSelection,
        options: MeetingLanguage.allCases.map { .init($0, shortLabel(for: $0)) }
      )
      .fixedSize()
      .help("切换本场速记的识别语言，从下一句起生效；已经出来的转写不变")
      .runtimeAccessibilityIdentifier("toolbar.live-language")
    } else if recordingSession.phase == .recording || recordingSession.phase == .stopping {
      // 只读:本场语种改不了时它只是一个当前值,不画描边框。带框的「中」和旁边的按钮
      // 长得一样却点不动(2026-11-11 设计走查)。写成「语言 中」,前缀用次一级的灰。
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text("语言").foregroundStyle(Tokens.V1.Color.ink3)
        Text(shortLabel(for: languageForThisMeeting)).foregroundStyle(Tokens.V1.Color.ink2)
      }
      .font(Tokens.V1.Text.label.font)
      .fixedSize()
      .padding(.horizontal, Tokens.V1.Space.xs)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("本场说话语言：\(shortLabel(for: languageForThisMeeting))")
      .help("本场说话语言，这个速记引擎开录后不能切换")
    } else {
      // R2':隐藏 Picker 标签(原来「说话语言」在工具栏被截成「说…」),只留三个 segment。
      V1SegmentedPicker(
        "说话语言", selection: languageSelection,
        options: MeetingLanguage.allCases.map { .init($0, shortLabel(for: $0)) }
      )
      .fixedSize()
      .disabled(recordingSession.phase.isBusy)
    }
  }

  /// 会议库顶栏(2026-08-21 批2 归位;同日拆分修订):空闲 7 件 / 录制中 6 件。
  /// 闲聊/暂停/章节/转写/micStatus 随舱走;语言/缩放平铺顶栏(有状态、常切换,
  /// 状态要一眼可见、一步可调),导入/重扫进 ⋯ popover(无状态、低频动作)。
  var libraryToolbar: some View {
    WorkspaceTopBar("会议库", detail: "\(libraryMeetingCount) 场") {
      if isReturnToCockpit { libraryRecordingCapsule }
      Button("导入录音") { libraryImportAction?() }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("library.toolbar.import")
      if !isReturnToCockpit { libraryPrimaryAction }
      // 面板常驻之后这颗只是开关,原来看不出当前是展开还是收起(owner 2026-09-20)。
      // 展开时用 outline 压住,收起时回到 quiet,一眼分得出状态。
      Button { libraryFilterAction?() } label: {
        Label("筛选", systemImage: "line.3.horizontal.decrease")
      }
      .buttonStyle(
        libraryFilterPanelShown ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
      .accessibilityAddTraits(libraryFilterPanelShown ? [.isSelected] : [])
      .runtimeAccessibilityIdentifier("library.toolbar.filter")
    }
    .runtimeAccessibilityIdentifier("library.toolbar")
  }

  /// 闲聊。轨上原来那一格搬过来的,判定与文案一字不改——
  /// ⌥⌘X 的唯一 owner 仍在 app 菜单命令(批1),按钮只管点击。
  @ViewBuilder
  private var chatToolbarButton: some View {
    if isCockpitSessionActive {
      Button {
        toggleChatExclusion()
      } label: {
        Label(openChatRange != nil ? "结束闲聊" : "闲聊", systemImage: "bubble.left.and.exclamationmark.bubble.right")
      }
      .buttonStyle(openChatRange != nil ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
      // 整场暂停中不可点:开着的闲聊继续开着,继续后提示条仍是「闲聊中」。
      .disabled(
        recordingSession.startedAt == nil || recordingSession.phase != .recording
          || recordingSession.sleepPause != nil)
      .help(
        openChatRange != nil
          ? "结束闲聊：从这里起的内容重新进纪要"
          : "标记闲聊开始：之后的内容不进纪要，再按一次结束"
      )
      .accessibilityLabel(openChatRange != nil ? "结束闲聊" : "标记闲聊开始")
      .runtimeAccessibilityIdentifier("toolbar.chat")
    }
  }

  /// 暂停整场(2026-12-08 方案 C,设计系统「主动暂停」):顶栏只放作用于整场的动作,整屏只有这一个「暂停」。
  /// 「暂停麦克风」挪进轨上麦克风格的菜单第一行;⌥⌘P 的 owner 仍在菜单命令。
  /// 暂停中(两种原因)读描边「继续记录」:合盖暂停醒来没答时点它等于暂停提问上的「继续记录」。
  /// 收尾、起采集的那一下不可点、文字不变。
  @ViewBuilder
  private var recordingPauseToolbarButton: some View {
    if isCockpitSessionActive {
      let isPaused = recordingSession.phase == .recording && recordingSession.sleepPause != nil
      Button {
        appCoordinator.toggleRecordingPause(origin: .toolbar)
      } label: {
        Label(isPaused ? "继续记录" : "暂停", systemImage: isPaused ? "play.fill" : "pause.fill")
      }
      .buttonStyle(isPaused ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
      .disabled(
        recordingSession.phase != .recording || appCoordinator.isRecordingPauseTransitioning)
      .runtimeAccessibilityIdentifier("toolbar.recording-pause")
    }
  }

  /// 与轨上同一判定(recording/stopping)。
  private var isCockpitSessionActive: Bool {
    recordingSession.phase == .recording || recordingSession.phase == .stopping
  }

  private var libraryContextTitle: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xsm) {
      Text("会议库")
        .font(.system(size: Tokens.FontSize.headingSmall, weight: .semibold))
        .foregroundStyle(Tokens.Color.ink)
      Text("\(libraryMeetingCount) 场")
        .font(.system(size: Tokens.FontSize.ui))
        .foregroundStyle(Tokens.Color.ink3)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("会议库，\(libraryMeetingCount) 场")
    .runtimeAccessibilityIdentifier("library.toolbar.context")
  }

  /// cue 橙录制胶囊:会名 · 计时 · 返回驾驶舱合一,点击回舱、不断录。
  /// 规格走 `.toolbarPillRecording`(cue 描边/文字/扫光),色值不自创。
  /// 整场暂停中(录音相位内 `sleepPause != nil`):红点换琥珀暂停字形、不扫光、悬停只写「返回会中」。
  private var libraryRecordingCapsule: some View {
    let isPaused = recordingSession.phase == .recording && recordingSession.sleepPause != nil
    return Button {
      appCoordinator.showCockpit()
    } label: {
      HStack(spacing: Tokens.Spacing.xsm) {
        if isPaused {
          Image(systemName: "pause.fill")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(Tokens.V1.Color.warn)
            .frame(width: 7, height: 7)
            .runtimeAccessibilityIdentifier("library.toolbar.recording-capsule.paused")
        } else {
          PulsingDot(color: Tokens.Color.rec, size: 7)
            .runtimeAccessibilityIdentifier("library.toolbar.recording-capsule.dot")
        }
        Text(recordingSession.currentTitle ?? meetingTitle)
          .font(.system(size: Tokens.FontSize.uiEmphasis, weight: .semibold))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: 180, alignment: .leading)
        Text("·")
          .foregroundStyle(Tokens.Color.cue)
        TimelineView(.periodic(from: recordingSession.startedAt ?? .now, by: 1)) { context in
          Text(
            // 会议时刻(扣掉睡眠暂停,暂停中停在暂停那一刻),与母带、转写同轴。
            ElapsedTime.shortLabel(recordingSession.meetingElapsed(at: context.date))
          )
          .font(.system(size: Tokens.FontSize.uiEmphasis, weight: .bold, design: .monospaced))
        }
        .fixedSize()
        Text("返回会中")
          .font(.system(size: Tokens.FontSize.uiEmphasis, weight: .semibold))
        KeycapView(label: "⌘L")
      }
    }
    .buttonStyle(isPaused ? .toolbarPillRecordingPaused : .toolbarPillRecording)
    .help(isPaused ? "返回会中" : "返回会中，录制仍在进行")
    .accessibilityLabel(isPaused ? "返回会中" : "返回会中，录制仍在进行")
    .runtimeAccessibilityIdentifier("library.toolbar.recording-capsule")
  }

  private var libraryOverflowMenu: some View {
    Button {
      isShowingLibraryOverflow = true
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: Tokens.FontSize.body, weight: .semibold))
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .buttonStyle(.iconHover)
    .popover(isPresented: $isShowingLibraryOverflow, arrowEdge: .bottom) {
      LibraryOverflowPanel(
        onImport: wrappedOverflowAction(libraryImportAction),
        onReload: wrappedOverflowAction(libraryReloadAction)
      )
    }
    .help("更多：导入录音、重新扫描")
    .accessibilityLabel("更多，导入录音、重新扫描")
    .runtimeAccessibilityIdentifier("library.toolbar.overflow")
    .onDisappear {
      isShowingLibraryOverflow = false
    }
  }

  private func wrappedOverflowAction(_ action: (() -> Void)?) -> (() -> Void)? {
    guard let action else { return nil }
    return {
      isShowingLibraryOverflow = false
      action()
    }
  }

  @ViewBuilder
  private var libraryPrimaryAction: some View {
    switch recordingSession.phase {
    case .starting, .stopping:
      Button(recordingSession.phase == .starting ? "正在启动…" : "正在保存…") {}
        .buttonStyle(.toolbarPillAccent)
        .disabled(true)
    case .idle, .completed, .failed:
      // 与首页那颗同款主按钮(v1Primary,近黑)。原来用 .toolbarPillAccent 画成墨绿实心,
      // 同一颗「开始记录」在两个页面两个样;而且 accent 在设计系统里只落在记号和点上,
      // 不做主按钮底色。
      Button("开始记录") {
        startMeeting()
      }
      .buttonStyle(V1ButtonStyle.v1Primary)
      .runtimeAccessibilityIdentifier("library.toolbar.start-recording")
    case .recording:
      EmptyView()
    }
  }

  /// 会名(录制中可改名)。驾驶舱顶栏用;计时器在控制轨与库态录制胶囊上,
  /// 这里不再并列第二只表。
  @ViewBuilder
  private var meetingIdentity: some View {
    switch recordingSession.phase {
    case .recording, .stopping:
      CurrentMeetingTitleField(session: recordingSession, title: $meetingTitle)
        .disabled(recordingSession.phase == .stopping)
    default:
      TextField("会议名称", text: $meetingTitleDraft)
        .textFieldStyle(.plain)
        .font(.system(size: Tokens.FontSize.body))
        .frame(width: 180)
        .padding(.horizontal, Tokens.Spacing.xsm)
        .padding(.vertical, Tokens.Spacing.xxs)
        .background(
          RoundedRectangle(cornerRadius: Tokens.Radius.chipLarge).fill(Tokens.Color.pane)
        )
        .overlay(
          RoundedRectangle(cornerRadius: Tokens.Radius.chipLarge)
            .stroke(Tokens.Color.line, lineWidth: 1)
        )
        .disabled(recordingSession.phase.isBusy)
        .accessibilityLabel("会议名称，未填写时默认使用“会议”")
    }
  }

  @ViewBuilder
  private var primaryActionButton: some View {
    switch recordingSession.phase {
    case .recording:
      // 「废弃」放在「结束会议」左侧、用低调样式：它是不可逆动作，
      // 不该和正常收尾长得一样醒目，但录到一半发现没用时必须一步能到（T15）。
      // 安静按钮(无底无框)：原来的浮起胶囊和主按钮只隔 8 点、同高同圆角，读成一对并列选项。
      Button("废弃") {
        isConfirmingDiscard = true
      }
      .buttonStyle(.v1Quiet)
      .help("废弃这场会议：停止录音，不做精转、不生成纪要，并删除本场录音与补充记录")
      .accessibilityLabel("废弃并结束当前会议")
      .runtimeAccessibilityIdentifier("toolbar.discard-meeting")

      // 主按钮用 `color-primary`(README「按钮」：会中「结束会议」)，与会议库「开始记录」同款。
      // 点了先弹结束选择(结束会议 / 废弃并删除 / 继续录),不立刻结束。
      Button("结束会议") {
        requestEndMeeting()
      }
      .buttonStyle(.v1Primary)
      .runtimeAccessibilityIdentifier("toolbar.end-meeting")

    case .starting, .stopping:
      Button(recordingSession.phase == .starting ? "正在启动…" : "正在保存…") {}
        .buttonStyle(.v1Primary)
        .disabled(true)

    case .idle, .completed, .failed:
      EmptyView()
    }
  }
}

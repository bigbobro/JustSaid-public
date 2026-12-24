import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  // MARK: - Toolbar

  /// 会中首行：左边会名、录音组，右边只放管这场录音的动作：暂停、结束，字号收进「⋯」
  /// （Shaobo 2026-12-23）。本场语言在图标轨上，闲聊在实时转写的标题行里，废弃只在「结束会议」的框里。
  /// 放不下时先截会名，按钮一颗不少。
  var cockpitToolbar: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      meetingIdentity
        .layoutPriority(1)
      if isCockpitSessionActive {
        LiveRecordingStatus(session: recordingSession)
      } else {
        nextMeetingLanguage
      }

      Spacer(minLength: Tokens.V1.Space.sm)

      Group {
        recordingPauseToolbarButton
        primaryActionButton
        readingOptionsButton
      }
      .fixedSize()
    }
    // 会名自带左右内距，字和下面的正文同一左缘。
    .padding(.leading, Tokens.V1.Size.pagePad - Tokens.V1.Space.xs)
    .padding(.trailing, Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Size.barHeight)
    .background { WindowDragArea() }
    .surfaceBackground(Tokens.V1.Color.paper)
    .runtimeAccessibilityIdentifier("cockpit.toolbar")
  }

  /// 没在录时轨上没有会话格，下一场的语言挨着会名选，和首页写同一份偏好。
  private var nextMeetingLanguage: some View {
    Menu {
      MeetingLanguageChoices(selection: languageSelection)
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(languageSelection.wrappedValue.displayName)
        Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.v1Quiet)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(recordingSession.phase.isBusy)
    .help("下一场的说话语言")
    .accessibilityLabel("下一场的说话语言，当前 \(languageSelection.wrappedValue.displayName)")
  }

  /// 图标轨上的本场语言。速记引擎支持会中切换时能选（owner 2026-10-16），不支持或正在结束时只读。
  var railLanguage: RailLanguage {
    RailLanguage(
      current: languageForThisMeeting,
      selection: recordingSession.phase == .recording && recordingSession.canSwitchLanguageLive
        ? liveLanguageSelection : nil)
  }

  /// 「⋯」里只有阅读字号。
  private var readingOptionsButton: some View {
    Button { isShowingReadingOptions = true } label: { Image(systemName: "ellipsis") }
      .buttonStyle(.v1Icon)
      .help("阅读字号")
      .accessibilityLabel("阅读字号")
      .runtimeAccessibilityIdentifier("toolbar.more")
      .popover(isPresented: $isShowingReadingOptions, arrowEdge: .bottom) {
        HStack(spacing: Tokens.V1.Space.md) {
          Text("阅读字号")
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink)
          ContentScaleControl(selection: textScaleSelection)
        }
        .padding(Tokens.V1.Space.sm)
      }
  }

  /// 会议库首行右缘的动作。空库时改放在说明下面，这时「开始记录」是唯一要做的事，用实底。
  /// 录制中没有「开始记录」：回会中点图标轨上的录制块，或按 ⌘L。
  @ViewBuilder
  func libraryToolbar(isEmptyLibrary: Bool = false) -> some View {
    libraryPrimaryAction(isEmptyLibrary ? .v1Primary : .v1Outline)
    Button("导入录音") { libraryImportAction?() }
      .buttonStyle(.v1Outline)
      .fixedSize()
      .runtimeAccessibilityIdentifier("library.toolbar.import")
  }

  /// 闲聊，放在实时转写的标题行里：它管的是从这一刻起的转写不进纪要。⌥⌘X 的唯一 owner 仍在 app 菜单命令。
  /// 整场暂停中不画：这时点不了，已经开着的闲聊由「闲聊中」提示条说明，继续后回来。
  @ViewBuilder
  var chatButton: some View {
    if isCockpitSessionActive, recordingSession.sleepPause == nil {
      Button {
        toggleChatExclusion()
      } label: {
        if openChatRange != nil {
          Text("结束闲聊")
        } else {
          // 只有两个灰字看不出能点（Shaobo 2026-12-23）：强调色加图标，字形和「闲聊中」提示条一样。
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Image(systemName: "bubble.left.and.bubble.right.fill").accessibilityHidden(true)
            Text("闲聊")
          }
          .foregroundStyle(Tokens.V1.Color.accent)
        }
      }
      .buttonStyle(
        (openChatRange != nil ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
          .height(Tokens.V1.Size.controlSm))
      .fixedSize()
      .disabled(recordingSession.startedAt == nil || recordingSession.phase != .recording)
      .help(
        openChatRange != nil
          ? "结束闲聊：从这里起的内容重新进纪要"
          : "标记闲聊开始：之后的内容不进纪要，再按一次结束"
      )
      .accessibilityLabel(openChatRange != nil ? "结束闲聊" : "标记闲聊开始")
      .runtimeAccessibilityIdentifier("toolbar.chat")
    }
  }

  /// 暂停整场(2026-12-08 方案 C,设计系统「主动暂停」):顶栏只放作用于整场的动作,整屏只有这一个「暂停记录」。
  /// 「暂停麦克风」挪进轨上麦克风格的菜单第一行;⌥⌘P 的 owner 仍在菜单命令。
  /// 暂停中(两种原因)读描边「继续记录」:合盖暂停醒来没答时点它等于暂停提问上的「继续记录」。
  /// 叫法和菜单栏、App 菜单统一(ui-polish Q2,原来顶栏叫「暂停录音／继续录音」)。
  /// 收尾、起采集的那一下不可点、文字不变。
  @ViewBuilder
  private var recordingPauseToolbarButton: some View {
    if isCockpitSessionActive {
      let isPaused = recordingSession.phase == .recording && recordingSession.sleepPause != nil
      Button {
        appCoordinator.toggleRecordingPause(origin: .toolbar)
      } label: {
        Label(isPaused ? "继续记录" : "暂停记录", systemImage: isPaused ? "play.fill" : "pause.fill")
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

  @ViewBuilder
  private func libraryPrimaryAction(_ style: V1ButtonStyle) -> some View {
    switch recordingSession.phase {
    case .starting, .stopping:
      Button(recordingSession.phase == .starting ? "正在启动…" : "正在保存…") {}
        .buttonStyle(.v1Busy)
        .fixedSize()
        .disabled(true)
    case .idle, .completed, .failed:
      Button("开始记录") {
        startMeeting()
      }
      .buttonStyle(style)
      .fixedSize()
      .runtimeAccessibilityIdentifier("library.toolbar.start-recording")
    case .recording:
      EmptyView()
    }
  }

  /// 会名（录制中可改名）。只占会名那么宽，后面的空白留给拖窗口。
  @ViewBuilder
  private var meetingIdentity: some View {
    HuggingWidth {
      switch recordingSession.phase {
      case .recording, .stopping:
        CurrentMeetingTitleField(session: recordingSession, title: $meetingTitle)
          .disabled(recordingSession.phase == .stopping)
      default:
        TextField("会议名称", text: $meetingTitleDraft)
          .textFieldStyle(.plain)
          .font(Tokens.V1.Text.barTitle.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .frame(width: Tokens.V1.Size.meetingRecapTextMinWidth)
          .padding(.horizontal, Tokens.V1.Space.xs)
          .frame(height: Tokens.V1.Size.control)
          .modifier(V1FormSurface())
          .disabled(recordingSession.phase.isBusy)
          .accessibilityLabel("会议名称，未填写时默认使用“会议”")
      }
    }
  }

  @ViewBuilder
  private var primaryActionButton: some View {
    switch recordingSession.phase {
    case .recording:
      // 主按钮用 `color-primary`(README「按钮」：会中「结束会议」)，与会议库「开始记录」同款。
      // 点了先弹结束选择(结束会议 / 废弃并删除 / 继续录),不立刻结束。
      Button("结束会议") {
        requestEndMeeting()
      }
      .buttonStyle(.v1Primary)
      .runtimeAccessibilityIdentifier("toolbar.end-meeting")

    case .starting, .stopping:
      Button(recordingSession.phase == .starting ? "正在启动…" : "正在保存…") {}
        .buttonStyle(.v1Busy)
        .disabled(true)

    case .idle, .completed, .failed:
      EmptyView()
    }
  }
}

/// 会中首行的录音组：红点、时长、麦克风电平；整场暂停时是琥珀双杠、停住的时长、「已暂停」；
/// 两路都没存上时是红色警示字形、停住的时长。
/// 自己观察会话：电平一秒变约 10 次，只重画这一小块。
/// 读数取 `meetingElapsed(at:)`，扣掉暂停，和轨上录制块同一个数。
struct LiveRecordingStatus: View {
  @ObservedObject var session: RecordingSession

  private var pause: SleepPauseState? { session.phase == .recording ? session.sleepPause : nil }

  /// 两路都没存上：录音停在第几秒。整场暂停时照暂停画。
  private var stoppedAt: TimeInterval? { pause == nil ? session.saveFailure?.stoppedAt : nil }

  private var stateLabel: String {
    if stoppedAt != nil, let failure = session.saveFailure { return failure.noticeText }
    guard let pause else { return "正在录制" }
    return pause.cause == .manual ? "已暂停" : "电脑睡眠，已暂停"
  }

  /// 没就绪时不画电平：电平是「在收音」的证据。只停麦克风照画，是琥珀短杠。
  private var showsLevel: Bool {
    if case .unready = session.microphoneInputStatus { return false }
    return pause == nil && stoppedAt == nil
  }

  var body: some View {
    if let startedAt = session.startedAt {
      TimelineView(.periodic(from: startedAt, by: 1)) { context in
        let time = ElapsedTime.shortLabel(
          stoppedAt ?? session.meetingElapsed(at: context.date))
        HStack(spacing: Tokens.V1.Space.xs) {
          if stoppedAt != nil {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(Tokens.V1.Text.micro.font)
              .runtimeAccessibilityIdentifier("cockpit.recording.stopped")
          } else if pause == nil {
            PulsingDot(color: Tokens.V1.Color.rec, size: Tokens.V1.Space.xs)
          } else {
            Image(systemName: "pause.fill")
              .font(Tokens.V1.Text.micro.font)
              .runtimeAccessibilityIdentifier("cockpit.recording.paused")
          }
          Text(time)
            .monospacedDigit()
            .runtimeAccessibilityIdentifier("cockpit.recording.time")
          if pause != nil {
            Text("已暂停")
          } else if showsLevel {
            MicLevelBar(level: session.microphoneLevel, isPaused: session.isMicrophonePaused)
              .runtimeAccessibilityIdentifier("cockpit.recording.level")
          }
        }
        .font(Tokens.V1.Text.barTitle.font)
        .foregroundStyle(pause == nil ? Tokens.V1.Color.rec : Tokens.V1.Color.warn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stateLabel)，\(time)")
        .accessibilityAddTraits(.isStaticText)
      }
      .fixedSize()
      .runtimeAccessibilityIdentifier("cockpit.recording")
    }
  }
}

/// 只要内容那么宽，给的地方不够才压窄。`frame(maxWidth:)` 会把给到的宽度全占住。
private struct HuggingWidth: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(fitted(proposal, subviews)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }

  private func fitted(_ proposal: ProposedViewSize, _ subviews: Subviews) -> ProposedViewSize {
    let ideal = subviews.first?.sizeThatFits(.unspecified).width ?? 0
    return ProposedViewSize(width: min(ideal, proposal.width ?? ideal), height: proposal.height)
  }
}

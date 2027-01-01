import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  // MARK: - Toolbar

  /// 会中首行：左边会名、录音组和提示，右边只放管这场录音的动作：暂停、结束，字号收进「⋯」
  /// （Shaobo 2026-12-23）。本场语言在图标轨上，闲聊在实时转写的标题行里，废弃只在「结束会议」的框里。
  /// 先减组间距，再截会名，最后才把提示操作和文字收进弹层。
  var cockpitToolbar: some View {
    // 右侧的安静按钮已有 12 点前内距。暂停时换成描边按钮，需从边框留足 24。
    let quiet = isCockpitSessionActive && !showsResumeButton
    let actionGap = Tokens.V1.Space.lg - (quiet ? Tokens.V1.Space.sm : 0)
    // 「正在保存」和「结束会议」宽度不同。只锁定停录交接前实测的会名宽度和间隔。
    let stoppingSlot = stoppingWave ? lastWaveSlot : nil
    return HStack(spacing: stoppingSlot == nil ? actionGap : Tokens.V1.Space.xs) {
      CockpitGroups(frozenGap: stoppingSlot?.gap) {
        meetingIdentity
          .frame(width: stoppingSlot?.width, alignment: .leading)
          .layoutPriority(-1)
          .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.heading: $0] }
        if isCockpitSessionActive {
          LiveRecordingStatus(session: recordingSession)
            .transformAnchorPreference(key: LaunchAnchors.self, value: .bounds) { $0[.status] = $1 }
        } else {
          nextMeetingLanguage
        }
        cockpitNotices
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: Tokens.V1.Space.xs) {
        recordingPauseToolbarButton
        primaryActionButton
        readingOptionsButton
      }
      .fixedSize()
    }
    .modifier(CockpitTitleInset())
    .padding(.trailing, Tokens.V1.Space.md)
    .modifier(WorkspaceFirstRowSurface())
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
      .offset(y: -Tokens.V1.Size.liveBarInkInset)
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
    Button { isShowingReadingOptions = true } label: {
      Image(systemName: "ellipsis")
        .offset(y: -Tokens.V1.Size.liveBarInkInset)
    }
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
    libraryPrimaryAction(isEmptyLibrary ? .v1Primary : .v1Soft)
    Button("导入录音", systemImage: "tray.and.arrow.down") { libraryImportAction?() }
      .buttonStyle(.v1Quiet)
      .fixedSize()
      .runtimeAccessibilityIdentifier("library.toolbar.import")
  }

  /// 闲聊，放在实时转写的标题行里：它管的是从这一刻起的转写不进纪要。⌥⌘X 的唯一 owner 仍在 app 菜单命令。
  /// 整场暂停中不画：这时点不了，已经开着的闲聊由首行提示，继续后回来。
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
          ? "结束闲聊"
          : "之后的内容不进纪要"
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
      let isPaused = showsResumeButton
      Button {
        appCoordinator.toggleRecordingPause(origin: .toolbar)
      } label: {
        Label(isPaused ? "继续记录" : "暂停记录", systemImage: isPaused ? "play.fill" : "pause.fill")
          .offset(y: -Tokens.V1.Size.liveBarInkInset)
      }
      .buttonStyle(isPaused ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
      .disabled(
        recordingSession.phase != .recording || appCoordinator.isRecordingPauseTransitioning)
      .runtimeAccessibilityIdentifier("toolbar.recording-pause")
    }
  }

  private var showsResumeButton: Bool {
    recordingSession.phase == .recording && recordingSession.sleepPause != nil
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
          // 悬停底和焦点框向外伸，组间距从会名文字的右缘算。
          .padding(.trailing, -Tokens.V1.Space.xs - Tokens.V1.Size.liveBarInkInset)
          .disabled(recordingSession.phase == .stopping)
      default:
        TextField("会议名称", text: $meetingTitleDraft)
          .textFieldStyle(.plain)
          .font(Tokens.V1.Text.barTitle.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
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
      Button {
        requestEndMeeting()
      } label: {
        Text("结束会议").offset(y: -Tokens.V1.Size.liveBarInkInset)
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

/// 首行只响应麦克风读数变化。无声时五点静止，时钟跳秒不重画。
private struct FirstRowMicMeter: View, Equatable {
  let level: Float
  let paused: Bool
  let failed: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.displayScale) private var scale

  nonisolated static func == (a: Self, b: Self) -> Bool {
    a.level == b.level && a.paused == b.paused && a.failed == b.failed
  }

  var body: some View {
    if paused {
      MicLevelBar(
        level: level, isPaused: paused, width: Tokens.V1.Space.lg, track: Tokens.V1.Color.paper3)
    } else if failed {
      Color.clear.frame(width: Tokens.V1.Space.lg, height: Tokens.V1.Size.statusIcon)
    } else {
      MicrophoneMark(strength: CGFloat(min(1, max(0, level))), scale: scale)
        .frame(width: Tokens.V1.Space.lg, height: Tokens.V1.Size.statusIcon)
        .animation(reduceMotion ? nil : .linear(duration: Tokens.V1.Motion.fast), value: level)
        .accessibilityHidden(true)
    }
  }
}

/// 同一读数只插值一次。五根柱共用中线，宽度、中心距和高度比例取自标志。
private struct MicrophoneMark: View, Animatable {
  var strength: CGFloat
  let scale: CGFloat

  // SwiftUI 插值只读写本值的标量，不访问会话或窗口。
  nonisolated var animatableData: CGFloat {
    get { strength }
    set { strength = newValue }
  }

  var body: some View {
    Canvas { context, size in
      context.fill(path(in: CGRect(origin: .zero, size: size)), with: .color(Tokens.V1.Color.ok))
    }
    .allowsHitTesting(false)
  }

  private func path(in rect: CGRect) -> Path {
    let bars = Tokens.V1.BrandMark.bars
    let width = Tokens.V1.BrandMark.barWidth
    let peak = bars[bars.count / 2].height
    var path = Path()
    for bar in bars {
      let half = max(width / 2, (rect.height * strength * bar.height / peak / 2 * scale).rounded() / scale)
      let box = CGRect(
        x: rect.minX + bar.centerX - bars[0].centerX, y: rect.midY - half,
        width: width, height: half * 2)
      path.addRoundedRect(in: box, cornerSize: CGSize(
        width: Tokens.V1.BrandMark.strokeRadius, height: Tokens.V1.BrandMark.strokeRadius))
    }
    return path
  }
}

/// 会中首行的录音组：红点、时长、麦克风电平；整场暂停时是琥珀双杠、停住的时长、「已暂停」；
/// 两路都没存上时是红色警示字形、停住的时长。
/// 自己观察会话：电平一秒变约 10 次，只重画这一小块。
/// 读数取 `meetingElapsed(at:)`，扣掉暂停，和轨上录制块同一个数。
struct LiveRecordingStatus: View {
  @Environment(\.launchingMark) private var launching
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
    return (session.phase == .recording || session.phase == .stopping) && pause == nil && stoppedAt == nil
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
              .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
              .runtimeAccessibilityIdentifier("cockpit.recording.stopped")
          } else if pause == nil {
            PulsingDot(color: Tokens.V1.Color.rec, size: Tokens.V1.Space.xs)
          } else {
            Image(systemName: "pause.fill")
              .font(Tokens.V1.Text.micro.font)
              .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
              .runtimeAccessibilityIdentifier("cockpit.recording.paused")
          }
          Text(time)
            .monospacedDigit()
            .runtimeAccessibilityIdentifier("cockpit.recording.time")
            .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
          if pause != nil {
            Text("已暂停")
              .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
          } else if showsLevel {
            FirstRowMicMeter(
              level: session.phase == .recording ? session.microphoneLevel : 0,
              paused: session.isMicrophonePaused, failed: session.issue?.cause == .capture
            )
            .equatable()
            .transaction { if session.phase != .recording { $0.disablesAnimations = true } }
            .opacity(launching ? 0 : 1)
            .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.meter: $0] }
            .contentShape(Rectangle())
            .help("麦克风音量")
            .runtimeAccessibilityIdentifier("cockpit.recording.level")
            // 计时末位留有一点边白。五柱比布局框窄两点，组间距按墨迹算。
            .padding(.leading, Tokens.V1.Space.lg - Tokens.V1.Space.xs - Tokens.V1.Size.liveBarInkInset)
            .padding(.trailing, Tokens.V1.BrandMark.line.width - Tokens.V1.Space.lg)
          }
        }
        .font(Tokens.V1.Text.barTitle.font)
        .foregroundStyle(pause == nil ? Tokens.V1.Color.rec : Tokens.V1.Color.warn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stateLabel)，\(time)")
        .accessibilityAddTraits(.isStaticText)
      }
      .fixedSize()
      .frame(height: Tokens.V1.Size.control)
      .runtimeAccessibilityIdentifier("cockpit.recording")
    }
  }
}

/// 从外壳内部读取首行高度，和实时小结用同一档内距。会名编辑框自己有 8 点内距。
private struct CockpitTitleInset: ViewModifier {
  @Environment(\.workspaceTopHeight) private var topHeight

  func body(content: Content) -> some View {
    let columns = LiveColumns(isCompact: topHeight == Tokens.V1.Size.barHeight)
    content.padding(.leading, columns.summaryInset - Tokens.V1.Space.xs)
  }
}

/// 完整内容容得下就留 40，否则收到 24。会名的压缩优先级低于录音组、警示和动作。
/// 测量和摆放用同一份宽度提议，不从上一帧的布局反推，改宽时不会切换编辑框或弹层宿主。
private struct CockpitGroups: Layout {
  let frozenGap: CGFloat?
  static var layoutProperties: LayoutProperties { HStackLayout.layoutProperties }

  private func stack(spacing: CGFloat) -> some Layout {
    HStackLayout(alignment: .center, spacing: spacing)
  }

  private func row(_ proposal: ProposedViewSize, _ subviews: Subviews) -> some Layout {
    if let frozenGap { return stack(spacing: frozenGap) }
    let wide = Tokens.V1.Space.xl + Tokens.V1.Space.xs
    let ideal = subviews.reduce(wide * CGFloat(max(0, subviews.count - 1))) { width, view in
      width + view.sizeThatFits(.unspecified).width
    }
    return stack(spacing: ideal <= (proposal.width ?? .infinity) ? wide : Tokens.V1.Space.lg)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let stack = row(proposal, subviews)
    var metrics = stack.makeCache(subviews: subviews)
    return stack.sizeThatFits(proposal: proposal, subviews: subviews, cache: &metrics)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let stack = row(proposal, subviews)
    var metrics = stack.makeCache(subviews: subviews)
    stack.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &metrics)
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
    let ideal = min(
      subviews.first?.sizeThatFits(.unspecified).width ?? 0,
      Tokens.V1.Size.meetingTitleMaxWidth + Tokens.V1.Space.xs - Tokens.V1.Size.liveBarInkInset)
    let available = max(Tokens.V1.Size.meetingTitleMinWidth, proposal.width ?? ideal)
    return ProposedViewSize(width: min(ideal, available), height: proposal.height)
  }
}

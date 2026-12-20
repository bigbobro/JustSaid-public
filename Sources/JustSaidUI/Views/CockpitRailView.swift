import JustSaidCore
import SwiftUI

/// 主图标轨内的录制控件；不再拥有第二条轨的宽度、底色或导航入口。
struct CockpitRailControls: View {
  @ObservedObject var recordingSession: RecordingSession
  @Binding var transcriptPresentation: LiveTranscriptPresentationState
  @Binding var isShowingChapterDirectory: Bool
  let chapterTopics: [SummaryTopic]
  let chapterNowCoveredLabel: String
  let onSelectChapter: (UUID) -> Void
  let onReturnToMeeting: () -> Void
  let isSelected: Bool
  let onOpenSettings: () -> Void
  /// 点名提醒:与设置、会议库顶栏读写同一份偏好。
  let nameAlertPreferences: NameAlertPreferencesStore
  let nameAlertSession: NameAlertSession?

  @Environment(\.workspaceRail) private var layout
  @State private var isMicrophoneHovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// 会话开关只在录制链路活跃时可用——与旧顶栏同一判定（recording/stopping）。
  private var isSessionActive: Bool {
    recordingSession.phase == .recording || recordingSession.phase == .stopping
  }

  /// 录音中整场暂停着(电脑睡眠或主动暂停;醒来提问在不在场都算)。
  private var isSleepPaused: Bool {
    recordingSession.phase == .recording && recordingSession.sleepPause != nil
  }

  /// 录制块暂停态的悬停第一行:合盖暂停「电脑睡眠，已暂停」,主动暂停「已暂停」(设计系统「主动暂停」)。
  private var pausedLabel: String {
    recordingSession.sleepPause?.cause == .manual ? "已暂停" : "电脑睡眠，已暂停"
  }

  var body: some View {
    if isSessionActive {
      VStack(spacing: Tokens.V1.Space.s2xs) {
        recordingIndicator
        microphoneIndicator
        nameAlertSlot
        chapterSlot
        transcriptSlot
      }
    }
  }

  // MARK: - 录制与输入状态

  /// 录制红点 + 计时。基准仍是 `RecordingSession.startedAt`（meeting.json 的权威起点），
  /// 与旧顶栏计时器同源——菜单栏开录时界面自记的时刻会永远停在 00:00。
  /// 读数取 `meetingElapsed(at:)`：扣掉睡眠暂停，暂停中停在暂停那一刻。
  @ViewBuilder
  private var recordingIndicator: some View {
    if isSessionActive, let startedAt = recordingSession.startedAt {
      Button {
        layout.dismissPreview()
        onReturnToMeeting()
      } label: {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
          let stack = layout.expanded
            ? AnyLayout(HStackLayout(spacing: Tokens.V1.Space.s2xs))
            : AnyLayout(VStackLayout(spacing: Tokens.V1.Space.s2xs))
          stack {
            if isSleepPaused {
              Image(systemName: "pause.fill")
                .font(.system(size: Tokens.V1.Space.xs, weight: .bold))
                .foregroundStyle(Tokens.V1.Color.warn)
                .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
                .runtimeAccessibilityIdentifier("cockpit.rail.recording.sleep-paused")
            } else {
              PulsingDot(color: Tokens.V1.Color.rec, size: Tokens.V1.Space.xs)
            }
            Text(ElapsedTime.shortLabel(recordingSession.meetingElapsed(at: context.date)))
              .font((layout.expanded ? Tokens.V1.Text.strong : Tokens.V1.Text.micro).font.monospacedDigit())
              .foregroundStyle(isSleepPaused ? Tokens.V1.Color.warn : Tokens.V1.Color.rec)
              .lineLimit(1)
              .fixedSize()
            if layout.expanded { Spacer(minLength: 0) }
            MicLevelBar(
              level: recordingSession.microphoneLevel,
              isPaused: recordingSession.isMicrophonePaused,
              width: layout.expanded ? nil : Tokens.V1.Size.control)
              .frame(maxWidth: layout.expanded ? Tokens.V1.Space.lg : Tokens.V1.Size.control)
          }
          .padding(.horizontal, layout.expanded ? Tokens.V1.Space.xs : 0)
          .frame(
            width: layout.expanded ? layout.itemWidth : Tokens.V1.Size.recordBlock.width,
            height: layout.expanded ? layout.itemHeight : Tokens.V1.Size.recordBlock.height)
          .contentShape(Rectangle())
        }
      }
      .buttonStyle(AppRailButtonStyle(selected: isSelected))
      .help(isSleepPaused ? "\(pausedLabel)\n返回会议" : "返回会议")
      .accessibilityLabel(isSleepPaused ? "\(pausedLabel)，返回会议" : "正在录制，返回会议")
      .runtimeAccessibilityIdentifier("cockpit.rail.recording")
      .runtimeAccessibilityIdentifier("app.rail.recording")
    }
  }

  /// 选中与实际使用必须一眼可见(owner 2026-10-20:「我根本不知道选择了什么 mic」)。
  ///
  /// **为什么不用 `Label(_, systemImage: "checkmark")`**:本机实测(SwiftUI Menu /
  /// macOS 27)那颗 checkmark 在菜单里根本不渲染——截图没有勾,AX 里 7 个 `AXMenuItem`
  /// 的 `AXMenuItemMarkChar` 全为空。同一个探针里 `Toggle` 自带勾、纯文本 ✓ 也画得出来。
  /// 所以选中态改成**文字标记**:行首 `✓`,正在切换的那一项后面跟「（切换中）」。
  /// 意图(你要用哪个)与实际(who 正在录)分开写:两者不一致时用户最需要知道。
  ///
  /// **整格都是热区**(owner 2026-09-21):原来只有那颗 14pt 的 `mic.fill` 是 Menu 的 label,
  /// 格子仍按 railItem 整格画悬停底,点在高亮区里却不出菜单——同一条轨上的
  /// 点名 / 章节 / 转写(都是 `RailButton`)是整格可点的,只有这一格例外。
  /// 图标与状态字一起做 label，悬停底与 `RailButton` 共用 scrim 和 Radius.md。
  ///
  /// **第一行是「暂停麦克风」/「恢复麦克风」(⌥⌘P)**(2026-12-08 方案 C):麦克风那一路的动作放在麦克风那一格,
  /// 顶栏不再放这颗。整场暂停中不可点(隐私选择不替用户撤销,也不在暂停中改)。⌥⌘P 的 owner 仍在 App 菜单命令,
  /// 这里的键帽只是显示;菜单关着时不注册。
  private var microphoneIndicator: some View {
    Menu {
      Button(recordingSession.isMicrophonePaused ? "恢复麦克风" : "暂停麦克风") {
        if recordingSession.isMicrophonePaused {
          recordingSession.resumeMicrophone()
        } else {
          recordingSession.pauseMicrophone()
        }
      }
      .keyboardShortcut("p", modifiers: [.command, .option])
      .disabled(recordingSession.phase != .recording || recordingSession.sleepPause != nil)
      Divider()
      microphoneChoice(.automatic, title: "自动跟随系统")
      Divider()
      ForEach(recordingSession.microphoneInputDevices) { device in
        microphoneChoice(.device(uid: device.uid, name: device.name), title: device.name)
      }
      if case .device(let uid, let name) = recordingSession.microphoneInputPreference,
        !recordingSession.microphoneInputDevices.contains(where: { $0.uid == uid })
      {
        let state = recordingSession.microphoneInputDirectoryIsKnown ? "未连接" : "状态未知"
        Text("✓ \(name ?? "首选麦克风")（\(state)）")
      }
    } label: {
      // 整场暂停时采集链已拆，不能再写「使用中」。保留 VoiceOver 可读的图标。
      RailControlLabel(
        symbol: "mic.fill", title: recordingSession.sleepPause == nil ? Text(microphoneStatusLabel) : nil,
        microphone: true)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .background(
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
          .fill(isMicrophoneHovering ? Tokens.V1.Color.scrim : .clear)
      )
      .contentShape(Rectangle())
      .onHover { isMicrophoneHovering = $0 }
      .animation(
        reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast),
        value: isMicrophoneHovering)
    }
    // 让原生菜单采用侧栏自己的标签布局与整行热区。
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .tint(Tokens.V1.Color.ink2)
    .disabled(recordingSession.phase == .stopping)
    .help([recordingSession.microphoneInputStatus.text, recordingSession.microphoneInputStatus.notice]
      .compactMap { $0 }.joined(separator: "\n"))
    .accessibilityLabel("麦克风输入，\(recordingSession.microphoneInputStatus.text)")
    .runtimeAccessibilityIdentifier("cockpit.rail.mic.menu")
    .runtimeAccessibilityIdentifier("cockpit.rail.mic")
  }

  private var microphoneStatusLabel: String {
    switch recordingSession.microphoneInputStatus {
    case .idle: return "待开录"
    case .pending: return "切换中"
    case .active: return "使用中"
    case .unready: return "未就绪"
    }
  }

  /// 每一项写两件事:你的**选择**(偏好,行首 ✓)和**实况**(这台是不是正在录/正在切)。
  /// 2026-10-20 owner:「我根本不知道选择了什么 mic」——原来这两种信息都只能靠悬停提示。
  private func microphoneChoice(_ preference: MicrophoneInputPreference, title: String) -> some View
  {
    let selected = isSelected(preference)
    let live = liveMark(for: preference)
    return Button {
      recordingSession.selectMicrophoneInput(preference)
    } label: {
      Text((selected ? "✓ " : "") + title + (live.map { "（\($0)）" } ?? ""))
    }
  }

  /// 意图选中:偏好等于这一项。
  private func isSelected(_ preference: MicrophoneInputPreference) -> Bool {
    switch (preference, recordingSession.microphoneInputPreference) {
    case (.automatic, .automatic): return true
    case (.device(let uid, _), .device(let selected, _)): return uid == selected
    default: return false
    }
  }

  /// 实况标记:正在录制这一路时写「正在使用」,切过去的等待期写「切换中」,
  /// 其余不写。「正在使用」取**已确认的绑定**,不是偏好——意图和事实必须分开。
  private func liveMark(for preference: MicrophoneInputPreference) -> String? {
    switch recordingSession.microphoneInputStatus {
    case .active(let binding, _):
      switch preference {
      case .device(let uid, _): return binding.device.uid == uid ? "正在使用" : nil
      case .automatic: return nil
      }
    case .pending(let target):
      switch preference {
      case .device(let uid, _): return target.device.uid == uid ? "切换中" : nil
      case .automatic: return nil
      }
    case .idle, .unready:
      return nil
    }
  }

  // MARK: - 会话开关

  /// 点名提醒。菜单内容与会议库顶栏那颗完全相同,只是外面那层换成轨上的一格。
  @ViewBuilder
  private var nameAlertSlot: some View {
    NameAlertToolbarMenu(
      preferences: nameAlertPreferences,
      session: nameAlertSession,
      placement: .rail,
      isMeetingPaused: recordingSession.sleepPause != nil,
      onOpenSettings: onOpenSettings
    )
    .runtimeAccessibilityIdentifier("cockpit.rail.name-alerts")
  }

  @ViewBuilder
  private var chapterSlot: some View {
    if isSessionActive {
      RailButton(
        systemImage: "list.bullet",
        label: "章节",
        isOn: false,
        statusDotIdentifier: nil
      ) {
        isShowingChapterDirectory = true
      }
      // ⌘K 的唯一 owner 在 app 菜单命令(批1),按钮只管点击。
      .popover(isPresented: $isShowingChapterDirectory, arrowEdge: .trailing) {
        ChapterDirectoryView(
          topics: chapterTopics,
          nowCoveredLabel: chapterNowCoveredLabel
        ) { topicID in
          onSelectChapter(topicID)
          isShowingChapterDirectory = false
        }
      }
      .help("章节目录：跳到任意已聊过的话题")
      .accessibilityLabel("章节目录")
      .runtimeAccessibilityIdentifier("cockpit.rail.chapters")
    }
  }

  @ViewBuilder
  private var transcriptSlot: some View {
    if isSessionActive {
      LiveTranscriptRailButton(presentation: $transcriptPresentation)
    }
  }

}

/// 会话菜单和按钮共用图标基线、状态短字与整行热区。
struct RailControlLabel: View {
  let symbol: String
  let title: Text?
  var microphone = false
  @Environment(\.workspaceRail) private var layout

  var body: some View {
    let stack = layout.expanded
      ? AnyLayout(HStackLayout(spacing: Tokens.V1.Space.xs))
      : AnyLayout(VStackLayout(spacing: Tokens.V1.Space.s2xs))
    stack {
      Image(systemName: symbol)
        .font(.system(size: layout.iconSize))
        .frame(width: Tokens.V1.Space.lg)
        .accessibilityHidden(title != nil)
      if microphone && layout.expanded {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Tokens.V1.Space.xs) {
            // 由菜单朗读「麦克风输入，…」。暂停时没有状态字，保留上方图标作为可读子项。
            Text("麦克风").font(Tokens.V1.Text.label.font).accessibilityHidden(true)
            Spacer(minLength: 0)
            status
          }
          status
        }
      } else if microphone {
        status
      } else if let title {
        title
          .font(layout.expanded ? Tokens.V1.Text.label.font : Tokens.V1.Text.micro.font)
      }
    }
    .lineLimit(1)
    .padding(.horizontal, layout.expanded ? Tokens.V1.Space.xs : 0)
    .frame(
      width: layout.itemWidth, height: layout.itemHeight,
      alignment: layout.expanded ? .leading : .center)
  }

  @ViewBuilder private var status: some View {
    if let title {
      title
        .font(Tokens.V1.Text.micro.font)
        .fixedSize()
        .runtimeAccessibilityIdentifier("cockpit.rail.mic.status")
    }
  }
}

/// 会话图标与主导航共用 v1 轨格、前景和选中背景。
struct RailButton: View {
  let systemImage: String
  let label: String
  let isOn: Bool
  /// 非 nil 时右上角画状态点，并以该标识入可访问层级（闲聊未封口 / 麦克风暂停）。
  let statusDotIdentifier: String?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      RailControlLabel(symbol: systemImage, title: Text(label))
      .overlay(alignment: .topTrailing) {
        if let statusDotIdentifier {
          Circle()
            .fill(Tokens.V1.Color.warn)
            .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
            .overlay(Circle().stroke(Tokens.V1.Color.rail, lineWidth: Tokens.V1.Size.focusWidth))
            .padding(.top, Tokens.V1.Space.s2xs)
            .padding(.trailing, Tokens.V1.Space.xs)
            .accessibilityHidden(true)
            .runtimeAccessibilityIdentifier(statusDotIdentifier)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(AppRailButtonStyle(selected: isOn))
  }
}

/// 录制块内的麦克风电平：正常用 v1 ok，暂停时显示 warn 短杠。
struct MicLevelBar: View {
  let level: Float
  var isPaused = false
  /// nil 时随容器撑满（设置里的测试电平）；默认保持控制轨的固定宽度。
  var width: CGFloat? = Tokens.V1.Size.control

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Tokens.V1.Color.rule)
        Capsule()
          .fill(isPaused ? Tokens.V1.Color.warn : Tokens.V1.Color.ok)
          .frame(width: geometry.size.width * (isPaused ? 1 : CGFloat(min(max(level, 0), 1))))
          .animation(reduceMotion ? nil : .linear(duration: Tokens.V1.Motion.fast), value: level)
      }
    }
    .frame(width: width, height: Tokens.V1.Space.s2xs)
    .accessibilityHidden(true)
  }
}

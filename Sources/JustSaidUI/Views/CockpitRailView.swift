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
  let language: RailLanguage
  let onOpenSettings: () -> Void
  /// 点名提醒:与设置、会议库顶栏读写同一份偏好。
  let nameAlertPreferences: NameAlertPreferencesStore
  let nameAlertSession: NameAlertSession?
  let onJumpToTranscript: (TimeInterval) -> Void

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

  /// 两路都没存上：录音停在第几秒。整场暂停时照暂停画。
  private var stoppedAt: TimeInterval? {
    isSleepPaused ? nil : recordingSession.saveFailure?.stoppedAt
  }

  /// 录制块的读屏说明，暂停和没存上时也是悬停的第一行。
  private var recordingLabel: String {
    if isSleepPaused { return pausedLabel }
    if stoppedAt != nil, let failure = recordingSession.saveFailure { return failure.noticeText }
    return "正在录制"
  }

  /// 录制块暂停态的说明:合盖暂停「电脑睡眠，已暂停」,主动暂停「已暂停」(设计系统「主动暂停」)。
  private var pausedLabel: String {
    recordingSession.sleepPause?.cause == .manual ? "已暂停" : "电脑睡眠，已暂停"
  }

  var body: some View {
    if isSessionActive {
      VStack(spacing: layout.height <= Tokens.V1.Size.shortWindowHeight ? 0 : Tokens.V1.Space.s2xs) {
        // 会中页的首行已经有红点和时长，这一块只在离开会中页时出现，是那些页面上唯一的录制指示。
        if !isSelected { recordingIndicator }
        microphoneIndicator
        RailLanguageMenu(language: language)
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
            ? AnyLayout(HStackLayout(spacing: 0))
            : AnyLayout(VStackLayout(spacing: Tokens.V1.Space.s2xs))
          stack {
            Group {
              if isSleepPaused {
                Image(systemName: "pause.fill")
                  .font(.system(size: Tokens.V1.Space.xs, weight: .bold))
                  .foregroundStyle(Tokens.V1.Color.wingWarning)
                  .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
                  .runtimeAccessibilityIdentifier("cockpit.rail.recording.sleep-paused")
              } else if stoppedAt != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                  .font(.system(size: Tokens.V1.Space.xs, weight: .bold))
                  .foregroundStyle(Tokens.V1.Color.wingTimer)
                  .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
                  .runtimeAccessibilityIdentifier("cockpit.rail.recording.stopped")
              } else {
                PulsingDot(color: Tokens.V1.Color.wingTimer, size: Tokens.V1.Space.xs)
              }
            }
            // 展开时红点和上下几格的图标同一中线。
            .frame(width: layout.expanded ? Tokens.V1.Size.railItem.width : nil)
            Text(ElapsedTime.shortLabel(
              stoppedAt ?? recordingSession.meetingElapsed(at: context.date)))
              .font((layout.expanded ? Tokens.V1.Text.strong : Tokens.V1.Text.micro).font.monospacedDigit())
              .foregroundStyle(isSleepPaused ? Tokens.V1.Color.wingWarning : Tokens.V1.Color.wingTimer)
              .lineLimit(1)
              .fixedSize()
            if layout.expanded { Spacer(minLength: 0) }
            MicLevelBar(
              level: stoppedAt == nil ? recordingSession.microphoneLevel : 0,
              isPaused: recordingSession.isMicrophonePaused,
              width: layout.expanded ? nil : Tokens.V1.Size.control, onRail: true)
              .frame(maxWidth: layout.expanded ? Tokens.V1.Space.lg : Tokens.V1.Size.control)
          }
          .padding(.trailing, layout.expanded ? Tokens.V1.Space.xs : 0)
          .frame(
            width: layout.expanded ? layout.itemWidth : Tokens.V1.Size.recordBlock.width,
            height: Tokens.V1.Size.recordBlock.height)
          .contentShape(Rectangle())
        }
      }
      .buttonStyle(AppRailButtonStyle(selected: false))
      // 收起时录制块比格子宽，两侧各伸出一点，仍和其他格同一中线。
      .frame(width: layout.itemWidth)
      .help(isSleepPaused || stoppedAt != nil ? "\(recordingLabel)\n返回会议" : "返回会议")
      .accessibilityLabel("\(recordingLabel)，返回会议")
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
  /// 图标与状态字一起做 label，悬停底与 `RailButton` 共用 row-hover 和 Radius.md。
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
      RailControlLabel(symbol: "mic.fill", title: Text("麦克风"), status: microphoneStatus)
      .foregroundStyle(Tokens.V1.Color.wingText)
      .background(
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
          .fill(isMicrophoneHovering ? Tokens.V1.Color.wingHover : .clear)
      )
      .contentShape(Rectangle())
      .onHover { isMicrophoneHovering = $0 }
      .animation(
        reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast),
        value: isMicrophoneHovering)
    }
    // 让原生菜单采用侧栏自己的标签布局与整行热区。
    .menuStyle(.button)
    .buttonStyle(V1PlainButtonStyle())
    .menuIndicator(.hidden)
    .fixedSize()
    .tint(Tokens.V1.Color.wingText)
    .disabled(recordingSession.phase == .stopping)
    .help([recordingSession.microphoneInputStatus.text, recordingSession.microphoneInputStatus.notice]
      .compactMap { $0 }.joined(separator: "\n"))
    .accessibilityLabel("麦克风输入，\(recordingSession.microphoneInputStatus.text)")
    .runtimeAccessibilityIdentifier("cockpit.rail.mic.menu")
    .runtimeAccessibilityIdentifier("cockpit.rail.mic")
  }

  /// 只有和「正常收音」不同的状态才写字。整场暂停时采集链已拆，录制块已写明，这里不再说。
  private var microphoneStatus: RailControlLabel.Status? {
    guard recordingSession.sleepPause == nil else { return nil }
    switch recordingSession.microphoneInputStatus {
    case .active: return nil
    case .idle: return .init(text: "待开录", color: Tokens.V1.Color.wingMuted)
    case .pending: return .init(text: "切换中", color: Tokens.V1.Color.wingMuted)
    case .unready: return .init(text: "未就绪", color: Tokens.V1.Color.wingWarning)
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

  /// 点名提醒。
  @ViewBuilder
  private var nameAlertSlot: some View {
    NameAlertToolbarMenu(
      preferences: nameAlertPreferences,
      session: nameAlertSession,
      onShowCall: isSelected ? { elapsed in
        layout.dismissPreview()
        onJumpToTranscript(elapsed)
      } : nil,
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
      .help("章节目录")
      .accessibilityLabel("章节目录")
      .runtimeAccessibilityIdentifier("cockpit.rail.chapters")
    }
  }

  @ViewBuilder
  private var transcriptSlot: some View {
    if isSessionActive {
      LiveTranscriptRailButton(presentation: $transcriptPresentation, isOnMeetingPage: isSelected)
    }
  }

}

/// 语言下拉的三项，当前项由系统打勾。
struct MeetingLanguageChoices: View {
  @Binding var selection: MeetingLanguage

  var body: some View {
    Picker("说话语言", selection: $selection) {
      ForEach(MeetingLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
    }
    .pickerStyle(.inline)
    .labelsHidden()
  }
}

/// 图标轨上的本场说话语言。`selection` 为空时这个引擎开录后不能切，只读。
struct RailLanguage {
  let current: MeetingLanguage
  let selection: Binding<MeetingLanguage>?
}

/// 麦克风格下面的一格：图标加当前值，不写「语言」。能切时点开是下拉，不能切时置灰。
private struct RailLanguageMenu: View {
  let language: RailLanguage
  @State private var isHovering = false

  var body: some View {
    let cell = RailControlLabel(symbol: "character.bubble", title: Text(language.current.displayName))
      .foregroundStyle(language.selection == nil ? Tokens.V1.Color.wingMuted : Tokens.V1.Color.wingText)
    Group {
      if let selection = language.selection {
        Menu {
          MeetingLanguageChoices(selection: selection)
        } label: {
          cell
            .background(
              isHovering ? Tokens.V1.Color.wingHover : .clear,
              in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(Tokens.V1.Color.wingText)
        .help("本场语言")
        .accessibilityLabel("本场说话语言，当前 \(language.current.displayName)")
      } else {
        cell
          .help("录制中不能切换")
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("本场说话语言：\(language.current.displayName)")
      }
    }
    .runtimeAccessibilityIdentifier("cockpit.rail.language")
  }
}

/// 会话菜单和按钮共用图标基线、格名与整行热区。
struct RailControlLabel: View {
  /// 要说明的麦克风状态。收起时顶替格名，展开时跟在格名右边。
  struct Status {
    let text: String
    let color: Color
  }

  let symbol: String
  let title: Text
  var status: Status?
  @Environment(\.workspaceRail) private var layout

  var body: some View {
    let stack = layout.expanded
      ? AnyLayout(HStackLayout(spacing: 0))
      : AnyLayout(VStackLayout(spacing: Tokens.V1.Space.s2xs))
    stack {
      Image(systemName: symbol)
        .font(.system(size: Tokens.V1.Size.railCompactIcon))
        .frame(width: Tokens.V1.Size.railItem.width)
        .accessibilityHidden(true)
      if !layout.expanded {
        if let status { statusText(status) } else { title.font(Tokens.V1.Text.micro.font) }
      } else if let status {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Tokens.V1.Space.xs) {
            title.font(Tokens.V1.Text.label.font).fixedSize()
            Spacer(minLength: 0)
            statusText(status).padding(.trailing, Tokens.V1.Space.xs)
          }
          statusText(status)
        }
      } else {
        title.font(Tokens.V1.Text.label.font)
      }
    }
    .lineLimit(1)
    .frame(
      width: layout.itemWidth,
      height: layout.height <= Tokens.V1.Size.shortWindowHeight
        ? Tokens.V1.Size.railItem.height : Tokens.V1.Size.barHeight,
      alignment: layout.expanded ? .leading : .center)
  }

  private func statusText(_ status: Status) -> some View {
    Text(status.text)
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(status.color)
      .fixedSize()
      .runtimeAccessibilityIdentifier("cockpit.rail.mic.status")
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
            .fill(Tokens.V1.Color.wingWarning)
            .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
            .overlay(Circle().stroke(Tokens.V1.Color.wing, lineWidth: Tokens.V1.Size.focusWidth))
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
  var onRail = false
  var height: CGFloat = Tokens.V1.Space.s2xs
  var track: Color?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(track ?? (onRail ? Tokens.V1.Color.wingPressed : Tokens.V1.Color.rule))
        Capsule()
          .fill(isPaused ? (onRail ? Tokens.V1.Color.wingWarning : Tokens.V1.Color.warn)
            : (onRail ? Tokens.V1.Color.hot : Tokens.V1.Color.ok))
          .frame(width: geometry.size.width * (isPaused ? 1 : CGFloat(min(max(level, 0), 1))))
          .animation(reduceMotion ? nil : .linear(duration: Tokens.V1.Motion.fast), value: level)
      }
    }
    .frame(width: width, height: height)
    .accessibilityHidden(true)
  }
}

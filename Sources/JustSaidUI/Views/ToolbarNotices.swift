import JustSaidCore
import SwiftUI

extension MainWorkspaceView {
  @ViewBuilder
  var cockpitNotices: some View {
    let notices = LiveNoticeRegistry.toolbar(for: liveNoticeInputs, summary: summaryFeed.engineStatus)
    if let first = notices.first {
      // 「+N」自己的点击框在文字两边各留约 8 点，组内不再重复加一次。
      HStack(spacing: 0) {
        ToolbarNoticeItem(
          notice: first, shortText: shortNoticeText(first)
        ) { style in
          toolbarNoticeBody(first, style: style)
        }
        .id(first.id)
        if notices.count > 1 {
          let rest = notices.dropFirst()
          MoreToolbarNotices(count: rest.count, warns: rest.contains { $0.level == .warn }) {
            ForEach(rest) { notice in toolbarNoticeBody(notice) }
          }
          .fixedSize()
        }
      }
      .layoutPriority(first.id == "post-meeting" ? 3 : 0)
    }
  }

  @ViewBuilder
  private func toolbarNoticeBody(_ notice: LiveNotice, style: ToolbarNoticeStyle? = nil) -> some View {
    if let leg = notice.leg {
      if let text = recordingSession.legHealthNotice(for: leg) {
        let warns = notice.level == .warn
        NoticeShell(
          level: warns ? .warn : .info, systemImage: warns ? "exclamationmark.triangle.fill" : "checkmark.circle",
          text: text
        ) { EmptyView() }
        .runtimeAccessibilityIdentifier("cockpit.leg-health", probeLabel: text)
      }
    } else {
      noticeBody(notice.id, toolbar: style)
    }
  }

  private func shortNoticeText(_ notice: LiveNotice) -> String? {
    if let leg = notice.leg {
      let name = leg == .microphone ? "麦克风" : "系统声音"
      switch recordingSession.legHealth[leg] {
      case .givenUp: return name + "未能恢复"
      case .stalled: return name + "正在恢复"
      default: return nil
      }
    }
    switch notice.id {
    case "system-scope-failed": return "系统声音可能没录上"
    case "engine-issue" where recordingSession.issue?.cause == .capture: return "录不到你的声音"
    case "sleep-paused":
      return appCoordinator.pausePrompt.map { "电脑在 \(ChineseDateText.time($0.sleptAt)) 睡眠" }
    case "system-scope-idle", "system-scope-silent":
      switch recordingSession.systemAudioScopeNotice {
      case .sourceIdle(let app), .silentTap(let app):
        return String(SystemAudioScopeNotice.sourceIdleText(appName: app).dropLast())
      default: return nil
      }
    default: return nil
    }
  }
}

/// 锚点留在各档宽度外面，窗口变窄时弹层仍跟着同一条提示。
struct ToolbarNoticeItem<Content: View>: View {
  let notice: LiveNotice
  let shortText: String?
  @ViewBuilder var content: (ToolbarNoticeStyle?) -> Content
  @State private var expanded = false

  var body: some View {
    let style = ToolbarNoticeStyle(
      shortText: shortText, keepsAction: notice.id == "post-meeting",
      showsAction: notice.id != "language-mismatch" && notice.id != "low-recognition",
      reveal: { expanded = true })
    content(style)
      .environment(\.toolbarNotice, style)
      .popover(isPresented: $expanded, arrowEdge: .bottom) {
        ToolbarNoticeDetails { content(nil) }
      }
  }
}

private struct MoreToolbarNotices<Content: View>: View {
  let count: Int
  let warns: Bool
  @ViewBuilder var content: () -> Content
  @State private var expanded = false
  @State private var hovering = false

  var body: some View {
    let label = "还有 \(count) 条提示" + (warns ? "，包含警示" : "")
    Button {
      expanded = true
    } label: {
      Text("+\(count)")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(warns ? Tokens.V1.Color.warn : Tokens.V1.Color.ink2)
        .padding(.horizontal, (Tokens.V1.Size.controlSm - Tokens.V1.Size.statusIcon) / 2)
        .frame(minWidth: Tokens.V1.Size.controlSm, minHeight: Tokens.V1.Size.control)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(
      hovering ? Tokens.V1.Color.rowHover : .clear,
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
    .onHover { hovering = $0 }
    .help("还有 \(count) 条提示")
    .accessibilityLabel(label)
    .runtimeAccessibilityIdentifier("cockpit.notices.more", probeLabel: label)
    .popover(isPresented: $expanded, arrowEdge: .bottom) {
      ToolbarNoticeDetails { content() }
    }
  }
}

/// 失败详情展开、恢复或新提示到达时，按内容重新量高。较多的提示在弹层内部滚动。
private struct ToolbarNoticeDetails<Content: View>: View {
  @ViewBuilder var content: () -> Content
  @State private var height = Tokens.V1.Size.noticeMinHeight

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        content()
      }
      .environment(\.toolbarNotice, nil)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: Tokens.V1.Size.overlayWidth, height: min(height, Tokens.V1.Size.liveTranscriptMaxHeight))
    .padding(Tokens.V1.Space.sm)
    .runtimeAccessibilityIdentifier("cockpit.notice.popover")
  }
}

extension MicrophonePauseBanner {
  /// 整场暂停的时间不计入三分钟。收成图标时，悬停与读屏仍有提醒和时长。
  func inToolbar(_ style: ToolbarNoticeStyle) -> some View {
    TimelineView(.periodic(from: pausedAt ?? .now, by: 1)) { context in
      let start = pausedAt ?? context.date
      let elapsed = context.date.timeIntervalSince(start) - sleepPausedDuration(start, context.date)
      let reminder = elapsed >= Self.reminderThreshold
      let message = Self.message(reminder: reminder)
      ToolbarNoticeLabel(
        style: style, level: .warn, systemImage: "mic.slash.fill", text: message,
        time: ElapsedTime.shortLabel(elapsed), reminder: reminder
      ) {
        Button("恢复麦克风", action: onResume)
          .buttonStyle(.v1Outline)
          .accessibilityLabel("恢复麦克风，本侧重新开始收音")
          .runtimeAccessibilityIdentifier("banner.mic-paused.resume")
      }
      .runtimeAccessibilityIdentifier(
        reminder ? "banner.mic-paused.reminder" : "banner.mic-paused.status", probeLabel: message)
    }
    .runtimeAccessibilityIdentifier("banner.mic-paused")
  }
}

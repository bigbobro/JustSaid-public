import JustSaidCore
import SwiftUI

/// 把手展开与悬浮小窗共用五态内容卡。关闭只关显示,确认只针对渲染时的点名。
public struct CompactOverlayView: View {
  @ObservedObject var model: CompactOverlayViewModel
  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.presenceDecorationActive) private var isActive

  public init(model: CompactOverlayViewModel) { self.model = model }

  static let closeZoneWidth = Tokens.V1.Size.overlayCloseZone
  private var isPending: Bool { model.pendingEvent != nil }
  private var hasTopBand: Bool {
    isPending || model.recordingPauseTitle != nil || model.isMicrophonePaused
      || model.actionConfirmation != nil
  }
  private var transition: Animation {
    .easeInOut(
      duration: reduceMotion ? Tokens.Motion.presenceReducedFade : Tokens.Motion.presenceTransition)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if model.carrier == .window {
        Capsule()
          .fill(Tokens.V1.Color.ink4)
          .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.overlayGripHeight)
          .frame(maxWidth: .infinity)
          .padding(.top, Tokens.V1.Space.xs)
          .padding(.bottom, hasTopBand ? Tokens.V1.Space.xs : 0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
          .runtimeAccessibilityIdentifier("compact.grip")
      }
      if let event = model.pendingEvent {
        NameAlertNameZone(event: event, onAcknowledge: model.onAcknowledge)
          .padding(.leading, Tokens.V1.Space.md)
          .padding(.trailing, Self.closeZoneWidth)
          .padding(.vertical, Tokens.V1.Space.sm)
          .background(Tokens.V1.Color.callSoft)
          .transition(.opacity)
          .runtimeAccessibilityIdentifier("compact.name-alert")
      }
      // 整场暂停时两路都停。继续记录后，按保留的麦克风状态显示恢复入口。
      if let title = model.recordingPauseTitle {
        recordingPausedStrip(title).transition(.opacity)
      } else if model.isMicrophonePaused {
        microphonePausedStrip.transition(.opacity)
      }
      if let text = model.actionConfirmation { receiptStrip(text).transition(.opacity) }
      ViewThatFits(in: .vertical) {
        VStack(alignment: .leading, spacing: 0) {
          header.frame(height: Tokens.V1.Size.controlLg)
          summaryContent
        }
        if model.isContentGeometryHeld {
          // 按住时弹出点名，剩余高度可能只有一行。保留完整头行，不露出半个字。
          header.frame(height: Tokens.V1.Text.label.lineHeight)
          Color.clear.frame(height: 0)
        }
      }
      .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
      .clipped()
      .layoutPriority(-1)
      footer
    }
    .frame(width: Tokens.V1.Size.overlayWidth, alignment: .topLeading)
    // 面板过渡和按住期间只收缩阅读区，操作始终留在窗内。
    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    .background(Tokens.V1.Color.raised)
    .clipShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
    .overlay { PresenceCardRim(isPending: isPending) }
    .overlay(alignment: .topTrailing) { closeButton }
    .animation(transition, value: model.pendingEvent?.id)
    .animation(transition, value: model.isMicrophonePaused)
    .animation(transition, value: model.recordingPauseTitle)
    .animation(transition, value: model.actionConfirmation)
    .accessibilityElement(children: .contain)
  }

  private var closeButton: some View {
    Button(action: model.onClose) {
      Image(systemName: "xmark")
        .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
    }
    .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
    .accessibilityLabel("关闭悬浮显示")
    .help("关闭悬浮显示；不改变点名提醒设置，录音与总结继续")
    .runtimeAccessibilityIdentifier("compact.close")
    .padding(.top, Tokens.V1.Space.s2xs)
    .padding(.trailing, Tokens.V1.Space.s2xs)
  }

  /// 两路都没存上时计时停住；整场暂停时照暂停那一刻。
  private var stoppedClock: TimeInterval? {
    model.recordingPauseTitle == nil ? model.saveFailure?.stoppedAt : nil
  }

  private var header: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Group {
        if model.recordingPauseTitle != nil {
          // 红点只表示在录;整场暂停中换成同尺寸的琥珀暂停字形(与轨上录制块同一画法)。
          Image(systemName: "pause.fill")
            .font(.system(size: Tokens.V1.Space.xs, weight: .bold))
            .foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("compact.header.paused")
        } else if let failure = model.saveFailure, failure.stoppedAt != nil {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: Tokens.V1.Space.xs, weight: .bold))
            .foregroundStyle(Tokens.V1.Color.rec)
            .help(failure.noticeText)
            .accessibilityLabel(failure.noticeText)
            .runtimeAccessibilityIdentifier("compact.header.stopped")
        } else {
          Circle()
            .fill(model.lines.isEmpty ? Tokens.V1.Color.accent : Tokens.V1.Color.rec)
            .runtimeAccessibilityIdentifier("compact.header.dot")
        }
      }
      .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
      .accessibilityHidden(stoppedClock == nil)
      // 还没有内容时的「正在听…」在整场暂停中不成立:不写字,只留暂停字形和停住的计时。
      if !(model.lines.isEmpty && model.recordingPauseTitle != nil) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          if !model.lines.isEmpty, let title = model.topicTitle {
            Text("当前正在聊 ·").fixedSize()
            Text(title).font(Tokens.V1.Text.label.font).help(title)
          } else {
            Text(model.lines.isEmpty ? "正在听…" : "当前正在聊")
          }
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
      } else {
        Spacer(minLength: 0)
      }
      Group {
        if model.lines.isEmpty {
          TimelineView(.animation(minimumInterval: 1, paused: !isActive)) { context in
            Text(
              ElapsedTime.shortLabel(
                stoppedClock ?? model.startedAt.map { _ in model.meetingClock(context.date) } ?? 0))
          }
        } else {
          // 与舞台同一叫法:「覆盖至」放在计时旁像钟点(ui-polish A-05)。
          Text("已整理到 \(model.coveredUntilLabel)")
        }
      }
      .font(Tokens.V1.Text.meta.font)
      .monospacedDigit()
      .fixedSize()
      .foregroundStyle(Tokens.V1.Color.ink3)
    }
    .lineLimit(1)
    .runtimeAccessibilityIdentifier("compact.header")
    .padding(.leading, Tokens.V1.Space.md)
    .padding(.trailing, Self.closeZoneWidth)
  }

  private var summaryContent: some View {
    let minimum = Tokens.V1.Size.overlaySummaryMinHeight
    let height = textScale.size(
      model.lines.isEmpty ? minimum : max(minimum, Tokens.V1.Text.body.lineHeight * 3))
    return Group {
      if model.lines.isEmpty {
        // 还没有内容时同舞台只说「正在听…」,那一句在头行;这里不再预告成形时间(ui-polish A-12)。
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if model.lines.count == 1 {
        summaryLines(lastLineLimit: 3)
      } else {
        // 两条共用三行。按实际字宽排版，首条只需一行时第二条也能展开到两行。
        ViewThatFits(in: .vertical) {
          summaryLines(lastLineLimit: 2)
          summaryLines(lastLineLimit: 1)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .frame(height: height, alignment: .topLeading)
    .clipped()
    .padding(.horizontal, Tokens.V1.Space.md)
    .runtimeAccessibilityIdentifier("compact.content")
  }

  private func summaryLines(lastLineLimit: Int) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      ForEach(Array(model.lines.enumerated()), id: \.element.id) { index, line in
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text("•")
            .frame(width: Tokens.V1.Space.xs)
            .foregroundStyle(Tokens.V1.Color.ink4)
            .accessibilityHidden(true)
          RichText(line.text)
            .foregroundStyle(Tokens.V1.Color.content)
            .lineLimit(index == model.lines.count - 1 ? lastLineLimit : 2)
            .truncationMode(.tail)
            .runtimeAccessibilityIdentifier("compact.content.text")
        }
      }
    }
    .readingText(size: textScale.size(Tokens.V1.Text.body.size))
    .fixedSize(horizontal: false, vertical: true)
  }

  private var footer: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      Button(action: model.onMark) {
        Label(
          model.markConfirmation == nil ? "标记重点" : "已标记",
          systemImage: model.markConfirmation == nil ? "flag" : "checkmark")
      }
      .buttonStyle(
        (model.markConfirmation == nil ? V1ButtonStyle.v1Outline : V1ButtonStyle.v1Quiet)
          .height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font)
      )
      .background(
        model.markConfirmation == nil ? Color.clear : Tokens.V1.Color.paper3,
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      )
      .runtimeAccessibilityIdentifier("compact.mark")
      Spacer(minLength: 0)
      carrierButton
      Button(action: model.onReturnToMain) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text("回主窗")
          Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
        }
      }
      .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font))
      .runtimeAccessibilityIdentifier("compact.return-main")
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.leading, Tokens.V1.Space.md)
    .padding(.trailing, Tokens.V1.Space.xs)
    .padding(.vertical, Tokens.V1.Space.xs)
    .padding(.top, Tokens.V1.Space.xs)
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
        .padding(.top, Tokens.V1.Space.xs)
    }
    .runtimeAccessibilityIdentifier("compact.footer")
  }

  @ViewBuilder private var carrierButton: some View {
    switch model.carrier {
    case .dock:
      Button(action: model.onKeepOpen) { Label("保持展开", systemImage: "pin") }
        .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font))
        .help("保持展开（切换为悬浮小窗）")
        .runtimeAccessibilityIdentifier("compact.keep-open")
    case .window:
      Button(action: model.onCollapseToSide) { Label("收起到侧边", systemImage: "sidebar.right") }
        .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font))
        .help("收起到侧边（切换为侧边吸附）")
        .runtimeAccessibilityIdentifier("compact.collapse-to-side")
    }
  }

  /// 麦克风暂停与整场暂停都走警示级 `NoticeShell` 的 compact 档:正文墨色,只有暂停字形是
  /// 警示色,按钮跟在字后(ui-polish E-05;原来是自画的通栏黄底、整行黄字)。
  /// 字样与主窗「麦克风已暂停」提示条同一句。
  private var microphonePausedStrip: some View {
    NoticeShell(
      level: .warn, systemImage: "pause", text: "麦克风已暂停：本侧不再收音，对方/系统声仍在录",
      density: .compact
    ) {
      Button(action: model.onResumeMicrophone) { Label("恢复麦克风", systemImage: "mic") }
        .buttonStyle(
          .v1Outline.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font)
        )
        .fixedSize()
        .accessibilityLabel("恢复麦克风，本侧重新开始收音")
        .runtimeAccessibilityIdentifier("compact.mic-paused.resume")
    }
    .modifier(OverlayNoticeInsets())
    .runtimeAccessibilityIdentifier("compact.mic-paused")
  }

  /// 整场暂停带:与麦克风暂停带同一种画法,只有一行字。
  private func recordingPausedStrip(_ title: String) -> some View {
    NoticeShell(level: .warn, systemImage: "pause", text: title, density: .compact) {
      Button(action: model.onResumeRecording) { Label("继续记录", systemImage: "play.fill") }
        .buttonStyle(
          .v1Outline.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font)
        )
        .fixedSize()
        .disabled(model.isResumingRecording)
        .runtimeAccessibilityIdentifier("compact.recording-paused.resume")
    }
    .modifier(OverlayNoticeInsets())
    .runtimeAccessibilityIdentifier("compact.recording-paused")
  }

  private func receiptStrip(_ text: String) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: "text.bubble").accessibilityHidden(true)
      Text("热键回执")
      Text(text).font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.ink)
    }
    .font(Tokens.V1.Text.meta.font)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.controlLg, alignment: .leading)
    .foregroundStyle(Tokens.V1.Color.ink2)
    .padding(.leading, Tokens.V1.Space.md)
    .padding(.trailing, Self.closeZoneWidth)
    .background(Tokens.V1.Color.paper2)
    .runtimeAccessibilityIdentifier("compact.action-confirmation")
  }
}

/// 卡内提示条的边距:左缘与头行对齐,右边让出关闭区,上下各 `space-2xs`。
private struct OverlayNoticeInsets: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(.leading, Tokens.V1.Space.md)
      .padding(.trailing, CompactOverlayView.closeZoneWidth)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .fixedSize(horizontal: false, vertical: true)
  }
}

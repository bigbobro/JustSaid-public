import SwiftUI

/// 同一条提示在首行可以只剩图标。完整内容仍由原来的 NoticeShell 和它的操作提供。
struct ToolbarNoticeStyle {
  let shortText: String?
  var keepsAction = false
  let showsAction: Bool
  let reveal: @MainActor () -> Void
}

private enum ToolbarNoticeKey: EnvironmentKey {
  static var defaultValue: ToolbarNoticeStyle? { nil }
}

extension EnvironmentValues {
  var toolbarNotice: ToolbarNoticeStyle? {
    get { self[ToolbarNoticeKey.self] }
    set { self[ToolbarNoticeKey.self] = newValue }
  }
}

struct ToolbarNoticeLabel<Trailing: View>: View {
  let style: ToolbarNoticeStyle
  let level: NoticeLevel
  let systemImage: String
  let text: String
  var time: String?
  var reminder = false
  @ViewBuilder var trailing: () -> Trailing

  private var fullText: String {
    if let time { return "\(text)，\(time)" }
    return text
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      if style.showsAction {
        withAction(style.shortText ?? text)
        if style.keepsAction { withAction(nil) }
      }
      trigger(style.shortText ?? text)
      trigger(nil)
    }
  }

  private func withAction(_ label: String?) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      trigger(label)
      trailing().environment(\.v1ControlHeight, Tokens.V1.Size.controlSm)
    }
    .fixedSize()
  }

  private func trigger(_ label: String?) -> some View {
    // 只剩图标时，原来的 28 点点击区向左伸进空白，右边紧邻「+N」。
    let hitInset = label == nil ? Tokens.V1.Size.controlSm - Tokens.V1.Size.statusIcon : 0
    return Button(action: style.reveal) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Image(systemName: systemImage)
          .foregroundStyle(level == .warn ? Tokens.V1.Color.warn : Tokens.V1.Color.call)
          .frame(width: Tokens.V1.Size.statusIcon)
          .offset(y: -Tokens.V1.Size.liveBarInkInset)
          .padding(.leading, hitInset)
        if let label {
          Text(label)
            .fontWeight(reminder ? .semibold : .regular)
            .foregroundStyle(level == .warn ? Tokens.V1.Color.warn : Tokens.V1.Color.ink2)
          if let time {
            Text(time)
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .runtimeAccessibilityIdentifier("banner.mic-paused.elapsed")
          }
        }
      }
      .font(Tokens.V1.Text.meta.font)
      .lineLimit(1)
      .frame(height: Tokens.V1.Size.control)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .help(fullText)
    .accessibilityLabel(fullText)
    .accessibilityHint("查看完整提示")
    .runtimeAccessibilityIdentifier("cockpit.notice.details", probeLabel: fullText)
    .padding(.leading, -max(hitInset, Tokens.V1.Size.liveBarInkInset))
  }
}

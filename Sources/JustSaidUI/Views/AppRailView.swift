import AppKit
import JustSaidCore
import SwiftUI

/// 图标轨词典角标。只表示「值得处理」的条数，0 时不画。
public struct DictionaryHarvestBadge: View {
  public let count: Int

  public init(count: Int) { self.count = count }

  public var body: some View {
    if count > 0 {
      Text(count.formatted())
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.accentInk)
        .padding(.horizontal, Tokens.V1.Space.s2xs)
        .background(Tokens.V1.Color.accent, in: Capsule())
        .allowsHitTesting(false)
        .runtimeAccessibilityIdentifier("app.rail.dictionary.badge.\(count)")
    }
  }
}

public struct AppRailView<SessionControls: View>: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var session: RecordingSession
  let harvestCount: Int
  let onDictionary: () -> Void
  let onSettings: () -> Void
  @ViewBuilder let sessionControls: () -> SessionControls

  public init(
    coordinator: AppCoordinator,
    session: RecordingSession,
    harvestCount: Int,
    onDictionary: @escaping () -> Void,
    onSettings: @escaping () -> Void,
    @ViewBuilder sessionControls: @escaping () -> SessionControls
  ) {
    self.coordinator = coordinator
    self.session = session
    self.harvestCount = harvestCount
    self.onDictionary = onDictionary
    self.onSettings = onSettings
    self.sessionControls = sessionControls
  }

  @Environment(\.workspaceRail) private var layout

  private var hasSession: Bool {
    session.phase == .recording || session.phase == .stopping
  }

  // 主窗最矮 640pt。收起轨里五个会话格纵排，只收紧外围留白，按钮热区不变。
  private var denseRail: Bool { hasSession && !layout.expanded }

  public var body: some View {
    GeometryReader { proxy in
      ScrollView {
        navigationItems
          .frame(maxWidth: .infinity, minHeight: proxy.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .frame(width: layout.width)
    .onChange(of: coordinator.workspaceMode) { _, _ in layout.dismissPreview() }
  }

  private var navigationItems: some View {
    VStack(spacing: Tokens.V1.Space.s2xs) {
      navigation("首页", symbol: "house", selected: coordinator.workspaceMode == .home) {
        coordinator.showHome()
      }
      .runtimeAccessibilityIdentifier("app.rail.home")
      navigation("会议库", symbol: "tray.full", selected: coordinator.workspaceMode == .library) {
        coordinator.openLibrary()
      }
      .runtimeAccessibilityIdentifier("app.rail.library")
      .runtimeAccessibilityIdentifier("cockpit.rail.library")
      navigation("待办", symbol: "checkmark.circle", selected: coordinator.workspaceMode == .todos) {
        coordinator.showTodos()
      }
      .runtimeAccessibilityIdentifier("app.rail.todos")
      if hasSession {
        separator
        sessionControls()
      }
      Spacer(minLength: denseRail ? 0 : Tokens.V1.Space.sm)
      if !denseRail { separator }
      navigation(
        "词典", symbol: "book", selected: coordinator.workspaceMode == .dictionary,
        action: onDictionary
      )
      .overlay(alignment: layout.expanded ? .trailing : .topTrailing) {
        DictionaryHarvestBadge(count: harvestCount)
          .padding(.trailing, layout.expanded ? Tokens.V1.Space.sm : 0)
      }
      .accessibilityLabel("词典，新词候选 \(harvestCount) 个")
      .runtimeAccessibilityIdentifier("app.rail.dictionary")
      navigation(
        "设置", symbol: "gearshape", selected: coordinator.workspaceMode == .settings,
        action: onSettings
      )
      .runtimeAccessibilityIdentifier("app.rail.settings")
      .runtimeAccessibilityIdentifier("cockpit.rail.settings")
    }
    .padding(.bottom, denseRail ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
  }

  private var separator: some View {
    Rectangle()
      .fill(Tokens.V1.Color.rule)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.vertical, denseRail ? Tokens.V1.Space.s2xs : Tokens.V1.Space.xs)
      .accessibilityHidden(true)
  }

  private func navigation(
    _ title: String, symbol: String, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    Button {
      layout.dismissPreview()
      action()
    } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        Image(systemName: symbol)
          .font(.system(size: layout.iconSize))
          .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
          .frame(width: Tokens.V1.Space.lg)
        if layout.expanded {
          Text(title)
            .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
            .foregroundStyle(selected ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2)
            .lineLimit(1)
        }
      }
      .padding(.leading, layout.expanded ? Tokens.V1.Space.xs : 0)
      .frame(
        width: layout.itemWidth, height: layout.itemHeight,
        alignment: layout.expanded ? .leading : .center)
    }
    .buttonStyle(AppRailButtonStyle(selected: selected))
    .help(title)
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier(
      selected ? "app.rail.selected.\(title)" : "app.rail.unselected.\(title)")
  }
}

/// 选中底和指针反馈分层绘制，录音计时、状态点和字形不随按压变淡。
struct AppRailButtonStyle: ButtonStyle {
  let selected: Bool

  func makeBody(configuration: Configuration) -> some View {
    RailLabel(configuration: configuration, selected: selected)
  }

  private struct RailLabel: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var feedback: Color {
      guard isEnabled else { return .clear }
      if configuration.isPressed { return selected ? Tokens.V1.Color.scrim : Tokens.V1.Color.paper3 }
      return hovered && !selected ? Tokens.V1.Color.scrim : .clear
    }

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
      configuration.label
        .foregroundStyle(Tokens.V1.Color.ink2)
        .background {
          shape.fill(selected && isEnabled ? Tokens.V1.Color.paper3 : .clear)
            .overlay {
              shape.fill(feedback)
                .animation(
                  reduceMotion || !isEnabled || configuration.isPressed
                    ? nil : .easeOut(duration: Tokens.V1.Motion.fast),
                  value: feedback)
            }
        }
        .overlay {
          if isEnabled && isFocused && NSApplication.shared.isFullKeyboardAccessEnabled {
            shape.strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
          }
        }
        .opacity(isEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
  }
}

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
  @State private var scroll = ScrollPosition()
  @State private var hasMoreBelow = false

  private var hasSession: Bool {
    session.phase == .recording || session.phase == .stopping
  }

  public var body: some View {
    VStack(spacing: 0) {
      // 轨顶一带归系统窗口按钮，空白处能拖窗口。
      WindowDragArea().frame(height: Tokens.V1.Size.barHeight)
      if layout.expanded { brand }
      // 窗口只有 640 高又在录制时，格子放不下：中段自己滚，轨底三格钉住。
      ScrollView { navigationItems }
        .scrollPosition($scroll)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) {
          $0.contentSize.height - $0.visibleRect.maxY > Tokens.V1.Space.xs
        } action: { _, more in hasMoreBelow = more }
        .overlay(alignment: .bottom) { if hasMoreBelow { moreBelow } }
      footer
    }
    .frame(width: layout.width)
    .onChange(of: coordinator.workspaceMode) { _, _ in layout.dismissPreview() }
  }

  private var brand: some View {
    let side = Tokens.V1.Size.railMark
    return HStack(spacing: Tokens.V1.Space.sm) {
      BrandMark()
        .scaleEffect(side / Tokens.V1.Size.railBrand)
        .frame(width: side, height: side)
      Text("JustSaid").font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize()
    }
    // 标志和下面的图标同一中线。
    .padding(.leading, layout.itemInset + (Tokens.V1.Size.railItem.width - side) / 2)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.railItem.height, alignment: .leading)
    .help("JustSaid  \(ProviderSettingsView.buildLabel)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("JustSaid,版本 \(ProviderSettingsView.buildLabel)")
    .runtimeAccessibilityIdentifier("app.rail.brand")
  }

  private var navigationItems: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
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
    }
    .padding(.leading, layout.itemInset)
    .padding(.vertical, Tokens.V1.Space.s2xs)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// 下面还有格子没露出来。读屏本来就念得到全部格子，不重复念它。
  private var moreBelow: some View {
    Button { scroll.scrollTo(edge: .bottom) } label: {
      Image(systemName: "chevron.down")
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .frame(maxWidth: .infinity, minHeight: Tokens.V1.Space.md)
        .background(Tokens.V1.Color.railTint)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHidden(true)
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      cell(layout.expanded ? "收起侧栏" : "展开侧栏", symbol: "sidebar.left", selected: false, action: layout.toggle)
        .runtimeAccessibilityIdentifier("app.rail.toggle")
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
    .padding(.leading, layout.itemInset)
    .padding(.bottom, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var separator: some View {
    Rectangle()
      .fill(Tokens.V1.Color.rule)
      .frame(width: layout.expanded ? layout.itemWidth : Tokens.V1.Space.xl, height: Tokens.V1.Size.controlRuleWidth)
      .frame(width: layout.itemWidth)
      .padding(.vertical, Tokens.V1.Space.xs)
      .accessibilityHidden(true)
  }

  private func navigation(
    _ title: String, symbol: String, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    cell(title, symbol: symbol, selected: selected) {
      layout.dismissPreview()
      action()
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier(
      selected ? "app.rail.selected.\(title)" : "app.rail.unselected.\(title)")
  }

  /// 一格：图标在收起和展开时同一位置，展开时右边接字。
  private func cell(
    _ title: String, symbol: String, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 0) {
        Image(systemName: symbol)
          .font(.system(size: Tokens.V1.Size.railCompactIcon))
          .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
          .frame(width: Tokens.V1.Size.railItem.width)
        if layout.expanded {
          Text(title)
            .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
            .foregroundStyle(selected ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2)
            .lineLimit(1)
        }
      }
      .frame(width: layout.itemWidth, height: Tokens.V1.Size.railItem.height, alignment: .leading)
    }
    .buttonStyle(AppRailButtonStyle(selected: selected))
    .help(title)
    .accessibilityLabel(title)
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
      return hovered && !selected ? Tokens.V1.Color.rowHover : .clear
    }

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
      configuration.label
        .foregroundStyle(Tokens.V1.Color.ink2)
        .modifier(DisabledInk())
        .background {
          shape.fill(selected && isEnabled ? Tokens.V1.Color.accentSoft : .clear)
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
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
  }
}

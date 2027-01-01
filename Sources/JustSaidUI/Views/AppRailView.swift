import AppKit
import JustSaidCore
import SwiftUI

/// 图标轨「名册」的角标：新词候选。只表示「值得处理」的条数，0 时不画。
public struct DictionaryHarvestBadge: View {
  public let count: Int

  public init(count: Int) { self.count = count }

  public var body: some View {
    if count > 0 {
      V1CountBadge(count: count, onRail: true)
        .allowsHitTesting(false)
        .runtimeAccessibilityIdentifier("app.rail.dictionary.badge.\(count)")
    }
  }
}

/// 侧栏标志。静止和起跳共用同一套轮廓，底线始终留在原地。
struct RailWave: View {
  let quiet: Bool
  private typealias Size = Tokens.V1.Size

  var body: some View {
    Canvas { context, size in
      Self.draw(&context, in: CGRect(origin: .zero, size: size), quiet: quiet)
    }
    .frame(width: Size.railWaveWidth, height: Size.railWavePeak + Size.railWaveGap + Size.railWaveLine)
    .runtimeAccessibilityIdentifier("rail.wave")
  }

  static let profile = [Size.railWaveOuter, Size.railWaveInner, Size.railWavePeak,
                        Size.railWaveInner, Size.railWaveOuter]

  static func draw(_ context: inout GraphicsContext, in rect: CGRect, quiet: Bool,
    pressure: CGFloat = 0, sidePressure: CGFloat = 0, barsOpacity: Double = 1
  ) {
    let width = Size.railWaveStroke
    let step = (rect.width - width) / CGFloat(profile.count - 1)
    let bend = width * pressure
    let line = CGRect(x: rect.minX, y: rect.minY + Size.railWavePeak + Size.railWaveGap,
                      width: rect.width, height: Size.railWaveLine)
    let pigment = GraphicsContext.Shading.color(quiet ? Tokens.V1.Color.wingMuted : Tokens.V1.Color.brandLine)
    if bend > 0 {
      let end = line.height / 2
      let low = line.midY + bend * 4 / 3
      var bow = Path()
      bow.move(to: CGPoint(x: line.minX + end, y: line.midY))
      bow.addCurve(to: CGPoint(x: line.maxX - end, y: line.midY),
        control1: CGPoint(x: line.midX - step, y: low), control2: CGPoint(x: line.midX + step, y: low))
      context.stroke(bow, with: pigment, style: StrokeStyle(lineWidth: line.height, lineCap: .round))
    } else {
      context.fill(Path(roundedRect: line, cornerRadius: line.height / 2), with: pigment)
    }
    guard barsOpacity > 0 else { return }
    var bars = context
    bars.opacity *= barsOpacity
    for (index, height) in profile.enumerated() {
      let offset = CGFloat(index - profile.count / 2)
      let weight = 1 - abs(offset) / 4
      let press = offset == 0 ? pressure : sidePressure
      let h = height * (1 - 0.5 * weight * press)
      let y = rect.minY + (Size.railWavePeak + height) / 2 + weight * (Size.railWaveGap + width) * press
      let x = rect.midX + offset * (step - sidePressure * width / 4)
      let box = CGRect(x: x - width / 2, y: y - h, width: width, height: h)
      let ink = offset == 0 ? Tokens.V1.Color.brandCenterBar : Tokens.V1.Color.brandBar
      bars.fill(Path(roundedRect: box, cornerRadius: width / 2),
                with: .color(quiet ? Tokens.V1.Color.wingMuted : ink))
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

  @Environment(\.launchingMark) private var launching
  @Environment(\.workspaceRail) private var layout
  @State private var scroll = ScrollPosition()
  @State private var hasMoreBelow = false

  private var hasSession: Bool {
    session.phase == .recording || session.phase == .stopping
  }

  // 首页和会中共享同一组纵坐标。额外的录制块仅在录音中暂离会议时出现。
  private var compact: Bool { layout.height < Tokens.V1.Size.railNormalHeight }
  private var loose: Bool { layout.height >= Tokens.V1.Size.railLooseHeight }

  private var navigationHeight: CGFloat {
    let away = hasSession && coordinator.workspaceMode != .cockpit
    return away && layout.height < Tokens.V1.Size.railAwayHeight
      ? Tokens.V1.Size.controlLg : Tokens.V1.Size.railItem.height
  }

  private var itemGap: CGFloat {
    compact ? 0 : loose ? Tokens.V1.Space.xs : Tokens.V1.Space.s2xs
  }

  public var body: some View {
    VStack(spacing: 0) {
      WindowDragArea().frame(height: Tokens.V1.Size.barHeight)
      brand
        .padding(.top, compact ? 0 : loose ? Tokens.V1.Space.sm : Tokens.V1.Space.s2xs)
        .padding(.bottom, compact ? Tokens.V1.Space.md : loose ? Tokens.V1.Space.xl : Tokens.V1.Space.lg)
      // 多出的内容只在中段滚，轨底三格钉住。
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
    .transformAnchorPreference(key: LaunchAnchors.self, value: .bounds) { $0[.wing] = $1 }
    .onChange(of: coordinator.workspaceMode) { _, _ in layout.dismissPreview() }
  }

  private var brand: some View {
    HStack(spacing: 0) {
      RailWave(quiet: hasSession)
        .opacity(launching ? 0 : 1)
        .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.origin: $0] }
        .frame(width: Tokens.V1.Size.railItem.width)
      if layout.expanded {
        Text("JustSaid").font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.wingText)
          .fixedSize()
          .runtimeAccessibilityIdentifier("app.rail.wordmark")
      }
    }
    .padding(.leading, layout.itemInset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .help("JustSaid  \(ProviderSettingsView.buildLabel)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("JustSaid,版本 \(ProviderSettingsView.buildLabel)")
    .runtimeAccessibilityIdentifier("app.rail.brand")
  }

  private var navigationItems: some View {
    VStack(alignment: .leading, spacing: itemGap) {
      navigation("首页", symbol: "house", selected: coordinator.workspaceMode == .home) {
        coordinator.showHome()
      }
      .runtimeAccessibilityIdentifier("app.rail.home")
      navigation("会议库", symbol: "tray.full", selected: coordinator.workspaceMode == .library) {
        coordinator.openLibrary()
      }
      .runtimeAccessibilityIdentifier("app.rail.library")
      .runtimeAccessibilityIdentifier("cockpit.rail.library")
      cell(
        "查找", symbol: "magnifyingglass", selected: false,
        label: "查找会议、原话和待办", highlighted: coordinator.isLocalFindPresented
      ) {
        layout.dismissPreview()
        if coordinator.isLocalFindPresented { coordinator.localFindFocus.dismiss(coordinator) }
        else { coordinator.isLocalFindPresented = true }
      }
      .background {
        if coordinator.isLocalFindPresented {
          LocalFindField.Region { coordinator.localFindFocus.trigger = $0 }
        }
      }
      .runtimeAccessibilityIdentifier("app.rail.find")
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
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// 下面还有格子没露出来。读屏本来就念得到全部格子，不重复念它。
  private var moreBelow: some View {
    Button { scroll.scrollTo(edge: .bottom) } label: {
      Image(systemName: "chevron.down")
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.wingText)
        .frame(maxWidth: .infinity, minHeight: Tokens.V1.Space.md)
        .background(Tokens.V1.Color.wing)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHidden(true)
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: itemGap) {
      cell(layout.expanded ? "收起侧栏" : "展开侧栏", symbol: "sidebar.left", selected: false, action: layout.toggle)
        .runtimeAccessibilityIdentifier("app.rail.toggle")
      navigation(
        "名册", symbol: "rectangle.stack.person.crop", selected: coordinator.workspaceMode == .dictionary,
        action: onDictionary
      )
      .overlay(alignment: layout.expanded ? .trailing : .topTrailing) {
        DictionaryHarvestBadge(count: harvestCount)
          .padding(.trailing, layout.expanded ? Tokens.V1.Space.sm : 0)
      }
      .accessibilityLabel("名册，新词候选 \(harvestCount) 个")
      .runtimeAccessibilityIdentifier("app.rail.dictionary")
      navigation(
        "设置", symbol: "gearshape", selected: coordinator.workspaceMode == .settings,
        action: onSettings
      )
      .runtimeAccessibilityIdentifier("app.rail.settings")
      .runtimeAccessibilityIdentifier("cockpit.rail.settings")
    }
    .padding(.leading, layout.itemInset)
    .padding(.bottom, compact ? Tokens.V1.Space.s2xs : loose ? Tokens.V1.Space.lg : Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var separator: some View {
    Rectangle()
      .fill(Tokens.V1.Color.wingPressed)
      .frame(width: layout.expanded ? layout.itemWidth : Tokens.V1.Space.xl, height: Tokens.V1.Size.controlRuleWidth)
      .frame(width: layout.itemWidth)
      .frame(height: compact ? Tokens.V1.Space.xs : Tokens.V1.Space.lg)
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
    _ title: String, symbol: String, selected: Bool,
    label: String? = nil, highlighted: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 0) {
        Image(systemName: symbol)
          .font(.system(size: Tokens.V1.Size.railCompactIcon))
          .frame(width: Tokens.V1.Size.railItem.width)
        if layout.expanded {
          Text(title)
            .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
            .lineLimit(1)
        }
      }
      .frame(width: layout.itemWidth, height: navigationHeight, alignment: .leading)
    }
    .buttonStyle(AppRailButtonStyle(selected: selected, highlighted: highlighted))
    .help(label ?? title)
    .accessibilityLabel(label ?? title)
  }
}

/// 选中底和指针反馈分层绘制，录音计时、状态点和字形不随按压变淡。
struct AppRailButtonStyle: ButtonStyle {
  let selected: Bool
  var highlighted = false

  func makeBody(configuration: Configuration) -> some View {
    RailLabel(configuration: configuration, selected: selected, highlighted: highlighted)
  }

  private struct RailLabel: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let highlighted: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var feedback: Color {
      guard isEnabled else { return .clear }
      if configuration.isPressed { return selected ? Tokens.V1.Color.scrim : Tokens.V1.Color.wingPressed }
      return (hovered || highlighted) && !selected ? Tokens.V1.Color.wingHover : .clear
    }

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
      configuration.label
        .foregroundStyle(selected && isEnabled ? Tokens.V1.Color.onHot : Tokens.V1.Color.wingText)
        .opacity(isEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
        .background {
          shape.fill(selected && isEnabled ? Tokens.V1.Color.hot : .clear)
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
            shape.strokeBorder(
              selected ? Tokens.V1.Color.onHot : Tokens.V1.Color.hot,
              lineWidth: Tokens.V1.Size.focusWidth)
          }
        }
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
  }
}

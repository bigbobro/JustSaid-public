import SwiftUI

/// 设计语言 v1 的分段控件,对应 `docs/design-system/styles.css` 的 `.seg`。
///
/// 不用系统的 `.pickerStyle(.segmented)`:那个的选中段填系统强调色(本机是蓝),
/// 与 V1 的墨绿不一致,而且设计系统里这个控件本来就不是着色填充——
/// 轨是 paper-3,选中段是一枚 segment-selected 的浮起块加 1 点细边,文字用 ink,
/// 未选中用 ink-2。全部取值自 `Tokens.V1`,不在这里造数值。
public struct V1SegmentedPicker<Value: Hashable>: View {
  public struct Option {
    public let value: Value
    public let title: String
    let systemImage: String?
    /// 跟在字后面的角标数，0 时不画。
    let badge: Int

    public init(_ value: Value, _ title: String, systemImage: String? = nil, badge: Int = 0) {
      self.value = value
      self.title = title
      self.systemImage = systemImage
      self.badge = badge
    }
  }

  @Binding private var selection: Value
  private let options: [Option]
  private let label: String
  /// 等分撑满容器宽度,对应设计系统的 `.seg-fill`。面板里放不下时,
  /// 按内容宽排会把「今天」压成省略号;等分则四格一起变窄,全部可读。
  private let fills: Bool
  /// 只画图标，给放不下字的窄处；选项没有图标时照旧写字。悬停提示和读屏名仍是全名。
  private let iconOnly: Bool
  private let style: Style
  private let segmentHeight: CGFloat
  private let optionIdentifier: (Value) -> String?
  private let optionEnabled: (Value) -> Bool
  private let optionHelp: (Value) -> String?
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered: Value?
  @Namespace private var track

  /// 选中态的画法。`.standard` 是全应用默认(白块加细边)。首页入口卡浮在背景图上,
  /// 用另外两种,底座换成毛玻璃(owner 2026-09-21 参考稿):
  /// `.accentFill` 墨青实底白字(提醒方式),`.accentOutline` 白块加一圈墨青边、墨青字(说话语言)。
  public enum Style { case standard, accentFill, accentOutline }

  public init(
    _ label: String, selection: Binding<Value>, options: [Option], fills: Bool = false,
    iconOnly: Bool = false,
    style: Style = .standard,
    segmentHeight: CGFloat? = nil,
    optionIdentifier: @escaping (Value) -> String? = { _ in nil },
    optionEnabled: @escaping (Value) -> Bool = { _ in true },
    optionHelp: @escaping (Value) -> String? = { _ in nil }
  ) {
    self.label = label
    _selection = selection
    self.options = options
    self.fills = fills
    self.iconOnly = iconOnly
    self.style = style
    self.segmentHeight = segmentHeight ?? Tokens.V1.Size.controlSm
    self.optionIdentifier = optionIdentifier
    self.optionEnabled = optionEnabled
    self.optionHelp = optionHelp
  }

  public var body: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      ForEach(options.indices, id: \.self) { index in
        segment(options[index])
      }
    }
    .background {
      // 轨道和按钮随栏宽一起就位，只有这一个底块追随所选按钮。
      if options.contains(where: { $0.value == selection }) {
        // 首页的实底和描边与字色一起切换，避免白字暂时落在浅底上。
        let slides = style == .standard && isEnabled && !reduceMotion
        let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm, style: .continuous)
        shape.fill(selectedFill)
          .overlay(shape.strokeBorder(selectedEdge, lineWidth: selectedEdgeWidth))
          .matchedGeometryEffect(id: selection, in: track, isSource: false)
          .animation(slides ? .easeOut(duration: Tokens.V1.Motion.fast) : nil, value: selection)
          .allowsHitTesting(false)
      }
    }
    .padding(Tokens.V1.Space.s2xs)
    .modifier(TrackSurface(glass: style != .standard))
    // 侧栏开合时让底块相对轨道滑动，避免从旧窗口坐标跨过相邻按钮。
    .geometryGroup()
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
  }

  private func segment(_ option: Option) -> some View {
    let selected = option.value == selection
    return Button {
      selection = option.value
    } label: {
      // 每一格都按加粗后的字宽占位,看得见的字叠在上面:选中只换字重和颜色,不改布局。
      // 原来直接给字换字重,选中比不选宽 1 点,整组跟着变宽,首页左边的
      // 「语言」标签一起挪(owner 2026-10-03,build 1169)。
      segmentLabel(option)
        .font(.system(size: textSize, weight: .semibold))
        .lineLimit(1)
        .hidden()
        .accessibilityHidden(true)
        .overlay {
          segmentLabel(option)
            .font(
              .system(
                size: textSize,
                weight: selected && isEnabled ? .semibold : .medium)
            )
            .foregroundStyle(ink(selected: selected, enabled: optionEnabled(option.value)))
            .lineLimit(1)
        }
        .padding(.horizontal, fills ? Tokens.V1.Space.s2xs : Tokens.V1.Space.sm)
        .frame(maxWidth: fills ? .infinity : nil)
        .frame(height: segmentHeight)
        .matchedGeometryEffect(id: option.value, in: track)
        .background {
          if !selected, isEnabled, optionEnabled(option.value) {
            let hovering = hovered == option.value
            RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm, style: .continuous)
              .fill(Tokens.V1.Color.paper2)
              .opacity(hovering ? 1 : 0)
              .animation(
                reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: hovering)
          }
        }
        .contentShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm, style: .continuous))
    }
    .buttonStyle(SegmentButtonStyle())
    // 标签里有一份隐藏的占位字和一份看得见的字,无障碍名直接写死成选项名,只读一次。
    .accessibilityLabel(option.title)
    .disabled(!optionEnabled(option.value))
    .onHover { inside in
      if inside {
        hovered = option.value
      } else if hovered == option.value {
        hovered = nil
      }
    }
    .modifier(SegmentHelp(text: optionHelp(option.value) ?? (iconOnly ? option.title : nil)))
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .modifier(SegmentRuntimeIdentifier(identifier: optionIdentifier(option.value)))
  }

  @ViewBuilder
  private func segmentLabel(_ option: Option) -> some View {
    if let symbol = option.systemImage {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Image(systemName: symbol)
        if !iconOnly { Text(option.title) }
      }
    } else if option.badge > 0 {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(option.title)
        V1CountBadge(count: option.badge)
      }
    } else {
      Text(option.title)
    }
  }

  private var textSize: CGFloat {
    segmentHeight > Tokens.V1.Size.control - Tokens.V1.Space.s2xs
      ? Tokens.V1.Text.label.size : Tokens.V1.Text.meta.size
  }

  /// 整组置灰，或单独一格不能选。
  private func ink(selected: Bool, enabled: Bool) -> Color {
    guard isEnabled, enabled else { return Tokens.V1.Color.disabledInk }
    return selected ? selectedInk : Tokens.V1.Color.ink2
  }

  private var selectedInk: Color {
    switch style {
    case .standard: return Tokens.V1.Color.ink
    case .accentFill: return Tokens.V1.Color.accentInk
    case .accentOutline: return Tokens.V1.Color.accent
    }
  }

  /// 标准样式用 `segment-selected`：深色下比 paper-3 轨道亮一档，看得出哪格选中（ui-polish D-08）。
  private var selectedFill: Color {
    // 整组置灰时选中格只留一点浅底，不描边、不加重。
    guard isEnabled else { return Tokens.V1.Color.segmentSelectedDisabled }
    switch style {
    case .standard: return Tokens.V1.Color.segmentSelected
    case .accentFill: return Tokens.V1.Color.accent
    case .accentOutline: return Tokens.V1.Color.raised
    }
  }

  private var selectedEdge: Color {
    guard isEnabled else { return .clear }
    switch style {
    case .standard: return Tokens.V1.Color.rule
    case .accentFill: return .clear
    case .accentOutline: return Tokens.V1.Color.accent
    }
  }

  private var selectedEdgeWidth: CGFloat {
    style == .accentOutline ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth
  }
}

/// 系统的 `.plain` 在置灰时自己再淡一次，和这里的颜色叠起来就读不清了。
struct SegmentButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? Tokens.V1.Feedback.pressedOpacity : 1)
  }
}

/// 分段的底座:默认 paper-3 实底;首页入口卡上用毛玻璃,透出背景图。
private struct SegmentRuntimeIdentifier: ViewModifier {
  let identifier: String?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let identifier {
      content.runtimeAccessibilityIdentifier(identifier)
    } else {
      content
    }
  }
}

private struct SegmentHelp: ViewModifier {
  let text: String?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let text, !text.isEmpty {
      content.help(text)
    } else {
      content
    }
  }
}

private struct TrackSurface: ViewModifier {
  let glass: Bool

  func body(content: Content) -> some View {
    if glass {
      content.v1Glass(cornerRadius: Tokens.V1.Radius.lg)
    } else {
      content.background(
        Tokens.V1.Color.paper3, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg, style: .continuous))
    }
  }
}

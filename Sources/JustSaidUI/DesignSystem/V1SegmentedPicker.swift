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

    public init(_ value: Value, _ title: String, systemImage: String? = nil) {
      self.value = value
      self.title = title
      self.systemImage = systemImage
    }
  }

  @Binding private var selection: Value
  private let options: [Option]
  private let label: String
  /// 等分撑满容器宽度,对应设计系统的 `.seg-fill`。面板里放不下时,
  /// 按内容宽排会把「今天」压成省略号;等分则四格一起变窄,全部可读。
  private let fills: Bool
  private let style: Style
  private let segmentHeight: CGFloat
  private let optionIdentifier: (Value) -> String?
  private let optionEnabled: (Value) -> Bool
  private let optionHelp: (Value) -> String?
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered: Value?

  /// 选中态的画法。`.standard` 是全应用默认(白块加细边)。首页入口卡浮在背景图上,
  /// 用另外两种,底座换成毛玻璃(owner 2026-09-21 参考稿):
  /// `.accentFill` 墨青实底白字(提醒方式),`.accentOutline` 白块加一圈墨青边、墨青字(说话语言)。
  public enum Style { case standard, accentFill, accentOutline }

  public init(
    _ label: String, selection: Binding<Value>, options: [Option], fills: Bool = false,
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
    self.style = style
    self.segmentHeight = segmentHeight ?? (Tokens.V1.Size.control - Tokens.V1.Space.s2xs)
    self.optionIdentifier = optionIdentifier
    self.optionEnabled = optionEnabled
    self.optionHelp = optionHelp
  }

  public var body: some View {
    HStack(spacing: Tokens.V1.Space.s3xs) {
      ForEach(options.indices, id: \.self) { index in
        segment(options[index])
      }
    }
    .padding(Tokens.V1.Space.s3xs)
    .modifier(TrackSurface(glass: style != .standard))
    .opacity(isEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
  }

  private func segment(_ option: Option) -> some View {
    let selected = option.value == selection
    return Button {
      selection = option.value
    } label: {
      // 每一格都按加粗后的字宽占位,看得见的字叠在上面:选中只换字重和颜色,不改布局。
      // 原来直接给字换字重,选中「Auto」比不选宽 1 点,整组跟着变宽,首页左边的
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
                weight: selected ? .semibold : .medium)
            )
            .foregroundStyle(selected ? selectedInk : Tokens.V1.Color.ink2)
            .lineLimit(1)
        }
        .padding(.horizontal, fills ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
        .frame(maxWidth: fills ? .infinity : nil)
        .frame(height: segmentHeight)
        .background {
          if selected {
            RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm, style: .continuous)
              .fill(selectedFill)
              .overlay(
                RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm, style: .continuous)
                  .strokeBorder(selectedEdge, lineWidth: selectedEdgeWidth)
              )
          } else if isEnabled, optionEnabled(option.value) {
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
    .buttonStyle(.plain)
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
    .modifier(SegmentHelp(text: optionHelp(option.value)))
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .modifier(SegmentRuntimeIdentifier(identifier: optionIdentifier(option.value)))
  }

  @ViewBuilder
  private func segmentLabel(_ option: Option) -> some View {
    if let symbol = option.systemImage {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Image(systemName: symbol)
        Text(option.title)
      }
    } else {
      Text(option.title)
    }
  }

  private var textSize: CGFloat {
    segmentHeight > Tokens.V1.Size.control - Tokens.V1.Space.s2xs
      ? Tokens.V1.Text.label.size : Tokens.V1.Text.meta.size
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
    switch style {
    case .standard: return Tokens.V1.Color.segmentSelected
    case .accentFill: return Tokens.V1.Color.accent
    case .accentOutline: return Tokens.V1.Color.raised
    }
  }

  private var selectedEdge: Color {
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
      content.v1Glass(cornerRadius: Tokens.V1.Radius.md)
    } else {
      content.background(
        Tokens.V1.Color.paper3, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md, style: .continuous))
    }
  }
}

import AppKit
import SwiftUI

/// Visual hierarchies sharing the same native Button interaction and focus behavior.
public struct V1ButtonStyle: ButtonStyle {
  fileprivate enum Kind: String { case primary, soft, outline, quiet, icon, destructiveText, busy }
  fileprivate let kind: Kind
  /// nil 时取所在容器的 `v1ControlHeight`。
  fileprivate var controlHeight: CGFloat?
  fileprivate var labelFont: Font = Tokens.V1.Text.label.font
  fileprivate var tint: Color?

  public func makeBody(configuration: Configuration) -> some View {
    StyledBody(
      configuration: configuration, kind: kind, explicitHeight: controlHeight, labelFont: labelFont,
      tint: tint)
  }

  func height(_ height: CGFloat) -> Self {
    var style = self
    style.controlHeight = height
    return style
  }

  /// 标签字号。首页那一对大按钮用 type-hero,其余按钮保持 type-label。
  func labelFont(_ font: Font) -> Self {
    var style = self
    style.labelFont = font
    return style
  }

  /// 放在有底色的条上时，字形跟着条的字色走。
  func tint(_ color: Color) -> Self {
    var style = self
    style.tint = color
    return style
  }

  private struct StyledBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: Kind
    let explicitHeight: CGFloat?
    let labelFont: Font
    let tint: Color?
    @Environment(\.v1ControlHeight) private var containerHeight
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var controlHeight: CGFloat { explicitHeight ?? containerHeight }

    private var foreground: Color {
      if let tint { return tint }
      switch kind {
      case .primary: return isEntry ? Tokens.V1.Color.onStart : Tokens.V1.Color.onPrimary
      case .soft: return Tokens.V1.Color.accent
      case .destructiveText: return Tokens.V1.Color.danger
      default: return Tokens.V1.Color.ink2
      }
    }

    private var isEntry: Bool { isSolid && controlHeight >= Tokens.V1.Size.homeEntryTightHeight }
    private var cornerRadius: CGFloat { isEntry ? controlHeight / 2 : Tokens.V1.Radius.sm }
    private var isSolid: Bool { kind == .primary }

    private var background: Color {
      switch kind {
      case .primary:
        guard isEnabled else { return Tokens.V1.Color.disabledFill }
        return isEntry ? Tokens.V1.Color.start : Tokens.V1.Color.primary
      case .soft: return Tokens.V1.Color.accentSoft
      case .outline: return Tokens.V1.Color.raised
      case .busy: return Tokens.V1.Color.paper3
      default: return .clear
      }
    }

    private var feedback: Color {
      guard isEnabled else { return .clear }
      if configuration.isPressed {
        guard isSolid else { return Tokens.V1.Color.rowPressed }
        return isEntry ? Tokens.V1.Color.startPressed : Tokens.V1.Color.primaryPressed
      }
      guard isHovering else { return .clear }
      guard isSolid else { return Tokens.V1.Color.scrim }
      return isEntry ? Tokens.V1.Color.startHover : Tokens.V1.Color.primaryHover
    }

    var body: some View {
      configuration.label
        .font(labelFont)
        .lineLimit(1)
        .foregroundStyle(kind == .busy ? AnyShapeStyle(foreground) : AnyShapeStyle(.control(foreground)))
        .padding(.horizontal, kind == .icon ? 0 : Tokens.V1.Space.sm)
        .frame(width: kind == .icon ? Tokens.V1.Size.control : nil, height: controlHeight)
        .background {
          RoundedRectangle(cornerRadius: cornerRadius)
            .fill(background)
            .overlay {
              RoundedRectangle(cornerRadius: cornerRadius)
                .fill(feedback)
                .animation(
                  reduceMotion || !isEnabled || configuration.isPressed
                    ? nil : .easeOut(duration: Tokens.V1.Motion.fast),
                  value: feedback)
            }
        }
        .overlay {
          // 键盘导航关闭时 isFocused 可能来自整组控件的祖先，不能一起画焦点。
          let focused = isEnabled && isFocused && NSApplication.shared.isFullKeyboardAccessEnabled
          if kind == .outline || focused {
            let focusColor = isSolid ? foreground : Tokens.V1.Color.focus
            RoundedRectangle(cornerRadius: cornerRadius)
              .inset(by: isSolid ? Tokens.V1.Size.controlRuleWidth : 0)
              .strokeBorder(
                focused ? focusColor : isEnabled ? Tokens.V1.Color.controlRule : Tokens.V1.Color.rule,
                lineWidth: focused ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth)
          }
        }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
        .onHover { isHovering = $0 }
        .runtimeAccessibilityIdentifier("v1.button.\(kind.rawValue)")
        // 提示条里折到下一行的安静按钮，字和上面的正文对齐，内距伸到左边去。
        .alignmentGuide(.noticeText) { kind == .quiet ? Tokens.V1.Space.sm : $0[.leading] }
    }
  }
}

extension ButtonStyle where Self == V1ButtonStyle {
  public static var v1Primary: V1ButtonStyle { V1ButtonStyle(kind: .primary) }
  public static var v1Soft: V1ButtonStyle { V1ButtonStyle(kind: .soft) }
  public static var v1Outline: V1ButtonStyle { V1ButtonStyle(kind: .outline) }
  public static var v1Quiet: V1ButtonStyle { V1ButtonStyle(kind: .quiet) }
  public static var v1Icon: V1ButtonStyle { V1ButtonStyle(kind: .icon) }
  public static var v1DestructiveText: V1ButtonStyle { V1ButtonStyle(kind: .destructiveText) }
  /// 「正在启动…」「正在保存…」：点不了，但说的是现在在做什么，不是置灰。灰底，字照常。
  public static var v1Busy: V1ButtonStyle { V1ButtonStyle(kind: .busy) }
}

/// 控件里的字色：能点时用给的颜色，点不了时一律 `Color.disabledInk`。按钮标签里自己上色的都用它，
/// 写死颜色的字置灰时不会变。
struct ControlInk: ShapeStyle {
  let enabled: Color

  func resolve(in environment: EnvironmentValues) -> Color {
    environment.isEnabled ? enabled : Tokens.V1.Color.disabledInk
  }
}

extension ShapeStyle where Self == ControlInk {
  static func control(_ enabled: Color) -> ControlInk { ControlInk(enabled: enabled) }
}

/// 沿用外面给的字色，点不了时换成 `Color.disabledInk`。
struct DisabledInk: ViewModifier {
  @Environment(\.isEnabled) private var isEnabled

  // 能点时不能写 `.foregroundStyle(.foreground)`：它会把外面给的墨青换回系统默认的黑。
  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled { content } else { content.foregroundStyle(Tokens.V1.Color.disabledInk) }
  }
}

/// 只有字或字形、没有底和框的按钮。系统的 `.plain` 置灰时自己淡一次，和全站的置灰不是一个灰。
struct V1PlainButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .modifier(DisabledInk())
      .opacity(configuration.isPressed ? Tokens.V1.Feedback.pressedOpacity : 1)
  }
}

private struct V1ControlHeightKey: EnvironmentKey {
  static let defaultValue = Tokens.V1.Size.control
}

extension EnvironmentValues {
  /// 按钮没有自己指定高度时用的高。提示条把它设成 28，条里的按钮不用逐颗写。
  var v1ControlHeight: CGFloat {
    get { self[V1ControlHeightKey.self] }
    set { self[V1ControlHeightKey.self] = newValue }
  }
}

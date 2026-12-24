import SwiftUI

/// 左侧辅助栏的面：贴边平底，右缘一条细线，不画圆角框。
struct V1SecondaryPanelSurface: ViewModifier {
  func body(content: Content) -> some View {
    content.frame(width: Tokens.V1.Size.panelWidth)
      .surfaceBackground(Tokens.V1.Color.panel)
      .overlay(alignment: .trailing) {
        Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
      }
  }
}

/// 左侧辅助栏的标题行：和窗口顶带同高，右端放收起开关（`sidebar.left`）。空白处能拖窗口。
struct V1SecondaryPanelHeader<Accessory: View>: View {
  let title: String
  var titleIdentifier = "secondary-panel.heading"
  @ViewBuilder var accessory: () -> Accessory
  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text(title).font(Tokens.V1.Text.title.font).foregroundStyle(Tokens.V1.Color.ink)
        .allowsHitTesting(false)
        .runtimeAccessibilityIdentifier(titleIdentifier)
      Spacer()
      accessory()
    }
    .padding(.horizontal, Tokens.V1.Space.xs)
    .frame(height: Tokens.V1.Size.barHeight)
    .background { WindowDragArea() }
  }
}

struct V1SecondaryPanelRowSurface: ViewModifier {
  var selected: Bool
  @Environment(\.isEnabled) private var enabled
  @State private var hovering = false
  /// 栏底和 `row-hover` 只差一两级，浅色下看不出，栏里的行改用 `scrim`。
  static let hoverFill = Tokens.V1.Color.scrim
  func body(content: Content) -> some View {
    content
      .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
      .background(
        selected
          ? Tokens.V1.Color.accentSoft : (hovering && enabled ? Self.hoverFill : .clear),
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      )
      .onHover { hovering = $0 }
  }
}

struct V1SecondaryPanelRowStyle: ButtonStyle {
  var selected: Bool
  /// 一行里还有别的按钮、整行的底由外面画时传 false，悬停底才不会叠两层。
  var drawsSurface = true
  func makeBody(configuration: Configuration) -> some View {
    let label = configuration.label
      .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .frame(height: Tokens.V1.Size.control, alignment: .leading)
      .contentShape(Rectangle())
    if drawsSurface { label.modifier(V1SecondaryPanelRowSurface(selected: selected)) } else { label }
  }
}

import SwiftUI

/// 首页、会议库、待办与词典沿用各自的查询与焦点，只共享搜索框表面。标准宽也是最大宽，这一行放不下时往下缩；
/// 缩到多窄由所在的页给下限。
struct WorkspaceSearchField: ViewModifier {
  let focused: Bool

  func body(content: Content) -> some View {
    content
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(maxWidth: Tokens.V1.Size.searchFieldWidth)
      .frame(height: Tokens.V1.Size.controlLg)
      .background(Tokens.V1.Color.raised, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      .overlay {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .strokeBorder(
            focused ? Tokens.V1.Color.focus : Tokens.V1.Color.controlRule,
            lineWidth: focused ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth)
          .allowsHitTesting(false)
      }
  }
}

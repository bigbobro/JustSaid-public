import SwiftUI

/// 顶栏在固定高度内完成布局和底部分隔，切页时保持同一条基线。
public struct WorkspaceTopBar<Trailing: View>: View {
  let title: String
  /// 页名右边那句小字:首页的日期、会议库的「N 场」。没有就不画。
  var detail: String?
  @ViewBuilder var trailing: () -> Trailing

  public init(
    _ title: String,
    detail: String? = nil,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.title = title
    self.detail = detail
    self.trailing = trailing
  }

  public var body: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text(title)
        .font(Tokens.V1.Text.barTitle.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize()
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize()
      }
      Spacer(minLength: Tokens.V1.Space.sm)
      trailing()
    }
    .reservingRailToggle()
    .padding(.leading, Tokens.V1.Space.lg)
    .padding(.trailing, Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Size.barHeight)
    .background(Tokens.V1.Color.paper)
    // 线画在栏内底边:跟着栏的背景与横向范围走,三页才对得齐。
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Tokens.V1.Color.rule)
        .frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }
}

extension WorkspaceTopBar where Trailing == EmptyView {
  public init(_ title: String, detail: String? = nil) {
    self.init(title, detail: detail, trailing: { EmptyView() })
  }
}

/// 首页、会议库与待办沿用各自的查询与焦点，只共享搜索框表面。
struct WorkspaceSearchField: ViewModifier {
  let focused: Bool

  func body(content: Content) -> some View {
    content
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(width: Tokens.V1.Size.searchFieldWidth, height: Tokens.V1.Size.control)
      .background(Tokens.V1.Color.panel, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
      .overlay {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
          .strokeBorder(
            focused ? Tokens.V1.Color.focus : Tokens.V1.Color.rule,
            lineWidth: focused ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth)
          .allowsHitTesting(false)
      }
  }
}

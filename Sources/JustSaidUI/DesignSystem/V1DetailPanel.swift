import SwiftUI

/// 右侧栏外壳：贴边通高的平底，左缘一条细线。标题行钉住，和工作区首行同高；内容自己滚，
/// 左右内距也由内容给（`space-md`）。
struct V1DetailPanel<Accessory: View, Content: View>: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  let title: String
  /// 标题后的条数，如「行动清单 20」。
  var count: Int?
  /// 数的是等用户处理的才用 `color-warn`，如「发言人核对 9」。
  var countNeedsAction = false
  /// 标题行下多一行灰字，如处理待办候选时的「未处理 18 · 已加入 1 · 已忽略 1」。
  var subheader: String?
  var width: CGFloat = Tokens.V1.Size.detailPanelWidth
  /// nil 时不画收起开关（处理面、表单用自己的「完成」「取消」退出）。
  var onCollapse: (() -> Void)?
  /// 收起开关的标识。
  var collapseIdentifier = "detail-panel.collapse"
  /// 标题行右端、收起开关左边的动作。
  @ViewBuilder var accessory: () -> Accessory
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      content()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(width: width)
    .surfaceBackground(Tokens.V1.Color.panel)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(title)
          .font(Tokens.V1.Text.title.font).foregroundStyle(Tokens.V1.Color.ink)
          .lineLimit(1)
          .allowsHitTesting(false)
          .accessibilityAddTraits(.isHeader)
        if let count {
          if countNeedsAction {
            Text("\(count)")
              .font(Tokens.V1.Text.meta.font.monospacedDigit())
              .foregroundStyle(Tokens.V1.Color.warn)
              .fixedSize()
              .allowsHitTesting(false)
          } else {
            V1CountText(count)
          }
        }
        Spacer(minLength: Tokens.V1.Space.xs)
        accessory()
        if let onCollapse {
          Button(action: onCollapse) { Image(systemName: "sidebar.right") }
            .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
            .help("收起\(title)")
            .accessibilityLabel("收起\(title)")
            .runtimeAccessibilityIdentifier(collapseIdentifier)
        }
      }
      .frame(height: topHeight)
      if let subheader {
        // 副标题贴在工作区首行下方，分隔线随两行总高度移动。
        Text(subheader)
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
          .lineLimit(1)
          .frame(height: Tokens.V1.Space.lg + Tokens.V1.Space.s2xs, alignment: .top)
      }
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background { WindowDragArea() }
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }
}

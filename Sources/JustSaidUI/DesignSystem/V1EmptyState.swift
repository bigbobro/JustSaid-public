import SwiftUI

/// 「这里还没有东西」的唯一写法（设计系统 README「空态」，ui-polish E-09）。
///
/// 两档：
/// - 主区：一整页或一整栏没内容。居中，`heading` 标题加一句 `body` `ink3` 说明，
///   最多一颗描边按钮（顶栏已有同一个动作时调用方不传），不放插图。
/// - 栏内：栏里或卡里没内容。一行 `meta` `ink3`，左对齐，没有标题。
///
/// 空态是界面外框，字号固定，不跟「字号」设置（`TextScale` 只管转写和纪要正文）缩放。
/// 外边距和无障碍标识由调用方按所在容器给。
struct V1EmptyState: View {
  struct Action {
    let title: String
    var accessibilityIdentifier: String?
    let perform: () -> Void

    init(_ title: String, accessibilityIdentifier: String? = nil, perform: @escaping () -> Void) {
      self.title = title
      self.accessibilityIdentifier = accessibilityIdentifier
      self.perform = perform
    }
  }

  private enum Tier {
    case main(title: String, message: String?, action: Action?)
    case inline(String)
  }

  private let tier: Tier

  /// 主区档。
  init(title: String, message: String? = nil, action: Action? = nil) {
    tier = .main(title: title, message: message, action: action)
  }

  /// 栏内档：一行说明，没有标题和按钮。
  init(inline line: String) {
    tier = .inline(line)
  }

  var body: some View {
    switch tier {
    case .main(let title, let message, let action):
      VStack(spacing: Tokens.V1.Space.xs) {
        Text(title)
          .font(Tokens.V1.Text.heading.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        if let message {
          Text(message)
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        if let action {
          actionButton(action).padding(.top, Tokens.V1.Space.xs)
        }
      }
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: Tokens.V1.Size.readingMeasure)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .inline(let line):
      Text(line)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder private func actionButton(_ action: Action) -> some View {
    let button = Button(action.title, action: action.perform).buttonStyle(.v1Outline)
    if let identifier = action.accessibilityIdentifier {
      button.runtimeAccessibilityIdentifier(identifier)
    } else {
      button
    }
  }
}

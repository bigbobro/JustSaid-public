import SwiftUI

/// 只给用户触发的展开动作添加动画。自动折叠、恢复阅读位置时，仍直接使用原来的状态。
@MainActor
enum V1Disclosure {
  static func chevron(isExpanded: Bool) -> some View {
    Image(systemName: "chevron.right")
      .font(Tokens.V1.Text.micro.font)
      .rotationEffect(.degrees(isExpanded ? 90 : 0))
      .accessibilityHidden(true)
  }

  static func change(expanding: Bool, reduceMotion: Bool, _ action: () -> Void) {
    let duration = Tokens.V1.Motion.base
    let animation: Animation = expanding ? .easeOut(duration: duration) : .easeIn(duration: duration)
    withAnimation(reduceMotion ? nil : animation, action)
  }

  static var transition: AnyTransition {
    .modifier(active: Reveal(fraction: 0), identity: Reveal(fraction: 1))
  }

  private struct Reveal: ViewModifier {
    let fraction: CGFloat

    func body(content: Content) -> some View {
      // 只移动遮罩下沿。正文与图表始终原尺寸排版。
      content.mask { Rectangle().scaleEffect(x: 1, y: fraction, anchor: .top) }
    }
  }
}

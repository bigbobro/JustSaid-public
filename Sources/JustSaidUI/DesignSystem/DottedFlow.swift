import SwiftUI

/// 从左到右排「甲 · 乙 · 丙」，单数位是内容，双数位是点；放不下就换行，换行处的点不画。
struct DottedFlow<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    DottedFlowLayout { content }
      // 不要的点放在左缘外面一点，在这里遮掉；四周留出焦点框的位置。
      .mask { Rectangle().padding(-DottedFlowLayout.maskOutset) }
  }
}

private struct DottedFlowLayout: Layout {
  static let maskOutset = Tokens.V1.Space.s2xs

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let frames = frames(width: width, subviews: subviews).compactMap(\.self)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
      // 布局里每一件都得放，不要的点放到遮罩外面，高度和第一行齐。放得很高的话，外层按第一行基线对齐时会认它，整行被推出画面。
      let origin = frame.map { CGPoint(x: bounds.minX + $0.minX, y: bounds.minY + $0.minY) }
      subview.place(
        at: origin ?? CGPoint(x: bounds.minX - 2 * Self.maskOutset, y: bounds.minY),
        anchor: frame == nil ? .topTrailing : .topLeading,
        proposal: frame.map { ProposedViewSize($0.size) } ?? .unspecified)
    }
  }

  /// 每一件的位置；换行处的点是 nil。
  private func frames(width: CGFloat, subviews: Subviews) -> [CGRect?] {
    var frames: [CGRect?] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    for index in stride(from: 0, to: subviews.count, by: 2) {
      let ideal = subviews[index].sizeThatFits(.unspecified)
      let size =
        ideal.width > width ? subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
      if index > 0 {
        let dot = subviews[index - 1].sizeThatFits(.unspecified)
        let next = x + 2 * Tokens.V1.Space.s2xs + dot.width
        if next + size.width > width {
          frames.append(nil)
          y += rowHeight + Tokens.V1.Space.s3xs
          x = 0
          rowHeight = 0
        } else {
          frames.append(CGRect(origin: CGPoint(x: x + Tokens.V1.Space.s2xs, y: y), size: dot))
          x = next
        }
      }
      frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      x += size.width
      rowHeight = max(rowHeight, size.height)
    }
    return frames
  }
}

import SwiftUI

/// 起会区依可用宽度决定是否换行。录音风险提示优先占用高度。
struct HomeLayout: Equatable {
  private typealias Size = Tokens.V1.Size
  private typealias Space = Tokens.V1.Space
  let compact: Bool
  let inlineTags: Bool
  private let height: CGFloat

  init(size: CGSize, hasNotice: Bool) {
    let notice = Size.noticeMinHeight + Tokens.V1.HomeRhythm.blockGap.short
    height = size.height - (hasNotice ? notice : 0)
    compact = size.width < Size.homeWideLayout
    inlineTags = size.width >= Size.homeTagsInline
  }

  var short: Bool { height <= Size.shortWindowHeight }
  var inset: CGFloat { compact ? Space.lg : Size.cardPadX }
  var columnGap: CGFloat { compact ? Space.lg : Space.s2xl }
  var actionWidth: CGFloat { compact ? Size.homeEntryTightWidth : Size.homeEntryWidth }
  var timeWidth: CGFloat { compact ? Size.homeColTimeTight : Size.homeColTime }
  var pagePadY: CGFloat { Tokens.V1.HomeRhythm.pagePadY.value(at: height) }
  var cardPadY: CGFloat { Tokens.V1.HomeRhythm.cardPadY.value(at: height) }
  var cardGap: CGFloat { Tokens.V1.HomeRhythm.cardGap.value(at: height) }
  var blockGap: CGFloat { Tokens.V1.HomeRhythm.blockGap.value(at: height) }
  var listGap: CGFloat { Tokens.V1.HomeRhythm.listGap.value(at: height) }
  var rowHeight: CGFloat { Tokens.V1.HomeRhythm.row.value(at: height) }
}

/// 会名、设备和主操作只各创建一次。窄窗让设备一行跨过操作列，调整窗口不打断输入。
struct HomeEntryLayout: Layout {
  let layout: HomeLayout

  private func frames(width: CGFloat, children: Subviews) -> [CGRect] {
    let formWidth = max(0, width - layout.columnGap - layout.actionWidth)
    let widths = [formWidth, layout.compact ? width : formWidth, layout.actionWidth]
    var frames = zip(children, widths).map { child, width in
      let height = child.sizeThatFits(.init(width: width, height: nil)).height
      return CGRect(x: 0, y: 0, width: width, height: height)
    }
    let firstHeight = layout.compact ? max(frames[0].height, frames[2].height) : frames[0].height
    frames[1].origin.y = firstHeight + layout.cardGap
    frames[2].origin.x = width - layout.actionWidth
    let available = layout.compact ? firstHeight : frames[1].maxY
    frames[2].origin.y = max(0, (available - frames[2].height) / 2)
    return frames
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? Tokens.V1.Size.homeWideLayout
    let height = frames(width: width, children: subviews).map(\.maxY).max() ?? 0
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (child, rect) in zip(subviews, frames(width: bounds.width, children: subviews)) {
      child.place(
        at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
        anchor: .topLeading, proposal: ProposedViewSize(rect.size))
    }
  }
}

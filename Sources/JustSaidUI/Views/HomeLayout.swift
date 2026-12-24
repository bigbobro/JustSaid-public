import Foundation

/// 首页的尺寸只由两件事决定：窗口可用高度定纵向间距，起会卡左边的宽定排两层还是三层。
struct HomeLayout: Equatable {
  /// 有提示条时可用高度减去这么多：最矮的一条加它和卡片之间的 20。
  private static let noticeHeight = Tokens.V1.Size.noticeMinHeight + Tokens.V1.HomeRhythm.blockGap.short

  /// 起会卡左边（会名和设置）能用的宽。
  let formWidth: CGFloat
  private let height: CGFloat

  init(size: CGSize, hasNotice: Bool) {
    height = size.height - (hasNotice ? Self.noticeHeight : 0)
    formWidth = max(
      0,
      size.width - 2 * Tokens.V1.Size.pagePad - 2 * Tokens.V1.Size.cardPadX
        - Tokens.V1.Space.xl - Tokens.V1.Size.homeEntryWidth)
  }

  /// 语言和点名提醒接得到三格右边时排成两层。提醒按打开时的宽算，开关它不会让版面跳。
  var isWide: Bool {
    let fields = Tokens.V1.Size.homeFieldsMinWidth + 2 * Tokens.V1.Space.sm
    return formWidth >= fields + Tokens.V1.Size.cardPadX + Tokens.V1.Size.homeOptionsWidth
  }

  /// 客户、项目、麦克风每格的宽：平分，最宽 320。
  var fieldWidth: CGFloat {
    let row = isWide ? formWidth - Tokens.V1.Size.cardPadX - Tokens.V1.Size.homeOptionsWidth : formWidth
    return min(Tokens.V1.Size.homeSettingMaxWidth, max(0, row - 2 * Tokens.V1.Space.sm) / 3)
  }

  var pagePadY: CGFloat { Tokens.V1.HomeRhythm.pagePadY.value(at: height) }
  var cardPadY: CGFloat { Tokens.V1.HomeRhythm.cardPadY.value(at: height) }
  var cardGap: CGFloat { Tokens.V1.HomeRhythm.cardGap.value(at: height) }
  var blockGap: CGFloat { Tokens.V1.HomeRhythm.blockGap.value(at: height) }
  var listGap: CGFloat { Tokens.V1.HomeRhythm.listGap.value(at: height) }
  var dayPadTop: CGFloat {
    (isWide ? Tokens.V1.HomeRhythm.dayPadTopWide : Tokens.V1.HomeRhythm.dayPadTop).value(at: height)
  }
  var dayPadBottom: CGFloat { Tokens.V1.HomeRhythm.dayPadBottom.value(at: height) }
  var rowHeight: CGFloat {
    (isWide ? Tokens.V1.HomeRhythm.rowWide : Tokens.V1.HomeRhythm.row).value(at: height)
  }
}

import AppKit
import SwiftUI

extension Tokens {
  /// Design language v1. The maintained source is docs/design-system/tokens.json.
  /// Existing geometry remains in the unversioned families until each region is rebuilt.
  enum V1 {
    enum Color {
      static let brandStart = SwiftUI.Color(light: 0x127873, dark: 0x127873)
      static let brandEnd = SwiftUI.Color(light: 0x064e4f, dark: 0x064e4f)
      static let brandBar = SwiftUI.Color(light: 0xeaf7f7, dark: 0xeaf7f7)
      static let brandCenterBar = SwiftUI.Color(light: 0xfdfdfd, dark: 0xfdfdfd)
      static let brandLine = SwiftUI.Color(light: 0xfdfdfd, dark: 0xfdfdfd)

      static let paper = SwiftUI.Color(light: 0xffffff, dark: 0x1c1c1f)
      static let panel = SwiftUI.Color(light: 0xf6f6f8, dark: 0x252528)
      static let paper2 = SwiftUI.Color(light: 0xf1f1f4, dark: 0x29292e)
      static let paper3 = SwiftUI.Color(light: 0xe6e7eb, dark: 0x39393e)
      /// 分段控件选中格底：浅色同 raised；深色比 paper-3 轨道亮一档（ui-polish D-08）。
      static let segmentSelected = SwiftUI.Color(light: 0xffffff, dark: 0x4a4a50)
      /// 「这场会」结论浅底块；和辅助工作区共用同一层底色。
      static let recapConclusion = SwiftUI.Color(light: 0xf6f6f8, dark: 0x252528)
      /// 「这场会」中性类型标签底；深色比结论块再亮一档。
      static let recapTag = SwiftUI.Color(light: 0xe6e7eb, dark: 0x39393e)
      /// 「这场会」悬停一条内容的底：结论块外、结论块里各一种（票 08 增量评审）。
      static let recapHover = SwiftUI.Color(light: 0xf1f1f4, dark: 0x2c2c31)
      static let recapHoverInConclusion = SwiftUI.Color(light: 0xe9eaed, dark: 0x333338)
      /// 读过的议题序号描边在深色下单独提亮。
      static let recapTopicReadRule = SwiftUI.Color(light: 0xdedfe3, dark: 0x83848a)
      static let raised = SwiftUI.Color(light: 0xffffff, dark: 0x2d2d31)
      static let rail = SwiftUI.Color(light: 0xf4f4f6, dark: 0x151518)
      static let rule = SwiftUI.Color(light: 0xe6e6e8, dark: 0x323236)
      static let controlRule = SwiftUI.Color(light: 0x818288, dark: 0x898a91)
      static let ink = SwiftUI.Color(light: 0x1b1c1e, dark: 0xf0f0f3)
      static let content = SwiftUI.Color(light: 0x2e3033, dark: 0xdddddf)
      static let ink2 = SwiftUI.Color(light: 0x47494f, dark: 0xc5c6ca)
      static let ink3 = SwiftUI.Color(light: 0x62636a, dark: 0xabacb4)
      static let ink4 = SwiftUI.Color(light: 0x828389, dark: 0x87888e)
      static let accent = SwiftUI.Color(light: 0x006e65, dark: 0x69d4c0)
      static let accentSoft = SwiftUI.Color(light: 0xdfefeb, dark: 0x1b3b37)
      static let accentInk = SwiftUI.Color(light: 0xffffff, dark: 0x121c1a)
      static let focus = SwiftUI.Color(light: 0x006e65, dark: 0x69d4c0)
      static let call = accent
      static let callSoft = accentSoft
      static let rec = SwiftUI.Color(light: 0xc22823, dark: 0xef675a)
      static let recSoft = SwiftUI.Color(light: 0xffe8e4, dark: 0x3a1d1a)
      static let warn = SwiftUI.Color(light: 0x87530c, dark: 0xf1c176)
      static let warnSoft = SwiftUI.Color(light: 0xfdefd2, dark: 0x332710)
      /// 分歧（两方未收敛）：tokens.json 里是 warn / warn-soft 的别名，不借录制红。
      static let disagreement = warn
      static let disagreementSoft = warnSoft
      static let danger = SwiftUI.Color(light: 0x934400, dark: 0xf0995b)
      static let ok = SwiftUI.Color(light: 0x307041, dark: 0x7cc58c)
      static let okSoft = SwiftUI.Color(light: 0xe0f5e3, dark: 0x152d1a)
      static let me = SwiftUI.Color(light: 0x2559bf, dark: 0x8bb1f7)
      /// 首页声音线稿的浅蓝色尾端。
      static let find = SwiftUI.Color(light: 0x1f7ae0, dark: 0x7ab4f5)
      static let entryStart = SwiftUI.Color(light: 0xdfefeb, dark: 0x002727)
      static let entryEnd = SwiftUI.Color(light: 0xe5f1ff, dark: 0x011b3e)
      static let primary = SwiftUI.Color(light: 0x1b1c1e, dark: 0xf0f0f3)
      static let onPrimary = SwiftUI.Color(light: 0xffffff, dark: 0x151518)
      static let onRec = onPrimary
      static let handle = SwiftUI.Color(lightRGBA: 0x1c1f_25f0, darkRGBA: 0x2629_2ef0)
      static let handleInk = SwiftUI.Color(light: 0xebeff2, dark: 0xebeff2)
      static let handleRule = SwiftUI.Color(lightRGBA: 0xf6f9_fb6b, darkRGBA: 0xf6f9_fb8c)
      static let handleRule2 = SwiftUI.Color(lightRGBA: 0xf6f9_fb29, darkRGBA: 0xf6f9_fb38)
      static let handleAccent = SwiftUI.Color(light: 0x6fcabf, dark: 0x6fcabf)
      static let handleRec = SwiftUI.Color(light: 0xf4514f, dark: 0xf75d59)
      static let glow = SwiftUI.Color(lightRGBA: 0x0067_5e38, darkRGBA: 0x5cc6_b942)
      static let scrim = SwiftUI.Color(lightRGBA: 0x1316_1c0f, darkRGBA: 0xe8eb_ef0f)
      static let knob = SwiftUI.Color(light: 0xffffff, dark: 0xececef)
      static let tip = SwiftUI.Color(lightRGBA: 0x1c1f_25f5, darkRGBA: 0x2a2e_33f7)
      static let tipInk = SwiftUI.Color(light: 0xebeff2, dark: 0xebeff2)
      /// 第三方品牌例外:「Continue with ChatGPT」按 OpenAI 批准格式,浅色黑底白字、深色白底黑字。
      static let chatGPTButton = SwiftUI.Color(light: 0x000000, dark: 0xffffff)
      static let chatGPTButtonInk = SwiftUI.Color(light: 0xffffff, dark: 0x000000)
    }

    enum Space {
      static let s3xs: CGFloat = 2
      static let s2xs: CGFloat = 4
      static let xs: CGFloat = 8
      static let sm: CGFloat = 12
      static let md: CGFloat = 16
      static let lg: CGFloat = 24
      static let xl: CGFloat = 32
      static let s2xl: CGFloat = 48
    }

    enum Radius {
      static let xs: CGFloat = 4
      static let sm: CGFloat = 6
      static let md: CGFloat = 8
      static let lg: CGFloat = 10
      static let panel: CGFloat = 20
      static let pill: CGFloat = 999
    }

    struct TextStyle {
      enum Family { case display, body, mono }
      let size: CGFloat
      let lineHeight: CGFloat
      let weight: Font.Weight
      let family: Family
      var tracking: CGFloat = 0

      var font: Font {
        switch family {
        case .display:
          // 原来是 .custom("SF Pro Display"):本机没有装这个字族,一直静默回落到系统字体,
          // 每次渲染还打一条「Unable to update Font Descriptor's weight」。系统字体本身在
          // 20pt 起自动换 Display 光学尺寸,所以直接用 .system,画面不变,令牌说的就是实际画出来的。
          return .system(size: size, weight: weight)
        case .body:
          return .system(size: size, weight: weight)
        case .mono:
          return .system(size: size, weight: weight, design: .monospaced)
        }
      }
    }

    enum Text {
      static let title = TextStyle(
        size: 18, lineHeight: 24, weight: .semibold, family: .display, tracking: -0.012 * 18)
      static let barTitle = TextStyle(
        size: 15, lineHeight: 20, weight: .semibold, family: .display, tracking: -0.012 * 15)
      /// 主标题用于首页会名、实时小结主题和会后会名。
      static let hero = TextStyle(
        size: 26, lineHeight: 34, weight: .semibold, family: .display, tracking: -0.012 * 26)
      static let heading = TextStyle(
        size: 16, lineHeight: 22, weight: .semibold, family: .display, tracking: -0.012 * 16)
      static let strong = TextStyle(size: 14, lineHeight: 20, weight: .semibold, family: .body)
      static let body = TextStyle(size: 15, lineHeight: 24, weight: .regular, family: .body)
      static let stageBody = TextStyle(size: 16, lineHeight: 26, weight: .regular, family: .body)
      static let label = TextStyle(size: 14, lineHeight: 20, weight: .medium, family: .body)
      static let meta = TextStyle(size: 13, lineHeight: 18, weight: .regular, family: .body)
      static let micro = TextStyle(size: 12, lineHeight: 16, weight: .semibold, family: .body)
      static let timecode = TextStyle(size: 13, lineHeight: 18, weight: .regular, family: .mono)
    }

    /// 32pt 品牌标志，几何与 docs/design-system/tokens.json 的 brand-mark 镜像。
    enum BrandMark {
      static let cornerRadius: CGFloat = 8
      static let barWidth: CGFloat = 2
      static let strokeRadius: CGFloat = 1
      static let bars: [(centerX: CGFloat, topY: CGFloat, height: CGFloat)] = [
        (6, 11, 6), (11, 8, 10), (16, 6, 14), (21, 8, 10), (26, 11, 6),
      ]
      static let line = CGRect(x: 5, y: 23, width: 22, height: 2)
    }

    enum Size {
      /// Dimensionless native Todo drag-preview scale; Reduce Motion uses identity.
      static let dragPreviewScale: CGFloat = 1.02
      static let meetingTitleMaxWidth: CGFloat = 520
      static let meetingAnchorWidth: CGFloat = 64
      static let libraryColClient: CGFloat = 48
      static let libraryColDuration: CGFloat = 60
      static let libraryColOutcome: CGFloat = homeColState
      static let libraryColProject: CGFloat = 84
      static let checkBox: CGFloat = 14
      static let searchFieldWidth: CGFloat = 288
      static let chipsRowHeight: CGFloat = 40
      static let libraryRow: CGFloat = 48
      static let libraryColTime: CGFloat = 48
      static let libraryColStatus: CGFloat = 64
      static let homeFindMin: CGFloat = 300
      static let homeField: CGFloat = 32
      static let homeContentMax: CGFloat = 1120
      static let homeFindMax: CGFloat = 400
      static let homeTagsMax: CGFloat = 400
      static let homeEntryWidth: CGFloat = 136
      static let homeVoiceWidth: CGFloat = 0.47
      static let homeVoiceHeight: CGFloat = 0.92
      static let homeEntryMinHeight: CGFloat = 236
      static let homeColProject: CGFloat = 136
      static let homeEntryButton: CGFloat = 44
      static let homeEntryBadge: CGFloat = 44
      static let homeColTime: CGFloat = 56
      static let homeColState: CGFloat = 120
      static let homeColAction: CGFloat = 108
      static let rowHome: CGFloat = 48
      static let railIcon: CGFloat = 20
      static let railLabelIcon: CGFloat = 16
      static let railCompactIcon: CGFloat = 18
      static let railMark: CGFloat = 20
      /// 「Continue with ChatGPT」按钮里官方标识的边长。
      static let chatGPTLogo: CGFloat = 16
      /// BrandMark 的绘图坐标系，首行按 railMark 等比缩放。
      static let railBrand: CGFloat = 32

      static let controlSm: CGFloat = 26
      static let control: CGFloat = 32
      static let controlLg: CGFloat = 36
      static let barHeight: CGFloat = 56
      static let railWidth: CGFloat = 80
      static let railExpandedMin: CGFloat = 148
      static let railExpandedMax: CGFloat = 224
      static let railExpandedShare: CGFloat = 0.18
      static let railExpandedRow: CGFloat = 40
      static let railItem = CGSize(width: 48, height: 44)
      static let recordBlock = CGSize(width: 64, height: 60)
      static let panelWidth: CGFloat = 232
      static let meetingRailWidth: CGFloat = 300
      static let meetingPlaybackListMaxHeight: CGFloat = 200
      /// 「这场会」目录栏宽；放不下目录栏加 `meetingReadingMinWidth` 时目录收成横条。
      static let meetingTocWidth: CGFloat = 200
      static let meetingReadingMinWidth: CGFloat = 600
      /// 「这场会」条目正文最大行宽（约每行 44 个汉字，票 08）。
      static let meetingReadingMeasure: CGFloat = 660
      /// 成段正文的最大行宽，`meetingReadingMeasure` 的通用名（ui-polish Q3）。
      static let readingMeasure: CGFloat = meetingReadingMeasure
      /// 页面级提示条最宽：行宽加按钮区（ui-polish B-10、E-05）。
      static let noticeMaxWidth: CGFloat = 720
      /// 「这场会」行首类型标签列宽；没有类型的行留同宽空列。
      static let meetingRecapTagWidth: CGFloat = 56
      /// 议题序号圆圈：目录里与正文标题前的直径。
      static let meetingTopicNumberSmall: CGFloat = 18
      static let meetingTopicNumber: CGFloat = 24
      /// 条目行宽右侧放「原话」的边距宽。
      static let meetingRecapQuoteWidth: CGFloat = 40
      /// 条目正文的最小可读宽；行尾处理按钮放不下时挪到下一行。
      static let meetingRecapTextMinWidth: CGFloat = 280
      /// 展开的出处左侧竖线宽。
      static let meetingEvidenceBarWidth: CGFloat = 2
      /// 会议右栏的编辑态宽（#146）：加入待办表单在右栏原位展开，左边纪要与转写照常可读。
      static let meetingEditorWidth: CGFloat = 480
      /// 宽内容（表格类）的列宽；成段正文用 `readingMeasure`（ui-polish Q3）。
      /// 设计系统 `reading-w` 一直是 1040,但正文一直用遗留的
      /// `Tokens.Layout.readingContentWidth = 780` 断行,窗口再宽也在 780 折
      /// (owner 2026-09-20:「页面还有很大,文章文本却在中间一个地方开始换行」)。
      static let reading: CGFloat = 1040
      static let dictionaryWordsShare: CGFloat = 0.6
      static let dictionaryWordsMinHeight: CGFloat = 264
      static let dictionaryHarvestMinHeight: CGFloat = 240
      /// 设置页表单的标签列宽，控件从同一条线起跑。
      static let settingsLabel: CGFloat = 112
      /// 设置页表单列宽。表单行是「标签 + 控件」的窄结构,铺满 1280 会让标签与控件
      /// 隔着半屏,眼睛追不回来。
      static let settingsForm: CGFloat = 560
      static let settingsContent: CGFloat = 720
      static let settingsModelField: CGFloat = 220
      static let settingsRow: CGFloat = 32
      static let settingsSheetMinHeight: CGFloat = 420
      /// 按内容收短的设置浮层（声纹管理、本机模型）的高度上限，超出滚动。
      static let settingsSheetMaxHeight: CGFloat = 640
      static let sideWidth: CGFloat = 332
      static let liveMeasure: CGFloat = 690
      static let liveSideMin: CGFloat = 296
      static let liveSideMax: CGFloat = 410
      static let liveSideFraction: CGFloat = 0.33
      static let liveTranscriptFraction: CGFloat = 0.38
      static let livePinnedFraction: CGFloat = 0.6
      static let liveTranscriptMaxHeight: CGFloat = 360
      static let liveNotesMinHeight: CGFloat = 144
      static let liveNoteFieldHeight: CGFloat = 88
      static let liveDot: CGFloat = 7
      static let handleRimWidth: CGFloat = 0.75
      static let handleInnerRimWidth: CGFloat = 0.85
      static let handleAlertRimWidth: CGFloat = 1.35
      static let handleGlowRadius: CGFloat = 2.5
      static let handleGlintTailWidth: CGFloat = 1.6
      static let handleGlintHeadWidth: CGFloat = 1.8
      static let handleGlintGlowRadius: CGFloat = 3
      static let todoDetailWidth: CGFloat = 340
      /// 待办详情属性行的标签列宽（ui-polish C-12）。
      static let todoPropertyLabelWidth: CGFloat = 64
      /// 会中实时转写左侧发言人列宽（发言人和时间同一行，ui-polish A-14）。
      static let liveTranscriptLabelWidth: CGFloat = 152
      static let todoPopoverWidth: CGFloat = 360
      static let todoListMinWidth: CGFloat = 440
      static let overlayWidth: CGFloat = 408
      static let promptNameMaxWidth: CGFloat = 160
      static let overlayCloseZone: CGFloat = 44
      static let overlayGripHeight: CGFloat = 3
      static let overlaySummaryMinHeight: CGFloat = 64
      static let stripHeight: CGFloat = 40
      /// StatusGlyphs component contract (design.md).
      static let statusGlyphWidth: CGFloat = 40
      /// README「可访问性」: 2pt focus line on the control's own border; rows and links use a 2pt outside ring.
      static let focusWidth: CGFloat = 2
      static let controlRuleWidth: CGFloat = 1
    }

    enum Feedback {
      static let primaryHoverOpacity: Double = 0.12
      static let pressedOpacity: Double = 0.72
      static let disabledOpacity: Double = 0.45
      /// 深色下首页背景图的透明度。
      static let entryWash: Double = 0.16
      /// 毛玻璃块的底(raised 的透明度):白纱一层,透出卡面背景图的色相。
      static let glassFill: Double = 0.55
      /// 毛玻璃块那一圈细边的浓度(raised 的透明度):玻璃的边缘比玻璃本身亮一点。
      static let glassEdge: Double = 0.9
    }

    /// Mirrors shadow-pop and shadow-float: two light layers; dark has no shadow.
    enum Shadow {
      static let control = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c1a, darkRGBA: 0x1316_1c00),
        radius: CGFloat(1), y: CGFloat(1)
      )
      static let popNear = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c1a, darkRGBA: 0x1316_1c00),
        radius: CGFloat(2), y: CGFloat(1)
      )
      static let popFar = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c29, darkRGBA: 0x1316_1c00),
        radius: CGFloat(24), y: CGFloat(8)
      )
      static let floatNear = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c14, darkRGBA: 0x1316_1c00),
        radius: CGFloat(2), y: CGFloat(1)
      )
      static let floatFar = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c2e, darkRGBA: 0x1316_1c00),
        radius: CGFloat(32), y: CGFloat(12)
      )
    }

    enum Motion {
      /// `dur-receipt`: transient undo receipt; replaced by the next action.
      static let receipt: TimeInterval = 5
      static let fast: Double = 0.12
      static let base: Double = 0.2
      static let slow: Double = 0.36
    }
  }
}

extension SwiftUI.Color {
  /// JSON uses #RRGGBBAA for translucent colors; keep alpha in the dynamic provider.
  fileprivate init(lightRGBA: UInt32, darkRGBA: UInt32) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        let rgba =
          appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkRGBA : lightRGBA
        return NSColor(
          srgbRed: CGFloat((rgba >> 24) & 0xff) / 255,
          green: CGFloat((rgba >> 16) & 0xff) / 255,
          blue: CGFloat((rgba >> 8) & 0xff) / 255,
          alpha: CGFloat(rgba & 0xff) / 255
        )
      })
  }
}

extension SwiftUI.Color {
  /// Legacy surfaces select different V1 roles by appearance during the staged migration.
  init(light: SwiftUI.Color, dark: SwiftUI.Color) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        var resolved = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
          let color = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
          resolved = NSColor(color).usingColorSpace(.sRGB) ?? .clear
        }
        return resolved
      })
  }
}

extension View {
  /// 用原生字体的实际行高补足多行正文的行距，阅读缩放不影响控件。
  func readingText(_ style: Tokens.V1.TextStyle = Tokens.V1.Text.body, size: CGFloat? = nil)
    -> some View
  {
    let points = size ?? style.size
    let metrics = NSFont.systemFont(ofSize: points)
    let naturalHeight = ceil(metrics.ascender - metrics.descender + metrics.leading)
    let leading = max(0, style.lineHeight * points / style.size - naturalHeight)
    return font(.system(size: points, weight: style.weight)).lineSpacing(leading)
  }
}

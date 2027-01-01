import AppKit
import SwiftUI

extension Tokens {
  /// Design language v1. The maintained source is docs/design-system/tokens.json.
  enum V1 {
    enum Color {
      static let brandStart = SwiftUI.Color(light: 0x127873, dark: 0x127873)
      static let brandEnd = SwiftUI.Color(light: 0x064e4f, dark: 0x064e4f)
      static let brandBar = SwiftUI.Color(light: 0xeaf7f7, dark: 0xeaf7f7)
      static let brandCenterBar = SwiftUI.Color(light: 0xfdfdfd, dark: 0xfdfdfd)
      static let brandLine = SwiftUI.Color(light: 0xfdfdfd, dark: 0xfdfdfd)

      static let paper = SwiftUI.Color(light: 0xffffff, dark: 0x191f20)
      static let panel = SwiftUI.Color(light: 0xf3f7f6, dark: 0x20292a)
      static let paper2 = SwiftUI.Color(light: 0xf1f1f4, dark: 0x29292e)
      static let paper3 = SwiftUI.Color(light: 0xe6e7eb, dark: 0x39393e)
      /// 纸面上一行的悬停底。`panel` 底的栏里用 `scrim`，这个色在栏底上看不出。
      static let rowHover = SwiftUI.Color(light: 0xeff5f3, dark: 0x293332)
      /// 分段控件选中格底：浅色同 raised；深色比 paper-3 轨道亮一档（ui-polish D-08）。
      static let segmentSelected = SwiftUI.Color(light: 0xffffff, dark: 0x4a4a50)
      /// 整组置灰时选中格的底：比轨道亮、比能点时暗，不能看着像凹下去。
      static let segmentSelectedDisabled = SwiftUI.Color(light: 0xf1f1f4, dark: 0x414147)
      /// 「实验」「我」「当前」等紧凑标记共用。
      static let recapTag = paper3
      static let tagRule = SwiftUI.Color(lightRGBA: 0x006b_6073, darkRGBA: 0x76dc_c773)
      static let hoverRule = SwiftUI.Color(lightRGBA: 0x8283_8980, darkRGBA: 0x8788_8e80)
      static let shimmer = SwiftUI.Color(light: 0xffffff, dark: 0x39393e)
      static let figureFrom = SwiftUI.Color(light: 0xf0f9f6, dark: 0x1f2a29)
      static let figureTo = SwiftUI.Color(light: 0xeef5fc, dark: 0x20262f)
      static let figureBand = SwiftUI.Color(lightRGBA: 0xffff_ffb3, darkRGBA: 0xffff_ff0a)
      static let figureRule = SwiftUI.Color(light: 0xd5e2e6, dark: 0x38474a)
      static let raised = SwiftUI.Color(light: 0xffffff, dark: 0x2d2d31)
      static let rail = SwiftUI.Color(light: 0xffffff, dark: 0x151518)
      /// 浅色辅助区域的底色，图标轨使用 wing。
      static let railTint = SwiftUI.Color(light: 0xf8f9fb, dark: 0x19191c)
      static let rule = SwiftUI.Color(light: 0xdde6e3, dark: 0x394543)
      static let controlRule = SwiftUI.Color(light: 0x818288, dark: 0x898a91)
      static let ink = SwiftUI.Color(light: 0x1b1c1e, dark: 0xf0f0f3)
      static let content = SwiftUI.Color(light: 0x2e3033, dark: 0xdddddf)
      static let ink2 = SwiftUI.Color(light: 0x47494f, dark: 0xc5c6ca)
      static let ink3 = SwiftUI.Color(light: 0x62636a, dark: 0xabacb4)
      static let ink4 = SwiftUI.Color(light: 0x828389, dark: 0x87888e)
      static let accent = SwiftUI.Color(light: 0x006b60, dark: 0x76dcc7)
      static let accentSoft = SwiftUI.Color(light: 0xddf1eb, dark: 0x21423c)
      static let accentInk = SwiftUI.Color(light: 0xffffff, dark: 0x121c1a)
      static let focus = SwiftUI.Color(light: 0x006b60, dark: 0x76dcc7)
      static let call = SwiftUI.Color(light: 0x006e65, dark: 0x69d4c0)
      static let callSoft = SwiftUI.Color(light: 0xdfefeb, dark: 0x1b3b37)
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
      static let entryStart = SwiftUI.Color(light: 0xedfcf6, dark: 0x002727)
      static let entryEnd = SwiftUI.Color(light: 0xcbe8ff, dark: 0x0a3a63)
      /// 搜索命中词的底。浅色同 accent-soft；深色要在 paper 和 row-hover 上都看得出，提亮两档。
      static let searchHit = SwiftUI.Color(light: 0xdfefeb, dark: 0x255650)
      /// 全站一种置灰字色：浅色是黑、深色是白，各带一点透明，压在哪种底上对比度都在 2.8 到 3.5。
      static let disabledInk = SwiftUI.Color(
        lightRGBA: 0x0000_006f, darkRGBA: 0xffff_ff5e)
      static let disabledFill = paper3
      static let primary = accent
      static let onPrimary = accentInk
      static let onRec = SwiftUI.Color(light: 0xffffff, dark: 0x151518)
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

      static let primaryHover = SwiftUI.Color(light: 0x00615a, dark: 0x7adfcc)
      static let primaryPressed = SwiftUI.Color(light: 0x00524b, dark: 0x51b8a6)
      static let tabEmpty = ink3
      static let rowPressed = SwiftUI.Color(light: 0xe2ede9, dark: 0x303d3a)
      static let panelHover = scrim
      static let warmPaper = SwiftUI.Color(light: 0xfafbf9, dark: 0x1f2626)
      static let fieldTint = SwiftUI.Color(light: 0xf3f7f6, dark: 0x262f30)
      static let readInk = SwiftUI.Color(light: 0x142f2d, dark: 0xf2f9f8)
      static let quietInk = SwiftUI.Color(light: 0x4e625d, dark: 0xabc0bb)
      static let matrix = SwiftUI.Color(light: 0xcaded9, dark: 0x415550)
      static let wing = SwiftUI.Color(light: 0x133936, dark: 0x102927)
      static let wingText = SwiftUI.Color(light: 0xe3f5f0, dark: 0xdaeee9)
      static let wingMuted = SwiftUI.Color(light: 0xc2dcd5, dark: 0xb7d4cf)
      static let wingWarning = SwiftUI.Color(light: 0xffd097, dark: 0xffd097)
      static let wingHover = SwiftUI.Color(light: 0x204740, dark: 0x1c3c38)
      static let wingPressed = SwiftUI.Color(light: 0x27534b, dark: 0x274b44)
      static let wingTimer = SwiftUI.Color(light: 0xffb0a7, dark: 0xffb0a7)
      static let hot = SwiftUI.Color(light: 0xabf1e2, dark: 0x9de9d8)
      static let onHot = SwiftUI.Color(light: 0x133936, dark: 0x102c28)
      static let now = SwiftUI.Color(light: 0x113d39, dark: 0x0d3532)
      static let nowInk = SwiftUI.Color(light: 0xf6fffd, dark: 0xf6fffd)
      static let nowQuiet = wingMuted
      static let nowLink = SwiftUI.Color(light: 0x91efdb, dark: 0x91efdb)
      static let start = SwiftUI.Color(light: 0x07594f, dark: 0xa0f1dd)
      static let onStart = SwiftUI.Color(light: 0xffffff, dark: 0x073b33)
      static let startHover = SwiftUI.Color(light: 0x064c44, dark: 0x86e6cf)
      static let startPressed = SwiftUI.Color(light: 0x043e38, dark: 0x66d1b9)
    }

    enum Space {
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
      static let sm: CGFloat = 8
      static let md: CGFloat = 8
      static let lg: CGFloat = 12
      static let panel: CGFloat = 12
      static let pill: CGFloat = 999
    }

    struct TextStyle {
      enum Family { case display, body, mono, lead }
      let size: CGFloat
      let lineHeight: CGFloat
      let weight: Font.Weight
      let family: Family
      var tracking: CGFloat = 0

      var font: Font { font(at: size) }

      func font(at points: CGFloat) -> Font {
        switch family {
        case .display, .body: return .system(size: points, weight: weight)
        case .mono: return .system(size: points, weight: weight, design: .monospaced)
        case .lead: return Font(nativeFont(at: points))
        }
      }

      func nativeFont(at points: CGFloat) -> NSFont {
        if family == .lead {
          return NSFont(name: "Songti SC Bold", size: points)
            ?? NSFont.systemFont(ofSize: points, weight: .semibold)
        }
        return NSFont.systemFont(ofSize: points)
      }
    }

    enum Text {
      static let hero = TextStyle(
        size: 24, lineHeight: 32, weight: .semibold, family: .display)
      static let chapter = TextStyle(
        size: 20, lineHeight: 28, weight: .semibold, family: .display)
      static let topic = TextStyle(
        size: 20, lineHeight: 28, weight: .semibold, family: .display)
      static let title = TextStyle(
        size: 18, lineHeight: 24, weight: .semibold, family: .display)
      static let barTitle = TextStyle(
        size: 18, lineHeight: 24, weight: .semibold, family: .display)
      static let heading = TextStyle(
        size: 16, lineHeight: 24, weight: .semibold, family: .display)
      static let homeName = TextStyle(
        size: 32, lineHeight: 44, weight: .semibold, family: .display)
      static let now = TextStyle(
        size: 28, lineHeight: 40, weight: .semibold, family: .display)
      static let strong = TextStyle(
        size: 14, lineHeight: 20, weight: .semibold, family: .body)
      static let body = TextStyle(
        size: 15, lineHeight: 24, weight: .regular, family: .body)
      static let stageBody = TextStyle(
        size: 16, lineHeight: 24, weight: .regular, family: .body)
      static let action = TextStyle(
        size: 15, lineHeight: 24, weight: .medium, family: .body)
      static let label = TextStyle(
        size: 14, lineHeight: 20, weight: .medium, family: .body)
      static let meta = TextStyle(
        size: 13, lineHeight: 20, weight: .regular, family: .body)
      static let micro = TextStyle(
        size: 12, lineHeight: 16, weight: .semibold, family: .body)
      static let timecode = TextStyle(
        size: 13, lineHeight: 20, weight: .regular, family: .mono)
      static let lead = TextStyle(
        size: 22, lineHeight: 32, weight: .bold, family: .lead)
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
      static let windowMinWidth: CGFloat = 1_040
      static let windowMinHeight: CGFloat = 640
      static let cockpitMinWidth: CGFloat = 920
      static let chapterDirectoryWidth: CGFloat = 300
      static let chapterReservedHeight: CGFloat = 42
      static let noticeChevron: CGFloat = 8
      static let statusIcon: CGFloat = 16
      static let actionTitleMinWidth: CGFloat = 200
      static let actionRevealWidth: CGFloat = 84
      static let actionToolsWidth: CGFloat = 64
      static let actionDeadlineWidth: CGFloat = 68
      static let actionOwnerWidth: CGFloat = 80
      static let librarySearchWidth: CGFloat = 288
      static let transcriptReviewName: CGFloat = 88
      static let transcriptReviewTime: CGFloat = 56
      static let rosterPeopleTableMinWidth: CGFloat = 520
      static let homeTagsInline: CGFloat = 1440
      static let libraryColTime: CGFloat = 56
      static let homeWideLayout: CGFloat = 1200
      static let homeInlineField: CGFloat = 208
      static let topRegularHeight: CGFloat = 64
      static let shortWindowHeight: CGFloat = 720
      static let selectionEdge: CGFloat = 3
      static let checkGlyph: CGFloat = 10
      static let switchKnob: CGFloat = 20
      static let homeEntryTightWidth: CGFloat = 248
      static let homeEntryTightHeight: CGFloat = 56
      static let homeColTimeTight: CGFloat = 96
      static let settingsWideWidth: CGFloat = 992
      static let settingsIntroWidth: CGFloat = 256
      static let voiceScriptHeight: CGFloat = 144
      static let voiceScriptTightHeight: CGFloat = 132
      static let voiceActionWidth: CGFloat = 88
      static let liveNoteCompactHeight: CGFloat = 64

      /// Dimensionless native Todo drag-preview scale; Reduce Motion uses identity.
      static let dragPreviewScale: CGFloat = 1.02
      static let callSweepFraction: CGFloat = 0.44
      static let callSweepPeak: Double = 0.18
      static let liveBarInkInset: CGFloat = 1
      static let liveBarTitleLift: CGFloat = 0.5
      static let meetingTitleMinWidth: CGFloat = 120
      static let meetingTitleMaxWidth: CGFloat = 520
      static let meetingAnchorWidth: CGFloat = 64
      static let libraryColClient: CGFloat = 56
      static let libraryColDuration: CGFloat = 48
      static let libraryColProject: CGFloat = 112
      static let checkBox: CGFloat = 14
      static let searchFieldWidth: CGFloat = 320
      static let findPanelWidth: CGFloat = 568
      static let findPanelMaxHeight: CGFloat = 640
      static let findInputHeight: CGFloat = 56
      /// 名册搜索框最窄。窗口放不下时先缩它，「新增…」不缩。
      static let dictionarySearchMinWidth: CGFloat = 200
      /// 名册的表：不足这个宽时一人排两行。
      static let rosterTableMinWidth: CGFloat = 700
      static let rosterRow: CGFloat = 48
      static let rosterColVoice: CGFloat = 108
      static let rosterColUsage: CGFloat = 168
      static let rosterColProjects: CGFloat = 72
      static let chipsRowHeight: CGFloat = 40
      static let libraryRow: CGFloat = 48
      /// 会议库不按天分组时的时间列，写「12-14 16:30」。
      static let libraryColDateTime: CGFloat = 92
      /// 会议库宽窗的项目列。
      static let libraryColProjectWide: CGFloat = 136
      /// 首页和会议库的「状态和下一步」列，不随内容变宽。
      static let listColState: CGFloat = 152
      /// 首页设置格和「导入录音」的高，不随窗口高度变。
      static let homeField: CGFloat = 40
      /// 首页起会卡左右内边距。
      static let cardPadX: CGFloat = 48
      /// 首页客户、项目、麦克风每格的最大宽。
      static let homeSettingMaxWidth: CGFloat = 320
      /// 首页动作列两颗按钮的间隔。
      static let homeActionGap: CGFloat = 8
      static let homeEntryWidth: CGFloat = 288
      static let homeEntryButton: CGFloat = 72
      static let homeColTime: CGFloat = 104
      static let railIcon: CGFloat = 20
      static let railLabelIcon: CGFloat = 16
      static let railCompactIcon: CGFloat = 18
      static let railMark: CGFloat = 24
      /// 侧栏的独立品牌图形和纵向档位。
      static let railWaveWidth: CGFloat = 32
      static let railWaveStroke: CGFloat = 4
      static let railWavePeak: CGFloat = 22
      static let railWaveInner: CGFloat = 16
      static let railWaveOuter: CGFloat = 8
      static let railWaveGap: CGFloat = 3
      static let railWaveLine: CGFloat = 3
      static let railLooseHeight: CGFloat = 896
      static let railNormalHeight: CGFloat = 832
      static let railAwayHeight: CGFloat = 700
      /// 「Continue with ChatGPT」按钮里官方标识的边长。
      static let chatGPTLogo: CGFloat = 16
      /// BrandMark 的绘图坐标系，轨顶品牌按 railMark 等比缩放。
      static let railBrand: CGFloat = 32

      static let controlSm: CGFloat = 28
      static let control: CGFloat = 32
      static let controlLg: CGFloat = 36
      /// 顶带、各栏标题行、弹窗和表单的头尾，全 App 一个高。
      static let barHeight: CGFloat = 52
      static let railWidth: CGFloat = 96
      static let railExpandedMin: CGFloat = 148
      static let railExpandedMax: CGFloat = 224
      static let railExpandedShare: CGFloat = 0.18
      static let railItem = CGSize(width: 48, height: 44)
      static let recordBlock = CGSize(width: 64, height: 60)
      static let panelWidth: CGFloat = 216
      /// 右侧栏标准宽：会后右栏、待办详情和新增。
      static let detailPanelWidth: CGFloat = 360
      /// 会后右栏在宽窗的上限，不比正文宽。
      static let detailPanelWideMax: CGFloat = 688
      /// 小弹层宽，也是客户和项目标签的最大宽。
      static let popoverCompactWidth: CGFloat = 232
      static let datePopoverWidth: CGFloat = 300
      static let meetingPlaybackListMaxHeight: CGFloat = 200
      /// 成段正文最大宽，从主句左缘算起。
      static let readingMeasure: CGFloat = 688
      static let meetingReadingMeasure: CGFloat = readingMeasure
      /// 阅读字号 130% 起的正文最大宽，只给会后和单列阅读页。
      static let readingMeasureLarge: CGFloat = 792
      /// 内容离轨或左侧辅助栏的距离，右边距同值。
      static let pagePad: CGFloat = 32
      /// 页面级分页：行高、下划线、每格左右加出的点击区。
      static let tabRowHeight: CGFloat = 44
      static let tabUnderline: CGFloat = 2
      static let tabPadX: CGFloat = 12
      /// 提示条最小高，文字折行时变高。
      static let noticeMinHeight: CGFloat = 44
      /// 条目行宽右侧放「原话」的边距宽。
      static let meetingRecapQuoteWidth: CGFloat = 40
      /// 条目正文的最小可读宽；行尾处理按钮放不下时挪到下一行。
      static let meetingRecapTextMinWidth: CGFloat = 280
      /// 展开的出处左侧竖线宽。
      static let meetingEvidenceBarWidth: CGFloat = 2
      /// 会议右栏的编辑态宽（#146）：加入待办表单在右栏原位展开，左边纪要与转写照常可读。
      static let meetingEditorWidth: CGFloat = 480
      /// 宽内容（表格类）的列宽；成段正文用 `readingMeasure`（ui-polish Q3）。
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
      /// 按内容收短的设置浮层（本机模型）的高度上限，超出滚动。
      static let settingsSheetMaxHeight: CGFloat = 640
      static let sideWidth: CGFloat = 332
      static let liveSideMin: CGFloat = 296
      static let liveSideMax: CGFloat = 410
      static let liveSideFraction: CGFloat = 0.33
      static let liveTranscriptFraction: CGFloat = 0.38
      static let livePinnedFraction: CGFloat = 0.6
      static let liveTranscriptMaxHeight: CGFloat = 360
      static let liveNotesMinHeight: CGFloat = 144
      static let noteViewerWidth: CGFloat = 720
      static let noteViewerHeight: CGFloat = 480
      static let noteImageWidth: CGFloat = 64
      static let noteImageHeight: CGFloat = 44
      static let liveNoteFieldHeight: CGFloat = 88
      /// 会中主列到这个宽才左右分。
      static let liveSplitMin: CGFloat = 1160
      static let liveTranscriptMinWidth: CGFloat = 520
      static let transcriptColTime: CGFloat = 64
      static let transcriptColName: CGFloat = 72
      static let chapterRingDiameter: CGFloat = 8
      static let chapterRingWidth: CGFloat = 1.5
      static let overlayHighlightWidth: CGFloat = 2
      static let handleRimWidth: CGFloat = 0.75
      static let handleInnerRimWidth: CGFloat = 0.85
      static let handleAlertRimWidth: CGFloat = 1.35
      static let handleGlowRadius: CGFloat = 2.5
      static let handleGlintTailWidth: CGFloat = 1.6
      static let handleGlintHeadWidth: CGFloat = 1.8
      static let handleGlintGlowRadius: CGFloat = 3
      // 点名把手的字形几何，以及两种会中进度的绘制尺寸。
      static let handleWaveWidth: CGFloat = 1.6
      static let handleWaveShort: CGFloat = 3.5
      static let handleWaveLong: CGFloat = 7.5
      static let handleWavePitch: CGFloat = 3
      static let handleIndicator: CGFloat = 4.2
      static let skeletonLineHeight: CGFloat = 10
      static let breathDotDiameter: CGFloat = 3.5
      static let breathRise: CGFloat = 2.5
      /// 待办详情属性行的标签列宽（ui-polish C-12）。
      static let todoPropertyLabelWidth: CGFloat = 64
      static let todoPopoverWidth: CGFloat = 360
      static let todoPopoverHeight: CGFloat = 560
      static let todoListMinWidth: CGFloat = 576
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

    /// 离散取值，缩放窗口时布局间距仍落在同一套刻度上。
    struct HeightTiers: Equatable {
      let short: CGFloat
      let regular: CGFloat
      let tall: CGFloat

      init(_ short: CGFloat, _ regular: CGFloat, _ tall: CGFloat) {
        self.short = short
        self.regular = regular
        self.tall = tall
      }

      func value(at height: CGFloat) -> CGFloat {
        if height <= Size.shortWindowHeight { return short }
        return height >= 1_080 ? tall : regular
      }
    }

    enum HomeRhythm {
      static let pagePadY = HeightTiers(16, 24, 32)
      static let cardPadY = HeightTiers(16, 32, 32)
      static let cardGap = HeightTiers(12, 16, 16)
      static let blockGap = HeightTiers(16, 24, 32)
      static let listGap = HeightTiers(8, 12, 16)
      static let row = HeightTiers(44, 64, 72)
    }

    enum Feedback {
      static let primaryHoverOpacity: Double = 0.12
      static let pressedOpacity: Double = 0.72
      /// 没有字的控件用：开关、输入框、预览卡。字和字形用 `Color.disabledInk`。
      static let disabledOpacity: Double = 0.45
      /// 毛玻璃块的底(raised 的透明度):白纱一层,透出卡面背景图的色相。
      static let glassFill: Double = 0.55
      /// 毛玻璃块那一圈细边的浓度(raised 的透明度):玻璃的边缘比玻璃本身亮一点。
      static let glassEdge: Double = 0.9
    }

    /// Shadow only separates floating surfaces in light appearance.
    enum Shadow {
      static let pop = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c1f, darkRGBA: 0x1316_1c00),
        radius: CGFloat(16), y: CGFloat(4)
      )
      static let floating = (
        color: SwiftUI.Color(lightRGBA: 0x1316_1c29, darkRGBA: 0x1316_1c00),
        radius: CGFloat(24), y: CGFloat(8)
      )
    }

    enum Motion {
      /// `dur-receipt`: transient undo receipt; replaced by the next action.
      static let receipt: TimeInterval = 5
      static let noteUndo: TimeInterval = 10
      static let fast: Double = 0.12
      static let base: Double = 0.2
      static let slow: Double = 0.36
      static let listShift: Double = 0.16
      static let breath: Double = 1.15
      static let breathStagger: Double = 0.16
      static let brandLaunch: Double = 1.15
      static let brandReturn: Double = 1.1
      static let callSweep: Double = 0.9
      static let shimmer: Double = 1.5
      static let pulse: Double = 1.8
      static let presenceTransition: Double = 0.4
      static let presenceReducedFade: Double = 0.15
      static let presenceHighlight: Double = 6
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
    let metrics = style.nativeFont(at: points)
    let naturalHeight = ceil(metrics.ascender - metrics.descender + metrics.leading)
    let leading = max(0, style.lineHeight * points / style.size - naturalHeight)
    return font(style.font(at: points)).lineSpacing(leading)
  }
}

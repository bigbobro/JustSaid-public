import AppKit
import SwiftUI

/// 旧名字作为迁移入口保留；颜色指向 docs/design-system/tokens.json 对应的 V1。
/// 旧名字的值已映射到 V1，调用处随区域重写改名。
enum Tokens {
  enum Color {
    // 中性色阶
    static let ink = V1.Color.ink
    static let ink2 = V1.Color.ink2
    static let ink3 = V1.Color.ink3
    static let ink4 = V1.Color.ink4
    static let line = V1.Color.rule
    static let line2 = V1.Color.paper3
    static let bg = V1.Color.paper
    static let card = V1.Color.raised
    static let pane = V1.Color.paper2
    /// 卡上浮起层：浅色 paper2，深色 paper3；深色比 raised 亮。
    static let surface2 = SwiftUI.Color(light: V1.Color.paper2, dark: V1.Color.paper3)
    /// 浮起层描边与规则线同源。
    static let surface2Line = V1.Color.rule

    // 墨青（强调，V1）
    static let ac = V1.Color.accent
    static let acHi = V1.Color.accent
    static let acSoft = V1.Color.accentSoft
    static let acLine = V1.Color.accent.opacity(0.45)
    static let acDeep = V1.Color.accent
    /// 强调实底；前景 onAccent 随外观取 accentInk。
    static let accentFill = V1.Color.accent

    // 语义（V9）
    static let me = V1.Color.me
    static let others = V1.Color.ink2

    /// 录制态红：录制指示灯、计时器、录音异常常驻条、会议库「录制中」状态点共用一个语义色。
    static let rec = V1.Color.rec

    /// 长正文使用次文字色。
    static let inkBody = V1.Color.ink2
    /// 当前专区正文：比 inkBody 更黑，因为它是全屏最该被瞥见的一段字。
    static let nowBody = V1.Color.ink
    /// 旧舞台渐变入口收敛到 paper2。
    static let washMint = V1.Color.paper2
    /// 旧标记渐变入口收敛到 accentSoft。
    static let washMark = V1.Color.accentSoft
    /// 卡内小件：浅色 paper2，深色 paper3。
    static let cardWash = SwiftUI.Color(light: V1.Color.paper2, dark: V1.Color.paper3)
    /// 顶部工具栏渐变上端。
    static let toolbarTop = V1.Color.paper
    /// 顶部工具栏渐变下端。
    static let toolbarBottom = V1.Color.paper

    /// 悬停描边(2026-08-20 批1 由 5 处 ink4.opacity(0.5) 散写收编)。
    static let hoverStroke = ink4.opacity(0.5)

    // 旧 amber 默认作为警示软底；点名站点单独使用 V1.callSoft。
    static let amber = V1.Color.warnSoft
    static let amberLine = V1.Color.warn.opacity(0.35)
    static let warn = V1.Color.warn
    /// 警示软底。
    static let warnSoft = V1.Color.warnSoft

    /// 骨架屏微光在深色下用 paper-3，避免扫过一道白光。
    static let shimmer = SwiftUI.Color(light: V1.Color.raised, dark: V1.Color.paper3)
    /// 强调实底前景；录音失败红条的调用点改用 V1.onRec。
    static let onAccent = V1.Color.accentInk
  }

  /// 旧三档投影，在定义处改指 V1 的 shadow-control / shadow-pop / shadow-float（ui-polish E-13）：
  /// 深色一律不投影，同色相邻面靠底色提亮和描边分层。调用点直接读单层的
  /// `color/radius/y`，所以 pop 取近层、float 取远层；整文件迁到 V1 时改用两层。
  enum Shadow {
    /// 卡片：几乎贴纸。
    static let sh1: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat) = V1.Shadow.control
    /// 浮起元素（弹出按钮、跳到最新胶囊）。
    static let sh2: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat) = V1.Shadow.popNear
    /// 弹层与窗。
    static let sh3: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat) = V1.Shadow.floatFar
  }

  enum Radius {
    static let card = V1.Radius.lg
    static let control = V1.Radius.sm
    static let chip = V1.Radius.xs
    static let chipLarge = V1.Radius.sm
    static let widget = V1.Radius.md
    static let window: CGFloat = 13
    static let compactPanel: CGFloat = 14
    static let pill = V1.Radius.pill
  }

  enum Spacing {
    /// 微距：徽标/胶囊内的 1–3pt 级微调。
    static let hairline = V1.Space.s3xs
    static let xxs = V1.Space.s2xs
    static let xs = V1.Space.xs
    static let xsm = V1.Space.xs
    static let sm = V1.Space.sm
    static let smd = V1.Space.sm
    static let md = V1.Space.md
    static let xl = V1.Space.md
    static let lg = V1.Space.lg
    static let xxl = V1.Space.lg
  }

  enum FontSize {
    /// 正文下限:转写正文、纪要正文、结论/行动/待核/提案等承载会议内容的句子。
    static let bodyMinimum = V1.Text.meta.size
    static let body = V1.Text.body.size

    /// 装饰性微字形(徽章圆点内的极小字)。
    static let glyphMicro: CGFloat = 7
    /// 行内记号字(精/纪记号等 40pt 行内的字母记号)。
    static let glyphTiny: CGFloat = 8
    /// 微型等宽/记号字(小时间码、微型标记)。
    static let glyphSmall: CGFloat = 8.5
    /// 最小注记。
    static let micro = V1.Text.micro.size
    /// 徽章/时间码。
    static let badge = V1.Text.micro.size
    /// 说明/元信息。
    static let caption = V1.Text.micro.size
    /// 次要内容。
    static let secondary = V1.Text.micro.size
    /// 标准控件字。
    static let ui = V1.Text.micro.size
    /// 强调控件字/横幅正文。
    static let uiEmphasis = V1.Text.meta.size
    /// 小节标题。
    static let headingSmall = V1.Text.body.size
    /// 紧凑小节标题(纪要小节)。
    static let headingCompact = V1.Text.body.size
    /// 卡片标题。
    static let cardTitle = V1.Text.stageBody.size
    /// 编辑器/详情标题(轨图标同值借档,icon 语义分离留后)。
    static let headline = V1.Text.heading.size
    /// 数字大字。
    static let displaySmall = V1.Text.title.size
    /// 此刻舞台标题。
    static let stageTitle = V1.Text.hero.size
    /// 页标题(词典页,批4 版式对齐时再议归并)。
    static let pageTitle = V1.Text.hero.size
  }

  /// 动效时长档(2026-08-21 走查 N-2 立档)。取色/取距/字号在 2026-08-20「整机统一」
  /// 5 批里都已收敛,动效时长是 R2「魔法数值收敛进 tokens」在本仓的最后一块空白。
  /// **按现值入档,一个数都没调**;新增时长一律先扩档再使用,View 里不再写裸数字。
  /// `FlowMetrics` 那类布局算法参数仍然不进 tokens(换档会改几何),这里只收时间。
  enum Motion {
    /// 指针反馈(悬停/按压):spec 的「120ms easeOut」模式,全机 20 个站点同值。
    static let hover: Double = 0.12
    /// 列表条目增删就位(整理区话题卡)。
    static let listShift: Double = 0.16
    /// 滚动定位与展开收起(话题跳转、转写抽屉、锚点回跳)。
    static let scroll: Double = 0.2
    /// 回执淡出(词典「已保存」)。
    static let flashOut: Double = 0.3
    /// 回执浮现(设置页保存回执)。
    static let revealIn: Double = 0.35
    /// BreathingDots 单点呼吸周期。
    static let breath: Double = 1.15
    /// BreathingDots 三点依次延迟。与 `listShift` 同值但语义不同(一个是时长、
    /// 一个是错峰步长),照 FontSize 的既有做法分开立档、不合并。
    static let breathStagger: Double = 0.16
    /// 转写里定位高亮停留的时长（原录制胶囊扫光周期，胶囊扫光已去掉）。
    static let sweep: Double = 1.4
    /// 骨架微光横扫周期。
    static let shimmer: Double = 1.5
    /// PulsingDot 呼吸周期。
    static let pulse: Double = 1.8
    /// 会中悬浮过渡:把手拉出/收回、面板位移与尺寸(契约 320–420ms)和淡入淡出、
    /// 点名亮边明暗(契约 350–500ms)取同一时长,几何与亮度共用一条进度。
    static let presenceTransition: Double = 0.4
    /// 会中悬浮:减少动态效果时只保留的短淡入淡出。
    static let presenceReducedFade: Double = 0.15
    /// 会中悬浮:点名亮边上高光完整行进一圈(契约约 6s)。
    static let presenceHighlight: Double = 6
  }

  /// 驾驶舱整理区话题块层级(2026-08-09 P3 定:会上余光扫屏,第一眼必须落在当前话题)。
  /// 2026-11-11 起画法按设计系统 v1「板块隔离」:进行中的话题块是浅井(浅色 paper-2、深色 paper-3),
  /// 旧话题 calm 只把标题降一档,不再用墨青左缘、描边与投影。
  /// standard = 会议库留痕页的盒子,视觉不变。
  enum CardTier {
    case standard
    case focus
    case calm

    var titleColor: SwiftUI.Color {
      self == .calm ? Tokens.Color.ink2 : Tokens.Color.ink
    }
  }

  enum Layout {
    static let windowMinWidth: CGFloat = 1_040
    static let windowMinHeight: CGFloat = 640
    /// 驾驶舱 A+C 混搭确定性布局(2026-08-19 契约,替代 07-31 左栏转写三栏):
    /// AppShell 图标轨之外：定高此刻舞台 168 + 弹性整理区(≥520) + 定宽右栏 332 +
    /// 定高转写细条 28;转写抽屉(240)是 overlay、不参与 flex,窗口最小宽因此
    /// 收成单一档 920,不再随转写展开两档跳变。
    /// 禁用 HSplitView 不变:它自记忆栏宽、不随窗口重排,三轮实测把右栏顶出窗外/
    /// 内容居中裁边;定宽+弹性在任何窗宽下总和恒等于容器宽,溢出在数学上不可能。
    /// 驾驶舱主区最小宽，图标轨在 AppShell 另计。
    /// 旧的 920/1220 两档跳变随左栏转写一起撤销:抽屉是 overlay,展开不吃宽度。
    static let cockpitMinWidth: CGFloat = 920
    static let nowStageHeight: CGFloat = 168
    static let transcriptStripHeight: CGFloat = 28
    static let transcriptDrawerHeight: CGFloat = 240
    static let dashboardSidebarWidth: CGFloat = 332
    static let nowPaneMinFraction: CGFloat = 0.35
    static let nowPaneIdealFraction: CGFloat = 0.40
    static let nowPaneMaxFraction: CGFloat = 0.50

    /// 主窗工具栏高度。
    static let toolbarHeight: CGFloat = 42
    // 会议库两栏(2026-08-09 只收常量:三栏契约禁的是驾驶舱 HSplitView,
    // 库列表/详情保留系统分割器,替换属结构工作、不在清账范围)。
    static let libraryListMinWidth: CGFloat = 240
    static let libraryListIdealWidth: CGFloat = 286
    static let libraryListMaxWidth: CGFloat = 360
    /// 会议库列表行高(P4 密度 40pt;2026-08-21 批3 双行仍用此档):
    /// 上行标题+日期时长,下行徽章。
    static let libraryRowHeight: CGFloat = 40
    static let libraryDetailMinWidth: CGFloat = 460
    /// 库行日期时长列下限宽(批3-C;2026-08-21 批3 改到上行右对齐,不再跟徽章抢宽)。
    static let libraryRowDateWidth: CGFloat = 118
    /// 客户 chip 上限宽(原行内 88 直写收编,2026-08-21 批3)。
    static let libraryRowClientChipMaxWidth: CGFloat = 88
    /// 文档区内容限宽:阅读舒适行长,超过后回扫成本陡增。
    static let typedSummaryContentWidth: CGFloat = 780
    /// 阅读面正文限宽(2026-08-20 批1 收编五处 760 直写后与 typedSummaryContentWidth
    /// 并档到 780——详情页各页签行长自此同宽;对行长敏感可单独 revert 本行回 760)。
    static let readingContentWidth: CGFloat = typedSummaryContentWidth
    /// 核对工作台内容限宽/摘录列宽(批1 收编)。
    static let workbenchContentWidth: CGFloat = 860
    static let workbenchExcerptWidth: CGFloat = 280
    /// 结论带主角左缘(2026-08-21 批5,与列表选中左缘同宽 3pt)。
    static let accentEdgeWidth: CGFloat = 3
    static let historyContentWidth: CGFloat = 720
    /// 空态文案限宽(会议库/类型化卡片/纪要文档三处共用)。
    static let emptyStateContentWidth: CGFloat = 420
    /// 会中悬浮纵向卡片(C)与独立强提醒卡宽度。高度按内容:名字区/暂停条出现才增高,
    /// 动态总结只在固定行数内更新,不改变面板几何。
    static let compactOverlayWidth: CGFloat = 408
    static let sourcePopoverWidth: CGFloat = 322
    static let chapterDirectoryWidth: CGFloat = 300
  }
}

extension SwiftUI.Color {
  init(light: UInt32, dark: UInt32) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        let best = appearance.bestMatch(from: [.aqua, .darkAqua])
        return NSColor(hex: best == .darkAqua ? dark : light)
      })
  }
}

extension NSColor {
  fileprivate convenience init(hex: UInt32) {
    let red = CGFloat((hex & 0xff_0000) >> 16) / 255
    let green = CGFloat((hex & 0x00_ff00) >> 8) / 255
    let blue = CGFloat(hex & 0x00_00ff) / 255
    self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
  }
}

/// 会议内容阅读缩放：默认 100%，工具栏可在五档之间逐级或直接选择。
///
/// `standard` / `large` 是已经写进用户偏好的旧 raw value，分别继续解释为 100% / 120%；
/// 新增档位使用百分比本身作稳定值，不迁移也不重写旧偏好。
public enum TextScale: String, CaseIterable, Identifiable, Sendable {
  case standard
  case percent110 = "110"
  case large
  case percent130 = "130"
  case percent140 = "140"

  public static let defaultsKey = "justsaid.textScale"

  public var id: String { rawValue }

  public var percentage: Int {
    switch self {
    case .standard: return 100
    case .percent110: return 110
    case .large: return 120
    case .percent130: return 130
    case .percent140: return 140
    }
  }

  public var displayName: String { "\(percentage)%" }

  public var previous: TextScale? {
    guard let index = Self.allCases.firstIndex(of: self), index > Self.allCases.startIndex else {
      return nil
    }
    return Self.allCases[Self.allCases.index(before: index)]
  }

  public var next: TextScale? {
    guard
      let index = Self.allCases.firstIndex(of: self),
      index < Self.allCases.index(before: Self.allCases.endIndex)
    else {
      return nil
    }
    return Self.allCases[Self.allCases.index(after: index)]
  }

  public static func persisted(_ rawValue: String?) -> TextScale {
    rawValue.flatMap(Self.init(rawValue:)) ?? .standard
  }

  public func size(_ base: CGFloat) -> CGFloat {
    base * CGFloat(percentage) / 100
  }
}

private struct TextScaleKey: EnvironmentKey {
  static let defaultValue: TextScale = .standard
}

extension EnvironmentValues {
  public var textScale: TextScale {
    get { self[TextScaleKey.self] }
    set { self[TextScaleKey.self] = newValue }
  }
}

extension View {
  /// 三档阴影（ui-spec §3.6）：`level` 对应 sh-1/2/3。
  func tokenShadow(_ level: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat)) -> some View {
    shadow(color: level.color, radius: level.radius, x: 0, y: level.y)
  }
}

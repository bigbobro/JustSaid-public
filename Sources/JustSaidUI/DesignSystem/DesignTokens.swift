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

    // 墨青（强调，V1）
    static let ac = V1.Color.accent
    static let acSoft = V1.Color.accentSoft
    static let acLine = V1.Color.accent.opacity(0.45)

    // 语义（V9）
    static let me = V1.Color.me

    /// 卡内小件：浅色 paper2，深色 paper3。
    static let cardWash = SwiftUI.Color(light: V1.Color.paper2, dark: V1.Color.paper3)

    /// 悬停描边(2026-08-20 批1 由 5 处 ink4.opacity(0.5) 散写收编)。
    static let hoverStroke = ink4.opacity(0.5)

    static let warn = V1.Color.warn

    /// 骨架屏微光在深色下用 paper-3，避免扫过一道白光。
    static let shimmer = SwiftUI.Color(light: V1.Color.raised, dark: V1.Color.paper3)
  }

  enum Radius {
    static let control = V1.Radius.sm
    static let chip = V1.Radius.xs
    static let widget = V1.Radius.md
  }

  enum Spacing {
    /// 微距：徽标/胶囊内的 1–3pt 级微调。
    static let hairline = V1.Space.s3xs
    static let xxs = V1.Space.s2xs
    static let xs = V1.Space.xs
    static let xsm = V1.Space.xs
    static let md = V1.Space.md
    static let xl = V1.Space.md
    static let lg = V1.Space.lg
    static let xxl = V1.Space.lg
  }

  enum FontSize {
    static let body = V1.Text.body.size

    /// 行内记号字(精/纪记号等 40pt 行内的字母记号)。
    static let glyphTiny: CGFloat = 8
    /// 最小注记。
    static let micro = V1.Text.micro.size
    /// 徽章/时间码。
    static let badge = V1.Text.micro.size
    /// 说明/元信息。
    static let caption = V1.Text.micro.size
    /// 标准控件字。
    static let ui = V1.Text.micro.size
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
    /// BreathingDots 单点呼吸周期。
    static let breath: Double = 1.15
    /// BreathingDots 三点依次延迟。与 `listShift` 同值但语义不同(一个是时长、
    /// 一个是错峰步长),照 FontSize 的既有做法分开立档、不合并。
    static let breathStagger: Double = 0.16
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
  }

  enum Layout {
    static let windowMinWidth: CGFloat = 1_040
    static let windowMinHeight: CGFloat = 640
    /// 驾驶舱主区最小宽，图标轨在 AppShell 另计。转写展开只改变阅读列内的高度。
    static let cockpitMinWidth: CGFloat = 920

    /// 主窗工具栏高度。
    static let toolbarHeight: CGFloat = 42
    /// 文档区内容限宽:阅读舒适行长,超过后回扫成本陡增。
    static let typedSummaryContentWidth: CGFloat = 780
    /// 阅读面正文限宽(2026-08-20 批1 收编五处 760 直写后与 typedSummaryContentWidth
    /// 并档到 780——详情页各页签行长自此同宽;对行长敏感可单独 revert 本行回 760)。
    static let readingContentWidth: CGFloat = typedSummaryContentWidth
    /// 会中悬浮纵向卡片(C)与独立强提醒卡宽度。高度按内容:名字区/暂停条出现才增高,
    /// 动态总结只在固定行数内更新,不改变面板几何。
    static let compactOverlayWidth: CGFloat = 408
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
  /// 一层投影，取 `V1.Shadow` 的值。
  func tokenShadow(_ level: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat)) -> some View {
    shadow(color: level.color, radius: level.radius, x: 0, y: level.y)
  }
}

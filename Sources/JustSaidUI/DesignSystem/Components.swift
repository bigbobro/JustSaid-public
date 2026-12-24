import AppKit
import SwiftUI

/// SwiftUI's accessibility tree is not materialized by the headless verification executable on
/// every macOS release. Keep the real accessibility identifier and mirror it onto an invisible
/// AppKit view so UIHierarchyVerification can inspect the conditional, rendered subtree.
private struct RuntimeAccessibilityMarker: NSViewRepresentable {
  let identifier: String
  var hitCount: Int? = nil
  var label: String? = nil

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    configure(view)
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    configure(nsView)
  }

  private func configure(_ view: NSView) {
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
    view.setAccessibilityElement(false)
    if let hitCount { view.setAccessibilityValue(hitCount) }
    // 每次都按当前值写：取消选中这类传 nil 的更新要清掉上一次的标签，否则探针读到过期的 "selected"。
    view.setAccessibilityLabel(label)
  }
}

/// 只在运行时探针开启时安装。不另设 contentShape,让窗口鼠标事件检验视图自己的命中区域。
private struct RuntimeHitRegionProbe: ViewModifier {
  let identifier: String
  @State private var hitCount = 0

  func body(content: Content) -> some View {
    content
      .simultaneousGesture(TapGesture().onEnded { hitCount += 1 })
      .background(
        RuntimeAccessibilityMarker(identifier: identifier, hitCount: hitCount)
          .allowsHitTesting(false)
      )
  }
}

/// 探针标记只在验证进程里挂。
///
/// 这个标记在每个被标记的元素背后塞一个真的 `NSView`——验证工具遍历 NSView 树读
/// `view.identifier` 找元素,靠的就是它。但在发布的 App 里它是纯负担:会议库一行有
/// 十来个标记,可视区十几行,于是每一帧滚动都要布局上百个桥接过来的 AppKit 视图。
/// owner 2026-09-20 报的「滚动阻滞感」就是它:采样里没有任何热点,开销弥散在
/// `PlatformViewRepresentableAdaptor` 与 NSView 布局的几百个小函数里;把行内容换成
/// 一行纯文字(零标记)立刻就顺,而逐个摘掉菜单、浮层、tooltip 都只好一点点。
///
/// SwiftUI 自己的 `accessibilityIdentifier` 一直保留,无障碍与系统工具不受影响。
/// 需要在 App 里开探针时设 `JUSTSAID_UI_PROBES=1`。
private let runtimeAccessibilityProbesEnabled: Bool = {
  if let value = ProcessInfo.processInfo.environment["JUSTSAID_UI_PROBES"] {
    return value != "0"
  }
  // 验证目标是独立可执行文件,没有 App 的 bundle id,默认开。
  return Bundle.main.bundleIdentifier != "com.justsaid.app"
}()

extension View {
  /// 圆点中心对齐首行大写字母的中线，随正文字号缩放。
  func firstLineBullet(fontSize: CGFloat) -> some View {
    let halfCapHeight = NSFont.systemFont(ofSize: fontSize).capHeight / 2
    return alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + halfCapHeight }
  }

  @ViewBuilder
  func runtimeAccessibilityIdentifier(
    _ identifier: String, tracksHitRegion: Bool = false, probeLabel: String? = nil
  ) -> some View {
    if runtimeAccessibilityProbesEnabled {
      if tracksHitRegion {
        accessibilityIdentifier(identifier)
          .modifier(RuntimeHitRegionProbe(identifier: identifier))
      } else {
        accessibilityIdentifier(identifier)
          .background(
            RuntimeAccessibilityMarker(identifier: identifier, label: probeLabel)
              .allowsHitTesting(false)
          )
      }
    } else {
      accessibilityIdentifier(identifier)
    }
  }
}

/// 提示条的统一外壳。四级共用一个形状,只换底色与图标色(设计系统「提示」一节那张表)。
///
/// 2026-09-20 从截图装置里看出来必须有它:同一个警示级,闲聊中有⚠、麦克风暂停有麦克风图标,
/// 而走 `DegradedBanner` 的五条(采集路、麦克风回落、速记引擎、排除写入、部分录音)
/// **一个图标都没有**;信息级用的是绿底绿勾,不是分级表里的 paper-2 + accent;
/// 而且每条都通栏铺满、彼此不留缝,堆三条就是一块砖。
///
/// 形状对齐设计系统的 `.ntc`:圆角块、左右留白、条与条之间有缝——它们是并列的几件事,
/// 不是一段连续的色带。
public enum NoticeLevel: Sendable {
  case interrupt
  case warn
  case info
  case hint

  var background: SwiftUI.Color {
    switch self {
    case .interrupt: return Tokens.V1.Color.rec
    case .warn: return Tokens.V1.Color.warnSoft
    case .info, .hint: return Tokens.V1.Color.paper2
    }
  }

  var iconColor: SwiftUI.Color {
    switch self {
    case .interrupt: return Tokens.V1.Color.onRec
    case .warn: return Tokens.V1.Color.warn
    case .info: return Tokens.V1.Color.accent
    case .hint: return Tokens.V1.Color.ink3
    }
  }

  var textColor: SwiftUI.Color {
    self == .interrupt ? Tokens.V1.Color.onRec : Tokens.V1.Color.ink
  }
}

/// 提示条的两档疏密。`.regular` 是页面级提示；`.compact` 给表单里、栏里的细带
/// （`type-meta`、`radius-sm`、`control-h-sm`，ui-polish E-05）。
public enum NoticeDensity: Sendable {
  case regular
  case compact
}

/// 正文一律 `color-ink`，只有图标带级别色。条和所在的列同宽，左右边距由放它的页面给。
///
/// 常规档：文字折行，动作跟在文字后面隔 `space-md`，这一行放不下就整颗换到下一行；
/// 动作都是 26 高，调用处只选描边（第一个）或安静（第二个）。打断级是标题和原因两行。
/// 紧凑档不换行、最宽 `notice-max-w`，栏内可用 `actionsBelowText` 将操作移到正文下方，与正文左缘对齐。
public struct NoticeShell<Trailing: View>: View {
  let level: NoticeLevel
  let systemImage: String
  let text: String
  let detail: String?
  let density: NoticeDensity
  let actionsBelowText: Bool
  let actionsAtEdge: Bool
  let edgeToEdge: Bool
  let onClose: (() -> Void)?
  @ViewBuilder var trailing: () -> Trailing

  /// `actionsAtEdge` 只管紧凑档：动作贴条的右缘，文字占满其余宽度。
  /// `edgeToEdge` 只给会中的打断条：整宽压在首行下面，不留圆角。
  /// `onClose` 只管常规档：条的右端加一枚 ×。只给已经发生、用户看过就够的事。
  public init(
    level: NoticeLevel,
    systemImage: String,
    text: String,
    detail: String? = nil,
    density: NoticeDensity = .regular,
    actionsBelowText: Bool = false,
    actionsAtEdge: Bool = false,
    edgeToEdge: Bool = false,
    onClose: (() -> Void)? = nil,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.level = level
    self.systemImage = systemImage
    self.text = text
    self.detail = detail
    self.density = density
    self.actionsBelowText = actionsBelowText
    self.actionsAtEdge = actionsAtEdge
    self.edgeToEdge = edgeToEdge
    self.onClose = onClose
    self.trailing = trailing
  }

  public var body: some View {
    Group {
      if density == .compact { compactRow } else { regularRow }
    }
    .background(level.background, in: RoundedRectangle(cornerRadius: cornerRadius))
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }

  private var cornerRadius: CGFloat {
    if edgeToEdge { return 0 }
    return density == .compact ? Tokens.V1.Radius.sm : Tokens.V1.Radius.md
  }

  private var regularRow: some View {
    HStack(alignment: .top, spacing: NoticeMetrics.iconSpacing) {
      icon(Tokens.V1.Text.body)
        // 图标占固定宽，条外的展开内容和「还有 N 条提示」按 `NoticeMetrics.textInset` 对齐文字。
        .frame(width: NoticeMetrics.iconWidth, height: Tokens.V1.Size.controlSm)
      // 打断级的标题和原因是一件，动作跟在它后面。
      NoticeFlow(messageCount: level == .interrupt || detail == nil ? 1 : 2) {
        if level == .interrupt {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
            Text(text).font(Tokens.V1.Text.strong.font)
            if let detail { Text(detail).font(Tokens.V1.Text.meta.font) }
          }
          .padding(.vertical, Tokens.V1.Space.s2xs)
        } else {
          Text(text)
          if let detail {
            Text(detail).font(Tokens.V1.Text.meta.font).foregroundStyle(level.textColor.opacity(0.7))
          }
        }
        trailing().environment(\.v1ControlHeight, Tokens.V1.Size.controlSm)
      }
      if let onClose {
        Spacer(minLength: 0)
        Button(action: onClose) {
          Image(systemName: "xmark").font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm).tint(level.textColor))
        .help("关闭")
        .accessibilityLabel("关闭")
        .runtimeAccessibilityIdentifier("notice.close")
      }
    }
    .font(Tokens.V1.Text.body.font)
    .foregroundStyle(level.textColor)
    .padding(.horizontal, edgeToEdge ? Tokens.V1.Space.lg : NoticeMetrics.padding)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.noticeMinHeight, alignment: .leading)
    // 所在的列高度不够时，让正文去缩，条不能压扁。
    .fixedSize(horizontal: false, vertical: true)
  }

  private var compactRow: some View {
    HStack(alignment: actionsBelowText ? .firstTextBaseline : .center, spacing: Tokens.V1.Space.xs) {
      icon(Tokens.V1.Text.meta)
      if actionsBelowText {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          compactMessage
          trailing()
        }
      } else if actionsAtEdge {
        compactMessage.layoutPriority(1)
        Spacer(minLength: 0)
        HStack(spacing: Tokens.V1.Space.xs) { trailing() }.fixedSize()
      } else {
        compactMessage
        // 内边距加在按钮组外面:直接挂在多颗按钮上会每颗各加一份,按钮之间也成了 space-md。
        // 字到第一颗 space-md,按钮之间仍是行内间距(收尾修补,#492 评审实测 12 变 16)。
        if Trailing.self != EmptyView.self {
          HStack(spacing: Tokens.V1.Space.xs) { trailing() }
            .padding(.leading, Tokens.V1.Space.md - Tokens.V1.Space.xs)
        }
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .padding(.horizontal, Tokens.V1.Space.xs)
    .padding(.vertical, Tokens.V1.Space.s2xs)
    .frame(
      maxWidth: Tokens.V1.Size.readingMeasure, minHeight: Tokens.V1.Size.controlSm,
      alignment: .leading)
  }

  @ViewBuilder private var compactMessage: some View {
    Text(text)
      .foregroundStyle(level.textColor)
      .fixedSize(horizontal: false, vertical: true)
    if let detail {
      Text(detail)
        .foregroundStyle(level.textColor.opacity(0.7))
        .fixedSize()
    }
  }

  private func icon(_ style: Tokens.V1.TextStyle) -> some View {
    Image(systemName: systemImage)
      .font(.system(size: style.size))
      .foregroundStyle(level.iconColor)
      .accessibilityHidden(true)
  }
}

/// 常规档提示条的几何。
enum NoticeMetrics {
  static let padding = Tokens.V1.Space.sm
  static let iconWidth = Tokens.V1.Size.railIcon
  static let iconSpacing = Tokens.V1.Space.xs
  /// 条的左缘到文字左缘。
  static let textInset = padding + iconWidth + iconSpacing
}

extension HorizontalAlignment {
  private enum NoticeText: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.leading] }
  }

  /// 提示条里一件东西的字从哪儿开始。没有框的按钮自带内距，字比左缘靠里。
  static let noticeText = HorizontalAlignment(NoticeText.self)
}

/// 提示条里的文字和动作：从左往右排，这一行剩下的宽放不下就整件换到下一行；
/// 只有自己就比整行宽的（长文字）才折行。
private struct NoticeFlow: Layout {
  /// 前几件是文字；第一颗动作离文字 `space-md`，其余间隔 `space-sm`。
  let messageCount: Int

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
    return CGSize(
      width: rows.map(\.width).max() ?? 0,
      height: rows.map(\.height).reduce(0, +) + CGFloat(max(0, rows.count - 1)) * Tokens.V1.Space.xs)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for row in rows(width: bounds.width, subviews: subviews) {
      for item in row.items {
        subviews[item.index].place(
          at: CGPoint(x: bounds.minX + item.x, y: y + row.height / 2), anchor: .leading,
          proposal: ProposedViewSize(item.size))
      }
      y += row.height + Tokens.V1.Space.xs
    }
  }

  private struct Row {
    var items: [(index: Int, x: CGFloat, size: CGSize)] = []
    var width: CGFloat = 0
    /// 单行文字也按 26 高的控件排，图标、文字和按钮才在同一中线。
    var height: CGFloat = Tokens.V1.Size.controlSm
  }

  private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows = [Row()]
    for index in subviews.indices {
      let ideal = subviews[index].sizeThatFits(.unspecified)
      let textInset = subviews[index].dimensions(in: .unspecified)[.noticeText]
      let gap = index == messageCount ? Tokens.V1.Space.md : Tokens.V1.Space.sm
      var x = rows[rows.count - 1].items.isEmpty ? 0 : rows[rows.count - 1].width + gap
      if x > 0, x + ideal.width > width {
        rows.append(Row())
        x = -textInset
      }
      let size =
        ideal.width > width
        ? subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
      rows[rows.count - 1].items.append((index, x, size))
      rows[rows.count - 1].width = x + size.width
      // 折行文字上下各补一点，第一行仍和图标、和单行时同一中线。
      let inset = max(0, Tokens.V1.Size.controlSm - ideal.height)
      rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height + inset)
    }
    return rows
  }
}

/// 页面上并列的几条提示：条间 `space-xs`。一条都没有时不占位；有时上面留 4、下面留 8。
struct NoticeStack: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let heights = heights(width: proposal.width, subviews: subviews).filter { $0 > 0 }
    guard !heights.isEmpty else { return CGSize(width: proposal.width ?? 0, height: 0) }
    let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    return CGSize(
      width: width,
      height: Tokens.V1.Space.s2xs + heights.reduce(0, +)
        + CGFloat(heights.count) * Tokens.V1.Space.xs)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY + Tokens.V1.Space.s2xs
    for (subview, height) in zip(subviews, heights(width: bounds.width, subviews: subviews)) {
      subview.place(
        at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
      if height > 0 { y += height + Tokens.V1.Space.xs }
    }
  }

  private func heights(width: CGFloat?, subviews: Subviews) -> [CGFloat] {
    subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
  }
}

/// 中性级提示条的外壳(设计系统 README 第 75 行)。
///
/// 和警示级(`DegradedBanner`)的区别只有一件事:**它不喊。**
/// `color-paper-2` 底 + `color-ink-3` 图标,不用警示色。
///
/// 为什么值得单独一层:语言错配这类提示「只提示、不自动改」,而且一场会里几乎必然
/// 出现一次。它要是和「采集路停摆」「排除写入失败」同色,人很快就学会忽略黄条——
/// 真正会丢内容的那几条跟着一起被稀释(README「状态说实话」与「不喊」)。
/// 2026-09-20 之前这两条一直画成警示色,是代码没跟上自己的设计系统。
public struct HintBanner<Trailing: View>: View {
  let systemImage: String
  let text: String
  @ViewBuilder var trailing: () -> Trailing

  /// public 是为了截图装置能把十三种提示摆在一起给 owner 看 —— 不这样他就得自己去
  /// 制造「录制中且检测到语言错配」这种状态才能验分级对不对。
  public init(
    systemImage: String,
    text: String,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.systemImage = systemImage
    self.text = text
    self.trailing = trailing
  }

  public var body: some View {
    NoticeShell(level: .hint, systemImage: systemImage, text: text, trailing: trailing)
      .runtimeAccessibilityIdentifier("notice.hint")
  }
}

/// 降级提示细带（ui-spec §6）：墨黄底 + 可选“重试”，已有内容全部保留不清空。
/// 总结不可用（云端失败）与速记引擎异常共用同一视觉语言，只是挂载位置不同。
public struct DegradedBanner: View {
  let text: String
  var retryAction: (() -> Void)?
  /// 「重试」的运行时探针标识。只有真的画出按钮时才挂,验证据此断言
  /// "散会后不存在按下无反应的重试"。
  var retryIdentifier: String?
  /// 没有可点的重试、但确实有一轮正在飞时显示的只读说明（如「重试中…」）。
  var trailingNote: String?

  /// 同 HintBanner:public 是给截图装置用的。
  public init(
    text: String,
    retryAction: (() -> Void)? = nil,
    retryIdentifier: String? = nil,
    trailingNote: String? = nil
  ) {
    self.text = text
    self.retryAction = retryAction
    self.retryIdentifier = retryIdentifier
    self.trailingNote = trailingNote
  }

  public var body: some View {
    // 图标是 2026-09-20 补的:在此之前走这条路的五种警示(采集路、麦克风回落、
    // 速记引擎、排除写入、部分录音)一个图标都没有,而同一级的闲聊中与麦克风暂停有,
    // 同一级长出两种脸。
    NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: text) {
      if let retryAction {
        retryButton(retryAction)
      } else if let trailingNote {
        Text(trailingNote)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fontWeight(.semibold)
      }
    }
  }

  @ViewBuilder
  private func retryButton(_ action: @escaping () -> Void) -> some View {
    let button = Button("重试", action: action)
      .buttonStyle(.v1Outline)
    if let retryIdentifier {
      button.runtimeAccessibilityIdentifier(retryIdentifier)
    } else {
      button
    }
  }
}

/// 循环动画(微光、脉冲点、三点呼吸、录制扫光)的走帧间隔。
///
/// 这几种循环动画都用 `TimelineView(.animation(minimumInterval:paused:))` 按时刻算这一帧的样子:
/// 不动的时候 `paused`,一帧都不画;视图离开界面树就停。不用 `onAppear` 里起一个
/// `repeatForever`:那样起了就停不掉,而且只在出现那一刻看一次闸门(long-meeting-perf 票 08:
/// 散会后舞台留着的三点呼吸让主窗一直重画,空闲 CPU 55%~65%)。
let loopAnimationFrameInterval: TimeInterval = 1.0 / 30.0

/// 往返一轮的进度:0 → 1 → 0,单程 `duration` 秒,两端缓入缓出。`delay` 让几颗点错峰。
func loopPingPongProgress(at date: Date, duration: Double, delay: Double = 0) -> Double {
  let position = (date.timeIntervalSinceReferenceDate - delay) / duration
  let cycle = position - 2 * (position / 2).rounded(.down)
  let linear = cycle < 1 ? cycle : 2 - cycle
  return linear * linear * (3 - 2 * linear)
}

/// 骨架屏微光：1.5s/轮横扫（ui-spec §4）。开启系统“减弱动态效果”时降级为静态浅灰块。
struct ShimmerLine: View {
  var widthFraction: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width * widthFraction
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: Tokens.Radius.chip).fill(Tokens.Color.line2)
        if !reduceMotion {
          TimelineView(.animation(minimumInterval: loopAnimationFrameInterval)) { context in
            let period = Tokens.Motion.shimmer
            let phase =
              context.date.timeIntervalSinceReferenceDate
              .truncatingRemainder(dividingBy: period) / period
            RoundedRectangle(cornerRadius: Tokens.Radius.chip)
              .fill(
                LinearGradient(
                  colors: [.clear, Tokens.Color.shimmer.opacity(0.85), .clear],
                  startPoint: .leading,
                  endPoint: .trailing
                )
              )
              .frame(width: max(width * 0.5, 1))
              .offset(x: -width * 0.5 + phase * width * 1.5)
          }
        }
      }
      .frame(width: width, alignment: .leading)
      .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.chip))
    }
    .frame(height: 10)
    .accessibilityHidden(true)
  }
}

/// 「正在归纳新话题…」下面的三行骨架，用于整理区末端表示慢通道正在生成下一个话题块。
/// 2026-11-11 起整理区话题块平铺（设计系统「板块隔离」），骨架随之不再自带卡底、描边与投影，
/// 只留三行微光，直接落在纸面上。
struct SkeletonCard: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      ShimmerLine(widthFraction: 0.86)
      ShimmerLine(widthFraction: 0.68)
      ShimmerLine(widthFraction: 0.44)
    }
  }
}

/// 脉冲圆点：录制中指示灯共用，1.8s ease-in-out。舞台「当前正在聊」旁那颗用它的静止画法（`isPulsing: false`）。
struct PulsingDot: View {
  var color: Color
  var size: CGFloat = 7
  var haloColor: Color?
  /// false 时画同一颗点但**不呼吸**(2026-08-21 走查 N-5):脉冲的语义是「这里正在发生事情」,
  /// 空闲态还在呼吸就是拿动效撒谎。默认 true = 既有调用点行为不变。
  var isPulsing = true
  /// 闸门随时生效:`isPulsing` 变 false 当场停下(画实心点),变 true 当场开始呼吸。
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let animates = isPulsing && !reduceMotion
    TimelineView(.animation(minimumInterval: loopAnimationFrameInterval, paused: !animates)) {
      context in
      Circle()
        .fill(color)
        .frame(width: size, height: size)
        .background(alignment: .center) {
          if let haloColor {
            Circle().fill(haloColor).frame(width: size + 7, height: size + 7)
          }
        }
        .opacity(
          animates
            ? 1 - 0.7 * loopPingPongProgress(at: context.date, duration: Tokens.Motion.pulse) : 1)
    }
    .accessibilityHidden(true)
  }
}

/// 「AI 分析中」三点呼吸：`Motion.breath` 循环，依次延迟 `Motion.breathStagger`。
struct BreathingDots: View {
  var color: Color = Tokens.Color.ac
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: loopAnimationFrameInterval, paused: reduceMotion)) {
      context in
      HStack(spacing: Tokens.Spacing.hairline) {
        ForEach(0..<3, id: \.self) { index in
          let lift =
            reduceMotion
            ? 1
            : loopPingPongProgress(
              at: context.date, duration: Tokens.Motion.breath,
              delay: Double(index) * Tokens.Motion.breathStagger)
          Circle()
            .fill(color)
            .frame(width: 3.5, height: 3.5)
            .opacity(reduceMotion ? 1 : 0.3 + 0.7 * lift)
            .offset(y: reduceMotion ? 0 : -2.5 * lift)
        }
      }
    }
    .accessibilityHidden(true)
  }
}

/// 纯文字动作按钮的悬停态:没有描边 chrome 的文字按钮(横幅动作、行内「重试」)
/// 扫过加下划线,120ms easeOut,按压降不透明度——下划线不增布局尺寸,
/// 横幅高度断言不受影响。有 chrome 的用 V1 按钮,纯文字的用这个。
struct TextActionHoverStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    HoverBody(configuration: configuration)
  }

  private struct HoverBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isHighlighted: Bool { isHovering && isEnabled }

    var body: some View {
      configuration.label
        .modifier(DisabledInk())
        .underline(isHighlighted)
        .opacity(configuration.isPressed ? 0.7 : 1)
        .onHover { isHovering = $0 }
        .animation(
          reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHighlighted)
    }
  }
}

extension ButtonStyle where Self == TextActionHoverStyle {
  static var textAction: TextActionHoverStyle { TextActionHoverStyle() }
}

/// 图标按钮悬停态:扫过颜色加深一档(ink3→ink,DictionarySettingsView 手写先例的
/// 组件化),120ms easeOut;禁用态不加亮——不可点的东西亮起来是撒谎。
struct IconHoverButtonStyle: ButtonStyle {
  var base: Color = Tokens.Color.ink3
  var hover: Color = Tokens.Color.ink

  func makeBody(configuration: Configuration) -> some View {
    HoverBody(configuration: configuration, base: base, hover: hover)
  }

  private struct HoverBody: View {
    let configuration: ButtonStyleConfiguration
    let base: Color
    let hover: Color

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isHighlighted: Bool { isHovering && isEnabled }

    var body: some View {
      configuration.label
        .foregroundStyle(.control(isHighlighted ? hover : base))
        .opacity(configuration.isPressed ? 0.7 : 1)
        .onHover { isHovering = $0 }
        .animation(
          reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHighlighted)
    }
  }
}

extension ButtonStyle where Self == IconHoverButtonStyle {
  static var iconHover: IconHoverButtonStyle { IconHoverButtonStyle() }
}

/// 行级悬停底洗(列表行/目录行):扫过铺一层 line2 底,120ms easeOut。
/// 只加背景、不动内容布局;行内 padding 由行自己持有。
private struct HoverRowBackgroundModifier: ViewModifier {
  var cornerRadius: CGFloat = Tokens.Radius.widget

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovering = false

  func body(content: Content) -> some View {
    content
      .background(
        RoundedRectangle(cornerRadius: cornerRadius)
          .fill(isHovering ? Tokens.Color.line2 : .clear)
      )
      .onHover { isHovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHovering)
  }
}

extension View {
  func hoverRowBackground(cornerRadius: CGFloat = Tokens.Radius.widget) -> some View {
    modifier(HoverRowBackgroundModifier(cornerRadius: cornerRadius))
  }
}

/// 悬停描边(自带**不透明底**的小件用,2026-08-21 走查 P-7):扫过在原描边之上再叠一圈
/// `hoverStroke`,120ms easeOut。`hoverRowBackground` 在这类件上看不见——件自己的
/// 不透明底(cardWash / surface2 / acSoft)把行级洗色整个盖住了。
/// 静止态叠的是 `Color.clear`,不改任何像素。
private struct HoverStrokeOutlineModifier: ViewModifier {
  var cornerRadius: CGFloat

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovering = false

  func body(content: Content) -> some View {
    content
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius)
          .stroke(isHovering ? Tokens.Color.hoverStroke : Color.clear, lineWidth: 1)
      )
      .onHover { isHovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHovering)
  }
}

extension View {
  func hoverStrokeOutline(cornerRadius: CGFloat = Tokens.Radius.control) -> some View {
    modifier(HoverStrokeOutlineModifier(cornerRadius: cornerRadius))
  }
}

public enum HorizontalOverflowGeometry {
  public static let minimumThumbWidth: CGFloat = 36

  public static func clampedOffset(_ offset: CGFloat, maxOffset: CGFloat) -> CGFloat {
    min(maxOffset, max(0, offset))
  }

  public static func thumbWidth(
    trackWidth: CGFloat,
    containerWidth: CGFloat,
    contentWidth: CGFloat
  ) -> CGFloat {
    let ratio = contentWidth > 0 ? min(1, max(0.12, containerWidth / contentWidth)) : 1
    return min(trackWidth, max(minimumThumbWidth, trackWidth * ratio))
  }

  public static func dragTarget(
    location: CGFloat,
    thumbWidth: CGFloat,
    trackWidth: CGFloat,
    maxOffset: CGFloat
  ) -> CGFloat {
    let travel = max(0, trackWidth - thumbWidth)
    guard travel > 0 else { return 0 }
    let progress = (location - thumbWidth / 2) / travel
    return maxOffset * min(1, max(0, progress))
  }

  public static func pageTarget(
    offset: CGFloat,
    maxOffset: CGFloat,
    containerWidth: CGFloat,
    direction: CGFloat
  ) -> CGFloat {
    let page = max(minimumThumbWidth, containerWidth * 0.8)
    return clampedOffset(offset + direction * page, maxOffset: maxOffset)
  }
}

/// 应用拥有的局部横向溢出视口。系统滚动条仍关闭，但只有内容真正超出容器时才显示
/// 可拖动、可点击且可辅助功能定位的轨道；渐隐只是轨道出现前的次级提示。
struct HorizontalOverflowViewport<Content: View>: View {

  private struct Metrics: Equatable {
    var contentWidth: CGFloat = 0
    var containerWidth: CGFloat = 0
    var offset: CGFloat = 0

    var maxOffset: CGFloat { max(0, contentWidth - containerWidth) }
    var hasOverflow: Bool { maxOffset > 1 }
  }

  let identifier: String
  let fadeColor: Color
  @ViewBuilder let content: () -> Content

  @State private var position = ScrollPosition()
  @State private var metrics = Metrics()

  init(
    identifier: String,
    fadeColor: Color = Tokens.Color.cardWash,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.identifier = identifier
    self.fadeColor = fadeColor
    self.content = content
  }

  var body: some View {
    VStack(spacing: Tokens.Spacing.xxs) {
      ScrollView(.horizontal, showsIndicators: false) {
        content()
          .fixedSize(horizontal: true, vertical: false)
      }
      .scrollPosition($position)
      .onScrollGeometryChange(for: Metrics.self) { geometry in
        Metrics(
          contentWidth: geometry.contentSize.width,
          containerWidth: geometry.containerSize.width,
          offset: geometry.contentOffset.x
        )
      } action: { _, newMetrics in
        updateMetrics(newMetrics)
      }
      .overlay(alignment: .trailing) {
        if metrics.hasOverflow && metrics.offset < metrics.maxOffset - 1 {
          LinearGradient(
            colors: [fadeColor.opacity(0), fadeColor],
            startPoint: .leading,
            endPoint: .trailing
          )
          .frame(width: Tokens.Spacing.xl)
          .allowsHitTesting(false)
        }
      }
      if metrics.hasOverflow {
        overflowRail
      }
    }
    .runtimeAccessibilityIdentifier(identifier)
  }

  private var overflowRail: some View {
    GeometryReader { proxy in
      let trackWidth = max(
        HorizontalOverflowGeometry.minimumThumbWidth,
        proxy.size.width - Tokens.Spacing.xs * 2
      )
      let thumbWidth = HorizontalOverflowGeometry.thumbWidth(
        trackWidth: trackWidth,
        containerWidth: metrics.containerWidth,
        contentWidth: metrics.contentWidth
      )
      let travel = max(0, trackWidth - thumbWidth)
      let thumbOffset =
        metrics.maxOffset > 0
        ? travel * min(1, max(0, metrics.offset / metrics.maxOffset))
        : 0
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Tokens.Color.line2)
          .accessibilityHidden(true)
        Capsule()
          .fill(Tokens.Color.ac)
          .frame(width: thumbWidth)
          .offset(x: thumbOffset)
          .runtimeAccessibilityIdentifier("\(identifier).thumb")
      }
      .frame(width: trackWidth, height: 6)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            let target =
              HorizontalOverflowGeometry.dragTarget(
                location: value.location.x,
                thumbWidth: thumbWidth,
                trackWidth: trackWidth,
                maxOffset: metrics.maxOffset
              )
            position.scrollTo(x: target)
          }
      )
      .padding(.horizontal, Tokens.Spacing.xs)
      .padding(.vertical, Tokens.Spacing.hairline)
      .background(fadeColor.opacity(0.92), in: Capsule())
      .runtimeAccessibilityIdentifier("\(identifier).rail")
      .focusable()
      .onMoveCommand { direction in
        switch direction {
        case .left: movePage(by: -1)
        case .right: movePage(by: 1)
        default: break
        }
      }
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: movePage(by: 1)
        case .decrement: movePage(by: -1)
        @unknown default: break
        }
      }
    }
    .frame(height: 12)
    .accessibilityLabel("横向内容滚动轨道")
    .accessibilityValue(
      metrics.maxOffset > 0
        ? "\(Int((metrics.offset / metrics.maxOffset) * 100))%"
        : "0%"
    )
  }

  private func updateMetrics(_ newMetrics: Metrics) {
    metrics = newMetrics
    let clampedOffset = HorizontalOverflowGeometry.clampedOffset(
      newMetrics.offset,
      maxOffset: newMetrics.maxOffset
    )
    if abs(newMetrics.offset - clampedOffset) > 1 {
      position.scrollTo(x: clampedOffset)
    }
  }

  private func movePage(by direction: CGFloat) {
    let target = HorizontalOverflowGeometry.pageTarget(
      offset: metrics.offset,
      maxOffset: metrics.maxOffset,
      containerWidth: metrics.containerWidth,
      direction: direction
    )
    position.scrollTo(x: target)
  }
}

/// 「图表」章节标记（`.vzt`）。
struct ChapterVisualizationTag: View {
  var body: some View {
    Text("图表")
      .font(.system(size: Tokens.FontSize.micro, weight: .semibold))
      .foregroundStyle(Tokens.Color.ac)
      .padding(.horizontal, Tokens.Spacing.xxs)
      .background(Tokens.Color.acSoft)
      .overlay(RoundedRectangle(cornerRadius: 3).stroke(Tokens.Color.acLine, lineWidth: 1))
      .clipShape(RoundedRectangle(cornerRadius: 3))
  }
}

/// 转写锚点 chip:时钟 SF Symbol + 时间码——「⏱」文本字符的组件化替代
/// (图标一律 SF Symbol 纪律)。悬停描边微亮/色深一档,120ms easeOut;
/// chromeless 变体用于会后笔记行内(无底无框)。
struct TranscriptAnchorChip: View {
  let label: String
  var fontSize: CGFloat = Tokens.FontSize.badge
  var weight: Font.Weight = .medium
  var chromeless = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovering = false

  var body: some View {
    // 时间戳贴卡右内缘的等宽数字,没有时钟图标也没有药丸底。
    // 原来是「⊙ 30:44」加一层 acSoft 底,一张卡里三五个,右边糊成一排小药丸。
    // 悬停才显出可点:加下划线,不再靠底色。
    Text(label)
      .font(Tokens.V1.Text.timecode.font)
      .monospacedDigit()
      .foregroundStyle(Tokens.V1.Color.accent)
      .underline(isHovering)
      .onHover { isHovering = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHovering)
  }
}

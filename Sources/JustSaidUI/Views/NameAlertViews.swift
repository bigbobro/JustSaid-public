import JustSaidCore
import SwiftUI

// MARK: - 名字区

/// 悬浮内容卡、舞台、会议库共用这一个名字区:`color-call` 名字,圆形勾确认,悬停提示「知道了」。
/// 「被点名」全应用只用 `color-call` 一种颜色(ui-polish A-09;原先主窗另有一套
/// 绿底名字条加文字确认)。确认闭包按值捕获当前事件,不会误确认后来到达的点名。
struct NameAlertNameZone: View {
  let event: NameAlertEvent
  let onAcknowledge: (NameAlertEvent.ID) -> Void

  var body: some View {
    let eventID = event.id
    HStack(spacing: Tokens.V1.Space.sm) {
      Image(systemName: "bell")
        .font(.system(size: Tokens.V1.Size.railIcon))
        .foregroundStyle(Tokens.V1.Color.call)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        Text("有人叫你")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
        Text(event.aliasText)
          .font(Tokens.V1.Text.heading.font)
          .foregroundStyle(Tokens.V1.Color.call)
          .lineLimit(2)
          .truncationMode(.tail)
          .fixedSize(horizontal: false, vertical: true)
          .help(event.aliasText)
          .runtimeAccessibilityIdentifier("name-alert.name")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("有人叫你：\(event.aliasText)")
      Button {
        onAcknowledge(eventID)
      } label: {
        Image(systemName: "checkmark")
          .font(.system(size: Tokens.V1.Text.body.size, weight: .bold))
      }
      .buttonStyle(AcknowledgeButtonStyle())
      .help("知道了")
      .accessibilityLabel("知道了，确认这次点名")
      .runtimeAccessibilityIdentifier("name-alert.acknowledge")
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

private struct AcknowledgeButtonStyle: ButtonStyle {
  var strong = false
  func makeBody(configuration: Configuration) -> some View {
    AcknowledgeBody(configuration: configuration, strong: strong)
  }

  private struct AcknowledgeBody: View {
    let configuration: ButtonStyleConfiguration
    let strong: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
      configuration.label
        .foregroundStyle(strong ? Tokens.V1.Color.handleAccent : Tokens.V1.Color.call)
        .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
        .background(
          strong
            ? (isHovering ? Tokens.V1.Color.knob : Tokens.V1.Color.handleInk)
            : (isHovering ? Tokens.V1.Color.paper2 : Tokens.V1.Color.raised), in: Circle()
        )
        .overlay {
          Circle().strokeBorder(
            strong ? Color.clear : Tokens.V1.Color.controlRule,
            lineWidth: Tokens.V1.Size.controlRuleWidth)
        }
        .opacity(configuration.isPressed ? Tokens.V1.Feedback.pressedOpacity : 1)
        .onHover { isHovering = $0 }
        .animation(
          reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isHovering)
    }
  }
}

// MARK: - 独立强提醒

/// 后台强提醒卡:只有名字与「知道了」,不含摘要、不超时、不抢焦点。与卡片同一套亮边与高光;
/// 卡片只在有未确认点名时存在,确认后由面板淡出。
/// 独立强提醒:桌面上那颗**胶囊**。
///
/// 设计系统 `.pill`(`styles.css`,规则见 README「浮层与把手」):40 高、pill 圆角、handle 深色底、
/// handle-ink 文字、handle-accent 图标,一道竖线之后是一颗圆的「知道了」。
///
/// 2026-09-21 改回胶囊。此前是一张 408 宽的大卡片(42 的铃铛块 + 两行名字区 + 亮边),
/// 那是实现没跟上设计:它要做的事只有一件——告诉你有人叫你、按一下确认,
/// 不需要一张卡的体量压在别人的屏幕上(owner:「我们这个不是胶囊吗?」)。
struct NameAlertStrongCard: View {
  let event: NameAlertEvent
  let onAcknowledge: (NameAlertEvent.ID) -> Void

  var showsShadow = true

  @ViewBuilder
  var body: some View {
    if showsShadow {
      pill
        .tokenShadow(Tokens.V1.Shadow.floatNear)
        .tokenShadow(Tokens.V1.Shadow.floatFar)
    } else {
      pill
    }
  }

  @ViewBuilder
  private var pill: some View {
    let eventID = event.id
    HStack(spacing: Tokens.V1.Space.sm) {
      Image(systemName: "bell")
        .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
        .foregroundStyle(Tokens.V1.Color.handleAccent)
        .accessibilityHidden(true)

      // 「有人叫你 · 林澈」一行说完。名字加重,眼睛先落在它上面。
      HStack(spacing: Tokens.V1.Space.s3xs) {
        Text("有人叫你 ·")
          .foregroundStyle(Tokens.V1.Color.handleInk)
        Text(event.aliasText)
          .fontWeight(.semibold)
          .foregroundStyle(Tokens.V1.Color.handleInk)
          .lineLimit(1)
          .truncationMode(.tail)
          .help(event.aliasText)
          .runtimeAccessibilityIdentifier("name-alert.name")
      }
      .font(Tokens.V1.Text.body.font)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("有人叫你：\(event.aliasText)")

      Rectangle()
        .fill(Tokens.V1.Color.handleRule2)
        .frame(width: Tokens.V1.Size.controlRuleWidth, height: Tokens.V1.Space.md)
        .accessibilityHidden(true)

      Button {
        onAcknowledge(eventID)
      } label: {
        Image(systemName: "checkmark")
          .font(.system(size: Tokens.V1.Text.micro.size, weight: .bold))
      }
      .buttonStyle(AcknowledgeButtonStyle(strong: true))
      .help("知道了")
      .accessibilityLabel("知道了，确认这次点名")
      .runtimeAccessibilityIdentifier("name-alert.acknowledge")
    }
    .padding(.leading, Tokens.V1.Space.md)
    .padding(.trailing, Tokens.V1.Space.s2xs)
    .frame(height: MeetingPresenceMetrics.strongPillHeight)
    .background(Tokens.V1.Color.handle, in: Capsule())
    .overlay {
      Capsule().strokeBorder(
        Tokens.V1.Color.handleRule, lineWidth: Tokens.V1.Size.controlRuleWidth)
    }
    .frame(maxWidth: Tokens.V1.Size.overlayWidth)
    .fixedSize(horizontal: false, vertical: true)
    .runtimeAccessibilityIdentifier("name-alert.strong-card")
  }
}

enum MeetingPresenceMetrics {
  /// 设计系统 `.pill` 的高度。2026-09-21 强提醒从 408 宽的卡片改回胶囊之后,
  /// 宽度由内容决定,不再有 `strongCardWidth` 这个量。
  static let strongPillHeight = Tokens.V1.Size.chipsRowHeight
  // Keep the capsule's visible top 16pt below the menu bar, independent of shadow padding.
  static let strongTopGap = Tokens.V1.Space.md
  static let strongShadowSide = Tokens.V1.Shadow.floatFar.radius
  static let strongShadowTop = Tokens.V1.Shadow.floatFar.radius - Tokens.V1.Shadow.floatFar.y
  static let strongShadowBottom = Tokens.V1.Shadow.floatFar.radius + Tokens.V1.Shadow.floatFar.y
}

// MARK: - 点名亮边与慢速高光

private struct PresenceDecorationActiveKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// 承载它的悬浮面板此刻是否在屏上。false(隐藏、会议结束、非面板宿主)时高光与声波不走帧。
  var presenceDecorationActive: Bool {
    get { self[PresenceDecorationActiveKey.self] }
    set { self[PresenceDecorationActiveKey.self] = newValue }
  }
}

/// 高光沿轮廓行进的相位与颜色(已确认 B 亮边的淡薄荷白与青色柔光)。
enum PresenceHighlight {
  /// 高光段占轮廓全长的比例。
  static let segment: CGFloat = 0.18
  static let rim = Tokens.V1.Color.handleAccent
  static let glow = Tokens.V1.Color.glow
  static let head = Tokens.V1.Color.handleInk

  /// 亮度/淡入淡出过渡:减少动态效果时只保留短淡入淡出。
  static func fade(reduceMotion: Bool) -> Animation {
    .easeInOut(
      duration: reduceMotion
        ? Tokens.Motion.presenceReducedFade : Tokens.Motion.presenceTransition)
  }

  static func phase(at date: Date) -> CGFloat {
    let period = Tokens.Motion.presenceHighlight
    return CGFloat(
      date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period)
  }
}

/// 纵向卡片与强提醒卡轮廓:常态细边;点名时整圈稳定亮边(明暗过渡),其上一段高光约 6s 绕行。
/// 只有面板在屏、存在点名且未开减少动态效果时才走帧;减少动态效果下只留静态亮边。
struct PresenceCardRim: View {
  let isPending: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.presenceDecorationActive) private var isActive
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
  }

  var body: some View {
    ZStack {
      shape.strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
      ZStack {
        if colorScheme == .dark {
          shape.inset(by: Tokens.V1.Size.focusWidth + Tokens.V1.Size.controlRuleWidth)
            .strokeBorder(Tokens.V1.Color.call, lineWidth: Tokens.V1.Size.controlRuleWidth)
        } else {
          shape.strokeBorder(Tokens.V1.Color.glow, lineWidth: Tokens.V1.Space.xs)
            .blur(radius: Tokens.V1.Size.handleGlowRadius)
            .clipShape(shape)
        }
        shape.strokeBorder(Tokens.V1.Color.call, lineWidth: Tokens.V1.Size.focusWidth)
        if !reduceMotion {
          TimelineView(.animation(paused: !(isPending && isActive))) { context in
            let phase = PresenceHighlight.phase(at: context.date)
            GeometryReader { proxy in
              let outline = shape.inset(by: 1).path(in: CGRect(origin: .zero, size: proxy.size))
              closedHighlight(outline, phase: phase)
            }
          }
        }
      }
      .opacity(isPending ? 1 : 0)
    }
    .animation(PresenceHighlight.fade(reduceMotion: reduceMotion), value: isPending)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func closedHighlight(_ outline: Path, phase: CGFloat) -> some View {
    let length = PresenceHighlight.segment
    return ZStack {
      wrappedTrim(outline, from: phase, length: length)
        .stroke(PresenceHighlight.glow.opacity(0.45), lineWidth: 2)
      wrappedTrim(outline, from: phase + length * 0.55, length: length * 0.45)
        .stroke(PresenceHighlight.head, style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
    .shadow(
      color: colorScheme == .dark ? .clear : PresenceHighlight.glow.opacity(0.6),
      radius: Tokens.V1.Size.handleGlowRadius)
  }

  /// 闭合路径上从 `start` 起长 `length` 的一段;越过终点的部分接回起点。
  private func wrappedTrim(_ outline: Path, from start: CGFloat, length: CGFloat) -> Path {
    let head = start.truncatingRemainder(dividingBy: 1)
    let tail = head + length
    var path = outline.trimmedPath(from: head, to: min(tail, 1))
    if tail > 1 {
      path.addPath(outline.trimmedPath(from: 0, to: tail - 1))
    }
    return path
  }
}

// MARK: - Dock 把手

/// 已确认画廊 B 的外壳路径:沿边 84、微肩 s=8/r=14,肩高为深度的 0.28。贴屏幕一侧是开口。
/// 路径画在面板自身坐标里(面板深度固定为拉出深度),`depth` 是当前露出深度;
/// 外壳、玻璃裁切、亮边与高光都从同一个 `depth` 推出,拉出/收回时一起过渡。
struct DockNotchShape: Shape {
  var edge: DockEdge
  var depth: CGFloat
  /// true 沿屏幕边闭合(填充/裁切);false 为不含贴边线的开放轮廓(描边)。
  var closed: Bool

  var animatableData: CGFloat {
    get { depth }
    set { depth = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let length = edge.isVertical ? rect.height : rect.width
    let panelDepth = edge.isVertical ? rect.width : rect.height
    let d = min(depth, panelDepth)
    let s: CGFloat = 8
    let r: CGFloat = 14
    let y1 = d * 0.28
    let x1 = s
    let x2 = s + r
    let x3 = length - (s + r)
    let x4 = length - s
    // (u 沿边, v 离开屏幕边的深度) → 面板坐标(SwiftUI 左上原点)。
    func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
      switch edge {
      case .top: CGPoint(x: rect.minX + u, y: rect.minY + v)
      case .bottom: CGPoint(x: rect.minX + u, y: rect.maxY - v)
      case .left: CGPoint(x: rect.minX + v, y: rect.minY + u)
      case .right: CGPoint(x: rect.maxX - v, y: rect.minY + u)
      }
    }
    var path = Path()
    path.move(to: point(0, 0))
    path.addCurve(
      to: point(x1, y1), control1: point(s * 0.4, 0), control2: point(s * 0.8, y1 * 0.4))
    path.addCurve(
      to: point(x2, d), control1: point(x1 + r * 0.2, d * 0.7), control2: point(x1 + r * 0.5, d))
    path.addLine(to: point(x3, d))
    path.addCurve(
      to: point(x4, y1), control1: point(length - x1 - r * 0.5, d),
      control2: point(length - x1 - r * 0.2, d * 0.7))
    path.addCurve(
      to: point(length, 0), control1: point(length - s * 0.8, y1 * 0.4),
      control2: point(length - s * 0.4, 0))
    if closed {
      path.closeSubpath()
    }
    return path
  }
}

/// Dock 把手外观(已确认画廊 B):深色玻璃胶囊以微肩接入屏幕边,贴边一侧开口不描边;
/// 左右边红点在上、声波竖排,上下边红点在左、声波横排。未确认点名时整条可见轮廓稳定亮起,
/// 一段高光沿开放轮廓慢速行进,在两端渐隐,不横穿屏幕接缝。声波是示意起伏,不是音频电平。
struct DockHandleVisual: View {
  let edge: DockEdge
  let isPulled: Bool
  let isPending: Bool
  let isRecording: Bool
  var isPaused = false
  let isVisible: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    DockHandleBody(
      edge: edge,
      depth: isPulled ? DockGeometry.pulledDepth : DockGeometry.restDepth,
      pendingLevel: isPending ? 1 : 0,
      isPending: isPending,
      isRecording: isRecording,
      isPaused: isPaused,
      isVisible: isVisible,
      reduceMotion: reduceMotion
    )
    // 拉出/收回与亮度各自过渡;可中断,从当前呈现值转向新目标。减少动态效果时不移动,只短淡入淡出。
    .animation(
      reduceMotion ? nil : .easeInOut(duration: Tokens.Motion.presenceTransition), value: isPulled
    )
    .animation(PresenceHighlight.fade(reduceMotion: reduceMotion), value: isPending)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isPending ? "有未确认的点名，点击查看会议内容" : "侧边吸附，点击查看会议内容")
  }
}

private struct DockHandleBody: View, Animatable {
  let edge: DockEdge
  var depth: CGFloat
  var pendingLevel: CGFloat
  let isPending: Bool
  let isRecording: Bool
  let isPaused: Bool
  let isVisible: Bool
  let reduceMotion: Bool

  /// 声波只在真正在录时起伏;整场暂停中停住(没有在听,也不白走 30 帧/秒)。
  private var wavesAnimate: Bool { isRecording && !isPaused && isVisible && !reduceMotion }

  // Animatable 的要求不隔离：SwiftUI 插值时不保证在主线程取值。只读写两个 CGFloat,不碰主 actor 状态。
  nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(depth, pendingLevel) }
    set {
      depth = newValue.first
      pendingLevel = newValue.second
    }
  }

  private static let waveColor = Tokens.V1.Color.handleAccent
  private static let dotColor = Tokens.V1.Color.handleRec
  private static let barLengths: [CGFloat] = [3.5, 7.5, 7.5, 3.5]

  var body: some View {
    let fillShape = DockNotchShape(edge: edge, depth: depth, closed: true)
    let rimShape = DockNotchShape(edge: edge, depth: depth, closed: false)
    ZStack {
      fillShape.fill(.ultraThinMaterial)
      fillShape.fill(Tokens.V1.Color.handle)
      fillShape.fill(Tokens.V1.Color.glow.opacity(pendingLevel))
      rimShape.stroke(Tokens.V1.Color.handleRule2, lineWidth: Tokens.V1.Size.handleInnerRimWidth)
      rimShape.stroke(Tokens.V1.Color.handleRule, lineWidth: Tokens.V1.Size.handleRimWidth)
      rimShape
        .stroke(PresenceHighlight.rim, lineWidth: Tokens.V1.Size.handleAlertRimWidth)
        .shadow(color: PresenceHighlight.glow, radius: Tokens.V1.Size.handleGlowRadius)
        .opacity(pendingLevel)
      if !reduceMotion && pendingLevel > 0 {
        TimelineView(.animation(paused: !(isPending && isVisible))) { context in
          openHighlight(rimShape, phase: PresenceHighlight.phase(at: context.date))
        }
        .opacity(pendingLevel)
      }
      TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !wavesAnimate)) { context in
        cluster(time: context.date.timeIntervalSinceReferenceDate)
      }
    }
  }

  /// 开放轮廓上的高光:段头从路径起点出发、整段离开终点后回到起点,靠近两端时渐隐,
  /// 循环衔接处不可见,也不横穿屏幕边上的开口。
  private func openHighlight(_ rim: DockNotchShape, phase: CGFloat) -> some View {
    let length = PresenceHighlight.segment
    let headPosition = phase * (1 + length)
    let center = headPosition - length / 2
    let fade = max(0, min(1, min(center, 1 - center) / 0.12))
    return ZStack {
      rim.trim(from: max(0, headPosition - length), to: min(1, max(0, headPosition)))
        .stroke(PresenceHighlight.glow, lineWidth: Tokens.V1.Size.handleGlintTailWidth)
      rim.trim(
        from: max(0, headPosition - length * 0.45), to: min(1, max(0, headPosition))
      )
      .stroke(
        PresenceHighlight.head,
        style: StrokeStyle(lineWidth: Tokens.V1.Size.handleGlintHeadWidth, lineCap: .round))
    }
    .shadow(color: PresenceHighlight.glow, radius: Tokens.V1.Size.handleGlintGlowRadius)
    .opacity(fade)
  }

  /// 红点与四根声波条排成一组,中心落在当前露出区域中线上(随深度过渡一起移动)。
  private func cluster(time: TimeInterval) -> some View {
    let animated = wavesAnimate
    let scales: [CGFloat] = Self.barLengths.indices.map { index in
      guard animated else { return 1 }
      let wave = sin(time * 2 * .pi / 1.1 + Double(index) * 0.9)
      return CGFloat(0.45 + 0.55 * (0.5 + 0.5 * wave))
    }
    let bars = ForEach(Self.barLengths.indices, id: \.self) { index in
      RoundedRectangle(cornerRadius: 0.8)
        .fill(Self.waveColor)
        .frame(
          width: edge.isVertical ? Self.barLengths[index] * scales[index] : 1.6,
          height: edge.isVertical ? 1.6 : Self.barLengths[index] * scales[index]
        )
    }
    // 红点只表示在录;整场暂停中换成同尺寸的琥珀暂停字形。把手是固定深色玻璃,
    // `color-warn` 取深色值。
    let dot = Group {
      if isRecording && isPaused {
        Image(systemName: "pause.fill")
          .resizable()
          .scaledToFit()
          .foregroundStyle(Tokens.V1.Color.warn)
          .environment(\.colorScheme, .dark)
          .runtimeAccessibilityIdentifier("dock.handle.paused")
      } else {
        Circle()
          .fill(isRecording ? Self.dotColor : Tokens.V1.Color.handleRule2)
          .runtimeAccessibilityIdentifier("dock.handle.dot")
      }
    }
    .frame(width: 4.2, height: 4.2)
    let group =
      edge.isVertical
      ? AnyView(
        VStack(spacing: 3.4) {
          dot
          VStack(spacing: 1.4) { bars }.frame(width: 7.5)
        })
      : AnyView(
        HStack(spacing: 3.4) {
          dot
          HStack(spacing: 1.4) { bars }.frame(height: 7.5)
        })
    // 面板深度固定为拉出深度;组中心离屏幕边 depth/2,沿边比中点偏 2pt(红点在前)。
    let inward = DockGeometry.pulledDepth / 2 - depth / 2
    let offset: CGSize =
      switch edge {
      case .right: CGSize(width: inward, height: -2)
      case .left: CGSize(width: -inward, height: -2)
      case .top: CGSize(width: -2, height: -inward)
      case .bottom: CGSize(width: -2, height: inward)
      }
    return group.offset(offset)
  }
}

// MARK: - 主窗内联提醒

/// 主窗(驾驶舱此刻舞台 / 会议库)内联接续同一个未确认事件。
public struct NameAlertInlineAlert: View {
  @ObservedObject var session: NameAlertSession

  public init(session: NameAlertSession) {
    self.session = session
  }

  public var body: some View {
    if let event = session.pendingEvent {
      NameAlertNameZone(event: event) { session.acknowledge(eventID: $0) }
        .runtimeAccessibilityIdentifier("name-alert.inline")
    }
  }
}

/// 驾驶舱「此刻舞台」上的点名接续:名字区是一块 `color-call-soft` 小块,贴在舞台右下,
/// 不压标题与新鲜度。舞台不再描外框(ui-polish A-09)。
struct NameAlertStageOverlay: View {
  @ObservedObject var session: NameAlertSession

  var body: some View {
    if let event = session.pendingEvent {
      NameAlertNameZone(event: event) { session.acknowledge(eventID: $0) }
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.vertical, Tokens.V1.Space.xs)
        .background(
          Tokens.V1.Color.callSoft, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
        )
        .frame(maxWidth: Tokens.V1.Size.overlayWidth)
        .padding(.horizontal, Tokens.V1.Space.lg)
        .padding(.vertical, Tokens.V1.Space.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .runtimeAccessibilityIdentifier("cockpit.name-alert")
    }
  }
}

/// 录制中浏览会议库时的点名接续:工具栏下方一条,与驾驶舱共享同一个未确认事件。
struct NameAlertLibraryStrip: View {
  @ObservedObject var session: NameAlertSession

  var body: some View {
    if let event = session.pendingEvent {
      VStack(spacing: 0) {
        NameAlertNameZone(event: event) { session.acknowledge(eventID: $0) }
          .padding(.horizontal, Tokens.V1.Space.lg)
          .padding(.vertical, Tokens.V1.Space.xs)
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
      .background(Tokens.V1.Color.callSoft)
      .runtimeAccessibilityIdentifier("library.name-alert")
    }
  }
}

// MARK: - 会中工具栏开关

/// 点名提醒菜单,与设置读写同一份偏好。菜单内容两处一模一样,只是外面那层不同:
/// 会议库顶栏是一颗带文字的胶囊,会中主窗的控制轨是一格图标。
///
/// 2026-09-21 owner 定:会中主窗里它从顶栏搬到控制轨——它本来就带一盏
/// 「提醒中」的指示灯,而轨上已经有另一盏(录制块的红点与电平)。
/// 两盏状态灯归到一起,顶栏只留会议身份与终止动作。
enum NameAlertMenuPlacement {
  /// 顶栏:图标 + 文字胶囊。
  case toolbar
  /// 控制轨:一格 44×46 的图标,带角标。
  case rail
}

struct NameAlertToolbarMenu: View {
  @ObservedObject var preferences: NameAlertPreferencesStore
  let session: NameAlertSession?
  var placement: NameAlertMenuPlacement = .toolbar
  /// 整场暂停中(主动或合盖):「提醒中」画成没在录那一态(manual-pause 票 06)。
  var isMeetingPaused = false
  let onOpenSettings: () -> Void

  var body: some View {
    if let session {
      NameAlertReminderStateReader(session: session) { state in
        NameAlertToolbarMenuContent(
          preferences: preferences, reminderState: state, placement: placement,
          isMeetingPaused: isMeetingPaused, onOpenSettings: onOpenSettings)
      }
    } else {
      NameAlertToolbarMenuContent(
        preferences: preferences, reminderState: .notRecording, placement: placement,
        isMeetingPaused: isMeetingPaused, onOpenSettings: onOpenSettings)
    }
  }
}

private struct NameAlertReminderStateReader<Content: View>: View {
  @ObservedObject var session: NameAlertSession
  @ViewBuilder let content: (NameAlertReminderState) -> Content

  var body: some View {
    content(session.reminderState)
  }
}

private struct NameAlertToolbarMenuContent: View {
  @ObservedObject var preferences: NameAlertPreferencesStore
  let reminderState: NameAlertReminderState
  var placement: NameAlertMenuPlacement = .toolbar
  var isMeetingPaused = false
  let onOpenSettings: () -> Void

  @State private var isHovering = false

  private var hasValidAliases: Bool {
    !NameAlertAliasSet(preferences.preferences.aliases).isEmpty
  }

  private enum Status {
    case active
    case paused
    case needsAliases
    case idleReady
    /// 整场暂停中本该是「提醒中」:没在录,不写「录制中…」,也不写「开始录制后生效」(票 06)。
    case meetingPaused
  }

  private var status: Status {
    switch reminderState {
    case .active: return isMeetingPaused ? .meetingPaused : .active
    case .paused: return .paused
    case .needsAliases: return .needsAliases
    case .notRecording:
      if !hasValidAliases { return .needsAliases }
      return preferences.preferences.remindersEnabled ? .idleReady : .paused
    }
  }

  private var title: String {
    switch status {
    case .active: return "点名提醒中"
    case .paused: return "点名已暂停"
    case .needsAliases: return "点名需设置名字"
    case .idleReady, .meetingPaused: return "点名提醒"
    }
  }

  /// nil = 不写说明(悬停、菜单第二行、无障碍标签都只剩标题)。
  private var detail: String? {
    switch status {
    case .active: return "录制中，系统声音叫到你的名字会提醒"
    case .paused: return "提醒已暂停；录制时仍在本机识别以免恢复后重复提醒"
    case .needsAliases: return "还没有有效的名字或昵称，不会提醒"
    case .idleReady: return "开始录制后生效"
    case .meetingPaused: return nil
    }
  }

  private var symbol: String {
    switch status {
    case .active, .idleReady, .meetingPaused: return "bell.fill"
    case .paused: return "bell.slash"
    case .needsAliases: return "bell.badge"
    }
  }

  var body: some View {
    Menu {
      Toggle(
        "点名提醒",
        isOn: Binding(
          get: { preferences.preferences.remindersEnabled },
          set: { preferences.setRemindersEnabled($0) }
        )
      )
      if let detail {
        Text(detail)
      }
      Divider()
      Picker(
        "悬浮显示",
        selection: Binding(
          get: { preferences.preferences.displayMode },
          set: { preferences.setDisplayMode($0) }
        )
      ) {
        Text("侧边吸附").tag(NameAlertPreferences.DisplayMode.dock)
        Text("悬浮小窗").tag(NameAlertPreferences.DisplayMode.window)
        Text("关闭悬浮显示").tag(NameAlertPreferences.DisplayMode.off)
      }
      .pickerStyle(.inline)
      Picker(
        "提醒方式",
        selection: Binding(
          get: { preferences.preferences.reminderStyle },
          set: { preferences.setReminderStyle($0) }
        )
      ) {
        Text("静默高亮").tag(NameAlertPreferences.ReminderStyle.quiet)
        Text("独立强提醒").tag(NameAlertPreferences.ReminderStyle.strong)
      }
      .pickerStyle(.inline)
      Toggle(
        "提示音",
        isOn: Binding(
          get: { preferences.preferences.soundEnabled },
          set: { preferences.setSoundEnabled($0) }
        )
      )
      Divider()
      Button("设置名字与提醒…", action: onOpenSettings)
    } label: {
      switch placement {
      case .toolbar:
        HStack(spacing: Tokens.Spacing.xxs) {
          Image(systemName: symbol)
            .foregroundStyle(status == .needsAliases ? Tokens.Color.warn : Tokens.Color.ink2)
            .accessibilityHidden(true)
          Text(title)
            .font(.system(size: Tokens.FontSize.uiEmphasis, weight: .semibold))
            .foregroundStyle(Tokens.Color.ink2)
        }
      case .rail:
        railLabel
      }
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .modifier(NameAlertMenuChrome(placement: placement))
    .help(detail ?? "")
    .accessibilityLabel(detail.map { "\(title)，\($0)" } ?? title)
  }
}

/// 轨上那一格的样子。尺寸、圆角、悬停与角标都照 `RailButton`——
/// 它和闲聊、暂停原来是并排的同一种格子,不能长得不一样。
extension NameAlertToolbarMenuContent {
  fileprivate var railLabel: some View {
    VStack(spacing: Tokens.V1.Space.s2xs) {
      Image(systemName: railSymbol)
        .font(.system(size: Tokens.V1.Size.railIcon, weight: .regular))
        .accessibilityHidden(true)
      Text(railCaption)
        .font(Tokens.V1.Text.micro.font)
        .lineLimit(1)
    }
    .foregroundStyle(railForeground)
    .frame(width: Tokens.V1.Size.railItem.width, height: Tokens.V1.Size.railItem.height)
    .background(
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
        .fill(railBackground)
    )
    .overlay(alignment: .topTrailing) {
      if let dot = railStatusDot {
        Circle()
          .fill(dot)
          .frame(width: Tokens.V1.Space.xs, height: Tokens.V1.Space.xs)
          .overlay(Circle().stroke(Tokens.V1.Color.rail, lineWidth: Tokens.V1.Size.focusWidth))
          .padding(.top, Tokens.V1.Space.s2xs)
          .padding(.trailing, Tokens.V1.Space.xs)
          .accessibilityHidden(true)
          .runtimeAccessibilityIdentifier("cockpit.rail.name-alerts.dot")
      }
    }
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
  }

  /// 格下短字。开关开着却没有名字时直接写「未设名字」(就是悬停提示的意思),不再靠一颗
  /// 没人看得懂的黄点(ui-polish A-16);开关关着时照常写「点名」。
  fileprivate var railCaption: String {
    status == .needsAliases && preferences.preferences.remindersEnabled ? "未设名字" : "点名"
  }

  /// 缺名字时字形不带角标点(`bell.badge` 的那颗点同样没人看得懂):开关开着画普通铃铛,
  /// 由短字说「未设名字」;开关关着画成已暂停那一态(ui-polish A-16)。
  fileprivate var railSymbol: String {
    guard status == .needsAliases else { return symbol }
    return preferences.preferences.remindersEnabled ? "bell" : "bell.slash"
  }

  /// 只有「提醒中」点灯(正在替你听)。缺名字由格下短字说;开关关着、已暂停都不点灯。
  fileprivate var railStatusDot: Color? {
    status == .active ? Tokens.V1.Color.accent : nil
  }

  fileprivate var railForeground: Color {
    Tokens.V1.Color.ink2
  }

  fileprivate var railBackground: Color {
    if status == .active { return Tokens.V1.Color.paper3 }
    return isHovering ? Tokens.V1.Color.scrim : .clear
  }
}

/// 顶栏那颗是胶囊按钮,轨上那格自己画背景,不能再套一层胶囊。
private struct NameAlertMenuChrome: ViewModifier {
  let placement: NameAlertMenuPlacement

  func body(content: Content) -> some View {
    switch placement {
    case .toolbar:
      content.buttonStyle(.toolbarPill).fixedSize()
    case .rail:
      content.buttonStyle(.plain)
    }
  }
}

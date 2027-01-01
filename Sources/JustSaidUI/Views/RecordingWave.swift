import JustSaidCore
import QuartzCore
import SwiftUI

/// 只有当前主窗自己发起且成功的交接才有动效。录音相位和导航仍由原来的入口负责。
enum RecordingWave: Equatable {
  case opening(UUID)
  case stopping(UUID)
  case leaving(UUID)
}

extension RecordingSession {
  var canAnimateWave: Bool {
    guard phase == .recording, sleepPause == nil, !isMicrophonePaused,
      saveFailure?.stoppedAt == nil, issue?.cause != .capture else { return false }
    if case .unready = microphoneInputStatus { return false }
    return true
  }
}

/// 同一主窗的真实锚点。离开会中页后，上一场的坐标不能用在另一场上。
enum LaunchAnchor: Hashable {
  case origin, wing, meter, summary, heading, status
  case detailTitle, facts, onePage, backButton(UUID), resolved
}

struct LaunchAnchors: PreferenceKey {
  static let defaultValue: [LaunchAnchor: Anchor<CGRect>] = [:]
  static func reduce(value: inout [LaunchAnchor: Anchor<CGRect>], nextValue: () -> [LaunchAnchor: Anchor<CGRect>]) {
    value.merge(nextValue()) { _, new in new }
  }
}

struct WaveTitleSlot: Equatable {
  let width: CGFloat
  let gap: CGFloat
}

/// 交给页签一次，之后只让原生选中线更新遮罩。在整窗每帧回写宽度会阻塞中间帧的显示。
struct WaveRule: Equatable {
  let meetingID: UUID
  let expansion: ClosedRange<TimeInterval>?
}

struct WaveUnderline: ViewModifier {
  let meetingID: UUID
  @Environment(\.waveRule) private var rule

  @ViewBuilder func body(content: Content) -> some View {
    if let rule, rule.meetingID == meetingID {
      if let expansion = rule.expansion {
        content
          .mask {
            GeometryReader { proxy in
              TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
                let start = Tokens.V1.BrandMark.line.width
                let elapsed = CACurrentMediaTime() - expansion.lowerBound
                let fraction = waveEase(elapsed / (expansion.upperBound - expansion.lowerBound))
                Rectangle()
                  .frame(width: start + (proxy.size.width - start) * fraction)
                  .frame(maxWidth: .infinity)
              }
            }
          }
          .runtimeAccessibilityIdentifier("library.one-page.rule", probeLabel: "展开中")
      } else {
        content.hidden().runtimeAccessibilityIdentifier("library.one-page.rule", probeLabel: "收起")
      }
    } else {
      content.runtimeAccessibilityIdentifier("library.one-page.rule", probeLabel: "完整")
    }
  }
}

private func waveEase(_ value: CGFloat) -> CGFloat {
  let t = min(1, max(0, value))
  return t * t * (3 - 2 * t)
}

private struct WaveRuleKey: EnvironmentKey { static let defaultValue: WaveRule? = nil }
private struct LaunchingMarkKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
  var waveRule: WaveRule? {
    get { self[WaveRuleKey.self] }
    set { self[WaveRuleKey.self] = newValue }
  }

  var launchingMark: Bool {
    get { self[LaunchingMarkKey.self] }
    set { self[LaunchingMarkKey.self] = newValue }
  }
}

private struct WaveRoute: Equatable {
  let id: UUID
  let window: CGSize
  let source: CGRect
  let rail: CGRect
  let target: CGRect
  let slot: WaveTitleSlot

  init?(_ marks: LaunchAnchors.Value, in proxy: GeometryProxy, id: UUID?) {
    guard let id, let brand = marks[.origin], let wing = marks[.wing], let meter = marks[.meter],
      let title = marks[.heading], let status = marks[.status] else { return nil }
    self.id = id
    window = proxy.size
    source = proxy[brand]
    rail = proxy[wing]
    target = proxy[meter]
    let name = proxy[title]
    slot = WaveTitleSlot(width: name.width, gap: max(0, proxy[status].minX - name.maxX))
    guard !source.isEmpty, !target.isEmpty, name.minX >= rail.maxX else { return nil }
  }

  func matches(_ marks: LaunchAnchors.Value, in proxy: GeometryProxy) -> Bool {
    guard window == proxy.size, let brand = marks[.origin], let wing = marks[.wing] else { return false }
    return source == proxy[brand] && rail == proxy[wing]
  }
}

/// 只读取本场确实选中的「这场会」。页头缩起、还在编辑或临时目录列未定时不能起飞。
private struct ExitHeader: Equatable {
  let title: CGRect
  let info: CGRect
  let line: CGRect
  let backButton: CGRect
  let resolved: Bool

  init?(_ marks: LaunchAnchors.Value, in proxy: GeometryProxy, id: UUID) {
    guard let heading = marks[.detailTitle], let facts = marks[.facts],
      let tab = marks[.onePage], let back = marks[.backButton(id)] else { return nil }
    title = proxy[heading]
    info = proxy[facts]
    line = proxy[tab]
    backButton = proxy[back]
    resolved = marks[.resolved] != nil
    guard !title.isEmpty, !info.isEmpty, !line.isEmpty, !backButton.isEmpty,
      info.minY > title.maxY, line.minY > info.maxY else { return nil }
  }
}

struct RecordingWaveLayer: ViewModifier {
  @Binding var request: RecordingWave?
  @Binding var slot: WaveTitleSlot?
  let mode: WorkspaceMode
  let session: RecordingSession
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var last: WaveRoute?
  @State private var expansion: ClosedRange<TimeInterval>?

  private var valid: Bool {
    guard !reduced, let id = session.currentMeetingID else { return false }
    switch request {
    case .opening(id): return (mode == .home || mode == .cockpit) && session.canAnimateWave
    case .stopping(id):
      return mode == .cockpit && last?.id == id
        && (session.canAnimateWave || session.phase == .stopping || session.phase == .completed)
    case .leaving(id):
      return mode == .library && session.phase == .completed && last?.id == id
    default: return false
    }
  }

  func body(content: Content) -> some View {
    let opening = valid && mode == .cockpit && request == session.currentMeetingID.map(RecordingWave.opening)
    let leaving = valid && mode == .library
    let rule = leaving ? last.map { WaveRule(meetingID: $0.id, expansion: expansion) } : nil
    content
      .environment(\.launchingMark, opening || leaving)
      .environment(\.waveRule, rule)
      .overlayPreferenceValue(LaunchAnchors.self) { marks in
        GeometryReader { proxy in
          let live = mode == .cockpit && session.canAnimateWave
          let current = live ? WaveRoute(marks, in: proxy, id: session.currentMeetingID) : nil
          ZStack(alignment: .topLeading) {
            Color.clear.onChange(of: current, initial: true) { _, route in
              // 停录中会名、提示与按钮可能换宽。只保留停录前的实际位置。
              if live && request != session.currentMeetingID.map(RecordingWave.stopping) {
                last = route
                slot = route?.slot
              }
            }
            if opening, let current, let summary = marks[.summary], proxy[summary].minY > current.target.maxY {
              RecordingWaveFlight(route: current, edge: proxy[summary].origin, header: nil, session: session,
                expansion: $expansion, finish: { request = nil })
            } else if leaving, let last, last.matches(marks, in: proxy) {
              RecordingWaveFlight(route: last, edge: nil, header: ExitHeader(marks, in: proxy, id: last.id),
                session: session, expansion: $expansion, finish: { request = nil })
            } else if opening || leaving {
              Color.clear.onAppear { request = nil }
            }
          }
        }
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
      .onChange(of: valid ? nil : request) { _, invalid in if invalid != nil { request = nil } }
      .onChange(of: leaving) { _, leaving in if !leaving { expansion = nil } }
      .onChange(of: mode) { previous, _ in
        if previous == .cockpit && !leaving { request = nil }
      }
      .onDisappear { request = nil }
  }
}

private struct RecordingWaveFlight: View {
  let route: WaveRoute
  let edge: CGPoint?
  let header: ExitHeader?
  let session: RecordingSession
  @Binding var expansion: ClosedRange<TimeInterval>?
  let finish: () -> Void
  @Environment(\.displayScale) private var scale
  @State private var begin: TimeInterval?
  @State private var stableSince: TimeInterval?
  @State private var departed = false

  private var source: CGRect { route.source }
  private var rail: CGRect { route.rail }
  private var target: CGRect { route.target }
  private var leaving: Bool { edge == nil }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
      mark(elapsed: begin.map { CACurrentMediaTime() - $0 } ?? 0)
    }
    .runtimeAccessibilityIdentifier(leaving ? "recording.wave.leaving" : "recording.wave.opening")
    .onAppear { begin = CACurrentMediaTime() }
    .onChange(of: edge) { _, _ in finish() }
    .onChange(of: route) { _, _ in finish() }
    .onChange(of: header, initial: true) { old, current in
      guard leaving else { return }
      // 开始移动后不追逐新的落点。用户随时可以改选、返回、滚动或编辑。
      if departed || (old != nil && current == nil) {
        finish()
      } else {
        stableSince = current?.resolved == true ? CACurrentMediaTime() : nil
      }
    }
  }

  private func mark(elapsed: TimeInterval) -> some View {
    // 以六十分之一秒为动作设计单位，按实逝时间取进度，不逐帧累加。
    let interval = Tokens.V1.Motion.brandReturn / 66
    let ready = stableSince.flatMap { t in begin.map { max(0, t - $0) } }
    let hold = ready.map { max(14 * interval, $0 + 4 * interval) } ?? .infinity
    let travel = min(52 * interval, max(44 * interval, Tokens.V1.Motion.brandReturn - hold))
    let frame: CGFloat = leaving ? min(52, max(0, (elapsed - hold) / travel * 52))
      : min(1, max(0, elapsed / Tokens.V1.Motion.brandLaunch)) * 69
    let done = leaving ? (frame >= 52 || elapsed > Tokens.V1.Motion.brandReturn * 1.5) : frame >= 69
    let reveal = leaving && frame >= 44
    let level = CGFloat(min(1, max(0, session.microphoneLevel)))
    let home = CGPoint(x: source.midX, y: source.minY + Tokens.V1.Size.railWavePeak / 2)
    let meter = CGPoint(x: target.minX + Tokens.V1.BrandMark.line.width / 2, y: target.midY)
    return Canvas { context, size in
      if let edge {
        drawOpening(&context, frame: frame, home: home, meter: meter, edge: edge, level: level, size: size)
      } else {
        let restore = waveEase((frame - 2) / 21)
        if restore < 1 { RailWave.draw(&context, in: source, quiet: true) }
        var brand = context
        brand.opacity *= restore
        RailWave.draw(&brand, in: source, quiet: false)
        if expansion == nil {
          towardTab(&context, frame: frame, meter: meter, header: header)
        }
      }
    }
    .frame(width: max(target.maxX, header?.info.maxX ?? 0) + Tokens.V1.Size.barHeight,
           height: max(source.maxY, header?.line.maxY ?? 0) + Tokens.V1.Space.md)
    .onChange(of: reveal) { _, ready in
      guard ready, let begin else { return }
      let departure = begin + hold
      expansion = (departure + travel * 44 / 52)...(departure + travel)
    }
    .onChange(of: leaving && frame > 0) { _, moved in if moved { departed = true } }
    .onChange(of: done) { _, complete in if complete { finish() } }
  }

  private func drawOpening(
    _ context: inout GraphicsContext, frame: CGFloat, home: CGPoint, meter: CGPoint, edge: CGPoint,
    level: CGFloat, size: CGSize
  ) {
    if frame <= 11 {
      let lift = 1 - waveEase((frame - 8) / 3)
      RailWave.draw(&context, in: source, quiet: false,
        pressure: waveEase(frame / 7) * lift, sidePressure: waveEase((frame - 1) / 6) * lift)
    } else {
      RailWave.draw(&context, in: source, quiet: true, barsOpacity: waveEase((frame - 20) / 12))
      var line = context
      line.opacity *= 1 - waveEase((frame - 11) / 8)
      RailWave.draw(&line, in: source, quiet: false, barsOpacity: 0)
      let pose = Self.outbound(frame, home: home, meter: meter, rail: rail, edge: edge)
      draw(&context, pose: pose, level: level, size: size)
    }
  }

  private static func curve(_ u: CGFloat, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint {
    let v = 1 - u
    func value(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
      v * v * v * a + 3 * v * u * (v * b + u * c) + u * u * u * d
    }
    return CGPoint(x: value(a.x, b.x, c.x, d.x), y: value(a.y, b.y, c.y, d.y))
  }

  private struct Pose {
    let point: CGPoint
    let lift: CGFloat
    let landing: CGFloat
    let peak: CGFloat
    var squeeze: CGFloat = 1
  }

  private static func outbound(_ f: CGFloat, home: CGPoint, meter: CGPoint, rail: CGRect, edge: CGPoint) -> Pose {
    let low = meter.y - rail.minY < Tokens.V1.Size.topRegularHeight / 2
    let expanded = rail.width > Tokens.V1.Size.railWidth
    let peak: CGFloat = low ? 9 : 12
    let footHeight: CGFloat = low ? 11 : 15
    let x = edge.x + (low ? 10.5 : 13)
    let foot = CGPoint(x: x, y: edge.y - footHeight / 2)
    let squeeze: CGFloat = low ? 0.79 : 0.97
    if f < 25 {
      // 第一跳从红绿灯下穿过，展开态也先抬到字标上方再朝右走。
      let t = (f - 11) / 14
      let p = curve(t, home, .init(x: home.x + (expanded ? 0 : 4), y: low ? 44 : 43),
        .init(x: foot.x - (expanded ? 20 : 29), y: low ? 39 : 36), foot)
      let lift = waveEase(t / 0.70)
      return Pose(point: p, lift: lift, landing: 0, peak: footHeight, squeeze: 1 + (squeeze - 1) * lift)
    }
    if f < 35 {
      // 压缩时底边始终停在小结条上沿。中间一脚有独立的受力和抬起阶段。
      let bend = waveEase((f - 25) / 5) * (1 - waveEase((f - 31) / 4))
      let h = footHeight * (1 - 0.51 * bend)
      return Pose(point: .init(x: x, y: edge.y - h / 2), lift: 1, landing: 0,
        peak: h, squeeze: squeeze * (1 - 0.12 * bend))
    }
    let clear = CGPoint(x: edge.x + (low ? 12 : 20), y: rail.minY + (low ? 10.5 : 15.5))
    let above = CGPoint(x: meter.x - 30, y: clear.y)
    if f < 43 {
      let t = (f - 35) / 8
      let p = curve(t, foot, .init(x: x, y: foot.y - 17), .init(x: max(x, clear.x - 9), y: clear.y + 5), clear)
      return Pose(point: p, lift: 1, landing: 0, peak: footHeight + (peak - footHeight) * waveEase(t),
        squeeze: squeeze + (1 - squeeze) * waveEase(low ? (t - 0.82) / 0.18 : t))
    }
    if f < 62 {
      let span = max(1, above.x - clear.x)
      let ceiling = rail.minY + (low ? 7.7 : 8.75)
      let p = curve((f - 43) / 19, clear, .init(x: clear.x + span * 0.17, y: ceiling),
        .init(x: above.x - span * 0.20, y: ceiling), above)
      return Pose(point: p, lift: 1, landing: 0, peak: peak)
    }
    let t = (f - 62) / 7
    let p = curve(t, above, .init(x: meter.x - 7, y: above.y + 1.5), meter, meter)
    return Pose(point: p, lift: 1, landing: waveEase(t), peak: peak)
  }

  // 绕过会名与信息行的右端，再沿分页文字下沿的空白向左收。取真实的选中线，不推算字宽。
  private func towardTab(_ context: inout GraphicsContext, frame f: CGFloat, meter: CGPoint, header: ExitHeader?) {
    typealias Icon = Tokens.V1.BrandMark
    let stroke = Icon.barWidth
    var at = meter
    var step = Icon.bars[1].centerX - Icon.bars[0].centerX
    var peak = stroke
    // 正在读取本场时还没有标题。五点停在原位，等真实页头就绪才移动。
    if let h = header {
      let edge = h.info.maxX + Tokens.V1.Space.lg
      let end = CGPoint(x: h.line.midX, y: h.line.midY)
      let channel = (h.title.maxY + h.info.minY) / 2
      let occupied = h.title.insetBy(dx: -Icon.line.width / 2, dy: -stroke).contains(meter)
      if occupied {
        // 目录过渡的标题在前景，不让五点从字背后弹到窗顶再弹回来。
        if !h.resolved { return }
        // 长标题铺满了原来的位置。保留电平中轴，先让出字面，走标题下缘的空白。
        at.y = channel
      }
      let start = at
      let initialY = occupied ? channel : meter.y
      let right = max(edge + Tokens.V1.Space.sm, start.x + Tokens.V1.Space.lg)
      let turnY = (h.info.minY + h.line.minY) / 2 - Tokens.V1.Space.md
      let turn = CGPoint(x: right, y: turnY)
      // 长会名时电平离信息行的右端已经很近，多把时间留给回收这一程。
      let corner = 12 + min(3.5, max(0, (right - start.x - Tokens.V1.Space.lg) / 32))
      if f <= 6 {
        step *= 1 - 0.25 * waveEase(f / 6)
      } else if f < corner {
        let t = (f - 6) / (corner - 6)
        let span = right - start.x
        at = Self.curve(t, start, .init(x: start.x + span * 0.10, y: initialY),
                        .init(x: right, y: initialY), turn)
        step *= 0.75 + 0.25 * waveEase(t)
        peak += 10 * waveEase(t)
      } else if f < 40 {
        let t = (f - corner) / (40 - corner)
        // 入弯和落线用等加减速，中段匀速。声波到页签文字右缘前已经转到字下。
        let ramp: CGFloat = 0.20
        let inOut = min(t, 1 - t)
        let s = inOut < ramp ? (inOut * inOut / (2 * ramp)) : (inOut - ramp / 2)
        let travel = (t <= 0.5 ? s : 1 - ramp - s) / (1 - ramp)
        at = CGPoint(x: right - (right - end.x) * travel, y: end.y - (end.y - turn.y) * pow(1 - t, 5))
        peak += 10 - 4 * waveEase(t)
      } else {
        at = end
        peak += 6 * (1 - waveEase((f - 40) / 4))
      }
    }
    // 五柱等高相接的一拍，就把墨迹交给原生选中线的中心遮罩。最后八拍只扩展遮罩。
    let join = waveEase((f - 40) / 4)
    let width = stroke + (Icon.line.width / CGFloat(Icon.bars.count) - stroke) * join
    step += (width - step) * join
    let ink = Tokens.V1.Color.ok.mix(with: Tokens.V1.Color.accent, by: waveEase((f - 13) / 24))
    let top = Icon.bars[Icon.bars.count / 2].height
    for (index, item) in Icon.bars.enumerated() {
      let offset = CGFloat(index - Icon.bars.count / 2)
      let height = max(stroke, peak * item.height / top)
      let box = CGRect(x: at.x + offset * step - width / 2, y: at.y - height / 2, width: width, height: height)
      context.fill(Path(roundedRect: box, cornerRadius: stroke / 2 * (1 - join)), with: .color(ink))
    }
  }

  // 两侧用同一轮廓，过分界线时逐像素切换前景色，不经过灰色中间态。
  private func draw(_ context: inout GraphicsContext, pose: Pose, level: CGFloat, size: CGSize) {
    typealias Icon = Tokens.V1.BrandMark
    let bars = Icon.bars
    let peak = bars[bars.count / 2].height
    let from = Tokens.V1.Size.railWaveStroke
    let travel = pose.lift * (0.78 + 0.22 * pose.landing)
    let width = from + (Icon.barWidth - from) * travel
    let step = (source.width - from) / CGFloat(bars.count - 1)
    var left = context
    left.clip(to: Path(CGRect(x: 0, y: 0, width: rail.maxX, height: size.height)))
    var right = context
    right.clip(to: Path(CGRect(x: rail.maxX, y: 0, width: size.width - rail.maxX, height: size.height)))
    for (index, bar) in bars.enumerated() {
      let offset = CGFloat(index - bars.count / 2)
      let dx = step * offset
      let x = pose.point.x + (dx + (bar.centerX - bars[bars.count / 2].centerX - dx) * travel) * pose.squeeze
      let profile = RailWave.profile[index]
      let flying = profile + (pose.peak * bar.height / peak - profile) * pose.lift
      let half = max(Icon.barWidth / 2, (target.height * level * bar.height / peak / 2 * scale).rounded() / scale)
      let h = flying + (half * 2 - flying) * pose.landing
      let box = CGRect(x: x - width / 2, y: pose.point.y - h / 2, width: width, height: h)
      let path = Path(roundedRect: box, cornerRadius: width / 2)
      let ink = offset == 0 ? Tokens.V1.Color.brandCenterBar : Tokens.V1.Color.brandBar
      left.fill(path, with: .color(ink))
      right.fill(path, with: .color(Tokens.V1.Color.ok))
    }
  }
}

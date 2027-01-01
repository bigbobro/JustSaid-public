import AppKit
import Combine
import JustSaidCore
import QuartzCore
import SwiftUI

private struct SummarySweepKey: EnvironmentKey { static let defaultValue: SummarySweep? = nil }

extension EnvironmentValues {
  var nowSweep: SummarySweep? {
    get { self[SummarySweepKey.self] }
    set { self[SummarySweepKey.self] = newValue }
  }
}

/// 小结和回看会各自重建内容。一次点名在会中页只有一个起点，只有底色按帧读取它。
struct SummarySweep: Equatable {
  let start: TimeInterval
  let reduced: Bool
  var dismissed: TimeInterval?

  var duration: TimeInterval {
    if dismissed != nil { return Tokens.V1.Motion.fast }
    return reduced ? Tokens.V1.Motion.shimmer : Tokens.V1.Motion.callSweep * 2 + Tokens.V1.Motion.base
  }

  struct Light {
    let phase: CGFloat?
    let alpha: Double
  }

  func light(at now: TimeInterval) -> Light? {
    let t = max(0, (dismissed ?? now) - start)
    let fade = Tokens.V1.Motion.fast
    func eased(_ fraction: Double) -> Double {
      let v = min(1, max(0, fraction))
      return v * v * (3 - 2 * v)
    }
    let peak = Tokens.V1.Size.callSweepPeak * (dismissed.map { 1 - eased((now - $0) / fade) } ?? 1)
    if reduced {
      let weight = eased(min(t, Tokens.V1.Motion.shimmer - t) / fade)
      return Light(phase: nil, alpha: peak * 0.5 * weight)
    }
    let pass = Tokens.V1.Motion.callSweep
    let second = pass + Tokens.V1.Motion.base
    guard t < pass || (t >= second && t < second + pass) else { return nil }
    let elapsed = t >= second ? t - second : t
    return Light(phase: elapsed / pass, alpha: peak * eased(min(elapsed, pass - elapsed) / fade))
  }
}

struct SummaryCallLight: View {
  let sweep: SummarySweep

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
      if let light = sweep.light(at: CACurrentMediaTime()) {
        if let phase = light.phase {
          Canvas { context, size in
            let half = size.width * Tokens.V1.Size.callSweepFraction / 2
            let center = size.width * (phase * 1.12 - 0.06)
            let stops = (0...24).map { index -> Gradient.Stop in
              let t = Double(index) / 24
              let weight = pow(sin(.pi * t), 2.6)
              return Gradient.Stop(color: Tokens.V1.Color.hot.opacity(weight * light.alpha), location: t)
            }
            let start = CGPoint(x: center - half, y: size.height / 2 - half * 0.18)
            let end = CGPoint(x: center + half, y: size.height / 2 + half * 0.18)
            context.fill(Path(CGRect(origin: .zero, size: size)),
              with: .linearGradient(Gradient(stops: stops), startPoint: start, endPoint: end))
          }
        } else {
          Tokens.V1.Color.hot.opacity(light.alpha)
        }
      }
    }
    .runtimeAccessibilityIdentifier("cockpit.name-alert.sweep")
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

struct MeetingCallLightSource: ViewModifier {
  let coordinator: AppCoordinator
  let alerts: NameAlertSession?
  let live: Bool
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var sweep: SummarySweep?

  func body(content: Content) -> some View {
    content
      .environment(\.nowSweep, sweep)
      // newEvents 只发新命中，重开主窗或切回会中时不读取 pending 补播。
      .onReceive(alerts?.newEvents ?? Empty<NameAlertEvent, Never>().eraseToAnyPublisher()) { _ in
        guard live, coordinator.workspaceMode == .cockpit, coordinator.hasKeyMeetingWindow else { return }
        sweep = SummarySweep(start: CACurrentMediaTime(), reduced: reduced)
      }
      .onReceive(alerts?.$pendingEvent.eraseToAnyPublisher() ?? Empty<NameAlertEvent?, Never>().eraseToAnyPublisher()) {
        if $0 == nil, sweep != nil, sweep?.dismissed == nil { sweep?.dismissed = CACurrentMediaTime() }
      }
      .task(id: sweep) {
        guard let current = sweep else { return }
        do { try await Task.sleep(for: .seconds(current.duration)) } catch { return }
        if current == sweep { sweep = nil }
      }
      .onChange(of: live) { _, live in if !live { sweep = nil } }
      .onReceive(coordinator.$workspaceMode) { if $0 != .cockpit { sweep = nil } }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in sweep = nil }
      .onChange(of: reduced) { _, _ in sweep = nil }
      .onDisappear { sweep = nil }
  }
}

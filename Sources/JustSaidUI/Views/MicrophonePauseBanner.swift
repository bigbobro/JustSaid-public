import SwiftUI

/// 麦克风暂停是单路静音，和仍在录音的「闲聊中」可以同时发生。
/// 主窗与悬浮小窗使用同一个计时和提醒。忘记恢复会漏录发言，满三分钟原位换句。
public struct MicrophonePauseBanner: View {
  public static let reminderThreshold: TimeInterval = 180

  public let isPaused: Bool
  /// 呈现宿主在暂停开始时记下起点。采集层独立维护会议里的权威暂停区间。
  public let pausedAt: Date?
  /// 两个墙钟时刻之间落在睡眠暂停里的秒数(`RecordingSession.sleepPausedDuration`)。
  /// 已暂停时长 = 墙钟差减去它,与会议时间轴同轴;整场睡眠暂停中计时停住。
  public let sleepPausedDuration: (Date, Date) -> TimeInterval
  private let density: NoticeDensity
  public let onResume: () -> Void

  public init(
    isPaused: Bool,
    pausedAt: Date?,
    sleepPausedDuration: @escaping (Date, Date) -> TimeInterval = { _, _ in 0 },
    density: NoticeDensity = .regular,
    onResume: @escaping () -> Void
  ) {
    self.isPaused = isPaused
    self.pausedAt = pausedAt
    self.sleepPausedDuration = sleepPausedDuration
    self.density = density
    self.onResume = onResume
  }

  static func message(reminder: Bool) -> String {
    reminder ? "麦克风已暂停，别忘了恢复" : "麦克风已暂停，对方照录"
  }

  private var isCompact: Bool { density == .compact }
  private var identifier: String { isCompact ? "compact.mic-paused" : "banner.mic-paused" }

  public var body: some View {
    if isPaused {
      TimelineView(.periodic(from: pausedAt ?? .now, by: 1)) { context in
        let start = pausedAt ?? context.date
        let elapsed = context.date.timeIntervalSince(start) - sleepPausedDuration(start, context.date)
        let reminder = elapsed >= Self.reminderThreshold
        let message = Self.message(reminder: reminder)
        NoticeShell(
          level: .warn, systemImage: isCompact ? "pause" : "mic.slash.fill",
          text: message, density: density, emphasizeMessage: reminder
        ) {
          Text(ElapsedTime.shortLabel(elapsed))
            .font(Tokens.V1.Text.timecode.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize()
            .runtimeAccessibilityIdentifier("\(identifier).elapsed")
          resumeButton
        }
        .runtimeAccessibilityIdentifier(
          reminder ? "\(identifier).reminder" : "\(identifier).status", probeLabel: message)
      }
      .runtimeAccessibilityIdentifier(identifier)
    }
  }

  private var resumeButton: some View {
    Group {
      if isCompact {
        Button(action: onResume) { Label("恢复麦克风", systemImage: "mic") }
          .buttonStyle(
            .v1Outline.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font)
          )
          .fixedSize()
      } else {
        Button("恢复麦克风", action: onResume).buttonStyle(.v1Outline)
      }
    }
    .accessibilityLabel("恢复麦克风，本侧重新开始收音")
    .runtimeAccessibilityIdentifier("\(identifier).resume")
  }
}

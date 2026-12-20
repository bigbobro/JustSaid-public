import SwiftUI

/// 一场会的**结论**:这场会好了没有。首页与会议库共用判定，首页把完成态写成「已有纪要」。
///
/// 2026-09-20 owner:会议库原来是精转、纪要、完备度三列对勾,要人三列扫过去自己心算
/// 「都齐了吗」,而且完备度的两种勾(自动判齐 vs 手工确认过)只差一个圈,读不出来。
/// 三列是过程,结论只有一个,所以收敛成这一枚胶囊;细节留给悬停与点开的浮层。
/// 2026-12-09 起(capture-source-exit 票 04)录音缺口不再进结论:缺口只是历史状态,不用谁去处理,
/// 由会名旁的标签说明;这枚胶囊只说精转和纪要。
/// 颜色只给要你处理的状态(ui-polish B-01):「已完成」不画底、不写字,只留一枚 `color-ink-3` 的勾。
public struct MeetingOutcomePill: View {
  public enum Outcome {
    case processing(String)
    case attention(String)
    case done(String)
    case pending(String)

    var label: String {
      switch self {
      case .processing(let text), .attention(let text), .done(let text), .pending(let text):
        return text
      }
    }

    var symbol: String {
      switch self {
      case .processing: return "clock"
      case .attention: return "exclamationmark.triangle"
      case .done: return "checkmark"
      case .pending: return "minus"
      }
    }

    var foreground: Color {
      switch self {
      case .processing: return Tokens.V1.Color.accent
      case .attention: return Tokens.V1.Color.warn
      case .done: return Tokens.V1.Color.ink3
      case .pending: return Tokens.V1.Color.ink3
      }
    }

    var isDone: Bool {
      if case .done = self { return true }
      return false
    }

    var background: Color {
      switch self {
      case .processing: return Tokens.V1.Color.accentSoft
      case .attention: return Tokens.V1.Color.warnSoft
      case .done: return .clear
      case .pending: return Tokens.V1.Color.paper3
      }
    }
  }

  private let outcome: Outcome

  public init(_ outcome: Outcome) {
    self.outcome = outcome
  }

  /// 从精转与纪要的状态推出结论。顺序即优先级:处理中 > 要你处理 > 已完成 > 还差哪一步。
  /// 录音缺口不参与(票 04,见类型注释)。
  public static func outcome(for state: MeetingPipelineState) -> Outcome {
    if state.transcription == .inProgress { return .processing("正在转写") }
    if state.minutes == .inProgress { return .processing("正在生成纪要") }
    if state.transcription == .failed { return .attention("转写失败") }
    if state.minutes == .failed { return .attention("纪要失败") }
    if state.hasFormalMinutes { return .done("已完成") }
    return .pending(state.transcription == .completed ? "待纪要" : "待转写")
  }

  public var body: some View {
    Label(outcome.label, systemImage: outcome.symbol)
      .labelStyle(OutcomeLabelStyle(iconOnly: outcome.isDone))
      .font(Tokens.V1.Text.meta.font)
      .lineLimit(1)
      .foregroundStyle(outcome.foreground)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .background(outcome.background, in: Capsule())
      .accessibilityLabel(outcome.label)
      .runtimeAccessibilityIdentifier("meeting.outcome.\(outcome.label)")
  }
}

/// 「已完成」只画勾;其余状态字形加字。
private struct OutcomeLabelStyle: LabelStyle {
  let iconOnly: Bool

  func makeBody(configuration: Configuration) -> some View {
    if iconOnly {
      configuration.icon
    } else {
      Label(configuration)
    }
  }
}

import SwiftUI

/// 一场会的**结论**:这场会好了没有。首页与会议库共用判定，首页把完成态写成「已有纪要」。
///
/// 2026-09-20 owner:会议库原来是精转、纪要、完备度三列对勾,要人三列扫过去自己心算
/// 「都齐了吗」,而且完备度的两种勾(自动判齐 vs 手工确认过)只差一个圈,读不出来。
/// 三列是过程,结论只有一个,所以收敛成这一个词;细节留给悬停与点开的浮层。
/// 2026-12-09 起(capture-source-exit 票 04)录音缺口不再进结论:缺口只是历史状态,不用谁去处理,
/// 由会名旁的标签说明;这里只说精转和纪要。
/// 状态旁的图标不单用颜色传达信息。还没开始处理时只显示文字。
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

    /// 列表里写的字。
    var text: String { isDone ? "已有纪要" : label }

    var foreground: Color {
      if case .attention = self { return Tokens.V1.Color.warn }
      return Tokens.V1.Color.ink3
    }

    var symbol: String? {
      switch self {
      case .processing: "clock.arrow.circlepath"
      case .attention: "exclamationmark.circle"
      case .done: "checkmark"
      case .pending: nil
      }
    }

    var isDone: Bool {
      if case .done = self { return true }
      return false
    }
  }

  private let outcome: Outcome

  public init(_ outcome: Outcome) {
    self.outcome = outcome
  }

  /// 从精转与纪要的状态推出结论。顺序即优先级:录制中 > 处理中 > 要你处理 > 已完成 > 还差哪一步。
  /// 录音缺口不参与(票 04,见类型注释)。
  public static func outcome(for state: MeetingPipelineState) -> Outcome {
    if state.isRecording { return .processing("录制中") }
    if state.transcription == .inProgress { return .processing(state.isQueued ? "排队中" : "正在转写") }
    if state.minutes == .inProgress { return .processing("正在生成纪要") }
    if state.transcription == .failed { return .attention("转写失败") }
    if state.minutes == .failed { return .attention("纪要失败") }
    if state.hasFormalMinutes { return .done("已完成") }
    if state.transcription == .notStarted, state.cannotTranscribe { return .pending("没有录音") }
    return .pending(state.transcription == .completed ? "待纪要" : "待转写")
  }

  public var body: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      if let symbol = outcome.symbol {
        Image(systemName: symbol)
          .frame(width: Tokens.V1.Size.statusIcon)
          .accessibilityHidden(true)
      }
      Text(outcome.text).lineLimit(1)
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(outcome.foreground)
    .runtimeAccessibilityIdentifier("meeting.outcome.\(outcome.text)")
  }
}

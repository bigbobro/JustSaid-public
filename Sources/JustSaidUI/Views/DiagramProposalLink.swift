import JustSaidCore
import SwiftUI

/// 只在会中整理区注入。重新取录音身份与原话，不依赖是否打开了问答或个人视角。
struct DiagramHistorySource: Sendable {
  let excludedRanges: [ExcludedRange]
  let resolve: @MainActor @Sendable (SummaryVisualization) -> (topicID: UUID, live: MeetingFocusSource)?
}

private struct DiagramHistoryKey: EnvironmentKey {
  static let defaultValue: DiagramHistorySource? = nil
}

extension EnvironmentValues {
  var diagramHistory: DiagramHistorySource? {
    get { self[DiagramHistoryKey.self] }
    set { self[DiagramHistoryKey.self] = newValue }
  }
}

struct DiagramProposalLink: View {
  private typealias V1 = Tokens.V1
  let source: DiagramHistorySource
  let diagram: SummaryVisualization
  let onJump: (TimeInterval) -> Void
  @Environment(\.meetingClockUsesHours) private var usesHours
  @State private var proposal: LiveDiagramProposal?
  @State private var action: Action?
  @State private var presented = false

  private enum Action: Equatable { case open, jump(TimeInterval) }

  // 换场、改图、追标均让旧按钮和旧浮层失效。正常转写增长不重复读盘。
  struct Identity: Hashable {
    let directory: URL
    let meetingID: UUID
    let topicID: UUID
    let edgeID: UUID
    let exclusions: [ClosedRange<TimeInterval>]
  }
  let identity: Identity

  var body: some View {
    HStack(spacing: 0) {
      if let proposal {
        let time = MeetingClock.label(proposal.anchor, usesHours: usesHours)
        Button { action = .open } label: {
          HStack(spacing: V1.Space.s2xs) {
            Text("回看 \(time) 的提议")
            Image(systemName: "chevron.right").font(V1.Text.micro.font)
          }
          .foregroundStyle(V1.Color.accent)
        }
        .buttonStyle(.v1Quiet.height(V1.Size.controlSm).labelFont(V1.Text.meta.font))
        .runtimeAccessibilityIdentifier("summary.flow.review")
        .sheet(isPresented: $presented, onDismiss: { action = nil }) {
          VStack(spacing: V1.Space.sm) {
            HStack {
              Text("\(time) 的提议").font(V1.Text.title.font).foregroundStyle(V1.Color.ink)
              Spacer()
              Button { presented = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.v1Icon)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭图表")
                .runtimeAccessibilityIdentifier("summary.flow.review.close")
            }
            ScrollView {
              proposal.diagram.makeView { seconds in action = .jump(seconds) }
                .environment(\.diagramHistory, nil)
            }
            .frame(height: V1.Size.settingsSheetMinHeight)
          }
          .padding(V1.Space.lg)
          .frame(width: V1.Size.readingMeasure)
          .background(V1.Color.raised)
          .runtimeAccessibilityIdentifier("summary.flow.review.sheet")
        }
      }
    }
    .task { proposal = await read() }
    .task(id: action) {
      guard let request = action else { return }
      // 入口和浮层都可能已停留很久。打开和回跳前都重查同场来源，避免追标后仍响应旧操作。
      let fresh = await read()
      guard !Task.isCancelled else { return }
      action = nil
      guard let fresh, fresh == proposal else {
        presented = false
        proposal = nil
        return
      }
      switch request {
      case .open: presented = true
      case .jump(let seconds):
        presented = false
        onJump(seconds)
      }
    }
  }

  private var current: MeetingFocusSource? {
    guard let match = source.resolve(diagram), match.topicID == identity.topicID,
      match.live.meetingID == identity.meetingID, match.live.directory == identity.directory
    else { return nil }
    return match.live
  }

  private func read() async -> LiveDiagramProposal? {
    guard let live = current else { return nil }
    let result = await LiveDiagramProposal.read(
      directory: live.directory, meetingID: live.meetingID, topicID: identity.topicID,
      current: diagram, segments: live.segments, excludedRanges: source.excludedRanges)
    guard !Task.isCancelled, current != nil else { return nil }
    return result
  }
}

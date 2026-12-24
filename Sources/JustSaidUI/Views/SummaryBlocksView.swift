import JustSaidCore
import SwiftUI

/// 会中慢路话题和个人视角共用的有序块列表。一句话沿用要点行，图形沿用七种表达，
/// 组标题用段落小标题。见设计系统 README「会中原生块」。
struct SummaryBlocksView: View {
  @Environment(\.liveReferenceNames) private var names
  let blocks: [SummaryBlock]
  let fontSize: CGFloat
  var textColor: Color = Tokens.V1.Color.content
  var textMeasure: CGFloat = .infinity
  @Binding var openSourceID: UUID?
  /// 驾驶舱把这张图挪到讨论列时，这里不再重复画。下标按话题里的图形顺序。
  var hiddenChart: Int? = nil
  var onSaveSourceAsNote: ((SummarySourceReference) -> Void)? = nil
  let onJumpToTranscript: (TimeInterval) -> Void
  var onExcludeBulletAnchor: ((TimeInterval) -> Void)? = nil

  var body: some View {
    let charts = Dictionary(
      uniqueKeysWithValues: blocks.filter { $0.visualization != nil }.enumerated().map { ($1.id, $0) })
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
        if let group = block.group, index == 0 || blocks[index - 1].group != group {
          Text(MeetingTranscriptSnapshot.renderSpeakerReferences(group, names: names))
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, index == 0 ? 0 : Tokens.V1.Space.md - Tokens.V1.Space.sm)
            .runtimeAccessibilityIdentifier("summary.block.group.\(block.id)")
        }
        if let bullet = block.bullet {
          BulletRow(
            bullet: bullet, typeTag: block.inferred ? "推断" : nil, fontSize: fontSize,
            textColor: textColor, isSourceOpen: openSourceID == block.id,
            onToggleSource: { openSourceID = openSourceID == block.id ? nil : block.id },
            onSaveSourceAsNote: onSaveSourceAsNote, onJumpToTranscript: onJumpToTranscript,
            onExcludeBulletAnchor: onExcludeBulletAnchor)
            .frame(maxWidth: textMeasure, alignment: .leading)
            .runtimeAccessibilityIdentifier("summary.block.\(block.id)")
        } else if let chart = block.visualization, charts[block.id] != hiddenChart {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            chart.makeView(onJumpToTranscript: onJumpToTranscript)
            if let source = block.source {
              ChartSourceLine(
                id: block.id, source: source, openSourceID: $openSourceID,
                onSaveSourceAsNote: onSaveSourceAsNote, onJumpToTranscript: onJumpToTranscript)
            }
          }
          .runtimeAccessibilityIdentifier("summary.block.\(block.id)")
        }
      }
    }
  }
}

/// 图下一行的原话时码，点开同一个原话弹层。
private struct ChartSourceLine: View {
  let id: UUID
  let source: SummarySourceReference
  @Binding var openSourceID: UUID?
  let onSaveSourceAsNote: ((SummarySourceReference) -> Void)?
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.liveSpeakerLabels) private var speakerLabels
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    let open = Binding(
      get: { openSourceID == id }, set: { if !$0, openSourceID == id { openSourceID = nil } })
    Button {
      openSourceID = openSourceID == id ? nil : id
    } label: {
      Text(MeetingClock.label(seconds: source.transcriptAnchor, usesHours: usesHours))
        .font(Tokens.V1.Text.timecode.font)
        .foregroundStyle(Tokens.V1.Color.accent)
        .underline(openSourceID == id)
        .fixedSize()
    }
    .buttonStyle(.plain)
    .popover(isPresented: open, arrowEdge: .trailing) {
      SourcePopoverView(
        reference: source, speakerLabels: speakerLabels,
        onSaveAsNote: onSaveSourceAsNote.map { save in
          {
            save(source)
            openSourceID = nil
          }
        },
        onJumpToTranscript: {
          onJumpToTranscript(source.transcriptAnchor)
          openSourceID = nil
        },
        onJumpToLine: source.lines.count > 1 ? { time in
          onJumpToTranscript(time)
          openSourceID = nil
        } : nil)
    }
    .help("展开查看原话")
    .accessibilityLabel("原话，展开查看原文")
    .runtimeAccessibilityIdentifier("summary.block.source.\(id)")
  }
}

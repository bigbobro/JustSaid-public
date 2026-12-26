import JustSaidCore
import SwiftUI

/// 会中慢路话题和个人视角共用的有序块列表。一句话沿用要点行，图形沿用七种表达，
/// 组名管下面一组块，字号跟正文同倍率。见设计系统 README「会中原生块」。
struct SummaryBlocksView: View {
  @Environment(\.figureReading) private var reading
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.savedNotes) private var savedNotes
  @State private var columnWidth: CGFloat = 0
  let blocks: [SummaryBlock]
  let fontSize: CGFloat
  var textColor: Color = Tokens.V1.Color.content
  var textMeasure: CGFloat = .infinity
  @Binding var openSourceID: UUID?
  /// 驾驶舱把这张图挪到讨论列时，这里不再重复画。下标按话题里的图形顺序。
  var hiddenChart: Int? = nil
  var onSaveSourceAsNote: ((SummarySourceReference) -> Void)? = nil
  let onJumpToTranscript: (TimeInterval) -> Void
  var onExcludeBullet: ((UUID) -> Void)? = nil
  /// 这一块存进补充记录写成什么。只有个人视角给，话题里不能存。
  var note: ((SummaryBlock) -> SavedNote?)? = nil

  /// 这一块前面要不要写组名：和上一块不同组才写。
  private func startsGroup(_ index: Int, in blocks: [SummaryBlock]) -> Bool {
    guard let group = blocks[index].group else { return false }
    return index == 0 || blocks[index - 1].group != group
  }

  private func chartSpacing(_ index: Int, in blocks: [SummaryBlock]) -> CGFloat {
    guard index > 0, !startsGroup(index, in: blocks) else { return 0 }
    let previous = blocks[index - 1]
    if previous.visualization != nil, previous.group == blocks[index].group,
      let reading, !reading.wrappedValue.expanded(previous.id), !reading.wrappedValue.expanded(blocks[index].id) {
      return Tokens.V1.Space.xs - Tokens.V1.Space.sm
    }
    return Tokens.V1.Space.md - Tokens.V1.Space.sm
  }

  var body: some View {
    let charts = Dictionary(
      uniqueKeysWithValues: blocks.filter { $0.visualization != nil }.enumerated().map { ($1.id, $0) })
    // 移到别处的图不参与分组：组里只剩它时，组名也不留。
    let shown = blocks.filter { charts[$0.id] == nil || charts[$0.id] != hiddenChart }
    let groupStyle = Tokens.V1.Text.strong
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      ForEach(Array(shown.enumerated()), id: \.element.id) { index, block in
        if let group = block.group, startsGroup(index, in: shown) {
          Text(MeetingTranscriptSnapshot.renderSpeakerReferences(group, names: names))
            .readingText(groupStyle, size: fontSize * groupStyle.size / Tokens.V1.Text.body.size)
            .foregroundStyle(Tokens.V1.Color.content)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: textMeasure, alignment: .leading)
            .padding(.top, index == 0 ? 0 : Tokens.V1.Space.md - Tokens.V1.Space.sm)
            .padding(.bottom, Tokens.V1.Space.xs - Tokens.V1.Space.sm)
            .runtimeAccessibilityIdentifier("summary.block.group.\(block.id)")
        }
        if let bullet = block.bullet {
          BulletRow(
            bullet: bullet, typeTag: block.inferred ? "推断" : nil, fontSize: fontSize,
            textColor: textColor, isSourceOpen: openSourceID == block.id,
            onToggleSource: { openSourceID = openSourceID == block.id ? nil : block.id },
            onSaveSourceAsNote: onSaveSourceAsNote, onJumpToTranscript: onJumpToTranscript,
            onExcludeBullet: onExcludeBullet)
            .frame(maxWidth: textMeasure, alignment: .leading)
            .runtimeAccessibilityIdentifier("summary.block.\(block.id)")
            .readingRow(block.id, enabled: reading != nil)
            .savableAsNote(note?(block), in: savedNotes, identifier: "focus.save.\(block.id)")
        } else if let chart = block.visualization {
          chart.makeView(onJumpToTranscript: onJumpToTranscript)
            .environment(\.figureSource, block.source.map { source in
              AnyView(ChartSourceLine(
                id: block.id, source: source, openSourceID: $openSourceID,
                onSaveSourceAsNote: onSaveSourceAsNote, onJumpToTranscript: onJumpToTranscript))
            })
            .environment(\.figureSourceAction, block.source == nil ? nil : {
              openSourceID = openSourceID == block.id ? nil : block.id
            })
            .liveChart(block.id, reading: reading)
            .runtimeAccessibilityIdentifier("summary.block.\(block.id)")
            .padding(.top, chartSpacing(index, in: shown))
            .padding(
              .bottom,
              index + 1 < shown.count && shown[index + 1].visualization == nil && !startsGroup(index + 1, in: shown)
                ? Tokens.V1.Space.s2xs : 0)
            .savableAsNote(note?(block), in: savedNotes, identifier: "focus.save.\(block.id)")
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
    .environment(\.figureColumnWidth, max(0, columnWidth - 2 * Tokens.V1.Space.md))
  }
}

/// 图标题行的原话时码，点开同一个原话弹层。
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

import JustSaidCore
import SwiftUI

/// 一条补充记录的正文，会中「记录」和会后「补充记录」共用。存下的回答和判断，来历单独一行，
/// 正文超过四行先收着；手写的和标记的照原样全显示。
struct NoteBodyText: View {
  let text: String
  let color: Color
  let identifier: String
  /// 会中一行合成一个读屏元素，再挂一份文字会念两遍。
  var labelsPlainText = true

  @Environment(\.textScale) private var textScale
  @State private var isExpanded = false
  @State private var shownHeight: CGFloat = 0
  @State private var fullHeight: CGFloat = 0

  private static let foldedLines = 4

  var body: some View {
    if let (body, origin) = SavedNote.split(text) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        paragraph(body)
          .lineLimit(isExpanded ? nil : Self.foldedLines)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
          // 不限行数时有多高，拿来判断收没收住。
          .background(alignment: .top) {
            paragraph(body)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
              .hidden()
              .accessibilityHidden(true)
          }
          .runtimeAccessibilityIdentifier(identifier, probeLabel: body)
        if isExpanded || fullHeight > shownHeight + 1 {
          let title = isExpanded ? "收起" : "展开"
          // 可点的高到 control-sm，多出来的上下让回去，字的位置不动。
          let reach = (Tokens.V1.Size.controlSm - Tokens.V1.Text.meta.size) / 2
          Button { isExpanded.toggle() } label: {
            Text(title)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.accent)
              .runtimeAccessibilityIdentifier(identifier + ".fold", probeLabel: title)
              .padding(.vertical, reach)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.vertical, -reach)
        }
        Text(origin)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier(identifier + ".origin", probeLabel: origin)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      paragraph(text).runtimeAccessibilityIdentifier(identifier, probeLabel: labelsPlainText ? text : nil)
    }
  }

  private func paragraph(_ text: String) -> some View {
    Text(text)
      .readingText(size: textScale.size(Tokens.V1.Text.body.size))
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 会后笔记按时间从早到晚，只把 NotesWriter 已落盘的时间戳变成回跳入口。
/// 一条条流水，行间细线，不套卡；正文列和右栏同一种画法，滚动和内距由外层给。
struct MeetingNotesDocumentView: View {
  let entries: [MeetingNoteEntry]
  let saved: SavedNotes?
  let onJumpToTranscript: (TimeInterval) -> Void

  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
        let hasImage = if case .image = entry.source { true } else { false }
        HStack(alignment: hasImage ? .top : .firstTextBaseline, spacing: .zero) {
          if let seconds = entry.seconds, let timecode = entry.timecode {
            let label = MeetingClock.label(timecode: timecode, usesHours: usesHours)
            NoteTimecodeButton(label: label) { onJumpToTranscript(seconds) }
              .frame(height: hasImage ? Tokens.V1.Size.noteImageHeight : nil)
              .accessibilityLabel("回跳转写 \(label)")
              .help("回跳到这一刻的转写")
          } else {
            // 没有时间戳的笔记也要对齐,否则整列文字会左右错开。
            Color.clear.frame(width: Tokens.V1.Size.transcriptColTime, height: 1)
          }
          if case .image(let image) = entry.source {
            NoteImageBody(image: image, paths: saved?.paths, color: Tokens.V1.Color.ink2)
          } else {
            NoteBodyText(text: entry.text, color: Tokens.V1.Color.ink2, identifier: "library.note.\(index)")
          }
        }
        .noteDeletion(entry, saved: saved, index: index)
        .padding(.vertical, Tokens.V1.Space.xs)
        .overlay(alignment: .top) {
          if index > 0 {
            Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("library.anchored-notes")
  }
}

extension View {
  @ViewBuilder
  fileprivate func noteDeletion(
    _ entry: MeetingNoteEntry, saved: SavedNotes?, index: Int
  ) -> some View {
    if let saved {
      modifier(
        NoteDeleteAction(
          deletion: saved.deletion, id: entry.id, identifier: "library.note.\(index).delete",
          enabled: !entry.isPending, delete: { saved.delete(entry) }))
    } else {
      self
    }
  }
}

/// 补充记录的时间：和要点句末的时码一样用墨青，悬停加下划线。
private struct NoteTimecodeButton: View {
  let label: String
  let action: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      Text(label)
        .font(Tokens.V1.Text.timecode.font)
        .monospacedDigit()
        .foregroundStyle(Tokens.V1.Color.accent)
        .underline(isHovering)
        .frame(width: Tokens.V1.Size.transcriptColTime, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
  }
}

import SwiftUI

/// 会后笔记保留原文顺序，只把 NotesWriter 已落盘的时间戳变成回跳入口。
/// 一条条流水，行间细线，不套卡；正文列和右栏同一种画法，滚动和内距由外层给。
struct MeetingNotesDocumentView: View {
  let entries: [MeetingNoteEntry]
  let onJumpToTranscript: (TimeInterval) -> Void

  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
        HStack(alignment: .firstTextBaseline, spacing: .zero) {
          if let seconds = entry.seconds, let timecode = entry.timecode {
            let label = MeetingClock.label(timecode: timecode, usesHours: usesHours)
            NoteTimecodeButton(label: label) { onJumpToTranscript(seconds) }
              .accessibilityLabel("回跳转写 \(label)")
              .help("回跳到这一刻的转写")
          } else {
            // 没有时间戳的笔记也要对齐,否则整列文字会左右错开。
            Color.clear.frame(width: Tokens.V1.Size.transcriptColTime, height: 1)
          }
          Text(entry.text)
            .readingText(size: textScale.size(Tokens.V1.Text.body.size))
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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

import JustSaidCore
import SwiftUI

/// 第一行给出要找的东西，线索只用来区分同名会议、同一句话与同类待办。
struct LocalFindResult: View {
  let hit: LocalFindHit
  let term: String
  let recording: URL?
  let selected: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Image(systemName: symbol)
        .font(Tokens.V1.Text.body.font)
        .frame(width: Tokens.V1.Space.md)
        .foregroundStyle(Tokens.V1.Color.quietInk)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        primary
          .font(Tokens.V1.Text.body.font.weight(selected ? .semibold : .regular))
          .foregroundStyle(Tokens.V1.Color.readInk)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        context
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.quietInk)
          .lineLimit(1)
      }
    }
    .accessibilityElement(children: .combine)
    .help(hit.fullLabel)
  }

  private var symbol: String {
    switch hit {
    case .meeting: "doc.text"
    case .quote: "mic"
    case .todo(let item, _): item.status == .done ? "checkmark.circle" : "checklist"
    }
  }

  private var primary: Text {
    switch hit {
    case .meeting(let meeting):
      SearchSnippet.text(meeting.title, query: term)
    case .quote(_, let quote):
      SearchSnippet.text(quote.hit.text, query: term)
    case .todo(let item, _):
      SearchSnippet.text(item.title, query: term, options: [.caseInsensitive, .diacriticInsensitive])
    }
  }

  @ViewBuilder private var context: some View {
    switch hit {
    case .meeting(let meeting):
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(ChineseDateText.dayAndTime(meeting.startedAt)).fixedSize()
        if meeting.directory == recording {
          Text("录制中").fontWeight(.medium).fixedSize()
        } else if let seconds = meeting.duration {
          Text("·  \(ElapsedTime.minutesLabel(seconds))").fixedSize()
        }
        if let client = meeting.client, !client.isEmpty { Text("·  \(client)") }
      }
    case .quote(let meeting, let quote):
      HStack(spacing: Tokens.V1.Space.xs) {
        if !quote.hit.speaker.isEmpty { Text(quote.hit.speaker).layoutPriority(1) }
        Text(meeting.title).truncationMode(.middle)
        Text(ChineseDateText.day(meeting.startedAt)).fixedSize()
        if TranscriptAnchor(timecode: quote.hit.timestamp).seconds != nil {
          Text(quote.hit.timestamp).monospacedDigit().fixedSize()
        }
        if quote.total > 1 { Text("这场共 \(quote.total) 条").fixedSize() }
      }
    case .todo(let item, let match):
      HStack(spacing: Tokens.V1.Space.xs) {
        if item.status == .done { Text("已完成").fixedSize() }
        TodoHighlightedText(text: TodoText.assignee(item.assignee), query: term)
        Text(TodoText.duePhrase(item.due, now: .now, item: item)).fixedSize()
        if !match.fields.contains(.title) {
          if match.fields.contains(.note) {
            extra("备注", text: item.note)
          } else if let name = match.sourceMeetingTitles.first {
            extra("来源", text: name)
          }
        }
      }
    }
  }

  private func extra(_ label: String, text: String) -> some View {
    Text("·  \(label) ") + SearchSnippet.text(
      text.replacingOccurrences(of: "\n", with: " "), query: term, radius: 8,
      options: [.caseInsensitive, .diacriticInsensitive])
  }
}

extension LocalFindHit {
  @MainActor var fullLabel: String {
    switch self {
    case .meeting(let info): "会议，\(info.title)，\(ChineseDateText.dayAndTime(info.startedAt))"
    case .quote(let info, let quote):
      "原话，\(quote.hit.text)，\(quote.hit.speaker)，\(info.title)，\(quote.hit.timestamp)"
    case .todo(let item, _): "待办，\(item.title)，\(TodoText.assignee(item.assignee))"
    }
  }
}

extension LocalFindModel {
  var selectedLabel: String? {
    switch selection {
    case .hit(let id): (visibleMeetings + visibleQuotes + visibleTodos).first(where: { $0.id == id })?.fullLabel
    case .expandMeetings: "再显示 \(moreMeetings) 场"
    case .allQuotes: "在会议库查看全部 \(quoteCount) 条"
    case .allTodos: "在待办查看全部 \(todos.count) 条"
    case .retry: "重试"
    case nil: nil
    }
  }
}

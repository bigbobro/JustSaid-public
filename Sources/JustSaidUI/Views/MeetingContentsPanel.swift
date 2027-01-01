import JustSaidCore
import SwiftUI

/// 只负责显示。沿用源下标定位，题名相同或短链接会撞名时才加上题号。
enum MeetingTopicTitles {
  private static let linkLimit = 12

  static func short(_ title: String) -> String {
    title.count > linkLimit ? String(title.prefix(linkLimit)) + "…" : title
  }

  /// 传入已按显示名结算的题名，避免用内部说话人标记做比较。
  static func resolve(_ titles: [Int: String]) -> [Int: String] {
    let names = titles.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    let groups = Dictionary(grouping: names.values, by: short)
    var result: [Int: String] = [:]
    for (id, name) in names {
      let index = "议题 \(id + 1)"
      if name.isEmpty {
        result[id] = index
      } else if groups[short(name), default: []].count > 1 {
        result[id] = "\(index) · \(name)"
      } else {
        result[id] = name
      }
    }
    return result
  }

  static func resolve(_ topics: [SummaryTopic], names: [String: String]) -> [Int: String] {
    resolve(Dictionary(uniqueKeysWithValues: topics.enumerated().map { index, topic in
      (index, MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names))
    }))
  }
}

/// 会后目录的一份数据。左栏和「目录」弹层画的是同一份，页签只负责给。
struct MeetingContents {
  struct Entry: Identifiable {
    /// 键按先后序号给：旧留痕每次读都换话题 ID，拿它当键目录会整列重建。
    let id: String
    var isTopic = false
    var title: String
    /// 完整转写的起止时间。
    var time: String?
    var hasVisualization = false
    /// 最多三条要点，每条最多两行。
    var bullets: [String] = []
    var help: String
    var isEnabled = true
    /// 读过以后变浅。
    var fadesWhenRead = false
    var identifier: String
  }

  var entries: [Entry] = []
  /// 这一条上面画一道分隔线。
  var dividerBefore: String?
  /// 没有条目时写的那一句；nil 表示还没读完或这一版不列目录，先空着。
  var emptyHint: String?
  var identifier = "meeting.contents"
  var onSelect: (String) -> Void = { _ in }
}

/// 目录和正文之间的一点共用状态：读到哪一节、要跳到哪一节、页内回程。
/// 页面只在换节时写，不逐帧发布滚动位置。
@MainActor @Observable
final class MeetingContentsFocus {
  enum Request: Equatable {
    case section(String)
    case returnToReading
    case dismissReturn
  }

  var current: String?
  /// 页面处理完就清掉。
  var request: Request?
  /// 页内回程的字；有左栏时画在目录标题下面。
  var returnTitle: String?

  /// 换页签：上一签的当前节和没处理的跳转不带过去。
  func leaveTab() {
    current = nil
    request = nil
  }
}

/// 左侧目录栏，通到窗口顶。
struct MeetingContentsPanel: View {
  let contents: MeetingContents
  let focus: MeetingContentsFocus
  let onCollapse: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      V1SecondaryPanelHeader(title: "会议目录", titleIdentifier: "meeting.contents.heading") {
        Button(action: onCollapse) { Image(systemName: "sidebar.left") }
          .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
          .help("收起目录")
          .accessibilityLabel("收起目录")
          .runtimeAccessibilityIdentifier("meeting.contents.collapse")
      }
      .padding(.leading, Tokens.V1.Space.md)
      if let title = focus.returnTitle {
        LibraryReturnTrailBanner(
          backTitle: title, onBack: { focus.request = .returnToReading },
          onDismiss: { focus.request = .dismissReturn }
        )
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.bottom, Tokens.V1.Space.s2xs)
      }
      ScrollView {
        MeetingContentsList(contents: contents, focus: focus)
          .padding(.top, Tokens.V1.Space.s2xs)
          .padding(.bottom, Tokens.V1.Space.md)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .modifier(V1SecondaryPanelSurface())
    .runtimeAccessibilityIdentifier(contents.entries.isEmpty ? "meeting.contents" : contents.identifier)
  }
}

/// 目录列表本身，左栏和弹层共用。
struct MeetingContentsList: View {
  let contents: MeetingContents
  let focus: MeetingContentsFocus
  /// 弹层里选一项就关。
  var onSelected: () -> Void = {}

  /// 弹层宽，见设计系统 README「第二面板」。
  static let popoverWidth: CGFloat = 280
  private static let rowMinHeight = Tokens.V1.Size.control + Tokens.V1.Space.xs

  var body: some View {
    let current = contents.entries.firstIndex { $0.id == focus.current }
    let firstTopic = contents.entries.firstIndex(where: \.isTopic)
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if contents.entries.isEmpty, let hint = contents.emptyHint {
        V1EmptyState(inline: hint).padding(.horizontal, Tokens.V1.Space.sm)
          .runtimeAccessibilityIdentifier("meeting.contents.empty", probeLabel: hint)
      }
      ForEach(Array(contents.entries.enumerated()), id: \.element.id) { index, entry in
        if entry.id == contents.dividerBefore {
          Rectangle().fill(Tokens.V1.Color.rule)
            .frame(height: Tokens.V1.Size.controlRuleWidth)
            .padding(.horizontal, Tokens.V1.Space.sm)
            .padding(.vertical, Tokens.V1.Space.xs)
        }
        if index == firstTopic {
          Text("议题")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .padding(.horizontal, Tokens.V1.Space.sm)
            .padding(.top, Tokens.V1.Space.xs)
            .accessibilityAddTraits(.isHeader)
        }
        row(entry, selected: index == current, read: current.map { index < $0 } ?? false)
      }
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
  }

  @ViewBuilder
  private func timeAndTag(_ entry: MeetingContents.Entry) -> some View {
    if let time = entry.time {
      Text(time).font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(.control(Tokens.V1.Color.ink3))
        .runtimeAccessibilityIdentifier("meeting.contents.time")
    }
    if entry.hasVisualization { ChapterVisualizationTag() }
  }

  private func row(_ entry: MeetingContents.Entry, selected: Bool, read: Bool) -> some View {
    return Button {
      contents.onSelect(entry.id)
      onSelected()
    } label: {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(entry.title)
          .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
          .foregroundStyle(
            .control(
              selected ? Tokens.V1.Color.accent
                : entry.fadesWhenRead && read ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2))
          .lineLimit(2)
        if entry.time != nil || entry.hasVisualization {
          // 满一小时的时间更长，一行放不下就把「图表」换到下一行，时间不折。
          ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.V1.Space.xs) { timeAndTag(entry) }
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) { timeAndTag(entry) }
          }
        }
        ForEach(Array(entry.bullets.enumerated()), id: \.offset) { _, bullet in
          Text(bullet)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(.control(Tokens.V1.Color.ink2))
            .lineLimit(2)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .multilineTextAlignment(.leading)
      .padding(.vertical, Tokens.V1.Space.xs)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(maxWidth: .infinity, minHeight: Self.rowMinHeight, alignment: .leading)
      .contentShape(Rectangle())
      .modifier(V1SecondaryPanelRowSurface(selected: selected))
      .overlay(alignment: .leading) {
        if selected {
          Capsule().fill(Tokens.V1.Color.accent)
            .frame(width: Tokens.V1.Size.selectionEdge)
            .padding(.vertical, Tokens.V1.Space.xs)
            .allowsHitTesting(false)
        }
      }
    }
    .buttonStyle(V1PlainButtonStyle())
    .disabled(!entry.isEnabled)
    .help(entry.help)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier(entry.identifier, probeLabel: selected ? "selected" : nil)
  }
}

/// 分页那一行右端的「目录」。放得下时展开左栏，放不下时弹出同一份列表。
struct MeetingContentsEntryButton: View {
  let contents: MeetingContents
  let focus: MeetingContentsFocus
  let opensPopover: Bool
  var fit = MeetingToolsFit.full
  @Binding var isPresented: Bool
  let onExpand: () -> Void

  var body: some View {
    Button {
      if opensPopover { isPresented = true } else { onExpand() }
    } label: {
      Label("目录", systemImage: "list.bullet")
    }
    .buttonStyle(fit == .tightIcons ? .v1Icon : .v1Quiet)
    // 只剩图标时要靠它认出是什么。
    .help(fit.isIconOnly ? "目录" : "展开目录")
    .accessibilityLabel(fit.isIconOnly ? "目录" : "展开目录")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      ScrollView {
        MeetingContentsList(contents: contents, focus: focus) { isPresented = false }
          .padding(.vertical, Tokens.V1.Space.sm)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(width: MeetingContentsList.popoverWidth)
      .frame(maxHeight: Tokens.V1.Size.todoPopoverHeight)
      .runtimeAccessibilityIdentifier("chapter-directory")
    }
    .runtimeAccessibilityIdentifier("library.chapter-directory.trigger")
  }
}

extension MeetingLibraryView {
  /// 这场会有没有章节：三个页签合起来看，左栏在不在只由它定，切页签和换版本都不变。
  /// 按盘上的话题算，标闲聊、撤销时左栏也不来回出没；全被拿掉时栏里空着，正文写明原因（Iris 2026-12-23）。
  func meetingHasChapters(_ item: MeetingLibraryItem) -> Bool {
    guard let detail = model.artifactCache[item.id] else { return !model.hasFailedArtifacts(for: item) }
    return meetingPageMemory.hasChapters(key: "\(item.id)#\(model.artifactLoadRevision)") {
      if !SummaryMarkdownRenderer.topics(fromHistorySnapshots: detail.artifacts.summarySnapshots).isEmpty {
        return true
      }
      guard let raw = detail.artifacts.structuredMinutes,
        detail.artifacts.minutes.map({ MinutesStructuredView.canRender(document: raw, minutesMarkdown: $0) }) ?? true
      else {
        // 手改过、和结构对不上的正文照原文画，目录列它自己的二级标题。
        return detail.artifacts.structuredMinutes != nil
          && detail.artifacts.minutes.map { MarkdownSection.split($0).contains { $0.key != nil } } == true
      }
      let recap = MeetingRecap(document: raw)
      return MeetingRecapPage(
        recap: recap, display: raw, chapterMarkdown: nil,
        durationSeconds: item.endedAt.map(item.recordedDuration(until:)), onJumpToTranscript: { _ in },
        actionInput: RecapActionInput(recap: recap, meetingID: item.meetingID, editable: false)
      ).showsTableOfContents
    }
  }

  /// 话题时间要不要写小时，和正文同一个判断：整场到了一小时就都写。
  func topicClockUsesHours(_ topics: [SummaryTopic]) -> Bool {
    let duration = model.selectedItem.flatMap { item in item.endedAt.map(item.recordedDuration(until:)) } ?? 0
    return duration >= 3_600 || TopicTimeRangeDisplay.usesHours(topics.map(\.timeRangeLabel))
  }

  /// 会中话题的目录条目，完整转写和会中记录共用题名和时间写法。
  func topicEntries(_ topics: [SummaryTopic]) -> [MeetingContents.Entry] {
    let hours = topicClockUsesHours(topics)
    let names = model.liveTopicReferences(for: model.selectedItem)
    let titles = MeetingTopicTitles.resolve(topics, names: names)
    return topics.enumerated().map { index, topic in
      let title = titles[index] ?? "议题 \(index + 1)"
      let range = TopicTimeRangeDisplay.label(topic.timeRangeLabel, usesHours: hours)
      return .init(
        id: "chapter-\(index)", isTopic: true, title: title, help: title + "  " + range,
        identifier: "chapter.row-\(index)")
    }
  }
}

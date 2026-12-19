import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 会中记录页:会开的时候留下了什么。两样东西——机器边听边总结的「会中总结」,
  /// 和你自己随手记的「补充记录」。两段功能(版本回看、时间戳回跳)不丢。
  ///
  /// 正文套「这场会」的居中阅读列(ui-polish Q3),三个页签左缘对齐;分区标题和「这场会」
  /// 用同一个 `RecapSectionHeader`,不带数量、不加线(ui-polish B-24、F-12)。
  func inMeetingPage(_ item: MeetingLibraryItem) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        if foldsSummaryHistory(item) {
          SummaryUpdateHistory(records: item.inMeetingFailures.filter { $0.kind == .liveSummary })
            .id(item.id)
        }
        RecapSectionHeader(title: "会中总结")
          // 截图检查用它量会中记录阅读列的左缘(MeetingRecapShots.readingLeft)。
          .runtimeAccessibilityIdentifier("library.in-meeting.summary-header")
        SummaryTopicCardsDocumentView(
          topics: model.selectedHistoryTopics,
          emptyHint: model.inMeetingHistoryEmptyHint(),
          onJumpToTranscript: model.jumpToTranscript,
          embedded: true
        )
      }
      .padding(.vertical, Tokens.V1.Space.md)
      .modifier(InMeetingReadingColumn())
    }
    .rememberedScrollOffset(tabScrollBinding(for: .inMeeting))
    .runtimeAccessibilityIdentifier("library.in-meeting")
  }

  /// 版本选择:有多版时放在页签行右端(它管整页看哪一版),和「这场会」的版本选择同一个位置,
  /// 不随正文滚走(收尾修补;原在「会中总结」分区标题右端)。只有一版时不画。
  @ViewBuilder
  func inMeetingRevisionPicker() -> some View {
    if model.snapshots.count > 1 {
      Picker("看哪一版", selection: $model.snapshotID) {
        Text("全部").tag(nil as String?)
        ForEach(model.snapshots) { snapshot in
          Text(snapshot.label).tag(snapshot.id as String?)
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      // 按自己的内容取宽。原来借了会议库客户列的宽度(140),客户列收窄后跟着变形。
      .fixedSize()
      .help("会中每隔一段会总结一次,这里能回看某一次的会中总结")
      .runtimeAccessibilityIdentifier("library.in-meeting.history-revision-picker")
    }
  }

  /// 补充记录。2026-09-20 从正文搬到右栏:左边是机器边听边记的,右边是你自己写的,
  /// 并排看才对得上号——原来它排在总结留痕**下面**,要一直滚到底才看得见自己写过什么。
  /// `item` 传进来是因为记录按会议读盘,不从当前选中推。
  func inMeetingNotesRail(_ item: MeetingLibraryItem) -> some View {
    VStack(alignment: .leading, spacing: .zero) {
      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RecapSectionHeader(title: "补充记录")
          MeetingNotesDocumentView(
            entries: model.noteEntries(for: item),
            emptyHint: model.inMeetingNotesEmptyHint(),
            onJumpToTranscript: model.jumpToTranscript,
            embedded: true,
            compact: true
          )
        }
        .padding(Tokens.V1.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .frame(width: Tokens.V1.Size.meetingRailWidth, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Tokens.V1.Color.paper2)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
    }
    .runtimeAccessibilityIdentifier("meeting.notes-rail")
  }
}

/// 会中记录的阅读列。右边常驻补充记录栏（`meeting-rail-w`），阅读列若只在剩下的宽度里居中，
/// 左缘会比「这场会」和完整转写靠左一截。改成按整页宽居中（Q3「三个页签左缘对齐」），但不压到
/// 右栏：左缘取 min((整页宽 − 列宽) / 2, 整页宽 − 右栏 − space-xl − 列宽)，最少 `space-xl`。
/// 整页宽 1344 起三个页签左缘一致；更窄时列贴着右栏、靠左一些（ui-polish T6 评审）。
private struct InMeetingReadingColumn: ViewModifier {
  @State private var width: CGFloat = 0

  func body(content: Content) -> some View {
    let rail = Tokens.V1.Size.meetingRailWidth
    let page = width + rail
    let left = max(
      Tokens.V1.Space.xl,
      min((page - ReadingColumn.width) / 2, page - rail - Tokens.V1.Space.xl - ReadingColumn.width))
    content
      .frame(maxWidth: ReadingColumn.width, alignment: .leading)
      .padding(.leading, left)
      .padding(.trailing, Tokens.V1.Space.xl)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }
}

private struct SummaryUpdateHistory: View {
  let records: [InMeetingFailureRecord]
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Button {
        expanded.toggle()
      } label: {
        Label("总结更新记录", systemImage: expanded ? "chevron.down" : "chevron.right")
      }
      .buttonStyle(.plain)
      .accessibilityValue(expanded ? "已展开" : "已折叠")
      .runtimeAccessibilityIdentifier("library.summary-history.toggle")
      if expanded {
        let text = records.map(\.historyDescription).joined(separator: "；")
        Text(text)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("library.summary-history.detail", probeLabel: text)
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
  }
}

import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 会中记录页:会开的时候留下了什么。两样东西——机器边听边总结的「会中总结」,
  /// 和你自己随手记的「补充记录」。两段功能(版本回看、时间戳回跳)不丢。
  ///
  /// 正文套「这场会」的居中阅读列(ui-polish Q3),三个页签左缘对齐;分区标题和「这场会」
  /// 用同一个 `RecapSectionHeader`,不带数量、不加线(ui-polish B-24、F-12)。
  func inMeetingPage(_ item: MeetingLibraryItem) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
          if unreadableFocusMeeting == item.meetingID {
            Text("未能读取本场个人视角").foregroundStyle(Tokens.V1.Color.warn)
          }
          ForEach(personalViews(item)) { focus in
            MeetingFocusReader(
              item: focus, archived: true, onJump: model.jumpToTranscript, held: .constant(nil))
              .id(focus.id)
            Divider()
          }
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
        .readingColumn()
      }
      .rememberedScrollOffset(tabScrollBinding(for: .inMeeting))
      .onChange(of: focusJump) { _, target in
        if let target {
          proxy.scrollTo(target, anchor: .top)
          focusJump = nil
        }
      }
    }
    .task(id: item.id) {
      let store = model.meetingStore
      do {
        let archive = try await Task.detached(priority: .utility) {
          var archive = try MeetingFocusArchive.read(item.paths, meetingID: item.meetingID)
          if !archive.items.isEmpty {
            let policy = ExclusionPolicy(metadata: try store.read(from: item.paths))
            for index in archive.items.indices { archive.items[index].exclude(policy) }
          }
          return archive
        }.value
        guard !Task.isCancelled else { return }
        focusArchive = archive
        unreadableFocusMeeting = nil
      } catch {
        guard !Task.isCancelled else { return }
        focusArchive = nil
        unreadableFocusMeeting = item.meetingID
      }
    }
    .runtimeAccessibilityIdentifier("library.in-meeting")
  }

  private func personalViews(_ item: MeetingLibraryItem) -> [MeetingFocus] {
    guard let focusArchive, focusArchive.meetingID == item.meetingID else { return [] }
    return focusArchive.items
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
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        let views = personalViews(item)
        if !views.isEmpty {
          RecapSectionHeader(title: "我的视角")
          ForEach(views) { view in
            Button {
              focusJump = view.id
            } label: {
              HStack {
                Text(view.title).lineLimit(2)
                Spacer()
                Image(systemName: "chevron.right").font(Tokens.V1.Text.micro.font)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(Tokens.V1.Text.label.font)
            .runtimeAccessibilityIdentifier("focus.archive.\(view.id)")
          }
          Divider().padding(.vertical, Tokens.V1.Space.xs)
        }
        RecapSectionHeader(title: "补充记录")
        MeetingNotesDocumentView(
          entries: model.noteEntries(for: item),
          emptyHint: model.inMeetingNotesEmptyHint(),
          onJumpToTranscript: model.jumpToTranscript,
          embedded: true,
          compact: true
        )
      }
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.sm)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Tokens.V1.Color.panel, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: Tokens.V1.Size.meetingRailWidth - Tokens.V1.Space.md, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(.vertical, Tokens.V1.Space.sm)
    .padding(.trailing, Tokens.V1.Space.md)
    .runtimeAccessibilityIdentifier("meeting.notes-rail")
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

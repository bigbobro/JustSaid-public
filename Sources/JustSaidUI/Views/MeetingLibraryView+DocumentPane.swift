import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 「这场会」没有同页阅读结构时的几种正文：速记要点、英文版、旧版、手改过的纪要、起草中和核对工作台。
  func documentParts(
    _ item: MeetingLibraryItem, notice: AnyView, isChecking: Bool
  ) -> MeetingDetailParts {
    let isDrafting = model.activeLiveMinutesDraft(for: item) != nil
    let showsQuickDraft = model.isReadingLatestChinese && !isDrafting && model.isQuickDraftOnePager(item)
    return MeetingDetailParts(
      contents: documentContents(item, showsQuickDraft: showsQuickDraft), isBare: isDrafting || isChecking,
      body: { _ in
        if showsQuickDraft, let onePager = model.onePager(for: item) {
          let key = meetingPageKey(for: item, block: .quickDraft)
          return AnyView(
            OnePagerView(
              document: onePager,
              isLegacyFallback: true,
              isQuickDraft: true,
              hidesAllHistoryTopics: model.hidesAllHistoryTopics,
              topics: model.selectedHistoryTopics,
              onJumpToTranscript: model.jumpToTranscript,
              scrollOffset: meetingPageMemory.offset(for: key),
              notice: notice,
              focus: meetingPageMemory.contents
            )
            .id(key))
        }
        // 无条件实例化(红线 6):生成中投影/原始数据/盘上产物三态的
        // 显隐判断全部收在 `MinutesDocumentPane` 内部。
        let key = meetingPageKey(for: item, block: .document)
        // 换语言或版本时正文换成那一版、从它自己记的位置读(首次打开回顶)。
        return AnyView(minutesPane(item, key: key, notice: notice).id(key))
      })
  }

  /// 这几种正文的目录：速记要点列各节，只有 Markdown 的列这一版自己的二级标题，都不画序号圈。
  private func documentContents(_ item: MeetingLibraryItem, showsQuickDraft: Bool) -> MeetingContents {
    let focus = meetingPageMemory.contents
    var contents = MeetingContents(onSelect: { focus.request = .section($0) })
    if showsQuickDraft, let onePager = model.onePager(for: item) {
      contents.entries = OnePagerSection.shown(in: onePager).map {
        let title = $0.title(in: onePager)
        return .init(id: $0.key, title: title, help: title, identifier: "meeting.contents.\($0.key)")
      }
    } else if !model.canOpenCheckWorkbench(for: item), let body = model.document(for: item, tab: .minutes).body {
      contents.entries = MarkdownSection.split(body).compactMap { section in
        section.key.map {
          .init(id: $0, title: section.title, help: section.title, identifier: "meeting.contents.\($0)")
        }
      }
    }
    // 一份正文都没有时才说没有话题；这一版没有二级标题就空着。
    let isUnread = model.isArtifactsLoading(for: item) || model.document(for: item, tab: .minutes).body != nil
    contents.emptyHint = isUnread ? nil : "还没有归纳出话题"
    return contents
  }

  /// 纪要页签正文(08-08 渐进渲染):生成中缓冲区与盘上产物都交给 pane,
  /// 由它内部决定画哪个、怎么画;缓冲区取自 `activeLiveMinutesDraft`(单一事实源)。
  func minutesPane(_ item: MeetingLibraryItem, key: MeetingPageMemory.Key?, notice: AnyView) -> some View {
    let draft = model.activeLiveMinutesDraft(for: item)
    return MinutesDocumentPane(
      language: draft?.language
        ?? (model.minutesVariant == .english ? .english : .chinese),
      liveBuffer: draft?.content,
      document: model.document(for: item, tab: .minutes),
      showsRaw: $model.showsRawLiveMinutes,
      scrollOffset: meetingPageMemory.offset(for: key),
      checkContext: model.checkContext(for: item),
      showsCheck: $model.showsCheckWorkbench,
      notice: notice,
      focus: meetingPageMemory.contents
    )
  }

  /// 这一签没有自己的正文时画的独立文档。
  func documentPane(_ selected: MeetingLibraryItem, notice: AnyView, columns: MeetingDetailColumns) -> some View {
    MeetingDocumentView(
      document: model.document(
        for: selected, tab: model.tab, showsTranscriptionAction: showsTranscriptionAction(selected, columns: columns)),
      scrollOffset: tabScrollBinding(for: model.tab),
      notice: notice
    )
  }
}

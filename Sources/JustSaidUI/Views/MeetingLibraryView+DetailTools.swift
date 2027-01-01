import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 三个页签，页面级分页，和右端打开看的东西：目录、右栏入口，再接本分页的工具。
  /// 往下滚时这一行收到返回箭头那一行，右端几样让到主动作左边，见 `MeetingDetailFrame`。
  @ViewBuilder
  func tabBar(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns
  ) -> some View {
    let header = meetingPageMemory.header
    // 细线通到正文列两边，接上左右两栏。
    Rectangle().fill(Tokens.V1.Color.rule).allowsHitTesting(false).meetingDetailPart(.rule)
    MeetingHeaderTabs(
      header: header, tabs: MeetingDetailTab.visibleCases.map { tab(for: $0, of: item) }, selection: $model.tab
    )
    // ⌘F 不挂在搜索按钮上：放不下时那颗不画，快捷键照样要能用。
    .background {
      if searchesTranscript(item) {
        Button("", action: showTranscriptSearch)
          .keyboardShortcut("f", modifiers: .command)
          // 看不见，Tab 不能停在上面。
          .focusable(false)
          .opacity(0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .meetingDetailPart(.tabs)
    // 跨页签回程（如从完整转写回到「这场会」）只在有回程时出现，不单独占一行（ui-polish B-21）。
    if model.returnTrail != nil {
      LibraryReturnTrailBanner(
        trail: model.returnTrail,
        onBack: followReturnTrail,
        onDismiss: { model.returnTrail = nil }
      )
      .fixedSize()
      .meetingDetailPart(.trail)
    }
    MeetingHeaderTools(header: header, hasTrail: model.returnTrail != nil) { fit in
      tabToolRow(item, parts: parts, columns: columns, fit: fit)
    }
    .meetingDetailPart(.tools)
  }

  /// 目录和右栏的入口只在那一栏收起或放不下时出，问答在三个分页都能打开。
  private func tabToolRow(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns, fit: MeetingToolsFit
  ) -> some View {
    let rail = parts.rail.flatMap { columns.railEntry != .hidden && $0.showsEntry ? $0 : nil }
    return HStack(spacing: Tokens.V1.Space.xs) {
      if columns.contentsEntry != .hidden {
        MeetingContentsEntryButton(
          contents: parts.contents, focus: meetingPageMemory.contents,
          opensPopover: columns.contentsEntry == .elsewhere, fit: fit,
          isPresented: $isShowingChapterDirectory,
          onExpand: { meetingPageMemory.contentsCollapsed = false })
      }
      if let rail { railEntryButton(rail, expands: columns.railEntry == .expands) }
      switch model.tab {
      case .transcript where model.hasContent(for: item, tab: .transcript):
        // 「发言人」就是这一签的右栏入口；它点不了时上面换成「行动清单」。
        let speakers = !asking(item) && rail == nil && !(fit.dropsOpenRail && columns.railWidth > 0)
        if questionsEnabled && fit == .words && !speakers {
          transcriptTools(item, showsSpeakers: false, fit: .icons).labelStyle(.iconOnly)
        } else {
          transcriptTools(item, showsSpeakers: speakers, fit: fit)
        }
      case .inMeeting where fit != .tightIcons: inMeetingRevisionPicker()
      default: EmptyView()
      }
      if questionsEnabled { askButton(item, columns: columns) }
    }
  }

  private func askButton(_ item: MeetingLibraryItem, columns: MeetingDetailColumns) -> some View {
    let action = questionAction(item, columns: columns)
    let selected = asking(item) && columns.mode != .form
    let help = if columns.mode == .form || isProcessingCandidates(item) {
      "先做完右边的待办，再来问。"
    } else {
      item.hasAuthoritativeTranscript ? "问这一场 ⌘J" : "有了完整转写才能问。"
    }
    return Button {
      if selected { questionController = nil } else { action.open() }
    } label: {
      Label("问这一场", systemImage: "bubble.left.and.bubble.right")
        .foregroundStyle(.control(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2))
    }
    .buttonStyle(.v1Quiet)
    .background(
      selected ? Tokens.V1.Color.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
    .disabled(!action.enabled)
    .help(help)
    .runtimeAccessibilityIdentifier("meeting.qa.open", probeLabel: "问这一场")
  }

  private func searchesTranscript(_ item: MeetingLibraryItem) -> Bool {
    model.tab == .transcript && model.hasContent(for: item, tab: .transcript)
  }

  /// 分页那一行没画出来的，按原来的先后收进「⋯」，键盘和读屏都走得到。
  @ViewBuilder
  func overflowTools(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns, fit: MeetingToolsFit
  ) -> some View {
    let rail = parts.rail.flatMap { columns.railEntry != .hidden && $0.showsEntry ? $0 : nil }
    let isEmpty = fit == .none
    let hasSpeakers =
      searchesTranscript(item) && rail == nil && (isEmpty || (fit.dropsOpenRail && columns.railWidth > 0))
    let hasRevisions = model.tab == .inMeeting && model.snapshots.count > 1 && (isEmpty || fit == .tightIcons)
    if isEmpty {
      if questionsEnabled { askButton(item, columns: columns) }
      switch columns.contentsEntry {
      case .hidden: EmptyView()
      case .expands: Button("目录") { meetingPageMemory.contentsCollapsed = false }
      case .elsewhere:
        Menu("目录") {
          ForEach(parts.contents.entries, id: \.id) { entry in
            Button(entry.title) { parts.contents.onSelect(entry.id) }.disabled(!entry.isEnabled)
          }
        }
      }
      if let rail {
        Button(rail.title) {
          if columns.railEntry == .expands { meetingPageMemory.railCollapsed = false } else { rail.reveal() }
        }
      }
    }
    if hasSpeakers { speakersMenuItem(item) }
    if isEmpty, searchesTranscript(item) {
      Button("选段") { model.beginTranscriptBatch(of: item) }
        .disabled(model.isTranscriptBatchSelecting || !model.canEditTranscript(for: item))
      Button("搜索", action: showTranscriptSearch)
    }
    if hasRevisions { inMeetingRevisionMenu() }
    if hasSpeakers || hasRevisions || (isEmpty && (columns.contentsEntry != .hidden || rail != nil)) { Divider() }
  }

  private func railEntryButton(_ rail: MeetingDetailRail, expands: Bool) -> some View {
    Button {
      if expands { meetingPageMemory.railCollapsed = false } else { rail.reveal() }
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Label(rail.title, systemImage: rail.symbol)
        if let count = rail.count { V1CountText(count) }
      }
    }
    .buttonStyle(.v1Quiet)
    .help(rail.title)
    .accessibilityLabel(rail.title + (rail.count.map { " \($0)" } ?? ""))
    .runtimeAccessibilityIdentifier("meeting.rail.open", probeLabel: rail.title)
  }

  private func tab(
    for tab: MeetingDetailTab, of item: MeetingLibraryItem
  ) -> V1PageTabs<MeetingDetailTab>.Tab {
    let isEmpty = !model.hasContent(for: item, tab: tab) && !(tab == .inMeeting && foldsSummaryHistory(item))
    // 空页签字更灰，仍可点，原因写在悬停提示里（ui-polish F-11）。
    let reason: String? =
      switch tab {
      case .transcript: "还没有转写"
      case .inMeeting: "这场会没有会中记录"
      case .onePage, .minutes: nil
      }
    let pending = tab == .transcript ? model.namingSuggestionRows(for: item).pendingPrefillCount : 0
    return .init(
      value: tab, title: tab.title,
      help: (isEmpty ? reason : nil)
        ?? (tab == .transcript ? model.namingReminder(for: item) : nil) ?? "\(tab.title) \(tab.keycapLabel)",
      isEmpty: isEmpty, attention: pending > 0 ? "有 \(pending) 条认名建议未处理" : nil,
      shortcut: tab.keyboardEquivalent, accessibilityHint: tab.keycapLabel,
      identifier: "library.tab.\(tab.rawValue)", probeLabel: isEmpty ? "empty" : nil,
      waveMeetingID: tab == .onePage ? item.meetingID : nil)
  }
}

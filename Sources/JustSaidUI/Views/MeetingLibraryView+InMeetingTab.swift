import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 会中记录交给外框的东西。目录、右栏入口和正文认的是同一份话题。
  func inMeetingParts(_ item: MeetingLibraryItem) -> MeetingDetailParts {
    let focus = meetingPageMemory.contents
    let topics = model.selectedHistoryTopics
    let notes = model.noteEntries(for: item)
    let count = notes.isEmpty ? nil : notes.count
    return MeetingDetailParts(
      contents: inMeetingContents(item, topics: topics, notes: notes),
      rail: MeetingDetailRail(
        title: "补充记录", symbol: "note.text", count: count,
        // 处理待办时没有记录可看，就不出换栏的入口。
        showsEntry: !notes.isEmpty || !isProcessingCandidates(item),
        reveal: { focus.request = .section(Self.notesSection) },
        panel: { AnyView(inMeetingNotesRail(item, notes: notes, width: $0)) }),
      body: { columns in
        // 补充记录画在右栏里时正文不重复；右栏收起、放不下或被别的占着时，排在会中总结后面。
        let showsNotes = asking(item) || columns.railWidth == 0 || columns.railEntry != .hidden || columns.mode == .form
        return AnyView(
          inMeetingPage(
            item, topics: topics, notes: showsNotes ? notes : nil,
            showsRest: showsNotes || columns.railWidth < Self.restRailMinWidth
          )
          .id(item.id))
      })
  }

  private static var notesSection: String { "notes" }
  private static var qaSection: String { "qa" }
  private static var focusSection: String { "focus" }
  /// 「我的视角」里有表格，右栏到这个宽才放得开；「问答」排在它前面，跟着一起走。
  private static var restRailMinWidth: CGFloat { 640 }
  private static func topicSection(_ index: Int) -> String { "record-\(index)" }

  /// 目录：话题按先后编号，线下是你自己留下的几样。
  private func inMeetingContents(
    _ item: MeetingLibraryItem, topics: [SummaryTopic], notes: [MeetingNoteEntry]
  ) -> MeetingContents {
    let focus = meetingPageMemory.contents
    var contents = MeetingContents(
      emptyHint: model.isArtifactsLoading(for: item) || model.hidesAllHistoryTopics ? nil : "还没有归纳出话题",
      onSelect: { focus.request = .section($0) })
    // 键用先后序号：旧留痕每次读都换话题 ID。也不和完整转写的章共用键，那边另有自己的当前章。
    contents.entries = topicEntries(topics).enumerated().map { index, entry in
      .init(
        id: Self.topicSection(index), isTopic: entry.isTopic, title: entry.title, help: entry.help,
        identifier: entry.identifier)
    }
    let topicCount = contents.entries.count
    if !topics.isEmpty || !notes.isEmpty {
      contents.entries.append(
        .init(
          id: Self.notesSection, title: "补充记录", help: "补充记录", identifier: "meeting.contents.notes"))
    }
    if hasQASection(item) {
      contents.entries.append(
        .init(id: Self.qaSection, title: "问答", help: "问答", identifier: "meeting.contents.qa"))
    }
    if hasFocusSection(item) {
      contents.entries.append(
        .init(
          id: Self.focusSection, title: "我的视角", help: "我的视角", identifier: "meeting.contents.focus"))
    }
    if topicCount > 0, contents.entries.count > topicCount {
      contents.dividerBefore = contents.entries[topicCount].id
    }
    return contents
  }

  /// 会中记录页:会开的时候留下了什么。中间是机器边听边总结的「会中总结」,
  /// 你自己随手记的「补充记录」、「问答」和「我的视角」看右栏多宽:放得下就在右栏,放不下接在后面。
  ///
  /// 正文和「这场会」同一个阅读列,三个页签左缘对齐;分区标题和「这场会」
  /// 用同一个 `RecapSectionHeader`,不带数量(ui-polish B-24、F-12)。
  func inMeetingPage(
    _ item: MeetingLibraryItem, topics: [SummaryTopic], notes: [MeetingNoteEntry]?, showsRest: Bool
  ) -> some View {
    let showsQA = showsRest && hasQASection(item)
    let showsFocus = showsRest && hasFocusSection(item)
    return TrackedReadingScroll(
      sections: topics.indices.map(Self.topicSection)
        + (notes == nil ? [] : [Self.notesSection]) + (showsQA ? [Self.qaSection] : [])
        + (showsFocus ? [Self.focusSection] : []),
      focus: meetingPageMemory.contents, offset: meetingPageMemory.offset(for: .inMeetingBody(item.id))
    ) {
      VStack(alignment: .leading, spacing: .zero) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
          if foldsSummaryHistory(item) {
            SummaryUpdateHistory(records: item.inMeetingFailures.filter { $0.kind == .liveSummary })
              .id(item.id)
          }
          RecapSectionHeader(title: "会中总结", textStyle: Tokens.V1.Text.chapter)
            // 截图检查用它量会中记录阅读列的左缘(MeetingRecapShots.readingLeft)。
            .runtimeAccessibilityIdentifier("library.in-meeting.summary-header")
          if topics.isEmpty {
            inMeetingEmptyLine(model.inMeetingHistoryEmptyHint())
          } else {
            SummaryTopicCardsDocumentView(
              topics: topics, section: Self.topicSection, onJumpToTranscript: model.jumpToTranscript)
              .environment(\.liveReferenceNames, model.liveTopicReferences(for: item))
          }
        }
        if let notes {
          inMeetingSection("补充记录", key: Self.notesSection) {
            failedImageRow(item)
            if notes.isEmpty && notesController?.failedImage(for: item.imageOwner) == nil {
              inMeetingEmptyLine(model.inMeetingNotesEmptyHint())
            } else {
              MeetingNotesDocumentView(
                entries: notes, saved: currentSavedNotes(item),
                onJumpToTranscript: model.jumpToTranscript)
            }
          }
        }
        if showsQA {
          inMeetingSection("问答", key: Self.qaSection) { archivedQAThread(item) }
        }
        if showsFocus {
          inMeetingSection("我的视角", key: Self.focusSection) { focusReaders(item) }
        }
      }
      .padding(.top, Tokens.V1.Space.md)
      .padding(.bottom, Tokens.V1.Space.lg)
      .leadingReadingColumn()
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
    .onReceive(NotificationCenter.default.publisher(for: .meetingAnswerRecorded)) { notification in
      if notification.object as? UUID == item.meetingID { qaRevision += 1 }
    }
    .task(id: "\(item.id)-\(qaRevision)") {
      let records = await Task.detached(priority: .utility) {
        try? MeetingQALog.read(item.paths, meetingID: item.meetingID)
      }.value
      guard !Task.isCancelled else { return }
      archivedQA = ArchivedMeetingQA(meetingID: item.meetingID, records: records)
    }
    .task(id: item.id) { await openSavedNotes(item) }
    .runtimeAccessibilityIdentifier("library.in-meeting")
  }

  /// 接在会中总结后面的一节，和「这场会」各节一样用一条细线隔开。
  private func inMeetingSection<Content: View>(
    _ title: String, key: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      RecapSectionHeader(title: title, textStyle: Tokens.V1.Text.chapter)
      content()
    }
    .padding(.top, Tokens.V1.Space.xl)
    .readingSection(key)
    // 细线不算在这一节里，点目录跳过来时不会和页头那条线叠成两条。
    .padding(.top, Tokens.V1.Size.controlRuleWidth)
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.matrix).frame(height: Tokens.V1.Size.controlRuleWidth)
        .allowsHitTesting(false)
    }
    .padding(.top, Tokens.V1.Space.xl)
  }

  private func inMeetingEmptyLine(_ text: String) -> some View {
    Text(text)
      .readingText(size: textScale.size(Tokens.V1.Text.body.size))
      .foregroundStyle(Tokens.V1.Color.quietInk)
      .fixedSize(horizontal: false, vertical: true)
      .runtimeAccessibilityIdentifier("library.in-meeting.empty", probeLabel: text)
  }

  func finishedReferences(_ item: MeetingLibraryItem) -> [String: [String: String]] {
    model.artifactCache[item.id]?.transcript.answerReferences ?? [:]
  }

  @ViewBuilder
  private func failedImageRow(_ item: MeetingLibraryItem) -> some View {
    if let notesController {
      FailedImageRow(controller: notesController, item: item) {
        await model.reloadNotes(for: item)
      }
    }
  }

  func openSavedNotes(_ item: MeetingLibraryItem) async {
    guard let notesController else { return }
    // 从问答切回「会中记录」时共用同一份状态，删除或撤销后右栏的「已存」也能跟着变。
    if asking(item), let saved = currentSavedNotes(item) {
      if await saved.load() { await model.reloadNotes(for: item) }
      return
    }
    let saved = SavedNotes(
      controller: notesController, store: model.meetingStore, paths: item.paths, meetingID: item.meetingID)
    saved.hasMinutes = { [weak model] in
      guard let model, let now = model.meetings.first(where: { $0.id == item.id }) else {
        return false
      }
      return now.hasFormalMinutes || model.minutesGenerationStage(for: now).isRunning
    }
    saved.onEdited = { [weak model] in
      Task { await model?.reloadNotes(for: item) }
    }
    saved.onSaved = { [weak model, weak saved] in
      guard let model else { return }
      // 按存完这一刻算：页面打开以后纪要才生成好，或正在生成，都用不上这一条。
      if saved?.hasMinutes() == true {
        model.reportCopySuccess("已存为补充记录。重新生成纪要才会用到。")
      }
      Task { await model.reloadNotes(for: item) }
    }
    savedNotes = saved
    if await saved.load() { await model.reloadNotes(for: item) }
  }

  func currentSavedNotes(_ item: MeetingLibraryItem) -> SavedNotes? {
    savedNotes?.meetingID == item.meetingID ? savedNotes : nil
  }

  private func currentQA(_ item: MeetingLibraryItem) -> ArchivedMeetingQA? {
    archivedQA?.meetingID == item.meetingID ? archivedQA : nil
  }

  /// 一问也没有就没有这一节；读不到时也在，写明读不到。
  private func hasQASection(_ item: MeetingLibraryItem) -> Bool {
    currentQA(item).map { $0.records?.isEmpty != true } ?? false
  }

  /// 会上问过的每一句和回答，正文和右栏同一份画法，气泡、正文和来源照会中的样子。
  @ViewBuilder
  private func archivedQAThread(_ item: MeetingLibraryItem) -> some View {
    if let records = currentQA(item)?.records {
      let names = model.liveTopicReferences(for: item)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
        ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
          if record.afterMeeting && index > 0 && !records[index - 1].afterMeeting {
            MeetingQADivider(title: "会后")
          }
          let references = record.afterMeeting ? finishedReferences(item)[record.referenceKey ?? ""] ?? [:] : names
          archivedTurn(record, paths: item.paths, index: index, names: references, saved: currentSavedNotes(item),
            duration: item.endedAt.map(item.recordedDuration(until:)) ?? 0)
        }
      }
    } else {
      inMeetingEmptyLine("未能读取本场问答。")
    }
  }

  private func archivedTurn(
    _ record: MeetingQARecord, paths: MeetingPaths, index: Int, names: [String: String], saved: SavedNotes?, duration: TimeInterval
  ) -> some View {
    let answer = record.answer(pastMeeting: pastMeeting)
    let text = MeetingQAAnswerText.shown(answer, names: names)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      MeetingQAQuestionBubble(question: record.question, askedAt: record.askedAt, recordedAt: record.afterMeeting ? record.recordedAt : nil)
        // 气泡最宽为阅读列的 84%，和会中一样靠右。
        .frame(maxWidth: Tokens.V1.Size.readingMeasure(at: textScale) * 0.84, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .runtimeAccessibilityIdentifier("library.qa.question.\(index)", probeLabel: record.question)
      if let notice = record.webOutcome.flatMap({ MeetingQAPaneView.fallbackNotice(.fallback($0)) }) {
        Text(notice)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.quietInk)
          .fixedSize(horizontal: false, vertical: true)
      }
      MeetingQAAnswerText(text: text)
        .runtimeAccessibilityIdentifier("library.qa.answer.\(index)", probeLabel: text)
      if let reference = answer.image {
        QAImageButton(reference: reference, paths: paths, identifier: "library.qa.image.\(index)")
      }
      if !answer.sources.isEmpty {
        MeetingQASourceChips(
          answer: answer, identifier: { "library.qa.source.\(index).\($1)" },
          onJumpToTranscript: model.jumpToTranscript,
          onOpenMeeting: { directory in
            guard let item = model.meetings.first(where: { $0.paths.directory == directory }) else { return }
            openMeetingFromSource(item)
          },
          onOpenNotes: { meetingPageMemory.contents.request = .section(Self.notesSection) },
          notesHelp: "看补充记录")
      }
      if let saved, let note = SavedNote(question: record.question, askedAt: record.afterMeeting ? duration : record.askedAt, answer: answer, afterMeeting: record.afterMeeting) {
        SaveAsNoteButton(note: note, notes: saved, identifier: "library.qa.save.\(index)")
        SaveAsNoteFailure(note: note, notes: saved, identifier: "library.qa.save.\(index)")
      }
    }
  }

  /// 会名现查：改过名的显示现在的，已经删掉的查不到。
  func pastMeeting(_ id: UUID) -> MeetingQAPastMeeting? {
    model.meetings.first { $0.meetingID == id }.map {
      MeetingQAPastMeeting(
        index: 0, meetingID: id, directory: $0.paths.directory, title: $0.title, startedAt: $0.startedAt)
    }
  }

  /// 读不到时这一节也在，写明读不到。
  private func hasFocusSection(_ item: MeetingLibraryItem) -> Bool {
    unreadableFocusMeeting == item.meetingID || !personalViews(item).isEmpty
  }

  /// 每个视角的全文，正文和右栏同一份画法。
  @ViewBuilder
  private func focusReaders(_ item: MeetingLibraryItem) -> some View {
    if unreadableFocusMeeting == item.meetingID {
      inMeetingEmptyLine("未能读取本场个人视角。")
    } else {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xl) {
        ForEach(personalViews(item)) { focus in
          MeetingFocusReader(
            item: focus, archived: true, onJump: model.jumpToTranscript, held: .constant(nil)
          )
          .runtimeAccessibilityIdentifier("focus.archive.\(focus.id)")
        }
      }
      .environment(\.liveReferenceNames, model.liveTopicReferences(for: item))
      .environment(\.savedNotes, currentSavedNotes(item))
    }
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
      revisionPicker
      .labelsHidden()
      .pickerStyle(.menu)
      // 按自己的内容取宽。原来借了会议库客户列的宽度(140),客户列收窄后跟着变形。
      .fixedSize()
      .help("回看会中总结")
      .runtimeAccessibilityIdentifier("library.in-meeting.history-revision-picker")
    }
  }

  /// 分页那一行放不下时，同一个选择收进「⋯」。
  @ViewBuilder
  func inMeetingRevisionMenu() -> some View {
    if model.snapshots.count > 1 {
      Menu("看哪一版") { revisionPicker.pickerStyle(.inline).labelsHidden() }
        .runtimeAccessibilityIdentifier("library.overflow.history-revision")
    }
  }

  private var revisionPicker: some View {
    Picker("看哪一版", selection: $model.snapshotID) {
      Text("全部").tag(nil as String?)
      ForEach(model.snapshots) { snapshot in
        Text(snapshot.label).tag(snapshot.id as String?)
      }
    }
  }

  /// 右栏：你自己写的。左边是机器边听边记的，并排看才对得上号。栏够宽时「问答」和「我的视角」全文接在后面，
  /// 几节一起滚。`item` 传进来是因为记录按会议读盘,不从当前选中推。
  private func inMeetingNotesRail(
    _ item: MeetingLibraryItem, notes: [MeetingNoteEntry], width: CGFloat
  ) -> some View {
    let showsRest = width >= Self.restRailMinWidth
    let showsQA = showsRest && hasQASection(item)
    let showsFocus = showsRest && hasFocusSection(item)
    return V1DetailPanel(
      title: "补充记录", count: notes.isEmpty ? nil : notes.count, width: width,
      onCollapse: { meetingPageMemory.railCollapsed = true }, collapseIdentifier: "meeting.notes.collapse"
    ) {
      EmptyView()
    } content: {
      TrackedReadingScroll(
        sections: [Self.notesSection] + (showsQA ? [Self.qaSection] : []) + (showsFocus ? [Self.focusSection] : []),
        focus: meetingPageMemory.contents, reportsCurrent: false,
        offset: meetingPageMemory.offset(for: .inMeetingRail(item.id))
      ) {
        VStack(alignment: .leading, spacing: .zero) {
          Group {
            failedImageRow(item)
            if notes.isEmpty && notesController?.failedImage(for: item.imageOwner) == nil {
              V1EmptyState(inline: model.inMeetingNotesEmptyHint()).padding(.vertical, Tokens.V1.Space.xs)
                .runtimeAccessibilityIdentifier("library.in-meeting.empty", probeLabel: model.inMeetingNotesEmptyHint())
            } else {
              MeetingNotesDocumentView(
                entries: notes, saved: currentSavedNotes(item),
                onJumpToTranscript: model.jumpToTranscript)
            }
          }
          .padding(.top, Tokens.V1.Space.xs)
          .readingSection(Self.notesSection)
          if showsQA { railSection("问答", key: Self.qaSection) { archivedQAThread(item) } }
          if showsFocus { railSection("我的视角", key: Self.focusSection) { focusReaders(item) } }
        }
        .padding(.horizontal, Tokens.V1.Space.md)
        .padding(.bottom, Tokens.V1.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      .id(item.id)
    }
    .runtimeAccessibilityIdentifier("meeting.notes-rail")
  }

  private func railSection<Content: View>(
    _ title: String, key: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      RecapSectionHeader(title: title, textStyle: Tokens.V1.Text.title)
      content()
    }
    .padding(.top, Tokens.V1.Space.xl)
    .readingSection(key)
  }
}

/// 「会中记录」里读好的问答是哪一场的；`records` 为 nil 是读不出来。
struct ArchivedMeetingQA {
  let meetingID: UUID
  let records: [MeetingQARecord]?
}

extension Tokens.V1.TextStyle {
  /// 会议内容里的标题跟着阅读字号一起放大，不然大字下正文会盖过标题。
  func scaled(_ scale: TextScale) -> Self {
    .init(
      size: scale.size(size), lineHeight: scale.size(lineHeight), weight: weight, family: family,
      tracking: scale.size(tracking))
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
      .font(Tokens.V1.Text.meta.font.weight(.medium))
      .foregroundStyle(Tokens.V1.Color.accent)
      .accessibilityValue(expanded ? "已展开" : "已折叠")
      .runtimeAccessibilityIdentifier("library.summary-history.toggle")
      if expanded {
        let text = records.map(\.historyDescription).joined(separator: "；")
        Text(text)
          .readingText(Tokens.V1.Text.meta)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("library.summary-history.detail", probeLabel: text)
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.quietInk)
  }
}

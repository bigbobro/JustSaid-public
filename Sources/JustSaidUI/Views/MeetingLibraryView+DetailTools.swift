import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  func tabBar(_ item: MeetingLibraryItem, inlineChapters: Bool) -> some View {
    let namingPendingCount = model.namingSuggestionRows(for: item).pendingPrefillCount
    return HStack(spacing: Tokens.V1.Space.xs) {
      // 跨页签回程（如从完整转写回到「这场会」）放在页签行左端，只在有回程时出现，
      // 不再单独占页签下一整行（ui-polish B-21）。
      if model.returnTrail != nil {
        LibraryReturnTrailBanner(
          trail: model.returnTrail,
          onBack: followReturnTrail,
          onDismiss: { model.returnTrail = nil }
        )
        .fixedSize()
        // 和页签隔开一档；左边不加，回程字落在页签行左缘。
        .padding(.trailing, Tokens.V1.Space.md)
      }
      HStack(spacing: .zero) {
        ForEach(MeetingDetailTab.visibleCases) { tab in
          LibraryDetailTabButton(
            tab: tab,
            isSelected: model.tab == tab,
            isEmpty: !model.hasContent(for: item, tab: tab) && !(tab == .inMeeting && foldsSummaryHistory(item)),
            namingPendingCount: tab == .transcript ? namingPendingCount : 0
          ) {
            model.tab = tab
          }
        }
      }
      .padding(Tokens.V1.Space.s3xs)
      .background(Tokens.V1.Color.paper3, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
      .fixedSize()
      Spacer(minLength: 0)
      // 页签下不再单开一行工具条：「这场会」的语言、版本与复制（票 08），
      // 完整转写的发言人、选段、搜索、章节目录（ui-polish B-15），会中记录的版本选择（收尾修补），
      // 都在页签行右端、只在各自页签。
      if model.tab == .onePage, hasMinutesToolContent(item) {
        minutesToolRow(item)
      }
      if model.tab == .transcript, model.hasContent(for: item, tab: .transcript) {
        ViewThatFits(in: .horizontal) {
          transcriptTools(item, inlineChapters: inlineChapters).fixedSize()
          transcriptTools(item, inlineChapters: inlineChapters).labelStyle(.iconOnly).fixedSize()
        }
      }
      if model.tab == .inMeeting {
        inMeetingRevisionPicker()
      }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
  }

  func hasMinutesToolContent(_ item: MeetingLibraryItem) -> Bool {
    if model.hasEnglishMinutes(for: item) { return true }
    if model.selectedMinutesOutput(for: item) != nil || model.isSelectedRevisionMissing { return true }
    if model.minutesVariant == .chinese, model.minutesRevisions.count > 1 {
      return true
    }
    // #94:入口藏起后「核对」不再给工具行贡献内容——漏掉这一半,工具行会剩一条
    // 空的 pane 色带,比拿掉入口更显眼。
    return model.verifyWorkbenchEnabled
      && model.activeLiveMinutesDraft(for: item) == nil
      && model.canOpenCheckWorkbench(for: item)
  }

  @ViewBuilder
  func minutesToolRow(_ item: MeetingLibraryItem) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if model.hasEnglishMinutes(for: item) {
        V1SegmentedPicker(
          "切换纪要语言，中文版或英文版", selection: $model.minutesVariant,
          options: MinutesVariant.allCases.map { .init($0, $0.title) }
        )
        .fixedSize()
      }
      if model.minutesVariant == .chinese,
        model.minutesRevisions.count > 1 || model.isSelectedRevisionMissing
      {
        Picker("纪要版本", selection: $model.minutesRevisionID) {
          Text("最新").tag(nil as String?)
          ForEach(model.minutesRevisions.reversed()) { revision in
            Text(revision.label).tag(revision.id as String?)
          }
          // 选中的那一版读不到了:照旧留着它的 ID 和标签,不悄悄换成别的版。
          if model.isSelectedRevisionMissing, let id = model.minutesRevisionID {
            Text(model.selectedMinutesVersionLabel).tag(id as String?)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        // 按内容宽：弹出按钮取最宽一项的宽，切换「最新」和带时间的版号时不跳（ui-polish F-14）。
        .fixedSize()
        .runtimeAccessibilityIdentifier("library.minutes-revision-picker")
      }
      // 复制的是眼前这一版:切到英文或历史版本时复制的就是那一版(05 出口先给预览)。
      if model.selectedMinutesOutput(for: item) != nil || model.isSelectedRevisionMissing {
        Button { requestSelectedMinutesOutput(item) } label: {
          Label("复制本版纪要", systemImage: "doc.on.doc")
            .contentShape(Rectangle())
        }
          .buttonStyle(.v1Quiet)
          .accessibilityLabel("复制本版纪要…")
          .help("复制本版纪要…")
          .disabled(model.selectedMinutesOutput(for: item) == nil)
          .runtimeAccessibilityIdentifier(
            "meeting.copy-minutes",
            probeLabel: model.selectedMinutesOutput(for: item) == nil ? "disabled" : "enabled")
      }
      // #94(2026-09-11 owner 拍板「藏」):默认不渲染核对入口,代码与 check.json
      // 读写原样保留;内部开关 `justsaid.verifyWorkbenchEnabled` 置真即恢复改前行为。
      if model.verifyWorkbenchEnabled,
        model.activeLiveMinutesDraft(for: item) == nil,
        model.canOpenCheckWorkbench(for: item)
      {
        Toggle("核对", isOn: $model.showsCheckWorkbench)
          .toggleStyle(.checkbox)
          .font(.system(size: Tokens.V1.Text.meta.size))
          .foregroundStyle(Tokens.V1.Color.ink3)
          .help(
            "把待核数字、决定与待办列成核对队列，与转写原话并排逐条判定；"
              + "判定只写 check.json，纪要与转写产物一个字节不动"
          )
          .runtimeAccessibilityIdentifier("library.minutes.check-toggle")
      }
    }
    .fixedSize()
    .runtimeAccessibilityIdentifier("library.minutes.tools")
  }

  /// 完整转写的四个工具，统一安静档（图标加字）；待认名数是「发言人」后面的提醒小字。
  func transcriptTools(_ item: MeetingLibraryItem, inlineChapters: Bool) -> some View {
    let todo = model.namingTodoCount(for: item)
    return HStack(spacing: Tokens.V1.Space.xs) {
      Button {
        showsSpeakerNaming = true
      } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Label("发言人", systemImage: "person.text.rectangle")
          if todo > 0 {
            Text("\(todo)")
              .font(Tokens.V1.Text.micro.font)
              .monospacedDigit()
              .foregroundStyle(Tokens.V1.Color.warn)
          }
        }
      }
      .buttonStyle(.v1Quiet)
      .disabled(model.speakerRoster(for: item).isEmpty)
      .accessibilityLabel(todo > 0 ? "发言人 · 待认名 \(todo)" : "发言人")
      .help("查看发言、核对名字，并决定哪些内容不进纪要")
      .runtimeAccessibilityIdentifier("transcript.naming.trigger")
      Button {
        model.beginTranscriptBatch(of: item)
      } label: {
        Label("选段", systemImage: "text.badge.checkmark")
      }
      .buttonStyle(.v1Quiet)
      .disabled(model.isTranscriptBatchSelecting || !model.canEditTranscript(for: item))
      .help("进入选段：点击起点，滚动后点击终点，再设为不进纪要")
      .runtimeAccessibilityIdentifier("transcript.batch.start")
      Button {
        showTranscriptSearch()
      } label: {
        Label("搜索", systemImage: "magnifyingglass")
      }
      .buttonStyle(.v1Quiet)
      .keyboardShortcut("f", modifiers: .command)
      .help("搜索完整转写 ⌘F")
      .runtimeAccessibilityIdentifier("transcript.search.trigger")
      if !inlineChapters {
        chapterDirectoryButton(item)
      } else if let todoPage, model.canProcessActions(item), model.artifactCache[item.id] != nil {
        MeetingCandidateRailSwitch(page: todoPage, meetingID: item.meetingID) {
          chapterDirectoryButton(item)
        } normal: {
          EmptyView()
        }
      }
    }
    .fixedSize()
    .runtimeAccessibilityIdentifier("library.transcript.tools")
  }

  private func chapterDirectoryButton(_ item: MeetingLibraryItem) -> some View {
    let revision = model.transcriptContextRevision
    return Button {
      isShowingChapterDirectory = true
    } label: {
      Label("章节目录", systemImage: "list.bullet")
    }
    .buttonStyle(.v1Quiet)
    .disabled(model.isTranscriptBatchSelecting)
    .popover(isPresented: $isShowingChapterDirectory, arrowEdge: .bottom) {
      let topics = model.selectedHistoryTopics
      ChapterDirectoryView(topics: topics, showsBullets: true) { id in
        guard let topic = topics.first(where: { $0.id == id }) else { return }
        selectPostMeetingChapter(topic, item: item, revision: revision)
      }
    }
    .runtimeAccessibilityIdentifier("library.chapter-directory.trigger")
  }
}

private struct LibraryDetailTabButton: View {
  let tab: MeetingDetailTab
  let isSelected: Bool
  let isEmpty: Bool
  let namingPendingCount: Int
  let action: () -> Void

  /// 空页签不挂「空」字胶囊，字用 ink-4，原因写在悬停提示里（ui-polish F-11）。
  private var emptyReason: String? {
    guard isEmpty else { return nil }
    switch tab {
    case .transcript: return "还没有转写"
    case .inMeeting: return "这场会没有会中记录"
    default: return nil
    }
  }

  var body: some View {
    Button(action: action) {
      // 键帽不进页签(2026-08-21 用户拍板):opacity 占位版会让选中底拖一截空色尾,
      // 快捷键提示走 .help,选中色块只包实际内容、宽度与悬停彻底解耦。
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(tab.title)
        if tab == .transcript {
          TranscriptTabNamingBadge(pendingCount: namingPendingCount)
        }
      }
      .font(isSelected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
      .foregroundStyle(isSelected ? Tokens.V1.Color.ink : (isEmpty ? Tokens.V1.Color.ink4 : Tokens.V1.Color.ink2))
      .lineLimit(1)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(height: Tokens.V1.Size.control)
      .background(isSelected ? Tokens.V1.Color.segmentSelected : .clear,
                  in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .keyboardShortcut(tab.keyboardEquivalent, modifiers: .command)
    .runtimeAccessibilityIdentifier("library.tab.\(tab.rawValue)", probeLabel: isEmpty ? "empty" : nil)
    .help(emptyReason ?? "\(tab.title) \(tab.keycapLabel)")
    .accessibilityHint(tab.keycapLabel)
  }
}


extension MeetingLibraryView {
  func speakerNamingPanel(_ item: MeetingLibraryItem) -> some View {
    let roster = model.speakerRoster(for: item)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      HStack {
        SectionHeaderRow(title: "发言人核对", count: roster.count)
        Spacer(minLength: .zero)
        Button("收起") { showsSpeakerNaming = false }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("transcript.naming.collapse")
      }
      Text("选人，翻看发言和上下文，再填昵称或调整纪要取材。昵称在回车或失焦时保存。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
      ForEach(roster) { entry in
        speakerReviewRow(entry, item: item)
          .id(entry.label)
      }
      if let error = model.namingError(for: item) {
        Text(error)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("transcript.naming.error")
      }
      if item.hasFormalMinutes {
        Divider()
        Text("如果改了名字或纪要取材，已有纪要不会自动更新。")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
        Button("重新生成纪要…") { model.requestMinutes(for: item) }
          .buttonStyle(.v1Outline)
          .disabled(!model.canGenerateMinutes(for: item))
          .runtimeAccessibilityIdentifier("transcript.naming.regenerate")
      }
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.meetingRailWidth, alignment: .leading)
  }

  private func speakerReviewRow(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> some View {
    let active = model.speakerReviewLabel == entry.label
    let contextRevision = model.transcriptContextRevision
    let suggestions = model.namingSuggestionRows(for: item).filter { row in
      switch row {
      case .prefill(let suggestion): return suggestion.label == entry.label
      case .conflict(let label, _): return label == entry.label
      }
    }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      ForEach(model.recognizedSpeakers(entry.label, for: item)) { match in
        VoiceprintCorrectionRow(name: match.name, line: match.line) {
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision) else { return }
          model.rejectVoiceprint(match, for: item)
        }
        .disabled(!model.canEditTranscript(for: item) || !model.namingAvailable(for: item))
      }
      SpeakerNameField(
        label: entry.label, name: entry.name,
        isHighlighted: active,
        isExcluded: item.excludedSpeakers.contains(entry.label),
        channelHint: SpeakerChannelHint.presentation(for: item.channelStats?[entry.label]),
        onToggleHighlight: {
          closeTranscriptSearch()
          model.beginSpeakerReview(entry.label, of: item)
        },
        onToggleExcluded: {
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return }
          model.setSpeakerExcluded(
            entry.label, excluded: !item.excludedSpeakers.contains(entry.label), of: item)
        },
        onFilter: {
          if !active {
            closeTranscriptSearch()
            model.beginSpeakerReview(entry.label, of: item)
          }
          model.showOnlyReviewedSpeaker(of: item)
        },
        focusRequest: active ? model.speakerReviewFocusRequest : nil,
        savedDraft: model.speakerReviewDrafts[entry.label],
        canCommit: model.canEditTranscript(for: item) && model.namingAvailable(for: item),
        onDraftChange: { draft in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return }
          // 草稿字典不发布；有无草稿一变就重绘，两种「采纳」的置灰跟得上。
          let toggled = (model.speakerReviewDrafts[entry.label] == nil) != (draft == nil)
          model.speakerReviewDrafts[entry.label] = draft
          if toggled { model.objectWillChange.send() }
        },
        onCommit: { value in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision),
            model.canEditTranscript(for: item)
          else { return false }
          model.setSpeakerName(value, for: entry.label, of: item)
          return model.speakerNameError == nil
        }
      )
      .id("\(item.id):\(item.transcriptFingerprint ?? ""):\(entry.label)")
      // 文字与声音是同一组推荐，紧挨着昵称框，选一个采纳或直接手填。
      if showsAcquaintance(entry, item: item, active: active) {
        AcquaintanceView(item: item, label: entry.label, nickname: entry.name,
          meetings: model.meetingStore,
          textSuggestions: AnyView(namingBanner(suggestions, entry: entry, item: item,
            active: active, revision: contextRevision, grouped: true)),
          textNames: Set(suggestions.compactMap { row -> String? in
            if case .prefill(let suggestion) = row { return suggestion.name }
            return nil
          }),
          draftPending: model.speakerReviewDrafts[entry.label] != nil,
          adoptReference: { id, generation, store, context, uncontexted in
            guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
            else { return false }
            return await model.adoptVoiceprintReference(id, generation: generation,
              label: entry.label, of: item, store: store, context: context,
              allowsUncontexted: uncontexted)
          })
          .id("voice.\(item.id):\(item.transcriptFingerprint ?? ""):\(entry.label)")
      } else {
        namingBanner(suggestions, entry: entry, item: item, active: active,
          revision: contextRevision, grouped: false)
      }
      Button("\(entry.segmentCount) 段") {
        if let seconds = entry.longestLineSeconds { model.jumpToTranscript(seconds) }
      }
      .buttonStyle(.v1Quiet)
      .disabled(entry.longestLineSeconds == nil)
      .help("跳到他说得最长的那一段")
      .runtimeAccessibilityIdentifier("transcript.naming.longest.\(entry.label)")
      if active {
        speakerReviewActions(entry, item: item)
        if item.hasAudio && !model.isTranscriptBatchSelecting {
          SpeakerPlaybackLines(rows: model.transcriptRows(for: item), label: entry.label)
        }
      }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
  }

  /// 该编号有未提交草稿时，组内外所有文字采纳都置灰（票 06 表第 16 行）。
  private func adoptBlockedByDraft(_ label: String) -> Bool {
    model.speakerReviewDrafts[label] != nil
  }

  private func showsAcquaintance(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem, active: Bool
  ) -> Bool {
    VoiceprintMode.current.includesAcquaintances && active && model.canEditTranscript(for: item)
      && model.namingAvailable(for: item) && entry.name != TranscriptSpeakerNaming.selfSpeakerLabel
      && (item.transcriptSource == .liveTranscript || item.transcriptSource == .localOffline)
  }

  /// 文字认名建议。`grouped` 时与声音参考同组，标出来源并在有未提交草稿时置灰「采纳」。
  private func namingBanner(
    _ suggestions: [SpeakerNamingSuggestionRow], entry: MeetingLibraryModel.SpeakerRosterEntry,
    item: MeetingLibraryItem, active: Bool, revision contextRevision: Int, grouped: Bool
  ) -> some View {
      SpeakerNamingSuggestionBanner(
        rows: suggestions,
        onAdopt: {
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return }
          if !active {
            closeTranscriptSearch()
            model.beginSpeakerReview(entry.label, of: item)
          }
          model.adoptNamingSuggestionChecked($0, of: item)
        },
        onDismiss: { suggestion in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return }
          model.dismissNamingSuggestion(suggestion, of: item)
        },
        onJump: { seconds in
          // Evidence may be spoken by someone else; keep the selected original-label target.
          if !active { model.beginSpeakerReview(entry.label, of: item) }
          closeTranscriptSearch()
          model.jumpToTranscript(seconds)
        },
        resolve: { model.namingEvidence($0, of: item) },
        source: grouped ? "转写" : nil,
        adoptDisabled: adoptBlockedByDraft(entry.label)
      )
      .disabled(!model.canEditTranscript(for: item))
  }

  private func speakerReviewActions(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> some View {
    let excluded = item.excludedSpeakers.contains(entry.label)
    let contextRevision = model.transcriptContextRevision
    let name = entry.name.isEmpty ? entry.label : entry.name
    let shared = model.speakerRoster(for: item).filter {
      ($0.name.isEmpty ? $0.label : $0.name) == name
    }.count
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text("当前核对：\(entry.label) · \(entry.segmentCount) 段")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.accent)
        .runtimeAccessibilityIdentifier("transcript.naming.current")
      HStack(spacing: Tokens.V1.Space.xs) {
        Button("只看此人") { model.showOnlyReviewedSpeaker(of: item) }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("transcript.naming.only")
        Button("看上下文") {
          closeTranscriptSearch()
          model.showSpeakerReviewContext(of: item)
        }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("transcript.naming.context")
      }
      if let progress = model.speakerHighlightProgress(for: item), model.speakerHighlight == name {
        HStack(spacing: Tokens.V1.Space.xs) {
          Button("上一处") { model.stepSpeakerHighlight(by: -1, of: item) }
            .runtimeAccessibilityIdentifier("transcript.naming.previous")
          Text("\(progress.index + 1)/\(progress.count)")
            .monospacedDigit()
          Button("下一处") { model.stepSpeakerHighlight(by: 1, of: item) }
            .runtimeAccessibilityIdentifier("transcript.naming.next")
        }
        .font(Tokens.V1.Text.meta.font)
        .buttonStyle(.v1Quiet)
      } else {
        Text(model.speakerFilters.isEmpty ? "暂无可跟读发言" : "只看中；点“看上下文”逐处核对")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      if shared > 1 {
        Text("阅读包含 \(shared) 个同名分组；以下操作只针对 \(entry.label)。")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
      }
      Button(excluded ? "恢复这一组的纪要参与" : "这一组不进纪要") {
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
        else { return }
        model.setSpeakerExcluded(entry.label, excluded: !excluded, of: item)
      }
      .buttonStyle(.v1Outline)
      .disabled(!model.canEditTranscript(for: item))
      .runtimeAccessibilityIdentifier("transcript.naming.exclude")
      Text("作用于原始 \(entry.label) 的全部 \(entry.segmentCount) 段，含单段更正给他人的发言；原文保留。")
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

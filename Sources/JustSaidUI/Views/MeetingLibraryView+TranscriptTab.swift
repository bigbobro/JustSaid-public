import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
extension MeetingLibraryView {
  /// 完整转写交给外框的东西。
  func transcriptParts(_ item: MeetingLibraryItem) -> MeetingDetailParts {
    let hasTranscript = model.hasContent(for: item, tab: .transcript)
    let isLoading = model.isArtifactsLoading(for: item)
    let topics = hasTranscript ? model.selectedHistoryTopics : []
    let chapters = topics.contains { ChapterNavigation.startSeconds(for: $0) != nil } ? topics : []
    let revision = model.transcriptContextRevision
    var contents = MeetingContents(
      entries: topicEntries(chapters), emptyHint: isLoading || model.hidesAllHistoryTopics ? nil : "还没有归纳出话题",
      identifier: "chapter.spread")
    let hours = topicClockUsesHours(chapters)
    let names = model.liveTopicReferences(for: item)
    for (index, topic) in chapters.enumerated() {
      contents.entries[index].time = TopicTimeRangeDisplay.label(topic.timeRangeLabel, usesHours: hours)
      let bullets = topic.bullets.prefix(3).map { $0.text.renderingSpeakers(names).plainText }
      contents.entries[index].bullets = bullets
      // 栏里每条最多两行，全文在悬停提示里。
      contents.entries[index].help = ([contents.entries[index].help] + bullets).joined(separator: "\n")
      contents.entries[index].hasVisualization = topic.hasVisualization
      contents.entries[index].isEnabled =
        !model.isTranscriptBatchSelecting && ChapterNavigation.startSeconds(for: topic) != nil
    }
    contents.onSelect = { id in
      guard let index = contents.entries.firstIndex(where: { $0.id == id }) else { return }
      selectPostMeetingChapter(chapters[index], item: item, revision: revision)
    }
    let notice = AnyView(taskNotices(item))
    return MeetingDetailParts(
      pinnedRows: AnyView(transcriptPinnedRows(item)), contents: contents,
      // 认名开着时正文保持可读可滚,一边扫正文一边填名(owner 2026-09-20:「我认名一定是在下面看」)。
      rail: hasTranscript ? transcriptRailPart(item) : nil,
      body: { columns in
        hasTranscript
          ? AnyView(
            followsTranscriptRail(
              transcriptBody(item, isLoadingArtifacts: isLoading, notice: notice), item: item, columns: columns))
          : AnyView(documentPane(item, notice: notice, columns: columns))
      })
  }

  /// 钉在完整转写正文上面的条件行：搜索、筛选、高亮，最后是选段条。没出现的不占位。
  @ViewBuilder
  func transcriptPinnedRows(_ item: MeetingLibraryItem) -> some View {
    speakerSpanNotice(item)
    transcriptFilterRow(item)
    transcriptSelectionRow(item)
  }

  /// 说话人命名行(F2)。
  ///
  /// 痛点实证:A/B 仲裁时「这个参数收集的责任人到底是 张三 还是 李四」无法定论,
  /// 因为我方转写通篇只有「发言人 N」。填一次真名,这场会的转写就认得人
  /// (纪要请求只带编号,local-voiceprint-naming 票 01)。
  /// 转写还没跑出来时整行不出现——没有发言人可命名。
  @ViewBuilder
  func transcriptFilterRow(_ item: MeetingLibraryItem) -> some View {
    TranscriptExclusionNotice(item: item) { dismissed, dismiss in
      transcriptControls(item, dismissed: dismissed, dismiss: dismiss)
    }
    .id(item.id)
    .onChange(of: item.transcriptFingerprint, initial: true) { _, fingerprint in
      guard let fingerprint, let saved = meetingPageMemory.speakerDrafts[item.meetingID] else { return }
      guard saved.target.item.id == item.id, saved.target.item.transcriptFingerprint == fingerprint else {
        meetingPageMemory.speakerDrafts[item.meetingID] = nil
        return
      }
      guard model.pendingSpeakerOverride == nil, model.canEditTranscript(for: item) else { return }
      model.pendingSpeakerOverride = saved.target
    }
  }

  @ViewBuilder
  private func transcriptControls(
    _ item: MeetingLibraryItem, dismissed: Bool, dismiss: @escaping () -> Void
  ) -> some View {
    // 出错信息也挂在这一行:命名行只在「有非我说话人」时才出现,而右键更正对每一段都开放
    // (包括「我」的段落)。只靠命名行报错,通篇都是「我」的会议就会静默失败——
    // 那正是 speakerNameError 存在要防的事。
    // 从核对栏改的写在那一段下面，这里不重复。
    let overrideError = showsReviewError(item) ? nil : model.speakerNameError
    let contextRevision = model.transcriptContextRevision
    let normalizedQuery = normalizedTranscriptSearchQuery
    let filteredCount = normalizedQuery.isEmpty ? 0 : TranscriptDocumentView.filtering(
      model.transcriptRows(for: item), to: model.speakerFilters, matching: normalizedQuery
    ).reduce(into: 0) { count, row in
      if case .speech = row { count += 1 }
    }
    let excludedRangeCount = item.excludedRanges.count
    let excludedSpeakerCount = item.excludedSpeakers.count
    let hasExclusions = !dismissed && (excludedRangeCount > 0 || excludedSpeakerCount > 0)
    let summaryQuery = isTranscriptSearchPresented ? "" : normalizedQuery
    let hasFilterCombination =
      !summaryQuery.isEmpty
      || !model.speakerFilters.isEmpty
      || hasExclusions
    if isTranscriptSearchPresented || hasFilterCombination
      || model.speakerHighlight != nil
      || model.pendingSpeakerOverride != nil
      || model.exclusionError != nil
      || overrideError != nil
    {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if isTranscriptSearchPresented {
          HStack(spacing: Tokens.V1.Space.xs) {
            Image(systemName: "magnifyingglass")
              .font(Tokens.V1.Text.label.font)
              .foregroundStyle(Tokens.V1.Color.quietInk)
              .accessibilityHidden(true)
            TextField("搜索完整转写", text: $transcriptSearchQuery)
              .textFieldStyle(.plain)
              .font(Tokens.V1.Text.label.font.weight(.regular))
              .foregroundStyle(Tokens.V1.Color.ink)
              .focused($isTranscriptSearchFocused)
              .onFieldEscape { closeTranscriptSearch() }
              .runtimeAccessibilityIdentifier("transcript.search.field")
            if !normalizedQuery.isEmpty {
              Text("命中 \(filteredCount) 条")
                .font(Tokens.V1.Text.meta.font.monospacedDigit())
                .foregroundStyle(Tokens.V1.Color.quietInk)
                .fixedSize(horizontal: true, vertical: false)
                .runtimeAccessibilityIdentifier("transcript.search.count")
            }
            Button {
              closeTranscriptSearch()
            } label: {
              Image(systemName: "xmark")
            }
            .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
            .accessibilityLabel("关闭转写搜索")
            .runtimeAccessibilityIdentifier("transcript.search.close")
          }
          .padding(.leading, Tokens.V1.Space.sm)
          .padding(.trailing, Tokens.V1.Space.s2xs)
          .frame(height: Tokens.V1.Size.control)
          .modifier(V1FormSurface(focused: isTranscriptSearchFocused))
        }
        if hasFilterCombination {
          TranscriptFilterSummary(
            query: summaryQuery, count: filteredCount, speakers: model.speakerFilters,
            exclusion: hasExclusions ? exclusionStateLabel(
              rangeCount: excludedRangeCount, speakerCount: excludedSpeakerCount
            ) : nil,
            dismiss: dismiss,
            clearSearch: closeTranscriptSearch, clearSpeakers: model.clearSpeakerFilters
          )
        }
        if let exclusionError = model.exclusionError {
          Text(exclusionError)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let overrideError {
          Text(overrideError)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
        }
        // 高亮常驻条与「只看」同款纪律:隐蔽状态必须可见。两者互斥(model 里结算),
        // 不会同时出现;高亮对象在当前行集里一段都没有时整条不出现。
        if let highlight = model.speakerHighlight,
          let progress = model.speakerHighlightProgress(for: item)
        {
          SpeakerHighlightBar(
            speaker: highlight,
            index: progress.index,
            count: progress.count,
            onPrevious: { model.stepSpeakerHighlight(by: -1, of: item) },
            onNext: { model.stepSpeakerHighlight(by: 1, of: item) },
            onClear: { model.clearSpeakerHighlight() }
          )
        }
        if let pending = model.pendingSpeakerOverride {
          let memory = meetingPageMemory
          let saved = memory.speakerDrafts[pending.item.meetingID]
          NewSpeakerNameField(
            words: pending.words?.words, roster: RosterPeople.shared.roster,
            onLeave: { text in
              // 确定成功、取消、改选另一段都会撤下旧框，不能把旧文字交给新目标。
              guard !text.isEmpty, let current = model.pendingSpeakerOverride, current.fieldID == pending.fieldID else { return }
              memory.speakerDrafts[current.item.meetingID] = (current, text)
            },
            draft: saved?.target.fieldID == pending.fieldID ? saved?.text ?? "" : ""
          ) { choice in
            guard model.isCurrentTranscriptUIContext(for: pending.item, revision: contextRevision)
            else { return }
            if let words = pending.words { return model.fillSpeakerWords(words, with: choice) }
            switch choice {
            case .person(let person): model.setSpeakerOverride(person, for: pending.line, of: pending.item)
            case .typed(let name): model.setSpeakerOverride(name, for: pending.line, of: pending.item)
            case .me: break  // 这里不列「我」。
            }
          } onAddToRoster: { name in
            guard model.isCurrentTranscriptUIContext(for: pending.item, revision: contextRevision)
            else { return }
            Task {
              if let words = pending.words { return await model.addToRoster(name, for: words) }
              await model.addToRoster(name, for: pending.line, of: pending.item)
            }
          } onCancel: {
            model.pendingSpeakerOverride = nil
          }
          .id(pending.fieldID)
          .onAppear { memory.speakerDrafts[pending.item.meetingID] = nil }
        }
      }
      .padding(.vertical, Tokens.V1.Space.sm)
      // 和正文共用阅读列边距。
      .leadingReadingColumn()
    }
  }
}

private extension MeetingLibraryModel.PendingSpeakerOverride {
  var fieldID: String {
    "\(item.id):\(item.meetingID):\(item.transcriptFingerprint ?? ""):\(line.overrideKey):\(words.map { String(describing: $0.words.range) } ?? "")"
  }
}

/// 搜索和只看可以直接解除。排除写在会议记录里，关闭胶囊只收起提示。
private struct TranscriptExclusionNotice<Content: View>: View {
  let item: MeetingLibraryItem
  let content: (Bool, @escaping () -> Void) -> Content
  @State private var dismissed = false

  var body: some View {
    content(dismissed, { dismissed = true })
      .onChange(of: item.excludedRanges) { _, _ in dismissed = false }
      .onChange(of: item.excludedSpeakers) { _, _ in dismissed = false }
  }
}

package struct TranscriptFilterSummary: View {
  let query: String
  let count: Int
  let speakers: Set<String>
  let exclusion: String?
  let dismiss: () -> Void
  let clearSearch: () -> Void
  let clearSpeakers: () -> Void

  package init(
    query: String, count: Int, speakers: Set<String>, exclusion: String? = nil,
    dismiss: @escaping () -> Void = {},
    clearSearch: @escaping () -> Void, clearSpeakers: @escaping () -> Void
  ) {
    self.query = query
    self.count = count
    self.speakers = speakers
    self.exclusion = exclusion
    self.dismiss = dismiss
    self.clearSearch = clearSearch
    self.clearSpeakers = clearSpeakers
  }

  package var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if !query.isEmpty {
        pill("搜索：\(query) · \(count) 条", id: "search", action: clearSearch)
      }
      if !speakers.isEmpty {
        pill("只看：\(speakers.sorted().joined(separator: "、"))", id: "speaker", action: clearSpeakers)
      }
      if let exclusion {
        pill(exclusion, id: "excluded", symbol: "chevron.up", action: dismiss)
      }
    }
    .runtimeAccessibilityIdentifier("transcript.filter-summary")
  }

  private func pill(
    _ text: String, id: String, symbol: String = "xmark", action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(text).lineLimit(1).truncationMode(.middle)
        Image(systemName: symbol).font(Tokens.V1.Text.micro.font)
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .background(Tokens.V1.Color.fieldTint, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      .contentShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
    }
    .buttonStyle(.plain)
    .help(text)
    .runtimeAccessibilityIdentifier("transcript.filter-summary.\(id)")
  }
}

/// public:验证程序直接摆出来断言结构(整页 probe 预置不了高亮态)。
public struct SpeakerHighlightBar: View {
  private let speaker: String
  /// 0-based;展示时 +1。
  private let index: Int
  private let count: Int
  private let onPrevious: () -> Void
  private let onNext: () -> Void
  private let onClear: () -> Void

  public init(
    speaker: String,
    index: Int,
    count: Int,
    onPrevious: @escaping () -> Void,
    onNext: @escaping () -> Void,
    onClear: @escaping () -> Void
  ) {
    self.speaker = speaker
    self.index = index
    self.count = count
    self.onPrevious = onPrevious
    self.onNext = onNext
    self.onClear = onClear
  }

  public var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("高亮：\(speaker) · \(index + 1)/\(count)")
        .font(Tokens.V1.Text.strong.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.accent)
        .lineLimit(1)
      Button("上一处", systemImage: "chevron.left", action: onPrevious)
        .runtimeAccessibilityIdentifier("transcript.highlight-bar.previous")
      Button("下一处", systemImage: "chevron.right", action: onNext)
        .runtimeAccessibilityIdentifier("transcript.highlight-bar.next")
      Button(action: onClear) { Image(systemName: "xmark") }
        .accessibilityLabel("退出对「\(speaker)」的高亮")
        .runtimeAccessibilityIdentifier("transcript.highlight-bar.clear")
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.v1Icon)
    .font(Tokens.V1.Text.label.font)
    .foregroundStyle(Tokens.V1.Color.ink2)
    .runtimeAccessibilityIdentifier("transcript.highlight-bar")
  }
}

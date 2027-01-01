import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 选段条，排在搜索、过滤、高亮条后面，回听条前面。没在选、也没有选区时不占位。
  @ViewBuilder
  func transcriptSelectionRow(_ item: MeetingLibraryItem) -> some View {
    let selection = model.transcriptSelection
    if model.isTranscriptBatchSelecting || selection != nil {
      let rows = model.transcriptPresentation(for: item).rows
      let selected = selection.map {
        TranscriptDocumentView.selectedLineIndexes(in: rows, anchor: $0.anchorIndex, focus: $0.focusIndex)
      } ?? []
      let visible = TranscriptDocumentView.filtering(rows, to: model.speakerFilters, matching: transcriptSearchQuery)
        .reduce(into: 0) { count, row in
          if case .speech(let line) = row, selected.contains(line.index) { count += 1 }
        }
      let exclude = transcriptRangeExclusion(item)
      TranscriptSelectionBar(
        count: selected.isEmpty ? nil : selected.count,
        onApply: {
          guard let current = model.transcriptSelection,
            let ends = TranscriptDocumentView.selectionEnds(in: rows, current)
          else { return }
          exclude(ends.first, ends.last)
        },
        onClear: {
          model.transcriptSelection = nil
          model.cancelTranscriptBatch()
        },
        isBatchSelecting: model.isTranscriptBatchSelecting,
        hiddenCount: selected.count - visible,
        onReselect: { model.transcriptSelection = nil }
      )
      .padding(.top, Tokens.V1.Space.xs)
      .padding(.bottom, Tokens.V1.Space.sm)
      .leadingReadingColumn()
    }
  }

  /// 把一段标成不进纪要，选段条和右键菜单共用。选段的意图和版本在画出来时就记下，晚到的点按不会
  /// 落到别的会、别的版本上。
  private func transcriptRangeExclusion(
    _ item: MeetingLibraryItem
  ) -> (TranscriptSpeechLine, TranscriptSpeechLine) -> Void {
    let batchItem = model.transcriptBatchItem
    let batchIntentID = model.transcriptBatchIntentID
    let contextRevision = model.transcriptContextRevision
    return { first, last in
      guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision) else { return }
      if let batchItem {
        guard let batchIntentID else { return }
        model.applyTranscriptBatch(from: first, to: last, of: batchItem, intentID: batchIntentID)
      } else {
        model.excludeTranscriptRange(from: first, to: last, of: item)
      }
    }
  }

  @ViewBuilder
  func transcriptBody(
    _ selected: MeetingLibraryItem, isLoadingArtifacts: Bool, notice: AnyView
  ) -> some View {
    let presentation = model.transcriptPresentation(for: selected)
    let contextRevision = model.transcriptContextRevision
    let isCurrentContext = {
      model.isCurrentTranscriptUIContext(for: selected, revision: contextRevision)
    }
    let actions = transcriptLineActions(selected)
    TranscriptDocumentView(
      rows: presentation.rows,
      recognitionFlagIndexes: presentation.recognitionFlagIndexes,
      speakerFilters: model.speakerFilters,
      searchQuery: transcriptSearchQuery,
      speakers: presentation.displaySpeakers,
      nameableLabels: presentation.speakerLabels,
      onSelectSpeaker: { model.toggleSpeakerFilter($0) },
      onOverride: actions.onOverride,
      onRequestNewName: actions.onRequestNewName,
      excludedRanges: selected.excludedRanges,
      excludedSpeakers: selected.excludedSpeakers,
      sleepPauses: selected.sleepPauses,
      captureGapNotes: selected.transcriptGapNotes,
      onExcludeLine: actions.onExcludeLine,
      onRemoveExclusion: actions.onRemoveExclusion,
      onSetSpeakerExcluded: actions.onSetSpeakerExcluded,
      // 点正文里的名字 → 右栏认名面板;⌥点仍是「只看此人」。
      onRequestNamingLine: { line in
        guard isCurrentContext() else { return }
        model.beginSpeakerReview(line.originalSpeaker, at: line, of: selected)
        meetingPageMemory.opensSpeakerReview = true
      },
      isBatchSelecting: model.isTranscriptBatchSelecting,
      onCancelBatch: model.cancelTranscriptBatch,
      onViewportLine: model.recordTranscriptViewport,
      onToggleSpeakerHighlight: { model.toggleSpeakerHighlight($0) },
      highlightedSpeaker: model.speakerHighlight,
      selection: $model.transcriptSelection,
      onExcludeRange: transcriptRangeExclusion(selected),
      readingPlace: meetingPageMemory.transcriptPlace(in: selected.id),
      onViewportAnchor: { model.transcriptViewportSeconds = $0 },
      chapterStarts: model.selectedHistoryTopics.map { ChapterNavigation.startSeconds(for: $0) },
      onChapterChange: { meetingPageMemory.contents.current = $0.map { "chapter-\($0)" } },
      // 读取期间挂载的是空正文，等真实内容到达再让 TextKit 消费定位。
      jumpRequest: isLoadingArtifacts && model.transcriptJumpRequest?.isLibrarySearchHit == true
        ? .constant(nil) : $model.transcriptJumpRequest,
      notice: notice
    )
    .editingWords(actions.words, unusable: model.artifactCache[selected.id]?.transcript.unusableSpanLines ?? [])
    .offering(actions.rosterChoices, onChoose: actions.onChoosePerson)
    .reviewing(transcriptRail.navigation.listening, speaker: inspectedTranscriptSpeaker(selected))
    .modifier(SpeakerWordsDialog(model: model))
    // Esc 先退搜索,再沿用 0.7 的“清选段 → 清高亮”顺序。
    // 输入框内的 Esc 在字段级先行消费。
    .onExitCommand {
      handleLibraryExitCommand()
    }
  }

  /// 改一段是谁说的、进不进纪要。正文和核对栏的菜单都从这里写，晚到的点按不会落到别的会、别的稿上。
  func transcriptLineActions(_ item: MeetingLibraryItem) -> TranscriptLineMenu.Actions {
    let revision = model.transcriptContextRevision
    let isCurrent = { model.isCurrentTranscriptUIContext(for: item, revision: revision) }
    return .init(
      onOverride: { line, name in
        guard isCurrent() else { return }
        model.setSpeakerOverride(name, for: line, of: item, selectedLabel: true)
      },
      onChoosePerson: { line, person in
        guard isCurrent() else { return }
        model.setSpeakerOverride(person, for: line, of: item)
      },
      onRequestNewName: { line in
        guard isCurrent() else { return }
        model.requestSpeakerOverride(for: line, of: item)
      },
      rosterChoices: model.rosterChoices(for: item),
      onExcludeLine: { line in
        guard isCurrent() else { return }
        model.excludeTranscriptLine(line, of: item)
      },
      onRemoveExclusion: { id in
        guard isCurrent() else { return }
        model.removeExclusion(id: id, of: item)
      },
      onSetSpeakerExcluded: { label, excluded in
        guard isCurrent() else { return }
        model.setSpeakerExcluded(label, excluded: excluded, of: item)
      },
      words: wordsEditing(item, edits: model.artifactCache[item.id]?.transcript.handEdits, isCurrent: isCurrent))
  }

  /// `edits` 是画出这份正文时的手改，和选区一起交回去核对。
  private func wordsEditing(
    _ item: MeetingLibraryItem, edits: SpeakerHandEdits?, isCurrent: @escaping () -> Bool
  ) -> TranscriptWordsEditing {
    func act(_ body: @escaping (SpeakerWordsEdit) -> Void) -> (TranscriptWords) -> Void {
      { words in
        guard isCurrent(), let edits else { return }
        body(SpeakerWordsEdit(words: words, item: item, edits: edits))
      }
    }
    return TranscriptWordsEditing(
      isEnabled: edits != nil && model.canEditTranscript(for: item) && !transcriptRail.navigation.registration,
      onAssign: { words, target in act { model.assignSpeakerWords($0, to: target) }(words) },
      onRequestName: act(model.requestSpeakerWordsName),
      onClearUnusable: { line in act(model.clearUnusableSpans)(.whole(line)) })
  }
}

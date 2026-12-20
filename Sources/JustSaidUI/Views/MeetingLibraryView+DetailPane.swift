import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
extension MeetingLibraryView {
  // MARK: - 详情

  @ViewBuilder
  var detail: some View {
    if let selected = model.selectedItem {
      GeometryReader { viewport in
        // 只读取父视口。先为正文和两侧留白保留空间，再分配可收缩的章节栏。
        let room = viewport.size.width - Tokens.V1.Size.meetingReadingMinWidth - 2 * Tokens.V1.Space.xl
        let chapters = transcriptChapters(for: selected, room: room)
        VStack(alignment: .leading, spacing: .zero) {
          detailToolbar(selected, inlineChapters: !chapters.isEmpty)
          // 右侧补充记录只收窄阅读列的右缘。补回左侧原有留白，最多补一个栏宽，
          // 超宽窗口仍由 readingColumn 居中。只读父视口，正文不参与计算。
          let margin = max(.zero, (viewport.size.width - ReadingColumn.width) / 2 - Tokens.V1.Space.xl)
          let inset = model.tab == .inMeeting ? min(margin, Tokens.V1.Size.meetingRailWidth) : .zero
          HStack(alignment: .top, spacing: .zero) {
            detailColumn(selected)
            detailRail(selected, chapters: chapters, room: room)
          }
          .padding(.leading, inset)
        }
        .onChange(of: selected.id, initial: true) { _, _ in syncCandidates(selected) }
        .onChange(of: model.artifactLoadRevision) { _, _ in syncCandidates(selected) }
      }
      // 「原话」的回听只挂这一次：换会、离开详情页、同场改排除都停（03）。
      .originalQuotePlayback(model: model, item: selected)
      .meetingCandidateReceipt(
        page: model.canProcessActions(selected) ? todoPage : nil, meetingID: selected.meetingID,
        trailingInset: candidateReceiptInset, onShowTodos: { onShowTodos?() })
      .focusable(true)
      .focused($focusedPane, equals: .detail)
      .focusEffectDisabled()
      .onExitCommand {
        handleLibraryExitCommand()
      }
      // 页底是 `color-paper`(窗口内容区);`raised` 只给控件和弹层,深色下整页不再亮一档(ui-polish E-08)。
      .background(Tokens.V1.Color.paper)
      .background { sourceJumpMarker }
    } else {
      VStack(spacing: Tokens.V1.Space.xs) {
        Text(model.isReloading ? "正在读取会议…" : "未能读取这场会议")
          .font(.system(size: textScale.size(Tokens.V1.Text.strong.size), weight: .semibold))
          .foregroundStyle(Tokens.V1.Color.ink2)
        meetingBackButton
        Text("可以看这场会的纪要、完整转写，以及会中记录。")
          .font(.system(size: textScale.size(Tokens.V1.Text.meta.size)))
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      .runtimeAccessibilityIdentifier("library.empty-detail-content")
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Tokens.V1.Color.paper)
      .background { sourceJumpMarker }
    }
  }

  /// 仅标识请求发布；定位验收必须检查正文目标在原生滚动视口内。
  @ViewBuilder
  var sourceJumpMarker: some View {
    if returnsToTodos, let seconds = model.transcriptJumpRequest?.seconds {
      Color.clear
        .frame(width: 1, height: 1)
        .accessibilityHidden(true)
        .runtimeAccessibilityIdentifier("todos.source.requested.\(Int(seconds.rounded()))")
    }
  }

  /// 页头和正文共用右栏以外的空间。读取遮罩只覆盖正文，搜索和页头仍可用。
  private func detailColumn(_ selected: MeetingLibraryItem) -> some View {
    let isLoadingArtifacts = model.isArtifactsLoading(for: selected)
    return VStack(alignment: .leading, spacing: .zero) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        detailHeader(selected)
        if let failure = model.sourceJumpFailure {
          NoticeShell(level: .warn, systemImage: "exclamationmark.triangle", text: failure) {
            Button("重新定位", action: model.retrySourceJump)
              .buttonStyle(.v1Outline)
              .runtimeAccessibilityIdentifier("todos.source.retry")
          }
          .runtimeAccessibilityIdentifier("todos.source.failure")
        }
        if model.hasFailedArtifacts(for: selected) {
          NoticeShell(
            level: .warn, systemImage: "exclamationmark.triangle", text: "未能读取这场会议。请返回会议库重新扫描。"
          ) {
            Button("重新扫描") { model.reload() }.buttonStyle(.v1Outline)
          }
          .runtimeAccessibilityIdentifier("meeting.read-failure")
        }
        minutesGenerationBanner(selected)
      }
      .readingColumn()
      .padding(.vertical, Tokens.V1.Space.sm)
      Divider().readingColumn()
      if model.tab == .transcript {
        transcriptFilterRow(selected)
      }
      MeetingPlaybackHeader(transcript: model.tab == .transcript)
      VStack(alignment: .leading, spacing: .zero) {
        if model.tab == .onePage {
          meetingPage(selected)
        } else if model.tab == .transcript,
          model.hasContent(for: selected, tab: .transcript)
        {
          let presentation = model.transcriptPresentation(for: selected)
          let batchItem = model.transcriptBatchItem
          let batchIntentID = model.transcriptBatchIntentID
          let contextRevision = model.transcriptContextRevision
          let isCurrentContext = {
            model.isCurrentTranscriptUIContext(for: selected, revision: contextRevision)
          }
          TranscriptDocumentView(
            rows: presentation.rows,
            recognitionFlagIndexes: presentation.recognitionFlagIndexes,
            speakerFilters: model.speakerFilters,
            searchQuery: transcriptSearchQuery,
            speakers: presentation.displaySpeakers,
            nameableLabels: presentation.speakerLabels,
            onSelectSpeaker: { model.toggleSpeakerFilter($0) },
            onOverride: { line, name in
              guard isCurrentContext() else { return }
              model.setSpeakerOverride(name, for: line, of: selected, selectedLabel: true)
            },
            onRequestNewName: { line in
              guard isCurrentContext() else { return }
              model.requestSpeakerOverride(for: line, of: selected)
            },
            excludedRanges: selected.excludedRanges,
            excludedSpeakers: selected.excludedSpeakers,
            sleepPauses: selected.sleepPauses,
            captureGapNotes: selected.transcriptGapNotes,
            onExcludeLine: { line in
              guard isCurrentContext() else { return }
              model.excludeTranscriptLine(line, of: selected)
            },
            onRemoveExclusion: { id in
              guard isCurrentContext() else { return }
              model.removeExclusion(id: id, of: selected)
            },
            onSetSpeakerExcluded: { label, excluded in
              guard isCurrentContext() else { return }
              model.setSpeakerExcluded(label, excluded: excluded, of: selected)
            },
            // 点正文里的名字 → 右栏认名面板;⌥点仍是「只看此人」。
            onRequestNamingLine: { line in
              guard isCurrentContext() else { return }
              model.beginSpeakerReview(line.originalSpeaker, at: line, of: selected)
              showsSpeakerNaming = true
            },
            isBatchSelecting: model.isTranscriptBatchSelecting,
            onCancelBatch: model.cancelTranscriptBatch,
            onViewportLine: model.recordTranscriptViewport,
            onToggleSpeakerHighlight: { model.toggleSpeakerHighlight($0) },
            highlightedSpeaker: model.speakerHighlight,
            selection: $model.transcriptSelection,
            onExcludeRange: { first, last in
              guard isCurrentContext() else { return }
              if let batchItem {
                guard let batchIntentID else { return }
                model.applyTranscriptBatch(
                  from: first, to: last, of: batchItem, intentID: batchIntentID)
              } else {
                model.excludeTranscriptRange(from: first, to: last, of: selected)
              }
            },
            scrollOffset: tabScrollBinding(for: .transcript),
            onViewportAnchor: { model.transcriptViewportSeconds = $0 },
            // 读取期间挂载的是空正文，等真实内容到达再让 TextKit 消费定位。
            jumpRequest: isLoadingArtifacts && model.transcriptJumpRequest?.isLibrarySearchHit == true
              ? .constant(nil) : $model.transcriptJumpRequest
          )
          // Esc 先退搜索,再沿用 0.7 的“清选段 → 清高亮”顺序。
          // 输入框内的 Esc 在字段级先行消费。
          .onExitCommand {
            handleLibraryExitCommand()
          }
        } else if model.tab == .inMeeting {
          inMeetingPage(selected)
        } else {
          MeetingDocumentView(
            document: model.document(for: selected, tab: model.tab),
            scrollOffset: tabScrollBinding(for: model.tab)
          )
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .environment(\.meetingClockUsesHours, (selected.endedAt.map(selected.recordedDuration(until:)) ?? 0) >= 3_600)
      .disabled(isLoadingArtifacts)
      .accessibilityHidden(isLoadingArtifacts)
      .overlay {
        if isLoadingArtifacts {
          VStack(spacing: Tokens.V1.Space.xs) {
            ProgressView()
            Text("正在读取会议内容…")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
          .padding(Tokens.V1.Space.md)
          .background(
            RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
              .fill(Tokens.V1.Color.raised)
          )
          .runtimeAccessibilityIdentifier("library.loading-detail-content")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Tokens.V1.Color.paper)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// 「这场会」(meeting-recap 票 02):最新中文版有结构时同页阅读;英文版、中文历史版本、
  /// 生成中草稿与没有结构的纪要只画所选正文,不混入最新结构、行动和待办候选。
  @ViewBuilder
  private func meetingPage(_ item: MeetingLibraryItem) -> some View {
    let reading = model.recapReading(for: item)
    let showsQuickDraft =
      reading == nil && model.isReadingLatestChinese
      && model.activeLiveMinutesDraft(for: item) == nil && model.isQuickDraftOnePager(item)
    // 页面级提示放进居中阅读列，和正文同宽、同一左缘(ui-polish F-04)。同页阅读时传进
    // `MeetingRecapPage` 的提示插槽，有侧栏目录时对齐正文列;其余正文在这里套同一个列。
    let readsRecap = reading != nil && !(model.verifyWorkbenchEnabled && model.showsCheckWorkbench)
    let recapNotice = model.onePagerFreshnessNotice(for: item).map {
      MinutesFreshnessNotice(text: $0, probe: "library.one-pager.freshness")
    }
    // 附加产物局部失败:只在 EN 提示 + 重试,不惊动全局状态(D2)。
    let showsPartialEnglish = model.minutesVariant == .english && item.englishMinutesPartialFailure != nil
    let freshness =
      reading != nil || showsQuickDraft
      ? recapNotice
      : model.minutesFreshnessNotice(for: item).map {
        MinutesFreshnessNotice(
          text: $0, probe: "library.minutes.freshness.\(model.minutesVariant == .english ? "en" : "zh")")
      }
    if !readsRecap, showsPartialEnglish || freshness != nil || !model.isReadingLatestChinese {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if showsPartialEnglish {
          partialEnglishMinutesBanner(item)
        }
        freshness
        if !model.isReadingLatestChinese {
          selectedVersionNote(item)
        }
      }
      .readingColumn()
      .padding(.vertical, Tokens.V1.Space.xs)
    }
    Group {
      // 内部核对工作台开着时整块交给正文 pane(它自带工作台),不被同页阅读挡住。
      if let reading, readsRecap {
        let key = meetingPageKey(for: item, block: .recap)
        let previewKey = key.map {
          MeetingPageMemory.Key(directory: $0.directory, edition: $0.edition, block: .actionPreview)
        }
        let actions = RecapActionInput(
          recap: reading.recap, meetingID: item.meetingID, editable: true, references: reading.references)
        MeetingRecapPage(
          recap: reading.recap,
          display: reading.display,
          chapterMarkdown: reading.chapterMarkdown,
          preambleLines: reading.preambleLines,
          durationSeconds: item.endedAt.map(item.recordedDuration(until:)),
          onJumpToTranscript: model.jumpToTranscript,
          scrollOffset: meetingPageMemory.offset(for: key),
          actionPreviewOffset: meetingPageMemory.offset(for: previewKey),
          expanded: meetingPageMemory.expansion(for: key),
          quoteSource: reading.quoteRecap,
          actionInput: actions, todos: todoPage, actionOutputs: AnyView(actionOutputs(item)),
          notice: recapNotice.map { AnyView($0) }
        )
        .environment(\.recapActionQuote) { row in
          // 冲突 UUID 的行各有原话，不能拿 ID 反查第一条。
          let sources = OriginalQuote.sources(for: row).map { source in
            guard case .update(let text) = source.role else { return source }
            return OriginalQuoteSource(role: .update(actions.render(text)), anchor: source.anchor)
          }
          return AnyView(OriginalQuoteButton(sources: sources))
        }
        .id(key)
      } else if showsQuickDraft, let onePager = model.onePager(for: item) {
        let key = meetingPageKey(for: item, block: .quickDraft)
        OnePagerView(
          document: onePager,
          isLegacyFallback: true,
          isQuickDraft: true,
          topics: model.selectedHistoryTopics,
          onJumpToTranscript: model.jumpToTranscript,
          scrollOffset: meetingPageMemory.offset(for: key)
        )
        .id(key)
      } else {
        // 无条件实例化(红线 6):生成中投影/原始数据/盘上产物三态的
        // 显隐判断全部收在 `MinutesDocumentPane` 内部。
        let key = meetingPageKey(for: item, block: .document)
        minutesPane(item, key: key)
          // 换语言或版本时正文换成那一版、从它自己记的位置读(首次打开回顶)。
          .id(key)
      }
    }
  }

  /// 读的不是最新中文版时说清楚:这里只有这一版的正文,行动和待办在最新中文版。
  /// 警示级 `NoticeShell`(ui-polish E-05),放在阅读列里(F-04)。
  private func selectedVersionNote(_ item: MeetingLibraryItem) -> some View {
    NoticeShell(
      level: .warn, systemImage: "exclamationmark.triangle",
      text: "正在看\(model.selectedMinutesVersionLabel)。行动和待办在最新中文版。"
    ) {
      if item.hasChineseMinutes {
        Button("回到最新中文版") { model.returnToLatestChineseMinutes() }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("meeting.version.latest")
      }
    }
    .runtimeAccessibilityIdentifier("meeting.version.note")
  }

  /// 纪要页签正文(08-08 渐进渲染):生成中缓冲区与盘上产物都交给 pane,
  /// 由它内部决定画哪个、怎么画;缓冲区取自 `activeLiveMinutesDraft`(单一事实源)。
  private func minutesPane(_ item: MeetingLibraryItem, key: MeetingPageMemory.Key?) -> some View {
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
      embedsCheckToggle: false
    )
  }

  @ViewBuilder
  private func minutesGenerationBanner(_ item: MeetingLibraryItem) -> some View {
    if case .failed = model.minutesGenerationStage(for: item) {
      LLMRecoveryNotice(
        advice: model.postMeetingTasks.recoveryAdvice(for: item.paths.directory, feature: .minutes)
          ?? .history(feature: .minutes),
        paths: item.paths, retry: { model.requestMinutes(for: item) },
        retryDisabled: !model.canGenerateMinutes(for: item))
    } else {
      MinutesPageFeedback(stage: model.minutesGenerationStage(for: item)) {
        model.requestMinutes(for: item)
      }
      .id(item.id)
      .id(model.tab)
    }
  }

  /// 英文版纪要局部缺失提示条:主产物已成功,只缺这一份;重试不重新计费精转。
  @ViewBuilder
  private func partialEnglishMinutesBanner(_ item: MeetingLibraryItem) -> some View {
    let stage = model.englishMinutesRetryStage(for: item)
    let advice = model.postMeetingTasks.recoveryAdvice(
      for: item.paths.directory, feature: .englishMinutes)
    if !stage.isRunning, advice != nil || !isEnglishRetrySuccess(stage) {
      LLMRecoveryNotice(
        advice: advice
          ?? .history(
            feature: .englishMinutes, occurredAt: item.englishMinutesPartialFailure?.failedAt),
        paths: item.paths,
        retry: model.offersEnglishRetry(for: item)
          ? { model.retryEnglishMinutes(for: item) } : nil,
        retryDisabled: !model.canRetryEnglishMinutes(for: item))
    } else {
      partialEnglishMinutesStatusRow(item)
    }
  }

  /// 英文版重试的状态一行,走 `NoticeShell`(ui-polish E-05):进行中、成功是信息级,
  /// 没生成、重试没成是警示级;「重试英文版」跟在字后面。
  private func partialEnglishMinutesStatusRow(_ item: MeetingLibraryItem) -> some View {
    let stage = model.englishMinutesRetryStage(for: item)
    let level: NoticeLevel
    let systemImage: String
    let text: String
    switch stage {
    case .running(let detail):
      (level, systemImage, text) = (.info, "arrow.triangle.2.circlepath", detail ?? "正在重新生成英文版纪要…")
    case .finished(let notice):
      (level, systemImage, text) = (.info, "checkmark.circle", notice)
    case .failed(let reason):
      (level, systemImage, text) = (.warn, "exclamationmark.triangle", "英文版重试未成功 · \(reason)")
    case .none, .unavailable:
      (level, systemImage, text) = (
        .warn, "exclamationmark.triangle",
        item.englishMinutesPartialFailure.map(\.displayDescription) ?? "英文版纪要未生成"
      )
    }
    return NoticeShell(level: level, systemImage: systemImage, text: text) {
      // 按钮始终露出(只要有局部失败且未在跑),无管线时 disable——避免验证/只读打开时
      // 提示条「看得见却点不到」被误判成静默吞掉。
      if !stage.isRunning, item.canRetryEnglishMinutes {
        Button("重试英文版") {
          model.retryEnglishMinutes(for: item)
        }
        .buttonStyle(.v1Outline)
        .disabled(!model.canRetryEnglishMinutes(for: item))
        .runtimeAccessibilityIdentifier("library.retry-english-minutes")
      }
    }
    .runtimeAccessibilityIdentifier("library.partial-english-minutes")
  }

  private func isEnglishRetrySuccess(_ stage: PostMeetingStage) -> Bool {
    if case .finished = stage {
      return true
    }
    return false
  }

  /// 复制与导出的回执。原来写在整页页脚里,方向 B 拆页脚时它跟着没了:点「复制行动清单」
  /// 没有任何回应,导出看不到进度、不能取消,失败也不说。放回右栏底按钮的正上方。
  @ViewBuilder
  private var exportStatusLine: some View {
    if model.isExporting {
      HStack(spacing: Tokens.V1.Space.xs) {
        ProgressView()
          .controlSize(.small)
        Text(model.exportProgressText ?? "正在导出…")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        Button("取消") {
          model.cancelExport()
        }
        .buttonStyle(.v1Quiet)
        .runtimeAccessibilityIdentifier("library.export.cancel")
      }
      .runtimeAccessibilityIdentifier("library.export.progress")
    }
    if let exportError = model.exportError {
      Text(exportError)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
    } else if let exportNotice = model.exportNotice {
      Text(exportNotice)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ok)
    }
  }

  /// 顶栏 ⋯ 也要用它,所以不能是 private(private 在扩展里等于本文件可见)。
  /// `showsIndicator`:右栏底那颗描边按钮要画下拉箭头,说明点开是菜单;⋯ 里的子菜单不画。
  func exportMeetingPackageMenu(_ item: MeetingLibraryItem, showsIndicator: Bool = false) -> some View {
    Menu {
      ForEach(
        Array(model.recentExportDestinations.enumerated()),
        id: \.offset
      ) { index, destination in
        let parentName = destination.deletingLastPathComponent().lastPathComponent
        let destinationName = destination.lastPathComponent
        Button {
          requestPackageOutput(for: item, preselecting: destination)
        } label: {
          Text(parentName.isEmpty ? destinationName : "\(parentName)/\(destinationName)")
        }
        .help(destination.deletingLastPathComponent().path)
        .runtimeAccessibilityIdentifier("library.export-package.recent-\(index)")
      }
      if !model.recentExportDestinations.isEmpty {
        Divider()
      }
      Button("选择其他文件夹…") {
        requestPackageOutput(for: item, preselecting: nil)
      }
      .runtimeAccessibilityIdentifier("library.export-package.chooser")
    } label: {
      if showsIndicator {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Label("导出会议包", systemImage: "square.and.arrow.up")
          Image(systemName: "chevron.down")
            .imageScale(.small)
            .accessibilityHidden(true)
        }
      } else {
        Text("导出会议包")
      }
    }
    .disabled(!model.canExport(item))
    .help(model.exportDisabledReason(for: item) ?? "包含原始转写及当前纪要等文档；原始转写保留原标签和排除内容")
    .runtimeAccessibilityIdentifier("library.export-package")
  }

  /// 导出会议包的每一条路(右栏、顶栏 ⋯、列表行、最近目录、选位置)都先给范围说明,
  /// 预览里「选择位置导出…」再开选目录面板;从最近目录进来时面板预选那个目录。
  /// 面板确认才导出,取消零写入、最近目录不变(票 02 规则表 4)。
  func requestPackageOutput(for item: MeetingLibraryItem, preselecting directory: URL?) {
    recapOutputRequest?.cancel()
    let itemID = item.id
    recapOutputRequest = RecapOutputRequest(
      output: .package,
      onExport: {
        MeetingPackageExportFlow.run(
          item: item, preselecting: directory, chooser: exportDirectoryChooser, model: model)
      },
      isCurrent: { [weak model] in model?.selectedID == itemID || model?.selectedID == nil })
  }

  func requestActionsOutput(_ item: MeetingLibraryItem) {
    recapOutputRequest = model.actionsOutputSource(for: item)
  }

  func requestSelectedMinutesOutput(_ item: MeetingLibraryItem) {
    recapOutputRequest = model.selectedMinutesOutputSource(for: item)
  }

  private func meetingPageKey(for item: MeetingLibraryItem, block: MeetingPageMemory.Block) -> MeetingPageMemory.Key? {
    guard model.activeLiveMinutesDraft(for: item) == nil, let detail = model.artifactCache[item.id],
      let edition = MinutesEdition(
        detail, variant: model.minutesVariant, revision: model.minutesRevisionID, usesStructure: block != .document)
    else { return nil }
    return .init(directory: item.id, edition: edition, block: block)
  }

  func exportMeetingDiagnosticsMenu(_ item: MeetingLibraryItem) -> some View {
    Menu {
      ForEach(
        Array(model.recentDiagnosticsDestinations.enumerated()),
        id: \.offset
      ) { index, destination in
        let parentName = destination.deletingLastPathComponent().lastPathComponent
        let destinationName = destination.lastPathComponent
        Button {
          model.exportMeetingDiagnostics(for: item, to: destination)
        } label: {
          Text(parentName.isEmpty ? destinationName : "\(parentName)/\(destinationName)")
        }
        .help(destination.deletingLastPathComponent().path)
        .runtimeAccessibilityIdentifier("library.export-meeting-diagnostics.recent-\(index)")
      }
      if !model.recentDiagnosticsDestinations.isEmpty {
        Divider()
      }
      Button("选择其他文件夹…") {
        chooseDiagnosticsDestination(for: item)
      }
      .runtimeAccessibilityIdentifier("library.export-meeting-diagnostics.chooser")
    } label: {
      Text("导出本场诊断包")
    }
    .disabled(model.isExporting)
    .help(model.isExporting ? (model.exportProgressText ?? "正在导出") : "导出本场会议的脱敏诊断信息")
    .runtimeAccessibilityIdentifier("library.export-meeting-diagnostics")
  }

  private func chooseDiagnosticsDestination(for item: MeetingLibraryItem) {
    let panel = NSOpenPanel()
    panel.title = "选择本场诊断包导出位置"
    panel.prompt = "导出"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    model.exportMeetingDiagnostics(for: item, to: destination)
  }

  var normalizedTranscriptSearchQuery: String {
    transcriptSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func showTranscriptSearch() {
    isTranscriptSearchPresented = true
    Task { @MainActor in
      await Task.yield()
      isTranscriptSearchFocused = true
    }
  }

  func closeTranscriptSearch() {
    isTranscriptSearchFocused = false
    isTranscriptSearchPresented = false
    transcriptSearchQuery = ""
  }

  func exclusionStateLabel(rangeCount: Int, speakerCount: Int) -> String {
    var parts: [String] = []
    if rangeCount > 0 {
      parts.append("排除 \(rangeCount) 条记录")
    }
    if speakerCount > 0 {
      parts.append("排除 \(speakerCount) 组发言")
    }
    return "排除态：\(parts.joined(separator: " · "))（灰显保留）"
  }

  private func transcriptChapters(for item: MeetingLibraryItem, room: CGFloat) -> [SummaryTopic] {
    guard model.tab == .transcript, !showsSpeakerNaming,
      room >= Tokens.V1.Size.meetingTocWidth, model.hasContent(for: item, tab: .transcript)
    else { return [] }
    let topics = model.selectedHistoryTopics
    return topics.contains { ChapterNavigation.startSeconds(for: $0) != nil } ? topics : []
  }

  // 旧 Markdown 留痕每次解析会生成新的话题 ID，直接使用所点章节的时间。
  func selectPostMeetingChapter(_ topic: SummaryTopic, item: MeetingLibraryItem, revision: Int) {
    guard model.isCurrentTranscriptUIContext(for: item, revision: revision),
      !model.isTranscriptBatchSelecting, let seconds = ChapterNavigation.startSeconds(for: topic)
    else { return }
    isShowingChapterDirectory = false
    closeTranscriptSearch()
    model.jumpToTranscript(seconds)
  }

  func tabScrollBinding(for tab: MeetingDetailTab) -> Binding<CGFloat> {
    Binding(
      get: { CGFloat(retainedTabScrollOffsets[tab] ?? 0) },
      set: { retainedTabScrollOffsets[tab] = Double($0) }
    )
  }

  func scheduleReturnTrailDismissal(_ trail: LibraryReturnTrail?) {
    returnTrailTask?.cancel()
    guard trail != nil else { return }
    returnTrailTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(LibraryReturnTrail.displayDuration))
      guard !Task.isCancelled else { return }
      model.returnTrail = nil
    }
  }

  func followReturnTrail() {
    guard let source = model.returnTrail?.sourceTab else { return }
    model.returnTrail = nil
    model.tab = source
  }

  private func handleLibraryExitCommand() {
    if model.isTranscriptBatchSelecting {
      model.cancelTranscriptBatch()
    } else if isTranscriptSearchPresented {
      closeTranscriptSearch()
    } else if model.transcriptSelection != nil {
      model.clearTranscriptSelection()
    } else if model.speakerHighlight != nil {
      model.clearSpeakerHighlight()
    } else {
      focusedPane = .list
    }
  }
}

extension MeetingLibraryView {
  /// 右栏按页签分派。每一页的右栏只放**你在这一页会用到的东西**:
  ///
  /// - 这场会：清单随正文阅读，右栏只接手已打开的处理表单。
  /// - 完整转写：有空间时并排展示章节，核对发言人时原位替换。
  /// - 会中记录:补充记录——左边是机器记的,右边是你写的,并排对着看。
  ///
  /// owner 2026-09-20 走查:「右侧栏不会跟着转到转写这里…这个体验又不一致」。
  @ViewBuilder
  func detailRail(_ item: MeetingLibraryItem, chapters: [SummaryTopic], room: CGFloat) -> some View {
    // 英文版、中文历史版本与生成中草稿只读所选正文:待办候选属于最新中文成功稿,不跟着挂在旁边。
    if let todoPage, model.canProcessActions(item), let detail = model.artifactCache[item.id] {
      let source = ActionNameSource(detail)
      MeetingCandidateRailSwitch(page: todoPage, meetingID: item.meetingID) {
        MeetingCandidateEditorRail(
          model: todoPage, transcriptFingerprint: source.candidateFingerprint,
          references: source.references, onJump: model.jumpToTranscript)
      } normal: {
        normalDetailRail(item, chapters: chapters, room: room)
      }
    } else {
      normalDetailRail(item, chapters: chapters, room: room)
    }
  }

  /// 加入后的回执贴着右栏左沿；这一页没有右栏时贴窗口边。
  var candidateReceiptInset: CGFloat {
    if model.tab == .onePage || (model.tab == .transcript && !showsSpeakerNaming) { return 0 }
    return Tokens.V1.Size.meetingRailWidth
  }

  @ViewBuilder
  func normalDetailRail(_ item: MeetingLibraryItem, chapters: [SummaryTopic], room: CGFloat) -> some View {
    switch model.tab {
    case .transcript:
      // 认名开着时正文保持原宽、可读可滚,一边扫正文一边填名
      // (owner 2026-09-20:「我认名一定是在下面看」)。
      if showsSpeakerNaming {
        speakerNamingRail(item)
      } else if !chapters.isEmpty {
        let revision = model.transcriptContextRevision
        TranscriptChapterRail(
          topics: chapters, width: min(room, Tokens.V1.Size.meetingRailWidth),
          isSelecting: model.isTranscriptBatchSelecting
        ) { topic in
          selectPostMeetingChapter(topic, item: item, revision: revision)
        }
        .id(item.id)
      }
    case .inMeeting:
      inMeetingNotesRail(item)
    default:
      EmptyView()
    }
  }

  func actionOutputs(_ item: MeetingLibraryItem) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      exportStatusLine
      HStack(spacing: Tokens.V1.Space.xs) {
        Button {
          requestActionsOutput(item)
        } label: {
          Label("复制行动清单…", systemImage: "doc.on.doc")
            .labelStyle(.titleAndIcon)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.v1Quiet)
        .disabled(model.actionItemsCopyText(for: item) == nil)
        .runtimeAccessibilityIdentifier("library.copy-actions")
        .help(model.actionItemsCopyDisabledHelp(for: item) ?? "复制这场会议的结构化行动清单")
        exportMeetingPackageMenu(item, showsIndicator: true)
          .menuStyle(.button)
          .menuIndicator(.hidden)
          .buttonStyle(.v1Outline)
          .fixedSize()
      }
    }
    .padding(.vertical, Tokens.V1.Space.sm)
  }
}


extension MeetingLibraryView {
  func syncCandidates(_ item: MeetingLibraryItem) {
    guard let todoPage, model.selectedID == item.id else { return }
    // 读失败和确实没有纪要分开报：前者让候选停写，后者才是无稿（票 04 R2）。函数体归 04，调用点归 02。
    todoPage.reconcileOpenedMeeting(
      meetingID: item.meetingID,
      title: item.title,
      startedAt: item.startedAt,
      client: item.client,
      project: item.project,
      directoryHint: item.paths.directory.path,
      minutes: MeetingMinutesRead.read(item.paths.minutesStructured),
      transcriptFingerprint: model.artifactCache[item.id].map(ActionNameSource.init)?.candidateFingerprint,
      completedActionItems: item.completedActionItems
    )
  }
}

extension MeetingLibraryView {
  /// 认名面板占右栏的位置:有自己的滚动区,顶上带标题与关闭。
  @ViewBuilder
  func speakerNamingRail(_ item: MeetingLibraryItem) -> some View {
    VStack(alignment: .leading, spacing: .zero) {
      ScrollViewReader { proxy in
        ScrollView { speakerNamingPanel(item) }
          .scrollBounceBehavior(.basedOnSize)
          .onChange(of: model.speakerReviewFocusRequest) { _, _ in
            if let label = model.speakerReviewLabel { proxy.scrollTo(label, anchor: .center) }
          }
          .onAppear {
            if let label = model.speakerReviewLabel { proxy.scrollTo(label, anchor: .center) }
          }
      }
    }
    .frame(width: Tokens.V1.Size.meetingRailWidth, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Tokens.V1.Color.paper2)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
    }
    .runtimeAccessibilityIdentifier("meeting.naming-rail")
  }
}

/// 一次复制或导出预览:冻结的内容、确认后要做的导出(复制时为空),以及来源是否还有效。
struct RecapOutputRequest: Identifiable {
  let output: MeetingRecapOutput
  var isActions = false
  var onExport: () -> Void = {}
  var isCurrent: () -> Bool = { true }
  var verifySource: @MainActor () async -> Bool = { true }
  var cancel: () -> Void = {}
  var id: UUID { output.id }
}

/// 「这场会」的阅读记忆:只属于一场;按语言、实际版本与正文块分开记位置和展开态。
@MainActor @Observable
final class MeetingPageMemory {
  enum Block { case recap, actionPreview, quickDraft, document }
  struct Key: Hashable {
    let directory: String
    let edition: MinutesEdition
    let block: Block
  }

  private var meetingID: String?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var offsets: [Key: CGFloat] = [:]
  private var expanded: [Key: Set<String>] = [:]

  func select(_ id: String?) {
    guard id != meetingID else { return }
    meetingID = id
    generation &+= 1
    offsets.removeAll()
    expanded.removeAll()
  }

  func offset(for key: Key?) -> Binding<CGFloat>? {
    guard let key else { return nil }
    let owner = generation
    return Binding(
      get: { self.offsets[key] ?? 0 },
      set: { if self.generation == owner && self.meetingID == key.directory { self.offsets[key] = $0 } })
  }

  func expansion(for key: Key?) -> Binding<Set<String>> {
    guard let key else { return .constant([]) }
    let owner = generation
    return Binding(
      get: { self.expanded[key] ?? [] },
      set: { if self.generation == owner && self.meetingID == key.directory { self.expanded[key] = $0 } })
  }
}

/// 选目录面板。默认弹系统 `NSOpenPanel`;验证程序在这里换成返回给定目录或取消的替身。
struct ExportDirectoryChooser: Sendable {
  let choose: @MainActor @Sendable (_ preselected: URL?) -> URL?

  static let system = ExportDirectoryChooser { preselected in
    let panel = NSOpenPanel()
    panel.title = "选择会议包导出位置"
    panel.prompt = "导出"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.directoryURL = preselected
    guard panel.runModal() == .OK else { return nil }
    return panel.url
  }
}

private struct ExportDirectoryChooserKey: EnvironmentKey {
  static let defaultValue = ExportDirectoryChooser.system
}

extension EnvironmentValues {
  var exportDirectoryChooser: ExportDirectoryChooser {
    get { self[ExportDirectoryChooserKey.self] }
    set { self[ExportDirectoryChooserKey.self] = newValue }
  }
}

/// 导出会议包:先由用户在面板里选定(可预选最近目录),选定才导出,取消什么都不写。
enum MeetingPackageExportFlow {
  @MainActor
  static func run(
    item: MeetingLibraryItem, preselecting directory: URL?, chooser: ExportDirectoryChooser,
    model: MeetingLibraryModel
  ) {
    guard let destination = chooser.choose(directory) else { return }
    model.exportMeetingPackage(for: item, to: destination)
  }
}

/// 协调者保留终态。只有在本页观察到完成的那一次才显示成功提示。
private struct MinutesPageFeedback: View {
  let stage: PostMeetingStage
  let onRetry: () -> Void
  @State private var showsSuccess = false

  private var visibleStage: PostMeetingStage {
    if case .finished = stage, !showsSuccess { return .none }
    return stage
  }

  var body: some View {
    MinutesGenerationStatusBanner(stage: visibleStage, onRetry: onRetry)
      .onChange(of: stage) { _, current in
        if case .finished = current { showsSuccess = true } else { showsSuccess = false }
      }
      .task(id: stage) {
        guard case .finished = stage else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        showsSuccess = false
      }
  }
}

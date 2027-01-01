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
      CandidateFormReader(page: todoPage, meetingID: selected.meetingID) { hasOpenForm in
        // 只读取父视口，列宽从它一次算好往下传；正文排版后的宽度不回写。
        GeometryReader { viewport in
          let parts = detailParts(selected, hasOpenForm: hasOpenForm)
          let columns = detailColumns(
            selected, parts: parts, width: viewport.size.width, hasOpenForm: hasOpenForm)
          HStack(alignment: .top, spacing: .zero) {
            if columns.contentsWidth > 0 {
              MeetingContentsPanel(contents: parts.contents, focus: meetingPageMemory.contents) {
                meetingPageMemory.contentsCollapsed = true
              }
            }
            detailColumn(selected, parts: uncoveringRail(parts, columns: columns), columns: columns)
              .overlay {
                if model.tab == .inMeeting, let saved = currentSavedNotes(selected) {
                  MeetingNoteReceipts(deletion: saved.deletion, notice: model.exportNotice)
                    .id(ObjectIdentifier(saved))
                } else {
                  MeetingExportReceipt(notice: model.exportNotice)
                }
              }
            if columns.railWidth > 0 { detailRail(selected, parts: parts, columns: columns) }
          }
          .focusedSceneValue(\.meetingQuestion, questionAction(selected, columns: columns))
          // 同一场的时码只有一种写法，三栏一样。
          .environment(
            \.meetingClockUsesHours, (selected.endedAt.map(selected.recordedDuration(until:)) ?? 0) >= 3_600)
          .meetingCandidateReceipt(
            page: model.canProcessActions(selected) ? todoPage : nil, meetingID: selected.meetingID,
            trailingInset: columns.railWidth, editorWidth: columns.railWidth, onShowTodos: { onShowTodos?() })
        }
        .onChange(of: selected.id) { _, _ in questionController = nil }
        .onChange(of: questionsEnabled) { _, enabled in
          if !enabled { questionController = nil }
        }
        .onChange(of: selected.id, initial: true) { _, _ in syncCandidates(selected) }
        .onChange(of: model.artifactLoadRevision) { _, _ in syncCandidates(selected) }
        // 开始处理时右边一律是处理面；之后在完整转写点「发言人」才换成核对栏。
        .onChange(of: isProcessingCandidates(selected)) { _, isProcessing in
          // 后台重读时正文一时读不到，处理面读完就回来，不算退出。
          guard isProcessing || model.hasLoadedArtifacts(for: selected) else { return }
          // 点过的按钮跟着换掉了，把键盘焦点收回来，Esc 才退得出处理。
          focusedPane = .detail
          guard isProcessing else {
            // 处理时的提示看过了，不带到平时的清单里；写入停用的原因要留着。
            if todoPage?.candidateWritable == true { todoPage?.candidateActionError = nil }
            return
          }
          meetingPageMemory.tabsShowingOwnRail = []
        }
        .onChange(of: hasOpenForm) { _, isOpen in
          if !isOpen { focusedPane = .detail }
        }
      }
      // 「原话」的回听只挂这一次：换会、离开详情页、同场改排除都停（03）。
      .originalQuotePlayback(model: model, item: selected)
      .focusable(true)
      .focused($focusedPane, equals: .detail)
      .focusEffectDisabled()
      .onExitCommand {
        handleLibraryExitCommand()
      }
      // 页底是 `color-paper`(窗口内容区);`raised` 只给控件和弹层,深色下整页不再亮一档(ui-polish E-08)。
      .surfaceBackground(Tokens.V1.Color.paper)
      .background { sourceJumpMarker }
    } else {
      VStack(alignment: .leading, spacing: .zero) {
        // 和页头的会名同一条中线：空态自己会撑满、贴顶，先收成一行高再放进这一带。
        V1EmptyState(title: model.isReloading ? "正在读取会议…" : "未能读取这场会议")
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("library.empty-detail.title")
          .padding(.leading, Tokens.V1.Size.pagePad)
          .frame(height: topHeight)
          .overlay(alignment: .leading) { backButtonInMargin }
          .frame(maxWidth: .infinity, alignment: .leading)
          .background { WindowDragArea() }
        notices(at: .meeting(nil)).leadingReadingColumn()
      }
      .runtimeAccessibilityIdentifier("library.empty-detail-content")
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .surfaceBackground(Tokens.V1.Color.paper)
      .background { sourceJumpMarker }
    }
  }

  /// 眼前这一签的正文、目录、右栏。
  func questionAction(_ item: MeetingLibraryItem, columns: MeetingDetailColumns) -> MeetingQuestionAction {
    let enabled = questionsEnabled && item.hasAuthoritativeTranscript && qaServices?.settings != nil
      && columns.mode != .form && !isProcessingCandidates(item)
    return MeetingQuestionAction(enabled: enabled) {
      guard enabled else { return }
      let controller = FinishedMeetingQARegistry.shared.controller(
        paths: item.paths, meetingID: item.meetingID, store: model.meetingStore)
      questionController = controller
      controller.requestFocus()
    }
  }

  func asking(_ item: MeetingLibraryItem) -> Bool {
    questionsEnabled && questionController?.finishedMeetingID == item.meetingID
      && questionController?.meetingDirectory == item.paths.directory.standardizedFileURL
      && !isProcessingCandidates(item)
  }

  private func detailParts(_ item: MeetingLibraryItem, hasOpenForm: Bool) -> MeetingDetailParts {
    var parts = switch model.tab {
    case .transcript: transcriptParts(item)
    case .inMeeting: inMeetingParts(item)
    case .onePage, .minutes: recapParts(item)
    }
    guard asking(item), !hasOpenForm, let controller = questionController,
      let settings = qaServices?.settings else { return parts }
    parts.isBare = false
    parts.rail = MeetingDetailRail(
      title: "问答", isRequested: true, staysStandard: true, showsEntry: false,
      panel: { width in AnyView(questionPanel(item, controller: controller, settings: settings, width: width)) })
    return parts
  }

  private func questionPanel(
    _ item: MeetingLibraryItem, controller: MeetingQAController, settings: ProviderSettingsStore, width: CGFloat
  ) -> some View {
    let duration = item.endedAt.map(item.recordedDuration(until:)) ?? 0
    let host = MeetingQAHost(
      settings: settings, meetingDirectory: item.paths.directory, meetingID: item.meetingID,
      notesController: notesController, meetingElapsed: { duration },
      onOpenMeeting: { directory in
        if let previous = model.meetings.first(where: { $0.paths.directory == directory }) {
          openMeetingFromSource(previous)
        }
      })
    return V1DetailPanel(
      title: "问答", width: width, onCollapse: { questionController = nil },
      collapseIdentifier: "meeting.qa.collapse"
    ) {
      EmptyView()
    } content: {
      MeetingQAPaneView(
        controller: controller,
        snapshot: {
          MeetingQASnapshot(segments: [], topics: [], meetingDirectory: item.paths.directory, meetingElapsed: duration)
        }, host: host, onJumpToTranscript: model.jumpToTranscript,
        onOpenRecords: {
          questionController = nil
          model.tab = .inMeeting
          meetingPageMemory.contents.request = .section("notes")
        }, offer: { _ in })
        .environment(\.liveReferenceNames, model.liveTopicReferences(for: item))
        .environment(\.finishedReferenceNames, finishedReferences(item))
        .task(id: item.id) {
          await controller.restore(duration: duration, pastMeeting: pastMeeting)
          await controller.refreshSetup(settings: settings)
          if savedNotes?.meetingID != item.meetingID { await openSavedNotes(item) }
          controller.useSavedNotes(savedNotes)
        }
    }
  }

  private func detailColumns(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, width: CGFloat, hasOpenForm: Bool
  ) -> MeetingDetailColumns {
    MeetingDetailColumns(
      .init(
        width: width, isLargeText: textScale.percentage >= TextScale.percent130.percentage,
        hasChapters: meetingHasChapters(item), railHasContent: parts.rail != nil,
        railIsRequested: parts.rail?.isRequested ?? false, railStaysStandard: parts.rail?.staysStandard ?? false,
        contentsCollapsed: meetingPageMemory.contentsCollapsed, railCollapsed: meetingPageMemory.railCollapsed,
        mode: hasOpenForm && model.canProcessActions(item)
          ? .form : parts.isBare ? .bare : isProcessingCandidates(item) ? .processing : .reading,
        // 完整转写的「发言人」在分页行，只有会中记录要另给入口。
        railIsCovered: model.tab == .inMeeting && !showsOwnRail(parts), railIsOwn: showsOwnRail(parts)))
  }

  /// 这一场这一版正在处理待办候选。
  func isProcessingCandidates(_ item: MeetingLibraryItem) -> Bool {
    model.canProcessActions(item)
      && meetingPageMemory.processing(for: meetingPageKey(for: item, block: .recap)).wrappedValue
  }

  /// 处理中，这一签右边画的是不是它自己的栏。
  private func showsOwnRail(_ parts: MeetingDetailParts) -> Bool {
    model.tab == .onePage || (parts.rail != nil && meetingPageMemory.tabsShowingOwnRail.contains(model.tab))
  }

  /// 处理面盖着这一签自己的栏时，分页那一行的入口换成让开它。
  private func uncoveringRail(_ parts: MeetingDetailParts, columns: MeetingDetailColumns) -> MeetingDetailParts {
    guard columns.mode == .processing, columns.railWidth > 0, !showsOwnRail(parts) else { return parts }
    var parts = parts
    let memory = meetingPageMemory
    parts.rail?.reveal = { [tab = model.tab] in _ = memory.tabsShowingOwnRail.insert(tab) }
    return parts
  }

  /// 仅标识请求发布；定位验收必须检查正文目标在原生滚动视口内。
  @ViewBuilder
  var sourceJumpMarker: some View {
    if returnTarget == .todos, let seconds = model.transcriptJumpRequest?.seconds {
      Color.clear
        .frame(width: 1, height: 1)
        .accessibilityHidden(true)
        .runtimeAccessibilityIdentifier("todos.source.requested.\(Int(seconds.rounded()))")
    }
  }

  /// 正文列。从上到下是页头和分页、会话级提示、这一签的条件行、回听条、正文，没出现的不占位。
  /// 往下滚时前几样往上收，盖在正文上面；正文自己不挪也不改大小。读取遮罩只覆盖正文，搜索和页头仍可用。
  private func detailColumn(
    _ selected: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns
  ) -> some View {
    let isLoadingArtifacts = model.isArtifactsLoading(for: selected)
    return MeetingDetailFrame(header: meetingPageMemory.header) {
      Tokens.V1.Color.paper.allowsHitTesting(false)
        .meetingDetailPart(.backdrop)
      detailHeader(selected, parts: parts, columns: columns)
      VStack(alignment: .leading, spacing: .zero) {
        pinnedNotices(selected)
        parts.pinnedRows
        MeetingPlaybackHeader(transcript: model.tab == .transcript)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // 条之间的空白也挡住点击，不落到底下的正文上。
      .background(Tokens.V1.Color.paper)
      .meetingDetailPart(.rows)
      parts.body(columns)
        .environment(\.meetingHeaderScroll, meetingPageMemory.header)
        .background {
          // 选段时方向键和空格归转写，没点在它上面就都不接。
          ReadingKeys(
            header: meetingPageMemory.header, isEnabled: !isLoadingArtifacts && !model.isTranscriptBatchSelecting)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        .zIndex(-1)
        .meetingDetailPart(.body)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // 三个页签的章节键会重名。外层先清，新页签随后报自己的当前节。
    .onChange(of: model.tab) { _, _ in meetingPageMemory.contents.leaveTab() }
    .modifier(
      MinutesSuccessWindow(
        moment: .init(meeting: selected.id, stage: model.minutesGenerationStage(for: selected)), tab: model.tab,
        memory: meetingPageMemory))
  }

  /// 分页下面、不随正文滚的提示，三个页签都在：正在进行的录制，和刚点的动作（导出、定位原话）。
  private func pinnedNotices(_ item: MeetingLibraryItem) -> some View {
    NoticeInset(top: Tokens.V1.Space.xs) {
      VStack(alignment: .leading, spacing: .zero) {
        notices(at: .meeting(item.meetingID))
        NoticeStack {
          exportStatusNotice
          if let failure = model.sourceJumpFailure {
            NoticeShell(level: .warn, systemImage: "exclamationmark.triangle", text: failure) {
              Button("重新定位", action: model.retrySourceJump)
                .buttonStyle(.v1Outline)
                .runtimeAccessibilityIdentifier("todos.source.retry")
            }
            .runtimeAccessibilityIdentifier("todos.source.failure")
          }
          // 另外两签读不到时正文是空的，原因和重新扫描要在这里给。
          if model.tab != .onePage { readFailureNotice(item) }
        }
      }
    }
    .leadingReadingColumn()
  }

  /// 完整转写正文顶部的提示：转写和纪要的进度、失败，和「这场会」是同一份。
  func taskNotices(_ item: MeetingLibraryItem) -> some View {
    NoticeInset(top: Tokens.V1.Space.md) {
      NoticeStack {
        if model.transcriptBodySaysNoWords(item) {
          // 正文已经写了这一句，只留动作受阻的原因。
          if let block = model.transcriptionBlock(for: item) { TranscriptionBlockedNotice(block: block) }
        } else {
          processingNotices(item)
        }
        minutesGenerationBanner(item)
      }
    }
  }

  /// 「这场会」正文顶部、随正文滚的提示，说的都是这一场。几条同时在就逐条叠放。
  func meetingNotices(_ item: MeetingLibraryItem) -> some View {
    NoticeInset(top: Tokens.V1.Space.md) {
      NoticeStack {
        processingNotices(item)
        recordingNotices(item)
        readFailureNotice(item)
        minutesGenerationBanner(item)
        // 附加产物局部失败:只在 EN 提示 + 重试,不惊动全局状态(D2)。
        let showsEnglishFailure = model.minutesVariant == .english && item.englishMinutesPartialFailure != nil
        if showsEnglishFailure {
          partialEnglishMinutesBanner(item)
        }
        if let freshness = freshnessNotice(for: item) {
          MinutesFreshnessNotice(
            text: freshness.text, probe: freshness.probe, canRegenerate: model.canGenerateMinutes(for: item),
            blockedReason: model.minutesBlockedReason(for: item),
            onRegenerate: { model.requestMinutes(for: item) })
        }
        if !model.isReadingLatestChinese && (!showsEnglishFailure || item.hasEnglishMinutes) {
          selectedVersionNote(item)
        }
      }
    }
  }

  /// 眼前这一版和依据对不上的说明，最多一条。同页阅读和速记要点跟的是一页纸依据的那份。
  func freshnessNotice(for item: MeetingLibraryItem) -> (text: String, probe: String)? {
    let onePager = model.canProcessActions(item)
      || (model.isReadingLatestChinese && model.activeLiveMinutesDraft(for: item) == nil
        && model.isQuickDraftOnePager(item))
    let freshness = model.minutesFreshness(for: item, onePager: onePager)
    let notice = freshness?.notice.map {
      ($0, onePager ? "library.one-pager.freshness"
        : "library.minutes.freshness.\(model.minutesVariant == .english ? "en" : "zh")")
    }
    if freshness != .speakersChanged, let notice { return notice }
    return model.minutesExclusionNotice(for: item, onePager: onePager).map {
      ($0, "library.minutes.exclusions-changed")
    } ?? model.minutesSelfNotice(for: item, onePager: onePager).map {
      ($0, "library.minutes.self-changed")
    } ?? notice
  }

  @ViewBuilder
  private func readFailureNotice(_ item: MeetingLibraryItem) -> some View {
    if model.hasFailedArtifacts(for: item) {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle", text: "未能读取这场会议。"
      ) {
        Button("重新扫描") { model.reload() }.buttonStyle(.v1Outline)
      }
      .runtimeAccessibilityIdentifier("meeting.read-failure")
    }
  }

  /// 读的不是最新中文版时说清楚:这里的行动只读,加入待办要回最新中文版。
  /// 警示级 `NoticeShell`(ui-polish E-05)。没有中文版时没处可去,后半句和按钮都不出。
  private func selectedVersionNote(_ item: MeetingLibraryItem) -> some View {
    NoticeShell(
      level: .warn, systemImage: "exclamationmark.triangle",
      text: "正在看\(model.selectedMinutesVersionLabel)。" + (item.hasChineseMinutes ? "要把行动加入待办，请回最新中文版。" : "")
    ) {
      if item.hasChineseMinutes {
        Button("回到最新中文版") { model.returnToLatestChineseMinutes() }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("meeting.version.latest")
      }
    }
    .runtimeAccessibilityIdentifier("meeting.version.note")
  }

  private func minutesRecoveryAdvice(_ item: MeetingLibraryItem) -> LLMRecoveryAdvice {
    model.minutesFailureAdvice(for: item)
  }

  /// 纪要失败那条上已经有「导出诊断包」，同屏别处不再放一个。
  func minutesFailureExportsDiagnostics(_ item: MeetingLibraryItem) -> Bool {
    guard case .failed = model.minutesGenerationStage(for: item) else { return false }
    return minutesRecoveryAdvice(item).action == .exportDiagnostics
  }

  @ViewBuilder
  private func minutesGenerationBanner(_ item: MeetingLibraryItem) -> some View {
    if case .failed = model.minutesGenerationStage(for: item) {
      LLMRecoveryNotice(
        advice: minutesRecoveryAdvice(item), paths: item.paths, retry: { model.requestMinutes(for: item) },
        retryDisabled: !model.canGenerateMinutes(for: item))
    } else {
      let stage = model.minutesGenerationStage(for: item)
      let isPast = if case .finished = stage { !meetingPageMemory.showsMinutesSuccess } else { false }
      MinutesGenerationStatusBanner(stage: isPast ? .none : stage) { model.requestMinutes(for: item) }
    }
  }

  /// 英文版纪要局部缺失提示条:主产物已成功,只缺这一份;重试不重新计费精转。
  @ViewBuilder
  private func partialEnglishMinutesBanner(_ item: MeetingLibraryItem) -> some View {
    let stage = model.englishMinutesRetryStage(for: item)
    let advice = model.currentEnglishFailureAdvice(for: item)
    if !stage.isRunning, advice != nil || !isEnglishRetrySuccess(stage) {
      LLMRecoveryNotice(
        advice: model.englishFailureAdvice(for: item),
        paths: item.paths,
        retry: model.offersEnglishRetry(for: item)
          ? { model.retryEnglishMinutes(for: item) } : nil,
        retryDisabled: !model.canRetryEnglishMinutes(for: item), retryTitle: "重试英文版",
        returnToChinese: !item.hasEnglishMinutes && item.hasChineseMinutes
          ? { model.returnToLatestChineseMinutes() } : nil)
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
      if !item.hasEnglishMinutes && item.hasChineseMinutes {
        Button("回到最新中文版") { model.returnToLatestChineseMinutes() }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("meeting.version.latest")
      }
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

  /// 复制与导出的进度和失败。成功走右下回执。失败留到换会或下一次复制、导出。
  @ViewBuilder
  private var exportStatusNotice: some View {
    if model.isExporting {
      progressNotice {
        ProgressView()
          .controlSize(.small)
        Text(model.exportProgressText ?? "正在导出…")
        Button("取消") {
          model.cancelExport()
        }
        .buttonStyle(.v1Outline)
        .padding(.leading, Tokens.V1.Space.md - Tokens.V1.Space.xs)
        .runtimeAccessibilityIdentifier("library.export.cancel")
      }
      .runtimeAccessibilityIdentifier("library.export.progress")
    } else if let exportError = model.exportError {
      NoticeShell(level: .warn, systemImage: "exclamationmark.triangle", text: exportError.text) { EmptyView() }
        .runtimeAccessibilityIdentifier("library.export.failure")
    }
  }

  /// 「⋯」里的子菜单。
  func exportMeetingPackageMenu(_ item: MeetingLibraryItem) -> some View {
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
      Text("导出会议包")
    }
    .disabled(!model.canExport(item))
    .help(model.exportDisabledReason(for: item) ?? "含已排除的内容")
    .runtimeAccessibilityIdentifier("library.export-package")
  }

  /// 导出会议包的每一条路(「⋯」、列表行、最近目录、选位置)都先给范围说明,
  /// 预览里「选择位置导出…」再开选目录面板;从最近目录进来时面板预选那个目录。
  /// 面板确认才导出,取消零写入、最近目录不变(票 02 规则表 4)。
  func requestPackageOutput(for item: MeetingLibraryItem, preselecting directory: URL?) {
    recapOutputRequest?.cancel()
    let itemID = item.id
    recapOutputRequest = RecapOutputRequest(
      output: .package(hasImages: item.hasNoteImages),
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

  func meetingPageKey(for item: MeetingLibraryItem, block: MeetingPageMemory.Block) -> MeetingPageMemory.Key? {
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
    .help(model.isExporting ? (model.exportProgressText ?? "正在导出") : "导出本场诊断包")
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
      parts.append("\(rangeCount) 段")
    }
    if speakerCount > 0 {
      parts.append("\(speakerCount) 组发言")
    }
    return "已排除 \(parts.joined(separator: "、"))"
  }

  // 旧 Markdown 留痕每次解析会生成新的话题 ID，直接使用所点章节的时间。
  func selectPostMeetingChapter(_ topic: SummaryTopic, item: MeetingLibraryItem, revision: Int) {
    guard model.isCurrentTranscriptUIContext(for: item, revision: revision),
      !model.isTranscriptBatchSelecting, let seconds = ChapterNavigation.startSeconds(for: topic)
    else { return }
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

  /// Esc 一次只退一层：先表单，再选段，再处理，然后是这一签别的状态，都没有了才回上一层。
  func handleLibraryExitCommand() {
    if let item = model.selectedItem, exitsCandidateForm(item) { return }
    if model.isTranscriptBatchSelecting {
      model.cancelTranscriptBatch()
    } else if model.tab == .transcript, model.transcriptSelection != nil {
      model.clearTranscriptSelection()
    } else if model.tab == .transcript, transcriptRail.navigation.peopleOpen {
      transcriptRail.navigation.peopleOpen = false
    } else if let item = model.selectedItem, model.tab == .transcript, transcriptRail.showsDetails,
      transcriptRail.content == .speakers, !meetingPageMemory.railCollapsed {
      let navigation = transcriptRail.navigation
      if navigation.registration, let escape = navigation.enrollmentEscape {
        escape.send(())
      } else {
        closeSpeakerDetails(item)
      }
    } else if let item = model.selectedItem, exitsProcessing(item) {
      return
    } else if isTranscriptSearchPresented {
      closeTranscriptSearch()
    } else if model.transcriptSelection != nil {
      model.clearTranscriptSelection()
    } else if model.speakerHighlight != nil {
      model.clearSpeakerHighlight()
    } else if showsMeetingPage {
      leaveMeetingPage()
    } else {
      focusedPane = .list
    }
  }
}

extension MeetingLibraryView {
  /// 从会名、昵称框里按 Esc 出来，焦点还给这一页，再按一次才回上一层。等框先失焦、存好再给。
  func focusMeetingPage() {
    DispatchQueue.main.async { focusedPane = .detail }
  }

  private func exitsCandidateForm(_ item: MeetingLibraryItem) -> Bool {
    guard model.canProcessActions(item), let todoPage, todoPage.candidateSurface != .meeting,
      todoPage.candidateContext?.meetingID == item.meetingID
    else { return false }
    todoPage.returnToCandidates()
    return true
  }

  private func exitsProcessing(_ item: MeetingLibraryItem) -> Bool {
    // 别的页签里看不见处理面时，不替用户退。
    guard isProcessingCandidates(item), model.tab == .onePage || meetingPageMemory.actions.railShowsProcessing
    else { return false }
    meetingPageMemory.processing(for: meetingPageKey(for: item, block: .recap)).wrappedValue = false
    return true
  }

  /// 右栏。每一页只放**你在这一页会用到的东西**，内容由页签给；补全表单打开时三个页签都是它，
  /// 关掉后各签的内容回来。
  ///
  /// owner 2026-09-20 走查:「右侧栏不会跟着转到转写这里…这个体验又不一致」。
  @ViewBuilder
  func detailRail(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns
  ) -> some View {
    // 英文版、中文历史版本与生成中草稿只读所选正文:待办候选属于最新中文成功稿,不跟着挂在旁边。
    if columns.mode == .form, let todoPage, let detail = model.artifactCache[item.id] {
      let source = ActionNameSource(detail)
      MeetingCandidateRailSwitch(page: todoPage, meetingID: item.meetingID) {
        MeetingCandidateEditorRail(
          model: todoPage, transcriptFingerprint: source.candidateFingerprint, references: source.references,
          topicTitle: { topicTitle(ofCandidate: $0, in: item) }, width: columns.railWidth)
      } normal: {
        EmptyView()
      }
    } else if columns.railWidth > 0 {
      let rail = columns.mode == .processing && !showsOwnRail(parts) ? processingRail(item) : parts.rail
      rail?.panel(columns.railWidth)
    }
  }

  /// 正文清单标题右边的出口，带字还是只剩图标由标题行定。导出会议包在「⋯」和会议库行右键。
  func actionOutputs(_ item: MeetingLibraryItem) -> some View {
    Button {
      requestActionsOutput(item)
    } label: {
      Label("复制行动清单…", systemImage: "doc.on.doc")
    }
    .buttonStyle(.v1Quiet)
    .disabled(model.actionItemsCopyText(for: item) == nil)
    .runtimeAccessibilityIdentifier("library.copy-actions")
    .help(model.actionItemsCopyDisabledHelp(for: item) ?? "复制这场会议的结构化行动清单")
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
  enum Block { case recap, actionPreview, actionProcessing, quickDraft, document, notes, record }
  struct Key: Hashable {
    let directory: String
    /// 会中记录的右栏不分纪要版本。
    let edition: MinutesEdition?
    let block: Block

    func with(block: Block) -> Key { .init(directory: directory, edition: edition, block: block) }

    static func inMeetingBody(_ meeting: String) -> Key { .init(directory: meeting, edition: nil, block: .record) }
    static func inMeetingRail(_ meeting: String) -> Key { .init(directory: meeting, edition: nil, block: .notes) }
  }

  /// 目录和右栏的收起，三个页签共用。换会、去别的页都留着，重启恢复展开。
  var contentsCollapsed = false
  var railCollapsed = false
  /// 处理待办候选时，完整转写和会中记录的右边默认也是处理面。点开自己那一栏的页签记在这里，
  /// 那一签就换成自己的栏；进入处理时清空。
  var tabsShowingOwnRail: Set<MeetingDetailTab> = []
  let contents = MeetingContentsFocus()
  let actions = RecapActionFocus()
  /// 页头收起了多少，三个页签共用。换会回到展开。
  let header = MeetingHeaderScroll()
  /// 要打开完整转写的发言人核对，那一栏接到就设回去。首页点「去认名」时会议页还没挂上，所以放在这里。
  var opensSpeakerReview = false
  /// 纪要刚写完的那几秒。
  var showsMinutesSuccess = false
  /// 每次读完正文只算一次：要把留痕和纪要各解析一遍，不能跟着每次重绘走。
  @ObservationIgnored private var chapters: (key: String, value: Bool)?

  private var meetingID: String?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var offsets: [Key: CGFloat] = [:]
  @ObservationIgnored private var transcriptPlace: TranscriptReadingPlace?
  /// 只有输入框随页面卸载时才暂存。查找返回时取回原页的这一份。
  @ObservationIgnored var speakerDrafts: [UUID: (target: MeetingLibraryModel.PendingSpeakerOverride, text: String)] = [:]
  private var expanded: [Key: Set<String>] = [:]

  func select(_ id: String?) {
    guard id != meetingID else { return }
    meetingID = id
    generation &+= 1
    offsets.removeAll()
    expanded.removeAll()
    transcriptPlace = nil
    tabsShowingOwnRail = []
    actions.clear()
    header.reset()
  }

  func hasChapters(key: String, _ compute: () -> Bool) -> Bool {
    if let chapters, chapters.key == key { return chapters.value }
    let value = compute()
    chapters = (key, value)
    return value
  }

  func offset(for key: Key?) -> Binding<CGFloat>? {
    guard let key else { return nil }
    let owner = generation
    return Binding(
      get: { self.offsets[key] ?? 0 },
      set: { if self.generation == owner && self.meetingID == key.directory { self.offsets[key] = $0 } })
  }

  func transcriptPlace(in meeting: String) -> Binding<TranscriptReadingPlace?> {
    let owner = generation
    return Binding(
      get: { self.transcriptPlace },
      set: { if self.generation == owner && self.meetingID == meeting { self.transcriptPlace = $0 } })
  }

  /// 「处理待办候选」开着没有。和展开态一样按场、语言和版本记，三个页签看的是同一个。
  func processing(for key: Key?) -> Binding<Bool> {
    let expanded = expansion(for: key?.with(block: .recap))
    return Binding(
      get: { expanded.wrappedValue.contains(RecapActionList.processingKey) },
      set: { isOn in
        if isOn {
          expanded.wrappedValue.insert(RecapActionList.processingKey)
        } else {
          expanded.wrappedValue.remove(RecapActionList.processingKey)
        }
      })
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

/// 协调者保留终态。只有在本页观察到完成的那一次才显示成功提示，停 5 秒，换会、换页签就收。
/// 刚写完时正文会整个换成新的一版，所以挂在正文列上，不挂在随正文滚的提示里。
private struct MinutesSuccessWindow: ViewModifier {
  struct Moment: Equatable {
    let meeting: String
    let stage: PostMeetingStage
  }

  let moment: Moment
  let tab: MeetingDetailTab
  let memory: MeetingPageMemory

  func body(content: Content) -> some View {
    content
      .onChange(of: moment) { old, new in
        if case .finished = new.stage { memory.showsMinutesSuccess = old.meeting == new.meeting } else {
          memory.showsMinutesSuccess = false
        }
      }
      .onChange(of: tab) { _, _ in memory.showsMinutesSuccess = false }
      .onDisappear { memory.showsMinutesSuccess = false }
      .task(id: moment) {
        guard case .finished = moment.stage else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        memory.showsMinutesSuccess = false
      }
  }
}

/// 只在「表单开着没有」「这场会有没有候选」变了时重算三栏。填表时每敲一个字待办页都会发布，
/// 不能带着整页正文重排。
private struct CandidateFormReader<Content: View>: View {
  private struct State: Equatable {
    var isOpen = false
    /// 只剩「其他候选」的会，候选读好才有右栏。
    var hasCandidates = false
  }

  let page: TodoPageModel?
  let meetingID: UUID
  @ViewBuilder let content: (Bool) -> Content
  @SwiftUI.State private var state: State

  init(page: TodoPageModel?, meetingID: UUID, @ViewBuilder content: @escaping (Bool) -> Content) {
    self.page = page
    self.meetingID = meetingID
    self.content = content
    _state = .init(
      initialValue: page.map {
        Self.state(
          $0.candidateSurface, $0.candidateContext, $0.candidateRows, $0.legacyHits, meetingID: meetingID)
      } ?? State())
  }

  var body: some View {
    if let page {
      content(state.isOpen)
        .onReceive(
          page.$candidateSurface.combineLatest(page.$candidateContext, page.$candidateRows, page.$legacyHits)
            .map { [meetingID] in Self.state($0, $1, $2, $3, meetingID: meetingID) }
        ) { if state != $0 { state = $0 } }
    } else {
      content(false)
    }
  }

  private static func state(
    _ surface: MeetingCandidateSurface, _ context: MeetingCandidateContext?, _ rows: [TodoCandidateRow],
    _ legacy: [TodoLegacyHit], meetingID: UUID
  ) -> State {
    guard context?.meetingID == meetingID else { return State() }
    return State(isOpen: surface != .meeting, hasCandidates: !rows.isEmpty || !legacy.isEmpty)
  }
}

/// 提示条和上面那条线之间的距离；一条都没有时不占位。
private struct NoticeInset: Layout {
  let top: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else {
      return .zero
    }
    return CGSize(width: proposal.width ?? size.width, height: size.height > 0 ? size.height + top : 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY + (bounds.height > 0 ? top : 0)),
      proposal: ProposedViewSize(width: bounds.width, height: nil))
  }
}

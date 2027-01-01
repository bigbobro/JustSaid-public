import AppKit
import JustSaidCore
import SwiftUI

extension MeetingReturn {
  var actionTitle: String {
    switch self {
    case .home: "返回首页"
    case .library: "返回会议库"
    case .dictionary: "返回名册"
    case .cockpit: "返回会中"
    case .todos: "返回我的待办"
    case .localFind: "返回查找结果"
    case .previousMeeting: "返回上一场会"
    }
  }

  fileprivate var buttonIdentifier: String {
    switch self {
    case .home: "meeting.back-to-home"
    case .library: "meeting.back-to-library"
    case .dictionary: "meeting.back-to-dictionary"
    case .cockpit: "meeting.back-to-cockpit"
    case .todos: "meeting.back-to-todos"
    case .localFind: "meeting.back-to-find"
    case .previousMeeting: "meeting.back-to-previous"
    }
  }
}

extension MeetingLibraryView {
  /// 点不了时说为什么。
  private func copyHelp(_ item: MeetingLibraryItem) -> String {
    if model.tab == .transcript { return "复制完整转写" }
    let document = model.document(for: item, tab: model.tab)
    if document.body != nil { return "复制当前页全文" }
    return model.tab == .minutes && document.emptyHint.isEmpty ? "英文版纪要未生成" : document.emptyHint
  }

  /// 只留一枚箭头。原来是「‹ 会议库」文字按钮,和会名抢同一行,而图标轨上「会议库」
  /// 本来就亮着——你在哪已经说过一遍了(owner 2026-09-20「感觉跟整个 app 不自然」)。
  /// 见 docs/design-system/README.md「往里走一层」。上一层是哪一页写在提示里。
  var meetingBackButton: some View {
    let target = previousStop == nil ? returnTarget : .previousMeeting
    return Button(action: leaveMeetingPage) {
      Image(systemName: "chevron.left")
    }
    .buttonStyle(.v1Icon)
    .help("\(target.actionTitle) ⌘[")
    .accessibilityLabel(target.actionTitle)
    .keyboardShortcut("[", modifiers: .command)
    .runtimeAccessibilityIdentifier(target.buttonIdentifier, probeLabel: target.actionTitle)
  }

  /// 返回箭头占会名左侧页边距，位置由首行和吸顶布局决定。
  var backButtonInMargin: some View {
    meetingBackButton.frame(width: Tokens.V1.Size.pagePad, height: Tokens.V1.Size.barHeight)
  }

  /// 页头只有一份，放在三个页签的滚动容器外面：返回、会名、信息行、分页，切页签时位置都不变。
  /// 控件之间的空白能拖动窗口。往下滚时怎么收见 `MeetingHeaderScroll`，各块的位置见 `MeetingDetailFrame`。
  @ViewBuilder
  func detailHeader(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns
  ) -> some View {
    let header = meetingPageMemory.header
    let isEditingTitle = focusedMeetingTitleID != nil
    WindowDragArea().meetingDetailPart(.dragArea)
    // 返回查找会重新挂载原会。先由用户在右栏完成或取消，避免换会清空补全草稿。
    // meetingHasChapters 在资料未读完时暂按有目录布局。临时列不能作为落点。
    let resolved = model.hasLoadedArtifacts(for: item) && !isEditingTitle
    backButtonInMargin
      .anchorPreference(key: LaunchAnchors.self, value: .bounds) {
        resolved ? [.backButton(item.meetingID): $0, .resolved: $0] : [.backButton(item.meetingID): $0]
      }
      .disabled(columns.mode == .form && returnTarget == .localFind && previousStop == nil)
      .meetingDetailPart(.back)
    MeetingHeaderTitle(
      id: item.id, title: item.title, isNarrow: columns.bodyWidth < MeetingHeaderMetrics.narrowBody,
      focus: $focusedMeetingTitleID, onExit: focusMeetingPage, onCommit: { model.rename(item, to: $0) }
    )
    .disabledWhenCollapsed(header, unless: isEditingTitle)
    .meetingDetailPart(.title)
    headerNextStep(item, columns: columns)
    headerActions(item, parts: parts, columns: columns).meetingDetailPart(.actions)
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      meetingMetadata(item)
      if let titleError = model.titleError {
        Text(titleError)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
      }
    }
    .disabledWhenCollapsed(header, unless: isEditingTitle)
    .meetingDetailPart(.details)
    tabBar(item, parts: parts, columns: columns)
  }

  /// 转写正在处理、处理失败、待恢复、被卡住。
  @ViewBuilder
  func processingNotices(_ item: MeetingLibraryItem) -> some View {
    if let local = model.localOfflineProgress(for: item) {
      localOfflineProgressRow(item, local)
    } else if model.postMeetingStage(for: item).isRunning {
      progressNotice {
        ProgressView().controlSize(.small)
        Text(model.transcriptionStatusLabel(for: item))
      }
    } else if item.status == .processing || item.status == .recording {
      // 盘上是处理中或录制中、协调者还没接上实时阶段(如散会后的短暂空档):主按钮不画,
      // 这一行说出当前状态，页头不会一行都没有(ui-polish T5 评审)。
      progressNotice {
        if item.status == .processing {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "record.circle").foregroundStyle(Tokens.V1.Color.ink3)
        }
        Text(item.status == .processing ? "转写中" : "录制中")
      }
    }
    if let notice = model.localOfflineNotice(for: item) {
      // I14、I15:已经发生的事，只说一句;下一步是右上角的「本机转写」，这一行不再放按钮。
      NoticeShell(
        level: .hint, systemImage: "info.circle", text: notice,
        detail: model.localOfflineFailureDetail(for: item)
      ) { EmptyView() }
        .runtimeAccessibilityIdentifier("meeting.offline-transcription.notice")
    } else if let advice = model.postMeetingFailureAdvice(for: item) {
      postMeetingFailureNotice(item, advice: advice)
    } else if let recovery = model.pendingRecoveryNotice(for: item) {
      // B-12:待恢复时说发生了什么;下一步就是顶栏主按钮，这一行不放按钮。
      NoticeShell(level: .hint, systemImage: "info.circle", text: recovery) { EmptyView() }
        .runtimeAccessibilityIdentifier("meeting.pending-recovery.notice")
    }
    if let block = model.transcriptionBlock(for: item) {
      TranscriptionBlockedNotice(block: block)
    }
  }

  /// 清理云端录音、会中出过的问题：不挡着继续处理，只排在「这场会」。
  @ViewBuilder
  func recordingNotices(_ item: MeetingLibraryItem) -> some View {
    if model.isCleaningRemoteAudio(for: item) {
      remoteAudioCleanupInProgressNotice()
    } else if let notice = item.remoteAudioCleanupNotice {
      remoteAudioCleanupNotice(item, notice: notice)
    }
    let failures = foldsSummaryHistory(item)
      ? item.inMeetingFailures.filter { $0.kind != .liveSummary } : item.inMeetingFailures
    if !failures.isEmpty || !item.captureGapSummary.recovered.isEmpty {
      inMeetingFailureNotice(item, failures: failures)
    }
    if let note = item.sourceGoneNote {
      sourceGoneNotice(note)
    }
  }

  /// 信息行：时间、时长、来源、客户、项目，处理中接「转写 › 纪要」。放不下时成组换行，短状态词不拆字。
  private func meetingMetadata(_ item: MeetingLibraryItem) -> some View {
    let facts = Text(
      [
        ChineseDateText.dayAndTime(item.startedAt), item.compactDurationLabel,
        item.isImportedRecording ? "导入录音" : "本机录制",
      ].joined(separator: " · ")
    )
    .fixedSize()
    .allowsHitTesting(false)
    let directory = todoPage?.tagDirectory ?? model.tagDirectory
    let tags = HStack(spacing: Tokens.V1.Space.s2xs) {
      metadataChip(
        EditableTagChip(
          kind: .client,
          value: item.client, directory: directory,
          onCommit: { model.selectTag(.client, value: $0, of: item, directory: directory) }
        ))
      metadataDot
      metadataChip(
        EditableTagChip(
          kind: .project,
          value: item.project, client: item.client ?? "", directory: directory,
          onCommit: { model.selectTag(.project, value: $0, of: item, directory: directory) }
        ))
    }
    // 「会中记录」没有进度和失败的提示条，在这里看还差哪步。
    let showsSteps =
      showsTaskNotices
      ? model.shouldShowPipelineStrip(for: item)
      : { $0.transcription != .completed || $0.minutes != .completed }(model.pipelineState(for: item))
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          facts
          metadataDot
          tags
          if showsSteps {
            metadataDot
            pipelineStrip(item).fixedSize()
          }
        }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            facts
            if showsSteps {
              metadataDot
              pipelineStrip(item).fixedSize()
            }
          }
          tags
        }
      }
      if let tagError = model.tagError {
        Text(tagError.text)
          .foregroundStyle(Tokens.V1.Color.warn)
          .runtimeAccessibilityIdentifier("library.detail.tag.error")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
    .id(item.id)
    .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.facts: $0] }
    .runtimeAccessibilityIdentifier("library.metadata-row")
  }

  private var metadataDot: some View {
    Text("·").accessibilityHidden(true).allowsHitTesting(false)
  }

  /// 标签自带的内边距让给点击区和悬停底，字和同一行的其他字等距；行高也不被它撑开。
  private func metadataChip(_ chip: EditableTagChip) -> some View {
    chip
      .padding(.horizontal, -Tokens.V1.Space.sm)
      .frame(height: Tokens.V1.Text.meta.lineHeight)
  }

  /// 导入录音的本机转写进度一行(I10–I12):排队、等开会结束不转圈;「取消」跟在字后面。
  private func localOfflineProgressRow(_ item: MeetingLibraryItem, _ progress: LocalOfflineProgress) -> some View {
    progressNotice {
      if case .running = progress {
        ProgressView().controlSize(.small)
      } else {
        Image(systemName: "clock").foregroundStyle(Tokens.V1.Color.ink3)
      }
      Text(model.localOfflineProgressText(progress))
        .runtimeAccessibilityIdentifier("meeting.offline-transcription.progress")
      Button("取消") { model.cancelLocalOffline(for: item) }
        .buttonStyle(.v1Outline)
        .padding(.leading, Tokens.V1.Space.md - Tokens.V1.Space.xs)
        .runtimeAccessibilityIdentifier("meeting.offline-transcription.cancel")
    }
  }

  /// 进度条:和中性提示条同一个形状(`paper-2` 底、`radius-md`、和正文列同宽),
  /// 只是前面是转圈或时钟而不是图标;按钮跟在字后面，不推到行尾(ui-polish B-10)。
  func progressNotice<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      content()
    }
    .environment(\.v1ControlHeight, Tokens.V1.Size.controlSm)
    .font(Tokens.V1.Text.body.font)
    .foregroundStyle(Tokens.V1.Color.ink)
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.noticeMinHeight, alignment: .leading)
    .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .runtimeAccessibilityIdentifier("meeting.processing")
  }

  func meetingActionDialogs<Content: View>(_ content: Content) -> some View {
    content
    .modifier(TranscriptionConfirmationDialog(model: model, detailed: true))
    .modifier(MinutesConfirmationDialog(model: model, onGoNaming: goNaming))
  }

  /// 会名那一行的右端只放对这场会做的事：下一步、「复制本版纪要」、「⋯」。打开看的东西在分页那一行。
  /// 会名或吸顶后的分页行放不下时，「复制本版纪要」先让。给多宽见 `MeetingDetailLayout`。
  private func headerActions(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      headerActionRow(item, parts: parts, columns: columns, isCompact: false)
      headerActionRow(item, parts: parts, columns: columns, isCompact: true)
    }
  }

  private func headerActionRow(
    _ item: MeetingLibraryItem, parts: MeetingDetailParts, columns: MeetingDetailColumns, isCompact: Bool
  ) -> some View {
    let copyTitle = model.selectedMinutesOutput(for: item)?.title
    let copiesFromMenu = isCompact && model.tab != .onePage
    return HStack(spacing: Tokens.V1.Space.xs) {
      if let copyTitle, !copiesFromMenu {
        copyMinutesButton(item, title: copyTitle, iconOnly: isCompact)
      }
      moreMenu(item, copyTitle: copiesFromMenu ? copyTitle : nil) {
        MeetingToolsOverflow(header: meetingPageMemory.header) { fit in
          overflowTools(item, parts: parts, columns: columns, fit: fit)
        }
      }
    }
    .fixedSize()
    .font(Tokens.V1.Text.label.font)
  }

  /// 复制的是眼前这一版:切到英文或历史版本时复制的就是那一版(05 出口先给预览)。
  /// 还没有正式纪要时复制的是会中速记，`title` 跟着内容走。
  private func copyMinutesButton(_ item: MeetingLibraryItem, title: String, iconOnly: Bool) -> some View {
    Button { requestSelectedMinutesOutput(item) } label: {
      if iconOnly { Image(systemName: "doc.on.doc") } else { Text(title) }
    }
    .buttonStyle(.v1Outline)
    .accessibilityLabel(title + "…")
    .help(title + "…")
    .runtimeAccessibilityIdentifier("meeting.copy-minutes", probeLabel: "enabled")
  }

  /// 转写和纪要的进度、失败在这两签的正文顶部；没有纪要的会打开就落在完整转写。
  private var showsTaskNotices: Bool { model.tab == .onePage || model.tab == .transcript }

  /// 条内已经能直接做的那一步，页头不再放同一颗；这一签没有那条时照旧给。
  private func noticeOffersMinutes(_ item: MeetingLibraryItem) -> Bool {
    if model.tab == .onePage, freshnessNotice(for: item) != nil { return true }
    guard showsTaskNotices else { return false }
    if case .failed = model.minutesGenerationStage(for: item) {
      return model.minutesFailureAdvice(for: item).action == .retry
    }
    return failureNoticeAdvice(item).map { retriesMinutesOnly(item, advice: $0) } ?? false
  }

  private func noticeOffersTranscription(_ item: MeetingLibraryItem) -> Bool {
    guard showsTaskNotices, let advice = failureNoticeAdvice(item), !advice.mixedMeetings else { return false }
    return !retriesMinutesOnly(item, advice: advice)
  }

  /// 转写失败条此刻画不画，画的是哪一条。
  private func failureNoticeAdvice(_ item: MeetingLibraryItem) -> PostMeetingFailureAdvice? {
    model.localOfflineNotice(for: item) == nil ? model.postMeetingFailureAdvice(for: item) : nil
  }

  func hasRoomForNextStep(_ columns: MeetingDetailColumns) -> Bool {
    let yields = columns.mode == .form || columns.mode == .processing
    return !yields || columns.bodyWidth >= MeetingHeaderMetrics.narrowBody
  }

  func showsTranscriptionAction(_ item: MeetingLibraryItem, columns: MeetingDetailColumns) -> Bool {
    hasRoomForNextStep(columns) && !noticeOffersTranscription(item) && nextStep(item).transcription != nil
  }

  /// 下一步单独摆在「复制本版纪要」左边：分页停在顶上时点不了就不画，它来去都不挪右边那两样。
  @ViewBuilder
  private func headerNextStep(_ item: MeetingLibraryItem, columns: MeetingDetailColumns) -> some View {
    // 右边在填表或处理时，那里有自己的主按钮：这一颗降成描边；正文列再窄就不出。
    let yields = columns.mode == .form || columns.mode == .processing
    // 选段条的「不进纪要」是主按钮，这时也降成描边。
    let isSelecting =
      model.tab == .transcript && (model.isTranscriptBatchSelecting || model.transcriptSelection != nil)
    if hasRoomForNextStep(columns) {
      headerNextStep(item, style: yields || isSelecting ? .v1Outline : .v1Primary)
        .fixedSize()
        .font(Tokens.V1.Text.label.font)
        .meetingHeaderNextStep(meetingPageMemory.header, isIdle: !canTakeNextStep(item))
        .meetingDetailPart(.nextStep)
    }
  }

  private func canTakeNextStep(_ item: MeetingLibraryItem) -> Bool {
    nextStep(item).transcription.map { model.canStart($0, for: item) } ?? model.canGenerateMinutes(for: item)
  }

  /// 下一步主按钮：先转写，再按 `nextAction` 给纪要。
  @ViewBuilder
  private func headerNextStep(_ item: MeetingLibraryItem, style: V1ButtonStyle) -> some View {
    let next = nextStep(item)
    if let primary = next.transcription {
      if !noticeOffersTranscription(item) {
        transcriptionButton(primary, for: item, style: style)
      }
    } else if next.offersMinutes, !noticeOffersMinutes(item) {
      Button(item.minutesActionTitle) {
        model.requestMinutes(for: item)
      }
      .buttonStyle(style)
      .disabled(!model.canGenerateMinutes(for: item))
      .help(model.minutesBlockedReason(for: item) ?? "")
      .runtimeAccessibilityIdentifier("library.generate-minutes")
    }
  }

  private func nextStep(
    _ item: MeetingLibraryItem
  ) -> (transcription: TranscriptionActionOption?, offersMinutes: Bool) {
    let busy = model.isTranscriptionBusy(for: item)
    let primary = busy ? nil : model.transcriptionActions(for: item).primary
    let minutes = busy || primary != nil ? .none : model.pipelineState(for: item).nextAction
    return (primary, minutes == .generateMinutes || minutes == .regenerateMinutes)
  }

  /// 受阻时在菜单里保留原因和处理入口。`copyTitle`：放不下时「复制本版纪要」或「复制会中速记」收进来。
  /// `tools`：分页那一行没画出来的。
  private func moreMenu(
    _ item: MeetingLibraryItem, copyTitle: String?, @ViewBuilder tools: () -> some View
  ) -> some View {
    let tools = tools()
    let state = model.pipelineState(for: item)
    let cleaningRemoteAudio = model.isCleaningRemoteAudio(for: item)
    let next = nextStep(item)
    let offersMinutes = !next.offersMinutes && (state.hasFormalMinutes || model.canGenerateMinutes(for: item))
    let menu = model.transcriptionActions(for: item).menu.filter {
      $0.action != next.transcription?.action || !model.canStart($0, for: item)
    }
    return Menu {
      tools
      minutesEditionItems(item)
      // 转写动作全部来自单场投影(票 07),与首页、会议库状态浮层同一份。
      ForEach(menu, id: \.action) { option in
        Button(menuTitle(option, cleaningRemoteAudio: cleaningRemoteAudio)) {
          model.request(option, for: item)
        }
        .disabled(!model.canStart(option, for: item))
        .help(cleaningRemoteAudio ? "正在清理云端临时录音，完成后即可重新精转" : option.block?.text ?? "")
        .runtimeAccessibilityIdentifier("library.transcription-menu.\(option.probeKey)")
        if let exit = option.block?.exit {
          transcriptionExitButton(exit)
        }
      }
      if offersMinutes {
        Button(item.minutesActionTitle + "…") {
          model.requestMinutes(for: item)
        }
        .disabled(!model.canGenerateMinutes(for: item) || model.minutesGenerationStage(for: item).isRunning)
      }
      if !menu.isEmpty || offersMinutes { Divider() }
      if let copyTitle {
        Button(copyTitle + "…") { requestSelectedMinutesOutput(item) }
          .runtimeAccessibilityIdentifier("meeting.copy-minutes.overflow")
      }
      if model.tab != .onePage {
        Button(model.tab == .transcript ? "复制整理后全文" : "复制当前页全文") {
          guard let text = model.textForCopy(for: item, tab: model.tab) else { return }
          NSPasteboard.general.clearContents()
          if NSPasteboard.general.setString(text, forType: .string) {
            model.reportCopySuccess(model.tab == .transcript ? "已复制整理后全文" : "已复制当前页全文")
          }
        }
        .disabled(model.document(for: item, tab: model.tab).body == nil)
        .help(copyHelp(item))
        .runtimeAccessibilityIdentifier("library.copy-transcript")
      }
      Button("复制行动清单…") { requestActionsOutput(item) }
        .disabled(model.actionItemsCopyText(for: item) == nil)
        .runtimeAccessibilityIdentifier("library.copy-actions.overflow")
      exportMeetingPackageMenu(item)
      RevealInFinderButton(folder: item.paths.directory)
      Divider()
      exportMeetingDiagnosticsMenu(item)
      Button("处理信息…") { processingInfoMeeting = item }
        .runtimeAccessibilityIdentifier("library.processing-info.open")
    } label: { Image(systemName: "ellipsis").imageScale(.large) }
    .menuStyle(.button)
    .buttonStyle(.v1Icon)
    .help("更多会议操作")
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("更多会议操作")
    .runtimeAccessibilityIdentifier("library.more")
    .popover(item: $processingInfoMeeting) { meeting in
      MeetingProcessingInfoView(
        item: meeting,
        requestIDSuffix: model.postMeetingTasks.liveMinutesDraft(for: meeting.paths.directory) == nil
          ? model.livePostMeetingRequestIDSuffix(for: meeting) : nil)
    }
  }

  /// 「⋯」最上面：语言、版本、内部核对。出现条件照旧，只有一版时不出。
  @ViewBuilder
  private func minutesEditionItems(_ item: MeetingLibraryItem) -> some View {
    if model.hasEnglishMinutes(for: item) {
      Picker("切换纪要语言，中文版或英文版", selection: $model.minutesVariant) {
        ForEach(MinutesVariant.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      Divider()
    }
    if model.minutesVariant == .chinese,
      model.minutesRevisions.count > 1 || model.isSelectedRevisionMissing
    {
      Toggle(
        "最新版", isOn: Binding(get: { model.minutesRevisionID == nil }, set: { _ in model.minutesRevisionID = nil }))
      Menu("历史版本") {
        Picker("纪要版本", selection: $model.minutesRevisionID) {
          ForEach(model.minutesRevisions.reversed()) { revision in
            Text(revision.label).tag(revision.id as String?)
          }
          // 选中的那一版读不到了:照旧留着它的 ID 和标签,不悄悄换成别的版。
          if model.isSelectedRevisionMissing, let id = model.minutesRevisionID {
            Text(model.selectedMinutesVersionLabel).tag(id as String?)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      .runtimeAccessibilityIdentifier("library.minutes-revision-picker")
      Divider()
    }
    // #94(2026-09-11 owner 拍板「藏」):默认不渲染核对入口,代码与 check.json
    // 读写原样保留;内部开关 `justsaid.verifyWorkbenchEnabled` 置真即恢复改前行为。
    if model.offersCheckWorkbench(for: item) {
      Toggle("核对", isOn: $model.showsCheckWorkbench)
        .help(
          "把待核数字、决定与待办列成核对队列，与转写原话并排逐条判定；"
            + "判定只写 check.json，纪要与转写产物一个字节不动"
        )
        .runtimeAccessibilityIdentifier("library.minutes.check-toggle")
      Divider()
    }
  }

  private func menuTitle(_ option: TranscriptionActionOption, cleaningRemoteAudio: Bool) -> String {
    if cleaningRemoteAudio, option.action.isCloud {
      return "\(option.action.primaryTitle)（正在清理云端临时录音）"
    }
    guard let block = option.block else { return option.menuTitle }
    return "\(option.action.primaryTitle)（\(block.text)）"
  }

  @ViewBuilder
  func transcriptionExitButton(_ exit: TranscriptionActionBlock.Exit) -> some View {
    switch exit {
    case .openSettings:
      Button("去设置") { openStorageSettings?() }
        .disabled(openStorageSettings == nil)
    case .recheck:
      Button("重新检查") { recheckCloudTranscription?() }
        .disabled(recheckCloudTranscription == nil)
    }
  }

  private func transcriptionButton(
    _ primary: TranscriptionActionOption, for item: MeetingLibraryItem, style: V1ButtonStyle
  ) -> some View {
    Button(primary.action.primaryTitle) { model.request(primary, for: item) }
      .buttonStyle(style)
      .disabled(!model.canStart(primary, for: item))
      .help(
        model.isCleaningRemoteAudio(for: item)
          ? "正在清理云端临时录音，完成后即可重新精转" : primary.block?.text ?? ""
      )
      .runtimeAccessibilityIdentifier("library.transcription-primary.\(primary.probeKey)")
  }

  func pipelineStrip(_ item: MeetingLibraryItem) -> some View {
    let pipeline = model.pipelineState(for: item)
    return HStack(spacing: Tokens.V1.Space.xs) {
      if let block = model.transcriptionBlock(for: item) {
        Text(block.text)
      } else if pipeline.cannotTranscribe && pipeline.transcription == .notStarted {
        Text("没有录音")
      } else if pipeline.transcription == .notStarted && pipeline.minutes == .notStarted {
        Text("转写和纪要未开始")
      } else {
        pipelineStep(
          label: "转写",
          key: "transcription",
          progress: pipeline.transcription,
          help: model.transcriptionStatusLabel(for: item)
        )
        pipelineChevron
        pipelineStep(
          label: "纪要",
          key: "minutes",
          progress: pipeline.minutes,
          help: nil
        )
      }
      // 完整性那一格 2026-12-09 去掉(capture-source-exit 票 04 第二轮):带只说精转和纪要。
    }
    .accessibilityElement(children: .contain)
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
    .runtimeAccessibilityIdentifier("library.detail.pipeline")
  }

  private var pipelineChevron: some View {
    Image(systemName: "chevron.right")
      .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
      .foregroundStyle(Tokens.V1.Color.ink4)
      .accessibilityHidden(true)
  }

  /// 未开始写明状态，其他阶段沿用勾、环、感叹号。
  private func pipelineStep(
    label: String,
    key: String,
    progress: MeetingArtifactProgress,
    help: String?
  ) -> some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      if progress != .notStarted {
        Image(systemName: pipelineGlyph(progress).systemImage)
          .accessibilityHidden(true)
      }
      Text(progress == .notStarted ? "\(label)未开始" : label)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(label):\(pipelineStateLabel(progress))")
    .help(help ?? "\(label)·\(pipelineStateLabel(progress))")
    .runtimeAccessibilityIdentifier("library.detail.pipeline.\(key)-\(progress.rawValue)")
  }

  private func pipelineGlyph(_ progress: MeetingArtifactProgress) -> StatusGlyph.State {
    switch progress {
    case .completed: return .done
    case .inProgress: return .running
    case .failed: return .attention
    case .notStarted: return .none
    }
  }

  private func pipelineStateLabel(_ progress: MeetingArtifactProgress) -> String {
    switch progress {
    case .completed: return "完成"
    case .inProgress: return "进行中"
    case .failed: return "失败"
    case .notStarted: return "未开始"
    }
  }

  /// 旧成功稿不能遮住当前失败。其他诊断和录音中断仍留在原位。
  func foldsSummaryHistory(_ item: MeetingLibraryItem) -> Bool {
    guard item.inMeetingFailures.contains(where: { $0.kind == .liveSummary }),
      item.status == .completed, item.hasChineseMinutes, !item.hasPartialArtifact,
      !model.hasFailedArtifacts(for: item), !model.hasTranscriptionHeaderRow(for: item)
    else { return false }
    let pipeline = model.pipelineState(for: item)
    return pipeline.transcription == .completed && pipeline.minutes == .completed
  }

  private func inMeetingFailureNotice(
    _ item: MeetingLibraryItem, failures: [InMeetingFailureRecord]
  ) -> some View {
    let parts = failures.map(\.historyDescription) + item.captureGapSummary.recoveredNotes
    return NoticeShell(
      level: .hint, systemImage: "clock.arrow.circlepath",
      text: "会中出过问题：" + parts.joined(separator: "；")
    ) {
      if !minutesFailureExportsDiagnostics(item) {
        exportMeetingDiagnosticsMenu(item)
          .menuStyle(.button)
          .buttonStyle(.v1Outline)
          .menuIndicator(.hidden)
          .fixedSize()
          .runtimeAccessibilityIdentifier("library.in-meeting-failures.export")
      }
    }
    .runtimeAccessibilityIdentifier("library.in-meeting-failures")
  }

  /// 按 App 录制时被录的 App 中途退出、之后录的是全部系统声音(capture-source-exit 已批 W2):
  /// 中性一行,和「会中出过问题」同样式但单独一行,没有按钮。转写里可能出现别的声音,这一句能解释。
  func sourceGoneNotice(_ note: String) -> some View {
    NoticeShell(level: .hint, systemImage: "speaker.wave.2", text: note) { EmptyView() }
      .runtimeAccessibilityIdentifier("library.source-gone")
  }

  /// 云端临时录音正在清理中（票 03 第 4 项）：明确说明「重新精转」为什么暂不可用。
  func remoteAudioCleanupInProgressNotice() -> some View {
    NoticeShell(
      level: .hint,
      systemImage: "icloud",
      text: "正在清理云端临时录音，完成前暂不能重新精转。"
    ) { EmptyView() }
    .runtimeAccessibilityIdentifier("library.remote-cleanup.cleaning")
  }

  /// 云端临时录音还没删掉(#257,2026-12-03;票 03 补齐可用性一致与「知道了」出口):
  /// 中性一行,删完自己消失。先判当前存储是否可读再定按钮名与动作,不再用「现在重试」打开设置;
  /// 右端附安静按钮「知道了」,点后持久化收起本场提示且保留账本。见设计系统 README「提示」。
  func remoteAudioCleanupNotice(
    _ item: MeetingLibraryItem, notice: RemoteAudioCleanupNotice
  ) -> some View {
    let storageAvailable = model.postMeetingTasks.hasRemoteCleanupResolver
      && transcriptionSettings.cleanupStorageAvailable == true
    let action = notice.action(storageAvailable: storageAvailable)
    let pending = notice.reason == .willRetry && transcriptionSettings.cleanupStorageAvailable == nil
    let text = pending ? notice.text : notice.text(storageAvailable: storageAvailable)
    let actionTitle = notice.actionTitle(storageAvailable: storageAvailable)
    let probeKey: String
    if pending {
      probeKey = "credentials-unconfirmed"
    } else if notice.reason == .willRetry && !storageAvailable {
      probeKey = "storage-unavailable"
    } else {
      probeKey = notice.reason.probeKey
    }
    return NoticeShell(
      level: .hint, systemImage: "icloud", text: text,
      detail: pending && !transcriptionSettings.checkingStorageCredentials ? "读不到密钥" : nil
    ) {
      switch action {
      case .retryNow:
        Button(actionTitle) {
          _ = model.retryRemoteAudioCleanup(for: item)
        }
        .buttonStyle(.v1Outline)
        .disabled(!model.canRetryRemoteAudioCleanup(for: item))
        .runtimeAccessibilityIdentifier("library.remote-cleanup.retry")
      case .openSettings where pending:
        if transcriptionSettings.checkingStorageCredentials {
          ProgressView().controlSize(.small)
        } else {
          Button("重新检查") { recheckCloudTranscription?() }
            .buttonStyle(.v1Outline)
            .disabled(recheckCloudTranscription == nil)
            .runtimeAccessibilityIdentifier("library.remote-cleanup.recheck")
        }
      case .openSettings:
        Button(actionTitle) { openStorageSettings?() }
          .buttonStyle(.v1Outline)
          .disabled(openStorageSettings == nil)
          .runtimeAccessibilityIdentifier("library.remote-cleanup.settings")
      }
      Button("知道了") {
        model.dismissRemoteAudioCleanupNotice(for: item)
      }
      .buttonStyle(.v1Quiet)
      .runtimeAccessibilityIdentifier("library.remote-cleanup.dismiss")
    }
    .runtimeAccessibilityIdentifier("library.remote-cleanup.\(probeKey)")
  }

  /// 本轮已发布后补纪要时设置失效，不能把转写菜单里的按全长计费动作当作重试。
  private func retriesMinutesOnly(_ item: MeetingLibraryItem, advice: PostMeetingFailureAdvice) -> Bool {
    advice.settingsChanged && item.hasPublishedCurrentCloudRun
  }

  /// 会后处理失败(B2,2026-10-08):一行写原因,描边「重新精转…」,安静「处理建议」展开
  /// 几步处理办法与原始失败文字(带 logid,可选中复制)。见设计系统 README「提示」。
  /// 走 `NoticeShell`(ui-polish E-05);云端精转失败而原转写仍可用时降为中性级(B-11)。
  func postMeetingFailureNotice(
    _ item: MeetingLibraryItem, advice: PostMeetingFailureAdvice
  ) -> some View {
    let expanded = expandedFailureAdviceID == item.id
    let actions = model.transcriptionActions(for: item)
    let needsMinutes = retriesMinutesOnly(item, advice: advice)
    // M27:云端升级失败而原转写仍可用,不说「转写失败」,也不用警示级。
    let usable = model.isCloudUpgradeFailureWithUsableTranscript(item)
    let level: NoticeLevel = usable ? .hint : .warn
    return VStack(alignment: .leading, spacing: .zero) {
      NoticeShell(
        level: level, systemImage: usable ? "info.circle" : "exclamationmark.triangle",
        text: advice.speaksForItself ? advice.message
          : usable ? "云端精转失败，原转写仍可用。" : "会后处理未完成 · \(advice.message)"
      ) {
        HStack(spacing: Tokens.V1.Space.xs) {
          if advice.mixedMeetings {
            RevealInFinderButton(folder: item.paths.directory).buttonStyle(.v1Outline)
              .runtimeAccessibilityIdentifier("meeting.failure.reveal")
          } else if needsMinutes {
            Button(item.minutesActionTitle) {
              model.requestMinutes(for: item)
            }
            .buttonStyle(.v1Outline)
            .disabled(!model.canGenerateMinutes(for: item))
            .fixedSize()
            .runtimeAccessibilityIdentifier("meeting.failure.minutes")
          } else if let retry = actions.primary ?? actions.menu.first {
            Button(retry.needsBillingConfirmation ? retry.action.menuTitle : retry.action.primaryTitle) {
              model.request(retry, for: item)
            }
            .buttonStyle(.v1Outline)
            .disabled(!model.canStart(retry, for: item))
            .runtimeAccessibilityIdentifier("meeting.failure.retry")
          }
          if !advice.mixedMeetings && !advice.compositionFailed {
            Button(expanded ? "收起建议" : "处理建议") {
              expandedFailureAdviceID = expanded ? nil : item.id
            }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("meeting.failure.advice")
          }
        }
        .fixedSize()
      }
      .runtimeAccessibilityIdentifier(usable ? "meeting.failure.cloud-upgrade-usable" : "meeting.failure.text")
      if expanded && !advice.compositionFailed {
        // 展开的办法写在同一块底色里,不另起一条。
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          ForEach(advice.steps, id: \.self) {
            Text($0).fixedSize(horizontal: false, vertical: true)
          }
          if advice.cause != nil {
            Text("原始信息：\(advice.reason)")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .padding(.leading, NoticeMetrics.textInset)
        .padding(.trailing, NoticeMetrics.padding)
        .padding(.bottom, Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("meeting.failure.advice.steps")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(level.background, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .runtimeAccessibilityIdentifier("library.failure-reason")
  }
}

/// 会议页「⋯」、混了两场会的提示共用。
struct RevealInFinderButton: View {
  let folder: URL

  var body: some View {
    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
  }
}

/// 页头里的会名：26 号，两行放不下用 22 号；正文列很窄时 18 号、最多三行。
/// 不编辑时只占字那么宽，字和右端按钮之间的空白留给拖窗口。
private struct MeetingHeaderTitle: View {
  let id: String
  let title: String
  let isNarrow: Bool
  let focus: FocusState<String?>.Binding
  let onExit: () -> Void
  let onCommit: (String) -> String
  @State private var width: CGFloat = 0

  /// 悬停铅笔和输入框自己的内边距。
  private static let slack = Tokens.V1.Size.railIcon + Tokens.V1.Space.xs

  var body: some View {
    let style = textStyle
    EditableMeetingTitle(
      id: id, title: title, focus: focus, textStyle: style, maxLines: isNarrow ? 3 : 2, onExit: onExit,
      onCommit: onCommit
    )
    .id(id)
    .help(title)
    .frame(maxWidth: focus.wrappedValue == id ? .infinity : textSize(style, width: .infinity).width + Self.slack)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Text.hero.lineHeight, alignment: .leading)
    // 这一列的宽只跟窗口和右端按钮走，不跟字号走，量它不会来回重排。
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }

  private var textStyle: Tokens.V1.TextStyle {
    if isNarrow { return Tokens.V1.Text.title }
    let hero = Tokens.V1.Text.hero
    guard width > Self.slack else { return hero }
    let oneLine = textSize(hero, width: .infinity).height
    let wrapped = textSize(hero, width: width - Self.slack).height
    return wrapped > oneLine * 2.5 ? Tokens.V1.Text.chapter : hero
  }

  private func textSize(_ style: Tokens.V1.TextStyle, width: CGFloat) -> CGSize {
    let size = (title as NSString).boundingRect(
      with: CGSize(width: width, height: .infinity), options: [.usesLineFragmentOrigin],
      attributes: [.font: NSFont.systemFont(ofSize: style.size, weight: .semibold)]
    ).size
    return CGSize(width: size.width.rounded(.up), height: size.height)
  }
}

/// 模型事实只从这场会的用量快照读取，不以当前设置补齐历史空值。
public struct MeetingProcessingInfoView: View {
  private let item: MeetingLibraryItem
  private let requestIDSuffix: String?

  public init(item: MeetingLibraryItem, requestIDSuffix: String? = nil) {
    self.item = item
    self.requestIDSuffix = requestIDSuffix
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text("处理信息").font(Tokens.V1.Text.heading.font)
      Text(item.title)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
      // 会中速记(Pro 模式 PR-10):只读本场散会时写下的记录,之后改开关、重新精转都不变。
      modelRow("会中速记", value: item.liveTranscriberDisplayName, id: "library.live-asr-model")
      if let requestIDSuffix {
        modelRow("云端精转", value: "火山 · 任务 …\(requestIDSuffix)", id: "library.live-request-id")
      }
      modelRow("转写", value: item.transcriptModelDisplayName, id: "library.asr-model")
      modelRow("纪要", value: item.minutesLLMModelName, id: "library.minutes-model")
    }
    .padding(Tokens.V1.Space.lg)
    .frame(
      idealWidth: Tokens.V1.Size.sideWidth, maxWidth: Tokens.V1.Size.sideWidth,
      alignment: .leading
    )
    .foregroundStyle(Tokens.V1.Color.ink)
    .background(Tokens.V1.Color.raised)
    .runtimeAccessibilityIdentifier("library.processing-info")
  }

  private func modelRow(_ title: String, value: String?, id: String) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text(title).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
      if let value {
        Text(value)
          .font(Tokens.V1.Text.body.font)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier(id)
      } else {
        Text("暂无用量记录")
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .runtimeAccessibilityIdentifier(id + ".empty")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension RemoteAudioCleanupNotice.Reason {
  /// 验证探针按原因区分三种说法。
  fileprivate var probeKey: String {
    switch self {
    case .willRetry: return "will-retry"
    case .credentials: return "credentials"
    case .previousStorage: return "previous-storage"
    }
  }
}

private struct OpenStorageSettingsKey: EnvironmentKey {
  static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
  /// 会议页「去设置」:打开「设置 › 模型与服务」,对象存储在那一页。主窗注入。
  public var openStorageSettings: (@MainActor @Sendable () -> Void)? {
    get { self[OpenStorageSettingsKey.self] }
    set { self[OpenStorageSettingsKey.self] = newValue }
  }
}

extension InMeetingFailureRecord {
  var historyDescription: String {
    "\(title) ×\(count)" + (causeText.map { "（\($0)）" } ?? "")
  }
}

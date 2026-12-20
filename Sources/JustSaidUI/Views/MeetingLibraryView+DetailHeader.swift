import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 只留一枚箭头。原来是「‹ 会议库」文字按钮,和会名抢同一行,而图标轨上「会议库」
  /// 本来就亮着——你在哪已经说过一遍了(owner 2026-09-20「感觉跟整个 app 不自然」)。
  /// 见 docs/design-system/README.md「往里走一层」。从待办进入时同样只留箭头,
  /// 上一层是谁写在提示里(2026-09-27 去掉「‹ 我的待办」这个例外)。
  var meetingBackButton: some View {
    Group {
      if returnsToTodos {
        Button {
          onReturnToTodos?()
        } label: {
          Image(systemName: "chevron.left")
        }
        .buttonStyle(.v1Icon)
        .help("返回我的待办 ⌘[")
        .accessibilityLabel("返回我的待办")
        .keyboardShortcut("[", modifiers: .command)
        .runtimeAccessibilityIdentifier("meeting.back-to-todos")
      } else {
        Button(action: returnToMeetingLibrary) {
          Image(systemName: "chevron.left")
        }
        .buttonStyle(.v1Icon)
        .help("返回会议库 ⌘[")
        .accessibilityLabel("返回会议库")
        .keyboardShortcut("[", modifiers: .command)
        .runtimeAccessibilityIdentifier("meeting.back-to-library")
      }
    }
  }

  func detailToolbar(_ item: MeetingLibraryItem, inlineChapters: Bool) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Tokens.V1.Space.xs) {
        meetingBackButton
        tabBar(item, inlineChapters: inlineChapters)
        headerNextActions(item)
      }
      VStack(spacing: .zero) {
        HStack {
          meetingBackButton
          Spacer(minLength: .zero)
          headerNextActions(item)
        }
        .frame(minHeight: Tokens.V1.Size.barHeight)
        tabBar(item, inlineChapters: inlineChapters)
      }
    }
    .reservingRailToggle()
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(minHeight: Tokens.V1.Size.barHeight)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  func detailHeader(_ item: MeetingLibraryItem) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      EditableMeetingTitle(
        id: item.id, title: item.title, focus: $focusedMeetingTitleID,
        onCommit: { model.rename(item, to: $0) }
      )
      .id(item.id)
      .help(item.title)
      meetingMetadata(item)
      if let local = model.localOfflineProgress(for: item) {
        localOfflineProgressRow(item, local)
      } else if model.postMeetingStage(for: item).isRunning {
        headerProgressRow {
          ProgressView().controlSize(.small)
          Text(model.transcriptionStatusLabel(for: item))
          if let requestIDSuffix = model.livePostMeetingRequestIDSuffix(for: item) {
            Text("任务 …\(requestIDSuffix)")
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .textSelection(.enabled)
              .padding(.leading, Tokens.V1.Space.md - Tokens.V1.Space.xs)
              .runtimeAccessibilityIdentifier("library.live-request-id")
          }
        }
      } else if item.status == .processing || item.status == .recording {
        // 盘上是处理中或录制中、协调者还没接上实时阶段(如散会后的短暂空档):主按钮不画,
        // 这一行说出当前状态，页头不会一行都没有(ui-polish T5 评审)。
        headerProgressRow {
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
      if let titleError = model.titleError {
        Text(titleError)
          .font(.system(size: Tokens.V1.Text.meta.size))
          .foregroundStyle(Tokens.V1.Color.warn)
      }
    }
  }

  /// 日期、时长和来源保持一组。长标签移到下一行，转写和纪要状态不拆字。
  private func meetingMetadata(_ item: MeetingLibraryItem) -> some View {
    let facts = HStack(spacing: Tokens.V1.Space.xs) {
      Text(ChineseDateText.dayAndTime(item.startedAt))
      Text("·").accessibilityHidden(true)
      Text(item.compactDurationLabel)
      Text("·").accessibilityHidden(true)
      Text(item.isImportedRecording ? "导入录音" : "本机录制")
    }
    .fixedSize()
    let tags = HStack(spacing: Tokens.V1.Space.s2xs) {
      let directory = todoPage?.tagDirectory ?? model.tagDirectory
      EditableTagChip(
        kind: .client,
        value: item.client, directory: directory,
        onCommit: { model.selectTag(.client, value: $0, of: item, directory: directory) }
      )
      EditableTagChip(
        kind: .project,
        value: item.project, client: item.client ?? "", directory: directory,
        onCommit: { model.selectTag(.project, value: $0, of: item, directory: directory) }
      )
    }
    let showsSteps = model.shouldShowPipelineStrip(for: item)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Tokens.V1.Space.xs) {
          facts
          if showsSteps {
            Divider().frame(height: Tokens.V1.Space.md)
            pipelineStrip(item).fixedSize()
          }
          Spacer(minLength: .zero)
          tags.fixedSize()
        }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          facts
          HStack(spacing: Tokens.V1.Space.xs) {
            if showsSteps { pipelineStrip(item).fixedSize() }
            tags
          }
        }
      }
      if let tagError = model.tagError {
        Text(tagError)
          .foregroundStyle(Tokens.V1.Color.warn)
          .runtimeAccessibilityIdentifier("library.detail.tag.error")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
    .id(item.id)
    .runtimeAccessibilityIdentifier("library.metadata-row")
  }

  /// 导入录音的本机转写进度一行(I10–I12):排队、等开会结束不转圈;「取消」跟在字后面。
  private func localOfflineProgressRow(_ item: MeetingLibraryItem, _ progress: LocalOfflineProgress) -> some View {
    headerProgressRow {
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

  /// 页头的进度行:和中性提示条同一个形状(`paper-2` 底、`radius-md`、整条最宽 `notice-max-w`),
  /// 只是前面是转圈或时钟而不是图标;按钮和任务号跟在字后面，不推到行尾(ui-polish B-10)。
  private func headerProgressRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      content()
    }
    .font(Tokens.V1.Text.body.font)
    .foregroundStyle(Tokens.V1.Color.ink)
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(minHeight: Tokens.V1.Size.control + Tokens.V1.Space.xs, alignment: .leading)
    .frame(maxWidth: Tokens.V1.Size.noticeMaxWidth, alignment: .leading)
    .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("meeting.processing")
  }

  func meetingActionDialogs<Content: View>(_ content: Content) -> some View {
    content
    .modifier(TranscriptionConfirmationDialog(model: model, detailed: true))
    .confirmationDialog(
      "为「\(model.pendingMinutesGeneration?.title ?? "")」生成纪要",
      isPresented: Binding(
        get: { model.pendingMinutesGeneration != nil },
        set: { if !$0 { model.pendingMinutesGeneration = nil } }
      ),
      titleVisibility: .visible,
      presenting: model.pendingMinutesGeneration
    ) { target in
      Button(MinutesGenerationScope.chineseOnly.actionTitle(usesChatGPTPlan: minutesUsesChatGPTPlan)) {
        startMinutesGeneration(for: target, scope: .chineseOnly)
      }
      .disabled(!model.canGenerateMinutes(for: target))
      Button(MinutesGenerationScope.bilingual.actionTitle(usesChatGPTPlan: minutesUsesChatGPTPlan)) {
        startMinutesGeneration(for: target, scope: .bilingual)
      }
      .disabled(!model.canGenerateMinutes(for: target))
      Button("取消", role: .cancel) {}
    } message: { _ in
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        Text("一种语言一次模型调用。只按盘上的转写生成，不重新精转、不按录音时长计费。")
        MinutesDialogNamingHint(
          pendingCount: minutesDialogPendingNamingCount,
          onGoNaming: goNamingFromMinutesDialog
        )
      }
    }
  }

  /// 页内工具之后只放下一步和更多。受阻时在菜单里保留原因和处理入口。
  private func headerNextActions(_ item: MeetingLibraryItem) -> some View {
    let state = model.pipelineState(for: item)
    let actions = model.transcriptionActions(for: item)
    let cleaningRemoteAudio = model.isCleaningRemoteAudio(for: item)
    let busy = model.isTranscriptionBusy(for: item)
    let primary = busy ? nil : actions.primary
    let minutesAction = busy || primary != nil ? MeetingPipelineState.NextAction.none : state.nextAction
    let showsMinutesButton = minutesAction == .generateMinutes || minutesAction == .regenerateMinutes
    let offersMinutes = !showsMinutesButton && (state.hasFormalMinutes || model.canGenerateMinutes(for: item))
    let menu = actions.menu.filter { $0.action != primary?.action || !model.canStart($0, for: item) }
    return HStack(spacing: Tokens.V1.Space.xs) {
      if let primary {
        transcriptionButton(primary, for: item)
      } else if showsMinutesButton {
        Button(minutesAction == .generateMinutes ? "生成纪要" : "重新生成纪要") {
          model.requestMinutes(for: item)
        }
        .buttonStyle(.v1Primary)
        .disabled(!model.canGenerateMinutes(for: item))
        .help(model.minutesBlockedReason(for: item) ?? "")
        .runtimeAccessibilityIdentifier("library.generate-minutes")
      }
      Menu {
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
          Button(state.hasFormalMinutes || state.minutes == .failed ? "重新生成纪要…" : "生成纪要…") {
            model.requestMinutes(for: item)
          }
          .disabled(!model.canGenerateMinutes(for: item) || model.minutesGenerationStage(for: item).isRunning)
        }
        if !menu.isEmpty || offersMinutes { Divider() }
        if model.tab != .onePage {
          Button(model.tab == .transcript ? "复制整理后全文" : "复制当前页全文") {
            guard let text = model.textForCopy(for: item, tab: model.tab) else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) {
              model.reportCopySuccess(model.tab == .transcript ? "已复制整理后全文" : "已复制当前页全文")
            }
          }
          .disabled(model.document(for: item, tab: model.tab).body == nil)
          .help(model.tab == .transcript ? "复制整份应用人名和排除规则的转写，不受当前搜索或只看范围限制" : "复制当前页全文")
          .runtimeAccessibilityIdentifier("library.copy-transcript")
        }
        Button("复制行动清单…") { requestActionsOutput(item) }
          .disabled(model.actionItemsCopyText(for: item) == nil)
          .runtimeAccessibilityIdentifier("library.copy-actions.overflow")
        exportMeetingPackageMenu(item)
        Button("在 Finder 中显示") {
          NSWorkspace.shared.activateFileViewerSelecting([item.paths.directory])
        }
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
        MeetingProcessingInfoView(item: meeting)
      }
    }
    .font(Tokens.V1.Text.label.font)
  }

  private func menuTitle(_ option: TranscriptionActionOption, cleaningRemoteAudio: Bool) -> String {
    if cleaningRemoteAudio, option.action.isCloud {
      return "\(option.action.primaryTitle)（正在清理云端临时录音）"
    }
    guard let block = option.block else { return option.action.menuTitle }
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

  private func transcriptionButton(_ primary: TranscriptionActionOption, for item: MeetingLibraryItem) -> some View {
    Button(primary.action.primaryTitle) { model.request(primary, for: item) }
      .buttonStyle(.v1Primary)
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
      // 完整性那一格 2026-12-09 去掉(capture-source-exit 票 04 第二轮):带只说精转和纪要。
    }
    .accessibilityElement(children: .contain)
    .runtimeAccessibilityIdentifier("library.detail.pipeline")
  }

  private var pipelineChevron: some View {
    Image(systemName: "chevron.right")
      .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
      .foregroundStyle(Tokens.V1.Color.ink4)
      .accessibilityHidden(true)
  }

  /// 一格:README「状态字形」那四个字形(勾、环、感叹号、短横),字形 `color-ink-3`、字不上色
  /// (ui-polish B-09)。原来只靠 4 点圆点和字的颜色分「没做、完成、失败」,含义只在悬停里。
  private func pipelineStep(
    label: String,
    key: String,
    progress: MeetingArtifactProgress,
    help: String?
  ) -> some View {
    HStack(spacing: Tokens.V1.Space.s3xs) {
      Image(systemName: pipelineGlyph(progress).systemImage)
        .font(.system(size: Tokens.V1.Text.meta.size))
        .foregroundStyle(Tokens.V1.Color.ink3)
        .accessibilityHidden(true)
      Text(label)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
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
    case .notStarted: return "未做"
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
      exportMeetingDiagnosticsMenu(item)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .runtimeAccessibilityIdentifier("library.in-meeting-failures.export")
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
    ) {
      Button("清理中…") {}
        .buttonStyle(.v1Outline)
        .disabled(true)
        .runtimeAccessibilityIdentifier("library.remote-cleanup.cleaning-status")
    }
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
      detail: pending && !transcriptionSettings.checkingStorageCredentials ? "暂时无法确认凭证" : nil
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

  /// 会后处理失败(B2,2026-10-08):一行写原因,描边「重新精转…」,安静「处理建议」展开
  /// 几步处理办法与原始失败文字(带 logid,可选中复制)。见设计系统 README「提示」。
  /// 走 `NoticeShell`(ui-polish E-05);云端精转失败而原转写仍可用时降为中性级(B-11)。
  func postMeetingFailureNotice(
    _ item: MeetingLibraryItem, advice: PostMeetingFailureAdvice
  ) -> some View {
    let expanded = expandedFailureAdviceID == item.id
    // 本轮已发布后补纪要时设置失效，不能把转写菜单里的按全长计费动作当作重试。
    let actions = model.transcriptionActions(for: item)
    let needsMinutes = advice.settingsChanged && item.hasPublishedCurrentCloudRun
    // M27:云端升级失败而原转写仍可用,不说「转写失败」,也不用警示级。
    let usable = model.isCloudUpgradeFailureWithUsableTranscript(item)
    let level: NoticeLevel = usable ? .hint : .warn
    return VStack(alignment: .leading, spacing: .zero) {
      NoticeShell(
        level: level, systemImage: usable ? "info.circle" : "exclamationmark.triangle",
        text: advice.settingsChanged ? advice.message
          : usable ? "云端精转失败，原转写仍可用。" : "会后处理未完成 · \(advice.message)"
      ) {
        HStack(spacing: Tokens.V1.Space.xs) {
          if needsMinutes {
            Button(item.hasFormalMinutes ? "重新生成纪要" : "生成纪要") {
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
          Button(expanded ? "收起建议" : "处理建议") {
            expandedFailureAdviceID = expanded ? nil : item.id
          }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("meeting.failure.advice")
        }
        .fixedSize()
      }
      .runtimeAccessibilityIdentifier(usable ? "meeting.failure.cloud-upgrade-usable" : "meeting.failure.text")
      if expanded {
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
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.bottom, Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("meeting.failure.advice.steps")
      }
    }
    .frame(maxWidth: Tokens.V1.Size.noticeMaxWidth, alignment: .leading)
    .background(level.background, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("library.failure-reason")
  }
}

/// 模型事实只从这场会的用量快照读取，不以当前设置补齐历史空值。
public struct MeetingProcessingInfoView: View {
  private let item: MeetingLibraryItem

  public init(item: MeetingLibraryItem) { self.item = item }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text("处理信息").font(Tokens.V1.Text.heading.font)
      Text(item.title)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
      // 会中速记(Pro 模式 PR-10):只读本场散会时写下的记录,之后改开关、重新精转都不变。
      modelRow("会中速记", value: item.liveTranscriberDisplayName, id: "library.live-asr-model")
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

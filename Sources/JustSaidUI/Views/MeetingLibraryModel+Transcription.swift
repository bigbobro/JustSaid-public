import JustSaidCore
import SwiftUI

/// 设置里与单场转写动作有关的两样:默认方式、云端就绪三态(post-meeting-transcription-modes 票 07)。
/// 主窗从 `ProviderSettingsStore` 同步;没有注入的宿主(预览、验证)按云端方式、转写已就绪处理，清理重试默认不可用。
public struct PostMeetingTranscriptionSettings: Equatable, Sendable {
  public var mode: PostMeetingTranscriptionMode
  public var cloud: CloudTranscriptionReadiness
  public var cleanupStorageAvailable: Bool?
  public var checkingStorageCredentials = false
  /// 本机转写要的模型(Qwen 0.6B 与 VAD)已装好;没装好或还在下载时导入表单的「本机」置灰(导入 prd A1)。
  public var localModelsReady: Bool
  var recordedPro: LocalOfflineInputs.RecordedPro = .off
  var speakersEnabled = false
  var speakersReady = false

  @MainActor
  package init(settings: ProviderSettingsStore, assets: LocalModelAssetManager? = nil, localModelsReady: Bool) {
    self.init(
      mode: settings.postMeetingTranscriptionMode, cloud: settings.cloudTranscriptionReadiness,
      cleanupStorageAvailable: settings.cleanupStorageAvailable, localModelsReady: localModelsReady)
    checkingStorageCredentials = settings.checkingStorageCredentials
    speakersEnabled = settings.speakerDiarizationEnabled
    if let assets {
      let plan = LocalOfflinePlan(assets: assets, proEnabled: settings.liveProModeEnabled, speakersEnabled: speakersEnabled)
      if settings.liveProModeEnabled { recordedPro = plan.pro == nil ? .missing : .ready }
      speakersReady = plan.speakers != nil
    }
  }

  public init(
    mode: PostMeetingTranscriptionMode = .cloudBatch, cloud: CloudTranscriptionReadiness = .ready,
    cleanupStorageAvailable: Bool? = false, localModelsReady: Bool = true
  ) {
    self.mode = mode
    self.cloud = cloud
    self.cleanupStorageAvailable = cleanupStorageAvailable
    self.localModelsReady = localModelsReady
  }
}

private struct PostMeetingTranscriptionSettingsKey: EnvironmentKey {
  static let defaultValue = PostMeetingTranscriptionSettings()
}

private struct RecheckCloudTranscriptionKey: EnvironmentKey {
  static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
  public var postMeetingTranscriptionSettings: PostMeetingTranscriptionSettings {
    get { self[PostMeetingTranscriptionSettingsKey.self] }
    set { self[PostMeetingTranscriptionSettingsKey.self] = newValue }
  }

  /// 「重新检查」:凭证暂时读不出时重读一次就绪(不弹授权框)。主窗注入。
  public var recheckCloudTranscription: (@MainActor @Sendable () -> Void)? {
    get { self[RecheckCloudTranscriptionKey.self] }
    set { self[RecheckCloudTranscriptionKey.self] = newValue }
  }
}

struct PendingTranscriptionConfirmation: Identifiable, Sendable {
  let item: MeetingLibraryItem
  let action: TranscriptionAction
  var cloudLanguage: BatchLanguageDecision?
  var chargesTwice: Bool { cloudLanguage == .autoLang }
  var id: String { item.id + "#" + action.rawValue }

  /// 按提交路径核对。核实原任务沿用保存的语种，继续和重新提交一样按速记重判。
  /// 不为费用提示读取纪要、历史版本和完整转写。
  @concurrent
  static func cloud(
    for item: MeetingLibraryItem, action: TranscriptionAction, store: MeetingStore
  ) async throws -> Self {
    let metadata = try store.read(from: item.paths)
    guard metadata.id == item.meetingID else { throw PostMeetingStartRejection.meetingChanged }
    let needsTranscript = action != .verifyCloudTask || metadata.batchLanguageDecision == nil
    let live = needsTranscript ? (try? LiveTranscriptWriter.read(from: item.paths.liveTranscript)) ?? [] : []
    let language = PostMeetingInput.resolvedBatchLanguage(
      stored: metadata.batchLanguageDecision, liveTranscript: live, redetectingLanguage: action != .verifyCloudTask)
    return Self(item: item, action: action, cloudLanguage: language)
  }
}

extension MeetingLibraryModel {
  // MARK: 速记可用性预载(F8)

  /// 候选会议:没有转写、或来源是已验证会中速记,且元数据没判死、不在录不在处理、未定稿。
  func isLiveTranscriptCandidate(_ item: MeetingLibraryItem) -> Bool {
    item.liveTranscriptMetadataAvailability == nil && !item.finalized
      && item.status != .recording && item.status != .processing
      && (item.transcriptSource == .noTranscript || item.transcriptSource == .liveTranscript)
  }

  func scheduleLiveTranscriptAvailability(generation: UInt) {
    liveTranscriptTask?.cancel()
    let requests = meetings.filter(isLiveTranscriptCandidate).map {
      LiveTranscriptAvailabilityRequest(id: $0.id, liveTranscript: $0.paths.liveTranscript)
    }
    guard !requests.isEmpty else {
      liveTranscriptUsable = [:]
      return
    }
    let loader = liveTranscriptLoader
    liveTranscriptTask = Task { [weak self] in
      let results = await loader.load(requests)
      guard !Task.isCancelled, let self, self.reloadGeneration == generation else { return }
      self.liveTranscriptUsable = results
      self.liveTranscriptTask = nil
    }
  }

  /// nil = 候选会议还在后台读。
  public func liveTranscriptAvailability(for item: MeetingLibraryItem) -> LiveTranscriptAvailability? {
    if let fixed = item.liveTranscriptMetadataAvailability { return fixed }
    guard isLiveTranscriptCandidate(item) else { return .unusable }
    return liveTranscriptUsable[item.id].map { $0 ? .available : .unusable }
  }

  // MARK: 导入录音的本机轨道探测(import-local-transcription 第 1 节)

  /// 导入的会议、录音还在、没定稿、没有待恢复云端任务、没有云端稿或来源不确定的正文。
  func isLocalOfflineCandidate(_ item: MeetingLibraryItem) -> Bool {
    item.isImportedRecording && item.hasUsableAudioChannel && !item.finalized
      && item.status != .recording && item.pendingRecovery == nil
      && (item.transcriptSource == .noTranscript || item.transcriptSource == .localOffline)
  }

  /// 读过的不重读(导入的录音落地后不再变);被协调者以「读不了」拒绝时丢掉那一项再读。
  func scheduleLocalOfflineAudio(generation: UInt) {
    let candidates = meetings.filter(isLocalOfflineCandidate)
    let ids = Set(candidates.map(\.id))
    localOfflineAudio = localOfflineAudio.filter { ids.contains($0.key) }
    let missing = candidates.filter { localOfflineAudio.index(forKey: $0.id) == nil }
      .map { ($0.id, $0.paths) }
    guard !missing.isEmpty else { return }
    localOfflineAudioTask?.cancel()
    localOfflineAudioTask = Task { [weak self] in
      var results: [String: LocalOfflineAudio?] = [:]
      for (id, paths) in missing {
        guard !Task.isCancelled else { return }
        results[id] = .some(await LocalOfflineAudio.probe(at: paths))
      }
      guard !Task.isCancelled, let self, self.reloadGeneration == generation else { return }
      self.localOfflineAudio.merge(results) { $1 }
      self.localOfflineAudioTask = nil
    }
  }

  /// 本机任务此刻的状态(排队、等开会结束、进行中);nil = 没有本机任务。
  func localOfflineProgress(for item: MeetingLibraryItem) -> LocalOfflineProgress? {
    if let fixed = localOfflineProgressOverride[item.id] { return fixed }
    guard let snapshot = postMeetingTasks.snapshot(for: item.paths.directory), snapshot.stage.isRunning
    else { return nil }
    return snapshot.localOffline
  }

  /// 本机任务还没真的开始：排队，或等会议结束。
  func isLocalOfflineQueued(_ item: MeetingLibraryItem) -> Bool {
    switch localOfflineProgress(for: item) {
    case .queued?, .waitingForRecording?: return true
    case .running?, nil: return false
    }
  }

  func cancelLocalOffline(for item: MeetingLibraryItem) {
    postMeetingTasks.cancelLocalOffline(at: item.paths)
  }

  /// 进度一行的文字(I10–I12)。
  func localOfflineProgressText(_ progress: LocalOfflineProgress) -> String {
    switch progress {
    case .queued: return "排队中"
    case .waitingForRecording: return "会议结束后开始转写"
    case .running(let percent): return "本机转写中 · \(percent)%"
    }
  }

  /// I15 下面那句原因:本机转写失败时写进的原因(中文，见 `LocalOfflineTranscription.Failure`)。
  func localOfflineFailureDetail(for item: MeetingLibraryItem) -> String? {
    guard localOfflineNotice(for: item) == "本机转写没有完成。",
      let reason = postMeetingFailureReason(for: item)
    else { return nil }
    if item.isImportedRecording { return LocalOfflineFailureText.isUserFacing(reason) ? reason : nil }
    return LocalOfflineFailureText.recorded(reason, replacing: item.hasAuthoritativeTranscript)
  }

  /// 本机转写没跑完时会议页那一行(I14、I15、A2、A3);nil = 没有要说的。
  func localOfflineNotice(for item: MeetingLibraryItem) -> String? {
    guard localOfflineProgress(for: item) == nil, !saysMixedMeetings(item)
    else { return nil }
    if !item.isImportedRecording, case .unavailable(reason: .inputsChanged) = postMeetingStage(for: item),
      postMeetingTasks.snapshot(for: item.paths.directory)?.localOffline != nil
    { return LocalOfflineFailureText.changed(replacing: item.hasAuthoritativeTranscript) }
    if item.localOfflineNeedsManualRetry { return "上次没转写完。" }
    if item.lastRunWasLocalOffline, case .failed = postMeetingStage(for: item) {
      // 重跑失败而原本机稿还在:转写仍算完成，不接失败原因(A3)。
      return item.isImportedRecording && item.hasAuthoritativeTranscript ? "重新转写没有完成，原转写仍可用。" : "本机转写没有完成。"
    }
    // A2:读落盘的结算，重启后仍在;下次发布或换稿时 Core 清掉。只在上次运行是本机、
    // 且此刻没有别的任务时说:转云端后运行中、失败(显示云端自己的原因)、成功都不说。
    if item.localOfflineNoWords, item.lastRunWasLocalOffline, !postMeetingStage(for: item).isRunning,
      !postMeetingTasks.isRunning(directory: item.paths.directory)
    {
      return !item.isImportedRecording && item.hasAuthoritativeTranscript ? "没有识别到说话内容，原转写没有变。" : "没有识别到说话内容。"
    }
    return nil
  }

  /// 没识别到说话，完整转写又没有正文：空着的那一页自己会写这句，上面的提示不再重复。
  func transcriptBodySaysNoWords(_ item: MeetingLibraryItem) -> Bool {
    item.localOfflineNoWords && !item.hasAuthoritativeTranscript
      && localOfflineNotice(for: item) == transcriptEmptyHint(for: item)
  }

  // MARK: 单场动作投影

  public func transcriptionActionInputs(for item: MeetingLibraryItem) -> TranscriptionActionInputs {
    TranscriptionActionInputs(
      mode: transcriptionSettings.mode,
      liveTranscript: liveTranscriptAvailability(for: item),
      cloud: transcriptionSettings.cloud,
      source: item.transcriptSource,
      pendingRecovery: item.pendingRecovery?.action,
      publishedCurrentRun: item.hasPublishedCurrentCloudRun,
      finalized: item.finalized,
      hasAudio: item.hasUsableAudioChannel,
      lastRunWasLiveTranscript: item.lastRunWasLiveTranscript,
      localOffline: localOfflineInputs(for: item)
    )
  }

  private func localOfflineInputs(for item: MeetingLibraryItem) -> LocalOfflineInputs? {
    if !item.isImportedRecording {
      guard item.status != .recording, item.status != .processing, item.pendingRecovery == nil,
        !saysMixedMeetings(item) else { return nil }
      var local = LocalOfflineInputs(audio: .readable, inProgress: localOfflineProgress(for: item) != nil)
      local.recordedPro = transcriptionSettings.recordedPro
      return local
    }
    let audio: LocalOfflineInputs.Audio =
      switch localOfflineAudio[item.id] {
      case nil: isLocalOfflineCandidate(item) ? .checking : .unreadable
      case .some(nil): .unreadable
      case .some(.some): .readable
      }
    return LocalOfflineInputs(
      audio: audio, inProgress: localOfflineProgress(for: item) != nil,
      lastRunWasLocal: item.lastRunWasLocalOffline || item.localOfflineNeedsManualRetry)
  }

  /// 首页、会议详情头、会议库状态浮层都读这一份。
  public func transcriptionActions(for item: MeetingLibraryItem) -> TranscriptionActions {
    MeetingPipelineState.transcriptionActions(transcriptionActionInputs(for: item))
  }

  /// 投影可点、且这场此刻没有别的任务占着。
  func canStart(_ option: TranscriptionActionOption, for item: MeetingLibraryItem) -> Bool {
    guard option.isEnabled, item.status != .recording, item.status != .processing,
      !postMeetingStage(for: item).isRunning,
      !postMeetingTasks.isRunning(directory: item.paths.directory),
      !postMeetingTasks.isCleaningRemoteAudio(directory: item.paths.directory)
    else { return false }
    return option.action == .useLiveTranscript || option.action.isLocalOffline
      || postMeetingTasks.hasPipelineResolver
  }

  /// 点击:要计费确认的先开确认框,其余直接交协调者。
  func request(_ option: TranscriptionActionOption, for item: MeetingLibraryItem) {
    guard canStart(option, for: item) else { return }
    cloudConfirmationTask?.cancel()
    cloudConfirmationGeneration &+= 1
    if option.action.isLocalOffline && !item.isImportedRecording {
      showLocalConfirmation(for: item)
    } else if option.needsBillingConfirmation && option.action.isCloud {
      prepareCloudConfirmation(for: item, action: option.action)
    } else if option.needsBillingConfirmation {
      pendingTranscriptionConfirmation = PendingTranscriptionConfirmation(item: item, action: option.action)
    } else if option.action == .verifyCloudTask {
      perform(.verifyCloudTask, for: item, limit: .queryOnly)
    } else {
      perform(option.action, for: item)
    }
  }

  func confirmTranscription(_ pending: PendingTranscriptionConfirmation) {
    pendingTranscriptionConfirmation = nil
    guard cockpitRetry?.isCurrent() != false else { return }
    perform(
      pending.action, for: pending.item, limit: pending.chargesTwice ? .twice : .once,
      language: pending.cloudLanguage)
  }

  func requestCockpitRetry(_ target: LiveSummaryFeed.CloudRetry) {
    guard target.isCurrent() else { return }
    cockpitRetry = target
    prepareCloudConfirmation()
  }

  /// 首次读完再开框。输入变化后重新投影动作，只展示最新确认，不自动执行。
  private func prepareCloudConfirmation(for item: MeetingLibraryItem? = nil, action: TranscriptionAction? = nil) {
    cloudConfirmationTask?.cancel()
    cloudConfirmationTask = Task { [weak self, meetingStore] in
      let current: MeetingLibraryItem
      let choice: TranscriptionAction
      if let action, let item {
        current = item
        choice = action
      } else {
        guard let self else { return }
        let fresh: MeetingLibraryItem
        if let target = cockpitRetry {
          let latest = await MeetingLibrarySnapshotLoader.item(at: target.paths, from: meetingStore)
          guard !Task.isCancelled, target.isCurrent() else { return }
          guard let latest, latest.meetingID == target.meetingID else {
            localPromptError = "未能读取这场会议。"
            return
          }
          fresh = latest
        } else {
          guard let item else { return }
          reload()
          await waitForCloudActionReload()
          guard !Task.isCancelled,
            let latest = meetings.first(where: { $0.id == item.id && $0.meetingID == item.meetingID })
          else { return }
          fresh = latest
        }
        let options = transcriptionActions(for: fresh)
        guard let option = ([options.primary].compactMap { $0 } + options.menu).first(where: {
          $0.action.isCloud && $0.needsBillingConfirmation && canStart($0, for: fresh)
        }) else { return }
        current = fresh
        choice = option.action
      }
      do {
        let prompt = try await PendingTranscriptionConfirmation.cloud(for: current, action: choice, store: meetingStore)
        guard !Task.isCancelled, self?.cockpitRetry?.isCurrent() != false else { return }
        self?.pendingTranscriptionConfirmation = prompt
      } catch {
        guard !Task.isCancelled else { return }
        self?.localPromptError = "未能读取这场会议。"
      }
    }
  }

  private func showLocalConfirmation(for item: MeetingLibraryItem) {
    guard !loadingLocalPrompt, localPrompt == nil else { return }
    loadingLocalPrompt = true
    Task {
      defer { loadingLocalPrompt = false }
      do {
        let confirmation = try await meetingStore.localOfflineConfirmation(at: item.paths)
        guard confirmation.meetingID == item.meetingID,
          [.noTranscript, .liveTranscript, .localOffline].contains(confirmation.source) else {
          throw PostMeetingStartRejection.existingTranscript
        }
        localPrompt = LocalTranscriptionPrompt(
          confirmation: confirmation, paths: item.paths, hasMinutes: item.hasFormalMinutes,
          speakersEnabled: transcriptionSettings.speakersEnabled, speakersReady: transcriptionSettings.speakersReady)
      } catch {
        localPromptError = "这场会刚有变化，请重新确认。"
        reload()
      }
    }
  }

  func startRecorded(_ choice: MicrophoneSpeakers) {
    guard let prompt = localPrompt, !loadingLocalPrompt else { return }
    switch postMeetingTasks.startLocalOffline(at: prompt.paths, recording: prompt.confirmation, microphone: choice) {
    case .started:
      localPrompt = nil
    case .rejected(.incompleteRecording):
      localPrompt = nil
      localPromptError = "录音不完整，可能还没同步完。"
    case .rejected(.meetingChanged), .rejected(.unreadableAudio), .rejected(.unreliableSystemAudio):
      loadingLocalPrompt = true
      Task {
        defer { loadingLocalPrompt = false }
        let fresh = try? await meetingStore.localOfflineConfirmation(at: prompt.paths)
        guard localPrompt?.id == prompt.id else { return }
        if let fresh, fresh.meetingID == prompt.confirmation.meetingID, fresh.confirmed != prompt.confirmation.confirmed,
          [.noTranscript, .liveTranscript, .localOffline].contains(fresh.source)
        {
          var replacement = prompt
          replacement.confirmation = fresh
          replacement.updated = true
          localPrompt = replacement
        } else {
          localPrompt = nil
          localPromptError = "这场会刚有变化，请重新确认。"
          reload()
        }
      }
    default:
      localPrompt = nil
      localPromptError = "这场会刚有变化，请重新确认。"
      reload()
    }
  }

  private func perform(
    _ action: TranscriptionAction, for item: MeetingLibraryItem, limit: CloudTranscriptionApproval.Limit? = nil,
    language: BatchLanguageDecision? = nil
  ) {
    pendingTranscriptionConfirmation = nil
    switch action {
    case .useLiveTranscript:
      if case .started = postMeetingTasks.startLiveTranscript(at: item.paths) { return }
      reload()
    case .cloudTranscribe, .cloudUpgrade, .cloudRerun, .continueCloud, .verifyCloudTask:
      guard let limit else { return }
      let intent: CloudTranscriptionApproval.Action
      switch action {
      case .cloudTranscribe: intent = .first
      case .cloudUpgrade: intent = .replace
      case .cloudRerun: intent = .rerun
      default:
        guard let binding = item.pendingRecovery,
          binding.action == (action == .continueCloud ? .resubmit : .verifySubmission)
        else { reload(); return }
        intent = .recovery(binding)
      }
      let approval = CloudTranscriptionApproval(
        meetingID: item.meetingID, action: intent, limit: limit, language: language)
      let generation = cloudConfirmationGeneration
      let changed: @MainActor @Sendable () -> Void = { [weak self] in
        guard let self, self.cloudConfirmationGeneration == generation, self.cockpitRetry?.isCurrent() != false
        else { return }
        self.cockpitRetry?.restore()
        self.prepareCloudConfirmation(for: item)
      }
      switch postMeetingTasks.startManualCloudTranscription(at: item.paths, approval: approval, onChange: changed) {
      case .started: return
      case .changed: changed()
      default:
        cockpitRetry?.restore()
        reload()
      }
    case .localTranscribe, .localRerun:
      // 探测结果交给协调者核对同一份文件;读不了或文件变了就丢掉这一项，刷新时重读。
      let audio = localOfflineAudio[item.id] ?? nil
      switch postMeetingTasks.startLocalOffline(at: item.paths, audio: audio) {
      case .started: return
      case .rejected(.unreadableAudio): localOfflineAudio[item.id] = nil
      default: break
      }
      reload()
    case .continueQuery:
      guard let binding = item.pendingRecovery else {
        reload()
        return
      }
      if postMeetingTasks.startRecovery(at: item.paths, expecting: binding) != .started { reload() }
    }
  }

  // MARK: 纪要一步的置灰(M26)与云端升级失败(M27)

  /// M26:旧稿 + 云端任务未完时「生成纪要」的置灰原因。本轮新稿已发布后不挡。
  /// 导入的本机稿写好以后，认名和起标题还要一会儿，断网时能有半分钟；也说在等什么。
  func minutesBlockedReason(for item: MeetingLibraryItem) -> String? {
    if postMeetingTasks.isNamingAfterPublication(directory: item.paths.directory) {
      return "正在认发言人，好了就能生成纪要。"
    }
    return item.hasUnfinishedCloudTranscription && item.hasAuthoritativeTranscript
      ? "云端精转还没完成，完成后再生成纪要。" : nil
  }

  /// M27:云端这一轮失败了,但盘上原转写仍可用(不是本地路线的失败、也不是本轮新稿已发布只差纪要)。
  /// 文件夹里混了两场会不算：没动手，要说的是那句原因。
  func isCloudUpgradeFailureWithUsableTranscript(_ item: MeetingLibraryItem) -> Bool {
    guard case .failed = postMeetingStage(for: item), !saysMixedMeetings(item) else { return false }
    return item.hasAuthoritativeTranscript && !item.lastRunWasLiveTranscript
      && !item.lastRunWasLocalOffline && !item.hasPublishedCurrentCloudRun
  }

  /// 这场会此刻挂着「混进了另一场会」。
  func saysMixedMeetings(_ item: MeetingLibraryItem) -> Bool {
    postMeetingFailureAdvice(for: item)?.mixedMeetings == true
  }

  /// 失败了但转写这一步仍算完成:原转写可用(M27),或本轮新稿已发布、只差纪要。
  func failureKeepsUsableTranscript(_ item: MeetingLibraryItem) -> Bool {
    guard case .failed = postMeetingStage(for: item), item.hasAuthoritativeTranscript else { return false }
    if saysMixedMeetings(item) { return true }
    // 导入的本机重跑失败:原本机稿没动，仍可用(A3,同 M27)。
    return item.hasPublishedCurrentCloudRun || !item.lastRunWasLiveTranscript
  }

  // MARK: 纪要过时(M25)

  /// 正式纪要页:中文、英文各自判定;翻到历史版本时不标(判的是当前那份)。
  func minutesFreshnessNotice(for item: MeetingLibraryItem) -> String? {
    minutesFreshness(for: item, onePager: false)?.notice
  }

  /// 一页纸跟随它所依据的那份中文产物。
  func minutesFreshness(for item: MeetingLibraryItem, onePager: Bool) -> MinutesInputFreshness? {
    guard let freshness = artifactCache[item.id]?.minutesFreshness else { return nil }
    if onePager { return freshness.onePager }
    guard minutesRevisionID == nil else { return nil }
    return minutesVariant == .english ? freshness.english : freshness.displayedChinese
  }

  /// 会议库「已有纪要」浮层单独一行显示 M25（中文那份，详情读完再显示）。
  func popoverFreshnessNotice(for item: MeetingLibraryItem) -> String? {
    _ = artifacts(for: item)
    // 这里只说转写换没换。排除、「我」和发言人变了，在纪要页上说。
    guard let freshness = artifactCache[item.id]?.minutesFreshness.displayedChinese, freshness != .speakersChanged
    else { return nil }
    return freshness.notice
  }

  /// 眼前这份纪要写好以后，排除的句子变了。换过转写的已经由上面两句说了，这里不会再有。
  func minutesExclusionNotice(for item: MeetingLibraryItem, onePager: Bool) -> String? {
    guard minutesRevisionID == nil, let detail = artifactCache[item.id] else { return nil }
    let changed = detail.exclusionsChanged(
      since: onePager ? \.onePager : minutesVariant == .english ? \.english : \.displayedChinese)
    return changed ? "排除范围改过，这份纪要没跟着变。" : nil
  }

  /// 眼前这份纪要写好以后，当「我」的句子变了。排除也会让它变，先问上面那个。
  func minutesSelfNotice(for item: MeetingLibraryItem, onePager: Bool) -> String? {
    guard minutesRevisionID == nil, let detail = artifactCache[item.id] else { return nil }
    let changed = detail.selfChanged(
      since: onePager ? \.onePager : minutesVariant == .english ? \.english : \.displayedChinese)
    return changed ? "你改过哪些话是自己说的，这份纪要没跟着变。" : nil
  }

  // MARK: 确认框文字(M7、M28;来源是云端的现有确认框补一句)

  func confirmationTitle(_ confirmation: PendingTranscriptionConfirmation) -> String {
    switch confirmation.action {
    case .cloudUpgrade: return "用云端精转替换这份转写？"
    case .cloudTranscribe: return "云端精转「\(confirmation.item.title)」？"
    case .cloudRerun: return "重新精转「\(confirmation.item.title)」？"
    case .continueCloud: return "继续云端精转「\(confirmation.item.title)」？"
    case .verifyCloudTask: return "核实云端任务「\(confirmation.item.title)」？"
    case .localRerun: return "重新本机转写？"
    case .useLiveTranscript, .continueQuery, .localTranscribe: return confirmation.action.primaryTitle
    }
  }

  func confirmationButton(_ pending: PendingTranscriptionConfirmation) -> String {
    switch pending.action {
    case .cloudUpgrade: return "上传并精转"
    case .cloudTranscribe: return pending.chargesTwice ? "云端精转（计费两遍）" : "云端精转（按全长计费）"
    case .cloudRerun: return pending.chargesTwice ? "重新精转（计费两遍）" : "重新精转（按全长计费）"
    case .continueCloud: return "继续云端精转"
    case .verifyCloudTask: return "核实云端任务"
    case .localRerun: return "重新转写"
    case .useLiveTranscript, .continueQuery, .localTranscribe: return pending.action.primaryTitle
    }
  }

  func confirmationMessage(_ pending: PendingTranscriptionConfirmation, detailed: Bool) -> String {
    let fee = pending.chargesTwice ? "。这场要转两遍，按全长计费两遍。" : "，按全长计费。"
    switch pending.action {
    case .cloudUpgrade:
      return "将上传录音" + fee + "替换后需复核人物和排除范围，已有纪要不会自动更新。"
    case .cloudTranscribe:
      return "会上传录音做精转" + fee + "结果替换现有转写时会先备份；新转写的人物标注需要确认。"
    case .cloudRerun:
      let backup = "新结果替换时会备份旧转写和人物标注；替换后需复核人物和排除范围。"
      if !detailed {
        return (pending.chargesTwice ? "将重新上传录音" + fee : "将重新上传录音并按全长计费。") + backup
      }
      return "会重新上传录音" + fee + "重跑结果可能与上次不同(包括数字与措辞)。" + backup
        + "若只是改了发言人名字，请改用「生成纪要」(不重新精转)。"
    case .continueCloud:
      return "会重新上传并提交" + fee
    case .verifyCloudTask:
      return pending.chargesTwice
        ? "先查原任务；查不到会重新上传。这场要转两遍，重新上传后按全长计费两遍。"
        : "先查原任务；查不到会重新上传，按全长计费。"
    case .localRerun:
      return "重新转写会替换现有转写，发言人名字要重新确认。"
    case .useLiveTranscript, .continueQuery, .localTranscribe:
      return ""
    }
  }
}

/// 单场转写动作的确认框。首页与会议页共用,作用于打开确认时的这场会。
struct TranscriptionConfirmationDialog: ViewModifier {
  @ObservedObject var model: MeetingLibraryModel
  let detailed: Bool
  @Environment(\.openStorageSettings) private var openSettings

  func body(content: Content) -> some View {
    content.confirmationDialog(
      model.pendingTranscriptionConfirmation.map(model.confirmationTitle) ?? "",
      isPresented: Binding(
        get: { model.pendingTranscriptionConfirmation != nil },
        set: { if !$0 { model.pendingTranscriptionConfirmation = nil } }
      ),
      titleVisibility: .visible,
      presenting: model.pendingTranscriptionConfirmation
    ) { pending in
      Button(model.confirmationButton(pending), role: .destructive) {
        model.confirmTranscription(pending)
      }
      .runtimeAccessibilityIdentifier("meeting.transcription.confirm.\(pending.action.rawValue)")
      Button("取消", role: .cancel) {}
    } message: { pending in
      Text(model.confirmationMessage(pending, detailed: detailed))
    }
    .sheet(isPresented: Binding(get: { model.localPrompt != nil }, set: { if !$0 { model.localPrompt = nil } })) {
      if let prompt = model.localPrompt {
        LocalTranscriptionSheet(
          prompt: prompt, onCancel: { model.localPrompt = nil }, onStart: model.startRecorded,
          onSettings: { model.localPrompt = nil; openSettings?() })
      }
    }
    .alert(model.localPromptError ?? "", isPresented: Binding(
      get: { model.localPromptError != nil }, set: { if !$0 { model.localPromptError = nil } }
    )) { Button("好", role: .cancel) {} }
  }
}

/// 生成纪要的确认框。首页与会议库共用，作用于打开确认时的这场会。
struct MinutesConfirmationDialog: ViewModifier {
  @ObservedObject var model: MeetingLibraryModel
  /// 打开那场会的发言人核对。
  let onGoNaming: (MeetingLibraryItem) -> Void
  @Environment(\.minutesUsesChatGPTPlan) private var usesChatGPTPlan

  func body(content: Content) -> some View {
    content.confirmationDialog(
      "为「\(model.pendingMinutesGeneration?.title ?? "")」生成纪要",
      isPresented: Binding(
        get: { model.pendingMinutesGeneration != nil },
        set: { if !$0 { model.pendingMinutesGeneration = nil } }
      ),
      titleVisibility: .visible,
      presenting: model.pendingMinutesGeneration
    ) { item in
      ForEach(MinutesGenerationScope.allCases, id: \.self) { scope in
        Button(scope.actionTitle(usesChatGPTPlan: usesChatGPTPlan)) {
          model.pendingMinutesGeneration = nil
          model.generateMinutes(for: item, scope: scope)
        }
        .disabled(!model.canGenerateMinutes(for: item))
      }
      if model.namingReminder(for: item) != nil || model.selfReminder(for: item) != nil {
        Button("去认名") {
          model.pendingMinutesGeneration = nil
          onGoNaming(item)
        }
      }
      Button("取消", role: .cancel) {}
    } message: { item in
      // 系统确认框的说明只取文字，要点的东西必须是上面的正式按钮。
      Text(
        "一种语言一次模型调用。只按盘上的转写生成，不重新精转、不按录音时长计费。"
          + [model.namingReminder(for: item), model.selfReminder(for: item), model.exclusionReminder(for: item)]
          .compactMap { $0 }
          .map { "\n\n" + $0 }.joined())
    }
  }
}

extension MeetingLibraryModel {
  /// 还有认名建议没处理时的提醒，确认框和「完整转写」页签的悬停说明共用。和建议横幅同一份规则，不另数一遍。
  func namingReminder(for item: MeetingLibraryItem) -> String? {
    let pending = namingSuggestionRows(for: item).pendingPrefillCount
    return pending > 0 ? "有 \(pending) 条认名建议没处理。先认名，纪要更准。" : nil
  }

  /// 几个人用一个麦克风的会，还没标出自己时的提醒。
  func selfReminder(for item: MeetingLibraryItem) -> String? {
    artifactCache[item.id]?.needsSelfMarked == true ? "还没标出哪个是你，行动清单里会分不清哪些是你的。去认名时，在自己那一栏点「这是我」。" : nil
  }

  /// 换稿清掉了排除，新稿还没出过纪要时的提醒。
  func exclusionReminder(for item: MeetingLibraryItem) -> String? {
    let count = artifactCache[item.id]?.speakersToExcludeAgain ?? 0
    return count > 0 ? "重新转写后，之前排除的 \(count) 个人需要重新排除。" : nil
  }
}

extension MeetingLibraryItem {
  /// 只看有没有纪要，上次失败过也一样。
  var minutesActionTitle: String { hasFormalMinutes ? "重新生成纪要" : "生成纪要" }
}

/// 纪要过时一行(M25)，改过排除也用它:中性提示,条内直接给「重新生成纪要」,页头就不放同一颗。
struct MinutesFreshnessNotice: View {
  let text: String
  let probe: String
  let canRegenerate: Bool
  /// 不能生成时写在字后面。
  let blockedReason: String?
  let onRegenerate: () -> Void

  var body: some View {
    NoticeShell(
      level: .hint, systemImage: "clock.arrow.circlepath", text: text,
      detail: canRegenerate ? nil : blockedReason
    ) {
      Button("重新生成纪要", action: onRegenerate)
        .buttonStyle(.v1Outline)
        .disabled(!canRegenerate)
        .runtimeAccessibilityIdentifier("library.minutes.freshness.regenerate")
    }
    .runtimeAccessibilityIdentifier(probe)
  }
}

/// 转写动作置灰时的那一行(M8):原因一句,缺项附「去设置」,凭证读不出附「重新检查」。
struct TranscriptionBlockedNotice: View {
  let block: TranscriptionActionBlock
  @Environment(\.openStorageSettings) private var openSettings
  @Environment(\.recheckCloudTranscription) private var recheck

  var body: some View {
    NoticeShell(level: .hint, systemImage: "info.circle", text: block.text) {
      switch block.exit {
      case .openSettings?:
        Button("去设置") { openSettings?() }
          .buttonStyle(.v1Outline)
          .disabled(openSettings == nil)
          .runtimeAccessibilityIdentifier("meeting.transcription.blocked.open-settings")
      case .recheck?:
        Button("重新检查") { recheck?() }
          .buttonStyle(.v1Outline)
          .disabled(recheck == nil)
          .runtimeAccessibilityIdentifier("meeting.transcription.blocked.recheck")
      case nil:
        EmptyView()
      }
    }
    .runtimeAccessibilityIdentifier("meeting.transcription.blocked.\(block.probeKey)")
  }
}

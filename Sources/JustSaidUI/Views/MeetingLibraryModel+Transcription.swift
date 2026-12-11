import JustSaidCore
import SwiftUI

/// 设置里与单场转写动作有关的两样:默认方式、云端就绪三态(post-meeting-transcription-modes 票 07)。
/// 主窗从 `ProviderSettingsStore` 同步;没有注入的宿主(预览、验证)按云端方式、已就绪处理。
public struct PostMeetingTranscriptionSettings: Equatable, Sendable {
  public var mode: PostMeetingTranscriptionMode
  public var cloud: CloudTranscriptionReadiness

  public init(mode: PostMeetingTranscriptionMode = .cloudBatch, cloud: CloudTranscriptionReadiness = .ready) {
    self.mode = mode
    self.cloud = cloud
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

struct PendingTranscriptionConfirmation: Identifiable {
  let item: MeetingLibraryItem
  let action: TranscriptionAction
  var id: String { item.id + "#" + action.rawValue }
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
      lastRunWasLiveTranscript: item.lastRunWasLiveTranscript
    )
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
    return option.action == .useLiveTranscript || postMeetingTasks.hasPipelineResolver
  }

  /// 点击:要计费确认的先开确认框,其余直接交协调者。
  func request(_ option: TranscriptionActionOption, for item: MeetingLibraryItem) {
    guard canStart(option, for: item) else { return }
    if option.needsBillingConfirmation {
      pendingTranscriptionConfirmation = PendingTranscriptionConfirmation(item: item, action: option.action)
    } else {
      perform(option.action, for: item)
    }
  }

  /// 协调者按同一规则复核。被拒、作业已结束、换代或类型变了时只刷新界面,
  /// 绝不落到通用重转入口的全量付费分支(F4b)。
  func perform(_ action: TranscriptionAction, for item: MeetingLibraryItem) {
    pendingTranscriptionConfirmation = nil
    switch action {
    case .useLiveTranscript:
      if case .started = postMeetingTasks.startLiveTranscript(at: item.paths) { return }
      reload()
    case .cloudTranscribe, .cloudUpgrade, .cloudRerun:
      // 渲染之后出现了待恢复任务:只刷新,由对应的云端入口接管。
      guard item.pendingRecovery == nil else {
        reload()
        return
      }
      if !postMeetingTasks.startRetranscription(at: item.paths) { reload() }
    case .continueQuery, .continueCloud, .verifyCloudTask:
      guard let binding = item.pendingRecovery else {
        reload()
        return
      }
      if postMeetingTasks.startRecovery(at: item.paths, expecting: binding) != .started { reload() }
    }
  }

  // MARK: 纪要一步的置灰(M26)与云端升级失败(M27)

  /// M26:旧稿 + 云端任务未完时「生成纪要」的置灰原因。本轮新稿已发布后不挡。
  func minutesBlockedReason(for item: MeetingLibraryItem) -> String? {
    item.hasUnfinishedCloudTranscription && item.hasAuthoritativeTranscript
      ? "云端精转还没完成，完成后再生成纪要。" : nil
  }

  /// M27:云端这一轮失败了,但盘上原转写仍可用(不是本地路线的失败、也不是本轮新稿已发布只差纪要)。
  func isCloudUpgradeFailureWithUsableTranscript(_ item: MeetingLibraryItem) -> Bool {
    guard case .failed = postMeetingStage(for: item) else { return false }
    return item.hasAuthoritativeTranscript && !item.lastRunWasLiveTranscript
      && !item.hasPublishedCurrentCloudRun
  }

  /// 失败了但转写这一步仍算完成:原转写可用(M27),或本轮新稿已发布、只差纪要。
  func failureKeepsUsableTranscript(_ item: MeetingLibraryItem) -> Bool {
    guard case .failed = postMeetingStage(for: item), item.hasAuthoritativeTranscript else { return false }
    return item.hasPublishedCurrentCloudRun || !item.lastRunWasLiveTranscript
  }

  // MARK: 纪要过时(M25)

  /// 正式纪要页:中文、英文各自判定;翻到历史版本时不标(判的是当前那份)。
  func minutesFreshnessNotice(for item: MeetingLibraryItem) -> String? {
    guard minutesRevisionID == nil, let freshness = artifactCache[item.id]?.minutesFreshness else { return nil }
    return (minutesVariant == .english ? freshness.english : freshness.displayedChinese).notice
  }

  /// 会议库状态浮层「全部完成」那句后面接 M25(中文那份;详情还没读时先排读取,读完再显示)。
  func popoverFreshnessNotice(for item: MeetingLibraryItem) -> String? {
    _ = artifacts(for: item)
    return artifactCache[item.id]?.minutesFreshness.displayedChinese.notice
  }

  /// 一页纸跟随它所依据的那份中文产物。
  func onePagerFreshnessNotice(for item: MeetingLibraryItem) -> String? {
    artifactCache[item.id]?.minutesFreshness.onePager.notice
  }

  // MARK: 确认框文字(M7、M28;来源是云端的现有确认框补一句)

  func confirmationTitle(_ confirmation: PendingTranscriptionConfirmation) -> String {
    switch confirmation.action {
    case .cloudUpgrade: return "用云端精转替换这份转写？"
    case .cloudTranscribe: return "云端精转「\(confirmation.item.title)」？"
    case .cloudRerun: return "重新精转「\(confirmation.item.title)」？"
    case .continueCloud: return "继续云端精转「\(confirmation.item.title)」？"
    case .verifyCloudTask: return "核实云端任务「\(confirmation.item.title)」？"
    case .useLiveTranscript, .continueQuery: return confirmation.action.primaryTitle
    }
  }

  func confirmationButton(_ action: TranscriptionAction) -> String {
    switch action {
    case .cloudUpgrade: return "上传并精转"
    case .cloudTranscribe: return "云端精转（按全长计费）"
    case .cloudRerun: return "重新精转（按全长计费）"
    case .continueCloud: return "继续云端精转"
    case .verifyCloudTask: return "核实云端任务"
    case .useLiveTranscript, .continueQuery: return action.primaryTitle
    }
  }

  func confirmationMessage(_ action: TranscriptionAction, detailed: Bool) -> String {
    switch action {
    case .cloudUpgrade:
      return "将上传录音，按全长计费。替换后需复核人物和排除范围，已有纪要不会自动更新。"
    case .cloudTranscribe:
      return "会上传录音做精转，按全长计费。结果替换现有转写时会先备份；新转写的人物标注需要确认。"
    case .cloudRerun:
      return detailed
        ? "会重新上传录音，按全长计费。重跑结果可能与上次不同(包括数字与措辞)。"
          + "新结果替换时会备份旧转写和人物标注；替换后需复核人物和排除范围。"
          + "若只是改了发言人名字，请改用「生成纪要」(不重新精转)。"
        : "将重新上传录音并按全长计费。新结果替换时会备份旧转写和人物标注；替换后需复核人物和排除范围。"
    case .continueCloud:
      return "会重新上传并提交，按全长计费。"
    case .verifyCloudTask:
      return "先查原任务；查不到会重新上传，按全长计费。"
    case .useLiveTranscript, .continueQuery:
      return ""
    }
  }
}

/// 单场转写动作的确认框。首页与会议页共用,作用于打开确认时的这场会。
struct TranscriptionConfirmationDialog: ViewModifier {
  @ObservedObject var model: MeetingLibraryModel
  let detailed: Bool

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
      Button(model.confirmationButton(pending.action), role: .destructive) {
        model.perform(pending.action, for: pending.item)
      }
      .runtimeAccessibilityIdentifier("meeting.transcription.confirm.\(pending.action.rawValue)")
      Button("取消", role: .cancel) {}
    } message: { pending in
      Text(model.confirmationMessage(pending.action, detailed: detailed))
    }
  }
}

/// 纪要过时一行(M25):中性提示,没有按钮。
struct MinutesFreshnessNotice: View {
  let text: String
  let probe: String

  var body: some View {
    NoticeShell(level: .hint, systemImage: "clock.arrow.circlepath", text: text) { EmptyView() }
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

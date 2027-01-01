import AppKit
import JustSaidCore
import SwiftUI

private struct VoiceprintTrialBusyKey: EnvironmentKey {
static let defaultValue = false
}

extension EnvironmentValues {
var voiceprintTrialBusy: Bool {
  get { self[VoiceprintTrialBusyKey.self] }
  set { self[VoiceprintTrialBusyKey.self] = newValue }
}
}

/// 会中工作台：三区布局（转写 / 常驻会中总结 / 笔记）+ 顶部工具栏 + 缩略置顶窗。
/// 对 `Feed: SummaryFeed` 泛型——`JustSaidApp` 在唯一的构造点决定用
/// `PreviewSummaryFeed`（当前）还是未来步骤 4 的真实引擎，界面代码无需改动。
public struct MainWorkspaceView<Feed: SummaryFeed>: View {
  let registry: ProviderRegistry
  @ObservedObject var providerSettings: ProviderSettingsStore
  @ObservedObject var recordingSession: RecordingSession
  @ObservedObject var summaryFeed: Feed
  @ObservedObject var appCoordinator: AppCoordinator
  @ObservedObject var modelAssetManager: LocalModelAssetManager
  /// 设置全页交互验证沿用内存凭证摘要；生产默认仍走 Keychain。
  private let secretDigest: (any StoredSecretDigest)?

  /// 补充记录归应用级持有：关主窗不停录音，重开后列表和在途标记都要还在（repo-review-2026-12 票 02）。
  /// 本视图只转交、不读它的发布值，列表由 `NotesPaneView` 观察。
  private var notesController: NotesController { appCoordinator.notesController }

  /// 保留既有 Bool 兼容字段；App 冷启动复位为 true，固定模式只存在本窗口实例。
  @AppStorage("justsaid.transcriptExpanded") var isTranscriptExpanded = false
  /// 转写区呈现用的片段：`liveSegments` 是原始双录记录（原样落盘，保证证据完整），
  /// 界面上则去掉麦克风把扬声器录进去产生的回声副本，否则每句话都会出现两遍。
  @State var displaySegments: [TranscriptSegment] = []
  @State private var displayEchoFilter = EchoDeduplicator.IncrementalFilter()
  // 新装默认 Auto(R4):会中引擎走自动路由,语言选择下发识别语种意图。
  // 已有用户 key 里已存 "en"/"zh",不受默认值变化影响。
  // 手选的中/英只给这一场:成功开录后写回 auto,下一场不再继承。
  @AppStorage("justsaid.meeting.language") private var languageRaw: String = MeetingLanguage.auto
    .rawValue
  @StateObject private var dictionaryPane: DictionaryPaneModel
  @State private var wave: RecordingWave?
  @State var lastWaveSlot: WaveTitleSlot?
  var stoppingWave: Bool {
    if case .stopping = wave { return recordingSession.phase == .stopping }
    return false
  }
  @State var isConfirmingDiscard = false
  @State var isShowingChapterDirectory = false
  @State var isShowingReadingOptions = false
  @State var meetingTitleDraft = ""
  /// 开会前在首页入口卡上填的客户 / 项目(owner 2026-09-21 批的首页参考稿:开会前就知道
  /// 这场是谁的,原来只能进会议库事后补)。开会成功后写进这场的 meeting.json,随即清空。
  @State var meetingClientDraft = ""
  @State var meetingProjectDraft = ""
  /// 废弃进行中:先回首页、后台再删,这段时间首页不能再把这一场画成「正在记录」。
  @State var isDiscardingMeeting = false
  @State var meetingTitle = "会议"
  @State var scrollRequest: UUID?
  @State private var transcriptPresentation: LiveTranscriptPresentationState
  /// 会中转写是不是单独一列，由排布层回报。
  @State private var isTranscriptBeside = false

  @AppStorage(TextScale.defaultsKey) private var textScaleRawValue = TextScale.standard.rawValue
  /// 语言错配提示(P2-b):速记检测语言与所选不符时置为检测语言,首中即定格,
  /// 不随后续片段反复横跳;换场清零。
  @State var languageMismatch: MeetingLanguage?
  @State var lowRecognition = LowRecognitionNoticeState()
  /// 「本场忽略」或已切换后,本场不再提示;换场清零。
  @State var isLanguageMismatchDismissed = false

  /// 「闲聊中」排除状态(08-14 单):本场 meeting.json 里的**原始**排除区间。
  /// 每次写入后与换场时重读;判定不用 `ExclusionPolicy`(它归并区间),
  /// 因为「封口找最近未封口」「撤销按 id」都要归并前的记录。
  @State var exclusionRanges: [ExcludedRange] = []
  /// 排除写入失败的内联提示;走与降级细带同一视觉语言,不打断录音。
  @State var exclusionError: String?
  /// 右键排除刚加的那条，回执还在时有值。
  @State var exclusionReceipt: UUID?
  /// 「还有 N 条提示」展开了没有。刻意**不**在新提示进来时自动展开——
  /// 自动展开等于替用户决定他现在该被打断(设计系统「做成什么感觉」第 2 条)。
  @State var isShowingAllNotices = false
  /// 首行「重试」需要重新确认时用。归工作台持有：提示和弹层会在重试中收起，确认框不能跟着没了。
  @State var summaryRetryModel: MeetingLibraryModel?
  /// 散会兜底(契约硬要求):有未封口区间时,胶囊「结束记录」先弹明示选择。
  /// 顶栏与菜单的「结束会议」把这一问并进结束选择,不连着弹两个框。
  @State var isConfirmingChatClose = false
  /// 结束选择(end-meeting-choice):「结束会议」先让人选结束、废弃并删除,还是继续录。
  @State var isChoosingEndMeeting = false

  var microphonePausedAt: Date? { appCoordinator.meetingPresence?.overlayModel.microphonePausedAt }

  @State var libraryImportAction: (() -> Void)?
  @State var preparationSessionActive = false
  @State var preparationDismissed = false
  @State var preparationCapabilityID: String?

  public init(
    registry: ProviderRegistry,
    providerSettings: ProviderSettingsStore,
    recordingSession: RecordingSession,
    summaryFeed: Feed,
    appCoordinator: AppCoordinator,
    modelAssetManager: LocalModelAssetManager,
    dictionaryStore: DictionaryStore = DictionaryStore(),
    secretDigest: (any StoredSecretDigest)? = nil
  ) {
    self.registry = registry
    self.providerSettings = providerSettings
    self.recordingSession = recordingSession
    self.summaryFeed = summaryFeed
    self.appCoordinator = appCoordinator
    self.modelAssetManager = modelAssetManager
    self.secretDigest = secretDigest
    _dictionaryPane = StateObject(
      wrappedValue: DictionaryPaneModel(
        store: dictionaryStore, meetingStore: appCoordinator.meetingStore,
        harvestIgnoreStore: HarvestIgnoreStore(
          fileURL: dictionaryStore.dictionaryFileURL
            .deletingLastPathComponent().appendingPathComponent("dictionary-harvest-ignored.json"),
          conflicts: dictionaryStore.conflicts),
        rosterStore: appCoordinator.rosterPage.dependencies.store.roster, todoStore: appCoordinator.todoStore)
    )
    _transcriptPresentation = State(
      initialValue: LiveTranscriptPresentationState(
        isExpanded: UserDefaults.standard.bool(forKey: "justsaid.transcriptExpanded")
      )
    )
  }

  var textScale: TextScale { TextScale.persisted(textScaleRawValue) }

  var textScaleSelection: Binding<TextScale> {
    Binding(
      get: { textScale },
      set: {
        HangSentinel.shared.note("textScale:\($0.rawValue)")
        textScaleRawValue = $0.rawValue
      }
    )
  }

  /// G4(08-15):驾驶舱空态的相位分组,与工具栏主按钮同一口径——
  /// starting/recording/stopping = 会话活跃(空态保留「正在听…」);
  /// idle/completed/failed = 非录制(空态换「未在录制」+「开始记录」)。
  private var isSessionLive: Bool {
    switch recordingSession.phase {
    case .starting, .recording, .stopping:
      return true
    case .idle, .completed, .failed:
      return false
    }
  }

  var language: MeetingLanguage {
    get { MeetingLanguage(rawValue: languageRaw) ?? .auto }
    nonmutating set { languageRaw = newValue.rawValue }
  }

  var languageSelection: Binding<MeetingLanguage> {
    Binding(
      get: { MeetingLanguage(rawValue: languageRaw) ?? .auto },
      set: { languageRaw = $0.rawValue }
    )
  }

  /// 会中只读标签和横幅看本场开录语言。成功开录后偏好已回到 Auto,
  /// 再读偏好会把本场错当成 Auto,错配横幅和低产出文案都会跟着错。
  var languageForThisMeeting: MeetingLanguage {
    if recordingSession.phase == .recording || recordingSession.phase == .stopping,
      let active = recordingSession.currentLanguage
    {
      return active
    }
    return language
  }

  /// 录制中工具栏的语言选择:读本场语种,写入即会中切换速记语种。
  var liveLanguageSelection: Binding<MeetingLanguage> {
    Binding(
      get: { languageForThisMeeting },
      set: { switchLanguageThisMeeting(to: $0) }
    )
  }

  /// 会中切换(owner 2026-10-16)。只改本场,不写下一场的偏好:偏好成功开录后已回到 Auto。
  /// 切换前的速记是旧语种的产物,拿它判错配和低产出已经不准,本场两条横幅都收起不再出现。
  func switchLanguageThisMeeting(to newLanguage: MeetingLanguage) {
    guard recordingSession.switchLanguage(to: newLanguage) else { return }
    languageMismatch = nil
    isLanguageMismatchDismissed = true
    lowRecognition.dismiss()
  }

  /// 横幅上的切换:引擎支持就本场切;不支持只写下一场的偏好(旧行为),文案在横幅里照实说。
  func applyLanguageChoiceFromBanner(_ newLanguage: MeetingLanguage) {
    if recordingSession.canSwitchLanguageLive {
      switchLanguageThisMeeting(to: newLanguage)
    } else {
      language = newLanguage
      languageMismatch = nil
      isLanguageMismatchDismissed = true
      lowRecognition.dismiss()
    }
  }

  var currentLiveProviderID: String {
    providerSettings.bindings(for: language)
      .first(where: { $0.role == .liveTranscriber })?
      .providerID ?? LocalModelKnownIDs.qwenProvider
  }

  var visiblePreparationCapabilityID: String? {
    if let preparationCapabilityID { return preparationCapabilityID }
    return modelAssetManager.capability(forProviderID: currentLiveProviderID)
  }

  /// 准备页可见性判定。抽成纯函数是为了能被探针逐格断言:
  /// 「用户进库后不再被顶回准备页」这条只靠渲染探针点不到,过去就是在这里丢掉的。
  var isPreparationVisible: Bool {
    ModelPreparationVisibility.shouldShow(
      gate: modelAssetManager.startGate(forProviderID: currentLiveProviderID),
      isRecordingOrStarting: recordingSession.phase == .recording
        || recordingSession.phase == .starting,
      sessionActive: preparationSessionActive,
      dismissed: preparationDismissed
    )
  }

  public var body: some View {
    // 启动时若本机时区与正在用的不一致,问一次。不自作主张改——出差落地看见
    // 整个会议库的时间集体挪位是坏体验(owner 2026-09-21)。
    applyWorkspaceSheets(workspaceRoot)
      .timeZoneDriftPrompt(appCoordinator.displayTimeZone)
      // 首页给下一场填的客户、项目，不换的话一开会又写回旧名。
      .onReceive(appCoordinator.tagRename.swaps) { swap in
        if swap.movesDrafts { swap.apply(client: &meetingClientDraft, project: &meetingProjectDraft) }
      }
  }

  /// 设置是壳里的一页,不是弹窗(F2 设计:它的左边就是图标轨)。
  /// owner 2026-09-20:「点击设置之后,不应该再弹出一个框来做配置,
  /// 而是直接在原本的应用里进入设置页面。」
  /// 单独拎成一个属性:塞进 workspaceRoot 的 switch 里会把那个表达式撑到
  /// 类型检查器放弃(实测 error: unable to type-check in reasonable time)。
  private var settingsPage: some View {
    ProviderSettingsView(
      registry: registry,
      settingsStore: providerSettings,
      modelAssetManager: modelAssetManager,
      secretDigest: secretDigest,
      // 这里原来传 nil,于是「点名提醒」分区在真实 app 里是一页空白
      // (截图装置注入了所以看不出来)。coordinator 本来就持有这份偏好。
      nameAlertPreferences: appCoordinator.nameAlertPreferences,
      meetingDetectionPreferences: appCoordinator.meetingDetectionPreferences,
      displayTimeZone: appCoordinator.displayTimeZone,
      appUpdates: appCoordinator.appUpdates,
      meetingStore: appCoordinator.meetingStore,
      postMeetingTasks: appCoordinator.postMeetingTasks,
      initialSection: appCoordinator.settingsSection,
      section: $appCoordinator.settingsSection,
      recoveryRequest: $appCoordinator.recoverySettingsRequest,
      // 开始中、记录中、结束中都算:这时下载或删除本机模型会和正在用的速记引擎抢文件。
      isRecording: recordingSession.phase.isBusy,
      onDone: { appCoordinator.leaveSettings() }
    )
  }

  /// 左侧栏「名册」；内部仍叫 `.dictionary`。
  private var rosterPage: some View {
    RosterPageView(
      model: appCoordinator.rosterPage, manager: modelAssetManager,
      isRecording: recordingSession.phase.isBusy, harvestCount: dictionaryPane.actionableHarvestCount,
      dictionary: dictionaryPane.store, meetingStore: appCoordinator.meetingStore,
      harvestIgnoreStore: dictionaryPane.harvestIgnoreStore,
      onHarvestCountChange: { _ in dictionaryPane.reload() },
      onOpenRecent: { appCoordinator.openRecentHarvestMeeting(directory: $0, seconds: $1) },
      onDone: { appCoordinator.leaveDictionary() })
  }

  var workspaceRoot: some View {
    // 主导航和录制控件共用唯一图标轨，切页不改变录制生命周期。
    AppShellView(
      toggleRequest: $appCoordinator.pendingRailToggleRequest,
      onExpandedChange: { appCoordinator.isRailExpanded = $0 }
    ) {
      AppRailView(
        coordinator: appCoordinator,
        session: recordingSession,
        harvestCount: dictionaryPane.actionableHarvestCount,
        onDictionary: {
          HangSentinel.shared.note("workspace:dictionary")
          appCoordinator.showDictionary()
        },
        onSettings: {
          appCoordinator.showSettings()
        }
      ) {
        cockpitControls
      }
    } content: {
      GeometryReader { geometry in
        ZStack {
          cockpit
            .frame(width: geometry.size.width, height: geometry.size.height)
            .opacity(appCoordinator.workspaceMode == .cockpit ? 1 : 0)
            .allowsHitTesting(appCoordinator.workspaceMode == .cockpit)
            // 浮在记录框上的保存按钮会越过父层的 accessibilityHidden。
            // 只在离页时停用子树的辅助功能，回来沿用系统环境和按钮原生的命中范围。
            .transformEnvironment(\.accessibilityEnabled) { enabled in
              if appCoordinator.workspaceMode != .cockpit { enabled = false }
            }
            .accessibilityHidden(appCoordinator.workspaceMode != .cockpit)
            .keepsFocusWhileHidden(appCoordinator.workspaceMode != .cockpit)
            .excludesHiddenFindNotices(appCoordinator.workspaceMode != .cockpit)
          Group {
            switch appCoordinator.workspaceMode {
            case .home:
              HomeView(
                coordinator: appCoordinator, session: recordingSession,
                dictionaryStore: dictionaryPane.store,
                title: $meetingTitleDraft, client: $meetingClientDraft,
                project: $meetingProjectDraft, language: languageSelection,
                modelManager: modelAssetManager, preparationVisible: isPreparationVisible,
                capabilityID: visiblePreparationCapabilityID,
                discarding: isDiscardingMeeting, onStart: { startMeeting(fromHome: true) }
              ) {
                // 首页与驾驶舱/会议库共用同一个仲裁入口:以前首页自己又挂了一份路由横幅,同一条会中 issue
                // 会画两遍(2026-10-20 owner 截图:速记引擎异常上下各一条)。录音失败的红条只在失败后画,
                // 仲裁里不画它,不会重。
                NoticeStack {
                  recordingFailureBanner(edgeToEdge: false)
                  saveFailureBanner(edgeToEdge: false)
                  systemBanners()
                }
                .aboveLocalFind()
              }
            case .cockpit:
              Color.clear.allowsHitTesting(false)
            case .library:
              library
            case .settings:
              settingsPage
            case .dictionary:
              rosterPage
            case .todos:
              TodoDestinationView(
                coordinator: appCoordinator,
                recordingSession: recordingSession,
                dictionaryStore: dictionaryPane.store
              )
            }
          }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .modifier(LocalFindOverlay(
          coordinator: appCoordinator,
          recording: isSessionLive ? recordingSession.currentMeetingDirectory?.standardizedFileURL : nil))
      }
    }
    .modifier(RecordingWaveLayer(
      request: $wave, slot: $lastWaveSlot, mode: appCoordinator.workspaceMode, session: recordingSession))
    .onChange(of: appCoordinator.workspaceMode) { _, _ in
      dictionaryPane.reload()
      exclusionReceipt = nil
    }
    .environment(\.textScale, textScale)
    .environment(\.minutesUsesChatGPTPlan, providerSettings.usesChatGPTPlan(for: .minutes))
    .environment(
      \.llmRecoveryServices,
      LLMRecoveryServices(settings: providerSettings) { request in
        appCoordinator.showRecoverySettings(request)
      }
    )
    .environment(appCoordinator.rosterPage)
    .environment(\.openStorageSettings) { appCoordinator.showSettings(section: .providers) }
    // 单场转写动作的投影读当前默认方式与云端就绪(票 07);「重新检查」只读就绪缓存外的非交互查询。
    .environment(\.postMeetingTranscriptionSettings, transcriptionSettings)
    .environment(\.recheckCloudTranscription) { [providerSettings] in
      providerSettings.refreshCloudTranscriptionReadiness()
    }
    .background(
      WindowAccessor { window in
        // 会中呈现宿主在 AppCoordinator 上,登记窗口时一并更新前后台观察。
        appCoordinator.registerMainWindow(window)
        appCoordinator.enforceMainWindowMinSize()
      }
    )
    .opensWithoutEditing()
    .onChange(of: transcriptPresentation.isExpanded) { _, expanded in
      isTranscriptExpanded = expanded
    }
    .onChange(of: recordingSession.currentMeetingDirectory) { _, directory in
      transcriptPresentation.resetForMeeting()
      scrollRequest = nil
      languageMismatch = nil
      isLanguageMismatchDismissed = false
      lowRecognition = LowRecognitionNoticeState()
      displayEchoFilter.reset()
      displaySegments =
        displayEchoFilter.removeEcho(
          from: recordingSession.liveSegments
        ).segments
      // 补充记录的归属和 onAppear、相位监听同一套规则(票 02 规则表切换规则 4)。
      notesController.sync(
        phase: recordingSession.phase, directory: directory,
        meetingID: recordingSession.currentMeetingID)
      reloadExclusionState()
    }
    // 录音起点由 Core 发布，界面只跟随：这样无论从主窗还是菜单栏开录，
    // 笔记时间戳与「标记」窗口都对得上（实测 bug：菜单栏开录时全部落在 00:00）。
    .onChange(of: recordingSession.startedAt) { _, startedAt in
      guard startedAt != nil else { return }
      bindNotesMeetingClock()
    }
    .onChange(of: recordingSession.liveSegments) { _, segments in
      // 总结 ingest 由应用级呈现宿主持有(主窗关闭时也不断),这里只做显示过滤与提示。
      displaySegments = displayEchoFilter.removeEcho(from: segments).segments
      if recordingSession.phase == .recording,
        !isLanguageMismatchDismissed,
        languageMismatch == nil,
        // R4:Auto 下没有选择可错配,错配横幅只对中/英手动选择生效(低产出同样,见
        // `LowRecognitionNoticeState`)。看本场开录语言,不看已复位的偏好。
        languageForThisMeeting != .auto,
        let detected = LanguageMismatchBanner.detectMismatch(
          selected: languageForThisMeeting,
          segments: segments
        )
      {
        languageMismatch = detected
      }
      // 不锁存:每次重算,出字够了自动收起(Shaobo 2026-12-10 item 64)。
      if recordingSession.phase == .recording {
        lowRecognition.update(
          selected: languageForThisMeeting,
          segments: segments,
          hasLanguageMismatch: languageMismatch != nil
        )
      }
    }
    .onChange(of: recordingSession.phase) { _, phase in
      // 准备中、开会失败、停止、废弃都按同一套规则定右栏;已确认结束的那一场保持收尾只读。
      notesController.sync(
        phase: phase, directory: recordingSession.currentMeetingDirectory,
        meetingID: recordingSession.currentMeetingID)
      if phase == .recording {
        // 由会议检测提醒开始的记录（有来源 App）在后台开始：只把内容切到驾驶舱，不把主窗弹到前台。
        if recordingSession.sourceApp != nil {
          appCoordinator.selectCockpit()
        } else {
          appCoordinator.showCockpit()
        }
        displayEchoFilter.reset()
        displaySegments =
          displayEchoFilter.removeEcho(
            from: recordingSession.liveSegments
          ).segments
      }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: .justSaidPostMeetingRecovered)
    ) { notification in
      guard
        let directory = notification.userInfo?["directory"] as? URL,
        let notice = notification.userInfo?["notice"] as? String,
        let feed = summaryFeed as? LiveSummaryFeed
      else { return }
      feed.reconcilePostMeetingRecovery(directory: directory, notice: notice)
    }
    .task { await observeVoiceprintNames() }
    .onAppear {
      appCoordinator.tagRename.dictionary = dictionaryPane.store
      appCoordinator.registerRecordingSession(recordingSession)
      // 会中呈现(点名检测、摘要桥接、悬浮载体)只安装一次,主窗重建时是空操作。
      appCoordinator.installMeetingPresence(
        recordingSession: recordingSession,
        summaryFeed: summaryFeed
      )
      // 菜单栏、App 菜单的「结束会议」与顶栏按钮弹同一个结束选择;
      // 胶囊「结束记录」走直接结束(含闲聊未封口兜底),不再叠一层选择。
      appCoordinator.registerRequestStartMeetingHandler { startMeeting() }
      appCoordinator.registerRequestEndMeetingChoiceHandler { requestEndMeeting() }
      appCoordinator.registerRequestEndMeetingHandler { endMeetingClosingChatIfNeeded() }
      // 会议提醒胶囊「废弃」:弹与工具栏「废弃」同一个确认。
      appCoordinator.registerRequestDiscardMeetingHandler { isConfirmingDiscard = true }
      // 菜单栏「标记重点」(G9/F-C7)同模式:主窗在,就把右栏同一入口
      // beginMark 注册出去;主窗关闭期间的菜单点击由 AppCoordinator 挂起,
      // 此处注册后异步补发(补发在 onAppear 整段跑完之后,状态已装载)。
      appCoordinator.registerRequestMarkHandler { notesController.beginMark() }
      appCoordinator.registerRequestToggleChatHandler { toggleChatExclusion() }
      appCoordinator.registerFinishPausedMeetingHandler { await finishPausedMeetingForNewMeeting() }
      if (recordingSession.phase == .recording || recordingSession.phase == .stopping)
        && !appCoordinator.hasPendingLibraryCommand
      {
        // 只选驾驶舱内容;窗口唤起属于外部入口,挂载时唤起会把关闭后仍被持有的旧主窗前置。
        appCoordinator.selectCockpit()
      }
      displaySegments =
        displayEchoFilter.removeEcho(
          from: recordingSession.liveSegments
        ).segments
      // 菜单栏开录 + 主窗后开的情况下，onChange 早已错过；出现时补一次绑定，
      // 否则这一场的笔记又会没有落盘目标、时间戳又会归零。
      if recordingSession.startedAt != nil {
        bindNotesMeetingClock()
      }
      // 补充记录只跟进行中的这一场(含整场暂停):同一场重开时是空操作;
      // 主窗关着时散会或废弃,这里摘掉上一场的列表和写入者;主窗发起收尾以后才关窗的仍是收尾只读。
      notesController.sync(
        phase: recordingSession.phase, directory: recordingSession.currentMeetingDirectory,
        meetingID: recordingSession.currentMeetingID)
      if recordingSession.currentMeetingDirectory != nil {
        reloadExclusionState()
      }
      // 只捕获 feed:控制器归应用级持有,捕获整个视图会让关掉的主窗放不掉。
      notesController.markDistillationHandler = { [summaryFeed] markID, start, end in
        try await summaryFeed.distillMark(id: markID, from: start, to: end)
      }
      // 本地模型检查只由 App 启动那一次负责:这里再发一次会让整包 1.2 GB 被并发重算两遍。
    }
    .onDisappear {
      // 主窗关闭后:菜单栏与 App 菜单的「结束会议」挂起请求、重开主窗后补发结束选择;
      // 胶囊「结束记录」退回直接结束路由(有无未封口闲聊分流,见 installEndMeetingRoute);
      // 「标记重点」挂起补发。
      appCoordinator.registerRequestStartMeetingHandler(nil)
      appCoordinator.registerRequestEndMeetingChoiceHandler(nil)
      appCoordinator.registerRequestEndMeetingHandler(nil)
      appCoordinator.registerRequestDiscardMeetingHandler(nil)
      appCoordinator.registerRequestMarkHandler(nil)
      appCoordinator.registerRequestToggleChatHandler(nil)
      appCoordinator.registerFinishPausedMeetingHandler(nil)
      appCoordinator.registerLibraryCommandHandlers(importRecording: nil, rescan: nil)
    }
    .onChange(of: appCoordinator.pendingSettingsRequest) { _, pending in
      // 菜单 ⌘,/「设置…」(批4):路由到主窗唯一的设置 sheet。
      guard pending else { return }
      appCoordinator.showSettings()
      appCoordinator.pendingSettingsRequest = false
    }
    .onChange(of: appCoordinator.pendingChapterDirectoryRequest) { _, pending in
      // 菜单 ⌘K(批1):路由到当前 chrome 上那颗章节按钮的 popover。
      guard pending else { return }
      isShowingChapterDirectory = true
      appCoordinator.pendingChapterDirectoryRequest = false
    }
    .onAppear {
      // 无主窗按 ⌘,:菜单命令 openWindow 重开主窗,新视图挂载后在这里消费挂起请求
      //(onChange initial 不触发,漏了这步就是「窗开了、设置不弹」)。
      // 真机实测:首帧内直接切模式会被 SwiftUI 静默丢弃(窗口尚未就绪),
      // 推迟一拍再弹。
      if appCoordinator.pendingSettingsRequest {
        appCoordinator.pendingSettingsRequest = false
        DispatchQueue.main.async {
          appCoordinator.showSettings()
        }
      }
      if appCoordinator.pendingChapterDirectoryRequest {
        appCoordinator.pendingChapterDirectoryRequest = false
        DispatchQueue.main.async {
          isShowingChapterDirectory = true
        }
      }
    }

  }

  /// 主工作台永久挂在窗口根部，⌘L 只切换这里的内容。录音、总结、笔记和缩略窗的
  /// 生命周期监听都留在外层，因此浏览会议库不会暂停任何一条录制链路。
  ///
  /// 工作台持有录音和转写意图。小结、回看和原话共享一列，右侧保持可编辑。
  private var cockpit: some View {
    VStack(spacing: 0) {
      cockpitToolbar.aboveLocalFind()
      recordingFailureBanner(edgeToEdge: true).aboveLocalFind()
      saveFailureBanner(edgeToEdge: true).aboveLocalFind()
      SummaryPaneView(
        feed: summaryFeed,
        notesController: notesController,
        scrollRequest: $scrollRequest,
        onSaveSourceAsNote: {
          notesController.addSourceQuote($0, speakerLabels: recordingSession.liveSpeakerLabels)
        },
        onJumpToTranscript: showTranscript,
        onExcludeBullet: canWriteExclusions ? { excludeBullet($0) } : nil,
        onExcludeTopic: canWriteExclusions ? { excludeTopic($0) } : nil,
        // G4:空态两态切换;「开始记录」复用既有 startMeeting 入口,不新造开始路径。
        isSessionLive: isSessionLive,
        isPaused: recordingSession.sleepPause != nil,
        transcriptPresentation: $transcriptPresentation,
        transcriptSegments: displaySegments,
        transcriptSpeakerLabels: recordingSession.liveSpeakerLabels,
        transcriptExcludedRanges: exclusionRanges,
        transcriptSleepPauses: recordingSession.sleepPauses,
        onMarkChatFrom: canWriteExclusions ? { markChatExcluded(from: $0) } : nil,
        onRemoveExclusion: canWriteExclusions ? { removeExclusion(id: $0) } : nil,
        meetingQA: MeetingQAHost(
          settings: providerSettings,
          meetingDirectory: recordingSession.currentMeetingDirectory,
          meetingID: recordingSession.currentMeetingID, notesController: notesController,
          meetingElapsed: { [weak session = recordingSession] in
            guard let session, session.startedAt != nil else { return nil }
            return session.meetingElapsed(at: Date())
          },
          onOpenMeeting: { appCoordinator.openLibrary(focus: $0, from: .cockpit) },
          focusSource: { [weak session = recordingSession] in
            guard let session, session.phase == .recording, session.sleepPause == nil,
              let id = session.currentMeetingID, let directory = session.currentMeetingDirectory
            else { return nil }
            return MeetingFocusSource(
              directory: directory.standardizedFileURL, meetingID: id,
              elapsed: session.meetingElapsed(at: Date()), segments: session.liveSegments,
              speakerLabels: session.liveSpeakerLabels)
          }, isShown: appCoordinator.workspaceMode == .cockpit),
        transcriptActions: AnyView(chatButton),
        receipt: exclusionReceiptView.map { AnyView($0) },
        onSplitsChange: { isTranscriptBeside = $0 }
      )
        // 溯源弹层的引文和转写一样写「发言人 N」(local-speaker-diarization 票 06)。
        .environment(\.liveSpeakerLabels, recordingSession.liveSpeakerLabels)
        .environment(\.liveReferenceNames, recordingSession.voiceprintReferences)
        .environment(\.voiceprintSession, VoiceprintMode.current.includesAcquaintances ? recordingSession : nil)
        .environment(\.liveTranscriptListening, isSessionLive && recordingSession.sleepPause == nil)
        .modifier(MeetingCallLightSource(
          coordinator: appCoordinator, alerts: appCoordinator.meetingPresence?.nameAlerts,
          live: recordingSession.phase == .recording && recordingSession.sleepPause == nil))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      if let summaryRetryModel {
        Color.clear
          .modifier(TranscriptionConfirmationDialog(model: summaryRetryModel, detailed: false))
          .onDisappear { summaryRetryModel.cancelViewScopedWork() }
      }
    }
  }

  var transcriptionSettings: PostMeetingTranscriptionSettings {
    PostMeetingTranscriptionSettings(
      settings: providerSettings, assets: modelAssetManager,
      localModelsReady: modelAssetManager.startGate(forProviderID: LocalModelKnownIDs.qwenProvider) == .ready)
  }

  private var cockpitControls: some View {
    CockpitRailControls(
      recordingSession: recordingSession,
      transcriptPresentation: Binding(
        get: { transcriptPresentation },
        set: {
          transcriptPresentation = $0
          appCoordinator.showCockpit()
        }),
      isShowingChapterDirectory: $isShowingChapterDirectory,
      chapterTopics: summaryFeed.topics,
      chapterNowCoveredLabel: summaryFeed.now.coveredUntilLabel,
      onSelectChapter: {
        // 上下排时收起转写给分段让地方；左右分时它不挡，收了反而整列横跳。
        if !isTranscriptBeside { transcriptPresentation.close() }
        appCoordinator.showCockpit()
        scrollRequest = $0
      },
      onReturnToMeeting: { appCoordinator.showCockpit() },
      isSelected: appCoordinator.workspaceMode == .cockpit,
      language: railLanguage,
      onOpenSettings: { appCoordinator.showSettings(section: .nameAlert) },
      nameAlertPreferences: appCoordinator.nameAlertPreferences,
      nameAlertSession: appCoordinator.meetingPresence?.nameAlerts,
      onJumpToTranscript: showTranscript
    )
    .environment(\.liveReferenceNames, recordingSession.voiceprintReferences)
  }

  private func libraryNotices(_ place: LibraryNoticePlace) -> some View {
    // 会议页只画自己那一场的录音失败。没开起来的那次没有会议身份，会议页都不画。
    let showsFailure =
      switch place {
      case .list: true
      case .meeting(let id): id != nil && id == recordingSession.currentMeetingID
      }
    return NoticeStack {
      if showsFailure { recordingFailureBanner(edgeToEdge: false) }
      saveFailureBanner(edgeToEdge: false)
      systemBanners()
      if let nameAlerts = appCoordinator.meetingPresence?.nameAlerts {
        NameAlertLibraryStrip(session: nameAlerts)
      }
    }
    .aboveLocalFind()
  }

  /// 从问答来源打开的往期会回会中；那场会已经结束，就回会议库。
  private var meetingReturn: MeetingReturn {
    let origin = appCoordinator.meetingOrigin
    return origin == .cockpit && !recordingSession.phase.isBusy ? .library : origin
  }

  private var library: some View {
    MeetingLibraryView(
      meetingStore: appCoordinator.meetingStore,
      focus: appCoordinator.openedMeetingDirectory,
      recordingSession: recordingSession,
      postMeetingTasks: appCoordinator.postMeetingTasks,
      dictionaryStore: dictionaryPane.store,
      selectedMeetingID: $appCoordinator.librarySelectedMeetingID,
      selectedTab: $appCoordinator.librarySelectedTab,
      listScrollPosition: $appCoordinator.libraryListScrollPosition,
      tabScrollOffsets: Binding(
        get: { appCoordinator.libraryTabScrollOffsets },
        set: { appCoordinator.libraryTabScrollOffsets = $0 }
      ),
      globalSearchQuery: $appCoordinator.libraryGlobalSearchQuery,
      grouping: $appCoordinator.libraryGrouping,
      queueFilter: $appCoordinator.libraryQueueFilter,
      filters: $appCoordinator.libraryFilterSelection,
      showsFilterPanel: $appCoordinator.showsLibraryFilterPanel,
      onMeetingPageChange: { appCoordinator.openedMeetingDirectory = $0 },
      onChromeActionsReady: { importRecording, reload in
        libraryImportAction = importRecording
        appCoordinator.registerLibraryCommandHandlers(
          importRecording: importRecording, rescan: reload)
      },
      // 上次扫盘的列表先画出来,后台照常重扫(见 AppCoordinator.libraryItemsCache)。
      initialMeetings: appCoordinator.libraryItemsCache,
      onSnapshot: { [appCoordinator] items in appCoordinator.libraryItemsCache = items },
      transcriptJumpSeconds: appCoordinator.libraryOpensTranscript
        ? appCoordinator.libraryTranscriptSeconds : nil,
      opensSourceTranscript: appCoordinator.libraryOpensTranscript
        && appCoordinator.libraryTranscriptSeconds == nil,
      transcriptJumpLineKey: appCoordinator.libraryTranscriptLineKey,
      onTranscriptJumpSettled: { [appCoordinator] in appCoordinator.clearLibraryJump() },
      returnTarget: meetingReturn,
      onReturn: { [appCoordinator] in appCoordinator.returnFromMeeting(to: $0) },
      deletedMeetingLedger: appCoordinator.deletedMeetings,
      todoPage: appCoordinator.todoPage,
      onShowTodos: { appCoordinator.showTodos() }
    )
    .listHeader { libraryToolbar() }
    .emptyActions { libraryToolbar(isEmptyLibrary: true) }
    .notices { libraryNotices($0) }
    .savesNotes(with: notesController)
    .meetingTrail($appCoordinator.meetingTrail)
    .environment(appCoordinator.meetingPageMemory)
    .environment(appCoordinator.tagRename)
    .environment(appCoordinator.tagInbox)
    .environment(\.voiceprintTrialBusy, recordingSession.phase.isBusy || modelAssetManager.isBusy)
    .id(appCoordinator.libraryRefreshGeneration)
  }

  /// 排除入口只在「有一场可写的会议」时挂载:没有目录就没有 meeting.json 可写,
  /// 菜单挂上去也是点了没反应的死入口。
  var canWriteExclusions: Bool {
    currentMeetingPaths() != nil
  }

  // MARK: - Actions

  func startMeeting(fromHome: Bool = false) {
    HangSentinel.shared.note("meeting-start:requested")
    let trimmedTitle = meetingTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    meetingTitle = trimmedTitle.isEmpty ? "会议" : trimmedTitle
    let bindings = providerSettings.bindings(for: language)
    let providerID =
      bindings.first(where: { $0.role == .liveTranscriber })?.providerID
      ?? LocalModelKnownIDs.qwenProvider
    let title = meetingTitle
    let selectedLanguage = language
    let decision = modelAssetManager.startGate(forProviderID: providerID)
    if case .waitForLocalCheck = decision {
      Task {
        await modelAssetManager.refresh()
        continueStartMeeting(
          fromHome: fromHome, title: title,
          language: selectedLanguage,
          providers: bindings,
          providerID: providerID
        )
      }
      return
    }
    applyStartGate(
      decision,
      fromHome: fromHome, title: title,
      language: selectedLanguage,
      providers: bindings
    )
  }

  private func continueStartMeeting(
    fromHome: Bool, title: String,
    language: MeetingLanguage,
    providers: [RoleProviderBinding],
    providerID: String
  ) {
    applyStartGate(
      modelAssetManager.startGate(forProviderID: providerID),
      fromHome: fromHome, title: title,
      language: language,
      providers: providers
    )
  }

  private func applyStartGate(
    _ decision: LocalModelStartGateDecision,
    fromHome: Bool, title: String,
    language: MeetingLanguage,
    providers: [RoleProviderBinding]
  ) {
    switch decision {
    case .ready, .systemManaged:
      HangSentinel.shared.note("meeting-start:allowed")
      preparationSessionActive = false
      let client = meetingClientDraft
      let project = meetingProjectDraft
      // 录音中电脑睡眠、整场暂停着:先按「结束记录」收掉暂停的那一场(结束在睡前、会后处理照常),
      // 再开新的一场。未封口的闲聊按结束选择的默认动作封口,不另弹框。
      let endsSleepPausedMeeting =
        recordingSession.phase == .recording && recordingSession.sleepPause != nil
      let canStart =
        recordingSession.phase == .idle || recordingSession.phase == .completed
        || recordingSession.phase == .failed || endsSleepPausedMeeting
      // Pro 模式:开会不等、不检查,按开关与 Pro 模型的本机快照定一次(菜单栏与 ⌘R 也走这里)。
      let livePro = modelAssetManager.liveProPlan(
        proModeEnabled: providerSettings.liveProModeEnabled,
        liveProviderID: providers.first(where: { $0.role == .liveTranscriber })?.providerID
          ?? LocalModelKnownIDs.qwenProvider)
      Task {
        // 结束暂停那场到新会议进 starting 之间,进行中的通话不闪开始提醒。
        let detection = endsSleepPausedMeeting ? appCoordinator.meetingDetection : nil
        detection?.beginStartingElsewhere()
        defer { detection?.endStartingElsewhere() }
        if endsSleepPausedMeeting { await finishPausedMeetingForNewMeeting() }
        // 只认这次调用自己开成的会议:等收尾期间别的入口(⌘R、通话提醒)可能已经开了一场,
        // 这次 start 被相位门挡回,那场的语言偏好、标签和首页草稿都不归这里管(agent-reliability 票 29)。
        let opened = await recordingSession.start(
          title: title, language: language, providers: providers, livePro: livePro)
        guard opened else { return }
        // start 返回成功才属于本次首页操作。切页仍由 phase 触发，录音和计时不等动画。
        if fromHome, appCoordinator.workspaceMode == .home, recordingSession.canAnimateWave,
          let id = recordingSession.currentMeetingID
        {
          wave = .opening(id)
        }
        if canStart {
          appCoordinator.resetMeetingLanguagePreference(defaults: .standard)
          // 参数 language 是本场开录语言。这里写的是偏好绑定,选择器跟着回到 Auto。
          self.language = .auto
        }
        applyStartTags(client: client, project: project)
        // 草稿只服务「下一场」:开会成功就清空。原来从不清空,于是下一场会默认带着上一场的
        // 名字,废弃一场之后首页输入框里还留着那场的名字(2026-09-21 实机验收 build 860 发现)。
        // 录制中驾驶舱顶栏改名走的是另一个值(meetingTitle),清这里不会动到正在录的这场。
        // 开会失败(权限、设备)时不清,人不用再打一遍。
        meetingTitleDraft = ""
        meetingClientDraft = ""
        meetingProjectDraft = ""
      }
    case .waitForLocalCheck:
      preparationDismissed = false
      preparationSessionActive = true
      appCoordinator.showHome()
    case .showPreparation(let capabilityID):
      HangSentinel.shared.note("meeting-start:blocked-preparation")
      preparationCapabilityID = capabilityID
      preparationDismissed = false
      preparationSessionActive = true
      appCoordinator.showHome()
    case .configurationFailed:
      HangSentinel.shared.note("meeting-start:blocked-config")
      preparationDismissed = false
      preparationSessionActive = true
      appCoordinator.showHome()
    }
  }

  /// 所有溯源入口写入同一个具有独立身份的定位命令。
  /// 补充记录与「标记」的时刻按会议时钟记(扣掉睡眠暂停),起点由 Core 发布。
  private func bindNotesMeetingClock() {
    let session = recordingSession
    notesController.bindMeetingClock { [weak session] date in
      session?.meetingElapsed(at: date) ?? 0
    }
  }

  private func showTranscript(at elapsed: TimeInterval) {
    transcriptPresentation.show(at: elapsed)
  }

  /// 把开会前填的客户 / 项目写进刚建好的这一场。走 `MeetingStore.updateTags`:
  /// 它在进程级的元数据锁里读改写 meeting.json,录制会话自己写状态与暂停区间也走同一把锁
  /// (`mutateMetadata`),所以开会后补写不会和它互相覆盖。
  /// 写失败不拦开会——标签事后能在会议库里补——但要留痕,不能悄悄丢。
  private func applyStartTags(client: String, project: String) {
    let trimmedClient = client.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedClient.isEmpty || !trimmedProject.isEmpty,
      let directory = recordingSession.currentMeetingDirectory
    else { return }
    do {
      try appCoordinator.meetingStore.updateTags(
        client: trimmedClient.isEmpty ? nil : trimmedClient,
        project: trimmedProject.isEmpty ? nil : trimmedProject,
        at: MeetingPaths(directory: directory))
      HangSentinel.shared.note("meeting-start:tags-saved")
    } catch {
      HangSentinel.shared.note("meeting-start:tags-failed \(error.localizedDescription)")
    }
  }

  /// 废弃并结束(T15)。顺序要紧:先让总结引擎放弃本场(停两级任务、不落速记纪要、
  /// 撤掉排队中的会后处理),再停采集并删目录——反过来会有在飞的慢通道把 summary-history
  /// 重新写回刚删掉的目录。
  func discardMeeting() {
    // 废弃完要离开驾驶室(owner 2026-09-21:「废弃完了之后页面还留在这里很奇怪」)。
    // 去**首页**不是会议库:这场会连同录音已经删掉,会议库里根本没有它,
    // 把人送过去是让他找一场不存在的会。和 `endMeeting()` 正好成一对——
    // 结束有东西可看,去库里并聚焦那场;废弃没东西可看,回首页从头开始。
    // 而且轨上那几格(`CockpitRailControls`)本来就 `if isSessionActive`,
    // 废弃之后整条控件消失,留在驾驶室就是一间空屋子。
    // 同步先走,再让删除在后台跑:人不该盯着删完才走。
    isDiscardingMeeting = true
    // 确认废弃这一刻起补充记录就不再接收,不经过收尾只读(票 02 规则表切换规则 2)。
    notesController.confirmDiscard(
      directory: recordingSession.currentMeetingDirectory,
      meetingID: recordingSession.currentMeetingID)
    appCoordinator.showHome()
    summaryFeed.abandon()
    Task {
      await recordingSession.discardCurrentMeeting()
      // 票 25:废弃在等完备度落盘时相位已经是 idle,这期间可能已开了新的一场;
      // 按当前相位和这一场的身份重定右栏,不摘掉新的一场。
      notesController.sync(
        phase: recordingSession.phase, directory: recordingSession.currentMeetingDirectory,
        meetingID: recordingSession.currentMeetingID)
      isDiscardingMeeting = false
    }
  }

  func endMeeting() {
    // 只记录确认时可见的电平。实际停录、保存和导航照原顺序执行。
    if appCoordinator.workspaceMode == .cockpit, recordingSession.canAnimateWave,
      let id = recordingSession.currentMeetingID
    {
      wave = .stopping(id)
    }
    // 确认结束这一刻起右栏收尾只读,不等相位变化(票 02 规则表切换规则 2)。
    notesController.beginClosing(
      directory: recordingSession.currentMeetingDirectory,
      meetingID: recordingSession.currentMeetingID)
    let sleepEndOrigin = appCoordinator.takeSleepEndOrigin()
    // 同步计数:醒来提问据此判断封口确认框是不是因为结束才收起的。
    appCoordinator.beginFinishingMeeting()
    Task {
      defer { appCoordinator.endFinishingMeeting() }
      await finishMeeting(sleepEndOrigin: sleepEndOrigin, opensLibrary: true)
    }
  }

  /// 整场暂停中开新会议:先按「结束记录」收掉暂停的那一场(结束在暂停那一刻、会后处理照常、不跳会议库)。
  /// 未封口的闲聊按结束选择的默认动作封口在暂停点,不另弹框。首页与会议检测开始提醒共用。
  func finishPausedMeetingForNewMeeting() async {
    guard recordingSession.phase == .recording, recordingSession.sleepPause != nil else { return }
    dismissMeetingConfirmations()
    if openChatRange != nil { closeChatExclusion() }
    notesController.beginClosing(
      directory: recordingSession.currentMeetingDirectory,
      meetingID: recordingSession.currentMeetingID)
    appCoordinator.beginFinishingMeeting()
    await finishMeeting(sleepEndOrigin: .newMeeting, opensLibrary: false)
    appCoordinator.endFinishingMeeting()
  }

  /// 结束这一场:停录 → 补充记录落盘 → 启动会后处理。`opensLibrary` 为 false 时不跳会议库
  /// (电脑睡眠暂停中开新会议:先这样收掉暂停的那一场,再开新的)。
  /// 调用方负责 `beginFinishingMeeting` / `endFinishingMeeting` 成对计数。
  func finishMeeting(sleepEndOrigin: SleepPauseEndOrigin, opensLibrary: Bool) async {
    await recordingSession.stop(sleepEndOrigin: sleepEndOrigin)
    let completedDirectory = recordingSession.currentMeetingDirectory
    let completedMeetingID = recordingSession.currentMeetingID
    // 暂存的会后输入按路径存,同一路径以后可能属于下一场(票 14「暂存的会后输入归谁」)。
    // 目录还在时固定标准化键(删掉以后 /private 前缀不再被折叠);stop 前后各读一次标识,变了才是本次暂存的。
    let inputDirectory = completedDirectory?.standardizedFileURL
    summaryFeed.ingest(recordingSession.liveSegments, speakerLabels: recordingSession.liveSpeakerLabels)
    let canRunPostMeeting = recordingSession.phase == .completed
    let inputBefore = summaryFeed.pendingPostMeetingInputID(for: inputDirectory)
    summaryFeed.stop(runPostMeeting: false)
    let inputAfter = summaryFeed.pendingPostMeetingInputID(for: inputDirectory)
    let stashedInput = inputAfter != inputBefore ? inputAfter : nil
    guard canRunPostMeeting else {
      if let stashedInput {
        summaryFeed.discardPostMeetingProcessing(for: inputDirectory, stashedInput: stashedInput)
      }
      // 停止失败:这一场直接到空,不跳会议库。
      notesController.concludeClosing(directory: completedDirectory, meetingID: completedMeetingID)
      return
    }
    if let completedDirectory {
      // 按这一场的身份等已接收的写入结束(下一场是否已开始都要等),右栏仍是这一场才清空。
      await notesController.finishClosing(directory: completedDirectory, meetingID: completedMeetingID)
    }
    // 等补充记录落盘期间这一场可能已被删掉、同一路径又开了新的一场(票 14):
    // 目录里 meeting.json 的身份仍是这一场才启动,且只消费本次暂存的那一份;
    // 身份不符时只丢本次的那一份,路径上已是下一场的输入就不动。
    if let completedDirectory, let completedMeetingID,
      (try? MeetingIdentity.verify(directory: completedDirectory, expected: completedMeetingID)) != nil
    {
      summaryFeed.startPostMeetingProcessing(for: inputDirectory, stashedInput: stashedInput)
    } else if let stashedInput {
      summaryFeed.discardPostMeetingProcessing(for: inputDirectory, stashedInput: stashedInput)
    }
    // 等补充记录落盘期间相位已是 completed,可能已经开了(或正在开)新的一场:
    // 那时当前目录已不是这场,留在新会议,不跳去上一场的会议库(agent-reliability 票 29)。
    // 只在当前会议仍是这一场(同一身份,不只是同一路径)时才跳。
    if opensLibrary, recordingSession.currentMeetingDirectory == completedDirectory,
      recordingSession.currentMeetingID == completedMeetingID
    {
      if let id = completedMeetingID, wave == .stopping(id), appCoordinator.workspaceMode == .cockpit {
        wave = .leaving(id)
      }
      appCoordinator.openLibrary(focus: completedDirectory)
    }
  }
}

/// 工具栏里的会议内容阅读缩放。它只改 `TextScale` 选择，不从环境读取字号，
/// 因此控件自身不会跟着会议正文一起放大。
public struct ContentScaleControl: View {
  @Binding private var selection: TextScale

  public init(selection: Binding<TextScale>) {
    _selection = selection
  }

  public var body: some View {
    HStack(spacing: 0) {
      Button {
        if let previous = selection.previous { selection = previous }
      } label: {
        stepLabel("A−")
      }
      .help("缩小会议内容")
      .disabled(selection.previous == nil)
      .accessibilityLabel("缩小会议内容，当前 \(selection.displayName)")
      .runtimeAccessibilityIdentifier("toolbar.content-scale.decrease")

      Menu {
        ForEach(TextScale.allCases) { candidate in
          MenuChoice(candidate.displayName, isCurrent: candidate == selection) { selection = candidate }
        }
      } label: {
        // 单独设在数字上，切换 100%、110% 等档位时不会挤动右侧按钮。
        Text(selection.displayName)
          .font(Tokens.V1.Text.meta.font.weight(.medium).monospacedDigit())
          .frame(minWidth: Tokens.V1.Size.controlLg, minHeight: Tokens.V1.Size.controlSm)
          .contentShape(Rectangle())
      }
      .menuStyle(.button)
      .buttonStyle(IconHoverButtonStyle(base: Tokens.V1.Color.ink2, hover: Tokens.V1.Color.ink))
      .menuIndicator(.hidden)
      .accessibilityLabel("会议内容字号，当前 \(selection.displayName)，可直接选择")
      .runtimeAccessibilityIdentifier("toolbar.content-scale.value")

      Button {
        if let next = selection.next { selection = next }
      } label: {
        stepLabel("A+")
      }
      .help("放大会议内容")
      .disabled(selection.next == nil)
      .accessibilityLabel("放大会议内容，当前 \(selection.displayName)")
      .runtimeAccessibilityIdentifier("toolbar.content-scale.increase")
    }
    .buttonStyle(IconHoverButtonStyle(base: Tokens.V1.Color.ink2, hover: Tokens.V1.Color.ink))
    .padding(.horizontal, Tokens.V1.Space.s2xs)
    .frame(height: Tokens.V1.Size.control)
    .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .fixedSize()
    .runtimeAccessibilityIdentifier("toolbar.content-scale")
  }

  private func stepLabel(_ label: String) -> some View {
    Text(label)
      .font(Tokens.V1.Text.meta.font.weight(.medium))
      .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
      .contentShape(Rectangle())
  }
}

extension View {
  /// 一直挂着、只改透明度的页：看不见时 Tab 走不进去，正在编辑的也先放开；再看见时焦点和选中的字放回原处。
  /// 不用 `disabled`：那会连这一页上注册的快捷键（⌥⌘M）一起停掉。
  fileprivate func keepsFocusWhileHidden(_ hidden: Bool) -> some View {
    // 不给任何交互：看得见时这一层自己不成为焦点，里面的控件照常；看不见时整棵都不参与。
    focusable(!hidden, interactions: [])
      .background(HiddenPageFocus(isHidden: hidden).allowsHitTesting(false))
  }
}

private struct HiddenPageFocus: NSViewRepresentable {
  let isHidden: Bool

  func makeNSView(context: Context) -> FocusView { FocusView() }
  func updateNSView(_ view: FocusView, context: Context) { view.setPageHidden(isHidden) }

  final class FocusView: NSView {
    private var isPageHidden = false
    private weak var remembered: NSView?
    private var selection: NSRange?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setPageHidden(_ hidden: Bool) {
      guard hidden != isPageHidden else { return }
      isPageHidden = hidden
      hidden ? release() : restore()
    }

    /// 这时页面刚换，窗口的焦点还在原来那一页。改焦点会回写 SwiftUI 状态，放到这次更新之后。
    private func release() {
      guard let window, let focused = focusedView(in: window),
        focused.convert(focused.bounds, to: nil).intersects(convert(bounds, to: nil))
      else { return }
      remembered = focused
      selection = (window.firstResponder as? NSTextView)?.selectedRange()
      DispatchQueue.main.async { [weak self, weak window, weak focused] in
        guard let self, let window, let focused, isPageHidden, focusedView(in: window) === focused else { return }
        window.makeFirstResponder(nil)
      }
    }

    private func restore() {
      DispatchQueue.main.async { [weak self] in
        guard let self, !isPageHidden, let window, let view = remembered else { return }
        let selection = selection
        remembered = nil
        self.selection = nil
        // 别处已经拿到焦点就不抢。
        guard window.firstResponder === window, view.window === window, view.acceptsFirstResponder,
          window.makeFirstResponder(view), let selection, let editor = window.firstResponder as? NSTextView,
          NSMaxRange(selection) <= editor.string.utf16.count
        else { return }
        editor.setSelectedRange(selection)
      }
    }

    /// 输入框编辑时窗口的第一响应者是共用的编辑器，要记住的是输入框自己。
    private func focusedView(in window: NSWindow) -> NSView? {
      if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
        return editor.delegate as? NSView
      }
      return window.firstResponder as? NSView
    }
  }
}

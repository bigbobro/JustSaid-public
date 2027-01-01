import AppKit
import Combine
import JustSaidCore

/// 主工作台全局模式:两个页面共用同一个 SwiftUI 主窗和同一份会议状态。
public enum WorkspaceMode: Equatable, Sendable {
  case home
  case cockpit
  case library
  /// 设置是壳里的一页,不是弹窗(F2 设计:settings-models.html 的左边就是图标轨)。
  /// owner 2026-09-20:「点击设置之后,不应该再弹出一个框来做配置,
  /// 而是直接在原本的应用里进入设置页面。」
  case settings
  case dictionary
  /// 我的待办。从来源会议返回时模式仍停在这里,轨保持这一格高亮。
  case todos
}

/// 从待办打开一场会议并跳到转写。先选中会议,再跳秒,见 `MeetingLibraryModel`。
public struct TodoSourceSession: Equatable, Sendable {
  public var directory: URL
  public var seconds: TimeInterval?

  public init(directory: URL, seconds: TimeInterval?) {
    self.directory = directory
    self.seconds = seconds
  }
}

/// 会议页的返回去哪：从哪来，回哪去。待办的会议页由 `TodoDestinationView` 挂，来处记在 `todoSourceSession`。
public enum MeetingReturn: Equatable, Sendable {
  case home, library, dictionary, cockpit, todos
  case localFind
  /// 从一场会的问答来源点开的，回那一场。会议页自己退，不经过协调者。
  case previousMeeting
}

/// 从 `from` 的问答来源点开了 `to`，和当时「会中记录」滚到哪。只有问答来源会一层层叠，别的入口只记一个来处。
/// 眼前那场不是 `to`，就是从别处换过来的，这一层作废。
struct MeetingTrailStop: Equatable {
  /// 会议库里那一行的编号。
  let from: String
  let to: String
  var bodyOffset: CGFloat = 0
  var railOffset: CGFloat = 0
  /// 页头收起了多少。
  var headerAmount: CGFloat = 0
}

/// 主窗停在哪：哪一页；在会议库时，还有开着哪场会、这场从哪来。
private struct WorkspacePlace {
  var mode = WorkspaceMode.home
  var meeting: URL?
  var origin = MeetingReturn.library
  var trail: [MeetingTrailStop] = []

  /// 一路返回会经过词典：就在词典，或开着从词典点开的会。
  var isUnderDictionary: Bool { mode == .dictionary || (meeting != nil && origin == .dictionary) }
}

/// 待办出处有自己的会议页。查找离开时保留同一份记忆，接住卸载时才写回的阅读位置。
@MainActor
final class TodoSourceReading {
  var selectedID: String?
  var tab: MeetingDetailTab = .onePage
  var tabOffsets: [MeetingDetailTab: Double] = [:]
  let page = MeetingPageMemory()
  var jumpSettled = false
}

/// 查找可以从一场会打开另一场，也可以从一条待办去看另一条。
/// 普通切页只保留一份页面状态，这里在结果打开期间保留出发处那一份。
private struct LocalFindOrigin {
  let place: WorkspacePlace
  let selectedID: String?
  let tab: MeetingDetailTab
  let tabOffsets: [MeetingDetailTab: Double]
  let reading: MeetingPageMemory
  let todoSource: TodoSourceSession?
  let todoMeeting: URL?
  let todoReading: TodoSourceReading
  var todos: TodoPageModel.FindPlace?
}

/// 应用级协调者(拍板 T11):安装菜单栏常驻入口、维持"关主窗不退出、录音继续"、
/// 支持从菜单栏直接开始会议录音(未在录制时),并统一主窗的驾驶舱/会议库导航。
@MainActor
public final class AppCoordinator: ObservableObject {
  @Published public private(set) var workspaceMode: WorkspaceMode = .home
  let localFind = LocalFindModel()
  let localFindFocus = LocalFindField.Focus()
  @Published var isLocalFindPresented = false
  private var localFindOrigin: LocalFindOrigin?
  /// 进设置、进词典之前停在哪，Esc 按原路回去，开着的会也还在。从对方那一页折回来时不改写，
  /// 否则两页互相记成来处，Esc 只在它们之间来回跳。
  private var placeBeforeSettings = WorkspacePlace()
  private var placeBeforeDictionary = WorkspacePlace()
  /// 会议库里眼前打开的那场；停在列表时是 nil。会议库重建时按它恢复。
  @Published public var openedMeetingDirectory: URL? {
    didSet {
      guard openedMeetingDirectory == nil else { return }
      meetingOrigin = .library
      meetingTrail = []
    }
  }
  /// 从问答来源一场接一场点开的，返回时一层一层退。从列表、首页、搜索、词典、待办或左侧栏另开就清掉。
  @Published var meetingTrail: [MeetingTrailStop] = []
  /// 眼前那场从哪来。
  @Published public private(set) var meetingOrigin = MeetingReturn.library
  /// 词典「最近」带进会议库的转写定位。有秒数就定位；只要 `libraryOpensTranscript`
  /// 为真而秒数是 nil，就打开完整转写并停在顶部。普通进库清掉，避免下一次还被拉去转写。
  /// 只用一次：会议库定位好就清掉，重建时不再跳。
  @Published public private(set) var libraryTranscriptSeconds: TimeInterval?
  @Published public private(set) var libraryOpensTranscript = false
  /// 首页搜索命中的那一行。同一秒有几句话，只有秒数分不开。
  @Published public private(set) var libraryTranscriptLineKey: String?
  /// 首页的搜索词和筛选。从会议页、设置、词典回来还在；从左侧栏重新进首页时清掉。
  var homeSearchQuery = ""
  @Published var homeMeetingFilter = HomeMeetingFilter.all
  /// 首页只有从查找结果返回时恢复滚动，普通入口仍从页首开始。
  var homeFindScrollOffset: CGFloat = 0
  /// 离屏验证关掉前台激活。产品路径仍调用 `activateMainWindow()`，只是不把窗口拉到前面。
  public var suppressesMainWindowActivation = false
  @Published public private(set) var libraryRefreshGeneration = 0
  /// 上一次扫盘得到的会议列表。会议库与首页的 model 每次重建时先拿它把列表画出来,
  /// 同时照常在后台重新扫盘,扫完就换成新的(owner 2026-09-21:「每次点会议库都有一个
  /// 正在读取的过程」——原来新 model 从空表起步,46 场约 0.1–0.3 秒的扫盘期间整页只有
  /// 「正在读取会议库…」)。旧列表最多只活一次扫盘的时间;行上的动作照旧走会后任务
  /// 协调者的实时状态,不信这份快照。不设 @Published:它变了不需要重画谁。
  public var libraryItemsCache: [MeetingLibraryItem] = [] {
    didSet { todoPage.tagDirectory.replaceMeetings(libraryItemsCache) }
  }
  /// 会议库 remount 之间保留的纯呈现态:用户所在位置(选中哪场、哪一签、滚到哪)。
  @Published public var librarySelectedMeetingID: String?
  @Published public var librarySelectedTab: MeetingDetailTab = .onePage
  @Published public var libraryListScrollPosition: String?
  /// 四页签各自的正文滚动;只服务当前选中会议,换场由会议库视图清掉。
  /// 它是 app 生命周期内存，但不是观察状态：正文只在滚动结束/idle 时写回，不能为一个
  /// contentOffset 让主窗与菜单根视图广播失效。
  public var libraryTabScrollOffsets: [MeetingDetailTab: Double] = [:]
  /// 「这场会」跨宿主恢复必须带实际稿件身份，不复用只有页签的偏移。
  private(set) var meetingPageMemory = MeetingPageMemory()
  /// 全库搜索关键词(08-17 #1):与选中/页签同级的用户上下文。remount 后由新 model
  /// 恢复并按当下磁盘重扫——保留的是 query,不缓存旧结果。
  @Published public var libraryGlobalSearchQuery: String = ""
  /// 会议库按什么分组(08-17 R-b):纯呈现态,与选中/页签同层存活 remount;
  /// 分段每次由新 model 按当下磁盘现算,不缓存旧分组。
  @Published public var libraryGrouping = LibraryGrouping.day
  /// 指挥台滤镜(批3-C,G3):随 ⌘L remount 存活的呈现态。
  @Published public var libraryFilterSelection = LibraryFilterSelection()
  /// 筛选面板展开还是收起。默认展开；收起后只在本次运行里记住。
  @Published public var showsLibraryFilterPanel = true
  @Published public var libraryQueueFilter = LibraryQueueFilter.all
  /// 设置打开请求(批4 容器收敛):菜单 ⌘, 经此路由到主窗设置页。
  /// 用「挂起标志 + 挂载补发」而不是裸代次:无主窗时 openSettings 先触发重开主窗,
  /// 新视图首次挂载晚于代次递增,onChange(initial: false)会把基线记在已递增值上
  /// 丢掉这次请求——与 pendingEndMeetingRequest/flushPendingMenuRequests 同款先例。
  @Published public var pendingSettingsRequest = false
  /// 本次运行内记住设置分段；主窗重建不复位，也不写持久偏好。
  @Published public var recoverySettingsRequest: RecoverySettingsRequest?
  @Published public var settingsSection: SettingsSection = .general
  /// 章节目录打开请求(批1 快捷键迁移):菜单 ⌘K 经此路由到当前 chrome 的 popover。
  /// 与 pendingSettingsRequest 同款:无主窗时命令先 openWindow,新视图 onAppear 消费。
  @Published public var pendingChapterDirectoryRequest = false
  /// 「显示」菜单的侧栏开合请求，外壳处理完清掉。开合本身（偏好或窄窗里的临时展开）归外壳。
  @Published public var pendingRailToggleRequest = false
  /// 侧栏此刻是展开还是收起，由外壳回报；nil 是主窗没开着，菜单置灰。
  @Published public internal(set) var isRailExpanded: Bool?

  public let meetingStore: MeetingStore
  /// 点名提醒偏好的唯一实例:设置页、两套顶栏与会中呈现读写同一份。
  public let nameAlertPreferences: NameAlertPreferencesStore
  /// 会议检测提醒的开关与「不再提醒」名单；设置页与检测控制器读写同一份。
  public let meetingDetectionPreferences: MeetingDetectionPreferencesStore
  /// 会议检测提醒控制器；只由 App 层经 `installMeetingDetection` 创建，验证宿主默认没有它，
  /// 所以不会在验证里读真实 Core Audio 或写真实诊断账本。
  @Published public private(set) var meetingDetection: MeetingDetectionController?
  /// 验证宿主注入脚本化家族；生产为 nil，开始时现建系统实现。
  private var promptFamilySource: (any AppFamilyProcessSource)?
  private var promptStartServices:
    (
      providerSettings: ProviderSettingsStore, modelAssets: LocalModelAssetManager,
      defaults: UserDefaults
    )?
  /// 界面按哪个时区显示时间。固定值 + 本机变化检测,见 `DisplayTimeZone`。
  public let displayTimeZone: DisplayTimeZone
  /// 会中呈现的应用级宿主(点名检测、摘要桥接、悬浮载体);主窗首次出现时安装一次,
  /// 主窗关闭或重建都不替换。
  @Published public private(set) var meetingPresence: MeetingPresenceController?
  public let postMeetingPipelineResolver: (@MainActor () async throws -> PostMeetingPipeline)?
  /// 会后长任务的唯一所有者。这里原先并列着一份续查专用的任务字典,已整体并入协调者
  /// ——两个字典就是两个去重源,启动续查会和手动精转对同一目录各跑一遍。
  public let postMeetingTasks: PostMeetingTaskCoordinator
  /// 补充记录(列表、「标记」状态机、notes.md 写入者)的唯一所有者。关主窗不停录音,
  /// 挂在主窗上时重开会另起一个控制器和一个写入者(repo-review-2026-12 票 02)。
  let notesController = NotesController()
  /// 只有 App 入口调：会后存下的补充记录两台电脑各存过时怎么合。
  public func setSyncConflicts(_ conflicts: SyncConflictCopies) { notesController.conflicts = conflicts }
  /// 应用更新入口(设置页卡片)。由 App 层在启动时设置一次;开发构建为 nil。
  public var appUpdates: AppUpdatesModel?
  /// 待办文件与页面状态。多窗口共用这一份,写成功后替换快照,各窗一起刷新。
  public let todoStore: TodoStore
  public let deletedMeetings: TodoDeletedMeetingLedger
  public let todoPage: TodoPageModel
  /// 会议库里给客户、项目改名和合并的这一次。
  let tagRename: MeetingTagRenameSession
  /// 名册「人」页：停在哪页、开着谁。验证在挂上主窗之前整份换掉，不碰 `.shared`。
  lazy var rosterPage: RosterPageModel = {
    let page = RosterPageModel(
      dependencies: VoiceprintTrialDependencies(store: .shared, meetings: meetingStore), alerts: nameAlertPreferences,
      todos: todoPage, meetings: meetingStore, defaults: nameAlertDefaults)
    connect(page)
    return page
  }()
  private let nameAlertDefaults: UserDefaults

  func connect(_ page: RosterPageModel) {
    page.showPage = { [weak self] in self?.showDictionary() }
    page.showSettings = { [weak self] in self?.showSettings(section: $0) }
    page.meetingTitle = { [weak self] id in self?.libraryItemsCache.first { $0.meetingID == id }?.title }
    page.showMeetings = { [weak self] in self?.openLibrary(filteredBy: $0) }
    page.tagRename = tagRename
    reloadRosterNames()
  }

  private var rosterReload: Task<Void, Never>?
  private var rosterChanges: AnyCancellable?

  /// 首页、会议页、待办选客户和项目时，名册里记着的也在里面。读不出就当没有。
  private func reloadRosterNames() {
    rosterReload?.cancel()
    rosterReload = Task { [weak self] in
      guard let list = self?.rosterPage.dependencies.store.roster else { return }
      let roster = await Task.detached(priority: .utility) { (try? list.load()) ?? Roster() }.value
      if !Task.isCancelled { self?.todoPage.tagDirectory.replaceRoster(roster) }
    }
  }

  /// 名册里「在会议库里看」：只筛这一个，别的条件清掉。
  private func openLibrary(filteredBy tag: MeetingTag) {
    // 左栏按盘上写着的字筛，首尾空白也算。
    func written(_ value: (MeetingLibraryItem) -> String?, _ name: String) -> Set<String> {
      let found = Set(libraryItemsCache.compactMap(value).filter { MeetingTag.clean($0) == name })
      return found.isEmpty ? [name] : found
    }
    var filter = LibraryFilterSelection()
    switch tag {
    case .client(let name): filter.clients = written(\.client, name)
    case .project(let name, let client):
      filter.projects = written(\.project, name)
      filter.clients = client.map { written(\.client, $0) } ?? [MeetingTagRenameText.untagged]
    }
    (libraryFilterSelection, libraryQueueFilter, libraryGlobalSearchQuery) = (filter, .all, "")
    openLibrary()
  }

  /// 外面递来的补客户、项目请求。只有 App 层经 `installTagRequests` 打开。
  let tagInbox: MeetingTagInbox
  /// 非空时待办页让出来源会议,模式仍是 `.todos`。
  @Published public var todoSourceSession: TodoSourceSession? {
    didSet {
      todoOpenedMeeting = nil
      todoSourceReading = TodoSourceReading()
      meetingTrail = []
    }
  }
  /// 待办的会议页里从问答来源换过的那场；没换过是 nil。去设置再回来按它恢复。
  var todoOpenedMeeting: URL?
  private(set) var todoSourceReading = TodoSourceReading()
  /// 「结束会议」收尾(停止录制 → 补充记录落盘 → 启动会后处理)进行中的次数。应用更新的
  /// 退出守卫只读,覆盖补充记录写完到会后任务登记之间的交接;两条收尾入口各自成对增减。
  public private(set) var finishingMeetingCount = 0

  public func beginFinishingMeeting() {
    finishingMeetingCount += 1
  }

  public func endFinishingMeeting() {
    finishingMeetingCount = max(0, finishingMeetingCount - 1)
  }

  private var menuBar: MenuBarController?
  /// 跨文件扩展(`AppCoordinator+SleepPause`)也要读,所以不是 private。
  weak var recordingSession: RecordingSession?
  private weak var mainWindow: NSWindow?

  var hasKeyMeetingWindow: Bool {
    NSApp.isActive && mainWindow?.isKeyWindow == true && mainWindow?.isVisible == true
  }
  /// 会议提醒胶囊「结束记录」路由到的直接结束(08-14 捎带):主窗存活时由 MainWorkspaceView
  /// 注册自己的 `endMeetingClosingChatIfNeeded`(含「闲聊未封口」兜底确认);nil = 主窗不在。
  /// 08-15 G9/F-C4 起,nil 分支先查未封口闲聊:有则唤起主窗挂起请求走既有确认流,
  /// 没有才退回直接收尾。2026-12-04 起菜单栏与 App 菜单的「结束会议」不再走这里,
  /// 改走 `requestEndMeetingChoiceHandler`(结束时的选择),见 end-meeting-choice prd。
  public private(set) var requestStartMeetingHandler: (() -> Void)?
  public private(set) var requestEndMeetingHandler: (() -> Void)?
  /// 菜单栏、App 菜单「结束会议」路由到的结束选择(「结束会议 / 废弃并删除 / 继续录」),
  /// 与顶栏「结束会议」同一个对话框;主窗存活时由 MainWorkspaceView 注册,nil = 主窗不在。
  public private(set) var requestEndMeetingChoiceHandler: (() -> Void)?
  /// 会议提醒胶囊「废弃」路由到的主窗废弃确认(「废弃这场会议？」);nil = 主窗不在。
  public private(set) var requestDiscardMeetingHandler: (() -> Void)?
  /// 菜单栏「标记重点」路由到的入口(08-15 G9/F-C7):与右栏补充记录区同一颗
  /// `NotesController.beginMark`,由 MainWorkspaceView onAppear 注册;nil = 主窗不在。
  /// 返回这一次标记有没有被接收(`NotesController.beginMark`);只有接收了才发「已标记」回执。
  public private(set) var requestMarkHandler: (() -> Bool)?
  /// 菜单 ⌥⌘X「闲聊」路由到主窗同一套排除写入(批1):主窗存活时由
  /// MainWorkspaceView 注册 `toggleChatExclusion`;nil = 主窗不在。
  public private(set) var requestToggleChatHandler: (() -> Void)?
  /// 主窗关闭期间菜单栏攒下的待补发请求。主窗重新 onAppear 注册 handler 后,
  /// 由 `flushPendingMenuRequests` 异步补发(必须异步一拍:注册发生在 onAppear 前段,
  /// 排除区间等状态在 onAppear 后段才装载,同拍直调会让「闲聊未封口」确认被跳过——
  /// 那正是 F-C4 要修的病,不能从后门再放回来)。
  var endMeetingDirectly: (() -> Void)?
  /// 暂停中开新会议、主窗不在时的收尾(`installEndMeetingRoute` 装)。
  var finishPausedMeetingDirectly: (() async -> Void)?
  private var finishPausedMeetingHandler: (() async -> Void)?
  @Published public var isChatExclusionOpen = false
  private enum LibraryCommand: Equatable { case importRecording, rescan }
  private var pendingLibraryCommand: LibraryCommand?
  private var libraryImportHandler: (() -> Void)?
  private var libraryRescanHandler: (() -> Void)?
  public var hasPendingLibraryCommand: Bool { pendingLibraryCommand != nil }
  private var pendingStartMeetingRequest = false
  private var pendingEndMeetingRequest = false
  private var pendingEndMeetingChoiceRequest = false
  private var pendingDiscardMeetingRequest = false
  /// 主窗关着时点的「标记重点」记下点击时那一场的身份;补发只给那一场(票 02 规则表「旧操作跨场」),
  /// 路径相同、身份不同(废弃后同日同名的下一场)不补发。补发不发回执,保持 main 上这条路径的表现。
  private var pendingMarkMeetingID: UUID?
  private var pendingToggleChatRequest = false
  /// 热键/菜单栏标记成功后的不抢焦点回执:悬浮窗在场闪它,否则闪菜单栏图标。
  /// 无可见主窗时重开主窗的 SwiftUI 路由(由主 Scene 内容登记,与菜单命令同一条)。
  private var mainWindowOpener: (() -> Void)?
  /// Orphaned process states are a launch-time repair. Re-running it on every ⌘L navigation
  /// can misclassify a historical meeting that this process is actively reprocessing.
  private var didReconcileInterruptedMeetings = false
  /// 中断修复有写不进盘的(盘满、只读),下次进会议库时再试。
  private var hasUnsavedRepair = false
  /// 启动补扫，结束时会议库整页换新一次。截图场景等它过去再动手。
  private(set) var startupBackfill: Task<Void, Never>?
  /// 运行期云端临时录音过期检查(票 06),只由 `startRemoteAudioExpiryChecks` 创建一次。
  private var remoteAudioExpirySchedule: RemoteAudioExpiryCheckSchedule?
  private var remoteAudioExpiryTimer: Timer?
  private var remoteAudioExpiryWakeObserver: NSObjectProtocol?
  private var voiceprintReviewMountObserver: NSObjectProtocol?
  private var voiceprintReviewQuitObserver: NSObjectProtocol?
  /// 暂停提问:合盖暂停醒来且仍在暂停(`docs/features/sleep-pause/prd.md`「醒来」),或主动暂停满 15 分钟、
  /// 通话在暂停中结束、主动暂停中合盖醒来(`docs/features/manual-pause/prd.md`「忘了继续」)时非 nil。
  /// 会议提醒胶囊读它;合盖暂停的主窗提示条也读它。选完一起收起。见 `AppCoordinator+SleepPause`。
  @Published public internal(set) var pausePrompt: PausePrompt?
  /// 收到「即将睡眠」到「已唤醒」之间为真:继续被睡眠打断时,醒来再问,不在睡着时问。
  var isSystemAsleep = false
  /// 本次睡眠的唤醒已处理过(两路唤醒通知谁先到用谁,`system.wake` 只记一次)。
  var hasHandledWakeSinceSleep = false
  /// 「继续记录」(任一入口)发起、还没返回的继续次数。非 0 时继续入口不可点、文字不变。
  @Published var pauseResumesInFlight = 0
  /// 主动暂停满 15 分钟提醒的计时;暂停结束或换了一次暂停就作废。
  var manualPauseReminderTask: Task<Void, Never>?
  /// 15 分钟提醒用的时钟,验证程序换成假时钟。
  public var pauseReminderClock = PauseReminderClock.system
  /// 下一次结束写进 `recording.sleepEnd` 的来源;胶囊或提示条「结束记录」置成 `.prompt`,结束时取走。
  var pendingSleepEndOrigin: SleepPauseEndOrigin?
  private var qaSessionObservation: AnyCancellable?
  private var endingSavedObservation: AnyCancellable?
  var sleepPauseObservation: AnyCancellable?
  private static let mainWindowIdentifier = NSUserInterfaceItemIdentifier(
    "JustSaid.MainWorkspace"
  )

  public init(
    meetingStore: MeetingStore = MeetingStore(),
    postMeetingPipelineResolver: (@MainActor () async throws -> PostMeetingPipeline)? = nil,
    postMeetingTasks: PostMeetingTaskCoordinator,
    nameAlertDefaults: UserDefaults = .standard,
    todoStore: TodoStore = TodoStore(),
    deletedMeetingLedger: TodoDeletedMeetingLedger? = nil
  ) {
    self.meetingStore = meetingStore
    self.nameAlertDefaults = nameAlertDefaults
    self.todoStore = todoStore
    deletedMeetings =
      deletedMeetingLedger
      ?? TodoDeletedMeetingLedger(fileURL: TodoDeletedMeetingLedger.defaultFileURL())
    todoPage = TodoPageModel(store: todoStore, preferences: nameAlertDefaults)
    tagRename = MeetingTagRenameSession(store: meetingStore, todoPage: todoPage)
    tagInbox = MeetingTagInbox(store: meetingStore)
    nameAlertPreferences = NameAlertPreferencesStore(defaults: nameAlertDefaults)
    meetingDetectionPreferences = MeetingDetectionPreferencesStore(defaults: nameAlertDefaults)
    // 首次运行会把本机时区固定下来;之后每次启动比一次,变了由使用者决定换不换。
    let timeZone = DisplayTimeZone(defaults: nameAlertDefaults)
    displayTimeZone = timeZone
    // 格式化路径从这里取时区,而不是各自去问系统。
    SystemTimeZone.use(timeZone)
    self.postMeetingPipelineResolver = postMeetingPipelineResolver
    self.postMeetingTasks = postMeetingTasks
    notesController.pendingMeetingsChanged = { [weak postMeetingTasks] ids in
      postMeetingTasks?.pendingNoteMeetings.send(ids)
    }
    tagRename.onSwap = { [weak self] swap in
      guard let self else { return }
      libraryItemsCache = swap.apply(to: libraryItemsCache)
      libraryFilterSelection.follow(swap, in: libraryItemsCache)
    }
    tagRename.onSettled = { [weak self] in await self?.rosterPage.follow($0) }
    tagRename.roster = { [weak self] in self?.rosterPage.dependencies.store.roster }
    // 名单在后台写，通知也从那里发来。
    rosterChanges = NotificationCenter.default.publisher(for: RosterStore.didChange)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.reloadRosterNames() }
    reloadRosterNames()
    tagInbox.onFill = { [weak self] fill in
      guard let self else { return }
      libraryItemsCache = fill.apply(to: libraryItemsCache)
      todoPage.apply(fill)
    }
    let store = meetingStore
    startupBackfill = Task.detached(priority: .utility) {
      CompletenessBackfill.reconcile(in: store)
      await MainActor.run {
        self.libraryRefreshGeneration &+= 1
      }
    }
  }

  /// SwiftUI 主工作台解析到宿主窗口时登记到这里。窗口关闭后弱引用会自然失效;
  /// 新建的 `WindowGroup` 实例再次出现时会重新登记。
  public func registerMainWindow(_ window: NSWindow?) {
    // 关闭后仍被保留的旧主窗,其视图在状态变化时还会经 WindowAccessor 再次登记;
    // 新主窗可见时不让它抢回登记,否则随后的前置会把旧窗复活成第二个主窗。
    if let window, let current = mainWindow, current !== window, current.isVisible,
      !window.isVisible, !window.isMiniaturized
    {
      return
    }
    window?.identifier = Self.mainWindowIdentifier
    mainWindow = window
    meetingPresence?.observe(mainWindow: window)
  }

  /// 安装会中呈现宿主。同一录制会话重复调用(主窗重建)不做任何事;
  /// 换了录制会话(验证程序)才替换,旧宿主的订阅与面板随之收掉。
  public func installMeetingPresence<Feed: SummaryFeed>(
    recordingSession: RecordingSession,
    summaryFeed: Feed
  ) {
    if let meetingPresence, meetingPresence.recordingSession === recordingSession {
      return
    }
    meetingPresence?.invalidate()
    let presence = MeetingPresenceController(
      recordingSession: recordingSession,
      summaryFeed: summaryFeed,
      preferences: nameAlertPreferences,
      actions: .init(
        mark: { [weak self] in self?.requestMark() },
        returnToMain: { [weak self] in self?.returnToMeeting() }
      )
    )
    presence.observe(mainWindow: mainWindow)
    presence.bindMeetingDetection(meetingDetection)
    presence.bindPausePrompt(
      $pausePrompt.eraseToAnyPublisher(),
      onEnd: { [weak self] in self?.endPausedMeetingFromPrompt() },
      onContinue: { [weak self] in self?.resumePausedMeetingFromPrompt(origin: .capsule) }
    )
    presence.bindSaveFailureEnd { [weak self] in self?.requestEndMeetingFromPrompt() }
    // 小窗暂停带「继续记录」与其他入口同一条路:在飞计数、提问收起、被睡眠打断后再问。
    presence.bindRecordingResume(
      { [weak self] in self?.resumePausedMeeting(origin: .overlay) },
      isResuming: $pauseResumesInFlight.map { $0 > 0 }.eraseToAnyPublisher())
    meetingPresence = presence
  }

  /// 安装会议检测提醒（App 启动时一次；重复调用空操作）。默认监视器读真实 Core Audio；
  /// 验证宿主传入脚本化快照的监视器。开关关闭时监视器不轮询。
  public func installMeetingDetection(
    recordingSession: RecordingSession,
    providerSettings: ProviderSettingsStore,
    modelAssetManager: LocalModelAssetManager,
    monitor: MicrophoneUsageMonitor? = nil,
    defaults: UserDefaults = .standard,
    scopeFallbackDuration: TimeInterval = 10,
    familySource: (any AppFamilyProcessSource)? = nil
  ) {
    guard meetingDetection == nil else { return }
    promptFamilySource = familySource
    registerRecordingSession(recordingSession)
    promptStartServices = (providerSettings, modelAssetManager, defaults)
    let controller = MeetingDetectionController(
      monitor: monitor ?? MicrophoneUsageMonitor(lookup: WorkspaceRunningAppLookup()),
      recordingSession: recordingSession,
      preferences: meetingDetectionPreferences,
      actions: .init(
        start: { [weak self] info in await self?.startRecordingFromPrompt(info) },
        // 胶囊已经给了「结束记录 / 继续记录 / 废弃」三个选择,不再叠一层结束选择。
        end: { [weak self] in self?.requestEndMeetingFromPrompt() },
        discard: { [weak self] in self?.requestDiscardMeeting() },
        pausedCallEnded: { [weak self] in self?.pausedCallEnded() }
      ),
      scopeFallbackDuration: scopeFallbackDuration
    )
    meetingDetection = controller
    meetingPresence?.bindMeetingDetection(controller)
  }

  /// 开始收「补客户、项目」的请求（App 启动时一次；重复调用空操作）。
  public func installTagRequests() {
    tagInbox.start(directory: MeetingTagMailbox.defaultDirectory()) { WorkspaceRunningAppLookup.hasOtherJustSaid }
  }

  /// 只在开录成功后调用。失败路径不写，用户刚选的语言留在偏好里。
  /// 本场语言在 `RecordingSession.currentLanguage`，不放在这里。
  func resetMeetingLanguagePreference(defaults: UserDefaults) {
    defaults.set(MeetingLanguage.auto.rawValue, forKey: "justsaid.meeting.language")
  }

  /// 由提醒开始记录：**不把主窗弹到前台**（owner 2026-09-30），不读首页草稿，标题用默认「会议」，
  /// 语言取首页同一个偏好键，提供商与本机模型门槛和主窗「开始记录」一致。
  /// 本机模型没就绪时没法在后台静默开始，退回常规入口（唤起主窗显示准备状态）。
  /// 被确认的会议 App 记在录制会话上（`RecordingSession.sourceApp`），系统声只录它的进程家族。
  func startRecordingFromPrompt(_ info: MeetingCallInfo) async {
    guard let session = recordingSession, let services = promptStartServices else { return }
    // 整场暂停中(主动暂停时开始提醒照常出):先按「结束记录」收掉暂停那场,再开新的一场。
    let endsPausedMeeting = session.phase == .recording && session.sleepPause != nil
    guard
      session.phase == .idle || session.phase == .completed || session.phase == .failed
        || endsPausedMeeting
    else { return }
    HangSentinel.shared.note("meeting-start:from-prompt")
    let language =
      MeetingLanguage(rawValue: services.defaults.string(forKey: "justsaid.meeting.language") ?? "")
      ?? .auto
    let bindings = services.providerSettings.bindings(for: language)
    let providerID =
      bindings.first(where: { $0.role == .liveTranscriber })?.providerID
      ?? LocalModelKnownIDs.qwenProvider
    var decision = services.modelAssets.startGate(forProviderID: providerID)
    if case .waitForLocalCheck = decision {
      await services.modelAssets.refresh()
      decision = services.modelAssets.startGate(forProviderID: providerID)
    }
    switch decision {
    case .ready, .systemManaged:
      if endsPausedMeeting {
        await finishPausedMeetingForNewMeeting()
        guard session.phase != .recording, !session.phase.isBusy else { return }
      }
      // 由提醒开始的记录只录被确认 App 家族的系统声（浏览器即整个浏览器）；手动开始仍是全局 tap。
      // 本场语言由 start 写入 RecordingSession。成功才把偏好写回 auto；模型未就绪走下面的 case，不写回。
      await session.start(
        title: "会议", language: language, providers: bindings, sourceApp: info,
        systemAudioFamily: promptFamilySource
          ?? SystemAppFamilyProcessSource(lookup: WorkspaceRunningAppLookup()),
        livePro: services.modelAssets.liveProPlan(
          proModeEnabled: services.providerSettings.liveProModeEnabled,
          liveProviderID: providerID))
      if session.phase == .recording {
        resetMeetingLanguagePreference(defaults: services.defaults)
      } else if session.phase == .failed {
        // 后台开始失败时没有别的回执：主窗的横幅是用户唯一能看到原因的地方（同 issue #28 的考虑）。
        showMainWindow()
      }
    case .waitForLocalCheck, .showPreparation, .configurationFailed:
      requestStartMeeting()
    }
  }

  /// 主 Scene 内容登记 `openWindow(id:)`;窗口关闭后依然可用(菜单命令同款路由)。
  public func registerMainWindowOpener(_ opener: @escaping () -> Void) {
    mainWindowOpener = opener
  }

  /// 与菜单栏/热键同一唤起路由，停在原来那一页。
  public func showMainWindow() {
    bringUpMainWindow()
  }

  /// 悬浮内容「回主窗」。小窗讲的是正在开的会：还在录（含暂停、正在保存）就先选会中再唤窗口。
  func returnToMeeting() {
    if recordingSession?.phase.isBusy == true { selectCockpit() }
    bringUpMainWindow()
  }

  /// 主窗之外的入口(菜单栏、全局热键、悬浮内容)唤起主窗:主窗在就前置;已关闭就经主 Scene
  /// 登记的 openWindow 重开(`newWindowForTab` 对本 App 空转),新窗 onAppear 注册 handler 后
  /// 由 flushPendingMenuRequests 补发挂起请求。主窗自己挂载时只用 `selectCockpit`,
  /// 不唤起窗口,不会在新窗登记前再触发重开或前置旧窗。
  private func bringUpMainWindow() {
    let application = NSApplication.shared
    // 已关闭的 SwiftUI 主窗对象可能还留在 windows 列表里,只认可见或最小化的主窗。
    let hasMainWindow = application.windows.contains {
      $0.identifier == Self.mainWindowIdentifier && ($0.isVisible || $0.isMiniaturized)
    }
    guard !hasMainWindow, let mainWindowOpener else {
      activateMainWindow()
      return
    }
    application.activate(ignoringOtherApps: true)
    mainWindowOpener()
  }

  /// 整个主窗的最小尺寸。SwiftUI 的内容约束和 NSWindow 都取这一份。
  public static let mainWindowMinSize = CGSize(
    width: Tokens.Layout.windowMinWidth, height: Tokens.Layout.windowMinHeight)

  /// 只在 SwiftUI 内容上写最小尺寸,窗口恢复旧的更小 frame 时内容会"居中裁两边"(2026-07-31 实测),
  /// 所以窗口当前比最小值窄或矮就当场拉大。拖动时的下限由 `mainWindowChrome()` 给;这里不要再写
  /// `window.minSize`:写了 640,AppKit 换标题栏时会把它变成 660。
  public func enforceMainWindowMinSize() {
    guard let window = mainWindow else { return }
    let minimum = Self.mainWindowMinSize
    var frame = window.frame
    guard frame.width < minimum.width || frame.height < minimum.height else { return }
    let height = max(frame.height, minimum.height)
    // 左上角不动，往右往下长；下面放不下时由系统往上挪。
    frame.origin.y -= height - frame.height
    frame.size = CGSize(width: max(frame.width, minimum.width), height: height)
    window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true, animate: true)
  }

  /// 主窗与菜单栏都登记同一录制会话；切到会议库时据此跳过仍在写入的当前目录。
  public func registerRecordingSession(_ recordingSession: RecordingSession) {
    let changed = self.recordingSession !== recordingSession
    self.recordingSession = recordingSession
    if changed {
      // 主窗关着也要让旧问题失效，不等下一场打开问答页。
      qaSessionObservation = recordingSession.$phase.removeDuplicates()
        .combineLatest(recordingSession.$currentMeetingDirectory.removeDuplicates())
        .sink { phase, directory in
          MeetingQAControllerRegistry.shared.sync(phase: phase, directory: directory)
        }
      endingSavedObservation = recordingSession.endingSaved.sink { [weak self] directory in
        self?.postMeetingTasks.changes.send(
          .artifactsChanged(identity: PostMeetingTaskCoordinator.identity(for: directory)))
      }
    }
    if changed || sleepPauseObservation == nil { observeSleepPause(of: recordingSession) }
  }

  /// 主窗出现时注册唯一的「开始会议」入口,消失时注销(传 nil)。
  public func registerRequestStartMeetingHandler(_ handler: (() -> Void)?) {
    requestStartMeetingHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册自己的「结束会议」确认流,消失时注销(传 nil)。
  /// 与 registerMainWindow/registerRecordingSession 同一注册模式。
  public func registerRequestEndMeetingHandler(_ handler: (() -> Void)?) {
    requestEndMeetingHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册结束选择,消失时注销(传 nil)。
  public func registerRequestEndMeetingChoiceHandler(_ handler: (() -> Void)?) {
    requestEndMeetingChoiceHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册自己的废弃确认,消失时注销(传 nil)。
  public func registerRequestDiscardMeetingHandler(_ handler: (() -> Void)?) {
    requestDiscardMeetingHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册「标记重点」入口(NotesController.beginMark),消失时注销。
  public func registerRequestMarkHandler(_ handler: (() -> Bool)?) {
    requestMarkHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册「闲聊」开关,消失时注销。
  public func registerRequestToggleChatHandler(_ handler: (() -> Void)?) {
    requestToggleChatHandler = handler
    flushPendingMenuRequests()
  }

  /// 主窗出现时注册「开新会议前收掉暂停那场」(收起确认框、闲聊封口在暂停点、结束在暂停那一刻、
  /// 会后处理照常,不跳会议库),消失时注销。主窗不在时退回 `finishPausedMeetingDirectly`。
  public func registerFinishPausedMeetingHandler(_ handler: (() async -> Void)?) {
    finishPausedMeetingHandler = handler
  }

  /// 暂停中开新会议:先收掉暂停的那一场(`recording.manualPauseEnd`/`sleepEnd` 的来源记 newMeeting)。
  func finishPausedMeetingForNewMeeting() async {
    if let finishPausedMeetingHandler {
      await finishPausedMeetingHandler()
    } else {
      await finishPausedMeetingDirectly?()
    }
  }

  /// App 菜单与菜单栏的「结束会议」:与顶栏按钮同一个结束选择,不直接结束。
  /// 选择挂在主窗上,所以先把主窗带到面前;主窗关着就挂起,主窗出现注册后补发
  /// (与胶囊「废弃」同一模式)。
  public func requestEndMeeting() {
    guard recordingSession?.phase == .recording else { return }
    if let requestEndMeetingChoiceHandler {
      activateMainWindow()
      requestEndMeetingChoiceHandler()
      return
    }
    pendingEndMeetingChoiceRequest = true
    bringUpMainWindow()
  }

  /// 会议提醒胶囊的「结束记录」:直接结束(含闲聊未封口兜底),不弹结束选择。
  func requestEndMeetingFromPrompt() { endMeetingDirectly?() }

  /// 会议提醒胶囊的「废弃」:唤起主窗弹既有的废弃确认,不在后台直接删。
  /// 删的是真录音、无法恢复,胶囊上「废弃」紧挨「结束记录」,误点必须还有一道确认。
  /// 主窗关着就挂起,主窗出现注册后补发(与「结束会议」同一模式)。
  public func requestDiscardMeeting() {
    guard recordingSession?.phase == .recording else { return }
    if let requestDiscardMeetingHandler {
      activateMainWindow()
      requestDiscardMeetingHandler()
      return
    }
    pendingDiscardMeetingRequest = true
    bringUpMainWindow()
  }

  public func requestImportRecording() { requestLibraryCommand(.importRecording) }
  public func requestRescanRecordings() { requestLibraryCommand(.rescan) }

  private func requestLibraryCommand(_ command: LibraryCommand) {
    HangSentinel.shared.note(
      command == .importRecording ? "menu:import-recording" : "menu:rescan-recordings")
    let handler = command == .importRecording ? libraryImportHandler : libraryRescanHandler
    if workspaceMode == .library, hasVisibleMainWindow, let handler {
      activateMainWindow()
      handler()
      return
    }
    pendingLibraryCommand = command
    // 先选内容再经 Scene 重开;openLibrary 的常规前置会复活仍被持有的旧窗。
    selectLibrary()
    bringUpMainWindow()
  }

  /// 复用当前会议库的选择文件与 reload,主窗重开后只补发一次。
  func registerLibraryCommandHandlers(importRecording: (() -> Void)?, rescan: (() -> Void)?) {
    libraryImportHandler = importRecording
    libraryRescanHandler = rescan
    guard let command = pendingLibraryCommand else { return }
    let handler = command == .importRecording ? importRecording : rescan
    guard let handler else { return }
    Task { @MainActor [weak self] in
      guard let self, self.pendingLibraryCommand == command else { return }
      self.pendingLibraryCommand = nil
      handler()
    }
  }

  public func revealRecordingsInFinder() {
    HangSentinel.shared.note("menu:reveal-recordings")
    NSWorkspace.shared.open(meetingStore.rootDirectory)
  }

  /// 菜单栏「标记重点」与全局热键的同一入口。
  /// 门在 `.recording`:starting 态 startedAt 未落,标记会落到 00:00。
  /// 主窗存活时不把主窗拉到前台——共享屏幕盖住主窗正是这条路径的存在理由。
  public func requestMark() {
    guard recordingSession?.phase == .recording else { return }
    guard MarkTriggerGate.tryBegin() else { return }
    if let requestMark = requestMarkHandler {
      // 被拒绝(空、准备中、收尾只读、身份核对不成)绝不闪「已标记」(票 02「已标记」回执)。
      if requestMark() {
        presentMarkFeedback()
      }
      return
    }
    // 主窗已关闭:「标记」的入口由主窗注册(状态机本身在 `notesController`),先唤起主窗,
    // onAppear 注册 handler 后由 flushPendingMenuRequests 补发这一颗标记。
    pendingMarkMeetingID = recordingSession?.currentMeetingID
    bringUpMainWindow()
  }

  /// 回执不激活任何窗口:悬浮内容在屏幕上就闪它,否则闪菜单栏图标。
  private func presentMarkFeedback() {
    if let panels = meetingPresence?.panels, panels.isContentVisible {
      panels.flashMarkConfirmation()
    } else {
      menuBar?.flashMarkConfirmation()
    }
  }

  private func presentActionFeedback(_ text: String) {
    if let panels = meetingPresence?.panels, panels.isContentVisible {
      panels.flashActionConfirmation(text)
    } else {
      menuBar?.flashActionConfirmation(tooltip: "JustSaid · \(text)")
    }
  }

  /// 菜单栏「开始会议」的唯一路由:主窗在就直接交给它的 start action(统一经模型准备门),
  /// 主窗不在就先攒下并唤起主窗,由注册回调补发。
  ///
  /// `.stopping` 不往下走(issue #28):上一场的 `stop()` 要跑完两路 writer 收尾与速记
  /// 收尾,长会议是秒级的;这段窗口里请求一路穿到 `RecordingSession.start()`,会被它
  /// 自己的相位门**静默 return**——不建目录、不写盘、不留 `recording.start` 账本事件、
  /// 也不留启动轨迹,菜单栏那一次点击因此变成一个事后查不出来的空转
  /// (「结束会议后立刻开始新会议,似乎失败」)。
  ///
  /// 但**必须保留 `activateMainWindow()`**:主窗工具栏两处主按钮早就把 `.stopping` 画成
  /// 禁用的「正在保存…」,把主窗拉到前台正是用户唯一看得见的解释。连窗都不唤起等于
  /// 把仅有的回执也拿掉,那比原来的空转还糟。
  public func requestStartMeeting() {
    let phase = recordingSession?.phase
    guard phase != .recording, phase != .starting else { return }
    if phase == .stopping {
      activateMainWindow()
      return
    }
    if let requestStartMeeting = requestStartMeetingHandler {
      activateMainWindow()
      requestStartMeeting()
      return
    }
    pendingStartMeetingRequest = true
    bringUpMainWindow()
  }

  /// 补发主窗关闭期间攒下的菜单栏请求。录制已不在进行时直接作废——
  /// 挂起的「结束会议」打到 stopping/idle 上会绕过 stop() 的相位门,
  /// 挂起的「标记」会落在 00:00。
  private func flushPendingMenuRequests() {
    let phase = recordingSession?.phase
    if pendingStartMeetingRequest {
      pendingStartMeetingRequest = false
      // 攒着的「开始会议」在这期间已经开上了就作废,不补一次重复开会;
      // `.stopping` 同样作废,与 `requestStartMeeting` 保持同一句判词——补发到那一
      // 相位上会被 `RecordingSession.start()` 静默吞掉。(`requestStartMeeting` 修好后
      // 这一路已经攒不出 `.stopping` 期间的请求了,这里是判据一致,不是第二个入口。)
      if phase != .recording, phase != .starting, phase != .stopping,
        let requestStartMeetingHandler
      {
        Task { @MainActor in requestStartMeetingHandler() }
      }
    }
    guard recordingSession?.phase == .recording else {
      pendingEndMeetingRequest = false
      pendingEndMeetingChoiceRequest = false
      pendingDiscardMeetingRequest = false
      pendingMarkMeetingID = nil
      pendingToggleChatRequest = false
      return
    }
    if pendingEndMeetingRequest, let requestEndMeetingHandler {
      pendingEndMeetingRequest = false
      Task { @MainActor in requestEndMeetingHandler() }
    }
    if pendingEndMeetingChoiceRequest, let requestEndMeetingChoiceHandler {
      pendingEndMeetingChoiceRequest = false
      Task { @MainActor in requestEndMeetingChoiceHandler() }
    }
    if pendingDiscardMeetingRequest, let requestDiscardMeetingHandler {
      pendingDiscardMeetingRequest = false
      Task { @MainActor in requestDiscardMeetingHandler() }
    }
    if let markMeetingID = pendingMarkMeetingID, let requestMarkHandler {
      pendingMarkMeetingID = nil
      Task { @MainActor [weak self] in
        // 在真正执行补发的那一刻判定:还是点击时那一场才补发,是否接收由入口自己判定。
        guard self?.recordingSession?.currentMeetingID == markMeetingID else { return }
        _ = requestMarkHandler()
      }
    }
    if pendingToggleChatRequest, let requestToggleChatHandler {
      pendingToggleChatRequest = false
      Task { @MainActor in requestToggleChatHandler() }
    }
  }

  /// 菜单 ⌥⌘X:与顶栏/轨上闲聊按钮同一 `toggleChatExclusion`。
  /// 相位门与按钮 `.disabled` 同口径——非 recording 或还没有 startedAt 则不写。
  /// 返回新的「闲聊中」态;相位门未过、双投被门住、或主窗不在(挂起)时返回 nil。
  @discardableResult
  public func requestToggleChat() -> Bool? {
    // 整场暂停中闲聊不可点(与顶栏、App 菜单同口径;⌥⌘X 全局热键也走这里)。
    guard recordingSession?.phase == .recording, recordingSession?.startedAt != nil,
      recordingSession?.sleepPause == nil
    else {
      return nil
    }
    if let requestToggleChatHandler, let recordingSession {
      guard HotkeyTriggerGate.tryBegin(.chat) else { return nil }
      let wasOpen = hasOpenChatRange(recordingSession: recordingSession)
      requestToggleChatHandler()
      let isOpen = hasOpenChatRange(recordingSession: recordingSession)
      if wasOpen == isOpen { return nil }
      return isOpen
    }
    pendingToggleChatRequest = true
    bringUpMainWindow()
    return nil
  }

  /// 菜单 ⌥⌘P:直调 RecordingSession,不经 View。相位门与按钮 `.disabled` 同口径。
  /// 返回新的暂停态;相位门未过、双投被门住、或 Core 拒绝时返回 nil。
  @discardableResult
  public func requestToggleMicrophonePause() -> Bool? {
    guard let recordingSession, recordingSession.phase == .recording else { return nil }
    guard HotkeyTriggerGate.tryBegin(.pauseMicrophone) else { return nil }
    if recordingSession.isMicrophonePaused {
      guard recordingSession.resumeMicrophone() else { return nil }
      return false
    }
    guard recordingSession.pauseMicrophone() else { return nil }
    return true
  }

  /// 菜单 ⌘K:挂起后由主窗把当前 chrome 的章节 popover 打开。
  /// 空闲态无章节按钮,不得预置 true,否则开录那一瞬会弹出空目录。
  public func requestChapterDirectory() {
    let phase = recordingSession?.phase
    guard phase == .recording || phase == .stopping else { return }
    isLocalFindPresented = false
    pendingChapterDirectoryRequest = true
  }

  /// 「显示」菜单 ⌃⌘S：请外壳开合侧栏。主窗没开着时没有侧栏可开合。
  public func requestRailToggle() {
    guard isRailExpanded != nil else { return }
    isLocalFindPresented = false
    pendingRailToggleRequest = true
  }

  /// 主窗不在时判断本场有没有未封口闲聊区间:直读 meeting.json,
  /// 与主窗 ChatExclusionBanner 同一事实源、同一 openRange 判定。
  private func hasOpenChatRange(recordingSession: RecordingSession) -> Bool {
    guard let directory = recordingSession.currentMeetingDirectory,
      let metadata = try? meetingStore.read(from: MeetingPaths(directory: directory))
    else {
      return false
    }
    return ExclusionUI.openRange(in: metadata.excludedRanges ?? []) != nil
  }

  /// 查找面板本身不提交表单。要离开原页时才检查，新增待办尤其不能因切页自动加入。
  private func localFindBlocker(openingTodo: Bool) -> String? {
    if workspaceMode == .dictionary {
      if rosterPage.isReading { return "请先完成或取消声音登记" }
      if rosterPage.hasPendingTermMoves { return "请先完成或取消术语分类" }
    }
    if workspaceMode == .library || (workspaceMode == .todos && todoSourceSession != nil),
      todoPage.candidateSurface != .meeting
    {
      return "请先完成或取消待办编辑"
    }
    guard openingTodo || (workspaceMode == .todos && todoSourceSession == nil) else { return nil }
    return todoPage.localFindBlocker
  }

  /// 调用方刚在后台核实过来源。连续从查找打开别处，只保留第一次离开的页面。
  func openLocalFindResult(_ destination: LocalFindDestination) -> String? {
    switch destination {
    case .meeting(let directory, let hit):
      if let blocker = localFindBlocker(openingTodo: false) { return blocker }
      rememberLocalFindOrigin()
      // 新结果用自己的阅读位置。同一场重新进也按默认页或命中原话打开。
      let reading = MeetingPageMemory()
      reading.contentsCollapsed = meetingPageMemory.contentsCollapsed
      reading.railCollapsed = meetingPageMemory.railCollapsed
      meetingPageMemory = reading
      librarySelectedMeetingID = nil
      librarySelectedTab = .onePage
      libraryTabScrollOffsets = [:]
      let seconds = hit.flatMap { TranscriptAnchor(timecode: $0.timestamp).seconds }
      let key = hit.map { TranscriptSpeakerNaming.overrideKey(timestamp: $0.timestamp, index: $0.lineIndex) }
      openLibrary(
        focus: directory, from: .localFind, transcriptSeconds: seconds,
        transcriptLineKey: seconds == nil ? nil : key, opensTranscript: hit != nil)
    case .todo(let id, let snapshot):
      if let blocker = localFindBlocker(openingTodo: true) { return blocker }
      guard let item = snapshot.state.todos.first(where: { $0.id == id && $0.removedAt == nil }) else {
        return "这条待办已移走"
      }
      rememberLocalFindOrigin()
      if localFindOrigin?.todos == nil { localFindOrigin?.todos = todoPage.findPlace }
      todoPage.openFindItem(item, snapshot: snapshot)
      todoSourceSession = nil
      workspaceMode = .todos
    case .missing, .changed, .unavailable:
      return "请重新查找"
    }
    return nil
  }

  func openLocalFindRecording() -> String? {
    if let blocker = localFindBlocker(openingTodo: false) { return blocker }
    guard let expected = localFind.recording, let recordingSession, recordingSession.phase.isBusy,
      recordingSession.currentMeetingDirectory?.standardizedFileURL == expected.standardizedFileURL
    else { return "这场会已结束，请重新查找。" }
    // 走原有的会中入口。selectCockpit 同时关闭面板，清掉上次结果的来处。
    returnToMeeting()
    return nil
  }

  func openLocalFindAllQuotes(query: String) -> String? {
    if let blocker = localFindBlocker(openingTodo: false) { return blocker }
    libraryGlobalSearchQuery = query
    openLibrary()
    return nil
  }

  func openLocalFindAllTodos(query: String) -> String? {
    if let blocker = localFindBlocker(openingTodo: true) { return blocker }
    todoPage.openFindSearch(query)
    showTodos()
    return nil
  }

  private func rememberLocalFindOrigin() {
    isLocalFindPresented = false
    guard localFindOrigin == nil else { return }
    localFindOrigin = LocalFindOrigin(
      place: place, selectedID: librarySelectedMeetingID, tab: librarySelectedTab,
      tabOffsets: libraryTabScrollOffsets,
      reading: meetingPageMemory, todoSource: todoSourceSession, todoMeeting: todoOpenedMeeting,
      todoReading: todoSourceReading)
  }

  var canReturnFromTodoToFind: Bool { localFindOrigin?.todos != nil }

  func returnToLocalFind() {
    guard let origin = localFindOrigin else { return }
    if let todos = origin.todos {
      if let blocker = todoPage.localFindBlocker {
        todoPage.actionError = blocker
        return
      }
      todoPage.restoreFindPlace(todos)
    }
    localFindOrigin = nil
    clearLibraryJump()
    openedMeetingDirectory = nil
    librarySelectedMeetingID = origin.selectedID
    librarySelectedTab = origin.tab
    libraryTabScrollOffsets = origin.tabOffsets
    meetingPageMemory = origin.reading
    libraryRefreshGeneration &+= 1
    todoSourceSession = origin.todoSource
    todoOpenedMeeting = origin.todoMeeting
    // 两个来源属性的 didSet 都会清空问答回程，最后才恢复 place。
    if origin.place.mode == .cockpit, recordingSession?.phase.isBusy != true {
      restore(WorkspacePlace(mode: .library))
    } else {
      restore(origin.place, todoReading: origin.todoReading)
    }
    localFind.returning = true
    isLocalFindPresented = true
  }

  /// 改走侧栏、⌘L 或外部入口，不让旧结果在下次返回时重新冒出来。
  private func leaveLocalFind() {
    localFind.close()
    if isLocalFindPresented { isLocalFindPresented = false }
    localFindOrigin = nil
    if meetingOrigin == .localFind { meetingOrigin = .library }
  }

  /// 打开主窗内的会议库。`focus` 选中一场会议，`origin` 是从哪点开的，返回就回那里。
  /// `opensTranscript` 时再打开完整转写：有秒数就定位，没有就停在顶部。
  /// 进库会加重挂代次，会议库视图重建，这两个字段交给新建的 model。
  /// 「最近」只在词典页，点的时候会议库不在树上，没有一条已经挂着再收请求的路径。
  public func openLibrary(
    focus: URL? = nil,
    from origin: MeetingReturn = .library,
    transcriptSeconds: TimeInterval? = nil,
    transcriptLineKey: String? = nil,
    opensTranscript: Bool = false
  ) {
    let directory = focus?.standardizedFileURL
    let opens = directory != nil && (opensTranscript || transcriptSeconds != nil)
    selectLibrary(focus: directory, from: origin)
    libraryOpensTranscript = opens
    libraryTranscriptSeconds = opens ? transcriptSeconds : nil
    libraryTranscriptLineKey = opens ? transcriptLineKey : nil
    activateMainWindow()
  }

  /// 带进会议库的转写定位已经用掉，或者不再要了。
  func clearLibraryJump() {
    libraryOpensTranscript = false
    libraryTranscriptSeconds = nil
    libraryTranscriptLineKey = nil
  }

  /// 首页导入的录音落地，接着打开那场。人可能正在用别的 App，不把主窗拉到前面。
  func openImportedMeeting(directory: URL) {
    selectLibrary(focus: directory, from: .home)
  }

  /// 收割箱「最近」。进入会议库并打开那场的完整转写，轨停在会议库，不进待办；返回回词典。
  public func openRecentHarvestMeeting(directory: URL, seconds: TimeInterval?) {
    openLibrary(focus: directory, from: .dictionary, transcriptSeconds: seconds, opensTranscript: true)
  }

  /// 首页确认框的「去认名」。进会议库，打开那场的完整转写和发言人核对。
  func openSpeakerReview(directory: URL) {
    meetingPageMemory.opensSpeakerReview = true
    openLibrary(focus: directory, from: .home, opensTranscript: true)
  }

  private func selectLibrary(focus: URL? = nil, from origin: MeetingReturn = .library) {
    if origin != .localFind { leaveLocalFind() }
    libraryImportHandler = nil
    libraryRescanHandler = nil
    reconcileInterruptedMeetingsIfNeeded()
    // 迁移前 ⌘L / 菜单栏进库会把会议库 model 整个 remount,终态横幅、失败保留的纪要
    // 草稿与导入错误随之清空。所有权搬到 app 生命周期协调者后要自己补回这个边界,
    // 否则它们会粘死一整个会话(快照优先于磁盘,还会遮住磁盘真相)。
    // 只收已经结算完的呈现态,运行中的任务与散会待处理输入一律不碰。
    postMeetingTasks.dismissSettledFeedback()
    clearLibraryJump()
    openedMeetingDirectory = focus?.standardizedFileURL
    meetingOrigin = focus == nil ? .library : origin
    meetingTrail = []
    libraryRefreshGeneration &+= 1
    workspaceMode = .library
  }

  /// 会议页的返回。直接切页，不当成重新进去：词典自己的来处、首页的搜索和筛选都留着。
  /// 回会议库不经过这里，由会议库把详情推出去。
  func returnFromMeeting(to target: MeetingReturn) {
    switch target {
    case .home: workspaceMode = .home
    case .dictionary: workspaceMode = .dictionary
    case .cockpit: showCockpit()
    case .todos: closeTodoSource()
    case .localFind: returnToLocalFind()
    case .library, .previousMeeting: break
    }
  }

  private var place: WorkspacePlace {
    guard workspaceMode == .library else { return WorkspacePlace(mode: workspaceMode, trail: meetingTrail) }
    return WorkspacePlace(
      mode: .library, meeting: openedMeetingDirectory, origin: meetingOrigin, trail: meetingTrail)
  }

  private func restore(_ place: WorkspacePlace, todoReading: TodoSourceReading? = nil) {
    if place.mode == .todos, todoSourceSession != nil {
      // 只有从查找回来才恢复刚读到的那句。从设置或名册返回，仍按原出处打开。
      todoSourceReading = todoReading ?? TodoSourceReading()
    }
    if place.mode == .library {
      clearLibraryJump()
      openedMeetingDirectory = place.meeting
      meetingOrigin = place.origin
    }
    meetingTrail = place.trail
    workspaceMode = place.mode
    activateMainWindow()
  }

  /// 进首页。从别的页重新进来是干净的，不带上次的搜索和筛选。
  public func showHome() {
    leaveLocalFind()
    HangSentinel.shared.note("workspace:home")
    if workspaceMode != .home {
      homeSearchQuery = ""
      homeMeetingFilter = .all
    }
    workspaceMode = .home
    activateMainWindow()
  }

  /// 打开我的待办。再点这一格时收起来源会议,回到列表。
  public func showTodos() {
    leaveLocalFind()
    HangSentinel.shared.note("workspace:todos")
    todoSourceSession = nil
    workspaceMode = .todos
    activateMainWindow()
  }

  /// 待办来源回跳。轨保持待办高亮;会议页先选中这场,再按秒跳到转写。
  public func openTodoSource(directory: URL, seconds: TimeInterval?) {
    HangSentinel.shared.note("todos:open-source")
    todoSourceSession = TodoSourceSession(
      directory: directory.standardizedFileURL,
      seconds: seconds
    )
    workspaceMode = .todos
    activateMainWindow()
  }

  public func closeTodoSource() {
    HangSentinel.shared.note("todos:return")
    todoSourceSession = nil
  }

  public func showCockpit() {
    selectCockpit()
    activateMainWindow()
  }

  /// 进设置页。记住从哪来,Esc 按原路回去——设置是一页,不是模态,
  /// 关掉它应该回到你刚才在看的东西,而不是固定弹回某一处。
  public func showRecoverySettings(_ request: RecoverySettingsRequest) {
    recoverySettingsRequest = request
    showSettings(section: .providers)
  }

  public func showSettings(section: SettingsSection? = nil) {
    leaveLocalFind()
    if let section { settingsSection = section }
    let isReturning = workspaceMode == .dictionary && placeBeforeDictionary.mode == .settings
    if workspaceMode != .settings, !isReturning {
      // 设置 → 词典 → 「最近」的会，又进设置：前一次设置从来路里去掉，否则一路返回会绕回来。
      if place.isUnderDictionary, placeBeforeDictionary.mode == .settings {
        placeBeforeDictionary = placeBeforeSettings
      }
      placeBeforeSettings = place
    }
    HangSentinel.shared.note("workspace:settings")
    workspaceMode = .settings
    activateMainWindow()
  }

  public func showDictionary() {
    leaveLocalFind()
    // 从词典点开的会里再点「词典」也是折回来。
    let isReturning =
      place.isUnderDictionary || (workspaceMode == .settings && placeBeforeSettings.isUnderDictionary)
    if workspaceMode != .dictionary, !isReturning { placeBeforeDictionary = place }
    workspaceMode = .dictionary
    activateMainWindow()
  }

  public func leaveDictionary() {
    guard workspaceMode == .dictionary else { return }
    restore(placeBeforeDictionary)
  }

  /// 从设置页退出,回到进来之前那一页、那一场。
  public func leaveSettings() {
    guard workspaceMode == .settings else { return }
    restore(placeBeforeSettings)
  }

  /// 只把主窗内容切到驾驶舱,不唤起任何窗口。主窗自己挂载时用它:此时新窗还没登记,
  /// 唤起会把登记着的旧窗(关闭后仍被持有)重新前置。
  public func selectCockpit() {
    leaveLocalFind()
    workspaceMode = .cockpit
  }

  /// ⌘L 在驾驶舱与会议库之间切换;录制期间也只是导航,不会调用 `stop()`。
  public func toggleWorkspaceMode() {
    switch workspaceMode {
    case .cockpit:
      openLibrary()
    case .home, .library, .settings, .dictionary, .todos:
      showCockpit()
    }
  }

  /// App 运行期间的云端临时录音过期检查(票 06):一个低频计时器(每 5 分钟看一次墙上时间,满 1 小时才真查)
  /// 加系统唤醒通知(醒来立刻看一次),另由会后任务结束顺带触发。只在 App 入口调用一次;验证程序构造
  /// `AppCoordinator` 不会带起计时器。
  public func startRemoteAudioExpiryChecks(tickInterval: TimeInterval = 300) {
    guard remoteAudioExpirySchedule == nil else { return }
    let schedule = RemoteAudioExpiryCheckSchedule(tasks: postMeetingTasks)
    schedule.attach()
    remoteAudioExpirySchedule = schedule
    let timer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) {
      _ in
      MainActor.assumeIsolated { schedule.tick() }
    }
    // 到期判断按墙上时间,计时器早晚一分钟无妨;给系统合并唤醒的余地。
    timer.tolerance = min(60, tickInterval / 5)
    remoteAudioExpiryTimer = timer
    remoteAudioExpiryWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { schedule.tick() }
    }
  }

  /// 接着做散会后漏掉的声音核对。启动时找一次，之后每次接上盘再找一次，会议可能就在那块盘上。
  public func startVoiceprintReviews(dictionary: DictionaryStore) {
    LiveVoiceprintReview.shared.resume(meeting: meetingStore, dictionary: dictionary)
    guard voiceprintReviewMountObserver == nil else { return }
    voiceprintReviewMountObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didMountNotification, object: nil, queue: .main
    ) { [meetingStore] _ in
      Task { @MainActor in LiveVoiceprintReview.shared.resume(meeting: meetingStore, dictionary: dictionary) }
    }
    // 必须在通知里同步做完，之后进程就没了。
    voiceprintReviewQuitObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil
    ) { _ in LiveVoiceprintReview.willQuit() }
  }

  /// 启动时先找出有 request_id 的精转任务，再修复真正的孤儿过程态；顺序不能反，
  /// 否则尚可续查的会议会先被误标 interrupted。
  public func reconcileInterruptedMeetings() {
    // 启动时存放会议的磁盘没接上,这一遍什么都查不到;接上后再进会议库时补做(recording-disk-safety)。
    didReconcileInterruptedMeetings = meetingStore.isStorageReachable()
    // 待办和会议在同一块盘上，盘接上后补做时一起查。词典每次切页都查。
    todoStore.mergeConflictCopies()
    let recoveries =
      postMeetingPipelineResolver == nil
      ? [] : meetingStore.pendingPostMeetingRecoveries()
    repairInterruptedMeetings(besides: recoveries)
    startPostMeetingRecoveries(recoveries)
    // 已完成、最终失败会议里还「待清理」的云端临时录音,以及签名已失效的待清理录音再删一次:
    // 只删不传,不计费(#257 第 4 条;票 06)。正在续查的会议这里返回 busy,由续查开头自己删已过期的。
    postMeetingTasks.startPendingRemoteAudioCleanups()
  }

  private func repairInterruptedMeetings(besides recoveries: [PostMeetingRecoveryCandidate]) {
    var activeDirectories = Set(
      recoveries.map { $0.paths.directory.standardizedFileURL }
    )
    // `PostMeetingPipeline.run` 先清 requestID 再置 `.processing`,这段窗口里会议对
    // 恢复扫描不可见(jobs 为空),不并进排除集就会被当场改写成 `.interrupted`。
    // 长会议这个窗口是分钟级,一次性闩锁挡不住 `reconcileInterruptedMeetings()` 的公开调用。
    activeDirectories.formUnion(postMeetingTasks.activeDirectories)
    if let recordingDirectory = recordingSession?.currentMeetingDirectory {
      activeDirectories.insert(recordingDirectory.standardizedFileURL)
    }
    activeDirectories.formUnion(
      (recordingSession?.directoriesAwaitingEndingSave ?? []).map(\.standardizedFileURL))
    hasUnsavedRepair = false
    meetingStore.reconcileInterruptedMeetings(
      excludingAnyOf: activeDirectories, onUnsaved: { hasUnsavedRepair = true })
  }

  private func reconcileInterruptedMeetingsIfNeeded() {
    if !didReconcileInterruptedMeetings {
      reconcileInterruptedMeetings()
    } else if hasUnsavedRepair {
      // 只补没写进去的那一步,不重发续查和云端清理。
      repairInterruptedMeetings(
        besides: postMeetingPipelineResolver == nil
          ? [] : meetingStore.pendingPostMeetingRecoveries())
    }
  }

  /// 续查的所有权、抢占语义(`superseded` 静默退出)与失败写盘都在协调者里;
  /// 这里只负责登记并刷新一次会议库。完成后的刷新由会议库自己订阅协调者完成,
  /// 不再 bump `libraryRefreshGeneration`——终态已不依赖任何 View 存活。
  private func startPostMeetingRecoveries(
    _ candidates: [PostMeetingRecoveryCandidate]
  ) {
    for candidate in candidates where postMeetingTasks.startRecovery(candidate, automatic: true) {
      libraryRefreshGeneration &+= 1
    }
  }

  /// 唤起主工作台窗口。优先使用工作台自己登记的窗口(批4 后设置只剩主窗 sheet,
  /// 无独立设置窗可误前置);主窗真被关掉时再走 SwiftUI 的重开动作。
  public func activateMainWindow() {
    guard !suppressesMainWindowActivation else { return }
    let application = NSApplication.shared
    application.activate(ignoringOtherApps: true)
    let registeredWindow =
      mainWindow
      ?? application.windows.first { $0.identifier == Self.mainWindowIdentifier }
    if let registeredWindow {
      // 重新前置的可能是关闭过又保留的同一窗口:经登记入口让呈现宿主重新观察前后台。
      registerMainWindow(registeredWindow)
      if registeredWindow.isMiniaturized {
        registeredWindow.deminiaturize(nil)
      }
      registeredWindow.makeKeyAndOrderFront(nil)
      return
    }

    application.sendAction(#selector(NSWindow.newWindowForTab(_:)), to: nil, from: nil)
  }

  /// 打开设置:挂起设置请求并唤起主窗(批4:设置唯一容器)。
  /// 主窗在场走 onChange 即时切换;刚被重开的主窗在 onAppear 消费挂起标志补发。
  /// 无主窗的重开不在这里做——`newWindowForTab` 对本 App 是空转(真机实测),
  /// 由菜单命令侧用 SwiftUI openWindow(id:) 重开,见 JustSaidApp。
  public func openSettings() {
    activateMainWindow()
    pendingSettingsRequest = true
  }

  /// 主窗当前是否可见(菜单命令用它决定走前置还是 openWindow 重开)。
  public var hasVisibleMainWindow: Bool {
    NSApplication.shared.windows.contains {
      $0.identifier == Self.mainWindowIdentifier && $0.isVisible
    }
  }

  /// 直接结束的路由（2026-12-04 起只剩提醒胶囊的「结束记录」走它；菜单栏与 App 菜单改走
  /// 结束选择，见 `requestEndMeeting`）：主窗注册了结束入口就用它（含闲聊确认），否则按未封口
  /// 闲聊挂起或直收。从 `installMenuBarIfNeeded` 拆出，让验证宿主不装菜单栏也能接上同一条路由。
  func installEndMeetingRoute(recordingSession: RecordingSession, summaryFeed: LiveSummaryFeed) {
    endMeetingDirectly = { [weak self, weak recordingSession, weak summaryFeed] in
      guard let recordingSession else { return }
      // 主窗注册的直接结束入口(08-14 捎带):未封口的闲聊会先弹
      // 「封口并结束/撤销并结束/返回」确认;不弹结束选择。
      if let requestEndMeeting = self?.requestEndMeetingHandler {
        // 先把主窗唤到前台:确认对话挂在主窗上,窗口最小化/被压在后面时
        // 对话弹在看不见的地方,菜单点击看起来毫无反应(与 onStartMeeting
        // 前置 showCockpit 同一先例)。
        self?.activateMainWindow()
        requestEndMeeting()
        return
      }
      // F-C4(08-15):主窗不在且有未封口闲聊时,不再静默 stop——唤起主窗并挂起请求,
      // 主窗 onAppear 注册 handler 后异步补发,走与主窗完全一致的确认流。
      // 没有未封口闲聊(或元数据读不出来)才退回直接收尾:那种情况下确认流本来就会
      // 直通 endMeeting,没有内容会丢。
      if let self, self.hasOpenChatRange(recordingSession: recordingSession) {
        self.pendingEndMeetingRequest = true
        self.bringUpMainWindow()
        return
      }
      self?.beginFinishingMeeting()
      let sleepEndOrigin = self?.takeSleepEndOrigin() ?? .endChoice
      Task { @MainActor in
        defer { self?.endFinishingMeeting() }
        await recordingSession.stop(sleepEndOrigin: sleepEndOrigin)
        summaryFeed?.ingest(recordingSession.liveSegments)
        let directory = recordingSession.currentMeetingDirectory
        summaryFeed?.stop(runPostMeeting: false)
        if recordingSession.phase == .completed {
          summaryFeed?.startPostMeetingProcessing(for: directory)
        }
        // 从菜单栏结束会议时主窗可能是关着的,直接把这场会议的产物页摆到用户面前。
        self?.openLibrary(focus: directory)
      }
    }
    finishPausedMeetingDirectly = { [weak self, weak recordingSession, weak summaryFeed] in
      guard let self, let recordingSession, recordingSession.phase == .recording,
        recordingSession.sleepPause != nil
      else { return }
      // 未封口的闲聊按结束选择的默认动作封口在暂停点(与主窗那条路一致),不另弹框。
      self.closeOpenChatRangeAtPause(recordingSession: recordingSession)
      self.beginFinishingMeeting()
      defer { self.endFinishingMeeting() }
      await recordingSession.stop(sleepEndOrigin: .newMeeting)
      summaryFeed?.ingest(recordingSession.liveSegments)
      let directory = recordingSession.currentMeetingDirectory
      summaryFeed?.stop(runPostMeeting: false)
      if recordingSession.phase == .completed {
        summaryFeed?.startPostMeetingProcessing(for: directory)
      }
    }
  }

  private func closeOpenChatRangeAtPause(recordingSession: RecordingSession) {
    guard let directory = recordingSession.currentMeetingDirectory else { return }
    let paths = MeetingPaths(directory: directory)
    guard let id = recordingSession.currentMeetingID,
      let metadata = try? meetingStore.read(from: paths),
      let open = ExclusionUI.openRange(in: metadata.excludedRanges ?? [])
    else { return }
    // 目录可能已换成另一场,那时读到的是那一场的闲聊,不替它封口。
    _ = try? meetingStore.writeIfSameMeeting(id, at: paths) {
      try meetingStore.closeExcludedRange(id: open.id, end: recordingSession.meetingElapsed(), at: paths)
    }
    isChatExclusionOpen = false
  }

  public func installMenuBarIfNeeded(
    recordingSession: RecordingSession,
    summaryFeed: LiveSummaryFeed,
    providerSettings _: ProviderSettingsStore
  ) {
    registerRecordingSession(recordingSession)
    // 先续跑仍有 request_id 的精转；其余过程态才是上次留下的孤儿。
    reconcileInterruptedMeetingsIfNeeded()

    guard menuBar == nil else { return }

    installEndMeetingRoute(recordingSession: recordingSession, summaryFeed: summaryFeed)

    let controller = makeMenuBarController(recordingSession: recordingSession)
    controller.install()
    menuBar = controller
    GlobalHotkeyManager.shared.install { [weak self] action in
      switch action {
      case .mark:
        self?.requestMark()
      case .chat:
        if let nowOpen = self?.requestToggleChat() {
          self?.presentActionFeedback(nowOpen ? "闲聊中" : "闲聊结束")
        }
      case .pauseMicrophone:
        if let nowPaused = self?.requestToggleMicrophonePause() {
          self?.presentActionFeedback(nowPaused ? "麦克风已暂停" : "麦克风已恢复")
        }
      }
    }
  }

  /// 菜单栏图标与它的右键菜单接到协调者的各个入口。拆出来让验证程序不装进系统菜单栏也能拿到同一套接线。
  func makeMenuBarController(recordingSession: RecordingSession) -> MenuBarController {
    MenuBarController(
      recordingSession: recordingSession,
      onStartMeeting: { [weak self] in
        self?.requestStartMeeting()
      },
      onEndMeeting: { [weak self] in self?.requestEndMeeting() },
      onMarkNote: { [weak self] in
        // 与右栏补充记录区「标记重点」同一入口(G9/F-C7);全局热键也走 requestMark()。
        self?.requestMark()
      },
      onActivateMainWindow: { [weak self] in
        self?.bringUpMainWindow()
      },
      onOpenLibrary: { [weak self] focus in
        self?.openLibrary(focus: focus)
      },
      onToggleRecordingPause: { [weak self] in
        self?.toggleRecordingPause(origin: .statusItem)
      },
      // 与 App 菜单「设置…」同一条路:挂起请求再唤起主窗;主窗关着时重开后由 onAppear 补弹。
      onOpenSettings: { [weak self] in
        self?.pendingSettingsRequest = true
        self?.bringUpMainWindow()
      },
      markHotkey: {
        let hotkeys = GlobalHotkeyManager.shared
        return MenuBarController.shownHotkey(
          hotkeys.configuration(for: .mark), registrationFailed: hotkeys.statusIsError(for: .mark))
      }
    )
  }
}

/// 关闭最后一个窗口不终止应用——菜单栏常驻,后台录音继续(T11)。
/// 必须通过 SwiftUI 的 `@NSApplicationDelegateAdaptor` 安装:直接赋值 `NSApp.delegate`
/// 会在 AppKit 初始化早期触发 abort(2026-07-29 崩溃日志实证:
/// NSApplication.init → _NSInitializeAppContext → _RegisterApplication → abort)。
/// 另一个坑(2026-08-16 实证):这个 adaptor delegate 的 `applicationDidFinishLaunching`
/// **不会被调用**(哨兵曾接在这里,三次真机运行零启动痕迹)——写在这里的启动逻辑
/// 是无声的死代码。启动期副作用一律走 `JustSaidApp` 的静态引导。
public final class JustSaidAppDelegate: NSObject, NSApplicationDelegate {
  /// 应用更新器(App 层)安装的最终退出守卫;nil = 更新器未启用,只剩下面的退出确认。
  /// 守卫只对当前这次由 Sparkle Updater 发出的退出请求读取忙碌状态。
  @MainActor public static var terminationGuard: (() -> NSApplication.TerminateReply)?
  /// 普通退出只有返回 terminateLater 时才经回调交付最终选择。
  @MainActor public static var quitConfirmation:
    (@MainActor (@escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply)?
  @MainActor var cancelVoiceprintImports: @MainActor () -> Void = { VoiceprintImportQueue.shared.cancelAll() }
  @MainActor var replyToTermination: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// 更新器守卫先判:Sparkle 发起的退出由它拦下或放行(cancel / later);
  /// 其余退出它一律给 terminateNow,先结束编辑让输入框草稿按失焦契约提交,再交给退出确认。
  /// 这里不因编辑器拒绝结束编辑而取消:普通退出原本就不看编辑状态,只补上草稿提交。
  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let updaterReply = Self.terminationGuard?() ?? .terminateNow
    guard updaterReply == .terminateNow else { return updaterReply }
    _ = AppUpdateInteraction.endEditing(in: sender.windows)
    // 等答复时仍可能取消退出。队列取消后不补跑，只在普通退出确定时清理。
    let reply = Self.quitConfirmation?({ [self] accepted in
      if accepted, VoiceprintMode.current.includesSelf { cancelVoiceprintImports() }
      replyToTermination(accepted)
    }) ?? .terminateNow
    if reply == .terminateNow, VoiceprintMode.current.includesSelf { cancelVoiceprintImports() }
    return reply
  }
}

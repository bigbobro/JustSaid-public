import Combine
import Foundation
import Synchronization

/// 会后长任务的操作类型。identity 已经保证「同一场会议同一时刻至多一个任务」,
/// kind 选择完整或纯纪要工厂,并把快照路由到界面槽位(精转 / 纪要 / 英文重试)。
public enum PostMeetingOperationKind: String, Hashable, Sendable {
  /// `pipeline.run(input)`:会中结束自动流程与会议库「重新精转」。
  case fullPostMeeting
  /// `pipeline.resume(candidate)`:启动续查已有 request_id。
  case recovery
  /// `regenerateMinutes`:用户点「生成纪要」(中文主产物,可含英文)。
  case minutes
  /// `regenerateMinutes([.english])`:英文版局部失败重试。
  case englishMinutes
  /// 外部录音导入(落盘后链式启动精转)。
  case importRecording
}

/// 云端临时录音重试有没有开始。
public enum RemoteAudioCleanupStart: Equatable, Sendable {
  case started
  /// 这场会议已有会后任务或重试在跑,这次不起。
  case busy
  /// 存储未配置或缺少必需字段。
  case storageUnavailable
  /// 读取失败，不推断为缺项。
  case credentialsUnconfirmed
  /// 准入前被取消，或请求依据的状态已经变化。
  case superseded
}

/// 主线程捕获目标，后台解析；跨越任何一次等待后，准入方仍需在主线程核对版本。
public struct RemoteCleanupStorageRequest: Sendable {
  let resolve: @Sendable () throws -> any StorageProvider
  let isCurrent: @MainActor @Sendable () -> Bool

  package init(
    resolve: @escaping @Sendable () throws -> any StorageProvider,
    isCurrent: @escaping @MainActor @Sendable () -> Bool
  ) {
    self.resolve = resolve
    self.isCurrent = isCurrent
  }

  package init(_ storage: any StorageProvider) {
    self.init(resolve: { storage }, isCurrent: { true })
  }

  @MainActor fileprivate func load() async throws -> any StorageProvider {
    guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
    return try await Task.detached(priority: .utility, operation: resolve).value
  }
}

public enum PostMeetingRecoveryStart: Equatable, Sendable {
  case started
  case changed
  case audioDeleted
  case unavailable
}

/// 运行期过期检查是谁发起的(票 06)。
public enum ExpiredRemoteAudioCheckTrigger: Int, Comparable, Sendable {
  /// 某个会后任务(精转、重转、续查、生成纪要、清理)刚结束:跳过最近一个检查间隔内已经试过的会议,
  /// 清理任务自己的结束不会因此再起同一场会议的清理。
  case taskSettled
  /// 低频周期检查(含睡眠唤醒后的补查):本次检查里每场有过期条目的会议各试一次。
  case periodic

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 一次运行期过期检查的结果(票 06),给日志与验证程序用,不含对象地址。
public struct ExpiredRemoteAudioCheckReport: Sendable {
  public let trigger: ExpiredRemoteAudioCheckTrigger
  /// 当前存储配置能读出。读不出时不扫库、不起清理。
  public let storageAvailable: Bool
  /// 有「运行期可重试」过期条目的会议场数(节流与 busy 之前)。
  public let candidates: Int
  /// 这次真正起了清理的会议。
  public let started: [MeetingPaths]
}

/// 每场会议当前(或最近一次)会后任务的短状态快照。
///
/// 刻意**不**存 `PostMeetingProgress` 本身:`.minutesWriting` 每帧都带全量纪要正文,
/// app 生命周期对象里存"最新进度"会让整篇纪要常驻内存。这里只留派生出的短文案。
public struct PostMeetingTaskSnapshot: Equatable, Sendable {
  public let kind: PostMeetingOperationKind
  public let stage: PostMeetingStage
  public let runID: UInt64
  public let localOffline: LocalOfflineProgress?

  public init(
    kind: PostMeetingOperationKind, stage: PostMeetingStage, runID: UInt64,
    localOffline: LocalOfflineProgress? = nil
  ) {
    self.localOffline = localOffline
    self.kind = kind
    self.stage = stage
    self.runID = runID
  }
}

/// 正在生成的纪要正文实时副本。与盘上 `.md.partial` 由同一个节流回调喂出,
/// 所以二者逐字节一致(08-08 R6/AC7)。成功即清(真产物落盘让位),
/// 失败保留作取证,新一轮生成开始时清掉。
public struct PostMeetingLiveMinutesDraft: Equatable, Sendable {
  public let language: MeetingLanguage
  public let content: String

  public init(language: MeetingLanguage, content: String) {
    self.language = language
    self.content = content
  }
}

/// 协调者的**变更后**通知。刻意不用 `ObservableObject.objectWillChange`:
/// 那是变更前信号,订阅方读到的还是旧值。
public enum PostMeetingTaskEvent: Sendable {
  /// 阶段文案或实时纪要草稿变了,界面重画即可。
  case stateChanged(identity: String)
  /// 终态已写盘,磁盘产物可能变了,会议库应 `reload()`。
  case artifactsChanged(identity: String)
  /// 外部录音已落地。导航由**发起导入的那个 view 侧对象**自己决定要不要做——
  /// 协调者完成时不得改动用户当前选中的会议。
  case imported(directory: URL)
}

/// 会后长任务的唯一所有者(app 生命周期)。
///
/// 背景(08-10):九个生产启动入口里四个完全没有 owner,而会议库 model 挂在
/// `.id(libraryRefreshGeneration)` 上,⌘L 就会重建它、清空阶段字典,同一场会议因此
/// 能被启动第二次(两份 LLM 账单、两个 writer 写同一批文件)。View / 窗口级 ViewModel
/// 从此只观察这里的快照,不再自己持有任务。
///
/// 红线:
/// - **移除 handle 时绝不 `cancel()`**。窗口与 View 销毁只释放呈现,不触碰任务。
/// - 终态写盘先于任何身份/世代卫,孤立的失败运行也要留下诊断。
/// - `PostMeetingProgressChannel` 是单消费者、无重放,所以进度只在这里消费一次,
///   界面读快照,不得自己 `for await`。
@MainActor
public final class PostMeetingTaskCoordinator {
  public typealias PipelineResolver = @MainActor () async throws -> PostMeetingPipeline
  public typealias StorageResolver = @MainActor () -> RemoteCleanupStorageRequest

  /// 变更后通知。发布顺序:先改内部状态,再 send。
  public let changes = PassthroughSubject<PostMeetingTaskEvent, Never>()
  /// 会后任务按目录互斥，补充记录按建会 UUID 归属。新挂载的首页和会议库也要拿到当前值。
  package let pendingNoteMeetings = CurrentValueSubject<Set<UUID>, Never>([])

  private let meetingStore: MeetingStore
  private let offline = LocalOfflineQueue()
  private let pipelineResolver: PipelineResolver?
  private let minutesPipelineResolver: PipelineResolver?
  private let liveNamingClientResolver: (@MainActor () async -> (any LLMClient)?)?
  private let providerVersion: (ProviderRole) -> Int
  private let postMeetingMode: () -> PostMeetingTranscriptionMode
  private let outboundNames: OutboundNames
  package var beforeLiveTranscriptDecode: (@Sendable () -> Void)?
  package var liveTranscriptDiagnostics: DiagnosticEventLedger = .shared
  private let failureContextResolver: (() -> LLMFailureContext)?
  /// 云端临时录音自动重试只要存储,不要求精转与纪要配置齐全。
  private let remoteCleanupStorageResolver: StorageResolver?
  /// 保留期上界(票 06):签名地址有效期,与 App 管线配置同源。nil = 不按时间删。
  private let remoteAudioSignedURLLifetime: TimeInterval?
  /// 墙上时间(票 06):过期判断与运行期检查的节流都用它,验证程序注入可推进的时钟。
  public let clock: @Sendable () -> Date
  /// 每场会议最近一次发起云端清理的时间,运行期「任务结束」检查据此节流,失败不打转。
  private struct CleanupStart {
    let date: Date
    let id: UUID
    // 周期检查不能抵消全量重试。保留最近一次全量准入，防止两次周期之间的全量被重复执行。
    let lastFullID: UUID?
    var settled = false

    var expiredOnly: Bool { id != lastFullID }
  }

  private var lastRemoteCleanupStart: [String: CleanupStart] = [:]
  /// 任一会后任务或清理任务结束后回调一次(票 06)。只有 App 层的过期检查调度会设它;
  /// 验证程序与其它构造点不设,行为不变。
  public var taskSettledHandler: (@MainActor () -> Void)?
  private var storageVerifiedObservation: AnyCancellable?
  /// 云端临时录音重试单独一个槽(评审 F3):删除可能卡在不响应的存储上几分钟,放进通用任务槽
  /// 会把这场会议的生成纪要、转写编辑一起锁住。只和会重传同名对象的重新精转、续查互斥。
  private var remoteCleanupTasks: [String: Task<Void, Never>] = [:]

  /// identity -> 运行中的任务句柄。移除只代表"不再是当前任务",不代表取消。
  private var tasks: [String: Task<Void, Never>] = [:]
  private var snapshots: [String: PostMeetingTaskSnapshot] = [:]
  private var recoveryAdviceByIdentity: [String: [LLMFailureContext.Feature: LLMRecoveryAdvice]] =
    [:]
  /// 精转失败的闭合原因,写盘后从 meeting.json 读回(管线按步骤记的才准),与失败快照同生同灭。
  private var transcriptionFailureCauseByIdentity: [String: PostMeetingFailureCause] = [:]
  private var liveMinutes: [String: PostMeetingLiveMinutesDraft] = [:]
  /// 运行中任务占用的会议目录,供 `reconcileInterruptedMeetings` 排除集使用。
  private var runningDirectories: [String: URL] = [:]
  /// 散会那一刻的内存态组装出的 `PostMeetingInput`,别处不存在;
  /// stop 与 `startPendingInput` 之间关窗不能把它丢掉。
  private struct PendingInput {
    let id = UUID()
    let input: PostMeetingInput
  }
  private var pendingInputs: [String: PendingInput] = [:]
  /// 散会时让位给原单的会议，见 `yieldStop`。
  private var yieldedStops: Set<UUID> = []
  private var nextRunID: UInt64 = 0
  private var lastImportError: String?
  /// 成功提示的展示门(约 5 秒)。计时器本体住在 `PostMeetingNoticeDismissal.swift`:
  /// 本文件有一条「不出现任何取消调用」的结构断言(守的是"窗口销毁不得触碰任务"),
  /// 计时器的取消与那条红线无关,混进来却会让它失去判别力。
  private let noticeDismissal: PostMeetingNoticeDismissalScheduler

  public init(
    meetingStore: MeetingStore = MeetingStore(),
    pipelineResolver: PipelineResolver? = nil,
    minutesPipelineResolver: PipelineResolver? = nil,
    liveNamingClientResolver: (@MainActor () async -> (any LLMClient)?)? = nil,
    providerVersion: @escaping (ProviderRole) -> Int = { _ in 0 },
    // The app passes the saved setting. Other hosts keep the cloud stop path unless they opt in.
    postMeetingMode: @escaping () -> PostMeetingTranscriptionMode = { .cloudBatch },
    outboundNames: OutboundNames,
    failureContextResolver: (() -> LLMFailureContext)? = nil,
    remoteCleanupStorageResolver: StorageResolver? = nil,
    remoteAudioSignedURLLifetime: TimeInterval? = PostMeetingPipelineConfiguration()
      .signedURLLifetime,
    successNoticeDelay: PostMeetingNoticeDismissalScheduler.Delay? = nil,
    clock: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.clock = clock
    self.meetingStore = meetingStore
    self.pipelineResolver = pipelineResolver
    self.minutesPipelineResolver = minutesPipelineResolver
    self.liveNamingClientResolver = liveNamingClientResolver
    self.providerVersion = providerVersion
    self.postMeetingMode = postMeetingMode
    self.outboundNames = outboundNames
    self.failureContextResolver = failureContextResolver
    self.remoteCleanupStorageResolver = remoteCleanupStorageResolver
    self.remoteAudioSignedURLLifetime = remoteAudioSignedURLLifetime
    self.noticeDismissal = PostMeetingNoticeDismissalScheduler(delay: successNoticeDelay)
  }

  // MARK: - 身份

  /// 会议身份 = 标准化目录 path。与 `AppCoordinator` 旧的 recovery key 和
  /// 会议库列表行 id 逐字节相同。
  public nonisolated static func identity(for directory: URL) -> String {
    directory.standardizedFileURL.path
  }

  private static func importIdentity(for sourceFileURL: URL) -> String {
    "import:" + sourceFileURL.standardizedFileURL.path
  }

  // MARK: - 查询

  public var hasPipelineResolver: Bool { pipelineResolver != nil }

  /// Stop routing follows the saved default mode (ticket 07 enabled it in the product).
  var usesLiveTranscriptOnStop: Bool {
    postMeetingMode() == .liveTranscript
  }

  /// 运行中任务占用的会议目录。`reconcileInterruptedMeetings` 必须把它排除:
  /// `PostMeetingPipeline.run` 先清 requestID 再置 `.processing`,这段窗口里会议对
  /// 恢复扫描不可见,不排除就会被改写成 `.interrupted`。
  public var activeDirectories: Set<URL> {
    Set(runningDirectories.values)
  }

  /// 是否有任何会后任务在跑(含尚无会议目录的录音导入)。应用更新的退出守卫只读它;
  /// 以实际 `tasks` 为准,已结算的横幅或历史待处理输入不算。
  public var hasActiveTasks: Bool {
    !tasks.isEmpty
  }

  /// 该会议是否有任何会后任务在跑。三个分裂的启动守卫统一查这一个入口——
  /// 否则同一个 model 实例内就能一边流式写纪要一边启动全量重精转。
  public func isRunning(directory: URL) -> Bool {
    tasks[Self.identity(for: directory)] != nil
  }

  /// 稿子已经写好、可以看了，还在后台认名和起标题。这期间不放行生成纪要和重转。
  public func isNamingAfterPublication(directory: URL) -> Bool {
    let identity = Self.identity(for: directory)
    guard tasks[identity] != nil, case .finished? = snapshots[identity]?.stage else { return false }
    return true
  }

  public func snapshot(forIdentity identity: String) -> PostMeetingTaskSnapshot? {
    snapshots[identity]
  }

  public func snapshot(for directory: URL) -> PostMeetingTaskSnapshot? {
    snapshots[Self.identity(for: directory)]
  }

  /// 指定槽位的阶段;当前快照属于别的操作类型时返回 nil,由调用方走磁盘兜底。
  public func stage(
    for directory: URL,
    kinds: Set<PostMeetingOperationKind>
  ) -> PostMeetingStage? {
    guard let snapshot = snapshots[Self.identity(for: directory)] else { return nil }
    return kinds.contains(snapshot.kind) ? snapshot.stage : nil
  }

  public func liveMinutesDraft(for directory: URL) -> PostMeetingLiveMinutesDraft? {
    liveMinutes[Self.identity(for: directory)]
  }

  public func recoveryAdvice(for directory: URL, feature: LLMFailureContext.Feature)
    -> LLMRecoveryAdvice?
  {
    recoveryAdviceByIdentity[Self.identity(for: directory)]?[feature]
  }

  /// 精转失败快照对应的原因;nil 时界面回落会议库条目上的磁盘值。
  public func transcriptionFailureCause(for directory: URL) -> PostMeetingFailureCause? {
    transcriptionFailureCauseByIdentity[Self.identity(for: directory)]
  }

  public var isImporting: Bool {
    snapshots.contains { key, snapshot in
      snapshot.kind == .importRecording && tasks[key] != nil
    }
  }

  public var importError: String? { lastImportError }

  public func clearImportError() {
    guard lastImportError != nil else { return }
    lastImportError = nil
    changes.send(.stateChanged(identity: "import"))
  }

  /// 进会议库时把**已经结算完的呈现态**收掉:终态快照、失败保留的纪要草稿、导入错误。
  ///
  /// 迁移前这三样都住在窗口级 `MeetingLibraryModel` 上,⌘L 一次就随 remount 清空;
  /// 搬到 app 生命周期对象后必须自己补回这个边界,否则终态横幅会粘死一整个会话
  /// (`postMeetingStage(for:)` 是快照优先于磁盘,粘死的快照会遮住磁盘真相),
  /// 失败保留的整篇纪要正文也会永久驻留内存并盖住盘上完好的 `minutes.md`。
  ///
  /// 只碰呈现:运行中的身份一律不动;`tasks` / `runningDirectories` 不动;
  /// `pendingInputs` **绝不触碰**——那是散会那一刻的唯一内存副本,散会流程正好会在
  /// `startPostMeetingProcessing` 前后穿插一次 `openLibrary()`。
  public func dismissSettledFeedback() {
    let importing = isImporting
    var dismissed = snapshots.keys.filter { tasks[$0] == nil }
    for identity in dismissed {
      snapshots.removeValue(forKey: identity)
      liveMinutes.removeValue(forKey: identity)
      recoveryAdviceByIdentity.removeValue(forKey: identity)
      transcriptionFailureCauseByIdentity.removeValue(forKey: identity)
      noticeDismissal.cancel(identity: identity)
    }
    if lastImportError != nil, !importing {
      lastImportError = nil
      dismissed.append("import")
    }
    for identity in dismissed {
      changes.send(.stateChanged(identity: identity))
    }
  }

  // MARK: - 成功提示的展示门(08-10)

  /// 会中横幅与会议库详情共用的那一条会后状态。纪要类横幅另有各自的契约
  /// (`MinutesGenerationStatusBanner` 的 F1:三种终态都必须渲染;英文局部失败条的
  /// `.none` 是"未生成"而不是"没状态"),所以**不**进这个门。
  private static let transientSuccessNoticeKinds: Set<PostMeetingOperationKind> = [
    .fullPostMeeting, .recovery,
  ]

  /// 「成功提示只活约 5 秒」与 `dismissSettledFeedback()` 是**同一个动作、两个触发点**:
  /// 都只是把已经结算完的呈现态快照丢掉,谁先到都行,不会互相打架
  /// (先到的那一方把快照收掉,后到的一方在守卫处空转)。分工:
  /// - 本门只自动收**成功终态**,且只收会中横幅那一路(见 `transientSuccessNoticeKinds`);
  /// - `dismissSettledFeedback()` 是 ⌘L 进库的边界,连失败终态、失败保留的纪要草稿、
  ///   导入错误一起收——那些**不**自动消失,得由用户的一次导航来结算。
  ///
  /// 只改呈现:磁盘状态、运行中的任务与 `pendingInputs` 一律不碰。收掉之后会议库回落
  /// 磁盘事实(成功即 `.completed` → `.none`),所以"隐藏了但快照还在、切个页面又冒出来"
  /// 在结构上不成立。
  private func scheduleSuccessNoticeDismissal(identity: String, runID: UInt64) {
    noticeDismissal.schedule(identity: identity) { [weak self] in
      self?.dismissSuccessNotice(identity: identity, expectedRunID: runID)
    }
  }

  /// 用户点「查看本场会议」:当场收掉这条成功提示,不等那 5 秒。
  /// 运行中与失败态一律不动——那两种要一直看得见。
  public func dismissSuccessNotice(for directory: URL) {
    dismissSuccessNotice(identity: Self.identity(for: directory), expectedRunID: nil)
  }

  /// 一条规则的三种写法:**当前这条快照必须正是当初排门的那条已结算成功提示**。
  /// ① `tasks[identity] == nil`:只收已结算的,运行中的进行中横幅不碰;
  /// ② `runID` 相同:同一场会进了新世代时,旧计时必须空转;
  /// ③ 当前仍是 `.finished`:失败态永不自动消失。
  /// identity 本身就是标准化会议目录,所以"另一场会议"在结构上够不着。
  ///
  /// 三条在今天的可达状态里**大面积互相遮蔽**,别把它当三条独立断言看。
  /// 08-10 逐条跑过的变异表(`swift run UIHierarchyVerification` 真实退出码):
  ///
  /// | 拿掉 | 结果 |
  /// |---|---|
  /// | ① / ② / ③ 任意**单条** | 绿(剩下的照样拦得住) |
  /// | {①,②} / {①,③} | 绿 |
  /// | **{②,③}(runID + 仍是 `.finished`)** | **红**——用例 ⑤:上一轮的旧计时把新一轮的失败提示收掉 |
  ///
  /// 即:最小的有牙变异是 **{②,③} 这一对**,严格小于"整段比对拿掉";用例 ④(新世代
  /// 运行中)被 ⑤ 严格包含——④ 那一刻三条守卫全在挡,只有三条全删才会红。
  /// ① 在计时器路径上没有任何用例看着(它承重的是点击路径 `dismissSuccessNotice(for:)`,
  /// 那一支 `expectedRunID` 为 nil、②空转),改这里之前先看一眼这张表,别以为逐条都被测过。
  private func dismissSuccessNotice(identity: String, expectedRunID: UInt64?) {
    guard
      let snapshot = snapshots[identity],
      tasks[identity] == nil,
      expectedRunID == nil || snapshot.runID == expectedRunID,
      case .finished = snapshot.stage
    else {
      return
    }
    snapshots.removeValue(forKey: identity)
    liveMinutes.removeValue(forKey: identity)
    noticeDismissal.cancel(identity: identity)
    // 盘上什么都没变,只是这条提示不再显示:会议库据此回落磁盘事实。
    changes.send(.stateChanged(identity: identity))
  }

  // MARK: - 散会握手(原 LiveSummaryFeed.pendingPostMeetingInputs)

  public func stashPendingInput(_ input: PostMeetingInput) {
    pendingInputs[Self.identity(for: input.paths.directory)] = PendingInput(input: input)
  }

  public func discardPendingInput(for directory: URL?) {
    guard let directory else { return }
    pendingInputs.removeValue(forKey: Self.identity(for: directory))
  }

  /// 路径上当前暂存输入的标识。散会时 stop 前后各读一次,变了才是「本次暂存」(repo-review-2026-12 票 14)。
  public func pendingInputID(for directory: URL?) -> UUID? {
    guard let directory else { return nil }
    return pendingInputs[Self.identity(for: directory)]?.id
  }

  /// 只在路径上的暂存输入仍是 `id` 那一份时才移除:同一路径可能已经存着下一场的输入(票 14)。
  public func discardPendingInput(for directory: URL?, ifID id: UUID) {
    guard let directory else { return }
    let identity = Self.identity(for: directory)
    if pendingInputs[identity]?.id == id { pendingInputs.removeValue(forKey: identity) }
  }

  /// 散会时看到了原单：本次输入作废，同一次录音在本次运行里不再自动建单，原单后来消失也一样。
  /// 按会议记，不影响下一场录音、用户手动确认和原单按原号接续。
  func yieldStop(of meetingID: UUID, in directory: URL) {
    yieldedStops.insert(meetingID)
    discardPendingInput(for: directory)
  }

  func hasYieldedStop(of meetingID: UUID) -> Bool { yieldedStops.contains(meetingID) }

  /// 读不出会议信息时不在这里判，由管线报失败。
  private func yieldsToOriginal(at paths: MeetingPaths) -> Bool {
    guard let metadata = try? meetingStore.read(from: paths),
      hasYieldedStop(of: metadata.id) || !meetingStore.isFirstStop(metadata, at: paths)
    else { return false }
    yieldStop(of: metadata.id, in: paths.directory)
    return true
  }

  /// 启动时消费哪一份暂存输入:`.any` 取路径上现有的(原有行为);`.only(id)` 只取 id 相符的那一份,
  /// `.only(nil)` 表示没拿到本次标识,一份也不取(票 14)。
  enum PendingInputClaim {
    case any
    case only(UUID?)

    func admits(_ id: UUID) -> Bool {
      switch self {
      case .any: true
      case .only(let expected): expected == id
      }
    }
  }

  /// 先窥后取:`PostMeetingInput` 由散会那一刻的内存态组装,别处不存在
  /// (`rebuild(from:)` 从历史快照重建 topics,有损)。启动被拒时必须原样留在手上,
  /// 否则一次"已有任务在跑"就把它永久吞掉了。
  @discardableResult
  public func startPendingInput(for directory: URL?) -> Bool {
    startPendingPostMeeting(for: directory).didStart
  }

  @discardableResult
  func startPendingInput(for directory: URL?, claim: PendingInputClaim) -> Bool {
    startPendingPostMeeting(for: directory, claim: claim).didStart
  }

  func startPendingPostMeeting(
    for directory: URL?, claim: PendingInputClaim = .any
  ) -> PostMeetingStart {
    guard let directory else { return .rejected(.noPendingInput) }
    let identity = Self.identity(for: directory)
    let claimed = pendingInputs[identity].flatMap { claim.admits($0.id) ? $0 : nil }
    if tasks[identity] != nil || remoteCleanupTasks[identity] != nil {
      // 只是忙，输入留着等重试。忙的时候已经看到原单，就和不忙时一样作废。
      if let claimed, !usesLiveTranscriptOnStop { _ = yieldsToOriginal(at: claimed.input.paths) }
      return .busy
    }
    guard let pending = claimed else {
      return .rejected(.noPendingInput)
    }
    let result = startFullPostMeeting(pending.input)
    if result.didStart, pendingInputs[identity]?.id == pending.id {
      pendingInputs.removeValue(forKey: identity)
    }
    return result
  }

  // MARK: - 启动入口

  @discardableResult
  public func startFullPostMeeting(_ input: PostMeetingInput) -> PostMeetingStart {
    if usesLiveTranscriptOnStop { return startLiveTranscript(at: input.paths, input: input) }
    let identity = Self.identity(for: input.paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil else { return .busy }
    guard startCloudPostMeeting(input) else { return .rejected(.cloudUnavailable) }
    return snapshots[identity].map { .started($0.runID) } ?? .rejected(.cloudUnavailable)
  }

  @discardableResult
  public func startLiveTranscript(at paths: MeetingPaths) -> PostMeetingStart {
    startLiveTranscript(at: paths, input: nil)
  }

  /// Retry of a stop-time local run. It stays on the local route whatever the current mode is.
  @discardableResult
  public func startLiveTranscript(_ input: PostMeetingInput) -> PostMeetingStart {
    startLiveTranscript(at: input.paths, input: input)
  }

  private func startLiveTranscript(
    at paths: MeetingPaths, input: PostMeetingInput?
  ) -> PostMeetingStart {
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil else { return .busy }
    guard let snapshot = try? meetingStore.readTranscriptSnapshot(at: paths) else {
      return .rejected(.meetingChanged)
    }
    if let rejection = LiveTranscriptRoute.rejection(in: snapshot) { return .rejected(rejection) }
    guard !refusesMixedMeetings(at: paths) else { return .rejected(.meetingChanged) }
    let expected = PostMeetingRecoveryRun(snapshot.metadata)
    let namingIsCurrent = namingValidation()
    let runID = launchRun(
      identity: identity, directory: paths.directory, kind: .fullPostMeeting,
      broadcastsRecovery: false, isLiveTranscript: true
    ) { channel in
      let naming = namingIsCurrent() ? await self.liveNamingClientResolver?() : nil
      var pipeline = PostMeetingPipeline(
        liveNamingClient: naming, meetingStore: self.meetingStore,
        outboundNames: self.outboundNames, onProgress: { channel.yield($0) })
      pipeline.namingIsCurrent = namingIsCurrent
      let notice = try await pipeline.runLiveTranscript(
        at: paths, input: input, expecting: expected, beforeDecode: self.beforeLiveTranscriptDecode,
        diagnosticLedger: self.liveTranscriptDiagnostics
      ).notice
      // 稿子已经换上，上一次本机转写的结果不再说。没成时留着，会议页还要说明原因。
      try? LocalTranscriptionLedger().forgetResult(for: snapshot.metadata.id)
      return notice
    }
    return runID.map(PostMeetingStart.started) ?? .busy
  }

  /// 两条路线共享导入落地顺序。这里不选择转写方式。
  package func importRecording(
    _ request: ExternalRecordingImport.Request, providers: [RoleProviderBinding]
  ) async throws -> MeetingRecord {
    try await ExternalRecordingImport.importRecording(request, providers: providers, meetingStore: meetingStore)
  }

  private func namingValidation() -> @MainActor @Sendable () -> Bool {
    let version = providerVersion(.liveSummaryLLM)
    return { [weak self] in
      !Task.isCancelled && self?.providerVersion(.liveSummaryLLM) == version
    }
  }

  // MARK: - 导入录音的本机转写

  public func configureLocalOffline(
    recordingSession: RecordingSession, plan: @escaping () -> LocalOfflinePlan
  ) {
    offline.plan = plan
    offline.observe(recordingSession)
  }

  public func cancelLocalOffline(at paths: MeetingPaths, meetingID: UUID? = nil) {
    offline.cancel(Self.identity(for: paths.directory), meetingID: meetingID)
  }

  /// 轨道探测交给导入或会议详情的后台读取；准入本身不挂起。
  @discardableResult
  public func startLocalOffline(at paths: MeetingPaths, audio: LocalOfflineAudio?) -> PostMeetingStart {
    admitLocalOffline(at: paths, input: .imported(audio), recovering: nil)
  }

  /// 自己录的会，两路一起重转。`microphone` 是用户对「麦克风里有谁」的回答。确认时的录音和标注随任务一起核对。
  @discardableResult
  package func startLocalOffline(
    at paths: MeetingPaths, recording: LocalOfflineConfirmation, microphone: MicrophoneSpeakers
  ) -> PostMeetingStart {
    admitLocalOffline(at: paths, input: .recorded(recording.recording, microphone), recovering: nil, confirmed: recording.confirmed)
  }

  private func admitLocalOffline(
    at paths: MeetingPaths, input: LocalOfflineRoute.Input, recovering queued: LocalTranscriptionTask?, confirmed: String? = nil
  ) -> PostMeetingStart {
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil else { return .busy }
    guard offline.plan != nil else { return .rejected(.missingLiveEngine) }
    guard !refusesMixedMeetings(at: paths) else { return .rejected(.meetingChanged) }
    let request: LocalOfflineRoute.Request
    do {
      request = try meetingStore.synchronized {
        let snapshot = try meetingStore.readTranscriptSnapshot(at: paths)
        let ledger = LocalTranscriptionLedger()
        let contents = (try? ledger.load()) ?? .init()
        let key = snapshot.metadata.id.uuidString
        if let queued {
          guard contents.tasks[key] == queued else { throw PostMeetingStartRejection.processing }
        } else if let existing = contents.tasks[key] {
          // 正文早已换上、只欠旁路的那条可以直接重来，别的都要等它了结。
          guard case .publishing(let publishing) = existing.phase, snapshot.verifiedSource == .localOffline,
            snapshot.transcriptFingerprint == publishing.transcript
          else { throw PostMeetingStartRejection.processing }
        }
        if let reason = LocalOfflineRoute.rejection(snapshot, at: paths, input: input) { throw reason }
        if let answer = input.microphone {
          guard let plan = offline.plan?(), plan.pro != nil else { throw PostMeetingStartRejection.missingLiveEngine }
          if answer == .several, plan.speakers == nil { throw PostMeetingStartRejection.unsupportedLiveEngine }
          guard try input.matchesConfirmation(queued?.confirmed ?? confirmed, snapshot: snapshot, store: meetingStore)
          else { throw PostMeetingStartRejection.meetingChanged }
        }
        // 连着没跑完已经停下的，手动再来一次不清零：再断一次就不自动重跑。
        let gaveUp = contents.results[key]?.outcome == .gaveUp || snapshot.metadata.localOfflineNeedsManualRetry
        let task = queued ?? LocalTranscriptionTask(
          id: UUID(), meetingID: snapshot.metadata.id, order: Int64(clock().timeIntervalSince1970 * 1_000_000),
          microphone: input.microphone, replacing: snapshot.transcriptFingerprint, confirmed: confirmed, interruptions: gaveUp ? 1 : 0)
        guard task.replacing == snapshot.transcriptFingerprint else {
          throw PostMeetingStartRejection.existingTranscript
        }
        let lease = try meetingStore.acquireAudioReadLease(at: paths)
        if queued == nil { try ledger.put(task) }
        return LocalOfflineRoute.Request(
          paths: paths, input: input, initial: snapshot.metadata, task: task, ledger: ledger, lease: lease)
      }
    } catch let rejection as PostMeetingStartRejection {
      return .rejected(rejection)
    } catch {
      return .rejected(.meetingChanged)
    }

    let job = offline.enqueue(request)
    let namingIsCurrent = namingValidation()
    let runID = launchRun(
      identity: identity, directory: paths.directory, kind: .fullPostMeeting,
      broadcastsRecovery: false, isLiveTranscript: true
    ) { channel in
      var local = PostMeetingPipeline(
        liveNamingClient: nil, meetingStore: self.meetingStore,
        outboundNames: self.outboundNames, onProgress: { channel.yield($0) })
      let result = try await self.offline.run(
        job, store: self.meetingStore, pipeline: local, channel: channel,
        ledger: self.liveTranscriptDiagnostics, beforeDecode: self.beforeLiveTranscriptDecode)
      // 正文已落盘，计算队列已释放。用完成快照挡住尚未消费的进度；
      // 任务句柄仍归 launchRun 持有，认名和起标题期间不放行同场操作。
      let notice = PostMeetingPipelineResult(
        transcriptSegmentCount: result.prepared.publication.segments.count,
        wroteMinutesFull: false, deletedRemoteObjectCount: 0).notice
      if let current = self.snapshots[identity] {
        self.snapshots[identity] = PostMeetingTaskSnapshot(
          kind: current.kind, stage: .finished(notice: notice), runID: current.runID)
        self.changes.send(.artifactsChanged(identity: identity))
      }
      // 可选凭证不能挡住队首取消、租约释放或下一场开工。
      local.namingIsCurrent = namingIsCurrent
      if namingIsCurrent() { local.namingClient = await self.liveNamingClientResolver?() }
      await local.finishLocalPublication(
        result.prepared, source: result.source, paths: paths, metadata: request.initial,
        started: result.started, diagnosticLedger: self.liveTranscriptDiagnostics)
      return notice
    }
    return runID.map(PostMeetingStart.started) ?? .busy
  }

  /// 启动时接着上次的本机转写。先接手旧版写在 meeting.json 里的标记，再按账本逐场处理，跳过已接手的任务。
  /// 会议库里找不到的那场(盘没接上、还没同步过来)留着不动。
  @discardableResult
  public func resumePendingLocalOffline() -> Task<Void, Never> {
    let store = meetingStore
    let diagnostics = liveTranscriptDiagnostics
    return Task {
      guard offline.plan != nil, offline.beginRecovery() else { return }
      defer { offline.endRecovery() }
      let ledger = LocalTranscriptionLedger()
      let pending = await Task.detached(priority: .utility) {
        do {
          if try ledger.setAsideUnreadable() { LocalOfflineRoute.log("ledger", "unreadable", to: diagnostics) }
        } catch { LocalOfflineRoute.log("ledger", "failed", to: diagnostics) }
        let records = store.listMeetings().filter { store.fileOfAnotherMeeting(at: $0.paths) == nil }
        for record in records where record.metadata.importedRecording == true {
          if let marker = record.metadata.localOfflinePending {
            do { try LocalOfflineRoute.adopt(marker, of: record, store: store, ledger: ledger) }
            catch { LocalOfflineRoute.log("startup", "failed", to: diagnostics) }
          }
          LocalOfflineRoute.cleanOrphanStages(record, store: store)
        }
        do {
          try ledger.removeOrphanStaging()
          let byID = Dictionary(grouping: records, by: \.metadata.id)
          return try ledger.load().tasks.values.sorted { $0.order < $1.order }.compactMap { task in
            byID[task.meetingID].map { (task: task, places: $0.map(\.paths)) }
          }
        } catch {
          LocalOfflineRoute.log("ledger", "failed", to: diagnostics)
          return []
        }
      }.value
      for (task, places) in pending {
        guard !places.contains(where: { tasks[Self.identity(for: $0.directory)] != nil }) else { continue }
        do {
          // 同一场会有两份文件夹时，分不清上次转的是哪一份。
          guard let paths = places.first, places.count == 1 else {
            try ledger.settle(task, .init(outcome: .failed))
            continue
          }
          try await resumeLocalOffline(task, at: paths, ledger: ledger)
          changes.send(.artifactsChanged(identity: Self.identity(for: paths.directory)))
        } catch {
          LocalOfflineRoute.log("startup", "failed", to: diagnostics)
        }
      }
    }
  }

  private func resumeLocalOffline(
    _ task: LocalTranscriptionTask, at paths: MeetingPaths, ledger: LocalTranscriptionLedger
  ) async throws {
    var queued: LocalTranscriptionTask? = task
    switch task.phase {
    case .queued: break
    case .running: queued = try ledger.requeueInterrupted(task)
    case .publishing(let publishing):
      switch try await LocalOfflineRoute.recover(task, publishing, at: paths, store: meetingStore, ledger: ledger) {
      case .finished: return
      case .interrupted: queued = try ledger.requeueInterrupted(task)
      case .stopped: return try ledger.settle(task, .init(outcome: .failed))
      }
    }
    guard let queued else { return }
    let input = await LocalOfflineRoute.Input.probe(at: paths, microphone: queued.microphone)
    if case .rejected = admitLocalOffline(at: paths, input: input, recovering: queued) {
      let result = queued.microphone.map { _ in
        LocalTranscriptionResult(outcome: .failed, reason: LocalOfflineTranscription.Failure.changed.localizedDescription)
      }
      try ledger.settle(queued, result)
    }
  }

  /// 还没开工就失败时写盘。返回 false 表示已经换单：什么都没写，也不能挂失败提示。
  /// 写盘本身失败时盘上留不下原因，提示照挂。
  private func recordFailure(
    _ reason: String, _ cause: PostMeetingFailureCause?, at paths: MeetingPaths, owner: PostMeetingRunOwner?
  ) -> Bool {
    keepsFailure(reason, at: paths) {
      if let owner {
        try meetingStore.failPostMeetingProcessing(reason: reason, cause: cause, at: paths, ifOwner: owner)
      } else {
        _ = try meetingStore.failPostMeetingProcessing(reason: reason, cause: cause, at: paths)
      }
    }
  }

  private func keepsFailure(_ reason: String, at paths: MeetingPaths, _ write: () throws -> Void) -> Bool {
    do {
      try write()
      return true
    } catch PostMeetingRecoveryError.superseded {
      // 管线按更新后的任务号写过同一条失败时，盘上就是它，照常提示。
      let current = try? meetingStore.read(from: paths)
      return current?.status == .failed && current?.postMeetingFailureReason == reason
    } catch {
      return true
    }
  }

  /// 会中结束后的自动流程。失败写 `failPostMeetingProcessing`,不发恢复广播
  /// (与迁移前一致:自动路径的横幅由 `LiveSummaryFeed` 自己观察快照渲染)。
  @discardableResult
  func startCloudPostMeeting(_ input: PostMeetingInput) -> Bool {
    let paths = input.paths
    let identity = Self.identity(for: paths.directory)
    guard !refusesMixedMeetings(at: paths) else { return false }
    // 等补充记录落盘时原单可能同步过来。不用暂存输入另建一单，由调用方走原单的自动接续。
    guard !yieldsToOriginal(at: paths) else { return false }
    let metadata = try? meetingStore.read(from: paths)
    return launch(
      identity: identity,
      directory: paths.directory,
      kind: .fullPostMeeting,
      broadcastsRecovery: false,
      onFailureWriteDisk: { [weak self] reason, cause in
        self?.recordFailure(reason, cause, at: paths, owner: metadata.map(PostMeetingRunOwner.init)) ?? true
      },
      onYield: { [weak self] in
        if let metadata { self?.yieldStop(of: metadata.id, in: paths.directory) }
      },
      body: { pipeline in
        var pipeline = pipeline
        pipeline.requiresNoCloudJob = true
        return try await pipeline.run(input).notice
      }
    )
  }

  /// 会议库重试入口。有仍可恢复的 request_id 时继续 query 原任务；只有没有 pending
  /// 远端任务(含已有终态失败 attempt)时，用户的显式确认才进入全量重新精转。
  @discardableResult
  public func startRetranscription(at paths: MeetingPaths) -> Bool {
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil, pipelineResolver != nil,
      let snapshot = try? meetingStore.readTranscriptSnapshot(at: paths), !snapshot.metadata.finalized,
      !refusesMixedMeetings(at: paths)
    else { return false }
    if let candidate = meetingStore.pendingPostMeetingRecovery(at: paths) {
      return startRecovery(candidate)
    }
    if let binding = PostMeetingRecoveryBinding(metadata: snapshot.metadata),
      binding.action == .resubmit, binding.jobs.isEmpty
    {
      return startRecovery(at: paths, expecting: binding) == .started
    }
    let intent = snapshot.cloudRerunIntent
    return startFullRerun(at: paths, identity: identity, metadata: snapshot.metadata, intent: intent) == .started
  }

  private struct ManualCloudRequest: Sendable {
    // 驾驶舱的「重试」只带返回原确认框的回调，本身不授予上传权限。
    let approval: CloudTranscriptionApproval?
    let changed: @MainActor @Sendable () -> Void
  }

  func retryCloudTranscription(
    at paths: MeetingPaths, metadata: MeetingMetadata,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) -> PostMeetingRecoveryStart {
    guard let binding = PostMeetingRecoveryBinding(metadata: metadata) else { return .changed }
    return startRecovery(
      at: paths, expecting: binding, automatic: true,
      request: ManualCloudRequest(approval: nil, changed: onChange))
  }

  /// 不能走会自动改选恢复分支的 startRetranscription。变化后只通知界面，不替用户选下一步。
  package func startManualCloudTranscription(
    at paths: MeetingPaths, approval: CloudTranscriptionApproval,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) -> PostMeetingRecoveryStart {
    let request = ManualCloudRequest(approval: approval, changed: onChange)
    if case let .recovery(binding) = approval.action {
      return startRecovery(at: paths, expecting: binding, automatic: false, request: request)
    }
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil, pipelineResolver != nil,
      !refusesMixedMeetings(at: paths) else { return .unavailable }
    guard let snapshot = try? meetingStore.readTranscriptSnapshot(at: paths), !snapshot.metadata.finalized
    else { return .changed }
    return startFullRerun(
      at: paths, identity: identity, metadata: snapshot.metadata, intent: snapshot.cloudRerunIntent, request: request)
  }

  /// 全量重跑:开始新代次时同笔落盘意图并清旧身份,之后才允许重新上传和提交。
  /// 会议库「重新精转」与手动继续 D3 共用这一条路径。
  private func startFullRerun(
    at paths: MeetingPaths, identity: String, metadata: MeetingMetadata, intent: String?,
    recovery: PostMeetingRecoveryBinding? = nil, reusingRequestIDs: [AudioSource: String] = [:],
    request: ManualCloudRequest? = nil
  ) -> PostMeetingRecoveryStart {
    let lease: MeetingAudioReadLease
    let admission: UUID?
    do {
      lease = try meetingStore.acquireAudioReadLease(at: paths, expecting: recovery)
      admission = try meetingStore.admitCloudRerun(
        at: paths, expecting: recovery, intent: intent, approval: request?.approval)
    } catch PostMeetingRecoveryError.superseded {
      return .changed
    } catch {
      publishTerminalStage(
        identity: identity,
        kind: .fullPostMeeting,
        stage: .failed(reason: error.localizedDescription)
      )
      if case .audioDeleted? = error as? MeetingStoreError { return .audioDeleted }
      return .unavailable
    }
    let store = meetingStore
    let owner = PostMeetingRunOwner(metadata)
    let preservePreviousRun = metadata.cloudRerunAdmitted != nil && !metadata.postMeetingRecoveryJobs.isEmpty
    let writeFailure: @MainActor (String, PostMeetingFailureCause?) -> Bool = { [weak self] reason, cause in
      self?.recordFailure(reason, cause, at: paths, owner: owner) ?? true
    }
    let started = launch(
      identity: identity,
      directory: paths.directory,
      kind: .fullPostMeeting,
      restoringInterruptedRun: recovery != nil,
      broadcastsRecovery: true,
      cloudRerunAdmission: admission,
      request: request,
      onFailureWriteDisk: preservePreviousRun ? nil : writeFailure,
      body: { pipeline in
        var pipeline = pipeline
        pipeline.confirmationSource = metadata.importedRecording == true ? .importForm : .manual
        let input = try PostMeetingInput.rebuild(
          from: paths,
          meetingStore: store,
          redetectingLanguage: true
        )
        return try await pipeline.runCloudRerun(
          input, intent: intent, replacingRecovery: recovery, audioLease: lease,
          cloudRerunAdmission: admission, reusingRequestIDs: reusingRequestIDs).notice
      }
    )
    return started ? .started : .unavailable
  }

  /// 能沿用原号的前提是建单时记录的音源与本机完全相符。缺一路或多一路整场暂停，
  /// 本来就只有一路的沿用那一路的原号，不能换新号让两台电脑各付一次。
  private func reusableRequestIDs(_ jobs: [PostMeetingRecoveryJob]) -> [AudioSource: String] {
    return Dictionary(jobs.map { ($0.source, $0.requestID) }, uniquingKeysWith: { first, _ in first })
  }

  /// 启动续查。`beginPostMeetingRecovery` 的抢占语义留在这里:
  /// 用户已手动发起新精转时静默退出,不覆盖也不把新任务标失败。
  ///
  /// 三类候选,按先后判:
  /// - **提交结果不明**(票 27,`hasUncertainPostMeetingSubmission`):提交请求发出前落了「未确认提交」
  ///   记录,之后进程死掉、超时或断线,没拿到受理响应。2026-12-08 真实云端实验:客户端中途放弃的
  ///   提交照样建成任务、跑完、计费;复用已受理的 request_id 再交回 45000001,原任务不受影响。
  ///   所以先按原 request_id 查(`PostMeetingPipeline.resolveUncertainSubmission`):查到就续查;
  ///   宽限后连续查无此任务才整场重跑,且沿用原 request_id。
  /// - **从未提交**(D3,`hasNeverSubmittedPostMeetingJob`):合成或上传窗口里死掉,火山从没收到过
  ///   请求。先核对原确认，自动重跑沿用原 request_id，手动确认后重跑换新号。
  /// - 其余候选(旧档、或阶段史含供应商侧阶段)一律当作已提交,只许 query。
  ///
  /// `automatic`:启动扫描、散会接续或原批准内的横幅重试。从未提交的那一类沿用盘上的 request_id,两台电脑先后重跑
  /// 同一场会时,后交的那次会被火山认成重复,转成续查,不收第二次钱。用户点的照旧换新 request_id。
  @discardableResult
  public func startRecovery(_ candidate: PostMeetingRecoveryCandidate, automatic: Bool = false) -> Bool {
    if let expected = candidate.binding {
      return startRecovery(at: candidate.paths, expecting: expected, automatic: automatic) == .started
    }
    guard let metadata = try? meetingStore.read(from: candidate.paths),
      let expected = PostMeetingRecoveryBinding(metadata: metadata), expected.jobs == candidate.jobs
    else { return false }
    return startRecovery(at: candidate.paths, expecting: expected, automatic: automatic) == .started
  }

  /// A recovery button carries the snapshot it displayed. A stale click only requests a refresh.
  @discardableResult
  public func startRecovery(
    at paths: MeetingPaths, expecting expected: PostMeetingRecoveryBinding, automatic: Bool = false
  ) -> PostMeetingRecoveryStart {
    startRecovery(at: paths, expecting: expected, automatic: automatic, request: nil)
  }

  private func startRecovery(
    at paths: MeetingPaths, expecting expected: PostMeetingRecoveryBinding, automatic: Bool,
    request: ManualCloudRequest?
  ) -> PostMeetingRecoveryStart {
    guard let metadata = try? meetingStore.read(from: paths),
      PostMeetingRecoveryBinding(metadata: metadata) == expected
    else { return .changed }

    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil, pipelineResolver != nil,
      !refusesMixedMeetings(at: paths)
    else { return .unavailable }
    let store = meetingStore
    // 首行重试没有本次批准。合成已停止时直接回原确认框，避免开工后让位吞掉横幅。
    if request != nil, request?.approval == nil, expected.action == .resubmit, expected.jobs.isEmpty,
      metadata.postMeetingMicrophoneRequestID == nil, metadata.postMeetingSystemRequestID == nil,
      metadata.postMeetingStageHistory?.contains(where: { $0.stage == "compositionStopped" }) == true
    { return .changed }
    if let approval = request?.approval {
      do { try store.confirmRecovery(at: paths, approval: approval) }
      catch { return .changed }
    }
    if expected.action == .resubmit,
      expected.jobs.isEmpty || (try? store.readTranscriptSnapshot(at: paths).hasPublishedCurrentCloudRun) != true
    {
      if request?.approval == nil, !store.hasCloudConfirmation(for: metadata, at: paths) {
        store.awaitConfirmation(at: paths, for: expected)
        return .changed
      }
      return startFullRerun(
        at: paths, identity: identity, metadata: metadata, intent: metadata.postMeetingRunIntent,
        recovery: expected,
        reusingRequestIDs: automatic ? reusableRequestIDs(expected.jobs) : [:],
        request: request)
    }
    let candidate = PostMeetingRecoveryCandidate(paths: paths, binding: expected)
    do {
      _ = try store.beginPostMeetingRecovery(candidate, automatic: automatic || request != nil)
    } catch PostMeetingRecoveryError.superseded {
      return .changed
    } catch {
      _ = try? store.failPostMeetingProcessing(
        reason: error.localizedDescription,
        at: paths,
        ifCurrentRecovery: candidate
      )
      return .unavailable
    }
    let started = launch(
      identity: identity,
      directory: paths.directory,
      kind: .recovery,
      broadcastsRecovery: true,
      request: request,
      onFailureWriteDisk: { [weak self] reason, cause in
        self?.keepsFailure(reason, at: paths) {
          _ = try store.failPostMeetingProcessing(
            reason: reason,
            cause: cause,
            at: paths,
            ifCurrentRecovery: candidate
          )
        } ?? true
      },
      body: { pipeline in
        expected.action == .verifySubmission
          ? try await pipeline.resolveUncertainSubmission(candidate, automatic: automatic).notice
          : try await pipeline.resume(candidate, automatic: automatic).notice
      }
    )
    return started ? .started : .unavailable
  }

  /// 独立生成纪要:只读盘上的 `transcript.md` + `notes.md`,不上传、不 submit、
  /// 不追加 batchASR 用量。失败**不写** `failed` 状态——附加/独立产物的局部失败
  /// 不得把整场会议标成失败(08-07 代价实证)。还没有纪要可看时只记原因(`minutesFailure`),
  /// 进会议库收掉快照、重开 App 之后仍说得出来。
  @discardableResult
  public func startMinutes(
    at paths: MeetingPaths,
    languages: [MeetingLanguage],
    kind: PostMeetingOperationKind,
    successNotice: String? = nil,
    expecting version: (meetingID: UUID, fingerprint: String)? = nil
  ) -> Bool {
    guard !refusesMixedMeetings(at: paths) else { return false }
    let recordFailure: @MainActor (String, PostMeetingFailureCause?) -> Bool = { _, _ in
      let advice = self.recoveryAdvice(for: paths.directory, feature: .minutes) ?? .history(feature: .minutes)
      try? self.meetingStore.recordMinutesFailure(
        MinutesFailure(advice, failedAt: self.clock()), meetingID: version?.meetingID, at: paths)
      return true
    }
    return launch(
      identity: Self.identity(for: paths.directory),
      directory: paths.directory,
      kind: kind,
      broadcastsRecovery: false,
      onFailureWriteDisk: kind == .minutes ? recordFailure : nil,
      body: { pipeline in
        let result = try await pipeline.regenerateMinutes(
          at: paths, languages: languages, expecting: version)
        return result.imageWarning == nil ? (successNotice ?? result.notice) : result.notice
      }
    )
  }

  /// 外部录音导入。落地后**由协调者自己**链式启动精转——迁移前这一步挂在
  /// 会议库 model 的弱引用上,model 在导入期间被 remount 就静默丢掉了。
  @discardableResult
  public func startImport(
    _ request: ExternalRecordingImport.Request,
    providers: [RoleProviderBinding]
  ) -> Bool {
    let identity = Self.importIdentity(for: request.sourceFileURL)
    guard tasks[identity] == nil else { return false }
    guard let runID = beginRun(identity: identity, directory: nil, kind: .importRecording) else {
      return false
    }
    lastImportError = nil
    tasks[identity] = Task { @MainActor in
      do {
        let record = try await self.importRecording(request, providers: providers)
        // 本机路线准入要先读轨道;读在落地结算之前，结算与接路线之间不让出主线程。
        let audio = request.transcription == .localOffline ? await LocalOfflineAudio.probe(at: record.paths) : nil
        self.completeRun(
          identity: identity,
          runID: runID,
          directory: nil,
          stage: .finished(notice: "录音已导入"),
          clearsDraft: true
        )
        // 先按表单的选择接上转写(丢不得),再广播落地事件。被拒时会议页按单场表给入口。
        switch request.transcription {
        case .localOffline: self.startLocalOffline(at: record.paths, audio: audio)
        case .cloud: self.startRetranscription(at: record.paths)
        }
        self.changes.send(.imported(directory: record.paths.directory))
      } catch {
        self.lastImportError = error.localizedDescription
        self.completeRun(
          identity: identity,
          runID: runID,
          directory: nil,
          stage: .failed(reason: error.localizedDescription),
          clearsDraft: true
        )
      }
    }
    changes.send(.stateChanged(identity: identity))
    return true
  }

  // MARK: - 云端临时录音自动重试(#257 第 4 条)

  public var hasRemoteCleanupResolver: Bool { remoteCleanupStorageResolver != nil }

  /// 是否有任一场会议正在清理云端临时录音。设置页「全部重试」据此切到「清理中…」。
  public var isCleaningAnyRemoteAudio: Bool {
    !remoteCleanupTasks.isEmpty
  }

  /// 这场会议的云端临时录音重试是否在跑。和 `isRunning` 分开:重试进行中生成纪要、转写编辑照常。
  public func isCleaningRemoteAudio(directory: URL) -> Bool {
    remoteCleanupTasks[Self.identity(for: directory)] != nil
  }

  /// 返回的 Task 只等准入，不等待网络删除。
  /// 给一场会议里「待清理」的云端临时录音再删一次:已完成或最终失败会议的待清理条目,加上任何状态下
  /// 签名地址已失效的条目(票 06)。只发删除请求,不上传、不签名、不提交、不计费。不占通用任务槽,
  /// 只和重新精转、续查互斥(双向):重转会重传同名对象。这场会议已有任何会后任务在跑时不起
  /// (续查自己在开头删已过期条目),下次触发再删。不建阶段快照,删完 `.artifactsChanged`
  /// 让会议库重读账本。应用更新不等它:中途退出时账本不变,下次启动再删。
  /// `scope: .expiredOnly`(票 06 运行期过期检查):只删签名已失效的条目,每个对象只试一次。
  @discardableResult
  public func startRemoteAudioCleanup(
    at paths: MeetingPaths,
    scope: PendingRemoteAudioCleanup.Scope = .all
  ) -> Task<RemoteAudioCleanupStart, Never> {
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil
      || (scope == .all && lastRemoteCleanupStart[identity]?.expiredOnly == true)
    else { return Task { .busy } }
    guard let request = remoteCleanupStorageResolver?() else { return Task { .storageUnavailable } }
    guard let metadata = try? meetingStore.read(from: paths) else { return Task { .superseded } }
    let record = MeetingRecord(paths: paths, metadata: metadata)
    let previous = lastRemoteCleanupStart[identity]
    return Task {
      do {
        let storage = try await request.load()
        return await admitCleanup(record, scope: scope, storage: storage, request: request, previous: previous)
      } catch is CancellationError {
        return .superseded
      } catch is ProviderRuntimeConfigurationError {
        return .storageUnavailable
      } catch {
        return .credentialsUnconfirmed
      }
    }
  }

  /// 周期检查可以结算原条目，但不能让旧请求获得新登记对象的删除权。
  private func acceptsCleanupLedger(
    _ before: [PostMeetingRemoteObject]?, _ after: [PostMeetingRemoteObject]?,
    followingExpiry: Bool
  ) -> Bool {
    if before == after { return true }
    guard followingExpiry, let before, let after, before.count == after.count,
      after.contains(where: { $0.state == .pending })
    else { return false }
    return zip(before, after).allSatisfy { old, new in
      guard old.state == .pending else { return old == new }
      var settled = old
      settled.state = new.state
      settled.lastFailure = new.lastFailure
      return settled == new
    }
  }

  /// 全量可以等同场周期清理结算。等待结束后重新核对，最终检查和登记之间不让出主线程。
  private func admitCleanup(
    _ record: MeetingRecord, scope: PendingRemoteAudioCleanup.Scope,
    storage: any StorageProvider, request: RemoteCleanupStorageRequest, previous: CleanupStart?
  ) async -> RemoteAudioCleanupStart {
    let paths = record.paths
    let identity = Self.identity(for: paths.directory)
    while scope == .all, let running = remoteCleanupTasks[identity],
      lastRemoteCleanupStart[identity]?.expiredOnly == true
    {
      guard !Task.isCancelled, request.isCurrent() else { return .superseded }
      await running.value
    }
    guard tasks[identity] == nil, remoteCleanupTasks[identity] == nil else { return .busy }
    let last = lastRemoteCleanupStart[identity]
    let followingExpiry = scope == .all && last?.expiredOnly == true
      && (last?.id != previous?.id || previous?.settled == false)
    guard last?.lastFullID == previous?.lastFullID,
      followingExpiry || last?.id == previous?.id,
      let current = try? meetingStore.read(from: paths),
      current.id == record.metadata.id, current.status == record.metadata.status,
      current.postMeetingRunGeneration == record.metadata.postMeetingRunGeneration,
      acceptsCleanupLedger(record.metadata.postMeetingRemoteObjects, current.postMeetingRemoteObjects,
        followingExpiry: followingExpiry),
      !Task.isCancelled, request.isCurrent()
    else { return .superseded }
    let cleanup = PendingRemoteAudioCleanup(
      storage: storage, meetingStore: meetingStore,
      signedURLLifetime: remoteAudioSignedURLLifetime, scope: scope, now: clock)
    let startID = UUID()
    lastRemoteCleanupStart[identity] = CleanupStart(
      date: clock(), id: startID, lastFullID: scope == .all ? startID : last?.lastFullID)
    // 运行期过期检查(`.expiredOnly`)静默:开始时不发 `.stateChanged`(会议页不闪「清理中…」),
    // 结束时只有账本真变了(删掉了或失败原因变了)才发 `.artifactsChanged`,避免会议库整表重载
    // 打断用户正在做的转写多选与发言人改名(票 06 第二轮评审 F2)。
    let silent = scope == .expiredOnly
    let store = meetingStore
    let ledgerBefore = current.postMeetingRemoteObjects
    remoteCleanupTasks[identity] = Task { @MainActor in
      _ = await cleanup.run(at: paths)
      self.remoteCleanupTasks[identity] = nil
      self.lastRemoteCleanupStart[identity]?.settled = true
      let changed =
        !silent || (try? store.read(from: paths))?.postMeetingRemoteObjects != ledgerBefore
      if changed {
        self.changes.send(.artifactsChanged(identity: identity))
      } else {
        // 静默清理期间界面若因别的原因重画过,会画出「正在清理…」并让「重新精转」不可用;
        // 结束时补一次只重画、不整表重载的 `.stateChanged`,让它回到正确状态(终审评审 F1)。
        self.changes.send(.stateChanged(identity: identity))
      }
      self.taskSettledHandler?()
    }
    if !silent {
      changes.send(.stateChanged(identity: identity))
    }
    return .started
  }

  /// App 运行期间的过期检查(票 06):在后台扫一遍会议库,只挑至少有一条「运行期可重试」过期条目的会议
  /// (`RemoteObjectLedger.runtimeRetryableEntries`:当前存储够得着、上次失败不是密钥或权限类),
  /// 各起一次 `.expiredOnly` 清理(走同一个 busy 守卫与同地址闸门;会议有会后任务在跑时跳过,下次再查)。
  /// 没有这样的条目时不发存储请求、不写账本、不发界面通知。`taskSettled` 触发时跳过
  /// `minimumRetryInterval` 内已经发起过清理的会议,失败的不会被清理任务自己的结束连环再试;
  /// 系统时间往回调(上次发起时间在「现在」之后)不算在节流窗口内。
  @discardableResult
  public func checkExpiredRemoteAudio(
    trigger: ExpiredRemoteAudioCheckTrigger,
    minimumRetryInterval: TimeInterval
  ) async -> ExpiredRemoteAudioCheckReport {
    let previous = lastRemoteCleanupStart
    guard let lifetime = remoteAudioSignedURLLifetime,
      let request = remoteCleanupStorageResolver?(),
      let storage = try? await request.load(), !Task.isCancelled, request.isCurrent()
    else {
      return ExpiredRemoteAudioCheckReport(
        trigger: trigger, storageAvailable: false, candidates: 0, started: [])
    }
    let now = clock()
    let store = meetingStore
    // 读全部 meeting.json 放到后台,不卡主线程。
    let candidates = await Task.detached(priority: .utility) {
      store.expiredCleanupRecords(signedURLLifetime: lifetime, now: now, storage: storage)
    }.value
    var started: [MeetingPaths] = []
    for record in candidates {
      let paths = record.paths
      let identity = Self.identity(for: paths.directory)
      if trigger == .taskSettled, let last = lastRemoteCleanupStart[identity] {
        let elapsed = now.timeIntervalSince(last.date)
        if elapsed >= 0, elapsed < minimumRetryInterval { continue }
      }
      if await admitCleanup(record, scope: .expiredOnly, storage: storage, request: request,
        previous: previous[identity]) == .started {
        started.append(paths)
      }
    }
    return ExpiredRemoteAudioCheckReport(
      trigger: trigger, storageAvailable: true, candidates: candidates.count, started: started)
  }

  /// 所有还有要删的「待清理」的会议各删一次(已完成、最终失败,或有签名已失效的条目)。
  /// App 启动时挂在续查入口旁边调用,设置页「全部重试」与存储恢复可用时也调用。
  @discardableResult
  public func startPendingRemoteAudioCleanups() -> Task<Void, Never> {
    guard let request = remoteCleanupStorageResolver?() else { return Task {} }
    let previous = lastRemoteCleanupStart
    let store = meetingStore
    let lifetime = remoteAudioSignedURLLifetime
    let now = clock()
    let busy = Set(tasks.keys).union(remoteCleanupTasks.keys.filter { previous[$0]?.expiredOnly != true })
    return Task {
      let records = await Task.detached(priority: .utility) {
        store.pendingCleanupRecords(signedURLLifetime: lifetime, now: now)
      }.value.filter { !busy.contains(Self.identity(for: $0.paths.directory)) }
      guard !records.isEmpty, let storage = try? await request.load() else { return }
      // 一场周期删除在等网络时，不拖住同批其他会议。
      await withTaskGroup(of: Void.self) { group in
        for record in records {
          let prior = previous[Self.identity(for: record.paths.directory)]
          group.addTask {
            _ = await self.admitCleanup(record, scope: .all, storage: storage, request: request,
              previous: prior)
          }
        }
      }
    }
  }

  /// 存储设置保存并连通后再删一次:换回原存储、更新密钥之后不用等下次启动。
  public func retryPendingRemoteAudioCleanups<Signal: Publisher>(on signal: Signal)
  where Signal.Output == Void, Signal.Failure == Never {
    storageVerifiedObservation = signal.sink { [weak self] in
      self?.startPendingRemoteAudioCleanups()
    }
  }

  // MARK: - 运行

  private static func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
  }

  /// 管线已经开工。此后的失败由管线按本轮任务号写盘。
  private final class PipelineBegun: Sendable {
    private let state = Mutex(false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
  }

  private func launch(
    identity: String,
    directory: URL?,
    kind: PostMeetingOperationKind,
    restoringInterruptedRun: Bool = false,
    broadcastsRecovery: Bool,
    cloudRerunAdmission: UUID? = nil,
    request: ManualCloudRequest? = nil,
    onFailureWriteDisk: (@MainActor (String, PostMeetingFailureCause?) -> Bool)?,
    onYield: (@MainActor () -> Void)? = nil,
    body: @escaping @Sendable (PostMeetingPipeline) async throws -> String
  ) -> Bool {
    // App 为纯纪要提供独立工厂,已有转写不依赖 ASR/存储配置与凭证。
    // 旧调用方未拆分 resolver 时保留原注入语义;任务所有权仍由同一 launch 管理。
    let resolver =
      switch kind {
      case .minutes, .englishMinutes: minutesPipelineResolver ?? pipelineResolver
      default: pipelineResolver
      }
    // 重新精转、续查会重传或依赖同名对象,不能和正在进行的删除交叉。
    let blocksRemoteReuse = (kind == .fullPostMeeting || kind == .recovery)
      && remoteCleanupTasks[identity] != nil
    guard let resolver, !blocksRemoteReuse else {
      if let cloudRerunAdmission, let directory {
        try? meetingStore.settleCloudRerunAdmission(cloudRerunAdmission, at: MeetingPaths(directory: directory))
      }
      return false
    }
    // 同步准入到任务首次执行之间也可能保存设置。
    let role: ProviderRole = kind == .minutes || kind == .englishMinutes ? .minutesLLM : .batchASR
    let requiredVersion = providerVersion(role)
    let paths = directory.map { MeetingPaths(directory: $0) }
    let owner = paths.flatMap { try? PostMeetingRunOwner(meetingStore.read(from: $0)) }
    let begun = PipelineBegun()
    let namingIsCurrent = namingValidation()
    let runID = launchRun(
      identity: identity, directory: directory, kind: kind,
      broadcastsRecovery: broadcastsRecovery, cloudRerunAdmission: cloudRerunAdmission,
      onSuperseded: request?.changed,
      onYield: onYield,
      hasBegun: { begun.value },
      onFailureWriteDisk: onFailureWriteDisk
    ) { channel in
      let result: Result<PostMeetingPipeline, Error>
      do {
        try Task.checkCancellation()
        guard self.providerVersion(role) == requiredVersion else { throw PostMeetingSettingsChanged() }
        result = .success(try await resolver())
      } catch {
        result = .failure(error)
      }
      try Task.checkCancellation()
      if let paths, let owner {
        // 本机开工以后才写任务号，这时新出现的一律来自别处，解析失败也不能记到那一单上。
        guard let current = try? self.meetingStore.read(from: paths), owner == PostMeetingRunOwner(current)
        else {
          if request != nil { throw CloudConfirmationRequired() }
          throw PostMeetingRecoveryError.superseded
        }
      }
      guard self.providerVersion(role) == requiredVersion else { throw PostMeetingSettingsChanged() }
      var pipeline = try result.get().reportingProgress { channel.yield($0) }
      pipeline.namingIsCurrent = namingIsCurrent
      pipeline.manualApproval = request?.approval
      pipeline.onBegin = { begun.set() }
      return try await body(pipeline)
    }
    // 待恢复的任务还可能停在收费确认。等管线核对通过才清上一次本机结果。
    if runID != nil, request == nil, kind == .fullPostMeeting, !restoringInterruptedRun, let owner {
      try? LocalTranscriptionLedger().forgetResult(for: owner.run.meetingID)
    }
    return runID != nil
  }

  private func launchRun(
    identity: String, directory: URL?, kind: PostMeetingOperationKind,
    broadcastsRecovery: Bool, cloudRerunAdmission: UUID? = nil,
    isLiveTranscript: Bool = false,
    onSuperseded: (@MainActor @Sendable () -> Void)? = nil,
    onYield: (@MainActor () -> Void)? = nil,
    hasBegun: @escaping @MainActor () -> Bool = { false },
    onFailureWriteDisk: (@MainActor (String, PostMeetingFailureCause?) -> Bool)? = nil,
    body: @escaping @MainActor (PostMeetingProgressChannel) async throws -> String
  ) -> UInt64? {
    guard let runID = beginRun(identity: identity, directory: directory, kind: kind) else {
      if let cloudRerunAdmission, let directory {
        try? meetingStore.settleCloudRerunAdmission(cloudRerunAdmission, at: MeetingPaths(directory: directory))
      }
      return nil
    }
    let capturedContext = isLiveTranscript ? nil : failureContextResolver?()
    let failureContext = capturedContext.map { context in
      kind == .englishMinutes ? context.withFeature(.englishMinutes) : context
    }
    tasks[identity] = Task { @MainActor in
      let channel = PostMeetingProgressChannel()
      // 单消费者有序循环:进度事件只在这里消费一次,界面读快照。
      let progressTask = Task { @MainActor in
        for await progress in channel.events {
          self.apply(progress, identity: identity, runID: runID)
        }
      }
      do {
        let notice = try await body(channel)
        channel.finish()
        await progressTask.value
        self.completeRun(
          identity: identity,
          runID: runID,
          directory: directory,
          stage: .finished(notice: notice),
          clearsDraft: true,
          notifyTaskSettled: !isLiveTranscript
        )
        if broadcastsRecovery, let directory {
          NotificationCenter.default.post(
            name: .justSaidPostMeetingRecovered,
            object: nil,
            userInfo: ["directory": directory, "notice": notice]
          )
        }
      } catch let unavailable as LiveTranscriptUnavailable {
        channel.finish()
        await progressTask.value
        self.completeRun(
          identity: identity, runID: runID, directory: directory,
          stage: .unavailable(reason: unavailable), clearsDraft: true, notifyTaskSettled: false)
      } catch where error is CloudConfirmationRequired
        || (error as? PostMeetingRecoveryError) == .superseded || Self.isCancellation(error)
      {
        // 抢占是**正常竞态**,不是失败(`MeetingStore.swift` 的类型注释白纸黑字写着
        // 「不应把新任务改成失败态,也不应向用户弹一条旧错误」)。取消同样只结算本轮准入。
        if let cloudRerunAdmission, let directory {
          try? meetingStore.settleCloudRerunAdmission(cloudRerunAdmission, at: MeetingPaths(directory: directory))
        }
        channel.finish()
        await progressTask.value
        self.abandonRun(
          identity: identity, runID: runID, directory: directory,
          notifyTaskSettled: !isLiveTranscript)
        if (error as? PostMeetingRecoveryError) == .superseded { onYield?() }
        if !Task.isCancelled, error is CloudConfirmationRequired { onSuperseded?() }
      } catch {
        channel.finish()
        await progressTask.value
        if snapshots[identity]?.runID == runID,
          kind == .minutes || kind == .englishMinutes,
          recoveryAdviceByIdentity[identity]?.isEmpty != false,
          let failureContext,
          let advice = LLMRecoveryAdvice.project(error, context: failureContext)
        {
          recoveryAdviceByIdentity[identity, default: [:]][failureContext.feature] = advice
        }
        // 终态写盘先于任何身份/世代卫:孤立的失败运行不得只留下无诊断的 `.processing`。
        let reason = error.localizedDescription
        let cause = PostMeetingFailureAdvice.classify(error, step: nil)
        // 开工以后由管线核对归属并写盘，换了单会抛 `superseded`，走不到这里。
        let stillOurs: Bool
        if let cloudRerunAdmission, let directory {
          let settled = (try? meetingStore.settleCloudRerunAdmission(
            cloudRerunAdmission, at: MeetingPaths(directory: directory), failure: (reason, cause))) ?? true
          stillOurs = settled || hasBegun()
        } else {
          stillOurs = hasBegun() || onFailureWriteDisk?(reason, cause) ?? true
        }
        guard stillOurs else {
          self.abandonRun(
            identity: identity, runID: runID, directory: directory, notifyTaskSettled: !isLiveTranscript)
          onYield?()
          return
        }
        if let directory, snapshots[identity]?.runID == runID,
          kind == .fullPostMeeting || kind == .recovery
        {
          let persisted = try? meetingStore.read(from: MeetingPaths(directory: directory))
          transcriptionFailureCauseByIdentity[identity] =
            (persisted?.postMeetingFailureReason == reason ? persisted?.postMeetingFailureCause : nil)
            ?? cause
        }
        self.completeRun(
          identity: identity,
          runID: runID,
          directory: directory,
          // 失败保留实时副本作取证(与盘上 `.md.partial` 同一份字节)。
          stage: .failed(reason: reason),
          clearsDraft: false,
          notifyTaskSettled: !isLiveTranscript
        )
      }
    }
    changes.send(.stateChanged(identity: identity))
    return runID
  }

  private func beginRun(
    identity: String,
    directory: URL?,
    kind: PostMeetingOperationKind
  ) -> UInt64? {
    guard tasks[identity] == nil else { return nil }
    nextRunID &+= 1
    let runID = nextRunID
    // 刻意**不**在这里 cancel 上一条成功提示的计时器:新世代把它作废靠的是
    // `dismissSuccessNotice` 的 runID 守卫。多加一道 cancel 会把那道守卫遮起来
    // ——遮住之后它就再也测不出来了(拿掉守卫也不变红),而它才是竞态下的唯一防线。
    snapshots[identity] = PostMeetingTaskSnapshot(
      kind: kind, stage: .running, runID: runID, localOffline: offline.state(for: identity))
    // 新一轮开跑:上一轮失败保留的取证副本到此为止,别让旧半成品盖住新产物。
    liveMinutes[identity] = nil
    recoveryAdviceByIdentity[identity] = nil
    transcriptionFailureCauseByIdentity[identity] = nil
    if let directory {
      runningDirectories[identity] = directory.standardizedFileURL
    }
    return runID
  }

  private func apply(
    _ progress: PostMeetingProgress,
    identity: String,
    runID: UInt64
  ) {
    guard
      let current = snapshots[identity],
      current.runID == runID,
      current.stage.isRunning
    else {
      return
    }
    if case .recoveryAdvice(let advice) = progress {
      recoveryAdviceByIdentity[identity, default: [:]][advice.context.feature] = advice
      changes.send(.stateChanged(identity: identity))
      return
    }
    if case .localOffline(let state) = progress {
      if current.localOffline != state {
        snapshots[identity] = PostMeetingTaskSnapshot(
          kind: current.kind, stage: .running, runID: runID, localOffline: state)
        changes.send(.stateChanged(identity: identity))
      }
      return
    }
    var stage = current.stage
    let stageChanged = stage.updateRunningDetail(from: progress)
    var draftChanged = false
    if let content = progress.minutesLiveContent, let language = progress.minutesLanguage {
      let draft = PostMeetingLiveMinutesDraft(language: language, content: content)
      if liveMinutes[identity] != draft {
        liveMinutes[identity] = draft
        draftChanged = true
      }
    }
    if stageChanged {
      snapshots[identity] = PostMeetingTaskSnapshot(
        kind: current.kind,
        stage: stage,
        runID: runID
      )
    }
    if stageChanged || draftChanged {
      changes.send(.stateChanged(identity: identity))
    }
  }

  private func completeRun(
    identity: String,
    runID: UInt64,
    directory: URL?,
    stage: PostMeetingStage,
    clearsDraft: Bool,
    notifyTaskSettled: Bool = true
  ) {
    guard snapshots[identity]?.runID == runID else { return }
    let kind = snapshots[identity]?.kind ?? .fullPostMeeting
    // 另一台刚换过稿时，磁盘上的来源已经变了。用本轮快照识别需要重新确认的本机任务。
    let interruptedLocal = stage == .unavailable(reason: .inputsChanged) ? snapshots[identity]?.localOffline : nil
    snapshots[identity] = PostMeetingTaskSnapshot(kind: kind, stage: stage, runID: runID, localOffline: interruptedLocal)
    if clearsDraft {
      liveMinutes[identity] = nil
    }
    // 只摘句柄,**不 cancel**:窗口与 View 销毁只释放呈现。
    tasks[identity] = nil
    if directory != nil {
      runningDirectories.removeValue(forKey: identity)
    }
    // 成功提示是瞬时的,失败提示不是:排展示门必须在摘句柄之后(守卫要看到"已结算")。
    if case .finished = stage, Self.transientSuccessNoticeKinds.contains(kind) {
      scheduleSuccessNoticeDismissal(identity: identity, runID: runID)
    }
    changes.send(.artifactsChanged(identity: identity))
    if notifyTaskSettled { taskSettledHandler?() }
  }

  /// 抢占退出:快照**整条摘掉**,由调用方回落磁盘事实;不写盘、不发恢复广播,
  /// 与迁移前那条静默分支一致。
  ///
  /// 刻意不发 `.none` 快照:`stage(for:kinds:)` 返回的是 `Optional`,`.some(.none)`
  /// 会让调用方的 `if let` 命中并**跳过磁盘兜底**——盘上真是 `.failed` 时横幅就没了。
  private func abandonRun(
    identity: String, runID: UInt64, directory: URL?, notifyTaskSettled: Bool = true
  ) {
    guard snapshots[identity]?.runID == runID else { return }
    snapshots.removeValue(forKey: identity)
    liveMinutes.removeValue(forKey: identity)
    recoveryAdviceByIdentity[identity] = nil
    transcriptionFailureCauseByIdentity[identity] = nil
    noticeDismissal.cancel(identity: identity)
    // 只摘句柄,**不 cancel**;句柄留着会永久挡住这场会议后续所有启动。
    tasks[identity] = nil
    if directory != nil {
      runningDirectories.removeValue(forKey: identity)
    }
    changes.send(.artifactsChanged(identity: identity))
    if notifyTaskSettled { taskSettledHandler?() }
  }

  /// 尚未起任务就失败(如清诊断写盘失败)时,直接发布终态快照。
  /// 文件夹里混了两场会:不写盘、不花钱,只在这场会的失败提示里说原因。每个启动入口在动手前都先问它。
  private func refusesMixedMeetings(at paths: MeetingPaths) -> Bool {
    let identity = Self.identity(for: paths.directory)
    guard tasks[identity] == nil else { return false }
    do {
      try meetingStore.requireSingleMeeting(at: paths, ledger: liveTranscriptDiagnostics)
      return false
    } catch {
      transcriptionFailureCauseByIdentity[identity] = nil
      publishTerminalStage(
        identity: identity, kind: .fullPostMeeting, stage: .failed(reason: error.localizedDescription))
      return true
    }
  }

  private func saysMixedMeetings(_ snapshot: PostMeetingTaskSnapshot) -> Bool {
    snapshot.stage == .failed(reason: MeetingStoreError.mixedMeetings.localizedDescription)
  }

  /// 眼下有没有哪一场挂着「混进了另一场会」。
  package var showsMixedMeetings: Bool { snapshots.values.contains(where: saysMixedMeetings) }

  /// 会议库重新扫描时再看一遍，分开了就收掉那句话。它只在内存里，没有别的动作会带走它。
  package func recheckMixedMeetings() {
    for (identity, snapshot) in snapshots where saysMixedMeetings(snapshot) {
      let paths = MeetingPaths(directory: URL(fileURLWithPath: identity, isDirectory: true))
      guard meetingStore.fileOfAnotherMeeting(at: paths) == nil else { continue }
      snapshots[identity] = nil
      changes.send(.stateChanged(identity: identity))
    }
  }

  private func publishTerminalStage(
    identity: String,
    kind: PostMeetingOperationKind,
    stage: PostMeetingStage
  ) {
    nextRunID &+= 1
    snapshots[identity] = PostMeetingTaskSnapshot(kind: kind, stage: stage, runID: nextRunID)
    changes.send(.artifactsChanged(identity: identity))
  }
}

extension Notification.Name {
  /// 会后精转/续查成功;userInfo: directory(URL) + notice(String)。
  public static let justSaidPostMeetingRecovered = Notification.Name(
    "justsaid.postmeeting.recovered"
  )
}

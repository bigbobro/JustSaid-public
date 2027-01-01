import Foundation
import JustSaidCore

/// 线程里的一问。
struct MeetingQATurn: Identifiable, Equatable {
  enum State: Equatable {
    /// 正在答;`partial` 是已写出的正文(来源行不在内)。
    case answering(partial: String)
    case answered(MeetingQAAnswer)
    case failed(advice: LLMRecoveryAdvice?, message: String)
  }

  let id: UUID
  let question: String
  /// 提问时的会议计时(秒)。
  let askedAt: TimeInterval
  var state: State
  var recordedAt: Date?
  var referenceKey: String?
  var webSearch: MeetingQAWebSearch = .ordinary
  let imageRetry = QAImageRetry()
}

/// 线程里的一项:一问,或「新问题」分隔线。
enum MeetingQAThreadItem: Identifiable, Equatable {
  case turn(MeetingQATurn)
  case divider(UUID)

  var id: UUID {
    switch self {
    case .turn(let turn): return turn.id
    case .divider(let id): return id
    }
  }
}

/// 提问那一刻从驾驶舱取的材料。
struct MeetingQASnapshot {
  let segments: [TranscriptSegment]
  let topics: [SummaryTopic]
  let meetingDirectory: URL?
  /// 取材料那一刻的会议时刻(`RecordingSession.meetingElapsed`,扣掉睡眠暂停);nil = 不在会中。
  let meetingElapsed: TimeInterval?
  var speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
}

/// 一场会一个控制器(会中问答)。由 `MeetingQAControllerRegistry` 按会议目录持有,
/// 切页签、切到会议库、主窗重建都不丢;换场时整个换掉。
@MainActor
final class MeetingQAController: ObservableObject {
  @Published private(set) var items: [MeetingQAThreadItem] = []
  @Published var draft = ""
  /// ⌘J 每按一次加一,问答页据此把光标放进输入框。
  @Published private(set) var focusToken = 0
  /// 这一问会不会带上历史纪要;决定预置问题里多不多「上次会留了哪些事没了结？」。
  @Published private(set) var hasPastMinutes = false
  /// 问答和视角共用的那一路缺什么;nil = 能用或暂时判断不了。
  @Published private(set) var missingSetup: LLMRecoveryAdvice?
  /// 每一问取模型客户端的地方。验证程序换成离线桩,生产不改。
  var makeClient: ((ProviderSettingsStore) throws -> any LLMClient)?
  /// 仅已替换文字客户端的离线验收可同时截获图片请求。
  var offlineImages: (any OfflineNoteVisionTransport)?
  let focus = MeetingFocusController()
  /// 这场会的「存为补充记录」。知道是哪一场以后才有。
  @Published private(set) var savedNotes: SavedNotes?
  private var invalidated = false
  private var attempt: UInt64 = 0

  let meetingDirectory: URL?
  private let imageDirectory: String?
  /// 这一场的编号。会后的一开始就知道，会中的等 `attachNotes`。
  private var meetingID: UUID?
  private var session = MeetingQASession()
  private var task: Task<Void, Never>?
  /// 读写会议目录用的 store。验证程序指向临时会议库,生产不改。
  var store = MeetingStore()
  var diagnostics = DiagnosticEventLedger.shared
  var webFirstBodyTimeout = MeetingQAService.webFirstBodyTimeout

  fileprivate weak var finishedRegistry: FinishedMeetingQARegistry?
  let finishedMeetingID: UUID?
  @Published private(set) var loaded = false

  init(meetingDirectory: URL?, finishedMeetingID: UUID? = nil) {
    self.meetingDirectory = meetingDirectory
    imageDirectory = meetingDirectory.flatMap(NoteVision.qaDirectory)
    self.finishedMeetingID = finishedMeetingID
    meetingID = finishedMeetingID
  }

  func restore(duration: TimeInterval, pastMeeting: (UUID) -> MeetingQAPastMeeting?) async {
    guard !loaded, let id = finishedMeetingID, let meetingDirectory else { return }
    let records = await Task.detached(priority: .utility) {
      try? MeetingQALog.read(MeetingPaths(directory: meetingDirectory), meetingID: id)
    }.value
    guard !loaded, !invalidated, !Task.isCancelled else { return }
    items = (records ?? []).map { record in
      let answer = record.answer(pastMeeting: pastMeeting)
      return .turn(MeetingQATurn(
        id: UUID(), question: record.question, askedAt: record.afterMeeting ? duration : record.askedAt,
        state: .answered(answer), recordedAt: record.afterMeeting ? record.recordedAt : nil,
        referenceKey: record.referenceKey, webSearch: record.webOutcome.map { .fallback($0) } ?? .ordinary))
    }
    if let failed = finishedRegistry?.failures[meetingDirectory], failed.id == id {
      items.append(contentsOf: failed.turns.map(MeetingQAThreadItem.turn))
    }
    loaded = true
  }

  func useSavedNotes(_ saved: SavedNotes?) {
    guard saved?.meetingID == finishedMeetingID else { return }
    savedNotes = saved
  }

  var isAnswering: Bool {
    items.contains {
      if case .turn(let turn) = $0, case .answering = turn.state { return true }
      return false
    }
  }

  var hasTurns: Bool {
    items.contains { if case .turn = $0 { return true } else { return false } }
  }

  /// 能不能发新的一问。正在答、或缺渠道、模型、密钥时不能;输入框照常可打字。
  var canAsk: Bool { (finishedMeetingID == nil || loaded) && !isAnswering && missingSetup == nil }

  func requestFocus() {
    focusToken += 1
  }

  func attachNotes(_ notes: NotesController?, meetingID: UUID?) {
    if self.meetingID == nil { self.meetingID = meetingID }
    guard let notes, let meetingID, let meetingDirectory, savedNotes?.meetingID != meetingID else { return }
    let saved = SavedNotes(
      controller: notes, store: store, paths: MeetingPaths(directory: meetingDirectory), meetingID: meetingID)
    notes.liveSavedNotes = saved
    savedNotes = saved
    Task { await saved.load() }
  }

  /// 重新判断缺不缺东西。换了离线桩就不查真的配置。
  func refreshSetup(settings: ProviderSettingsStore) async {
    let found = makeClient == nil ? await settings.missingSetup(for: .meetingQA, feature: .meetingQA) : nil
    guard !Task.isCancelled else { return }
    let resolved = missingSetup != nil && found == nil
    if found != missingSetup { missingSetup = found }
    if resolved { focus.resumeAfterSetup() }
  }

  /// 送出输入框里的问题。`canAsk` 为假时不送,字留在输入框里。
  func submitDraft(snapshot: MeetingQASnapshot, settings: ProviderSettingsStore) {
    let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard accepts(snapshot), !question.isEmpty, canAsk else { return }
    draft = ""
    ask(question, snapshot: snapshot, settings: settings)
  }

  /// 直接发一问(预置问题走这里,不碰输入框里打了一半的字)。`canAsk` 为假时不送。
  func ask(_ question: String, snapshot: MeetingQASnapshot, settings: ProviderSettingsStore) {
    guard accepts(snapshot), !question.isEmpty, canAsk else { return }
    let turn = MeetingQATurn(
      id: UUID(), question: question, askedAt: elapsed(snapshot), state: .answering(partial: ""),
      recordedAt: finishedMeetingID == nil ? nil : Date())
    items.append(.turn(turn))
    run(turn: turn, snapshot: snapshot, settings: settings)
  }

  /// 重试 = 同一个问题重发,上下文按此刻重新组装。
  func retry(turnID: UUID, snapshot: MeetingQASnapshot, settings: ProviderSettingsStore) {
    guard accepts(snapshot), !isAnswering, let index = position(of: turnID), case .turn(var turn) = items[index] else {
      return
    }
    turn.state = .answering(partial: "")
    turn.webSearch = .ordinary
    items[index] = .turn(turn)
    run(turn: turn, snapshot: snapshot, settings: settings)
  }

  /// 「新问题」:线程里画一道分隔,之后的提问不带之前的问答。
  func reset(snapshot: MeetingQASnapshot) {
    guard hasTurns, !isAnswering else { return }
    if case .divider = items.last { return }
    session.reset()
    items.append(.divider(UUID()))
    if let directory = meetingDirectory {
      try? MeetingQALog.append(
        .reset(at: elapsed(snapshot)), to: MeetingPaths(directory: directory), meetingID: meetingID)
    }
  }

  /// 重新判断有没有历史纪要可带,和组装材料用同一个判断。读盘放在后台。
  func refreshPastMinutes(snapshot: MeetingQASnapshot) async {
    let paths = (snapshot.meetingDirectory ?? meetingDirectory).map(MeetingPaths.init(directory:))
    let store = store
    let found = await Task.detached(priority: .utility) {
      !MeetingQAContextBuilder.pastMeetings(meetingPaths: paths, store: store).isEmpty
    }.value
    guard !Task.isCancelled else { return }
    hasPastMinutes = found
  }

  private func accepts(_ snapshot: MeetingQASnapshot) -> Bool {
    !invalidated && snapshot.meetingDirectory?.standardizedFileURL == meetingDirectory
  }

  func cancel() {
    invalidated = true
    focus.invalidate()
    task?.cancel()
    task = nil
  }

  private func run(turn: MeetingQATurn, snapshot: MeetingQASnapshot, settings: ProviderSettingsStore)
  {
    var input: MeetingQAQuestion
    if let finishedMeetingID, let meetingDirectory {
      input = MeetingQAQuestion(
        question: turn.question, finishedMeetingID: finishedMeetingID, paths: MeetingPaths(directory: meetingDirectory),
        allowsWebSearch: MeetingQASettings.allowsWebSearch())
    } else {
      input = MeetingQAQuestion(
        question: turn.question, askedAt: turn.askedAt, history: session.exchangesSinceReset,
        segments: snapshot.segments, topics: snapshot.topics,
        meetingPaths: (snapshot.meetingDirectory ?? meetingDirectory).map(MeetingPaths.init(directory:)),
        allowsWebSearch: MeetingQASettings.allowsWebSearch(), speakerLabels: snapshot.speakerLabels)
      input.liveMeetingID = meetingID
    }
    var context = settings.failureContext(feature: .meetingQA, lane: .meetingQA)
    let prepared: ProviderSettingsStore.PreparedLiveClient
    do {
      if let makeClient {
        let stub = try makeClient(settings)
        prepared = .init(supportsWebSearch: stub.supportsWebSearch, build: { stub }, validate: {})
      } else {
        prepared = try settings.prepareLiveClient(for: .meetingQA)
      }
    } catch {
      finish(turnID: turn.id, question: turn.question, error: error, context: context)
      return
    }
    let store = store
    let diagnostics = diagnostics
    let webFirstBodyTimeout = webFirstBodyTimeout
    let turnID = turn.id
    attempt &+= 1
    let revision = attempt
    input.imageAccess = QAImageAccess(settings: settings, turn: turnID, directory: imageDirectory,
      expectedID: meetingID, retry: turn.imageRetry, online: makeClient == nil,
      offline: makeClient == nil ? nil : offlineImages) { [weak self] in
        guard let self else { return false }
        return !self.invalidated && self.attempt == revision && self.task != nil
      }
    setWebSearch(turnID: turnID, policy: MeetingQAWebSearch(
      question: input.question, enabled: input.allowsWebSearch, supportsWebSearch: prepared.supportsWebSearch))
    task = Task {
      guard !Task.isCancelled else { return }
      do {
        let client = try await prepared.resolve()
        guard !Task.isCancelled, accepts(snapshot), attempt == revision else { return }
        context = LLMFailureContext(feature: .meetingQA, configuration: client.configuration)
        let answer = try await MeetingQAService.ask(
          input, client: client, store: store, diagnostics: diagnostics,
          webFirstBodyTimeout: webFirstBodyTimeout,
          onFallback: { reason in
            await self.updateWebSearch(turnID: turnID, revision: revision, policy: .fallback(reason))
          }
        ) { partial in
          Task { @MainActor in self.updatePartial(turnID: turnID, revision: revision, partial: partial) }
        }
        guard !Task.isCancelled else { return }
        finish(turnID: turnID, question: input.question, answer: answer)
      } catch {
        guard !Task.isCancelled else { return }
        finish(turnID: turnID, question: input.question, error: error, context: context)
      }
    }
  }

  private func updateWebSearch(turnID: UUID, revision: UInt64, policy: MeetingQAWebSearch) {
    guard !invalidated, attempt == revision, task != nil else { return }
    setWebSearch(turnID: turnID, policy: policy)
  }

  private func setWebSearch(turnID: UUID, policy: MeetingQAWebSearch) {
    guard let index = position(of: turnID), case .turn(var turn) = items[index] else { return }
    turn.webSearch = policy
    items[index] = .turn(turn)
  }

  private func updatePartial(turnID: UUID, revision: UInt64, partial: String) {
    guard !invalidated, attempt == revision, task != nil,
      let index = position(of: turnID), case .turn(var turn) = items[index],
      case .answering(let current) = turn.state,
      // 增量回调经各自的 Task 回到主线程,先后不保证;累计正文只会变长。
      partial.count > current.count
    else { return }
    turn.state = .answering(partial: partial)
    items[index] = .turn(turn)
  }

  private func finish(turnID: UUID, question: String, answer: MeetingQAAnswer) {
    guard let index = position(of: turnID), case .turn(var turn) = items[index] else { return }
    turn.referenceKey = answer.referenceKey
    turn.state = .answered(answer)
    items[index] = .turn(turn)
    if finishedMeetingID != nil {
      rememberFailures()
      task = nil
      NotificationCenter.default.post(name: .meetingAnswerRecorded, object: finishedMeetingID)
      return
    }
    session.record(MeetingQAExchange(question: question, answer: answer))
    task = nil
  }

  private func finish(
    turnID: UUID, question: String, error: Error, context: LLMFailureContext
  ) {
    task = nil
    guard let index = position(of: turnID), case .turn(var turn) = items[index] else { return }
    let advice = MeetingQAService.isSettingsChange(error) || MeetingQAService.isMeetingReplaced(error)
      ? nil : LLMRecoveryAdvice.project(error, context: context)
    turn.state = .failed(
      advice: advice, message: advice?.message ?? error.localizedDescription)
    items[index] = .turn(turn)
    rememberFailures()
  }

  // 已答完的从磁盘恢复，只把还可重试的失败留到本次运行结束。
  private func rememberFailures() {
    guard let finishedRegistry, let finishedMeetingID, let meetingDirectory, !invalidated else { return }
    let failures = items.compactMap { item -> MeetingQATurn? in
      guard case .turn(let turn) = item, case .failed = turn.state else { return nil }
      return turn
    }
    finishedRegistry.failures[meetingDirectory] = failures.isEmpty ? nil : (finishedMeetingID, failures)
  }

  private func position(of turnID: UUID) -> Int? {
    items.firstIndex { $0.id == turnID }
  }

  private func elapsed(_ snapshot: MeetingQASnapshot) -> TimeInterval {
    snapshot.meetingElapsed.map { max(0, $0) } ?? 0
  }
}

/// 按会议目录持有当前这一场的控制器。只留一场:换场即取消上一场还在跑的一问并丢弃。
@MainActor
final class MeetingQAControllerRegistry {
  static let shared = MeetingQAControllerRegistry()

  private var current: MeetingQAController?
  /// ⌘J 在问答页还没出现时按下(主窗刚打开):等控制器建好再补一次取焦。
  private var pendingFocus = false

  func sync(phase: RecordingSessionPhase, directory: URL?) {
    guard !phase.isBusy || current?.meetingDirectory != directory?.standardizedFileURL else { return }
    current?.cancel()
    current = nil
    if !phase.isBusy { pendingFocus = false }
  }

  func controller(for directory: URL?) -> MeetingQAController {
    let key = directory?.standardizedFileURL
    if let current, current.meetingDirectory == key {
      return current
    }
    current?.cancel()
    let created = MeetingQAController(meetingDirectory: key)
    current = created
    return created
  }

  /// ⌘J:切到「问答」页并取焦。
  func requestFocus() {
    UserDefaults.standard.set(
      MeetingQASidebarTab.qa.rawValue, forKey: MeetingQASettings.sidebarTabDefaultsKey)
    if let current {
      current.requestFocus()
    } else {
      pendingFocus = true
    }
  }

  func suspendPersonalViews() {
    current?.focus.suspendAll()
  }

  func consumePendingFocus(into controller: MeetingQAController) {
    guard pendingFocus else { return }
    pendingFocus = false
    controller.requestFocus()
  }
}

/// 页面和正在进行的一问持有控制器。两者都离开后，下次从记录恢复。
@MainActor
final class FinishedMeetingQARegistry {
  static let shared = FinishedMeetingQARegistry()
  fileprivate var failures: [URL: (id: UUID, turns: [MeetingQATurn])] = [:]
  private let sessions = NSMapTable<NSURL, MeetingQAController>.strongToWeakObjects()

  func controller(paths: MeetingPaths, meetingID: UUID, store: MeetingStore) -> MeetingQAController {
    let key = paths.directory.standardizedFileURL
    if let existing = sessions.object(forKey: key as NSURL) {
      if existing.finishedMeetingID == meetingID { return existing }
      existing.cancel()
    }
    let controller = MeetingQAController(meetingDirectory: key, finishedMeetingID: meetingID)
    if failures[key]?.id != meetingID { failures[key] = nil }
    controller.finishedRegistry = self
    controller.store = store
    sessions.setObject(controller, forKey: key as NSURL)
    return controller
  }

  func deleted(_ directory: URL, meetingID: UUID) {
    let key = directory as NSURL
    if let controller = sessions.object(forKey: key), controller.finishedMeetingID == meetingID {
      controller.cancel()
      sessions.removeObject(forKey: key)
    }
    if failures[directory]?.id == meetingID { failures[directory] = nil }
  }
}

extension Notification.Name {
  static let meetingAnswerRecorded = Notification.Name("meetingAnswerRecorded")
}

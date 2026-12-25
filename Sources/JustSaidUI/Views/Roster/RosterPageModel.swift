import Foundation
import JustSaidCore
import SwiftUI

/// 名册停在哪一页。
enum RosterTab: Hashable { case people, clients, projects, terms }

/// 名册「人」「客户」「项目」三页的状态，后两页的读和动作在 `RosterTagsModel.swift`。整个 App 一份，由 `AppCoordinator` 持有：停在哪页、开着谁，切走再回来都还在。
/// 名单、声音、点名提醒听哪几个、待办各有自己的存储，这里只留读到的样子，改了就重读，不另存一份。
@MainActor @Observable
final class RosterPageModel {
  enum Phase: Equatable {
    case loading, ready
    case failed(Unreadable)
  }

  enum Unreadable: Equatable {
    /// 内容坏了，重试没有用。带上文件在哪。
    case broken(URL)
    case newerVersion
    /// 例如没权限，处理完可以重试。
    case other(String)
  }

  /// 「没存上」写在哪一块下面。
  enum Field: Equatable { case alias, client, spelling(TermOwner), voice, person, duplicate, rename }

  struct Rename: Identifiable {
    let id = UUID()
    let person: Roster.Person
    let isMe: Bool
    /// 有同名的另一个人：分不清待办写的是谁，默认不一起改。
    let sharesName: Bool
  }

  /// 改名会动多少。数出来之前不能改。
  enum Reach: Equatable {
    case counting
    /// 场数读不出时是 nil。
    case counted(meetings: Int?, todos: Int, trashed: Int)
    case refused(String)
  }

  var tab = RosterTab.people { didSet { if tab != oldValue { query = "" } } }
  var query = ""
  private(set) var selectedID: UUID?
  var rename: Rename?
  var isAdding = false
  var merging: PersonPair?
  var mergeReceipt: PersonMergeReceipt?
  var mergeError: String?
  #if DEBUG
    @ObservationIgnored var mergeDiskOffline = false
    @ObservationIgnored var offlineMergePreview: VoiceSamplePlayer.Preview?
  #endif
  /// 等确认的删除和忘记声音。
  var deletion: RosterRow?
  var forgetting: RosterRow?
  var isClearingVoices = false

  private(set) var phase = Phase.loading
  private(set) var roster = Roster()
  private(set) var voices: [VoiceprintProfile] = []
  /// 声音档案读不出。名单照常能改。
  private(set) var voicesDamaged = false
  private(set) var pendingRecovery = false
  var blockedField: Field?
  var retrying = false
  var retryFailed = false
  /// 会议和待办上写着的，场数和确认框同一个来源。还没读完、读不到时是 nil。
  var survey: MeetingTagSurvey?
  /// 会议或待办读不到的原因。这时只列名册里记着的，改名、合并、删除都不让做。
  var surveyFailure: String?
  /// 「客户」「项目」两页各自开着的那一条。
  var selectedClient: MeetingTag?
  var selectedProject: MeetingTag?
  /// 正在给它挑合并到哪个。
  var mergingTag: MeetingTag?

  private(set) var isBusy = false
  var failure: (field: Field, text: String)?
  /// 升级后第一次打开那一行。空的不出。
  private(set) var intro: String?
  /// 正在录登记的声音，这时换人或收起会丢掉这段录音。
  var isReading = false

  @ObservationIgnored var dependencies: VoiceprintTrialDependencies
  @ObservationIgnored let alerts: NameAlertPreferencesStore
  @ObservationIgnored let todos: TodoPageModel
  @ObservationIgnored let meetings: MeetingStore
  /// 从名册页接入。首次从设置看点名提醒时，可能还没打开过名册。
  @ObservationIgnored private var dictionary: DictionaryStore?
  @ObservationIgnored private let defaults: UserDefaults
  /// 从别处过来、去别处，由 `AppCoordinator` 接上。
  @ObservationIgnored var showPage: () -> Void = {}
  @ObservationIgnored var showSettings: (SettingsSection) -> Void = { _ in }
  @ObservationIgnored var showMeetings: (MeetingTag) -> Void = { _ in }
  /// 客户、项目的改名、合并和去掉，和会议库是同一个。
  @ObservationIgnored var tagRename: MeetingTagRenameSession?
  @ObservationIgnored var meetingTitle: (UUID) -> String? = { _ in nil }

  init(
    dependencies: VoiceprintTrialDependencies, alerts: NameAlertPreferencesStore, todos: TodoPageModel,
    meetings: MeetingStore, defaults: UserDefaults
  ) {
    self.dependencies = dependencies
    self.alerts = alerts
    self.todos = todos
    self.meetings = meetings
    self.defaults = defaults
  }

  private var store: VoiceprintStore { dependencies.store }

  // MARK: 读

  /// 挂着的时候一直跟着名单和声音档案变。
  func observe(dictionary: DictionaryStore? = nil) async {
    if let dictionary { self.dictionary = dictionary }
    let changes = VoiceprintStore.nameChanges()
    await reload()
    if let dictionary { await prepareIntro(terms: dictionary) }
    for await _ in changes { await reload() }
  }

  func reload() async {
    let store = store, names = alerts.preferences.aliases
    do {
      (voices, voicesDamaged) = (try await store.snapshot().profiles, false)
    } catch is RosterStore.RecoveryRequired {
      let list = store.roster
      let staged = await Task.detached { try? list.stagedList() }.value
      pendingRecovery = true
      voicesDamaged = false
      voices = []
      roster = staged ?? Roster()
      phase = staged == nil ? .failed(.other(RosterStore.RecoveryRequired().localizedDescription)) : .ready
      return
    } catch {
      (voices, voicesDamaged) = ([], true)
    }
    do {
      let list = store.roster, dictionary = dictionary
      roster = try await Task.detached {
        if let dictionary, let snapshot = try? OutboundNames(dictionary: dictionary, roster: list).snapshot() {
          return snapshot.roster
        }
        // 从设置首次进来时，也要给「我」一个稳定编号。
        return try list.edit { _ in }
      }.value
      phase = .ready
    } catch {
      roster = Roster(readOnly: voices, alertNames: names)
      phase = .failed(Self.unreadable(error, store.roster))
    }
    pendingRecovery = false
    retryFailed = false
    blockedField = nil
    if let receipt = mergeReceipt, !roster.people.contains(receipt.person) { mergeReceipt = nil }
    if let selectedID, roster.person(selectedID)?.id != selectedID { self.selectedID = nil }
  }

  private static func unreadable(_ error: Error, _ list: RosterStore) -> Unreadable {
    switch error {
    case RosterStore.Failure.newerVersion: .newerVersion
    case RosterStore.Failure.unreadable: .broken(list.location)
    default: .other(reason(error))
    }
  }

  func retryRecovery() {
    guard !retrying else { return }
    retrying = true
    Task {
      await reload()
      retryFailed = pendingRecovery
      retrying = false
    }
  }

  func retry() {
    phase = .loading
    Task { await reload() }
  }

  var canEdit: Bool { phase == .ready && !isBusy }

  var rows: [RosterRow] { RosterRow.make(roster, voices: voicesDamaged ? nil : voices, query: query) }
  var selected: RosterRow? {
    selectedID.flatMap { id in RosterRow.make(roster, voices: voicesDamaged ? nil : voices, query: "").first { $0.id == id } }
  }

  // MARK: 走动

  func select(_ id: UUID?) {
    guard !isReading, id != selectedID else { return }
    blockedField = nil
    selectedID = id
    failure = nil
  }

  /// 从别处过来，可以带上要看的人。Esc 回到来之前的地方。
  func openPeople(selecting id: UUID? = nil) {
    guard !isReading else { return showPage() }
    tab = .people
    query = ""
    if let id { select(id) }
    showPage()
  }

  /// Esc 先收详情；没有可收的返回 false，由页面离开。
  func dismissDetail() -> Bool {
    switch tab {
    case .people where selectedID != nil: select(nil)
    case .clients where selectedClient != nil, .projects where selectedProject != nil: selectTag(nil)
    default: return false
    }
    return true
  }

  // MARK: 升级提示

  private static let introKey = "justsaid.roster.intro"

  /// 第一次打开时定下写什么，之后照那次写的出，直到关掉。原来什么都没有的新用户不出。
  func prepareIntro(terms: DictionaryStore) async {
    if let saved = defaults.string(forKey: Self.introKey) {
      intro = saved.isEmpty ? nil : saved
      return
    }
    // 刚装好就点进来时，启动那一遍可能还没补完，先补上再数。
    try? await store.updateRoster(alertNames: alerts.preferences.aliases)
    await reload()
    guard phase == .ready else { return }
    let hasTerms = await Task.detached { (try? terms.rawDictionaryLines)?.isEmpty == false }.value
    // 会议读不到时不定稿，下次再数。
    await reloadTags()
    guard survey != nil else { return }
    let (clients, projects) = (tags(isClient: true).count, tags(isClient: false).count)
    let moved = [
      roster.me.name.isEmpty ? nil : "你的名字", roster.people.isEmpty ? nil : "记住的 \(roster.people.count) 个人",
      clients == 0 ? nil : "\(clients) 个客户", projects == 0 ? nil : "\(projects) 个项目",
    ].compactMap { $0 }
    let last = moved.last ?? "", listed = moved.count > 1 ? moved.dropLast().joined(separator: "、") + "和" + last : last
    intro =
      moved.isEmpty
      ? (hasTerms ? "词典换成了名册。词典在「术语」里。" : nil)
      : "词典换成了名册。\(listed)都放进来了，词典在「术语」里。"
    defaults.set(intro ?? "", forKey: Self.introKey)
  }

  func dismissIntro() {
    intro = nil
    defaults.set("", forKey: Self.introKey)
  }

  // MARK: 名字和叫法

  /// 去掉首尾空白以后能用的名字；空的和「我」不行。
  static func acceptable(_ name: String) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty || VoiceprintPanelName.isReserved(name) ? nil : name
  }

  /// 名册里已经有人用这个名字。
  func isTaken(_ name: String) -> Bool {
    ([roster.me] + roster.people).contains { !$0.name.isEmpty && $0.name == Self.acceptable(name) }
  }

  /// 返回没存上的原因。
  func add(_ name: String) async -> String? {
    guard let name = Self.acceptable(name) else { return nil }
    let person = Roster.Person(name: name)
    if let text = await save(.person, { try $0.edit { $0.people.append(person) } }) { return text }
    query = ""
    select(person.id)
    return nil
  }

  /// 加上了，或本来就有，返回 true，框可以清空。
  func addAlias(_ text: String, to row: RosterRow) async -> Bool {
    let alias = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !alias.isEmpty, !row.allNames.contains(alias) else { return true }
    let heard = alerts.preferences.aliases
    return await save(.alias, alertNames: row.isMe && !heard.contains(alias) ? heard + [alias] : nil) {
      try $0.edit(row.id) { $0.aliases.append(alias) }
    } == nil
  }

  func removeAlias(_ alias: String, from row: RosterRow) async {
    let heard = alerts.preferences.aliases
    await save(.alias, alertNames: row.isMe ? heard.filter { $0 != alias } : nil) {
      try $0.edit(row.id) { $0.aliases.removeAll { $0 == alias } }
    }
  }

  func setClient(_ client: String, of row: RosterRow) async {
    let client = client.trimmingCharacters(in: .whitespacesAndNewlines)
    await save(.client) { try $0.edit(row.id) { $0.client = client.isEmpty ? nil : client } }
  }

  /// 只在会议和待办里出现过的客户、项目还没有名册记录，第一次打开时才写入。
  func spelling(for owner: TermOwner) -> Bool {
    roster.details(owner)?.enabled ?? false
  }

  func setSpelling(_ enabled: Bool, for owner: TermOwner) async {
    guard let dictionary, enabled != spelling(for: owner) else { return }
    await save(.spelling(owner)) { list in
      try OutboundNames(dictionary: dictionary, roster: list).setSpelling(enabled, for: owner)
    }
  }

  /// 提醒要听的名字先改，再改名单：断在中间，下次启动会补齐，不丢名字。没存上就改回去。
  @discardableResult
  func save(
    _ field: Field, alertNames: [String]? = nil, _ change: @escaping @Sendable (RosterStore) throws -> Void
  ) async -> String? {
    guard canEdit else { return "名册正忙，请重试" }
    isBusy = true
    defer { isBusy = false }
    failure = nil
    let before = alerts.preferences.aliases, list = await store.roster
    if let alertNames, alertNames != before { alerts.setAliases(alertNames) }
    do {
      try await Task.detached { try change(list) }.value
      await reload()
      return nil
    } catch {
      if alertNames != nil { alerts.setAliases(before) }
      if error is RosterStore.RecoveryRequired {
        await reload()
        blockedField = field
        return error.localizedDescription
      }
      let text = Self.reason(error)
      failure = (field, "没存上：\(text)")
      return text
    }
  }

  func dismissDuplicate(_ other: Roster.Person, of person: Roster.Person) async {
    _ = await save(.duplicate) { list in try list.edit { try $0.dismissDuplicate(other, of: person) } }
  }

  func merge(_ pair: PersonPair, name: String, client: String?, heard: Set<UUID>, sendNames: Bool) async throws {
    guard canEdit, !isReading else { throw PersonMergeFailure.changed }
    isBusy = true
    defer { isBusy = false }
    let receipt = try await store.mergePeople(pair.first, pair.second, name: name, client: client,
      generation: pair.snapshot.generation, heard: heard, sendNames: sendNames,
      confirmed: pair.consent, dictionary: dictionary)
    merging = nil
    await reload()
    select(receipt.person.id)
    mergeError = nil
    mergeReceipt = receipt
  }

  func undoMerge() async {
    guard let receipt = mergeReceipt, canEdit else { return }
    isBusy = true
    defer { isBusy = false }
    do {
      try await store.undoMerge(receipt, dictionary: dictionary)
      mergeReceipt = nil
      await reload()
    } catch {
      if error is RosterStore.RecoveryRequired {
        mergeReceipt = nil
        await reload()
        blockedField = .duplicate
        return
      }
      mergeError = error is PersonMergeFailure ? "这个人后来又改过，不能撤销了。" : "没能撤销，请再试一次。"
      if error is PersonMergeFailure { mergeReceipt = nil }
    }
  }

  // MARK: 改名

  func beginRename(_ row: RosterRow) {
    guard let person = roster.person(row.id) else { return }
    if roster.awaitingMerge(row.id) {
      blockedField = .rename
      return
    }
    rename = Rename(
      person: person, isMe: row.isMe,
      sharesName: ([roster.me] + roster.people).contains { $0.id != row.id && $0.name == person.name })
  }

  /// 在后台数。待办和会议在同一块盘上，盘没接上时不给改，免得待办里留下旧名字。
  func reach(of rename: Rename) async -> Reach {
    let person = rename.person
    guard !person.name.isEmpty else { return .counted(meetings: 0, todos: 0, trashed: 0) }
    let meetings = meetings, store = todos.store, isMe = rename.isMe
    return await Task.detached(priority: .userInitiated) {
      guard meetings.isStorageReachable() else {
        return .refused(MeetingTagRenameError.storageUnavailable.errorDescription ?? "")
      }
      guard let state = try? store.load().state, state.revision >= store.minimumRevision else {
        return .refused(TodoText.readFailureBanner)
      }
      let named = TodoStore.assigned(to: person.name, in: state)
      return .counted(
        meetings: isMe ? 0 : try? meetings.meetingCount(naming: person.id, previousIDs: person.previousIDs), todos: named.count,
        trashed: named.count { $0.removedAt != nil })
    }.value
  }

  /// 待办先改：它最可能写不进去，没成时别的都还没动。返回没存上的原因。
  func submit(_ rename: Rename, name: String, includingTodos: Bool) async -> String? {
    guard let name = Self.acceptable(name), canEdit else { return "名册正忙，请重试" }
    let old = rename.person.name
    isBusy = true
    defer { isBusy = false }
    failure = nil
    let heard = alerts.preferences.aliases, store = store, id = rename.person.id
    do {
      if roster.awaitingMerge(id) { throw RosterStore.RecoveryRequired() }
      if includingTodos { try todos.renameAssignee(from: old, to: name) }
      if rename.isMe { alerts.setAliases(Self.heard(heard, renaming: old, to: name)) }
      try await store.rename(id, to: name)
      // 新名字原来就是叫法的，不留两份。
      let list = await store.roster
      _ = try? await Task.detached { try list.edit(id) { $0.aliases.removeAll { $0 == name } } }.value
      await reload()
      return nil
    } catch {
      if rename.isMe { alerts.setAliases(heard) }
      return Self.reason(error)
    }
  }

  /// 原来听着的换成新名字，原来关掉的照旧关着；第一次填名字默认听。
  static func heard(_ heard: [String], renaming old: String, to name: String) -> [String] {
    guard !old.isEmpty else { return heard.contains(name) ? heard : [name] + heard }
    var seen = Set<String>()
    return heard.map { $0 == old ? name : $0 }.filter { seen.insert($0).inserted }
  }

  // MARK: 声音和删除

  func editVoice(_ row: RosterRow, _ edit: VoiceprintStore.Edit) {
    let store = store
    perform(.voice, failed: "没存上") { try await store.edit(row.id, edit) }
  }

  /// 最后一场拿掉就没有声音了，和忘记声音一样先问。
  func removeMeeting(_ meeting: UUID, from row: RosterRow) {
    if voices.first(where: { $0.id == row.id })?.meetings.count == 1 {
      forgetting = row
    } else {
      editVoice(row, .removeMeeting(meeting))
    }
  }

  func forgetForMerge(_ row: RosterRow, generation: Int) async throws -> VoiceprintSnapshot {
    guard canEdit else { throw PersonMergeFailure.changed }
    isBusy = true
    defer { isBusy = false }
    do {
      let next = try await store.forgetForMerge(row.id, generation: generation, meeting: meetings)
      await reload()
      return next
    } catch {
      await reload()
      throw error
    }
  }

  func forgetVoice(_ row: RosterRow) {
    let store = store, meetings = meetings
    perform(.voice, failed: "声音没删完") { try await store.forget(row.id, meeting: meetings) }
  }

  func delete(_ row: RosterRow) {
    guard canEdit, !voicesDamaged, let dictionary else { return }
    let store = store, meetings = meetings
    perform(.person, failed: "没删完，再删一次") {
      try await store.removePerson(row.id, meetings: meetings, dictionary: dictionary)
    }
  }

  /// 声音档案坏了：清空后重新登记。
  func clearVoices() {
    let store = store, meetings = meetings
    perform(.voice, failed: "没清空") { try await store.forget(nil, meeting: meetings) }
  }

  func perform(_ field: Field, failed: String, _ action: @escaping @Sendable () async throws -> Void) {
    guard !isBusy else { return }
    isBusy = true
    failure = nil
    Task {
      do { try await action() } catch VoiceprintStore.Error.insufficient {
        failure = (field, "请先补录声音。")
      } catch is RosterStore.RecoveryRequired {
        blockedField = field
      } catch {
        failure = (field, "\(failed)：\(Self.reason(error))")
      }
      await reload()
      isBusy = false
    }
  }

  nonisolated static func reason(_ error: Error) -> String {
    switch error {
    case RosterStore.Failure.unreadable: "名单文件坏了"
    case RosterStore.Failure.inaccessible(.fileReadNoPermission): "没有读取权限"
    case RosterStore.Failure.inaccessible: "暂时读不到名单文件"
    case RosterStore.Failure.newerVersion: "名单是更新的版本存的，先更新 App"
    case is VoiceprintStore.Error: "声音档案刚有变化，或需要修复"
    default: FailureReason.text(of: error, what: "写名册", noPermission: "没有写入权限", other: "无法写入本机文件")
    }
  }
}

extension Roster {
  /// 名单读不出时只拿来显示：名字用声音档案里的昵称顶着。
  fileprivate init(readOnly voices: [VoiceprintProfile], alertNames: [String]) {
    self.init()
    me = Person(
      id: voices.first(where: \.isSelf)?.id ?? me.id, name: alertNames.first ?? "",
      aliases: Array(alertNames.dropFirst()))
    people = voices.filter { !$0.isSelf }.map { Person(id: $0.id, name: $0.nickname, created: $0.created) }
  }
}

extension RosterStore {
  /// 改一个人，「我」也算。人已经不在了就是没存上。
  fileprivate func edit(_ id: UUID, _ change: (inout Roster.Person) -> Void) throws {
    try edit { list in
      if list.me.id == id {
        change(&list.me)
      } else if let index = list.people.firstIndex(where: { $0.id == id }) {
        change(&list.people[index])
      } else {
        throw Failure.invalid
      }
    }
  }
}

/// 表里的一行，也给详情用。
struct RosterRow: Identifiable, Equatable {
  enum Voice: Equatable {
    case none, enrolled, paused, insufficient, deleting
    /// 旧版本声音模型记的，已经认不出人。
    case outdated
    /// 声音档案读不出，不知道有没有。
    case unknown
  }

  let id: UUID
  let isMe: Bool
  let name: String
  let aliases: [String]
  let client: String?
  let voice: Voice
  /// 「12月24日加入」，只在重名又没有别的可分时有。
  let joined: String?

  var allNames: [String] { (name.isEmpty ? [] : [name]) + aliases }

  static func make(_ roster: Roster, voices: [VoiceprintProfile]?, query: String) -> [RosterRow] {
    let people = roster.people.sorted {
      let order = RosterOrder.compare($0.name, $1.name)
      return order == .orderedSame ? $0.created < $1.created : order == .orderedAscending
    }
    let sameName = Dictionary(grouping: people, by: \.name).filter { $0.value.count > 1 }
    func row(_ person: Roster.Person, isMe: Bool) -> RosterRow {
      let peers = sameName[person.name] ?? []
      let blank = !isMe && !peers.isEmpty && person.client == nil && person.aliases.isEmpty
      return RosterRow(
        id: person.id, isMe: isMe, name: person.name, aliases: person.aliases, client: person.client,
        voice: voices.map { voice($0.first { $0.id == person.id }) } ?? .unknown, joined: blank ? joined(person, among: peers) : nil)
    }
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return ([row(roster.me, isMe: true)] + people.map { row($0, isMe: false) }).filter { row in
      needle.isEmpty || row.allNames.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
  }

  private static func voice(_ profile: VoiceprintProfile?) -> Voice {
    guard let profile else { return .none }
    if profile.deletionPending { return .deleting }
    if !profile.compatible { return .outdated }
    if !profile.sufficient { return .insufficient }
    return profile.manuallyPaused ? .paused : .enrolled
  }

  static func joined(_ person: Roster.Person, among peers: [Roster.Person]) -> String {
    let day = ChineseDateText.day(person.created)
    let shared = peers.contains { $0.id != person.id && ChineseDateText.day($0.created) == day }
    return day + (shared ? " \(ChineseDateText.time(person.created)) " : "") + "加入"
  }
}

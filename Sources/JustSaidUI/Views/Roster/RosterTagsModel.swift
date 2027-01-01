import AppKit
import Combine
import JustSaidCore

/// 名册「客户」「项目」两页：列谁、开着哪个、叫法和手动新建。改名、合并、删除交给 `MeetingTagRenameSession`。
extension RosterPageModel {
  // MARK: 读

  /// 两页挂着的时候跟着会议、待办和名册变；回到前台再看一次盘接上没有。
  func observeTags() async {
    let changes = todos.tagDirectory.objectWillChange.map { _ in () }
      .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in () })
      .buffer(size: 1, prefetch: .byRequest, whenFull: .dropOldest).values
    await reloadTags()
    for await _ in changes { await reloadTags() }
  }

  func reloadTags() async {
    let renamer = MeetingTagRenamer(store: meetings, todos: todos.store)
    do {
      survey = try await Task.detached(priority: .userInitiated) { try renamer.survey() }.value
      surveyFailure = nil
    } catch {
      survey = nil
      surveyFailure =
        error is MeetingTagRenameError
        ? "存放会议的磁盘没有连接，会议和待办上写着的读不到。下面只列名册里记着的，接上后再改名、合并或删除。" : TodoText.readFailureBanner
    }
    // 正在写的那一刻新旧名字都可能不在，等它写完再看。
    if tagRename?.isWriting != true {
      if let tag = selectedClient, !tags(isClient: true).contains(tag) { selectedClient = nil }
      if let tag = selectedProject, !tags(isClient: false).contains(tag) { selectedProject = nil }
    }
  }

  func retryTags() { Task { await reloadTags() } }

  /// 会议和没进回收箱的待办上写着的，加名册里记着的。
  func tags(isClient: Bool) -> [MeetingTag] {
    let listed = roster.listedTags.union(survey.map { Set($0.listed.keys) } ?? [])
    return listed.filter { $0.isClient == isClient }
  }

  private func row(_ tag: MeetingTag, projects: [MeetingTag]) -> RosterTagRow {
    let usage = survey?.usage(of: tag)
    return RosterTagRow(
      tag: tag, aliases: roster.aliases(of: tag), meetings: usage?.meetings ?? 0,
      todos: (usage?.todos ?? 0) - (usage?.trashedTodos ?? 0), trashedTodos: usage?.trashedTodos ?? 0, isCounted: survey != nil,
      projects: tag.isClient ? projects.filter { $0.owner == tag.name }.map(\.name).sorted(by: RosterOrder.precedes) : [])
  }

  var tagRows: [RosterTagRow] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines), projects = tags(isClient: false)
    return tags(isClient: tab == .clients).map { row($0, projects: projects) }
      .filter { row in
        needle.isEmpty || ([row.tag.name] + row.aliases).contains { $0.localizedCaseInsensitiveContains(needle) }
      }
      .sorted {
        $0.tag.name == $1.tag.name
          ? RosterOrder.precedes($0.tag.owner ?? "", $1.tag.owner ?? "") : RosterOrder.precedes($0.tag.name, $1.tag.name)
      }
  }

  var selectedTag: MeetingTag? { tab == .clients ? selectedClient : tab == .projects ? selectedProject : nil }
  var selectedTagRow: RosterTagRow? { selectedTag.map { row($0, projects: tags(isClient: false)) } }

  /// 名字或叫法相同的别的客户，或同一个客户下别的项目。
  func duplicates(of tag: MeetingTag) -> [MeetingTag] {
    roster.duplicates(of: tag, among: tags(isClient: tag.isClient)).sorted { RosterOrder.precedes($0.name, $1.name) }
  }

  /// 「合并到」列哪些。项目只列同一个客户下的。
  func mergeTargets(of tag: MeetingTag) -> [String] {
    tags(isClient: tag.isClient).filter { $0 != tag && $0.owner == tag.owner }.map(\.name).sorted(by: RosterOrder.precedes)
  }

  /// 写着属于它的项目和人。
  func owned(by tag: MeetingTag) -> (projects: Int, people: Int) {
    guard tag.isClient else { return (0, 0) }
    return (tags(isClient: false).count { $0.owner == tag.name }, roster.people.count { MeetingTag.clean($0.client) == tag.name })
  }

  /// 改名、合并、删除要会议、待办和名册都读得到。
  var canChangeTags: Bool { canEdit && survey != nil && tagRename?.isBusy != true }

  // MARK: 走动

  func selectTag(_ tag: MeetingTag?) {
    failure = nil
    mergingTag = nil
    if tab == .clients { selectedClient = tag } else if tab == .projects { selectedProject = tag }
  }

  /// 改名、合并、撤销以后，开着的详情跟到新名字；去掉的收起。
  func follow(_ batch: MeetingTagBatch) async {
    func moved(_ open: MeetingTag?) -> MeetingTag? {
      guard let open else { return nil }
      if open.renamed(to: "") == batch.tag.renamed(to: ""), open.name == batch.from { return batch.to.map { open.renamed(to: $0) } }
      if batch.tag.isClient, case .project(let name, let owner) = open, let owner, owner == batch.from {
        return .project(name, client: batch.to)
      }
      return open
    }
    if batch.isFinished { (selectedClient, selectedProject) = (moved(selectedClient), moved(selectedProject)) }
    // 名册还没打开过就不读，等打开时再读。
    guard phase != .loading else { return }
    await reload()
    await reloadTags()
  }

  // MARK: 新建、叫法、属于哪个客户

  /// 能不能用这个名字，不能时写原因。
  static func reservedTagName(_ name: String) -> String? {
    MeetingTag.clean(name) == MeetingTagRenameText.untagged ? MeetingTagRenameText.reserved : nil
  }

  /// 要新建的那一个。空的不行。
  func newTag(_ name: String, client: String) -> MeetingTag? {
    MeetingTag.clean(name).map { tab == .clients ? .client($0) : .project($0, client: MeetingTag.clean(client)) }
  }

  /// 只为保留旧叫法而建的记录，可以在「新增」里转成手建。
  func isTaken(_ tag: MeetingTag) -> Bool {
    !roster.isReferenceOnly(tag) && tags(isClient: tag.isClient).contains(tag)
  }

  /// 拿它当叫法的那一个。项目只看同一个客户下的。
  func tagAlsoCalled(_ tag: MeetingTag) -> MeetingTag? {
    tags(isClient: tag.isClient).filter { $0.owner == tag.owner && roster.aliases(of: $0).contains(tag.name) }
      .min { RosterOrder.precedes($0.name, $1.name) }
  }

  /// 返回没存上的原因。
  func addTag(_ tag: MeetingTag) async -> String? {
    guard Self.reservedTagName(tag.name) == nil, !isTaken(tag) else { return nil }
    if let text = await save(.person, { try $0.edit { $0.add(tag) } }) { return text }
    query = ""
    selectTag(tag)
    return nil
  }

  /// 加上了，或本来就有，返回 true，框可以清空。
  func addAlias(_ text: String, to row: RosterTagRow) async -> Bool {
    guard let alias = MeetingTag.clean(text), alias != row.tag.name, !row.aliases.contains(alias) else { return true }
    return await save(.alias) { try $0.edit { $0.setAliases($0.aliases(of: row.tag) + [alias], of: row.tag) } } == nil
  }

  func removeAlias(_ alias: String, from row: RosterTagRow) async {
    await save(.alias) { try $0.edit { $0.setAliases($0.aliases(of: row.tag).filter { $0 != alias }, of: row.tag) } }
  }

  static func takenText(_ tag: MeetingTag) -> String {
    if tag.isClient { return "名册里已经有「\(tag.name)」了。" }
    return (tag.owner.map { "\($0)下面" } ?? "没填客户的项目里") + "已经有「\(tag.name)」了。"
  }

  /// 只给手动新建、还没有会用的项目。那个客户下面已经有同名的就不改。
  func setOwner(_ client: String, of row: RosterTagRow) async {
    let target = MeetingTag.project(row.tag.name, client: MeetingTag.clean(client))
    guard target != row.tag else { return }
    guard !tags(isClient: false).contains(target) else {
      return failure = (.client, Self.takenText(target))
    }
    if await save(.client, { try $0.edit { $0.setOwner(target.owner, of: row.tag) } }) == nil { selectTag(target) }
  }

  /// 不是同一个，以后不再提。
  func dismissDuplicate(_ other: MeetingTag, of tag: MeetingTag) async {
    await save(.duplicate) { try $0.edit { $0.markDistinct(tag, other) } }
  }
}

/// 「客户」「项目」表里的一行，也给详情用。场数不含回收箱里的待办。
struct RosterTagRow: Identifiable, Equatable {
  let tag: MeetingTag
  let aliases: [String]
  let meetings: Int
  let todos: Int
  let trashedTodos: Int
  /// 会议和待办读得到，场数算数。
  let isCounted: Bool
  /// 客户名下的项目。
  let projects: [String]

  var id: MeetingTag { tag }
  var isUsed: Bool { meetings > 0 || todos > 0 }

  /// 「12 场会、9 条待办」，不含回收箱里的；没用过的写「还没用过」；读不到时空着，不写 0。
  var usageText: String {
    guard isCounted else { return "" }
    let parts = [meetings > 0 ? "\(meetings) 场会" : nil, todos > 0 ? "\(todos) 条待办" : nil].compactMap { $0 }
    if parts.isEmpty { return trashedTodos > 0 ? "只在" + MeetingTagRenameText.trashOnly(trashedTodos) : "还没用过" }
    return parts.joined(separator: "、")
  }
}

/// 按名字排，中文按拼音。
enum RosterOrder {
  private static let pinyin = Locale(identifier: "zh_CN@collation=pinyin")

  static func compare(_ first: String, _ second: String) -> ComparisonResult {
    first.compare(second, options: [.numeric, .caseInsensitive], locale: pinyin)
  }

  static func precedes(_ first: String, _ second: String) -> Bool {
    let order = compare(first, second)
    return order == .orderedSame ? first < second : order == .orderedAscending
  }
}

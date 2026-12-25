import Foundation

/// 用户点过「不是」：这两个客户，或同一个客户下的这两个项目，不再提示可能重复。
package struct DistinctTags: Codable, Equatable, Sendable {
  let isProject: Bool
  /// 项目属于哪个客户。
  var client: String?
  /// 两个名字，排好序。
  var names: [String]

  init(_ first: MeetingTag, _ second: MeetingTag) {
    if case .project = first { isProject = true } else { isProject = false }
    client = first.owner
    names = [first.name, second.name].sorted()
  }

  fileprivate func isAbout(_ tag: MeetingTag) -> Bool { self == DistinctTags(tag, tag.renamed(to: other(than: tag.name))) }
  fileprivate func other(than name: String) -> String { names.first { $0 != name } ?? name }
}

/// 名册里跟着客户、项目走的那几样，改之前和改之后各一份。撤销照它还原。
struct RosterTagChange: Equatable, Sendable {
  struct Part: Equatable, Sendable {
    var clients: [Roster.Client]
    var projects: [Roster.Project]
    /// 人属于哪个客户。没填的不在里面。
    var owners: [UUID: String]
    var distinct: [DistinctTags]

    init(_ roster: Roster) {
      clients = roster.clients
      projects = roster.projects
      owners = roster.people.reduce(into: [:]) { $0[$1.id] = $1.client }
      distinct = roster.distinctTags
    }
  }

  let before: Part
  let after: Part
}

/// 名册记的一个客户或项目。改名、合并和撤销对两种是同一套。
private protocol TagRecord: Equatable, SpelledEntry {
  var tag: MeetingTag { get }
  var name: String { get set }
  var aliases: [String] { get set }
  var helpsSpelling: Bool { get set }
  var terms: [Roster.ClaimedTerm] { get set }
}

extension Roster.Client: TagRecord {
  var tag: MeetingTag { .client(name) }
}

extension Roster.Project: TagRecord {
  var tag: MeetingTag { .project(name, client: client) }
}

extension Roster {
  /// 名册自己写着这个客户或项目，没有会议和待办用它也列出来。
  package func lists(_ tag: MeetingTag) -> Bool { listedTags.contains(tag) }

  /// 有记录的，加上项目和人写着属于的客户。
  package var listedTags: Set<MeetingTag> {
    let owners = projects.compactMap(\.client) + people.compactMap(\.client)
    return Set(clients.map(\.tag) + projects.map(\.tag) + owners.compactMap(MeetingTag.clean).map { .client($0) })
  }

  package func aliases(of tag: MeetingTag) -> [String] {
    switch tag {
    case .client: clients.first { $0.tag == tag }?.aliases ?? []
    case .project: projects.first { $0.tag == tag }?.aliases ?? []
    }
  }

  /// 还没有记录就建一条。
  package mutating func setAliases(_ aliases: [String], of tag: MeetingTag) {
    add(tag)
    switch tag {
    case .client: for index in clients.indices where clients[index].tag == tag { clients[index].aliases = aliases }
    case .project: for index in projects.indices where projects[index].tag == tag { projects[index].aliases = aliases }
    }
  }

  /// 手动新建。已经有的不动。
  package mutating func add(_ tag: MeetingTag) {
    switch tag {
    case .client(let name): if !clients.contains(where: { $0.tag == tag }) { clients.append(Client(name: name)) }
    case .project(let name, let client):
      if !projects.contains(where: { $0.tag == tag }) { projects.append(Project(name: name, client: client)) }
    }
  }

  /// 换一条项目记录属于的客户。会议上写着的不在这里改。
  package mutating func setOwner(_ client: String?, of tag: MeetingTag) {
    let target = MeetingTag.project(tag.name, client: client)
    guard !lists(target) else { return }
    for index in projects.indices where projects[index].tag == tag { projects[index].client = client }
    distinctTags.removeAll { $0.isAbout(tag) }
  }

  // MARK: 可能重复

  /// 名字或叫法相同的：不分大小写、空格、全角半角。只是互相包含的不算，点过「不是」的不算。
  package func duplicates(of tag: MeetingTag, among tags: [MeetingTag]) -> [MeetingTag] {
    func names(_ tag: MeetingTag) -> Set<String> {
      Set(([tag.name] + aliases(of: tag)).map(MeetingTagNames.folded)).subtracting([""])
    }
    let mine = names(tag)
    return tags.filter { other in
      guard other != tag, other.renamed(to: "") == tag.renamed(to: "") else { return false }
      return !mine.isDisjoint(with: names(other)) && !isDistinct(tag, other)
    }
  }

  package func isDistinct(_ first: MeetingTag, _ second: MeetingTag) -> Bool {
    distinctTags.contains(DistinctTags(first, second))
  }

  package mutating func markDistinct(_ first: MeetingTag, _ second: MeetingTag) {
    let pair = DistinctTags(first, second)
    if !distinctTags.contains(pair) { distinctTags.append(pair) }
  }

  // MARK: 改名、合并、去掉

  /// 两边只有一边开着，合成时先问另一边的名字和叫法。客户名下的同名项目也会合并。
  func additionalNames(merging tag: MeetingTag, into name: String) -> [String] {
    func additions(_ first: MeetingTag, _ second: MeetingTag) -> [String] {
      guard let a = details(.tag(first)), let b = details(.tag(second)), a.enabled != b.enabled else { return [] }
      let (on, off) = a.enabled ? (a, b) : (b, a)
      let existing = Set([on.name] + on.aliases)
      return ([off.name] + off.aliases).filter { !existing.contains($0) }
    }
    var result = additions(tag, tag.renamed(to: name))
    if tag.isClient {
      for project in projects where project.tag.owner == tag.name {
        let target = MeetingTag.project(project.name, client: name)
        if lists(target) { result += additions(project.tag, target) }
      }
    }
    var seen = Set<String>()
    return result.filter { seen.insert($0).inserted }
  }

  /// 会议和待办上的名字换了，名册跟着换：它的记录、它名下的项目、属于它的人、点过的「不是」。
  /// `newName` 是 nil 就是删掉，它的项目和人留下，不再属于任何客户。
  /// `keepsAlias` 时旧名字也成为叫法。没有要记的就什么都不变。
  package mutating func moveTag(_ tag: MeetingTag, to newName: String?, keepsAlias: Bool, sendMerged: Bool? = nil) {
    let target = newName.map { tag.renamed(to: $0) }
    switch tag {
    case .client(let name):
      Self.move(&clients, tag, to: target, keepsAlias: keepsAlias, sendMerged: sendMerged) { Client(name: $0.name) }
      for project in projects.map(\.tag) where project.owner == name {
        Self.move(&projects, project, to: .project(project.name, client: newName), keepsAlias: false, sendMerged: sendMerged) {
          Project(name: $0.name, client: $0.owner)
        }
      }
      for index in people.indices where MeetingTag.clean(people[index].client) == name { people[index].client = newName }
    case .project:
      Self.move(&projects, tag, to: target, keepsAlias: keepsAlias, sendMerged: sendMerged) { Project(name: $0.name, client: $0.owner) }
    }
    moveDistinct(tag, to: newName)
  }

  /// 目标已经有记录就并进去：叫法放一起，归它的词典行也过去。
  private static func move<Record: TagRecord>(
    _ records: inout [Record], _ tag: MeetingTag, to target: MeetingTag?, keepsAlias: Bool, sendMerged: Bool?, make: (MeetingTag) -> Record
  ) {
    let old = records.first { $0.tag == tag }
    guard let target else { return records.removeAll { $0.tag == tag } }
    guard old != nil || keepsAlias else { return }
    let kept = records.first { $0.tag == target }
    var next = make(target), seen: Set = [target.name]
    let names = (kept?.aliases ?? []) + (keepsAlias ? [tag.name] : []) + (old?.aliases ?? [])
    next.aliases = names.filter { seen.insert($0).inserted }
    next.terms = (kept?.terms ?? []) + (old?.terms ?? [])
    if kept == nil && !keepsAlias {
      next.helpsSpelling = old?.helpsSpelling == true
    } else {
      let either = kept?.helpsSpelling == true || old?.helpsSpelling == true
      next.helpsSpelling = either && (sendMerged ?? (kept?.helpsSpelling == true && old?.helpsSpelling == true))
    }
    if let index = records.firstIndex(where: { $0.tag == target }) { records[index] = next } else {
      if !keepsAlias, let index = records.firstIndex(where: { $0.tag == tag }) { records[index] = next } else { records.append(next) }
    }
    records.removeAll { $0.tag == tag }
  }

  private mutating func moveDistinct(_ tag: MeetingTag, to newName: String?) {
    let old = distinctTags
    distinctTags = []
    for var pair in old {
      if pair.isAbout(tag) {
        let other = pair.other(than: tag.name)
        guard let newName, newName != other else { continue }
        pair.names = [newName, other].sorted()
      } else if case .client(let name) = tag, pair.isProject, pair.client == name {
        pair.client = newName
      }
      if !distinctTags.contains(pair) { distinctTags.append(pair) }
    }
  }

  // MARK: 撤销

  /// 只还原那一次动过的；之后用户又改过的那几条，把那一次带来的拿掉，别的留着。
  mutating func revert(_ change: RosterTagChange) {
    let (before, after) = (change.before, change.after)
    clients = Self.reverted(clients, before: before.clients, after: after.clients)
    projects = Self.reverted(projects, before: before.projects, after: after.projects)
    for index in people.indices {
      let id = people[index].id
      if before.owners[id] != after.owners[id], people[index].client == after.owners[id] { people[index].client = before.owners[id] }
    }
    distinctTags =
      distinctTags == after.distinct ? before.distinct : Self.reverted(distinctTags, before: before.distinct, after: after.distinct)
  }

  private static func reverted<Record: TagRecord>(_ now: [Record], before: [Record], after: [Record]) -> [Record] {
    guard now != after else { return before }
    var result = now
    for tag in Set((before + after).map(\.tag)) {
      let old = before.first { $0.tag == tag }, new = after.first { $0.tag == tag }
      guard old != new else { continue }
      let index = result.firstIndex { $0.tag == tag }
      if index.map({ result[$0] }) == new {
        if let index { result.remove(at: index) }
        if let old { result.insert(old, at: min(index ?? result.count, result.count)) }
      } else if let index {
        result[index].aliases = reverted(result[index].aliases, before: old?.aliases ?? [], after: new?.aliases ?? [])
        result[index].terms = reverted(result[index].terms, before: old?.terms ?? [], after: new?.terms ?? [])
      } else if let old {
        result.append(old)
      }
    }
    return result
  }

  private static func reverted<Value: Equatable>(_ now: [Value], before: [Value], after: [Value]) -> [Value] {
    let kept = now.filter { before.contains($0) || !after.contains($0) }
    return kept + before.filter { !after.contains($0) && !kept.contains($0) }
  }
}

import Combine
import Foundation
import JustSaidCore

/// 会议、待办和名册记录里的客户、项目，合成一份内存里的候选，各处都从这里取。
/// 本次运行里新填的马上看得到；名字归会议和待办，叫法和手动新建的归名册，这里不存盘。
@MainActor
final class ClientProjectDirectory: ObservableObject {
  private struct Entry: Equatable {
    var client: String
    var project: String
    var date: Date
    var key: String
  }
  private var meetings: [Entry] = []
  private var todos: [Entry] = []
  private var additions: [Entry] = []
  private var recorded: [Entry] = []
  @Published private var roster = Roster()
  @Published private var entries: [Entry] = []

  var clients: [String] { unique(entries.map(\.client)) }

  func projects(for client: String) -> [String] {
    let client = clean(client)
    return unique(entries.filter { client.isEmpty || $0.client == client }.map(\.project))
  }

  /// 按叫法也搜得到。选中以后写进去的是名字，不是叫法。
  var clientAliases: [String: [String]] { aliases(clients.map { .client($0) }) }

  /// 和 `projects(for:)` 列的是同一批。没选客户时，几个客户的同名项目叫法放一起。
  func projectAliases(for client: String) -> [String: [String]] {
    let client = clean(client)
    return aliases(
      Set(entries.filter { !$0.project.isEmpty && (client.isEmpty || $0.client == client) }.map {
        .project($0.project, client: MeetingTag.clean($0.client))
      }))
  }

  private func aliases(_ tags: some Sequence<MeetingTag>) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for tag in tags {
      let names = roster.aliases(of: tag)
      if !names.isEmpty { result[tag.name, default: []] += names }
    }
    return result
  }

  /// 会议和未移除待办里真写着的，加名册里记着的，不含本次运行新填、还没存进去的。
  func recordedClients() -> [String] { unique((meetings + todos + recorded).map(\.client)).sorted() }

  /// 只列这个客户下面的；nil 是没填客户的那一组。
  func recordedProjects(client: String?) -> [String] {
    unique((meetings + todos + recorded).filter { $0.client == client ?? "" }.map(\.project)).sorted()
  }

  /// 本次运行里填过旧名的跟着换，不然旧名会一直留在候选里，直到退出。
  func follow(_ swap: MeetingTagSwap) {
    guard swap.movesDrafts else { return }
    let old = additions
    additions = []
    for var entry in old {
      swap.apply(client: &entry.client, project: &entry.project)
      if entry.client.isEmpty, entry.project.isEmpty { continue }
      entry.key = "\(entry.client)\u{0}\(entry.project)"
      additions.removeAll { $0.key == entry.key }
      additions.append(entry)
    }
    rebuild()
  }

  func client(for project: String) -> String? {
    let project = clean(project)
    guard !project.isEmpty else { return nil }
    return entries.first { $0.project == project && !$0.client.isEmpty }?.client
  }

  func replaceMeetings(_ items: [MeetingLibraryItem]) {
    meetings = items.map {
      Entry(
        client: clean($0.client ?? ""), project: clean($0.project ?? ""), date: $0.startedAt,
        key: $0.id)
    }
    rebuild()
  }

  func replaceTodos(_ items: [TodoItem]) {
    todos = items.filter { $0.removedAt == nil }.map {
      Entry(
        client: clean($0.client ?? ""), project: clean($0.project ?? ""), date: $0.updatedAt,
        key: $0.id.uuidString)
    }
    rebuild()
  }

  /// 名册里记着的排在最后，别的顺序不变。
  func replaceRoster(_ roster: Roster) {
    guard roster != self.roster else { return }
    self.roster = roster
    recorded = roster.listedTags.map { tag in
      let (client, project) = tag.isClient ? (tag.name, "") : (tag.owner ?? "", tag.name)
      return Entry(client: client, project: project, date: .distantPast, key: "\(client)\u{0}\(project)")
    }
    rebuild()
  }

  func remember(client: String, project: String, at date: Date = .now) {
    let client = clean(client)
    let project = clean(project)
    guard !client.isEmpty || !project.isEmpty else { return }
    additions.removeAll { $0.client == client && $0.project == project }
    additions.append(
      Entry(client: client, project: project, date: date, key: "\(client)\u{0}\(project)"))
    rebuild()
  }

  func selectingClient(_ client: String, project: String) -> (client: String, project: String) {
    let client = clean(client)
    let project = clean(project)
    return (client, client.isEmpty || projects(for: client).contains(project) ? project : "")
  }

  func selectingProject(_ project: String, client: String) -> (client: String, project: String) {
    let project = clean(project)
    let client = clean(client)
    return (client.isEmpty ? self.client(for: project) ?? "" : client, project)
  }

  private func rebuild() {
    let next = (meetings + todos + additions + recorded).sorted {
      $0.date == $1.date ? $0.key < $1.key : $0.date > $1.date
    }
    if next != entries { entries = next }
  }

  private func clean(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private func unique(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

import Foundation

/// 用过的客户、项目名：会议和没进回收箱的待办里写着的，去掉首尾空白，分大小写。项目按客户分开。
/// 给命令用，只读，不写任何文件。
package struct MeetingTagNames: Sendable {
  package struct Usage: Equatable, Sendable {
    package var meetings = 0
    package var todos = 0

    package init(meetings: Int = 0, todos: Int = 0) {
      self.meetings = meetings
      self.todos = todos
    }
  }

  package let usage: [MeetingTag: Usage]
  /// 待办读不出，名字和条数只来自会议。
  package let todosUnreadable: Bool
  /// 有 `meeting.json` 却读不出来的会。
  package let unreadableMeetings: Int

  /// 先看盘再读待办：盘没接上时待办文件也不在，会读成一条都没有。
  package init(store: MeetingStore, todos: TodoStore) throws {
    guard store.canListMeetings else { throw MeetingTagRenameError.storageUnavailable }
    let listing = store.meetingListing()
    guard listing.complete || store.canListMeetings else { throw MeetingTagRenameError.storageUnavailable }
    let items = try? todos.peek().todos
    var usage: [MeetingTag: Usage] = [:]
    func count(_ client: String?, _ project: String?, _ kind: WritableKeyPath<Usage, Int>) {
      let client = MeetingTag.clean(client)
      if let client { usage[.client(client), default: Usage()][keyPath: kind] += 1 }
      if let project = MeetingTag.clean(project) { usage[.project(project, client: client), default: Usage()][keyPath: kind] += 1 }
    }
    for meeting in listing.records { count(meeting.metadata.client, meeting.metadata.project, \.meetings) }
    for todo in items ?? [] where todo.removedAt == nil { count(todo.client, todo.project, \.todos) }
    self.usage = usage
    todosUnreadable = items == nil
    unreadableMeetings = listing.unreadable
  }

  package var clients: [String] {
    usage.keys.compactMap { if case .client(let name) = $0 { name } else { nil } }.sorted()
  }

  /// 这个客户下面的；nil 是没填客户的那一组。
  package func projects(of client: String?) -> [String] {
    usage.keys.compactMap { if case .project(let name, client) = $0 { name } else { nil } }.sorted()
  }

  /// 和一个没用过的名字相近的：只差大小写、空格、全角半角，或者一个包含另一个。
  /// 找项目时别的客户下面的也算，同一个客户的排前面。
  package func similar(to tag: MeetingTag) -> [MeetingTag] {
    let wanted = Self.folded(tag.name)
    guard !wanted.isEmpty else { return [] }
    func owner(_ tag: MeetingTag) -> String? { if case .project(_, let client) = tag { client } else { nil } }
    return usage.keys.filter { candidate in
      switch (tag, candidate) {
      case (.client, .client), (.project, .project): break
      default: return false
      }
      let name = Self.folded(candidate.name)
      return candidate != tag && !name.isEmpty && (name.contains(wanted) || wanted.contains(name))
    }
    .sorted {
      let (first, second) = (owner($0) == owner(tag), owner($1) == owner(tag))
      return first == second ? ($0.name, owner($0) ?? "") < ($1.name, owner($1) ?? "") : first
    }
  }

  /// 比名字用：不分大小写、空格、全角半角。
  static func folded(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
  }
}

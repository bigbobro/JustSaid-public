import Foundation
import JustSaidCore

/// 列出用过的客户、项目。只看会议信息和待办，不读正文。
enum NamesCommand {
  static func run(in store: MeetingStore, mailbox: MeetingTagMailbox) throws -> ([String], JustSaidCommand.ExitCode) {
    let names = try MeetingTagNames(store: store, todos: TodoStore())
    func line(_ tag: MeetingTag, _ prefix: String) -> String {
      let usage = names.usage[tag] ?? .init()
      return "\(prefix)\(DisplayFormat.oneLine(tag.name))  \(usage.meetings) 场会、\(usage.todos) 条待办"
    }
    func projects(of client: String?) -> [String] {
      names.projects(of: client).map { line(.project($0, client: client), "  项目：") }
    }
    var lines = names.clients.flatMap { [line(.client($0), "客户：")] + projects(of: $0) }
    let ownerless = projects(of: nil)
    if !ownerless.isEmpty { lines += ["没填客户的："] + ownerless }
    if lines.isEmpty { lines.append("还没有用过的客户、项目。") }

    var notes: [String] = []
    if names.todosUnreadable { notes.append("待办读不出，名字和场数只来自会议。") }
    if names.unreadableMeetings > 0 { notes.append("另有 \(names.unreadableMeetings) 场的会议信息读不出，没有算进去。") }
    notes += TagCommand.waitingNotice(mailbox)
    return (notes.isEmpty ? lines : lines + [""] + notes, .done)
  }
}

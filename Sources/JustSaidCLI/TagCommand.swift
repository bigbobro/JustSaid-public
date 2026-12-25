import Foundation
import JustSaidCore

/// 请 App 补一场会的客户、项目。会议文件只有 App 写，这里只在本机放一份请求。
enum TagCommand {
  private static let patience: TimeInterval = 3

  /// 还有请求在等时说一句。列出来的都是现在的值。
  static func waitingNotice(_ mailbox: MeetingTagMailbox) -> [String] {
    let count = mailbox.pending().count
    return count == 0 ? [] : ["还有 \(count) 条补客户、项目的请求在等，下次打开新版 JustSaid 时写入。上面是现在的值。"]
  }

  static func run(
    _ options: Arguments.Tag, in store: MeetingStore, mailbox: MeetingTagMailbox
  ) throws -> ([String], JustSaidCommand.ExitCode) {
    let record: MeetingRecord
    switch GetCommand.find(options.meeting, in: store.meetingListing()) {
    case .success(let found): record = found
    case .failure(let problem): return ([problem.message], problem.code)
    }
    let meeting = "「\(DisplayFormat.oneLine(record.metadata.title))」"
    func refuse(_ reason: String) -> ([String], JustSaidCommand.ExitCode) {
      (["\(meeting)没有递请求。\(reason)"], .notGiven)
    }
    guard store.fileOfAnotherMeeting(at: record.paths) == nil else {
      return refuse("这场会的文件夹里混了另一场会，分不清该写给哪一场。")
    }

    let current = MeetingTags(client: record.metadata.client, project: record.metadata.project).cleaned
    let wanted = options.tags.cleaned
    if wanted == current { return (["\(meeting)本来就是：\(describe(current))。"], .done) }
    guard current.client == nil || current.client == wanted.client, current.project == nil || current.project == wanted.project
    else {
      return refuse("现在是：\(describe(current))。已经填了的要照现在的写上，这里只补空的；要改去 App 里改。")
    }

    var filled: [MeetingTag] = []
    if current.client == nil, let client = wanted.client { filled.append(.client(client)) }
    if current.project == nil, let project = wanted.project { filled.append(.project(project, client: wanted.client)) }
    let names = try MeetingTagNames(store: store, todos: TodoStore())
    let new = Set(filled.filter { names.usage[$0] == nil })
    guard new.isEmpty || options.allowsNew else {
      let unread = names.todosUnreadable ? ["待办读不出，只比了会议里的名字。"] : []
      return (["\(meeting)没有递请求。"] + filled.filter(new.contains).map { unknown($0, in: names) } + unread
        + ["确实要新建，加 --new。"], .notGiven)
    }

    let filling = filled.map { "\(label($0))「\(DisplayFormat.oneLine($0.name))」" + (new.contains($0) ? "（新建）" : "") }
      .joined(separator: "、")
    let submission: MeetingTagMailbox.Submission
    do {
      submission = try mailbox.submitUnlessWaiting(.init(meetingID: record.metadata.id, from: current, to: wanted))
    } catch {
      return refuse(
        "写不进 \(mailbox.requests.path)（\(error.localizedDescription)）。如果是 agent 的沙箱拦的，要让它能写这个文件夹。")
    }
    let name: String, isFirst: Bool
    switch submission {
    case .alreadyWaiting(let earlier):
      let tags = describe(earlier.to.cleaned)
      guard earlier.to.cleaned == wanted else {
        return refuse("这场会已有一份请求在等，要写成：\(tags)。等 JustSaid 写入以后再补。")
      }
      return (["\(meeting)已经记下过，下次打开新版 JustSaid 时写入：\(tags)。"], .done)
    case .submitted(let submitted, let first): (name, isFirst) = (submitted, first)
    }
    // 前面还有没处理的，说明 App 没开或是旧版，不用每场都等。
    guard isFirst, let receipt = receipt(for: name, in: mailbox) else {
      return (["\(meeting)已记下，下次打开新版 JustSaid 时写入。要填：\(filling)。"], .done)
    }
    let now = receipt.current.map { "现在是：\(describe($0.cleaned))。" } ?? ""
    switch receipt.outcome {
    case .written: return (["\(meeting)已写入。填了：\(filling)。\(now)"], .done)
    case .alreadySame: return (["\(meeting)本来就是：\(describe(wanted))。"], .done)
    case .refused: return (["\(meeting)没有写，刚才在别处改过。\(now)"], .notGiven)
    case .missing: return (["\(meeting)没有写，会议已经不在了。"], .notGiven)
    case .duplicated: return (["\(meeting)没有写，同一个编号有两个文件夹。"], .notGiven)
    case .mixed: return (["\(meeting)没有写，文件夹里混了另一场会。"], .notGiven)
    case .failed: return (["\(meeting)没有写，会议信息读不出。"], .notGiven)
    }
  }

  private static func receipt(for name: String, in mailbox: MeetingTagMailbox) -> MeetingTagReceipt? {
    let deadline = Date().addingTimeInterval(patience)
    while Date() < deadline {
      if let receipt = mailbox.receipt(for: name) { return receipt }
      Thread.sleep(forTimeInterval: 0.05)
    }
    return mailbox.receipt(for: name)
  }

  private static func unknown(_ tag: MeetingTag, in names: MeetingTagNames) -> String {
    let similar = names.similar(to: tag).map { "「\(DisplayFormat.oneLine($0.name))」" + owner($0) }
    let place = if case .project(_, let client?) = tag { "客户「\(DisplayFormat.oneLine(client))」下面" } else { "" }
    return "\(place)没用过\(label(tag))「\(DisplayFormat.oneLine(tag.name))」。"
      + (similar.isEmpty ? "也没有相近的。" : "相近的有：\(similar.joined(separator: "、"))。")
  }

  private static func owner(_ tag: MeetingTag) -> String {
    guard case .project(_, let client) = tag else { return "" }
    return client.map { "（客户「\(DisplayFormat.oneLine($0))」）" } ?? "（没填客户）"
  }

  private static func label(_ tag: MeetingTag) -> String { if case .client = tag { "客户" } else { "项目" } }

  private static func describe(_ tags: MeetingTags) -> String {
    func value(_ text: String?) -> String { text.map { "「\(DisplayFormat.oneLine($0))」" } ?? "没填" }
    return "客户\(value(tags.client))，项目\(value(tags.project))"
  }
}

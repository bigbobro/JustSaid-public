import Combine
import JustSaidCore
import SwiftUI
import os

/// 一趟改名写好以后，界面内存里跟着换的东西。撤销时 `from`、`to` 对调；nil 是没填。
struct MeetingTagSwap {
  let tag: MeetingTag
  let from: String?
  let to: String?
  /// 刚写好的会，按 `MeetingLibraryItem.id` 找；目录可能已经换成另一场，还要核对编号。
  let meetings: [String: (id: UUID, value: String?)]
  let todos: Set<UUID>
  /// 没存的草稿里写着旧名也换。撤销合并和去掉时不换：分不清哪份草稿原来写的就是它，或本来就空着。
  let movesDrafts: Bool

  init(_ batch: MeetingTagBatch, after earlier: MeetingTagBatch) {
    tag = batch.tag
    from = batch.from
    to = batch.to
    meetings = Dictionary(
      batch.changedMeetings.dropFirst(earlier.changedMeetings.count).map {
        ($0.directory.standardizedFileURL.path, (id: $0.id, value: batch.value(for: $0.original)))
      }, uniquingKeysWith: { first, _ in first })
    todos = Set(batch.changedTodos.dropFirst(earlier.changedTodos.count).map(\.id))
    movesDrafts = !(batch.isUndoing && (batch.mergesIntoExisting || batch.newName == nil))
  }

  /// 还写着要换掉的那个。
  func matches(client: String?, project: String?) -> Bool {
    MeetingTag.clean(tag.value(client: client, project: project)) == from
      && (tag.isClient || MeetingTag.clean(client) == tag.owner)
  }

  func apply(to items: [MeetingLibraryItem]) -> [MeetingLibraryItem] {
    items.map { item in
      guard let written = meetings[item.id], written.id == item.meetingID else { return item }
      var item = item
      if tag.isClient { item.client = written.value } else { item.project = written.value }
      return item
    }
  }

  @discardableResult
  func apply(client: inout String, project: inout String) -> Bool {
    guard matches(client: client, project: project) else { return false }
    if tag.isClient { client = to ?? "" } else { project = to ?? "" }
    return true
  }
}

extension LibraryFilterSelection {
  /// 正筛着旧名就接着筛新名，去掉的就不再筛它；旧名还有会写着（没改完，或别的客户有同名项目）就两个都留。
  mutating func follow(_ swap: MeetingTagSwap, in items: [MeetingLibraryItem]) {
    func moved(_ selected: Set<String>, used: Set<String>) -> Set<String> {
      let old = selected.filter { MeetingTag.clean($0) == swap.from }
      let new = used.filter { MeetingTag.clean($0) == swap.to }
      guard !old.isEmpty, !new.isEmpty || swap.to == nil else { return selected }
      return selected.union(new).subtracting(old.subtracting(used))
    }
    if swap.tag.isClient {
      clients = moved(clients, used: Set(items.compactMap(\.client)))
    } else {
      projects = moved(projects, used: Set(items.compactMap(\.project)))
    }
  }
}

/// 会议库和名册里给客户、项目改名、合并，名册里还能去掉。会议库视图常被重建，这一次由 `AppCoordinator` 持有：
/// 还剩哪些没改、能不能撤销，切走再回来都还在；退出 App 就没了，剩下的再改一次即可。
@MainActor @Observable
final class MeetingTagRenameSession {
  struct Form: Identifiable {
    let id = UUID()
    let tag: MeetingTag
    let survey: MeetingTagSurvey
  }

  struct Merge: Identifiable {
    let id = UUID()
    let batch: MeetingTagBatch
    let survey: MeetingTagSurvey
  }

  /// 等确认的删除。没有会议和待办用着的也走这里，同样能撤销。
  struct Removal: Identifiable {
    let id = UUID()
    let batch: MeetingTagBatch
    let survey: MeetingTagSurvey
  }

  /// 两条可能是同一个：先选留下哪个名字。
  struct Pairing: Identifiable {
    let id = UUID()
    let first: MeetingTag
    let second: MeetingTag
    let survey: MeetingTagSurvey
  }

  var form: Form?
  var merge: Merge?
  var pairing: Pairing?
  var spellingMerge: Pairing?
  var removal: Removal?
  /// 正在扫描或正在写。同时只做一件。
  private(set) var isBusy = false
  private(set) var isWriting = false
  /// 最近一次改到哪里。留到撤销完、下一次改名、用户关掉，或退出 App。
  private(set) var batch: MeetingTagBatch?
  /// 没能开始的原因。
  private(set) var refusal: String?
  /// 会议库和首页当下挂着的列表跟着换。
  @ObservationIgnored let swaps = PassthroughSubject<MeetingTagSwap, Never>()
  @ObservationIgnored var onSwap: (MeetingTagSwap) -> Void = { _ in }
  /// 一趟写完，名册那一半也写完，不管改没改全。
  @ObservationIgnored var onSettled: (MeetingTagBatch) async -> Void = { _ in }
  /// 改名框收起以后再出合并确认：两个框不能叠着弹。
  @ObservationIgnored private var mergeAfterForm: Merge?
  /// 全部改回以后没有要做的了，那条提示过几秒自己收。
  @ObservationIgnored private var autoDismiss: Task<Void, Never>?
  @ObservationIgnored private let store: MeetingStore
  @ObservationIgnored private let todoPage: TodoPageModel
  /// 名册在哪。改名、合并、去掉时它也跟着变。
  @ObservationIgnored var dictionary: DictionaryStore?
  @ObservationIgnored var roster: () -> RosterStore? = { nil }
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "library-actions")

  init(store: MeetingStore, todoPage: TodoPageModel) {
    self.store = store
    self.todoPage = todoPage
  }

  private var renamer: MeetingTagRenamer { MeetingTagRenamer(store: store, todos: todoPage.store, roster: roster(), dictionary: dictionary) }

  func beginRename(_ tag: MeetingTag) {
    survey { self.form = Form(tag: tag, survey: $0) }
  }

  func beginMerge(_ tag: MeetingTag, into name: String) {
    survey { self.present(Merge(batch: $0.batch(renaming: tag, to: name), survey: $0)) }
  }

  func beginPairing(_ first: MeetingTag, with second: MeetingTag) {
    survey {
      let pair = Pairing(first: first, second: second, survey: $0)
      if $0.batch(renaming: second, to: first.name).additionalNames.isEmpty { self.pairing = pair }
      else { self.spellingMerge = pair }
    }
  }

  func beginRemoval(_ tag: MeetingTag) {
    survey { self.removal = Removal(batch: $0.batch(removing: tag), survey: $0) }
  }

  func submit(_ name: String, for form: Form) {
    guard let name = Self.acceptable(name, for: form.tag) else { return }
    let batch = form.survey.batch(renaming: form.tag, to: name)
    self.form = nil
    if batch.mergesIntoExisting {
      mergeAfterForm = Merge(batch: batch, survey: form.survey)
    } else {
      write(batch)
    }
  }

  func formDismissed() {
    if let mergeAfterForm { present(mergeAfterForm) }
    mergeAfterForm = nil
  }

  private func present(_ request: Merge) {
    if !request.batch.additionalNames.isEmpty, let name = request.batch.newName {
      let source = request.batch.tag
      spellingMerge = Pairing(first: source.renamed(to: name), second: source, survey: request.survey)
    } else {
      merge = request
    }
  }

  func confirm(_ merge: Merge) { write(merge.batch) }
  func confirm(_ removal: Removal) { write(removal.batch) }
  func confirm(_ pairing: Pairing, keeping kept: MeetingTag, sendMerged: Bool? = nil) {
    var batch = pairing.survey.batch(renaming: kept == pairing.first ? pairing.second : pairing.first, to: kept.name)
    batch.sendMerged = sendMerged
    write(batch)
  }

  func resume() {
    if let batch, !batch.isFinished { write(batch) }
  }

  func undo() {
    guard !isBusy, var batch, batch.canUndo else { return }
    let unfinished = batch.isFinished ? nil : batch
    batch.beginUndo()
    write(batch, undoingPartial: unfinished)
  }

  func dismiss() {
    if !isWriting { batch = nil }
  }

  func dismissRefusal() { refusal = nil }

  /// 去掉首尾空白以后能用的新名字；空的、没变的、和「未标注」撞了的都不行。
  static func acceptable(_ name: String, for tag: MeetingTag) -> String? {
    guard let name = MeetingTag.clean(name), name != tag.name, name != MeetingTagRenameText.untagged else { return nil }
    return name
  }

  private func survey(_ then: @escaping (MeetingTagSurvey) -> Void) {
    guard !isBusy else { return }
    isBusy = true
    refusal = nil
    let renamer = renamer
    Task {
      let result = await Task.detached(priority: .userInitiated) { Result { try renamer.survey() } }.value
      isBusy = false
      switch result {
      case .success(let survey): then(survey)
      case .failure(let error as MeetingTagRenameError): refusal = error.errorDescription
      case .failure: refusal = TodoText.readFailureBanner
      }
    }
  }

  private func write(_ requested: MeetingTagBatch, undoingPartial: MeetingTagBatch? = nil) {
    guard !isBusy else { return }
    autoDismiss?.cancel()
    (isBusy, isWriting, refusal, batch) = (true, true, nil, requested)
    let renamer = renamer
    Task {
      var batch = await Task.detached(priority: .userInitiated) {
        var batch = requested
        renamer.writeMeetings(&batch)
        return batch
      }.value
      // 断盘且一项都没改回时，保留原清单，接上盘后仍能选「接着改」或「撤销」。
      if batch.storageUnavailable, batch.changedMeetings.isEmpty, var original = undoingPartial {
        original.failure = batch.failure
        (self.batch, isBusy, isWriting) = (original, false, false)
        return await onSettled(original)
      }
      if !batch.storageUnavailable, !batch.pendingTodos.isEmpty {
        do { try todoPage.replaceTags(&batch) } catch { batch.failure = batch.failure ?? error }
      }
      // 列表、筛选、待办、草稿和提示在同一刻换，中间不闪空。
      let swap = MeetingTagSwap(batch, after: requested)
      if !(swap.meetings.isEmpty && swap.todos.isEmpty) {
        todoPage.follow(swap)
        onSwap(swap)
        swaps.send(swap)
      }
      if batch.pendingRoster {
        batch = await Task.detached(priority: .userInitiated) { [batch] in
          var batch = batch
          renamer.writeRoster(&batch)
          return batch
        }.value
      }
      (self.batch, isBusy, isWriting) = (batch, false, false)
      if batch.isUndoing, batch.isFinished, batch.skippedMeetings + batch.skippedTodos == 0 {
        autoDismiss = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(Tokens.V1.Motion.receipt)) } catch { return }
          self?.dismiss()
        }
      }
      Self.logger.info(
        "改归类 undo=\(batch.isUndoing) 会议=\(batch.changedMeetings.count) 待办=\(batch.changedTodos.count) 剩会议=\(batch.pendingMeetings.count) 剩待办=\(batch.pendingTodos.count) 剩名册=\(batch.pendingRoster)"
      )
      await onSettled(batch)
    }
  }
}

// MARK: - 文字

enum MeetingTagRenameText {
  static let untagged = "未标注"
  static let untaggedClient = "未标注客户"
  static func writing(_ batch: MeetingTagBatch) -> String {
    batch.isUndoing ? "正在改回…" : batch.newName == nil ? "正在删除…" : batch.mergesIntoExisting ? "正在合并…" : "正在改名…"
  }

  static let reserved = "「未标注」表示没有填，不能当名字用。"

  static func owner(_ tag: MeetingTag) -> String {
    if case .project(_, let client?) = tag { client } else { untaggedClient }
  }

  static func formTitle(_ tag: MeetingTag) -> String {
    switch tag {
    case .client(let name): "给客户「\(name)」改名"
    case .project(let name, let client?): "给「\(client)」的项目「\(name)」改名"
    case .project(let name, nil): "给未标注客户的项目「\(name)」改名"
    }
  }

  static func formNote(_ form: MeetingTagRenameSession.Form) -> String {
    lines(
      form.survey.isInUse(form.tag) ? "会改 \(usage(form.survey.usage(of: form.tag)))。已写好的纪要不变。" : "没有会议和待办用它。",
      unreadable(form.survey))
  }

  static func mergeTitle(_ batch: MeetingTagBatch) -> String {
    let target = batch.newName ?? ""
    return switch batch.tag {
    case .client(let name): "把客户「\(name)」合并到「\(target)」？"
    case .project(let name, let client?): "把「\(client)」的项目「\(name)」合并到「\(target)」？"
    case .project(let name, nil): "把未标注客户的项目「\(name)」合并到「\(target)」？"
    }
  }

  static func mergeNote(_ merge: MeetingTagRenameSession.Merge) -> String {
    let batch = merge.batch, newName = batch.newName ?? ""
    guard merge.survey.isInUse(batch.tag) else { return "没有会议和待办用「\(batch.tag.name)」，它会成为「\(newName)」的叫法。合并后，列表上方的提示还在时可以撤销。" }
    let target = merge.survey.usage(of: batch.tag.renamed(to: newName))
    let onlyInTrash = target.meetings == 0 && target.todos > 0 && target.todos == target.trashedTodos
    return lines(
      "会把「\(batch.tag.name)」的 \(usage(merge.survey.usage(of: batch.tag)))改成「\(newName)」。" + (merge.survey.hasRoster ? "「\(batch.tag.name)」会成为它的叫法。" : ""),
      pastMinutes(batch, merge.survey), unreadable(merge.survey),
      onlyInTrash ? "「\(newName)」现在只用在回收箱的待办里。" : nil,
      "已写好的纪要不变。", "合并后，列表上方的提示还在时可以撤销。")
  }

  static func removalTitle(_ tag: MeetingTag) -> String {
    "从名册删除\(tag.isClient ? "客户" : "项目")「\(tag.name)」？"
  }

  static func pairingTitle(_ pairing: MeetingTagRenameSession.Pairing) -> String {
    "把「\(pairing.first.name)」和「\(pairing.second.name)」合成一条？"
  }

  static func pairingNote(_ pairing: MeetingTagRenameSession.Pairing, includeActions: Bool = true) -> String {
    let (survey, tags) = (pairing.survey, [pairing.first, pairing.second])
    let used = tags.map { survey.isInUse($0) ? "「\($0.name)」用在 \(usage(survey.usage(of: $0)))" : "「\($0.name)」还没用过" }
    return lines(
      includeActions ? "选留下哪个名字，另一个会成为它的叫法。" : nil, used.joined(separator: "，") + "。",
      pastMinutes(survey.batch(renaming: pairing.first, to: pairing.second.name), survey), unreadable(survey), "已写好的纪要不变。",
      includeActions ? "合成后，列表上方的提示还在时可以撤销。" : nil)
  }

  /// `canMerge`：有别的可以合过去，没有时不提合并。`projects`、`people` 是写着属于它的。
  static func removalNote(_ removal: MeetingTagRenameSession.Removal, projects: Int, people: Int, canMerge: Bool) -> String {
    let tag = removal.batch.tag, used = removal.survey.usage(of: tag)
    let owned = [projects > 0 ? "\(projects) 个项目" : nil, people > 0 ? "\(people) 个人" : nil].compactMap { $0 }
    let kept = owned.isEmpty ? "" : "它的 \(owned.joined(separator: "和 "))留下，不再属于任何客户。"
    let undo = "删除后，列表上方的提示还在时可以撤销。"
    guard isUsed(removal) else {
      return lines(
        used.todos > 0 ? "只有\(trashOnly(used.trashedTodos))写着它，会一起去掉。" : "没有会议和待办用它。", kept.isEmpty ? nil : kept, undo)
    }
    let places = used.todos == 0 ? "这些会" : used.meetings == 0 ? "这些待办" : "这些会和待办"
    return lines(
      "还有 \(usage(used))写着它。可以\(canMerge ? "合并到别的\(tag.isClient ? "客户" : "项目")，或者" : "")从\(places)上去掉。",
      unreadable(removal.survey), "会议、待办和已写好的纪要都在。" + kept, undo)
  }

  static func trashOnly(_ count: Int) -> String { "回收箱里的 \(count) 条待办" }

  /// 没有会议和待办在用就只有删除这一步。
  static func isUsed(_ removal: MeetingTagRenameSession.Removal) -> Bool {
    let usage = removal.survey.usage(of: removal.batch.tag)
    return usage.meetings > 0 || usage.todos > usage.trashedTodos
  }

  static func result(_ batch: MeetingTagBatch) -> String {
    let (old, new) = ("「\(batch.tag.name)」", batch.newName.map { "「\($0)」" })
    let done = count(meetings: batch.changedMeetings.count, todos: batch.changedTodos.count)
    guard batch.isFinished else {
      return (batch.isUndoing ? "还没全改回\(old)。" : new.map { "\(old)还没全改成\($0)。" } ?? "\(old)还没全去掉。")
        + partial(batch, done: done)
    }
    guard batch.isUndoing else {
      guard let new else { return "已删除\(old)" + (done.map { "，从 \($0)上去掉了" } ?? "") }
      if done == nil, batch.touchedRoster { return "已把\(old)\(batch.mergesIntoExisting ? "合并到" : "改名为")\(new)" }
      return "已把\(old)\(batch.mergesIntoExisting ? "合并到" : "改名为")\(new)：\(done ?? "0 场会")"
    }
    guard let skipped = count(meetings: batch.skippedMeetings, todos: batch.skippedTodos) else { return "已改回\(old)" }
    let kept = "\(skipped)后来又改过，没有动"
    return done.map { "已改回\(old)：\($0)。\(kept)" } ?? kept
  }

  private static func partial(_ batch: MeetingTagBatch, done: String?) -> String {
    let verb = batch.isUndoing ? "改回" : "改成"
    let reason =
      batch.failure.map {
        "：" + trimmedFailureReason($0 is RosterStore.Failure
          ? RosterPageModel.reason($0) : FailureReason.text(of: $0, what: "改归类", other: "无法写入会议信息"))
      } ?? ""
    guard let left = count(meetings: batch.pendingMeetings.count, todos: batch.pendingTodos.count) else {
      return (done == nil ? "" : "会议和待办都\(batch.isUndoing ? "改回" : "改")了，") + "名册没存上\(reason)"
    }
    guard !batch.pendingMeetings.isEmpty else {
      return (batch.changedMeetings.isEmpty ? "" : "会议都\(batch.isUndoing ? "改回" : "改")了，") + "\(left)没\(verb)\(reason)"
    }
    return "\(batch.isUndoing ? "改回" : "改")了 \(done ?? "0 场会")，还剩 \(left)没\(verb)\(reason)"
  }

  private static func usage(_ usage: MeetingTagSurvey.Usage) -> String {
    (count(meetings: usage.meetings, todos: usage.todos) ?? "0 场会")
      + (usage.trashedTodos > 0 ? "（其中 \(usage.trashedTodos) 条在回收箱）" : "")
  }

  private static func count(meetings: Int, todos: Int) -> String? {
    let parts = [meetings > 0 ? "\(meetings) 场会" : nil, todos > 0 ? "\(todos) 条待办" : nil].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: "、")
  }

  /// 问答只带客户和项目都相同的往期纪要（`MeetingQAContextBuilder.pastMeetings`）：
  /// 合并客户只有同名项目会多带；合并项目，两边都有会时就会；没填客户的一直不带。
  private static func pastMinutes(_ batch: MeetingTagBatch, _ survey: MeetingTagSurvey) -> String? {
    guard let newName = batch.newName else { return nil }
    switch batch.tag {
    case .client(let name):
      let shared = survey.sharedProjects(name, newName)
      guard !shared.isEmpty else { return nil }
      let names = shared.prefix(3).map { "「\($0)」" }.joined() + (shared.count > 3 ? "等 \(shared.count) 个" : "")
      return "两边都有项目\(names)，会\(shared.count > 1 ? "各" : "")合成一个，以后提问可能带上两边的往期纪要。"
    case .project(_, let client):
      let both = [batch.tag, batch.tag.renamed(to: newName)].allSatisfy { survey.usage(of: $0).meetings > 0 }
      return client != nil && both ? "以后提问可能带上两边的往期纪要。" : nil
    }
  }

  private static func unreadable(_ survey: MeetingTagSurvey) -> String? {
    survey.unreadableMeetings > 0 ? "另有 \(survey.unreadableMeetings) 场的会议信息读不出，不会改。" : nil
  }

  private static func lines(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: "\n") }
}

// MARK: - 界面

/// 左栏客户、项目行的右键菜单。左栏把不同客户的同名项目合成一行，先选是哪个客户的。
struct MeetingTagRowMenu: View {
  let session: MeetingTagRenameSession
  let tags: [MeetingTag]
  let targets: (MeetingTag) -> [String]

  var body: some View {
    Group {
      if tags.count == 1, let tag = tags.first {
        Button("改名…") { session.beginRename(tag) }
        mergeMenu("合并到", tag)
      } else {
        Menu("改名") {
          ForEach(tags, id: \.self) { tag in
            Button(MeetingTagRenameText.owner(tag) + "…") { session.beginRename(tag) }
          }
        }
        Menu("合并到") {
          ForEach(tags, id: \.self) { mergeMenu(MeetingTagRenameText.owner($0), $0) }
        }
        .disabled(tags.allSatisfy { targets($0).isEmpty })
      }
    }
    .disabled(session.isBusy)
  }

  private func mergeMenu(_ title: String, _ tag: MeetingTag) -> some View {
    let names = targets(tag)
    return Menu(title) {
      ForEach(names, id: \.self) { name in
        Button(name) { session.beginMerge(tag, into: name) }
      }
    }
    .disabled(names.isEmpty)
  }
}

/// 改名框。照「弹窗和表单的排法」；改成已有的名字时，收起后再由系统确认框问要不要合并。
struct MeetingTagRenameForm: View {
  let form: MeetingTagRenameSession.Form
  let session: MeetingTagRenameSession
  @State private var name: String

  init(form: MeetingTagRenameSession.Form, session: MeetingTagRenameSession) {
    self.form = form
    self.session = session
    _name = State(initialValue: form.tag.name)
  }

  var body: some View {
    let isReserved = MeetingTag.clean(name) == MeetingTagRenameText.untagged
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text(MeetingTagRenameText.formTitle(form.tag))
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        V1TextField(placeholder: "新名字", text: $name, focusRequested: true, identifier: "library.tag-rename.name")
        Text(isReserved ? MeetingTagRenameText.reserved : MeetingTagRenameText.formNote(form))
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(isReserved ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier(
            "library.tag-rename.note", probeLabel: MeetingTagRenameText.formNote(form))
      }
      HStack(spacing: Tokens.V1.Space.xs) {
        Spacer()
        Button("取消") { session.form = nil }
          .buttonStyle(.v1Outline)
          .keyboardShortcut(.cancelAction)
        Button("改名") { session.submit(name, for: form) }
          .buttonStyle(.v1Primary)
          .keyboardShortcut(.defaultAction)
          .disabled(MeetingTagRenameSession.acceptable(name, for: form.tag) == nil)
          .runtimeAccessibilityIdentifier("library.tag-rename.confirm")
      }
    }
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .background(Tokens.V1.Color.raised)
  }
}

struct MeetingTagRenameDialogs: ViewModifier {
  @Bindable var session: MeetingTagRenameSession

  func body(content: Content) -> some View {
    content
      .sheet(item: $session.form, onDismiss: session.formDismissed) {
        MeetingTagRenameForm(form: $0, session: session)
      }
      .sheet(item: $session.spellingMerge) { pair in
        let batch = pair.survey.batch(renaming: pair.second, to: pair.first.name)
        RosterMergeSheet(
          first: pair.first.name, second: pair.second.name, additionalNames: batch.additionalNames,
          summary: { _ in MeetingTagRenameText.pairingNote(pair, includeActions: false) },
          cancel: { session.spellingMerge = nil },
          merge: { first, off in
            session.spellingMerge = nil
            session.confirm(pair, keeping: first ? pair.first : pair.second, sendMerged: !off)
          }
        ) { EmptyView() }
      }
      .confirmationDialog(
        session.merge.map { MeetingTagRenameText.mergeTitle($0.batch) } ?? "",
        isPresented: Binding(get: { session.merge != nil }, set: { if !$0 { session.merge = nil } }),
        titleVisibility: .visible, presenting: session.merge
      ) { merge in
        Button("合并") { session.confirm(merge) }
          .keyboardShortcut(.defaultAction)
        Button("取消", role: .cancel) {}
      } message: { merge in
        Text(MeetingTagRenameText.mergeNote(merge))
      }
  }
}

/// 名册里删除客户、项目的确认。默认是「取消」：回车不会删东西。
struct MeetingTagRemovalDialog: ViewModifier {
  @Bindable var session: MeetingTagRenameSession
  /// 写着属于它的项目和人各有几个。
  let owned: (MeetingTag) -> (projects: Int, people: Int)
  /// 有没有别的可以合过去。
  let canMerge: (MeetingTag) -> Bool
  let onMerge: (MeetingTag) -> Void

  private var isPresented: Binding<Bool> {
    Binding(get: { session.removal != nil }, set: { if !$0 { session.removal = nil } })
  }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        session.removal.map { MeetingTagRenameText.removalTitle($0.batch.tag) } ?? "", isPresented: isPresented,
        titleVisibility: .visible, presenting: session.removal
      ) { removal in
        let tag = removal.batch.tag
        if MeetingTagRenameText.isUsed(removal) {
          if canMerge(tag) { Button("合并到别的\(tag.isClient ? "客户" : "项目")…") { onMerge(tag) } }
          Button("从会议和待办上去掉，并删除", role: .destructive) { session.confirm(removal) }
        } else {
          Button("删除", role: .destructive) { session.confirm(removal) }
        }
        Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
      } message: { removal in
        let tag = removal.batch.tag, owned = owned(tag)
        Text(MeetingTagRenameText.removalNote(removal, projects: owned.projects, people: owned.people, canMerge: canMerge(tag)))
      }
      .escapeDismissesDialog(isPresented)
  }
}

/// 名册里「合成一条」：两个名字各一颗按钮，点哪个留哪个。
struct MeetingTagPairingDialog: ViewModifier {
  @Bindable var session: MeetingTagRenameSession

  private var isPresented: Binding<Bool> {
    Binding(get: { session.pairing != nil }, set: { if !$0 { session.pairing = nil } })
  }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        session.pairing.map(MeetingTagRenameText.pairingTitle) ?? "", isPresented: isPresented, titleVisibility: .visible,
        presenting: session.pairing
      ) { pairing in
        ForEach([pairing.first, pairing.second], id: \.self) { tag in
          Button("留「\(tag.name)」") { session.confirm(pairing, keeping: tag) }
        }
        // 两个名字没有默认的，回车是取消。
        Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
      } message: { Text(MeetingTagRenameText.pairingNote($0)) }
      .escapeDismissesDialog(isPresented)
  }
}

/// 列表上方的结果。不按回执的 5 秒收起：合并动得多，常要翻几场才看得出合错了。全部改回以后才自己收。
struct MeetingTagRenameNotice: View {
  let session: MeetingTagRenameSession

  var body: some View {
    if let refusal = session.refusal {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle.fill", text: refusal, onClose: session.dismissRefusal
      ) { EmptyView() }
      .runtimeAccessibilityIdentifier("library.tag-rename.refusal", probeLabel: refusal)
    }
    if let batch = session.batch {
      if session.isWriting {
        HintBanner(
          systemImage: "arrow.triangle.2.circlepath",
          text: MeetingTagRenameText.writing(batch)
        ) { EmptyView() }
        .runtimeAccessibilityIdentifier("library.tag-rename.writing")
      } else {
        result(batch)
      }
    }
  }

  private func result(_ batch: MeetingTagBatch) -> some View {
    let text = MeetingTagRenameText.result(batch)
    return NoticeShell(
      level: batch.isFinished ? .info : .warn,
      systemImage: batch.isFinished ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
      text: text, onClose: session.dismiss
    ) {
      if !batch.isFinished {
        Button(batch.isUndoing ? "接着撤销" : "接着改", action: session.resume)
          .buttonStyle(.v1Outline)
          .disabled(session.isBusy)
          .runtimeAccessibilityIdentifier("library.tag-rename.resume")
        if batch.canUndo { undoButton.buttonStyle(.v1Quiet) }
      } else if batch.canUndo {
        undoButton.buttonStyle(.v1Outline)
      }
    }
    .runtimeAccessibilityIdentifier("library.tag-rename.result", probeLabel: text)
  }

  private var undoButton: some View {
    Button("撤销", action: session.undo)
      .disabled(session.isBusy)
      .runtimeAccessibilityIdentifier("library.tag-rename.undo")
  }
}

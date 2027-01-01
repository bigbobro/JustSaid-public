import Foundation
import JustSaidCore

/// 补充记录区（步骤 5）的界面侧控制器：把真实的 `NotesWriter` 落盘与“标记重点”交互
/// 状态机接到一起。会议生命周期（何时创建/切换 writer、何时清空列表）由 `MainWorkspaceView`
/// 通过 `attachWriter(directory:)` 驱动，控制器本身不直接依赖 `RecordingSession`。
/// 生产路径只有一份，由 `AppCoordinator.notesController` 持有：关主窗再打开拿到的是同一个控制器，
/// 列表、在途标记和同一个 writer 都还在（repo-review-2026-12 票 02）。
///
/// 类型名、`note` 字段、`notes.md` 文件名与导出 schema **一律不改**（08-10 明写的
/// Out of Scope）：改的只有面向用户的说法。
@MainActor
final class NotesController: ObservableObject {
  struct NoteItem: Identifiable, Equatable {
    enum Kind: Equatable {
      case normal
      case markPending
      case markFailed
    }

    let id: UUID
    var elapsed: TimeInterval
    var text: String
    var kind: Kind
    var suffixTag: String?
    var image: NoteImage?

    init(
      id: UUID = UUID(),
      elapsed: TimeInterval,
      text: String,
      kind: Kind,
      suffixTag: String? = nil
    ) {
      self.id = id
      self.elapsed = elapsed
      self.text = text
      self.kind = kind
      self.suffixTag = suffixTag
    }
  }

  /// 右栏能不能接收新记录（票 02「补充记录归属规则表」的「右栏的状态」）。
  enum Availability: Equatable {
    /// 空：没有会议、散会完成、废弃、开会失败、停止失败。
    case none
    /// 准备中：相位 starting，目录和 writer 可能还没有。
    case preparing
    /// 可接收：可写；读失败（writer 为 nil，横幅常驻、行只在内存）也算。
    case accepting
    /// 收尾只读：已确认结束，等这一场已接收的写入结束。
    case closing
  }

  /// Shaobo 2026-12-13 定（票 02 规则表）：收尾只读期间保留本场列表、只读，界面切走后再清。改成 false 即确认结束就清空列表，
  /// 其余（拒绝新输入、按目录等完、不误清下一场）不变。
  static let keepsListWhileClosing = true

  @Published private(set) var imageDraft: NoteImage.Snapshot?
  @Published private(set) var savingImage = false
  @Published private(set) var imageWarning: String?
  /// 同一会议可以有多个副本。目录仍存在时固定路径，删除后不能重新解析它。
  struct ImageOwner: Hashable {
    let id: UUID
    let path: String

    init(_ id: UUID, directory: URL) {
      self.id = id
      // 会议库给出物理路径。只规范化父目录，末段暂缺时仍要得到与提交时一致的键。
      path = directory.deletingLastPathComponent().standardizedFileURL
        .appendingPathComponent(directory.lastPathComponent, isDirectory: true).path
    }
  }

  private var attachedImageOwner: ImageOwner?
  /// 只保留按过保存而没写成的草稿，按副本隔离。未发送的草稿不出现在会后。
  @Published private(set) var failedImages: [ImageOwner: NoteImage.Snapshot] = [:]
  @Published private(set) var retryingImages: Set<ImageOwner> = []

  // 目录暂时不可用也要保留失败内容。明确删除或废弃时撤销登记，换场后迟到的失败不能复活。
  private var submittingImages: [ImageOwner: UUID] = [:]

  var imagePaths: MeetingPaths? { attachedDirectory.map { MeetingPaths(directory: $0) } }
  @Published private(set) var items: [NoteItem] = []
  @Published private(set) var persistenceWarning: String?
  @Published private(set) var availability: Availability = .none

  /// 一场会的身份（票 02「一场会的身份」）。生产路径用建会时 record 的 id；目录路径会被同日同名的下一场复用，
  /// 不能当身份。只有检查程序的旧用法不给 id，这时按目录认。
  enum Owner: Hashable {
    case meeting(UUID)
    case unbound(URL)

    init(meetingID: UUID?, directory: URL) {
      if let meetingID {
        self = .meeting(meetingID)
      } else {
        self = .unbound(directory.standardizedFileURL)
      }
    }
  }

  /// 三个入口（输入、标记、存为补充记录）只在可接收时生效。
  var canAcceptNotes: Bool { availability == .accepting }
  /// 右栏当前所属的那一场（可接收或收尾只读时），溯源弹层据此认它打开时的那一场。
  var owner: Owner? {
    availability == .accepting || availability == .closing ? attachedOwner : nil
  }

  /// 生产路径由会中总结引擎注入“标记”提炼；Preview 未注入时按诚实的失败态收尾。
  var markDistillationHandler:
    (@MainActor @Sendable (UUID, TimeInterval, TimeInterval) async throws -> String)?

  /// 两台电脑的冲突副本怎么合。只有 App 入口带上，验证程序不碰真实文件。
  var conflicts: SyncConflictCopies?
  let deletion = NoteDeletion()
  weak var liveSavedNotes: SavedNotes?
  private var writer: NotesWriter?
  /// 当前挂着的那一场和它的目录；同一身份再挂一次是空操作，见 `attachWriter(directory:meetingID:)`。
  private var attachedOwner: Owner?
  private var attachedDirectory: URL?
  /// 各代次挂的那一场。换代以后，按身份等写完（`flushPendingWrites(for:)`）要认得旧代次里仍在写的那一场。
  private var generationOwners: [UInt64: Owner] = [:]
  /// 已确认结束或废弃的会议。重开主窗时先认它们，再看相位（规则表切换规则 4）。
  private enum Conclusion {
    case closing
    case done
    case discarded
  }
  private var conclusions: [Owner: Conclusion] = [:]
  /// 会议时钟:墙钟时刻 → 会议时刻(`RecordingSession.meetingElapsed(at:)`,扣掉睡眠暂停)。
  /// nil = 还没绑定录音,时刻记 0。
  private var meetingClock: ((Date) -> TimeInterval)?
  private var markTokens: [UUID: NotesMarkToken] = [:]
  private var meetingGeneration: UInt64 = 0
  /// 只发仍有任务的会议身份。换场后旧代次仍在计数，不能从当前右栏推断。
  var pendingMeetingsChanged: ((Set<UUID>) -> Void)?
  private var pendingWorkCounts: [UInt64: Int] = [:] {
    didSet {
      guard pendingWorkCounts.keys != oldValue.keys else { return }
      pendingMeetingsChanged?(Set(pendingWorkCounts.keys.compactMap { generation in
        guard case .meeting(let id) = generationOwners[generation] else { return nil }
        return id
      }))
    }
  }
  private var pendingWorkWaiters: [UInt64: [CheckedContinuation<Void, Never>]] = [:]
  /// 所有实例、所有会议代次的待写总数，含没有会中代次的会后截图重试。
  private(set) static var pendingWriteTotal = 0

  private static func reason(_ error: Error) -> String {
    FailureReason.text(of: error, what: "写补充记录", unreadable: "无法读取会议文件", other: "无法写入会议文件")
  }

  /// 「没存上：」后面那句。
  static func savingReason(_ error: Error) -> String {
    if case .mixedMeetings? = error as? MeetingStoreError { return "这场会的文件夹里混进了另一场会" }
    return reason(error)
  }

  func bindMeetingClock(_ clock: @escaping (Date) -> TimeInterval) {
    meetingClock = clock
  }

  /// 会议目录变化时（开始新录音 / 结束）重新指向对应的 notes.md，并清空上一场会议的列表。
  /// 同一场（同一身份）再挂一次（主窗重开时 onAppear 会再调）什么都不做：另建一个 writer 会让两份
  /// 内存行各自整文件覆写 notes.md，在途标记的提炼结果盖掉重开后新记的行，或被改回占位行。
  /// 路径相同、身份不同（废弃后同日同名的下一场）必须换场。
  func attachWriter(directory: URL?, meetingID: UUID? = nil) {
    let incoming = directory.map { Owner(meetingID: meetingID, directory: $0) }
    if let incoming, incoming == attachedOwner {
      return
    }
    deletion.dismiss()
    imageDraft = nil
    savingImage = false
    imageWarning = nil
    attachedOwner = incoming
    attachedDirectory = directory
    attachedImageOwner = directory.flatMap { dir in meetingID.map { ImageOwner($0, directory: dir) } }
    meetingGeneration &+= 1
    generationOwners = generationOwners.filter { pendingWorkCounts[$0.key] != nil }
    if let incoming {
      generationOwners[meetingGeneration] = incoming
      // 结论只管它那一场：换到另一场时回收，只留还在收尾等写完的。
      conclusions = conclusions.filter { $0.value == .closing }
    }
    items = []
    persistenceWarning = nil
    markTokens = [:]
    availability = directory == nil ? .none : .accepting
    guard let directory else {
      writer = nil
      return
    }
    do {
      writer = try NotesWriter(fileURL: MeetingPaths(directory: directory).notes, meetingID: meetingID)
      imageDraft = attachedImageOwner.flatMap { failedImages[$0] }
    } catch let error as NotesIdentityError {
      // 身份核对不成：拒绝接收，不是票 01 的例外（票 01 只管身份已确认、notes.md 读不出来）。
      writer = nil
      availability = .none
      persistenceWarning = "补充记录暂时无法写入磁盘：\(Self.reason(error))"
    } catch {
      writer = nil
      persistenceWarning = "补充记录暂时无法写入磁盘：\(Self.reason(error))"
    }
  }

  /// 主窗按录制相位和当前这一场定右栏状态，`onAppear`、相位监听、目录监听都只调这一个（规则表切换规则 1、4）：
  /// 先认已确认废弃、已确认结束的那一场（按身份），再看相位；starting 是准备中，recording 挂当前这一场
  /// （同一身份是空操作），其余都是空。
  func sync(phase: RecordingSessionPhase, directory: URL?, meetingID: UUID? = nil) {
    let incoming = directory.map { Owner(meetingID: meetingID, directory: $0) }
    if let incoming, let conclusion = conclusions[incoming] {
      switch conclusion {
      case .closing where availability == .closing && attachedOwner == incoming:
        return
      case .closing, .done, .discarded:
        if availability != .none || attachedOwner != nil { attachWriter(directory: nil) }
        return
      }
    }
    switch phase {
    case .starting:
      guard availability != .preparing else { return }
      attachWriter(directory: nil)
      availability = .preparing
    case .recording where directory != nil:
      attachWriter(directory: directory, meetingID: meetingID)
    default:
      if availability != .none || attachedOwner != nil { attachWriter(directory: nil) }
    }
  }

  /// 用户确认结束这一刻（在相位变化之前）：右栏转为收尾只读，拒绝新输入，在途写入照常写这一场。
  func beginClosing(directory: URL?, meetingID: UUID? = nil) {
    guard let directory else { return }
    let closing = Owner(meetingID: meetingID, directory: directory)
    conclusions[closing] = .closing
    guard availability == .accepting, attachedOwner == closing else { return }
    deletion.dismiss()
    availability = .closing
    if !Self.keepsListWhileClosing {
      items = []
    }
  }

  /// 按这一场的身份等它已接收的写入全部结束，然后只有右栏仍是这一场时才清空（换到下一场的不动）。
  func finishClosing(directory: URL, meetingID: UUID? = nil) async {
    let closing = Owner(meetingID: meetingID, directory: directory)
    await flushPendingWrites(for: closing)
    concludeClosing(closing)
  }

  /// 停止失败：不等写完，这一场直接到空（右栏仍是这一场时）。
  func concludeClosing(directory: URL?, meetingID: UUID? = nil) {
    guard let directory else { return }
    concludeClosing(Owner(meetingID: meetingID, directory: directory))
  }

  private func concludeClosing(_ closing: Owner) {
    conclusions[closing] = .done
    if availability == .closing, attachedOwner == closing {
      attachWriter(directory: nil)
    }
  }

  /// 用户确认废弃这一刻：右栏到空，不经过收尾只读。这一场晚到的写入靠写入者写前核对身份：
  /// 目录还在时写进它自己的目录（随后删），已删或已被同路径的下一场复用时不写（票 02「一场会的身份」）。
  func confirmDiscard(directory: URL?, meetingID: UUID? = nil) {
    guard let directory else { return }
    let discarded = Owner(meetingID: meetingID, directory: directory)
    conclusions[discarded] = .discarded
    if let meetingID { forgetFailedImage(ImageOwner(meetingID, directory: directory)) }
    if attachedOwner == discarded {
      attachWriter(directory: nil)
    }
  }

  /// 入口接收之前先核对这一场的身份：已经核实不了就拒绝（不加行、不发回执、不请求提炼），给现有告警。
  /// 不看 writer 在不在：读失败（票 01 例外，writer 为 nil、只进内存）也要身份仍然成立才收（第九轮第 3 条）。
  private func entryIdentityHolds() -> Bool {
    guard case .meeting(let expected)? = attachedOwner, let directory = attachedDirectory
    else { return true }
    do {
      try MeetingIdentity.verify(directory: directory, expected: expected)
      return true
    } catch {
      persistenceWarning = "补充记录暂时无法写入磁盘：\(Self.reason(error))"
      return false
    }
  }

  func currentElapsed(now: Date = Date()) -> TimeInterval {
    guard let meetingClock else {
      return 0
    }
    return max(0, meetingClock(now))
  }

  @discardableResult
  func addNote(_ text: String, elapsedOverride: TimeInterval? = nil) -> Bool {
    guard canAcceptNotes else {
      return false
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, entryIdentityHolds() else {
      return false
    }
    let elapsed = elapsedOverride ?? currentElapsed()
    let item = NoteItem(elapsed: elapsed, text: trimmed, kind: .normal)
    items.append(item)
    persist(item)
    return true
  }

  /// 溯源弹层“存为补充记录”：带原时间戳写入，不额外打标签（仅“标记重点”产出的条目
  /// 才带“来自标记”标签，与 ui-final-v2.html 的列表一致）。说话人和弹层里一样，
  /// 有会中定稿编号写「发言人 N」（`SummaryQuoteSpeaker`）。
  @discardableResult
  func addSourceQuote(
    _ reference: SummarySourceReference,
    speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
  ) -> Bool {
    let composed = reference.lines
      .map { "\(SummaryQuoteSpeaker.name(for: $0, labels: speakerLabels))：\($0.text)" }
      .joined(separator: " ")
    return addNote(composed, elapsedOverride: reference.transcriptAnchor)
  }

  /// 存一条问答回答或视角判断，会中、会后都走这里。已经有这一条就什么都不写。
  /// 正在录的那场交给它自己的 writer；别的会只往文件末尾加一行。抛错就是没存上。
  func save(_ note: SavedNote, to paths: MeetingPaths, meetingID: UUID, store: MeetingStore) async throws {
    let target = Owner.meeting(meetingID)
    if canAcceptNotes, attachedOwner == target {
      // 这一场的记录现在只在内存里，存进去也落不了盘。
      guard let writer else { throw CocoaError(.fileWriteUnknown) }
      let generation = meetingGeneration
      beginPendingWork(for: generation)
      defer { finishPendingWork(for: generation) }
      let id = UUID()
      let added = try await writer.append(note, itemID: id)
      if added, meetingGeneration == generation {
        deletion.saved(note)
        items.append(NoteItem(id: id, elapsed: note.elapsed, text: "\(note.text)（\(note.suffix)）", kind: .normal))
      }
      return
    }
    try await writeAfterMeeting(target) {
      try store.requireSingleMeeting(at: paths)
      try SavedNoteFile.append(note, to: paths, meetingID: meetingID)
    }
  }

  func pasteImage(_ bytes: Data, caption: String, now: Date) {
    guard canAcceptNotes, case .meeting(let id) = owner, !savingImage else { return }
    guard let copy = attachedImageOwner, imageDraft == nil, failedImages[copy] == nil, submittingImages[copy] == nil else {
      imageWarning = "请先保存或移除这张截图。"
      return
    }
    do {
      var draft = try NoteImage.Snapshot(
        original: bytes, meetingID: id, elapsed: currentElapsed(now: now), pastedAt: now)
      draft.record.caption = caption
      imageDraft = draft
      imageWarning = nil
    } catch {
      imageWarning = "无法读取截图，请重新复制。"
    }
  }

  func updateCaption(_ text: String, id: UUID) {
    guard canAcceptNotes, !savingImage, imageDraft?.record.id == id else { return }
    imageDraft?.record.caption = text
    if let draft = imageDraft, let copy = attachedImageOwner, failedImages[copy]?.record.id == id {
      failedImages[copy] = draft
    }
  }

  func removeDraftImage() {
    guard canAcceptNotes, !savingImage else { return }
    if let image = imageDraft?.record, let copy = attachedImageOwner, failedImages[copy]?.record.id == image.id {
      forgetFailedImage(copy)
    }
    imageDraft = nil
    imageWarning = nil
  }

  func forgetFailedImage(_ copy: ImageOwner) {
    submittingImages[copy] = nil
    failedImages[copy] = nil
  }

  func failedImage(for copy: ImageOwner) -> NoteImage.Snapshot? {
    guard copy != attachedImageOwner else { return nil }
    return failedImages[copy]
  }

  var recognizeImage: @Sendable (inout NoteImage.Snapshot) -> Void = { $0.recognize() }

  private func persistImage(_ draft: NoteImage.Snapshot, at paths: MeetingPaths) async throws -> NoteImage {
    try await Task.detached(priority: .userInitiated) { [recognizeImage] in
      var snapshot = draft
      recognizeImage(&snapshot)
      let store = MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
      try store.saveNoteImage(snapshot, at: paths)
      return snapshot.record
    }.value
  }

  func retryImage(_ id: UUID, at paths: MeetingPaths) async -> Bool {
    let copy = ImageOwner(id, directory: paths.directory)
    guard let draft = failedImage(for: copy), retryingImages.insert(copy).inserted else { return false }
    // 不挂到当前会的代次，也不把自己放进下面要等待的队列。
    Self.pendingWriteTotal += 1
    defer {
      retryingImages.remove(copy)
      Self.pendingWriteTotal -= 1
    }
    await flushPendingWrites(for: .meeting(id))
    guard failedImages[copy]?.record.id == draft.record.id,
      (try? await persistImage(draft, at: paths)) != nil,
      failedImages[copy]?.record.id == draft.record.id else { return false }
    forgetFailedImage(copy)
    return true
  }

  func saveDraftImage() {
    guard canAcceptNotes, !savingImage, let draft = imageDraft, let paths = imagePaths,
      owner == .meeting(draft.record.meetingID) else { return }
    guard let copy = attachedImageOwner, submittingImages[copy] == nil, !retryingImages.contains(copy) else { return }
    submittingImages[copy] = draft.record.id
    let generation = meetingGeneration
    savingImage = true
    imageWarning = nil
    beginPendingWork(for: generation)
    Task {
      defer {
        if submittingImages[copy] == draft.record.id { submittingImages[copy] = nil }
        if meetingGeneration == generation { savingImage = false }
        finishPendingWork(for: generation)
      }
      do {
        let image = try await persistImage(draft, at: paths)
        guard submittingImages[copy] == image.id else { return }
        if failedImages[copy]?.record.id == image.id { failedImages[copy] = nil }
        guard meetingGeneration == generation else { return }
        var item = NoteItem(id: image.id, elapsed: image.elapsed, text: image.caption, kind: .normal)
        item.image = image
        items.append(item)
        imageDraft = nil
      } catch {
        guard submittingImages[copy] == draft.record.id else { return }
        failedImages[copy] = draft
        guard meetingGeneration == generation else { return }
        imageWarning = "没存上：\(Self.savingReason(error))"
      }
    }
  }

  private func deleteImage(_ image: NoteImage, item: NoteItem, index: Int) {
    guard let paths = imagePaths, owner == .meeting(image.meetingID) else { return }
    let generation = meetingGeneration
    let store = MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
    deletion.remove(id: item.id, text: "") { [self] in
      guard canAcceptNotes, generation == meetingGeneration else { throw NoteChanged() }
      beginPendingWork(for: generation)
      defer { finishPendingWork(for: generation) }
      let removed = try await Task.detached(priority: .userInitiated) {
        try store.noteImage(image, at: paths, removing: true)
      }.value
      guard generation == meetingGeneration else { throw NoteChanged() }
      items.removeAll { $0.id == item.id }
      return { [weak self] in
        guard let self, self.canAcceptNotes, self.meetingGeneration == generation else { throw NoteChanged() }
        self.beginPendingWork(for: generation)
        defer { self.finishPendingWork(for: generation) }
        try await Task.detached(priority: .userInitiated) { try store.saveNoteImage(removed, at: paths) }.value
        guard self.meetingGeneration == generation else { return }
        self.items.insert(item, at: min(index, self.items.count))
      }
    }
  }

  func delete(_ item: NoteItem) {
    guard canAcceptNotes, item.kind != .markPending, let index = items.firstIndex(of: item) else { return }
    if let image = item.image { return deleteImage(image, item: item, index: index) }
    let generation = meetingGeneration
    let line = NotesWriter.line(elapsed: item.elapsed, text: item.text, suffix: item.suffixTag)
    deletion.remove(id: item.id, text: line) { [self] in
      guard generation == meetingGeneration, canAcceptNotes, items.contains(item) else { throw NoteChanged() }
      guard let writer else { throw CocoaError(.fileWriteUnknown) }
      beginPendingWork(for: generation)
      defer { finishPendingWork(for: generation) }
      let removal = try await writer.delete(
        id: item.id, elapsed: item.elapsed, text: item.text, suffix: item.suffixTag, failed: item.kind == .markFailed)
      guard generation == meetingGeneration else { throw NoteChanged() }
      let token = markTokens.removeValue(forKey: item.id)
      items.removeAll { $0.id == item.id }
      await liveSavedNotes?.refresh()
      return { [weak self] in
        guard let self, self.meetingGeneration == generation, self.canAcceptNotes else { throw NoteChanged() }
        self.beginPendingWork(for: generation)
        defer { self.finishPendingWork(for: generation) }
        try await writer.restore(removal)
        guard self.meetingGeneration == generation else { return }
        self.items.insert(item, at: min(index, self.items.count))
        self.markTokens[item.id] = token
        await self.liveSavedNotes?.refresh()
      }
    }
  }

  func edit(_ record: NoteRecord, restore: Bool, paths: MeetingPaths, meetingID: UUID, store: MeetingStore) async throws {
    let target = Owner.meeting(meetingID)
    guard attachedOwner != target else { throw NoteChanged() }
    try await writeAfterMeeting(target) {
      try store.requireSingleMeeting(at: paths)
      if restore {
        try SavedNoteFile.restore(record, to: paths, meetingID: meetingID)
      } else {
        try SavedNoteFile.delete(record, from: paths, meetingID: meetingID)
      }
    }
  }

  /// 另一台电脑也存过时，把它那份多出来的几条接进来。返回文件有没有变。
  func mergeConflictCopies(_ paths: MeetingPaths, meetingID: UUID, store: MeetingStore) async -> Bool {
    let target = Owner.meeting(meetingID)
    guard let conflicts, attachedOwner != target else { return false }
    return (try? await writeAfterMeeting(target) {
      try store.requireSingleMeeting(at: paths)
      return SavedNoteFile.mergeConflictCopies(paths, meetingID: meetingID, using: conflicts)
    }) ?? false
  }

  /// 刚散会时那一场可能还有没写完的标记重点，它手里是整份内容，先等它写完，不然会盖掉这一次。
  private func writeAfterMeeting<Value: Sendable>(
    _ target: Owner, _ write: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    await flushPendingWrites(for: target)
    return try await Task.detached(priority: .userInitiated, operation: write).value
  }

  /// 返回这一次标记有没有被接收；只有接收了才发「已标记」回执（票 02「已标记」回执）。
  @discardableResult
  func beginMark() -> Bool {
    guard canAcceptNotes else {
      return false
    }
    guard entryIdentityHolds() else {
      return false
    }
    let id = UUID()
    let elapsed = currentElapsed()
    items.append(NoteItem(id: id, elapsed: elapsed, text: "", kind: .markPending))
    resolveMark(id: id, windowEnd: elapsed)
    return true
  }

  func retryMark(_ id: UUID) {
    guard
      canAcceptNotes, !deletion.busy,
      let index = items.firstIndex(where: { $0.id == id }),
      items[index].kind == .markFailed,
      entryIdentityHolds()
    else {
      return
    }
    let elapsed = items[index].elapsed
    items[index] = NoteItem(id: id, elapsed: elapsed, text: "", kind: .markPending)
    resolveMark(id: id, windowEnd: elapsed)
  }

  func flushPendingWrites() async {
    let generation = meetingGeneration
    guard pendingWorkCounts[generation, default: 0] > 0 else {
      return
    }
    await withCheckedContinuation { continuation in
      pendingWorkWaiters[generation, default: []].append(continuation)
    }
  }

  /// 等某一场（按身份）还没结束的补充记录写入，不管它们发起时是哪个代次：右栏换到下一场会换代，
  /// 关窗前后发起的标记仍属于这一场，会后处理要等它们；下一场（哪怕路径相同）的写入不在其中。
  func flushPendingWrites(for owner: Owner) async {
    while let generation = pendingWorkCounts.keys.first(where: { generationOwners[$0] == owner }) {
      await withCheckedContinuation { continuation in
        pendingWorkWaiters[generation, default: []].append(continuation)
      }
    }
  }

  /// 检查程序的旧用法：没有身份的那一场按目录认。
  func flushPendingWrites(for directory: URL) async {
    await flushPendingWrites(for: Owner(meetingID: nil, directory: directory))
  }

  private func resolveMark(id: UUID, windowEnd: TimeInterval) {
    let windowStart = max(0, windowEnd - NotesWriter.markWindow)
    let requestGeneration = meetingGeneration
    let requestWriter = writer
    let requestHandler = markDistillationHandler
    let existingToken = markTokens[id]
    let distillationTask: Task<String, Error>? = requestHandler.map { handler in
      Task {
        guard meetingGeneration == requestGeneration else { throw CancellationError() }
        return try await handler(id, windowStart, windowEnd)
      }
    }
    beginPendingWork(for: requestGeneration)
    Task {
      defer { finishPendingWork(for: requestGeneration) }
      var token = existingToken
      if let requestWriter {
        do {
          token = try await requestWriter.writeMarkPlaceholder(
            token: token, itemID: id,
            elapsed: windowEnd
          )
          if meetingGeneration == requestGeneration {
            markTokens[id] = token
          }
        } catch {
          if meetingGeneration == requestGeneration {
            persistenceWarning = "标记占位未能保存：\(Self.reason(error))"
          }
        }
      }

      if let distillationTask {
        do {
          let text = try await distillationTask.value
          if let requestWriter, let token {
            do {
              try await requestWriter.resolveMark(token: token, text: text)
            } catch {
              if meetingGeneration == requestGeneration {
                persistenceWarning = "标记未能保存：\(Self.reason(error))"
              }
            }
          } else if let requestWriter {
            do {
              try await requestWriter.append(
                elapsed: windowEnd,
                text: text,
                suffix: NotesWriter.markSuffix, itemID: id
              )
            } catch {
              if meetingGeneration == requestGeneration {
                persistenceWarning = "标记未能保存：\(Self.reason(error))"
              }
            }
          }
          guard meetingGeneration == requestGeneration else {
            return
          }
          completeMark(id: id, text: text)
          markTokens.removeValue(forKey: id)
          return
        } catch {
          if let requestWriter, let token {
            do {
              try await requestWriter.failMark(token: token)
            } catch {
              if meetingGeneration == requestGeneration {
                persistenceWarning = "标记失败状态未能保存：\(Self.reason(error))"
              }
            }
          }
          guard meetingGeneration == requestGeneration else {
            return
          }
          failMark(id: id)
          return
        }
      }
      // 未接入真实提炼能力：诚实地展示“提炼中”片刻后转入失败态，而不是编造内容。
      try? await Task.sleep(for: .seconds(1.4))
      if let requestWriter, let token {
        do {
          try await requestWriter.failMark(token: token)
        } catch {
          if meetingGeneration == requestGeneration {
            persistenceWarning = "标记失败状态未能保存：\(Self.reason(error))"
          }
        }
      }
      guard meetingGeneration == requestGeneration else {
        return
      }
      failMark(id: id)
    }
  }

  private func completeMark(id: UUID, text: String) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      return
    }
    items[index].text = text
    items[index].kind = .normal
    items[index].suffixTag = NotesWriter.markSuffix
  }

  private func failMark(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      return
    }
    items[index].kind = .markFailed
  }

  private func persist(_ item: NoteItem) {
    guard let writer else {
      return
    }
    let requestGeneration = meetingGeneration
    beginPendingWork(for: requestGeneration)
    Task {
      defer { finishPendingWork(for: requestGeneration) }
      do {
        try await writer.append(elapsed: item.elapsed, text: item.text, itemID: item.id)
      } catch {
        if meetingGeneration == requestGeneration {
          persistenceWarning = "补充记录未能保存：\(Self.reason(error))"
        }
      }
    }
  }

  private func beginPendingWork(for generation: UInt64) {
    pendingWorkCounts[generation, default: 0] += 1
    Self.pendingWriteTotal += 1
  }

  private func finishPendingWork(for generation: UInt64) {
    Self.pendingWriteTotal = max(0, Self.pendingWriteTotal - 1)
    let remaining = max(0, pendingWorkCounts[generation, default: 1] - 1)
    if remaining > 0 {
      pendingWorkCounts[generation] = remaining
      return
    }
    pendingWorkCounts.removeValue(forKey: generation)
    let waiters = pendingWorkWaiters.removeValue(forKey: generation) ?? []
    for waiter in waiters {
      waiter.resume()
    }
  }
}

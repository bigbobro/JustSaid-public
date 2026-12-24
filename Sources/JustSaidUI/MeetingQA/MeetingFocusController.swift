import Foundation
import JustSaidCore

struct MeetingFocusSource {
  let directory: URL
  let meetingID: UUID
  let elapsed: TimeInterval
  let segments: [TranscriptSegment]
  /// 和 `segments` 同一时刻读。编号变化不触发请求。
  let speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
}

/// 和问答共享会议生命周期，独立于右栏页签。只在用户确认添加或继续后启动。
@MainActor
final class MeetingFocusController: ObservableObject {
  @Published private var originals: [MeetingFocus] = []
  @Published private(set) var policy = ExclusionPolicy.none

  var items: [MeetingFocus] {
    guard !policy.normalizedRanges.isEmpty else { return originals }
    return originals.map { $0.visible(under: policy) }
  }

  /// 整场暂停时不提供可发送的转写，已绑定的阅读会话仍按目录和 UUID 核对最新排除范围。
  func refreshExclusions(for host: MeetingQAHost) {
    guard !invalidated, let paths, let meetingID,
      paths.directory.standardizedFileURL == host.meetingDirectory?.standardizedFileURL else { return }
    if let live = host.focusSource?(), live.meetingID != meetingID { return }
    guard let metadata = try? store.read(from: paths), metadata.id == meetingID else { return }
    refreshExclusions(ExclusionPolicy(metadata: metadata))
  }

  private func refreshExclusions(_ latest: ExclusionPolicy) {
    guard !invalidated else { return }
    guard latest != policy else { return }
    policy = latest
    quietSegments = nil
  }

  @Published var selectedID: UUID?
  @Published private(set) var unseen = Set<UUID>()
  @Published private(set) var running = Set<UUID>()
  @Published private(set) var message: String?
  static let updateFailed = "视角未能更新。请检查会中问答模型后重试。"
  private var source: (() -> MeetingFocusSource?)?
  private var meetingID: UUID?
  private var paths: MeetingPaths?
  private var store = MeetingStore()
  private var resolve: (() async throws -> any LLMClient)?
  private var worker: Task<Void, Never>?
  private var checked: [UUID: Set<FocusQuote>] = [:]
  private var deferred: [UUID: MeetingFocus] = [:]
  private var lastBatchEnd: UUID?
  private var quietSegments: [TranscriptSegment]?
  private var active: Set<UUID> {
    Set(originals.filter { $0.pausedAt == nil }.map(\.id))
  }
  private var invalidated = false
  private var nextCall = ContinuousClock.now
  private var dirty = false

  var selected: MeetingFocus? { items.first { $0.id == selectedID } ?? items.first }

  var current: MeetingFocusSource? {
    guard !invalidated, MeetingQASettings.isEnabled(), let input = source?(),
      paths?.directory.standardizedFileURL == input.directory.standardizedFileURL,
      meetingID == input.meetingID else { return nil }
    return input
  }

  func attach(_ host: MeetingQAHost, owner: MeetingQAController) {
    guard !invalidated, paths == nil, let input = host.focusSource?(),
      input.directory.standardizedFileURL == owner.meetingDirectory else { return }
    let location = MeetingPaths(directory: input.directory)
    do {
      try MeetingIdentity.verify(directory: location.directory, expected: input.meetingID)
      let archive = try MeetingFocusArchive.read(location, meetingID: input.meetingID)
      policy = ExclusionPolicy(metadata: try owner.store.read(from: location))
      source = host.focusSource
      meetingID = input.meetingID
      paths = location
      store = owner.store
      let settings = host.settings
      // 本控制器由全局登记处持有，不能拿住窗口的设置对象；App 自己一直持有它，关窗后照常更新。
      resolve = { [weak owner, weak settings] in
        guard let owner, let settings else { throw CancellationError() }
        if let stub = owner.makeClient { return try stub(settings) }
        return try await settings.prepareLiveClient(for: .meetingQA).resolve()
      }
      originals = archive.items.map { saved in
        var item = saved
        // 仅恢复阅读。重新打开已有文件不构成自动调用授权。
        if item.pausedAt == nil { item.pausedAt = input.elapsed }
        return item
      }
      message = nil
    } catch {
      message = "未能读取本场视角，暂时无法添加。"
    }
  }

  func existing(_ text: String) -> MeetingFocus? {
    func key(_ value: String) -> String {
      value.lowercased().filter { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: "？?。"))
    }
    return items.first { key($0.intent) == key(text) }
  }

  func add(_ question: String) {
    let intent = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !intent.isEmpty, let input = current else { return }
    if let item = existing(intent) {
      selectedID = item.id
      return
    }
    let item = MeetingFocus(intent: intent, startedAt: input.elapsed)
    originals.append(item)
    selectedID = item.id
    quietSegments = nil
    persist()
    start()
  }

  func rename(_ id: UUID, to name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, let index = originals.firstIndex(where: { $0.id == id }) else { return }
    originals[index].title = title
    persist()
  }

  func toggle(_ id: UUID) {
    guard let input = current, let index = originals.firstIndex(where: { $0.id == id }) else { return }
    if originals[index].pausedAt == nil {
      originals[index].pausedAt = input.elapsed
    } else {
      quietSegments = nil
      originals[index].pausedAt = nil
      if let result = deferred.removeValue(forKey: id) { merge(result) }
    }
    persist()
    start()
  }

  func remove(_ id: UUID) {
    originals.removeAll { $0.id == id }
    if originals.isEmpty { message = nil }
    checked[id] = nil
    deferred[id] = nil
    unseen.remove(id)
    if selectedID == id { selectedID = originals.first?.id }
    persist()
  }

  func read(_ id: UUID) {
    if unseen.contains(id) { unseen.remove(id) }
  }

  func invalidate() {
    invalidated = true
    worker?.cancel()
    worker = nil
    source = nil
    resolve = nil
  }

  private func persist() {
    guard !invalidated, let paths, let meetingID else { return }
    do {
      try MeetingFocusArchive(meetingID: meetingID, items: originals).save(paths)
      if dirty { message = nil }
      dirty = false
    } catch {
      dirty = true
      message = "本次更改未保存，请检查会议目录后重试。"
    }
  }

  func retry() {
    if dirty { persist() }
    guard !dirty else { return }
    message = nil
    start()
  }

  /// 缺的配好了：因更新失败停下的，替用户接着整理一次。暂停着的不动，没存上、没读出的也不动。
  func resumeAfterSetup() {
    if message == Self.updateFailed { retry() }
  }

  /// 这个视角还一次都没整理成。这时没内容不等于会上没提到。
  func neverOrganized(_ id: UUID) -> Bool { checked[id]?.isEmpty != false }

  private func start() {
    guard worker == nil, !active.isEmpty, message == nil, !invalidated else { return }
    worker = Task { [weak self] in
      guard let self else { return }
      defer {
        worker = nil
        running = []
      }
      while !Task.isCancelled, !active.isEmpty, !dirty {
        guard MeetingQASettings.isEnabled() else {
          suspendAll()
          return
        }
        if let input = current, ContinuousClock.now >= nextCall {
          do {
            try await update(input)
          } catch {
            guard !invalidated, !Task.isCancelled else { return }
            message = Self.updateFailed
            return
          }
        }
        try? await Task.sleep(for: .seconds(5))
      }
    }
  }

  func suspendAll() {
    let ids = active
    guard !ids.isEmpty else { return }
    let time = source?()?.elapsed
    for index in originals.indices where ids.contains(originals[index].id) {
      originals[index].pausedAt = time ?? originals[index].startedAt
    }
    persist()
  }

  private struct InactiveBatch: Error {}

  private func update(_ input: MeetingFocusSource) async throws {
    guard let paths, let resolve else { return }
    let store = store
    guard input.segments != quietSegments else { return }
    let start = lastBatchEnd.flatMap { end in originals.firstIndex { $0.id == end } }.map { $0 + 1 } ?? 0
    let pending = Array(originals.dropFirst(start) + originals.prefix(start)).filter { $0.pausedAt == nil }
    let checked = checked
    let initialPolicy = policy
    let (metadata, batch) = try await Task.detached(priority: .utility) {
      let metadata = try store.read(from: paths)
      guard metadata.id == input.meetingID else { throw CocoaError(.fileReadCorruptFile) }
      let policy = ExclusionPolicy(metadata: metadata)
      let batch = MeetingFocusBatch(
        items: pending, segments: input.segments, speakerLabels: input.speakerLabels, checked: checked,
        policy: policy)
      return (metadata, batch)
    }.value
    guard current != nil, policy == initialPolicy else { return }
    refreshExclusions(ExclusionPolicy(metadata: metadata))
    guard !dirty else { return }
    guard let batch else {
      if Set(pending.map(\.id)) == active { quietSegments = input.segments }
      return
    }
    quietSegments = nil
    let ids = Set(batch.items.map(\.id))
    guard ids.isSubset(of: active) else { return }
    running = ids
    defer { running = [] }
    let client = try await resolve()
    guard current != nil, ids.isSubset(of: active) else { return }
    let results: [MeetingFocus]
    do {
      results = try await batch.run(
        client: client, paths: paths, meetingID: input.meetingID, store: store
      ) {
        guard !self.dirty, self.current != nil, ids.isSubset(of: self.active) else {
          throw InactiveBatch()
        }
        self.nextCall = .now + .seconds(45)
      }
    } catch is InactiveBatch {
      // 其中一个方向已停用，整批不发。其余方向下次轮询重新组批，保留本轮转写与额度。
      return
    } catch is MeetingFocusBatch.ExclusionsChanged {
      refreshExclusions(ExclusionPolicy(metadata: try store.read(from: paths)))
      return
    }
    guard !invalidated, !Task.isCancelled else { return }
    lastBatchEnd = batch.items.last?.id
    refreshExclusions(ExclusionPolicy(metadata: try store.read(from: paths)))
    for result in results where originals.contains(where: { $0.id == result.id }) {
      self.checked[result.id, default: []].formUnion(batch.fresh[result.id] ?? [])
      if active.contains(result.id) {
        merge(result)
      } else {
        // 暂停不改变正在看的内容。已发出的这一轮继续时复用，移除后丢弃。
        deferred[result.id] = result
      }
    }
    persist()
  }

  private func merge(_ result: MeetingFocus) {
    guard let index = originals.firstIndex(where: { $0.id == result.id }) else { return }
    let old = originals[index]
    var updated = result
    if old.title != old.intent { updated.title = old.title }
    if old.blocks != updated.blocks || old.revisions != updated.revisions || old.events != updated.events
      || old.details != updated.details
    {
      unseen.insert(result.id)
    }
    originals[index] = updated
  }
}

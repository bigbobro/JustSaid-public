import Foundation

extension NoteVision {
  /// 同编号副本、删后在原路径重建的目录都不是这次操作的所有者。
  static func directoryID(_ paths: MeetingPaths) -> String? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: paths.directory.path),
      let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber
    else { return nil }
    return "\(device):\(inode)"
  }
}

/// 本场按原图指纹去重。磁盘上只有占位而没有结果时，无法证明上次没有计费。
struct NoteSummaries: Codable {
  static let version = 2
  struct Entry: Codable {
    let attempt: UUID
    let source: UUID
    var rules: String? // 仅 v1 草稿，保留原值，不作投影。
    var received: Bool? // 即使因撤销或无法解读未采用文字，仍能区分已收到的响应。
    let version: Int
    let channel: String
    let model: String
    var text: String?
  }
  let meetingID: UUID
  var entries: [String: Entry] = [:]

  static func load(_ paths: MeetingPaths, _ meetingID: UUID) throws -> Self {
    let url = paths.directory.appendingPathComponent("note-summaries.plist")
    do {
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard values.isRegularFile == true, values.isSymbolicLink == false else { throw NoteChanged() }
      let index = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
      guard index.meetingID == meetingID else { throw NoteChanged() }
      return index
    } catch CocoaError.fileReadNoSuchFile {
      return Self(meetingID: meetingID)
    }
  }

  func save(_ paths: MeetingPaths) throws {
    try PropertyListEncoder().encode(self).write(
      to: paths.directory.appendingPathComponent("note-summaries.plist"), options: .atomic)
  }
}

/// 同一个根下并发的中英文任务只让一方准备和发送，另一方等到可重读已发布状态。
actor SummaryFlights {
  private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

  func run(_ key: String, body: @Sendable () async -> Void) async {
    if waiting[key] != nil {
      await withCheckedContinuation { waiting[key]?.append($0) }
      return
    }
    waiting[key] = []
    await body()
    for waiter in waiting.removeValue(forKey: key) ?? [] { waiter.resume() }
  }
}

// 只有明确的离线替身可以替换专用传输。普通文本代理、录制器和预算包装器不能接收图片。
package protocol OfflineNoteVisionTransport: HTTPTransport {}

struct MinutesVision: Sendable {
  let settings: ProviderSettingsStore
  let version: Int
  let send: NoteVision.Send

  @MainActor init?(_ settings: ProviderSettingsStore, transport: any HTTPTransport) {
    self.settings = settings
    version = settings.postMeetingVersion(.minutesLLM)
    if transport is URLSessionHTTPTransport {
      send = NoteVision.post
    } else if let stub = transport as? any OfflineNoteVisionTransport {
      send = { request in Task { try await stub.data(for: request) } }
    } else { return nil }
  }

  @MainActor func current() -> Bool {
    settings.postMeetingVersion(.minutesLLM) == version && settings.supportsNoteVision(.summary)
  }
}

struct MinutesImages: Sendable {
  struct Source: Sendable {
    let image: NoteImage
    let token: UUID
  }
  let store: MeetingStore
  let paths: MeetingPaths
  let directory: String
  let fingerprint: String
  let sources: [Source]

  // 与枚举同一把根锁。排队中的后续图片也必须能被删除立即撤销。
  init?(store: MeetingStore, paths: MeetingPaths, snapshot: MeetingTranscriptSnapshot) {
    let images = store.noteImages(at: paths, meetingID: snapshot.metadata.id)
    guard !images.isEmpty, let directory = NoteVision.directoryID(paths),
      let fingerprint = snapshot.transcriptFingerprint else { return nil }
    self.store = store
    self.paths = paths
    self.directory = directory
    self.fingerprint = fingerprint
    sources = images.map {
      let source = Source(image: $0, token: UUID())
      store.imageReads.register(source.token, at: paths, image: $0.id)
      return source
    }
  }

  func finish() {
    for source in sources { _ = store.imageReads.finish(source.token) }
  }

  private func checked(_ source: Source) throws {
    let snapshot = try store.readTranscriptSnapshot(at: paths)
    guard snapshot.metadata.id == source.image.meetingID, !snapshot.metadata.finalized,
      NoteVision.directoryID(paths) == directory, store.imageReads.valid(source.token),
      snapshot.transcriptFingerprint == fingerprint
    else { throw NoteChanged() }
  }

  func prepare(_ vision: MinutesVision) async {
    var seen = Set<String>()
    for source in sources where seen.insert(source.image.digest).inserted {
      guard !Task.isCancelled, await vision.current() else { return }
      await store.summaryFlights.run(directory + ":" + source.image.digest) {
        await summarize(source, vision: vision)
      }
    }
  }

  private func summarize(_ source: Source, vision: MinutesVision) async {
    let image = source.image
    guard let selection = await vision.settings.selection(for: LLMLane.minutes) else { return }
    let entry = NoteSummaries.Entry(attempt: UUID(), source: image.id,
      version: NoteSummaries.version, channel: selection.channelID, model: selection.model)
    do {
      guard try NoteSummaries.load(paths, image.meetingID).entries[image.digest] == nil else { return }
      let reserved = try store.synchronized {
        try checked(source)
        _ = try store.noteImage(image, at: paths)
        var index = try NoteSummaries.load(paths, image.meetingID)
        guard index.entries[image.digest] == nil else { return false }
        index.entries[image.digest] = entry
        try index.save(paths)
        return true
      }
      guard reserved else { return }
      let result = await vision.settings.readNoteImage(image, in: store, at: paths,
        purpose: .summary, prompt: Self.prompt, admit: {
          vision.current() && store.imageReads.valid(source.token)
        }, validateSource: {
          (try? checked(source)) != nil
        }, send: vision.send)
      let allowed = await vision.current()
      try store.synchronized {
        guard NoteVision.directoryID(paths) == directory, try store.read(from: paths).id == image.meetingID else { return }
        var index = try NoteSummaries.load(paths, image.meetingID)
        guard index.entries[image.digest]?.attempt == entry.attempt else { return }
        if result.canRetryOnNextGeneration {
          index.entries[image.digest] = nil
        } else if let usage = result.usage, usage.outcome == nil {
          index.entries[image.digest]?.received = true
          if allowed, !Task.isCancelled, let text = result.text, text != "截图未能解读",
            (try? checked(source)) != nil, (try? store.noteImage(image, at: paths)) != nil {
            index.entries[image.digest]?.text = text
          }
        } else {
          return // 结果不明，保留原占位。
        }
        try index.save(paths)
      }
    } catch {
      // 写不成或无法证明归属时保留已有占位，正文仍按普通纪要生成。
    }
  }

  private static let prompt = """
    只用简短中文描述图中可见的事实和不确定处。不要推断会议决定、承诺或负责人。看不清只返回「截图未能解读」。
    """

  func requireOwner() throws {
    guard let first = sources.first, NoteVision.directoryID(paths) == directory,
      try store.read(from: paths).id == first.image.meetingID else { throw NoteChanged() }
    try store.requireSingleMeeting(at: paths)
  }

  func material() throws -> (images: [NoteImage], warning: String?) {
    try store.synchronized {
      try requireOwner()
      guard let first = sources.first else { throw NoteChanged() }
      let ids = Set(sources.filter { store.imageReads.valid($0.token) }.map { $0.image.id })
      let images = store.indexedNoteImages(at: paths, meetingID: first.image.meetingID).filter { ids.contains($0.id) }
      let index = try? NoteSummaries.load(paths, first.image.meetingID)
      let missing = images.filter { image in
        guard image.summary == nil else { return false }
        let entry = index?.entries[image.digest]
        return !(entry?.version == 1 && entry?.text != nil)
      }
      let uncertain = missing.contains { image in
        guard let entry = index?.entries[image.digest] else { return false }
        return entry.text == nil && entry.received != true
      }
      return (images, missing.isEmpty ? nil : uncertain
        ? "截图未能解读。上次读图可能已计费，未自动重发。" : "截图未能解读")
    }
  }
}

extension MeetingStore {
  /// 仅纪要、显式取材和后续问答索引需要复核原图。普通列表与复制不为简述读取像素。
  package func indexedNoteImages(at paths: MeetingPaths, meetingID: UUID) -> [NoteImage] {
    synchronized {
      let images = noteImages(at: paths, meetingID: meetingID)
      guard !images.isEmpty, let summaries = try? NoteSummaries.load(paths, meetingID) else { return images }
      return images.map { image in
        guard let entry = summaries.entries[image.digest],
          entry.version == NoteSummaries.version, let text = entry.text,
          (try? noteImage(image, at: paths)) != nil else { return image }
        var indexed = image
        indexed.summary = text
        return indexed
      }
    }
  }
}

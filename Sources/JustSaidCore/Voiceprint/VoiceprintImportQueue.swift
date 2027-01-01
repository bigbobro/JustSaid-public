import Foundation

/// 本机稿发布完成后认声音，导入的和自己录的都进这一队。只在发布完成后排队。主线程仅持有取消句柄；提取、读写和等待都不阻塞发布者。
/// 这里逐句认熟人、问「是你吗」。合起来认的补名，和没认完的逐句，记成欠账交给 `review`。
@MainActor
package final class VoiceprintImportQueue {
  package static let shared: VoiceprintImportQueue = .init(store: .shared, mode: .current, review: LiveVoiceprintReview.shared)
  private var busy = false
  private var jobs: [UUID: Task<Void, Never>] = [:]
  private var tail: Task<Void, Never>?
  private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
  private let store: VoiceprintStore
  private let mode: VoiceprintMode
  private let review: LiveVoiceprintReview?
  /// 验证从这里换掉模型。
  private let makeEngine: (@Sendable () throws -> any VoiceprintListening)?

  package convenience init(store: VoiceprintStore, mode: VoiceprintMode) {
    self.init(store: store, mode: mode, review: nil)
  }

  init(
    store: VoiceprintStore, mode: VoiceprintMode, review: LiveVoiceprintReview?,
    makeEngine: (@Sendable () throws -> any VoiceprintListening)? = nil
  ) {
    self.mode = mode
    self.store = store
    self.review = review
    self.makeEngine = makeEngine
    pressure.setEventHandler { [weak self] in
      Task { @MainActor in self?.cancelAll() }
    }
    pressure.activate()
  }

  func importSnapshot() async throws -> VoiceprintSnapshot {
    try await mode.importSnapshot(store.snapshot())
  }

  package func cancelAll() {
    for job in jobs.values { job.cancel() }
  }

  /// 发烫到这个程度就不认声音，`review` 也用它。
  nonisolated static func isHot() -> Bool {
    ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
  }

  /// 等排着的都做完，`review` 开工前调用，免得这里把刚补的名字盖掉。这里不等 `review`，两份模型可能短时并存。
  func settled() async {
    while let tail { await tail.value }
  }

  package func setBusy(_ value: Bool) {
    busy = value
    if value { cancelAll() }
  }

  @discardableResult
  package func enqueue(
    meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    inputs: VoiceprintRecognition.ImportInputs, dictionary: DictionaryStore, modelsRoot: URL, catalog: LocalModelAssetCatalog? = nil
  ) -> Task<Void, Never>? {
    guard mode.includesSelf, !Task.isCancelled else { return nil }
    let owes = review != nil && mode.includesAcquaintances
    guard !busy else {
      // 正在开会，散会后由 `review` 从头接着做。
      if owes {
        Task { [store] in _ = await Self.owe(fingerprint, of: meetingID, in: meeting, store: store) }
      }
      return nil
    }
    let id = UUID()
    let previous = tail
    let job = Task(priority: .utility) { [store, review, makeEngine] in
      defer {
        jobs[id] = nil
        if jobs.isEmpty { tail = nil }
      }
      // 排队期间的暂停、忘记和重新登记也会令本场结果过期。
      let snapshot = try? await importSnapshot()
      let debt = owes ? await Self.owe(fingerprint, of: meetingID, in: meeting, store: store) : nil
      await previous?.value
      guard let snapshot, !snapshot.active.isEmpty, !Task.isCancelled else { return }
      // 先认熟人，存好了再找像你的。各有各的时限，找你花得再久也不耽误熟人的名字。
      if !snapshot.acquaintances.isEmpty {
        await listen { engine, original, mixed, roster in
          let evidence = try await VoiceprintRecognition.imported(
            inputs: inputs, paths: paths, fingerprint: fingerprint,
            microphone: original.metadata.microphoneSpeakers, mixed: mixed, snapshot: snapshot, listening: engine)
          return {
            try await store.commit(evidence, snapshot: snapshot, meeting: meeting, paths: paths,
              meetingID: meetingID, fingerprint: fingerprint, inputs: inputs, roster: roster)
            if let debt {
              try? meeting.editVoiceprintReviews {
                if $0[meetingID.uuidString] == debt { $0[meetingID.uuidString]?.hasNamedSentences = true }
              }
            }
          }
        }
      }
      if let me = snapshot.active.first(where: \.isSelf), !Task.isCancelled {
        await listen { engine, original, mixed, roster in
          let label = try await VoiceprintRecognition.labelLikeMe(
            me, inputs: inputs, paths: paths, fingerprint: fingerprint,
            microphone: original.metadata.microphoneSpeakers, mixed: mixed, engine: engine)
          return {
            try await store.ask(label, snapshot: snapshot, meeting: meeting, paths: paths,
              meetingID: meetingID, fingerprint: fingerprint, inputs: inputs, mixed: mixed, roster: roster)
          }
        }
      }
      // 被取消的不马上接，录完、重开 App 或打开这场时再做。
      if debt != nil, !Task.isCancelled {
        review?.enqueue(meeting: meeting, dictionary: dictionary, paths: paths, meetingID: meetingID)
      }

      /// 听一遍录音，录音没换过才存。最多两分钟，超时、取消、发热都放手；已发布的正文始终可用。
      @Sendable func listen(
        _ hear: @escaping @Sendable (any VoiceprintListening, MeetingTranscriptSnapshot, _ mixed: Set<String>, Set<String>) async throws
          -> @Sendable () async throws -> Void
      ) async {
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            do {
              try Task.checkCancellation()
              guard !Self.isHot(), FileManager.default.fileExists(atPath: paths.localSpeakers.path) else { return }
              let audio = await LocalOfflineAudio.tracks(at: paths)
              guard !audio.isEmpty else { return }
              let lease = try meeting.acquireAudioReadLease(at: paths)
              defer { lease.release() }
              let original = try meeting.readTranscriptSnapshot(at: paths)
              guard original.metadata.id == meetingID, original.verifiedSource == .localOffline,
                original.transcriptFingerprint == fingerprint
              else { return }
              let mixed = try meeting.readLocalNames(
                at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint).mixedLines
              let engine: any VoiceprintListening
              if let makeEngine { engine = try makeEngine() } else {
                let installed = try catalog ?? LocalModelAssetCatalogLoader.loadFromBundle(.main).get()
                engine = try VoiceprintExtractor(modelsRoot: modelsRoot, catalog: installed)
              }
              let roster = Set((try? dictionary.loadEntries())?.flatMap(\.allSpokenForms) ?? [])
              let save = try await hear(engine, original, mixed, roster)
              try Task.checkCancellation()
              guard audio.allSatisfy({ $0.matches(paths) }) else { return }
              try await save()
            } catch {
              // 模型缺失、换稿和取消都不重试。
            }
          }
          group.addTask {
            do {
              for _ in 0..<120 {
                try await Task.sleep(for: .seconds(1))
                if Self.isHot() { return }
              }
            } catch {}
          }
          _ = await group.next()
          group.cancelAll()
        }
      }
    }
    jobs[id] = job
    tail = job
    return job
  }

  /// 逐句认名之前先记下，记下以后开会、退出或崩溃都不丢。没有启用的熟人就不欠。
  @concurrent
  private nonisolated static func owe(
    _ fingerprint: String, of meetingID: UUID, in meeting: MeetingStore, store: VoiceprintStore
  ) async -> VoiceprintReviewDebt? {
    guard let snapshot = try? await store.snapshot(), !snapshot.acquaintances.isEmpty else { return nil }
    let debt = VoiceprintReviewDebt(fingerprint: fingerprint)
    return (try? meeting.editVoiceprintReviews { $0[meetingID.uuidString] = debt }) == nil ? nil : debt
  }
}

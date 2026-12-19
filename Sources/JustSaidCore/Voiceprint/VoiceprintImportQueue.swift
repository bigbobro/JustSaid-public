import Foundation

/// 只在发布完成后排队。主线程仅持有取消句柄；提取、读写和等待都不阻塞发布者。
@MainActor
package final class VoiceprintImportQueue {
  package static let shared = VoiceprintImportQueue(store: .shared, mode: .current)
  private var busy = false
  private var jobs: [UUID: Task<Void, Never>] = [:]
  private var tail: Task<Void, Never>?
  private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
  private let store: VoiceprintStore
  private let mode: VoiceprintMode

  package init(store: VoiceprintStore, mode: VoiceprintMode) {
    self.mode = mode
    self.store = store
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

  package func setBusy(_ value: Bool) {
    busy = value
    if value { cancelAll() }
  }

  @discardableResult
  package func enqueue(
    meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    inputs: VoiceprintRecognition.ImportInputs, dictionary: DictionaryStore, modelsRoot: URL, catalog: LocalModelAssetCatalog? = nil
  ) -> Task<Void, Never>? {
    guard mode.includesSelf, !busy, !Task.isCancelled else { return nil }
    let id = UUID()
    let previous = tail
    let job = Task(priority: .utility) { [store] in
      defer {
        jobs[id] = nil
        if jobs.isEmpty { tail = nil }
      }
      // 排队期间的暂停、忘记和重新登记也会令本场结果过期。
      let snapshot = try? await importSnapshot()
      await previous?.value
      guard let snapshot, !snapshot.active.isEmpty, !Task.isCancelled else { return }
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          do {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              FileManager.default.fileExists(atPath: paths.localSpeakers.path),
              let audio = await LocalOfflineAudio.probe(at: paths)
            else { return }
            let lease = try meeting.acquireAudioReadLease(at: paths)
            defer { lease.release() }
            let original = try meeting.readTranscriptSnapshot(at: paths)
            guard original.metadata.id == meetingID, original.verifiedSource == .localOffline,
              original.metadata.importedRecording == true, original.transcriptFingerprint == fingerprint
            else { return }
            let installed = try catalog ?? LocalModelAssetCatalogLoader.loadFromBundle(.main).get()
            let engine = try VoiceprintExtractor(modelsRoot: modelsRoot, catalog: installed)
            let evidence = try await VoiceprintRecognition.imported(
              inputs: inputs, paths: paths, fingerprint: fingerprint, snapshot: snapshot, engine: engine)
            try Task.checkCancellation()
            guard audio.matches(paths) else { return }
            let roster = Set((try? dictionary.loadEntries())?.flatMap(\.allSpokenForms) ?? [])
            try await store.commit(evidence, snapshot: snapshot, meeting: meeting, paths: paths,
              meetingID: meetingID, fingerprint: fingerprint, imported: true, inputs: inputs, roster: roster)
          } catch {
            // 已发布的正文始终可用，模型缺失、换稿和取消均不重试。
          }
        }
        group.addTask {
          do {
            for _ in 0..<120 {
              try await Task.sleep(for: .seconds(1))
              if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return }
            }
          } catch {}
        }
        _ = await group.next()
        group.cancelAll()
      }
    }
    jobs[id] = job
    tail = job
    return job
  }
}

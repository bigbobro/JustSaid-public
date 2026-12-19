import Foundation

/// 自动结果只在发布后从原音频重新计算。
@MainActor
enum LiveVoiceprintReview {
  private static var recording = false
  private static var job: Task<Void, Never>?

  static func recordingChanged(_ busy: Bool) {
    recording = busy
    if busy { job?.cancel() }
  }

  static func schedule(prepared: LiveTranscriptRoute.Prepared, meeting: MeetingStore, dictionary: DictionaryStore,
    paths: MeetingPaths, meetingID: UUID
  ) {
    let allowed = !recording
    job?.cancel()
    job = Task.detached(priority: .background) {
      do {
        let store = VoiceprintStore.shared
        guard allowed, !Task.isCancelled, !LiveVoiceprintQueue.busy() else { return }
        let snapshot = try await store.snapshot()
        guard !snapshot.acquaintances.isEmpty else { return }
        try await review(prepared: prepared, meeting: meeting, paths: paths, meetingID: meetingID,
          snapshot: snapshot, store: store, engine: VoiceprintExtractor.installed(),
          roster: Set(((try? dictionary.loadEntries()) ?? []).flatMap(\.allSpokenForms)))
      } catch { return } // 取消、缺资产或换稿均保留原编号。
    }
  }

  nonisolated static func review(prepared: LiveTranscriptRoute.Prepared, meeting: MeetingStore,
    paths: MeetingPaths, meetingID: UUID, snapshot: VoiceprintSnapshot,
    store: VoiceprintStore, engine: VoiceprintExtractor, roster: Set<String> = []
  ) async throws {
    let fingerprint = MinutesFingerprint.hex(of: Data(prepared.publication.content.utf8))
    let lease = try meeting.acquireAudioReadLease(at: paths)
    defer { lease.release() }
    guard let audio = await LocalOfflineAudio.probe(at: paths) else { throw VoiceprintFailure.unavailable }
    let timeline = try Data(contentsOf: paths.liveSpeakers)
    let evidence = try await VoiceprintRecognition.evidence(prepared: prepared, timeline: timeline,
      systemAudio: paths.systemAudio, engine: engine)
    try Task.checkCancellation()
    guard audio.matches(paths), try Data(contentsOf: paths.liveSpeakers) == timeline else { throw VoiceprintStore.Error.stale }
    try await store.commit(evidence, snapshot: snapshot, meeting: meeting, paths: paths,
      meetingID: meetingID, fingerprint: fingerprint, imported: false, roster: roster)
  }
}

extension VoiceprintStore {
  /// 与忘记共用同一个写入者，已忘记的 ID 不能由迟到的拒绝重新写回。
  func saveLiveCorrection(meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID,
    number: Int, nickname: String?, rejected: UUID?
  ) throws {
    guard (1...8).contains(number) else { throw Error.invalid }
    if let rejected {
      guard try snapshot().profiles.contains(where: { $0.id == rejected && !$0.deletionPending })
      else { throw Error.stale }
    }
    try meeting.saveLiveCorrection(at: paths, meetingID: meetingID,
      label: "发言人 \(number)", nickname: nickname, rejected: rejected)
  }
}

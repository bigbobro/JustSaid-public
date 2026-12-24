import Foundation

extension VoiceprintStore {
  package static let assignmentsChanged = Notification.Name("JustSaid.voiceprintAssignmentsChanged")

  package func forget(_ id: UUID?, meeting: MeetingStore, source: StaticString = #fileID, line: UInt = #line) throws {
    try forget(id, source: source, line: line) { try meeting.removeProfileBindings(id == nil ? nil : $0) }
  }

  /// 先判定再持锁。写入时只做身份、手工状态、文字线索和拒绝的复核，不在锁内跑模型。
  package func commit(
    _ evidence: [VoiceprintRecognition.Evidence], snapshot: VoiceprintSnapshot,
    meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    imported: Bool, inputs: VoiceprintRecognition.ImportInputs? = nil, roster: Set<String> = [],
    source: StaticString = #fileID, line: UInt = #line
  ) throws {
    try Task.checkCancellation()
    let profiles = snapshot.active.filter { imported || !$0.isSelf }
    guard !profiles.isEmpty, !evidence.isEmpty else { return }
    let byID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
    // 手动暂停和样本不足都保留同稿署名，待删除的档案不再保留。
    let paused = Set(snapshot.profiles.filter { !$0.enabled && !$0.deletionPending }.map(\.id))
    let decision = VoiceprintRecognition.decide(evidence, profiles: profiles)
    guard try self.snapshot(source: source, line: line).generation == snapshot.generation else { throw Error.stale }
    try meeting.synchronized {
      // LocalOfflineRoute 在同一把锁下发布正文和两份旁路。跨 actor 等待后不能沿用队列的检查。
      if imported, inputs?.matches(paths) != true { throw Error.stale }
      let raw = try meeting.readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
        raw.verifiedSource == (imported ? .localOffline : .liveTranscript),
        (raw.metadata.importedRecording == true) == imported, let text = raw.transcript
      else { throw Error.stale }
      let policy = ExclusionPolicy(metadata: raw.metadata)
      let visible = Set(policy.filterTranscriptWithLineIndices(text).originalLineIndices.compactMap { $0 })
      var rows: [String: [String]] = [:]
      var keys: [String: String] = [:]
      var excluded = Set<String>()
      for case .speech(let line) in TranscriptSpeakerNaming.rows(in: text) {
        rows[line.originalSpeaker, default: []].append(line.overrideKey)
        keys[line.overrideKey] = line.originalSpeaker
        if !visible.contains(line.index) { excluded.insert(line.overrideKey) }
      }
      guard Set(evidence.map(\.key)).count == evidence.count,
        evidence.allSatisfy({ keys[$0.key] == $0.label }) else { throw Error.stale }
      let coverage = Set(evidence.map(\.key))
      try meeting.editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
        let candidates = SpeakerSuggestionsSidecar.resolvedSuggestions(paths: paths, local: entry.suggestions)
        let suggestions = policy.filterSuggestions(candidates, transcript: text)
        let strong = suggestions.filter { $0.isStrong(in: suggestions, roster: roster) }
        var labels: [String: LocalSpeakerNames.Automatic] = [:]
        var lines: [String: LocalSpeakerNames.Automatic] = [:]
        for (label, rowKeys) in rows {
          guard entry.names[label] == nil, entry.selfBindings[label] == nil,
            raw.metadata.speakerNames?[label] == nil, !policy.isExcluded(speakerLabel: label)
          else { continue }
          // 暂停不改变同稿已有署名。手工状态和拒绝始终优先，已忘记的 ID 不在 paused 中。
          if let prior = entry.automaticLabels[label], paused.contains(prior.profileID),
            entry.rejectedLabels[label]?.contains(prior.profileID) != true {
            labels[label] = prior
            continue
          }
          // 会中写着的名字默认留着，有相反的证据才退回。
          var kept: LocalSpeakerNames.Automatic?
          if decision.labels[label] == nil, let prior = entry.automaticLabels[label], prior.source == LocalSpeakerNames.duringMeeting,
            let profile = byID[prior.profileID],
            !VoiceprintRecognition.contradicts(evidence.filter { $0.label == label }, profile: profile, profiles: profiles) {
            kept = prior
          }
          let whole = decision.labels[label] ?? kept?.profileID
          let available = rowKeys.filter { key in
            !excluded.contains(key) && entry.corrections[key] == nil
              && raw.metadata.speakerOverrides?[key] == nil
          }
          var hasPausedLine = false
          for key in available {
            if let prior = entry.automaticLines[key], paused.contains(prior.profileID),
              entry.rejectedLabels[label]?.contains(prior.profileID) != true,
              entry.rejectedLines[key]?.contains(prior.profileID) != true {
              lines[key] = prior
              hasPausedLine = true
              continue
            }
            guard coverage.contains(key), let id = whole ?? decision.lines[key], let profile = byID[id],
              entry.rejectedLabels[label]?.contains(id) != true,
              entry.rejectedLines[key]?.contains(id) != true,
              !strong.contains(where: { $0.label == label && $0.name != profile.nickname })
            else { continue }
            lines[key] = kept ?? .init(profileID: id, source: imported ? TranscriptSource.localOffline : TranscriptSource.liveTranscript,
              generation: snapshot.generation, modelVersion: profile.modelVersion)
          }
          if !hasPausedLine, whole != nil, rowKeys.allSatisfy({ lines[$0] != nil }) {
            labels[label] = lines[rowKeys[0]]
            for key in rowKeys { lines[key] = nil }
          }
        }
        try Task.checkCancellation()
        entry.automaticLabels = labels
        entry.automaticLines = lines
      }
    }
    NotificationCenter.default.post(name: Self.assignmentsChanged, object: meetingID)
  }
}

extension MeetingStore {
  package func rejectVoiceprint(
    at paths: MeetingPaths, meetingID: UUID, fingerprint: String, label: String,
    line: String?, profileID: UUID
  ) throws {
    try editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
      guard entry.names[label] == nil, entry.selfBindings[label] == nil
      else { throw MeetingStoreError.transcriptChanged }
      if let line {
        guard entry.corrections[line] == nil, entry.automaticLines[line]?.profileID == profileID
        else { throw MeetingStoreError.transcriptChanged }
        entry.rejectedLines[line, default: []].insert(profileID)
        entry.automaticLines[line] = nil
      } else {
        guard entry.automaticLabels[label]?.profileID == profileID else { throw MeetingStoreError.transcriptChanged }
        entry.rejectedLabels[label, default: []].insert(profileID)
        entry.automaticLabels[label] = nil
      }
    }
  }
}

extension SpeakerNameSuggestion {
  /// 互称对锚点窗口(design 拍板 ≤60s;今日样本 00:00:10/00:00:11)。
  private static let mutualAddressWindow: TimeInterval = 60

  /// 一条建议是否够格参与预填/冲突结算(强证据判定)。
  package func isStrong(
    in allSuggestions: [SpeakerNameSuggestion],
    roster: Set<String>
  ) -> Bool {
    switch self.level {
    case .selfIntro:
      return true
    case .thirdParty:
      return false
    case .addressed:
      if roster.contains(self.name) {
        return true
      }
      guard let seconds = self.anchor?.seconds else { return false }
      return allSuggestions.contains { other in
        other.level == .addressed
          && other.label != self.label
          && other.name != self.name
          && other.anchor?.seconds.map { abs($0 - seconds) <= Self.mutualAddressWindow }
            == true
      }
    }
  }
}

/// 仅给人物核对的内存投影。手填同名不出现自动标记。
package struct RecognizedSpeaker: Sendable, Identifiable {
  package let label: String
  package let line: String?
  package let profileID: UUID
  package let name: String
  package var id: String { line ?? label }
}

extension LocalSpeakerNames {
  func recognizedSpeakers(transcript: String, display: MeetingMetadata) -> [String: [RecognizedSpeaker]] {
    var result: [String: [RecognizedSpeaker]] = [:]
    for (label, assignment) in automaticLabels where names[label] == nil && selfBindings[label] == nil {
      guard let name = display.speakerNames?[label] else { continue }
      result[label] = [.init(label: label, line: nil, profileID: assignment.profileID, name: name)]
    }
    guard !automaticLines.isEmpty else { return result }
    for case .speech(let row) in TranscriptSpeakerNaming.rows(in: transcript) {
      let label = row.originalSpeaker
      let key = row.overrideKey
      guard let assignment = automaticLines[key], corrections[key] == nil, names[label] == nil,
        selfBindings[label] == nil, let name = display.speakerOverrides?[key], name != label
      else { continue }
      result[label, default: []].append(.init(label: label, line: key, profileID: assignment.profileID, name: name))
    }
    return result
  }
}

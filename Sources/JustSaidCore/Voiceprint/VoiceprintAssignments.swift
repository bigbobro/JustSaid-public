import Foundation

extension VoiceprintStore {
  package static let assignmentsChanged = Notification.Name("JustSaid.voiceprintAssignmentsChanged")

  package func forget(_ id: UUID?, meeting: MeetingStore, source: StaticString = #fileID, line: UInt = #line) throws {
    let target = try id.flatMap { id in try snapshot(source: source, line: line).profiles.first { $0.id == id } }
    let previous = target?.previousIDs ?? []
    let isMe = id == nil || target?.isSelf == true
    try forget(id, source: source, line: line) {
      try meeting.removeProfileBindings(id == nil ? nil : $0.union(previous))
      if isMe { try MeetingStore.withdrawSelfQuestions() }
    }
  }

  /// 记下要问「是你吗」的编号，nil 是没有要问的。只记编号；写「我」要等用户答了「是我」。
  /// `mixed` 是听的时候避开的混句。之后又多了一句，听到的就不能用了。
  package func ask(
    _ label: String?, snapshot: VoiceprintSnapshot, meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID,
    fingerprint: String, inputs: VoiceprintRecognition.ImportInputs, mixed: Set<String> = [], roster: Set<String> = [],
    source: StaticString = #fileID, line: UInt = #line
  ) throws {
    try Task.checkCancellation()
    guard let me = snapshot.active.first(where: \.isSelf) else { return }
    guard try self.snapshot(source: source, line: line).generation == snapshot.generation else { throw Error.stale }
    let myNames = Set([me.nickname, TranscriptSpeakerNaming.selfSpeakerLabel] + ((try? self.roster.load())?.me.allNames ?? []))
    try meeting.synchronized {
      guard inputs.matches(paths) else { throw Error.stale }
      let raw = try meeting.readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
        raw.verifiedSource == .localOffline, let text = raw.transcript
      else { throw Error.stale }
      let before = try meeting.readLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint)
      guard before.mixedLines.isSubset(of: mixed) else { throw Error.stale }
      guard label != nil || before.selfQuestion != nil else { return }
      let keys = TranscriptSpeakerNaming.rows(in: text).compactMap { row -> String? in
        if case .speech(let line) = row, line.originalSpeaker == label { return line.overrideKey }
        return nil
      }
      try meeting.editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
        entry.selfQuestion = nil
        guard let label, !keys.isEmpty, entry.canAskIfMe(label, metadata: raw.metadata),
          // 以前自动写上的「我」还在，已经有答案了。
          !(Array(entry.automaticLabels.values) + entry.automaticLines.values).contains(where: { $0.profileID == me.id }),
          // 刚认成熟人的，不再问是不是你。
          entry.automaticLabels[label] == nil, keys.allSatisfy({ entry.automaticLines[$0] == nil })
        else { return }
        let candidates = SpeakerSuggestionsSidecar.resolvedSuggestions(paths: paths, local: entry.suggestions)
        let suggestions = ExclusionPolicy(metadata: raw.metadata).filterSuggestions(candidates, transcript: text)
        guard !suggestions.contains(where: {
          $0.label == label && !myNames.contains($0.name) && $0.isStrong(in: suggestions, roster: roster)
        }) else { return }
        entry.selfQuestion = label
      }
    }
    NotificationCenter.default.post(name: Self.assignmentsChanged, object: meetingID)
  }

  /// 先判定再持锁。写入时只做身份、手工状态、文字线索和拒绝的复核，不在锁内跑模型。
  /// `inputs` 是本机稿发布时的输入；会中速记稿没有。
  package func commit(
    _ evidence: [VoiceprintRecognition.Evidence], snapshot: VoiceprintSnapshot,
    meeting: MeetingStore, paths: MeetingPaths, meetingID: UUID, fingerprint: String,
    inputs: VoiceprintRecognition.ImportInputs? = nil, roster: Set<String> = [],
    source: StaticString = #fileID, line: UInt = #line
  ) throws {
    try Task.checkCancellation()
    let list = try? self.roster.load()
    let aliases = snapshot.profileAliases
    func currentID(_ id: UUID) -> UUID { aliases[id] ?? id }
    func rejected(_ ids: Set<UUID>?, _ id: UUID) -> Bool { snapshot.rejects(ids, id) }
    let profiles = snapshot.named(by: list).active.filter { inputs != nil || !$0.isSelf }
    guard !profiles.isEmpty, !evidence.isEmpty else { return }
    let byID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
    // 手动暂停和样本不足都保留同稿署名，待删除的档案不再保留。
    // 本人不再自动写，以前写上的「我」也这样留着。他仍参与比较，只用来挡住把他认成熟人。
    let settled = Set(snapshot.profiles.filter { ($0.isSelf || !$0.enabled) && !$0.deletionPending }.map(\.id))
    let heard = VoiceprintRecognition.decide(evidence, profiles: profiles)
    guard try self.snapshot(source: source, line: line).generation == snapshot.generation else { throw Error.stale }
    try meeting.synchronized {
      // LocalOfflineRoute 在同一把锁下发布正文和两份旁路。跨 actor 等待后不能沿用队列的检查。
      if let inputs, !inputs.matches(paths) { throw Error.stale }
      let raw = try meeting.readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
        raw.verifiedSource == (inputs != nil ? .localOffline : .liveTranscript),
        inputs != nil || raw.metadata.importedRecording != true, let text = raw.transcript
      else { throw Error.stale }
      let sheet = NamingSheet(raw.metadata, text)
      let (policy, rows, keys, excluded) = (sheet.policy, sheet.rows, sheet.keys, sheet.excluded)
      guard Set(evidence.map(\.key)).count == evidence.count,
        evidence.allSatisfy({ keys[$0.key] == $0.label }) else { throw Error.stale }
      try meeting.editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
        // 听的时候还不是混句，存之前改了的，也不算。
        let mixed = entry.mixedLines
        let evidence = VoiceprintRecognition.leavingOut(mixed, from: evidence)
        let decision = mixed.isEmpty ? heard : VoiceprintRecognition.decide(evidence, profiles: profiles)
        let coverage = Set(evidence.map(\.key))
        let strong = sheet.strongSuggestions(entry, paths: paths, roster: roster)
        var labels: [String: LocalSpeakerNames.Automatic] = [:]
        var lines: [String: LocalSpeakerNames.Automatic] = [:]
        for (label, rowKeys) in rows {
          guard entry.names[label] == nil, !entry.isMe(label),
            raw.metadata.speakerNames?[label] == nil, !policy.isExcluded(speakerLabel: label)
          else { continue }
          // 暂停不改变同稿已有署名。手工状态和拒绝始终优先，已忘记的 ID 不在 settled 中。
          if let prior = entry.automaticLabels[label], settled.contains(currentID(prior.profileID)),
            !rejected(entry.rejectedLabels[label], prior.profileID) {
            labels[label] = prior
            continue
          }
          // 会中写着的名字默认留着，有相反的证据才退回。
          var kept: LocalSpeakerNames.Automatic?
          if decision.labels[label] == nil, let prior = entry.automaticLabels[label], prior.source == LocalSpeakerNames.duringMeeting,
            let profile = byID[currentID(prior.profileID)],
            !VoiceprintRecognition.contradicts(evidence.filter { $0.label == label }, profile: profile, profiles: profiles) {
            kept = prior
          }
          let whole = decision.labels[label] ?? kept.map { currentID($0.profileID) }
          let available = rowKeys.filter { key in
            !excluded.contains(key) && entry.corrections[key] == nil
              && raw.metadata.speakerOverrides?[key] == nil
          }
          var hasSettledLine = false
          for key in available {
            if let prior = entry.automaticLines[key], settled.contains(currentID(prior.profileID)),
              !rejected(entry.rejectedLabels[label], prior.profileID),
              !rejected(entry.rejectedLines[key], prior.profileID) {
              lines[key] = prior
              hasSettledLine = true
              continue
            }
            // 混句里没改的字跟着整号，自己不参加认人。
            guard coverage.contains(key) || mixed.contains(key), let id = whole ?? decision.lines[key], let profile = byID[id],
              !profile.isSelf,
              !rejected(entry.rejectedLabels[label], id),
              !rejected(entry.rejectedLines[key], id),
              !strong.contains(where: { $0.label == label && $0.name != profile.nickname })
            else { continue }
            lines[key] = kept ?? .init(profileID: id, source: inputs != nil ? TranscriptSource.localOffline : TranscriptSource.liveTranscript,
              generation: snapshot.generation, modelVersion: profile.modelVersion)
          }
          if !hasSettledLine, whole != nil, rowKeys.allSatisfy({ lines[$0] != nil }) {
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

extension VoiceprintStore {
  /// 逐句认名写完以后再写一次，只给仍没有名字的句子补上合起来认出的人，别的都不动。
  /// 会议、档案有变化，或听过的句子又被改了几个字，这一次整个不写。
  func fill(
    _ pooled: VoiceprintRecognition.Pooled, snapshot: VoiceprintSnapshot, meeting: MeetingStore, paths: MeetingPaths,
    meetingID: UUID, fingerprint: String, inputs: VoiceprintRecognition.ImportInputs? = nil, roster: Set<String> = []
  ) throws {
    try Task.checkCancellation()
    guard !pooled.labels.isEmpty else { return }
    let list = try? self.roster.load()
    let byID = Dictionary(uniqueKeysWithValues: snapshot.named(by: list).active.filter { !$0.isSelf }.map { ($0.id, $0) })
    guard try self.snapshot().generation == snapshot.generation else { throw Error.stale }
    var changed = false
    try meeting.synchronized {
      if let inputs, !inputs.matches(paths) { throw Error.stale }
      let raw = try meeting.readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
        raw.verifiedSource == (inputs != nil ? .localOffline : .liveTranscript),
        inputs != nil || raw.metadata.importedRecording != true, let text = raw.transcript
      else { throw Error.stale }
      let sheet = NamingSheet(raw.metadata, text)
      try meeting.editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
        guard entry.mixedLines.isSubset(of: pooled.mixed) else { throw Error.stale }
        let strong = sheet.strongSuggestions(entry, paths: paths, roster: roster)
        for (label, id) in pooled.labels {
          guard let profile = byID[id], let keys = sheet.rows[label], entry.automaticLabels[label] == nil,
            entry.names[label] == nil, !entry.isMe(label), raw.metadata.speakerNames?[label] == nil,
            !sheet.policy.isExcluded(speakerLabel: label), !snapshot.rejects(entry.rejectedLabels[label], id),
            !strong.contains(where: { $0.label == label && $0.name != profile.nickname })
          else { continue }
          let name = LocalSpeakerNames.Automatic(profileID: id, source: inputs != nil ? TranscriptSource.localOffline : TranscriptSource.liveTranscript,
            generation: snapshot.generation, modelVersion: profile.modelVersion)
          let writable = keys.filter { key in
            !sheet.excluded.contains(key)
              && entry.corrections[key] == nil && raw.metadata.speakerOverrides?[key] == nil
              && !entry.mixedLines.contains(key) && !snapshot.rejects(entry.rejectedLines[key], id)
          }
          for key in writable where entry.automaticLines[key] == nil {
            entry.automaticLines[key] = name
            changed = true
          }
          // 每句都是他才收成整号，用户一次就能撤掉。手工改过的句子跟着整号显示，有一句就不收。
          if writable.count == keys.count, keys.allSatisfy({ entry.automaticLines[$0]?.profileID == id }) {
            entry.automaticLabels[label] = name
            for key in keys { entry.automaticLines[key] = nil }
            changed = true
          }
          // 认成熟人的，不再问是不是你。
          if entry.selfQuestion == label, entry.automaticLabels[label] != nil || keys.contains(where: { entry.automaticLines[$0] != nil }) {
            entry.selfQuestion = nil
            changed = true
          }
        }
        try Task.checkCancellation()
      }
    }
    if changed { NotificationCenter.default.post(name: Self.assignmentsChanged, object: meetingID) }
  }
}

extension VoiceprintSnapshot {
  /// 用户说过「不是」的人里有没有他。合并过的档案按现在的编号算。
  fileprivate func rejects(_ ids: Set<UUID>?, _ id: UUID) -> Bool {
    guard let ids else { return false }
    let aliases = profileAliases
    return ids.contains { (aliases[$0] ?? $0) == (aliases[id] ?? id) }
  }
}

/// 一份稿子里每个编号有哪几句，哪几句不进纪要。
private struct NamingSheet {
  let text: String
  let policy: ExclusionPolicy
  private(set) var rows: [String: [String]] = [:]
  private(set) var keys: [String: String] = [:]
  private(set) var excluded = Set<String>()

  init(_ metadata: MeetingMetadata, _ text: String) {
    self.text = text
    policy = ExclusionPolicy(metadata: metadata)
    let visible = Set(policy.filterTranscriptWithLineIndices(text).originalLineIndices.compactMap { $0 })
    for case .speech(let line) in TranscriptSpeakerNaming.rows(in: text) {
      rows[line.originalSpeaker, default: []].append(line.overrideKey)
      keys[line.overrideKey] = line.originalSpeaker
      if !visible.contains(line.index) { excluded.insert(line.overrideKey) }
    }
  }

  func strongSuggestions(_ entry: LocalSpeakerNames, paths: MeetingPaths, roster: Set<String>) -> [SpeakerNameSuggestion] {
    let candidates = SpeakerSuggestionsSidecar.resolvedSuggestions(paths: paths, local: entry.suggestions)
    let suggestions = policy.filterSuggestions(candidates, transcript: text)
    return suggestions.filter { $0.isStrong(in: suggestions, roster: roster) }
  }
}

extension MeetingStore {
  package func rejectVoiceprint(
    at paths: MeetingPaths, meetingID: UUID, fingerprint: String, label: String,
    line: String?, profileID: UUID
  ) throws {
    try editLocalNames(at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint) { entry in
      guard entry.names[label] == nil, !entry.isMe(label)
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
        if MeetingPaths.profileName(profileID) == TranscriptSpeakerNaming.selfSpeakerLabel { entry.markNotSelf(label, lines: []) }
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
    for (label, assignment) in automaticLabels where names[label] == nil && !isMe(label) {
      guard let name = display.speakerNames?[label] else { continue }
      result[label] = [.init(label: label, line: nil, profileID: assignment.profileID, name: name)]
    }
    guard !automaticLines.isEmpty else { return result }
    for case .speech(let row) in TranscriptSpeakerNaming.rows(in: transcript) {
      let label = row.originalSpeaker
      let key = row.overrideKey
      guard let assignment = automaticLines[key], corrections[key] == nil, names[label] == nil,
        !isMe(label), let name = display.speakerOverrides?[key], name != label
      else { continue }
      result[label, default: []].append(.init(label: label, line: key, profileID: assignment.profileID, name: name))
    }
    return result
  }
}

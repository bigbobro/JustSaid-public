import Foundation

extension VoiceprintSnapshot {
  var acquaintances: [VoiceprintProfile] { active.filter { !$0.isSelf } }

  package var displayNames: [UUID: String] {
    let visible = profiles.filter { !$0.deletionPending }
    var names = [UUID: String]()
    for group in Dictionary(grouping: visible, by: \.nickname).values {
      let dates = Dictionary(grouping: group) { $0.registered.formatted(date: .numeric, time: .shortened) }
      for (date, peers) in dates {
        // 短 ID 如有碰撞就延长，顺序和排序变化均不改变区分结果。
        let ids = peers.map { $0.id.uuidString }
        var length = 4
        while length < 36 && Set(ids.map { $0.prefix(length) }).count < ids.count { length += 1 }
        for profile in peers {
          let suffix = peers.count > 1 ? " · \(profile.id.uuidString.prefix(length))" : ""
          let nick = profile.nickname
          names[profile.id] = profile.isSelf ? TranscriptSpeakerNaming.selfSpeakerLabel
            : (group.count == 1 ? nick : "\(nick)（\(date)\(suffix)）")
        }
      }
    }
    return names
  }
}

/// 显示状态只在主线程变更。录音回调只见队列，队列不持有录音会话。
@MainActor
final class LiveVoiceprintSession {
  private let meetingID: UUID
  private let store: VoiceprintStore
  private let changed: @MainActor ([Int: String]) -> Void
  private(set) var names: LiveVoiceprintNames?
  private var profiles: [UUID: String] = [:]
  private var queue: LiveVoiceprintQueue?
  private weak var stage: SpeakerDiarizationStage?
  private var watcher: Task<Void, Never>?
  private var loading: Task<Void, Never>?
  private var manual: [Int: String] = [:]
  private var saved: [Int: UUID] = [:]
  private var saving: Task<Void, Never>?
  private let meeting: MeetingStore
  private let paths: MeetingPaths

  init(meetingID: UUID, meeting: MeetingStore, paths: MeetingPaths, store: VoiceprintStore,
    changed: @escaping @MainActor ([Int: String]) -> Void) {
    self.meetingID = meetingID
    self.store = store
    self.meeting = meeting
    self.paths = paths
    self.changed = changed
    watcher = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(named: VoiceprintStore.didChange) {
        self?.reload()
      }
    }
  }

  deinit {
    watcher?.cancel()
    loading?.cancel()
    queue?.cancel()
  }

  func attach(_ stage: SpeakerDiarizationStage) {
    self.stage = stage
    reload()
  }

  private func reload() {
    loading?.cancel()
    queue?.cancel()
    queue = nil
    stage?.voiceprint = nil
    names?.pause()
    loading = Task { [weak self, store] in
      let snapshot = try? await store.snapshot()
      guard let self, !Task.isCancelled else { return }
      guard let snapshot else {
        if let run = self.names?.run { self.names?.abandon(run: run) }
        self.profiles = [:]
        self.publish()
        return
      }
      let enabled = Set(snapshot.acquaintances.map(\.id))
      self.profiles = snapshot.displayNames
      if self.names == nil {
        self.names = LiveVoiceprintNames(meetingID: self.meetingID, generation: snapshot.generation,
          enabled: enabled, minimumClearSeconds: VoiceprintQuality.uncalibratedV1.minimumSeconds)
      } else {
        self.names?.update(generation: snapshot.generation, enabled: enabled)
      }
      self.publish()
      guard let stage = self.stage, !enabled.isEmpty, let state = self.names, !state.abandoned else { return }
      let consumer = self.makeQueue(snapshot: snapshot, run: state.run)
      self.queue = consumer
      stage.voiceprint = consumer
    }
  }

  private func makeQueue(snapshot: VoiceprintSnapshot, run: LiveVoiceprintNames.Run) -> LiveVoiceprintQueue {
    let rules = VoiceprintQuality.uncalibratedV1
    let queue = LiveVoiceprintQueue(edge: rules.edgeSeconds, length: rules.clipSeconds,
      backlogSeconds: 120, makeExtractor: { try VoiceprintExtractor.installed() }
    ) { [weak self] window, vector in
      await self?.accept(window, vector: vector, snapshot: snapshot, run: run)
    }
    Task { [weak self] in
      guard await queue.outcome == .abandoned, let self, self.names?.run == run else { return }
      self.names?.abandon(run: run)
      self.publish()
    }
    return queue
  }

  /// 队列每取到一窗就来一次。验证从这里直接喂。
  func accept(_ window: VoiceprintWindow, vector: [Float],
    snapshot: VoiceprintSnapshot, run: LiveVoiceprintNames.Run
  ) async {
    guard let evidence = names?.record(run: run, number: window.number,
      seconds: window.seconds, vector: vector) else { return }
    let verdict = await Self.evaluate(evidence, profiles: snapshot.acquaintances)
    guard !Task.isCancelled, names?.run == run,
      (try? await store.withCurrentGeneration(run.generation) { true }) == true,
      names?.run == run else { return }
    switch verdict {
    case .insufficient: return
    case .conflict: names?.resolve(run: run, number: window.number, match: nil)
    case .match(let id): names?.resolve(run: run, number: window.number, match: id)
    }
    publish()
  }

  @concurrent private static func evaluate(_ evidence: [LiveVoiceprintNames.Evidence],
    profiles: [VoiceprintProfile]
  ) async -> VoiceprintRecognition.Verdict {
    VoiceprintRecognition.evaluate(evidence.map(\.vector), profiles: profiles)
  }

  func timeline(_ snapshot: SpeakerTimeline) { queue?.push(.timeline(snapshot)) }

  func pause() {
    stage?.voiceprint = nil
    stage = nil
    loading?.cancel()
    names?.pause()
    queue?.cancel()
    queue = nil
  }

  func canReject(_ number: Int) -> Bool { names?.labels[number] != nil }

  func correct(number: Int, nickname: String?) async throws {
    let name = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
    let rejected = name == nil ? names?.labels[number] : nil
    guard name != nil || rejected != nil else { throw VoiceprintStore.Error.stale }
    try await store.saveLiveCorrection(meeting: meeting, paths: paths, meetingID: meetingID,
      number: number, nickname: name, rejected: rejected)
    if let name { manual[number] = name }
    names?.correct(number: number)
    publish()
  }

  func finish() {
    pause()
    watcher?.cancel()
  }

  private func publish() {
    var result = names?.labels.compactMapValues { profiles[$0] } ?? [:]
    for (number, name) in manual { result[number] = name.isEmpty ? nil : name }
    changed(result)
    save()
  }

  /// 散会、退出或崩溃以后还能接着用会中认出的名字。存不下就和以前一样，只靠散会后那次核对。
  private func save() {
    let current = names?.labels ?? [:]
    guard current != saved else { return }
    saved = current
    saving = Task { [previous = saving, store, meeting, paths, meetingID] in
      await previous?.value
      try? await store.saveLiveNames(meeting: meeting, paths: paths, meetingID: meetingID, names: current)
    }
  }
}

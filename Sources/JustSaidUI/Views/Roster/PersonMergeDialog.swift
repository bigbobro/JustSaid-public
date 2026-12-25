import AVFAudio
import JustSaidCore
import SwiftUI

struct PersonPair: Identifiable {
  let id = UUID()
  let first: Roster.Person
  let second: Roster.Person
  var snapshot: VoiceprintSnapshot
  let consent: RosterMergeConsent

  init(first: Roster.Person, second: Roster.Person, snapshot: VoiceprintSnapshot) {
    self.first = first
    self.second = second
    self.snapshot = snapshot
    consent = first.mergeConsent(with: second)
  }
}

struct RosterDuplicatePrompt: View {
  let question: String
  let identifier: String
  let canMerge: Bool
  let canDismiss: Bool
  let merge: () -> Void
  let dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text(question)
        .font(Tokens.V1.Text.label.font.weight(.regular)).foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("roster.duplicate.\(identifier)", probeLabel: question)
      HStack(spacing: Tokens.V1.Space.xs) {
        Button("合成一条…", action: merge)
          .buttonStyle(.v1Outline)
          .disabled(!canMerge)
          .runtimeAccessibilityIdentifier("roster.duplicate.merge.\(identifier)")
        Button("不是", action: dismiss)
          .buttonStyle(.v1Quiet)
          .disabled(!canDismiss)
          .runtimeAccessibilityIdentifier("roster.duplicate.dismiss.\(identifier)")
      }
    }
  }
}

struct RosterDuplicates: View {
  @Bindable var model: RosterPageModel
  let person: Roster.Person

  var body: some View {
    let others = model.roster.duplicates(of: person)
    if !others.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        ForEach(others) { other in
          RosterDuplicatePrompt(
            question: question(other), identifier: other.id.uuidString,
            canMerge: model.canEdit && !model.isReading && !model.voicesDamaged,
            canDismiss: model.canEdit && !model.isReading,
            merge: { Task { await open(other) } },
            dismiss: { Task { await model.dismissDuplicate(other, of: person) } })
        }
        RosterFailure(model: model, field: .duplicate)
      }
    }
  }

  private func question(_ other: Roster.Person) -> String {
    let aliases = other.aliases.map { "「\($0)」" }.joined()
    let detail = other.client.map { "，客户是「\($0)」" } ?? "，\(ChineseDateText.dayAndTime(other.created)) 加入"
    return "还有一个「\(other.name)」\(aliases.isEmpty ? detail : "，别的叫法是\(aliases)")。是同一个人吗？"
  }

  private func open(_ other: Roster.Person) async {
    do {
      let snapshot = try await model.dependencies.store.snapshot()
      guard model.selectedID == person.id else { return }
      model.merging = PersonPair(first: person, second: other, snapshot: snapshot)
    } catch is RosterStore.RecoveryRequired {
      await model.reload()
      model.blockedField = .duplicate
    } catch { model.mergeError = "声音档案读不出来，暂时不能合成。" }
  }
}

struct PersonMergeDialog: View {
  @Bindable var model: RosterPageModel
  let pair: PersonPair
  @State private var firstClient = true
  @State private var heard: Set<UUID> = []
  @State private var player = VoiceSamplePlayer()
  @State private var opening: Task<Void, Never>?
  @State private var failure: String?
  @State private var samples: [UUID: MergeVoiceSample] = [:]
  @State private var mismatch = false
  @State private var forgetting: RosterRow?
  @State private var revision = 0
  @State private var current: VoiceprintSnapshot?

  private var snapshot: VoiceprintSnapshot { current ?? pair.snapshot }
  private var voices: [VoiceprintProfile] {
    [pair.first, pair.second].compactMap { person in snapshot.profiles.first { $0.id == person.id } }
  }
  private var offline: Bool { samples.values.contains { if case .offline = $0 { true } else { false } } }
  private var unreadable: Bool { samples.values.contains { if case .unreadable = $0 { true } else { false } } }
  private var missing: Bool { samples.values.contains(where: \.canForget) }
  private var needsListening: Bool { voices.count == 2 && heard.count < 2 }
  private var canMerge: Bool {
    !model.isBusy && !needsListening && !mismatch && !offline && !unreadable && !missing && failure == nil
  }

  @ViewBuilder private var listening: some View {
    if voices.count == 2 {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        Text("先各听一段，确认是同一个人")
          .font(Tokens.V1.Text.meta.font.weight(.semibold)).foregroundStyle(Tokens.V1.Color.ink2)
        ForEach(Array(voices.enumerated()), id: \.element.id) { index, profile in
          Divider()
          sampleRow(profile, index)
        }
      }
      if offline {
        warning("存放会议的磁盘没有连接，听不了录音。接上后再来合成。")
      } else if mismatch {
        warning("两边的声音对不上，没有合成。可能不是同一个人。\n确定是同一个人，就先忘记其中一边的声音，再来合成。")
      } else if missing {
        Text(samples.values.allSatisfy(\.canForget) ? "要合成，先忘记其中一边的声音。" :
          "要合成，先忘记听不了的那一边。另一边的声音会留下，以后照样认得出。")
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
      }
    }
    if let failure { warning(failure) }
  }

  private func warning(_ message: String) -> some View {
    Label(message, systemImage: "exclamationmark.triangle")
      .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
      .fixedSize(horizontal: false, vertical: true)
      .runtimeAccessibilityIdentifier("roster.merge.failure", probeLabel: message)
  }

  private func sampleRow(_ profile: VoiceprintProfile, _ index: Int) -> some View {
    let person = index == 0 ? pair.first : pair.second
    let detail = person.client ?? person.aliases.first ?? "\(ChineseDateText.dayAndTime(person.created)) 加入"
    let sample = samples[profile.id]
    return HStack(spacing: Tokens.V1.Space.xs) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(person.name).foregroundStyle(Tokens.V1.Color.ink)
          Text(detail).foregroundStyle(Tokens.V1.Color.ink3)
        }
        .lineLimit(1)
        if let explanation = sample?.explanation {
          Text(explanation).foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("roster.merge.unavailable.\(index)")
        } else if case let .available(_, source, title) = sample {
          HStack(spacing: 0) {
            Text(title).lineLimit(1).truncationMode(.tail).help(title)
            Text(" · \(ChineseDateText.dayAndTime(source.date))").fixedSize()
          }
          .foregroundStyle(Tokens.V1.Color.ink3)
        } else if let id = profile.meetings.first?.meetingID, let title = model.meetingTitle(id) {
          Text(title).lineLimit(1).foregroundStyle(Tokens.V1.Color.ink3)
        }
      }
      Spacer(minLength: 0)
      if heard.contains(person.id) {
        Label("已听完", systemImage: "checkmark").foregroundStyle(Tokens.V1.Color.ink3).fixedSize()
      }
      if !offline && (mismatch || sample?.canForget == true) {
        Button("忘记这边的声音…") {
          stop()
          forgetting = RosterRow.make(model.roster, voices: model.voices, query: "").first { $0.id == person.id }
        }
        .buttonStyle(.v1DestructiveText).fixedSize()
        .runtimeAccessibilityIdentifier("roster.merge.forget.\(index)")
      } else if case .available = sample, !offline {
        Button(player.playing == index ? "停止" : (heard.contains(person.id) ? "再听" : "试听")) {
          play(profile, index)
        }
        .buttonStyle(heard.contains(person.id) ? V1ButtonStyle.v1Quiet : V1ButtonStyle.v1Outline)
        .fixedSize().runtimeAccessibilityIdentifier("roster.merge.play.\(index)")
      }
    }
    .font(Tokens.V1.Text.meta.font)
  }

  private func refresh() async {
    stop()
    heard = []
    mismatch = false
    samples = [:]
    failure = nil
    guard voices.count == 2 else { return }
    #if DEBUG
      if model.mergeDiskOffline {
        for profile in voices { samples[profile.id] = .offline }
        return
      }
    #endif
    let loaded = await MergeVoiceSample.load(voices, in: model.meetings)
    if !Task.isCancelled { samples = loaded }
  }

  private func stop() {
    opening?.cancel()
    opening = nil
    player.stop()
  }

  @concurrent private static func openAudio(_ paths: MeetingPaths, _ source: VoiceprintMeeting, in store: MeetingStore)
    async throws -> sending (AVAudioFile, MeetingAudioReadLease)
  {
    let lease = try store.acquireAudioReadLease(at: paths)
    guard try store.read(from: paths).id == source.meetingID else { throw PersonMergeFailure.changed }
    let file = try AVAudioFile(forReading: paths.audio(of: source.track == .microphone ? .me : .others))
    return (file, lease)
  }

  private func play(_ profile: VoiceprintProfile, _ index: Int) {
    let previous = player.playing
    stop()
    guard previous != index, case let .available(paths, source, _) = samples[profile.id],
      let range = source.ranges.first else { return }
    #if DEBUG
      player.offlinePreview = model.offlineMergePreview
    #endif
    opening = Task {
      do {
        let (file, lease) = try await Self.openAudio(paths, source, in: model.meetings)
        guard !Task.isCancelled else { return }
        try player.play(file: file, range: range, index: index, lease: lease) { heard.insert(profile.id) }
      } catch {
        let loaded = await MergeVoiceSample.load([profile], in: model.meetings)
        guard !Task.isCancelled else { return }
        if case .offline = loaded[profile.id] { samples[profile.id] = .offline }
        else { samples[profile.id] = .unreadable }
        heard.remove(profile.id)
      }
    }
  }

  private var clients: [String] { [pair.first.client, pair.second.client].compactMap { $0 } }
  private var chosenClient: String? { firstClient ? clients.first : clients.last }
  private var blocked: Bool { offline || unreadable || missing || mismatch || failure != nil }

  private func summary(_ name: String) -> String {
    let aliases = pair.first.mergedAliases(with: pair.second, name: name)
    let also = aliases.isEmpty ? "" : "，别的叫法" + aliases.map { "「\($0)」" }.joined()
    let client = chosenClient.map { "，客户是\($0)" } ?? ""
    return "合成以后：\(name)\(also)\(client)。\n以前认出来的和从名册选的，都写「\(name)」。手打的昵称、待办负责人和已写好的纪要不变。"
  }

  private var sheet: some View {
    let preview: ((String) -> String)? = blocked ? nil : { name in self.summary(name) }
    let retry: (() -> Void)? = offline || unreadable ? { self.revision += 1 } : nil
    return RosterMergeSheet(
      first: pair.first.name, second: pair.second.name,
      additionalNames: blocked ? [] : pair.consent.additionalNames,
      summary: preview, canMerge: canMerge,
      reason: needsListening && !blocked ? "两段都听完才能合成。" : nil,
      retry: retry,
      cancel: { model.merging = nil }, merge: { first, off in confirm(first, off) }
    ) {
      if Set(clients).count == 2 {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          Text("客户用哪个").font(Tokens.V1.Text.label.font)
          Picker("客户用哪个", selection: $firstClient) {
            Text(clients[0]).tag(true)
            Text(clients[1]).tag(false)
          }.labelsHidden().pickerStyle(.radioGroup)
        }
      }
      listening
    }
  }

  var body: some View {
    sheet
      .disabled(model.isBusy)
      .modifier(RosterConfirmation(model: model, item: $forgetting, kind: .forget, onForget: forget))
      .task(id: revision) { await refresh() }
      .onDisappear { stop() }
  }

  private func forget(_ row: RosterRow) {
    Task {
      do {
        current = try await model.forgetForMerge(row, generation: snapshot.generation)
        revision += 1
      } catch is RosterStore.RecoveryRequired {
        model.merging = nil
        await model.reload()
        model.blockedField = .duplicate
      } catch PersonMergeFailure.offline {
        samples[row.id] = .offline
        heard = []
      } catch PersonMergeFailure.changed { failure = "刚才有变化，请关掉重新打开。" }
      catch { failure = "声音没删完，请关掉重新打开。" }
    }
  }

  private func confirm(_ useFirst: Bool, _ allOff: Bool) {
    guard canMerge else { return }
    stop()
    var active = pair
    active.snapshot = snapshot
    Task {
      do {
        try await model.merge(active, name: useFirst ? pair.first.name : pair.second.name,
          client: chosenClient, heard: heard, sendNames: !allOff)
      } catch is RosterStore.RecoveryRequired {
        model.merging = nil
        await model.reload()
        model.blockedField = .duplicate
      } catch PersonMergeFailure.mismatch { mismatch = true }
      catch PersonMergeFailure.changed { failure = "刚才有变化，请关掉重新打开。" }
      catch is RosterMergeConsent.Changed { failure = "刚才有变化，请关掉重新打开。" }
      catch { failure = "没合成，请关掉重新打开。" }
    }
  }
}

struct PersonMergeNotice: View {
  @Bindable var model: RosterPageModel
  @State private var hovering = false
  @State private var remaining = Duration.seconds(10)

  var body: some View {
    if let receipt = model.mergeReceipt {
      V1Receipt(message: model.mergeError ?? "已合成一条：「\(receipt.person.name)」") {
        Button("撤销") { Task { await model.undoMerge() } }
          .disabled(!model.canEdit)
          .runtimeAccessibilityIdentifier("roster.merge.undo")
      }
      .onHover { hovering = $0 }
      .onChange(of: receipt.id, initial: true) { _, _ in remaining = .seconds(10) }
      .task(id: TimerKey(id: receipt.id, hovering: hovering)) {
        guard !hovering else { return }
        let start = ContinuousClock.now
        do {
          try await Task.sleep(for: remaining)
          if model.mergeReceipt?.id == receipt.id { model.mergeReceipt = nil }
        } catch {
          if model.mergeReceipt?.id == receipt.id { remaining -= start.duration(to: .now) }
        }
      }
    } else if let message = model.mergeError {
      V1Receipt(message: message) { Button("关闭") { model.mergeError = nil } }
    }
  }

  private struct TimerKey: Equatable {
    let id: UUID
    let hovering: Bool
  }
}

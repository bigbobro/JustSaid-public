import AVFAudio
import Combine
import JustSaidCore
import SwiftUI

/// 父栏保存好昵称后才进入。改名、逐句更正、排除或录音变化时更新 revision。
struct EnrollmentPanel: View {
  struct Context: Hashable {
    let meetingID: UUID
    let fingerprint: String
    let label: String
    let revision: Int
  }

  let context: Context
  let paths: MeetingPaths
  let meetings: MeetingStore
  var store: VoiceprintStore = .shared
  let line: (Int) -> TranscriptSpeechLine?
  /// 正文去这一段。
  var look: (TranscriptSpeechLine) -> Void = { _ in }
  let back: () -> Void
  let saved: (UUID) -> Void
  var sharedName = false
  var navigation: SpeakerNavigation?
  var embedded: Bool { navigation != nil }
  #if DEBUG
    @Environment(\.enrollmentVerification) private var verification
    var prepareForVerification: (() async throws -> EnrollmentSelection)?
    var silentOutput: (@MainActor (EnrollmentSelection.Preview) throws -> Void)?
  #endif

  var body: some View {
    EnrollmentSteps(panel: self).id(context)
      .runtimeAccessibilityIdentifier("enroll.scope.\(context.label)")
  }

  var library: VoiceprintStore {
    #if DEBUG
      if let verification { return verification.store }
    #endif
    return store
  }

  func prepare() async throws -> EnrollmentSelection {
    #if DEBUG
      if let verification { return try await verification.prepare(context, paths, meetings) }
      if let prepareForVerification { return try await prepareForVerification() }
    #endif
    return try await EnrollmentSelection.prepare(paths: paths, meetingID: context.meetingID,
      fingerprint: context.fingerprint, label: context.label, meetings: meetings, store: store, engine: Self.extractor)
  }

  #if DEBUG
    var output: (@MainActor (EnrollmentSelection.Preview) throws -> Void)? { verification?.output ?? silentOutput }
  #endif

  @concurrent private static func extractor() async throws -> VoiceprintExtractor {
    try VoiceprintExtractor.installed()
  }
}

#if DEBUG
  struct EnrollmentVerification {
    let store: VoiceprintStore
    let prepare: @MainActor (EnrollmentPanel.Context, MeetingPaths, MeetingStore) async throws -> EnrollmentSelection
    let output: @MainActor (EnrollmentSelection.Preview) throws -> Void
  }
  private struct EnrollmentVerificationKey: EnvironmentKey {
    static let defaultValue: EnrollmentVerification? = nil
  }
  extension EnvironmentValues {
    var enrollmentVerification: EnrollmentVerification? {
      get { self[EnrollmentVerificationKey.self] }
      set { self[EnrollmentVerificationKey.self] = newValue }
    }
  }
#endif

private struct EnrollmentSteps: View {
  typealias Clip = EnrollmentSelection.Candidate
  typealias V = Tokens.V1
  enum Page: Hashable { case pick, check }
  struct Choice: Identifiable {
    let clip: Clip
    var id: String { clip.id.uuidString }
  }
  enum Destination: Hashable { case new, existing(UUID) }
  struct Target: Identifiable {
    let id: Destination
    let name: String
    var replaces = false
  }

  let panel: EnrollmentPanel
  @Environment(\.originalQuoteContext) private var quote
  @Environment(\.voiceprintTrialBusy) private var busy
  @State private var selection: EnrollmentSelection?
  @FocusState private var focused: Bool
  @State private var escape = PassthroughSubject<Void, Never>()
  @State private var page = Page.pick
  @State private var targets: [Target] = []
  @State private var destination: Destination?
  @State private var informed = false
  @State private var player = EnrollmentPlayback()
  @State private var save: Task<Void, Never>?
  @State private var message: String?
  @State private var outdated: UUID?
  @State private var invalidated = false
  @State private var completed = false
  @State private var ownPick = ListenPick()

  private var pick: ListenPick { panel.navigation?.listening ?? ownPick }

  var body: some View {
    VStack(spacing: 0) {
      if !panel.embedded {
        HStack(spacing: V.Space.xs) {
          Button(backTitle, action: goBack)
            .buttonStyle(.v1Quiet.tint(V.Color.accent))
            .keyboardShortcut(.cancelAction)
            .runtimeAccessibilityIdentifier("enroll.back")
          Text(page == .check ? "确认登记" : "登记声音").font(V.Text.strong.font)
          Spacer(minLength: 0)
        }
        .frame(height: V.Size.barHeight)
        .padding(.horizontal, V.Space.s2xs)
        rule
      }
      if let selection {
        heading(selection)
        ScrollViewReader { proxy in
          ScrollView {
            let actions = actions(selection)
            VStack(alignment: .leading, spacing: 0) {
              ListenList(
                items: (page == .pick ? selection.candidates : selection.selected).map(Choice.init), pick: pick,
                actions: actions, scrolls: proxy
              ) { choice, isCursor, focus in
                row(choice, selection, actions, isCursor: isCursor, focus: focus)
              }
              .padding(.horizontal, V.Space.xs)
              rule.padding(.horizontal, V.Space.xs)
              if page == .check { confirmation.padding(.horizontal, V.Space.md) }
            }
          }
        }
        .id(page)
        if let message { warning(message) }
        rule
        footer(selection).padding(V.Space.sm)
      } else if let outdated, !invalidated {
        OutdatedVoiceNotice(person: outdated).padding(V.Space.md)
        Spacer()
      } else {
        Spacer()
        Text(message ?? "正在挑选可听的片段…")
          .font(V.Text.body.font).multilineTextAlignment(.center).padding(V.Space.md)
          .runtimeAccessibilityIdentifier("enroll.status", probeLabel: message)
        Spacer()
      }
    }
    .foregroundStyle(V.Color.ink)
    .background(V.Color.panel)
    // 嵌入时由登记区先接 Esc，避免外层详情直接丢掉已选片段。
    .focusable(panel.embedded, interactions: .edit)
    .focused($focused)
    .onAppear {
      if let navigation = panel.navigation {
        navigation.enrollmentEscape = escape
        focused = true
      }
    }
    .onReceive(escape) { goBack() }
    .onFieldEscape(goBack)
    .disabled(save != nil || completed)
    .task { await load() }
    .onChange(of: busy) { _, now in if now { invalidate() } }
    .onReceive(NotificationCenter.default.publisher(for: VoiceprintStore.assignmentsChanged)
      .receive(on: DispatchQueue.main)) { note in
      if (note.object as? UUID).map({ $0 == panel.context.meetingID }) ?? true { invalidate() }
    }
    .onReceive(NotificationCenter.default.publisher(for: RosterStore.didChange)
      .receive(on: DispatchQueue.main)) { _ in invalidate() }
    .onReceive(NotificationCenter.default.publisher(for: VoiceprintStore.didChange)
      .receive(on: DispatchQueue.main)) { _ in
        // 自己提交的通知早于 confirm 返回。提交时由核心在写入锁内核对代次。
        if save == nil && !completed { invalidate() }
      }
    .onDisappear {
      if panel.navigation?.enrollmentEscape === escape { panel.navigation?.enrollmentEscape = nil }
      invalidate()
    }
  }

  private var rule: some View { Rectangle().fill(V.Color.rule).frame(height: V.Size.controlRuleWidth) }

  private func heading(_ batch: EnrollmentSelection) -> some View {
    VStack(alignment: .leading, spacing: V.Space.s2xs) {
      HStack(spacing: V.Space.xs) {
        Text(batch.nickname).font(V.Text.strong.font).lineLimit(2).help(batch.nickname)
        if panel.sharedName {
          Text(panel.context.label).font(V.Text.meta.font).foregroundStyle(V.Color.ink2).fixedSize()
        }
      }
      if page == .check {
        let summary = "已选 \(batch.selected.count) 段"
        Text(summary)
          .font(V.Text.meta.font).foregroundStyle(V.Color.ink2).fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("enroll.summary", probeLabel: summary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, V.Space.md).padding(.vertical, V.Space.sm)
  }

  private func times(_ clip: Clip) -> (from: String, to: String) {
    func stamp(_ value: Double) -> String {
      let frames = Int((value * 16_000).rounded())
      let seconds = frames / 16_000
      let prefix = seconds < 3600 ? "" : String(format: "%02d:", seconds / 3600)
      let fraction = String(format: "%07d", (frames % 16_000) * 625)
        .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
      return prefix + String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60) +
        (fraction.isEmpty ? "" : "." + fraction)
    }
    return (stamp(clip.range.lowerBound), stamp(clip.range.upperBound))
  }

  private func actions(_ batch: EnrollmentSelection) -> ListenActions<Choice> {
    ListenActions(
      isEnabled: { !invalidated && save == nil && !completed },
      lineKey: { panel.line($0.clip.lineIndex)?.overrideKey },
      look: { if let line = panel.line($0.clip.lineIndex) { panel.look(line) } },
      play: { listen($0, batch) },
      stop: { player.stop() },
      blocked: { _ in nil },
      enter: { if page == .pick { toggle($0.clip) } },
      words: { panel.line($0.clip.lineIndex)?.text ?? "" })
  }

  /// 勾选框决定用不用这段，听和看都不改它。
  private func row(
    _ choice: Choice, _ batch: EnrollmentSelection, _ actions: ListenActions<Choice>, isCursor: Bool,
    focus: @escaping () -> Void
  ) -> some View {
    let clip = choice.clip
    let isTicked = batch.selected.contains { $0.id == clip.id }
    let isFull = !isTicked && batch.selected.count >= 3
    let (from, to) = times(clip)
    let text = panel.line(clip.lineIndex)?.text ?? ""
    let place = "\(clip.lineIndex).\(clip.range.lowerBound)"
    return ListenRow(
      item: choice,
      look: .init(
        identifier: "enroll.row.\(place)", time: from + "–" + to, spoken: "\(from) 到 \(to)，\(text)",
        text: NSAttributedString(
          string: text,
          attributes: [.font: NSFont.systemFont(ofSize: V.Text.body.size), .foregroundColor: NSColor(V.Color.content)]),
        lineLimit: 2),
      pick: pick, actions: actions, isCursor: isCursor, focus: focus,
      leading: {
        if page == .pick {
          Button {
            focus()
            toggle(clip)
          } label: {
            V1CheckboxMark(isOn: isTicked).contentShape(Rectangle())
          }
          .buttonStyle(V1PlainButtonStyle())
          .focusable(false)
          .disabled(isFull)
          // 置灰的控件收不到悬停提示，盖一层透明的来收。
          .overlay { if isFull { Color.clear.contentShape(Rectangle()).help("最多选 3 段") } }
          .accessibilityHint(isFull ? "最多选 3 段" : "")
          .accessibilityLabel("选用 \(from) 到 \(to)")
          .accessibilityAddTraits(isTicked ? .isSelected : [])
          .runtimeAccessibilityIdentifier("enroll.tick.\(place)", probeLabel: isTicked ? "ticked" : nil)
        }
      },
      trailing: { _ in EmptyView() }, below: { EmptyView() })
  }

  private var confirmation: some View {
    VStack(alignment: .leading, spacing: V.Space.xs) {
      if targets.count > 1 {
        Text("声音档案").font(V.Text.strong.font)
          .runtimeAccessibilityIdentifier("enroll.group")
      }
      ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
        if targets.count > 1 {
          Button { destination = target.id; informed = false } label: {
            HStack(alignment: .firstTextBaseline) {
              Image(systemName: destination == target.id ? "largecircle.fill.circle" : "circle")
              Text(target.name).fixedSize(horizontal: false, vertical: true)
            }
          }.buttonStyle(V1PlainButtonStyle())
            .accessibilityAddTraits(destination == target.id ? .isSelected : [])
            .runtimeAccessibilityIdentifier("enroll.target.\(index)", probeLabel: target.name)
        } else {
          Text(target.name).runtimeAccessibilityIdentifier("enroll.only", probeLabel: target.name)
        }
        if target.id == destination, case .existing = target.id, target.replaces {
          let notice = "替换本场样本"
          Text(notice).foregroundStyle(V.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("enroll.replaces", probeLabel: notice)
        }
      }
      RememberVoiceToggle(selected: $informed, audioAvailable: true)
      Text("只在本机识别")
        .font(V.Text.meta.font).foregroundStyle(V.Color.ink2)
    }.font(V.Text.label.font).padding(.vertical, V.Space.sm)
  }

  private func warning(_ text: String) -> some View {
    Text(text).font(V.Text.meta.font).foregroundStyle(V.Color.warn)
      .fixedSize(horizontal: false, vertical: true).padding(V.Space.xs)
      .runtimeAccessibilityIdentifier("enroll.error", probeLabel: text)
  }

  @ViewBuilder private func footer(_ batch: EnrollmentSelection) -> some View {
    let count = batch.selected.count
    VStack(alignment: .leading, spacing: V.Space.xs) {
      if page == .pick {
        let text = chosen(batch)
        Text(text).font(V.Text.meta.font).foregroundStyle(V.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("enroll.count", probeLabel: text)
      }
      HStack(spacing: V.Space.xs) {
        switch page {
        case .pick:
          Spacer(minLength: 0)
          Button("核对并登记") { change(.check) }.buttonStyle(.v1Primary).disabled(!batch.canConfirm)
            .runtimeAccessibilityIdentifier("enroll.review")
        case .check:
          Button("返回修改") { change(.pick) }.keyboardShortcut(.cancelAction).buttonStyle(.textAction)
          Spacer(minLength: 0)
          let title = if case .existing = destination { "确认更新" } else { "确认登记 \(count) 段" }
          Button(save == nil ? title : "正在登记…") { confirm(batch) }
            .buttonStyle(.v1Primary).disabled(!informed || destination == nil || !batch.canConfirm)
            .runtimeAccessibilityIdentifier("enroll.confirm", probeLabel: title)
        }
      }
    }
  }
}

extension EnrollmentSteps {
  /// 按采样数算，零头舍去：差一点到 6 秒时不能写成已经够了。
  private func chosen(_ batch: EnrollmentSelection) -> String {
    let count = batch.selected.count
    guard count > 0 else { return "已选 0 段" }
    let frames = batch.selected.reduce(0) { $0 + Int((($1.range.upperBound - $1.range.lowerBound) * 16_000).rounded()) }
    let seconds = frames / 16_000
    let short = batch.canConfirm ? "" : "，还差 \(max(1, 6 - seconds)) 秒"
    return "已选 \(count) 段，共 \(seconds) 秒" + short + (count < 3 ? "" : "。最多选 3 段")
  }

  private func load() async {
    guard !busy else { invalidate(); return }
    do {
      let batch = try await panel.prepare()
      let snapshot = try await panel.library.namedSnapshot()
      let names = try await panel.library.displayNames()
      try Task.checkCancellation()
      guard !invalidated else { return }
      let existing = snapshot.profiles.filter {
        !$0.isSelf && !$0.deletionPending && $0.compatible && $0.nickname == batch.nickname
          && (batch.person == nil || $0.id == batch.person)
      }
      var options: [Target] = []
      if batch.person == nil || existing.isEmpty {
        options.append(Target(id: .new, name: "新建声音档案"))
      }
      for profile in existing {
        guard let name = names[profile.id] else { throw VoiceprintStore.Error.stale }
        options.append(Target(id: .existing(profile.id), name: "更新\(name)的声音档案",
          replaces: profile.meetings.contains { $0.meetingID == panel.context.meetingID }))
      }
      targets = options
      destination = options.count == 1 ? options.first?.id : nil
      selection = batch
    } catch {
      guard !Task.isCancelled, !invalidated else { return }
      switch error {
      case EnrollmentSelection.Error.needsName: message = "先填昵称。"
      case EnrollmentSelection.Error.outdated(let person): outdated = person
      case is AcquaintanceEnrollment.Refusal: message = AcquaintanceView.screeningFailure(error)
      case VoiceprintStore.Error.stale: invalidate()
      case MeetingStoreError.audioDeleted: message = "录音已删除，无法记住声音。"
      case VoiceprintFailure.modelIntegrityFailed: message = "本机声音模型不可用，请到设置里下载。"
      default: message = "没记住，请稍后再试。"
      }
    }
  }

  private func change(_ next: Page) {
    player.stop()
    pick.clear()
    informed = false
    message = nil
    page = next
  }

  private var backTitle: String { page == .pick ? "‹ 返回核对" : "‹ 返回选段" }

  private func goBack() {
    guard save == nil, !completed else { return }
    if page == .check { return change(.pick) }
    player.stop()
    panel.back()
  }

  private func toggle(_ clip: Clip) {
    guard let batch = selection else { return }
    if batch.selected.contains(where: { $0.id == clip.id }) {
      selection?.remove(clip.id)
    } else if batch.selected.count < 3 {
      do { try selection?.add(clip.id) } catch { invalidate() }
    }
  }

  private func listen(_ choice: Choice, _ batch: EnrollmentSelection) {
    player.stop()
    guard !invalidated else { return }
    let clip = choice.clip
    message = nil
    // 先登记这一路，正文正在放的会停；正文再开始放时也会停掉这里。
    quote?.playback.beginClip(at: panel.line(clip.lineIndex)?.overrideKey) { [player] in player.stop() }
    player.onChange = { [pick, playback = quote?.playback] active in
      pick.playing = active?.uuidString
      if active == nil { playback?.endClip() }
    }
    player.active = clip.id
    player.task = Task {
      do {
        let preview = try await batch.preview(clip.id)
        try Task.checkCancellation()
        guard player.active == clip.id else { return }
        #if DEBUG
          if let silent = panel.output {
            try silent(preview)
            player.lease = preview.lease
            return
          }
        #endif
        try player.start(preview)
      } catch {
        guard !Task.isCancelled else { return }
        player.stop()
        if case VoiceprintStore.Error.stale = error { invalidate() }
        else { message = "无法播放这段录音。" }
      }
    }
  }

  private func confirm(_ batch: EnrollmentSelection) {
    guard let destination, informed, !invalidated, save == nil, !busy else { return }
    let id: UUID? = if case .existing(let id) = destination { id } else { nil }
    player.stop()
    message = nil
    save = Task {
      defer { save = nil }
      do {
        let saved = try await batch.confirm(addingTo: id)
        guard !Task.isCancelled, !invalidated else { return }
        completed = true
        panel.saved(saved)
      } catch {
        guard !Task.isCancelled else { return }
        if case VoiceprintStore.Error.stale = error { invalidate() }
        else { message = "登记未完成，已保留所选片段。" }
      }
    }
  }

  private func invalidate() {
    player.stop()
    pick.clear()
    save?.cancel()
    invalidated = true
    selection = nil
    page = .pick
    message = "内容已更新，请重新核对发言人"
  }
}

/// 播放核心核对过的 PCM。不能从原话时码重新切录音。
@MainActor @Observable
private final class EnrollmentPlayback {
  var active: UUID? { didSet { if active != oldValue { onChange(active) } } }
  /// 开始和停下都告诉列表和正文。
  @ObservationIgnored var onChange: (UUID?) -> Void = { _ in }
  var task: Task<Void, Never>?
  var lease: MeetingAudioReadLease?
  private var engine: AVAudioEngine?
  private var playbackToken: UUID?

  func stop() {
    playbackToken = nil
    active = nil
    task?.cancel()
    task = nil
    engine?.stop()
    engine = nil
    lease = nil
  }

  func start(_ preview: EnrollmentSelection.Preview) throws {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
      let count = AVAudioFrameCount(exactly: preview.samples.count),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
      let channel = buffer.floatChannelData?[0] else { throw VoiceprintFailure.unavailable }
    buffer.frameLength = count
    channel.update(from: preview.samples, count: Int(count))
    lease = preview.lease
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    try engine.start()
    self.engine = engine
    let token = UUID()
    playbackToken = token
    node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      Task { @MainActor in
        guard self?.playbackToken == token else { return }
        self?.stop()
      }
    }
    node.play()
  }
}

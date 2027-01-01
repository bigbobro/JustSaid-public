import AVFAudio
import JustSaidCore
import SwiftUI

import Combine

struct OutdatedVoiceNotice: View {
  let person: UUID?
  @Environment(RosterPageModel.self) private var roster: RosterPageModel?

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text("这个人的声音是旧版本记的，用不了了。先到名册里忘记声音，再回来勾选。")
        .foregroundStyle(Tokens.V1.Color.ink2)
        .fixedSize(horizontal: false, vertical: true)
      if let person, let roster {
        Button("去名册 ›") { roster.openPeople(selecting: person) }
          .buttonStyle(.textAction)
          .foregroundStyle(Tokens.V1.Color.accent)
          .runtimeAccessibilityIdentifier("voiceprint.outdated.roster")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .runtimeAccessibilityIdentifier("voiceprint.outdated")
  }
}

package struct RememberVoiceToggle: View {
  @Binding var selected: Bool
  let audioAvailable: Bool

  package init(selected: Binding<Bool>, audioAvailable: Bool) {
    _selected = selected
    self.audioAvailable = audioAvailable
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Toggle("记住此人的声音，下次自动识别", isOn: $selected)
        .toggleStyle(VoiceConsentStyle()).disabled(!audioAvailable)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .runtimeAccessibilityIdentifier("voiceprint.remember")
      if !audioAvailable || selected {
        Text(audioAvailable ? "需对方同意" : "录音已删除，无法记住声音。")
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
          .runtimeAccessibilityIdentifier("voiceprint.remember.note")
      }
    }
  }
}

private struct VoiceConsentStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        V1CheckboxMark(isOn: configuration.isOn)
        configuration.label
      }.contentShape(Rectangle())
    }
    .buttonStyle(V1PlainButtonStyle())
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
    }
  }
}

struct AcquaintanceView: View {
  let item: MeetingLibraryItem
  let label: String
  let nickname: String
  /// 昵称是从名册选的那个人。声音记到他身上，不多建一个。
  var person: UUID?
  let meetings: MeetingStore
  var store: VoiceprintStore = .shared
  #if DEBUG
    // 屏外验收只解码选段，不启动音频输出。
    var offlinePreview: ((AVAudioFile, AVAudioFramePosition, AVAudioFrameCount) throws -> Void)?
    var verificationExtractor: VoiceprintExtractor?
  #endif
  /// 同一组推荐里的文字认名建议，放在声音参考上面；调用方只在选中行传入。
  var textSuggestions: AnyView?
  /// 文字建议里可采纳的名字，用于与声音匹配去重。
  var textNames: Set<String> = []
  /// 昵称框有未提交草稿：两种采纳都不能点，免得悄悄盖掉正在输入的名字。
  var draftPending = false
  var openEnrollment: (() -> Void)?
  /// 采纳声音参考，等同明确命名。参数是档案 ID、查看时的档案库代次和当前生效的档案库。
  /// 最后一个参数是查询时冻结的上下文，提交时用同一份复核；验证注入时为 nil。
  /// 最后一个参数只在 DEBUG 显式注入比对结果时为 true，允许无上下文的编号层复核。
  var adoptReference: (@MainActor (UUID, Int, VoiceprintStore, AcquaintanceEnrollment?, Bool) async -> Bool)?
  @State private var selected = false
  @State private var source: AcquaintanceEnrollment?
  @State private var snapshot: VoiceprintSnapshot?
  @State private var displayNames: [UUID: String] = [:]
  @State private var player = VoiceSamplePlayer()
  @State private var save: Task<Void, Never>?
  @State private var message: String?
  /// 勾自动去掉以后，说明结果的那句留着，到重新勾上为止。
  @State private var keepsMessage = false
  @Environment(\.voiceprintTrialBusy) private var busy
  /// 选的这个人的声音是旧版本记的，加不进去。
  @State private var isOutdated = false
  #if DEBUG
    @Environment(\.voiceprintReferenceVerification) private var referenceVerification
  #endif
  @State private var refresh = 0
  @State private var screening = false
  @State private var reference = VoiceprintReferenceState.hidden
  @State private var referenceJob: Task<Void, Never>?
  @State private var referenceToken: UUID?
  @State private var adopting = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      suggestionGroup
      if let openEnrollment {
        RememberVoiceToggle(selected: Binding(get: { false }, set: { if $0 { openEnrollment() } }),
          audioAvailable: item.hasAudio)
          .disabled(isReferenceLoading || busy || adopting || label == "其他人")
      } else {
        enrollment.disabled(isReferenceLoading || busy)
      }
    }
    .disabled(save != nil)
    .task(id: taskKey) {
      stop()
      source = nil
      isOutdated = false
      if !keepsMessage { message = nil }
      guard selected, let fingerprint = item.transcriptFingerprint else { return }
      keepsMessage = false
      message = nil
      guard !busy else { return }
      screening = true
      defer { screening = false }
      do {
        let state = try await store.namedSnapshot()
        guard state.profiles.first(where: { $0.id == person && !$0.deletionPending })?.compatible != false else {
          isOutdated = true
          return
        }
        let names = try await store.displayNames()
        let prepared = try await AcquaintanceEnrollment.prepare(paths: item.paths,
          meetingID: item.meetingID, fingerprint: fingerprint, label: label,
          meetings: meetings, snapshot: state)
        try Task.checkCancellation()
        // 只留能通过质检的段，供用户按需试听并确认。
        let engine: VoiceprintExtractor
        do { engine = try await extractor() } catch { throw TrialFailure.model }
        try Task.checkCancellation()
        let preview = try await prepared.screened(meetings: meetings, store: store, engine: engine)
        try Task.checkCancellation()
        snapshot = state
        displayNames = names
        source = preview
      } catch {
        if !Task.isCancelled { finish(Self.screeningFailure(error)) }
      }
    }
    .onDisappear {
      stop()
      save?.cancel()
      cancelReference()
    }
    .onChange(of: busy) { _, now in if now { cancelAll() } }
    .onChange(of: nickname) { cancelReference() }
    .onChange(of: item.speakerNames[label]) { cancelReference() }
    .onChange(of: item.speakerOverrides) { cancelReference() }
    .onChange(of: item.hasAudio) { cancelAll() }
    .onChange(of: item.excludedRanges) { cancelAll() }
    .onChange(of: item.excludedSpeakers.contains(label)) { cancelAll() }
    .onReceive(NotificationCenter.default.publisher(for: VoiceprintStore.didChange)
      .receive(on: DispatchQueue.main)) { _ in profilesChanged() }
    .onReceive(NotificationCenter.default.publisher(for: VoiceprintStore.assignmentsChanged)
      .receive(on: DispatchQueue.main)) { note in
      guard (note.object as? UUID).map({ $0 == item.meetingID }) ?? true else { return }
      profilesChanged()
    }
  }

  @ViewBuilder private var enrollment: some View {
    RememberVoiceToggle(selected: $selected, audioAvailable: item.hasAudio)
    if selected, isOutdated {
      OutdatedVoiceNotice(person: person)
    }
    if selected, let source, let snapshot {
      HStack(spacing: Tokens.V1.Space.xs) {
        ForEach(source.ranges.indices, id: \.self) { i in
          Button(player.playing == i ? "停止" : "试听 \(i + 1)") { play(source, i) }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("voiceprint.preview.\(i)")
        }
      }
      if nickname.isEmpty {
        Text("先填昵称。")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
      } else {
        Text("这些片段都是\(nickname)一个人的声音吗？")
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
        // 选了人、他已经有声音的，只能加到他那份。
        let owned = person.flatMap { id in snapshot.profiles.first { $0.id == id && !$0.deletionPending } }
        if owned == nil {
          Button("是，记住声音") { confirm(source, id: nil) }.buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("voiceprint.new")
        }
        ForEach(snapshot.profiles.filter { !$0.isSelf && $0.nickname == nickname &&
          !$0.deletionPending && $0.compatible && (person == nil || $0.id == person) }) { profile in
          Button("加到\(displayNames[profile.id] ?? nickname)") {
            confirm(source, id: profile.id)
          }.buttonStyle(.v1Quiet)
            #if DEBUG
            .runtimeAccessibilityIdentifier("voiceprint.add.\(profile.id)")
            #endif
        }
      }
    }
    Group {
      if selected, screening { Text("正在挑选可听的片段…") }
      if let message {
        Text(message).fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("voiceprint.remember.message", probeLabel: message)
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink2)
  }

  private var taskKey: String {
    "\(selected):\(refresh):\(busy):\(person?.uuidString ?? "")"
  }

  private func stop() { player.stop() }

  private func play(_ source: AcquaintanceEnrollment, _ i: Int) {
    let previous = player.playing
    stop()
    guard previous != i else { return }
    do {
      #if DEBUG
        player.offlinePreview = offlinePreview
      #endif
      try player.play(file: AVAudioFile(forReading: source.file), range: source.ranges[i],
        index: i, lease: source.playbackLease(meetings: meetings)) {}
    } catch {
      stop()
      if case .audioDeleted? = error as? MeetingStoreError {
        message = "录音已删除，无法播放。"
        return
      }
      message = "无法播放这段录音。"
    }
  }

  private func confirm(_ source: AcquaintanceEnrollment, id: UUID?) {
    stop()
    save = Task {
      defer { save = nil }
      do {
        let engine = try await extractor()
        // 选了人就记到他身上；只打了字的，正好是名册里唯一一个还没有声音的人，也记给他。
        let silent = id == nil && person == nil ? await store.silentPerson(named: nickname) : nil
        _ = try await source.confirm(
          nickname: nickname, addingTo: id, person: id == nil ? person ?? silent : nil, meetings: meetings,
          store: store, engine: engine)
        finish("已记住声音。")
      } catch { if !Task.isCancelled { finish("没记住，请重新勾选再试。") } }
    }
  }

  /// 记住了或没记住，都去掉勾，只留一句结果。
  private func finish(_ result: String) {
    keepsMessage = true
    message = result
    selected = false
  }

  private func extractor() async throws -> VoiceprintExtractor {
    #if DEBUG
      if let verificationExtractor { return verificationExtractor }
    #endif
    return try await Self.installedExtractor()
  }

  @concurrent private static func installedExtractor() async throws -> VoiceprintExtractor {
    try VoiceprintExtractor.installed()
  }
}

extension AcquaintanceView {
  private enum TrialFailure: Error { case model }

  private var isReferenceLoading: Bool {
    if case .loading = reference { return true }
    return false
  }

  /// 用户按编号主动查看。结果只在内存，任何档案或署名变化都作废。
  private func lookUp() {
    guard !busy, !screening, save == nil else { return }
    stop()
    referenceJob?.cancel()
    let token = UUID()
    referenceToken = token
    reference = .loading
    referenceJob = Task {
      let next: VoiceprintReferenceState
      do { next = .shown(try await referenceSummary()) } catch {
        next = .failed(Self.referenceFailure(error))
      }
      guard referenceToken == token, !Task.isCancelled else { return }
      var shown = next
      if case .shown(var summary) = next {
        summary.token = token
        shown = .shown(summary)
        #if DEBUG
          // 验证可留住这一次展示的采纳动作，收起或重查后再调，核对旧点击不写（第 17 行）。
          if let choice = summary.choice, adoptReference != nil {
            referenceVerification?.exposeAdopt?({ adopt(token: token, choice: choice.id) })
          }
        #endif
      }
      reference = shown
      referenceJob = nil
    }
  }

  private func referenceSummary() async throws -> VoiceprintReferenceSummary {
    #if DEBUG
      let injected = referenceVerification
      let store = injected?.store ?? self.store
    #else
      let store = self.store
    #endif
    let state = try await store.snapshot()
    let result: VoiceprintReference
    let context: AcquaintanceEnrollment?
    #if DEBUG
      if let injected {
        // 验证只替换取音、提取与比对这一段；代次复核与摘要照走下面的产品代码。
        result = try await injected.reference(item.meetingID, label)
        context = nil
      } else {
        let measured = try await measuredReference(store: store, snapshot: state)
        result = measured.0
        context = measured.1
      }
    #else
      let measured = try await measuredReference(store: store, snapshot: state)
      result = measured.0
      context = measured.1
    #endif
    try Task.checkCancellation()
    // 档案在查询期间有变化就作废，不显示旧代次的结果。
    let latest = try await store.namedSnapshot()
    guard latest.generation == state.generation else { throw VoiceprintStore.Error.stale }
    try Task.checkCancellation()
    var summary = VoiceprintReferenceSummary(result, snapshot: latest)
    summary.context = context
    return summary
  }

  /// 文字与声音是同一组推荐，紧挨着昵称框；「记住此人的声音」排在后面。
  private var suggestionGroup: some View {
    let panel: VoiceprintReferencePanel = VoiceprintReferencePanel(
      state: reference,
      available: item.hasAudio && !busy && !screening && save == nil,
      open: lookUp, cancel: cancelReference, hide: cancelReference,
      textNames: textNames, adoptDisabled: draftPending || adopting,
      adopt: adoptAction)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let textSuggestions { textSuggestions }
      panel
    }
    .runtimeAccessibilityIdentifier("transcript.naming.suggestions.\(label)")
  }

  private var adoptAction: (@MainActor (VoiceprintReferenceSummary.Choice, Int) -> Void)? {
    guard adoptReference != nil, case .shown(let summary) = reference, let token = summary.token
    else { return nil }
    return { choice, _ in adopt(token: token, choice: choice.id) }
  }

  private func measuredReference(store: VoiceprintStore, snapshot state: VoiceprintSnapshot)
    async throws -> (VoiceprintReference, AcquaintanceEnrollment)
  {
    guard let fingerprint = item.transcriptFingerprint else { throw VoiceprintStore.Error.stale }
    let preview = try await AcquaintanceEnrollment.prepare(paths: item.paths,
      meetingID: item.meetingID, fingerprint: fingerprint, label: label,
      meetings: meetings, snapshot: state)
    try Task.checkCancellation()
    let engine: VoiceprintExtractor
    do { engine = try await extractor() } catch { throw TrialFailure.model }
    try Task.checkCancellation()
    return try await preview.reference(meetings: meetings, store: store, engine: engine)
  }

  /// 只认当前展示的那一次查询：令牌与匹配 ID 都要相同，否则旧点击直接忽略（第 17 行）。
  /// 提交后只在这次查询仍在展示时收起，不收掉用户新查的结果。
  private func adopt(token: UUID, choice: UUID) {
    guard !adopting, !draftPending, let adoptReference, referenceToken == token,
      case .shown(let summary) = reference, summary.token == token,
      let current = summary.choice, current.id == choice, !current.reserved
    else { return }
    #if DEBUG
      let injected = referenceVerification
      let store = injected?.store ?? self.store
      let uncontexted = injected != nil
    #else
      let store = self.store
      let uncontexted = false
    #endif
    adopting = true
    Task {
      _ = await adoptReference(current.id, summary.generation, store, summary.context, uncontexted)
      adopting = false
      if referenceToken == token { cancelReference() }
    }
  }

  private func cancelReference() {
    referenceToken = nil
    referenceJob?.cancel()
    referenceJob = nil
    reference = .hidden
  }

  private func cancelAll() {
    cancelReference()
    stop()
    if save != nil {
      save?.cancel()
      message = "会议进行中，已取消。"
    }
    selected = false
  }

  private func profilesChanged() {
    cancelReference()
    // 自己保存时不重跑预检；其他变化让试听重新挑段，避免按旧代次确认。
    if selected, save == nil { refresh += 1 }
  }

  private static func referenceFailure(_ error: Error) -> String {
    if error is TrialFailure { return "本机声音模型不可用，请到设置里下载。" }
    if case .referenceOverlap? = error as? AcquaintanceEnrollment.Refusal {
      return "每段都和电脑里的人声重叠，无法比对。"
    }
    if case .noLongSpeech? = error as? AcquaintanceEnrollment.Refusal {
      return "没有一段够长的单独说话，无法比对。"
    }
    if let failure = error as? VoiceprintStore.Error {
      switch failure {
      case .stale: return "内容已变化，请重试。"
      case .invalid: return "本机声音档案需要修复。"
      case .insufficient: break
      }
    }
    if case .audioDeleted? = error as? MeetingStoreError { return "录音已删除，无法比对。" }
    return "暂时无法比对，请稍后重试。"
  }

  static func screeningFailure(_ error: Error) -> String {
    if error is TrialFailure { return "本机声音模型不可用，请到设置里下载。" }
    if let refusal = error as? AcquaintanceEnrollment.Refusal {
      switch refusal {
      case .noLongSpeech: return "没记住：单独说话太短"
      case .referenceOverlap: return "没记住：声音重叠"
      case .unclear: return "没记住：声音不清楚"
      case .mixed: return "没记住：可能混了几个人"
      }
    }
    if case .audioDeleted? = error as? MeetingStoreError { return "录音已删除，无法记住声音。" }
    return "没记住，请稍后再试。"
  }
}

#if DEBUG
  /// 整页人物核对的验证注入：合成库与替代「取音、提取、比对」的闭包。
  struct VoiceprintReferenceVerification {
    var store: VoiceprintStore
    var reference: @Sendable (_ meetingID: UUID, _ label: String) async throws -> VoiceprintReference
    /// 每次展示出可采纳结果时交出「点这一次采纳」的动作，供核对旧点击。
    var exposeAdopt: (@MainActor (_ adopt: @escaping @MainActor () -> Void) -> Void)? = nil
  }

  private struct VoiceprintReferenceVerificationKey: EnvironmentKey {
    static let defaultValue: VoiceprintReferenceVerification? = nil
  }

  extension EnvironmentValues {
    var voiceprintReferenceVerification: VoiceprintReferenceVerification? {
      get { self[VoiceprintReferenceVerificationKey.self] }
      set { self[VoiceprintReferenceVerificationKey.self] = newValue }
    }
  }
#endif

/// 试听中持有原录音的读租约。停止、换一段、关闭时都让旧的播放完成回调失效。
@MainActor @Observable
final class VoiceSamplePlayer {
  typealias Preview = (AVAudioFile, AVAudioFramePosition, AVAudioFrameCount) throws -> Void
  #if DEBUG
    var offlinePreview: Preview?
  #endif
  private var playback: AVAudioEngine?
  private var playbackID: UUID?
  private var lease: MeetingAudioReadLease?
  private(set) var playing: Int?

  func stop() {
    playbackID = nil
    playback?.stop()
    playback = nil
    playing = nil
    lease = nil
  }

  func play(file: AVAudioFile, range: Range<Double>, index: Int, lease: MeetingAudioReadLease,
    completed: @escaping @MainActor @Sendable () -> Void) throws {
    stop()
    self.lease = lease
    do {
      let rate = file.processingFormat.sampleRate
      guard let start = AVAudioFramePosition(exactly: (range.lowerBound * rate).rounded()),
        let count = AVAudioFrameCount(exactly: ((range.upperBound - range.lowerBound) * rate).rounded()),
        count > 0, start <= file.length - Int64(count) else { throw VoiceprintFailure.unavailable }
      #if DEBUG
        if let offlinePreview {
          defer { stop() }
          try offlinePreview(file, start, count)
          completed()
          return
        }
      #endif
      let engine = AVAudioEngine()
      let node = AVAudioPlayerNode()
      engine.attach(node)
      engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
      try engine.start()
      let token = UUID()
      playbackID = token
      playing = index
      playback = engine
      node.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil,
        completionCallbackType: .dataPlayedBack) { _ in
        Task { @MainActor [weak self] in
          guard let self, self.playbackID == token else { return }
          self.stop()
          completed()
        }
      }
      node.play()
    } catch {
      stop()
      throw error
    }
  }
}

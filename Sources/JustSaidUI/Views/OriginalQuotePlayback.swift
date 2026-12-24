import AVFoundation
import JustSaidCore
import SwiftUI

/// 「原话」回听（meeting-recap 票 03）。主线没有会议录音播放器，这里只用系统 AVPlayer 播这场会已有的两路母带：
/// 内存里把 mic.m4a 与 system.m4a 叠成一条组合（两路共用会话零点，与转写同轴），不另存混音，只在点「回听」时起播。
/// 回听在下一处排除内容之前停住；两路是整轨，排除之前同时插话的人仍会被听到（不做声源分离）。
@MainActor
final class OriginalQuotePlayback: ObservableObject {
  enum State: Equatable {
    case idle
    case loading(OriginalQuotePlaybackKey)
    case paused(OriginalQuotePlaybackKey)
    case playing(OriginalQuotePlaybackKey)
    case failed(OriginalQuotePlaybackKey, String)
  }

  @Published private(set) var state: State = .idle
  /// 正在放到哪一秒，给回听条显示。
  @Published private(set) var position: TimeInterval?

  private(set) var duration: TimeInterval = 0
  @Published private(set) var currentLineKey: String?
  @Published var followsPlayback = true

  var displayedPosition: TimeInterval {
    if case .loading(let key) = state { return key.seconds }
    return position ?? 0
  }
  private var timeline: OriginalQuoteTimeline?
  private var sentence: Range<TimeInterval>?
  private var preferredLine: String?
  private var lease: MeetingAudioReadLease?
  private var composition: AVComposition?
  @Published private(set) var wantsPlayback = false
  private var scrubbing = false
  private var player: AVPlayer?
  private var token: UUID?
  private var timeObserver: Any?
  private var endObserver: NSObjectProtocol?
  #if DEBUG
    /// 验证程序静音播放，不占 Shaobo 的扬声器。
    var mutedForVerification = false
    var currentItemForVerification: AVPlayerItem? { player?.currentItem }
  #endif

  /// 这场会有没有能放的录音。只看文件在不在、是不是空的，不解码。
  static func hasRecording(_ paths: MeetingPaths) -> Bool {
    !recordingURLs(paths).isEmpty
  }

  func play(
    _ location: OriginalQuoteLocation, meeting paths: MeetingPaths, importedFormat: String?,
    timeline: OriginalQuoteTimeline, singleSentence: Bool = false, lineKey: String? = nil
  ) {
    stop()
    guard location.canListen, case .located(let allowed) = timeline.locate(seconds: location.seconds),
      allowed.canListen else { return }
    let key = OriginalQuotePlaybackKey(meeting: paths.directory.standardizedFileURL.path, seconds: location.seconds)
    let store = MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
    guard let lease = try? store.acquireAudioReadLease(at: paths) else {
      state = .failed(key, "没有录音，只能看转写")
      return
    }
    self.lease = lease
    self.timeline = timeline
    sentence = singleSentence ? timeline.sentence(at: location.seconds) : nil
    requestFollow()
    preferredLine = lineKey ?? location.lineKey
    wantsPlayback = true
    let urls = Self.recordingURLs(paths)
    let token = UUID()
    self.token = token
    state = .loading(key)
    Task { [weak self] in
      // Even if superseded, protect these files until the asynchronous track reads finish.
      defer { withExtendedLifetime(lease) {} }
      let asset = await Self.composition(urls, importedFormat: importedFormat)
      guard let self, self.token == token else { return }
      guard let asset, asset.duration.seconds.isFinite else { self.fail(key); return }
      self.composition = asset
      self.duration = min(asset.duration.seconds, timeline.duration ?? .infinity)
      self.start(key, location: allowed)
    }
  }

  /// 时间条松手时提交。每次重新取允许窗口，保留暂停意图，包括上一次 seek 尚未完成时。
  func seek(to seconds: TimeInterval) {
    guard let timeline, composition != nil else { return }
    let meeting: String
    switch state {
    case .loading(let key), .playing(let key), .paused(let key): meeting = key.meeting
    default: return
    }
    guard seconds < duration, case .located(let location) = timeline.locate(seconds: seconds, loadedDuration: duration),
      location.canListen else { stop(); return }
    requestFollow()
    if sentence?.contains(seconds) == false { sentence = nil }
    start(.init(meeting: meeting, seconds: seconds), location: location)
  }

  // 拖动只暂时停声音，不能把正在加载或拖动中的状态当成用户的播放意图。
  func beginScrubbing() {
    scrubbing = true
    player?.pause()
  }

  func endScrubbing(at seconds: TimeInterval?) {
    scrubbing = false
    if let seconds { seek(to: seconds) }
    else if wantsPlayback, case .playing = state { player?.play() }
  }

  func pause() {
    wantsPlayback = false
    player?.pause()
    if case .playing(let key) = state { state = .paused(key) }
  }

  func resume() {
    wantsPlayback = true
    if case .paused(let key) = state {
      state = .playing(key)
      if !scrubbing { player?.play() }
    }
  }

  // 只在用户发起定位或恢复跟随时记时。加载完成、seek 落地和进度回调不能覆盖后来的阅读请求。
  private(set) var lastFollowRequest: ContinuousClock.Instant?

  func requestFollow() {
    lastFollowRequest = .now
    if !followsPlayback { followsPlayback = true }
  }

  // 请求在 SwiftUI 更新之前就可能发出，不能用更新时才落地的行替请求当时的旧键作证。
  private var lineSince = ContinuousClock.now

  func overridesFollow(for request: TranscriptJumpRequest, target: String, context: OriginalQuoteContext) -> Bool {
    let key: OriginalQuotePlaybackKey
    switch state {
    case .loading: return true
    case .playing(let active), .paused(let active): key = active
    case .idle, .failed: return false
    }
    guard let version = context.transcriptVersion, version == timeline?.transcriptVersion,
      key.meeting == context.paths.directory.standardizedFileURL.path,
      lineSince <= request.requestedAt, currentLineKey == target else { return true }
    return false
  }

  private func updatePosition(_ seconds: TimeInterval) {
    guard seconds.isFinite else { return }
    let line = timeline?.currentLine(at: seconds, preferred: preferredLine)
    if currentLineKey != line {
      lineSince = .now
      currentLineKey = line
    }
    position = seconds
  }

  private func start(_ key: OriginalQuotePlaybackKey, location: OriginalQuoteLocation) {
    detach()
    currentLineKey = nil
    let end = min(duration, location.listenUntil ?? .infinity, sentence?.upperBound ?? .infinity)
    guard let composition, key.seconds < end else { fail(key); return }
    let token = UUID()
    self.token = token
    state = .loading(key)
    let item = AVPlayerItem(asset: composition)
    item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 1_000_000_000)
    let player = AVPlayer(playerItem: item)
    #if DEBUG
      player.isMuted = mutedForVerification
    #endif
    self.player = player
    endObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
    ) { [weak self] _ in
      // Safety invariant: NotificationCenter delivers on .main. The token rejects stale end notifications.
      MainActor.assumeIsolated {
        guard let self, self.token == token else { return }
        self.stop()
      }
    }
    Task { [weak self] in
      let start = CMTime(seconds: key.seconds, preferredTimescale: 1_000_000_000)
      let landed = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
      guard let self, self.token == token else { return }
      guard landed else { self.fail(key); return }
      self.updatePosition(player.currentTime().seconds)
      self.timeObserver = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
      ) { [weak self] _ in
        // Safety invariant: AVPlayer delivers ticks on .main. The token rejects ticks from a previous seek.
        MainActor.assumeIsolated {
          guard let self, self.token == token, let player = self.player else { return }
          self.updatePosition(player.currentTime().seconds)
        }
      }
      self.state = self.wantsPlayback ? .playing(key) : .paused(key)
      if self.wantsPlayback && !self.scrubbing { player.play() }
    }
  }

  private func fail(_ key: OriginalQuotePlaybackKey) {
    stop()
    state = .failed(key, "这一处没有录音")
  }

  private func detach() {
    token = nil
    if let timeObserver { player?.removeTimeObserver(timeObserver) }
    timeObserver = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    player?.pause()
    player?.currentItem?.cancelPendingSeeks()
    player?.replaceCurrentItem(with: nil)
    player = nil
  }

  func stop() {
    detach()
    scrubbing = false
    composition = nil
    timeline = nil
    lease = nil
    sentence = nil
    preferredLine = nil
    currentLineKey = nil
    duration = 0
    position = nil
    state = .idle
  }

  private static func recordingURLs(_ paths: MeetingPaths) -> [URL] {
    [paths.microphoneAudio, paths.systemAudio].filter { url in
      ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }
  }

  /// 导入的录音一律存成 system.m4a，原始格式另记；按它给 AVFoundation 正确的类型提示。
  private static func mimeType(forImportedFormat format: String?) -> String? {
    switch format {
    case "mp3": "audio/mpeg"
    case "wav": "audio/wav"
    case "aac": "audio/aac"
    default: nil
    }
  }

  private static func composition(_ urls: [URL], importedFormat: String?) async -> AVComposition? {
    let composition = AVMutableComposition()
    for url in urls {
      let options = mimeType(forImportedFormat: importedFormat).map {
        [AVURLAssetOverrideMIMETypeKey: $0]
      }
      let asset = AVURLAsset(url: url, options: options)
      guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
        let range = try? await track.load(.timeRange),
        let lane = composition.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { continue }
      do {
        try lane.insertTimeRange(range, of: track, at: range.start)
      } catch {
        composition.removeTrack(lane)
      }
    }
    return composition.tracks.isEmpty ? nil : composition
  }
}

struct OriginalQuotePlaybackKey: Equatable {
  let meeting: String
  let seconds: TimeInterval
}

/// 「原话」入口需要的这场会的上下文。由详情页挂一次 `.originalQuotePlayback(model:item:)` 注入。
@MainActor
struct OriginalQuoteContext {
  let playback: OriginalQuotePlayback
  let paths: MeetingPaths
  let importedFormat: String?
  /// 用时才建：转写行可能还在后台读，弹层打开那一刻取最新的。
  let timeline: () -> OriginalQuoteTimeline
  let open: (OriginalQuoteLocation) -> Void
  var hasAudio = true
  var transcriptVersion: String?
  var recordedDuration: TimeInterval?
  var isCurrent: () -> Bool = { true }

  func listen(_ line: TranscriptSpeechLine, single: Bool) {
    guard hasAudio, isCurrent() else { return }
    let snapshot = timeline()
    guard case .located(let hit) = snapshot.locate(TranscriptAnchor(timecode: line.timestamp)),
      hit.canListen else { playback.stop(); return }
    playback.play(hit, meeting: paths, importedFormat: importedFormat,
      timeline: snapshot, singleSentence: single, lineKey: line.overrideKey)
  }
}

private struct OriginalQuoteContextKey: EnvironmentKey {
  static let defaultValue: OriginalQuoteContext? = nil
}

extension EnvironmentValues {
  var originalQuoteContext: OriginalQuoteContext? {
    get { self[OriginalQuoteContextKey.self] }
    set { self[OriginalQuoteContextKey.self] = newValue }
  }
}

extension View {
  /// 详情页挂一次：持有本页的回听，换会议或离开详情页立即停；阅读栏顶部显示回听条。
  func originalQuotePlayback(model: MeetingLibraryModel, item: MeetingLibraryItem?) -> some View {
    modifier(OriginalQuotePlaybackHost(model: model, item: item, playback: nil))
  }

  #if DEBUG
    func originalQuotePlayback(
      model: MeetingLibraryModel, item: MeetingLibraryItem?, playback: OriginalQuotePlayback
    ) -> some View {
      modifier(OriginalQuotePlaybackHost(model: model, item: item, playback: playback))
    }
  #endif
}

private struct OriginalQuotePlaybackHost: ViewModifier {
  @ObservedObject var model: MeetingLibraryModel
  let item: MeetingLibraryItem?
  @State private var playback: OriginalQuotePlayback

  init(model: MeetingLibraryModel, item: MeetingLibraryItem?, playback: OriginalQuotePlayback?) {
    self.model = model
    self.item = item
    #if DEBUG
      _playback = State(initialValue: playback ?? model.verificationPlayback ?? OriginalQuotePlayback())
    #else
      _playback = State(initialValue: OriginalQuotePlayback())
    #endif
  }

  private var exclusions: ExclusionPolicy? {
    item.flatMap { model.artifactCache[$0.id]?.transcript.metadata }.map(ExclusionPolicy.init(metadata:))
  }

  func body(content: Content) -> some View {
    content
      .environment(\.originalQuoteContext, item.map { item in
        OriginalQuoteContext(
          playback: playback,
          paths: item.paths,
          importedFormat: model.originalQuoteImportedFormat(for: item),
          timeline: { model.originalQuoteTimeline(for: item) },
          open: { model.openOriginalQuote($0) }, hasAudio: item.hasAudio,
          transcriptVersion: item.transcriptFingerprint,
          recordedDuration: model.artifactCache[item.id]?.transcript.metadata.recordedDuration,
          isCurrent: {
            guard let current = model.selectedItem, current.id == item.id, current.hasAudio,
              current.excludedRanges == item.excludedRanges, current.excludedSpeakers == item.excludedSpeakers,
              current.speakerOverrides == item.speakerOverrides,
              let version = item.transcriptFingerprint, current.transcriptFingerprint == version
            else { return false }
            return model.artifactCache[item.id]?.transcript.transcriptFingerprint == version
          })
      })
      .onChange(of: item?.transcriptFingerprint) { _, _ in playback.stop() }
      .onChange(of: item?.id) { _, _ in playback.stop() }
      // 回听窗口是起放时按当时的排除算的；同一场改了排除就停，加载中的那次也不会再起播。
      .onChange(of: exclusions) { _, _ in playback.stop() }
      .onDisappear { playback.stop() }
  }
}

struct MeetingPlaybackHeader: View {
  @Environment(\.originalQuoteContext) private var context
  let transcript: Bool

  var body: some View {
    if let context {
      OriginalQuotePlayerBar(playback: context.playback, transcript: transcript)
    }
  }
}

struct OriginalQuotePlayerBar: View {
  @ObservedObject var playback: OriginalQuotePlayback
  var transcript = false
  @State private var preview: Double?

  var body: some View {
    if playback.state != .idle {
      HStack(spacing: Tokens.V1.Space.xs) {
        if case .failed(_, let message) = playback.state {
          Text(message)
          Spacer()
        } else if playback.duration > 0 {
          ViewThatFits(in: .horizontal) {
            controls(skips: true)
            controls(skips: false)
          }
        } else {
          ProgressView().controlSize(.small)
          Spacer()
        }
        Button { playback.stop() } label: { Image(systemName: "xmark") }
          .buttonStyle(.v1Quiet)
          .accessibilityLabel("停止回听").help("停止回听")
          .runtimeAccessibilityIdentifier("original-quote.stop")
      }
      .font(Tokens.V1.Text.meta.font)
      .tint(Tokens.V1.Color.accent)
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .frame(height: Tokens.V1.Space.s2xl)
      .background(Tokens.V1.Color.paper2)
      .overlay(alignment: .bottom) {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
      .runtimeAccessibilityIdentifier("original-quote.player")
      .onDisappear { preview = nil }
    }
  }

  private var paused: Bool {
    !playback.wantsPlayback
  }

  private func controls(skips: Bool) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      // 图标左缘和正文对齐，按钮的内边距让到外面。
      if skips { skip(-10).padding(.leading, -Tokens.V1.Space.sm) }
      Button { paused ? playback.resume() : playback.pause() } label: {
        Image(systemName: paused ? "play.fill" : "pause.fill")
          .frame(width: Tokens.V1.Size.control, height: Tokens.V1.Size.control)
          .foregroundStyle(Tokens.V1.Color.accentInk)
          .background(Tokens.V1.Color.accent, in: Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(paused ? "继续回听" : "暂停回听")
      .runtimeAccessibilityIdentifier("playback.toggle")
      if skips { skip(10) }
      Text(ElapsedTime.shortLabel(preview ?? playback.displayedPosition))
        .font(Tokens.V1.Text.timecode.font).fixedSize()
      Slider(value: Binding(
        get: { preview ?? playback.displayedPosition },
        set: { preview = $0 }
      ), in: 0...playback.duration) { editing in
        if editing {
          playback.beginScrubbing()
        } else {
          playback.endScrubbing(at: preview)
          preview = nil
        }
      }
      .frame(minWidth: Tokens.V1.Size.meetingAnchorWidth)
      .accessibilityLabel("回听进度")
      .runtimeAccessibilityIdentifier("playback.timeline")
      Text(ElapsedTime.shortLabel(playback.duration))
        .font(Tokens.V1.Text.timecode.font).fixedSize()
      if transcript {
        Button {
          if playback.followsPlayback { playback.followsPlayback = false }
          else { playback.requestFollow() }
        } label: {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            V1CheckboxMark(isOn: playback.followsPlayback)
            Text("跟随播放")
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityAddTraits(playback.followsPlayback ? .isSelected : [])
        .runtimeAccessibilityIdentifier("playback.follow")
      }
    }
  }

  private func skip(_ offset: Double) -> some View {
    Button {
      playback.seek(to: max(0, playback.displayedPosition + offset))
    } label: { Image(systemName: offset < 0 ? "gobackward.10" : "goforward.10") }
      .buttonStyle(.v1Quiet)
      .accessibilityLabel(offset < 0 ? "后退十秒" : "前进十秒")
      .runtimeAccessibilityIdentifier(offset < 0 ? "playback.backward" : "playback.forward")
  }
}

/// 当前核对的人说过的每一句，点了只听这一句。自己不滚，由所在的滚动区照 `onPlaying` 滚到正在播的那句。
struct SpeakerPlaybackLines: View {
  @Environment(\.originalQuoteContext) private var context
  let lines: [TranscriptSpeechLine]
  /// 和正文句旁按钮同一张权限表，逐句查，不为每一行重扫全场。
  let permissions: OriginalQuoteLinePermissions
  var onPlaying: (String) -> Void = { _ in }

  var body: some View {
    if let context {
      LazyVStack(alignment: .leading, spacing: .zero) {
        ForEach(lines, id: \.overrideKey) { line in
          SpeakerPlaybackRow(context: context, permissions: permissions, line: line)
        }
      }
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.bottom, Tokens.V1.Space.xs)
      // 换句才来一次，不跟着每 0.1 秒的进度走。
      .onReceive(context.playback.$currentLineKey) { key in
        guard let key, lines.contains(where: { $0.overrideKey == key }) else { return }
        onPlaying(key)
      }
    }
  }
}

/// 让 LazyVStack 只为进入视口的发言查回听权限。
private struct SpeakerPlaybackRow: View {
  let context: OriginalQuoteContext
  let permissions: OriginalQuoteLinePermissions
  let line: TranscriptSpeechLine
  @Environment(\.meetingClockUsesHours) private var usesHours
  @State private var isPlaying = false
  @State private var isHovering = false

  var body: some View {
    if let seconds = TranscriptAnchor(timecode: line.timestamp).seconds, permissions.canListenToLine(at: seconds) {
      VStack(alignment: .leading, spacing: .zero) {
        Rectangle().fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
          .padding(.horizontal, Tokens.V1.Space.xs)
        Button { context.listen(line, single: true) } label: {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
            HStack(spacing: Tokens.V1.Space.xs) {
              Image(systemName: isPlaying ? "waveform" : "play.fill")
                .font(Tokens.V1.Text.micro.font)
                .frame(width: Tokens.V1.Space.md)
              Text(MeetingClock.label(timecode: line.timestamp, usesHours: usesHours))
                .font(Tokens.V1.Text.timecode.font)
              Spacer(minLength: .zero)
              Text("只听这句").font(Tokens.V1.Text.meta.font)
            }
            .foregroundStyle(Tokens.V1.Color.accent)
            Text(line.text)
              .font(Tokens.V1.Text.action.font)
              .foregroundStyle(Tokens.V1.Color.content)
              .lineLimit(2)
              .multilineTextAlignment(.leading)
          }
          .padding(Tokens.V1.Space.xs)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            isPlaying ? Tokens.V1.Color.accentSoft : isHovering ? V1SecondaryPanelRowSurface.hoverFill : .clear,
            in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
        .runtimeAccessibilityIdentifier(
          "playback.review.\(line.index)", probeLabel: isPlaying ? "playing" : nil)
      }
      .onReceive(context.playback.$currentLineKey) { isPlaying = $0 == line.overrideKey }
    }
  }
}

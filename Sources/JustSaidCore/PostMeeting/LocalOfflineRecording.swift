import Foundation

/// 自己录的会，准入时两路录音的样子。时长要读文件，先异步量好；锁里只比身份、算规则。
public struct LocalOfflineRecording: Sendable {
  private struct Track: Sendable {
    let audio: LocalOfflineAudio
    /// 读不出是 nil。
    let seconds: TimeInterval?
  }

  /// 有文件的几路。
  private let tracks: [AudioSource: Track]

  public static func probe(at paths: MeetingPaths) async -> Self {
    var tracks: [AudioSource: Track] = [:]
    for source in AudioSource.allCases {
      guard let audio = LocalOfflineAudio(paths, source) else { continue }
      tracks[source] = Track(audio: audio, seconds: ImportAudioReader.seconds(of: paths.audio(of: source)))
    }
    return Self(tracks: tracks)
  }

  /// 两路都还是准入时那份。原来没有、后来才出现的也算变了。
  func matches(_ paths: MeetingPaths) -> Bool {
    AudioSource.allCases.allSatisfy { LocalOfflineAudio(paths, $0) == tracks[$0]?.audio }
  }

  var identities: [LocalOfflineAudio] { AudioSource.allCases.compactMap { tracks[$0]?.audio } }

  /// 这一路能读的录音。
  func file(of source: AudioSource, at paths: MeetingPaths) -> URL? {
    tracks[source]?.seconds == nil ? nil : paths.audio(of: source)
  }

  /// 录音齐不齐，这个回答能不能用(local-retranscription prd 2.4)。
  func rejection(_ metadata: MeetingMetadata, answer: MicrophoneSpeakers) -> PostMeetingStartRejection? {
    guard AudioSource.allCases.allSatisfy({ isComplete($0, metadata) }) else { return .incompleteRecording }
    guard tracks.values.contains(where: { $0.seconds != nil }) else { return .unreadableAudio }
    if answer == .onlyMe, metadata.lostSystemAudio { return .unreliableSystemAudio }
    return nil
  }

  private func isComplete(_ source: AudioSource, _ metadata: MeetingMetadata) -> Bool {
    guard let expected = metadata.expectedAudioDuration(of: source) else { return false }
    // 只录某个 App，而它从头没出过声，这一路本来就不该有。
    guard expected > 0 else { return true }
    // 只算没恢复的。断过又恢复的，录音里已经用静音补足，没有少。
    let gap = CaptureGapSummary(
      captureLegFailures: metadata.captureLegFailures ?? [],
      captureInterruptions: metadata.captureInterruptions ?? [], meetingDurationSeconds: expected
    ).missingGap(for: source == .me ? .microphone : .systemAudio)
    guard let seconds = tracks[source]?.seconds else {
      // 整路没有。资料记着从头坏到尾才放行。录音每满一段落一次盘，坏在第一段里就什么都没留下。
      return (gap?.seconds ?? 0) >= expected - IncrementalM4AWriter.fragmentSeconds
    }
    return expected - seconds - (gap?.seconds ?? 0) <= CompletenessScanner.lateThreshold
  }
}

extension MeetingMetadata {
  /// 电脑里的声音坏过或断过，恢复了也算。缺的那段没有参照，消不了麦克风里的回声。
  var lostSystemAudio: Bool {
    captureLegFailures?.contains { $0.leg == .systemAudio } == true
      || captureInterruptions?.contains { $0.leg == .systemAudio } == true
  }
}

package struct LocalOfflineConfirmation: Sendable {
  package let meetingID: UUID
  package let recording: LocalOfflineRecording
  package let confirmed: String
  package let source: VerifiedTranscriptSource
  package let names: Int
  package let corrections: Int
  package let exclusions: Int
  package let preferred: MicrophoneSpeakers
  package let lostSystemAudio: Bool

  package init(
    meetingID: UUID, recording: LocalOfflineRecording, confirmed: String, source: VerifiedTranscriptSource,
    names: Int, corrections: Int, exclusions: Int, preferred: MicrophoneSpeakers, lostSystemAudio: Bool
  ) {
    self.meetingID = meetingID
    self.recording = recording
    self.confirmed = confirmed
    self.source = source
    self.names = names
    self.corrections = corrections
    self.exclusions = exclusions
    self.preferred = preferred
    self.lostSystemAudio = lostSystemAudio
  }
}

extension MeetingStore {
  @concurrent
  package func localOfflineConfirmation(at paths: MeetingPaths) async throws -> LocalOfflineConfirmation {
    let recording = await LocalOfflineRecording.probe(at: paths)
    var preferred = MicrophoneSpeakers.several
    if let bytes = try? Data(contentsOf: paths.liveTranscript),
      let segments = try? LiveTranscriptRoute.prepare(.live(bytes)).publication.segments
    {
      var total = 0.0, system = 0.0
      for segment in segments {
        let duration = segment.t1 - segment.t0
        total += duration
        if segment.source == .others { system += duration }
      }
      if total > 0 && system * 10 >= total { preferred = .onlyMe }
    }
    return try synchronized {
      let snapshot = try readTranscriptSnapshot(at: paths)
      return try confirmation(for: snapshot, recording: recording, preferred: preferred)
    }
  }

  func confirmation(
    for snapshot: MeetingTranscriptSnapshot, recording: LocalOfflineRecording, preferred: MicrophoneSpeakers
  ) throws -> LocalOfflineConfirmation {
    struct Confirmed: Encodable {
      let meeting: UUID
      let source: TranscriptSource?
      let transcript: String?
      let audio: [LocalOfflineAudio]
      let names: [String: String]
      let markedSelf: [String]
      let corrections: [String: LocalSpeakerNames.Correction]
      let pickedLabels: [String: UUID]
      let pickedLines: [String: UUID]
      /// 没有时不写这个键，原来的确认照旧算数。
      let spans: [String: [SpeakerSpan]]?
      let exclusions: [String]
      let lostSystemAudio: Bool
    }
    let metadata = snapshot.metadata
    let edits = try manualEdits(in: snapshot)
    var names = metadata.speakerNames ?? [:]
    for (label, name) in edits.names { names[label] = name.isEmpty ? nil : name }
    var corrections = (metadata.speakerOverrides ?? [:]).mapValues(LocalSpeakerNames.Correction.text)
    for (line, correction) in edits.corrections {
      corrections[line] = correction == .cleared ? nil : correction
    }
    let spans = edits.spans.filter { !$0.value.isEmpty }
    let value = Confirmed(
      meeting: metadata.id, source: metadata.transcriptSource, transcript: snapshot.transcriptFingerprint,
      audio: recording.identities, names: names, markedSelf: edits.selfLabels.sorted(), corrections: corrections,
      pickedLabels: edits.pickedLabels, pickedLines: edits.pickedLines,
      spans: spans.isEmpty ? nil : spans,
      exclusions: Set(metadata.excludedSpeakers ?? []).sorted(), lostSystemAudio: metadata.lostSystemAudio)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try LocalOfflineConfirmation(
      meetingID: metadata.id, recording: recording, confirmed: MinutesFingerprint.hex(of: encoder.encode(value)),
      source: snapshot.verifiedSource, names: Set(names.keys).union(edits.selfLabels).count,
      corrections: corrections.count + Set(spans.values.joined().map(\.edit)).count, exclusions: value.exclusions.count,
      preferred: preferred, lostSystemAudio: value.lostSystemAudio)
  }
}

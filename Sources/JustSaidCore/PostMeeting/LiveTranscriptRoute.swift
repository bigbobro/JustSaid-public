import Foundation

public enum PostMeetingStartRejection: Error, Equatable, Sendable {
  case meetingChanged
  case notImportedRecording
  case unreadableAudio
  /// 自己录的会，有一路没录全，或还没同步完。
  case incompleteRecording
  /// 电脑里的声音坏过或断过，分不清麦克风里哪些话是对方的，不能选「只有我」。
  case unreliableSystemAudio
  case importedRecording
  case missingLiveEngine
  case unsupportedLiveEngine
  case finalized
  case recording
  case processing
  case pendingCloudRecovery
  case existingTranscript
  case noPendingInput
  case cloudUnavailable
}

public enum PostMeetingStart: Equatable, Sendable {
  case started(UInt64)
  case busy
  case rejected(PostMeetingStartRejection)

  public var didStart: Bool {
    if case .started = self { return true }
    return false
  }
}

public enum LiveTranscriptUnavailable: Error, Equatable, Sendable {
  case invalidData
  case noWords
  case inputsChanged
  /// Synchronous engine rejection at stop (Apple or no engine record). Only the cockpit banner uses it.
  case unsupportedEngine
}

/// Whether a meeting can use its live transcript, as judged by the shared route rules.
public enum LiveTranscriptAvailability: Equatable, Sendable {
  case available
  /// Imported, empty, malformed anywhere (tail included) or no word characters.
  case unusable
  /// Apple engine or no engine record.
  case unsupportedEngine
}

/// Metadata/authority checks are shared by preflight and both locked rechecks.
public enum LiveTranscriptRoute {
  public static func rejection(in snapshot: MeetingTranscriptSnapshot) -> PostMeetingStartRejection? {
    let metadata = snapshot.metadata
    if metadata.importedRecording == true { return .importedRecording }
    if metadata.finalized { return .finalized }
    if metadata.status == .recording { return .recording }
    if PostMeetingRecoveryBinding(metadata: metadata) != nil { return .pendingCloudRecovery }
    if metadata.status == .processing { return .processing }
    guard metadata.liveTranscriber != nil else { return .missingLiveEngine }
    guard supportsEngine(of: metadata) else { return .unsupportedLiveEngine }
    if snapshot.verifiedSource != .noTranscript, snapshot.verifiedSource != .liveTranscript {
      return .existingTranscript
    }
    return nil
  }

  public static func supportsEngine(of metadata: MeetingMetadata) -> Bool {
    guard let engine = metadata.liveTranscriber else { return false }
    return engine.providerID == "qwen3-asr-0.6b" || engine.providerID == "sensevoice-small"
  }

  /// Metadata-only part of availability. nil means the file decides.
  public static func metadataAvailability(_ metadata: MeetingMetadata) -> LiveTranscriptAvailability? {
    if metadata.importedRecording == true { return .unusable }
    return supportsEngine(of: metadata) ? nil : .unsupportedEngine
  }

  /// Full-file check with the publication rules (every line, then echo removal and word check).
  /// Reads nothing itself; callers read the file off the main thread.
  public static func isUsable(_ bytes: Data) -> Bool {
    (try? prepare(.live(bytes))) != nil
  }

  private struct Record: Decodable {
    let t0: TimeInterval
    let t1: TimeInterval
    let source: AudioSource
    let text: String
  }

  package struct Prepared: Sendable {
    let publication: TranscriptPublisher.Prepared
    let fingerprint: String
    let speakerFingerprint: String?
    let speakerFallback: String?
    /// 这次真用上的分人结果。没用上时为 nil，原因在 `speakerFallback`。
    let speakers: LocalSpeakers?
  }

  package static func prepare(
    _ inputs: LocalTranscriptInputs, beforeDecode: (@Sendable () -> Void)? = nil
  ) throws -> Prepared {
    beforeDecode?()
    let bytes = inputs.sentences
    guard !bytes.isEmpty else { throw LiveTranscriptUnavailable.noWords }
    let decoder = JSONDecoder()
    let speakers = SentenceSpeakers(inputs.speakers)
    var occurrences: [AudioSource: [TimeInterval: Int]] = [:]
    // The writer emits one trailing separator. Empty records anywhere else are invalid.
    let records = (bytes.last == 0x0A ? bytes.dropLast() : bytes[...])
    guard !records.isEmpty else { throw LiveTranscriptUnavailable.invalidData }
    let segments = try records.split(separator: 0x0A, omittingEmptySubsequences: false).map {
      line -> NormalizedTranscriptSegment in
      guard
        let record = try? decoder.decode(Record.self, from: Data(line)),
        record.t0.isFinite, record.t1.isFinite, record.t0 >= 0, record.t1 >= record.t0,
        record.text.rangeOfCharacter(from: .newlines) == nil
      else { throw LiveTranscriptUnavailable.invalidData }
      let row = LiveTranscriptRowID(source: record.source, t0: record.t0,
        occurrence: occurrences[record.source, default: [:]][record.t0, default: 0])
      occurrences[record.source, default: [:]][record.t0, default: 0] += 1
      return NormalizedTranscriptSegment(
        t0: record.t0, t1: record.t1,
        speaker: try speakers.speaker(of: row, until: record.t1, microphone: inputs.microphone),
        text: record.text, source: record.source)
    }
    let publication = TranscriptPublisher.prepare(segments)
    guard publication.segments.contains(where: {
      $0.text.rangeOfCharacter(from: .alphanumerics) != nil
    }) else { throw LiveTranscriptUnavailable.noWords }
    let fingerprint = inputs.fingerprint
    return Prepared(
      publication: publication, fingerprint: fingerprint.sentences,
      speakerFingerprint: fingerprint.speakers, speakerFallback: speakers.fallback, speakers: speakers.file)
  }
}

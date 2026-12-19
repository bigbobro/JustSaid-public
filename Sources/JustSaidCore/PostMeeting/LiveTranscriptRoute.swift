import Foundation

public enum PostMeetingStartRejection: Error, Equatable, Sendable {
  case meetingChanged
  case notImportedRecording
  case unreadableAudio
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
    if snapshot.transcriptFingerprint != nil, snapshot.verifiedSource != .liveTranscript {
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
    (try? prepare(bytes)) != nil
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
  }

  /// V1 的编号只从旁路读取。坏表整份降级，不让重复键触发字典构造异常。
  private struct Speakers {
    let timeline: SpeakerTimeline
    var numbers: [Int: Int] = [:]
    var finals: [LiveTranscriptRowID: Int] = [:]

    init?(_ timeline: SpeakerTimeline) {
      guard timeline.version == 1, timeline.coveredUntil >= 0, timeline.frameSeconds > 0,
        timeline.intervals.allSatisfy({
          (0..<8).contains($0.slot) && $0.t0 >= 0 && $0.t1 > $0.t0
        })
      else { return nil }
      self.timeline = timeline
      for entry in timeline.numbers {
        guard (0..<8).contains(entry.slot), (1...8).contains(entry.number),
          numbers[entry.slot] == nil, !numbers.values.contains(entry.number)
        else { return nil }
        numbers[entry.slot] = entry.number
      }
      for label in timeline.finalLabels ?? [] {
        let row = LiveTranscriptRowID(source: .others, t0: label.t0, occurrence: label.occurrence)
        guard label.t0 >= 0, label.occurrence >= 0, numbers.values.contains(label.number),
          finals[row] == nil
        else { return nil }
        finals[row] = label.number
      }
    }

    func number(for row: LiveTranscriptRowID, until end: TimeInterval) -> Int? {
      // 0.20 秒的区间可能在下一批才补回句尾，不能用最终时间线推翻会中的定稿。
      if let number = finals[row] { return number }
      guard case .speaker(let number) = timeline.attribute(from: row.t0, to: end, numbers: numbers)
      else { return nil }
      return number
    }
  }

  package static func prepare(
    _ bytes: Data, speakers: Data? = nil, beforeDecode: (@Sendable () -> Void)? = nil
  ) throws -> Prepared {
    beforeDecode?()
    guard !bytes.isEmpty else { throw LiveTranscriptUnavailable.noWords }
    let decoder = JSONDecoder()
    let timeline = speakers.flatMap { try? decoder.decode(SpeakerTimeline.self, from: $0) }
    let labels = timeline.flatMap(Speakers.init)
    var occurrences: [TimeInterval: Int] = [:]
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
      var segment = NormalizedTranscriptSegment(
        t0: record.t0, t1: record.t1, text: record.text, source: record.source)
      if let labels, record.source == .others {
        let row = LiveTranscriptRowID(
          source: .others, t0: record.t0, occurrence: occurrences[record.t0, default: 0])
        occurrences[record.t0, default: 0] += 1
        if let number = labels.number(for: row, until: record.t1) {
          segment.speaker = "发言人 \(number)"
        }
      }
      return segment
    }
    let publication = TranscriptPublisher.prepare(segments)
    guard publication.segments.contains(where: {
      $0.text.rangeOfCharacter(from: .alphanumerics) != nil
    }) else { throw LiveTranscriptUnavailable.noWords }
    let fallback: String?
    if speakers == nil { fallback = "missing" }
    else if let timeline, timeline.version != 1 { fallback = "unknownVersion" }
    else { fallback = labels == nil ? "invalid" : nil }
    return Prepared(
      publication: publication, fingerprint: MinutesFingerprint.hex(of: bytes),
      speakerFingerprint: speakers.map(MinutesFingerprint.hex), speakerFallback: fallback)
  }
}

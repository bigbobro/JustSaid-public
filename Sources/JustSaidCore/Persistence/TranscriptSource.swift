import Foundation

/// Evidence written at publication, bound by the store to the exact UTF-8 transcript bytes.
public struct TranscriptSource: Codable, Equatable, Sendable {
  public static let liveTranscript = "liveTranscript"
  public static let localOffline = "localOffline"
  public static let cloudBatch = "cloudBatch"

  public let kind: String?
  public let provider: String?
  public let model: String?
  public let jobIDs: [String]?
  public internal(set) var transcriptFingerprint: String?
  public let publishedAt: Date?

  public init(
    kind: String, provider: String? = nil, model: String? = nil, jobIDs: [String]? = nil,
    publishedAt: Date = Date()
  ) {
    self.kind = kind
    self.provider = provider
    self.model = model
    self.jobIDs = kind == Self.cloudBatch ? jobIDs?.sorted() : nil
    self.publishedAt = publishedAt
  }

  public init(from decoder: Decoder) throws {
    // Even a malformed record stays distinguishable from a missing key. An unreadable field
    // provides no evidence about the current transcript and cannot invalidate the whole meeting.
    let container = try? decoder.container(keyedBy: CodingKeys.self)
    kind = try? container?.decode(String.self, forKey: .kind)
    provider = try? container?.decode(String.self, forKey: .provider)
    model = try? container?.decode(String.self, forKey: .model)
    jobIDs = try? container?.decode([String].self, forKey: .jobIDs)
    transcriptFingerprint = try? container?.decode(String.self, forKey: .transcriptFingerprint)
    publishedAt = try? container?.decode(Date.self, forKey: .publishedAt)
  }

  func isReplay(of previous: TranscriptSource?) -> Bool {
    guard let previous, kind == previous.kind,
      transcriptFingerprint == previous.transcriptFingerprint
    else { return false }
    switch kind {
    case Self.liveTranscript, Self.localOffline:
      return true
    case Self.cloudBatch:
      guard let jobIDs, !jobIDs.isEmpty else { return false }
      return jobIDs == previous.jobIDs?.sorted()
    default:
      return false
    }
  }
}

public enum VerifiedTranscriptSource: Equatable, Sendable {
  case noTranscript
  case uncertain
  case liveTranscript
  case localOffline
  case cloudBatch

  public var isLocal: Bool { self == .liveTranscript || self == .localOffline }
}

import Foundation

/// The transcript a generated artifact used, bound to the bytes that actually reached disk.
struct MinutesInputFingerprint: Codable, Equatable, Sendable {
  let transcript: String
  let artifact: String
}

public enum MinutesInputFreshness: Equatable, Sendable {
  case current
  case stale
  case possiblyStale
  case unmarked
}

public enum MinutesArtifact: Sendable {
  case chinese
  case chineseFull
  case english
  case displayedChinese
  case exportedChinese
  case onePager
}

import Foundation

/// The transcript a generated artifact used, bound to the bytes that actually reached disk.
struct MinutesInputFingerprint: Codable, Equatable, Sendable {
  let transcript: String
  let artifact: String
  /// 「未注入署名」标记(local-voiceprint-naming 票 01):这份产物生成时请求里只有会内编号,没有用户填的称呼。
  /// 只是标记,不含名字。票 01 之前生成的产物没有这个键,解码为 nil;会中问答只引用带标记且字节对得上的纪要。
  var speakerNamesWithheld: Bool? = nil
  /// 发请求那一刻被排除的是哪几句（`ExclusionPolicy.excludedLinesFingerprint`），只有指纹，没有原话和名字。
  /// 这个版本以前生成的没有这个键，解码为 nil，不拿来判断；旧版 App 不认识这个键，照样读得出来。
  var excludedLines: String? = nil
  /// 同一刻的排除规则（`ExclusionPolicy.rulesFingerprint`），命令 `justsaid` 靠它判断这份纪要能不能给。
  /// 以前生成的没有这个键，不追填。
  var exclusionRules: String? = nil
  /// 同一刻哪几句当「我」发出去（`ExclusionPolicy.selfLinesFingerprint`），也只有指纹。
  /// 以前生成的没有这个键，不拿来判断。
  var selfLines: String? = nil
  /// 同一刻哪几句、哪几个字归了谁（`ModelAttribution.digest`），也只有指纹。
  /// 以前生成的没有这个键，怎么算见 `ModelAttribution.matches`。
  var attribution: String? = nil
}

public enum MinutesInputFreshness: Equatable, Sendable {
  case current
  case stale
  case possiblyStale
  /// 转写没换，写好以后有些话改了发言人。
  case speakersChanged
  case unmarked
}

/// 转写没换过的一份纪要，发言人变没变由它判断。
package struct MinutesSpeakers: Sendable {
  /// 没变时是 `current`；连依据哪份转写都没记的是 `unmarked`。
  let otherwise: MinutesInputFreshness
  /// 生成时记下的归属摘要。
  var recorded: String? = nil

  /// 昵称库一时读不出来，说不准改没改过，不提示。
  func freshness(in transcript: MeetingTranscriptSnapshot) -> MinutesInputFreshness {
    transcript.localNamesUnavailable || transcript.modelAttribution.matches(recorded) ? otherwise : .speakersChanged
  }
}

public enum MinutesArtifact: Sendable {
  case chinese
  case chineseFull
  case english
  case displayedChinese
  case exportedChinese
  case onePager
}

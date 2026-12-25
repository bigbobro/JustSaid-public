import Foundation

/// 本机转写的失败原因。保留旧版写进 meeting.json 的原文，自己录的会按旧稿是否还在显示。
/// (import-local-transcription I15a–c,Shaobo 2026-12-13 已批)。
/// 每句说清原因、录音有没有受影响、在 App 里能做什么。
/// 会议页只把这几句接在「本机转写没有完成。」后面;别的原因(原始报错、英文系统措辞)一律不显示。
public enum LocalOfflineFailureText {
  public static func isUserFacing(_ reason: String) -> Bool {
    failure(for: reason) != nil
  }

  package static func recorded(_ reason: String, replacing: Bool) -> String? {
    failure(for: reason)?.recordedMessage(replacing: replacing)
  }

  package static func changed(replacing: Bool) -> String {
    LocalOfflineTranscription.Failure.changed.recordedMessage(replacing: replacing)
  }

  private static func failure(for reason: String) -> LocalOfflineTranscription.Failure? {
    LocalOfflineTranscription.Failure.allCases.first {
      $0.errorDescription == reason || $0.recordedMessage(replacing: true) == reason
        || $0.recordedMessage(replacing: false) == reason
    }
  }
}

extension LocalOfflineTranscription.Failure: LocalizedError {
  func recordedMessage(replacing: Bool) -> String {
    switch self {
    case .changed:
      return replacing ? "这场会中途有变化，原转写没有变。可以从「⋯」再转一次。" : "这场会中途有变化，这次没有转写。可以再点「本机转写」。"
    case .pro where !replacing: return "Pro 模型出错了。录音没有受影响，可以再点「本机转写」。"
    case .speakers where !replacing: return "没分出发言人。录音没有受影响，可以再点「本机转写」。"
    case .engine where replacing: return "本机识别模型没有加载成功，原转写没有变。可以从「⋯」再转一次。"
    case .decode where replacing, .echo where replacing: return "这段录音在本机读到一半出错，原转写没有变。可以改用云端精转。"
    case .output where replacing: return "转写结果没能存进这场会议，原转写没有变。可以从「⋯」再转一次。"
    default: return message
    }
  }

  var errorDescription: String? { message }

  private var message: String {
    switch self {
    case .tooShort: return "新转写少了很多内容，原转写没有变。"
    case .changed: return "这场会刚有变化，请重新确认。"
    case .incomplete: return "录音不完整，可能还没同步完。"
    case .engine:
      return "本机识别模型没有加载成功。录音没有受影响，可以再点「本机转写」，或改用云端精转。"
    case .pro:
      return "Pro 模型出错了，原转写没有变。"
    case .speakers:
      return "没分出发言人，原转写没有变。"
    case .decode, .echo:
      return "这段录音在本机读到一半出错。录音没有受影响，可以改用云端精转。"
    case .output:
      return "转写结果没能存进这场会议。录音没有受影响，可以再点「本机转写」。"
    }
  }
}

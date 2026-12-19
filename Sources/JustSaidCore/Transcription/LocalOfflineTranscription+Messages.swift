import Foundation

/// 本机转写失败时写进 `meeting.json` 的原因，会议页「本机转写没有完成。」下面原样显示
/// (import-local-transcription I15a–c,Shaobo 2026-12-13 已批)。
/// 每句说清原因、录音有没有受影响、在 App 里能做什么。
/// 会议页只把这几句接在「本机转写没有完成。」后面;别的原因(原始报错、英文系统措辞)一律不显示。
public enum LocalOfflineFailureText {
  public static func isUserFacing(_ reason: String) -> Bool {
    [LocalOfflineTranscription.Failure.engine, .decode, .output].contains { $0.errorDescription == reason }
  }
}

extension LocalOfflineTranscription.Failure: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .engine:
      return "本机识别模型没有加载成功。录音没有受影响，可以再点「本机转写」，或改用云端精转。"
    case .decode:
      return "这段录音在本机读到一半出错。录音没有受影响，可以改用云端精转。"
    case .output:
      return "转写结果没能存进这场会议。录音没有受影响，可以再点「本机转写」。"
    }
  }
}

import Foundation

/// 只能从模型管理器的就绪快照取得。分离关闭或不可用时不产生计划。
public struct SpeakerDiarizationPlan: Sendable {
  let directory: URL
  let assetRevision: String
}

/// 每次开始时读取一次分离计划。AEC3 默认开，只有验证程序替换回声处理器。
public struct RecordingSessionConfiguration: Sendable {
  public var speakerDiarization: @MainActor @Sendable () -> SpeakerDiarizationPlan?
  public var liveEchoCancellationEnabled: Bool
  public var makeEchoCanceller: @Sendable () -> any AcousticEchoCancelling

  public init(
    liveEchoCancellationEnabled: Bool = true,
    speakerDiarization: @escaping @MainActor @Sendable () -> SpeakerDiarizationPlan? = { nil },
    makeEchoCanceller: @escaping @Sendable () -> any AcousticEchoCancelling = {
      WebRTCEchoCanceller(sampleRateHz: 16_000)
    }
  ) {
    self.liveEchoCancellationEnabled = liveEchoCancellationEnabled
    self.makeEchoCanceller = makeEchoCanceller
    self.speakerDiarization = speakerDiarization
  }
}

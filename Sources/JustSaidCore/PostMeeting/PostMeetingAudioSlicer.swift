import AVFoundation
import CoreMedia
import Foundation

enum PostMeetingAudioSlicerError: LocalizedError {
  case cannotCreateExportSession

  var errorDescription: String? {
    switch self {
    case .cannotCreateExportSession:
      return "分段上传副本无法创建导出会话"
    }
  }
}

/// 把上传副本按时长切段,供日语、韩语会议开自动判语种那一遍逐段提交(见 `BatchDetectionChunk`)。
/// 直通导出,不重新编码,声道数与上传副本相同(双声道会议仍是双声道)。
enum PostMeetingAudioSlicer {
  struct Slice {
    let url: URL
    let offset: TimeInterval
  }

  /// 20 分钟一段:小语种模型转 78 分钟约 12 分钟,一段约 3 分钟,离 13 分钟左右的超时很远。
  static let maximumSliceDuration: TimeInterval = 1_200

  /// 不超过一段的音频返回空数组,由调用方整场提交。失败时删掉已切出的文件再抛错。
  static func slices(
    of sourceURL: URL,
    maximumDuration: TimeInterval = maximumSliceDuration
  ) async throws -> [Slice] {
    let asset = AVURLAsset(url: sourceURL)
    let duration = try await asset.load(.duration).seconds
    guard duration.isFinite, duration > maximumDuration else { return [] }

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("JustSaid-PostMeeting-Uploads", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    var result: [Slice] = []
    do {
      var start: TimeInterval = 0
      while start < duration {
        try Task.checkCancellation()
        let length = min(maximumDuration, duration - start)
        guard
          let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
          )
        else {
          throw PostMeetingAudioSlicerError.cannotCreateExportSession
        }
        session.timeRange = CMTimeRange(
          start: CMTime(seconds: start, preferredTimescale: 1_000),
          duration: CMTime(seconds: length, preferredTimescale: 1_000)
        )
        let outputURL = directory.appendingPathComponent(UUID().uuidString)
          .appendingPathExtension("m4a")
        try await session.export(to: outputURL, as: .m4a)
        result.append(Slice(url: outputURL, offset: start))
        start += maximumDuration
      }
      return result
    } catch {
      for slice in result {
        try? FileManager.default.removeItem(at: slice.url)
      }
      throw error
    }
  }
}

import Foundation

/// 仅用于验证链路。评估票校准后另起版本，不能据此开放匹配。
struct VoiceprintQuality: Sendable {
  static let uncalibratedV1 = VoiceprintQuality()
  let version = "uncalibrated-v1"
  let minimumSeconds = 3.0
  let minimumDays = 3
  let clipSeconds = 6.0
  let edgeSeconds = 0.25
  let minimumMatch: Float = 0.65
  let minimumMargin: Float = 0.15
  let minimumSpeechSeconds = 1.5
  let maximumSilenceFraction = 0.6
  let clippingLevel: Float = 0.99
  let maximumClippedFraction = 0.005
  let maximumCorrelation = 0.8
  let minimumConsistency: Float = 0.65
  let vadThreshold: Float = 0.5
  let vadSilenceSeconds: Float = 0.5
  let vadSpeechSeconds: Float = 0.25

  func check(
    samples: [Float], speechCount: Int, reference: [Float]?, referenceHasSpeech: Bool,
    multipleSpeakers: Bool
  ) throws {
    let clipped = samples.count { abs($0) >= clippingLevel }
    guard Double(clipped) < maximumClippedFraction * Double(samples.count) else {
      throw VoiceprintFailure.clipped
    }
    guard Double(speechCount) >= minimumSpeechSeconds * 16_000 else {
      throw VoiceprintFailure.noSpeech
    }
    guard Double(speechCount) >= (1 - maximumSilenceFraction) * Double(samples.count) else {
      throw VoiceprintFailure.excessSilence
    }
    guard !multipleSpeakers else { throw VoiceprintFailure.inconsistent }
    if let reference, referenceHasSpeech || correlation(samples, reference) >= maximumCorrelation {
      throw VoiceprintFailure.referenceOverlap
    }
  }

  func checkConsistency(_ windows: [[Float]]) throws {
    for (index, a) in windows.enumerated() {
      for b in windows.prefix(index) {
        guard try VoiceprintFusion.cosine(a, b) >= minimumConsistency else {
          throw VoiceprintFailure.inconsistent
        }
      }
    }
  }

  private func correlation(_ a: [Float], _ b: [Float]) -> Double {
    let n = Double(a.count)
    let x = a.reduce(0.0) { $0 + Double($1) } / n
    let y = b.reduce(0.0) { $0 + Double($1) } / n
    var xx = 0.0, yy = 0.0, xy = 0.0
    for (left, right) in zip(a, b) {
      let u = Double(left) - x, v = Double(right) - y
      xx += u * u
      yy += v * v
      xy += u * v
    }
    return xx > 0 && yy > 0 ? abs(xy) / sqrt(xx * yy) : 0
  }
}

/// 会中写上的名字，散会后核对时凭什么退回。没有用真实会议量过，量完另起版本。
/// 单独一个版本：VoiceprintQuality 的版本随档案保存，改了大家登记过的声音会全部失效。
struct VoiceprintKeeping: Sendable {
  static let uncalibratedV1 = VoiceprintKeeping()
  let version = "uncalibrated-keep-v1"
  /// 句子里有一小段和他登记的声音、和本场认出他的句子都不到这么像，就算这一句听着是别人。
  /// 公开的真人朗读上，本人的句子低于它的：选线那批 18/4376，没用过的新人 27/4977，约千分之四到五。
  /// 别人的：86/100，92/97。
  let clearlyOther: Float = 0.35
  /// 听着是别人的句子占到听过的这么多才退回。会越长越容易碰上一两句怪的，不能一句就退。
  let otherShare = 0.05
  /// 人声不满这么多秒就听不出是谁。
  let minimumSoundSeconds = 0.6
}

package enum VoiceprintFailure: Error, Equatable, Sendable {
  case modelIntegrityFailed(assetID: String)
  case unavailable, tooShort, noSpeech, clipped, excessSilence, inconsistent, referenceOverlap
}

package enum VoiceprintFusion {
  static func normalized(_ vector: [Float]) throws -> [Float] {
    let norm = sqrt(vector.reduce(0.0) { $0 + Double($1) * Double($1) })
    guard norm.isFinite, norm > 0 else { throw VoiceprintFailure.unavailable }
    return vector.map { Float(Double($0) / norm) }
  }

  /// 仅返回相似度，不在提取层决定身份。
  package static func cosine(_ lhs: [Float], _ rhs: [Float]) throws -> Float {
    guard lhs.count == rhs.count else { throw VoiceprintFailure.unavailable }
    let a = try normalized(lhs)
    let b = try normalized(rhs)
    let dot = zip(a, b).reduce(0.0) { $0 + Double($1.0) * Double($1.1) }
    return Float(min(1, max(-1, dot)))
  }

  /// 每场先独立求方向，场内段数不改变该场权重。归一化后求和与求平均方向相同。
  package static func fuse(meetings: [[[Float]]]) throws -> [Float] {
    try meanDirection(meetings.map(meanDirection))
  }

  private static func meanDirection(_ vectors: [[Float]]) throws -> [Float] {
    guard let first = vectors.first else { throw VoiceprintFailure.unavailable }
    var sum = [Float](repeating: 0, count: first.count)
    for vector in vectors {
      guard sum.count == vector.count else { throw VoiceprintFailure.unavailable }
      let unit = try normalized(vector)
      for i in sum.indices { sum[i] += unit[i] }
    }
    return try normalized(sum)
  }
}

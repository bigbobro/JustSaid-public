import Accelerate
import Foundation

/// 离线切句：先得到一段段起止（样本位置），再按起止回原录音取声音。放大只用来找人声。
/// 会中的切句在 `LocalOfflineSourceProcessor`，边录边切，不走这里。
enum OfflineSpeechCut {
  /// 找人声前把整份录音的均方根提到 -20 dBFS，门槛随之放低。两个值一起经 8 场公开会议验证。
  static let targetLevel = 0.1
  static let threshold: Float = 0.2

  private static let windowSamples = 512
  private static let idleSamples = 3 * 16_000

  struct Measurement {
    /// 找人声前要放大几倍。只提不降，全静音不放大。
    let gain: Float
    let sampleCount: Int
    /// 原音量下人声频段的能量，0.1 秒一格。一小时 3.6 万格，切长段时不用再留着录音。
    let speechBand: [Float]
  }

  static func measure(_ file: URL) throws -> Measurement {
    let reader = try ImportAudioReader(file: file, primeMethod: .normal)
    var band = SpeechBandMeter()
    var energy = 0.0
    while let samples = try reader.next() {
      energy = samples.reduce(energy) { $0 + Double($1) * Double($1) }
      band.append(samples)
    }
    let level = (energy / Double(reader.sampleCount)).squareRoot()
    let gain = level > 0 && level.isFinite ? Float(max(1, targetLevel / level)) : 1
    return Measurement(gain: gain, sampleCount: reader.sampleCount, speechBand: band.energies)
  }

  /// 有人声的起止，按开始位置排好，首尾相接的并成一段，长短不限。长段再交给 `split`。
  static func ranges(
    in file: URL, gain: Float, vad: any LocalOfflineVoiceActivityDetector, maximumSamples: Int
  ) throws -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    func drain() {
      while !vad.isEmpty() {
        let segment = vad.frontSegment()
        vad.pop()
        let end = segment.start + segment.samples.count
        if let last = ranges.last, segment.start <= last.upperBound {
          ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, end)
        } else {
          ranges.append(segment.start..<end)
        }
      }
    }
    let reader = try ImportAudioReader(file: file, primeMethod: .normal)
    var pending: [Float] = []
    var uncut = 0
    while let samples = try reader.next() {
      pending += samples.map { max(-1, min(1, $0 * gain)) }
      var offset = 0
      while pending.count - offset >= windowSamples {
        vad.acceptWaveform(samples: Array(pending[offset..<offset + windowSamples]))
        offset += windowSamples
        uncut += windowSamples
        // 检测器只缓存两倍上限的声音，不停顿的人会一直不收段。到上限主动收一次，
        // 前后两半首尾相接，在 drain 里并回去。
        // 没人说话时最多记 3 秒，因为检测确认开口时，段的开头已经过去了一会儿。
        if vad.isSpeechDetected() {
          if uncut >= maximumSamples { vad.flush() }
        } else {
          uncut = min(uncut, idleSamples)
        }
        if !vad.isEmpty() {
          drain()
          uncut = 0
        }
      }
      pending.removeFirst(offset)
    }
    if !pending.isEmpty { vad.acceptWaveform(samples: pending) }
    vad.flush()
    drain()
    return ranges
  }

  /// 超过 `maximumSamples` 的段，在最后 6 秒里找人声频段最安静的地方切。
  /// 比最安静处高不到 3 dB 的都算差不多，取最靠后的那个。不超过的原样返回。
  static func split(_ ranges: [Range<Int>], speechBand: [Float], maximumSamples: Int) -> [Range<Int>] {
    let step = SpeechBandMeter.blockSamples
    func energy(at sample: Int) -> Float {
      let block = sample / step
      let around = speechBand[min(max(0, block - 1), speechBand.count - 1)..<min(block + 1, speechBand.count)]
      return around.reduce(0, +) / Float(around.count)
    }
    return ranges.flatMap { range in
      var pieces: [Range<Int>] = []
      var start = range.lowerBound
      while range.upperBound - start > maximumSamples {
        let candidates = stride(from: start + maximumSamples - 60 * step, to: start + maximumSamples, by: step)
          .map { (sample: $0, energy: energy(at: $0)) }
        let quietest = candidates.reduce(Float.infinity) { min($0, $1.energy) }
        // 录音里有 NaN 时比不出大小，到上限切。
        let cut = candidates.last { $0.energy <= quietest * 1.995 }?.sample ?? start + maximumSamples
        pieces.append(start..<cut)
        start = cut
      }
      return pieces + [start..<range.upperBound]
    }
  }
}

/// 逐块算 300 到 3400 Hz 的能量。最后不足 0.1 秒的尾巴不算。
private struct SpeechBandMeter {
  static let blockSamples = 1_600
  private static let size = 2_048

  private(set) var energies: [Float] = []
  private var pending: [Float] = []
  private let transform = try! vDSP.DiscreteFourierTransform(
    count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
  private let window = vDSP.window(
    ofType: Float.self, usingSequence: .hanningDenormalized, count: blockSamples, isHalfWindow: false)
  private let silence = [Float](repeating: 0, count: size)

  mutating func append(_ samples: [Float]) {
    pending += samples
    var offset = 0
    while pending.count - offset >= Self.blockSamples {
      var block = vDSP.multiply(pending[offset..<offset + Self.blockSamples], window)
      block += silence[..<(Self.size - Self.blockSamples)]
      let spectrum = transform.transform(real: block, imaginary: silence)
      let bins = (300 * Self.size / 16_000 + 1)...(3_400 * Self.size / 16_000)
      energies.append(
        vDSP.sumOfSquares(spectrum.real[bins]) + vDSP.sumOfSquares(spectrum.imaginary[bins]) + 1e-12)
      offset += Self.blockSamples
    }
    pending.removeFirst(offset)
  }
}

/// 顺着起止从原录音取声音，不做放大。起止要按开始位置排好，内存只留到当前这一段。
struct OfflineSpeechReader {
  private let reader: ImportAudioReader
  private var buffer: [Float] = []
  private var bufferStart = 0

  init(file: URL) throws {
    reader = try ImportAudioReader(file: file, primeMethod: .normal)
  }

  mutating func samples(in range: Range<Int>) throws -> [Float] {
    while true {
      let passed = min(buffer.count, max(0, range.lowerBound - bufferStart))
      buffer.removeFirst(passed)
      bufferStart += passed
      if bufferStart + buffer.count >= range.upperBound { break }
      guard let next = try reader.next() else { throw LocalOfflineTranscription.Failure.decode }
      buffer += next
    }
    return Array(buffer[(range.lowerBound - bufferStart)..<(range.upperBound - bufferStart)])
  }
}

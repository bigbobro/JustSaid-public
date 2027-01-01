import Foundation
import SherpaOnnxC

/// 一次后台作业持有一个实例。两个 C 句柄只在 actor 内串行使用，段之间不共享流或 VAD 状态。
package actor VoiceprintExtractor {
  package static var runtimeVersion: String { String(cString: SherpaOnnxGetVersionStr()) }
  private let models: VoiceprintModels
  private let quality = VoiceprintQuality.uncalibratedV1

  package init(modelsRoot: URL, catalog: LocalModelAssetCatalog) throws {
    models = try VoiceprintModels(modelsRoot: modelsRoot, catalog: catalog, rules: quality)
  }

  package func extract(
    file: URL, seconds: Range<Double>, reference: URL? = nil, multipleSpeakers: Bool = false
  ) throws -> [Float] {
    let (samples, other) = try readClip(file, seconds, reference)
    return try extract(mono16k: samples, reference: other, multipleSpeakers: multipleSpeakers)
  }

  private func readClip(_ file: URL, _ seconds: Range<Double>, _ reference: URL?) throws
    -> ([Float], [Float]?)
  {
    try Task.checkCancellation()
    guard seconds.lowerBound >= 0,
      let start = Int(exactly: (seconds.lowerBound * 16_000).rounded()),
      let end = Int(exactly: (seconds.upperBound * 16_000).rounded()),
      end - start <= Int32.max
    else { throw VoiceprintFailure.unavailable }
    guard Double(end - start) >= quality.minimumSeconds * 16_000 else {
      throw VoiceprintFailure.tooShort
    }
    let samples = try read(file, range: start..<end, padded: false)
    let other = try reference.map { try read($0, range: start..<end, padded: true) }
    return (samples, other)
  }

  /// 供后台消费者逐段调用。传入已完成的 16 kHz 单声道 Float PCM，参考轨须同起点、同长度。
  package func extract(
    mono16k samples: [Float], reference other: [Float]? = nil, multipleSpeakers: Bool = false
  ) throws -> [Float] {
    let speech = try checkedSpeech(samples, reference: other, multipleSpeakers: multipleSpeakers)
    // 按有效语音等分，防止开头或结尾静音单独形成一个窗口。
    let count = max(2, Int(Double(speech.count) / (quality.minimumSpeechSeconds * 16_000)))
    let windows = try (0..<count).map { index in
      let start = index * speech.count / count
      let end = (index + 1) * speech.count / count
      return try models.embedding(Array(speech[start..<end]))
    }
    try quality.checkConsistency(windows)
    return try models.embedding(speech)
  }

  /// 登记前听一段。没过质检也给出整段的声音，只用来看这一段是不是同一个人，不能拿来登记。
  /// 人声不满最低要求时没有声音可比。
  /// 和电脑里的声音叠在一起的也没有：听到的可能是外放的人。
  func audition(mono16k samples: [Float], reference: [Float]? = nil) throws -> (vector: [Float]?, passed: Bool) {
    do { return (try extract(mono16k: samples, reference: reference), true) }
    catch let failure as VoiceprintFailure {
      switch failure {
      case .unavailable, .modelIntegrityFailed, .referenceOverlap: throw failure
      case .tooShort, .noSpeech, .clipped, .excessSilence, .inconsistent: break
      }
      let speech = try models.voicedSamples(samples)
      guard Double(speech.count) >= quality.minimumSpeechSeconds * 16_000 else { return (nil, false) }
      return (try models.embedding(speech), false)
    }
  }

  /// 过不了质检的一句听着什么样，每 1.5 秒左右一份。只用来看是不是明显换了人，不能拿来认人或登记。
  func sounds(mono16k samples: [Float]) throws -> [[Float]] {
    let speech = try models.voicedSamples(samples)
    guard Double(speech.count) >= VoiceprintKeeping.uncalibratedV1.minimumSoundSeconds * 16_000 else { return [] }
    let count = max(1, Int(Double(speech.count) / (quality.minimumSpeechSeconds * 16_000)))
    return try (0..<count).map { index in
      try models.embedding(Array(speech[(index * speech.count / count)..<((index + 1) * speech.count / count)]))
    }
  }

  /// 一段整个听着什么样，不查前后像不像，也不挑清不清楚。人声太短的没有。只给问「是你吗」用。
  func sound(mono16k samples: [Float]) throws -> SelfVoiceQuestion.Sound? {
    guard !samples.isEmpty else { return nil }
    let speech = try models.voicedSamples(samples)
    guard Double(speech.count) >= SelfVoiceQuestion.v1.minimumPieceSpeech * 16_000 else { return nil }
    return .init(vector: try models.embedding(speech), speech: Double(speech.count) / 16_000)
  }

  /// 去掉静音剩下的人声，不做质检。
  func voiced(mono16k samples: [Float]) throws -> [Float] { try models.voicedSamples(samples) }

  /// 已经去掉静音的声音听着什么样，不做质检。
  func embedding(voiced samples: [Float]) throws -> [Float] { try models.embedding(samples) }

  private func checkedSpeech(
    _ samples: [Float], reference other: [Float]?, multipleSpeakers: Bool
  ) throws -> [Float] {
    try Task.checkCancellation()
    guard samples.count <= Int32.max, samples.allSatisfy(\.isFinite),
      other.map({ $0.count == samples.count && $0.allSatisfy(\.isFinite) }) ?? true
    else { throw VoiceprintFailure.unavailable }
    guard Double(samples.count) >= quality.minimumSeconds * 16_000 else {
      throw VoiceprintFailure.tooShort
    }
    let speech = try models.voicedSamples(samples)
    try quality.check(
      samples: samples, speechCount: speech.count, reference: other,
      referenceHasSpeech: try other.map { try !models.voicedSamples($0).isEmpty } ?? false,
      multipleSpeakers: multipleSpeakers)
    return speech
  }

  private func read(_ file: URL, range: Range<Int>, padded: Bool) throws -> [Float] {
    guard file.isFileURL else { throw VoiceprintFailure.unavailable }
    do {
      var audio = ForwardAudio(file: file)
      guard let samples = try audio.read(range, padded: padded), samples.count == range.count else {
        throw VoiceprintFailure.unavailable
      }
      return samples
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw VoiceprintFailure.unavailable
    }
  }
}

/// 非 Sendable，独占两块 C 资源。随所属提取器释放。
private final class VoiceprintModels {
  private let extractor: OpaquePointer
  private let vad: OpaquePointer

  init(modelsRoot: URL, catalog: LocalModelAssetCatalog, rules: VoiceprintQuality) throws {
    func verified(_ id: String) throws -> URL {
      guard let asset = catalog.assets(forCapabilityID: LocalModelKnownIDs.voiceprint)
        .first(where: { $0.id == id }), let file = asset.installedFiles.first else {
        throw VoiceprintFailure.unavailable
      }
      let url = modelsRoot.appendingPathComponent(file.path)
      do {
        try LocalModelFileIO.requireDirectory(at: modelsRoot)
        try LocalModelFileIO.requireDirectory(at: url.deletingLastPathComponent())
        try LocalModelFileIO.verifyFile(file, at: url)
      } catch LocalModelPrepareError.verificationFailed {
        throw VoiceprintFailure.modelIntegrityFailed(assetID: id)
      } catch {
        throw VoiceprintFailure.unavailable
      }
      return url
    }
    let cam = try verified("campplus-zh-en-advanced")
    let silero = try verified("silero-vad")
    guard let handle = cam.path.withCString({ model in
      "cpu".withCString { cpu in
        var config = SherpaOnnxSpeakerEmbeddingExtractorConfig(
          model: model, num_threads: 1, debug: 0, provider: cpu)
        return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
      }
    })
    else { throw VoiceprintFailure.unavailable }
    guard SherpaOnnxSpeakerEmbeddingExtractorDim(handle) == 192,
      let detector = silero.path.withCString({ model in
        "cpu".withCString { cpu in
          var config = SherpaOnnxVadModelConfig()
          config.silero_vad.model = model
          config.silero_vad.threshold = rules.vadThreshold
          config.silero_vad.min_silence_duration = rules.vadSilenceSeconds
          config.silero_vad.min_speech_duration = rules.vadSpeechSeconds
          config.silero_vad.max_speech_duration = 10
          config.silero_vad.window_size = 512
          config.sample_rate = 16_000
          config.num_threads = 1
          config.provider = cpu
          return SherpaOnnxCreateVoiceActivityDetector(&config, 30)
        }
      })
    else {
      SherpaOnnxDestroySpeakerEmbeddingExtractor(handle)
      throw VoiceprintFailure.unavailable
    }
    extractor = handle
    vad = detector
  }

  deinit {
    SherpaOnnxDestroyVoiceActivityDetector(vad)
    SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor)
  }

  func voicedSamples(_ samples: [Float]) throws -> [Float] {
    SherpaOnnxVoiceActivityDetectorReset(vad)
    var speech: [Float] = []
    try samples.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { throw VoiceprintFailure.tooShort }
      for start in stride(from: 0, to: samples.count, by: 512) {
        try Task.checkCancellation()
        let n = min(512, samples.count - start)
        SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base + start, Int32(n))
        if start + n == samples.count { SherpaOnnxVoiceActivityDetectorFlush(vad) }
        while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
          guard let segment = SherpaOnnxVoiceActivityDetectorFront(vad) else {
            throw VoiceprintFailure.unavailable
          }
          defer { SherpaOnnxDestroySpeechSegment(segment) }
          speech.append(contentsOf: UnsafeBufferPointer(
            start: segment.pointee.samples, count: Int(segment.pointee.n)))
          SherpaOnnxVoiceActivityDetectorPop(vad)
        }
      }
    }
    return speech
  }

  func embedding(_ samples: [Float]) throws -> [Float] {
    try Task.checkCancellation()
    guard let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else {
      throw VoiceprintFailure.unavailable
    }
    defer { SherpaOnnxDestroyOnlineStream(stream) }
    SherpaOnnxOnlineStreamAcceptWaveform(stream, 16_000, samples, Int32(samples.count))
    SherpaOnnxOnlineStreamInputFinished(stream)
    guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) == 1,
      let vector = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream)
    else { throw VoiceprintFailure.unavailable }
    defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(vector) }
    return try VoiceprintFusion.normalized(Array(UnsafeBufferPointer(start: vector, count: 192)))
  }
}

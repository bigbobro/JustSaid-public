import Foundation

/// 会后把同一个编号独自说话的声音合起来认一次，补逐句认名漏掉的句子。
///
/// 做法和数字照 2026-12-29 第四轮实验看结果前冻结的那一份，不调。单独一个版本：
/// VoiceprintQuality 的版本随档案保存，改了大家登记过的声音会全部失效。
struct PooledVoices: Sendable {
  static let v1 = PooledVoices()
  let version = "pooled-v1"
  let minimumPieceSeconds = 1.5
  /// 一段里的人声不满这么多秒，这一段不算。
  let minimumPieceSpeech = 1.0
  /// 每次正好合起来这么长，声纹模型的内存才不涨。攒不满的编号不认。
  let pooledSeconds = 30
  /// 一段和选中的人不到这么像，就算听着是别人。
  let clearlyOther: Float = 0.35
  /// 听着是别人的段占到听过的这么多，这个编号里多半混了人，整号不认。
  let otherShare = 0.05
  var pooledSamples: Int { pooledSeconds * 16_000 }

  /// 从全场均匀挑几段凑满，不够就没有。`speech` 是各段人声的采样数，返回用到的段，按拼接的次序。
  func spread(_ speech: [Int]) -> [Int]? {
    let total = speech.reduce(0, +)
    guard total >= pooledSamples else { return nil }
    let step = max(1, Int(Double(total) / (Double(pooledSamples) * 1.1)))
    var chosen: [Int] = [], have = 0
    for first in 0..<step {
      for index in stride(from: first, to: speech.count, by: step) {
        chosen.append(index)
        have += speech[index]
        if have >= pooledSamples { return chosen }
      }
    }
    return chosen
  }
}

extension VoiceprintRecognition {
  /// 合起来认出的编号。`mixed` 是听的时候避开的混句，之后又多了一句就不能用。
  package struct Pooled: Sendable {
    var labels: [String: UUID] = [:]
    let mixed: Set<String>
  }

  /// 顺着录音听三遍：先数各段有多少人声，再给每个编号取 30 秒比一次，认出人的才逐段查有没有混别人。
  static func pooled(
    prepared: LiveTranscriptRoute.Prepared, source: AudioSource, audio file: URL,
    profiles: [VoiceprintProfile], mixed: Set<String>, engine: any VoiceprintListening
  ) async throws -> Pooled {
    var result = Pooled(mixed: mixed)
    guard !profiles.isEmpty, let timeline = prepared.timeline(of: source, leavingOut: mixed) else { return result }
    let rules = PooledVoices.v1
    let numbers = Dictionary(timeline.numbers.map { ($0.slot, $0.number) }, uniquingKeysWith: { first, _ in first })
    let pieces = SelfVoiceQuestion(minimumPieceSeconds: rules.minimumPieceSeconds).pieces(of: timeline)
      .filter { numbers[$0.slot] != nil }

    var speech: [Int: [(piece: SelfVoiceQuestion.Piece, samples: Int)]] = [:]
    try await listen(pieces, in: file) { piece, samples in
      let count = try await engine.voiced(mono16k: samples).count
      if Double(count) >= rules.minimumPieceSpeech * 16_000 { speech[piece.slot, default: []].append((piece, count)) }
    }

    let chosen = speech.compactMapValues { heard in rules.spread(heard.map(\.samples))?.map { heard[$0].piece } }
    var parts: [SelfVoiceQuestion.Piece: [Float]] = [:]
    try await listen(chosen.values.joined().sorted { $0.seconds.lowerBound < $1.seconds.lowerBound }, in: file) {
      parts[$0] = try await engine.voiced(mono16k: $1)
    }
    var matches: [Int: VoiceprintProfile] = [:]
    for (slot, pieces) in chosen {
      let pool = Array(pieces.flatMap { parts[$0] ?? [] }.prefix(rules.pooledSamples))
      guard pool.count == rules.pooledSamples else { throw VoiceprintFailure.unavailable }
      if case .match(let id) = evaluate([try await engine.embedding(voiced: pool)], profiles: profiles) {
        matches[slot] = profiles.first { $0.id == id && !$0.isSelf }
      }
    }

    var others: [Int: (heard: Int, unlike: Int)] = [:]
    try await listen(speech.filter { matches[$0.key] != nil }.flatMap { $0.value.map(\.piece) }
      .sorted { $0.seconds.lowerBound < $1.seconds.lowerBound }, in: file) { piece, samples in
      guard let profile = matches[piece.slot] else { return }
      let voiced = try await engine.voiced(mono16k: samples)
      guard Double(voiced.count) >= VoiceprintQuality.uncalibratedV1.minimumSpeechSeconds * 16_000 else { return }
      let vector = try await engine.embedding(voiced: voiced)
      others[piece.slot, default: (0, 0)].heard += 1
      if try VoiceprintFusion.cosine(vector, profile.fused) < rules.clearlyOther { others[piece.slot]?.unlike += 1 }
      // 有一段清清楚楚是另一个登记过的人，整号作罢。
      if case .match(let id) = evaluate([vector], profiles: profiles), id != profile.id,
        try await engine.audition(mono16k: samples, reference: nil).passed {
        matches[piece.slot] = nil
      }
    }
    for (slot, profile) in matches {
      let found = others[slot] ?? (0, 0)
      guard let number = numbers[slot], found.unlike == 0 || Double(found.unlike) < rules.otherShare * Double(found.heard) else { continue }
      result.labels[SentenceSpeaker.number(number).label] = profile.id
    }
    return result
  }

  /// 顺着录音读各段。录音比分人记录短的那几段不要。
  private static func listen(
    _ pieces: [SelfVoiceQuestion.Piece], in file: URL,
    _ hear: (SelfVoiceQuestion.Piece, [Float]) async throws -> Void
  ) async throws {
    var audio = ForwardAudio(file: file)
    for piece in pieces {
      try Task.checkCancellation()
      let range = Int(piece.seconds.lowerBound * 16_000)..<Int(piece.seconds.upperBound * 16_000)
      guard let samples = try audio.read(range), !samples.isEmpty else { continue }
      try await hear(piece, samples)
    }
  }
}

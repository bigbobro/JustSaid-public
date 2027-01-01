import Foundation
import OSLog

/// Route output on the meeting's time axis, before shared sorting, echo removal and numbering.
package struct NormalizedTranscriptSegment: EchoDeduplicatableSegment, Sendable {
  let t0: TimeInterval
  let t1: TimeInterval
  var speaker: String
  var speakerCluster: SpeakerCluster?
  let text: String
  let source: AudioSource
  let volumeDB: Double?
  let gender: SpeakerGender?

  /// `source` 只说来自哪一路，是谁由调用方给，不从来源猜。
  package init(
    t0: TimeInterval, t1: TimeInterval, speaker: SentenceSpeaker, text: String, source: AudioSource
  ) {
    self.init(
      t0: t0, t1: t1, speaker: speaker.label, speakerCluster: nil, text: text,
      source: source, volumeDB: nil, gender: nil)
  }

  init(
    t0: TimeInterval, t1: TimeInterval, speaker: String, speakerCluster: SpeakerCluster?,
    text: String, source: AudioSource, volumeDB: Double?, gender: SpeakerGender?
  ) {
    self.t0 = t0
    self.t1 = t1
    self.speaker = speaker
    self.speakerCluster = speakerCluster
    self.text = text
    self.source = source
    self.volumeDB = volumeDB
    self.gender = gender
  }

  package func replacingEchoText(with text: String) -> NormalizedTranscriptSegment {
    NormalizedTranscriptSegment(
      t0: t0,
      t1: t1,
      speaker: speaker,
      speakerCluster: speakerCluster,
      text: text,
      source: source,
      volumeDB: volumeDB,
      gender: gender
    )
  }
}

/// 每轮最多一个任务占用各 upload.source 槽，恢复路径也由这两个持久化槽重建。
/// source 缺失是独立编号域；不能先按上传槽兜底，再与明确声道的同号 speaker 合并。
struct SpeakerCluster: Hashable, Sendable {
  let requestSource: AudioSource
  let declaredSource: AudioSource?
  let rawSpeaker: String

  var orderingKey: [String] {
    [requestSource.rawValue, declaredSource?.rawValue ?? "", rawSpeaker]
  }

  /// 编号域里去掉 speaker 的部分:同一请求的同一声道。尾巴只在这个范围内归并。
  var channel: SpeakerChannel {
    SpeakerChannel(requestSource: requestSource, declaredSource: declaredSource)
  }
}

struct SpeakerChannel: Hashable, Sendable {
  let requestSource: AudioSource
  let declaredSource: AudioSource?
}

/// Writes transcript artifacts. Each route owns any model work that follows publication.
package enum TranscriptPublisher {
  struct Prepared: Sendable {
    let segments: [NormalizedTranscriptSegment]
    let content: String
    let channelStats: [String: SpeakerChannelStats]
    let acousticObservations: [String: [SpeakerAcousticObservation]]
    let dropped: Int
    let trimmed: Int
  }

  /// `commit`：普通云端任务在这里核对归属，和写入同一把锁。
  package static func publish(
    _ segments: [NormalizedTranscriptSegment],
    source: TranscriptSource,
    at paths: MeetingPaths,
    meetingStore: MeetingStore,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    committing commit: (() throws -> MeetingMetadata) throws -> MeetingMetadata = { try $0() },
    diagnosticLedger: DiagnosticEventLedger = .shared
  ) throws -> Int {
    let clock = ContinuousClock()
    let started = clock.now
    let prepared = prepare(segments)
    let metadata = try commit {
      try write(prepared, source: source, at: paths, meetingStore: meetingStore, ifCurrentRecovery: expected)
    }
    finishPublication(
      prepared, source: source, at: paths, meetingStore: meetingStore, meetingID: metadata.id,
      started: started, diagnosticLedger: diagnosticLedger)
    return prepared.segments.count
  }

  static func write(
    _ prepared: Prepared,
    source: TranscriptSource,
    at paths: MeetingPaths,
    meetingStore: MeetingStore,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    // 一次加锁写完。中途放开，后面几笔会落到刚换上来的另一单上。
    try meetingStore.synchronized {
      try meetingStore.publishTranscript(
        prepared.content, source: source, at: paths, ifCurrentRecovery: expected)
      try meetingStore.recordSpeakerChannelStats(
        prepared.channelStats, at: paths, ifCurrentRecovery: expected)
      let metadata = try meetingStore.recordSpeakerAcousticObservations(
        prepared.acousticObservations, at: paths, ifCurrentRecovery: expected)
      try meetingStore.markQuickDraftTranscriptReady(at: paths, ifCurrentRecovery: expected)
      return metadata
    }
  }

  static func finishPublication(
    _ prepared: Prepared, source: TranscriptSource, at paths: MeetingPaths,
    meetingStore: MeetingStore, meetingID: UUID, started: ContinuousClock.Instant,
    diagnosticLedger: DiagnosticEventLedger = .shared
  ) {
    // Once the authoritative transcript is present, refresh the earlier capture-only snapshot.
    _ = CompletenessScanner().scan(paths: paths, meetingStore: meetingStore)
    let elapsed = started.duration(to: .now).components
    diagnosticLedger.append(
      event: "postMeeting.transcriptPublished", source: "TranscriptPublisher",
      fields: .init(
        origin: source.kind, meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: meetingID),
        latencyMs: Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000),
        droppedCount: prepared.dropped, trimmedCount: prepared.trimmed,
        segmentCount: prepared.segments.count, characterCount: prepared.content.count))
  }

  static func prepare(_ segments: [NormalizedTranscriptSegment]) -> Prepared {
    let combined = segments.sorted {
      if $0.t0 != $1.t0 {
        return $0.t0 < $1.t0
      }
      if $0.t1 != $1.t1 {
        return $0.t1 < $1.t1
      }
      return $0.speaker < $1.speaker
    }
    // 不戴耳机时麦克风把对方语音一起录了进去，权威转写会整篇双份并把对方的话记成「我」。
    let deduplicated = EchoDeduplicator.removeEcho(
      from: combined,
      isMicrophone: { $0.source == .me },
      start: { $0.t0 },
      end: { $0.t1 },
      text: { $0.text }
    )
    if deduplicated.droppedCount > 0 {
      EchoDeduplicator.logger.info(
        "权威转写去掉 \(deduplicated.droppedCount, privacy: .public) 条麦克风回声片段"
      )
    }
    let folded = foldSpeakerTails(deduplicated.segments)
    // 编号只在本次结果内有效。为首次出现完全并列的簇加确定性排序，避免异步任务
    // 完成顺序改变标签；这份排序只分配标签，实际输出仍用上面原有的保留行顺序。
    let labelOrder = folded.sorted {
      if $0.t0 != $1.t0 { return $0.t0 < $1.t0 }
      if $0.t1 != $1.t1 { return $0.t1 < $1.t1 }
      if $0.speaker != $1.speaker { return $0.speaker < $1.speaker }
      return ($0.speakerCluster?.orderingKey ?? []).lexicographicallyPrecedes(
        $1.speakerCluster?.orderingKey ?? [])
    }
    var labels: [SpeakerCluster: String] = [:]
    for segment in labelOrder {
      if let cluster = segment.speakerCluster, labels[cluster] == nil {
        labels[cluster] = "发言人 \(labels.count + 1)"
      }
    }
    let numbered = folded.map { segment in
      var result = segment
      if let cluster = segment.speakerCluster, let label = labels[cluster] {
        result.speaker = label
      }
      return result
    }
    return Prepared(
      segments: numbered, content: transcriptContent(numbered),
      channelStats: speakerChannelStats(numbered),
      acousticObservations: speakerAcousticObservations(numbered),
      dropped: deduplicated.droppedCount, trimmed: deduplicated.trimmedCount)
  }

  /// B4:火山分群常在一个声道的主说话人旁边拆出只有「嗯」「对」「好的」的尾巴簇,
  /// 三个人的会精转回来显示五六个人。Shaobo 本机最近 15 场会议里,多出来的标签几乎
  /// 都是这种尾巴(总字数个位数到几十、平均每句不到 6 个字),10-07 那场他手动排除的
  /// 正好是两个尾巴。这里把尾巴并进**同一请求同一声道**里时间最近的成形说话人:
  /// - 尾巴:实义字 ≤ 20,或 ≤ 80 且平均每句 ≤ 6 字(只说一句完整话的人不算);
  /// - 只在声道里有成形的人(某簇 ≥ 200 字)且尾巴不到该声道字数一成时才并,
  ///   小会或只有几句话的录音保持供应商原样;
  /// - 不跨声道:麦克风的尾巴不会并进远端,反之亦然;正文、时间一字不动。
  /// 并错的代价是一两个语气词挂到邻座名下,远小于凭空多出一个要认名的人。
  ///
  /// 应声簇:通话越长,一个人的「嗯」「对」「是啊」越多,会越过尾巴的 80 字和一成上限。
  /// 2026-10-16 一场 22 分钟的两人外放通话,我方 90 句应声(219 字,平均每句 2.4 字,
  /// 77% 的句子是纯附和,声纹与我方主簇同一人)占麦克风一路 11.4%,精转出第三位发言人。
  /// 至少 20 句、平均每句 ≤ 6 字、且至少三分之二的句子只是附和词(`Backchannel`)的簇,
  /// 不受这两条上限限制;它字数再多也不算成形说话人,声道里得有别人才并。只看字数不够:
  /// Shaobo 本机最近 48 场会里有几簇平均每句 4.5–5.8 字、每句 1–2 秒,可能是说话简短的
  /// 真人;正常说话的人纯附和句只占一到两成。过半也不够:一场 6 人会议的麦克风一路有一簇
  /// 纯附和句 52%,分不清是不是同屋的另一位;能认定是应声的簇在 77%–85%。
  private static func foldSpeakerTails(
    _ segments: [NormalizedTranscriptSegment]
  ) -> [NormalizedTranscriptSegment] {
    var characters: [SpeakerCluster: Int] = [:]
    var lines: [SpeakerCluster: Int] = [:]
    var backchannelLines: [SpeakerCluster: Int] = [:]
    var channelCharacters: [SpeakerChannel: Int] = [:]
    for segment in segments {
      guard let cluster = segment.speakerCluster else { continue }
      let count = meaningfulCharacterCount(segment.text)
      characters[cluster, default: 0] += count
      lines[cluster, default: 0] += 1
      if Backchannel.consistsOfTokens(segment.text) {
        backchannelLines[cluster, default: 0] += 1
      }
      channelCharacters[cluster.channel, default: 0] += count
    }
    let interjections = Set(
      characters.compactMap { cluster, count -> SpeakerCluster? in
        let lineCount = lines[cluster] ?? 1
        guard
          lineCount >= interjectionMinimumLines,
          count <= tailMaximumCharactersPerLine * lineCount,
          (backchannelLines[cluster] ?? 0) * 3 >= lineCount * 2
        else { return nil }
        return cluster
      })
    let anchoredChannels = Set(
      characters.filter {
        $0.value >= tailAnchorMinimumCharacters && !interjections.contains($0.key)
      }.keys.map(\.channel))
    let tails = Set(
      characters.compactMap { cluster, count -> SpeakerCluster? in
        let lineCount = lines[cluster] ?? 1
        let fragmentary =
          count <= tailMaximumCharacters
          || (count <= tailMaximumShortCharacters
            && count <= tailMaximumCharactersPerLine * lineCount)
        guard
          anchoredChannels.contains(cluster.channel),
          interjections.contains(cluster)
            || (fragmentary && count * 10 <= channelCharacters[cluster.channel] ?? 0)
        else { return nil }
        return cluster
      })
    guard !tails.isEmpty else { return segments }
    var anchors: [SpeakerChannel: [(midpoint: TimeInterval, cluster: SpeakerCluster)]] = [:]
    for segment in segments {
      guard let cluster = segment.speakerCluster, !tails.contains(cluster) else { continue }
      anchors[cluster.channel, default: []].append(
        (midpoint: (segment.t0 + segment.t1) / 2, cluster: cluster))
    }
    return segments.map { segment in
      guard
        let cluster = segment.speakerCluster, tails.contains(cluster),
        let candidates = anchors[cluster.channel]
      else { return segment }
      let midpoint = (segment.t0 + segment.t1) / 2
      // min(by:) 取第一个最小值:等距时归前一个人,结果不随字典顺序变。
      guard
        let nearest = candidates.min(by: {
          abs($0.midpoint - midpoint) < abs($1.midpoint - midpoint)
        })
      else { return segment }
      var result = segment
      result.speakerCluster = nearest.cluster
      return result
    }
  }

  private static let tailMaximumCharacters = 20
  private static let tailMaximumShortCharacters = 80
  private static let tailMaximumCharactersPerLine = 6
  private static let tailAnchorMinimumCharacters = 200
  private static let interjectionMinimumLines = 20

  /// 字母与数字(含汉字)计数,标点和空白不算。
  private static func meaningfulCharacterCount(_ text: String) -> Int {
    text.unicodeScalars.reduce(into: 0) { count, scalar in
      if CharacterSet.alphanumerics.contains(scalar) { count += 1 }
    }
  }

  /// 只统计去回声后的权威段落；否则麦克风回声会把远端说话人误报成「混合来源」。
  private static func speakerChannelStats(
    _ segments: [NormalizedTranscriptSegment]
  ) -> [String: SpeakerChannelStats] {
    var result: [String: SpeakerChannelStats] = [:]
    for segment in segments {
      let duration = segment.t1 - segment.t0
      guard duration.isFinite, duration > 0 else { continue }
      let current =
        result[segment.speaker]
        ?? SpeakerChannelStats(
          microphoneDurationSeconds: 0,
          systemAudioDurationSeconds: 0
        )
      result[segment.speaker] = SpeakerChannelStats(
        microphoneDurationSeconds: current.microphoneDurationSeconds
          + (segment.source == .me ? duration : 0),
        systemAudioDurationSeconds: current.systemAudioDurationSeconds
          + (segment.source == .others ? duration : 0)
      )
    }
    return result
  }

  /// 只收去回声后的句级观测，键与 transcript.md 使用同一个规范化标签。
  /// volume 取整瘦身；无有效 volume/gender 的段不入 meeting.json。
  private static func speakerAcousticObservations(
    _ segments: [NormalizedTranscriptSegment]
  ) -> [String: [SpeakerAcousticObservation]] {
    var result: [String: [SpeakerAcousticObservation]] = [:]
    for segment in segments {
      // Int(exactly:) 同时挡掉 NaN/Inf 与超出 Int 表示范围的野值;
      // 手写 `<= Double(Int.max)` 会在恰好 2^63 处放行并触发转换 trap。
      let roundedVolume = segment.volumeDB.flatMap { Int(exactly: $0.rounded()) }
      guard roundedVolume != nil || segment.gender != nil else { continue }
      result[segment.speaker, default: []].append(
        SpeakerAcousticObservation(
          t0: segment.t0,
          t1: segment.t1,
          source: segment.source,
          volumeDB: roundedVolume,
          gender: segment.gender
        )
      )
    }
    return result
  }

  private static func transcriptContent(
    _ segments: [NormalizedTranscriptSegment]
  ) -> String {
    segments.map {
      "[\(elapsedLabel($0.t0))] \($0.speaker)：\($0.text)"
    }.joined(separator: "\n") + (segments.isEmpty ? "" : "\n")
  }

  static func elapsedLabel(_ seconds: TimeInterval) -> String {
    let elapsed = max(0, seconds.rounded(.down))
    guard let total = Int(exactly: elapsed) else {
      let withinHour = Int(elapsed.truncatingRemainder(dividingBy: 3_600))
      return String(format: "%.0f:%02d:%02d", (elapsed / 3_600).rounded(.down),
        withinHour / 60, withinHour % 60)
    }
    return String(
      format: "%02d:%02d:%02d",
      total / 3_600,
      (total % 3_600) / 60,
      total % 60
    )
  }
}

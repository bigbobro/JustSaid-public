import Darwin
import Foundation
import os

public enum CompletenessVerdict: String, Codable, Sendable, Hashable {
  case green
  case red
  case undetermined
}

public struct CompletenessGap: Codable, Equatable, Sendable {
  public var startSeconds: Int
  public var endSeconds: Int
  public var durationSeconds: Int
  public var rangeLabel: String
  public var kind: String
  public var detail: String

  public init(
    startSeconds: Int, endSeconds: Int, durationSeconds: Int, rangeLabel: String, kind: String,
    detail: String
  ) {
    self.startSeconds = startSeconds
    self.endSeconds = endSeconds
    self.durationSeconds = durationSeconds
    self.rangeLabel = rangeLabel
    self.kind = kind
    self.detail = detail
  }
}

/// 双轨母带各自的 afinfo 时长(取整秒),互补轨提示的数据源(08-21 ack 单):
/// 单轨死亡的场次,UI 用另一轨覆盖秒数帮用户判断实际损失,不在 UI 层再跑 afinfo。
/// nil = 该轨缺失或不可读。
public struct CompletenessTrackCoverage: Codable, Equatable, Sendable {
  public var micSeconds: Int?
  public var systemSeconds: Int?

  public init(micSeconds: Int?, systemSeconds: Int?) {
    self.micSeconds = micSeconds
    self.systemSeconds = systemSeconds
  }
}

public struct CompletenessReport: Codable, Equatable, Sendable {
  public var verdict: CompletenessVerdict
  public var redReasons: [String]
  public var gaps: [CompletenessGap]
  public var blocking: [String]
  public var scannedAt: Date
  /// 双轨时长(v3 增补)。旧快照无此字段按 nil 解码,UI 隐藏互补轨行。
  public var trackCoverage: CompletenessTrackCoverage?
  /// 判定逻辑版本(见 `CompletenessScanner.version`)。旧快照无此字段,按 1 解码;
  /// `CompletenessBackfill.reconcile` 见版本落后即按新口径重新裁决。
  public var scannerVersion: Int
  /// 按哪种正文来源的规则判的(post-meeting-transcription-modes 票 06)。只有正文是已验证会中速记时写
  /// `liveTranscript`;云端、来源不确定和旧报告都没有这个键,报告字节与改动前相同。
  public var transcriptSourceKind: String?

  public init(
    verdict: CompletenessVerdict,
    redReasons: [String],
    gaps: [CompletenessGap],
    blocking: [String],
    scannedAt: Date,
    trackCoverage: CompletenessTrackCoverage? = nil,
    scannerVersion: Int = CompletenessScanner.version,
    transcriptSourceKind: String? = nil
  ) {
    self.verdict = verdict
    self.redReasons = redReasons
    self.gaps = gaps
    self.blocking = blocking
    self.scannedAt = scannedAt
    self.trackCoverage = trackCoverage
    self.scannerVersion = scannerVersion
    self.transcriptSourceKind = transcriptSourceKind
  }

  /// 兼容旧快照:缺 `scannerVersion` 视为版本 1;缺 `trackCoverage` 视为 nil,
  /// 都不解码失败。
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    verdict = try container.decode(CompletenessVerdict.self, forKey: .verdict)
    redReasons = try container.decode([String].self, forKey: .redReasons)
    gaps = try container.decode([CompletenessGap].self, forKey: .gaps)
    blocking = try container.decode([String].self, forKey: .blocking)
    scannedAt = try container.decode(Date.self, forKey: .scannedAt)
    trackCoverage = try container.decodeIfPresent(
      CompletenessTrackCoverage.self, forKey: .trackCoverage)
    scannerVersion = try container.decodeIfPresent(Int.self, forKey: .scannerVersion) ?? 1
    transcriptSourceKind = try container.decodeIfPresent(String.self, forKey: .transcriptSourceKind)
  }

  /// 报告**已判**有效母带覆盖短欠时的实际覆盖秒数(= `trackCoverage` 两轨的较大者)。
  /// nil = 报告没判短欠,或旧快照没有 `trackCoverage` —— 两种情况都照旧按会话跨度报时长。
  ///
  /// 判定**不在这里重算**:scanner 拿未取整的音频秒数比阈值,写进 `trackCoverage` 的却是
  /// 四舍五入后的整数,重算会在阈值附近与报告给出相反结论(见
  /// `CompletenessScanner.coverageShortfallReasonPrefix`)。所以只认报告自己记下的红因。
  /// 会议库时长标签(#50)与导出会议包的文件头共用这一处判定,两条路径不会各说各话:
  /// 这个口径出现时,完整性卡片里必然有对应的缺口说明。
  public var shortCoveredSeconds: Int? {
    guard
      redReasons.contains(where: {
        $0.hasPrefix(CompletenessScanner.coverageShortfallReasonPrefix)
      }),
      let trackCoverage
    else {
      return nil
    }
    return [trackCoverage.micSeconds, trackCoverage.systemSeconds].compactMap { $0 }.max()
  }

  public static func load(from paths: MeetingPaths) -> CompletenessReport? {
    guard let data = try? Data(contentsOf: paths.completeness) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(CompletenessReport.self, from: data)
  }
}

/// 口径对齐 `Scripts/acceptance-completeness.py`(late 60s / gap 300s + live 旁证;正文是已验证会中速记时
/// 不做旁证比对、尾段只标待核,见 `liveTailPendingReview`)。
public struct CompletenessScanner: Sendable {
  /// 判定逻辑版本:改判定口径必须 +1,reconcile 才会对旧快照重新裁决。
  /// v1(08-19 首版);v2(08-21):①洞内 live 旁证只算「洞中段」(t0 ≥ 洞起点+60s),
  /// 洞口边界句不再被当成洞内有声的证据(08-03 实证:543s 洞仅洞口 3 段被误判中断);
  /// ②notes.md 用户会中记录命中缺口 → `user_annotated` 不判红(08-14 实证:
  /// 用户标注"接电话不要放进来"、精转按指示排除,却被判丢段)。
  /// v3(08-21 ack 单):判定口径不变;report 增补 `trackCoverage` 双轨时长
  /// (互补轨提示的数据源)。借版本门让存量 green/red 快照重扫一次补齐字段,
  /// 否则 red 终态永不重扫,单轨死亡的存量场次(本字段的目标用户)永远看不到它。
  /// v4(08-26):判定口径不变;将用户可见的 startedAt→endedAt 术语统一为本次录音时长,
  /// 让旧快照通过 reconcile 重写文案。
  /// v5:导入只检查 system,与转写走本机还是云端无关。
  public static let version = 5
  public static let lateThreshold: TimeInterval = 60
  public static let gapThreshold: TimeInterval = 300
  /// 「有效母带覆盖短欠」红因的固定前缀。会议库的时长标签靠它**复用本判定**,
  /// 而不是拿报告里的 `trackCoverage` 重算一遍阈值:判定用的是未取整的音频秒数,
  /// 落进 `trackCoverage` 的却是四舍五入后的整数,两者在阈值附近会给出相反结论
  /// (跨度 1800s、两轨 1739.8s:判定短欠 60.2s > 60s 成立,重算得 1800-1740=60
  /// 不成立)。文案不变,仅把前缀提成常量供两处共用。
  public static let coverageShortfallReasonPrefix = "有效母带覆盖短欠"

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "Completeness")
  private let beforeCommit: (@Sendable (MeetingPaths) -> Void)?
  private let isBackfill: Bool

  public init() { self.init(beforeCommit: nil) }

  /// 验证缝:判完、写盘前调用,用来在两步之间改输入(票 04 F11、票 06 F7)。
  package init(beforeCommit: (@Sendable (MeetingPaths) -> Void)?, isBackfill: Bool = false) {
    self.beforeCommit = beforeCommit
    self.isBackfill = isBackfill
  }

  /// 判定并写 `completeness.json`。散会扫描和发布后的扫描可能先后到(post-meeting-transcription-modes 票 06):
  /// 开始时记下输入与磁盘报告版本,写盘时在发布正文的同一把锁里重读核对,任一变了就丢弃结果。
  @discardableResult
  public func scan(paths: MeetingPaths, now: Date = Date()) -> CompletenessReport {
    scan(paths: paths, meetingStore: MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent()),
      now: now)
  }

  @discardableResult
  func scan(paths: MeetingPaths, meetingStore: MeetingStore, now: Date = Date()) -> CompletenessReport {
    let snapshot = meetingStore.readCompletenessScanSnapshot(at: paths)
    let report = evaluate(paths: paths, inputs: snapshot.inputs, now: now)
    beforeCommit?(paths)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(report) {
      let written = try? meetingStore.writeCompletenessReport(data, at: paths, ifInputsUnchanged: {
        let current = meetingStore.readCompletenessScanSnapshot(at: paths)
        guard current.report == snapshot.report, current.inputs == snapshot.inputs else { return false }
        // 保留期可能在回填决定重扫之后、扫描取样之前删掉母带。写盘时再保护已有的可读报告。
        return !isBackfill || !Self.hasNoMasterAudio(at: paths) || CompletenessReport.load(from: paths) == nil
      })
      if written == false {
        Self.logger.info(
          "完整性扫描作废 \(paths.directory.lastPathComponent, privacy: .public):输入或报告已变,或回填需保留原报告"
        )
      }
    }
    return report
  }

  public func evaluate(paths: MeetingPaths, now: Date = Date()) -> CompletenessReport {
    let store = MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
    return evaluate(paths: paths, inputs: store.readCompletenessScanSnapshot(at: paths).inputs, now: now)
  }

  private func evaluate(paths: MeetingPaths, inputs: CompletenessScanInputs, now: Date) -> CompletenessReport {
    var blocking: [String] = []
    var redReasons: [String] = []
    var gaps: [CompletenessGap] = []

    guard let metadata = inputs.metadata else {
      return CompletenessReport(
        verdict: .undetermined,
        redReasons: [],
        gaps: [],
        blocking: ["缺 meeting.json 或无法解析"],
        scannedAt: now
      )
    }

    // 已验证本机稿与会中速记使用同一规则，报告保留实际来源。
    let liveRules = metadata.verifiedLiveTranscript
    let sourceKind = liveRules ? metadata.transcriptSource?.kind : nil

    if metadata.status == .recording {
      return CompletenessReport(
        verdict: .undetermined,
        redReasons: [],
        gaps: [],
        blocking: ["会议仍在录制中,完整性检测只对已结束会议有效"],
        scannedAt: now,
        transcriptSourceKind: sourceKind
      )
    }

    let recordingDuration = metadata.recordingDuration
    if recordingDuration == nil {
      blocking.append("meeting.json 起止时间不可用,本次录音时长对比未执行")
    }

    let mic = metadata.importedRecording ? nil : audioDuration(at: paths.microphoneAudio)
    let system = audioDuration(at: paths.systemAudio)
    guard let effective = [mic?.seconds, system.seconds].compactMap({ $0 }).max() else {
      return CompletenessReport(
        verdict: .undetermined,
        redReasons: [],
        gaps: [],
        blocking: ["缺母带: mic.m4a 与 system.m4a 均缺失或不可读,无法检测"],
        scannedAt: now,
        transcriptSourceKind: sourceKind
      )
    }
    // 双轨时长(v3):afinfo 已经跑过,顺手落进 report 供互补轨提示直读。
    let trackCoverage = CompletenessTrackCoverage(
      micSeconds: mic?.seconds.map { Int($0.rounded()) },
      systemSeconds: system.seconds.map { Int($0.rounded()) }
    )

    if let recordingDuration {
      func consider(name: String, sample: AudioSample, expectedDuration: TimeInterval) {
        if sample.state == .ok, let seconds = sample.seconds {
          let shortfall = expectedDuration - seconds
          if shortfall > Self.lateThreshold {
            let trackSeconds = Int(seconds.rounded())
            let expectedSeconds = Int(expectedDuration.rounded())
            let detail = Self.lateDetail(
              track: name, trackSeconds: trackSeconds, expectedSeconds: expectedSeconds,
              shortfallSeconds: Int(shortfall.rounded()))
            redReasons.append(detail)
            gaps.append(
              CompletenessGap(
                startSeconds: 0,
                endSeconds: Int(shortfall.rounded()),
                durationSeconds: Int(shortfall.rounded()),
                rangeLabel: "\(name) 短欠",
                kind: "late",
                detail: detail
              )
            )
          }
        } else {
          let label = sample.state == .missing ? "缺失" : "不可读(0字节或损坏)"
          let detail = "\(name).m4a \(label)——该轨覆盖整场丢失"
          redReasons.append(detail)
          gaps.append(
            CompletenessGap(
              startSeconds: 0,
              endSeconds: Int(recordingDuration.rounded()),
              durationSeconds: Int(recordingDuration.rounded()),
              rangeLabel: "\(name) \(label)",
              kind: "track_fail",
              detail: detail
            )
          )
        }
      }
      if let mic { consider(name: "mic", sample: mic, expectedDuration: recordingDuration) }
      if metadata.systemIdleTailStart != 0 {
        consider(
          name: "system", sample: system,
          expectedDuration: metadata.expectedSystemDuration ?? recordingDuration)
      }
      if (recordingDuration - effective) > Self.lateThreshold {
        redReasons.insert(
          "\(Self.coverageShortfallReasonPrefix) "
            + "\(Int((recordingDuration - effective).rounded()))s > 阈值 \(Int(Self.lateThreshold))s",
          at: 0
        )
      }
    }

    let timestamps = transcriptTimestamps(in: Self.utf8(inputs.transcript))
    let liveText = Self.utf8(inputs.liveTranscript)
    let live = liveSegments(in: liveText)
    let notes = noteEntries(in: Self.utf8(inputs.notes))
    // 这两句只对应句间检查(M29,2026-12-10 定稿):单行的会中速记稿仍核尾段,母带时长检查独立完成。
    // 2026-12-09 起不在界面显示,只进 completeness.json 与诊断包。
    if timestamps == nil {
      blocking.append("还没有完整转写，暂时查不了转写里有没有空白；有了转写会自动重查。")
    } else if let timestamps, timestamps.count < 2 {
      blocking.append("完整转写不足 2 行，查不了句间空白。")
    } else if let timestamps, !liveRules || (!metadata.importedRecording && sourceKind == TranscriptSource.localOffline) {
      for (a, b) in zip(timestamps, timestamps.dropFirst()) {
        let gap = b - a
        if Double(gap) > Self.gapThreshold {
          // notes 旁证优先:缺口(±60s)内有用户会中手动记录 → 用户知情/授意的缺口
          // (如"接了个电话,不要放进来"),不判红;留在 gaps 里供 UI 展示。
          let annotations = notes.filter { note in
            note.seconds >= Double(a) - Self.lateThreshold
              && note.seconds <= Double(b) + Self.lateThreshold
          }
          if !annotations.isEmpty {
            let joined = annotations.map(\.text).joined(separator: "；")
            gaps.append(
              CompletenessGap(
                startSeconds: a,
                endSeconds: b,
                durationSeconds: gap,
                rangeLabel: "\(hms(a)) → \(hms(b))",
                kind: "user_annotated",
                detail: "\(hms(a)) → \(hms(b)) \(gap)s(缺口内有用户标注,视为知情):\(joined)"
              )
            )
            continue
          }
          // live 旁证只算「洞中段」(t0 ≥ 洞起点+60s,60 与 lateThreshold 同源):
          // 洞口边界句本身就是造成洞的那句话,不是洞内有声的证据。
          let inside = countLive(
            live,
            start: TimeInterval(a) + Self.lateThreshold,
            end: TimeInterval(b)
          )
          let verdict: String
          let kind: String
          if inside == nil {
            verdict = "无 live 旁证 → 需人工抽听确认"
            kind = "uncorroborated"
            redReasons.append(
              "转写空洞 \(hms(a)) → \(hms(b)) \(gap)s,无 live 旁证 → 需人工抽听确认"
            )
          } else if (inside ?? 0) > 0 {
            verdict = "疑似中断丢段"
            kind = "interruption"
            redReasons.append(
              "转写空洞 \(hms(a)) → \(hms(b)) \(gap)s,同期 live 有 \(inside ?? 0) 段 → 疑似中断丢段"
            )
          } else {
            verdict = "疑似自然静默"
            kind = "silence"
          }
          if kind != "silence" {
            gaps.append(
              CompletenessGap(
                startSeconds: a,
                endSeconds: b,
                durationSeconds: gap,
                rangeLabel: "\(hms(a)) → \(hms(b))",
                kind: kind,
                detail: "\(hms(a)) → \(hms(b)) \(gap)s(\(verdict))"
              )
            )
          }
        }
      }
      if let last = timestamps.last {
        let tailShort = effective - TimeInterval(last)
        let liveAfter = countLive(
          live,
          start: TimeInterval(last) + 5,
          end: effective + 1
        )
        if tailShort > Self.lateThreshold, (liveAfter ?? 0) > 0 {
          let detail =
            "转写止于 \(hms(last)),距母带末尾 \(Int(tailShort.rounded()))s,且 live 在后面还有 \(liveAfter ?? 0) 段 → 结尾丢段"
          redReasons.append(detail)
          gaps.append(
            CompletenessGap(
              startSeconds: last,
              endSeconds: Int(effective.rounded()),
              durationSeconds: Int(tailShort.rounded()),
              rangeLabel: "\(hms(last)) → 母带末尾",
              kind: "tail",
              detail: detail
            )
          )
        }
      }
    }
    // 会中速记稿:同期速记就是正文本身,不做「转写空白 × 同期速记」旁证比对(自己比自己)。
    // 尾段只标待核,不判红、不进缺口行(见 `liveTailPendingReview`)。
    if liveRules,
      let pending = Self.liveTailPendingReview(
        segments: Self.liveTailSegments(in: liveText), effective: effective,
        metadata: metadata)
    {
      gaps.append(pending)
    }

    let verdict: CompletenessVerdict
    if !redReasons.isEmpty {
      verdict = .red
    } else if !blocking.isEmpty {
      verdict = .undetermined
    } else {
      verdict = .green
    }
    return CompletenessReport(
      verdict: verdict,
      redReasons: redReasons,
      gaps: gaps,
      blocking: blocking,
      scannedAt: now,
      trackCoverage: trackCoverage,
      transcriptSourceKind: sourceKind
    )
  }

  /// 「待核」缺口的 kind。只进 `completeness.json`;不进红因,`TranscriptGapNote` 不为它插行。
  public static let tailPendingReviewKind = "tail_pending_review"

  /// 本地来源必须与盘上正文字节相符。
  static func isVerifiedLiveTranscript(metadata: MeetingMetadata, transcriptData: Data?) -> Bool {
    let text = transcriptData.flatMap { String(data: $0, encoding: .utf8) }
    let snapshot = MeetingTranscriptSnapshot(
      metadata: metadata,
      transcript: text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil,
      transcriptFingerprint: transcriptData.map(MinutesFingerprint.hex))
    return snapshot.verifiedSource.isLocal
  }

  fileprivate static func hasNoMasterAudio(at paths: MeetingPaths) -> Bool {
    !FileManager.default.fileExists(atPath: paths.microphoneAudio.path)
      && !FileManager.default.fileExists(atPath: paths.systemAudio.path)
  }

  /// 会中速记稿的尾段(票 06):末句取速记里会议轴上的最后有效 `t1`(不是正文的整秒 `t0`),只有一行也核。
  /// 末句距母带有效末尾超过阈值、且有速记失败迹象时标「待核」:
  /// - `inMeetingFailures` 里有 `.liveTranscriber`:两路都可能受影响,按整场最后一句算;
  /// - 某一路 `asrRejectedFrames > 0`:只看这一路自己的最后一句(另一路一直说到结尾时整场看起来完整,
  ///   实际少一轨),这一路一句都没有就从会议开头算。
  /// 本批不判确定缺段:现有记录分不清真中断与无害的收尾失败(散会时 `LiveTranscriptWriter.finish()`
  /// 再写一次失败也记 `.liveTranscriber`),最后几分钟正常安静的完整稿不能被说成「这之后没有完整转写」。
  fileprivate static func liveTailPendingReview(
    segments: [LiveTailSegment], effective: TimeInterval, metadata: CompletenessScanInputs.Metadata
  ) -> CompletenessGap? {
    func lastEnd(_ source: AudioSource?) -> TimeInterval? {
      segments.filter { source == nil || $0.source == source }.map(\.t1).max()
    }
    var candidates: [(end: TimeInterval, subject: String)] = []
    if metadata.inMeetingFailures?.contains(where: { $0.kind == .liveTranscriber }) == true,
      let last = lastEnd(nil)
    {
      candidates.append((last, "会中速记"))
    }
    let loss = metadata.captureLossStats
    if (loss?.microphone.asrRejectedFrames ?? 0) > 0 { candidates.append((lastEnd(.me) ?? 0, "麦克风速记")) }
    if (loss?.systemAudio.asrRejectedFrames ?? 0) > 0 { candidates.append((lastEnd(.others) ?? 0, "系统声速记")) }
    guard let candidate = candidates.min(by: { $0.end < $1.end }), effective - candidate.end > lateThreshold
    else { return nil }
    let last = candidate.end
    let start = Int(last.rounded(.down))
    let shortfall = Int((effective - last).rounded())
    let label = String(
      format: "[%02d:%02d:%02d]", start / 3600, (start % 3600) / 60, start % 60)
    return CompletenessGap(
      startSeconds: start,
      endSeconds: Int(effective.rounded()),
      durationSeconds: shortfall,
      rangeLabel: "\(label) → 母带末尾",
      kind: tailPendingReviewKind,
      detail: "\(candidate.subject)止于 \(label),距母带末尾 \(shortfall)s,会中速记有失败记录 → 待核(分不清中断还是收尾失败,不判缺段)"
    )
  }

  struct LiveTailSegment {
    let source: AudioSource?
    let t1: TimeInterval
  }

  /// 速记里的有效句:能解析、时间是有限非负数、`t1 ≥ t0`。坏行跳过(扫描只读,不替发布判坏稿)。
  static func liveTailSegments(in text: String?) -> [LiveTailSegment] {
    guard let text else { return [] }
    return text.split(whereSeparator: \.isNewline).compactMap { line in
      guard let data = line.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let t0 = (object["t0"] as? NSNumber)?.doubleValue,
        let t1 = (object["t1"] as? NSNumber)?.doubleValue,
        t0.isFinite, t1.isFinite, t0 >= 0, t1 >= t0
      else { return nil }
      return LiveTailSegment(source: (object["source"] as? String).flatMap(AudioSource.init(rawValue:)), t1: t1)
    }
  }

  /// `late` 缺口写进 completeness.json 的说明行(诊断口径,界面不显示)。
  public static func lateDetail(
    track name: String, trackSeconds: Int, expectedSeconds: Int, shortfallSeconds: Int
  ) -> String {
    "\(name).m4a 录到 \(trackSeconds)s，本次录音共 \(expectedSeconds)s，短欠 \(shortfallSeconds)s(可能晚开/早停缺段,起止侧需人工听音定位)"
  }

  private struct AudioSample {
    var seconds: TimeInterval?
    var state: AudioState
  }

  private enum AudioState {
    case ok
    case missing
    case unreadable
  }

  private func audioDuration(at url: URL) -> AudioSample {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: url.path) else {
      return AudioSample(seconds: nil, state: .missing)
    }
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    if size == 0 { return AudioSample(seconds: nil, state: .unreadable) }
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/afinfo")
    process.arguments = [url.path]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
    } catch {
      return AudioSample(seconds: nil, state: .unreadable)
    }
    guard process.terminationStatus == 0 else {
      return AudioSample(seconds: nil, state: .unreadable)
    }
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard
      let match = text.range(
        of: #"estimated duration:\s*([\d.]+)\s*sec"#,
        options: .regularExpression
      )
    else {
      return AudioSample(seconds: nil, state: .unreadable)
    }
    let snippet = String(text[match])
    let number = snippet.split(whereSeparator: { !$0.isNumber && $0 != "." }).first
      .flatMap { TimeInterval($0) }
    guard let number else { return AudioSample(seconds: nil, state: .unreadable) }
    return AudioSample(seconds: number, state: .ok)
  }

  private static func utf8(_ data: Data?) -> String? {
    data.flatMap { String(data: $0, encoding: .utf8) }
  }

  private func transcriptTimestamps(in text: String?) -> [Int]? {
    guard let text else { return nil }
    var values = Set<Int>()
    let regex = try? NSRegularExpression(
      pattern: #"^\[(\d+):(\d+):(\d+)\]"#, options: .anchorsMatchLines)
    let full = NSRange(text.startIndex..., in: text)
    regex?.enumerateMatches(in: text, range: full) { match, _, _ in
      guard let match, match.numberOfRanges == 4,
        let h = Range(match.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
        let m = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
        let s = Range(match.range(at: 3), in: text).flatMap({ Int(text[$0]) }),
        m <= (Int.max - s) / 60, h <= (Int.max - m * 60 - s) / 3600
      else { return }
      values.insert(h * 3600 + m * 60 + s)
    }
    return values.sorted()
  }

  private func liveSegments(in text: String?) -> [(TimeInterval, TimeInterval)]? {
    guard let text else { return nil }
    var segs: [(TimeInterval, TimeInterval)] = []
    for line in text.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty,
        let data = trimmed.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let t0 = jsonNumber(object["t0"]),
        let t1 = jsonNumber(object["t1"])
      else { continue }
      segs.append((t0, t1))
    }
    return segs
  }

  /// notes.md 的 `- [HH:MM:SS] 文本` 行(`NotesWriter` 落盘格式)。
  /// 文件缺失/空返回空数组;text 为「[HH:MM:SS] 原文」形态,供 detail 直接引用。
  private func noteEntries(in text: String?) -> [(seconds: Double, text: String)] {
    guard let text else { return [] }
    var entries: [(seconds: Double, text: String)] = []
    let regex = try? NSRegularExpression(
      pattern: #"^- \[(\d+):(\d+):(\d+)\]\s*(.*)$"#, options: .anchorsMatchLines)
    let full = NSRange(text.startIndex..., in: text)
    regex?.enumerateMatches(in: text, range: full) { match, _, _ in
      guard let match, match.numberOfRanges == 5,
        let h = Range(match.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
        let m = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
        let s = Range(match.range(at: 3), in: text).flatMap({ Int(text[$0]) }),
        let body = Range(match.range(at: 4), in: text).map({ String(text[$0]) }),
        // 存下的回答和判断不是用户当时记的，不能说明这段空白他知情。
        !SavedNote.isSaved(body)
      else { return }
      let total = h * 3600 + m * 60 + s
      entries.append((Double(total), "\(hms(total)) \(body)"))
    }
    return entries
  }

  private func countLive(
    _ segs: [(TimeInterval, TimeInterval)]?,
    start: TimeInterval,
    end: TimeInterval
  ) -> Int? {
    guard let segs else { return nil }
    return segs.filter { t0, t1 in t0 >= start && t1 <= end }.count
  }

  private func jsonNumber(_ value: Any?) -> Double? {
    if let number = value as? Double { return number }
    if let number = value as? Int { return Double(number) }
    if let number = value as? NSNumber { return number.doubleValue }
    return nil
  }

  private func hms(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return String(format: "[%02d:%02d:%02d]", s / 3600, (s % 3600) / 60, s % 60)
  }
}

public enum CompletenessBackfill {
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "Completeness")

  /// 启动对账。`undetermined` 是「输入未齐,结论待定」的临时态,不是终态:
  /// 同版本快照的 green/red 一个字节不动;undetermined 只在出现晚于快照的新输入时重扫
  /// (纯 stat 判定,不触发 afinfo——真缺转写的场次没有新输入,永不重算,仍如实报缺)。
  /// 版本例外(08-21 v2,对「green/red 不动」原则的显式修订):`scannerVersion` 落后于
  /// `CompletenessScanner.version` 的快照,green/red 也重扫——原则防的是结论随输入
  /// mtime 抖动来回翻;判定口径本身升级属于裁决依据变了,旧结论必须按新口径重算一次,
  /// 算完落新版本号即恢复终态。
  /// 票 06(post-meeting-transcription-modes):两轨母带都不在时保留已有可读报告(先于版本重扫);
  /// 正文是已验证会中速记、报告不是按速记规则判的,重扫一次。
  public static func reconcile(in store: MeetingStore) {
    let scanner = CompletenessScanner(beforeCommit: nil, isBackfill: true)
    let fileManager = FileManager.default
    for record in store.listMeetings() {
      let paths = record.paths
      guard fileManager.fileExists(atPath: paths.completeness.path) else {
        _ = scanner.scan(paths: paths)
        continue
      }
      guard let report = CompletenessReport.load(from: paths) else {
        logger.info(
          "完整性重扫 \(paths.directory.lastPathComponent, privacy: .public):快照无法解析"
        )
        _ = scanner.scan(paths: paths)
        continue
      }
      // 两轨母带都不在(保留期删了)时重扫只能得到「缺母带」的 undetermined,冲掉删录音前的结论:
      // 已有可读报告一律保留原字节,不限来源,也先于版本重扫(post-meeting-transcription-modes 票 06)。
      if CompletenessScanner.hasNoMasterAudio(at: paths) {
        continue
      }
      // v4 → v5 只改变导入的预期轨道，避免为此逐场重读普通会议的母带。
      let unchanged = report.scannerVersion == 4 && CompletenessScanner.version == 5
        && record.metadata.importedRecording != true
      if report.scannerVersion < CompletenessScanner.version && !unchanged {
        logger.info(
          "完整性重扫 \(paths.directory.lastPathComponent, privacy: .public):快照版本 \(report.scannerVersion) < \(CompletenessScanner.version),按新口径重新裁决"
        )
        _ = scanner.scan(paths: paths)
        continue
      }
      // 云端与来源不确定的会议不因本地规则多扫。
      if let kind = record.metadata.transcriptSource?.kind, report.transcriptSourceKind != kind,
        kind == TranscriptSource.liveTranscript || kind == TranscriptSource.localOffline,
        (try? store.verifiedTranscriptSource(at: paths))?.isLocal == true
      {
        logger.info(
          "完整性重扫 \(paths.directory.lastPathComponent, privacy: .public):本地稿与报告来源不符"
        )
        _ = scanner.scan(paths: paths)
        continue
      }
      guard report.verdict == .undetermined else { continue }
      let inputs = [
        paths.metadata, paths.transcript, paths.microphoneAudio,
        paths.systemAudio, paths.liveTranscript,
      ]
      let hasNewerInput = inputs.contains { url in
        guard
          let mtime = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        else { return false }
        return mtime > report.scannedAt
      }
      guard hasNewerInput else { continue }
      logger.info(
        "完整性重扫 \(paths.directory.lastPathComponent, privacy: .public):undetermined 快照之后有新输入"
      )
      _ = scanner.scan(paths: paths)
    }
  }
}

extension CompletenessGap {
  /// 这条缺口属于哪一路:只认 `late`、`track_fail`,按 `rangeLabel` 的轨名前缀(与会议页互补轨行同一做法)。
  /// 转写缺口、用户标注缺口返回 nil。
  public var captureLeg: CaptureLegFailure.Leg? {
    guard kind == "late" || kind == "track_fail" else { return nil }
    if rangeLabel.hasPrefix("mic") { return .microphone }
    if rangeLabel.hasPrefix("system") { return .systemAudio }
    return nil
  }

  /// 缺口身份 `start-end-kind`:重扫后核对同一缺口身份不变(票 02 F7)。独立于历史确认文件。
  /// 2026-12-09 票 04 第二轮起完整性说明区去掉,说明行(`displayDetail`)随之删掉;界面上的缺口只剩
  /// 完整转写里那一行(`TranscriptGapNote`)。
  public var gapKey: String { "\(startSeconds)-\(endSeconds)-\(kind)" }
}

extension MeetingMetadata {
  /// 只录某个 App 时，从这一刻起它不再出声。0 是从头没出过声。
  var systemIdleTailStart: TimeInterval? {
    systemAudioScope.flatMap { $0.mode == .perApp ? $0.idleTailStartedAt : nil }
  }

  /// 这一路录音该有多长。不知道何时散会是 nil。
  /// 母带不含暂停段，要从墙钟跨度扣掉暂停。只录某个 App 的，电脑里的声音只算到它不再出声为止。
  func expectedAudioDuration(of source: AudioSource) -> TimeInterval? {
    guard let endedAt, endedAt > startedAt, let recorded = recordedDuration else { return nil }
    guard source == .others, let idle = systemIdleTailStart, (0...max(0, recorded)).contains(idle) else {
      return recorded
    }
    return idle
  }
}

/// 评估用同一份会议元数据和文本，写盘前在发布锁里复核。母带由 afinfo 读，前后比较文件版本。
struct CompletenessScanInputs: Equatable {
  struct Metadata: Equatable {
    let id: UUID
    let status: MeetingStatus
    let startedAt: Date
    let importedRecording: Bool
    let recordingDuration: TimeInterval?
    let expectedSystemDuration: TimeInterval?
    let systemIdleTailStart: TimeInterval?
    let transcriptSource: TranscriptSource?
    let verifiedLiveTranscript: Bool
    let inMeetingFailures: [InMeetingFailureRecord]?
    let captureLossStats: MeetingCaptureLossStats?
    let failedAt: Date?
    let failureAttempts: [PostMeetingFailureAttempt]?

    init(_ value: MeetingMetadata, transcript: Data?) {
      id = value.id
      status = value.status
      startedAt = value.startedAt
      importedRecording = value.importedRecording == true
      recordingDuration = value.expectedAudioDuration(of: .me)
      expectedSystemDuration = value.expectedAudioDuration(of: .others)
      systemIdleTailStart = value.systemIdleTailStart
      transcriptSource = value.transcriptSource
      verifiedLiveTranscript = CompletenessScanner.isVerifiedLiveTranscript(metadata: value, transcriptData: transcript)
      inMeetingFailures = value.inMeetingFailures
      captureLossStats = value.captureLossStats
      failedAt = value.postMeetingFailedAt
      failureAttempts = value.postMeetingFailureAttempts
    }
  }

  let metadata: Metadata?
  let transcript: Data?
  let liveTranscript: Data?
  let notes: Data?
  let microphoneAudio: FileStamp?
  let systemAudio: FileStamp?

  init(paths: MeetingPaths, metadata: MeetingMetadata?) {
    let transcript = try? Data(contentsOf: paths.transcript)
    self.transcript = transcript
    self.metadata = metadata.map { Metadata($0, transcript: transcript) }
    liveTranscript = try? Data(contentsOf: paths.liveTranscript)
    notes = try? Data(contentsOf: paths.notes)
    microphoneAudio = FileStamp(paths.microphoneAudio)
    systemAudio = FileStamp(paths.systemAudio)
  }

  /// `stat` 跟随音频读取使用的路径。inode 识别原子替换，纳秒级 ctime 识别原地改写后恢复 mtime。
  /// 长录音不需要在共享锁里逐字节读取。
  struct FileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let mtimeSeconds: Int
    let mtimeNanoseconds: Int
    let ctimeSeconds: Int
    let ctimeNanoseconds: Int

    init?(_ url: URL) {
      var status = stat()
      guard stat(url.path, &status) == 0 else { return nil }
      device = status.st_dev
      inode = status.st_ino
      size = status.st_size
      mtimeSeconds = status.st_mtimespec.tv_sec
      mtimeNanoseconds = status.st_mtimespec.tv_nsec
      ctimeSeconds = status.st_ctimespec.tv_sec
      ctimeNanoseconds = status.st_ctimespec.tv_nsec
    }
  }
}

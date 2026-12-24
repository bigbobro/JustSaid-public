import AVFoundation
import Foundation

/// 导入外部录音:只落 `system.m4a`、预建骨架、最后写 `meeting.json`。
///
/// 顺序即安全边界——`listMeetings` 只认有 meeting.json 的目录,拷到一半崩溃的残目录不可见。
public enum ExternalRecordingImport {
  /// 体积闸门(字节)。超过且无法用 AVFoundation 压缩时弹窗告知风险(D1)。
  /// 能压的不论多大都不提示:上传前会压成 32 kbps(50 分钟约 12 MB)。
  public static let volumeGateBytes: Int64 = 30 * 1_024 * 1_024

  public struct ProbeResult: Equatable, Sendable {
    public let durationSeconds: TimeInterval?
    public let fileSizeBytes: Int64
    /// 火山 `audio.format` 用的短码(m4a/mp3/wav/…)。
    public let audioFormat: String
    /// 本机转写能否用落盘后的同一读取器解出首块。
    public let hasReadableAudioTrack: Bool
    public let needsDirectUploadConfirmation: Bool
    /// 录音大概从什么时候开始(Q4):导入表单拿它当开始时间的默认值。nil 时表单用此刻。
    public let recordedAt: Date?

    public init(
      durationSeconds: TimeInterval?,
      fileSizeBytes: Int64,
      audioFormat: String,
      hasReadableAudioTrack: Bool,
      hasCompressibleTrack: Bool? = nil,
      recordedAt: Date? = nil
    ) {
      self.durationSeconds = durationSeconds
      self.recordedAt = recordedAt
      self.fileSizeBytes = fileSizeBytes
      self.audioFormat = audioFormat
      self.hasReadableAudioTrack = hasReadableAudioTrack
      needsDirectUploadConfirmation = fileSizeBytes > ExternalRecordingImport.volumeGateBytes
        && !(hasCompressibleTrack ?? hasReadableAudioTrack)
    }
  }

  /// 导入表单「转写」一行的选择。只管这一次导入，不写回默认方式。
  public enum Transcription: String, Equatable, Sendable {
    /// 本机转写:进协调者的本机队列，录音不上传。
    case localOffline
    /// 云端精转:落地后照旧 `startRetranscription`。
    case cloud
  }

  public struct Request: Equatable, Sendable {
    public let sourceFileURL: URL
    public let title: String?
    /// 表单按预填值提交，包括修改后又恢复原文。
    public let titleIsPrefilled: Bool
    public let startedAt: Date
    public let language: MeetingLanguage
    /// 用户已确认超阈值风险后为 true。
    public let acceptVolumeRisk: Bool
    public let transcription: Transcription

    public init(
      sourceFileURL: URL,
      title: String?,
      startedAt: Date,
      language: MeetingLanguage,
      acceptVolumeRisk: Bool = false,
      transcription: Transcription = .cloud,
      titleIsPrefilled: Bool = false
    ) {
      self.sourceFileURL = sourceFileURL
      self.title = title
      self.titleIsPrefilled = titleIsPrefilled
      self.startedAt = startedAt
      self.language = language
      self.acceptVolumeRisk = acceptVolumeRisk
      self.transcription = transcription
    }
  }

  public enum ImportError: LocalizedError, Equatable {
    case sourceUnreadable
    case emptySource
    case volumeRiskRequiresConfirmation(bytes: Int64)
    case copyFailed(String)

    public var errorDescription: String? {
      switch self {
      case .sourceUnreadable:
        return "无法读取所选录音文件"
      case .emptySource:
        return "所选文件是空的"
      case .volumeRiskRequiresConfirmation(let bytes):
        let mb = Double(bytes) / (1_024 * 1_024)
        return String(
          format: "本机无法压缩这份录音（约 %.0f MB），将直接上传原文件；文件较大时可能上传或识别失败，失败也计费。确认后才会导入。",
          mb
        )
      case .copyFailed(let detail):
        return "拷贝录音失败：\(detail)"
      }
    }
  }

  public static func probe(sourceFileURL: URL) async -> ProbeResult? {
    guard
      let values = try? sourceFileURL.resourceValues(forKeys: [.fileSizeKey]),
      let size = values.fileSize,
      size > 0
    else {
      return nil
    }
    let duration = await PostMeetingPipeline.probeAudioDuration(at: sourceFileURL)
    let format = resolvedAudioFormat(for: sourceFileURL)
    // 云端直传风险只取决于压缩器能否读到轨道，不能随本机转写支持的格式改变。
    let compressible = Int64(size) > volumeGateBytes
      ? await PostMeetingAudioCompressor.hasCompressibleTrack(at: sourceFileURL) : nil
    return ProbeResult(
      durationSeconds: duration,
      fileSizeBytes: Int64(size),
      audioFormat: format,
      hasReadableAudioTrack: ImportAudioReader.canRead(file: sourceFileURL, format: format),
      hasCompressibleTrack: compressible,
      recordedAt: await recordingStart(of: sourceFileURL, duration: duration)
    )
  }

  /// 导入的多半是以前录的会，开始时间默认取录音自己的时间(ui-polish Q4,Shaobo 2026-12-16):
  /// 先读元数据里的创建时间;没有就用文件修改时间减时长(录完那一刻才停止写文件);
  /// 读不出时长时只用修改时间;都没有返回 nil。
  static func recordingStart(of url: URL, duration: TimeInterval?) async -> Date? {
    if let item = try? await AVURLAsset(url: url).load(.creationDate),
      let created = try? await item.load(.dateValue)
    {
      return created
    }
    guard
      let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
    else { return nil }
    return modified.addingTimeInterval(-(duration ?? 0))
  }

  /// 建会并落盘。成功返回会议记录;失败时尽量清掉半截目录。
  public static func importRecording(
    _ request: Request,
    providers: [RoleProviderBinding],
    meetingStore: MeetingStore,
    fileManager: FileManager = .default
  ) async throws -> MeetingRecord {
    guard fileManager.isReadableFile(atPath: request.sourceFileURL.path) else {
      throw ImportError.sourceUnreadable
    }
    guard
      let probe = await probe(sourceFileURL: request.sourceFileURL)
    else {
      throw ImportError.emptySource
    }
    // 直传风险只对云端精转成立:选本机不上传，不过这一关(票 03 评审)。
    if request.transcription == .cloud, probe.needsDirectUploadConfirmation, !request.acceptVolumeRisk {
      throw ImportError.volumeRiskRequiresConfirmation(bytes: probe.fileSizeBytes)
    }

    let rawTitle = request.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = rawTitle.isEmpty ? "会议" : rawTitle
    let batchDecision = batchLanguage(from: request.language)
    let endedAt: Date? = {
      guard let duration = probe.durationSeconds, duration > 0 else { return nil }
      return request.startedAt.addingTimeInterval(duration)
    }()

    let id = UUID()
    // 先建目录(尚无 meeting.json → listMeetings 看不见)。
    let directory = meetingStore.allocateMeetingDirectory(
      title: title,
      date: request.startedAt,
      id: id
    )
    let paths = MeetingPaths(directory: directory)
    do {
      try fileManager.createDirectory(
        at: directory,
        withIntermediateDirectories: true
      )
      // 只落 system.m4a(.others 语义);绝不造 0 字节 mic。
      try fileManager.copyItem(
        at: request.sourceFileURL,
        to: paths.systemAudio
      )
      // rebuild 在 ensureLocalSkeleton 之前读 live transcript,必须预建空文件。
      try Data().write(to: paths.liveTranscript, options: .atomic)
      try FileManager.default.createDirectory(
        at: paths.summaryHistory,
        withIntermediateDirectories: true
      )
      if !fileManager.fileExists(atPath: paths.notes.path) {
        try Data().write(to: paths.notes, options: .atomic)
      }

      // 最后写 meeting.json —— 半截拷贝的残目录不会进列表(R9)。
      var metadata = MeetingMetadata(
        id: id,
        title: title,
        startedAt: request.startedAt,
        endedAt: endedAt,
        language: request.language,
        status: .interrupted,
        providers: providers,
        batchLanguageDecision: batchDecision,
        importedRecording: true,
        importedAudioFormat: probe.audioFormat
      )
      metadata.importTitleSource = rawTitle.isEmpty ? .blank : (request.titleIsPrefilled ? .filename : .manual)
      try meetingStore.write(metadata, to: paths)
      return MeetingRecord(paths: paths, metadata: metadata)
    } catch {
      try? fileManager.removeItem(at: directory)
      if let importError = error as? ImportError {
        throw importError
      }
      throw ImportError.copyFailed(error.localizedDescription)
    }
  }

  /// 扩展名 → 火山 format 短码;未知回落 m4a。
  public static func resolvedAudioFormat(for url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "mp3":
      return "mp3"
    case "wav":
      return "wav"
    case "ogg", "opus":
      return "ogg"
    case "amr":
      return "amr"
    case "aac":
      return "aac"
    case "m4a", "mp4", "mov":
      return "m4a"
    case "pcm", "raw":
      return "raw"
    default:
      return "m4a"
    }
  }

  public static func batchLanguage(from language: MeetingLanguage) -> BatchLanguageDecision {
    switch language {
    case .chinese: return .chinese
    case .english: return .english
    // 导入没有速记可供检测语种,Auto 直接交给火山自动判语种(日语等,owner 2026-11-29)。
    case .auto: return .autoLang
    }
  }
}

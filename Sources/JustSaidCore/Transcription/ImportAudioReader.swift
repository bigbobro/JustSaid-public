import AVFAudio
import AudioToolbox
import Foundation

/// 每一遍各自持有自己的解码器和重采样状态。按源帧位置固定分块，避免可变解码包长改变重采样边界。
final class ImportAudioReader {
  private let audio: AVAudioFile
  private var length: AVAudioFramePosition
  private let blockSize: AVAudioFramePosition
  private let packetPadding: AVAudioFramePosition
  private let converter: PCMBufferConverter
  private(set) var sampleCount = 0
  var seconds: Double { Double(sampleCount) / 16_000 }
  var estimatedSeconds: Double { Double(length) / audio.processingFormat.sampleRate }

  /// 表单传源文件短码，落盘后从会议元数据恢复。只试读首块，避免仅凭有音轨就承诺能解码。
  static func canRead(file: URL, format: String? = nil) -> Bool {
    do {
      let reader = try ImportAudioReader(file: file, format: format, primeMethod: .normal)
      return try reader.next()?.isEmpty == false
    } catch {
      return false
    }
  }

  /// 这份录音有多长。读不出是 nil。
  static func seconds(of file: URL) -> TimeInterval? {
    guard let reader = try? ImportAudioReader(file: file, primeMethod: .normal),
      (try? reader.next())?.isEmpty == false
    else { return nil }
    return reader.estimatedSeconds
  }

  private static func storedFormat(for file: URL) -> String {
    let paths = MeetingPaths(directory: file.deletingLastPathComponent())
    guard file.lastPathComponent == paths.systemAudio.lastPathComponent else {
      return ExternalRecordingImport.resolvedAudioFormat(for: file)
    }
    let store = MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
    return (try? store.read(from: paths).importedAudioFormat) ?? "m4a"
  }

  init(file: URL, format: String? = nil, primeMethod: AVAudioConverterPrimeMethod) throws {
    // 转写的几遍都用 .normal，切出的位置才对得上取出的声音。分人对齐会中，跳过重采样预热。
    converter = PCMBufferConverter(
      outputFormat: AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!,
      primeMethod: primeMethod,
      downmix: file.lastPathComponent == "mic.m4a" ? .average : .bothSides)
    // 导入只改文件名，不转码。AudioFileOpenURL 的提示允许按内容纠正，不能强制 MIME：
    // 例如 FLAC、AIFF 的火山短码都回落为 m4a。AVAudioFile 没有类型提示参数，仍负责 PCM 解码。
    let hint: AudioFileTypeID = switch format ?? Self.storedFormat(for: file) {
    case "wav": kAudioFileWAVEType
    case "mp3": kAudioFileMP3Type
    case "aac": kAudioFileAAC_ADTSType
    case "amr": kAudioFileAMRType
    case "ogg": 0x4F67_6766  // 'Oggf'
    case "m4a": kAudioFileM4AType
    default: 0
    }
    var handle: AudioFileID?
    guard AudioFileOpenURL(file as CFURL, .readPermission, hint, &handle) == noErr, let handle
    else { throw LocalOfflineTranscription.Failure.decode }
    defer { AudioFileClose(handle) }
    var source = AudioStreamBasicDescription()
    var bytes = UInt32(MemoryLayout.size(ofValue: source))
    guard AudioFileGetProperty(handle, kAudioFilePropertyDataFormat, &bytes, &source) == noErr
    else { throw LocalOfflineTranscription.Failure.decode }
    audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: false)
    length = audio.length
    let rate = audio.processingFormat.sampleRate
    guard length > 0, rate.isFinite, rate >= 2, rate <= Double(AVAudioFrameCount.max)
    else { throw LocalOfflineTranscription.Failure.decode }
    blockSize = min(AVAudioFramePosition(rate / 2), 65_536)
    packetPadding = min(blockSize, max(0, AVAudioFramePosition(source.mFramesPerPacket) - 1))
  }

  func next() throws -> [Float]? {
    try Task.checkCancellation()
    let remaining = length - audio.framePosition
    guard remaining > 0 else {
      guard sampleCount > 0 else { throw LocalOfflineTranscription.Failure.decode }
      return nil
    }
    return try autoreleasepool {
      // AMR、AC-3 等可能把末包填充计入 length。把不足一包的尾巴与上一块合读，
      // 让最后一次成功读取给出实际帧数，避免在真实 EOF 后再读一次。仍然只分配有界缓冲。
      let finalBlock = remaining <= blockSize + packetPadding
      let size = AVAudioFrameCount(finalBlock ? remaining : blockSize)
      guard let input = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: size)
      else { throw TranscriptionAudioError.bufferAllocationFailed }
      try audio.read(into: input, frameCount: size)
      guard input.frameLength > 0 else { throw LocalOfflineTranscription.Failure.decode }
      let finalCount: AVAudioFrameCount?
      if finalBlock {
        guard (0...packetPadding).contains(length - audio.framePosition) else {
          throw LocalOfflineTranscription.Failure.decode
        }
        length = audio.framePosition
        // 末块包含重采样器积存的尾样本（例如 44.1 kHz），按实读长度裁掉滤波填充。
        guard let total = Int(exactly: (estimatedSeconds * 16_000).rounded()), total > sampleCount,
          let count = AVAudioFrameCount(exactly: total - sampleCount)
        else { throw LocalOfflineTranscription.Failure.decode }
        finalCount = count
      } else {
        finalCount = nil
      }
      let mono = try converter.convert(
        SendablePCMBuffer(copying: input).value, finalFrameCount: finalCount)
      guard let channel = mono.floatChannelData?[0] else { throw LocalOfflineTranscription.Failure.decode }
      sampleCount += Int(mono.frameLength)
      return Array(UnsafeBufferPointer(start: channel, count: Int(mono.frameLength)))
    }
  }
}

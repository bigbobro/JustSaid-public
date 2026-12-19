import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

enum TranscriptionAudioError: LocalizedError {
  case bufferAllocationFailed
  case converterUnavailable
  case conversionFailed(String)

  var errorDescription: String? {
    switch self {
    case .bufferAllocationFailed:
      return "无法为速记复制音频缓冲区"
    case .converterUnavailable:
      return "无法创建速记音频格式转换器"
    case .conversionFailed(let detail):
      return "速记音频格式转换失败：\(detail)"
    }
  }
}

final class SendablePCMBuffer: @unchecked Sendable {
  let value: AVAudioPCMBuffer

  init(copying buffer: AVAudioPCMBuffer) throws {
    guard
      let copy = AVAudioPCMBuffer(
        pcmFormat: buffer.format,
        frameCapacity: buffer.frameLength
      )
    else {
      throw TranscriptionAudioError.bufferAllocationFailed
    }

    copy.frameLength = buffer.frameLength
    let sourceBuffers = UnsafeMutableAudioBufferListPointer(
      buffer.mutableAudioBufferList
    )
    let destinationBuffers = UnsafeMutableAudioBufferListPointer(
      copy.mutableAudioBufferList
    )
    guard sourceBuffers.count == destinationBuffers.count else {
      throw TranscriptionAudioError.bufferAllocationFailed
    }

    for index in sourceBuffers.indices {
      let source = sourceBuffers[index]
      var destination = destinationBuffers[index]
      let byteCount = Int(source.mDataByteSize)
      guard
        let sourceData = source.mData,
        let destinationData = destination.mData,
        byteCount <= Int(destination.mDataByteSize)
      else {
        throw TranscriptionAudioError.bufferAllocationFailed
      }
      memcpy(destinationData, sourceData, byteCount)
      destination.mDataByteSize = source.mDataByteSize
      destinationBuffers[index] = destination
    }

    value = copy
  }

  /// 同样是私有拷贝，只把声明的采样率换成实测送帧速率(样本字节不变)，供系统声速率校正用
  /// (`SystemAudioRateCorrector`)。放在这里而不是返回裸 buffer:拷贝过程中源和目标的指针一起传给
  /// memcpy,Swift 6 的区域分析会把拷贝并进源 buffer 的区域，裸 buffer 就不能 `sending` 给转换器。
  init(relabeling buffer: AVAudioPCMBuffer, sampleRate: Double) throws {
    var description = buffer.format.streamDescription.pointee
    description.mSampleRate = sampleRate
    let format: AVAudioFormat? =
      if let layout = buffer.format.channelLayout {
        AVAudioFormat(streamDescription: &description, channelLayout: layout)
      } else {
        AVAudioFormat(streamDescription: &description)
      }
    guard
      let format,
      let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength)
    else {
      throw SystemAudioRateCorrectionError.relabelFailed("无法分配缓冲区")
    }
    copy.frameLength = buffer.frameLength
    let source = UnsafeMutableAudioBufferListPointer(
      UnsafeMutablePointer(mutating: buffer.audioBufferList))
    let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    guard source.count == destination.count else {
      throw SystemAudioRateCorrectionError.relabelFailed("缓冲区数量不一致")
    }
    for index in 0..<source.count {
      let byteCount = Int(source[index].mDataByteSize)
      guard
        byteCount <= Int(destination[index].mDataByteSize),
        let from = source[index].mData,
        let to = destination[index].mData
      else {
        throw SystemAudioRateCorrectionError.relabelFailed("缓冲区大小不一致")
      }
      memcpy(to, from, byteCount)
      destination[index].mDataByteSize = UInt32(byteCount)
    }
    value = copy
  }
}

final class PCMBufferConverter: @unchecked Sendable {
  let outputFormat: AVAudioFormat

  private var converter: AVAudioConverter?
  private var inputFormat: AVAudioFormat?
  private let primeMethod: AVAudioConverterPrimeMethod
  private let downmix: Bool

  init(
    outputFormat: AVAudioFormat, primeMethod: AVAudioConverterPrimeMethod = .normal,
    downmix: Bool = false
  ) {
    self.outputFormat = outputFormat
    self.primeMethod = primeMethod
    self.downmix = downmix
  }

  /// 文件最后一块通知转换器排空，并将输出限制在源文件结束位置。采集继续按块取数。
  func convert(
    _ input: sending AVAudioPCMBuffer, finalFrameCount: AVAudioFrameCount? = nil
  ) throws -> AVAudioPCMBuffer {
    if input.format == outputFormat {
      return try SendablePCMBuffer(copying: input).value
    }

    if inputFormat != input.format {
      inputFormat = input.format
      converter = AVAudioConverter(from: input.format, to: outputFormat)
      converter?.primeMethod = primeMethod
      if downmix && input.format.channelCount > 1 { converter?.downmix = true }
    }
    guard let converter else {
      throw TranscriptionAudioError.converterUnavailable
    }

    let rateRatio = outputFormat.sampleRate / input.format.sampleRate
    let frameCapacity = finalFrameCount ?? AVAudioFrameCount(
      ceil(Double(input.frameLength) * rateRatio) + 32
    )
    guard
      let output = AVAudioPCMBuffer(
        pcmFormat: outputFormat,
        frameCapacity: max(frameCapacity, 1)
      )
    else {
      throw TranscriptionAudioError.bufferAllocationFailed
    }

    // The converter pulls its input synchronously through a Sendable block. The caller hands the
    // buffer over (`sending`), it waits in a mutex, and the block takes it out exactly once, so the
    // block owns nothing it did not take. Only a file's final buffer ends the stream.
    let pendingInput = Mutex<AVAudioPCMBuffer?>(input)
    var conversionError: NSError?
    let status = converter.convert(
      to: output,
      error: &conversionError
    ) { _, inputStatus in
      let buffer = pendingInput.withLock { pending in
        defer { pending = nil }
        return pending
      }
      guard let buffer else {
        inputStatus.pointee = finalFrameCount == nil ? .noDataNow : .endOfStream
        return nil
      }
      inputStatus.pointee = .haveData
      return buffer
    }

    if status == .error || conversionError != nil {
      throw TranscriptionAudioError.conversionFailed(
        conversionError?.localizedDescription ?? "未知错误"
      )
    }
    return output
  }
}

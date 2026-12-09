import AVFAudio
import Synchronization

/// The capture callback admits audio; only a successful engine.feed accepts it into
/// ASR. This ledger is shared by the two capture queues and the live AEC output queue.
final class RecordingTranscriptionDelivery: Sendable {
  struct Counts: Sendable {
    var admitted: UInt64 = 0
    var fed: UInt64 = 0
    var rejected: UInt64 = 0
    var pending: UInt64 { admitted - min(admitted, fed + rejected) }
  }
  private let counts = Mutex<[AudioSource: Counts]>([:])

  func admit(_ buffer: AVAudioPCMBuffer, source: AudioSource) {
    counts.withLock { $0[source, default: Counts()].admitted += UInt64(buffer.frameLength) }
  }
  func fed(_ buffer: AVAudioPCMBuffer, source: AudioSource) {
    counts.withLock { $0[source, default: Counts()].fed += UInt64(buffer.frameLength) }
  }
  func rejected(_ buffer: AVAudioPCMBuffer, source: AudioSource) {
    counts.withLock { $0[source, default: Counts()].rejected += UInt64(buffer.frameLength) }
  }
  func snapshot(_ source: AudioSource) -> Counts {
    counts.withLock { $0[source] ?? Counts() }
  }
}

/// 两路采集回调送音频去的那个会中速记引擎。暂停中引擎被释放、继续时换成新建的那一个
/// (`docs/features/manual-pause/prd.md`「暂停时的资源占用」),回调本身不换:
/// 采集源起的时候就把回调交出去了,重新起采集源也沿用同一个回调。
/// 空着(引擎已释放或重新加载失败)时送来的音频记成没被速记接收。
final class LiveTranscriberSlot: Sendable {
  private let engine: Mutex<(any TranscriberEngine)?>

  init(_ engine: any TranscriberEngine) {
    self.engine = Mutex(engine)
  }

  var current: (any TranscriberEngine)? { engine.withLock { $0 } }

  func replace(with next: (any TranscriberEngine)?) {
    engine.withLock { $0 = next }
  }
}

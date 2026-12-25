import AVFAudio
import Foundation
import JustSaidCore

/// 取登记所用的一段。盘暂时不可读和录音确定不存在要分开，前者只允许重试。
enum MergeVoiceSample: Sendable {
  case available(MeetingPaths, VoiceprintMeeting, String)
  case deleted, reading, outdated, offline, unreadable

  var explanation: String? {
    switch self {
    case .deleted: "录音已经删了，听不了。"
    case .reading: "声音是朗读登记的，听不了。"
    case .outdated: "声音是旧版本记的，用不了了。"
    case .unreadable: "录音暂时读不出来，请重试。"
    default: nil
    }
  }

  var canForget: Bool {
    switch self {
    case .deleted, .reading, .outdated: true
    default: false
    }
  }

  @concurrent static func load(_ profiles: [VoiceprintProfile], in store: MeetingStore) async -> [UUID: Self] {
    guard store.isStorageReachable() else {
      return Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, .offline) })
    }
    let library = store.meetingListing()
    var result: [UUID: Self] = [:]
    for profile in profiles {
      guard profile.compatible else { result[profile.id] = .outdated; continue }
      let sources = profile.meetings.filter { $0.track != .reading }
      guard !sources.isEmpty else {
        result[profile.id] = profile.meetings.isEmpty ? .deleted : .reading
        continue
      }
      var unreadable = !library.complete
      for source in sources {
        guard let record = library.records.first(where: { $0.metadata.id == source.meetingID }) else { continue }
        let audio = record.paths.audio(of: source.track == .microphone ? .me : .others)
        do {
          if try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 > 0 {
            result[profile.id] = .available(record.paths, source, record.metadata.title)
            break
          }
        } catch CocoaError.fileReadNoSuchFile {
          continue
        } catch { unreadable = true }
      }
      if result[profile.id] == nil {
        result[profile.id] = store.isStorageReachable() ? (unreadable ? .unreadable : .deleted) : .offline
      }
    }
    return result
  }
}

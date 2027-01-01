import Foundation
import Synchronization

/// 命令一次读下来的一场会。只有确定内容属于这场会、转写又和会议信息对得上，才有正文。
package struct MeetingReading: Sendable {
  package enum Body: Sendable {
    case readable(MeetingContent)
    /// 文件夹里混了另一场会，分不清内容是谁的。
    case mixedFolder
    /// 转写和会议信息对不上：正在换新转写、换到一半退出了，或转写文件被别的程序改过。
    /// 拿现在的排除去配这份正文，会把排除过的人带出来，所以哪一样正文都不给。
    case unsettled
  }

  package let paths: MeetingPaths
  package let metadata: MeetingMetadata
  package let body: Body

  package var content: MeetingContent? {
    if case .readable(let content) = body { return content }
    return nil
  }
}

/// 同一次读取里的转写、纪要和补充记录。出口都要说明要不要含排除的内容，拿不到没核对过的正文。
package struct MeetingContent: Sendable {
  package struct Minutes: Sendable {
    package let text: String
    package let isEnglish: Bool
    /// 和现在的稿子对不上时的那一句，和 App 里一样。
    package let notice: String?
    package let fingerprint: String
  }

  package enum MinutesAccess: Sendable {
    case given(Minutes)
    /// 这场会有排除，这份纪要不是照现在这些排除生成的，或没有记录。
    case mayContainExcluded
    case missing
  }

  package enum NotesAccess: Sendable {
    case given(text: String, fingerprint: String)
    case allExcluded
    case missing
  }

  package enum LiveAccess: Sendable {
    case given(LiveTranscript)
    /// 会中转写只分「我」和「对方」，认不出哪几句是整个排除的那个人说的。
    case speakerExcluded
    case allExcluded, empty, missing, unreadable
  }

  package struct LiveTranscript: Sendable {
    package enum Standing: Sendable { case independent, sameSource, uncertain, onlyRecord }

    package let segments: [TranscriptSegment]
    package let omitted: Int
    package let standing: Standing
    package let fingerprint: String
  }

  package let transcript: MeetingTranscriptSnapshot
  package let hasLiveTranscript: Bool
  private let liveFile: LiveFile?
  private let minutes: Minutes?
  private let minutesFollowExclusions: Bool
  private let rawNotes: String?
  private let images: [NoteImage]
  private let policy: ExclusionPolicy

  private enum LiveFile: Sendable {
    case missing, unreadable
    case segments([TranscriptSegment])

    init(_ url: URL) {
      guard FileManager.default.fileExists(atPath: url.path) else {
        self = .missing
        return
      }
      self = (try? LiveTranscriptWriter.read(from: url)).map(Self.segments) ?? .unreadable
    }
  }

  fileprivate init(
    _ transcript: MeetingTranscriptSnapshot, at paths: MeetingPaths, in store: MeetingStore, includingLive: Bool
  ) {
    self.transcript = transcript
    hasLiveTranscript =
      ((try? FileManager.default.attributesOfItem(atPath: paths.liveTranscript.path))?[.size] as? Int ?? 0) > 0
    liveFile = includingLive ? LiveFile(paths.liveTranscript) : nil
    policy = ExclusionPolicy(metadata: transcript.metadata)
    images = store.noteImages(at: paths, meetingID: transcript.metadata.id)
    rawNotes = MeetingArtifacts.notes(at: paths)

    let chinese = store.formalMinutes(paths.minutesFull, at: paths) ?? store.formalMinutes(paths.minutes, at: paths)
    guard let file = chinese ?? store.formalMinutes(paths.minutesEnglish, at: paths) else {
      minutes = nil
      minutesFollowExclusions = false
      return
    }
    // 从这里往下只用 `file` 这一份内容：核对完、输出前 App 换了纪要，给出去的仍是核对过的。
    let input = store.minutesInput(of: file, transcript: transcript, at: paths)
    let notice = input.freshness.notice
    minutes = Minutes(
      text: transcript.renderMinutes(
        String(decoding: file.data, as: UTF8.self),
        names: notice == nil ? transcript.speakerNames(attribution: input.speakers?.recorded) : [:]),
      isEnglish: chinese == nil, notice: notice, fingerprint: MinutesFingerprint.hex(of: file.data))
    // 纪要文件和所依据的转写都对得上才算。换了发言人不影响哪些句子被排除。
    let used = input.speakers?.otherwise == .current
      ? transcript.metadata.minutesInputFingerprints?[file.url.lastPathComponent]?.exclusionRules : nil
    minutesFollowExclusions = !policy.hasExclusions
      || used != nil && used == (try? ExclusionPolicy.rulesFingerprint(of: transcript.metadata))
  }

  /// 最新的正式中文稿；没有中文、只有英文时是英文稿。
  package func minutes(includingExcluded: Bool) -> MinutesAccess {
    guard let minutes else { return .missing }
    return includingExcluded || minutesFollowExclusions ? .given(minutes) : .mayContainExcluded
  }

  /// 和交给模型的那份同一套规则：手写的都在，碰到闲聊的标记重点不带提炼的那句。
  package func notes(includingExcluded: Bool, addressesAt paths: MeetingPaths? = nil) -> NotesAccess {
    var rawNotes = self.rawNotes ?? ""
    var text = includingExcluded ? rawNotes : policy.filterNotes(rawNotes, forModel: true)
    let store = paths.map { MeetingStore(rootDirectory: $0.directory.deletingLastPathComponent()) }
    let indexed = paths.flatMap { store?.indexedNoteImages(at: $0, meetingID: transcript.metadata.id) } ?? []
    for image in images {
      var line = NotesWriter.line(elapsed: image.elapsed, text: image.caption, suffix: nil)
      if let paths, let store {
        guard let url = try? store.imageAddress(image, at: paths) else { continue }
        let summary = indexed
          .first { $0.originalRecord == image.originalRecord }?.summary
        line += "\n  截图（\(summary ?? "暂无简述")）：<\(url.absoluteString)>"
      } else if image.caption.isEmpty { continue }
      text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + line + "\n"
      rawNotes += "\n" + line
    }
    guard !rawNotes.isEmpty else { return .missing }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .allExcluded }
    return .given(text: text, fingerprint: MinutesFingerprint.hex(of: Data(rawNotes.utf8)))
  }

  /// 只有 `readings(of:includingLive:)` 说了要，才读过它。
  package func live(includingExcluded: Bool) -> LiveAccess {
    let segments: [TranscriptSegment]
    switch liveFile {
    case nil: preconditionFailure("会中转写没有读进来")
    case .missing: return .missing
    case .unreadable: return .unreadable
    case .segments(let read): segments = read
    }
    guard !segments.isEmpty else { return .empty }
    guard includingExcluded || !policy.excludesSpeakers else { return .speakerExcluded }
    let kept = includingExcluded ? segments : segments.filter { !policy.overlaps(from: $0.t0, to: $0.t1) }
    guard !kept.isEmpty else { return .allExcluded }
    let standing: LiveTranscript.Standing =
      switch transcript.verifiedSource {
      case .noTranscript: .onlyRecord
      case .liveTranscript: .sameSource
      case .uncertain: .uncertain
      case .localOffline, .cloudBatch: .independent
      }
    let raw = segments.map { "\($0.t0) \($0.t1) \($0.source.rawValue) \($0.text)" }.joined(separator: "\n")
    return .given(.init(
      segments: kept, omitted: segments.count - kept.count, standing: standing,
      fingerprint: MinutesFingerprint.hex(of: Data(raw.utf8))))
  }

  /// 默认那份原稿略去了几处，一共多久。最后一句没有说完的时刻，和会后选段一样按 30 秒算。
  package var omissions: (count: Int, seconds: TimeInterval) {
    guard let text = transcript.transcript else { return (0, 0) }
    let starts = TranscriptSpeakerNaming.rows(in: text).map { row -> TimeInterval? in
      guard case .speech(let line) = row else { return nil }
      return TranscriptAnchor(timecode: line.timestamp).seconds
    }
    let kept = policy.filterTranscriptWithLineIndices(text).originalLineIndices
    var result: (count: Int, seconds: TimeInterval) = (0, 0)
    for (position, index) in kept.enumerated() where index == nil {
      let first = position == 0 ? 0 : (kept[position - 1] ?? -1) + 1
      let next = position + 1 < kept.count ? kept[position + 1] ?? starts.count : starts.count
      let removed = starts[first..<next].compactMap { $0 }
      result.count += 1
      guard let start = removed.first, let last = removed.last else { continue }
      let end = starts[next...].lazy.compactMap { $0 }.first
        ?? min(last + 30, transcript.metadata.recordedDuration ?? .infinity)
      result.seconds += max(end, last) - start
    }
    return result
  }

  package var excludedLinesFingerprint: String {
    policy.excludedLinesFingerprint(in: transcript.transcript ?? "")
  }
}

extension MeetingTranscriptSnapshot {
  /// 完整转写给人看的样子，App「复制整理后全文」和命令取原稿都用这一份。
  /// 先按原始标签去掉闲聊，再套名字；顺序反了，整个排除的人和逐句更正都会对不上。
  package func transcriptText(includingExcluded: Bool) -> String? {
    guard let transcript else { return nil }
    let policy = includingExcluded ? ExclusionPolicy.none : ExclusionPolicy(metadata: metadata)
    return policy.filterTranscriptApplyingNames(
      transcript, names: metadata.speakerNames ?? [:], overrides: metadata.speakerOverrides ?? [:],
      attributions: speakerAttributions)
  }

  /// 原稿逐行，套上现在的名字和局部更正。界面、检索都从这里取。
  package var displayRows: [TranscriptDisplayRow] {
    TranscriptSpeakerNaming.rows(
      in: transcript ?? "", names: metadata.speakerNames ?? [:], overrides: metadata.speakerOverrides ?? [:],
      attributions: speakerAttributions)
  }
}

extension MeetingStore {
  /// 读一批会，顺序和传进来的一样。不写盘，也不记诊断。
  /// 读的时候正在变、或转写和会议信息对不上的，隔半秒一起重读一次。
  /// 要用的正文都在这里读进内存，返回后仅在显式取补充记录地址时复核截图身份和原图。
  package func readings(of records: [MeetingRecord], includingLive: Bool = false) -> [MeetingReading] {
    let readOnce = { @Sendable (record: MeetingRecord) in self.readOnce(record, includingLive: includingLive) }
    var readings = records.concurrentMap(readOnce)
    let unsettled = readings.indices.filter {
      if case .unsettled = readings[$0].body { return true }
      return false
    }
    guard !unsettled.isEmpty else { return readings }
    Thread.sleep(forTimeInterval: 0.5)
    for (index, reading) in zip(unsettled, unsettled.map { records[$0] }.concurrentMap(readOnce)) {
      readings[index] = reading
    }
    return readings
  }

  private func readOnce(_ record: MeetingRecord, includingLive: Bool) -> MeetingReading {
    let paths = record.paths
    func result(_ metadata: MeetingMetadata, _ body: MeetingReading.Body) -> MeetingReading {
      MeetingReading(paths: paths, metadata: metadata, body: body)
    }
    // App 发布新转写时先换 meeting.json 再换正文，两个文件要读到同一刻的才算数。
    let before = [paths.metadata, paths.transcript].map(FileVersion.init)
    func isMixed() -> Bool { fileOfAnotherMeeting(at: paths) != nil }
    guard !isMixed() else { return result(record.metadata, .mixedFolder) }
    guard let snapshot = try? readNamedTranscript(at: paths), snapshot.metadata.id == record.metadata.id else {
      return result(record.metadata, .unsettled)
    }
    let content = MeetingContent(snapshot, at: paths, in: self, includingLive: includingLive)
    // 另一场会的文件可能在读的途中同步进来，正文都读完了再查一次。
    guard !isMixed() else { return result(snapshot.metadata, .mixedFolder) }
    let recorded = snapshot.metadata.transcriptSource?.transcriptFingerprint
    guard recorded == nil || recorded == snapshot.transcriptFingerprint,
      before == [paths.metadata, paths.transcript].map(FileVersion.init)
    else { return result(snapshot.metadata, .unsettled) }
    return result(snapshot.metadata, .readable(content))
  }
}

/// App 换文件都是写临时文件再改名，换过的一定是另一个 inode。没有这个文件也是一种版本。
private struct FileVersion: Equatable {
  private let inode: UInt64
  private let size: Int64
  private let modified: [Int]

  init(_ url: URL) {
    var info = stat()
    let exists = stat(url.path, &info) == 0
    inode = exists ? info.st_ino : 0
    size = exists ? info.st_size : -1
    modified = exists ? [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec] : []
  }
}

extension Array where Element: Sendable {
  /// 各项互不依赖，多核一起跑，结果按原来的顺序。
  func concurrentMap<Result: Sendable>(_ transform: @Sendable (Element) -> Result) -> [Result] {
    let results = Mutex([Result?](repeating: nil, count: count))
    withoutActuallyEscaping(transform) { transform in
      DispatchQueue.concurrentPerform(iterations: count) { index in
        let result = transform(self[index])
        results.withLock { $0[index] = result }
      }
    }
    return results.withLock { $0.compactMap(\.self) }
  }
}

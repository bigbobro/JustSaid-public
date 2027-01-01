import Foundation
import JustSaidCore

/// 取内容。正文只进文件，输出里只有地址和说明。
enum GetCommand {
  static let localNamesNotice = "本机昵称读不出，发言人只写编号。"

  /// 一样内容取出来的结果。
  private enum Extract {
    case document(SavedDocument, notes: [String])
    case notGiven(String)
  }

  static func run(_ options: Arguments.Get, in store: MeetingStore) -> ([String], JustSaidCommand.ExitCode) {
    var blocks: [String] = []
    var records: [MeetingRecord] = []
    var code = JustSaidCommand.ExitCode.done
    let listing = store.meetingListing()
    for id in options.meetings {
      switch find(id, in: listing) {
      case .success(let record): records.append(record)
      case .failure(let problem):
        blocks.append(problem.message)
        code = problem.code
      }
    }
    // 编号有一个对不上就一样也不存，免得少取一场却没人发现。
    guard blocks.isEmpty else { return (blocks, code) }

    let meetingKinds = options.kinds.filter { $0 != .dictionary }
    let count = records.count * meetingKinds.count + (options.kinds.contains(.dictionary) ? 1 : 0)
    let place: Destination
    do {
      place = try Destination(options.output, documents: count, library: store.rootDirectory)
    } catch {
      return ([error.localizedDescription], .usage)
    }

    let format = DisplayFormat()
    var extracts: [(name: String, Extract)] = []
    for reading in store.readings(of: records, includingLive: options.kinds.contains(.live)) {
      let title = "「\(DisplayFormat.oneLine(reading.metadata.title))」"
      if case .readable(let content) = reading.body {
        extracts += meetingKinds.map { kind in
          (title + kind.rawValue, extract(
            kind, from: content, reading: reading, includingExcluded: options.includingExcluded, format: format))
        }
      } else {
        extracts.append((title, .notGiven(state(of: reading) ?? "正文暂时读不了。")))
      }
    }
    if options.kinds.contains(.dictionary) { extracts.append(("词典", dictionary())) }

    for (name, extract) in extracts {
      switch extract {
      case .notGiven(let reason):
        blocks.append("\(name)：没有存文件。\(reason)")
        code = .notGiven
      case .document(let document, let notes):
        do {
          let outcome = try document.save(in: place.directory, named: place.fileName)
          blocks.append((describe(outcome, kind: document.kind) + notes).joined(separator: "\n"))
        } catch {
          blocks.append("\(name)：没有存成。写不进 \(place.directory.path)：\(error.localizedDescription)")
          code = .notGiven
        }
      }
    }
    return ([blocks.joined(separator: "\n\n")], code)
  }

  /// 正文读不了、或还没有完整转写时说一句。
  static func state(of reading: MeetingReading) -> String? {
    switch reading.body {
    case .mixedFolder: return "这场会的文件夹里混了另一场会，无法确定内容属于哪场会，没有读正文。"
    case .unsettled: return "转写和会议信息对不上，可能正在换新转写，正文暂时读不了。"
    case .readable(let content):
      guard content.transcript.transcript == nil else { return nil }
      let state = reading.metadata.status == .recording ? "记录为录制中，还没有完整转写" : "还没有完整转写"
      return state + (content.hasLiveTranscript ? "，只有会中转写。" : "，也没有会中转写。")
    }
  }

  struct Problem: Error {
    let message: String
    let code: JustSaidCommand.ExitCode
  }

  /// 按编号找一场，前几位就够。对不清时说明原因。
  static func find(
    _ id: String, in listing: (records: [MeetingRecord], complete: Bool, unreadable: Int)
  ) -> Result<MeetingRecord, Problem> {
    let matches = listing.records.filter { $0.metadata.id.uuidString.hasPrefix(id.uppercased()) }
    guard let first = matches.first else {
      let hint = listing.unreadable > 0 ? "另有 \(listing.unreadable) 场的会议信息读不出，可能是其中一场。" : ""
      return .failure(Problem(message: "没有找到编号是 \(id) 的会议。\(hint)", code: .notFound))
    }
    guard matches.count > 1 else { return .success(first) }
    guard Set(matches.map(\.metadata.id)).count > 1 else {
      return .failure(Problem(message: "编号 \(id) 有 \(matches.count) 个文件夹，无法确定是哪一个。", code: .notGiven))
    }
    let full = matches.map { "\($0.metadata.id.uuidString)  \(DisplayFormat.oneLine($0.metadata.title))" }
    return .failure(Problem(
      message: (["编号 \(id) 对上了 \(matches.count) 场，要写全："] + full).joined(separator: "\n"), code: .notGiven))
  }

  private static func describe(_ outcome: SavedDocument.Outcome, kind: ContentKind) -> [String] {
    switch outcome {
    case .unchanged(let url): return [url.path, "和以前存的这份一样，没有另存。"]
    case .saved(let url, nil): return [url.path]
    case .saved(let url, let changes?):
      let proofread = kind == .transcript && changes.inBody ? "原来的校对稿是照旧稿做的。" : ""
      return [url.path, "和「\(changes.from.lastPathComponent)」比，变的是\(changes.what)。旧的那份没有动。\(proofread)"]
    }
  }

  // MARK: - 各样内容

  private static func extract(
    _ kind: ContentKind, from content: MeetingContent, reading: MeetingReading, includingExcluded: Bool,
    format: DisplayFormat
  ) -> Extract {
    let meeting = reading.metadata
    let title = DisplayFormat.oneLine(meeting.title)
    let common = [
      ("会名", title), ("日期", format.minuteText(meeting.startedAt)), ("时长", DisplayFormat.duration(of: reading)),
    ]
    func document(
      _ facts: [(String, String)], _ versions: [(String, String)], otherwise: String, _ body: String, notes: [String]
    ) -> Extract {
      let label = kind.fileLabel + (includingExcluded ? "（含排除的内容）" : "")
      return .document(
        SavedDocument(
          heading: "\(title) \(label)", kind: kind, meetingID: meeting.id, includingExcluded: includingExcluded,
          facts: common + facts, versions: versions, otherwiseChanged: otherwise, body: body,
          fileName: SavedDocument.fileName(
            day: format.dayText(meeting.startedAt), title: title, kind: kind, includingExcluded: includingExcluded)),
        notes: notes)
    }
    let namesNotice = content.transcript.localNamesUnavailable ? [localNamesNotice] : []

    switch kind {
    case .transcript:
      guard let body = content.transcript.transcriptText(includingExcluded: includingExcluded),
        let version = content.transcript.transcriptFingerprint
      else { return .notGiven(state(of: reading) ?? "还没有完整转写。") }
      let omitted = content.omissions
      let omission = omitted.count == 0
        ? "没有" : includingExcluded
          ? "没有略去，含 \(omitted.count) 段排除的内容，共 \(DisplayFormat.length(omitted.seconds))"
          : "略去 \(omitted.count) 段闲聊，共 \(DisplayFormat.length(omitted.seconds))"
      let speakers = TranscriptSpeakerNaming.displaySpeakers(in: body).map(DisplayFormat.oneLine)
      return document(
        [
          ("发言人", speakers.isEmpty ? "没有" : speakers.joined(separator: "、")),
          ("转写来源", source(content.transcript.verifiedSource)), ("排除", omission),
        ] + (namesNotice.isEmpty ? [] : [("说明", localNamesNotice)]),
        [("转写版本", version), ("排除版本", content.excludedLinesFingerprint)],
        otherwise: "发言人的名字，或者那份文件被改过", body,
        notes: (omitted.count == 0 ? [] : [omission + "。"]) + namesNotice)

    case .live:
      switch content.live(includingExcluded: includingExcluded) {
      case .missing: return .notGiven("这场会没有会中转写。")
      case .unreadable: return .notGiven("会中转写读不出。")
      case .empty: return .notGiven("会中转写是空的，导入的录音就是这样。")
      case .allExcluded: return .notGiven("会中转写全在排除的时间里。")
      case .speakerExcluded:
        return .notGiven("这场会排除了整个发言人，会中转写只分「我」和「对方」，认不出哪几句是那个人说的。加 --include-excluded 取全文。")
      case .given(let live):
        let standing = standing(live.standing)
        let omitted = live.omitted == 0 ? [] : ["略去 \(live.omitted) 句排除的内容。"]
        let body = live.segments.map { segment in
          "[\(timecode(segment.t0))] \(segment.source == .me ? "我" : "对方")：\(DisplayFormat.oneLine(segment.text))"
        }
        return document(
          [("说明", standing)] + omitted.map { ("排除", $0) }, [("会中转写版本", live.fingerprint)],
          otherwise: "排除，或者那份文件被改过", body.joined(separator: "\n") + "\n", notes: [standing] + omitted)
      }

    case .minutes:
      switch content.minutes(includingExcluded: includingExcluded) {
      case .missing: return .notGiven("还没有正式纪要。")
      case .mayContainExcluded:
        return .notGiven("这场会有排除的内容，没法确认纪要已经去掉了它们。去 App 重新生成纪要，或者改取原稿。加 --include-excluded 照样取。")
      case .given(let minutes):
        let language = minutes.isEnglish ? "没有正式的中文稿，这是英文稿。" : nil
        let notes = [language, minutes.notice].compactMap(\.self) + namesNotice
        return document(
          notes.map { ("说明", $0) }, [("纪要版本", minutes.fingerprint)],
          otherwise: "发言人的名字，或者那份文件被改过", minutes.text, notes: notes)
      }

    case .notes:
      switch content.notes(includingExcluded: includingExcluded, addressesAt: reading.paths) {
      case .missing: return .notGiven("这场会没有补充记录。")
      case .allExcluded: return .notGiven("补充记录全在排除的时间里。")
      case .given(let text, let version):
        return document([], [("补充记录版本", version)], otherwise: "排除，或者那份文件被改过", text, notes: [])
      }

    case .dictionary: return dictionary()
    }
  }

  private static func dictionary() -> Extract {
    // 与云端精转共用热词名单，自动保留的客户和项目旧名不单独加入。
    let names = OutboundNames(dictionary: DictionaryStore(), roster: .shared)
    guard let words = try? names.lines() else { return .notGiven("词典读不出。") }
    guard !words.isEmpty else { return .notGiven("词典是空的。") }
    let body = words.joined(separator: "\n") + "\n"
    return .document(
      SavedDocument(
        heading: "JustSaid 词典", kind: .dictionary, meetingID: nil, includingExcluded: false,
        facts: [("说明", "一行一个词；等号右边是别人真的这么叫的称呼，不是错字")],
        versions: [("词典版本", MinutesFingerprint.hex(of: Data(body.utf8)))],
        otherwiseChanged: "那份文件被改过", body: body,
        fileName: SavedDocument.fileName(day: nil, title: "JustSaid", kind: .dictionary, includingExcluded: false)),
      notes: [])
  }

  private static func source(_ source: VerifiedTranscriptSource) -> String {
    switch source {
    case .cloudBatch: "云端精转"
    case .localOffline: "本机转写"
    case .liveTranscript: "会中转写整理"
    case .uncertain, .noTranscript: "来源不明"
    }
  }

  private static func standing(_ standing: MeetingContent.LiveTranscript.Standing) -> String {
    switch standing {
    case .independent: "会中转写和完整转写不是同一来源，只作旁证。"
    case .sameSource: "完整转写就是用会中转写整理的，不能当第二份证据。"
    case .uncertain: "分不清完整转写从哪来，会中转写不能当第二份证据。"
    case .onlyRecord: "还没有完整转写，只有会中转写，没法对照。"
    }
  }

  private static func timecode(_ time: TimeInterval) -> String {
    let total = time.isFinite ? max(0, Int(time)) : 0
    return String(format: "%02d:%02d:%02d", total / 3_600, total % 3_600 / 60, total % 60)
  }
}

/// `--out` 指的地方。
private struct Destination {
  /// 真实目录，软链接已经解开。核对的、写进去的和返回的都是它，链接后来改指别处也不受影响。
  let directory: URL
  /// nil 就用会名起文件名。
  let fileName: String?

  init(_ raw: String, documents: Int, library: URL) throws {
    let path = (raw as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: path).standardizedFileURL
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    let namesFile = !(exists && isDirectory.boolValue) && !path.hasSuffix("/")
      && ["md", "txt"].contains(url.pathExtension.lowercased())
    guard namesFile || !exists || isDirectory.boolValue else {
      throw Arguments.Invalid("--out 要写目录，或以 .md 结尾的文件名：\(url.path)")
    }
    guard !namesFile || documents == 1 else { throw Arguments.Invalid("一次取几份时，--out 要写目录。") }
    directory = Self.physical(namesFile ? url.deletingLastPathComponent() : url)
    fileName = namesFile ? url.lastPathComponent : nil

    // JustSaid 自己的资料只有 App 能写。
    let home = FileManager.default.homeDirectoryForCurrentUser
    // 系统盘不分大小写，比的时候也不分。
    let target = directory.path.lowercased()
    for own in [library, home.appendingPathComponent("JustSaid"), URL.applicationSupportDirectory.appendingPathComponent("JustSaid")]
    where (target + "/").hasPrefix(Self.physical(own).path.lowercased() + "/") {
      throw Arguments.Invalid("--out 不能写在 JustSaid 自己的资料目录里：\(url.path)")
    }
  }

  /// 目录可能还没有，从最深一段已经在的祖先解析软链接。
  private static func physical(_ url: URL) -> URL {
    var existing = url
    var missing: [String] = []
    while true {
      if let resolved = realpath(existing.path, nil) {
        defer { free(resolved) }
        return missing.reduce(URL(fileURLWithPath: String(cString: resolved), isDirectory: true)) {
          $0.appendingPathComponent($1, isDirectory: true)
        }
      }
      guard existing.path != "/" else { return url }
      missing.insert(existing.lastPathComponent, at: 0)
      existing.deleteLastPathComponent()
    }
  }
}

import Foundation
import JustSaidCore

enum FindCommand {
  static let defaultLimit = 10

  static func run(_ options: Arguments.Find, in store: MeetingStore) -> ([String], JustSaidCommand.ExitCode) {
    let format = DisplayFormat()
    func start(_ day: DateComponents, adding days: Int = 0) -> Date? {
      let day = DateComponents(year: day.year, month: day.month, day: day.day)
      return format.calendar.date(from: day).flatMap { format.calendar.date(byAdding: .day, value: days, to: $0) }
    }
    let report = MeetingSearch.run(
      MeetingQuery(
        terms: options.terms, since: options.since.flatMap { start($0) },
        before: options.until.flatMap { start($0, adding: 1) }, client: options.client, project: options.project,
        untaggedOnly: options.untaggedOnly),
      in: store)

    let shown = options.listsAll ? Int.max : defaultLimit
    let matches = report.matches.prefix(shown)
    let mentions = report.untaggedMentions.prefix(shown - matches.count)
    let total = report.matches.count + report.untaggedMentions.count
    var lines: [String] = []
    if total == 0 {
      lines.append("没有找到会议。")
    } else {
      let listed = matches.count + mentions.count
      lines.append("共 \(total) 场" + (listed < total ? "，先列 \(listed) 场，加 --all 列全部。" : "。"))
    }
    let ids = report.allIDs.map(\.uuidString)
    func append(_ match: MeetingSearchReport.Match) {
      lines += ["", entry(match, ids: ids, format: format)]
    }
    matches.forEach(append)
    if !report.untaggedMentions.isEmpty, let client = options.client {
      lines += ["", "未填客户，但内容里提到「\(client)」的 \(report.untaggedMentions.count) 场："]
      mentions.forEach(append)
    }

    var notes: [String] = []
    if report.unreadable > 0 { notes.append("另有 \(report.unreadable) 场的会议信息读不出，没有列在里面。") }
    if report.bodiesNotSearched > 0 {
      notes.append("有 \(report.bodiesNotSearched) 场的正文没有搜：正文暂时读不了，或文件夹里混了两场会。只比了会名、客户和项目。")
    }
    if report.minutesNotSearched > 0 {
      notes.append("有 \(report.minutesNotSearched) 场的纪要没有搜：可能含有后来排除的内容。")
    }
    if report.localNamesUnavailable { notes.append(GetCommand.localNamesNotice) }
    if !notes.isEmpty { lines += [""] + notes }
    return (lines, total == 0 ? .notFound : .done)
  }

  private static func entry(
    _ match: MeetingSearchReport.Match, ids: [String], format: DisplayFormat
  ) -> String {
    let meeting = match.reading.metadata
    let id = meeting.id.uuidString
    let short = String(id.prefix(8))
    let number = ids.count { $0.hasPrefix(short) } > 1 ? id : short
    func tag(_ value: String?) -> String {
      let value = DisplayFormat.oneLine(value ?? "")
      return value.isEmpty ? "未填" : value
    }
    var lines = [
      "\(number)  \(DisplayFormat.oneLine(meeting.title))",
      "  \(format.minuteText(meeting.startedAt)) · \(DisplayFormat.duration(of: match.reading))"
        + " · 客户：\(tag(meeting.client)) · 项目：\(tag(meeting.project))",
    ]
    if let snippet = match.snippet { lines.append("  \(snippet)") }
    if let state = GetCommand.state(of: match.reading) { lines.append("  \(state)") }
    return lines.joined(separator: "\n")
  }
}

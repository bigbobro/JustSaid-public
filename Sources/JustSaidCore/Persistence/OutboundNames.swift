import Foundation

/// 发哪些名字，只在这里算：云端精转、纪要、认名、挑新词、会中整理和本机热词都从这里取。
/// 只给单独建过的名字和叫法，不带编号、声音和所属客户。见产品骨架第 9 节。
///
/// 每次现读两个文件：会中改了词典或名册，下一次请求就用新的。
public struct OutboundNames: Sendable {
  package let dictionary: DictionaryStore
  package let roster: RosterStore

  package init(dictionary: DictionaryStore, roster: RosterStore) {
    self.dictionary = dictionary
    self.roster = roster
  }

  /// 词典读不出就抛错。名单读不出时照词典发，待恢复的跨文件操作仍暂停发送。
  package func entries() throws -> [DictionaryEntry] {
    var seen = Set<String>()
    return try rows().map(\.entry).filter { seen.insert($0.canonical).inserted }
  }

  /// 同一份名字，写成词典的样子给人看。没分过类的行照原文。
  package func lines() throws -> [String] {
    try rows().map { $0.line ?? DictionaryStore.line($0.entry.canonical, $0.entry.appellations) }
  }

  private struct Row {
    /// 词典里的原文。名册里来的没有。
    var line: String?
    var entry: DictionaryEntry
  }

  private func rows() throws -> [Row] {
    let lines = try dictionary.rawDictionaryLines
    do { return Self.rows(lines, roster: try roster.load()) }
    catch is RosterStore.RecoveryRequired { return [] }
    catch { return Self.rows(lines, roster: nil) }
  }

  static func entries(_ lines: [String], roster: Roster) -> [DictionaryEntry] {
    var seen = Set<String>()
    return rows(lines, roster: roster).map(\.entry).filter { seen.insert($0.canonical).inserted }
  }

  var knownForms: [String] {
    if let entries = try? entries() { return entries.flatMap(\.allSpokenForms) }
    return (try? roster.load().spelledEntries.flatMap { [$0.name] + $0.aliases }) ?? []
  }

  private static func rows(_ lines: [String], roster: Roster?) -> [Row] {
    let written = lines.compactMap { line in
      DictionaryEntry.parse(line).map { Row(line: line, entry: $0) }
    }
    guard var roster else { return written }
    roster.absorb(lines)
    let listed = roster.spelledEntries
    var owner: [String: Int] = [:]
    for (index, entry) in listed.enumerated() {
      for name in entry.terms.compactMap(\.canonical) { owner[name] = index }
    }

    // 已分类的名字沿用词典中的位置，每条只排一次。
    var waiting = listed.map(\.dictionaryEntry)
    var rows: [Row] = []
    for row in written {
      if let index = owner[row.entry.canonical] {
        if let entry = waiting[index] { rows.append(Row(entry: entry)) }
        waiting[index] = nil
      } else if !roster.removedTerms.contains(row.entry.canonical) {
        rows.append(row)
      }
    }
    // 词典里没有的接在最后，不把原来的词挤出热词上限。
    return Self.joined(rows + waiting.compactMap { $0 }.map { Row(entry: $0) })
  }

  /// 名册里来的和别的行同名时，合到先出现的那一条。只在词典里的行不动。
  private static func joined(_ rows: [Row]) -> [Row] {
    let spelled = Set(rows.filter { $0.line == nil }.map(\.entry.canonical))
    var written = Set<String>(), place: [String: Int] = [:], result: [Row] = []
    for row in rows {
      let name = row.entry.canonical
      guard spelled.contains(name) else {
        result.append(row)
        continue
      }
      // 词典里重名的第二行本来就不发，不能借着合并带出去。
      if row.line != nil, !written.insert(name).inserted { continue }
      guard let index = place[name] else {
        place[name] = result.count
        result.append(Row(entry: row.entry))
        continue
      }
      let known = result[index].entry.appellations
      result[index].entry = DictionaryEntry(
        canonical: name, appellations: known + row.entry.appellations.filter { !known.contains($0) })
    }
    return result
  }
}

/// 名册里单独建过的条目。不从会议、待办或所属客户补名字。
package protocol SpelledEntry {
  var name: String { get set }
  var aliases: [String] { get set }
  var terms: [Roster.ClaimedTerm] { get set }
}

extension Roster.Person: SpelledEntry {}
extension Roster.Client: SpelledEntry {}
extension Roster.Project: SpelledEntry {}

extension Roster {
  var spelledEntries: [any SpelledEntry] {
    [me] + people + clients.filter { $0.referenceOnly != true } + projects.filter { $0.referenceOnly != true }
  }
}

extension SpelledEntry {
  /// 名字空着时第一个叫法顶上，都没有就没有。
  fileprivate var dictionaryEntry: DictionaryEntry? {
    let forms = ([name] + aliases).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard let first = forms.first else { return nil }
    return DictionaryEntry(canonical: first, appellations: forms.filter { $0 != first })
  }
}

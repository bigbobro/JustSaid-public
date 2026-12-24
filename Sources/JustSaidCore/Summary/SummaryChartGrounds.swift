import Foundation

/// 图里几处内容共同靠着的原话。图是整张重发的，模型只能引用本轮原话，没变的部分靠哪几句由宿主记着。
public struct SummaryChartGround: Codable, Equatable, Sendable {
  let lines: [UUID]
  /// 内容在图里的位置，见 `SummaryChartGrounds.parts`。
  let parts: [String]
}

enum SummaryChartGrounds {
  /// 这一版图还在用的原话。没变的内容沿用原来的，改动和新增的算到本轮原话上，内容没了只支撑它的原话才去掉。
  /// 认不准时宁可多留：少留一句，那句标成闲聊以后图里的内容还会露在外面。
  /// 返回的 `grounds` 为 nil 时，每处内容都靠全部原话。
  static func carry(
    _ chart: SummaryVisualization, incoming: [SummaryQuotedLine], previous: SummaryBlock?
  ) -> (lines: [SummaryQuotedLine], grounds: [SummaryChartGround]?) {
    guard let oldLines = previous?.source?.lines, !oldLines.isEmpty else {
      return (incoming, nil)
    }
    let all = oldLines + incoming.filter { line in !oldLines.contains { same($0, line) } }
    // 文字原位改成图，无法把原句分到各格。
    guard let old = previous?.visualization else { return (all.sorted { $0.timestamp < $1.timestamp }, nil) }
    let fresh = Set(all.filter { line in incoming.contains { same($0, line) } }.map(\.id))
    let everything = Set(oldLines.map(\.id))
    let before = parts(old)
    let texts = Dictionary(before.map { ($0.key, $0.text) }, uniquingKeysWith: { first, _ in first })
    func support(_ key: String) -> Set<UUID> {
      previous?.grounds?.first { $0.parts.contains(key) }.map { Set($0.lines) } ?? everything
    }
    var known = 0
    var used = parts(chart).map { part -> (key: String, lines: Set<UUID>) in
      if let text = texts[part.key] {
        // 同一格即使换了整段说法，也可能只是把「八千」改写成「8000」；删格时才放下旧依据。
        known += 1
        let prior = support(part.key)
        return (part.key, text == part.text ? prior : prior.union(fresh))
      }
      let matches = before.filter { similar($0.text, part.text) || similar($0.key, part.key) }
      if !matches.isEmpty { known += 1 }
      return (part.key, matches.reduce(into: fresh) { $0.formUnion(support($1.key)) })
    }
    // 大半都对不上，多半是换了说法重写，不能当成旧内容都没了。
    if known * 2 < used.count { used = used.map { ($0.key, $0.lines.union(everything)) } }
    // 内容键来自非空的行名、节点等。单独记改标题的原话，后续改格子时仍能找回。
    let titleKey = ""
    if chart.title != old.title {
      used.append((titleKey, fresh))
    } else if previous?.grounds?.contains(where: { $0.parts.contains(titleKey) }) == true {
      used.append((titleKey, support(titleKey)))
    }
    let kept = used.reduce(into: Set<UUID>()) { $0.formUnion($1.lines) }
    let lines = all.filter { kept.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
    guard !lines.isEmpty else { return (all, nil) }
    let groups = Dictionary(grouping: used, by: \.lines).map { set, parts in
      SummaryChartGround(lines: lines.map(\.id).filter(set.contains), parts: parts.map(\.key))
    }.sorted { ($0.parts.first ?? "") < ($1.parts.first ?? "") }
    return (lines, groups.count == 1 ? nil : groups)
  }

  static func same(_ lhs: SummaryQuotedLine, _ rhs: SummaryQuotedLine) -> Bool {
    lhs.timestamp == rhs.timestamp && lhs.source == rhs.source && lhs.text == rhs.text
  }

  /// 图拆成一处一处：表格按「行 × 列」的一格，其余按一项、一个节点或一条边。
  static func parts(_ chart: SummaryVisualization) -> [(key: String, text: String)] {
    var result: [(key: String, text: String)] = []
    var seen: [String: Int] = [:]
    func add(_ key: String, _ texts: [String?]) {
      // 发言人标记存盘前后写法不同，不算内容变了。
      func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "{{", with: "").replacingOccurrences(of: "}}", with: "")
      }
      let key = plain(key)
      seen[key, default: 0] += 1
      let count = seen[key] ?? 1
      result.append((count == 1 ? key : "\(key)#\(count)", plain(texts.compactMap { $0 }.joined(separator: " "))))
    }
    switch chart {
    case .steps(_, let items): items.forEach { add($0.title, [$0.detail]) }
    case .timeline(_, let items):
      items.forEach { add($0.title, [$0.timeLabel, $0.interval, $0.owner, $0.detail, $0.relationToNext]) }
    case .nums(_, let items): items.forEach { add($0.label, [$0.value, $0.context]) }
    case .chain(_, let items): items.forEach { add($0.title, [$0.detail, $0.relationToNext]) }
    case .table(_, let table):
      for row in table.rows {
        let cells = row.cells.map(\.plainText)
        guard let head = cells.first else { continue }
        if cells.count == 1 { add(head, []) }
        for (header, cell) in zip(table.headers, cells).dropFirst() { add("\(head)|\(header)", [cell]) }
      }
    case .tree(_, let roots):
      func walk(_ nodes: [SummaryTreeNode], _ path: String) {
        for node in nodes {
          add(path + node.title, [node.detail])
          walk(node.children, path + node.title + "|")
        }
      }
      walk(roots, "")
    case .flow(_, let nodes, let edges):
      let titles = Dictionary(nodes.map { ($0.nodeID, $0.title) }, uniquingKeysWith: { first, _ in first })
      nodes.forEach { add($0.title, [$0.detail, $0.group]) }
      edges.forEach {
        add("\(titles[$0.from] ?? $0.from)→\(titles[$0.to] ?? $0.to)|\($0.label ?? "")", [$0.status?.rawValue])
      }
    }
    return result
  }

  /// 换了几个字、或一方是另一方的补充，算同一处内容。
  private static func similar(_ lhs: String, _ rhs: String) -> Bool {
    guard lhs.count >= 2, rhs.count >= 2 else { return !lhs.isEmpty && lhs == rhs }
    if lhs.contains(rhs) || rhs.contains(lhs) { return true }
    let left = Set(zip(lhs, lhs.dropFirst()).map { "\($0)\($1)" })
    let right = Set(zip(rhs, rhs.dropFirst()).map { "\($0)\($1)" })
    return Double(left.intersection(right).count * 2) >= 0.6 * Double(left.count + right.count)
  }
}

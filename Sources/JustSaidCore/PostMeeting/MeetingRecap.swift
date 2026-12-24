import Foundation

/// References are scoped to one immutable minutes document. Never reuse them across versions.
public struct MeetingRecap: Equatable, Sendable {
  public enum Item: Hashable, Codable, Sendable {
    case conclusion(Int)
    case discussion(Int)
    case decision(Int)
    case action(UUID)
    case question(Int)
  }

  public struct Links: Codable, Equatable, Sendable {
    public let byTopic: [Int: [Item]]
    public let withdrawn: [Item]

    public init(byTopic: [Int: [Item]], withdrawn: [Item] = []) {
      self.byTopic = byTopic
      self.withdrawn = withdrawn
    }
  }

  public struct Topic: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let chartIndices: [Int]
    public let items: [Item]
    public let withdrawn: [Item]
  }

  public let document: MeetingMinutesDocument
  public let topics: [Topic]
  public let unassignedCharts: [Int]
  public let unassigned: [Item]
  public let items: [Item]
  public let actions: [SummaryActionItem]
  public let withdrawn: [Item]

  public init(document: MeetingMinutesDocument, links: Links? = nil) {
    self.document = document
    let links = links ?? document.recapLinks
    let titles = document.topicTrail.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    let byTopic = links?.byTopic ?? Self.legacyLinks(titles: titles, actions: document.actionItems)
    let removed = Set(links?.withdrawn ?? [])

    // Build from the authoritative arrays, so dangling links cannot introduce content.
    var seen = Set<UUID>()
    let distinctActions = document.actionItems.filter { seen.insert($0.id).inserted }
    var ordered = document.coreConclusions.indices.map(Item.conclusion)
    ordered += document.keyDiscussions.indices.map(Item.discussion)
    ordered += document.decisions.indices.map(Item.decision)
    ordered += distinctActions.map { .action($0.id) }
    ordered += document.openQuestions.indices.map(Item.question)

    let current = ordered.filter { !removed.contains($0) }
    let history = ordered.filter(removed.contains)
    items = current
    withdrawn = history
    actions = distinctActions.filter { !removed.contains(.action($0.id)) }

    let charts = document.skeleton?.charts ?? []
    let grouped = Dictionary(grouping: charts.indices) { charts[$0].topic }
    var assigned = Set<Item>()
    topics = titles.indices.compactMap { index in
      guard !titles[index].isEmpty else { return nil }
      let indices = grouped[index] ?? []
      let members = Set(byTopic[index] ?? [])
      let active = current.filter(members.contains)
      let past = history.filter(members.contains)
      guard !active.isEmpty || !past.isEmpty || !indices.isEmpty else { return nil }
      assigned.formUnion(active)
      return Topic(id: index, title: titles[index], chartIndices: indices, items: active, withdrawn: past)
    }
    let placed = Set(topics.flatMap(\.chartIndices))
    unassignedCharts = charts.indices.filter { !placed.contains($0) }
    unassigned = current.filter { !assigned.contains($0) }
  }

  /// 生成和同版核对都按原始下标取讨论，避免过滤撤回项后关联错位。
  package var chartDiscussionLines: [String]? {
    guard let charts = document.skeleton?.charts, !charts.isEmpty else { return nil }
    var lines: [String] = []
    func appendDiscussion(_ title: String?, _ indices: [Int], _ items: [MeetingRecap.Item]) {
      let points = items.compactMap { item -> String? in
        guard case .discussion(let index) = item else { return nil }
        return document.keyDiscussions[index].text
      }
      guard !indices.isEmpty || !points.isEmpty else { return }
      if let title { lines += ["### \(TextAssetSanitizer.sanitize(title))", ""] }
      for index in indices {
        let chart = charts[index]
        if let visualization = chart.visualization {
          lines += OnePagerMarkdownRenderer.minutesLines(visualization)
        } else {
          lines += chart.fallback.map { "- \(TextAssetSanitizer.sanitize($0))" }
        }
        lines.append("")
      }
      if !points.isEmpty { lines += points.map { "- \(TextAssetSanitizer.sanitize($0))" } + [""] }
    }
    for topic in topics {
      appendDiscussion(topic.title, topic.chartIndices, topic.items)
    }
    appendDiscussion(topics.isEmpty ? nil : "其他", unassignedCharts, unassigned)
    if lines.last == "" { lines.removeLast() }
    return lines.map(Self.singleLine)
  }

  /// 每个 Markdown 条目只占一行，生成和同版核对时使用同一份投影。
  package static func singleLine(_ text: String) -> String {
    text.replacingOccurrences(of: #"\h*(?:\R\h*)+"#, with: " ", options: .regularExpression)
  }

  /// Only old documents without explicit links may fall back to a unique exact title.
  private static func legacyLinks(titles: [String], actions: [SummaryActionItem]) -> [Int: [Item]] {
    let indices = Dictionary(grouping: titles.indices, by: { titles[$0] })
    let identities = Dictionary(grouping: actions, by: \.id)
    var result: [Int: [Item]] = [:]
    for action in actions {
      guard identities[action.id]?.count == 1,
        let title = action.topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
        !title.isEmpty, let matches = indices[title], matches.count == 1,
        let index = matches.first
      else { continue }
      result[index, default: []].append(.action(action.id))
    }
    return result
  }
}

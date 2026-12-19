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
    public let items: [Item]
    public let withdrawn: [Item]
  }

  public let document: MeetingMinutesDocument
  public let topics: [Topic]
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

    var assigned = Set<Item>()
    topics = titles.indices.compactMap { index in
      guard !titles[index].isEmpty, let references = byTopic[index] else { return nil }
      let members = Set(references)
      let active = current.filter(members.contains)
      let past = history.filter(members.contains)
      guard !active.isEmpty || !past.isEmpty else { return nil }
      assigned.formUnion(active)
      return Topic(id: index, title: titles[index], items: active, withdrawn: past)
    }
    unassigned = current.filter { !assigned.contains($0) }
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

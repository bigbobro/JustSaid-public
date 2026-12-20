import Foundation

/// 只读改口前的那一版。图形 UUID 每次归一化都会重建，跨版身份只取会议与话题 UUID。
package struct LiveDiagramProposal: Equatable, Sendable {
  package let anchor: TranscriptAnchor
  package let diagram: SummaryVisualization

  /// 只从显示中的图往前找，遇到撤图、缺版或无关改动就停。不能穿过空档捡回更早的图。
  @concurrent package static func read(
    directory: URL, meetingID: UUID, topicID: UUID, current: SummaryVisualization,
    segments: [TranscriptSegment], excludedRanges: [ExcludedRange]
  ) async -> Self? {
    guard case .flow(_, let nodes, let edges) = current,
      let edge = edges.single(where: { $0.revision != nil }), let change = edge.revision,
      let before = change.previousAnchor.seconds, let revised = change.revisedAt.seconds,
      let now = edge.anchor?.seconds, before < revised, revised <= now,
      let origin = nodes.first(where: { $0.nodeID == edge.from })?.title,
      let target = nodes.first(where: { $0.nodeID == edge.to })?.title,
      target != change.previousTarget, nodes.single(where: { $0.title == origin }) != nil
    else { return nil }

    let paths = MeetingPaths(directory: directory)
    guard (try? MeetingIdentity.verify(directory: directory, expected: meetingID)) != nil,
      let files = try? FileManager.default.contentsOfDirectory(
        at: paths.summaryHistory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return nil }

    // Markdown 是提交点。同名 JSON 即使先写成功，也不能单独算一版。
    var versions: [Int: URL] = [:]
    for file in files where file.pathExtension == "md" {
      guard let sequence = Int(file.lastPathComponent.prefix(while: { $0.isNumber })),
        sequence > 0, versions.updateValue(file, forKey: sequence) == nil else { return nil }
    }
    guard versions.keys.max() == versions.count else { return nil }
    var sequence = versions.count
    while let file = versions[sequence], !Task.isCancelled {
      let url = file.deletingPathExtension().appendingPathExtension("json")
      guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0,
        let data = try? Data(contentsOf: url),
        let snapshot = try? StructuredArtifactCodec.decode(SummaryHistorySidecar.self, from: data),
        snapshot.version == 2, let topic = snapshot.topics.single(where: { $0.id == topicID }),
        topic.visualizations.count == 1, let graph = topic.visualizations.first,
        case .flow(_, let priorNodes, let priorEdges) = graph,
        sequence < versions.count || graph == current
      else { return nil }

      func name(_ id: String) -> String? { priorNodes.first { $0.nodeID == id }?.title }
      guard let from = priorNodes.single(where: { $0.title == origin }) else { return nil }
      let outgoing = priorEdges.filter { $0.from == from.nodeID }
      // 省略、拒收和稍后的确认都可保留同一次改口，只跨过这一条连续的关系。
      if outgoing.contains(where: {
        name($0.to) == target && $0.label == edge.label && $0.revision == change
      }) {
        sequence -= 1
        continue
      }

      // 原提议与改口后的条件措辞可以不同。不能把另一条同秒关系或已确认的旧路径叫作提议。
      guard let prior = outgoing.single(where: {
        name($0.to) == change.previousTarget && $0.anchor?.seconds == before
      }), prior.status == .proposed, graph.flowSourceStarts.allSatisfy({ $0 < revised }),
        priorNodes.allSatisfy({ $0.anchor?.seconds != nil }),
        priorEdges.allSatisfy({ $0.anchor?.seconds != nil && name($0.from) != nil && name($0.to) != nil }),
        Set(priorNodes.map(\.nodeID)).count == priorNodes.count
      else { return nil }

      let store = MeetingStore(rootDirectory: directory.deletingLastPathComponent())
      guard let metadata = try? store.read(from: paths), metadata.id == meetingID,
        metadata.status == .recording, metadata.endedAt == nil else { return nil }
      let policy = ExclusionPolicy(excludedRanges: (metadata.excludedRanges ?? []) + excludedRanges)
      let required = current.flowSourceStarts.union(graph.flowSourceStarts)
      var found: Set<TimeInterval> = []
      for segment in segments where segment.isFinal {
        let start = segment.t0.rounded(.down)
        guard required.contains(start) else { continue }
        // 同秒中任何实际发言被追标，这一秒都失去为图形作证的能力。
        guard !policy.isExcluded(time: segment.t0) else { return nil }
        found.insert(start)
      }
      guard required == found else { return nil }
      return Self(anchor: change.previousAnchor, diagram: graph)
    }
    return nil
  }
}

private extension Array {
  func single(where predicate: (Element) -> Bool) -> Element? {
    let matches = filter(predicate)
    return matches.count == 1 ? matches[0] : nil
  }
}

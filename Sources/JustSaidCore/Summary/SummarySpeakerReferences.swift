import Foundation

/// 只给界面和导出用的副本：把 `{{发言人 2}}` 换成昵称，没有昵称就写「发言人 2」。
/// 时间、标识和原话不变，盘上内容与发给模型的内容都用原件。
extension SummaryRichText {
  package func renderingSpeakers(_ names: [String: String]) -> Self {
    let texts = MeetingTranscriptSnapshot.renderSpeakerReferences(runs.map(\.text), names: names)
    return Self(runs: zip(texts, runs).map { SummaryTextRun($0, style: $1.style) })
  }
}

extension SummaryActionItem {
  package func renderingSpeakers(_ names: [String: String]) -> Self {
    func render(_ text: String) -> String {
      MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: names)
    }
    return Self(
      id: id, text: render(text), owner: owner.map(render), deadline: deadline.map(render),
      topicTitle: topicTitle.map(render), kind: kind, ownership: ownership, recordedAt: recordedAt,
      updates: updates.map { .init(id: $0.id, text: render($0.text), anchor: $0.anchor) },
      evidence: evidence, origin: origin)
  }
}

extension SummaryVisualization {
  package func renderingSpeakers(_ names: [String: String]) -> Self {
    func render(_ text: String) -> String {
      MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: names)
    }
    func tree(_ node: SummaryTreeNode) -> SummaryTreeNode {
      .init(
        id: node.id, title: render(node.title), detail: node.detail.map(render), children: node.children.map(tree),
        anchor: node.anchor, evidence: node.evidence)
    }
    switch self {
    case .steps(let title, let items):
      return .steps(title: render(title), items: items.map {
        .init(
          id: $0.id, title: render($0.title), detail: render($0.detail), isPrerequisite: $0.isPrerequisite,
          anchor: $0.anchor, evidence: $0.evidence)
      })
    case .table(let title, let table):
      return .table(title: render(title), table: SummaryTable(headers: table.headers.map(render), rows: table.rows.map {
        .init(id: $0.id, cells: $0.cells.map { $0.renderingSpeakers(names) }, anchor: $0.anchor, evidence: $0.evidence)
      }))
    case .timeline(let title, let items):
      return .timeline(title: render(title), items: items.map {
        .init(
          id: $0.id, timeLabel: render($0.timeLabel), title: render($0.title), detail: $0.detail.map(render),
          owner: $0.owner.map(render), interval: $0.interval.map(render), relationToNext: $0.relationToNext.map(render),
          anchor: $0.anchor, evidence: $0.evidence)
      })
    case .tree(let title, let roots):
      return .tree(title: render(title), roots: roots.map(tree))
    case .nums(let title, let items):
      return .nums(title: render(title), items: items.map {
        .init(
          id: $0.id, value: render($0.value), label: render($0.label), context: $0.context.map(render),
          anchor: $0.anchor, evidence: $0.evidence)
      })
    case .chain(let title, let items):
      return .chain(title: render(title), items: items.map {
        .init(
          id: $0.id, title: render($0.title), detail: $0.detail.map(render),
          relationToNext: $0.relationToNext.map(render), anchor: $0.anchor, evidence: $0.evidence)
      })
    case .flow(let title, let nodes, let edges):
      return .flow(
        title: render(title),
        nodes: nodes.map {
          .init(
            id: $0.id, nodeID: $0.nodeID, title: render($0.title), detail: $0.detail.map(render), anchor: $0.anchor,
            evidence: $0.evidence, group: $0.group.map(render), decision: $0.decision)
        },
        edges: edges.map {
          .init(
            id: $0.id, from: $0.from, to: $0.to, label: $0.label.map(render), feedbackMarked: $0.feedbackMarked,
            anchor: $0.anchor, status: $0.status,
            revision: $0.revision.map {
              .init(
                previousTarget: render($0.previousTarget), previousAnchor: $0.previousAnchor, revisedAt: $0.revisedAt)
            })
        })
    }
  }
}

extension MeetingTranscriptSnapshot {
  /// 会后问答的回答照哪份稿子、哪一套发言人写的。
  package static func referenceKey(_ fingerprint: String, attribution: String?) -> String {
    attribution.map { "\(fingerprint)/\($0)" } ?? fingerprint
  }

  /// 照现在这套发言人写的回答可以换上的名字。以前的回答没记归属，按原编号认。
  package var answerReferences: [String: [String: String]] {
    guard let transcriptFingerprint else { return [:] }
    let recorded = Self.referenceKey(transcriptFingerprint, attribution: modelAttribution.digest)
    var result = [recorded: modelAttribution.names]
    if modelAttribution.matches(nil) { result[transcriptFingerprint] = speakerNames(attribution: nil) }
    return result
  }

  /// 会中写下的编号只和会中速记稿是同一套。换成云端稿后编号重新排过，不能套那份稿的昵称。
  package func liveReferenceNames(_ names: [String: String]) -> [String: String] {
    // 纪要用的名字按现在的归属算，会中写的不知道后来的更正，用原编号那一套。
    verifiedSource == .liveTranscript && !names.isEmpty ? referenceNames : [:]
  }

  /// 纪要末尾的章节视图是会中话题，编号按会中那一套认，前面的正文按当前转写认。
  /// 还没有正式纪要时整份都是会中速记拼的，全按会中那一套认。
  package func renderMinutes(_ text: String, names: [String: String]) -> String {
    if MinutesHistoryWriter.isQuickDraftPlaceholder(text) {
      return Self.renderSpeakerReferences(text, names: liveReferenceNames(names))
    }
    guard let chapters = text.range(of: "\n## 章节视图\n", options: .backwards) else {
      return Self.renderSpeakerReferences(text, names: names)
    }
    return Self.renderSpeakerReferences(String(text[..<chapters.lowerBound]), names: names)
      + Self.renderSpeakerReferences(String(text[chapters.lowerBound...]), names: liveReferenceNames(names))
  }
}

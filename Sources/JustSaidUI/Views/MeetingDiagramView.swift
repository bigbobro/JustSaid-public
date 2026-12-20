import JustSaidCore
import SwiftUI

/// 七种表达仍共用 SummaryVisualization.makeView。图、原话和文字投影只读同一份关系。
struct MeetingDiagramView: View {
  private typealias V1 = Tokens.V1
  let title: String
  let nodes: [SummaryFlowNode]
  let edges: [SummaryFlowEdge]
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var scale
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.diagramHistory) private var history
  @State private var width: CGFloat = 0
  @State private var expanded = false

  private var kind: SummaryWidgetKind {
    if nodes.contains(where: { $0.group != nil }) { return .architecture }
    if nodes.contains(where: { $0.decision == true }) { return .workflow }
    return .flow
  }

  /// sidecar 也能直接解出 flow，不能假设一定走过最新归一化器。
  private var drawable: Bool {
    let ids = Set(nodes.map(\.nodeID))
    return !nodes.isEmpty && ids.count == nodes.count && nodes.count <= 8 && edges.count <= 12
      && edges.allSatisfy { ids.contains($0.from) && ids.contains($0.to) }
  }

  private var networkFits: Bool {
    let plan = FlowLayouter.plan(nodes: nodes, edges: edges)
    let columns = CGFloat(plan.layers.map(\.count).max() ?? 1)
    let usable = width - CGFloat(plan.channelCount) * FlowMetrics.channelWidth
    return usable + V1.Space.xs >= columns * (8 * scale.size(V1.Text.strong.size) + V1.Space.xs)
  }

  var body: some View {
    SummaryWidgetContainer(title: title, kind: kind) {
      VStack(alignment: .leading, spacing: V1.Space.sm) {
        if drawable && kind == .flow && networkFits {
          FlowNetworkPlot(nodes: nodes, edges: edges, onJumpToTranscript: onJumpToTranscript)
          changes()
          disclosure
        } else if drawable && kind != .flow,
          let layout = MeetingDiagramLayout(nodes: nodes, edges: edges, width: width, scale: scale)
        {
          diagram(layout)
          changes()
          disclosure
        } else if width > 0 {
          changes(revisionsOnly: true)
          proposalLink
          details
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width = $0 }
    }
  }

  private func diagram(_ layout: MeetingDiagramLayout) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(layout.bands.indices, id: \.self) { i in
        let band = layout.bands[i]
        RoundedRectangle(cornerRadius: V1.Radius.lg)
          .fill(V1.Color.paper2)
          .frame(width: band.frame.width, height: band.frame.height)
          .overlay(alignment: .topLeading) {
            Text(band.title)
              .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
              .foregroundStyle(V1.Color.ink2)
              .padding(V1.Space.sm)
          }
          .position(x: band.frame.midX, y: band.frame.midY)
      }
      Canvas { context, _ in
        for route in layout.routes { draw(route, in: context) }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      ForEach(nodes.indices, id: \.self) { i in
        let node = nodes[i]
        if let box = layout.boxes[node.nodeID] {
          source(node.title, anchor: node.anchor) {
            nodeLabel(node, box: box, highlighted: layout.highlighted.contains(node.nodeID))
          }
          .runtimeAccessibilityIdentifier("summary.flow.node.\(i)")
          .position(x: box.midX, y: box.midY)
        }
      }
      ForEach(edges.indices, id: \.self) { i in
        let edge = edges[i]
        if let label = edge.label, let box = layout.labels[i] {
          source(label, anchor: edge.anchor) {
            Text(label)
              .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
              .fixedSize()
              .foregroundStyle(layout.routes[i].accented ? V1.Color.accent : V1.Color.ink2)
              .frame(width: box.width, height: box.height)
              .contentShape(Rectangle())
          }
          .runtimeAccessibilityIdentifier("summary.flow.edge.\(i)")
          .position(x: box.midX, y: box.midY)
        }
      }
    }
    .frame(width: layout.width, height: layout.height)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("summary.flow.diagram")
  }

  private func nodeLabel(_ node: SummaryFlowNode, box: CGRect, highlighted: Bool) -> some View {
    let shape = DiagramNodeShape(decision: node.decision == true)
    return Text(node.title)
      .readingText(V1.Text.strong, size: scale.size(V1.Text.strong.size))
      .fixedSize()
      .foregroundStyle(highlighted ? V1.Color.accent : V1.Color.ink)
      .frame(width: box.width, height: box.height)
      .background(highlighted ? V1.Color.accentSoft : V1.Color.raised, in: shape)
      .overlay {
        shape.stroke(highlighted ? V1.Color.accent : V1.Color.recapTopicReadRule,
          lineWidth: V1.Size.controlRuleWidth)
      }
      .contentShape(shape)
  }

  private func draw(_ route: MeetingDiagramLayout.Route, in context: GraphicsContext) {
    let points = route.points
    guard let end = points.last, let previous = points.dropLast().last(where: { $0 != end }) else { return }
    let color = route.accented ? V1.Color.accent : V1.Color.controlRule
    var path = Path()
    path.addLines(points)
    context.stroke(path, with: .color(color), style: StrokeStyle(
      lineWidth: V1.Size.controlRuleWidth, lineCap: .round, lineJoin: .round,
      dash: route.dashed ? [V1.Space.s2xs, V1.Space.s2xs] : []))
    let angle = atan2(end.y - previous.y, end.x - previous.x)
    let d = V1.Space.s2xs
    var arrow = Path()
    arrow.move(to: end)
    for side: CGFloat in [-1, 1] {
      arrow.addLine(to: CGPoint(x: end.x - 2 * d * cos(angle) + side * d * sin(angle),
        y: end.y - 2 * d * sin(angle) - side * d * cos(angle)))
    }
    arrow.closeSubpath()
    context.fill(arrow, with: .color(color))
  }

  @ViewBuilder
  private func source<Label: View>(
    _ label: String, anchor: TranscriptAnchor?, @ViewBuilder content: () -> Label
  ) -> some View {
    if let anchor, let seconds = anchor.seconds, let onJumpToTranscript {
      let stamp = MeetingClock.label(anchor, usesHours: usesHours)
      Button { onJumpToTranscript(seconds) } label: { content() }
        .buttonStyle(.plain)
        .help("查看 \(stamp) 的原话")
        .accessibilityLabel("\(label)，查看 \(stamp) 的原话")
    } else {
      content()
    }
  }

  private var disclosure: some View {
    VStack(alignment: .leading, spacing: V1.Space.sm) {
      let layout = width < V1.Size.meetingRecapTextMinWidth
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: V1.Space.s2xs))
        : AnyLayout(HStackLayout(spacing: V1.Space.xs))
      layout {
        Button {
          expanded.toggle()
        } label: {
          HStack(spacing: V1.Space.s2xs) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
              .font(V1.Text.micro.font)
            Text(kind == .architecture ? "逐条核对组件和关系" : "逐条核对流程")
              .font(V1.Text.meta.font)
          }
          .foregroundStyle(V1.Color.ink2)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "已展开" : "已收起")
        .runtimeAccessibilityIdentifier("summary.flow.disclosure")
        proposalLink
      }
      if expanded { details }
    }
  }

  @ViewBuilder
  private var proposalLink: some View {
    if let history, let onJumpToTranscript, let edge = edges.first(where: { $0.revision != nil }) {
      let graph = SummaryVisualization.flow(title: title, nodes: nodes, edges: edges)
      if let match = history.resolve(graph) {
        let identity = DiagramProposalLink.Identity(
          directory: match.live.directory, meetingID: match.live.meetingID, topicID: match.topicID,
          edgeID: edge.id, exclusions: ExclusionPolicy(excludedRanges: history.excludedRanges).normalizedRanges)
        DiagramProposalLink(source: history, diagram: graph, onJump: onJumpToTranscript, identity: identity)
          .id(identity)
          .frame(maxWidth: .infinity, alignment: width < V1.Size.meetingRecapTextMinWidth ? .leading : .trailing)
      }
    }
  }

  private func name(_ id: String) -> String {
    nodes.first { $0.nodeID == id }?.title ?? id
  }

  @ViewBuilder
  private func stamp(_ anchor: TranscriptAnchor?) -> some View {
    if let anchor, anchor.seconds != nil {
      if let onJumpToTranscript {
        TranscriptAnchorButton(anchor: anchor, onJump: onJumpToTranscript).fixedSize()
      } else {
        Text(MeetingClock.label(anchor, usesHours: usesHours)).font(V1.Text.timecode.font).fixedSize()
          .foregroundStyle(V1.Color.ink3)
      }
    }
  }

  private func status(_ edge: SummaryFlowEdge) -> some View {
    Text(edge.status?.label ?? "已改口")
      .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
      .foregroundStyle(edge.status == .proposed ? V1.Color.warn : V1.Color.accent)
      .fixedSize()
  }

  private func changes(revisionsOnly: Bool = false) -> some View {
    ForEach(edges.indices, id: \.self) { i in
      let edge = edges[i]
      if edge.revision != nil || (!revisionsOnly && edge.status != nil) {
        VStack(alignment: .leading, spacing: V1.Space.s2xs) {
          // 同一句话可能同时提到两条汇入路径，终点和时刻都不足以指明哪一条获确认。
          if edges.indices.contains(where: { $0 != i && edges[$0].to == edge.to }) {
            markedRelation(edge)
          } else {
            HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
              status(edge)
              Text(name(edge.to)).foregroundStyle(V1.Color.content)
              stamp(edge.anchor)
            }
          }
          if let change = edge.revision {
            let previous = HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
              Text("原为\(change.previousTarget)")
              stamp(change.previousAnchor)
                .runtimeAccessibilityIdentifier("summary.flow.previous.\(i)")
            }
            let revised = HStack(spacing: V1.Space.xs) {
              Text("更正")
              stamp(change.revisedAt)
            }
            Group {
              if change.revisedAt.seconds == edge.anchor?.seconds {
                previous
              } else {
                ViewThatFits(in: .horizontal) {
                  HStack(spacing: V1.Space.sm) { previous; revised }.fixedSize()
                  VStack(alignment: .leading, spacing: V1.Space.s2xs) { previous; revised }
                }
              }
            }
            .foregroundStyle(V1.Color.ink3)
          }
        }
        .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func relation(_ edge: SummaryFlowEdge) -> some View {
    let condition = edge.label.map { " \($0)" } ?? ""
    let arrow = Image(systemName: "arrow.right")
    let origin = Text("\(name(edge.from))\(condition)")
    let target = Text("\(arrow) \(name(edge.to))")
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) { origin; target }.fixedSize()
      VStack(alignment: .leading, spacing: V1.Space.s3xs) { origin; target }
    }
    .foregroundStyle(V1.Color.content)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(name(edge.from))\(condition)，到\(name(edge.to))")
  }

  private func markedRelation(_ edge: SummaryFlowEdge) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
        relation(edge).fixedSize()
        status(edge)
        Spacer(minLength: 0)
        stamp(edge.anchor)
      }
      VStack(alignment: .leading, spacing: V1.Space.s2xs) {
        relation(edge)
        HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
          status(edge)
          Spacer(minLength: 0)
          stamp(edge.anchor)
        }
      }
    }
    .accessibilityElement(children: .contain)
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: V1.Space.xs) {
      ForEach(nodes.indices, id: \.self) { i in
        let node = nodes[i]
        HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
          if let group = node.group { Text(group).foregroundStyle(V1.Color.ink3) }
          if node.decision == true { Text("判断").foregroundStyle(V1.Color.ink3) }
          Text(node.title)
          if node.evidence == .toVerify { Text("待核").foregroundStyle(V1.Color.warn) }
          if node.evidence == .confirmed { Text("已确认").foregroundStyle(V1.Color.ink3) }
          if node.evidence == .corrected { Text("已修正").foregroundStyle(V1.Color.ink3) }
          Spacer(minLength: 0)
          stamp(node.anchor)
        }
        if let detail = node.detail { Text(detail).foregroundStyle(V1.Color.ink2) }
      }
      if !edges.isEmpty { Divider() }
      ForEach(edges.indices, id: \.self) { i in
        let edge = edges[i]
        if edge.status != nil || edge.revision != nil {
          markedRelation(edge)
        } else {
          HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
            relation(edge)
            Spacer(minLength: 0)
            stamp(edge.anchor)
          }
        }
      }
    }
    .readingText(V1.Text.body, size: scale.size(V1.Text.body.size))
    .foregroundStyle(V1.Color.content)
    .fixedSize(horizontal: false, vertical: true)
    .runtimeAccessibilityIdentifier("summary.flow.details")
  }
}

private struct DiagramNodeShape: Shape {
  let decision: Bool
  func path(in rect: CGRect) -> Path {
    if !decision { return RoundedRectangle(cornerRadius: Tokens.V1.Radius.md).path(in: rect) }
    var shape = Path()
    shape.addLines([CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
      CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)])
    shape.closeSubpath()
    return shape
  }
}

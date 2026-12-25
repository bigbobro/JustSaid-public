import JustSaidCore
import SwiftUI

/// 七种表达仍共用 SummaryVisualization.makeView。图、原话和文字投影只读同一份关系。
struct MeetingDiagramView: View {
  private typealias V1 = Tokens.V1
  let title: String
  let nodes: [SummaryFlowNode]
  let edges: [SummaryFlowEdge]
  /// 没换昵称的原图，回看提议时用它认话题。
  let source: SummaryVisualization
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var scale
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.diagramHistory) private var history
  @Environment(\.isOnPanel) private var onPanel
  @Environment(\.liveFigure) private var live
  @State private var width: CGFloat = 0
  @State private var expanded = false

  private var kind: SummaryWidgetKind {
    if nodes.contains(where: { $0.group != nil }) { return .architecture }
    if nodes.contains(where: { $0.isDecision(edges) }) { return .workflow }
    return .flow
  }

  var body: some View {
    SummaryWidgetContainer(title: title, kind: kind, review: live ? AnyView(disclosure) : nil) {
      VStack(alignment: .leading, spacing: V1.Space.sm) {
        if let layout = MeetingDiagramLayout.fitting(nodes: nodes, edges: edges, width: width, scale: scale, live: live) {
          diagram(layout)
        } else if width > 0 {
          outline
        }
        changes
        if !live { disclosure }
        if expanded { details }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width = $0 }
    }
  }

  @ViewBuilder
  private var outline: some View {
    Group {
      if kind == .architecture { architectureRows } else { stackedSteps }
    }
    .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
    .runtimeAccessibilityIdentifier("summary.flow.outline")
  }

  private var architectureRows: some View {
    let rows = MeetingDiagramRow.rows(nodes, edges)
    return FigureRows(items: rows, spacing: 0) { row in
      let next = rows.indices.contains(row.id + 1) ? rows[row.id + 1] : nil
      let first = row.group != nil
      let last = next == nil || next?.group != nil
      outlineItem(row)
        .padding(.horizontal, V1.Space.sm)
        .padding(.top, first ? V1.Space.xs : V1.Space.s2xs)
        .padding(.bottom, last ? V1.Space.xs : V1.Space.s2xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          bandBackground
            .padding(.top, first ? 0 : -V1.Radius.md)
            .padding(.bottom, last ? 0 : -V1.Radius.md)
            .clipped()
        }
        .padding(.bottom, last && next != nil ? V1.Space.xs : 0)
    }
  }

  private var stackedSteps: some View {
    let steps = MeetingDiagramStep.steps(nodes, edges)
    return FigureRows(items: steps, spacing: 0, unit: "步") { step in
      VStack(alignment: .leading, spacing: 0) {
        // 竖线归下一步，收起时不会留一根没有着落的箭头。
        if let i = step.entry {
          edgeItem(i) { Text(edges[i].diagramLabel ?? " ") }
            .padding(.leading, V1.Space.lg + V1.Space.sm)
            .padding(.vertical, V1.Space.sm)
            .background(alignment: .leading) { stackedLine(dashed: edges[i].status == .proposed) }
        } else if step.id > 0 {
          Color.clear.frame(height: V1.Space.md)
        }
        FigureItem(anchor: step.node.anchor, jump: onJumpToTranscript) {
          HuggingWidth {
            FigureNode(title: step.node.title, detail: step.node.detail, marks: step.node.diagramEvidence(edges),
              shape: shape(step.node), number: step.id + 1)
          }
        }
        .runtimeAccessibilityIdentifier("summary.flow.node.\(nodes.firstIndex(of: step.node) ?? 0)")
        ForEach(step.exits, id: \.edge) { exit in
          edgeItem(exit.edge) { exitText(exit) }
            .padding(.leading, V1.Space.lg + V1.Space.xl + V1.Space.xs)
            .padding(.top, V1.Space.xs)
            .background(alignment: .leading) {
              stackedExit(dashed: edges[exit.edge].status == .proposed, last: exit.edge == step.exits.last?.edge)
            }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func edgeItem(_ i: Int, @ViewBuilder text: () -> Text) -> some View {
    let content = text()
    return FigureItem(anchor: edges[i].anchor, jump: onJumpToTranscript) {
      content.foregroundStyle(V1.Color.ink2).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityLabel(spoken(edges[i]))
    .runtimeAccessibilityIdentifier("summary.flow.edge.\(i)")
  }

  private func exitText(_ exit: (edge: Int, target: Int?, back: Bool)) -> Text {
    let condition = edges[exit.edge].diagramLabel.map { $0 + "，" } ?? ""
    let number = Text(exit.target.map { "\($0 + 1) " } ?? "").foregroundColor(V1.Color.ink3)
    let target = Text(name(edges[exit.edge].to)).fontWeight(.semibold).foregroundColor(V1.Color.ink)
    return Text("\(condition)\(exit.back ? "回到" : "到") \(number)\(target)")
  }

  private func stackedLine(dashed: Bool) -> some View {
    Canvas { context, size in
      draw([[CGPoint(x: V1.Space.lg, y: 0), CGPoint(x: V1.Space.lg, y: size.height)]], dashed: dashed, in: context)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// 主干从框底往下，到每条去向的第一行拐出去。
  private func stackedExit(dashed: Bool, last: Bool) -> some View {
    Canvas { context, size in
      let x = V1.Space.lg
      let y = V1.Space.xs + scale.size(V1.Text.meta.lineHeight) / 2
      draw([[CGPoint(x: x, y: 0), CGPoint(x: x, y: y), CGPoint(x: x + V1.Space.xl, y: y)]], dashed: dashed, in: context)
      if !last {
        var trunk = Path()
        trunk.move(to: CGPoint(x: x, y: 0))
        trunk.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(trunk, with: .color(FigureLine.color), lineWidth: FigureLine.width)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private var bandBackground: some View {
    let shape = RoundedRectangle(cornerRadius: V1.Radius.md)
    return shape.fill(onPanel ? V1.Color.paper2 : V1.Color.figureBand)
      .overlay(shape.strokeBorder(V1.Color.figureRule, lineWidth: V1.Size.controlRuleWidth))
  }

  private func outlineItem(_ row: MeetingDiagramRow) -> some View {
    VStack(alignment: .leading, spacing: V1.Space.s2xs) {
      if let group = row.group { Text(group).foregroundStyle(V1.Color.ink3) }
      RecapFlowLayout(spacing: 0, lineSpacing: V1.Space.s2xs) {
        FigureItem(anchor: row.node.anchor, jump: onJumpToTranscript) {
          FigureLabel(title: row.node.title, marks: row.node.diagramEvidence(edges))
        }
        .runtimeAccessibilityIdentifier("summary.flow.node.\(nodes.firstIndex(of: row.node) ?? 0)")
        ForEach(row.destinations, id: \.self) { i in
          let edge = edges[i]
          let prefix = row.destinations.first == i ? " → " : ""
          let separator = row.destinations.last == i ? "" : "、"
          let suffix = edge.diagramLabel.map { "（\($0)）" } ?? ""
          let target = nodes.first { $0.nodeID == edge.to }
          FigureItem(anchor: edge.anchor ?? target?.anchor, jump: onJumpToTranscript) {
            Text("\(prefix)\(name(edge.to))\(suffix)\(separator)").foregroundStyle(V1.Color.ink2)
          }
          .accessibilityLabel(spoken(edge))
          .runtimeAccessibilityIdentifier("summary.flow.edge.\(i)")
        }
      }
      if let detail = row.node.detail { Text(detail).foregroundStyle(V1.Color.ink2) }
    }
  }

  private func spoken(_ edge: SummaryFlowEdge) -> String {
    [name(edge.from), edge.diagramLabel, "到" + name(edge.to)].compactMap { $0 }.joined(separator: "，")
  }

  private func shape(_ node: SummaryFlowNode) -> FigureNodeShape {
    if kind == .architecture { return .box }
    if !edges.contains(where: { $0.from == node.nodeID }) { return .terminal }
    return node.isDecision(edges) ? .decision : .box
  }

  private func diagram(_ layout: MeetingDiagramLayout) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(layout.bands.indices, id: \.self) { i in
        let band = layout.bands[i]
        bandBackground
          .frame(width: band.frame.width, height: band.frame.height)
          .overlay(alignment: .topLeading) {
            Text(band.title)
              .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
              .foregroundStyle(V1.Color.ink2)
              .padding(.horizontal, V1.Space.sm).padding(.vertical, V1.Space.xs)
          }
          .position(x: band.frame.midX, y: band.frame.midY)
      }
      Canvas { context, _ in
        if let point = layout.entry.first {
          let d = V1.Space.xs
          context.fill(Path(ellipseIn: CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)),
            with: .color(FigureLine.color))
          draw([layout.entry], dashed: false, in: context)
        }
        for route in layout.routes { draw(route.strokes, dashed: route.dashed, in: context) }
      }
      .allowsHitTesting(false)
      .accessibilityChildren {
        ForEach(edges.indices, id: \.self) { i in
          if edges[i].diagramLabel == nil { Text(spoken(edges[i])) }
        }
      }
      ForEach(layout.nodes.indices, id: \.self) { i in
        let node = layout.nodes[i]
        if let box = layout.boxes[node.nodeID] {
          FigureItem(anchor: node.anchor, jump: onJumpToTranscript) {
            FigureNode(title: node.title, detail: node.detail, marks: node.diagramEvidence(edges), shape: shape(node))
              .frame(width: box.width, height: box.height)
          }
          .runtimeAccessibilityIdentifier("summary.flow.node.\(i)")
          .position(x: box.midX, y: box.midY)
        }
      }
      ForEach(edges.indices, id: \.self) { i in
        let edge = edges[i]
        if let label = edge.diagramLabel, let box = layout.labels[i] {
          FigureItem(anchor: edge.anchor, jump: onJumpToTranscript) {
            Text(label)
              .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
              .fixedSize()
              .foregroundStyle(V1.Color.ink2)
              .frame(width: box.width, height: box.height)
              .contentShape(Rectangle())
          }
          .runtimeAccessibilityIdentifier("summary.flow.edge.\(i)")
          .accessibilityLabel(spoken(edge))
          .position(x: box.midX, y: box.midY)
        }
      }
    }
    .frame(width: layout.width, height: layout.height)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("summary.flow.diagram")
  }

  private func draw(_ strokes: [[CGPoint]], dashed: Bool, in context: GraphicsContext) {
    guard let points = strokes.last, let end = points.last, let previous = points.dropLast().last else { return }
    let color = FigureLine.color
    var path = Path()
    for stroke in strokes {
      guard let first = stroke.first, let last = stroke.last else { continue }
      path.move(to: first)
      for i in stroke.indices.dropFirst().dropLast() {
        let a = stroke[i - 1], b = stroke[i], c = stroke[i + 1]
        let radius = min(V1.Radius.sm, hypot(a.x - b.x, a.y - b.y) / 2, hypot(c.x - b.x, c.y - b.y) / 2)
        if radius > 0 {
          path.addArc(tangent1End: b, tangent2End: c, radius: radius)
        } else {
          path.addLine(to: b)
        }
      }
      path.addLine(to: last)
    }
    context.stroke(path, with: .color(color), style: StrokeStyle(
      lineWidth: FigureLine.width, lineCap: .round, lineJoin: .round,
      dash: dashed ? [V1.Space.s2xs, V1.Space.s2xs] : []))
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

  private var disclosure: some View {
    Button { expanded.toggle() } label: {
      HStack(spacing: V1.Space.s2xs) {
        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(V1.Text.micro.font)
        Text("逐条核对").font(V1.Text.meta.font)
      }
      .foregroundStyle(V1.Color.ink2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("逐条核对")
    .accessibilityValue(expanded ? "已展开" : "已收起")
    .runtimeAccessibilityIdentifier("summary.flow.disclosure")
  }

  @ViewBuilder
  private var proposalLink: some View {
    if let history, let onJumpToTranscript, let edge = edges.first(where: { $0.revision != nil }) {
      if let match = history.resolve(source) {
        let identity = DiagramProposalLink.Identity(
          directory: match.live.directory, meetingID: match.live.meetingID, topicID: match.topicID,
          edgeID: edge.id, exclusions: ExclusionPolicy(excludedRanges: history.excludedRanges).normalizedRanges)
        DiagramProposalLink(source: history, diagram: source, onJump: onJumpToTranscript, identity: identity)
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

  private var changes: some View {
    ForEach(edges.indices, id: \.self) { i in
      let edge = edges[i]
      if let change = edge.revision {
        RecapFlowLayout(spacing: 0, lineSpacing: V1.Space.s2xs) {
          HStack(spacing: V1.Space.s2xs) {
            Text(name(edge.to))
            HStack(spacing: 0) {
              stamp(edge.anchor ?? change.revisedAt)
                .runtimeAccessibilityIdentifier("summary.flow.current.\(i)")
              Text("，")
            }
          }
          HStack(spacing: V1.Space.s2xs) {
            Text("原为\(change.previousTarget)")
            stamp(change.previousAnchor)
              .runtimeAccessibilityIdentifier("summary.flow.previous.\(i)")
          }
          if edges.firstIndex(where: { $0.revision != nil }) == i {
            proposalLink.padding(.leading, V1.Space.xs)
          }
        }
        .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
        .foregroundStyle(V1.Color.ink3)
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
          if node.isDecision(edges) { Text("判断").foregroundStyle(V1.Color.ink3) }
          Text(node.title)
          if node.evidence == .toVerify { Text("待核").foregroundStyle(V1.Color.warn) }
          if node.evidence == .confirmed { Text("已确认").foregroundStyle(V1.Color.ink3) }
          if node.diagramEvidence(edges).contains(.corrected) { Text("已修正").foregroundStyle(V1.Color.ink3) }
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
          if let change = edge.revision, change.revisedAt.seconds != edge.anchor?.seconds {
            HStack { Text("更正"); stamp(change.revisedAt) }
          }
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

/// 框跟着字走，超过框宽上限才折行。
private struct HuggingWidth: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let ideal = content.sizeThatFits(.unspecified).width
    return content.sizeThatFits(ProposedViewSize(width: min(ideal, proposal.width ?? ideal), height: nil))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

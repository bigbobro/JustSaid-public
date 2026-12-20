import AppKit
import JustSaidCore

/// 只有关系可以无歧义地走线时才画。未适配的拓扑、过长文字和过窄窗口由同一份明细接手。
struct MeetingDiagramLayout {
  typealias Space = Tokens.V1.Space
  typealias TypeStyle = Tokens.V1.Text

  struct Band {
    let title: String
    let frame: CGRect
  }

  struct Route {
    let points: [CGPoint]
    let accented: Bool
    let dashed: Bool
  }

  let width: CGFloat
  private let scale: TextScale
  private(set) var height: CGFloat = 0
  private(set) var bands: [Band] = []
  private(set) var boxes: [String: CGRect] = [:]
  private(set) var labels: [Int: CGRect] = [:]
  private(set) var routes: [Route] = []
  private(set) var highlighted = Set<String>()

  private var line: CGFloat { ceil(scale.size(TypeStyle.meta.lineHeight)) }
  private var boxHeight: CGFloat { ceil(scale.size(TypeStyle.strong.lineHeight)) + 2 * Space.sm }
  private var gap: CGFloat { line + 2 * Space.sm }
  private var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

  init?(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge], width: CGFloat, scale: TextScale) {
    guard width.isFinite, width > 0, !nodes.isEmpty,
      nodes.allSatisfy({ !$0.title.contains(where: \.isNewline) }),
      edges.allSatisfy({ $0.label?.contains(where: \.isNewline) != true }) else { return nil }
    self.width = width
    self.scale = scale
    let plan = FlowLayouter.plan(nodes: nodes, edges: edges)
    if nodes.first?.group != nil {
      guard architecture(nodes, edges, plan) else { return nil }
    } else {
      guard workflow(nodes, edges, plan) else { return nil }
    }
    guard boxes.count == nodes.count, routes.count == edges.count else { return nil }
    // 同一条轨迹不能代表两个条件。共享一段线只用于明确的分发和汇合。
    for (i, route) in routes.enumerated() {
      for j in routes.indices where j < i {
        guard route.points != routes[j].points else { return nil }
        if route.points.prefix(2).elementsEqual(routes[j].points.prefix(2)),
          edges[i].label != edges[j].label || edges[i].anchor?.seconds != edges[j].anchor?.seconds {
          return nil
        }
      }
    }
    // 即使某段跨层，线也不能穿过第三个节点。标签不借截断、缩字或叠压来适配。
    var occupied = Array(boxes.values) + Array(labels.values)
    for band in bands {
      occupied.append(CGRect(x: Space.sm, y: band.frame.minY + Space.sm,
        width: measure(band.title), height: line))
    }
    for (i, rect) in occupied.enumerated() {
      guard bounds.contains(rect), !occupied.prefix(i).contains(where: { $0.intersects(rect) })
      else { return nil }
      for route in routes {
        for (a, b) in zip(route.points, route.points.dropFirst()) {
          let segment = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
            width: abs(a.x - b.x), height: abs(a.y - b.y))
          if segment.insetBy(dx: -0.5, dy: -0.5).intersects(rect.insetBy(dx: 1, dy: 1)) {
            return nil
          }
        }
      }
    }
  }

  private func measure(_ text: String, strong: Bool = false) -> CGFloat {
    let size = scale.size(strong ? TypeStyle.strong.size : TypeStyle.meta.size)
    let font = NSFont.systemFont(ofSize: size, weight: strong ? .semibold : .regular)
    return ceil((text as NSString).size(withAttributes: [.font: font]).width) + Space.s2xs
  }

  private func size(_ node: SummaryFlowNode) -> CGSize {
    let text = measure(node.title, strong: true)
    if node.decision == true {
      return CGSize(width: text * 2 + Space.sm, height: boxHeight + 2 * Space.md)
    }
    return CGSize(width: max(boxHeight + Space.md, text + 2 * Space.sm), height: boxHeight)
  }

  private mutating func place(_ node: SummaryFlowNode, x: CGFloat, y: CGFloat) {
    let size = size(node)
    boxes[node.nodeID] = CGRect(x: x - size.width / 2, y: y - size.height / 2,
      width: size.width, height: size.height)
  }

  /// 同一层的连续节点可横排，分发/合流按层内深度纵排。归属决定色带，箭头仍由明确的边决定。
  private mutating func architecture(
    _ nodes: [SummaryFlowNode], _ edges: [SummaryFlowEdge], _ plan: FlowLayoutPlan
  ) -> Bool {
    var groups: [String] = []
    for node in nodes {
      guard let group = node.group, !group.contains(where: \.isNewline) else { return false }
      if !groups.contains(group) { groups.append(group) }
    }
    guard groups.count > 1 else { return false }
    var level: [String: Int] = [:]
    for (index, group) in groups.enumerated() {
      let members = nodes.filter { $0.group == group }
      for node in members { level[node.nodeID] = index }
    }
    let returns = edges.filter { level[$0.to, default: 0] < level[$0.from, default: 0] }
    guard Set(returns.map(\.to)).count <= 1 else { return false }
    let rail: CGFloat = returns.isEmpty ? 0 : Space.lg
    for (index, group) in groups.enumerated() {
      let members = nodes.filter { $0.group == group }
      let local = edges.filter { level[$0.from] == index && level[$0.to] == index }
      let layers = FlowLayouter.plan(nodes: members, edges: local).layers
      let ordered = layers.flatMap { ids in members.filter { ids.contains($0.nodeID) } }
      // 独立的汇入端可以放在短链旁边。仅当一条边跨过另一节点时才需要另起一行。
      let adjacent = local.allSatisfy { edge in
        zip(members, members.dropFirst()).contains { $0.nodeID == edge.from && $1.nodeID == edge.to }
      }
      let flat = adjacent ? members : ordered
      let singleRow = (adjacent || layers.allSatisfy { $0.count <= 1 })
        && rowWidth(flat) <= width - 2 * Space.sm - rail
      let rows = singleRow ? [flat] : layers.map { ids in members.filter { ids.contains($0.nodeID) } }
      let top = height
      height += Space.sm + line + Space.sm
      for (row, items) in rows.enumerated() {
        if row > 0 { height += gap + Space.sm }
        let room = width - 2 * Space.sm - rail
        guard room >= rowWidth(items) else { return false }
        let spare = room - items.reduce(CGFloat.zero) { $0 + size($1).width }
        let interval = spare / CGFloat(items.count)
        var x = Space.sm + interval / 2
        for item in items {
          let itemWidth = size(item).width
          place(item, x: x + itemWidth / 2, y: height + boxHeight / 2)
          x += itemWidth + interval
        }
        height += boxHeight
      }
      height += Space.sm + rail
      bands.append(Band(title: group, frame: CGRect(x: 0, y: top, width: width, height: height - top)))
      if index + 1 < groups.count { height += edges.isEmpty ? Space.xs : gap }
    }
    for (i, edge) in edges.enumerated() {
      guard let a = boxes[edge.from], let b = boxes[edge.to],
        let start = level[edge.from], let end = level[edge.to] else { return false }
      let changed = edge.revision != nil
      if start > end {
        let outer = width - Space.sm
        let lane = bands[start].frame.maxY - Space.sm
        let landing = bands[end].frame.maxY - Space.sm
        let points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: lane),
          CGPoint(x: outer, y: lane), CGPoint(x: outer, y: landing),
          CGPoint(x: b.midX, y: landing), CGPoint(x: b.midX, y: b.maxY)]
        routes.append(Route(points: points, accented: true, dashed: plan.backwardEdges.contains(i)))
        highlighted.insert(edge.to)
        if let label = edge.label {
          let w = measure(label)
          labels[i] = CGRect(x: outer - Space.xs - w, y: bands[end].frame.maxY + Space.sm,
            width: w, height: line)
        }
      } else if start == end && a.midY == b.midY {
        guard a.midX < b.midX else { return false }
        horizontal(i, edge, a, b)
      } else {
        guard a.maxY < b.minY else { return false }
        let middle = start == end ? (a.maxY + b.minY) / 2 : bands[start].frame.maxY + gap / 2
        let points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: middle),
          CGPoint(x: b.midX, y: middle), CGPoint(x: b.midX, y: b.minY)]
        routes.append(Route(points: points, accented: start != end || changed, dashed: false))
        if let label = edge.label {
          let shared = edges.indices.first { j in
            edges[j].from == edge.from && edges[j].label == label && edges[j].anchor == edge.anchor
          }
          guard shared == i else { continue }
          let w = measure(label)
          let x = a.midX > w + Space.sm ? a.midX - w - Space.xs : a.midX + Space.xs
          let top = a.midX == b.midX ? middle - line / 2 : middle - line - Space.s2xs
          labels[i] = CGRect(x: x, y: top, width: w, height: line)
        }
      }
    }
    return true
  }

  private func rowWidth(_ items: [SummaryFlowNode]) -> CGFloat {
    items.reduce(0) { $0 + size($1).width } + CGFloat(max(0, items.count - 1)) * Space.xl
  }

  private mutating func horizontal(
    _ i: Int, _ edge: SummaryFlowEdge, _ a: CGRect, _ b: CGRect
  ) {
    routes.append(Route(points: [CGPoint(x: a.maxX, y: a.midY), CGPoint(x: b.minX, y: b.midY)],
      accented: edge.revision != nil, dashed: false))
    if let label = edge.label {
      let w = measure(label)
      labels[i] = CGRect(x: (a.maxX + b.minX - w) / 2, y: a.midY - Space.s2xs - line,
        width: w, height: line)
    }
  }

  /// 主干顺着未结束的分支往下，已结束的一路排在判断右边。宽窗可把首个动作移到判断左边。
  private mutating func workflow(
    _ nodes: [SummaryFlowNode], _ edges: [SummaryFlowEdge], _ plan: FlowLayoutPlan
  ) -> Bool {
    guard let first = plan.layers.first, first.count == 1, var current = first.first,
      plan.backwardEdges.count <= 1 else { return false }
    let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.nodeID, $0) })
    let forward = edges.indices.filter { !plan.backwardEdges.contains($0) }
    var trunk: [SummaryFlowNode] = []
    var sides: [String: SummaryFlowNode] = [:]
    var sideGap = Space.xl
    while let node = byID[current], trunk.count < nodes.count {
      trunk.append(node)
      let next = forward.filter { edges[$0].from == current }
      guard next.count <= 2 else { return false }
      if next.isEmpty { break }
      let end = next.first { i in !edges.contains { $0.from == edges[i].to } }
      if let end, next.count == 2 || node.decision == true {
        sides[current] = byID[edges[end].to]
        if let label = edges[end].label { sideGap = max(sideGap, measure(label) + Space.sm) }
        guard let continuation = next.first(where: { $0 != end }) else { break }
        current = edges[continuation].to
      } else {
        guard next.count == 1 else { return false }
        current = edges[next[0]].to
      }
    }
    guard trunk.count + sides.count == nodes.count else { return false }
    let left = plan.backwardEdges.isEmpty ? Space.s2xs : Space.lg
    let middle = trunk.map { size($0).width }.max() ?? 0
    let right = sides.isEmpty ? 0 : sideGap + (sides.values.map { size($0).width }.max() ?? 0)
    let spare = width - left - middle - right - Space.s2xs
    guard spare >= 0 else { return false }
    let wide = trunk.count > 1 && trunk[0].decision != true && trunk[1].decision == true
      && spare >= size(trunk[0]).width + Space.xl
    let lead = wide ? size(trunk[0]).width + Space.xl : 0
    let padding = (spare - lead) / (sides.isEmpty ? 2 : 4)
    let center = left + padding + lead + middle / 2
    height = Space.s2xs
    for (i, node) in trunk.enumerated() where !wide || i > 0 {
      let side = sides[node.nodeID]
      let h = max(size(node).height, side.map { size($0).height } ?? 0)
      let y = height + h / 2
      if wide && i == 1 {
        place(trunk[0], x: left + padding + size(trunk[0]).width / 2, y: y)
      }
      place(node, x: center, y: y)
      if let side {
        place(side, x: center + middle / 2 + sideGap + 2 * padding + size(side).width / 2, y: y)
      }
      height += h + gap
    }
    height -= gap - Space.s2xs
    for (i, edge) in edges.enumerated() {
      guard let a = boxes[edge.from], let b = boxes[edge.to] else { return false }
      if edge.revision != nil { highlighted.insert(edge.to) }
      if plan.backwardEdges.contains(i) {
        let lane = Space.s2xs
        let points = [CGPoint(x: a.minX, y: a.midY), CGPoint(x: lane, y: a.midY),
          CGPoint(x: lane, y: b.midY), CGPoint(x: b.minX, y: b.midY)]
        routes.append(Route(points: points, accented: true, dashed: true))
        if let label = edge.label {
          labels[i] = CGRect(x: a.maxX + Space.xs, y: a.midY - line / 2,
            width: measure(label), height: line)
        }
      } else if a.midY == b.midY && a.maxX < b.minX {
        horizontal(i, edge, a, b)
      } else {
        guard a.midX == b.midX, a.maxY < b.minY else { return false }
        let points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: b.midX, y: b.minY)]
        routes.append(Route(points: points, accented: edge.revision != nil, dashed: false))
        if let label = edge.label {
          labels[i] = CGRect(x: a.midX + Space.sm, y: (a.maxY + b.minY - line) / 2,
            width: measure(label), height: line)
        }
      }
    }
    return true
  }
}

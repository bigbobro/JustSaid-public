import Foundation
import JustSaidCore

extension SummaryFlowEdge {
  var diagramLabel: String? {
    guard status == .proposed else { return label }
    return [label, "提议"].compactMap { $0 }.joined(separator: " · ")
  }
}

extension SummaryFlowNode {
  func diagramEvidence(_ edges: [SummaryFlowEdge]) -> [SummaryEvidenceMark] {
    var marks = [evidence].compactMap { $0 }
    if evidence != .corrected && edges.contains(where: { $0.to == nodeID && $0.revision != nil }) {
      marks.append(.corrected)
    }
    return marks
  }
}

/// 一次求出完整画布。画笔和命中区域共用坐标，任何一条边放不下都由列表接手。
struct MeetingDiagramLayout {
  typealias Space = Tokens.V1.Space

  struct Band {
    let title: String
    let frame: CGRect
    let heading: CGRect
  }

  struct Route {
    let points: [CGPoint]
    let dashed: Bool
    /// 在这条线段中间断开，保留底下的渐变或分层底色。
    let gap: CGRect?

    var strokes: [[CGPoint]] {
      guard let gap else { return [points] }
      for i in points.indices.dropFirst() {
        let a = points[i - 1], b = points[i]
        guard Self.segment(a, b).contains(CGPoint(x: gap.midX, y: gap.midY)) else { continue }
        var before = CGPoint(x: gap.midX, y: gap.midY)
        var after = before
        if a.x == b.x {
          guard gap.minY >= min(a.y, b.y), gap.maxY <= max(a.y, b.y) else { return [] }
          before.y = a.y < b.y ? gap.minY : gap.maxY
          after.y = a.y < b.y ? gap.maxY : gap.minY
        } else {
          guard gap.minX >= min(a.x, b.x), gap.maxX <= max(a.x, b.x) else { return [] }
          before.x = a.x < b.x ? gap.minX : gap.maxX
          after.x = a.x < b.x ? gap.maxX : gap.minX
        }
        return [Array(points[..<i]) + [before], [after] + Array(points[i...])]
      }
      return []
    }

    static func segment(_ a: CGPoint, _ b: CGPoint) -> CGRect {
      CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        .insetBy(dx: -0.75, dy: -0.75)
    }
  }

  private(set) var width: CGFloat
  /// 实际画出的框。会中排不下时说明已收起，画的人照这份写字。
  private(set) var nodes: [SummaryFlowNode]
  private var metrics: MeetingDiagramMetrics
  private var sizes: [String: CGSize]
  /// 跳层的线在经过的每一层各占一格，和那一层的框左右排开。
  private var lanes: [Int: [CGRect]] = [:]
  private(set) var height: CGFloat = 0
  private(set) var bands: [Band] = []
  private(set) var boxes: [String: CGRect] = [:]
  private(set) var labels: [Int: CGRect] = [:]
  private(set) var routes: [Route] = []
  private(set) var entry: [CGPoint] = []

  /// 会后能往下滚，不限高度。会中的上限随阅读字号放大，流程超过时先收起框里的说明再排一次。
  static func fitting(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge], width: CGFloat, scale: TextScale,
    live: Bool) -> Self? {
    let maxHeight = live ? scale.size(460) : .infinity
    if let full = Self(nodes: nodes, edges: edges, width: width, scale: scale, maxHeight: maxHeight) { return full }
    guard live, nodes.contains(where: { $0.detail != nil }), !nodes.contains(where: { $0.group != nil })
    else { return nil }
    let titles = nodes.map {
      SummaryFlowNode(id: $0.id, nodeID: $0.nodeID, title: $0.title, anchor: $0.anchor, evidence: $0.evidence, decision: $0.decision)
    }
    return Self(nodes: titles, edges: edges, width: width, scale: scale, maxHeight: maxHeight)
  }

  private init?(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge], width: CGFloat, scale: TextScale,
    maxHeight: CGFloat) {
    let ids = Set(nodes.map(\.nodeID))
    guard width.isFinite, width > 0, (1...8).contains(nodes.count), edges.count <= 12,
      ids.count == nodes.count, edges.allSatisfy({ ids.contains($0.from) && ids.contains($0.to) && $0.from != $0.to }),
      let metrics = MeetingDiagramMetrics(nodes: nodes, edges: edges, scale: scale) else { return nil }
    self.width = width
    self.nodes = nodes
    self.metrics = metrics
    sizes = metrics.sizes
    if nodes.contains(where: { $0.group != nil }) {
      guard architecture(nodes, edges), height <= maxHeight, connect(edges), fits(edges) else { return nil }
      return
    }
    let plan = MeetingDiagramTopology(nodes: nodes, edges: edges)
    guard plan.backwardEdges.count <= 1 else { return nil }
    let empty = self
    for leading in [false, true] {
      self = empty
      if flow(plan, edges, lanesLeading: leading), height <= maxHeight, connect(edges), fits(edges) { return }
      if lanes.isEmpty { break }
    }
    return nil
  }

  private mutating func flow(_ plan: MeetingDiagramTopology, _ edges: [SummaryFlowEdge],
    lanesLeading: Bool) -> Bool {
    let order = plan.layers.flatMap { $0 }
    if plan.layers.allSatisfy({ $0.count == 1 }), adjacent(order, edges, excluding: plan.backwardEdges),
      rowWidth(order, edges) + Space.lg <= width {
      height = placeRow(order, edges, left: Space.lg, right: width, top: 0)
      if !plan.backwardEdges.isEmpty { height += metrics.line + Space.lg }
    } else {
      guard edges.count != 1 else { return false }
      let rail = plan.backwardEdges.map { metrics.labelWidths[$0, default: 0] + Space.md }.max() ?? 0
      height = Space.lg
      let (layers, links, held) = reserveLanes(plan, edges, leading: lanesLeading)
      guard placeLayers(layers, links, left: rail + Space.s2xs, right: width - Space.s2xs) else { return false }
      if rail > 0, let left = boxes.values.map(\.minX).min(), let right = boxes.values.map(\.maxX).max() {
        let shift = (width - (left - rail) - right) / 2
        boxes = boxes.mapValues { $0.offsetBy(dx: shift, dy: 0) }
      }
      for (i, ids) in held { lanes[i] = ids.compactMap { boxes.removeValue(forKey: $0) } }
    }
    if plan.layers.first?.count == 1, let id = order.first, let first = boxes[id] {
      if first.minY == 0 || order.allSatisfy({ boxes[$0]?.midY == first.midY }) {
        entry = [CGPoint(x: first.minX - 18, y: first.midY), CGPoint(x: first.minX, y: first.midY)]
      } else {
        entry = [CGPoint(x: first.midX, y: 5), CGPoint(x: first.midX, y: first.minY)]
      }
    }
    return true
  }

  /// 把跳层的边拆成逐层相接的几段，中间的占位和框一起参加排布。条件写在离开起点后的第一段上。
  private mutating func reserveLanes(_ plan: MeetingDiagramTopology, _ edges: [SummaryFlowEdge],
    leading: Bool) -> (layers: [[String]], links: [SummaryFlowEdge], held: [Int: [String]]) {
    var layers = plan.layers
    var links: [SummaryFlowEdge] = []
    var held: [Int: [String]] = [:]
    let level = Dictionary(uniqueKeysWithValues: plan.layers.enumerated().flatMap { i, row in row.map { ($0, i) } })
    for (i, edge) in edges.enumerated() {
      let from = level[edge.from]!, to = level[edge.to]!
      guard to > from + 1 else { links.append(edge); continue }
      var previous = edge.from
      for row in (from + 1)..<to {
        let id = "lane.\(edge.id).\(row)"
        let label = previous == edge.from ? metrics.labelWidths[i] : nil
        sizes[id] = CGSize(width: max(Space.md, label ?? 0), height: 0)
        layers[row].insert(id, at: leading ? 0 : layers[row].count)
        links.append(SummaryFlowEdge(from: previous, to: id, label: label == nil ? nil : edge.diagramLabel))
        held[i, default: []].append(id)
        previous = id
      }
      links.append(SummaryFlowEdge(from: previous, to: edge.to))
    }
    return (layers, links, held)
  }

  private func adjacent(_ row: [String], _ edges: [SummaryFlowEdge], excluding: Set<Int> = []) -> Bool {
    edges.indices.allSatisfy { i in
      excluding.contains(i) || zip(row, row.dropFirst()).contains { $0 == edges[i].from && $1 == edges[i].to }
    }
  }

  private func interval(after id: String, edges: [SummaryFlowEdge]) -> CGFloat {
    let label = edges.indices.first { edges[$0].from == id && !edges[$0].feedbackMarked }
    return Space.xl + (label.flatMap { metrics.labelWidths[$0] } ?? 0)
  }

  private func rowWidth(_ row: [String], _ edges: [SummaryFlowEdge]) -> CGFloat {
    row.reduce(0) { $0 + sizes[$1]!.width }
      + row.dropLast().reduce(0) { $0 + interval(after: $1, edges: edges) }
  }

  @discardableResult
  private mutating func placeRow(_ row: [String], _ edges: [SummaryFlowEdge], left: CGFloat,
    right: CGFloat, top: CGFloat) -> CGFloat {
    let h = row.map { sizes[$0]!.height }.max() ?? 0
    var x = left + (right - left - rowWidth(row, edges)) / 2
    for id in row {
      let size = sizes[id]!
      boxes[id] = CGRect(x: x, y: top + (h - size.height) / 2, width: size.width, height: size.height)
      x += size.width + interval(after: id, edges: edges)
    }
    return top + h
  }

  /// 先排每层，再由下向上把分支的父框对准子框。只有一条去路的汇入端保留本层位置。
  private mutating func placeLayers(_ layers: [[String]], _ edges: [SummaryFlowEdge],
    left: CGFloat, right: CGFloat) -> Bool {
    for (index, row) in layers.enumerated() {
      if index > 0 {
        let labeled = edges.contains { row.contains($0.to) && $0.diagramLabel != nil }
        let merge = row.map { id in edges.filter { $0.to == id }.count }.max() ?? 0
        // 带条件时留出转弯的 16 点，文字两侧各留 4 点断口和 8 点直线，末端才放得下箭头。
        let interval = labeled ? Space.md + metrics.line + 2 * (Space.s2xs + Space.xs) : Space.xl
        height += interval + CGFloat(max(0, merge - 2)) * Space.xs
      }
      let sizes = row.map { self.sizes[$0]! }
      let lineHeight = sizes.map(\.height).max() ?? 0
      let spare = right - left - sizes.reduce(0) { $0 + $1.width }
      guard spare >= CGFloat(row.count - 1) * Space.md else { return false }
      let gap = min(72, spare / CGFloat(max(1, row.count - 1)))
      var x = left + (spare - gap * CGFloat(row.count - 1)) / 2
      for (id, size) in zip(row, sizes) {
        // 占位没有自己的高度，贯穿整层。
        boxes[id] = CGRect(x: x, y: height, width: size.width, height: size.height == 0 ? lineHeight : size.height)
        x += size.width + gap
      }
      height += lineHeight
    }
    for row in layers.reversed() {
      for id in row {
        guard var box = boxes[id] else { return false }
        let children = edges.filter { $0.from == id }.compactMap { boxes[$0.to] }.filter { $0.minY > box.maxY }
        if let lo = children.map(\.midX).min(), let hi = children.map(\.midX).max(),
          children.count > 1 || row.count == 1 {
          box.origin.x = (lo + hi - box.width) / 2
          boxes[id] = box
        }
      }
    }
    alignSuccessors(layers, edges, left: left, right: right)
    return true
  }

  /// 单入单出沿用上级的中线。分叉沿同一中线展开，汇合取两侧来源的中点。
  /// 若下一层的宽框相撞，拉开上游分支。列宽不够时保留原来的折线布局。
  private mutating func alignSuccessors(_ layers: [[String]], _ edges: [SummaryFlowEdge],
    left: CGFloat, right: CGFloat) {
    let ids = layers.flatMap { $0 }
    let forward = edges.filter { edge in
      ids.contains(edge.from) && ids.contains(edge.to) && boxes[edge.from]!.maxY < boxes[edge.to]!.minY
    }
    let parents = Dictionary(grouping: forward, by: \.to)
    let children = Dictionary(grouping: forward, by: \.from)
    guard forward.contains(where: { parents[$0.to]?.count == 1 && children[$0.from]?.count == 1 })
    else { return }

    var candidate = boxes
    var spacing: CGFloat = 0
    for _ in layers {
      var needed: CGFloat = 0
      for row in layers {
        for id in row {
          let sources = parents[id, default: []].map { candidate[$0.from]!.midX }
          guard let first = sources.min(), let last = sources.max() else { continue }
          let center: CGFloat
          if sources.count == 1, let parent = parents[id]?.first?.from {
            let siblings = children[parent, default: []].map(\.to).sorted { boxes[$0]!.midX < boxes[$1]!.midX }
            let index = CGFloat(siblings.firstIndex(of: id)!)
            let offset = siblings.count == 1 ? 0 : boxes[id]!.midX - boxes[parent]!.midX
            center = first + offset + spacing * (index - CGFloat(siblings.count - 1) / 2)
          } else {
            center = (first + last) / 2
          }
          candidate[id]!.origin.x = center - boxes[id]!.width / 2
        }
        for (a, b) in zip(row, row.dropFirst()) {
          needed = max(needed, candidate[a]!.maxX + Space.md - candidate[b]!.minX)
        }
      }
      let minX = ids.map { candidate[$0]!.minX }.min()!
      let maxX = ids.map { candidate[$0]!.maxX }.max()!
      guard maxX - minX <= right - left else { return }
      if needed > 0 {
        spacing += max(needed, Space.s2xs)
        continue
      }
      // 分支直接指向共享下游时，汇合点的移动也会改变父框需要对准的中线。
      for (parent, branches) in children where branches.count > 1 {
        let centers = branches.map { candidate[$0.to]!.midX }
        guard (centers.min()! + centers.max()!) / 2 == candidate[parent]!.midX else { return }
      }
      let shift = (left + right - minX - maxX) / 2
      for id in ids { boxes[id] = candidate[id]!.offsetBy(dx: shift, dy: 0) }
      return
    }
  }

  private mutating func architecture(_ nodes: [SummaryFlowNode], _ edges: [SummaryFlowEdge]) -> Bool {
    var groups: [String] = []
    for node in nodes {
      guard let group = node.group, !group.contains(where: \.isNewline) else { return false }
      if !groups.contains(group) { groups.append(group) }
    }
    let levels = Dictionary(uniqueKeysWithValues: nodes.map { ($0.nodeID, groups.firstIndex(of: $0.group!)!) })
    let upward = edges.filter { levels[$0.from]! > levels[$0.to]! }
    let targets = Set(upward.map(\.to))
    guard targets.count <= 1 else { return false }
    let rail = targets.first.map { sizes[$0]!.width + Space.lg } ?? 0
    for (index, group) in groups.enumerated() {
      let top = height
      let heading = CGRect(x: Space.sm, y: top + Space.xs, width: metrics.textWidth(group), height: metrics.line)
      height = heading.maxY + Space.xs
      let members = nodes.filter { $0.group == group && !targets.contains($0.nodeID) }
      let ids = members.map(\.nodeID)
      let local = edges.filter { ids.contains($0.from) && ids.contains($0.to) }
      let right = width - rail - Space.sm
      if adjacent(ids, local), rowWidth(ids, edges) <= right - Space.sm {
        height = placeRow(ids, edges, left: Space.sm, right: right, top: height)
      } else {
        let plan = MeetingDiagramTopology(nodes: members, edges: local)
        guard placeLayers(plan.layers, edges, left: Space.sm, right: right) else { return false }
      }
      if let target = targets.first, levels[target] == index {
        let size = metrics.sizes[target]!
        boxes[target] = CGRect(x: width - Space.sm - size.width, y: heading.maxY + Space.xs,
          width: size.width, height: size.height)
        height = max(height, heading.maxY + Space.xs + size.height)
      }
      let exits = upward.filter { levels[$0.from] == index }.count
      height += Space.sm + CGFloat(exits) * Space.md
      bands.append(Band(title: group, frame: CGRect(x: 0, y: top, width: width, height: height - top), heading: heading))
      if index + 1 < groups.count { height += edges.isEmpty ? Space.xs : metrics.line + Space.lg }
    }
    return true
  }

  private mutating func connect(_ edges: [SummaryFlowEdge]) -> Bool {
    for (i, edge) in edges.enumerated() {
      guard let a = boxes[edge.from], let b = boxes[edge.to] else { return false }
      let lane = lanes[i, default: []]
      let incoming = edges.indices.filter { edges[$0].to == edge.to }.sorted {
        (lanes[$0]?.last ?? boxes[edges[$0].from]!).midX < (lanes[$1]?.last ?? boxes[edges[$1].from]!).midX
      }
      let rank = incoming.firstIndex(of: i)!
      let offset = (CGFloat(rank) - CGFloat(incoming.count - 1) / 2) * 16
      let points: [CGPoint]
      let labelCenter: CGPoint
      if a.midY == b.midY {
        if a.midX < b.midX {
          points = [CGPoint(x: a.maxX, y: a.midY), CGPoint(x: b.minX, y: b.midY)]
          labelCenter = CGPoint(x: (a.maxX + b.minX) / 2, y: a.midY)
        } else {
          let y = height - metrics.line / 2
          points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: y),
            CGPoint(x: b.midX, y: y), CGPoint(x: b.midX, y: b.maxY)]
          labelCenter = CGPoint(x: (a.midX + b.midX) / 2, y: y)
        }
      } else if a.midY > b.midY {
        if let band = bands.first(where: { $0.frame.contains(a) }) {
          let y = band.frame.maxY - Space.sm - CGFloat(rank) * 16
          let x = b.midX - offset
          points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: y),
            CGPoint(x: x, y: y), CGPoint(x: x, y: b.maxY)]
          labelCenter = CGPoint(x: x, y: (y + b.maxY) / 2)
        } else {
          let x = ((Array(boxes.values) + lanes.values.joined()).map(\.minX).min() ?? 0) - Space.md - metrics.labelWidths[i, default: 0] / 2
          points = [CGPoint(x: a.minX, y: a.midY), CGPoint(x: x, y: a.midY),
            CGPoint(x: x, y: b.midY), CGPoint(x: b.minX, y: b.midY)]
          labelCenter = CGPoint(x: x, y: (a.midY + b.midY) / 2)
        }
      } else {
        let x = b.midX + offset
        let last = lane.last ?? a
        let drop = max(0, abs(offset) - 8)
        // 几条汇到一处时落点只隔 16，写不下条件。条件改写在汇合前各自的竖线上，线到终点前再拐。
        let carried = bands.isEmpty && incoming.count > 1 && incoming.contains { ownsTrunk($0, edges) }
        let late = carried && (!lane.isEmpty || ownsTrunk(i, edges) || metrics.labelWidths[i] == nil)
        let deepest = max(0, CGFloat(incoming.count - 1) * 8 - 8)
        let turn = late ? b.minY - Space.md - deepest + drop : last.maxY + Space.md + drop
        guard turn <= b.minY - Space.sm, turn >= last.maxY + Space.sm else { return false }
        var path = [CGPoint(x: a.midX, y: a.maxY)]
        var above = a
        for cell in lane {
          let y = above.maxY + Space.md
          path += [CGPoint(x: above.midX, y: y), CGPoint(x: cell.midX, y: y)]
          above = cell
        }
        points = path + [CGPoint(x: last.midX, y: turn), CGPoint(x: x, y: turn), CGPoint(x: x, y: b.minY)]
        let acrossBands = bands.first { $0.frame.contains(a) }
        if let upper = acrossBands, let lower = bands.first(where: { $0.frame.contains(b) }),
          upper.frame.maxY < lower.frame.minY {
          labelCenter = CGPoint(x: x, y: (upper.frame.maxY + lower.frame.minY) / 2)
        } else if let first = lane.first {
          labelCenter = CGPoint(x: first.midX, y: (a.maxY + Space.md + first.minY) / 2)
        } else if late {
          labelCenter = CGPoint(x: a.midX, y: (a.maxY + turn) / 2)
        } else {
          labelCenter = CGPoint(x: x, y: (turn + b.minY) / 2)
        }
      }
      if let w = metrics.labelWidths[i] {
        labels[i] = CGRect(x: labelCenter.x - w / 2, y: labelCenter.y - metrics.line / 2,
          width: w, height: metrics.line)
      }
      let route = Route(points: points, dashed: edge.status == .proposed,
        gap: labels[i]?.insetBy(dx: -Space.s2xs, dy: -Space.s2xs))
      routes.append(route)
    }
    return true
  }

  /// 带条件、不跳层，而且起点只有这一条去路，离开起点的竖线就只属于它。
  private func ownsTrunk(_ i: Int, _ edges: [SummaryFlowEdge]) -> Bool {
    metrics.labelWidths[i] != nil && lanes[i] == nil && !edges.indices.contains { $0 != i && edges[$0].from == edges[i].from }
  }

  /// 同一起点的线共用离开起点的那一段，分开以后不能再碰到。
  private func separated(_ a: Route, _ b: Route) -> Bool {
    let branches = [a, b].map { route in
      zip(route.points, route.points.dropFirst()).dropFirst(2).filter { $0.0 != $0.1 }.map { Route.segment($0.0, $0.1) }
    }
    return !branches[0].contains { segment in branches[1].contains { $0.intersects(segment) } }
  }

  private func fits(_ edges: [SummaryFlowEdge]) -> Bool {
    let canvas = CGRect(x: 0, y: 0, width: width, height: height)
    let occupied = Array(boxes.values) + Array(labels.values) + bands.map(\.heading)
    for (index, rect) in occupied.enumerated() {
      guard canvas.contains(rect), !occupied.prefix(index).contains(where: { $0.intersects(rect) }) else { return false }
    }
    var segments: [(from: String, frame: CGRect)] = []
    for (i, route) in routes.enumerated() {
      let strokes = route.strokes
      guard let last = strokes.last, let tip = last.last, let base = last.dropLast().last,
        hypot(tip.x - base.x, tip.y - base.y) >= 8 else { return false }
      for j in 0..<i {
        let other = routes[j].points
        if edges[i].to == edges[j].to, let end = other.last,
          hypot(tip.x - end.x, tip.y - end.y) < 16 { return false }
        if edges[i].from == edges[j].from, route.points.first == other.first,
          route.points[1].y != other[1].y || !separated(route, routes[j]) { return false }
      }
      for stroke in strokes {
        for (a, b) in zip(stroke, stroke.dropFirst()) where a != b {
          let segment = Route.segment(a, b)
          guard !occupied.contains(where: { segment.intersects($0.insetBy(dx: 1, dy: 1)) }),
            !segments.contains(where: { $0.from != edges[i].from && $0.frame.intersects(segment) })
          else { return false }
          segments.append((edges[i].from, segment))
        }
      }
    }
    return true
  }
}

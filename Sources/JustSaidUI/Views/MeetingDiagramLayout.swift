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

  let width: CGFloat
  private let metrics: MeetingDiagramMetrics
  private(set) var height: CGFloat = 0
  private(set) var bands: [Band] = []
  private(set) var boxes: [String: CGRect] = [:]
  private(set) var labels: [Int: CGRect] = [:]
  private(set) var routes: [Route] = []
  private(set) var entry: [CGPoint] = []

  init?(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge], width: CGFloat, scale: TextScale) {
    let ids = Set(nodes.map(\.nodeID))
    guard width.isFinite, width > 0, (1...8).contains(nodes.count), edges.count <= 12,
      ids.count == nodes.count, edges.allSatisfy({ ids.contains($0.from) && ids.contains($0.to) && $0.from != $0.to }),
      let metrics = MeetingDiagramMetrics(nodes: nodes, edges: edges, scale: scale) else { return nil }
    self.width = width
    self.metrics = metrics
    if nodes.contains(where: { $0.group != nil }) {
      guard architecture(nodes, edges) else { return nil }
    } else {
      let plan = MeetingDiagramTopology(nodes: nodes, edges: edges)
      guard plan.backwardEdges.count <= 1 else { return nil }
      let order = plan.layers.flatMap { $0 }
      if plan.layers.allSatisfy({ $0.count == 1 }), adjacent(order, edges, excluding: plan.backwardEdges),
        rowWidth(order, edges) + Space.lg <= width {
        height = placeRow(order, edges, left: Space.lg, right: width, top: 0)
        if !plan.backwardEdges.isEmpty { height += metrics.line + Space.lg }
      } else {
        guard edges.count != 1 else { return nil }
        let rail = plan.backwardEdges.map { metrics.labelWidths[$0, default: 0] + Space.md }.max() ?? 0
        height = Space.lg
        guard placeLayers(plan.layers, edges, left: rail + Space.s3xs, right: width - Space.s3xs) else { return nil }
        if rail > 0, let left = boxes.values.map(\.minX).min(), let right = boxes.values.map(\.maxX).max() {
          let shift = (width - (left - rail) - right) / 2
          boxes = boxes.mapValues { $0.offsetBy(dx: shift, dy: 0) }
        }
      }
      if plan.layers.first?.count == 1, let id = order.first, let first = boxes[id] {
        if first.minY == 0 || order.allSatisfy({ boxes[$0]?.midY == first.midY }) {
          entry = [CGPoint(x: first.minX - 18, y: first.midY), CGPoint(x: first.minX, y: first.midY)]
        } else {
          entry = [CGPoint(x: first.midX, y: 5), CGPoint(x: first.midX, y: first.minY)]
        }
      }
    }
    guard boxes.count == nodes.count, height <= 460, connect(edges), fits(edges) else { return nil }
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
    row.reduce(0) { $0 + metrics.sizes[$1]!.width }
      + row.dropLast().reduce(0) { $0 + interval(after: $1, edges: edges) }
  }

  @discardableResult
  private mutating func placeRow(_ row: [String], _ edges: [SummaryFlowEdge], left: CGFloat,
    right: CGFloat, top: CGFloat) -> CGFloat {
    let h = row.map { metrics.sizes[$0]!.height }.max() ?? 0
    var x = left + (right - left - rowWidth(row, edges)) / 2
    for id in row {
      let size = metrics.sizes[id]!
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
        height += (labeled ? metrics.line + 42 : 32) + CGFloat(max(0, merge - 2)) * 8
      }
      let sizes = row.map { metrics.sizes[$0]! }
      let lineHeight = sizes.map(\.height).max() ?? 0
      let spare = right - left - sizes.reduce(0) { $0 + $1.width }
      guard spare >= CGFloat(row.count - 1) * Space.md else { return false }
      let gap = min(72, spare / CGFloat(max(1, row.count - 1)))
      var x = left + (spare - gap * CGFloat(row.count - 1)) / 2
      for (id, size) in zip(row, sizes) {
        boxes[id] = CGRect(x: x, y: height, width: size.width, height: size.height)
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
        spacing += max(needed, Space.s3xs)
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
    let rail = targets.first.map { metrics.sizes[$0]!.width + Space.lg } ?? 0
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
      let incoming = edges.indices.filter { edges[$0].to == edge.to }.sorted {
        boxes[edges[$0].from]!.midX < boxes[edges[$1].from]!.midX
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
          let x = (boxes.values.map(\.minX).min() ?? 0) - Space.md - metrics.labelWidths[i, default: 0] / 2
          points = [CGPoint(x: a.minX, y: a.midY), CGPoint(x: x, y: a.midY),
            CGPoint(x: x, y: b.midY), CGPoint(x: b.minX, y: b.midY)]
          labelCenter = CGPoint(x: x, y: (a.midY + b.midY) / 2)
        }
      } else {
        let x = b.midX + offset
        let turn = a.maxY + Space.md + max(0, abs(offset) - 8)
        guard turn <= b.minY - Space.sm else { return false }
        points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: turn),
          CGPoint(x: x, y: turn), CGPoint(x: x, y: b.minY)]
        let acrossBands = bands.first { $0.frame.contains(a) }
        if let upper = acrossBands, let lower = bands.first(where: { $0.frame.contains(b) }),
          upper.frame.maxY < lower.frame.minY {
          labelCenter = CGPoint(x: x, y: (upper.frame.maxY + lower.frame.minY) / 2)
        } else {
          labelCenter = CGPoint(x: x, y: (turn + b.minY) / 2)
        }
      }
      if let w = metrics.labelWidths[i] {
        labels[i] = CGRect(x: labelCenter.x - w / 2, y: labelCenter.y - metrics.line / 2,
          width: w, height: metrics.line)
      }
      let route = Route(points: points, dashed: edge.status == .proposed,
        gap: labels[i]?.insetBy(dx: -Space.s2xs, dy: -Space.s3xs))
      routes.append(route)
    }
    return true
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
          route.points[1].y != other[1].y { return false }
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

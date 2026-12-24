import JustSaidCore

/// 分层只决定上下游和回路，几何和绘制都保留全部边。
package struct MeetingDiagramTopology {
  package let layers: [[String]]
  package let backwardEdges: Set<Int>
  package let diagnostics: [String]

  package init(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge]) {
    // 1. 模型标了 feedback 的边先移出分层图（design §2.2 步骤 1）。
    var removed = Set(edges.indices.filter { edges[$0].feedbackMarked })
    // 2. 渲染是全函数：模型标漏的环在这里自己抓。每轮找一个环，移除环上
    //    「声明序最靠后的 source」那条边，继续，直到分层用图是 DAG。
    //    **不能只删 DFS 撞见的回边**：naive 规则会把正向边误判成回边（F5b 实测：
    //    DFS 先经移动端摸到分析平台，Web→分析就成了「回边」），6 节点被拉成 6 层、
    //    依赖方向视觉颠倒。环里至少有一条声明序下降的边（下标绕环不可能单调递增），
    //    删它确定、终止、保叙述序。
    //    **规则的正式契约在 `docs/specs/ui/design-system.md`「flow 剪圈规则」**；
    //    判别性夹具是 `Verification/UIScreenshots/FlowFixtures.swift` 的 F5b。
    while let cycleEdge = Self.findCycleRemovalCandidate(nodes: nodes, edges: edges, removed: removed) {
      removed.insert(cycleEdge)
    }
    // 3. 最长路径分层：层号 = 到任一源点的最长路径长度。
    var incoming: [String: [String]] = [:]
    for (index, edge) in edges.enumerated() where !removed.contains(index) {
      incoming[edge.to, default: []].append(edge.from)
    }
    var memo: [String: Int] = [:]
    func layer(of id: String) -> Int {
      if let cached = memo[id] { return cached }
      // 图已是 DAG，递归必然终止；孤立节点（无入边）落在第 0 层。
      let value = (incoming[id] ?? []).map { layer(of: $0) + 1 }.max() ?? 0
      memo[id] = value
      return value
    }
    var layerOf: [String: Int] = [:]
    for node in nodes { layerOf[node.nodeID] = layer(of: node.nodeID) }

    let maxLayer = layerOf.values.max() ?? 0
    var layers: [[String]] = (0...maxLayer).map { _ in [] }
    for node in nodes {
      layers[layerOf[node.nodeID] ?? 0].append(node.nodeID)
    }
    // 4. 几何最终权威（design §5.3）：凡 target 层号 ≤ source 层号的边按反向边
    //    渲染，与模型标记无关；不一致记 feedbackMarkMismatch，画面不变。
    var backwardEdges = Set<Int>()
    var diagnostics: [String] = []
    for (index, edge) in edges.enumerated() {
      let backward = (layerOf[edge.to] ?? 0) <= (layerOf[edge.from] ?? 0)
      if backward { backwardEdges.insert(index) }
      if backward != edge.feedbackMarked {
        diagnostics.append("feedbackMarkMismatch edge=\(edge.from)->\(edge.to)")
      }
    }
    self.layers = layers
    self.backwardEdges = backwardEdges
    self.diagnostics = diagnostics
  }

  /// 在（移除已判定反馈边之后的）分层用图上找一个环，返回环上声明序最靠后
  /// 的 source 所属边；找不到环（已是 DAG）返回 nil。
  private static func findCycleRemovalCandidate(
    nodes: [SummaryFlowNode],
    edges: [SummaryFlowEdge],
    removed: Set<Int>
  ) -> Int? {
    var adjacency: [String: [(edge: Int, target: String)]] = [:]
    for (index, edge) in edges.enumerated() where !removed.contains(index) {
      adjacency[edge.from, default: []].append((index, edge.to))
    }
    let declarationOrder = Dictionary(
      uniqueKeysWithValues: nodes.enumerated().map { ($0.element.nodeID, $0.offset) })
    // 0 = 未访问，1 = 在栈上（灰），2 = 已完成（黑）。
    var state: [String: Int] = [:]
    for seed in nodes where state[seed.nodeID, default: 0] == 0 {
      state[seed.nodeID] = 1
      // arrivedVia：经哪条边进栈，找回路时把树边捞回来。
      var stack: [(node: String, nextChild: Int, arrivedVia: Int?)] = [(seed.nodeID, 0, nil)]
      while let top = stack.last {
        let children = adjacency[top.node] ?? []
        guard top.nextChild < children.count else {
          state[top.node] = 2
          stack.removeLast()
          continue
        }
        stack[stack.count - 1].nextChild += 1
        let child = children[top.nextChild]
        let childState = state[child.target, default: 0]
        if childState == 1 {
          // 回边 top.node -> child.target：环 = 栈上 child.target 到栈顶的路径 + 这条边。
          var cycleEdges = [child.edge]
          if let cycleStart = stack.firstIndex(where: { $0.node == child.target }) {
            cycleEdges += stack[(cycleStart + 1)...].compactMap(\.arrivedVia)
          }
          return cycleEdges.max {
            (declarationOrder[edges[$0].from] ?? 0) < (declarationOrder[edges[$1].from] ?? 0)
          }
        }
        if childState == 0 {
          state[child.target] = 1
          stack.append((child.target, 0, child.edge))
        }
      }
    }
    return nil
  }
}

/// 列表也只展开一次。重访已完成的分支是汇合，回到当前祖先才是回路。
struct MeetingDiagramRow: Identifiable {
  let id: Int
  let node: SummaryFlowNode?
  let depth: Int
  let incoming: Int?
  let reference: String?
  let group: String?
  let destinations: [Int]

  static func rows(_ nodes: [SummaryFlowNode], _ edges: [SummaryFlowEdge]) -> [Self] {
    var rows: [Self] = []
    let outgoing = Dictionary(grouping: edges.indices, by: { edges[$0].from })
    // 旧文件直接解码，缺失的起点保留原编号。重复编号只能认领一次出边，节点仍各列一行。
    let ids = Set(nodes.map(\.nodeID))
    let missing = edges.filter { !ids.contains($0.from) }
    if nodes.contains(where: { $0.group != nil }) || ids.count != nodes.count || !missing.isEmpty {
      var claimed = Set<String>()
      var members = nodes
      for edge in missing where !members.contains(where: { $0.nodeID == edge.from }) {
        members.append(SummaryFlowNode(id: edge.id, nodeID: edge.from, title: edge.from))
      }
      var groups: [String?] = []
      if members.contains(where: { $0.group == nil }) { groups.append(nil) }
      for node in members where !groups.contains(node.group) { groups.append(node.group) }
      for group in groups {
        for (index, node) in members.filter({ $0.group == group }).enumerated() {
          rows.append(Self(id: rows.count, node: node, depth: 0, incoming: nil, reference: nil,
            group: index == 0 ? group : nil, destinations: claimed.insert(node.nodeID).inserted ? outgoing[node.nodeID] ?? [] : []))
        }
      }
      return rows
    }
    var seen = Set<String>()
    var path = Set<String>()
    func visit(_ id: String, depth: Int, via edge: Int?) {
      let node = nodes.first { $0.nodeID == id }
      if let node, seen.insert(id).inserted {
        path.insert(id)
        let next = outgoing[id] ?? []
        // 多条无条件路径共用的终点可直接接在动作后面。
        let inline = next.count == 1 && next.allSatisfy { index in
          let edge = edges[index]
          guard let target = nodes.first(where: { $0.nodeID == edge.to }),
            target.detail == nil, target.diagramEvidence(edges).isEmpty else { return false }
          return edge.diagramLabel == nil && outgoing[edge.to] == nil
            && edges.filter { $0.to == edge.to }.count > 1
        }
        rows.append(Self(id: rows.count, node: node, depth: depth, incoming: edge, reference: nil,
          group: nil, destinations: inline ? next : []))
        if inline {
          seen.insert(edges[next[0]].to)
        } else {
          for index in next { visit(edges[index].to, depth: depth + 1, via: index) }
        }
        path.remove(id)
      } else {
        let title = node?.title ?? id
        rows.append(Self(id: rows.count, node: nil, depth: depth, incoming: edge,
          reference: path.contains(id) ? "回到「\(title)」" : title, group: nil, destinations: []))
      }
    }
    let roots = nodes.filter { node in !edges.contains { $0.to == node.nodeID && !$0.feedbackMarked } }
    for node in roots + nodes where !seen.contains(node.nodeID) { visit(node.nodeID, depth: 0, via: nil) }
    return rows
  }
}

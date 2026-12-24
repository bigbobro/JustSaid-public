import CoreText
import Foundation
import JustSaidCore

/// 只读系统字体度量，不创建视图或依赖窗口。宽度包括 FigureNode 的左右内距。
struct MeetingDiagramMetrics {
  private typealias V1 = Tokens.V1
  private let meta: CTFont
  let line: CGFloat
  private(set) var sizes: [String: CGSize] = [:]
  private(set) var labelWidths: [Int: CGFloat] = [:]

  init?(nodes: [SummaryFlowNode], edges: [SummaryFlowEdge], scale: TextScale) {
    guard let regular = CTFontCreateUIFontForLanguage(.system, scale.size(V1.Text.meta.size), nil),
      let strong = CTFontCreateUIFontForLanguage(.emphasizedSystem, scale.size(V1.Text.strong.size), nil)
    else { return nil }
    meta = regular
    line = ceil(scale.size(V1.Text.meta.lineHeight))
    let padding = 2 * V1.Space.sm
    let maximum = 12 * scale.size(V1.Text.body.size)
    for node in nodes {
      let title = NSMutableAttributedString(attributedString: styled(node.title, strong))
      for mark in node.diagramEvidence(edges) where !mark.figureLabel.isEmpty {
        title.append(styled(" " + mark.figureLabel, regular))
      }
      let detail = styled(node.detail ?? "", regular)
      let landings = edges.filter { $0.to == node.nodeID }.count
      let radius = edges.contains { $0.from == node.nodeID } ? V1.Space.sm : scale.size(19)
      let minimum = CGFloat(max(0, landings - 1)) * 16 + 2 * radius
      let width = min(maximum, max(minimum, padding + max(length(title), length(detail))))
      guard minimum <= maximum,
        let titleLines = lines(title, width - padding), let detailLines = lines(detail, width - padding)
      else { return nil }
      let h = titleLines * ceil(scale.size(V1.Text.strong.lineHeight)) + detailLines * line
        + (detailLines > 0 ? V1.Space.s3xs : 0) + 2 * V1.Space.s2xs
      sizes[node.nodeID] = CGSize(width: width, height: max(scale.size(38), h))
    }
    for (i, edge) in edges.enumerated() {
      if let label = edge.diagramLabel {
        guard !label.contains(where: \.isNewline) else { return nil }
        labelWidths[i] = textWidth(label)
      }
    }
  }

  func textWidth(_ text: String) -> CGFloat { length(styled(text, meta)) }

  private func styled(_ text: String, _ font: CTFont) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
  }

  private func length(_ text: NSAttributedString) -> CGFloat {
    ceil(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)) + V1.Space.s2xs
  }

  private func lines(_ text: NSAttributedString, _ width: CGFloat) -> CGFloat? {
    if text.length == 0 { return 0 }
    guard !text.string.contains(where: \.isNewline) else { return nil }
    let typesetter = CTTypesetterCreateWithAttributedString(text)
    let first = CTTypesetterSuggestLineBreak(typesetter, 0, width)
    if first == text.length { return 1 }
    guard first > 0, first + CTTypesetterSuggestLineBreak(typesetter, first, width) == text.length else { return nil }
    return 2
  }
}

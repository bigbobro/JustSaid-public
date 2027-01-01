import JustSaidCore
import SwiftUI

/// 会议详情页里 Markdown 类产物(纪要 / 会中总结留痕 / 补充记录)的正文渲染。
///
/// 刻意不引入 Markdown 依赖:落盘的四种产物都是本应用自己写出来的,行级结构固定
/// (`#`/`##`/`###` 标题、`- ` 要点、`| ` 表格、`> ` 引言),按行分派样式就够了,
/// 行内的 `**强调**` 交给 `AttributedString(markdown:)`。
///
/// 完整转写走 `TranscriptDocumentView`:它要按说话人配色、点名字筛选、右键更正说话人,
/// 挤进这套按行分派的渲染里两头不讨好。这里只负责它的空态提示。
struct MeetingDocumentView: View {
  let document: MeetingDocument
  var scrollOffset: Binding<CGFloat>? = nil
  /// 本场的提示，和正文同一列，随正文滚。
  var notice: AnyView? = nil
  /// 和目录共用：读到哪一节、要跳到哪一节。
  var focus: MeetingContentsFocus? = nil

  @Environment(\.textScale) private var textScale

  var body: some View {
    if let body = document.body {
      if let structuredMinutes = document.structuredMinutes,
        let structuredView = MinutesStructuredView(
          document: structuredMinutes,
          minutesMarkdown: body,
          onJumpToTranscript: document.onJumpToTranscript
        )
      {
        VStack(alignment: .leading, spacing: .zero) {
          if let notice { notice.leadingReadingColumn() }
          structuredView.rememberedScrollOffset(scrollOffset)
        }
        .clearOfMeetingHeader()
      } else {
        plainTextBody(body)
      }
    } else {
      // 空态和正文同一列，左上对齐、正文字号，不摆在整页正中。提示多时放不下，也能滚。
      ScrollView {
        MeetingHeaderScrollContent {
          VStack(alignment: .leading, spacing: .zero) {
            notice
            if !document.emptyHint.isEmpty {
              Text(document.emptyHint)
                .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
                .foregroundStyle(Tokens.V1.Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Tokens.V1.Space.lg)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .leadingReadingColumn()
          .runtimeAccessibilityIdentifier("meeting.document.empty")
        }
      }
      .meetingHeaderScrollIndicators()
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  /// 英文版、旧版等只有 Markdown 的正文：和「这场会」同一条左缘、同一个行宽；
  /// 拿不到结构，不画类型列（ui-polish F-03）。二级标题各成一节，和目录对得上。
  private func plainTextBody(_ body: String) -> some View {
    let sections = MarkdownSection.split(body)
    return TrackedReadingScroll(
      sections: sections.compactMap(\.key), focus: focus, offset: scrollOffset
    ) {
      VStack(alignment: .leading, spacing: .zero) {
        if let notice { notice.leadingReadingColumn() }
        VStack(alignment: .leading, spacing: .zero) {
          ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
            VStack(alignment: .leading, spacing: .zero) {
              ForEach(Array(MarkdownBlock.split(section.lines).enumerated()), id: \.offset) { _, block in
                switch block {
                case .line(let line):
                  MarkdownLineView(line: line, fontSize: textScale.size(Tokens.V1.Text.body.size))
                case .table(let table):
                  MarkdownTableView(table: table)
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .readingSection(section.key)
          }
        }
        .padding(.vertical, Tokens.V1.Space.lg)
        .leadingReadingColumn()
        .runtimeAccessibilityIdentifier("meeting.document.body")
      }
    }
  }
}

/// 一份 Markdown 正文按二级标题切开的一节。第一个二级标题之前的行没有键，不进目录。
struct MarkdownSection {
  let key: String?
  let title: String
  var lines: [String]

  static func split(_ body: String) -> [MarkdownSection] {
    var sections: [MarkdownSection] = []
    for line in body.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("## ") {
        let title = String(MarkdownLineView.inlineText(String(trimmed.dropFirst(3))).characters)
        sections.append(.init(key: "heading-\(sections.count)", title: title, lines: [line]))
      } else if sections.isEmpty {
        sections.append(.init(key: nil, title: "", lines: [line]))
      } else {
        sections[sections.count - 1].lines.append(line)
      }
    }
    return sections
  }
}

/// 正文里的一行，或连在一起的一张表。
enum MarkdownBlock: Equatable {
  struct Table: Equatable {
    let header: [String]
    let rows: [[String]]
  }

  case line(String)
  case table(Table)

  /// 表头下面跟着「| --- |」才算表，其余带竖线的行照原文画。
  static func split(_ lines: [String]) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var index = 0
    while index < lines.count {
      guard let header = cells(lines[index]), index + 1 < lines.count, let rule = cells(lines[index + 1]),
        rule.count == header.count, rule.allSatisfy(isRule)
      else {
        blocks.append(.line(lines[index]))
        index += 1
        continue
      }
      index += 2
      var rows: [[String]] = []
      while index < lines.count, let row = cells(lines[index]) {
        rows.append(row)
        index += 1
      }
      blocks.append(.table(Table(header: header, rows: rows)))
    }
    return blocks
  }

  private static func isRule(_ cell: String) -> Bool {
    cell.contains("-") && cell.allSatisfy { $0 == "-" || $0 == ":" }
  }

  /// 一行表格的各格。`\|` 是格子里的竖线，`<br>` 是格内换行，和写出时的转义对应。
  private static func cells(_ line: String) -> [String]? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("|") else { return nil }
    var cells: [String] = []
    var current = ""
    var isEscaped = false
    for character in trimmed.dropFirst() {
      if isEscaped {
        current += character == "|" ? "|" : "\\" + String(character)
        isEscaped = false
      } else if character == "\\" {
        isEscaped = true
      } else if character == "|" {
        cells.append(current)
        current = ""
      } else {
        current.append(character)
      }
    }
    if isEscaped { current += "\\" }
    // 行尾的竖线可以省略。
    if !current.trimmingCharacters(in: .whitespaces).isEmpty { cells.append(current) }
    return cells.isEmpty ? nil : cells.map {
      $0.replacingOccurrences(of: "<br>", with: "\n").trimmingCharacters(in: .whitespaces)
    }
  }
}

/// 只有 Markdown 的正文里的表：各列等宽，格内折行，不横向滚。字和线照图里的表格。
struct MarkdownTableView: View {
  let table: MarkdownBlock.Table

  @Environment(\.textScale) private var textScale

  private var columns: Int { max(table.header.count, table.rows.map(\.count).max() ?? 0) }

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      row(table.header, style: Tokens.V1.Text.strong).padding(.bottom, Tokens.V1.Space.xs)
      ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
        Rectangle().fill(Tokens.V1.Color.figureRule).frame(height: Tokens.V1.Size.controlRuleWidth)
        row(cells, style: Tokens.V1.Text.body).padding(.vertical, Tokens.V1.Space.xs)
      }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
    .runtimeAccessibilityIdentifier("meeting.document.table")
  }

  private func row(_ cells: [String], style: Tokens.V1.TextStyle) -> some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.md) {
      ForEach(0..<columns, id: \.self) { index in
        Text(MarkdownLineView.inlineText(index < cells.count ? cells[index] : ""))
          .readingText(style, size: textScale.size(style.size))
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

// MARK: - 和目录对位的滚动

/// 会中记录、速记要点、英文版和旧版的滚动容器。三件事：读到哪一节告诉目录，点目录滚过去，
/// 内容变短又变回来时（换列宽、重新读盘）回到原处。只在换节时写共用状态，不逐帧发布。
/// 在会后正文列里还带着页头收放，见 `MeetingHeaderScroll`。
struct TrackedReadingScroll<Content: View>: View {
  /// 正文里能定位的各节，按先后。标记见 `readingSection(_:)`。
  let sections: [String]
  let focus: MeetingContentsFocus?
  /// 右栏只接跳转，目录的当前项跟着正文走。
  var reportsCurrent = true
  let offset: Binding<CGFloat>?
  @ViewBuilder let content: () -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.meetingHeaderScroll) private var header
  @State private var tracker = ReadingTracker()
  @State private var position = ScrollPosition()

  /// 滚动容器用的位置，含页头收起的那一段。
  private var containerOffset: Binding<CGFloat>? { header.containerOffset(offset) }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        MeetingHeaderScrollContent { content().environment(\.readingTracker, tracker) }
      }
      .meetingHeaderScrollIndicators()
      .coordinateSpace(.named(ReadingTracker.space))
      .onScrollGeometryChange(for: ReadingTracker.Extent.self) {
        .init(offset: $0.contentOffset.y, reach: max(0, $0.contentSize.height - $0.containerSize.height))
      } action: { old, new in
        if let target = tracker.move(from: old, to: new) { restore(target) }
      }
      .rememberedScrollOffset(containerOffset, restoresOnAppear: false, position: $position)
      .onChange(of: sections, initial: true) { _, sections in
        tracker.sections = sections
        tracker.focus = reportsCurrent ? focus : nil
        tracker.header = header
        tracker.refresh()
      }
      .onChange(of: focus?.request) { _, request in
        guard case .section(let key) = request, sections.contains(key) else { return }
        focus?.request = nil
        tracker.jump(to: key)
        let animation: Animation? = reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)
        header?.move(toStart: key == sections.first, animation: animation, lasting: Tokens.V1.Motion.base)
        withAnimation(animation) {
          // 第一节前面还有标题和本场的提示：回到开头，一起看得到。
          if key == sections.first { position.scrollTo(edge: .top) } else { proxy.scrollTo(key, anchor: .top) }
        }
        Task { @MainActor in
          try? await Task.sleep(for: .seconds(2 * Tokens.V1.Motion.base))
          tracker.settle(key)
        }
      }
    }
    .onAppear {
      guard let saved = containerOffset?.wrappedValue, saved > 0.5 else { return }
      tracker.unreached = saved
      // 出现时已经排满就直接回去，不先露一眼开头。
      if tracker.extent.reach + 0.5 >= saved { restore(saved) }
      // 内容一出现就已排满时几何不会再变：稍后兜底滚一次。
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(200))
        if let target = tracker.unreached { restore(target) }
      }
    }
    .onDisappear { containerOffset?.wrappedValue = tracker.unreached ?? tracker.extent.offset }
  }

  /// 回到读过的位置，页头不跟着动。
  private func restore(_ target: CGFloat) {
    header?.hold()
    position.scrollTo(y: target)
  }
}

/// 滚动几何的落脚处：不被观察，逐帧写入不触发重算。
@MainActor
final class ReadingTracker {
  struct Extent: Equatable {
    var offset: CGFloat = 0
    /// 最多能滚到哪。
    var reach: CGFloat = 0
  }

  nonisolated static let space = "tracked-reading-scroll"

  var sections: [String] = []
  weak var focus: MeetingContentsFocus?
  weak var header: MeetingHeaderScroll?
  private(set) var extent = Extent()
  /// 想回去、但内容暂时没有那么长的位置。人自己滚开就作废。
  var unreached: CGFloat?
  private var tops: [String: CGFloat] = [:]
  private var jumping: String?
  /// 点目录停下的那一处。靠近末尾的几节滚不到顶，没再滚之前仍算点的那一节。
  private var held: (key: String, offset: CGFloat)?

  func place(_ key: String, top: CGFloat) {
    tops[key] = top
    refresh()
  }

  /// 返回要补滚到的位置。
  func move(from old: Extent, to new: Extent) -> CGFloat? {
    extent = new
    defer { refresh() }
    if new.reach < old.reach - 0.5, old.offset > new.reach + 0.5 {
      unreached = max(unreached ?? 0, old.offset)
    } else if let target = unreached {
      if new.reach + 0.5 >= target {
        unreached = nil
        return target
      }
      if new.reach == old.reach, abs(new.offset - new.reach) > 1 { unreached = nil }
    }
    return nil
  }

  func jump(to key: String) {
    unreached = nil
    jumping = key
    publish(key)
  }

  func settle(_ key: String) {
    guard jumping == key else { return }
    jumping = nil
    held = (key, extent.offset)
    refresh()
  }

  func refresh() {
    guard jumping == nil, focus != nil, !sections.isEmpty else { return }
    if let held, abs(held.offset - extent.offset) < 1, sections.contains(held.key) {
      return publish(held.key)
    }
    held = nil
    let line = (header?.covered ?? 0) + Tokens.V1.Space.xl
    var current = sections[0]
    for key in sections {
      if let top = tops[key], top <= line { current = key }
    }
    // 内容不满一屏时谈不上「滚到底」。
    if extent.reach > 2, extent.offset >= extent.reach - 2, let last = sections.last { current = last }
    publish(current)
  }

  private func publish(_ key: String) {
    if let focus, focus.current != key { focus.current = key }
  }
}

private struct ReadingTrackerKey: EnvironmentKey {
  static let defaultValue: ReadingTracker? = nil
}

extension EnvironmentValues {
  fileprivate var readingTracker: ReadingTracker? {
    get { self[ReadingTrackerKey.self] }
    set { self[ReadingTrackerKey.self] = newValue }
  }
}

private struct ReadingSectionAnchor: ViewModifier {
  let key: String
  @Environment(\.readingTracker) private var tracker

  func body(content: Content) -> some View {
    content
      .id(key)
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .named(ReadingTracker.space)).minY
      } action: { top in
        tracker?.place(key, top: top)
      }
  }
}

extension View {
  /// `TrackedReadingScroll` 里能定位的一节，键和目录条目相同。没有键的照原样画。
  @ViewBuilder
  func readingSection(_ key: String?) -> some View {
    if let key { modifier(ReadingSectionAnchor(key: key)) } else { self }
  }
}

// MARK: - Markdown 行

/// 一行 Markdown。标题三级是章题、题名、小标题，跟着阅读字号一起放大。
struct MarkdownLineView: View {
  let line: String
  let fontSize: CGFloat

  private var scale: CGFloat { fontSize / Tokens.V1.Text.body.size }

  var body: some View {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty {
      Color.clear.frame(height: Tokens.V1.Space.xs)
    } else if trimmed.hasPrefix("### ") {
      heading(String(trimmed.dropFirst(4)), Tokens.V1.Text.heading, top: Tokens.V1.Space.sm)
    } else if trimmed.hasPrefix("## ") {
      heading(String(trimmed.dropFirst(3)), Tokens.V1.Text.title, top: Tokens.V1.Space.lg)
    } else if trimmed.hasPrefix("# ") {
      heading(String(trimmed.dropFirst(2)), Tokens.V1.Text.chapter, top: .zero)
    } else if trimmed.hasPrefix("> ") {
      Text(String(trimmed.dropFirst(2)))
        .readingText(Tokens.V1.Text.meta, size: Tokens.V1.Text.meta.size * scale)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Tokens.V1.Space.xs)
        .overlay(alignment: .leading) {
          Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.meetingEvidenceBarWidth)
        }
        .padding(.vertical, Tokens.V1.Space.s2xs)
    } else if trimmed.hasPrefix("|") {
      // 不成表的竖线行按原文折行，不横向滚；成表的由 `MarkdownTableView` 画。
      Text(trimmed)
        .font(.system(size: Tokens.V1.Text.action.size * scale, design: .monospaced))
        .foregroundStyle(Tokens.V1.Color.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Tokens.V1.Space.s2xs)
    } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
      // 会议包每级缩进两格。手改稿的制表符也算一级，避免过长的行首空白把正文推出窗口。
      let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Circle()
          .fill(Tokens.V1.Color.ink4)
          .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
          .firstLineBullet(fontSize: fontSize)
        paragraph(String(trimmed.dropFirst(2)))
      }
      .padding(.leading, CGFloat(min((indent + 1) / 2, 4)) * Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.s2xs)
    } else {
      paragraph(trimmed).padding(.vertical, Tokens.V1.Space.s2xs)
    }
  }

  private func paragraph(_ text: String) -> some View {
    Text(Self.inlineText(text))
      .readingText(size: fontSize)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func heading(_ text: String, _ style: Tokens.V1.TextStyle, top: CGFloat) -> some View {
    Text(Self.inlineText(text))
      .readingText(style, size: style.size * scale)
      .foregroundStyle(Tokens.V1.Color.ink)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, top)
      .padding(.bottom, Tokens.V1.Space.s2xs)
  }

  /// 行内 `**强调**` / `` `代码` `` 交给系统解析；解析不了就原样显示，不吞内容。
  static func inlineText(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }
}

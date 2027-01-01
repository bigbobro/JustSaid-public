import AppKit
import JustSaidCore
import SwiftUI

/// 带正文角标的回答正文（设计系统「会中问答 › 正文角标」，prd §3.4）。
///
/// SwiftUI 的 `Text` 给不了每个角标各自的悬停提示、Tab 焦点和朗读名，所以这一段用 TextKit 画：
/// 角标是 `type-micro`、`color-accent` 的上标编号，比正文基线上移 `space-2xs`，左右各留
/// `space-2xs` 点击余量；悬停加下划线、指针变手形、提示网页标题；点了交给 `openURL`
/// （默认是系统浏览器）。Tab 按正文顺序走过每个角标，焦点是外扩 2px 的 `color-focus` 环；
/// 朗读名是编号加网页标题（prd §3.9 W2c）。没有角标的回答不走这里，照旧用 `Text`。
struct MeetingQACitedText: NSViewRepresentable {
  let answer: MeetingQAAnswer
  let dimmed: Bool
  let identifier: String
  var style = Tokens.V1.Text.body

  func makeNSView(context: Context) -> MeetingQACitationTextView {
    MeetingQACitationTextView()
  }

  func updateNSView(_ view: MeetingQACitationTextView, context: Context) {
    let openURL = context.environment.openURL
    view.openURL = { openURL($0) }
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
    view.configure(
      answer: answer, dimmed: dimmed, names: context.environment.liveReferenceNames,
      bodySize: context.environment.textScale.size(style.size),
      lineHeight: context.environment.textScale.size(style.lineHeight))
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: MeetingQACitationTextView, context: Context
  ) -> CGSize? {
    nsView.fittingSize(width: proposal.width)
  }
}

final class MeetingQACitationTextView: NSTextView {
  struct Link: Equatable {
    let number: Int
    let url: URL
    /// 悬停提示：网页标题，没有标题写域名。
    let title: String
    /// 在 `textStorage` 里的范围（UTF-16，TextKit 的单位）。
    let range: NSRange

    /// 朗读名：编号加网页标题，不加别的字（prd §3.9 W2c）。
    var accessibilityName: String { "\(number)，\(title)" }
  }

  private(set) var links: [Link] = []
  private(set) var focusedLink: Int?
  private(set) var hoveredLink: Int?
  var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

  private var configuredAnswer: MeetingQAAnswer?
  private var configuredDimmed = false
  private var configuredBodySize: CGFloat?
  private var configuredLineHeight: CGFloat?
  private var configuredNames: [String: String]?
  private var pressedLink: Int?
  private var linkElements: [MeetingQACitationAccessibilityElement] = []
  private var trackingArea: NSTrackingArea?

  init() {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(
      size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    super.init(frame: .zero, textContainer: container)
    isEditable = false
    isSelectable = true
    isRichText = false
    drawsBackground = false
    textContainerInset = .zero
    isVerticallyResizable = false
    isHorizontallyResizable = false
    focusRingType = .none
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    super.init(frame: frameRect, textContainer: container)
  }

  // MARK: 内容

  func configure(
    answer: MeetingQAAnswer, dimmed: Bool, names: [String: String]? = nil,
    bodySize: CGFloat = Tokens.V1.Text.body.size, lineHeight: CGFloat? = nil
  ) {
    guard answer != configuredAnswer || dimmed != configuredDimmed || names != configuredNames
      || configuredBodySize != bodySize || configuredLineHeight != lineHeight
    else { return }
    configuredBodySize = bodySize
    configuredLineHeight = lineHeight
    configuredNames = names
    configuredAnswer = answer
    configuredDimmed = dimmed
    let (text, links) = Self.attributedBody(
      answer: answer, dimmed: dimmed, names: names, bodySize: bodySize, lineHeight: lineHeight)
    textStorage?.setAttributedString(text)
    self.links = links
    focusedLink = nil
    hoveredLink = nil
    linkElements = links.indices.map { MeetingQACitationAccessibilityElement(owner: self, index: $0) }
    window?.invalidateCursorRects(for: self)
    needsDisplay = true
  }

  /// 正文与角标。角标插在 `citationMarks` 给的码位处；万一落在一个字形簇中间（如 emoji 和肤色），
  /// 挪到这个字形簇之后，不把字拆开。
  static func attributedBody(
    answer: MeetingQAAnswer, dimmed: Bool, names: [String: String]? = nil,
    bodySize: CGFloat = Tokens.V1.Text.body.size, lineHeight: CGFloat? = nil
  ) -> (NSAttributedString, [Link]) {
    // 按原始码位切片后再渲染，昵称长度变化不移动正文角标的切点。
    func render(_ slice: Substring) -> String {
      answer.displayText(String(slice), names: names ?? [:])
    }
    let body = answer.body
    let bodyFont = NSFont.systemFont(ofSize: bodySize)
    let paragraph = NSMutableParagraphStyle()
    let style = Tokens.V1.Text.body
    paragraph.minimumLineHeight = lineHeight ?? (style.lineHeight * bodySize / style.size)
    let bodyAttributes: [NSAttributedString.Key: Any] = [
      .font: bodyFont,
      .foregroundColor: NSColor(dimmed ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink),
    ]
    let result = NSMutableAttributedString()
    var links: [Link] = []
    var consumed = body.startIndex
    let scalars = body.unicodeScalars
    let length = scalars.count
    var marksByOffset: [(offset: Int, numbers: [Int])] = []
    for mark in answer.citationMarks where mark.offset >= 0 && mark.offset <= length {
      if marksByOffset.last?.offset == mark.offset {
        if !marksByOffset[marksByOffset.count - 1].numbers.contains(mark.number) {
          marksByOffset[marksByOffset.count - 1].numbers.append(mark.number)
        }
      } else {
        marksByOffset.append((mark.offset, [mark.number]))
      }
    }
    for group in marksByOffset {
      var index = scalars.index(scalars.startIndex, offsetBy: group.offset)
      if index < body.endIndex, index.samePosition(in: body) == nil {
        index = body.rangeOfComposedCharacterSequence(at: index).upperBound
      }
      if index > consumed {
        result.append(NSAttributedString(string: render(body[consumed..<index]), attributes: bodyAttributes))
        consumed = index
      }
      for number in group.numbers.sorted() {
        guard answer.webCitations.indices.contains(number - 1) else { continue }
        let citation = answer.webCitations[number - 1]
        let title = citation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = Link(
          number: number, url: citation.url,
          title: title.isEmpty ? Self.domain(of: citation.url) : title,
          range: NSRange(location: result.length, length: String(number).utf16.count))
        // 左右各 space-2xs：前一个字（或前一个角标）后面加，编号最后一位后面加。
        Self.addKern(Tokens.V1.Space.s2xs, toLastCharacterOf: result)
        result.append(
          NSAttributedString(
            string: String(number),
            attributes: [
              .font: NSFont.systemFont(ofSize: Tokens.V1.Text.micro.size, weight: .semibold),
              .foregroundColor: NSColor(Tokens.V1.Color.accent),
              .baselineOffset: Tokens.V1.Space.s2xs,
              .toolTip: link.title,
              .meetingQACitationURL: citation.url,
            ]))
        Self.addKern(Tokens.V1.Space.s2xs, toLastCharacterOf: result)
        links.append(link)
      }
    }
    if consumed < body.endIndex {
      result.append(NSAttributedString(string: render(body[consumed...]), attributes: bodyAttributes))
    }
    // 角标也要继承整段行高，首字符就有引用时仍与普通正文一致。
    result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
    return (result, links)
  }

  private static func addKern(_ amount: CGFloat, toLastCharacterOf text: NSMutableAttributedString) {
    guard text.length > 0 else { return }
    let range = (text.string as NSString).rangeOfComposedCharacterSequence(at: text.length - 1)
    let current = text.attribute(.kern, at: range.location, effectiveRange: nil) as? CGFloat ?? 0
    text.addAttribute(.kern, value: current + amount, range: range)
  }

  static func domain(of url: URL) -> String {
    let host = url.host(percentEncoded: false) ?? url.absoluteString
    return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  func fittingSize(width proposed: CGFloat?) -> CGSize {
    guard let container = textContainer, let layout = layoutManager else { return .zero }
    let width = proposed.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
    container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    return CGSize(width: proposed?.isFinite == true ? width : ceil(used.width), height: ceil(used.height))
  }

  // MARK: 位置

  /// 角标的可点区域（视图坐标）：编号字形加左右各 space-2xs。
  func linkRect(_ index: Int) -> NSRect {
    glyphRect(index).insetBy(dx: -Tokens.V1.Space.s2xs, dy: 0)
  }

  /// 编号字形本身（焦点环外扩的基准）。
  private func glyphRect(_ index: Int) -> NSRect {
    guard links.indices.contains(index), let layout = layoutManager, let container = textContainer
    else { return .zero }
    let glyphs = layout.glyphRange(forCharacterRange: links[index].range, actualCharacterRange: nil)
    var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
    rect.origin.x += textContainerOrigin.x
    rect.origin.y += textContainerOrigin.y
    // 最后一位带着右侧余量的字距，字形框不算它。
    rect.size.width = max(0, rect.width - Tokens.V1.Space.s2xs)
    return rect
  }

  func link(at point: NSPoint) -> Int? {
    links.indices.first { linkRect($0).contains(point) }
  }

  func open(_ index: Int) {
    guard links.indices.contains(index) else { return }
    openURL(links[index].url)
  }

  // MARK: 鼠标

  override func resetCursorRects() {
    super.resetCursorRects()
    for index in links.indices { addCursorRect(linkRect(index), cursor: .pointingHand) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    setHovered(link(at: convert(event.locationInWindow, from: nil)))
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    setHovered(nil)
  }

  private func setHovered(_ index: Int?) {
    guard index != hoveredLink, let storage = textStorage else { return }
    if let old = hoveredLink, links.indices.contains(old) {
      storage.removeAttribute(.underlineStyle, range: links[old].range)
    }
    if let index, links.indices.contains(index) {
      storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: links[index].range)
    }
    hoveredLink = index
  }

  override func mouseDown(with event: NSEvent) {
    guard let index = link(at: convert(event.locationInWindow, from: nil)) else {
      pressedLink = nil
      super.mouseDown(with: event)
      return
    }
    pressedLink = index
  }

  override func mouseUp(with event: NSEvent) {
    guard let pressed = pressedLink else {
      super.mouseUp(with: event)
      return
    }
    pressedLink = nil
    if link(at: convert(event.locationInWindow, from: nil)) == pressed { open(pressed) }
  }

  // MARK: 键盘

  /// 复制、拖出、服务菜单都走这里：只给纯文本，去掉角标编号，复制「增长 12%」不会带出「12%1」。
  override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
    guard let storage = textStorage else { return false }
    let string = storage.string as NSString
    var text = ""
    for value in selectedRanges {
      let range = value.rangeValue
      guard range.length > 0, NSMaxRange(range) <= storage.length else { continue }
      storage.enumerateAttribute(.meetingQACitationURL, in: range) { mark, part, _ in
        if mark == nil { text += string.substring(with: part) }
      }
    }
    guard !text.isEmpty else { return false }
    pboard.clearContents()
    return pboard.setString(text, forType: .string)
  }

  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

  override var canBecomeKeyView: Bool { !links.isEmpty }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    // 用键盘走进来时落在第一个（Shift-Tab 时最后一个）角标上；鼠标点进来不选角标。
    let event = NSApp.currentEvent ?? window?.currentEvent
    let byMouse = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event?.type)
    if !byMouse, !links.isEmpty {
      let backward = event?.type == .keyDown && event?.modifierFlags.contains(.shift) == true
      setFocused(backward ? links.count - 1 : 0)
    }
    return true
  }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    setFocused(nil)
    return true
  }

  override func keyDown(with event: NSEvent) {
    guard !links.isEmpty else {
      super.keyDown(with: event)
      return
    }
    switch event.keyCode {
    case Self.tabKey:
      let backward = event.modifierFlags.contains(.shift)
      let next = focusedLink.map { backward ? $0 - 1 : $0 + 1 } ?? (backward ? links.count - 1 : 0)
      if links.indices.contains(next) {
        setFocused(next)
      } else {
        setFocused(nil)
        if backward { window?.selectPreviousKeyView(self) } else { window?.selectNextKeyView(self) }
      }
    case 36, 49, 76:  // Return、空格、小键盘 Enter
      if let focusedLink { open(focusedLink) } else { super.keyDown(with: event) }
    default:
      super.keyDown(with: event)
    }
  }

  private static let tabKey: UInt16 = 48

  private func setFocused(_ index: Int?) {
    guard index != focusedLink else { return }
    focusedLink = index
    needsDisplay = true
    if let index {
      scrollToVisible(linkRect(index).insetBy(dx: -Tokens.V1.Size.focusWidth * 2, dy: -Tokens.V1.Size.focusWidth * 2))
      NSAccessibility.post(element: linkElements[index], notification: .focusedUIElementChanged)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let focusedLink, window?.firstResponder === self else { return }
    let width = Tokens.V1.Size.focusWidth
    // 链接本来没有边，焦点环外扩 2px（设计系统「可访问性」）。
    let ring = glyphRect(focusedLink).insetBy(dx: -width / 2, dy: -width / 2)
    let path = NSBezierPath(roundedRect: ring, xRadius: Tokens.V1.Radius.xs, yRadius: Tokens.V1.Radius.xs)
    path.lineWidth = width
    NSColor(Tokens.V1.Color.focus).setStroke()
    path.stroke()
  }

  // MARK: 朗读

  override func accessibilityChildren() -> [Any]? {
    (super.accessibilityChildren() ?? []) + linkElements
  }

  func accessibilityElements() -> [MeetingQACitationAccessibilityElement] { linkElements }

  func screenRect(for index: Int) -> NSRect {
    guard let window else { return .zero }
    return window.convertToScreen(convert(linkRect(index), to: nil))
  }
}

/// 每个角标一个朗读元素：角色是链接，名字是编号加网页标题，按下就打开。
/// 文本视图在主 actor 上创建角标。AppKit 的三个重写方法继承非隔离签名。
final class MeetingQACitationAccessibilityElement: NSAccessibilityElement {
  private weak var owner: MeetingQACitationTextView?
  let index: Int

  @MainActor
  init(owner: MeetingQACitationTextView, index: Int) {
    self.owner = owner
    self.index = index
    super.init()
    let link = owner.links[index]
    setAccessibilityRole(.link)
    setAccessibilityLabel(link.accessibilityName)
    setAccessibilityURL(link.url)
    setAccessibilityParent(owner)
  }

  // 外部 AX 请求在主线程到达。本进程若从后台直接查询，按角标不可用处理，不跨线程访问视图。
  private func withOwner<Result: Sendable>(
    _ body: @MainActor (MeetingQACitationTextView, Int) -> Result
  ) -> Result? {
    guard Thread.isMainThread, let owner else { return nil }
    // Safety invariant: 上一行已确认在主线程，主线程就是主 actor 的执行器。
    return MainActor.assumeIsolated { [index] in body(owner, index) }
  }

  override func accessibilityFrame() -> NSRect {
    withOwner { $0.screenRect(for: $1) } ?? .zero
  }

  override func isAccessibilityFocused() -> Bool {
    withOwner { $0.focusedLink == $1 } ?? false
  }

  override func accessibilityPerformPress() -> Bool {
    withOwner { $0.open($1) } != nil
  }
}

extension NSAttributedString.Key {
  /// 角标对应的网址。不用 `.link`：那样 TextKit 会再生成一套自带的链接朗读元素和点击行为。
  static let meetingQACitationURL = NSAttributedString.Key("JustSaidMeetingQACitationURL")
}

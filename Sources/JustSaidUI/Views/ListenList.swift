import AppKit
import Combine
import SwiftUI

/// 右栏一列原话里选中哪段、右栏在播哪段、正文亮着哪句。核对栏和登记选段共用这一份规则：
/// 点一段只看，点播放键才出声；选中的只有一段，从右栏听到的也只会是它。
@MainActor @Observable
final class ListenPick {
  fileprivate(set) var selected: String? {
    didSet {
      guard selected != oldValue else { return }
      if let oldValue { light(oldValue).isSelected = false }
      if let selected { light(selected).isSelected = true }
    }
  }
  /// 正文里亮着的那句的行键。改完人选中落到下一段时，它还留在刚改的那段。
  fileprivate(set) var shown: String?
  /// 右栏正在播的段。正文开始的连续播放不算。
  var playing: String? {
    didSet {
      guard playing != oldValue else { return }
      if let oldValue { light(oldValue).isPlaying = false }
      if let playing { light(playing).isPlaying = true }
      AccessibilityAnnouncement.post(playing == nil ? "已停止" : "正在播放")
    }
  }
  /// 一段自己的状态。每段只看自己的，换一段只重画两段，几百段的列表也一样快。
  @MainActor @Observable
  fileprivate final class Light {
    var isSelected = false
    var isPlaying = false
  }
  @ObservationIgnored private var lights: [String: Light] = [:]

  fileprivate func light(_ id: String) -> Light {
    if let light = lights[id] { return light }
    let light = Light()
    light.isSelected = selected == id
    light.isPlaying = playing == id
    lights[id] = light
    return light
  }

  /// 焦点框只在用键盘时画。
  fileprivate var showsFocus = false
  /// 按住方向键时正文先不动，松开才去。
  @ObservationIgnored fileprivate var awaitsRelease = false

  /// 停掉选中这段的声音。
  @ObservationIgnored fileprivate var stop: () -> Void = {}

  /// 拖选着字的那段文字，整列最多一段。
  @ObservationIgnored fileprivate weak var marked: ListenText.TextView?

  fileprivate func mark(_ view: ListenText.TextView?) {
    if let marked, marked !== view { marked.setSelectedRange(NSRange(location: 0, length: 0)) }
    marked = view
  }

  /// 正文去了刚改完的那段。它可能是自动补上来的，还没点过。
  func followEdit(to key: String) { shown = key }

  /// 没有选中，也就没有右栏的声音。
  func clear() {
    selected = nil
    shown = nil
    awaitsRelease = false
    stop()
  }
}

/// 一列里每段能做什么。选中、停播、改选的先后只写在 `ListenPick` 的扩展里。
@MainActor
struct ListenActions<Item: Identifiable> where Item.ID == String {
  /// 批量选段、内容过期时不接受点击和按键。
  let isEnabled: () -> Bool
  let lineKey: (Item) -> String?
  /// 正文去这一段，不出声。
  let look: (Item) -> Void
  /// 从头播这一段。
  let play: (Item) -> Void
  /// 停掉右栏开始的播放。没在播时什么都不做。
  let stop: () -> Void
  /// 播不了的原因。
  let blocked: (Item) -> String?
  /// 回车。
  let enter: (Item) -> Void
  /// 没选字时 ⌘C 复制的原话。
  let words: (Item) -> String
}

extension ListenPick {
  func choose<Item>(_ item: Item, _ actions: ListenActions<Item>, holds: Bool = false) {
    guard actions.isEnabled() else { return }
    if selected != item.id { actions.stop() }
    selected = item.id
    stop = actions.stop
    awaitsRelease = holds
    if !holds { look(item, actions) }
  }

  func toggle<Item>(_ item: Item, _ actions: ListenActions<Item>) {
    guard actions.isEnabled() else { return }
    if let reason = actions.blocked(item) { return AccessibilityAnnouncement.post(reason) }
    guard playing != item.id else { return actions.stop() }
    choose(item, actions)
    actions.play(item)
  }

  fileprivate func look<Item>(_ item: Item, _ actions: ListenActions<Item>) {
    shown = actions.lineKey(item)
    actions.look(item)
  }

  fileprivate func settle<Item>(in items: [Item], _ actions: ListenActions<Item>) {
    guard awaitsRelease else { return }
    awaitsRelease = false
    if let item = items.first(where: { $0.id == selected }) { look(item, actions) }
  }

  /// 选中的段离开了列表：落到原来排在它后面的第一段，没有才取前面的。正文不动。
  fileprivate func refill(from old: [String], in now: Set<String>) {
    guard let selected, let index = old.firstIndex(of: selected) else { return clear() }
    self.selected = old.suffix(from: index).first(where: now.contains) ?? old.prefix(index).last(where: now.contains)
  }
}

/// 整个列表占一次 Tab。滚动归外面。
struct ListenList<Item: Identifiable, Row: View>: View where Item.ID == String {
  let items: [Item]
  /// 搜索变了，滤掉的段不补位。
  var query = ""
  let pick: ListenPick
  let actions: ListenActions<Item>
  /// 加一就把焦点放到列表上。
  var focusRequest = 0
  var scrolls: ScrollViewProxy?
  /// 选中的段离开以后一段都不剩了。
  var onEmptied: (_ last: String) -> Void = { _ in }
  @ViewBuilder let row: (Item, _ isCursor: Bool, _ focus: @escaping () -> Void) -> Row
  @Environment(\.originalQuoteContext) private var context
  @FocusState private var isFocused: Bool

  private struct Content: Equatable {
    let ids: [String]
    let query: String
  }

  var body: some View {
    let first = items.first?.id
    LazyVStack(alignment: .leading, spacing: .zero) {
      ForEach(items) { item in
        ListenCell(id: item.id, isFirst: item.id == first, pick: pick) { row(item, $0, focus) }
      }
    }
    // .edit：没开系统的键盘导航时 Tab 也到得了。
    .focusable(!items.isEmpty, interactions: .edit)
    .focusEffectDisabled()
    .focused($isFocused)
    .onKeyPress(keys: [.upArrow, .downArrow, .space, .return], phases: .all) { press in
      guard press.modifiers.isSubset(of: [.numericPad, .function]) else { return .ignored }
      let key: Key = press.key == .upArrow ? .up : press.key == .downArrow ? .down : press.key == .space ? .play : .enter
      return handle(key, press.phase == .up ? .up : press.phase == .repeat ? .again : .down) ? .handled : .ignored
    }
    .onCopyCommand {
      guard let text = pick.marked?.marked ?? cursor.map(actions.words) else { return [] }
      return [NSItemProvider(object: text as NSString)]
    }
    .modifier(ListenFocus(isFocused: $isFocused) { focused in
      pick.showsFocus = focused && NSApp.currentEvent?.type == .keyDown
      if !focused { pick.settle(in: items, actions) }
    })
    // 正文跟着自己的播放走了，不在选中的那段上。
    .onReceive(follows) { _ in
      if context?.playback.singleLineKey == nil { pick.clear() }
    }
    .onChange(of: focusRequest) { _, _ in isFocused = true }
    .onChange(of: Content(ids: items.map(\.id), query: query)) { old, new in
      guard let selected = pick.selected else { return }
      let now = Set(new.ids)
      // 后台重读时列表会空一下，不算离开。
      guard !now.contains(selected), !now.isEmpty || actions.isEnabled() else { return }
      guard old.query == new.query else { return pick.clear() }
      actions.stop()
      pick.refill(from: old.ids, in: now)
      if let next = pick.selected { scrolls?.scrollTo(next) } else { onEmptied(selected) }
    }
  }

  private var follows: AnyPublisher<ContinuousClock.Instant?, Never> {
    context?.playback.$lastFollowRequest.dropFirst().eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
  }

  private var cursor: Item? {
    let id = pick.selected
    return items.first { $0.id == id } ?? items.first
  }

  private enum Key { case up, down, play, enter }
  private enum Phase { case down, again, up }

  /// 鼠标点过这一列，键盘就归它。
  private func focus() {
    isFocused = true
    pick.showsFocus = false
  }

  private func handle(_ key: Key, _ phase: Phase) -> Bool {
    guard actions.isEnabled(), let cursor else { return false }
    pick.showsFocus = true
    switch (key, phase) {
    case (.up, .up), (.down, .up): pick.settle(in: items, actions)
    case (.up, _), (.down, _):
      guard let index = items.firstIndex(where: { $0.id == cursor.id }) else { return false }
      let next = items[min(max(index + (key == .up ? -1 : 1), 0), items.count - 1)]
      guard next.id != pick.selected else { return true }
      pick.mark(nil)
      pick.choose(next, actions, holds: phase == .again)
      scrolls?.scrollTo(next.id)
    case (.play, .down): pick.toggle(cursor, actions)
    case (.enter, .down):
      scrolls?.scrollTo(cursor.id)
      if pick.selected != cursor.id { pick.choose(cursor, actions) }
      actions.enter(cursor)
    default: break
    }
    return true
  }
}

/// 焦点来去只在这里读，整列不跟着重算。
private struct ListenFocus: ViewModifier {
  let isFocused: FocusState<Bool>.Binding
  let onChange: (Bool) -> Void

  func body(content: Content) -> some View {
    content.onChange(of: isFocused.wrappedValue) { _, focused in onChange(focused) }
  }
}

/// 没有选中时，焦点框画在第一段。
private struct ListenCell<Row: View>: View {
  let id: String
  let isFirst: Bool
  let pick: ListenPick
  @ViewBuilder let row: (Bool) -> Row

  var body: some View {
    row(pick.showsFocus && (pick.light(id).isSelected || isFirst && pick.selected == nil))
  }
}

/// 一段：时间和播放键是同一个按钮，右端是名字，第二行起是原话。
struct ListenRow<Item: Identifiable, Leading: View, Trailing: View, Below: View>: View where Item.ID == String {
  struct Look {
    /// 验收用的标识，后面接这段的编号。
    let identifier: String
    let time: String
    /// 读屏念的一整句。
    let spoken: String
    let text: NSAttributedString
    var lineLimit = 0
    /// 回车在读屏里叫什么，不能做时没有。
    var enterTitle: String?
  }

  let item: Item
  let look: Look
  let pick: ListenPick
  let actions: ListenActions<Item>
  let isCursor: Bool
  let focus: () -> Void
  /// 右键菜单。弹出前这段已经选中，`copy` 接在最后。
  var menu: ((_ copy: @escaping (NSMenu) -> Void) -> NSMenu)?
  @ViewBuilder var leading: () -> Leading
  @ViewBuilder var trailing: (_ isSelected: Bool) -> Trailing
  @ViewBuilder var below: () -> Below
  @State private var isHovered = false
  @State private var isPlayHovered = false
  @State private var selection = ListenText.Selection()

  var body: some View {
    let isSelected = pick.light(item.id).isSelected
    let isPlaying = pick.light(item.id).isPlaying
    let reason = actions.blocked(item)
    VStack(alignment: .leading, spacing: .zero) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
        leading()
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.V1.Space.sm) {
              playButton(isPlaying: isPlaying, reason: reason)
              Spacer(minLength: .zero)
              trailing(isSelected)
            }
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
              playButton(isPlaying: isPlaying, reason: reason)
              trailing(isSelected).frame(maxWidth: .infinity, alignment: .trailing)
            }
          }
          ListenText(text: look.text, lineLimit: look.lineLimit, selection: selection) { marked in
            focus()
            pick.mark(marked)
            if marked == nil { pick.choose(item, actions) }
          }
          below()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(look.spoken)
        .accessibilityHint(reason ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { pick.choose(item, actions) }
        .accessibilityActions {
          if reason == nil { Button(isPlaying ? "停止" : "播放") { pick.toggle(item, actions) } }
          if let title = look.enterTitle {
            Button(title) {
              pick.choose(item, actions)
              actions.enter(item)
            }
          }
          Button("复制") { ListenText.copy(actions.words(item)) }
        }
      }
      .padding(Tokens.V1.Space.xs)
      .background(
        isSelected ? Tokens.V1.Color.accentSoft : isHovered && actions.isEnabled() ? Tokens.V1.Color.scrim : .clear,
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      )
      .overlay {
        if isCursor {
          RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
            .strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
        }
      }
    }
    // 点在空白处。垫在底下：罩着文字时，文字那块收走了松开，下一次点别的段会没反应。
    .background {
      Color.clear.contentShape(Rectangle()).onTapGesture {
        focus()
        pick.mark(nil)
        pick.choose(item, actions)
      }
    }
    .onHover { isHovered = $0 }
    .overlay {
      if let menu {
        RightClick(identifier: look.identifier + ".menu") {
          guard actions.isEnabled() else { return nil }
          pick.choose(item, actions)
          return menu { [selection] in $0.addAction("复制") { ListenText.copy(selection.text ?? actions.words(item)) } }
        }
      }
    }
    .runtimeAccessibilityIdentifier(
      look.identifier, probeLabel: [isSelected ? "selected" : nil, isCursor ? "focused" : nil].compactMap { $0 }.joined(separator: " "))
  }

  @ViewBuilder
  private func playButton(isPlaying: Bool, reason: String?) -> some View {
    let clock = Text(look.time).font(Tokens.V1.Text.timecode.font).fixedSize()
    if let reason {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        clock
        Image(systemName: "speaker.slash")
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .help(reason)
      .runtimeAccessibilityIdentifier(look.identifier + ".blocked", probeLabel: reason)
    } else {
      Button {
        focus()
        pick.toggle(item, actions)
      } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          clock
          Image(systemName: !isPlaying ? "play.fill" : isPlayHovered ? "stop.fill" : "waveform")
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(V1PlainButtonStyle())
      .focusable(false)
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.accent)
      .onHover { isPlayHovered = $0 }
      .help(isPlaying ? "停止" : "只听这段")
      .runtimeAccessibilityIdentifier(look.identifier + ".play", probeLabel: isPlaying ? "playing" : nil)
    }
  }
}

/// 能拖选的一段原话。SwiftUI 的可选文字会吃掉单击；系统文本视图跟完这次拖动才返回，没选到字就是单击。
struct ListenText: NSViewRepresentable {
  @MainActor
  final class Selection {
    fileprivate weak var view: TextView?
    var text: String? { view?.marked }
  }

  let text: NSAttributedString
  let lineLimit: Int
  let selection: Selection
  /// 单击给空，拖选到字给这段文字自己。
  let onMouse: (TextView?) -> Void

  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  func makeNSView(context: Context) -> TextView {
    let storage = NSTextStorage()
    let view = TextView(frame: .zero, textContainer: Self.container(in: storage))
    view.words = storage
    view.isEditable = false
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.isVerticallyResizable = false
    view.setAccessibilityElement(false)
    return view
  }

  /// 用旧的排版：几行字量高快，也量得准。
  private static func container(in storage: NSTextStorage) -> NSTextContainer {
    let manager = Layout()
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = true
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    return container
  }

  /// 文字没有焦点，选中的底色仍按有焦点的画。
  private final class Layout: NSLayoutManager {
    override func fillBackgroundRectArray(
      _ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor
    ) {
      if color == .unemphasizedSelectedTextBackgroundColor { NSColor.selectedTextBackgroundColor.setFill() }
      super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
    }
  }

  func updateNSView(_ view: TextView, context: Context) {
    // 和上次给的比。排版会给中文换字体，和它现在存的比永远不同，每次重设会丢掉拖选。
    if view.shown != text {
      view.shown = text
      view.heights = [:]
      view.textStorage?.setAttributedString(text)
    }
    // 设成一样的值也会让它重排。
    if view.textContainer?.maximumNumberOfLines != lineLimit {
      view.heights = [:]
      view.textContainer?.maximumNumberOfLines = lineLimit
      view.textContainer?.lineBreakMode = lineLimit > 0 ? .byTruncatingTail : .byWordWrapping
    }
    view.onMouse = onMouse
    selection.view = view
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, width.isFinite, let manager = view.layoutManager,
      let container = view.textContainer
    else { return nil }
    if let height = view.heights[width] { return CGSize(width: width, height: height) }
    if container.size.width != width { container.size.width = width }
    manager.ensureLayout(for: container)
    let height = manager.usedRect(for: container).height.rounded(.up)
    view.heights[width] = height
    return CGSize(width: width, height: height)
  }

  final class TextView: NSTextView {
    /// 自己搭的排版没有人留着文字，要由这里留。
    fileprivate var words: NSTextStorage?
    fileprivate var shown: NSAttributedString?
    /// 量过的高度，按宽度记。每次重画都会来问。
    fileprivate var heights: [CGFloat: CGFloat] = [:]
    fileprivate var onMouse: (TextView?) -> Void = { _ in }

    fileprivate var marked: String? {
      selectedRange().length > 0 ? (string as NSString).substring(with: selectedRange()) : nil
    }

    /// 焦点一直在列表上，拖选和复制照样能用。让文字拿焦点的话，每点一段焦点要来回两次，整列跟着重画。
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      onMouse(selectedRange().length == 0 ? nil : self)
    }
  }
}

/// 只接右键（和按住 Control 点），别的照样落到底下。
private struct RightClick: NSViewRepresentable {
  let identifier: String
  let menu: () -> NSMenu?

  func makeNSView(context: Context) -> Catcher { Catcher() }

  func updateNSView(_ view: Catcher, context: Context) {
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
    view.setAccessibilityElement(false)
    view.make = menu
  }

  final class Catcher: NSView {
    fileprivate var make: () -> NSMenu? = { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent,
        event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
      else { return nil }
      return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? { make() }
  }
}

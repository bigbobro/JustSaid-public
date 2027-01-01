import JustSaidCore
import SwiftUI

/// 「这场会」一个主句和其证据的范围。只有打开原话时才取尺寸，滚动不触发重排。
@MainActor private final class RecapQuoteRegion {
  var size: CGSize = .zero
}

private enum RecapQuoteRegionKey: EnvironmentKey {
  static let defaultValue: RecapQuoteRegion? = nil
}

private extension EnvironmentValues {
  var recapQuoteRegion: RecapQuoteRegion? {
    get { self[RecapQuoteRegionKey.self] }
    set { self[RecapQuoteRegionKey.self] = newValue }
  }
}

struct RecapQuoteArea: ViewModifier {
  @State private var region = RecapQuoteRegion()

  func body(content: Content) -> some View {
    content
      .environment(\.recapQuoteRegion, region)
      .coordinateSpace(name: ObjectIdentifier(region))
      .onGeometryChange(for: CGSize.self) { $0.size } action: { region.size = $0 }
  }
}

/// 「原话」入口（meeting-recap 票 03）。没有锚点就不出现；锚点定位不了只说明待核，不给跳转和回听。
/// 需要详情页挂过 `.originalQuotePlayback(model:item:)`，否则不出现，免得画出点了没反应的入口。
struct OriginalQuoteButton: View {
  let sources: [OriginalQuoteSource]
  /// 阅读投影明确撤回的条目（`MeetingRecap.withdrawn`）。只有它才写「撤回」，修订痕不算。
  let isWithdrawn: Bool
  /// 按钮上的字，nil 写「原话」。会中记录的句末写这一句的时码。
  var title: String? = nil

  @Environment(\.originalQuoteContext) private var context
  /// 「这场会」行宽右侧边距里的入口由宿主行传入：悬停才显示（票 08）；nil 为原样的独立按钮。
  @Environment(\.originalQuoteInlineReveal) private var inlineReveal
  @Environment(\.originalQuoteOpenRequest) private var openRequest
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.textScale) private var textScale
  @Environment(\.recapQuoteRegion) private var region
  @State private var inRow = CGRect.zero
  @State private var isPresented = false
  @State private var placement = OriginalQuotePlacement()
  @State private var anchor = WindowRoomReader.Anchor()
  @FocusState private var isFocused: Bool

  init(sources: [OriginalQuoteSource], isWithdrawn: Bool = false) {
    self.sources = sources
    self.isWithdrawn = isWithdrawn
  }

  /// 阅读投影里的一条：出处取全，撤回只认 `recap.withdrawn`。
  init(item: MeetingRecap.Item, in recap: MeetingRecap) {
    self.init(
      sources: OriginalQuote.sources(for: item, in: recap),
      isWithdrawn: recap.withdrawn.contains(item))
  }

  init(anchor: TranscriptAnchor?, isWithdrawn: Bool = false, title: String? = nil) {
    self.init(
      sources: anchor.map { [OriginalQuoteSource(role: .statement, anchor: $0)] } ?? [],
      isWithdrawn: isWithdrawn)
    self.title = title
  }

  /// 内嵌时平时透明（仍可点、可获焦），悬停、获焦或弹层开着时显出。
  private var foreground: Color {
    guard let inlineReveal else { return Tokens.V1.Color.accent }
    return inlineReveal || isFocused || isPresented ? Tokens.V1.Color.accent : .clear
  }

  var body: some View {
    if !sources.isEmpty, let context {
      Button {
        open(context)
      } label: {
        // 内嵌时字透明也要能点：点按范围按整块矩形算，不按字形。
        Text(title ?? "原话").foregroundStyle(foreground).contentShape(Rectangle())
      }
        .buttonStyle(.textAction)
        .font(
          title != nil ? Tokens.V1.Text.timecode.font
            : inlineReveal == nil ? Tokens.V1.Text.strong.font
              : Tokens.V1.Text.meta.font(at: textScale.size(Tokens.V1.Text.meta.size)).weight(.semibold))
        .accessibilityLabel(title.map { "原话 \($0)" } ?? "原话")
        .recapReadingAction($isFocused, inReadingRow: region != nil) { open(context) }
        .accessibilityHint("看这条在完整转写里的原话，可以回听")
        .runtimeAccessibilityIdentifier("original-quote.button")
        .background { WindowRoomReader(anchor: anchor).allowsHitTesting(false) }
        .onGeometryChange(for: CGRect.self) { [region] proxy in
          guard let region else { return .zero }
          return proxy.frame(in: .named(ObjectIdentifier(region)))
        } action: { inRow = $0 }
        .onChange(of: openRequest) { _, request in
          if request != nil { open(context) }
        }
        .popover(
          isPresented: $isPresented, attachmentAnchor: placement.attachment, arrowEdge: placement.edge
        ) {
          OriginalQuotePopover(
            sources: sources, isWithdrawn: isWithdrawn, context: context,
            playback: context.playback, dismiss: { isPresented = false }, placement: placement)
        }
    }
  }

  private func open(_ context: OriginalQuoteContext) {
    let row = region?.size ?? .zero
    let width = row.width > 0 ? min(Tokens.V1.Size.sideWidth, max(
      Tokens.V1.Size.meetingRecapTextMinWidth, row.width - 2 * Tokens.V1.Space.md)) : Tokens.V1.Size.sideWidth
    let content = OriginalQuoteContent(
      sources: sources, spots: OriginalQuotePopover.spots(sources, in: context), isWithdrawn: isWithdrawn,
      context: context, playback: context.playback, dismiss: {}, width: width
    )
    .environment(\.meetingClockUsesHours, usesHours)
    .environment(\.textScale, textScale)
    placement = OriginalQuotePlacement(
      contentHeight: NSHostingView(rootView: content).fittingSize.height, room: anchor.room,
      width: width, row: row, button: inRow)
    isPresented = true
  }
}

private struct OriginalQuoteOpenRequestKey: EnvironmentKey {
  static let defaultValue: Int? = nil
}

extension EnvironmentValues {
  /// 宿主行替这一颗打开弹窗（行动行上按 Return）：换一个数就打开一次。nil 时只听点击。
  var originalQuoteOpenRequest: Int? {
    get { self[OriginalQuoteOpenRequestKey.self] }
    set { self[OriginalQuoteOpenRequestKey.self] = newValue }
  }
}

/// 弹窗开在哪一侧、最高多高：先开在「原话」下方，放不下翻到上方，两边都放不下就开在宽敞的一侧，
/// 内容在弹窗里滚动。系统只按屏幕躲边，不管窗口，所以自己量。
struct OriginalQuotePlacement: Equatable {
  var edge: Edge = .bottom
  var contentHeight: CGFloat = 0
  var maxHeight: CGFloat = .infinity
  var width = Tokens.V1.Size.sideWidth
  private var target: CGRect?

  var attachment: PopoverAttachmentAnchor {
    if let target { return .rect(.rect(target)) }
    return .rect(.bounds)
  }

  init() {}

  init(
    contentHeight: CGFloat, room: (above: CGFloat, below: CGFloat)?,
    width: CGFloat = Tokens.V1.Size.sideWidth, row: CGSize = .zero, button: CGRect = .zero
  ) {
    self.contentHeight = contentHeight
    self.width = width
    guard var room else { return }
    // 用主句上下缘排除本行。箭头仍指着本行，横向让出弹窗半宽，避开行动栏。
    if row.width >= width, row.height >= button.height, !button.isEmpty {
      let above = room.above - button.minY
      let below = room.below - (row.height - button.maxY)
      if max(above, below) > Tokens.V1.Space.xl + Tokens.V1.Size.control {
        let inset = min(row.width / 2, width / 2 + Tokens.V1.Space.md)
        let center = min(row.width - inset, max(inset, button.midX))
        target = CGRect(
          x: center - button.midX, y: -button.minY, width: button.width, height: row.height)
        room = (above, below)
      }
    }
    // 系统外壳连箭头上下各占 13，少留一点就会被系统翻到另一侧。
    let above = room.above - Tokens.V1.Space.xl
    let below = room.below - Tokens.V1.Space.xl
    edge = below >= contentHeight || below >= above ? .bottom : .top
    maxHeight = max(Tokens.V1.Size.control, edge == .bottom ? below : above)
  }
}

/// 按钮上方、下方在窗口里各有多高，点开弹窗时才读。
private struct WindowRoomReader: NSViewRepresentable {
  final class Anchor {
    weak var view: NSView?

    @MainActor var room: (above: CGFloat, below: CGFloat)? {
      guard let view, let window = view.window else { return nil }
      let button = window.convertToScreen(view.convert(view.bounds, to: nil))
      // 窗口伸到程序坞下面或屏幕外的那截也放不了：系统会按屏幕把弹窗翻到另一侧。
      var visible = window.convertToScreen(window.contentLayoutRect)
      if let screen = window.screen?.visibleFrame, screen.intersects(visible) { visible = visible.intersection(screen) }
      return (visible.maxY - button.maxY, button.minY - visible.minY)
    }
  }

  let anchor: Anchor

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    anchor.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// 接住全应用的 Esc，直到移除。同时只留一个：`onAppear` 可能连着来两次，丢下的那个会一直吞 Esc。
@MainActor final class EscapeKeyMonitor {
  private var token: Any?

  func install(_ action: @escaping () -> Void) {
    remove()
    token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 53 else { return event }
      action()
      return nil
    }
  }

  func remove() {
    token.map(NSEvent.removeMonitor)
    token = nil
  }
}

struct OriginalQuotePopover: View {
  let sources: [OriginalQuoteSource]
  let isWithdrawn: Bool
  let context: OriginalQuoteContext
  let playback: OriginalQuotePlayback
  let dismiss: () -> Void
  private let maxHeight: CGFloat
  /// 打开那一刻定位一次，之后不跟着转写变。
  private let width: CGFloat
  @State private var spots: [OriginalQuoteSpot]
  @State private var contentHeight: CGFloat
  @State private var escapeMonitor = EscapeKeyMonitor()

  init(
    sources: [OriginalQuoteSource], isWithdrawn: Bool, context: OriginalQuoteContext,
    playback: OriginalQuotePlayback, dismiss: @escaping () -> Void,
    placement: OriginalQuotePlacement = OriginalQuotePlacement()
  ) {
    self.sources = sources
    self.isWithdrawn = isWithdrawn
    self.context = context
    self.playback = playback
    self.dismiss = dismiss
    maxHeight = placement.maxHeight
    width = placement.width
    _spots = State(initialValue: Self.spots(sources, in: context))
    _contentHeight = State(initialValue: placement.contentHeight)
  }

  static func spots(_ sources: [OriginalQuoteSource], in context: OriginalQuoteContext) -> [OriginalQuoteSpot] {
    let timeline = context.timeline()
    return sources.map { timeline.locate($0.anchor) }
  }

  var body: some View {
    ScrollView {
      OriginalQuoteContent(
        sources: sources, spots: spots, isWithdrawn: isWithdrawn, context: context, playback: playback,
        dismiss: dismiss, width: width
      )
      // 按量到的内容高收放；回听失败多出一行说明时跟着变高。
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    // 截在一段的末尾时看不出下面还有，出现时闪一下滚动条。
    .scrollIndicatorsFlash(onAppear: contentHeight > maxHeight)
    .frame(width: width, height: min(contentHeight, maxHeight))
    // 弹层四周有外壳的留边，滚动内容不画进去。
    .clipped()
    .runtimeAccessibilityIdentifier("original-quote.popover")
    // 弹窗里没有输入框，键盘可能还在主窗：Esc 先关弹窗，不能落到表单的「取消」上。
    .onAppear { escapeMonitor.install(dismiss) }
    .onDisappear { escapeMonitor.remove() }
  }

  static func title(_ role: OriginalQuoteSource.Role, isWithdrawn: Bool) -> String {
    switch role {
    case .statement: isWithdrawn ? "撤回前的原话" : "原话"
    case .proposal(let speaker): "\(speaker) 的提议"
    case .position(let speaker): "\(speaker) 的说法"
    case .resolution: "收口处"
    case .update(let text): "更新：\(text)"
    case .revision: "改动处"
    }
  }
}

/// 弹窗里的内容，不带滚动：打开前先拿它量高。
private struct OriginalQuoteContent: View {
  let sources: [OriginalQuoteSource]
  let spots: [OriginalQuoteSpot]
  let isWithdrawn: Bool
  let context: OriginalQuoteContext
  @ObservedObject var playback: OriginalQuotePlayback
  let dismiss: () -> Void
  let width: CGFloat
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      ForEach(Array(zip(sources.indices, spots)), id: \.0) { index, spot in
        if index > 0 { Divider() }
        section(sources[index], spot)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(Tokens.V1.Space.md)
    .frame(width: width, alignment: .leading)
  }

  private func timeLabel(_ raw: String) -> String {
    // 两段式旧标签保留原文，不把累计分钟改写成小时。
    guard raw.split(separator: ":", omittingEmptySubsequences: false).count == 3 else { return raw }
    return MeetingClock.label(timecode: raw, usesHours: usesHours)
  }

  @ViewBuilder
  private func section(_ source: OriginalQuoteSource, _ spot: OriginalQuoteSpot) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
        Text(OriginalQuotePopover.title(source.role, isWithdrawn: isWithdrawn))
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        Text(timeLabel(source.anchor.timecode))
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      if case .revision(let originalText) = source.role {
        Text("原写法：\(originalText)")
          .font(.system(size: Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.content)
      }
      switch spot {
      case .unlocatable:
        Text("这个时间不在录音范围内，没法定位，待核")
          .font(.system(size: Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.warn)
          .runtimeAccessibilityIdentifier("original-quote.unlocatable")
      case .located(let location):
        located(location)
      }
    }
  }

  @ViewBuilder
  private func located(_ location: OriginalQuoteLocation) -> some View {
    if location.isExcluded {
      Text("这段已排除，不显示原话")
        .font(.system(size: Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.ink3)
    } else {
      ForEach(location.excerpt, id: \.overrideKey) { line in
        OriginalQuoteLine(
          line: line, timeLabel: timeLabel(line.timestamp), isHit: line.overrideKey == location.lineKey)
      }
    }
    let key = OriginalQuotePlaybackKey(
      meeting: context.paths.directory.standardizedFileURL.path, seconds: location.seconds)
    if case .failed(key, let message) = playback.state {
      Text(message)
        .font(.system(size: Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
    HStack(spacing: Tokens.V1.Space.md) {
      if !location.isExcluded {
        if !location.canListen {
          Text("这句没法单独回听，只能看转写")
            .font(.system(size: Tokens.V1.Text.body.size))
            .foregroundStyle(Tokens.V1.Color.ink3)
        } else if !OriginalQuotePlayback.hasRecording(context.paths) {
          Text("没有录音，只能看转写")
            .font(.system(size: Tokens.V1.Text.body.size))
            .foregroundStyle(Tokens.V1.Color.ink3)
        } else if playback.state == .playing(key) || playback.state == .loading(key) {
          Button("停止") { playback.stop() }
            .runtimeAccessibilityIdentifier("original-quote.listen-stop")
        } else {
          Button("回听") {
            playback.play(location, meeting: context.paths, importedFormat: context.importedFormat, timeline: context.timeline())
          }
          .runtimeAccessibilityIdentifier("original-quote.listen")
        }
      }
      Button("在完整转写中打开") {
        dismiss()
        context.open(location)
      }
      .runtimeAccessibilityIdentifier("original-quote.open-transcript")
    }
    .buttonStyle(.textAction)
    .font(Tokens.V1.Text.strong.font)
    .foregroundStyle(Tokens.V1.Color.accent)
  }
}

private struct OriginalQuoteLine: View {
  let line: TranscriptSpeechLine
  let timeLabel: String
  let isHit: Bool
  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(line.speakerTitle)
          .font(.system(size: Tokens.V1.Text.meta.size, weight: .bold))
          .foregroundStyle(line.isMe ? Tokens.V1.Color.me : Tokens.V1.Color.ink2)
        Text(timeLabel)
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      Text(line.text)
        .font(.system(size: textScale.size(Tokens.V1.Text.body.size), weight: isHit ? .semibold : .regular))
        .foregroundStyle(isHit ? Tokens.V1.Color.ink : Tokens.V1.Color.content)
    }
    .accessibilityElement(children: .combine)
  }
}

import JustSaidCore
import SwiftUI

/// 「原话」入口（meeting-recap 票 03）。没有锚点就不出现；锚点定位不了只说明待核，不给跳转和回听。
/// 需要详情页挂过 `.originalQuotePlayback(model:item:)`，否则不出现，免得画出点了没反应的入口。
struct OriginalQuoteButton: View {
  let sources: [OriginalQuoteSource]
  /// 阅读投影明确撤回的条目（`MeetingRecap.withdrawn`）。只有它才写「撤回」，修订痕不算。
  let isWithdrawn: Bool

  @Environment(\.originalQuoteContext) private var context
  /// 「这场会」行宽右侧边距里的入口由宿主行传入：悬停才显示（票 08）；nil 为原样的独立按钮。
  @Environment(\.originalQuoteInlineReveal) private var inlineReveal
  @State private var isPresented = false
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

  init(anchor: TranscriptAnchor?, isWithdrawn: Bool = false) {
    self.init(
      sources: anchor.map { [OriginalQuoteSource(role: .statement, anchor: $0)] } ?? [],
      isWithdrawn: isWithdrawn)
  }

  /// 内嵌时平时透明（仍可点、可获焦），悬停、获焦或弹层开着时显出。
  private var foreground: Color {
    guard let inlineReveal else { return Tokens.Color.acDeep }
    return inlineReveal || isFocused || isPresented ? Tokens.V1.Color.accent : .clear
  }

  var body: some View {
    if !sources.isEmpty, let context {
      Button {
        isPresented = true
      } label: {
        // 内嵌时字透明也要能点：点按范围按整块矩形算，不按字形。
        Text("原话").foregroundStyle(foreground).contentShape(Rectangle())
      }
        .buttonStyle(.textAction)
        .font(inlineReveal == nil ? .system(size: Tokens.FontSize.ui, weight: .semibold) : RecapReading.quoteFont)
        .focused($isFocused)
        .accessibilityHint("看这条在完整转写里的原话，可以回听")
        .runtimeAccessibilityIdentifier("original-quote.button")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
          OriginalQuotePopover(
            sources: sources, isWithdrawn: isWithdrawn, context: context,
            playback: context.playback, dismiss: { isPresented = false })
        }
    }
  }
}

struct OriginalQuotePopover: View {
  let sources: [OriginalQuoteSource]
  let isWithdrawn: Bool
  let context: OriginalQuoteContext
  @ObservedObject var playback: OriginalQuotePlayback
  let dismiss: () -> Void

  @State private var spots: [OriginalQuoteSpot] = []

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.smd) {
      ForEach(Array(zip(sources.indices, spots)), id: \.0) { index, spot in
        if index > 0 { Divider() }
        section(sources[index], spot)
      }
    }
    .padding(Tokens.Spacing.smd)
    .frame(width: Tokens.Layout.sourcePopoverWidth)
    .runtimeAccessibilityIdentifier("original-quote.popover")
    .onAppear {
      let timeline = context.timeline()
      spots = sources.map { timeline.locate($0.anchor) }
    }
  }

  @ViewBuilder
  private func section(_ source: OriginalQuoteSource, _ spot: OriginalQuoteSpot) -> some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.xsm) {
      HStack(spacing: Tokens.Spacing.xs) {
        Text(Self.title(source.role, isWithdrawn: isWithdrawn))
          .font(.system(size: Tokens.FontSize.ui, weight: .semibold))
          .foregroundStyle(Tokens.Color.ink)
        Text(MeetingClock.label(source.anchor))
          .font(.system(size: Tokens.FontSize.badge, design: .monospaced))
          .foregroundStyle(Tokens.Color.ink3)
      }
      if case .revision(let originalText) = source.role {
        Text("原写法：\(originalText)")
          .font(.system(size: Tokens.FontSize.bodyMinimum))
          .foregroundStyle(Tokens.Color.inkBody)
      }
      switch spot {
      case .unlocatable:
        Text("这个时间不在录音范围内，没法定位，待核")
          .font(.system(size: Tokens.FontSize.bodyMinimum))
          .foregroundStyle(Tokens.Color.warn)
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
        .font(.system(size: Tokens.FontSize.bodyMinimum))
        .foregroundStyle(Tokens.Color.ink3)
    } else {
      ForEach(location.excerpt, id: \.overrideKey) { line in
        OriginalQuoteLine(line: line, isHit: line.overrideKey == location.lineKey)
      }
    }
    let key = OriginalQuotePlaybackKey(
      meeting: context.paths.directory.standardizedFileURL.path, seconds: location.seconds)
    if case .failed(key, let message) = playback.state {
      Text(message)
        .font(.system(size: Tokens.FontSize.bodyMinimum))
        .foregroundStyle(Tokens.Color.ink3)
    }
    HStack(spacing: Tokens.Spacing.md) {
      if !location.isExcluded {
        if !location.canListen {
          Text("这句没法单独回听，只能看转写")
            .font(.system(size: Tokens.FontSize.bodyMinimum))
            .foregroundStyle(Tokens.Color.ink3)
        } else if !OriginalQuotePlayback.hasRecording(context.paths) {
          Text("没有录音，只能看转写")
            .font(.system(size: Tokens.FontSize.bodyMinimum))
            .foregroundStyle(Tokens.Color.ink3)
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
    .font(.system(size: Tokens.FontSize.ui, weight: .semibold))
    .foregroundStyle(Tokens.Color.acDeep)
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

private struct OriginalQuoteLine: View {
  let line: TranscriptSpeechLine
  let isHit: Bool
  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.hairline) {
      HStack(spacing: Tokens.Spacing.xs) {
        Text(line.speaker)
          .font(.system(size: Tokens.FontSize.secondary, weight: .bold))
          .foregroundStyle(line.isMe ? Tokens.Color.me : Tokens.Color.others)
        Text(line.timestamp)
          .font(.system(size: Tokens.FontSize.badge, design: .monospaced))
          .foregroundStyle(Tokens.Color.ink3)
      }
      Text(line.text)
        .font(.system(size: textScale.size(Tokens.FontSize.bodyMinimum), weight: isHit ? .semibold : .regular))
        .foregroundStyle(isHit ? Tokens.Color.ink : Tokens.Color.inkBody)
    }
    .accessibilityElement(children: .combine)
  }
}

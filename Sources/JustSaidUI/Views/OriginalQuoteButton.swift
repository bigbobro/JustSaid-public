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
    guard let inlineReveal else { return Tokens.V1.Color.accent }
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
        .font(inlineReveal == nil ? Tokens.V1.Text.strong.font : RecapReading.quoteFont)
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

  @Environment(\.meetingClockUsesHours) private var usesHours
  @State private var spots: [OriginalQuoteSpot] = []

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      ForEach(Array(zip(sources.indices, spots)), id: \.0) { index, spot in
        if index > 0 { Divider() }
        section(sources[index], spot)
      }
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.sideWidth)
    .runtimeAccessibilityIdentifier("original-quote.popover")
    .onAppear {
      let timeline = context.timeline()
      spots = sources.map { timeline.locate($0.anchor) }
    }
  }

  private func timeLabel(_ raw: String) -> String {
    // 两段式旧标签保留原文，不把累计分钟改写成小时。
    guard raw.split(separator: ":", omittingEmptySubsequences: false).count == 3 else { return raw }
    return MeetingClock.label(timecode: raw, usesHours: usesHours)
  }

  @ViewBuilder
  private func section(_ source: OriginalQuoteSource, _ spot: OriginalQuoteSpot) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(Self.title(source.role, isWithdrawn: isWithdrawn))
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
  let timeLabel: String
  let isHit: Bool
  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(line.speaker)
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

import JustSaidCore
import SwiftUI

/// 按实际引用的本地原话核对，旧判断也用当时的片段。跳转另走宿主自己的转写入口。
private struct FocusSources: View {
  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours
  let entry: FocusEntry
  let count: Bool
  let onJump: (TimeInterval) -> Void
  @State private var presented = false

  var body: some View {
    Button {
      presented = true
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(count ? "\(entry.quotes.count) 处原话" : MeetingClock.label(seconds: entry.time, usesHours: usesHours))
          .font(count ? Tokens.V1.Text.meta.font : Tokens.V1.Text.timecode.font)
        Image(systemName: "arrow.up.right").font(Tokens.V1.Text.micro.font)
      }
      .foregroundStyle(Tokens.V1.Color.accent)
      .fixedSize()
    }
    .buttonStyle(.plain)
    .help("查看原话")
    .runtimeAccessibilityIdentifier("focus.sources.\(entry.id)")
    .popover(isPresented: $presented) {
      ViewThatFits(in: .vertical) {
        quotations.fixedSize(horizontal: false, vertical: true)
        ScrollView { quotations }
      }
      .frame(maxHeight: Tokens.V1.Size.meetingPlaybackListMaxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: Tokens.V1.Size.sideWidth)
      .runtimeAccessibilityIdentifier("focus.quotes")
    }
  }

  private var quotations: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      ForEach(entry.quotes, id: \.self) { quote in
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Button {
            presented = false
            onJump(quote.time)
          } label: {
            Label(MeetingClock.label(seconds: quote.time, usesHours: usesHours), systemImage: "arrow.up.right")
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.accent)
          }
          .buttonStyle(.plain)
          .help("跳到转写")
          .runtimeAccessibilityIdentifier("focus.quote.\(entry.id).\(quote.time)")
          Text(quote.text)
            .readingText(size: textScale.size(Tokens.V1.Text.body.size))
            .textSelection(.enabled)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Tokens.V1.Space.md)
  }
}

struct MeetingFocusReader: View {
  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours
  let item: MeetingFocus
  let archived: Bool
  let onJump: (TimeInterval) -> Void
  @Binding var held: UUID?
  var awaitingJudgment = false
  @State private var section = Section.fields
  @State private var openSourceID: UUID?
  private enum Section: String { case fields, history, events }

  private var judgment: FocusEntry? {
    item.revisions.first { $0.id == held } ?? item.revisions.last
  }

  private var cutoff: TimeInterval { held == nil ? .infinity : judgment?.time ?? .infinity }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      if archived {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Text(item.title)
            .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
          if let time = item.pausedAt {
            Text("已暂停于 " + MeetingClock.label(seconds: time, usesHours: usesHours))
              .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
          }
        }
      }
      if item.intent != item.title {
        Text(item.intent).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
      }
      if let blocks = item.blocks {
        // 按块组织的视角：块的种类、顺序和分组来自内容，会中和会后共用。
        if blocks.isEmpty, !awaitingJudgment {
          Text("还没有相关发言").font(Tokens.V1.Text.strong.font)
            .runtimeAccessibilityIdentifier("focus.none")
        }
        SummaryBlocksView(
          blocks: blocks, fontSize: textScale.size(Tokens.V1.Text.body.size),
          openSourceID: $openSourceID, onJumpToTranscript: onJump,
          note: { SavedNote(focus: item, block: $0) })
      } else {
        legacy
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(Tokens.V1.Color.ink)
    .font(Tokens.V1.Text.body.font)
    .fixedSize(horizontal: false, vertical: true)
    .runtimeAccessibilityIdentifier("focus.reader")
  }

  /// 旧版本留下的视角：判断加条件、判断变化和相关记录。
  @ViewBuilder private var legacy: some View {
    if let judgment {
      synthesis(judgment)
    } else if !awaitingJudgment || !item.events.isEmpty {
      Text(item.events.isEmpty ? "还没有相关发言" : "暂时还不能下结论")
        .font(Tokens.V1.Text.strong.font)
        .runtimeAccessibilityIdentifier(item.events.isEmpty ? "focus.none" : "focus.undecided")
    }
    if archived {
      archive
    } else {
      live
    }
  }

  private func synthesis(_ entry: FocusEntry) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(held == nil ? "AI 判断" : "当时的判断")
          .font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.accent)
        Text(MeetingClock.label(seconds: entry.time, usesHours: usesHours))
          .font(Tokens.V1.Text.timecode.font).foregroundStyle(Tokens.V1.Color.ink3)
        Spacer(minLength: 0)
        FocusSources(entry: entry, count: true, onJump: onJump)
      }
      Text(entry.label)
        .readingText(Tokens.V1.Text.heading, size: textScale.size(Tokens.V1.Text.heading.size))
        .textSelection(.enabled)
      Text(entry.text).readingText(size: textScale.size(Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.content).textSelection(.enabled)
    }
  }

  @ViewBuilder private var live: some View {
    let fields = item.fields(at: cutoff)
    let events = item.events.filter { $0.time <= cutoff }
    let page = section == .fields && fields.isEmpty ? Section.events : section
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Tokens.V1.Space.sm) {
        if !fields.isEmpty { tab(item.group, .fields, page) }
        if item.revisions.count > 1 { tab("判断变化", .history, page) }
        if !events.isEmpty { tab("相关记录 \(events.count)", .events, page) }
      }
    }
    switch page {
    case .fields: conditions(fields)
    case .history: history
    case .events: records(events)
    }
  }

  private func tab(_ title: String, _ value: Section, _ current: Section) -> some View {
    let selected = value == current
    return Button {
      section = value
    } label: {
      // 与分段控件一样预留加粗字宽，切换时相邻页签不移位。
      Text(title)
        .font(Tokens.V1.Text.strong.font)
        .hidden()
        .accessibilityHidden(true)
        .overlay {
          Text(title)
            .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
            .foregroundStyle(selected ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
        }
        .padding(.vertical, Tokens.V1.Space.xs)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay(alignment: .bottom) {
      if selected {
        Rectangle().fill(Tokens.V1.Color.accent).frame(height: Tokens.V1.Size.focusWidth)
      }
    }
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier("focus.section.\(value.rawValue)")
  }

  @ViewBuilder private var archive: some View {
    if !item.details.isEmpty {
      Text(item.group).font(Tokens.V1.Text.strong.font)
      conditions(item.fields(at: .infinity))
    }
    if item.revisions.count > 1 {
      DisclosureGroup("判断变化 \(item.revisions.count)") { history }
    }
    if !item.events.isEmpty {
      DisclosureGroup("会议依据 \(item.events.count)") { records(item.events) }
    }
  }

  private func conditions(_ fields: [FocusEntry]) -> some View {
    ViewThatFits(in: .horizontal) {
      conditionRows(fields, stacked: false)
      conditionRows(fields, stacked: true)
    }
  }

  /// 同一组使用同一套列宽。放不下时整组换行，时码仍在右侧。
  private func conditionRows(_ fields: [FocusEntry], stacked: Bool) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      ForEach(fields) { field in
        let label = Text(field.label).font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        let value = Text(field.text).readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .textSelection(.enabled)
        let source = FocusSources(entry: field, count: false, onJump: onJump)
        if stacked {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
              label
              Spacer(minLength: 0)
              source
            }
            value.fixedSize(horizontal: false, vertical: true)
          }
        } else {
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
            label.fixedSize()
              .frame(minWidth: Tokens.V1.Size.todoPropertyLabelWidth, alignment: .leading)
            value.fixedSize()
            Spacer(minLength: 0)
            source
          }
        }
        rule
      }
    }
  }

  private var history: some View {
    let boundary = item.revisions.last { $0.time <= item.startedAt }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      ForEach(item.revisions.reversed()) { version in
        if boundary?.id == version.id {
          Text("\(MeetingClock.label(seconds: item.startedAt, usesHours: usesHours)) 添加视角 · 此前的讨论")
            .font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        if archived {
          synthesis(version)
        } else {
          Button {
            held = version.id == item.revisions.last?.id ? nil : version.id
          } label: {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
              Text(MeetingClock.label(seconds: version.time, usesHours: usesHours)).font(Tokens.V1.Text.timecode.font)
              Text(version.label)
                .readingText(Tokens.V1.Text.label, size: textScale.size(Tokens.V1.Text.label.size))
                .frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: "chevron.right").font(Tokens.V1.Text.micro.font)
            }
            .foregroundStyle(judgment?.id == version.id ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .runtimeAccessibilityIdentifier("focus.revision.\(version.id)")
        }
        rule
      }
    }
  }

  private func records(_ entries: [FocusEntry]) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      ForEach(entries.reversed()) { entry in
        HStack(alignment: .firstTextBaseline) {
          Text(entry.label)
            .readingText(Tokens.V1.Text.strong, size: textScale.size(Tokens.V1.Text.strong.size))
          Spacer(minLength: 0)
          FocusSources(entry: entry, count: false, onJump: onJump)
        }
        Text(entry.text).readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.content).textSelection(.enabled)
        rule
      }
    }
  }

  private var rule: some View {
    Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
  }
}

import JustSaidCore
import SwiftUI

/// 会中要点对应的原话。由系统弹层负责定位、点击外部和 Esc 关闭。
public struct SourcePopoverView: View {
  let reference: SummarySourceReference
  let speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
  let onSaveAsNote: (() -> Void)?
  let onJumpToTranscript: () -> Void
  /// 多句原话时每句的时码可单独跳转。
  let onJumpToLine: ((TimeInterval) -> Void)?
  /// 「存为补充记录」只给弹层打开时右栏所属的那一场(票 02 规则表「旧操作跨场」)。
  @Environment(\.voiceprintSession) private var voiceprint
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.notesEntryAvailability) private var notesAvailability
  @Environment(\.notesEntryOwner) private var notesOwner
  @State private var ownerAtOpen: NotesController.Owner?
  @State private var capturedOwner = false

  /// 弹层打开时那一场（按身份）还挂在右栏，才算这一场的入口；身份不同（哪怕路径相同）按不可接收处理。
  private var saveAvailability: NotesController.Availability {
    capturedOwner && ownerAtOpen == notesOwner ? notesAvailability : .none
  }

  private var canSaveAsNote: Bool { saveAvailability == .accepting }

  public init(
    reference: SummarySourceReference,
    speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:],
    onSaveAsNote: (() -> Void)?,
    onJumpToTranscript: @escaping () -> Void,
    onJumpToLine: ((TimeInterval) -> Void)? = nil
  ) {
    self.reference = reference
    self.speakerLabels = speakerLabels
    self.onSaveAsNote = onSaveAsNote
    self.onJumpToTranscript = onJumpToTranscript
    self.onJumpToLine = onJumpToLine
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      // 标题和「这场会」的原话弹层一样:「原话」加时间(ui-polish B-23)。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text("原话")
          .font(Tokens.V1.Text.heading.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        Text(TopicTimeRangeDisplay.label(reference.rangeLabel, usesHours: usesHours))
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }

      ViewThatFits(in: .vertical) {
        quotations.fixedSize(horizontal: false, vertical: true)
        ScrollView { quotations }
      }
      .frame(maxHeight: Tokens.V1.Size.liveTranscriptMaxHeight)
      .fixedSize(horizontal: false, vertical: true)

      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)

      HStack(spacing: Tokens.V1.Space.md) {
        if let onSaveAsNote {
          Button {
            guard canSaveAsNote else { return }
            onSaveAsNote()
          } label: {
            HStack(spacing: Tokens.V1.Space.s2xs) {
              Image(systemName: "flag.fill")
                .accessibilityHidden(true)
              Text("存为补充记录")
            }
          }
          .accessibilityHint("把这段引文写入补充记录，保留原始时间戳")
          .runtimeAccessibilityIdentifier("source.save-note")
          .notesEntryAvailability(saveAvailability)
        }

        Button {
          onJumpToTranscript()
        } label: {
          Text("跳到转写位置")
        }
        .accessibilityHint("展开转写区并定位到最接近的原文")
        .runtimeAccessibilityIdentifier("source.jump-transcript")
      }
      .buttonStyle(.textAction)
      .font(Tokens.V1.Text.strong.font)
      .foregroundStyle(Tokens.V1.Color.accent)
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.sideWidth)
    .runtimeAccessibilityIdentifier("source-popover")
    .onAppear {
      guard !capturedOwner else { return }
      ownerAtOpen = notesOwner
      capturedOwner = true
    }
  }

  private var quotations: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      ForEach(reference.lines) { line in
        QuotedLineRow(
          line: line, speaker: SummaryQuoteSpeaker.name(for: line, labels: speakerLabels,
            names: voiceprint?.liveVoiceprintNames ?? [:]), onJump: onJumpToLine)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct QuotedLineRow: View {
  let line: SummaryQuotedLine
  let speaker: String
  var onJump: ((TimeInterval) -> Void)? = nil
  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours

  private var speakerColor: Color {
    line.source == .me ? Tokens.V1.Color.me : Tokens.V1.Color.ink2
  }

  /// 引文行与「这场会」原话弹层(`OriginalQuoteLine`)同一画法:说话人加粗、时间 ink-3,不画小圆点。
  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(speaker)
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(speakerColor)
        if let onJump {
          Button {
            onJump(line.timestamp)
          } label: {
            Label(MeetingClock.label(seconds: line.timestamp, usesHours: usesHours), systemImage: "arrow.up.right")
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.accent)
          }
          .buttonStyle(.plain)
          .help("跳到转写")
          .runtimeAccessibilityIdentifier("source.line.\(Int(line.timestamp))")
        } else {
          Text(MeetingClock.label(seconds: line.timestamp, usesHours: usesHours))
            .font(Tokens.V1.Text.timecode.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
      }
      Text(line.text)
        .readingText(size: textScale.size(Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.content)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: onJump == nil ? .combine : .contain)
  }
}

/// 溯源引文和「存为补充记录」里的说话人(local-speaker-diarization 票 06):「我」照旧;系统声的句子
/// 在会中转写里有定稿编号时写「发言人 N」,和转写那一行一致,没有时写「对方」。
/// 灰色暂定编号到定稿判定时还可能换号,存进补充记录就改不回来了,所以不用。
/// 引文的 `timestamp` 就是那一行的 `t0`;同一时刻有几行时取第一行。
enum SummaryQuoteSpeaker {
  static func name(
    for line: SummaryQuotedLine, labels: [LiveTranscriptRowID: LiveSpeakerLabel], names: [Int: String] = [:]
  ) -> String {
    guard line.source == .others else { return "我" }
    let label = labels.first { row, label in
      row.source == .others && row.t0 == line.timestamp && row.occurrence == 0
        && !label.isProvisional
    }?.value
    return label.map { names[$0.number] ?? "发言人 \($0.number)" } ?? "对方"
  }
}

private struct NotesEntryAvailabilityKey: EnvironmentKey {
  static let defaultValue: NotesController.Availability = .accepting
}

private struct NotesEntryOwnerKey: EnvironmentKey {
  static let defaultValue: NotesController.Owner? = nil
}

extension EnvironmentValues {
  /// 右栏现在的状态(`NotesController.availability`),溯源弹层的「存为补充记录」跟着它。
  /// 默认可接收:会议库等不接补充记录的地方本来就不给保存回调。
  var notesEntryAvailability: NotesController.Availability {
    get { self[NotesEntryAvailabilityKey.self] }
    set { self[NotesEntryAvailabilityKey.self] = newValue }
  }

  /// 右栏所属的那一场(`NotesController.owner`,按会议身份)。弹层打开时记下,点保存时不一致就拒绝。
  var notesEntryOwner: NotesController.Owner? {
    get { self[NotesEntryOwnerKey.self] }
    set { self[NotesEntryOwnerKey.self] = newValue }
  }
}

private struct LiveSpeakerLabelsKey: EnvironmentKey {
  static let defaultValue: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
}

extension EnvironmentValues {
  /// 会中转写的说话人标注,给总结区的溯源弹层用。会议库等没有会中标注的地方是空表,引文仍写「对方」。
  var liveSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] {
    get { self[LiveSpeakerLabelsKey.self] }
    set { self[LiveSpeakerLabelsKey.self] = newValue }
  }
}

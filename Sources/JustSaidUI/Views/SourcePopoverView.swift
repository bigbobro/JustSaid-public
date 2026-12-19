import JustSaidCore
import SwiftUI

/// 溯源弹层内容（E1）：要点→转写片段。外层用系统原生 `.popover` 呈现——
/// 因此没有沿用 `ui-final-v2.html` 里手绘的绝对定位浮层与关闭按钮（系统弹层自带
/// 点击外部/Esc 关闭），内容排版仍按 tokens 对齐。
/// public 与横幅同理：headless 验证弹不出 popover，只能把它单独摆进一页布局探针。
public struct SourcePopoverView: View {
  let reference: SummarySourceReference
  let speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
  let onSaveAsNote: (() -> Void)?
  let onJumpToTranscript: () -> Void
  /// 「存为补充记录」只给弹层打开时右栏所属的那一场(票 02 规则表「旧操作跨场」)。
  @Environment(\.voiceprintSession) private var voiceprint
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
    onJumpToTranscript: @escaping () -> Void
  ) {
    self.reference = reference
    self.speakerLabels = speakerLabels
    self.onSaveAsNote = onSaveAsNote
    self.onJumpToTranscript = onJumpToTranscript
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.xsm) {
      // 标题和「这场会」的原话弹层一样:「原话」加时间(ui-polish B-23)。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text("原话")
          .font(.system(size: Tokens.FontSize.ui, weight: .semibold))
          .foregroundStyle(Tokens.V1.Color.ink)
        Text(reference.rangeLabel)
          .font(.system(size: Tokens.FontSize.badge, design: .monospaced))
          .foregroundStyle(Tokens.V1.Color.ink3)
      }

      VStack(alignment: .leading, spacing: Tokens.Spacing.xsm) {
        ForEach(reference.lines) { line in
          QuotedLineRow(
            line: line, speaker: SummaryQuoteSpeaker.name(for: line, labels: speakerLabels,
              names: voiceprint?.liveVoiceprintNames ?? [:]))
        }
      }

      Divider()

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
      .font(.system(size: Tokens.FontSize.ui, weight: .semibold))
      .foregroundStyle(Tokens.V1.Color.accent)
    }
    .padding(Tokens.Spacing.smd)
    .frame(width: Tokens.Layout.sourcePopoverWidth)
    .runtimeAccessibilityIdentifier("source-popover")
    .onAppear {
      guard !capturedOwner else { return }
      ownerAtOpen = notesOwner
      capturedOwner = true
    }
  }
}

private struct QuotedLineRow: View {
  let line: SummaryQuotedLine
  let speaker: String
  @Environment(\.textScale) private var textScale

  private var speakerColor: Color {
    line.source == .me ? Tokens.V1.Color.me : Tokens.V1.Color.ink2
  }

  /// 引文行与「这场会」原话弹层(`OriginalQuoteLine`)同一画法:说话人加粗、时间 ink-3,不画小圆点。
  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.hairline) {
      HStack(spacing: Tokens.Spacing.xs) {
        Text(speaker)
          .font(.system(size: Tokens.FontSize.secondary, weight: .bold))
          .foregroundStyle(speakerColor)
        Text(ElapsedTime.shortLabel(line.timestamp))
          .font(.system(size: Tokens.FontSize.badge, design: .monospaced))
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      Text(line.text)
        .font(.system(size: textScale.size(Tokens.FontSize.bodyMinimum)))
        .foregroundStyle(Tokens.V1.Color.ink2)
    }
    .accessibilityElement(children: .combine)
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

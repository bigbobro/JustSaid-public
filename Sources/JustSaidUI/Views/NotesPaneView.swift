import AppKit
import CoreText
import JustSaidCore
import SwiftUI

/// 补充记录区：自由文本 + 自动会议时间戳（B6），回车即记、零选择零格式；
/// 「标记重点」一键提炼（E1），请求期间展示提炼中，失败后可原位重试。
/// **本区是全驾驶舱唯一的标记入口**（08-10）：当前区曾有一颗同名同动作的按钮，
/// 同屏两个「标记」是重复入口，已删；⌥⌘M 随之落到这里注册。
/// 用户可见语义一律是「补充记录」（内部类型/落盘字段/文件名仍叫 note，不迁移）。
struct NotesPaneView: View {
  @ObservedObject var controller: NotesController
  @Binding var draft: String
  var exclusions = ExclusionPolicy.none
  var onJumpToTranscript: (TimeInterval) -> Void = { _ in }
  @Environment(\.textScale) private var textScale
  @Environment(\.liveColumns) private var columns
  @State private var singleRow: (id: UUID, height: CGFloat)?
  @FocusState private var isInputFocused: Bool
  @FocusState private var removeFocused: Bool
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      inputRow
      if let warning = controller.imageWarning ?? controller.persistenceWarning {
        DegradedBanner(text: warning)
          .padding(.top, Tokens.V1.Space.xs)
      }
      list
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onDisappear { controller.deletion.dismiss() }
  }

  /// 栏头:名字,右端「标记重点」。条数只给读屏,条目就在下面。2026-11-11 设计走查(截图「驾驶舱-细条」):
  /// 「标记重点」原来是输入框右边一颗墨青渐变、带投影、画着键帽的按钮,是右栏里最重的东西;
  /// 按 `live.html` 改成栏头右端的描边小按钮,快捷键写进悬停提示(README:按钮上不画键帽)。
  /// 全在闲聊里的标记重点不显示；手写的、还没提炼好的照旧。
  static func visible(
    _ items: [NotesController.NoteItem], under exclusions: ExclusionPolicy
  ) -> [NotesController.NoteItem] {
    items.filter {
      $0.suffixTag != NotesWriter.markSuffix || exclusions.exclusion(ofMarkPressedAt: $0.elapsed) != .full
    }
  }

  private var items: [NotesController.NoteItem] {
    Self.ordered(Self.visible(controller.items, under: exclusions))
  }

  /// 按时间从早到晚，和会后一样只看到秒；同一秒按记下的先后。
  static func ordered(_ items: [NotesController.NoteItem]) -> [NotesController.NoteItem] {
    items.enumerated()
      .sorted { (Int($0.element.elapsed), $0.offset) < (Int($1.element.elapsed), $1.offset) }
      .map(\.element)
  }

  private var header: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text("补充记录")
        .readingText(Tokens.V1.Text.heading, size: textScale.size(Tokens.V1.Text.heading.size))
        .foregroundStyle(Tokens.V1.Color.readInk)
        .fixedSize()
        .accessibilityLabel("补充记录 \(items.count) 条")
      Spacer(minLength: 0)
      Button {
        // 与全局热键共用 220ms 门:Carbon 与 SwiftUI keyboardShortcut 偶发双投时只落一记。
        guard MarkTriggerGate.tryBegin() else { return }
        controller.beginMark()
      } label: {
        Label("标记重点", systemImage: "flag")
      }
      .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
      // ⌥⌘M 注册就在这颗按钮上（合并重复入口后从当前区搬来）。
      .keyboardShortcut("m", modifiers: [.command, .option])
      .help("标记最近一分钟 ⌥⌘M")
      .runtimeAccessibilityIdentifier("notes.mark")
      .notesEntryAvailability(controller.availability)
      .accessibilityLabel("标记重点，快捷键 Option Command M")
      .accessibilityHint("标记最近一分钟")
    }
    .frame(minHeight: Tokens.V1.Size.controlLg)
  }

  private var inputText: Binding<String> {
    guard let image = controller.imageDraft?.record else { return $draft }
    return Binding(get: { controller.imageDraft?.record.caption ?? "" },
      set: { controller.updateCaption($0, id: image.id) })
  }

  private func removeImage() {
    guard let image = controller.imageDraft else { return }
    draft = image.record.caption
    controller.removeDraftImage()
    isInputFocused = true
  }

  private var inputRow: some View {
    let owner = controller.owner
    let hasImage = controller.imageDraft != nil
    let fontSize = textScale.size(Tokens.V1.Text.label.size)
    let line = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: fontSize)))
    // 紧凑窗也要能放下原有的三行文字。大字或带图时优先保留编辑空间。
    let textLines = 3
    let compact = columns.isCompact && !hasImage
      && line * CGFloat(textLines) + 2 * Tokens.V1.Space.s2xs <= Tokens.V1.Size.liveNoteCompactHeight
    let fieldHeight = compact ? Tokens.V1.Size.liveNoteCompactHeight : Tokens.V1.Size.liveNoteFieldHeight
    let textPadding = compact ? Tokens.V1.Space.s2xs : Tokens.V1.Space.xs
    // 图占一行，余量只够一行配文。按原生编辑器的单行高度布局，多出的空间不交给滚动区。
    let remaining = fieldHeight - Tokens.V1.Size.noteImageHeight - Tokens.V1.Space.s2xs
    let imagePadding = max(0, (remaining - line) / 2)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if let image = controller.imageDraft {
        HStack(spacing: Tokens.V1.Space.xs) {
          NoteThumbnail(image: image.record, paths: nil, draft: image.original, alignment: .center)
          Text(MeetingClock.label(seconds: image.record.elapsed, usesHours: usesHours))
            .font(Tokens.V1.Text.timecode.font).monospacedDigit()
            .foregroundStyle(Tokens.V1.Color.ink3)
          Button(action: removeImage) { Image(systemName: "xmark.circle") }
            .buttonStyle(.plain)
            .focusable()
            .focused($removeFocused)
            .onKeyPress(.return) { removeImage(); return .handled }
            .help("移除截图")
            .accessibilityLabel("移除截图")
        }
      }
      TextField(
        "写下重点，或粘贴截图", text: inputText,
        prompt: Text("写下重点，或粘贴截图").foregroundColor(Tokens.V1.Color.ink3),
        axis: .vertical
      )
      .lineLimit(1...(hasImage ? 1 : textLines))
      .textFieldStyle(.plain)
      .font(.system(size: fontSize))
      .foregroundStyle(Tokens.V1.Color.content)
      .frame(height: hasImage ? line : nil)
      .clipped()
      .focused($isInputFocused)
      .onSubmit(submitDraft)
      .runtimeAccessibilityIdentifier("notes.draft")
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background {
        NoteImagePaste(focused: isInputFocused && controller.canAcceptNotes && !controller.savingImage) { data, date in
          guard owner == controller.owner else { return }
          let empty = controller.imageDraft == nil
          controller.pasteImage(data, caption: draft, now: date)
          if empty, controller.imageDraft != nil { draft = "" }
        }
      }
      .padding(.trailing, Tokens.V1.Size.controlSm + (hasImage ? Tokens.V1.Space.xs : Tokens.V1.Space.s2xs))
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, hasImage ? imagePadding : textPadding)
    .frame(height: fieldHeight)
    .modifier(V1FormSurface(focused: isInputFocused))
    // 放在框的外层：框置灰时整块降透明度，里面的箭头会淡两次。
    .overlay(alignment: .bottomTrailing) {
      let canSubmit = hasImage || !draftIsEmpty
      V1SubmitButton(title: "保存补充记录", enabled: canSubmit, action: submitDraft)
        .focusable(canSubmit)
        .onKeyPress(.return) { submitDraft(); return .handled }
        .runtimeAccessibilityIdentifier("notes.submit")
        .padding(Tokens.V1.Space.sm)
    }
    .disabled(controller.savingImage)
    .onChange(of: controller.savingImage) { old, new in
      if old && !new && controller.canAcceptNotes { isInputFocused = true }
    }
    .notesEntryAvailability(controller.availability)
    .padding(.bottom, Tokens.V1.Space.xs)
  }

  private var draftIsEmpty: Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var list: some View {
    let items = self.items
    let singleID = items.count == 1 ? items.first?.id : nil
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        // 空着时不写说明:栏头「标记重点」和输入框占位已经说了这里记重点(ui-polish A-13)。
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          NoteRow(
            item: item, paths: controller.imagePaths,
            index: index,
            fontSize: textScale.size(Tokens.V1.Text.body.size),
            availability: controller.availability,
            onJump: { onJumpToTranscript(item.elapsed) },
            onRetry: { controller.retryMark(item.id) }
          )
          .modifier(
            NoteDeleteAction(
              deletion: controller.deletion, id: item.id, identifier: "notes.row.\(index).delete",
              enabled: controller.availability == .accepting && item.kind != .markPending,
              delete: { controller.delete(item) },
              failureIndent: 0)
          )
          .padding(.vertical, columns.recordInset)
          .background {
            if let singleID {
              Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                singleRow = (singleID, size.height + Tokens.V1.Size.controlRuleWidth)
              }
            }
          }
          rowRule
        }
      }
      .padding(.trailing, Tokens.V1.Space.md)
    }
    // 删到只剩一条时，惰性列表可能还按多条的平均高度估算。按当前行报理想高度，仍由 RecordsLayout 限高。
    .frame(idealHeight: singleID == singleRow?.id ? singleRow?.height : nil)
    // 滚动条放进栏的外侧留白，避免盖住删除按钮。
    .padding(.trailing, -Tokens.V1.Space.md)
  }

  private var rowRule: some View {
    Rectangle()
      .fill(Tokens.V1.Color.matrix)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
  }

  private func submitDraft() {
    if controller.imageDraft != nil {
      controller.saveDraftImage()
      return
    }
    guard controller.addNote(draft) else {
      return
    }
    draft = ""
    isInputFocused = true
  }
}

private struct NoteRow: View {
  let item: NotesController.NoteItem
  let paths: MeetingPaths?
  let index: Int
  let fontSize: CGFloat
  let availability: NotesController.Availability
  let onJump: () -> Void
  let onRetry: () -> Void
  /// 整场到了一小时,补充记录的时间和替你记、整理区同一种写法(A-05)。
  @Environment(\.meetingClockUsesHours) private var usesHours

  private var timeLabel: String { MeetingClock.label(seconds: item.elapsed, usesHours: usesHours) }

  @State private var firstLineWidth: CGFloat = 0

  private var jumpLabel: String { "回跳到补充记录时刻 \(timeLabel)" }

  private var timeButton: some View {
    Button(action: onJump) {
      TranscriptAnchorChip(label: timeLabel)
    }
    .buttonStyle(.plain)
    .fixedSize()
    .accessibilityLabel(jumpLabel)
  }

  // 只给首行的原话时间留位置。按系统字形换行，避免从 emoji 或组合字符中间切开。
  private var lines: (first: String, rest: String) {
    let text = item.text
    guard firstLineWidth > 0 else { return (text, "") }
    let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
    let typesetter = CTTypesetterCreateWithAttributedString(attributed)
    let count = CTTypesetterSuggestLineBreak(typesetter, 0, firstLineWidth)
    guard count > 0, count < attributed.length,
      let first = Range(NSRange(location: 0, length: count), in: text) else { return (text, "") }
    var head = text[first]
    if head.last?.isNewline == true { head = head.dropLast() }
    return (String(head), String(text[first.upperBound...]))
  }

  private func paragraph(_ text: Text) -> some View {
    text
      .readingText(size: fontSize)
      .foregroundStyle(Tokens.V1.Color.readInk)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var plainNote: some View {
    let parts = lines
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        paragraph(Text(parts.first))
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { firstLineWidth = $0 }
        timeButton
      }
      if let tag = item.suffixTag {
        let badge = RecapTypeTag(label: tag)
          .runtimeAccessibilityIdentifier("notes.row.\(index).mark", probeLabel: tag)
        if parts.rest.isEmpty {
          badge
        } else {
          SentenceWithTail(text: Text(parts.rest), time: tag) {
            paragraph($0)
          } tail: {
            badge
          }
        }
      } else if !parts.rest.isEmpty {
        paragraph(Text(parts.rest))
      }
    }
    .runtimeAccessibilityIdentifier("notes.row.\(index)")
  }

  @ViewBuilder
  private var normalNote: some View {
    if let image = item.image {
      HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
        NoteImageBody(image: image, paths: paths, color: Tokens.V1.Color.readInk)
        timeButton
      }
      .accessibilityElement(children: .contain)
    } else if SavedNote.isSaved(item.text) {
      // 已保存的问答和视角沿用原先的四行折叠、来源说明和展开入口。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        NoteBodyText(
          text: item.text, color: Tokens.V1.Color.readInk, identifier: "notes.row.\(index)",
          labelsPlainText: false)
        timeButton
      }
      .accessibilityElement(children: .combine)
    } else {
      // 时间在右，正文可能分成两段排。读屏仍按时间、完整正文、来源各读一次，保留回跳动作。
      let spoken = [jumpLabel, item.text, item.suffixTag].compactMap { $0 }.joined(separator: ", ")
      plainNote
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: spoken))
    }
  }

  var body: some View {
    Group {
      switch item.kind {
      case .normal:
        normalNote

      case .markPending:
        // 「AI 正在工作」在全应用只有一种说法：三点呼吸。斜体文字自己不会动，
        // 看久了分不清是在提炼还是已经卡死。
        HStack(spacing: Tokens.V1.Space.xs) {
          Text("已标记，提炼中…")
            .readingText(size: fontSize)
            .foregroundStyle(Tokens.V1.Color.ink3)
          BreathingDots()
        }
        .accessibilityElement(children: .combine)
        .runtimeAccessibilityIdentifier("notes.mark-pending")

      case .markFailed:
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          Text("标记于 \(timeLabel)（提炼失败）")
            .readingText(size: fontSize)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("notes.mark-failed")
          Button("重试", action: onRetry)
            .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
            .fixedSize()
            .notesEntryAvailability(availability)
            .runtimeAccessibilityIdentifier("notes.mark-retry")
            .accessibilityHint("重新提炼这条标记")
        }
      }
    }
  }
}

/// 补充记录入口(输入框、「标记重点」、溯源弹层「存为补充记录」、失败标记的重试)在各状态下的表现,
/// 只在这一处定,按状态传进来。Shaobo 2026-12-13 定(票 02 规则表):空、准备中、收尾只读都置灰不可用、
/// 不加文字;要分状态表现(如没有会议时隐藏、收尾时置灰)时只改这里。
private struct NotesEntryAvailability: ViewModifier {
  let availability: NotesController.Availability

  func body(content: Content) -> some View {
    // 现在的表现:不可接收的三种状态(空、准备中、收尾只读)都置灰。
    content.disabled(availability != .accepting)
  }
}

extension View {
  func notesEntryAvailability(_ availability: NotesController.Availability) -> some View {
    modifier(NotesEntryAvailability(availability: availability))
  }
}

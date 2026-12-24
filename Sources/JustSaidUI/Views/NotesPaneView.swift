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
  @FocusState private var isInputFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      inputRow
      if let warning = controller.persistenceWarning {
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
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize()
        .accessibilityLabel("补充记录 \(items.count) 条")
      Spacer()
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
      .help("把最近约一分钟内容提炼成一条补充记录  ⌥⌘M")
      .runtimeAccessibilityIdentifier("notes.mark")
      .notesEntryAvailability(controller.availability)
      .accessibilityLabel("标记重点，快捷键 Option Command M")
      .accessibilityHint("把最近约一分钟内容提炼成一条补充记录")
    }
    .frame(height: Tokens.V1.Size.controlLg)
  }

  private var inputRow: some View {
    TextField(
      "补充需要保留的重点", text: $draft,
      prompt: Text("补充需要保留的重点").foregroundColor(Tokens.V1.Color.ink3),
      axis: .vertical
    )
    .lineLimit(1...3)
    .textFieldStyle(.plain)
    .font(.system(size: textScale.size(Tokens.V1.Text.label.size)))
    .foregroundStyle(Tokens.V1.Color.content)
    .focused($isInputFocused)
    .onSubmit(submitDraft)
    .runtimeAccessibilityIdentifier("notes.draft")
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(.trailing, Tokens.V1.Size.controlSm + Tokens.V1.Space.s2xs)
    .padding(Tokens.V1.Space.sm)
    .frame(height: Tokens.V1.Size.liveNoteFieldHeight)
    .modifier(V1FormSurface(focused: isInputFocused))
    // 放在框的外层：框置灰时整块降透明度，里面的箭头会淡两次。
    .overlay(alignment: .bottomTrailing) {
      V1SubmitButton(title: "保存补充记录", enabled: !draftIsEmpty, action: submitDraft)
        .runtimeAccessibilityIdentifier("notes.submit")
        .padding(Tokens.V1.Space.sm)
    }
    .notesEntryAvailability(controller.availability)
    .padding(.bottom, Tokens.V1.Space.xs)
  }

  private var draftIsEmpty: Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var list: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        // 空着时不写说明:栏头「标记重点」和输入框占位已经说了这里记重点(ui-polish A-13)。
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          NoteRow(
            item: item,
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
              failureIndent: item.kind == .normal ? Tokens.V1.Size.transcriptColTime : 0)
          )
          .padding(.vertical, Tokens.V1.Space.sm)
          rowRule
        }
      }
      .padding(.trailing, Tokens.V1.Space.md)
    }
    // 滚动条放进栏的外侧留白，避免盖住删除按钮。
    .padding(.trailing, -Tokens.V1.Space.md)
  }

  private var rowRule: some View {
    Rectangle()
      .fill(Tokens.V1.Color.rule)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
  }

  private func submitDraft() {
    guard controller.addNote(draft) else {
      return
    }
    draft = ""
    isInputFocused = true
  }
}

private struct NoteRow: View {
  let item: NotesController.NoteItem
  let index: Int
  let fontSize: CGFloat
  let availability: NotesController.Availability
  let onJump: () -> Void
  let onRetry: () -> Void
  /// 整场到了一小时,补充记录的时间和替你记、整理区同一种写法(A-05)。
  @Environment(\.meetingClockUsesHours) private var usesHours

  private var timeLabel: String { MeetingClock.label(seconds: item.elapsed, usesHours: usesHours) }

  var body: some View {
    // 每行「时间 · 正文 · 来源标签」,行间细线由列表画;原来行首那条 2 点竖线退役。
    Group {
      switch item.kind {
      case .normal:
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Button(action: onJump) {
            TranscriptAnchorChip(label: timeLabel)
          }
          .buttonStyle(.plain)
          .fixedSize()
          .frame(width: Tokens.V1.Size.transcriptColTime, alignment: .leading)
          .accessibilityLabel("回跳到补充记录时刻 \(timeLabel)")
          NoteBodyText(text: item.text, color: Tokens.V1.Color.ink, identifier: "notes.row.\(index)", labelsPlainText: false)
          if let suffixTag = item.suffixTag {
            RecapTypeTag(label: suffixTag)
              .fixedSize()
              .padding(.leading, Tokens.V1.Space.xs)
          }
        }
        .accessibilityElement(children: .combine)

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

import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
// MARK: - 会议名称

struct EditableMeetingTitle: View {
  let id: String
  let title: String
  let focus: FocusState<String?>.Binding
  /// 按 Esc 结束编辑以后，焦点交给谁由外面定。
  let onExit: () -> Void
  /// 会后页头在窄列里要降字号、多给一行。
  let textStyle: Tokens.V1.TextStyle
  let maxLines: Int
  let onCommit: (String) -> String

  @State private var draft: String
  @State private var isHovering = false
  @Environment(\.accessibilityReduceMotion) var reduceMotion

  init(
    id: String,
    title: String,
    focus: FocusState<String?>.Binding,
    textStyle: Tokens.V1.TextStyle = Tokens.V1.Text.hero,
    maxLines: Int = 2,
    onExit: @escaping () -> Void = {},
    onCommit: @escaping (String) -> String
  ) {
    self.id = id
    self.onExit = onExit
    self.title = title
    self.focus = focus
    self.textStyle = textStyle
    self.maxLines = maxLines
    self.onCommit = onCommit
    _draft = State(initialValue: title)
  }

  var body: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      TextField("会议名称", text: $draft, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...maxLines)
        .font(textStyle.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused(focus, equals: id)
        .onSubmit { commit() }
        .onFieldEscape {
          focus.wrappedValue = nil
          onExit()
        }
        .onChange(of: focus.wrappedValue) { previous, current in
          if previous == id && current != id {
            commit()
          }
        }
        .onChange(of: title) { _, newTitle in
          if !isFocused {
            draft = newTitle
          }
        }
        // 整页切走时等不到失焦，先存上没存的字。
        .onDisappear { if draft != title { commit() } }
        .runtimeAccessibilityIdentifier("library.meeting-title")
      Image(systemName: "pencil")
        .font(.system(size: Tokens.V1.Text.meta.size, weight: .semibold))
        .foregroundStyle(Tokens.V1.Color.ink3)
        .opacity(isHovering || isFocused ? 1 : 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
    .background(
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
        .fill(isFocused ? Tokens.V1.Color.paper2 : Color.clear)
        .padding(-Tokens.V1.Space.s2xs)
    )
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isHovering)
    .help("单击编辑会议名称")
  }

  private var isFocused: Bool {
    focus.wrappedValue == id
  }

  private func commit() {
    draft = onCommit(draft)
  }
}

// MARK: - 客户/项目标签(08-17 R-b)

/// 标签 chip 的界面词(内部枚举归 Model 层,界面词与标识收在 View 层)。
extension MeetingTagKind {
  fileprivate var displayLabel: String {
    switch self {
    case .client: return "客户"
    case .project: return "项目"
    }
  }

  fileprivate var symbolName: String {
    switch self {
    case .client: return "building.2"
    case .project: return "folder"
    }
  }

  fileprivate var chipIdentifier: String {
    switch self {
    case .client: return "library.detail.tag.client"
    case .project: return "library.detail.tag.project"
    }
  }
}

/// 会议页头元信息行里的客户、项目（ui-polish B-08）。没填时是安静文字按钮「+ 客户」「+ 项目」，
/// 填了只写值、不带箭头，读起来像一行信息；宽度随内容（最宽 `popover-compact-w`），长名字悬停看全名。
/// 点开仍是待办表单那张可搜索的组合框弹层。
/// 原来空和已填都画成约 310 宽的组合框，比会名还显眼，把元信息行撑成一整排表单。
struct EditableTagChip: View {
  let kind: MeetingTagKind
  let value: String?
  var client = ""
  @ObservedObject var directory = ClientProjectDirectory()
  let onCommit: (String) -> Void
  @State private var presented = false

  var body: some View {
    let current = value ?? ""
    Button {
      presented = true
    } label: {
      // 同一行的日期、时长是 `color-ink-3`，能点的名字深两档，才分得出来。
      Text(current.isEmpty ? "+ \(kind.displayLabel)" : current)
        .foregroundStyle(current.isEmpty ? Tokens.V1.Color.ink2 : Tokens.V1.Color.ink)
    }
    .buttonStyle(V1ButtonStyle.v1Quiet.height(Tokens.V1.Size.controlSm).labelFont(Tokens.V1.Text.meta.font))
    .modifier(HugWidth(maxWidth: Tokens.V1.Size.popoverCompactWidth))
    .help(current.isEmpty ? "" : current)
    .accessibilityLabel("\(kind.displayLabel)：\(current.isEmpty ? "选择或新建" : current)")
    .runtimeAccessibilityIdentifier(kind.chipIdentifier)
    .runtimeAccessibilityIdentifier("\(kind.chipIdentifier).control.combo")
    .popover(isPresented: $presented, arrowEdge: .bottom) {
      V1ComboOptions(
        label: kind.displayLabel, value: current,
        suggestions: kind == .client ? directory.clients : directory.projects(for: client),
        identifier: kind.chipIdentifier
      ) {
        onCommit($0)
        presented = false
      }
    }
  }
}

/// 按内容宽、最宽 `maxWidth`,超出时让里面的字自己省略。`.frame(maxWidth:)` 在一行里
/// 会和行尾的 `Spacer` 一起分剩余宽度,两枚标签被撑开到各 232 宽、隔得很远。
private struct HugWidth: ViewModifier {
  let maxWidth: CGFloat

  func body(content: Content) -> some View {
    HugWidthLayout(maxWidth: maxWidth) { content }
  }
}

private struct HugWidthLayout: Layout {
  let maxWidth: CGFloat

  private func width(_ proposal: ProposedViewSize, _ subview: LayoutSubview) -> CGFloat {
    min(subview.sizeThatFits(.unspecified).width, maxWidth, proposal.width ?? .infinity)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let width = width(proposal, subview)
    return CGSize(
      width: width, height: subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

// MARK: - 单段更正的「新昵称…」

/// 右键选了「新昵称…」之后就地弹出的一格输入。回车提交、Esc 或点「取消」放弃。
///
/// 名单里没有的人(会中途进来、或 ASR 从头到尾就没分出他)只能靠这一格补进来;
/// 自由输入只属于本段，不添加到编号菜单。
struct NewSpeakerNameField: View {
  let line: TranscriptSpeechLine
  let onCommit: (String) -> Void
  let onCancel: () -> Void

  @State private var draft = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("[\(line.timestamp)] 这段的说话人是")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize()
      TextField("昵称", text: $draft)
        .textFieldStyle(.plain)
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($isFocused)
        .onSubmit { commit() }
        .onFieldEscape(onCancel)
        .padding(.horizontal, Tokens.V1.Space.sm)
        .frame(width: Tokens.V1.Size.libraryColProjectWide, height: Tokens.V1.Size.control)
        .modifier(V1FormSurface(focused: isFocused))
        .accessibilityLabel("给这一段填写说话人昵称")
      Button("确定") { commit() }
        .buttonStyle(.v1Outline)
        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("取消", action: onCancel)
        .buttonStyle(.v1Quiet)
      Spacer(minLength: 0)
    }
    .focusedOnAppear($isFocused)
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      onCancel()
      return
    }
    onCommit(trimmed)
  }
}

// MARK: - 说话人声道来源提示

/// 发言人声道来源副提示(08-14 展示半单,数据层 commit 6f67205):
/// 告诉用户这个**转写标签**的语音主要来自本侧麦克风还是远端系统声,辅助归并/排除决策。
/// 纯提示——不改写发言人身份、不做自动归并(「来源≠身份」红线)。
public enum SpeakerChannelHint {
  /// 三态。双单声道回退路径两任务同号折叠时,同一标签在两路都有时长,「混合」是真实态。
  public enum Kind: String, Sendable {
    case microphoneDominant = "mic-dominant"
    case systemDominant = "system-dominant"
    case mixed = "mixed"
  }

  /// 一个 chip 副提示的呈现:文案 + .help 解释 + 带态后缀的运行时探针标识
  /// (三态可分别断言,参照 `library.row.<transcription|minutes>.<state>` 先例)。
  public struct Presentation: Equatable, Sendable {
    public let text: String
    public let help: String
    public let probeIdentifier: String
  }

  /// 三态判定。阈值取 2:1 时间占比(≥2/3 判本侧为主、≤1/3 判远端为主),不用 50% 中点:
  /// 一句话在另一路漏识别就足以让 51%/49% 横跳,2:1 才配叫「为主」;
  /// 整数比阈值也便于向用户口头解释。stats 缺失(旧会议)或总时长为 0 都返回 nil = 不渲染。
  public static func presentation(for stats: SpeakerChannelStats?) -> Presentation? {
    guard let share = stats?.microphoneShare else { return nil }
    let kind: Kind
    if share >= 2.0 / 3.0 {
      kind = .microphoneDominant
    } else if share <= 1.0 / 3.0 {
      kind = .systemDominant
    } else {
      kind = .mixed
    }
    return Presentation(
      text: text(for: kind),
      help: help(for: kind),
      probeIdentifier: "library.speaker-chip.channel-hint." + kind.rawValue
    )
  }

  private static func text(for kind: Kind) -> String {
    switch kind {
    case .microphoneDominant: return "本侧为主"
    case .systemDominant: return "远端为主"
    case .mixed: return "混合"
    }
  }

  private static func help(for kind: Kind) -> String {
    switch kind {
    case .microphoneDominant:
      return "这个标签的发言时长大部分来自本侧麦克风(仅提示，不影响归并)"
    case .systemDominant:
      return "这个标签的发言时长大部分来自远端系统声(仅提示，不影响归并)"
    case .mixed:
      return "这个标签在本侧麦克风与远端系统声上的发言时长接近(仅提示，不影响归并)"
    }
  }
}

// MARK: - 说话人输入框

/// 核对区里的昵称框:失焦或回车即写回 `meeting.json`。编号和声道来源写在框外。
/// 栏里只有这一个框，换人时整个换掉，没存的草稿由核对栏先提交（`commitSpeakerDraft`）。
struct SpeakerNameField: View {
  let label: String
  let name: String
  var focusRequest: UUID?
  var savedDraft: String?
  var canCommit: Bool
  var onDraftChange: (String?) -> Void
  /// 按 Esc 离开了框，草稿照失焦存下。焦点交给谁由外面定。
  var onExit: () -> Void
  let onCommit: (String) -> Bool

  @State private var draft: String
  /// 只有用户自己敲过的草稿才允许提交。
  ///
  /// 没有这一位会丢数据:面板打开时焦点自动落在第一个输入框,此时采纳一条认名建议,
  /// 外部同步被 `if !isFocused` 挡住,草稿仍是空串;关面板失焦触发 `onCommit("")`,
  /// 把刚写进 meeting.json 的名字清掉(owner 2026-09-20 实拍:计数 5 退回 7、
  /// 正文仍是「发言人 1」、meeting.json 的 speakerNames 从有值变回 None)。
  @State private var userDidEdit = false
  @FocusState private var isFocused: Bool

  init(
    label: String,
    name: String,
    focusRequest: UUID? = nil,
    savedDraft: String? = nil,
    canCommit: Bool = true,
    onDraftChange: @escaping (String?) -> Void = { _ in },
    onExit: @escaping () -> Void = {},
    onCommit: @escaping (String) -> Bool
  ) {
    self.label = label
    self.name = name
    self.onCommit = onCommit
    self.onExit = onExit
    self.focusRequest = focusRequest
    self.savedDraft = savedDraft
    self.canCommit = canCommit
    self.onDraftChange = onDraftChange
    _draft = State(initialValue: savedDraft ?? name)
    _userDidEdit = State(initialValue: savedDraft != nil)
  }

  var body: some View {
    field
      .task(id: focusRequest) {
        guard focusRequest != nil, canCommit else { return }
        focusNextTurn { isFocused = true }
      }
  }

  private var field: some View {
    TextField(
      "填昵称", text: $draft, prompt: Text("填昵称").foregroundColor(Tokens.V1.Color.ink3)
    )
    .textFieldStyle(.plain)
    .font(Tokens.V1.Text.body.font)
    .foregroundStyle(Tokens.V1.Color.ink)
    .focused($isFocused)
    .onChange(of: draft) { _, _ in
      if isFocused {
        userDidEdit = draft != name
        onDraftChange(userDidEdit ? draft : nil)
      }
    }
    .onSubmit { commitDraft() }
    .onFieldEscape {
      isFocused = false
      onExit()
    }
    .onChange(of: isFocused) { _, focused in
      if !focused { commitDraft() }
    }
    .accessibilityLabel("给\(label)填写昵称")
    .runtimeAccessibilityIdentifier("transcript.naming.field.\(label)")
    .padding(.horizontal, Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.controlLg, alignment: .leading)
    .modifier(V1FormSurface(focused: isFocused))
    .disabled(!canCommit)
    // 外部改名(换了一场会、采纳了认名建议、单段更正回写)一律把草稿拉回真值。
    // 这里不再看有没有焦点——原来带 `if !isFocused` 守卫,而面板打开时焦点正好
    // 落在第一个输入框上,于是采纳的名字同步不进来,失焦又被空草稿写回去。
    // 用户自己敲过的不覆盖,由 `userDidEdit` 判。
    .onChange(of: name) { _, newValue in
      guard !userDidEdit else { return }
      draft = newValue
    }
  }

  /// 提交:只有用户自己改过才写。没改过就把草稿对回真值,绝不拿一个没同步过的
  /// 空草稿去清掉已经存好的名字。
  private func commitDraft() {
    guard userDidEdit else {
      draft = name
      return
    }
    guard canCommit, onCommit(draft) else { return }
    userDidEdit = false
    onDraftChange(nil)
  }
}

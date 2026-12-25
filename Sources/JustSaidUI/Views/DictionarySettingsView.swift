import AppKit
import Combine
import JustSaidCore
import SwiftUI

/// 名册的「术语」页：词典和新词候选两区。
///
/// 一份全局词表、一处维护、几处生效(云端精转和导入录音的本机转写当热词 + 纪要提示词专名锚定),读写都走
/// `DictionaryStore`,落地就是明文 `~/JustSaid/词典.txt`——用户直接改那个文件也算数,
/// 所以本页每次出现都重读磁盘。
///
/// 词典为常驻主栏，收割箱为次栏；保留搜索与悬停改删。既有交互约定:
/// - **点空白即失焦提交**(原先编辑框永远占着焦点,"存没存"无从判断);Esc 取消;
/// - **保存回执**:刚保存的词卡片闪一下青色(与转写跳转定位的闪烁同一语言);
/// - **双击词条进入编辑**;悬停按钮加大加距、带悬浮提示,删除悬停变警示色;
/// - **搜索框回车即添加**(没有匹配时)——找词与加词是同一个动作;第一行右端提供「新增术语」。
public struct DictionarySettingsView: View {
  @Environment(\.termRosterStore) private var rosterStore
  @Environment(RosterPageModel.self) private var rosterPage: RosterPageModel?
  private let makeModel: @MainActor (RosterStore, TodoStore?) -> DictionaryPaneModel
  private let leading: AnyView?
  private let onHarvestCountChange: ((Int) -> Void)?
  private let onOpenRecent: ((URL, TimeInterval?) -> Void)?

  public init(
    store: DictionaryStore = DictionaryStore(),
    meetingStore: MeetingStore = MeetingStore(),
    harvestIgnoreStore: HarvestIgnoreStore = HarvestIgnoreStore(),
    leading: AnyView? = nil,
    onHarvestCountChange: ((Int) -> Void)? = nil,
    onOpenRecent: ((URL, TimeInterval?) -> Void)? = nil
  ) {
    self.leading = leading
    self.onHarvestCountChange = onHarvestCountChange
    self.onOpenRecent = onOpenRecent
    makeModel = { roster, todos in
      DictionaryPaneModel(
        store: store, meetingStore: meetingStore, harvestIgnoreStore: harvestIgnoreStore,
        rosterStore: roster, todoStore: todos)
    }
  }

  init(model: DictionaryPaneModel, leading: AnyView? = nil) {
    self.leading = leading
    onHarvestCountChange = nil
    onOpenRecent = nil
    makeModel = { _, _ in model }
  }

  public var body: some View {
    DictionaryPane(
      model: makeModel(rosterStore, rosterPage?.todos.store), leading: leading, onHarvestCountChange: onHarvestCountChange,
      onOpenRecent: onOpenRecent
    )
    .id(ObjectIdentifier(rosterStore))
  }

  /// 收割箱「并入现有条目当称呼」的行改写(08-17 #4):把候选词面追加到既有行的
  /// 称呼列表尾部,保持 `主体=称呼1,称呼2` 语法。词面已是该行词面(主体或称呼)时
  /// 返回 nil = 不需要写盘。纯函数,验证程序直接断言行语法。
  public static func mergedLine(_ line: String, adding word: String) -> String? {
    guard let entry = DictionaryEntry.parse(line) else { return nil }
    guard word != entry.canonical, !entry.appellations.contains(word) else {
      return nil
    }
    return "\(entry.canonical)=\((entry.appellations + [word]).joined(separator: ","))"
  }

  /// 搜索匹配:主体名与称呼都算命中。
  ///
  /// 名册行存在之后,按称呼去找那个人才是最自然的动作(会上听到「老张」→ 搜「老张」
  /// 应当命中 `张三=三儿,老张` 这张卡片)。只比整行的话会一无所获,回车还会顺手
  /// 新增一个重复的纯词行。纯函数,验证程序直接断言它。
  public static func matches(_ line: String, keyword: String) -> Bool {
    guard let entry = DictionaryEntry.parse(line) else {
      return line.localizedCaseInsensitiveContains(keyword)
    }
    return entry.allSpokenForms.contains {
      $0.localizedCaseInsensitiveContains(keyword)
    }
  }
}

private struct TermRosterStoreKey: EnvironmentKey {
  static let defaultValue = RosterStore.shared
}

extension EnvironmentValues {
  var termRosterStore: RosterStore {
    get { self[TermRosterStoreKey.self] }
    set { self[TermRosterStoreKey.self] = newValue }
  }
}

/// 环境里的名单和注入的词典一起交给 StateObject，首帧就从正确的目录读。
private struct DictionaryPane: View {
  @StateObject private var model: DictionaryPaneModel
  let leading: AnyView?
  let onHarvestCountChange: ((Int) -> Void)?
  let onOpenRecent: ((URL, TimeInterval?) -> Void)?
  @FocusState private var editorFocus: EditorFocus?
  @FocusState private var searchFocused: Bool
  @AppStorage("justsaid.roster.sortHintDismissed") private var hintDismissed = false

  init(
    model: @autoclosure @escaping @MainActor () -> DictionaryPaneModel,
    leading: AnyView?, onHarvestCountChange: ((Int) -> Void)?, onOpenRecent: ((URL, TimeInterval?) -> Void)?
  ) {
    _model = StateObject(wrappedValue: model())
    self.leading = leading
    self.onHarvestCountChange = onHarvestCountChange
    self.onOpenRecent = onOpenRecent
  }

  enum EditorFocus: Hashable {
    case newWord
    case edit(String)
  }

  @State private var pendingIgnore: PendingIgnore?
  @State private var selectedWords: Set<String> = []
  @State private var deletionWords: [String]?

  private var selectedVisibleWords: [String] {
    model.visibleWords.filter { selectedWords.contains($0) }
  }

  @State private var selectedHarvestWords: Set<String> = []
  @State private var adoptedForms: [String: String] = [:]
  @State private var expandedHarvestFolds: Set<HarvestFold> = []

  private enum HarvestFold: Hashable {
    case single
    case ignored

    var identifier: String {
      switch self {
      case .single: "single"
      case .ignored: "ignored"
      }
    }
  }

  /// 勾选和采纳只看当前展开的候选。已忽略段没有勾选框。
  private var selectableHarvestItems: [HarvestBoxItem] {
    var items = model.harvest.actionable
    if expandedHarvestFolds.contains(.single) { items += model.harvest.singleMeeting }
    return items
  }

  private var selectedCandidates: [HarvestBoxItem] {
    selectableHarvestItems.filter { selectedHarvestWords.contains($0.id) }
  }

  private struct PendingIgnore {
    let words: [String]
    let candidateCount: Int
  }

  var body: some View {
    Group {
      if let draft = model.sortDraft {
        TermSortPage(model: model, draft: draft)
      } else {
        columns
      }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .tint(Tokens.V1.Color.accent)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      if model.sortDraft == nil, !model.isLoading, model.editingWord == nil, !model.isAddingWord {
        model.reload()
      }
    }
    .onChange(of: model.actionableHarvestCount) { _, count in onHarvestCountChange?(count) }
  }

  private var columns: some View {
    GeometryReader { geometry in
      let wordsWidth = geometry.size.width * Tokens.V1.Size.dictionaryWordsShare
      let wide = geometry.size.width - wordsWidth >= Tokens.V1.Size.sideWidth
      let layout = wide
        ? AnyLayout(HStackLayout(alignment: .top, spacing: .zero))
        : AnyLayout(VStackLayout(alignment: .leading, spacing: .zero))
      layout {
        // 在两区边界截断泛型，避免 release 类型替换递归。
        AnyView(wordsSection(isNarrow: (wide ? wordsWidth : geometry.size.width) < RosterFirstRow.fullWidth)
          .frame(width: wide ? wordsWidth : nil))
        AnyView(harvestSection)
      }
      .coordinateSpace(name: "dictionary.columns")
      .environment(\.dictionaryHeight, geometry.size.height)
      .runtimeAccessibilityIdentifier("settings.dictionary.regions")
    }
    .runtimeAccessibilityIdentifier(
      pendingIgnore == nil
        ? "settings.dictionary.harvest.confirmation.closed"
        : "settings.dictionary.harvest.confirmation.pending"
    )
    .runtimeAccessibilityIdentifier(
      model.isLoading ? "settings.dictionary.loading" : "settings.dictionary.ready"
    )
    .runtimeAccessibilityIdentifier(
      deletionWords == nil
        ? "settings.dictionary.deletion.closed" : "settings.dictionary.deletion.pending"
    )
    .onChange(of: model.visibleWords) { _, words in
      selectedWords.formIntersection(words)
    }
    .confirmationDialog(
      "删除所选词条？",
      isPresented: Binding(get: { deletionWords != nil }, set: { if !$0 { deletionWords = nil } }),
      titleVisibility: .visible, presenting: deletionWords
    ) { words in
      Button("删除 \(words.count) 个词条", role: .destructive) {
        model.confirmRemove(words)
        deletionWords = nil
      }
      Button("取消", role: .cancel) { deletionWords = nil }
    } message: { words in
      Text("将删除这 \(words.count) 个词条及其称呼。此操作无法撤销。")
    }
    .onChange(of: selectableHarvestItems.map(\.id)) { _, words in
      selectedHarvestWords.formIntersection(words)
    }
    .confirmationDialog(
      "忽略全部候选？",
      isPresented: Binding(get: { pendingIgnore != nil }, set: { if !$0 { pendingIgnore = nil } }),
      titleVisibility: .visible, presenting: pendingIgnore
    ) { action in
      Button("全部忽略 \(action.candidateCount) 个") {
        model.harvestIgnoreAll(action.words)
        pendingIgnore = nil
      }
      Button("取消", role: .cancel) { pendingIgnore = nil }
    } message: { action in
      Text("将这 \(action.candidateCount) 个候选加入忽略表，可在「已忽略」里恢复。词典和会议内容保持不变。")
    }
  }

  @ViewBuilder
  private var dictionaryNotices: some View {
    if model.writeErrorMessage != nil || model.readErrorMessage != nil
      || (!hintDismissed && !model.words.isEmpty) || !model.returned.isEmpty {
      VStack(spacing: Tokens.V1.Space.xs) { dictionaryNoticeRows }
        .padding(.horizontal, Tokens.V1.Size.pagePad)
        .padding(.vertical, Tokens.V1.Space.s2xs)
    }
  }

  @ViewBuilder
  private var dictionaryNoticeRows: some View {
    if let message = model.writeErrorMessage {
      NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: message) {
        Button("关闭") { model.dismissWriteError() }
          .buttonStyle(.v1Quiet)
          .accessibilityLabel("关闭写入失败提示")
          .runtimeAccessibilityIdentifier("settings.dictionary.error-dismiss")
      }
    }
    if let message = model.readErrorMessage {
      if let failure = model.rosterFailure, failure == .unreadable || failure == .newerVersion {
        NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: message) {
          if failure == .unreadable {
            Button("在 Finder 中显示") {
              NSWorkspace.shared.activateFileViewerSelecting([model.outbound.roster.location])
            }.buttonStyle(.v1Quiet)
          }
        }
      } else {
        DegradedBanner(
          text: message,
          retryAction: model.isLoading ? nil : { model.reload() },
          retryIdentifier: "settings.dictionary.error-retry",
          trailingNote: model.isLoading ? "重试中…" : nil)
      }
    } else {
      if !model.returned.isEmpty {
        Group {
          if model.returned.count <= 2 {
            returnedNotices
          } else {
            ScrollView { returnedNotices }
              .frame(maxHeight: Tokens.V1.Size.barHeight * 2)
          }
        }
        .disabled(!model.canEdit)
      }
      if !hintDismissed && !model.words.isEmpty {
        NoticeShell(
          level: .hint, systemImage: "info.circle",
          text: "原来的词典都在这里。人名和公司名可以分到「人」和「客户」。",
          onClose: { hintDismissed = true }
        ) {
          Button("逐条分 ›") { model.beginSorting() }
            .buttonStyle(.v1Quiet)
            .foregroundStyle(Tokens.V1.Color.accent)
            .disabled(!model.canEdit || model.isAddingWord || model.editingWord != nil)
            .runtimeAccessibilityIdentifier("settings.dictionary.sort")
        }
      }
    }
  }

  private var returnedNotices: some View {
    VStack(spacing: Tokens.V1.Space.xs) {
      ForEach(model.returned, id: \.self) { line in
        let name = DictionaryEntry.parse(line)?.canonical ?? line
        NoticeShell(
          level: .hint, systemImage: "info.circle",
          text: "「\(name)」删掉过，又从另一台电脑同步回来了。"
        ) {
          HStack(spacing: Tokens.V1.Space.xs) {
            Button("再删一次") { model.resolve(line, keep: false) }
              .buttonStyle(.v1DestructiveText)
              .runtimeAccessibilityIdentifier("settings.dictionary.returned.delete.\(line)")
            Button("留着") { model.resolve(line, keep: true) }
              .buttonStyle(.v1Quiet)
              .runtimeAccessibilityIdentifier("settings.dictionary.returned.keep.\(line)")
          }
          .fixedSize()
          .alignmentGuide(.noticeText) { _ in Tokens.V1.Space.sm }
        }
      }
    }
  }

  /// 用户改搜索词才清提示;程序把 query 清空(已存在回执)不走这个 Binding。
  private var searchQuery: Binding<String> {
    Binding(
      get: { model.query },
      set: { newValue in
        if newValue != model.query {
          model.clearSearchHint()
        }
        model.query = newValue
      }
    )
  }

  // MARK: - 常驻词典主区

  private func wordsSection(isNarrow: Bool) -> some View {
    VStack(alignment: .leading, spacing: .zero) {
      WorkspaceFirstRow {
        // 空白也想要宽度，搜索框要先拿到自己的宽，放不下时才缩它。
        // 禁用只落在控件上：整行禁用的话，读取中和读取失败时空白拖不动窗口。
        if let leading { leading }
        searchTools(isNarrow: isNarrow).disabled(!model.canEdit).layoutPriority(1)
      } trailing: {
        Button {
          model.beginAdding()
          focusNextTurn { editorFocus = .newWord }
        } label: {
          if isNarrow { Image(systemName: "plus") } else { Text("新增术语") }
        }
        .buttonStyle(.v1Primary)
        .fixedSize()
        .disabled(!model.canEdit)
        .help("新增术语")
        .accessibilityLabel("新增术语")
        .runtimeAccessibilityIdentifier("settings.dictionary.add")
      }
      VStack(alignment: .leading, spacing: .zero) {
        if selectedVisibleWords.isEmpty, let searchHint = model.searchHint {
          Text(searchHint)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Tokens.V1.Size.pagePad)
            .runtimeAccessibilityIdentifier("settings.dictionary.search-hint")
        }
        // 提示条不跟着禁用：读取失败时要点得到「重试」。
        dictionaryNotices
        HStack(spacing: Tokens.V1.Space.xs) {
          Text("术语").font(Tokens.V1.Text.title.font).foregroundStyle(Tokens.V1.Color.ink)
          // 空的时候下面那句已经说了。
          if !model.words.isEmpty {
            V1CountText("\(model.words.count) 个词")
          }
        }
        .padding(.horizontal, Tokens.V1.Size.pagePad)
        .frame(height: Tokens.V1.Size.railItem.height)
        .runtimeAccessibilityIdentifier("settings.group.词典.heading")
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .disabled(!model.canEdit)
          .runtimeAccessibilityIdentifier("settings.dictionary.words.viewport")
      }
      // 点第一行以下的空白 = 收走焦点;编辑卡以失焦为提交信号(见 DictionaryWordEditorCard)。
      // 不挂整栏,顶带留给控件和拖窗口。右栏同样写法。
      .contentShape(Rectangle())
      .onTapGesture { editorFocus = nil }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .receiptCorner {
      if let receipt = model.receipt {
        V1Receipt(message: receipt.text) {
          Button("撤销") { model.undo() }
            .disabled(!model.canEdit)
            .runtimeAccessibilityIdentifier("settings.dictionary.undo")
        }
        .runtimeAccessibilityIdentifier("settings.dictionary.receipt", probeLabel: receipt.text)
      }
    }
    .runtimeAccessibilityIdentifier("settings.dictionary.words.region")
  }

  /// 选择态只替换搜索的位置，「新增术语」和下面的列表都不动。
  @ViewBuilder
  private func searchTools(isNarrow: Bool) -> some View {
    if !selectedVisibleWords.isEmpty {
      HStack(spacing: Tokens.V1.Space.xs) {
        harvestCheckbox(
          "全选", isSelected: selectedVisibleWords.count == model.visibleWords.count,
          isMixed: selectedVisibleWords.count < model.visibleWords.count, showsTitle: false
        ) {
          selectedWords =
            selectedVisibleWords.count == model.visibleWords.count ? [] : Set(model.visibleWords)
        }
        .runtimeAccessibilityIdentifier("settings.dictionary.select-all")
        Text("已选择 \(selectedVisibleWords.count) 个词")
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier(
            "settings.dictionary.selection-count.\(selectedVisibleWords.count)")
        Button("删除") { deletionWords = selectedVisibleWords }
          .buttonStyle(.v1DestructiveText)
          .runtimeAccessibilityIdentifier("settings.dictionary.delete-selected")
      }
      .fixedSize()
      .runtimeAccessibilityIdentifier("settings.dictionary.selection-header")
    } else {
      HStack(spacing: Tokens.V1.Space.xs) {
        Image(systemName: "magnifyingglass").accessibilityHidden(true)
        TextField(
          "搜索，或输入新词", text: searchQuery,
          prompt: Text(isNarrow ? "搜索" : "搜索，或输入新词").foregroundColor(Tokens.V1.Color.ink3)
        )
        .textFieldStyle(.plain)
        .font(V1FormSize.regular.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($searchFocused)
        .runtimeAccessibilityIdentifier("settings.dictionary.search")
        .runtimeAccessibilityIdentifier("settings.dictionary.search.control.input")
        .onSubmit { model.addFromSearch() }
        .help(
          "回车把没有匹配的词直接加进词典。\n"
            + "同一个人有多种叫法的，写成「本名=称呼1，称呼2」，例如 张三=三儿，老张。\n"
            + "这些叫法都会发给识别引擎，纪要一律用本名署名。"
        )
        .accessibilityLabel("搜索词条，没有匹配时回车直接添加；可用「本名=称呼」登记别名")
        if !model.query.isEmpty {
          Button {
            model.query = ""
            model.clearSearchHint()
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(Tokens.V1.Text.meta.font)
          }
          .buttonStyle(
            IconHoverButtonStyle(base: Tokens.V1.Color.ink4, hover: Tokens.V1.Color.ink2)
          )
          .accessibilityLabel("清空搜索")
          .runtimeAccessibilityIdentifier("settings.dictionary.search.clear")
        }
      }
      .modifier(WorkspaceSearchField(focused: searchFocused))
      .frame(minWidth: isNarrow ? RosterFirstRow.narrowSearchWidth : Tokens.V1.Size.dictionarySearchMinWidth)
      .contentShape(Rectangle())
      .onTapGesture { searchFocused = true }
      // 窗口未激活时，第一下点图标或内边距也要把焦点交给输入框。
      .allowsWindowActivationEvents()
      .opacity(model.canEdit ? 1 : Tokens.V1.Feedback.disabledOpacity)
    }
  }

  // MARK: - 正文:词条列表 / 两种空态

  @ViewBuilder
  private var content: some View {
    if !model.canEdit && model.visibleWords.isEmpty && !model.isAddingWord {
      if model.readErrorMessage == nil {
        ProgressView("正在读取词典…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Spacer(minLength: .zero)
      }
    } else if model.words.isEmpty && !model.isAddingWord {
      emptyState(
        title: "词表还是空的",
        detail: "把客户名、产品名、同事英文名这类容易被听错的专名加进来。"
          + "文件就是 \(model.fileLabel)，直接编辑那个文件同样算数。"
      )
    } else if model.visibleWords.isEmpty && !model.isAddingWord && !model.query.isEmpty {
      emptyState(
        title: "没有匹配「\(model.query)」的词条",
        detail: "回车把它加进词典，或换个关键词、清空搜索看全部 \(model.words.count) 个词。"
      )
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: .zero) {
          if model.isAddingWord {
            DictionaryWordEditorCard(
              initialText: "",
              placeholder: "新词",
              focusValue: .newWord,
              focus: $editorFocus,
              onCommit: { model.commitNewWord($0) },
              onCancel: { model.cancelAdding() }
            )
            .id(model.addingSessionID)
            .runtimeAccessibilityIdentifier("settings.dictionary.new-editor")
          }
          ForEach(model.visibleWords, id: \.self) { word in
            if model.editingWord == word {
              DictionaryWordEditorCard(
                initialText: word,
                placeholder: word,
                focusValue: .edit(word),
                focus: $editorFocus,
                onCommit: { model.commitEdit(of: word, to: $0) },
                onCancel: { model.cancelEditing() }
              )
            } else {
              DictionaryWordCard(
                word: word,
                isSelected: selectedWords.contains(word),
                isSelecting: !selectedVisibleWords.isEmpty,
                onSelect: {
                  if !selectedWords.insert(word).inserted { selectedWords.remove(word) }
                },
                isRecentlySaved: model.recentlySaved == word,
                isArmedForDeletion: model.armedDeletionWord == word,
                onEdit: {
                  model.disarmDeletion()
                  model.beginEditing(word)
                  focusNextTurn { editorFocus = .edit(word) }
                },
                onMove: { model.beginSorting(line: word, kind: $0) },
                onArmDelete: { model.armDeletion(word) },
                onConfirmDelete: { model.confirmRemove(word) },
                onDisarmDelete: { model.disarmDeletion() }
              )
            }
          }
        }
        .padding(.horizontal, Tokens.V1.Size.pagePad)
        .padding(.bottom, V1ReceiptMetrics.listBottomRoom)
      }
    }
  }

  private func emptyState(title: String, detail: String) -> some View {
    V1EmptyState(title: title, message: detail)
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .padding(.top, Tokens.V1.Space.xs)
  }

  // MARK: - 收割箱(08-17 #4):精转后未入册专名,入册永远由用户拍板

  private var harvestSection: some View {
    VStack(spacing: .zero) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text("新词候选").font(Tokens.V1.Text.title.font).foregroundStyle(Tokens.V1.Color.ink)
          .lineLimit(1)
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("settings.group.新词候选.heading")
        if !model.harvest.isEmpty {
          V1CountText("\(model.actionableHarvestCount) 个候选")
            .runtimeAccessibilityIdentifier(
              "settings.dictionary.harvest.count.\(model.actionableHarvestCount)")
        }
        Spacer(minLength: Tokens.V1.Space.xs)
      }
      .padding(.horizontal, Tokens.V1.Space.md)
      .frame(height: Tokens.V1.Size.barHeight)
      .background { WindowDragArea() }
      VStack(spacing: .zero) {
        if !model.canEdit && model.harvest.isEmpty {
          Spacer(minLength: .zero)
        } else if model.harvest.isEmpty {
          V1EmptyState(inline: "暂无新词候选")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Tokens.V1.Space.md)
            .padding(.vertical, Tokens.V1.Space.xs)
            .runtimeAccessibilityIdentifier("settings.dictionary.harvest.empty")
        } else {
          if !selectableHarvestItems.isEmpty {
            harvestTools
            Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: .zero) {
              if model.harvest.actionable.isEmpty {
                Text("暂无值得处理的候选")
                  .font(Tokens.V1.Text.meta.font)
                  .foregroundStyle(Tokens.V1.Color.ink3)
                  .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.control, alignment: .leading)
                  .padding(.horizontal, Tokens.V1.Space.md)
                  .runtimeAccessibilityIdentifier("settings.dictionary.harvest.actionable-empty")
              } else {
                HStack(spacing: Tokens.V1.Space.xs) {
                  harvestTierTitle("值得处理")
                    .runtimeAccessibilityIdentifier("settings.dictionary.harvest.tier.actionable")
                  ignoreAllButton(model.harvest.actionable, identifier: "settings.dictionary.harvest.ignore-all")
                    .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
                    .fixedSize()
                    .padding(.trailing, Tokens.V1.Space.s2xs)
                }
                ForEach(model.harvest.actionable) { item in harvestRow(item) }
              }
              // 折叠标题和每一行都是 LazyVStack 的直接子项。包进 VStack 后，
              // 展开时 ForEach 会一次建出全部行，几百条已忽略会卡住界面。
              if !model.harvest.singleMeeting.isEmpty {
                HStack(spacing: Tokens.V1.Space.xs) {
                  harvestFoldButton(
                    .single, title: "只出现过一场", count: model.harvest.singleMeeting.count)
                  if expandedHarvestFolds.contains(.single) {
                    ignoreAllButton(
                      model.harvest.singleMeeting,
                      identifier: "settings.dictionary.harvest.single.ignore-all"
                    )
                    .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
                    .fixedSize()
                    // 按钮自带 12 内距，字的右缘落在栏的 16 边距上。
                    .padding(.trailing, Tokens.V1.Space.s2xs)
                  }
                }
                if expandedHarvestFolds.contains(.single) {
                  ForEach(model.harvest.singleMeeting) { item in
                    harvestRow(item)
                  }
                }
              }
              if !model.harvest.ignored.isEmpty {
                harvestFoldButton(
                  .ignored, title: "已忽略", count: model.harvest.ignored.count)
                if expandedHarvestFolds.contains(.ignored) {
                  ForEach(model.harvest.ignored) { item in
                    ignoredHarvestRow(item)
                  }
                }
              }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .runtimeAccessibilityIdentifier("settings.dictionary.harvest.viewport")
        }
      }
      .disabled(!model.canEdit)
      .contentShape(Rectangle())
      .onTapGesture { editorFocus = nil }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .surfaceBackground(Tokens.V1.Color.panel)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
    }
    .runtimeAccessibilityIdentifier("settings.dictionary.harvest.region")
    .help("纪要生成时发现的新词，可以收下、并入已有名字或忽略。")
  }

  /// 两颗「忽略本组」各自传入本组的候选。
  private func ignoreAllButton(_ items: [HarvestBoxItem], identifier: String) -> some View {
    Button("忽略本组") {
      pendingIgnore = PendingIgnore(
        words: items.flatMap(\.forms),
        candidateCount: items.count
      )
    }
    .disabled(items.isEmpty)
    .runtimeAccessibilityIdentifier(identifier)
  }

  private var harvestTools: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      harvestCheckbox(
        "全选",
        isSelected: !selectableHarvestItems.isEmpty
          && selectedCandidates.count == selectableHarvestItems.count,
        isMixed: !selectedCandidates.isEmpty
          && selectedCandidates.count < selectableHarvestItems.count
      ) {
        selectedHarvestWords =
          selectedCandidates.count == selectableHarvestItems.count
          ? [] : Set(selectableHarvestItems.map(\.id))
      }
      .runtimeAccessibilityIdentifier("settings.dictionary.harvest.select-all")
      Spacer(minLength: .zero)
      if !selectedCandidates.isEmpty {
        Menu {
          ForEach(TermKind.allCases, id: \.self) { kind in
            Button(kind.rawValue) {
              model.harvestAcceptAll(selectedCandidates.map(adoptedForm), as: kind)
            }
          }
        } label: {
          HStack(spacing: Tokens.V1.Space.xs) {
            Text("收下所选 \(selectedCandidates.count) 个")
            Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
          }
        }
        .menuStyle(.button)
        .runtimeAccessibilityIdentifier("settings.dictionary.harvest.selection-count.\(selectedCandidates.count)")
        .accessibilityValue("\(selectedCandidates.count)")
        .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
        .runtimeAccessibilityIdentifier("settings.dictionary.harvest.accept-selected")
      }
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    // 高度固定，勾选后出「收下所选」时下面的候选不动。
    .frame(height: Tokens.V1.Size.chipsRowHeight)
  }

  private func harvestTierTitle(_ title: String) -> some View {
    Text(title)
      .font(Tokens.V1.Text.body.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.control, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Space.md)
  }

  /// 折叠段与会议右栏「待办候选」同一写法：chevron、正文字、次级计数。
  /// 只返回标题按钮。行由调用方直接放进 LazyVStack，不能再包一层 VStack。
  private func harvestFoldButton(_ fold: HarvestFold, title: String, count: Int) -> some View {
    let expanded = expandedHarvestFolds.contains(fold)
    return Button {
      if expanded {
        expandedHarvestFolds.remove(fold)
      } else {
        expandedHarvestFolds.insert(fold)
      }
    } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        Text(title)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        Text("\(count)")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.control, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .contentShape(Rectangle())
      .modifier(V1SecondaryPanelRowSurface(selected: false))
    }
    .buttonStyle(.plain)
    .padding(.horizontal, Tokens.V1.Space.xs)
    .runtimeAccessibilityIdentifier(
      "settings.dictionary.harvest.fold.\(fold.identifier).\(count)")
  }

  private func harvestRow(_ item: HarvestBoxItem) -> some View {
    let adopted = adoptedForm(item)
    return HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
      harvestCheckbox(
        "选择「\(adopted)」", isSelected: selectedHarvestWords.contains(item.id),
        showsTitle: false
      ) {
        if !selectedHarvestWords.insert(item.id).inserted {
          selectedHarvestWords.remove(item.id)
        }
      }
      .runtimeAccessibilityIdentifier("settings.dictionary.harvest.select.\(item.text)")
      .frame(height: Tokens.V1.Size.controlSm)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        harvestAdoptedLine(item, adopted: adopted)
          .frame(minHeight: Tokens.V1.Size.controlSm)
        harvestRecentLine(item)
        if item.transcriptForms != [adopted] {
          Text("转写里写作：\(item.transcriptForms.joined(separator: "、"))")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier(
              "settings.dictionary.harvest.transcript.\(item.text).\(item.transcriptForms.joined(separator: "、"))"
            )
        }
        harvestActions(item, adopted: adopted)
      }
    }
    .modifier(DictionaryHarvestRowFrame())
    .runtimeAccessibilityIdentifier("settings.dictionary.harvest.row.\(item.text)")
  }

  @ViewBuilder
  private func harvestAdoptedLine(_ item: HarvestBoxItem, adopted: String) -> some View {
    let options = harvestFormOptions(item)
    if options.count > 1 {
      Picker("采用写法", selection: adoptedBinding(item)) {
        ForEach(options, id: \.self) { form in
          Text(form).tag(form)
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .fixedSize(horizontal: false, vertical: true)
      .help(adopted)
      .accessibilityLabel("「\(item.text)」的采用写法")
      .accessibilityValue(adopted)
      .runtimeAccessibilityIdentifier("settings.dictionary.harvest.form.\(item.text)")
    } else {
      Text(adopted)
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(adopted)
    }
  }

  /// 计数单独一行。最近会议另起一行：标题占余下宽度并尾部截断，时间码不折行。
  private func harvestRecentLine(_ item: HarvestBoxItem) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text("共 \(item.totalCount) 次 · \(item.meetingCount) 场")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .runtimeAccessibilityIdentifier("settings.dictionary.harvest.counts.\(item.text)")
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
        Text("最近：")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Button {
          openRecent(item)
        } label: {
          Text(item.recent.title)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.accent)
        .lineLimit(1)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .layoutPriority(-1)
        .help(item.recent.title)
        .accessibilityLabel("打开「\(item.recent.title)」的完整转写")
        .runtimeAccessibilityIdentifier("settings.dictionary.harvest.recent.\(item.text)")
        if let timecode = item.recent.anchor.map({ MeetingClock.label($0) }) {
          Button {
            openRecent(item)
          } label: {
            Text(timecode)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
          .buttonStyle(.plain)
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.accent)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: true)
          .layoutPriority(1)
          .accessibilityLabel("回跳转写 \(timecode)")
          .runtimeAccessibilityIdentifier(
            "settings.dictionary.harvest.recent-time.\(item.text)")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func harvestActions(_ item: HarvestBoxItem, adopted: String) -> some View {
    TermHarvestActions(model: model, item: item, adopted: adopted)
  }

  private func ignoredHarvestRow(_ item: HarvestBoxItem) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(item.text)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(item.text)
        Spacer(minLength: .zero)
        Button("恢复") { model.harvestRestore(item.forms) }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .fixedSize()
          .padding(.trailing, -Tokens.V1.Space.sm)
          .accessibilityLabel("恢复「\(item.text)」")
          .runtimeAccessibilityIdentifier("settings.dictionary.harvest.restore.\(item.text)")
      }
      harvestRecentLine(item)
      if item.transcriptForms != [item.text] {
        Text("转写里写作：\(item.transcriptForms.joined(separator: "、"))")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier(
            "settings.dictionary.harvest.transcript.\(item.text).\(item.transcriptForms.joined(separator: "、"))"
          )
      }
    }
    // 没有勾选框，左边留出它的位置，字和候选行对齐。
    .padding(.leading, Tokens.V1.Size.checkBox + Tokens.V1.Space.xs)
    .modifier(DictionaryHarvestRowFrame())
    .runtimeAccessibilityIdentifier("settings.dictionary.harvest.row.\(item.text)")
  }

  private func adoptedForm(_ item: HarvestBoxItem) -> String {
    adoptedForms[item.id] ?? item.text
  }

  private func adoptedBinding(_ item: HarvestBoxItem) -> Binding<String> {
    Binding(
      get: { adoptedForm(item) },
      set: { adoptedForms[item.id] = $0 }
    )
  }

  private func harvestFormOptions(_ item: HarvestBoxItem) -> [String] {
    var options = [item.text]
    for form in item.transcriptForms where !options.contains(form) { options.append(form) }
    return options
  }

  private func openRecent(_ item: HarvestBoxItem) {
    onOpenRecent?(item.recent.directory, item.recent.anchor?.seconds)
  }

  private func harvestCheckbox(
    _ title: String, isSelected: Bool, isMixed: Bool = false,
    showsTitle: Bool = true, action: @escaping () -> Void
  ) -> some View {
    DictionarySelectionCheckbox(
      title: title, isSelected: isSelected, isMixed: isMixed,
      showsTitle: showsTitle, action: action)
  }

}

/// 候选行：左右和栏边距对齐，行间一条同宽的细线，不画卡片。
private struct DictionaryHarvestRowFrame: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(.vertical, Tokens.V1.Space.xs)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .bottom) {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
      .padding(.horizontal, Tokens.V1.Space.md)
  }
}

// MARK: - 词条卡片

private struct DictionaryWordCard: View {
  let word: String
  let isSelected: Bool
  let isSelecting: Bool
  let onSelect: () -> Void
  let isRecentlySaved: Bool
  let isArmedForDeletion: Bool
  let onEdit: () -> Void
  let onMove: (TermKind) -> Void
  let onArmDelete: () -> Void
  let onConfirmDelete: () -> Void
  let onDisarmDelete: () -> Void

  @State private var isHovering = false
  @State private var isHoveringEdit = false
  @State private var isHoveringDelete = false
  @FocusState private var focusedControl: RowControl?

  private enum RowControl { case edit, delete, select, move }

  /// 平时的透明度。正好为 0（或 0.001）时 Tab 会跳过这几颗按钮，键盘走不到，也就露不出来。
  private static let concealed = 0.01

  /// 编辑、删除和勾选框在悬停或键盘走到这一行时出现；平时透明但占位，不推动文字。
  private var isActive: Bool { isHovering || focusedControl != nil }

  /// 本名在前；称呼跟在后面一行写完，放不下就尾部截断（ui-polish D-19）。完整称呼在编辑入口里。
  private var entry: DictionaryEntry? { DictionaryEntry.parse(word) }

  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text(entry?.canonical ?? word)
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(entry?.canonical ?? word)
        .onTapGesture(count: 2, perform: onEdit)
      if let appellations = entry?.appellations, !appellations.isEmpty {
        Text("= \(appellations.joined(separator: "、"))")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .lineLimit(1)
          .truncationMode(.tail)
          .layoutPriority(-1)
          .onTapGesture(count: 2, perform: onEdit)
          .accessibilityLabel("称呼 \(appellations.joined(separator: "、"))")
      }
      Spacer(minLength: .zero)
      // 用 opacity 而不是 if:悬停按钮始终在布局树里,鼠标移入不会把卡片撑变形。
      // 间距 8、字号 12(2026-07-30 用户实测:原 spacing 2 / 10.5 号太挤,分不清也易误触)。
      HStack(spacing: Tokens.V1.Space.xs) {
        Menu("移到") {
          ForEach(TermKind.allCases.filter { $0 != .term }, id: \.self) { kind in
            Button(kind.rawValue) { onMove(kind) }
              .runtimeAccessibilityIdentifier("settings.dictionary.move.\(word).\(kind.rawValue)")
          }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .focused($focusedControl, equals: .move)
        .runtimeAccessibilityIdentifier("settings.dictionary.move.\(word)")
        Button(action: onEdit) {
          Image(systemName: "pencil")
            .foregroundStyle(isHoveringEdit ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
        }
        .focused($focusedControl, equals: .edit)
        .help("编辑")
        .onHover { isHoveringEdit = $0 }
        .accessibilityLabel("编辑「\(word)」")
        Button {
          if isArmedForDeletion {
            onConfirmDelete()
          } else {
            onArmDelete()
          }
        } label: {
          Image(systemName: isArmedForDeletion ? "trash.fill" : "trash")
            .foregroundStyle(
              isHoveringDelete || isArmedForDeletion ? Tokens.V1.Color.danger : Tokens.V1.Color.ink3
            )
        }
        .focused($focusedControl, equals: .delete)
        .help(isArmedForDeletion ? "再点一次确认删除" : "删除")
        .onHover { isHoveringDelete = $0 }
        .accessibilityLabel(isArmedForDeletion ? "确认删除「\(word)」" : "删除「\(word)」")
      }
      .buttonStyle(.plain)
      .font(Tokens.V1.Text.meta.font)
      .opacity(isSelecting ? 0 : isActive ? 1 : Self.concealed)
      .allowsHitTesting(isActive && !isSelecting)
      .accessibilityHidden(!isActive || isSelecting)
      DictionarySelectionCheckbox(
        title: "选择「\(word)」", isSelected: isSelected,
        showsTitle: false, action: onSelect
      )
      .focused($focusedControl, equals: .select)
      .runtimeAccessibilityIdentifier("settings.dictionary.select.\(word)")
      .opacity(isActive || isSelecting ? 1 : Self.concealed)
      .allowsHitTesting(isActive || isSelecting)
      .accessibilityHidden(!isActive && !isSelecting)
      .runtimeAccessibilityIdentifier(
        isActive || isSelecting
          ? "settings.dictionary.checkbox.visible.\(word)"
          : "settings.dictionary.checkbox.hidden.\(word)")
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity)
    .frame(height: Tokens.V1.Size.railItem.height)
    // 选中和刚保存同底，靠勾选框区分。
    .background(
      isRecentlySaved || isSelected
        ? Tokens.V1.Color.accentSoft : isActive ? Tokens.V1.Color.rowHover : .clear,
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
    )
    .contentShape(Rectangle())
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .onHover { hovering in
      isHovering = hovering
      if !hovering {
        onDisarmDelete()
      }
    }
    // 双击本名编辑；勾选框与行尾按钮不参与双击识别。
    .help("双击编辑")
    .accessibilityElement(children: .contain)
    .accessibilityLabel(entry?.canonical ?? word)
    // 勾选框随悬停显示，旁白用户仍能随时进入或退出选择态。
    .accessibilityAction(named: isSelected ? "取消选择" : "选择", onSelect)
    .runtimeAccessibilityIdentifier("settings.dictionary.word.\(word)")
  }
}

/// 新增与改名共用的输入卡片:回车或失焦即提交,Esc 取消,内容为空视作取消。
private struct DictionaryWordEditorCard: View {
  let initialText: String
  let placeholder: String
  let focusValue: DictionaryPane.EditorFocus
  let focus: FocusState<DictionaryPane.EditorFocus?>.Binding
  let onCommit: (String) -> Void
  let onCancel: () -> Void

  @State private var draft: String
  /// 回车提交后视图随即消失,失焦回调会再来一次;没有这道闸就会提交两次。
  @State private var hasSettled = false

  init(
    initialText: String,
    placeholder: String,
    focusValue: DictionaryPane.EditorFocus,
    focus: FocusState<DictionaryPane.EditorFocus?>.Binding,
    onCommit: @escaping (String) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.initialText = initialText
    self.placeholder = placeholder
    self.focusValue = focusValue
    self.focus = focus
    self.onCommit = onCommit
    self.onCancel = onCancel
    _draft = State(initialValue: initialText)
  }

  var body: some View {
    TextField(placeholder, text: $draft)
      .textFieldStyle(.plain)
      .font(Tokens.V1.Text.body.font)
      .focused(focus, equals: focusValue)
      .onSubmit { settle() }
      // 焦点被收走(点空白/切到别处)= 提交:失焦不能不了了之,这是"存没存"焦虑的根源。
      .onChange(of: focus.wrappedValue) { _, current in
        if current != focusValue {
          settle()
        }
      }
      .onFieldEscape { cancel() }
      .onAppear { focus.wrappedValue = focusValue }
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(maxWidth: .infinity)
      .frame(height: Tokens.V1.Size.control)
      .modifier(V1FormSurface(focused: focus.wrappedValue == focusValue))
      // 和词条行同高同宽，进出编辑时列表不动。
      .frame(height: Tokens.V1.Size.railItem.height)
      .accessibilityLabel(initialText.isEmpty ? "新词" : "编辑「\(initialText)」")
  }

  private func settle() {
    guard !hasSettled else { return }
    hasSettled = true
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      onCancel()
    } else {
      onCommit(trimmed)
    }
  }

  private func cancel() {
    guard !hasSettled else { return }
    hasSettled = true
    onCancel()
  }
}

// MARK: - 状态

/// 词典页的状态与落盘。
///
/// 每次写入之后都从磁盘回读一遍:`DictionaryStore` 会做去空行、去重、保序,
/// 界面直接显示回读结果,才不会出现「界面上有两个示例产品、文件里只有一个」。
@MainActor
final class DictionaryPaneModel: ObservableObject {
  let outbound: OutboundNames
  private let todoStore: TodoStore?
  @Published private(set) var owners: [TermOwner] = []
  private var rosterObserver: AnyCancellable?
  private var writing = false
  private var receiptTimer: Task<Void, Never>?
  @Published private(set) var roster = Roster()
  @Published private(set) var returned: [String] = []
  @Published private(set) var rosterFailure: RosterStore.Failure?
  @Published private(set) var receipt: (value: TermReceipt, text: String)?
  @Published var sortDraft: TermSortDraft?
  @Published private(set) var words: [String] = []
  @Published private(set) var isLoading = false
  private var reloadTask: Task<Void, Never>?
  @Published private(set) var editingWord: String?
  @Published private(set) var isAddingWord = false
  @Published private(set) var addingSessionID = 0
  @Published var query = ""
  @Published private(set) var writeErrorMessage: String?
  @Published private(set) var readErrorMessage: String?
  /// 读失败时 words 可能是空表或旧快照，不可据此覆盖词典。
  var canEdit: Bool { !isLoading && readErrorMessage == nil }
  /// 搜索回车或加词撞到已有词时的就地反馈,不是失败横幅。
  @Published private(set) var searchHint: String?
  /// 两段式删除的武装词:悬停离开或 5 秒后复位。
  @Published private(set) var armedDeletionWord: String?
  /// 刚保存成功的词:对应卡片闪一下青色作回执,时长与字段级「已保存」共用一个常量。
  @Published private(set) var recentlySaved: String?
  /// 收割箱三段。组头和角标只数 `actionable`。
  @Published private(set) var harvest = HarvestBoxSections.empty

  var actionableHarvestCount: Int { harvest.actionable.count }

  /// internal:壳里的设置页要把同一个 store 交给词典分区,不另开一个。
  let store: DictionaryStore
  private let meetingStore: MeetingStore
  let harvestIgnoreStore: HarvestIgnoreStore
  private var flashTask: Task<Void, Never>?
  private var deleteArmTask: Task<Void, Never>?

  init(
    store: DictionaryStore,
    meetingStore: MeetingStore = MeetingStore(),
    harvestIgnoreStore: HarvestIgnoreStore = HarvestIgnoreStore(),
    rosterStore: RosterStore = .shared, todoStore: TodoStore? = nil
  ) {
    self.todoStore = todoStore
    outbound = OutboundNames(dictionary: store, roster: rosterStore)
    self.store = store
    self.meetingStore = meetingStore
    self.harvestIgnoreStore = harvestIgnoreStore
    // 名册其他页改名、加叫法时，常驻的候选角标也要跟着变。
    rosterObserver = NotificationCenter.default.publisher(for: RosterStore.didChange)
      .sink { @Sendable [weak self] _ in
        Task { @MainActor in
          guard let self, self.sortDraft == nil, !self.writing else { return }
          self.reload()
        }
      }
    // 首帧只安排读取；会议枚举与纪要解码不占主线程。
    reload()
  }

  private var fileURL: URL { store.dictionaryFileURL }

  var fileLabel: String {
    let path = fileURL.path
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
  }

  /// 搜索同时匹配本名与称呼:名册行存在之后,按称呼去找那个人才是最自然的动作
  /// (会上听到「老张」→ 搜「老张」应当命中 `张三=三儿,老张` 这张卡片)。
  /// 只比整行的话会一无所获,回车还会顺手新增一个重复的纯词行。
  var visibleWords: [String] {
    let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !keyword.isEmpty else { return words }
    return words.filter { DictionarySettingsView.matches($0, keyword: keyword) }
  }

  func reload(flashing saved: String? = nil) {
    guard !writing else { return }
    reloadTask?.cancel()
    isLoading = true
    let outbound = outbound
    let previousWords = words
    let store = store
    let meetingStore = meetingStore
    let todoStore = todoStore
    let ignoreStore = harvestIgnoreStore
    reloadTask = Task { [weak self] in
      let snapshot = await Task.detached(priority: .userInitiated) {
        var loadedWords = previousWords
        var readFailure: String?
        var failure: RosterStore.Failure?
        var list = Roster()
        var returnedLines: [String] = []
        // 启动、切页、进词典页都经过这里。没有冲突副本时只列一次目录。
        store.mergeConflictCopies()
        ignoreStore.mergeConflictCopies()
        do {
          (list, loadedWords, returnedLines) = try outbound.snapshot()
        } catch let error as RosterStore.Failure {
          failure = error
          readFailure = "名册读不出来：\(RosterPageModel.reason(error))。"
        } catch CocoaError.fileReadInapplicableStringEncoding, CocoaError.fileReadCorruptFile {
          readFailure = "词典文件无法读取，请另存为 UTF-8 文本后重试。"
        } catch {
          readFailure = "读取词典文件失败：\(FailureReason.text(of: error, what: "读词典", other: "无法读取词典文件"))"
        }
        var known = (loadedWords + returnedLines).compactMap(DictionaryEntry.parse).flatMap(\.allSpokenForms)
        // 和客户、项目页一样，会议和待办上用过的也在名单里。复用聚合候选要读的会议。
        let meetings = meetingStore.listMeetings()
        var owners = list.owners
        var seen = Set(owners)
        func include(_ client: String?, _ project: String?) {
          let client = MeetingTag.clean(client)
          if let client, seen.insert(.tag(.client(client))).inserted {
            owners.append(.tag(.client(client)))
          }
          if let project = MeetingTag.clean(project) {
            let owner = TermOwner.tag(.project(project, client: client))
            if seen.insert(owner).inserted { owners.append(owner) }
          }
        }
        for record in meetings { include(record.metadata.client, record.metadata.project) }
        if let todoStore, let todos = try? todoStore.load().state.todos {
          for todo in todos where todo.removedAt == nil { include(todo.client, todo.project) }
        }
        for owner in owners {
          guard let details = list.details(owner) else { continue }
          if !details.name.isEmpty { known.append(details.name) }
          known += details.aliases
        }
        let ignored = (try? ignoreStore.load()) ?? []
        let sources = meetings.flatMap { record -> [HarvestSourceCandidate] in
          guard let data = try? Data(contentsOf: record.paths.minutesStructured),
            let document = try? StructuredArtifactCodec.decode(
              MeetingMinutesDocument.self, from: data),
            let candidates = document.unknownProperNouns
          else { return [] }
          let meeting = HarvestMeetingRef(
            directory: record.paths.directory,
            title: record.metadata.title,
            startedAt: record.metadata.startedAt
          )
          return candidates.map { candidate in
            HarvestSourceCandidate(
              text: candidate.text,
              variants: candidate.variants ?? [],
              count: candidate.count,
              anchor: candidate.anchor,
              meeting: meeting
            )
          }
        }
        return (
          loadedWords, readFailure,
          HarvestAggregator.aggregate(
            sources: sources, rosterForms: known, ignored: ignored),
          list, returnedLines, failure, owners
        )
      }.value
      // A superseded read must never replace a newer edit/reload.
      guard !Task.isCancelled, let self else { return }
      words = snapshot.0
      readErrorMessage = snapshot.1
      harvest = snapshot.2
      roster = snapshot.3
      returned = snapshot.4
      rosterFailure = snapshot.5
      owners = snapshot.6
      isLoading = false
      if receipt != nil, receiptTimer == nil {
        receiptTimer = Task { [weak self] in
          try? await Task.sleep(for: .seconds(10))
          guard !Task.isCancelled else { return }
          self?.receipt = nil
        }
      }
      if writeErrorMessage == nil, let saved, words.contains(saved) { flash(saved) }
    }
  }

  func dismissWriteError() {
    writeErrorMessage = nil
  }

  func clearSearchHint() {
    searchHint = nil
  }

  func armDeletion(_ word: String) {
    deleteArmTask?.cancel()
    armedDeletionWord = word
    deleteArmTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(5))
      guard !Task.isCancelled else { return }
      if armedDeletionWord == word {
        armedDeletionWord = nil
      }
    }
  }

  func disarmDeletion() {
    deleteArmTask?.cancel()
    deleteArmTask = nil
    armedDeletionWord = nil
  }

  func beginAdding() {
    disarmDeletion()
    editingWord = nil
    addingSessionID += 1
    isAddingWord = true
  }

  func cancelAdding() {
    isAddingWord = false
  }

  func beginEditing(_ word: String) {
    disarmDeletion()
    isAddingWord = false
    editingWord = word
  }

  func cancelEditing() {
    editingWord = nil
  }

  /// 新词插在最前:刚加的词要立刻看得见,不用在几十个词里找。
  /// 已有同名主体时不写盘,与搜索回车共用「这个词已在词典里」口径。
  func commitNewWord(_ word: String) {
    isAddingWord = false
    if let existing = existingWord(matching: word) {
      searchHint = Self.existingWordHint
      flash(existing)
      return
    }
    addWords([word], flashing: word)
  }

  func commitEdit(of original: String, to newValue: String) {
    editingWord = nil
    guard newValue != original else { return }
    persist(flashing: newValue) { DictionaryStore.replacing(original, with: newValue, in: $0) }
  }

  func confirmRemove(_ word: String) {
    confirmRemove([word])
  }

  func confirmRemove(_ selected: [String]) {
    disarmDeletion()
    let removing = Set(selected)
    persist(flashing: nil) { $0.filter { !removing.contains($0) } }
  }

  /// 搜索框回车:没有匹配 → 直接把搜索词加进词典;已有完全一致的词 → 闪那个词;
  /// 只有模糊命中时给「已有相似词」反馈,不再静默 return。
  func addFromSearch() {
    let candidate = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !candidate.isEmpty else { return }
    if let existing = existingWord(matching: candidate) {
      query = ""
      searchHint = Self.existingWordHint
      flash(existing)
      return
    }
    guard visibleWords.isEmpty else {
      searchHint = Self.similarWordHint
      return
    }
    query = ""
    addWords([candidate], flashing: candidate)
  }

  private static let existingWordHint = "这个词已在词典里"
  private static let similarWordHint = "已有相似词，可直接编辑"

  private func existingWord(matching candidate: String) -> String? {
    Self.existingWord(matching: candidate, in: words)
  }

  nonisolated private static func existingWord(matching candidate: String, in words: [String]) -> String? {
    let candidateCanonical = DictionaryEntry.parse(candidate)?.canonical ?? candidate
    return words.first { line in
      let canonical = DictionaryEntry.parse(line)?.canonical ?? line
      return canonical.caseInsensitiveCompare(candidateCanonical) == .orderedSame
    }
  }

  private func addWords(_ added: [String], flashing saved: String?) {
    persist(flashing: saved) { words in
      added.filter { Self.existingWord(matching: $0, in: words) == nil } + words
    }
  }

  /// `change` 只描述这一次的增删改，套用在盘上当前的词典上。页面里的 `words` 可能是同步换进新词之前的旧表。
  private func persist(flashing saved: String?, _ change: @escaping @Sendable ([String]) -> [String]) {
    write(flashing: saved, dictionaryOnly: true) { names in
      try names.editTerms(adding: saved.map { [$0] } ?? [], change)
      return nil
    }
  }

  /// 写入期间挡住第二次点击和自己触发的名单通知，写完统一回读。
  private func write(
    flashing saved: String? = nil, dictionaryOnly: Bool = false,
    operation: @escaping @Sendable (OutboundNames) throws -> (TermReceipt, String)?
  ) {
    guard canEdit else { return }
    writing = true
    isLoading = true
    let outbound = outbound
    Task {
      do {
        let result = try await Task.detached(priority: .userInitiated) { try operation(outbound) }.value
        writeErrorMessage = nil
        sortDraft = nil
        receiptTimer?.cancel()
        receiptTimer = nil
        receipt = nil
        if let (value, text) = result {
          if !value.skipped.isEmpty {
            let names = value.skipped.map { "「\(DictionaryEntry.parse($0)?.canonical ?? $0)」" }.joined()
            writeErrorMessage = "\(names)已被同步更改或有同名词条，没移走。"
          }
          if !text.isEmpty {
            receipt = (value, text)
          }
        }
      } catch let error as RosterMergeConsent.Changed {
        writeErrorMessage = error.localizedDescription
      } catch {
        if dictionaryOnly && !(error is RosterStore.Failure) {
          writeErrorMessage = "写入词典文件失败：\(FailureReason.text(of: error, what: "写词典", other: "无法写入词典文件"))"
        } else {
          writeErrorMessage = "没存上：\(RosterPageModel.reason(error))"
        }
      }
      writing = false
      reload(flashing: saved)
    }
  }

  func undo() {
    guard let value = receipt?.value else { return }
    write { names in
      try names.undo(value)
      return nil
    }
  }

  func resolve(_ line: String, keep: Bool) {
    write { names in
      try names.resolve(line, keep: keep)
      return nil
    }
  }

  func beginSorting(line: String? = nil, kind: TermKind = .term) {
    guard canEdit, !words.isEmpty, editingWord == nil, !isAddingWord else { return }
    disarmDeletion()
    writeErrorMessage = nil
    sortDraft = TermSortDraft(lines: words, roster: roster, owners: owners, focus: line)
    if let line { choose(kind, for: line) }
  }

  func choose(_ kind: TermKind, for line: String) {
    sortDraft?.choose(kind, for: line)
  }

  func discardSort() {
    sortDraft = nil
    reload()
  }

  func submitMoves() {
    guard canEdit, let draft = sortDraft, draft.canSubmit else { return }
    let moves = draft.lines.compactMap { draft.moves[$0] }
    if let next = moves.first(where: { $0.decision == nil && $0.needsConfirmation(in: draft.roster) }) {
      sortDraft?.confirming = next
      return
    }
    let expected = draft.roster
    write { names in
      let value = try names.move(moves, expected: expected)
      let moved = moves.count - value.skipped.count
      return (value, moved > 0 ? "已移走 \(moved) 个" : "")
    }
  }

  func decide(_ decision: TermDecision?) {
    guard let move = sortDraft?.confirming else { return }
    sortDraft?.confirming = nil
    guard let decision else {
      choose(.term, for: move.line)
      return
    }
    sortDraft?.moves[move.line]?.decision = decision
    // 系统确认框收起后再呈现下一条，避免本次关闭把下一条一起关掉。
    DispatchQueue.main.async { [weak self] in self?.submitMoves() }
  }

  private func flash(_ word: String) {
    flashTask?.cancel()
    recentlySaved = word
    flashTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(SavedFlashLabel.flashDuration))
      guard !Task.isCancelled else { return }
      self?.recentlySaved = nil
    }
  }

  // MARK: - 收割箱(08-17 #4)

  /// 刷新依然读取外部编辑，但在后台完成。
  func reloadHarvest() { reload() }

  func harvestAcceptAll(
    _ candidates: [String], as kind: TermKind = .term, into owner: TermOwner? = nil, term: String? = nil
  ) {
    guard !candidates.isEmpty else { return }
    let expected = roster
    let target = owner.flatMap { roster.details($0)?.name } ?? term.flatMap { DictionaryEntry.parse($0)?.canonical }
    let summary = candidates.count == 1 ? candidates[0] : "\(candidates.count) 个"
    let text = target.map { "已并入「\($0)」：\(summary)" } ?? "已收成\(kind.rawValue)：\(summary)"
    let flash = kind == .term && candidates.count == 1 && term == nil ? candidates.first : nil
    write(flashing: flash, dictionaryOnly: kind == .term) { names in
      let value = try names.accept(candidates, as: kind, into: owner, term: term, expected: expected)
      return (value, text)
    }
  }

  func harvestIgnoreAll(_ candidates: [String]) {
    guard !isLoading else { return }
    do {
      try harvestIgnoreStore.ignoreAll(candidates)
      writeErrorMessage = nil
    } catch {
      writeErrorMessage = "写入收割忽略表失败：\(FailureReason.text(of: error, what: "写忽略表", other: "无法写入忽略表"))"
    }
    reloadHarvest()
  }

  func harvestMerge(_ word: String, into canonical: String) {
    guard let line = words.first(where: { DictionaryEntry.parse($0)?.canonical == canonical }) else { return }
    harvestAcceptAll([word], term: line)
  }

  /// 忽略:进忽略表,不碰词典,也不回写任何会议的 minutes.json。
  func harvestIgnore(_ forms: [String]) {
    guard !isLoading else { return }
    do {
      try harvestIgnoreStore.ignoreAll(forms)
      writeErrorMessage = nil
    } catch {
      writeErrorMessage = "写入收割忽略表失败：\(FailureReason.text(of: error, what: "写忽略表", other: "无法写入忽略表"))"
    }
    reloadHarvest()
  }

  /// 从忽略表删掉这个候选的全部写法。不改词典，也不改任何 minutes.json。
  func harvestRestore(_ forms: [String]) {
    guard !isLoading else { return }
    do {
      try harvestIgnoreStore.removeAll(forms)
      writeErrorMessage = nil
    } catch {
      writeErrorMessage = "写入收割忽略表失败：\(FailureReason.text(of: error, what: "写忽略表", other: "无法写入忽略表"))"
    }
    reloadHarvest()
  }
}

private struct DictionarySelectionCheckbox: View {
  let title: String
  let isSelected: Bool
  var isMixed = false
  var showsTitle = true
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.xs) {
        ZStack {
          RoundedRectangle(cornerRadius: Tokens.V1.Radius.xs)
            .fill(isSelected || isMixed ? Tokens.V1.Color.accent : Tokens.V1.Color.raised)
            .overlay {
              RoundedRectangle(cornerRadius: Tokens.V1.Radius.xs)
                .strokeBorder(
                  Tokens.V1.Color.controlRule, lineWidth: Tokens.V1.Size.controlRuleWidth)
            }
          if isSelected || isMixed {
            Image(systemName: isMixed ? "minus" : "checkmark")
              .font(.system(size: Tokens.V1.Space.sm - Tokens.V1.Space.s3xs, weight: .bold))
              .foregroundStyle(Tokens.V1.Color.accentInk)
          }
        }
        .frame(width: Tokens.V1.Size.checkBox, height: Tokens.V1.Size.checkBox)
        if showsTitle { Text(title).font(Tokens.V1.Text.meta.font) }
      }
      .foregroundStyle(Tokens.V1.Color.ink2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .accessibilityLabel(title)
    .accessibilityValue(isMixed ? "部分选中" : isSelected ? "已选中" : "未选中")
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }
}

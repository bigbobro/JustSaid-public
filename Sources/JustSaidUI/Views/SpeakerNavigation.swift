import AppKit
import Combine
import JustSaidCore
import SwiftUI

/// 跟核对栏同一次访问。查看项不进入原始标签的编辑链路。
@MainActor @Observable
final class SpeakerNavigation {
  let viewing: String?
  let pickedLabel: String?
  let pick = UUID()
  /// 核对栏和登记选段轮流用同一份：选中哪段、正文亮哪句、在播哪段。
  let listening = ListenPick()
  var query = ""
  var peopleOpen = false
  var registration = false
  // 只有当前挂载的登记面板持有发送目标，不在导航里保存面板或选择。
  @ObservationIgnored weak var enrollmentEscape: PassthroughSubject<Void, Never>?
  var focusRegistration = false
  var listOffset: CGFloat = 0
  var focusSearch = false
  var focusList = 0
  /// 要弹选人菜单的段。名字按钮只有选中的段有，画出来以后由它自己弹。
  var asking: String?
  /// 从右栏改人、还没存好的段。没存上时原因写在它下面。
  var edited: String?
  /// 刚从右栏改好的段。它走了列表就空的话，焦点回搜索框。
  var moved: String?

  init(viewing: String? = nil, pickedLabel: String? = nil) {
    self.viewing = viewing
    self.pickedLabel = pickedLabel
  }

  /// 换到别的地方看，这份选中不再对得上。
  func leaveLines() {
    listening.clear()
    asking = nil
    edited = nil
    moved = nil
  }
}

/// 名单和正文都在名字左边标记正在核对的人，侧线不占点击区域。
struct SpeakerReviewEdge: View {
  let selected: Bool

  var body: some View {
    if selected {
      Rectangle().fill(Tokens.V1.Color.accent)
        .frame(width: Tokens.V1.Size.selectionEdge, height: Tokens.V1.Space.lg)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

struct SpeakerViewingRow: View {
  let name: String
  let count: Int
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(name)
          .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
          .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink)
          .lineLimit(1)
        Text("查看").fixedSize()
        Spacer()
        Text("\(count) 段").monospacedDigit()
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.quietInk)
    }
    .buttonStyle(V1SecondaryPanelRowStyle(selected: selected))
    .overlay(alignment: .leading) { SpeakerReviewEdge(selected: selected) }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier("transcript.review.view.\(name)", probeLabel: selected ? "selected" : nil)
  }
}

/// 列表由核对栏负责滚动，矮窗时和名单共用滚动区。
///
/// 换一段时外面的整页要重画好几遍，比过这几样没变就不跟着重算，几百段也一样快。
/// 从 `model` 里读、又影响画面的，要先由外面读好传进来，否则变了也不重画。
struct SpeakerPlaybackLines: View, Equatable {
  let lines: [TranscriptSpeechLine]
  /// 正在看谁。一段里有几个人时，只有这个人的字是正文的颜色。
  let speaker: String?
  /// 还有别的组也叫这个名字，要写出编号。
  let sharesName: Bool
  let canEdit: Bool
  let isBatchSelecting: Bool
  /// 刚改的那段没存上的原因。
  let error: String?
  let permissions: OriginalQuoteLinePermissions
  let exclusions: ExclusionPolicy
  let model: MeetingLibraryModel
  let item: MeetingLibraryItem
  let revision: Int
  let navigation: SpeakerNavigation
  let look: (TranscriptSpeechLine) -> Void
  let menu: (TranscriptSpeechLine) -> TranscriptLineMenu
  @Environment(\.originalQuoteContext) private var context
  @Environment(\.meetingClockUsesHours) private var usesHours
  var proxy: ScrollViewProxy?

  nonisolated static func == (old: Self, new: Self) -> Bool {
    old.lines == new.lines && old.speaker == new.speaker && old.sharesName == new.sharesName
      && old.canEdit == new.canEdit && old.isBatchSelecting == new.isBatchSelecting && old.error == new.error
      && old.permissions == new.permissions && old.exclusions == new.exclusions
      && old.item.id == new.item.id && old.item.transcriptFingerprint == new.item.transcriptFingerprint
      && old.revision == new.revision && old.navigation === new.navigation
  }

  private struct Speech: Identifiable {
    let line: TranscriptSpeechLine
    var id: String { line.overrideKey }
  }

  private var query: String { navigation.query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var results: [TranscriptSpeechLine] {
    let query = query
    return query.isEmpty ? lines : lines.filter { $0.text.localizedCaseInsensitiveContains(query) }
  }

  private var isCurrent: Bool {
    model.isCurrentTranscriptUIContext(for: item, revision: revision)
      && item.transcriptFingerprint != nil && model.selectedItem?.transcriptFingerprint == item.transcriptFingerprint
  }

  private var name: String { speaker.flatMap { $0.isEmpty ? nil : $0 } ?? "其他人" }

  func scrolling(_ proxy: ScrollViewProxy) -> Self {
    var copy = self
    copy.proxy = proxy
    return copy
  }

  var body: some View {
    let matches = results.map(Speech.init)
    let actions = actions
    let playback = context?.playback
    return VStack(alignment: .leading, spacing: .zero) {
      if matches.isEmpty {
        Text(lines.isEmpty ? "没有发言" : "没有匹配的原话")
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
          .padding(Tokens.V1.Space.xs)
      }
      ListenList(
        items: matches, query: query, pick: navigation.listening, actions: actions, focusRequest: navigation.focusList,
        scrolls: proxy, onEmptied: { if $0 == navigation.moved { navigation.focusSearch.toggle() } }
      ) { speech, isCursor, focus in
        row(speech, actions, isCursor: isCursor, focus: focus)
      }
    }
    .padding(.horizontal, Tokens.V1.Space.xs)
    .padding(.bottom, Tokens.V1.Space.xs)
    .onReceive(
      playback.map { $0.$singleLineKey.combineLatest($0.$wantsPlayback).eraseToAnyPublisher() }
        ?? Empty().eraseToAnyPublisher()
    ) { key, isWanted in
      navigation.listening.playing = isWanted ? key : nil
    }
    .onDisappear { playback?.stopSingle() }
  }

  private var actions: ListenActions<Speech> {
    ListenActions(
      isEnabled: { isCurrent && !model.isTranscriptBatchSelecting },
      lineKey: { $0.line.overrideKey },
      look: { speech in
        if let edited = navigation.edited, edited != speech.id {
          navigation.edited = nil
          if model.speakerNameError != nil { model.speakerNameError = nil }
        }
        look(speech.line)
      },
      play: { context?.listen($0.line, single: true) },
      stop: { context?.playback.stopSingle() },
      blocked: { blocked($0.line) },
      enter: { if canEdit { navigation.asking = $0.id } },
      words: { $0.line.text })
  }

  private func blocked(_ line: TranscriptSpeechLine) -> String? {
    if isBatchSelecting { return "选段时不能回听" }
    guard let context, context.hasAudio else { return "没有可用录音" }
    guard let seconds = TranscriptAnchor(timecode: line.timestamp).seconds else { return "这段没有可回听的录音范围" }
    if permissions.canListenToLine(at: seconds) { return nil }
    if let end = context.recordedDuration, seconds >= end { return "已到录音结尾" }
    if exclusions.isExcluded(line: line) { return "不进纪要的段不能回听" }
    return "这段没有可回听的录音范围"
  }

  private func row(
    _ speech: Speech, _ actions: ListenActions<Speech>, isCursor: Bool, focus: @escaping () -> Void
  ) -> some View {
    let line = speech.line
    let excluded = exclusions.isExcluded(line: line)
    let places = speaker.map(line.places) ?? []
    let spoken = [
      name, MeetingClock.spoken(timecode: line.timestamp), excluded ? "不进纪要" : nil, line.text,
    ].compactMap { $0 }.joined(separator: "，")
    return ListenRow(
      item: speech,
      look: .init(
        identifier: "transcript.review.row.\(line.index)",
        time: MeetingClock.label(timecode: line.timestamp, usesHours: usesHours), spoken: spoken,
        text: reading(line, isPlain: excluded), enterTitle: canEdit ? "改发言人" : nil),
      pick: navigation.listening, actions: actions, isCursor: isCursor, focus: focus,
      menu: { addCopy in
        let content = NSMenu()
        if canEdit {
          let choices = menu(line)
          choices.addExclusion(to: content)
          ask(choices, places: places, in: content)
          choices.addClearUnusable(to: content)
          content.addItem(.separator())
        }
        addCopy(content)
        return content
      },
      leading: { EmptyView() },
      trailing: { isSelected in
        HStack(spacing: Tokens.V1.Space.xs) {
          if excluded { Text("不进纪要").foregroundStyle(Tokens.V1.Color.ink3).fixedSize() }
          person(line, places: places, isSelected: isSelected, focus: focus)
        }
        .font(Tokens.V1.Text.meta.font)
      },
      below: {
        if navigation.edited == speech.id, let error {
          Text(error)
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("transcript.review.error", probeLabel: error)
        }
      })
  }

  /// 整段都在，别人说的几个字变淡。只有一个人说的、已经排除的，照原样。
  private func reading(_ line: TranscriptSpeechLine, isPlain: Bool) -> NSAttributedString {
    let font = NSFont.systemFont(ofSize: Tokens.V1.Text.body.size)
    func part(_ text: String, _ color: Color) -> NSAttributedString {
      NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(color)])
    }
    let segments = line.segments
    guard let speaker, !isPlain, segments.count > 1 else {
      return part(line.text, isPlain ? Tokens.V1.Color.ink3 : Tokens.V1.Color.content)
    }
    return segments.reduce(into: NSMutableAttributedString()) { text, segment in
      text.append(part(segment.text, segment.speaker == speaker ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3))
    }
  }

  /// 名字只在选中的那段出现。没选中时也按它的大小留位，选中才不会把下面的段往下推。
  @ViewBuilder
  private func person(
    _ line: TranscriptSpeechLine, places: [TranscriptWords], isSelected: Bool, focus: @escaping () -> Void
  ) -> some View {
    let label = sharesName ? line.speakerNow(in: places.first?.range)?.label.flatMap { $0 == name ? nil : $0 } : nil
    let title = label.map { "\(name)（\($0)）" } ?? name
    let text = HStack(spacing: Tokens.V1.Space.s2xs) {
      Text(title).font(Tokens.V1.Text.label.font).fixedSize(horizontal: false, vertical: true)
      if canEdit { Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font) }
    }
    if isSelected, canEdit {
      SpeakerNameButton(key: line.overrideKey, navigation: navigation) {
        text
      } menu: {
        let content = NSMenu()
        ask(menu(line), places: places, in: content)
        return content
      } focus: {
        focus()
      }
      .foregroundStyle(Tokens.V1.Color.accent)
      .runtimeAccessibilityIdentifier("transcript.review.name", probeLabel: title)
    } else if isSelected {
      text.foregroundStyle(Tokens.V1.Color.ink3)
        .runtimeAccessibilityIdentifier("transcript.review.name", probeLabel: title)
    } else {
      text.hidden().overlay(alignment: .trailing) {
        if let label {
          Text(label).foregroundStyle(Tokens.V1.Color.ink3).fixedSize()
            .runtimeAccessibilityIdentifier("transcript.review.label.\(line.index)", probeLabel: label)
        }
      }
    }
  }

  /// 和正文的菜单一样：这段只有他说话改整段，说了一处只改那几个字，说了几处请到正文里改。
  private func ask(_ choices: TranscriptLineMenu, places: [TranscriptWords], in menu: NSMenu) {
    if places.count > 1 {
      menu.addInformation("\(name)在这段里说了 \(places.count) 处，请在正文里改")
    } else if let words = places.first {
      choices.addQuestion(about: words, to: menu)
    } else {
      choices.addQuestion(turn: nil, to: menu)
    }
  }
}

/// 点它、在列表里按回车、读屏选「改发言人」，都从这里弹系统菜单。
struct SpeakerNameButton<Label: View>: View {
  let key: String
  let navigation: SpeakerNavigation
  @ViewBuilder let label: () -> Label
  let menu: () -> NSMenu
  let focus: () -> Void
  @State private var anchor = Anchor()

  @MainActor
  private final class Anchor {
    weak var view: NSView?
  }

  private struct AnchorView: NSViewRepresentable {
    let anchor: Anchor
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
  }

  var body: some View {
    // 不用 `Button`：它一出现整页要多算一遍，换一段会慢。读屏和焦点本来就归整行。
    label()
      .contentShape(Rectangle())
      .onTapGesture {
        focus()
        navigation.asking = key
      }
      .background(AnchorView(anchor: anchor))
      .onChange(of: navigation.asking, initial: true) { _, asking in
        guard asking == key else { return }
        navigation.asking = nil
        // 菜单跟到关上才返回，不能在界面更新里弹。也不能放进主队列的块：菜单开着时主队列会一直停住，
        // 回听进度、录音和出纪要都等着它关。
        RunLoop.main.perform { [anchor] in
          // Safety invariant: 主运行循环的块只在主线程上执行。
          MainActor.assumeIsolated {
            guard let view = anchor.view, view.window != nil else { return }
            SpeakerNameMenu.present(menu(), view)
          }
        }
      }
  }
}

/// 验证程序换掉它，接住菜单而不真的弹出来。
@MainActor
enum SpeakerNameMenu {
  static var present: (NSMenu, NSView) -> Void = { menu, view in
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY : 0), in: view)
  }
}

/// 表头和逐段列表常驻同一个核对栏。名单展开只暂时盖住列表，不重建滚动视图。
struct SpeakerReviewPanel<Roster: View, Suggestion: View>: View {
  @Bindable var navigation: SpeakerNavigation
  let name: String?
  let label: String?
  let sharedCount: Int
  let originalCount: Int
  let moved: Int
  let canRegister: Bool
  let lines: SpeakerPlaybackLines
  let showDetails: (_ registration: Bool) -> Void
  @ViewBuilder let roster: () -> Roster
  @ViewBuilder let suggestion: () -> Suggestion
  @State private var position = ScrollPosition()
  @State private var offset: CGFloat = 0
  @FocusState private var searching: Bool
  @FocusState private var registerFocused: Bool

  private var title: String {
    guard let name else { return "选择发言人" }
    let display = label.map { $0 == name ? name : "\(name)（\($0)）" } ?? name
    return sharedCount > 1 ? display : "\(display) · \(lines.lines.count) 段"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Button {
          navigation.peopleOpen.toggle()
        } label: {
          V1PopupLabel(value: title, symbol: navigation.peopleOpen ? "chevron.up" : "chevron.down")
            .modifier(V1FormSurface())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按发言人查看，" + title)
        .runtimeAccessibilityIdentifier("transcript.review.people", probeLabel: title)
        if canRegister {
          Button("登记声音") { showDetails(true) }
            .buttonStyle(.v1Outline).fixedSize()
            .focusable(true, interactions: .edit)
            .focused($registerFocused)
            .onAppear {
              if navigation.focusRegistration {
                navigation.focusRegistration = false
                registerFocused = true
              }
            }
            .runtimeAccessibilityIdentifier("transcript.review.register", probeLabel: registerFocused ? "focused" : nil)
        }
      }
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.top, Tokens.V1.Space.sm)
      if name != nil {
        HStack(spacing: Tokens.V1.Space.xs) {
          HStack(spacing: Tokens.V1.Space.xs) {
            Image(systemName: "magnifyingglass")
              .font(Tokens.V1.Text.label.font)
              .foregroundStyle(Tokens.V1.Color.quietInk)
              .accessibilityHidden(true)
            TextField("搜索原话", text: $navigation.query)
              .textFieldStyle(.plain)
              .font(Tokens.V1.Text.label.font.weight(.regular))
              .foregroundStyle(Tokens.V1.Color.ink)
              .focused($searching)
              .onFieldEscape { navigation.query = ""; searching = false }
              .runtimeAccessibilityIdentifier("transcript.review.search")
            if !navigation.query.isEmpty {
              Text("\(lines.results.count) 段")
                .font(Tokens.V1.Text.meta.font.monospacedDigit())
                .foregroundStyle(Tokens.V1.Color.quietInk)
                .fixedSize()
              Button { navigation.query = "" } label: {
                Image(systemName: "xmark.circle.fill").font(Tokens.V1.Text.meta.font)
              }
              .buttonStyle(IconHoverButtonStyle(base: Tokens.V1.Color.ink4, hover: Tokens.V1.Color.ink2))
              .accessibilityLabel("清除搜索")
            }
          }
          .padding(.horizontal, Tokens.V1.Space.sm)
          .frame(height: Tokens.V1.Size.control)
          .modifier(V1FormSurface(focused: searching))
          if label != nil {
            Button("更多") { showDetails(false) }
              .buttonStyle(.v1Quiet).fixedSize()
              .runtimeAccessibilityIdentifier("transcript.review.more")
          }
        }
        .padding(.top, Tokens.V1.Space.xs)
        .padding(.horizontal, Tokens.V1.Space.md)
        .onChange(of: navigation.focusSearch) { _, _ in searching = true }
        .onChange(of: navigation.query) { _, _ in
          position.scrollTo(y: 0)
        }
        if moved > 0 || (name == "其他人" && label == nil) {
          Text(moved > 0 ? "原有 \(originalCount) 段，已改给他人 \(moved) 段。" : "可能有多人")
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
            .padding(.top, Tokens.V1.Space.xs).padding(.horizontal, Tokens.V1.Space.md)
        }
      }
      ZStack(alignment: .topLeading) {
        if name != nil {
          ScrollViewReader { proxy in
            ScrollView {
              suggestion()
              lines.scrolling(proxy).equatable()
            }
            .scrollPosition($position)
            .onAppear { if navigation.listOffset > 0 { position.scrollTo(y: navigation.listOffset) } }
            .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { offset = $1 }
            .onDisappear { navigation.listOffset = offset }
            .scrollBounceBehavior(.basedOnSize)
          }
          .id(navigation.pick)
          .opacity(navigation.peopleOpen ? 0 : 1)
          .disabled(navigation.peopleOpen)
          .accessibilityHidden(navigation.peopleOpen)
        }
        if navigation.peopleOpen { roster() }
        else if name == nil {
          Text("选择发言人，查看原话")
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
            .padding(.horizontal, Tokens.V1.Space.md)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(.top, Tokens.V1.Space.sm)
    }
  }
}

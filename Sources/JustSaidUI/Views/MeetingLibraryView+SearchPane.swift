import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
extension MeetingLibraryView {
  // MARK: - 全库搜索(08-17 #1「谁说过 X」)

  /// 单场命中折叠阈值:超过先给前 50 条 + 「还有 N 条」,防极端词一次挂上千行。
  private static let searchGroupFoldLimit = 50

  var normalizedLibrarySearchQuery: String {
    model.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 全库搜索框:输入框 + 扫描中指示 + 清空。命中数在结果上方。
  /// Esc 在框内按下即清空并失焦,列表回满库。检索只读,零写入任何会议包文件。
  var librarySearchRow: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: "magnifyingglass")
        .font(Tokens.V1.Text.stageBody.font.weight(.medium))
        .accessibilityHidden(true)
      TextField("搜索全部会议的原话", text: $model.librarySearchQuery)
        .textFieldStyle(.plain)
        .font(Tokens.V1.Text.label.font.weight(.regular))
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($isLibrarySearchFocused)
        .onFieldEscape { clearLibrarySearch() }
        .runtimeAccessibilityIdentifier("library.search.field")
      if model.isLibrarySearching {
        BreathingDots()
          .runtimeAccessibilityIdentifier("library.search.scanning")
      }
      if !normalizedLibrarySearchQuery.isEmpty {
        Button {
          clearLibrarySearch()
        } label: {
          Image(systemName: "xmark")
            .font(Tokens.V1.Text.micro.font)
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .accessibilityLabel("清空全库搜索")
        .runtimeAccessibilityIdentifier("library.search.clear")
      }
    }
    .disabled(showsMeetingPage)
    .modifier(WorkspaceSearchField(focused: isLibrarySearchFocused))
    // 框里的空白和放大镜也能点。
    .contentShape(Rectangle())
    .onTapGesture { isLibrarySearchFocused = true }
    .help("搜索全部会议的原话  ⇧⌘F")
    .background { librarySearchShortcut }
  }

  /// 输入框自己接不了快捷键，由垫在下面的按钮接。
  /// 列表在会议页下仍挂载。保留 ⇧⌘F 注册会与完整转写的 ⌘F 争抢焦点。
  private var librarySearchShortcut: some View {
    Button("") { isLibrarySearchFocused = true }
      .buttonStyle(.plain)
      .keyboardShortcut(showsMeetingPage ? nil : KeyboardShortcut("f", modifiers: [.command, .shift]))
      .opacity(0)
      .focusable(false)
      .accessibilityHidden(true)
  }

  private func clearLibrarySearch() {
    isLibrarySearchFocused = false
    model.librarySearchQuery = ""
  }

  /// 结果区:计数与发言人一行,下面按会议分组的命中,滚到哪场,会名钉在顶上。lazy 容器不加容器级
  /// `.textSelection`(长文档纪律);滚动位置不记忆、不逐帧写回。
  var librarySearchResultsList: some View {
    VStack(alignment: .leading, spacing: .zero) {
      if !shownSearchResults.isEmpty || searchMeetingFilter != nil || librarySearchSpeakers.count > 1 {
        librarySearchSummaryRow
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: .zero, pinnedViews: .sectionHeaders) {
          if model.librarySearchResults.isEmpty, !model.isLibrarySearching {
            Text("全部会议的转写里都没有「\(normalizedLibrarySearchQuery)」。")
              .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
              .foregroundStyle(Tokens.V1.Color.ink3)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.horizontal, Tokens.V1.Space.md)
              .padding(.top, Tokens.V1.Space.lg)
              .runtimeAccessibilityIdentifier("library.search.empty")
          }
          if !model.librarySearchResults.isEmpty, shownSearchResults.isEmpty {
            // 有命中、但全被左侧筛选、说话人或「只看这场」挡掉(ui-polish B-04, Q1):
            // 原来这里一片空白，像搜索坏了。
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
              Text("当前筛选下没有命中。")
                .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
                .foregroundStyle(Tokens.V1.Color.ink3)
              Button("清除筛选") {
                librarySearchSpeakerFilter = nil
                clearLibraryFilters()
              }
              .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
              .runtimeAccessibilityIdentifier("library.search.filtered-out.clear")
            }
            // 和上面发言人的名字、有命中时的会名同一条左缘。
            .padding(.horizontal, Tokens.V1.Space.md)
            .padding(.top, Tokens.V1.Space.lg)
            .runtimeAccessibilityIdentifier("library.search.filtered-out")
          }
          ForEach(shownSearchResults, id: \.meetingID) { result in
            librarySearchGroup(result)
          }
        }
        .padding(.horizontal, Tokens.V1.Size.pagePad)
        .padding(.bottom, Tokens.V1.Space.lg)
      }
    }
  }

  /// 占表头的位置:「N 场 · M 条」、「只看这场」的胶囊、发言人。都被挡掉时不写计数，下面那句已经说了。
  private var librarySearchSummaryRow: some View {
    let shown = shownSearchResults
    return HStack(spacing: Tokens.V1.Space.md) {
      if !shown.isEmpty {
        V1CountText("\(shown.count) 场 · \(shown.reduce(0) { $0 + visibleSearchHits($1).count }) 条")
          .runtimeAccessibilityIdentifier("library.search.count")
      }
      if searchMeetingFilter != nil {
        filterChip("只看这场") { searchMeetingFilter = nil }
          .fixedSize()
          .runtimeAccessibilityIdentifier("library.search.only-meeting.chip")
      }
      librarySearchSpeakerChips
      Spacer(minLength: 0)
    }
    // 没有计数时行首是带内边距的按钮，让出它，字才对齐。
    .padding(.leading, Tokens.V1.Size.pagePad + (shown.isEmpty ? Tokens.V1.Space.s2xs : Tokens.V1.Space.md))
    .padding(.trailing, Tokens.V1.Size.pagePad + Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Space.s2xl)
  }

  /// 画得出来的结果组:过左侧筛选、「只看这场」和发言人,计数、空态和列表用同一份。
  private var shownSearchResults: [LibrarySearchResult] {
    let ids = Set(model.queueFilteredMeetings.map(\.id))
    return model.librarySearchResults.filter {
      ids.contains($0.meetingID)
        && (searchMeetingFilter == nil || searchMeetingFilter == $0.meetingID)
        && !visibleSearchHits($0).isEmpty
    }
  }

  /// 当前结果里出现过的显示名,按首次出现顺序——与转写页看到的名字同一结算口径。
  private var librarySearchSpeakers: [String] {
    var seen = Set<String>()
    var ordered: [String] = []
    for result in model.librarySearchResults {
      for speaker in result.hits.flatMap(\.speakers) where seen.insert(speaker).inserted {
        ordered.append(speaker)
      }
    }
    return ordered
  }

  /// 说话人 chip 过滤(R4,纯呈现):选中 = 只显示该人命中;单说话人时不占版面。
  @ViewBuilder
  private var librarySearchSpeakerChips: some View {
    let speakers = librarySearchSpeakers
    if speakers.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          ForEach(speakers, id: \.self) { speaker in
            let isActive = librarySearchSpeakerFilter == speaker
            Button {
              librarySearchSpeakerFilter = isActive ? nil : speaker
            } label: {
              // 按加粗后的字宽占位，选中不挪动后面的名字。
              Text(speaker).font(Tokens.V1.Text.strong.font).hidden().accessibilityHidden(true)
                .overlay {
                  Text(speaker)
                    .font(isActive ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
                    .foregroundStyle(isActive ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
                }
                .lineLimit(1)
                .padding(.horizontal, Tokens.V1.Space.sm)
                .frame(height: Tokens.V1.Size.control)
                .modifier(
                  LibraryRowHover(
                    fill: isActive ? Tokens.V1.Color.accentSoft : nil, radius: Tokens.V1.Radius.sm))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .help(isActive ? "取消只看「\(speaker)」的命中" : "只看「\(speaker)」的命中")
            .runtimeAccessibilityIdentifier(
              isActive ? "library.search.speaker-chip.active" : "library.search.speaker-chip"
            )
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
  }

  /// chip 过滤后该场仍可见的命中;未开 chip 即全量。
  private func visibleSearchHits(_ result: LibrarySearchResult) -> [LibrarySearchHit] {
    guard let filter = librarySearchSpeakerFilter else { return result.hits }
    return result.hits.filter { $0.speakers.contains(filter) }
  }

  /// 一场会议的结果组:标题 + 日期 + 该场命中数,组内命中行按行序;
  /// 超过折叠阈值给「还有 N 条」点开全量。
  @ViewBuilder
  private func librarySearchGroup(_ result: LibrarySearchResult) -> some View {
    let hits = visibleSearchHits(result)
    if let item = model.meetings.first(where: { $0.id == result.meetingID })
    {
      Section {
        let isExpanded = expandedSearchGroups.contains(result.meetingID)
        let shownHits = isExpanded ? hits : Array(hits.prefix(Self.searchGroupFoldLimit))
        ForEach(shownHits, id: \.lineIndex) { hit in
          librarySearchHitRow(hit, in: result)
        }
        if !isExpanded, hits.count > Self.searchGroupFoldLimit {
          Button("还有 \(hits.count - Self.searchGroupFoldLimit) 条") {
            expandedSearchGroups.insert(result.meetingID)
          }
          .buttonStyle(.textAction)
          .font(.system(size: Tokens.V1.Text.meta.size, weight: .semibold))
          .foregroundStyle(Tokens.V1.Color.accent)
          .padding(.horizontal, Tokens.V1.Space.md)
          .padding(.vertical, Tokens.V1.Space.xs)
          .runtimeAccessibilityIdentifier("library.search.more")
        }
        Rectangle().fill(Tokens.V1.Color.matrix)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      } header: {
        LibrarySearchGroupHeader(
          title: item.title,
          meta: "\(ChineseDateText.dayAndTime(item.startedAt)) · \(hits.count) 条",
          // 已经只看这场时，计数行有它的胶囊，这里不再出。
          onlyThisMeeting: searchMeetingFilter == nil
            ? { searchMeetingFilter = result.meetingID } : nil)
      }
    }
  }

  /// 一条命中行:时码、发言人、原话三列;140% 字号时前两样在上一行。点击直落该会议转写对应位置
  /// (走既有 select + 切页签 + TranscriptJumpRequest 通道,B4 面包屑自然生效)。
  private func librarySearchHitRow(
    _ hit: LibrarySearchHit,
    in result: LibrarySearchResult
  ) -> some View {
    Button {
      focusedMeetingTitleID = nil
      model.openLibrarySearchHit(meetingID: result.meetingID, hit: hit)
      guard model.selectedItem?.id == result.meetingID else { return }
      showSelectedMeetingPage()
    } label: {
      let stacked = textScale == .percent140
      let layout =
        stacked
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.V1.Space.s2xs))
        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.md))
      layout {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.md) {
          Text(hit.timestamp)
            .font(Tokens.V1.Text.timecode.font)
            .fixedSize()
            .frame(minWidth: Tokens.V1.Size.transcriptColTime, alignment: .leading)
          // 名字长就折一行,不加悬停。
          Text(hit.speaker)
            .font(Tokens.V1.Text.meta.font)
            .lineLimit(stacked ? 1 : 2)
            .frame(width: stacked ? nil : Tokens.V1.Size.transcriptColName, alignment: .leading)
        }
        .foregroundStyle(Tokens.V1.Color.quietInk)
        SearchSnippet.text(hit.text, query: normalizedLibrarySearchQuery)
          .fontWeight(.medium)
          .readingText(Tokens.V1.Text.chapter, size: textScale.size(Tokens.V1.Text.chapter.size))
          .foregroundStyle(Tokens.V1.Color.readInk)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .frame(
            maxWidth: textScale.percentage >= 130
              ? Tokens.V1.Size.readingMeasureLarge : Tokens.V1.Size.readingMeasure,
            alignment: .leading)
      }
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.xs)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(LibraryRowHover())
    }
    .buttonStyle(.plain)
    .help("跳到这场会议的转写对应位置")
    .accessibilityLabel("\(hit.timestamp) \(hit.speaker) 的发言，点击定位到转写")
    .runtimeAccessibilityIdentifier("library.search.hit")
  }

}

enum SearchSnippet {
  /// 会议库和全局查找共用。关键词前后各约 30 字符,行首行尾截断加 …;命中词垫 search-hit 底。
  /// 纯呈现截断,原文一字不改;整行匹配不到(理论不可达)时原样显示全行。
  static func text(
    _ text: String, query: String, radius: Int = 30, options: String.CompareOptions = .caseInsensitive
  ) -> Text {
    guard
      !query.isEmpty,
      let match = text.range(of: query, options: options)
    else {
      return Text(text)
    }
    let start =
      text.index(match.lowerBound, offsetBy: -radius, limitedBy: text.startIndex)
      ?? text.startIndex
    let end =
      text.index(match.upperBound, offsetBy: radius, limitedBy: text.endIndex)
      ?? text.endIndex
    let leading = (start > text.startIndex ? "…" : "") + text[start..<match.lowerBound]
    let trailing = String(text[match.upperBound..<end]) + (end < text.endIndex ? "…" : "")
    var hit = AttributedString(text[match])
    hit.backgroundColor = Tokens.V1.Color.searchHit
    hit.foregroundColor = Tokens.V1.Color.readInk
    return Text(leading) + Text(hit).fontWeight(.semibold) + Text(trailing)
  }
}

/// 搜索里可点的行和格:悬停垫 row-hover,有自己的底时不变。
private struct LibraryRowHover: ViewModifier {
  var fill: Color?
  var radius: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius)
    let color = fill ?? (hovering ? Tokens.V1.Color.rowHover : .clear)
    content
      .background {
        shape.fill(color)
          .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: color)
      }
      .contentShape(shape)
      .onHover { hovering = $0 }
  }
}

/// 搜索结果组的标题行(ui-polish B-05、E-10):会名、日期与条数在左;
/// 「只看这场」平时不显，悬停该组或键盘聚焦到它时才出现在行尾，十组不再铺十颗一样的按钮。
/// 隐藏时只是透明，仍在原位可被 Tab 聚焦，行尾元信息也不跟着跳。
private struct LibrarySearchGroupHeader: View {
  let title: String
  let meta: String
  let onlyThisMeeting: (() -> Void)?
  @State private var hovering = false
  @FocusState private var buttonFocused: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text(title)
        .font(Tokens.V1.Text.heading.font)
        .foregroundStyle(Tokens.V1.Color.quietInk)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(title)
      Text(meta)
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: true, vertical: false)
      Spacer(minLength: Tokens.V1.Space.s2xs)
      if let onlyThisMeeting {
        Button("只看这场", action: onlyThisMeeting)
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .focused($buttonFocused)
          .opacity(hovering || buttonFocused ? 1 : 0)
          .runtimeAccessibilityIdentifier("library.search.only-meeting")
      }
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.top, Tokens.V1.Space.lg)
    .padding(.bottom, Tokens.V1.Space.s2xs)
    // 钉在顶上时盖住底下滚过去的句子，也挡住点到它们。
    .background(Tokens.V1.Color.paper)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .runtimeAccessibilityIdentifier("library.search.group", probeLabel: title)
  }
}

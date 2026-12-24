import JustSaidCore
import SwiftUI

/// 纪要页签正文:生成期间把**同一份缓冲区**投影成可读雏形(或按开关显示逐字节原文),
/// 平时显示盘上产物。同一个缓冲区、两种画法——纪律「内容同一 ≠ 像素同一」的落地(prd)。
///
/// 显隐判断全部收在本视图内(verification-discipline 红线 6):调用点无条件实例化;
/// `liveBuffer == nil` 时不渲染任何 live-minutes 标识(UIHierarchy 有空态反断言),
/// 「查看原始数据」开关只在有生成中缓冲区时出现——它既是取证视图,
/// 也是对「界面没在骗你」的可见承诺(D3),失败取证态同样保留。
public struct MinutesDocumentPane: View {
  private let language: MeetingLanguage
  private let liveBuffer: String?
  private let document: MeetingDocument
  private let scrollOffset: Binding<CGFloat>?
  @Binding private var showsRaw: Bool
  /// 核对工作台上下文(08-17 R-a)。nil = 调用点没有核对能力(纯布局探针/截图),
  /// 工作台不出;显隐仍由本视图裁决(生成态/无等价 sidecar 一律不出现)。开关在「⋯」里。
  private let checkContext: MinutesCheckContext?
  @Binding private var showsCheck: Bool
  /// 本场的提示，排在滚动内容最上面。
  private let notice: AnyView?
  /// 和目录共用：读到哪一节、要跳到哪一节。
  private let focus: MeetingContentsFocus?

  @Environment(\.textScale) private var textScale
  @State private var progressHeight: CGFloat = 0

  public init(
    language: MeetingLanguage,
    liveBuffer: String?,
    document: MeetingDocument,
    showsRaw: Binding<Bool>,
    scrollOffset: Binding<CGFloat>? = nil,
    checkContext: MinutesCheckContext? = nil,
    showsCheck: Binding<Bool> = .constant(false),
    notice: AnyView? = nil
  ) {
    self.init(
      language: language, liveBuffer: liveBuffer, document: document, showsRaw: showsRaw,
      scrollOffset: scrollOffset, checkContext: checkContext, showsCheck: showsCheck, notice: notice, focus: nil)
  }

  init(
    language: MeetingLanguage,
    liveBuffer: String?,
    document: MeetingDocument,
    showsRaw: Binding<Bool>,
    scrollOffset: Binding<CGFloat>?,
    checkContext: MinutesCheckContext?,
    showsCheck: Binding<Bool>,
    notice: AnyView?,
    focus: MeetingContentsFocus?
  ) {
    self.language = language
    self.liveBuffer = liveBuffer
    self.document = document
    self.scrollOffset = scrollOffset
    self._showsRaw = showsRaw
    self.checkContext = checkContext
    self._showsCheck = showsCheck
    self.notice = notice
    self.focus = focus
  }

  public var body: some View {
    if let liveBuffer {
      let snapshot = PartialMinutesScanner.scan(liveBuffer)
      Group {
        if showsRaw {
          rawView(liveBuffer)
        } else {
          progressiveView(snapshot)
        }
      }
      .meetingHeaderScrollIndicators()
      .overlay(alignment: .top) {
        progressRow(snapshot)
          .background(Tokens.V1.Color.paper)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { progressHeight = $0 }
          .belowMeetingHeader()
      }
    } else if let checkContext, showsCheck, isCheckEligible {
      VerifyWorkbenchView(
        context: checkContext,
        onJumpToTranscript: document.onJumpToTranscript,
        notice: notice
      )
      .clearOfMeetingHeader()
      // 换场/纪要再生都要重置工作台内部状态(判定记录随指纹走)。
      .id("\(checkContext.meetingID)#\(checkContext.currentFingerprint)")
    } else {
      MeetingDocumentView(document: document, scrollOffset: scrollOffset, notice: notice, focus: focus)
    }
  }

  /// 核对入口门(PRD):有规范化 minutes.json 且结构化视图**真能构造**(五节全等),
  /// 非生成态(上面的 liveBuffer 分支已排除)。英文版/历史修订的 document 不带
  /// structuredMinutes,自然不出现。
  private var isCheckEligible: Bool {
    guard
      let structuredMinutes = document.structuredMinutes,
      let body = document.body
    else {
      return false
    }
    return MinutesStructuredView.canRender(
      document: structuredMinutes,
      minutesMarkdown: body
    )
  }

  /// 正文第一行:真实计数(D4,只报解析出的完整条目) + 「查看原始数据」开关(D3)。
  /// 正文写出时一直滚到底,这一行留在上面不跟着滚,开关随时点得到。
  private func progressRow(_ snapshot: PartialMinutesSnapshot) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      if let summary = snapshot.progressSummary(language: language) {
        Text(summary)
          .font(Tokens.V1.Text.meta.font)
          .monospacedDigit()
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("library.live-minutes-counts")
      }
      Spacer(minLength: Tokens.V1.Space.xs)
      Button {
        showsRaw.toggle()
      } label: {
        HStack(spacing: Tokens.V1.Space.xs) {
          V1CheckboxMark(isOn: showsRaw)
          Text("查看原始数据").font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .fixedSize()
      .help("切到模型返回的逐字节原文：与排版视图是同一份内容，也与盘上的半成品文件一致")
      .accessibilityAddTraits(showsRaw ? [.isToggle, .isSelected] : .isToggle)
      .runtimeAccessibilityIdentifier("library.live-minutes-raw-toggle")
    }
    .padding(.top, Tokens.V1.Space.md)
    .padding(.bottom, Tokens.V1.Space.xs)
    .leadingReadingColumn()
  }

  /// 排版视图:正文只能从缓冲区切出(`rendering.text(for:)`),装饰仅限
  /// 固定板块标题、列表圆点与未完成光标——见 `PartialMinutesRendering` 的类型约束。
  private func progressiveView(_ snapshot: PartialMinutesSnapshot) -> some View {
    let rendering = PartialMinutesRenderer.render(snapshot)
    return ScrollViewReader { proxy in
      ScrollView {
        draftColumn {
          LazyVStack(alignment: .leading, spacing: 0) {
            if rendering.lines.isEmpty {
              // 状态提示,不是纪要内容:模型还在写结构前奏(标题/路径),没有可投影的条目。
              Text(language == .english ? "Drafting…" : "正在起草，正文马上开始写出…")
                .readingText(size: textScale.size(Tokens.V1.Text.body.size))
                .foregroundStyle(Tokens.V1.Color.ink3)
            }
            ForEach(Array(rendering.lines.enumerated()), id: \.offset) { _, line in
              lineView(line, rendering: rendering)
            }
            Color.clear.frame(height: 1).id("live-minutes-bottom")
          }
          .padding(.bottom, Tokens.V1.Space.lg)
          .leadingReadingColumn()
        }
      }
      .onChange(of: snapshot.source) {
        proxy.scrollTo("live-minutes-bottom", anchor: .bottom)
      }
    }
    .runtimeAccessibilityIdentifier("library.live-minutes-preview")
  }

  /// 起草时滚动的内容：最前面给钉着的那一行让位，再是本场的提示。
  private func draftColumn<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    MeetingHeaderScrollContent {
      VStack(alignment: .leading, spacing: .zero) {
        Color.clear.frame(height: progressHeight)
        if let notice { notice.leadingReadingColumn() }
        content()
      }
    }
  }

  @ViewBuilder
  private func lineView(
    _ line: PartialMinutesRendering.Line,
    rendering: PartialMinutesRendering
  ) -> some View {
    switch line {
    case .sectionHeading(let kind):
      Text(kind.title(for: language))
        .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
        .foregroundStyle(Tokens.V1.Color.ink)
        .padding(.top, Tokens.V1.Space.md)
        .padding(.bottom, Tokens.V1.Space.s2xs)
    case .item:
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Circle()
          .fill(Tokens.V1.Color.ink4)
          .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
          .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.body.size))
        Text(rendering.text(for: line) ?? "")
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Tokens.V1.Space.s3xs)
    case .inFlight:
      // 未完成标记:空心圆点 + 光标,与完成条目在视觉上可区分(R1)。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Circle()
          .stroke(Tokens.V1.Color.ink4, lineWidth: 1)
          .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
          .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.body.size))
        (Text(rendering.text(for: line) ?? "")
          + Text("▌").foregroundStyle(Tokens.V1.Color.accent))
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Tokens.V1.Space.s3xs)
    }
  }

  /// 取证视图:逐字节原文,与排版视图共用同一个 `liveBuffer`,
  /// 也就是与盘上 `.md.partial` 同一份(AC3 既有断言看护)。
  private func rawView(_ buffer: String) -> some View {
    ScrollView {
      draftColumn {
        Text(buffer)
          .font(.system(size: textScale.size(Tokens.V1.Text.micro.size), design: .monospaced))
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, Tokens.V1.Space.md)
          .leadingReadingColumn()
      }
    }
    .runtimeAccessibilityIdentifier("library.live-minutes-raw")
  }
}

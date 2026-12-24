import SwiftUI

/// 会后页三栏的列预算，在 `detail` 里算一次，三个页签共用（设计系统 README「右侧栏」的列宽表）。
/// 只读会议页视口宽，不读正文排版后的宽度，不然会反复排版。
struct MeetingDetailColumns: Equatable {
  enum Mode: Equatable {
    case reading
    /// 在右栏处理待办候选。窗口窄或右栏收起时在正文里处理，右边不设栏。
    case processing
    /// 补全表单。任何宽度都在右边。
    case form
    /// 起草中的纪要和核对工作台：两边都不设栏。
    case bare
  }

  struct Input: Equatable {
    /// 会议页视口宽，已减去图标轨。
    var width: CGFloat
    var isLargeText = false
    /// 三个页签合起来看，没读完时当作有。
    var hasChapters = true
    var railHasContent = false
    /// 用户刚点开的那一栏（发言人核对）：收起过、窗口窄也照出。
    var railIsRequested = false
    /// 没有行动清单的会，完整转写的核对栏在宽窗里也不放宽。
    var railStaysStandard = false
    var contentsCollapsed = false
    var railCollapsed = false
    var mode = Mode.reading
    /// 右边正画着处理面，而这一签有自己的右栏内容：入口照出，点了才换。
    var railIsCovered = false
    /// 处理中，右边画的是这一签自己的栏，不是处理面。
    var railIsOwn = false
  }

  /// 有内容却没画在旁边的那一栏，在分页那一行右端给入口。
  enum Entry: Equatable {
    case hidden
    /// 放得下：点了展开那一栏。
    case expands
    /// 放不下：目录弹出同一份列表，右栏的去处由页签给。
    case elsewhere
  }

  /// 0 表示不画。
  let contentsWidth: CGFloat
  let railWidth: CGFloat
  let bodyWidth: CGFloat
  /// 正文行宽。
  let textWidth: CGFloat
  let contentsEntry: Entry
  let railEntry: Entry
  /// 右栏放得下也没收起。行动清单在不在正文旁边只看它，打开表单不变。
  let listBeside: Bool
  /// 右栏放得下。放不下时点开的那一栏，窗口变宽或收起后要还原。
  let railFits: Bool
  let mode: Mode

  init(_ input: Input) {
    typealias Size = Tokens.V1.Size
    let measure = input.isLargeText ? Size.readingMeasureLarge : Size.readingMeasure
    let shift = Size.readingMeasureLarge - Size.readingMeasure
    func fits(_ threshold: CGFloat) -> Bool {
      input.width >= threshold + (input.isLargeText ? shift : 0)
    }
    let isWide = fits(Self.wideThreshold)
    let wideRail = min(
      max(input.width - Size.panelWidth - measure - 2 * Size.pagePad, Self.wideRailMin), Size.detailPanelWideMax)

    let contentsFit: Bool
    var rail: CGFloat = 0
    switch input.mode {
    case .reading:
      contentsFit = fits(Self.contentsThreshold)
      railFits = fits(Self.railThreshold)
      if input.railHasContent, input.railIsRequested || (railFits && !input.railCollapsed) {
        rail = isWide && !input.railStaysStandard ? wideRail : Size.detailPanelWidth
      }
    case .processing where input.railCollapsed:
      contentsFit = fits(Self.contentsThreshold)
      railFits = fits(Self.railThreshold)
    case .processing, .form:
      contentsFit = isWide
      railFits = input.mode == .form || fits(Self.railThreshold)
      // 放不下时在正文里处理；完整转写里点开的那一栏照出。
      if railFits || (input.railHasContent && input.railIsRequested) {
        let standard = !railFits && input.railIsOwn ? Size.detailPanelWidth : Size.meetingEditorWidth
        rail = isWide ? wideRail : standard
      }
    case .bare:
      contentsFit = false
      railFits = false
    }
    let hasContents = input.hasChapters && input.mode != .bare
    contentsWidth = hasContents && contentsFit && !input.contentsCollapsed ? Size.panelWidth : 0
    railWidth = rail
    bodyWidth = max(0, input.width - contentsWidth - rail)
    textWidth = min(measure, max(0, bodyWidth - 2 * Size.pagePad))
    contentsEntry = !hasContents || contentsWidth > 0 ? .hidden : (contentsFit ? .expands : .elsewhere)
    let railIsMissing =
      switch input.mode {
      case .reading: rail == 0
      case .processing: rail == 0 || input.railIsCovered
      case .form, .bare: false
      }
    // 被处理面盖着时展开没有用，去处由外框给：换成这一签自己的栏。
    railEntry =
      input.railHasContent && railIsMissing
      ? (railFits && !(rail > 0 && input.railIsCovered) ? .expands : .elsewhere) : .hidden
    listBeside = input.mode != .bare && fits(Self.railThreshold) && !input.railCollapsed
    mode = input.mode
  }

  /// 目录、正文、右栏三列都放得下，右栏放宽。
  private static let wideThreshold: CGFloat = 1_624
  /// 目录、正文、标准宽的右栏放得下。
  private static let contentsThreshold: CGFloat = 1_344
  /// 正文和标准宽的右栏放得下。
  private static let railThreshold: CGFloat = 1_128
  /// 右栏放宽时的下限。
  private static let wideRailMin: CGFloat = 640
}

/// 一个页签交给外框的东西。每个页签在自己的文件里用一个函数给出，`detail` 只问一次。
struct MeetingDetailParts {
  /// 钉在分页下面、不随正文滚的条件行。只有完整转写有。
  var pinnedRows: AnyView?
  var contents = MeetingContents()
  /// nil：这一签右边没有内容，留空。
  var rail: MeetingDetailRail?
  /// 起草中的纪要和核对工作台，两边都不设栏。
  var isBare = false
  var body: (MeetingDetailColumns) -> AnyView
}

struct MeetingDetailRail {
  /// 收起或放不下时，分页那一行入口上的名字、图标和条数。
  var title: String
  var symbol = "checklist"
  var count: Int?
  var isRequested = false
  var staysStandard = false
  /// 收起后分页那一行出不出这个入口。完整转写用「发言人」开关这一栏，点不了时才出。
  var showsEntry = true
  /// 放不下时点入口去哪。
  var reveal: () -> Void = {}
  /// 整栏，含栏头。
  var panel: (CGFloat) -> AnyView
}

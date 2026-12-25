import JustSaidCore
import SwiftUI

/// 本机试用：用户按编号主动查看的声音参考。查看只在内存里，不写盘、不记日志；
/// 一致匹配时可「采纳」，等同用户给这个编号明确命名。先说结论，相似度与段数按需展开。
struct VoiceprintReferenceSummary {
  struct Row: Identifiable {
    let id: UUID
    let name: String
    let score: Float
  }

  let rows: [Row]
  let usable: Int
  let total: Int
  let verdict: String
  /// 是否给出了「最接近谁」：只有各段一致指向同一档案时才有，其余一律说无法确认。
  let leans: Bool
  /// 被手改、拒绝、排除挡下时没有比对，不显示段数。
  let counted: Bool
  /// 一致匹配到的档案（只认 Core 给的 ID），与查看时的档案库代次。没有就不能采纳。
  struct Choice {
    let id: UUID
    /// 面板称呼（可能带序号），只用于显示。
    let title: String
    /// 档案的真实昵称；只用于判断是否与文字建议是同一个名字，采纳时 Core 按 ID 再取。
    let nickname: String
    let isSelf: Bool
    /// 这个昵称在档案库里只属于这一份档案。
    let uniqueNickname: Bool
    /// 旧熟人的昵称就是「我」：不能采纳，否则会被读成本人；引导去改名。
    var reserved: Bool {
      !isSelf && nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        == TranscriptSpeakerNaming.selfSpeakerLabel
    }
  }
  let choice: Choice?
  let generation: Int
  /// 查询时冻结的上下文（时间线、输入、音频、试听窗），采纳时用同一份复核。
  var context: AcquaintanceEnrollment?
  /// 这次查询的展示令牌；采纳只认当前展示的那一次。
  var token: UUID?

  /// 只列查询后仍启用的档案。已手改、已拒绝、已排除时不列候选，避免重新建议。
  init(_ reference: VoiceprintReference, snapshot: VoiceprintSnapshot) {
    generation = snapshot.generation
    let lists: Bool
    switch reference.status {
    case .match:
      lists = true
      verdict = ""
    case .insufficient:
      lists = true
      verdict = "证据不足，无法确认是谁。"
    case .conflict:
      lists = true
      verdict = "片段之间有冲突，无法确认是谁。"
    case .manual:
      lists = false
      verdict = "已手动更正，不再参考。"
    case .rejected:
      lists = false
      verdict = "你已否认过自动识别，不再参考。"
    case .excluded:
      lists = false
      verdict = "这个编号已排除，不参考。"
    case .noProfiles:
      lists = false
      verdict = "还没有能用来比对的声音。这里只比认识的人，不比你自己。"
    case .noSpeech:
      lists = false
      verdict = "挑不出能用的片段，无法比对。"
    }
    if case .noSpeech = reference.status { counted = true } else { counted = lists }
    usable = reference.usable
    total = reference.total
    if case .match = reference.status { leans = true } else { leans = false }
    guard lists else {
      rows = []
      choice = nil
      return
    }
    // 重名时加序号：按完整档案集合去重（「陈晨 1」「我（认识的人）」），
    // 不露内部 ID；本人写「我」。会议里的署名与 Core 不受影响。
    var names = VoiceprintPanelName.make(snapshot.profiles).mapValues(\.title)
    for profile in snapshot.profiles where profile.isSelf {
      names[profile.id] = TranscriptSpeakerNaming.selfSpeakerLabel
    }
    let active = Set(snapshot.active.map(\.id))
    rows = Array(
      reference.candidates
        .filter { active.contains($0.profileID) }
        .sorted { $0.score > $1.score }
        .compactMap { candidate in
          names[candidate.profileID].map { Row(id: candidate.profileID, name: $0, score: candidate.score) }
        }
        .prefix(3))
    if leans, let id = reference.matched, let row = rows.first(where: { $0.id == id }),
      let profile = snapshot.profiles.first(where: { $0.id == id }) {
      choice = Choice(
        id: id, title: row.name, nickname: profile.nickname, isSelf: profile.isSelf,
        uniqueNickname: snapshot.profiles.count(where: { $0.nickname == profile.nickname }) == 1)
    } else {
      choice = nil
    }
  }

  /// 结论句。只有一致匹配到的那一份档案才点名，参考语气；名字不截断。
  var conclusion: String {
    if let choice { return "声音最接近\(choice.title)。" }
    return leans ? "证据不足，无法确认是谁。" : verdict
  }
}

enum VoiceprintReferenceState {
  case hidden, loading
  case shown(VoiceprintReferenceSummary)
  case failed(String)
}

struct VoiceprintReferencePanel: View {
  let state: VoiceprintReferenceState
  let available: Bool
  let open: () -> Void
  let cancel: () -> Void
  let hide: () -> Void
  /// 同组文字建议里可采纳的名字。与熟人匹配同名且库里唯一时只留文字那一个「采纳」。
  var textNames: Set<String> = []
  /// 昵称框有未提交草稿或正在保存时不能采纳。
  var adoptDisabled = false
  var adopt: (@MainActor (VoiceprintReferenceSummary.Choice, Int) -> Void)?
  /// 相似度与段数按需看，每次重新查看都先收起。
  @State private var showsDetails = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      switch state {
      case .hidden:
        Button("查看声音参考", action: open).buttonStyle(.v1Quiet)
          .padding(.leading, -Tokens.V1.Space.sm)
          .disabled(!available)
          .runtimeAccessibilityIdentifier("voiceprint.reference.open")
          .onAppear { showsDetails = false }
      case .loading:
        HStack(spacing: Tokens.V1.Space.xs) {
          Text("正在比对…").font(Tokens.V1.Text.meta.font)
          Button("取消", action: cancel).buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("voiceprint.reference.cancel")
        }
      case .shown(let summary):
        header
        if let choice = summary.choice, !choice.isSelf, !choice.reserved, choice.uniqueNickname,
          textNames.contains(choice.nickname) {
          // 文字建议已经给了同一个人，只留那边一个「采纳」。
          Text("声音也指向\(choice.title)。")
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("voiceprint.reference.conclusion")
        } else {
          Text(summary.conclusion)
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("voiceprint.reference.conclusion")
          if let choice = summary.choice, choice.reserved {
            Text("这个人的名字是「\(TranscriptSpeakerNaming.selfSpeakerLabel)」，先到名册里改名再采纳。")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .fixedSize(horizontal: false, vertical: true)
              .runtimeAccessibilityIdentifier("voiceprint.reference.reserved")
          } else if let choice = summary.choice, let adopt {
            Button("采纳") { adopt(choice, summary.generation) }
              .buttonStyle(.v1Outline)
              .disabled(adoptDisabled)
              .help("把这个编号命名为「\(choice.title)」，之后仍可改")
              .accessibilityLabel("采纳声音参考：\(choice.title)")
              .runtimeAccessibilityIdentifier(
                "voiceprint.reference.adopt.\(choice.id)" + (adoptDisabled ? ".disabled" : ""))
          }
        }
        if summary.counted {
          Button(showsDetails ? "收起相似度" : "查看相似度") { showsDetails.toggle() }
            .buttonStyle(.v1Quiet)
            .padding(.leading, -Tokens.V1.Space.sm)
            .runtimeAccessibilityIdentifier("voiceprint.reference.details")
          if showsDetails { details(summary) }
        }
      case .failed(let message):
        header
        Text(message).font(Tokens.V1.Text.meta.font)
          .fixedSize(horizontal: false, vertical: true)
        Button("重试", action: open).buttonStyle(.v1Quiet)
          .padding(.leading, -Tokens.V1.Space.sm)
          .disabled(!available)
          .runtimeAccessibilityIdentifier("voiceprint.reference.retry")
      }
    }
    .foregroundStyle(Tokens.V1.Color.ink2)
  }

  /// 段数与前三位一样大小、一样颜色，不把第一位突出成推荐。
  @ViewBuilder private func details(_ summary: VoiceprintReferenceSummary) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("听了 \(summary.total) 段，\(summary.usable) 段可用")
        .runtimeAccessibilityIdentifier("voiceprint.reference.usable")
      Spacer(minLength: Tokens.V1.Space.xs)
      if !summary.rows.isEmpty {
        Text("相似度").help("可用片段与该档案的平均余弦相似度，不是概率")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
    ForEach(summary.rows) { row in
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(row.name)
          .font(Tokens.V1.Text.meta.font)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: Tokens.V1.Space.xs)
        Text(row.score.formatted(.number.precision(.fractionLength(3))))
          .font(Tokens.V1.Text.timecode.font)
          .fixedSize()
      }
      .foregroundStyle(Tokens.V1.Color.ink2)
      .accessibilityElement(children: .combine)
      .runtimeAccessibilityIdentifier("voiceprint.reference.candidate.\(row.id)", probeLabel: row.name)
    }
  }

  /// 标题点明来源是声音，与同组的文字建议、上面的自动署名分开。
  private var header: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("声音参考").font(Tokens.V1.Text.label.font)
      Spacer(minLength: Tokens.V1.Space.xs)
      Button("收起", action: hide).buttonStyle(.v1Quiet)
        .padding(.trailing, -Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("voiceprint.reference.hide")
    }
  }
}

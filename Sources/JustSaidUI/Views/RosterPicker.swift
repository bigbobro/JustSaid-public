import JustSaidCore
import SwiftUI

/// 填昵称、选负责人时从这里取名册。读不出时 `roster` 是空的，那时只能手打，不列人也不给「加到名册」。
@MainActor @Observable
final class RosterPeople {
  static let shared = RosterPeople()

  private(set) var roster: Roster?
  @ObservationIgnored private let store: RosterStore
  @ObservationIgnored private var watcher: Task<Void, Never>?

  init(store: RosterStore = .shared) {
    self.store = store
    watcher = Task { [weak self] in
      let changes = NotificationCenter.default.notifications(named: RosterStore.didChange).makeAsyncIterator()
      repeat { await self?.reload() } while await changes.next() != nil
    }
  }

  isolated deinit { watcher?.cancel() }

  private func reload() async {
    let store = store
    roster = await Task.detached { try? store.load() }.value
  }

  /// 选过他了，下次排在前面。记不上不影响这次选的。
  func note(_ id: UUID) {
    let store = store
    Task {
      await Task.detached { try? store.notePick(id) }.value
      await reload()
    }
  }

  /// 没加上时写的那句。昵称照样存好了的，要说清。
  static func addFailure(nicknameSaved: Bool) -> String {
    nicknameSaved ? "昵称存好了，没加到名册。请再试一次。" : "没加到名册，请再试一次。"
  }

  func add(_ name: String) async throws -> Roster.Person {
    let store = store
    let person = try await Task.detached { try store.addPerson(named: name) }.value
    await reload()
    return person
  }
}

extension RosterCandidate {
  var title: String { person.name.isEmpty ? TranscriptSpeakerNaming.selfSpeakerLabel : person.name }

  /// 右边那一句：客户；重名又没有别的可分的，写加入日期。
  var detail: String? {
    if let client = person.client { return client }
    guard needsDate else { return nil }
    let time = needsTime ? " \(ChineseDateText.time(person.created)) " : ""
    return "\(ChineseDateText.day(person.created))\(time)加入"
  }

  /// 菜单里只有一行字，重名的把能分清的写在括号里。
  func menuTitle(among all: [RosterCandidate]) -> String {
    guard all.contains(where: { $0.id != id && $0.title == title }) else { return title }
    let hint = detail ?? person.aliases.joined(separator: "、")
    return hint.isEmpty ? title : "\(title)（\(hint)）"
  }
}

/// 一行：名字、「我」或叫法，右边是客户或别的说明。
struct RosterPickRow: View {
  let title: String
  var isMe = false
  var aliases: [String] = []
  var detail: String?
  var isHighlighted = false
  var isCurrent = false
  let identifier: String
  let onChoose: () -> Void

  var body: some View {
    Button(action: onChoose) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(title).foregroundStyle(Tokens.V1.Color.ink).layoutPriority(1)
        if isMe {
          // 没填过自己名字的，标题就是「我」。
          if title != TranscriptSpeakerNaming.selfSpeakerLabel { RecapTypeTag(label: TranscriptSpeakerNaming.selfSpeakerLabel) }
        } else if !aliases.isEmpty {
          Text(aliases.joined(separator: "、"))
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        Spacer(minLength: Tokens.V1.Space.xs)
        if let detail {
          Text(detail).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        if isCurrent { Image(systemName: "checkmark").accessibilityLabel("现在选的") }
      }
      .lineLimit(1).truncationMode(.tail)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(RosterRowStyle(isHighlighted: isHighlighted))
    .runtimeAccessibilityIdentifier(identifier, probeLabel: isHighlighted ? "highlighted" : nil)
  }
}

struct RosterRowStyle: ButtonStyle {
  static let height = Tokens.V1.Size.control
  var isHighlighted = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Tokens.V1.Text.body.font)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
      .contentShape(Rectangle())
      .modifier(V1SecondaryPanelRowSurface(selected: isHighlighted))
  }
}

/// 昵称框下面的名单。最多露六行半，再多自己滚。
struct RosterCandidateList: View {
  let candidates: [RosterCandidate]
  let highlighted: UUID?
  let identifier: String
  let onChoose: (RosterCandidate) -> Void

  private var height: CGFloat { RosterRowStyle.height * min(CGFloat(candidates.count), 6.5) }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: .zero) {
          ForEach(candidates) { candidate in
            RosterPickRow(
              title: candidate.title, isMe: candidate.isMe, aliases: candidate.person.aliases,
              detail: candidate.detail, isHighlighted: candidate.id == highlighted,
              identifier: "\(identifier).option.\(candidate.isMe ? "me" : candidate.id.uuidString)"
            ) { onChoose(candidate) }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: height)
      .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
    }
    .runtimeAccessibilityIdentifier("\(identifier).list")
  }

  /// 上下键换行。一开始不高亮，免得回车误选。
  static func move<ID: Equatable>(_ highlighted: ID?, by step: Int, in rows: [ID]) -> ID? {
    guard let index = rows.firstIndex(where: { $0 == highlighted }) else { return step > 0 ? rows.first : rows.last }
    return rows[min(max(index + step, 0), rows.count - 1)]
  }
}

extension View {
  /// 框里按上下键。输入法正在选字时让给它。
  func onVerticalArrows(_ move: @escaping (Int) -> Void) -> some View {
    onKeyPress(keys: [.upArrow, .downArrow]) { press in
      if NSApp.windows.contains(where: \.isComposingText) { return .ignored }
      move(press.key == .downArrow ? 1 : -1)
      return .handled
    }
  }
}

/// 「加到名册」。有人用这个名字当叫法的，先问是不是他。
struct AddToRosterPrompt: View {
  let name: String
  let newcomer: Roster.Newcomer
  /// 能不能选「我」。不能时，「我」的叫法只问要不要另建。
  let offersMe: Bool
  let identifier: String
  /// 还没点「加到名册」时先写的那一句。空的就只出按钮。
  var note = "名册里没有这个名字。"
  let onChoose: (RosterCandidate) -> Void
  let onAdd: () -> Void
  @State private var askedName: String?

  private var owners: [RosterCandidate] {
    if case .alias(let owners) = newcomer { return owners }
    return []
  }

  var body: some View {
    if newcomer != .known {
      if askedName == name, !owners.isEmpty {
        AliasQuestion(name: name, owners: owners, offersMe: offersMe, identifier: identifier, onChoose: onChoose, onAdd: onAdd)
      } else {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          if !note.isEmpty { Text(note).foregroundStyle(Tokens.V1.Color.ink3) }
          Button("加到名册") { if owners.isEmpty { onAdd() } else { askedName = name } }
            .buttonStyle(.textAction)
            .foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("\(identifier).add")
        }
        .font(Tokens.V1.Text.meta.font)
        .lineLimit(1)
      }
    }
  }
}

struct AliasQuestion: View {
  let name: String
  let owners: [RosterCandidate]
  let offersMe: Bool
  let identifier: String
  let onChoose: (RosterCandidate) -> Void
  let onAdd: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text("名册里的\(owners.map { "「\($0.title)」" }.joined())也叫「\(name)」。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: Tokens.V1.Space.xs) {
        // 不止一个人这么叫时，从列表里选。
        if owners.count == 1, let owner = owners.first, offersMe || !owner.isMe {
          Button("就是这个人") { onChoose(owner) }
            .runtimeAccessibilityIdentifier("\(identifier).alias.same")
        }
        Button("另建一个", action: onAdd)
          .runtimeAccessibilityIdentifier("\(identifier).alias.new")
      }
      .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
    }
    .runtimeAccessibilityIdentifier("\(identifier).alias")
  }
}

import AppKit
import JustSaidCore

/// 一段原话的菜单：进不进纪要、谁说的、复制。正文和核对栏出同一份，改人也走同一组动作。
@MainActor
struct TranscriptLineMenu {
  struct Actions {
    var onOverride: (TranscriptSpeechLine, String?) -> Void
    var onChoosePerson: (TranscriptSpeechLine, Roster.Person) -> Void
    var onRequestNewName: (TranscriptSpeechLine) -> Void
    var rosterChoices: [RosterCandidate]
    var onExcludeLine: ((TranscriptSpeechLine) -> Void)?
    var onRemoveExclusion: ((UUID) -> Void)?
    var onSetSpeakerExcluded: ((String, Bool) -> Void)?
    var words: TranscriptWordsEditing?
  }

  let line: TranscriptSpeechLine
  /// 稿子里的各个编号。
  let labels: [(label: String, title: String, name: String)]
  /// 发言人记录坏了。
  let isUnusable: Bool
  let excludedRanges: [ExcludedRange]
  let excludedSpeakers: Set<String>
  let actions: Actions

  private var coveringRange: ExcludedRange? {
    TranscriptAnchor(timecode: line.timestamp).seconds.flatMap {
      ExclusionUI.coveringRange(at: $0, in: excludedRanges, transcriptLineKey: line.overrideKey)
    }
  }

  // MARK: - 进不进纪要

  /// 没选字时排在最上面。`selection` 是右键落在里面的多段选区。
  func addExclusion(selection: (count: Int, exclude: () -> Void)? = nil, to menu: NSMenu) {
    let covering = coveringRange
    if let covering, let onRemoveExclusion = actions.onRemoveExclusion {
      menu.addInformation("这段已被排除，不进纪要")
      menu.addAction("撤销这段的排除") { onRemoveExclusion(covering.id) }
      menu.addItem(.separator())
    } else if excludedSpeakers.contains(line.originalSpeaker), let onSetSpeakerExcluded = actions.onSetSpeakerExcluded {
      menu.addInformation("「\(line.originalSpeaker)」已整体排除，不进纪要")
      menu.addAction("恢复「\(line.originalSpeaker)」的纪要参与") { onSetSpeakerExcluded(line.originalSpeaker, false) }
      menu.addItem(.separator())
    } else if let selection {
      // 右键落在选区里就按整个选区标(与底部动作条同一条记录、同一个计数);
      // 落在选区外仍旧只标这一段——不把无关的选区拖下水。
      menu.addAction("所选 \(selection.count) 段不进纪要（排除）", selection.exclude)
      menu.addItem(.separator())
    } else if let onExcludeLine = actions.onExcludeLine {
      menu.addAction(TranscriptTurn.turns(of: line).isEmpty ? "这段不进纪要" : "整段不进纪要") { onExcludeLine(line) }
      menu.addItem(.separator())
    }
    guard covering == nil, let onRemoveExclusion = actions.onRemoveExclusion,
      let seconds = TranscriptAnchor(timecode: line.timestamp).seconds
    else { return }
    let entries = ExclusionUI.restorable(quoting: seconds, in: excludedRanges)
    for entry in entries { menu.addAction(entry.title) { onRemoveExclusion(entry.id) } }
    if !entries.isEmpty { menu.addItem(.separator()) }
  }

  /// 选字菜单里的「整段不进纪要」，已经排除的换成撤销。
  func addExclusionChoice(to menu: NSMenu) {
    if let covering = coveringRange, let onRemoveExclusion = actions.onRemoveExclusion {
      menu.addAction("撤销这段的排除") { onRemoveExclusion(covering.id) }
    } else if excludedSpeakers.contains(line.originalSpeaker), let onSetSpeakerExcluded = actions.onSetSpeakerExcluded {
      menu.addAction("恢复「\(line.originalSpeaker)」的纪要参与") { onSetSpeakerExcluded(line.originalSpeaker, false) }
    } else if let onExcludeLine = actions.onExcludeLine {
      menu.addAction("整段不进纪要") { onExcludeLine(line) }
    } else {
      return
    }
    menu.addItem(.separator())
  }

  // MARK: - 谁说的

  /// 没选字时。`turn` 是分了行的段里点中的那一行，只改那一行；没分行的改整段。
  func addQuestion(turn: TranscriptTurn?, to menu: NSMenu) {
    if let turn {
      let words = TranscriptWords(turn, of: line)
      return addQuestion(about: words, to: menu)
    }
    // 局部的更正都看不出来了，或者坏了：整段一起换掉。
    let replaces = line.attribution != nil || isUnusable
    addChoices(
      for: actions.words?.isEnabled == true && replaces ? .whole(line) : nil, question: TranscriptWords.wholeQuestion, to: menu)
  }

  func addQuestion(about words: TranscriptWords, to menu: NSMenu) {
    guard actions.words?.isEnabled == true else { return }
    addChoices(for: words, question: words.question, to: menu)
  }

  /// 一句问话，下面只列名字，现在的人打勾。点回原来的人就是撤销。`words` 为空时改整段。
  private func addChoices(for words: TranscriptWords?, question: String, to menu: NSMenu) {
    let line = line, actions = actions
    menu.addInformation(question)
    let people = actions.rosterChoices
    let now = line.speakerNow(in: words?.range)
    let current = SpeakerLineChoices.current(now, labels: labels, people: people)
    func add(_ title: String, _ key: String, to menu: NSMenu, _ choose: @escaping () -> Void) {
      let isSame = SpeakerLineChoices.isCertain(now, key)
      menu.addAction(title) { if !isSame { choose() } }
      menu.items.last?.state = current == key ? .on : .off
    }
    for candidate in labels {
      add(candidate.title, candidate.label, to: menu) {
        if let words {
          actions.words?.onAssign(words, .init(target: .label(candidate.label), name: candidate.title))
        } else {
          actions.onOverride(line, candidate.label)
        }
      }
    }
    if let now, current == "" {
      menu.addAction(now.name) {}
      menu.items.last?.state = .on
    }
    addRosterChoices(to: menu) { candidate, title, menu in
      add(title, candidate.id.uuidString, to: menu) {
        if let words {
          actions.words?.onAssign(
            words, .init(target: .person(candidate.id, name: candidate.person.name), name: title))
        } else {
          actions.onChoosePerson(line, candidate.person)
        }
      }
    }
    menu.addAction("别人…") {
      if let words { actions.words?.onRequestName(words) } else { actions.onRequestNewName(line) }
    }
  }

  /// 名册里的人排在本场的编号后面。人多时只直接列最近选过的 8 个，其余收进子菜单；只多出一两个就都列出来。
  private func addRosterChoices(
    to menu: NSMenu, add: (_ candidate: RosterCandidate, _ title: String, _ menu: NSMenu) -> Void
  ) {
    let people = actions.rosterChoices
    guard !people.isEmpty else { return }
    let shown = people.count <= 10 ? people.count : 8
    menu.addItem(.separator())
    for candidate in people.prefix(shown) { add(candidate, candidate.menuTitle(among: people), menu) }
    if people.count > shown {
      let more = NSMenuItem(title: "名册里的其他人", action: nil, keyEquivalent: "")
      let submenu = NSMenu()
      for candidate in people.dropFirst(shown) { add(candidate, candidate.menuTitle(among: people), submenu) }
      more.submenu = submenu
      menu.addItem(more)
    }
    menu.addItem(.separator())
  }

  func addClearUnusable(to menu: NSMenu) {
    guard isUnusable, let words = actions.words, words.isEnabled else { return }
    menu.addItem(.separator())
    menu.addAction("清除坏掉的发言人记录") { [line] in words.onClearUnusable(line) }
  }
}

/// 菜单项只弱引用目标，动作由它自己带着。
@MainActor
private final class MenuAction: NSObject {
  let run: () -> Void

  init(_ run: @escaping () -> Void) { self.run = run }

  @objc func choose() { run() }
}

@MainActor
extension NSMenu {
  func addAction(_ title: String, _ run: @escaping () -> Void) {
    let action = MenuAction(run)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.choose), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    addItem(item)
  }

  func addInformation(_ title: String) {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    addItem(item)
  }
}

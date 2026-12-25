import Foundation
import os

/// 把声纹档案和点名提醒里的名字补进名单：那边有、名单里没有的才补，跑几遍结果一样。
/// 这里只算，不读也不写。规则见 docs/features/product-skeleton/tickets/11-roster.md「升级时怎么搬」。
enum RosterImport {
  static func merged(_ roster: Roster, voices: VoiceprintSnapshot?, alertNames: [String]) -> Roster {
    var next = roster
    for name in heard(alertNames) { next.me.addName(name) }
    // 正在删除的不补，免得删到一半又冒出来。
    for profile in voices?.profiles ?? [] where !profile.deletionPending && next.person(profile.id) == nil {
      if profile.isSelf {
        let me = next.me
        next.me = Roster.Person(
          id: profile.id, name: me.name, aliases: me.aliases, created: min(me.created, profile.created),
          helpsSpelling: me.helpsSpelling, terms: me.terms)
        // 只在接过编号时看一次昵称。以后改了名，不再把旧的捡回来。
        if !isSelfLabel(profile.nickname) { next.me.addName(profile.nickname) }
      } else {
        var person = Roster.Person(id: profile.id, name: profile.nickname, created: profile.created)
        person.previousIDs = profile.previousIDs ?? []
        next.people.append(person)
      }
    }
    return next
  }

  /// 换文件之前核对：原来的人一个没动，那两处的名字一个没少。
  static func isComplete(
    _ next: Roster, from roster: Roster, voices: VoiceprintSnapshot?, alertNames: [String]
  ) -> Bool {
    let mine = Set(next.me.allNames)
    return next.people.starts(with: roster.people) && next.clients == roster.clients
      && next.projects == roster.projects && mine.isSuperset(of: roster.me.allNames)
      && mine.isSuperset(of: heard(alertNames))
      && (voices?.profiles ?? []).allSatisfy { profile in
        guard !profile.deletionPending else { return true }
        guard let person = next.person(profile.id) else { return false }
        return profile.isSelf || roster.person(profile.id) != nil || person.name == profile.nickname
      }
  }

  private static func heard(_ names: [String]) -> [String] {
    names.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  fileprivate static func isSelfLabel(_ name: String) -> Bool {
    name.trimmingCharacters(in: .whitespacesAndNewlines) == TranscriptSpeakerNaming.selfSpeakerLabel
  }
}

extension Roster.Person {
  /// 第一个当名字，其余当叫法。「我」这个字只当叫法。
  fileprivate mutating func addName(_ value: String) {
    guard !allNames.contains(value) else { return }
    if name.isEmpty, !RosterImport.isSelfLabel(value) { name = value } else { aliases.append(value) }
  }
}

extension VoiceprintStore {
  private static let rosterLog = Logger(subsystem: "com.justsaid.app", category: "Roster")

  /// 补名单，再把档案里的昵称对齐到名单。整段在档案的 actor 里做，忘记和改名插不进中间。
  /// 档案读不出时只补点名提醒的名字。
  package func updateRoster(alertNames: [String]) throws {
    let voices = try? snapshot()
    var before = Roster()
    let list = try roster.edit {
      before = $0
      $0 = RosterImport.merged($0, voices: voices, alertNames: alertNames)
    } check: {
      guard RosterImport.isComplete($0, from: before, voices: voices, alertNames: alertNames)
      else { throw RosterStore.Failure.incomplete }
    }
    if voices != nil { try copyNicknames(from: list) }
  }

  /// 改名只走这里：先写名单，再写档案。写完名单就算改好，档案没写上的下次启动补。
  /// 名单读不出时改不了，免得以后又变回去。
  package func rename(_ id: UUID, to name: String) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !RosterImport.isSelfLabel(name) else { throw RosterStore.Failure.invalid }
    let voices = try? snapshot()
    let list = try roster.edit { next in
      next = RosterImport.merged(next, voices: voices, alertNames: [])
      if next.me.id == id {
        next.me.name = name
      } else if let index = next.people.firstIndex(where: { $0.id == id }) {
        next.people[index].name = name
      } else {
        throw RosterStore.Failure.invalid
      }
    }
    do { try copyNicknames(from: list) }
    catch { Self.rosterLog.error("nickname copy failed people=\(list.people.count)") }
  }

  /// 「我」的编号，先确保已经存下。名单写不了时没有。
  func selfID() -> UUID? { try? roster.edit { _ in }.me.id }

  /// App 开着时一直跑：启动补一次，声纹档案每次有变化再补一次。
  package nonisolated func keepRosterCurrent(alertNames: @MainActor () -> [String]) async {
    let changes = NotificationCenter.default.notifications(named: Self.didChange).makeAsyncIterator()
    repeat {
      let names = await alertNames()
      do { try await updateRoster(alertNames: names) }
      catch {
        let people = try? await snapshot().profiles.count
        Self.rosterLog.error("import failed voices=\(people ?? -1) alerts=\(names.count)")
      }
    } while await changes.next() != nil
  }

  /// 声纹档案或名单变了，名字要重取。
  package nonisolated static func nameChanges() -> AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let observer = NameChangeObserver(continuation)
      continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer) }
    }
  }
}

/// 建好就开始听，不漏掉第一次取名字期间的变化。
private final class NameChangeObserver: NSObject, Sendable {
  private let continuation: AsyncStream<Void>.Continuation

  init(_ continuation: AsyncStream<Void>.Continuation) {
    self.continuation = continuation
    super.init()
    for name in [VoiceprintStore.didChange, RosterStore.didChange] {
      NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
    }
  }

  @objc private func changed() { continuation.yield() }
}

// MARK: - 取名字

extension VoiceprintSnapshot {
  /// 昵称换成名单上的，名单里没有的照旧。只拿来显示和比对，不写回档案。
  /// 本人的不换：他一直显示「我」，换了会和同名的熟人算成重名。
  package func named(by roster: Roster?) -> VoiceprintSnapshot {
    guard let roster else { return self }
    var result = self
    for i in result.profiles.indices where !result.profiles[i].isSelf {
      if let person = roster.people.first(where: { $0.id == result.profiles[i].id }) {
        result.profiles[i].nickname = person.name
      }
    }
    return result
  }

  /// 编号到显示的名字。先名单，没有再取档案昵称；本人是「我」；同名的加日期。
  /// 没有声音的人后排：有声音的照旧只和有声音的分，不因为名单里多了一个同名的就变样。
  package func displayNames(_ roster: Roster?) -> [UUID: String] {
    let voiced = named(by: roster).profiles.filter { !$0.deletionPending }
    var names = Self.distinct(voiced.map { ($0.id, $0.nickname, $0.registered) })
    for profile in voiced where profile.isSelf { names[profile.id] = TranscriptSpeakerNaming.selfSpeakerLabel }
    for (old, current) in profileAliases { names[old] = names[current] }
    guard let roster else { return names }
    // 正在删除的不显示名字，在名单里也一样。
    let known = Set(profiles.map(\.id))
    let silent = roster.people.filter { !known.contains($0.id) }.map { ($0.id, $0.name, $0.created) }
    names.merge(Self.distinct(silent, besides: Set(voiced.map(\.nickname)))) { old, _ in old }
    for person in roster.people {
      for old in person.previousIDs { names[old] = names[person.id] }
    }
    if !known.contains(roster.me.id) { names[roster.me.id] = TranscriptSpeakerNaming.selfSpeakerLabel }
    return names
  }

  private static func distinct(
    _ people: [(id: UUID, name: String, date: Date)], besides taken: Set<String> = []
  ) -> [UUID: String] {
    var names = [UUID: String]()
    for (name, group) in Dictionary(grouping: people, by: \.name) {
      guard group.count > 1 || taken.contains(name) else {
        names[group[0].id] = name
        continue
      }
      for (date, peers) in Dictionary(grouping: group, by: { $0.date.formatted(date: .numeric, time: .shortened) }) {
        // 短 ID 如有碰撞就延长，顺序和排序变化均不改变区分结果。
        let ids = peers.map(\.id.uuidString)
        var length = 4
        while length < 36 && Set(ids.map { $0.prefix(length) }).count < ids.count { length += 1 }
        for id in peers.map(\.id) {
          let suffix = peers.count > 1 ? " · \(id.uuidString.prefix(length))" : ""
          names[id] = "\(name)（\(date)\(suffix)）"
        }
      }
    }
    return names
  }
}

extension VoiceprintStore {
  /// 给人看和比对用的快照。名单读不出时用档案里的昵称。
  package func namedSnapshot() throws -> VoiceprintSnapshot { try snapshot().named(by: try? roster.load()) }

  /// 编号到显示的名字，App 和命令都从这里取，只读。
  /// 档案读不出但名单里有人时，名字照样有；都没有才抛错。
  package func displayNames(mode: VoiceprintMode = .current) throws -> [UUID: String] {
    let list = try? roster.load()
    do { return mode.displayNames(try snapshot(), list) }
    catch is RosterStore.RecoveryRequired { throw RosterStore.RecoveryRequired() }
    catch {
      guard let list, !list.people.isEmpty else { throw error }
      return VoiceprintSnapshot().displayNames(list)
    }
  }
}

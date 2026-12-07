//
//  GitHubPullRequestDependencyParser.swift
//  AgentHubGitHub
//

import Foundation

/// Reads merge order from the plain prose pull request bodies use, such as
/// "Merge order: xfa-api #988 first, then this PR", "Merge after #1054", "Stacked on #1410",
/// "Depends on: <url>", numbered lists under a "Merge order" heading, and "Merge after:" followed
/// by a list. "Companion:", "Paired with" and "Twin:" link pull requests without an order.
///
/// Liberal on purpose: a reference that turns out to be an issue, a merged pull request or
/// nothing at all is dropped by the caller, which looks every reference up.
public enum GitHubPullRequestDependencyParser {
  /// `after` merges after `before`. Both are lowercased `owner/repo#number`.
  public struct Edge: Hashable, Sendable {
    public let before: String
    public let after: String
    /// The text asks for `before` to be deployed, not only merged.
    public let waitsForDeploy: Bool

    public init(before: String, after: String, waitsForDeploy: Bool = false) {
      self.before = before
      self.after = after
      self.waitsForDeploy = waitsForDeploy
    }
  }

  public struct Result: Equatable, Sendable {
    public var edges: [Edge] = []
    /// Pull requests named as belonging together, without an order.
    public var related: [String] = []
  }

  /// - Parameters:
  ///   - reference: the pull request the body belongs to, `owner/repo#number`.
  ///   - repositories: `owner/repo` names known to the caller, to resolve `dashboard #12`.
  ///   - listed: references on screen, to choose the repository of a bare `#12`.
  public static func parse(
    body: String,
    reference: String,
    repositories: [String] = [],
    listed: Set<String> = []
  ) -> Result {
    var context = Context(
      reference: reference.lowercased(),
      repositories: repositories.map { $0.lowercased() },
      listed: Set(listed.map { $0.lowercased() })
    )
    context.namedNumbers = namedNumbers(in: body, context: context)
    var result = Result()
    var edges: [Edge] = []
    var inOrderSection = false
    var previousListSubject: String?
    var mergesAfterList = false

    for rawLine in body.components(separatedBy: .newlines) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("#"), trimmed.drop(while: { $0 == "#" }).first == " " {
        inOrderSection = trimmed.range(
          of: "merge order|dependenc|stack", options: [.regularExpression, .caseInsensitive]) != nil
        previousListSubject = nil
        mergesAfterList = false
        continue
      }
      if trimmed.isEmpty {
        mergesAfterList = false
        continue
      }

      let isNumbered = trimmed.range(of: #"^\d+[.)]\s"#, options: .regularExpression) != nil
      let isListItem = isNumbered || trimmed.range(of: #"^[-*+]\s"#, options: .regularExpression) != nil
      let line = cleaned(trimmed)
      if !isListItem { mergesAfterList = false }

      var lineSubject: String?
      var negated = false
      for sentence in sentences(in: line).map(withoutAsides) {
        let tokens = tokenize(sentence, context: context)
        let items = tokens.compactMap(\.item)
        if lineSubject == nil { lineSubject = items.first }
        if mergesAfterList {
          for item in items where item != context.reference {
            edges.append(Edge(before: item, after: context.reference))
          }
          continue
        }
        // "Merge order: independent. … does not wait for #1161" holds for the rest of the line.
        if negated || isNegated(sentence) {
          negated = true
          continue
        }
        if isRelatedMarker(sentence) {
          result.related += items.filter { $0 != context.reference }
        }
        let groups = order(tokens, context: context, implicitSelf: !(isNumbered && inOrderSection))
        edges += Self.edges(between: groups, waitsForDeploy: mentionsDeploy(sentence))
      }

      // "Merge after:" or "Merge once the feature ships:" introduces a list of prerequisites.
      if !isListItem || lineSubject == nil,
        line.hasSuffix(":"), !isNegated(line),
        line.range(of: #"\b(after|once|depends? on|needs|requires|waits? for)\b"#,
          options: [.regularExpression, .caseInsensitive]) != nil
      {
        mergesAfterList = true
      }

      // A numbered list under a merge order heading is itself the order.
      if isNumbered, inOrderSection, let subject = lineSubject {
        if let previous = previousListSubject, previous != subject {
          edges.append(Edge(before: previous, after: subject))
        }
        previousListSubject = subject
      }
    }

    var seen = Set<Edge>()
    result.edges = edges.filter { $0.before != $0.after && seen.insert($0).inserted }
    var seenRelated = Set<String>()
    result.related = result.related.filter { seenRelated.insert($0).inserted }
    return result
  }

  // MARK: - Context

  struct Context {
    let reference: String
    let repositories: [String]
    let listed: Set<String>
    /// Numbers the body ties to one repository somewhere ("xfa-analytics-service #37"),
    /// so a bare `#37` elsewhere in it means that one.
    var namedNumbers: [String: String] = [:]

    var repository: String { String(reference.split(separator: "#").first ?? "") }
    var owner: String { String(repository.split(separator: "/").first ?? "") }

    /// `dashboard` → `gl-ventures/xfa-dashboard` when exactly one known repository fits.
    func repository(named name: String) -> String? {
      let name = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
      guard !name.isEmpty else { return nil }
      let known = Set(repositories + [repository])
      func short(_ repository: String) -> String {
        String(repository.split(separator: "/").last ?? "")
      }
      if let exact = known.first(where: { short($0) == name }) { return exact }
      let partial = known.filter {
        let repo = short($0)
        return repo.hasSuffix("-" + name) || repo.hasPrefix(name + "-") || repo.contains("-" + name + "-")
      }
      if partial.count == 1 { return partial.first }
      // An unknown hyphenated name is most likely a repository of the same owner.
      return partial.isEmpty && name.contains("-") ? "\(owner)/\(name)" : nil
    }

    /// The pull requests a bare `#12` may mean, best first: the repository the body names
    /// with that number, else the one named last in the sentence or this one. When nothing
    /// on screen settles it, both stay and the caller's lookup keeps the one that is open.
    func references(number: String, inheriting inherited: String?) -> [String] {
      let own = "\(repository)#\(number)"
      if let named = namedNumbers[number] { return ["\(named)#\(number)"] }
      guard let inherited, inherited != repository else { return [own] }
      let candidate = "\(inherited)#\(number)"
      if listed.contains(candidate) { return [candidate] }
      if listed.contains(own) { return [own] }
      return [candidate, own]
    }
  }

  // MARK: - Tokens

  enum Token: Equatable {
    case item(String)
    case after, before, andAfter, andBefore, then, first, last, separator, open, close

    var item: String? {
      if case .item(let reference) = self { return reference }
      return nil
    }

    var isKeyword: Bool {
      switch self {
      case .after, .before, .andAfter, .andBefore, .then, .first, .last: return true
      default: return false
      }
    }
  }

  private static let wordsBeforeNumber =
    "after|before|then|on|of|for|by|until|once|first|last|needs|requires|this|and|or|pr|prs|pull|request|merge|merges|merged|see|in|to|from|with|is|are|the|ahead|also|plus|like|via|into|issue"

  private static let tokenPattern = try! NSRegularExpression(
    pattern: [
      #"github\.com/([\w.-]+)/([\w.-]+)/pull/(\d+)"#,  // 1-3
      #"([\w.-]+)/([\w.-]+)#(\d+)"#,  // 4-6
      #"\b(?!(?:\#(wordsBeforeNumber))\b)([A-Za-z][\w.-]*) ?#(\d+)"#,  // 7-8
      #"(?<![\w/&;])#(\d+)"#,  // 9
      #"\b(this (?:pr|pull request|branch|one|change)|(?:merge|merging|deploy|land|rebase) this|this(?=\s*(?:[,.;:)]|$)))"#,  // 10
      #"\b(and (?:then )?(?:merge |merges |merged )?(?:after|before))\b"#,  // 11
      #"\b(stacked on|stacks on|on top of|based on|depends? on|needs|requires|waits? for|blocked by|built on|after|until|once)\b"#,  // 12
      // "from before #927" and "since before" tell time, not order.
      #"(?<!from |since |even |long )\b(before|ahead of)\b"#,  // 13
      #"(\bthen\b|\bfollowed by\b|→|->)"#,  // 14
      #"\b(first)\b"#,  // 15
      #"\b(last)\b"#,  // 16
      #"(;|:(?!//))"#,  // 17
      #"(\()"#,  // 18
      #"(\))"#,  // 19
    ].joined(separator: "|"),
    options: [.caseInsensitive]
  )

  static func tokenize(_ sentence: String, context: Context) -> [Token] {
    var tokens: [Token] = []
    var lastRepository: String?
    let range = NSRange(sentence.startIndex..., in: sentence)
    for match in tokenPattern.matches(in: sentence, range: range) {
      func group(_ index: Int) -> String? {
        Range(match.range(at: index), in: sentence).map { String(sentence[$0]) }
      }
      // "#37's head" talks about the pull request, it does not place it.
      let end = Range(match.range, in: sentence)?.upperBound ?? sentence.endIndex
      let isPossessive = sentence[end...].hasPrefix("'s") || sentence[end...].hasPrefix("’s")
      if isPossessive, match.range(at: 10).location == NSNotFound { continue }
      func item(_ reference: String) {
        let reference = reference.lowercased()
        tokens.append(.item(reference))
        lastRepository = String(reference.split(separator: "#").first ?? "")
      }
      if let owner = group(1), let name = group(2), let number = group(3) {
        item("\(owner)/\(name)#\(number)")
      } else if let owner = group(4), let name = group(5), let number = group(6) {
        item("\(owner)/\(name)#\(number)")
      } else if let name = group(7), let number = group(8) {
        if let repository = context.repository(named: name) {
          item("\(repository)#\(number)")
        } else {
          tokens += context.references(number: number, inheriting: lastRepository).map { .item($0) }
        }
      } else if let number = group(9) {
        tokens += context.references(number: number, inheriting: lastRepository).map { .item($0) }
      } else if group(10) != nil {
        tokens.append(.item(context.reference))
      } else if let joined = group(11) {
        tokens.append(joined.lowercased().hasSuffix("before") ? .andBefore : .andAfter)
      } else if group(12) != nil {
        tokens.append(.after)
      } else if group(13) != nil {
        tokens.append(.before)
      } else if group(14) != nil {
        tokens.append(.then)
      } else if group(15) != nil {
        tokens.append(.first)
      } else if group(16) != nil {
        tokens.append(.last)
      } else if group(17) != nil {
        tokens.append(.separator)
      } else if group(18) != nil {
        tokens.append(.open)
      } else if group(19) != nil {
        tokens.append(.close)
      }
    }
    return tokens
  }

  /// Explicit `repo #12`, `owner/repo#12` and URL mentions; a number tied to two
  /// repositories is left out.
  static func namedNumbers(in body: String, context: Context) -> [String: String] {
    var repositories: [String: Set<String>] = [:]
    let range = NSRange(body.startIndex..., in: body)
    for match in tokenPattern.matches(in: body, range: range) {
      func group(_ index: Int) -> String? {
        Range(match.range(at: index), in: body).map { String(body[$0]) }
      }
      if let owner = group(1), let name = group(2), let number = group(3) {
        repositories[number, default: []].insert("\(owner)/\(name)".lowercased())
      } else if let owner = group(4), let name = group(5), let number = group(6) {
        repositories[number, default: []].insert("\(owner)/\(name)".lowercased())
      } else if let name = group(7), let number = group(8),
        let repository = context.repository(named: name)
      {
        repositories[number, default: []].insert(repository)
      }
    }
    return repositories.compactMapValues { $0.count == 1 ? $0.first : nil }
  }

  // MARK: - Order

  /// Groups of references in merge order: every reference in a group merges after every
  /// reference in the group before it.
  static func order(_ tokens: [Token], context: Context, implicitSelf: Bool) -> [[String]] {
    // A parenthetical with an order word speaks about the item just before it; any other
    // parenthetical is read inline.
    var main: [Token] = []
    var asides: [[Token]] = []
    var depth = 0
    var aside: [Token] = []
    for token in tokens {
      switch token {
      case .open:
        depth += 1
        if depth == 1 { aside = [] }
      case .close where depth > 0:
        depth -= 1
        if depth == 0 {
          if aside.contains(where: \.isKeyword) {
            // "(stacked on #1548)" speaks about the pull request just named; with nothing named
            // before it, as in "First run (before merging #609)", it is a remark, not an order.
            if let subject = main.last(where: { $0.item != nil }) {
              asides.append([subject] + aside)
            }
          } else {
            main += aside.filter { $0.item != nil }
          }
        }
      default:
        if depth > 0 { aside.append(token) } else { main.append(token) }
      }
    }

    var groups = sequence(main, context: context, implicitSelf: implicitSelf)
    for aside in asides {
      let extra = sequence(aside, context: context, implicitSelf: false)
      guard extra.count > 1 else { continue }
      // Keep the aside's own order next to the main one; edges are built per pair.
      groups += [[]] + extra
    }
    return groups
  }

  private static func sequence(_ tokens: [Token], context: Context, implicitSelf: Bool) -> [[String]] {
    struct Group {
      var items: [String]
      var isFirst = false
      var isLast = false
    }
    enum Relation { case later, earlier, joined }
    // An empty group is a break: ";" or ":" ends a thought, and no order crosses it.
    var ordered: [Group] = []
    var anchor = -1
    var lastPlaced = -1
    var pending = Relation.later
    var current: [String] = []
    var sawFirst = false

    func place() {
      guard !current.isEmpty else { return }
      switch pending {
      case .joined where ordered.indices.contains(lastPlaced):
        ordered[lastPlaced].items += current
      case .earlier:
        let index = max(anchor, 0)
        ordered.insert(Group(items: current), at: index)
        lastPlaced = index
        anchor = index + 1
      default:
        anchor += 1
        ordered.insert(Group(items: current), at: anchor)
        lastPlaced = anchor
      }
      current = []
      pending = .later
    }

    for (index, token) in tokens.enumerated() {
      switch token {
      case .item(let reference):
        // A pull request named again later in the sentence keeps its first place.
        if !current.contains(reference), !ordered.contains(where: { $0.items.contains(reference) }) {
          current.append(reference)
        }
      case .after:
        if current.isEmpty, ordered.allSatisfy(\.items.isEmpty), implicitSelf {
          current = [context.reference]
        }
        // "Depends on: <url>" names its pull request after the colon.
        let rest = tokens[(index + 1)...].drop(while: { $0 == .separator })
          .prefix(while: { $0 != .separator })
        if rest.contains(where: { $0.item != nil }) {
          place()
          pending = .earlier
          anchor = max(anchor, 0)
        } else if pending == .earlier {
          // "stacked on #1548, merges after it": the second "after" repeats the first.
          place()
        } else {
          // "then #38; this PR only after all three": after everything said before it.
          if ordered.last?.items.isEmpty == true {
            ordered.removeLast()
            anchor = ordered.count - 1
          }
          pending = .later
          place()
        }
      case .andAfter, .andBefore:
        // "before this PR and before #1567": #1567 joins the group just placed.
        place()
        pending = .joined
      case .before, .then:
        place()
        pending = .later
      case .first:
        sawFirst = true
        place()
        if ordered.indices.contains(lastPlaced) { ordered[lastPlaced].isFirst = true }
      case .last:
        place()
        if ordered.indices.contains(lastPlaced) { ordered[lastPlaced].isLast = true }
      case .separator:
        if !current.isEmpty {
          let wasEarlier = pending == .earlier
          place()
          if wasEarlier { pending = .later }
        }
        if pending == .later, ordered.last?.items.isEmpty == false, anchor == ordered.count - 1 {
          ordered.append(Group(items: []))
          anchor = ordered.count - 1
        }
      case .open, .close:
        break
      }
    }
    place()

    var result = ordered.filter(\.isFirst).map(\.items)
    result += ordered.filter { !$0.isFirst && !$0.isLast }.map(\.items)
    result += ordered.filter { $0.isLast && !$0.isFirst }.map(\.items)
    // Breaks at either end or next to each other carry nothing.
    result = result.enumerated().filter { index, group in
      !group.isEmpty || (index > 0 && !result[index - 1].isEmpty)
    }.map(\.element)
    while result.last?.isEmpty == true { result.removeLast() }

    // "Merge #1410 first" is said by the pull request that waits for it.
    if sawFirst, implicitSelf, !result.isEmpty, !result.joined().contains(context.reference) {
      result.insert([context.reference], at: 1)
      if result.count > 2 { result.insert([], at: 2) }
    }
    return result
  }

  /// Every reference in a group merges after every reference in the group before it. An
  /// empty group breaks the chain. Deploy wording applies to the last step only.
  static func edges(between groups: [[String]], waitsForDeploy: Bool) -> [Edge] {
    var edges: [Edge] = []
    for index in groups.indices.dropFirst() {
      let isLastStep = index == groups.count - 1
      for before in groups[index - 1] {
        for after in groups[index] {
          edges.append(Edge(before: before, after: after, waitsForDeploy: waitsForDeploy && isLastStep))
        }
      }
    }
    return edges
  }

  // MARK: - Text

  /// List markers, emphasis, code marks and quoted text ("Merge order with #1171" quotes a
  /// heading, it says nothing about order) are dropped.
  private static func cleaned(_ line: String) -> String {
    line
      .replacingOccurrences(of: #"^(?:[-*+]|\d+[.)])\s+"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "`", with: "")
      .replacingOccurrences(of: #""[^"]*"|“[^”]*”"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
  }

  private static let sentenceBreak = try! NSRegularExpression(pattern: #"(?<=[.!?])\s+(?=\S)"#)
  private static let abbreviations = ["e.g.", "i.e.", "etc.", "vs.", "approx."]

  private static func sentences(in line: String) -> [String] {
    let range = NSRange(line.startIndex..., in: line)
    var sentences: [String] = []
    var start = line.startIndex
    for match in sentenceBreak.matches(in: line, range: range) {
      guard let breakRange = Range(match.range, in: line) else { continue }
      let sentence = line[start..<breakRange.lowerBound]
      if abbreviations.contains(where: { sentence.lowercased().hasSuffix($0) }) { continue }
      sentences.append(String(sentence))
      start = breakRange.upperBound
    }
    sentences.append(String(line[start...]))
    return sentences.filter { !$0.isEmpty }
  }

  private static let aside = try! NSRegularExpression(pattern: #"\(([^()]*)\)"#)
  private static let orderWord = try! NSRegularExpression(
    pattern: #"\b(stacked on|stacks on|on top of|based on|depends? on|needs|requires|waits? for|blocked by|built on|after|until|once|before|ahead of|then|first|last)\b"#,
    options: [.caseInsensitive])
  private static let referenceText = try! NSRegularExpression(
    pattern: #"https?://\S+|[\w.-]+/[\w.-]+#\d+|\b[\w.]+-[\w.-]+ ?#\d+|(?<![\w.-])#\d+"#)

  /// Keeps a parenthetical that only names a pull request ("(https://…/pull/993)") or says
  /// something about order; drops the rest ("(from #352)", "(#36 is still getting commits)").
  private static func withoutAsides(_ sentence: String) -> String {
    let range = NSRange(sentence.startIndex..., in: sentence)
    var result = sentence
    for match in aside.matches(in: sentence, range: range).reversed() {
      guard let whole = Range(match.range, in: sentence), let inner = Range(match.range(at: 1), in: sentence)
      else { continue }
      let content = String(sentence[inner])
      let contentRange = NSRange(content.startIndex..., in: content)
      if orderWord.firstMatch(in: content, range: contentRange) != nil { continue }
      let rest = referenceText.stringByReplacingMatches(
        in: content, range: contentRange, withTemplate: "")
      if rest.contains(where: \.isLetter) {
        result.replaceSubrange(whole, with: " ")
      }
    }
    return result
  }

  private static func isNegated(_ sentence: String) -> Bool {
    sentence.range(
      of: #"\b(independent|does not wait|doesn't wait|no dependenc|not depend|either order|no order|any order)"#,
      options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func isRelatedMarker(_ sentence: String) -> Bool {
    sentence.range(
      of: #"\b(paired with|companion|twin)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func mentionsDeploy(_ sentence: String) -> Bool {
    sentence.range(
      of: #"\b(deploy(ed|s)?|is live|are live|ships)\b"#, options: [.regularExpression, .caseInsensitive])
      != nil
  }
}

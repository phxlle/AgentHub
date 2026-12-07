//
//  GitHubReviewMergeOrder.swift
//  AgentHub
//

import AgentHubGitHub
import Foundation

/// Where a pull request sits in a chain of pull requests that merge in order.
struct GitHubReviewMergeStep: Equatable {
  let step: Int
  /// No open pull request it waits for.
  let isReady: Bool
  /// Short labels of the open pull requests it waits for, e.g. `#36` or `xfa-api#993`.
  let waitingOn: [String]
  /// Merged prerequisites whose deploy the body asks for; check before merging.
  let deployChecks: [String]
  let isFirst: Bool
  let isLast: Bool
}

struct GitHubReviewMergeSection: Identifiable {
  let id: String
  /// The Jira key the chain shares; nil for the independent section.
  let ticketKey: String?
  let isChain: Bool
  let rows: [GitHubReviewTableRow]

  var title: String {
    guard isChain else { return "Independent" }
    let repositories = Set(rows.map(\.repository)).count
    let ready = rows.filter { $0.mergeStep?.isReady == true }.count
    return [
      ticketKey ?? "Linked pull requests",
      "\(rows.count) pull requests",
      repositories == 1 ? "1 repository" : "\(repositories) repositories",
      "\(ready) ready to merge",
    ].joined(separator: " · ")
  }
}

enum GitHubReviewMergeOrder {
  /// Groups rows that depend on each other or share a Jira key into chains, in merge
  /// order; the rest go last in one independent section. Keeps the rows' order otherwise.
  static func sections(for rows: [GitHubReviewTableRow]) -> [GitHubReviewMergeSection] {
    let index = Dictionary(
      rows.enumerated().map { ($1.pullRequest.reference, $0) }, uniquingKeysWith: { first, _ in first })

    var parent = Array(rows.indices)
    func root(_ i: Int) -> Int {
      var i = i
      while parent[i] != i { i = parent[i] }
      return i
    }
    func union(_ a: Int, _ b: Int) { parent[root(a)] = root(b) }

    var firstRowForKey: [String: Int] = [:]
    for (i, row) in rows.enumerated() {
      let linked = row.pullRequest.dependencies.map(\.reference) + row.pullRequest.relatedReferences
      for reference in linked {
        if let j = index[reference] { union(i, j) }
      }
      for key in GitHubReviewSessionLinker.ticketKeys(inTitle: row.title) {
        if let j = firstRowForKey[key] { union(i, j) } else { firstRowForKey[key] = i }
      }
    }

    var steps: [Int: Int] = [:]
    func step(_ i: Int, visiting: Set<Int> = []) -> Int {
      if let known = steps[i] { return known }
      let earlier = rows[i].pullRequest.dependencies.compactMap { index[$0.reference] }
        .filter { !visiting.contains($0) }
        .map { step($0, visiting: visiting.union([i])) }
      let value = (earlier.max() ?? 0) + 1
      steps[i] = value
      return value
    }

    var groups: [Int: [Int]] = [:]
    var groupOrder: [Int] = []
    for i in rows.indices {
      let r = root(i)
      if groups[r] == nil { groupOrder.append(r) }
      groups[r, default: []].append(i)
    }

    var chains: [GitHubReviewMergeSection] = []
    var independent: [GitHubReviewTableRow] = []
    for r in groupOrder {
      let members = groups[r] ?? []
      guard members.count > 1 || !rows[members[0]].pullRequest.dependencies.isEmpty else {
        independent.append(rows[members[0]])
        continue
      }
      let ordered = members.sorted { (step($0), $0) < (step($1), $1) }
      let keys = ordered.flatMap { GitHubReviewSessionLinker.ticketKeys(inTitle: rows[$0].title) }
      let ticketKey = Dictionary(grouping: keys, by: { $0 }).max {
        ($0.value.count, $1.key) < ($1.value.count, $0.key)
      }?.key
      let chainRows = ordered.enumerated().map { position, i in
        var row = rows[i]
        let pullRequest = row.pullRequest
        let open = pullRequest.dependencies.filter { !$0.isMerged }
        row.mergeStep = GitHubReviewMergeStep(
          step: step(i),
          isReady: open.isEmpty,
          waitingOn: open.map {
            label(for: $0.reference, from: pullRequest) + ($0.waitsForDeploy ? " is deployed" : "")
          },
          deployChecks: pullRequest.dependencies.filter(\.isMerged).map {
            label(for: $0.reference, from: pullRequest)
          },
          isFirst: position == 0,
          isLast: position == ordered.count - 1
        )
        return row
      }
      chains.append(
        GitHubReviewMergeSection(
          id: chainRows[0].id, ticketKey: ticketKey, isChain: true, rows: chainRows))
    }
    if !independent.isEmpty {
      chains.append(
        GitHubReviewMergeSection(id: "independent", ticketKey: nil, isChain: false, rows: independent))
    }
    return chains
  }

  /// `#36` within the same repository, `repo#36` across repositories.
  static func label(for reference: String, from pullRequest: GitHubProjectPullRequest) -> String {
    let parts = reference.split(separator: "#")
    guard parts.count == 2 else { return reference }
    if String(parts[0]) == pullRequest.repositoryNameWithOwner.lowercased() { return "#\(parts[1])" }
    return "\(parts[0].split(separator: "/").last ?? parts[0])#\(parts[1])"
  }
}

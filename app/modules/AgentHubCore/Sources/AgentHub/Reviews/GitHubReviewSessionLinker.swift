//
//  GitHubReviewSessionLinker.swift
//  AgentHub
//

import AgentHubGitHub
import Foundation

struct GitHubReviewSessionLaunch: Equatable, Sendable {
  let pullRequestID: String
  let pullRequestURL: String
  let provider: SessionProviderKind
  let pendingID: UUID?
  let sessionID: String?
  let projectPath: String
  let pullRequestAuthorLogin: String?
  let launchKind: GitHubPromptTemplate.BuiltInKind?
  let launchedAt: Date

  init(
    pullRequestID: String,
    pullRequestURL: String,
    provider: SessionProviderKind,
    pendingID: UUID?,
    sessionID: String? = nil,
    projectPath: String,
    pullRequestAuthorLogin: String? = nil,
    launchKind: GitHubPromptTemplate.BuiltInKind? = nil,
    launchedAt: Date
  ) {
    self.pullRequestID = pullRequestID
    self.pullRequestURL = pullRequestURL
    self.provider = provider
    self.pendingID = pendingID
    self.sessionID = sessionID
    self.projectPath = projectPath
    self.pullRequestAuthorLogin = pullRequestAuthorLogin
    self.launchKind = launchKind
    self.launchedAt = launchedAt
  }

  init?(_ association: GitHubReviewSessionAssociation) {
    guard let provider = association.providerKind else { return nil }
    self.init(
      pullRequestID: association.pullRequestID,
      pullRequestURL: association.pullRequestURL,
      provider: provider,
      pendingID: association.pendingUUID,
      sessionID: association.sessionID,
      projectPath: association.projectPath,
      pullRequestAuthorLogin: association.pullRequestAuthorLogin,
      launchKind: association.launchKind.flatMap(GitHubPromptTemplate.BuiltInKind.init(rawValue:)),
      launchedAt: association.createdAt
    )
  }

  var association: GitHubReviewSessionAssociation {
    GitHubReviewSessionAssociation(
      pullRequestID: pullRequestID,
      pullRequestURL: pullRequestURL,
      provider: provider,
      pendingID: pendingID,
      sessionID: sessionID,
      projectPath: projectPath,
      pullRequestAuthorLogin: pullRequestAuthorLogin,
      launchKind: launchKind?.rawValue,
      createdAt: launchedAt
    )
  }

  func resolving(to sessionID: String) -> GitHubReviewSessionLaunch {
    GitHubReviewSessionLaunch(
      pullRequestID: pullRequestID,
      pullRequestURL: pullRequestURL,
      provider: provider,
      pendingID: pendingID,
      sessionID: sessionID,
      projectPath: projectPath,
      pullRequestAuthorLogin: pullRequestAuthorLogin,
      launchKind: launchKind,
      launchedAt: launchedAt
    )
  }
}

struct GitHubReviewSessionInventory {
  let provider: SessionProviderKind
  let sessions: [CLISession]
  let pendingSessions: [PendingHubSession]
  let resolvedPendingSessionIDs: [UUID: String]
  let customNames: [String: String]
  let statuses: [String: SessionStatus]
  /// Jira ticket keys each session works on (branch, name, prompt), so a PR titled
  /// "XFA-123: …" links to the session that implements XFA-123.
  var ticketKeysBySessionID: [String: [String]] = [:]
  /// Pull request URL references detected on each session (e.g. transcript links).
  var pullRequestReferencesBySessionID: [String: [GitHubPullRequestURLReference]] = [:]
  /// Built on first use and shared by every PR row: linking used to scan all
  /// sessions' messages once per PR, per render.
  let lookup = GitHubReviewSessionLookup()
}

final class GitHubReviewSessionLookup {
  private var built = false
  private(set) var byID: [String: CLISession] = [:]
  private(set) var reviewSessionsByURL: [String: [CLISession]] = [:]
  private(set) var sessionsByTicketKey: [String: [CLISession]] = [:]

  func prepare(_ inventory: GitHubReviewSessionInventory) {
    guard !built else { return }
    built = true
    for session in inventory.sessions {
      byID[session.id] = session
      for key in Set(inventory.ticketKeysBySessionID[session.id] ?? []) {
        sessionsByTicketKey[key, default: []].append(session)
      }
      var urls = Set<String>()
      for reference in inventory.pullRequestReferencesBySessionID[session.id] ?? [] {
        urls.insert(reference.url.lowercased())
      }
      for message in [session.firstMessage, session.lastMessage].compactMap({ $0 })
      where GitHubReviewSessionLinker.isReviewPrompt(message)
        || SidebarSessionOriginClassifier.classify(firstMessage: message).origin == .prReview
      {
        for url in GitHubReviewSessionLinker.pullRequestURLs(in: message) {
          urls.insert(url.lowercased())
        }
      }
      for url in urls { reviewSessionsByURL[url, default: []].append(session) }
    }
  }
}

struct GitHubReviewSessionLink: Identifiable, Equatable {
  let provider: SessionProviderKind
  let session: CLISession
  let itemID: String
  let isPending: Bool
  let displayName: String
  let status: SessionStatus?
  let isExplicit: Bool

  init(
    provider: SessionProviderKind,
    session: CLISession,
    itemID: String,
    isPending: Bool,
    displayName: String,
    status: SessionStatus?,
    isExplicit: Bool = false
  ) {
    self.provider = provider
    self.session = session
    self.itemID = itemID
    self.isPending = isPending
    self.displayName = displayName
    self.status = status
    self.isExplicit = isExplicit
  }

  var id: String { itemID }

  var statusText: String {
    if isPending {
      return "Starting"
    }
    if let status {
      return status.displayName
    }
    return session.isActive ? "Active" : "Available"
  }
}

enum GitHubReviewSessionLinker {
  static func links(
    for pullRequest: GitHubProjectPullRequest,
    launches: [GitHubReviewSessionLaunch],
    inventories: [GitHubReviewSessionInventory],
    suppressedItemIDs: Set<String> = []
  ) -> [GitHubReviewSessionLink] {
    var candidates: [String: GitHubReviewSessionLink] = [:]

    for inventory in inventories {
      let lookup = inventory.lookup
      lookup.prepare(inventory)
      let providerLaunches = launches.filter {
        $0.pullRequestID == pullRequest.id && $0.provider == inventory.provider
      }
      for launch in providerLaunches {
        if let sessionID = launch.sessionID,
          let session = lookup.byID[sessionID]
        {
          insert(
            link(for: session, inventory: inventory, isExplicit: true),
            into: &candidates
          )
        } else if let pendingID = launch.pendingID,
          let sessionID = inventory.resolvedPendingSessionIDs[pendingID],
          let session = lookup.byID[sessionID]
        {
          insert(
            link(for: session, inventory: inventory, isExplicit: true),
            into: &candidates
          )
        } else if let pendingID = launch.pendingID,
          let pending = inventory.pendingSessions.first(where: {
            $0.id == pendingID
          })
        {
          let session = pending.placeholderSession
          insert(
            GitHubReviewSessionLink(
              provider: inventory.provider,
              session: session,
              itemID: SidebarSessionItemID.pending(
                provider: inventory.provider,
                pendingId: pending.id
              ),
              isPending: true,
              displayName: pending.worktree.name,
              status: nil,
              isExplicit: true
            ),
            into: &candidates
          )
        }
      }

      let pullRequestKeys = ticketKeys(inTitle: pullRequest.title)
      if !pullRequestKeys.isEmpty {
        // Same ticket is not enough: one ticket often spans several repositories,
        // and a session on the Organization Service must not claim the Web Flow PR.
        for session in pullRequestKeys.flatMap({ lookup.sessionsByTicketKey[$0] ?? [] })
        where sessionPath(session.projectPath, belongsTo: pullRequest.repositoryName)
        {
          let candidate = link(for: session, inventory: inventory, isExplicit: false)
          if !suppressedItemIDs.contains(candidate.id) {
            insert(candidate, into: &candidates)
          }
        }
      }

      for session in lookup.reviewSessionsByURL[pullRequest.url.lowercased()] ?? [] {
        let candidate = link(for: session, inventory: inventory, isExplicit: false)
        if !suppressedItemIDs.contains(candidate.id) {
          insert(candidate, into: &candidates)
        }
      }
    }

    var latestByProvider: [SessionProviderKind: GitHubReviewSessionLink] = [:]
    for candidate in candidates.values {
      if let current = latestByProvider[candidate.provider] {
        if current.isExplicit != candidate.isExplicit {
          if current.isExplicit { continue }
        } else if current.session.lastActivityAt >= candidate.session.lastActivityAt {
          continue
        }
      }
      latestByProvider[candidate.provider] = candidate
    }

    return latestByProvider.values.sorted {
      if $0.session.lastActivityAt == $1.session.lastActivityAt {
        return $0.provider.rawValue < $1.provider.rawValue
      }
      return $0.session.lastActivityAt > $1.session.lastActivityAt
    }
  }

  private static func insert(
    _ link: GitHubReviewSessionLink,
    into candidates: inout [String: GitHubReviewSessionLink]
  ) {
    if let existing = candidates[link.id] {
      if existing.isExplicit != link.isExplicit {
        if existing.isExplicit { return }
      } else if existing.session.lastActivityAt >= link.session.lastActivityAt {
        return
      }
    }
    candidates[link.id] = link
  }

  private static func link(
    for session: CLISession,
    inventory: GitHubReviewSessionInventory,
    isExplicit: Bool
  ) -> GitHubReviewSessionLink {
    GitHubReviewSessionLink(
      provider: inventory.provider,
      session: session,
      itemID: SidebarSessionItemID.monitored(
        provider: inventory.provider,
        sessionId: session.id
      ),
      isPending: false,
      displayName: inventory.customNames[session.id] ?? session.displayName,
      status: inventory.statuses[session.id],
      isExplicit: isExplicit
    )
  }

  /// Whether a session's working directory is inside the PR's repository: a path
  /// component named like the repository, or a worktree named `<repo>-…`.
  static func sessionPath(_ path: String, belongsTo repositoryName: String) -> Bool {
    let name = repositoryName.lowercased()
    guard !name.isEmpty else { return false }
    return path.lowercased().split(separator: "/").contains { component in
      component == name || component.hasPrefix(name + "-")
    }
  }

  static func ticketKeys(inTitle title: String) -> Set<String> {
    let range = NSRange(title.startIndex..., in: title)
    return Set(
      ticketKeyPattern.matches(in: title, range: range).compactMap { match in
        Range(match.range, in: title).map { String(title[$0]).uppercased() }
      })
  }

  private static let ticketKeyPattern = try! NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9])[A-Z][A-Z0-9]+-[0-9]+(?![0-9])"#)

  static func isReviewPrompt(_ message: String) -> Bool {
    message.localizedCaseInsensitiveContains("Review this pull request independently")
      || message.localizedCaseInsensitiveContains("independent code review")
      || message.localizedCaseInsensitiveContains("read-only review")
  }

  static func pullRequestURLs(in message: String) -> [String] {
    let range = NSRange(message.startIndex..., in: message)
    return pullRequestURLPattern.matches(in: message, range: range).compactMap { match in
      Range(match.range, in: message).map { String(message[$0]) }
    }
  }

  private static let pullRequestURLPattern = try! NSRegularExpression(
    pattern: #"https?://[^\s/]+/[^\s/]+/[^\s/]+/pull/[0-9]+"#)
}

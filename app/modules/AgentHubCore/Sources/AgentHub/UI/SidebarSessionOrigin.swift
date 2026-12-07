//
//  SidebarSessionOrigin.swift
//  AgentHub
//

import AgentHubGitHub
import Foundation
import Observation

@MainActor
@Observable
final class SidebarSessionOriginOverrideStore {
  private let userDefaults: UserDefaults
  private let key: String

  private(set) var overrides: [String: String]

  init(
    userDefaults: UserDefaults = .standard,
    key: String = AgentHubDefaults.sessionsSidebarOriginOverrides
  ) {
    self.userDefaults = userDefaults
    self.key = key
    self.overrides = userDefaults.dictionary(forKey: key) as? [String: String] ?? [:]
  }

  func override(for itemID: String) -> SidebarSessionOrigin? {
    overrides[itemID].flatMap(SidebarSessionOrigin.init(rawValue:))
  }

  func setOverride(_ origin: SidebarSessionOrigin?, for itemID: String) {
    if let origin {
      overrides[itemID] = origin.rawValue
    } else {
      overrides.removeValue(forKey: itemID)
    }
    userDefaults.set(overrides, forKey: key)
  }
}

enum SidebarSessionOrigin: String, CaseIterable, Identifiable, Hashable, Sendable {
  case ownWork = "My Work"
  case prReview = "PR Reviews"

  var id: String { rawValue }

  var systemImage: String {
    switch self {
    case .ownWork: return "person.fill"
    case .prReview: return "arrow.triangle.pull"
    }
  }

  var badgeTitle: String {
    switch self {
    case .ownWork: return "My Work"
    case .prReview: return "PR Review"
    }
  }
}

struct SidebarSessionClassification: Equatable, Sendable {
  let origin: SidebarSessionOrigin
  let reviewAuthorLogin: String?

  var reviewBadgeText: String? {
    guard origin == .prReview else { return nil }
    return reviewAuthorLogin.map { "Review · @\($0)" } ?? SidebarSessionOrigin.prReview.badgeTitle
  }
}

enum SidebarSessionOriginClassifier {
  static func classify(
    firstMessage: String?,
    branchName: String? = nil,
    reviewLaunch: GitHubReviewSessionLaunch? = nil,
    associatedPullRequest: GitHubProjectPullRequest? = nil,
    linkedPullRequestAuthors: [String] = [],
    hasLinkedPullRequest: Bool = false,
    viewerLogin: String? = nil,
    manualOverride: SidebarSessionOrigin? = nil
  ) -> SidebarSessionClassification {
    _ = branchName
    let cleanedFirstMessage = cleaned(firstMessage)
    let authorLogin = resolvedAuthorLogin(
      reviewLaunch: reviewLaunch,
      associatedPullRequest: associatedPullRequest,
      linkedPullRequestAuthors: linkedPullRequestAuthors,
      firstMessage: cleanedFirstMessage
    )

    if let manualOverride {
      return SidebarSessionClassification(
        origin: manualOverride,
        reviewAuthorLogin: manualOverride == .prReview ? authorLogin : nil
      )
    }

    // 1. Local workflow self-reviewer runs against the user's own branch/ticket.
    if let cleanedFirstMessage,
      cleanedFirstMessage.localizedCaseInsensitiveContains("independent read-only review agent")
    {
      return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
    }

    // 2. Own-PR fix / review-response prompts stay in My Work.
    if reviewLaunch?.launchKind == .fixCI || reviewLaunch?.launchKind == .resolveComments {
      return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
    }
    if let cleanedFirstMessage, isOwnPRResponsePrompt(cleanedFirstMessage) {
      return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
    }

    // 3. Resolve candidate PR author login against viewerLogin.
    let normalizedViewerLogin = normalizedLogin(viewerLogin)
    let hasLinkedPR =
      hasLinkedPullRequest
      || associatedPullRequest != nil
      || !linkedPullRequestAuthors.isEmpty
    let hasReviewIntent = hasPRReviewIntent(
      firstMessage: cleanedFirstMessage,
      hasLinkedPR: hasLinkedPR
    )

    // 4. Authoritative author vs viewerLogin check.
    if let authorLogin, let normalizedViewerLogin {
      if authorLogin.caseInsensitiveCompare(normalizedViewerLogin) == .orderedSame {
        return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
      }
      if reviewLaunch != nil || hasReviewIntent {
        return SidebarSessionClassification(origin: .prReview, reviewAuthorLogin: authorLogin)
      }
      return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
    }

    // 5. Persisted Reviews-tab launch (when author or viewerLogin is unknown).
    if reviewLaunch != nil {
      return SidebarSessionClassification(origin: .prReview, reviewAuthorLogin: authorLogin)
    }

    // 6. Manual PR-review prompt detection (no Reviews-tab association).
    if let cleanedFirstMessage, GitHubReviewSessionLinker.isReviewPrompt(cleanedFirstMessage) {
      return SidebarSessionClassification(origin: .prReview, reviewAuthorLogin: authorLogin)
    }
    if hasReviewIntent {
      return SidebarSessionClassification(origin: .prReview, reviewAuthorLogin: authorLogin)
    }

    // 7. Default.
    return SidebarSessionClassification(origin: .ownWork, reviewAuthorLogin: nil)
  }

  private static func isOwnPRResponsePrompt(_ message: String) -> Bool {
    ownPRResponsePhrases.contains { phrase in
      message.localizedCaseInsensitiveContains(phrase)
    }
  }

  private static func resolvedAuthorLogin(
    reviewLaunch: GitHubReviewSessionLaunch?,
    associatedPullRequest: GitHubProjectPullRequest?,
    linkedPullRequestAuthors: [String],
    firstMessage: String?
  ) -> String? {
    if let author = normalizedLogin(reviewLaunch?.pullRequestAuthorLogin) {
      return author
    }
    if let author = normalizedLogin(associatedPullRequest?.authorLogin) {
      return author
    }
    for candidate in linkedPullRequestAuthors {
      if let author = normalizedLogin(candidate) {
        return author
      }
    }
    if let firstMessage, let parsed = parsedAuthorLogin(in: firstMessage) {
      return parsed
    }
    return nil
  }

  private static func parsedAuthorLogin(in message: String) -> String? {
    let range = NSRange(message.startIndex..., in: message)
    guard
      let match = authorLinePattern.firstMatch(in: message, range: range),
      let captureRange = Range(match.range(at: 1), in: message)
    else { return nil }
    return normalizedLogin(String(message[captureRange]))
  }

  private static func hasPRReviewIntent(firstMessage: String?, hasLinkedPR: Bool) -> Bool {
    guard let firstMessage, !firstMessage.isEmpty else { return false }

    let range = NSRange(firstMessage.startIndex..., in: firstMessage)
    let referencesPR =
      hasLinkedPR
      || !GitHubReviewSessionLinker.pullRequestURLs(in: firstMessage).isEmpty
      || prReferencePattern.firstMatch(in: firstMessage, range: range) != nil

    guard referencesPR else { return false }

    let requestsReview =
      reviewIntentPattern.firstMatch(in: firstMessage, range: range) != nil
      || (firstMessage.localizedCaseInsensitiveContains("kijk")
        && firstMessage.localizedCaseInsensitiveContains("na"))

    return requestsReview
  }

  private static func normalizedLogin(_ raw: String?) -> String? {
    guard var trimmed = cleaned(raw) else { return nil }
    if trimmed.hasPrefix("@") {
      trimmed.removeFirst()
      trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("unknown") != .orderedSame else {
      return nil
    }
    return trimmed
  }

  private static func cleaned(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? nil : trimmed
  }

  private static let ownPRResponsePhrases = [
    "fix the failing ci",
    "resolve the actionable review comments",
    "address review",
    "fix review",
    "review feedback",
    "review comments",
    "requested changes",
    "changes-requested",
    "verwerk de review",
    "reviewopmerkingen",
    "terug in code review",
    "op code review",
  ]

  private static let authorLinePattern = try! NSRegularExpression(
    pattern: #"(?im)^[-*]?\s*Author:\s*@?([A-Za-z0-9][A-Za-z0-9-]*)\b"#
  )

  private static let prReferencePattern = try! NSRegularExpression(
    pattern: #"(?i)\b(pr\s*#?\d+|pull\s+request|deze\s+pr|this\s+pr)\b"#
  )

  private static let reviewIntentPattern = try! NSRegularExpression(
    pattern: #"(?i)\b(review|code\s+review|pr\s+review|nakijken|beoordeel|controleer)\b"#
  )
}

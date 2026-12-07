//
//  GitHubProjectReviewModels.swift
//  AgentHubGitHub
//

import Foundation

public struct GitHubProjectView: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let number: Int
  public let name: String
  public let filter: String?
  public let layout: String

  public init(id: String, number: Int, name: String, filter: String?, layout: String) {
    self.id = id
    self.number = number
    self.name = name
    self.filter = filter
    self.layout = layout
  }
}

public struct GitHubReviewProject: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let ownerLogin: String
  public let ownerType: String
  public let number: Int
  public let title: String
  public let url: String
  public let views: [GitHubProjectView]

  public init(
    id: String,
    ownerLogin: String,
    ownerType: String,
    number: Int,
    title: String,
    url: String,
    views: [GitHubProjectView]
  ) {
    self.id = id
    self.ownerLogin = ownerLogin
    self.ownerType = ownerType
    self.number = number
    self.title = title
    self.url = url
    self.views = views
  }

  public var displayName: String {
    "\(ownerLogin) / \(title)"
  }
}

public struct GitHubProjectPullRequest: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let number: Int
  public let title: String
  public let url: String
  public let repositoryName: String
  public let repositoryNameWithOwner: String
  public let authorLogin: String?
  public let updatedAt: Date?
  public let isDraft: Bool
  public let state: String
  public let projectStatus: String?
  public let projectPriority: String?
  public let baseRefName: String?
  public let headRefName: String?
  /// Pull requests this one must merge after, read from the bodies on screen and from the
  /// branch it is based on. Only open ones, plus merged ones whose deploy is still asked for.
  public let dependencies: [GitHubPullRequestDependency]
  /// Pull requests named as belonging with this one, without an order ("Companion: …").
  public let relatedReferences: [String]

  public init(
    id: String,
    number: Int,
    title: String,
    url: String,
    repositoryName: String,
    repositoryNameWithOwner: String,
    authorLogin: String?,
    updatedAt: Date?,
    isDraft: Bool,
    state: String,
    projectStatus: String?,
    projectPriority: String? = nil,
    baseRefName: String? = nil,
    headRefName: String? = nil,
    dependencies: [GitHubPullRequestDependency] = [],
    relatedReferences: [String] = []
  ) {
    self.id = id
    self.number = number
    self.title = title
    self.url = url
    self.repositoryName = repositoryName
    self.repositoryNameWithOwner = repositoryNameWithOwner
    self.authorLogin = authorLogin
    self.updatedAt = updatedAt
    self.isDraft = isDraft
    self.state = state
    self.projectStatus = projectStatus
    self.projectPriority = projectPriority
    self.baseRefName = baseRefName
    self.headRefName = headRefName
    self.dependencies = dependencies
    self.relatedReferences = relatedReferences
  }

  func with(
    dependencies: [GitHubPullRequestDependency], relatedReferences: [String]
  ) -> GitHubProjectPullRequest {
    GitHubProjectPullRequest(
      id: id, number: number, title: title, url: url, repositoryName: repositoryName,
      repositoryNameWithOwner: repositoryNameWithOwner, authorLogin: authorLogin,
      updatedAt: updatedAt, isDraft: isDraft, state: state, projectStatus: projectStatus,
      projectPriority: projectPriority, baseRefName: baseRefName, headRefName: headRefName,
      dependencies: dependencies, relatedReferences: relatedReferences)
  }

  /// Lowercased `owner/repo#number`, the form dependencies use.

  public var reference: String { "\(repositoryNameWithOwner)#\(number)".lowercased() }
}

public struct GitHubPullRequestDependency: Codable, Hashable, Sendable {
  /// Lowercased `owner/repo#number`.
  public let reference: String
  /// The body asks for it to be deployed, not only merged.
  public let waitsForDeploy: Bool
  /// Merged already: only its deploy is left to check.
  public let isMerged: Bool

  public init(reference: String, waitsForDeploy: Bool = false, isMerged: Bool = false) {
    self.reference = reference
    self.waitsForDeploy = waitsForDeploy
    self.isMerged = isMerged
  }
}

/// A pull request linked to a Jira ticket, with its review approval.
public struct GitHubTicketPullRequest: Equatable, Sendable {
  public let pullRequest: GitHubProjectPullRequest
  public let isApproved: Bool

  public init(pullRequest: GitHubProjectPullRequest, isApproved: Bool) {
    self.pullRequest = pullRequest
    self.isApproved = isApproved
  }

  public var isMerged: Bool { pullRequest.state.lowercased() == "merged" }
  /// Closed without merging: abandoned, so it doesn't count toward a ticket's state.
  public var isAbandoned: Bool { pullRequest.state.lowercased() == "closed" }
}

public struct GitHubReviewDetail: Sendable {
  public let pullRequest: GitHubPullRequest
  public let reviews: [Review]
  public let inlineComments: [GitHubComment]

  public struct Review: Decodable, Identifiable, Sendable {
    public let id: String
    public let author: GitHubAuthor?
    public let body: String
    public let state: String
    public let submittedAt: Date?
  }

  public init(pullRequest: GitHubPullRequest, reviews: [Review], inlineComments: [GitHubComment]) {
    self.pullRequest = pullRequest
    self.reviews = reviews
    self.inlineComments = inlineComments
  }
}

//
//  GitHubReviewsViewModel.swift
//  AgentHub
//

import AgentHubGitHub
import Foundation
import Observation

@MainActor
@Observable
public final class GitHubReviewsViewModel {
  public enum OwnershipFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case toReview = "To Review"
    case myPRs = "My PRs"

    public var id: String { rawValue }
  }

  private enum DefaultsKey {
    static let projectID = "agenthub.reviews.github-project-id"
    static let viewID = "agenthub.reviews.github-project-view-id"
    static let cache = "agenthub.reviews.github-project-cache-v1"
    static let viewerLogin = "agenthub.reviews.github-viewer-login"
    static let suppressedSessionLinks = "agenthub.reviews.suppressed-session-links.v1"
  }

  private struct CachedReviewQueue: Codable {
    let pullRequests: [GitHubProjectPullRequest]
    let updatedAt: Date
  }

  private struct ReviewCache: Codable {
    var projects: [GitHubReviewProject]
    var queues: [String: CachedReviewQueue]
  }

  private let service: any GitHubProjectReviewServiceProtocol
  private let sessionStore: (any GitHubReviewSessionStoreProtocol)?
  private let defaults: UserDefaults
  private var didLoad = false
  private var didLoadSessionAssociations = false
  private var didAttemptLegacySessionRecovery = false
  private var refreshGeneration = 0
  private var cachedQueues: [String: CachedReviewQueue] = [:] {
    didSet {
      knownPullRequestsByURLCache = nil
      knownPullRequestsByIDCache = nil
    }
  }
  private var reviewSessionLaunchesByPullRequestID: [String: [GitHubReviewSessionLaunch]] = [:] {
    didSet {
      linkedReferencesCache = [:]
      reviewLaunchesCache = [:]
    }
  }
  /// Every session card reads this on each render; with hundreds of launches the
  /// sort + URL parsing showed up in profiles. Rebuilt only when launches change.
  @ObservationIgnored private var linkedReferencesCache:
    [SessionProviderKind: [String: [GitHubPullRequestURLReference]]] = [:]
  @ObservationIgnored private var reviewLaunchesCache:
    [SessionProviderKind: [String: GitHubReviewSessionLaunch]] = [:]
  @ObservationIgnored private var knownPullRequestsByURLCache: [String: GitHubProjectPullRequest]?
  @ObservationIgnored private var knownPullRequestsByIDCache: [String: GitHubProjectPullRequest]?
  private var suppressedSessionLinksByPullRequestID: [String: Set<String>] = [:]

  public private(set) var projects: [GitHubReviewProject] = []
  public private(set) var selectedProjectID: String?
  public private(set) var selectedViewID: String?
  public private(set) var pullRequests: [GitHubProjectPullRequest] = [] {
    didSet {
      knownPullRequestsByURLCache = nil
      knownPullRequestsByIDCache = nil
    }
  }
  public private(set) var isLoadingProjects = false
  public private(set) var isLoadingPullRequests = false
  public private(set) var isShowingCachedPullRequests = false
  public private(set) var cachedPullRequestsUpdatedAt: Date?
  public private(set) var errorMessage: String?
  private(set) var recoveryIssue: GitHubReviewRecoveryIssue?
  public private(set) var sessionLinkErrorMessage: String?

  // Table state lives here, not in the view: the Reviews view is rebuilt every
  // time the user comes back from a session, and @State would reset the order.
  public var searchText = ""
  public var ownershipFilter: OwnershipFilter = .all
  var tableSortOrder = GitHubReviewTableRow.suggestedSortOrder
  public var selectedPullRequestID: String? {
    didSet {
      guard oldValue != selectedPullRequestID else { return }
      detailGeneration += 1
      selectedDetail = nil
      detailError = nil
      detailUpdatedAt = nil
      isLoadingDetail = false
    }
  }
  public private(set) var selectedDetail: GitHubReviewDetail?
  public private(set) var detailError: String?
  public private(set) var detailUpdatedAt: Date?
  public private(set) var isLoadingDetail = false
  private var detailGeneration = 0

  public func loadSelectedDetail() async {
    guard let request = pullRequests.first(where: { $0.id == selectedPullRequestID }) else { return }
    detailGeneration += 1
    let generation = detailGeneration
    isLoadingDetail = true
    detailError = nil
    defer { if generation == detailGeneration { isLoadingDetail = false } }
    do {
      let detail = try await service.pullRequestDetail(request)
      guard !Task.isCancelled, generation == detailGeneration, selectedPullRequestID == request.id else { return }
      selectedDetail = detail
      detailUpdatedAt = Date()
    } catch {
      guard !Task.isCancelled, generation == detailGeneration else { return }
      detailError = error.localizedDescription
    }
  }
  /// Your GitHub login, so bulk review can skip your own pull requests.
  public private(set) var viewerLogin: String?

  /// Selects the pull request a session is linked to, e.g. when jumping in from a session.
  public func focusPullRequest(owner: String, repository: String, number: Int) {
    let nameWithOwner = "\(owner)/\(repository)"
    guard
      let pullRequest = pullRequests.first(where: {
        $0.number == number
          && $0.repositoryNameWithOwner.caseInsensitiveCompare(nameWithOwner) == .orderedSame
      })
    else { return }
    selectedPullRequestID = pullRequest.id
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !query.isEmpty, !pullRequest.title.localizedCaseInsensitiveContains(query) {
      searchText = ""
    }
  }

  public var isRefreshing: Bool {
    isLoadingProjects || isLoadingPullRequests
  }

  public convenience init(
    service: any GitHubProjectReviewServiceProtocol,
    userDefaults: UserDefaults = .standard
  ) {
    self.init(service: service, sessionStore: nil, userDefaults: userDefaults)
  }

  init(
    service: any GitHubProjectReviewServiceProtocol,
    sessionStore: (any GitHubReviewSessionStoreProtocol)?,
    userDefaults: UserDefaults = .standard
  ) {
    self.service = service
    self.sessionStore = sessionStore
    defaults = userDefaults
    selectedProjectID = userDefaults.string(forKey: DefaultsKey.projectID)
    selectedViewID = userDefaults.string(forKey: DefaultsKey.viewID)
    let savedViewerLogin = userDefaults.string(forKey: DefaultsKey.viewerLogin)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    viewerLogin = savedViewerLogin?.isEmpty == false ? savedViewerLogin : nil
    restoreSuppressedSessionLinks()
    restoreCache()
  }

  public var selectedProject: GitHubReviewProject? {
    projects.first { $0.id == selectedProjectID }
  }

  public var availableViews: [GitHubProjectView] {
    selectedProject?.views ?? []
  }

  public var selectedView: GitHubProjectView? {
    availableViews.first { $0.id == selectedViewID }
  }

  public var activeFilter: String {
    selectedView?.filter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  var linkedSessionReferences: [AgentWorkspaceSessionReference] {
    var references: Set<AgentWorkspaceSessionReference> = []
    for launch in reviewSessionLaunchesByPullRequestID.values.flatMap({ $0 }) {
      guard let sessionID = launch.sessionID else { continue }
      references.insert(
        AgentWorkspaceSessionReference(
          provider: launch.provider,
          sessionId: sessionID,
          projectPath: launch.projectPath
        ))
    }
    return references.sorted {
      if $0.provider.rawValue == $1.provider.rawValue {
        return $0.sessionId < $1.sessionId
      }
      return $0.provider.rawValue < $1.provider.rawValue
    }
  }

  var shouldRecoverLegacySessionLinks: Bool {
    !didAttemptLegacySessionRecovery
  }

  public func load() async {
    guard !didLoad else { return }
    didLoad = true
    await loadSessionAssociations()
    async let login = service.viewerLogin()
    await loadProjects()
    if let fetchedLogin = (await login)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !fetchedLogin.isEmpty
    {
      viewerLogin = fetchedLogin
      defaults.set(fetchedLogin, forKey: DefaultsKey.viewerLogin)
    }
  }

  /// Whether `pullRequest` is yours. Unknown login → nil, so callers can refuse to guess.
  func isOwnPullRequest(_ pullRequest: GitHubProjectPullRequest) -> Bool? {
    guard let viewerLogin else { return nil }
    return pullRequest.authorLogin?.caseInsensitiveCompare(viewerLogin) == .orderedSame
  }

  /// Rows whose existing session should get a follow-up: others' PRs for a re-review,
  /// your own PRs for resolving requested changes. Each pairs with its most recent
  /// ready session; rows without one are left out.
  func followUpTargets(
    _ rows: [GitHubReviewTableRow],
    kind: GitHubReviewBulkFollowUp.Kind
  ) -> [GitHubReviewBulkFollowUp.Target] {
    rows.compactMap { row in
      guard let isOwn = isOwnPullRequest(row.pullRequest) else { return nil }
      guard isOwn == (kind == .resolveComments) else { return nil }
      guard let link = row.sessionLinks.first(where: { !$0.isPending }) else { return nil }
      return GitHubReviewBulkFollowUp.Target(pullRequest: row.pullRequest, link: link)
    }
  }

  /// Pull requests a bulk review should start on: authored by someone else.
  /// Empty while your login is unknown, so your own PRs are never included by accident.
  func bulkReviewCandidates(_ pullRequests: [GitHubProjectPullRequest]) -> [GitHubProjectPullRequest] {
    guard let viewerLogin else { return [] }
    return pullRequests.filter {
      $0.authorLogin?.caseInsensitiveCompare(viewerLogin) != .orderedSame
    }
  }

  /// Restores durable Reviews-to-Sessions links without fetching the GitHub
  /// Project queue. Sessions calls this during app startup so PR context is
  /// available even when the user never opens the Reviews tab.
  public func loadSessionAssociations() async {
    guard !didLoadSessionAssociations else { return }
    didLoadSessionAssociations = true
    await restoreReviewSessionLaunches()
    if viewerLogin == nil,
      let fetchedLogin = (await service.viewerLogin())?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !fetchedLogin.isEmpty
    {
      viewerLogin = fetchedLogin
      defaults.set(fetchedLogin, forKey: DefaultsKey.viewerLogin)
    }
  }

  public func reloadProjects() async {
    await loadProjects()
  }

  public func cancelRefresh() {
    refreshGeneration += 1
    isLoadingProjects = false
    isLoadingPullRequests = false
  }

  public func selectProject(id: String) {
    guard selectedProjectID != id, projects.contains(where: { $0.id == id }) else { return }
    selectedPullRequestID = nil
    selectedProjectID = id
    defaults.set(id, forKey: DefaultsKey.projectID)
    selectedViewID = preferredView(in: selectedProject)?.id
    persistSelectedView()
    restoreCachedPullRequests()
    Task { await refreshPullRequests() }
  }

  public func selectView(id: String) {
    guard selectedViewID != id, availableViews.contains(where: { $0.id == id }) else { return }
    selectedPullRequestID = nil
    selectedViewID = id
    persistSelectedView()
    restoreCachedPullRequests()
    Task { await refreshPullRequests() }
  }

  public func refreshPullRequests() async {
    guard let project = selectedProject, let view = selectedView else {
      pullRequests = []
      cachedPullRequestsUpdatedAt = nil
      isShowingCachedPullRequests = false
      return
    }

    refreshGeneration += 1
    let generation = refreshGeneration
    isLoadingPullRequests = true
    errorMessage = nil
    recoveryIssue = nil
    do {
      let requests = try await service.listPullRequests(
        project: project,
        view: view,
        limit: 1_000
      )
      guard generation == refreshGeneration,
        selectedProjectID == project.id,
        selectedViewID == view.id
      else { return }
      pullRequests = requests.filter { !$0.isDraft }
      let updatedAt = Date()
      cachedPullRequestsUpdatedAt = updatedAt
      isShowingCachedPullRequests = false
      cachedQueues[cacheKey(projectID: project.id, viewID: view.id)] = CachedReviewQueue(
        pullRequests: pullRequests,
        updatedAt: updatedAt
      )
      persistCache()
      isLoadingPullRequests = false
    } catch {
      guard generation == refreshGeneration else { return }
      isLoadingPullRequests = false
      isShowingCachedPullRequests = !pullRequests.isEmpty
      presentRecoveryIssue(for: error)
    }
  }

  public func presentLaunchError(_ message: String) {
    recoveryIssue = nil
    errorMessage = message
  }

  func registerReviewLaunch(
    for pullRequest: GitHubProjectPullRequest,
    provider: SessionProviderKind,
    pendingID: UUID,
    projectPath: String,
    launchKind: GitHubPromptTemplate.BuiltInKind? = nil,
    launchedAt: Date = Date()
  ) async {
    let itemID = SidebarSessionItemID.pending(provider: provider, pendingId: pendingID)
    clearSuppressedItemID(itemID, for: pullRequest.id)
    let launch = GitHubReviewSessionLaunch(
      pullRequestID: pullRequest.id,
      pullRequestURL: pullRequest.url,
      provider: provider,
      pendingID: pendingID,
      projectPath: projectPath,
      pullRequestAuthorLogin: pullRequest.authorLogin,
      launchKind: launchKind,
      launchedAt: launchedAt
    )
    upsert(launch)
    await persist(launch)
  }

  func registerCombinedReviewLaunch(
    for pullRequests: [GitHubProjectPullRequest],
    provider: SessionProviderKind,
    pendingID: UUID,
    projectPath: String,
    launchKind: GitHubPromptTemplate.BuiltInKind? = .independentReview,
    launchedAt: Date = Date()
  ) async {
    for pullRequest in pullRequests {
      await registerReviewLaunch(
        for: pullRequest,
        provider: provider,
        pendingID: pendingID,
        projectPath: projectPath,
        launchKind: launchKind,
        launchedAt: launchedAt
      )
    }
  }

  func suppressedItemIDs(for pullRequestID: String) -> Set<String> {
    suppressedSessionLinksByPullRequestID[pullRequestID] ?? []
  }

  func suppressedPullRequestURLs(for itemID: String) -> Set<String> {
    let knownByID = knownPullRequestsByID()
    var urls: Set<String> = []
    for (pullRequestID, itemIDs) in suppressedSessionLinksByPullRequestID
    where itemIDs.contains(itemID) {
      if let url = knownByID[pullRequestID]?.url {
        urls.insert(url.lowercased())
      } else if let url = reviewSessionLaunchesByPullRequestID[pullRequestID]?.first?.pullRequestURL {
        urls.insert(url.lowercased())
      }
    }
    return urls
  }

  func linkSession(
    _ session: CLISession,
    provider: SessionProviderKind,
    to pullRequests: [GitHubProjectPullRequest],
    launchedAt: Date = Date()
  ) async {
    let itemID = SidebarSessionItemID.monitored(provider: provider, sessionId: session.id)
    for pullRequest in pullRequests {
      clearSuppressedItemID(itemID, for: pullRequest.id)
      let launchKind: GitHubPromptTemplate.BuiltInKind? =
        isOwnPullRequest(pullRequest) == true ? nil : .independentReview
      let launch = GitHubReviewSessionLaunch(
        pullRequestID: pullRequest.id,
        pullRequestURL: pullRequest.url,
        provider: provider,
        pendingID: nil,
        sessionID: session.id,
        projectPath: session.projectPath,
        pullRequestAuthorLogin: pullRequest.authorLogin,
        launchKind: launchKind,
        launchedAt: launchedAt
      )
      upsert(launch)
      await persist(launch)
    }
  }

  func unlinkSession(
    itemID: String,
    provider: SessionProviderKind,
    from pullRequest: GitHubProjectPullRequest
  ) async {
    var launches = reviewSessionLaunchesByPullRequestID[pullRequest.id] ?? []
    let hadStoredLaunch = launches.contains { launch in
      guard launch.provider == provider else { return false }
      if let sessionID = launch.sessionID {
        return SidebarSessionItemID.monitored(provider: provider, sessionId: sessionID) == itemID
      }
      if let pendingID = launch.pendingID {
        return SidebarSessionItemID.pending(provider: provider, pendingId: pendingID) == itemID
      }
      return false
    }
    launches.removeAll { launch in
      guard launch.provider == provider else { return false }
      if let sessionID = launch.sessionID {
        return SidebarSessionItemID.monitored(provider: provider, sessionId: sessionID) == itemID
      }
      if let pendingID = launch.pendingID {
        return SidebarSessionItemID.pending(provider: provider, pendingId: pendingID) == itemID
      }
      return false
    }
    if launches.isEmpty {
      reviewSessionLaunchesByPullRequestID.removeValue(forKey: pullRequest.id)
    } else {
      reviewSessionLaunchesByPullRequestID[pullRequest.id] = launches
    }

    if hadStoredLaunch, let sessionStore {
      do {
        try await sessionStore.deleteGitHubReviewSessionAssociation(
          pullRequestID: pullRequest.id,
          provider: provider
        )
        sessionLinkErrorMessage = nil
      } catch {
        sessionLinkErrorMessage =
          "Could not remove the review session link: \(error.localizedDescription)"
      }
    }

    suppressedSessionLinksByPullRequestID[pullRequest.id, default: []].insert(itemID)
    persistSuppressedSessionLinks()
  }

  func setLinkedPullRequests(
    _ selectedPullRequests: [GitHubProjectPullRequest],
    forSession session: CLISession,
    provider: SessionProviderKind,
    currentlyLinkedPullRequests: [GitHubProjectPullRequest]
  ) async {
    let itemID = SidebarSessionItemID.monitored(provider: provider, sessionId: session.id)
    let selectedIDs = Set(selectedPullRequests.map(\.id))

    let toLink = selectedPullRequests.filter { pullRequest in
      let hasExplicitLaunch = (reviewSessionLaunchesByPullRequestID[pullRequest.id] ?? []).contains {
        $0.provider == provider && $0.sessionID == session.id
      }
      return !hasExplicitLaunch
    }
    if !toLink.isEmpty {
      await linkSession(session, provider: provider, to: toLink)
    }

    for pullRequest in currentlyLinkedPullRequests where !selectedIDs.contains(pullRequest.id) {
      await unlinkSession(itemID: itemID, provider: provider, from: pullRequest)
    }
  }

  public func resolveReviewLaunches(
    _ resolutions: [UUID: String],
    provider: SessionProviderKind
  ) async {
    guard !resolutions.isEmpty else { return }

    for (pullRequestID, launches) in reviewSessionLaunchesByPullRequestID {
      var updatedLaunches = launches
      var didChange = false
      for index in updatedLaunches.indices {
        let launch = updatedLaunches[index]
        guard launch.provider == provider,
          let pendingID = launch.pendingID,
          let sessionID = resolutions[pendingID],
          launch.sessionID != sessionID
        else { continue }

        let resolved = launch.resolving(to: sessionID)
        updatedLaunches[index] = resolved
        didChange = true
        await persist(resolved)
      }
      if didChange {
        reviewSessionLaunchesByPullRequestID[pullRequestID] = updatedLaunches
      }
    }
  }

  func recoverReviewSessions(
    provider: SessionProviderKind,
    searchResults: [SessionSearchResult]
  ) async {
    for pullRequest in pullRequests {
      let existing = reviewSessionLaunchesByPullRequestID[pullRequest.id]?.first {
        $0.provider == provider && $0.sessionID != nil
      }
      guard existing == nil else { continue }
      guard
        let result =
          searchResults
          .filter({ isReviewResult($0, for: pullRequest) })
          .max(by: { $0.lastActivityAt < $1.lastActivityAt })
      else { continue }

      let launch = GitHubReviewSessionLaunch(
        pullRequestID: pullRequest.id,
        pullRequestURL: pullRequest.url,
        provider: provider,
        pendingID: nil,
        sessionID: result.id,
        projectPath: result.projectPath,
        pullRequestAuthorLogin: pullRequest.authorLogin,
        launchKind: .independentReview,
        launchedAt: result.lastActivityAt
      )
      upsert(launch)
      await persist(launch)
    }
  }

  func finishLegacySessionRecovery() {
    didAttemptLegacySessionRecovery = true
  }

  func reviewSessionLaunches(
    for pullRequest: GitHubProjectPullRequest
  ) -> [GitHubReviewSessionLaunch] {
    reviewSessionLaunchesByPullRequestID[pullRequest.id] ?? []
  }

  func linkedSessionTitles(provider: SessionProviderKind) -> [String: String] {
    let pullRequestsByID = knownPullRequestsByID()
    var pullRequestsBySessionID: [String: [GitHubProjectPullRequest]] = [:]
    for (pullRequestID, launches) in reviewSessionLaunchesByPullRequestID {
      guard let pullRequest = pullRequestsByID[pullRequestID] else { continue }
      for launch in launches where launch.provider == provider {
        guard let sessionID = launch.sessionID else { continue }
        if pullRequestsBySessionID[sessionID]?.contains(where: { $0.id == pullRequest.id }) != true {
          pullRequestsBySessionID[sessionID, default: []].append(pullRequest)
        }
      }
    }

    var titles: [String: String] = [:]
    for (sessionID, linkedPRs) in pullRequestsBySessionID {
      let sorted = linkedPRs.sorted {
        if $0.number != $1.number { return $0.number < $1.number }
        return $0.id < $1.id
      }
      guard !sorted.isEmpty else { continue }
      if sorted.count == 1 {
        titles[sessionID] = sorted[0].title
        continue
      }

      var keyCounts: [String: Int] = [:]
      for pullRequest in sorted {
        for key in GitHubReviewSessionLinker.ticketKeys(inTitle: pullRequest.title) {
          keyCounts[key, default: 0] += 1
        }
      }
      let dominantKey = keyCounts.max { lhs, rhs in
        if lhs.value != rhs.value { return lhs.value < rhs.value }
        return lhs.key > rhs.key
      }
      if let dominantKey, dominantKey.value > sorted.count / 2 {
        titles[sessionID] = "\(dominantKey.key) (\(sorted.count) PRs)"
      } else {
        let preview = sorted.prefix(3).map { "#\($0.number)" }.joined(separator: ", ")
        let suffix = sorted.count > 3 ? " +\(sorted.count - 3)" : ""
        titles[sessionID] = "Review \(sorted.count) PRs (\(preview)\(suffix))"
      }
    }
    return titles
  }

  func linkedPullRequestReferencesByItemID(
    provider: SessionProviderKind
  ) -> [String: [GitHubPullRequestURLReference]] {
    // Touch the observed source so views still update when launches change.
    _ = reviewSessionLaunchesByPullRequestID.count
    if let cached = linkedReferencesCache[provider] { return cached }
    var referencesByItemID: [String: [GitHubPullRequestURLReference]] = [:]
    let launches = sortedLaunches(for: provider)

    for launch in launches {
      guard let reference = GitHubPullRequestURLReference(urlString: launch.pullRequestURL) else {
        continue
      }

      let itemID: String
      if let sessionID = launch.sessionID {
        itemID = SidebarSessionItemID.monitored(provider: provider, sessionId: sessionID)
      } else if let pendingID = launch.pendingID {
        itemID = SidebarSessionItemID.pending(provider: provider, pendingId: pendingID)
      } else {
        continue
      }

      if referencesByItemID[itemID]?.contains(reference) != true {
        referencesByItemID[itemID, default: []].append(reference)
      }
    }
    linkedReferencesCache[provider] = referencesByItemID
    return referencesByItemID
  }

  func reviewLaunchesByItemID(
    provider: SessionProviderKind
  ) -> [String: GitHubReviewSessionLaunch] {
    _ = reviewSessionLaunchesByPullRequestID.count
    if let cached = reviewLaunchesCache[provider] { return cached }
    var launchesByItemID: [String: GitHubReviewSessionLaunch] = [:]
    let launches = sortedLaunches(for: provider)

    for launch in launches {
      let itemID: String
      if let sessionID = launch.sessionID {
        itemID = SidebarSessionItemID.monitored(provider: provider, sessionId: sessionID)
      } else if let pendingID = launch.pendingID {
        itemID = SidebarSessionItemID.pending(provider: provider, pendingId: pendingID)
      } else {
        continue
      }
      launchesByItemID[itemID] = launch
    }
    reviewLaunchesCache[provider] = launchesByItemID
    return launchesByItemID
  }

  private func sortedLaunches(for provider: SessionProviderKind) -> [GitHubReviewSessionLaunch] {
    reviewSessionLaunchesByPullRequestID.values
      .flatMap { $0 }
      .filter { $0.provider == provider }
      .sorted { lhs, rhs in
        if lhs.launchedAt != rhs.launchedAt {
          return lhs.launchedAt < rhs.launchedAt
        }
        let lhsNumber = GitHubPullRequestURLReference(urlString: lhs.pullRequestURL)?.number ?? .max
        let rhsNumber = GitHubPullRequestURLReference(urlString: rhs.pullRequestURL)?.number ?? .max
        if lhsNumber != rhsNumber {
          return lhsNumber < rhsNumber
        }
        return lhs.pullRequestURL < rhs.pullRequestURL
      }
  }

  func knownPullRequestsByURL() -> [String: GitHubProjectPullRequest] {
    _ = pullRequests.count
    if let cached = knownPullRequestsByURLCache { return cached }
    var byURL: [String: GitHubProjectPullRequest] = [:]
    for queue in cachedQueues.values {
      for pullRequest in queue.pullRequests {
        byURL[pullRequest.url.lowercased()] = pullRequest
      }
    }
    for pullRequest in pullRequests {
      byURL[pullRequest.url.lowercased()] = pullRequest
    }
    knownPullRequestsByURLCache = byURL
    return byURL
  }

  func knownPullRequestsByID() -> [String: GitHubProjectPullRequest] {
    _ = pullRequests.count
    if let cached = knownPullRequestsByIDCache { return cached }
    var byID: [String: GitHubProjectPullRequest] = [:]
    for queue in cachedQueues.values {
      for pullRequest in queue.pullRequests {
        byID[pullRequest.id] = pullRequest
      }
    }
    for pullRequest in pullRequests {
      byID[pullRequest.id] = pullRequest
    }
    knownPullRequestsByIDCache = byID
    return byID
  }

  private func upsert(_ launch: GitHubReviewSessionLaunch) {
    var launches = reviewSessionLaunchesByPullRequestID[launch.pullRequestID] ?? []
    launches.removeAll { $0.provider == launch.provider }
    launches.append(launch)
    reviewSessionLaunchesByPullRequestID[launch.pullRequestID] = launches
  }

  private func restoreReviewSessionLaunches() async {
    guard let sessionStore else { return }
    do {
      let associations = try await sessionStore.githubReviewSessionAssociations()
      reviewSessionLaunchesByPullRequestID = Dictionary(
        grouping: associations.compactMap(GitHubReviewSessionLaunch.init),
        by: \.pullRequestID
      )
      sessionLinkErrorMessage = nil
    } catch {
      sessionLinkErrorMessage =
        "Could not restore linked review sessions: \(error.localizedDescription)"
    }
  }

  private func persist(_ launch: GitHubReviewSessionLaunch) async {
    guard let sessionStore else { return }
    do {
      try await sessionStore.saveGitHubReviewSessionAssociation(launch.association)
      sessionLinkErrorMessage = nil
    } catch {
      sessionLinkErrorMessage =
        "Could not save the review session link: \(error.localizedDescription)"
    }
  }

  private func isReviewResult(
    _ result: SessionSearchResult,
    for pullRequest: GitHubProjectPullRequest
  ) -> Bool {
    guard let message = result.firstMessage,
      message.contains(pullRequest.url)
    else { return false }
    return message.localizedCaseInsensitiveContains("independent code review")
      || message.localizedCaseInsensitiveContains("Review this pull request independently")
      || message.localizedCaseInsensitiveContains("read-only review")
  }

  private func loadProjects() async {
    refreshGeneration += 1
    let generation = refreshGeneration
    isLoadingProjects = true
    errorMessage = nil
    recoveryIssue = nil
    do {
      let loadedProjects = try await service.listProjects()
      guard generation == refreshGeneration else { return }
      projects = loadedProjects
      normalizeSelection()
      restoreCachedPullRequests()
      persistCache()
      isLoadingProjects = false
      await refreshPullRequests()
    } catch {
      guard generation == refreshGeneration else { return }
      isLoadingProjects = false
      isShowingCachedPullRequests = !pullRequests.isEmpty
      presentRecoveryIssue(for: error)
    }
  }

  private func presentRecoveryIssue(for error: Error) {
    errorMessage = nil
    let issue = GitHubReviewRecoveryIssue.classify(error)
    recoveryIssue = issue
    guard issue.kind == .rateLimited else { return }
    // Say when the quota frees up; the lookup itself costs no quota.
    Task { [service] in
      let resetAt = await service.rateLimitResetDate()
      guard let resetAt, self.recoveryIssue?.kind == .rateLimited else { return }
      self.recoveryIssue = .rateLimited(resetAt: resetAt, details: issue.technicalDetails)
    }
  }

  private func normalizeSelection() {
    if !projects.contains(where: { $0.id == selectedProjectID }) {
      selectedProjectID =
        projects.first {
          $0.views.contains {
            $0.name.localizedCaseInsensitiveContains("code review")
          }
        }?.id ?? projects.first?.id
    }
    if !availableViews.contains(where: { $0.id == selectedViewID }) {
      selectedViewID = preferredView(in: selectedProject)?.id
    }
    if let selectedProjectID {
      defaults.set(selectedProjectID, forKey: DefaultsKey.projectID)
    }
    persistSelectedView()
  }

  private func preferredView(in project: GitHubReviewProject?) -> GitHubProjectView? {
    guard let project else { return nil }
    return project.views.first {
      $0.name.localizedCaseInsensitiveContains("code review")
    } ?? project.views.first {
      let filter = $0.filter?.lowercased() ?? ""
      return filter.contains("is:pr") && filter.contains("status:")
    } ?? project.views.first {
      $0.filter?.localizedCaseInsensitiveContains("is:pr") == true
    } ?? project.views.first
  }

  private func persistSelectedView() {
    if let selectedViewID {
      defaults.set(selectedViewID, forKey: DefaultsKey.viewID)
    } else {
      defaults.removeObject(forKey: DefaultsKey.viewID)
    }
  }

  private func restoreCache() {
    guard let data = defaults.data(forKey: DefaultsKey.cache),
      let cache = try? JSONDecoder().decode(ReviewCache.self, from: data)
    else { return }

    projects = cache.projects
    cachedQueues = cache.queues
    normalizeSelection()
    restoreCachedPullRequests()
  }

  private func restoreCachedPullRequests() {
    guard let selectedProjectID, let selectedViewID,
      let cachedQueue = cachedQueues[
        cacheKey(
          projectID: selectedProjectID,
          viewID: selectedViewID
        )]
    else {
      pullRequests = []
      cachedPullRequestsUpdatedAt = nil
      isShowingCachedPullRequests = false
      return
    }

    pullRequests = cachedQueue.pullRequests.filter { !$0.isDraft }
    cachedPullRequestsUpdatedAt = cachedQueue.updatedAt
    isShowingCachedPullRequests = true
  }

  private func persistCache() {
    let cache = ReviewCache(projects: projects, queues: cachedQueues)
    guard let data = try? JSONEncoder().encode(cache) else { return }
    defaults.set(data, forKey: DefaultsKey.cache)
  }

  private func clearSuppressedItemID(_ itemID: String, for pullRequestID: String) {
    guard var suppressed = suppressedSessionLinksByPullRequestID[pullRequestID],
      suppressed.remove(itemID) != nil
    else { return }
    if suppressed.isEmpty {
      suppressedSessionLinksByPullRequestID.removeValue(forKey: pullRequestID)
    } else {
      suppressedSessionLinksByPullRequestID[pullRequestID] = suppressed
    }
    persistSuppressedSessionLinks()
  }

  private func restoreSuppressedSessionLinks() {
    guard
      let raw = defaults.dictionary(forKey: DefaultsKey.suppressedSessionLinks) as? [String: [String]]
    else { return }
    suppressedSessionLinksByPullRequestID = raw.mapValues(Set.init)
  }

  private func persistSuppressedSessionLinks() {
    let raw = suppressedSessionLinksByPullRequestID
      .filter { !$0.value.isEmpty }
      .mapValues { Array($0).sorted() }
    defaults.set(raw, forKey: DefaultsKey.suppressedSessionLinks)
  }

  private func cacheKey(projectID: String, viewID: String) -> String {
    "\(projectID)::\(viewID)"
  }
}

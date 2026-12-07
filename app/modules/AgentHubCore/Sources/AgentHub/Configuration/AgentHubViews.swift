//
//  AgentHubViews.swift
//  AgentHub
//
//  Pre-configured view components for AgentHub
//

import AgentHubGitHub
import AgentWorkflowJiraCLI
import SwiftUI

// MARK: - RemoveTitleToolbarModifier

/// A view modifier that removes the toolbar title on macOS 15+
private struct RemoveTitleToolbarModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 15.0, *) {
      content.toolbar(removing: .title)
    } else {
      content
    }
  }
}

// MARK: - AgentHubOperationsView

/// The application-level workspace for structured ticket workflows and raw sessions.
public struct AgentHubOperationsView: View {
  @Environment(\.agentHub) private var agentHub
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.runtimeTheme) private var runtimeTheme
  @State private var section = AgentHubWorkspaceSection.workflows
  @State private var isResumingByID = false

  public init() {}

  public var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: DesignTokens.Spacing.md) {
        WorkspaceSwitcherBar(selection: $section)
        Spacer()
        if section == .workflows {
          StateChip(
            text: "Approval required before commit, push, or PR",
            systemImage: "hand.raised.fill"
          )
          .help("Workflow policy: a human approves every commit, push, and pull request")
        }
      }
      .padding(.horizontal, DesignTokens.Spacing.md)
      .frame(height: AgentHubLayout.topBarHeight)
      .background(
        Color.themedPanelBackground(for: colorScheme, theme: runtimeTheme)
      )

      Divider()
      NodeProcessGuardNotice()

      Group {
        switch section {
        case .workflows:
          if let agentHub {
            AgentWorkflowDashboardView(
              viewModel: agentHub.workflowDashboardViewModel,
              onOpenSession: { assignment in
                agentHub.globalSessionSelectionRouter.select(
                  providerKind: assignment.provider,
                  sessionId: assignment.session.id,
                  projectPath: assignment.session.projectPath,
                  session: assignment.session
                )
                section = .sessions
              },
              onCloseSession: { assignment in
                agentHub.sessionsViewModel(for: assignment.provider)
                  .stopMonitoring(session: assignment.session)
              },
              onStartSession: { workflowID, provider, initialPrompt in
                startSession(
                  in: workflowID,
                  provider: provider,
                  initialPrompt: initialPrompt,
                  agentHub: agentHub
                )
              },
              onCompareSessions: { request in
                agentHub.openWorkflowSessionComparison(request)
                section = .sessions
              }
            )
          } else {
            ContentUnavailableView(
              "AgentHub provider not found",
              systemImage: "exclamationmark.triangle"
            )
          }
        case .reviews:
          if let agentHub {
            GitHubReviewsView(
              viewModel: agentHub.gitHubReviewsViewModel,
              claudeSessionsViewModel: agentHub.claudeSessionsViewModel,
              codexSessionsViewModel: agentHub.codexSessionsViewModel,
              antigravitySessionsViewModel: agentHub.antigravitySessionsViewModel,
              onReview: { pullRequest, provider, template in
                await startReview(
                  pullRequest,
                  provider: provider,
                  template: template,
                  agentHub: agentHub
                )
              },
              onReviewChain: { pullRequests, chainTitle, provider in
                await startCombinedReview(
                  pullRequests,
                  chainTitle: chainTitle,
                  provider: provider,
                  agentHub: agentHub
                )
              },
              onOpenSession: { link in
                openReviewSession(link, agentHub: agentHub)
              }
            )
          } else {
            ContentUnavailableView(
              "AgentHub provider not found",
              systemImage: "exclamationmark.triangle"
            )
          }
        case .sprint:
          if let agentHub {
            JiraSprintView(
              viewModel: agentHub.jiraSprintViewModel,
              repositories: Self.allSelectedRepositories(agentHub),
              linkedSessions: agentHub.jiraLinkedSessions(),
              onStart: { ticket, provider, repositoryPath in
                await startJiraTicket(
                  ticket,
                  provider: provider,
                  repositoryPath: repositoryPath,
                  agentHub: agentHub
                )
              },
              onOpenSession: { agentHub.showSession($0) }
            )
          } else {
            ContentUnavailableView(
              "AgentHub provider not found",
              systemImage: "exclamationmark.triangle"
            )
          }
        case .sessions:
          AgentHubSessionsView()
        }
      }
    }
    .frame(
      minWidth: AgentHubLayout.windowMinWidth,
      maxWidth: .infinity,
      minHeight: AgentHubLayout.windowMinHeight,
      maxHeight: .infinity,
      alignment: .topLeading
    )
    .background(
      Color.adaptiveBackground(for: colorScheme, theme: runtimeTheme)
        .ignoresSafeArea()
    )
    .onChange(of: agentHub?.claudeSessionsViewModel.resolvedPendingSessionHistory ?? [:]) { _, resolutions in
      handleResolvedPendingSessions(resolutions, provider: .claude)
    }
    .onChange(of: agentHub?.codexSessionsViewModel.resolvedPendingSessionHistory ?? [:]) { _, resolutions in
      handleResolvedPendingSessions(resolutions, provider: .codex)
    }
    .onChange(of: agentHub?.antigravitySessionsViewModel.resolvedPendingSessionHistory ?? [:]) { _, resolutions in
      handleResolvedPendingSessions(resolutions, provider: .antigravity)
    }
    .task {
      guard let agentHub else { return }
      await agentHub.gitHubReviewsViewModel.loadSessionAssociations()
    }
    .onReceive(
      NotificationCenter.default.publisher(for: AgentHubAppCommand.resumeSessionByIDNotification)
    ) { _ in
      isResumingByID = true
    }
    .sheet(isPresented: $isResumingByID) {
      if let agentHub {
        ResumeSessionByIDSheet(
          onResume: { id in await resumeSession(id: id, agentHub: agentHub) },
          onDismiss: { isResumingByID = false }
        )
      }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: AgentHubAppCommand.selectWorkspaceNotification)
    ) { notification in
      guard let requestedSection = AgentHubAppCommand.workspaceSection(from: notification) else {
        return
      }
      section = requestedSection
    }
    .modifier(RemoveTitleToolbarModifier())
  }

  private func startSession(
    in workflowID: String,
    provider: SessionProviderKind,
    initialPrompt: String?,
    agentHub: AgentHubProvider
  ) {
    guard
      let workflow = agentHub.workflowDashboardViewModel.prepareManualSessionLaunch(
        workflowID: workflowID,
        provider: provider
      )
    else {
      return
    }

    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    let normalizedPath = WorktreeModuleResolver.normalizedDirectoryPath(workflow.repositoryPath)
    let existingWorktree = sessionsViewModel.selectedRepositories
      .flatMap(\.worktrees)
      .first {
        WorktreeModuleResolver.normalizedDirectoryPath($0.path) == normalizedPath
      }
    let launchTarget =
      existingWorktree
      ?? WorktreeBranch(
        name: workflow.branchName
          ?? URL(fileURLWithPath: normalizedPath).lastPathComponent,
        path: normalizedPath,
        isWorktree: workflow.branchName != nil
      )

    sessionsViewModel.addRepository(at: normalizedPath)
    let trimmedPrompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    sessionsViewModel.startNewSessionInHub(
      launchTarget,
      initialPrompt: trimmedPrompt?.isEmpty == false ? trimmedPrompt : "Work on \(workflow.name)."
    )
    if let pendingSessionID = sessionsViewModel.lastCreatedPendingId {
      agentHub.workflowDashboardViewModel.associateManualSessionLaunch(
        workflowID: workflowID,
        provider: provider,
        pendingSessionID: pendingSessionID
      )
    }
    section = .sessions
  }

  private func startReview(
    _ pullRequest: GitHubProjectPullRequest,
    provider: SessionProviderKind,
    template: GitHubPromptTemplate,
    agentHub: AgentHubProvider
  ) async {
    guard let project = agentHub.gitHubReviewsViewModel.selectedProject,
      let view = agentHub.gitHubReviewsViewModel.selectedView
    else { return }

    let repositories = Self.allSelectedRepositories(agentHub)
    guard
      let repositoryPath = localRepositoryPath(
        named: pullRequest.repositoryName,
        repositories: repositories
      )
    else {
      agentHub.gitHubReviewsViewModel.presentLaunchError(
        "No local checkout found for \(pullRequest.repositoryNameWithOwner). Add that repository in Sessions first."
      )
      return
    }

    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    let normalizedPath = WorktreeModuleResolver.normalizedDirectoryPath(repositoryPath)
    let target = WorktreeBranch(
      name: pullRequest.title,
      path: normalizedPath,
      isWorktree: false,
      isExpanded: true
    )
    let prompt = GitHubPromptLibrary.shared.renderedPrompt(
      template: template,
      context: GitHubPromptContext(
        pullRequest: pullRequest,
        project: project,
        view: view,
        provider: provider
      )
    )

    sessionsViewModel.addRepository(at: normalizedPath)
    guard
      let pendingID = sessionsViewModel.startAutomatedSessionInHub(
        target,
        initialPrompt: prompt
      )
    else {
      agentHub.gitHubReviewsViewModel.presentLaunchError(
        "Could not start the \(provider.rawValue) pull request session."
      )
      return
    }
    await agentHub.gitHubReviewsViewModel.registerReviewLaunch(
      for: pullRequest,
      provider: provider,
      pendingID: pendingID,
      projectPath: normalizedPath,
      launchKind: template.builtInKind
    )
    await agentHub.gitHubReviewsViewModel.resolveReviewLaunches(
      sessionsViewModel.resolvedPendingSessionHistory,
      provider: provider
    )
    applyReviewSessionTitles(provider: provider, agentHub: agentHub)
  }

  private func startCombinedReview(
    _ pullRequests: [GitHubProjectPullRequest],
    chainTitle: String?,
    provider: SessionProviderKind,
    agentHub: AgentHubProvider
  ) async {
    guard !pullRequests.isEmpty,
      let project = agentHub.gitHubReviewsViewModel.selectedProject,
      let view = agentHub.gitHubReviewsViewModel.selectedView
    else { return }

    let repositories = Self.allSelectedRepositories(agentHub)
    let matchedPath = pullRequests.lazy.compactMap { pullRequest in
      localRepositoryPath(named: pullRequest.repositoryName, repositories: repositories)
    }.first ?? repositories.first?.path

    guard let repositoryPath = matchedPath else {
      agentHub.gitHubReviewsViewModel.presentLaunchError(
        "No local checkout found for \(pullRequests.map(\.repositoryNameWithOwner).joined(separator: ", ")). Add a repository in Sessions first."
      )
      return
    }

    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    let normalizedPath = WorktreeModuleResolver.normalizedDirectoryPath(repositoryPath)
    let targetName =
      chainTitle
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .flatMap { $0.isEmpty ? nil : $0 }
      ?? "\(pullRequests.count) PRs"
    let target = WorktreeBranch(
      name: targetName,
      path: normalizedPath,
      isWorktree: false,
      isExpanded: true
    )
    let prompt = GitHubPromptLibrary.shared.renderedCombinedReviewPrompt(
      pullRequests: pullRequests,
      chainTitle: chainTitle,
      project: project,
      view: view,
      provider: provider
    )

    sessionsViewModel.addRepository(at: normalizedPath)
    guard
      let pendingID = sessionsViewModel.startAutomatedSessionInHub(
        target,
        initialPrompt: prompt
      )
    else {
      agentHub.gitHubReviewsViewModel.presentLaunchError(
        "Could not start the \(provider.rawValue) combined pull request review session."
      )
      return
    }
    await agentHub.gitHubReviewsViewModel.registerCombinedReviewLaunch(
      for: pullRequests,
      provider: provider,
      pendingID: pendingID,
      projectPath: normalizedPath,
      launchKind: .independentReview
    )
    await agentHub.gitHubReviewsViewModel.resolveReviewLaunches(
      sessionsViewModel.resolvedPendingSessionHistory,
      provider: provider
    )
    applyReviewSessionTitles(provider: provider, agentHub: agentHub)
  }

  /// A pending launch resolved to a real session: hand the id to the review
  /// tracker and apply any Jira-provided session name.
  private func handleResolvedPendingSessions(_ resolutions: [UUID: String], provider: SessionProviderKind) {
    guard let agentHub else { return }
    Task {
      await agentHub.gitHubReviewsViewModel.resolveReviewLaunches(resolutions, provider: provider)
      applyReviewSessionTitles(provider: provider, agentHub: agentHub)
    }
    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    for (sessionID, name) in agentHub.jiraSprintViewModel.takeSessionNames(resolved: resolutions) {
      sessionsViewModel.setCustomName(name, forSessionId: sessionID)
    }
  }

  /// Tracked repositories of every provider, merged and deduplicated.
  private static func allSelectedRepositories(_ agentHub: AgentHubProvider) -> [SelectedRepository] {
    var repositories: [SelectedRepository] = []
    for provider in SessionProviderKind.allCases {
      repositories += agentHub.sessionsViewModel(for: provider).selectedRepositories
    }
    return WorktreeModuleResolver.mergedRepositories(repositories)
  }

  /// Looks the id up in every provider at once and opens whichever has it.
  private func resumeSession(id: String, agentHub: AgentHubProvider) async -> Bool {
    async let claude = agentHub.claudeSessionsViewModel.resumeSession(id: id)
    async let codex = agentHub.codexSessionsViewModel.resumeSession(id: id)
    async let antigravity = agentHub.antigravitySessionsViewModel.resumeSession(id: id)
    let (claudeSession, codexSession, antigravitySession) = await (claude, codex, antigravity)
    guard let session = claudeSession ?? codexSession ?? antigravitySession else { return false }
    let provider: SessionProviderKind =
      claudeSession != nil ? .claude : codexSession != nil ? .codex : .antigravity
    agentHub.globalSessionSelectionRouter.select(
      providerKind: provider,
      sessionId: session.id,
      projectPath: session.projectPath,
      session: session
    )
    section = .sessions
    return true
  }

  private func startJiraTicket(
    _ ticket: JiraTicketSnapshot,
    provider: SessionProviderKind,
    repositoryPath: String,
    agentHub: AgentHubProvider
  ) async {
    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    let normalizedPath = WorktreeModuleResolver.normalizedDirectoryPath(repositoryPath)
    let prompt = await agentHub.jiraSprintViewModel.launchPrompt(for: ticket)

    sessionsViewModel.addRepository(at: normalizedPath)
    sessionsViewModel.startNewSessionInHub(
      WorktreeBranch(
        name: ticket.key,
        path: normalizedPath,
        isWorktree: false,
        isExpanded: true
      ),
      initialPrompt: prompt
    )
    if let pendingID = sessionsViewModel.lastCreatedPendingId {
      agentHub.jiraSprintViewModel.registerPendingSession(pendingID, for: ticket)
    }
    section = .sessions
    // An agent picking up a To do ticket means work started.
    await agentHub.jiraSprintViewModel.markInProgressIfNeeded(ticket.key)
  }

  private func applyReviewSessionTitles(
    provider: SessionProviderKind,
    agentHub: AgentHubProvider
  ) {
    let sessionsViewModel = agentHub.sessionsViewModel(for: provider)
    for (sessionID, title) in agentHub.gitHubReviewsViewModel.linkedSessionTitles(
      provider: provider
    ) {
      let existingName = sessionsViewModel.sessionCustomNames[sessionID]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard existingName?.isEmpty ?? true else { continue }
      sessionsViewModel.setCustomName(title, forSessionId: sessionID)
    }
  }

  private func openReviewSession(
    _ link: GitHubReviewSessionLink,
    agentHub: AgentHubProvider
  ) {
    let sessionsViewModel = agentHub.sessionsViewModel(for: link.provider)
    if !link.isPending, !sessionsViewModel.isMonitoring(sessionId: link.session.id) {
      sessionsViewModel.startMonitoring(session: link.session)
    }
    agentHub.globalSessionSelectionRouter.select(
      providerKind: link.provider,
      sessionId: link.session.id,
      projectPath: link.session.projectPath,
      itemId: link.itemID,
      session: link.isPending ? nil : link.session
    )
    section = .sessions
  }

  private func localRepositoryPath(
    named repositoryName: String,
    repositories: [SelectedRepository]
  ) -> String? {
    if let repository = repositories.first(where: {
      $0.name.localizedCaseInsensitiveCompare(repositoryName) == .orderedSame
        || URL(fileURLWithPath: $0.path).lastPathComponent
          .localizedCaseInsensitiveCompare(repositoryName) == .orderedSame
    }) {
      return repository.path
    }

    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = [
      "\(home)/LocalDocuments/Github/\(repositoryName)",
      "\(home)/Documents/GitHub/\(repositoryName)",
      "\(home)/Developer/\(repositoryName)",
      "\(home)/Projects/\(repositoryName)",
    ]
    return candidates.first { candidate in
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
        && isDirectory.boolValue
        && FileManager.default.fileExists(atPath: "\(candidate)/.git")
    }
  }
}

// MARK: - AgentHubSessionsView

/// Pre-configured sessions view that reads from the environment
///
/// This view automatically gets its dependencies from the AgentHub provider
/// in the environment. Make sure to apply `.agentHub()` modifier to a parent view.
///
/// ## Example
/// ```swift
/// WindowGroup {
///   AgentHubSessionsView()
///     .agentHub(provider)
/// }
/// ```
public struct AgentHubSessionsView: View {
  @Environment(\.agentHub) private var agentHub
  @State private var columnVisibility: NavigationSplitViewVisibility = .all

  public init() {}

  public var body: some View {
    if let provider = agentHub {
      sessionsListView(provider: provider)
    } else {
      missingProviderView
    }
  }

  @ViewBuilder
  private func sessionsListView(provider: AgentHubProvider) -> some View {
    MultiProviderSessionsListView(
      claudeViewModel: provider.claudeSessionsViewModel,
      codexViewModel: provider.codexSessionsViewModel,
      antigravityViewModel: provider.antigravitySessionsViewModel,
      workspaceViewModel: provider.agentWorkspacesViewModel,
      columnVisibility: $columnVisibility,
      intelligenceViewModel: provider.intelligenceViewModel,
      worktreeBranchNamingService: provider.worktreeBranchNamingService,
      worktreeSuccessSoundService: provider.worktreeSuccessSoundService
    )
    .frame(minWidth: AgentHubLayout.windowMinWidth, minHeight: AgentHubLayout.windowMinHeight)
    .modifier(RemoveTitleToolbarModifier())
    .task {
      provider.startWorktreeLaunchRequestMonitoring()
    }
  }

  private var missingProviderView: some View {
    VStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle")
        .font(.largeTitle)
        .foregroundStyle(.secondary)
      Text("AgentHub provider not found")
        .font(.headline)
      Text("Add .agentHub() modifier to a parent view")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - AgentHubMenuBarContent

/// Pre-configured menu bar content for MenuBarExtra
///
/// Use this as the content of a MenuBarExtra to show global stats.
///
/// ## Example
/// ```swift
/// MenuBarExtra("Stats", systemImage: "sparkle") {
///   AgentHubMenuBarContent()
///     .environment(\.agentHub, provider)
/// }
/// ```
public struct AgentHubMenuBarContent: View {
  @Environment(\.agentHub) private var agentHub

  public init() {}

  public var body: some View {
    if let provider = agentHub {
      GlobalStatsMenuView(
        claudeService: provider.statsService,
        codexService: provider.codexStatsService,
        antigravityService: provider.antigravityStatsService,
        sessionsViewModel: provider.sessionsViewModel
      )
    } else {
      Text("AgentHub provider not found")
        .foregroundStyle(.secondary)
    }
  }
}

// MARK: - AgentHubMenuBarLabel

/// Pre-configured label for MenuBarExtra
///
/// Shows an icon with token count in the menu bar.
///
/// ## Example
/// ```swift
/// @State private var provider = AgentHubProvider()
///
/// MenuBarExtra {
///   AgentHubMenuBarContent()
///     .environment(\.agentHub, provider)
/// } label: {
///   AgentHubMenuBarLabel(provider: provider)
/// }
/// ```
public struct AgentHubMenuBarLabel: View {
  let provider: AgentHubProvider

  public init(provider: AgentHubProvider) {
    self.provider = provider
  }

  public var body: some View {
    Image("AgentHubMenuBarIcon", bundle: .main)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .frame(width: 18, height: 18)
  }
}

// MARK: - WorkspaceSwitcherBar

/// Owns the live counts so only this bar re-renders when sessions change, not
/// the whole workspace (its body reads session state that updates constantly).
private struct WorkspaceSwitcherBar: View {
  @Binding var selection: AgentHubWorkspaceSection
  @Environment(\.agentHub) private var agentHub

  var body: some View {
    WorkspaceSwitcher(selection: $selection, items: items)
  }

  private var items: [WorkspaceSwitcherItem] {
    let activeSessions = agentHub.map {
      $0.claudeSessionsViewModel.monitoredSessionIds.count
        + $0.codexSessionsViewModel.monitoredSessionIds.count
        + $0.antigravitySessionsViewModel.monitoredSessionIds.count
    }
    return [
      WorkspaceSwitcherItem(
        section: .workflows, systemImage: "point.3.connected.trianglepath.dotted", shortcut: "1",
        count: nil),
      WorkspaceSwitcherItem(
        section: .reviews, systemImage: "arrow.triangle.pull", shortcut: "2",
        count: agentHub?.gitHubReviewsViewModel.pullRequests.count),
      WorkspaceSwitcherItem(
        section: .sessions, systemImage: "terminal", shortcut: "3", count: activeSessions),
      WorkspaceSwitcherItem(
        section: .sprint, systemImage: "rectangle.split.3x1", shortcut: "4",
        count: agentHub?.jiraSprintViewModel.myOpenTicketCount),
    ]
  }
}

// MARK: - ResumeSessionByIDSheet

/// Paste a session id (or a `claude --resume …` / `codex resume …` / `agy --conversation …` command).
private struct ResumeSessionByIDSheet: View {
  let onResume: (String) async -> Bool
  let onDismiss: () -> Void

  @State private var text = ""
  @State private var isSearching = false
  @State private var notFound = false
  @FocusState private var isFocused: Bool

  private var sessionID: String? { CLISessionsViewModel.extractSessionID(from: text) }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Resume a session")
          .font(.geist(size: 15, weight: .semibold))
        Text("Paste a Claude, Codex or Antigravity session ID. A full resume command works too.")
          .font(.secondarySmall)
          .foregroundStyle(.secondary)
      }
      TextField("Session ID", text: $text)
        .textFieldStyle(.roundedBorder)
        .font(.jetBrainsMono(size: 12))
        .focused($isFocused)
        .onSubmit(resume)
        .onChange(of: text) { _, _ in notFound = false }
      if notFound {
        Label("No Claude, Codex or Antigravity session found with this ID.", systemImage: "questionmark.circle")
          .font(.secondarySmall)
          .foregroundStyle(.orange)
      } else if !text.isEmpty, sessionID == nil {
        Text("That doesn't look like a session ID.")
          .font(.secondarySmall)
          .foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: onDismiss)
          .keyboardShortcut(.cancelAction)
        Button(action: resume) {
          if isSearching { ProgressView().controlSize(.small) } else { Text("Resume") }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(sessionID == nil || isSearching)
      }
    }
    .padding(DesignTokens.Spacing.lg)
    .frame(width: 460)
    .onAppear { isFocused = true }
  }

  private func resume() {
    guard let sessionID, !isSearching else { return }
    isSearching = true
    Task {
      let found = await onResume(sessionID)
      isSearching = false
      if found { onDismiss() } else { notFound = true }
    }
  }
}

//
//  AgentHubProvider.swift
//  AgentHub
//
//  Central service provider for AgentHub
//

import AgentHubCLIKit
import AgentHubGitDiff
import AgentHubGitHub
import AgentHubVoice
import ClaudeCodeClient
import Foundation
import SimulatorPreview
import os

#if canImport(AppKit)
  import AppKit
#endif

/// Central service provider that manages all AgentHub services
///
/// `AgentHubProvider` provides lazy initialization of services and a single
/// factory for creating CLI process services. Use this instead of manually
/// creating and wiring services.
///
/// ## Example
/// ```swift
/// @State private var provider = AgentHubProvider()
///
/// var body: some Scene {
///   WindowGroup {
///     AgentHubSessionsView()
///       .agentHub(provider)
///   }
/// }
/// ```
@MainActor
public final class AgentHubProvider {
  // MARK: - Configuration

  /// The configuration used by this provider
  public let configuration: AgentHubConfiguration
  public let terminalBackend: EmbeddedTerminalBackend

  /// Factory used to construct embedded terminal surfaces for the chosen backend.
  /// The app target injects a Ghostty-aware factory; tests and standalone uses
  /// of `AgentHubCore` get the default factory which falls back to the regular
  /// SwiftTerm surface when `.ghostty` is selected.
  public let terminalSurfaceFactory: any EmbeddedTerminalSurfaceFactory
  private let globalSessionControlPanelPresenterFactory: GlobalSessionControlPanelPresenterFactory
  private let voiceHUDPresenterFactory: VoiceHUDPresenterFactory
  private let metadataStoreOverride: SessionMetadataStore?
  private let worktreeLaunchRequestMonitorOverride: (any WorktreeLaunchRequestMonitorProtocol)?
  private let worktreeDeletionRequestMonitorOverride: (any WorktreeDeletionRequestMonitorProtocol)?
  private let sessionNameRequestMonitorOverride: (any SessionNameRequestMonitorProtocol)?
  private let measurementRecordMonitorOverride: (any MeasurementRecordMonitorProtocol)?
  private let studioArtifactMonitorOverride: (any StudioArtifactMonitorProtocol)?

  // MARK: - Lazy Services

  /// Monitor service for tracking CLI sessions
  public private(set) lazy var monitorService: CLISessionMonitorService = .init(
    claudeDataPath: configuration.claudeDataPath, metadataStore: metadataStore)

  /// Monitor service for tracking Codex sessions
  public private(set) lazy var codexMonitorService: CodexSessionMonitorService = .init(
    codexDataPath: configuration.codexDataPath, metadataStore: metadataStore)

  /// Monitor service for tracking Antigravity conversations
  public private(set) lazy var antigravityMonitorService: AntigravitySessionMonitorService = .init(
    antigravityDataPath: configuration.antigravityDataPath, metadataStore: metadataStore)

  /// Git worktree service for branch/worktree operations
  public private(set) lazy var gitService: GitWorktreeService = .init()

  /// App-level occlusion state; views use it to stop repeating animations when
  /// no window is on screen.
  public private(set) lazy var appVisibilityMonitor: AppVisibilityMonitor = .init()

  /// Global stats service for Claude usage metrics
  public private(set) lazy var statsService: GlobalStatsService = .init(
    claudePath: configuration.claudeDataPath)

  /// Global stats service for Codex usage metrics
  public private(set) lazy var codexStatsService: CodexGlobalStatsService = .init(
    codexPath: configuration.codexDataPath)

  /// Codex file watcher for real-time monitoring
  private lazy var codexFileWatcher: CodexSessionFileWatcher = .init(
    codexPath: configuration.codexDataPath)

  /// Global stats service for Antigravity usage metrics
  public private(set) lazy var antigravityStatsService: AntigravityGlobalStatsService = .init(
    antigravityDataPath: configuration.antigravityDataPath)

  /// Antigravity transcript watcher for real-time monitoring
  private lazy var antigravityFileWatcher: AntigravitySessionFileWatcher = .init(
    antigravityDataPath: configuration.antigravityDataPath)

  /// Claude file watcher for real-time monitoring. Wired to the approval hook
  /// sidecar so pending-approval state can be surfaced while Claude Code CLI
  /// buffers its JSONL writes.
  private lazy var claudeFileWatcher: SessionFileWatcher = .init(
    claudePath: configuration.claudeDataPath,
    hookSidecarWatcher: claudeHookSidecarWatcher
  )

  /// Shared claim store gating the approval hook script.
  public private(set) lazy var approvalClaimStore: any ApprovalClaimStoreProtocol =
    ApprovalClaimStore()

  /// Watches the approval sidecar directory populated by the installed hook.
  public private(set) lazy var claudeHookSidecarWatcher: any ClaudeHookSidecarWatcherProtocol =
    ClaudeHookSidecarWatcher()

  /// Installs/uninstalls the AgentHub approval hook per worktree.
  public private(set) lazy var claudeHookInstaller: any ClaudeHookInstallerProtocol = {
    guard let metadataStore else {
      AppLogger.session.error(
        "[ClaudeHook] SessionMetadataStore unavailable; approval hook installation disabled")
      return NoOpClaudeHookInstaller()
    }
    return ClaudeHookInstaller(stateStore: metadataStore)
  }()

  /// Claude search service
  private lazy var claudeSearchService: GlobalSearchService = .init(
    claudeDataPath: configuration.claudeDataPath)

  /// Codex search service
  private lazy var codexSearchService: CodexSearchService = .init(
    codexDataPath: configuration.codexDataPath)

  /// Antigravity search service
  private lazy var antigravitySearchService: AntigravitySearchService = .init(
    antigravityDataPath: configuration.antigravityDataPath)

  /// Display settings for stats visualization
  public private(set) lazy var displaySettings: StatsDisplaySettings = .init(
    configuration.statsDisplayMode)

  /// Cached project-level detector for web preview button visibility.
  lazy var webPreviewCandidateService: any WebPreviewCandidateServiceProtocol =
    WebPreviewCandidateService.shared

  /// Discovers and routes MCP App UI resources exposed by configured MCP servers.
  public private(set) lazy var mcpAppDiscoveryService: any MCPAppDiscoveryServiceProtocol =
    MCPAppDiscoveryService.shared

  /// Cached project-level detector for inline diff tab visibility.
  lazy var diffAvailabilityService: any DiffAvailabilityServiceProtocol = DiffAvailabilityService
    .shared

  /// Live in-app iOS Simulator capture/streaming. All capture stays in-process;
  /// no network, no Screen Recording/Accessibility permissions. See the
  /// `SimulatorPreview` module README for the privacy contract.
  public private(set) lazy var simulatorStreamService: any SimulatorStreamServiceProtocol =
    SimulatorStreamService.shared

  /// Session metadata store for user-provided session names
  public private(set) lazy var metadataStore: SessionMetadataStore? = {
    if let metadataStoreOverride {
      return metadataStoreOverride
    }
    do {
      return try SessionMetadataStore()
    } catch {
      AppLogger.session.error(
        "Failed to create SessionMetadataStore: \(error.localizedDescription)")
      return nil
    }
  }()

  /// AI configuration service for provider-specific session defaults
  public private(set) lazy var aiConfigService: (any AIConfigServiceProtocol)? = {
    guard let store = metadataStore else { return nil }
    return AIConfigService(metadataStore: store)
  }()

  /// Saved context profiles (per-project and personal) for curated launch context
  public private(set) lazy var contextProfileService: (any ContextProfileServiceProtocol)? = {
    guard let store = metadataStore else { return nil }
    return ContextProfileService(metadataStore: store)
  }()

  /// Shared `claude -p` invocation service used by short, non-interactive
  /// callers (branch naming, session investigation, etc.).
  public private(set) lazy var programmaticClaudeService: any ClaudeProgrammaticServiceProtocol =
    ClaudeProgrammaticService(
      additionalPaths: ClaudeCodePathResolver.searchPaths(
        additionalPaths: configuration.additionalCLIPaths)
    )

  /// Claude-backed service for naming launcher-generated worktree branches.
  public private(set) lazy var worktreeBranchNamingService:
    any WorktreeBranchNamingServiceProtocol = ClaudeWorktreeBranchNamingService(
      programmaticService: programmaticClaudeService)

  /// Claude-backed local audit of AgentHub's current session/worktree state.
  public private(set) lazy var sessionInvestigationService:
    any SessionInvestigationServiceProtocol = ClaudeSessionInvestigationService(
      programmaticService: programmaticClaudeService)

  /// Success sound service for completed launcher-created worktrees.
  public private(set) lazy var worktreeSuccessSoundService:
    any WorktreeSuccessSoundServiceProtocol = WorktreeSuccessSoundService()

  /// Watches requests written by the bundled `agenthub` helper.
  public private(set) lazy var worktreeLaunchRequestMonitor:
    any WorktreeLaunchRequestMonitorProtocol =
      worktreeLaunchRequestMonitorOverride ?? WorktreeLaunchRequestMonitor()

  /// Watches worktree deletion cleanup requests written by the bundled `agenthub` helper.
  public private(set) lazy var worktreeDeletionRequestMonitor:
    any WorktreeDeletionRequestMonitorProtocol =
      worktreeDeletionRequestMonitorOverride ?? WorktreeDeletionRequestMonitor()

  /// Watches session-name requests written by the bundled `agenthub` MCP server.
  public private(set) lazy var sessionNameRequestMonitor: any SessionNameRequestMonitorProtocol =
    sessionNameRequestMonitorOverride ?? SessionNameRequestMonitor()

  public private(set) lazy var worktreeLaunchRequestHandler:
    any WorktreeLaunchRequestHandlingProtocol = WorktreeLaunchRequestHandler(
      claudeViewModel: claudeSessionsViewModel,
      codexViewModel: codexSessionsViewModel,
      antigravityViewModel: antigravitySessionsViewModel
    )

  public private(set) lazy var worktreeDeletionRequestHandler:
    any WorktreeDeletionRequestHandlingProtocol = WorktreeDeletionRequestHandler(
      claudeViewModel: claudeSessionsViewModel,
      codexViewModel: codexSessionsViewModel,
      antigravityViewModel: antigravitySessionsViewModel
    )

  public private(set) lazy var sessionNameRequestHandler: any SessionNameRequestHandlingProtocol =
    SessionNameRequestHandler(
      claudeTarget: claudeSessionsViewModel,
      codexTarget: codexSessionsViewModel,
      antigravityTarget: antigravitySessionsViewModel
    )

  /// Watches measurement records written by the bundled `agenthub` MCP server.
  public private(set) lazy var measurementRecordMonitor: any MeasurementRecordMonitorProtocol = measurementRecordMonitorOverride ?? MeasurementRecordMonitor()

  public private(set) lazy var measurementRecordHandler: any MeasurementRecordHandlingProtocol = MeasurementRecordHandler(
    claudeTarget: claudeSessionsViewModel,
    codexTarget: codexSessionsViewModel,
    antigravityTarget: antigravitySessionsViewModel
  )

  /// Studio artifacts for every project, shared by both provider view models.
  /// Paths resolve through `AgentHubApplicationSupport` so a test process never
  /// touches the real index or document store; the CLI computes the same
  /// directory from `AGENTHUB_APP_SUPPORT_DIR` / Application Support.
  public private(set) lazy var studioLibrary: StudioLibrary = StudioLibrary(
    persistence: metadataStore,
    index: StudioIndexStore(
      directoryURL: AgentHubApplicationSupport.baseDirectoryURL.appendingPathComponent("studio-index", isDirectory: true)
    )
  )

  /// Watches Studio artifacts written by the bundled `agenthub` MCP server.
  public private(set) lazy var studioArtifactMonitor: any StudioArtifactMonitorProtocol = studioArtifactMonitorOverride
    ?? StudioArtifactMonitor(queue: StudioArtifactQueue(
      directoryURL: AgentHubApplicationSupport.baseDirectoryURL.appendingPathComponent("studio-records", isDirectory: true)
    ))

  public private(set) lazy var studioArtifactHandler: any StudioArtifactHandlingProtocol = StudioArtifactHandler(
    claudeTarget: claudeSessionsViewModel,
    codexTarget: codexSessionsViewModel,
    antigravityTarget: antigravitySessionsViewModel
  )

  /// Watches the worktree-progress sidecar directory the `agenthub` CLI writes
  /// during MCP-initiated creations, so the app can surface live git progress.
  public private(set) lazy var worktreeProgressSidecarWatcher:
    any WorktreeProgressSidecarWatcherProtocol = WorktreeProgressSidecarWatcher()

  /// Posts the "worktrees ready" macOS notification when a batch completes.
  public private(set) lazy var worktreeReadyNotificationService:
    any WorktreeReadyNotificationServiceProtocol = WorktreeReadyNotificationService()

  /// App-wide coordinator unifying worktree creation progress (side panel + MCP)
  /// for the top bar; fires the completion sound/notification once per batch.
  public private(set) lazy var worktreeGenerationProgressCoordinator:
    WorktreeGenerationProgressCoordinator = .init(
      soundService: worktreeSuccessSoundService,
      notificationService: worktreeReadyNotificationService
    )

  private var isWorktreeLaunchRequestMonitoringStarted = false
  private var isWorktreeDeletionRequestMonitoringStarted = false
  private var isSessionNameRequestMonitoringStarted = false
  private var isMeasurementRecordMonitoringStarted = false
  private var isStudioArtifactMonitoringStarted = false
  private var isWorktreeProgressMonitoringStarted = false

  // MARK: - GitHub Integration

  /// GitHub CLI service for PR/issue operations
  public private(set) lazy var gitHubService: any GitHubCLIServiceProtocol = GitHubCLIService()

  /// Reads GitHub Projects, their saved views, and matching review pull requests.
  public private(set) lazy var gitHubProjectReviewService: any GitHubProjectReviewServiceProtocol =
    GitHubProjectReviewService()

  /// Shared session-card GitHub quick access coordinator
  public private(set) lazy var gitHubQuickAccessCoordinator:
    any SessionGitHubQuickAccessCoordinatorProtocol = SessionGitHubQuickAccessCoordinator(
      service: gitHubService)

  /// Shared GitHub PR/check observation service for panels and session rows
  public private(set) lazy var gitHubPRObservationService: any GitHubPRObservationServiceProtocol =
    GitHubPRObservationService(service: gitHubService)

  /// Fetches failing CI logs and composes the "Fix CI" agent prompt
  public private(set) lazy var gitHubCIFixService: any GitHubCIFixServiceProtocol =
    GitHubCIFixService(service: gitHubService)

  /// Posts macOS notifications when an observed PR's CI starts failing
  public private(set) lazy var gitHubCIFailureNotifier: any GitHubCIFailureNotifierProtocol =
    GitHubCIFailureNotifier()

  /// Routes CI-failure notification taps into the monitoring UI
  public private(set) lazy var gitHubCIFailureActionRouter: GitHubCIFailureActionRouter = .init()

  /// Manual sidebar origin overrides (`My Work` / `PR Reviews`), observable by SwiftUI.
  let sessionOriginOverrideStore = SidebarSessionOriginOverrideStore()

  public var sessionOriginOverrides: [String: String] {
    sessionOriginOverrideStore.overrides
  }

  func sessionOriginOverride(for itemID: String) -> SidebarSessionOrigin? {
    sessionOriginOverrideStore.override(for: itemID)
  }

  func setSessionOriginOverride(_ origin: SidebarSessionOrigin?, for itemID: String) {
    sessionOriginOverrideStore.setOverride(origin, for: itemID)
  }

  // MARK: - Global Session Control Panel

  /// Routes global-panel session selections into the main sessions UI.
  public private(set) lazy var globalSessionSelectionRouter: GlobalSessionSelectionRouter = .init()

  public func openWorkflowSessionComparison(_ request: WorkflowSessionComparisonRequest) {
    for target in [request.implementation, request.review] {
      let viewModel =
        sessionsViewModel(for: target.providerKind)
      if !viewModel.isMonitoring(sessionId: target.session.id) {
        viewModel.startMonitoring(session: target.session)
      }
      if target.providerKind == .codex {
        viewModel.ensureLiveMonitoring(sessionId: target.session.id)
      }
    }
    globalSessionSelectionRouter.compare(request)
  }

  /// Coordinates the opt-in global hotkey and floating sessions panel.
  public private(set) lazy var globalSessionControlPanelCoordinator:
    GlobalSessionControlPanelCoordinator = .init(provider: self)

  public func makeGlobalSessionControlPanelPresenter(
    defaults: UserDefaults = .standard
  ) -> any GlobalSessionControlPanelPresenting {
    globalSessionControlPanelPresenterFactory(self, defaults)
  }

  // MARK: - Voice

  public private(set) lazy var secretsStore: any SecretsStoring =
    KeychainSecretsStore()

  public private(set) lazy var openAIKeyProvider: any OpenAIKeyProviding =
    OpenAIKeyProvider(store: secretsStore)

  public private(set) lazy var realtimeVoiceEngine: RealtimeVoiceEngine = .init()

  public private(set) lazy var voiceSessionTargetResolver:
    VoiceSessionTargetResolver = .init(
      claudeViewModel: claudeSessionsViewModel,
      codexViewModel: codexSessionsViewModel,
      antigravityViewModel: antigravitySessionsViewModel,
      selectionRouter: globalSessionSelectionRouter
    )

  public private(set) lazy var voiceToolExecutor: VoiceAgentToolExecutor = .init(
    claudeViewModel: claudeSessionsViewModel,
    codexViewModel: codexSessionsViewModel,
    antigravityViewModel: antigravitySessionsViewModel,
    selectionRouter: globalSessionSelectionRouter,
    targetResolver: voiceSessionTargetResolver
  )

  public private(set) lazy var voiceToolCatalog: any VoiceToolCataloging =
    VoiceToolCatalog(
      executor: voiceToolExecutor,
      onBackgroundWaitCountChanged: { [weak self] count in
        self?.realtimeVoiceEngine.setAwaitingBackgroundWork(count > 0)
      }
    ) { [weak self] update in
      self?.realtimeVoiceEngine.pushBackgroundUpdate(update)
    }

  public private(set) lazy var voiceControlCoordinator:
    VoiceControlCoordinator = .init(provider: self)

  public func makeVoiceHUDPresenter(
    defaults: UserDefaults = .standard
  ) -> any VoiceHUDPresenting {
    voiceHUDPresenterFactory(self, defaults)
  }

  // MARK: - Theme Management

  /// Theme manager for YAML and built-in themes
  public private(set) lazy var themeManager: ThemeManager = .init()

  // MARK: - View Models

  /// Claude sessions view model - created lazily and cached
  public private(set) lazy var claudeSessionsViewModel: CLISessionsViewModel =
    makeSessionsViewModel(providerKind: .claude)

  /// Codex sessions view model - created lazily and cached
  public private(set) lazy var codexSessionsViewModel: CLISessionsViewModel = makeSessionsViewModel(
    providerKind: .codex)

  /// Antigravity sessions view model - created lazily and cached
  public private(set) lazy var antigravitySessionsViewModel: CLISessionsViewModel =
    makeSessionsViewModel(providerKind: .antigravity)

  /// Sessions view model for a provider.
  public func sessionsViewModel(for provider: SessionProviderKind) -> CLISessionsViewModel {
    switch provider {
    case .claude: return claudeSessionsViewModel
    case .codex: return codexSessionsViewModel
    case .antigravity: return antigravitySessionsViewModel
    }
  }

  /// Live workflow projection derived from the real Claude and Codex sessions.
  public private(set) lazy var workflowDashboardViewModel: AgentWorkflowDashboardViewModel = {
    do {
      return AgentWorkflowDashboardViewModel(
        runtime: try AgentWorkflowRuntime(),
        claudeSessionsViewModel: claudeSessionsViewModel,
        codexSessionsViewModel: codexSessionsViewModel,
        antigravitySessionsViewModel: antigravitySessionsViewModel,
        gitHubService: gitHubService
      )
    } catch {
      return AgentWorkflowDashboardViewModel(
        runtime: nil,
        startupError: "Could not open workflow storage: \(error.localizedDescription)",
        claudeSessionsViewModel: claudeSessionsViewModel,
        codexSessionsViewModel: codexSessionsViewModel,
        antigravitySessionsViewModel: antigravitySessionsViewModel,
        gitHubService: gitHubService
      )
    }
  }()

  /// Project-driven queue of pull requests that are ready for independent review.
  public private(set) lazy var gitHubReviewsViewModel: GitHubReviewsViewModel = .init(
    service: gitHubProjectReviewService,
    sessionStore: metadataStore
  )

  /// Reads session transcripts into chat items, incrementally per file.
  public private(set) lazy var chatTranscriptReader: any ChatTranscriptReading = ChatTranscriptReader()

  /// Subagents a session started (Claude Task agents, Codex spawn_agent threads).
  public private(set) lazy var subagentDiscoveryService: any SubagentDiscoveryServiceProtocol =
    SubagentDiscoveryService(codexDataPath: configuration.codexDataPath)

  /// Open-sprint Jira tickets that can be handed to Claude or Codex.
  public private(set) lazy var jiraSprintViewModel: JiraSprintViewModel = {
    let viewModel = JiraSprintViewModel(
      pullRequestSearch: gitHubProjectReviewService,
      gitHubOwner: { [weak self] repositoryPath in
        self?.gitHubReviewsViewModel.selectedProject?.ownerLogin
          ?? repositoryPath.flatMap(GitHubRemoteOwner.owner(ofRepositoryAt:))
      }
    )
    viewModel.onTicketDone = { [weak self] key in
      await self?.cleanUpLocalWork(forDoneTicket: key)
    }
    return viewModel
  }()

  /// Bridges provider-neutral workspaces to Claude and Codex monitoring.
  public private(set) lazy var agentWorkspaceSessionCoordinator:
    any AgentWorkspaceSessionCoordinating = AgentWorkspaceSessionCoordinator(
      claudeViewModel: claudeSessionsViewModel,
      codexViewModel: codexSessionsViewModel,
      antigravityViewModel: antigravitySessionsViewModel
    )

  /// Provider-neutral, lazily mounted Ghostty workspaces.
  public private(set) lazy var agentWorkspacesViewModel: AgentWorkspacesViewModel =
    AgentWorkspacesViewModel(
      store: metadataStore,
      metadataStore: metadataStore,
      terminalSurfaceFactory: terminalSurfaceFactory,
      sessionCoordinator: agentWorkspaceSessionCoordinator,
      detectionService: AccessorySessionDetectionService(
        claudeDataPath: configuration.claudeDataPath,
        codexDataPath: configuration.codexDataPath,
        antigravityDataPath: configuration.antigravityDataPath
      )
    )

  /// Backwards-compatible default sessions view model (Claude)
  public private(set) lazy var sessionsViewModel: CLISessionsViewModel = claudeSessionsViewModel

  /// Intelligence view model - created lazily and cached
  public private(set) lazy var intelligenceViewModel: IntelligenceViewModel = .init(
    processService: createProcessService())

  // MARK: - Initialization

  /// Creates a provider with the specified configuration
  /// - Parameters:
  ///   - configuration: Configuration for services. Defaults to `.default`
  ///   - terminalSurfaceFactory: Optional factory override. Defaults to a
  ///     parameterless `DefaultEmbeddedTerminalSurfaceFactory()` which falls
  ///     back to the regular backend when `.ghostty` is selected. The app
  ///     target should pass a Ghostty-aware factory.
  public init(
    configuration: AgentHubConfiguration = .default,
    terminalSurfaceFactory: any EmbeddedTerminalSurfaceFactory = DefaultEmbeddedTerminalSurfaceFactory(),
    globalSessionControlPanelPresenterFactory: @escaping GlobalSessionControlPanelPresenterFactory = { _, _ in
      NoOpGlobalSessionControlPanelPresenter()
    },
    voiceHUDPresenterFactory: @escaping VoiceHUDPresenterFactory = { _, _ in
      NoOpVoiceHUDPresenter()
    },
    metadataStore: SessionMetadataStore? = nil,
    worktreeLaunchRequestMonitor: (any WorktreeLaunchRequestMonitorProtocol)? = nil,
    worktreeDeletionRequestMonitor: (any WorktreeDeletionRequestMonitorProtocol)? = nil,
    sessionNameRequestMonitor: (any SessionNameRequestMonitorProtocol)? = nil,
    measurementRecordMonitor: (any MeasurementRecordMonitorProtocol)? = nil,
    studioArtifactMonitor: (any StudioArtifactMonitorProtocol)? = nil
  ) {
    self.configuration = configuration
    terminalBackend = .storedPreference
    self.terminalSurfaceFactory = terminalSurfaceFactory
    self.globalSessionControlPanelPresenterFactory = globalSessionControlPanelPresenterFactory
    self.voiceHUDPresenterFactory = voiceHUDPresenterFactory
    metadataStoreOverride = metadataStore
    worktreeLaunchRequestMonitorOverride = worktreeLaunchRequestMonitor
    worktreeDeletionRequestMonitorOverride = worktreeDeletionRequestMonitor
    sessionNameRequestMonitorOverride = sessionNameRequestMonitor
    measurementRecordMonitorOverride = measurementRecordMonitor
    studioArtifactMonitorOverride = studioArtifactMonitor
    if let metadataStore {
      Task {
        await TerminalProcessRegistry.shared.configure(store: metadataStore)
      }
      SimulatorService.shared.configurePreferenceStore(metadataStore)
    } else {
      // The lazy accessor builds the real store; defer so init stays light.
      Task { @MainActor [weak self] in
        guard let self, let store = self.metadataStore else { return }
        SimulatorService.shared.configurePreferenceStore(store)
      }
    }

    // Persist developer-provided commands to UserDefaults
    let defaults = UserDefaults.standard
    defaults.register(defaults: [
      AgentHubDefaults.globalSessionPanelEnabled: true,
      AgentHubDefaults.globalSessionPanelDisplayMode: 0,
      AgentHubDefaults.voiceEnabled: true,
      AgentHubDefaults.voiceAutoSubmitDictation: true,
      AgentHubDefaults.voiceMode: "dictate",
      AgentHubDefaults.voiceRealtimeModel: "gpt-realtime",
      AgentHubDefaults.voiceName: "marin",
      AgentHubDefaults.voiceVADEagerness: "medium",
      AgentHubDefaults.voiceDictationModel: "whisper-1",
    ])

    // Claude command: if developer provided non-default, lock it
    if configuration.cliCommand != "claude" {
      defaults.set(configuration.cliCommand, forKey: AgentHubDefaults.claudeCommand)
      defaults.set(true, forKey: AgentHubDefaults.claudeCommandLockedByDeveloper)
    } else if defaults.string(forKey: AgentHubDefaults.claudeCommand) == nil {
      // Set default if not already set by user
      defaults.set("claude", forKey: AgentHubDefaults.claudeCommand)
    }

    // Codex command: same logic
    if configuration.codexCommand != "codex" {
      defaults.set(configuration.codexCommand, forKey: AgentHubDefaults.codexCommand)
      defaults.set(true, forKey: AgentHubDefaults.codexCommandLockedByDeveloper)
    } else if defaults.string(forKey: AgentHubDefaults.codexCommand) == nil {
      defaults.set("codex", forKey: AgentHubDefaults.codexCommand)
    }

    // Antigravity command: same logic
    if configuration.antigravityCommand != "agy" {
      defaults.set(configuration.antigravityCommand, forKey: AgentHubDefaults.antigravityCommand)
      defaults.set(true, forKey: AgentHubDefaults.antigravityCommandLockedByDeveloper)
    } else if defaults.string(forKey: AgentHubDefaults.antigravityCommand) == nil {
      defaults.set("agy", forKey: AgentHubDefaults.antigravityCommand)
    }
  }

  /// Creates a provider with default configuration
  public convenience init() {
    self.init(configuration: .default)
  }

  // MARK: - CLI Process Service Factory

  /// Creates a Claude CLI client with paths resolved from configuration.
  private func createProcessService() -> any ClaudeCLIClientProtocol {
    let debugLogger: (@Sendable (String) -> Void)?
    if configuration.enableDebugLogging {
      debugLogger = { message in
        AppLogger.intelligence.debug("\(message, privacy: .public)")
      }
    } else {
      debugLogger = nil
    }

    return ClaudeCLIClient(
      command: configuration.cliCommand,
      additionalPaths: ClaudeCodePathResolver.searchPaths(
        additionalPaths: configuration.additionalCLIPaths),
      environmentOverridesProvider: { CLIEnvironmentOverrides.environment },
      debugLogger: debugLogger
    )
  }

  // MARK: - Sessions ViewModel Factory

  private func makeSessionsViewModel(providerKind: SessionProviderKind) -> CLISessionsViewModel {
    let cliConfiguration: CLICommandConfiguration
    let defaults = UserDefaults.standard
    switch providerKind {
    case .claude:
      let command =
        defaults.string(forKey: AgentHubDefaults.claudeCommand)
        ?? configuration.cliCommand
      let claudeArgString = defaults.string(forKey: AgentHubDefaults.claudeCommandArgs) ?? ""
      cliConfiguration = CLICommandConfiguration(
        command: command,
        additionalPaths: ClaudeCodePathResolver.searchPaths(
          additionalPaths: configuration.additionalCLIPaths),
        mode: .claude,
        extraArgs: CLICommandConfiguration.parseArgumentString(claudeArgString)
      )
    case .codex:
      let userCommand =
        defaults.string(forKey: AgentHubDefaults.codexCommand) ?? configuration.codexCommand
      let codexArgString = defaults.string(forKey: AgentHubDefaults.codexCommandArgs) ?? ""
      // Store the user's configured command string as-is (e.g. "agenthub codex")
      // Executable resolution happens at launch time using executableName
      cliConfiguration = CLICommandConfiguration(
        command: userCommand,
        additionalPaths: CLIPathResolver.codexPaths(
          additionalPaths: configuration.additionalCLIPaths),
        mode: .codex,
        extraArgs: CLICommandConfiguration.parseArgumentString(codexArgString)
      )
    case .antigravity:
      let userCommand =
        defaults.string(forKey: AgentHubDefaults.antigravityCommand) ?? configuration.antigravityCommand
      let argString = defaults.string(forKey: AgentHubDefaults.antigravityCommandArgs) ?? ""
      cliConfiguration = CLICommandConfiguration(
        command: userCommand,
        additionalPaths: CLIPathResolver.antigravityPaths(
          additionalPaths: configuration.additionalCLIPaths),
        mode: .antigravity,
        extraArgs: CLICommandConfiguration.parseArgumentString(argString)
      )
    }

    let selectedMonitor: any SessionMonitorServiceProtocol = {
      switch providerKind {
      case .claude: return monitorService
      case .codex: return codexMonitorService
      case .antigravity: return antigravityMonitorService
      }
    }()

    let selectedWatcher: any SessionFileWatcherProtocol = {
      switch providerKind {
      case .claude: return claudeFileWatcher
      case .codex: return codexFileWatcher
      case .antigravity: return antigravityFileWatcher
      }
    }()

    let selectedSearch: (any SessionSearchServiceProtocol)? = {
      switch providerKind {
      case .claude: return claudeSearchService
      case .codex: return codexSearchService
      case .antigravity: return antigravitySearchService
      }
    }()

    // Claude sessions get the approval hook services wired in. Codex sessions
    // pass nil (no Codex hook equivalent exists today — see plan).
    let claimStore: (any ApprovalClaimStoreProtocol)? =
      providerKind == .claude ? approvalClaimStore : nil
    let installer: (any ClaudeHookInstallerProtocol)? =
      providerKind == .claude ? claudeHookInstaller : nil

    let vm = CLISessionsViewModel(
      monitorService: selectedMonitor,
      fileWatcher: selectedWatcher,
      searchService: selectedSearch,
      cliConfiguration: cliConfiguration,
      providerKind: providerKind,
      metadataStore: metadataStore,
      webPreviewCandidateService: webPreviewCandidateService,
      mcpAppDiscoveryService: mcpAppDiscoveryService,
      diffAvailabilityService: diffAvailabilityService,
      approvalClaimStore: claimStore,
      hookInstaller: installer,
      codexDataPath: providerKind == .codex ? configuration.codexDataPath : nil,
      antigravityDataPath: providerKind == .antigravity ? configuration.antigravityDataPath : nil,
      terminalSurfaceFactory: terminalSurfaceFactory,
      terminalBackend: terminalBackend,
      terminalWorkspaceStore: metadataStore
    )
    vm.agentHubProvider = self
    vm.studioLibrary = studioLibrary
    return vm
  }

  // MARK: - App Lifecycle

  /// Cleans up orphaned Claude processes from previous runs.
  /// Call this on app launch to terminate any Claude processes that were orphaned
  /// when the app crashed or was force-quit.
  public func cleanupOrphanedProcesses() {
    Task(priority: .utility) {
      await TerminalProcessRegistry.shared.cleanupRegisteredProcesses()
    }
  }

  /// Purges window/split-view autosave defaults keys that earlier builds
  /// minted with per-launch-unique names (see `StaleWindowAutosaveDefaultsCleaner`).
  /// Call this on app launch; the scan runs off the main thread because its
  /// cost is proportional to the size of the defaults domain being cleaned.
  public func purgeStaleWindowAutosaveDefaults() {
    Task.detached(priority: .utility) {
      let removed = StaleWindowAutosaveDefaultsCleaner().purgeStaleAutosaveKeys()
      if removed > 0 {
        AppLogger.ui.info("Removed \(removed) stale window autosave defaults keys")
      }
    }
  }

  public func shutdownMCPAppDiscoveryService() {
    let service = mcpAppDiscoveryService
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached(priority: .utility) {
      await service.shutdown()
      semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 2.0)
  }

  public func startWorktreeLaunchRequestMonitoring() {
    startWorktreeLaunchQueueMonitoring()
    startWorktreeDeletionQueueMonitoring()
    startSessionNameQueueMonitoring()
    startMeasurementRecordMonitoring()
    startStudioArtifactMonitoring()
    startWorktreeProgressMonitoring()
  }

  private func startStudioArtifactMonitoring() {
    guard !isStudioArtifactMonitoringStarted else { return }
    isStudioArtifactMonitoringStarted = true

    let monitor = studioArtifactMonitor
    let library = studioLibrary
    Task {
      await library.reconcileStorage()
      await monitor.start { [weak self] queued in
        guard let self else {
          throw StudioArtifactHandlingError.sessionUnavailable
        }
        try await self.studioArtifactHandler.handle(queued.artifact)
      }
    }
  }

  private func startWorktreeProgressMonitoring() {
    guard !isWorktreeProgressMonitoringStarted else { return }
    isWorktreeProgressMonitoringStarted = true

    let watcher = worktreeProgressSidecarWatcher
    // Subscribe before starting the watcher so we don't miss its initial scan.
    worktreeGenerationProgressCoordinator.startObservingMCP(watcher: watcher)
    let notifications = worktreeReadyNotificationService
    Task {
      // Drop snapshots left behind by a creation that finished while the app
      // was down, then begin watching for live progress.
      await watcher.wipeAll()
      await watcher.start()
      await notifications.requestPermission()
    }
  }

  private func startWorktreeLaunchQueueMonitoring() {
    guard !isWorktreeLaunchRequestMonitoringStarted else { return }
    isWorktreeLaunchRequestMonitoringStarted = true

    let monitor = worktreeLaunchRequestMonitor
    Task {
      await monitor.start { [weak self] queued in
        guard let self else {
          throw WorktreeLaunchRequestHandlingError.providerUnavailable
        }
        try await self.worktreeLaunchRequestHandler.handle(queued.request)
      }
    }
  }

  private func startWorktreeDeletionQueueMonitoring() {
    guard !isWorktreeDeletionRequestMonitoringStarted else { return }
    isWorktreeDeletionRequestMonitoringStarted = true

    let monitor = worktreeDeletionRequestMonitor
    Task {
      await monitor.start { [weak self] queued in
        guard let self else {
          throw WorktreeDeletionRequestHandlingError.deletionFailed(
            "AgentHub provider is unavailable.")
        }
        try await self.worktreeDeletionRequestHandler.handle(queued.request)
      }
    }
  }

  private func startSessionNameQueueMonitoring() {
    guard !isSessionNameRequestMonitoringStarted else { return }
    isSessionNameRequestMonitoringStarted = true

    let monitor = sessionNameRequestMonitor
    Task {
      await monitor.start { [weak self] queued in
        guard let self else {
          throw SessionNameRequestHandlingError.sessionUnavailable
        }
        try await self.sessionNameRequestHandler.handle(queued.request)
      }
    }
  }

  private func startMeasurementRecordMonitoring() {
    guard !isMeasurementRecordMonitoringStarted else { return }
    isMeasurementRecordMonitoringStarted = true

    let monitor = measurementRecordMonitor
    Task {
      await monitor.start { [weak self] queued in
        guard let self else {
          throw MeasurementRecordHandlingError.sessionUnavailable
        }
        try await self.measurementRecordHandler.handle(queued.record)
      }
    }
  }

  public func stopWorktreeLaunchRequestMonitoring() {
    if isWorktreeLaunchRequestMonitoringStarted {
      isWorktreeLaunchRequestMonitoringStarted = false

      let monitor = worktreeLaunchRequestMonitor
      Task {
        await monitor.stop()
      }
    }

    if isWorktreeDeletionRequestMonitoringStarted {
      isWorktreeDeletionRequestMonitoringStarted = false

      let monitor = worktreeDeletionRequestMonitor
      Task {
        await monitor.stop()
      }
    }

    if isSessionNameRequestMonitoringStarted {
      isSessionNameRequestMonitoringStarted = false

      let monitor = sessionNameRequestMonitor
      Task {
        await monitor.stop()
      }
    }

    if isMeasurementRecordMonitoringStarted {
      isMeasurementRecordMonitoringStarted = false

      let monitor = measurementRecordMonitor
      Task {
        await monitor.stop()
      }
    }

    if isStudioArtifactMonitoringStarted {
      isStudioArtifactMonitoringStarted = false

      let monitor = studioArtifactMonitor
      Task {
        await monitor.stop()
      }
    }

  }

  /// Sweeps any previously-installed approval hooks, wipes stale claim files,
  /// and drops stale approval sidecar files. Call this on app launch before
  /// sessions start restoring.
  ///
  /// **Blocks** the calling thread until cleanup completes. This is
  /// deliberate: the lazy `claudeSessionsViewModel` triggers
  /// `setupSubscriptions`, which can fire `syncInstalledPaths` on first
  /// repository emission. If the reconcile is still in flight at that point,
  /// the sync can install freshly and then the late-arriving reconcile sweeps
  /// those same paths back out as "stale", leaving approval hooks unregistered
  /// until the next repository change. Blocking here removes the race.
  public func reconcileClaudeHooksOnLaunch(timeout: TimeInterval = 3.0) {
    let claimStore = approvalClaimStore
    let installer = claudeHookInstaller
    let sidecar = claudeHookSidecarWatcher
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
      async let resetClaims: Void = claimStore.resetAll()
      async let wipeSidecars: Void = sidecar.wipeAll()
      async let reconcileHooks: Void = installer.reconcileOnLaunch(expectedPaths: [])
      _ = await (resetClaims, wipeSidecars, reconcileHooks)
      semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + timeout) == .timedOut {
      AppLogger.session.error(
        "[ClaudeHook] reconcileClaudeHooksOnLaunch timed out after \(timeout)s — first session sync may race"
      )
    }
  }

  /// Removes every approval hook we've installed and releases claims. Call
  /// from `NSApplicationDelegate.applicationWillTerminate` so external Claude
  /// Code runs after quit see no trace of AgentHub.
  ///
  /// This method **blocks** the calling thread until the cleanup completes
  /// (or `timeout` elapses). `applicationWillTerminate` is the last hook AppKit
  /// offers before the process is killed, so an unstructured `Task` spawned
  /// here will be torn down mid-flight and leave stale hook entries in
  /// `settings.local.json` plus stray claim files behind. Filesystem ops are
  /// fast (<100ms for a typical install set); a 3-second cap guards against
  /// deadlock without punishing normal quits.
  public func flushClaudeHooksOnTerminate(timeout: TimeInterval = 3.0) {
    let claimStore = approvalClaimStore
    let installer = claudeHookInstaller
    let sidecar = claudeHookSidecarWatcher
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
      async let flushHooks: Void = installer.flushAll()
      async let resetClaims: Void = claimStore.resetAll()
      async let wipeSidecars: Void = sidecar.wipeAll()
      _ = await (flushHooks, resetClaims, wipeSidecars)
      semaphore.signal()
    }
    let deadline = DispatchTime.now() + timeout
    if semaphore.wait(timeout: deadline) == .timedOut {
      AppLogger.session.error(
        "[ClaudeHook] flushClaudeHooksOnTerminate timed out after \(timeout)s — shutdown may leave stale hook state behind"
      )
    }
  }

  /// Terminates all active terminal processes.
  /// Call this on app termination to clean up all running Claude sessions.
  public func terminateAllTerminals() {
    let allTerminals =
      claudeSessionsViewModel.managedTerminalEntries
      + codexSessionsViewModel.managedTerminalEntries

    for (key, terminal) in allTerminals {
      AppLogger.session.info("Terminating terminal for key: \(key)")
      terminal.terminateProcess()
    }
    agentWorkspacesViewModel.terminateAllTerminals()
  }

  public func recreateEmbeddedTerminalsForSelectedBackend() {
    AppLogger.session.info(
      "Terminal backend changes require app restart; keeping existing terminals alive")
  }

  public func relaunchApplication() {
    #if canImport(AppKit)
      let bundlePath = Bundle.main.bundlePath
      let escapedBundlePath = shellEscapedPath(bundlePath)
      let script = "sleep 1; /usr/bin/open -n \(escapedBundlePath)"
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", script]

      do {
        try process.run()
        NSApplication.shared.terminate(nil)
      } catch {
        AppLogger.session.error("Failed to relaunch AgentHub: \(error.localizedDescription)")
      }
    #else
      AppLogger.session.error("Relaunch is unavailable outside AppKit")
    #endif
  }

  private func shellEscapedPath(_ path: String) -> String {
    "'\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
  }
}

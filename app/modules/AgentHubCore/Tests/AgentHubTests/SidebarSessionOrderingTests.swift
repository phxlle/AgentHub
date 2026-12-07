import Foundation
import Testing

@testable import AgentHubCore

@Suite("Sidebar session ordering")
struct SidebarSessionOrderingTests {
  @Test("Side by side can yield to a session without losing the saved pair")
  func sideBySideCanYieldAndReopen() {
    let comparison = workflowComparison()
    var state = WorkflowComparisonPresentationState()

    state.retainAndPresent(comparison)
    #expect(state.retainedComparison == comparison)
    #expect(state.presentedComparison == comparison)

    state.showStandaloneContent()
    #expect(state.retainedComparison == comparison)
    #expect(state.presentedComparison == nil)

    #expect(state.presentRetainedComparison() == comparison)
    #expect(state.presentedComparison == comparison)
  }

  @Test("Closing side by side removes the saved pair from the sidebar")
  func closingSideBySideRemovesSavedPair() {
    let comparison = workflowComparison()
    var state = WorkflowComparisonPresentationState()
    state.retainAndPresent(comparison)

    #expect(state.close() == comparison)
    #expect(state.retainedComparison == nil)
    #expect(state.presentedComparison == nil)
  }

  @Test("Side-by-side pair resolves in implementation and review order")
  func comparisonPairKeepsRoleOrder() throws {
    let items = [
      item("review", projectPath: "/tmp/Repo", timestamp: 300),
      item("other", projectPath: "/tmp/Repo", timestamp: 200),
      item("implementation", projectPath: "/tmp/Repo", timestamp: 100),
    ]

    let comparison = try #require(
      SidebarSessionOrdering.comparisonItems(
        from: items,
        implementationID: "implementation",
        reviewID: "review",
        id: { $0.id }
      )
    )

    #expect(comparison.implementation.id == "implementation")
    #expect(comparison.review.id == "review")
  }

  @Test("Side-by-side pair waits until both sessions are available")
  func comparisonPairRequiresBothSessions() {
    let items = [item("implementation", projectPath: "/tmp/Repo", timestamp: 100)]

    let comparison = SidebarSessionOrdering.comparisonItems(
      from: items,
      implementationID: "implementation",
      reviewID: "review",
      id: { $0.id }
    )

    #expect(comparison == nil)
  }

  @Test("Repo grouping flattens by module order instead of global timestamp")
  func repoGroupingFlattensByModuleOrder() {
    let repoA = SelectedRepository(
      path: "/tmp/RepoA",
      worktrees: [
        WorktreeBranch(name: "main", path: "/tmp/RepoA", isWorktree: false),
        WorktreeBranch(name: "feature", path: "/tmp/RepoA-feature", isWorktree: true),
      ]
    )
    let repoB = SelectedRepository(path: "/tmp/RepoB")

    let items = [
      item("b-newest", projectPath: "/tmp/RepoB", timestamp: 400),
      item("a-worktree", projectPath: "/tmp/RepoA-feature", timestamp: 300),
      item("a-main", projectPath: "/tmp/RepoA", timestamp: 100),
    ]

    let ids = flattenedIDs(
      items,
      repositories: [repoA, repoB],
      groupMode: .repo,
      worktreeDisplayMode: .parent
    )

    #expect(ids == ["a-worktree", "a-main", "b-newest"])
  }

  @Test("Separate worktree module mode flattens worktree sections independently")
  func separateWorktreeModeFlattensWorktreeSections() {
    let repoA = SelectedRepository(
      path: "/tmp/RepoA",
      worktrees: [
        WorktreeBranch(name: "main", path: "/tmp/RepoA", isWorktree: false),
        WorktreeBranch(name: "feature", path: "/tmp/RepoA-feature", isWorktree: true),
      ]
    )
    let repoB = SelectedRepository(path: "/tmp/RepoB")

    let items = [
      item("b-newest", projectPath: "/tmp/RepoB", timestamp: 400),
      item("a-worktree", projectPath: "/tmp/RepoA-feature", timestamp: 300),
      item("a-main", projectPath: "/tmp/RepoA", timestamp: 100),
    ]

    let ids = flattenedIDs(
      items,
      repositories: [repoA, repoB],
      groupMode: .repo,
      worktreeDisplayMode: .separateModules
    )

    #expect(ids == ["a-main", "a-worktree", "b-newest"])
  }

  @Test("Repository sections keep root and worktree modules as siblings")
  func repositorySectionsKeepRootAndWorktreeModulesAsSiblings() {
    let repoA = SelectedRepository(
      path: "/tmp/RepoA",
      worktrees: [
        WorktreeBranch(name: "main", path: "/tmp/RepoA", isWorktree: false),
        WorktreeBranch(name: "feature", path: "/tmp/RepoA-feature", isWorktree: true),
      ]
    )
    let repoB = SelectedRepository(path: "/tmp/RepoB")

    let sections = SidebarSessionOrdering.repositoryModuleSections(
      from: [
        item("b", projectPath: "/tmp/RepoB", timestamp: 300),
        item("a-worktree", projectPath: "/tmp/RepoA-feature", timestamp: 200),
        item("a-main", projectPath: "/tmp/RepoA", timestamp: 100),
      ],
      repositories: [repoA, repoB],
      worktreeDisplayMode: .separateModules,
      isPinned: { $0.isPinned },
      projectPath: { $0.projectPath },
      timestamp: { $0.timestamp },
      id: { $0.id }
    )

    #expect(sections.map(\.id) == ["/tmp/RepoA", "/tmp/RepoB"])
    #expect(sections[0].groups.map(\.id) == ["/tmp/RepoA", "/tmp/RepoA-feature"])
    #expect(sections[1].groups.map(\.id) == ["/tmp/RepoB"])
  }

  @Test("Folder sections contain direct child repositories and not grandchildren")
  func folderSectionsContainOnlyDirectChildren() {
    let childA = SelectedRepository(path: "/tmp/Projects/AppA")
    let childB = SelectedRepository(path: "/tmp/Projects/AppB")
    let grandchild = SelectedRepository(path: "/tmp/Projects/AppA/Examples/Demo")

    let sections = SidebarSessionOrdering.repositoryModuleSections(
      from: [
        item("a", projectPath: childA.path, timestamp: 300),
        item("b", projectPath: childB.path, timestamp: 200),
        item("demo", projectPath: grandchild.path, timestamp: 100),
      ],
      repositories: [childA, childB, grandchild],
      selectedFolderPaths: ["/tmp/Projects"],
      worktreeDisplayMode: .parent,
      isPinned: { $0.isPinned },
      projectPath: { $0.projectPath },
      timestamp: { $0.timestamp },
      id: { $0.id }
    )

    #expect(sections[0].id == "/tmp/Projects")
    #expect(sections[0].isFolderGroup)
    #expect(sections[0].groups.map(\.id) == [childA.path, childB.path])
    #expect(sections[1].id == grandchild.path)
    #expect(!sections[1].isFolderGroup)
  }

  @Test("Status grouping flattens by status section order")
  func statusGroupingFlattensByStatusOrder() {
    let items = [
      item("idle-newest", timestamp: 500, status: .idle),
      item("ready", timestamp: 400, status: .waitingForUser),
      item("working", timestamp: 300, status: .thinking),
      item("approval", timestamp: 200, status: .awaitingApproval(tool: "Edit")),
    ]

    let ids = flattenedIDs(items, groupMode: .status)

    #expect(ids == ["approval", "working", "ready", "idle-newest"])
  }

  @Test("Sessions that need a human action lead every grouping mode")
  func sessionsNeedingAttentionComeFirst() {
    let items = [
      item("working-newest", timestamp: 500, status: .thinking),
      item("input", timestamp: 300, status: .awaitingApproval(tool: "request_user_input")),
      item("approval", timestamp: 100, status: .awaitingApproval(tool: "Bash")),
    ]

    #expect(flattenedIDs(items, groupMode: .repo) == ["approval", "input", "working-newest"])
    #expect(flattenedIDs(items, groupMode: .status) == ["approval", "input", "working-newest"])
  }

  @Test("Attention section does not duplicate pinned sessions")
  func attentionSectionOwnsPinnedSessionsThatNeedInput() {
    let items = [
      item("ordinary-pinned", timestamp: 400, isPinned: true),
      item(
        "input-pinned", timestamp: 300,
        status: .awaitingApproval(tool: "request_user_input"), isPinned: true),
      item("ordinary", timestamp: 200),
    ]

    #expect(
      flattenedIDs(items, groupMode: .repo)
        == ["input-pinned", "ordinary-pinned", "ordinary"])
  }

  @Test("Collapsed attention section is skipped by keyboard navigation")
  func collapsedAttentionSectionIsSkipped() {
    let items = [
      item("input", timestamp: 300, status: .awaitingApproval(tool: "AskUserQuestion")),
      item("ordinary", timestamp: 200),
    ]

    #expect(
      flattenedIDs(items, groupMode: .repo, isAttentionSectionCollapsed: true)
        == ["ordinary"])
  }

  @Test("A completed agent response is ready but does not require attention")
  func completedResponseDoesNotRequireAttention() {
    let items = [
      item("completed", timestamp: 300, status: .waitingForUser),
      item("working", timestamp: 200, status: .thinking),
    ]

    #expect(
      SidebarSessionOrdering.attentionItems(
        from: items,
        status: { $0.status },
        timestamp: { $0.timestamp },
        id: { $0.id }
      ).isEmpty)
    #expect(flattenedIDs(items, groupMode: .repo) == ["completed", "working"])
  }

  @Test("Pinned sessions stay first before the active grouping")
  func pinnedSessionsStayFirst() {
    let items = [
      item("repo-item", projectPath: "/tmp/Repo", timestamp: 500),
      item("pinned-old", projectPath: "/tmp/Repo", timestamp: 100, isPinned: true),
    ]

    let ids = flattenedIDs(
      items,
      repositories: [SelectedRepository(path: "/tmp/Repo")],
      groupMode: .repo
    )

    #expect(ids == ["pinned-old", "repo-item"])
  }

  @Test("Collapsed sidebar groups are skipped by keyboard navigation order")
  func collapsedGroupsAreSkipped() {
    let repoA = SelectedRepository(path: "/tmp/RepoA")
    let repoB = SelectedRepository(path: "/tmp/RepoB")
    let items = [
      item("a", projectPath: "/tmp/RepoA", timestamp: 200),
      item("b", projectPath: "/tmp/RepoB", timestamp: 100),
    ]

    let ids = flattenedIDs(
      items,
      repositories: [repoA, repoB],
      groupMode: .repo,
      collapsedProjectGroups: ["/tmp/RepoA"]
    )

    #expect(ids == ["b"])
  }

  // MARK: - Manual pinned order

  @Test("Manual pinned order overrides the activity sort")
  func manualPinnedOrderOverridesActivitySort() {
    let items = [
      item("newest", timestamp: 500, isPinned: true),
      item("middle", timestamp: 300, isPinned: true),
      item("oldest", timestamp: 100, isPinned: true),
    ]

    let ids = pinnedIDs(items, manualOrder: ["oldest": 0, "newest": 1, "middle": 2])

    #expect(ids == ["oldest", "newest", "middle"])
  }

  @Test("Freshly pinned sessions sort after arranged ones, by activity")
  func unorderedPinnedItemsFallInAfterArrangedOnes() {
    let items = [
      item("arranged-second", timestamp: 100, isPinned: true),
      item("just-pinned-old", timestamp: 200, isPinned: true),
      item("arranged-first", timestamp: 300, isPinned: true),
      item("just-pinned-new", timestamp: 400, isPinned: true),
    ]

    let ids = pinnedIDs(items, manualOrder: ["arranged-first": 0, "arranged-second": 1])

    #expect(ids == ["arranged-first", "arranged-second", "just-pinned-new", "just-pinned-old"])
  }

  @Test("Keyboard navigation order follows the manual pinned order")
  func flattenedOrderFollowsManualPinnedOrder() {
    let items = [
      item("pinned-newest", timestamp: 500, isPinned: true),
      item("pinned-oldest", timestamp: 100, isPinned: true),
      item("unpinned", timestamp: 400),
    ]

    let ids = flattenedIDs(
      items,
      groupMode: .repo,
      manualOrder: ["pinned-oldest": 0, "pinned-newest": 1]
    )

    #expect(ids == ["pinned-oldest", "pinned-newest", "unpinned"])
  }

  @Test("Manual order is ignored for sessions that are not pinned")
  func manualOrderDoesNotPromoteUnpinnedSessions() {
    let items = [
      item("pinned", timestamp: 100, isPinned: true),
      item("unpinned", timestamp: 500),
    ]

    let ids = pinnedIDs(items, manualOrder: ["unpinned": 0, "pinned": 1])

    #expect(ids == ["pinned"])
  }

  // MARK: - Reorder math

  @Test("Dropping in a row's lower half inserts the dragged row after it")
  func dropPlacementMovesRowDown() {
    let result = SidebarSessionOrdering.reorderedIDs(
      ["a", "b", "c"],
      movingID: "a",
      targetID: "b",
      placement: .after
    )

    #expect(result == ["b", "a", "c"])
  }

  @Test("Dropping in the first row's upper half moves the dragged row to the top")
  func dropPlacementMovesRowToTop() {
    let result = SidebarSessionOrdering.reorderedIDs(
      ["a", "b", "c"],
      movingID: "c",
      targetID: "a",
      placement: .before
    )

    #expect(result == ["c", "a", "b"])
  }

  @Test("Dropping in the last row's lower half moves the dragged row to the end")
  func dropPlacementMovesRowToEnd() {
    let result = SidebarSessionOrdering.reorderedIDs(
      ["a", "b", "c"],
      movingID: "a",
      targetID: "c",
      placement: .after
    )

    #expect(result == ["b", "c", "a"])
  }

  @Test("A placement that resolves to the current slot is a no-op")
  func unchangedDropPlacementReturnsNil() {
    #expect(
      SidebarSessionOrdering.reorderedIDs(
        ["a", "b", "c"],
        movingID: "b",
        targetID: "a",
        placement: .after
      ) == nil)
  }

  @Test("Reorder rejects unknown rows and self-targeting")
  func reorderRejectsInvalidInput() {
    #expect(
      SidebarSessionOrdering.reorderedIDs(
        ["a", "b"],
        movingID: "missing",
        targetID: "a",
        placement: .before
      ) == nil)

    #expect(
      SidebarSessionOrdering.reorderedIDs(
        ["a", "b"],
        movingID: "a",
        targetID: "missing",
        placement: .after
      ) == nil)

    #expect(
      SidebarSessionOrdering.reorderedIDs(
        ["a", "b"],
        movingID: "a",
        targetID: "a",
        placement: .after
      ) == nil)
  }

  @Test("The same target placement stays stable after rows animate around it")
  func reorderDoesNotOscillateAfterLayoutUpdate() {
    let firstResult = SidebarSessionOrdering.reorderedIDs(
      ["a", "b", "c"],
      movingID: "a",
      targetID: "b",
      placement: .after
    )
    #expect(firstResult == ["b", "a", "c"])

    let settledResult = SidebarSessionOrdering.reorderedIDs(
      firstResult ?? [],
      movingID: "a",
      targetID: "b",
      placement: .after
    )
    #expect(settledResult == nil)
  }

  @Test("Crossing back over a target midpoint reverses the previous move")
  func reorderCanReverseDirection() {
    let result = SidebarSessionOrdering.reorderedIDs(
      ["b", "a", "c"],
      movingID: "a",
      targetID: "b",
      placement: .before
    )

    #expect(result == ["a", "b", "c"])
  }

  @Test("Next ID cycles through the flattened open-session order")
  func nextIDIndexesThroughFlattenedOrder() {
    let ids = ["first", "second", "third"]

    #expect(
      SidebarSessionOrdering.nextID(in: [], currentID: nil, direction: .forward) == nil)
    #expect(
      SidebarSessionOrdering.nextID(in: ["only"], currentID: "only", direction: .forward)
        == "only")
    #expect(SidebarSessionOrdering.nextID(in: ids, currentID: nil, direction: .forward) == "first")
    #expect(
      SidebarSessionOrdering.nextID(in: ids, currentID: "first", direction: .forward) == "second")
    #expect(
      SidebarSessionOrdering.nextID(in: ids, currentID: "third", direction: .forward) == "first")
    #expect(
      SidebarSessionOrdering.nextID(in: ids, currentID: "third", direction: .backward) == "second")
    #expect(
      SidebarSessionOrdering.nextID(in: ids, currentID: "first", direction: .backward) == "third")
  }

  // MARK: - Origin split grouping

  @Test("Origin split keeps attention first, then My Work before PR Reviews in Status mode")
  func originSplitOrdersAttentionThenMyWorkThenPRReviewsInStatusMode() {
    let items = [
      item("pr-attention", timestamp: 100, status: .awaitingApproval(tool: "Bash"), origin: .prReview),
      item("pr-pinned", timestamp: 200, status: .waitingForUser, isPinned: true, origin: .prReview),
      item("pr-idle", timestamp: 600, status: .idle, origin: .prReview),
      item("my-ready", timestamp: 400, status: .waitingForUser, origin: .ownWork),
      item("my-pinned", timestamp: 50, status: .idle, isPinned: true, origin: .ownWork),
      item("my-working", timestamp: 300, status: .thinking, origin: .ownWork),
    ]

    let ids = splitFlattenedIDs(items, groupMode: .status)

    #expect(ids == ["pr-attention", "my-pinned", "my-working", "my-ready", "pr-pinned", "pr-idle"])
  }

  @Test("Origin split orders My Work before PR Reviews in Repo mode")
  func originSplitOrdersMyWorkBeforePRReviewsInRepoMode() {
    let repoA = SelectedRepository(path: "/tmp/RepoA")
    let repoB = SelectedRepository(path: "/tmp/RepoB")
    let items = [
      item("pr-b", projectPath: "/tmp/RepoB", timestamp: 500, origin: .prReview),
      item("my-a", projectPath: "/tmp/RepoA", timestamp: 100, origin: .ownWork),
      item("my-b", projectPath: "/tmp/RepoB", timestamp: 200, origin: .ownWork),
    ]

    let ids = splitFlattenedIDs(items, repositories: [repoA, repoB], groupMode: .repo)

    #expect(ids == ["my-a", "my-b", "pr-b"])
  }

  @Test("Collapsing one origin section skips only that origin in navigation order")
  func collapsingOriginSkipsOnlyThatOrigin() {
    let items = [
      item("my-work", timestamp: 300, status: .waitingForUser, origin: .ownWork),
      item("pr-review", timestamp: 400, status: .waitingForUser, origin: .prReview),
    ]

    #expect(
      splitFlattenedIDs(items, groupMode: .status, collapsedOriginGroups: [.ownWork])
        == ["pr-review"]
    )
    #expect(
      splitFlattenedIDs(items, groupMode: .status, collapsedOriginGroups: [.prReview])
        == ["my-work"]
    )
  }

  @Test("Collapsing status or pinned inside PR Reviews does not affect My Work")
  func originScopedCollapseStateIsIndependent() {
    let items = [
      item("my-pinned", timestamp: 100, isPinned: true, origin: .ownWork),
      item("my-idle", timestamp: 200, status: .idle, origin: .ownWork),
      item("pr-pinned", timestamp: 300, isPinned: true, origin: .prReview),
      item("pr-idle", timestamp: 400, status: .idle, origin: .prReview),
    ]

    let ids = splitFlattenedIDs(
      items,
      groupMode: .status,
      collapsedPinnedOrigins: [.prReview],
      collapsedScopedStatusGroups: [ScopedStatusGroupKey(origin: .prReview, category: .idle)]
    )

    #expect(ids == ["my-pinned", "my-idle"])
  }
}

private func workflowComparison() -> WorkflowSessionComparisonRequest {
  WorkflowSessionComparisonRequest(
    id: UUID(uuidString: "E61601BE-9907-41D4-9645-3DC1755941DB")!,
    workflowID: "workflow",
    title: "XFA-1234",
    implementation: WorkflowSessionComparisonTarget(
      providerKind: .codex,
      session: CLISession(id: "implementation", projectPath: "/tmp/Repo")
    ),
    review: WorkflowSessionComparisonTarget(
      providerKind: .claude,
      session: CLISession(id: "review", projectPath: "/tmp/Repo")
    )
  )
}

private struct SidebarTestItem {
  let id: String
  let projectPath: String
  let timestamp: Date
  let status: SessionStatus?
  let isPinned: Bool
  let origin: SidebarSessionOrigin
}

private func item(
  _ id: String,
  projectPath: String = "/tmp/Repo",
  timestamp: TimeInterval,
  status: SessionStatus? = nil,
  isPinned: Bool = false,
  origin: SidebarSessionOrigin = .ownWork
) -> SidebarTestItem {
  SidebarTestItem(
    id: id,
    projectPath: projectPath,
    timestamp: Date(timeIntervalSince1970: timestamp),
    status: status,
    isPinned: isPinned,
    origin: origin
  )
}

private func flattenedIDs(
  _ items: [SidebarTestItem],
  repositories: [SelectedRepository] = [SelectedRepository(path: "/tmp/Repo")],
  groupMode: SidebarGroupMode,
  worktreeDisplayMode: WorktreeDisplayMode = .parent,
  collapsedProjectGroups: Set<String> = [],
  collapsedStatusGroups: Set<StatusGroupCategory> = [],
  isAttentionSectionCollapsed: Bool = false,
  isPinnedSectionCollapsed: Bool = false,
  manualOrder: [String: Int] = [:]
) -> [String] {
  SidebarSessionOrdering.flattenedItems(
    from: items,
    repositories: repositories,
    groupMode: groupMode,
    worktreeDisplayMode: worktreeDisplayMode,
    collapsedProjectGroups: collapsedProjectGroups,
    collapsedStatusGroups: collapsedStatusGroups,
    isAttentionSectionCollapsed: isAttentionSectionCollapsed,
    isPinnedSectionCollapsed: isPinnedSectionCollapsed,
    isPinned: { $0.isPinned },
    projectPath: { $0.projectPath },
    status: { $0.status },
    timestamp: { $0.timestamp },
    id: { $0.id },
    manualOrder: { manualOrder[$0.id] }
  )
  .map(\.id)
}

private func splitFlattenedIDs(
  _ items: [SidebarTestItem],
  repositories: [SelectedRepository] = [SelectedRepository(path: "/tmp/Repo")],
  groupMode: SidebarGroupMode,
  collapsedOriginGroups: Set<SidebarSessionOrigin> = [],
  collapsedPinnedOrigins: Set<SidebarSessionOrigin> = [],
  collapsedScopedProjectGroups: Set<ScopedProjectGroupKey> = [],
  collapsedScopedStatusGroups: Set<ScopedStatusGroupKey> = []
) -> [String] {
  SidebarSessionOrdering.flattenedItems(
    from: items,
    repositories: repositories,
    groupMode: groupMode,
    worktreeDisplayMode: .parent,
    splitByOrigin: true,
    origin: { $0.origin },
    collapsedOriginGroups: collapsedOriginGroups,
    collapsedPinnedOrigins: collapsedPinnedOrigins,
    collapsedScopedProjectGroups: collapsedScopedProjectGroups,
    collapsedScopedStatusGroups: collapsedScopedStatusGroups,
    isAttentionSectionCollapsed: false,
    isPinnedSectionCollapsed: false,
    isPinned: { $0.isPinned },
    projectPath: { $0.projectPath },
    status: { $0.status },
    timestamp: { $0.timestamp },
    id: { $0.id }
  )
  .map(\.id)
}

private func pinnedIDs(
  _ items: [SidebarTestItem],
  manualOrder: [String: Int] = [:]
) -> [String] {
  SidebarSessionOrdering.pinnedItems(
    from: items,
    isPinned: { $0.isPinned },
    timestamp: { $0.timestamp },
    id: { $0.id },
    manualOrder: { manualOrder[$0.id] }
  )
  .map(\.id)
}

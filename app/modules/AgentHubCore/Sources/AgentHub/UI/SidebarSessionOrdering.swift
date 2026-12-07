//
//  SidebarSessionOrdering.swift
//  AgentHub
//

import Foundation

enum SidebarGroupMode: String, CaseIterable {
  case repo = "Repo"
  case status = "Status"
}

enum StatusGroupCategory: String, CaseIterable, Identifiable {
  case needsAttention = "Needs Attention"
  case working = "Working"
  case ready = "Ready"
  case idle = "Idle"

  var id: String { rawValue }

  static func category(for status: SessionStatus?) -> StatusGroupCategory {
    switch status {
    case .thinking, .executingTool:
      return .working
    case .waitingForUser:
      return .ready
    case .awaitingApproval:
      return .needsAttention
    case .idle, .none:
      return .idle
    }
  }
}

enum SidebarSessionNavigationDirection {
  case forward
  case backward
}

enum SidebarSessionAttention: Int, Equatable {
  case approvalRequired
  case inputRequired

  init?(status: SessionStatus?) {
    switch status {
    case .awaitingApproval(let tool):
      self = SessionInteractiveInputTool.matches(tool) ? .inputRequired : .approvalRequired
    case .thinking, .executingTool, .waitingForUser, .idle, .none:
      return nil
    }
  }

  var displayName: String {
    switch self {
    case .approvalRequired: return "Approval needed"
    case .inputRequired: return "Input needed"
    }
  }

  var systemImage: String {
    switch self {
    case .approvalRequired: return "hand.raised.fill"
    case .inputRequired: return "bubble.left.fill"
    }
  }
}

struct SidebarSessionGroup<Item>: Identifiable {
  let id: String
  let displayName: String
  let items: [Item]
}

struct SidebarRepositoryModuleSection<Item>: Identifiable {
  let id: String
  let displayName: String
  let groups: [SidebarSessionGroup<Item>]
  let isFolderGroup: Bool

  init(
    id: String,
    displayName: String,
    groups: [SidebarSessionGroup<Item>],
    isFolderGroup: Bool = false
  ) {
    self.id = id
    self.displayName = displayName
    self.groups = groups
    self.isFolderGroup = isFolderGroup
  }
}

struct SidebarSessionComparison<Item> {
  let implementation: Item
  let review: Item
}

struct ScopedStatusGroupKey: Hashable {
  let origin: SidebarSessionOrigin?
  let category: StatusGroupCategory
}

struct ScopedProjectGroupKey: Hashable {
  let origin: SidebarSessionOrigin?
  let groupID: String
}

struct SidebarOriginSection<Item> {
  let origin: SidebarSessionOrigin
  let items: [Item]
}

enum SidebarSessionOrdering {
  static func requiresAttention(_ status: SessionStatus?) -> Bool {
    SidebarSessionAttention(status: status) != nil
  }

  static func attentionItems<Item>(
    from items: [Item],
    status: (Item) -> SessionStatus?,
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> [Item] {
    items
      .filter { requiresAttention(status($0)) }
      .sorted { lhs, rhs in
        let lhsAttention = SidebarSessionAttention(status: status(lhs))
        let rhsAttention = SidebarSessionAttention(status: status(rhs))
        if lhsAttention != rhsAttention {
          return (lhsAttention?.rawValue ?? .max) < (rhsAttention?.rawValue ?? .max)
        }
        return orderedByActivity(lhs, rhs, timestamp: timestamp, id: id)
      }
  }

  static func comparisonItems<Item>(
    from items: [Item],
    implementationID: String,
    reviewID: String,
    id: (Item) -> String
  ) -> SidebarSessionComparison<Item>? {
    guard implementationID != reviewID,
      let implementation = items.first(where: { id($0) == implementationID }),
      let review = items.first(where: { id($0) == reviewID })
    else { return nil }

    return SidebarSessionComparison(
      implementation: implementation,
      review: review
    )
  }

  /// The pinned section, in the order the user sees it.
  ///
  /// Pinned rows are the only ones the user can drag, so they are the only ones
  /// with a manual order. Rows the user has positioned come first in that
  /// order; rows that have never been positioned (a freshly pinned session)
  /// keep the activity sort and land after them, so pinning something new never
  /// disturbs an arrangement the user built by hand.
  static func pinnedItems<Item>(
    from items: [Item],
    isPinned: (Item) -> Bool,
    timestamp: (Item) -> Date,
    id: (Item) -> String,
    manualOrder: (Item) -> Int? = { _ in nil }
  ) -> [Item] {
    items
      .filter(isPinned)
      .sorted { lhs, rhs in
        switch (manualOrder(lhs), manualOrder(rhs)) {
        case (let lhsIndex?, let rhsIndex?):
          if lhsIndex != rhsIndex { return lhsIndex < rhsIndex }
          return orderedByActivity(lhs, rhs, timestamp: timestamp, id: id)
        case (.some, .none):
          return true
        case (.none, .some):
          return false
        case (.none, .none):
          return orderedByActivity(lhs, rhs, timestamp: timestamp, id: id)
        }
      }
  }

  static func moduleGroups<Item>(
    from items: [Item],
    repositories: [SelectedRepository],
    worktreeDisplayMode: WorktreeDisplayMode,
    isPinned: (Item) -> Bool,
    projectPath: (Item) -> String,
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> [SidebarSessionGroup<Item>] {
    let unpinnedItems = items.filter { !isPinned($0) }
    var itemsByModule: [String: [Item]] = [:]

    for item in unpinnedItems {
      let key = WorktreeModuleResolver.modulePath(
        for: projectPath(item),
        repositories: repositories,
        mode: worktreeDisplayMode
      )
      itemsByModule[key, default: []].append(item)
    }

    var groups: [SidebarSessionGroup<Item>] = []
    var handledKeys: Set<String> = []

    for modulePath in WorktreeModuleResolver.modulePaths(
      for: repositories, mode: worktreeDisplayMode)
    {
      groups.append(
        SidebarSessionGroup(
          id: modulePath,
          displayName: URL(fileURLWithPath: modulePath).lastPathComponent,
          items: sortedByActivity(itemsByModule[modulePath] ?? [], timestamp: timestamp, id: id)
        ))
      handledKeys.insert(modulePath)
    }

    let orphanKeys = itemsByModule.keys
      .filter { !handledKeys.contains($0) }
      .sorted()

    for key in orphanKeys {
      groups.append(
        SidebarSessionGroup(
          id: key,
          displayName: URL(fileURLWithPath: key).lastPathComponent,
          items: sortedByActivity(itemsByModule[key] ?? [], timestamp: timestamp, id: id)
        ))
    }

    return groups
  }

  static func repositoryModuleSections<Item>(
    from items: [Item],
    repositories: [SelectedRepository],
    selectedFolderPaths: [String] = [],
    worktreeDisplayMode: WorktreeDisplayMode,
    isPinned: (Item) -> Bool,
    projectPath: (Item) -> String,
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> [SidebarRepositoryModuleSection<Item>] {
    let groups = moduleGroups(
      from: items,
      repositories: repositories,
      worktreeDisplayMode: worktreeDisplayMode,
      isPinned: isPinned,
      projectPath: projectPath,
      timestamp: timestamp,
      id: id
    )
    let groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
    var handledGroupIDs: Set<String> = []
    var sections: [SidebarRepositoryModuleSection<Item>] = []

    let mergedRepositories = WorktreeModuleResolver.mergedRepositories(repositories)
    var handledRepositoryPaths: Set<String> = []

    for folderPath in selectedFolderPaths {
      let normalizedFolderPath = WorktreeModuleResolver.normalizedDirectoryPath(folderPath)
      let childRepositories = mergedRepositories.filter {
        SessionFolderDiscovery.isDirectChild($0.path, of: normalizedFolderPath)
      }.sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
      var folderGroups: [SidebarSessionGroup<Item>] = []

      for repository in childRepositories {
        let repositoryPath = WorktreeModuleResolver.normalizedDirectoryPath(repository.path)
        handledRepositoryPaths.insert(repositoryPath)
        let modulePaths = WorktreeModuleResolver.modulePaths(
          for: [repository],
          mode: worktreeDisplayMode
        )
        let repositoryGroups = modulePaths.compactMap { groupsByID[$0] }
        folderGroups.append(contentsOf: repositoryGroups)
        handledGroupIDs.formUnion(repositoryGroups.map(\.id))
      }

      sections.append(
        SidebarRepositoryModuleSection(
          id: normalizedFolderPath,
          displayName: URL(fileURLWithPath: normalizedFolderPath).lastPathComponent,
          groups: folderGroups,
          isFolderGroup: true
        ))
    }

    for repository in mergedRepositories {
      let repositoryPath = WorktreeModuleResolver.normalizedDirectoryPath(repository.path)
      guard !handledRepositoryPaths.contains(repositoryPath) else { continue }
      let modulePaths = WorktreeModuleResolver.modulePaths(
        for: [repository],
        mode: worktreeDisplayMode
      )
      let sectionGroups = modulePaths.compactMap { groupsByID[$0] }
      guard !sectionGroups.isEmpty else { continue }

      handledGroupIDs.formUnion(sectionGroups.map(\.id))
      sections.append(
        SidebarRepositoryModuleSection(
          id: repositoryPath,
          displayName: URL(fileURLWithPath: repositoryPath).lastPathComponent,
          groups: sectionGroups
        ))
    }

    let orphanGroups = groups.filter { !handledGroupIDs.contains($0.id) }
    for group in orphanGroups {
      sections.append(
        SidebarRepositoryModuleSection(
          id: group.id,
          displayName: group.displayName,
          groups: [group]
        ))
    }

    return sections
  }

  static func statusGroups<Item>(
    from items: [Item],
    isPinned: (Item) -> Bool,
    status: (Item) -> SessionStatus?,
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> [StatusGroupCategory: [Item]] {
    var result: [StatusGroupCategory: [Item]] = [:]

    for item in items where !isPinned(item) {
      let category = StatusGroupCategory.category(for: status(item))
      result[category, default: []].append(item)
    }

    for key in result.keys {
      result[key] = sortedByActivity(result[key] ?? [], timestamp: timestamp, id: id)
    }

    return result
  }

  static func originSections<Item>(
    from items: [Item],
    origin: (Item) -> SidebarSessionOrigin
  ) -> [SidebarOriginSection<Item>] {
    var grouped: [SidebarSessionOrigin: [Item]] = [:]
    for item in items {
      grouped[origin(item), default: []].append(item)
    }
    return SidebarSessionOrigin.allCases.map { sectionOrigin in
      SidebarOriginSection(origin: sectionOrigin, items: grouped[sectionOrigin] ?? [])
    }
  }

  static func flattenedItems<Item>(
    from items: [Item],
    repositories: [SelectedRepository],
    groupMode: SidebarGroupMode,
    worktreeDisplayMode: WorktreeDisplayMode,
    collapsedProjectGroups: Set<String>,
    collapsedStatusGroups: Set<StatusGroupCategory>,
    isAttentionSectionCollapsed: Bool,
    isPinnedSectionCollapsed: Bool,
    isPinned: (Item) -> Bool,
    projectPath: (Item) -> String,
    status: (Item) -> SessionStatus?,
    timestamp: (Item) -> Date,
    id: (Item) -> String,
    manualOrder: (Item) -> Int? = { _ in nil }
  ) -> [Item] {
    flattenedItems(
      from: items,
      repositories: repositories,
      groupMode: groupMode,
      worktreeDisplayMode: worktreeDisplayMode,
      splitByOrigin: false,
      origin: { _ in .ownWork },
      collapsedOriginGroups: [],
      collapsedPinnedOrigins: [],
      collapsedProjectGroups: collapsedProjectGroups,
      collapsedStatusGroups: collapsedStatusGroups,
      collapsedScopedProjectGroups: [],
      collapsedScopedStatusGroups: [],
      isAttentionSectionCollapsed: isAttentionSectionCollapsed,
      isPinnedSectionCollapsed: isPinnedSectionCollapsed,
      isPinned: isPinned,
      projectPath: projectPath,
      status: status,
      timestamp: timestamp,
      id: id,
      manualOrder: manualOrder
    )
  }

  static func flattenedItems<Item>(
    from items: [Item],
    repositories: [SelectedRepository],
    groupMode: SidebarGroupMode,
    worktreeDisplayMode: WorktreeDisplayMode,
    splitByOrigin: Bool,
    origin: (Item) -> SidebarSessionOrigin,
    collapsedOriginGroups: Set<SidebarSessionOrigin> = [],
    collapsedPinnedOrigins: Set<SidebarSessionOrigin> = [],
    collapsedProjectGroups: Set<String> = [],
    collapsedStatusGroups: Set<StatusGroupCategory> = [],
    collapsedScopedProjectGroups: Set<ScopedProjectGroupKey> = [],
    collapsedScopedStatusGroups: Set<ScopedStatusGroupKey> = [],
    isAttentionSectionCollapsed: Bool,
    isPinnedSectionCollapsed: Bool,
    isPinned: (Item) -> Bool,
    projectPath: (Item) -> String,
    status: (Item) -> SessionStatus?,
    timestamp: (Item) -> Date,
    id: (Item) -> String,
    manualOrder: (Item) -> Int? = { _ in nil }
  ) -> [Item] {
    var result: [Item] = []
    let attentionItems = attentionItems(
      from: items,
      status: status,
      timestamp: timestamp,
      id: id
    )
    let attentionIDs = Set(attentionItems.map(id))
    let ordinaryItems = items.filter { !attentionIDs.contains(id($0)) }

    if !isAttentionSectionCollapsed {
      result.append(contentsOf: attentionItems)
    }

    if splitByOrigin {
      for section in originSections(from: ordinaryItems, origin: origin) {
        guard !collapsedOriginGroups.contains(section.origin) else { continue }
        appendGroupedItems(
          from: section.items,
          repositories: repositories,
          groupMode: groupMode,
          worktreeDisplayMode: worktreeDisplayMode,
          isPinnedCollapsed: collapsedPinnedOrigins.contains(section.origin),
          isProjectGroupCollapsed: { groupID in
            collapsedScopedProjectGroups.contains(
              ScopedProjectGroupKey(origin: section.origin, groupID: groupID)
            )
          },
          isStatusGroupCollapsed: { category in
            collapsedScopedStatusGroups.contains(
              ScopedStatusGroupKey(origin: section.origin, category: category)
            )
          },
          isPinned: isPinned,
          projectPath: projectPath,
          status: status,
          timestamp: timestamp,
          id: id,
          manualOrder: manualOrder,
          into: &result
        )
      }
      return result
    }

    appendGroupedItems(
      from: ordinaryItems,
      repositories: repositories,
      groupMode: groupMode,
      worktreeDisplayMode: worktreeDisplayMode,
      isPinnedCollapsed: isPinnedSectionCollapsed,
      isProjectGroupCollapsed: { collapsedProjectGroups.contains($0) },
      isStatusGroupCollapsed: { collapsedStatusGroups.contains($0) },
      isPinned: isPinned,
      projectPath: projectPath,
      status: status,
      timestamp: timestamp,
      id: id,
      manualOrder: manualOrder,
      into: &result
    )

    return result
  }

  private static func appendGroupedItems<Item>(
    from items: [Item],
    repositories: [SelectedRepository],
    groupMode: SidebarGroupMode,
    worktreeDisplayMode: WorktreeDisplayMode,
    isPinnedCollapsed: Bool,
    isProjectGroupCollapsed: (String) -> Bool,
    isStatusGroupCollapsed: (StatusGroupCategory) -> Bool,
    isPinned: (Item) -> Bool,
    projectPath: (Item) -> String,
    status: (Item) -> SessionStatus?,
    timestamp: (Item) -> Date,
    id: (Item) -> String,
    manualOrder: (Item) -> Int?,
    into result: inout [Item]
  ) {
    if !isPinnedCollapsed {
      result.append(
        contentsOf: pinnedItems(
          from: items,
          isPinned: isPinned,
          timestamp: timestamp,
          id: id,
          manualOrder: manualOrder
        ))
    }

    switch groupMode {
    case .repo:
      let groups = moduleGroups(
        from: items,
        repositories: repositories,
        worktreeDisplayMode: worktreeDisplayMode,
        isPinned: isPinned,
        projectPath: projectPath,
        timestamp: timestamp,
        id: id
      )

      for group in groups where !isProjectGroupCollapsed(group.id) {
        result.append(contentsOf: group.items)
      }

    case .status:
      let groups = statusGroups(
        from: items,
        isPinned: isPinned,
        status: status,
        timestamp: timestamp,
        id: id
      )

      for category in StatusGroupCategory.allCases where !isStatusGroupCollapsed(category) {
        result.append(contentsOf: groups[category] ?? [])
      }
    }
  }

  /// Repositions one pinned row before or after the row under the pointer.
  ///
  /// The dragged row is removed before the target index is calculated, so the
  /// operation remains correct regardless of which direction the row moves.
  /// Returns `nil` for invalid inputs and unchanged placements.
  static func reorderedIDs(
    _ ids: [String],
    movingID: String,
    targetID: String,
    placement: PinnedSessionDropPlacement
  ) -> [String]? {
    guard movingID != targetID,
      ids.contains(movingID),
      ids.contains(targetID)
    else { return nil }

    let remainingIDs = ids.filter { $0 != movingID }
    guard let targetIndex = remainingIDs.firstIndex(of: targetID) else {
      return nil
    }

    var reorderedIDs = remainingIDs
    let insertionIndex = placement == .before ? targetIndex : targetIndex + 1
    reorderedIDs.insert(movingID, at: insertionIndex)

    return reorderedIDs == ids ? nil : reorderedIDs
  }

  static func nextID(
    in orderedIDs: [String],
    currentID: String?,
    direction: SidebarSessionNavigationDirection
  ) -> String? {
    guard !orderedIDs.isEmpty else { return nil }
    guard let currentID,
      let currentIndex = orderedIDs.firstIndex(of: currentID)
    else {
      return orderedIDs.first
    }

    let newIndex: Int
    switch direction {
    case .forward:
      newIndex = (currentIndex + 1) % orderedIDs.count
    case .backward:
      newIndex = (currentIndex - 1 + orderedIDs.count) % orderedIDs.count
    }
    return orderedIDs[newIndex]
  }

  private static func sortedByActivity<Item>(
    _ items: [Item],
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> [Item] {
    items.sorted { orderedByActivity($0, $1, timestamp: timestamp, id: id) }
  }

  private static func orderedByActivity<Item>(
    _ lhs: Item,
    _ rhs: Item,
    timestamp: (Item) -> Date,
    id: (Item) -> String
  ) -> Bool {
    let lhsTimestamp = timestamp(lhs)
    let rhsTimestamp = timestamp(rhs)
    if lhsTimestamp != rhsTimestamp {
      return lhsTimestamp > rhsTimestamp
    }
    return id(lhs) < id(rhs)
  }
}

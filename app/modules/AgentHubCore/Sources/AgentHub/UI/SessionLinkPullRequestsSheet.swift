//
//  SessionLinkPullRequestsSheet.swift
//  AgentHub
//

import AgentHubGitHub
import SwiftUI

struct SessionLinkPullRequestsSheet: View {
  let session: CLISession
  let providerKind: SessionProviderKind
  let customName: String?
  var detectedPullRequestReferences: [GitHubPullRequestURLReference] = []
  @Bindable var reviewsViewModel: GitHubReviewsViewModel
  let onDismiss: () -> Void

  @State private var searchText = ""
  @State private var selectedPullRequestIDs: Set<String> = []
  @State private var initialLinkedPullRequestIDs: Set<String> = []
  @State private var didInitializeSelection = false
  @State private var isSaving = false
  @FocusState private var isSearchFocused: Bool

  private var sessionTitle: String {
    let cleanedCustom = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanedBranch = session.branchName?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (cleanedCustom?.isEmpty == false ? cleanedCustom : nil)
      ?? (cleanedBranch?.isEmpty == false ? cleanedBranch : nil)
      ?? session.slug
      ?? session.shortId
  }

  private var sortedPullRequests: [GitHubProjectPullRequest] {
    reviewsViewModel.pullRequests.sorted { lhs, rhs in
      let lhsSelected = initialLinkedPullRequestIDs.contains(lhs.id)
      let rhsSelected = initialLinkedPullRequestIDs.contains(rhs.id)
      if lhsSelected != rhsSelected {
        return lhsSelected
      }
      if lhs.updatedAt != rhs.updatedAt {
        return (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
      }
      return lhs.number > rhs.number
    }
  }

  private var filteredPullRequests: [GitHubProjectPullRequest] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return sortedPullRequests }
    return sortedPullRequests.filter { pullRequest in
      pullRequest.title.localizedCaseInsensitiveContains(query)
        || "#\(pullRequest.number)".localizedCaseInsensitiveContains(query)
        || String(pullRequest.number).localizedCaseInsensitiveContains(query)
        || pullRequest.repositoryNameWithOwner.localizedCaseInsensitiveContains(query)
        || (pullRequest.authorLogin?.localizedCaseInsensitiveContains(query) ?? false)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Link Pull Requests")
          .font(.primaryLarge)
        Text("\(providerKind.rawValue) · \(sessionTitle)")
          .font(.secondaryDefault)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .font(.system(size: 12))
        TextField("Search PRs by title, #number, repo, or @author", text: $searchText)
          .textFieldStyle(.plain)
          .focused($isSearchFocused)
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.tertiary)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(Color.primary.opacity(0.05))
      )

      if reviewsViewModel.pullRequests.isEmpty {
        VStack(spacing: DesignTokens.Spacing.sm) {
          if reviewsViewModel.isRefreshing {
            ProgressView("Loading pull requests…")
          } else {
            ContentUnavailableView(
              "No pull requests loaded",
              systemImage: "arrow.triangle.pull",
              description: Text("Load your GitHub Project review queue to link pull requests to this session.")
            )
            Button("Load Pull Requests") {
              Task { await reviewsViewModel.load() }
            }
            .buttonStyle(.borderedProminent)
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 280)
      } else if filteredPullRequests.isEmpty {
        ContentUnavailableView(
          "No matching pull requests",
          systemImage: "magnifyingglass",
          description: Text("Try a different PR number, title, repository, or author.")
        )
        .frame(height: 280)
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(filteredPullRequests) { pullRequest in
              pullRequestRow(pullRequest)
            }
          }
        }
        .frame(height: 280)
      }

      HStack {
        Text("\(selectedPullRequestIDs.count) selected")
          .font(.secondaryCaption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", role: .cancel, action: onDismiss)
          .keyboardShortcut(.cancelAction)
        Button("Save") {
          saveSelection()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(isSaving || reviewsViewModel.pullRequests.isEmpty)
      }
    }
    .padding(DesignTokens.Spacing.lg)
    .frame(width: 560)
    .onAppear {
      isSearchFocused = true
      initializeSelectionIfNeeded()
    }
    .onChange(of: reviewsViewModel.pullRequests) { _, _ in
      initializeSelectionIfNeeded()
    }
  }

  private func pullRequestRow(_ pullRequest: GitHubProjectPullRequest) -> some View {
    let isChecked = selectedPullRequestIDs.contains(pullRequest.id)
    let isOwn = reviewsViewModel.isOwnPullRequest(pullRequest) == true
    return Button {
      if isChecked {
        selectedPullRequestIDs.remove(pullRequest.id)
      } else {
        selectedPullRequestIDs.insert(pullRequest.id)
      }
    } label: {
      HStack(spacing: 10) {
        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
          .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
          .font(.system(size: 14))

        VStack(alignment: .leading, spacing: 2) {
          Text(pullRequest.title)
            .font(.secondaryDefault)
            .foregroundStyle(.primary)
            .lineLimit(1)

          HStack(spacing: 6) {
            Text("#\(pullRequest.number)")
              .font(.jetBrainsMono(size: 10, weight: .semibold))
            Text("·")
              .foregroundStyle(.tertiary)
            Text(pullRequest.repositoryName)
            if let author = pullRequest.authorLogin {
              Text("·")
                .foregroundStyle(.tertiary)
              Text(isOwn ? "@\(author) (you)" : "@\(author)")
                .foregroundStyle(isOwn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.blue))
            }
          }
          .font(.secondaryCaption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }

        Spacer(minLength: 4)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(isChecked ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func initializeSelectionIfNeeded() {
    guard !didInitializeSelection, !reviewsViewModel.pullRequests.isEmpty else { return }
    didInitializeSelection = true

    let itemID = SidebarSessionItemID.monitored(provider: providerKind, sessionId: session.id)
    let linkedRefs = reviewsViewModel.linkedPullRequestReferencesByItemID(provider: providerKind)[itemID] ?? []
    let suppressedURLs = reviewsViewModel.suppressedPullRequestURLs(for: itemID)
    let activeDetectedURLs = Set(
      detectedPullRequestReferences
        .map { $0.url.lowercased() }
        .filter { !suppressedURLs.contains($0) }
    )
    let linkedURLs = Set(linkedRefs.map { $0.url.lowercased() }).union(activeDetectedURLs)

    var linkedIDs: Set<String> = []
    for pullRequest in reviewsViewModel.pullRequests {
      let hasExplicitLaunch = reviewsViewModel.reviewSessionLaunches(for: pullRequest).contains {
        $0.provider == providerKind && $0.sessionID == session.id
      }
      if hasExplicitLaunch || linkedURLs.contains(pullRequest.url.lowercased()) {
        linkedIDs.insert(pullRequest.id)
      }
    }

    initialLinkedPullRequestIDs = linkedIDs
    selectedPullRequestIDs = linkedIDs
  }

  private func saveSelection() {
    isSaving = true
    let selectedPRs = reviewsViewModel.pullRequests.filter { selectedPullRequestIDs.contains($0.id) }
    let initiallyLinkedPRs = reviewsViewModel.pullRequests.filter {
      initialLinkedPullRequestIDs.contains($0.id)
    }
    Task {
      await reviewsViewModel.setLinkedPullRequests(
        selectedPRs,
        forSession: session,
        provider: providerKind,
        currentlyLinkedPullRequests: initiallyLinkedPRs
      )
      isSaving = false
      onDismiss()
    }
  }
}

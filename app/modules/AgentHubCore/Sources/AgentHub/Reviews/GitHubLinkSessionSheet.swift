//
//  GitHubLinkSessionSheet.swift
//  AgentHub
//

import AgentHubGitHub
import SwiftUI

struct GitHubLinkSessionTarget: Identifiable {
  let id = UUID()
  let pullRequests: [GitHubProjectPullRequest]
  let title: String
}

private struct LinkableSessionCandidate: Identifiable {
  let provider: SessionProviderKind
  let session: CLISession
  let displayName: String
  let status: SessionStatus?
  let isMonitored: Bool
  let linkedPRNumbers: [Int]

  var id: String {
    SidebarSessionItemID.monitored(provider: provider, sessionId: session.id)
  }
}

struct GitHubLinkSessionSheet: View {
  let target: GitHubLinkSessionTarget
  let viewModels: [CLISessionsViewModel]
  let reviewsViewModel: GitHubReviewsViewModel
  let onCancel: () -> Void
  let onLink: (SessionProviderKind, CLISession) -> Void

  @State private var searchText = ""
  @State private var selectedCandidateID: String?
  @FocusState private var isSearchFocused: Bool

  private var candidates: [LinkableSessionCandidate] {
    var seen: Set<String> = []
    var results: [LinkableSessionCandidate] = []

    for viewModel in viewModels {
      let provider = viewModel.providerKind
      let monitoredIDs = Set(viewModel.monitoredSessionList.map(\.id))
      let linkedRefsByItemID = reviewsViewModel.linkedPullRequestReferencesByItemID(provider: provider)
      let orderedSessions = viewModel.monitoredSessionList + viewModel.allSessions

      for session in orderedSessions {
        let itemID = SidebarSessionItemID.monitored(provider: provider, sessionId: session.id)
        guard seen.insert(itemID).inserted else { continue }

        let customName = viewModel.sessionCustomNames[session.id]?.trimmingCharacters(
          in: .whitespacesAndNewlines)
        let branch = session.branchName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName =
          (customName?.isEmpty == false ? customName : nil)
          ?? (branch?.isEmpty == false ? branch : nil)
          ?? session.slug
          ?? "\(session.projectName) · \(session.shortId)"

        let linkedNumbers = Array(
          Set(
            (linkedRefsByItemID[itemID] ?? []).map(\.number)
              + viewModel.pullRequestReferences(for: session.id).map(\.number)
          )
        ).sorted()

        results.append(
          LinkableSessionCandidate(
            provider: provider,
            session: session,
            displayName: displayName,
            status: viewModel.sessionStatus(for: session.id),
            isMonitored: monitoredIDs.contains(session.id),
            linkedPRNumbers: linkedNumbers
          )
        )
      }
    }

    return results.sorted { lhs, rhs in
      if lhs.isMonitored != rhs.isMonitored {
        return lhs.isMonitored
      }
      if lhs.session.lastActivityAt != rhs.session.lastActivityAt {
        return lhs.session.lastActivityAt > rhs.session.lastActivityAt
      }
      return lhs.id < rhs.id
    }
  }

  private var filteredCandidates: [LinkableSessionCandidate] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return candidates }
    return candidates.filter { candidate in
      candidate.displayName.localizedCaseInsensitiveContains(query)
        || candidate.session.projectName.localizedCaseInsensitiveContains(query)
        || (candidate.session.branchName?.localizedCaseInsensitiveContains(query) ?? false)
        || candidate.provider.rawValue.localizedCaseInsensitiveContains(query)
        || candidate.linkedPRNumbers.contains { "#\($0)".localizedCaseInsensitiveContains(query) }
    }
  }

  private var selectedCandidate: LinkableSessionCandidate? {
    candidates.first { $0.id == selectedCandidateID }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          target.pullRequests.count == 1
            ? "Link Session to PR #\(target.pullRequests[0].number)"
            : "Link Session to \(target.pullRequests.count) Pull Requests"
        )
        .font(.primaryLarge)

        Text(target.title)
          .font(.secondaryDefault)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }

      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .font(.system(size: 12))
        TextField("Filter sessions by name, branch, repo, or PR #", text: $searchText)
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

      if filteredCandidates.isEmpty {
        ContentUnavailableView(
          "No matching sessions",
          systemImage: "terminal",
          description: Text("Start or select a session in Sessions, or clear the search filter.")
        )
        .frame(height: 280)
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(filteredCandidates) { candidate in
              candidateRow(candidate)
            }
          }
        }
        .frame(height: 280)
      }

      HStack {
        Text("Existing explicit links are preserved; this adds the selected PR(s) to the session.")
          .font(.secondaryCaption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button("Link Session") {
          guard let selectedCandidate else { return }
          onLink(selectedCandidate.provider, selectedCandidate.session)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selectedCandidate == nil)
      }
    }
    .padding(DesignTokens.Spacing.lg)
    .frame(width: 560)
    .onAppear {
      isSearchFocused = true
      if selectedCandidateID == nil {
        selectedCandidateID = filteredCandidates.first?.id
      }
    }
  }

  private func candidateRow(_ candidate: LinkableSessionCandidate) -> some View {
    let isSelected = selectedCandidateID == candidate.id
    return Button {
      selectedCandidateID = candidate.id
    } label: {
      HStack(spacing: 10) {
        Circle()
          .fill(statusColor(candidate.status, isMonitored: candidate.isMonitored))
          .frame(width: 7, height: 7)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(candidate.displayName)
              .font(.secondaryDefault)
              .foregroundStyle(.primary)
              .lineLimit(1)
            if candidate.isMonitored {
              Text("Open")
                .font(.geist(size: 9, weight: .semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.green.opacity(0.14)))
            }
          }

          HStack(spacing: 6) {
            Text(candidate.provider.rawValue)
              .foregroundStyle(Color.brandPrimary(for: candidate.provider))
            Text("·")
              .foregroundStyle(.tertiary)
            Text(candidate.session.projectName)
              .foregroundStyle(.secondary)
            if !candidate.linkedPRNumbers.isEmpty {
              Text("·")
                .foregroundStyle(.tertiary)
              Text(candidate.linkedPRNumbers.prefix(4).map { "#\($0)" }.joined(separator: ", "))
                .foregroundStyle(.blue)
            }
            Spacer(minLength: 4)
            Text(candidate.session.lastActivityAt, style: .relative)
              .foregroundStyle(.tertiary)
          }
          .font(.secondaryCaption)
          .lineLimit(1)
        }

        Spacer(minLength: 4)

        if isSelected {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func statusColor(_ status: SessionStatus?, isMonitored: Bool) -> Color {
    switch status {
    case .thinking, .executingTool: return .blue
    case .waitingForUser: return .green
    case .awaitingApproval: return .orange
    case .idle: return .secondary
    case nil: return isMonitored ? .secondary : .gray.opacity(0.45)
    }
  }
}

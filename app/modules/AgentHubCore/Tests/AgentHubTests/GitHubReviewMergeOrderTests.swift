import AgentHubGitHub
import Foundation
import Testing

@testable import AgentHubCore

@Suite("Review merge order")
struct GitHubReviewMergeOrderTests {
  @Test("Chains group by dependency and Jira key, in merge order; the rest stay independent")
  func sections() {
    func row(_ number: Int, _ repo: String, _ title: String, dependsOn: [String] = [])
      -> GitHubReviewTableRow
    {
      GitHubReviewTableRow(
        pullRequest: GitHubProjectPullRequest(
          id: "\(repo)\(number)", number: number, title: title, url: "", repositoryName: repo,
          repositoryNameWithOwner: "gl-ventures/\(repo)", authorLogin: nil, updatedAt: nil,
          isDraft: false, state: "OPEN", projectStatus: nil,
          dependencies: dependsOn.map { GitHubPullRequestDependency(reference: $0) }),
        sessionLinks: [])
    }
    let rows = [
      row(993, "xfa-api", "XFA-3015: MCP describe", dependsOn: ["gl-ventures/xfa-analytics-service#37"]),
      row(1666, "xfa-dashboard", "Tables follow the design system"),
      row(37, "xfa-analytics-service", "All sources", dependsOn: ["gl-ventures/xfa-analytics-service#36"]),
      row(36, "xfa-analytics-service", "XFA-3015: Cloudflare audit"),
    ]

    let sections = GitHubReviewMergeOrder.sections(for: rows)

    #expect(sections.map(\.isChain) == [true, false])
    #expect(sections[0].ticketKey == "XFA-3015")
    #expect(sections[0].rows.map(\.pullRequest.number) == [36, 37, 993])
    #expect(sections[0].rows.map { $0.mergeStep?.step } == [1, 2, 3])
    #expect(sections[0].rows.map { $0.mergeStep?.isReady } == [true, false, false])
    #expect(sections[0].rows[2].mergeStep?.waitingOn == ["xfa-analytics-service#37"])
    #expect(sections[0].rows[1].mergeStep?.waitingOn == ["#36"])
    #expect(sections[1].rows.map(\.pullRequest.number) == [1666])
  }
}

import Foundation
import Testing

@testable import AgentHubGitHub

/// Bodies are real gl-ventures pull request text (shortened), as written before any convention.
@Suite("Pull request dependency parser")
struct GitHubPullRequestDependencyParserTests {
  private let repositories = [
    "gl-ventures/xfa-api", "gl-ventures/xfa-dashboard", "gl-ventures/xfa-docs",
    "gl-ventures/xfa-analytics-service", "gl-ventures/xfa-native-desktop-application",
    "gl-ventures/xfa-notification-service", "gl-ventures/xfa-organizations-service",
    "gl-ventures/xfa-application-service", "gl-ventures/xfa-device-api",
  ]

  /// "a > b" means b merges after a; repositories without the owner, `+` marks deploy.
  private func order(_ body: String, _ reference: String, listed: Set<String> = []) -> Set<String> {
    let result = GitHubPullRequestDependencyParser.parse(
      body: body, reference: "gl-ventures/\(reference)", repositories: repositories,
      listed: Set(listed.map { "gl-ventures/\($0)" }))
    return Set(result.edges.map {
      let short = { (reference: String) in reference.replacingOccurrences(of: "gl-ventures/", with: "") }
      return "\(short($0.before)) > \(short($0.after))\($0.waitsForDeploy ? " +" : "")"
    })
  }

  @Test("Merge order sentences with first, then, this PR and deploy")
  func mergeOrderSentences() {
    #expect(
      order(
        """
        **Draft. Merge order: xfa-analytics-service #36 first, then #37 rebased onto it, then #38; this PR only after all three are deployed.**
        Paired with gl-ventures/xfa-analytics-service#36, gl-ventures/xfa-analytics-service#37 and gl-ventures/xfa-analytics-service#38.
        """,
        "xfa-api#993")
        == [
          "xfa-analytics-service#36 > xfa-analytics-service#37",
          "xfa-analytics-service#37 > xfa-analytics-service#38",
          "xfa-analytics-service#38 > xfa-api#993 +",
        ])
    #expect(
      order(
        "- Merge order: xfa-api #988 first, then this PR, then gl-ventures/xfa-dashboard#1638 (stacked on #1548, merges after it).",
        "xfa-api#977", listed: ["xfa-dashboard#1548"])
        == [
          "xfa-api#988 > xfa-api#977", "xfa-api#977 > xfa-dashboard#1638",
          "xfa-dashboard#1548 > xfa-dashboard#1638",
        ])
    #expect(
      order(
        "- Merge order: this PR before xfa-dashboard #1643 (the dashboard half, also approved by phxlle on its head).",
        "xfa-api#983")
        == ["xfa-api#983 > xfa-dashboard#1643"])
    #expect(
      order(
        "- Merge order: xfa-api #988 first; gl-ventures/xfa-analytics-service#12 before this PR and before gl-ventures/xfa-dashboard#1567.",
        "xfa-api#927")
        == [
          "xfa-analytics-service#12 > xfa-api#927", "xfa-analytics-service#12 > xfa-dashboard#1567",
        ])
    #expect(
      order(
        "**Merge order:** merge #1171 first, then rebase this; the three rebase steps are in the spec (\"Merge order with #1171\").",
        "xfa-native-desktop-application#1176")
        == ["xfa-native-desktop-application#1171 > xfa-native-desktop-application#1176"])
    #expect(
      order(
        "- Merge order: xfa-api #983 first (also approved by phxlle, 2026-11-25), then this PR. Until #983 deploys the columns show \"Unknown\".",
        "xfa-dashboard#1643")
        == ["xfa-api#983 > xfa-dashboard#1643", "xfa-api#983 > xfa-dashboard#1643 +"])
  }

  @Test("Merge after, stacked on, depends on and needs, with the speaker as the one who waits")
  func waitingPhrases() {
    #expect(
      order("**Merge after #1054** (this branch is stacked on it); then merge main into this branch.",
        "xfa-native-desktop-application#1169")
        == ["xfa-native-desktop-application#1054 > xfa-native-desktop-application#1169"])
    #expect(
      order("Stacked on #1410. Merge #1410 first. The base is design-system/2026.", "xfa-dashboard#1611")
        == ["xfa-dashboard#1410 > xfa-dashboard#1611"])
    #expect(
      order("Depends on: https://github.com/gl-ventures/xfa-application-service/pull/372", "xfa-api#987")
        == ["xfa-application-service#372 > xfa-api#987"])
    #expect(
      order(
        "- Depends on gl-ventures/xfa-application-service#368 (the PATCH there). **Merge after #368 is deployed**; until then this route answers 500.",
        "xfa-api#974")
        == [
          "xfa-application-service#368 > xfa-api#974", "xfa-application-service#368 > xfa-api#974 +",
        ])
    #expect(
      order("Merges after gl-ventures/xfa-device-api#956 and xfa-api #959 are deployed.", "xfa-docs#342")
        == ["xfa-device-api#956 > xfa-docs#342 +", "xfa-api#959 > xfa-docs#342 +"])
  }

  @Test("A numbered merge order list, and a list introduced by Merge after:")
  func lists() {
    let numbered = """
      ## Merge order (updated 2026-11-26)

      1. This PR (#36) merges first.
      2. #37 is then rebased onto main. Conflicts to resolve: template.yaml, Makefile.
      3. #38 (billing) after that.
      4. The paired xfa-api describe PR (https://github.com/gl-ventures/xfa-api/pull/993) is re-pinned last, after #37 is rebased, and merged only once all three are deployed.
      """
    #expect(
      order(numbered, "xfa-analytics-service#36",
        listed: ["xfa-analytics-service#37", "xfa-analytics-service#38"]) == [
        "xfa-analytics-service#36 > xfa-analytics-service#37",
        "xfa-analytics-service#37 > xfa-analytics-service#38",
        "xfa-analytics-service#38 > xfa-api#993",
        "xfa-analytics-service#37 > xfa-api#993 +",
      ])
    let afterList = """
      ## Dependencies & Merge Order
      - **Merge order (3/3)**: Merge after:
        1. https://github.com/gl-ventures/xfa-notification-service/pull/646
        2. https://github.com/gl-ventures/xfa-api/pull/986
      """
    #expect(
      order(afterList, "xfa-dashboard#1655") == [
        "xfa-notification-service#646 > xfa-dashboard#1655", "xfa-api#986 > xfa-dashboard#1655",
        "xfa-notification-service#646 > xfa-api#986",
      ])
  }

  @Test("Remarks that name pull requests without an order give none")
  func remarks() {
    for body in [
      "**Merge order**: independent. The AGENTS.md Fix rules this PR adds do not wait for #1161 or #1165. Whichever of those merges after this one keeps both sides.",
      "First run (before merging #609): Android core 9m23s, all green.",
      "- claude.ai keeps the tools/list it read earlier (the connector still shows the tool list from before #927).",
      "- **Dependencies.** xfa-api #985 merged 2026-11-25; xfa-dashboard #1654 (the question) is open and approved.",
      "Follow-up to #1636: the Feature flags page was only shown to System Administrators.",
      "Merge-order note (from #352): see the spec.",
      "- The pin is redone last, from #37's head and #38's if it moved.",
    ] {
      #expect(order(body, "xfa-api#900").isEmpty, "\(body)")
    }
  }

  @Test("A bare number takes the repository the body names with it")
  func bareNumbers() {
    let body = """
      Paired with gl-ventures/xfa-analytics-service#36 and gl-ventures/xfa-analytics-service#37.
      Merging after #36: #36's test builds a raw row by hand.
      """
    #expect(order(body, "xfa-api#993") == ["xfa-analytics-service#36 > xfa-api#993"])
    let related = GitHubPullRequestDependencyParser.parse(
      body: body, reference: "gl-ventures/xfa-api#993", repositories: repositories)
    #expect(related.related == ["gl-ventures/xfa-analytics-service#36", "gl-ventures/xfa-analytics-service#37"])
  }
}

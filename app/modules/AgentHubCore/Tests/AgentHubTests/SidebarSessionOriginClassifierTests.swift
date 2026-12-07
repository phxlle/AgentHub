import AgentHubGitHub
import Foundation
import Testing

@testable import AgentHubCore

@Suite("Sidebar session origin classifier")
struct SidebarSessionOriginClassifierTests {
  @Test("Reviews-tab launch for a colleague's PR classifies as PR Review with author")
  func colleagueReviewLaunchIsPRReview() {
    let launch = GitHubReviewSessionLaunch(
      pullRequestID: "PR_1",
      pullRequestURL: "https://github.com/gl-ventures/xfa-dashboard/pull/1722",
      provider: .claude,
      pendingID: nil,
      sessionID: "session-1",
      projectPath: "/tmp/xfa-dashboard",
      pullRequestAuthorLogin: "gijsvl",
      launchKind: .independentReview,
      launchedAt: .now
    )

    let classification = SidebarSessionOriginClassifier.classify(
      firstMessage: "Perform an independent code review of this pull request",
      reviewLaunch: launch,
      viewerLogin: "phxlle"
    )

    #expect(classification.origin == .prReview)
    #expect(classification.reviewAuthorLogin == "gijsvl")
    #expect(classification.reviewBadgeText == "Review · @gijsvl")
  }

  @Test("Reviews-tab launch for user's own PR stays in My Work")
  func ownPRReviewLaunchIsMyWork() {
    let launch = GitHubReviewSessionLaunch(
      pullRequestID: "PR_2",
      pullRequestURL: "https://github.com/gl-ventures/xfa-dashboard/pull/1724",
      provider: .claude,
      pendingID: nil,
      sessionID: "session-2",
      projectPath: "/tmp/xfa-dashboard",
      pullRequestAuthorLogin: "phxlle",
      launchKind: .independentReview,
      launchedAt: .now
    )

    let classification = SidebarSessionOriginClassifier.classify(
      firstMessage: "Perform an independent code review",
      reviewLaunch: launch,
      viewerLogin: "PHXLLE"
    )

    #expect(classification.origin == .ownWork)
    #expect(classification.reviewAuthorLogin == nil)
    #expect(classification.reviewBadgeText == nil)
  }

  @Test("Reviews-tab fixCI and resolveComments launches stay in My Work even when viewerLogin is nil")
  func fixCIAndResolveCommentsAreMyWork() {
    for kind in [GitHubPromptTemplate.BuiltInKind.fixCI, .resolveComments] {
      let launch = GitHubReviewSessionLaunch(
        pullRequestID: "PR_3",
        pullRequestURL: "https://github.com/gl-ventures/xfa-api/pull/1030",
        provider: .codex,
        pendingID: nil,
        sessionID: "session-3",
        projectPath: "/tmp/xfa-api",
        pullRequestAuthorLogin: "phxlle",
        launchKind: kind,
        launchedAt: .now
      )

      let classification = SidebarSessionOriginClassifier.classify(
        firstMessage: nil,
        reviewLaunch: launch,
        viewerLogin: nil
      )

      #expect(classification.origin == .ownWork)
    }
  }

  @Test("Legacy Reviews-tab launch without author or launchKind classifies as PR Review")
  func legacyReviewLaunchIsPRReview() {
    let launch = GitHubReviewSessionLaunch(
      pullRequestID: "PR_legacy",
      pullRequestURL: "https://github.com/gl-ventures/xfa-api/pull/999",
      provider: .claude,
      pendingID: nil,
      sessionID: "session-legacy",
      projectPath: "/tmp/xfa-api",
      launchedAt: .now
    )

    let classification = SidebarSessionOriginClassifier.classify(
      firstMessage: nil,
      reviewLaunch: launch,
      viewerLogin: nil
    )

    #expect(classification.origin == .prReview)
    #expect(classification.reviewBadgeText == "PR Review")
  }

  @Test("Manual independent review prompt extracts Author line")
  func manualIndependentReviewPromptExtractsAuthor() {
    let prompt = """
      Perform an independent code review of this pull request:
      - Pull request: Add shared signals (#1091)
      - URL: https://github.com/gl-ventures/xfa-statistics-service/pull/1091
      - Author: @gijsvl
      """

    let classification = SidebarSessionOriginClassifier.classify(
      firstMessage: prompt,
      viewerLogin: "phxlle"
    )

    #expect(classification.origin == .prReview)
    #expect(classification.reviewAuthorLogin == "gijsvl")
  }

  @Test("Manual Dutch and English PR review requests classify as PR Review")
  func manualDutchAndEnglishReviewPrompts() {
    let dutch = SidebarSessionOriginClassifier.classify(
      firstMessage: "kan je nu deze pr nakijken: https://github.com/gl-ventures/xfa-dashboard/pull/1689",
      viewerLogin: "phxlle"
    )
    #expect(dutch.origin == .prReview)

    let english = SidebarSessionOriginClassifier.classify(
      firstMessage: "Review xfa-dashboard PR #1689 (Renovate security update)",
      viewerLogin: "phxlle"
    )
    #expect(english.origin == .prReview)
  }

  @Test("Addressing review feedback or moving own PRs back to review stays in My Work")
  func addressingReviewFeedbackIsMyWork() {
    let dutchMove = SidebarSessionOriginClassifier.classify(
      firstMessage: "zet de pr's terug in code review aub: xfa-statistics-service #1091",
      viewerLogin: "phxlle"
    )
    #expect(dutchMove.origin == .ownWork)

    let addressComments = SidebarSessionOriginClassifier.classify(
      firstMessage: "Address Gijs's changes-requested review on xfa-statistics-service #1095",
      viewerLogin: "phxlle"
    )
    #expect(addressComments.origin == .ownWork)
  }

  @Test("Local workflow self-reviewer stays in My Work")
  func localWorkflowSelfReviewerIsMyWork() {
    let prompt = """
      You are the independent read-only review agent for XFA-4626.
      Review the current working tree and git diff.
      """

    let classification = SidebarSessionOriginClassifier.classify(
      firstMessage: prompt,
      viewerLogin: "phxlle"
    )

    #expect(classification.origin == .ownWork)
  }

  @Test("Own Jira ticket or implementation session referencing another PR stays in My Work")
  func ownTicketAndReferenceURLStayInMyWork() {
    let jiraSession = SidebarSessionOriginClassifier.classify(
      firstMessage: "Work on Jira ticket XFA-4655: implement self-service catalog",
      branchName: "feat/XFA-4655-catalog",
      viewerLogin: "phxlle"
    )
    #expect(jiraSession.origin == .ownWork)

    let colleaguePR = GitHubProjectPullRequest(
      id: "PR_ref",
      number: 1179,
      title: "Self-service desktop",
      url: "https://github.com/gl-ventures/xfa-native-desktop-application/pull/1179",
      repositoryName: "xfa-native-desktop-application",
      repositoryNameWithOwner: "gl-ventures/xfa-native-desktop-application",
      authorLogin: "lars",
      updatedAt: nil,
      isDraft: false,
      state: "OPEN",
      projectStatus: nil
    )

    let implementationWithReference = SidebarSessionOriginClassifier.classify(
      firstMessage: "Implement XFA-4655 catalog integration following https://github.com/gl-ventures/xfa-native-desktop-application/pull/1179",
      associatedPullRequest: colleaguePR,
      hasLinkedPullRequest: true,
      viewerLogin: "phxlle"
    )
    #expect(implementationWithReference.origin == .ownWork)
  }

  @Test("Manual override takes precedence over automatic classification")
  func manualOverrideTakesPrecedence() {
    let forcedPRReview = SidebarSessionOriginClassifier.classify(
      firstMessage: "Work on Jira ticket XFA-4655",
      viewerLogin: "phxlle",
      manualOverride: .prReview
    )
    #expect(forcedPRReview.origin == .prReview)

    let forcedOwnWork = SidebarSessionOriginClassifier.classify(
      firstMessage: "Perform an independent code review of this pull request\n- Author: @gijsvl",
      viewerLogin: "phxlle",
      manualOverride: .ownWork
    )
    #expect(forcedOwnWork.origin == .ownWork)
    #expect(forcedOwnWork.reviewAuthorLogin == nil)
  }
}

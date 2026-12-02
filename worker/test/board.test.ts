import { describe, expect, it } from "vitest";
import { buildBoard, toPullRequest, withHidden, type GqlPullRequest } from "../src/board";
import { toConfig } from "../src/config";
import example from "../rules.example.json";
import { verifySignature } from "../src/signature";
import { affectsBoard } from "../src/events";

const cfg = toConfig(example);
const user = (login: string) => ({ login, __typename: "User" });
const bot = (login: string) => ({ login, __typename: "Bot" });
const review = (author: { login: string; __typename: string }, state: string, submittedAt: string) => ({ author, state, submittedAt });

function pr(overrides: Partial<GqlPullRequest> = {}): GqlPullRequest {
  return {
    number: 1,
    title: "A change",
    url: "https://github.com/acme/web-app/pull/1",
    body: "",
    isDraft: false,
    headRefOid: "abc123",
    reviewDecision: null,
    mergeable: "MERGEABLE",
    mergeStateStatus: "BLOCKED",
    additions: 1,
    deletions: 1,
    changedFiles: 1,
    repository: { nameWithOwner: "acme/web-app", name: "web-app" },
    author: user("octocat"),
    labels: { nodes: [] },
    reviews: { nodes: [] },
    commits: { nodes: [{ commit: { committedDate: "2026-11-25T10:00:00Z", statusCheckRollup: null } }] },
    ...overrides,
  };
}
const devin = { author: bot("devin-ai-integration") };

describe("buckets", () => {
  it("puts your PR in needs review until someone approves it", () => {
    expect(toPullRequest(pr(), cfg).bucket).toBe("needs_review");
    expect(toPullRequest(pr({ reviews: { nodes: [review(user("ari"), "APPROVED", "2026-11-26T00:00:00Z")] } }), cfg).bucket).toBe("ready");
  });

  it("counts approvals from bots", () => {
    const reviews = { nodes: [review(bot("pr-reviewer"), "APPROVED", "x")] };
    const result = toPullRequest(pr({ reviews }), cfg);
    expect(result.bucket).toBe("ready");
    expect(result.thirdPartyApprovers).toEqual(["pr-reviewer"]);
  });

  it("ignores comments from bots, including bot user accounts", () => {
    const reviews = { nodes: [review(user("acme-bot"), "COMMENTED", "x"), review(bot("coderabbitai"), "CHANGES_REQUESTED", "x")] };
    const result = toPullRequest(pr({ reviews }), cfg);
    expect(result.bucket).toBe("needs_review");
    expect(result.commentedButNotApproved).toBe(false);
  });

  it("keeps an approval standing after a later comment, and drops it after changes are requested", () => {
    const comment = [review(user("ari"), "APPROVED", "2026-11-26T00:00:00Z"), review(user("ari"), "COMMENTED", "2026-11-27T00:00:00Z")];
    expect(toPullRequest(pr({ reviews: { nodes: comment } }), cfg).bucket).toBe("ready");
    const changes = [review(user("ari"), "APPROVED", "2026-11-26T00:00:00Z"), review(user("ari"), "CHANGES_REQUESTED", "2026-11-27T00:00:00Z")];
    expect(toPullRequest(pr({ reviews: { nodes: changes } }), cfg).bucket).toBe("needs_review");
  });

  it("sorts Devin PRs by your pre-check, then third-party approval", () => {
    expect(toPullRequest(pr(devin), cfg).bucket).toBe("needs_your_precheck");
    const mine = { nodes: [review(user("octocat"), "APPROVED", "2026-11-26T00:00:00Z")] };
    const stack = toPullRequest(pr({ ...devin, reviews: mine }), cfg);
    expect(stack.bucket).toBe("stack_ready");
    expect(stack.author).toBe("app/devin-ai-integration");
    expect(stack.selfApprovedAt).toBe("2026-11-26T00:00:00Z");
    const both = { nodes: [...mine.nodes, review(user("ari"), "APPROVED", "2026-11-27T00:00:00Z")] };
    expect(toPullRequest(pr({ ...devin, reviews: both }), cfg).bucket).toBe("ready");
  });

  it("shows drafts as drafts whatever their reviews say", () => {
    const reviews = { nodes: [review(user("ari"), "APPROVED", "x")] };
    expect(toPullRequest(pr({ isDraft: true, reviews }), cfg).bucket).toBe("draft");
  });

  it("flags a Devin PR for re-check when Devin pushed after a comment", () => {
    const reviews = { nodes: [review(user("ari"), "COMMENTED", "2026-11-26T00:00:00Z")] };
    const pushed = (committedDate: string) => ({ nodes: [{ commit: { committedDate, statusCheckRollup: null } }] });
    const after = toPullRequest(pr({ ...devin, reviews, commits: pushed("2026-11-27T00:00:00Z") }), cfg);
    expect(after).toMatchObject({ commentedButNotApproved: true, commentedReviewers: ["ari"], needsRecheck: true });
    expect(toPullRequest(pr({ ...devin, reviews, commits: pushed("2026-11-25T00:00:00Z") }), cfg).needsRecheck).toBe(false);
    expect(toPullRequest(pr({ reviews, commits: pushed("2026-11-27T00:00:00Z") }), cfg).needsRecheck).toBe(false);
  });
});

describe("checks", () => {
  it("counts passes and failures and leaves skipped checks out", () => {
    const nodes = [
      { __typename: "CheckRun" as const, name: "lint", status: "COMPLETED", conclusion: "SUCCESS" },
      { __typename: "CheckRun" as const, name: "preview", status: "COMPLETED", conclusion: "SKIPPED" },
      { __typename: "CheckRun" as const, name: "changeset", status: "COMPLETED", conclusion: "CANCELLED" },
      { __typename: "CheckRun" as const, name: "tests", status: "IN_PROGRESS", conclusion: null },
      { __typename: "StatusContext" as const, context: "deploy", state: "FAILURE" },
    ];
    const commits = { nodes: [{ commit: { committedDate: "x", statusCheckRollup: { contexts: { nodes } } } }] };
    expect(toPullRequest(pr({ commits }), cfg).checks).toEqual({ ok: 1, fail: 2, pending: 1, failNames: ["changeset", "deploy"] });
  });
});

describe("board", () => {
  it("drops untracked repos and duplicates, and orders repos as listed", () => {
    const lightUi = pr({ number: 5, url: "u5", repository: { nameWithOwner: "acme/api", name: "api" } });
    const other = pr({ number: 9, url: "u9", repository: { nameWithOwner: "acme/other", name: "other" } });
    const board = buildBoard([lightUi, pr({ number: 7, url: "u7" }), pr({ number: 7, url: "u7" }), other], cfg, new Date("2026-11-26T08:59:14Z"));
    expect(board.needsReview.map((p) => [p.repoShort, p.number])).toEqual([["web", 7], ["api", 5]]);
    expect(board.generatedAt).toBe("2026-11-26T03:59:14-05:00");
    expect(board.generatedAtLabel).toBe("Thu 26 Nov 2026, 3:59 AM America/New_York");
  });
});

describe("webhook signature", () => {
  it("accepts GitHub's HMAC and rejects anything else", async () => {
    // Example from GitHub's docs on validating webhook deliveries.
    const header = "sha256=757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17";
    expect(await verifySignature("It's a Secret to Everybody", "Hello, World!", header)).toBe(true);
    expect(await verifySignature("wrong", "Hello, World!", header)).toBe(false);
    expect(await verifySignature("It's a Secret to Everybody", "Hello, World!", null)).toBe(false);
  });
});

describe("webhook events", () => {
  const board = buildBoard([pr({ number: 7, url: "u7", headRefOid: "sha7" })], cfg);
  const repository = { full_name: "acme/web-app" };
  const mine = { number: 8, user: { login: "octocat" }, assignees: [] };
  const colleague = { number: 9, user: { login: "ari" }, assignees: [] };

  it("rebuilds for your PRs, Devin PRs assigned to you, and PRs already on the board", () => {
    expect(affectsBoard("pull_request", { repository, pull_request: mine }, board, cfg)).toBe(true);
    const devinPr = { number: 10, user: { login: "devin-ai-integration[bot]" }, assignees: [{ login: "octocat" }] };
    expect(affectsBoard("pull_request", { repository, pull_request: devinPr }, board, cfg)).toBe(true);
    expect(affectsBoard("pull_request_review", { repository, pull_request: { number: 7 } }, board, cfg)).toBe(true);
  });

  it("ignores colleagues' PRs, unassigned Devin PRs, other repos and other events", () => {
    expect(affectsBoard("pull_request", { repository, pull_request: colleague }, board, cfg)).toBe(false);
    const devinPr = { number: 10, user: { login: "devin-ai-integration[bot]" }, assignees: [] };
    expect(affectsBoard("pull_request", { repository, pull_request: devinPr }, board, cfg)).toBe(false);
    expect(affectsBoard("pull_request", { repository: { full_name: "acme/other" }, pull_request: mine }, board, cfg)).toBe(false);
    expect(affectsBoard("check_run", { repository }, board, cfg)).toBe(false);
  });

  it("matches check suites and statuses to board PRs by head commit or PR number", () => {
    expect(affectsBoard("check_suite", { repository, check_suite: { head_sha: "sha7" } }, board, cfg)).toBe(true);
    expect(affectsBoard("check_suite", { repository, check_suite: { head_sha: "x", pull_requests: [{ number: 7 }] } }, board, cfg)).toBe(true);
    expect(affectsBoard("check_suite", { repository, check_suite: { head_sha: "x", pull_requests: [{ number: 9 }] } }, board, cfg)).toBe(false);
    expect(affectsBoard("status", { repository, sha: "sha7" }, board, cfg)).toBe(true);
    expect(affectsBoard("status", { repository, sha: "other" }, board, cfg)).toBe(false);
  });
});

describe("slack threads", () => {
  it("keeps the trigger from the body and the newest review ask from the comments", () => {
    const body = "[Slack request](https://acme.slack.com/archives/C0000000001/p1796131462769609)";
    const comments = { nodes: [{ body: "no link" }, { body: "Re-asked: <https://acme.slack.com/archives/C0000000002/p1795763728482559?thread_ts=1795763728.482559>" }] };
    const both = toPullRequest(pr({ body, comments }), cfg);
    expect(both.slackTriggerUrl).toBe("https://acme.slack.com/archives/C0000000001/p1796131462769609");
    expect(both.slackReviewUrl).toBe("https://acme.slack.com/archives/C0000000002/p1795763728482559?thread_ts=1795763728.482559");
    expect(toPullRequest(pr({ body }), cfg).slackReviewUrl).toBeNull();
    expect(toPullRequest(pr({ comments }), cfg).slackTriggerUrl).toBeNull();
  });
});

describe("review threads", () => {
  it("counts only unresolved threads", () => {
    const reviewThreads = { nodes: [{ isResolved: false }, { isResolved: true }, { isResolved: false }] };
    expect(toPullRequest(pr({ reviewThreads }), cfg).unresolvedThreads).toBe(2);
    expect(toPullRequest(pr(), cfg).unresolvedThreads).toBe(0);
  });
});

describe("hidden PRs", () => {
  it("marks hidden PRs and leaves them out of the counts", () => {
    const board = buildBoard([pr({ number: 7, url: "u7" }), pr({ number: 8, url: "u8" })], cfg);
    const hidden = withHidden(board, new Set(["acme/web-app#7"]));
    expect(hidden.needsReview.map((p) => [p.number, p.hidden])).toEqual([[7, true], [8, false]]);
    expect(hidden.counts.needsReview).toBe(1);
    expect(withHidden(hidden, new Set()).counts.needsReview).toBe(2);
  });
});

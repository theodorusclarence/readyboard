// Sorts open PRs into the board the menubar app and the web page read.
// The JSON shape matches what the old Work Tracker wrote, so `Board.swift` decodes it unchanged.

export type Bucket = "ready" | "stack_ready" | "needs_your_precheck" | "needs_review" | "draft";

export interface Config {
  /** The board owner's GitHub login. */
  me: string;
  /** Repos tracked, as owner/name. */
  repos: string[];
  /** User accounts that are really bots, so their comments are ignored like other bots'. */
  botLogins: string[];
  devinLogin: string;
  /** Display names for repos, keyed by repo name. */
  repoShortNames: Record<string, string>;
  timeZone: string;
}

export interface GqlActor {
  login: string;
  __typename: string;
}

export interface GqlPullRequest {
  number: number;
  title: string;
  url: string;
  body: string;
  isDraft: boolean;
  headRefOid: string;
  reviewDecision: string | null;
  mergeable: string;
  mergeStateStatus: string;
  additions: number;
  deletions: number;
  changedFiles: number;
  repository: { nameWithOwner: string; name: string };
  author: GqlActor | null;
  labels: { nodes: { name: string }[] };
  comments?: { nodes: { body: string }[] };
  reviewThreads?: { nodes: { isResolved: boolean }[] };
  reviews: { nodes: { author: GqlActor | null; state: string; submittedAt: string | null }[] };
  commits: {
    nodes: {
      commit: {
        committedDate: string;
        statusCheckRollup: {
          contexts: {
            nodes: (
              | { __typename: "CheckRun"; name: string; status: string; conclusion: string | null }
              | { __typename: "StatusContext"; context: string; state: string }
            )[];
          };
        } | null;
      };
    }[];
  };
}

export interface PullRequest {
  number: number;
  title: string;
  url: string;
  repo: string;
  repoShort: string;
  author: string;
  isDevin: boolean;
  isDraft: boolean;
  /** Head commit, so check and status events can be matched to the PR. */
  headSha: string;
  reviewDecision: string | null;
  mergeable: string;
  mergeStateStatus: string;
  labels: string[];
  selfApproved: boolean;
  thirdPartyApprovers: string[];
  additions: number;
  deletions: number;
  changedFiles: number;
  checks: { ok: number; fail: number; pending: number; failNames: string[] };
  devinSessionUrl: string | null;
  /** The Slack thread that started the work: the first Slack link in the PR body. */
  slackTriggerUrl: string | null;
  /** The Slack thread where review was asked for: the newest Slack link in the PR comments. */
  slackReviewUrl: string | null;
  /** Review threads (inline comment conversations) not yet resolved. */
  unresolvedThreads: number;
  /** Hidden by the board owner: left out of counts and shown under a collapsed "Hidden" list. */
  hidden: boolean;
  githubUrl: string;
  commentedButNotApproved: boolean;
  reviewerCommentedButNotApproved: boolean;
  commentedReviewers: string[];
  lastCommentAt: string | null;
  lastPushAt: string | null;
  selfApprovedAt: string | null;
  needsRecheck: boolean;
  bucket: Bucket;
}

export interface Board {
  generatedAt: string;
  generatedAtLabel: string;
  rules: Record<string, boolean | string>;
  counts: {
    ready: number;
    stackReady: number;
    needsYourPrecheck: number;
    needsReview: number;
    draft: number;
    needsRecheck: number;
  };
  ready: PullRequest[];
  stackReady: PullRequest[];
  needsYourPrecheck: PullRequest[];
  needsReview: PullRequest[];
  draft: PullRequest[];
}

const OK = new Set(["SUCCESS"]);
/** Checks that did not run are left out of the counts, as the old board did. */
const IGNORED = new Set(["SKIPPED", "NEUTRAL"]);
const FAIL = new Set(["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"]);
/** Review states that set a reviewer's verdict. COMMENTED leaves an earlier verdict standing. */
const VERDICTS = new Set(["APPROVED", "CHANGES_REQUESTED", "DISMISSED"]);
function isBot(actor: GqlActor, config: Config): boolean {
  return actor.__typename === "Bot" || actor.login.endsWith("[bot]") || config.botLogins.includes(actor.login);
}

function checks(pr: GqlPullRequest): PullRequest["checks"] {
  const result = { ok: 0, fail: 0, pending: 0, failNames: [] as string[] };
  const contexts = pr.commits.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? [];
  for (const c of contexts) {
    const name = c.__typename === "CheckRun" ? c.name : c.context;
    const outcome = c.__typename === "CheckRun" ? (c.status === "COMPLETED" ? c.conclusion ?? "" : "PENDING") : c.state;
    if (IGNORED.has(outcome)) continue;
    if (OK.has(outcome)) result.ok++;
    else if (FAIL.has(outcome)) {
      result.fail++;
      result.failNames.push(name);
    } else result.pending++;
  }
  return result;
}

function later(a: string | null, b: string | null): string | null {
  if (!a) return b;
  if (!b) return a;
  return Date.parse(a) >= Date.parse(b) ? a : b;
}

export function toPullRequest(pr: GqlPullRequest, config: Config): PullRequest {
  const authorLogin = pr.author?.login ?? "ghost";
  const isDevin = authorLogin === config.devinLogin;
  const author = pr.author?.__typename === "Bot" ? `app/${authorLogin}` : authorLogin;

  // Per reviewer: their standing verdict, and their latest review. Bot approvals count,
  // but bot comments don't, so review bots don't flag a PR as commented on.
  const verdict = new Map<string, { state: string; at: string | null }>();
  const latest = new Map<string, { state: string; at: string | null }>();
  for (const review of pr.reviews.nodes) {
    if (!review.author || review.state === "PENDING") continue;
    if (review.author.login === authorLogin) continue;
    const login = review.author.login;
    if (!isBot(review.author, config)) latest.set(login, { state: review.state, at: review.submittedAt });
    if (VERDICTS.has(review.state)) verdict.set(login, { state: review.state, at: review.submittedAt });
  }

  const approved = (login: string) => verdict.get(login)?.state === "APPROVED";
  const thirdPartyApprovers = [...verdict.keys()].filter((login) => login !== config.me && approved(login)).sort();
  const selfApproved = approved(config.me);
  const selfApprovedAt = selfApproved ? verdict.get(config.me)!.at : null;

  const commentedReviewers = [...latest.entries()]
    .filter(([login, review]) => !approved(login) && (review.state === "COMMENTED" || review.state === "CHANGES_REQUESTED"))
    .map(([login]) => login)
    .sort();
  const lastCommentAt = commentedReviewers.reduce<string | null>((acc, login) => later(acc, latest.get(login)!.at), null);
  const lastPushAt = pr.commits.nodes[0]?.commit.committedDate ?? null;
  const commentedButNotApproved = commentedReviewers.length > 0;
  const needsRecheck =
    isDevin && commentedButNotApproved && !!lastPushAt && !!lastCommentAt && Date.parse(lastPushAt) > Date.parse(lastCommentAt);

  let bucket: Bucket;
  if (pr.isDraft) bucket = "draft";
  else if (thirdPartyApprovers.length > 0) bucket = "ready";
  else if (!isDevin) bucket = "needs_review";
  else bucket = selfApproved ? "stack_ready" : "needs_your_precheck";

  const devinSession = pr.body?.match(/https:\/\/app\.devin\.ai\/sessions\/[0-9a-f]+/);
  const slackLinks = (text: string) =>
    text.match(/https:\/\/[a-z0-9-]+\.slack\.com\/archives\/[A-Z0-9]+\/p\d+(?:\?[^\s)>\]"'`]*)?/g) ?? [];
  const slackTrigger = slackLinks(pr.body ?? "")[0] ?? null;
  const slackReview = (pr.comments?.nodes ?? []).flatMap((c) => slackLinks(c.body)).at(-1) ?? null;

  return {
    number: pr.number,
    title: pr.title,
    url: pr.url,
    repo: pr.repository.nameWithOwner,
    repoShort: config.repoShortNames[pr.repository.name] ?? pr.repository.name,
    author,
    isDevin,
    isDraft: pr.isDraft,
    headSha: pr.headRefOid,
    reviewDecision: pr.reviewDecision,
    mergeable: pr.mergeable,
    mergeStateStatus: pr.mergeStateStatus,
    labels: pr.labels.nodes.map((l) => l.name),
    selfApproved,
    thirdPartyApprovers,
    additions: pr.additions,
    deletions: pr.deletions,
    changedFiles: pr.changedFiles,
    checks: checks(pr),
    devinSessionUrl: devinSession ? devinSession[0] : null,
    slackTriggerUrl: slackTrigger,
    slackReviewUrl: slackReview,
    unresolvedThreads: (pr.reviewThreads?.nodes ?? []).filter((t) => !t.isResolved).length,
    hidden: false,
    githubUrl: pr.url,
    commentedButNotApproved,
    reviewerCommentedButNotApproved: commentedReviewers.some((login) => login !== config.me),
    commentedReviewers,
    lastCommentAt,
    lastPushAt,
    selfApprovedAt,
    needsRecheck,
    bucket,
  };
}

function label(date: Date, timeZone: string): string {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat("en-GB", {
      timeZone,
      weekday: "short",
      day: "numeric",
      month: "short",
      year: "numeric",
      hour: "numeric",
      minute: "2-digit",
      hour12: true,
    })
      .formatToParts(date)
      .map((p) => [p.type, p.value]),
  );
  return `${parts.weekday} ${parts.day} ${parts.month} ${parts.year}, ${parts.hour}:${parts.minute} ${parts.dayPeriod.toUpperCase()} ${timeZone}`;
}

/** ISO 8601 with the zone's offset, like 2026-11-26T15:59:14+07:00. */
function isoInZone(date: Date, timeZone: string): string {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat("en-CA", {
      timeZone,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hourCycle: "h23",
      timeZoneName: "longOffset",
    })
      .formatToParts(date)
      .map((p) => [p.type, p.value]),
  );
  const offset = parts.timeZoneName === "GMT" ? "+00:00" : parts.timeZoneName.replace("GMT", "");
  return `${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:${parts.second}${offset}`;
}

export function buildBoard(prs: GqlPullRequest[], config: Config, now = new Date()): Board {
  const order = (pr: PullRequest) => {
    const i = config.repos.indexOf(pr.repo);
    return i === -1 ? config.repos.length : i;
  };
  const seen = new Set<string>();
  const all = prs
    .filter((pr) => config.repos.includes(pr.repository.nameWithOwner))
    .filter((pr) => {
      const key = pr.url;
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    })
    .map((pr) => toPullRequest(pr, config))
    .sort((a, b) => order(a) - order(b) || a.number - b.number);
  const of = (bucket: Bucket) => all.filter((pr) => pr.bucket === bucket);

  const board: Board = {
    generatedAt: isoInZone(now, config.timeZone),
    generatedAtLabel: label(now, config.timeZone),
    rules: {
      devinNeedsThirdParty: true,
      ignoreWipLabels: true,
      devinSelfApproveMeansStackReady: true,
      recheck: "commentedButNotApproved && lastPushAt > lastCommentAt",
    },
    counts: { ready: 0, stackReady: 0, needsYourPrecheck: 0, needsReview: 0, draft: 0, needsRecheck: 0 },
    ready: of("ready"),
    stackReady: of("stack_ready"),
    needsYourPrecheck: of("needs_your_precheck"),
    needsReview: of("needs_review"),
    draft: of("draft"),
  };
  return withHidden(board, new Set());
}

export const prKey = (pr: { repo: string; number: number }) => `${pr.repo}#${pr.number}`;

export function allPullRequests(board: Board): PullRequest[] {
  return [...board.ready, ...board.stackReady, ...board.needsYourPrecheck, ...board.needsReview, ...board.draft];
}

/** Marks the PRs in `hidden` (keys from `prKey`) and counts only the rest. */
export function withHidden(board: Board, hidden: Set<string>): Board {
  const mark = (prs: PullRequest[]) => prs.map((pr) => ({ ...pr, hidden: hidden.has(prKey(pr)) }));
  const next: Board = {
    ...board,
    ready: mark(board.ready),
    stackReady: mark(board.stackReady),
    needsYourPrecheck: mark(board.needsYourPrecheck),
    needsReview: mark(board.needsReview),
    draft: mark(board.draft),
  };
  const shown = (prs: PullRequest[]) => prs.filter((pr) => !pr.hidden);
  next.counts = {
    ready: shown(next.ready).length,
    stackReady: shown(next.stackReady).length,
    needsYourPrecheck: shown(next.needsYourPrecheck).length,
    needsReview: shown(next.needsReview).length,
    draft: shown(next.draft).length,
    needsRecheck: shown(allPullRequests(next)).filter((pr) => pr.needsRecheck).length,
  };
  return next;
}

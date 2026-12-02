import type { Board, Config } from "./board";

/** Events that can move one of the owner's PRs between buckets or change its row. */
export const EVENTS = new Set(["pull_request", "pull_request_review", "check_suite", "status"]);

interface Payload {
  repository?: { full_name?: string };
  pull_request?: { number: number; user?: { login?: string }; assignees?: { login: string }[] };
  check_suite?: { head_sha?: string; pull_requests?: { number: number }[] };
  sha?: string;
}

function onBoard(board: Board | null): PullRequestIndex {
  const prs = board ? [...board.ready, ...board.stackReady, ...board.needsYourPrecheck, ...board.needsReview, ...board.draft] : [];
  return { keys: new Set(prs.map((pr) => `${pr.repo}#${pr.number}`)), shas: new Set(prs.map((pr) => pr.headSha).filter(Boolean)) };
}

interface PullRequestIndex {
  keys: Set<string>;
  shas: Set<string>;
}

/**
 * Whether an event can change the board. A repo webhook also delivers every colleague's PR and
 * every CI run, which must not each cost a rebuild.
 */
export function affectsBoard(event: string, payload: Payload, board: Board | null, config: Config): boolean {
  const repo = payload.repository?.full_name ?? "";
  if (!EVENTS.has(event) || !config.repos.includes(repo)) return false;
  const index = onBoard(board);

  if (event === "pull_request" || event === "pull_request_review") {
    const pr = payload.pull_request;
    if (!pr) return false;
    // A PR already on the board, so closing or merging it takes it off.
    if (index.keys.has(`${repo}#${pr.number}`)) return true;
    const author = pr.user?.login ?? "";
    if (author === config.me) return true;
    const isDevin = author === config.devinLogin || author === `${config.devinLogin}[bot]`;
    return isDevin && (pr.assignees ?? []).some((a) => a.login === config.me);
  }

  if (event === "check_suite") {
    const suite = payload.check_suite;
    if (suite?.head_sha && index.shas.has(suite.head_sha)) return true;
    return (suite?.pull_requests ?? []).some((pr) => index.keys.has(`${repo}#${pr.number}`));
  }

  // status
  return !!payload.sha && index.shas.has(payload.sha);
}

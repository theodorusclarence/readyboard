import type { Config, GqlPullRequest } from "./board";

const PR_FIELDS = `
  ... on PullRequest {
    number title url body isDraft headRefOid reviewDecision mergeable mergeStateStatus
    additions deletions changedFiles
    repository { nameWithOwner name }
    author { login __typename }
    labels(first: 30) { nodes { name } }
    comments(last: 50) { nodes { body } }
    reviewThreads(first: 100) { nodes { isResolved } }
    reviews(last: 100) { nodes { author { login __typename } state submittedAt } }
    commits(last: 1) {
      nodes {
        commit {
          committedDate
          statusCheckRollup {
            contexts(first: 100) {
              nodes {
                __typename
                ... on CheckRun { name status conclusion }
                ... on StatusContext { context state }
              }
            }
          }
        }
      }
    }
  }`;

const QUERY = `query($own: String!, $devin: String!) {
  own: search(type: ISSUE, query: $own, first: 100) { nodes { ${PR_FIELDS} } }
  devin: search(type: ISSUE, query: $devin, first: 100) { nodes { ${PR_FIELDS} } }
  rateLimit { remaining }
}`;

async function graphql<T>(token: string, query: string, variables: Record<string, unknown>): Promise<T> {
  const response = await fetch("https://api.github.com/graphql", {
    method: "POST",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json", "user-agent": "readyboard" },
    body: JSON.stringify({ query, variables }),
  });
  if (!response.ok) throw new Error(`GitHub ${response.status}: ${await response.text()}`);
  const json = (await response.json()) as { data?: T; errors?: unknown };
  if (json.errors || !json.data) throw new Error(`GitHub GraphQL: ${JSON.stringify(json.errors)}`);
  return json.data;
}

const THREADS = `query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) { nodes { id isResolved } pageInfo { hasNextPage endCursor } }
    }
  }
}`;

/** Resolves every unresolved review thread on a PR, as the token's user. Returns how many it resolved. */
export async function resolveReviewThreads(token: string, repo: string, number: number): Promise<number> {
  const [owner, name] = repo.split("/");
  const open: string[] = [];
  let after: string | null = null;
  do {
    type Page = { nodes: { id: string; isResolved: boolean }[]; pageInfo: { hasNextPage: boolean; endCursor: string | null } };
    const data: { repository: { pullRequest: { reviewThreads: Page } | null } } = await graphql(token, THREADS, { owner, name, number, after });
    const page = data.repository.pullRequest?.reviewThreads;
    if (!page) throw new Error(`${repo}#${number} not found`);
    open.push(...page.nodes.filter((t) => !t.isResolved).map((t) => t.id));
    after = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : null;
  } while (after);

  // One request per 50 threads, each thread an aliased mutation.
  for (let i = 0; i < open.length; i += 50) {
    const batch = open.slice(i, i + 50);
    const fields = batch.map((_, j) => `t${j}: resolveReviewThread(input: { threadId: $t${j} }) { thread { isResolved } }`).join("\n");
    const params = batch.map((_, j) => `$t${j}: ID!`).join(", ");
    await graphql(token, `mutation(${params}) {\n${fields}\n}`, Object.fromEntries(batch.map((id, j) => [`t${j}`, id])));
  }
  return open.length;
}

/** Open PRs the owner wrote, plus open Devin PRs assigned to them, in the tracked repos. */
export async function fetchPullRequests(token: string, config: Config): Promise<GqlPullRequest[]> {
  const repos = config.repos.map((r) => `repo:${r}`).join(" ");
  const variables = {
    own: `is:pr is:open author:${config.me} ${repos}`,
    devin: `is:pr is:open author:app/${config.devinLogin} assignee:${config.me} ${repos}`,
  };
  const response = await fetch("https://api.github.com/graphql", {
    method: "POST",
    headers: {
      authorization: `Bearer ${token}`,
      "content-type": "application/json",
      "user-agent": "readyboard",
    },
    body: JSON.stringify({ query: QUERY, variables }),
  });
  if (!response.ok) throw new Error(`GitHub ${response.status}: ${await response.text()}`);
  const json = (await response.json()) as {
    data?: { own: { nodes: GqlPullRequest[] }; devin: { nodes: GqlPullRequest[] } };
    errors?: unknown;
  };
  if (json.errors || !json.data) throw new Error(`GitHub GraphQL: ${JSON.stringify(json.errors)}`);
  return [...json.data.own.nodes, ...json.data.devin.nodes].filter((n) => n && "number" in n);
}

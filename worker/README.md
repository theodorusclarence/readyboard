# readyboard Worker

Builds the ready-to-merge board from GitHub and serves it to the menubar app and the browser. It doesn't use AI: the every-minute cron or a webhook triggers a rebuild, and fixed rules in `src/board.ts` sort the PRs.

```
GitHub webhook ──► POST /webhook (HMAC checked) ──► BoardKeeper alarm in 8 s ──► GraphQL ──► board
cron * * * * ───────────────────────────────────────►┘                                            │
menubar app / browser ◄── GET /board.json, GET / (key required) ◄─────────────────────────────┘
```

One Durable Object, `BoardKeeper`, holds the board. Every rebuild runs on its alarm, so a burst of check events becomes one rebuild and two rebuilds never overlap.

## Which PRs, which bucket

Who the board is for and which repos it watches are in `rules.json` (see `rules.example.json` and the root README).

- Open PRs by `me`, plus open Devin PRs assigned to `me`, in `repos`.
- Draft → Drafts. Any third-party approval → Ready. Otherwise your PR → Needs review; a Devin PR → Stack-ready if you approved it, else Needs your pre-check.
- Bot approvals count toward Ready. Comments from bots and `botLogins` don't count as review comments. A reviewer's approval stands through later comments and is dropped by a later "changes requested".
- Skipped and neutral checks aren't counted.

## Setup

```sh
npm install
cp rules.example.json rules.json        # then fill in your login and repos
npx wrangler login
npx wrangler secret put GITHUB_TOKEN    # fine-grained, read-only, resource owner = the repos' org, only the repos in rules.json: Pull requests, Checks, Commit statuses, Metadata
npx wrangler secret put WEBHOOK_SECRET  # any long random string; the same one goes on the GitHub webhook
npx wrangler secret put BOARD_TOKEN     # any long random string; the menubar app and browser use it
npx wrangler deploy
curl -X POST -H "Authorization: Bearer $BOARD_TOKEN" https://readyboard.<subdomain>.workers.dev/refresh
```

GitHub webhook, on each repo in `repos` (needs repo admin) or on the org:

- Payload URL: `https://readyboard.<subdomain>.workers.dev/webhook`
- Content type: `application/json`, Secret: `WEBHOOK_SECRET`
- Events: Pull requests, Pull request reviews, Check suites, Statuses

The webhook delivers every PR and CI run in the repo. The Worker ignores events that are not about a PR on the board, a PR you wrote, or a Devin PR assigned to you, so other people's activity costs no GitHub API calls.

Without a webhook, the cron keeps the board at most about a minute old. A webhook makes it near-instant but needs repo admin.

Menubar app:

```sh
defaults write com.theodorusclarence.readyboard boardURL https://readyboard.<subdomain>.workers.dev/board.json
defaults write com.theodorusclarence.readyboard boardToken <BOARD_TOKEN>
```

Browser: open `https://readyboard.<subdomain>.workers.dev/?key=<BOARD_TOKEN>` once; it keeps a cookie for a year.

## Develop

```sh
npm test
npm run typecheck
GITHUB_TOKEN=$(gh auth token) npm run local   # print the board from live GitHub
npx wrangler dev                              # with GITHUB_TOKEN, WEBHOOK_SECRET, BOARD_TOKEN in .dev.vars
```

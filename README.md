# Ready Board

A macOS menu bar app that shows which of your open pull requests can be merged, which still need a reviewer, and which are drafts.

<p align="center"><img src="docs/popover.png" width="600" alt="The Ready Board popover on the Ready tab, listing three approved pull requests"></p>

A Cloudflare Worker rebuilds the board when GitHub sends a pull request, review or check event, and once a minute in case a delivery goes missing. The menu bar app and a web page both read that board. Fixed rules sort the PRs; there is no AI in the loop.

```
GitHub webhook ──► Worker ──► board.json ──► menu bar app
cron, every minute ──┘             └──────► web page
```

## The tabs

| Tab | What's in it |
| --- | --- |
| Ready | PRs that someone other than you approved. Review bots count. Failing checks don't move a PR out; the row shows them in red. |
| Share | Your PRs that are out of draft and waiting on review, plus Devin PRs you approved that still need a second reviewer. Copy puts the list on your clipboard as Markdown links. |
| Pre-check | Devin PRs assigned to you that you haven't approved yet, and Devin PRs that got review comments and new commits since, so you look again before asking for a re-review. |
| Drafts | Draft PRs, yours or Devin's. |

Each row shows the repo, who approved it (or, before that, whether it's yours or Devin's), any failing checks, and how many review threads are still open. Click a row to open it on GitHub. The ⋯ button (or a right-click) has the rest:

<p align="center"><img src="docs/popover-menu.png" width="600" alt="A row's menu with Open in GitHub, Open Slack Request, Resolve 2 Threads, Ask for Review in Slack and Hide"></p>

- Open the PR, its Devin session, the Slack message that asked for it, or its Slack review thread. Slack links open in the Slack app.
- Resolve every open review thread on the PR.
- Ask for Review in Slack adds the `ask-slack-review` label with your `gh` login. Ready Board only sets the label; whatever posts review requests in your Slack has to pick it up.
- Hide a PR. Hidden PRs leave the counts and sit in a collapsed list at the bottom of the tab until they close.

## Rules

Everything specific to one person lives in `worker/rules.json`. Copy `worker/rules.example.json` to start:

```json
{
  "me": "octocat",
  "repos": ["acme/web-app", "acme/api"],
  "botLogins": ["acme-bot"],
  "devinLogin": "devin-ai-integration",
  "repoShortNames": { "web-app": "web" },
  "timeZone": "America/New_York"
}
```

- `me` is your GitHub login. The board tracks your open PRs, and Devin PRs assigned to you.
- `repos` are the repos to watch. The board lists them in this order.
- `botLogins` are user accounts that are really bots. Their approvals count toward Ready; their comments don't count as review comments.
- `devinLogin` is the GitHub App that Devin opens PRs as.
- `repoShortNames` shortens repo names on the rows.
- `timeZone` is used for the "Updated" time.

The sorting itself is in `worker/src/board.ts`, and `worker/test/board.test.ts` covers it with the example rules.

## Setup

1. Deploy the Worker and add the GitHub webhook. The steps and secrets are in [`worker/README.md`](worker/README.md).
2. Build the app with `menubar/build.sh`, which writes `menubar/build/ReadyBoard.app`.
3. Point the app at the Worker:

   ```sh
   defaults write com.theodorusclarence.readyboard boardURL https://readyboard.<subdomain>.workers.dev/board.json
   defaults write com.theodorusclarence.readyboard boardToken <BOARD_TOKEN>
   ```

The same board is at `https://readyboard.<subdomain>.workers.dev/?key=<BOARD_TOKEN>` in a browser.

Using an AI coding agent to set this up or change it? Point it at [`AGENTS.md`](AGENTS.md).

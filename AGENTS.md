# Ready Board for agents

Ready Board has two parts. `worker/` is a Cloudflare Worker that builds the board and is its only writer. `menubar/` is a macOS app (SwiftUI in an AppKit shell) that reads it. `CONTEXT.md` defines the domain words (Ready, Needs review, Draft, third-party approver); use them as written. `README.md` covers what each tab shows, and `worker/README.md` covers deploy, secrets and the webhook.

## Setting it up for someone

Work through these in order. Each step ends on its check.

1. **Rules.** In `worker/`, run `cp rules.example.json rules.json` and fill it in with the person's GitHub login and repos. The fields are documented in `worker/src/config.ts` (`Rules`). Done when `npm test` and `npm run typecheck` pass in `worker/`.
2. **Worker.** Follow Setup in `worker/README.md`: three secrets, `npx wrangler deploy`, then a POST to `/refresh`. Done when `curl -H "Authorization: Bearer $BOARD_TOKEN" https://<worker>/board.json` returns JSON with their PRs in it.
3. **App.** Run `menubar/build.sh`, then the two `defaults write` lines from `README.md`, then open `menubar/build/ReadyBoard.app`. Done when the snapshot (see Checking UI changes below) shows their PRs.

Without a Worker the app reads a local file, `~/Library/Application Support/ReadyBoard/board.json`. `worker/scripts/local.ts` can write that file. In that mode Refresh, Hide and Resolve are unavailable (`BoardStore.canRebuild`).

## Customizing

- **Who and which repos:** `worker/rules.json` only. Repo order in `repos` is the order on the board, in both the app and the web page.
- **Bucket rules** (what counts as Ready, how Devin PRs move, re-check): `toPullRequest` in `worker/src/board.ts`. Change the matching test in `worker/test/board.test.ts` along with it.
- **Tabs:** the Worker writes buckets (`ready`, `stackReady`, `needsYourPrecheck`, `needsReview`, `draft`). The app composes its tabs from them in `Board.swift` (`shareStackReady`, `recheck`, `precheck`). The web page groups them on its own in `worker/src/render.ts`. A tab change usually touches the app only.
- **The board JSON is a contract** between `worker/src/board.ts` (`Board`, `PullRequest`) and `menubar/Sources/ReadyBoard/Board.swift`. A new field is optional on the Swift side, so boards written before it still decode. A renamed field changes both files in the same commit.
- **Devin** is matched by `devinLogin`, and its session link comes from the PR body. A setup without Devin can leave it as is; those buckets simply stay empty.
- **Ask for Review in Slack** only adds the `ask-slack-review` label, using the person's `gh` login (`SlackReviewRequests.swift`). Posting to Slack is the job of whatever watches that label.
- **A fork** sets its own bundle id in `menubar/build.sh`, along with the `defaults write` domain in `README.md`, `worker/README.md` and the doc comments that mention it.

## Checking UI changes

`open "readyboard://snapshot?tab=ready"` (or `share`, `precheck`, `draft`) opens the popover on that tab and writes `~/Library/Caches/ReadyBoard/snapshot.png` about 2 seconds later, with no Screen Recording permission needed. Read that image after any change to `BoardView.swift`. Only one copy of the app can run at a time, so quit the installed one before launching a fresh build, and reopen it afterwards. Hover states and scrolling never show up in a snapshot, so say they were not checked.

The app supports macOS 14. Anything that needs a newer API goes behind `if #available`; see `EdgeFade` in `BoardView.swift`.

## Repo conventions

- **Public repo:** test fixtures, screenshots and examples use made-up data (octocat, `acme/*`). Real PR titles, Slack links and anyone's `rules.json` stay out of git.
- **Commits and PR titles:** Conventional Commits, scoped by part: `fix(menubar): …`, `feat(worker): …`.
- **Before a commit:** `npm test` and `npm run typecheck` in `worker/`, and `swift test` in `menubar/`.

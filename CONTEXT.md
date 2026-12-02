# Ready Board

The ready-to-merge board that Work Tracker produces for the owner's open PRs, and the tools that display it.

## Language

**Work Tracker**:
The `readyboard` Cloudflare Worker in `worker/`. It rebuilds the board when GitHub sends a PR, review or check event, and every minute. It is the only writer of the board. It replaced an AI agent running `refresh.py`.
_Avoid_: tracker, bot (unqualified)

**Board**:
One snapshot of the owner's open PRs, sorted into Ready, Needs review, and Draft.
_Avoid_: dashboard, report

**Ready**:
A PR whose review is done: approved by at least one third-party approver. It says nothing about CI checks or whether GitHub will allow the merge.
_Avoid_: mergeable, green

**Needs review**:
A non-draft PR that is not yet Ready.
_Avoid_: pending, open

**Draft**:
A PR marked as a draft on GitHub, whatever its review state.

**Devin PR**:
A PR authored by the Devin integration, which may link to the Devin session that produced it.

**Slack review request**:
The `ask-slack-review` label on a PR in Needs review. It asks for review in Slack.
_Avoid_: ping, nudge

**Third-party approver**:
Anyone other than the owner or the PR's author whose standing review is an approval, review bots such as `pr-reviewer` included. Bot comments are ignored. Every PR needs one to be Ready.
_Avoid_: reviewer (when approval is meant)

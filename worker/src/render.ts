import type { Board, PullRequest } from "./board";

const escape = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

const link = (href: string, text: string) =>
  `<a href="${escape(href)}" target="_blank" rel="noopener">${escape(text)}</a>`;

function badge(pr: PullRequest): string {
  if (!pr.isDevin) return "yours";
  if (pr.needsRecheck) return "Devin · re-check";
  return pr.selfApproved ? "Devin · you ✓" : "Devin · needs you";
}

function row(pr: PullRequest): string {
  const fails = pr.checks.failNames.length ? `<div class="muted">${escape(pr.checks.failNames.join(", "))}</div>` : "";
  const pending = pr.checks.pending ? ` / ${pr.checks.pending}…` : "";
  const links = [
    link(pr.githubUrl, "GitHub"),
    pr.devinSessionUrl ? link(pr.devinSessionUrl, "Devin") : "",
    pr.slackTriggerUrl ? link(pr.slackTriggerUrl, "Slack request") : "",
    pr.slackReviewUrl ? link(pr.slackReviewUrl, "Slack review") : "",
  ]
    .filter(Boolean)
    .join(" · ");
  const resolve = pr.unresolvedThreads
    ? `<form method="post" action="/resolve" class="resolve" data-busy="Resolving…">
  <input type="hidden" name="repo" value="${escape(pr.repo)}" /><input type="hidden" name="number" value="${pr.number}" />
  <button type="submit" title="Resolve every open review thread on this PR">Resolve ${pr.unresolvedThreads}</button>
</form>`
    : "";
  const hideForm = `<form method="post" action="/hide" class="inline">
  <input type="hidden" name="repo" value="${escape(pr.repo)}" /><input type="hidden" name="number" value="${pr.number}" />
  <input type="hidden" name="hidden" value="${pr.hidden ? "false" : "true"}" />
  <button type="submit">${pr.hidden ? "Unhide" : "Hide"}</button>
</form>`;
  return `<tr>
  <td class="num">${link(pr.githubUrl, `#${pr.number}`)}<div class="muted">${escape(pr.repoShort)} · ${badge(pr)}</div></td>
  <td class="title">${escape(pr.title)}<div class="muted">+${pr.additions}/−${pr.deletions}, ${pr.changedFiles} files</div></td>
  <td>${pr.thirdPartyApprovers.length ? escape(pr.thirdPartyApprovers.join(", ")) : "—"}</td>
  <td>${escape(pr.mergeStateStatus)}<div class="muted">${pr.checks.ok}✓ / ${pr.checks.fail}✗${pending}</div>${fails}</td>
  <td class="links">${links}${resolve}${hideForm}</td>
</tr>`;
}

function table(rows: string): string {
  return `<div class="scroll"><table>
<thead><tr><th>#</th><th>Title</th><th>Approvers</th><th>Checks</th><th>Links</th></tr></thead>
<tbody>${rows}</tbody>
</table></div>`;
}

function section(title: string, prs: PullRequest[], empty: string): string {
  const shown = prs.filter((pr) => !pr.hidden);
  const hidden = prs.filter((pr) => pr.hidden);
  const body = shown.length ? shown.map(row).join("\n") : `<tr><td colspan="5" class="empty">${empty}</td></tr>`;
  const hiddenList = hidden.length
    ? `<details class="hidden-list"><summary>Hidden (${hidden.length})</summary>${table(hidden.map(row).join("\n"))}</details>`
    : "";
  return `<div class="section-head"><h2>${title}</h2><span class="count">${shown.length}</span></div>
<section>${table(body)}${hiddenList}</section>`;
}

/** `nonce` must match the page's Content-Security-Policy, which allows no other script. */
export function renderPage(board: Board | null, nonce: string): string {
  const content = board
    ? `<div class="sub">Updated ${escape(board.generatedAtLabel)}</div>
<div class="chips">
  <span class="chip"><strong>${board.counts.ready}</strong> ready</span>
  <span class="chip"><strong>${board.counts.stackReady + board.counts.needsReview}</strong> share</span>
  <span class="chip"><strong>${board.counts.needsYourPrecheck}</strong> pre-check</span>
  <span class="chip"><strong>${board.counts.draft}</strong> drafts</span>
</div>
<div class="rules">Ready means someone other than you approved it, review bots included. Your PRs go to Share once they're out of draft, since you can't approve your own. Devin PRs need your pre-check first.</div>
${section("Ready", board.ready, "Nothing ready right now.")}
${section("Share · yours, waiting on review", board.needsReview, "None of your PRs are waiting on review.")}
${section("Share · Devin, you approved", board.stackReady, "No Devin PRs waiting on review after your approve.")}
${section("Pre-check · Devin, needs you", board.needsYourPrecheck, "No Devin PRs waiting on your pre-check.")}
${section("Drafts", board.draft, "No drafts.")}`
    : `<div class="sub">No board yet. It is built within a minute.</div>`;

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<meta http-equiv="refresh" content="60" />
<title>Ready to merge</title>
<style>
  :root {
    color-scheme: light dark;
    --bg: #f6f7f9; --panel: #ffffff; --text: #111827; --muted: #6b7280;
    --line: #e5e7eb; --accent: #059669; --link: #2563eb;
  }
  @media (prefers-color-scheme: dark) {
    :root { --bg: #0f1115; --panel: #171a21; --text: #e8eaed; --muted: #9aa3b2; --line: #2a3140; --accent: #6ee7b7; --link: #93c5fd; }
  }
  * { box-sizing: border-box; }
  body { margin: 0; font: 14px/1.45 ui-sans-serif, system-ui, -apple-system, Segoe UI, sans-serif; background: var(--bg); color: var(--text); -webkit-font-smoothing: antialiased; }
  main { max-width: 1100px; margin: 0 auto; padding: 28px 16px 64px; }
  header { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 6px; }
  h1 { font-size: 22px; margin: 0; letter-spacing: -0.02em; }
  header button {
    font: inherit; font-size: 13px; color: var(--text); background: var(--panel);
    border: 1px solid var(--line); border-radius: 8px; padding: 6px 12px; min-height: 32px; cursor: pointer;
    transition: transform 120ms ease-out;
  }
  header button:hover { border-color: var(--muted); }
  header button:active { transform: scale(0.97); }
  header button:disabled { color: var(--muted); cursor: default; transform: none; }
  .resolve, .inline { margin-top: 6px; }
  .inline button { font: inherit; font-size: 12px; color: var(--muted); background: none; border: 0; padding: 2px 0; min-height: 24px; cursor: pointer; }
  .inline button:hover { color: var(--text); text-decoration: underline; }
  .hidden-list { border-top: 1px solid var(--line); }
  .hidden-list summary { padding: 10px 14px; color: var(--muted); font-size: 12px; cursor: pointer; user-select: none; }
  .hidden-list summary:hover { color: var(--text); }
  .hidden-list[open] summary { border-bottom: 1px solid var(--line); }
  .hidden-list tr { opacity: 0.7; }
  .resolve button {
    font: inherit; font-size: 12px; color: var(--text); background: transparent;
    border: 1px solid var(--line); border-radius: 6px; padding: 3px 8px; min-height: 26px; cursor: pointer;
    transition: transform 120ms ease-out;
  }
  .resolve button:hover { border-color: var(--muted); }
  .resolve button:active { transform: scale(0.97); }
  .resolve button:disabled { color: var(--muted); cursor: default; transform: none; }
  h2 { font-size: 15px; margin: 28px 0 10px; }
  .sub { color: var(--muted); margin-bottom: 18px; }
  .chips { display: flex; gap: 8px; flex-wrap: wrap; margin-bottom: 8px; }
  .chip { background: var(--panel); border: 1px solid var(--line); border-radius: 999px; padding: 4px 10px; font-size: 12px; }
  .chip strong { color: var(--accent); font-variant-numeric: tabular-nums; }
  .rules { color: var(--muted); font-size: 12px; margin-bottom: 18px; }
  section { background: var(--panel); border: 1px solid var(--line); border-radius: 12px; overflow: hidden; }
  .scroll { overflow-x: auto; }
  table { width: 100%; border-collapse: collapse; }
  th, td { text-align: left; padding: 12px 14px; vertical-align: top; border-top: 1px solid var(--line); }
  th { font-size: 11px; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); border-top: 0; }
  a { color: var(--link); text-decoration: none; }
  a:hover { text-decoration: underline; }
  .num { white-space: nowrap; width: 110px; font-variant-numeric: tabular-nums; }
  .title { min-width: 240px; }
  .links { white-space: nowrap; }
  .muted { color: var(--muted); font-size: 12px; margin-top: 3px; }
  .empty { color: var(--muted); text-align: center; padding: 24px; }
  .section-head { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; }
  .section-head .count { color: var(--muted); font-size: 12px; font-variant-numeric: tabular-nums; }
</style>
</head>
<body>
<main>
<header>
  <h1>Ready to merge</h1>
  <form method="post" action="/refresh" data-busy="Refreshing…">
    <button type="submit">Refresh</button>
  </form>
</header>
${content}
</main>
<script nonce="${nonce}">
  document.addEventListener("submit", (event) => {
    const busy = event.target.dataset.busy;
    const button = event.target.querySelector("button");
    if (!busy || !button) return;
    button.disabled = true;
    button.textContent = busy;
  });
</script>
</body>
</html>`;
}

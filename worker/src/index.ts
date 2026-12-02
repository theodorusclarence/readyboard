import { DurableObject } from "cloudflare:workers";
import { allPullRequests, buildBoard, prKey, withHidden, type Board } from "./board";
import { config } from "./config";
import { fetchPullRequests, resolveReviewThreads } from "./github";
import { affectsBoard } from "./events";
import { renderPage } from "./render";
import { verifySignature } from "./signature";

export interface Env {
  BOARD: DurableObjectNamespace<BoardKeeper>;
  /** Fine-grained or classic token that can read PRs in the tracked repos. */
  GITHUB_TOKEN: string;
  /** Secret set on the GitHub webhook. */
  WEBHOOK_SECRET: string;
  /** Required to read the board, as `Authorization: Bearer` or `?key=` once. */
  BOARD_TOKEN: string;
}

/** One push sends dozens of check events, so a rebuild waits for the burst to settle. */
const DEBOUNCE_MS = 8_000;
const COOKIE = "readyboard_key";

/** Holds the one board. Every rebuild goes through its alarm, so rebuilds never overlap. */
export class BoardKeeper extends DurableObject<Env> {
  async board(): Promise<Board | null> {
    return (await this.ctx.storage.get<Board>("board")) ?? null;
  }

  /** Rebuilds after `delayMs`, folding any requests made meanwhile into that one rebuild. */
  async schedule(delayMs: number): Promise<void> {
    const pending = await this.ctx.storage.getAlarm();
    if (pending === null || pending > Date.now() + delayMs) await this.ctx.storage.setAlarm(Date.now() + delayMs);
  }

  /** Schedules a rebuild if the event touches one of the owner's PRs. Returns whether it did. */
  async onEvent(event: string, payload: unknown): Promise<boolean> {
    if (!affectsBoard(event, payload as Parameters<typeof affectsBoard>[1], await this.board(), config())) return false;
    await this.schedule(DEBOUNCE_MS);
    return true;
  }

  async rebuild(): Promise<Board> {
    const cfg = config();
    const built = buildBoard(await fetchPullRequests(this.env.GITHUB_TOKEN, cfg), cfg);
    // Forget hidden PRs that closed, so the list doesn't grow forever.
    const open = new Set(allPullRequests(built).map(prKey));
    const stored = await this.hiddenKeys();
    const hidden = new Set(stored.filter((key) => open.has(key)));
    if (hidden.size !== stored.length) await this.ctx.storage.put("hidden", [...hidden]);
    const board = withHidden(built, hidden);
    await this.ctx.storage.put("board", board);
    return board;
  }

  private async hiddenKeys(): Promise<string[]> {
    return (await this.ctx.storage.get<string[]>("hidden")) ?? [];
  }

  /** Hides or unhides a board PR. Returns null when the PR isn't on the board. */
  async setHidden(repo: string, number: number, hide: boolean): Promise<Board | null> {
    const board = await this.board();
    const key = prKey({ repo, number });
    if (!board || !allPullRequests(board).some((pr) => prKey(pr) === key)) return null;
    const hidden = new Set(await this.hiddenKeys());
    if (hide) hidden.add(key);
    else hidden.delete(key);
    await this.ctx.storage.put("hidden", [...hidden]);
    const next = withHidden(board, hidden);
    await this.ctx.storage.put("board", next);
    return next;
  }

  /** Resolves a board PR's review threads, then rebuilds so the board shows it. */
  async resolve(repo: string, number: number): Promise<{ resolved: number; board: Board } | null> {
    const board = await this.board();
    const prs = board ? [...board.ready, ...board.stackReady, ...board.needsYourPrecheck, ...board.needsReview, ...board.draft] : [];
    // Only PRs on the board, so the key can't be used to act on any other PR.
    if (!prs.some((pr) => pr.repo === repo && pr.number === number)) return null;
    const resolved = await resolveReviewThreads(this.env.GITHUB_TOKEN, repo, number);
    return { resolved, board: await this.rebuild() };
  }

  async alarm(): Promise<void> {
    await this.rebuild();
  }
}

const keeper = (env: Env) => env.BOARD.get(env.BOARD.idFromName("board"));

function timingSafeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  return crypto.subtle.timingSafeEqual(x, y);
}

function authorized(request: Request, env: Env): boolean {
  const header = request.headers.get("authorization")?.replace(/^Bearer /, "");
  if (header !== undefined) return timingSafeEqual(header, env.BOARD_TOKEN);
  const cookie = request.headers
    .get("cookie")
    ?.split(/;\s*/)
    .find((c) => c.startsWith(`${COOKIE}=`))
    ?.slice(COOKIE.length + 1);
  if (!cookie || !timingSafeEqual(cookie, env.BOARD_TOKEN)) return false;
  // The browser attaches the cookie to posts from any page on the same site, so only the board's own page may post.
  return request.method !== "POST" || request.headers.get("origin") === new URL(request.url).origin;
}

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

async function webhook(request: Request, env: Env): Promise<Response> {
  const body = await request.text();
  if (!(await verifySignature(env.WEBHOOK_SECRET, body, request.headers.get("x-hub-signature-256")))) {
    return new Response("bad signature", { status: 401 });
  }
  const event = request.headers.get("x-github-event") ?? "";
  if (event === "ping") return new Response("pong");
  let payload: unknown;
  try {
    payload = JSON.parse(body);
  } catch {
    return new Response("expected a JSON payload", { status: 400 });
  }
  const scheduled = await keeper(env).onEvent(event, payload);
  return new Response(scheduled ? "scheduled" : "ignored", { status: 202 });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (request.method === "POST" && url.pathname === "/webhook") return webhook(request, env);

    // A link with ?key= signs the browser in once, then drops the key from the address bar.
    const key = url.searchParams.get("key");
    if (key !== null) {
      if (!timingSafeEqual(key, env.BOARD_TOKEN)) return new Response("unauthorized", { status: 401 });
      url.searchParams.delete("key");
      return new Response(null, {
        status: 303,
        headers: {
          location: url.pathname + url.search,
          "set-cookie": `${COOKIE}=${key}; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=31536000`,
        },
      });
    }

    if (!authorized(request, env)) return new Response("unauthorized", { status: 401 });

    if (request.method === "POST" && url.pathname === "/refresh") {
      const board = await keeper(env).rebuild();
      // The page's Refresh button posts a form; send the browser back to the page.
      if (request.headers.get("content-type")?.includes("application/x-www-form-urlencoded")) {
        return new Response(null, { status: 303, headers: { location: "/" } });
      }
      return Response.json(board);
    }
    if (request.method === "POST" && url.pathname === "/hide") {
      const isForm = request.headers.get("content-type")?.includes("application/x-www-form-urlencoded");
      const input = isForm
        ? Object.fromEntries(await request.formData())
        : ((await request.json().catch(() => ({}))) as Record<string, unknown>);
      const repo = String(input.repo ?? "");
      const number = Number(input.number);
      const hide = input.hidden === true || input.hidden === "true";
      if (!repo || !Number.isInteger(number)) return new Response("expected repo, number and hidden", { status: 400 });
      const board = await keeper(env).setHidden(repo, number, hide);
      if (!board) return new Response("that PR is not on the board", { status: 404 });
      if (isForm) return new Response(null, { status: 303, headers: { location: "/" } });
      return Response.json(board);
    }
    if (request.method === "POST" && url.pathname === "/resolve") {
      const isForm = request.headers.get("content-type")?.includes("application/x-www-form-urlencoded");
      const input = isForm
        ? Object.fromEntries(await request.formData())
        : ((await request.json().catch(() => ({}))) as Record<string, unknown>);
      const repo = String(input.repo ?? "");
      const number = Number(input.number);
      if (!repo || !Number.isInteger(number)) return new Response("expected repo and number", { status: 400 });
      const result = await keeper(env).resolve(repo, number);
      if (!result) return new Response("that PR is not on the board", { status: 404 });
      if (isForm) return new Response(null, { status: 303, headers: { location: "/" } });
      return Response.json(result);
    }
    if (url.pathname === "/board.json") {
      const board = await keeper(env).board();
      if (!board) return new Response("no board yet", { status: 503 });
      // The app polls every 15 seconds; an unchanged board answers 304 with no body.
      const body = JSON.stringify(board);
      const etag = `"${await sha256(body)}"`;
      const headers = { etag, "cache-control": "no-store" };
      // Cloudflare weakens the ETag when it compresses the response, so a W/ copy matches too.
      if (request.headers.get("if-none-match")?.replace(/^W\//, "") === etag) return new Response(null, { status: 304, headers });
      return new Response(body, { headers: { ...headers, "content-type": "application/json" } });
    }
    if (url.pathname === "/") {
      const nonce = crypto.randomUUID();
      return new Response(renderPage(await keeper(env).board(), nonce), {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
          "content-security-policy": `default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'`,
          "x-content-type-options": "nosniff",
          "referrer-policy": "same-origin",
        },
      });
    }
    return new Response("not found", { status: 404 });
  },

  /** Catches anything the webhook missed, such as a delivery GitHub dropped. */
  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    await keeper(env).schedule(0);
  },
} satisfies ExportedHandler<Env>;

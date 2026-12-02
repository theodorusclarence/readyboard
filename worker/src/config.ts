import type { Config } from "./board";
import rules from "../rules.json";

/** Who the board is for and what it watches. Lives in `rules.json`; `rules.example.json` shows the shape. */
export interface Rules {
  /** Your GitHub login. Your PRs, and Devin PRs assigned to you, go on the board. */
  me: string;
  /** Repos to watch, as owner/name. The board lists them in this order. */
  repos: string[];
  /** User accounts that are really bots. Their approvals count; their comments don't. */
  botLogins: string[];
  /** The GitHub App login Devin opens PRs as. */
  devinLogin: string;
  /** Shorter names to show for repos, keyed by repo name without the owner. */
  repoShortNames: Record<string, string>;
  /** IANA zone for the board's timestamps. */
  timeZone: string;
}

export function toConfig(r: Rules): Config {
  if (!r.me || r.repos.length === 0) throw new Error("rules.json needs `me` and at least one repo");
  return { ...r };
}

export const config = (): Config => toConfig(rules);

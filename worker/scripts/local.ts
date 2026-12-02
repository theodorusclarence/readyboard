// Builds the board on this machine: `GITHUB_TOKEN=... npx tsx scripts/local.ts > board.json`
import { buildBoard } from "../src/board";
import { fetchPullRequests } from "../src/github";
import { config } from "../src/config";

const token = process.env.GITHUB_TOKEN;
if (!token) throw new Error("GITHUB_TOKEN is not set");
const prs = await fetchPullRequests(token, config());
console.log(JSON.stringify(buildBoard(prs, config()), null, 2));

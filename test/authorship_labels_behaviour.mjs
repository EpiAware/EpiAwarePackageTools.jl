// Behaviour harness for the managed authorship-labels workflow. Extracts the
// `classify` function the workflow's github-script runs (between the
// `classify:start`/`classify:end` markers) and checks it against sample
// issue and pull request payloads. Usage: node <this> <workflow.yaml>
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const text = readFileSync(process.argv[2], "utf8");
const m = text.match(/\/\/ classify:start\n([\s\S]*?)\/\/ classify:end/);
assert.ok(m, "classify markers not found");
const classify = new Function(`${m[1]}\nreturn classify;`)();

const AI = "By me, with AI support (I have read and understood it)";
const HUMAN = "By me, without AI tools";
const form = (answer) =>
  `### Describe the bug\n\nIt breaks.\n\n### How was this issue written?\n\n${answer}\n\n### AI-supported detail (tools and models used, logs, analysis)\n\n_No response_\n`;
const pr = (none, used) =>
  `Fixes a thing.\n\nCloses #12\n\n## AI use\n\n- [${none}] No AI tools were used\n- [${used}] AI tools were used (name the tools and models below, and what they did)\n`;
const user = (login, type = "User") => ({ login, type });

const cases = [
  ["Bot type", { user: user("some-app", "Bot"), body: form(HUMAN) }, "bot"],
  ["[bot] login", { user: user("dependabot[bot]"), body: "" }, "bot"],
  ["-bot login", { user: user("seabbs-bot"), body: pr("x", " ") }, "bot"],
  [
    "bot footer",
    { user: user("someone"), body: "Hi.\n\nThis was opened by a bot. Please ping @x for any questions." },
    "bot",
  ],
  ["bot wins over AI", { user: user("x-bot"), body: form(AI) }, "bot"],
  ["AI dropdown", { user: user("ada"), body: form(AI) }, "ai-supported"],
  [
    "AI dropdown, CRLF line endings",
    { user: user("ada"), body: form(AI).replaceAll("\n", "\r\n") },
    "ai-supported",
  ],
  ["human dropdown", { user: user("ada"), body: form(HUMAN) }, "human"],
  [
    "AI checkbox",
    { user: user("ada"), body: pr(" ", "x"), isPullRequest: true },
    "ai-supported",
  ],
  [
    "AI checkbox, capital X",
    { user: user("ada"), body: pr(" ", "X"), isPullRequest: true },
    "ai-supported",
  ],
  [
    "no AI checkbox",
    { user: user("ada"), body: pr("x", " "), isPullRequest: true },
    "human",
  ],
  [
    "unticked template",
    { user: user("ada"), body: pr(" ", " "), isPullRequest: true },
    "human",
  ],
  ["empty body", { user: user("ada"), body: null }, "human"],
  ["no user", { user: null, body: "" }, "human"],
  // The dropdown answer only counts under its own heading.
  [
    "AI answer quoted elsewhere",
    { user: user("ada"), body: `${form(HUMAN)}\n> ${AI}\n` },
    "human",
  ],
  // A PR is judged by its checkbox, not issue-form text.
  [
    "issue answer in a PR",
    { user: user("ada"), body: form(AI), isPullRequest: true },
    "human",
  ],
  // A bot-like word inside a login is not a bot.
  ["robotics login", { user: user("robotics-lab"), body: "" }, "human"],
];

for (const [name, input, want] of cases) {
  assert.equal(classify(input), want, name);
}
console.log(`authorship classify: ${cases.length} cases passed`);

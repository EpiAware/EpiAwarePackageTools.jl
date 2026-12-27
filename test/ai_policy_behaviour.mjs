// Behaviour harness for the managed ai-policy workflow. Extracts the pure
// rules its github-script runs (between the `policy:start`/`policy:end`
// markers) and checks them against sample pull request payloads.
// Usage: node <this> <workflow.yaml>
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const text = readFileSync(process.argv[2], "utf8");
const m = text.match(/\/\/ policy:start\n([\s\S]*?)\/\/ policy:end/);
assert.ok(m, "policy markers not found");
const { exempt, parseOwners, parseBody, reasons } = new Function(
  `${m[1]}\nreturn { exempt, parseOwners, parseBody, reasons };`
)();

const user = (login, type = "User") => ({ login, type });
const body = (link, none, used) =>
  `Fixes a thing.\n\n${link}\n\n## AI use\n\n<!-- Tick one. Agreed in: #99 -->\n\n- [${none}] No AI tools were used\n- [${used}] AI tools were used (name the tools)\n`;

let n = 0;
const check = (name, got, want) => {
  assert.deepEqual(got, want, name);
  n += 1;
};

// The owners a CODEOWNERS file names.
const CODEOWNERS = [
  "# Owners of this package",
  "*       @Ada @bob  # everything",
  "/docs/  @EpiAware/docs-team ada@example.org",
  "src/    @carol",
  "",
].join("\n");
const owners = parseOwners(CODEOWNERS);
check("users, lower case", owners.users, ["ada", "bob", "carol"]);
check("team entry", owners.teams, [{ org: "epiaware", slug: "docs-team" }]);
check("e-mail owners are ignored", owners.users.includes("ada@example.org"), false);
check("no file", parseOwners(null), { users: [], teams: [] });
check("only comments", parseOwners("# nothing\n\n"), { users: [], teams: [] });
check("a pattern alone", parseOwners("docs/"), { users: [], teams: [] });
check("CRLF", parseOwners("* @ada\r\n").users, ["ada"]);
check("repeated team", parseOwners("a @o/t\nb @O/T").teams.length, 1);
const none = parseOwners(null);

// Who is exempt: the code owners and the named service bots, no one else.
check("a code owner", exempt({ login: "ada", owners }), true);
check("a code owner, other case", exempt({ login: "Bob", owners }), true);
check("an org member who is not a code owner", exempt({ login: "dave", owners }), false);
check("a team owner, confirmed by the token", exempt({ login: "erin", owners, memberOfTeam: true }), true);
check("a team owner the token cannot resolve", exempt({ login: "erin", owners, memberOfTeam: false }), false);
check("a team owner, nothing said", exempt({ login: "erin", owners }), false);
check("missing CODEOWNERS exempts no one", exempt({ login: "ada", owners: none }), false);
check("dependabot", exempt({ login: "dependabot[bot]", owners: none }), true);
check("github-actions", exempt({ login: "github-actions[bot]", owners: none }), true);
check("org agent", exempt({ login: "epiaware-agent[bot]", owners: none }), true);
check("exempt bots ignore case", exempt({ login: "Dependabot[bot]", owners: none }), true);
check("seabbs-bot", exempt({ login: "seabbs-bot", owners: none }), true);
check("seabbs-bot lookalike", exempt({ login: "not-seabbs-bot", owners }), false);
check("seabbs-bot as an app", exempt({ login: "seabbs-bot[bot]", owners }), false);
check("unknown [bot]", exempt({ login: "x[bot]", owners }), false);
check("-bot login", exempt({ login: "someone-bot", owners }), false);
check("lookalike", exempt({ login: "not-dependabot[bot]", owners }), false);
check("no login", exempt({ login: null, owners }), false);

// Linked issues, in the forms the policy names.
check("Closes", parseBody(body("Closes #12", "x", " ")).issues, [12]);
check("closes lower case", parseBody(body("closes #12", "x", " ")).issues, [12]);
check("Agreed in", parseBody(body("Agreed in: #7", "x", " ")).issues, [7]);
check("Agreed in without colon", parseBody(body("Agreed in #7", "x", " ")).issues, [7]);
check("Fixes", parseBody(body("Fixes #3", "x", " ")).issues, [3]);
check("two links", parseBody(body("Closes #1\nAgreed in: #2", "x", " ")).issues, [1, 2]);
check("duplicate", parseBody(body("Closes #1\nCloses #1", "x", " ")).issues, [1]);
check("empty template link", parseBody(body("Closes #\nAgreed in:", "x", " ")).issues, []);
check("comment is ignored", parseBody(body("", "x", " ")).issues, []);
check("null body", parseBody(null), { issues: [], aiBox: false });

// The AI-use boxes.
check("none ticked", parseBody(body("Closes #1", " ", " ")).aiBox, false);
check("no AI ticked", parseBody(body("Closes #1", "x", " ")).aiBox, true);
check("AI ticked", parseBody(body("Closes #1", " ", "X")).aiBox, true);
check("CRLF", parseBody(body("Closes #1", "x", " ").replaceAll("\n", "\r\n")).aiBox, true);

// The reasons.
check("meets the policy", reasons({ agreed: [1], aiBox: true }), []);
check("no agreed issue", reasons({ agreed: [], aiBox: true }).length, 1);
check("no box", reasons({ agreed: [1], aiBox: false }).length, 1);
check("both", reasons({ agreed: [], aiBox: false }).length, 2);
assert.match(reasons({ agreed: [], aiBox: true })[0], /agreed/);
assert.match(reasons({ agreed: [1], aiBox: false })[0], /AI-use box/);

console.log(`ai policy: ${n} cases passed`);

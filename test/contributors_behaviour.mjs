// Behaviour harness for the managed contributors workflow. Extracts the pure
// rules its github-script runs (between the `contributors:start` and
// `contributors:end` markers) and checks them against sample data.
// Usage: node <this> <workflow.yaml>
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const text = readFileSync(process.argv[2], "utf8");
const m = text.match(/\/\/ contributors:start\n([\s\S]*?)\/\/ contributors:end/);
assert.ok(m, "contributors markers not found");
const { parseExcludes, excluded, merge, render, splice } = new Function(
  `${m[1]}\nreturn { parseExcludes, excluded, merge, render, splice };`
)();

let n = 0;
const check = (name, got, want) => {
  assert.deepEqual(got, want, name);
  n += 1;
};
const who = (login, type = "User") => ({ login, type });

// The optional exclusion file.
check("no file", parseExcludes(null), []);
check("empty", parseExcludes(""), []);
check("one line", parseExcludes('exclude = ["Ada", "bob"]'), ["ada", "bob"]);
check(
  "multi-line with comments",
  parseExcludes('# who to leave out\nexclude = [\n  "ada", # opted out\n  "bob",\n]\n'),
  ["ada", "bob"]
);
check("single quotes", parseExcludes("exclude = ['ada']"), ["ada"]);
check("other keys", parseExcludes('title = "x"'), []);

// Who is left out.
check("a person", excluded(who("ada"), []), false);
check("type Bot", excluded(who("some-app", "Bot"), []), true);
check("[bot] suffix", excluded(who("x[bot]"), []), true);
check("-bot suffix", excluded(who("helper-bot"), []), true);
check("org: seabbs-bot", excluded(who("seabbs-bot"), []), true);
check("org: epiaware-agent", excluded(who("epiaware-agent[bot]"), []), true);
check("org: dependabot", excluded(who("dependabot[bot]"), []), true);
check("org: actions", excluded(who("github-actions[bot]"), []), true);
for (const ai of ["claude", "Claude", "actions-user", "codex", "cursoragent",
  "openhands-agent"]) {
  check("AI or automation: " + ai, excluded(who(ai), []), true);
}
check("a name that only starts like one", excluded(who("claudette"), []),
  false);
check("listed login", excluded(who("Ada"), ["ada"]), true);
check("not listed", excluded(who("ada"), ["bob"]), false);
check("no login", excluded({ login: null, type: null }, []), true);
check("bot in the middle is a person", excluded(who("robot-fan"), []), false);

// Adding what was found to the list.
const found = {
  code: [who("ada"), who("bob"), who("ada"), who("dependabot[bot]", "Bot")],
  issues: [who("cy"), who("Ada"), who("cy"), who("seabbs-bot")],
  reviews: [who("bob"), who("dee")],
};
const fresh = merge([], found, ["cy"]);
check("new people, most active first", fresh, [
  { login: "ada", contributions: ["code", "bug"] },
  { login: "bob", contributions: ["code", "review"] },
  { login: "dee", contributions: ["review"] },
]);
const listed = [
  { login: "zed", name: "Zed", profile: "https://zed.example",
    avatar_url: "https://img/zed", contributions: ["ideas"] },
  { login: "Bob", name: "Bob B", profile: "https://bob.example",
    avatar_url: "https://img/bob", contributions: ["doc", "code"] },
  { login: "old-bot", contributions: ["code"] },
];
const merged = merge(listed, found, []);
check("listed people keep their order", merged.map((p) => p.login),
  ["zed", "Bob", "ada", "cy", "dee"]);
check("types the app added are kept", merged[0].contributions, ["ideas"]);
check("a found type is added once", merged[1].contributions,
  ["doc", "code", "review"]);
check("the input is not changed", listed[1].contributions, ["doc", "code"]);
check("nothing found", merge([], {}, []), []);
// A list written before an account was excluded is cleaned, and may be left
// with one person.
check("an old list cleans itself", merge(
  [{ login: "ada", contributions: ["code"] },
    { login: "claude", contributions: ["code"] }],
  { code: [who("claude"), who("ada")] }, []
), [{ login: "ada", contributions: ["code"] }]);

// Rendering, in the all-contributors format.
const person = (login, extra = {}) => ({
  login, name: login, avatar_url: "https://img/" + login,
  profile: "https://github.com/" + login, contributions: ["code"], ...extra,
});
const table = render([person("ada", { name: 'A <b> "q" |' }),
  person("bob", { contributions: ["bug", "review", "ideas", "nope"] })],
  "o/r");
assert.ok(table.startsWith("<!-- ALL-CONTRIBUTORS-LIST:START"));
assert.ok(table.endsWith("<!-- ALL-CONTRIBUTORS-LIST:END -->"));
assert.ok(table.includes('alt="A &lt;b&gt; &quot;q&quot; &#124;"'));
assert.ok(table.includes("https://github.com/o/r/commits?author=ada"));
assert.ok(table.includes("https://github.com/o/r/issues?q=author%3Abob"));
assert.ok(table.includes('title="ideas">\u{1F914}</a>'));
assert.ok(table.includes('title="nope">\u2728</a>'));
const eight = render([..."abcdefgh"].map((l) => person(l)), "o/r");
check("seven to a row", eight.split("<tr>").length - 1, 2);
n += 7;

// Placing the table.
const readme = "# Pkg\n\nBody.\n";
const spliced = splice(readme, table);
check("appended under a heading", spliced,
  "# Pkg\n\nBody.\n\n## Contributors\n\n" +
  "Thanks to everyone who has contributed.\n\n" + table + "\n");
check("idempotent", splice(spliced, table), spliced);
check("replaced between markers",
  splice(spliced, render([person("new")], "o/r")).includes('alt="ada"'), false);
const std = "# Pkg\n\n<!-- standard-sections:start -->\n## Contributing\n<!-- standard-sections:end -->\n";
const beforeStd = splice(std, table);
assert.ok(beforeStd.indexOf("ALL-CONTRIBUTORS-LIST:END") < beforeStd.indexOf("standard-sections:start"));
n += 1;
check("a Contributors heading of its own", splice("# Pkg\n\n## Contributors\n\nMe.\n", table), null);

console.log(`contributors: ${n} cases passed`);

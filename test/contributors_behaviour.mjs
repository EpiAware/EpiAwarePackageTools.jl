// Behaviour harness for the managed contributors workflow. Extracts the pure
// rules its github-script runs (between the `contributors:start` and
// `contributors:end` markers) and checks them against sample data.
// Usage: node <this> <workflow.yaml>
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const text = readFileSync(process.argv[2], "utf8");
const m = text.match(/\/\/ contributors:start\n([\s\S]*?)\/\/ contributors:end/);
assert.ok(m, "contributors markers not found");
const { parseExcludes, excluded, tally, render, splice } = new Function(
  `${m[1]}\nreturn { parseExcludes, excluded, tally, render, splice };`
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
check("listed login", excluded(who("Ada"), ["ada"]), true);
check("not listed", excluded(who("ada"), ["bob"]), false);
check("no login", excluded({ login: null, type: null }, []), true);
check("bot in the middle is a person", excluded(who("robot-fan"), []), false);

// Grouping, counting and order.
const groups = tally(
  {
    code: [who("ada"), who("bob"), who("ada"), who("dependabot[bot]", "Bot")],
    issues: [who("cy"), who("ada"), who("cy"), who("seabbs-bot")],
    reviews: [who("bob")],
  },
  ["cy"]
);
check("titles", groups.map((g) => g.title), ["Code", "Issues", "Reviews"]);
check("code order", groups[0].people, [
  { login: "ada", count: 2 },
  { login: "bob", count: 1 },
]);
check("a listed login is dropped", groups[1].people, [{ login: "ada", count: 1 }]);
check("empty groups dropped", tally({ code: [who("a-bot")] }, []), []);
check(
  "ties sort by login",
  tally({ code: [who("zed"), who("amy")] }, [])[0].people.map((p) => p.login),
  ["amy", "zed"]
);

// Rendering.
const block = render(groups);
assert.ok(block.startsWith("<!-- contributors:start -->\n## Contributors"));
assert.ok(block.endsWith("<!-- contributors:end -->"));
assert.ok(block.includes('href="https://github.com/ada"'));
assert.ok(block.includes("https://github.com/ada.png?size=64"));
assert.ok(block.includes('title="ada (2)"'));
assert.ok(!block.includes("dependabot"));
assert.ok(!block.includes("seabbs-bot"));
n += 5;
for (const line of block.split("\n")) {
  // One sentence per line in the prose.
  assert.ok(!/\.\s+[A-Z]/.test(line.replace(/<[^>]*>/g, "")), line);
}
n += 1;

// Placing the section.
const readme = "# Pkg\n\nBody.\n";
const spliced = splice(readme, block);
check("appended", spliced, "# Pkg\n\nBody.\n\n" + block + "\n");
check("idempotent", splice(spliced, block), spliced);
const old = splice(readme, render([{ key: "code", title: "Code", people: [{ login: "old", count: 1 }] }]));
check("replaced between markers", splice(old, block).includes('alt="old"'), false);
const std = "# Pkg\n\n<!-- standard-sections:start -->\n## Contributing\n<!-- standard-sections:end -->\n";
const beforeStd = splice(std, block);
assert.ok(beforeStd.indexOf("contributors:start") < beforeStd.indexOf("standard-sections:start"));
assert.ok(beforeStd.indexOf("contributors:end") < beforeStd.indexOf("standard-sections:start"));
n += 2;
check("a Contributors heading of its own", splice("# Pkg\n\n## Contributors\n\nMe.\n", block), null);
check("text outside the markers is kept", splice("# Pkg\n\nTop.\n\n" + block + "\n\n## After\n", block), "# Pkg\n\nTop.\n\n" + block + "\n\n## After\n");

console.log(`contributors: ${n} cases passed`);

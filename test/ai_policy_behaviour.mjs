// Behaviour harness for the managed ai-policy workflow. Extracts the pure
// rules its github-script runs (between the `policy:start`/`policy:end`
// markers) and checks them against sample pull request payloads.
// Usage: node <this> <workflow.yaml>
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const text = readFileSync(process.argv[2], "utf8");
const m = text.match(/\/\/ policy:start\n([\s\S]*?)\/\/ policy:end/);
assert.ok(m, "policy markers not found");
const { exempt, parseBody, reasons } = new Function(
  `${m[1]}\nreturn { exempt, parseBody, reasons };`
)();

const user = (login, type = "User") => ({ login, type });
const body = (link, none, used) =>
  `Fixes a thing.\n\n${link}\n\n## AI use\n\n<!-- Tick one. Agreed in: #99 -->\n\n- [${none}] No AI tools were used\n- [${used}] AI tools were used (name the tools)\n`;

let n = 0;
const check = (name, got, want) => {
  assert.deepEqual(got, want, name);
  n += 1;
};

// Exempt authors.
for (const association of ["OWNER", "MEMBER", "COLLABORATOR"]) {
  check(association, exempt({ association, user: user("ada") }), true);
}
check("dependabot", exempt({ association: "NONE", user: user("dependabot[bot]", "Bot") }), true);
check("sync bot", exempt({ association: "NONE", user: user("github-actions[bot]", "Bot") }), true);
check("org agent", exempt({ association: "NONE", user: user("epiaware-agent[bot]", "Bot") }), true);
check("exempt list ignores case", exempt({ association: "NONE", user: user("Dependabot[bot]", "Bot") }), true);
// Any other bot or agent is exactly what the policy is for.
check("unknown [bot]", exempt({ association: "NONE", user: user("x[bot]", "Bot") }), false);
check("unknown [bot] without type", exempt({ association: "NONE", user: user("x[bot]") }), false);
check("other Bot type", exempt({ association: "NONE", user: user("some-app", "Bot") }), false);
check("-bot login", exempt({ association: "NONE", user: user("someone-bot") }), false);
check("lookalike", exempt({ association: "NONE", user: user("not-dependabot[bot]", "Bot") }), false);
check("contributor", exempt({ association: "CONTRIBUTOR", user: user("ada") }), false);
check("first timer", exempt({ association: "FIRST_TIME_CONTRIBUTOR", user: user("ada") }), false);
check("none", exempt({ association: "NONE", user: user("ada") }), false);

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

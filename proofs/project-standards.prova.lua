-- Self-test for prova-project-standards. `require("project-standards")` resolves to THIS package
-- (prova.toml declares it as a path dependency at "."), so the suite proves it the way a consumer
-- uses it. Hermetic: synthetic projects in a tempdir, no network. The rules that run a tool
-- (cargo, go, gofmt, bash, shellcheck, helm) say so with `requires`, and their cases skip without it.
--
-- The discipline is falsifiability: every rule passes a compliant project and FAILS a project broken
-- in exactly one way. A rule that cannot fail is a comment with a green tick next to it.

local standards = require("project-standards")
local path = prova.path

-- ── A compliant project: what `prova init rust-project` renders, plus the first-run baseline ──────

local MANIFEST = [[
[run]
proofs = ["proofs"]

[profiles.quality]
proofs   = ["quality"]
switches = ["quality"]

[profiles.ut]
proofs   = ["ut"]
switches = ["ut"]
must_run = ["cargo-nextest"]

[profiles.all]
switches = ["ut", "quality"]
must_run = ["cargo-nextest"]

[profiles.ci]
must_run = ["cargo"]

[requires]
prova = ">= 0.30"
]]

local CLIPPY_PROOF = [[
prova.test("clippy is clean", { switch = "quality" }, function(t)
	local r = shell.run(
		{ "cargo", "clippy", "--workspace", "--all-targets", "--", "-D", "warnings" },
		{ cwd = prova.root, merge_stderr = true }
	)
	t:expect(r.code, r.stdout):equals(0)
end)
]]

local COMPLIANT = {
	["README.md"] = "# demo\n\nA demo crate.\n",
	[".gitignore"] = "/target\n",
	["Cargo.toml"] = '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n',
	["src/lib.rs"] = "pub fn answer() -> u32 {\n    42\n}\n",
	[".prova/prova.toml"] = MANIFEST,
	[".prova/baselines/quality.json"] = "{}\n",
	["proofs/quality/clippy.prova.lua"] = CLIPPY_PROOF,
	["proofs/smoke.prova.lua"] = 'prova.test("smoke", function(t) t:expect(1):equals(1) end)\n',
}

--- A synthetic project: the compliant tree with `edits` applied (a string replaces a file, false
--- removes it).
local function project(t, edits, name)
	local root = t:tempdir(name or "project")
	local files = {}
	for k, v in pairs(COMPLIANT) do
		files[k] = v
	end
	for k, v in pairs(edits or {}) do
		files[k] = v or nil
	end
	for rel, text in pairs(files) do
		local p = path.join(root, rel)
		fs.mkdir(path.dirname(p))
		fs.write(p, text)
	end
	return root
end

--- Runs one rule's check against a project with a recording stand-in for `t`, so a rule's failure
--- is observed rather than failing this test. Aborts at the first failed expectation, as the real
--- context does. Returns `{ failures = {...}, skipped = reason|nil }`.
local function judge(id, root, probe, opts)
	local rec = { failures = {} }
	local ABORT = {}
	local function matcher(v, msg, negate)
		local m = {}
		local function check(ok, what)
			if negate then
				ok = not ok
			end
			if not ok then
				rec.failures[#rec.failures + 1] = tostring(msg) .. " [" .. what .. "]"
				error(ABORT)
			end
			return m
		end
		function m:never() return matcher(v, msg, not negate) end
		function m:equals(x) return check(v == x, "equals " .. tostring(x)) end
		function m:is_true() return check(v == true, "is_true") end
		function m:is_nil() return check(v == nil, "is_nil") end
		function m:gt(x) return check(type(v) == "number" and v > x, "gt " .. tostring(x)) end
		function m:matches(p) return check(type(v) == "string" and v:find(p) ~= nil, "matches " .. p) end
		function m:is_file() return check(type(v) == "string" and fs.exists(v), "is_file") end
		return m
	end
	local fake = {
		expect = function(_, v, msg) return matcher(v, msg, false) end,
		expect_all = function(_, body) body() end,
		skip = function(_, reason) rec.skipped = reason; error(ABORT) end,
		use = function() return probe or { code = 0, output = "", deprecations = {} } end,
	}
	local rule
	for _, r in ipairs(standards.rules()) do
		if r.id == id then
			rule = r
		end
	end
	assert(rule, "no rule " .. id)
	local ok, err = pcall(rule.check, fake, { project = standards.project(root, opts), cfg = standards.defaults, fixtures = {} })
	if not ok and err ~= ABORT then
		rec.failures[#rec.failures + 1] = "raised: " .. tostring(err)
	end
	return rec
end

-- ── Every rule passes a compliant project ──────────────────────────────────────────────────────

prova.test("a fresh, retrofitted project passes every static rule", function(t)
	local root = project(t)
	t:expect_all(function()
		for _, r in ipairs(standards.rules(standards.profiles(root))) do
			if not r.compiles then
				local rec = judge(r.id, root)
				t:expect(#rec.failures, r.id .. ": " .. table.concat(rec.failures, "; ")):equals(0)
				-- The resolver rule judges virtual workspaces only; the case below covers it.
				if r.id ~= "cargo/resolver" then
					t:expect(rec.skipped, r.id .. " ran rather than skipped"):is_nil()
				end
			end
		end
	end)
end)

prova.test("a compliant virtual workspace passes the cargo rules", function(t)
	local root = project(t, {
		["Cargo.toml"] = '[workspace]\nresolver = "3"\nmembers = ["crates/*"]\n\n[workspace.package]\nedition = "2024"\n',
		["crates/a/Cargo.toml"] = '[package]\nname = "a"\nversion = "0.1.0"\nedition.workspace = true\n',
		["src/lib.rs"] = false,
	})
	t:expect_all(function()
		for _, id in ipairs({ "cargo/resolver", "cargo/edition" }) do
			local rec = judge(id, root)
			t:expect(#rec.failures, id .. ": " .. table.concat(rec.failures, "; ")):equals(0)
			t:expect(rec.skipped, id .. " ran"):is_nil()
		end
	end)
end)

-- ── …and fails a project broken in exactly one way ─────────────────────────────────────────────

local NO_CI = MANIFEST:gsub("%[profiles%.ci%]\nmust_run = %[\"cargo\"%]\n", "")
local NO_UT = MANIFEST:gsub("%[profiles%.ut%][^%[]*", "")
local BARE_FLOOR = MANIFEST:gsub('">= 0%.30"', '"0.30"')
local OLD_FLOOR = MANIFEST:gsub('">= 0%.30"', '">= 0.20"')
local BRANCH_DEP = MANIFEST .. '\n[dependencies]\nkind = { git = "https://github.com/prova-rs/prova-kind", branch = "main" }\n'
local REV_DEP = MANIFEST .. '\n[dependencies]\nkind = { git = "https://github.com/prova-rs/prova-kind", rev = "abc123" }\n'

local CASES = {
	{ id = "repo/readme", broke = "no README", edits = { ["README.md"] = false } },
	{ id = "repo/readme", broke = "an empty README", edits = { ["README.md"] = "  \n" } },
	{ id = "repo/gitignore", broke = "no .gitignore", edits = { [".gitignore"] = false } },
	{ id = "prova-suite/manifest", broke = "no manifest", edits = { [".prova/prova.toml"] = false } },
	{ id = "prova-suite/requires-floor", broke = "a bare version, which is a caret range", edits = { [".prova/prova.toml"] = BARE_FLOOR } },
	{ id = "prova-suite/requires-floor", broke = "a floor below the org's", edits = { [".prova/prova.toml"] = OLD_FLOOR } },
	{ id = "prova-suite/proof-naming", broke = "a *_test.lua proof", edits = { ["proofs/old_test.lua"] = "-- old\n" } },
	{ id = "prova-suite/proof-naming", broke = "a *.test.lua proof", edits = { ["proofs/quality/old.test.lua"] = "-- old\n" } },
	{ id = "prova-suite/dependencies-pinned", broke = "a branch pin", edits = { [".prova/prova.toml"] = BRANCH_DEP } },
	{ id = "prova-suite/dependencies-pinned", broke = "a rev pin", edits = { [".prova/prova.toml"] = REV_DEP } },
	{ id = "prova-suite/ci-profile", broke = "no CI profile", edits = { [".prova/prova.toml"] = NO_CI } },
	{ id = "cargo/edition", broke = "no edition (Rust 2015)", edits = { ["Cargo.toml"] = '[package]\nname = "demo"\nversion = "0.1.0"\n' } },
	{ id = "cargo/edition", broke = "edition 2018", edits = { ["Cargo.toml"] = '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2018"\n' } },
	{ id = "cargo/edition", broke = "a member with no edition", edits = {
		["Cargo.toml"] = '[workspace]\nresolver = "2"\nmembers = ["crates/*"]\n',
		["crates/a/Cargo.toml"] = '[package]\nname = "a"\nversion = "0.1.0"\nedition = "2021"\n',
		["crates/b/Cargo.toml"] = '[package]\nname = "b"\nversion = "0.1.0"\n',
	} },
	{ id = "cargo/resolver", broke = "a virtual workspace with no resolver", edits = {
		["Cargo.toml"] = '[workspace]\nmembers = ["crates/*"]\n',
		["crates/a/Cargo.toml"] = '[package]\nname = "a"\nversion = "0.1.0"\nedition = "2021"\n',
	} },
	{ id = "cargo/ignores-target", broke = "target/ not ignored", edits = { [".gitignore"] = ".DS_Store\n" } },
	{ id = "cargo/quality-legs", broke = "no ut leg", edits = { [".prova/prova.toml"] = NO_UT } },
	{ id = "cargo/clippy-gated", broke = "clippy without -D warnings", edits = { ["proofs/quality/clippy.prova.lua"] = CLIPPY_PROOF:gsub('"%-D", "warnings"', '"-W", "clippy::pedantic"') } },
	{ id = "cargo/clippy-gated", broke = "the gate commented out", edits = { ["proofs/quality/clippy.prova.lua"] = "-- " .. CLIPPY_PROOF:gsub("\n", "\n-- ") } },
	{ id = "cargo/no-blanket-allows", broke = "#![allow(warnings)]", edits = { ["src/lib.rs"] = "#![allow(warnings)]\n" .. COMPLIANT["src/lib.rs"] } },
	{ id = "cargo/no-blanket-allows", broke = "#[allow(unused, clippy::all)] on an item", edits = { ["src/lib.rs"] = "#[allow(unused, clippy::all)]\n" .. COMPLIANT["src/lib.rs"] } },
	{ id = "cargo/quality-baseline", broke = "no committed floor", edits = { [".prova/baselines/quality.json"] = false } },
}

prova.test_each("{id} fails on {broke}", CASES, function(t, case)
	local rec = judge(case.id, project(t, case.edits))
	t:expect(rec.skipped, "the rule judged the project rather than skipping it"):is_nil()
	t:expect(#rec.failures, "the rule reported the violation"):gt(0)
end)

prova.test("no-retired-surface fails when prova reports a deprecation", function(t)
	local rec = judge("prova-suite/no-retired-surface", project(t), {
		code = 0,
		output = "",
		deprecations = { "warning: [plugins] is deprecated — use [dependencies]" },
	})
	t:expect(#rec.failures):gt(0)
end)

prova.test("no-blanket-allows leaves a single named lint alone", function(t)
	local root = project(t, { ["src/lib.rs"] = "#[allow(clippy::too_many_arguments)] // the FFI signature is fixed\n" .. COMPLIANT["src/lib.rs"] })
	t:expect(#judge("cargo/no-blanket-allows", root).failures):equals(0)
end)

prova.test("no-blanket-allows does not judge build output", function(t)
	local root = project(t, { ["target/debug/build/x/out/gen.rs"] = "#![allow(warnings)]\n" })
	t:expect(#judge("cargo/no-blanket-allows", root).failures):equals(0)
end)

prova.test("cargo/formatted fails on an unformatted crate", { requires = { "cargo" } }, function(t)
	local unformatted = project(t, { ["src/lib.rs"] = "pub fn answer()->u32{42}\n" }, "unformatted")
	t:expect(#judge("cargo/formatted", unformatted).failures):gt(0)
	t:expect(#judge("cargo/formatted", project(t, nil, "formatted")).failures):equals(0)
end)

-- ── A consumer's view: one real run of a project that adopts the package ──────────────────────

prova.test("a failing rule tells the reader why it exists, in a real run", function(t)
	local root = project(t, {
		["README.md"] = false,
		["proofs/standards.prova.lua"] = 'require("project-standards").check {}\n',
		[".prova/prova.toml"] = MANIFEST .. ('\n[dependencies]\nproject-standards = { path = "%s" }\n'):format(prova.root),
	}, "consumer")
	local r = shell.run({ prova.bin, "--tags", "static" }, { cwd = root, merge_stderr = true, timeout = "120s" })
	t:expect(r.code, "the run is red: " .. r.stdout):equals(1)
	t:expect(r.stdout, "the failure leads with the rule id and its reason"):contains("repo/readme — the first question about any repository")
end)

-- ── Go, shell and Helm: a project with a module, a script and a chart ──────────────────────────

local GO_MOD = "module example.com/demo\n\ngo 1.22\n"
-- The quality leg's Go lint gate, as go/lint-gated looks for it.
local GOLANGCI_PROOF = [[
prova.test("golangci-lint is clean", { switch = "quality" }, function(t)
	local r = shell.run({ "golangci-lint", "run", "./..." }, { cwd = prova.root, merge_stderr = true })
	t:expect(r.code, r.stdout):equals(0)
end)
]]
local GO_MAIN = 'package main\n\nimport "fmt"\n\nfunc main() {\n\tfmt.Println("ok")\n}\n'
-- Only `go vet` as linux sees this file, so it is how `goos` is proven to reach the rule.
local GO_LINUX_ONLY = '//go:build linux\n\npackage main\n\nimport "fmt"\n\nfunc linuxOnly() {\n\tfmt.Printf("%d\\n", "not a number")\n}\n'
local CHART = "apiVersion: v2\nname: demo\nversion: 0.1.0\n"
local CHART_WITH_DEP = CHART .. "dependencies:\n  - name: common\n    version: 1.0.0\n    repository: https://example.com/charts\n"
local CONFIGMAP = 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: demo\ndata:\n  replicas: "{{ .Values.replicas }}"\n'
local CONFIGMAP_TEST = "suite: configmap\ntemplates:\n  - configmap.yaml\ntests:\n  - it: renders\n    asserts:\n      - isKind:\n          of: ConfigMap\n"

local POLYGLOT = {
	["go.mod"] = GO_MOD,
	["main.go"] = GO_MAIN,
	["proofs/quality/golangci.prova.lua"] = GOLANGCI_PROOF,
	["scripts/run.sh"] = '#!/usr/bin/env bash\nset -euo pipefail\necho "ok"\n',
	["chart/Chart.yaml"] = CHART,
	["chart/values.yaml"] = "replicas: 1\n",
	["chart/.helmignore"] = "tests/\n",
	["chart/templates/configmap.yaml"] = CONFIGMAP,
	["chart/templates/_helpers.tpl"] = '{{- define "demo.name" -}}demo{{- end -}}\n',
	["chart/templates/NOTES.txt"] = "Installed.\n",
	["chart/tests/configmap_test.yaml"] = CONFIGMAP_TEST,
	[".gitignore"] = "/target\n*.tgz\n",
}

--- The compliant polyglot tree with `edits` applied on top.
local function polyglot(t, edits, name)
	local files = {}
	for k, v in pairs(POLYGLOT) do
		files[k] = v
	end
	for k, v in pairs(edits or {}) do
		files[k] = v
	end
	return project(t, files, name or "polyglot")
end

local POLYGLOT_RULES = { "go/toolchain-floor", "go/quality-legs", "go/lint-gated", "go/no-blanket-nolint",
	"go/vet-clean", "go/mod-tidy", "go/gofmt", "shell/syntax", "shell/shellcheck",
	"helm/lint", "helm/template-tests", "helm/tests-not-packaged", "helm/dependencies-locked", "helm/ignores-packages" }
local TOOL = { ["go/vet-clean"] = "go", ["go/mod-tidy"] = "go", ["go/gofmt"] = "gofmt",
	["shell/syntax"] = "bash", ["shell/shellcheck"] = "shellcheck", ["helm/lint"] = "helm" }

prova.test("profiles detect go, shell and helm from what is on disk", function(t)
	t:expect(table.concat(standards.profiles(polyglot(t)), ",")):equals("repo,cargo,prova-suite,go,shell,helm")
end)

prova.test("a script with no extension is found by its shebang", function(t)
	local root = t:tempdir("shebang")
	local files = {
		["README.md"] = "# shebang\n",
		["bin/tool"] = "#!/usr/bin/env bash\necho ok\n",
		["bin/posix"] = "#!/bin/sh\necho ok\n",
		["bin/split"] = "#!/usr/bin/env -S bash -e\necho ok\n",
		["bin/script.py"] = "#!/usr/bin/env bash\n",
		["bin/report"] = "#!/usr/bin/env python3\nprint('ok')\n",
		["Makefile"] = "all:\n\ttrue\n",
		["LICENSE"] = "MIT\n",
		["target/debug/build.sh"] = "#!/bin/sh\n",
		[".git/hooks/pre-commit"] = "#!/bin/sh\nexit 0\n",
	}
	for rel, text in pairs(files) do
		fs.mkdir(path.dirname(path.join(root, rel)))
		fs.write(path.join(root, rel), text)
	end
	t:expect(table.concat((standards.shell_files(root)), ",")):equals("bin/posix,bin/split,bin/tool")
	t:expect(table.concat(standards.profiles(root), ",")):equals("repo,shell")
end)

prova.test("a configured shell file list detects the shell profile with no *.sh", function(t)
	local root = t:tempdir("listed")
	fs.write(path.join(root, "README.md"), "# listed\n")
	t:expect(table.concat(standards.profiles(root, { shell_files = { "bin/*" } }), ",")):equals("repo,shell")
end)

for _, id in ipairs(POLYGLOT_RULES) do
	prova.test(id .. " passes a compliant project", { requires = { TOOL[id] }, timeout = "300s" }, function(t)
		local rec = judge(id, polyglot(t))
		t:expect(#rec.failures, id .. ": " .. table.concat(rec.failures, "; ")):equals(0)
		t:expect(rec.skipped, id .. " ran rather than skipped"):is_nil()
	end)
end

local POLYGLOT_CASES = {
	{ id = "go/toolchain-floor", broke = "no go directive, which Go reads as 1.16",
		edits = { ["go.mod"] = "module example.com/demo\n" } },
	{ id = "go/toolchain-floor", broke = "go 1.21, below the floor", edits = { ["go.mod"] = "module example.com/demo\n\ngo 1.21\n" } },
	{ id = "go/quality-legs", broke = "no ut leg", edits = { [".prova/prova.toml"] = NO_UT } },
	{ id = "go/lint-gated", broke = "no lint proof", edits = { ["proofs/quality/golangci.prova.lua"] = false } },
	{ id = "go/lint-gated", broke = "golangci-lint told never to fail",
		edits = { ["proofs/quality/golangci.prova.lua"] = GOLANGCI_PROOF:gsub('"%./%.%.%."', '"--issues-exit-code=0", "./..."') } },
	{ id = "go/lint-gated", broke = "golangci-lint told never to fail, as two arguments",
		edits = { ["proofs/quality/golangci.prova.lua"] = GOLANGCI_PROOF:gsub('"%./%.%.%."', '"--issues-exit-code", "0", "./..."') } },
	{ id = "go/lint-gated", broke = "the gate commented out",
		edits = { ["proofs/quality/golangci.prova.lua"] = "-- " .. GOLANGCI_PROOF:gsub("\n", "\n-- ") } },
	{ id = "go/no-blanket-nolint", broke = "a bare //nolint", edits = { ["main.go"] = GO_MAIN:gsub("func main%(%) {", "func main() { //nolint") } },
	{ id = "go/no-blanket-nolint", broke = "//nolint:all", edits = { ["main.go"] = GO_MAIN:gsub("func main%(%) {", "func main() { //nolint:all // later") } },
	{ id = "go/no-blanket-nolint", broke = "//nolint:all among named linters", edits = { ["main.go"] = GO_MAIN:gsub("func main%(%) {", "func main() { //nolint:errcheck,all") } },
	{ id = "go/vet-clean", broke = "a Printf verb that does not match its argument",
		edits = { ["main.go"] = GO_MAIN:gsub('fmt%.Println%("ok"%)', 'fmt.Printf("%%d\\n", "x")') } },
	{ id = "go/vet-clean", broke = "a vet error only linux builds see, with goos = linux",
		edits = { ["linux_only.go"] = GO_LINUX_ONLY }, opts = { goos = "linux" } },
	{ id = "go/mod-tidy", broke = "a go.sum line for a module nothing requires",
		edits = { ["go.sum"] = "example.com/unused v1.0.0 h1:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=\n" } },
	{ id = "go/gofmt", broke = "an unformatted file", edits = { ["main.go"] = "package main\nfunc main(){}\n" } },
	{ id = "shell/syntax", broke = "a script that does not parse", edits = { ["scripts/run.sh"] = "#!/usr/bin/env bash\nif then fi\n" } },
	{ id = "shell/syntax", broke = "a configured file that is not there",
		opts = { shell_files = { "bin/missing" } } },
	{ id = "shell/syntax", broke = "a configured glob that matches nothing",
		opts = { shell_files = { "bin/*" } } },
	{ id = "shell/shellcheck", broke = "an unquoted expansion", edits = { ["scripts/run.sh"] = '#!/usr/bin/env bash\necho $1\n' } },
	{ id = "shell/shellcheck", broke = "an unquoted expansion in a script with no extension", edits = { ["bin/tool"] = '#!/usr/bin/env bash\necho $1\n' } },
	{ id = "shell/syntax", broke = "a script with no extension that does not parse", edits = { ["bin/tool"] = "#!/bin/sh\nif then fi\n" } },
	{ id = "helm/lint", broke = "a chart with no version", edits = { ["chart/Chart.yaml"] = "apiVersion: v2\nname: demo\n" } },
	{ id = "helm/template-tests", broke = "a template with no test", edits = { ["chart/templates/secret.yaml"] = CONFIGMAP } },
	{ id = "helm/template-tests", broke = "no tests at all", edits = { ["chart/tests/configmap_test.yaml"] = false } },
	{ id = "helm/tests-not-packaged", broke = "a .helmignore that ships tests/", edits = { ["chart/.helmignore"] = ".git\n" } },
	{ id = "helm/tests-not-packaged", broke = "no .helmignore", edits = { ["chart/.helmignore"] = false } },
	{ id = "helm/dependencies-locked", broke = "dependencies with no Chart.lock", edits = { ["chart/Chart.yaml"] = CHART_WITH_DEP } },
	{ id = "helm/ignores-packages", broke = "a .gitignore that does not cover *.tgz", edits = { [".gitignore"] = "/target\n" } },
	{ id = "helm/ignores-packages", broke = "a pattern that only looks like it", edits = { [".gitignore"] = "/target\n# *.tgz\ndemo-*.tgz\n" } },
	{ id = "helm/ignores-packages", broke = "no .gitignore", edits = { [".gitignore"] = false } },
}

for _, case in ipairs(POLYGLOT_CASES) do
	prova.test(case.id .. " fails on " .. case.broke, { requires = { TOOL[case.id] }, timeout = "300s" }, function(t)
		local rec = judge(case.id, polyglot(t, case.edits), nil, case.opts)
		t:expect(rec.skipped, "the rule judged the project rather than skipping it"):is_nil()
		t:expect(#rec.failures, "the rule reported the violation"):gt(0)
	end)
end

prova.test("go/vet-clean ignores linux-only files unless goos says linux", { requires = { "go" }, timeout = "300s" }, function(t)
	local root = polyglot(t, { ["linux_only.go"] = GO_LINUX_ONLY })
	local host = shell.run({ "go", "env", "GOOS" }, { cwd = root }).stdout:gsub("%s+", "")
	if host == "linux" then
		return t:skip("on a linux host the file is always vetted")
	end
	t:expect(#judge("go/vet-clean", root).failures):equals(0)
end)

prova.test("go/no-blanket-nolint leaves a named linter with its reason alone", function(t)
	local root = polyglot(t, { ["main.go"] = GO_MAIN:gsub("func main%(%) {", "func main() { //nolint:errcheck // the write is best effort") })
	t:expect(#judge("go/no-blanket-nolint", root).failures):equals(0)
end)

prova.test("go/no-blanket-nolint does not judge vendored code", function(t)
	local root = polyglot(t, { ["vendor/example.com/x/x.go"] = "package x //nolint\n" })
	t:expect(#judge("go/no-blanket-nolint", root).failures):equals(0)
end)

prova.test("go/lint-gated accepts staticcheck", function(t)
	local root = polyglot(t, { ["proofs/quality/golangci.prova.lua"] = GOLANGCI_PROOF:gsub('"golangci%-lint", "run"', '"staticcheck"') })
	t:expect(#judge("go/lint-gated", root).failures):equals(0)
end)

prova.test_each("go/toolchain-floor accepts go {v}", { { v = "1.22" }, { v = "1.22.3" }, { v = "1.27.3" } }, function(t, case)
	local root = polyglot(t, { ["go.mod"] = "module example.com/demo\n\ngo " .. case.v .. "\n" })
	t:expect(#judge("go/toolchain-floor", root).failures):equals(0)
end)

prova.test("helm/template-tests does not ask partials or NOTES.txt for tests", function(t)
	t:expect(#judge("helm/template-tests", polyglot(t)).failures):equals(0)
end)

prova.test_each("helm/ignores-packages accepts {line}", { { line = "*.tgz" }, { line = "/*.tgz" }, { line = "**/*.tgz" } }, function(t, case)
	local root = polyglot(t, { [".gitignore"] = "/target\n" .. case.line .. "\n" })
	t:expect(#judge("helm/ignores-packages", root).failures):equals(0)
end)

prova.test("helm/dependencies-locked passes a chart whose lock is committed", function(t)
	local root = polyglot(t, { ["chart/Chart.yaml"] = CHART_WITH_DEP, ["chart/Chart.lock"] = "dependencies: []\n" })
	t:expect(#judge("helm/dependencies-locked", root).failures):equals(0)
end)

prova.test("the check takes goos and shell_files", function(t)
	t:expect(standards.REPO_OPTS.goos):is_true()
	t:expect(standards.REPO_OPTS.shell_files):is_true()
end)

-- ── Profiles and waivers ───────────────────────────────────────────────────────────────────────

prova.test("profiles come from what is on disk", function(t)
	local docs = t:tempdir("docs")
	fs.write(path.join(docs, "README.md"), "# docs\n")
	t:expect(table.concat(standards.profiles(docs), ",")):equals("repo")
	t:expect(table.concat(standards.profiles(project(t)), ",")):equals("repo,cargo,prova-suite")
end)

prova.test_each("a waiver {what}", {
	{ what = "with a reason is waived", w = "a reason", today = "2026-01-01", verdict = "waived" },
	{ what = "with a future end is waived", w = { why = "x", ends = "2026-12-31" }, today = "2026-11-25", verdict = "waived" },
	{ what = "past its end turns red again", w = { why = "x", ends = "2026-11-01" }, today = "2026-11-25", verdict = "expired" },
	{ what = "with an end that is not a date is red", w = { why = "x", ends = "soon" }, today = "2026-11-25", verdict = "expired" },
}, function(t, case)
	t:expect((standards.waiver(case.w, case.today))):equals(case.verdict)
end)

-- ── The package is subject to its own standards ────────────────────────────────────────────────

standards.check {}

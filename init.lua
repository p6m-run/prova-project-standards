-- prova-project-standards — the p6m project standards, as proofs.
--
-- A standard nobody can run is a wiki page. This package turns each one into a `prova.test`, so
-- `prova` and CI enforce it with no new tooling, a violation reads like any other failure, and a
-- deliberate exception is a WAIVER WITH A REASON committed to the repo instead of silence.
--
-- A project adopts it with one proof file:
--
--   -- proofs/standards.prova.lua
--   require("project-standards").check {}
--
-- ## Profiles
--
-- Not every standard applies to every project, so each rule carries a PROFILE, and a project runs
-- the profiles it matches. `standards.profiles(root)` detects them from what is on disk;
-- `profiles = {...}` ADDS to what is detected (it never drops one).
--
--   repo          every repository: a README, a .gitignore
--   prova-suite   anything with a prova manifest, or a Cargo.toml (which should have one):
--                 the manifest, its prova floor, no retired surface, proof naming, pinned
--                 dependencies, a CI profile that states what the runner guarantees
--   cargo         any Cargo project: edition, resolver, target/ ignored, the quality legs and
--                 their committed floor, clippy gated at -D warnings, no blanket allows,
--                 formatted
--   go            a go.mod at the root: go vet clean, go.mod tidy, gofmt clean
--   shell         any *.sh, any extensionless file whose shebang runs sh, bash, dash or ksh, and
--                 the files `shell_files` names: every script parses and is shellcheck-clean at
--                 style
--   helm          any Chart.yaml: helm lint clean, a unit test per template, the tests kept
--                 out of the package, dependencies locked, packaged archives ignored
--
-- Two options describe the project rather than the bar: `goos` vets a module as that platform
-- (for code that only builds there), and `shell_files` names scripts detection misses, as paths
-- or globs. A configured entry that finds nothing fails, so a renamed directory cannot quietly shrink
-- what is checked.
--
-- The bar is calibrated to `prova init rust-project`: a fresh retrofit passes every rule except
-- `cargo/quality-baseline`, which goes green after the first-run ritual
-- (`prova run quality --update-baseline`, then commit the baseline).
--
-- ## Waivers
--
-- `except` skips a rule WITH A REASON, reported as a skip rather than vanishing — visible debt, not
-- a silent exemption:
--
--   except = {
--     ["cargo/formatted"] = { why = "one-time reformat lands with YP6M-1234", owner = "jdoe", ends = "2026-12-31" },
--     ["cargo/edition"]   = "pinned to 2021 until the FFI crate drops its requirement",
--   }
--
-- A waiver whose `ends` has passed turns red again, so debt is dated rather than permanent.
--
-- ## Adding a standard
--
-- Add an entry to `M.rules` in rules/<profile>.lua (a new profile is a new file there, named in
-- PROFILE_FILES below, with its detection in `standards.profiles`) and a falsifying case to
-- proofs/. `id` is the waiver key and never changes once projects depend on it; `why` is the
-- sentence a person reads when it fails, so write the REASON, not a restatement of the title.

local path = prova.path

local standards = {}

--- The org's bar, as data. Raise a floor here, release, move `v1`: every adopting project is told on
--- its next run.
standards.defaults = {
	-- The oldest prova a project's suite may declare it needs. The ratchet that stops the org
	-- spreading across prova generations while every manifest still looks current.
	prova_floor = "0.30",
	-- The oldest Rust edition a crate may be on. p6m runs both 2021 and 2024 today, so this is a
	-- floor, not an exact value: what it catches is a crate with NO edition, which cargo reads as 2015.
	edition_floor = "2021",
	-- Feature resolvers a workspace may pin. "1" is what cargo silently uses in a virtual workspace
	-- that names none.
	resolvers = { "2", "3" },
	-- The profiles `prova init rust-project` renders, which every Cargo and Go project must keep declared.
	quality_legs = { "quality", "ut", "all" },
	-- Where the quality ratchet keeps its committed floor.
	baseline = ".prova/baselines/quality.json",
	-- The oldest Go language version a module's `go` directive may name. 1.22 is where each loop
	-- iteration gets its own variable; a module below it still shares one.
	go_floor = "1.22",
	-- Lints that must never be switched off wholesale.
	blanket_allows = { "warnings", "unused", "clippy::all", "clippy::correctness", "clippy::suspicious" },
	-- The ShellCheck severity scripts must be clean at. "style" is the strictest: it includes info,
	-- where SC2086 (an unquoted expansion) lives.
	shellcheck_severity = "style",
}

local p = require("project-standards.project")

-- ── The rules ───────────────────────────────────────────────────────────────────────────────────
--
-- One file per profile under rules/, each returning its `rules` in reporting order; this list is
-- that order.

local PROFILE_FILES = { "repo", "prova-suite", "cargo", "go", "shell", "helm" }

local RULES, BY_PROFILE = {}, {}
for _, name in ipairs(PROFILE_FILES) do
	local m = require("project-standards.rules." .. name)
	BY_PROFILE[name] = m
	for _, r in ipairs(m.rules) do
		RULES[#RULES + 1] = r
	end
end

-- The helpers consumers and the self-test call, wherever they live.
standards.version_lt = p.version_lt
standards.project = p.project
standards.charts = p.charts
standards.shell_files = p.shell_files
standards.legacy_proof_files = BY_PROFILE["prova-suite"].legacy_proof_files
standards.unpinned_dependencies = BY_PROFILE["prova-suite"].unpinned_dependencies
standards.edition_findings = BY_PROFILE.cargo.edition_findings
standards.blanket_allows = BY_PROFILE.cargo.blanket_allows
standards.clippy_gated = BY_PROFILE.cargo.clippy_gated
standards.go_directive = BY_PROFILE.go.go_directive
standards.blanket_nolints = BY_PROFILE.go.blanket_nolints
standards.lint_gated = BY_PROFILE.go.lint_gated

local trim = p.trim

-- ── Selecting and running ──────────────────────────────────────────────────────────────────────

--- The profiles a project matches, from what is on disk. `opts.shell_files` counts as shell.
---@param root string|nil
---@param opts table|nil
function standards.profiles(root, opts)
	root = root or prova.root
	opts = opts or {}
	local found = { "repo" }
	local has_cargo = fs.exists(path.join(root, "Cargo.toml"))
	if has_cargo then
		found[#found + 1] = "cargo"
	end
	-- A Cargo project SHOULD have a suite: `prova init rust-project` retrofits one in a command.
	if has_cargo or p.find_manifest(root) then
		found[#found + 1] = "prova-suite"
	end
	if fs.exists(path.join(root, "go.mod")) then
		found[#found + 1] = "go"
	end
	if #(opts.shell_files or {}) > 0 or #p.shell_files(root) > 0 then
		found[#found + 1] = "shell"
	end
	if #p.charts(root) > 0 then
		found[#found + 1] = "helm"
	end
	return found
end

--- Every rule, or those in the given profiles, in declaration (= reporting) order.
---@param profiles string[]|nil
function standards.rules(profiles)
	if not profiles then
		return RULES
	end
	local want = {}
	for _, p in ipairs(profiles) do
		want[p] = true
	end
	local out = {}
	for _, r in ipairs(RULES) do
		if want[r.profile] then
			out[#out + 1] = r
		end
	end
	return out
end

--- What a waiver says on `today` (YYYY-MM-DD): `"expired"` once its `ends` has passed or is not a
--- date, else `"waived"`. A waiver is a reason string or `{ why, owner?, ends? }`.
---@return string verdict, string text
function standards.waiver(w, today)
	if type(w) == "table" then
		local owner = w.owner and (" (" .. w.owner .. ")") or ""
		if w.ends ~= nil then
			if type(w.ends) ~= "string" or not w.ends:match("^%d%d%d%d%-%d%d%-%d%d$") then
				return "expired", ("waiver%s has an end that is not a YYYY-MM-DD date: %s"):format(owner, tostring(w.ends))
			end
			if w.ends < today then
				return "expired", ("waiver%s ended %s — fix it, or renew with a new end: %s"):format(owner, w.ends, w.why or "no reason given")
			end
			return "waived", ("waived until %s%s: %s"):format(w.ends, owner, w.why or "no reason given")
		end
		return "waived", ("waived%s: %s"):format(owner, w.why or "no reason given")
	end
	if type(w) == "string" then
		return "waived", "waived: " .. w
	end
	return "waived", "waived without a reason — say why in `except`"
end

--- `t`, with every expectation led by the rule's id and reason, so a failure says why the rule
--- exists and not only what was found. Everything else passes through to the real context.
local function reasoned(t, r)
	return setmetatable({
		expect = function(_, v, msg)
			return t:expect(v, ("%s — %s\n%s"):format(r.id, r.why, msg or ""))
		end,
	}, {
		__index = function(_, k)
			local f = t[k]
			if type(f) == "function" then
				return function(_, ...)
					return f(t, ...)
				end
			end
			return f
		end,
	})
end

--- The keys a project's own suite may pass. Anything else (the floors, the lint list) is the
--- standards' own, so a repository cannot lower its own bar from inside the check.
standards.REPO_OPTS = { root = true, label = true, except = true, profiles = true, today = true, goos = true, shell_files = true }

--- Hold the project to the standards: one test per applicable rule. Call from a proof file.
---@param opts table|nil
function standards.check(opts)
	opts = opts or {}
	local root = path.normalize(opts.root or prova.root)

	local refused = {}
	for k in pairs(opts) do
		if not standards.REPO_OPTS[k] then
			refused[#refused + 1] = tostring(k)
		end
	end
	table.sort(refused)

	local merged, seen = {}, {}
	for _, list in ipairs({ standards.profiles(root, opts), opts.profiles or {} }) do
		for _, p in ipairs(list) do
			if not seen[p] then
				seen[p] = true
				merged[#merged + 1] = p
			end
		end
	end

	local waived = {}
	for k, v in pairs(opts.except or {}) do
		if type(k) == "number" then
			waived[v] = false
		else
			waived[k] = v
		end
	end

	local project = p.project(root, opts)
	local cfg = standards.defaults
	local today = opts.today or os.date("!%Y-%m-%d")

	-- What prova itself makes of the manifest. `run --list` parses and runs nothing, so it is
	-- milliseconds; `prova.bin` is the binary CONDUCTING this run, the one the project uses.
	local fixtures = {}
	fixtures.manifest = prova.fixture("project-standards:manifest:" .. root, Scope.File, function()
		local r = shell.run({ prova.bin, "run", "--list" }, { cwd = root, timeout = "120s", merge_stderr = true })
		local output = trim(r.stdout or "")
		local deprecations = {}
		for line in output:gmatch("[^\n]+") do
			if line:find("deprecated", 1, true) then
				deprecations[#deprecations + 1] = trim(line)
			end
		end
		return { code = r.code, output = output, deprecations = deprecations }
	end)

	prova.describe(opts.label or "project standards", function()
		if #refused > 0 then
			prova.test("the check takes only what describes the project", { tags = { "standards" } }, function(t)
				t:expect(false, "standards.check does not take: " .. table.concat(refused, ", ")
					.. " (it takes root, label, except, profiles, goos, shell_files)"):is_true()
			end)
		end
		for _, r in ipairs(standards.rules(merged)) do
			prova.test(r.title, {
				proves = r.id .. " — " .. r.why,
				tags = { "standards", r.profile, r.compiles and "compiles" or "static" },
				requires = r.requires,
			}, function(t)
				if waived[r.id] ~= nil then
					local verdict, text = standards.waiver(waived[r.id], today)
					if verdict == "expired" then
						t:expect(false, r.id .. ": " .. text):is_true()
						return
					end
					return t:skip(r.id .. " " .. text)
				end
				r.check(reasoned(t, r), { project = project, cfg = cfg, fixtures = fixtures })
			end)
		end
	end)
end

return standards

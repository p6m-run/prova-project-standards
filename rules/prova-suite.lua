-- Profile: prova-suite — how the project is VERIFIED. `prova init rust-project` renders this surface
-- once; these rules keep it wired.

local p = require("project-standards.project")

local M = {}

--- Proof files still on a spelling prova accepts quietly: `*_test.lua`, `*.test.lua`.
function M.legacy_proof_files(project)
	local out = {}
	for _, suffix in ipairs({ "_test.lua", ".test.lua" }) do
		for _, f in ipairs(p.proof_files(project, suffix)) do
			out[#out + 1] = f
		end
	end
	table.sort(out)
	return out
end

--- Git dependencies in the manifest that are not pinned to a tag: `{ name, how }`, sorted.
function M.unpinned_dependencies(manifest)
	local out = {}
	for name, dep in pairs(manifest and manifest.dependencies or {}) do
		if type(dep) == "table" and type(dep.git) == "string" and type(dep.tag) ~= "string" then
			local how = dep.rev and ("rev " .. tostring(dep.rev))
				or dep.branch and ("branch " .. tostring(dep.branch))
				or "no tag, rev or branch: the default branch, wherever it is today"
			out[#out + 1] = { name = name, how = how }
		end
	end
	table.sort(out, function(a, b)
		return a.name < b.name
	end)
	return out
end

M.rules = {
	{
		id = "prova-suite/manifest",
		profile = "prova-suite",
		title = "the project has a prova manifest",
		why = "a project with no manifest has no runnable answer to `is this broken`, so the answer is whatever the last person to touch it remembers",
		check = function(t, c)
			t:expect(
				c.project.manifest_rel ~= nil,
				"a prova manifest (prova.toml, .prova.toml, prova/ or .prova/) — `prova init rust-project` renders one"
			):is_true()
		end,
	},

	{
		id = "prova-suite/requires-floor",
		profile = "prova-suite",
		title = "the suite declares the prova it needs, at or above the org floor",
		why = "an undeclared floor fails mid-run on a feature the binary lacks; a stale one lets a project sit a generation behind while its manifest still looks current",
		check = function(t, c)
			local m = c.project.manifest
			if not m then
				return p.no_manifest(t)
			end
			local spec = m.requires and m.requires.prova
			t:expect(type(spec) == "string" and spec or nil, "[requires] prova"):never():is_nil()
			-- A semver RANGE: a bare "0.30" means `^0.30` and refuses 0.31, the opposite of a floor.
			local floor = spec:match(">=%s*([%d%.]+)")
			t:expect(floor, "spelled as a floor (`>= x.y`); a bare version is `^x.y` and refuses the next minor"):never():is_nil()
			t:expect(
				not p.version_lt(floor, c.cfg.prova_floor),
				("at or above the org floor of %s (this suite declares %s)"):format(c.cfg.prova_floor, floor)
			):is_true()
		end,
	},

	{
		id = "prova-suite/no-retired-surface",
		profile = "prova-suite",
		title = "the manifest uses no retired prova surface",
		why = "prova warns about every retired key on every run, and a warning nobody reads is a manifest that stops loading at 1.0. Delegated to the binary on purpose: prova is the authority on what it has retired, so this rule never goes stale",
		check = function(t, c)
			if not c.project.manifest then
				return p.no_manifest(t)
			end
			local probe = t:use(c.fixtures.manifest)
			t:expect(probe.code, "`prova run --list` succeeded — " .. probe.output):equals(0)
			t:expect(#probe.deprecations, "prova reported retired surface:\n  " .. table.concat(probe.deprecations, "\n  "))
				:equals(0)
		end,
	},

	{
		id = "prova-suite/proof-naming",
		profile = "prova-suite",
		title = "proof files are named `*.prova.lua`",
		why = "prova still accepts `*_test.lua` and `*.test.lua` QUIETLY, which is how a convention rots; the name is what tells a reader a file is a black-box proof and not a unit test",
		check = function(t, c)
			if not c.project.manifest then
				return p.no_manifest(t)
			end
			local legacy = M.legacy_proof_files(c.project)
			t:expect(#legacy, ("rename to `*.prova.lua`:\n  %s"):format(table.concat(legacy, "\n  "))):equals(0)
		end,
	},

	{
		id = "prova-suite/dependencies-pinned",
		profile = "prova-suite",
		title = "git dependencies are pinned to a released tag",
		why = "a rev never receives the fix and a branch receives one nobody asked for. A floating major tag (`v1`) is how a new standard reaches every project on its next resolve, while a breaking change stays a deliberate move to `v2`",
		check = function(t, c)
			local m = c.project.manifest
			if not m then
				return p.no_manifest(t)
			end
			local found = M.unpinned_dependencies(m)
			local lines = {}
			for _, f in ipairs(found) do
				lines[#lines + 1] = f.name .. " (" .. f.how .. ")"
			end
			t:expect(#found, "pin each to a tag:\n  " .. table.concat(lines, "\n  ")):equals(0)
		end,
	},

	{
		id = "prova-suite/ci-profile",
		profile = "prova-suite",
		title = "the suite has a CI profile that states what the runner guarantees",
		why = "`must_run` is the inverse of a test's `requires`: without it a runner that lost a tool skips every proof that needed it and still exits 0, so `we answered everything` reads the same as `we could not ask anything`",
		check = function(t, c)
			local m = c.project.manifest
			if not m then
				return p.no_manifest(t)
			end
			local ci = m.profiles and m.profiles.ci
			t:expect(ci ~= nil, "[profiles.ci] is declared"):is_true()
			-- Declared, not non-empty: `must_run = []` is the honest answer for a hermetic suite.
			t:expect(type(ci.must_run) == "table", "and it declares must_run, even if empty"):is_true()
		end,
	},
}

return M

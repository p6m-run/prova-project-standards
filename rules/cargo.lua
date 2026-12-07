-- Profile: cargo — any Cargo project, binary or library.

local p = require("project-standards.project")
local path = prova.path
local trim, read_or_nil, rel, is_source = p.trim, p.read_or_nil, p.rel, p.is_source

local M = {}

--- Crates below the edition floor, or with no edition at all (which cargo reads as 2015).
function M.edition_findings(project, floor)
	local ws_pkg = project.cargo and project.cargo.workspace and project.cargo.workspace.package or {}
	local out = {}
	for _, crate in ipairs(project.crates) do
		local e = crate.toml.package.edition
		if type(e) == "table" and e.workspace then
			e = ws_pkg.edition
		end
		if e == nil then
			out[#out + 1] = crate.rel .. ": no edition, which cargo reads as 2015"
		elseif p.version_lt(tostring(e), floor) then
			out[#out + 1] = ("%s: edition %s"):format(crate.rel, tostring(e))
		end
	end
	return out
end

--- `#![allow(...)]` / `#[allow(...)]` attributes that switch off a whole lint group, in Rust source
--- outside build output: `"<file>:<line>: <attribute>"`, sorted.
function M.blanket_allows(root, lints)
	local banned = {}
	for _, l in ipairs(lints) do
		banned[l] = true
	end
	local out = {}
	for _, p in ipairs(fs.glob(root, "**/*.rs")) do
		local r = rel(root, p)
		if is_source(r) then
			local n = 0
			for line in ((read_or_nil(p) or "") .. "\n"):gmatch("(.-)\n") do
				n = n + 1
				local inner = line:match("^%s*#!?%[%s*allow%s*%((.-)%)%s*%]")
				if inner then
					for lint in inner:gmatch("[%w_:]+") do
						if banned[lint] then
							out[#out + 1] = ("%s:%d: %s"):format(r, n, trim(line))
							break
						end
					end
				end
			end
		end
	end
	table.sort(out)
	return out
end

--- Whether a proof in the quality leg runs clippy and denies warnings, judged on code with
--- comments and whitespace removed.
function M.clippy_gated(project)
	for _, f in ipairs(p.proof_files(project, ".lua")) do
		local code = {}
		for line in ((read_or_nil(path.join(project.root, f)) or "") .. "\n"):gmatch("(.-)\n") do
			if not line:match("^%s*%-%-") then
				code[#code + 1] = line
			end
		end
		local flat = table.concat(code, "\n"):gsub("%s+", "")
		if flat:find('"cargo","clippy"', 1, true) and flat:find('"-D","warnings"', 1, true) then
			return true, f
		end
	end
	return false
end

M.rules = {
	{
		id = "cargo/edition",
		profile = "cargo",
		title = "every crate is on a current Rust edition",
		why = "a crate with no `edition` is compiled as Rust 2015, silently; one edition floor means code moves between projects without a migration first",
		check = function(t, c)
			t:expect(#c.project.crates > 0, "Cargo.toml declares a [package] or workspace members"):is_true()
			local found = M.edition_findings(c.project, c.cfg.edition_floor)
			t:expect(#found, ("below the %s floor:\n  %s"):format(c.cfg.edition_floor, table.concat(found, "\n  "))):equals(0)
		end,
	},

	{
		id = "cargo/resolver",
		profile = "cargo",
		title = "a virtual workspace pins its feature resolver",
		why = "a workspace with no root [package] does not inherit an edition's resolver: it gets resolver 1, so features differ from what each crate built alone",
		check = function(t, c)
			local cargo = c.project.cargo
			local ws = cargo and cargo.workspace
			if not ws or cargo.package then
				return t:skip("not a virtual workspace: the root package's edition implies the resolver")
			end
			local ok = false
			for _, r in ipairs(c.cfg.resolvers) do
				ok = ok or tostring(ws.resolver) == r
			end
			t:expect(ok, ("[workspace] resolver is one of %s (it is %s)"):format(
				table.concat(c.cfg.resolvers, ", "), tostring(ws.resolver))):is_true()
		end,
	},

	{
		id = "cargo/ignores-target",
		profile = "cargo",
		title = "the build directory is ignored",
		why = "`target/` is gigabytes of regenerable output; committing one file from it is easy and undoing it is a history rewrite",
		check = function(t, c)
			t:expect(c.project.gitignore or "", ".gitignore covers target/"):matches("target")
		end,
	},

	{
		id = "cargo/quality-legs",
		profile = "cargo",
		title = "the suite declares the standard quality legs",
		why = "one bar across the org means `prova run quality` means the same thing in every repository; `prova init rust-project` renders these legs",
		check = function(t, c)
			local m = c.project.manifest
			if not m then
				return p.no_manifest(t)
			end
			local profiles = m.profiles or {}
			t:expect_all(function()
				for _, leg in ipairs(c.cfg.quality_legs) do
					t:expect(profiles[leg] ~= nil, ("[profiles.%s] is declared"):format(leg)):is_true()
				end
			end)
		end,
	},

	{
		id = "cargo/clippy-gated",
		profile = "cargo",
		title = "a proof holds clippy to -D warnings",
		why = "a warning that only prints is a warning nobody fixes: the wall holds only when a proof fails on one. `prova init rust-project` renders proofs/quality/clippy.prova.lua",
		check = function(t, c)
			if not c.project.manifest then
				return p.no_manifest(t)
			end
			local gated = M.clippy_gated(c.project)
			t:expect(gated, "a proof runs `cargo clippy ... -- -D warnings`"):is_true()
		end,
	},

	{
		id = "cargo/no-blanket-allows",
		profile = "cargo",
		title = "no attribute switches off a whole lint group",
		why = "`#![allow(warnings)]` and friends make the clippy wall pass by not looking; allow the one lint, at the one item, with a comment saying why",
		check = function(t, c)
			local found = M.blanket_allows(c.project.root, c.cfg.blanket_allows)
			t:expect(#found, "narrow each to the specific lint:\n  " .. table.concat(found, "\n  ")):equals(0)
		end,
	},

	{
		id = "cargo/quality-baseline",
		profile = "cargo",
		title = "the quality ratchet has a committed floor",
		why = "the ratchet refuses to pass without one, so a missing baseline is a leg that has never gated anything: run `prova run quality --update-baseline` once and commit what it writes",
		check = function(t, c)
			if not c.project.manifest then
				return p.no_manifest(t)
			end
			t:expect(path.join(c.project.root, c.cfg.baseline), c.cfg.baseline):is_file()
		end,
	},

	{
		id = "cargo/formatted",
		profile = "cargo",
		title = "the workspace is formatted (cargo fmt --check)",
		why = "unchecked formatting drifts until one `cargo fmt` rewrites files nobody touched, and the real change hides in that diff",
		requires = { "cargo" },
		compiles = true,
		check = function(t, c)
			local r = shell.run({ "cargo", "fmt", "--all", "--check" }, { cwd = c.project.root, merge_stderr = true, timeout = "120s" })
			t:expect(r.code, "run `cargo fmt --all`:\n" .. (r.stdout or "")):equals(0)
		end,
	},
}

return M

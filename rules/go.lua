-- Profile: go — a Go module at the root.

local p = require("project-standards.project")
local path = prova.path
local trim, is_source, read_or_nil, rel = p.trim, p.is_source, p.read_or_nil, p.rel

local M = {}

--- The module's `go` directive ("1.22.3"), or nil when go.mod names none.
function M.go_directive(root)
	for line in ((read_or_nil(path.join(root, "go.mod")) or "") .. "\n"):gmatch("(.-)\n") do
		local v = line:match("^%s*go%s+([%d%.]+)%s*$")
		if v then
			return v
		end
	end
	return nil
end

--- `//nolint` directives that switch off every linter: a bare `//nolint`, or one naming `all`,
--- in Go source outside vendored trees: `"<file>:<line>: <line>"`, sorted.
function M.blanket_nolints(root)
	local out = {}
	for _, f in ipairs(fs.glob(root, "**/*.go")) do
		local r = rel(root, f)
		if is_source(r) then
			local n = 0
			for line in ((read_or_nil(f) or "") .. "\n"):gmatch("(.-)\n") do
				n = n + 1
				for rest in line:gmatch("//nolint(%S*)") do
					local linters = rest:match("^:(.*)$")
					local blanket = rest == "" or (linters ~= nil and ("," .. linters .. ","):find(",all,", 1, true) ~= nil)
					if blanket then
						out[#out + 1] = ("%s:%d: %s"):format(r, n, trim(line))
						break
					end
				end
			end
		end
	end
	table.sort(out)
	return out
end

--- Whether a proof runs a Go linter that fails on a finding: `golangci-lint run` without
--- `--issues-exit-code=0`, or `staticcheck`. Judged on code with comments and whitespace removed.
function M.lint_gated(project)
	for _, f in ipairs(p.proof_files(project, ".lua")) do
		local flat = p.flat_code(project, f)
		local silenced = flat:find("--issues-exit-code=0", 1, true) or flat:find('"--issues-exit-code","0"', 1, true)
		local golangci = flat:find('"golangci-lint","run"', 1, true) and not silenced
		if golangci or flat:find('"staticcheck"', 1, true) then
			return true, f
		end
	end
	return false
end

M.rules = {
	{
		id = "go/toolchain-floor",
		profile = "go",
		title = "the module is on a current Go language version",
		why = "the `go` directive sets the language a module compiles as, and with none Go reads it as 1.16; below 1.22 a loop variable is shared across iterations, so a closure or goroutine that captures it sees the last value",
		check = function(t, c)
			local v = M.go_directive(c.project.root)
			if v == nil then
				return t:expect(false, "go.mod has a `go` directive (with none, Go reads the module as 1.16)"):is_true()
			end
			t:expect(p.version_lt(v, c.cfg.go_floor), ("go %s is below the %s floor: raise the `go` line in go.mod"):format(v, c.cfg.go_floor)):equals(false)
		end,
	},

	{
		id = "go/quality-legs",
		profile = "go",
		title = "the suite declares the standard quality legs",
		why = "one bar across the org means `prova run quality`, `prova run ut` and `prova run all` mean the same thing in a Go repository as in a Rust one; `ut` is where the Go suite is adopted case by case (gotestsum's JUnit through `junit.verify`)",
		check = function(t, c)
			p.expect_quality_legs(t, c.project, c.cfg.quality_legs)
		end,
	},

	{
		id = "go/lint-gated",
		profile = "go",
		title = "a proof holds a Go linter to its findings",
		why = "vet catches what is certainly wrong; a linter catches what is probably wrong, and a finding that only prints is one nobody fixes. A proof runs `golangci-lint run` (never with `--issues-exit-code=0`) or `staticcheck`, usually in the quality leg",
		check = function(t, c)
			if not c.project.manifest then
				return p.no_manifest(t)
			end
			local gated = M.lint_gated(c.project)
			t:expect(gated, "a proof runs `golangci-lint run` or `staticcheck` and fails on a finding"):is_true()
		end,
	},

	{
		id = "go/no-blanket-nolint",
		profile = "go",
		title = "no //nolint switches off every linter",
		why = "a bare `//nolint` or `//nolint:all` makes the lint gate pass by not looking; name the one linter, and say why: `//nolint:errcheck // the write is best effort`",
		check = function(t, c)
			local found = M.blanket_nolints(c.project.root)
			t:expect(#found, "name the linter each one silences:\n  " .. table.concat(found, "\n  ")):equals(0)
		end,
	},

	{
		id = "go/vet-clean",
		profile = "go",
		title = "go vet is clean",
		why = "vet finds what compiles and is still wrong: a Printf verb that does not match its argument, a copied lock, an unreachable branch. Set `goos` for a module that only builds for one platform, or vet skips those files",
		requires = { "go" },
		compiles = true,
		check = function(t, c)
			local argv = { "go", "vet", "./..." }
			local env = c.project.goos and { GOOS = c.project.goos } or nil
			local r = shell.run(argv, { cwd = c.project.root, env = env, merge_stderr = true, timeout = "600s" })
			local label = (c.project.goos and ("GOOS=" .. c.project.goos .. " ") or "") .. p.ran(r, argv)
			t:expect(r.code, label):equals(0)
		end,
	},

	{
		id = "go/mod-tidy",
		profile = "go",
		title = "go.mod and go.sum are tidy",
		why = "an untidy go.mod names modules nothing imports or misses ones something does, so the next `go mod tidy` rewrites it inside an unrelated change",
		requires = { "go" },
		compiles = true,
		check = function(t, c)
			local argv = { "go", "mod", "tidy", "-diff" }
			local r = shell.run(argv, { cwd = c.project.root, merge_stderr = true, timeout = "300s" })
			t:expect(r.code, "run `go mod tidy`:\n" .. p.ran(r, argv)):equals(0)
		end,
	},

	{
		id = "go/gofmt",
		profile = "go",
		title = "Go source is gofmt-clean",
		why = "unchecked formatting drifts until one `gofmt -w` rewrites files nobody touched, and the real change hides in that diff",
		requires = { "gofmt" },
		compiles = true,
		check = function(t, c)
			local argv = { "gofmt", "-l", "." }
			local r = shell.run(argv, { cwd = c.project.root, merge_stderr = true, timeout = "120s" })
			t:expect(r.code, p.ran(r, argv)):equals(0)
			local unformatted = {}
			for line in (r.stdout or ""):gmatch("[^\n]+") do
				local f = trim(line):gsub("^%./", "")
				if is_source(f) and not ("/" .. f):find("/testdata/", 1, true) then
					unformatted[#unformatted + 1] = f
				end
			end
			t:expect(#unformatted, "run `gofmt -w` on:\n  " .. table.concat(unformatted, "\n  ")):equals(0)
		end,
	},
}

return M

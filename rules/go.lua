-- Profile: go — a Go module at the root.

local p = require("project-standards.project")
local trim, is_source = p.trim, p.is_source

local M = {}

M.rules = {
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

-- Profile: shell — scripts, whether named *.sh or listed in `shell_files`.

local p = require("project-standards.project")
local trim = p.trim

local M = {}

--- Fails when a configured shell entry found nothing: a renamed directory must not quietly shrink
--- what is checked.
local function shell_entries_found(t, c)
	t:expect(#c.project.shell_missing, "every configured shell file is there:\n  "
		.. table.concat(c.project.shell_missing, "\n  ")):equals(0)
end

M.rules = {
	{
		id = "shell/syntax",
		profile = "shell",
		title = "every shell script parses",
		why = "a script that does not parse fails only when it runs, which for an install or a hook script is on someone else's machine",
		requires = { "bash" },
		compiles = true,
		check = function(t, c)
			shell_entries_found(t, c)
			local broken = {}
			for _, f in ipairs(c.project.shell) do
				local r = shell.run({ "bash", "-n", f }, { cwd = c.project.root, merge_stderr = true, timeout = "30s" })
				if r.code ~= 0 then
					broken[#broken + 1] = f .. ": " .. trim(r.stdout or "")
				end
			end
			t:expect(#broken, "bash -n:\n  " .. table.concat(broken, "\n  ")):equals(0)
		end,
	},

	{
		id = "shell/shellcheck",
		profile = "shell",
		title = "every shell script is shellcheck-clean",
		why = "shellcheck catches what review misses in shell (an unquoted expansion that splits a path, a `cd` whose failure is ignored), and each one is a bug that waits for the input that triggers it",
		requires = { "shellcheck" },
		compiles = true,
		check = function(t, c)
			shell_entries_found(t, c)
			local argv = { "shellcheck", "--severity=" .. c.cfg.shellcheck_severity, "--format=gcc" }
			for _, f in ipairs(c.project.shell) do
				argv[#argv + 1] = f
			end
			local r = shell.run(argv, { cwd = c.project.root, merge_stderr = true, timeout = "300s" })
			t:expect(r.code, p.ran(r, argv)):equals(0)
		end,
	},
}

return M

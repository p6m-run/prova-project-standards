-- Profile: repo

local p = require("project-standards.project")
local path = prova.path
local trim, read_or_nil = p.trim, p.read_or_nil

local M = {}

M.rules = {
	{
		id = "repo/readme",
		profile = "repo",
		title = "the repository carries a non-empty README.md",
		why = "the first question about any repository is what it is, and the answer belongs where every tool already looks",
		check = function(t, c)
			local p = path.join(c.project.root, "README.md")
			t:expect(p, "README.md at the project root"):is_file()
			t:expect(#trim(read_or_nil(p) or ""), "and it says something"):gt(0)
		end,
	},

	{
		id = "repo/gitignore",
		profile = "repo",
		title = "the repository carries a .gitignore",
		why = "without one the first careless add commits build output, and removing it later does not remove it from history",
		check = function(t, c)
			t:expect(path.join(c.project.root, ".gitignore"), ".gitignore at the project root"):is_file()
		end,
	},
}

return M

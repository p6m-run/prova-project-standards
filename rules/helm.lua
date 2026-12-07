-- Profile: helm — every chart in the project.

local p = require("project-standards.project")
local path = prova.path
local trim, read_or_nil, rel = p.trim, p.read_or_nil, p.rel

local M = {}

--- A template's name without its directory or extension: what its test file is named after.
local function stem(file)
	return (file:match("([^/]+)$"):gsub("%.[^.]+$", ""))
end

M.rules = {
	{
		id = "helm/lint",
		profile = "helm",
		title = "every chart is helm lint clean",
		why = "lint catches a chart that renders invalid or incomplete objects before an install does; a chart with dependencies needs them fetched first (`helm dependency build`)",
		requires = { "helm" },
		compiles = true,
		check = function(t, c)
			local failed = {}
			for _, dir in ipairs(c.project.charts) do
				local r = shell.run({ "helm", "lint", dir }, { cwd = c.project.root, merge_stderr = true, timeout = "120s" })
				if r.code ~= 0 then
					failed[#failed + 1] = dir .. ":\n" .. (r.stdout or "")
				end
			end
			t:expect(#failed, "helm lint:\n" .. table.concat(failed, "\n")):equals(0)
		end,
	},

	{
		id = "helm/template-tests",
		profile = "helm",
		title = "every chart template has a unit test",
		why = "a template nobody renders in a test is one whose every branch is checked only by an install; one `tests/<template>_test.yaml` per template keeps each rendering decision pinned",
		-- Tests are matched to templates by file stem alone (`configmap.yaml` by any
		-- `tests/**/configmap_test.yaml`), not by directory: templates/a/x.yaml and templates/b/x.yaml
		-- are both satisfied by one x_test.yaml. Wrapper charts keep templates flat, so the simpler
		-- match is deliberate; a chart that nests same-named templates should name them apart.
		check = function(t, c)
			local untested = {}
			for _, dir in ipairs(c.project.charts) do
				local tested = {}
				for _, p in ipairs(fs.glob(path.join(c.project.root, dir), "tests/**/*_test.yaml")) do
					tested[(p:match("([^/]+)_test%.yaml$"))] = true
				end
				for _, p in ipairs(fs.glob(path.join(c.project.root, dir), "templates/**/*")) do
					local name = p:match("([^/]+)$")
					local is_template = name:match("%.ya?ml$") or name:match("%.tpl$")
					if is_template and not name:match("^_") and not tested[stem(p)] then
						local tests = dir == "." and "tests" or (dir .. "/tests")
						untested[#untested + 1] = ("%s has no %s/%s_test.yaml"):format((rel(c.project.root, p):gsub("^%./", "")), tests, stem(p))
					end
				end
			end
			table.sort(untested)
			t:expect(#untested, "add a helm-unittest suite for:\n  " .. table.concat(untested, "\n  ")):equals(0)
		end,
	},

	{
		id = "helm/tests-not-packaged",
		profile = "helm",
		title = "chart unit tests stay out of the package",
		why = "`helm package` ships everything `.helmignore` does not name, so without `tests/` there every published chart carries its own test suite to every cluster that installs it",
		check = function(t, c)
			local shipped = {}
			for _, dir in ipairs(c.project.charts) do
				if fs.exists(path.join(c.project.root, dir, "tests")) then
					local ignored = false
					for line in ((read_or_nil(path.join(c.project.root, dir, ".helmignore")) or "") .. "\n"):gmatch("(.-)\n") do
						ignored = ignored or trim(line):match("^/?tests/?%*?$") ~= nil
					end
					if not ignored then
						shipped[#shipped + 1] = dir .. "/.helmignore"
					end
				end
			end
			t:expect(#shipped, "add `tests/` to:\n  " .. table.concat(shipped, "\n  ")):equals(0)
		end,
	},

	{
		id = "helm/dependencies-locked",
		profile = "helm",
		title = "a chart with dependencies commits its Chart.lock",
		why = "without the lock, `helm dependency build` resolves each range afresh, so two builds of one commit can package different subcharts",
		check = function(t, c)
			local unlocked = {}
			for _, dir in ipairs(c.project.charts) do
				local ok, chart = pcall(yaml.decode, read_or_nil(path.join(c.project.root, dir, "Chart.yaml")) or "")
				local deps = ok and type(chart) == "table" and chart.dependencies
				if type(deps) == "table" and #deps > 0 and not fs.exists(path.join(c.project.root, dir, "Chart.lock")) then
					unlocked[#unlocked + 1] = dir .. "/Chart.lock"
				end
			end
			t:expect(#unlocked, "run `helm dependency update` and commit:\n  " .. table.concat(unlocked, "\n  ")):equals(0)
		end,
	},

	{
		id = "helm/ignores-packages",
		profile = "helm",
		title = "packaged chart archives are ignored",
		why = "`helm package` writes a `.tgz` beside the chart, and one careless add commits a build artifact that goes stale on the next version bump",
		check = function(t, c)
			local covered = false
			for line in ((c.project.gitignore or "") .. "\n"):gmatch("(.-)\n") do
				local l = trim(line)
				covered = covered or l == "*.tgz" or l == "/*.tgz" or l == "**/*.tgz"
			end
			t:expect(covered, ".gitignore has a line `*.tgz` (or `/*.tgz`, `**/*.tgz`)"):is_true()
		end,
	},
}

return M

-- project-standards.project — what the rules read about a project, gathered once per check, and
-- the helpers the rule files share.

local path = prova.path

local M = {}

-- ── Reading the project ─────────────────────────────────────────────────────────────────────────

local function trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function read_or_nil(p)
	if not fs.exists(p) then
		return nil
	end
	local ok, s = pcall(fs.read, p)
	return ok and s or nil
end

local function decode_toml(text)
	if not text then
		return nil
	end
	local ok, decoded = pcall(toml.decode, text)
	return ok and decoded or nil
end

--- A literal string, safe to splice into a Lua pattern (`-` is a quantifier there, not a hyphen).
local function literal(s)
	return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%1"))
end

local function rel(root, p)
	return (p:gsub("^" .. literal(root) .. "/?", ""))
end

--- Build output and vendored trees no rule judges.
local NOT_SOURCE = { "/target/", "/.git/", "/.jj/", "/node_modules/", "/vendor/", "/.prova/var/" }

local GLOB_CHARS = "[%*%?%[]"

local function is_source(relpath)
	for _, fragment in ipairs(NOT_SOURCE) do
		if ("/" .. relpath):find(fragment, 1, true) then
			return false
		end
	end
	return true
end

--- `a < b`, comparing dotted numeric versions component-wise ("0.30" equals "0.30.0").
local function version_lt(a, b)
	local function parts(v)
		local out = {}
		for n in tostring(v):gmatch("%d+") do
			out[#out + 1] = tonumber(n)
		end
		return out
	end
	local pa, pb = parts(a), parts(b)
	for i = 1, math.max(#pa, #pb) do
		local x, y = pa[i] or 0, pb[i] or 0
		if x ~= y then
			return x < y
		end
	end
	return false
end
M.version_lt = version_lt

--- The four places prova accepts a manifest, in discovery's order.
local MANIFEST_LOCATIONS = { "prova.toml", ".prova.toml", "prova/prova.toml", ".prova/prova.toml" }

local function find_manifest(root)
	for _, r in ipairs(MANIFEST_LOCATIONS) do
		local p = path.join(root, r)
		if fs.exists(p) then
			return r, decode_toml(read_or_nil(p))
		end
	end
	return nil, nil
end

--- Every crate manifest in the project: the root's own `[package]`, plus each workspace member
--- (globs expanded). `{ rel, toml }` per crate, sorted.
local function crate_manifests(root, cargo)
	local out, seen = {}, {}
	local function add(p)
		if not seen[p] then
			seen[p] = true
			local m = decode_toml(read_or_nil(p))
			if m and m.package then
				out[#out + 1] = { rel = rel(root, p), toml = m }
			end
		end
	end
	if cargo and cargo.package then
		add(path.join(root, "Cargo.toml"))
	end
	local ws = cargo and cargo.workspace
	for _, member in ipairs(ws and ws.members or {}) do
		for _, p in ipairs(fs.glob(root, member .. "/Cargo.toml")) do
			add(p)
		end
	end
	table.sort(out, function(a, b)
		return a.rel < b.rel
	end)
	return out
end

--- Chart directories in the project, project-relative and sorted: a `Chart.yaml` at the root or up
--- to three directories down, leaving out a chart's own subcharts (`<chart>/charts/<name>`), which
--- `helm lint` judges with their parent.
function M.charts(root)
	local found, seen = {}, {}
	for _, pattern in ipairs({ "Chart.yaml", "*/Chart.yaml", "*/*/Chart.yaml", "*/*/*/Chart.yaml" }) do
		for _, p in ipairs(fs.glob(root, pattern)) do
			local dir = path.dirname(rel(root, p))
			if dir == "" then
				dir = "."
			end
			local parent = dir:match("^(.*)/charts/[^/]+$") or (dir:match("^charts/[^/]+$") and ".")
			local subchart = parent and fs.exists(path.join(root, parent, "Chart.yaml"))
			if is_source(dir .. "/") and not subchart and not seen[dir] then
				seen[dir] = true
				found[#found + 1] = dir
			end
		end
	end
	table.sort(found)
	return found
end

--- The shells a script may name in its shebang and ShellCheck can judge.
local SHELLS = { sh = true, bash = true, dash = true, ksh = true }

--- The shell a file's first line runs (`#!/bin/sh`, `#!/usr/bin/env bash`, `#!/usr/bin/env -S bash -e`),
--- or nil.
local function shebang_shell(text)
	local line = (text or ""):match("^#!([^\n]*)")
	if not line then
		return nil
	end
	local words = {}
	for w in line:gmatch("%S+") do
		words[#words + 1] = w
	end
	local name = words[1] and words[1]:match("[^/]+$")
	if name == "env" then
		name = nil
		for i = 2, #words do
			if not words[i]:match("^%-") then
				name = words[i]
				break
			end
		end
	end
	return name and SHELLS[name] and name or nil
end

--- Every file in the project, project-relative. A walk of the tree rather than `git ls-files`:
--- the check runs while prova collects tests, where no process may run.
local function candidate_files(root)
	local out = {}
	for _, p in ipairs(fs.glob(root, "**/*")) do
		out[#out + 1] = rel(root, p)
	end
	return out
end

--- The shell scripts to judge: every `*.sh`, and every file with no extension whose shebang runs
--- sh, bash, dash or ksh, outside build output; plus what `configured` names (paths, or globs).
--- Returns the files, project-relative and sorted, and the configured entries that found nothing.
---@return string[] files, string[] missing
function M.shell_files(root, configured)
	root = path.normalize(root)
	local files, seen, missing = {}, {}, {}
	local function add(p)
		local r = rel(root, p)
		if is_source(r) and not seen[r] then
			seen[r] = true
			files[#files + 1] = r
		end
	end
	for _, r in ipairs(candidate_files(root)) do
		local name = r:match("[^/]+$") or r
		local p = path.join(root, r)
		if is_source(r) then
			if name:match("%.sh$") then
				add(p)
			elseif not name:find(".", 1, true) and shebang_shell(read_or_nil(p)) then
				add(p)
			end
		end
	end
	for _, entry in ipairs(configured or {}) do
		if entry:find(GLOB_CHARS) then
			local matched = fs.glob(root, entry)
			if #matched == 0 then
				missing[#missing + 1] = entry .. " (a glob that matches nothing)"
			end
			for _, p in ipairs(matched) do
				add(p)
			end
		elseif fs.exists(path.join(root, entry)) then
			add(path.join(root, entry))
		else
			missing[#missing + 1] = entry .. " (not found)"
		end
	end
	table.sort(files)
	return files, missing
end

--- Everything the rules read, gathered once per check. `opts` carries what describes the project:
--- `goos` and `shell_files`.
---@param root string|nil
---@param opts table|nil
function M.project(root, opts)
	opts = opts or {}
	root = path.normalize(root or prova.root)
	local cargo = decode_toml(read_or_nil(path.join(root, "Cargo.toml")))
	local manifest_rel, manifest = find_manifest(root)
	local shell, shell_missing = M.shell_files(root, opts.shell_files)
	return {
		root = root,
		cargo = cargo,
		crates = crate_manifests(root, cargo),
		manifest_rel = manifest_rel,
		manifest = manifest,
		gitignore = read_or_nil(path.join(root, ".gitignore")),
		goos = opts.goos,
		shell = shell,
		shell_missing = shell_missing,
		charts = M.charts(root),
	}
end


--- The directories the manifest names as proof directories.
local function proof_dirs(project)
	local run = project.manifest and project.manifest.run or {}
	local dirs = run.proofs
	return type(dirs) == "table" and dirs or { "proofs" }
end

--- Proof-directory files matching `suffix`, project-relative and sorted. Bounded to
--- `<dir>/`, `*/<dir>/` and `*/*/<dir>/` rather than any depth: an unbounded walk crosses
--- `target/` and costs seconds on a real workspace.
function M.proof_files(project, suffix)
	local found, seen = {}, {}
	for _, dir in ipairs(proof_dirs(project)) do
		local patterns = dir == "." and { "*" .. suffix }
			or { dir .. "/**/*" .. suffix, "*/" .. dir .. "/**/*" .. suffix, "*/*/" .. dir .. "/**/*" .. suffix }
		for _, pattern in ipairs(patterns) do
			for _, p in ipairs(fs.glob(project.root, pattern)) do
				local r = rel(project.root, p)
				if is_source(r) and not seen[r] then
					seen[r] = true
					found[#found + 1] = r
				end
			end
		end
	end
	table.sort(found)
	return found
end

--- Fails unless the manifest declares each of `legs` as a profile: the one body of every
--- language's quality-legs rule, so `prova run quality` means the same thing in every repository.
function M.expect_quality_legs(t, project, legs)
	local m = project.manifest
	if not m then
		return M.no_manifest(t)
	end
	local profiles = m.profiles or {}
	t:expect_all(function()
		for _, leg in ipairs(legs) do
			t:expect(profiles[leg] ~= nil, ("[profiles.%s] is declared"):format(leg)):is_true()
		end
	end)
end

--- A proof file's code with Lua comment lines and all whitespace removed, so a rule can look for
--- an argv literal such as `"cargo","clippy"` without being fooled by a commented-out gate.
function M.flat_code(project, f)
	local code = {}
	for line in ((read_or_nil(path.join(project.root, f)) or "") .. "\n"):gmatch("(.-)\n") do
		if not line:match("^%s*%-%-") then
			code[#code + 1] = line
		end
	end
	return (table.concat(code, "\n"):gsub("%s+", ""))
end

--- A rule's skip when the project has no manifest to judge.
function M.no_manifest(t)
	return t:skip("no prova manifest yet — see prova-suite/manifest")
end

--- A tool's run, as a rule judges it: the command line and everything it printed.
function M.ran(r, argv)
	return table.concat(argv, " ") .. "\n" .. (r.stdout or "")
end

M.trim, M.read_or_nil, M.decode_toml, M.literal, M.rel, M.is_source = trim, read_or_nil, decode_toml, literal, rel, is_source
M.find_manifest = find_manifest

return M

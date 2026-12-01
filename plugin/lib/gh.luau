--!nonstrict
-- Runs the GitHub CLI off the worker thread. `gh` keeps the token, so the
-- plugin never sees one.

local util = require("./util")

local M = {}

local TIMEOUT_MS = 60 * 1000

-- `gh` by name first, then where package managers put it: a daemon started by
-- launchd or systemd often has a PATH without those directories.
local CANDIDATES = {
	"gh",
	"/opt/homebrew/bin/gh",
	"/usr/local/bin/gh",
	"/home/linuxbrew/.linuxbrew/bin/gh",
	"/usr/bin/gh",
}

local ENV = {
	GH_PROMPT_DISABLED = "1",
	GH_NO_UPDATE_NOTIFIER = "1",
	GH_SPINNER_DISABLED = "1",
	NO_COLOR = "1",
	CLICOLOR = "0",
	GH_PAGER = "",
	PAGER = "cat",
}

M.INSTALL_URL = "https://cli.github.com"

-- Why a run failed: `missing` (no gh), `auth` (not signed in) or `failed`.
export type Problem = { kind: string, text: string, detail: string? }

local function problem_of(result: any): Problem
	if result.timed_out then
		return { kind = "failed", text = "gh did not answer within a minute." }
	end
	local err = util.trim(result.stderr or "")
	local auth = result.status == 4
		or string.find(err, "gh auth login", 1, true) ~= nil
		or string.find(err, "HTTP 401", 1, true) ~= nil
	if auth then
		return { kind = "auth", text = "The GitHub CLI is not signed in.", detail = util.first_lines(err, 3) }
	end
	local first = util.first_lines(err, 1)
	if first == "" then
		first = "gh exited with status " .. tostring(result.status) .. "."
	end
	return { kind = "failed", text = first, detail = if err ~= first then util.first_lines(err, 10) else nil }
end

-- Runs `gh args…`; `done(stdout, problem)` gets the output, or a problem when
-- it failed. `opts` takes `stdin` and `cwd`.
function M.run(args: { string }, opts: any, done: (string?, Problem?) -> ())
	local last = "gh is not on this machine's PATH"
	for _, gh in CANDIDATES do
		if gh == "gh" or tern.fs.exists(gh) then
			local argv = { gh }
			for _, a in args do
				table.insert(argv, a)
			end
			local popts: any = { timeout_ms = TIMEOUT_MS, env = ENV }
			if opts and opts.stdin then
				popts.stdin = opts.stdin
			end
			if opts and opts.cwd then
				popts.cwd = opts.cwd
			end
			local ok, err = pcall(function()
				tern.process.run(argv, popts, function(result, _)
					if result.status == 0 then
						done(result.stdout, nil)
					else
						done(nil, problem_of(result))
					end
				end)
			end)
			if ok then
				return
			end
			last = tostring(err)
		end
	end
	done(nil, { kind = "missing", text = "Tern could not start the GitHub CLI.", detail = last })
end

-- As `run`, decoding stdout as JSON.
function M.json(args: { string }, opts: any, done: (any, Problem?) -> ())
	M.run(args, opts, function(out, problem)
		if problem then
			done(nil, problem)
			return
		end
		local ok, data = pcall(tern.json.decode, out or "")
		if not ok then
			done(nil, {
				kind = "failed",
				text = "gh printed something other than JSON.",
				detail = util.first_lines(out or "", 4),
			})
			return
		end
		done(data, nil)
	end)
end

-- Runs a GraphQL query; `vars` are strings (`-f`) unless numbers or
-- booleans (`-F`). `done` gets the `data` object.
function M.graphql(query: string, vars: { [string]: any }, done: (any, Problem?) -> ())
	local args = { "api", "graphql", "-f", "query=" .. query }
	for k, v in vars do
		if v ~= nil then
			table.insert(args, if type(v) == "string" then "-f" else "-F")
			table.insert(args, k .. "=" .. tostring(v))
		end
	end
	M.json(args, nil, function(data, problem)
		if problem then
			return done(nil, problem)
		end
		if type(data) ~= "table" or type(data.data) ~= "table" then
			local message = "GitHub answered without data."
			if type(data) == "table" and type(data.errors) == "table" and type(data.errors[1]) == "table" then
				message = util.str(data.errors[1].message)
			end
			return done(nil, { kind = "failed", text = message })
		end
		done(data.data, nil)
	end)
end

return M

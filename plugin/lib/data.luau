--!nonstrict
-- What the views show, read from `gh` and reduced to plain records.

local gh = require("./gh")
local util = require("./util")

local M = {}

local str, login, epoch = util.str, util.login, util.epoch

local function list(v: any): { any }
	if type(v) == "table" then
		return v
	end
	return {}
end

-- One check of a status rollup: CheckRun or StatusContext.
export type Check = {
	name: string,
	workflow: string,
	state: string, -- "pass" | "fail" | "pending" | "skip"
	url: string,
	started: number?,
	finished: number?,
}

local FAIL = { FAILURE = true, TIMED_OUT = true, CANCELLED = true, ACTION_REQUIRED = true, STARTUP_FAILURE = true, ERROR = true }
local SKIP = { SKIPPED = true, NEUTRAL = true, STALE = true }

local function check_of(c: any): Check
	if c.__typename == "StatusContext" then
		local s = str(c.state)
		return {
			name = str(c.context),
			workflow = "",
			state = if s == "SUCCESS" then "pass" elseif FAIL[s] then "fail" else "pending",
			url = str(c.targetUrl),
			started = epoch(c.startedAt or c.createdAt),
			finished = nil,
		}
	end
	local status, conclusion = str(c.status), str(c.conclusion)
	local state = "pending"
	if status == "COMPLETED" then
		state = if FAIL[conclusion] then "fail" elseif SKIP[conclusion] then "skip" else "pass"
	end
	return {
		name = str(c.name),
		workflow = str(c.workflowName),
		state = state,
		url = str(c.detailsUrl),
		started = epoch(c.startedAt),
		finished = epoch(c.completedAt),
	}
end

function M.checks(rollup: any): { Check }
	local out = {}
	for _, c in list(rollup) do
		if type(c) == "table" then
			table.insert(out, check_of(c))
		end
	end
	local order = { fail = 1, pending = 2, pass = 3, skip = 4 }
	table.sort(out, function(a, b)
		if a.state ~= b.state then
			return order[a.state] < order[b.state]
		end
		return a.name < b.name
	end)
	return out
end

-- The checks summed up: "fail", "pending", "pass" or "" (none), and counts.
function M.ci(checks: { Check }): (string, { [string]: number })
	local n = { pass = 0, fail = 0, pending = 0, skip = 0 }
	for _, c in checks do
		n[c.state] += 1
	end
	if n.fail > 0 then
		return "fail", n
	elseif n.pending > 0 then
		return "pending", n
	elseif n.pass > 0 then
		return "pass", n
	end
	return "", n
end

local function labels(v: any): { string }
	local out = {}
	for _, l in list(v) do
		if type(l) == "table" and type(l.name) == "string" then
			table.insert(out, l.name)
		end
	end
	return out
end

-- The repository of the folder `cwd`, as OWNER/NAME.
function M.repo_of(cwd: string, done: (string?, any) -> ())
	gh.json({ "repo", "view", "--json", "nameWithOwner" }, { cwd = cwd }, function(data, problem)
		if problem then
			done(nil, problem)
		elseif type(data) == "table" and type(data.nameWithOwner) == "string" then
			done(data.nameWithOwner, nil)
		else
			done(nil, { kind = "failed", text = "gh did not name a repository." })
		end
	end)
end

-- Pull requests -------------------------------------------------------------

-- The check rollup costs GitHub about 0.1 s a pull request, so only open
-- ones (where checks still matter) ask for it.
local PR_LIST = "number,title,author,isDraft,headRefName,baseRefName,updatedAt,reviewDecision,state,url,labels"

local function pr_row(p: any): any
	local checks = M.checks(p.statusCheckRollup)
	local ci = M.ci(checks)
	return {
		id = tostring(p.number),
		number = p.number,
		title = str(p.title),
		author = login(p.author),
		draft = p.isDraft == true,
		head = str(p.headRefName),
		base = str(p.baseRefName),
		updated = epoch(p.updatedAt),
		review = str(p.reviewDecision),
		state = str(p.state),
		ci = ci,
		url = str(p.url),
		labels = labels(p.labels),
	}
end

function M.pulls(repo: string, filter: string, done: (any, any) -> ())
	gh.json(
		{ "pr", "list", "-R", repo, "--state", filter, "--limit", "100", "--json", if filter == "open" then PR_LIST .. ",statusCheckRollup" else PR_LIST },
		nil,
		function(data, problem)
			if problem then
				return done(nil, problem)
			end
			local rows = {}
			for _, p in list(data) do
				table.insert(rows, pr_row(p))
			end
			done(rows, nil)
		end
	)
end

local PR_VIEW = "number,title,body,author,state,isDraft,headRefName,baseRefName,mergeable,mergeStateStatus,"
	.. "reviewDecision,reviews,comments,statusCheckRollup,files,additions,deletions,changedFiles,url,"
	.. "createdAt,updatedAt,labels,assignees,reviewRequests,commits"

function M.pull(repo: string, number: number, done: (any, any) -> ())
	gh.json({ "pr", "view", tostring(number), "-R", repo, "--json", PR_VIEW }, nil, function(p, problem)
		if problem then
			return done(nil, problem)
		end
		local timeline = {}
		for _, c in list(p.comments) do
			table.insert(timeline, {
				id = str(c.id),
				author = login(c.author),
				body = str(c.body),
				time = epoch(c.createdAt),
				kind = "comment",
			})
		end
		for _, r in list(p.reviews) do
			local state = str(r.state)
			if str(r.body) ~= "" or state ~= "COMMENTED" then
				table.insert(timeline, {
					id = str(r.id),
					author = login(r.author),
					body = str(r.body),
					time = epoch(r.submittedAt),
					kind = "review",
					state = state,
				})
			end
		end
		table.sort(timeline, function(a, b)
			return (a.time or 0) < (b.time or 0)
		end)
		local files = {}
		for _, f in list(p.files) do
			table.insert(files, {
				id = str(f.path),
				path = str(f.path),
				additions = tonumber(f.additions) or 0,
				deletions = tonumber(f.deletions) or 0,
				change = string.lower(str(f.changeType)),
			})
		end
		local requested = {}
		for _, r in list(p.reviewRequests) do
			if type(r) == "table" then
				table.insert(requested, str(r.login or r.name or r.slug))
			end
		end
		local checks = M.checks(p.statusCheckRollup)
		done({
			kind = "pr",
			repo = repo,
			number = p.number,
			title = str(p.title),
			body = str(p.body),
			author = login(p.author),
			state = str(p.state),
			draft = p.isDraft == true,
			head = str(p.headRefName),
			base = str(p.baseRefName),
			mergeable = str(p.mergeable),
			merge_state = str(p.mergeStateStatus),
			review = str(p.reviewDecision),
			additions = tonumber(p.additions) or 0,
			deletions = tonumber(p.deletions) or 0,
			commits = #list(p.commits),
			url = str(p.url),
			created = epoch(p.createdAt),
			updated = epoch(p.updatedAt),
			labels = labels(p.labels),
			requested = requested,
			timeline = timeline,
			files = files,
			checks = checks,
		}, nil)
	end)
end

-- The pull request's diff split by file: { [path] = diff text }.
function M.diff(repo: string, number: number, done: (any, any) -> ())
	gh.run({ "pr", "diff", tostring(number), "-R", repo, "--color", "never" }, nil, function(out, problem)
		if problem then
			return done(nil, problem)
		end
		local files = {}
		local path, chunk = nil, {}
		local function flush()
			if path then
				files[path] = table.concat(chunk, "\n")
			end
		end
		for _, line in string.split(out or "", "\n") do
			local b = string.match(line, "^diff %-%-git a/.- b/(.+)$")
			if b then
				flush()
				path, chunk = b, {}
			end
			table.insert(chunk, line)
		end
		flush()
		done(files, nil)
	end)
end

-- Issues --------------------------------------------------------------------

function M.issues(repo: string, filter: string, done: (any, any) -> ())
	gh.json({
		"issue", "list", "-R", repo, "--state", filter, "--limit", "100",
		"--json", "number,title,author,labels,updatedAt,state,url,assignees",
	}, nil, function(data, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, i in list(data) do
			table.insert(rows, {
				id = tostring(i.number),
				number = i.number,
				title = str(i.title),
				author = login(i.author),
				labels = labels(i.labels),
				updated = epoch(i.updatedAt),
				state = str(i.state),
				url = str(i.url),
			})
		end
		done(rows, nil)
	end)
end

function M.issue(repo: string, number: number, done: (any, any) -> ())
	gh.json({
		"issue", "view", tostring(number), "-R", repo,
		"--json", "number,title,body,author,state,stateReason,labels,assignees,comments,createdAt,updatedAt,url",
	}, nil, function(i, problem)
		if problem then
			return done(nil, problem)
		end
		local timeline = {}
		for _, c in list(i.comments) do
			table.insert(timeline, {
				id = str(c.id),
				author = login(c.author),
				body = str(c.body),
				time = epoch(c.createdAt),
				kind = "comment",
			})
		end
		local assignees = {}
		for _, a in list(i.assignees) do
			table.insert(assignees, login(a))
		end
		done({
			kind = "issue",
			repo = repo,
			number = i.number,
			title = str(i.title),
			body = str(i.body),
			author = login(i.author),
			state = str(i.state),
			reason = str(i.stateReason),
			labels = labels(i.labels),
			assignees = assignees,
			created = epoch(i.createdAt),
			updated = epoch(i.updatedAt),
			url = str(i.url),
			timeline = timeline,
		}, nil)
	end)
end

-- Actions -------------------------------------------------------------------

local function run_state(status: string, conclusion: string): string
	status, conclusion = string.lower(status), string.lower(conclusion)
	if status ~= "completed" then
		return if status == "queued" or status == "waiting" or status == "pending" or status == "requested"
			then "queued"
			else "running"
	end
	if conclusion == "success" then
		return "pass"
	elseif conclusion == "skipped" or conclusion == "neutral" then
		return "skip"
	elseif conclusion == "cancelled" then
		return "cancelled"
	end
	return "fail"
end
M.run_state = run_state

function M.runs(repo: string, filter: string, done: (any, any) -> ())
	local args = {
		"run", "list", "-R", repo, "--limit", "60",
		"--json", "databaseId,displayTitle,workflowName,status,conclusion,headBranch,event,createdAt,updatedAt,number,url",
	}
	if filter == "failed" then
		table.insert(args, "--status")
		table.insert(args, "failure")
	elseif filter == "active" then
		table.insert(args, "--status")
		table.insert(args, "in_progress")
	end
	gh.json(args, nil, function(data, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, r in list(data) do
			local created, updated = epoch(r.createdAt), epoch(r.updatedAt)
			table.insert(rows, {
				id = tostring(r.databaseId),
				run = r.databaseId,
				title = str(r.displayTitle),
				workflow = str(r.workflowName),
				state = run_state(str(r.status), str(r.conclusion)),
				branch = str(r.headBranch),
				event = str(r.event),
				number = r.number,
				created = created,
				took = if created and updated then updated - created else nil,
				url = str(r.url),
			})
		end
		done(rows, nil)
	end)
end

function M.run(repo: string, id: string, done: (any, any) -> ())
	gh.json({
		"run", "view", id, "-R", repo,
		"--json", "databaseId,displayTitle,workflowName,status,conclusion,headBranch,headSha,event,createdAt,updatedAt,number,url,jobs,attempt",
	}, nil, function(r, problem)
		if problem then
			return done(nil, problem)
		end
		local jobs = {}
		for _, j in list(r.jobs) do
			local steps = {}
			for _, s in list(j.steps) do
				local a, b = epoch(s.startedAt), epoch(s.completedAt)
				table.insert(steps, {
					name = str(s.name),
					number = s.number,
					state = run_state(str(s.status), str(s.conclusion)),
					took = if a and b then b - a else nil,
				})
			end
			local a, b = epoch(j.startedAt), epoch(j.completedAt)
			table.insert(jobs, {
				id = tostring(j.databaseId),
				name = str(j.name),
				state = run_state(str(j.status), str(j.conclusion)),
				took = if a and b then b - a else nil,
				started = a,
				url = str(j.url),
				steps = steps,
			})
		end
		local order = { fail = 1, running = 2, queued = 3, cancelled = 4, pass = 5, skip = 6 }
		table.sort(jobs, function(x, y)
			if x.state ~= y.state then
				return (order[x.state] or 9) < (order[y.state] or 9)
			end
			return x.name < y.name
		end)
		local created, updated = epoch(r.createdAt), epoch(r.updatedAt)
		done({
			kind = "run",
			repo = repo,
			id = tostring(r.databaseId),
			title = str(r.displayTitle),
			workflow = str(r.workflowName),
			state = run_state(str(r.status), str(r.conclusion)),
			branch = str(r.headBranch),
			sha = string.sub(str(r.headSha), 1, 7),
			event = str(r.event),
			number = r.number,
			attempt = r.attempt,
			created = created,
			took = if created and updated then updated - created else nil,
			url = str(r.url),
			jobs = jobs,
		}, nil)
	end)
end

-- The job's log: its failed steps when `failed`, else all of it. Lines lose
-- the job name gh puts first; the step name stays.
function M.job_log(repo: string, job: string, failed: boolean, done: (any, any) -> ())
	local args = { "run", "view", "-R", repo, "--job", job, if failed then "--log-failed" else "--log" }
	gh.run(args, nil, function(out, problem)
		if problem then
			return done(nil, problem)
		end
		local lines = {}
		for _, line in string.split(out or "", "\n") do
			local step, rest = string.match(line, "^[^\t]*\t([^\t]*)\t(.*)$")
			if step then
				-- Drop the BOM and timestamp GitHub puts before a line; its logs
				-- spell ESC as the two characters `^[`.
				rest = string.gsub(rest, "^\239\187\191", "")
				rest = string.gsub(rest, "^%d%d%d%d%-%d%d%-%d%dT[%d:%.]+Z ", "")
				rest = string.gsub(rest, "%^%[%[", "\27[")
				table.insert(lines, rest)
			elseif line ~= "" then
				table.insert(lines, line)
			end
		end
		done(table.concat(lines, "\n"), nil)
	end)
end

-- Inbox ---------------------------------------------------------------------

-- The web page of a notification's subject, from its API url.
local function html_url(api: string, repo: string, kind: string): string
	if api == "" then
		if kind == "CheckSuite" then
			return "https://github.com/" .. repo .. "/actions"
		end
		return "https://github.com/" .. repo
	end
	local url = string.gsub(api, "^https://api%.github%.com/repos/", "https://github.com/")
	url = string.gsub(url, "/pulls/(%d+)$", "/pull/%1")
	url = string.gsub(url, "/commits/", "/commit/")
	return url
end

function M.notifications(all: boolean, done: (any, any) -> ())
	local path = "notifications?per_page=50" .. (if all then "&all=true" else "")
	gh.json({ "api", path }, nil, function(data, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, n in list(data) do
			local subject = if type(n.subject) == "table" then n.subject else {}
			local repo = if type(n.repository) == "table" then str(n.repository.full_name) else ""
			local api = str(subject.url)
			local kind = str(subject.type)
			table.insert(rows, {
				id = str(n.id),
				thread = str(n.id),
				repo = repo,
				kind = kind,
				title = str(subject.title),
				reason = string.gsub(str(n.reason), "_", " "),
				unread = n.unread == true,
				updated = epoch(n.updated_at),
				number = tonumber(string.match(api, "/(%d+)$")),
				url = html_url(api, repo, kind),
			})
		end
		done(rows, nil)
	end)
end

-- Open pull requests by a search qualifier (`--review-requested=@me`, `--author=@me`).
function M.search_prs(qualifier: string, done: (any, any) -> ())
	gh.json({
		"search", "prs", qualifier, "--state=open", "--limit=100",
		"--json=number,title,url,repository,author,updatedAt,isDraft",
	}, nil, function(data, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, p in list(data) do
			local repo = if type(p.repository) == "table" then str(p.repository.nameWithOwner) else ""
			table.insert(rows, {
				id = repo .. "#" .. tostring(p.number),
				repo = repo,
				kind = "PullRequest",
				title = str(p.title),
				reason = login(p.author),
				unread = false,
				draft = p.isDraft == true,
				updated = epoch(p.updatedAt),
				number = p.number,
				url = str(p.url),
			})
		end
		table.sort(rows, function(a, b)
			return (a.updated or 0) > (b.updated or 0)
		end)
		done(rows, nil)
	end)
end

function M.mark_read(thread: string, done: (any, any) -> ())
	gh.run({ "api", "-X", "PATCH", "notifications/threads/" .. thread }, nil, done)
end

function M.mark_all_read(done: (any, any) -> ())
	gh.run({ "api", "-X", "PUT", "notifications", "-F", "read=true" }, nil, done)
end

return M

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

local function nodes(v: any): { any }
	if type(v) == "table" then
		return list(v.nodes)
	end
	return {}
end

local function count(v: any): number
	if type(v) == "table" then
		return tonumber(v.totalCount) or tonumber(v.issueCount) or 0
	end
	return 0
end

local function split_repo(repo: string): (string, string)
	local owner, name = string.match(repo, "^([^/]+)/(.+)$")
	return owner or repo, name or ""
end

local function labels(v: any): { any }
	local out = {}
	for _, l in nodes(v) do
		if type(l) == "table" and type(l.name) == "string" then
			table.insert(out, { name = l.name, color = str(l.color) })
		end
	end
	if #out == 0 then
		for _, l in list(v) do
			if type(l) == "table" and type(l.name) == "string" then
				table.insert(out, { name = l.name, color = str(l.color) })
			end
		end
	end
	return out
end

-- Checks ----------------------------------------------------------------------

-- One check of a status rollup: CheckRun or StatusContext, with `state` one
-- of "pass", "fail", "pending", "skip".
local FAIL = { FAILURE = true, TIMED_OUT = true, CANCELLED = true, ACTION_REQUIRED = true, STARTUP_FAILURE = true, ERROR = true }
local SKIP = { SKIPPED = true, NEUTRAL = true, STALE = true }

local function check_of(c: any): any
	if c.__typename == "StatusContext" then
		local s = str(c.state)
		return {
			name = str(c.context),
			workflow = "",
			state = if s == "SUCCESS" then "pass" elseif FAIL[s] then "fail" else "pending",
			url = str(c.targetUrl),
			started = epoch(c.startedAt or c.createdAt),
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

function M.checks(rollup: any): { any }
	local out = {}
	for _, c in list(rollup) do
		if type(c) == "table" then
			local check = check_of(c)
			check.id = tostring(#out + 1)
			table.insert(out, check)
		end
	end
	return out
end

-- The checks summed up: "fail", "pending", "pass" or "" (none), and counts.
function M.ci(checks: { any }): (string, { [string]: number })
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

-- A rollup's overall state (`SUCCESS`, `FAILURE`, …) as "pass", "fail", "pending" or "".
local function rollup_state(s: string): string
	if s == "SUCCESS" then
		return "pass"
	elseif s == "FAILURE" or s == "ERROR" then
		return "fail"
	elseif s == "PENDING" or s == "EXPECTED" then
		return "pending"
	end
	return ""
end

-- Repository ------------------------------------------------------------------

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

local TREE_FIELDS = "entries { name type path object { ... on Blob { byteSize isBinary } } }"

-- Directories first, then files, each by name ignoring case, as GitHub lists them.
local function entries_of(tree: any): { any }
	local out = {}
	if type(tree) ~= "table" then
		return out
	end
	for _, e in list(tree.entries) do
		local kind = str(e.type)
		table.insert(out, {
			id = str(e.path),
			name = str(e.name),
			path = str(e.path),
			dir = kind == "tree",
			submodule = kind == "commit",
			size = if type(e.object) == "table" then tonumber(e.object.byteSize) else nil,
		})
	end
	table.sort(out, function(a, b)
		if a.dir ~= b.dir then
			return a.dir
		end
		return string.lower(a.name) < string.lower(b.name)
	end)
	return out
end

local REPO_QUERY = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    nameWithOwner description homepageUrl stargazerCount forkCount viewerHasStarred isPrivate isArchived isFork url
    parent { nameWithOwner }
    watchers { totalCount }
    licenseInfo { spdxId name }
    repositoryTopics(first: 20) { nodes { topic { name } } }
    defaultBranchRef { name }
    issues(states: OPEN) { totalCount }
    pullRequests(states: OPEN) { totalCount }
    branches: refs(refPrefix: "refs/heads/", first: 100, orderBy: {field: TAG_COMMIT_DATE, direction: DESC}) { totalCount nodes { name } }
    tags: refs(refPrefix: "refs/tags/", first: 0) { totalCount }
    releases(first: 1, orderBy: {field: CREATED_AT, direction: DESC}) { totalCount nodes { name tagName createdAt } }
  }
}]]

-- The repository's header facts, counts and branches.
function M.repo(repo: string, done: (any, any) -> ())
	local owner, name = split_repo(repo)
	gh.graphql(REPO_QUERY, { owner = owner, name = name }, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local r = d.repository
		if type(r) ~= "table" then
			return done(nil, { kind = "failed", text = "Could not find " .. repo .. "." })
		end
		local topics = {}
		for _, t in nodes(r.repositoryTopics) do
			if type(t.topic) == "table" then
				table.insert(topics, str(t.topic.name))
			end
		end
		local branches = {}
		for _, b in nodes(r.branches) do
			table.insert(branches, str(b.name))
		end
		local default = if type(r.defaultBranchRef) == "table" then str(r.defaultBranchRef.name) else ""
		local release = nodes(r.releases)[1]
		done({
			repo = str(r.nameWithOwner),
			description = str(r.description),
			homepage = str(r.homepageUrl),
			stars = tonumber(r.stargazerCount) or 0,
			forks = tonumber(r.forkCount) or 0,
			watchers = count(r.watchers),
			starred = r.viewerHasStarred == true,
			private = r.isPrivate == true,
			archived = r.isArchived == true,
			parent = if type(r.parent) == "table" then str(r.parent.nameWithOwner) else nil,
			license = if type(r.licenseInfo) == "table" then str(r.licenseInfo.name) else nil,
			topics = topics,
			default_branch = default,
			open_issues = count(r.issues),
			open_pulls = count(r.pullRequests),
			branches = branches,
			branch_count = count(r.branches),
			tag_count = count(r.tags),
			release_count = count(r.releases),
			release = if release then { name = str(release.name), tag = str(release.tagName), created = epoch(release.createdAt) } else nil,
			url = str(r.url),
		}, nil)
	end)
end

-- The entries of directory `path` ("" for the root) at `ref`.
function M.tree(repo: string, ref: string, path: string, done: (any, any) -> ())
	local owner, name = split_repo(repo)
	local q = "query($owner: String!, $name: String!, $expr: String!) { repository(owner: $owner, name: $name) { object(expression: $expr) { ... on Tree { "
		.. TREE_FIELDS
		.. " } } } }"
	gh.graphql(q, { owner = owner, name = name, expr = ref .. ":" .. path }, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local obj = if type(d.repository) == "table" then d.repository.object else nil
		if type(obj) ~= "table" then
			return done(nil, { kind = "failed", text = "No folder " .. (if path == "" then "/" else path) .. " on " .. ref .. "." })
		end
		done(entries_of(obj), nil)
	end)
end

local function quote(s: string): string
	return '"' .. string.gsub(string.gsub(s, "\\", "\\\\"), '"', '\\"') .. '"'
end

local function commit_of(c: any): any
	if type(c) ~= "table" then
		return nil
	end
	local author = if type(c.author) == "table" then c.author else {}
	local user = if type(author.user) == "table" then str(author.user.login) else ""
	return {
		oid = str(c.oid),
		sha = string.sub(str(c.oid), 1, 7),
		message = str(c.messageHeadline),
		time = epoch(c.committedDate),
		author = if user ~= "" then user else str(author.name),
		avatar = if type(author.user) == "table" then str(author.user.avatarUrl) else nil,
		ci = if type(c.statusCheckRollup) == "table" then rollup_state(str(c.statusCheckRollup.state)) else "",
		url = str(c.url),
	}
end

-- What GitHub shows around a folder's listing: the latest commit that touched
-- it, each entry's latest commit, the commit count and the README text.
function M.tree_details(repo: string, ref: string, path: string, entries: { any }, done: (any, any) -> ())
	local owner, name = split_repo(repo)
	local parts = {}
	for i, e in entries do
		if i > 150 then
			break
		end
		table.insert(parts, "e" .. i .. ": history(first: 1, path: " .. quote(e.path) .. ") { nodes { messageHeadline committedDate } }")
	end
	local readme
	for _, e in entries do
		if not e.dir and string.match(string.lower(e.name), "^readme%.?m?a?r?k?d?o?w?n?$") then
			readme = e.path
			break
		end
	end
	local latest = if path == "" then "history(first: 1)" else "history(first: 1, path: " .. quote(path) .. ")"
	local q = "query($owner: String!, $name: String!, $ref: String!, $readme: String!) { repository(owner: $owner, name: $name) { "
		.. "commit: object(expression: $ref) { ... on Commit { total: history(first: 0) { totalCount } "
		.. "latest: " .. latest .. " { nodes { oid messageHeadline committedDate url author { name user { login avatarUrl } } statusCheckRollup { state } } } "
		.. table.concat(parts, " ")
		.. " } } readme: object(expression: $readme) { ... on Blob { text } } } }"
	gh.graphql(q, { owner = owner, name = name, ref = ref, readme = ref .. ":" .. (readme or "README.md") }, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local r = if type(d.repository) == "table" then d.repository else {}
		local c = if type(r.commit) == "table" then r.commit else {}
		local last = {}
		for i, e in entries do
			local h = nodes(c["e" .. i])[1]
			if h then
				last[e.path] = { message = str(h.messageHeadline), time = epoch(h.committedDate) }
			end
		end
		done({
			latest = commit_of(nodes(c.latest)[1]),
			commits = count(c.total),
			last = last,
			readme = if readme and type(r.readme) == "table" then str(r.readme.text) else nil,
			readme_name = readme,
		}, nil)
	end)
end

-- A file's text at `ref`, or why it has none to show.
function M.blob(repo: string, ref: string, path: string, done: (any, any) -> ())
	local owner, name = split_repo(repo)
	local q = "query($owner: String!, $name: String!, $expr: String!) { repository(owner: $owner, name: $name) { object(expression: $expr) { ... on Blob { text byteSize isBinary isTruncated } } } }"
	gh.graphql(q, { owner = owner, name = name, expr = ref .. ":" .. path }, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local b = if type(d.repository) == "table" then d.repository.object else nil
		if type(b) ~= "table" then
			return done(nil, { kind = "failed", text = "No file " .. path .. " on " .. ref .. "." })
		end
		done({
			text = if b.isBinary == true then nil else str(b.text),
			size = tonumber(b.byteSize) or 0,
			binary = b.isBinary == true,
			truncated = b.isTruncated == true,
		}, nil)
	end)
end

-- Issue and pull request lists --------------------------------------------------

local SEARCH_QUERY = [[
query($q: String!, $open: String!, $closed: String!, $after: String) {
  open: search(query: $open, type: ISSUE, first: 0) { issueCount }
  closed: search(query: $closed, type: ISSUE, first: 0) { issueCount }
  list: search(query: $q, type: ISSUE, first: 50, after: $after) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes {
      __typename
      ... on Issue { number title state stateReason createdAt closedAt updatedAt url author { login avatarUrl } labels(first: 6) { nodes { name color } } comments { totalCount } assignees(first: 3) { nodes { login avatarUrl } } }
      ... on PullRequest { number title state isDraft createdAt closedAt mergedAt updatedAt url author { login avatarUrl } labels(first: 6) { nodes { name color } } comments { totalCount } reviewDecision headRefName assignees(first: 3) { nodes { login avatarUrl } }
        commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
    }
  }
}]]

-- One page of issues or pull requests (`kind` "issue" or "pr") in `state`
-- ("open" or "closed"), narrowed by GitHub search `text`, with the open and
-- closed counts for the same search.
function M.search(repo: string, kind: string, state: string, text: string, after: string?, done: (any, any) -> ())
	local base = "repo:" .. repo .. " is:" .. kind .. (if text ~= "" then " " .. text else "")
	gh.graphql(SEARCH_QUERY, {
		q = base .. " is:" .. state .. " sort:created-desc",
		open = base .. " is:open",
		closed = base .. " is:closed",
		after = after,
	}, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		local l = if type(d.list) == "table" then d.list else {}
		for _, n in nodes(l) do
			if type(n) == "table" and n.number then
				local commit = nodes(n.commits)[1]
				local rollup = if commit and type(commit.commit) == "table" and type(commit.commit.statusCheckRollup) == "table"
					then str(commit.commit.statusCheckRollup.state)
					else ""
				local assignees = {}
				for _, a in nodes(n.assignees) do
					table.insert(assignees, { login = str(a.login), avatar = str(a.avatarUrl) })
				end
				table.insert(rows, {
					id = tostring(n.number),
					number = n.number,
					pr = n.__typename == "PullRequest",
					title = str(n.title),
					state = str(n.state),
					reason = str(n.stateReason),
					draft = n.isDraft == true,
					author = login(n.author),
					avatar = if type(n.author) == "table" then str(n.author.avatarUrl) else nil,
					created = epoch(n.createdAt),
					closed = epoch(n.closedAt),
					merged = epoch(n.mergedAt),
					labels = labels(n.labels),
					comments = count(n.comments),
					review = str(n.reviewDecision),
					ci = rollup_state(rollup),
					assignees = assignees,
					url = str(n.url),
				})
			end
		end
		local info = if type(l.pageInfo) == "table" then l.pageInfo else {}
		done({
			rows = rows,
			open = count(d.open),
			closed = count(d.closed),
			total = count(l),
			cursor = if info.hasNextPage == true then str(info.endCursor) else nil,
		}, nil)
	end)
end

-- One pull request --------------------------------------------------------------

local PR_VIEW = "number,title,body,author,state,isDraft,headRefName,baseRefName,mergeable,mergeStateStatus,"
	.. "reviewDecision,latestReviews,reviews,comments,statusCheckRollup,files,additions,deletions,changedFiles,url,"
	.. "createdAt,updatedAt,mergedAt,closedAt,mergedBy,labels,assignees,reviewRequests,commits,milestone"

local function people(v: any): { string }
	local out = {}
	for _, p in list(v) do
		if type(p) == "table" then
			local name = str(p.login or p.name or p.slug)
			if name ~= "" then
				table.insert(out, name)
			end
		end
	end
	return out
end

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
				role = string.lower(str(c.authorAssociation)),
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
					role = string.lower(str(r.authorAssociation)),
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
		local commits = {}
		for _, c in list(p.commits) do
			local authors = list(c.authors)
			local who = if type(authors[1]) == "table" then str(authors[1].login or authors[1].name) else ""
			table.insert(commits, {
				id = str(c.oid),
				sha = string.sub(str(c.oid), 1, 7),
				message = str(c.messageHeadline),
				author = who,
				time = epoch(c.committedDate or c.authoredDate),
			})
		end
		local reviewers = {}
		local seen = {}
		for _, r in list(p.latestReviews) do
			local who = login(r.author)
			if not seen[who] then
				seen[who] = true
				table.insert(reviewers, { login = who, state = str(r.state) })
			end
		end
		for _, who in people(p.reviewRequests) do
			if not seen[who] then
				seen[who] = true
				table.insert(reviewers, { login = who, state = "PENDING" })
			end
		end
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
			url = str(p.url),
			created = epoch(p.createdAt),
			merged = epoch(p.mergedAt),
			closed = epoch(p.closedAt),
			merged_by = if type(p.mergedBy) == "table" then login(p.mergedBy) else nil,
			labels = labels(p.labels),
			assignees = people(p.assignees),
			milestone = if type(p.milestone) == "table" then str(p.milestone.title) else nil,
			reviewers = reviewers,
			timeline = timeline,
			files = files,
			commits = commits,
			checks = M.checks(p.statusCheckRollup),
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

-- One commit: its message, author, and each file's change with its diff, the
-- way a pull request's Files changed reads them.
local COMMIT_CHANGE = { added = "added", removed = "deleted" }

function M.commit(repo: string, sha: string, done: (any, any) -> ())
	gh.json({ "api", "repos/" .. repo .. "/commits/" .. sha }, nil, function(c, problem)
		if problem then
			return done(nil, problem)
		end
		local commit = if type(c.commit) == "table" then c.commit else {}
		local author = if type(commit.author) == "table" then commit.author else {}
		local message = str(commit.message)
		local files, diff = {}, {}
		for _, f in list(c.files) do
			local path = str(f.filename)
			table.insert(files, {
				path = path,
				additions = tonumber(f.additions) or 0,
				deletions = tonumber(f.deletions) or 0,
				change = COMMIT_CHANGE[str(f.status)] or "modified",
			})
			local patch = str(f.patch)
			if patch ~= "" then
				local old = if str(f.previous_filename) ~= "" then str(f.previous_filename) else path
				diff[path] = "diff --git a/" .. old .. " b/" .. path .. "\n--- a/" .. old .. "\n+++ b/" .. path .. "\n" .. patch
			end
		end
		local stats = if type(c.stats) == "table" then c.stats else {}
		local title, rest = string.match(message, "^([^\n]*)\n*(.*)$")
		done({
			sha = str(c.sha),
			title = title or message,
			body = rest or "",
			author = if type(c.author) == "table" then login(c.author) else str(author.name),
			avatar = if type(c.author) == "table" then str(c.author.avatar_url) else "",
			time = epoch(author.date),
			parents = #list(c.parents),
			additions = tonumber(stats.additions) or 0,
			deletions = tonumber(stats.deletions) or 0,
			files = files,
			diff = diff,
			url = str(c.html_url),
		}, nil)
	end)
end

-- One issue ---------------------------------------------------------------------

function M.issue(repo: string, number: number, done: (any, any) -> ())
	gh.json({
		"issue", "view", tostring(number), "-R", repo,
		"--json", "number,title,body,author,state,stateReason,labels,assignees,comments,createdAt,updatedAt,closedAt,url,milestone",
	}, nil, function(i, problem)
		if problem then
			return done(nil, problem)
		end
		local timeline = {}
		for _, c in list(i.comments) do
			table.insert(timeline, {
				id = str(c.id),
				author = login(c.author),
				role = string.lower(str(c.authorAssociation)),
				body = str(c.body),
				time = epoch(c.createdAt),
				kind = "comment",
			})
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
			assignees = people(i.assignees),
			milestone = if type(i.milestone) == "table" then str(i.milestone.title) else nil,
			created = epoch(i.createdAt),
			closed = epoch(i.closedAt),
			url = str(i.url),
			timeline = timeline,
		}, nil)
	end)
end

-- Actions -----------------------------------------------------------------------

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

-- The workflows of the repository, for the Actions sidebar.
function M.workflows(repo: string, done: (any, any) -> ())
	gh.json({ "api", "repos/" .. repo .. "/actions/workflows?per_page=100" }, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local out = {}
		for _, w in list(type(d) == "table" and d.workflows) do
			if str(w.state) == "active" then
				table.insert(out, { id = tostring(w.id), name = str(w.name), path = str(w.path) })
			end
		end
		table.sort(out, function(a, b)
			return string.lower(a.name) < string.lower(b.name)
		end)
		done(out, nil)
	end)
end

local EVENT_WORD = {
	push = "pushed by",
	pull_request = "opened by",
	schedule = "scheduled",
	workflow_dispatch = "manually run by",
	release = "released by",
	dynamic = "run by",
}

-- Workflow runs, newest first: all of them or one workflow's, and `status`
-- "" (any), "failure" or "in_progress".
function M.runs(repo: string, workflow: string?, status: string, done: (any, any, any) -> ())
	local path = if workflow then "repos/" .. repo .. "/actions/workflows/" .. workflow .. "/runs" else "repos/" .. repo .. "/actions/runs"
	path ..= "?per_page=50" .. (if status ~= "" then "&status=" .. status else "")
	gh.json({ "api", path }, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, r in list(type(d) == "table" and d.workflow_runs) do
			local created, updated = epoch(r.run_started_at or r.created_at), epoch(r.updated_at)
			local head = if type(r.head_commit) == "table" then r.head_commit else {}
			local prs = list(r.pull_requests)
			local event = str(r.event)
			local actor = login(r.triggering_actor or r.actor)
			local what
			if event == "pull_request" and type(prs[1]) == "table" then
				what = "Pull request #" .. tostring(prs[1].number) .. " " .. (EVENT_WORD[event] or "by") .. " " .. actor
			elseif event == "push" then
				what = "Commit " .. string.sub(str(r.head_sha), 1, 7) .. " pushed by " .. actor
			elseif event == "pull_request" then
				what = "Pull request by " .. actor
			else
				what = (EVENT_WORD[event] or (string.gsub(event, "_", " "))) .. (if string.find(EVENT_WORD[event] or "", "by$") then " " .. actor else "")
			end
			table.insert(rows, {
				id = tostring(r.id),
				run = r.id,
				title = str(r.display_title or r.name),
				workflow = str(r.name),
				number = r.run_number,
				state = run_state(str(r.status), str(r.conclusion)),
				branch = str(r.head_branch),
				event = event,
				what = what,
				message = util.first_lines(str(head.message), 1),
				created = created,
				took = if created and updated then updated - created else nil,
				url = str(r.html_url),
			})
		end
		done(rows, nil, if type(d) == "table" then tonumber(d.total_count) else nil)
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
				url = str(j.url),
				steps = steps,
			})
		end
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

-- One job's steps, for a pull request's Checks tab.
function M.job(repo: string, id: string, done: (any, any) -> ())
	gh.json({ "api", "repos/" .. repo .. "/actions/jobs/" .. id }, nil, function(j, problem)
		if problem then
			return done(nil, problem)
		end
		local steps = {}
		for _, s in list(j.steps) do
			local a, b = epoch(s.started_at), epoch(s.completed_at)
			table.insert(steps, {
				name = str(s.name),
				number = s.number,
				state = run_state(str(s.status), str(s.conclusion)),
				took = if a and b then b - a else nil,
			})
		end
		local a, b = epoch(j.started_at), epoch(j.completed_at)
		done({
			id = tostring(j.id),
			run = tostring(j.run_id),
			name = str(j.name),
			state = run_state(str(j.status), str(j.conclusion)),
			took = if a and b then b - a else nil,
			url = str(j.html_url),
			steps = steps,
		}, nil)
	end)
end

-- The job's log: its failed steps when `failed`, else all of it. Lines lose
-- the job and step names gh puts first.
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

-- Releases ----------------------------------------------------------------------

-- One page (10) of releases, newest first, with which one is Latest.
function M.releases(repo: string, page: number, done: (any, any) -> ())
	gh.json({ "api", "repos/" .. repo .. "/releases?per_page=10&page=" .. page }, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local rows = {}
		for _, r in list(d) do
			local assets = {}
			for _, a in list(r.assets) do
				table.insert(assets, {
					name = str(a.name),
					size = tonumber(a.size) or 0,
					downloads = tonumber(a.download_count) or 0,
					url = str(a.browser_download_url),
				})
			end
			table.insert(rows, {
				id = tostring(r.id),
				tag = str(r.tag_name),
				name = str(r.name),
				body = str(r.body),
				draft = r.draft == true,
				prerelease = r.prerelease == true,
				author = login(r.author),
				avatar = if type(r.author) == "table" then str(r.author.avatar_url) else nil,
				time = epoch(r.published_at) or epoch(r.created_at),
				target = str(r.target_commitish),
				url = str(r.html_url),
				assets = assets,
			})
		end
		gh.json({ "api", "repos/" .. repo .. "/releases/latest" }, nil, function(latest, _)
			local latest_id = if type(latest) == "table" and latest.id then tostring(latest.id) else nil
			for _, r in rows do
				r.latest = r.id == latest_id
			end
			done({ rows = rows, more = #rows == 10 }, nil)
		end)
	end)
end

-- GitHub's generated release notes for `tag` at `target`: { name, body }.
function M.generate_notes(repo: string, tag: string, target: string, done: (any, any) -> ())
	local args = { "api", "-X", "POST", "repos/" .. repo .. "/releases/generate-notes", "-f", "tag_name=" .. tag }
	if target ~= "" then
		table.insert(args, "-f")
		table.insert(args, "target_commitish=" .. target)
	end
	gh.json(args, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		done({ name = str(d.name), body = str(d.body) }, nil)
	end)
end

-- Repositories ------------------------------------------------------------------

local function repo_row(name: string, description: any, stars: any, private: any): any
	return { repo = name, description = str(description), stars = tonumber(stars) or 0, private = private == true }
end

-- GitHub's repository search for `query`, best match first.
function M.search_repos(query: string, done: (any, any) -> ())
	gh.json({ "search", "repos", query, "--limit", "12", "--json", "fullName,description,stargazersCount,isPrivate" }, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local out = {}
		for _, r in list(d) do
			table.insert(out, repo_row(str(r.fullName), r.description, r.stargazersCount, r.isPrivate))
		end
		done(out, nil)
	end)
end

-- The repositories you own or belong to, latest push first.
function M.my_repos(done: (any, any) -> ())
	gh.json({ "api", "user/repos?sort=pushed&per_page=40&affiliation=owner,collaborator,organization_member" }, nil, function(d, problem)
		if problem then
			return done(nil, problem)
		end
		local out = {}
		for _, r in list(d) do
			table.insert(out, repo_row(str(r.full_name), r.description, r.stargazers_count, r.private))
		end
		done(out, nil)
	end)
end

-- Inbox -------------------------------------------------------------------------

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
				reason = (string.gsub(string.gsub(str(n.reason), "_", " "), "^ci ", "CI ")),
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
				id = (string.gsub(repo, "[^%w]", "_")) .. "_" .. tostring(p.number),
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

--!nonstrict
-- The `app` block: a GitHub repository (Code, Issues, Pull requests,
-- Actions) and the pages opened from it, read and changed through the
-- GitHub CLI.

local data = require("./lib/data")
local gh = require("./lib/gh")
local util = require("./lib/util")
local views = require("./lib/render")

local TICK_MS = 20 * 1000 -- an open page with work in progress refreshes this often
local LIST_TICKS = 6 -- the list in view and the unread count refresh every LIST_TICKS ticks
local RECENT_MAX = 12
local LOG_LINES = 400
local REPO_PATTERN = "^[%w%-%._]+/[%w%-%._]+$"

-- A pane id survives Restart; the state object identifies this block run.
local running: { [number]: any } = {}

local function alive(state: any): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	running[state.cx.pane] = nil
	if state.timer then
		state.timer:cancel()
		state.timer = nil
	end
	return false
end

-- A callback for a request named `slot`: it runs only while the block is live
-- and no newer request took the slot, then re-renders.
local function guard(state: any, slot: string, fn: (...any) -> ()): (...any) -> ()
	state.seq += 1
	local n = state.seq
	state.req[slot] = n
	return function(...)
		if not alive(state) or state.req[slot] ~= n then
			return
		end
		fn(...)
		state.cx:render()
	end
end

local function new_search_list(): any
	return { state = "open", query = "", rows = nil, open = nil, closed = nil, cursor = nil, loading = false, problem = nil, sel = nil }
end

local function new_lists(): any
	return {
		issues = new_search_list(),
		pulls = new_search_list(),
		actions = { workflow = nil, status = "", rows = nil, workflows = nil, loading = false, problem = nil, sel = nil },
	}
end

local function new_code(): any
	return { ref = nil, path = "", entries = nil, details = nil, problem = nil, sel = nil, file = nil }
end

-- Repository: header facts and the Code tab ------------------------------------------

local function first_id(rows: { any }?): string?
	if rows and rows[1] then
		return rows[1].id
	end
	return nil
end

local function load_code(state: any)
	local code = state.code
	if not state.repo or not code.ref then
		return
	end
	local repo, ref, path = state.repo, code.ref, code.path
	code.loading = true
	data.tree(repo, ref, path, guard(state, "code", function(entries, problem)
		code.loading = false
		if problem then
			code.problem = problem
			return
		end
		code.entries, code.problem, code.details = entries, nil, nil
		if code.sel ~= "up" and not (code.sel and entries[tonumber(code.sel) or 0]) then
			code.sel = nil
		end
		data.tree_details(repo, ref, path, entries, guard(state, "code.details", function(details, _)
			if state.code == code and code.path == path and code.ref == ref then
				code.details = details
			end
		end))
	end))
end

local function load_info(state: any)
	if not state.repo then
		return
	end
	local repo = state.repo
	data.repo(repo, guard(state, "info", function(info, problem)
		if problem then
			state.info_problem = problem
			return
		end
		state.info, state.info_problem = info, nil
		if not state.code.ref then
			state.code.ref = info.default_branch
			if state.tab == "code" then
				load_code(state)
			end
		end
	end))
end

local function open_file(state: any, path: string)
	local code = state.code
	local f = { path = path }
	code.file = f
	data.blob(state.repo, code.ref, path, guard(state, "file", function(blob, problem)
		f.blob, f.problem = blob, problem
	end))
end

local function set_path(state: any, path: string)
	local code = state.code
	code.path, code.file, code.entries, code.details, code.problem = path, nil, nil, nil, nil
	code.sel = nil
	load_code(state)
end

local function code_up(state: any): boolean
	local code = state.code
	if code.file then
		code.file = nil
		return true
	elseif code.path ~= "" then
		local parent = string.match(code.path, "^(.*)/[^/]+$") or ""
		local from = code.path
		set_path(state, parent)
		code.came_from = from
		return true
	end
	return false
end

local function open_entry(state: any, id: string?)
	local code = state.code
	if id == "up" then
		code_up(state)
		return
	end
	local e = code.entries and code.entries[tonumber(id or "") or 0]
	if not e then
		return
	end
	if e.dir then
		set_path(state, e.path)
	elseif e.submodule then
		state.cx:toast("info", e.name .. " is a submodule")
	else
		open_file(state, e.path)
	end
end

-- Lists -------------------------------------------------------------------------------

local function load_list(state: any, tab: string)
	if not state.repo then
		return
	end
	local L = state.lists[tab]
	if not L then
		return
	end
	L.loading = true
	if tab == "actions" then
		if not L.workflows then
			data.workflows(state.repo, guard(state, "workflows", function(w, _)
				L.workflows = w or {}
			end))
		end
		data.runs(state.repo, L.workflow, L.status, guard(state, "list.actions", function(rows, problem, total)
			L.loading = false
			if problem then
				L.problem = problem
				return
			end
			L.rows, L.total, L.problem, L.fetched = rows, total, nil, os.time()
			local found = false
			for _, r in rows do
				found = found or r.id == L.sel
			end
			if not found then
				L.sel = nil
			end
		end))
		return
	end
	local kind = if tab == "pulls" then "pr" else "issue"
	data.search(state.repo, kind, L.state, L.query, nil, guard(state, "list." .. tab, function(page, problem)
		L.loading = false
		if problem then
			L.problem = problem
			return
		end
		L.rows, L.open, L.closed, L.cursor, L.problem, L.fetched = page.rows, page.open, page.closed, page.cursor, nil, os.time()
		if state.info and L.query == "" then
			if tab == "issues" then
				state.info.open_issues = page.open
			else
				state.info.open_pulls = page.open
			end
		end
		local found = false
		for _, r in page.rows do
			found = found or r.id == L.sel
		end
		if not found then
			L.sel = nil
		end
	end))
end

local function load_more(state: any, tab: string)
	local L = state.lists[tab]
	if not L or not L.cursor or L.more_loading or tab == "actions" then
		return
	end
	L.more_loading = true
	local kind = if tab == "pulls" then "pr" else "issue"
	data.search(state.repo, kind, L.state, L.query, L.cursor, guard(state, "more." .. tab, function(page, problem)
		L.more_loading = false
		if problem then
			state.cx:toast("error", problem.text)
			return
		end
		for _, r in page.rows do
			table.insert(L.rows, r)
		end
		L.cursor = page.cursor
	end))
end

local function load_tab(state: any, tab: string)
	if tab == "code" then
		if not state.code.entries then
			load_code(state)
		end
	else
		load_list(state, tab)
	end
end

-- Inbox -------------------------------------------------------------------------------

local function load_inbox(state: any)
	local L = state.inbox
	L.loading = true
	local done = guard(state, "inbox", function(rows, problem)
		L.loading = false
		if problem then
			L.problem = problem
			return
		end
		L.rows, L.problem = rows, nil
		if L.filter == "unread" then
			state.unread = #rows
		end
		local found = false
		for _, r in rows do
			found = found or r.id == L.sel
		end
		if not found then
			L.sel = nil
		end
	end)
	if L.filter == "review" then
		data.search_prs("--review-requested=@me", done)
	elseif L.filter == "mine" then
		data.search_prs("--author=@me", done)
	else
		data.notifications(L.filter == "all", done)
	end
end

local function load_unread(state: any)
	data.notifications(false, guard(state, "unread", function(rows, _)
		if rows then
			state.unread = #rows
		end
	end))
end

-- Pages -------------------------------------------------------------------------------

local function sync_page(state: any)
	state.page = state.pages[#state.pages]
end

local function find_check(page: any): any
	for _, c in page.data.checks do
		if c.id == page.check then
			return c
		end
	end
	return nil
end

local function load_diff(state: any)
	local page = state.page
	page.diff_problem = nil
	data.diff(page.repo, page.number, guard(state, "diff", function(files, problem)
		page.diff, page.diff_problem = files, problem
	end))
end

-- The steps of the check selected on a pull request's Checks tab.
local function load_check_job(state: any)
	local page = state.page
	local c = page.data and find_check(page)
	page.log = nil
	if not c then
		page.job = nil
		return
	end
	local job_id = string.match(c.url, "/actions/runs/%d+/job/(%d+)")
	if not job_id then
		page.job = nil
		return
	end
	page.job = { id = job_id, name = c.name, state = c.state, loading = true }
	local check_id = c.id
	data.job(page.repo, job_id, guard(state, "checkjob", function(job, problem)
		if page.check ~= check_id then
			return
		end
		if problem then
			page.job = { id = job_id, name = c.name, state = c.state, steps = {} }
			page.log = { problem = problem }
			return
		end
		page.job = job
	end))
end

local function current_job(page: any): any
	if page.kind == "run" and page.data then
		for _, j in page.data.jobs do
			if j.id == page.job then
				return j
			end
		end
		return nil
	elseif page.kind == "pr" then
		return page.job
	end
	return nil
end

local function load_log(state: any)
	local page = state.page
	local job = page and current_job(page)
	if not job or not job.id or (job.steps and #job.steps == 0 and job.state ~= "running" and job.state ~= "queued") then
		return
	end
	local failed = job.state == "fail"
	local log = { loading = true, failed = failed }
	page.log = log
	data.job_log(page.repo, job.id, failed, guard(state, "log", function(text, problem)
		log.loading = false
		if problem then
			log.problem = problem
			return
		end
		log.text, log.hidden = util.last_lines(text, LOG_LINES)
	end))
end

local function load_page(state: any)
	local page = state.page
	if not page then
		return
	end
	if page.kind == "inbox" then
		load_inbox(state)
		return
	end
	if page.kind == "releases" then
		page.loading = true
		data.releases(page.repo, 1, guard(state, "page", function(r, problem)
			page.loading = false
			if problem then
				page.problem = problem
				return
			end
			page.rows, page.more, page.n, page.problem = r.rows, r.more, 1, nil
			local found = false
			for _, x in r.rows do
				found = found or x.id == page.sel
			end
			if not found then
				page.sel = first_id(r.rows)
			end
		end))
		return
	end
	page.loading = true
	local done = guard(state, "page", function(d, problem)
		page.loading = false
		if problem then
			page.problem = problem
			return
		end
		page.data, page.problem = d, nil
		if page.kind == "commit" then
			page.diff = d.diff
		end
		if page.kind == "pr" or page.kind == "commit" then
			local found = false
			for _, f in d.files do
				found = found or f.path == page.file
			end
			if not found then
				page.file = if d.files[1] then d.files[1].path else nil
			end
		end
		if page.kind == "pr" then
			if not find_check(page) then
				page.check = if d.checks[1] then d.checks[1].id else nil
				if page.sub == "checks" then
					load_check_job(state)
				end
			end
		elseif page.kind == "run" then
			if not current_job(page) then
				-- GitHub opens a failed run on the job that broke it.
				local pick = d.jobs[1]
				for _, j in d.jobs do
					if j.state ~= "pass" and j.state ~= "skip" then
						pick = j
						break
					end
				end
				page.job = if pick then pick.id else nil
				page.log = nil
			end
		end
	end)
	if page.kind == "pr" then
		data.pull(page.repo, page.number, done)
		if page.sub == "files" then
			load_diff(state)
		end
	elseif page.kind == "issue" then
		data.issue(page.repo, page.number, done)
	elseif page.kind == "commit" then
		data.commit(page.repo, page.sha, done)
	else
		data.run(page.repo, page.id, done)
	end
end

local function push_page(state: any, page: any)
	page.sub = page.sub or "conversation"
	table.insert(state.pages, page)
	sync_page(state)
	state.confirm = nil
	state.search = nil
	load_page(state)
end

local function pop_page(state: any)
	table.remove(state.pages)
	sync_page(state)
	state.confirm = nil
	if state.page then
		load_page(state)
	else
		load_tab(state, state.tab)
	end
end

local function set_sub(state: any, sub: string)
	local page = state.page
	page.sub = sub
	if sub == "files" and not page.diff then
		load_diff(state)
	elseif sub == "checks" and page.data and not page.job then
		load_check_job(state)
	end
end

-- Repository switching ------------------------------------------------------------------

local function remember(state: any, repo: string)
	local out = { repo }
	for _, r in state.recent do
		if r ~= repo and #out < RECENT_MAX then
			table.insert(out, r)
		end
	end
	state.recent = out
end

local function set_repo(state: any, repo: string)
	if state.repo ~= repo then
		state.repo = repo
		state.repo_problem = nil
		state.info, state.info_problem = nil, nil
		state.code = new_code()
		state.lists = new_lists()
	end
	remember(state, repo)
	state.pages = {}
	sync_page(state)
	load_info(state)
	if state.tab ~= "code" then
		load_list(state, state.tab)
	end
end

-- The picker's rows for its query: the repository the text names, then the
-- recent ones, yours, and GitHub's search results that match.
local function repo_matches(state: any)
	local m = state.modal
	local text = util.trim(m.query.text)
	local q = string.lower(text)
	local items, seen = {}, {}
	local function add(row: any, source: string)
		local key = string.lower(row.repo)
		if row.repo == "" or seen[key] then
			return
		end
		seen[key] = true
		table.insert(items, { repo = row.repo, description = row.description or "", stars = row.stars, private = row.private, source = source })
	end
	local function matches(row: any): boolean
		return q == "" or string.find(string.lower(row.repo), q, 1, true) ~= nil
			or string.find(string.lower(row.description or ""), q, 1, true) ~= nil
	end
	local parsed = util.parse_repo(text)
	if parsed then
		add({ repo = parsed }, "open")
	end
	for _, r in state.recent do
		if matches({ repo = r }) then
			add({ repo = r }, "recent")
		end
	end
	for _, r in state.my_repos or {} do
		if matches(r) then
			add(r, "yours")
		end
	end
	if m.results and m.results_q == q then
		for _, r in m.results do
			add(r, "search")
		end
	end
	m.matches = items
	m.index = math.clamp(m.index or 1, 1, math.max(1, #items))
end

-- After the query changes: rows at once, GitHub's search once typing pauses.
local function repo_query_changed(state: any)
	local m = state.modal
	m.index = 1
	repo_matches(state)
	if m.timer then
		m.timer:cancel()
		m.timer = nil
	end
	local q = util.trim(m.query.text)
	if #q < 2 or string.find(q, "/", 1, true) then
		return
	end
	m.timer = tern.timer(400, function()
		m.timer = nil
		if state.modal ~= m or not alive(state) then
			return
		end
		m.searching = true
		state.cx:render()
		data.search_repos(q, guard(state, "reposearch", function(rows, _)
			m.searching = false
			if state.modal ~= m then
				return
			end
			m.results, m.results_q = rows or {}, string.lower(q)
			repo_matches(state)
		end))
	end)
end

local function open_repo_picker(state: any)
	state.modal = { kind = "repo", query = util.field(), matches = {}, index = 1 }
	repo_matches(state)
	if not state.my_repos then
		data.my_repos(guard(state, "myrepos", function(rows, _)
			state.my_repos = rows or {}
			if state.modal and state.modal.kind == "repo" then
				repo_matches(state)
			end
		end))
	end
	state.cx:frame({ { "focus", "layer.repo.query" } })
end

local function pick_repo(state: any, i: number?)
	local m = state.modal
	local row = m.matches[i or m.index]
	local repo = (row and row.repo) or util.parse_repo(m.query.text)
	if not repo then
		return
	end
	if m.timer then
		m.timer:cancel()
	end
	state.modal = nil
	set_repo(state, repo)
	-- A pasted link to a pull request, issue, run or the releases opens it.
	if row and row.source == "open" then
		local kind, id = util.parse_page(m.query.text)
		if kind == "pr" or kind == "issue" then
			push_page(state, { kind = kind, repo = repo, number = tonumber(id) })
		elseif kind == "run" then
			push_page(state, { kind = "run", repo = repo, id = id })
		elseif kind == "releases" then
			push_page(state, { kind = "releases", repo = repo })
		end
	end
end

local function key_repo(state: any, key: any): boolean?
	local m = state.modal
	if key.name == "escape" then
		if m.timer then
			m.timer:cancel()
		end
		state.modal = nil
	elseif key.name == "up" then
		m.index = math.max(1, m.index - 1)
	elseif key.name == "down" then
		m.index = math.min(#m.matches, m.index + 1)
	elseif key.name == "enter" then
		pick_repo(state, nil)
	elseif util.field_key(m.query, key, false) then
		repo_query_changed(state)
	else
		return false
	end
	return true
end

-- Opening what a row stands for ------------------------------------------------------------

local function open_row(state: any, id: string?)
	if not id then
		return
	end
	local page = state.page
	if page and page.kind == "inbox" then
		local row
		for _, r in state.inbox.rows or {} do
			if r.id == id then
				row = r
			end
		end
		if not row then
			return
		end
		if row.unread and row.thread then
			row.unread = false
			state.unread = math.max(0, (state.unread or 1) - 1)
			data.mark_read(row.thread, function() end)
		end
		if row.kind == "PullRequest" and row.number then
			push_page(state, { kind = "pr", repo = row.repo, number = row.number })
		elseif row.kind == "Issue" and row.number then
			push_page(state, { kind = "issue", repo = row.repo, number = row.number })
		else
			state.cx:open(row.url)
		end
		return
	end
	if page and page.kind == "pr" and page.sub == "commits" then
		push_page(state, { kind = "commit", repo = page.repo, sha = id })
		return
	end
	if page then
		return
	end
	local tab = state.tab
	if tab == "code" then
		open_entry(state, id)
	elseif tab == "issues" or tab == "pulls" then
		local L = state.lists[tab]
		for _, r in L.rows or {} do
			if r.id == id then
				push_page(state, { kind = if r.pr then "pr" else "issue", repo = state.repo, number = r.number })
				return
			end
		end
	elseif tab == "actions" then
		push_page(state, { kind = "run", repo = state.repo, id = id })
	end
end

local function find_release(page: any, id: string?): any
	for _, r in page.rows or {} do
		if r.id == id then
			return r
		end
	end
	return nil
end

-- The web page of what is in front of the user.
local function current_url(state: any): string?
	local page = state.page
	local base = if state.repo then "https://github.com/" .. state.repo else nil
	if page then
		if page.kind == "inbox" then
			return "https://github.com/notifications"
		elseif page.kind == "releases" then
			local r = find_release(page, page.sel)
			return if r then r.url else "https://github.com/" .. page.repo .. "/releases"
		end
		if page.data then
			if page.kind == "pr" then
				local suffix = ({ commits = "/commits", checks = "/checks", files = "/files" })[page.sub] or ""
				return page.data.url .. suffix
			elseif page.kind == "run" then
				local j = current_job(page)
				if j and j.url ~= "" then
					return j.url
				end
			end
			return page.data.url
		end
		return nil
	end
	if not base then
		return nil
	end
	if state.tab == "code" then
		local code = state.code
		if code.file then
			return base .. "/blob/" .. (code.ref or "HEAD") .. "/" .. code.file.path
		elseif code.path ~= "" then
			return base .. "/tree/" .. (code.ref or "HEAD") .. "/" .. code.path
		end
		return base
	elseif state.tab == "actions" then
		return base .. "/actions"
	end
	local L = state.lists[state.tab]
	return base .. (if state.tab == "pulls" then "/pulls" else "/issues") .. (if L.state == "closed" then "?q=is%3Aclosed" else "")
end

-- Mutations -------------------------------------------------------------------------------

-- Runs `gh args…` for a change, with `label` in the head while it runs; on
-- success toasts `ok` and reloads what shows.
local function mutate(state: any, label: string, args: { string }, opts: any, ok: string, after: ((string?) -> ())?)
	if state.busy then
		return
	end
	state.busy = label
	gh.run(args, opts, guard(state, "mutate", function(out, problem)
		state.busy = nil
		if problem then
			if state.modal and state.modal.kind == "compose" then
				state.modal.problem = problem.text
			else
				state.cx:toast("error", problem.text, problem.detail)
			end
			return
		end
		state.modal = nil
		state.confirm = nil
		state.cx:toast("success", ok)
		if after then
			after(out)
		end
		if state.page then
			load_page(state)
		else
			load_tab(state, state.tab)
		end
		load_info(state)
	end))
end

local REVIEW_FLAG = { comment = "--comment", approve = "--approve", changes = "--request-changes" }
local REVIEW_DONE = { comment = "Review submitted", approve = "Approved", changes = "Changes requested" }

local function focus_field(state: any, name: string)
	local m = state.modal
	m.focus = name
	state.cx:frame({ { "focus", "layer.compose." .. name } })
end

local function submit_compose(state: any)
	local m = state.modal
	local body = m.fields.body.text
	local n = if m.number then tostring(m.number) else nil
	if m.action == "comment" then
		if util.trim(body) == "" then
			m.problem = "Write something first."
			return
		end
		local kind = if m.page_kind == "issue" then "issue" else "pr"
		mutate(state, "Commenting…", { kind, "comment", n, "-R", m.repo, "--body-file", "-" }, { stdin = body }, "Comment posted")
	elseif m.action == "review" then
		if m.review ~= "approve" and util.trim(body) == "" then
			m.problem = if m.review == "changes" then "Say what should change." else "Write something first."
			return
		end
		mutate(state, "Submitting review…", { "pr", "review", n, "-R", m.repo, REVIEW_FLAG[m.review], "--body-file", "-" }, { stdin = body }, REVIEW_DONE[m.review] .. " on #" .. n)
	elseif m.action == "new_issue" then
		local title = util.trim(m.fields.title.text)
		if title == "" then
			m.problem = "An issue needs a title."
			focus_field(state, "title")
			return
		end
		mutate(state, "Creating issue…", { "issue", "create", "-R", m.repo, "--title", title, "--body-file", "-" }, { stdin = body }, "Issue created", function(out)
			local number = tonumber(string.match(out or "", "/issues/(%d+)"))
			if number then
				push_page(state, { kind = "issue", repo = m.repo, number = number })
			end
		end)
	elseif m.action == "release_new" then
		local tag = util.trim(m.fields.tag.text)
		if tag == "" then
			m.problem = "A release needs a tag."
			focus_field(state, "tag")
			return
		end
		local args = { "release", "create", tag, "-R", m.repo, "--title", util.trim(m.fields.title.text), "--notes-file", "-" }
		local target = util.trim(m.fields.target.text)
		if target ~= "" then
			table.insert(args, "--target")
			table.insert(args, target)
		end
		if m.draft then
			table.insert(args, "--draft")
		end
		if m.prerelease then
			table.insert(args, "--prerelease")
		end
		mutate(state, if m.draft then "Saving draft…" else "Publishing release…", args, { stdin = body }, if m.draft then "Draft saved" else "Release " .. tag .. " published")
	elseif m.action == "release_edit" then
		local args = {
			"release", "edit", m.tag, "-R", m.repo, "--title", util.trim(m.fields.title.text), "--notes-file", "-",
			"--prerelease=" .. tostring(m.prerelease == true),
		}
		mutate(state, "Updating release…", args, { stdin = body }, "Release " .. m.tag .. " updated")
	end
end

local FIELDS = {
	comment = { "body" },
	review = { "body" },
	new_issue = { "title", "body" },
	release_new = { "tag", "target", "title", "body" },
	release_edit = { "title", "body" },
}

-- Opens the writing dialog for `action`; `init` fills fields and flags.
local function open_compose(state: any, action: string, review: string?, init: any?)
	local page = state.page
	local m = {
		kind = "compose",
		action = action,
		review = review or "comment",
		repo = if page and page.repo then page.repo else state.repo,
		number = if page then page.number else nil,
		page_kind = if page then page.kind else nil,
		order = FIELDS[action],
		fields = {},
	}
	for _, name in m.order do
		m.fields[name] = util.field(init and init[name])
	end
	m.focus = m.order[1]
	for key, v in init or {} do
		if m.fields[key] == nil then
			m[key] = v
		end
	end
	if not m.repo then
		return
	end
	state.modal = m
	state.confirm = nil
	state.cx:frame({ { "focus", "layer.compose." .. m.focus } })
end

local function run_confirm(state: any)
	local c = state.confirm
	if not c or state.busy then
		return
	end
	if c.kind == "merge" then
		local args = { "pr", "merge", tostring(c.number), "-R", c.repo, "--" .. c.method }
		if c.delete then
			table.insert(args, "--delete-branch")
		end
		mutate(state, "Merging…", args, nil, "Merged #" .. c.number)
	else
		mutate(state, c.busy, c.args, nil, c.ok)
	end
end

local function toggle_star(state: any)
	local info = state.info
	if not info or state.busy then
		return
	end
	local starred = not info.starred
	state.busy = if starred then "Starring…" else "Unstarring…"
	gh.run({ "api", "-X", if starred then "PUT" else "DELETE", "user/starred/" .. state.repo }, nil, guard(state, "star", function(_, problem)
		state.busy = nil
		if problem then
			state.cx:toast("error", problem.text)
			return
		end
		info.starred = starred
		info.stars += if starred then 1 else -1
	end))
end

-- What the Releases page does to release `id` (the selected one when nil).
local function release_act(state: any, name: string, id: string?)
	local page = state.page
	if not page or page.kind ~= "releases" or state.busy then
		return
	end
	local r = find_release(page, id or page.sel)
	if id then
		page.sel = id
	end
	if name == "new_release" then
		open_compose(state, "release_new", nil, { target = if state.info then state.info.default_branch else "", prerelease = false, draft = false })
	elseif name == "more_releases" then
		if not page.more or page.more_loading then
			return
		end
		page.more_loading = true
		data.releases(page.repo, (page.n or 1) + 1, guard(state, "more.releases", function(res, problem)
			page.more_loading = false
			if problem then
				state.cx:toast("error", problem.text)
				return
			end
			for _, x in res.rows do
				table.insert(page.rows, x)
			end
			page.n, page.more = (page.n or 1) + 1, res.more
		end))
	elseif not r then
		return
	elseif name == "edit_release" then
		open_compose(state, "release_edit", nil, { title = r.name, body = r.body, tag = r.tag, prerelease = r.prerelease })
	elseif name == "publish_release" and r.draft then
		mutate(state, "Publishing…", { "release", "edit", r.tag, "-R", page.repo, "--draft=false" }, nil, "Release " .. r.tag .. " published")
	elseif name == "delete_release" then
		state.confirm = {
			kind = "close", text = "Delete release " .. (if r.name ~= "" then r.name else r.tag) .. "?", verb = "Delete release", icon = "trash",
			sub = "The release and its assets go; the tag " .. r.tag .. " stays.",
			args = { "release", "delete", r.tag, "-R", page.repo, "--yes" }, busy = "Deleting…", ok = "Release " .. r.tag .. " deleted",
		}
	end
end

local RELEASE_ACTS = { new_release = true, more_releases = true, edit_release = true, publish_release = true, delete_release = true }

-- Buttons of the release dialog that change it without sending it.
local function compose_act(state: any, name: string): boolean
	local m = state.modal
	if not m or m.kind ~= "compose" then
		return false
	end
	if name == "toggle_pre" then
		m.prerelease = not m.prerelease
	elseif name == "toggle_draft" then
		m.draft = not m.draft
	elseif name == "gen_notes" then
		local tag = util.trim(m.fields.tag and m.fields.tag.text or "")
		if tag == "" then
			m.problem = "Write the tag first; the notes cover the changes since the release before it."
			return true
		end
		m.generating = true
		data.generate_notes(m.repo, tag, util.trim(m.fields.target and m.fields.target.text or ""), guard(state, "notes", function(notes, problem)
			m.generating = false
			if problem then
				m.problem = problem.text
				return
			end
			m.fields.body = util.field(notes.body)
			if util.trim(m.fields.title.text) == "" then
				m.fields.title = util.field(notes.name)
			end
		end))
	else
		return false
	end
	return true
end

-- Page actions, by the name buttons and keys share.
local function act(state: any, name: string)
	local page = state.page
	local d = page and page.data
	if name == "browser" then
		local url = current_url(state)
		if url then
			state.cx:open(url)
		end
	elseif name == "refresh" or name == "retry" then
		if page then
			load_page(state)
			if page.log and page.log.text then
				load_log(state)
			end
		else
			load_info(state)
			if state.tab == "code" then
				if state.code.file then
					open_file(state, state.code.file.path)
				else
					load_code(state)
				end
			else
				load_list(state, state.tab)
			end
		end
		load_unread(state)
	elseif name == "back" then
		if page then
			pop_page(state)
		else
			code_up(state)
		end
	elseif name == "repo" then
		open_repo_picker(state)
	elseif name == "inbox" then
		if not (page and page.kind == "inbox") then
			push_page(state, { kind = "inbox" })
		end
	elseif name == "releases" then
		if state.repo and not (page and page.kind == "releases") then
			push_page(state, { kind = "releases", repo = state.repo })
		end
	elseif name == "readme" then
		state.cx:frame({ { "reveal", "main.view.left.readme", "start" } })
	elseif name == "license" then
		for i, e in state.code.entries or {} do
			if not e.dir and state.code.path == "" and (string.match(string.upper(e.name), "^LICEN[CS]E") or string.match(string.upper(e.name), "^COPYING")) then
				open_entry(state, tostring(i))
				break
			end
		end
	elseif (name == "stargazers" or name == "watchers" or name == "forks") and state.repo then
		state.cx:open("https://github.com/" .. state.repo .. "/" .. name)
	elseif name == "star" then
		toggle_star(state)
	elseif name == "open_repo" and state.repo then
		state.cx:open("https://github.com/" .. state.repo)
	elseif name == "fork" and state.repo then
		state.cx:open("https://github.com/" .. state.repo .. "/fork")
	elseif name == "clone" and state.repo then
		state.cx:copy("https://github.com/" .. state.repo .. ".git")
		state.cx:toast("info", "Clone URL copied")
	elseif name == "raw" and state.code.file then
		state.cx:open("https://github.com/" .. state.repo .. "/raw/" .. state.code.ref .. "/" .. state.code.file.path)
	elseif name == "copy_path" and state.code.file then
		state.cx:copy(state.code.file.path)
		state.cx:toast("info", "Path copied")
	elseif name == "commits" and state.repo then
		state.cx:open("https://github.com/" .. state.repo .. "/commits/" .. (state.code.ref or "HEAD"))
	elseif name == "new_issue" then
		if state.repo then
			open_compose(state, "new_issue")
		end
	elseif name == "more" then
		load_more(state, state.tab)
	elseif name == "mark_all" then
		data.mark_all_read(guard(state, "mark", function(_, problem)
			if problem then
				state.cx:toast("error", problem.text)
				return
			end
			state.cx:toast("success", "Marked every notification as read")
			state.unread = 0
			load_inbox(state)
		end))
	elseif not d or state.busy then
		return
	elseif name == "comment" then
		open_compose(state, "comment")
	elseif name == "log" then
		load_log(state)
	elseif page.kind == "pr" then
		local open = d.state == "OPEN"
		if name == "review" and open then
			open_compose(state, "review", "comment")
		elseif name == "approve" and open then
			open_compose(state, "review", "approve")
		elseif name == "changes" and open then
			open_compose(state, "review", "changes")
		elseif name == "merge" and open and not d.draft then
			state.confirm = { kind = "merge", number = d.number, repo = page.repo, base = d.base, method = state.merge_method, delete = state.delete_branch }
		elseif name == "ready" and open and d.draft then
			mutate(state, "Marking ready…", { "pr", "ready", tostring(d.number), "-R", page.repo }, nil, "#" .. d.number .. " is ready for review")
		elseif name == "close" and open then
			state.confirm = {
				kind = "close", text = "Close pull request #" .. d.number .. "?", verb = "Close pull request", icon = "x",
				sub = "Its branch stays; you can reopen it later.",
				args = { "pr", "close", tostring(d.number), "-R", page.repo }, busy = "Closing…", ok = "Closed #" .. d.number,
			}
		elseif name == "reopen" and d.state == "CLOSED" then
			mutate(state, "Reopening…", { "pr", "reopen", tostring(d.number), "-R", page.repo }, nil, "Reopened #" .. d.number)
		elseif name == "open_run" or name == "details" then
			local c = find_check(page)
			if c then
				local run, job = string.match(c.url, "/actions/runs/(%d+)/job/(%d+)")
				if run and name == "open_run" then
					push_page(state, { kind = "run", repo = page.repo, id = run, job = job })
				elseif c.url ~= "" then
					state.cx:open(c.url)
				end
			end
		end
	elseif page.kind == "issue" then
		if name == "close" and d.state == "OPEN" then
			state.confirm = {
				kind = "close", text = "Close issue #" .. d.number .. "?", verb = "Close issue", icon = "check",
				sub = "Closed as completed.",
				args = { "issue", "close", tostring(d.number), "-R", page.repo }, busy = "Closing…", ok = "Closed #" .. d.number,
			}
		elseif name == "reopen" and d.state ~= "OPEN" then
			mutate(state, "Reopening…", { "issue", "reopen", tostring(d.number), "-R", page.repo }, nil, "Reopened #" .. d.number)
		end
	elseif page.kind == "run" then
		local active = d.state == "running" or d.state == "queued"
		if name == "rerun_failed" and (d.state == "fail" or d.state == "cancelled") then
			mutate(state, "Re-running…", { "run", "rerun", d.id, "-R", page.repo, "--failed" }, nil, "Re-running failed jobs")
		elseif name == "rerun_all" and not active then
			mutate(state, "Re-running…", { "run", "rerun", d.id, "-R", page.repo }, nil, "Re-running every job")
		elseif name == "cancel_run" and active then
			state.confirm = {
				kind = "cancel_run", text = "Cancel this workflow run?", verb = "Cancel run", icon = "stop",
				sub = "Jobs in progress stop now.",
				args = { "run", "cancel", d.id, "-R", page.repo }, busy = "Cancelling…", ok = "Run cancelled",
			}
		end
	end
end

-- Selection ---------------------------------------------------------------------------------

local function move_in(rows: { any }, current: string?, step: number): string?
	if #rows == 0 then
		return nil
	end
	local at = 0
	for i, r in rows do
		if r.id == current then
			at = i
		end
	end
	local to = math.clamp(if at == 0 then 1 else at + step, 1, #rows)
	return rows[to].id
end

local function code_rows(code: any): { any }
	local rows = {}
	if code.path ~= "" then
		table.insert(rows, { id = "up" })
	end
	for i in code.entries or {} do
		table.insert(rows, { id = tostring(i) })
	end
	return rows
end

local function reveal(state: any, path: string)
	state.cx:frame({ { "reveal", path, "nearest" } })
end

local function move(state: any, step: number)
	local page = state.page
	if not page then
		local tab = state.tab
		if tab == "code" then
			local code = state.code
			if code.file then
				return
			end
			code.sel = move_in(code_rows(code), code.sel, step)
			if code.sel then
				reveal(state, views.ROWS.code .. code.sel)
			end
		else
			local L = state.lists[tab]
			L.sel = move_in(L.rows or {}, L.sel, step)
			if L.sel then
				reveal(state, views.ROWS[tab] .. L.sel)
			end
		end
		return
	end
	if page.kind == "releases" then
		page.sel = move_in(page.rows or {}, page.sel, step)
		if page.sel then
			reveal(state, "main.view.r" .. page.sel)
		end
		return
	end
	if page.kind == "inbox" then
		local L = state.inbox
		L.sel = move_in(L.rows or {}, L.sel, step)
		if L.sel then
			reveal(state, "main.view.list.r" .. L.sel)
		end
		return
	end
	local d = page.data
	if not d then
		return
	end
	if (page.kind == "pr" and page.sub == "files") or page.kind == "commit" then
		local rows = {}
		for _, f in d.files do
			table.insert(rows, { id = f.path })
		end
		page.file = move_in(rows, page.file, step)
	elseif page.kind == "pr" and page.sub == "checks" then
		local before = page.check
		page.check = move_in(d.checks, page.check, step)
		if page.check ~= before then
			load_check_job(state)
		end
	elseif page.kind == "pr" and page.sub == "commits" then
		local rows = {}
		for i = #d.commits, 1, -1 do
			table.insert(rows, d.commits[i])
		end
		page.commit = move_in(rows, page.commit, step)
	elseif page.kind == "run" then
		local before = page.job
		page.job = move_in(d.jobs, page.job, step)
		if page.job ~= before then
			page.log = nil
		end
	end
end

local function cycle(list: { string }, current: string, step: number): string
	local at = table.find(list, current) or 1
	return list[(at - 1 + step) % #list + 1]
end

local function set_tab(state: any, tab: string)
	if state.tab == tab and not state.page then
		return
	end
	state.tab = tab
	state.search = nil
	local L = state.lists[tab]
	if tab == "code" then
		load_tab(state, tab)
	elseif not L.rows or not L.fetched or os.time() - L.fetched > 30 then
		load_list(state, tab)
	end
end

-- Leaves the pages for repository tab `tab`, as its tab under a page does.
local function leave_to_tab(state: any, tab: string)
	state.pages = {}
	sync_page(state)
	state.confirm = nil
	state.tab = tab
	load_tab(state, tab)
end

local function set_list_state(state: any, tab: string, value: string)
	local L = state.lists[tab]
	if L.state ~= value then
		L.state = value
		L.rows, L.problem, L.sel = nil, nil, nil
		load_list(state, tab)
	end
end

local function set_actions_filter(state: any, workflow: string?, status: string?)
	local L = state.lists.actions
	if workflow ~= nil then
		L.workflow = if workflow == "" then nil else workflow
	end
	if status ~= nil then
		L.status = status
	end
	L.rows, L.problem, L.sel = nil, nil, nil
	load_list(state, "actions")
end

local function set_inbox_filter(state: any, filter: string)
	local L = state.inbox
	if L.filter ~= filter then
		L.filter = filter
		L.rows, L.problem, L.sel = nil, nil, nil
		load_inbox(state)
	end
end

-- Keys --------------------------------------------------------------------------------------

local REVIEWS = { "comment", "approve", "changes" }

local function key_compose(state: any, key: any): boolean?
	local m = state.modal
	if key.name == "escape" then
		state.modal = nil
		return true
	end
	if key.name == "enter" and (key.ctrl or key.meta) then
		submit_compose(state)
		return true
	end
	if key.name == "tab" then
		if m.action == "review" then
			m.review = cycle(REVIEWS, m.review, if key.shift then -1 else 1)
			m.problem = nil
		elseif #m.order > 1 then
			focus_field(state, cycle(m.order, m.focus, if key.shift then -1 else 1))
		end
		return true
	end
	if m.focus ~= "body" and key.name == "enter" then
		focus_field(state, cycle(m.order, m.focus, 1))
		return true
	end
	if util.field_key(m.fields[m.focus], key, m.focus == "body") then
		m.problem = nil
		return true
	end
	return false
end

local function key_confirm(state: any, key: any): boolean?
	local c = state.confirm
	local ch = key.text or key.name
	if key.name == "escape" then
		state.confirm = nil
	elseif key.name == "enter" then
		run_confirm(state)
	elseif c.kind == "merge" and (ch == "1" or ch == "2" or ch == "3") then
		c.method = ({ "squash", "merge", "rebase" })[tonumber(ch)]
		state.merge_method = c.method
	elseif c.kind == "merge" and ch == "d" then
		c.delete = not c.delete
		state.delete_branch = c.delete
	else
		return false
	end
	return true
end

local function begin_search(state: any)
	local L = state.lists[state.tab]
	if not L or state.tab == "actions" then
		return
	end
	state.search = { tab = state.tab, field = util.field(L.query) }
	state.cx:frame({ { "focus", "main.view.bar.q.q" } })
end

local function apply_search(state: any)
	local s = state.search
	state.search = nil
	state.cx:frame({ { "focus", nil } })
	local L = state.lists[s.tab]
	local q = util.trim(s.field.text)
	if L.query ~= q then
		L.query = q
		L.rows, L.problem, L.sel = nil, nil, nil
		load_list(state, s.tab)
	end
end

local function key_search(state: any, key: any): boolean?
	if key.name == "escape" then
		state.search = nil
		state.cx:frame({ { "focus", nil } })
		return true
	elseif key.name == "enter" then
		apply_search(state)
		return true
	end
	return util.field_key(state.search.field, key, false)
end

local SUBS = { "conversation", "commits", "checks", "files" }

local PR_KEYS = { c = "comment", v = "review", a = "approve", x = "changes", m = "merge", w = "ready", l = "log" }
local RUN_KEYS = { f = "rerun_failed", F = "rerun_all", l = "log" }

local function key_page(state: any, key: any, ch: string): boolean?
	local page = state.page
	if key.name == "escape" or key.name == "backspace" or ch == "h" then
		pop_page(state)
	elseif key.name == "up" or ch == "k" then
		move(state, -1)
	elseif key.name == "down" or ch == "j" then
		move(state, 1)
	elseif key.name == "page_up" then
		move(state, -10)
	elseif key.name == "page_down" then
		move(state, 10)
	elseif page.kind ~= "pr" and page.kind ~= "inbox" and page.repo == state.repo and (ch == "1" or ch == "2" or ch == "3" or ch == "4") then
		leave_to_tab(state, views.TABS[tonumber(ch)])
	elseif page.kind == "releases" then
		if ch == "n" then
			release_act(state, "new_release", nil)
		elseif ch == "e" then
			release_act(state, "edit_release", nil)
		elseif ch == "P" then
			release_act(state, "publish_release", nil)
		elseif ch == "X" then
			release_act(state, "delete_release", nil)
		elseif ch == "L" then
			release_act(state, "more_releases", nil)
		else
			return false
		end
	elseif page.kind == "inbox" then
		local L = state.inbox
		if key.name == "enter" then
			open_row(state, L.sel)
		elseif ch == "s" or ch == "S" then
			set_inbox_filter(state, cycle(views.INBOX_FILTERS, L.filter, if ch == "S" then -1 else 1))
		elseif ch == "m" then
			for _, r in L.rows or {} do
				if r.id == L.sel and r.unread and r.thread then
					r.unread = false
					state.unread = math.max(0, (state.unread or 1) - 1)
					data.mark_read(r.thread, function() end)
				end
			end
		elseif ch == "M" then
			act(state, "mark_all")
		else
			return false
		end
	elseif page.kind == "pr" then
		if key.name == "tab" or ch == "]" or ch == "[" then
			set_sub(state, cycle(SUBS, page.sub, if key.shift or ch == "[" then -1 else 1))
		elseif ch == "1" or ch == "2" or ch == "3" or ch == "4" then
			set_sub(state, SUBS[tonumber(ch)])
		elseif key.name == "enter" then
			if page.sub == "checks" then
				act(state, "open_run")
			elseif page.sub == "commits" then
				open_row(state, page.commit)
			end
		elseif ch == "X" and page.data then
			act(state, if page.data.state == "OPEN" then "close" else "reopen")
		elseif PR_KEYS[ch] then
			act(state, PR_KEYS[ch])
		else
			return false
		end
	elseif page.kind == "issue" then
		if ch == "c" then
			act(state, "comment")
		elseif ch == "X" and page.data then
			act(state, if page.data.state == "OPEN" then "close" else "reopen")
		else
			return false
		end
	elseif page.kind == "run" then
		if key.name == "enter" then
			act(state, "log")
		elseif ch == "X" then
			act(state, "cancel_run")
		elseif RUN_KEYS[ch] then
			act(state, RUN_KEYS[ch])
		else
			return false
		end
	else
		return false
	end
	return true
end

local function key_repo_view(state: any, key: any, ch: string): boolean?
	local tab = state.tab
	if key.name == "tab" or ch == "]" or ch == "[" then
		set_tab(state, cycle(views.TABS, tab, if key.shift or ch == "[" then -1 else 1))
	elseif ch == "1" or ch == "2" or ch == "3" or ch == "4" then
		set_tab(state, views.TABS[tonumber(ch)])
	elseif key.name == "up" or ch == "k" then
		move(state, -1)
	elseif key.name == "down" or ch == "j" then
		move(state, 1)
	elseif key.name == "page_up" then
		move(state, -10)
	elseif key.name == "page_down" then
		move(state, 10)
	elseif key.name == "home" or ch == "g" then
		move(state, -100000)
	elseif key.name == "end" or ch == "G" then
		move(state, 100000)
	elseif key.name == "enter" then
		if tab == "code" then
			open_entry(state, state.code.sel)
		else
			open_row(state, state.lists[tab].sel)
		end
	elseif tab == "code" and (key.name == "backspace" or key.name == "escape" or ch == "h") then
		return code_up(state)
	elseif (tab == "issues" or tab == "pulls") and ch == "/" then
		begin_search(state)
	elseif (tab == "issues" or tab == "pulls") and (ch == "s" or ch == "S") then
		local L = state.lists[tab]
		set_list_state(state, tab, if L.state == "open" then "closed" else "open")
	elseif ch == "t" then
		act(state, "releases")
	elseif tab == "issues" and ch == "n" then
		act(state, "new_issue")
	elseif (tab == "issues" or tab == "pulls") and ch == "L" then
		load_more(state, tab)
	elseif tab == "actions" and (ch == "s" or ch == "S") then
		local L = state.lists.actions
		set_actions_filter(state, nil, cycle({ "", "failure", "in_progress" }, L.status, if ch == "S" then -1 else 1))
	elseif tab == "actions" and (ch == "w" or ch == "W") then
		local L = state.lists.actions
		local ids = { "" }
		for _, w in L.workflows or {} do
			table.insert(ids, w.id)
		end
		set_actions_filter(state, cycle(ids, L.workflow or "", if ch == "W" then -1 else 1), nil)
	else
		return false
	end
	return true
end

-- Background refresh -------------------------------------------------------------------------

local function tick(state: any)
	if not alive(state) then
		return
	end
	state.timer = tern.timer(TICK_MS, function()
		state.timer = nil
		if not alive(state) then
			return
		end
		state.ticks += 1
		if not state.modal and not state.busy and not state.search then
			local page = state.page
			if page and page.data and not page.loading then
				local d = page.data
				local busy_run = page.kind == "run" and (d.state == "running" or d.state == "queued")
				local busy_pr = page.kind == "pr" and select(1, data.ci(d.checks)) == "pending"
				if busy_run or busy_pr then
					load_page(state)
				end
			elseif not page and state.ticks % LIST_TICKS == 0 and state.tab ~= "code" then
				load_list(state, state.tab)
			end
			if state.ticks % LIST_TICKS == 0 then
				load_unread(state)
			end
			state.cx:render()
		end
		tick(state)
	end)
end

-- Events ----------------------------------------------------------------------------------------

local function ends(id: string, suffix: string): boolean
	return string.sub(id, -#suffix) == suffix
end

local function on_select(state: any, id: string, item: any)
	local page = state.page
	item = tostring(item)
	if id == "main.nav" then
		if page then
			leave_to_tab(state, item)
		else
			set_tab(state, item)
		end
	elseif id == "main.sub" and page then
		set_sub(state, item)
	elseif ends(id, ".crumbs") then
		state.code.file = nil
		set_path(state, if item == "/" then "" else item)
	elseif ends(id, ".workflows") then
		set_actions_filter(state, string.match(item, "%.w(%d+)$") or "", nil)
	elseif ends(id, ".status") then
		set_actions_filter(state, nil, if item == "all" then "" else item)
	elseif ends(id, ".filter") and page and page.kind == "inbox" then
		set_inbox_filter(state, item)
	elseif ends(id, ".checks") and page then
		local c = string.match(item, "%.c(%d+)$")
		if c and c ~= page.check then
			page.check = c
			load_check_job(state)
		end
	elseif ends(id, ".files") and page and page.data then
		local i = tonumber(string.match(item, "%.f(%d+)$") or "")
		local f = i and page.data.files[i]
		if f then
			page.file = f.path
		end
	elseif ends(id, ".jobs") and page and page.data then
		local i = tonumber(string.match(item, "%.j(%d+)$") or "")
		local j = i and page.data.jobs[i]
		if j and j.id ~= page.job then
			page.job = j.id
			page.log = nil
		end
	elseif ends(id, ".method") and state.confirm then
		state.confirm.method = item
		state.merge_method = item
	elseif ends(id, ".type") and state.modal and state.modal.action == "review" then
		state.modal.review = item
	elseif ends(id, ".recent") and state.modal and state.modal.kind == "repo" then
		local i = tonumber(string.match(item, "%.r(%d+)$") or "")
		if i then
			pick_repo(state, i)
		end
	end
end

local function on_activate(state: any, id: string, item: any)
	local page = state.page
	item = tostring(item)
	if page and ends(id, ".checks") then
		act(state, "open_run")
	elseif page and ends(id, ".jobs") then
		on_select(state, id, item)
		load_log(state)
	end
end

local function on_action(state: any, ev: any, cx: any)
	local name, value = ev.act, ev.value
	if name == "pick" or name == "open" then
		local id = tostring(value)
		local page = state.page
		if page and page.kind == "inbox" then
			state.inbox.sel = id
		elseif page and page.kind == "releases" then
			page.sel = id
		elseif page and page.kind == "pr" then
			page.commit = id
		elseif not page and state.tab == "code" then
			state.code.sel = id
		elseif not page then
			state.lists[state.tab].sel = id
		end
		if name == "open" then
			open_row(state, id)
		end
	elseif RELEASE_ACTS[name] then
		release_act(state, name, if value ~= nil then tostring(value) else nil)
	elseif compose_act(state, name) then
		return
	elseif name == "state" then
		set_list_state(state, state.tab, tostring(value))
	elseif name == "sub" and state.page then
		set_sub(state, tostring(value))
	elseif name == "cancel" then
		state.modal = nil
		state.confirm = nil
	elseif name == "submit" then
		submit_compose(state)
	elseif name == "confirm" then
		run_confirm(state)
	elseif name == "toggle_delete" and state.confirm then
		state.confirm.delete = not state.confirm.delete
		state.delete_branch = state.confirm.delete
	elseif name == "clear" then
		local L = state.lists[state.tab]
		state.search = nil
		if L and L.query ~= "" then
			L.query = ""
			L.rows, L.problem, L.sel = nil, nil, nil
			load_list(state, state.tab)
		end
	else
		act(state, name)
	end
end

local function on_change(state: any, id: string, value: any)
	value = tostring(value)
	if ends(id, ".branch") then
		local code = state.code
		if value ~= code.ref then
			code.ref = value
			code.file, code.entries, code.details, code.problem, code.sel = nil, nil, nil, nil, nil
			load_code(state)
		end
	elseif ends(id, ".method") then
		state.merge_method = value
	end
end

-- The block ------------------------------------------------------------------------------------

tern.block.define("app", {
	font = "sans",
	features = { "edit" },

	init = function(cx, args, saved)
		local previous = running[cx.pane]
		if previous and previous.timer then
			previous.timer:cancel()
		end
		saved = if type(saved) == "table" then saved else {}
		local state
		state = {
			cx = cx,
			redraw = function()
				if alive(state) then
					cx:render()
				end
			end,
			seq = 0,
			req = {},
			ticks = 0,
			repo = nil,
			info = nil,
			recent = if type(saved.recent) == "table" then saved.recent else {},
			tab = if type(saved.tab) == "string" and table.find(views.TABS, saved.tab) then saved.tab else "code",
			code = new_code(),
			lists = new_lists(),
			inbox = { filter = "unread", rows = nil, problem = nil, sel = nil },
			unread = nil,
			pages = {},
			page = nil,
			modal = nil,
			confirm = nil,
			search = nil,
			busy = nil,
			merge_method = if saved.merge_method == "merge" or saved.merge_method == "rebase" then saved.merge_method else "squash",
			delete_branch = saved.delete_branch ~= false,
		}
		running[cx.pane] = state

		-- The repository: an OWNER/NAME argument, the last one shown, or the
		-- repository of the folder the block opened in.
		local arg = args[1]
		local dir = args[2] or cx.cwd
		if type(arg) == "string" and string.match(arg, REPO_PATTERN) then
			set_repo(state, arg)
		elseif type(saved.repo) == "string" then
			set_repo(state, saved.repo)
		else
			if type(arg) == "string" and arg ~= "" then
				dir = arg
			end
			if dir then
				state.resolving = true
				data.repo_of(dir, guard(state, "resolve", function(repo, problem)
					state.resolving = false
					if repo then
						set_repo(state, repo)
					else
						state.repo_problem = { text = "This folder is not a GitHub repository. Press p to pick one.", detail = problem and problem.text }
					end
				end))
			end
		end
		load_unread(state)
		tick(state)
		return state
	end,

	title = function(state)
		local page = state.page
		if page then
			if page.kind == "inbox" then
				return "Notifications"
			elseif page.kind == "releases" then
				return "Releases · " .. page.repo
			elseif page.kind == "run" then
				return "Run · " .. (if page.data then page.data.workflow else page.id)
			elseif page.kind == "commit" then
				return "Commit " .. string.sub(page.sha, 1, 7)
			end
			return (if page.kind == "pr" then "PR #" else "Issue #") .. page.number
		end
		return if state.repo then "GitHub · " .. state.repo else "GitHub"
	end,

	view = function(state, cx)
		local v = views.render(state)
		-- A new place starts at its top, as a GitHub page does; back on a list,
		-- its selected row shows.
		local p = state.page
		local where = if p
			then tostring(p) .. "|" .. tostring(p.sub)
			else tostring(state.repo) .. "|" .. state.tab .. "|" .. state.code.path .. "|" .. tostring(state.code.file)
		if where ~= state.where then
			local first = state.where == nil
			state.where = where
			if not first then
				local ops = { { "reveal", if p and not (p.kind ~= "inbox" and p.repo == state.repo) then "main.top" else "main.head", "start" } }
				if not p then
					local sel = if state.tab == "code" then state.code.sel else state.lists[state.tab].sel
					if sel then
						table.insert(ops, { "reveal", views.ROWS[state.tab] .. sel, "nearest" })
					end
				end
				cx:frame(ops)
			end
		end
		return v
	end,

	key = function(state, key, _cx)
		if state.modal then
			if state.modal.kind == "repo" then
				return key_repo(state, key)
			end
			return key_compose(state, key)
		end
		if state.search then
			return key_search(state, key)
		end
		if state.confirm then
			local used = key_confirm(state, key)
			if used ~= false then
				return used
			end
		end
		if key.ctrl or key.meta or key.alt then
			return false
		end
		local ch = key.text or key.name
		if ch == "r" then
			act(state, "refresh")
			return true
		elseif ch == "o" then
			act(state, "browser")
			return false
		elseif ch == "p" then
			act(state, "repo")
			return true
		elseif ch == "i" then
			act(state, "inbox")
			return true
		end
		if state.page then
			return key_page(state, key, ch)
		end
		return key_repo_view(state, key, ch)
	end,

	event = function(state, ev, cx)
		local id = if type(ev.id) == "string" then ev.id else ""
		if ev.ev == "edit" then
			local m = state.modal
			if m then
				local f
				if m.kind == "repo" then
					f = m.query
				else
					local name = string.match(id, "%.([%w_]+)$")
					if name and m.fields[name] then
						m.focus = name
					end
					f = m.fields[m.focus]
				end
				if util.field_edit(f, ev) and m.kind == "repo" then
					repo_query_changed(state)
				end
			elseif state.search then
				util.field_edit(state.search.field, ev)
			end
			return
		end
		if ev.ev == "focus" then
			if state.modal and state.modal.kind == "compose" then
				local name = string.match(id, "%.([%w_]+)$")
				if name and state.modal.fields[name] then
					state.modal.focus = name
				end
				cx:frame({ { "focus", id } })
			elseif not state.modal and ends(id, ".bar.q.q") then
				begin_search(state)
			end
			return
		end
		if ev.ev == "select" then
			on_select(state, id, ev.item)
		elseif ev.ev == "activate" then
			on_activate(state, id, ev.item)
		elseif ev.ev == "change" then
			on_change(state, id, ev.value)
		elseif ev.ev == "action" then
			on_action(state, ev, cx)
		end
	end,

	save = function(state)
		return {
			repo = state.repo,
			recent = state.recent,
			tab = state.tab,
			merge_method = state.merge_method,
			delete_branch = state.delete_branch,
		}
	end,
})

--!nonstrict
-- The `app` block: a repository's pull requests, issues and workflow runs,
-- and the inbox across repositories, read and changed through the GitHub CLI.

local data = require("./lib/data")
local gh = require("./lib/gh")
local util = require("./lib/util")
local views = require("./lib/views")

local TICK_MS = 20 * 1000 -- an open page with work in progress refreshes this often
local LIST_TICKS = 6 -- the shown list refreshes every LIST_TICKS ticks
local RECENT_MAX = 12
local LOG_LINES = 400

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

-- Lists ---------------------------------------------------------------------

local function new_list(filter: string): any
	return { rows = nil, problem = nil, loading = false, fetched = nil, filter = filter }
end

local function keep_selection(state: any, tab: string)
	local rows = state.lists[tab].rows or {}
	for _, r in rows do
		if r.id == state.sel[tab] then
			return
		end
	end
	state.sel[tab] = if rows[1] then rows[1].id else nil
end

local function load_list(state: any, tab: string)
	local L = state.lists[tab]
	if tab ~= "inbox" and not state.repo then
		return
	end
	L.loading = true
	local done = guard(state, "list." .. tab, function(rows, problem)
		L.loading = false
		if problem then
			L.problem = problem
			return
		end
		L.rows, L.problem, L.fetched = rows, nil, os.time()
		keep_selection(state, tab)
	end)
	if tab == "pulls" then
		data.pulls(state.repo, L.filter, done)
	elseif tab == "issues" then
		data.issues(state.repo, L.filter, done)
	elseif tab == "actions" then
		data.runs(state.repo, L.filter, done)
	elseif L.filter == "review" then
		data.search_prs("--review-requested=@me", done)
	elseif L.filter == "mine" then
		data.search_prs("--author=@me", done)
	else
		data.notifications(L.filter == "all", done)
	end
end

local function selected_row(state: any): any
	local L = state.lists[state.tab]
	for _, r in L.rows or {} do
		if r.id == state.sel[state.tab] then
			return r
		end
	end
	return nil
end

-- Pages ---------------------------------------------------------------------

local function load_diff(state: any)
	local page = state.page
	page.diff_problem = nil
	data.diff(page.repo, page.number, guard(state, "diff", function(files, problem)
		if state.page ~= page then
			return
		end
		page.diff, page.diff_problem = files, problem
	end))
end

local function load_log(state: any)
	local page = state.page
	if not page or page.kind ~= "run" or not page.data or not page.job then
		return
	end
	local job
	for _, j in page.data.jobs do
		if j.id == page.job then
			job = j
		end
	end
	if not job or (#job.steps == 0 and job.state ~= "running" and job.state ~= "queued") then
		return
	end
	local failed = job.state == "fail"
	page.log, page.log_problem, page.log_loading, page.log_failed = nil, nil, true, failed
	local job_id = job.id
	data.job_log(page.repo, job_id, failed, guard(state, "log", function(text, problem)
		if state.page ~= page or page.job ~= job_id then
			return
		end
		page.log_loading = false
		if problem then
			page.log_problem = problem
			return
		end
		page.log, page.log_hidden = util.last_lines(text, LOG_LINES)
	end))
end

local function load_page(state: any)
	local page = state.page
	if not page then
		return
	end
	page.loading = true
	local done = guard(state, "page", function(d, problem)
		if state.page ~= page then
			return
		end
		page.loading = false
		if problem then
			page.problem = problem
			return
		end
		page.data, page.problem, page.fetched = d, nil, os.time()
		if page.kind == "pr" then
			local found = false
			for _, f in d.files do
				found = found or f.path == page.file
			end
			if not found then
				page.file = if d.files[1] then d.files[1].path else nil
			end
			if not d.checks[tonumber(page.check or "") or 0] then
				page.check = if d.checks[1] then "1" else nil
			end
		elseif page.kind == "run" then
			local found = false
			for _, j in d.jobs do
				found = found or j.id == page.job
			end
			if not found then
				page.job = if d.jobs[1] then d.jobs[1].id else nil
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
	else
		data.run(page.repo, page.id, done)
	end
end

local function open_page(state: any, page: any)
	page.sub = page.sub or "conversation"
	state.page = page
	state.confirm = nil
	load_page(state)
end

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
		for _, tab in { "pulls", "issues", "actions" } do
			local filter = state.lists[tab].filter
			state.lists[tab] = new_list(filter)
			state.sel[tab] = nil
		end
	end
	remember(state, repo)
	state.page = nil
	if state.tab == "inbox" then
		state.tab = "pulls"
	end
	load_list(state, state.tab)
end

-- Opens what a list row stands for: a page, or the browser for kinds without one.
local function open_row(state: any, row: any)
	if not row then
		return
	end
	local tab = state.tab
	if tab == "pulls" then
		open_page(state, { kind = "pr", repo = state.repo, number = row.number })
	elseif tab == "issues" then
		open_page(state, { kind = "issue", repo = state.repo, number = row.number })
	elseif tab == "actions" then
		open_page(state, { kind = "run", repo = state.repo, id = row.id })
	else
		if row.unread and row.thread then
			row.unread = false
			data.mark_read(row.thread, function() end)
		end
		if row.kind == "PullRequest" and row.number then
			open_page(state, { kind = "pr", repo = row.repo, number = row.number })
		elseif row.kind == "Issue" and row.number then
			open_page(state, { kind = "issue", repo = row.repo, number = row.number })
		else
			state.cx:open(row.url)
		end
	end
end

-- The web page of what is in front of the user.
local function current_url(state: any): string?
	local page = state.page
	if page then
		if page.data then
			if page.kind == "run" and page.job and page.sub ~= "run" then
				for _, j in page.data.jobs do
					if j.id == page.job and j.url ~= "" then
						return j.url
					end
				end
			end
			return page.data.url
		end
		return nil
	end
	local row = selected_row(state)
	if row then
		return row.url
	end
	if state.repo then
		local suffix = { pulls = "/pulls", issues = "/issues", actions = "/actions", inbox = "" }
		if state.tab == "inbox" then
			return "https://github.com/notifications"
		end
		return "https://github.com/" .. state.repo .. suffix[state.tab]
	end
	return nil
end

-- Mutations -----------------------------------------------------------------

-- Runs `gh args…` for a change, with `label` in the head while it runs; on
-- success toasts `ok` and reloads the page and the list.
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
		load_page(state)
		load_list(state, state.tab)
	end))
end

local function submit_compose(state: any)
	local m = state.modal
	local body = m.body.text
	local n = if m.number then tostring(m.number) else nil
	if m.action == "comment" then
		if util.trim(body) == "" then
			m.problem = "Write something first."
			return
		end
		local kind = if m.page_kind == "issue" then "issue" else "pr"
		mutate(state, "Commenting…", { kind, "comment", n, "-R", m.repo, "--body-file", "-" }, { stdin = body }, "Comment posted")
	elseif m.action == "approve" then
		mutate(state, "Approving…", { "pr", "review", n, "-R", m.repo, "--approve", "--body-file", "-" }, { stdin = body }, "Approved #" .. n)
	elseif m.action == "changes" then
		if util.trim(body) == "" then
			m.problem = "Say what should change."
			return
		end
		mutate(state, "Requesting changes…", { "pr", "review", n, "-R", m.repo, "--request-changes", "--body-file", "-" }, { stdin = body }, "Changes requested on #" .. n)
	elseif m.action == "new_issue" then
		local title = util.trim(m.title.text)
		if title == "" then
			m.problem = "An issue needs a title."
			m.focus = "title"
			state.cx:frame({ { "focus", "layer.compose.title" } })
			return
		end
		mutate(state, "Creating issue…", { "issue", "create", "-R", m.repo, "--title", title, "--body-file", "-" }, { stdin = body }, "Issue created", function(out)
			local number = tonumber(string.match(out or "", "/issues/(%d+)"))
			if number then
				open_page(state, { kind = "issue", repo = m.repo, number = number })
			end
		end)
	end
end

local function open_compose(state: any, action: string)
	local page = state.page
	local m = {
		kind = "compose",
		action = action,
		repo = if page then page.repo else state.repo,
		number = if page then page.number else nil,
		page_kind = if page then page.kind else nil,
		body = util.field(),
		title = util.field(),
		focus = if action == "new_issue" then "title" else "body",
	}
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
			if page.kind == "run" and page.log then
				load_log(state)
			end
		else
			load_list(state, state.tab)
		end
	elseif name == "back" then
		state.page = nil
		state.confirm = nil
		load_list(state, state.tab)
	elseif name == "repo" then
		local m = { kind = "repo", query = util.field(), matches = state.recent, index = 1 }
		state.modal = m
		state.cx:frame({ { "focus", "layer.repo.query" } })
	elseif name == "new_issue" then
		if state.repo then
			open_compose(state, "new_issue")
		end
	elseif name == "mark_all" then
		data.mark_all_read(guard(state, "mark", function(_, problem)
			if problem then
				state.cx:toast("error", problem.text)
				return
			end
			state.cx:toast("success", "Marked every notification read")
			load_list(state, "inbox")
		end))
	elseif not d or state.busy then
		return
	elseif name == "comment" then
		open_compose(state, "comment")
	elseif page.kind == "pr" and d.state == "OPEN" then
		if name == "approve" then
			open_compose(state, "approve")
		elseif name == "changes" then
			open_compose(state, "changes")
		elseif name == "merge" and not d.draft then
			state.confirm = { kind = "merge", number = d.number, repo = page.repo, base = d.base, method = state.merge_method, delete = state.delete_branch }
		elseif name == "ready" and d.draft then
			mutate(state, "Marking ready…", { "pr", "ready", tostring(d.number), "-R", page.repo }, nil, "#" .. d.number .. " is ready for review")
		elseif name == "close" then
			state.confirm = {
				kind = "close", text = "Close #" .. d.number .. " without merging?", verb = "Close", icon = "x",
				sub = "The branch stays; you can reopen it later.",
				args = { "pr", "close", tostring(d.number), "-R", page.repo }, busy = "Closing…", ok = "Closed #" .. d.number,
			}
		end
	elseif page.kind == "pr" and name == "reopen" and d.state == "CLOSED" then
		mutate(state, "Reopening…", { "pr", "reopen", tostring(d.number), "-R", page.repo }, nil, "Reopened #" .. d.number)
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
				kind = "cancel_run", text = "Cancel this run?", verb = "Cancel run", icon = "stop",
				sub = "Jobs in progress stop now.",
				args = { "run", "cancel", d.id, "-R", page.repo }, busy = "Cancelling…", ok = "Run cancelled",
			}
		elseif name == "log" then
			load_log(state)
		end
	end
end

-- Selection -----------------------------------------------------------------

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

local function move(state: any, step: number)
	local page = state.page
	if not page then
		state.sel[state.tab] = move_in(state.lists[state.tab].rows or {}, state.sel[state.tab], step)
		return
	end
	local d = page.data
	if not d then
		return
	end
	if page.kind == "pr" and page.sub == "files" then
		page.file = move_in(d.files, page.file, step)
	elseif page.kind == "pr" and page.sub == "checks" then
		local ids = {}
		for i in d.checks do
			table.insert(ids, { id = tostring(i) })
		end
		page.check = move_in(ids, page.check, step)
	elseif page.kind == "run" then
		local before = page.job
		page.job = move_in(d.jobs, page.job, step)
		if page.job ~= before then
			page.log, page.log_problem, page.log_loading = nil, nil, false
		end
	end
end

-- The run and job a check's details url names, when it is an Actions job.
local function open_check(state: any)
	local page = state.page
	local c = page.data.checks[tonumber(page.check or "") or 0]
	if not c then
		return
	end
	local run, job = string.match(c.url, "/actions/runs/(%d+)/job/(%d+)")
	if run then
		open_page(state, { kind = "run", repo = page.repo, id = run, job = job })
	elseif c.url ~= "" then
		state.cx:open(c.url)
	end
end

local function set_sub(state: any, sub: string)
	local page = state.page
	page.sub = sub
	if sub == "files" and not page.diff then
		load_diff(state)
	end
end

local function cycle(list: { string }, current: string, step: number): string
	local at = table.find(list, current) or 1
	return list[(at - 1 + step) % #list + 1]
end

local function set_filter(state: any, filter: string)
	local L = state.lists[state.tab]
	if L.filter ~= filter then
		L.filter = filter
		L.rows = nil
		L.problem = nil
		load_list(state, state.tab)
	end
end

local function set_tab(state: any, tab: string)
	state.tab = tab
	local L = state.lists[tab]
	if not L.rows or not L.fetched or os.time() - L.fetched > 30 then
		load_list(state, tab)
	end
end

-- Keys ----------------------------------------------------------------------

local function repo_matches(state: any)
	local m = state.modal
	local q = string.lower(util.trim(m.query.text))
	local out = {}
	for _, r in state.recent do
		if q == "" or string.find(string.lower(r), q, 1, true) then
			table.insert(out, r)
		end
	end
	m.matches = out
	m.index = 1
end

local function key_repo(state: any, key: any): boolean?
	local m = state.modal
	if key.name == "escape" then
		state.modal = nil
	elseif key.name == "up" then
		m.index = math.max(1, m.index - 1)
	elseif key.name == "down" then
		m.index = math.min(#m.matches, m.index + 1)
	elseif key.name == "enter" then
		local typed = util.trim(m.query.text)
		local pick = if string.match(typed, "^[%w%-%._]+/[%w%-%._]+$") then typed else m.matches[m.index]
		if typed ~= "" and not string.match(typed, "^[%w%-%._]+/[%w%-%._]+$") and not pick then
			return true
		end
		if pick then
			state.modal = nil
			set_repo(state, pick)
		end
	elseif util.field_key(m.query, key, false) then
		repo_matches(state)
	else
		return false
	end
	return true
end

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
	if key.name == "tab" and m.action == "new_issue" then
		m.focus = if m.focus == "title" then "body" else "title"
		state.cx:frame({ { "focus", "layer.compose." .. m.focus } })
		return true
	end
	if m.focus == "title" and key.name == "enter" then
		m.focus = "body"
		state.cx:frame({ { "focus", "layer.compose.body" } })
		return true
	end
	local f = if m.focus == "title" then m.title else m.body
	if util.field_key(f, key, m.focus == "body") then
		m.problem = nil
		return true
	end
	return false
end

local function key_confirm(state: any, key: any): boolean?
	local c = state.confirm
	local k = key.text or key.name
	if key.name == "escape" then
		state.confirm = nil
	elseif key.name == "enter" then
		run_confirm(state)
	elseif c.kind == "merge" and (k == "1" or k == "2" or k == "3") then
		c.method = ({ "squash", "merge", "rebase" })[tonumber(k)]
		state.merge_method = c.method
	elseif c.kind == "merge" and k == "d" then
		c.delete = not c.delete
		state.delete_branch = c.delete
	else
		return false
	end
	return true
end

local PAGE_KEYS = {
	c = "comment",
	a = "approve",
	x = "changes",
	m = "merge",
	w = "ready",
	f = "rerun_failed",
	F = "rerun_all",
	l = "log",
}

local function key_page(state: any, key: any, k: string): boolean?
	local page = state.page
	if key.name == "escape" or key.name == "backspace" or k == "h" then
		act(state, "back")
	elseif key.name == "tab" or k == "]" or k == "[" then
		if page.kind == "pr" then
			local step = if key.shift or k == "[" then -1 else 1
			set_sub(state, cycle({ "conversation", "files", "checks" }, page.sub, step))
		end
	elseif key.name == "up" or k == "k" then
		move(state, -1)
	elseif key.name == "down" or k == "j" then
		move(state, 1)
	elseif key.name == "page_up" then
		move(state, -10)
	elseif key.name == "page_down" then
		move(state, 10)
	elseif key.name == "enter" then
		if page.kind == "pr" and page.sub == "checks" and page.data then
			open_check(state)
		elseif page.kind == "run" then
			load_log(state)
		end
	elseif k == "X" then
		local d = page.data
		if not d then
			return true
		end
		if page.kind == "run" then
			act(state, "cancel_run")
		else
			act(state, if d.state == "OPEN" then "close" else "reopen")
		end
	elseif k == "1" or k == "2" or k == "3" then
		if page.kind == "pr" then
			set_sub(state, ({ "conversation", "files", "checks" })[tonumber(k)])
		end
	elseif PAGE_KEYS[k] then
		act(state, PAGE_KEYS[k])
	else
		return false
	end
	return true
end

local function key_list(state: any, key: any, k: string): boolean?
	local tab = state.tab
	if key.name == "tab" or k == "]" or k == "[" then
		local step = if key.shift or k == "[" then -1 else 1
		set_tab(state, cycle(views.TABS, tab, step))
	elseif k == "1" or k == "2" or k == "3" or k == "4" then
		set_tab(state, views.TABS[tonumber(k)])
	elseif key.name == "up" or k == "k" then
		move(state, -1)
	elseif key.name == "down" or k == "j" then
		move(state, 1)
	elseif key.name == "page_up" then
		move(state, -10)
	elseif key.name == "page_down" then
		move(state, 10)
	elseif key.name == "home" or k == "g" then
		move(state, -100000)
	elseif key.name == "end" or k == "G" then
		move(state, 100000)
	elseif key.name == "enter" then
		open_row(state, selected_row(state))
	elseif k == "s" or k == "S" then
		local ids = {}
		for _, f in views.FILTERS[tab] do
			table.insert(ids, f[1])
		end
		set_filter(state, cycle(ids, state.lists[tab].filter, if k == "S" then -1 else 1))
	elseif k == "n" and tab == "issues" then
		act(state, "new_issue")
	elseif k == "m" and tab == "inbox" then
		local row = selected_row(state)
		if row and row.thread and row.unread then
			row.unread = false
			data.mark_read(row.thread, function() end)
		end
	elseif k == "M" and tab == "inbox" then
		act(state, "mark_all")
	else
		return false
	end
	return true
end

-- Background refresh ---------------------------------------------------------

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
		if not state.modal and not state.busy then
			local page = state.page
			if page and page.data and not page.loading then
				local d = page.data
				local busy_run = page.kind == "run" and (d.state == "running" or d.state == "queued")
				local busy_pr = page.kind == "pr" and select(1, data.ci(d.checks)) == "pending"
				if busy_run or busy_pr then
					load_page(state)
				end
			elseif not page and state.ticks % LIST_TICKS == 0 then
				load_list(state, state.tab)
			end
			state.cx:render()
		end
		tick(state)
	end)
end

-- The block -----------------------------------------------------------------

tern.block.define("app", {
	font = "sans",
	features = { "edit" },

	init = function(cx, args, saved)
		local previous = running[cx.pane]
		if previous and previous.timer then
			previous.timer:cancel()
		end
		saved = if type(saved) == "table" then saved else {}
		local state = {
			cx = cx,
			seq = 0,
			req = {},
			ticks = 0,
			repo = nil,
			repo_problem = nil,
			recent = if type(saved.recent) == "table" then saved.recent else {},
			tab = if type(saved.tab) == "string" and table.find(views.TABS, saved.tab) then saved.tab else "pulls",
			lists = {
				inbox = new_list("unread"),
				pulls = new_list("open"),
				issues = new_list("open"),
				actions = new_list("all"),
			},
			sel = {},
			page = nil,
			modal = nil,
			confirm = nil,
			busy = nil,
			merge_method = if saved.merge_method == "merge" or saved.merge_method == "rebase" then saved.merge_method else "squash",
			delete_branch = saved.delete_branch ~= false,
		}
		running[cx.pane] = state

		-- The repository: an OWNER/NAME argument, the last one shown, or the
		-- folder the block opened in.
		local arg = args[1]
		local dir = args[2] or cx.cwd
		if type(arg) == "string" and string.match(arg, "^[%w%-%._]+/[%w%-%._]+$") then
			state.repo = arg
		elseif type(saved.repo) == "string" then
			state.repo = saved.repo
		elseif type(arg) == "string" and arg ~= "" then
			dir = arg
		end
		if state.repo then
			remember(state, state.repo)
			load_list(state, state.tab)
		elseif dir then
			state.resolving = true
			data.repo_of(dir, guard(state, "repo", function(repo, problem)
				state.resolving = false
				if repo then
					state.repo = repo
					remember(state, repo)
					load_list(state, state.tab)
				else
					state.repo_problem = { text = "This folder is not a GitHub repository.", detail = problem and problem.text }
					state.tab = "inbox"
					load_list(state, "inbox")
				end
			end))
		else
			state.tab = "inbox"
			load_list(state, "inbox")
		end
		if state.tab ~= "inbox" then
			load_list(state, "inbox")
		end
		tick(state)
		return state
	end,

	title = function(state)
		local page = state.page
		if page then
			if page.kind == "run" then
				return "Run " .. (if page.data then page.data.workflow else page.id)
			end
			return (if page.kind == "pr" then "PR #" else "Issue #") .. page.number
		end
		return if state.repo then "GitHub · " .. state.repo else "GitHub"
	end,

	view = function(state, _cx)
		return views.render(state)
	end,

	key = function(state, key, _cx)
		if state.modal then
			if state.modal.kind == "repo" then
				return key_repo(state, key)
			end
			return key_compose(state, key)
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
		local k = key.text or key.name
		if k == "r" then
			act(state, "refresh")
			return true
		elseif k == "o" then
			act(state, "browser")
			return false
		elseif k == "p" then
			act(state, "repo")
			return true
		end
		if state.page then
			return key_page(state, key, k)
		end
		return key_list(state, key, k)
	end,

	event = function(state, ev, cx)
		local id = if type(ev.id) == "string" then ev.id else ""
		local function at(suffix: string): boolean
			return string.sub(id, -#suffix) == suffix
		end
		if ev.ev == "edit" and state.modal then
			local m = state.modal
			local f
			if m.kind == "repo" then
				f = m.query
			elseif at(".title") then
				f, m.focus = m.title, "title"
			else
				f, m.focus = m.body, "body"
			end
			if util.field_edit(f, ev) and m.kind == "repo" then
				repo_matches(state)
			end
			return
		end
		if ev.ev == "focus" and state.modal and state.modal.kind == "compose" then
			state.modal.focus = if at(".title") then "title" else "body"
			cx:frame({ { "focus", id } })
			return
		end
		if ev.ev == "select" then
			if id == "main.nav" then
				set_tab(state, ev.item)
			elseif at(".filter") then
				set_filter(state, ev.item)
			elseif id == "main.sub" then
				set_sub(state, ev.item)
			elseif at(".method") and state.confirm then
				state.confirm.method = ev.item
				state.merge_method = ev.item
			elseif state.page and at(".files") then
				state.page.file = ev.item
			elseif state.page and id == "main.view" and state.page.sub == "checks" then
				state.page.check = ev.item
			elseif state.page and at(".jobs") then
				if state.page.job ~= ev.item then
					state.page.job = ev.item
					state.page.log, state.page.log_problem, state.page.log_loading = nil, nil, false
				end
			elseif at(".recent") and state.modal then
				local i = tonumber(string.match(tostring(ev.item), "%.r(%d+)$"))
				local pick = i and state.modal.matches[i]
				if pick then
					state.modal = nil
					set_repo(state, pick)
				end
			elseif not state.page and state.lists[state.tab] then
				state.sel[state.tab] = ev.item
			end
			return
		end
		if ev.ev == "activate" then
			if state.page then
				if state.page.sub == "checks" and id == "main.view" then
					state.page.check = ev.item
					open_check(state)
				elseif at(".jobs") then
					state.page.job = ev.item
					load_log(state)
				end
			else
				state.sel[state.tab] = ev.item
				open_row(state, selected_row(state))
			end
			return
		end
		if ev.ev == "action" then
			local name = ev.act
			if name == "cancel" then
				state.modal = nil
				state.confirm = nil
			elseif name == "submit" then
				submit_compose(state)
			elseif name == "confirm" then
				run_confirm(state)
			elseif name == "toggle_delete" and state.confirm then
				state.confirm.delete = not state.confirm.delete
				state.delete_branch = state.confirm.delete
			elseif (name == "browser" or name == "copy_url" or name == "mark_read") and ev.item and not state.page then
				state.sel[state.tab] = ev.item
				local row = selected_row(state)
				if row and name == "browser" then
					cx:open(row.url)
				elseif row and name == "copy_url" then
					cx:copy(row.url)
					cx:toast("info", "Link copied")
				elseif row and name == "mark_read" and row.thread then
					row.unread = false
					data.mark_read(row.thread, function() end)
				end
			else
				act(state, name)
			end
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

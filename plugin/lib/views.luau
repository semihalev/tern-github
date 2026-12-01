--!nonstrict
-- The block's view: a page per top-level tab, a detail page per pull
-- request, issue and workflow run, the dock and the overlays.

local util = require("./util")
local data = require("./data")

local ui = tern.ui
local M = {}

local ago, duration = util.ago, util.duration

-- Tones per state, and the word each state reads as.
local TONE = {
	pass = "success",
	fail = "error",
	pending = "pending",
	queued = "pending",
	running = "accent",
	cancelled = "muted",
	skip = "muted",
}
local WORD = {
	pass = "passed",
	fail = "failed",
	pending = "pending",
	queued = "queued",
	running = "running",
	cancelled = "cancelled",
	skip = "skipped",
}
M.TONE, M.WORD = TONE, WORD

local REVIEW = {
	APPROVED = { "approved", "success" },
	CHANGES_REQUESTED = { "changes requested", "error" },
	REVIEW_REQUIRED = { "review required", "pending" },
}

local PR_STATE = {
	OPEN = { "Open", "success" },
	CLOSED = { "Closed", "error" },
	MERGED = { "Merged", "accent" },
}

local function with(node: any, props: { [string]: any }): any
	local p = node.p or {}
	for k, v in props do
		p[k] = v
	end
	node.p = p
	return node
end
M.with = with

local function button(label: string, act: string, props: { [string]: any }?): any
	local p: { [string]: any } = { key = act, actions = { click = act } }
	for k, v in props or {} do
		p[k] = v
	end
	return ui.button(label, p)
end

local function legend(entries: { { any } }): any
	local spans = {}
	for _, e in entries do
		for _, k in e[1] do
			table.insert(spans, ui.span(k, "key"))
		end
		table.insert(spans, ui.span(" " .. e[2] .. "   ", "muted"))
	end
	return with(ui.text(spans), { key = "keys" })
end

local function error_card(key: string, problem: any, owner: string): any
	local kids = {
		button("Retry", "retry", { key = "end", icon = "repeat", keys = { "r" } }),
	}
	if problem.kind == "missing" then
		table.insert(kids, ui.text({ ui.span("Install the GitHub CLI on the machine that runs your panes.", "muted") }))
	elseif problem.kind == "auth" then
		table.insert(kids, ui.text({ ui.span("Run ", "muted"), ui.span("gh auth login", "mono"), ui.span(" in a shell there.", "muted") }))
	end
	if problem.detail and problem.detail ~= "" then
		table.insert(kids, ui.code(problem.detail))
	end
	return ui.card(problem.text, kids, { key = key, icon = "warn", tone = "error", ["end"] = owner .. "." .. key .. ".end" })
end

-- `s` cut to `n` characters with an ellipsis (a long workflow name would
-- squeeze the title column).
local function clip(s: string, n: number): string
	if utf8.len(s) and utf8.len(s) > n then
		return string.sub(s, 1, utf8.offset(s, n) - 1) .. "…"
	end
	return s
end

local function shimmer(key: string, text: string): any
	return ui.node("shimmer", { key = key, text = text })
end

local function labels_spans(labels: { string }): { any }
	local out = {}
	for i, l in labels do
		if i > 3 then
			table.insert(out, ui.span(" +" .. (#labels - 3), "muted"))
			break
		end
		table.insert(out, ui.span((if i > 1 then "  " else "") .. l, "muted"))
	end
	return out
end

-- List pages ----------------------------------------------------------------

local TABS = { "inbox", "pulls", "issues", "actions" }
M.TABS = TABS

local FILTERS = {
	inbox = { { "unread", "Unread" }, { "review", "Review requests" }, { "mine", "My pull requests" }, { "all", "All" } },
	pulls = { { "open", "Open" }, { "merged", "Merged" }, { "closed", "Closed" }, { "all", "All" } },
	issues = { { "open", "Open" }, { "closed", "Closed" }, { "all", "All" } },
	actions = { { "all", "All" }, { "failed", "Failed" }, { "active", "In progress" } },
}
M.FILTERS = FILTERS

local DESCRIBE = {
	inbox = "Notifications and pull requests across your repositories",
	pulls = "Pull requests, latest activity first",
	issues = "Issues, latest activity first",
	actions = "Workflow runs, newest first",
}

local function count_label(name: string, list: any): any
	if list and list.rows then
		return { ui.span(name .. " "), ui.span(tostring(#list.rows), "muted") }
	end
	return name
end

local function nav(state: any): any
	local L = state.lists
	return ui.node("tabs", {
		key = "nav",
		active = state.tab,
		items = {
			{ id = "inbox", label = count_label("Inbox", L.inbox) },
			{ id = "pulls", label = count_label("Pull requests", L.pulls) },
			{ id = "issues", label = count_label("Issues", L.issues) },
			{ id = "actions", label = "Actions" },
		},
	})
end

local function head(state: any): any
	local meta = {}
	if state.repo then
		table.insert(meta, ui.span("   " .. state.repo, "muted mono"))
	end
	local L = state.lists[state.tab]
	if state.busy then
		table.insert(meta, ui.span("   " .. state.busy, "accent"))
	elseif L and L.fetched then
		table.insert(meta, ui.span("   updated " .. os.date("%H:%M", L.fetched), "muted"))
	end
	local title = { ui.span("GitHub", "title") }
	for _, s in meta do
		table.insert(title, s)
	end
	return ui.node("row", { key = "head", justify = "between", align = "center" }, {
		ui.text(title),
		ui.node("row", { key = "end", gap = "sm", align = "center" }, {
			button("Repository", "repo", { icon = "folder", keys = { "p" }, variant = "quiet" }),
			button("", "browser", { icon = "globe", keys = { "o" }, title = "Open in browser", variant = "quiet" }),
			button("Refresh", "refresh", { icon = "repeat", keys = { "r" }, busy = L ~= nil and L.loading }),
		}),
	})
end

local function toolbar(state: any): any
	local L = state.lists[state.tab]
	local items = {}
	for _, f in FILTERS[state.tab] do
		table.insert(items, { id = f[1], label = f[2] })
	end
	local left = { ui.span(DESCRIBE[state.tab], "muted") }
	if state.tab == "issues" then
		return ui.node("row", { key = "bar", justify = "between", align = "center" }, {
			ui.text(left),
			ui.node("row", { key = "end", gap = "sm", align = "center" }, {
				button("New issue", "new_issue", { icon = "plus", keys = { "n" }, size = "sm" }),
				ui.node("tabs", { key = "filter", variant = "segmented", active = L.filter, items = items }),
			}),
		})
	end
	if state.tab == "inbox" and L.filter == "unread" then
		return ui.node("row", { key = "bar", justify = "between", align = "center" }, {
			ui.text(left),
			ui.node("row", { key = "end", gap = "sm", align = "center" }, {
				button("Mark all read", "mark_all", { icon = "check", keys = { "shift", "m" }, size = "sm", variant = "quiet" }),
				ui.node("tabs", { key = "filter", variant = "segmented", active = L.filter, items = items }),
			}),
		})
	end
	return ui.node("row", { key = "bar", justify = "between", align = "center" }, {
		ui.text(left),
		ui.node("tabs", { key = "filter", variant = "segmented", active = L.filter, items = items }),
	})
end

local function ci_cell(ci: string): any
	if ci == "" then
		return { ui.span("–", "muted") }
	end
	return { text = WORD[ci], dot = TONE[ci] }
end

local function pulls_table(state: any, L: any): any
	local rows = {}
	for _, p in L.rows do
		local title = { ui.span(p.title) }
		if p.draft then
			table.insert(title, 1, ui.span("Draft  ", "warning"))
		end
		local review = REVIEW[p.review]
		local state_word = if p.state == "MERGED" then { ui.span("merged", "accent") }
			elseif p.state == "CLOSED" then { ui.span("closed", "error") }
			elseif review then { ui.span(review[1], review[2]) }
			else { ui.span("–", "muted") }
		table.insert(rows, {
			id = p.id,
			cells = {
				{ ui.span("#" .. p.number, "muted") },
				title,
				{ ui.span(p.author, "muted") },
				ci_cell(p.ci),
				state_word,
				{ ui.span(ago(p.updated), "muted") },
			},
			menu = { "browser", "copy_url" },
		})
	end
	return with(
		ui.table({
			{ id = "num", head = "#", mono = true, priority = 7 },
			{ id = "title", head = "Title", grow = 1, priority = 9 },
			{ id = "author", head = "Author", priority = 3 },
			{ id = "ci", head = "Checks", priority = 6 },
			{ id = "review", head = "Review", priority = 5 },
			{ id = "updated", head = "Updated", align = "end", mono = true, priority = 4 },
		}, rows, { selectable = true, selected = state.sel.pulls, empty = "No pull requests match" }),
		{ key = "pulls" }
	)
end

local function issues_table(state: any, L: any): any
	local rows = {}
	for _, i in L.rows do
		table.insert(rows, {
			id = i.id,
			cells = {
				{ ui.span("#" .. i.number, "muted") },
				{ text = { ui.span(i.title) }, dot = if i.state == "OPEN" then "success" else "muted" },
				labels_spans(i.labels),
				{ ui.span(i.author, "muted") },
				{ ui.span(ago(i.updated), "muted") },
			},
			menu = { "browser", "copy_url" },
		})
	end
	return with(
		ui.table({
			{ id = "num", head = "#", mono = true, priority = 7 },
			{ id = "title", head = "Title", grow = 1, priority = 9 },
			{ id = "labels", head = "Labels", priority = 2 },
			{ id = "author", head = "Author", priority = 3 },
			{ id = "updated", head = "Updated", align = "end", mono = true, priority = 4 },
		}, rows, { selectable = true, selected = state.sel.issues, empty = "No issues match" }),
		{ key = "issues" }
	)
end

local function runs_table(state: any, L: any): any
	local rows = {}
	for _, r in L.rows do
		table.insert(rows, {
			id = r.id,
			cells = {
				{ text = { ui.span(WORD[r.state] or r.state, TONE[r.state]) }, dot = TONE[r.state] },
				{ ui.span(r.title) },
				{ text = { ui.span(clip(r.workflow, 24), "muted") }, title = r.workflow },
				{ text = { ui.span(clip(r.branch, 28), "mono muted") }, title = r.branch },
				{ ui.span(r.event, "muted") },
				{ ui.span(if r.state == "running" or r.state == "queued" then "" else duration(r.took), "muted") },
				{ ui.span(ago(r.created), "muted") },
			},
			menu = { "browser", "copy_url" },
		})
	end
	return with(
		ui.table({
			{ id = "state", head = "Status", priority = 8 },
			{ id = "title", head = "Run", grow = 1, priority = 9 },
			{ id = "workflow", head = "Workflow", priority = 5 },
			{ id = "branch", head = "Branch", truncate = "middle", priority = 4 },
			{ id = "event", head = "Event", priority = 1 },
			{ id = "took", head = "Took", align = "end", mono = true, priority = 2 },
			{ id = "age", head = "Started", align = "end", mono = true, priority = 3 },
		}, rows, { selectable = true, selected = state.sel.actions, empty = "No workflow runs match" }),
		{ key = "actions" }
	)
end

local KIND_ICON = { PullRequest = "merge", Issue = "note", Release = "tag", Discussion = "message", CheckSuite = "activity", Commit = "commit" }

local function inbox_table(state: any, L: any): any
	local rows = {}
	for _, n in L.rows do
		local title = { ui.span(n.title, if n.unread then "strong" else nil) }
		if n.draft then
			table.insert(title, 1, ui.span("Draft  ", "warning"))
		end
		local num = if n.number then "#" .. n.number else ""
		table.insert(rows, {
			id = n.id,
			cells = {
				{ text = { ui.span(n.repo .. num, "muted") }, icon = KIND_ICON[n.kind] or "bell", dot = if n.unread then "accent" else nil },
				title,
				{ ui.span(n.reason, "muted") },
				{ ui.span(ago(n.updated), "muted") },
			},
			menu = if n.thread then { "browser", "copy_url", "mark_read" } else { "browser", "copy_url" },
		})
	end
	local empty = if L.filter == "unread" then "You're all caught up" else "Nothing here"
	return with(
		ui.table({
			{ id = "repo", head = "Repository", truncate = "middle", priority = 6 },
			{ id = "title", head = "Title", grow = 1, priority = 9 },
			{ id = "reason", head = if L.filter == "review" or L.filter == "mine" then "Author" else "Reason", priority = 3 },
			{ id = "updated", head = "Updated", align = "end", mono = true, priority = 4 },
		}, rows, { selectable = true, selected = state.sel.inbox, empty = empty }),
		{ key = "inbox" }
	)
end

local TABLES = { pulls = pulls_table, issues = issues_table, actions = runs_table, inbox = inbox_table }

local function list_view(state: any): any
	local L = state.lists[state.tab]
	if state.tab ~= "inbox" and not state.repo and state.resolving then
		return ui.node("skeleton", { key = state.tab, rows = 8 })
	end
	if state.tab ~= "inbox" and not state.repo then
		return ui.node("empty", {
			key = state.tab,
			icon = "folder",
			title = "No repository",
			text = if state.repo_problem then state.repo_problem.text else "Pick the repository this view shows.",
		}, { button("Pick repository", "repo", { keys = { "p" }, variant = "primary" }) })
	end
	if L.problem and not L.rows then
		return error_card(state.tab, L.problem, "main")
	end
	if not L.rows then
		return ui.node("skeleton", { key = state.tab, rows = 8 })
	end
	return TABLES[state.tab](state, L)
end

-- Detail pages --------------------------------------------------------------

local function page_head(state: any, page: any): any
	local d = page.data
	local title, meta, badge = {}, {}, nil
	if page.kind == "pr" then
		title = { ui.span("#" .. page.number .. "  ", "title muted"), ui.span(if d then d.title else "", "title") }
		if d then
			local s = PR_STATE[d.state] or { d.state, "muted" }
			badge = ui.badge(if d.draft and d.state == "OPEN" then "Draft" else s[1], if d.draft and d.state == "OPEN" then "muted" else s[2])
			meta = { ui.span(page.repo .. "  ·  " .. d.author .. "  ·  ", "muted"), ui.span(d.head, "mono muted"), ui.span(" → ", "muted"), ui.span(d.base, "mono muted") }
		end
	elseif page.kind == "issue" then
		title = { ui.span("#" .. page.number .. "  ", "title muted"), ui.span(if d then d.title else "", "title") }
		if d then
			badge = ui.badge(if d.state == "OPEN" then "Open" else "Closed", if d.state == "OPEN" then "success" else "muted")
			meta = { ui.span(page.repo .. "  ·  opened by " .. d.author .. " " .. ago(d.created) .. " ago", "muted") }
		end
	else
		title = { ui.span(if d then d.title else "Run " .. page.id, "title") }
		if d then
			badge = ui.badge(WORD[d.state] or d.state, TONE[d.state] or "muted")
			meta = {
				ui.span(page.repo .. "  ·  " .. d.workflow .. " #" .. tostring(d.number) .. "  ·  ", "muted"),
				ui.span(d.branch, "mono muted"),
				ui.span("  ·  " .. d.event .. "  ·  " .. ago(d.created) .. " ago", "muted"),
			}
		end
	end
	local right = {}
	if state.busy then
		table.insert(right, ui.node("spinner", { key = "busy", style = "dots", label = { ui.span(state.busy, "muted") } }))
	end
	if badge then
		table.insert(right, with(badge, { key = "state" }))
	end
	table.insert(right, button("", "browser", { icon = "globe", keys = { "o" }, title = "Open in browser", variant = "quiet" }))
	table.insert(right, button("Back", "back", { icon = "back", keys = { "esc" }, variant = "quiet" }))
	return ui.node("col", { key = "head", gap = "xs" }, {
		ui.node("row", { key = "top", justify = "between", align = "center" }, {
			ui.text(title),
			ui.node("row", { key = "end", gap = "sm", align = "center" }, right),
		}),
		ui.text(meta),
	})
end

local function pr_actions(state: any, d: any): any
	local open = d.state == "OPEN"
	local busy = state.busy ~= nil
	local kids = {
		button("Comment", "comment", { icon = "message", keys = { "c" }, disabled = busy }),
	}
	if open then
		table.insert(kids, button("Approve", "approve", { icon = "check", keys = { "a" }, disabled = busy }))
		table.insert(kids, button("Request changes", "changes", { icon = "x-circle", keys = { "x" }, disabled = busy }))
		if d.draft then
			table.insert(kids, button("Ready for review", "ready", { icon = "eye", keys = { "w" }, disabled = busy }))
		end
		table.insert(kids, button("Close", "close", { icon = "x", keys = { "shift", "x" }, variant = "quiet", disabled = busy }))
		table.insert(kids, button("Merge", "merge", {
			icon = "merge",
			keys = { "m" },
			variant = "primary",
			disabled = if d.draft then "Draft pull requests cannot be merged" else busy,
		}))
	elseif d.state == "CLOSED" then
		table.insert(kids, button("Reopen", "reopen", { icon = "repeat", keys = { "shift", "x" }, disabled = busy }))
	end
	return ui.node("buttons", { key = "actions" }, kids)
end

local function timeline(items: { any }, empty: string): any
	if #items == 0 then
		return with(ui.text({ ui.span(empty, "muted") }), { key = "timeline" })
	end
	local msgs = {}
	local REVIEW_WORD = {
		APPROVED = { "approved these changes", "success" },
		CHANGES_REQUESTED = { "requested changes", "error" },
		COMMENTED = { "reviewed", "muted" },
		DISMISSED = { "review dismissed", "muted" },
	}
	for i, t in items do
		local kids = {}
		if t.kind == "review" then
			local w = REVIEW_WORD[t.state] or { string.lower(t.state), "muted" }
			table.insert(kids, ui.text({ ui.span(w[1], w[2]) }))
		end
		if t.body ~= "" then
			table.insert(kids, ui.md(t.body, { run = false }))
		end
		table.insert(msgs, ui.node("message", {
			key = "m" .. i,
			variant = "flat",
			author = t.author,
			time = ago(t.time),
			actions = { { act = "copy" } },
		}, kids))
	end
	return ui.node("col", { key = "timeline", gap = "none" }, msgs)
end

local function facts_pr(d: any): any
	local review = REVIEW[d.review]
	local ci, n = data.ci(d.checks)
	local checks: any = { ui.span("none", "muted") }
	if ci ~= "" then
		checks = { ui.span(WORD[ci], TONE[ci]), ui.span(string.format("  %d passed · %d failed · %d pending", n.pass, n.fail, n.pending), "muted") }
	end
	local mergeable = { MERGEABLE = { "yes", "success" }, CONFLICTING = { "conflicts", "error" }, UNKNOWN = { "checking…", "muted" } }
	local m = mergeable[d.mergeable] or { string.lower(d.mergeable), "muted" }
	local rows = {
		{ "Review", if review then { ui.span(review[1], review[2]) } else { ui.span("none", "muted") } },
		{ "Checks", checks },
		{ "Changes", { ui.span("+" .. d.additions, "success mono"), ui.span(" −" .. d.deletions, "error mono"), ui.span("  in " .. #d.files .. " files, " .. d.commits .. " commits", "muted") } },
	}
	if d.state == "OPEN" then
		table.insert(rows, { "Mergeable", { ui.span(m[1], m[2]), ui.span("  " .. string.lower(string.gsub(d.merge_state, "_", " ")), "muted") } })
	end
	if #d.requested > 0 then
		table.insert(rows, { "Requested", { ui.span(table.concat(d.requested, ", ")) } })
	end
	if #d.labels > 0 then
		table.insert(rows, { "Labels", labels_spans(d.labels) })
	end
	return with(ui.kv(rows), { key = "facts" })
end

local function files_view(page: any): any
	local d = page.data
	local rows = {}
	for _, f in d.files do
		table.insert(rows, {
			id = f.path,
			cells = {
				{ text = { ui.span(f.path, "path") }, icon = "file", title = f.path },
				{ ui.span("+" .. f.additions, "success") },
				{ ui.span("−" .. f.deletions, "error") },
				{ ui.span(f.change, "muted") },
			},
		})
	end
	local kids = {
		with(ui.table({
			{ id = "path", head = "File", grow = 1, truncate = "start", priority = 9 },
			{ id = "add", head = "Added", align = "end", mono = true, priority = 5 },
			{ id = "del", head = "Removed", align = "end", mono = true, priority = 5 },
			{ id = "change", head = "Change", priority = 1 },
		}, rows, { selectable = true, selected = page.file, empty = "No files changed" }), { key = "files", max = { h = "12lines" } }),
	}
	if page.diff_problem then
		table.insert(kids, error_card("diff", page.diff_problem, "main.view"))
	elseif not page.diff then
		table.insert(kids, shimmer("diff", "Fetching the diff…"))
	elseif page.file then
		local text = page.diff[page.file]
		if text and text ~= "" then
			table.insert(kids, with(ui.diff(text, page.file), { key = "diff" }))
		else
			table.insert(kids, with(ui.text({ ui.span("No textual diff for this file (binary or too large).", "muted") }), { key = "diff" }))
		end
	end
	return ui.node("col", { key = "view", gap = "md" }, kids)
end

local function checks_view(page: any): any
	local rows = {}
	for i, c in page.data.checks do
		local took = if c.started and c.finished then duration(c.finished - c.started) else ""
		table.insert(rows, {
			id = tostring(i),
			cells = {
				{ text = { ui.span(c.name) }, dot = TONE[c.state] },
				{ ui.span(WORD[c.state], TONE[c.state]) },
				{ ui.span(c.workflow, "muted") },
				{ ui.span(took, "muted") },
			},
		})
	end
	return with(ui.table({
		{ id = "name", head = "Check", grow = 1, priority = 9 },
		{ id = "state", head = "Status", priority = 8 },
		{ id = "workflow", head = "Workflow", priority = 3 },
		{ id = "took", head = "Took", align = "end", mono = true, priority = 2 },
	}, rows, { selectable = true, selected = page.check, empty = "No checks on this pull request" }), { key = "view" })
end

local function pr_view(state: any, page: any): any
	local d = page.data
	local sub = page.sub or "conversation"
	local tabs = ui.node("tabs", {
		key = "sub",
		active = sub,
		items = {
			{ id = "conversation", label = { ui.span("Conversation "), ui.span(tostring(#d.timeline), "muted") } },
			{ id = "files", label = { ui.span("Files "), ui.span(tostring(#d.files), "muted") } },
			{ id = "checks", label = { ui.span("Checks "), ui.span(tostring(#d.checks), "muted") } },
		},
	})
	local view
	if sub == "files" then
		view = files_view(page)
	elseif sub == "checks" then
		view = checks_view(page)
	else
		local kids = { facts_pr(d) }
		if d.body ~= "" then
			table.insert(kids, with(ui.md(d.body, { run = false }), { key = "body" }))
		else
			table.insert(kids, with(ui.text({ ui.span("No description.", "muted") }), { key = "body" }))
		end
		table.insert(kids, ui.rule("Activity"))
		table.insert(kids, timeline(d.timeline, "No comments yet."))
		view = ui.node("col", { key = "view", gap = "md" }, kids)
	end
	return { pr_actions(state, d), tabs, view }
end

local function issue_view(state: any, page: any): any
	local d = page.data
	local busy = state.busy ~= nil
	local actions = ui.node("buttons", { key = "actions" }, {
		button("Comment", "comment", { icon = "message", keys = { "c" }, variant = "primary", disabled = busy }),
		if d.state == "OPEN"
			then button("Close issue", "close", { icon = "check", keys = { "shift", "x" }, disabled = busy })
			else button("Reopen", "reopen", { icon = "repeat", keys = { "shift", "x" }, disabled = busy }),
	})
	local facts = {}
	if #d.labels > 0 then
		table.insert(facts, { "Labels", labels_spans(d.labels) })
	end
	if #d.assignees > 0 then
		table.insert(facts, { "Assignees", { ui.span(table.concat(d.assignees, ", ")) } })
	end
	if d.state ~= "OPEN" and d.reason ~= "" then
		table.insert(facts, { "Closed as", { ui.span(string.lower(string.gsub(d.reason, "_", " ")), "muted") } })
	end
	local kids = {}
	if #facts > 0 then
		table.insert(kids, with(ui.kv(facts), { key = "facts" }))
	end
	table.insert(kids, with(if d.body ~= "" then ui.md(d.body, { run = false }) else ui.text({ ui.span("No description.", "muted") }), { key = "body" }))
	table.insert(kids, ui.rule("Comments"))
	table.insert(kids, timeline(d.timeline, "No comments yet."))
	return { actions, ui.node("col", { key = "view", gap = "md" }, kids) }
end

local function run_view(state: any, page: any): any
	local d = page.data
	local busy = state.busy ~= nil
	local active = d.state == "running" or d.state == "queued"
	local acts = {}
	if active then
		table.insert(acts, button("Cancel run", "cancel_run", { icon = "stop", keys = { "shift", "x" }, disabled = busy }))
	else
		table.insert(acts, button("Re-run all jobs", "rerun_all", { icon = "repeat", keys = { "shift", "f" }, disabled = busy }))
		if d.state == "fail" or d.state == "cancelled" then
			table.insert(acts, button("Re-run failed jobs", "rerun_failed", { icon = "repeat", keys = { "f" }, variant = "primary", disabled = busy }))
		end
	end
	local rows = {}
	for _, j in d.jobs do
		table.insert(rows, {
			id = j.id,
			cells = {
				{ text = { ui.span(j.name) }, dot = TONE[j.state] },
				{ ui.span(WORD[j.state] or j.state, TONE[j.state]) },
				{ ui.span(duration(j.took), "muted") },
			},
		})
	end
	local kids = {
		with(ui.kv({
			{ "Commit", { ui.span(d.sha, "mono") } },
			{ "Duration", { ui.span(if active then "running for " .. duration(os.time() - (d.created or os.time())) else duration(d.took), "mono") } },
			{ "Attempt", { ui.span(tostring(d.attempt or 1), "mono") } },
		}), { key = "facts" }),
		with(ui.table({
			{ id = "name", head = "Job", grow = 1, priority = 9 },
			{ id = "state", head = "Status", priority = 8 },
			{ id = "took", head = "Took", align = "end", mono = true, priority = 3 },
		}, rows, { selectable = true, selected = page.job, empty = "No jobs yet" }), { key = "jobs", max = { h = "14lines" } }),
	}
	local job
	for _, j in d.jobs do
		if j.id == page.job then
			job = j
		end
	end
	if job then
		local steps = {}
		for _, s in job.steps do
			table.insert(steps, {
				label = { ui.span(s.name, if s.state == "fail" then "error" else nil) },
				value = { ui.span(duration(s.took), "muted") },
				icon = if s.state == "pass" then "check" elseif s.state == "fail" then "x" elseif s.state == "skip" then "minus" else "clock",
				tone = TONE[s.state],
			})
		end
		local log_kids = {}
		if #job.steps == 0 and job.state ~= "running" and job.state ~= "queued" then
			table.insert(log_kids, with(ui.text({ ui.span("This job ran no steps, so it has no log.", "muted") }), { key = "log" }))
		elseif page.log_problem then
			table.insert(log_kids, error_card("log", page.log_problem, "main.view.job.logbody"))
		elseif page.log_loading then
			table.insert(log_kids, shimmer("log", "Fetching the log…"))
		elseif page.log then
			if page.log_hidden and page.log_hidden > 0 then
				table.insert(log_kids, with(ui.text({ ui.span(page.log_hidden .. " earlier lines not shown; open the job in the browser for all of it.", "muted") }), { key = "cut" }))
			end
			if page.log == "" then
				table.insert(log_kids, with(ui.text({ ui.span("The log is empty.", "muted") }), { key = "log" }))
			else
				table.insert(log_kids, ui.node("ansi", { key = "log", text = page.log, follow = true, max = { h = "30lines" } }))
			end
		else
			table.insert(log_kids, with(ui.text({ ui.span("Press ", "muted"), ui.span("l", "key"), ui.span(" or Enter to load this job's log.", "muted") }), { key = "log" }))
		end
		local section = ui.node("col", { key = "job", gap = "sm" }, {
			ui.rule(job.name),
			with(ui.list(steps), { key = "steps" }),
			ui.node("row", { key = "logbar", justify = "between", align = "center" }, {
				ui.text({ ui.span(if page.log_failed then "Failed steps" else "Full log", "muted") }),
				button(if page.log then "Reload log" else "Load log", "log", { size = "sm", keys = { "l" }, icon = "doc" }),
			}),
			ui.node("col", { key = "logbody" }, log_kids),
		})
		table.insert(kids, section)
	end
	return { ui.node("buttons", { key = "actions" }, acts), ui.node("col", { key = "view", gap = "md" }, kids) }
end

local function page_view(state: any): { any }
	local page = state.page
	local out = { page_head(state, page) }
	if page.problem and not page.data then
		table.insert(out, error_card("view", page.problem, "main"))
		return out
	end
	if not page.data then
		table.insert(out, ui.node("skeleton", { key = "view", rows = 6 }))
		return out
	end
	local body
	if page.kind == "pr" then
		body = pr_view(state, page)
	elseif page.kind == "issue" then
		body = issue_view(state, page)
	else
		body = run_view(state, page)
	end
	for _, n in body do
		table.insert(out, n)
	end
	return out
end

-- Dock and overlays ---------------------------------------------------------

local function confirm_strip(state: any): any
	local c = state.confirm
	if c.kind == "merge" then
		local methods = ui.node("tabs", {
			key = "method",
			variant = "segmented",
			active = c.method,
			items = { { id = "squash", label = "Squash  1" }, { id = "merge", label = "Merge commit  2" }, { id = "rebase", label = "Rebase  3" } },
		})
		return ui.card("Merge #" .. c.number .. " into " .. c.base .. "?", {
			ui.node("row", { key = "end", gap = "sm", align = "center" }, {
				button("Cancel", "cancel", { variant = "quiet", keys = { "esc" } }),
				button("Merge", "confirm", { variant = "primary", keys = { "enter" }, busy = state.busy ~= nil }),
			}),
			ui.node("row", { key = "opts", gap = "md", align = "center" }, {
				methods,
				button("Delete branch", "toggle_delete", { size = "sm", on = c.delete, keys = { "d" }, variant = "quiet" }),
			}),
		}, { key = "confirm", tone = "accent", icon = "merge", ["end"] = "dock.confirm.end" })
	end
	local danger = c.kind == "close" or c.kind == "cancel_run"
	return ui.card(c.text, {
		ui.node("row", { key = "end", gap = "sm" }, {
			button("Cancel", "cancel", { variant = "quiet", keys = { "esc" } }),
			button(c.verb, "confirm", { variant = if danger then "danger" else "primary", keys = { "enter" }, busy = state.busy ~= nil }),
		}),
		ui.text({ ui.span(c.sub or "", "muted") }),
	}, { key = "confirm", tone = if danger then "error" else "accent", icon = c.icon, ["end"] = "dock.confirm.end" })
end

local function dock(state: any): any
	local kids = {}
	if state.confirm then
		table.insert(kids, confirm_strip(state))
	end
	local entries
	if state.page then
		local k = state.page.kind
		if k == "pr" then
			local open = state.page.data and state.page.data.state == "OPEN"
			entries = { { { "tab" }, "sections" }, { { "↑", "↓" }, "select" }, { { "c" }, "comment" } }
			if open then
				table.insert(entries, { { "a" }, "approve" })
				table.insert(entries, { { "m" }, "merge" })
			end
			for _, e in { { { "o" }, "browser" }, { { "r" }, "refresh" }, { { "esc" }, "back" } } do
				table.insert(entries, e)
			end
		elseif k == "issue" then
			entries = { { { "c" }, "comment" }, { { "⇧X" }, "close/reopen" }, { { "o" }, "browser" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		else
			entries = { { { "↑", "↓" }, "job" }, { { "l" }, "log" }, { { "f" }, "re-run failed" }, { { "o" }, "browser" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		end
	else
		entries = { { { "tab" }, "views" }, { { "↑", "↓" }, "select" }, { { "⏎" }, "open" }, { { "s" }, "filter" }, { { "o" }, "browser" }, { { "p" }, "repository" }, { { "r" }, "refresh" } }
		if state.tab == "issues" then
			table.insert(entries, 4, { { "n" }, "new issue" })
		elseif state.tab == "inbox" and state.lists.inbox.filter == "unread" then
			table.insert(entries, 4, { { "m" }, "mark read" })
		end
	end
	table.insert(kids, legend(entries))
	return ui.node("col", { key = "dock", gap = "sm" }, kids)
end

local COMPOSE_HEAD = {
	comment = "Comment",
	approve = "Approve",
	changes = "Request changes",
	new_issue = "New issue",
}

local function field_node(kind: string, key: string, f: any, placeholder: string, focused: boolean, extra: { [string]: any }?): any
	local p: { [string]: any } = { key = key, text = f.text, cursor = f.cursor, placeholder = placeholder }
	if not focused then
		p.cursor = nil
	end
	for k, v in extra or {} do
		p[k] = v
	end
	return ui.node(kind, p)
end

local function compose_overlay(state: any): any
	local m = state.modal
	local head = COMPOSE_HEAD[m.action] or "Write"
	local meta = if m.number then m.repo .. "#" .. m.number else m.repo
	local kids = {}
	if m.action == "new_issue" then
		table.insert(kids, field_node("input", "title", m.title, "Title", m.focus == "title", { variant = "field" }))
	end
	local placeholder = if m.action == "approve" then "Optional comment (Markdown)"
		elseif m.action == "new_issue" then "Describe the issue (Markdown)"
		else "Write a comment (Markdown)"
	table.insert(kids, field_node("editor", "body", m.body, placeholder, m.focus == "body", { variant = "field", maxLines = 14, min = { h = "6lines" } }))
	if m.problem then
		table.insert(kids, ui.text({ ui.span(m.problem, "error") }))
	end
	local submit = if m.action == "approve" then "Approve" elseif m.action == "changes" then "Request changes" elseif m.action == "new_issue" then "Create issue" else "Comment"
	table.insert(kids, ui.node("row", { key = "foot", gap = "sm", justify = "end" }, {
		button("Cancel", "cancel", { variant = "quiet", keys = { "esc" } }),
		button(submit, "submit", { variant = "primary", keys = { "ctrl", "enter" }, busy = state.busy ~= nil }),
	}))
	return ui.node("overlay", {
		key = "compose",
		head = head,
		meta = meta,
		icon = if m.action == "new_issue" then "plus" else "message",
		modal = true,
		size = "lg",
		anchor = "top",
		foot = "layer.compose.foot",
		actions = { outside = "cancel" },
	}, kids)
end

local function repo_overlay(state: any): any
	local m = state.modal
	local items = {}
	for _, r in m.matches do
		table.insert(items, { label = { ui.span(r, "mono") }, icon = "folder" })
	end
	local list = ui.list(items)
	local kids = list.c or {}
	for i in m.matches do
		local p = kids[i].p or {}
		p.key = "r" .. i
		kids[i].p = p
	end
	with(list, {
		key = "recent",
		selected = if m.matches[m.index] then "layer.repo.recent.r" .. m.index else nil,
		empty = { ui.span("Type OWNER/NAME and press Enter", "muted") },
	})
	return ui.node("overlay", {
		key = "repo",
		head = "Repository",
		icon = "folder",
		modal = true,
		size = "md",
		anchor = "top",
		actions = { outside = "cancel" },
	}, {
		field_node("input", "query", m.query, "owner/name", true, { icon = "search", variant = "field" }),
		list,
		ui.text({ ui.span("↑↓", "key"), ui.span(" pick  ", "muted"), ui.span("⏎", "key"), ui.span(" open  ", "muted"), ui.span("esc", "key"), ui.span(" cancel", "muted") }),
	})
end

function M.render(state: any): any
	local main
	if state.page then
		main = ui.node("col", { gap = "lg" }, page_view(state))
	else
		main = ui.node("col", { gap = "lg" }, { head(state), nav(state), toolbar(state), list_view(state) })
	end
	local layer
	if state.modal and state.modal.kind == "compose" then
		layer = ui.col({ compose_overlay(state) })
	elseif state.modal and state.modal.kind == "repo" then
		layer = ui.col({ repo_overlay(state) })
	end
	return { main = main, dock = dock(state), layer = layer }
end

return M

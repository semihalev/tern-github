--!nonstrict
-- The pages opened from a list: a pull request, an issue, a workflow run,
-- and the notifications inbox.

local util = require("./util")
local data = require("./data")
local oct = require("./oct")
local avatars = require("./avatars")
local k = require("./ui")

local ui = tern.ui
local M = {}

local ago, duration, since = util.ago, util.duration, util.since
local with, text, button = k.with, k.text, k.button

local function wide(state: any): boolean
	return (state.cx.cols or 0) >= 120
end

local function back_button(): any
	return button("Back", "back", { icon = "back", keys = { "esc" }, variant = "quiet" })
end

local function browser_button(): any
	return button("", "browser", { icon = "globe", keys = { "o" }, title = "Open on GitHub", variant = "quiet" })
end

-- Title "Something #12" with the actions at the right.
local function title_row(state: any, title: string, number: string?, actions: { any }): any
	local right = {}
	if state.busy then
		table.insert(right, ui.node("spinner", { key = "busy", style = "dots", label = { ui.span(state.busy, "muted") } }))
	end
	for _, a in actions do
		table.insert(right, a)
	end
	table.insert(right, browser_button())
	table.insert(right, back_button())
	local spans = { ui.span(title, "title") }
	if number then
		table.insert(spans, ui.span("  " .. number, "title muted"))
	end
	return ui.node("row", { key = "top", justify = "between", align = "start", gap = "md" }, {
		with(ui.text(spans), { key = "t", grow = 1, basis = 0, min = { w = 0 } }),
		ui.node("row", { key = "end", gap = "sm", align = "center" }, right),
	})
end

-- A state pill: a filled badge with GitHub's word.
local function pill(word: string, tone: string): any
	return k.pill(word, tone)
end

-- The job panel, shared by a run page and a pull request's Checks tab ----------------

function M.job_panel(state: any, owner: string, job: any, log: any, extra: { any }?): any
	local kids = {}
	local head = { k.run_span(job.state), ui.span("  " .. job.name, "strong") }
	if job.took then
		table.insert(head, ui.span("   " .. k.WORD[job.state] .. " in " .. duration(job.took), "muted"))
	else
		table.insert(head, ui.span("   " .. (k.WORD[job.state] or ""), "muted"))
	end
	table.insert(kids, ui.node("row", { key = "h", justify = "between", align = "center" }, {
		text(head, { key = "t" }),
		ui.node("row", { key = "end", gap = "sm" }, extra or {}),
	}))
	if job.steps then
		local rows = {}
		for i, s in job.steps do
			table.insert(rows, ui.node("row", { key = "s" .. i, role = "gh.row", justify = "between", align = "center" }, {
				text({ k.run_span(s.state), ui.span("  " .. s.name, if s.state == "fail" then "error" else nil) }, { key = "n" }),
				text({ ui.span(duration(s.took), "muted") }, { key = "d" }),
			}))
		end
		if #rows == 0 then
			table.insert(rows, text({ ui.span("This job ran no steps.", "muted") }, { key = "none", role = "gh.row" }))
		end
		table.insert(kids, k.box("steps", nil, rows))
	elseif job.loading then
		table.insert(kids, k.shimmer("steps", "Reading the job's steps…"))
	end
	local body
	if job.steps and #job.steps == 0 and job.state ~= "running" and job.state ~= "queued" then
		body = nil
	elseif log.problem then
		body = k.error_card("log", log.problem, owner .. ".logbox")
	elseif log.loading then
		body = k.shimmer("log", "Fetching the log…")
	elseif log.text then
		local items = {}
		if log.hidden and log.hidden > 0 then
			table.insert(items, text({ ui.span(log.hidden .. " earlier lines are not shown; open the job on GitHub for all of it.", "muted") }, { key = "cut" }))
		end
		if log.text == "" then
			table.insert(items, text({ ui.span("The log is empty.", "muted") }, { key = "log" }))
		else
			table.insert(items, ui.node("ansi", { key = "log", text = log.text, follow = true, max = { h = "30lines" } }))
		end
		body = ui.node("col", { key = "logbox", gap = "sm" }, items)
	else
		body = ui.node("col", { key = "logbox" }, {
			text({ ui.span("Press ", "muted"), ui.span("l", "key"), ui.span(" or Enter to load this job's log.", "muted") }, { key = "hint" }),
		})
	end
	if body then
		table.insert(kids, ui.node("row", { key = "logbar", justify = "between", align = "center" }, {
			text({ ui.span(if log.failed then "Failed steps" else "Log", "muted strong") }, { key = "t" }),
			button(if log.text then "Reload log" else "Load log", "log", { size = "sm", keys = { "l" }, icon = "doc" }),
		}))
		table.insert(kids, body)
	end
	return ui.node("col", { key = "job", gap = "md", grow = 1, basis = 0, min = { w = 0 } }, kids)
end

-- Pull request ---------------------------------------------------------------------

local REVIEW_GLYPH = {
	APPROVED = { "check", "success", "approved these changes" },
	CHANGES_REQUESTED = { "x", "error", "requested changes" },
	COMMENTED = { "comment", "muted", "reviewed" },
	DISMISSED = { "x", "muted", "had a review dismissed" },
	PENDING = { "dot", "warning", "review requested" },
}

local function timeline(state: any, d: any, description: any): { any }
	local out = { k.comment(state, "desc", description, "commented") }
	for i, t in d.timeline do
		if t.kind == "review" then
			local g = REVIEW_GLYPH[t.state] or REVIEW_GLYPH.COMMENTED
			table.insert(out, k.event("ev" .. i, g[1], g[2], { ui.span(t.author, "strong"), ui.span(" " .. g[3] .. " " .. since(t.time), "muted") }))
			if t.body ~= "" then
				table.insert(out, k.comment(state, "rv" .. i, t, "left a review"))
			end
		else
			table.insert(out, k.comment(state, "c" .. i, t))
		end
	end
	return out
end

local function sidebar(state: any, d: any): any
	local kids = {}
	if d.kind == "pr" then
		local rows = {}
		for i, r in d.reviewers do
			local g = REVIEW_GLYPH[r.state] or REVIEW_GLYPH.COMMENTED
			table.insert(rows, ui.node("row", { key = "r" .. i, justify = "between", align = "center" }, {
				ui.node("row", { key = "who", gap = "sm", align = "center" }, {
					avatars.node(state.cx, r.login, nil, "xs", state.redraw, "av"),
					text({ ui.span(r.login) }, { key = "n" }),
				}),
				text({ oct.span(g[1], g[2]) }, { key = "s", title = g[3] }),
			}))
		end
		if #rows == 0 then
			rows = { text({ ui.span("No reviews", "muted") }, { key = "none" }) }
		end
		table.insert(kids, k.side_section("reviewers", "Reviewers", rows))
	end
	table.insert(kids, k.side_section("assignees", "Assignees", k.people(state, "a", d.assignees, "No one assigned")))
	local labels = k.label_badges(d.labels)
	table.insert(kids, k.side_section("labels", "Labels", if #labels > 0 then { ui.node("row", { key = "l", gap = "xs", wrap = true }, labels) } else { text({ ui.span("None yet", "muted") }, { key = "l" }) }))
	table.insert(kids, k.side_section("milestone", "Milestone", { text({ ui.span(d.milestone or "No milestone", if d.milestone then nil else "muted") }, { key = "m" }) }))
	return ui.node("col", { key = "side", role = "gh.side", gap = "lg", min = { w = "26ch" }, max = { w = "34ch" } }, kids)
end

local function merge_box(state: any, d: any): any
	if d.state == "MERGED" then
		return k.box("merge", nil, {
			ui.node("row", { key = "m", role = "gh.row", gap = "md", align = "center" }, {
				k.lead("merge", "done"),
				k.main({ text({ ui.span("Pull request successfully merged and closed", "strong") }, { key = "t" }) }, {
					ui.span((if d.merged_by then d.merged_by .. " merged this " else "Merged ") .. since(d.merged) .. ".", "muted"),
				}),
			}),
		})
	elseif d.state == "CLOSED" then
		return k.box("merge", nil, {
			ui.node("row", { key = "m", role = "gh.row", gap = "md", align = "center" }, {
				k.lead("pr_closed", "error"),
				k.main({ text({ ui.span("Closed with unmerged commits", "strong") }, { key = "t" }) }, {
					ui.span("This pull request is closed; reopen it with ⇧X.", "muted"),
				}),
				k.trail({ button("Reopen pull request", "reopen", { size = "sm", keys = { "shift", "x" } }) }),
			}),
		})
	end
	local rows = {}
	local ci, n = data.ci(d.checks)
	local check_line
	if ci == "fail" then
		check_line = { "x_circle", "error", "Some checks were not successful", n.fail .. " failing, " .. n.pass .. " successful, " .. n.pending .. " pending checks" }
	elseif ci == "pending" then
		check_line = { "dot", "warning", "Some checks haven't completed yet", n.pending .. " pending, " .. n.pass .. " successful checks" }
	elseif ci == "pass" then
		check_line = { "check_circle", "success", "All checks have passed", n.pass .. " successful checks" .. (if n.skip > 0 then ", " .. n.skip .. " skipped" else "") }
	end
	if check_line then
		table.insert(rows, ui.node("row", { key = "ci", role = "gh.row", gap = "md", align = "center", actions = { click = "sub=checks" } }, {
			k.lead(check_line[1], check_line[2]),
			k.main({ text({ ui.span(check_line[3], "strong") }, { key = "t" }) }, { ui.span(check_line[4], "muted") }),
		}))
	end
	local review = {
		APPROVED = { "check_circle", "success", "Changes approved", "This pull request has an approving review." },
		CHANGES_REQUESTED = { "x_circle", "error", "Changes requested", "A reviewer asked for changes." },
		REVIEW_REQUIRED = { "dot", "warning", "Review required", "At least one approving review is required to merge." },
	}
	local rv = review[d.review]
	if rv then
		table.insert(rows, ui.node("row", { key = "rv", role = "gh.row", gap = "md", align = "center" }, {
			k.lead(rv[1], rv[2]),
			k.main({ text({ ui.span(rv[3], "strong") }, { key = "t" }) }, { ui.span(rv[4], "muted") }),
		}))
	end
	local mg
	if d.mergeable == "CONFLICTING" then
		mg = { "alert", "error", "This branch has conflicts that must be resolved", "Resolve them on GitHub or in your checkout." }
	elseif d.mergeable == "MERGEABLE" then
		mg = { "check_circle", "success", "No conflicts with base branch", "Merging can be performed automatically." }
	else
		mg = { "dot", "muted", "Checking for the ability to merge automatically…", "GitHub is still working this out; refresh in a moment." }
	end
	table.insert(rows, ui.node("row", { key = "mg", role = "gh.row", gap = "md", align = "center" }, {
		k.lead(mg[1], mg[2]),
		k.main({ text({ ui.span(mg[3], "strong") }, { key = "t" }) }, { ui.span(mg[4], "muted") }),
	}))
	local method = state.merge_method
	local verb = ({ squash = "Squash and merge", merge = "Merge pull request", rebase = "Rebase and merge" })[method]
	local act = {
		button(verb, "merge", {
			icon = "merge",
			keys = { "m" },
			variant = "primary",
			disabled = if d.draft then "Draft pull requests cannot be merged; mark it ready first (w)" elseif state.busy then true else false,
		}),
		ui.node("select", {
			key = "method",
			variant = "quiet",
			label = "Method",
			value = method,
			options = {
				{ value = "squash", label = "Squash", detail = "1 commit" },
				{ value = "merge", label = "Merge commit", detail = "all commits" },
				{ value = "rebase", label = "Rebase", detail = "onto base" },
			},
		}),
	}
	if d.draft then
		table.insert(act, button("Ready for review", "ready", { keys = { "w" } }))
	end
	table.insert(rows, ui.node("row", { key = "act", role = "gh.row", gap = "sm", align = "center" }, act))
	-- Unclipped, so the method menu can hang out of the box.
	return k.box("merge", nil, rows, { role = "gh.box.open" })
end

local function add_comment(state: any, d: any, close_label: string?): any
	local btns = {}
	if close_label then
		table.insert(btns, button(close_label, if d.state == "OPEN" then "close" else "reopen", { keys = { "shift", "x" }, variant = "quiet" }))
	end
	table.insert(btns, button("Comment", "comment", { keys = { "c" } }))
	return ui.node("col", { key = "add", gap = "sm", role = "gh.add" }, {
		ui.node("editor", {
			key = "fake",
			text = "",
			readonly = true,
			placeholder = "Add a comment… (c)",
			variant = "field",
			min = { h = "3lines" },
			actions = { click = "comment" },
		}),
		ui.node("row", { key = "btns", gap = "sm", justify = "end" }, btns),
	})
end

local function conversation(state: any, page: any): any
	local d = page.data
	local tl = timeline(state, d, { author = d.author, body = d.body, time = d.created, role = nil })
	table.insert(tl, merge_box(state, d))
	table.insert(tl, add_comment(state, d, if d.state == "OPEN" then "Close pull request" elseif d.state == "CLOSED" then "Reopen pull request" else nil))
	local left = ui.node("col", { key = "tl", gap = "md", grow = 1, basis = 0, min = { w = 0 } }, tl)
	if wide(state) then
		return ui.node("row", { key = "view", gap = "lg", align = "start" }, { left, sidebar(state, d) })
	end
	return ui.node("col", { key = "view", gap = "lg" }, { left, sidebar(state, d) })
end

local function commits_view(state: any, page: any): any
	local d = page.data
	local groups, order = {}, {}
	for i = #d.commits, 1, -1 do
		local c = d.commits[i]
		local day = if c.time then (string.gsub(os.date("!%b %d, %Y", c.time), " 0(%d),", " %1,")) else "Unknown date"
		if not groups[day] then
			groups[day] = {}
			table.insert(order, day)
		end
		table.insert(groups[day], c)
	end
	local kids = {}
	for gi, day in order do
		local rows = {}
		for _, c in groups[day] do
			table.insert(rows, k.row(c.id, page.commit == c.id, {
				k.lead("commit", "muted"),
				k.main({ text({ ui.span(c.message, "strong") }, { key = "m" }) }, {
					ui.span(c.author .. " committed " .. since(c.time), "muted"),
				}),
				k.trail({ text({ ui.span(c.sha, "code") }, { key = "sha" }) }),
			}))
		end
		table.insert(kids, ui.node("col", { key = "g" .. gi, gap = "sm" }, {
			text({ oct.span("commit", "muted"), ui.span("  Commits on " .. day, "muted") }, { key = "h" }),
			k.box("list", nil, rows),
		}))
	end
	if #kids == 0 then
		kids = { text({ ui.span("No commits.", "muted") }, { key = "none" }) }
	end
	return ui.node("col", { key = "view", gap = "lg" }, kids)
end

local CHECK_ICON = { pass = { "check", "success" }, fail = { "x", "error" }, pending = { "clock", "warning" }, skip = { "minus", "muted" } }

local function checks_view(state: any, page: any): any
	local d = page.data
	local items = {}
	for _, c in d.checks do
		local ic = CHECK_ICON[c.state] or CHECK_ICON.pending
		table.insert(items, {
			label = c.name,
			detail = if c.workflow ~= "" then c.workflow else nil,
			value = if c.started and c.finished then duration(c.finished - c.started) else nil,
			icon = ic[1],
			tone = ic[2],
		})
	end
	local list = ui.list(items)
	for i, c in d.checks do
		list.c[i].p.key = "c" .. c.id
	end
	with(list, {
		key = "checks",
		selected = if page.check then "main.view.left.checks.c" .. page.check else nil,
		empty = { ui.span("No checks on this pull request.", "muted") },
		max = { lines = math.max(8, (state.cx.rows or 30) - 14) },
	})
	local ci, n = data.ci(d.checks)
	local left = ui.node("col", { key = "left", gap = "sm", min = { w = "34ch" }, max = { w = "46ch" } }, {
		text({ ui.span(if ci == "" then "No checks" else n.pass .. " passed · " .. n.fail .. " failed · " .. n.pending .. " pending", "muted") }, { key = "sum" }),
		list,
	})
	local right
	local check = nil
	for _, c in d.checks do
		if c.id == page.check then
			check = c
		end
	end
	if not check then
		right = text({ ui.span("Pick a check.", "muted") }, { key = "job" })
	elseif not string.match(check.url, "/actions/runs/%d+/job/%d+") then
		right = ui.node("col", { key = "job", gap = "md" }, {
			text({ ui.span(check.name, "strong"), ui.span("   " .. (k.WORD[check.state] or ""), "muted") }, { key = "t" }),
			text({ ui.span("This check reports from outside GitHub Actions.", "muted") }, { key = "x" }),
			button("Details", "details", { icon = "globe", size = "sm" }),
		})
	else
		local job = page.job or { name = check.name, state = check.state, loading = true }
		right = M.job_panel(state, "main.view.job", job, page.log or {}, {
			button("Open run", "open_run", { size = "sm", keys = { "enter" }, variant = "quiet" }),
		})
	end
	if wide(state) then
		return ui.node("row", { key = "view", gap = "lg", align = "start" }, { left, right })
	end
	return ui.node("col", { key = "view", gap = "lg" }, { left, right })
end

local function files_view(state: any, page: any): any
	local d = page.data
	local items = {}
	for _, f in d.files do
		local dir, name = string.match(f.path, "^(.*)/([^/]+)$")
		table.insert(items, {
			label = name or f.path,
			detail = dir,
			value = { ui.span("+" .. f.additions, "success"), ui.span(" −" .. f.deletions, "error") },
			icon = if f.change == "added" then "file-plus" elseif f.change == "deleted" then "trash" else "file",
			tone = if f.change == "added" then "success" elseif f.change == "deleted" then "error" else nil,
		})
	end
	local list = ui.list(items)
	for i in d.files do
		list.c[i].p.key = "f" .. i
	end
	local sel = 0
	for i, f in d.files do
		if f.path == page.file then
			sel = i
		end
	end
	with(list, {
		key = "files",
		selected = if sel > 0 then "main.view.left.files.f" .. sel else nil,
		empty = { ui.span("No files changed.", "muted") },
		max = { lines = math.max(8, (state.cx.rows or 30) - 14) },
	})
	local left = ui.node("col", { key = "left", gap = "sm", min = { w = "34ch" }, max = { w = "46ch" } }, {
		text({ ui.span(k.plural(#d.files, "file") .. " changed  ", "muted"), ui.span("+" .. d.additions, "success"), ui.span(" −" .. d.deletions, "error") }, { key = "sum" }),
		list,
	})
	local right
	if page.diff_problem then
		right = k.error_card("diff", page.diff_problem, "main.view")
	elseif not page.diff then
		right = k.shimmer("diff", "Fetching the diff…")
	elseif page.file then
		local f = d.files[sel]
		local head = ui.node("row", { justify = "between", align = "center" }, {
			text({ ui.span(page.file, "path") }, { key = "p", truncate = "middle" }),
			text({ ui.span("+" .. f.additions, "success"), ui.span(" −" .. f.deletions, "error") }, { key = "n" }),
		})
		local body = page.diff[page.file]
		right = k.box("diff", head, {
			if body and body ~= "" then with(ui.diff(body, page.file), { key = "d" }) else text({ ui.span("No textual diff for this file (binary or too large).", "muted") }, { key = "d", role = "gh.comment.body" }),
		}, { grow = 1, basis = 0, min = { w = 0 } })
	else
		right = text({ ui.span("Pick a file.", "muted") }, { key = "diff" })
	end
	if wide(state) then
		return ui.node("row", { key = "view", gap = "lg", align = "start" }, { left, right })
	end
	return ui.node("col", { key = "view", gap = "lg" }, { left, right })
end

local function pr_page(state: any, page: any): { any }
	local d = page.data
	local actions = {}
	if d and d.state == "OPEN" then
		table.insert(actions, button("Review changes", "review", { keys = { "v" }, variant = if d.draft then "default" else "primary" }))
	end
	local out = { title_row(state, if d then d.title else "Pull request", "#" .. page.number, actions) }
	if not d then
		table.insert(out, if page.problem then k.error_card("view", page.problem, "main") else k.skeleton("view", 8))
		return out
	end
	local word, tone
	if d.state == "MERGED" then
		word, tone = "Merged", "done"
	elseif d.state == "CLOSED" then
		word, tone = "Closed", "error"
	elseif d.draft then
		word, tone = "Draft", "muted"
	else
		word, tone = "Open", "success"
	end
	local n = #d.commits
	local line
	if d.state == "MERGED" then
		line = { ui.span(d.merged_by or d.author, "strong"), ui.span(" merged " .. k.plural(n, "commit") .. " into ", "muted"), ui.span(d.base, "code"), ui.span(" from ", "muted"), ui.span(d.head, "code"), ui.span(" " .. since(d.merged), "muted") }
	else
		line = { ui.span(d.author, "strong"), ui.span((if d.state == "OPEN" then " wants to merge " else " wanted to merge ") .. k.plural(n, "commit") .. " into ", "muted"), ui.span(d.base, "code"), ui.span(" from ", "muted"), ui.span(d.head, "code") }
	end
	table.insert(out, ui.node("row", { key = "state", gap = "sm", align = "center", wrap = true }, { pill(word, tone), text(line, { key = "line" }) }))
	local ci = data.ci(d.checks)
	local ci_span = k.ci_span(ci)
	local checks_label = { oct.span("workflow", "muted"), ui.span(" Checks  "), ui.span(tostring(#d.checks), "muted") }
	if ci_span then
		table.insert(checks_label, ui.span(" "))
		table.insert(checks_label, ci_span)
	end
	table.insert(out, ui.node("tabs", {
		key = "sub",
		active = page.sub,
		items = {
			{ id = "conversation", label = { oct.span("comment", "muted"), ui.span(" Conversation  "), ui.span(tostring(#d.timeline), "muted") } },
			{ id = "commits", label = { oct.span("commit", "muted"), ui.span(" Commits  "), ui.span(tostring(n), "muted") } },
			{ id = "checks", label = checks_label },
			{ id = "files", label = { oct.span("file", "muted"), ui.span(" Files changed  "), ui.span(tostring(#d.files), "muted"), ui.span("   +" .. d.additions, "success"), ui.span(" −" .. d.deletions, "error") } },
		},
	}))
	if page.sub == "commits" then
		table.insert(out, commits_view(state, page))
	elseif page.sub == "checks" then
		table.insert(out, checks_view(state, page))
	elseif page.sub == "files" then
		table.insert(out, files_view(state, page))
	else
		table.insert(out, conversation(state, page))
	end
	return out
end

-- Issue -------------------------------------------------------------------------------

-- A commit, as GitHub's commit page shows it: its message, who committed it
-- and when, then the files it changed beside each file's diff.
local function commit_page(state: any, page: any): { any }
	local d = page.data
	local out = { title_row(state, if d then d.title else "Commit", string.sub(page.sha, 1, 7), {}) }
	if not d then
		table.insert(out, if page.problem then k.error_card("view", page.problem, "main") else k.skeleton("view", 8))
		return out
	end
	local who = ui.node("row", { key = "who", gap = "sm", align = "center" }, {
		avatars.node(state.cx, d.author, d.avatar, "xs", state.redraw, "av"),
		text({ ui.span(d.author, "strong"), ui.span(" committed " .. since(d.time), "muted") }, { key = "t" }),
	})
	local meta = text({ ui.span(k.plural(d.parents, "parent") .. " · commit ", "muted"), ui.span(string.sub(d.sha, 1, 7), "code") }, { key = "meta" })
	local head = { ui.node("row", { key = "line", role = "gh.row", justify = "between", align = "center", gap = "md", wrap = true }, { who, meta }) }
	if d.body ~= "" then
		table.insert(head, ui.node("col", { key = "body", role = "gh.comment.body" }, { text({ ui.span(d.body) }, { key = "t" }) }))
	end
	table.insert(out, k.box("commit", nil, head))
	table.insert(out, files_view(state, page))
	return out
end

local function issue_page(state: any, page: any): { any }
	local d = page.data
	local out = { title_row(state, if d then d.title else "Issue", "#" .. page.number, {}) }
	if not d then
		table.insert(out, if page.problem then k.error_card("view", page.problem, "main") else k.skeleton("view", 8))
		return out
	end
	local word, tone
	if d.state == "OPEN" then
		word, tone = "Open", "success"
	elseif d.reason == "NOT_PLANNED" then
		word, tone = "Closed as not planned", "muted"
	else
		word, tone = "Closed", "done"
	end
	table.insert(out, ui.node("row", { key = "state", gap = "sm", align = "center", wrap = true }, {
		pill(word, tone),
		text({ ui.span(d.author, "strong"), ui.span(" opened this issue " .. since(d.created) .. " · " .. k.plural(#d.timeline, "comment"), "muted") }, { key = "line" }),
	}))
	local tl = { k.comment(state, "desc", { author = d.author, body = d.body, time = d.created }, "opened this issue") }
	for i, t in d.timeline do
		table.insert(tl, k.comment(state, "c" .. i, t))
	end
	if d.state ~= "OPEN" and d.closed then
		local g = if d.reason == "NOT_PLANNED" then { "skip", "muted", "closed this as not planned" } else { "issue_closed", "done", "closed this as completed" }
		table.insert(tl, k.event("closed", g[1], g[2], { ui.span(g[3] .. " " .. since(d.closed), "muted") }))
	end
	table.insert(tl, add_comment(state, d, if d.state == "OPEN" then "Close issue" else "Reopen issue"))
	local left = ui.node("col", { key = "tl", gap = "md", grow = 1, basis = 0, min = { w = 0 } }, tl)
	if wide(state) then
		table.insert(out, ui.node("row", { key = "view", gap = "lg", align = "start" }, { left, sidebar(state, d) }))
	else
		table.insert(out, ui.node("col", { key = "view", gap = "lg" }, { left, sidebar(state, d) }))
	end
	return out
end

-- Workflow run ----------------------------------------------------------------------------

local function run_page(state: any, page: any): { any }
	local d = page.data
	local actions = {}
	if d then
		local active = d.state == "running" or d.state == "queued"
		if active then
			table.insert(actions, button("Cancel workflow", "cancel_run", { keys = { "shift", "x" } }))
		else
			if d.state == "fail" or d.state == "cancelled" then
				table.insert(actions, button("Re-run failed jobs", "rerun_failed", { keys = { "f" }, variant = "primary" }))
			end
			table.insert(actions, button("Re-run all jobs", "rerun_all", { keys = { "shift", "f" } }))
		end
	end
	local out = { title_row(state, if d then d.title else "Workflow run", if d then d.workflow .. " #" .. tostring(d.number) else nil, actions) }
	if not d then
		table.insert(out, if page.problem then k.error_card("view", page.problem, "main") else k.skeleton("view", 8))
		return out
	end
	local active = d.state == "running" or d.state == "queued"
	table.insert(out, ui.node("row", { key = "state", gap = "sm", align = "center", wrap = true }, {
		pill(k.WORD[d.state] or d.state, k.TONE[d.state] or "muted"),
		text({
			ui.span("Triggered via " .. string.gsub(d.event, "_", " ") .. " " .. since(d.created) .. "  ·  ", "muted"),
			ui.span(d.sha, "code"),
			ui.span("  ", "muted"),
			ui.span(d.branch, "code"),
			ui.span("  ·  " .. (if active then "running for " .. duration(os.time() - (d.created or os.time())) else "took " .. duration(d.took)), "muted"),
			ui.span(if (d.attempt or 1) > 1 then "  ·  attempt " .. d.attempt else "", "muted"),
		}, { key = "line" }),
	}))
	local items = {}
	for _, j in d.jobs do
		local ic = ({ pass = { "check", "success" }, fail = { "x", "error" }, running = { "repeat", "accent" }, queued = { "clock", "pending" }, cancelled = { "stop", "muted" }, skip = { "minus", "muted" } })[j.state] or { "clock", "muted" }
		table.insert(items, { label = j.name, value = duration(j.took), icon = ic[1], tone = ic[2] })
	end
	local list = ui.list(items)
	local sel = 0
	for i, j in d.jobs do
		list.c[i].p.key = "j" .. i
		if j.id == page.job then
			sel = i
		end
	end
	with(list, {
		key = "jobs",
		selected = if sel > 0 then "main.view.left.jobs.j" .. sel else nil,
		empty = { ui.span("No jobs yet.", "muted") },
		max = { lines = math.max(8, (state.cx.rows or 30) - 14) },
	})
	local left = ui.node("col", { key = "left", gap = "sm", min = { w = "34ch" }, max = { w = "46ch" } }, {
		text({ ui.span("Jobs", "muted strong") }, { key = "h" }),
		list,
	})
	local right
	if sel > 0 then
		right = M.job_panel(state, "main.view.job", d.jobs[sel], page.log or {}, {})
	else
		right = text({ ui.span("Pick a job.", "muted") }, { key = "job" })
	end
	if wide(state) then
		table.insert(out, ui.node("row", { key = "view", gap = "lg", align = "start" }, { left, right }))
	else
		table.insert(out, ui.node("col", { key = "view", gap = "lg" }, { left, right }))
	end
	return out
end

-- Inbox ------------------------------------------------------------------------------------

local KIND_GLYPH = { PullRequest = "pr", Issue = "issue_opened", Release = "tag", Discussion = "comment_discussion", CheckSuite = "workflow", Commit = "commit" }

M.INBOX_FILTERS = { "unread", "review", "mine", "all" }

local function inbox_page(state: any, page: any): { any }
	local L = state.inbox
	local right = {}
	if L.filter == "unread" then
		table.insert(right, button("Mark all as read", "mark_all", { icon = "check", keys = { "shift", "m" }, variant = "quiet" }))
	end
	local out = { title_row(state, "Notifications", nil, right) }
	local head = ui.node("row", { justify = "between", align = "center" }, {
		text({ ui.span(if L.rows then k.plural(#L.rows, "notification") else "", "strong") }, { key = "n" }),
		ui.node("tabs", {
			key = "filter",
			variant = "segmented",
			active = L.filter,
			items = { { id = "unread", label = "Unread" }, { id = "review", label = "Review requested" }, { id = "mine", label = "Your pull requests" }, { id = "all", label = "All" } },
		}),
	})
	local rows = {}
	if L.problem and not L.rows then
		rows = { k.error_card("err", L.problem, "main.view.list") }
	elseif not L.rows then
		rows = { k.skeleton("sk", 8) }
	else
		for _, n in L.rows do
			local glyph = KIND_GLYPH[n.kind] or "bell"
			table.insert(rows, k.row(n.id, L.sel == n.id, {
				text({ oct.span(glyph, if n.unread then "accent" else "muted") }, { key = "ic" }),
				k.main(
					{ text({ ui.span(n.repo .. (if n.number then " #" .. n.number else ""), "muted") }, { key = "repo" }) },
					{ ui.span(n.title, if n.unread then "strong" else nil), ui.span(if n.draft then "   Draft" else "", "muted") }
				),
				k.trail({ text({ ui.span(n.reason .. "  ·  " .. since(n.updated), "muted") }, { key = "t" }) }),
			}))
		end
		if #rows == 0 then
			rows = { ui.node("empty", { key = "empty", icon = "check", title = if L.filter == "unread" then "All caught up!" else "Nothing here", text = "Take a break, write some code, do what you do best." }) }
		end
	end
	table.insert(out, ui.node("col", { key = "view", gap = "md" }, { k.box("list", head, rows) }))
	return out
end

-- Releases ------------------------------------------------------------------------------

local function size_word(n: number): string
	if n < 1024 then
		return n .. " B"
	elseif n < 1024 * 1024 then
		return string.format("%.1f KB", n / 1024)
	elseif n < 1024 * 1024 * 1024 then
		return string.format("%.1f MB", n / 1024 / 1024)
	end
	return string.format("%.2f GB", n / 1024 / 1024 / 1024)
end

local function release_box(state: any, page: any, r: any): any
	local selected = page.sel == r.id
	local head_left = { text({ ui.span(if r.name ~= "" then r.name else r.tag, "title") }, { key = "t" }) }
	if r.draft then
		table.insert(head_left, with(ui.badge("Draft", "muted"), { key = "draft" }))
	elseif r.latest then
		table.insert(head_left, with(ui.badge("Latest", "success"), { key = "latest" }))
	end
	if r.prerelease then
		table.insert(head_left, with(ui.badge("Pre-release", "warning"), { key = "pre" }))
	end
	local acts = {}
	if r.draft then
		table.insert(acts, button("Publish release", "publish_release=" .. r.id, { size = "sm", variant = "primary" }))
	end
	table.insert(acts, button("Edit", "edit_release=" .. r.id, { size = "sm", icon = "pen", keys = if selected then { "e" } else nil }))
	table.insert(acts, button("", "delete_release=" .. r.id, { size = "sm", icon = "trash", variant = "quiet", title = "Delete release" }))
	local head = ui.node("row", { justify = "between", align = "center", wrap = true }, {
		ui.node("row", { key = "l", gap = "sm", align = "center" }, head_left),
		ui.node("row", { key = "end", gap = "sm", align = "center" }, acts),
	})
	local body = {}
	table.insert(body, ui.node("col", { key = "notes", role = "gh.comment.body" }, {
		if r.body ~= "" then k.md(r.body) else text({ ui.span("No release notes.", "muted em") }, { key = "none" }),
	}))
	local rows = {}
	for i, a in r.assets do
		table.insert(rows, ui.node("row", { key = "a" .. i, role = "gh.row", gap = "md", align = "center" }, {
			text({ oct.span("file", "muted") }, { key = "ic" }),
			with(ui.text({ ui.link(a.name, a.url, "strong") }), { key = "n", grow = 1, basis = 0, min = { w = 0 }, truncate = "middle" }),
			text({ ui.span(size_word(a.size), "muted") }, { key = "s" }),
			text({ ui.span(k.thousands(a.downloads) .. " downloads", "muted") }, { key = "d" }),
		}))
	end
	local src = "https://github.com/" .. page.repo .. "/archive/refs/tags/" .. r.tag
	table.insert(rows, ui.node("row", { key = "zip", role = "gh.row", gap = "md", align = "center" }, {
		text({ oct.span("file", "muted") }, { key = "ic" }),
		with(ui.text({ ui.link("Source code (zip)", src .. ".zip", "strong") }), { key = "n", grow = 1 }),
	}))
	table.insert(rows, ui.node("row", { key = "tgz", role = "gh.row", gap = "md", align = "center" }, {
		text({ oct.span("file", "muted") }, { key = "ic" }),
		with(ui.text({ ui.link("Source code (tar.gz)", src .. ".tar.gz", "strong") }), { key = "n", grow = 1 }),
	}))
	table.insert(body, k.box("assets", text({ ui.span("Assets ", "strong"), ui.span(tostring(#r.assets + 2), "muted") }), rows))
	local right = ui.node("col", { key = "box", role = if selected then "gh.relbox.sel" else "gh.relbox", gap = "none", grow = 1, basis = 0, min = { w = 0 } }, {
		with(head, { key = "head", role = "gh.boxhead" }),
		ui.node("col", { key = "body", gap = "md", role = "gh.comment.body" }, body),
	})
	local meta = ui.node("col", { key = "meta", gap = "sm", min = { w = "18ch" }, max = { w = "22ch" } }, {
		text({ ui.span(if r.time then os.date("!%b %d", r.time) .. " · " .. since(r.time) else "", "muted") }, { key = "t" }),
		ui.node("row", { key = "who", gap = "sm", align = "center" }, {
			avatars.node(state.cx, r.author, r.avatar, "xs", state.redraw, "av"),
			text({ ui.span(r.author) }, { key = "n" }),
		}),
		text({ oct.span("tag", "muted"), ui.span(" " .. r.tag, "mono") }, { key = "tag" }),
		text({ oct.span("branch", "muted"), ui.span(" " .. r.target, "mono muted") }, { key = "target" }),
	})
	local kids = if wide(state) then { meta, right } else { right }
	return ui.node(if wide(state) then "row" else "col", {
		key = "r" .. r.id,
		role = "gh.relrow",
		gap = "lg",
		align = "start",
		actions = { click = "pick=" .. r.id },
	}, kids)
end

local function releases_page(state: any, page: any): { any }
	local out = { title_row(state, "Releases", nil, {
		button("Draft a new release", "new_release", { variant = "primary", keys = { "n" } }),
	}) }
	if page.problem and not page.rows then
		table.insert(out, k.error_card("view", page.problem, "main"))
		return out
	end
	if not page.rows then
		table.insert(out, k.skeleton("view", 8))
		return out
	end
	local kids = {}
	for _, r in page.rows do
		table.insert(kids, release_box(state, page, r))
	end
	if #kids == 0 then
		table.insert(kids, ui.node("empty", { key = "empty", icon = "tag", title = "There aren't any releases here", text = "Releases package software for people to download." }, {
			button("Create a new release", "new_release", { variant = "primary" }),
		}))
	end
	if page.more then
		table.insert(kids, ui.node("row", { key = "more", justify = "center" }, {
			button("Load more", "more_releases", { busy = page.more_loading, keys = { "shift", "l" } }),
		}))
	end
	table.insert(out, ui.node("col", { key = "view", gap = "lg" }, kids))
	return out
end

function M.view(state: any, page: any): { any }
	if page.kind == "pr" then
		return pr_page(state, page)
	elseif page.kind == "issue" then
		return issue_page(state, page)
	elseif page.kind == "run" then
		return run_page(state, page)
	elseif page.kind == "commit" then
		return commit_page(state, page)
	elseif page.kind == "releases" then
		return releases_page(state, page)
	end
	return inbox_page(state, page)
end

return M

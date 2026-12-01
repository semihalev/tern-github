--!nonstrict
-- The block's whole view: the repository or the open page in `main`, the
-- key legend and confirm strips in `dock`, dialogs in `layer`.

local k = require("./ui")
local util = require("./util")
local repo = require("./repo_view")
local pages = require("./pages")

local ui = tern.ui
local M = {}

M.TABS = repo.TABS
M.ROWS = repo.ROWS
M.INBOX_FILTERS = pages.INBOX_FILTERS

local button = k.button

local function confirm_strip(state: any): any
	local c = state.confirm
	if c.kind == "merge" then
		local verb = ({ squash = "Squash and merge", merge = "Create a merge commit", rebase = "Rebase and merge" })[c.method]
		return ui.card("Merge #" .. c.number .. " into " .. c.base .. "?", {
			ui.node("row", { key = "end", gap = "sm", align = "center" }, {
				button("Cancel", "cancel", { variant = "quiet", keys = { "esc" } }),
				button("Confirm " .. string.lower(verb), "confirm", { variant = "primary", keys = { "enter" }, busy = state.busy ~= nil }),
			}),
			ui.node("row", { key = "opts", gap = "md", align = "center" }, {
				ui.node("tabs", {
					key = "method",
					variant = "segmented",
					active = c.method,
					items = { { id = "squash", label = "Squash  1" }, { id = "merge", label = "Merge commit  2" }, { id = "rebase", label = "Rebase  3" } },
				}),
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

local function legend_entries(state: any): { any }
	local page = state.page
	if page then
		if page.kind == "pr" then
			local e = { { { "tab" }, "sections" }, { { "↑", "↓" }, "select" }, { { "c" }, "comment" } }
			if page.data and page.data.state == "OPEN" then
				table.insert(e, { { "v" }, "review" })
				table.insert(e, { { "m" }, "merge" })
			end
			table.insert(e, { { "o" }, "GitHub" })
			table.insert(e, { { "r" }, "refresh" })
			table.insert(e, { { "esc" }, "back" })
			return e
		elseif page.kind == "issue" then
			return { { { "c" }, "comment" }, { { "⇧X" }, "close/reopen" }, { { "o" }, "GitHub" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		elseif page.kind == "run" then
			return { { { "↑", "↓" }, "job" }, { { "l" }, "log" }, { { "f" }, "re-run failed" }, { { "o" }, "GitHub" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		end
		if page.kind == "commit" then
			return { { { "↑", "↓" }, "file" }, { { "o" }, "GitHub" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		end
		if page.kind == "releases" then
			return { { { "↑", "↓" }, "select" }, { { "n" }, "new" }, { { "e" }, "edit" }, { { "⇧P" }, "publish draft" }, { { "⇧X" }, "delete" }, { { "o" }, "GitHub" }, { { "r" }, "refresh" }, { { "esc" }, "back" } }
		end
		return { { { "↑", "↓" }, "select" }, { { "⏎" }, "open" }, { { "s" }, "filter" }, { { "m" }, "mark read" }, { { "esc" }, "back" } }
	end
	if state.search then
		return { { { "⏎" }, "search" }, { { "esc" }, "cancel" } }
	end
	local e = { { { "1-4" }, "tabs" }, { { "↑", "↓" }, "select" }, { { "⏎" }, "open" } }
	if state.tab == "code" then
		table.insert(e, { { "⌫" }, "up" })
	elseif state.tab == "issues" or state.tab == "pulls" then
		table.insert(e, { { "/" }, "filter" })
		table.insert(e, { { "s" }, "open/closed" })
		if state.tab == "issues" then
			table.insert(e, { { "n" }, "new" })
		end
	elseif state.tab == "actions" then
		table.insert(e, { { "s" }, "status" })
		table.insert(e, { { "w" }, "workflow" })
	end
	for _, x in { { { "t" }, "releases" }, { { "i" }, "inbox" }, { { "p" }, "repo" }, { { "o" }, "GitHub" }, { { "r" }, "refresh" } } do
		table.insert(e, x)
	end
	return e
end

local function dock(state: any): any
	local kids = {}
	if state.confirm then
		table.insert(kids, confirm_strip(state))
	end
	table.insert(kids, k.legend(legend_entries(state)))
	return ui.node("col", { key = "dock", gap = "sm" }, kids)
end

local function field_node(kind: string, key: string, f: any, placeholder: string, focused: boolean, extra: { [string]: any }?): any
	local p: { [string]: any } = { key = key, text = f.text, cursor = f.cursor, placeholder = placeholder }
	if not focused then
		p.cursor = nil
	end
	for name, v in extra or {} do
		p[name] = v
	end
	return ui.node(kind, p)
end

local REVIEW_SUBMIT = { comment = "Submit comment", approve = "Approve", changes = "Request changes" }

local function compose_overlay(state: any): any
	local m = state.modal
	local head, submit, placeholder, icon
	local kids = {}
	if m.action == "review" then
		head, icon = "Finish your review", "eye"
		submit = REVIEW_SUBMIT[m.review]
		placeholder = if m.review == "approve" then "Leave a comment (optional, Markdown)" else "Leave a comment (Markdown)"
		table.insert(kids, ui.node("tabs", {
			key = "type",
			variant = "segmented",
			active = m.review,
			items = { { id = "comment", label = "Comment" }, { id = "approve", label = "Approve" }, { id = "changes", label = "Request changes" } },
		}))
	elseif m.action == "new_issue" then
		head, icon, submit, placeholder = "Create new issue", "plus", "Create", "Type your description here… (Markdown)"
	elseif m.action == "release_new" or m.action == "release_edit" then
		local new = m.action == "release_new"
		head, icon, placeholder = if new then "Draft a new release" else "Edit release " .. m.tag, "tag", "Describe this release (Markdown)"
		submit = if not new then "Update release" elseif m.draft then "Save draft" else "Publish release"
	else
		head, icon, submit, placeholder = "Add a comment", "message", "Comment", "Use Markdown to format your comment"
	end
	local LABEL = { tag = "Tag, e.g. v1.2.0 (created on publish when missing)", target = "Target branch or commit", title = if m.action == "new_issue" then "Title" else "Release title" }
	if m.order[1] ~= "body" then
		local inputs = {}
		for _, name in m.order do
			if name ~= "body" then
				table.insert(inputs, field_node("input", name, m.fields[name], LABEL[name] or name, m.focus == name, {
					variant = "field",
					prompt = if m.action ~= "new_issue" then { ui.span(name .. "  ", "muted") } else nil,
				}))
			end
		end
		for _, n in inputs do
			table.insert(kids, n)
		end
	end
	table.insert(kids, field_node("editor", "body", m.fields.body, placeholder, m.focus == "body", { variant = "field", maxLines = 16, min = { h = "8lines" } }))
	if m.action == "release_new" or m.action == "release_edit" then
		local opts = {}
		if m.action == "release_new" then
			table.insert(opts, button("Generate release notes", "gen_notes", { size = "sm", icon = "sparkle", busy = m.generating }))
		end
		table.insert(opts, button("Set as a pre-release", "toggle_pre", { size = "sm", variant = "quiet", on = m.prerelease == true }))
		if m.action == "release_new" then
			table.insert(opts, button("Save as draft", "toggle_draft", { size = "sm", variant = "quiet", on = m.draft == true }))
		end
		table.insert(kids, ui.node("row", { key = "opts", gap = "sm", align = "center", wrap = true }, opts))
	end
	if m.problem then
		table.insert(kids, ui.text({ ui.span(m.problem, "error") }))
	end
	if m.action == "review" then
		table.insert(kids, ui.text({ ui.span("tab", "key"), ui.span(" switch Comment / Approve / Request changes", "muted") }))
	end
	table.insert(kids, ui.node("row", { key = "foot", gap = "sm", justify = "end" }, {
		button("Cancel", "cancel", { variant = "quiet", keys = { "esc" } }),
		button(submit, "submit", {
			variant = if m.review == "changes" then "danger" else "primary",
			keys = { "ctrl", "enter" },
			busy = state.busy ~= nil,
		}),
	}))
	return ui.node("overlay", {
		key = "compose",
		head = head,
		meta = if m.number then m.repo .. " #" .. m.number else m.repo,
		icon = icon,
		modal = true,
		size = "lg",
		anchor = "top",
		foot = "layer.compose.foot",
		actions = { outside = "cancel" },
	}, kids)
end

local SOURCE_ICON = { open = "arrow-right", recent = "history", yours = "user", search = "search" }

local function repo_overlay(state: any): any
	local m = state.modal
	local items = {}
	local kind, id = util.parse_page(m.query.text)
	local open_word = ({
		pr = "Open pull request #" .. tostring(id),
		issue = "Open issue #" .. tostring(id),
		run = "Open workflow run " .. tostring(id),
		releases = "Open its releases",
	})[kind or ""] or "Open this repository"
	for _, r in m.matches do
		local value = {}
		if r.private then
			table.insert(value, ui.span("Private  ", "muted"))
		end
		if r.stars and r.stars > 0 then
			table.insert(value, ui.span("★ " .. k.count(r.stars), "muted"))
		end
		table.insert(items, {
			label = { ui.span(r.repo, "strong") },
			detail = if r.source == "open" then open_word elseif r.description ~= "" then r.description else nil,
			value = if #value > 0 then value else nil,
			icon = SOURCE_ICON[r.source] or "folder",
		})
	end
	local list = ui.list(items)
	local kids = list.c or {}
	for i in m.matches do
		kids[i].p.key = "r" .. i
	end
	local typed = util.trim(m.query.text)
	k.with(list, {
		key = "recent",
		selected = if m.matches[m.index] then "layer.repo.recent.r" .. m.index else nil,
		empty = { ui.span(if typed == "" then "Type owner/name, paste a GitHub link, or search" elseif m.searching then "Searching GitHub…" else "Nothing matches", "muted") },
		max = { lines = 12 },
	})
	local status = { ui.span("↑↓", "key"), ui.span(" pick  ", "muted"), ui.span("⏎", "key"), ui.span(" open  ", "muted"), ui.span("esc", "key"), ui.span(" cancel", "muted") }
	if m.searching then
		table.insert(status, ui.span("   Searching GitHub…", "accent"))
	end
	return ui.node("overlay", {
		key = "repo",
		head = "Search or jump to a repository",
		icon = "search",
		modal = true,
		size = "lg",
		anchor = "top",
		actions = { outside = "cancel" },
	}, {
		field_node("input", "query", m.query, "owner/name, github.com/owner/name, a GitHub link, or words to search", true, { icon = "search", variant = "field" }),
		list,
		ui.text(status),
	})
end

-- The repository tab a page belongs under.
local PAGE_TAB = { pr = "pulls", issue = "issues", run = "actions", releases = "code", commit = "code" }

function M.render(state: any): any
	local main
	local page = state.page
	if page then
		local kids = {}
		-- GitHub keeps the repository's head and tabs over its pages.
		if page.kind ~= "inbox" and page.repo == state.repo then
			table.insert(kids, repo.head(state))
			table.insert(kids, repo.nav(state, PAGE_TAB[page.kind]))
		end
		for _, n in pages.view(state, page) do
			table.insert(kids, n)
		end
		main = ui.node("col", { gap = "lg" }, kids)
	else
		main = ui.node("col", { gap = "lg" }, repo.view(state))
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

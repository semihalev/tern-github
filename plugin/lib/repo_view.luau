--!nonstrict
-- A repository as GitHub shows it: the head with its counts, the tabs, and
-- the Code, Issues, Pull requests and Actions views.

local util = require("./util")
local oct = require("./oct")
local avatars = require("./avatars")
local k = require("./ui")
local mdlinks = require("./mdlinks")
local svgtheme = require("./svgtheme")

local ui = tern.ui
local M = {}

local ago, duration, since = util.ago, util.duration, util.since
local with, text, button = k.with, k.text, k.button

M.TABS = { "code", "issues", "pulls", "actions" }

-- Where each list's rows sit, for `reveal` after the selection moves.
M.ROWS = {
	code = "main.view.left.files.r",
	issues = "main.view.list.r",
	pulls = "main.view.list.r",
	actions = "main.view.runs.list.r",
}

-- A repository Markdown file as GitHub draws it: relative paths resolved, and
-- SVGs that follow the color scheme split per appearance.
local function repo_md(state: any, text: string, dir: string): any
	local md = mdlinks(text, state.repo, state.code.ref, dir)
	svgtheme.prefetch(md, state.redraw)
	if not svgtheme.themed(md) then
		return k.md(md)
	end
	return ui.node("col", { gap = "none" }, {
		with(k.md(svgtheme.for_mode(md, "light")), { key = "light", role = "gh.light" }),
		with(k.md(svgtheme.for_mode(md, "dark")), { key = "dark", role = "gh.dark" }),
	})
end

local function wide(state: any): boolean
	return (state.cx.cols or 0) >= 120
end
M.wide = wide

-- Head ----------------------------------------------------------------------------

function M.head(state: any): any
	local info = state.info
	local owner, name = string.match(state.repo or "", "^([^/]+)/(.+)$")
	local title = {
		oct.span("repo", "muted"),
		ui.span("  " .. (owner or "") .. " / ", "title muted"),
		ui.span(name or state.repo or "No repository", "title"),
	}
	local left = { text(title, { key = "name" }) }
	if info then
		table.insert(left, with(ui.badge(if info.private then "Private" else "Public", "neutral"), { key = "vis" }))
		if info.archived then
			table.insert(left, with(ui.badge("Archived", "warning"), { key = "arch" }))
		end
	end
	local right = {}
	if state.busy then
		table.insert(right, ui.node("spinner", { key = "busy", style = "dots", label = { ui.span(state.busy, "muted") } }))
	end
	local unread = state.unread or 0
	table.insert(right, k.ghbutton("bell", "bell", "Inbox", if unread > 0 then tostring(unread) else nil, "inbox", "Notifications (i)"))
	if info then
		table.insert(right, k.ghbutton("fork", "fork", "Fork", k.count(info.forks), "fork", "Fork on GitHub"))
		table.insert(right, k.ghbutton("star", if info.starred then "star_fill" else "star", "Star", k.count(info.stars), "star", "Star or unstar", info.starred))
	end
	table.insert(right, text({ oct.span("arrow_up_right") }, { key = "web", role = "gh.iconbtn", actions = { click = "open_repo" }, title = "Open on GitHub" }))
	local search = text({
		oct.span("search", "muted"),
		ui.span("  Search or jump to…", "muted"),
		ui.span("  "),
		ui.span("p", "key"),
	}, { key = "search", role = "gh.search", actions = { click = "repo" }, title = "Open a repository: owner/name, a GitHub link, or search" })
	local kids = {
		ui.node("row", { key = "top", justify = "between", align = "center", gap = "md", wrap = true }, {
			ui.node("row", { key = "start", gap = "sm", align = "center" }, left),
			search,
			ui.node("row", { key = "end", gap = "sm", align = "center" }, right),
		}),
	}
	if info and info.parent then
		table.insert(kids, text({ ui.span("forked from ", "muted"), ui.span(info.parent, "link") }, { key = "fork" }))
	end
	return ui.node("col", { key = "head", gap = "xs" }, kids)
end

function M.nav(state: any, active: string?): any
	local info = state.info
	local function label(glyph: string, name: string, n: number?): { any }
		local spans = { oct.span(glyph, "muted"), ui.span(" " .. name) }
		if n and n > 0 then
			table.insert(spans, ui.span("  " .. k.count(n), "muted"))
		end
		return spans
	end
	return ui.node("tabs", {
		key = "nav",
		active = active or state.tab,
		items = {
			{ id = "code", label = label("code", "Code") },
			{ id = "issues", label = label("issue_opened", "Issues", info and info.open_issues) },
			{ id = "pulls", label = label("pr", "Pull requests", info and info.open_pulls) },
			{ id = "actions", label = label("play", "Actions") },
		},
	})
end

-- Code ------------------------------------------------------------------------------

local function about(state: any): any
	local info = state.info
	if not info then
		return nil
	end
	local kids = { text({ ui.span("About", "strong") }, { key = "h" }) }
	table.insert(kids, text({ ui.span(if info.description ~= "" then info.description else "No description, website, or topics provided.", if info.description ~= "" then nil else "muted em") }, { key = "desc" }))
	if info.homepage ~= "" then
		table.insert(kids, text({ oct.span("link", "muted"), ui.span("  "), ui.link((string.gsub(info.homepage, "^https?://", "")), info.homepage, "strong") }, { key = "home" }))
	end
	if #info.topics > 0 then
		local chips = {}
		for i, t in info.topics do
			table.insert(chips, k.pill(t, "blue", "t" .. i))
		end
		table.insert(kids, ui.node("row", { key = "topics", gap = "xs", wrap = true }, chips))
	end
	-- Each one goes where GitHub's does: the README, the license file, and the
	-- stargazers, watchers and forks on github.com.
	local facts = {
		{ "book", "Readme", "readme" },
		info.license and { "law", info.license, "license" } or nil,
		{ "star", k.plural(info.stars, "star"), "stargazers" },
		{ "eye", k.thousands(info.watchers) .. " watching", "watchers" },
		{ "fork", k.plural(info.forks, "fork"), "forks" },
	}
	for i, f in facts do
		if f then
			table.insert(kids, text({ oct.span(f[1], "muted"), ui.span("  " .. f[2], "muted") }, { key = "f" .. i, actions = { click = f[3] } }))
		end
	end
	if not info.release then
		table.insert(kids, text({ ui.span(" ") }, { key = "gap" }))
		table.insert(kids, text({ ui.span("Releases", "strong"), ui.span("   No releases published", "muted") }, { key = "relh", actions = { click = "releases" } }))
	end
	if info.release then
		table.insert(kids, text({ ui.span(" ") }, { key = "gap" }))
		table.insert(kids, text({ ui.span("Releases ", "strong"), ui.span(tostring(info.release_count), "muted") }, { key = "relh", actions = { click = "releases" }, title = "All releases (t)" }))
		table.insert(kids, text({ oct.span("tag", "success"), ui.span("  " .. (if info.release.name ~= "" then info.release.name else info.release.tag), "strong"), ui.span("  Latest", "success") }, { key = "rel", actions = { click = "releases" } }))
		table.insert(kids, text({ ui.span(since(info.release.created), "muted") }, { key = "relt" }))
	end
	return ui.node("col", { key = "about", role = "gh.side", gap = "sm", min = { w = "28ch" }, max = { w = "36ch" } }, kids)
end

local function branch_select(state: any): any
	local info = state.info
	local code = state.code
	local options = {}
	for _, b in (info and info.branches) or {} do
		table.insert(options, b)
	end
	if #options == 0 and code.ref then
		options = { code.ref }
	end
	return ui.node("select", {
		key = "branch",
		variant = "field",
		value = code.ref,
		options = options,
		placeholder = "Branch",
		label = "Branch",
	})
end

local function crumbs(state: any): any
	local code = state.code
	local items = { { id = "/", label = string.match(state.repo, "/(.+)$") or state.repo } }
	local acc = ""
	for part in string.gmatch(code.path, "[^/]+") do
		acc = if acc == "" then part else acc .. "/" .. part
		table.insert(items, { id = acc, label = part })
	end
	if code.file then
		table.insert(items, { id = code.file.path, label = string.match(code.file.path, "([^/]+)$") })
	end
	return ui.node("breadcrumb", { key = "crumbs", variant = "path", items = items })
end

local function latest_head(state: any): any
	local d = state.code.details
	if not d or not d.latest then
		return ui.node("row", { gap = "sm", align = "center" }, { k.shimmer("t", "Reading the latest commit…") })
	end
	local c = d.latest
	local right = {}
	local ci = k.ci_span(c.ci)
	local spans = {}
	if ci then
		table.insert(spans, ci)
		table.insert(spans, ui.span("  "))
	end
	table.insert(spans, ui.span(c.sha, "mono muted"))
	table.insert(spans, ui.span("  ·  " .. since(c.time), "muted"))
	table.insert(right, text(spans, { key = "meta" }))
	if state.code.path == "" and d.commits > 0 then
		table.insert(right, text({ oct.span("history", "muted"), ui.span("  " .. k.plural(d.commits, "Commit"), "strong") }, { key = "count", actions = { click = "commits" } }))
	end
	return ui.node("row", { justify = "between", align = "center", gap = "md" }, {
		ui.node("row", { key = "who", gap = "sm", align = "center", grow = 1, basis = 0, min = { w = 0 } }, {
			avatars.node(state.cx, c.author, c.avatar, "xs", state.redraw, "av"),
			with(ui.text({ ui.span(c.author, "strong"), ui.span("  " .. c.message, "muted") }), { key = "msg", truncate = "end" }),
		}),
		ui.node("row", { key = "end", gap = "lg", align = "center" }, right),
	})
end

local function files_box(state: any): any
	local code = state.code
	local rows = {}
	if code.path ~= "" then
		table.insert(rows, k.row("up", code.sel == "up", {
			k.lead("dir", "muted"),
			k.main({ text({ ui.span("..", "strong") }, { key = "n" }) }),
		}))
	end
	local d = code.details
	for i, e in code.entries or {} do
		local last = d and d.last[e.path]
		local id = tostring(i)
		table.insert(rows, k.row(id, code.sel == id, {
			k.lead(if e.dir or e.submodule then "dir" else "file", if e.dir or e.submodule then "blue" else "muted"),
			ui.node("row", { key = "main", gap = "md", grow = 1, basis = 0, min = { w = 0 }, align = "center" }, {
				with(ui.text({ ui.span(e.name, if e.dir then "strong" else nil) }), { key = "n", basis = 0.32, grow = 0, shrink = 0, min = { w = 0 }, truncate = "middle" }),
				with(ui.text({ ui.span(if last then last.message else "", "muted") }), { key = "m", grow = 1, basis = 0, min = { w = 0 }, truncate = "end" }),
			}),
			k.trail({ text({ ui.span(if last then since(last.time) else "", "muted") }, { key = "t" }) }),
		}))
	end
	if code.entries and #code.entries == 0 then
		table.insert(rows, text({ ui.span("This folder is empty.", "muted") }, { key = "empty", role = "gh.row" }))
	end
	return k.box("files", latest_head(state), rows)
end

local LANG = {
	rs = "rust", lua = "lua", luau = "lua", go = "go", py = "python", js = "javascript", mjs = "javascript", ts = "typescript",
	tsx = "tsx", jsx = "jsx", json = "json", toml = "toml", yml = "yaml", yaml = "yaml", md = "markdown", sh = "bash",
	bash = "bash", zsh = "bash", c = "c", h = "c", cc = "cpp", cpp = "cpp", hpp = "cpp", java = "java", kt = "kotlin",
	swift = "swift", rb = "ruby", php = "php", cs = "csharp", sql = "sql", html = "html", css = "css", xml = "xml",
	svg = "xml", dockerfile = "dockerfile", makefile = "make", nix = "nix", zig = "zig", ex = "elixir", proto = "protobuf",
}

local function lang_of(path: string): string?
	local base = string.lower(string.match(path, "([^/]+)$") or path)
	return LANG[base] or LANG[string.match(base, "%.([%w]+)$") or ""]
end

local function size_word(n: number): string
	if n < 1024 then
		return n .. " Bytes"
	elseif n < 1024 * 1024 then
		return string.format("%.1f KB", n / 1024)
	end
	return string.format("%.1f MB", n / 1024 / 1024)
end

local function file_view(state: any): any
	local f = state.code.file
	local kids = {}
	if f.problem then
		return k.error_card("file", f.problem, "main.view.left")
	end
	if not f.blob then
		return k.shimmer("file", "Reading " .. f.path .. "…")
	end
	local b = f.blob
	local lines = 0
	if b.text then
		_, lines = string.gsub(b.text, "\n", "")
		if b.text ~= "" and string.sub(b.text, -1) ~= "\n" then
			lines += 1
		end
	end
	local head = ui.node("row", { justify = "between", align = "center" }, {
		text({ ui.span(if b.text then k.plural(lines, "line") .. "  ·  " else "", "muted"), ui.span(size_word(b.size), "muted") }, { key = "meta" }),
		ui.node("row", { key = "end", gap = "sm" }, {
			button("Raw", "raw", { size = "sm", variant = "quiet" }),
			button("", "copy_path", { size = "sm", icon = "copy", variant = "quiet", title = "Copy path" }),
		}),
	})
	if b.binary then
		table.insert(kids, text({ ui.span("Binary file not shown.", "muted") }, { key = "body", role = "gh.comment.body" }))
	elseif b.truncated or not b.text then
		table.insert(kids, text({ ui.span("This file is too large to show here; open it in the browser (o).", "muted") }, { key = "body", role = "gh.comment.body" }))
	elseif lang_of(f.path) == "markdown" then
		table.insert(kids, ui.node("col", { key = "body", role = "gh.comment.body" }, { repo_md(state, b.text, string.match(f.path, "^(.*)/[^/]+$") or "") }))
	else
		table.insert(kids, with(ui.code(b.text, lang_of(f.path), 1), { key = "body" }))
	end
	return k.box("file", head, kids)
end

local function code_view(state: any): any
	local code = state.code
	local left = {}
	local bar = { branch_select(state) }
	local info = state.info
	if info then
		table.insert(bar, text({ oct.span("branch", "muted"), ui.span(" " .. k.thousands(info.branch_count) .. " Branches", "muted") }, { key = "nb" }))
		table.insert(bar, text({ oct.span("tag", "muted"), ui.span(" " .. k.thousands(info.tag_count) .. " Tags", "muted") }, { key = "nt" }))
	end
	table.insert(left, ui.node("row", { key = "bar", justify = "between", align = "center", wrap = true }, {
		ui.node("row", { key = "start", gap = "md", align = "center" }, bar),
		ui.node("row", { key = "end", gap = "sm", align = "center" }, {
			button("Clone URL", "clone", { icon = "copy", size = "md", variant = "primary", title = "Copy the HTTPS clone URL" }),
		}),
	}))
	if code.path ~= "" or code.file then
		table.insert(left, crumbs(state))
	end
	if code.problem and not code.entries then
		table.insert(left, k.error_card("files", code.problem, "main.view.left"))
	elseif code.file then
		table.insert(left, file_view(state))
	elseif not code.entries then
		table.insert(left, k.skeleton("files", 10))
	else
		table.insert(left, files_box(state))
		local d = code.details
		if d and d.readme then
			table.insert(left, k.box("readme", text({ oct.span("book", "muted"), ui.span("  " .. (d.readme_name or "README"), "strong") }), {
				ui.node("col", { key = "body", role = "gh.readme.body" }, { repo_md(state, d.readme, code.path) }),
			}))
		end
	end
	local main = ui.node("col", { key = "left", gap = "md", grow = 1, basis = 0, min = { w = 0 } }, left)
	local side = about(state)
	if side and code.path == "" and not code.file then
		if wide(state) then
			return ui.node("row", { key = "view", gap = "lg", align = "start" }, { main, side })
		end
		return ui.node("col", { key = "view", gap = "lg" }, { main, side })
	end
	return ui.node("col", { key = "view", gap = "lg" }, { main })
end

-- Issues and pull requests ------------------------------------------------------------

local function issue_row(state: any, L: any, r: any): any
	local glyph, tone = k.state_icon(r)
	local first = { text({ ui.span(r.title, "strong") }, { key = "title" }) }
	for _, b in k.label_badges(r.labels) do
		table.insert(first, b)
	end
	local ci = r.pr and k.ci_span(r.ci)
	if ci then
		table.insert(first, text({ ci }, { key = "ci", title = "Checks" }))
	end
	local second
	if r.pr then
		local verb
		if r.state == "MERGED" then
			verb = " by " .. r.author .. " was merged " .. since(r.merged)
		elseif r.state == "CLOSED" then
			verb = " by " .. r.author .. " was closed " .. since(r.closed)
		else
			verb = " opened " .. since(r.created) .. " by " .. r.author
		end
		second = { ui.span("#" .. r.number .. verb, "muted") }
		if r.state == "OPEN" then
			if r.draft then
				table.insert(second, ui.span("  ·  Draft", "muted"))
			elseif r.review == "APPROVED" then
				table.insert(second, ui.span("  ·  Approved", "success"))
			elseif r.review == "CHANGES_REQUESTED" then
				table.insert(second, ui.span("  ·  Changes requested", "error"))
			elseif r.review == "REVIEW_REQUIRED" then
				table.insert(second, ui.span("  ·  Review required", "muted"))
			end
		end
	else
		if r.state == "OPEN" then
			second = { ui.span("#" .. r.number .. " · " .. r.author .. " opened " .. since(r.created), "muted") }
		else
			second = { ui.span("#" .. r.number .. " · by " .. r.author .. " was closed " .. since(r.closed), "muted") }
		end
	end
	local trail = {}
	if #r.assignees > 0 then
		local people = {}
		for i, a in r.assignees do
			table.insert(people, avatars.node(state.cx, a.login, a.avatar, "xs", state.redraw, "a" .. i))
		end
		table.insert(trail, ui.node("row", { key = "who", gap = "xs" }, people))
	end
	if r.comments > 0 then
		table.insert(trail, text({ oct.span("comment", "muted"), ui.span(" " .. r.comments, "muted") }, { key = "c" }))
	end
	return k.row(r.id, L.sel == r.id, { k.lead(glyph, tone), k.main(first, second), k.trail(trail) })
end

local function search_bar(state: any, L: any, kind: string): any
	local editing = state.search and state.search.tab == state.tab
	local f = if editing then state.search.field else nil
	local input = ui.node("input", {
		key = "q",
		text = if f then f.text else L.query,
		cursor = if f then f.cursor else nil,
		icon = "search",
		keys = if editing then nil else { "/" },
		variant = "field",
		clear = true,
		prompt = { ui.span("is:" .. kind .. " is:" .. L.state .. " ", "muted") },
	})
	local right = {}
	if kind == "issue" then
		table.insert(right, button("New issue", "new_issue", { variant = "primary", keys = { "n" } }))
	end
	return ui.node("row", { key = "bar", gap = "md", align = "center" }, {
		ui.node("col", { key = "q", grow = 1, basis = 0 }, { input }),
		ui.node("row", { key = "end", gap = "sm" }, right),
	})
end

local function state_toggle(L: any, kind: string): any
	local open_glyph = if kind == "pr" then "pr" else "issue_opened"
	local function part(key: string, glyph: string, n: number?, word: string, on: boolean): any
		return text({
			oct.span(glyph, if on then nil else "muted"),
			ui.span(" " .. (if n then k.thousands(n) .. " " else "") .. word, if on then "strong" else "muted"),
		}, { key = key, actions = { click = "state=" .. key } })
	end
	return ui.node("row", { gap = "lg", align = "center" }, {
		part("open", open_glyph, L.open, "Open", L.state == "open"),
		part("closed", "check", L.closed, "Closed", L.state == "closed"),
	})
end

local function issues_view(state: any, kind: string): any
	local L = state.lists[state.tab]
	local kids = { search_bar(state, L, kind) }
	if L.problem and not L.rows then
		table.insert(kids, k.error_card("list", L.problem, "main.view"))
	elseif not L.rows then
		table.insert(kids, k.box("list", state_toggle(L, kind), { k.skeleton("sk", 8) }))
	else
		local rows = {}
		for _, r in L.rows do
			table.insert(rows, issue_row(state, L, r))
		end
		if #rows == 0 then
			table.insert(rows, ui.node("empty", {
				key = "empty",
				icon = if kind == "pr" then "merge" else "note",
				title = "No results",
				text = "Try another search, or the other state.",
			}))
		end
		if L.cursor then
			table.insert(rows, ui.node("row", { key = "more", role = "gh.row", justify = "end" }, {
				button("Load more", "more", { size = "sm", busy = L.more_loading, keys = { "shift", "l" } }),
			}))
		end
		table.insert(kids, k.box("list", state_toggle(L, kind), rows))
	end
	return ui.node("col", { key = "view", gap = "md" }, kids)
end

-- Actions ------------------------------------------------------------------------------

local function runs_view(state: any): any
	local L = state.lists.actions
	local items = { { label = "All workflows", icon = "list" } }
	for _, w in L.workflows or {} do
		table.insert(items, { label = w.name, icon = "flow" })
	end
	local list = ui.list(items)
	local lk = list.c or {}
	lk[1].p.key = "all"
	for i, w in L.workflows or {} do
		lk[i + 1].p.key = "w" .. w.id
	end
	with(list, { key = "workflows", selected = "main.view.side.workflows." .. (if L.workflow then "w" .. L.workflow else "all") })
	local side = ui.node("col", { key = "side", gap = "sm", min = { w = "24ch" }, max = { w = "30ch" } }, {
		text({ ui.span("Actions", "strong") }, { key = "h" }),
		list,
	})
	local wf_name = "All workflows"
	for _, w in L.workflows or {} do
		if w.id == L.workflow then
			wf_name = w.name
		end
	end
	local head = ui.node("row", { justify = "between", align = "center" }, {
		text({ ui.span(if L.rows then k.plural(L.total or #L.rows, "workflow run") else "Workflow runs", "strong") }, { key = "n" }),
		ui.node("tabs", {
			key = "status",
			variant = "segmented",
			active = if L.status == "" then "all" else L.status,
			items = { { id = "all", label = "All" }, { id = "failure", label = "Failed" }, { id = "in_progress", label = "In progress" } },
		}),
	})
	local rows = {}
	if L.problem and not L.rows then
		rows = { k.error_card("err", L.problem, "main.view.runs.list") }
	elseif not L.rows then
		rows = { k.skeleton("sk", 8) }
	else
		for _, r in L.rows do
			local timing = { ui.span(since(r.created), "muted") }
			if r.took and r.state ~= "running" and r.state ~= "queued" then
				table.insert(timing, ui.span("  ·  " .. duration(r.took), "muted"))
			end
			table.insert(rows, k.row(r.id, L.sel == r.id, {
				text({ k.run_span(r.state) }, { key = "ic" }),
				k.main({ text({ ui.span(r.title, "strong") }, { key = "title" }) }, {
					ui.span(r.workflow .. " #" .. tostring(r.number) .. ": ", "muted"),
					ui.span(r.what, "muted"),
				}),
				k.trail({
					text({ ui.span(k.clip(r.branch, 28), "code") }, { key = "b", title = r.branch }),
					text(timing, { key = "t" }),
				}),
			}))
		end
		if #rows == 0 then
			rows = { ui.node("empty", { key = "empty", icon = "flow", title = "No workflow runs", text = "Nothing matches this workflow and status." }) }
		end
	end
	local runs = ui.node("col", { key = "runs", gap = "md", grow = 1, basis = 0, min = { w = 0 } }, {
		text({ ui.span(wf_name, "title"), ui.span(if L.workflow then "" else "   Showing runs from all workflows", "muted") }, { key = "title" }),
		k.box("list", head, rows),
	})
	if wide(state) then
		return ui.node("row", { key = "view", gap = "lg", align = "start" }, { side, runs })
	end
	return ui.node("row", { key = "view", gap = "lg", align = "start" }, { runs })
end

-- The view ------------------------------------------------------------------------------

function M.view(state: any): { any }
	local out = { M.head(state), M.nav(state) }
	if not state.repo then
		table.insert(out, ui.node("empty", {
			key = "view",
			icon = "folder",
			title = if state.resolving then "Finding the repository…" else "No repository",
			text = if state.repo_problem then state.repo_problem.text else "Pick the repository to show.",
		}, if state.resolving then {} else { button("Pick repository", "repo", { keys = { "p" }, variant = "primary" }) }))
		return out
	end
	if state.info_problem and not state.info then
		table.insert(out, k.error_card("view", state.info_problem, "main"))
		return out
	end
	if state.tab == "code" then
		table.insert(out, code_view(state))
	elseif state.tab == "issues" then
		table.insert(out, issues_view(state, "issue"))
	elseif state.tab == "pulls" then
		table.insert(out, issues_view(state, "pr"))
	else
		table.insert(out, runs_view(state))
	end
	return out
end

return M

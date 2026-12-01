--!nonstrict
-- Pieces every view shares: buttons, GitHub's boxed lists and rows, state
-- icons, label chips, comment boxes and the sidebar.

local util = require("./util")
local oct = require("./oct")
local avatars = require("./avatars")
local emoji = require("./emoji")

local ui = tern.ui
local M = {}

local ago, since = util.ago, util.since

function M.with(node: any, props: { [string]: any }): any
	local p = node.p or {}
	for k, v in props do
		p[k] = v
	end
	node.p = p
	return node
end
local with = M.with

function M.button(label: string, act: string, props: { [string]: any }?): any
	local p: { [string]: any } = { key = act, actions = { click = act } }
	for k, v in props or {} do
		p[k] = v
	end
	return ui.button(label, p)
end

function M.text(spans: { any }, props: { [string]: any }?): any
	return with(ui.text(spans), props or {})
end

-- A GitHub-style button with an octicon: `glyph`, `label` and a count chip.
function M.ghbutton(key: string, glyph: string, label: string, count: string?, act: string, title: string?, on: boolean?): any
	local spans = { oct.span(glyph, if on then nil else "muted"), ui.span(" " .. label) }
	if count then
		table.insert(spans, ui.span("  " .. count, "strong"))
	end
	return M.text(spans, { key = key, role = if on then "gh.btn.on" else "gh.btn", actions = { click = act }, title = title })
end

function M.legend(entries: { { any } }): any
	local spans = {}
	for _, e in entries do
		for _, k in e[1] do
			table.insert(spans, ui.span(k, "key"))
		end
		table.insert(spans, ui.span(" " .. e[2] .. "   ", "muted"))
	end
	return with(ui.text(spans), { key = "keys", role = "gh.legend" })
end

-- `s` cut to `n` characters with an ellipsis.
function M.clip(s: string, n: number): string
	local len = utf8.len(s)
	if len and len > n then
		return string.sub(s, 1, utf8.offset(s, n) - 1) .. "…"
	end
	return s
end

-- A count as GitHub shows it: 999, 1.2k, 12k.
function M.count(n: number): string
	if n < 1000 then
		return tostring(n)
	elseif n < 10000 then
		local s = string.format("%.1fk", n / 1000)
		return (string.gsub(s, "%.0k$", "k"))
	end
	return tostring(n // 1000) .. "k"
end

-- 1,234
function M.thousands(n: number): string
	local s = tostring(math.floor(n))
	local out = string.reverse((string.gsub(string.reverse(s), "(%d%d%d)", "%1,")))
	return (string.gsub(out, "^,", ""))
end

function M.plural(n: number, one: string, many: string?): string
	return M.thousands(n) .. " " .. (if n == 1 then one else (many or one .. "s"))
end

function M.error_card(key: string, problem: any, owner: string): any
	local kids = {
		M.button("Retry", "retry", { key = "end", icon = "repeat", keys = { "r" } }),
	}
	if problem.kind == "missing" then
		table.insert(kids, ui.text({ ui.span("Install the GitHub CLI on the machine that runs your panes.", "muted") }))
	elseif problem.kind == "auth" then
		table.insert(kids, ui.text({ ui.span("Run ", "muted"), ui.span("gh auth login", "code"), ui.span(" in a shell there.", "muted") }))
	end
	if problem.detail and problem.detail ~= "" then
		table.insert(kids, ui.code(problem.detail))
	end
	return ui.card(problem.text, kids, { key = key, icon = "warn", tone = "error", ["end"] = owner .. "." .. key .. ".end" })
end

-- GitHub Markdown from people and bots: shortcodes as emoji, no Run buttons.
function M.md(text: string): any
	return ui.md(emoji(text), { run = false })
end

function M.shimmer(key: string, text: string): any
	return ui.node("shimmer", { key = key, text = text })
end

function M.skeleton(key: string, rows: number?): any
	return ui.node("skeleton", { key = key, rows = rows or 6 })
end

-- Tones ------------------------------------------------------------------------

-- The tone nearest a GitHub label's hex color.
function M.tone_of_hex(hex: string): string
	local r, g, b = tonumber(string.sub(hex, 1, 2), 16), tonumber(string.sub(hex, 3, 4), 16), tonumber(string.sub(hex, 5, 6), 16)
	if not (r and g and b) then
		return "neutral"
	end
	r, g, b = r / 255, g / 255, b / 255
	local hi, lo = math.max(r, g, b), math.min(r, g, b)
	local d = hi - lo
	if d < 0.12 or hi < 0.15 then
		return "neutral"
	end
	local h
	if hi == r then
		h = 60 * (((g - b) / d) % 6)
	elseif hi == g then
		h = 60 * ((b - r) / d + 2)
	else
		h = 60 * ((r - g) / d + 4)
	end
	if h < 15 or h >= 330 then
		return "error"
	elseif h < 70 then
		return "warning"
	elseif h < 170 then
		return "success"
	elseif h < 255 then
		return "blue"
	end
	return "done"
end

function M.label_badges(labels: { any }, key: string?): { any }
	local out = {}
	for i, l in labels do
		table.insert(out, M.pill(l.name, M.tone_of_hex(l.color), (key or "l") .. i))
	end
	return out
end

-- GitHub's own colors that no Tern tone carries: "done" (merged, completed)
-- is GitHub's purple, "blue" its folder and topic blue; styles.css paints
-- them by role.
local PAINT = { done = "gh.done", blue = "gh.blue" }

-- The span token and node role that draw `tone`.
function M.paint(tone: string?): (string?, string?)
	if tone and PAINT[tone] then
		return nil, PAINT[tone]
	end
	return tone, nil
end

-- A state pill in `tone`, GitHub's colors included.
function M.pill(word: string, tone: string, key: string?): any
	local t, role = M.paint(tone)
	return with(ui.badge(word, t or "accent"), { key = key or "pill", role = role })
end

-- State icons -------------------------------------------------------------------

-- The octicon and tone of an issue's or pull request's state.
function M.state_icon(row: any): (string, string)
	if row.pr or row.kind == "pr" then
		if row.state == "MERGED" then
			return "merge", "done"
		elseif row.state == "CLOSED" then
			return "pr_closed", "error"
		elseif row.draft then
			return "pr_draft", "muted"
		end
		return "pr", "success"
	end
	if row.state == "OPEN" then
		return "issue_opened", "success"
	elseif row.reason == "NOT_PLANNED" then
		return "skip", "muted"
	end
	return "issue_closed", "done"
end

local CI_GLYPH = { pass = { "check", "success" }, fail = { "x", "error" }, pending = { "dot", "warning" } }
function M.ci_span(ci: string): any?
	local g = CI_GLYPH[ci]
	if not g then
		return nil
	end
	return oct.span(g[1], g[2])
end

local RUN_GLYPH = {
	pass = { "check_circle", "success" },
	fail = { "x_circle", "error" },
	cancelled = { "stop", "muted" },
	skip = { "skip", "muted" },
	running = { "sync", "warning" },
	queued = { "clock", "warning" },
}
function M.run_span(state: string): any
	local g = RUN_GLYPH[state] or { "dot", "muted" }
	return oct.span(g[1], g[2])
end

M.TONE = { pass = "success", fail = "error", pending = "pending", queued = "pending", running = "accent", cancelled = "muted", skip = "muted" }
M.WORD = { pass = "Success", fail = "Failure", pending = "Pending", queued = "Queued", running = "In progress", cancelled = "Cancelled", skip = "Skipped" }

-- Boxes and rows -----------------------------------------------------------------

-- A bordered box with a tinted head row, as GitHub frames its lists.
function M.box(key: string, head: any?, rows: { any }, props: { [string]: any }?): any
	local kids = {}
	if head then
		table.insert(kids, with(head, { key = "head", role = "gh.boxhead" }))
	end
	for _, r in rows do
		table.insert(kids, r)
	end
	local p: { [string]: any } = { key = key, role = "gh.box", gap = "none" }
	for k, v in props or {} do
		p[k] = v
	end
	return ui.node("col", p, kids)
end

-- One row of a box: a click selects `id`, a double click opens it.
function M.row(id: string, selected: boolean, kids: { any }): any
	return ui.node("row", {
		key = "r" .. id,
		role = if selected then "gh.row.sel" else "gh.row",
		align = "start",
		gap = "md",
		actions = { click = "pick=" .. id, dblclick = "open=" .. id },
	}, kids)
end

-- An octicon as the leading column of a row.
function M.lead(glyph: string, tone: string?): any
	local t, role = M.paint(tone)
	return M.text({ oct.span(glyph, t) }, { key = "ic", role = role })
end

-- A row's main column: a first line of nodes and a muted second line.
function M.main(first: { any }, second: { any }?): any
	local kids = { ui.node("row", { key = "a", gap = "sm", align = "center", wrap = true }, first) }
	if second then
		table.insert(kids, M.text(second, { key = "b" }))
	end
	return ui.node("col", { key = "main", gap = "xs", grow = 1, basis = 0, min = { w = 0 } }, kids)
end

function M.trail(kids: { any }): any
	return ui.node("row", { key = "end", gap = "md", align = "center" }, kids)
end

-- Comments ------------------------------------------------------------------------

local ROLE = { owner = "Owner", member = "Member", collaborator = "Collaborator", contributor = "Contributor" }

-- A GitHub comment box: avatar, "author commented 3h ago", the author's role, the body.
function M.comment(state: any, key: string, c: any, verb: string?): any
	local head = ui.node("row", { key = "head", role = "gh.comment.head", justify = "between", align = "center" }, {
		ui.node("row", { key = "who", gap = "sm", align = "center" }, {
			avatars.node(state.cx, c.author, c.avatar, "xs", state.redraw, "av"),
			M.text({ ui.span(c.author, "strong"), ui.span(" " .. (verb or "commented") .. " " .. since(c.time), "muted") }, { key = "t" }),
		}),
		ui.node("row", { key = "end", gap = "sm", align = "center" }, if ROLE[c.role or ""] then { with(ui.badge(ROLE[c.role], "neutral"), { key = "role" }) } else {}),
	})
	local body = if c.body ~= "" then M.md(c.body) else ui.text({ ui.span("No description provided.", "muted em") })
	return ui.node("col", { key = key, role = "gh.comment", gap = "none" }, {
		head,
		ui.node("col", { key = "body", role = "gh.comment.body" }, { body }),
	})
end

-- A timeline event line: an octicon, the actor and what happened.
function M.event(key: string, glyph: string, tone: string, spans: { any }): any
	return ui.node("row", { key = key, gap = "sm", align = "center" }, { M.lead(glyph, tone), M.text(spans, { key = "t" }) })
end

-- Sidebar ---------------------------------------------------------------------------

-- A sidebar section: a muted heading over its content.
function M.side_section(key: string, title: string, kids: { any }): any
	local all = { M.text({ ui.span(title, "muted strong") }, { key = "h" }) }
	for _, k in kids do
		table.insert(all, k)
	end
	return ui.node("col", { key = key, gap = "sm", role = "gh.sidesec" }, all)
end

function M.people(state: any, key: string, names: { string }, empty: string): { any }
	if #names == 0 then
		return { M.text({ ui.span(empty, "muted") }, { key = key }) }
	end
	local out = {}
	for i, n in names do
		table.insert(out, ui.node("row", { key = key .. i, gap = "sm", align = "center" }, {
			avatars.node(state.cx, n, nil, "xs", state.redraw, "av"),
			M.text({ ui.span(n) }, { key = "n" }),
		}))
	end
	return out
end

return M

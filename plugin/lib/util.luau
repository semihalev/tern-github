--!nonstrict
-- Small helpers shared by the host half: time, text and a program-owned text field.

local M = {}

-- Seconds since the epoch of an ISO 8601 UTC time (`2026-09-30T14:03:11Z`).
function M.epoch(iso: any): number?
	if type(iso) ~= "string" then
		return nil
	end
	local y, m, d, hh, mm, ss = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not (y and m and d and hh and mm and ss) then
		return nil
	end
	local year, month, day = tonumber(y), tonumber(m), tonumber(d)
	if month <= 2 then
		year -= 1
	end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * (if month > 2 then month - 3 else month + 9) + 2) // 5 + day - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	local days = era * 146097 + doe - 719468
	return days * 86400 + tonumber(hh) * 3600 + tonumber(mm) * 60 + tonumber(ss)
end

-- How long ago `t` was, compactly: `now`, `12m`, `5h`, `3d`, `2w`, `8mo`, `2y`.
function M.ago(t: number?): string
	if not t then
		return ""
	end
	local s = math.max(0, os.time() - t)
	if s < 60 then
		return "now"
	elseif s < 3600 then
		return s // 60 .. "m"
	elseif s < 86400 then
		return s // 3600 .. "h"
	elseif s < 86400 * 14 then
		return s // 86400 .. "d"
	elseif s < 86400 * 30 then
		return s // (86400 * 7) .. "w"
	elseif s < 86400 * 365 then
		return s // (86400 * 30) .. "mo"
	end
	return s // (86400 * 365) .. "y"
end

-- How long ago `t` was as a phrase: "just now", "12m ago", "3d ago".
function M.since(t: number?): string
	local a = M.ago(t)
	if a == "now" then
		return "just now"
	elseif a == "" then
		return ""
	end
	return a .. " ago"
end

-- A duration in seconds as `42s`, `3m 10s`, `1h 5m`.
function M.duration(s: number?): string
	if not s or s < 0 then
		return ""
	end
	if s < 60 then
		return s .. "s"
	elseif s < 3600 then
		return s // 60 .. "m " .. s % 60 .. "s"
	end
	return s // 3600 .. "h " .. (s % 3600) // 60 .. "m"
end

function M.first_lines(text: string, n: number): string
	local out = {}
	for line in string.gmatch(text, "[^\n]+") do
		table.insert(out, line)
		if #out == n then
			break
		end
	end
	return table.concat(out, "\n")
end

function M.last_lines(text: string, n: number): (string, number)
	local lines = string.split(text, "\n")
	if lines[#lines] == "" then
		table.remove(lines)
	end
	local total = #lines
	if total <= n then
		return table.concat(lines, "\n"), 0
	end
	return table.concat(lines, "\n", total - n + 1, total), total - n
end

function M.trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

function M.str(v: any): string
	if type(v) == "string" then
		return v
	elseif v == nil or type(v) == "userdata" then
		return ""
	end
	return tostring(v)
end

function M.login(v: any): string
	if type(v) == "table" and type(v.login) == "string" then
		return v.login
	end
	return "ghost"
end

-- A field's text and caret. Offsets are UTF-16 code units, as TSP counts them;
-- the text itself is UTF-8.

-- UTF-16 units of the character starting at byte `i`, and its byte length.
local function char_at(s: string, i: number): (number, number)
	local b = string.byte(s, i)
	if b < 0x80 then
		return 1, 1
	elseif b < 0xE0 then
		return 1, 2
	elseif b < 0xF0 then
		return 1, 3
	end
	return 2, 4
end

function M.u16len(s: string): number
	local n, i = 0, 1
	while i <= #s do
		local u, len = char_at(s, i)
		n += u
		i += len
	end
	return n
end

-- The byte index (1-based) where UTF-16 offset `n` falls, rounded down to a character.
local function byte_of(s: string, n: number): number
	local units, i = 0, 1
	while i <= #s do
		local u, len = char_at(s, i)
		if units + u > n then
			break
		end
		units += u
		i += len
	end
	return i
end

function M.splice16(s: string, from: number, to: number, text: string): string
	local a, b = byte_of(s, math.min(from, to)), byte_of(s, math.max(from, to))
	return string.sub(s, 1, a - 1) .. text .. string.sub(s, b)
end

-- OWNER/NAME from what someone pastes for a repository: `owner/name`,
-- `github.com/owner/name`, any github.com URL inside it, or an SSH remote.
function M.parse_repo(text: string): string?
	local s = M.trim(text)
	s = string.gsub(s, "^git@github%.com:", "")
	s = string.gsub(s, "^ssh://git@github%.com/", "")
	s = string.gsub(s, "^https?://", "")
	s = string.gsub(s, "^www%.", "")
	s = string.gsub(s, "^github%.com/", "")
	local owner, name = string.match(s, "^([%w%-_.]+)/([%w%-_.]+)")
	if not owner or string.find(s, "%s") then
		return nil
	end
	name = string.gsub(name, "%.git$", "")
	if name == "" or owner == "." or owner == ".." then
		return nil
	end
	return owner .. "/" .. name
end

-- The page a pasted GitHub link points at inside its repository:
-- ("pr" | "issue", number), ("run", id), ("releases") or nil.
function M.parse_page(text: string): (string?, string?)
	local s = M.trim(text)
	local n = string.match(s, "/pull/(%d+)")
	if n then
		return "pr", n
	end
	n = string.match(s, "/issues/(%d+)")
	if n then
		return "issue", n
	end
	n = string.match(s, "/actions/runs/(%d+)")
	if n then
		return "run", n
	end
	if string.find(s, "/releases", 1, true) then
		return "releases", nil
	end
	return nil, nil
end

export type Field = { text: string, cursor: number }

function M.field(text: string?): Field
	local t = text or ""
	return { text = t, cursor = M.u16len(t) }
end

local function insert(f: Field, text: string)
	f.text = M.splice16(f.text, f.cursor, f.cursor, text)
	f.cursor += M.u16len(text)
end

-- The UTF-16 length of the character before / after the caret.
local function prev_units(f: Field): number
	local i = byte_of(f.text, f.cursor)
	if i <= 1 then
		return 0
	end
	local j = i - 1
	while j > 1 and bit32.band(string.byte(f.text, j), 0xC0) == 0x80 do
		j -= 1
	end
	return (char_at(f.text, j))
end

local function next_units(f: Field): number
	local i = byte_of(f.text, f.cursor)
	if i > #f.text then
		return 0
	end
	return (char_at(f.text, i))
end

-- The UTF-16 offsets of the start and end of the line holding the caret.
local function line_bounds(f: Field): (number, number)
	local i = byte_of(f.text, f.cursor)
	local s = i
	while s > 1 and string.sub(f.text, s - 1, s - 1) ~= "\n" do
		s -= 1
	end
	local e = string.find(f.text, "\n", i, true) or (#f.text + 1)
	return M.u16len(string.sub(f.text, 1, s - 1)), M.u16len(string.sub(f.text, 1, e - 1))
end

-- Applies a key to the field; true when the field used it. Enter inserts a
-- newline only when `multiline`.
function M.field_key(f: Field, key: any, multiline: boolean): boolean
	if key.name == "paste" and key.text then
		local text = key.text
		if not multiline then
			text = string.gsub(text, "[\r\n]+", " ")
		end
		insert(f, (string.gsub(text, "\r\n?", "\n")))
		return true
	end
	if key.ctrl or key.meta then
		if key.name == "a" then
			f.cursor = (line_bounds(f))
			return true
		elseif key.name == "e" then
			local _, e = line_bounds(f)
			f.cursor = e
			return true
		elseif key.name == "u" then
			local s = line_bounds(f)
			f.text = M.splice16(f.text, s, f.cursor, "")
			f.cursor = s
			return true
		end
		return false
	end
	local name = key.name
	if name == "backspace" then
		local u = prev_units(f)
		if u > 0 then
			f.text = M.splice16(f.text, f.cursor - u, f.cursor, "")
			f.cursor -= u
		end
		return true
	elseif name == "delete" then
		local u = next_units(f)
		if u > 0 then
			f.text = M.splice16(f.text, f.cursor, f.cursor + u, "")
		end
		return true
	elseif name == "left" then
		f.cursor -= prev_units(f)
		return true
	elseif name == "right" then
		f.cursor += next_units(f)
		return true
	elseif name == "home" then
		f.cursor = (line_bounds(f))
		return true
	elseif name == "end" then
		local _, e = line_bounds(f)
		f.cursor = e
		return true
	elseif name == "enter" then
		if multiline then
			insert(f, "\n")
			return true
		end
		return false
	elseif name == "space" then
		insert(f, " ")
		return true
	elseif key.text and key.text ~= "" and not key.alt then
		insert(f, key.text)
		return true
	end
	return false
end

-- Applies a native `edit` event; false when it was computed against other text.
function M.field_edit(f: Field, ev: any): boolean
	if ev.len ~= nil and ev.len ~= M.u16len(f.text) then
		return false
	end
	f.text = M.splice16(f.text, ev.from or f.cursor, ev.to or f.cursor, ev.text or "")
	f.cursor = ev.cursor or f.cursor
	return true
end

return M

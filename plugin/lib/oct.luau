--!nonstrict
-- GitHub's Octicons, as the Nerd Font glyphs Tern's `icon` span token draws.

local GLYPH = {
	code = 0xF44F,
	issue_opened = 0xF41B,
	issue_closed = 0xF41D,
	issue_reopened = 0xF41C,
	skip = 0xF517,
	pr = 0xF407,
	pr_draft = 0xF4DD,
	pr_closed = 0xF4DC,
	merge = 0xF419,
	play = 0xF500,
	repo = 0xF401,
	star = 0xF41E,
	star_fill = 0xF51F,
	fork = 0xF402,
	eye = 0xF441,
	bell = 0xF49A,
	comment = 0xF41F,
	check = 0xF42E,
	check_circle = 0xF4A4,
	x = 0xF467,
	x_circle = 0xF530,
	dot = 0xF444,
	dir = 0xF4D3,
	file = 0xF4A5,
	branch = 0xF418,
	commit = 0xF417,
	tag = 0xF412,
	history = 0xF464,
	clock = 0xF43A,
	law = 0xF495,
	link = 0xF44C,
	book = 0xF405,
	stop = 0xF46E,
	sync = 0xF46A,
	slash = 0xF468,
	workflow = 0xF52E,
	search = 0xF422,
	people = 0xF4FD,
	lock = 0xF456,
	alert = 0xF421,
	arrow_up_right = 0xF46C,
}

local M = {}

-- The glyph of `name` as a string.
function M.char(name: string): string
	return utf8.char(GLYPH[name] or GLYPH.dot)
end

-- A span drawing octicon `name`, tinted with the span token `tone` when given.
function M.span(name: string, tone: string?): any
	return tern.ui.span(M.char(name), if tone then "icon " .. tone else "icon")
end

return M

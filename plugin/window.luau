--!nonstrict
-- The window half: palette commands that open the GitHub block for the
-- focused pane's repository, beside it or in a new tab.

local KIND = "github.app"

local function focused_cwd(cx: WindowCx): string?
	local id = cx.session:focused()
	for _, pane in cx.session:panes() do
		if pane.pane == id and pane.cwd and pane.cwd ~= "" then
			return pane.cwd
		end
	end
	return nil
end

local function open(cx: WindowCx, how: string)
	local cwd = focused_cwd(cx)
	local args = if cwd then { cwd } else {}
	if cx:new_block(KIND, args, how) == nil then
		cx:toast("error", "GitHub is not loaded on this host", "Install the plugin where your panes run.")
	end
end

tern.command({
	id = "open",
	title = "GitHub: open beside",
	icon = "merge",
	keys = { "alt+shift+cmd+g" },
	run = function(cx)
		open(cx, "beside")
	end,
})

tern.command({
	id = "open-tab",
	title = "GitHub: open in a new tab",
	icon = "merge",
	run = function(cx)
		open(cx, "tab")
	end,
})

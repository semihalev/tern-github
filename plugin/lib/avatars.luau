--!nonstrict
-- GitHub avatars as image blobs, fetched once per login and shared by every
-- block of this plugin.

local M = {}

-- login -> { blob = id } | { pending = true, waiting = { fn } } | { failed = true }
local cache: { [string]: any } = {}

local function url_of(login: string, url: string?): string
	if url and url ~= "" then
		return url .. (if string.find(url, "?", 1, true) then "&" else "?") .. "s=64"
	end
	return "https://avatars.githubusercontent.com/" .. login .. "?s=64"
end

-- The blob id of `login`'s avatar, or nil while it loads (then `ready` runs
-- once it arrives) or when it cannot be had.
function M.get(cx: any, login: string, url: string?, ready: () -> ()): string?
	if login == "" or login == "ghost" or string.find(login, "/", 1, true) then
		return nil
	end
	local entry = cache[login]
	if entry then
		if entry.blob then
			return entry.blob
		elseif entry.pending then
			table.insert(entry.waiting, ready)
		end
		return nil
	end
	entry = { pending = true, waiting = { ready } }
	cache[login] = entry
	local ok = pcall(function()
		tern.fetch(url_of(login, url), { timeout_ms = 15000 }, function(result)
			entry.pending = false
			if result.error or result.status ~= 200 or result.body == "" then
				entry.failed = true
				return
			end
			local mime = result.headers["content-type"] or "image/png"
			local okb, id = pcall(function()
				return cx:blob(result.body, mime)
			end)
			if okb then
				entry.blob = id
			else
				entry.failed = true
			end
			local waiting = entry.waiting
			entry.waiting = {}
			for _, fn in waiting do
				pcall(fn)
			end
		end)
	end)
	if not ok then
		entry.pending, entry.failed = false, true
	end
	return nil
end

-- An avatar node for `login`.
function M.node(cx: any, login: string, url: string?, size: string?, ready: () -> (), key: string?): any
	return tern.ui.node("avatar", {
		key = key,
		text = login,
		seed = login,
		blob = M.get(cx, login, url, ready),
		size = size or "sm",
		title = login,
	})
end

return M

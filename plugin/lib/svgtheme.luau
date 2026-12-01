--!nonstrict
-- SVG images that switch colors with `prefers-color-scheme` inside them (a
-- README logo) are drawn by Tern as pictures, which always read as light.
-- Each one is fetched once and split into a light and a dark copy, shown
-- in the copy of the Markdown drawn for each appearance (see `for_mode`).

local M = {}

-- url -> { light = path, dark = path } | false (nothing to split) | "pending"
local cache: { [string]: any } = {}

-- The SVG with its dark or light rules always on, written to the plugin's
-- data folder; the path Markdown can show.
-- `svg` with each `@media (prefers-color-scheme: …) { rules }` block unwrapped
-- to its rules when it names `keep`, and dropped otherwise: SVG renderers
-- that draw pictures often skip @media entirely.
local function unwrap(svg: string, keep: string): string
	local out, at = {}, 1
	while true do
		local s, e, scheme = string.find(svg, "@media%s*%(%s*prefers%-color%-scheme%s*:%s*(%a+)%s*%)%s*{", at)
		if not s then
			break
		end
		table.insert(out, string.sub(svg, at, s - 1))
		local depth, i = 1, e + 1
		while i <= #svg and depth > 0 do
			local ch = string.sub(svg, i, i)
			if ch == "{" then
				depth += 1
			elseif ch == "}" then
				depth -= 1
			end
			i += 1
		end
		if scheme == keep then
			table.insert(out, string.sub(svg, e + 1, i - 2))
		end
		at = i
	end
	table.insert(out, string.sub(svg, at))
	return table.concat(out)
end

local function variant(url: string, svg: string, dark: boolean): string
	local s = unwrap(svg, if dark then "dark" else "light")
	local dir = tern.plugin.data .. "/svg"
	if not tern.fs.exists(dir) then
		tern.fs.mkdir(dir)
	end
	local path = dir .. "/" .. string.sub(tern.sha256(url), 1, 16) .. (if dark then "-dark" else "-light") .. ".svg"
	tern.fs.write(path, s)
	return path
end

local function svg_urls(text: string): { string }
	local out, seen = {}, {}
	local function add(url: string)
		local clean = string.match(url, "^([^#?]+)") or url
		if string.match(string.lower(clean), "%.svg$") and string.match(clean, "^https?://") and not seen[clean] then
			seen[clean] = true
			table.insert(out, clean)
		end
	end
	for url in string.gmatch(text, "<[Ii][Mm][Gg][^>]-%s[Ss][Rr][Cc]%s*=%s*[\"']?([^\"'%s>]+)") do
		add(url)
	end
	for url in string.gmatch(text, "!%[[^%]]*%]%(([^%)%s]+)") do
		add(url)
	end
	return out
end

-- Fetches the SVGs `text` shows that are not known yet; `ready` runs after each one.
function M.prefetch(text: string, ready: () -> ())
	for _, url in svg_urls(text) do
		if cache[url] == nil then
			cache[url] = "pending"
			local ok = pcall(function()
				tern.fetch(url, { timeout_ms = 15000 }, function(result)
					if result.error or result.status ~= 200 or not string.find(result.body, "prefers%-color%-scheme") then
						cache[url] = false
						return
					end
					local okv, light, dark = pcall(function()
						return variant(url, result.body, false), variant(url, result.body, true)
					end)
					cache[url] = if okv then { light = light, dark = dark } else false
					pcall(ready)
				end)
			end)
			if not ok then
				cache[url] = false
			end
		end
	end
end

local SRC = "([Ss][Rr][Cc]%s*=%s*[\"']?)([^\"'%s>]+)"

-- Which appearance a source is for: "dark", "light" or nil (both).
local function mode_of(url: string): string?
	if string.find(url, "#gh-dark-mode-only", 1, true) then
		return "dark"
	elseif string.find(url, "#gh-light-mode-only", 1, true) then
		return "light"
	end
	return nil
end

local function strip(url: string): string
	return (string.gsub(url, "#gh%-%a+%-mode%-only$", ""))
end

-- `text` as it reads in appearance `mode` ("light" or "dark"): images for the
-- other appearance dropped, a <picture> reduced to the source for this one,
-- and split SVGs pointing at this appearance's copy. Tern shows a block's
-- Markdown the same in both appearances, so the view draws one copy per
-- appearance and styles.css hides the other.
function M.for_mode(text: string, mode: string): string
	-- <picture>: the <source> whose media names this mode wins over the <img>.
	text = string.gsub(text, "<[Pp][Ii][Cc][Tt][Uu][Rr][Ee][^>]*>(.-)</[Pp][Ii][Cc][Tt][Uu][Rr][Ee]>", function(inner)
		local img = string.match(inner, "<[Ii][Mm][Gg][^>]->") or ""
		for source in string.gmatch(inner, "<[Ss][Oo][Uu][Rr][Cc][Ee][^>]->") do
			local media = string.match(source, "prefers%-color%-scheme%s*:%s*(%a+)")
			local srcset = string.match(source, "[Ss][Rr][Cc][Ss][Ee][Tt]%s*=%s*[\"']?([^\"'%s>,]+)")
			if media == mode and srcset and img ~= "" then
				return (string.gsub(img, SRC, function(head)
					return head .. srcset
				end, 1))
			end
		end
		return img
	end)
	-- <img>: drop the other appearance's, use this appearance's SVG copy.
	text = string.gsub(text, "<[Ii][Mm][Gg][^>]->", function(tag)
		local url = string.match(tag, "%s[Ss][Rr][Cc]%s*=%s*[\"']?([^\"'%s>]+)")
		if not url then
			return tag
		end
		local m = mode_of(url)
		if m and m ~= mode then
			return ""
		end
		local clean = strip(url)
		local v = cache[clean]
		local target = if type(v) == "table" then v[mode] else clean
		return (string.gsub(tag, SRC, function(head)
			return head .. target
		end, 1))
	end)
	-- Markdown images, the same way.
	text = string.gsub(text, "!%[([^%]]*)%]%(([^%)%s]+)%)", function(alt, url)
		local m = mode_of(url)
		if m and m ~= mode then
			return ""
		end
		local clean = strip(url)
		local v = cache[clean]
		return "![" .. alt .. "](" .. (if type(v) == "table" then v[mode] else clean) .. ")"
	end)
	return text
end

-- Whether `text` reads differently in the two appearances.
function M.themed(text: string): boolean
	if string.find(text, "-mode-only", 1, true) or string.find(string.lower(text), "<picture", 1, true) then
		return true
	end
	for url, v in cache do
		if type(v) == "table" and string.find(text, url, 1, true) then
			return true
		end
	end
	return false
end

return M

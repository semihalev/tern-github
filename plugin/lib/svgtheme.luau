--!nonstrict
-- SVG images that switch colors with `prefers-color-scheme` inside them (a
-- README logo) are drawn by Tern as pictures, which always read as light.
-- Each one is fetched once and split into a light and a dark copy, shown
-- with a `<picture>` whose dark source Tern picks in the dark appearance.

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
		if string.match(string.lower(clean), "%.svg$") and string.match(url, "^https?://") and not seen[url] then
			seen[url] = true
			table.insert(out, url)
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

-- `text` with each split SVG shown twice, one copy per appearance.
function M.apply(text: string): string
	text = string.gsub(text, "<[Ii][Mm][Gg][^>]->", function(tag)
		local url = string.match(tag, "%s[Ss][Rr][Cc]%s*=%s*[\"']?([^\"'%s>]+)")
		local v = url and cache[url]
		if type(v) ~= "table" then
			return tag
		end
		local function swap(uri: string): string
			return (string.gsub(tag, "([Ss][Rr][Cc]%s*=%s*[\"']?)[^\"'%s>]+", function(head)
				return head .. uri
			end, 1))
		end
		return '<picture><source media="(prefers-color-scheme: dark)" srcset="' .. v.dark .. '">' .. swap(v.light) .. "</picture>"
	end)
	text = string.gsub(text, "!%[([^%]]*)%]%(([^%)%s]+)%)", function(alt, url)
		local v = cache[url]
		if type(v) ~= "table" then
			return nil
		end
		return '<picture><source media="(prefers-color-scheme: dark)" srcset="' .. v.dark .. '"><img src="' .. v.light .. '" alt="' .. alt .. '"></picture>'
	end)
	return text
end

return M

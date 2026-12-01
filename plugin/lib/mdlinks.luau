--!nonstrict
-- Relative links and images in a repository's Markdown, made absolute the
-- way GitHub resolves them: images to the raw file, links to its page.

-- `path` under folder `dir`, with `./` and `../` resolved.
local function join(dir: string, path: string): string
	local parts = {}
	if string.sub(path, 1, 1) ~= "/" then
		for p in string.gmatch(dir, "[^/]+") do
			table.insert(parts, p)
		end
	end
	for p in string.gmatch(path, "[^/]+") do
		if p == ".." then
			table.remove(parts)
		elseif p ~= "." then
			table.insert(parts, p)
		end
	end
	return table.concat(parts, "/")
end

local function absolute(url: string): boolean
	return string.match(url, "^%a[%w+.-]*:") ~= nil or string.sub(url, 1, 2) == "//" or string.sub(url, 1, 1) == "#"
end

-- Rewrites `text`, a Markdown file in folder `dir` of `repo` at `ref`.
return function(text: string, repo: string, ref: string, dir: string): string
	local raw = "https://raw.githubusercontent.com/" .. repo .. "/" .. ref .. "/"
	local page = "https://github.com/" .. repo .. "/blob/" .. ref .. "/"
	local function fix(url: string, base: string): string
		if url == "" or absolute(url) then
			return url
		end
		local path, rest = string.match(url, "^([^#?]*)(.*)$")
		return base .. join(dir, path) .. rest
	end
	-- Markdown images first, then links that are not images.
	text = string.gsub(text, "(!%[[^%]]*%]%()([^%)%s]+)", function(head, url)
		return head .. fix(url, raw)
	end)
	text = string.gsub(text, "([^!]%[[^%]]*%]%()([^%)%s]+)", function(head, url)
		return head .. fix(url, page)
	end)
	-- HTML: <img src>, <source srcset>, <a href>.
	text = string.gsub(text, "(<[Ii][Mm][Gg][^>]-%s[Ss][Rr][Cc]%s*=%s*[\"']?)([^\"'%s>]+)", function(head, url)
		return head .. fix(url, raw)
	end)
	text = string.gsub(text, "(<[Ss][Oo][Uu][Rr][Cc][Ee][^>]-%s[Ss][Rr][Cc][Ss][Ee][Tt]%s*=%s*[\"']?)([^\"'%s>]+)", function(head, url)
		return head .. fix(url, raw)
	end)
	text = string.gsub(text, "(<[Aa][^>]-%s[Hh][Rr][Ee][Ff]%s*=%s*[\"']?)([^\"'%s>]+)", function(head, url)
		return head .. fix(url, page)
	end)
	return text
end

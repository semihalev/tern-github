--!nonstrict
-- GitHub's emoji shortcodes (`:tada:`) turned into the emoji, outside code,
-- for the shortcodes bots and people use most.

local CODES = {
	["+1"] = "👍", ["-1"] = "👎", thumbsup = "👍", thumbsdown = "👎", x = "❌", warning = "⚠️",
	white_check_mark = "✅", heavy_check_mark = "✔️", check = "✔️", heavy_multiplication_x = "✖️",
	rocket = "🚀", tada = "🎉", eyes = "👀", bug = "🐛", loudspeaker = "📢", memo = "📝", sparkles = "✨",
	fire = "🔥", bulb = "💡", construction = "🚧", boom = "💥", zap = "⚡", lock = "🔒", unlock = "🔓",
	arrow_up = "⬆️", arrow_down = "⬇️", arrow_right = "➡️", arrow_left = "⬅️", arrow_up_small = "🔼",
	arrow_down_small = "🔽", chart_with_upwards_trend = "📈", chart_with_downwards_trend = "📉",
	information_source = "ℹ️", exclamation = "❗", question = "❓", heart = "❤️", smile = "😄",
	smiley = "😃", laughing = "😆", thinking = "🤔", pray = "🙏", ok_hand = "👌", wave = "👋", clap = "👏",
	muscle = "💪", raised_hands = "🙌", confused = "😕", hooray = "🎉", recycle = "♻️", wrench = "🔧",
	hammer = "🔨", gear = "⚙️", package = "📦", book = "📖", books = "📚", link = "🔗", pushpin = "📌",
	mag = "🔍", bell = "🔔", no_entry = "⛔", no_entry_sign = "🚫", stop_sign = "🛑", hourglass = "⌛",
	stopwatch = "⏱️", calendar = "📅", star = "⭐", star2 = "🌟", trophy = "🏆", gift = "🎁", lipstick = "💄",
	art = "🎨", lady_beetle = "🐞", green_heart = "💚", broken_heart = "💔", red_circle = "🔴",
	green_circle = "🟢", yellow_circle = "🟡", large_blue_circle = "🔵", white_circle = "⚪",
	black_circle = "⚫", umbrella = "☂️", robot = "🤖", seedling = "🌱", bookmark = "🔖", label = "🏷️",
	speech_balloon = "💬", rotating_light = "🚨", heavy_plus_sign = "➕", heavy_minus_sign = "➖",
	twisted_rightwards_arrows = "🔀", truck = "🚚", page_facing_up = "📄", card_file_box = "🗃️",
	alembic = "⚗️", test_tube = "🧪", see_no_evil = "🙈", technologist = "🧑‍💻", rewind = "⏪",
	fast_forward = "⏩", arrows_counterclockwise = "🔄", building_construction = "🏗️", wastebasket = "🗑️",
	heavy_exclamation_mark = "❗", grey_question = "❔", cop = "👮", globe_with_meridians = "🌐",
	white_circle_check = "✅", one = "1️⃣", two = "2️⃣", three = "3️⃣", ["100"] = "💯",
}

local function convert(s: string): string
	return (string.gsub(s, ":([%w_%+%-]+):", function(name)
		return CODES[name]
	end))
end

-- `text` with its shortcodes replaced, leaving fenced code blocks and inline code alone.
return function(text: string): string
	if not string.find(text, ":", 1, true) then
		return text
	end
	local out = {}
	local fenced = false
	for _, line in string.split(text, "\n") do
		if string.match(line, "^%s*```") or string.match(line, "^%s*~~~") then
			fenced = not fenced
			table.insert(out, line)
		elseif fenced then
			table.insert(out, line)
		else
			local parts = string.split(line, "`")
			for i = 1, #parts, 2 do
				parts[i] = convert(parts[i])
			end
			table.insert(out, table.concat(parts, "`"))
		end
	end
	return table.concat(out, "\n")
end

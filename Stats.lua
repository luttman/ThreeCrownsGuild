-- ThreeCrownsGuild: the Stats tab. Your game statistics next to your guildmates'.
--
-- Messages (prefix "TCGSTATS1", guild only, fields separated by ";", "-" = unknown):
--   S;9 stats;10 deaths   K;22 boss kills   R;6 level-up times   D = stopped sharing
-- Older versions used the same prefix with other letters. Those messages are ignored.
local interfaceVersion = select(4, GetBuildInfo())
if interfaceVersion < 16000 or interfaceVersion >= 17000 then return end -- WoW Forever only
local _, addon = ...

local secret = issecretvalue or function() return false end
local PREFIX = "TCGSTATS1"

-- { key, header, statistic ID }. Peak gold has no statistic ID, see snapshot().
local stats = {
    { "quests", "Quests", 98 }, { "kills", "Mob kills", 107 }, { "dungeons", "Dungeons", 932 },
    { "raid10", "10p raids", 933 }, { "raid20", "20p raids", 934 }, { "raid40", "40p raids", 64184 },
    { "posted", "Posted", 329 }, { "bought", "Purchases", 330 }, { "peakGold", "Peak gold" },
}
local deaths = {
    { "deaths", "Total", 60 }, { "dungeonDeaths", "Dungeon", 918 }, { "raid10Deaths", "10p raids", 917 },
    { "raid20Deaths", "20p raids", 64183 }, { "raid40Deaths", "40p raids", 64185 },
    { "players", "Players", 1501 }, { "falling", "Falling", 114 }, { "drowning", "Drowning", 112 },
    { "fire", "Fire/lava", 115 }, { "fatigue", "Fatigue", 113 },
}
local bosses = {}
for _, boss in ipairs({
    { "Bazzalan", 15027 }, { "Mutanus", 15028 }, { "Arugal", 1092 }, { "Bazil Thredd", 15029 },
    { "Aku'mai", 6137 }, { "Charlga", 6139 }, { "Thermaplugg", 6140 }, { "Amnennar", 6141 },
    { "Mograine", 1093 }, { "Whitemane", 6786 }, { "Archaedas", 6142 }, { "Ukorz", 1094 },
    { "Wild King", 63580 }, { "Theradras", 6143 }, { "Eranikus", 6144 }, { "Thaurissan", 1095 },
    { "Gordok", 6146 }, { "Wyrmthalak", 6145 }, { "Drakkisath", 1096 }, { "Gandling", 15030 },
    { "Rivendare", 15031 }, { "Onyxia", 1098 },
}) do bosses[#bosses + 1] = { "boss" .. boss[2], boss[1], boss[2] } end
local race = {}
for level = 10, 60, 10 do race[#race + 1] = { "reached" .. level, "Level " .. level } end

local statsAndDeaths = {}
for _, columns in ipairs({ stats, deaths }) do
    for _, column in ipairs(columns) do statsAndDeaths[#statsAndDeaths + 1] = column end
end

-- The largest values keep every message under the game's 255 bytes: S 229, K 177, R 67.
local packets = {
    S = { columns = statsAndDeaths, max = 99999999999 },
    K = { columns = bosses, max = 9999999 },
    R = { columns = race }, -- times: from 1 to now
}

local db, settings, guild, records -- records: [name] = { [key] = value } of the current guild
local redraw

-- ---------------------------------------------------------------- our own numbers

local function readStatistic(id)
    local ok, value = pcall(GetStatistic, id)
    if not ok or secret(value) then return end
    if type(value) == "number" then return value >= 0 and value or nil end
    if type(value) ~= "string" then return end
    if value == "--" then return 0 end
    -- the game returns localized, grouped integers for these counters
    local digits = value:gsub("[,%.%s']", ""):gsub("\194\160", ""):gsub("\226\128\175", "")
    if digits:match("^%d+$") then return tonumber(digits) end
end

local function snapshot()
    local record = {}
    if GetAchievementCriteriaInfo then
        -- the criterion returns copper, without the localized money formatting of GetStatistic
        local ok, _, _, _, copper = pcall(GetAchievementCriteriaInfo, 334, 1, true)
        if ok and not secret(copper) and type(copper) == "number" and copper >= 0 then record.peakGold = copper end
    end
    if GetStatistic then
        for _, columns in ipairs({ statsAndDeaths, bosses }) do
            for _, column in ipairs(columns) do
                if column[3] then record[column[1]] = readStatistic(column[3]) end
            end
        end
    end
    return record
end

-- ---------------------------------------------------------------- sharing

local function encode(kind, record)
    local packet, out = packets[kind], { kind }
    for _, column in ipairs(packet.columns) do
        local value = record[column[1]]
        out[#out + 1] = value and (not packet.max or value <= packet.max) and ("%.0f"):format(value) or "-"
    end
    return table.concat(out, ";")
end

local function decode(message) -- the kind's columns and the values, or nil if anything is off
    local packet = packets[message:sub(1, 1)]
    if not packet or message:sub(2, 2) ~= ";" then return end
    local max, record, index = packet.max or GetServerTime() + 60, {}, 0
    for token in message:sub(2):gmatch(";([^;]*)") do
        index = index + 1
        local column = packet.columns[index]
        if not column then return end
        if token ~= "-" then
            local value = token:match("^%d+$") and tonumber(token)
            if not value or value > max or (not packet.max and value == 0) then return end
            record[column[1]] = value
        end
    end
    if index == #packet.columns then return packet.columns, record end
end

local function send(message)
    local locked = C_ChatInfo.InChatMessagingLockdown
    if not guild or (locked and locked()) then return end
    pcall(C_ChatInfo.SendAddonMessage, PREFIX, message, "GUILD")
end

local function share()
    if not settings.shareStats then return send("D") end
    local record = snapshot()
    send(encode("S", record))
    send(encode("K", record))
    if next(settings.race) then send(encode("R", settings.race)) end
end

local function receive(prefix, message, distribution, sender)
    if not records or secret(prefix) or secret(message) or secret(distribution) or secret(sender) then return end
    if prefix ~= PREFIX or distribution ~= "GUILD" or type(message) ~= "string" or #message > 255
        or type(sender) ~= "string" or not sender:match("^[^|%c]+$") then return end
    sender = addon.chatName(sender)
    if sender == addon.ownChatName() then return end
    if message == "D" then
        records[sender] = nil
    else
        local columns, record = decode(message)
        if not columns then return end
        local row = records[sender] or {}
        for _, column in ipairs(columns) do row[column[1]] = record[column[1]] end
        records[sender] = row
    end
    redraw()
end

function addon.ShareStats(on) -- /tc share on|off
    if not settings then return end
    settings.shareStats = on
    share()
    print("|cff40ff40[TCG]|r Guild stats sharing " .. (on and "on." or "off."))
end

-- ---------------------------------------------------------------- the Stats tab

local WIDTH, NAME, SIDE = 744, 130, 200 -- the page is 744 wide (the window is 760)
local CROWN = "|TInterface\\GroupFrame\\UI-Group-LeaderIcon:12|t"
local views = { stats = stats, deaths = deaths, race = race, bosses = bosses }
local ui -- set when the main window builds the tab
local view, boss, sortKey = "stats", bosses[1], "quests"
local ascending = false
local columns, columnWidth, best = stats, 0, {} -- what the last redraw shows

local function format(key, value)
    if not value then return "-" end
    if view == "race" then return date("%Y-%m-%d", value) end
    if key == "peakGold" then return ("%.4f"):format(value / 10000) end
    return ("%.0f"):format(value)
end

local function createCells(parent, row)
    row.cells = {}
    for i = 1, #deaths do row.cells[i] = addon.Skin.Label(parent, "GameFontHighlightSmall", addon.Skin.colors.text) end
end

local function placeCells(row, text)
    for i, cell in ipairs(row.cells) do
        local column = columns[i]
        cell:SetShown(column ~= nil)
        if column then
            cell:ClearAllPoints()
            cell:SetPoint("LEFT", NAME + (i - 1) * columnWidth, 0)
            cell:SetWidth(columnWidth)
            cell:SetText(text(column[1]))
        end
    end
end

local function fillPlayer(row, entry)
    local colors = addon.Skin.colors
    row.text:SetText(entry.name)
    addon.Skin.TextColor(row.text, entry.own and colors.gold or colors.text)
    row.value:SetText("")
    placeCells(row, function(key)
        local value = entry.record[key]
        return (value and value == best[key] and CROWN or "") .. format(key, value)
    end)
end

function redraw()
    if not (ui and ui.page:IsVisible()) then return end
    columns = view == "bosses" and { boss } or views[view]
    local left = view == "bosses" and SIDE + 8 or 0
    columnWidth = (WIDTH - left - NAME - 12) / #columns -- 12: the list's scrollbar

    -- ponytail: players who left the guild stay listed; filter by the guild roster if that matters
    local own = addon.ownChatName()
    local entries = { { name = own, own = true, record = view == "race" and settings.race or snapshot() } }
    for name, record in pairs(records or {}) do
        if name ~= own then entries[#entries + 1] = { name = name, record = record } end
    end
    table.sort(entries, function(a, b)
        local av, bv = a.record[sortKey], b.record[sortKey]
        if av == bv then return a.name < b.name end
        if not av or not bv then return bv == nil end
        if ascending then return av < bv end
        return av > bv
    end)

    -- the leader of a column: the most, or in the level race the first
    local total = {}
    best = {}
    for _, column in ipairs(columns) do
        local key = column[1]
        for _, entry in ipairs(entries) do
            local value = entry.record[key]
            if value then
                total[key] = (total[key] or 0) + value
                if view == "race" then
                    best[key] = math.min(best[key] or value, value)
                elseif value > 0 then
                    best[key] = math.max(best[key] or value, value)
                end
            end
        end
    end

    for i, header in ipairs(ui.headers) do
        local column = columns[i]
        header:SetShown(column ~= nil)
        if column then
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", left + NAME + (i - 1) * columnWidth, -28)
            header:SetWidth(columnWidth - 2)
            header.label:SetText(column[2])
        end
    end
    ui.side:SetShown(view == "bosses")
    ui.side:Draw()
    ui.list:SetPoint("TOPLEFT", left, -52)
    ui.list:SetEntries(entries)
    ui.total:SetShown(view ~= "race")
    ui.total:SetPoint("BOTTOMLEFT", left, 18)
    ui.total:SetWidth(WIDTH - left)
    placeCells(ui.total, function(key)
        return key == "peakGold" and "" or format(key, total[key]) -- a sum of peaks means nothing
    end)
    ui.note:SetText(view == "race"
        and "Counts only levels gained since the addon was installed. /tc share on or off controls sharing."
        or "The crown marks the leader. /tc share on or off controls sharing.")
end

function addon.BuildStats(page)
    local skin = addon.Skin
    ui = { page = page, headers = {} }

    local _, Select = skin.Tabs(page, { { "stats", "Stats", 70 }, { "deaths", "Deaths", 70 },
        { "race", "Level race", 90 }, { "bosses", "Boss kills", 90 } }, function(key)
        view, ascending = key, key == "race"
        sortKey = (key == "bosses" and boss or views[key][1])[1]
        ui.list.offset = 0
        redraw()
    end, 0, 0)
    Select(view, true)

    for i = 1, #deaths do
        ui.headers[i] = skin.Button(page, "-", 60, function()
            local key = columns[i][1]
            if sortKey == key then ascending = not ascending else sortKey, ascending = key, view == "race" end
            redraw()
        end)
    end

    ui.list = skin.List(page, 20, fillPlayer, function(row)
        row.text:ClearAllPoints()
        row.text:SetPoint("LEFT", 6, 0)
        row.text:SetWidth(NAME - 8)
        createCells(row, row)
    end)
    ui.list:SetPoint("TOPLEFT", 0, -52); ui.list:SetPoint("BOTTOMRIGHT", 0, 40)

    -- 22 bosses do not fit side by side: pick one and see its ranking
    ui.side = skin.List(page, 18, function(row, entry)
        row.text:SetText(entry[2])
        row.value:SetText("")
        row.background:SetShown(entry == boss)
    end, function(row)
        row:SetScript("OnClick", function(self)
            boss, sortKey, ascending = self.entry, self.entry[1], false
            ui.list.offset = 0
            redraw()
        end)
    end)
    ui.side:SetPoint("TOPLEFT", 0, -28); ui.side:SetPoint("BOTTOMLEFT", 0, 18); ui.side:SetWidth(SIDE)
    ui.side.entries = bosses

    ui.total = CreateFrame("Frame", nil, page)
    ui.total:SetHeight(20)
    skin.Surface(ui.total, "BACKGROUND", skin.colors.group)
    local label = skin.Label(ui.total, "GameFontHighlightSmall", skin.colors.gold)
    label:SetPoint("LEFT", 6, 0); label:SetText("Guild total")
    createCells(ui.total, ui.total)

    ui.note = skin.Label(page, "GameFontHighlightSmall", skin.colors.muted)
    ui.note:SetPoint("BOTTOMLEFT", 0, 2)

    page:SetScript("OnShow", redraw)
    page.headers, page.list, page.side, page.total, page.note = ui.headers, ui.list, ui.side, ui.total, ui.note
end

-- ---------------------------------------------------------------- events

local function updateGuild()
    local name = GetGuildInfo("player")
    if secret(name) then return end
    local new = name and GetRealmName() .. "#" .. name or nil
    if new == guild then return end
    guild, records = new, nil
    if guild then
        records = db.stats[guild] or {}
        db.stats[guild] = records
    end
    redraw()
end

local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_LOGOUT", "PLAYER_GUILD_UPDATE", "GUILD_ROSTER_UPDATE",
    "CHAT_MSG_ADDON", "PLAYER_LEVEL_UP" }) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        GuildFriendsDB = GuildFriendsDB or {}
        db = GuildFriendsDB
        db.characterStats, db.stats = db.characterStats or {}, db.stats or {}
        -- the same key as up to v1.2.0, so an old "share off" and the old level race still count
        local name, realm = UnitFullName("player")
        local key = name .. "-" .. (realm and realm ~= "" and realm or GetNormalizedRealmName())
        settings = db.characterStats[key] or {}
        db.characterStats[key] = settings
        if settings.shareStats == nil then settings.shareStats = true end
        settings.race = settings.race or {}
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        updateGuild()
        C_Timer.NewTicker(60, share)
    elseif not settings then
        return
    elseif event == "CHAT_MSG_ADDON" then
        receive(...)
    elseif event == "PLAYER_LOGOUT" then
        share()
    elseif event == "PLAYER_LEVEL_UP" then
        local level = ...
        if secret(level) or type(level) ~= "number" or level % 10 ~= 0 or level < 10 or level > 60 then return end
        local key = "reached" .. level
        if settings.race[key] then return end
        settings.race[key] = GetServerTime()
        if settings.shareStats then send(encode("R", settings.race)) end
        redraw()
    else
        updateGuild()
    end
end)

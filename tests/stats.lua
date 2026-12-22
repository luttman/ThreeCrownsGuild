-- Run from the addon directory: lua5.1 tests/stats.lua
-- The Stats tab: what we share, what we accept from others, and what the tab shows.
local NOW = 1800000000
local SECRET = {}
local FIELDS = { S = 19, K = 22, R = 6 }

local function newClient(saved, statistic)
    local env = setmetatable({}, { __index = _G })
    local fake = dofile("tests/fake.lua").new({ globals = env })
    local client = { env = env, fake = fake, sent = {}, printed = {}, addon = { db = { positions = {} } } }
    env.GetBuildInfo = function() return "", "", "", 16001 end
    env.CreateFrame = fake.CreateFrame
    env.ChatFontNormal = { GetFont = function() return "font.ttf" end }
    env.UISpecialFrames = {}
    env.date = os.date
    env.issecretvalue = function(value) return value == SECRET end
    env.GetServerTime = function() return NOW end
    env.GetRealmName = function() return "Realm" end
    env.GetNormalizedRealmName = env.GetRealmName
    env.GetGuildInfo = function() return "Test Guild" end
    env.UnitFullName = function() return "Anna", "Realm" end
    env.GetStatistic = statistic or function(id)
        if id == 107 then return "1,234" end
        if id == 60 then return "--" end
        if id == 98 then return SECRET end
        if id == 1098 then return "3" end
        return "5"
    end
    env.GetAchievementCriteriaInfo = function() return "Most gold", 86, false, 987654 end
    env.print = function(text) client.printed[#client.printed + 1] = text end
    env.GuildFriendsDB = saved
    env.C_Timer = { NewTicker = function(_, callback) client.tick = callback end }
    env.C_ChatInfo = {
        RegisterAddonMessagePrefix = function(prefix) assert(prefix == "TCGSTATS1") end,
        InChatMessagingLockdown = function() return client.locked end,
        SendAddonMessage = function(prefix, message, distribution)
            assert(prefix == "TCGSTATS1" and distribution == "GUILD")
            assert(#message <= 255, "message too long: " .. #message)
            if client.broken then error("send failed") end
            client.sent[#client.sent + 1] = message
        end,
    }
    client.addon.chatName = function(name) return (name:gsub("%-.*", "")) end
    client.addon.ownChatName = function() return "Anna Andersson" end
    for _, file in ipairs({ "Skin.lua", "Stats.lua" }) do
        local chunk = assert(loadfile(file))
        setfenv(chunk, env)
        chunk("ThreeCrownsGuild", client.addon)
    end
    for _, frame in ipairs(fake.frames) do
        if frame.scripts.OnEvent then client.frame = frame end
    end
    function client.fire(event, ...) client.frame.scripts.OnEvent(client.frame, event, ...) end
    function client.receive(message, sender, distribution, prefix)
        client.fire("CHAT_MSG_ADDON", prefix or "TCGSTATS1", message, distribution or "GUILD", sender or "Bob Berg-Realm")
    end
    client.fire("PLAYER_LOGIN")
    return client
end

local function packet(kind, value, count)
    return kind .. (";" .. value):rep(count or FIELDS[kind])
end

local function count(message) return select(2, message:gsub(";", "")) end

-- ---------------------------------------------------------------- sharing

local db = {}
local client = newClient(db)
local records = db.stats["Realm#Test Guild"]
local settings = db.characterStats["Anna-Realm"]
assert(settings.shareStats == true, "sharing is not on by default")
client.tick()
assert(#client.sent == 2 and count(client.sent[1]) == 19 and count(client.sent[2]) == 22, "wrong packets")
assert(client.sent[1]:find("^S;%-;1234;5;"), "statistics not read: " .. client.sent[1])
assert(client.sent[1]:find(";987654;0;", 1, true), "peak gold or '--' is wrong: " .. client.sent[1])
assert(client.sent[2]:find("^K;5;") and client.sent[2]:sub(-2) == ";3", "boss packet is wrong: " .. client.sent[2])

-- level race: only the milestones, only the first time, sent at once
client.sent = {}
client.fire("PLAYER_LEVEL_UP", 11)
client.fire("PLAYER_LEVEL_UP", SECRET)
client.fire("PLAYER_LEVEL_UP", 70)
assert(#client.sent == 0 and not next(settings.race), "recorded a level that is not a milestone")
client.fire("PLAYER_LEVEL_UP", 20)
assert(settings.race.reached20 == NOW and client.sent[1] == "R;-;" .. NOW .. ";-;-;-;-", "level 20 not shared")
client.fire("PLAYER_LEVEL_UP", 20)
assert(#client.sent == 1, "a milestone was recorded twice")

-- the largest numbers still fit in one message, and a number too large is left out
local huge = newClient({}, function() return 9999999 end)
huge.env.GetAchievementCriteriaInfo = function() return "", 0, false, 99999999999 end
for level = 10, 60, 10 do huge.fire("PLAYER_LEVEL_UP", level) end
huge.sent = {}
huge.tick()
assert(#huge.sent == 3 and #huge.sent[1] <= 255 and #huge.sent[2] == 177 and #huge.sent[3] == 67)
local absurd = newClient({}, function() return 999999999999 end)
absurd.tick()
assert(#absurd.sent == 2 and not absurd.sent[1]:find("999999999999") and #absurd.sent[2] == 45)

-- a chat lock or a failing send must not break anything
client.sent, client.locked = {}, true
client.tick()
assert(#client.sent == 0, "sent during a chat lock")
client.locked, client.broken = false, true
client.tick()
client.broken = false

-- /tc share off and on, remembered across logins
client.addon.ShareStats(false)
assert(settings.shareStats == false and client.sent[1] == "D" and client.printed[1]:find("sharing off", 1, true))
client.sent = {}
client.fire("PLAYER_LEVEL_UP", 30)
client.tick()
client.fire("PLAYER_LOGOUT")
assert(#client.sent == 2 and client.sent[1] == "D" and client.sent[2] == "D", "shared after opting out")
local again = newClient(db)
again.tick()
assert(#again.sent == 1 and again.sent[1] == "D", "the opt-out was forgotten")
client.sent = {}
client.addon.ShareStats(true)
assert(#client.sent == 3, "turning sharing on did not share")

-- ---------------------------------------------------------------- receiving

local S = packet("S", 7)
for _, message in ipairs({
    packet("A", 1, 20), packet("B", 1, 20), packet("C", 1, 19), packet("L", 1, 12), "M;MAGE;1411;1;1", "H",
    packet("S", 7, 18), packet("S", 7, 20), S .. ";", packet("S", "x"), packet("S", "-1"), packet("S", "1.5"),
    packet("S", ""), packet("S", "100000000000"), "S", "S7" .. S:sub(2), "Sx" .. S:sub(2),
    packet("K", 10000000), packet("R", 0), packet("R", NOW + 61), "D;1", S .. ("0"):rep(255),
}) do
    client.receive(message)
    assert(not records["Bob Berg"], "accepted: " .. message)
end
client.receive(SECRET)
client.receive(S, SECRET)
client.receive(S, "Bob|cff-Realm")
client.receive(S, "Bob Berg-Realm", "WHISPER")
client.receive(S, "Bob Berg-Realm", "GUILD", "GF1")
client.receive(S, "Anna Andersson-Realm")
assert(not next(records), "accepted a message it must ignore")

client.receive(S)
client.receive(packet("K", 2))
client.receive(packet("R", NOW - 100))
local bob = records["Bob Berg"]
assert(bob.kills == 7 and bob.deaths == 7 and bob.boss1098 == 2 and bob.reached60 == NOW - 100, "packets not merged")
client.receive(packet("S", "-"))
assert(bob.kills == nil and bob.boss1098 == 2, "a new packet must replace its own fields only")
client.receive("D")
assert(not records["Bob Berg"], "an opt-out did not remove the player")

-- ---------------------------------------------------------------- the tab

client.receive(packet("S", 2000))
client.receive(packet("K", 9))
client.receive(packet("R", NOW - 500))
client.receive(packet("S", 1), "Cid Ek-Realm")

local page = client.env.CreateFrame("Frame")
page.shown = false
client.addon.BuildStats(page)
page.shown = true
page.scripts.OnShow(page)
local rows = page.list.rows
local function cell(row, i) return rows[row].cells[i].text end
local function crowned(row, i) return cell(row, i):find("UI-Group-LeaderIcon", 1, true) end
local function names()
    local list = {}
    for i, entry in ipairs(page.list.entries) do list[i] = entry.name end
    return table.concat(list, ",")
end
local function tab(text)
    for _, frame in ipairs(client.fake.frames) do
        if frame.parent == page and frame.label and frame.label.text == text then return frame.scripts.OnClick(frame) end
    end
    error("no tab " .. text)
end

assert(page.headers[1].label.text == "Quests" and page.headers[9].label.text == "Peak gold" and not page.headers[10].shown)
-- column 2 is mob kills: Bob 2000, we 1234, Cid 1
page.headers[2].scripts.OnClick(page.headers[2])
assert(names() == "Bob Berg,Anna Andersson,Cid Ek", "not sorted by mob kills: " .. names())
assert(crowned(1, 2) and not crowned(2, 2), "the crown is not on the leader")
assert(page.total.cells[2].text == "3235" and page.total.cells[9].text == "", "wrong totals")
page.headers[2].scripts.OnClick(page.headers[2])
assert(names() == "Cid Ek,Anna Andersson,Bob Berg", "a second click did not reverse the sort")

tab("Deaths")
assert(page.headers[1].label.text == "Total" and page.headers[10].shown, "deaths view has the wrong columns")
assert(page.total.cells[1].text == "2001" and crowned(1, 1), "deaths total or crown is wrong")

tab("Level race")
assert(page.headers[6].label.text == "Level 60" and not page.headers[7].shown and not page.total.shown)
assert(page.note.text:find("since the addon was installed", 1, true), "the race does not say when it counts from")
assert(page.list.entries[1].name == "Bob Berg" and crowned(1, 6), "the first to 60 has no crown")
page.headers[2].scripts.OnClick(page.headers[2]) -- level 20: Bob was first
page.headers[2].scripts.OnClick(page.headers[2])
assert(names():find("^Bob Berg,Anna Andersson") or names():find("^Anna Andersson,Bob Berg"))
for i, entry in ipairs(page.list.entries) do
    if entry.name == "Bob Berg" then assert(crowned(i, 2), "the earliest level 20 has no crown") end
    if entry.name == "Anna Andersson" then assert(not crowned(i, 2), "a later level 20 has a crown") end
end

tab("Boss kills")
assert(page.side.shown and #page.side.entries == 22 and page.headers[1].label.text == "Bazzalan")
assert(not page.headers[2].shown)
page.side.rows[22].scripts.OnClick(page.side.rows[22])
assert(page.headers[1].label.text == "Onyxia", "picking a boss did not show it")
assert(names() == "Bob Berg,Anna Andersson,Cid Ek", "the ranking is wrong: " .. names())
assert(crowned(1, 1) and page.total.cells[1].text == "12", "boss crown or total is wrong")
tab("Stats")
assert(not page.side.shown)

-- an open tab follows what arrives
client.receive(packet("S", 5000), "Dee Falk-Realm")
assert(#page.list.entries == 4, "the open tab did not update")

-- ---------------------------------------------------------------- other clients

local env = { select = select, GetBuildInfo = function() return "", "", "", 20506 end }
local chunk = assert(loadfile("Stats.lua"))
setfenv(chunk, env)
chunk("ThreeCrownsGuild", {}) -- touches nothing else on TBC
io.write("Stats checks passed.\n")

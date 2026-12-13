-- Run from the addon directory: lua5.1 tests/recipes.lua
-- Two fake clients in one guild share recipe lists through fake addon messages.
local clock, timers, clients = 0, {}, {}
local BOB = "Bob Hawks"
local outsider = "Eve"

local function newClient(name, saved)
    local env = setmetatable({}, { __index = _G })
    local client = { name = name, env = env, sent = {}, printed = {} }
    local frame = { events = {} }
    function frame:RegisterEvent(event) self.events[event] = true end
    function frame:SetScript(_, handler) self.handler = handler end
    client.frame = frame
    client.recipes, client.linked = {}, false
    env.GetBuildInfo = function() return "", "", "", 16001 end
    env.CreateFrame = function() return frame end
    env.GetTime = function() return clock end
    env.time = function() return 1000 + clock end
    env.UnitName = function() return name end
    env.Ambiguate = function(full) return (full:gsub("%-.*", "")) end
    env.IsInGuild = function() return true end
    env.InCombatLockdown = function() return false end
    env.GetNumGuildMembers = function() return 2 end
    env.GetGuildRosterInfo = function(i) return ({ "Anna-Realm", "Bob-Realm" })[i] end
    env.print = function(text) client.printed[#client.printed + 1] = text end
    env.GuildFriendsDB = saved
    env.C_Timer = { After = function(delay, fn) timers[#timers + 1] = { at = clock + delay, fn = fn } end }
    env.C_ChatInfo = {
        RegisterAddonMessagePrefix = function() end,
        SendAddonMessage = function(prefix, text, dist, target)
            assert(#text <= 255, "message too long: " .. #text)
            client.sent[#client.sent + 1] = { text = text, dist = dist, target = target }
            for _, other in ipairs(clients) do
                if other ~= client and (dist == "GUILD" or (target and target:gsub("%-.*", "") == other.name)) then
                    other.frame.handler(other.frame, "CHAT_MSG_ADDON", prefix, text, dist, name .. "-Realm")
                end
            end
        end,
    }
    env.C_TradeSkillUI = {
        IsTradeSkillLinked = function() return client.linked end,
        GetTradeSkillListLink = function() return client.link end,
        GetBaseProfessionInfo = function() return { professionID = 171, professionName = "Alchemy" } end,
        GetAllRecipeIDs = function()
            local ids = {}
            for id in pairs(client.recipes) do ids[#ids + 1] = id end
            ids[#ids + 1] = 99999 -- not learned
            return ids
        end,
        GetRecipeInfo = function(id) return { learned = id ~= 99999 } end,
    }
    env.wipe = function(t) for k in pairs(t) do t[k] = nil end end
    -- like the main file on Forever: players are named "First Surname", whatever the sender looks like
    local addon = {
        chatName = function(sender) return (sender:gsub("%-.*", "")) .. " Hawks" end,
        ownChatName = function() return name .. " Hawks" end,
    }
    local chunk = assert(loadfile("Recipes.lua"))
    setfenv(chunk, env)
    chunk("ThreeCrownsGuild", addon)
    client.addon = addon
    clients[#clients + 1] = client
    frame.handler(frame, "PLAYER_LOGIN")
    return client
end

local function run(seconds) -- fire timers in order until the clock reaches now + seconds
    local stop = clock + seconds
    while true do
        table.sort(timers, function(a, b) return a.at < b.at end)
        local timer = timers[1]
        if not timer or timer.at > stop then break end
        table.remove(timers, 1)
        clock = math.max(clock, timer.at)
        timer.fn()
    end
    clock = stop
end

local function leave(client)
    for i, c in ipairs(clients) do if c == client then table.remove(clients, i) end end
end

-- the codec survives a long list, and every piece fits in one message
local codec = newClient("Probe", {}).addon.recipeCodec
leave(clients[1])
local big = {}
for i = 1, 900 do big[i] = 2000 + i * 7 end
local data = codec.encode(big)
local parts = codec.pieces(data)
assert(#parts > 1, "a long list was not split")
for _, piece in ipairs(parts) do assert(#piece <= 200, "piece too long") end
local back = codec.decode(table.concat(parts, ","))
assert(#back == #big and back[1] == big[1] and back[900] == big[900], "round trip changed the list")
assert(codec.decode("1,!") == nil, "a broken list was accepted")

-- Anna is online. Bob logs in and opens Alchemy with 400 recipes.
local annaDB, bobDB = {}, {}
local anna = newClient("Anna", annaDB)
run(20)
local bob = newClient("Bob", bobDB)
local LINK = "|cffffd000|Htrade:Player-1-00AB:2259:171|h[Alchemy]|h|r"
bob.link = LINK
for i = 1, 400 do bob.recipes[3000 + i * 3] = true end
bob.frame.handler(bob.frame, "TRADE_SKILL_SHOW")
run(60)
local own = bobDB.recipes[BOB] and bobDB.recipes[BOB][171]
assert(own and #codec.decode(own.data) == 400, "Bob's own list was not saved")
local copy = annaDB.recipes[BOB] and annaDB.recipes[BOB][171]
assert(copy and copy.data == own.data and copy.hash == own.hash, "Anna did not get Bob's list")
assert(own.link == LINK and copy.link == LINK, "the profession link was not shared")
assert(anna.addon.ProfessionLink(BOB, 3003) == LINK and anna.addon.ProfessionLink(BOB, 1) == nil,
    "the profession link was not found for a recipe")

-- Anna logs in again: her copy is current, so she asks for nothing
leave(anna)
anna = newClient("Anna", annaDB)
bob.sent = {}
local before = #anna.sent
run(60)
for i = before + 1, #anna.sent do assert(not anna.sent[i].text:find("^Q;"), "asked for a list she already had") end
assert(#bob.sent >= 1 and bob.sent[1].text:find("^D;171:"), "Bob did not answer Anna's hello")

-- Bob learns a recipe: one digest after a short wait, and Anna updates her copy
bob.recipes[9001] = true
bob.frame.handler(bob.frame, "TRADE_SKILL_LIST_UPDATE")
bob.frame.handler(bob.frame, "TRADE_SKILL_LIST_UPDATE")
run(60)
assert(#codec.decode(annaDB.recipes[BOB][171].data) == 401, "Anna kept an old list")

-- someone else's linked list is never saved as ours
bob.linked = true
bob.recipes[9002] = true
bob.frame.handler(bob.frame, "TRADE_SKILL_SHOW")
run(60)
assert(#codec.decode(bobDB.recipes[BOB][171].data) == 401, "a linked list was saved as Bob's own")

-- a whisper from outside the guild is ignored, also a list piece nobody asked for
anna.frame.handler(anna.frame, "CHAT_MSG_ADDON", "TCGR1", "D;171:abc", "WHISPER", outsider .. "-Realm")
anna.frame.handler(anna.frame, "CHAT_MSG_ADDON", "TCGR1", "L;171;abc;1;1;1,2", "WHISPER", "Bob-Realm")
run(60)
assert(not annaDB.recipes[outsider .. " Hawks"] and annaDB.recipes[BOB][171].hash ~= "abc", "accepted a list nobody asked for")

-- craft search: recipe IDs are spells, their names are the crafts
local spells = { [3003] = "Elixir of the Mongoose", [3006] = "Elixir of Greater Agility", [3009] = "Mongoose Steak" }
anna.env.GetSpellInfo = function(id) return spells[id] end
local found, count = anna.addon.FindCrafters("elixir of the mongoose")
assert(count == 1 and found[3003][BOB], "an exact name was not found")
local crafters = 0
for _ in pairs(found[3003]) do crafters = crafters + 1 end
assert(crafters == 1, "one crafter was listed under two names")
assert(anna.addon.RecipeName(3003) == "Elixir of the Mongoose" and anna.addon.RecipeName("Old Name") == "Old Name",
    "recipe names are wrong")
found, count = anna.addon.FindCrafters("mongoose")
assert(count == 2 and found[3009][BOB], "a partial name was not found")
found, count = anna.addon.FindCrafters("arcanite")
assert(count == 0 and next(found) == nil, "found a craft nobody has")

-- a profession missing from a digest is dropped
anna.frame.handler(anna.frame, "CHAT_MSG_ADDON", "TCGR1", "D;-", "GUILD", "Bob-Realm")
assert(not annaDB.recipes[BOB], "a dropped profession stayed")

-- a list without a link keeps the v1.4.0 hash, and a broken link is never saved
assert(codec.hash(own.data) ~= own.hash, "the link is not part of the hash")
local plain = newClient("Plain", {})
plain.link = "not a link"
plain.recipes[3003] = true
plain.frame.handler(plain.frame, "TRADE_SKILL_SHOW")
run(5)
local plainList = plain.env.GuildFriendsDB.recipes["Plain Hawks"][171]
assert(plainList.link == nil and plainList.hash == codec.hash(plainList.data), "a list without a link changed its hash")
leave(plain)

-- v1.4.0 kept lists under first names: they are dropped once, our own list is kept
local oldDB = { recipes = { Carl = { [171] = own }, Bob = { [171] = own } } }
newClient("Bob", oldDB)
assert(oldDB.recipes[BOB] and oldDB.recipes[BOB][171] == own and not oldDB.recipes.Carl and not oldDB.recipes.Bob,
    "old lists under first names were not cleaned up")
leave(clients[#clients])

-- /tc recipes
anna.addon.RecipeStatus()
bob.addon.RecipeStatus()
assert(bob.printed[#bob.printed - 1]:find("Alchemy 401", 1, true), "status did not show Bob's list")
print("Recipe sharing checks passed.")

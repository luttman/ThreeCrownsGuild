-- ThreeCrownsGuild: recipe lists, shared inside your own guild (step 1 of the craft search).
--
-- Only a crafter's own client can read their recipes, and only while their profession window is
-- open. So when it opens, we note the learned recipe IDs and share them with guildmates who run
-- the addon, as hidden guild addon messages (they need no key press, unlike channel messages).
-- Every client keeps a copy, so a later craft search can answer for offline guildmates.
--
-- Messages (prefix "TCGR1", fields separated by ";"):
--   H;skill:hash,...  or H;-     my lists, sent at login: everyone replies with their own D
--   D;skill:hash,...  or D;-     my lists, sent when one changes, or as a reply to H (whisper)
--   Q;skill                      "send me that list" (whisper)
--   L;skill;hash;part;parts;data one piece of a list
--   K;skill;hash;link            the profession link ("[Tailoring]"), sent before the pieces
-- `skill` is the profession's skill line ID (171 = Alchemy). `data` is the sorted recipe IDs as
-- base-36 differences ("2pk,1,3"). We only ask for a list whose hash differs from our copy, and
-- only accept pieces of a list we asked for. A profession missing from a digest is dropped.
local interfaceVersion = select(4, GetBuildInfo())
if interfaceVersion < 16000 or interfaceVersion >= 17000 then return end -- WoW Forever only
local _, addon = ...
addon = addon or {}

local PREFIX = "TCGR1"
local PIECE = 200      -- characters of recipe data per message (a message holds at most 255)
local MAX_IDS = 3000   -- sanity limits for what others send us
local MAX_PARTS = 40
local MAX_SKILLS = 8
local SEND_GAP = 0.3   -- seconds between our messages
local CHANGE_DELAY = 10 -- learning several recipes in a row sends one digest
local HELLO_DELAY = 15 -- after login, let the guild roster load first

-- English names for /tc recipes; skill line IDs are the same in every client language.
local SKILL_NAMES = {
    [171] = "Alchemy", [164] = "Blacksmithing", [333] = "Enchanting", [202] = "Engineering",
    [182] = "Herbalism", [165] = "Leatherworking", [197] = "Tailoring", [185] = "Cooking",
    [129] = "First Aid", [186] = "Mining", [393] = "Skinning", [356] = "Fishing", [40] = "Poisons",
}

local lists -- GuildFriendsDB.recipes: [name][skill] = { hash, data, ts, name }, own lists included
local index -- [recipeID] = { [name] = true }, built from lists when needed; nil after they change

-- ---------------------------------------------------------------- encoding

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local function base36(n)
    local out = ""
    repeat
        local d = n % 36
        out = DIGITS:sub(d + 1, d + 1) .. out
        n = (n - d) / 36
    until n == 0
    return out
end

local function encode(ids) -- sorted IDs -> "first,diff,diff"
    local out, prev = {}, 0
    for i, id in ipairs(ids) do out[i], prev = base36(id - prev), id end
    return table.concat(out, ",")
end

local function decode(data) -- nil if anything is off
    local ids, prev = {}, 0
    for token in data:gmatch("[^,]+") do
        local n = tonumber(token, 36)
        if not n or (n == 0 and prev > 0) or #ids >= MAX_IDS then return nil end
        prev = prev + n
        ids[#ids + 1] = prev
    end
    return ids[1] and ids or nil
end

local function pieces(data) -- split between numbers, each piece at most PIECE characters
    local out, current = {}, {}
    local size = 0
    for token in data:gmatch("[^,]+") do
        if size > 0 and size + 1 + #token > PIECE then
            out[#out + 1], current, size = table.concat(current, ","), {}, 0
        end
        current[#current + 1] = token
        size = size + #token + (size > 0 and 1 or 0)
    end
    if current[1] then out[#out + 1] = table.concat(current, ",") end
    return out
end

local function hash(text)
    local h = 5381
    for i = 1, #text do h = (h * 33 + text:byte(i)) % 2147483647 end
    return base36(h)
end

-- A list's hash covers its profession link too, so a new link is fetched like a new recipe.
-- Without a link it is the hash v1.4.0 used.
local function listHash(data, link) return hash(link and (data .. "\n" .. link) or data) end

local function validLink(link) -- one chat link, short enough for a message
    return type(link) == "string" and #link <= 200 and link:find("^|c.-|H[^|]+|h%[[^%]]+%]|h|r$") ~= nil
end

-- ---------------------------------------------------------------- names and guild

-- The same names as the rest of the addon: on Forever "First Surname". Lists are kept under these.
local function me() return addon.ownChatName and addon.ownChatName() or (UnitName("player")) end
local function short(name) return addon.chatName and addon.chatName(name) or (Ambiguate(name, "none")) end

local function inGuild(name) -- whispers are only trusted from guildmates
    if not (IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo) then return false end
    for i = 1, GetNumGuildMembers() do
        local member = GetGuildRosterInfo(i)
        if member and short(member) == name then return true end
    end
    return false
end

-- ---------------------------------------------------------------- sending

local queue, sending = {}, false
local function pump()
    local message = table.remove(queue, 1)
    if not message then sending = false; return end
    -- ponytail: a throttled or locked-down send is dropped; the next digest repairs it
    pcall(C_ChatInfo.SendAddonMessage, PREFIX, message[1], message[2], message[3])
    C_Timer.After(SEND_GAP, pump)
end
local function send(text, dist, target)
    queue[#queue + 1] = { text, dist, target }
    if not sending then sending = true; pump() end
end

local function digest(kind)
    local parts = {}
    for skill, list in pairs(lists[me()] or {}) do parts[#parts + 1] = skill .. ":" .. list.hash end
    table.sort(parts)
    return kind .. ";" .. (parts[1] and table.concat(parts, ",") or "-")
end

local changePending = false
local function changed()
    if changePending then return end
    changePending = true
    C_Timer.After(CHANGE_DELAY, function()
        changePending = false
        if IsInGuild() then send(digest("D"), "GUILD") end
    end)
end

-- ---------------------------------------------------------------- reading our own recipes

local function scan()
    local T = C_TradeSkillUI
    if InCombatLockdown() or not (T and T.GetAllRecipeIDs and T.GetRecipeInfo and T.GetBaseProfessionInfo) then return end
    -- someone else's linked list, the guild's list or an NPC's are not ours
    for _, check in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember", "IsNPCCrafting", "IsDataSourceChanging" }) do
        if T[check] and T[check]() then return end
    end
    local base = T.GetBaseProfessionInfo()
    local skill = base and tonumber(base.professionID)
    if not skill or skill <= 0 then return end
    local ids, seen = {}, {}
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
        local info = T.GetRecipeInfo(id)
        id = tonumber(id)
        if id and id > 0 and info and info.learned and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        end
    end
    if not ids[1] or #ids > MAX_IDS then return end
    table.sort(ids)
    local data = encode(ids)
    local own = lists[me()] or {}
    lists[me()] = own
    -- the link opens this profession for guildmates ("[Tailoring]"); only our own window can make one
    local okLink, link = pcall(T.GetTradeSkillListLink or function() end)
    link = okLink and validLink(link) and link or nil
    local h = listHash(data, link)
    if own[skill] and own[skill].hash == h then return end
    -- ponytail: a profession you unlearn stays listed; add a GetProfessions check if that matters
    own[skill] = { hash = h, data = data, link = link, ts = time(), name = base.professionName }
    index = nil
    changed()
end

local scanPending = false
local function scanSoon()
    if scanPending then return end
    scanPending = true
    C_Timer.After(1, function()
        scanPending = false
        pcall(scan) -- a client that answers differently must never break the rest
    end)
end

-- ---------------------------------------------------------------- receiving

local asked = {}       -- ["Name:skill"] = { hash, parts = {} } for the lists we asked for
local serving = {}     -- [skill] = { [name] = true }: requests collected for one answer
local served = {}      -- ["Name:skill"] = GetTime() we last answered them
local lastReply = {}   -- [name] = GetTime() we last answered their H

local function onDigest(sender, kind, text, dist, reply)
    local have = lists[sender] or {}
    local listed, count = {}, 0
    if text ~= "-" then
        for skill, h in text:gmatch("(%d+):(%w+)") do
            skill, count = tonumber(skill), count + 1
            if count > MAX_SKILLS then break end
            listed[skill] = true
            if not (have[skill] and have[skill].hash == h) then
                asked[sender .. ":" .. skill] = { hash = h, parts = {} }
                send("Q;" .. skill, "WHISPER", reply)
            end
        end
    end
    for skill in pairs(have) do if not listed[skill] then have[skill] = nil end end
    if next(have) == nil then lists[sender] = nil end
    index = nil
    if kind == "H" and dist == "GUILD" and GetTime() - (lastReply[sender] or -math.huge) >= 60 then
        lastReply[sender] = GetTime()
        send(digest("D"), "WHISPER", reply)
    end
end

local function onRequest(sender, skill, reply)
    local list = lists[me()] and lists[me()][skill]
    local key = sender .. ":" .. skill
    if not list or GetTime() - (served[key] or -math.huge) < 30 then return end
    served[key] = GetTime()
    if serving[skill] then serving[skill][reply] = true; return end
    serving[skill] = { [reply] = true }
    C_Timer.After(2, function() -- several askers at once get one answer in guild chat
        local askers, target, n = serving[skill], nil, 0
        serving[skill] = nil
        for name in pairs(askers) do target, n = name, n + 1 end
        local own = lists[me()] and lists[me()][skill]
        if not own then return end
        local parts = pieces(own.data)
        if own.link then
            local text = ("K;%d;%s;%s"):format(skill, own.hash, own.link)
            if n > 1 then send(text, "GUILD") else send(text, "WHISPER", target) end
        end
        for i, piece in ipairs(parts) do
            local text = ("L;%d;%s;%d;%d;%s"):format(skill, own.hash, i, #parts, piece)
            if n > 1 then send(text, "GUILD") else send(text, "WHISPER", target) end
        end
    end)
end

local function onPiece(sender, skill, h, part, parts, piece)
    local key = sender .. ":" .. skill
    local want = asked[key]
    if not (want and want.hash == h and part and parts and parts <= MAX_PARTS and part >= 1 and part <= parts) then return end
    want.parts[part] = piece
    for i = 1, parts do if not want.parts[i] then return end end
    asked[key] = nil
    local data = table.concat(want.parts, ",", 1, parts)
    if listHash(data, want.link) ~= h or not decode(data) then return end
    lists[sender] = lists[sender] or {}
    lists[sender][skill] = { hash = h, data = data, link = want.link, ts = time() }
    index = nil
end

local function onLink(sender, skill, h, link)
    local want = asked[sender .. ":" .. skill]
    if want and want.hash == h and validLink(link) then want.link = link end
end

local function onMessage(text, dist, reply) -- reply: the sender as the game gave it, to whisper back
    local sender = short(reply)
    if sender == me() or (dist ~= "GUILD" and not (dist == "WHISPER" and inGuild(sender))) then return end
    local kind, rest = text:match("^(%a);(.*)$")
    if kind == "H" or kind == "D" then
        onDigest(sender, kind, rest, dist, reply)
    elseif kind == "Q" and dist == "WHISPER" then
        local skill = tonumber(rest)
        if skill then onRequest(sender, skill, reply) end
    elseif kind == "L" then
        local skill, h, part, parts, piece = rest:match("^(%d+);(%w+);(%d+);(%d+);([%w,]+)$")
        if skill then onPiece(sender, tonumber(skill), h, tonumber(part), tonumber(parts), piece) end
    elseif kind == "K" then
        local skill, h, link = rest:match("^(%d+);(%w+);(.+)$")
        if skill then onLink(sender, tonumber(skill), h, link) end
    end
end

-- ---------------------------------------------------------------- events and /tc recipes

local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "CHAT_MSG_ADDON", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE",
    "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
    frame:RegisterEvent(event)
end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        GuildFriendsDB = GuildFriendsDB or {}
        GuildFriendsDB.recipes = GuildFriendsDB.recipes or {}
        lists = GuildFriendsDB.recipes
        if GuildFriendsDB.recipeNames ~= 2 then -- v1.4.0 kept lists under first names: start over, keep our own
            local own = lists[UnitName("player")] or lists[me()]
            wipe(lists)
            lists[me()] = own
            GuildFriendsDB.recipeNames = 2
        end
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        C_Timer.After(HELLO_DELAY, function()
            if IsInGuild() then send(digest("H"), "GUILD") end
        end)
    elseif not lists then
        return
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, text, dist, sender = ...
        if prefix ~= PREFIX or type(text) ~= "string" or type(sender) ~= "string" then return end
        if issecretvalue and (issecretvalue(text) or issecretvalue(sender)) then return end
        onMessage(text, dist, sender)
    else
        scanSoon()
    end
end)

function addon.RecipeStatus()
    local green = "|cff40ff40[TCG]|r "
    local own, names, count = {}, {}, 0
    for skill, list in pairs(lists and lists[me()] or {}) do
        own[#own + 1] = ("%s %d"):format(list.name or SKILL_NAMES[skill] or skill, #(decode(list.data) or {}))
    end
    for name, skills in pairs(lists or {}) do
        if name ~= me() then
            names[#names + 1] = name
            for _ in pairs(skills) do count = count + 1 end
        end
    end
    table.sort(own); table.sort(names)
    print(green .. "your recipes: " .. (own[1] and table.concat(own, ", ") or "none yet. Open a profession window."))
    print(green .. ("guildmates' lists: %d from %d players%s"):format(count, #names,
        names[1] and (": " .. table.concat(names, ", ")) or ""))
end

-- ---------------------------------------------------------------- craft search (step 2)

-- A recipe ID is a spell; its name is the craft's name ("Elixir of the Mongoose").
-- ponytail: names only, so a search for "Iron Bar" misses "Smelt Iron"; match output items if that matters
local spellNames = {}
local function recipeName(id)
    if spellNames[id] == nil then
        local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
        if not name and GetSpellInfo then name = GetSpellInfo(id) end
        spellNames[id] = type(name) == "string" and name or false
    end
    return spellNames[id] or nil
end

-- A result is keyed by recipe ID. v1.4.0 answered with the recipe's name, so a key can be a name too.
function addon.RecipeName(key) return type(key) == "number" and recipeName(key) or tostring(key) end
function addon.RecipeLink(key) -- a chat link to the recipe, or nil
    if type(key) ~= "number" then return nil end
    local link = C_Spell and C_Spell.GetSpellLink and C_Spell.GetSpellLink(key)
    if not link and GetSpellLink then link = GetSpellLink(key) end
    return type(link) == "string" and link or nil
end

addon.ValidProfessionLink = validLink

-- The profession link of the crafter's list that holds this recipe, or nil.
-- Links for the other guild's crafters come with their answers (see ThreeCrownsGuild.lua).
function addon.ProfessionLink(crafter, recipeID)
    for _, list in pairs(lists and lists[crafter] or {}) do
        if list.link and type(recipeID) == "number" then
            for _, id in ipairs(decode(list.data) or {}) do
                if id == recipeID then return list.link end
            end
        end
    end
end

-- Every list we hold (our own and our guildmates') that has a matching recipe.
-- query is lowercase. Exact names win over partial ones. Returns { [recipeID] = { [crafter] = true } }, count.
function addon.FindCrafters(query)
    local exact, partial = {}, {}
    if not lists or query == "" then return {}, 0 end
    for crafter, skills in pairs(lists) do
        for _, list in pairs(skills) do
            for _, id in ipairs(decode(list.data) or {}) do
                local name = recipeName(id)
                local lower = name and name:lower()
                local into = lower == query and exact or (lower and lower:find(query, 1, true) and partial)
                if into then
                    into[id] = into[id] or {}
                    into[id][crafter] = true
                end
            end
        end
    end
    local found = next(exact) and exact or partial
    local count = 0
    for _ in pairs(found) do count = count + 1 end
    return found, count
end

-- The answer window: who can craft what, live while answers arrive. Hover a recipe for its
-- materials (the game's spell tooltip), click it to open the link, shift-click to put it in chat.
local MAX_SHOWN = 5
local window

local function showRecipeTooltip(row)
    local link = addon.RecipeLink(row.key)
    if not link then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    pcall(GameTooltip.SetHyperlink, GameTooltip, link:match("|H(.-)|h"))
    GameTooltip:Show()
end

local function clickRecipe(row)
    local link = addon.RecipeLink(row.key)
    if not link then return end
    if IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
    else
        pcall(SetItemRef, link:match("|H(.-)|h"), link, "LeftButton")
    end
end

local function createWindow()
    local skin = addon.Skin
    window = skin.Window("ThreeCrownsGuildCraftFrame", 360, 300, "Who can craft it?", "HIGH")
    window.query = skin.Label(window, "GameFontHighlight", skin.colors.muted)
    window.query:SetPoint("TOPLEFT", 12, -44 - window.top)
    window.rows = {}
    for i = 1, MAX_SHOWN do
        local row = CreateFrame("Button", nil, window)
        row:SetFrameLevel(window.drag:GetFrameLevel() + 1) -- above the drag area, or it takes the click
        row:SetSize(336, 16)
        local above = i == 1 and window.query or window.rows[i - 1].names
        row:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -10 or -8)
        row.label = skin.Label(row, "GameFontHighlight", skin.colors.gold)
        row.label:SetPoint("LEFT"); row.label:SetJustifyH("LEFT")
        row.names = skin.Label(window, "GameFontHighlight", skin.colors.text)
        row.names:SetPoint("TOPLEFT", row, "BOTTOMLEFT", 0, -2); row.names:SetWidth(336)
        row.names:SetJustifyH("LEFT"); row.names:SetWordWrap(true)
        row:SetScript("OnEnter", showRecipeTooltip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        row:SetScript("OnClick", clickRecipe)
        window.rows[i] = row
    end
    -- a crafter's name is their profession link: click it to see everything they can make
    window.links = {} -- the inner part of a link -> the whole link, for shift-click into chat
    window:SetHyperlinksEnabled(true)
    window:SetScript("OnHyperlinkClick", function(_, inner, text, button)
        if IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
            ChatEdit_InsertLink(window.links[inner] or text)
        else
            pcall(SetItemRef, inner, text, button)
        end
    end)
    window.footer = skin.Label(window, "GameFontHighlight", skin.colors.muted)
    window.footer:SetPoint("BOTTOMLEFT", 12, 10); window.footer:SetWidth(336); window.footer:SetJustifyH("LEFT")
end

function addon.ShowCrafters(query, found, isOnline, links) -- links: { [name] = link } from answers
    if not window then createWindow() end
    window.query:SetText("Search: " .. query)
    local keys = {}
    for key in pairs(found) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return addon.RecipeName(a) < addon.RecipeName(b) end)
    for i, row in ipairs(window.rows) do
        local key = keys[i]
        row.key = key
        row:SetShown(key ~= nil); row.names:SetShown(key ~= nil)
        if key then
            local names, sorted = {}, {}
            for name in pairs(found[key]) do sorted[#sorted + 1] = name end
            table.sort(sorted)
            for _, name in ipairs(sorted) do
                local text = isOnline(name) and ("|cff40ff40" .. name .. "|r") or name
                local link = addon.ProfessionLink(name, key) or (links and links[name])
                local inner = link and link:match("|H(.-)|h")
                if inner then
                    window.links[inner] = link
                    text = "|H" .. inner .. "|h" .. text .. "|h"
                end
                names[#names + 1] = text
            end
            row.label:SetText("[" .. addon.RecipeName(key) .. "]")
            row.names:SetText(table.concat(names, ", "))
        end
    end
    local more = #keys > MAX_SHOWN and ("%d more, search for a longer name. "):format(#keys - MAX_SHOWN) or ""
    window.footer:SetText(keys[1] and (more .. "|cff40ff40Green|r = online. Hover a recipe for its materials, click a name for their profession.")
        or "Waiting for answers...")
    window:Show()
end

-- ---------------------------------------------------------------- recipe browser (the Recipes tab)

-- Gathering professions are not listed, even when a list holds one (Mining has smelting recipes).
local GATHERING = { [182] = true, [186] = true, [356] = true, [393] = true }

-- Every recipe of a profession: the ones in RecipeData.lua plus any a list holds that it lacks.
-- Known ones first. Crafters come from the lists we hold, so from our own guild only.
local function browse(skill)
    local crafters = {}
    for _, category in ipairs(addon.recipeData and addon.recipeData[skill] or {}) do
        for i = 2, #category do crafters[category[i]] = {} end
    end
    for name, skills in pairs(lists or {}) do
        for _, id in ipairs(skills[skill] and decode(skills[skill].data) or {}) do
            crafters[id] = crafters[id] or {}
            table.insert(crafters[id], name)
        end
    end
    local entries = {}
    for id, names in pairs(crafters) do
        local name = recipeName(id) -- no name: this client has no such spell
        if name then
            table.sort(names)
            entries[#entries + 1] = { key = id, name = name, crafters = names }
        end
    end
    table.sort(entries, function(a, b)
        if (#a.crafters > 0) ~= (#b.crafters > 0) then return #a.crafters > 0 end
        return a.name < b.name
    end)
    return entries
end

-- RecipeData's "*" list has no category: the slot comes from the item, as AtlasLoot does it.
local SLOTS = {
    INVTYPE_HEAD = "Armor - Head", INVTYPE_SHOULDER = "Armor - Shoulder", INVTYPE_CHEST = "Armor - Chest",
    INVTYPE_ROBE = "Armor - Chest", INVTYPE_FEET = "Armor - Feet", INVTYPE_HAND = "Armor - Hand",
    INVTYPE_LEGS = "Armor - Legs", INVTYPE_WAIST = "Armor - Waist", INVTYPE_WRIST = "Armor - Wrist",
    INVTYPE_CLOAK = "Armor - Cloak", INVTYPE_BODY = "Armor - Body", INVTYPE_TRINKET = "Armor - Trinket",
    INVTYPE_SHIELD = "Shields",
}
local WEAPONS = { -- item subclass of a weapon
    [0] = "Weapons - Axes", [1] = "Weapons - Axes", [3] = "Weapons - Guns", [4] = "Weapons - Maces",
    [5] = "Weapons - Maces", [6] = "Weapons - Polearms", [7] = "Weapons - Swords", [8] = "Weapons - Swords",
    [13] = "Weapons - Fist Weapons", [15] = "Weapons - Daggers", [19] = "Wands",
}
local ITEM_CLASSES = { [1] = "Bag", [6] = "Projectile - Bullet", [11] = "Bag" }
-- An enchant makes no item, so its name says the slot.
-- ponytail: English names only; other client languages land in Misc
local ENCHANTS = {
    { "enchant bracer", "Wrist - Enhancements" }, { "enchant boots", "Feet - Enhancements" },
    { "enchant gloves", "Hand - Enhancements" }, { "enchant cloak", "Cloak - Enhancements" },
    { "enchant chest", "Chest - Enhancements" }, { "enchant shield", "Shield - Enhancements" },
    { "enchant 2h weapon", "2H Weapon - Enhancements" }, { "enchant weapon", "Weapon - Enhancements" },
    { " oil", "Oil" },
}
local DEFAULT_SLOT = { [129] = "First Aid", [185] = "Food" }

local function slotOf(skill, id)
    if skill == 333 then
        local name = recipeName(id):lower()
        for _, enchant in ipairs(ENCHANTS) do
            if name:find(enchant[1], 1, true) then return enchant[2] end
        end
    end
    local item = addon.recipeItems and addon.recipeItems[id]
    local info = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    if item and info then
        local _, _, _, equip, _, class, sub = info(item)
        local slot = class == 2 and WEAPONS[sub] or SLOTS[equip] or ITEM_CLASSES[class]
        if slot then return slot end
    end
    return DEFAULT_SLOT[skill] or "Misc"
end

-- The list on the right: All, AtlasLoot's categories, and Other for known recipes none of them has.
local function categoriesOf(skill, entries)
    local out, listed, named, loose, other = { { name = "All" } }, {}, {}, {}, {}
    local function put(name, id)
        if not named[name] then
            named[name] = {}
            out[#out + 1] = { name = name, ids = named[name] }
        end
        named[name][id], listed[id] = true, true
    end
    for _, category in ipairs(addon.recipeData and addon.recipeData[skill] or {}) do
        for i = 2, #category do
            if category[1] == "*" then loose[#loose + 1] = category[i] else put(category[1], category[i]) end
        end
    end
    for _, id in ipairs(loose) do
        if recipeName(id) then put(slotOf(skill, id), id) end
    end
    for _, entry in ipairs(entries) do
        if not listed[entry.key] then other[entry.key] = true end
    end
    if next(other) and next(listed) then out[#out + 1] = { name = "Other", ids = other } end
    return out
end

local function professions() -- { skill, name } for every profession with recipes to show
    local skills = {}
    for skill in pairs(addon.recipeData or {}) do skills[skill] = true end
    for _, held in pairs(lists or {}) do
        for skill in pairs(held) do skills[skill] = true end
    end
    local out = {}
    for skill in pairs(skills) do
        if not GATHERING[skill] then out[#out + 1] = { skill, SKILL_NAMES[skill] or tostring(skill) } end
    end
    table.sort(out, function(a, b) return a[2] < b[2] end)
    return out
end

local function isOnline(name) return addon.IsOnline and addon.IsOnline(name) end

local function itemOf(entry) return addon.recipeItems and addon.recipeItems[entry.key] end

-- The row shows the item the recipe makes; an enchant makes none, so it shows the spell.
local function fillRecipe(row, entry)
    local item, icon, color = itemOf(entry), nil, nil
    if item and C_Item then
        icon = C_Item.GetItemIconByID and C_Item.GetItemIconByID(item)
        local quality = C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(item)
        color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
        -- not cached yet: ask, so the color is there the next time the row is drawn
        if not quality and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(item) end
    end
    icon = icon or (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(entry.key))
    local count, online = #entry.crafters, false
    for _, name in ipairs(entry.crafters) do online = online or isOnline(name) end
    local name = entry.name
    if count == 0 then name = "|cff808080" .. name .. "|r" elseif color then name = color.hex .. name .. "|r" end
    row.key = entry.key
    row.text:SetText((icon and ("|T%s:16|t "):format(icon) or "") .. name)
    local value = count == 1 and entry.crafters[1] or (count > 1 and count .. " crafters" or "")
    row.value:SetText(online and ("|cff40ff40" .. value .. "|r") or value)
end

local function showBrowserTooltip(row)
    local entry = row.entry
    local item = itemOf(entry)
    local link = not item and addon.RecipeLink(entry.key)
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    if item then
        pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. item)
    elseif link then
        pcall(GameTooltip.SetHyperlink, GameTooltip, link:match("|H(.-)|h"))
    else
        GameTooltip:AddLine(entry.name)
    end
    GameTooltip:AddLine(" ")
    if not entry.crafters[1] then GameTooltip:AddLine("Nobody in your guild knows this yet.", 0.6, 0.6, 0.6) end
    for _, name in ipairs(entry.crafters) do
        if isOnline(name) then GameTooltip:AddLine(name .. " (online)", 0.25, 1, 0.25) else GameTooltip:AddLine(name, 1, 1, 1) end
    end
    GameTooltip:AddLine("Click for materials. Right-click to search all guilds.", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function clickBrowserRow(row, button)
    if button == "RightButton" then
        if addon.CraftSearch then addon.CraftSearch(row.entry.name) end
    else
        clickRecipe(row)
    end
end

function addon.BuildRecipes(page)
    local skin = addon.Skin
    local skill, entries, categories, picked = 171, {}, {}, 1
    local list, side, search, dropdown, menu, count

    local function filter()
        local query, shown, known = search:GetText():lower(), {}, 0
        -- a search looks through the whole profession, whatever category is picked
        local ids = query == "" and categories[picked] and categories[picked].ids
        for _, entry in ipairs(entries) do
            if (not ids or ids[entry.key]) and (query == "" or entry.name:lower():find(query, 1, true)) then
                shown[#shown + 1] = entry
                if entry.crafters[1] then known = known + 1 end
            end
        end
        count:SetText(("Your guild knows %d of %d"):format(known, #shown))
        list.offset = 0
        list:SetEntries(shown)
        side:Draw()
    end
    local function select(id)
        if id ~= skill then picked, side.offset = 1, 0 end
        skill, entries = id, browse(id)
        categories = categoriesOf(id, entries)
        if not categories[picked] then picked = 1 end
        dropdown.label:SetText((SKILL_NAMES[id] or tostring(id)) .. "  v")
        menu:Hide()
        side:SetEntries(categories)
        filter()
    end

    dropdown = skin.Button(page, "", 150, function()
        menu:SetShown(not menu:IsShown())
    end)
    dropdown:SetPoint("TOPLEFT", 0, 0)
    search = addon.EditBox(page, 200)
    search:SetPoint("LEFT", dropdown, "RIGHT", 8, 0)
    local hint = skin.Label(search, "GameFontHighlight", skin.colors.muted)
    hint:SetPoint("LEFT", 6, 0); hint:SetText("Search recipes...")
    search:SetScript("OnTextChanged", function(s) hint:SetShown(s:GetText() == ""); filter() end)
    count = skin.Label(page, "GameFontHighlight", skin.colors.muted)
    count:SetPoint("LEFT", search, "RIGHT", 12, 0)

    side = skin.List(page, 20, function(row, category)
        row.text:SetText(category.name)
        row.value:SetText("")
        row.background:SetShown(category == categories[search:GetText() == "" and picked or 1])
    end, function(row)
        row:SetScript("OnClick", function(self)
            for i, category in ipairs(categories) do
                if category == self.entry then picked = i end
            end
            search:SetText(""); search:ClearFocus()
            filter()
        end)
    end)
    side:SetPoint("TOPRIGHT", 0, 0); side:SetPoint("BOTTOMRIGHT", 0, 0); side:SetWidth(210)

    list = skin.List(page, 22, fillRecipe, function(row)
        row.recipeRow = true -- its tooltip lists the crafters itself, see addCraftersToTooltip
        row.UpdateTooltip = showBrowserTooltip -- the game calls this; keeps our lines when item data arrives
        row:SetScript("OnEnter", showBrowserTooltip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        row:SetScript("OnClick", clickBrowserRow)
    end)
    list:SetPoint("TOPLEFT", 0, -30); list:SetPoint("BOTTOMRIGHT", -218, 0)

    -- the dropdown's own menu: the game's dropdown templates can taint Blizzard's menus
    menu = CreateFrame("Frame", nil, page)
    menu:SetFrameLevel(list:GetFrameLevel() + 20) -- above the list's rows
    menu:SetPoint("TOPLEFT", dropdown, "BOTTOMLEFT", 0, -2)
    menu:EnableMouse(true)
    menu:Hide()
    skin.Surface(menu, "BACKGROUND", skin.colors.background)
    local items = {}
    menu:SetScript("OnShow", function()
        local all = professions()
        for i, profession in ipairs(all) do
            local id, name = profession[1], profession[2]
            local item = items[i] or skin.Button(menu, "", 150, function() select(items[i].skill) end)
            items[i] = item
            item.skill = id
            item.label:SetText(name)
            item:SetPoint("TOPLEFT", 0, -(i - 1) * 22)
            item:Show()
        end
        for i = #all + 1, #items do items[i]:Hide() end
        menu:SetSize(150, #all * 22)
    end)

    page:SetScript("OnShow", function() select(skill) end) -- fresh lists every time the tab opens
    page.list, page.side, page.search, page.dropdown, page.menu, page.items = list, side, search, dropdown, menu, items
end

-- ---------------------------------------------------------------- guild crafters in item tooltips

local MAX_CRAFTERS = 10
local recipesByItem -- [itemID] = { recipeID, ... }, from RecipeData.lua

local function craftersOfItem(itemID)
    if not recipesByItem then
        recipesByItem = {}
        for recipe, item in pairs(addon.recipeItems or {}) do
            recipesByItem[item] = recipesByItem[item] or {}
            table.insert(recipesByItem[item], recipe)
        end
    end
    if not recipesByItem[itemID] then return nil end
    if not index then
        index = {}
        for name, skills in pairs(lists or {}) do
            for _, list in pairs(skills) do
                for _, id in ipairs(decode(list.data) or {}) do
                    index[id] = index[id] or {}
                    index[id][name] = true
                end
            end
        end
    end
    local seen, names = {}, {}
    for _, recipe in ipairs(recipesByItem[itemID]) do
        for name in pairs(index[recipe] or {}) do
            if not seen[name] then seen[name] = true; names[#names + 1] = name end
        end
    end
    table.sort(names, function(a, b) -- online first
        local onA, onB = isOnline(a) and true or false, isOnline(b) and true or false
        if onA ~= onB then return onA end
        return a < b
    end)
    return names[1] and names or nil
end

local function addCraftersToTooltip(tooltip, itemID)
    if not lists or not itemID or (issecretvalue and issecretvalue(itemID)) then return end
    local owner = tooltip.GetOwner and tooltip:GetOwner()
    if owner and owner.recipeRow then return end
    local names = craftersOfItem(itemID)
    if not names then return end
    local shown = {}
    for i = 1, math.min(#names, MAX_CRAFTERS) do
        shown[i] = isOnline(names[i]) and ("|cff40ff40" .. names[i] .. "|r") or names[i]
    end
    local more = #names > MAX_CRAFTERS and (" +%d more"):format(#names - MAX_CRAFTERS) or ""
    tooltip:AddLine("Guild crafters: " .. table.concat(shown, ", ") .. more, 1, 0.82, 0, true)
    tooltip:Show() -- resize to the new line
end

-- Bags, bank, auction house, chat links: every item tooltip the game builds.
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip == GameTooltip or tooltip == ItemRefTooltip then addCraftersToTooltip(tooltip, data and data.id) end
    end)
else
    for _, tooltip in pairs({ GameTooltip, ItemRefTooltip }) do
        if tooltip.HookScript then
            tooltip:HookScript("OnTooltipSetItem", function(self)
                local _, link = self:GetItem()
                if type(link) == "string" then addCraftersToTooltip(self, tonumber(link:match("item:(%d+)"))) end
            end)
        end
    end
end

addon.recipeCodec = { encode = encode, decode = decode, pieces = pieces, hash = hash } -- for the tests

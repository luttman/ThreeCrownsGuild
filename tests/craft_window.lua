-- Run from the addon directory: lua5.1 tests/craft_window.lua
-- The "Who can craft it?" window, built with the real Skin.lua on fake frames.
local env = setmetatable({}, { __index = _G })
local fake = dofile("tests/fake.lua").new({ globals = env })
env.CreateFrame = fake.CreateFrame
env.ChatFontNormal = { GetFont = function() return "font.ttf" end }
env.UISpecialFrames, env.STANDARD_TEXT_FONT = {}, "font"
env.GetBuildInfo = function() return "", "", "", 16001 end
env.UIParent = fake.CreateFrame(nil, "UIParent")
env.InCombatLockdown = function() return false end
env.GameTooltip = fake.CreateFrame(nil, "GameTooltip")
env.C_Spell = {
    GetSpellName = function(id) return id == 3003 and "Elixir of the Mongoose" or nil end,
    GetSpellLink = function(id) return "|cff71d5ff|Hspell:" .. id .. "|h[Elixir of the Mongoose]|h|r" end,
}
local inserted, ref, shift
env.IsModifiedClick = function() return shift end
env.ChatEdit_InsertLink = function(link) inserted = link end
env.SetItemRef = function(link) ref = link end

local addon = { db = { positions = {} } }
for _, file in ipairs({ "Skin.lua", "Recipes.lua" }) do
    local chunk = assert(loadfile(file))
    setfenv(chunk, env)
    chunk("ThreeCrownsGuild", addon)
end

-- Bob's list (with his profession link) is one we hold, so his name links to his profession
local LINK = "|cffffd000|Htrade:Player-1-00AB:2259:171|h[Alchemy]|h|r"
env.GuildFriendsDB = {}
env.UnitName = function() return "Anna" end
env.C_Timer = { After = function() end }
env.C_ChatInfo = { RegisterAddonMessagePrefix = function() end }
env.IsInGuild = function() return false end
env.wipe = function(t) for k in pairs(t) do t[k] = nil end end
local events
for _, frame in ipairs(fake.frames) do if frame.scripts.OnEvent then events = frame end end
events.scripts.OnEvent(events, "PLAYER_LOGIN")
env.GuildFriendsDB.recipes["Bob Hawks"] = { [171] = { hash = "x", data = addon.recipeCodec.encode({ 3003 }), link = LINK } }

-- Dana is in the other guild: her link came with an answer
local DANA = "|cffffd000|Htrade:Player-1-00DA:2259:171|h[Alchemy]|h|r"
addon.ShowCrafters("mongoose", { [3003] = { ["Bob Hawks"] = true, ["Carl Hawks"] = true, ["Dana Hawks"] = true },
    ["Old Name"] = { Finn = true } }, function(name) return name == "Bob Hawks" end, { ["Dana Hawks"] = DANA })
local window = assert(env.ThreeCrownsGuildCraftFrame, "the window was not built")
fake.checkLevels(window, "craft window")

local row
for _, r in ipairs(window.rows) do if r.key == 3003 then row = r end end
assert(row and row.label.text == "[Elixir of the Mongoose]", "the recipe row is wrong")
local names = row.names.text
assert(names:find("|Htrade:Player-1-00AB:2259:171|h|cff40ff40Bob Hawks|r|h", 1, true), "Bob's name is not his profession link")
assert(names:find("Carl Hawks", 1, true) and not names:find("|hCarl", 1, true), "Carl got a link he never shared")
assert(names:find("|Htrade:Player-1-00DA:2259:171|hDana Hawks|h", 1, true), "Dana's link from an answer is missing")

-- the recipe: hover shows its tooltip, click opens its link, shift-click puts it in chat
row.scripts.OnEnter(row)
row.scripts.OnClick(row)
assert(ref == "spell:3003", "clicking the recipe did not open its link")
shift = true
row.scripts.OnClick(row)
assert(inserted and inserted:find("Hspell:3003", 1, true), "shift-click did not put the recipe in chat")

-- a crafter's name: click opens their profession, shift-click puts the whole link in chat
shift = false
window.scripts.OnHyperlinkClick(window, "trade:Player-1-00AB:2259:171", "Bob Hawks", "LeftButton")
assert(ref == "trade:Player-1-00AB:2259:171", "clicking a name did not open the profession")
shift = true
window.scripts.OnHyperlinkClick(window, "trade:Player-1-00AB:2259:171", "Bob Hawks", "LeftButton")
assert(inserted == LINK, "shift-click on a name did not put the profession link in chat")
print("Craft window checks passed.")

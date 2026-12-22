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

-- the Recipes tab: a whole profession, known recipes first, crafters on hover, right-click asks all guilds
shift = false
env.C_Spell.GetSpellName = function(id) return ({ [3003] = "Elixir of the Mongoose", [2330] = "Minor Healing Potion" })[id] end
local lines, searched = {}, nil
env.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
-- 9999999: a spell this client does not have. 3003 is in no category, so it shows under Other.
addon.recipeData = { [171] = { { "Potions", 2330, 9999999 } }, [186] = { { "Smelting", 2330 } } }
addon.recipeItems = { [3003] = 13452 }
addon.CraftSearch = function(name) searched = name end
addon.IsOnline = function() return false end
addon.EditBox = function(parent) return fake.CreateFrame("EditBox", nil, parent) end
local page = fake.CreateFrame("Frame")
addon.BuildRecipes(page)
page.scripts.OnShow(page)
local entries = page.list.entries
assert(#entries == 2 and entries[1].key == 3003 and entries[2].key == 2330, "known recipes must come first")
assert(entries[1].crafters[1] == "Bob Hawks" and not entries[2].crafters[1], "the crafters are wrong")
local first = page.list.rows[1]
first.scripts.OnEnter(first)
assert(table.concat(lines, "\n"):find("Bob Hawks", 1, true), "hover does not say who can craft it")
first.scripts.OnClick(first, "RightButton")
assert(searched == "Elixir of the Mongoose", "right-click did not search all guilds")
page.search.text = "healing"
page.search.scripts.OnTextChanged(page.search)
assert(#page.list.entries == 1 and page.list.entries[1].key == 2330, "the search box does not filter")
page.search.text = ""
page.menu.scripts.OnShow(page.menu)
assert(page.items[1].label.text == "Alchemy", "the dropdown does not list the profession")
page.items[1].scripts.OnClick(page.items[1])
assert(#page.list.entries == 2, "picking a profession does not show it")
assert(not page.items[2] or not page.items[2].shown, "a gathering profession is listed")

-- the categories on the right: All, AtlasLoot's, then Other
local names = {}
for i, category in ipairs(page.side.entries) do names[i] = category.name end
assert(table.concat(names, ",") == "All,Potions,Other", "the categories are wrong: " .. table.concat(names, ","))
page.side.rows[2].scripts.OnClick(page.side.rows[2])
assert(#page.list.entries == 1 and page.list.entries[1].key == 2330, "a category does not filter")
page.side.rows[3].scripts.OnClick(page.side.rows[3])
assert(#page.list.entries == 1 and page.list.entries[1].key == 3003, "Other is wrong")

-- the row's tooltip is the crafted item's; an enchant or unknown item falls back to the spell
page.side.rows[1].scripts.OnClick(page.side.rows[1])
local shownLink
env.GameTooltip.SetHyperlink = function(_, link) shownLink = link end
page.list.rows[1].scripts.OnEnter(page.list.rows[1])
assert(shownLink == "item:13452", "hover does not show the item: " .. tostring(shownLink))
page.list.rows[2].scripts.OnEnter(page.list.rows[2])
assert(shownLink == "spell:2330", "a recipe without an item does not show its spell")

-- recipes without a category go into their item's slot
env.C_Item = { GetItemInfoInstant = function() return 13452, "", "", "INVTYPE_FEET", 0, 4, 1 end }
addon.recipeData = { [171] = { { "*", 2330, 3003 } } }
page.items[1].scripts.OnClick(page.items[1])
local slots = {}
for i, category in ipairs(page.side.entries) do slots[i] = category.name end
assert(table.concat(slots, ",") == "All,Misc,Armor - Feet", "the slots are wrong: " .. table.concat(slots, ","))
env.C_Item = nil

-- an item tooltip names the guild crafters; an item nobody makes gets no line
local hook = assert(env.GameTooltip.hooks.OnTooltipSetItem, "item tooltips are not hooked")
local function itemTooltip(id)
    lines = {}
    env.GameTooltip.GetItem = function() return "x", "|Hitem:" .. id .. ":0|h[x]|h" end
    hook(env.GameTooltip)
    return table.concat(lines, "\n")
end
assert(itemTooltip(13452):find("Guild crafters: Bob Hawks", 1, true), "the item tooltip has no crafters")
assert(itemTooltip(999) == "", "an item nobody crafts got a line")

-- the generated data loads and holds recipes
local data = {}
assert(loadfile("RecipeData.lua"))("ThreeCrownsGuild", data)
assert(#data.recipeData[171] == 11 and #data.recipeData[197] > 20, "RecipeData.lua lost its categories")
assert(data.recipeData[171][1][1] == "Flasks" and #data.recipeData[171][1] == 10, "the Forever flasks are missing")
assert(data.recipeItems[1293559] == 274273, "Flask of Natural Accuracy has no item")
for _, categories in pairs(data.recipeData) do
    for _, category in ipairs(categories) do
        assert(not category[1]:match("%d+%-%d+") and category[1] ~= "New in Forever", "a numbered category is left: " .. category[1])
    end
end
assert(not data.recipeData[186] and not data.recipeData[182], "gathering professions are in the data")
assert(data.recipeItems[17635] == 13510, "Flask of the Titans has no item")
print("Craft window checks passed.")

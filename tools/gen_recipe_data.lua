-- Writes RecipeData.lua from an AtlasLoot Forever install (GPL v2, see LICENSE).
-- Run from the addon folder: luajit tools/gen_recipe_data.lua "<WoW>/_forever_/Interface/AddOns"
local addons = assert(arg[1], "give the AddOns folder")

-- AtlasLoot's profession number -> the game's skill line ID. Gathering professions are left out.
local SKILLS = { [1] = 129, [2] = 164, [3] = 165, [4] = 171, [6] = 185, [8] = 197, [9] = 202, [10] = 333, [13] = 40 }

local function read(path)
    local file = assert(io.open(addons .. "/" .. path, "rb"))
    local text = file:read("*a"):gsub("\r\n", "\n")
    file:close()
    return text
end

local classic = assert(read("AtlasLootClassic/Data/Profession.lua"):match("\nPROFESSION_DATA%.CLASSIC = {(.-)\n}"))
local skillOf, itemOf = {}, {}
for spell, item, profession in classic:gmatch("%[(%d+)%]%s*=%s*{%s*(%w+),%s*(%d+),") do
    spell = tonumber(spell)
    skillOf[spell] = SKILLS[tonumber(profession)]
    if skillOf[spell] then itemOf[spell] = tonumber(item) end -- "nil" for enchants
end

-- AtlasLoot Forever's own additions: newer recipes, where Alchemy and Engineering ones belong,
-- and recipes to hide because the game does not have them.
local ADVANCED = { Alchemy = 171, Blacksmithing = 164, Cooking = 185, Enchanting = 333, Engineering = 202,
    FirstAid = 129, Leatherworking = 165, Tailoring = 197 }
local ns, files = {}, {}
for name in pairs(ADVANCED) do files[#files + 1] = name end
table.sort(files)
for _, name in ipairs(files) do
    assert(loadstring(read("AtlasLootClassic/Advanced/SkillData_" .. name .. ".lua"), name))("AtlasLootClassic", ns)
end

local exclude = {}
local listed = assert(read("AtlasLootClassic/Advanced/Core.lua"):match("\nlocal EXCLUDE = {(.-)}"))
for spell in listed:gmatch("%[(%d+)%] = true") do exclude[tonumber(spell)] = true end
for _, extra in ipairs({ ns.ALCH_EXCLUDE, ns.ENCH_EXCLUDE, ns.ENG_EXCLUDE }) do
    for spell in pairs(extra) do exclude[spell] = true end
end
for spell in pairs(exclude) do skillOf[spell], itemOf[spell] = nil, nil end

local added = {} -- [skill] = { spellID, ... }
for _, name in ipairs(files) do
    local skill = ADVANCED[name]
    added[skill] = {}
    for _, recipe in ipairs(ns.STATIC[name] or {}) do
        if not exclude[recipe.spell] then
            skillOf[recipe.spell], itemOf[recipe.spell] = skill, recipe.item or itemOf[recipe.spell]
            table.insert(added[skill], recipe.spell)
        end
    end
end

-- Run AtlasLoot's crafting tables against a stub that returns every locale key as itself.
local keys = setmetatable({}, { __index = function(_, key) return key end })
local professions, order = {}, {}
local db = setmetatable({}, {
    __index = function() return function(_, name) return name end end, -- AddDifficulty and friends
    __newindex = function(_, key, value) professions[key] = value; order[#order + 1] = key end,
})
AtlasLoot = {
    ItemDB = { Add = function() return db end },
    Data = { Profession = { GetColorSkillRankNoSpell = function() return "" end } },
    Locales = keys, IngameLocales = keys,
}
RAID_CLASS_COLORS = setmetatable({}, { __index = function() return {} end })
local private = setmetatable({}, { __index = function() return {} end })
assert(loadstring(read("AtlasLootClassic_Crafting/data.lua"), "data.lua"))("AtlasLootClassic_Crafting", private)

local skills, total = {}, 0
for _, key in ipairs(order) do
    for _, category in ipairs(professions[key].items) do
        local bySkill, seen = {}, {}
        for _, rows in pairs(category) do -- one table of rows per difficulty
            if type(rows) == "table" then
                for _, row in pairs(rows) do
                    local spell = type(row) == "table" and row[2]
                    local skill = spell and skillOf[spell]
                    if skill and not seen[spell] then
                        seen[spell] = true
                        bySkill[skill] = bySkill[skill] or {}
                        table.insert(bySkill[skill], spell)
                    end
                end
            end
        end
        for skill, spells in pairs(bySkill) do
            table.sort(spells)
            skills[skill] = skills[skill] or {}
            table.insert(skills[skill], { name = category.name, spells = spells })
            total = total + #spells
        end
    end
end

-- AtlasLoot's category names for the groups in its Advanced files (see CategoryNames in its Core.lua)
local ALCH_ORDER = { "Flask", "Transmute", "Heal", "Combat", "Prot", "Util", "Stat", "Special", "MiscElix", "Oil", "Misc" }
local ALCH = { Flask = "Flasks", Transmute = "Transmutes", Heal = "Healing/Mana Potions", Combat = "Combat Potions",
    Prot = "Protection Potions", Util = "Util Potions", Stat = "Stat Elixirs", Special = "Special Elixirs",
    MiscElix = "Misc Elixirs", Oil = "Oils", Misc = "Misc" }
local ENG = { Armor = "Armor", Head = "Armor - Head", Trinket = "Armor - Trinket", Scope = "Weapon - Enhancements",
    Gun = "Weapons - Guns", Bullet = "Projectile - Bullet", Parts = "Parts", Fireworks = "Fireworks",
    Explosives = "Explosives", SAFT = "SAF-T", Pets = "Pets", Misc = "Misc" }

local function categorized(skill)
    local seen = {}
    for _, category in ipairs(skills[skill] or {}) do
        for _, spell in ipairs(category.spells) do seen[spell] = true end
    end
    return seen
end
local function categoryNamed(skill, name)
    for _, category in ipairs(skills[skill]) do
        if category.name == name then return category end
    end
    table.insert(skills[skill], { name = name, spells = {} })
    return skills[skill][#skills[skill]]
end

-- Alchemy: every recipe goes where ALCH_GROUP says, whichever category AtlasLoot's old list has it in.
local alchemy, byName = {}, {}
local function place(spell, fallback)
    local group = ns.ALCH_GROUP[spell]
    local name = group and ALCH[group[1]] or fallback
    byName[name] = byName[name] or {}
    byName[name][spell] = true
end
local old = categorized(171)
for _, category in ipairs(skills[171]) do
    for _, spell in ipairs(category.spells) do place(spell, category.name) end
end
for _, spell in ipairs(added[171]) do
    if not old[spell] then place(spell, "Misc") end
end
for _, key in ipairs(ALCH_ORDER) do
    local spells = {}
    for spell in pairs(byName[ALCH[key]] or {}) do spells[#spells + 1] = spell end
    table.sort(spells)
    if spells[1] then alchemy[#alchemy + 1] = { name = ALCH[key], spells = spells } end
end
skills[171] = alchemy

-- The other professions: only recipes the old lists lack need a category.
for _, name in ipairs(files) do
    local skill = ADVANCED[name]
    if skill ~= 171 then
        local seen = categorized(skill)
        for _, spell in ipairs(added[skill]) do
            if not seen[spell] then
                seen[spell] = true
                local group = skill == 202 and ns.ENG_GROUP[spell]
                table.insert(categoryNamed(skill, group and ENG[group[1]] or "New in Forever").spells, spell)
            end
        end
        for _, category in ipairs(skills[skill]) do table.sort(category.spells) end
    end
end
-- AtlasLoot's "Forever <profession> 1-75" and so on say nothing about the item: their recipes, and the
-- new ones without a category, go in one list named "*". The addon puts each in its slot's category.
for skill, categories in pairs(skills) do
    local kept, loose, seen = {}, {}, {}
    for _, category in ipairs(categories) do
        if category.name:match("^Forever .*%d+%-%d+") or category.name == "New in Forever" then
            for _, spell in ipairs(category.spells) do
                if not seen[spell] then seen[spell] = true; loose[#loose + 1] = spell end
            end
        else
            kept[#kept + 1] = category
        end
    end
    if loose[1] then
        table.sort(loose)
        kept[#kept + 1] = { name = "*", spells = loose }
    end
    skills[skill] = kept
end
total = 0
for _, categories in pairs(skills) do
    for _, category in ipairs(categories) do total = total + #category.spells end
end

local out = {
    "-- Recipes per profession (skill line ID) and category, for the Recipes tab and item tooltips.",
    "-- Generated by tools/gen_recipe_data.lua from AtlasLootClassic by sliccer, GPL v2 (see LICENSE).",
    "-- Do not edit by hand.",
    "local _, addon = ...",
    "addon.recipeData = { -- [skill] = { { category, spellID, ... }, ... }",
}
local function emit(list, indent)
    for i = 1, #list, 12 do
        out[#out + 1] = indent .. table.concat(list, ", ", i, math.min(i + 11, #list)) .. ","
    end
end
local ids = {}
for skill in pairs(skills) do ids[#ids + 1] = skill end
table.sort(ids)
for _, skill in ipairs(ids) do
    out[#out + 1] = ("    [%d] = {"):format(skill)
    for _, category in ipairs(skills[skill]) do
        out[#out + 1] = ("        { %q,"):format(category.name)
        emit(category.spells, "            ")
        out[#out + 1] = "        },"
    end
    out[#out + 1] = "    },"
end
out[#out + 1] = "}"
out[#out + 1] = "addon.recipeItems = { -- [spellID] = the item it makes"
local pairsList = {}
for spell, item in pairs(itemOf) do pairsList[#pairsList + 1] = { spell, item } end
table.sort(pairsList, function(a, b) return a[1] < b[1] end)
for i, pair in ipairs(pairsList) do pairsList[i] = ("[%d] = %d"):format(pair[1], pair[2]) end
emit(pairsList, "    ")
out[#out + 1] = "}"

local file = assert(io.open("RecipeData.lua", "wb"))
file:write(table.concat(out, "\n"), "\n")
file:close()
print(("%d recipes in categories, %d with an item"):format(total, #pairsList))

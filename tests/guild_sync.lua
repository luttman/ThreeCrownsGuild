-- Run from the addon directory: lua tests/guild_sync.lua
local file = assert(io.open("ThreeCrownsGuild.lua", "r"))
local source = file:read("*a")
file:close()
local chatCode = assert(source:match("(local function addChat.-)\n%-%- %-+ window"))
local events = assert(source:match('(local ev = CreateFrame%("Frame"%).-)\nSLASH_THREECROWNSGUILD1'))
local commands = assert(source:match("(SLASH_THREECROWNSGUILD1.-)$"))
local compile = loadstring or load
local packets, echoes, warnings = {}, {}, {}
local time, failSend = 0, false
local popups, timers, locked = {}, {}, false
local secretValue = {}
local frame = { registered = {} }
function frame:RegisterEvent(event) self.registered[event] = true end
function frame:SetScript(_, handler) self.handler = handler end
CreateFrame = function() return frame end
UnitGUID = function() return "own-guid" end
UnitName = function() return "Anna" end
UnitClass = function() return "Mage", "MAGE" end
GetTime = function() return time end
Ambiguate = function(name) return name:gsub("%-.*", "") end
strtrim = function(text) return text:match("^%s*(.-)%s*$") end
function strsplit(separator, text, limit)
    local parts = {}
    while #parts < limit - 1 do
        local at = text:find(separator, 1, true)
        if not at then break end
        parts[#parts + 1], text = text:sub(1, at - 1), text:sub(at + 1)
    end
    parts[#parts + 1] = text
    return unpack(parts)
end
tinsert, tremove = table.insert, table.remove
DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) echoes[#echoes + 1] = text end }
print = function(text) warnings[#warnings + 1] = text end
ThreeCrownsGuild_Refresh = function() end
RegisterPrefix = function() end
IsInGuild = function() return false end
C_Timer = { NewTicker = function() end, After = function(_, callback) timers[#timers + 1] = callback end }
SlashCmdList = {}
hooksecurefunc = function() end
StaticPopupDialogs = {}
StaticPopup_Show = function(key, count) popups[#popups + 1] = { key = key, count = count } end
wipe = function(t) for k in pairs(t) do t[k] = nil end end
GuildFriendsDB = { history = {}, nicks = {} }
local send = function(kind, body)
    if failSend or locked then return false end
    local packet = kind .. "#G1#" .. body
    assert(#packet <= 250, "Oversized addon packet")
    packets[#packets + 1] = packet
    return true
end
local init = [[
local send, secretValue, SYNC_LOCKED, isLocked = ...
local function chatLocked() return isLocked() end
local SYNC_LOCKED_TEXT = "always on"
local db = GuildFriendsDB
local peers, rx, trace = {}, {}, {}
local GREEN, HISTORY_MAX, JOIN_DELAY, PFX = "|cff40ff40", 200, 15, "GF1"
local function myTag() return "G1" end
local function render(rec) return rec.msg end
local function echo(text) DEFAULT_CHAT_FRAME:AddMessage(text) end
local function secret(value) return value == secretValue end
local function chatName(sender) return Ambiguate(sender, "none") end
local function ownChatName() return UnitName("player") end
]]
local build = assert(compile(init .. chatCode .. events .. commands
    .. "\nreturn onAddonMsg, syncGuildChat"))
local onAddonMsg, syncGuildChat = build(send, secretValue, false, function() return locked end) -- unlocked: the rollback path
frame.handler(nil, "PLAYER_LOGIN")
assert(GuildFriendsDB.sync == false)
local guildEvent = syncGuildChat
guildEvent("Private by default", "own-guid")
assert(#packets == 0, "Forwarded a guild message before sync was enabled")
SlashCmdList.THREECROWNSGUILD("sync on")
frame.handler(nil, "PLAYER_LOGIN")
assert(GuildFriendsDB.sync == true and warnings[#warnings]:find("Sync |cff40ff40on|r", 1, true),
    "Login did not preserve the saved opt-in")
guildEvent("Hej", "other-guid")
guildEvent(secretValue, "own-guid")
guildEvent("Hej", secretValue)
assert(#packets == 0, "Forwarded another player or a secret value")
guildEvent("Hej", "own-guid")
assert(#packets == 1 and #GuildFriendsDB.history == 0 and #echoes == 0)
local function gameChat(msg, sender, guid)
    frame.handler(nil, "CHAT_MSG_GUILD", msg, sender, nil, nil, nil, nil, nil, nil, nil, nil, nil, guid)
end
gameChat("Hej", "Anna-Realm", "own-guid")
gameChat("No addon", "Bob-Realm", "bob-guid")
gameChat(secretValue, "Bob-Realm", "bob-guid")
assert(#GuildFriendsDB.history == 2 and GuildFriendsDB.history[2].name == "Bob" and #echoes == 0,
    "Own guild chat was not taken from the game, or was echoed")
onAddonMsg(packets[1], "Anna-Realm")
onAddonMsg(packets[1], "Bob-Realm")
assert(#GuildFriendsDB.history == 2 and #echoes == 0, "Own guild message was shown twice")
onAddonMsg("G#G2#MAGE;3;Hej", "Carl-Realm")
assert(#echoes == 1 and GuildFriendsDB.history[3].name == "Carl")
assert(#packets == 1, "Received message was forwarded again")

SlashCmdList.THREECROWNSGUILD("sync off")
assert(GuildFriendsDB.sync == false and SLASH_THREECROWNSGUILDTOOLS1 == "/tc")
guildEvent("Privat", "own-guid")
assert(#packets == 1)
frame.handler(nil, "PLAYER_LOGIN")
assert(GuildFriendsDB.sync == false, "Login reset the saved opt-out")
assert(warnings[#warnings]:find("Sync |cffff6060off|r", 1, true), "Login did not show sync off in red")
SlashCmdList.THREECROWNSGUILD("sync on")
local long = string.rep("Å", 120) .. " |Hitem:123|h[Link]|h #;"
guildEvent(long, "own-guid")
local before = #GuildFriendsDB.history
for i = 2, #packets do onAddonMsg(packets[i]:gsub("#G1#", "#G2#", 1), "Carl-Realm") end
assert(#GuildFriendsDB.history == before + 1)
assert(GuildFriendsDB.history[#GuildFriendsDB.history].msg == long, "Message or link was truncated")
before = #GuildFriendsDB.history
onAddonMsg("G#G2#MAGE;5;He", "Carl-Realm")
time = 11
onAddonMsg("g#G2#llo", "Carl-Realm")
onAddonMsg("G#G2#MAGE;99999;bad", "Carl-Realm")
onAddonMsg("G#G2#MAGE;2;long", "Carl-Realm")
assert(#GuildFriendsDB.history == before, "Accepted expired or malformed fragments")
failSend = true
guildEvent("Failed", "own-guid")
assert(#GuildFriendsDB.history == before, "Failed send was added to history")
failSend = false
locked = true
before = #packets
guildEvent("In combat", "own-guid")
guildEvent("Still fighting", "own-guid")
assert(#packets == before and #timers == 1, "Locked messages were not held back")
timers[1]()
assert(#popups == 0 and #timers == 2, "Offered sending while chat was still locked")
locked = false
timers[2]()
assert(#popups == 1 and popups[1].key == "THREECROWNSGUILD_SYNC" and popups[1].count == 2, "No send offer after the lock")
StaticPopupDialogs.THREECROWNSGUILD_SYNC.OnAccept()
assert(#packets == before + 2 and packets[before + 1]:find("In combat", 1, true), "Held messages were not sent on click")
StaticPopupDialogs.THREECROWNSGUILD_SYNC.OnAccept()
assert(#packets == before + 2, "Held messages were sent twice")
local _, lockedSync = build(send, secretValue, true, function() return false end)
frame.handler(nil, "PLAYER_LOGIN")
GuildFriendsDB.sync = false
SlashCmdList.THREECROWNSGUILD("sync off")
assert(warnings[#warnings]:find("always on", 1, true), "No explanation for sync off")
before = #packets
lockedSync("Always", "own-guid")
assert(#packets == before + 1 and GuildFriendsDB.sync == false, "Locked sync did not forward")
io.write("Guild sync checks passed.\n")

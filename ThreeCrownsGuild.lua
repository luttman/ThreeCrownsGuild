local interfaceVersion = select(4, GetBuildInfo())
-- Allow TBC in this local test build; published releases remain Forever-only.
local isForever = interfaceVersion >= 16000 and interfaceVersion < 17000
local isTBC = interfaceVersion >= 20000 and interfaceVersion < 21000
if not (isForever or isTBC) then return end
local _, addon = ...

-- ThreeCrownsGuild: online roster + shared chat (/tcg) across several guilds on one realm.
-- Config is read from Guild Info (like GreenWall), identical in every guild:
--   TCGc:channel:password
--   TCGp:Guild Name:TAG        (one line per guild, including your own)
-- Chat travels through the hidden channel. Idle presence uses addon whispers.
-- Message: <kind>#<tag>#<body>
--   C chat (CLASS;text) | P presence (level;CLASS;zone;vVERSION) | Q "who is online?" | X logout
local PFX, HEARTBEAT, EXPIRE, JOIN_DELAY, HISTORY_MAX = "GF1", 240, 600, 5, 200
local ENCODED_CHUNK = 248 -- leaves room for the marker and splits Base64 on a four-byte boundary
local GREEN = "|cff40ff40"
-- Guild chat forwarding is forced on. Set to false to let players turn it off again: their saved
-- choice (db.sync) is never overwritten while locked.
local SYNC_LOCKED = true
local SYNC_LOCKED_TEXT = "Guild chat sync is always on. We keep it on so that our guilds can talk "
    .. "and play together as one community."
if addon then addon.syncLocked = SYNC_LOCKED end -- Settings.lua reads this

local secret = issecretvalue or function() return false end
local db
local cfg = { guilds = {}, byName = {} }
local peers = {} -- ["Name"] = { tag, level, class, zone, seen }
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local SendChannelChat = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
local Encoding = isForever and C_EncodingUtil
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
local joinAt, lastAnnounce, lastQuery = 0, 0, 0
local warmup, lastResult, rx = 3, "-", {} -- warmup: a few quick announces after joining (first ones can be dropped)
local stats = { sent = 0, recv = 0, noConfig = 0, channelEcho = 0, channelRx = 0, mainRx = 0, channelSecret = 0, lastChannel = "-", lastNotice = "-", rejoins = 0, locked = 0, linesHidden = 0 } -- shown by /tc status
local function debugPrint(text) -- only with the "Show debug text" setting
    if db and db.debug == true then print(GREEN .. "[TCG]|r " .. text) end
end
local trace = {} -- /tc trace: what we did and what the server answered, with seconds since login
local function note(text)
    trace[#trace + 1] = ("%s@%d"):format(text, GetTime() - (trace.start or GetTime()))
    if #trace > 16 then table.remove(trace, 1) end
end
local f, chat -- UI, created on first open

local function parseConfig(text)
    local c = { guilds = {}, byName = {} }
    for line in (text or ""):gmatch("[^\r\n]+") do
        line = (strtrim(line):gsub("^MG", "TCG"):gsub("^GF", "TCG")) -- old MG/GF prefixes still accepted
        local ch, pw = line:match("^TCGc:([^:]+):?(.*)$")
        if ch then c.channel, c.password = ch, pw end
        local name, tag = line:match("^TCGp:(.+):([^:]+)$")
        if name then
            tinsert(c.guilds, { name = name, tag = tag })
            c.byName[name:lower()] = tag
        end
    end
    return c
end

local function myTag()
    local g = GetGuildInfo("player")
    return g and cfg.byName[g:lower()]
end

-- Forever can send the full name with a trailing realm or separate the surname with a hyphen.
local function foreverName(name)
    return name:match("^(%S+ [^%-]+)") or (name:gsub("^([^%-]+)%-([^%-]+).*$", "%1 %2"))
end

local function chatName(sender)
    if isForever then return foreverName(sender) end
    return Ambiguate(sender, "none")
end

local function ownChatName()
    if isForever and GetUnitName then return GetUnitName("player") end
    return UnitName("player")
end
if addon then addon.chatName, addon.ownChatName = chatName, ownChatName end -- Recipes.lua names players the same way

local function chatLocked()
    return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

local function chanId()
    if not cfg.channel then return nil end
    local id = GetChannelName(cfg.channel)
    if id and id > 0 then return id end
    return nil
end

-- The guild's main channel is the one in Guild Info (TCGc). The backup channel is built in, so chat
-- still works if the Guild Info channel stops working. In the code, MAIN_CHANNEL, mainId, "main" and
-- mainRx name the built-in backup channel; chanId and "backup" name the Guild Info channel.
-- We use both: send on both, listen on both, and show each message once.
local MAIN_CHANNEL = "Threecrownsgchat2"
local function mainId()
    if not cfg.channel or cfg.channel:lower() == MAIN_CHANNEL:lower() then return nil end
    local id = GetChannelName(MAIN_CHANNEL)
    if id and id > 0 then return id end
    return nil
end

local function channelIds() -- every channel we are in, without duplicates, the Guild Info channel first
    local ids, a, b = {}, chanId(), mainId()
    if a then ids[#ids + 1] = a end
    if b and b ~= a then ids[#ids + 1] = b end
    return ids
end

local function channelKind(name) -- "backup" (Guild Info), "main" or nil
    if secret(name) or type(name) ~= "string" or not cfg.channel then return nil end
    name = name:lower()
    if name == cfg.channel:lower() then return "backup" end
    if name == MAIN_CHANNEL:lower() then return "main" end
end

-- The client only loads a channel's roster while it is the
-- selected one in the channel window, so we select it briefly, copy the roster and put the
-- player's own selection back. Everything else reads the copy.
local rosterCache, rosterAt, selectionBefore = {}, -math.huge, nil
local function channelWindowOpen() return _G.ChannelFrame and ChannelFrame:IsShown() end

local function ourIndex()
    if not chanId() or not GetNumDisplayChannels or not GetChannelDisplayInfo then return nil end
    for index = 1, GetNumDisplayChannels() do
        local name, header, _, number = GetChannelDisplayInfo(index)
        if not secret(name) and name and not header and number == chanId() and name:lower() == cfg.channel:lower() then return index end
    end
    return nil
end

-- The client can list a channel the server never confirmed (greyed out, /1 does not work).
local function channelActive()
    local index = ourIndex()
    if not index then return true end -- unknown: trust the channel number
    local active = select(6, GetChannelDisplayInfo(index))
    return secret(active) or active ~= false
end

local function readMembers(index)
    local members = {}
    for i = 1, select(5, GetChannelDisplayInfo(index)) or 0 do
        local member = C_ChatInfo.GetChannelRosterInfo(index, i)
        if not secret(member) and member then members[chatName(member)] = member end
    end
    return members
end

local function finishRoster()
    local index = ourIndex()
    if index then
        local members = readMembers(index)
        if next(members) then rosterCache = members end
    end
    if selectionBefore then
        if not channelWindowOpen() then SetSelectedDisplayChannel(selectionBefore) end
        selectionBefore = nil
    end
end

local function refreshRoster()
    if InCombatLockdown() or not (C_ChatInfo and C_ChatInfo.GetChannelRosterInfo
        and GetSelectedDisplayChannel and SetSelectedDisplayChannel) then return end
    local index = ourIndex()
    if not index or selectionBefore then return end
    local selected = GetSelectedDisplayChannel()
    if selected == index then
        finishRoster() -- already loaded, e.g. the player has our channel open
    elseif not channelWindowOpen() then
        selectionBefore = selected
        SetSelectedDisplayChannel(index)
        C_Timer.After(2, finishRoster) -- the server answers a moment after selecting
    end
end

local function channelMembers()
    if not chanId() then return {} end
    if GetTime() - rosterAt > 60 then rosterAt = GetTime(); refreshRoster() end
    return rosterCache
end

local whisperNotices, whisperRetryAt = {}, {}
local WHISPER_NOTICE_WINDOW, WHISPER_RETRY_DELAY = 5, 300
local function whisper(target, kind, body)
    local tag = myTag()
    if not tag then return end
    if chatLocked() then stats.locked = stats.locked + 1; return end
    local name, now = chatName(target), GetTime()
    if isForever then target = name end
    name = name:lower()
    if (whisperRetryAt[name] or 0) > now then return end
    local previous = whisperNotices[name]
    if previous and previous.expires > now and not previous.background then return end
    whisperNotices[name] = { expires = now + WHISPER_NOTICE_WINDOW, background = true }
    local ok, res = pcall(SendAddon, PFX, (("%s#%s#%s"):format(kind, tag, body or "")):sub(1, 250), "WHISPER", target)
    if not ok or (res ~= nil and res ~= true and res ~= 0) then whisperNotices[name] = previous end
    stats.sent = stats.sent + 1
    if not ok then print(GREEN .. "[TCG]|r send failed: " .. tostring(res)) end
end

-- Self-check after joining: the first channel message we send must come back to us.
local channelCheck -- nil (not started), "waiting", "ok" or "failed"
local function channelCheckPassed()
    if channelCheck == "ok" then return end
    channelCheck = "ok"
    debugPrint("Channel check OK: shared chat and LFM work.")
end

local function sendLine(id, kind, marker, payload)
    local ok, res = pcall(SendChannelChat, PFX .. marker .. payload, "CHANNEL", nil, id)
    local submitted = ok and (res == nil or res == true or res == 0)
    lastResult = kind .. "=" .. (submitted and "submitted" or tostring(ok and res))
    if not ok then print(GREEN .. "[TCG]|r send failed: " .. tostring(res)) end
    if submitted and not channelCheck then
        channelCheck = "waiting"
        C_Timer.After(10, function()
            if channelCheck ~= "waiting" then return end
            channelCheck = "failed"
            debugPrint("|cffff6060Channel check failed|r: your own message did not come back, "
                .. "so you cannot see shared chat or LFM. Type /tc status and report the output.")
        end)
    end
    return submitted
end

local function sendLines(ids, kind, marker, payload) -- the same line on every channel we are in
    local any = false
    for _, id in ipairs(ids) do
        if sendLine(id, kind, marker, payload) then any = true end
    end
    return any
end

local sendingFromInput = false
local function send(kind, body)
    -- Channel chat requires player input. Timers can only send presence whispers.
    local presence = kind == "P" or kind == "Q" or kind == "X"
    local function fail(why) -- presence keeps the last channel result visible in /tc status
        if not presence then lastResult = kind .. "=" .. why end
        return false
    end
    if chatLocked() then stats.locked = stats.locked + 1; return fail("chat locked") end
    if not presence and not sendingFromInput then return fail("no player input") end
    local ids, tag = channelIds(), myTag()
    if not ids[1] then return fail("no channel") end
    if not tag then return fail("no guild tag") end
    local payload = (("%s#%s#%s"):format(kind, tag, body or "")):sub(1, 250)
    -- Idle: whisper each channel member. During player input: one channel message reaches everybody.
    if presence and not sendingFromInput then
        local channel, queued, members = cfg.channel, 0, {}
        for name, target in pairs(channelMembers()) do members[name] = target end
        for name, p in pairs(peers) do members[name] = members[name] or p.from or name end
        local own = ownChatName()
        for name, target in pairs(members) do
            if not secret(own) and name ~= own then
                C_Timer.After(queued * 0.2, function()
                    if cfg.channel == channel and channelIds()[1] then whisper(target, kind, body) end
                end)
                queued = queued + 1
            end
        end
        -- an empty roster means "not loaded yet" (retry soon); only us in it means nobody to tell
        return queued > 0 or next(members) ~= nil
    end
    if Encoding then
        -- Channel chat can rewrite links and reject byte fragments that split UTF-8.
        local encoded = Encoding.EncodeBase64(payload)
        if not encoded then return fail("encode failed") end
        if #encoded > ENCODED_CHUNK then
            return sendLines(ids, kind, "+", encoded:sub(1, ENCODED_CHUNK))
                and sendLines(ids, kind, "-", encoded:sub(ENCODED_CHUNK + 1))
        end
        return sendLines(ids, kind, "@", encoded)
    end
    return sendLines(ids, kind, "#", payload)
end

local function myVersion()
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local v = get and get("ThreeCrownsGuild", "Version")
    if type(v) ~= "string" or v == "" or v:find("@", 1, true) then return "dev" end -- "@..@" = not packaged
    return (v:gsub("^v", ""))
end

-- Say once per session that a newer release exists, when another player's status shows one.
-- Only full "1.2.3" versions count, so a test build does not tell everyone to update.
local toldUpdate
local function checkVersion(theirs)
    if toldUpdate or not theirs then return end
    local a, b, c = theirs:match("^(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)$")
    local x, y, z = myVersion():match("^(%d+)%.(%d+)%.(%d+)")
    if not (a and x) or a * 1000000 + b * 1000 + c <= x * 1000000 + y * 1000 + z then return end
    toldUpdate = true
    print(("%s[TCG]|r ThreeCrownsGuild v%s is out, you have v%s. Update it in the CurseForge app or from GitHub.")
        :format(GREEN, theirs, myVersion()))
end

-- Older versions read everything after the class as the zone, which they never show, so the
-- trailing ";vVERSION" is safe for them.
local function presenceBody()
    local _, class = UnitClass("player")
    return ("%d;%s;%s;v%s"):format(UnitLevel("player"), class, GetRealZoneText() or "", myVersion())
end

local function announce()
    if send("P", presenceBody()) then
        lastAnnounce = GetTime()
        warmup = math.max(0, warmup - 1)
    end
end

-- Answer one player directly (kind R) instead of re-announcing to the whole channel.
local lastReply = {}
local function replyTo(target)
    if lastReply[target] and GetTime() - lastReply[target] < 20 then return end
    lastReply[target] = GetTime()
    C_Timer.After(math.random() * 5, function() whisper(target, "R", presenceBody()) end)
end

local function classColor(class)
    local c = class and RAID_CLASS_COLORS[class]
    return c and ("|cff%02x%02x%02x"):format(math.floor(c.r * 255), math.floor(c.g * 255), math.floor(c.b * 255)) or ""
end

-- ---------------------------------------------------------------- roster

local f, chat, dock -- UI (created on first open); dock = guild window we sit next to
local collapsed = {} -- guild tags whose list is folded

local function ownGuildOnline()
    local list = {}
    for i = 1, (GetNumGuildMembers()) do
        local name, _, _, level, _, zone, _, _, online, _, class = GetGuildRosterInfo(i)
        if online then tinsert(list, { name = Ambiguate(name, "none"), level = level, class = class, zone = zone or "" }) end
    end
    return list
end

local function membersOf(tag)
    local list = {}
    if tag == myTag() then
        list = ownGuildOnline()
    else
        local now = GetTime()
        for name, p in pairs(peers) do
            if p.tag == tag and now - p.seen < EXPIRE then
                tinsert(list, { name = name, level = p.level, class = p.class, zone = p.zone })
            end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- nicknames are local to this account; keep the real name for whispers and lookups
local refreshChat
local function nick(name)
    local firstName = name:match("^%S+") or name
    local nickname = db.nicks[name]
    if nickname then return firstName .. "(" .. nickname .. ")" end
    return db.surname and name or firstName
end

local function setNick(name, text)
    text = strtrim(text or "")
    db.nicks[name] = text ~= "" and text or nil
    ThreeCrownsGuild_Refresh()
    refreshChat()
end

local function editBoxOf(dialog) return dialog.editBox or dialog.EditBox or (dialog.GetEditBox and dialog:GetEditBox()) end
StaticPopupDialogs.THREECROWNSGUILD_NICK = {
    text = "Nickname for %s (only you see it; empty removes it):",
    button1 = ACCEPT, button2 = CANCEL, hasEditBox = 1, maxLetters = 24,
    timeout = 0, whileDead = 1, hideOnEscape = 1,
    OnShow = function(self, who)
        local eb = editBoxOf(self)
        eb:SetText(db.nicks[who] or ""); eb:HighlightText()
    end,
    OnAccept = function(self, who) setNick(who, editBoxOf(self):GetText()) end,
    EditBoxOnEnterPressed = function(self)
        local d = self:GetParent()
        setNick(d.data, self:GetText()); d:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
}

local menu -- right-click menu on a player: whisper / who / invite / nickname
local function rowMenu(who)
    if not menu then
        local catcher = CreateFrame("Button", nil, UIParent) -- click anywhere else closes the menu
        catcher:SetAllPoints(); catcher:SetFrameStrata("FULLSCREEN_DIALOG"); catcher:Hide()
        local skin = addon.Skin
        skin.Apply()
        menu = CreateFrame("Frame", nil, UIParent)
        menu:SetFrameStrata("FULLSCREEN_DIALOG"); menu:SetFrameLevel(catcher:GetFrameLevel() + 5)
        menu:SetSize(130, 8 + 4 * 22); menu:Hide()
        skin.Surface(menu, "BACKGROUND", skin.colors.border)
        local inner = menu:CreateTexture(nil, "BORDER")
        inner:SetPoint("TOPLEFT", 1, -1); inner:SetPoint("BOTTOMRIGHT", -1, 1)
        skin.Fill(inner, skin.colors.background)
        catcher:SetScript("OnClick", function() menu:Hide() end)
        menu:SetScript("OnShow", function() catcher:Show() end)
        menu:SetScript("OnHide", function() catcher:Hide() end)
        local actions = {
            { "Whisper", function(w) SetItemRef("player:" .. w, "|Hplayer:" .. w .. "|h[" .. w .. "]|h", "LeftButton") end },
            { "Who", function(w) (C_FriendList and C_FriendList.SendWho or SendWho)("n-" .. w) end },
            { "Invite", function(w) (C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit)(w) end },
            { "Set nickname", function(w) StaticPopup_Show("THREECROWNSGUILD_NICK", w, nil, w) end },
        }
        for i, act in ipairs(actions) do
            local b = skin.Button(menu, act[1], 122, function() menu:Hide(); act[2](menu.who) end)
            b:SetPoint("TOPLEFT", 4, -4 - (i - 1) * 22)
        end
    end
    menu.who = who
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    menu:Show()
end

-- One row of the roster list: a guild header (tag + online count) or a player (name + level).
local function fillRow(row, entry)
    local skin = addon.Skin
    if entry.tag then
        row.text:SetText(("%s (%d online)"):format(entry.tag, entry.online))
        skin.TextColor(row.text, skin.colors.gold)
        row.value:SetText("")
    else
        row.text:SetText(classColor(entry.class) .. nick(entry.who))
        skin.TextColor(row.text, skin.colors.text)
        row.value:SetText(entry.level > 0 and entry.level or "")
    end
end

local function createRow(row)
    row:SetScript("OnClick", function(self, button)
        local entry = self.entry
        if entry.tag then -- guild header: fold / unfold
            collapsed[entry.tag] = not collapsed[entry.tag]
            ThreeCrownsGuild_Refresh()
        elseif button == "RightButton" then
            rowMenu(entry.who)
        else
            SetItemRef("player:" .. entry.who, "|Hplayer:" .. entry.who .. "|h[" .. entry.who .. "]|h", "LeftButton")
        end
    end)
end

function ThreeCrownsGuild_Refresh()
    if not (f and f:IsShown()) then return end
    f.note:SetShown(not cfg.channel)
    local entries = {}
    for _, g in ipairs(cfg.guilds) do
        local list = membersOf(g.tag)
        entries[#entries + 1] = { tag = g.tag, online = #list }
        if not collapsed[g.tag] then
            for _, m in ipairs(list) do
                entries[#entries + 1] = { who = m.name, class = m.class, level = m.level }
            end
        end
    end
    f.list:SetEntries(entries)
end

function addon.RefreshWindow() -- the skin and the settings call this
    ThreeCrownsGuild_Refresh()
    refreshChat()
end

-- ---------------------------------------------------------------- chat

-- Where echoed chat and LFM notices are printed: one of the player's own chat windows, saved by
-- number so renaming the tab changes nothing. Closed or missing window = the default chat frame.
-- "alsoDefault" prints in the default chat frame (General) as well.
local function chatWindowName(i)
    local name, _, _, _, _, _, shown, _, docked = GetChatWindowInfo(i)
    if name and name ~= "" and (shown or docked) then return name end
end

local function echo(text)
    local i = db.chatWindow
    local frame = i and chatWindowName(i) and _G["ChatFrame" .. i]
    if frame then frame:AddMessage(text) end
    if (not frame or db.alsoDefault) and frame ~= DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage(text) end
end

local function setChatWindow(i) -- nil = default chat frame
    db.chatWindow = i
    if addon and addon.RefreshSettings then addon.RefreshSettings() end
end
if addon then addon.ChatWindowName, addon.SetChatWindow = chatWindowName, setChatWindow end

local function render(rec)
    return ("%s%s%s|Hplayer:%s|h%s%s%s|h: %s"):format(
        rec.missed and ("|cff999999(missed%s) "):format(rec.at and " " .. rec.at or "") or "", GREEN, db.tag and ("[" .. rec.tag .. "] ") or "", rec.name,
        classColor(rec.class), nick(rec.name), GREEN, rec.msg)
end

refreshChat = function()
    if not chat then return end
    chat:Clear()
    for _, rec in ipairs(db.history) do chat:AddMessage(render(rec)) end
    ThreeCrownsGuild_SyncBar()
end

-- missedAge: seconds ago the line was written, for a line a guildmate caught us up on
local function addChat(tag, name, class, msg, guildMessage, missedAge)
    local rec = { tag = tag, name = name, class = class, msg = msg, t = GetTime() - (missedAge or 0), missed = missedAge and true or nil,
        at = missedAge and date("%H:%M", time() - missedAge) or nil }
    tinsert(db.history, rec)
    while #db.history > HISTORY_MAX do tremove(db.history, 1) end
    if chat then chat:AddMessage(render(rec)); ThreeCrownsGuild_SyncBar() end
    if db.echo and not (guildMessage and tag == myTag()) then echo(render(rec)) end
end

local function sendChat(msg)
    msg = strtrim(msg or "")
    if msg == "" then return end
    local _, class = UnitClass("player")
    if send("C", class .. ";" .. msg) then
        addChat(myTag(), ownChatName(), class, msg) -- draw the sender's copy locally
    else
        print(("%s[TCG]|r not sent: channel=%s guildTag=%s lastSend=%s"):format(GREEN, tostring(chanId()), tostring(myTag()), lastResult))
    end
end

local function chatInput(callback, ...)
    local previous = sendingFromInput
    sendingFromInput = true
    local ok, err = pcall(callback, ...)
    sendingFromInput = previous
    if not ok then error(err) end
end

-- ---------------------------------------------------------------- craft search
-- /tcgcraft <item> (or the search box) asks every guild over the channels: kind F, body id;query.
-- Each client answers from the recipe lists it holds (its own and its guildmates', see Recipes.lua)
-- by whisper: kind f, body id;recipeID;name,name (v1.4.0 sent the recipe's name). So offline crafters
-- are found while a guildmate is on. Another guild's answer also sends each crafter's profession link:
-- kind k, body id;name;link. Our own guild's links are in the lists we hold.
local craft -- the open search: { id, query, at, found = { [recipeID or name] = { [name] = true } }, links = { [name] = link } }
local function isOnline(name) return peers[name] ~= nil or name == ownChatName() end
if addon then addon.IsOnline = isOnline end
local function showCraft()
    if addon.ShowCrafters then addon.ShowCrafters(craft.query, craft.found, isOnline, craft.links) end
end
-- v1.4.0 answers name the recipe instead of giving its ID, and can list a crafter by first name only
-- ("Majkah" next to "Majkah Hawks"). Both are merged here, so every recipe and crafter shows once.
local function sameRecipe(a, b) return addon.RecipeName(a) == addon.RecipeName(b) end
local function addCrafters(recipe, names)
    local found = craft.found
    for key in pairs(found) do
        if key ~= recipe and sameRecipe(key, recipe) then
            if type(recipe) == "number" then -- the ID wins: move the named group over to it
                found[recipe] = found[recipe] or {}
                for name in pairs(found[key]) do found[recipe][name] = true end
                found[key] = nil
            else
                recipe = key
            end
            break
        end
    end
    local group = found[recipe] or {}
    found[recipe] = group
    for name in pairs(names) do group[name] = true end
    for name in pairs(group) do
        if not name:find(" ", 1, true) then
            for other in pairs(group) do
                if other:match("^(%S+) ") == name then group[name] = nil; break end
            end
        end
    end
    showCraft()
end

local function craftSummary(id)
    if not craft or craft.id ~= id then return end
    local lines = {}
    for recipe, names in pairs(craft.found) do
        local list = {}
        for name in pairs(names) do list[#list + 1] = isOnline(name) and (name .. " (online)") or name end
        table.sort(list)
        -- a link, so the materials are one click away
        lines[#lines + 1] = (addon.RecipeLink(recipe) or addon.RecipeName(recipe)) .. ": " .. table.concat(list, ", ")
    end
    table.sort(lines)
    if not lines[1] then lines[1] = ("Nobody found who can craft \"%s\"."):format(craft.query) end
    for _, line in ipairs(lines) do print(GREEN .. "[TCG]|r " .. line) end
end

local function craftQuery(text)
    if not addon.FindCrafters then return print(GREEN .. "[TCG]|r The craft search needs WoW: Forever.") end
    text = text or ""
    text = (text:match("%[(.-)%]") or text):gsub("[;#|]", "") -- an item link counts as its name
    text = strtrim(text):lower():sub(1, 60)
    if #text < 3 then return print(GREEN .. "[TCG]|r Usage: /tcgcraft <item name or link>, at least 3 letters.") end
    if craft and GetTime() - craft.at < 5 then return print(GREEN .. "[TCG]|r Wait a few seconds between searches.") end
    craft = { id = tostring(math.random(100000, 999999)), query = text, at = GetTime(), found = {}, links = {} }
    for recipe, names in pairs((addon.FindCrafters(text))) do addCrafters(recipe, names) end
    showCraft()
    send("F", craft.id .. ";" .. text)
    local id = craft.id
    C_Timer.After(5, function() craftSummary(id) end)
end
if addon then addon.CraftSearch = function(name) chatInput(craftQuery, name) end end -- right-click in the Recipes tab

local function answerCraft(sender, tag, body)
    local id, query = strsplit(";", body or "", 2)
    if not (id and query and addon.FindCrafters) or #query < 3 then return end
    -- the asker holds its own guild's lists and links, so only another guild gets links from us
    local sameGuild, linked, delay = tag == myTag(), {}, 0
    local found, recipes = addon.FindCrafters(query), {}
    for recipe in pairs(found) do recipes[#recipes + 1] = recipe end
    table.sort(recipes, function(a, b) return addon.RecipeName(a) < addon.RecipeName(b) end)
    for i = 1, math.min(3, #recipes) do -- ponytail: 3 recipes per answer, names cut at ~200 characters
        local recipe, list, size = recipes[i], {}, 0
        for name in pairs(found[recipe]) do
            if size + #name > 200 then break end
            list[#list + 1], size = name, size + #name + 1
        end
        -- spread out, so every client that heard the question does not whisper at the same moment
        delay = delay + 0.3
        local at = delay + math.random()
        C_Timer.After(at, function()
            whisper(sender, "f", ("%s;%s;%s"):format(id, recipe, table.concat(list, ",")))
        end)
        for _, name in ipairs(list) do -- ponytail: every crafter's link, one whisper each; cap it if guilds grow large
            local link = not sameGuild and not linked[name] and addon.ProfessionLink and addon.ProfessionLink(name, recipe)
            if link then
                linked[name], delay = true, delay + 0.3
                C_Timer.After(delay + math.random(), function() whisper(sender, "k", ("%s;%s;%s"):format(id, name, link)) end)
            end
        end
    end
end

local function receiveCraftLink(body)
    local id, name, link = strsplit(";", body or "", 3)
    if not (craft and id == craft.id and name and addon.ValidProfessionLink and addon.ValidProfessionLink(link)) then return end
    if craft.links[name] then return end
    craft.links[name] = link
    showCraft()
end

local function receiveCraft(body)
    local id, recipe, names = strsplit(";", body or "", 3)
    if not (craft and id == craft.id and recipe and names) then return end
    recipe = tonumber(recipe) or recipe
    local set = {}
    for name in names:gmatch("[^,]+") do set[name] = true end
    addCrafters(recipe, set)
end

-- ---------------------------------------------------------------- LFM
-- One button tells every guild which roles the current party is still missing.
-- Kind L, body: <tank>,<healer>,<dps>;<dungeon>;<name,name,...>
local ROLE = { TANK = "tank", HEALER = "healer", DAMAGER = "dps" }
local lastLFM, lastLFMFrom = -math.huge, {}
local toast, lfmDialog

local function clean(text) return (tostring(text or ""):gsub("[|;#]", "")) end

-- Role assigned in the group if the client has roles, otherwise a guess (the dialog lets the player correct it).
local function roleOf(unit)
    local assigned = UnitGroupRolesAssigned and ROLE[UnitGroupRolesAssigned(unit)]
    if assigned then return assigned end
    local _, class = UnitClass(unit)
    return class == "PRIEST" and "healer" or "dps"
end

-- Returns the missing tank/healer/dps for a 5-man party, and the member names.
local function missingRoles()
    local have, names = { tank = 0, healer = 0, dps = 0 }, {}
    local units = { "player" }
    for i = 1, GetNumSubgroupMembers and GetNumSubgroupMembers() or 0 do units[#units + 1] = "party" .. i end
    for _, unit in ipairs(units) do
        if UnitExists(unit) then
            local role = roleOf(unit)
            have[role] = have[role] + 1
            names[#names + 1] = UnitName(unit)
        end
    end
    return math.max(0, 1 - have.tank), math.max(0, 1 - have.healer), math.max(0, 3 - have.dps), names
end

local function needsText(tank, healer, dps)
    local parts = {}
    if tank > 0 then parts[#parts + 1] = "Tank" end
    if healer > 0 then parts[#parts + 1] = "Healer" end
    if dps > 0 then parts[#parts + 1] = dps .. " DPS" end
    return table.concat(parts, " + ")
end

-- The skin has no text field, so this one is drawn with its colors (a border and a panel fill).
local function editBox(parent, width)
    local skin = addon.Skin
    local box = CreateFrame("EditBox", nil, parent)
    box:SetFrameLevel(parent:GetFrameLevel() + 3) -- above the window's drag strip
    box:SetSize(width, 22); box:SetAutoFocus(false); box:SetFontObject(ChatFontNormal); box:SetTextInsets(6, 6, 0, 0)
    local edge = box:CreateTexture(nil, "BACKGROUND")
    edge:SetAllPoints(); skin.Fill(edge, skin.colors.border)
    local inner = box:CreateTexture(nil, "BORDER")
    inner:SetPoint("TOPLEFT", 1, -1); inner:SetPoint("BOTTOMRIGHT", -1, 1); skin.Fill(inner, skin.colors.panel)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return box
end

if addon then addon.EditBox = editBox end

-- { name, lowest level, highest level }
local DUNGEONS = {
    { "Alcaz Prison", 48, 55 }, { "Blackfathom Deeps", 24, 32 }, { "Blackmaw Hold", 55, 60 },
    { "Blackrock Depths", 52, 60 }, { "City of Dalaran", 28, 35 }, { "Deadmines", 17, 26 },
    { "Dire Maul (East)", 54, 60 }, { "Dire Maul (North)", 56, 60 }, { "Dire Maul (West)", 56, 60 },
    { "Excavation Site: Wetlands", 26, 33 }, { "Gnomeregan", 29, 38 }, { "Hall of Thanes", 13, 20 },
    { "Krol'dok Stronghold", 40, 47 }, { "Lower Blackrock Spire", 55, 60 }, { "Maraudon", 46, 55 },
    { "Ragefire Chasm", 13, 18 }, { "Razorfen Downs", 37, 46 }, { "Razorfen Kraul", 29, 38 },
    { "Ruins of Lordaeron", 15, 22 }, { "Scarlet Armory", 36, 44 }, { "Scarlet Cathedral", 38, 46 },
    { "Scarlet Graveyard", 30, 38 }, { "Scarlet Library", 33, 41 }, { "Scholomance", 58, 60 },
    { "Shadowfang Keep", 20, 30 }, { "Stratholme (Main Gate)", 58, 60 }, { "Stratholme (Service Gate)", 58, 60 },
    { "Sunken Temple", 50, 60 }, { "The Drowned City", 35, 42 }, { "The Shaper's Terrace", 58, 60 },
    { "Uldaman", 41, 51 }, { "Upper Blackrock Spire", 59, 60 }, { "Wailing Caverns", 15, 24 },
    { "Zul'Farrak", 44, 54 },
}
local picked = {} -- dungeon name -> true, kept until /reload

-- the list is folded away, so the button says how many are ticked
local function labelDungeons()
    local count = 0
    for _ in pairs(picked) do count = count + 1 end
    lfmDialog.dropdown.label:SetText(count > 0 and ("Dungeons (%d selected)"):format(count) or "Dungeons")
end

local function listDungeons()
    local level, entries, others = UnitLevel("player"), {}, {}
    for _, dungeon in ipairs(DUNGEONS) do
        -- a ticked dungeon stays listed, so nothing is sent that the player cannot see
        if lfmDialog.showAll or picked[dungeon[1]] or (level >= dungeon[2] and level <= dungeon[3]) then
            local group = db.favoriteDungeons[dungeon[1]] and entries or others
            group[#group + 1] = dungeon
        end
    end
    for _, dungeon in ipairs(others) do entries[#entries + 1] = dungeon end -- favorites come first
    lfmDialog.list:SetEntries(entries)
    labelDungeons()
end

local function pickedDungeons()
    local names = {}
    for _, dungeon in ipairs(DUNGEONS) do
        if picked[dungeon[1]] then names[#names + 1] = dungeon[1] end
    end
    return table.concat(names, ", ")
end

local function fillDungeon(row, dungeon)
    row.text:SetText(("%s (%d - %d)"):format(dungeon[1], dungeon[2], dungeon[3]))
    row.check:SetChecked(picked[dungeon[1]] == true)
    local favorite = db.favoriteDungeons[dungeon[1]] == true
    row.star.icon:SetDesaturated(not favorite)
    row.star.icon:SetAlpha(favorite and 1 or 0.3)
end

local function createDungeon(row)
    row.check = addon.Skin.Check(row, "", function() end)
    row.check:SetSize(18, 18)
    row.check:SetPoint("LEFT", 4, 0)
    row.check:EnableMouse(false) -- the whole row toggles
    row.text:SetPoint("LEFT", 26, 0)
    row:SetScript("OnClick", function(self)
        local name = self.entry[1]
        picked[name] = not picked[name] or nil
        self.check:SetChecked(picked[name] == true)
        labelDungeons()
    end)
    row.star = CreateFrame("Button", nil, row)
    row.star:SetSize(14, 14)
    row.star:SetPoint("RIGHT", -4, 0)
    row.star.icon = row.star:CreateTexture(nil, "ARTWORK")
    row.star.icon:SetAllPoints()
    row.star.icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_1") -- the yellow star
    row.star:SetScript("OnClick", function()
        local name = row.entry[1]
        db.favoriteDungeons[name] = not db.favoriteDungeons[name] or nil
        listDungeons()
    end)
    row.value:SetPoint("RIGHT", -22, 0) -- keeps long names clear of the star
end

local function showToast(text)
    if not toast then
        toast = CreateFrame("Frame", nil, UIParent)
        toast:SetSize(900, 200); toast:SetPoint("CENTER", 0, 150)
        toast:SetFrameStrata("FULLSCREEN_DIALOG"); toast:EnableMouse(false)
        toast.text = toast:CreateFontString(nil, "OVERLAY")
        toast.text:SetFont(STANDARD_TEXT_FONT, 26, "OUTLINE")
        toast.text:SetAllPoints(); toast.text:SetJustifyH("CENTER")
    end
    toast.text:SetText(text)
    toast:SetAlpha(1); toast:Show()
    toast.token = (toast.token or 0) + 1
    local token = toast.token
    C_Timer.After(8, function() if toast.token == token then UIFrameFadeOut(toast, 1.5, 1, 0) end end)
end

local function announceLFM(tag, name, tank, healer, dps, dungeon, names)
    local who = names ~= "" and names or name
    local needs = needsText(tank, healer, dps)
    showToast(("|cffaaaaaa[%s]|r |cff40ff40%s|r %s looking for |cffffd100%s|r\n%s"):format(
        tag, who, who:find(",") and "are" or "is", needs, dungeon))
    echo(("%s[LFM] [%s] |Hplayer:%s|h[%s]|h: %s for %s (%s)"):format(
        GREEN, tag, name, name, needs, dungeon, who))
    pcall(PlaySound, SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959)
end

local function sendLFM(dungeon, tank, healer, dps)
    dungeon = strtrim(clean(dungeon))
    if dungeon == "" then print(GREEN .. "[TCG]|r LFM: select a dungeon."); return false end
    if tank + healer + dps == 0 then print(GREEN .. "[TCG]|r LFM: the party is already full."); return false end
    if GetTime() - lastLFM < 30 then print(GREEN .. "[TCG]|r LFM: wait a little before sending again."); return false end
    local names = select(4, missingRoles())
    for i, n in ipairs(names) do names[i] = clean(n) end
    local joined = table.concat(names, ",")
    local body = ("%d,%d,%d;%s;%s"):format(tank, healer, dps, dungeon, joined)
    if #("L#" .. (myTag() or "") .. "#" .. body) > 250 then -- send() would cut it off
        print(GREEN .. "[TCG]|r LFM: too many dungeons, select fewer.")
        return false
    end
    if send("L", body) then
        lastLFM = GetTime()
        announceLFM(myTag(), UnitName("player"), tank, healer, dps, dungeon, joined) -- we get no echo
        return true
    end
    print(("%s[TCG]|r LFM not sent: channel=%s guildTag=%s"):format(GREEN, tostring(chanId()), tostring(myTag())))
    return false
end

local function openLFM()
    if not lfmDialog then
        local skin = addon.Skin
        local d = skin.Window("ThreeCrownsGuildLFM", 330, 140, "Looking for more", "DIALOG")
        lfmDialog = d
        local top = d.top
        d:SetHeight(140 + top)

        d.dropdown = skin.Button(d, "Dungeons", 294, function() d.menu:SetShown(not d.menu:IsShown()) end)
        d.dropdown:SetPoint("TOPLEFT", 18, -40 - top)
        local arrow = d.dropdown:CreateTexture(nil, "OVERLAY")
        arrow:SetSize(18, 18); arrow:SetPoint("RIGHT", -3, 0)
        arrow:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")

        -- drops down over the role buttons, so it sits well above them and is opaque in every skin
        d.menu = CreateFrame("Frame", nil, d)
        d.menu:SetFrameLevel(d:GetFrameLevel() + 10)
        d.menu:SetSize(296, 280); d.menu:SetPoint("TOPLEFT", 17, -63 - top)
        d.menu:EnableMouse(true)
        skin.Surface(d.menu, "BACKGROUND", { 0.055, 0.063, 0.073, 1 })
        d.list = skin.List(d.menu, 18, fillDungeon, createDungeon)
        d.list:SetPoint("TOPLEFT", 1, -1); d.list:SetSize(294, 252)
        d.all = skin.Check(d.menu, "Show all level ranges", function(on) d.showAll = on; listDungeons() end)
        d.all:SetPoint("TOPLEFT", 2, -255)

        -- click a role to cycle how many of it you still need
        local function need(name, max, x)
            local b
            b = skin.Button(d, name, 82, function() b:Set((b.n + 1) % (max + 1)) end)
            b:SetPoint("TOPLEFT", x, -72 - top)
            function b:Set(n) self.n = n; self.label:SetText(("%s: %d"):format(name, n)) end
            return b
        end
        d.tank, d.healer, d.dps = need("Tank", 1, 18), need("Healer", 1, 124), need("DPS", 3, 230)

        d.send = skin.Button(d, "Send to all guilds", 180, function()
            local ok = false
            chatInput(function() ok = sendLFM(pickedDungeons(), d.tank.n, d.healer.n, d.dps.n) end)
            if ok then d:Hide() end
        end)
        d.send:SetPoint("BOTTOM", 0, 12)
    end
    local tank, healer, dps = missingRoles()
    lfmDialog.tank:Set(tank); lfmDialog.healer:Set(healer); lfmDialog.dps:Set(dps)
    if not next(picked) and IsInInstance() then
        local zone = GetRealZoneText()
        for _, dungeon in ipairs(DUNGEONS) do
            if dungeon[1] == zone then picked[zone] = true end
        end
    end
    lfmDialog.menu:Hide()
    listDungeons()
    lfmDialog:Show()
end

local function onLFM(tag, name, body)
    if db.lfm == false or GetTime() - (lastLFMFrom[name] or -math.huge) < 10 then return end
    lastLFMFrom[name] = GetTime()
    local needs, dungeon, names = strsplit(";", body or "", 3)
    local tank, healer, dps = strsplit(",", needs or "", 3)
    tank, healer, dps = tonumber(tank) or 0, tonumber(healer) or 0, tonumber(dps) or 0
    tank, healer, dps = math.min(math.max(tank, 0), 1), math.min(math.max(healer, 0), 1), math.min(math.max(dps, 0), 3)
    if tank + healer + dps == 0 then return end
    announceLFM(clean(tag), name, tank, healer, dps, clean(dungeon), (clean(names):gsub(",", ", ")))
end

-- Returns false only when a part could not be sent.
local function sendGuildSync(msg)
    local tag = myTag()
    if not tag or msg == "" then return true end
    local _, class = UnitClass("player")
    local payload = class .. ";" .. #msg .. ";" .. msg
    local size = 250 - #("G#" .. tag .. "#")
    if size <= #(class .. ";" .. #msg .. ";") or #msg > 4096 then return true end
    -- Split by bytes, then reassemble before display to preserve UTF-8 and links.
    for offset = 1, #payload, size do
        if not send(offset == 1 and "G" or "g", payload:sub(offset, offset + size - 1)) then return false end
    end
    return true
end

local function syncFailed()
    print(("%s[TCG]|r Guild message could not be synced: %s"):format(GREEN, tostring(lastResult)))
end

-- The game blocks addon chat in combat, and only a click or a key press may send it afterwards,
-- so held-back messages wait for a Send click once the lock ends.
local pendingSync, PENDING_MAX = {}, 20
local function offerPendingSync()
    if not pendingSync[1] then return end
    if chatLocked() then C_Timer.After(2, offerPendingSync); return end
    StaticPopup_Show("THREECROWNSGUILD_SYNC", #pendingSync)
end

local function flushPendingSync()
    while pendingSync[1] do
        if not sendGuildSync(pendingSync[1]) then
            if chatLocked() then C_Timer.After(2, offerPendingSync) else syncFailed(); wipe(pendingSync) end
            return
        end
        tremove(pendingSync, 1)
    end
end

StaticPopupDialogs.THREECROWNSGUILD_SYNC = {
    text = "%d guild message(s) could not reach the other guilds during combat. Send them now?",
    button1 = "Send", button2 = "Discard",
    timeout = 0, whileDead = 1,
    OnAccept = function() chatInput(flushPendingSync) end,
    OnCancel = function() wipe(pendingSync) end,
}

local function syncGuildChat(msg, guid)
    if not db or not (SYNC_LOCKED or db.sync) or secret(msg) or secret(guid) or guid ~= UnitGUID("player") then return end
    if sendGuildSync(msg) then return end
    if not chatLocked() then syncFailed(); return end
    if #pendingSync >= PENDING_MAX then return end -- ponytail: drops past 20, raise if long fights need more
    tinsert(pendingSync, msg)
    if #pendingSync == 1 then
        print(GREEN .. "[TCG]|r Chat is locked. You can send your guild messages to the other guilds after combat.")
        C_Timer.After(2, offerPendingSync)
    end
end

-- The window takes own guild chat straight from the game, so it also covers members without the addon.
local function onGuildChat(msg, sender, guid)
    local tag = myTag()
    if not (db and tag) or secret(msg) or secret(sender) or secret(guid) then return end
    local class = guid and GetPlayerInfoByGUID and select(2, GetPlayerInfoByGUID(guid))
    addChat(tag, guid == UnitGUID("player") and ownChatName() or chatName(sender), class, msg, true)
end

do
    local function onChatSent(msg, chatType, _, target)
        if secret(chatType) then return end
        if chatType == "GUILD" and not secret(msg) then
            chatInput(syncGuildChat, msg, UnitGUID("player"))
        elseif chatType == "WHISPER" and not secret(target) and type(target) == "string" then
            whisperNotices[chatName(target):lower()] = { expires = GetTime() + WHISPER_NOTICE_WINDOW }
        end
    end
    if C_ChatInfo and C_ChatInfo.SendChatMessage then
        hooksecurefunc(C_ChatInfo, "SendChatMessage", onChatSent)
    else
        hooksecurefunc("SendChatMessage", onChatSent)
    end
end

-- Catch-up: when the game locks chat (battleground, boss fight) we cannot read what others write.
-- Afterwards we ask one player who has the new version (kind H, "N seconds") and they whisper back
-- up to 20 lines from their own history (kind h, "age;tag;CLASS;name;text").
local CATCHUP_MAX, CATCHUP_TEXT = 20, 150
local CATCHUP_PEERS = 3 -- how many players we ask
local CATCHUP_WAIT = 12 -- seconds; a full answer takes CATCHUP_MAX * 0.4 = 8
local lastAnswer, catchUp = {}, nil

local function answerCatchUp(sender, name, body)
    local seconds = tonumber(body)
    if not (db and seconds) or seconds <= 0 or chatLocked() then return end
    if GetTime() - (lastAnswer[name] or -math.huge) < 60 then return end
    lastAnswer[name] = GetTime()
    seconds = math.min(seconds, 1800)
    local now, lines = GetTime(), {}
    for i = #db.history, 1, -1 do
        local rec = db.history[i]
        local age = rec.t and now - rec.t
        if age and age >= 0 and age <= seconds and not rec.missed and rec.name ~= name then
            tinsert(lines, 1, rec)
            if #lines >= CATCHUP_MAX then break end
        end
    end
    for i, rec in ipairs(lines) do
        C_Timer.After(i * 0.4, function()
            local msg = #rec.msg > CATCHUP_TEXT and rec.msg:sub(1, CATCHUP_TEXT) or rec.msg
            whisper(sender, "h", ("%d;%s;%s;%s;%s"):format(math.floor(math.max(0, GetTime() - rec.t)), clean(rec.tag), clean(rec.class), clean(rec.name), msg))
        end)
    end
end

local function receiveMissed(name, body)
    if not (db and catchUp and catchUp.from[name:lower()] and GetTime() < catchUp.untilTime) then return end
    local age, tag, class, who, msg = strsplit(";", body or "", 5)
    age = tonumber(age)
    if not (age and tag and class and who and msg) or age < 0 or age > 1800 or #msg > 250 or #catchUp.lines >= CATCHUP_MAX * CATCHUP_PEERS then return end
    local at = GetTime() - age
    for _, rec in ipairs(db.history) do -- already seen before the lock
        if rec.name == who and rec.msg == msg and (not rec.t or math.abs(rec.t - at) < 60) then return end
    end
    for _, line in ipairs(catchUp.lines) do -- another player already sent it
        if line.who == who and line.msg == msg and math.abs(line.at - at) < 60 then return end
    end
    tinsert(catchUp.lines, { at = at, tag = tag, class = class, who = who, msg = msg })
end

-- Every answer is in: show all the lines, oldest first.
local function showMissed(started)
    if catchUp ~= started then return end
    catchUp = nil
    table.sort(started.lines, function(a, b) return a.at < b.at end)
    for _, line in ipairs(started.lines) do
        addChat(clean(line.tag), clean(line.who), clean(line.class), line.msg, nil, math.max(0, GetTime() - line.at))
    end
    if not started.lines[1] then print(GREEN .. "[TCG]|r Nobody sent back any missed lines.") end
end

local function requestCatchUp(seconds)
    local candidates = {}
    for _, p in pairs(peers) do
        if p.version and p.from and GetTime() - p.seen < EXPIRE then candidates[#candidates + 1] = p.from end
    end
    if not candidates[1] then
        print(GREEN .. "[TCG]|r Chat was locked, but nobody with the new version is online to tell you what you missed.")
        return
    end
    -- Group members were most likely locked together with us, so they are asked last.
    local others, grouped = {}, {}
    while candidates[1] do
        local who = table.remove(candidates, math.random(#candidates))
        local short = chatName(who)
        local list = ((UnitInParty and UnitInParty(short)) or (UnitInRaid and UnitInRaid(short))) and grouped or others
        list[#list + 1] = who
    end
    for _, who in ipairs(grouped) do others[#others + 1] = who end
    local started, names = { from = {}, untilTime = GetTime() + 60, lines = {} }, {}
    catchUp = started
    for i = 1, math.min(CATCHUP_PEERS, #others) do
        names[i] = chatName(others[i])
        started.from[names[i]:lower()] = true
        whisper(others[i], "H", tostring(math.floor(seconds)))
    end
    print(("%s[TCG]|r Chat was locked for %d min. Asking %s what you missed..."):format(
        GREEN, math.max(1, math.floor(seconds / 60 + 0.5)), table.concat(names, ", ")))
    C_Timer.After(CATCHUP_WAIT, function() showMissed(started) end)
end

local guildParts, channelParts = {}, {}
local function onAddonMsg(text, sender, fromChannelChat)
    local kind, tag, body = strsplit("#", text, 3)
    if not tag then return end
    local name, own = chatName(sender), ownChatName()
    if not secret(own) and name == own then
        if fromChannelChat then
            stats.channelEcho = stats.channelEcho + 1
            channelCheckPassed()
        end
        return
    end
    rx[kind] = (rx[kind] or 0) + 1
    if kind == "G" or kind == "g" then
        if kind == "G" then
            local class, length, msg = strsplit(";", body or "", 3)
            length = tonumber(length)
            guildParts[sender] = nil
            if not class or not msg or not length or length < 1 or length > 4096 or length % 1 ~= 0 then return end
            guildParts[sender] = { tag = tag, class = class, length = length, msg = msg, time = GetTime() }
        else
            local part = guildParts[sender]
            if not part or part.tag ~= tag or GetTime() - part.time > 10 then
                guildParts[sender] = nil
                return
            end
            part.msg = part.msg .. (body or "")
        end
        local part = guildParts[sender]
        if #part.msg >= part.length then
            guildParts[sender] = nil
            -- own guild is already shown by onGuildChat
            if #part.msg == part.length and tag ~= myTag() then addChat(tag, name, part.class, part.msg, true) end
        end
        return
    elseif kind == "L" then
        onLFM(tag, name, body)
        return
    elseif kind == "H" then
        answerCatchUp(sender, name, body)
        return
    elseif kind == "h" then
        receiveMissed(name, body)
        return
    elseif kind == "F" then
        answerCraft(sender, tag, body)
        return
    elseif kind == "f" then
        receiveCraft(body)
        return
    elseif kind == "k" then
        receiveCraftLink(body)
        return
    elseif kind == "C" then
        local class, msg = strsplit(";", body or "", 2)
        local p = peers[name] or { level = 0, zone = "" }
        p.tag, p.class, p.seen, p.from = tag, class, GetTime(), sender
        peers[name] = p
        addChat(tag, name, class, msg or "")
    elseif kind == "P" or kind == "R" then
        local lvl, class, rest = strsplit(";", body or "", 3)
        local zone, version = (rest or ""):match("^(.*);v([%w%.%-]+)$")
        if not zone then zone = rest or "" end
        local known = peers[name] ~= nil
        whisperRetryAt[name:lower()] = nil
        peers[name] = { tag = tag, level = tonumber(lvl) or 0, class = class, zone = zone, version = version, seen = GetTime(), from = sender }
        checkVersion(version)
        if kind == "P" and not known then replyTo(sender) end
    elseif kind == "X" then
        peers[name] = nil
    elseif kind == "Q" then
        replyTo(sender)
    end
    if kind ~= "C" then ThreeCrownsGuild_Refresh() end
end

-- The same line arrives once per channel we are in; show it once.
-- ponytail: an identical line from one sender within 2 s is dropped too, raise the key if that matters.
local recent = {}
local function fresh(sender, text)
    local now, key = GetTime(), sender .. "\0" .. text
    for k, t in pairs(recent) do if now - t > 2 then recent[k] = nil end end
    if recent[key] then return false end
    recent[key] = now
    return true
end

local function receiveChannelPacket(text, sender)
    if text:sub(1, #PFX) ~= PFX or #text > 254 then return end
    local marker, body = text:sub(#PFX + 1, #PFX + 1), text:sub(#PFX + 2)
    if marker == "#" then
        if fresh(sender, body) then onAddonMsg(body, sender, true) end
        return
    end
    if not Encoding then return end
    if marker == "+" and #body == ENCODED_CHUNK then
        channelParts[sender] = { body = body, time = GetTime() }
    elseif marker == "@" or marker == "-" then
        local part = channelParts[sender]
        channelParts[sender] = nil
        if marker == "-" then
            if not part or GetTime() - part.time > 10 then return end
            body = part.body .. body
        end
        local ok, payload = pcall(Encoding.DecodeBase64, body)
        if ok and payload and #payload <= 250 and fresh(sender, payload) then onAddonMsg(payload, sender, true) end
    end
end

-- ---------------------------------------------------------------- window

local function requestWho()
    if GetTime() - lastQuery > 60 and send("Q") then lastQuery = GetTime() end
end

local function place()
    f:ClearAllPoints()
    if dock and dock:IsVisible() then
        -- like Olympus: right of the guild window, past its side tabs (32 wide) and the usual
        -- 32 px gap between panels; the old Social window just overlaps its border; same height
        local tab = dock.ChatTab
        local tabs = tab and tab.IsShown and tab:IsShown()
        f:SetPoint("TOPLEFT", dock, "TOPRIGHT", dock == _G.FriendsFrame and -2 or ((tabs and 32 or 0) + 32), 0)
        f:SetHeight(dock:GetHeight() > 200 and dock:GetHeight() or 440)
    else
        dock = nil
        f:SetHeight(440)
        local saved = addon.db.positions[f:GetName()]
        if saved then f:SetPoint(saved.point, UIParent, saved.relative, saved.x, saved.y) else f:SetPoint("CENTER") end
    end
end

-- One window: chat (with the roster), recipes (WoW Forever) and settings.
local selectTab

local function selectPage(key)
    key = f.pages[key] and key or "chat"
    f.key = key
    for name, page in pairs(f.pages) do page:SetShown(name == key) end
    if key == "settings" then
        addon.RefreshSettings()
    elseif key == "chat" then
        ThreeCrownsGuild_Refresh(); refreshChat()
    end
    selectTab(key, true)
end

local function createUI()
    local skin = addon.Skin
    local colors = skin.colors
    local width = 760
    f = skin.Window("ThreeCrownsGuildFrame", width, 440, "ThreeCrownsGuild", "HIGH")
    local top = f.top
    -- a drag takes the window off the guild window it sat next to
    for _, region in ipairs({ f, f.drag }) do region:HookScript("OnDragStart", function() dock = nil end) end

    local lfmButton = skin.Button(f, "LFM", 54, openLFM)
    if f.blizzard then
        lfmButton:SetPoint("TOPRIGHT", -10, -7 - top)
    else
        lfmButton:SetPoint("RIGHT", f.close, "LEFT", -6, 0)
    end
    -- who can craft it: the same search as /tcgcraft
    local search = editBox(f, 170)
    search:SetPoint("RIGHT", lfmButton, "LEFT", -6, 0)
    search:SetScript("OnEnterPressed", function(s) chatInput(craftQuery, s:GetText()); s:SetText(""); s:ClearFocus() end)
    local hint = skin.Label(search, "GameFontHighlight", colors.muted)
    hint:SetPoint("LEFT", 6, 0); hint:SetText("Who can craft...")
    search:SetScript("OnTextChanged", function(s) hint:SetShown(s:GetText() == "") end)
    f.search = search
    -- Shift-click an item while the box has focus: its name goes in. The game only puts links into
    -- chat boxes, so we follow its insert call; a hook runs after the game's code and changes none of it.
    local function insertLink(link)
        local name = type(link) == "string" and search:HasFocus() and link:match("|h%[(.-)%]|h")
        if name then search:SetText(name) end
    end
    if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", insertLink) end
    if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", insertLink) end
    local tabs = { { "chat", "Chat", 56 }, { "settings", "Settings", 70 } }
    if addon.BuildRecipes then table.insert(tabs, 2, { "recipes", "Recipes", 70 }) end
    if addon.BuildStats then table.insert(tabs, #tabs, { "stats", "Stats", 56 }) end
    local _, Select = skin.Tabs(f, tabs, selectPage, f.blizzard and 10 or 150, -7 - top)
    selectTab = Select

    f.pages = {}
    for _, tab in ipairs(tabs) do
        local name = tab[1]
        local page = CreateFrame("Frame", nil, f)
        page:SetPoint("TOPLEFT", 8, -40 - top); page:SetPoint("BOTTOMRIGHT", -8, 8)
        page:Hide()
        f.pages[name] = page
    end
    addon.BuildSettings(f.pages.settings)
    if f.pages.recipes then addon.BuildRecipes(f.pages.recipes) end
    if f.pages.stats then addon.BuildStats(f.pages.stats) end

    -- chat page, right: every guild with its online players
    local chatPage = f.pages.chat
    f.list = skin.List(chatPage, 20, fillRow, createRow)
    f.list:SetPoint("TOPRIGHT", 0, 0); f.list:SetPoint("BOTTOMRIGHT", 0, 0); f.list:SetWidth(190)
    f.note = skin.Label(f.list, "GameFontHighlight", colors.muted)
    f.note:SetPoint("TOPLEFT", 8, -8); f.note:SetWidth(168); f.note:SetJustifyH("LEFT"); f.note:SetWordWrap(true)
    f.note:SetText("No TCGc:/TCGp: config found in Guild Info (see README).")

    -- chat page, left: chat with a slim scrollbar, input below
    local cp = CreateFrame("Frame", nil, chatPage)
    cp:SetPoint("TOPLEFT", 0, 0); cp:SetPoint("BOTTOMLEFT", 0, 32); cp:SetPoint("RIGHT", f.list, "LEFT", -8, 0)
    skin.Surface(cp, "BACKGROUND", colors.panel)
    chat = CreateFrame("ScrollingMessageFrame", nil, cp)
    chat:SetPoint("TOPLEFT", 8, -8); chat:SetPoint("BOTTOMRIGHT", -16, 8)
    chat:SetFontObject(ChatFontNormal); chat:SetJustifyH("LEFT")
    chat:SetFading(false); chat:SetMaxLines(500); chat:SetHyperlinksEnabled(true)
    chat:EnableMouseWheel(true)
    local bar = CreateFrame("Slider", nil, cp)
    bar:SetOrientation("VERTICAL")
    bar:SetPoint("TOPRIGHT", -2, -2); bar:SetPoint("BOTTOMRIGHT", -2, 2); bar:SetWidth(6)
    bar:SetValueStep(1); bar:SetObeyStepOnDrag(true); bar:EnableMouse(true)
    local thumb = bar:CreateTexture(nil, "ARTWORK")
    thumb:SetSize(6, 24); skin.Fill(thumb, colors.bar)
    bar:SetThumbTexture(thumb)
    local syncing
    function ThreeCrownsGuild_SyncBar() -- value 0 = oldest line at the top, max = newest at the bottom
        local max = chat.GetMaxScrollRange and chat:GetMaxScrollRange() or chat:GetNumMessages()
        bar.max = max
        syncing = true
        bar:SetMinMaxValues(0, max); bar:SetValue(max - chat:GetScrollOffset())
        syncing = false
    end
    bar:SetScript("OnValueChanged", function(_, v)
        if not syncing then chat:SetScrollOffset(math.floor((bar.max or 0) - v + 0.5)) end
    end)
    chat:SetScript("OnMouseWheel", function(s, d)
        if d > 0 then s:ScrollUp() else s:ScrollDown() end
        ThreeCrownsGuild_SyncBar()
    end)
    chat:SetScript("OnHyperlinkClick", function(_, link, text, button) SetItemRef(link, text, button) end)
    for _, rec in ipairs(db.history) do chat:AddMessage(render(rec)) end
    ThreeCrownsGuild_SyncBar()
    local eb = editBox(chatPage, 300)
    eb:SetPoint("BOTTOMLEFT", 0, 0); eb:SetPoint("RIGHT", cp, "RIGHT", 0, 0); eb:SetMaxBytes(220)
    eb:SetScript("OnEnterPressed", function(s) chatInput(sendChat, s:GetText()); s:SetText("") end)

    f:SetScript("OnShow", function() requestWho(); selectPage(f.key) end)
end

local function open(host) -- host: guild window to sit next to, nil = wherever it was
    if not f then createUI() end
    if host then dock = host end
    place()
    f:Show()
end

local function toggle(host)
    if f and f:IsShown() and (not host or dock == host) then f:Hide() else open(host) end
end

function addon.OpenWindow(key) -- "chat" or "settings"
    open()
    selectPage(key)
end
addon.Toggle = toggle
function addon.OpenSettings() addon.OpenWindow("settings") end

-- An icon in Blizzard's guild windows (Guild & Communities, or the old Guild tab) that opens
-- our window next to them. Only hooks and our own child button: Blizzard's frames stay untouched.
local hooked = {}
local function attach(frame, host, oldTab)
    if hooked[frame] then return end
    hooked[frame] = true
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(22, 22)
    b:SetNormalTexture("Interface\\AddOns\\ThreeCrownsGuild\\Media\\Logo")
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    if oldTab then
        b:SetPoint("TOPLEFT", host, "TOPLEFT", 62, -26)
    else -- title bar, left of minimize/close
        local anchor = frame.MaximizeMinimizeFrame or frame.CloseButton
        if anchor then b:SetPoint("RIGHT", anchor, "LEFT", 0, 0) else b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -50, 0) end
        b:SetFrameLevel(math.max(frame:GetFrameLevel() + 10, anchor and anchor:GetFrameLevel() or 0))
    end
    b:SetScript("OnClick", function() toggle(host) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("ThreeCrownsGuild", 1, 0.82, 0)
        GameTooltip:AddLine("Online members and chat across your guilds.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame:HookScript("OnHide", function() if f and dock == host then f:Hide() end end)
    -- the Communities window can be resized, and its side tabs come and go: follow it
    local function follow() if f and f:IsShown() and dock == host then place() end end
    if not oldTab then frame:HookScript("OnSizeChanged", follow) end
    local tabs = frame.ChatTab
    if tabs and tabs.HookScript then tabs:HookScript("OnShow", follow); tabs:HookScript("OnHide", follow) end
end

local function scan()
    if _G.CommunitiesFrame then attach(CommunitiesFrame, CommunitiesFrame) end
    local guild, social = _G.GuildFrame, _G.FriendsFrame
    if guild then
        local inside = social and guild:GetParent() == social
        attach(guild, inside and social or guild, inside)
    end
end

-- ---------------------------------------------------------------- lifecycle

local GetInfoText = (C_GuildInfo and C_GuildInfo.GetInfoText) or GetGuildInfoText
local configReloadPending = false
-- A rejected password (or a ban) stops the automatic joins until Guild Info changes or /reload.
local joinBlocked, lastJoinTry, lastPasswordTry = false, -math.huge, {}
local joinedNotice -- channel name the join notice was printed for
local lastRejoin = -math.huge

local function showInChat(name)
    -- During a boss fight the game hides chat text from addons, so the filters cannot hide our lines.
    -- Players who untick the channels to keep them out of sight there can tell us to leave them so.
    -- ponytail: if the client then refuses to send to them, the player ticks them again
    if db and db.untickChannels then return end
    local frame = DEFAULT_CHAT_FRAME
    name = name or cfg.channel
    if not (name and frame) then return end
    if frame.AddChannel then frame:AddChannel(name) elseif ChatFrame_AddChannel then ChatFrame_AddChannel(frame, name) end
end

local function joinChannel(name)
    name = type(name) == "string" and name or cfg.channel
    lastJoinTry = GetTime()
    note(name == MAIN_CHANNEL and "join(main)" or "join")
    -- like /join: the client attaches the channel to a chat window, and refuses /<number> without one
    local frame = DEFAULT_CHAT_FRAME
    -- the game's own /join uses JoinPermanentChannel (it also remembers the channel); the older call is the fallback
    local join = JoinPermanentChannel or JoinChannelByName
    join(name, cfg.password, frame and frame.GetID and frame:GetID() or 1)
    showInChat(name)
end

local lastMainTry, lastBackupTry, mainNotice = -math.huge, -math.huge, nil
-- A join the server undoes shows everyone "joined, left" each time, so failed joins back off:
-- first delay, doubled after every failure, at most 5 minutes. Success resets it.
local backupFails, mainFails, inactiveFails = 0, 0, 0
local function retryDelay(first, fails) return math.min(300, first * 2 ^ fails) end
local function joinMain(force)
    if not cfg.channel or mainId() or cfg.channel:lower() == MAIN_CHANNEL:lower() then return end
    if not force and GetTime() - lastMainTry < retryDelay(30, mainFails) then return end
    lastMainTry, mainFails = GetTime(), mainFails + 1
    joinChannel(MAIN_CHANNEL)
end

local joinDeclined = false -- Cancel on the Join button: ask again after /reload
StaticPopupDialogs.THREECROWNSGUILD_JOIN = {
    text = "ThreeCrownsGuild could not join the shared chat channel by itself. Join it now?",
    button1 = "Join", button2 = CANCEL or "Cancel",
    timeout = 0, whileDead = 1, hideOnEscape = 1,
    OnAccept = function()
        joinChannel()
        joinMain(true)
        C_Timer.After(3, function()
            if cfg.channel and not (chanId() or mainId()) then
                debugPrint(("Joining failed. Server answer: %s. Type /tc status for details."):format(stats.lastNotice))
            end
        end)
    end,
    OnCancel = function() joinDeclined = true end,
}

local function blockJoin()
    if joinBlocked or chanId() or mainId() then return end
    joinBlocked = true
    print(GREEN .. "[TCG]|r Could not join the shared channel: wrong password or banned. "
        .. "Ask an officer to check Guild Info, then /reload.")
end

local function reloadConfig()
    if not GetInfoText then return end
    if InCombatLockdown() or chatLocked() then
        configReloadPending = true
        return
    end
    local info = GetInfoText()
    configReloadPending = secret(info)
    if configReloadPending then return end
    local c = parseConfig(info)
    if cfg.channel and (c.channel ~= cfg.channel) and chanId() then note("leave(config)"); LeaveChannelByName(cfg.channel) end
    if c.channel ~= cfg.channel then rosterCache, rosterAt = {}, -math.huge end
    if c.channel ~= cfg.channel or c.password ~= cfg.password then
        joinBlocked, lastPasswordTry, backupFails, mainFails, inactiveFails = false, {}, 0, 0, 0
    end
    cfg = c
    if db and c.channel then db.lastChannel = c.channel end -- hides the Guild Info channel before Guild Info loads next time
end

-- When the lock ends after at least 30 s, refresh who is online, then ask one player what we missed.
local lockSince
local function trackLockdown()
    if chatLocked() then lockSince = lockSince or GetTime(); return end
    if not lockSince then return end
    local seconds = GetTime() - lockSince
    lockSince = nil
    if seconds < 30 or not myTag() then return end
    lastQuery = 0
    requestWho() -- the answers (kind R) bring the players back into our list, with their versions
    C_Timer.After(8, function() requestCatchUp(seconds + 10) end)
end

local function tick()
    if configReloadPending then reloadConfig() end
    trackLockdown()
    local now = GetTime()
    for name, notice in pairs(whisperNotices) do
        if notice.expires <= now then whisperNotices[name] = nil end
    end
    for name, retryAt in pairs(whisperRetryAt) do
        if retryAt <= now then whisperRetryAt[name] = nil end
    end
    for sender, part in pairs(guildParts) do
        if GetTime() - part.time > 10 then guildParts[sender] = nil end
    end
    for sender, part in pairs(channelParts) do
        if GetTime() - part.time > 10 then channelParts[sender] = nil end
    end
    for name, p in pairs(peers) do
        if GetTime() - p.seen > EXPIRE then peers[name] = nil end
    end
    if cfg.channel and myTag() and GetTime() >= joinAt then
        local id = chanId()
        if id and not joinBlocked and not channelActive() then
            -- a rejoin that does not help is shown to everyone, so wait 1, 2, 4 ... at most 5 minutes
            if GetTime() - lastRejoin >= retryDelay(60, inactiveFails) then
                lastRejoin, stats.rejoins, inactiveFails = GetTime(), stats.rejoins + 1, inactiveFails + 1
                debugPrint("The main channel is inactive. Joining it again...")
                note("leave(inactive)")
                LeaveChannelByName(cfg.channel)
                C_Timer.After(2, joinChannel)
            end
            return ThreeCrownsGuild_Refresh()
        end
        if id and joinedNotice ~= cfg.channel then
            joinedNotice, channelCheck = cfg.channel, nil
            debugPrint(("Joined main channel (/%d)."):format(id))
            -- The client refuses /<number> for a channel in no chat window, so keep it in one;
            -- hideChannel keeps its messages out of sight. Older versions removed it everywhere.
            showInChat()
        end
        if id then
            backupFails, inactiveFails = 0, 0
            joinBlocked = false
            if StaticPopup_Hide then StaticPopup_Hide("THREECROWNSGUILD_JOIN") end
        end
        if mainId() then
            mainFails = 0
            if mainNotice ~= MAIN_CHANNEL then
                mainNotice = MAIN_CHANNEL
                debugPrint(("Joined backup channel (/%d)."):format(mainId()))
                showInChat(MAIN_CHANNEL)
            end
        elseif not joinBlocked then
            joinMain()
        end
        if not chanId() and GetTime() - lastBackupTry >= retryDelay(10, backupFails) then
            if joinBlocked then return ThreeCrownsGuild_Refresh() end
            lastBackupTry, backupFails = GetTime(), backupFails + 1
            joinChannel()
            -- Forever can ignore a join without a key press or click, so the player gets a Join button.
            C_Timer.After(5, function()
                if cfg.channel and not (chanId() or mainId()) and not joinBlocked and not joinDeclined then
                    StaticPopup_Show("THREECROWNSGUILD_JOIN")
                end
            end)
        end
        if channelIds()[1] and GetTime() - lastAnnounce >= (warmup > 0 and 20 or HEARTBEAT) then
            if lastAnnounce == 0 then requestWho() end
            announce()
        end
    end
    ThreeCrownsGuild_Refresh()
end

-- The client asks for a password when a join has none (its own rejoin at login) or a wrong one.
-- Answer once with the Guild Info password; if that fails too, the prompt stays for the player.
if StaticPopup_Show and StaticPopup_Hide and hooksecurefunc then
    hooksecurefunc("StaticPopup_Show", function(which, channel)
        if which ~= "CHAT_CHANNEL_PASSWORD" or not (cfg.channel and cfg.password) then return end
        local kind = channelKind(channel)
        if not kind then return end
        local last = lastPasswordTry[kind] or -math.huge
        if GetTime() - last < 30 then return blockJoin() end
        if joinBlocked then return end
        lastPasswordTry[kind] = GetTime()
        StaticPopup_Hide(which)
        joinChannel(kind == "main" and MAIN_CHANNEL or cfg.channel)
    end)
end

-- keep the transport channel out of the normal chat frames
local hideChannelNow
-- Join and leave notices can lack the base name, so also match "7. Name", the channel number and,
-- for notices (not chat lines), any argument that names one of our channels.
local lastFilterArgs = "-" -- /tc trace: the last notice we did not recognize, to see how the client sends it
local function hideChannel(ev, _, _, ...)
    local hidden = hideChannelNow(ev, ...)
    if hidden then stats.linesHidden = stats.linesHidden + 1 end
    return hidden
end
-- Before Guild Info loads, the built-in channel and the Guild Info channel from the last session are hidden too.
local function hiddenNames()
    local backup = cfg.channel or (db and db.lastChannel)
    return MAIN_CHANNEL:lower(), type(backup) == "string" and backup ~= "" and backup:lower() or nil
end
local function isOurs(name)
    if secret(name) or type(name) ~= "string" then return false end
    local main, backup = hiddenNames()
    name = name:lower()
    return name == main or name == backup
end
function hideChannelNow(ev, ...)
    if db and db.debug == true then return false end
    local full, number, base = select(4, ...), select(8, ...), select(9, ...)
    if isOurs(base) then return true end
    if type(full) == "string" and not secret(full) and isOurs((full:gsub("^%d+%.%s*", ""))) then return true end
    if type(number) == "number" and not secret(number) and number > 0 and (number == chanId() or number == mainId()) then return true end
    if ev ~= "CHAT_MSG_CHANNEL" then
        local main, backup = hiddenNames()
        local parts = {}
        for n = 1, 9 do
            local v = select(n, ...)
            if type(v) == "string" and not secret(v) then
                local text = v:lower()
                if text:find(main, 1, true) or (backup and text:find(backup, 1, true)) then return true end
            end
            parts[n] = secret(v) and "?" or tostring(v)
        end
        lastFilterArgs = ev:gsub("^CHAT_MSG_", "") .. ":" .. table.concat(parts, "|")
    end
    return false
end
-- Never replace a chat window's methods or edit its channels from a timer: that taints the game's
-- chat code, which then fails on every message it may not read.
local AddMessageEventFilter = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
for _, ev in ipairs({ "CHAT_MSG_CHANNEL", "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_JOIN", "CHAT_MSG_CHANNEL_LEAVE" }) do
    AddMessageEventFilter(ev, function(...) return hideChannel(ev, ...) end)
end
if ERR_CHAT_PLAYER_NOT_FOUND_S then
    local before, after = ERR_CHAT_PLAYER_NOT_FOUND_S:match("^(.-)%%s(.*)$")
    if not before then before, after = ERR_CHAT_PLAYER_NOT_FOUND_S:match("^(.-)%%1%$s(.*)$") end
    if before then
        local pattern = "^" .. before:gsub("(%W)", "%%%1") .. "(.+)" .. after:gsub("(%W)", "%%%1") .. "$"
        AddMessageEventFilter("CHAT_MSG_SYSTEM", function(_, _, text)
            if secret(text) or type(text) ~= "string" then return end
            local target = text:match(pattern)
            local name = target and chatName(target):lower()
            local notice = name and whisperNotices[name]
            local now = GetTime()
            if notice and notice.background and notice.expires > now then
                whisperRetryAt[name] = now + WHISPER_RETRY_DELAY
                return true
            end
        end)
    end
end

-- TBC: any key press or mouse click is player input, so an active player announces with one
-- channel message (the transport that works for chat) instead of a whisper per channel member.
-- Forever keeps whispering presence and only uses the first input after joining for the channel check.
local lastCheckTry = -math.huge
local function onPlayerInput()
    if InCombatLockdown() or GetTime() < joinAt or not (channelIds()[1] and myTag()) then return end
    local now = GetTime()
    local due = isTBC and now - lastAnnounce >= (warmup > 0 and 20 or HEARTBEAT)
    if due or (not channelCheck and now - lastCheckTry >= 5) then
        lastCheckTry = now
        pcall(chatInput, announce)
    end
end

local function setupInput()
    local input = CreateFrame("Frame", nil, UIParent)
    input:EnableKeyboard(true)
    input:SetPropagateKeyboardInput(true) -- never swallow keys meant for the game
    input:SetScript("OnKeyDown", onPlayerInput)
    WorldFrame:HookScript("OnMouseDown", onPlayerInput)
end

StaticPopupDialogs.THREECROWNSGUILD_SYNC_RESET = {
    text = "ThreeCrownsGuild turned off automatic guild chat forwarding for your account.\n\n"
        .. "Type /tcg to open shared chat, or /tcg Hello! to send a message to connected guilds.\n\n"
        .. "Type /tcg sync on to forward your /g messages automatically.\n"
        .. "Type /tcg help for more chat commands.",
    button1 = OKAY or "OK", timeout = 0, whileDead = 1, hideOnEscape = 1,
}

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_LOGOUT", "GUILD_ROSTER_UPDATE", "PLAYER_GUILD_UPDATE",
    "ZONE_CHANGED_NEW_AREA", "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_ADDON", "CHAT_MSG_CHANNEL", "CHAT_MSG_GUILD", "ADDON_LOADED" }) do ev:RegisterEvent(e) end
ev:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_CHANNEL" then
        local text, sender = ...
        local number, channel = select(8, ...)
        if secret(text) or secret(sender) or secret(channel) or secret(number) then
            stats.channelSecret = stats.channelSecret + 1
            return
        end
        stats.lastChannel = tostring(number) .. ":" .. tostring(channel)
        local kind = channelKind(channel)
        if not kind then -- the base name can differ from the configured one on some clients, so the number also counts
            if number and number == chanId() then kind = "backup" elseif number and number == mainId() then kind = "main" end
        end
        if kind then
            local field = kind == "main" and "mainRx" or "channelRx"
            stats[field] = stats[field] + 1
            receiveChannelPacket(text, sender)
        end
    elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
        local notice, channel = ..., select(9, ...)
        if secret(notice) or secret(channel) or not (cfg.channel and channel) then return end
        -- the chat filter hides these, so /tc status shows the last one (for example MUTED or NOT_MEMBER)
        local kind = channelKind(channel)
        if kind then stats.lastNotice = tostring(notice); note((kind == "main" and "main:" or "") .. tostring(notice)) end
        -- only an answer to our own join counts: the client's login rejoin has no password
        if (notice == "WRONG_PASSWORD" or notice == "BANNED") and kind
            and GetTime() - lastJoinTry < 10 then blockJoin() end
    elseif event == "CHAT_MSG_GUILD" then
        local msg, sender = ...
        onGuildChat(msg, sender, (select(12, ...)))
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, text, dist, sender = ...
        if secret(text) or secret(sender) then return end
        if prefix == PFX and dist == "CHANNEL" then onAddonMsg(text, sender) end
        if prefix == PFX and dist == "WHISPER" then
            local kind, tag = strsplit("#", text, 3)
            local configured = false
            for _, guild in ipairs(cfg.guilds) do if guild.tag == tag then configured = true; break end end
            stats.recv = stats.recv + 1
            if not configured then stats.noConfig = stats.noConfig + 1 end
            -- The channel roster the client gives us is incomplete, so it is not used as a filter:
            -- a configured guild tag and a known presence kind are enough.
            if configured and (kind == "P" or kind == "R" or kind == "Q" or kind == "X" or kind == "H" or kind == "h" or kind == "f" or kind == "k") then
                onAddonMsg(text, sender)
            end
        end
    elseif event == "ADDON_LOADED" then -- the guild window can load after us
        local name = ...
        if name == "Blizzard_Communities" or name == "Blizzard_GuildUI" then pcall(scan) end
    elseif event == "PLAYER_LOGIN" then
        GuildFriendsDB = GuildFriendsDB or {}
        db = GuildFriendsDB
        RegisterPrefix(PFX)
        trace.start = GetTime()
        if db.tag == nil then db.tag = true end
        if db.echo == nil then db.echo = true end
        local syncReset = not db.syncDefaultOffApplied and db.sync == true
        if not db.syncDefaultOffApplied or db.sync == nil then db.sync = false end
        db.syncDefaultOffApplied = true
        if db.lfm == nil then db.lfm = true end
        if db.surname == nil then db.surname = true end
        if db.minimapButton == nil then db.minimapButton = true end
        if db.untickChannels == nil then db.untickChannels = true end
        db.history = db.history or {}
        db.nicks = db.nicks or {}
        db.favoriteDungeons = db.favoriteDungeons or {}
        if addon then addon.db = db; db.positions = db.positions or {} end -- Skin.lua and Settings.lua read these
        joinAt = GetTime() + JOIN_DELAY -- let General/Trade take their channel numbers first
        if IsInGuild() then (C_GuildInfo and C_GuildInfo.GuildRoster or GuildRoster)() end
        C_Timer.NewTicker(3, tick)
        pcall(setupInput)
        pcall(scan) -- a problem with Blizzard's guild window must never stop the rest
        if addon and addon.RefreshMinimap then pcall(addon.RefreshMinimap) end
        if _G.FriendsFrame then pcall(FriendsFrame.HookScript, FriendsFrame, "OnShow", scan) end -- old Guild tab is built late
        local syncStatus = (SYNC_LOCKED or db.sync) and (GREEN .. "on") or "|cffff6060off"
        print(GREEN .. "[TCG]|r Sync " .. syncStatus .. "|r. /tcg help for chat. /tc help for LFM.")
        if syncReset and not SYNC_LOCKED then StaticPopup_Show("THREECROWNSGUILD_SYNC_RESET") end
    elseif event == "PLAYER_LOGOUT" then
        send("X")
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if GetTime() - lastAnnounce > 30 then announce() end
    else -- GUILD_ROSTER_UPDATE / PLAYER_GUILD_UPDATE
        reloadConfig()
        ThreeCrownsGuild_Refresh()
    end
end)

SLASH_THREECROWNSGUILD1 = "/tcg"
-- These /tc commands also work with /tcg.
local TOOLS = { who = true, status = true, roster = true, lfm = true, versions = true, blocked = true }
SlashCmdList.THREECROWNSGUILD = function(msg)
    msg = strtrim(msg)
    local command = msg:lower()
    local key, val = command:match("^(%a+)%s+(%a+)$")
    if SYNC_LOCKED and key == "sync" and (val == "on" or val == "off") then
        print(GREEN .. "[TCG]|r " .. SYNC_LOCKED_TEXT)
    elseif (key == "tag" or key == "echo" or key == "surname" or key == "sync") and (val == "on" or val == "off") then
        db[key] = (val == "on")
        if key == "surname" then ThreeCrownsGuild_Refresh(); refreshChat() end
        print(GREEN .. "[TCG]|r " .. key .. " " .. val)
    elseif command == "settings" then
        addon.OpenSettings()
    elseif command == "window" or command:match("^window%s") then
        local arg = command:match("^window%s+(%S+)")
        local n = tonumber(arg)
        if arg == "default" then setChatWindow(nil) elseif n and chatWindowName(n) then setChatWindow(n) end
        if arg and (arg == "default" or n and chatWindowName(n)) then
            print(GREEN .. "[TCG]|r Chat is printed in: "
                .. (db.chatWindow and chatWindowName(db.chatWindow) or "the default chat window"))
        else
            print(GREEN .. "[TCG]|r Chat windows (use /tcg window <number> or /tcg window default):")
            for i = 1, NUM_CHAT_WINDOWS do
                local name = chatWindowName(i)
                if name then print(("%d %s%s"):format(i, name, db.chatWindow == i and " (selected)" or "")) end
            end
        end
    elseif command == "help" then
        print(GREEN .. "[TCG]|r /tcg opens or closes shared chat. /tcg <message> sends a message.")
        print(SYNC_LOCKED and SYNC_LOCKED_TEXT
            or "/tcg sync on enables guild chat forwarding. /tcg sync off disables it.")
        print("Use /tcg tag, echo, or surname with on or off to change chat display settings.")
        print("/tcg settings opens the settings tab.")
        print("/tcg window lists your chat windows for echoed chat. /tcg who, status, roster, versions, and lfm work as /tc does.")
    elseif TOOLS[command] or command:match("^lfm%s") or command == "share on" or command == "share off" then
        SlashCmdList.THREECROWNSGUILDTOOLS(msg)
    elseif msg == "" then
        chatInput(toggle)
    else
        chatInput(sendChat, msg)
    end
end

SLASH_THREECROWNSGUILDCRAFT1 = "/tcgcraft"
SlashCmdList.THREECROWNSGUILDCRAFT = function(msg) chatInput(craftQuery, msg) end

SLASH_THREECROWNSGUILDTOOLS1 = "/tc"
SlashCmdList.THREECROWNSGUILDTOOLS = function(msg)
    msg = strtrim(msg)
    local command = msg:lower()
    local key, val = command:match("^(%a+)%s+(%a+)$")
    if key == "lfm" and (val == "on" or val == "off") then
        db.lfm = val == "on"
        print(GREEN .. "[TCG]|r lfm " .. val)
    elseif command == "settings" then
        addon.OpenSettings()
    elseif command == "lfm" then
        openLFM()
    elseif command:match("^lfm ") then
        local tank, healer, dps = missingRoles()
        chatInput(sendLFM, msg:sub(5), tank, healer, dps)
    elseif command == "who" then
        lastQuery = 0; chatInput(requestWho)
    elseif command == "recipes" then
        if addon.RecipeStatus then addon.RecipeStatus() end
    elseif key == "share" and (val == "on" or val == "off") then
        if addon and addon.ShareStats then addon.ShareStats(val == "on") end
    elseif command == "status" then
        local n = 0
        for _ in pairs(peers) do n = n + 1 end
        local members = 0
        for _ in pairs(rosterCache) do members = members + 1 end
        print(("%s[TCG]|r channel=%s joined=%s guildTag=%s peers=%d lastSend=%s rx P/Q/R/C/G=%d/%d/%d/%d/%d"
            .. " channelEcho=%d whispers out/in=%d/%d dropped(unknown guild)=%d roster=%d"):format(
            GREEN, tostring(cfg.channel), tostring(chanId()), tostring(myTag()), n, lastResult,
            rx.P or 0, rx.Q or 0, rx.R or 0, rx.C or 0, rx.G or 0, stats.channelEcho, stats.sent, stats.recv, stats.noConfig, members))
        print(("%s[TCG]|r channel events ours/secret=%d/%d last=%s lfm=%d notice=%s active=%s rejoins=%d"):format(
            GREEN, stats.channelRx, stats.channelSecret, stats.lastChannel, rx.L or 0, stats.lastNotice,
            tostring(channelActive()), stats.rejoins))
        print(("%s[TCG]|r backup channel (Threecrownsgchat2)=%s backupRx=%d (the main channel is the one from Guild Info)"
            .. " blocked by the game: hidden events=%d, sends=%d"):format(
            GREEN, tostring(mainId()), stats.mainRx, stats.channelSecret, stats.locked))
    elseif command == "blocked" then
        local ok, _, kind = pcall(IsInInstance)
        print(("%s[TCG]|r chat lockdown now=%s, instance=%s | channel events the game hid from us=%d | sends the game blocked=%d"
            .. " | lines we hid=%d"):format(GREEN, tostring(chatLocked() and true or false),
            tostring(ok and kind or "?"), stats.channelSecret, stats.locked, stats.linesHidden))
    elseif command == "versions" then
        local list = {}
        for name, p in pairs(peers) do list[#list + 1] = ("%s %s"):format(name, p.version and ("v" .. p.version) or "unknown (old?)") end
        table.sort(list)
        print(("%s[TCG]|r versions: you v%s%s"):format(GREEN, myVersion(), list[1] and (", " .. table.concat(list, ", ")) or ""))
    elseif command == "trace" then
        print(GREEN .. "[TCG]|r trace: " .. (trace[1] and table.concat(trace, " ") or "-"))
        print(GREEN .. "[TCG]|r last notice not hidden: " .. lastFilterArgs)
    elseif command == "roster" then
        local names = {}
        for name in pairs(rosterCache) do names[#names + 1] = name end
        table.sort(names)
        print(("%s[TCG]|r channel members (%d): %s"):format(GREEN, #names, table.concat(names, ", ")))
    elseif command == "help" then
        print(GREEN .. "[TCG]|r /tc who refreshes the roster.")
        print("/tc lfm opens group finder. Use /tc lfm <dungeon> to send a request or /tc lfm on or off for notices.")
        print("/tc status, /tc roster, /tc versions and /tc blocked show diagnostics. Use /tcg help for chat commands.")
        print("/tc recipes shows your recipe lists and the ones guildmates shared.")
        print("/tc share on or off controls sharing your stats with your guild (the Stats tab).")
        print("/tcgcraft <item> asks every guild who can craft it. Shift-click an item to search for it.")
    elseif key == "debug" and (val == "on" or val == "off") then
        db.debug = val == "on"
        if addon and addon.RefreshSettings then addon.RefreshSettings() end
        print(GREEN .. "[TCG]|r debug " .. val .. (db.debug and ": debug text, the shared channel and its messages now show in chat." or "."))
    elseif key == "sync" or key == "tag" or key == "echo" or key == "surname" then
        SlashCmdList.THREECROWNSGUILD(msg)
    else
        print(GREEN .. "[TCG]|r See /tc help for LFM or /tcg help for chat.")
    end
end

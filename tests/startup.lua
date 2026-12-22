-- Run from the addon directory: lua tests/startup.lua
local compile = loadstring or load
local file = assert(io.open("ThreeCrownsGuild.lua", "r"))
local source = file:read("*a")
file:close()
-- Most checks run unlocked, so the rollback path stays tested. The lock is checked at the end.
local unlocked, found = source:gsub("local SYNC_LOCKED = %a+", "local SYNC_LOCKED = false")
assert(found == 1, "SYNC_LOCKED switch not found")
local lockedSource = source:gsub("local SYNC_LOCKED = %a+", "local SYNC_LOCKED = true")

for _, client in ipairs({ "forever", "tbc" }) do
    local filters, frames, output, sent, whispers, popups = {}, {}, {}, {}, {}, {}
    local roster = { client == "forever" and "Anna Andersson-Forever" or "Anna-Realm", "Bob-Realm" }
    local selected = 1
    local ticker, addedChannel, channelActive = nil, nil, nil
    local hardwareInput, blockedCalls = false, 0
    local time, channelID, mainChannelID = 0, 0, 0
    local inCombat, chatLocked, guildInfoReads = false, false, 0
    local env = setmetatable({ date = os.date, time = os.time }, { __index = _G })
    env._G = env
    env.GetBuildInfo = function() return "", "", "", client == "forever" and 16001 or 20506 end
    env.SlashCmdList = {}
    env.OKAY = client == "forever" and "Okay" or nil
    env.StaticPopupDialogs = {}
    local hiddenPopups, joinPopups = 0, 0
    env.StaticPopup_Show = function(key)
        if key == "THREECROWNSGUILD_JOIN" then
            joinPopups = joinPopups + 1
        elseif key ~= "CHAT_CHANNEL_PASSWORD" then popups[#popups + 1] = assert(env.StaticPopupDialogs[key]) end
    end
    env.StaticPopup_Hide = function(key) if key == "CHAT_CHANNEL_PASSWORD" then hiddenPopups = hiddenPopups + 1 end end
    env.ERR_CHAT_PLAYER_NOT_FOUND_S = "No player named '%s' is currently playing."
    env.strtrim = function(text) return text:match("^%s*(.-)%s*$") end
    env.print = function(text) output[#output + 1] = text end
    env.GetTime = function() return time end
    env.IsInGuild = function() return false end
    env.GetGuildInfo = function() return "Test Guild" end
    local guildInfo = "TCGc:TestChannel:pw\nTCGp:Test Guild:G1"
    local function getInfoText()
        assert(not inCombat and not chatLocked, "Read protected Guild Info during lockdown")
        guildInfoReads = guildInfoReads + 1
        return guildInfo
    end
    if client == "forever" then
        env.C_GuildInfo = { GetInfoText = getInfoText }
        env.GetGuildInfoText = function() error("Called deprecated Guild Info API on Forever") end
    else
        env.GetGuildInfoText = getInfoText
    end
    env.GetChannelName = function(name)
        if name == "Threecrownsgchat2" then return mainChannelID end
        return channelID
    end
    env.GetNumDisplayChannels = function() return 3 end
    env.GetChannelDisplayInfo = function(index)
        if index == 3 then return "TestChannel", false, false, 5, #roster, channelActive end
        return "OtherChannel", false, false, index, 1
    end
    env.GetSelectedDisplayChannel = function() return selected end
    env.SetSelectedDisplayChannel = function(index) selected = index end
    env.UnitName = function() return "Anna" end
    if client == "forever" then env.GetUnitName = function() return "Anna Andersson" end end
    env.UnitGUID = function() return "own-guid" end
    env.UnitClass = function() return "Mage", "MAGE" end
    env.UnitLevel = function() return 70 end
    env.GetRealZoneText = function() return "Test Zone" end
    env.RAID_CLASS_COLORS = {}
    env.DEFAULT_CHAT_FRAME = { AddMessage = function() end }
    env.Ambiguate = function(name) return ((name or ""):gsub("%-.*", "")) end
    env.strsplit = function(separator, text, limit)
        local parts = {}
        while #parts < limit - 1 do
            local at = text:find(separator, 1, true)
            if not at then break end
            parts[#parts + 1], text = text:sub(1, at - 1), text:sub(at + 1)
        end
        parts[#parts + 1] = text
        return unpack(parts)
    end
    local joins, mainJoins, sentTo = {}, 0, {}
    env.JoinChannelByName = function(channel, password, frameID)
        assert(frameID, "JoinChannelByName needs a chat window like /join")
        if channel == "Threecrownsgchat2" then mainJoins = mainJoins + 1; return end
        joins[#joins + 1] = { channel = channel, password = password }
    end
    local leaves = 0
    env.LeaveChannelByName = function() leaves = leaves + 1 end
    env.UIParent, env.InCombatLockdown = {}, function() return inCombat end
    local worldClick
    env.WorldFrame = { HookScript = function(_, name, handler) if name == "OnMouseDown" then worldClick = handler end end }
    env.tinsert, env.tremove = table.insert, table.remove
    env.C_Timer = { NewTicker = function(_, callback) ticker = callback end,
        After = function(_, callback) callback() end }
    env.NUM_CHAT_WINDOWS = 1
    env.ChatFrame1 = {}
    env.C_ChatInfo = {
        RegisterAddonMessagePrefix = function() end,
        InChatMessagingLockdown = function() return chatLocked end,
        GetChannelRosterInfo = function(index, member)
            assert(index == 3, "Roster uses display index, not chat channel number")
            return roster[member]
        end,
        SendAddonMessage = function(prefix, message, distribution, target)
            local validTarget = client == "forever" and (target == "Bob Realm" or target == "Fred Realm") or client == "tbc"
                and (target == "Bob-Realm" or target == "Carl-Realm" or target == "Fred-Realm")
            assert(prefix == "GF1" and distribution == "WHISPER" and validTarget)
            whispers[#whispers + 1] = message
            return 0
        end,
    }
    env.CreateFrame = function()
        local frame = { events = {} }
        function frame:RegisterEvent(event) self.events[event] = true end
        function frame:SetScript(name, handler) self.handler = handler; self.scripts = self.scripts or {}; self.scripts[name] = handler end
        function frame:EnableKeyboard() end
        function frame:SetPropagateKeyboardInput() end
        frames[#frames + 1] = frame
        return frame
    end
    local registerFilter = function(event, callback) filters[event] = callback end
    local function sendChatMessage(message, distribution, language, target)
        if not hardwareInput then
            blockedCalls = blockedCalls + 1
            error("Protected channel send outside player input")
        end
        if distribution == "GUILD" or distribution == "WHISPER" then return end
        assert(distribution == "CHANNEL" and language == nil and (target == 5 or target == 6) and #message <= 254)
        sentTo[#sentTo + 1] = target
        assert(message:match(client == "forever" and "^GF1[@+%-][%w+/=]+$" or "^GF1#"))
        sent[#sent + 1] = message
    end
    if client == "forever" then
        env.ChatFrameUtil = { AddMessageEventFilter = registerFilter }
        env.DEFAULT_CHAT_FRAME.AddChannel = function(_, channel) addedChannel = channel end
        env.C_ChatInfo.SendChatMessage = sendChatMessage
        local encoded, count = {}, 0
        env.C_EncodingUtil = {
            EncodeBase64 = function(payload)
                count = count + 1
                -- Stand in for the client codec while preserving Base64's length and safe alphabet.
                local token = ("%04d"):format(count) .. ("A"):rep(math.ceil(#payload / 3) * 4 - 4)
                encoded[token] = payload
                return token
            end,
            DecodeBase64 = function(token) return encoded[token] end,
        }
    else
        env.ChatFrame_AddMessageEventFilter = registerFilter
        env.ChatFrame_AddChannel = function(_, channel) addedChannel = channel end
        env.SendChatMessage = sendChatMessage
    end
    env.hooksecurefunc = function(target, key, callback)
        if type(target) == "string" then callback, key, target = key, target, env end
        local original = assert(target[key])
        target[key] = function(...)
            local result = original(...)
            callback(...)
            return result
        end
    end
    local chunk = assert(compile(unlocked))
    setfenv(chunk, env)
    local addon = {}
    for _, name in ipairs({ "Skin.lua", "Settings.lua", "Minimap.lua" }) do
        local shared = assert(loadfile(name))
        setfenv(shared, env)
        shared("ThreeCrownsGuild", addon)
    end
    chunk("ThreeCrownsGuild", addon)
    assert(env.SLASH_THREECROWNSGUILD1 == "/tcg" and env.SLASH_THREECROWNSGUILDTOOLS1 == "/tc", client)
    assert(type(env.SlashCmdList.THREECROWNSGUILD) == "function", client)
    assert(filters.CHAT_MSG_CHANNEL and filters.CHAT_MSG_CHANNEL_NOTICE, client)
    -- before Guild Info loads, the built-in backup channel is hidden already
    assert(filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "6. Threecrownsgchat2"), client .. ": built-in backup channel shown before Guild Info")
    assert(not filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "2. Trade"), client .. ": hid another channel before Guild Info")
    local frame = frames[#frames]
    assert(frame.events.PLAYER_LOGIN and frame.events.CHAT_MSG_CHANNEL and frame.events.CHAT_MSG_GUILD, client)
    frame.handler(frame, "PLAYER_LOGIN")
    assert(#output == 1 and output[1]:find("/tcg help", 1, true), client .. ": missing login hint")
    assert(env.GuildFriendsDB.sync == false and output[1]:find("Sync |cffff6060off|r", 1, true),
        client .. ": sync should default to off")
    assert(#popups == 0, client .. ": new accounts should not receive the reset popup")
    env.SlashCmdList.THREECROWNSGUILD("sync off")
    assert(env.GuildFriendsDB.sync == false, client)
    env.SlashCmdList.THREECROWNSGUILD("sync on")
    assert(env.GuildFriendsDB.sync == true, client)
    env.SlashCmdList.THREECROWNSGUILDTOOLS("status")
    assert(#output == 6 and output[4]:find("guildTag=") and output[5]:find("channel events ours/secret=0/0", 1, true), client)
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    assert(guildInfoReads == 1, client)
    assert(env.GuildFriendsDB.lastChannel == "TestChannel", client .. ": the backup channel was not remembered for the next login")
    inCombat = true
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    ticker()
    inCombat, chatLocked = false, true
    frame.handler(frame, "PLAYER_GUILD_UPDATE")
    ticker()
    assert(guildInfoReads == 1 and filters.CHAT_MSG_CHANNEL(nil, nil,
        nil, nil, nil, nil, nil, nil, nil, nil, "TestChannel"), client .. ": lockdown lost the last config")
    -- join notices carry the channel only as "5. Name" or as a number
    assert(filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "5. TestChannel"), client .. ": join notice with a numbered name was shown")
    assert(filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "6. Threecrownsgchat2"), client .. ": built-in backup channel join notice was shown")
    assert(not filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "2. Trade"), client .. ": hid a join notice of another channel")
    -- a notice that names our channel in any argument is hidden; a chat line that only mentions it is not
    assert(filters.CHAT_MSG_CHANNEL_LEAVE(nil, nil, "Bob left TestChannel"), client .. ": notice naming the channel in its text was shown")
    assert(not filters.CHAT_MSG_CHANNEL(nil, nil, "talk about TestChannel", "Bob", "", "2. Trade"), client .. ": hid a chat line that only mentions the channel")
    assert(not filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "9. Other"), client .. ": hid a join notice of another channel")
    local savedID = channelID
    channelID = 5
    assert(filters.CHAT_MSG_CHANNEL_JOIN(nil, nil, "", "Bob", "", "", "", "", "", 5), client .. ": join notice with only the channel number was shown")
    channelID = savedID
    env.SlashCmdList.THREECROWNSGUILDTOOLS("debug on")
    assert(not filters.CHAT_MSG_CHANNEL(nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, "TestChannel"),
        client .. ": /tc debug on still hides the channel")
    assert(addon.GetSetting("debug") == true, client .. ": /tc debug on did not set the debug text setting")
    env.SlashCmdList.THREECROWNSGUILDTOOLS("debug off")
    assert(addon.GetSetting("debug") == false, client .. ": debug text is not off after /tc debug off")
    output[#output], output[#output - 1], output[#output - 2] = nil, nil, nil
    chatLocked = false
    time = 20
    ticker()
    assert(guildInfoReads == 2, client .. ": deferred config was not applied")
    -- login join: waits for the join delay, uses the configured channel and password, retries until it works
    assert(joinPopups > 0, client .. ": no Join button after a join that did not work")
    env.StaticPopupDialogs.THREECROWNSGUILD_JOIN.OnAccept()
    assert(#joins == 2, client .. ": the Join button did not join")
    table.remove(joins)
    assert(#joins == 1 and joins[1].channel == "TestChannel" and joins[1].password == "pw",
        client .. ": did not join the configured channel with its password exactly once after the delay")
    time = 30
    ticker()
    assert(#joins == 1, client .. ": a failed join was retried too soon")
    time = 40 -- the retry delay doubles after each failure
    ticker()
    assert(#joins == 2 and joins[2].channel == "TestChannel" and joins[2].password == "pw",
        client .. ": a failed join was not retried with the password")
    env.GetGuildInfo = function() return "Other Guild" end
    time = 40
    ticker()
    assert(#joins == 2, client .. ": joined while not in a configured guild")
    env.GetGuildInfo = function() return "Test Guild" end
    guildInfo = "TCGc:ColonChannel:pa:ss\nTCGp:Test Guild:G1"
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    time = 50
    ticker()
    assert(#joins == 3 and joins[3].channel == "ColonChannel" and joins[3].password == "pa:ss",
        client .. ": a changed channel or a password with a colon was not joined correctly")
    guildInfo = "TCGc:TestChannel:pw\nTCGp:Test Guild:G1"
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    -- the client's own password prompt for our channel is answered once; a second prompt is left to the player
    time = 60
    env.StaticPopup_Show("CHAT_CHANNEL_PASSWORD", "Otherchannel")
    assert(hiddenPopups == 0 and #joins == 3, client .. ": answered a prompt for another channel")
    env.StaticPopup_Show("CHAT_CHANNEL_PASSWORD", "Testchannel")
    assert(hiddenPopups == 1 and #joins == 4 and joins[4].channel == "TestChannel" and joins[4].password == "pw",
        client .. ": the password prompt was not answered with the Guild Info password")
    time = 70
    env.StaticPopup_Show("CHAT_CHANNEL_PASSWORD", "Testchannel")
    assert(hiddenPopups == 1 and #joins == 4, client .. ": a refused password was retried in a loop")
    ticker()
    assert(#joins == 4, client .. ": the tick kept joining with a refused password")
    local function notice(kind)
        frame.handler(frame, "CHAT_MSG_CHANNEL_NOTICE", kind, nil, nil, nil, nil, nil, nil, nil, "TestChannel")
    end
    guildInfo = "TCGc:TestChannel:new\nTCGp:Test Guild:G1"
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    ticker()
    assert(#joins == 5 and joins[5].password == "new", client .. ": a corrected password was not tried")
    notice("WRONG_PASSWORD")
    ticker()
    assert(#joins == 5, client .. ": a wrong password notice did not stop the joins")
    guildInfo = "TCGc:TestChannel:pw\nTCGp:Test Guild:G1"
    frame.handler(frame, "GUILD_ROSTER_UPDATE")
    time = 100
    notice("WRONG_PASSWORD") -- not an answer to our join
    ticker()
    assert(#joins == 6, client .. ": a stray notice blocked the join")
    time = 70
    channelID = 5
    -- a listed channel the server never confirmed is left and joined again, at most once a minute
    channelActive = false
    ticker()
    assert(leaves == 1 and #joins == 7 and joins[7].password == "pw", client .. ": an inactive channel was not rejoined")
    ticker()
    assert(leaves == 1 and #joins == 7, client .. ": an inactive channel was rejoined too often")
    -- a rejoin that did not help backs off: 2 minutes after the first, not 1
    time = 130
    ticker()
    assert(leaves == 1 and #joins == 7, client .. ": an inactive rejoin did not back off")
    time = 190
    ticker()
    assert(leaves == 2 and #joins == 8, client .. ": an inactive channel was not rejoined after the backoff")
    channelActive = nil
    hardwareInput = true
    local beforeHelp, firstHelpLine = #sent, #output + 1
    env.SlashCmdList.THREECROWNSGUILD("help")
    local help = table.concat(output, "\n", firstHelpLine)
    assert(help:find("/tcg sync on", 1, true) and help:find("/tcg sync off", 1, true), client .. ": missing sync help")
    assert(#sent == beforeHelp and #env.GuildFriendsDB.history == 0, client .. ": help was sent as shared chat")
    env.SlashCmdList.THREECROWNSGUILDTOOLS("Hello")
    env.SlashCmdList.THREECROWNSGUILD("roster")
    assert(#sent == beforeHelp and env.GuildFriendsDB.sync, client .. ": command prefixes still act as aliases")
    env.SlashCmdList.THREECROWNSGUILD("Hello")
    hardwareInput = false
    local initialSent = #sent
    assert(initialSent == 1 and #env.GuildFriendsDB.history == 1, client)
    local function receive(channel, text, sender)
        frame.handler(frame, "CHAT_MSG_CHANNEL", text, sender or "Bob-Realm", nil, nil, nil, nil, nil, nil, channel)
    end
    if client == "forever" then
        local history = env.GuildFriendsDB.history
        assert(history[1].name == "Anna Andersson")
        receive("TestChannel", sent[1], "Anna Andersson-Forever")
        local incoming = "GF1@" .. env.C_EncodingUtil.EncodeBase64("C#G2#MAGE;Hi")
        receive("OtherChannel", incoming, "Anna-Svensson")
        assert(#history == 1)
        receive("TestChannel", incoming, "Anna-Svensson")
        assert(#history == 2 and history[2].name == "Anna Svensson" and history[2].msg == "Hi",
            "Confused another character with the same first name for the local player")
        local msg = ("Å"):rep(120) .. " |Hitem:123|h[Link]|h"
        hardwareInput = true
        env.C_ChatInfo.SendChatMessage(msg, "GUILD")
        hardwareInput = false
        assert(#sent == initialSent + 3 and sent[2]:sub(1, 4) == "GF1+" and sent[3]:sub(1, 4) == "GF1-")
        receive("TestChannel", sent[3]) -- reject a continuation with no opening fragment
        assert(#history == 2)
        for i = 2, #sent do receive("TestChannel", sent[i]) end
        assert(#history == 2, "Own guild relay was shown on top of the game's guild chat")
        local ownInfo = guildInfo
        guildInfo = "TCGc:TestChannel:pw\nTCGp:Test Guild:G9" -- now the same packets come from another guild
        frame.handler(frame, "GUILD_ROSTER_UPDATE")
        time = time + 5 -- the duplicate filter only drops the same line within 2 s
        for i = 2, #sent do receive("TestChannel", sent[i]) end
        assert(#history == 3 and history[3].msg == msg and history[3].name == "Bob Realm", "Guild sync changed the text")
        guildInfo = ownInfo
        frame.handler(frame, "GUILD_ROSTER_UPDATE")
        time = 80
        ticker()
        assert(#sent == initialSent + 3 and blockedCalls == 0 and #whispers > 0, "Idle Forever presence must whisper")
        env.SlashCmdList.THREECROWNSGUILDTOOLS("status")
        assert(output[#output - 2]:find("lastSend=g=submitted", 1, true) and output[#output - 2]:find("channelEcho=1", 1, true) and output[#output - 1]:find("last=", 1, true),
            "Presence hid the channel result or the channel echo was not counted")
        local joined, checked = 0, 0
        for _, line in ipairs(output) do
            if line:find("Joined main channel", 1, true) then joined = joined + 1 end
            if line:find("Channel check OK", 1, true) then checked = checked + 1 end
        end
        assert(joined == 0 and checked == 0, "Join or channel check text shown without the debug setting")
        -- "Leave the shared channels unticked in chat" is on by default: the addon does not tick them
        assert(env.GuildFriendsDB.untickChannels == true and addedChannel == nil, "The channel was ticked by default")
        -- with the setting off, a join keeps the channel in a chat window
        env.GuildFriendsDB.untickChannels = false
        local joinsBefore = #joins
        env.StaticPopupDialogs.THREECROWNSGUILD_JOIN.OnAccept()
        assert(#joins > joinsBefore and addedChannel, "The joined channel was not kept in a chat window")
        while #joins > joinsBefore do table.remove(joins) end
        env.GuildFriendsDB.untickChannels = true
        local filter = assert(filters.CHAT_MSG_SYSTEM)
        local offline = env.ERR_CHAT_PLAYER_NOT_FOUND_S:format("Bob Realm")
        assert(filter(nil, nil, offline) and filter(nil, nil, offline), "Background whisper notice was shown")
        assert(not filter(nil, nil, env.ERR_CHAT_PLAYER_NOT_FOUND_S:format("Other Player")))
        assert(not filter(nil, nil, "You are now AFK"))
        time = time + 6
        assert(not filter(nil, nil, offline), "An expired notice was hidden")
        local beforeRetry = #whispers
        time = time + 20
        ticker()
        assert(#whispers == beforeRetry, "An unavailable player was whispered during the retry delay")
        time = time + 300
        ticker()
        assert(#whispers > beforeRetry, "Background whispers did not resume after the retry delay")
        assert(filter(nil, nil, offline))
        hardwareInput = true
        env.C_ChatInfo.SendChatMessage("Hello", "WHISPER", nil, "bob-realm")
        hardwareInput = false
        assert(not filter(nil, nil, offline), "A player-initiated whisper error was hidden")
    end
    if client == "tbc" then
        assert(#whispers == 0 and selected == 1, "Chat input must not announce presence")
        local function upvalue(callback, wanted)
            for index = 1, 100 do
                local name, value = debug.getupvalue(callback, index)
                if name == wanted then return value end
                if not name then break end
            end
            error("Missing upvalue " .. wanted)
        end
        local peers = upvalue(upvalue(frame.handler, "onAddonMsg"), "peers")
        local function presence(sender, message)
            frame.handler(frame, "CHAT_MSG_ADDON", "GF1", message or "P#G1#70;MAGE;Test Zone", "WHISPER", sender)
        end
        presence("Stranger-Realm", "P#NotOurs#70;MAGE;Test Zone")
        presence("Bob-Realm", "P#Unknown#70;MAGE;Test Zone")
        assert(not peers.Stranger and not peers.Bob, "Presence accepted outside configured channel/guilds")
        presence("Bob-Realm")
        assert(peers.Bob.level == 70 and peers.Bob.seen == time, "Silent channel member was not discovered")
        assert(#whispers == 1 and whispers[1]:find("^R#G1#"), "New member was not answered directly")
        assert(selected == 1, "Player's channel selection was not restored")
        presence("Bob-Realm")
        assert(#whispers == 1, "A known member triggered another reply")
        time = time + 21
        presence("Bob-Realm", "Q#G1#")
        assert(#whispers == 2 and whispers[2]:find("^R#G1#"), "Who-request was not answered to the requester only")
        presence("Bob-Realm", "C#G1#MAGE;Whisper chat")
        assert(#env.GuildFriendsDB.history == 1, "Whisper transport accepted chat")
        receive("OtherChannel", "GF1#C#G2#MAGE;Wrong channel")
        receive("TestChannel", "Not an addon message")
        assert(#env.GuildFriendsDB.history == 1)
        receive("TestChannel", "GF1#C#G2#MAGE;Reply")
        assert(#env.GuildFriendsDB.history == 2 and env.GuildFriendsDB.history[2].msg == "Reply")
        assert(#sent == initialSent, "Channel input was sent back out")
        time = 80
        ticker()
        assert(#sent == initialSent and blockedCalls == 0, "Timer attempted a protected send")
        assert(#whispers == 4 and whispers[3]:find("^Q#G1#") and whispers[4]:find("^P#G1#"), "Idle heartbeat was not sent")
        for now = 160, 880, 80 do
            time = now
            presence("Bob-Realm")
            ticker()
        end
        assert(peers.Bob and peers.Bob.seen == 880 and #whispers > 3, "Silent member expired after ten minutes")
        selected = 1
        env.ChannelFrame = { IsShown = function() return true end }
        time = 1100
        time = 1200
        ticker()
        assert(selected == 1, "Presence changed the open channel window")
        env.ChannelFrame = nil
        roster = { "Anna-Realm" }
        time = 1600
        ticker()
        assert(not peers.Bob, "Offline member did not expire")
        local beforeEmpty = #whispers
        time = 1900
        ticker()
        assert(#whispers == beforeEmpty, "Presence sent to a player who left the channel")
        assert(upvalue(ticker, "lastAnnounce") == 1900,
            "Presence kept retrying when alone in the channel")
        roster = { "Anna-Realm", "Bob-Realm", "Carl-Realm" }
        presence("Carl-Realm") -- the channel roster copy is incomplete: it must not decide who is heard
        assert(peers.Carl and peers.Carl.tag == "G1", "Member missing from the roster copy was dropped")
        roster = { "Anna-Realm", "Bob-Realm" }
        hardwareInput = true
        env.SendChatMessage("Guild hello", "GUILD")
        hardwareInput = false
        frame.handler(frame, "CHAT_MSG_GUILD", "Guild hello", "Anna-Realm")
        assert(#env.GuildFriendsDB.history == 3 and env.GuildFriendsDB.history[3].msg == "Guild hello")
        local afterGuild = #sent
        env.SlashCmdList.THREECROWNSGUILD("sync off")
        hardwareInput = true
        env.SendChatMessage("Private", "GUILD")
        hardwareInput = false
        assert(#sent == afterGuild and blockedCalls == 0, "Sync off forwarded a guild message")
        frame.handler(frame, "PLAYER_LOGOUT")
        assert(blockedCalls == 0, "Logout attempted a protected send")
    end

    if client == "tbc" then
        -- an active player announces with ONE channel message on a key press or click
        local keyFrame
        for _, candidate in ipairs(frames) do
            if candidate.scripts and candidate.scripts.OnKeyDown then keyFrame = candidate end
        end
        assert(keyFrame and worldClick, "Input hooks were not installed")
        local channelBefore, whispersBefore = #sent, #whispers
        time = time + 400
        hardwareInput = true
        keyFrame.scripts.OnKeyDown(keyFrame, "W")
        hardwareInput = false
        assert(#sent == channelBefore + 1 and sent[#sent]:find("^GF1#P#G1#"), "Key press did not announce on the channel")
        assert(#whispers == whispersBefore, "Key press announced by whisper")
        hardwareInput = true
        keyFrame.scripts.OnKeyDown(keyFrame, "W") -- not due again yet
        worldClick()
        hardwareInput = false
        assert(#sent == channelBefore + 1, "Input announced twice within the heartbeat")
    end

    if client == "forever" then
        -- the input hook only runs the channel check; presence stays on whispers
        local keyFrame
        for _, candidate in ipairs(frames) do
            if candidate.scripts and candidate.scripts.OnKeyDown then keyFrame = candidate end
        end
        assert(keyFrame and worldClick, "Input hooks were not installed on Forever")
        local channelBefore = #sent
        time = time + 400
        hardwareInput = true
        keyFrame.scripts.OnKeyDown(keyFrame, "W") -- may start the channel check: one channel message
        assert(#sent <= channelBefore + 1, "Forever sent more than the channel check")
        local afterCheck = #sent
        time = time + 400
        keyFrame.scripts.OnKeyDown(keyFrame, "W")
        worldClick()
        hardwareInput = false
        assert(#sent == afterCheck, "Forever announced on the channel after the channel check")
    end

    -- LFM: a centered notice for incoming requests, role detection on send
    local texts = {}
    local fake = dofile("tests/fake.lua").new({ globals = env, onText = function(value) texts[#texts + 1] = value end })
    env.ChatFontNormal = { GetFont = function() return "font.ttf" end }
    env.GetCursorPosition = function() return 0, 0 end
    env.CreateFrame = fake.CreateFrame
    env.UISpecialFrames, env.STANDARD_TEXT_FONT, env.UIFrameFadeOut = {}, "font", function() end
    env.UnitExists, env.IsInInstance, env.PlaySound = function() return true end, function() return false end, function() end
    local function lfmIn(body)
        if client == "forever" then
            receive("TestChannel", "GF1@" .. env.C_EncodingUtil.EncodeBase64("L#G2#" .. body))
        else
            receive("TestChannel", "GF1#L#G2#" .. body)
        end
    end
    time = 5000
    lfmIn("1,0,2;Deadmines;Bob,Cid")
    local notice = texts[#texts]
    assert(notice and notice:find("Bob, Cid", 1, true) and notice:find("are looking for", 1, true)
        and notice:find("Tank + 2 DPS", 1, true) and notice:find("Deadmines", 1, true)
        and not notice:find("/w", 1, true) and notice:find("^|cffaaaaaa%[G2%]"), client .. ": LFM notice missing or wrong")
    local count = #texts
    lfmIn("0,1,0;Spam;Bob")
    assert(#texts == count, client .. ": LFM spam from one sender was shown")
    time = time + 11
    lfmIn("0,1,0;|cffff0000Evil|r;|HBob")
    assert(#texts == count + 1 and not texts[#texts]:find("|cffff0000", 1, true), client .. ": LFM text not sanitized")
    time = time + 11
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm off")
    lfmIn("1,0,0;Hidden;Bob")
    assert(#texts == count + 1, client .. ": LFM shown while muted")
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm on")
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm") -- dialog opens without errors
    local before = #sent
    hardwareInput = true
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm Karazhan")
    hardwareInput = false
    local lfmPayload = client == "forever" and env.C_EncodingUtil.DecodeBase64(sent[#sent]:sub(5)) or sent[#sent]
    assert(#sent == before + 1 and lfmPayload:find("L#G1#1,1,2;Karazhan;Anna", 1, true), client .. ": LFM not sent with detected roles")
    assert(texts[#texts]:find("Karazhan", 1, true), client .. ": sender got no confirmation notice")
    hardwareInput = true
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm Again")
    hardwareInput = false
    assert(#sent == before + 1, client .. ": LFM sent twice within 30 seconds")

    -- the dungeon list: filtered by level until "Show all level ranges" is ticked
    env.UnitLevel = function() return 60 end
    env.SlashCmdList.THREECROWNSGUILDTOOLS("lfm")
    local dialog = env.ThreeCrownsGuildLFM
    local list = dialog.list
    assert(not dialog.menu.shown, client .. ": the dungeon list was open before the button was clicked")
    dialog.dropdown.scripts.OnClick(dialog.dropdown)
    assert(dialog.menu.shown, client .. ": the Dungeons button did not open the list")
    assert(#list.entries == 12 and list.entries[1][1] == "Blackmaw Hold" and list.entries[12][1] == "Upper Blackrock Spire",
        client .. ": wrong dungeons for level 60")
    dialog.all.scripts.OnClick(dialog.all)
    assert(#list.entries == 34, client .. ": Show all level ranges did not list every dungeon")
    local function tick(index) list.rows[index].scripts.OnClick(list.rows[index]) end
    local function star(index) list.rows[index].star.scripts.OnClick(list.rows[index].star) end
    star(6) -- Deadmines
    assert(list.entries[1][1] == "Deadmines" and list.entries[2][1] == "Alcaz Prison" and #list.entries == 34
        and env.GuildFriendsDB.favoriteDungeons.Deadmines, client .. ": a favorite was not saved and listed first")
    star(1)
    assert(list.entries[1][1] == "Alcaz Prison" and not env.GuildFriendsDB.favoriteDungeons.Deadmines,
        client .. ": a favorite could not be removed")
    local function pressSend()
        time = time + 31
        hardwareInput = true
        dialog.send.scripts.OnClick(dialog.send)
        hardwareInput = false
    end
    before = #sent
    pressSend()
    assert(#sent == before and output[#output]:find("select a dungeon", 1, true), client .. ": sent LFM without a dungeon")
    for index = 1, 20 do tick(index) end
    pressSend()
    assert(#sent == before and output[#output]:find("select fewer", 1, true), client .. ": sent a cut-off dungeon list")
    for index = 1, 20 do tick(index) end
    tick(3) -- Blackmaw Hold
    tick(6) -- Deadmines, outside the level range
    assert(dialog.dropdown.label.text == "Dungeons (2 selected)", client .. ": the button does not count the picks")
    dialog.dropdown.scripts.OnClick(dialog.dropdown)
    assert(not dialog.menu.shown, client .. ": the Dungeons button did not close the list")
    dialog.all.GetChecked = function() return false end
    dialog.all.scripts.OnClick(dialog.all)
    assert(#list.entries == 13, client .. ": a ticked dungeon was hidden by the level filter")
    pressSend()
    lfmPayload = client == "forever" and env.C_EncodingUtil.DecodeBase64(sent[#sent]:sub(5)) or sent[#sent]
    assert(#sent == before + 1 and lfmPayload:find(";Blackmaw Hold, Deadmines;Anna", 1, true),
        client .. ": picked dungeons not sent")
    assert(texts[#texts]:find("Blackmaw Hold, Deadmines", 1, true) and not dialog.shown,
        client .. ": picked dungeons missing from the notice")
    fake.checkLevels(dialog, client .. ": LFM dialog")
    env.UnitLevel = function() return 70 end

    -- echoed chat and LFM go to the chosen chat window, found by number (a renamed tab still works)
    local defaultLines, chosenLines, windowShown, windowName = 0, {}, true, "General"
    env.DEFAULT_CHAT_FRAME.AddMessage = function() defaultLines = defaultLines + 1 end
    env.ChatFrame1.AddMessage = function(_, text) chosenLines[#chosenLines + 1] = text end
    env.GetChatWindowInfo = function(i)
        if i ~= 1 then return "" end
        return windowName, 14, 1, 1, 1, 1, windowShown, false, nil
    end
    local function chatIn(text)
        if client == "forever" then
            receive("TestChannel", "GF1@" .. env.C_EncodingUtil.EncodeBase64("C#G2#MAGE;" .. text), "Anna-Svensson")
        else
            receive("TestChannel", "GF1#C#G2#MAGE;" .. text)
        end
    end
    local function chatCall(command) env.SlashCmdList.THREECROWNSGUILD(command) end
    chatIn("one")
    assert(defaultLines == 1 and #chosenLines == 0, client .. ": echo did not default to the default chat frame")
    chatCall("window 5")
    assert(env.GuildFriendsDB.chatWindow == nil, client .. ": selected a chat window that does not exist")
    chatCall("window 1")
    assert(env.GuildFriendsDB.chatWindow == 1, client)
    chatIn("two")
    assert(defaultLines == 1 and #chosenLines == 1 and chosenLines[1]:find("two", 1, true), client .. ": echo ignored the chosen window")
    time = time + 11
    lfmIn("1,0,0;Mara;Bob")
    assert(#chosenLines == 2 and chosenLines[2]:find("[LFM]", 1, true), client .. ": LFM ignored the chosen window")
    windowName = "Renamed"
    chatIn("three")
    assert(#chosenLines == 3 and defaultLines == 1, client .. ": renaming the tab lost the window")
    env.GuildFriendsDB.alsoDefault = true
    chatIn("both")
    assert(#chosenLines == 4 and defaultLines == 2, client .. ": 'also default' did not print in both windows")
    env.GuildFriendsDB.alsoDefault = nil
    defaultLines = defaultLines - 1
    windowShown = false
    chatIn("four")
    assert(#chosenLines == 4 and defaultLines == 2, client .. ": a closed window kept the messages")
    windowShown = true
    chatCall("window default")
    assert(env.GuildFriendsDB.chatWindow == nil, client)

    -- the windows are built with the shared skin: drag area above the window, buttons above the drag area
    fake.checkLevels(env.ThreeCrownsGuildLFM, client .. ": LFM window")
    env.GetNumGuildMembers = function() return 1 end
    env.GetGuildRosterInfo = function() return "Anna-Realm", nil, nil, 70, nil, "Zone", nil, nil, true, nil, "MAGE" end
    env.ChatEdit_InsertLink = function() return false end -- no chat box is open
    env.SlashCmdList.THREECROWNSGUILD("") -- opens the main window
    local main = assert(env.ThreeCrownsGuildFrame, client .. ": main window was not built")
    -- shift-clicking an item while the craft search box has focus types its name
    env.ChatEdit_InsertLink("|cff1eff00|Hitem:13452::::|h[Elixir of the Mongoose]|h|r")
    assert(main.search.text == "Elixir of the Mongoose", client .. ": a shift-clicked item did not fill the search box")
    hardwareInput = true
    main.scripts.OnShow(main)
    hardwareInput = false
    fake.checkLevels(main, client .. ": main window")
    assert(main.list.entries[1] and main.list.entries[1].tag == "G1", client .. ": roster list has no guild header")
    assert(main.list.entries[2] and main.list.entries[2].who == "Anna", client .. ": roster list has no player row")
    main.list.rows[1].scripts.OnClick(main.list.rows[1], "LeftButton") -- fold the guild
    assert(#main.list.entries == 1, client .. ": a folded guild still lists its players")
    main.hooks.OnDragStart(main) -- a drag must not error (it detaches the window from the guild window)
    -- one window, five tabs: every page is reachable from the slash commands and the minimap button
    local function shownPage()
        local shown
        for name, page in pairs(main.pages) do
            if page.shown then assert(not shown, client .. ": two pages are shown"); shown = name end
        end
        return shown
    end
    assert(main.key == "chat" and shownPage() == "chat", client .. ": the window did not open on the chat page")
    for _, tab in ipairs({ "Chat", "Settings" }) do
        local found
        for _, text in ipairs(texts) do found = found or text == tab end
        assert(found, client .. ": missing tab " .. tab)
    end
    env.SlashCmdList.THREECROWNSGUILD("settings")
    assert(main.key == "settings" and shownPage() == "settings", client .. ": /tcg settings did not open the settings tab")
    addon.SetSetting("echo", false)
    assert(env.GuildFriendsDB.echo == false and not addon.GetSetting("echo"), client .. ": setting was not saved")
    addon.SetSetting("echo", true)
    local picker = main.pages.settings.windows.rows[2]
    picker.scripts.OnClick(picker)
    assert(env.GuildFriendsDB.chatWindow == 1, client .. ": the list did not pick the chat window")
    picker = main.pages.settings.windows.rows[1]
    picker.scripts.OnClick(picker)
    assert(env.GuildFriendsDB.chatWindow == nil, client .. ": the list did not go back to the default window")

    -- /tcg takes the /tc commands
    local original, forwarded = env.SlashCmdList.THREECROWNSGUILDTOOLS, nil
    env.SlashCmdList.THREECROWNSGUILDTOOLS = function(message) forwarded = message end
    hardwareInput = true
    for _, command in ipairs({ "who", "status", "roster", "lfm Karazhan", "share off" }) do
        forwarded = nil
        env.SlashCmdList.THREECROWNSGUILD(command)
        assert(forwarded == command, client .. ": /tcg " .. command .. " was not handled like /tc")
    end
    hardwareInput = false
    env.SlashCmdList.THREECROWNSGUILDTOOLS = original
    local before = env.GuildFriendsDB.surname
    env.SlashCmdList.THREECROWNSGUILDTOOLS("surname off")
    assert(env.GuildFriendsDB.surname == false, client .. ": /tc surname did not reach /tcg")
    env.GuildFriendsDB.surname = before

    -- the minimap button
    env.Minimap = fake.CreateFrame("Frame", "Minimap", env.UIParent)
    addon.RefreshMinimap()
    local button = assert(env.ThreeCrownsGuildMinimapButton, client .. ": minimap button was not built")
    assert(button.shown, client .. ": minimap button is hidden by default")
    button.scripts.OnClick(button, "LeftButton") -- the window is open: close it
    assert(not main.shown, client .. ": left-click did not close the window")
    button.scripts.OnClick(button, "LeftButton")
    assert(main.shown, client .. ": left-click did not open the window")
    button.scripts.OnClick(button, "RightButton")
    assert(main.key == "settings", client .. ": right-click did not open the settings tab")
    addon.SetSetting("minimapButton", false)
    assert(not button.shown and env.GuildFriendsDB.minimapButton == false, client .. ": the setting did not hide the button")
    addon.SetSetting("minimapButton", true)
    assert(button.shown, client .. ": the setting did not show the button")

    env.GuildFriendsDB = { sync = false }
    frame.handler(frame, "PLAYER_LOGIN")
    assert(env.GuildFriendsDB.sync == false and #popups == 0, client .. ": already-off sync showed a reset popup")
    env.GuildFriendsDB = { sync = true }
    frame.handler(frame, "PLAYER_LOGIN")
    assert(env.GuildFriendsDB.sync == false and #popups == 1 and popups[1].text:find("/tcg sync on", 1, true),
        client .. ": existing sync was not turned off with an explanation")
    assert(popups[1].button1 == (env.OKAY or "OK"), client .. ": sync reset popup has no dismiss button")
    frame.handler(frame, "PLAYER_LOGIN")
    assert(#popups == 1, client .. ": sync reset popup was repeated")
    env.SlashCmdList.THREECROWNSGUILD("sync on")
    frame.handler(frame, "PLAYER_LOGIN")
    assert(env.GuildFriendsDB.sync == true and #popups == 1, client .. ": sync opt-in did not survive login")
    assert(#joins == 8, client .. ": rejoined a channel it was already in")

    -- the online status carries the version; a status without one is an older version
    do
        local function packet(text)
            return client == "forever" and "GF1@" .. env.C_EncodingUtil.EncodeBase64(text) or "GF1#" .. text
        end
        receive("TestChannel", packet("P#G2#70;MAGE;Zone;v1.2.3"), "Bob-Realm")
        receive("TestChannel", packet("P#G2#60;PRIEST;Old Zone"), "Eve-Realm")
        env.SlashCmdList.THREECROWNSGUILDTOOLS("versions")
        local text = output[#output]
        assert(text:find("you vdev", 1, true) and text:find("v1.2.3", 1, true) and text:find("unknown (old?)", 1, true),
            client .. ": /tc versions did not list the versions: " .. tostring(text))
        -- a newer release is announced once; a test build of one and an older one are not
        local metadata = env.C_AddOns
        env.C_AddOns = { GetAddOnMetadata = function() return "v1.5.0" end }
        local function notices(version, sender)
            local before = #output
            receive("TestChannel", packet("P#G2#70;MAGE;Zone;v" .. version), sender)
            local found = 0
            for i = before + 1, #output do
                if output[i]:find("is out, you have v1.5.0", 1, true) then found = found + 1 end
            end
            return found
        end
        time = time + 10
        assert(notices("1.4.0", "Old-Realm") == 0 and notices("2.0.0-beta", "Beta-Realm") == 0,
            client .. ": an update notice for a version that is not a newer release")
        assert(notices("2.0.0", "New-Realm") == 1, client .. ": no update notice for a newer release")
        assert(notices("2.1.0", "Newer-Realm") == 0, client .. ": the update notice was repeated")
        env.C_AddOns = metadata
        for _, name in ipairs({ "Old", "Beta", "New", "Newer" }) do -- log them off again for the tests below
            time = time + 3
            receive("TestChannel", packet("X#G2#"), name .. "-Realm")
        end
    end

    -- catch-up after a chat lock: ask one player with the new version, show what they send back
    do
        local history = env.GuildFriendsDB.history
        local function packet(text)
            return client == "forever" and "GF1@" .. env.C_EncodingUtil.EncodeBase64(text) or "GF1#" .. text
        end
        -- answering: a player asks what happened in the last 5 minutes
        time = time + 10
        receive("TestChannel", packet("C#G2#MAGE;line one"), "Carl-Realm")
        time = time + 10
        receive("TestChannel", packet("C#G2#MAGE;line two"), "Dora-Realm")
        local whispersBefore = #whispers
        time = time + 10
        receive("TestChannel", packet("H#G2#300"), "Bob-Realm")
        local answers = {}
        for i = whispersBefore + 1, #whispers do
            if whispers[i]:find("^h#G1#") then answers[#answers + 1] = whispers[i] end
        end
        assert(#answers >= 2 and answers[#answers - 1]:find("line one", 1, true) and answers[#answers]:find("line two", 1, true),
            client .. ": the answer did not carry the lines in order")
        -- asking: the lock lasts a minute and ends
        local linesBefore = #output
        chatLocked = true
        time = time + 5
        ticker()
        time = time + 60
        ticker()
        chatLocked = false
        time = time + 5
        receive("TestChannel", packet("P#G2#60;MAGE;Zone;v1.3.3"), "Bob-Realm")
        receive("TestChannel", packet("P#G2#60;MAGE;Zone;v1.3.3"), "Fred-Realm")
        whispersBefore = #whispers
        local after, flush = env.C_Timer.After, nil
        env.C_Timer.After = function(delay, callback) if delay == 12 then flush = callback else callback() end end
        ticker()
        env.C_Timer.After = after
        local asked = 0
        for i = whispersBefore + 1, #whispers do
            if whispers[i]:find("^H#G1#") then asked = asked + 1 end
        end
        assert(asked >= 2 and asked <= 3, client .. ": the catch-up did not ask several players: " .. asked)
        -- answers are only taken from the players we asked, merged without duplicates, oldest first
        local count = #history
        receive("TestChannel", packet("h#G2#30;G2;MAGE;Zed;from a stranger"), "Eve-Realm")
        receive("TestChannel", packet("h#G2#30;G2;MAGE;Zed;later text"), "Bob-Realm")
        time = time + 1
        receive("TestChannel", packet("h#G2#31;G2;MAGE;Zed;later text"), "Fred-Realm")
        receive("TestChannel", packet("h#G2#90;G2;MAGE;Zed;earlier text"), "Fred-Realm")
        assert(#history == count and flush, client .. ": missed lines were shown before every answer was in")
        flush()
        assert(#history == count + 2 and history[count + 1].msg == "earlier text" and history[count + 2].msg == "later text",
            client .. ": the missed lines were not merged in time order")
        assert(history[count + 1].missed and history[count + 1].at:match("^%d%d:%d%d$"), client .. ": no timestamp")
        local announced = false
        for i = linesBefore + 1, #output do
            if output[i]:find("Asking", 1, true) then announced = true end
        end
        assert(announced, client .. ": the player was not told that we are asking")
    end

    -- main + backup: Guild Info's channel is the main one, Threecrownsgchat2 is built in as the backup
    do
        local history = env.GuildFriendsDB.history
        mainChannelID = 6
        time = time + 40
        local linesBefore = #output
        env.GuildFriendsDB.debug = true
        ticker()
        local joinedMain = false
        for i = linesBefore + 1, #output do
            if output[i]:find("Joined backup channel (/6)", 1, true) then joinedMain = true end
        end
        env.GuildFriendsDB.debug = false
        assert(joinedMain, client .. ": no debug notice for the main channel")
        -- a message goes out on both channels
        local sentBefore = #sent
        hardwareInput = true
        env.SlashCmdList.THREECROWNSGUILD("Hello both")
        hardwareInput = false
        assert(#sent == sentBefore + 2 and sentTo[#sentTo] ~= sentTo[#sentTo - 1],
            client .. ": the message was not sent on both channels")
        -- the same line from another guild arrives on both channels: shown once
        local function line(text)
            return client == "forever" and "GF1@" .. env.C_EncodingUtil.EncodeBase64(text) or "GF1#" .. text
        end
        time = time + 5
        local count = #history
        receive("Threecrownsgchat2", line("C#G2#MAGE;Hi twice"), "Bob-Realm")
        receive("TestChannel", line("C#G2#MAGE;Hi twice"), "Bob-Realm")
        assert(#history == count + 1, client .. ": a line from both channels was shown twice or not at all")
        -- only the backup works (an older version, or the main channel is blocked): still received and sent
        time = time + 5
        receive("TestChannel", line("C#G2#MAGE;Backup only"), "Bob-Realm")
        assert(#history == count + 2, client .. ": a line from the backup channel was lost")
        mainChannelID = 0
        sentBefore = #sent
        hardwareInput = true
        env.SlashCmdList.THREECROWNSGUILD("Hello backup")
        hardwareInput = false
        assert(#sent == sentBefore + 1 and sentTo[#sentTo] == 5, client .. ": sending without the main channel failed")
    end

    -- craft search: a question from another guild is answered by whisper; our own question gets answers
    if client == "forever" then
        local shown
        addon.FindCrafters = function(query)
            if query == "elixir of the mongoose" then return { [3003] = { Carl = true } }, 1 end
            return {}, 0
        end
        addon.RecipeName = function(key) return key == 3003 and "Elixir of the Mongoose" or tostring(key) end
        addon.RecipeLink = function() return nil end
        local CARL = "|cffffd000|Htrade:Player-1-00CA:2259:171|h[Alchemy]|h|r"
        addon.ProfessionLink = function(name, recipe) return name == "Carl" and recipe == 3003 and CARL or nil end
        addon.ValidProfessionLink = function(link) return type(link) == "string" and link:find("|Htrade:", 1, true) ~= nil end
        local shownLinks
        addon.ShowCrafters = function(_, found, _, links) shown, shownLinks = found, links end
        local function line(text) return "GF1@" .. env.C_EncodingUtil.EncodeBase64(text) end
        time = time + 10
        local before = #whispers
        receive("TestChannel", line("F#G2#123456;elixir of the mongoose"), "Bob-Realm")
        -- another guild asked: the answer, then Carl's profession link
        assert(#whispers == before + 2 and whispers[before + 1] == "f#G1#123456;3003;Carl"
            and whispers[before + 2] == "k#G1#123456;Carl;" .. CARL,
            client .. ": a craft question was not answered: " .. tostring(whispers[#whispers]))
        receive("TestChannel", line("F#G2#123457;nothing like this"), "Bob-Realm")
        assert(#whispers == before + 2, client .. ": answered a craft question with no match")
        -- our own guild asked: it holds Carl's link already, so only the answer
        time = time + 10
        receive("TestChannel", line("F#G1#123458;elixir of the mongoose"), "Bob-Realm")
        assert(#whispers == before + 3 and whispers[#whispers] == "f#G1#123458;3003;Carl",
            client .. ": our own guild got a link it already has")

        local sentBefore = #sent
        hardwareInput = true
        env.SlashCmdList.THREECROWNSGUILDCRAFT("|cffffffff|Hitem:13452::::|h[Elixir of the Mongoose]|h|r")
        hardwareInput = false
        assert(#sent > sentBefore, client .. ": the craft question was not sent")
        local question = env.C_EncodingUtil.DecodeBase64(sent[#sent]:sub(5))
        local id = question:match("^F#G1#(%d+);elixir of the mongoose$")
        assert(id, client .. ": wrong craft question: " .. tostring(question))
        assert(shown and shown[3003].Carl, client .. ": our own lists were not searched")
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "f#G1#" .. id .. ";3003;Dana", "WHISPER", "Bob-Realm")
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "f#G1#999999;3003;Eve", "WHISPER", "Bob-Realm")
        -- an answer from v1.4.0 names the recipe instead of giving its ID
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "f#G1#" .. id .. ";Elixir of the Mongoose;Finn", "WHISPER", "Bob-Realm")
        assert(shown[3003].Finn and not shown["Elixir of the Mongoose"], client .. ": an answer from v1.4.0 was not merged")
        -- v1.4.0 can list a crafter by first name only: shown once, under the full name
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "f#G1#" .. id .. ";3003;Gus Hawks", "WHISPER", "Bob-Realm")
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "f#G1#" .. id .. ";Elixir of the Mongoose;Gus", "WHISPER", "Bob-Realm")
        assert(shown[3003]["Gus Hawks"] and not shown[3003].Gus, client .. ": a crafter was shown twice")
        -- a crafter's profession link from another guild's answer reaches the window; a broken one does not
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "k#G1#" .. id .. ";Dana;" .. CARL, "WHISPER", "Bob-Realm")
        frame.handler(frame, "CHAT_MSG_ADDON", "GF1", "k#G1#" .. id .. ";Eve;not a link", "WHISPER", "Bob-Realm")
        assert(shownLinks.Dana == CARL and not shownLinks.Eve, client .. ": profession links from answers are wrong")
        assert(shown[3003].Dana and not shown[3003].Eve,
            client .. ": answers were not merged, or an old answer was taken")
        local printed = table.concat(output, "\n")
        assert(printed:find("Elixir of the Mongoose: Carl", 1, true), client .. ": no craft summary in chat")
    end

    -- /tc blocked: what the game hides and what we drop
    do
        env.IsInInstance = function() return true, "pvp" end
        env.SlashCmdList.THREECROWNSGUILDTOOLS("blocked")
        local text = output[#output]
        assert(text:find("instance=pvp", 1, true) and text:find("lines we hid=[1-9]") and text:find("lockdown now=false", 1, true),
            client .. ": /tc blocked is wrong: " .. tostring(text))
    end

    -- sends the game blocks (battleground or combat lock) are counted in /tc status
    do
        chatLocked = true
        hardwareInput = true
        env.SlashCmdList.THREECROWNSGUILD("Blocked by the lock")
        hardwareInput = false
        chatLocked = false
        env.SlashCmdList.THREECROWNSGUILDTOOLS("status")
        assert(output[#output]:find("sends=[1-9]"), client .. ": blocked sends were not counted: " .. tostring(output[#output]))
    end

    -- the shipped, locked build: on for everyone, saved choice kept, no way to turn it off
    local lockedChunk = assert(compile(lockedSource))
    setfenv(lockedChunk, env)
    lockedChunk("ThreeCrownsGuild", addon)
    local lockedFrame = frames[#frames]
    for _, candidate in ipairs(fake.frames) do
        if candidate.scripts.OnEvent then lockedFrame = candidate end
    end
    env.GuildFriendsDB = { sync = true }
    local popupsBefore = #popups
    lockedFrame.scripts.OnEvent(lockedFrame, "PLAYER_LOGIN")
    assert(addon.syncLocked and #popups == popupsBefore, client .. ": locked sync showed the reset popup")
    assert(output[#output]:find("Sync |cff40ff40on|r", 1, true), client .. ": locked sync is not on at login")
    env.GuildFriendsDB.sync = false
    for _, command in ipairs({ "THREECROWNSGUILD", "THREECROWNSGUILDTOOLS" }) do
        env.SlashCmdList[command]("sync off")
        assert(output[#output]:find("always on", 1, true), client .. ": no explanation for sync off")
    end
    local lines = #output
    addon.SetSetting("sync", false)
    assert(#output == lines + 1 and addon.GetSetting("sync") and env.GuildFriendsDB.sync == false,
        client .. ": the settings checkbox changed locked sync")
end
print("Full addon startup and slash command checks passed (Forever + TBC).")

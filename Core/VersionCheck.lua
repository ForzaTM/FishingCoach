-- Fishing Coach: tells players when a newer version exists.
-- Addons can't go online, so copies of Fishing Coach tell each other their
-- version number. This is the ONLY file that sends anything, and all it ever
-- sends is "V:<version>", to your guild and your own party/raid:
--   * never in instances, never to strangers, at most once a minute per channel
--   * off when "Tell me about new versions" is unticked (no sending, no listening)
-- tests/run.js fails if any other file sends messages.
local _, ns = ...
local U = ns.Util

local VC = {}
ns.VersionCheck = VC

local PREFIX = "FishingCoach" -- at most 16 characters
local MIN_GAP = 60            -- seconds between two messages on one channel
local LOGIN_DELAY = 12        -- let the login rush pass first
local lastSent = {}           -- [channel] = time()
local replyPending = {}       -- [channel] = true while an answer is waiting
local members = 0
local announced               -- version already mentioned in chat this login
local frame

-- "v1.1.0" (release tags) and "1.1.0" are the same version.
function VC.Clean(v)
    return v and (tostring(v):gsub("^v(%d)", "%1")) or v
end

-- major, minor, patch of a plain release version; nil for "dev", betas and junk.
function VC.Parse(v)
    local a, b, c = tostring(VC.Clean(v) or ""):match("^(%d%d?)%.(%d%d?)%.(%d%d?)$")
    if a then return tonumber(a), tonumber(b), tonumber(c) end
end

-- 1 when a is newer than b, -1 when older, 0 when equal, nil when unknown.
function VC.Compare(a, b)
    local a1, a2, a3 = VC.Parse(a)
    local b1, b2, b3 = VC.Parse(b)
    if not a1 or not b1 then return nil end
    local d = (a1 - b1) * 10000 + (a2 - b2) * 100 + (a3 - b3)
    return d > 0 and 1 or d < 0 and -1 or 0
end

local function Enabled()
    return ns.db and ns.db.versionCheck and VC.Parse(ns.version) ~= nil
end

local function GroupChannel()
    -- Home group only (1), not the random group of a dungeon or battleground queue.
    if IsInRaid and IsInRaid(1) then return "RAID" end
    if IsInGroup and IsInGroup(1) then return "PARTY" end
end

local function CanSend(channel)
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return false end
    if C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then return false end
    if IsInInstance and IsInInstance() then return false end
    if channel == "GUILD" then return IsInGuild ~= nil and IsInGuild() == true end
    return channel ~= nil and channel == GroupChannel()
end

function VC.Send(channel)
    if not Enabled() or not CanSend(channel) then return end
    local now = time()
    if lastSent[channel] and now - lastSent[channel] < MIN_GAP then return end
    lastSent[channel] = now
    pcall(C_ChatInfo.SendAddonMessage, PREFIX, "V:" .. VC.Clean(ns.version), channel)
end

-- The newer version to tell the player about, or nil.
function VC.Newer()
    if not ns.db or not ns.db.versionCheck then return nil end
    local v = ns.db.newerVersion
    if v and VC.Compare(v, ns.version) == 1 and ns.db.dismissedVersion ~= v then return v end
end

function VC.Dismiss()
    ns.db.dismissedVersion = ns.db.newerVersion
end

local function Announce()
    local v = VC.Newer()
    if not v or announced == v then return end
    announced = v
    U.Print(("version |cff33ff33%s|r is available (you have %s). Update it in the CurseForge app, or see the link in /fcoach settings.")
        :format(v, VC.Clean(ns.version)))
end

function VC.OnMessage(prefix, text, channel)
    if ns.C.IsSecret(prefix) or ns.C.IsSecret(text) or ns.C.IsSecret(channel) then return end
    if prefix ~= PREFIX or type(text) ~= "string" or not Enabled() then return end
    if channel ~= "GUILD" and channel ~= "PARTY" and channel ~= "RAID" then return end
    local theirs = text:match("^V:(%d%d?%.%d%d?%.%d%d?)$")
    local cmp = theirs and VC.Compare(theirs, ns.version)
    if not cmp then return end

    if cmp >= 0 then
        -- Someone already told this channel: no need for our answer.
        replyPending[channel] = nil
    end
    if cmp == 1 then
        -- Ignore jumps no real release makes ("99.0.0" from a prankster).
        if VC.Parse(theirs) > VC.Parse(ns.version) + 1 then return end
        if VC.Compare(theirs, ns.db.newerVersion) ~= -1 then
            ns.db.newerVersion = theirs
            Announce()
            ns:FireRefresh()
        end
    elseif cmp == -1 and not replyPending[channel] then
        -- They are behind: answer after a random pause, unless someone else does.
        -- If we spoke less than a minute ago, wait that out instead of staying silent.
        replyPending[channel] = true
        local gap = lastSent[channel] and math.max(0, MIN_GAP - (time() - lastSent[channel])) or 0
        C_Timer.After(gap + 2 + math.random() * 8, function()
            if replyPending[channel] then
                replyPending[channel] = nil
                VC.Send(channel)
            end
        end)
    end
end

local function OnRoster()
    local n = GroupChannel() and GetNumGroupMembers and GetNumGroupMembers() or 0
    local grew = n > members
    members = n
    if grew then VC.Send(GroupChannel()) end
end

function VC.Start()
    -- Already updated past the version we were told about.
    if ns.db.newerVersion and VC.Compare(ns.db.newerVersion, ns.version) ~= 1 then
        ns.db.newerVersion, ns.db.dismissedVersion = nil, nil
    end
    if not frame then
        frame = CreateFrame("Frame")
        frame:SetScript("OnEvent", function(_, event, ...)
            if event == "CHAT_MSG_ADDON" then VC.OnMessage(...) else OnRoster() end
        end)
    end
    if not ns.db.versionCheck then
        frame:UnregisterEvent("CHAT_MSG_ADDON")
        frame:UnregisterEvent("GROUP_ROSTER_UPDATE")
        return
    end
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    end
    frame:RegisterEvent("CHAT_MSG_ADDON")
    frame:RegisterEvent("GROUP_ROSTER_UPDATE")
    C_Timer.After(LOGIN_DELAY, function()
        Announce()
        VC.Send("GUILD")
        OnRoster()
    end)
end

function VC.SetEnabled(on)
    ns.db.versionCheck = on and true or false
    VC.Start()
    ns:FireRefresh()
end

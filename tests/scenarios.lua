-- Fishing Coach offline scenarios. Loaded by tests/run.js after wowmock.lua.
-- Each test runs against the real addon files listed in FishingCoach.toc.

local passed, failed, failures = 0, 0, {}
local current

local function check(cond, msg)
    if not cond then error(msg or "check failed", 2) end
end
local function eq(a, b, msg)
    if a ~= b then error(("%s: expected %s, got %s"):format(msg or "value", tostring(b), tostring(a)), 2) end
end
local function near(a, b, tol, msg)
    if math.abs(a - b) > (tol or 1e-6) then error(("%s: expected ~%s, got %s"):format(msg or "value", tostring(b), tostring(a)), 2) end
end
local function test(name, fn)
    current = name
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        passed = passed + 1
        REPORT("  PASS  " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = name
        REPORT("  FAIL  " .. name .. "\n" .. tostring(err))
    end
end

----------------------------------------------------------------------
-- Load the addon exactly as the client would (TOC order, shared ns).
----------------------------------------------------------------------
local ns = {}
for _, path in ipairs(TOC_FILES) do
    local chunk, err = loadfile(path)
    if not chunk then error("Cannot load " .. path .. ": " .. tostring(err)) end
    chunk("FishingCoach", ns)
end
Mock.Fire("ADDON_LOADED", "FishingCoach")
Mock.Fire("PLAYER_LOGIN")

local T, P, R, U = ns.Tracker, ns.Pricing, ns.Recommend, ns.Util

-- One typical Azshara catch sequence, repeated (approximately the seed shares).
local AZSHARA = {
    { {13422, 1} }, { {13893, 1} }, { {13422, 2} }, { {13756, 1} }, { {13757, 1} },
    { {13422, 1} }, { {13893, 1} }, { {7973, 1} }, { {13422, 1} }, { {13756, 1} },
}
local function FishFor(n, every, pattern, coinsEvery)
    for i = 1, n do
        Mock.Advance(every)
        local coins = (coinsEvery and i % coinsEvery == 0) and 35 or 0
        Mock.Catch(pattern[(i - 1) % #pattern + 1], coins)
    end
end

REPORT("Fishing Coach offline tests (mock WoW API, " .. _VERSION .. ")\n")

test("addon loads, saved variables get defaults, slash command registered", function()
    check(FishingCoachDB and FishingCoachCharDB, "saved variables created")
    eq(FishingCoachDB.timeUnit, "hour", "default time unit")
    eq(FishingCoachDB.idleTimeout, 300, "default idle timeout")
    eq(FishingCoachDB.priceSource, "auto", "default price source")
    check(type(SlashCmdList.FISHINGCOACH) == "function", "slash handler")
    eq(SLASH_FISHINGCOACH1, "/fishingcoach")
    eq(ns.version, "dev", "unpackaged version shows as dev")
end)

test("money formatting", function()
    local plain = function(c) return (U.Money(c):gsub("|T[^|]+|t", "")) end
    eq(plain(0), "0", "zero")
    eq(plain(57), "57", "copper only")
    eq(plain(1234), "12 34", "silver and copper")
    eq(plain(409312), "40 93 12", "gold silver copper")
    eq((U.Money(409312, true):gsub("|T[^|]+|t", "")), "40 93", "short form drops copper")
    eq(U.Duration(3725), "1h 02m", "duration hours")
    eq(U.Duration(75), "1m 15s", "duration minutes")
end)

test("vendor pricing when no auction addon is installed", function()
    eq(P.Get(13422), 10, "Stonescale vendor price")
    local _, src = P.Get(13422)
    eq(src, "Vendor")
end)

test("fishing catches are counted once per loot window (READY + OPENED dedupe)", function()
    T.Reset()
    Mock.Catch({ {13422, 1} })
    local s = T.Session()
    eq(s.catches, 1, "one catch")
    eq(s.items[13422], 1, "one eel")
end)

test("non-fishing loot (mobs, chests) is ignored", function()
    T.Reset()
    Mock.Catch({ {13422, 5} }, 0, false)
    eq(T.Session().catches, 0, "no catch recorded")
    eq(T.Session().items[13422], nil, "no items recorded")
end)

test("active time: 20 catches every 15 s = 300 s", function()
    T.Reset()
    FishFor(20, 15, AZSHARA)
    -- first catch counts a 15 s estimate, the next 19 add 15 s each
    eq(T.Session().active, 300, "active seconds")
    eq(T.Session().catches, 20, "catches")
end)

test("idle breaks do not count (AFK 20 min, then fish again)", function()
    T.Reset()
    FishFor(10, 15, AZSHARA)
    local before = T.Session().active
    Mock.Advance(20 * 60)
    check(T.IsIdle(), "session is idle during the break")
    eq(T.ActiveSeconds(), before, "running time frozen while idle")
    Mock.Catch({ {13422, 1} })
    eq(T.Session().active, before + 15, "only a 15 s estimate added after the break")
end)

test("coins from fishing loot are added to the session", function()
    T.Reset()
    FishFor(10, 15, AZSHARA, 5)
    eq(T.Session().money, 70, "two catches with 35 copper each")
end)

test("rate per minute / hour / custom minutes are consistent", function()
    T.Reset()
    FishFor(40, 15, AZSHARA)
    FishingCoachDB.timeUnit = "hour";   local h = T.Rate()
    FishingCoachDB.timeUnit = "minute"; local m = T.Rate()
    FishingCoachDB.timeUnit = "custom"; FishingCoachDB.customMinutes = 30; local c = T.Rate()
    FishingCoachDB.timeUnit = "hour"
    check(h > 0, "hourly rate positive")
    near(h, m * 60, 1e-6, "hour = 60 x minute")
    near(c, h / 2, 1e-6, "30 min = half an hour")
    near(h, T.TotalValue() / T.ActiveSeconds() * 3600, 1e-6, "hour = value / time")
end)

test("Auctionator price is used when higher than vendor, minus 5% AH cut", function()
    Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function(_, id)
        return ({ [13422] = 7000, [13757] = 2 })[id]
    end } } }
    local p, src = P.Get(13422)
    eq(src, "Auctionator"); eq(p, 6650, "7000 minus 5%")
    FishingCoachDB.applyAHCut = false
    eq((P.Get(13422)), 7000, "without AH cut")
    FishingCoachDB.applyAHCut = true
    local lp, lsrc = P.Get(13757)
    eq(lsrc, "Vendor", "AH below vendor falls back to vendor"); eq(lp, 8)
end)

test("TSM is used when Auctionator has no price", function()
    TSM_API = { GetCustomPriceValue = function(src, itemString)
        eq(src, "DBMarket", "TSM source"); return itemString == "i:13893" and 2000 or nil
    end }
    local p, src = P.Get(13893)
    eq(src, "TSM"); eq(p, 1900)
end)

test("soulbound items always use vendor price", function()
    local p, src = P.Get(90002)
    eq(src, "Vendor"); eq(p, 500)
end)

test("manual price overrides every other source", function()
    P.SetOverride(13422, 12345)
    local p, src = P.Get(13422)
    eq(src, "Manual"); eq(p, 12345)
    P.SetOverride(13422, nil)
    eq(select(2, P.Get(13422)), "Auctionator", "override cleared")
end)

test("vendor-only setting ignores auction addons", function()
    FishingCoachDB.priceSource = "vendor"
    eq(select(2, P.Get(13422)), "Vendor")
    FishingCoachDB.priceSource = "auto"
end)

test("spot ranking: seeds ranked by value, own zone data replaces the estimate", function()
    wipe(FishingCoachDB.zoneStats)
    T.Reset()
    Mock.mapID = 1447
    FishFor(39, 15, AZSHARA)
    local function find(list, zone) for _, e in ipairs(list) do if e.zone == zone then return e end end end
    local list = R.Rank()
    eq(find(list, "Azshara").learned, false, "39 catches: still an estimate")
    FishFor(1, 15, AZSHARA)
    list = R.Rank()
    local az = find(list, "Azshara")
    eq(az.learned, true, "40 catches: uses your data")
    eq(az.catches, 40)
    near(az.perHour, T.ItemsValue(FishingCoachDB.zoneStats[1447].items) / FishingCoachDB.zoneStats[1447].seconds * 3600, 1e-6, "per hour from own data")
    for i = 2, #list do
        if list[i - 1].canFish == list[i].canFish then
            check(list[i - 1].perHour >= list[i].perHour, "sorted by gold per hour")
        end
    end
end)

test("new Forever zone (not in seed data) gets ranked from your catches, micro map rolls up", function()
    Mock.mapID = 99002 -- micro map inside "Riverglades"
    FishFor(45, 20, { { {90001, 1} } })
    local found
    for _, e in ipairs(R.Rank()) do if e.zone == "Riverglades" then found = e end end
    check(found, "Riverglades listed")
    eq(found.learned, true)
    eq(FishingCoachDB.zoneStats[99001].catches, 45, "stored under the zone map, not the micro map")
    Mock.mapID = 1447
end)

test("skill filter marks spots you cannot fish yet", function()
    Mock.skill = { rank = 150, max = 150, mod = 0 }
    local list = R.Rank()
    for _, e in ipairs(list) do
        if e.learned then
            check(e.canFish, e.zone .. ": your own catches prove you can fish there")
        elseif e.minSkill and e.minSkill > 150 then
            check(not e.canFish, e.zone .. " should be too hard")
        end
    end
    check(list[1].canFish, "fishable spots first")
    Mock.skill = { rank = 300, max = 300, mod = 25 }
end)

test("day/night and season change which fish the estimate counts", function()
    local function has(zone, id)
        for _, e in ipairs(R.Rank()) do
            if e.zone == zone and not e.learned then
                for _, l in ipairs(e.loot) do if l.id == id then return true end end
            end
        end
        return false
    end
    Mock.hour = 23
    check(has("Winterspring", 13759), "Nightfin at night"); check(not has("Winterspring", 13760), "no Sunscale at night")
    Mock.hour = 12
    check(has("Winterspring", 13760), "Sunscale at day"); check(not has("Winterspring", 13759), "no Nightfin at day")
    Mock.month = 1
    check(has("Feralas", 13755), "Winter Squid in January"); check(not has("Feralas", 13756), "no Summer Bass in January")
    Mock.month = 7
    check(has("Feralas", 13756), "Summer Bass in July")
end)

test("context tips react to lure, skill cap and Sunday Extravaganza", function()
    local function anyTip(pat)
        for _, t in ipairs(R.ContextTips()) do if t.text:find(pat) then return true end end
        return false
    end
    Mock.lure = false
    check(anyTip("No lure"), "no-lure warning")
    Mock.lure = true
    check(not anyTip("No lure"), "no warning with lure")
    Mock.pole = nil
    check(anyTip("No fishing pole"), "no-pole warning")
    Mock.pole = 6256
    Mock.skill = { rank = 150, max = 150, mod = 0 }
    check(anyTip("train Expert"), "skill cap tip")
    Mock.skill = { rank = 300, max = 300, mod = 25 }
    Mock.weekday, Mock.hour = 1, 15
    check(anyTip("running now"), "Extravaganza running")
    Mock.weekday, Mock.hour = 4, 14
end)

test("secret values from the client are skipped without errors", function()
    T.Reset()
    Mock.secretLinks = true
    Mock.Catch({ {13422, 1} })
    Mock.secretLinks = false
    eq(T.Session().catches, 1, "catch still counted")
    eq(T.Session().items[13422], nil, "secret item not read")
end)

test("newer client interface prints a one-time notice", function()
    Mock.interface = 16002
    wipe(Mock.printed)
    Mock.Fire("PLAYER_LOGIN")
    Mock.Fire("PLAYER_LOGIN")
    local n = 0
    for _, line in ipairs(Mock.printed) do if line:find("16002") then n = n + 1 end end
    eq(n, 1, "notice printed once")
    Mock.interface = nil
end)

test("Auctionator scans update prices and every view automatically", function()
    -- Fake Auctionator with the same API as Auctionator 347 (RegisterForDBUpdate etc.).
    local ahdb, callbacks = { [13422] = 1000, [13757] = 2 }, {}
    Auctionator = { API = { v1 = {
        GetAuctionPriceByItemID = function(_, id) return ahdb[id] end,
        GetAuctionAgeByItemID = function(_, id) return ahdb[id] and 0 or nil end,
        RegisterForDBUpdate = function(caller, cb)
            eq(caller, "FishingCoach", "caller ID"); callbacks[#callbacks + 1] = cb
        end,
    } } }
    Mock.Fire("ADDON_LOADED", "Auctionator")
    Mock.Fire("ADDON_LOADED", "Auctionator")
    eq(#callbacks, 1, "hooked exactly once")
    check(P.IsHooked(), "hook reported")

    ns.UI.Toggle("spots")
    local origRefresh, redraws = ns.UI.Refresh, 0
    ns.UI.Refresh = function(...) redraws = redraws + 1; return origRefresh(...) end
    eq((P.Get(13422)), 950, "old AH price (1000 - 5%)")

    -- A scan finds a new price: Fishing Coach picks it up and redraws without any click.
    ahdb[13422] = 9000
    wipe(Mock.printed)
    callbacks[1](); Mock.FlushTimers()
    eq((P.Get(13422)), 8550, "new AH price used")
    eq(P.lastReason, "scan")
    check(redraws >= 1, "window redrawn after the scan")
    local msgs = 0
    for _, l in ipairs(Mock.printed) do if l:find("Prices updated from Auctionator") then msgs = msgs + 1 end end
    eq(msgs, 1, "one chat message")
    callbacks[1](); callbacks[1](); Mock.FlushTimers()
    msgs = 0
    for _, l in ipairs(Mock.printed) do if l:find("Prices updated") then msgs = msgs + 1 end end
    eq(msgs, 1, "no message spam for repeated scan callbacks in one AH visit")
    check(FishingCoachMainFrame.priceStatus:GetText():find("^Auctionator %d+/%d+"), "status: " .. FishingCoachMainFrame.priceStatus:GetText())

    -- Fallback: closing the Auction House refreshes too (TSM users).
    Mock.Fire("AUCTION_HOUSE_CLOSED")
    eq(P.lastReason, "ah")
    wipe(Mock.printed)
    callbacks[1](); Mock.FlushTimers()
    check(Mock.printed[1] and Mock.printed[1]:find("Prices updated from Auctionator"), "next AH visit announces again")

    -- Manual button in the title bar and /fcoach prices.
    local btn
    for _, f in ipairs(Mock.frames) do
        if f.__parent == FishingCoachMainFrame and f.__text == "Refresh prices" then btn = f end
    end
    check(btn, "Refresh prices button exists")
    wipe(Mock.printed)
    btn.__scripts.OnClick(btn, "LeftButton"); Mock.FlushTimers()
    eq(P.lastReason, "manual")
    check(Mock.printed[1] and Mock.printed[1]:find("of %d+ fish have Auction House prices"), "coverage message: " .. tostring(Mock.printed[1]))
    SlashCmdList.FISHINGCOACH("prices")
    eq(P.lastReason, "manual")
    Mock.Advance(125)
    check(FishingCoachMainFrame.priceStatus:GetText() and P.ShortStatus():find("2m ago"), "age shown: " .. P.ShortStatus())

    ns.UI.Refresh = origRefresh
    ahdb[13422] = 7000 -- back to the value the later tests expect
end)

test("catch log shows the AH price exactly as Auctionator has it (real case from Wetlands)", function()
    -- Real data from the owner's game: Auctionator 'last seen minimum' prices (copper per unit).
    local prev = Auctionator
    local ahdb = { [6358] = 194, [6359] = 24, [6361] = 4 }
    Auctionator = { API = { v1 = {
        GetAuctionPriceByItemID = function(_, id) return ahdb[id] end,
        GetAuctionAgeByItemID = function(_, id) return ahdb[id] and 0 or nil end,
    } } }
    T.Reset()
    Mock.mapID = 1437
    -- The owner's real session: Albacore x4, Blackmouth x1, Message in a Bottle, Waterlogged Crate.
    for _, catch in ipairs({ { {6361, 1} }, { {6361, 1} }, { {6307, 1} }, { {6361, 1} }, { {6358, 1} }, { {6352, 1} }, { {6361, 1} } }) do
        Mock.Advance(25); Mock.Catch(catch)
    end
    local d = P.GetDetail(6358)
    eq(d.market, 194, "market = Auctionator price, untouched")
    eq(d.value, 184, "counted value = 194 minus 5% (rounded down)")
    eq(d.cut, 10, "cut amount")
    eq(d.source, "Auctionator")

    ns.UI.Toggle("session"); ns.UI.Refresh()
    local plain = function(s) return (s:gsub("|T[^|]+|t", "")) end
    local rows = {}
    for _, f in ipairs(Mock.frames) do
        if f.count and f.name and f:IsShown() then rows[f.name.__text] = plain(f.count.__text) .. " = " .. plain(f.total.__text) end
    end
    REPORT("    Catch log rows: " .. table.concat((function() local t = {} for k, v in pairs(rows) do t[#t + 1] = k .. ": " .. v end table.sort(t) return t end)(), " | "))
    check(rows["Oily Blackmouth"] and rows["Oily Blackmouth"]:find("^x1  @ 1 94 |cff33ff33AH|r = 1 84$"), "Blackmouth row: " .. tostring(rows["Oily Blackmouth"]))
    check(rows["Raw Rainbow Fin Albacore"] and rows["Raw Rainbow Fin Albacore"]:find("^x4  @ 4 |cff33ff33AH|r = 12$"), "Albacore row: " .. tostring(rows["Raw Rainbow Fin Albacore"]))
    check(rows["Message in a Bottle"] and rows["Message in a Bottle"]:find("vendor"), "no AH data -> vendor")

    -- With the AH cut off, totals equal the AH price exactly.
    FishingCoachDB.applyAHCut = false
    eq((P.Get(6358)), 194, "no cut: counted = AH price")
    FishingCoachDB.applyAHCut = true

    -- After a new scan the log uses the new price at once.
    ahdb[6358] = 250
    ns.UI.Refresh()
    for _, f in ipairs(Mock.frames) do
        if f.count and f.name and f.name.__text == "Oily Blackmouth" then
            check(plain(f.count.__text):find("@ 2 50"), "updated price: " .. plain(f.count.__text))
        end
    end
    Auctionator = prev
    Mock.mapID = 1447
end)

local function inMainWindow(f)
    local p = f.__parent
    while p do if p == FishingCoachMainFrame then return true end p = p.__parent end
    return false
end

test("AH cut toggle lives on the Settings tab and updates the values on screen", function()
    T.Reset()
    Mock.mapID = 1447
    FishFor(4, 15, { { {13422, 1} } }) -- 4 Stonescale Eels, AH price 7000c each (fake Auctionator)
    FishingCoachDB.applyAHCut = true
    ns.UI.Toggle("session"); ns.UI.Refresh()
    for _, f in ipairs(Mock.frames) do
        check(not (f.label and f.label.__text == "Count 5% AH cut"), "no AH cut toggle on the Session tab any more")
    end
    local function eelRow()
        ns.UI.Toggle("session"); ns.UI.Refresh()
        for _, f in ipairs(Mock.frames) do
            if f.count and f.name and f:IsShown() and f.name.__text == "Stonescale Eel" then
                return (f.count.__text:gsub("|T[^|]+|t", "")), (f.total.__text:gsub("|T[^|]+|t", ""))
            end
        end
    end
    local each, total = eelRow()
    check(each:find("@ 70 |", 1, true), "price each = AH price: " .. each)
    eq(total, "2 66", "total after cut: 4 x 66s50c = 2g 66s")
    local rateOn = T.Rate()

    ns.UI.Toggle("settings"); ns.UI.Refresh()
    local cb
    for _, f in ipairs(Mock.frames) do
        if f.__kind == "CheckButton" and f.label and f.label.__text == "Subtract 5% Auction House cut"
            and inMainWindow(f) and f:IsShown() then cb = f end
    end
    check(cb, "toggle is on the Settings tab")
    cb:SetChecked(false); cb.__scripts.OnClick(cb, "LeftButton"); Mock.FlushTimers()
    eq(FishingCoachDB.applyAHCut, false, "setting switched off")
    each, total = eelRow()
    check(each:find("@ 70 |", 1, true), "price each unchanged: " .. each)
    eq(total, "2 80", "total at full AH price: 4 x 70s = 2g 80s")
    near(T.Rate(), rateOn / 0.95, rateOn * 0.001, "gold per hour rises by the cut")
    FishingCoachDB.applyAHCut = true
    eq(select(2, eelRow()), "2 66", "total after cut again")
end)

test("update notice banner: WoW patched, Fishing Coach updated, dismiss, copyable link", function()
    ns.UI.Toggle("session"); ns.UI.Refresh()
    local banner = FishingCoachMainFrame.banner
    check(not banner:IsShown(), "no banner normally")

    -- WoW: Forever patched to a newer interface than Fishing Coach was made for.
    Mock.interface = 16002
    ns.UI.Refresh()
    check(banner:IsShown(), "banner shown after a WoW patch")
    check(banner.text.__text:find("interface 16002") and banner.text.__text:find("CurseForge"), banner.text.__text)
    banner.close.__scripts.OnClick(banner.close, "LeftButton"); Mock.FlushTimers()
    check(not banner:IsShown(), "dismissed")
    ns.UI.Refresh()
    check(not banner:IsShown(), "stays dismissed for this WoW version")
    Mock.interface = 16003
    ns.UI.Refresh()
    check(banner:IsShown(), "comes back for the next WoW patch")
    banner.close.__scripts.OnClick(banner.close, "LeftButton")
    Mock.interface = nil

    -- Fishing Coach itself updated between logins.
    local savedVersion = ns.version
    ns.version = "1.0.1"; Mock.Fire("PLAYER_LOGIN")
    ns.UI.Refresh()
    check(not banner:IsShown(), "first seen version: no notice")
    ns.version = "1.0.2"; Mock.Fire("PLAYER_LOGIN")
    ns.UI.Refresh()
    check(banner:IsShown() and banner.text.__text:find("v1.0.1 %-> v1.0.2"), "updated notice: " .. tostring(banner.text.__text))
    banner.close.__scripts.OnClick(banner.close, "LeftButton"); Mock.FlushTimers()
    ns.UI.Refresh()
    check(not banner:IsShown(), "updated notice dismissed")
    ns.version = savedVersion

    -- Settings shows the update link in a read-only box.
    ns.UI.Toggle("settings"); ns.UI.Refresh()
    local box
    for _, f in ipairs(Mock.frames) do
        if f.__kind == "EditBox" and f.__text == ns.GameVersion.UPDATE_URL then box = f end
    end
    check(box, "update link box on Settings")
    box:SetText("typed over it"); box.__scripts.OnTextChanged(box)
    eq(box:GetText(), ns.GameVersion.UPDATE_URL, "link cannot be edited")
end)

test("version check: shares only the version, tells about newer ones, resists abuse, can be off", function()
    local VC = ns.VersionCheck
    local saved = ns.version
    local sent, inGuild, groupSize, raid, instance, lockdown = {}, true, 0, false, false, false
    C_ChatInfo = {
        RegisterAddonMessagePrefix = function(p) check(#p <= 16, "prefix fits") return true end,
        SendAddonMessage = function(p, text, channel) sent[#sent + 1] = channel .. " " .. p .. " " .. text; return 0 end,
        InChatMessagingLockdown = function() return lockdown end,
    }
    IsInGuild = function() return inGuild end
    IsInGroup = function(c) eq(c, 1, "home group only"); return groupSize > 0 end
    IsInRaid = function(c) eq(c, 1, "home raid only"); return raid end
    GetNumGroupMembers = function() return groupSize end
    IsInInstance = function() return instance end
    local function hear(v, channel) Mock.Fire("CHAT_MSG_ADDON", "FishingCoach", "V:" .. v, channel or "GUILD", "Someone-Realm") end
    local function printed(pat)
        local n = 0
        for _, l in ipairs(Mock.printed) do if l:find(pat) then n = n + 1 end end
        return n
    end

    -- Comparing versions; release tags have a "v", dev copies and betas never take part.
    eq(VC.Clean("v1.2.0"), "1.2.0"); eq(VC.Clean("dev"), "dev")
    eq(VC.Compare("1.10.0", "1.9.9"), 1); eq(VC.Compare("v1.1.1", "1.1.1"), 0); eq(VC.Compare("1.1.0", "1.1.1"), -1)
    eq(VC.Compare("dev", "1.1.1"), nil); eq(VC.Compare("1.2.0-beta1", "1.1.1"), nil)
    ns.version = "dev"; Mock.Fire("PLAYER_LOGIN")
    eq(#sent, 0, "a dev copy sends nothing")

    -- Login: exactly one guild message with nothing but the version.
    FishingCoachDB.lastSeenVersion = "v1.1.1" -- as stored by v1.1.1
    ns.version = "1.1.1"; Mock.Advance(100); Mock.Fire("PLAYER_LOGIN")
    eq(table.concat(sent, "|"), "GUILD FishingCoach V:1.1.1", "login message")
    eq(FishingCoachDB.updatedFrom, nil, "v1.1.1 and 1.1.1 are the same version: no false 'updated' notice")

    -- A guild member has a newer version: chat line, banner, minimap tooltip.
    ns.UI.Toggle("session")
    wipe(Mock.printed); sent = {}
    hear("1.2.0"); hear("1.2.0")
    eq(printed("1%.2%.0|r is available %(you have 1%.1%.1%)"), 1, "told once in chat")
    local banner = FishingCoachMainFrame.banner
    check(banner:IsShown() and banner.text.__text:find("1.2.0", 1, true), "banner: " .. banner.text.__text)
    FishingCoach_OnAddonCompartmentEnter(nil, UIParent)
    check(table.concat(GameTooltip.lines, "|"):find("Version 1.2.0 is available", 1, true), "minimap tooltip")
    eq(#sent, 0, "no answer to a newer version")

    -- Still told at the next login; closing the banner silences this version, not the next one.
    wipe(Mock.printed); Mock.Fire("PLAYER_LOGIN")
    eq(VC.Newer(), "1.2.0", "remembered over logins")
    banner.close.__scripts.OnClick(banner.close, "LeftButton"); Mock.FlushTimers()
    eq(VC.Newer(), nil, "dismissed"); ns.UI.Refresh(); check(not banner:IsShown(), "banner gone")
    hear("1.2.0"); eq(VC.Newer(), nil, "stays dismissed")
    hear("1.3.0"); eq(VC.Newer(), "1.3.0", "a later version is announced again")
    hear("1.2.0"); eq(FishingCoachDB.newerVersion, "1.3.0", "an older newer-version doesn't replace it")

    -- Nonsense and pranks are ignored.
    for _, bad in ipairs({ "99.0.0", "1.4", "1.4.0 visit evil.example", "abc", "", "1.4.0.1", "-1.0.0", "1.999.0" }) do hear(bad) end
    Mock.Fire("CHAT_MSG_ADDON", "OtherAddon", "V:1.9.0", "GUILD", "X")
    Mock.Fire("CHAT_MSG_ADDON", "FishingCoach", "V:1.9.0", "WHISPER", "X")
    eq(FishingCoachDB.newerVersion, "1.3.0", "nothing accepted")

    -- Someone is behind: one answer, and never more than one message a minute.
    sent = {}; Mock.Advance(100)
    hear("1.0.1"); hear("1.1.0")
    eq(table.concat(sent, "|"), "GUILD FishingCoach V:1.1.1", "one answer")
    Mock.Advance(20)
    Mock.loot = nil
    for _, f in ipairs(Mock.frames) do -- without running timers, to look at the delay
        if f.__events.CHAT_MSG_ADDON then f.__scripts.OnEvent(f, "CHAT_MSG_ADDON", "FishingCoach", "V:1.1.0", "GUILD", "X") end
    end
    check(Mock.lastDelay >= 42, "answer waits out the minute: " .. Mock.lastDelay)
    hear("1.1.1") -- somebody with our version answers first
    eq(#sent, 1, "then we stay quiet")

    -- Group: on joining and when it grows, in the right channel; never in instances or lockdown.
    sent = {}; Mock.Advance(100); groupSize = 2; Mock.Fire("GROUP_ROSTER_UPDATE")
    Mock.Fire("GROUP_ROSTER_UPDATE")
    eq(table.concat(sent, "|"), "PARTY FishingCoach V:1.1.1", "party told once")
    sent = {}; raid, groupSize = true, 10; Mock.Fire("GROUP_ROSTER_UPDATE")
    eq(table.concat(sent, "|"), "RAID FishingCoach V:1.1.1", "raid")
    sent = {}; Mock.Advance(100); instance = true; groupSize = 12; Mock.Fire("GROUP_ROSTER_UPDATE"); hear("1.0.0", "RAID")
    instance, lockdown = false, true; groupSize = 14; Mock.Fire("GROUP_ROSTER_UPDATE"); hear("1.0.0")
    eq(#sent, 0, "silent in instances and lockdown")
    lockdown, inGuild, raid, groupSize = false, false, false, 0
    Mock.Advance(100); Mock.Fire("PLAYER_LOGIN")
    eq(#sent, 0, "no guild, no group: nothing sent")

    -- Switched off in Settings: nothing sent, nothing heard, no notice.
    inGuild = true
    local cb
    for _, f in ipairs(Mock.frames) do
        if f.__kind == "CheckButton" and f.label and f.label.__text == "Tell me about new versions" and inMainWindow(f) then cb = f end
    end
    check(cb and cb:GetChecked(), "switch on the Settings tab, on by default")
    cb:SetChecked(false); cb.__scripts.OnClick(cb, "LeftButton"); Mock.FlushTimers()
    Mock.Advance(100); Mock.Fire("PLAYER_LOGIN"); hear("1.4.0"); hear("1.0.0")
    eq(#sent, 0, "off: nothing sent"); eq(FishingCoachDB.newerVersion, "1.3.0", "off: nothing heard"); eq(VC.Newer(), nil, "off: no notice")
    cb:SetChecked(true); cb.__scripts.OnClick(cb, "LeftButton"); Mock.FlushTimers()
    eq(#sent, 1, "on again")

    -- After updating, the notice is gone and "updated" shows versions with a single v.
    ns.version = "1.3.0"; Mock.Fire("PLAYER_LOGIN")
    eq(FishingCoachDB.newerVersion, nil, "cleared after updating")
    FishingCoachDB.updatedFrom = "v1.1.1"
    check(ns.GetNotice().text:find("v1.1.1 -> v1.3.0", 1, true) and not ns.GetNotice().text:find("vv"), ns.GetNotice().text)

    FishingCoachDB.updatedFrom, FishingCoachDB.lastSeenVersion = nil, nil
    C_ChatInfo, IsInGuild, IsInGroup, IsInRaid, GetNumGroupMembers, IsInInstance = nil, nil, nil, nil, nil, nil
    ns.version = saved
end)

test("Tips tab: gear you have (highlighted), on alts, missing now first, later last", function()
    local function advice()
        local t = {}
        for _, a in ipairs(R.GearAdvice()) do
            t[#t + 1] = { status = a.status, id = a.itemID, text = (a.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) }
        end
        return t
    end
    local function find(list, pattern)
        for _, a in ipairs(list) do if a.text:find(pattern) then return a end end
    end
    local savedPole = Mock.pole
    wipe(FishingCoachDB.inventory)

    -- Alliance, skill 300, basic pole equipped, nothing in bags.
    Mock.playerName = "Forza"
    Mock.skill, Mock.faction, Mock.pole, Mock.bags, Mock.equipped, Mock.glovesEnchant =
        { rank = 300, max = 300, mod = 0 }, "Alliance", 6256, {}, {}, nil
    local t = advice()
    eq(find(t, "^Have: Fishing Pole %(%+0%)%.$").status, "have", "basic pole shown as owned")
    local a = find(t, "^Better pole: Arcanite Fishing Pole %(%+35, yours %+0%)%. Stranglethorn Fishing Extravaganza")
    eq(a and a.status, "missing", "pole upgrade missing")
    check(not find(t, "FC%-5000"), "Horde-only pole hidden for Alliance")
    check(find(t, "^Missing: lures%. Strongest for you: Aquadynamic Fish Attractor %(%+100%).*Cheaper: Nightcrawlers"), "lures")
    check(find(t, "^Missing: Fishing Rack%. Blueprint: Fishing Rack drops from Gelihast in Blackfathom Deeps"), "rack")
    check(find(t, "^Missing: Lucky Fishing Hat %(%+5%)%. Stranglethorn Fishing Extravaganza: turn in Keefer's Angelfish"), "hat")
    check(find(t, "^Missing: Enchant Gloves %- Fishing %(%+2%) on your gloves"), "gloves enchant")

    -- Own some gear: highlighted as "have" with counts.
    Mock.bags = { [6530] = 20, [279965] = 2 }
    Mock.equipped = { [19972] = true }
    Mock.glovesEnchant = "845"
    Mock.Fire("BAG_UPDATE_DELAYED")
    t = advice()
    eq(find(t, "^Have: Nightcrawlers x20 %(%+50%)%.").status, "have")
    eq(find(t, "^Stronger lure: Aquadynamic Fish Attractor %(%+100, your best %+50%)").status, "missing")
    eq(find(t, "^Have: Fishing Rack x2: catches uncommon fish for 1 hour").status, "have")
    eq(find(t, "^Have: Lucky Fishing Hat %(%+5%)%.").status, "have")
    eq(find(t, "^Have: Enchant Gloves %- Fishing %(%+2%) on your gloves").status, "have")

    -- Account-wide: an alt carries tradable gear -> "On Alt: ... Mail it".
    Mock.playerName = "Forzalt"
    Mock.bags = { [279966] = 1, [6533] = 10, [19970] = 1 } -- Hut, Attractors, Arcanite pole (soulbound)
    Mock.pole = 6256
    Mock.Fire("PLAYER_LOGIN"); Mock.FlushTimers()
    check(FishingCoachDB.inventory["Forzalt-TestRealm"].items[279966] == 1, "alt's gear remembered")
    Mock.playerName = "Forza"
    Mock.bags = { [6530] = 20, [279965] = 2 }
    t = advice()
    a = find(t, "^On Forzalt: Missing: Fishing Hut%. Mail it to this character")
    eq(a and a.status, "alt", "Fishing Hut on the alt")
    a = find(t, "^On Forzalt: Stronger lure: Aquadynamic Fish Attractor")
    eq(a and a.status, "alt", "Attractors on the alt")
    a = find(t, "^Better pole: Arcanite Fishing Pole")
    eq(a and a.status, "missing", "soulbound Arcanite on the alt can't be mailed: still missing here")

    -- Horde, skill 120: things needing more skill are 'later'.
    Mock.skill, Mock.faction, Mock.pole, Mock.bags, Mock.equipped = { rank = 120, max = 150, mod = 0 }, "Horde", 6365, {}, {}
    wipe(FishingCoachDB.inventory)
    t = advice()
    eq(find(t, "^Better pole: Nat Pagle's Extreme Angler FC%-5000 %(%+25, yours %+5%)").status, "missing")
    eq(find(t, "^At skill 300: Arcanite Fishing Pole").status, "later")
    eq(find(t, "^At skill 140: Fishing Rack").status, "later")

    -- Tips tab: first page = missing-now, then owned (green + check), later at the end.
    Mock.skill, Mock.faction = { rank = 300, max = 300, mod = 25 }, "Alliance"
    -- Owns pole, lures, camping items and hat; missing boots, line and gloves enchant.
    Mock.pole, Mock.equipped, Mock.glovesEnchant = 19970, { [19972] = true }, nil
    Mock.bags = { [6533] = 10, [279967] = 1, [279965] = 1, [279966] = 1 }
    ns.UI.Toggle("tips"); ns.UI.Refresh()
    local rows = {}
    for _, f in ipairs(Mock.frames) do
        if f.check and f.icon and f.text and f:IsShown() then rows[#rows + 1] = f end
    end
    eq(#rows, 7, "7 rows on the first page")
    local order = {}
    for _, r in ipairs(rows) do order[#order + 1] = r.status or "tip" end
    REPORT("    Tips page 1 order: " .. table.concat(order, ", "))
    local seenHave = false
    for _, s in ipairs(order) do
        if s == "have" then seenHave = true end
        check(not (seenHave and s == "missing"), "missing gear comes before owned gear")
        check(s ~= "later", "nothing for a higher skill on page 1")
    end
    local haveRows = 0
    for _, r in ipairs(rows) do
        if r.status == "have" then
            haveRows = haveRows + 1
            check(r.bg:IsShown() and r.check:IsShown(), "owned row highlighted with a check mark")
            eq(r.check.__texture, [[Interface\RaidFrame\ReadyCheck-Ready]], "green check mark")
        elseif r.status == "missing" then
            check(not r.check:IsShown(), "no check mark on missing gear")
        end
    end
    eq(order[1], "missing", "missing gear first")
    check(haveRows >= 3, "owned gear on page 1: " .. haveRows)
    Mock.pole, Mock.bags, Mock.equipped, Mock.glovesEnchant = savedPole, {}, {}, nil
end)

test("How to use tab opens on the very first launch only", function()
    FishingCoachDB.seenGuide = false
    if FishingCoachMainFrame then FishingCoachMainFrame:Hide() end
    Mock.Fire("PLAYER_LOGIN"); Mock.FlushTimers()
    check(FishingCoachMainFrame:IsShown(), "window opened by itself on first launch")
    eq(FishingCoachDB.lastTab, "guide", "on the How to use tab")
    eq(FishingCoachDB.seenGuide, true, "remembered")
    local startBtn
    for _, f in ipairs(Mock.frames) do if f.__text == "Start fishing" then startBtn = f end end
    check(startBtn, "Start fishing button")
    startBtn.__scripts.OnClick(startBtn, "LeftButton")
    eq(FishingCoachDB.lastTab, "session", "Start fishing goes to the Session tab")
    FishingCoachMainFrame:Hide()
    Mock.Fire("PLAYER_LOGIN"); Mock.FlushTimers()
    check(not FishingCoachMainFrame:IsShown(), "not opened again on the next login")
    SlashCmdList.FISHINGCOACH("guide")
    eq(FishingCoachDB.lastTab, "guide", "/fcoach guide opens it")
end)

test("click a spot: world map opens on the zone with an X at the spot", function()
    local MP = ns.MapPin
    local function lastPrint() return Mock.printed[#Mock.printed] or "" end
    local function find(zone)
        for _, e in ipairs(R.Rank()) do if e.zone == zone then return e end end
    end
    WorldMapFrame:Hide()
    Mock.inCombat = false

    -- 1. Your own catches pin the marker to where you actually fish.
    Mock.mapID, Mock.pos = 1437, { 0.12, 0.56 }
    FishFor(6, 15, { { {6358, 1} } })
    Mock.pos = { 0.30, 0.30 }
    FishFor(2, 15, { { {6358, 1} } }) -- a couple of catches elsewhere don't move the favourite
    local fx, fy, n = T.FavouriteSpot(FishingCoachDB.zoneStats[1437])
    near(fx, 4.5 / 40, 1e-9, "favourite cell x"); near(fy, 22.5 / 40, 1e-9, "favourite cell y"); eq(n, 6)
    local wet = find("Wetlands")
    eq(wet.posSource, "yours", "Wetlands uses your spot")

    -- Click the Wetlands row on the Spots tab (high Blackmouth price puts it on top).
    P.SetOverride(6358, 5000000); Mock.FlushTimers()
    ns.UI.Toggle("spots"); ns.UI.Refresh()
    local row
    for _, f in ipairs(Mock.frames) do
        if f.entry and f.entry.zone == "Wetlands" and f.__scripts.OnClick and f:IsShown() then row = f end
    end
    check(row, "Wetlands row on the Spots tab")
    wipe(Mock.printed)
    row.__scripts.OnClick(row, "LeftButton"); Mock.FlushTimers()
    check(WorldMapFrame:IsShown() and WorldMapFrame:GetMapID() == 1437, "world map opened on Wetlands")
    local m = MP.GetMarker()
    check(m and m:IsShown(), "X shown")
    eq(m:GetParent(), WorldMapFrame.canvas, "X drawn on the map canvas")
    local pt = m.__point
    eq(pt[1], "CENTER"); eq(pt[3], "TOPLEFT")
    near(pt[4], 1000 * 4.5 / 40, 1e-6, "x position on canvas"); near(pt[5], -667 * 22.5 / 40, 1e-6, "y position on canvas")
    check(lastPrint():find("Marked Wetlands") and lastPrint():find("your spot"), lastPrint())

    -- 2. Switching the map to another zone hides the X; back again shows it.
    WorldMapFrame:SetMapID(1413)
    check(not m:IsShown(), "hidden on another map")
    WorldMapFrame:SetMapID(1437)
    check(m:IsShown(), "back on Wetlands")

    -- 3. A seed spot with an approximate position (no catches there).
    local tan = find("Tanaris")
    eq(tan.posSource, "approximate")
    MP.Show(tan); Mock.FlushTimers()
    eq(WorldMapFrame:GetMapID(), 1446, "map switched to Tanaris")
    check(m:IsShown(), "X on Tanaris")
    check(lastPrint():find("approximate"), lastPrint())

    -- 4. A spot without any known position: map opens, no X, helpful message.
    local hint = find("The Hinterlands")
    eq(hint.x, nil, "no guessed position")
    MP.Show(hint); Mock.FlushTimers()
    eq(WorldMapFrame:GetMapID(), 1425, "map opened on the Hinterlands")
    check(not m:IsShown(), "no X without a position")
    check(lastPrint():find("Fish there once"), lastPrint())

    -- 5. In combat the map can't be opened: the X is kept for later.
    WorldMapFrame:Hide()
    Mock.inCombat = true
    MP.Show(tan); Mock.FlushTimers()
    check(not WorldMapFrame:IsShown(), "map not opened in combat")
    check(lastPrint():find("after combat"), lastPrint())
    Mock.inCombat = false
    WorldMapFrame.__mapID = 1446; WorldMapFrame:Show()
    check(m:IsShown(), "X appears when the player opens the map later")

    -- 6. Right-click removes it; /fcoach clearmap too.
    m.__scripts.OnClick(m, "RightButton")
    check(not m:IsShown() and MP.GetTarget() == nil, "removed by right-click")
    MP.Show(tan); Mock.FlushTimers()
    SlashCmdList.FISHINGCOACH("clearmap")
    check(MP.GetTarget() == nil, "removed by /fcoach clearmap")

    -- For me cards are clickable too.
    ns.UI.Toggle("best"); ns.UI.Refresh()
    local card
    for _, f in ipairs(Mock.frames) do
        if f.entry and f.loot and f.__scripts.OnClick and f:IsShown() then card = f end
    end
    check(card, "For me card")
    card.__scripts.OnClick(card, "LeftButton"); Mock.FlushTimers()
    eq(MP.GetTarget().zone, card.entry.zone, "card click marks its zone")
    MP.Clear(); WorldMapFrame:Hide()
    P.SetOverride(6358, nil)
    Mock.pos, Mock.mapID = nil, 1447
end)

test("pole bonus the game leaves out is added, never counted twice (GitHub issue #1)", function()
    local saved = { Mock.skill, Mock.pole, Mock.lure, GetWeaponEnchantInfo }
    local base, worn = {}, {} -- tooltip lines: the item itself / as equipped
    local function lines(list)
        local out = { lines = {} }
        for _, t in ipairs(list) do out.lines[#out.lines + 1] = { leftText = t } end
        return out
    end
    C_TooltipInfo = {
        GetItemByID = function() return lines(base) end,
        GetInventoryItem = function() return lines(worn) end,
    }
    local function bonus(pole, reported, own, lure)
        Mock.pole, Mock.lure = pole, lure ~= nil
        Mock.skill = { rank = 255, max = 300, mod = reported }
        base = { "A Fishing Pole", "Requires Fishing (10)" }
        if own then base[#base + 1] = ("Equip: Increased Fishing +%d."):format(own) end
        worn = { unpack(base) }
        if lure then worn[#worn + 1] = ("Fishing Lure (+%d Fishing Skill) (9 min)"):format(lure) end
        return (select(3, ns.C.GetFishingSkill()))
    end

    -- The report: Strong Fishing Pole (+5), +75 lure, the game says 75.
    eq(bonus(6365, 75, 5, 75), 80, "+5 pole added to the +75 lure")
    eq(R.ForSkill(3).skill, 335, "effective skill 255 + 80")
    ns.UI.Toggle("best"); ns.UI.Refresh()
    local shown = false
    for _, f in ipairs(Mock.frames) do
        if f.header and f.cards and f.header.__text:find("335", 1, true) and f.header.__text:find("+80 from pole", 1, true) then shown = true end
    end
    check(shown, "For me tab shows 335 (+80 from pole, lure and gear)")

    eq(bonus(6365, 0, 5), 5, "pole without a lure")
    -- The game already includes the pole: nothing is added.
    eq(bonus(6365, 80, 5, 75), 80, "+5 pole already in")
    eq(bonus(6365, 5, 5), 5, "+5 pole already in, no lure")
    eq(bonus(19022, 25, 25), 25, "+25 pole already in must not become 50")
    eq(bonus(19022, 50, 25, 25), 50, "+25 pole and +25 lure already in")
    eq(bonus(19970, 145, 35, 100), 145, "pole, lure and other gear already in")
    -- Left out with the same-sized lure on.
    eq(bonus(19022, 25, 25, 25), 50, "+25 pole left out next to a +25 lure")
    eq(bonus(6256, 75, nil, 75), 75, "basic pole has no bonus")

    -- No readable tooltip (other languages): pole from our data, lure by enchant ID.
    C_TooltipInfo = nil
    Mock.pole, Mock.skill = 6365, { rank = 255, max = 300, mod = 75 }
    GetWeaponEnchantInfo = function() return true, 540000, 0, 265 end
    eq((select(3, ns.C.GetFishingSkill())), 80, "fallback without tooltips")
    Mock.skill.mod = 80
    eq((select(3, ns.C.GetFishingSkill())), 80, "fallback: already in")

    -- Not holding the pole: the game's number is left alone.
    Mock.pole, Mock.skill.mod = nil, 0
    eq((select(3, ns.C.GetFishingSkill())), 0, "no pole equipped")

    -- The deprecated lure function is gone: its replacement is used.
    GetWeaponEnchantInfo = nil
    C_PaperDollInfo = { GetTemporaryEnchantmentInfo = function() return { remainingTimeMs = 540000 } end }
    Mock.pole = 6365
    local hasPole, hasLure, ms = ns.C.GetPoleState()
    check(hasPole and hasLure and ms == 540000, "lure seen through C_PaperDollInfo")
    C_PaperDollInfo = nil
    Mock.skill, Mock.pole, Mock.lure, GetWeaponEnchantInfo = unpack(saved, 1, 4)
end)

test("HUD has a close button that hides it until shown again", function()
    FishingCoachDB.hud.shown, FishingCoachDB.hud.onlyWithPole = true, true
    Mock.pole = 6256
    ns.HUD.UpdateVisibility()
    local hud = ns.HUD.GetFrame()
    check(hud and hud:IsShown(), "HUD visible with a pole")
    local close
    for _, f in ipairs(Mock.frames) do
        if f.__parent == hud and f.__kind == "Button" then close = f end
    end
    check(close and close.__scripts.OnClick, "close button exists on the HUD")
    close.__scripts.OnClick(close, "LeftButton")
    check(not hud:IsShown(), "HUD hidden after clicking X")
    eq(FishingCoachDB.hud.shown, false, "stays hidden (saved)")
    Mock.Fire("PLAYER_EQUIPMENT_CHANGED")
    check(not hud:IsShown(), "re-equipping the pole does not bring it back")
    SlashCmdList.FISHINGCOACH("hud")
    check(hud:IsShown(), "/fcoach hud shows it again")
end)

test("'For me' tab: best fishable spots and the next spot worth unlocking", function()
    local savedStats = FishingCoachDB.zoneStats
    FishingCoachDB.zoneStats = {}
    Mock.skill = { rank = 290, max = 300, mod = 0 }
    P.SetOverride(13422, 50000) -- make Stonescale Eel (Feralas 300 / Azshara 330) the best money
    local r = R.ForSkill(3)
    eq(r.skill, 290, "effective skill")
    eq(#r.best, 3, "three fishable spots")
    for i, e in ipairs(r.best) do
        check(e.canFish, e.zone .. " must be fishable")
        if i > 1 then check(r.best[i - 1].perHour >= e.perHour, "sorted by gold per hour") end
    end
    check(r.nextGoal, "a next goal exists")
    eq(r.nextGoal.zone, "Feralas", "closest better-paying unlock")
    eq(r.gap, 10, "10 skill missing")
    check(r.gain > 0, "unlock pays more")
    check(R.BoostFor(r.gap):find("Shiny Bauble"), "a +25 lure covers 10 points")
    eq(R.BoostFor(150), nil, "too big for a lure")

    Mock.skill = { rank = 330, max = 375, mod = 25 }
    r = R.ForSkill(3)
    eq(r.nextGoal, nil, "nothing left to unlock at 355")

    Mock.skill = { rank = 10, max = 75, mod = 0 }
    r = R.ForSkill(3)
    eq(#r.best, 0, "beginner: no money spot yet")
    eq(r.nextGoal and r.nextGoal.minSkill, 75, "first unlock at 75")
    ns.UI.Toggle("best"); ns.UI.Refresh()

    Mock.skill = nil
    eq(R.ForSkill(3).rank, nil, "fishing not learned")
    ns.UI.Refresh()

    Mock.skill = { rank = 300, max = 300, mod = 25 }
    P.SetOverride(13422, nil)
    FishingCoachDB.zoneStats = savedStats
end)

test("Fishing Coach has a page in Options -> AddOns", function()
    eq(#Mock.settings.addonCategories, 1, "registered exactly once (PLAYER_LOGIN fired several times)")
    local cat = Mock.settings.addonCategories[1]
    eq(cat.name, "Fishing Coach", "category name")
    SlashCmdList.FISHINGCOACH("options")
    eq(Mock.settings.opened, cat:GetID(), "/fcoach options opens the page")
    check(SettingsPanel:IsShown(), "Options window shown")
    -- Every control on the page works and changes the shared settings.
    local panel = cat.frame
    local before = FishingCoachDB.priceSource
    for _, f in ipairs(Mock.frames) do
        local p = f.__parent
        while p and p ~= panel do p = p.__parent end
        if p == panel and f.__scripts.OnClick and f.__kind == "Button" and f.__text:find("^Price source") then
            f.__scripts.OnClick(f, "LeftButton")
        end
    end
    check(FishingCoachDB.priceSource ~= before, "price source button cycles the shared setting")
    FishingCoachDB.priceSource = before
    -- "Open Fishing Coach" closes Options and opens the main window.
    for _, f in ipairs(Mock.frames) do
        if f.__parent == panel and f.__text == "Open Fishing Coach" then f.__scripts.OnClick(f, "LeftButton") end
    end
    check(not SettingsPanel:IsShown(), "Options window closed")
    check(FishingCoachMainFrame and FishingCoachMainFrame:IsShown(), "main window opened")
end)

test("UI smoke test: every tab, button, tooltip and slash command runs", function()
    T.Reset()
    FishFor(30, 15, AZSHARA, 7)
    for _, cmd in ipairs({ "", "spots", "tips", "settings", "session", "hud", "hud", "version", "minimap", "minimap", "help" }) do
        SlashCmdList.FISHINGCOACH(cmd)
        Mock.FlushTimers()
    end
    check(FishingCoachMainFrame and FishingCoachMainFrame:IsShown(), "main window open")
    for _, tab in ipairs({ "session", "best", "spots", "tips", "settings", "guide" }) do
        ns.UI.Toggle(tab); ns.UI.Refresh()
    end
    local fired = 0
    for _, f in ipairs(Mock.frames) do
        for _, s in ipairs({ "OnShow", "OnEnter", "OnLeave", "OnClick", "OnMouseWheel", "OnEnterPressed", "OnDragStart", "OnDragStop", "OnMouseUp" }) do
            local fn = f.__scripts[s]
            if fn then fn(f, s == "OnMouseWheel" and -1 or (s == "OnMouseUp" and "RightButton" or "LeftButton")); fired = fired + 1 end
        end
        if f.__scripts.OnUpdate then f.__scripts.OnUpdate(f, 1.5); fired = fired + 1 end
    end
    Mock.FlushTimers()
    ns.UI.Toggle("session"); ns.UI.Refresh(); ns.HUD.Refresh()
    FishingCoach_OnAddonCompartmentEnter(nil, UIParent)
    FishingCoach_OnAddonCompartmentClick(nil, "LeftButton")
    check(fired > 50, "fired " .. fired .. " UI scripts")
end)

----------------------------------------------------------------------
-- Example session report (what the Session tab would show)
----------------------------------------------------------------------
do
    local function plain(c, short)
        return (U.Money(c, short):gsub("|TInterface\\MoneyFrame\\UI%-(%a)%a+Icon[^|]*|t", function(x) return x:lower() end))
    end
    FishingCoachDB.priceSource = "auto"
    T.Reset()
    Mock.mapID, Mock.hour = 1447, 14
    FishFor(120, 15, AZSHARA, 6)
    REPORT("\nExample: 120 catches in Azshara, one every 15 s (mock prices)")
    REPORT(("  Active time  %s   Catches %d   Coins %s"):format(U.Duration(T.ActiveSeconds()), T.Session().catches, plain(T.Session().money)))
    for _, unit in ipairs({ "minute", "hour", "custom" }) do
        FishingCoachDB.timeUnit = unit
        REPORT(("  %-12s %s"):format(T.UnitLabel(), plain(T.Rate(), true)))
    end
    FishingCoachDB.timeUnit = "hour"
    local fm = R.ForSkill(3)
    REPORT(("  'For me' tab at effective skill %d:"):format(fm.skill))
    for i, e in ipairs(fm.best) do
        REPORT(("    %d. %-20s %s/h"):format(i, e.zone, plain(e.perHour, true)))
    end
    if fm.nextGoal then
        REPORT(("    Next goal: %d skill (%d more) unlocks %s, +%s/h; quickest: %s"):format(
            fm.nextGoal.minSkill, fm.gap, fm.nextGoal.zone, plain(fm.gain, true), R.BoostFor(fm.gap) or "keep fishing"))
    end
    REPORT("  Top spots right now (effective skill 325):")
    for i, e in ipairs(R.Rank()) do
        if i > 6 then break end
        REPORT(("    %d. %-20s %-12s %s"):format(i, e.zone, plain(e.perHour, true) .. "/h", e.learned and "(your data)" or "(estimate)"))
    end
end

REPORT(("\n%d passed, %d failed"):format(passed, failed))
TEST_FAILED = failed

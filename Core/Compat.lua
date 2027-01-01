-- Fishing Coach: API compatibility layer.
-- WoW: Forever runs on the modern (12.x) client API, but every call is wrapped
-- here so a single file needs touching when Blizzard renames something.
local _, ns = ...

local C = {}
ns.C = C

local C_Item, C_Map, C_Spell = C_Item, C_Map, C_Spell

-- "Secret values" (Midnight-era restriction, also active in Forever) cannot be
-- inspected by addons. Never compare or index them.
function C.IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) or false
end

function C.GetItemInfo(id)
    if C_Item and C_Item.GetItemInfo then return C_Item.GetItemInfo(id) end
    return GetItemInfo(id)
end

function C.GetItemInfoInstant(item)
    if C_Item and C_Item.GetItemInfoInstant then return C_Item.GetItemInfoInstant(item) end
    return GetItemInfoInstant(item)
end

function C.GetItemIcon(id)
    local icon
    if C_Item and C_Item.GetItemIconByID then icon = C_Item.GetItemIconByID(id) end
    if not icon and GetItemIcon then icon = GetItemIcon(id) end
    if not icon then icon = select(5, C.GetItemInfoInstant(id)) end
    return icon or ns.Icons.question
end

function C.RequestItem(id)
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(id)
    end
end

function C.GetSpellName(spellID)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(spellID) end
    if GetSpellInfo then return (GetSpellInfo(spellID)) end
end

function C.GetPlayerMap()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil, GetRealZoneText() end
    local mapID = C_Map.GetBestMapForUnit("player")
    if C.IsSecret(mapID) then mapID = nil end
    -- Walk up to the zone level map (sub-zones/micro maps -> zone).
    local info = mapID and C_Map.GetMapInfo(mapID)
    local MICRO = Enum and Enum.UIMapType and Enum.UIMapType.Micro or 5
    while info and info.mapType == MICRO and info.parentMapID and info.parentMapID > 0 do
        mapID = info.parentMapID
        info = C_Map.GetMapInfo(mapID)
    end
    return mapID, (info and info.name) or GetRealZoneText()
end

-- Player position (0-1) on the given map, or nil (instances, secret values).
function C.GetPlayerPosition(mapID)
    if not (mapID and C_Map and C_Map.GetPlayerMapPosition) then return nil end
    local ok, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
    if not ok or not pos or C.IsSecret(pos) then return nil end
    local x, y = pos:GetXY()
    if C.IsSecret(x) or C.IsSecret(y) or not x or not y or (x == 0 and y == 0) then return nil end
    return x, y
end

function C.GetMapName(mapID)
    if mapID and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(mapID)
        if info and info.name then return info.name end
    end
end

----------------------------------------------------------------------
-- Fishing bonus. On WoW: Forever the modifier the game reports can leave out
-- the pole's own "+Fishing" (GitHub issue #1: Strong Fishing Pole +5 with a
-- +75 lure reported as 75), while for other poles it is included. So the pole
-- is added only when the reported number is too small to contain it.
----------------------------------------------------------------------
-- Fallback only (locales where the tooltip can't be matched): classic lure enchants.
local LURE_ENCHANTS = { [263] = 25, [264] = 50, [265] = 75, [266] = 100 }

-- Sum of the "+N" on tooltip lines that mention Fishing ("Requires Fishing (10)" has no "+").
local function SumFishingLines(data, fishName)
    local sum = 0
    if type(data) ~= "table" or type(data.lines) ~= "table" then return sum end
    local want = fishName:lower()
    for _, line in ipairs(data.lines) do
        local text = line.leftText
        if not C.IsSecret(text) and type(text) == "string" and text:lower():find(want, 1, true) then
            sum = sum + (tonumber(text:match("%+%s*(%d+)")) or 0)
        end
    end
    return sum
end

local function ReadTooltip(method, ...)
    local f = C_TooltipInfo and C_TooltipInfo[method]
    if not f then return nil end
    local ok, data = pcall(f, ...)
    return ok and data or nil
end

-- Temporary enchant (lure) on the main hand: active, ms left, enchant ID.
-- GetWeaponEnchantInfo is deprecated since 12.1, so its replacement goes first.
local function MainHandLure()
    local slot = INVSLOT_MAINHAND or 16
    if C_PaperDollInfo and C_PaperDollInfo.GetTemporaryEnchantmentInfo then
        local ok, info = pcall(C_PaperDollInfo.GetTemporaryEnchantmentInfo, slot)
        if ok and type(info) == "table" then
            return true, tonumber(info.remainingTimeMs) or 0,
                info.enchantID or (GetWeaponEnchantInfo and select(4, GetWeaponEnchantInfo())) or nil
        end
    end
    if GetWeaponEnchantInfo then
        local has, ms, _, enchantID = GetWeaponEnchantInfo()
        if has == true then return true, ms or 0, enchantID end
    end
    return false, 0, nil
end

-- The pole's own bonus and what is applied to it (lure, fishing line).
local function PoleBonuses(poleID, fishName)
    local own = SumFishingLines(ReadTooltip("GetItemByID", poleID), fishName)
    local worn = SumFishingLines(ReadTooltip("GetInventoryItem", "player", INVSLOT_MAINHAND or 16), fishName)
    local applied = own > 0 and worn - own or 0
    if own == 0 then
        for _, p in ipairs(ns.Gear.poles) do
            if p.id == poleID then own = p.bonus end
        end
        applied = worn > own and worn - own or worn
    end
    if applied <= 0 then
        local _, _, enchantID = MainHandLure()
        applied = LURE_ENCHANTS[enchantID or 0] or 0
    end
    return own, applied
end

-- reported = the game's modifier. Returns the bonus including the pole.
local function CompleteBonus(reported, fishName)
    if not C.GetPoleState() then return reported end
    local pole, applied = PoleBonuses(GetInventoryItemID("player", INVSLOT_MAINHAND or 16), fishName)
    if pole > 0 and reported - applied < pole then return math.max(reported, applied) + pole end
    return reported
end

-- Returns rank, maxRank, modifier (modifier = pole/lure/gear bonuses).
function C.GetFishingSkill()
    if GetProfessions and GetProfessionInfo then
        local _, _, _, fishing = GetProfessions()
        if fishing then
            local name, _, rank, maxRank, _, _, _, mod = GetProfessionInfo(fishing)
            return rank or 0, maxRank or 0, CompleteBonus(mod or 0, name or "Fishing")
        end
    end
    if GetNumSkillLines and GetSkillLineInfo then
        local fishName = C.GetSpellName(7620) or "Fishing"
        for i = 1, GetNumSkillLines() do
            local name, _, _, rank, _, mod, maxRank = GetSkillLineInfo(i)
            if name == fishName then return rank or 0, maxRank or 0, CompleteBonus(mod or 0, fishName) end
        end
    end
    return nil
end

local SLOT_ITEM = (Enum and Enum.LootSlotType and Enum.LootSlotType.Item) or LOOT_SLOT_ITEM or 1
C.LOOT_SLOT_ITEM = SLOT_ITEM

function C.IsFishingLoot()
    return IsFishingLoot ~= nil and IsFishingLoot() == true
end

-- Mainhand fishing pole + lure state (read only).
function C.GetPoleState()
    local itemID = GetInventoryItemID("player", INVSLOT_MAINHAND or 16)
    local hasPole = false
    if itemID then
        local _, _, _, _, _, classID, subClassID = C.GetItemInfoInstant(itemID)
        local poleSub = (Enum and Enum.ItemWeaponSubclass and Enum.ItemWeaponSubclass.Fishingpole) or 20
        hasPole = (classID == 2 and subClassID == poleSub)
    end
    local hasLure, expiresMs = false, 0
    if hasPole then hasLure, expiresMs = MainHandLure() end
    return hasPole, hasLure, expiresMs
end

-- How many of an item you carry (bags) and whether it is equipped.
function C.GetItemCount(id)
    local n
    -- bags + bank (+ reagent bank and Warband bank where the client has them)
    if C_Item and C_Item.GetItemCount then n = C_Item.GetItemCount(id, true, false, true, true)
    elseif GetItemCount then n = GetItemCount(id, true) end
    if C.IsSecret(n) then return 0 end
    return n or 0
end

function C.IsEquipped(id)
    local f = (C_Item and C_Item.IsEquippedItem) or IsEquippedItem
    return f ~= nil and f(id) == true
end

function C.Owns(id)
    return C.GetItemCount(id) > 0 or C.IsEquipped(id)
end

-- "Name-Realm" of the logged-in character.
function C.PlayerKey()
    local name = UnitName and UnitName("player") or "?"
    local realm = GetRealmName and GetRealmName() or "?"
    return name .. "-" .. realm, name
end

-- True when the item binds on pickup (can't be mailed to another character).
function C.IsSoulbound(id)
    return select(14, C.GetItemInfo(id)) == 1
end

function C.Faction()
    return UnitFactionGroup and UnitFactionGroup("player") or nil
end

-- Enchant ID on the equipped gloves (slot 10), or nil.
function C.GlovesEnchant()
    local link = GetInventoryItemLink and GetInventoryItemLink("player", INVSLOT_HAND or 10)
    if not link or C.IsSecret(link) then return nil end
    return tonumber(link:match("item:%d+:(%d+)"))
end

function C.GetGameHour()
    local h = GetGameTime and GetGameTime()
    return h or tonumber(date("%H"))
end

function C.GetMonth()
    if C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime then
        local t = C_DateAndTime.GetCurrentCalendarTime()
        if t and t.month then return t.month, t.weekday end
    end
    local t = date("*t")
    return t.month, t.wday
end

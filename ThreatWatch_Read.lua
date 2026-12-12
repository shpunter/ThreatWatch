-- Reading the mobs for the threat window (ThreatWatch_Window.lua): every enemy
-- nameplate that is in combat, who is on its threat list, who it attacks,
-- your own threat on it and every member's threat for the bar, sorted for
-- normal or tank mode. Every unit read is guarded: a secret value counts as
-- unknown instead of breaking.
local ADDON, ns = ...
-- from the files loaded before this one
local IsSecret               = ns.IsSecret

local function Known(v)
    if IsSecret(v) then return nil end
    return v
end

-- Group units whose threat is checked: you, plus party or raid members
local function GroupUnits()
    local list = {}
    local okR, raid = pcall(IsInRaid)
    if okR and raid == true then
        for i = 1, 40 do list[#list + 1] = "raid" .. i end
    else
        list[1] = "player"
        for i = 1, 4 do list[#list + 1] = "party" .. i end
    end
    return list
end

-- No other group member around (party/raid slots empty)
local function IsSolo(members)
    for _, m in ipairs(members) do
        if m ~= "player" then
            local ok, exists = pcall(UnitExists, m)
            if not ok or IsSecret(exists) or exists then return false end
        end
    end
    return true
end

-- Each member's share of the threat bar: the threat value, else the
-- percent of the tank's threat (both give the same proportions)
local function BarValue(raw, value)
    value, raw = Known(value), Known(raw)
    if type(value) == "number" and value > 0 then return value end
    if type(raw) == "number" and raw > 0 then return raw end
    return nil
end

local function ByValue(a, b) return a.value > b.value end

-- Who is on the mob's threat list, who it is attacking, your own threat,
-- and every member's threat for the bar (t.list, highest first).
--
-- Hidden (secret) percents cannot be read, compared or sorted, but a bar or
-- a text can still show them: t.slots keeps every member's percent as the
-- game gave it, in group order, and t.anyHidden says one of them is hidden.
-- Your own hidden percent is t.myHidden (t.hasMyHidden set). Never compare
-- or do maths on these: hand them straight to SetValue / SetFormattedText.
local function ReadThreat(mob, members)
    local t = { onList = false, unknown = false, list = {}, slots = {} }
    -- the bar mixes threat values and percents only if some values are hidden;
    -- percents are used for everyone then, so the shares stay comparable
    local useRaw = false
    for _, m in ipairs(members) do
        local okE, exists = pcall(UnitExists, m)
        if okE and Known(exists) then
            local ok, tanking, status, scaled, raw, value = pcall(UnitDetailedThreatSituation, m, mob)
            if ok and IsSecret(scaled) then
                t.anyHidden = true
                t.slots[#t.slots + 1] = { unit = m, scaled = scaled }
            elseif ok and type(scaled) == "number" then
                t.slots[#t.slots + 1] = { unit = m, scaled = scaled }
            end
            if not ok or IsSecret(tanking) or IsSecret(status) then
                t.unknown = true
            elseif status ~= nil then
                t.onList = true
                if tanking then t.holder = m end
                local v = BarValue(raw, value)
                if v then
                    if type(Known(value)) ~= "number" then useRaw = true end
                    t.list[#t.list + 1] = { unit = m, value = v, raw = Known(raw), tanking = tanking }
                end
                local okMe, isMe = pcall(UnitIsUnit, m, "player")
                if okMe and Known(isMe) then
                    t.myStatus = status
                    t.myPct = Known(scaled)
                    -- your threat for sorting: the threat value, else the percent
                    local v = Known(value)
                    t.myValue = (type(v) == "number" and v) or nil
                elseif okMe and Known(isMe) == false then
                    -- the group member closest to pulling it (for tank mode)
                    local pct = Known(scaled)
                    if pct and not tanking and pct > (t.nextPct or -1) then
                        t.nextPct, t.nextUnit = pct, m
                    end
                end
            end
        end
    end
    if useRaw then
        local kept = {}
        for _, e in ipairs(t.list) do
            if type(e.raw) == "number" and e.raw > 0 then
                e.value = e.raw
                kept[#kept + 1] = e
            end
        end
        t.list = kept
    end
    table.sort(t.list, ByValue)
    -- your percent, even when hidden: asked for "player" directly, since in a
    -- raid the check for which raid slot is you may itself be hidden
    if t.myPct == nil then
        local ok, _, _, scaled = pcall(UnitDetailedThreatSituation, "player", mob)
        if ok and IsSecret(scaled) then
            t.myHidden, t.hasMyHidden = scaled, true
        end
    end
    -- the short threat call: sometimes readable when the detailed one is hidden
    if t.myStatus == nil then
        local ok, status = pcall(UnitThreatSituation, "player", mob)
        if ok and type(Known(status)) == "number" then
            t.myStatus = status
            t.onList = true
        end
    end
    -- status 2 or 3 means the mob is attacking you: you hold it, and your
    -- threat relative to its tank (you) is 100% by definition
    if t.myStatus and t.myStatus >= 2 then
        t.holder = t.holder or "player"
        t.myPct = t.myPct or 100
        -- alone, all of its threat is yours: one full block in the bar
        if #t.list == 0 and IsSolo(members) then
            t.list[1] = { unit = "player", value = 1 }
        end
    end
    -- last resort: whoever the mob has targeted (its target is who it hits)
    if not t.holder then
        for _, m in ipairs(members) do
            local okE, exists = pcall(UnitExists, m)
            if okE and Known(exists) then
                local ok, same = pcall(UnitIsUnit, mob .. "target", m)
                if ok and Known(same) == true then
                    t.holder = m
                    t.onList = true
                    local okMe, isMe = pcall(UnitIsUnit, m, "player")
                    if okMe and Known(isMe) and t.myStatus == nil then t.myStatus = 3 end
                    break
                end
            end
        end
    end
    return t
end

local function InCombatMob(unit)
    local ok, can = pcall(UnitCanAttack, "player", unit)
    if ok and Known(can) == false then return false end
    local okD, dead = pcall(UnitIsDead, unit)
    if okD and Known(dead) == true then return false end
    local okC, combat = pcall(UnitAffectingCombat, unit)
    if okC and not IsSecret(combat) then return combat == true, true end
    return nil  -- the client hides it
end

-- your threat, highest first (sortKey, set in CollectMobs); mobs with no
-- known threat go last, the ones attacking you first among those
local function NormalOrder(a, b)
    local ka, kb = a.sortKey or -1, b.sortKey or -1
    if ka ~= kb then return ka > kb end
    return (a.myStatus or -1) > (b.myStatus or -1)
end

-- One sort key per mob, the same kind for all: the threat value when every
-- mob with a known threat has one, else the percent
local function SetSortKeys(mobs)
    local allValues = true
    for _, t in ipairs(mobs) do
        if t.myPct and not t.myValue then allValues = false end
    end
    for _, t in ipairs(mobs) do
        if allValues then t.sortKey = t.myValue else t.sortKey = t.myPct end
    end
end

-- Tank: 0 loose and you are low, 1 loose but you are about to take it,
-- 2 yours but someone is close, 3 yours and safe, 4 nothing known
local function TankRank(t)
    if t.myStatus then return t.myStatus end
    if t.holder or t.onList then return 0 end
    return 4
end

local function TankOrder(a, b)
    local ra, rb = TankRank(a), TankRank(b)
    if ra ~= rb then return ra < rb end
    if ra <= 1 then return (a.myPct or 0) < (b.myPct or 0) end   -- least threat first
    return (a.nextPct or -1) > (b.nextPct or -1)                -- closest pull first
end

local function CollectMobs(tank)
    local members = GroupUnits()
    local mobs = {}
    for i = 1, 40 do
        local unit = "nameplate" .. i
        local ok, exists = pcall(UnitExists, unit)
        if ok and (IsSecret(exists) or exists) then
            local combat = InCombatMob(unit)
            if combat ~= false then
                local t = ReadThreat(unit, members)
                -- unknown combat state: keep it only when someone is (or may be) on its list
                if combat == true or t.onList or t.unknown then
                    t.unit = unit
                    mobs[#mobs + 1] = t
                end
            end
        end
    end
    if not tank then SetSortKeys(mobs) end
    table.sort(mobs, tank and TankOrder or NormalOrder)
    return mobs
end

-- shared with the other ThreatWatch files
ns.CollectThreatMobs = CollectMobs
ns.ThreatGroupUnits = GroupUnits

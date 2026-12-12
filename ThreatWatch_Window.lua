-- Threat window: one row per enemy that is in combat near you.
--
-- Each row starts with your own threat on the mob in percent, then its raid
-- mark, level ("L30"), name and health, and who it is attacking (the group
-- member at the top of its threat list, else its current target). The row is
-- coloured by the game's threat status:
--   grey   you are low on its list
--   yellow you are above the tank and about to pull it
--   orange it is attacking you but someone is close to taking it
--   red    it is attacking you and stays on you
-- Mobs are sorted by your threat on them, highest first.
--
-- Under each row, a threat bar split into one block per group member, sized
-- by their share of the mob's threat and coloured by class, highest first
-- (/threat bars turns it on or off).
--
-- When the game hides the threat numbers from addons (secret values), the
-- addon cannot size or sort the blocks, but the game still draws hidden
-- values handed to it: the bar then shows one block per group member, in
-- group order, as wide as that member's percent of pulling the mob (100 =
-- holds it; each member can take up to 1/n of the bar), each block chained
-- to the end of the one before, and the first column still shows your percent. Sorting and the tank-mode
-- "next in line" only work on numbers the addon can read.
--
-- Tank mode (switches on by itself when you tank, see ThreatWatch_Role.lua):
-- loose mobs that attack someone else come first, lowest threat on top, then
-- the mobs you hold, shakiest first. On a mob you hold, the row shows who is
-- next in line and how close they are to pulling it, instead of your 100%.
--
-- Nearby enemies are only visible to addons through their nameplates, so
-- enemy nameplates are switched on. Every unit read is guarded: whatever the
-- client hides as a secret value is shown as "?" instead of breaking.
local ADDON, ns = ...
-- from the files loaded before this one
local CheckAggroLoss         = ns.CheckAggroLoss
local CollectMobs            = ns.CollectThreatMobs
local ColorName              = ns.ColorName
local DB                     = ns.DB
local IsSecret               = ns.IsSecret
local SafeCall               = ns.SafeCall
local HideThreatPlates       = ns.HideThreatPlates
local LOOSE_COLOR            = ns.THREAT_LOOSE_COLOR
local PlayerIsTank           = ns.PlayerIsTank
local Print                  = ns.Print
local STATUS_COLOR           = ns.THREAT_STATUS_COLOR
local UnitNameClass          = ns.UnitNameClass
local UpdateThreatPlates     = ns.UpdateThreatPlates

local MAX_ROWS = 10
local ROW_H = 18
local BAR_H = 10               -- threat bar under each row
local MAX_SEGS = 8             -- blocks in a bar; the rest are merged into one grey block
local WIDTH = 350
local BAR_W = WIDTH - 8
local UPDATE_EVERY = 0.2       -- seconds between refreshes
local MARK_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"

local function Known(v)
    if IsSecret(v) then return nil end
    return v
end

--------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------
local win = CreateFrame("Frame", "ThreatWatchWindow", UIParent)
win:SetSize(WIDTH, 22)
win:SetPoint("LEFT", UIParent, "CENTER", 220, 80)
win:SetFrameStrata("MEDIUM")
win:SetClampedToScreen(true)
win:Hide()

-- Drag with the left mouse button; the spot is saved and restored after a reload.
win:SetMovable(true)
win:EnableMouse(true)
win:RegisterForDrag("LeftButton")
win:SetScript("OnDragStart", function(self) self:StartMoving() end)
win:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint(1)
    DB().threatPos = { point, relPoint, x, y }
end)

local function RestorePosition()
    local p = DB().threatPos
    if type(p) ~= "table" or not p[1] then return end
    win:ClearAllPoints()
    win:SetPoint(p[1], UIParent, p[2], p[3], p[4])
end
local bg = win:CreateTexture(nil, "BACKGROUND")
bg:SetAllPoints()
bg:SetColorTexture(0, 0, 0, 0.55)
win.title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
win.title:SetPoint("TOPLEFT", win, "TOPLEFT", 6, -4)
win.title:SetText("Threat")

local rows = {}
for i = 1, MAX_ROWS do
    local r = CreateFrame("Frame", nil, win)
    r:SetSize(WIDTH - 8, ROW_H)
    -- row background tinted by your threat status (grey / yellow / orange / red)
    r.tint = r:CreateTexture(nil, "BACKGROUND")
    r.tint:SetAllPoints()
    r.tint:SetColorTexture(0.15, 0.15, 0.15, 0.6)
    -- mob health: a thin line along the bottom of the row, in the threat colour
    r.hp = CreateFrame("StatusBar", nil, r)
    r.hp:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0)
    r.hp:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0)
    r.hp:SetHeight(2)
    r.hp:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    r.hp:SetStatusBarColor(0.2, 0.9, 0.2, 0.9)
    r.hp:SetMinMaxValues(0, 1)
    r.hp:SetValue(1)
    -- first column: the threat number, in the threat colour
    r.num = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.num:SetPoint("LEFT", r, "LEFT", 2, 0)
    r.num:SetWidth(34)
    r.num:SetJustifyH("RIGHT")
    r.mark = r:CreateTexture(nil, "OVERLAY")
    r.mark:SetSize(14, 14)
    r.mark:SetPoint("LEFT", r, "LEFT", 40, 0)
    r.mark:SetTexture(MARK_TEX)
    -- mob level, coloured like the game's con colours (grey/green/yellow/orange/red)
    r.level = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.level:SetPoint("LEFT", r, "LEFT", 57, 0)
    r.level:SetWidth(26)
    r.level:SetJustifyH("LEFT")
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", r, "LEFT", 84, 0)
    r.name:SetWidth(100)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.holder = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.holder:SetPoint("LEFT", r.name, "RIGHT", 4, 0)
    r.holder:SetWidth(110)
    r.holder:SetJustifyH("LEFT")
    r.holder:SetWordWrap(false)
    r.pct = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.pct:SetPoint("RIGHT", r, "RIGHT", -3, 0)
    r.pct:SetJustifyH("RIGHT")
    -- threat bar: one block per group member, sized by their share of the threat
    r.bar = CreateFrame("Frame", nil, r)
    r.bar:SetPoint("TOPLEFT", r, "BOTTOMLEFT", 0, -1)
    r.bar:SetSize(BAR_W, BAR_H)
    r.bar.bg = r.bar:CreateTexture(nil, "BACKGROUND")
    r.bar.bg:SetAllPoints()
    r.bar.bg:SetColorTexture(0.1, 0.1, 0.1, 0.7)
    r.segs = {}
    for s = 1, MAX_SEGS do
        local seg = r.bar:CreateTexture(nil, "ARTWORK")
        seg:SetHeight(BAR_H)
        seg.label = r.bar:CreateFontString(nil, "OVERLAY")
        seg.label:SetFont(STANDARD_TEXT_FONT, 8, "OUTLINE")
        seg.label:SetJustifyH("CENTER")
        seg.label:SetWordWrap(false)
        seg:Hide()
        seg.label:Hide()
        r.segs[s] = seg
    end
    -- the same bar when the numbers are hidden: one bar per member, the game
    -- fills each to that member's percent, and each starts where the fill of
    -- the one before ends, so the blocks grow with the threat
    r.slotBars = {}
    for s = 1, MAX_SEGS do
        local sb = CreateFrame("StatusBar", nil, r.bar)
        sb:SetHeight(BAR_H)
        sb:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        sb:SetMinMaxValues(0, 100)
        -- the label lives in a frame that follows the fill and clips to it,
        -- so it never spills over the next block
        local fill = sb:GetStatusBarTexture()
        sb.clip = CreateFrame("Frame", nil, sb)
        sb.clip:SetPoint("TOPLEFT", fill, "TOPLEFT", 0, 0)
        sb.clip:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT", 0, 0)
        sb.clip:SetClipsChildren(true)
        sb.label = sb.clip:CreateFontString(nil, "OVERLAY")
        sb.label:SetFont(STANDARD_TEXT_FONT, 8, "OUTLINE")
        sb.label:SetPoint("LEFT", sb.clip, "LEFT", 1, 0)
        sb.label:SetJustifyH("LEFT")
        sb.label:SetWordWrap(false)
        sb:Hide()
        r.slotBars[s] = sb
    end
    r:Hide()
    rows[i] = r
end

local function BarsOn()
    return DB().threatBars ~= false
end

-- Space taken by one row: the text line, plus the bar when it is on
local function RowStep()
    return ROW_H + 2 + (BarsOn() and BAR_H + 1 or 0)
end

local function LayoutRows()
    local step = RowStep()
    for i, r in ipairs(rows) do
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", win, "TOPLEFT", 4, -18 - (i - 1) * step)
        r.bar:SetShown(BarsOn())
    end
end

--------------------------------------------------------------------------
-- Reading the mobs
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------
local function SetMark(tex, idx)
    idx = tonumber(Known(idx))
    if not idx or idx < 1 or idx > 8 then tex:Hide() return end
    local n = idx - 1
    local col, row = n % 4, math.floor(n / 4)
    tex:SetTexCoord(col / 4, (col + 1) / 4, row / 4, (row + 1) / 4)
    tex:Show()
end

-- "32" in the con colour, "??" (red) for a boss or a mob far above you
local function SetLevel(fs, level)
    level = tonumber(Known(level))
    if not level then fs:SetText("") return end
    if level < 0 then
        fs:SetText("L??")
        fs:SetTextColor(1.0, 0.1, 0.1)
        return
    end
    fs:SetText("L" .. tostring(level))
    local okC, c = pcall(GetCreatureDifficultyColor or GetQuestDifficultyColor, level)
    if okC and type(c) == "table" and c.r then
        fs:SetTextColor(c.r, c.g, c.b)
    else
        fs:SetTextColor(1, 1, 1)
    end
end

local function HolderText(r, t, tank)
    if t.holder then
        local okMe, isMe = pcall(UnitIsUnit, t.holder, "player")
        if okMe and Known(isMe) then
            local name, class
            if tank and t.nextUnit then name, class = UnitNameClass(t.nextUnit) end
            if name then
                r.holder:SetText("|cffff4444YOU|r, next " .. ColorName(name, class, 12))
            else
                r.holder:SetText("|cffff4444on YOU|r")
            end
            return
        end
        local name, class = UnitNameClass(t.holder)
        if name then
            r.holder:SetText("on " .. ColorName(name, class, 12))
            return
        end
    end
    -- nobody known on top: show whatever the mob has targeted (the client may hide it)
    local ok = pcall(function()
        local name = UnitName(t.unit .. "target")
        if IsSecret(name) or name then r.holder:SetText(name) else r.holder:SetText("") end
    end)
    if not ok then r.holder:SetText("?") end
end

-- Row background, health line and percent text in the threat status colour;
-- grey background and green health line when the status is unknown;
-- pink in tank mode for a mob that is not on you
local function Tint(r, status, loose)
    local c = loose and LOOSE_COLOR or STATUS_COLOR[status or -1]
    if c then
        r.tint:SetColorTexture(c[1] * 0.45, c[2] * 0.45, c[3] * 0.45, 0.75)
        r.pct:SetTextColor(c[1], c[2], c[3])
        r.num:SetTextColor(c[1], c[2], c[3])
        r.hp:SetStatusBarColor(c[1], c[2], c[3], 0.9)
    else
        r.tint:SetColorTexture(0.15, 0.15, 0.15, 0.6)
        r.pct:SetTextColor(0.7, 0.7, 0.7)
        r.num:SetTextColor(0.7, 0.7, 0.7)
        r.hp:SetStatusBarColor(0.2, 0.9, 0.2, 0.9)
    end
end

-- One block per member, widest first. Each entry has a value and either a
-- unit or a name and class (the preview). Past MAX_SEGS the rest are merged.
local function DrawBar(r, list)
    for _, sb in ipairs(r.slotBars) do sb:Hide() end
    local total = 0
    for _, e in ipairs(list or {}) do total = total + e.value end
    local blocks = {}
    for i, e in ipairs(list or {}) do
        if #list > MAX_SEGS and i >= MAX_SEGS then
            local last = blocks[MAX_SEGS]
            if not last then
                last = { value = 0, count = 0, rest = true }
                blocks[MAX_SEGS] = last
            end
            last.value = last.value + e.value
            last.count = last.count + 1
        else
            blocks[i] = e
        end
    end
    local x = 0
    for s = 1, MAX_SEGS do
        local seg, b = r.segs[s], blocks[s]
        if b and total > 0 then
            -- the last block takes what is left, so rounding leaves no gap
            local w = (s == #blocks) and (BAR_W - x) or math.floor(BAR_W * b.value / total + 0.5)
            w = math.max(1, math.min(w, BAR_W - x))
            if w >= 1 and x < BAR_W then
                local name, class, cr, cg, cb = b.name, b.class, 0.5, 0.5, 0.5
                if b.rest then
                    name = "+" .. b.count
                else
                    if not name and b.unit then name, class = UnitNameClass(b.unit) end
                    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
                    if c then cr, cg, cb = c.r, c.g, c.b end
                end
                -- a 1 pixel gap before every block but the first
                local gap = (s > 1 and w > 1) and 1 or 0
                seg:ClearAllPoints()
                seg:SetPoint("TOPLEFT", r.bar, "TOPLEFT", x + gap, 0)
                seg:SetWidth(w - gap)
                seg:SetColorTexture(cr * 0.8, cg * 0.8, cb * 0.8, 0.9)
                seg:Show()
                -- the label only where the block is wide enough to read it
                local share = math.floor(100 * b.value / total + 0.5)
                local text
                if w >= 70 and name then text = string.format("%s %d%%", name, share)
                elseif w >= 26 and name then text = name
                elseif w >= 16 then text = share .. "%" end
                if text then
                    seg.label:ClearAllPoints()
                    seg.label:SetPoint("CENTER", seg, "CENTER", 0, 0)
                    seg.label:SetWidth(w - 2)
                    seg.label:SetText(text)
                    seg.label:Show()
                else
                    seg.label:Hide()
                end
                x = x + w
            else
                seg:Hide()
                seg.label:Hide()
            end
        else
            seg:Hide()
            seg.label:Hide()
        end
    end
end

-- The bar when some numbers are hidden: one equal slot per member, in group
-- order, each filled by the game to the member's percent. Each entry has a
-- scaled percent (maybe hidden) and either a unit or a name and class (the
-- preview). The percents are never compared or computed here, only handed
-- to the game; anything it refuses leaves the slot empty or the label short.
local function DrawSlots(r, slots)
    for s = 1, MAX_SEGS do
        r.segs[s]:Hide()
        r.segs[s].label:Hide()
    end
    local n = math.min(#slots, MAX_SEGS)
    -- every member's bar spans the whole bar and runs to 100 per member, so
    -- n members all at 100 fill it exactly (less the 1 pixel gaps)
    local width = BAR_W - math.max(0, n - 1)
    for s = 1, MAX_SEGS do
        local sb, e = r.slotBars[s], slots[s]
        if e and s <= n then
            sb:ClearAllPoints()
            if s == 1 then
                sb:SetPoint("TOPLEFT", r.bar, "TOPLEFT", 0, 0)
            else
                -- start where the previous member's fill ends
                sb:SetPoint("TOPLEFT", r.slotBars[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 1, 0)
            end
            sb:SetWidth(width)
            sb:SetMinMaxValues(0, 100 * n)
            local name, class = e.name, e.class
            if not name and e.unit then name, class = UnitNameClass(e.unit) end
            local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
            if c then
                sb:SetStatusBarColor(c.r * 0.8, c.g * 0.8, c.b * 0.8, 0.9)
            else
                sb:SetStatusBarColor(0.5, 0.5, 0.5, 0.9)
            end
            if not pcall(sb.SetValue, sb, e.scaled) then sb:SetValue(0) end
            -- the block's width is unknown here: the label is cut where it ends
            local okL
            if name then
                okL = pcall(sb.label.SetFormattedText, sb.label, "%.0f%% %s", e.scaled, name)
            else
                okL = pcall(sb.label.SetFormattedText, sb.label, "%.0f%%", e.scaled)
            end
            if not okL then sb.label:SetText(name or "") end
            sb:Show()
        else
            sb:Hide()
        end
    end
end

local function DrawRow(r, t, tank)
    pcall(function() SetMark(r.mark, GetRaidTargetIndex(t.unit)) end)
    if not pcall(function() r.name:SetText(UnitName(t.unit)) end) then r.name:SetText("?") end
    if not pcall(function() SetLevel(r.level, UnitLevel(t.unit)) end) then r.level:SetText("") end
    local okHp = pcall(function()
        r.hp:SetMinMaxValues(0, UnitHealthMax(t.unit))
        r.hp:SetValue(UnitHealth(t.unit))
    end)
    r.hp:SetShown(okHp)
    HolderText(r, t, tank)
    local loose = tank and (t.myStatus or 0) < 2 and (t.myStatus ~= nil or t.holder ~= nil or t.onList)
    Tint(r, t.myStatus, loose)
    -- first column: the threat number; last column: LOOSE for a mob not on you
    local function Pct(v) return string.format("%d%%", math.floor(v + 0.5)) end
    if tank and (t.myStatus or 0) >= 2 then
        -- yours: how close the next one in line is to pulling it
        -- unknown (hidden or nobody else): the status says if someone is close
        r.num:SetText(t.nextPct and Pct(t.nextPct) or (t.myStatus == 3 and "safe" or "risk"))
    elseif t.myPct then
        r.num:SetText(Pct(t.myPct))
    elseif t.hasMyHidden then
        -- hidden from the addon, but the game can still print it
        if not pcall(r.num.SetFormattedText, r.num, "%.0f%%", t.myHidden) then r.num:SetText("?") end
    elseif t.myStatus or loose then
        r.num:SetText("-")
    else
        r.num:SetText(t.unknown and "?" or "")
    end
    r.pct:SetText(loose and "LOOSE" or "")
    if BarsOn() then
        if t.anyHidden then DrawSlots(r, t.slots) else DrawBar(r, t.list) end
    end
    r:Show()
end

local function Draw(mobs, tank)
    LayoutRows()
    local n = math.min(#mobs, MAX_ROWS)
    for i = 1, MAX_ROWS do
        if i <= n then DrawRow(rows[i], mobs[i], tank) else rows[i]:Hide() end
    end
    if n == 0 then win:Hide() return end
    local extra = #mobs - n
    local title = tank and "Threat - tank" or "Threat"
    win.title:SetText(extra > 0 and string.format("%s  (+%d more)", title, extra) or title)
    win:SetHeight(20 + n * RowStep() + 2)
    win:Show()
end

--------------------------------------------------------------------------
-- Preview with made-up mobs, so the layout can be seen out of combat
--------------------------------------------------------------------------
local testUntil = 0
local function DrawTest()
    local fake = {
        { "Deviate Ravager", 8, "|cffff4444on YOU|r", 100, 3, 0.7, 19 },
        { "Druid of the Fang", nil, "on Tankname", 92, 1, 0.4, 20 },
        { "Deviate Lasher", nil, "|cffff4444on YOU|r", 100, 2, 0.9, 18 },
        { "Deviate Viper", 2, "on Tankname", 35, 0, 1.0, -1 },
        { "Hidden numbers", nil, "on Tankname", 64, nil, 0.5, 21 },
    }
    -- the last mob as it looks when the game hides the numbers: one slot per
    -- member, filled to their percent of pulling it (the tank at 100)
    local function S(name, class, scaled) return { name = name, class = class, scaled = scaled } end
    local fakeSlots = {
        [5] = { S("You", "WARRIOR", 64), S("Tankname", "DRUID", 100), S("Mage", "MAGE", 81), S("Priest", "PRIEST", 22) },
    }
    -- made-up threat bars: who has what share on each mob
    local function E(name, class, value) return { name = name, class = class, value = value } end
    local fakeBars = {
        { E("You", "WARRIOR", 5200), E("Mage", "MAGE", 3100), E("Rogue", "ROGUE", 2400), E("Priest", "PRIEST", 900), E("Hunter", "HUNTER", 600) },
        { E("Tankname", "DRUID", 4000), E("You", "WARRIOR", 3680), E("Mage", "MAGE", 1200) },
        { E("You", "WARRIOR", 2600), E("Rogue", "ROGUE", 2300), E("Hunter", "HUNTER", 700), E("Priest", "PRIEST", 150) },
        { E("Tankname", "DRUID", 3000), E("You", "WARRIOR", 1050), E("Warlock", "WARLOCK", 800), E("Shaman", "SHAMAN", 40) },
    }
    LayoutRows()
    for i = 1, MAX_ROWS do
        local f, r = fake[i], rows[i]
        if f then
            r.name:SetText(f[1])
            SetLevel(r.level, f[7])
            SetMark(r.mark, f[2])
            r.holder:SetText(f[3])
            r.num:SetText(string.format("%d%%", f[4]))
            r.pct:SetText("")
            Tint(r, f[5])
            r.hp:Show()
            r.hp:SetMinMaxValues(0, 1)
            r.hp:SetValue(f[6])
            if BarsOn() then
                if fakeSlots[i] then DrawSlots(r, fakeSlots[i]) else DrawBar(r, fakeBars[i]) end
            end
            r:Show()
        else
            r:Hide()
        end
    end
    win.title:SetText("Threat  (preview)")
    win:SetHeight(20 + #fake * RowStep() + 2)
    win:Show()
end

--------------------------------------------------------------------------
-- Driver
--------------------------------------------------------------------------
local elapsed = 0
local drawErrorShown = false
local driver = CreateFrame("Frame")
-- saved settings exist only once the addon has finished loading
driver:RegisterEvent("ADDON_LOADED")
driver:SetScript("OnEvent", function(_, _, name)
    if name == ADDON then SafeCall(RestorePosition) end
end)
driver:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed < UPDATE_EVERY then return end
    elapsed = 0
    if GetTime() < testUntil then return end
    if not DB().threat then
        if win:IsShown() then win:Hide() end
        SafeCall(HideThreatPlates)
        return
    end
    local okT, tank = pcall(PlayerIsTank)
    tank = okT and tank == true
    local ok, mobs = pcall(CollectMobs, tank)
    local okD, err = false, mobs
    if ok then okD, err = pcall(Draw, mobs, tank) end
    if not okD then
        win:Hide()
        -- say once per session why the window is missing, instead of hiding silently
        if not drawErrorShown then
            drawErrorShown = true
            Print("|cffff4444threat window error:|r " .. tostring(err) .. "  (please report this line)")
        end
    end
    SafeCall(UpdateThreatPlates, ok and mobs or nil, tank)
    SafeCall(CheckAggroLoss, ok and mobs or nil, tank)
end)

-- Preview with made-up mobs for `seconds` (/threat test)
local function ShowThreatTest(seconds)
    testUntil = GetTime() + seconds
    DrawTest()
end

-- Back to the starting spot (/threat reset)
local function ResetThreatPosition()
    DB().threatPos = nil
    win:ClearAllPoints()
    win:SetPoint("LEFT", UIParent, "CENTER", 220, 80)
end

-- shared with the other ThreatWatch files
ns.HideThreatWindow = function() win:Hide() end
ns.ResetThreatPosition = ResetThreatPosition
ns.ShowThreatTest = ShowThreatTest

-- Threat window: one row per enemy that is in combat near you.
--
-- Each row starts with your own threat on the mob in percent (its raid mark
-- sits outside the window, left of the row), then its name and health. The row itself is the mob's health bar (green for the health
-- left, dark for the health lost, like the game's own); the threat number
-- is light grey. The game's threat status (used for sorting, tank mode and
-- the LOOSE label):
--   grey   you are low on its list
--   yellow you are above the tank and about to pull it
--   orange it is attacking you but someone is close to taking it
--   red    it is attacking you and stays on you
-- Mobs are sorted by your threat on them, highest first. The mob you have
-- targeted gets a gold border and a full health bar; the others' health
-- bars are faded.
--
-- Under each row, a threat bar split into one block per group member, sized
-- by their share of the mob's threat and coloured by class, highest first
-- (/threat bars turns it on or off).
--
-- When the game hides the threat numbers from addons (secret values), the
-- addon cannot read, add or sort them, but the game still draws hidden
-- values handed to it: the bar then shows one block per group member (in
-- group order, or widest first when the drawn widths are readable), sized
-- by the game to that member's share of everyone's
-- percents together, so every mob's bar is the full width (the share is
-- printed only when readable). If the game refuses that, each member gets
-- up to 1/n of the bar, filled to their percent of pulling the mob. The
-- first column still shows your percent. Sorting and the tank-mode
-- "next in line" only work on numbers the addon can read.
--
-- Tank mode (switches on by itself when you tank, see ThreatWatch_Role.lua):
-- loose mobs that attack someone else come first, lowest threat on top, then
-- the mobs you hold, shakiest first. On a mob you hold, the first column
-- shows how close the next in line is to pulling it, instead of your 100%.
--
-- Nearby enemies are only visible to addons through their nameplates, so
-- enemy nameplates are switched on. Every unit read is guarded: whatever the
-- client hides as a secret value is shown as "?" instead of breaking.
local ADDON, ns = ...
-- from the files loaded before this one
local CheckAggroLoss         = ns.CheckAggroLoss
local CollectMobs            = ns.CollectThreatMobs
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
local WIDTH = 360
local PAD = 8                  -- inside the window border
local TOP = 24                 -- title and its divider above the first row
local BAR_W = WIDTH - 2 * PAD
local CARD_IN = 3              -- the threat bar sits this far inside the row's border
local TBAR_W = BAR_W - 2 * CARD_IN   -- threat bar width
local UPDATE_EVERY = 0.2       -- seconds between refreshes
local MARK_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"
local BAR_TEX = "Interface\\TargetingFrame\\UI-StatusBar"   -- the game's shaded bar look

--------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------
local win = CreateFrame("Frame", "ThreatWatchWindow", UIParent,
    BackdropTemplateMixin and "BackdropTemplate" or nil)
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
-- the game's tooltip frame: dark fill, grey-gold rounded border; a plain
-- dark fill where the backdrop is not available
local okB = win.SetBackdrop and pcall(win.SetBackdrop, win, {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
})
if okB then
    win:SetBackdropColor(0.05, 0.05, 0.08, 0.85)
    win:SetBackdropBorderColor(0.75, 0.65, 0.45, 1)
else
    local bg = win:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.7)
end
win.title = win:CreateFontString(nil, "OVERLAY", "GameFontNormal")
win.title:SetPoint("TOPLEFT", win, "TOPLEFT", PAD + 2, -7)
win.title:SetText("Threat")
-- a thin gold line under the title, fading out to the right
win.rule = win:CreateTexture(nil, "ARTWORK")
win.rule:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, -(TOP - 4))
win.rule:SetPoint("TOPRIGHT", win, "TOPRIGHT", -PAD, -(TOP - 4))
win.rule:SetHeight(1)
win.rule:SetColorTexture(1, 1, 1, 1)
if not pcall(win.rule.SetGradient, win.rule, "HORIZONTAL",
        CreateColor and CreateColor(1, 0.82, 0, 0.8), CreateColor and CreateColor(1, 0.82, 0, 0)) then
    win.rule:SetColorTexture(1, 0.82, 0, 0.5)
end

local rows = {}
-- A thin border with slightly rounded corners (the game's tooltip edge,
-- drawn small) over the whole of `parent`; nil where backdrops are missing
local ROUND_EDGE = "Interface\\Tooltips\\UI-Tooltip-Border"
local ROUND_SIZE = 8           -- edge size: the smaller, the tighter the corners
local function Rounded(parent, level, cr, cg, cb, ca)
    if not BackdropTemplateMixin then return nil end
    local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    f:SetAllPoints()
    f:SetFrameLevel(level)
    if not pcall(f.SetBackdrop, f, { edgeFile = ROUND_EDGE, edgeSize = ROUND_SIZE }) then
        f:Hide()
        return nil
    end
    f:SetBackdropBorderColor(cr, cg, cb, ca)
    return f
end

for i = 1, MAX_ROWS do
    local r = CreateFrame("Frame", nil, win)
    r:SetSize(BAR_W, ROW_H)
    -- the row is the mob's health bar, like the game's own: green for the
    -- health left, dark for the health lost; pulled in 1 pixel so its
    -- corners stay inside the rounded border
    r.tint = r:CreateTexture(nil, "BACKGROUND")
    r.tint:SetPoint("TOPLEFT", r, "TOPLEFT", 1, -1)
    r.tint:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -1, 1)
    r.tint:SetColorTexture(0.08, 0.08, 0.08, 0.85)
    r.hp = CreateFrame("StatusBar", nil, r)
    r.hp:SetPoint("TOPLEFT", r, "TOPLEFT", 1, -1)
    r.hp:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -1, 1)
    r.hp:SetStatusBarTexture(BAR_TEX)
    r.hp:SetStatusBarColor(0, 1, 0)
    r.hp:SetMinMaxValues(0, 1)
    r.hp:SetValue(1)
    -- the texts on a layer above the health bar
    r.fg = CreateFrame("Frame", nil, r)
    r.fg:SetAllPoints()
    r.fg:SetFrameLevel(r.hp:GetFrameLevel() + 1)
    local function Text(template)
        local fs = r.fg:CreateFontString(nil, "OVERLAY", template)
        -- outlined, so it reads on green and on dark alike
        local font, size = fs:GetFont()
        if font then fs:SetFont(font, size, "OUTLINE") end
        return fs
    end
    -- every row: a dark rounded border
    r.edge = Rounded(r, r.fg:GetFrameLevel() + 1, 0.3, 0.3, 0.3, 0.9)
    -- your current target: a gold rounded border over it; square gold
    -- edges where the rounded one is not available
    r.sel = Rounded(r, r.fg:GetFrameLevel() + 2, 1, 0.82, 0, 1)
    if not r.sel then
        r.sel = CreateFrame("Frame", nil, r)
        r.sel:SetAllPoints()
        r.sel:SetFrameLevel(r.fg:GetFrameLevel() + 2)
        local function Edge(p1, p2, horiz)
            local e = r.sel:CreateTexture(nil, "OVERLAY")
            e:SetColorTexture(1, 0.82, 0, 1)
            e:SetPoint(p1, r.sel, p1, 0, 0)
            e:SetPoint(p2, r.sel, p2, 0, 0)
            if horiz then e:SetHeight(1) else e:SetWidth(2) end
        end
        Edge("TOPLEFT", "TOPRIGHT", true)
        Edge("BOTTOMLEFT", "BOTTOMRIGHT", true)
        Edge("TOPLEFT", "BOTTOMLEFT", false)
        Edge("TOPRIGHT", "BOTTOMRIGHT", false)
    end
    r.sel:Hide()
    -- first column: the threat number, in the threat colour
    r.num = Text("GameFontNormalSmall")
    r.num:SetPoint("LEFT", r, "LEFT", 2, 0)
    r.num:SetWidth(34)
    r.num:SetJustifyH("RIGHT")
    r.mark = r:CreateTexture(nil, "OVERLAY")
    r.mark:SetSize(14, 14)
    -- outside the window, to the left of the row
    r.mark:SetPoint("RIGHT", win, "LEFT", -3, 0)
    r.mark:SetPoint("TOP", r, "TOP", 0, -(ROW_H - 14) / 2)
    r.mark:SetTexture(MARK_TEX)
    -- the same mark when its number is hidden: the game prints the icon itself
    r.markText = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.markText:SetPoint("CENTER", r.mark, "CENTER", 0, 0)
    r.name = Text("GameFontHighlightSmall")
    r.name:SetPoint("LEFT", r, "LEFT", 42, 0)
    r.name:SetWidth(BAR_W - 42 - 46)   -- up to the LOOSE text on the right
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.pct = Text("GameFontNormalSmall")
    r.pct:SetPoint("RIGHT", r, "RIGHT", -3, 0)
    r.pct:SetJustifyH("RIGHT")
    -- threat bar: one block per group member, sized by their share of the threat
    r.bar = CreateFrame("Frame", nil, r)
    r.bar:SetPoint("TOPLEFT", r, "BOTTOMLEFT", CARD_IN, -1)
    r.bar:SetSize(TBAR_W, BAR_H)
    r.bar.bg = r.bar:CreateTexture(nil, "BACKGROUND")
    r.bar.bg:SetAllPoints()
    r.bar.bg:SetColorTexture(0.04, 0.04, 0.04, 0.8)
    r.segs = {}
    for s = 1, MAX_SEGS do
        local seg = r.bar:CreateTexture(nil, "ARTWORK")
        seg:SetTexture(BAR_TEX)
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
    local function SlotBar()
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
        return sb
    end
    r.slotBars = {}     -- fallback: one 1/n slot per member
    r.measure = {}      -- invisible, gapless chain: each fill as wide as the member's percent
    r.normBars = {}     -- shown: each member's share of the measured total, full bar width
    for s = 1, MAX_SEGS do
        r.slotBars[s] = SlotBar()
        local m = CreateFrame("StatusBar", nil, r.bar)
        m:SetHeight(BAR_H)
        m:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        m:SetAlpha(0)
        m:Hide()
        r.measure[s] = m
        r.normBars[s] = SlotBar()
    end
    -- spans the measured chain, from the bar's left edge to the last fill's end:
    -- its width is the sum of everyone's percent, drawn by the game
    r.span = CreateFrame("Frame", nil, r.bar)
    r:Hide()
    rows[i] = r
end

local function BarsOn()
    return DB().threatBars ~= false
end

-- Space taken by one row: the health bar, plus the threat bar and the
-- border below it when the threat bar is on
local function RowStep()
    return ROW_H + 2 + (BarsOn() and BAR_H + 1 + CARD_IN or 0)
end

-- The row's borders (dark, and gold for your target) wrap the health bar
-- and the threat bar under it as one card
local function FitBorder(f, r, on)
    if not f then return end
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
    if on then
        f:SetPoint("BOTTOMRIGHT", r.bar, "BOTTOMRIGHT", CARD_IN, -CARD_IN)
    else
        f:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0)
    end
end

local function LayoutRows()
    local step = RowStep()
    local on = BarsOn()
    for i, r in ipairs(rows) do
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, -TOP - (i - 1) * step)
        r.bar:SetShown(on)
        FitBorder(r.edge, r, on)
        FitBorder(r.sel, r, on)
    end
end

--------------------------------------------------------------------------
-- Reading the mobs
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------
local MARK_ICON = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_%d:14:14|t"

local function SetMark(tex, idx, fs)
    if fs then fs:SetText("") end
    if IsSecret(idx) then
        -- cannot be read or checked: hand it to the game to print as an icon
        tex:Hide()
        if fs and not pcall(fs.SetFormattedText, fs, MARK_ICON, idx) then fs:SetText("") end
        return
    end
    idx = tonumber(idx)
    if not idx or idx < 1 or idx > 8 then tex:Hide() return end
    local n = idx - 1
    local col, row = n % 4, math.floor(n / 4)
    tex:SetTexCoord(col / 4, (col + 1) / 4, row / 4, (row + 1) / 4)
    tex:Show()
end


-- The threat number is always light grey; the LOOSE text is in the threat
-- status colour (pink in tank mode for a mob that is not on you)
local NUM_COLOR = { 0.7, 0.7, 0.7 }
local function Tint(r, status, loose)
    r.num:SetTextColor(NUM_COLOR[1], NUM_COLOR[2], NUM_COLOR[3])
    local c = loose and LOOSE_COLOR or STATUS_COLOR[status or -1]
    if c then
        r.pct:SetTextColor(c[1], c[2], c[3])
    else
        r.pct:SetTextColor(0.7, 0.7, 0.7)
    end
end

-- One block per member, widest first. Each entry has a value and either a
-- unit or a name and class (the preview). Past MAX_SEGS the rest are merged.
local function HideSlots(r)
    for s = 1, MAX_SEGS do
        r.slotBars[s]:Hide()
        r.normBars[s]:Hide()
    end
end

local function DrawBar(r, list)
    HideSlots(r)
    for s = 1, MAX_SEGS do r.measure[s]:Hide() end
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
            local w = (s == #blocks) and (TBAR_W - x) or math.floor(TBAR_W * b.value / total + 0.5)
            w = math.max(1, math.min(w, TBAR_W - x))
            if w >= 1 and x < TBAR_W then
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
                seg:SetVertexColor(cr * 0.8, cg * 0.8, cb * 0.8, 0.9)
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

local function SlotColor(sb, e)
    local name, class = e.name, e.class
    if not name and e.unit then name, class = UnitNameClass(e.unit) end
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then
        sb:SetStatusBarColor(c.r * 0.8, c.g * 0.8, c.b * 0.8, 0.9)
    else
        sb:SetStatusBarColor(0.5, 0.5, 0.5, 0.9)
    end
    return name
end

-- The hidden bar at full width, each member's block their share of the
-- total. The addon cannot add hidden percents, but the game can draw them:
-- the invisible measure chain lays every percent end to end, r.span's width
-- is then their sum, and each shown bar is filled to (its fill / that sum).
-- Widths come from the layout, so they may trail the values by one refresh.
-- Returns false when the game refuses any step; the caller then falls back.
local MEASURE_MAX = 300        -- a percent above this is cut (pulling is at 110/130)
local function DrawNormalized(r, slots, n)
    for s = 1, MAX_SEGS do
        local m, e = r.measure[s], slots[s]
        if e and s <= n then
            m:ClearAllPoints()
            if s == 1 then
                m:SetPoint("TOPLEFT", r.bar, "TOPLEFT", 0, 0)
            else
                m:SetPoint("TOPLEFT", r.measure[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 0, 0)
            end
            m:SetWidth(TBAR_W)
            m:SetMinMaxValues(0, MEASURE_MAX)
            if not pcall(m.SetValue, m, e.scaled) then m:SetValue(0) end
            m:Show()
        else
            m:Hide()
        end
    end
    r.span:ClearAllPoints()
    r.span:SetPoint("TOPLEFT", r.bar, "TOPLEFT", 0, 0)
    r.span:SetPoint("BOTTOMRIGHT", r.measure[n]:GetStatusBarTexture(), "BOTTOMRIGHT", 0, 0)

    local total = r.span:GetWidth()
    if total == nil then return false end
    -- a readable total of 0 means nothing is laid out yet
    if not IsSecret(total) and not (total > 0) then return false end
    local width = TBAR_W - (n - 1)   -- room for the 1 pixel gaps
    -- widest first, but only when every width can be read and compared;
    -- hidden widths keep the group order
    local widths, order, readable = {}, {}, true
    for s = 1, n do
        widths[s] = r.measure[s]:GetStatusBarTexture():GetWidth()
        order[s] = s
        if IsSecret(widths[s]) or type(widths[s]) ~= "number" then readable = false end
    end
    if readable then
        table.sort(order, function(a, b)
            if widths[a] ~= widths[b] then return widths[a] > widths[b] end
            return a < b
        end)
    end
    for s = 1, n do
        local sb, e = r.normBars[s], slots[order[s]]
        local w = widths[order[s]]
        sb:ClearAllPoints()
        if s == 1 then
            sb:SetPoint("TOPLEFT", r.bar, "TOPLEFT", 0, 0)
        else
            sb:SetPoint("TOPLEFT", r.normBars[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 1, 0)
        end
        sb:SetWidth(width)
        sb:SetMinMaxValues(0, total)
        sb:SetValue(w)
        local name = SlotColor(sb, e)
        -- the share as a number only when the game lets the addon read it
        local text = name or ""
        if not IsSecret(w) and not IsSecret(total) and type(w) == "number" then
            local share = math.floor(100 * w / total + 0.5)
            text = name and string.format("%d%% %s", share, name) or (share .. "%")
        end
        sb.label:SetText(text)
        sb:Show()
    end
    return true
end

-- The bar when some numbers are hidden. Each entry has a scaled percent
-- (maybe hidden) and either a unit or a name and class (the preview). The
-- percents are never compared or computed here, only handed to the game.
-- Normally drawn at full width by DrawNormalized; if the game refuses, one
-- equal slot per member in group order, each filled to the member's percent.
local function DrawSlots(r, slots)
    for s = 1, MAX_SEGS do
        r.segs[s]:Hide()
        r.segs[s].label:Hide()
    end
    HideSlots(r)
    local n = math.min(#slots, MAX_SEGS)
    if n == 0 then return end
    local okN, drawn = pcall(DrawNormalized, r, slots, n)
    if okN and drawn then return end
    for s = 1, MAX_SEGS do r.normBars[s]:Hide() end
    -- every member's bar spans the whole bar and runs to 100 per member, so
    -- n members all at 100 fill it exactly (less the 1 pixel gaps)
    local width = TBAR_W - math.max(0, n - 1)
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
            local name = SlotColor(sb, e)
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

-- Gold border and full health and threat bars when the mob is your target;
-- the others get faded bars. A hidden answer cannot be checked here, but
-- the game can still set the border and the fade by it.
local OTHER_HP_ALPHA = 0.25    -- health and threat bars of a mob that is not your target
local function SetTargeted(r, unit)
    local ok, same = pcall(UnitIsUnit, unit, "target")
    if not ok then
        r.sel:Hide()
        r.hp:SetAlpha(OTHER_HP_ALPHA)
        r.bar:SetAlpha(OTHER_HP_ALPHA)
        return
    end
    if IsSecret(same) then
        r.sel:Show()
        local canFade = r.sel.SetAlphaFromBoolean ~= nil
        if not (canFade and pcall(r.sel.SetAlphaFromBoolean, r.sel, same, 1, 0)) then
            r.sel:Hide()
        end
        for _, f in ipairs({ r.hp, r.bar }) do
            if not (canFade and pcall(f.SetAlphaFromBoolean, f, same, 1, OTHER_HP_ALPHA)) then
                f:SetAlpha(1)
            end
        end
        return
    end
    r.sel:SetAlpha(1)
    r.sel:SetShown(same == true)
    r.hp:SetAlpha(same == true and 1 or OTHER_HP_ALPHA)
    r.bar:SetAlpha(same == true and 1 or OTHER_HP_ALPHA)
end

local function DrawRow(r, t, tank)
    SetTargeted(r, t.unit)
    if not pcall(function() SetMark(r.mark, GetRaidTargetIndex(t.unit), r.markText) end) then
        r.mark:Hide()
        r.markText:SetText("")
    end
    if not pcall(function() r.name:SetText(UnitName(t.unit)) end) then r.name:SetText("?") end
    local okHp = pcall(function()
        r.hp:SetMinMaxValues(0, UnitHealthMax(t.unit))
        r.hp:SetValue(UnitHealth(t.unit))
    end)
    r.hp:SetShown(okHp)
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
    win:SetHeight(TOP + n * RowStep() + PAD - 2)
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
            SetMark(r.mark, f[2], r.markText)
            r.sel:SetAlpha(1)
            r.sel:SetShown(i == 1)   -- the first one as your target
            r.hp:SetAlpha(i == 1 and 1 or OTHER_HP_ALPHA)
            r.bar:SetAlpha(i == 1 and 1 or OTHER_HP_ALPHA)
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
    win:SetHeight(TOP + #fake * RowStep() + PAD - 2)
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
    -- the preview is redrawn too: the full-width hidden bar needs the layout
    -- of the refresh before
    if GetTime() < testUntil then SafeCall(DrawTest) return end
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

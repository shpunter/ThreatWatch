-- The threat bar: one block per group member, sized by their share of the
-- mob's threat and coloured by class, highest first. Used under each row of
-- the threat window (ThreatWatch_Window.lua) and under each enemy nameplate's
-- health bar (ThreatWatch_Plates.lua).
--
-- When the game hides the threat numbers from addons (secret values), the
-- addon cannot read, add or sort them, but the game still draws hidden
-- values handed to it: the bar then shows one block per group member (in
-- group order, or widest first when the drawn widths are readable), sized
-- by the game to that member's share of everyone's percents together, so
-- the bar is the full width (the share is printed only when readable). If
-- the game refuses that, each member gets up to 1/n of the bar, filled to
-- their percent of pulling the mob.
local ADDON, ns = ...
-- from the files loaded before this one
local IsSecret               = ns.IsSecret
local UnitNameClass          = ns.UnitNameClass

local MAX_SEGS = 8             -- blocks in a bar; the rest are merged into one grey block
local BAR_TEX = "Interface\\TargetingFrame\\UI-StatusBar"   -- the game's shaded bar look
local MEASURE_MAX = 300        -- a percent above this is cut (pulling is at 110/130)

-- A new, empty bar on `parent`. labels: print names and shares on the blocks
-- (off for bars too thin to read them).
local function CreateThreatBar(parent, width, height, labels)
    local b = CreateFrame("Frame", nil, parent)
    b:SetSize(width, height)
    b.w, b.h, b.labels = width, height, labels
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(0.04, 0.04, 0.04, 0.8)
    b.segs = {}
    for s = 1, MAX_SEGS do
        local seg = b:CreateTexture(nil, "ARTWORK")
        seg:SetTexture(BAR_TEX)
        seg:SetHeight(height)
        seg.label = b:CreateFontString(nil, "OVERLAY")
        seg.label:SetFont(STANDARD_TEXT_FONT, 8, "OUTLINE")
        seg.label:SetJustifyH("CENTER")
        seg.label:SetWordWrap(false)
        seg:Hide()
        seg.label:Hide()
        b.segs[s] = seg
    end
    -- the same bar when the numbers are hidden: one bar per member, the game
    -- fills each to that member's percent, and each starts where the fill of
    -- the one before ends, so the blocks grow with the threat
    local function SlotBar()
        local sb = CreateFrame("StatusBar", nil, b)
        sb:SetHeight(height)
        sb:SetStatusBarTexture(BAR_TEX)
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
        sb.label:SetShown(labels)
        sb:Hide()
        return sb
    end
    b.slotBars = {}     -- fallback: one 1/n slot per member
    b.measure = {}      -- invisible, gapless chain: each fill as wide as the member's percent
    b.normBars = {}     -- shown: each member's share of the measured total, full bar width
    for s = 1, MAX_SEGS do
        b.slotBars[s] = SlotBar()
        local m = CreateFrame("StatusBar", nil, b)
        m:SetHeight(height)
        m:SetStatusBarTexture(BAR_TEX)
        m:SetAlpha(0)
        m:Hide()
        b.measure[s] = m
        b.normBars[s] = SlotBar()
    end
    -- spans the measured chain, from the bar's left edge to the last fill's end:
    -- its width is the sum of everyone's percent, drawn by the game
    b.span = CreateFrame("Frame", nil, b)
    return b
end

-- For a bar whose width follows something else (a nameplate)
local function SetThreatBarWidth(b, width)
    if b.w ~= width then
        b.w = width
        b:SetWidth(width)
    end
end

local function HideSlots(b)
    for s = 1, MAX_SEGS do
        b.slotBars[s]:Hide()
        b.normBars[s]:Hide()
    end
end

-- One block per member, widest first. Each entry has a value and either a
-- unit or a name and class (the preview). Past MAX_SEGS the rest are merged.
local function DrawThreatBar(b, list)
    HideSlots(b)
    for s = 1, MAX_SEGS do b.measure[s]:Hide() end
    local W = b.w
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
        local seg, e = b.segs[s], blocks[s]
        if e and total > 0 then
            -- the last block takes what is left, so rounding leaves no gap
            local w = (s == #blocks) and (W - x) or math.floor(W * e.value / total + 0.5)
            w = math.max(1, math.min(w, W - x))
            if w >= 1 and x < W then
                local name, class, cr, cg, cb = e.name, e.class, 0.5, 0.5, 0.5
                if e.rest then
                    name = "+" .. e.count
                else
                    if not name and e.unit then name, class = UnitNameClass(e.unit) end
                    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
                    if c then cr, cg, cb = c.r, c.g, c.b end
                end
                -- a 1 pixel gap before every block but the first
                local gap = (s > 1 and w > 1) and 1 or 0
                seg:ClearAllPoints()
                seg:SetPoint("TOPLEFT", b, "TOPLEFT", x + gap, 0)
                seg:SetWidth(w - gap)
                seg:SetVertexColor(cr * 0.8, cg * 0.8, cb * 0.8, 0.9)
                seg:Show()
                -- the label only where the block is wide enough to read it
                local text
                if b.labels then
                    local share = math.floor(100 * e.value / total + 0.5)
                    if w >= 70 and name then text = string.format("%s %d%%", name, share)
                    elseif w >= 26 and name then text = name
                    elseif w >= 16 then text = share .. "%" end
                end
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
-- the invisible measure chain lays every percent end to end, b.span's width
-- is then their sum, and each shown bar is filled to (its fill / that sum).
-- Widths come from the layout, so they may trail the values by one refresh.
-- Returns false when the game refuses any step; the caller then falls back.
local function DrawNormalized(b, slots, n)
    for s = 1, MAX_SEGS do
        local m, e = b.measure[s], slots[s]
        if e and s <= n then
            m:ClearAllPoints()
            if s == 1 then
                m:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
            else
                m:SetPoint("TOPLEFT", b.measure[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 0, 0)
            end
            m:SetWidth(b.w)
            m:SetMinMaxValues(0, MEASURE_MAX)
            if not pcall(m.SetValue, m, e.scaled) then m:SetValue(0) end
            m:Show()
        else
            m:Hide()
        end
    end
    b.span:ClearAllPoints()
    b.span:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    b.span:SetPoint("BOTTOMRIGHT", b.measure[n]:GetStatusBarTexture(), "BOTTOMRIGHT", 0, 0)

    local total = b.span:GetWidth()
    if total == nil then return false end
    -- a readable total of 0 means nothing is laid out yet
    if not IsSecret(total) and not (total > 0) then return false end
    local width = b.w - (n - 1)   -- room for the 1 pixel gaps
    -- widest first, but only when every width can be read and compared;
    -- hidden widths keep the group order
    local widths, order, readable = {}, {}, true
    for s = 1, n do
        widths[s] = b.measure[s]:GetStatusBarTexture():GetWidth()
        order[s] = s
        if IsSecret(widths[s]) or type(widths[s]) ~= "number" then readable = false end
    end
    if readable then
        table.sort(order, function(x, y)
            if widths[x] ~= widths[y] then return widths[x] > widths[y] end
            return x < y
        end)
    end
    for s = 1, n do
        local sb, e = b.normBars[s], slots[order[s]]
        local w = widths[order[s]]
        sb:ClearAllPoints()
        if s == 1 then
            sb:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
        else
            sb:SetPoint("TOPLEFT", b.normBars[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 1, 0)
        end
        sb:SetWidth(width)
        sb:SetMinMaxValues(0, total)
        sb:SetValue(w)
        local name = SlotColor(sb, e)
        if b.labels then
            -- the share as a number only when the game lets the addon read it
            local text = name or ""
            if not IsSecret(w) and not IsSecret(total) and type(w) == "number" then
                local share = math.floor(100 * w / total + 0.5)
                text = name and string.format("%d%% %s", share, name) or (share .. "%")
            end
            sb.label:SetText(text)
        end
        sb:Show()
    end
    return true
end

-- The bar when some numbers are hidden. Each entry has a scaled percent
-- (maybe hidden) and either a unit or a name and class (the preview). The
-- percents are never compared or computed here, only handed to the game.
-- Normally drawn at full width by DrawNormalized; if the game refuses, one
-- equal slot per member in group order, each filled to the member's percent.
local function DrawThreatSlots(b, slots)
    for s = 1, MAX_SEGS do
        b.segs[s]:Hide()
        b.segs[s].label:Hide()
    end
    HideSlots(b)
    local n = math.min(#slots, MAX_SEGS)
    if n == 0 then
        for s = 1, MAX_SEGS do b.measure[s]:Hide() end
        return
    end
    local okN, drawn = pcall(DrawNormalized, b, slots, n)
    if okN and drawn then return end
    for s = 1, MAX_SEGS do b.normBars[s]:Hide() end
    -- every member's bar spans the whole bar and runs to 100 per member, so
    -- n members all at 100 fill it exactly (less the 1 pixel gaps)
    local width = b.w - math.max(0, n - 1)
    for s = 1, MAX_SEGS do
        local sb, e = b.slotBars[s], slots[s]
        if e and s <= n then
            sb:ClearAllPoints()
            if s == 1 then
                sb:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
            else
                -- start where the previous member's fill ends
                sb:SetPoint("TOPLEFT", b.slotBars[s - 1]:GetStatusBarTexture(), "TOPRIGHT", 1, 0)
            end
            sb:SetWidth(width)
            sb:SetMinMaxValues(0, 100 * n)
            local name = SlotColor(sb, e)
            if not pcall(sb.SetValue, sb, e.scaled) then sb:SetValue(0) end
            if b.labels then
                -- the block's width is unknown here: the label is cut where it ends
                local okL
                if name then
                    okL = pcall(sb.label.SetFormattedText, sb.label, "%.0f%% %s", e.scaled, name)
                else
                    okL = pcall(sb.label.SetFormattedText, sb.label, "%.0f%%", e.scaled)
                end
                if not okL then sb.label:SetText(name or "") end
            end
            sb:Show()
        else
            sb:Hide()
        end
    end
end

-- Draws mob t's bar (from ThreatWatch_Read.lua); false when there is nothing to draw
local function DrawThreatBarFor(b, t)
    if t.anyHidden then
        if #t.slots == 0 then return false end
        DrawThreatSlots(b, t.slots)
    else
        if #t.list == 0 then return false end
        DrawThreatBar(b, t.list)
    end
    return true
end

-- /threat bars
local function ThreatBarsOn()
    return ns.DB().threatBars ~= false
end

-- shared with the other ThreatWatch files
ns.CreateThreatBar = CreateThreatBar
ns.DrawThreatBar = DrawThreatBar
ns.DrawThreatBarFor = DrawThreatBarFor
ns.DrawThreatSlots = DrawThreatSlots
ns.SetThreatBarWidth = SetThreatBarWidth
ns.ThreatBarsOn = ThreatBarsOn

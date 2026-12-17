-- Threat window on/off, keybind and /threat (also /aggro) with its options
-- (test, reset, plates, bars, tank, alert, debug, help). The window itself is
-- ThreatWatch_Window.lua; reading the mobs is ThreatWatch_Read.lua.
local ADDON, ns = ...
-- from the files loaded before this one
local CycleTankMode          = ns.CycleTankMode
local DB                     = ns.DB
local GroupUnits             = ns.ThreatGroupUnits
local HideThreatWindow       = ns.HideThreatWindow
local IsSecret               = ns.IsSecret
local PlayerIsTank           = ns.PlayerIsTank
local Print                  = ns.Print
local ResetThreatPosition    = ns.ResetThreatPosition
local SafeCall               = ns.SafeCall
local ShowThreatTest         = ns.ShowThreatTest
local ToggleAggroAlert       = ns.ToggleAggroAlert
local ToggleThreatPlates     = ns.ToggleThreatPlates

-- Enemy nameplates must be on for the addon to see nearby mobs.
-- The game refuses this setting during combat, so it is only tried outside.
local function EnsureNameplates()
    if InCombatLockdown and InCombatLockdown() then return end
    local ok, shown = pcall(GetCVar, "nameplateShowEnemies")
    if ok and (shown == "0" or shown == 0) then
        if pcall(SetCVar, "nameplateShowEnemies", "1") then
            Print("Enemy nameplates turned on (the threat window sees mobs through them).")
        end
    end
end

function ThreatWatch_Toggle()
    DB().threat = not DB().threat
    Print("Threat window " .. (DB().threat and "on" or "off") .. ".")
    if DB().threat then EnsureNameplates() else HideThreatWindow() end
end

local HELP = {
    "  /threat          toggle the threat window: every mob in combat, who it attacks, your threat % (also a keybind)",
    "  /threat test     show the threat window with made-up mobs for 30 seconds; drag it with the mouse to move it",
    "  /threat reset    put the threat window back at its starting spot",
    "  /threat plates   turn the threat bar and label under each enemy nameplate on or off",
    "  /threat bars     turn the threat bar under each mob (window and nameplates) on or off: one block per member, sized by their threat",
    "  /threat tank     tank mode: auto (found from role, stance or Righteous Fury) -> always on -> off",
    "  /threat alert    tank mode: warning and sound when a mob turns from you to someone else (on/off)",
    "  /threat debug    print the raw threat values the game gives for each mob in view",
    "  /threat help     this list",
}

-- /threat [test|...]
local function ThreatCommand(rest)
    rest = (rest or ""):lower()
    if rest == "test" then
        ShowThreatTest(30)
        Print("Threat window preview for 30 seconds (drag it to move it).")
    elseif rest == "alert" then
        Print("Lost-aggro alert for tanks " .. (ToggleAggroAlert() and "on" or "off") .. ".")
    elseif rest == "bars" then
        DB().threatBars = (DB().threatBars == false)
        Print("Threat bars under each mob " .. (DB().threatBars and "on" or "off") .. ".")
    elseif rest == "plates" then
        Print("Threat bars and labels on enemy nameplates " .. (ToggleThreatPlates() and "on" or "off") .. ".")
    elseif rest == "tank" then
        local mode = CycleTankMode()
        local tank, why = PlayerIsTank()
        Print(string.format("Threat tank mode: %s (right now: %s, %s).", mode,
            tank and "tank" or "not tank", why))
    elseif rest == "debug" then
        -- raw values the client gives for each mob, to see what is readable
        local function show(v) if IsSecret(v) then return "SECRET" end return tostring(v) end
        local okT, tank, why = pcall(PlayerIsTank)
        Print(string.format("tank mode: %s (%s)", okT and tostring(tank) or "error", tostring(why)))
        local members, seen = GroupUnits(), 0
        for i = 1, 40 do
            local unit = "nameplate" .. i
            local ok, exists = pcall(UnitExists, unit)
            if ok and (IsSecret(exists) or exists) then
                seen = seen + 1
                local _, combat = pcall(UnitAffectingCombat, unit)
                local _, hp = pcall(UnitHealth, unit)
                Print(string.format("%s: combat=%s  health=%s", unit, show(combat), show(hp)))
                local _, short = pcall(UnitThreatSituation, "player", unit)
                local _, onMe = pcall(UnitIsUnit, unit .. "target", "player")
                Print(string.format("   short threat=%s  targets me=%s", show(short), show(onMe)))
                for _, m in ipairs(members) do
                    local okE, mex = pcall(UnitExists, m)
                    if okE and (IsSecret(mex) or mex) then
                        local okT, tanking, status, scaled = pcall(UnitDetailedThreatSituation, m, unit)
                        Print(string.format("   %s: ok=%s tanking=%s status=%s pct=%s", m,
                            tostring(okT), show(tanking), show(status), show(scaled)))
                    end
                end
            end
        end
        if seen == 0 then Print("threat debug: no enemy nameplates in view.") end
    elseif rest == "help" then
        Print("Commands:")
        for _, line in ipairs(HELP) do Print(line) end
    elseif rest == "reset" then
        ResetThreatPosition()
        Print("Threat window moved back to its starting spot.")
    else
        ThreatWatch_Toggle()
    end
end

-- /threat [test|reset|plates|bars|tank|alert|debug|help], also /aggro
SLASH_THREATWATCH1 = "/threat"
SLASH_THREATWATCH2 = "/aggro"
SlashCmdList["THREATWATCH"] = function(msg)
    ThreatCommand((msg or ""):match("^%s*(.-)%s*$"))
end

-- Enemy nameplates back on after a login or reload, if the window is on
local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function()
    if DB().threat then SafeCall(EnsureNameplates) end
end)

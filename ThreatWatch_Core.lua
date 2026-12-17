-- Helpers shared by every ThreatWatch file: chat output, guarded calls,
-- secret-value check and the saved settings.
--
-- Files, in load order:
--   ThreatWatch_Core.lua        these helpers and the saved settings
--   ThreatWatch_Names.lua       group member name and class, coloured name with class icon
--   ThreatWatch_Role.lua        is the player tanking: group role, spec, stance or Righteous Fury
--   ThreatWatch_Bar.lua         threat bar: one class-coloured block per member, by their share
--   ThreatWatch_Plates.lua      threat bar and label under each enemy nameplate health bar
--   ThreatWatch_AggroAlert.lua  tank alert: a mob that was attacking you turns to someone else
--   ThreatWatch_Read.lua        reading the mobs: who is on each threat list, your threat, sort order
--   ThreatWatch_Window.lua      threat window: every mob in combat, who it attacks, your threat on it
--   ThreatWatch_Commands.lua    keybind, /threat with its options, nameplates on at login
local ADDON, ns = ...

BINDING_HEADER_THREATWATCH = "ThreatWatch"
-- The binding keeps its old BossNav name, so a key set while the threat
-- window was part of BossNav still works.
BINDING_NAME_BOSSNAV_TOGGLE_THREAT = "Toggle Threat Window"

ThreatWatchDB = ThreatWatchDB or {}

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffff6600[ThreatWatch]|r " .. tostring(msg))
end

-- Runs fn(...) like pcall, but prints an error the first time it happens,
-- so a broken feature says why instead of quietly stopping. Each distinct
-- error is printed once per session.
local reportedErrors = {}
local function ReportError(ok, ...)
    if not ok then
        local err = tostring((...))
        if not reportedErrors[err] then
            reportedErrors[err] = true
            Print("|cffff4444error:|r " .. err .. "  (please report this line)")
        end
    end
    return ok, ...
end
local function SafeCall(fn, ...)
    return ReportError(pcall(fn, ...))
end

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

-- Settings that used to live in BossNav's saved settings
local OLD_KEYS = { "threat", "threatPos", "threatPlates", "threatTank", "aggroAlert" }

-- The saved settings, with defaults filled in. The game swaps in the saved
-- table after this file loads, so a new table is prepared again. The first
-- time, the threat settings are copied over from BossNav.
local preparedDB
local function DB()
    if ThreatWatchDB == preparedDB then return ThreatWatchDB end
    if not ThreatWatchDB.copiedFromBossNav and type(BossNavDB) == "table" then
        for _, key in ipairs(OLD_KEYS) do
            if ThreatWatchDB[key] == nil then ThreatWatchDB[key] = BossNavDB[key] end
        end
        ThreatWatchDB.copiedFromBossNav = true
    end
    if ThreatWatchDB.threat == nil then ThreatWatchDB.threat = true end   -- window on by default
    preparedDB = ThreatWatchDB
    return ThreatWatchDB
end

-- shared with the other ThreatWatch files
ns.DB = DB
ns.IsSecret = IsSecret
ns.Print = Print
ns.SafeCall = SafeCall

-- Group member names for the threat window and the aggro alert: name and
-- class of a unit, and the name in its class colour with a class icon.
local ADDON, ns = ...
-- from the files loaded before this one
local IsSecret               = ns.IsSecret

local function Plain(v)
    if not IsSecret(v) and type(v) == "string" and v ~= "" then return v end
    return nil
end

-- Name and class token ("MAGE") of a group unit, trying the unit itself, then its GUID record
local function UnitNameClass(unit)
    local ok, uname = pcall(UnitName, unit)
    local name = ok and Plain(uname) or nil
    local ok2, _, uclass = pcall(UnitClass, unit)
    local class = ok2 and Plain(uclass) or nil
    if not (name and class) and GetPlayerInfoByGUID then
        local okG, guid = pcall(UnitGUID, unit)
        if okG and Plain(guid) then
            local okI, _, engClass, _, _, _, gname = pcall(GetPlayerInfoByGUID, guid)
            if okI then
                name = name or Plain(gname)
                class = class or Plain(engClass)
            end
        end
    end
    return name, class
end

-- Small round class icon as an inline texture escape, "" when the class is unknown
local CLASS_ICONS = "Interface\\TargetingFrame\\UI-Classes-Circles"
local function ClassIcon(class, size)
    local tc = class and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[class]
    if not tc then return "" end
    size = size or 14
    return string.format("|T%s:%d:%d:0:0:256:256:%d:%d:%d:%d|t ", CLASS_ICONS, size, size,
        tc[1] * 256, tc[2] * 256, tc[3] * 256, tc[4] * 256)
end

-- "Bob" in the class colour, white when the class is unknown
local function ColoredName(name, class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c and c.colorStr then return "|c" .. c.colorStr .. name .. "|r" end
    if c then return string.format("|cff%02x%02x%02x%s|r", c.r * 255, c.g * 255, c.b * 255, name) end
    return "|cffffffff" .. name .. "|r"
end

-- Class icon plus the coloured name (no icon when the class is unknown)
local function ColorName(name, class, iconSize)
    return ClassIcon(class, iconSize) .. ColoredName(name, class)
end

-- shared with the other ThreatWatch files
ns.ColorName = ColorName
ns.UnitNameClass = UnitNameClass

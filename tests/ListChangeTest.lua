-- luacheck: ignore 111 112 121 122 143
--
-- Changing the mount list: adding, resetting, and what the macro does next.

math.randomseed(1)

local function noop() end
local function stubTable()
    return setmetatable({}, { __index = function() return "" end })
end

LuckyUI      = { C = stubTable(), WC = stubTable() }
LuckyLog     = { New = function() return noop end }
LuckyStrings = { New = function(_, tbl) return tbl end }
function LuckyMedia(file) return file end
SlashCmdList  = {}
CharacterMountDB = {}

CharacterMount_MOUNT_TYPE = { NONE = "none", GROUND = "ground", FLYING = "flying", WATER = "water" }

-- Player state the roll checks before it will summon anything.
function IsMounted() return false end
function IsFlying() return false end
local inCombat = false
function InCombatLockdown() return inCombat end
function IsIndoors() return false end
function UnitIsDeadOrGhost() return false end
function UnitInVehicle() return false end
function UnitOnTaxi() return false end
function UnitClass() return "Druid", "DRUID" end
function UnitRace() return "Human", "Human" end
function UnitName() return "Tester" end
function GetRealmName() return "Realm" end
local form
function GetShapeshiftFormID() return form end
local cancelled = 0
function CancelShapeshiftForm() cancelled = cancelled + 1 end
C_SpellBook = { IsSpellInSpellBook = function() return true end }
C_SpecializationInfo = { GetSpecialization = function() return nil end }
function IsSpellKnown() return false end
function IsSpellKnownByPlayer() return false end
function GetMacroIndexByName() return 0 end
C_Timer  = { After = noop }
C_Spell  = { GetSpellInfo = function(id) return { name = "Form " .. id, iconID = 1 } end }
C_AddOns = { IsAddOnLoaded = function() return false end }
C_CVar   = { GetCVarBool = function() return false end }
C_Map    = { GetBestMapForUnit = function() return nil end, GetMapInfo = function(id) return { name = "Zone " .. id } end }
C_Calendar = setmetatable({}, { __index = function() return noop end })

local MOUNTS = { 101, 102 }
C_MountJournal = {
    GetMountIDs = function() return MOUNTS end,
    GetMountInfoByID = function(id)
        return "Mount " .. tostring(id), nil, "icon", nil, true, nil, nil, nil, nil, nil, true
    end,
    GetMountInfoExtraByID = function() return nil, nil, nil, nil, 230, nil, nil, nil, nil, false end,
    SummonByID = function(id) CharacterMount.__summoned = id end,
}

local now = 0
function GetTime() return now end

local frames = {}
function CreateFrame(_, name)
    local frame = setmetatable({ scripts = {}, attributes = {} }, {
        __index = function(_, key)
            if key == "SetScript" then
                return function(self, name, fn) self.scripts[name] = fn end
            end
            if key == "SetAttribute" then
                return function(self, name, value) self.attributes[name] = value end
            end
            return noop
        end,
    })
    if name then _G[name] = frame end
    frames[#frames + 1] = frame
    return frame
end

dofile("src/Strings.lua")
dofile("src/CharacterMountHelpers.lua")
dofile("src/MountData.lua")
dofile("src/CharacterMountHolidays.lua")
dofile("src/CharacterMountRecency.lua")
dofile("src/CharacterMount.lua")


for _, key in ipairs({ "IsSubmerged", "IsSwimming", "IsAltKeyDown", "IsControlKeyDown", "IsShiftKeyDown",
                       "IsFlyableArea", "IsAdvancedFlyableArea" }) do
    _G[key] = function() return false end
end
function UnitLevel() return 80 end
function GetMirrorTimerInfo() return "UNKNOWN" end
local zone = "Zone 1"
function GetZoneText() return zone end

local failed, passed = 0, 0
local function check(ok, why)
    if ok then passed = passed + 1 else failed = failed + 1; io.stderr:write("FAIL: " .. why .. "\n") end
end

for _, frame in ipairs(frames) do
    if frame.scripts.OnEvent then frame.scripts.OnEvent(frame, "ADDON_LOADED", "Luckys_Character_Mount") end
end
local db = CharacterMount.db
db.onboardingComplete = true
CharacterMountDB["Alt-Realm"] = {
    additions = {}, exclusions = {}, holidayOnly = { [101] = { Brewfest = true } }, preservedSettings = { [101] = {} },
}

-- Adding to an alt starts from defaults, as adding to yourself does.
CharacterMount.FormatCharacter = function(key) return key end
print = noop
CharacterMount.AddMountToCharacters(101, { "Alt-Realm" })
local alt = CharacterMountDB["Alt-Realm"]
check(alt.additions[101] == "manual", "the alt gets the mount")
check(not alt.holidayOnly[101], "the alt's old holiday limit is gone")
check(not alt.preservedSettings[101], "and so are settings kept from an earlier removal")

-- A form that leaves the list leaves the macro too.
local button = CharacterMountButton
db.additions = { ["spell:783"] = "manual" }
CharacterMount.PreRoll()
check(button.attributes.macrotext:find("/cast", 1, true), "Travel Form is cast by the macro")
db.holidayOnly = { [101] = { Brewfest = true } }
SlashCmdList.CHARACTERMOUNT("reset all")
check(not next(db.additions), "reset all empties the list")
check(not button.attributes.macrotext:find("/cast", 1, true), "and the macro stops casting Travel Form")
check(not next(db.holidayOnly), "and holiday limits are cleared")
db.holidayOnly = { [101] = { Brewfest = true } }
SlashCmdList.CHARACTERMOUNT("reset")
check(not next(db.holidayOnly), "a plain reset clears them as well")

-- Cancelling a form is blocked in combat, so it is not tried.
form = 3
CharacterMount.MountRandom()
check(cancelled == 1, "a druid leaves the form out of combat")
inCombat = true
CharacterMount.MountRandom()
check(cancelled == 1, "and is not made to try in combat")
inCombat = false

-- Vashj'ir is recognised in every language.
check(not CharacterMount_IsMountTypeMatch("water", 232, false), "no seahorse on land")
zone = "Zone 205"
check(CharacterMount_IsMountTypeMatch("water", 232, false), "the seahorse counts in the Shimmering Expanse")

io.write(("ListChangeTest: %d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)

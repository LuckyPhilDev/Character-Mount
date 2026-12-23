-- Checks that today's holidays are recognised in every game language.
-- Run from the addon root: lua tests/HolidayTest.lua
local events
C_Calendar = {
    GetMonthInfo = function() return { year = 2026, month = 12 } end,
    GetNumDayEvents = function() return #events end,
    GetDayEvent = function(_, _, index) return events[index] end,
}
C_DateAndTime = { GetCurrentCalendarTime = function() return { year = 2026, month = 12, monthDay = 23 } end }
local SECRET = {}
function issecretvalue(value) return value == SECRET end
LuckyLog = { New = function() return function() end end }
LuckyStrings = { New = function(_, strings) return strings end }
CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end

dofile("src/Strings.lua")
dofile("src/MountData.lua")
dofile("src/CharacterMountHolidays.lua")

local function active(title, today)
    events = today
    CharacterMount.RefreshHolidays()
    return CharacterMount.IsHolidayActive(title)
end

assert(active("Feast of Winter Veil", { { calendarType = "HOLIDAY", eventID = 141, title = "Winterhauchfest" } }),
    "a holiday is recognised by its ID when its title is in another language")
assert(active("Darkmoon Faire", { { calendarType = "HOLIDAY", eventID = 1, title = "Darkmoon Faire" } }),
    "a new event ID is still recognised by its English title")
assert(not active("Feast of Winter Veil", { { calendarType = "HOLIDAY", eventID = 141, title = "Brewfest" } }),
    "a title we know counts for more than the ID")
assert(not active("Brewfest", { { calendarType = "HOLIDAY", eventID = 141, title = "Winterhauchfest" } }),
    "another holiday is not running")
assert(not active("Feast of Winter Veil", { { calendarType = "PLAYER", eventID = 141, title = "Raid" } }),
    "a player's own event is not a holiday, whatever its ID")
assert(not active("Brewfest", { { calendarType = "PLAYER", eventID = SECRET, title = SECRET } }),
    "a hidden event is skipped")

local owner = {}
for title, eventIDs in pairs(CharacterMount.MountData.HOLIDAY_EVENT_IDS) do
    for _, eventID in ipairs(eventIDs) do
        assert(not owner[eventID], eventID .. " belongs to two holidays")
        owner[eventID] = title
    end
end
CharacterMountDB = { microHolidaysEnabled = true }
for _, title in ipairs(CharacterMount.MountData.GetHolidayList()) do
    assert(CharacterMount.MountData.HOLIDAY_EVENT_IDS[title], title .. " has no event ID")
end

print("HolidayTest passed")

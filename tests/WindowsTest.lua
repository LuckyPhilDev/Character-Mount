-- luacheck: ignore 111 112 113 121 122
-- Opens the real mount list and first-time setup windows on a stand-in client.
-- Run from the addon root: lua tests/WindowsTest.lua

local frames = {}
local Region = {}
-- Anything not modelled does nothing, so the test only fails on the addon.
Region.__index = function(_, key)
    if Region[key] then return Region[key] end
    return type(key) == "string" and key:match("^[A-Z]") and function() end or nil
end
function Region:Show() self.shown = true; if self.scripts.OnShow then self.scripts.OnShow(self) end end
function Region:Hide() self.shown = false end
function Region:SetShown(shown) self.shown = shown and true or false end
function Region:IsShown() return self.shown end
function Region:SetText(text) self.text = text end
function Region:SetTextColor(r, g, b) self.colour = { r, g, b } end
function Region:GetStringWidth() return #(self.text or "") * 6 end
function Region:SetWidth(width) self.width = width end
function Region:SetChecked(checked) self.checked = checked and true or false end
function Region:GetChecked() return self.checked end
function Region:SetDesaturated(grey) self.grey = grey end
function Region:SetScript(script, handler) self.scripts[script] = handler end
function Region:GetParent() return self.parent end
local function newRegion(parent) return setmetatable({ shown = true, scripts = {}, parent = parent }, Region) end
function Region:CreateFontString() return newRegion(self) end
function Region:CreateTexture() return newRegion(self) end

function CreateFrame(_, _, parent)
    local frame = newRegion(parent)
    frames[#frames + 1] = frame
    return frame
end
local function click(button)
    if button.isCheck then button.checked = not button.checked end
    button.scripts.OnClick(button, "LeftButton")
end

UIParent, GameTooltip = newRegion(), newRegion()
UISpecialFrames, StaticPopupDialogs = {}, {}
tinsert = table.insert
UnitRace = function() return "Orc", "Orc" end
UnitClass = function() return "Druid", "DRUID" end
UnitName = function() return "Tester" end
RAID_CLASS_COLORS = {}
print = function() end

local colours = setmetatable({}, { __index = function(all, name)
    all[name] = { #name / 100, 0.5, 0.5, 1 }
    return all[name]
end })
LuckyUI = {
    C = colours, WC = setmetatable({}, { __index = function() return "" end }),
    CreatePanel = function(_, parent) return CreateFrame("Frame", nil, parent) end,
    CreateHeader = function(frame) frame.header = CreateFrame("Frame", nil, frame) end,
    CreateSearchBox = function(parent) return CreateFrame("EditBox", nil, parent) end,
    CreateButton = function(parent, text)
        local button = CreateFrame("Button", nil, parent)
        button.text = text
        return button
    end,
    CreateCheckbox = function(parent)
        local check = CreateFrame("CheckButton", nil, parent)
        check.isCheck = true
        return check
    end,
}
LuckyStrings = { New = function(_, strings) return strings end }

local mounts = {
    [1] = "Swift Wolf", [2] = "Brown Wolf", [3] = "Black Raptor", [4] = "Windsurfer", [5] = "Shop Bear",
}
C_MountJournal = {
    GetMountInfoByID = function(id) return mounts[id], id, "icon" .. id, false, true, 1, false, false, nil, false, true end,
    GetMountInfoExtraByID = function(id) return nil, nil, nil, nil, id == 4 and 247 or 230 end,
}

CharacterMount = {
    db = { additions = {}, exclusions = { [3] = true } },
    FORM_SPELLS = {},
    SourceLabel = { racial = "Racial", shop = "Shop" },
    SourcePillRGB = { racial = colours.info, shop = colours.goldPrimary },
    MountData = {
        GetClassMountIDs = function() return {} end,
        GetSuggestedClassMountIDs = function() return {} end,
        GetRacialMountIDs = function() return { 1, 2, 4 } end,
        GetSuggestedRaceMountIDs = function() return {} end,
        GetRareMountIDs = function() return {} end,
        GetShopMountIDs = function() return { 5 } end,
        GetMountGroup = function(id) return id <= 2 and "Wolves" or nil end,
    },
    GetEffectiveMountList = function()
        return { { id = 1, name = "Swift Wolf", icon = "icon1", source = "racial" },
                 { id = 5, name = "Shop Bear", icon = "icon5", source = "shop" } }
    end,
    IsMountEnabledForCurrentSpec = function(id) return id ~= 5 end,
    GetMountSpecCounts = function(id) return id == 5 and 1 or 4, 4 end,
    PreRoll = function() end,
}
dofile("src/Strings.lua")
dofile("src/CharacterMountUI.lua")
dofile("src/CharacterMountOnboarding.lua")

local previewed
CharacterMount.ShowMountPreview = function(id) previewed = id end

local function rowFor(name)
    for _, frame in ipairs(frames) do
        local label = rawget(frame, "nameLabel")
        if frame.shown and label and label.text == name then return frame end
    end
    error("no row for " .. name, 2)
end

-- The mount list.
CharacterMount.CreateUI()
CharacterMount.frame:Show()
local wolf, bear = rowFor("Swift Wolf"), rowFor("Shop Bear")
assert(wolf.sourceLabel.text == "Racial" and wolf.sourceLabel.colour[1] == colours.info[1], "a row names its source")
assert(wolf.pill.width == 48, "in a pill that fits the word")
assert(bear.pill.width == 36, "and never shrinks too far")
assert(wolf.specBtn.text == "4/4" and bear.specBtn.text == "1/4", "a row counts the specs it is on for")
assert(not wolf.icon.grey and bear.icon.grey, "a mount that is off for this spec is greyed")
wolf.scripts.OnMouseUp(wolf, "LeftButton")
assert(previewed == 1, "clicking a row previews its mount")
wolf.scripts.OnEnter(wolf)
click(CharacterMount.frame.viewToggle)
assert(rowFor("Black Raptor").actionBtn.text == CharacterMount.Strings.mountList.restore, "the other list restores")
CharacterMount.frame:Hide()
wolf.shown, bear.shown = false, false

-- First-time setup.
CharacterMount.ShowOnboarding()
local swift, brown, shop = rowFor("Swift Wolf"), rowFor("Brown Wolf"), rowFor("Shop Bear")
local function header(text)
    for _, frame in ipairs(frames) do
        if frame.shown and rawget(frame, "check") and rawget(frame, "text") and type(frame.text) == "table"
            and frame.text.text == text then return frame end
    end
    error("no header " .. text, 2)
end
local ground, wolves = header("Ground"), header("Wolves")
assert(swift.check.checked and not shop.check.checked, "shop mounts are opted into")
assert(wolves.check.checked and not ground.check.checked, "a header is ticked when all below it are")
assert(shop.sourceLabel.text == "Shop", "setup rows name their source too")
shop.scripts.OnMouseUp(shop, "LeftButton")
assert(previewed == 5, "and preview on click")

click(ground.check)
assert(shop.check.checked and brown.check.checked and wolves.check.checked, "a category ticks everything in it")
click(wolves.check)
assert(not swift.check.checked and not brown.check.checked and shop.check.checked, "a group only its own")
assert(not ground.check.checked, "which unticks the category")
click(swift.check)
click(brown.check)
assert(wolves.check.checked and ground.check.checked, "ticking the last mount ticks its headers")
click(brown.check)
assert(not wolves.check.checked and not ground.check.checked, "and unticking one unticks them")

CharacterMount.ApplyOnboarding()
local added = CharacterMount.db.additions
assert(added[1] == "racial" and added[4] == "racial" and added[5] == "shop" and not added[2], "adds what was ticked")

-- The settings panel lists the same mounts. The panel library is a stand-in that
-- hands back itself, apart from the area the list is built in and the open hook.
for _, frame in ipairs(frames) do frame.shown = false end
local opened
local kit = {}
setmetatable(kit, { __index = function() return kit end, __call = function() return kit end })
LuckySettings = {
    Rich = { Theme = colours, Font = "font" },
    NewRichPanel = function()
        return setmetatable({ OnOpen = function(_, fn) opened = fn end }, { __index = function() return function()
            return setmetatable({ Fill = function() return CreateFrame("Frame") end }, { __index = kit })
        end end })
    end,
}
CharacterMountDB = {}
LuckyPromo = kit
CharacterMount.MountData.HOLIDAYS, CharacterMount.MountData.MICRO_HOLIDAYS = {}, {}
dofile("src/CharacterMountSettings.lua")
CharacterMount.InitSettings()
opened()
wolf, bear = rowFor("Swift Wolf"), rowFor("Shop Bear")
assert(wolf.sourceLabel.text == "Racial" and wolf.pill.width == 46, "settings rows name their source")
assert(bear.specBtn.text == "1/4" and bear.icon.grey and not wolf.icon.grey, "and show the specs")

print("WindowsTest: OK")

-- Character Mount: Core logic, macro management, and event handling.

CharacterMount = CharacterMount or {}

local ADDON_NAME = "Luckys_Character_Mount"
local S          = CharacterMount.Strings
local PREFIX     = LuckyUI.WC.goldAccent .. S.addon.prefix .. LuckyUI.WC.reset

-- Chat warnings for blocked mount attempts. Mashing the macro while waiting
-- for combat to drop would otherwise flood chat, so repeats of the same
-- message are dropped for a few seconds.
local WARN_THROTTLE_SECONDS = 3
local lastWarnAt = {}

local function Warn(message)
    if CharacterMountDB.quietMountWarnings then return end
    local now = GetTime()
    if lastWarnAt[message] and now - lastWarnAt[message] < WARN_THROTTLE_SECONDS then
        return
    end
    lastWarnAt[message] = now
    print(PREFIX .. " " .. message)
end

-- ---------------------------------------------------------------------------
-- Mount source display (domain-specific, references LuckyUI colors)
-- ---------------------------------------------------------------------------

CharacterMount.SourceColor = {
    racial          = LuckyUI.WC.info,
    class           = LuckyUI.WC.danger,
    class_form      = LuckyUI.WC.danger,
    manual          = LuckyUI.WC.success,
    suggested_class = LuckyUI.WC.success,
    suggested_race  = LuckyUI.WC.info,
    rare            = LuckyUI.WC.purple,
    shop            = LuckyUI.WC.goldPrimary,
    favourite       = LuckyUI.WC.goldAccent,
}

CharacterMount.SourceLabel = {
    racial          = S.sources.racial,
    class           = S.sources.class,
    class_form      = S.sources.class,
    manual          = S.sources.manual,
    suggested_class = S.sources.suggested,
    suggested_race  = S.sources.racial,
    rare            = S.sources.rare,
    shop            = S.sources.shop,
    favourite       = S.sources.favourite,
}

-- RGB values for pill/tag backgrounds (matched to SourceColor)
CharacterMount.SourcePillRGB = {
    racial          = LuckyUI.C.info,
    class           = LuckyUI.C.danger,
    class_form      = LuckyUI.C.danger,
    manual          = LuckyUI.C.success,
    suggested_class = LuckyUI.C.success,
    suggested_race  = LuckyUI.C.info,
    rare            = LuckyUI.C.purple,
    shop            = LuckyUI.C.goldPrimary,
    favourite       = LuckyUI.C.goldAccent,
}

-- Spell-based "mounts" (class/racial forms). Keyed by a synthetic ID
-- constructed as "spell:<spellID>". Entries store the spell info needed
-- to cast the form and display it in the UI.
-- Travel Form (783) adapts to context: flight in flyable areas, cheetah on
-- ground, aquatic in water — so a single entry with category "all" is correct.
CharacterMount.FORM_SPELLS = {
    DRUID_TRAVEL    = { spellID = 783,    name = S.forms.travelForm,  category = "all" },
    DRACTHYR_SOAR   = { spellID = 369536, name = S.forms.soar,        category = "flying" },
    WORGEN_RUNNING  = { spellID = 87840,  name = S.forms.runningWild, category = "ground" },
}

-- Reverse lookup: spellID → category (used by MountRandom for type matching)
CharacterMount.FORM_SPELLS_BY_ID = {}
for _, form in pairs(CharacterMount.FORM_SPELLS) do
    CharacterMount.FORM_SPELLS_BY_ID[form.spellID] = form.category
end

-- Module-level references set during ADDON_LOADED
local db      -- CharacterMountDB[charKey] for the current character
local charKey -- "CharName-RealmName"

-- Debug logging — only prints when debugMode is true (account-wide setting)
local devLog = LuckyLog:New(PREFIX, function()
    return CharacterMountDB and CharacterMountDB.debugMode
end)

-- ---------------------------------------------------------------------------
-- Saved variable helpers
-- ---------------------------------------------------------------------------

local function GetCharacterKey()
    return UnitName("player") .. "-" .. GetRealmName()
end

local function InitDB()
    charKey = GetCharacterKey()
    CharacterMountDB = CharacterMountDB or {}

    if not CharacterMountDB[charKey] then
        CharacterMountDB[charKey] = {
            additions      = {},
            exclusions     = {},
            specExclusions = {},
        }
    end

    local charData = CharacterMountDB[charKey]

    -- Migrate legacy 'mounts' array (v0.x) → additions sparse set
    if charData.mounts then
        for _, id in ipairs(charData.mounts) do
            charData.additions[id] = true
        end
        charData.mounts = nil
    end

    charData.additions      = charData.additions      or {}
    charData.exclusions     = charData.exclusions     or {}
    charData.specExclusions = charData.specExclusions or {}
    charData.mountTypes     = charData.mountTypes     or {}
    charData.holidayOnly    = charData.holidayOnly    or {}

    db = charData
    CharacterMount.db = db
end

-- ---------------------------------------------------------------------------
-- Mount list construction
-- ---------------------------------------------------------------------------

local function GetRacialMounts()
    local localRace, englishRace = UnitRace("player")
    devLog("[DEBUG] UnitRace: localized='" .. tostring(localRace) .. "' english='" .. tostring(englishRace) .. "'")
    local ids = CharacterMount.MountData.GetRacialMountIDs(englishRace)
    devLog("[DEBUG] Racial mount IDs found for '" .. tostring(englishRace) .. "': " .. #ids)
    local result = {}
    for _, mountID in ipairs(ids) do
        local name, _, icon, _, _, _, _, _, _, _, isCollected =
            C_MountJournal.GetMountInfoByID(mountID)
        devLog("[DEBUG] Mount ID " .. mountID .. ": name='" .. tostring(name) .. "' isCollected=" .. tostring(isCollected))
        if isCollected and name then
            result[#result + 1] = { id = mountID, name = name, icon = icon, source = "racial" }
        end
    end
    return result
end

local function GetClassMounts()
    local _, classFile = UnitClass("player")
    local ids = CharacterMount.MountData.GetClassMountIDs(classFile)
    local result = {}
    for _, mountID in ipairs(ids) do
        local name, _, icon, _, _, _, _, _, _, _, isCollected =
            C_MountJournal.GetMountInfoByID(mountID)
        if isCollected and name then
            result[#result + 1] = { id = mountID, name = name, icon = icon, source = "class" }
        end
    end
    return result
end

--- Returns the effective mount list for the current character.
-- If onboarding is complete: additions − exclusions only (no auto racial/class).
-- If onboarding not done (legacy): (racial ∪ class ∪ additions) − exclusions.
function CharacterMount.GetEffectiveMountList()
    local seen   = {}
    local result = {}

    local function addIfNew(entry)
        if not seen[entry.id] and not db.exclusions[entry.id] then
            seen[entry.id] = true
            result[#result + 1] = entry
        end
    end

    -- Only auto-include racial/class if onboarding hasn't been completed
    if not db.onboardingComplete then
        for _, entry in ipairs(GetRacialMounts()) do addIfNew(entry) end
        for _, entry in ipairs(GetClassMounts())  do addIfNew(entry) end
    end

    for key, source in pairs(db.additions) do
        if not seen[key] and not db.exclusions[key] then
            -- Check for spell-based form entries (keyed as "spell:<id>")
            local spellID = type(key) == "string" and tonumber(key:match("^spell:(%d+)$"))
            if spellID then
                local spellInfo = C_Spell.GetSpellInfo(spellID)
                if spellInfo then
                    seen[key] = true
                    local srcTag = (type(source) == "string") and source or "class_form"
                    result[#result + 1] = {
                        id      = key,
                        spellID = spellID,
                        name    = spellInfo.name,
                        icon    = spellInfo.iconID,
                        source  = srcTag,
                    }
                end
            else
                local name, _, icon, _, _, _, _, _, _, _, isCollected =
                    C_MountJournal.GetMountInfoByID(key)
                if isCollected and name then
                    seen[key] = true
                    local srcTag = (type(source) == "string") and source or "manual"
                    result[#result + 1] = { id = key, name = name, icon = icon, source = srcTag }
                end
            end
        end
    end

    return result
end

-- ---------------------------------------------------------------------------
-- Per-spec availability
-- ---------------------------------------------------------------------------
-- Mounts are character-wide by default. db.specExclusions[mountID] is a set of
-- spec IDs the mount is turned off for: db.specExclusions[mountID][specID] = true.
-- A mount with no entry (or an empty set) is available for every spec.

local function GetCurrentSpecID()
    local idx = C_SpecializationInfo.GetSpecialization()
    if not idx then return nil end          -- below level 10: no active spec
    return (C_SpecializationInfo.GetSpecializationInfo(idx))
end

--- Ordered list of the character's specs: { { id, name, icon }, ... }
function CharacterMount.GetCharacterSpecs()
    local specs = {}
    local num = GetNumSpecializations()
    if not num then return specs end
    for i = 1, num do
        local id, name, _, icon = C_SpecializationInfo.GetSpecializationInfo(i)
        if id then
            specs[#specs + 1] = { id = id, name = name, icon = icon }
        end
    end
    return specs
end

--- Is the mount enabled for a specific spec ID?
function CharacterMount.IsMountEnabledForSpec(mountID, specID)
    if not specID then return true end
    local ex = db.specExclusions and db.specExclusions[mountID]
    return not (ex and ex[specID])
end

--- Is the mount enabled for the player's current spec? (true when no spec yet)
function CharacterMount.IsMountEnabledForCurrentSpec(mountID)
    local specID = GetCurrentSpecID()
    if not specID then return true end
    return CharacterMount.IsMountEnabledForSpec(mountID, specID)
end

--- Returns how many of the character's specs this mount is enabled for, and the total.
function CharacterMount.GetMountSpecCounts(mountID)
    local specs = CharacterMount.GetCharacterSpecs()
    local enabled = 0
    for _, spec in ipairs(specs) do
        if CharacterMount.IsMountEnabledForSpec(mountID, spec.id) then
            enabled = enabled + 1
        end
    end
    return enabled, #specs
end

--- Enable or disable a mount for a single spec, then refresh UI and macro.
function CharacterMount.SetMountSpecEnabled(mountID, specID, enabled)
    if not specID then return end
    db.specExclusions = db.specExclusions or {}
    if enabled then
        local ex = db.specExclusions[mountID]
        if ex then
            ex[specID] = nil
            if next(ex) == nil then db.specExclusions[mountID] = nil end
        end
    else
        db.specExclusions[mountID] = db.specExclusions[mountID] or {}
        db.specExclusions[mountID][specID] = true
    end
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    CharacterMount.PreRoll()
end

--- Drop all per-mount settings (called when it is added/removed/reset).
local function ClearMountSettings(mountID)
    if db.specExclusions then db.specExclusions[mountID] = nil end
    if db.mountTypes then db.mountTypes[mountID] = nil end
    if db.holidayOnly then db.holidayOnly[mountID] = nil end
end

--- Stash a mount's per-mount settings so a later restore can bring them back.
--- Must run before the mount leaves db.additions, or the source tag is lost.
local function PreserveMountSettings(mountID)
    db.preservedSettings = db.preservedSettings or {}
    db.preservedSettings[mountID] = {
        source         = db.additions and db.additions[mountID],
        specExclusions = db.specExclusions and db.specExclusions[mountID],
        mountTypes     = db.mountTypes and db.mountTypes[mountID],
        holidayOnly    = db.holidayOnly and db.holidayOnly[mountID],
    }
end

--- Re-instate settings stashed at removal time, then drop the stash.
local function RestoreMountSettings(mountID)
    local saved = db.preservedSettings and db.preservedSettings[mountID]
    if not saved then return end
    if saved.source then db.additions[mountID] = saved.source end
    db.specExclusions[mountID] = saved.specExclusions
    db.mountTypes[mountID]     = saved.mountTypes
    db.holidayOnly[mountID]    = saved.holidayOnly
    db.preservedSettings[mountID] = nil
end

-- ---------------------------------------------------------------------------
-- Per-mount "count as" types
-- ---------------------------------------------------------------------------
-- db.mountTypes[mountID] is the set of categories a mount is picked for, e.g.
-- { ground = true, flying = true }. No entry means "use the mount's real type",
-- so only mounts the player has customised take up saved-variable space.

local TYPE_OPTIONS = {
    { key = CharacterMount_MOUNT_TYPE.GROUND, label = S.mountTypes.ground },
    { key = CharacterMount_MOUNT_TYPE.FLYING, label = S.mountTypes.flying },
    { key = CharacterMount_MOUNT_TYPE.WATER,  label = S.mountTypes.water  },
}

local function GetMountTypeID(mountID)
    local _, _, _, _, mountTypeID = C_MountJournal.GetMountInfoExtraByID(mountID)
    return mountTypeID
end

--- The categories a mount currently counts as: the player's choice if they
--- made one, otherwise the mount's real types.
function CharacterMount.GetMountTypes(mountID)
    local chosen = db.mountTypes and db.mountTypes[mountID]
    if chosen then return chosen end
    return CharacterMount_GetNaturalMountTypes(GetMountTypeID(mountID))
end

function CharacterMount.IsMountCountedAs(mountID, mountType)
    return CharacterMount.GetMountTypes(mountID)[mountType] == true
end

function CharacterMount.SetMountCountedAs(mountID, mountType, enabled)
    db.mountTypes = db.mountTypes or {}
    local types = db.mountTypes[mountID]
    if not types then
        types = CharacterMount.GetMountTypes(mountID)
        db.mountTypes[mountID] = types
    end
    types[mountType] = enabled or nil
    CharacterMount.PreRoll()
end

--- Does this mount count as `category` right now? Honours the player's
--- "count as" choice, falling back to the mount's real type.
local function MountCountsAsCategory(mountID, category, mountTypeID, isSteadyFlight)
    local chosen = db.mountTypes and db.mountTypes[mountID]
    if not chosen then
        return CharacterMount_IsMountTypeMatch(category, mountTypeID, isSteadyFlight)
    end
    if not chosen[category] then return false end
    -- Underwater-only mounts still need real water; no setting changes that.
    if category == CharacterMount_MOUNT_TYPE.WATER
        and CharacterMount_IsWaterOnlyMount(mountTypeID) then
        return CharacterMount_IsMountTypeMatch(category, mountTypeID, isSteadyFlight)
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Holiday-gated mounts
-- ---------------------------------------------------------------------------
-- A gated mount only enters the random pool while one of its holidays runs.
-- db.holidayOnly[mountID] is the set of holiday titles it is gated to, e.g.
-- { ["Brewfest"] = true }. No entry means the mount is always available.

--- The holiday a mount belongs to by name, or nil if it isn't a holiday mount.
function CharacterMount.GetMountHoliday(mountID)
    return CharacterMount.MountData.GetMountHoliday(mountID)
end

--- The mount's holiday-gate set, or nil if ungated. Upgrades the legacy boolean
--- `true` (gate to the auto-detected holiday) to the set form in place.
local function HolidayGateSet(mountID)
    local gate = db.holidayOnly and db.holidayOnly[mountID]
    if gate == nil then return nil end
    if gate == true then
        local auto = CharacterMount.GetMountHoliday(mountID)
        gate = auto and { [auto] = true } or nil
        db.holidayOnly[mountID] = gate
    end
    return gate
end

function CharacterMount.GetHolidayGates(mountID)
    return HolidayGateSet(mountID)
end

function CharacterMount.IsHolidayGated(mountID, title)
    local set = HolidayGateSet(mountID)
    return set ~= nil and set[title] == true
end

function CharacterMount.SetHolidayGate(mountID, title, enabled)
    db.holidayOnly = db.holidayOnly or {}
    local set = HolidayGateSet(mountID) or {}
    set[title] = enabled or nil
    db.holidayOnly[mountID] = next(set) and set or nil
    CharacterMount.PreRoll()
end

--- Holiday titles to offer in a mount's assignment menu: the configured list,
--- plus any title the mount is already gated to. Without the second part,
--- switching micro-holidays back off would leave a gate the player can no longer
--- see, on a mount that silently stays out of the rotation.
function CharacterMount.GetAssignableHolidays(mountID)
    local titles, listed = {}, {}
    for _, title in ipairs(CharacterMount.MountData.GetHolidayList()) do
        titles[#titles + 1] = title
        listed[title] = true
    end
    for title in pairs(HolidayGateSet(mountID) or {}) do
        if not listed[title] then titles[#titles + 1] = title end
    end
    return titles
end

--- Quick "during its own holiday only" toggle for auto-detected holiday mounts.
function CharacterMount.IsHolidayOnly(mountID)
    local holiday = CharacterMount.GetMountHoliday(mountID)
    return holiday ~= nil and CharacterMount.IsHolidayGated(mountID, holiday)
end

function CharacterMount.SetHolidayOnly(mountID, enabled)
    local holiday = CharacterMount.GetMountHoliday(mountID)
    if holiday then CharacterMount.SetHolidayGate(mountID, holiday, enabled) end
end

--- False only for a gated mount none of whose holidays are currently running.
--- Everything else (ungated mounts) is always available.
function CharacterMount.IsMountAvailableNow(mountID)
    local set = HolidayGateSet(mountID)
    if not set then return true end
    for title in pairs(set) do
        if CharacterMount.IsHolidayActive(title) then return true end
    end
    return false
end

-- When a mount's own holiday is running, this percent of rolls are steered to a
-- holiday mount (any live one), so seasonal mounts surface more during their
-- event. User-tunable 10-100; the rest of the time a normal mount is rolled.
local DEFAULT_HOLIDAY_PICK_PERCENT = 50

local function HolidayPickPercent()
    return (CharacterMountDB and CharacterMountDB.holidayWeightPercent)
        or DEFAULT_HOLIDAY_PICK_PERCENT
end

-- A manual gate is the player's explicit assignment, so it wins over the
-- name-matched holiday when both exist.
local function EntryHolidayLive(entry)
    if not entry.id then return false end
    local set = CharacterMount.GetHolidayGates(entry.id)
    if set then
        for title in pairs(set) do
            if CharacterMount.IsHolidayActive(title) then return true end
        end
        return false
    end
    local holiday = CharacterMount.GetMountHoliday(entry.id)
    return holiday ~= nil and CharacterMount.IsHolidayActive(holiday)
end

--- Pick one entry from a pool. When it holds both live-holiday mounts and
--- normal ones, HolidayPickPercent% of rolls land on a (uniformly chosen)
--- holiday mount and the rest on a normal mount. Otherwise a plain uniform
--- pick. Returns nil for an empty pool.
local function WeightedPick(pool)
    local n = #pool
    if n == 0 then return nil end
    local holiday, normal = {}, {}
    for i = 1, n do
        if EntryHolidayLive(pool[i]) then
            holiday[#holiday + 1] = pool[i]
        else
            normal[#normal + 1] = pool[i]
        end
    end
    if #holiday == 0 then return normal[math.random(#normal)] end
    if #normal == 0 then return holiday[math.random(#holiday)] end
    if math.random() * 100 < HolidayPickPercent() then
        return holiday[math.random(#holiday)]
    end
    return normal[math.random(#normal)]
end

-- ---------------------------------------------------------------------------
-- Roll memory (see CharacterMountRecency.lua)
-- ---------------------------------------------------------------------------
-- Session state only. GetTime() restarts with the client, so a saved timestamp
-- would be meaningless, and forgetting a few rolls over a reload is invisible.
local rollState = { recent = {} }

local function VaryMounts()
    return CharacterMountDB.varyMounts ~= false
end

local function StaySeconds()
    return CharacterMountDB.stayOnMountSeconds or 0
end

local function StayForgetSeconds()
    return (CharacterMountDB.stayForgetMinutes or 0) * 60
end

--- The mount to stay on, or nil to roll. Shared by both roll sites so the
--- macro's pre-roll picks the journal lane whenever the summon itself will.
local function StickyPick(pool, category)
    return CharacterMount.Recency.StickyPick(
        pool, rollState, category, GetTime(), StaySeconds(), StayForgetSeconds())
end

-- ponytail: spell forms (Travel Form, Soar, Running Wild) sit outside both
-- rules, so only MountRandom records. PreRoll is the only place that can pick a
-- form and it runs a click early, so recording there would log forms the player
-- never cast, and filtering there would hand forms the share of every journal
-- mount being held back. Track them properly if the pre-roll ever learns which
-- macro was clicked.
local function RecordSummon(entry, category)
    CharacterMount.Recency.RecordSummon(
        rollState, entry.id, category, GetTime(), EntryHolidayLive(entry))
end

--- Roll `pool`, skipping whatever came up recently when the player wants
--- variety. Live holiday mounts are exempt so the holiday chance stays honest.
local function RollFrom(pool)
    if VaryMounts() then
        pool = CharacterMount.Recency.Filter(pool, rollState, EntryHolidayLive)
    end
    return WeightedPick(pool)
end

--- Open the per-mount spec and type dropdown anchored to `anchor`.
function CharacterMount.ShowSpecMenu(anchor, mountID)
    if not mountID or not MenuUtil or not MenuUtil.CreateContextMenu then return end
    local specs = CharacterMount.GetCharacterSpecs()
    local isJournalMount = type(mountID) == "number"
    if #specs == 0 and not isJournalMount then return end

    MenuUtil.CreateContextMenu(anchor, function(_, root)
        if #specs > 0 then
            root:CreateTitle(S.menu.useForSpecs)
            for _, spec in ipairs(specs) do
                root:CreateCheckbox(spec.name,
                    function()
                        return CharacterMount.IsMountEnabledForSpec(mountID, spec.id)
                    end,
                    function()
                        CharacterMount.SetMountSpecEnabled(mountID, spec.id,
                            not CharacterMount.IsMountEnabledForSpec(mountID, spec.id))
                        return MenuResponse.Refresh
                    end)
            end
        end

        if not isJournalMount then return end

        local natural  = CharacterMount_GetNaturalMountTypes(GetMountTypeID(mountID))
        local canFly   = natural[CharacterMount_MOUNT_TYPE.FLYING]

        if #specs > 0 then root:CreateDivider() end
        root:CreateTitle(S.menu.countAs)
        for _, option in ipairs(TYPE_OPTIONS) do
            local label = option.label
            if natural[option.key] then
                label = label .. LuckyUI.WC.textMuted .. S.menu.defaultSuffix .. LuckyUI.WC.reset
            end
            root:CreateCheckbox(label,
                function()
                    return CharacterMount.IsMountCountedAs(mountID, option.key)
                end,
                function()
                    CharacterMount.SetMountCountedAs(mountID, option.key,
                        not CharacterMount.IsMountCountedAs(mountID, option.key))
                    return MenuResponse.Refresh
                end)
        end

        if not canFly and CharacterMount.IsMountCountedAs(mountID, CharacterMount_MOUNT_TYPE.FLYING) then
            root:CreateTitle(LuckyUI.WC.danger
                .. S.menu.flyingButCannotFly .. LuckyUI.WC.reset)
        end

        if CharacterMountDB.holidayAssignEnabled then
            root:CreateDivider()
            local sub = root:CreateButton(S.menu.onlyDuringHoliday)
            for _, title in ipairs(CharacterMount.GetAssignableHolidays(mountID)) do
                sub:CreateCheckbox(title,
                    function()
                        return CharacterMount.IsHolidayGated(mountID, title)
                    end,
                    function()
                        CharacterMount.SetHolidayGate(mountID, title,
                            not CharacterMount.IsHolidayGated(mountID, title))
                        return MenuResponse.Refresh
                    end)
            end
        else
            local holiday = CharacterMount.GetMountHoliday(mountID)
            if holiday then
                root:CreateDivider()
                root:CreateCheckbox("During " .. holiday .. " only",
                    function()
                        return CharacterMount.IsHolidayOnly(mountID)
                    end,
                    function()
                        CharacterMount.SetHolidayOnly(mountID, not CharacterMount.IsHolidayOnly(mountID))
                        return MenuResponse.Refresh
                    end)
            end
        end
    end)
end

--- Tooltip for the per-mount spec/type button, shared by both list panels.
function CharacterMount.ShowSpecButtonTooltip(button, mountID)
    if not mountID then return end
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")

    local specs = CharacterMount.GetCharacterSpecs()
    if #specs > 0 then
        GameTooltip:AddLine(S.specTooltip.availableForSpecs)
        for _, spec in ipairs(specs) do
            if CharacterMount.IsMountEnabledForSpec(mountID, spec.id) then
                GameTooltip:AddLine(spec.name, 0.45, 0.85, 0.45)
            else
                GameTooltip:AddLine(spec.name .. S.specTooltip.specOffSuffix, 0.75, 0.4, 0.4)
            end
        end
    end

    if type(mountID) == "number" then
        if #specs > 0 then GameTooltip:AddLine(" ") end
        GameTooltip:AddLine(S.specTooltip.countsAs)
        local any = false
        for _, option in ipairs(TYPE_OPTIONS) do
            if CharacterMount.IsMountCountedAs(mountID, option.key) then
                GameTooltip:AddLine(option.label, 0.45, 0.85, 0.45)
                any = true
            end
        end
        if not any then
            GameTooltip:AddLine(S.specTooltip.nothingSelected, 0.75, 0.4, 0.4)
        end

        local gates = CharacterMount.GetHolidayGates(mountID)
        if gates and next(gates) then
            GameTooltip:AddLine(" ")
            for title in pairs(gates) do
                if CharacterMount.IsHolidayActive(title) then
                    GameTooltip:AddLine(S.specTooltip.onlyDuringActive:format(title), 0.45, 0.85, 0.45)
                else
                    GameTooltip:AddLine(S.specTooltip.onlyDuringIdle:format(title), 0.75, 0.4, 0.4)
                end
            end
        end
    end

    GameTooltip:AddLine(S.specTooltip.clickToChange, 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

-- ---------------------------------------------------------------------------
-- Public add / remove / unexclude
-- ---------------------------------------------------------------------------

local function AddToCharacterData(data, mountID)
    data.exclusions[mountID] = nil
    data.additions[mountID] = "manual"
    if data.specExclusions then data.specExclusions[mountID] = nil end
    if data.mountTypes then data.mountTypes[mountID] = nil end
    if data.holidayOnly then data.holidayOnly[mountID] = nil end
    if data.preservedSettings then data.preservedSettings[mountID] = nil end
end

--- Reset the removals and every per-mount setting, and with `additions` the
--- mounts the player added as well.
function CharacterMount.ClearLists(additions)
    if additions then db.additions = {} end
    db.exclusions        = {}
    db.specExclusions    = {}
    db.mountTypes        = {}
    db.holidayOnly       = {}
    db.preservedSettings = {}
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    CharacterMount.PreRoll()
end

function CharacterMount.AddMount(mountID)
    local name = C_MountJournal.GetMountInfoByID(mountID)
    if not name then
        print(PREFIX .. " " .. S.mounts.invalidID:format(tostring(mountID)))
        return false
    end
    AddToCharacterData(db, mountID)
    print(PREFIX .. " " .. S.mounts.added:format(name))
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    CharacterMount.PreRoll()
    return true
end

-- Account-wide settings share CharacterMountDB with the per-character lists.
local function IsCharacterData(data)
    return type(data) == "table" and data.additions and data.exclusions
end

function CharacterMount.AddMountToAllCharacters(mountID)
    local name = C_MountJournal.GetMountInfoByID(mountID)
    if not name then return false end

    for _, data in pairs(CharacterMountDB) do
        if IsCharacterData(data) then AddToCharacterData(data, mountID) end
    end
    print(PREFIX .. " " .. S.mounts.addedAllChars:format(name))
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    CharacterMount.PreRoll()
    return true
end

--- Sorted keys of every character with a list, except the one logged in.
function CharacterMount.GetOtherCharacters()
    local keys = {}
    for key, data in pairs(CharacterMountDB) do
        if key ~= charKey and IsCharacterData(data) then keys[#keys + 1] = key end
    end
    table.sort(keys)
    return keys
end

--- Class-coloured character name, with the realm only when it is not yours.
function CharacterMount.FormatCharacter(key)
    local name, realm = key:match("^(.-)%-(.*)$")
    if not name then return key end
    -- Our keys use GetRealmName ("Area 52"); the roster's use the normalized
    -- realm ("Area52"), as UnitFullName returns it.
    local class = LuckyRoster:GetClass(name .. "-" .. realm:gsub("[%s%-]", ""))
    local colour = class and RAID_CLASS_COLORS[class]
    local label = realm == GetRealmName() and name or key
    return colour and colour:WrapTextInColorCode(label) or label
end

--- Add `mountID` to each character key in `keys`, in one chat line.
function CharacterMount.AddMountToCharacters(mountID, keys)
    local name = C_MountJournal.GetMountInfoByID(mountID)
    if not name or #keys == 0 then return false end

    local labels = {}
    for i, key in ipairs(keys) do
        AddToCharacterData(CharacterMountDB[key], mountID)
        labels[i] = CharacterMount.FormatCharacter(key)
    end
    print(PREFIX .. " " .. S.mounts.addedOtherChars:format(name, table.concat(labels, ", ")))
    return true
end

function CharacterMount.RemoveMount(mountID)
    local name
    -- Handle spell-form IDs (e.g. "spell:783")
    local spellID = type(mountID) == "string" and tonumber(mountID:match("^spell:(%d+)$"))
    if spellID then
        local spellInfo = C_Spell.GetSpellInfo(spellID)
        name = spellInfo and spellInfo.name or S.forms.genericForm
    else
        name = C_MountJournal.GetMountInfoByID(mountID) or S.forms.genericMount
    end
    PreserveMountSettings(mountID)
    db.additions[mountID]  = nil
    db.exclusions[mountID] = true
    ClearMountSettings(mountID)
    print(PREFIX .. " " .. S.mounts.removed:format(name))
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    CharacterMount.PreRoll()
end

function CharacterMount.UnexcludeMount(mountID)
    db.exclusions[mountID] = nil
    db.additions[mountID]  = "manual"
    RestoreMountSettings(mountID)
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
end

-- Drop a mount from the excluded list without restoring it to the pool.
-- ponytail: for legacy pre-onboarding users this re-adds an excluded
-- racial/class mount to the auto pool; acceptable, see thread 1530345544621228062.
function CharacterMount.ForgetExclusion(mountID)
    db.exclusions[mountID] = nil
    if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
end

-- ---------------------------------------------------------------------------
-- MountRandom — called by the macro
-- ---------------------------------------------------------------------------

--- Encounters where Blizzard allows mounting during combat. SummonByID is
--- only situationally blocked in combat; in these zones the block is lifted,
--- and it works fine from insecure code (mount SPELL casts stay blocked even
--- from secure macros, so summoning by ID is the only path). Zone list
--- mirrors LiteMount's combat override.
local function IsCombatMountZone()
    -- Amirdrassil raid (Tindral Sageswift): 2234 is the parent of the
    -- relevant maps, so walk up the map tree from the player's map.
    local mapID = C_Map.GetBestMapForUnit("player")
    local id = mapID
    while id and id > 0 do
        if id == 2234 then return true end
        local info = C_Map.GetMapInfo(id)
        id = info and info.parentMapID
    end

    local instanceID = select(8, GetInstanceInfo())
    -- The Dawnbreaker dungeon (TWW).
    if instanceID == 2662 then return true end
    -- Manaforge Omega raid (Dimensius): only the fight's own maps.
    if instanceID == 2810 and mapID and mapID >= 2467 and mapID <= 2470 then
        return true
    end
    return false
end

-- Mounts summoned while their key is held, ahead of the list roll. Checked in
-- order and before the ground key, so a shared key goes to the first match.
local UTILITY_MOUNTS = {
    { setting = "vendorModifier",     default = "CTRL", ids = "GetVendorMountIDs",     missing = "noVendorMount" },
    { setting = "professionModifier", default = "NONE", ids = "GetProfessionMountIDs", missing = "noProfessionMount" },
}

local function UtilityModifier(utility)
    return CharacterMountDB[utility.setting] or utility.default
end

local function HeldUtility()
    for _, utility in ipairs(UTILITY_MOUNTS) do
        if CharacterMount_IsModifierHeld(UtilityModifier(utility)) then return utility end
    end
end

--- Summons a random collected mount from the held key's set.
--- @return boolean False when no utility key is held.
local function SummonHeldUtilityMount()
    local utility = HeldUtility()
    if not utility then return false end
    local usable = {}
    for _, mountID in ipairs(CharacterMount.MountData[utility.ids]()) do
        local _, _, _, _, isUsable, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(mountID)
        if isCollected and isUsable then usable[#usable + 1] = mountID end
    end
    if #usable == 0 then
        Warn(S.warnings[utility.missing])
    else
        C_MountJournal.SummonByID(usable[math.random(#usable)])
    end
    return true
end

--- A spell form's macro skips its /cast while a utility key is held, then
--- runs this so the key still summons the utility mount.
function CharacterMount.MountHeldUtility()
    if HeldUtility() then CharacterMount.MountRandom() end
end

--- @param forcedCategory string|nil  When set (e.g. GROUND), summon that
--- category regardless of where the player is standing. nil = eligible category.
function CharacterMount.MountRandom(forcedCategory)
    devLog("MountRandom called." .. (forcedCategory and (" forced=" .. forcedCategory) or ""))

    -- State diagnostics
    devLog("[STATE] IsMounted=" .. tostring(IsMounted())
        .. " IsFlying=" .. tostring(IsFlying())
        .. " InCombat=" .. tostring(InCombatLockdown())
        .. " IsIndoors=" .. tostring(IsIndoors())
        .. " IsDead=" .. tostring(UnitIsDeadOrGhost("player"))
        .. " InVehicle=" .. tostring(UnitInVehicle("player")))

    local _, playerClass = UnitClass("player")
    local formIndex = GetShapeshiftFormID()
    devLog("[STATE] Class=" .. tostring(playerClass)
        .. " ShapeshiftFormID=" .. tostring(formIndex))

    if IsMounted() then
        if IsFlying() and not CharacterMountDB.allowFlyingDismount then
            Warn(S.warnings.cannotDismountFlying)
        else
            devLog("Dismounting.")
            Dismount()
        end
        return
    end

    -- Druid Travel Form doesn't count as "mounted" but should toggle off
    -- when the player clicks the mount button again.
    if formIndex and formIndex > 0 then
        if playerClass == "DRUID" then
            -- The game blocks addons from cancelling a form in combat.
            if InCombatLockdown() then
                Warn(S.warnings.inCombat)
                return
            end
            devLog("Cancelling shapeshift form (formID=" .. formIndex .. ").")
            CancelShapeshiftForm()
            return
        end
    end

    if InCombatLockdown() and not IsCombatMountZone() then
        Warn(S.warnings.inCombat)
        return
    end

    if UnitIsDeadOrGhost("player") then
        Warn(S.warnings.dead)
        return
    end

    if UnitInVehicle("player") or UnitOnTaxi("player") then
        Warn(S.warnings.inVehicle)
        return
    end

    if IsIndoors() then
        Warn(S.warnings.indoors)
        return
    end

    if SummonHeldUtilityMount() then return end

    local category = forcedCategory or CharacterMount_GetEligibleMountCategory()
    devLog("Category: " .. category .. (forcedCategory and " (forced)" or " (eligible)"))

    local mountList = CharacterMount.GetEffectiveMountList()
    devLog("Effective list: " .. #mountList .. " mounts.")

    -- Dump the full effective list for diagnostics
    for i, entry in ipairs(mountList) do
        devLog("  [" .. i .. "] id=" .. tostring(entry.id)
            .. " name=" .. tostring(entry.name)
            .. " spellID=" .. tostring(entry.spellID)
            .. " source=" .. tostring(entry.source))
    end

    -- Dump saved variables state
    devLog("[DB] onboardingComplete=" .. tostring(db.onboardingComplete))
    local addCount, exclCount = 0, 0
    for k, v in pairs(db.additions) do
        addCount = addCount + 1
        devLog("  [DB.additions] key=" .. tostring(k)
            .. " (type=" .. type(k) .. ") value=" .. tostring(v))
    end
    for k, v in pairs(db.exclusions) do
        exclCount = exclCount + 1
        devLog("  [DB.exclusions] key=" .. tostring(k)
            .. " (type=" .. type(k) .. ") value=" .. tostring(v))
    end
    devLog("[DB] additions=" .. addCount .. " exclusions=" .. exclCount)

    -- MountRandom only handles journal mounts.  Spell forms (Travel Form etc.)
    -- are cast via /cast in the macro text — see PreRoll().
    -- Filter to journal mounts only.
    local usable = {}
    for _, entry in ipairs(mountList) do
        if not CharacterMount.IsMountEnabledForCurrentSpec(entry.id) then
            devLog("[SPEC SKIP] " .. tostring(entry.name)
                .. " (disabled for current spec)")
        elseif not CharacterMount.IsMountAvailableNow(entry.id) then
            devLog("[HOLIDAY SKIP] " .. tostring(entry.name)
                .. " (" .. tostring(CharacterMount.GetMountHoliday(entry.id)) .. " not running)")
        elseif not entry.spellID then
            local _, _, _, _, isUsable = C_MountJournal.GetMountInfoByID(entry.id)
            devLog("[MOUNT CHECK] id=" .. tostring(entry.id)
                .. " name=" .. tostring(entry.name)
                .. " isUsable=" .. tostring(isUsable))
            if isUsable then
                usable[#usable + 1] = entry
            end
        else
            devLog("[SKIP SPELL] " .. tostring(entry.name)
                .. " (handled by macro /cast)")
        end
    end
    devLog("Usable journal mounts: " .. #usable)

    -- Filter usable mounts by the eligible category
    if #usable > 0 and category ~= CharacterMount_MOUNT_TYPE.NONE then
        local preferred = {}
        for _, entry in ipairs(usable) do
            local _, _, _, _, mountTypeID, _, _, _, _, isSteadyFlight =
                C_MountJournal.GetMountInfoExtraByID(entry.id)
            local isMatch = MountCountsAsCategory(entry.id, category, mountTypeID, isSteadyFlight)
            devLog("[CAT MATCH] mountID=" .. tostring(entry.id)
                .. " typeID=" .. tostring(mountTypeID)
                .. " steadyFlight=" .. tostring(isSteadyFlight)
                .. " match=" .. tostring(isMatch))
            if isMatch then
                preferred[#preferred + 1] = entry
            end
        end
        devLog("Matching '" .. category .. "': " .. #preferred)

        local pool = #preferred > 0 and preferred or usable
        local pick = StickyPick(pool, category)
        if pick then
            devLog("Staying on: " .. pick.name)
        else
            pick = RollFrom(pool)
            devLog("Picked from pool of " .. #pool .. ": " .. pick.name)
        end
        RecordSummon(pick, category)
        C_MountJournal.SummonByID(pick.id)
        return
    end

    if #usable > 0 then
        local pick = StickyPick(usable, category) or RollFrom(usable)
        devLog("Picked (no category filter): " .. pick.name)
        RecordSummon(pick, category)
        C_MountJournal.SummonByID(pick.id)
        return
    end

    -- Effective list is empty or nothing usable — fall back to full collection.
    devLog("No list mounts usable, falling back to full collection.")
    local allIDs = C_MountJournal.GetMountIDs()
    if allIDs then
        local collected = {}
        local collectedPreferred = {}
        for _, mountID in ipairs(allIDs) do
            local name, _, _, _, isUsable, _, _, _, _, _, isCollected =
                C_MountJournal.GetMountInfoByID(mountID)
            if isCollected and isUsable and name then
                collected[#collected + 1] = mountID
                if category ~= CharacterMount_MOUNT_TYPE.NONE then
                    local _, _, _, _, mountTypeID, _, _, _, _, isSteadyFlight =
                        C_MountJournal.GetMountInfoExtraByID(mountID)
                    if CharacterMount_IsMountTypeMatch(category, mountTypeID, isSteadyFlight) then
                        collectedPreferred[#collectedPreferred + 1] = mountID
                    end
                end
            end
        end
        local pool = #collectedPreferred > 0 and collectedPreferred or collected
        if #pool > 0 then
            local pick = pool[math.random(#pool)]
            local name = C_MountJournal.GetMountInfoByID(pick)
            devLog("Summoning: " .. tostring(name))
            C_MountJournal.SummonByID(pick)
            return
        end
    end

    Warn("No usable mount found.")
end

-- ---------------------------------------------------------------------------
-- Macro management
-- ---------------------------------------------------------------------------
-- Protected spells (Druid Travel Form) cannot be cast from Lua — they must
-- be invoked via /cast in macro text.  To support random selection that
-- includes both journal mounts and spell forms we use a "pre-roll" pattern:
--
--   1.  Each macro click ends with "/cmount roll" which randomly picks the
--       NEXT mount/form and rewrites the macro text accordingly.
--   2.  On the first click (before any roll has happened) the macro just
--       runs "/cmount mount" as a fallback, then "/cmount roll".
--   3.  When a spell form wins the roll the macro is rewritten to:
--           /dismount [mounted]
--           /cast Travel Form
--           /cmount roll
--       When a journal mount wins:
--           /cmount mount
--           /cmount roll
--
-- This means each click executes the action chosen by the PREVIOUS roll,
-- then immediately pre-rolls for the next click.
-- ---------------------------------------------------------------------------

local MACRO_NAME = "CharMount"
local MACRO_ICON = "136103"
local GROUND_MACRO_NAME = "CharMountGround"
local GROUND_MACRO_ICON = "ability_mount_whitetiger"

-- Every CharMount macro that can exist. All end their body with /cmount roll,
-- which pre-rolls every one of them; only the summon verb and the category the
-- roll is forced to differ. category nil means "use the eligible category for
-- where the player is standing" (the normal macro); GROUND forces ground mounts
-- regardless of whether flying is allowed.
local MACRO_SPECS = {
    { name = MACRO_NAME,        icon = MACRO_ICON,        mountCmd = "mount",       category = nil,
      button = "CharacterMountButton" },
    { name = GROUND_MACRO_NAME, icon = GROUND_MACRO_ICON, mountCmd = "groundmount", category = CharacterMount_MOUNT_TYPE.GROUND,
      button = "CharacterMountGroundButton" },
}

--- Build macro body for a given pre-rolled result.
--- @param spellName string|nil  If non-nil, the macro casts this spell form.
--- @param mountCmd string|nil   Summon verb for journal mounts (default "mount").
function CharacterMount.BuildMacroBody(spellName, mountCmd)
    if spellName then
        -- Spell form: /cast handles the protected action, /cmount roll
        -- pre-rolls for the next click.
        local dismountCond = CharacterMountDB.allowFlyingDismount
            and "[mounted]" or "[mounted, noflying]"
        local heldKeys = {}
        for _, utility in ipairs(UTILITY_MOUNTS) do
            local key = UtilityModifier(utility)
            if key ~= "NONE" then heldKeys[#heldKeys + 1] = "nomod:" .. key:lower() end
        end
        if #heldKeys == 0 then
            return "/dismount " .. dismountCond .. "\n/cast " .. spellName .. "\n/cmount roll"
        end
        return "/dismount " .. dismountCond
            .. "\n/cast [" .. table.concat(heldKeys, ",") .. "] " .. spellName
            .. "\n/cmount utility\n/cmount roll"
    end
    -- Journal mount: /cmount mount summons via SummonByID. In combat that is
    -- blocked except in encounters where Blizzard allows mounting; MountRandom
    -- checks the zone and summons there too.
    return "/cmount " .. (mountCmd or "mount") .. "\n/cmount roll"
end

-- The key bindings in Bindings.xml click these, so a binding works without a macro slot.
local bindingButtons = {}
for _, spec in ipairs(MACRO_SPECS) do
    local button = CreateFrame("Button", spec.button, UIParent, "SecureActionButtonTemplate")
    -- A binding click arrives as a down press with ActionButtonUseKeyDown on, an up press with it off.
    button:RegisterForClicks(C_CVar.GetCVarBool("ActionButtonUseKeyDown") and "AnyDown" or "AnyUp")
    button:SetAttribute("type", "macro")
    button:SetAttribute("macrotext", CharacterMount.BuildMacroBody(nil, spec.mountCmd))
    bindingButtons[spec.name] = button
end

--- Build the usable/preferred pools for a given category (shared by PreRoll).
--- @param category string  Eligible category to prefer, or forced category.
local function BuildRollPool(category)
    local mountList = CharacterMount.GetEffectiveMountList()
    local usable, preferred = {}, {}
    for _, entry in ipairs(mountList) do
        local ok
        if not CharacterMount.IsMountEnabledForCurrentSpec(entry.id) then
            ok = false
        elseif not CharacterMount.IsMountAvailableNow(entry.id) then
            ok = false
        elseif entry.spellID then
            ok = C_SpellBook.IsSpellInSpellBook(entry.spellID)
        else
            local _, _, _, _, isUsable = C_MountJournal.GetMountInfoByID(entry.id)
            ok = isUsable
        end
        if ok then
            usable[#usable + 1] = entry
            if entry.spellID then
                local formCat = CharacterMount.FORM_SPELLS_BY_ID[entry.spellID]
                if formCat == "all" or formCat == category then
                    preferred[#preferred + 1] = entry
                end
            elseif category ~= CharacterMount_MOUNT_TYPE.NONE then
                local _, _, _, _, mountTypeID, _, _, _, _, isSteadyFlight =
                    C_MountJournal.GetMountInfoExtraByID(entry.id)
                if MountCountsAsCategory(entry.id, category, mountTypeID, isSteadyFlight) then
                    preferred[#preferred + 1] = entry
                end
            end
        end
    end
    return #preferred > 0 and preferred or usable
end

--- True for a macro line the addon wrote and is free to rewrite on a roll.
--- Everything else in the body is the player's own and must survive.
local function IsOurMacroLine(line)
    local cmd, rest = line:match("^%s*(/%S+)%s*(.-)%s*$")
    if not cmd then return false end
    cmd = cmd:lower()
    if cmd == "/cmount" or cmd == "/charactermount" then return true end
    if cmd == "/dismount" then return rest:find("^%[mounted") ~= nil end
    if cmd == "/cast" then
        rest = rest:gsub("^%[.-%]%s*", "")
        for _, form in pairs(CharacterMount.FORM_SPELLS) do
            local info = C_Spell.GetSpellInfo(form.spellID)
            if info and info.name == rest then return true end
        end
    end
    return false
end

--- Splice a freshly rolled body into an existing macro. Our lines are replaced
--- where the first of them sat, so a player's own line above the mount stays
--- above it, and lines they added anywhere else keep their order.
function CharacterMount.MergeMacroBody(existing, body)
    if not existing or existing == "" then return body end

    local kept, insertAt = {}, nil
    for line in ((existing:gsub("\n+$", "")) .. "\n"):gmatch("(.-)\n") do
        if IsOurMacroLine(line) then
            insertAt = insertAt or (#kept + 1)
        else
            kept[#kept + 1] = line
        end
    end

    local at = insertAt or (#kept + 1)
    for line in (body .. "\n"):gmatch("(.-)\n") do
        table.insert(kept, at, line)
        at = at + 1
    end
    return table.concat(kept, "\n")
end

--- Rewrite only our lines in an existing macro, keeping the player's own icon,
--- name, and any lines they added to the body.
local function WriteMacroBody(idx, body)
    EditMacro(idx, nil, nil, CharacterMount.MergeMacroBody(GetMacroBody(idx) or "", body))
end

--- Pre-roll every CharMount macro and key binding: pick each one's next
--- mount/form and rewrite it so the next press executes it. The normal one rolls
--- against the eligible category; the ground one forces GROUND.
function CharacterMount.PreRoll()
    if InCombatLockdown() then return end
    -- A summon in the air is not in the memory yet, so rolling now would decide
    -- the next click from the mount before it. Landing rolls again.
    if CharacterMount.Recency.SummonInFlight(rollState, GetTime()) then return end

    local eligible = CharacterMount_GetEligibleMountCategory()

    for _, spec in ipairs(MACRO_SPECS) do
        local category = spec.category or eligible
        local pool = BuildRollPool(category)
        -- With nothing to pick, the macro goes back to the plain summon rather
        -- than keep casting a form that has since left the list.
        local body = CharacterMount.BuildMacroBody(nil, spec.mountCmd)
        if #pool == 0 then
            devLog("[ROLL] " .. spec.name .. ": no usable mounts for next click.")
        else
            -- Sticky only. The journal mount PreRoll lands on is thrown
            -- away, MountRandom rolls it live, so filtering here would
            -- only skew the choice between a mount and a spell form.
            local pick = StickyPick(pool, category) or WeightedPick(pool)
            if pick.spellID then
                devLog("[ROLL] " .. spec.name .. " next click → spell: " .. pick.name)
                body = CharacterMount.BuildMacroBody(pick.name, spec.mountCmd)
            else
                devLog("[ROLL] " .. spec.name .. " next click → mount: " .. pick.name)
            end
        end
        local idx = GetMacroIndexByName(spec.name)
        if idx and idx > 0 then WriteMacroBody(idx, body) end
        bindingButtons[spec.name]:SetAttribute("macrotext", body)
    end
end

local function CreateMacroFromSpec(spec)
    if InCombatLockdown() then
        print(PREFIX .. " " .. S.macro.combatBlocked)
        return
    end

    -- Start with journal-mount body; first click will mount + pre-roll.
    local body = CharacterMount.BuildMacroBody(nil, spec.mountCmd)
    local idx = GetMacroIndexByName(spec.name)
    if idx and idx > 0 then
        WriteMacroBody(idx, body)
        print(PREFIX .. " " .. S.macro.updated:format(spec.name))
        PickupMacro(spec.name)
        return
    end

    local macroID = CreateMacro(spec.name, spec.icon, body, nil)
    if macroID then
        print(PREFIX .. " " .. S.macro.created:format(spec.name))
        PickupMacro(spec.name)
    else
        print(PREFIX .. " " .. S.macro.limitReached)
    end
end

function CharacterMount.CreateMacro()
    CreateMacroFromSpec(MACRO_SPECS[1])
end

function CharacterMount.CreateGroundMacro()
    CreateMacroFromSpec(MACRO_SPECS[2])
end

function CharacterMount.UpdateMacro()
    -- Re-roll every existing macro so they reflect the current mount list.
    CharacterMount.PreRoll()
end

-- ---------------------------------------------------------------------------
-- Mount Journal right-click context menu hook (TWW Menu system)
-- ---------------------------------------------------------------------------

function CharacterMount.HookMountJournalMenu()
    if not Menu or not Menu.ModifyMenu then
        print(PREFIX .. " " .. S.macro.menuAPIMissing)
        return
    end

    Menu.ModifyMenu("MENU_MOUNT_JOURNAL", function(owner, rootDescription)
        -- In TWW the owner is the mount entry button; mountID is stored on it.
        ---@diagnostic disable-next-line: undefined-field
        local mountID = owner and (owner.mountID or (owner.data and owner.data.mountID))
        if not mountID then return end

        local name = C_MountJournal.GetMountInfoByID(mountID)
        if not name then return end

        rootDescription:CreateDivider()

        if db.additions[mountID] then
            rootDescription:CreateButton(S.menu.removeFromList, function()
                CharacterMount.RemoveMount(mountID)
            end)
        elseif db.exclusions[mountID] then
            rootDescription:CreateButton(S.menu.reenableInList, function()
                CharacterMount.UnexcludeMount(mountID)
            end)
        else
            local isAuto = false
            for _, entry in ipairs(CharacterMount.GetEffectiveMountList()) do
                if entry.id == mountID and (entry.source == "racial" or entry.source == "class") then
                    isAuto = true
                    break
                end
            end
            if isAuto then
                rootDescription:CreateButton(S.menu.excludeFromList, function()
                    CharacterMount.RemoveMount(mountID)
                end)
            else
                rootDescription:CreateButton(S.menu.addToList, function()
                    CharacterMount.AddMount(mountID)
                end)
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Mount search helper
-- ---------------------------------------------------------------------------

local function FindMountsByName(partialName)
    local lower = partialName:lower()
    local allIDs = C_MountJournal.GetMountIDs()
    if not allIDs then return {} end
    local matches = {}
    for _, mountID in ipairs(allIDs) do
        local name, _, _, _, _, _, _, _, _, _, isCollected =
            C_MountJournal.GetMountInfoByID(mountID)
        if isCollected and name and name:lower():find(lower, 1, true) then
            matches[#matches + 1] = { id = mountID, name = name }
        end
    end
    return matches
end

-- ---------------------------------------------------------------------------
-- Minimap button
-- ---------------------------------------------------------------------------

local MINIMAP_ICON = "Interface\\AddOns\\Luckys_Character_Mount\\media\\icon"

function CharacterMount.InitMinimapButton()
    if not LuckyMinimap then return end

    CharacterMount.minimapButton = LuckyMinimap:Create({
        name    = "CharacterMountMinimapButton",
        tocname = "Luckys_Character_Mount",
        icon    = MINIMAP_ICON,
        dbKey   = "minimap",
        db      = CharacterMountDB,
        defaultAngle = 200,
        onClick = function(_, mouseBtn)
            if mouseBtn == "MiddleButton" then
                CharacterMountDB.debugMode = not CharacterMountDB.debugMode
                local state = CharacterMountDB.debugMode and S.minimap.devModeOn or S.minimap.devModeOff
                print(PREFIX .. " " .. S.minimap.devMode:format(state))
            elseif mouseBtn == "RightButton" then
                CharacterMount.OpenSettings()
            else
                CharacterMount.CreateUI()
                if CharacterMount.frame then
                    if CharacterMount.frame:IsShown() then
                        CharacterMount.frame:Hide()
                    else
                        CharacterMount.frame:Show()
                        CharacterMount.RefreshUI()
                    end
                end
            end
        end,
        tooltip = function(tt)
            tt:AddLine(S.minimap.tooltipTitle)
            tt:AddLine(" ")
            tt:AddLine(S.minimap.leftClick, 0.9, 0.8, 0.5)
            tt:AddLine(S.minimap.rightClick, 0.9, 0.8, 0.5)
            tt:AddLine(S.minimap.middleClick, 0.9, 0.8, 0.5)
            tt:AddLine(S.minimap.drag, 0.54, 0.49, 0.41)
        end,
    })
end

-- ---------------------------------------------------------------------------
-- Sample mount for /cmount testpopup
-- ---------------------------------------------------------------------------
-- Resolve a mount ID to preview when testing the new-mount popup. The player's
-- first collected mount is the most reliable "commonly-owned" sample; the
-- constant is only a fallback for the rare case of an empty collection.
local FALLBACK_SAMPLE_MOUNT_ID = 460  -- Grand Expedition Yak (widely owned)

function CharacterMount.GetSampleMountID()
    local allIDs = C_MountJournal.GetMountIDs()
    if allIDs then
        for _, id in ipairs(allIDs) do
            local name, _, _, _, _, _, _, _, _, _, isCollected =
                C_MountJournal.GetMountInfoByID(id)
            if isCollected and name then return id end
        end
    end
    -- No collected mounts — fall back to a known journal entry. Its display
    -- still renders even if the mount isn't in the player's collection.
    if C_MountJournal.GetMountInfoByID(FALLBACK_SAMPLE_MOUNT_ID) then
        return FALLBACK_SAMPLE_MOUNT_ID
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------

SLASH_CHARACTERMOUNT1 = "/cmount"
SLASH_CHARACTERMOUNT2 = "/charactermount"
SlashCmdList["CHARACTERMOUNT"] = function(msg)
    msg = (msg or ""):match("^%s*(.-)%s*$")
    local lower = msg:lower()

    if lower == "" then
        CharacterMount.CreateUI()
        if CharacterMount.frame then
            if CharacterMount.frame:IsShown() then
                CharacterMount.frame:Hide()
            else
                CharacterMount.frame:Show()
                CharacterMount.RefreshUI()
            end
        end
    elseif lower == "macro" then
        CharacterMount.CreateMacro()
    elseif lower == "groundmacro" then
        CharacterMount.CreateGroundMacro()
    elseif lower == "mount" then
        CharacterMount.MountRandom()
    elseif lower == "groundmount" then
        CharacterMount.MountRandom(CharacterMount_MOUNT_TYPE.GROUND)
    elseif lower == "utility" then
        CharacterMount.MountHeldUtility()
    elseif lower == "roll" then
        CharacterMount.PreRoll()
    elseif lower == "reset" then
        CharacterMount.ClearLists()
        print(PREFIX .. " " .. S.slash.exclusionsCleared)
    elseif lower == "reset all" then
        CharacterMount.ClearLists(true)
        print(PREFIX .. " " .. S.slash.allCleared)
    elseif lower == "reset onboarding" then
        CharacterMount.ResetOnboarding()
    elseif lower:sub(1, 4) == "add " then
        local arg = msg:sub(5):match("^%s*(.-)%s*$")
        local mountID = tonumber(arg)
        if mountID then
            CharacterMount.AddMount(mountID)
        else
            local matches = FindMountsByName(arg)
            if #matches == 0 then
                print(PREFIX .. " " .. S.slash.noMatch:format(arg))
            elseif #matches == 1 then
                CharacterMount.AddMount(matches[1].id)
            else
                print(PREFIX .. " " .. S.slash.multipleAdd)
                for _, m in ipairs(matches) do
                    print(S.slash.matchLine:format(m.id, m.name))
                end
            end
        end
    elseif lower:sub(1, 7) == "remove " then
        local arg = msg:sub(8):match("^%s*(.-)%s*$")
        local mountID = tonumber(arg)
        if mountID then
            CharacterMount.RemoveMount(mountID)
        else
            local matches = FindMountsByName(arg)
            if #matches == 0 then
                print(PREFIX .. " " .. S.slash.noMatch:format(arg))
            elseif #matches == 1 then
                CharacterMount.RemoveMount(matches[1].id)
            else
                print(PREFIX .. " " .. S.slash.multipleRemove)
                for _, m in ipairs(matches) do
                    print(S.slash.matchLine:format(m.id, m.name))
                end
            end
        end
    elseif lower == "settings" or lower == "config" or lower == "options" then
        CharacterMount.OpenSettings()
    elseif lower == "testpopup" or lower:sub(1, 10) == "testpopup " then
        -- Trigger the real new-mount popup on demand for testing the dialog
        -- and its 3D preview. An optional ID overrides the sample mount.
        local arg = msg:sub(11):match("^%s*(.-)%s*$")
        local mountID = tonumber(arg) or CharacterMount.GetSampleMountID()
        if mountID and CharacterMount.ShowNewMountDialog then
            print(PREFIX .. " " .. S.slash.testPopup:format(mountID))
            CharacterMount.ShowNewMountDialog(mountID)
        else
            print(PREFIX .. " " .. S.slash.noSampleMount)
        end
    elseif lower:sub(1, 11) == "testunlock " then
        -- Several IDs fire back to back, like learning mounts in quick succession.
        local mountIDs = {}
        for id in msg:sub(12):gmatch("%d+") do mountIDs[#mountIDs + 1] = tonumber(id) end
        if #mountIDs == 0 then
            print(PREFIX .. " " .. S.slash.needMountID)
        end
        for _, mountID in ipairs(mountIDs) do
            CharacterMount.ShowNewMountDialog(mountID)
        end
    elseif lower == "sources" or lower:sub(1, 8) == "sources " then
        -- Dev probe: does the journal expose a usable "In-Game Shop" source flag?
        local filter = tonumber(msg:sub(9))
        local counts, order, matched = {}, {}, {}
        for _, mountID in ipairs(C_MountJournal.GetMountIDs()) do
            local name, _, _, _, _, sourceType, _, _, _, _, isCollected =
                C_MountJournal.GetMountInfoByID(mountID)
            if isCollected and sourceType then
                if not counts[sourceType] then
                    counts[sourceType] = 0
                    order[#order + 1] = sourceType
                end
                counts[sourceType] = counts[sourceType] + 1
                if sourceType == filter then
                    local _, _, sourceText = C_MountJournal.GetMountInfoExtraByID(mountID)
                    sourceText = (sourceText or ""):gsub("\n", " | ")
                    matched[#matched + 1] = string.format("  [%d] %s — %s", mountID, tostring(name), sourceText)
                end
            end
        end
        table.sort(order)
        print(PREFIX .. " Collected mounts by sourceType:")
        for _, sourceType in ipairs(order) do
            print(string.format("  %2d  %-24s %d",
                sourceType,
                tostring(_G["BATTLE_PET_SOURCE_" .. sourceType]),
                counts[sourceType]))
        end
        if filter then
            print(PREFIX .. " sourceType " .. filter .. " (" .. #matched .. "):")
            for _, line in ipairs(matched) do print(line) end
        else
            print("  /cmount sources <n> — list the mounts in one source bucket")
        end
    elseif lower == "holidays" then
        -- Dev probe: which holidays does the calendar report running today, and
        -- how does each curated HOLIDAY_MOUNTS entry resolve? Use during an event
        -- to confirm a mount's title string matches its calendar title exactly.
        CharacterMount.RefreshHolidays()
        local active = CharacterMount.GetActiveHolidays()
        print(PREFIX .. " Active holidays today:")
        local anyActive = false
        for title in pairs(active) do
            print("  - " .. title)
            anyActive = true
        end
        if not anyActive then print("  (none)") end
        print(PREFIX .. " Recognised holiday mounts:")
        for mountID, title in pairs(CharacterMount.MountData.GetHolidayMounts()) do
            local name = C_MountJournal.GetMountInfoByID(mountID)
            print(string.format("  [%d] %s -> %s (%s)",
                mountID, tostring(name), title,
                CharacterMount.IsHolidayActive(title) and "running" or "not running"))
        end
    elseif lower == "calendar" or lower:sub(1, 9) == "calendar " then
        -- Dev probe: every event in a month with its calendarType and exact
        -- title. Micro-holidays and bonus events only show up in the month they
        -- run, so pass an offset to look ahead for one that is out of season.
        CharacterMount.DumpMonthEvents(tonumber(msg:sub(10)) or 0)
    elseif lower == "calendarscan" then
        -- Dev probe: the distinct titles of every event in the coming year, which
        -- is the raw material for MountData.HOLIDAYS.
        CharacterMount.ScanYearEvents()
    elseif lower == "mockholiday" or lower:sub(1, 12) == "mockholiday " then
        -- Dev: fake a holiday as running so gating can be tested out of season.
        -- Effective only while debug mode is on (see IsHolidayActive).
        local holidays = CharacterMount.MountData.GetHolidayList()
        local n = tonumber(msg:sub(13):match("^%s*(.-)%s*$"))
        if n and holidays[n] then
            local title = holidays[n]
            local on = CharacterMount.ToggleMockHoliday(title)
            print(string.format("%s Mock holiday %s: %s", PREFIX, title, on and "ON" or "OFF"))
            if on and not CharacterMountDB.debugMode then
                print("  Enable Debug mode in settings for the mock to take effect.")
            end
            CharacterMount.PreRoll()
        else
            print(PREFIX .. " Mock holidays (debug mode "
                .. (CharacterMountDB.debugMode and "on" or "off") .. "):")
            for i, title in ipairs(holidays) do
                local mark = CharacterMount.IsHolidayMocked(title) and "  <mock on>" or ""
                print(string.format("  [%d] %s%s", i, title, mark))
            end
            print("  /cmount mockholiday <n> — toggle the mock for that holiday")
        end
    elseif lower == "debug" then
        print(PREFIX .. " --- Debug for " .. tostring(charKey) .. " ---")
        if not db then
            print("  ERROR: db is nil — saved variables not loaded")
        else
            print("  onboardingComplete: " .. tostring(db.onboardingComplete))
            local addCount = 0
            for _ in pairs(db.additions or {})  do addCount = addCount + 1 end
            local exclCount = 0
            for _ in pairs(db.exclusions or {}) do exclCount = exclCount + 1 end
            print("  additions: " .. addCount)
            if addCount > 0 and addCount <= 20 then
                for id in pairs(db.additions) do
                    local name = C_MountJournal.GetMountInfoByID(id)
                    print("    [" .. id .. "] " .. tostring(name))
                end
            end
            print("  exclusions: " .. exclCount)
            if exclCount > 0 and exclCount <= 20 then
                for id in pairs(db.exclusions) do
                    local name = C_MountJournal.GetMountInfoByID(id)
                    print("    [" .. id .. "] " .. tostring(name))
                end
            end
            local effective = CharacterMount.GetEffectiveMountList()
            print("  effective list: " .. #effective .. " mounts")
        end
    else
        print(PREFIX .. " " .. S.slash.usageTitle)
        for _, line in ipairs(S.slash.usage) do print(line) end
    end
end

-- ---------------------------------------------------------------------------
-- Event handling
-- ---------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("NEW_MOUNT_ADDED")
eventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
eventFrame:RegisterEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
local addonLoaded_self        = false
local addonLoaded_collections = false
local playerLoggedIn          = false

--- Show onboarding once both the addon's SavedVariables and the player
--- data are available (requires both ADDON_LOADED and PLAYER_LOGIN).
local function TryShowOnboarding()
    if not addonLoaded_self or not playerLoggedIn then return end
    if db and not db.onboardingComplete then
        -- Defer slightly so the game UI is fully initialised before
        -- we create and show the onboarding dialog.
        C_Timer.After(0.5, function()
            if db and not db.onboardingComplete then
                devLog("Showing onboarding (deferred).")
                CharacterMount.ShowOnboarding()
            end
        end)
    end
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        local loaded = ...
        if loaded == ADDON_NAME then
            InitDB()
            addonLoaded_self = true
            TryShowOnboarding()
        end
        if loaded == "Blizzard_Collections" then
            CharacterMount.HookMountJournalButton()
            addonLoaded_collections = true
        end
        if addonLoaded_self and addonLoaded_collections then
            eventFrame:UnregisterEvent("ADDON_LOADED")
        end
    elseif event == "PLAYER_LOGIN" then
        -- PLAYER_LOGIN can fire before ADDON_LOADED in some load orders.
        -- Ensure our saved variables are initialised before proceeding.
        if not addonLoaded_self then
            InitDB()
            addonLoaded_self = true
        end
        playerLoggedIn = true
        CharacterMount.CreateUI()
        CharacterMount.InitSettings()
        CharacterMount.InitMinimapButton()
        CharacterMount.HookMountJournalMenu()
        if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
        if C_AddOns.IsAddOnLoaded("Blizzard_Collections") then
            CharacterMount.HookMountJournalButton()
            addonLoaded_collections = true
        end
        if addonLoaded_self and addonLoaded_collections then
            eventFrame:UnregisterEvent("ADDON_LOADED")
        end
        TryShowOnboarding()
    elseif event == "NEW_MOUNT_ADDED" then
        local mountID = ...
        if CharacterMountDB.autoPromptNewMount == false then return end

        local name = C_MountJournal.GetMountInfoByID(mountID)
        if name and CharacterMount.ShowNewMountDialog then
            CharacterMount.ShowNewMountDialog(mountID)
        end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        local unit = ...
        if unit and unit ~= "player" then return end
        -- Re-roll the macro and refresh the list so per-spec choices take effect.
        CharacterMount.UpdateMacro()
        if CharacterMount.RefreshUI then CharacterMount.RefreshUI() end
    elseif event == "PLAYER_MOUNT_DISPLAY_CHANGED" then
        -- Fires for every way on and off a mount: the macro, jumping off, a
        -- taxi, zoning. Being on one is what makes a summon count, so this is
        -- also where a cast that landed reaches the roll memory.
        if not IsMounted() then
            CharacterMount.Recency.RecordDismount(rollState, GetTime())
        elseif CharacterMount.Recency.CommitSummon(rollState, GetTime()) then
            devLog("[ROLL MEMORY] Summon landed, remembering it.")
            CharacterMount.PreRoll()
        end
    end
end)

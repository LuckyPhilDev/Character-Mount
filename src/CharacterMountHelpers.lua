-- Character Mount Helper Functions
-- Provides utility functions for mount management

-- Mount type constants
local MOUNT_TYPE = {
    GROUND = 'ground',
    FLYING = 'flying',
    WATER = 'water',
    RIDEALONG = 'ridealong',
    NONE = 'none'
}

-- Mount type IDs from Blizzard API
local MOUNT_TYPE_IDS = {
    GROUND = {230, 241, 269, 284, 408, 412},
    FLYING = {247, 248, 398, 407, 424, 402},
    WATER = {231, 254, 232},  -- Turtle, underwater, Vashj'ir seahorse
    WATER_HYBRID = 407  -- Works in water & flying
}

local function IsUnderwater()
    local timer, _, _, scale, paused = GetMirrorTimerInfo(2)
    if timer == 'BREATH' and paused == 0 and scale < 0 then
        return true
    end
    return false
end

local function IsInVashjir()
    local zone = GetZoneText()
    return zone == 'Shimmering Expanse'
        or zone == 'Abyssal Depths'
        or zone == "Kelp'thar Forest"
end

local MODIFIER_HELD = {
    ALT   = IsAltKeyDown,
    CTRL  = IsControlKeyDown,
    SHIFT = IsShiftKeyDown,
}

--- True when the key a modifier setting names ("ALT", "CTRL", "SHIFT", "NONE") is held.
function CharacterMount_IsModifierHeld(key)
    local isHeld = MODIFIER_HELD[key]
    return isHeld ~= nil and isHeld()
end

local function ShouldUseGroundMount()
    return CharacterMount_IsModifierHeld(CharacterMountDB.groundModifier or "ALT")
end

---
-- Determines which mount category is currently eligible for the player
-- @return string The mount type: 'flying', 'ground', 'water', 'ridealong', or 'none'
---
function CharacterMount_GetEligibleMountCategory()
    -- Check if indoors
    if IsIndoors() then
        return MOUNT_TYPE.NONE
    end

    -- Check if modifier key is forcing ground mount
    if ShouldUseGroundMount() then
        return MOUNT_TYPE.GROUND
    end

    -- Check if underwater or in Vashj'ir while submerged
    if IsUnderwater() or (IsInVashjir() and IsSubmerged()) then
        return MOUNT_TYPE.WATER
    end

    local playerLevel = UnitLevel("player")

    -- Level 10-19: Can use flying mounts but may not have pathfinder
    if playerLevel >= 10 and playerLevel < 20 then
        return MOUNT_TYPE.FLYING
    end

    -- Check if area allows flying
    if IsFlyableArea() == false and IsAdvancedFlyableArea() == false then
        return MOUNT_TYPE.GROUND
    end

    -- Level 10+: Use flying if available
    if IsFlyableArea() and playerLevel >= 10 then
        return MOUNT_TYPE.FLYING
    end

    -- Check if swimming or submerged
    if IsSubmerged() or IsSwimming() then
        return MOUNT_TYPE.WATER
    end

    -- Default to ground mount
    return MOUNT_TYPE.GROUND
end

---
-- Checks if it's a valid time to mount
-- @return boolean True if can mount, false otherwise
-- @return string Reason message if cannot mount
---
function CharacterMount_CanMount()
    if UnitIsFeignDeath("player") then
        return false, 'You are feigning death.'
    end

    if UnitIsDeadOrGhost("player") then
        return false, 'You are dead.'
    end

    local spellName = UnitCastingInfo("player")
    if spellName ~= nil then
        return false, 'You are casting ' .. spellName .. '.'
    end

    local channelName = UnitChannelInfo("player")
    if channelName ~= nil then
        return false, 'You are channeling ' .. channelName .. '.'
    end

    if IsFlying() == true then
        return false, 'You are flying.'
    end

    if UnitInVehicle("player") == true then
        return false, 'You are in a vehicle.'
    end

    if UnitOnTaxi("player") == true then
        return false, 'You are in a taxi.'
    end

    if InCombatLockdown() then
        return false, 'You are in combat.'
    end

    return true, nil
end

---
-- Checks if a mount type ID matches the required mount category
-- @param requiredType string The required mount type ('flying', 'ground', 'water')
-- @param mountTypeID number The mount's type ID from the API
-- @param isSteadyFlight boolean Whether the mount has steady flight
-- @return boolean True if the mount matches the required type
---
function CharacterMount_IsMountTypeMatch(requiredType, mountTypeID, isSteadyFlight)
    if requiredType == MOUNT_TYPE.WATER then
        -- Turtles (231) work on land or water
        -- Hybrid (407) works in water & flying
        if mountTypeID == 231 or mountTypeID == 407 then
            return true
        end
        -- Underwater mounts (254) only if actually underwater
        if mountTypeID == 254 and (IsUnderwater() or (IsInVashjir() and IsSubmerged())) then
            return true
        end
        -- Vashj'ir Seahorse (232) only works in Vashj'ir zones
        if mountTypeID == 232 and IsInVashjir() then
            return true
        end
        return false

    elseif requiredType == MOUNT_TYPE.FLYING then
        -- Flying mount type IDs
        for _, typeID in ipairs(MOUNT_TYPE_IDS.FLYING) do
            if mountTypeID == typeID then
                return true
            end
        end
        return false

    elseif requiredType == MOUNT_TYPE.GROUND then
        -- Ground mount type IDs
        for _, typeID in ipairs(MOUNT_TYPE_IDS.GROUND) do
            if mountTypeID == typeID then
                return true
            end
        end
        return false
    end

    return false
end

---
-- The mount categories a mount belongs to by default, ignoring player context.
-- Used to seed the per-mount "count as" choices.
-- @param mountTypeID number The mount's type ID from the API
-- @return table Set of category names, e.g. { ground = true }
---
function CharacterMount_GetNaturalMountTypes(mountTypeID)
    local types = {}
    for _, typeID in ipairs(MOUNT_TYPE_IDS.GROUND) do
        if mountTypeID == typeID then types[MOUNT_TYPE.GROUND] = true end
    end
    for _, typeID in ipairs(MOUNT_TYPE_IDS.FLYING) do
        if mountTypeID == typeID then types[MOUNT_TYPE.FLYING] = true end
    end
    for _, typeID in ipairs(MOUNT_TYPE_IDS.WATER) do
        if mountTypeID == typeID then types[MOUNT_TYPE.WATER] = true end
    end
    if mountTypeID == MOUNT_TYPE_IDS.WATER_HYBRID then
        types[MOUNT_TYPE.WATER] = true
    end
    return types
end

---
-- True for mounts the game only lets you ride in specific water, which no
-- player setting can override (underwater mounts, the Vashj'ir seahorse).
---
function CharacterMount_IsWaterOnlyMount(mountTypeID)
    return mountTypeID == 254 or mountTypeID == 232
end

-- Export constants for external use
CharacterMount_MOUNT_TYPE = MOUNT_TYPE

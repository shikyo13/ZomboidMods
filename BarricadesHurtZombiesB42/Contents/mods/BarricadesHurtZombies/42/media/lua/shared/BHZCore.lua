--[[
    Barricades Hurt Zombies [Build 42]
    Original mod by Brightex
    Build 42 update and continued development by ZeroTheAbsolute

    Zombie damage for real vanilla attacks on barricades, doors, windows,
    construction objects, and occupied vehicles.

    Core Features:
    - Structure hit detection through vanilla OnWorldSound emissions
    - Vehicle hit detection through an exact AnimSet marker plus vehicle world sound
    - Optional part/window observations for diagnostics and material selection
    - Material-based damage multipliers
    - Client-owner health mutation and validated MP synchronization
    - BHZ-only diagnostics (disabled by default)

    Damage Multiplier System:
    - Wood (baseline):    1.0x  - Standard damage
    - Metal:             1.25x - 25% increased damage
    - Heavy Metal:       1.4x  - 40% increased damage
    - Light Spikes:      1.5x  - 50% increased damage
    - Heavy Spikes:      1.75x - 75% increased damage
    - Reinforced:        2.0x  - Double damage

    Vehicle System Design:
    - A B42.20 AnimSet marker identifies the exact zombie's ThumpFrame
    - A matching vanilla BaseVehicle thump world sound confirms the hit batch
    - Missing markers or matching sounds fail closed instead of guessing
    - Per-world-tick de-duplication prevents double application
    - Blood effects tied to damage multipliers

    Current SVU3 Status:
    Vehicle damage is functional for vanilla vehicles and can identify
    SVU3 armor script names or visible SVU armor vehicle parts when present.

    Performance Considerations:
    - Structure work runs for the post-thump 20/20 sound; native 40/40 is ignored
    - OnZombieUpdate exits immediately outside AttackVehicleState
    - Vehicle snapshots run only for authoritative AttackVehicleState zombies
    - No gameplay polling timer or cooldown
    - Logging is disabled by default
--]]

-- ########################################################################
-- ##  LOGGING & DEBUG CONFIG
-- ########################################################################

local DEBUG_MODE       = false   -- Toggle detailed debug logs (set false for release)
local DEBUG_VEHICLES   = false   -- Extra logging for vehicles
local LOG_ENABLED      = false   -- Master switch for all logs

-- [Fix #11] Structured log levels for granular debug control
local LOG_LEVELS = { NONE = 0, ERROR = 1, WARN = 2, INFO = 3, DEBUG = 4, TRACE = 5 }
local LOG_LEVEL_NAMES = {
    [LOG_LEVELS.NONE] = "NONE",
    [LOG_LEVELS.ERROR] = "ERROR",
    [LOG_LEVELS.WARN] = "WARN",
    [LOG_LEVELS.INFO] = "INFO",
    [LOG_LEVELS.DEBUG] = "DEBUG",
    [LOG_LEVELS.TRACE] = "TRACE",
}
local currentLogLevel = LOG_LEVELS.NONE
local function getEffectiveLogLevelEnum()
    return currentLogLevel + 1
end
local function getEffectiveLogSeverity()
    return LOG_LEVEL_NAMES[currentLogLevel] or "NONE"
end
local LOG_SCHEMA_VERSION = 3
local DEBUG_LOG_FILE_PREFIX = "BHZDebug"
local DEBUG_LOG_FLUSH_LINE_LIMIT = 32
local DEBUG_LOG_FLUSH_BYTE_LIMIT = 32768
local DEBUG_LOG_FLUSH_INTERVAL_TICKS = 60
local DEBUG_LOG_MAX_SEGMENT_BYTES = 5 * 1024 * 1024
local debugLogFile = nil
local debugLogDisplayPath = nil
local debugLogInitialized = false
local debugLogFailed = false
local debugLogFailureReported = false
local debugLogBuffer = {}
local debugLogBufferBytes = 0
local debugLogSegmentBytes = 0
local debugLogSegment = 0
local debugLogFileInitializedOnDisk = false
local debugLogFlushInProgress = false
local debugSessionId = nil
local debugRuntimeId = nil
local debugWorldSerial = 0
local debugWorldId = "not_loaded"
local configRevision = 0
local diagnosticsSnapshotSerial = 0
local structureSignalSequence = 0
local clientHitSequence = 0
local eventRegistration = {
    onLoad = false,
    onWorldSound = false,
    onZombieUpdate = false,
    onTick = false,
    onClientCommand = false,
    onServerCommand = false,
    onMainMenuEnter = false,
    onPostSave = false,
    onServerFinishSaving = false,
    onDisconnect = false,
}
local diagnosticsLifecycleEnded = false

local BHZ = {
    VERSION         = "2.3.0",
    THUMP_DMG       = 0.05,   -- Structure Damage 5 / 100 fixed HP per hit
    VEHICLE_DMG     = 0.05,   -- Fixed HP from the separate vehicle default of 5
    THUMP_FUNC      = nil,    -- Decides which objects can hurt zombies
    BLOOD_ENABLED   = true,
    LOG_ENABLED     = LOG_ENABLED,
}

local CURRENT_STRUCTURE_BASE_DAMAGE = 5
local LEGACY_STRUCTURE_BASE_DAMAGE = 50
local legacyStructureDamageWarned = false

-- ########################################################################
-- ##  BUILD 42.20 COMPATIBILITY HELPERS
-- ########################################################################

-- Safe game version detection (pcall guards against API differences across builds)
local function getGameVersion()
    local ok, result = pcall(function()
        return tostring(getCore():getVersion())
    end)
    return ok and result or "unknown"
end

local function getGameVersionLogToken()
    return (string.gsub(tostring(getGameVersion()), "%s+", "_"))
end

-- Read a named sprite property as a string. Returns nil on any failure.
-- Used by getMaterialType to read ThumpSound/DoorSound sprite properties.
-- Canonical binding: props:get(key) (see ISMoveableSpriteProps.lua and
-- PropertyContainer.java:162).
local function getSpriteStringProp(target, key)
    if not target or not key then return nil end
    local ok1, sprite = pcall(target.getSprite, target)
    if not ok1 or not sprite then return nil end
    local ok2, props = pcall(sprite.getProperties, sprite)
    if not ok2 or not props then return nil end
    local ok3, has = pcall(props.has, props, key)
    if not ok3 or not has then return nil end
    local ok4, val = pcall(props.get, props, key)
    if ok4 and val and val ~= "" then return val end
    return nil
end

-- Get the sprite name for an IsoObject (nil on failure). Used as a heuristic
-- fallback for material detection when sprite properties are unset.
local function getSpriteName(target)
    if not target then return nil end
    local ok1, sprite = pcall(target.getSprite, target)
    if not ok1 or not sprite then return nil end
    local ok2, name = pcall(sprite.getName, sprite)
    if ok2 and name and name ~= "" then return name end
    return nil
end

-- Safe blood splat - guards against potential addBloodSplat signature changes
local function safeAddBloodSplat(square, intensity)
    if not square then return end
    if not addBloodSplat then return end
    pcall(addBloodSplat, square, intensity)
end

local function isLocalPlayerObject(player)
    if not player or not getSpecificPlayer then return false end

    local maxPlayers = 4
    if getNumActivePlayers then
        local okCount, count = pcall(getNumActivePlayers)
        if okCount and count and count > 0 then
            maxPlayers = count
        end
    end

    for i = 0, maxPlayers - 1 do
        local okPlayer, localPlayer = pcall(getSpecificPlayer, i)
        if okPlayer and localPlayer and localPlayer == player then
            return true
        end
    end

    return false
end

-- Per-zombie authority check. PZ delegates zombie simulation to the nearest
-- client via IsoZombie.authOwner (see NetworkZombieManager.moveZombie). The
-- side that owns the zombie is the side whose OnZombieUpdate sees accurate
-- state. Processing on the wrong side reads stale state and damage never
-- fires. In SP both isClient and isServer are false and we always process.
-- On a hosted/listen server (both true) the same process handles everything
-- so always process there too.
local function shouldProcessZombie(zombie)
    local client = isClient()
    local server = isServer()
    if not client and not server then return true end           -- singleplayer
    if client and server then
        -- A listen server contains both the host client and the authoritative
        -- server. Only process a delegated zombie locally when this process is
        -- its owning client; remote-client callbacks must be routed or skipped.
        local okOwner, owner = pcall(zombie.getOwner, zombie)
        if not okOwner or owner == nil then return true end
        if zombie.getOwnerPlayer then
            local okPlayer, ownerPlayer = pcall(zombie.getOwnerPlayer, zombie)
            if okPlayer and ownerPlayer then
                return isLocalPlayerObject(ownerPlayer)
            end
        end
        if zombie.isLocal then
            local okLocal, localValue = pcall(zombie.isLocal, zombie)
            if okLocal then return localValue == true end
        end
        return false
    end
    local ok, owner = pcall(zombie.getOwner, zombie)
    if not ok then return false end
    if server then
        -- Dedicated server: owns the zombie iff it has NOT delegated authority
        return owner == nil
    end

    -- Dedicated client: when B42 exposes the owning player, only the local
    -- owning client should mutate health. This prevents remote clients from
    -- showing local pre-RPC damage for zombies delegated to another player.
    if zombie.getOwnerPlayer then
        local okPlayer, ownerPlayer = pcall(zombie.getOwnerPlayer, zombie)
        if okPlayer and ownerPlayer then
            return isLocalPlayerObject(ownerPlayer)
        end
    end

    -- Fallback for builds/API states where ownerPlayer is unavailable.
    return owner ~= nil
end

----------------------------------------------------------------------
-- Simple Logging Utilities
----------------------------------------------------------------------

-- We'll cache standard print for minor speed benefit:
local print = print

local function getDebugTimestamp()
    if getTimestampMs then
        local ok, result = pcall(getTimestampMs)
        if ok and result then return tostring(result) end
    end
    return "unknown"
end

local function getDebugSideLabel()
    local client = isClient()
    local server = isServer()
    if client and server then return "listen" end
    if client then return "client" end
    if server then return "server" end
    return "sp"
end

local function updateDebugLogSegmentIdentity()
    local suffix = ""
    if debugLogSegment > 0 then
        suffix = "-part" .. tostring(debugLogSegment + 1)
    end
    local side = getDebugSideLabel()
    debugLogFile = DEBUG_LOG_FILE_PREFIX .. "-" .. side .. suffix .. ".log"
    debugLogDisplayPath = "Lua/" .. debugLogFile
end

local function ensureDebugIdentity()
    if debugRuntimeId then return end
    local side = getDebugSideLabel()
    debugSessionId = getDebugTimestamp()
    debugRuntimeId = side .. ":" .. tostring(debugSessionId)
    updateDebugLogSegmentIdentity()
end

local function getDebugLogFile()
    ensureDebugIdentity()
    return debugLogFile
end

local function getDebugLogDisplayPath()
    ensureDebugIdentity()
    return debugLogDisplayPath
end

local function reportDebugFileFailure(reason)
    if debugLogFailureReported then return end
    debugLogFailureReported = true
    print("[BHZ] WARNING: " .. getDebugLogFile() .. " unavailable: " .. tostring(reason))
end

local function flushDebugLogBuffer()
    if debugLogFlushInProgress or #debugLogBuffer == 0 then return not debugLogFailed end
    if debugLogFailed then
        debugLogBuffer = {}
        debugLogBufferBytes = 0
        return false
    end
    if not getFileWriter then
        debugLogFailed = true
        debugLogBuffer = {}
        debugLogBufferBytes = 0
        reportDebugFileFailure("getFileWriter missing")
        return false
    end

    debugLogFlushInProgress = true
    local okOpen, writer = pcall(getFileWriter, getDebugLogFile(), true,
        debugLogFileInitializedOnDisk == true)
    if not okOpen or not writer then
        debugLogFailed = true
        debugLogFlushInProgress = false
        debugLogBuffer = {}
        debugLogBufferBytes = 0
        reportDebugFileFailure(writer or "open failed")
        return false
    end

    local okWrite, writeErr = pcall(function()
        for i = 1, #debugLogBuffer do
            writer:write(tostring(debugLogBuffer[i]) .. "\n")
        end
        writer:close()
    end)
    if not okWrite then
        debugLogFailed = true
        pcall(function() writer:close() end)
        reportDebugFileFailure(writeErr)
        debugLogBuffer = {}
        debugLogBufferBytes = 0
        debugLogFlushInProgress = false
        return false
    end

    debugLogFileInitializedOnDisk = true
    debugLogSegmentBytes = debugLogSegmentBytes + debugLogBufferBytes
    debugLogBuffer = {}
    debugLogBufferBytes = 0
    debugLogFlushInProgress = false
    return true
end

local function rotateDebugLogSegment()
    if not flushDebugLogBuffer() then return false end
    debugLogSegment = debugLogSegment + 1
    debugLogSegmentBytes = 0
    debugLogFileInitializedOnDisk = false
    updateDebugLogSegmentIdentity()

    local continuation = string.format(
        "BHZDebug continuation schemaVersion=%s ts=%s sessionId=%s runtimeId=%s worldId=%s segment=%s file=%s",
        tostring(LOG_SCHEMA_VERSION), getDebugTimestamp(), tostring(debugSessionId),
        tostring(debugRuntimeId), tostring(debugWorldId), tostring(debugLogSegment + 1),
        getDebugLogDisplayPath())
    debugLogBuffer[1] = continuation
    debugLogBufferBytes = #continuation + 1
    return true
end

local function prepareDebugFileWrite(lineBytes, append)
    if debugLogFailed then return end
    ensureDebugIdentity()

    if append ~= true then
        if #debugLogBuffer > 0 then flushDebugLogBuffer() end
        debugLogSegment = 0
        debugLogSegmentBytes = 0
        debugLogFileInitializedOnDisk = false
        debugLogBuffer = {}
        debugLogBufferBytes = 0
        updateDebugLogSegmentIdentity()
    end

    if append == true
       and debugLogSegmentBytes + debugLogBufferBytes + lineBytes > DEBUG_LOG_MAX_SEGMENT_BYTES
       and (debugLogSegmentBytes > 0 or debugLogBufferBytes > 0) then
        if not rotateDebugLogSegment() then return false end
    end
    return true
end

local function appendPreparedDebugLine(line)
    debugLogBuffer[#debugLogBuffer + 1] = line
    debugLogBufferBytes = debugLogBufferBytes + #line + 1
    if #debugLogBuffer >= DEBUG_LOG_FLUSH_LINE_LIMIT
       or debugLogBufferBytes >= DEBUG_LOG_FLUSH_BYTE_LIMIT then
        flushDebugLogBuffer()
    end
end

local function writeDebugFileRaw(line, append)
    line = tostring(line)
    if not prepareDebugFileWrite(#line + 1, append) then return end
    appendPreparedDebugLine(line)
end

local function writeDebugSessionHeader(reason, append)
    local timestamp = getDebugTimestamp()
    local function formatHeader()
        return string.format(
            "BHZDebug sessionStart schemaVersion=%s ts=%s sessionId=%s runtimeId=%s worldId=%s segment=%s configRevision=%s version=%s pz=%s role=%s side=%s logLevel=%s logSeverity=%s logLevelInternal=%s file=%s reason=%s",
            tostring(LOG_SCHEMA_VERSION), timestamp, tostring(debugSessionId),
            tostring(debugRuntimeId), tostring(debugWorldId), tostring(debugLogSegment + 1),
            tostring(configRevision), tostring(BHZ.VERSION), getGameVersionLogToken(),
            getDebugSideLabel(), getDebugSideLabel(), tostring(getEffectiveLogLevelEnum()),
            getEffectiveLogSeverity(), tostring(currentLogLevel),
            getDebugLogDisplayPath(), tostring(reason or "implicit"))
    end

    -- A session header can itself cross the rotation threshold. Prepare the
    -- write first, then format it again so segment/file identify the part that
    -- actually receives the header.
    local header = formatHeader()
    if not prepareDebugFileWrite(#header + 1, append) then return end
    -- Rotation writes a continuation header of its own. Refresh the timestamp
    -- afterward so the new sessionStart remains ordered after that record.
    timestamp = getDebugTimestamp()
    appendPreparedDebugLine(formatHeader())
    writeDebugFileRaw("Format: ts=<getTimestampMs> [BHZCore/<category>] EVENT key=value ...", true)
end

local function ensureDebugLogFile(reason)
    if debugLogInitialized or debugLogFailed or not BHZ.LOG_ENABLED then return false end
    debugLogInitialized = true
    ensureDebugIdentity()
    writeDebugSessionHeader(reason or "implicit", false)
    -- The schema header is small and required even if the game exits before the
    -- first periodic batch flush.
    flushDebugLogBuffer()
    return true
end

local function logToConsole(msg)
    if BHZ.LOG_ENABLED then
        print(msg)
    end
end

function BHZ.logToFile(msg)
    if not BHZ.LOG_ENABLED then return end
    ensureDebugLogFile()
    if debugLogFailed then return end
    writeDebugFileRaw("ts=" .. getDebugTimestamp() .. " " .. tostring(msg), true)
end

function BHZ.flushDebugLog()
    return flushDebugLogBuffer()
end

function BHZ.log(msg, category)
    if not BHZ.LOG_ENABLED then return end
    local prefix = "[BHZCore"
    if category then
        prefix = prefix .. "/" .. tostring(category)
    end
    prefix = prefix .. "] "
    local output = prefix .. tostring(msg)
    logToConsole(output)
    BHZ.logToFile(output)
end

-- [Fix #11] debugPrint now accepts an optional log level parameter
local function debugPrint(msg, category, level)
    if not DEBUG_MODE then return end
    level = level or LOG_LEVELS.DEBUG
    if currentLogLevel < level then return end
    BHZ.log(msg, category or "Debug")
end

local function logAt(level, category, msg)
    if currentLogLevel < level then return end
    -- Keep the record type as the first token after the category prefix so
    -- existing schema consumers still recognize it. Severity is an explicit
    -- field because category names (MP, Vehicle, Kill) do not encode it.
    BHZ.log(tostring(msg) .. " severity=" .. tostring(LOG_LEVEL_NAMES[level] or "DEBUG"), category)
end

-- Schema and lifecycle records are required for a self-contained support log,
-- even when the selected runtime severity is Error or Warn.
local function logRequired(category, msg)
    if not BHZ.LOG_ENABLED then return end
    BHZ.log(msg, category)
end

local function summarizeSimpleTable(tbl)
    if type(tbl) ~= "table" then return "nil" end
    local parts = {}
    for key, value in pairs(tbl) do
        local valueType = type(value)
        if valueType ~= "table" and valueType ~= "function" and valueType ~= "userdata" then
            parts[#parts + 1] = tostring(key) .. "=" .. tostring(value)
        end
    end
    pcall(table.sort, parts)
    return table.concat(parts, ",")
end

local function tableHasEntries(tbl)
    if type(tbl) ~= "table" then return false end
    for _ in pairs(tbl) do return true end
    return false
end

local function getModInfoValue(modInfo, methodName)
    if not modInfo or not methodName then return nil end
    local method = modInfo[methodName]
    if not method then return nil end
    local ok, result = pcall(method, modInfo)
    if ok and result ~= nil and tostring(result) ~= "" then return tostring(result) end
    return nil
end

local function getActiveModsSummary()
    if not getActivatedMods then return "available=false" end
    local okList, list = pcall(getActivatedMods)
    if not okList or not list then return "available=false" end

    local count = 0
    local okSize, size = pcall(list.size, list)
    if okSize and size then count = size end

    local mods = {}
    for i = 0, count - 1 do
        local okGet, modId = pcall(list.get, list, i)
        if okGet and modId then
            modId = tostring(modId)
            local label = modId
            if getModInfoByID then
                local okInfo, modInfo = pcall(getModInfoByID, modId)
                if okInfo and modInfo then
                    local name = getModInfoValue(modInfo, "getName")
                    local version = getModInfoValue(modInfo, "getVersion")
                    local workshopId = getModInfoValue(modInfo, "getWorkshopID")
                    if name then label = label .. " name=" .. name end
                    if version then label = label .. " version=" .. version end
                    if workshopId then label = label .. " workshop=" .. workshopId end
                end
            end
            mods[#mods + 1] = label
        end
    end

    return "count=" .. tostring(count) .. " activeMods=[" .. table.concat(mods, "; ") .. "]"
end

local function clampHealthValue(value)
    value = tonumber(value) or 0
    if value < 0 then return 0 end
    return value
end

local function getExpectedHpAfter(currentHp, damage)
    return clampHealthValue((tonumber(currentHp) or 0) - (tonumber(damage) or 0))
end

local function getTicksToKill(currentHp, damage)
    currentHp = tonumber(currentHp) or 0
    damage = tonumber(damage) or 0
    if currentHp <= 0 then return "0" end
    if damage <= 0 then return "never" end
    return tostring(math.ceil(currentHp / damage))
end

local function formatFormula(baseLabel, baseDamage, materialType, materialMult, objectMult)
    local result = string.format("%s %.4f * %s %.3f",
        baseLabel, baseDamage, tostring(materialType), materialMult)
    if objectMult ~= nil and tostring(objectMult) ~= "nil" then
        result = result .. string.format(" * object %.3f", tonumber(objectMult) or 1.0)
    end
    return result
end

local function getSideLabel()
    return getDebugSideLabel()
end

local function getPlayerLabel(player)
    if not player then return "nil" end

    local id = "?"
    if player.getOnlineID then
        local okId, onlineId = pcall(player.getOnlineID, player)
        if okId and onlineId ~= nil then id = tostring(onlineId) end
    end

    -- Public issue logs should not expose usernames or display names. The
    -- online ID is sufficient for ownership correlation within one session.
    return "player#" .. id
end

local function getZombieOwnerLabel(zombie)
    if not zombie then return "nil" end

    local ownerLabel = "missing"
    if zombie.getOwner then
        local okOwner, owner = pcall(zombie.getOwner, zombie)
        if not okOwner then
            ownerLabel = "err"
        elseif owner == nil then
            ownerLabel = "server"
        else
            -- Avoid serializing raw UdpConnection/object labels into logs.
            ownerLabel = "delegated"
        end
    end

    local playerLabel = "missing"
    if zombie.getOwnerPlayer then
        local okPlayer, ownerPlayer = pcall(zombie.getOwnerPlayer, zombie)
        playerLabel = okPlayer and getPlayerLabel(ownerPlayer) or "err"
    end

    return "owner=" .. ownerLabel .. " ownerPlayer=" .. playerLabel
end

local function getTargetLabel(target)
    if not target then return "nil" end

    local typeName = "Object"
    if instanceof(target, "IsoBarricade") then
        typeName = "IsoBarricade"
    elseif instanceof(target, "IsoWindow") then
        typeName = "IsoWindow"
    elseif instanceof(target, "IsoDoor") then
        typeName = "IsoDoor"
    elseif instanceof(target, "IsoThumpable") then
        typeName = "IsoThumpable"
    elseif instanceof(target, "BaseVehicle") then
        typeName = "BaseVehicle"
    end

    local spriteName = getSpriteName(target) or "nil"
    local pos = "?, ?, ?"
    local square = nil
    if target.getSquare then
        local okSquare, result = pcall(target.getSquare, target)
        if okSquare then square = result end
    end
    if square then
        pos = tostring(square:getX()) .. "," .. tostring(square:getY()) .. "," .. tostring(square:getZ())
    end

    return typeName .. " sprite=" .. spriteName .. " pos=" .. pos
end

local function getTargetCoordinates(target)
    if not target or not target.getSquare then return nil, nil, nil end
    local okSquare, square = pcall(target.getSquare, target)
    if not okSquare or not square then return nil, nil, nil end
    return tonumber(square:getX()), tonumber(square:getY()), tonumber(square:getZ())
end

local function getTargetTypeName(target)
    if not target then return "nil" end
    if instanceof(target, "IsoBarricade") then return "IsoBarricade" end
    if instanceof(target, "IsoWindow") then return "IsoWindow" end
    if instanceof(target, "IsoDoor") then return "IsoDoor" end
    if instanceof(target, "IsoThumpable") then return "IsoThumpable" end
    if instanceof(target, "BaseVehicle") then return "BaseVehicle" end
    return "Object"
end

local function getTargetHealthObserved(target)
    if not target or not target.getHealth then return "unavailable" end
    local okHealth, health = pcall(target.getHealth, target)
    if okHealth and tonumber(health) then return tonumber(health) end
    return "unavailable"
end

local function getStructureCorrelationKey(zombieId, target)
    local x, y, z = getTargetCoordinates(target)
    return string.format("%s:%s:%s:%s:%s", tostring(zombieId), tostring(x or "?"),
        tostring(y or "?"), tostring(z or "?"), getTargetTypeName(target))
end

local function getPartLabel(part)
    if not part then return "nil" end
    if part.getId then
        local okId, partId = pcall(part.getId, part)
        if okId and partId then return tostring(partId) end
    end
    return tostring(part)
end

local function getVehicleLabel(vehicle)
    if not vehicle then return "nil" end
    local scriptName = "unknown"
    if vehicle.getScript then
        local okScript, script = pcall(vehicle.getScript, vehicle)
        if okScript and script and script.getName then
            local okName, name = pcall(script.getName, script)
            if okName and name then scriptName = tostring(name) end
        end
    end
    return "script=" .. scriptName .. " obj=" .. tostring(vehicle)
end

-- ########################################################################
-- ##  MULTIPLIERS & MATERIAL TABLES
-- ########################################################################

-- B42.20.2 VirtualZombieManager.createRealZombieAlways overrides the constructor
-- health: Tough 3.5-<3.8, Normal 1.5-<1.8, Fragile 0.5-<0.8. Optional scaling uses
-- those tier means, not an individual zombie's current (possibly injured) HP.
-- Random retains fixed damage because a world-wide factor cannot normalize its
-- individual health rolls. Scaling is opt-in; existing saves keep fixed HP.
local Tuning = {
    REFERENCE_HP = { [1] = 3.65, [2] = 1.65, [3] = 0.65 },
    BASELINE_HP = 1.65,
    DEFAULT_DAMAGE_MODE = 5,
    toughnessScale = 1.0,
    MODE_LABEL = { [1] = "normal", [2] = "all", [3] = "disabled",
        [4] = "player_built_moved", [5] = "barricades_only", [6] = "modded_only" },
    constructionWarned = false,
}

-- ZombieLore.ThumpOnConstruction gates IsoThumpable only, in both target selection
-- (IsoZombie.java:1077) and IsoThumpable.Thump. When it is off, zombies never
-- attack player-built walls/gates/fences, so BHZ cannot damage them there.
-- IsoBarricade is not gated by it.
function Tuning.warnIfConstructionThumpDisabled(zombieLore, mode)
    if Tuning.constructionWarned or mode == 3 or mode == 5 then return end
    if not zombieLore or zombieLore.ThumpOnConstruction ~= false then return end
    Tuning.constructionWarned = true
    local warning = "[BHZ] WARNING: Zombie Lore > Thump On Construction is OFF. " ..
        "Project Zomboid blocks zombies from attacking player-built walls, gates, " ..
        "and fences, so BHZ cannot damage zombies on those targets no matter how " ..
        "it is configured. Barricades on doors and windows are not affected."
    print(warning)
    BHZ.logToFile(warning)
end

function Tuning.computeToughnessScale(zombieLore, enabled)
    if enabled ~= true then return 1.0 end
    local tier = zombieLore and tonumber(zombieLore.Toughness) or 2
    local reference = tier and Tuning.REFERENCE_HP[tier] or nil
    if not reference or reference <= 0 then return 1.0 end
    return reference / Tuning.BASELINE_HP
end

local DEFAULT_MULTIPLIERS = {
    WOOD         = 1.0,
    METAL        = 1.25,
    METAL_HEAVY  = 1.4,
    LIGHT_SPIKE  = 1.5,
    HEAVY_SPIKE  = 1.75,
    REINFORCED   = 2.0,
}

local MaterialDamageMultiplier = {
    WOOD         = DEFAULT_MULTIPLIERS.WOOD,
    METAL        = DEFAULT_MULTIPLIERS.METAL,
    METAL_HEAVY  = DEFAULT_MULTIPLIERS.METAL_HEAVY,
    LIGHT_SPIKE  = DEFAULT_MULTIPLIERS.LIGHT_SPIKE,
    HEAVY_SPIKE  = DEFAULT_MULTIPLIERS.HEAVY_SPIKE,
    REINFORCED   = DEFAULT_MULTIPLIERS.REINFORCED,
}

local function warnIfLegacyStructureDamage()
    local configuredBaseDamage = BHZ.THUMP_DMG * 100
    if legacyStructureDamageWarned
       or math.abs(configuredBaseDamage - LEGACY_STRUCTURE_BASE_DAMAGE) > 0.0001 then
        return
    end

    legacyStructureDamageWarned = true
    local warning = string.format(
        "[BHZ] WARNING: BaseDamage=%.0f matches the legacy v2.0 default. " ..
        "The current default is %.1f. Existing saves and presets retain saved values; " ..
        "set Base Damage to %.1f manually if rapid wooden kills are not intended.",
        LEGACY_STRUCTURE_BASE_DAMAGE, CURRENT_STRUCTURE_BASE_DAMAGE,
        CURRENT_STRUCTURE_BASE_DAMAGE)
    print(warning)
    BHZ.logToFile(warning)
end

-- ########################################################################
-- ##  VEHICLE MATERIAL CLASSIFICATION
-- ########################################################################

-- If the partId literally starts with 'SVU_Armor_', treat it as heavy metal:
local function isSVUArmorPartId(part)
    if not part then return false end
    local partId = part:getId()
    local isSvu = partId and partId:find("^SVU_Armor_") ~= nil
    if DEBUG_VEHICLES then
        debugPrint("Checking SVU armor: "..tostring(partId)
                   .." => "..tostring(isSvu), "Vehicle")
    end
    return isSvu
end

local function getVehicleMaterialType(vehicle, part)
    if not vehicle then
        return "METAL"
    end

    -- 1) Possibly check the entire vehicle script name for SVU_ armor
    local script = vehicle:getScript()
    if not script then
        debugPrint("Vehicle script is nil. Defaulting to METAL.", "Vehicle")
        return "METAL"
    end

    local vehicleType = script:getName()
    if not vehicleType then
        debugPrint("Vehicle type name is nil. Defaulting to METAL.", "Vehicle")
        return "METAL"
    end

    debugPrint("Checking vehicle type: "..vehicleType, "Vehicle")

    -- If the entire script is an SVU armor type, see if it's spiked, light, or reinforced
    local lowerName = vehicleType:lower()
    if lowerName:find("svu_armor_") then
        if lowerName:find("spiked") then
            debugPrint("Detected spiked armor from script="..vehicleType, "Vehicle")
            return "HEAVY_SPIKE"
        elseif lowerName:find("light") then
            debugPrint("Detected light armor from script="..vehicleType, "Vehicle")
            return "LIGHT_SPIKE"
        elseif lowerName:find("reinforced") then
            debugPrint("Detected reinforced armor from script="..vehicleType, "Vehicle")
            return "REINFORCED"
        else
            -- e.g. "SVU_Armor_LuxuryCar_Heavy"
            debugPrint("Detected heavy armor from script="..vehicleType, "Vehicle")
            return "METAL_HEAVY"
        end
    end

    -- 2) If not an SVU_Armor script, but the part's ID is "SVU_Armor_Front", etc.
    if part and isSVUArmorPartId(part) then
        debugPrint("Found SVU armor part: "..part:getId(), "Vehicle")
        return "METAL_HEAVY"
    end

    -- 3) Fallback logic for standard vehicles
    if string.find(vehicleType, "Van", 1, true)
       or string.find(vehicleType, "Truck", 1, true)
       or string.find(vehicleType, "Step", 1, true) then
        debugPrint("Heavy vehicle detected", "Vehicle")
        return "METAL"
    end

    debugPrint("Standard vehicle detected", "Vehicle")
    return "METAL"
end

local function getVehicleWindowForPart(part, preferFindWindow)
    if not part then return nil end

    local window
    if preferFindWindow then
        local okFind, foundWindow = pcall(part.findWindow, part)
        if okFind then window = foundWindow end
        if not window then
            local okWindow, directWindow = pcall(part.getWindow, part)
            if okWindow then window = directWindow end
        end
    else
        local okWindow, directWindow = pcall(part.getWindow, part)
        if okWindow then window = directWindow end
        if not window then
            local okFind, foundWindow = pcall(part.findWindow, part)
            if okFind then window = foundWindow end
        end
    end
    if not window then return nil end

    local okHit, isHit = pcall(window.isHittable, window)
    if okHit and isHit then
        return window
    end
    return nil
end

local function getVehicleAttackTarget(vehicle, zombie, target)
    if not vehicle or not zombie then return nil end

    -- Mirror enough of B42's AttackVehicleState part choice to identify armor
    -- parts when a vehicle mod exposes them through the normal vehicle part API.
    if target then
        local okSeat, seat = pcall(vehicle.getSeat, vehicle, target)
        if okSeat and seat and seat >= 0 then
            local okArea, areaId = pcall(vehicle.getPassengerArea, vehicle, seat)
            if okArea and areaId then
                local okInArea, inArea = pcall(vehicle.isInArea, vehicle, areaId, zombie)
                if okInArea and inArea then
                    local okDoor, door = pcall(vehicle.getPassengerDoor, vehicle, seat)
                    if okDoor and door then
                        local okDoorObj, doorObj = pcall(door.getDoor, door)
                        local okItem, invItem = pcall(door.getInventoryItem, door)
                        if okDoorObj and doorObj and okItem and invItem then
                            local okOpen, isOpen = pcall(doorObj.isOpen, doorObj)
                            if not (okOpen and isOpen) then
                                return door, getVehicleWindowForPart(door, true)
                            end
                        end
                    end
                    -- Vanilla does not fall back to nearest bodywork while the
                    -- zombie is in the passenger area but the door is exposed.
                    return nil, nil
                end
            end
        end
    end

    local okPart, part = pcall(vehicle.getNearestBodyworkPart, vehicle, zombie)
    if okPart and part then
        return part, getVehicleWindowForPart(part)
    end

    return nil
end

-- ########################################################################
-- ##  ZOMBIE DAMAGE SYSTEM
-- ########################################################################

local DAMAGE_MODE      = Tuning.DEFAULT_DAMAGE_MODE

local zombieDamageStats = {}
local zombieDamageStatsCount = 0
local serverRouteSequence = 0
local serverRoutedDamage = {}
local pendingServerRouteCommands = {}
local pendingClientDamage = {}
local processedServerDamage = {}
local pendingHealthVerification = {}
local healthVerificationSequence = 0
local hitSignalWarned = {}
local ROUTED_DAMAGE_TTL_MS = 10000
local worldTickSerial = 0
local vehicleHitSequence = 0
local vehicleDamageTickByZombie = {}
local vehicleAttackByZombie = {}
local vehicleWorldSoundSerials = {}
local pendingVehicleMarkersByVehicle = {}
local VEHICLE_HIT_MARKER = "BHZVehicleHit"
local VEHICLE_SOUND_WINDOW_TICKS = 1
local pendingDelegatedThumpablePairs = {}
local DELEGATED_THUMPABLE_PAIR_WINDOW_TICKS = 120
local DELEGATED_THUMPABLE_PAIR_WINDOW_MS = 2000
local clientDirectMirror = {
    entries = {},
    windowTicks = 120,
    windowMs = 2000,
    maxEntries = 1024,
}
local DAMAGE_STATS_TTL_TICKS = 3600
local DAMAGE_STATS_CLEANUP_INTERVAL_TICKS = 600
local DAMAGE_STATS_MAX_ENTRIES = 2048

-- ########################################################################
-- ##  THUMPING (Barricades/Doors/Windows)
-- ########################################################################

-- Sound prefix -> material mapping. Source: IsoThumpable.getSoundPrefix() and
-- IsoDoor.getSoundPrefix() (both read the sprite "DoorSound" property). These
-- are the canonical vanilla vocabulary for door/gate material classification.
local SOUND_PREFIX_MATERIAL = {
    WoodDoor            = "WOOD",
    MetalDoor           = "METAL",
    PrisonMetalDoor     = "METAL_HEAVY",
    MetalGate           = "METAL",        -- chainlink fence
    MetalPoleGate       = "METAL",
    MetalPoleGateDouble = "METAL",
    GarageDoor          = "METAL_HEAVY",
    SlidingGlassDoor    = "WOOD",         -- glass, treat as base damage
}

-- Sprite "ThumpSound" property -> material mapping. Used by non-door
-- IsoThumpables (log walls, player-built walls, metal walls) per
-- IsoThumpable.getMeleeHitSurface() switch at lines 2190-2200.
local THUMP_SOUND_MATERIAL = {
    ZombieThumpWood            = "WOOD",
    ZombieThumpGeneric         = "WOOD",
    ZombieThumpWindow          = "WOOD",
    ZombieThumpWindowExtra     = "WOOD",
    ZombieThumpMetal           = "METAL",
    ZombieThumpMetalPoleGate   = "METAL",
    ZombieThumpMetalPoleFence  = "METAL",
    ZombieThumpChainlinkFence  = "METAL",
    ZombieThumpGarageDoor      = "METAL_HEAVY",
}

local function getMaterialType(target)
    if not target then return "WOOD" end

    -- IsoBarricade: dedicated isMetal()/isMetalBar() class methods
    if instanceof(target, "IsoBarricade") then
        local ok1, isMetal = pcall(target.isMetal, target)
        if ok1 and isMetal then
            debugPrint("IsoBarricade => METAL")
            return "METAL"
        end
        local ok2, isMetalBar = pcall(target.isMetalBar, target)
        if ok2 and isMetalBar then
            debugPrint("IsoBarricade => METAL (bar)")
            return "METAL"
        end
        debugPrint("IsoBarricade => WOOD")
        return "WOOD"
    end

    -- IsoWindow: glass, no metal variants in vanilla
    if instanceof(target, "IsoWindow") then
        debugPrint("IsoWindow => WOOD (glass)")
        return "WOOD"
    end

    -- IsoDoor: always has closedSprite, so getSoundPrefix() reads DoorSound.
    if instanceof(target, "IsoDoor") then
        local ok, prefix = pcall(target.getSoundPrefix, target)
        if ok and prefix then
            local mat = SOUND_PREFIX_MATERIAL[prefix]
            if mat then
                debugPrint("IsoDoor DoorSound="..prefix.." => "..mat)
                return mat
            end
            debugPrint("IsoDoor DoorSound="..prefix.." unknown => WOOD")
        end
        return "WOOD"
    end

    -- IsoThumpable: split by isDoor() because non-door thumpables have no
    -- closedSprite, which makes getSoundPrefix() return "WoodDoor" unconditionally
    -- (see IsoThumpable.java:2173). Non-door thumpables (log walls, metal walls,
    -- chainlink fences) carry their material via the sprite "ThumpSound" property
    -- instead (matches PZ's own getMeleeHitSurface at IsoThumpable.java:2188).
    if instanceof(target, "IsoThumpable") then
        local okIsDoor, isDoor = pcall(target.isDoor, target)
        if okIsDoor and isDoor then
            local ok, prefix = pcall(target.getSoundPrefix, target)
            if ok and prefix then
                local mat = SOUND_PREFIX_MATERIAL[prefix]
                if mat then
                    debugPrint("Thumpable(door) DoorSound="..prefix.." => "..mat)
                    return mat
                end
                debugPrint("Thumpable(door) DoorSound="..prefix.." unknown => WOOD")
            end
            return "WOOD"
        end

        -- Non-door thumpable: use sprite ThumpSound property
        local thumpSound = getSpriteStringProp(target, "ThumpSound")
        if thumpSound then
            local mat = THUMP_SOUND_MATERIAL[thumpSound]
            if mat then
                debugPrint("Thumpable ThumpSound="..thumpSound.." => "..mat)
                return mat
            end
        end

        -- Sprite name heuristic fallback (for tiles with no ThumpSound set).
        -- Vanilla fencing sprite naming: fencing_01_24..28 short chainlink,
        -- fencing_01_56..60 tall chainlink, fencing_01_64..68 metal bars, etc.
        -- String.find is cheap and only runs when property lookup fails.
        local spriteName = getSpriteName(target)
        if spriteName then
            local lower = string.lower(spriteName)
            if string.find(lower, "chainlink", 1, true)
               or string.find(lower, "metal", 1, true)
               or string.find(lower, "bars", 1, true) then
                debugPrint("Thumpable sprite="..spriteName.." => METAL (heuristic)")
                return "METAL"
            end
            debugPrint("Thumpable sprite="..spriteName.." ts="..tostring(thumpSound).." => WOOD")
        else
            debugPrint("Thumpable no sprite, ts="..tostring(thumpSound).." => WOOD")
        end
        return "WOOD"
    end

    return "WOOD"
end

local function checkNormalDamageSources(thump_target)
    if not thump_target then return false end
    if instanceof(thump_target, "IsoThumpable") then return true end
    if instanceof(thump_target, "IsoBarricade") then return true end
    if instanceof(thump_target, "IsoDoor") then return true end
    if instanceof(thump_target, "IsoWindow") then return true end
    if instanceof(thump_target, "BarricadeAble") and not instanceof(thump_target, "IsoThumpable") then
        local ok, barricaded = pcall(thump_target.isBarricaded, thump_target)
        return ok and barricaded == true
    end
    return false
end

local function checkAll(thump_target)
    return (thump_target ~= nil)
end

local function checkNothing(thump_target)
    return false
end

-- Player-built targets only. IsoBarricade is always placed by a character, so it
-- needs no test. IsoThumpable covers player construction AND map-placed fences
-- and gates, so it needs one.
--
-- isDismantable() is NOT that test: ISBuildingObject.lua defaults dismantable to
-- false and neither ISBuildIsoEntity nor ISWoodenWall overrides it, so real
-- player walls report false.
--
-- The Lua build system instead passes its ISBuildingObject table as the fifth
-- constructor argument. The engine stores it (IsoThumpable.java:392,403),
-- persists it across saves (line 621), and exposes it via getTable() (line 1489).
-- Map-placed thumpables are built through the table-less constructor (line 409),
-- so a present table is the closest thing the engine offers to a "a player made
-- this" flag. isDismantable stays as a secondary signal for modded buildables
-- that set it explicitly.
function Tuning.checkPlayerBuilt(thump_target)
    if not thump_target then return false end
    if instanceof(thump_target, "IsoBarricade") then return true end
    -- Vanilla moveable placement sets this persisted flag on furniture and
    -- several constructed objects which are not IsoThumpable subclasses.
    if thump_target.isMovedThumpable then
        local okMoved, moved = pcall(thump_target.isMovedThumpable, thump_target)
        if okMoved and moved == true then return true end
    end
    if instanceof(thump_target, "IsoThumpable") then
        local okTable, buildTable = pcall(thump_target.getTable, thump_target)
        if okTable and buildTable ~= nil then return true end
        local okDis, dismantable = pcall(thump_target.isDismantable, thump_target)
        return okDis and dismantable == true
    end
    return false
end

function Tuning.checkBarricadesOnly(thump_target)
    -- resolveThumpTarget already follows getThumpableFor(zombie), so this is the
    -- barricade actually being hit, not a door with a barricade on its other side.
    return thump_target ~= nil and instanceof(thump_target, "IsoBarricade")
end

function Tuning.vehicleDamageEnabled()
    return DAMAGE_MODE == 1 or DAMAGE_MODE == 2
end

function Tuning.selectThumpFunc(mode)
    if mode == 1 then return checkNormalDamageSources end
    if mode == 2 then return checkAll end
    if mode == 4 then return Tuning.checkPlayerBuilt end
    if mode == 5 then return Tuning.checkBarricadesOnly end
    return checkNothing
end

-- Follow vanilla damage eligibility rather than requiring an integer HP drop:
-- IsoThumpable and native objects can accumulate fractional damage on a hit.
function Tuning.canStructureTakeThumpDamage(zombie, target)
    if instanceof(target, "IsoBarricade") then return true end
    if instanceof(target, "IsoDoor") or instanceof(target, "IsoWindow") then
        local okMode, gameMode = pcall(function() return getCore():getGameMode() end)
        if instanceof(target, "IsoDoor") then
            if okMode and gameMode == "LastStand" then return true end
            local okCount, count = pcall(zombie.getSurroundingThumpers, zombie)
            count = okCount and tonumber(count) or nil
            if not count then return false, "door_crowd_unavailable" end
            if count < 2 then return false, "door_needs_two_nearby_zombies" end
        else
            local okInvincible, invincible = pcall(target.isInvincible, target)
            if not okInvincible then return false, "window_invincibility_unavailable" end
            if invincible or (okMode and gameMode == "Tutorial") then
                return false, "window_cannot_take_thump_damage"
            end
        end
        return true
    end
    if instanceof(target, "IsoThumpable") then
        local lore = SandboxVars and SandboxVars.ZombieLore
        if lore and lore.ThumpOnConstruction == false then
            return false, "construction_thumping_disabled"
        end
        return true -- Below getThumpDmg(), vanilla still accumulates fractions.
    end
    if instanceof(target, "IsoObject") then
        return Tuning.canNativeObjectTakeThumpDamage(target)
    end
    return true
end

function Tuning.canNativeObjectTakeThumpDamage(target)
    local ok, canProgress, reason = pcall(function()
        local fences = BentFences.getInstance()
        if not fences:isUnbentObject(target) then return true end
        if not fences:isEnabled() then return true end -- Vanilla's fractional fallback.
        -- Native fence counts span several tiles and vary by bend stage.
        -- ThumpData has no public getters, and B42.21 blocks the inspection
        -- APIs outside engine debug mode. Do not guess from the door count or
        -- damage zombies on every sound when vanilla may do no fence damage.
        return false, "native_fence_eligibility_unavailable"
    end)
    if not ok then return false, "native_fence_eligibility_unavailable" end
    return canProgress, reason
end

local function clampNumber(value, fallback, minValue, maxValue)
    local number = tonumber(value)
    if number == nil or number ~= number or number == math.huge or number == -math.huge then
        number = fallback
    end
    if minValue ~= nil and number < minValue then number = minValue end
    if maxValue ~= nil and number > maxValue then number = maxValue end
    return number
end

local function emitDiagnosticsSnapshot(reason, settings, zombieLore)
    if not BHZ.LOG_ENABLED then return end
    -- `lore[key] or "unknown"` would report a legitimate false as unknown.
    local function loreFlag(lore, key)
        if lore == nil or lore[key] == nil then return "unknown" end
        return tostring(lore[key])
    end
    ensureDebugIdentity()
    diagnosticsSnapshotSerial = diagnosticsSnapshotSerial + 1
    local initialized = ensureDebugLogFile(reason)
    if not initialized then writeDebugSessionHeader(reason, true) end

    logRequired("Session", string.format(
        "SNAPSHOT schemaVersion=%s snapshotSerial=%s reason=%s sessionId=%s runtimeId=%s worldId=%s configRevision=%s role=%s",
        tostring(LOG_SCHEMA_VERSION), tostring(diagnosticsSnapshotSerial), tostring(reason),
        tostring(debugSessionId), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(configRevision), getDebugSideLabel()))
    logRequired("Environment", string.format(
        "schemaVersion=%s pz=%s bhz=%s side=%s isClient=%s isServer=%s logLevel=%s logSeverity=%s logLevelInternal=%s debugFile=%s",
        tostring(LOG_SCHEMA_VERSION), getGameVersionLogToken(), tostring(BHZ.VERSION), getSideLabel(),
        tostring(isClient()), tostring(isServer()), tostring(getEffectiveLogLevelEnum()),
        getEffectiveLogSeverity(), tostring(currentLogLevel), getDebugLogDisplayPath()))
    logRequired("Sandbox", "BHZ " .. summarizeSimpleTable(settings))
    logRequired("ZombieLore", summarizeSimpleTable(zombieLore))
    logRequired("Mods", getActiveModsSummary())
    logRequired("Config", string.format(
        "schemaVersion=%s configRevision=%s side=%s base=%.2f vehicleBase=%.2f mode=%s realHitRequired=true structureEventCountModel=per_callback structureTimeMultiplier=1 vehicleHitMarker=BumpFallType:%s mults={wood=%.2f,metal=%.2f,heavy=%.2f,lightSpike=%.2f,heavySpike=%.2f,reinforced=%.2f} blood=%s debugMode=%s vehicleDebug=%s logLevel=%s logSeverity=%s logLevelInternal=%s debugFile=%s modeLabel=%s toughnessScale=%.3f ZombieLore.Toughness=%s ZombieLore.Strength=%s ZombieLore.ThumpOnConstruction=%s",
        tostring(LOG_SCHEMA_VERSION), tostring(configRevision), getSideLabel(), BHZ.THUMP_DMG * 100,
        BHZ.VEHICLE_DMG * 100, tostring(DAMAGE_MODE), VEHICLE_HIT_MARKER,
        MaterialDamageMultiplier.WOOD, MaterialDamageMultiplier.METAL,
        MaterialDamageMultiplier.METAL_HEAVY, MaterialDamageMultiplier.LIGHT_SPIKE,
        MaterialDamageMultiplier.HEAVY_SPIKE, MaterialDamageMultiplier.REINFORCED,
        tostring(BHZ.BLOOD_ENABLED), tostring(DEBUG_MODE), tostring(DEBUG_VEHICLES),
        tostring(getEffectiveLogLevelEnum()), getEffectiveLogSeverity(), tostring(currentLogLevel),
        getDebugLogDisplayPath(),
        tostring(Tuning.MODE_LABEL[DAMAGE_MODE] or DAMAGE_MODE), Tuning.toughnessScale,
        tostring(zombieLore and zombieLore.Toughness or "unknown"),
        tostring(zombieLore and zombieLore.Strength or "unknown"),
        loreFlag(zombieLore, "ThumpOnConstruction")))
    logRequired("Events", string.format(
        "schemaVersion=%s registered onLoad=%s onWorldSound=%s onZombieUpdate=%s onTick=%s onClientCommand=%s onServerCommand=%s onMainMenuEnter=%s onPostSave=%s onServerFinishSaving=%s onDisconnect=%s",
        tostring(LOG_SCHEMA_VERSION), tostring(eventRegistration.onLoad),
        tostring(eventRegistration.onWorldSound), tostring(eventRegistration.onZombieUpdate),
        tostring(eventRegistration.onTick), tostring(eventRegistration.onClientCommand),
        tostring(eventRegistration.onServerCommand), tostring(eventRegistration.onMainMenuEnter),
        tostring(eventRegistration.onPostSave), tostring(eventRegistration.onServerFinishSaving),
        tostring(eventRegistration.onDisconnect)))
    flushDebugLogBuffer()
end

-- ########################################################################
-- ##  SANDBOX SETTINGS
-- ########################################################################

local function onLoad()
    ensureDebugIdentity()
    if debugLogInitialized and not debugLogFailed then
        if not diagnosticsLifecycleEnded then
            writeDebugFileRaw(string.format(
                "BHZDebug sessionEnd schemaVersion=%s ts=%s runtimeId=%s worldId=%s reason=world_reload",
                tostring(LOG_SCHEMA_VERSION), getDebugTimestamp(), tostring(debugRuntimeId),
                tostring(debugWorldId)), true)
        end
        flushDebugLogBuffer()
    end
    debugWorldSerial = debugWorldSerial + 1
    debugWorldId = tostring(debugRuntimeId) .. ":world:" .. tostring(debugWorldSerial)
    configRevision = configRevision + 1
    -- Do not let the previous world's diagnostic settings emit records before
    -- this world's schema header and complete snapshot have been written.
    DEBUG_MODE = false
    DEBUG_VEHICLES = false
    BHZ.LOG_ENABLED = false
    currentLogLevel = LOG_LEVELS.NONE
    debugLogFailed = false
    debugLogFailureReported = false

    -- Reset transient MP routing and diagnostics on load.
    zombieDamageStats = {}
    zombieDamageStatsCount = 0
    serverRouteSequence = 0
    serverRoutedDamage = {}
    pendingServerRouteCommands = {}
    pendingClientDamage = {}
    processedServerDamage = {}
    pendingHealthVerification = {}
    healthVerificationSequence = 0
    hitSignalWarned = {}
    worldTickSerial = 0
    vehicleHitSequence = 0
    vehicleDamageTickByZombie = {}
    vehicleAttackByZombie = {}
    vehicleWorldSoundSerials = {}
    pendingVehicleMarkersByVehicle = {}
    pendingDelegatedThumpablePairs = {}
    clientDirectMirror.entries = {}
    structureSignalSequence = 0
    clientHitSequence = 0
    diagnosticsLifecycleEnded = false
    legacyStructureDamageWarned = false
    Tuning.constructionWarned = false
    local SandboxVars = SandboxVars
    if SandboxVars and SandboxVars.BarricadesHurtZombies then
        -- Process core damage settings
        local baseDamage = clampNumber(SandboxVars.BarricadesHurtZombies.BaseDamage, CURRENT_STRUCTURE_BASE_DAMAGE, 0, 100)
        BHZ.THUMP_DMG = baseDamage / 100
        debugPrint("BaseDamage=" .. baseDamage .. " => THUMP_DMG=" .. BHZ.THUMP_DMG .. " HP")

        -- Process vehicle base damage (separate from barricade damage)
        local vehicleBaseDamage = clampNumber(SandboxVars.BarricadesHurtZombies.VehicleBaseDamage, 5, 0, 100)
        BHZ.VEHICLE_DMG = vehicleBaseDamage / 100
        debugPrint("VehicleBaseDamage=" .. vehicleBaseDamage .. " => VEHICLE_DMG=" .. BHZ.VEHICLE_DMG .. " HP")

        -- Set up damage mode (what objects can hurt zombies)
        local mode = clampNumber(SandboxVars.BarricadesHurtZombies.DamageMode,
            Tuning.DEFAULT_DAMAGE_MODE, 1, 6)
        DAMAGE_MODE = mode
        BHZ.THUMP_FUNC = Tuning.selectThumpFunc(mode)

        local lore = SandboxVars.ZombieLore
        Tuning.toughnessScale = Tuning.computeToughnessScale(lore,
            SandboxVars.BarricadesHurtZombies.ScaleByToughness == true)
        Tuning.warnIfConstructionThumpDisabled(lore, mode)

        -- Load material multipliers with fallbacks to defaults
        MaterialDamageMultiplier.METAL = clampNumber(SandboxVars.BarricadesHurtZombies.MetalMultiplier, DEFAULT_MULTIPLIERS.METAL, 1.0, 2.0)
        MaterialDamageMultiplier.METAL_HEAVY = clampNumber(SandboxVars.BarricadesHurtZombies.MetalHeavyMultiplier, DEFAULT_MULTIPLIERS.METAL_HEAVY, 1.0, 2.0)
        MaterialDamageMultiplier.LIGHT_SPIKE = clampNumber(SandboxVars.BarricadesHurtZombies.LightSpikeMultiplier, DEFAULT_MULTIPLIERS.LIGHT_SPIKE, 1.0, 2.0)
        MaterialDamageMultiplier.HEAVY_SPIKE = clampNumber(SandboxVars.BarricadesHurtZombies.HeavySpikeMultiplier, DEFAULT_MULTIPLIERS.HEAVY_SPIKE, 1.0, 2.0)
        MaterialDamageMultiplier.REINFORCED = clampNumber(SandboxVars.BarricadesHurtZombies.ReinforcedMultiplier, DEFAULT_MULTIPLIERS.REINFORCED, 1.0, 2.0)

        -- Configure visual effects
        BHZ.BLOOD_ENABLED = SandboxVars.BarricadesHurtZombies.BloodEffects ~= false

        -- Configure debug settings
        DEBUG_MODE = SandboxVars.BarricadesHurtZombies.DebugMode or false
        DEBUG_VEHICLES = SandboxVars.BarricadesHurtZombies.VehicleDebugMode or false

        -- LogLevel enum: 1=None, 2=Error, 3=Warn, 4=Info, 5=Debug, 6=Trace
        local logLevelEnum = clampNumber(SandboxVars.BarricadesHurtZombies.LogLevel, 1, 1, 6)
        currentLogLevel = math.max(0, logLevelEnum - 1) -- enum is 1-indexed, LOG_LEVELS is 0-indexed

        -- Debug toggles keep diagnostic logs visible, but trace spam is only
        -- enabled by explicitly setting LogLevel to Trace.
        if (DEBUG_MODE or DEBUG_VEHICLES) and currentLogLevel < LOG_LEVELS.DEBUG then
            currentLogLevel = LOG_LEVELS.DEBUG
        end

        BHZ.LOG_ENABLED = currentLogLevel > LOG_LEVELS.NONE

        emitDiagnosticsSnapshot("world_load", SandboxVars.BarricadesHurtZombies,
            SandboxVars.ZombieLore)

        -- Log the configuration if debugging is enabled
        if DEBUG_MODE then
            debugPrint("BHZ Configuration loaded:")
            debugPrint(string.format("  Base Damage: %.2f (%.4f fixed HP before multipliers)", baseDamage, BHZ.THUMP_DMG))
            debugPrint(string.format("  Damage Mode: %d", mode))
            debugPrint(string.format("  Metal Multiplier: %.2fx", MaterialDamageMultiplier.METAL))
            debugPrint("  Real Hit Required: true")
            debugPrint(string.format("  Log Level: %d (%s)",
                getEffectiveLogLevelEnum(), getEffectiveLogSeverity()))
        end
    else
        -- If no sandbox settings found, use safe defaults
        debugPrint("No sandbox config => using defaults")
        BHZ.THUMP_DMG = CURRENT_STRUCTURE_BASE_DAMAGE / 100
        BHZ.VEHICLE_DMG = 0.05    -- fixed HP from the default sandbox value
        BHZ.THUMP_FUNC = Tuning.selectThumpFunc(Tuning.DEFAULT_DAMAGE_MODE)
        BHZ.BLOOD_ENABLED = true
        DAMAGE_MODE = Tuning.DEFAULT_DAMAGE_MODE
        Tuning.toughnessScale = 1.0
        DEBUG_MODE = false
        DEBUG_VEHICLES = false
        BHZ.LOG_ENABLED = false
        currentLogLevel = LOG_LEVELS.NONE

        -- Reset all multipliers to defaults
        for mat, mult in pairs(DEFAULT_MULTIPLIERS) do
            MaterialDamageMultiplier[mat] = mult
        end
    end

    debugPrint("BHZ mod settings loaded")

    -- Always print effective damage values so ordinary console.txt reports can
    -- distinguish persisted sandbox balance from hit-detection failures.
    local startupMessage = string.format(
        "[BHZ] BarricadesHurtZombies v%s | PZ=%s | BaseDamage=%.2f " ..
        "THUMP_DMG=%.4f wood=%.4fHP metal=%.4fHP@1x | VehicleBaseDamage=%.2f " ..
        "VEHICLE_DMG=%.4f | LogLevel=%s LogSeverity=%s Blood=%s Side=%s " ..
        "Mode=%s toughnessScale=%.4f",
        tostring(BHZ.VERSION), getGameVersion(), BHZ.THUMP_DMG * 100,
        BHZ.THUMP_DMG, BHZ.THUMP_DMG * Tuning.toughnessScale * MaterialDamageMultiplier.WOOD,
        BHZ.THUMP_DMG * Tuning.toughnessScale * MaterialDamageMultiplier.METAL, BHZ.VEHICLE_DMG * 100,
        BHZ.VEHICLE_DMG, tostring(getEffectiveLogLevelEnum()), getEffectiveLogSeverity(),
        tostring(BHZ.BLOOD_ENABLED),
        getDebugSideLabel(), tostring(Tuning.MODE_LABEL[DAMAGE_MODE]), Tuning.toughnessScale)
    print(startupMessage)
    BHZ.logToFile(startupMessage)
    warnIfLegacyStructureDamage()
end

local function onDedicatedServerStarted()
    -- Dedicated B42.20 servers do not trigger OnLoad. Initialize once from
    -- their server lifecycle event; listen hosts retain the normal OnLoad path.
    if isServer() and not isClient() and debugWorldSerial == 0 then
        onLoad()
    end
end

local function refreshRuntimeSandboxSettings()
    local root = SandboxVars
    local settings = root and root.BarricadesHurtZombies or nil
    if not settings then return end

    local baseDamage = clampNumber(settings.BaseDamage, CURRENT_STRUCTURE_BASE_DAMAGE, 0, 100)
    local vehicleBaseDamage = clampNumber(settings.VehicleBaseDamage, 5, 0, 100)
    local mode = clampNumber(settings.DamageMode, Tuning.DEFAULT_DAMAGE_MODE, 1, 6)
    local newToughnessScale = Tuning.computeToughnessScale(root and root.ZombieLore or nil,
        settings.ScaleByToughness == true)
    local metal = clampNumber(settings.MetalMultiplier, DEFAULT_MULTIPLIERS.METAL, 1.0, 2.0)
    local heavy = clampNumber(settings.MetalHeavyMultiplier, DEFAULT_MULTIPLIERS.METAL_HEAVY, 1.0, 2.0)
    local lightSpike = clampNumber(settings.LightSpikeMultiplier, DEFAULT_MULTIPLIERS.LIGHT_SPIKE, 1.0, 2.0)
    local heavySpike = clampNumber(settings.HeavySpikeMultiplier, DEFAULT_MULTIPLIERS.HEAVY_SPIKE, 1.0, 2.0)
    local reinforced = clampNumber(settings.ReinforcedMultiplier, DEFAULT_MULTIPLIERS.REINFORCED, 1.0, 2.0)
    local bloodEnabled = settings.BloodEffects ~= false
    local debugMode = settings.DebugMode or false
    local vehicleDebug = settings.VehicleDebugMode or false
    local logLevel = math.max(0, clampNumber(settings.LogLevel, 1, 1, 6) - 1)
    if (debugMode or vehicleDebug) and logLevel < LOG_LEVELS.DEBUG then
        logLevel = LOG_LEVELS.DEBUG
    end

    local wasLogEnabled = BHZ.LOG_ENABLED
    local changed = Tuning.toughnessScale ~= newToughnessScale
        or BHZ.THUMP_DMG ~= baseDamage / 100
        or BHZ.VEHICLE_DMG ~= vehicleBaseDamage / 100
        or DAMAGE_MODE ~= mode
        or MaterialDamageMultiplier.METAL ~= metal
        or MaterialDamageMultiplier.METAL_HEAVY ~= heavy
        or MaterialDamageMultiplier.LIGHT_SPIKE ~= lightSpike
        or MaterialDamageMultiplier.HEAVY_SPIKE ~= heavySpike
        or MaterialDamageMultiplier.REINFORCED ~= reinforced
        or BHZ.BLOOD_ENABLED ~= bloodEnabled
        or DEBUG_MODE ~= debugMode
        or DEBUG_VEHICLES ~= vehicleDebug
        or currentLogLevel ~= logLevel
    if not changed then return end

    if wasLogEnabled and logLevel == LOG_LEVELS.NONE then
        writeDebugFileRaw(string.format(
            "ts=%s [BHZCore/Session] LOGGING_DISABLED schemaVersion=%s runtimeId=%s worldId=%s configRevision=%s reason=runtime_change",
            getDebugTimestamp(), tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId),
            tostring(debugWorldId), tostring(configRevision + 1)), true)
        flushDebugLogBuffer()
    end

    BHZ.THUMP_DMG = baseDamage / 100
    BHZ.VEHICLE_DMG = vehicleBaseDamage / 100
    DAMAGE_MODE = mode
    BHZ.THUMP_FUNC = Tuning.selectThumpFunc(mode)
    Tuning.toughnessScale = newToughnessScale
    Tuning.warnIfConstructionThumpDisabled(root and root.ZombieLore or nil, mode)
    MaterialDamageMultiplier.METAL = metal
    MaterialDamageMultiplier.METAL_HEAVY = heavy
    MaterialDamageMultiplier.LIGHT_SPIKE = lightSpike
    MaterialDamageMultiplier.HEAVY_SPIKE = heavySpike
    MaterialDamageMultiplier.REINFORCED = reinforced
    BHZ.BLOOD_ENABLED = bloodEnabled
    DEBUG_MODE = debugMode
    DEBUG_VEHICLES = vehicleDebug
    currentLogLevel = logLevel
    BHZ.LOG_ENABLED = currentLogLevel > LOG_LEVELS.NONE
    configRevision = configRevision + 1

    if BHZ.LOG_ENABLED then
        emitDiagnosticsSnapshot(wasLogEnabled and "runtime_change" or "runtime_enable",
            settings, root and root.ZombieLore or nil)
    end
    warnIfLegacyStructureDamage()
end

-- ########################################################################
-- ##  DAMAGE APPLICATION (authoritative side only)
-- ########################################################################

local function removeZombieDamageStats(key)
    if zombieDamageStats[key] ~= nil then
        zombieDamageStats[key] = nil
        zombieDamageStatsCount = math.max(0, zombieDamageStatsCount - 1)
    end
end

local function pruneZombieDamageStats(forceCapacity)
    local oldestKey
    local oldestTick = math.huge
    for key, entry in pairs(zombieDamageStats) do
        local lastSeenTick = tonumber(entry.lastSeenTick) or 0
        if worldTickSerial - lastSeenTick >= DAMAGE_STATS_TTL_TICKS then
            removeZombieDamageStats(key)
        elseif lastSeenTick < oldestTick then
            oldestTick = lastSeenTick
            oldestKey = key
        end
    end
    if forceCapacity and zombieDamageStatsCount >= DAMAGE_STATS_MAX_ENTRIES and oldestKey then
        removeZombieDamageStats(oldestKey)
    end
end

local function getZombieDamageStats(zombieId)
    local key = tostring(zombieId)
    local entry = zombieDamageStats[key]
    if not entry then
        if zombieDamageStatsCount >= DAMAGE_STATS_MAX_ENTRIES then
            pruneZombieDamageStats(true)
        end
        entry = { hits = 0, computedTotal = 0, actualTotal = 0, lastSeenTick = worldTickSerial }
        zombieDamageStats[key] = entry
        zombieDamageStatsCount = zombieDamageStatsCount + 1
    end
    entry.lastSeenTick = worldTickSerial
    return entry
end

local function detailValue(detail, key, fallback)
    if detail and detail[key] ~= nil then return detail[key] end
    return fallback
end

-- Apply a specific health value directly. The caller must already be on an
-- authoritative simulation side, or be applying an idempotent server target.
-- Off-screen SP zombies can still have a deferred persistent outfit when BHZ
-- kills them. Vanilla DoZombieInventory initializes it on a server only; in SP
-- it copies the existing visuals. Materialize the assigned outfit before Kill
-- takes that inventory snapshot. Never reroll an outfit or rebuild inventory.
function BHZ.prepareOutfitForDeath(zombie)
    if isClient() or isServer() then return end
    local ok, err = pcall(function()
        if zombie:isReanimatedPlayer() or zombie:wasFakeDead()
           or zombie:isOnKillDone() or zombie:isPersistentOutfitInit() then return end
        local outfitId = zombie:getPersistentOutfitID()
        if outfitId and outfitId ~= 0 then
            zombie:dressInPersistentOutfitID(outfitId)
        end
    end)
    if not ok then
        logAt(LOG_LEVELS.WARN, "Kill", "OUTFIT_PREPARE_FAILED error=" .. tostring(err))
    end
end

local function applyHealthLocally(zombie, zombieId, oldHealth, newHealth, damage, bloodIntensity, materialType, source, showBlood, detail)
    if showBlood == nil then showBlood = true end
    if newHealth < 0 then newHealth = 0 end
    local actualRemoved = oldHealth - newHealth
    if actualRemoved < 0 then actualRemoved = 0 end

    if currentLogLevel >= LOG_LEVELS.INFO then
        BHZ.log(string.format("DMG side=%s zombie=%s hp=%.3f->%.3f dmg=%.4f mat=%s src=%s blood=%s",
            getSideLabel(), tostring(zombieId), oldHealth, newHealth, damage,
            tostring(materialType or "unknown"), source, tostring(showBlood)), "Damage")

        local tickStats = getZombieDamageStats(zombieId)
        tickStats.hits = tickStats.hits + 1
        tickStats.computedTotal = tickStats.computedTotal + damage
        tickStats.actualTotal = tickStats.actualTotal + actualRemoved

        local formula = tostring(detailValue(detail, "formula", tostring(source) .. "Damage"))
        local baseDamage = tonumber(detailValue(detail, "base", damage)) or damage
        local materialLabel = tostring(materialType or detailValue(detail, "material", "unknown"))
        local materialMult = tonumber(detailValue(detail, "materialMult", 1.0)) or 1.0
        local objectMult = detailValue(detail, "objectMultRaw", nil)
        if objectMult == nil then objectMult = detailValue(detail, "objectMult", "nil") end
        local cooldown = detailValue(detail, "cooldown", "unknown")
        local effectiveCooldown = detailValue(detail, "effectiveCooldown", "unknown")
        local timeScale = detailValue(detail, "timeScale", "1")
        local targetLabel = tostring(detailValue(detail, "target", "nil"))
        local vehicleLabel = tostring(detailValue(detail, "vehicle", "nil"))
        local partLabel = tostring(detailValue(detail, "part", "nil"))
        local eventLabel = tostring(detailValue(detail, "event", "none"))
        local baseLabel = source == "vehicle" and "vehicleBase" or "base"
        local readableFormula = formatFormula(baseLabel, baseDamage, materialLabel, materialMult,
            objectMult)

        BHZ.log(string.format(
            "TICK side=%s zombie=%s hit=%s src=%s event=%s eventCount=%s eventCountModel=%s hp %.3f -> %.3f damage=%.4f actualRemoved=%.4f computedDmg=%.4f totals removed=%.4f computed=%.4f totalRemoved=%.4f totalComputed=%.4f readableFormula=(%s) formula=%s base=%.4f material=%s materialMult=%.3f objectMult=%s oldHp=%.3f newHp=%.3f cooldown=%s effectiveCooldown=%s timeScale=%s target=[%s] vehicle=[%s] part=%s blood=%s",
            getSideLabel(), tostring(zombieId), tostring(tickStats.hits), tostring(source),
            eventLabel, tostring(detailValue(detail, "eventCount", 1)),
            tostring(detailValue(detail, "eventCountModel", "per_callback")),
            oldHealth, newHealth, damage, actualRemoved, damage, tickStats.actualTotal,
            tickStats.computedTotal, tickStats.actualTotal, tickStats.computedTotal,
            readableFormula, formula, baseDamage, materialLabel, materialMult,
            tostring(objectMult), oldHealth, newHealth, tostring(cooldown),
            tostring(effectiveCooldown), tostring(timeScale), targetLabel, vehicleLabel,
            partLabel, tostring(showBlood)), "Tick")
    end

    if newHealth <= 0 then
        BHZ.prepareOutfitForDeath(zombie)
        removeZombieDamageStats(tostring(zombieId))
        zombie:setHealth(0)
        -- This is environmental damage, not a kill by the zombie itself.
        -- Kill() is idempotent through IsoGameCharacter.isOnKillDone and must
        -- run on the server even when owner health sync reached zero first, so
        -- corpse inventory and OnZombieDead are finalized authoritatively.
        local okKill, killError = pcall(zombie.Kill, zombie, nil, BHZ.BLOOD_ENABLED)
        if not okKill then
            logAt(LOG_LEVELS.ERROR, "Kill", string.format(
                "KILL_FINALIZE_FAILED side=%s zombie=%s error=%s",
                getSideLabel(), tostring(zombieId), tostring(killError)))
        end
        if currentLogLevel >= LOG_LEVELS.DEBUG then
            BHZ.log("Killed zombie " .. tostring(zombieId) .. " (hp=" .. oldHealth .. "->0)", "Kill")
        end
    else
        zombie:setHealth(newHealth)
        if showBlood and BHZ.BLOOD_ENABLED then
            local square = zombie:getSquare()
            if square then safeAddBloodSplat(square, bloodIntensity) end
        end
    end

    local okReadback, hpReadback = pcall(zombie.getHealth, zombie)
    hpReadback = okReadback and tonumber(hpReadback) or nil
    local observedRemoved = hpReadback and math.max(0, oldHealth - hpReadback) or "unknown"
    local hitId = detailValue(detail, "hitId", "none")
    logAt(LOG_LEVELS.DEBUG, "Damage", string.format(
        "HIT_APPLY schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s clientHitSeq=%s routeSeq=%s side=%s zombie=%s eventCount=%s eventCountModel=%s hpBefore=%.4f requestedDamage=%.4f requestedTargetHp=%.4f hpReadback=%s actualRemoved=%s killed=%s",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(hitId), tostring(detailValue(detail, "signalId", "none")),
        tostring(detailValue(detail, "clientHitSeq", "none")),
        tostring(detailValue(detail, "routeSeq", "none")), getSideLabel(),
        tostring(zombieId), tostring(detailValue(detail, "eventCount", 1)),
        tostring(detailValue(detail, "eventCountModel", "per_callback")), oldHealth, damage, newHealth,
        hpReadback and string.format("%.4f", hpReadback) or "unknown",
        type(observedRemoved) == "number" and string.format("%.4f", observedRemoved)
            or tostring(observedRemoved), tostring(newHealth <= 0)))

    if hpReadback and math.abs(hpReadback - newHealth) > 0.0005 then
        logAt(LOG_LEVELS.WARN, "Damage", string.format(
            "HEALTH_WRITE_DIVERGENCE hitId=%s zombie=%s expected=%.4f observed=%.4f",
            tostring(hitId), tostring(zombieId), newHealth, hpReadback))
    end
    if currentLogLevel >= LOG_LEVELS.WARN then
        healthVerificationSequence = healthVerificationSequence + 1
        local verificationKey = tostring(hitId) .. ":" .. tostring(healthVerificationSequence)
        pendingHealthVerification[verificationKey] = {
            zombie = zombie,
            zombieId = zombieId,
            expected = hpReadback or newHealth,
            hitId = hitId,
            verifyAfterTick = worldTickSerial + 1,
            retentionAfterTick = worldTickSerial + 60,
            checkpoint = "next_tick",
        }
    end

    return hpReadback or newHealth
end

-- Apply damage directly to the zombie. Runs on SP, server-owned zombies, or
-- client-owned zombies on their owning client. For client-owned MP zombies,
-- the local health mutation is required because PZ's regular zombie sync
-- packet serializes zombie.health from the owner.
local function applyDamageLocally(zombie, zombieId, damage, bloodIntensity, materialType, source, showBlood, detail)
    local oldHealth = zombie:getHealth()
    local newHealth = oldHealth - damage
    return applyHealthLocally(zombie, zombieId, oldHealth, newHealth, damage, bloodIntensity, materialType, source, showBlood, detail)
end

-- Apply an absolute target health value. Server RPCs from client-owned zombies
-- use this to avoid order-dependent double damage: if the regular zombie sync
-- packet already applied the same health, this becomes a no-op apart from blood.
local function applyTargetHealthLocally(zombie, zombieId, targetHealth, damage, bloodIntensity, materialType, source, detail)
    local oldHealth = zombie:getHealth()
    if targetHealth > oldHealth then targetHealth = oldHealth end
    return applyHealthLocally(zombie, zombieId, oldHealth, targetHealth, damage, bloodIntensity, materialType, source, true, detail)
end

-- Dispatch damage. On a pure client, apply locally first because this client
-- owns the zombie simulation and its next normal zombie sync packet carries
-- zombie.health to the server. Then send an idempotent server command for
-- blood feedback and for server state before the next sync packet arrives.
-- On SP, dedicated server, or listen server, apply directly.
local function dispatchZombieDamage(zombie, zombieId, damage, bloodIntensity, materialType, source, detail)
    if type(damage) ~= "number" or damage <= 0 then
        logAt(LOG_LEVELS.TRACE, "Damage", string.format(
            "SKIP_ZERO_DAMAGE side=%s zombie=%s src=%s damage=%s",
            getSideLabel(), tostring(zombieId), tostring(source), tostring(damage)))
        return
    end

    detail = detail or {}
    detail.worldId = detail.worldId or debugWorldId
    detail.worldTick = detail.worldTick or worldTickSerial

    -- Server-side (dedicated or listen) and SP all apply locally
    if isServer() or not isClient() then
        applyDamageLocally(zombie, zombieId, damage, bloodIntensity, materialType, source, nil, detail)
        return
    end
    -- Pure client: forward to server via RPC
    if type(zombieId) ~= "number" or zombieId <= 0 then return end
    ensureDebugIdentity()
    clientHitSequence = clientHitSequence + 1
    detail.clientHitSeq = clientHitSequence
    detail.hitId = detail.hitId
        or (tostring(debugRuntimeId) .. ":clientHit:" .. tostring(clientHitSequence))
    local targetHealth = applyDamageLocally(zombie, zombieId, damage, bloodIntensity, materialType, source, false, detail)
    sendClientCommand("BHZ", "applyDamage", {
        id = zombieId,
        dmg = damage,
        hp = targetHealth,
        blood = bloodIntensity,
        src = source,
        mat = materialType,
        formula = detailValue(detail, "formula", nil),
        base = detailValue(detail, "base", nil),
        materialMult = detailValue(detail, "materialMult", nil),
        objectMult = detailValue(detail, "objectMult", nil),
        objectMultRaw = detailValue(detail, "objectMultRaw", nil),
        cooldown = detailValue(detail, "cooldown", nil),
        effectiveCooldown = detailValue(detail, "effectiveCooldown", nil),
        timeScale = detailValue(detail, "timeScale", nil),
        timeMultSource = detailValue(detail, "timeMultSource", nil),
        eventCount = detailValue(detail, "eventCount", nil),
        eventCountModel = detailValue(detail, "eventCountModel", nil),
        target = detailValue(detail, "target", nil),
        targetType = detailValue(detail, "targetType", nil),
        targetX = detailValue(detail, "targetX", nil),
        targetY = detailValue(detail, "targetY", nil),
        targetZ = detailValue(detail, "targetZ", nil),
        vehicle = detailValue(detail, "vehicle", nil),
        vehicleX = detailValue(detail, "vehicleX", nil),
        vehicleY = detailValue(detail, "vehicleY", nil),
        vehicleZ = detailValue(detail, "vehicleZ", nil),
        part = detailValue(detail, "part", nil),
        event = detailValue(detail, "event", nil),
        routeSeq = detailValue(detail, "routeSeq", nil),
        timeMultSource = detailValue(detail, "timeMultSource", nil),
        signalId = detailValue(detail, "signalId", nil),
        hitId = detailValue(detail, "hitId", nil),
        clientHitSeq = detailValue(detail, "clientHitSeq", nil),
        authorityFamily = detailValue(detail, "authorityFamily", nil),
        authorityDecision = detailValue(detail, "authorityDecision", nil),
        resolution = detailValue(detail, "resolution", nil),
        correlationKey = detailValue(detail, "correlationKey", nil),
        callbackTs = detailValue(detail, "callbackTs", nil),
        sourceLocal = detailValue(detail, "sourceLocal", nil),
        sourceRemote = detailValue(detail, "sourceRemote", nil),
        ownerPresent = detailValue(detail, "ownerPresent", nil),
        targetHealthObserved = detailValue(detail, "targetHealthObserved", nil),
        worldId = detailValue(detail, "worldId", debugWorldId),
        worldTick = detailValue(detail, "worldTick", worldTickSerial),
    })
    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "RPC_SEND hitId=%s clientHitSeq=%s side=%s zombie=%s targetHp=%.3f dmg=%.4f src=%s %s",
        tostring(detail.hitId), tostring(detail.clientHitSeq), getSideLabel(),
        tostring(zombieId), targetHealth, damage, source, getZombieOwnerLabel(zombie)))
end

local function getNowMs()
    return tonumber(getDebugTimestamp()) or 0
end

local function warnHitSignalUnavailable(source, status)
    local key = tostring(source) .. ":" .. tostring(status)
    if hitSignalWarned[key] then return end
    hitSignalWarned[key] = true
    logAt(LOG_LEVELS.WARN, "HitSignal", string.format(
        "HIT_SIGNAL_UNAVAILABLE src=%s status=%s action=skip_damage",
        tostring(source), tostring(status)))
end

local function getZombieId(zombie)
    if not zombie then return nil end
    local ok, id = pcall(zombie.getOnlineID, zombie)
    if ok and tonumber(id) and tonumber(id) > 0 then return tonumber(id) end
    return tostring(zombie)
end

local function getZombieOwner(zombie)
    if not zombie or not zombie.getOwner then return nil end
    local ok, owner = pcall(zombie.getOwner, zombie)
    if ok then return owner end
    return nil
end

local function getZombieOwnerPlayer(zombie)
    if not zombie or not zombie.getOwnerPlayer then return nil end
    local ok, player = pcall(zombie.getOwnerPlayer, zombie)
    if ok then return player end
    return nil
end

local function getZombieLocalFlag(zombie)
    if not zombie or not zombie.isLocal then return "unavailable" end
    local okLocal, localValue = pcall(zombie.isLocal, zombie)
    if not okLocal then return "error" end
    return localValue == true and "true" or "false"
end

local function findZombieById(zombieId)
    if type(zombieId) ~= "number" or zombieId <= 0 then return nil end
    local cell = getCell and getCell() or nil
    if not cell then return nil end
    local list = cell:getZombieList()
    if not list then return nil end
    for i = 0, list:size() - 1 do
        local zombie = list:get(i)
        if zombie and zombie:getOnlineID() == zombieId then return zombie end
    end
    return nil
end

local function targetMatchesSoundSquare(target, x, y, z)
    if not target or x == nil or y == nil or z == nil or not target.getSquare then return false end
    local okSquare, square = pcall(target.getSquare, target)
    if not okSquare or not square then return false end
    return tonumber(square:getX()) == tonumber(x)
        and tonumber(square:getY()) == tonumber(y)
        and tonumber(square:getZ()) == tonumber(z)
end

local function isStructureTarget(target)
    if not target then return false end
    return instanceof(target, "IsoThumpable")
        or instanceof(target, "IsoBarricade")
        or instanceof(target, "IsoDoor")
        or instanceof(target, "IsoWindow")
end

local function inferStructureTargetFromSoundSquare(zombie, x, y, z)
    if not isServer() or x == nil or y == nil or z == nil or not getCell then return nil end
    local okCell, cell = pcall(getCell)
    if not okCell or not cell or not cell.getGridSquare then return nil end
    local okSquare, square = pcall(cell.getGridSquare, cell,
        math.floor(tonumber(x) or 0), math.floor(tonumber(y) or 0), math.floor(tonumber(z) or 0))
    if not okSquare or not square then return nil end

    local candidates = {}
    local seen = {}
    local function inspectList(list)
        if not list then return end
        local okSize, size = pcall(list.size, list)
        if not okSize or not size then return end
        for i = 0, size - 1 do
            local okGet, object = pcall(list.get, list, i)
            if okGet and object then
                local resolved = object
                if object.getThumpableFor then
                    local okResolved, thumpable = pcall(object.getThumpableFor, object, zombie)
                    if okResolved and thumpable then resolved = thumpable end
                end
                local key = tostring(resolved)
                if isStructureTarget(resolved) and targetMatchesSoundSquare(resolved, x, y, z)
                   and not seen[key] then
                    seen[key] = true
                    local score = 1
                    if instanceof(resolved, "IsoBarricade") then score = 4
                    elseif instanceof(resolved, "IsoDoor") or instanceof(resolved, "IsoThumpable") then score = 3
                    elseif instanceof(resolved, "IsoWindow") then score = 2 end
                    candidates[#candidates + 1] = { target = resolved, score = score }
                end
            end
        end
    end

    if square.getObjects then
        local okObjects, objects = pcall(square.getObjects, square)
        if okObjects then inspectList(objects) end
    end
    if square.getSpecialObjects then
        local okSpecial, special = pcall(square.getSpecialObjects, square)
        if okSpecial then inspectList(special) end
    end
    if #candidates == 0 then return nil end
    -- A sound square is not an object identity. Do not guess between a door,
    -- window, or barricade when the server has lost the actual thump target.
    if #candidates > 1 then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "SERVER_TARGET_AMBIGUOUS zombie=%s candidates=%s sound=%s,%s,%s action=skip_damage",
            tostring(getZombieId(zombie)), tostring(#candidates), tostring(x), tostring(y), tostring(z)))
        return nil
    end
    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "SERVER_TARGET_INFERRED zombie=%s candidates=%s sound=%s,%s,%s target=[%s]",
        tostring(getZombieId(zombie)), tostring(#candidates), tostring(x), tostring(y), tostring(z),
        getTargetLabel(candidates[1].target)))
    return candidates[1].target
end

local function resolveThumpTarget(zombie, soundX, soundY, soundZ)
    if not zombie then return nil end
    local okTarget, target = pcall(zombie.getThumpTarget, zombie)
    if not okTarget then target = nil end
    local resolution = "zombie_target"
    if okTarget and target and target.getThumpableFor then
        local okResolved, resolved = pcall(target.getThumpableFor, target, zombie)
        if okResolved and resolved then
            if resolved ~= target then resolution = "redirect" end
            target = resolved
        end
    end
    if okTarget and target
       and (soundX == nil or targetMatchesSoundSquare(target, soundX, soundY, soundZ)) then
        return target, resolution
    end
    local inferred = inferStructureTargetFromSoundSquare(zombie, soundX, soundY, soundZ)
    if inferred then return inferred, "sound_square_infer" end
    if target and soundX ~= nil and isStructureTarget(target) then
        local targetX, targetY, targetZ = getTargetCoordinates(target)
        local sx, sy, sz = tonumber(soundX), tonumber(soundY), tonumber(soundZ)
        if targetX and sx and sy and sz and math.abs(targetX - sx) <= 1
           and math.abs(targetY - sy) <= 1 and targetZ == sz then
            -- A barricade can remove itself before its synchronous world sound
            -- is observed. The door/window that redirected the thump remains
            -- on the immediately adjacent square and is the only safe fallback.
            logAt(LOG_LEVELS.TRACE, "Thump", string.format(
                "ADJACENT_REDIRECT_FALLBACK zombie=%s sound=%s,%s,%s target=[%s]",
                tostring(getZombieId(zombie)), tostring(soundX), tostring(soundY),
                tostring(soundZ), getTargetLabel(target)))
            return target, "adjacent_fallback"
        end
    end
    if soundX ~= nil then return nil end
    return target, target and resolution or "missing"
end

local function readObjectDamageMultiplier(target)
    if not target or not target.getModData then return nil, false end
    local okData, modData = pcall(target.getModData, target)
    if not okData or not modData then return nil, false end
    local raw = modData.BarricadeDamageMultiplier
    if raw == nil then return nil, false end
    local multiplier = tonumber(raw)
    if not multiplier or multiplier ~= multiplier or multiplier < 0 or multiplier == math.huge then
        logAt(LOG_LEVELS.WARN, "Config", string.format(
            "INVALID_OBJECT_MULTIPLIER target=[%s] value=%s action=ignore",
            getTargetLabel(target), tostring(raw)))
        return nil, false
    end
    return math.min(multiplier, 1000.0), true
end

local function detailFromArgs(args)
    args = type(args) == "table" and args or {}
    return {
        formula = args.formula,
        base = tonumber(args.base),
        material = args.mat or args.material,
        materialMult = tonumber(args.materialMult),
        objectMult = tonumber(args.objectMult),
        objectMultRaw = args.objectMultRaw,
        cooldown = args.cooldown,
        effectiveCooldown = args.effectiveCooldown,
        timeScale = args.timeScale,
        timeMultSource = args.timeMultSource,
        eventCount = tonumber(args.eventCount),
        eventCountModel = args.eventCountModel,
        target = args.target,
        targetType = args.targetType,
        targetX = tonumber(args.targetX),
        targetY = tonumber(args.targetY),
        targetZ = tonumber(args.targetZ),
        vehicle = args.vehicle,
        vehicleX = tonumber(args.vehicleX),
        vehicleY = tonumber(args.vehicleY),
        vehicleZ = tonumber(args.vehicleZ),
        part = args.part,
        event = args.event,
        routeSeq = tonumber(args.routeSeq),
        signalId = args.signalId,
        hitId = args.hitId,
        clientHitSeq = tonumber(args.clientHitSeq),
        authorityFamily = args.authorityFamily,
        authorityDecision = args.authorityDecision,
        resolution = args.resolution,
        correlationKey = args.correlationKey,
        callbackTs = args.callbackTs,
        sourceLocal = args.sourceLocal,
        sourceRemote = args.sourceRemote,
        ownerPresent = args.ownerPresent,
        targetHealthObserved = tonumber(args.targetHealthObserved),
        worldId = args.worldId,
        worldTick = tonumber(args.worldTick),
    }
end

local function makeDamageArgs(zombieId, damage, bloodIntensity, materialType, source, detail)
    return {
        id = zombieId,
        dmg = damage,
        blood = bloodIntensity,
        src = source,
        mat = materialType,
        formula = detailValue(detail, "formula", nil),
        base = detailValue(detail, "base", nil),
        materialMult = detailValue(detail, "materialMult", nil),
        objectMult = detailValue(detail, "objectMult", nil),
        objectMultRaw = detailValue(detail, "objectMultRaw", nil),
        cooldown = detailValue(detail, "cooldown", nil),
        effectiveCooldown = detailValue(detail, "effectiveCooldown", nil),
        timeScale = detailValue(detail, "timeScale", nil),
        timeMultSource = detailValue(detail, "timeMultSource", nil),
        eventCount = detailValue(detail, "eventCount", nil),
        eventCountModel = detailValue(detail, "eventCountModel", nil),
        target = detailValue(detail, "target", nil),
        targetType = detailValue(detail, "targetType", nil),
        targetX = detailValue(detail, "targetX", nil),
        targetY = detailValue(detail, "targetY", nil),
        targetZ = detailValue(detail, "targetZ", nil),
        vehicle = detailValue(detail, "vehicle", nil),
        vehicleX = detailValue(detail, "vehicleX", nil),
        vehicleY = detailValue(detail, "vehicleY", nil),
        vehicleZ = detailValue(detail, "vehicleZ", nil),
        part = detailValue(detail, "part", nil),
        event = detailValue(detail, "event", nil),
        routeSeq = detailValue(detail, "routeSeq", nil),
        signalId = detailValue(detail, "signalId", nil),
        hitId = detailValue(detail, "hitId", nil),
        clientHitSeq = detailValue(detail, "clientHitSeq", nil),
        authorityFamily = detailValue(detail, "authorityFamily", nil),
        authorityDecision = detailValue(detail, "authorityDecision", nil),
        resolution = detailValue(detail, "resolution", nil),
        correlationKey = detailValue(detail, "correlationKey", nil),
        callbackTs = detailValue(detail, "callbackTs", nil),
        sourceLocal = detailValue(detail, "sourceLocal", nil),
        sourceRemote = detailValue(detail, "sourceRemote", nil),
        ownerPresent = detailValue(detail, "ownerPresent", nil),
        targetHealthObserved = detailValue(detail, "targetHealthObserved", nil),
        worldId = detailValue(detail, "worldId", debugWorldId),
        worldTick = detailValue(detail, "worldTick", worldTickSerial),
    }
end

local function routeDamageToOwningClient(zombie, zombieId, damage, bloodIntensity, materialType, source, detail)
    if not sendServerCommand or type(zombieId) ~= "number" or zombieId <= 0 then
        warnHitSignalUnavailable(source, "server_route_unavailable")
        return false
    end

    serverRouteSequence = serverRouteSequence + 1
    local sequence = serverRouteSequence
    detail.routeSeq = sequence
    ensureDebugIdentity()
    detail.hitId = detail.hitId or (tostring(debugRuntimeId) .. ":route:" .. tostring(sequence))
    detail.worldId = detail.worldId or debugWorldId
    detail.worldTick = detail.worldTick or worldTickSerial
    local args = makeDamageArgs(zombieId, damage, bloodIntensity, materialType, source, detail)
    local key = tostring(zombieId) .. ":" .. tostring(sequence)
    local ownerPlayer = getZombieOwnerPlayer(zombie)
    local routeBaseHealth = tonumber(zombie:getHealth()) or 0
    for _, existing in pairs(pendingServerRouteCommands) do
        if tonumber(existing.args and existing.args.id) == zombieId
           and tonumber(existing.targetHealth) ~= nil then
            routeBaseHealth = math.min(routeBaseHealth, tonumber(existing.targetHealth))
        end
    end
    local routeTargetHealth = math.max(0, routeBaseHealth - damage)
    serverRoutedDamage[key] = {
        damage = damage,
        player = nil,
        targetHealth = routeTargetHealth,
        expires = getNowMs() + ROUTED_DAMAGE_TTL_MS,
    }
    local pending = {
        zombie = zombie,
        args = args,
        expires = getNowMs() + ROUTED_DAMAGE_TTL_MS,
        lastPlayer = nil,
        lastAttemptPlayer = nil,
        nextRetryTick = worldTickSerial,
        targetHealth = routeTargetHealth,
    }
    pendingServerRouteCommands[key] = pending

    local okSend, sendError = true, nil
    if ownerPlayer then
        pending.lastAttemptPlayer = ownerPlayer
        okSend, sendError = pcall(sendServerCommand, ownerPlayer, "BHZ", "applyOwnedDamage", args)
        pending.nextRetryTick = worldTickSerial + 30
        if okSend then
            pending.lastPlayer = ownerPlayer
            serverRoutedDamage[key].player = ownerPlayer
        end
    end
    if not okSend then
        logAt(LOG_LEVELS.ERROR, "MP", string.format(
            "SERVER_ROUTE_SEND_FAILED zombie=%s seq=%s error=%s action=retry",
            tostring(zombieId), tostring(sequence), tostring(sendError)))
    end

    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "SERVER_ROUTE_%s hitId=%s zombie=%s seq=%s dmg=%.4f ownerPlayer=%s src=%s",
        ownerPlayer and (okSend and "SEND" or "RETRY_QUEUE") or "QUEUE",
        tostring(detail.hitId), tostring(zombieId), tostring(sequence), damage,
        getPlayerLabel(ownerPlayer), tostring(source)))
    return true
end

local function calculateStructureDamage(zombie, target, eventLabel)
    if DAMAGE_MODE == 3 or not target then return nil, "disabled_or_missing_target" end

    local objectMultiplier, hasObjectMultiplier = readObjectDamageMultiplier(target)
    -- Explicitly restricted modes cannot be overridden by another mod's
    -- multiplier. Keep the legacy opt-in behavior in the broader modes.
    if DAMAGE_MODE == 6 and not hasObjectMultiplier then return nil, "filtered" end
    if (DAMAGE_MODE == 4 or DAMAGE_MODE == 5 or not hasObjectMultiplier)
       and BHZ.THUMP_FUNC and not BHZ.THUMP_FUNC(target) then
        return nil, "filtered"
    end

    local canProgress, progressReason = Tuning.canStructureTakeThumpDamage(zombie, target)
    if not canProgress then return nil, progressReason end

    objectMultiplier = hasObjectMultiplier and objectMultiplier or 1.0
    local materialType = getMaterialType(target)
    local materialMultiplier = MaterialDamageMultiplier[materialType] or 1.0
    -- 42.20 emits one OnWorldSound for each counted ThumpFrame crossing. The
    -- callback itself is therefore the event unit; applying a game-time
    -- multiplier here would multiply vanilla's already-expanded event count.
    local scaledBase = BHZ.THUMP_DMG * Tuning.toughnessScale
    local damage = scaledBase * materialMultiplier * objectMultiplier
    if damage <= 0 then return nil, "zero_damage" end
    local targetX, targetY, targetZ = getTargetCoordinates(target)

    local detail = {
        formula = hasObjectMultiplier
            and "base*materialMult*objectMult"
            or "base*materialMult",
        base = scaledBase,
        rawBase = BHZ.THUMP_DMG,
        toughnessScale = Tuning.toughnessScale,
        material = materialType,
        materialMult = materialMultiplier,
        objectMult = objectMultiplier,
        objectMultRaw = hasObjectMultiplier and tostring(objectMultiplier) or "nil",
        cooldown = "none",
        effectiveCooldown = "0.0",
        timeScale = "1.00",
        timeMultSource = "B42.20ThumpFramePerCallback",
        eventCount = 1,
        eventCountModel = "per_callback",
        target = getTargetLabel(target),
        targetType = getTargetTypeName(target),
        targetX = targetX,
        targetY = targetY,
        targetZ = targetZ,
        vehicle = "nil",
        part = "nil",
        event = eventLabel,
    }
    return damage, materialMultiplier * objectMultiplier, materialType, detail
end

local function calculateVehicleDamage(zombie, vehicle, target, eventLabel, knownAttack)
    if not Tuning.vehicleDamageEnabled() or not vehicle then
        return nil, "disabled_or_missing_vehicle"
    end
    local attackPart, attackWindow
    if knownAttack then
        attackPart = knownAttack.part
        attackWindow = knownAttack.window
    else
        attackPart, attackWindow = getVehicleAttackTarget(vehicle, zombie, target)
    end
    local materialPart = attackWindow and nil or attackPart
    local materialType = getVehicleMaterialType(vehicle, materialPart)
    local materialMultiplier = MaterialDamageMultiplier[materialType] or 1.0
    local scaledBase = BHZ.VEHICLE_DMG * Tuning.toughnessScale
    local damage = scaledBase * materialMultiplier
    if damage <= 0 then return nil, "zero_damage" end
    local vehicleX, vehicleY, vehicleZ
    local okPosition, x, y, z = pcall(function()
        return vehicle:getX(), vehicle:getY(), vehicle:getZ()
    end)
    if okPosition then vehicleX, vehicleY, vehicleZ = tonumber(x), tonumber(y), tonumber(z) end

    local detail = {
        formula = "vehicleBase*materialMult",
        base = scaledBase,
        rawBase = BHZ.VEHICLE_DMG,
        toughnessScale = Tuning.toughnessScale,
        material = materialType,
        materialMult = materialMultiplier,
        objectMult = 1.0,
        objectMultRaw = "nil",
        cooldown = "none",
        effectiveCooldown = "0.0",
        timeScale = "1.00",
        timeMultSource = "AttackVehicleState",
        eventCount = 1,
        eventCountModel = "vehicle_marker",
        target = "nil",
        vehicle = getVehicleLabel(vehicle),
        vehicleX = vehicleX,
        vehicleY = vehicleY,
        vehicleZ = vehicleZ,
        part = getPartLabel(attackPart),
        event = eventLabel,
    }
    return damage, materialMultiplier, materialType, detail
end

local function logDamageCalculation(kind, zombie, zombieId, damage, detail)
    local currentHealth = zombie:getHealth()
    local materialType = tostring(detail.material or "unknown")
    local materialMultiplier = tonumber(detail.materialMult) or 1.0
    local objectMultiplier = detail.objectMultRaw ~= "nil" and detail.objectMult or nil
    local readableFormula = formatFormula(
        kind == "vehicle" and "vehicleBase" or "base",
        tonumber(detail.base) or damage, materialType, materialMultiplier,
        objectMultiplier)
    logAt(LOG_LEVELS.DEBUG, kind == "vehicle" and "Vehicle" or "Thump", string.format(
        "CALC %s side=%s zombie=%s event=%s eventCount=%s eventCountModel=%s hp=%.3f hpAfter=%.3f ticksToKill=%s damage=%.4f formula=(%s) target=[%s] vehicle=[%s] part=%s timeMult=%s timeMultSource=%s %s",
        kind, getSideLabel(), tostring(zombieId), tostring(detail.event),
        tostring(detail.eventCount or 1), tostring(detail.eventCountModel or "per_callback"), currentHealth,
        getExpectedHpAfter(currentHealth, damage), getTicksToKill(currentHealth, damage), damage,
        readableFormula, tostring(detail.target), tostring(detail.vehicle), tostring(detail.part),
        tostring(detail.timeScale), tostring(detail.timeMultSource), getZombieOwnerLabel(zombie)))
end

local function getStructureAuthorityFamily(target)
    -- In 42.20, IsoDoor queues the client hit for server processing without a
    -- local sound. IsoThumpable queues the hit *and* emits a local sound, then
    -- the authoritative server Thump emits a second sound. Lua cannot see the
    -- WorldSound `remote` origin, so delegated IsoThumpables are server-routed
    -- and require a matched server callback pair before BHZ applies once.
    if instanceof(target, "IsoDoor") or instanceof(target, "IsoThumpable") then
        return "server_routed"
    end
    return "client_direct"
end

local function isPairedDelegatedThumpable(target)
    return target ~= nil and instanceof(target, "IsoThumpable")
end

local function shouldHandleStructureWorldSound(zombie, target)
    local family = getStructureAuthorityFamily(target)
    local client = isClient()
    local server = isServer()
    if not client and not server then return "local", "singleplayer", family end
    if client and server then
        if shouldProcessZombie(zombie) then
            if family == "server_routed" and instanceof(target, "IsoThumpable")
               and getZombieOwner(zombie) ~= nil then
                return "pair_local", "listen_owned_thumpable_pair", family
            end
            return "local", "listen_authority", family
        end
        if family == "server_routed" then
            return "route", "listen_remote_server_routed", family
        end
        return nil, "listen_remote_client_direct", family
    end

    if client then
        if not shouldProcessZombie(zombie) then return nil, "skip_not_owner", family end
        if family == "server_routed" then
            return nil, "await_server", family
        end
        return "local", "owning_client_direct", family
    end

    local owner = getZombieOwner(zombie)
    if owner == nil then return "local", "server_owned", family end
    if family == "server_routed" then return "route", "delegated_server_routed", family end
    return nil, "delegated_client_direct", family
end


local function nextStructureSignalId()
    ensureDebugIdentity()
    structureSignalSequence = structureSignalSequence + 1
    return tostring(debugWorldId) .. ":structure:" .. tostring(structureSignalSequence)
end

local function getDelegatedThumpablePairKey(zombieId, soundX, soundY, soundZ)
    return string.format("%s:thumpablePair:%s:%s:%s:%s", tostring(debugWorldId),
        tostring(zombieId), tostring(soundX), tostring(soundY), tostring(soundZ))
end

local function getDelegatedThumpablePairAge(pending, now)
    return worldTickSerial - (tonumber(pending.firstTick) or worldTickSerial),
        now - (tonumber(pending.firstMs) or now)
end

local function logDelegatedThumpablePairExpired(pairKey, pending, ageTicks, ageMs)
    logAt(LOG_LEVELS.WARN, "Authority", string.format(
        "THUMPABLE_PAIR_EXPIRED schemaVersion=%s runtimeId=%s worldId=%s pairId=%s firstSignalId=%s correlationKey=%s structureCorrelationKey=%s targetToken=%s ageTicks=%s ageMs=%s action=skip_damage",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(pending.pairId), tostring(pending.firstSignalId), tostring(pairKey),
        tostring(pending.structureCorrelationKey), tostring(pending.targetToken),
        tostring(ageTicks), tostring(ageMs)))
end

local function pruneDelegatedThumpablePairBucket(pairKey, bucket, now)
    for i = #bucket, 1, -1 do
        local pending = bucket[i]
        local ageTicks, ageMs = getDelegatedThumpablePairAge(pending, now)
        if ageTicks > DELEGATED_THUMPABLE_PAIR_WINDOW_TICKS
           or ageMs > DELEGATED_THUMPABLE_PAIR_WINDOW_MS then
            table.remove(bucket, i)
            logDelegatedThumpablePairExpired(pairKey, pending, ageTicks, ageMs)
        end
    end
    if #bucket == 0 then pendingDelegatedThumpablePairs[pairKey] = nil end
end

local function takeDelegatedThumpablePair(zombieId, soundX, soundY, soundZ,
        currentTarget, secondSignalId)
    local pairKey = getDelegatedThumpablePairKey(zombieId, soundX, soundY, soundZ)
    local bucket = pendingDelegatedThumpablePairs[pairKey]
    if not bucket then return nil, pairKey, "none" end

    local now = getNowMs()
    pruneDelegatedThumpablePairBucket(pairKey, bucket, now)
    bucket = pendingDelegatedThumpablePairs[pairKey]
    if not bucket then return nil, pairKey, "none" end

    local matchIndex
    if currentTarget then
        for i = 1, #bucket do
            if bucket[i].target == currentTarget then
                matchIndex = i
                break
            end
        end
        if not matchIndex then return nil, pairKey, "different_target" end
    elseif #bucket == 1 then
        matchIndex = 1
    else
        local tokens = {}
        for i = 1, #bucket do tokens[#tokens + 1] = tostring(bucket[i].targetToken) end
        logAt(LOG_LEVELS.WARN, "Authority", string.format(
            "THUMPABLE_PAIR_AMBIGUOUS schemaVersion=%s runtimeId=%s worldId=%s secondSignalId=%s correlationKey=%s pendingCount=%s targetTokens=[%s] reason=missing_second_target action=skip_damage",
            tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
            tostring(secondSignalId), tostring(pairKey), tostring(#bucket),
            table.concat(tokens, ",")))
        return nil, pairKey, "ambiguous"
    end

    local pending = table.remove(bucket, matchIndex)
    if #bucket == 0 then pendingDelegatedThumpablePairs[pairKey] = nil end
    local ageTicks, ageMs = getDelegatedThumpablePairAge(pending, now)
    logAt(LOG_LEVELS.DEBUG, "Authority", string.format(
        "THUMPABLE_PAIR_MATCH schemaVersion=%s runtimeId=%s worldId=%s hitId=%s pairId=%s firstSignalId=%s secondSignalId=%s correlationKey=%s structureCorrelationKey=%s targetToken=%s firstTick=%s secondTick=%s ageTicks=%s ageMs=%s action=accept_pair",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(pending.pairId), tostring(pending.pairId), tostring(pending.firstSignalId),
        tostring(secondSignalId), tostring(pairKey), tostring(pending.structureCorrelationKey),
        tostring(pending.targetToken), tostring(pending.firstTick), tostring(worldTickSerial),
        tostring(ageTicks), tostring(ageMs)))
    return pending, pairKey, "matched"
end

local function queueDelegatedThumpablePair(zombieId, target, resolution, soundX, soundY, soundZ, signalId)
    local pairKey = getDelegatedThumpablePairKey(zombieId, soundX, soundY, soundZ)
    local bucket = pendingDelegatedThumpablePairs[pairKey]
    if not bucket then
        bucket = {}
        pendingDelegatedThumpablePairs[pairKey] = bucket
    end
    local pending = {
        pairId = signalId,
        firstSignalId = signalId,
        firstTick = worldTickSerial,
        firstMs = getNowMs(),
        target = target,
        resolution = resolution,
        structureCorrelationKey = getStructureCorrelationKey(zombieId, target),
        targetToken = tostring(signalId) .. ":target",
    }
    bucket[#bucket + 1] = pending
    return pairKey, pending.targetToken
end

-- Direct client structure hits emit their BHZ RPC from WorldSound.init before
-- vanilla sends the corresponding WorldSoundPacket. A destroyed barricade may
-- expose an underlying door by the time that packet reaches the server, so a
-- validated direct RPC reserves exactly one matching mirrored sound. Keys use
-- exact integer sound-square coordinates; malformed/fractional RPC coordinates
-- never create a suppression entry.
function clientDirectMirror.getKey(zombieId, soundX, soundY, soundZ)
    zombieId = tonumber(zombieId)
    soundX, soundY, soundZ = tonumber(soundX), tonumber(soundY), tonumber(soundZ)
    if not zombieId or zombieId <= 0 or zombieId ~= math.floor(zombieId)
       or not soundX or soundX ~= math.floor(soundX)
       or not soundY or soundY ~= math.floor(soundY)
       or not soundZ or soundZ ~= math.floor(soundZ) then
        return nil
    end
    return string.format("%s:clientDirectMirror:%s:%s:%s:%s",
        tostring(debugWorldId), tostring(math.floor(zombieId)),
        tostring(math.floor(soundX)), tostring(math.floor(soundY)),
        tostring(math.floor(soundZ)))
end

function clientDirectMirror.getAge(entry, now)
    return worldTickSerial - (tonumber(entry.acceptedTick) or worldTickSerial),
        now - (tonumber(entry.acceptedMs) or now)
end

function clientDirectMirror.logExpired(entry, ageTicks, ageMs, reason)
    logAt(LOG_LEVELS.WARN, "Authority", string.format(
        "CLIENT_DIRECT_MIRROR_EXPIRED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s key=%s zombie=%s sound=%s,%s,%s targetType=%s acceptedTick=%s currentTick=%s ageTicks=%s ageMs=%s reason=%s action=allow_world_sound",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(entry.hitId), tostring(entry.clientHitSeq), tostring(entry.signalId),
        tostring(entry.key), tostring(entry.zombieId), tostring(entry.soundX),
        tostring(entry.soundY), tostring(entry.soundZ), tostring(entry.targetType),
        tostring(entry.acceptedTick), tostring(worldTickSerial), tostring(ageTicks),
        tostring(ageMs), tostring(reason)))
end

function clientDirectMirror.cleanup(now)
    now = now or getNowMs()
    for i = #clientDirectMirror.entries, 1, -1 do
        local entry = clientDirectMirror.entries[i]
        local ageTicks, ageMs = clientDirectMirror.getAge(entry, now)
        if ageTicks > clientDirectMirror.windowTicks
           or ageMs > clientDirectMirror.windowMs then
            table.remove(clientDirectMirror.entries, i)
            clientDirectMirror.logExpired(entry, ageTicks, ageMs, "timeout")
        end
    end
end


function clientDirectMirror.queue(zombieId, detail)
    detail = detail or {}
    local key = clientDirectMirror.getKey(zombieId,
        detail.targetX, detail.targetY, detail.targetZ)
    if not key then return false end

    local now = getNowMs()
    clientDirectMirror.cleanup(now)
    while #clientDirectMirror.entries >= clientDirectMirror.maxEntries do
        local expired = table.remove(clientDirectMirror.entries, 1)
        local ageTicks, ageMs = clientDirectMirror.getAge(expired, now)
        clientDirectMirror.logExpired(expired, ageTicks, ageMs, "capacity")
    end

    local entry = {
        key = key,
        zombieId = zombieId,
        soundX = math.floor(tonumber(detail.targetX)),
        soundY = math.floor(tonumber(detail.targetY)),
        soundZ = math.floor(tonumber(detail.targetZ)),
        hitId = detail.hitId,
        clientHitSeq = detail.clientHitSeq,
        signalId = detail.signalId,
        targetType = detail.targetType,
        acceptedTick = worldTickSerial,
        acceptedMs = now,
    }
    clientDirectMirror.entries[#clientDirectMirror.entries + 1] = entry
    logAt(LOG_LEVELS.DEBUG, "Authority", string.format(
        "CLIENT_DIRECT_MIRROR_EXPECTED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s key=%s zombie=%s sound=%s,%s,%s targetType=%s acceptedTick=%s action=await_world_sound",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(entry.hitId), tostring(entry.clientHitSeq), tostring(entry.signalId),
        tostring(entry.key), tostring(entry.zombieId), tostring(entry.soundX),
        tostring(entry.soundY), tostring(entry.soundZ), tostring(entry.targetType),
        tostring(entry.acceptedTick)))
    return true
end

function clientDirectMirror.take(zombieId, soundX, soundY, soundZ, mirrorSignalId)
    if not isServer() then return nil end
    local key = clientDirectMirror.getKey(zombieId, soundX, soundY, soundZ)
    if not key then return nil end
    local now = getNowMs()
    clientDirectMirror.cleanup(now)
    for i = 1, #clientDirectMirror.entries do
        local entry = clientDirectMirror.entries[i]
        if entry.key == key then
            table.remove(clientDirectMirror.entries, i)
            local ageTicks, ageMs = clientDirectMirror.getAge(entry, now)
            logAt(LOG_LEVELS.DEBUG, "Authority", string.format(
                "CLIENT_DIRECT_MIRROR_SUPPRESSED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s mirrorSignalId=%s key=%s zombie=%s sound=%s,%s,%s targetType=%s acceptedTick=%s currentTick=%s ageTicks=%s ageMs=%s action=skip_world_sound",
                tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
                tostring(entry.hitId), tostring(entry.clientHitSeq), tostring(entry.signalId),
                tostring(mirrorSignalId), tostring(entry.key), tostring(entry.zombieId),
                tostring(entry.soundX), tostring(entry.soundY), tostring(entry.soundZ),
                tostring(entry.targetType), tostring(entry.acceptedTick),
                tostring(worldTickSerial), tostring(ageTicks), tostring(ageMs)))
            return entry
        end
    end
    return nil
end

local function getStructureSignalOrigin(zombie)
    if isClient() and isServer() then return "listen_world_sound_unclassified" end
    if isServer() and getZombieOwner(zombie) ~= nil then return "server_observed_world_sound" end
    if isClient() and not isServer() then return "client_world_sound" end
    return "local_world_sound"
end

local function logStructureSignal(level, signalId, zombie, zombieId, stateName,
    soundX, soundY, soundZ, target, resolution, family, decision, reason)
    local origin = getStructureSignalOrigin(zombie)
    local eventName = origin == "server_observed_world_sound" and "WorldSoundServerObserved"
        or (stateName == "ThumpState" and "WorldSoundThumpState" or "WorldSoundObserved")
    local ownerPresent = getZombieOwner(zombie) ~= nil and "true" or "false"
    local targetHealth = getTargetHealthObserved(target)
    local correlationKey = getStructureCorrelationKey(zombieId, target)
    logAt(level, "Authority", string.format(
        "STRUCTURE_SIGNAL schemaVersion=%s runtimeId=%s signalId=%s callbackTs=%s worldId=%s worldTick=%s side=%s origin=%s event=%s zombie=%s state=%s sound=%s,%s,%s family=%s decision=%s reason=%s resolution=%s correlationKey=%s sourceLocal=%s sourceRemote=unavailable ownerPresent=%s targetHealthObserved=%s target=[%s] %s",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(signalId), getDebugTimestamp(),
        tostring(debugWorldId), tostring(worldTickSerial), getSideLabel(), origin, eventName,
        tostring(zombieId), tostring(stateName), tostring(soundX), tostring(soundY),
        tostring(soundZ), tostring(family or "unknown"), tostring(decision),
        tostring(reason), tostring(resolution or "unknown"), correlationKey,
        getZombieLocalFlag(zombie), ownerPresent, tostring(targetHealth), getTargetLabel(target),
        getZombieOwnerLabel(zombie)))
end

local function handleStructureWorldSound(zombie, soundX, soundY, soundZ)
    local signalId = nextStructureSignalId()
    local zombieId = getZombieId(zombie)
    local stateName = zombie:getCurrentStateName()
    -- Consume a validated client-direct mirror before inspecting life/state or
    -- resolving the structure. The direct hit may have killed the zombie or
    -- destroyed a barricade and exposed a server-routed object in this square.
    if clientDirectMirror.take(zombieId, soundX, soundY, soundZ, signalId) then
        return
    end
    if not zombie:isAlive() or zombie:getHealth() <= 0 then
        logStructureSignal(LOG_LEVELS.TRACE, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, nil, "none", "unknown", "skip_dead", "dead")
        return
    end
    -- Resolve the current target before consuming a pending pair. A live second
    -- callback may only match the same object reference; a different structure
    -- on the same square starts its own pair. If vanilla destroyed the first
    -- target, a nil second target may use the stored target only when exactly
    -- one pending entry exists for this zombie/sound square.
    local target, resolution = resolveThumpTarget(zombie, soundX, soundY, soundZ)
    local pairedEntry, pairKey, pairStatus
    if isServer() then
        pairedEntry, pairKey, pairStatus = takeDelegatedThumpablePair(
            zombieId, soundX, soundY, soundZ, target, signalId)
    end
    if pairedEntry then
        target = pairedEntry.target
        resolution = target and "paired_first_target" or pairedEntry.resolution
    elseif pairStatus == "ambiguous" and not target then
        logStructureSignal(LOG_LEVELS.WARN, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, nil, resolution, "server_routed",
            "skip_ambiguous_pair", "delegated_thumpable_pair_ambiguous")
        return
    end
    if not target or instanceof(target, "BaseVehicle") then
        logStructureSignal(LOG_LEVELS.TRACE, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, target, resolution, "unknown", "skip_missing_target",
            target and "vehicle_target" or "missing_target")
        return
    end
    local serverPacketHit = isServer() and getZombieOwner(zombie) ~= nil
    if stateName ~= "ThumpState" and not serverPacketHit and not pairedEntry then
        logStructureSignal(LOG_LEVELS.TRACE, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, target, resolution, getStructureAuthorityFamily(target),
            "skip_wrong_state", "not_thump_state")
        return
    end

    local handling, handlingReason, authorityFamily = shouldHandleStructureWorldSound(zombie, target)
    if not handling then
        local decision = (handlingReason == "delegated_client_direct"
                or handlingReason == "listen_remote_client_direct") and "skip_client_mirror"
            or (handlingReason == "await_server" and "await_server" or "skip_not_owner")
        logStructureSignal(LOG_LEVELS.DEBUG, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, target, resolution, authorityFamily, decision,
            handlingReason)
        return
    end
    if (handling == "route" or handling == "pair_local")
       and isPairedDelegatedThumpable(target) and not pairedEntry then
        local targetToken
        pairKey, targetToken = queueDelegatedThumpablePair(
            zombieId, target, resolution, soundX, soundY, soundZ, signalId)
        logStructureSignal(LOG_LEVELS.DEBUG, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, target, resolution, authorityFamily,
            "await_pair", "delegated_thumpable_pair_first")
        logAt(LOG_LEVELS.DEBUG, "Authority", string.format(
            "THUMPABLE_PAIR_WAIT schemaVersion=%s runtimeId=%s worldId=%s pairId=%s firstSignalId=%s correlationKey=%s structureCorrelationKey=%s targetToken=%s firstTick=%s action=await_pair",
            tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
            tostring(signalId), tostring(signalId), tostring(pairKey),
            getStructureCorrelationKey(zombieId, target), tostring(targetToken),
            tostring(worldTickSerial)))
        return
    end
    if pairedEntry then handlingReason = "delegated_thumpable_pair_complete" end
    local eventLabel = stateName == "ThumpState"
        and "WorldSoundThumpState" or "WorldSoundServerObserved"
    local damage, bloodIntensity, materialType, detailOrReason =
        calculateStructureDamage(zombie, target, eventLabel)
    if not damage then
        logStructureSignal(LOG_LEVELS.TRACE, signalId, zombie, zombieId, stateName,
            soundX, soundY, soundZ, target, resolution, authorityFamily,
            "skip_filtered", detailOrReason)
        return
    end

    local detail = detailOrReason
    detail.signalId = signalId
    detail.hitId = pairedEntry and pairedEntry.pairId or signalId
    detail.authorityFamily = authorityFamily
    detail.authorityDecision = handling == "route" and "route_owner" or "apply_local"
    detail.resolution = resolution
    detail.correlationKey = getStructureCorrelationKey(zombieId, target)
    detail.callbackTs = getDebugTimestamp()
    detail.sourceLocal = getZombieLocalFlag(zombie)
    detail.sourceRemote = "unavailable"
    detail.ownerPresent = getZombieOwner(zombie) ~= nil and "true" or "false"
    detail.targetHealthObserved = getTargetHealthObserved(target)
    logStructureSignal(LOG_LEVELS.DEBUG, signalId, zombie, zombieId, stateName,
        soundX, soundY, soundZ, target, resolution, authorityFamily,
        detail.authorityDecision, handlingReason)
    logDamageCalculation("thump", zombie, zombieId, damage, detail)
    if handling == "route" then
        if authorityFamily ~= "server_routed" then
            logAt(LOG_LEVELS.WARN, "Authority", string.format(
                "AUTHORITY_INVARIANT signalId=%s family=%s decision=route_owner action=blocked",
                tostring(signalId), tostring(authorityFamily)))
            return
        end
        routeDamageToOwningClient(zombie, zombieId, damage, bloodIntensity, materialType, "thump", detail)
    else
        dispatchZombieDamage(zombie, zombieId, damage, bloodIntensity, materialType, "thump", detail)
    end
end

local function getVehicleTarget(zombie)
    local target = zombie:getTarget()
    if not target or not instanceof(target, "IsoGameCharacter") then return nil, nil end
    local vehicle = target:getVehicle()
    return target, vehicle
end

local function getVehicleKey(vehicle)
    return tostring(vehicle)
end

local function readVehicleMetricValue(metric)
    if not metric or not metric.object then return nil end
    if metric.kind == "window" then
        local ok, value = pcall(metric.object.getHealth, metric.object)
        return ok and tonumber(value) or nil
    end
    local ok, value = pcall(metric.object.getCondition, metric.object)
    return ok and tonumber(value) or nil
end

local function getVehicleHitMetric(vehicle, part, window)
    local vehicleKey = getVehicleKey(vehicle)
    local partLabel = getPartLabel(part)
    local metric
    if window then
        metric = {
            key = vehicleKey .. ":window:" .. partLabel,
            kind = "window",
            object = window,
            part = part,
            window = window,
            partLabel = partLabel,
        }
    elseif part then
        metric = {
            key = vehicleKey .. ":part:" .. partLabel,
            kind = "part",
            object = part,
            part = part,
            window = nil,
            partLabel = partLabel,
        }
    else
        return nil
    end
    metric.value = readVehicleMetricValue(metric)
    return metric.value and metric or nil
end

local function readVehicleHitMarker(zombie)
    if not zombie or not zombie.getBumpFallType then
        return false, nil, "missing_getBumpFallType"
    end
    local ok, value = pcall(zombie.getBumpFallType, zombie)
    if not ok then return false, nil, "getBumpFallType_error:" .. tostring(value) end
    return value == VEHICLE_HIT_MARKER, value, "ok"
end

local function restoreVehicleHitMarker(zombie, value)
    if not zombie or not zombie.setBumpFallType then return false end
    local ok, restoreError = pcall(zombie.setBumpFallType, zombie, value)
    if not ok then
        logAt(LOG_LEVELS.ERROR, "Vehicle", string.format(
            "VEHICLE_MARKER_RESTORE_FAILED zombie=%s value=%s error=%s",
            tostring(getZombieId(zombie)), tostring(value), tostring(restoreError)))
    end
    return ok
end

local function nextVehicleHitId()
    ensureDebugIdentity()
    vehicleHitSequence = vehicleHitSequence + 1
    return tostring(debugWorldId) .. ":vehicle:" .. tostring(vehicleHitSequence)
end

local function formatVehicleMetric(value)
    value = tonumber(value)
    return value and string.format("%.3f", value) or "n/a"
end

local function logVehicleMarkerRejected(candidate, markerSerial, soundSerial, reason)
    logAt(LOG_LEVELS.WARN, "Vehicle", string.format(
        "VEHICLE_MARKER_REJECTED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s side=%s zombie=%s vehicle=[%s] markerTick=%s soundTick=%s reason=%s action=skip_damage",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId),
        tostring(candidate and candidate.worldId or debugWorldId),
        tostring(candidate and candidate.hitId), tostring(candidate and candidate.signalId),
        getSideLabel(), tostring(candidate and candidate.zombieId),
        getVehicleLabel(candidate and candidate.vehicle), tostring(markerSerial),
        tostring(soundSerial), tostring(reason)))
end

local function applyVehicleDamageForCandidate(candidate, eventLabel, observedHit,
        markerSerial, soundSerial)
    local zombie = candidate.zombie
    if not candidate.hitId then
        warnHitSignalUnavailable("vehicleMarker", "marker_identity_missing")
        return false
    end
    if not zombie or not zombie:isAlive() or zombie:getHealth() <= 0 then
        logVehicleMarkerRejected(candidate, markerSerial, soundSerial, "zombie_unavailable")
        return false
    end
    local zombieId = getZombieId(zombie)
    local eventKey = tostring(zombieId)
    if vehicleDamageTickByZombie[eventKey] == worldTickSerial then
        logVehicleMarkerRejected(candidate, markerSerial, soundSerial,
            "already_applied_this_tick")
        return false
    end

    local damage, bloodIntensity, materialType, detailOrReason =
        calculateVehicleDamage(zombie, candidate.vehicle, candidate.target, eventLabel, candidate)
    if not damage then
        logVehicleMarkerRejected(candidate, markerSerial, soundSerial,
            "damage_unavailable:" .. tostring(detailOrReason))
        return false
    end
    vehicleDamageTickByZombie[eventKey] = worldTickSerial
    local detail = detailOrReason
    detail.hitId = candidate.hitId
    detail.signalId = candidate.signalId or candidate.hitId
    detail.worldId = candidate.worldId or debugWorldId
    detail.worldTick = worldTickSerial
    if observedHit then
        detail.part = observedHit.partLabel or detail.part
        detail.metricKind = observedHit.metricKind
        detail.metricDelta = observedHit.delta
        detail.attribution = observedHit.observation
    end
    local lag = tonumber(soundSerial) - tonumber(markerSerial)
    logAt(LOG_LEVELS.DEBUG, "Vehicle", string.format(
        "VEHICLE_MARKER_HIT schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s side=%s zombie=%s signal=AnimSetMarker+WorldSound vehicle=[%s] part=%s metric=%s value=%s->%s delta=%s marker=BumpFallType:%s markerTick=%s soundTick=%s lagTicks=%s action=apply",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(detail.worldId),
        tostring(detail.hitId), tostring(detail.signalId), getSideLabel(), tostring(zombieId),
        getVehicleLabel(candidate.vehicle), tostring(observedHit and observedHit.partLabel),
        tostring(observedHit and observedHit.metricKind),
        formatVehicleMetric(observedHit and observedHit.previous),
        formatVehicleMetric(observedHit and observedHit.current),
        formatVehicleMetric(observedHit and observedHit.delta), VEHICLE_HIT_MARKER,
        tostring(markerSerial), tostring(soundSerial), tostring(lag)))
    logDamageCalculation("vehicle", zombie, zombieId, damage, detail)
    dispatchZombieDamage(zombie, zombieId, damage, bloodIntensity, materialType, "vehicle", detail)
    return true
end

local function makeVehicleCandidate(zombie, previousBumpFallType)
    local target, targetVehicle = getVehicleTarget(zombie)
    if not targetVehicle then return nil end
    local part, window = getVehicleAttackTarget(targetVehicle, zombie, target)
    local metric
    if part or window then
        metric = getVehicleHitMetric(targetVehicle, part, window)
    end
    return {
        zombie = zombie,
        zombieId = getZombieId(zombie),
        target = target,
        vehicle = targetVehicle,
        part = part,
        window = window,
        metric = metric,
        previousBumpFallType = previousBumpFallType,
        lastSeenSerial = worldTickSerial,
    }
end

local function observeVehicleMetric(candidate)
    local metric = candidate and candidate.metric or nil
    local observation = {
        delta = nil,
        metricKind = metric and metric.kind or "none",
        partLabel = metric and metric.partLabel or getPartLabel(candidate and candidate.part or nil),
        observation = "AnimSetMarker+WorldSound",
        previous = metric and tonumber(metric.value) or nil,
        current = metric and tonumber(readVehicleMetricValue(metric)) or nil,
    }
    if observation.previous and observation.current then
        observation.delta = math.max(observation.previous - observation.current, 0)
    end
    return observation
end

local function applyConfirmedVehicleMarker(candidate, markerSerial, soundSerial)
    if not candidate or not candidate.vehicle then return false end
    local observedHit = observeVehicleMetric(candidate)
    return applyVehicleDamageForCandidate(
        candidate, "VehicleAnimSetMarker+WorldSound", observedHit, markerSerial, soundSerial)
end

local function vehicleSignalsMatch(markerSerial, soundSerial)
    markerSerial = tonumber(markerSerial)
    soundSerial = tonumber(soundSerial)
    return markerSerial ~= nil and soundSerial ~= nil
        and math.abs(soundSerial - markerSerial) <= VEHICLE_SOUND_WINDOW_TICKS
end

local function queueVehicleMarkerHit(zombie, candidate)
    local hitId = nextVehicleHitId()
    if not candidate or not candidate.vehicle then
        logAt(LOG_LEVELS.WARN, "HitSignal", string.format(
            "HIT_SIGNAL_UNAVAILABLE schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s src=vehicleMarker zombie=%s status=missing_vehicle_candidate tick=%s action=skip_damage",
            tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
            tostring(hitId), tostring(hitId), tostring(getZombieId(zombie)),
            tostring(worldTickSerial)))
        return false
    end

    candidate.hitId = hitId
    candidate.signalId = hitId
    candidate.worldId = debugWorldId
    local markerSerial = worldTickSerial
    local soundSerial = vehicleWorldSoundSerials[candidate.vehicle]
    if vehicleSignalsMatch(markerSerial, soundSerial) then
        return applyConfirmedVehicleMarker(candidate, markerSerial, soundSerial)
    end

    local bucket = pendingVehicleMarkersByVehicle[candidate.vehicle]
    if not bucket then
        bucket = {}
        pendingVehicleMarkersByVehicle[candidate.vehicle] = bucket
    end
    local superseded = bucket[zombie]
    if superseded then
        logAt(LOG_LEVELS.WARN, "Vehicle", string.format(
            "VEHICLE_MARKER_SUPERSEDED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s replacementHitId=%s side=%s zombie=%s vehicle=[%s] markerTick=%s replacementMarkerTick=%s reason=new_marker_same_zombie action=skip_damage",
            tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId),
            tostring(superseded.worldId or debugWorldId), tostring(superseded.hitId),
            tostring(superseded.signalId), tostring(hitId), getSideLabel(),
            tostring(candidate.zombieId), getVehicleLabel(candidate.vehicle),
            tostring(superseded.markerSerial), tostring(markerSerial)))
    end
    bucket[zombie] = {
        candidate = candidate,
        markerSerial = markerSerial,
        hitId = hitId,
        signalId = hitId,
        worldId = debugWorldId,
    }
    logAt(LOG_LEVELS.DEBUG, "Vehicle", string.format(
        "VEHICLE_MARKER_QUEUED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s side=%s zombie=%s vehicle=[%s] part=%s markerTick=%s lastSoundTick=%s action=await_world_sound",
        tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
        tostring(hitId), tostring(hitId), getSideLabel(), tostring(candidate.zombieId),
        getVehicleLabel(candidate.vehicle), getPartLabel(candidate.part),
        tostring(markerSerial), tostring(soundSerial)))
    return true
end

-- The B42.20 attack-vehicle AnimSet marks the exact zombie's ThumpFrame. The
-- BaseVehicle world sound independently confirms that vanilla processed one or
-- more vehicle thumps in the same simulation tick. One batched sound may confirm
-- several individually marked zombies, but never an unmarked nearby attacker.
local function onZombieUpdate(zombie)
    if not zombie or not zombie:isAlive() or zombie:getHealth() <= 0 then return end

    -- IsoZombie.toString() includes mutable StateFlags in B42.20. Use the
    -- Java object itself so a state-flag change cannot detach the hit marker
    -- from the attack candidate captured for this exact zombie.
    local candidateKey = zombie
    local previousCandidate = vehicleAttackByZombie[candidateKey]
    local stateName = zombie:getCurrentStateName()
    if stateName ~= "AttackVehicleState" and not previousCandidate then return end

    if not shouldProcessZombie(zombie) then
        -- Remote animation nodes can still write the marker. Never retain it
        -- until a later ownership transfer, where it could look authoritative.
        local remoteMarked = readVehicleHitMarker(zombie)
        if remoteMarked then restoreVehicleHitMarker(zombie, nil) end
        vehicleAttackByZombie[candidateKey] = nil
        return
    end

    local marked, markerValue, markerStatus = readVehicleHitMarker(zombie)
    local restoredMarkerValue = markerValue
    if marked then
        restoredMarkerValue = previousCandidate and previousCandidate.previousBumpFallType or nil
        restoreVehicleHitMarker(zombie, restoredMarkerValue)
        if Tuning.vehicleDamageEnabled() then
            local markerCandidate = previousCandidate
            if not markerCandidate and stateName == "AttackVehicleState" then
                markerCandidate = makeVehicleCandidate(zombie, restoredMarkerValue)
            end
            queueVehicleMarkerHit(zombie, markerCandidate)
        else
            logAt(LOG_LEVELS.DEBUG, "Vehicle", string.format(
                "SKIP_VEHICLE_MARKER zombie=%s reason=damage_mode_disabled",
                tostring(getZombieId(zombie))))
        end
    elseif markerStatus ~= "ok" then
        warnHitSignalUnavailable("vehicleMarker", markerStatus)
    end

    if not Tuning.vehicleDamageEnabled() or stateName ~= "AttackVehicleState" then
        vehicleAttackByZombie[candidateKey] = nil
        return
    end
    if not zombie:isAlive() or zombie:getHealth() <= 0 then
        vehicleAttackByZombie[candidateKey] = nil
        return
    end

    local candidate = makeVehicleCandidate(zombie, restoredMarkerValue)
    if not candidate then
        vehicleAttackByZombie[candidateKey] = nil
        logAt(LOG_LEVELS.TRACE, "Vehicle", string.format(
            "SKIP_VEHICLE_CANDIDATE zombie=%s reason=missing_target_vehicle",
            tostring(getZombieId(zombie))))
        return
    end
    vehicleAttackByZombie[candidateKey] = candidate
end

local function handleVehicleWorldSound(vehicle)
    if not Tuning.vehicleDamageEnabled() then return end
    vehicleWorldSoundSerials[vehicle] = worldTickSerial
    local bucket = pendingVehicleMarkersByVehicle[vehicle]
    local confirmed = {}
    local pendingCount = 0
    if bucket then
        for zombieKey, entry in pairs(bucket) do
            pendingCount = pendingCount + 1
            if vehicleSignalsMatch(entry.markerSerial, worldTickSerial) then
                confirmed[#confirmed + 1] = entry
                bucket[zombieKey] = nil
            end
        end
        if not tableHasEntries(bucket) then pendingVehicleMarkersByVehicle[vehicle] = nil end
    end
    logAt(LOG_LEVELS.DEBUG, "Vehicle", string.format(
        "VEHICLE_WORLD_SOUND side=%s vehicle=[%s] tick=%s pendingMarkers=%s confirmedMarkers=%s",
        getSideLabel(), getVehicleLabel(vehicle), tostring(worldTickSerial),
        tostring(pendingCount), tostring(#confirmed)))
    for i = 1, #confirmed do
        local entry = confirmed[i]
        applyConfirmedVehicleMarker(entry.candidate, entry.markerSerial, worldTickSerial)
    end
end

local function cleanupVehicleHitTracking()
    for vehicle, bucket in pairs(pendingVehicleMarkersByVehicle) do
        for zombieKey, entry in pairs(bucket) do
            if worldTickSerial - (tonumber(entry.markerSerial) or 0) > VEHICLE_SOUND_WINDOW_TICKS then
                logAt(LOG_LEVELS.DEBUG, "Vehicle", string.format(
                    "VEHICLE_MARKER_EXPIRED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s side=%s zombie=%s vehicle=[%s] markerTick=%s currentTick=%s reason=no_matching_world_sound action=skip_damage",
                    tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId),
                    tostring(entry.worldId or debugWorldId), tostring(entry.hitId),
                    tostring(entry.signalId), getSideLabel(),
                    tostring(entry.candidate and entry.candidate.zombieId),
                    getVehicleLabel(vehicle), tostring(entry.markerSerial),
                    tostring(worldTickSerial)))
                bucket[zombieKey] = nil
            end
        end
        if not tableHasEntries(bucket) then pendingVehicleMarkersByVehicle[vehicle] = nil end
    end

    if worldTickSerial % 600 ~= 0 then return end
    for candidateKey, candidate in pairs(vehicleAttackByZombie) do
        if worldTickSerial - (candidate.lastSeenSerial or 0) > 600 then
            vehicleAttackByZombie[candidateKey] = nil
        end
    end
    for vehicle, serial in pairs(vehicleWorldSoundSerials) do
        if worldTickSerial - serial > 600 then
            vehicleWorldSoundSerials[vehicle] = nil
        end
    end
end

local function cleanupDelegatedThumpablePairs(now)
    for pairKey, bucket in pairs(pendingDelegatedThumpablePairs) do
        pruneDelegatedThumpablePairBucket(pairKey, bucket, now)
    end
end

local function onWorldSound(x, y, z, radius, volume, source)
    -- IsoObject.Thump emits 40/40 before its bendable-fence damage check and
    -- 20/20 afterwards. Counting both would damage the zombie twice per hit.
    if not source or tonumber(radius) ~= 20 or tonumber(volume) ~= 20 then return end
    -- Apply a menu change to the very next counted hit, without waiting for
    -- the periodic diagnostic/settings refresh while the zombie keeps attacking.
    refreshRuntimeSandboxSettings()
    if instanceof(source, "IsoZombie") then
        handleStructureWorldSound(source, x, y, z)
    elseif instanceof(source, "BaseVehicle") then
        handleVehicleWorldSound(source)
    end
end

local function tryApplyOwnedDamage(args)
    if not isClient() or type(args) ~= "table" then return false, "not_client_or_bad_args" end
    local zombieId = tonumber(args.id)
    local routeSeq = tonumber(args.routeSeq)
    if not zombieId or zombieId <= 0 or not routeSeq then return false, "bad_identity" end
    local key = tostring(zombieId) .. ":" .. tostring(routeSeq)
    if processedServerDamage[key] then return true, "already_processed" end

    local zombie = findZombieById(zombieId)
    if not zombie then return false, "zombie_not_found" end
    if not zombie:isAlive() or zombie:getHealth() <= 0 then return true, "zombie_dead" end
    local owner = getZombieOwner(zombie)
    local ownerPlayer = getZombieOwnerPlayer(zombie)
    if owner == nil then return true, "server_authority_returned" end
    if not ownerPlayer then return false, "owner_player_unavailable" end
    if not isLocalPlayerObject(ownerPlayer) then return true, "owner_changed" end
    if not shouldProcessZombie(zombie) then return false, "not_owner_yet" end

    local damage = tonumber(args.dmg)
    if not damage or damage <= 0 then return true, "bad_damage" end
    local detail = detailFromArgs(args)
    processedServerDamage[key] = getNowMs()
    dispatchZombieDamage(zombie, zombieId, damage, tonumber(args.blood) or 1,
        args.mat or "unknown", args.src or "thump", detail)
    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "SERVER_ROUTE_APPLY hitId=%s zombie=%s seq=%s dmg=%.4f %s",
        tostring(detail.hitId), tostring(zombieId), tostring(routeSeq), damage,
        getZombieOwnerLabel(zombie)))
    return true, "applied"
end

local function onServerCommand(module, command, args)
    if module ~= "BHZ" or command ~= "applyOwnedDamage" then return end
    local applied, reason = tryApplyOwnedDamage(args)
    if applied then return end
    if type(args) ~= "table" or not args.id or not args.routeSeq then return end
    local key = tostring(args.id) .. ":" .. tostring(args.routeSeq)
    args.expires = getNowMs() + ROUTED_DAMAGE_TTL_MS
    pendingClientDamage[key] = args
    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "SERVER_ROUTE_QUEUE hitId=%s zombie=%s seq=%s reason=%s",
        tostring(args.hitId), tostring(args.id), tostring(args.routeSeq), tostring(reason)))
end

local function onTick()
    -- Vehicle marker correlation remains frame-local. Structure callbacks are
    -- not deduplicated: each 42.20 OnWorldSound represents one counted event.
    vehicleDamageTickByZombie = {}
    worldTickSerial = worldTickSerial + 1
    local now = getNowMs()
    cleanupVehicleHitTracking()
    cleanupDelegatedThumpablePairs(now)
    clientDirectMirror.cleanup(now)
    if worldTickSerial % DEBUG_LOG_FLUSH_INTERVAL_TICKS == 0 then
        refreshRuntimeSandboxSettings()
        if BHZ.LOG_ENABLED then flushDebugLogBuffer() end
    end
    if worldTickSerial % DAMAGE_STATS_CLEANUP_INTERVAL_TICKS == 0 then
        pruneZombieDamageStats(false)
    end

    for key, pending in pairs(pendingHealthVerification) do
        if worldTickSerial >= (tonumber(pending.verifyAfterTick) or 0) then
            local okHealth, observed = pcall(pending.zombie.getHealth, pending.zombie)
            observed = okHealth and tonumber(observed) or nil
            local expected = tonumber(pending.expected)
            local status = "unavailable"
            if observed and expected then
                if observed > expected + 0.0005 then
                    status = "restored"
                    logAt(LOG_LEVELS.WARN, "Damage", string.format(
                        "HEALTH_VERIFY_DIVERGENCE hitId=%s zombie=%s checkpoint=%s expected=%.4f observed=%.4f status=%s",
                        tostring(pending.hitId), tostring(pending.zombieId),
                        tostring(pending.checkpoint), expected, observed, status))
                elseif observed < expected - 0.0005 then
                    status = "lower_than_expected"
                else
                    status = "matched"
                end
            end
            logAt(LOG_LEVELS.DEBUG, "Damage", string.format(
                "HEALTH_VERIFY hitId=%s zombie=%s checkpoint=%s expected=%s observed=%s status=%s",
                tostring(pending.hitId), tostring(pending.zombieId),
                tostring(pending.checkpoint), tostring(expected), tostring(observed), status))
            if pending.checkpoint == "next_tick" then
                pending.checkpoint = "retention"
                pending.verifyAfterTick = pending.retentionAfterTick or (worldTickSerial + 60)
            else
                pendingHealthVerification[key] = nil
            end
        end
    end

    for key, args in pairs(pendingClientDamage) do
        if now > (tonumber(args.expires) or 0) then
            pendingClientDamage[key] = nil
            logAt(LOG_LEVELS.WARN, "MP", "SERVER_ROUTE_EXPIRED key=" .. tostring(key))
        else
            local applied = tryApplyOwnedDamage(args)
            if applied then pendingClientDamage[key] = nil end
        end
    end

    for key, pending in pairs(pendingServerRouteCommands) do
        local zombie = pending.zombie
        if now > (tonumber(pending.expires) or 0) or not zombie then
            pendingServerRouteCommands[key] = nil
            serverRoutedDamage[key] = nil
            logAt(LOG_LEVELS.WARN, "MP", "SERVER_ROUTE_COMMAND_EXPIRED key=" .. tostring(key))
        else
            local owner = getZombieOwner(zombie)
            local ownerPlayer = getZombieOwnerPlayer(zombie)
            if owner == nil then
                pendingServerRouteCommands[key] = nil
                serverRoutedDamage[key] = nil
                local args = pending.args
                local currentHealth = tonumber(zombie:getHealth()) or 0
                local targetHealth = tonumber(pending.targetHealth)
                    or math.max(0, currentHealth - (tonumber(args.dmg) or 0))
                if targetHealth < currentHealth then
                    applyTargetHealthLocally(zombie, tonumber(args.id), targetHealth,
                        tonumber(args.dmg), tonumber(args.blood) or 1, args.mat or "unknown",
                        args.src or "thump", detailFromArgs(args))
                    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                        "SERVER_ROUTE_APPLY_AFTER_AUTH_RETURN hitId=%s key=%s dmg=%s hp=%.4f->%.4f",
                        tostring(args.hitId), tostring(key), tostring(args.dmg),
                        currentHealth, targetHealth))
                else
                    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                        "SERVER_ROUTE_ALREADY_OBSERVED_AFTER_AUTH_RETURN hitId=%s key=%s dmg=%s hp=%.4f targetHp=%.4f",
                        tostring(args.hitId), tostring(key), tostring(args.dmg),
                        currentHealth, targetHealth))
                end
            elseif ownerPlayer then
                local ownerChanged = (pending.lastPlayer ~= nil and pending.lastPlayer ~= ownerPlayer)
                    or (pending.lastPlayer == nil and pending.lastAttemptPlayer ~= nil
                        and pending.lastAttemptPlayer ~= ownerPlayer)
                local retryDue = pending.lastPlayer == nil
                    and worldTickSerial >= (tonumber(pending.nextRetryTick) or 0)
                if ownerChanged or retryDue then
                    pending.lastAttemptPlayer = ownerPlayer
                    local okSend, sendError = pcall(sendServerCommand, ownerPlayer,
                        "BHZ", "applyOwnedDamage", pending.args)
                    pending.nextRetryTick = worldTickSerial + 30
                    if okSend then
                        pending.lastPlayer = ownerPlayer
                        if serverRoutedDamage[key] then serverRoutedDamage[key].player = ownerPlayer end
                        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                            "SERVER_ROUTE_RESEND key=%s reason=%s ownerPlayer=%s",
                            tostring(key), ownerChanged and "owner_changed" or "retry",
                            getPlayerLabel(ownerPlayer)))
                    else
                        logAt(LOG_LEVELS.ERROR, "MP", string.format(
                            "SERVER_ROUTE_RETRY_FAILED key=%s error=%s", tostring(key), tostring(sendError)))
                    end
                end
            end
        end
    end

    for key, timestamp in pairs(processedServerDamage) do
        if now - (tonumber(timestamp) or 0) > ROUTED_DAMAGE_TTL_MS then
            processedServerDamage[key] = nil
        end
    end
    for key, entry in pairs(serverRoutedDamage) do
        if now > (tonumber(entry.expires) or 0) then serverRoutedDamage[key] = nil end
    end
end

local function flushDiagnosticsAtLifecycleEnd(reason)
    if not debugLogInitialized or debugLogFailed then return end
    if diagnosticsLifecycleEnded then
        flushDebugLogBuffer()
        return
    end
    diagnosticsLifecycleEnded = true
    writeDebugFileRaw(string.format(
        "BHZDebug sessionEnd schemaVersion=%s ts=%s runtimeId=%s worldId=%s reason=%s",
        tostring(LOG_SCHEMA_VERSION), getDebugTimestamp(), tostring(debugRuntimeId),
        tostring(debugWorldId), tostring(reason)), true)
    flushDebugLogBuffer()
end

local function flushDiagnosticsAtSaveCheckpoint(reason)
    if not debugLogInitialized or debugLogFailed then return end
    writeDebugFileRaw(string.format(
        "BHZDebug sessionCheckpoint schemaVersion=%s ts=%s runtimeId=%s worldId=%s reason=%s",
        tostring(LOG_SCHEMA_VERSION), getDebugTimestamp(), tostring(debugRuntimeId),
        tostring(debugWorldId), tostring(reason)), true)
    flushDebugLogBuffer()
end

-- ########################################################################
-- ##  SERVER-SIDE RPC HANDLER
-- ########################################################################

local function coordinatesAreNearZombie(zombie, x, y, z)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not x or not y or not z then return false end
    local okPosition, zx, zy, zz = pcall(function()
        return zombie:getX(), zombie:getY(), zombie:getZ()
    end)
    if not okPosition then return false end
    return math.abs((tonumber(zx) or 0) - x) <= 3
        and math.abs((tonumber(zy) or 0) - y) <= 3
        and math.abs((tonumber(zz) or 0) - z) <= 1
end

function clientDirectMirror.getRemovedBarricadeDamage(zombie, source, detail,
        requestedDamage, priorValidation)
    if DAMAGE_MODE == 3 or DAMAGE_MODE == 6 then return nil end
    local resolvedTargetMismatch = type(priorValidation) == "string"
        and string.sub(priorValidation, 1, 25) == "resolved_target_mismatch:"
    if source ~= "thump"
       or (priorValidation ~= "missing_target"
           and priorValidation ~= "requires_server_route"
           and not resolvedTargetMismatch)
       or type(detail) ~= "table"
       or detail.targetType ~= "IsoBarricade"
       or detail.authorityFamily ~= "client_direct"
       or detail.authorityDecision ~= "apply_local"
       or detail.formula ~= "base*materialMult"
       or detail.eventCount ~= 1
       or detail.eventCountModel ~= "per_callback"
       or tonumber(detail.timeScale) ~= 1
       or detail.timeMultSource ~= "B42.20ThumpFramePerCallback"
       or detail.objectMultRaw ~= "nil"
       or tonumber(detail.objectMult) ~= 1 then
        return nil
    end

    if not clientDirectMirror.getKey(getZombieId(zombie),
        detail.targetX, detail.targetY, detail.targetZ)
       or not coordinatesAreNearZombie(zombie,
            detail.targetX, detail.targetY, detail.targetZ) then
        return nil
    end

    local materialType = detail.material
    if materialType ~= "WOOD" and materialType ~= "METAL" then return nil end
    local expectedMaterialMultiplier = MaterialDamageMultiplier[materialType]
    local base = tonumber(detail.base)
    local materialMultiplier = tonumber(detail.materialMult)
    local scaledBase = BHZ.THUMP_DMG * Tuning.toughnessScale
    if not base or math.abs(base - scaledBase) > 0.000001
       or not materialMultiplier
       or math.abs(materialMultiplier - expectedMaterialMultiplier) > 0.000001 then
        return nil
    end

    local expectedDamage = scaledBase * expectedMaterialMultiplier
    if not requestedDamage
       or math.abs(requestedDamage - expectedDamage) > 0.000001 then
        return nil
    end
    return expectedDamage
end

local function getExpectedRpcDamage(zombie, source, detail)
    if source == "thump" then
        detail = detail or {}
        local hasCoordinates = detail.targetX ~= nil and detail.targetY ~= nil and detail.targetZ ~= nil
        if hasCoordinates and not coordinatesAreNearZombie(zombie,
            detail.targetX, detail.targetY, detail.targetZ) then
            return nil, "target_out_of_range"
        end
        if not hasCoordinates and zombie:getCurrentStateName() ~= "ThumpState" then
            return nil, "wrong_state"
        end
        local target = resolveThumpTarget(zombie,
            hasCoordinates and detail.targetX or nil,
            hasCoordinates and detail.targetY or nil,
            hasCoordinates and detail.targetZ or nil)
        if not target then return nil, "missing_target", "nil" end
        local resolvedTargetType = getTargetTypeName(target)
        if getStructureAuthorityFamily(target) == "server_routed" then
            return nil, "requires_server_route", resolvedTargetType
        end
        local damage = calculateStructureDamage(zombie, target, "RpcValidation")
        return damage, damage and "ok" or "structure_not_eligible", resolvedTargetType
    end
    if source == "vehicle" then
        detail = detail or {}
        local hasCoordinates = detail.vehicleX ~= nil and detail.vehicleY ~= nil and detail.vehicleZ ~= nil
        if hasCoordinates and not coordinatesAreNearZombie(zombie,
            detail.vehicleX, detail.vehicleY, detail.vehicleZ) then
            return nil, "vehicle_out_of_range"
        end
        if not hasCoordinates and zombie:getCurrentStateName() ~= "AttackVehicleState" then
            return nil, "wrong_state"
        end
        local target, vehicle = getVehicleTarget(zombie)
        if not vehicle then return nil, "missing_vehicle" end
        if hasCoordinates then
            local okVehiclePosition, vx, vy, vz = pcall(function()
                return vehicle:getX(), vehicle:getY(), vehicle:getZ()
            end)
            if not okVehiclePosition
               or math.abs((tonumber(vx) or 0) - detail.vehicleX) > 1
               or math.abs((tonumber(vy) or 0) - detail.vehicleY) > 1
               or math.abs((tonumber(vz) or 0) - detail.vehicleZ) > 1 then
                return nil, "vehicle_coordinate_mismatch"
            end
        end
        local damage = calculateVehicleDamage(zombie, vehicle, target, "RpcValidation")
        return damage, damage and "ok" or "vehicle_not_eligible"
    end
    return nil, "unknown_source"
end

local function onServerApplyDamage(player, args)
    if type(args) ~= "table" then
        logAt(LOG_LEVELS.DEBUG, "MP", "RPC_REJECT reason=args_not_table player=" .. getPlayerLabel(player))
        return
    end
    local zombieId = tonumber(args.id)
    local damage = tonumber(args.dmg)
    local targetHealth = tonumber(args.hp)
    local bloodIntensity = tonumber(args.blood) or 1
    local source = args.src or "rpc"
    local materialType = args.mat or "unknown"
    local routeSeq = tonumber(args.routeSeq)
    local detail = detailFromArgs(args)
    local rpcCorrelation = string.format("hitId=%s clientHitSeq=%s routeSeq=%s",
        tostring(detail.hitId), tostring(detail.clientHitSeq), tostring(routeSeq))

    if not zombieId or zombieId <= 0 then
        logAt(LOG_LEVELS.DEBUG, "MP", "RPC_REJECT reason=bad_zombie_id " .. rpcCorrelation .. " player=" .. getPlayerLabel(player))
        return
    end
    if not damage or damage <= 0 or damage ~= damage or damage == math.huge then
        logAt(LOG_LEVELS.DEBUG, "MP", "RPC_REJECT reason=bad_damage " .. rpcCorrelation .. " player=" .. getPlayerLabel(player) .. " zombie=" .. tostring(zombieId))
        return
    end

    local zombie = findZombieById(zombieId)
    if not zombie then
        logAt(LOG_LEVELS.DEBUG, "MP", "RPC_REJECT reason=zombie_not_found " .. rpcCorrelation .. " player=" .. getPlayerLabel(player) .. " zombie=" .. tostring(zombieId))
        return
    end
    local owner = getZombieOwner(zombie)
    local ownerPlayer = getZombieOwnerPlayer(zombie)
    if owner == nil then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_REJECT reason=server_owned %s player=%s zombie=%s",
            rpcCorrelation, getPlayerLabel(player), tostring(zombieId)))
        return
    end
    if not player then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_REJECT reason=missing_sender %s zombie=%s %s",
            rpcCorrelation, tostring(zombieId), getZombieOwnerLabel(zombie)))
        return
    end
    if not ownerPlayer then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_REJECT reason=owner_player_unavailable %s player=%s zombie=%s %s",
            rpcCorrelation, getPlayerLabel(player), tostring(zombieId), getZombieOwnerLabel(zombie)))
        return
    end
    if ownerPlayer ~= player then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_REJECT reason=owner_mismatch %s player=%s expected=%s zombie=%s %s",
            rpcCorrelation, getPlayerLabel(player), getPlayerLabel(ownerPlayer), tostring(zombieId),
            getZombieOwnerLabel(zombie)))
        return
    end

    local routeKey = routeSeq and (tostring(zombieId) .. ":" .. tostring(routeSeq)) or nil
    local routed = routeKey and serverRoutedDamage[routeKey] or nil
    local expectedDamage, validationReason, resolvedTargetType
    if routeSeq then
        if not routed then
            logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                "RPC_REJECT reason=unknown_route %s player=%s zombie=%s seq=%s",
                rpcCorrelation, getPlayerLabel(player), tostring(zombieId), tostring(routeSeq)))
            return
        end
        if routed.player and player and routed.player ~= player then
            logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                "RPC_REJECT reason=route_owner_mismatch %s player=%s zombie=%s seq=%s",
                rpcCorrelation, getPlayerLabel(player), tostring(zombieId), tostring(routeSeq)))
            return
        end
        expectedDamage = tonumber(routed.damage)
        validationReason = "server_route"
    else
        expectedDamage, validationReason, resolvedTargetType =
            getExpectedRpcDamage(zombie, source, detail)
        local targetMismatch = detail.targetType == "IsoBarricade"
            and resolvedTargetType ~= nil
            and resolvedTargetType ~= "nil"
            and resolvedTargetType ~= detail.targetType
        if not expectedDamage or targetMismatch then
            local priorValidation = targetMismatch
                and ("resolved_target_mismatch:" .. tostring(resolvedTargetType))
                or validationReason
            local fallbackDamage = clientDirectMirror.getRemovedBarricadeDamage(
                zombie, source, detail, damage, priorValidation)
            if fallbackDamage then
                expectedDamage = fallbackDamage
                validationReason = "removed_client_direct_barricade"
                logAt(LOG_LEVELS.DEBUG, "MP", string.format(
                    "RPC_VALIDATION_FALLBACK schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s player=%s zombie=%s targetType=%s resolvedTargetType=%s target=%s,%s,%s material=%s base=%s materialMult=%s objectMult=%s requested=%.4f expected=%.4f priorValidation=%s reason=removed_client_direct_barricade action=accept",
                    tostring(LOG_SCHEMA_VERSION), tostring(debugRuntimeId), tostring(debugWorldId),
                    tostring(detail.hitId), tostring(detail.clientHitSeq), getPlayerLabel(player),
                    tostring(zombieId), tostring(detail.targetType), tostring(resolvedTargetType),
                    tostring(detail.targetX),
                    tostring(detail.targetY), tostring(detail.targetZ), tostring(detail.material),
                    tostring(detail.base), tostring(detail.materialMult), tostring(detail.objectMult),
                    damage, expectedDamage, tostring(priorValidation)))
            elseif targetMismatch then
                -- Never validate an already-removed barricade against the newly
                -- exposed window/door. The strict fallback must validate the
                -- original client-direct payload or the RPC remains rejected.
                expectedDamage = nil
                validationReason = priorValidation
            end
        end
    end

    if not expectedDamage or damage > expectedDamage + 0.0005 then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_REJECT reason=damage_validation %s player=%s zombie=%s requested=%.4f expected=%s validation=%s",
            rpcCorrelation, getPlayerLabel(player), tostring(zombieId), damage, tostring(expectedDamage),
            tostring(validationReason)))
        return
    end

    local requestedTargetHealth = targetHealth
    if not targetHealth or targetHealth ~= targetHealth then
        targetHealth = zombie:getHealth() - damage
    end
    if targetHealth < 0 then targetHealth = 0 end

    -- Do not let a client request more than the validated damage for this RPC.
    -- If the regular zombie sync already delivered this same health first,
    -- targetHealth will equal current health and this will not double-apply.
    local minimumAllowedHealth = zombie:getHealth() - damage
    if targetHealth < minimumAllowedHealth then
        logAt(LOG_LEVELS.DEBUG, "MP", string.format(
            "RPC_CLAMP_TARGET player=%s zombie=%s requestedTarget=%s minAllowed=%.3f hpNow=%.3f dmg=%.4f",
            getPlayerLabel(player), tostring(zombieId), tostring(requestedTargetHealth),
            minimumAllowedHealth, zombie:getHealth(), damage))
        targetHealth = minimumAllowedHealth
    end

    logAt(LOG_LEVELS.DEBUG, "MP", string.format(
        "RPC_APPLY hitId=%s clientHitSeq=%s routeSeq=%s player=%s zombie=%s hpNow=%.3f targetHp=%.3f dmg=%.4f src=%s blood=%s %s",
        tostring(detail.hitId), tostring(detail.clientHitSeq), tostring(routeSeq),
        getPlayerLabel(player), tostring(zombieId), zombie:getHealth(), targetHealth,
        damage, source, tostring(bloodIntensity), getZombieOwnerLabel(zombie)))

    if routeKey then
        serverRoutedDamage[routeKey] = nil
        pendingServerRouteCommands[routeKey] = nil
    end
    applyTargetHealthLocally(zombie, zombieId, targetHealth, damage, bloodIntensity, materialType, source, detail)
    if not routeKey and source == "thump"
       and detail.authorityFamily == "client_direct"
       and detail.authorityDecision == "apply_local" then
        clientDirectMirror.queue(zombieId, detail)
    end
end

local function onClientCommand(module, command, player, args)
    if module ~= "BHZ" then return end
    if not isServer() then return end
    if command == "applyDamage" then
        onServerApplyDamage(player, args)
    end
end

-- ########################################################################
-- ##  EVENT REGISTRATIONS
-- ########################################################################

if Events.OnLoad then
    eventRegistration.onLoad = true
    Events.OnLoad.Add(onLoad)
else
    print("[BHZ] WARNING: Events.OnLoad not available - mod may not initialize")
end

if Events.OnServerStarted then
    Events.OnServerStarted.Add(onDedicatedServerStarted)
end

-- Vanilla structure Thump() emits OnWorldSound after a real hit. Vehicle world
-- sounds are retained as correlation diagnostics for the AnimSet marker path.
if Events.OnWorldSound then
    eventRegistration.onWorldSound = true
    Events.OnWorldSound.Add(onWorldSound)
else
    print("[BHZ] WARNING: Events.OnWorldSound not available - structure damage disabled")
end

-- Vehicle-only snapshots are paired with the exact marker emitted by the
-- versioned B42.20 attack-vehicle AnimSet nodes.
if Events.OnZombieUpdate then
    eventRegistration.onZombieUpdate = true
    Events.OnZombieUpdate.Add(onZombieUpdate)
else
    print("[BHZ] WARNING: Events.OnZombieUpdate not available - vehicle damage disabled")
end

if Events.OnTick then
    eventRegistration.onTick = true
    Events.OnTick.Add(onTick)
else
    print("[BHZ] WARNING: Events.OnTick not available - MP route retries disabled")
end

-- Server receives damage RPCs from clients that own delegated zombies
if Events.OnClientCommand then
    eventRegistration.onClientCommand = true
    Events.OnClientCommand.Add(onClientCommand)
else
    print("[BHZ] WARNING: Events.OnClientCommand not available - MP damage disabled")
end

-- Dedicated servers route door and construction hits back to the client that
-- owns the delegated zombie so the next normal zombie packet retains health.
if Events.OnServerCommand then
    eventRegistration.onServerCommand = true
    Events.OnServerCommand.Add(onServerCommand)
else
    print("[BHZ] WARNING: Events.OnServerCommand not available - delegated server-hit routing disabled")
end

if Events.OnMainMenuEnter then
    eventRegistration.onMainMenuEnter = true
    Events.OnMainMenuEnter.Add(function() flushDiagnosticsAtLifecycleEnd("main_menu") end)
end

if Events.OnPostSave then
    eventRegistration.onPostSave = true
    Events.OnPostSave.Add(function() flushDiagnosticsAtSaveCheckpoint("post_save") end)
end

if Events.OnServerFinishSaving then
    eventRegistration.onServerFinishSaving = true
    Events.OnServerFinishSaving.Add(function()
        flushDiagnosticsAtSaveCheckpoint("server_finish_saving")
    end)
end

if Events.OnDisconnect then
    eventRegistration.onDisconnect = true
    Events.OnDisconnect.Add(function() flushDiagnosticsAtLifecycleEnd("disconnect") end)
end

local defaultsUILoaded, defaultsUIError = pcall(require, "BHZDefaultsUI")
if not defaultsUILoaded then
    print("[BHZDefaults] load failed error=" .. tostring(defaultsUIError))
end

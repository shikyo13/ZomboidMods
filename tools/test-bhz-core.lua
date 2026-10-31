local corePath = arg[1]
if not corePath then
    error("usage: lua tools/test-bhz-core.lua <path-to-BHZCore.lua>")
end

local passed = 0
local failed = 0

local function assertEqual(actual, expected, label)
    if actual ~= expected then
        failed = failed + 1
        io.stderr:write(string.format("FAIL %s: expected %s, got %s\n", label, tostring(expected), tostring(actual)))
        return
    end
    passed = passed + 1
end

local function assertNear(actual, expected, label)
    if math.abs(actual - expected) > 0.00001 then
        failed = failed + 1
        io.stderr:write(string.format("FAIL %s: expected %.5f, got %.5f\n", label, expected, actual))
        return
    end
    passed = passed + 1
end

local function assertContains(actual, expected, label)
    if not string.find(tostring(actual), tostring(expected), 1, true) then
        failed = failed + 1
        io.stderr:write(string.format("FAIL %s: expected to find %s\n", label, tostring(expected)))
        return
    end
    passed = passed + 1
end

local function countPlain(actual, expected)
    local count = 0
    local start = 1
    while true do
        local found = string.find(tostring(actual), tostring(expected), start, true)
        if not found then return count end
        count = count + 1
        start = found + #expected
    end
end

local function javaList(values)
    return {
        size = function() return #values end,
        get = function(_, index) return values[index + 1] end,
    }
end

local function event()
    local handlers = {}
    return {
        Add = function(handler) handlers[#handlers + 1] = handler end,
        fire = function(...)
            for i = 1, #handlers do handlers[i](...) end
        end,
    }
end

local function square()
    local object = {
        _objects = {},
        getX = function() return 100 end,
        getY = function() return 200 end,
        getZ = function() return 0 end,
        getObjects = function(self) return javaList(self._objects) end,
        getSpecialObjects = function(self) return javaList(self._objects) end,
    }
    return object
end

local function target(className, options)
    options = options or {}
    local object = {
        _types = { [className] = true },
        _square = square(),
        _modData = options.modData or {},
        _nativeFence = options.nativeFence == true,
        getSquare = function(self) return self._square end,
        getSprite = function() return nil end,
        getModData = function(self) return self._modData end,
        getThumpableFor = function(self) return options.resolvedTarget or self end,
        isBarricaded = function() return options.barricaded == true end,
        isDoor = function() return options.isDoor == true end,
        isInvincible = function() return options.invincible == true end,
        isMetal = function() return options.metal == true end,
        isMetalBar = function() return options.metalBar == true end,
        isDismantable = function() return options.dismantable == true end,
        isMovedThumpable = function() return options.moved == true end,
        getTable = function() return options.buildTable end,
        getSoundPrefix = function() return options.soundPrefix or "WoodDoor" end,
    }
    if className == "IsoDoor" or className == "IsoWindow" then
        object._types.BarricadeAble = true
    end
    object._square._objects[#object._square._objects + 1] = object
    return object
end

local function vehicle()
    local part = {
        condition = 80,
        getId = function() return "DoorFrontLeft" end,
        getWindow = function() return nil end,
        findWindow = function() return nil end,
        getCondition = function(self) return self.condition end,
    }
    local object = {
        _types = { BaseVehicle = true },
        _part = part,
        getX = function() return 99.5 end,
        getY = function() return 200.5 end,
        getZ = function() return 0 end,
        getScript = function()
            return { getName = function() return "Base.CarNormal" end }
        end,
        getNearestBodyworkPart = function(self) return self._part end,
    }
    return object
end

local function player(vehicleObject)
    return {
        _types = { IsoGameCharacter = true, IsoPlayer = true },
        getVehicle = function() return vehicleObject end,
        getOnlineID = function() return 1 end,
        getUsername = function() return "tester" end,
    }
end

local function zombie(id, health, stateName, thumpTarget, attackTarget)
    local object = {
        _types = { IsoZombie = true, IsoGameCharacter = true },
        _id = id,
        _health = health,
        _state = stateName,
        _thumpTarget = thumpTarget,
        _target = attackTarget,
        _owner = nil,
        _ownerPlayer = nil,
        _bumpFallType = nil,
        _surroundingThumpers = 2,
        thumpFlag = 0,
        getOnlineID = function(self) return self._id end,
        getX = function() return 99.5 end,
        getY = function() return 200.5 end,
        getZ = function() return 0 end,
        getHealth = function(self) return self._health end,
        setHealth = function(self, value) self._health = value end,
        isAlive = function(self) return self._health > 0 and not self._killed end,
        getCurrentStateName = function(self) return self._state end,
        getThumpTarget = function(self) return self._thumpTarget end,
        getSurroundingThumpers = function(self) return self._surroundingThumpers end,
        getTarget = function(self) return self._target end,
        getOwner = function(self) return self._owner end,
        getOwnerPlayer = function(self) return self._ownerPlayer end,
        getBumpFallType = function(self) return self._bumpFallType end,
        setBumpFallType = function(self, value) self._bumpFallType = value end,
        getSquare = function() return square() end,
        getCell = function(self) return self._cell end,
        isReanimatedPlayer = function() return false end,
        wasFakeDead = function() return false end,
        isOnKillDone = function(self) return self._killed == true end,
        isPersistentOutfitInit = function() return true end,
        Kill = function(self) self._killed = true self._health = 0 end,
    }
    return object
end

local function runtime(options)
    options = options or {}
    local zombies = {}
    local worldSquares = {}
    local localPlayer = options.localPlayer or player(nil)
    local clientCommands = {}
    local serverCommands = {}
    local printed = {}
    local files = options.fileStore or {}
    local now = 1000
    local thumpMultiplierCalls = 0
    local writerOpenCount = 0
    local events = {
        OnLoad = event(),
        OnWorldSound = event(),
        OnZombieUpdate = event(),
        OnTick = event(),
        OnClientCommand = event(),
        OnServerCommand = event(),
        OnMainMenuEnter = event(),
        OnPostSave = event(),
        OnServerFinishSaving = event(),
        OnDisconnect = event(),
    }
    local cell = {
        getZombieList = function() return javaList(zombies) end,
        getGridSquare = function(_, x, y, z)
            return worldSquares[tostring(x) .. ":" .. tostring(y) .. ":" .. tostring(z)]
        end,
    }
    local env = setmetatable({
        Events = events,
        SandboxVars = {
            BarricadesHurtZombies = {
                BaseDamage = options.baseDamage or 5,
                VehicleBaseDamage = options.vehicleBaseDamage or 15,
                DamageMode = options.damageMode or 1,
                MetalMultiplier = 1.25,
                MetalHeavyMultiplier = 1.4,
                LightSpikeMultiplier = 1.5,
                HeavySpikeMultiplier = 1.75,
                ReinforcedMultiplier = 2,
                BloodEffects = true,
                DebugMode = options.debugMode == true,
                VehicleDebugMode = false,
                LogLevel = options.logLevel or 1,
                ScaleByToughness = options.scaleByToughness,
            },
            ZombieLore = {
                Toughness = options.toughness or 2,
                Strength = options.strength or 2,
                ThumpOnConstruction = options.thumpOnConstruction,
            },
        },
        ThumpState = {
            getFastForwardDamageMultiplier = function()
                thumpMultiplierCalls = thumpMultiplierCalls + 1
                return options.timeMultiplier or 1
            end,
        },
        isClient = function() return options.client == true end,
        isServer = function() return options.server == true end,
        getCell = function() return cell end,
        getCore = function() return {
            getVersion = function() return "42.20.2" end,
            getGameMode = function() return options.gameMode or "Sandbox" end,
        } end,
        BentFences = {getInstance = function() return {
            isUnbentObject = function(_, object) return object._nativeFence end,
            isEnabled = function() return (options.fenceThumpersRequired or 25) >= 1 end,
        } end},
        getTimestampMs = function() now = now + 1 return now end,
        getGameTime = function()
            return {
                getTrueMultiplier = function() return options.timeMultiplier or 1 end,
                getMultiplier = function() return options.timeMultiplier or 1 end,
            }
        end,
        getActivatedMods = function() return javaList(options.activeMods or {}) end,
        getNumActivePlayers = function() return 1 end,
        getSpecificPlayer = function(index) if index == 0 then return localPlayer end end,
        getPlayer = function() return localPlayer end,
        instanceof = function(object, className)
            return object ~= nil and object._types ~= nil and object._types[className] == true
        end,
        addBloodSplat = function() end,
        getFileWriter = function(name, _, append)
            writerOpenCount = writerOpenCount + 1
            if append ~= true or not files[name] then files[name] = {} end
            return {
                write = function(_, value) files[name][#files[name] + 1] = tostring(value) end,
                close = function() end,
            }
        end,
        sendClientCommand = function(module, command, args)
            clientCommands[#clientCommands + 1] = { module = module, command = command, args = args }
        end,
        sendServerCommand = function(...)
            if options.sendServerCommandError then error(options.sendServerCommandError) end
            local args = { ... }
            serverCommands[#serverCommands + 1] = args
        end,
        -- PZ's Kahlua runtime does not expose the standard Lua next() global.
        next = false,
        print = function(...)
            local values = { ... }
            for i = 1, #values do values[i] = tostring(values[i]) end
            printed[#printed + 1] = table.concat(values, " ")
        end,
    }, { __index = _G })

    local chunk, loadError = loadfile(corePath, "t", env)
    if not chunk then error(loadError) end
    chunk()
    events.OnLoad.fire()

    local api = {
        env = env,
        events = events,
        zombies = zombies,
        clientCommands = clientCommands,
        serverCommands = serverCommands,
        localPlayer = localPlayer,
        printed = printed,
        files = files,
        getThumpMultiplierCalls = function() return thumpMultiplierCalls end,
        getWriterOpenCount = function() return writerOpenCount end,
    }
    function api:addZombie(object)
        object._cell = cell
        zombies[#zombies + 1] = object
        return object
    end
    function api:addWorldObject(object)
        local sq = object:getSquare()
        worldSquares[tostring(sq:getX()) .. ":" .. tostring(sq:getY()) .. ":" .. tostring(sq:getZ())] = sq
        return object
    end
    return api
end

local function fileText(rt, name)
    return table.concat(rt.files[name] or {}, "")
end

local function flushLog(rt)
    rt.events.OnPostSave.fire()
end

local function extractHitIds(log)
    local result = {}
    for line in string.gmatch(tostring(log), "[^\r\n]+") do
        if string.find(line, "HIT_APPLY ", 1, true) then
            local hitId = string.match(line, "hitId=([^%s]+)")
            if hitId then result[#result + 1] = hitId end
        end
    end
    return result
end

local function findRecordLine(log, recordType, requiredText)
    for line in string.gmatch(tostring(log), "[^\r\n]+") do
        if string.find(line, recordType, 1, true)
           and (not requiredText or string.find(line, requiredText, 1, true)) then
            return line
        end
    end
    return nil
end

local function extractRecordHitId(log, recordType, requiredText)
    local line = findRecordLine(log, recordType, requiredText)
    return line and string.match(line, "hitId=([^%s]+)") or nil, line
end

local function copyTable(source)
    local result = {}
    for key, value in pairs(source or {}) do result[key] = value end
    return result
end

do
    local rt = runtime()
    local legacyWarningCount = 0
    for i = 1, #rt.printed do
        if string.find(rt.printed[i], "matches the legacy v2.0 default", 1, true) then
            legacyWarningCount = legacyWarningCount + 1
        end
    end
    assertEqual(legacyWarningCount, 0, "custom BaseDamage 5 does not print the v2.0 legacy warning")
end

do
    local rt = runtime({ baseDamage = 50 })
    local startupLine
    local legacyWarningCount = 0
    for i = 1, #rt.printed do
        local line = rt.printed[i]
        if string.find(line, "BarricadesHurtZombies v", 1, true) then startupLine = line end
        if string.find(line, "matches the legacy v2.0 default", 1, true) then
            legacyWarningCount = legacyWarningCount + 1
        end
    end
    assertEqual(legacyWarningCount, 1, "legacy BaseDamage 50 prints one startup warning")
    assertEqual(string.find(startupLine or "", "wood=0.5000HP", 1, true) ~= nil, true,
        "startup banner exposes effective legacy wood damage")
    assertEqual(string.find(startupLine or "", "metal=0.6250HP@1x", 1, true) ~= nil, true,
        "startup banner exposes effective legacy metal damage")
end

do
    local sharedFiles = {}
    local clientRt = runtime({ client = true, logLevel = 5, fileStore = sharedFiles })
    local serverRt = runtime({ server = true, logLevel = 5, fileStore = sharedFiles })
    local clientLog = fileText(clientRt, "BHZDebug-client.log")
    local serverLog = fileText(serverRt, "BHZDebug-server.log")
    assertEqual(sharedFiles["BHZDebug.log"], nil,
        "schema-v3 diagnostics do not use the collision-prone shared filename")
    assertContains(clientLog, "schemaVersion=3", "client log has a schema-v3 header")
    assertContains(clientLog, "segment=1", "initial schema-v3 header identifies segment one")
    assertContains(clientLog, "logLevel=5 logSeverity=DEBUG logLevelInternal=4",
        "schema header serializes the effective user-facing debug level")
    assertContains(clientLog, "reason=world_load", "client log identifies the world-load snapshot")
    assertContains(clientLog, "[BHZCore/Environment]", "client log includes environment context")
    assertContains(clientLog, "logLevel=5 logSeverity=DEBUG logLevelInternal=4",
        "environment snapshot preserves user-facing and internal log-level identity")
    assertContains(clientLog, "[BHZCore/Sandbox] BHZ ", "client log includes effective BHZ sandbox context")
    assertContains(clientLog, "[BHZCore/ZombieLore]", "client log includes ZombieLore context")
    assertContains(clientLog, "[BHZCore/Mods]", "client log includes active-mod context")
    assertContains(clientLog, "[BHZCore/Events]", "client log includes event-registration context")
    assertContains(clientLog, "onMainMenuEnter=true onPostSave=true onServerFinishSaving=true onDisconnect=true",
        "schema snapshot records only real B42.20 lifecycle flush hooks")
    assertContains(serverLog, "role=server", "server log retains its independent runtime role")
end

do
    local rt = runtime()
    assertEqual(rt.files["BHZDebug-sp.log"], nil,
        "disabled startup logging does not create a diagnostic file")
    rt.env.SandboxVars.BarricadesHurtZombies.LogLevel = 5
    for _ = 1, 60 do rt.events.OnTick.fire() end
    local log = fileText(rt, "BHZDebug-sp.log")
    assertContains(log, "reason=runtime_enable",
        "enabling logging at runtime emits a new complete session header")
    assertContains(log, "segment=1", "runtime-enable header identifies its actual segment")
    assertContains(log, "SNAPSHOT schemaVersion=3",
        "enabling logging at runtime emits a complete schema-v3 snapshot")
    assertContains(log, "[BHZCore/ZombieLore]",
        "runtime-enable snapshot does not omit ZombieLore context")
end


do
    local activeMods = { string.rep("M", 5 * 1024 * 1024 + 1024) }
    local rt = runtime({ logLevel = 5, activeMods = activeMods })
    activeMods[1] = nil
    rt.env.SandboxVars.BarricadesHurtZombies.BaseDamage = 19
    for _ = 1, 60 do rt.events.OnTick.fire() end

    local part2 = fileText(rt, "BHZDebug-sp-part2.log")
    local part3 = fileText(rt, "BHZDebug-sp-part3.log")
    assertContains(part2, "BHZDebug continuation schemaVersion=3",
        "oversized diagnostics rotate into a continuation segment")
    assertContains(part2, "segment=2 file=Lua/BHZDebug-sp-part2.log",
        "part-two continuation records its one-based segment identity")
    assertContains(part3, "segment=3 file=Lua/BHZDebug-sp-part3.log",
        "part-three continuation records its one-based segment identity")
    local runtimeHeader = findRecordLine(part3, "BHZDebug sessionStart", "reason=runtime_change")
    assertContains(runtimeHeader, "segment=3",
        "runtime-change header retains the segment that actually contains it")
    assertContains(runtimeHeader, "file=Lua/BHZDebug-sp-part3.log",
        "rotated runtime-change header retains its actual file identity")

    rt.events.OnMainMenuEnter.fire()
    part3 = fileText(rt, "BHZDebug-sp-part3.log")
    local headerAt = string.find(part3, "reason=runtime_change", 1, true)
    local endAt = string.find(part3, "BHZDebug sessionEnd", 1, true)
    assertEqual(headerAt ~= nil and endAt ~= nil and endAt > headerAt, true,
        "final sessionEnd follows the rotated runtime-change header in stream order")
end

do
    local rt = runtime({ logLevel = 5 })
    rt.env.SandboxVars.BarricadesHurtZombies.BaseDamage = 6
    for _ = 1, 60 do rt.events.OnTick.fire() end
    local changedLog = fileText(rt, "BHZDebug-sp.log")
    assertContains(changedLog, "reason=runtime_change",
        "runtime setting changes append a new schema session")
    assertEqual(countPlain(changedLog, "BHZDebug sessionStart"), 2,
        "runtime setting change preserves the original header and appends one new header")

    rt.events.OnLoad.fire()
    local reloadedLog = fileText(rt, "BHZDebug-sp.log")
    assertContains(reloadedLog, ":world:2",
        "a second world load receives a distinct world ID")
    assertEqual(countPlain(reloadedLog, "BHZDebug sessionStart"), 3,
        "a second world load appends context without truncating earlier diagnostics")
end

do
    local rt = runtime({ logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-101, 1, "ThumpState", door, nil))
    local opensBeforeHit = rt.getWriterOpenCount()
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(rt.getWriterOpenCount(), opensBeforeHit,
        "one hit does not synchronously open and flush the diagnostic file")
    assertEqual(string.find(fileText(rt, "BHZDebug-sp.log"), "HIT_APPLY ", 1, true), nil,
        "one hit remains in the bounded in-memory log batch")
    rt.events.OnPostSave.fire()
    assertEqual(rt.getWriterOpenCount() > opensBeforeHit, true,
        "OnPostSave durably flushes the pending diagnostic batch")
    assertContains(fileText(rt, "BHZDebug-sp.log"), "HIT_APPLY ",
        "save checkpoint persists pending hit evidence")
    assertContains(fileText(rt, "BHZDebug-sp.log"),
        "BHZDebug sessionCheckpoint schemaVersion=3",
        "OnPostSave writes a schema-v3 durability checkpoint record")
    assertContains(fileText(rt, "BHZDebug-sp.log"), "reason=post_save",
        "SP/listen save checkpoint records its lifecycle reason")

    rt.events.OnMainMenuEnter.fire()
    rt.events.OnMainMenuEnter.fire()
    rt.events.OnDisconnect.fire()
    local lifecycleLog = fileText(rt, "BHZDebug-sp.log")
    assertEqual(countPlain(lifecycleLog, "BHZDebug sessionEnd"), 1,
        "overlapping real lifecycle events write one idempotent session end")
    assertContains(lifecycleLog, "reason=main_menu",
        "main-menu lifecycle event records the session-end reason")
end

do
    local rt = runtime({ server = true, logLevel = 5 })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(102, 1, "ThumpState", window, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    rt.events.OnServerFinishSaving.fire()
    assertContains(fileText(rt, "BHZDebug-server.log"), "HIT_APPLY ",
        "OnServerFinishSaving flushes pending dedicated-server evidence")
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "BHZDebug sessionCheckpoint schemaVersion=3",
        "dedicated-server save writes a schema-v3 terminal checkpoint")
    assertContains(fileText(rt, "BHZDebug-server.log"), "reason=server_finish_saving",
        "dedicated-server checkpoint identifies its real lifecycle event")
end

do
    local rt = runtime({ logLevel = 5 })
    local malformed = target("IsoWindow", {
        modData = { BarricadeDamageMultiplier = "not-a-number" },
    })
    local zed = rt:addZombie(zombie(-103, 1, "ThumpState", malformed, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    flushLog(rt)
    assertContains(fileText(rt, "BHZDebug-sp.log"),
        "INVALID_OBJECT_MULTIPLIER target=", "warning record is present")
    assertContains(fileText(rt, "BHZDebug-sp.log"),
        "action=ignore severity=WARN", "warning records serialize stable severity")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5, sendServerCommandError = "forced-send-failure" })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(104, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    flushLog(rt)
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "SERVER_ROUTE_SEND_FAILED", "error record is present")
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "action=retry severity=ERROR", "error records serialize stable severity")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local wallA = target("IsoThumpable")
    local wallB = target("IsoThumpable", {
        modData = { BarricadeDamageMultiplier = 2 },
    })
    local zed = rt:addZombie(zombie(113, 1, "ZombieIdleState", wallA, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer

    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    zed._thumpTarget = wallB
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 0,
        "different same-square IsoThumpable cannot consume the first target's pair")

    zed._thumpTarget = nil
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 0,
        "missing second target fails closed when multiple pending pairs are ambiguous")

    zed._thumpTarget = wallA
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    zed._thumpTarget = wallB
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 2,
        "each same-square IsoThumpable pairs only with its own proper counterpart")
    assertNear(rt.serverCommands[1][4].dmg, 0.05,
        "first target pair preserves the first target's damage calculation")
    assertNear(rt.serverCommands[2][4].dmg, 0.10,
        "second target pair preserves the second target's damage calculation")

    flushLog(rt)
    local log = fileText(rt, "BHZDebug-server.log")
    assertContains(log, "THUMPABLE_PAIR_AMBIGUOUS schemaVersion=3",
        "ambiguous destroyed-target fallback is explicit and machine-readable")
    assertEqual(countPlain(log, "THUMPABLE_PAIR_MATCH schemaVersion=3"), 2,
        "target-aware bucket emits one match terminal for each proper pair")
    assertEqual(countPlain(log, "targetToken="), 4,
        "pair wait and match diagnostics retain one target token per pending pair")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(21, 1, "ZombieIdleState", window, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    flushLog(rt)
    local log = fileText(rt, "BHZDebug-server.log")
    assertContains(log, "family=client_direct decision=skip_client_mirror reason=delegated_client_direct",
        "server mirror suppression is explicit and machine-readable")
    assertEqual(string.find(log, "tester", 1, true), nil,
        "public diagnostics do not expose player usernames")
end

do
    local rt = runtime({ logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    rt.events.OnTick.fire()
    flushLog(rt)
    local log = fileText(rt, "BHZDebug-sp.log")
    assertContains(log, "HIT_APPLY schemaVersion=3", "damage log includes immediate HP readback")
    assertContains(log, "HEALTH_VERIFY hitId=", "damage log verifies retained HP on the next tick")
end

do
    local rt = runtime()
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95, "SP structure uses fixed 0.05 HP")
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.90,
        "each legitimate B42.20 structure callback applies within the same world tick")
    rt.events.OnTick.fire()
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.85, "structure callbacks continue applying on the next world tick")
end

do
    local rt = runtime({ logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-105, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    rt.events.OnLoad.fire()
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    flushLog(rt)
    local ids = extractHitIds(fileText(rt, "BHZDebug-sp.log"))
    assertEqual(#ids, 2, "two structure hits emit two concrete hit IDs")
    assertEqual(ids[1] ~= ids[2], true,
        "structure hit IDs remain unique when the per-world sequence resets")
    assertContains(ids[1] or "", ":world:1:structure:",
        "first structure hit ID is scoped to world one")
    assertContains(ids[2] or "", ":world:2:structure:",
        "second structure hit ID is scoped to world two")
end

do
    local rt = runtime({ timeMultiplier = 5, logLevel = 5 })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", window, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95,
        "B42.20 callback damage does not infer extra hits from the game-time multiplier")
    assertEqual(rt.getThumpMultiplierCalls(), 0,
        "B42.20 structure damage never calls the obsolete fast-forward helper")
    flushLog(rt)
    local log = fileText(rt, "BHZDebug-sp.log")
    assertContains(log, "eventCountModel=per_callback",
        "structure diagnostics identify the B42.20 per-callback event model")
    assertContains(log, "timeMult=1.00",
        "structure diagnostics record a neutral time multiplier")
end

do
    local rt = runtime({ logLevel = 4 })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(-110, 1, "ThumpState", window, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    for _ = 1, 3601 do rt.events.OnTick.fire() end
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    flushLog(rt)
    local log = fileText(rt, "BHZDebug-sp.log")
    assertEqual(countPlain(log, "hit=1 src=thump"), 2,
        "stale zombie damage statistics are evicted and restarted")
    assertEqual(string.find(log, "hit=2 src=thump", 1, true), nil,
        "zombie damage statistics do not remain resident beyond their TTL")
end

do
    local rt = runtime()
    rt.env.SandboxVars.BarricadesHurtZombies.BaseDamage = 10
    for _ = 1, 60 do rt.events.OnTick.fire() end
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.9, "runtime sandbox damage changes refresh without a reload")
end

do
    local rt = runtime()
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 2, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 10, 20, zed)
    assertNear(zed._health, 2, "non-thump world sound is ignored")
end

-- Native bendable fences emit 40/40 before damage and 20/20 afterwards. Only
-- the post-hit sound counts, so one physical thump produces at most one hit.
do
    for mode = 1, 6 do
        local rt = runtime({ damageMode = mode, baseDamage = 5, fenceThumpersRequired = 0 })
        local fence = target("IsoObject", {nativeFence = true})
        local zed = rt:addZombie(zombie(-1, 2, "ThumpState", fence, nil))
        rt.events.OnWorldSound.fire(100, 200, 0, 40, 40, zed)
        assertNear(zed._health, 2, "native fence pre-hit 40/40 causes no damage")
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        assertNear(zed._health, mode == 2 and 1.95 or 2,
            "native fence post-hit 20/20 respects source mode " .. mode)
    end

    for _, className in ipairs({"IsoDoor", "IsoWindow", "IsoBarricade", "IsoThumpable"}) do
        local rt = runtime({ damageMode = 2 })
        local object = target(className)
        object._types.IsoObject = true -- Java subclasses also pass instanceof IsoObject.
        local zed = rt:addZombie(zombie(-1, 2, "ThumpState", object, nil))
        rt.events.OnWorldSound.fire(100, 200, 0, 40, 40, zed)
        assertNear(zed._health, 2, "40/40 cannot substitute for a " .. className .. " thump")
    end

    local rt = runtime({ damageMode = 2, fenceThumpersRequired = 0 })
    local fence = target("IsoObject", {nativeFence = true})
    local zed = rt:addZombie(zombie(-1, 2, "ThumpState", fence, nil))
    rt.events.OnWorldSound.fire(101, 200, 0, 20, 20, zed)
    assertNear(zed._health, 2, "native fence sound must match the target square")
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 40, zed)
    assertNear(zed._health, 2, "native fence sound requires both 20 radius and volume")
    zed._state = "IdleState"
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 2, "native fence sound still requires an active thump")
end

do
    local rt = runtime()
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(105, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "world sound from a different square cannot use a stale thump target")
end

do
    local rt = runtime()
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(101, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95, "adjacent redirected target preserves a barricade-breaking hit")
end

do
    local rt = runtime()
    local barricade = target("IsoBarricade", { modData = { BarricadeDamageMultiplier = 2 } })
    local door = target("IsoDoor", { resolvedTarget = barricade })
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.90, "resolved barricade and custom multiplier are used")
end

do
    local rt = runtime()
    local car = vehicle()
    car._part = nil
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1,
        "first vehicle marker without a damageable part waits for world sound")
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125,
        "exact marker plus world sound works without a part or pre-hit snapshot")
    assertEqual(rt.env.next, false,
        "vehicle marker confirmation works in a Kahlua environment without next")
    assertEqual(zed._bumpFallType, nil,
        "partless first marker is restored after consumption")
end

do
    local rt = runtime({ vehicleBaseDamage = 5 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.9375,
        "an existing save configured to vehicle damage 5 retains legacy 0.0625 metal damage")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 0.8125,
        "recent world sound confirms a marker consumed on the following tick")
end

do
    local rt = runtime({ logLevel = 5 })
    local car = vehicle()
    local occupant = player(car)
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, occupant))
    local part = car:getNearestBodyworkPart()

    rt.events.OnZombieUpdate.fire(zed)
    part.condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1, "vehicle marker waits for its matching vanilla world sound")
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125, "marker plus world sound applies default metal vehicle damage")
    assertEqual(zed._bumpFallType, nil, "vehicle marker is restored after consumption")

    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    part.condition = 74
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 0.8125, "next marker independently waits for a new world sound")
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.625, "next marker and world sound apply one more hit")
    flushLog(rt)
    local ids = extractHitIds(fileText(rt, "BHZDebug-sp.log"))
    assertEqual(#ids, 2, "two vehicle hits emit two concrete hit IDs")
    assertEqual(ids[1] ~= ids[2], true, "same-world vehicle hit IDs are unique")
    assertContains(ids[1] or "", ":world:1:vehicle:",
        "vehicle hit IDs are scoped to the loaded world")
end

do
    local rt = runtime({ logLevel = 5 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-201, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnTick.fire()
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    flushLog(rt)

    local log = fileText(rt, "BHZDebug-sp.log")
    local queuedId, queuedLine = extractRecordHitId(log, "VEHICLE_MARKER_QUEUED")
    local markerId, markerLine = extractRecordHitId(log, "VEHICLE_MARKER_HIT")
    local applyId, applyLine = extractRecordHitId(log, "HIT_APPLY ")
    assertEqual(queuedId ~= nil and queuedId == markerId and markerId == applyId, true,
        "queued vehicle marker keeps one hit ID through confirmation and apply")
    assertContains(queuedLine, "schemaVersion=3 runtimeId=",
        "queued vehicle marker carries schema and runtime identity")
    assertContains(markerLine, "worldId=", "confirmed vehicle marker carries world identity")
    assertContains(applyLine, "hitId=" .. tostring(queuedId),
        "vehicle HIT_APPLY reuses the consumed marker ID")
end

do
    local rt = runtime({ logLevel = 5 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-202, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    rt.events.OnTick.fire()
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    flushLog(rt)

    local log = fileText(rt, "BHZDebug-sp.log")
    local markerId = extractRecordHitId(log, "VEHICLE_MARKER_HIT")
    local applyId = extractRecordHitId(log, "HIT_APPLY ")
    assertEqual(markerId ~= nil and markerId == applyId, true,
        "immediately matched vehicle marker keeps one hit ID through apply")
    assertEqual(string.find(log, "VEHICLE_MARKER_QUEUED", 1, true), nil,
        "immediately matched marker does not fabricate a queued lifecycle record")
end

do
    local rt = runtime({ logLevel = 5 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-203, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnTick.fire()
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnTick.fire()
    rt.events.OnTick.fire()
    flushLog(rt)

    local log = fileText(rt, "BHZDebug-sp.log")
    local queuedId = extractRecordHitId(log, "VEHICLE_MARKER_QUEUED")
    local expiredId, expiredLine = extractRecordHitId(log, "VEHICLE_MARKER_EXPIRED")
    assertEqual(queuedId ~= nil and queuedId == expiredId, true,
        "expired vehicle marker retains the queued hit ID")
    assertContains(expiredLine, "action=skip_damage",
        "expired vehicle marker is an explicit no-damage terminal")
    assertEqual(string.find(log, "HIT_APPLY ", 1, true), nil,
        "expired vehicle marker cannot produce a damage apply")
end

do
    local rt = runtime({ logLevel = 5 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-204, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnTick.fire()
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    flushLog(rt)

    local log = fileText(rt, "BHZDebug-sp.log")
    local firstQueuedId = extractRecordHitId(log, "VEHICLE_MARKER_QUEUED")
    local supersededId, supersededLine = extractRecordHitId(log, "VEHICLE_MARKER_SUPERSEDED")
    assertEqual(firstQueuedId ~= nil and firstQueuedId == supersededId, true,
        "same-zombie queued marker overwrite has an explicit stable-ID terminal")
    assertContains(supersededLine, "replacementHitId=",
        "superseded vehicle marker identifies its replacement")
end

do
    local rt = runtime({ logLevel = 5 })
    local function confirmedVehicleHit(id)
        local car = vehicle()
        local zed = rt:addZombie(zombie(id, 1, "AttackVehicleState", nil, player(car)))
        rt.events.OnZombieUpdate.fire(zed)
        rt.events.OnTick.fire()
        zed._bumpFallType = "BHZVehicleHit"
        rt.events.OnZombieUpdate.fire(zed)
        rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    end

    confirmedVehicleHit(-205)
    rt.events.OnLoad.fire()
    confirmedVehicleHit(-206)
    flushLog(rt)
    local ids = extractHitIds(fileText(rt, "BHZDebug-sp.log"))
    assertEqual(#ids, 2, "vehicle world-reload test emits two applied marker IDs")
    assertContains(ids[1] or "", ":world:1:vehicle:",
        "first vehicle marker ID identifies world one")
    assertContains(ids[2] or "", ":world:2:vehicle:",
        "vehicle marker sequence restart remains unique through world identity")
    assertEqual(ids[1] ~= ids[2], true, "vehicle marker IDs remain unique across world reload")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    zed._stateFlags = "before"
    setmetatable(zed, {
        __tostring = function(self)
            return "IsoZombie{StateFlags=" .. tostring(self._stateFlags) .. "}"
        end,
    })

    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    zed._stateFlags = "after"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125,
        "mutable zombie toString cannot detach the vehicle attack candidate")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    zed._state = "ZombieIdleState"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125,
        "vehicle marker survives an attack-state transition after the real hit")
    assertEqual(zed._bumpFallType, nil,
        "state-transition vehicle marker is restored after consumption")
end

do
    local localOwner = player(nil)
    local rt = runtime({ client = true, localPlayer = localOwner })
    local car = vehicle()
    local zed = rt:addZombie(zombie(30, 1, "AttackVehicleState", nil, player(car)))
    zed._owner = {}
    zed._ownerPlayer = player(nil)
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1, "non-owning client never applies a remote vehicle marker")
    assertEqual(zed._bumpFallType, nil,
        "non-owning client clears a remote marker before ownership can transfer")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1, "vehicle sound and part loss without a per-zombie marker fail closed")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1, "vehicle marker without a world sound waits without damage")
    assertEqual(zed._bumpFallType, nil, "unconfirmed vehicle marker is still restored")
    rt.events.OnTick.fire()
    rt.events.OnTick.fire()
    assertNear(zed._health, 1, "vehicle marker without a world sound expires without damage")
end

do
    local rt = runtime()
    local car = vehicle()
    local occupant = player(car)
    local first = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, occupant))
    local second = rt:addZombie(zombie(-2, 1, "AttackVehicleState", nil, occupant))
    local third = rt:addZombie(zombie(-3, 1, "AttackVehicleState", nil, occupant))
    local part = car:getNearestBodyworkPart()

    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    part.condition = 77
    first._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(first._health, 0.8125, "one marked part hit damages its exact vehicle attacker")
    assertNear(second._health, 1, "one marked part hit does not damage another same-part attacker")
    assertNear(third._health, 1, "one marked part hit does not fan out across all vehicle attackers")

    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    part.condition = 74
    second._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(first._health, 0.8125, "later vehicle hit does not return to the first candidate")
    assertNear(second._health, 0.8125, "later vehicle hit follows its own AnimSet marker")
    assertNear(third._health, 1, "uninvolved same-part attacker remains undamaged")
end

do
    local rt = runtime()
    local car = vehicle()
    local occupant = player(car)
    local first = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, occupant))
    local second = rt:addZombie(zombie(-2, 1, "AttackVehicleState", nil, occupant))
    local third = rt:addZombie(zombie(-3, 1, "AttackVehicleState", nil, occupant))
    local part = car:getNearestBodyworkPart()

    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    part.condition = 71
    first._bumpFallType = "BHZVehicleHit"
    second._bumpFallType = "BHZVehicleHit"
    third._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(first)
    rt.events.OnZombieUpdate.fire(second)
    rt.events.OnZombieUpdate.fire(third)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(first._health, 0.8125, "batched vehicle sound retains the first exact marker")
    assertNear(second._health, 0.8125, "batched vehicle sound retains the second exact marker")
    assertNear(third._health, 0.8125, "batched vehicle sound retains the third exact marker")
end

do
    local rt = runtime()
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    zed._bumpFallType = "pushedFront"
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125, "vehicle marker works with a pre-existing bump value")
    assertEqual(zed._bumpFallType, "pushedFront", "vehicle marker restores the pre-hit bump value")
end

do
    local localOwner = player(nil)
    local rt = runtime({ client = true, localPlayer = localOwner })
    local car = vehicle()
    local zed = rt:addZombie(zombie(20, 1, "AttackVehicleState", nil, player(car)))
    zed._owner = {}
    zed._ownerPlayer = localOwner
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125, "owning client applies an exact vehicle marker locally")
    assertEqual(#rt.clientCommands, 1, "owning client reports exact vehicle health to server")
end

do
    local rt = runtime({ server = true })
    local car = vehicle()
    local zed = rt:addZombie(zombie(21, 1, "AttackVehicleState", nil, player(car)))
    rt.events.OnZombieUpdate.fire(zed)
    car:getNearestBodyworkPart().condition = 77
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnTick.fire()
    rt.events.OnZombieUpdate.fire(zed)
    rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
    assertNear(zed._health, 0.8125, "server-owned zombie applies an exact vehicle marker locally")
end

do
    local rt = runtime({ damageMode = 3 })
    local car = vehicle()
    local zed = rt:addZombie(zombie(-1, 1, "AttackVehicleState", nil, player(car)))
    zed._bumpFallType = "BHZVehicleHit"
    rt.events.OnZombieUpdate.fire(zed)
    assertNear(zed._health, 1, "disabled mode ignores a vehicle marker")
    assertEqual(zed._bumpFallType, nil, "disabled mode consumes a stale vehicle marker")
end
do
    local localOwner = player(nil)
    local rt = runtime({ client = true, localPlayer = localOwner })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(10, 1, "ThumpState", window, nil))
    zed._owner = {}
    zed._ownerPlayer = localOwner
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95, "owning client applies window hit locally")
    assertEqual(#rt.clientCommands, 1, "owning client reports window health to server")
    assertEqual(rt.clientCommands[1].args.targetX, 100, "client RPC includes the hit structure coordinates")
end

-- Issue #11: IsoWindow and direct IsoBarricade Thump() calls already apply on
-- the owning client. PZ mirrors their WorldSoundPacket to the server, but that
-- mirrored sound is not a second physical hit and must never be routed back.
do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(22, 1, "ZombieIdleState", window, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "delegated server ignores a mirrored IsoWindow sound")
    assertEqual(#rt.serverCommands, 0, "delegated server never routes a mirrored IsoWindow sound")
end

do
    local hostPlayer = player(nil)
    local rt = runtime({ client = true, server = true, localPlayer = hostPlayer, logLevel = 5 })
    local wall = target("IsoThumpable")
    local zed = rt:addZombie(zombie(27, 1, "ThumpState", wall, nil))
    zed._owner = {}
    zed._ownerPlayer = hostPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "listen owner waits for the IsoThumpable callback pair")
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95, "listen owner applies a matched IsoThumpable pair once")
    assertEqual(#rt.serverCommands, 0, "listen owner needs no loopback server route")
    assertEqual(#rt.clientCommands, 0, "listen owner needs no direct client RPC")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true })
    local barricade = target("IsoBarricade")
    local zed = rt:addZombie(zombie(23, 1, "ZombieIdleState", barricade, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "delegated server ignores a mirrored IsoBarricade sound")
    assertEqual(#rt.serverCommands, 0, "delegated server never routes a mirrored IsoBarricade sound")
end

-- Exercise both runtime halves for one physical window thump. Unexpected
-- server routes are delivered deliberately so this reproduces the historical
-- double-damage result instead of merely checking a command count.
do
    local ownerPlayer = player(nil)
    local clientRt = runtime({ client = true, localPlayer = ownerPlayer })
    local serverRt = runtime({ server = true })
    local clientWindow = target("IsoWindow")
    local serverWindow = target("IsoWindow")
    local clientZed = clientRt:addZombie(zombie(24, 1, "ThumpState", clientWindow, nil))
    local serverZed = serverRt:addZombie(zombie(24, 1, "ZombieIdleState", serverWindow, nil))
    clientZed._owner = {}
    clientZed._ownerPlayer = ownerPlayer
    serverZed._owner = {}
    serverZed._ownerPlayer = ownerPlayer

    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)

    local directRpc = clientRt.clientCommands[1]
    assertEqual(directRpc ~= nil, true, "paired window hit emits one direct client RPC")
    if directRpc then
        serverRt.events.OnClientCommand.fire(
            directRpc.module, directRpc.command, ownerPlayer, directRpc.args)
    end

    -- If the implementation regresses and routes the mirrored server sound,
    -- model delivery and acknowledgement to expose the aggregate HP loss.
    local routedCommand = serverRt.serverCommands[1]
    if routedCommand then
        clientRt.events.OnServerCommand.fire(
            routedCommand[2], routedCommand[3], routedCommand[4])
        local routeAck = clientRt.clientCommands[#clientRt.clientCommands]
        if routeAck and routeAck.args and routeAck.args.routeSeq then
            serverRt.events.OnClientCommand.fire(
                routeAck.module, routeAck.command, ownerPlayer, routeAck.args)
        end
    end

    assertEqual(#serverRt.serverCommands, 0,
        "one physical window hit does not produce a server mirror route")
    assertEqual(#clientRt.clientCommands, 1,
        "one physical window hit produces exactly one client damage RPC")
    assertNear(clientZed._health, 0.95,
        "one physical window hit removes configured health once on the owner")
    assertNear(serverZed._health, 0.95,
        "one physical window hit converges server health after one direct RPC")
end

-- Eligibility follows vanilla target rules rather than integer HP snapshots.
do
    for _, role in ipairs({"sp", "server", "client"}) do
        for count = 1, 2 do
            local ownerPlayer = player(nil)
            local rt = runtime({client = role == "client", server = role == "server",
                localPlayer = ownerPlayer, damageMode = 2, baseDamage = 5})
            local door = target("IsoDoor", {modData = {BarricadeDamageMultiplier = 2}})
            local zed = rt:addZombie(zombie(230, 1, "ThumpState", door, nil))
            zed._surroundingThumpers = count
            if role == "client" then zed._owner = {} zed._ownerPlayer = ownerPlayer end
            rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
            local expected = count == 2 and role ~= "client" and 0.9 or 1
            assertNear(zed._health, expected,
                role .. " map door respects vanilla nearby count " .. count)
            assertEqual(#rt.clientCommands, 0, role .. " door never emits a client-direct hit")
        end
    end
    local ownerPlayer = player(nil)
    local rt = runtime({server = true, damageMode = 2})
    local zed = rt:addZombie(zombie(231, 1, "ZombieIdleState", target("IsoDoor"), nil))
    zed._owner = {} zed._ownerPlayer = ownerPlayer zed._surroundingThumpers = 1
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 0, "server does not route a non-damaging lone-door thump")
    zed._surroundingThumpers = 2
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 1, "server routes a damaging two-nearby-zombie door thump")

    local lastStand = runtime({gameMode = "LastStand", damageMode = 2})
    local lone = lastStand:addZombie(zombie(-1, 1, "ThumpState", target("IsoDoor"), nil))
    lone._surroundingThumpers = 1
    lastStand.events.OnWorldSound.fire(100, 200, 0, 20, 20, lone)
    assertNear(lone._health, 0.95, "Last Stand retains its vanilla lone-door damage exception")

    for _, case in ipairs({{class = "IsoWindow", invincible = true, damage = 0},
            {class = "IsoWindow", gameMode = "Tutorial", damage = 0},
            {class = "IsoWindow", damage = 0.05},
            {class = "IsoBarricade", damage = 0.05},
            {class = "IsoThumpable", damage = 0.05},
            {class = "IsoThumpable", thumpOnConstruction = false, damage = 0}}) do
        local rt = runtime({damageMode = 2, gameMode = case.gameMode,
            thumpOnConstruction = case.thumpOnConstruction})
        local object = target(case.class, {invincible = case.invincible})
        object.getHealth = function() return 100 end -- integer HP can stay unchanged.
        local zed = rt:addZombie(zombie(-1, 1, "ThumpState", object, nil))
        zed._surroundingThumpers = 1
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        assertNear(zed._health, 1 - case.damage,
            "lone " .. case.class .. " eligibility: " .. tostring(case.gameMode or case.invincible))
    end

    for _, case in ipairs({{required = 25, damage = 0},
            {required = 1, damage = 0}, {required = 0, damage = 0.05}}) do
        local rt = runtime({damageMode = 2, fenceThumpersRequired = case.required})
        local fence = target("IsoObject", {nativeFence = true})
        local zed = rt:addZombie(zombie(-1, 1, "ThumpState", fence, nil))
        rt.events.OnWorldSound.fire(100, 200, 0, 40, 40, zed)
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        assertNear(zed._health, 1 - case.damage,
            "native fence skips inaccessible crowd rules but retains fractional fallback")
    end
    local rt = runtime({damageMode = 2})
    rt.env.BentFences = nil
    local fence = target("IsoObject", {nativeFence = true})
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", fence, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "unknown native fence eligibility fails closed")
end

-- Window damage must obey sandbox values on every authoritative simulation
-- side, including custom-multiplier windows and a barricade on the far side.
do
    local cases = {
        {name = "structures enabled", mode = 1, base = 5, damage = 0.05},
        {name = "all objects enabled", mode = 2, base = 5, damage = 0.05},
        {name = "small saved value", mode = 1, base = 0.05, damage = 0.0005},
        {name = "zero structure damage", mode = 2, base = 0, custom = 100, damage = 0},
        {name = "disabled", mode = 3, base = 100, custom = 100, damage = 0},
        {name = "barricades only", mode = 5, base = 100, custom = 100, barricaded = true, damage = 0},
        {name = "player built only", mode = 4, base = 100, custom = 100, damage = 0},
        {name = "modded only without opt in", mode = 6, base = 5, damage = 0},
    }
    for _, role in ipairs({"sp", "server", "client"}) do
        for i, case in ipairs(cases) do
            local ownerPlayer = player(nil)
            local rt = runtime({client = role == "client", server = role == "server",
                localPlayer = ownerPlayer, baseDamage = case.base, vehicleBaseDamage = 100,
                damageMode = case.mode})
            local window = target("IsoWindow", {barricaded = case.barricaded,
                modData = {BarricadeDamageMultiplier = case.custom}})
            local zed = rt:addZombie(zombie(200 + i, 1, "ThumpState", window, nil))
            if role == "client" then
                zed._owner = {}
                zed._ownerPlayer = ownerPlayer
            end
            rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
            assertNear(zed._health, 1 - case.damage,
                role .. " window respects " .. case.name)
            assertEqual(#rt.clientCommands, role == "client" and case.damage > 0 and 1 or 0,
                role .. " window sends damage only when eligible: " .. case.name)
        end
    end
end

do
    local rt = runtime({damageMode = 2, baseDamage = 5})
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(-1, 1, "ThumpState", window, nil))
    local settings = rt.env.SandboxVars.BarricadesHurtZombies
    local function hitAfterRefresh()
        for _ = 1, 60 do rt.events.OnTick.fire() end
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    end
    hitAfterRefresh()
    assertNear(zed._health, 0.95, "window initially removes configured 0.05 HP")
    settings.BaseDamage = 0
    hitAfterRefresh()
    assertNear(zed._health, 0.95, "live structure damage zero stops window damage")
    settings.BaseDamage = 0.05
    hitAfterRefresh()
    assertNear(zed._health, 0.9495, "live small decimal setting reaches window damage")
    settings.DamageMode = 5
    hitAfterRefresh()
    assertNear(zed._health, 0.9495, "live barricades-only mode stops bare window damage")
    settings.DamageMode = 3
    window._modData.BarricadeDamageMultiplier = 100
    hitAfterRefresh()
    assertNear(zed._health, 0.9495, "live disabled mode stops even custom window damage")
    settings.DamageMode = 1
    settings.BaseDamage = 5
    window._modData.BarricadeDamageMultiplier = nil
    hitAfterRefresh()
    assertNear(zed._health, 0.8995, "live settings can re-enable the configured window damage")
end

-- A direct window RPC must also be rejected by the server's own settings.
do
    for _, case in ipairs({{name = "zero", mode = 2, base = 0},
            {name = "disabled", mode = 3, base = 5},
            {name = "barricades only", mode = 5, base = 5}}) do
        local ownerPlayer = player(nil)
        local rt = runtime({server = true, damageMode = case.mode, baseDamage = case.base})
        local window = target("IsoWindow")
        local zed = rt:addZombie(zombie(220, 1, "ThumpState", window, nil))
        zed._owner = {}
        zed._ownerPlayer = ownerPlayer
        rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerPlayer, {
            id = 220, dmg = 0.05, hp = 0.95, blood = 1, src = "thump", mat = "WOOD",
            targetType = "IsoWindow", targetX = 100, targetY = 200, targetZ = 0,
        })
        assertNear(zed._health, 1, "window RPC respects server setting " .. case.name)
    end
end

-- IsoBarricade removes/transmits itself before its WorldSound callback. The
-- direct BHZ RPC therefore reaches a server that may see no object, an
-- underlying server-routed door, or a lower-damage IsoWindow. All three are
-- validated from the exact barricade payload, then the later vanilla mirror is
-- consumed once before the newly exposed target can be routed.
local function exerciseRemovedBarricadeRpc(id, metal, exposedType, priorValidation, toughness, mode)
    local ownerPlayer = player(nil)
    local clientRt = runtime({ client = true, localPlayer = ownerPlayer, logLevel = 5,
        toughness = toughness, scaleByToughness = true, damageMode = mode })
    local barricade = target("IsoBarricade", { metal = metal })
    local clientZed = clientRt:addZombie(zombie(id, 1, "ThumpState", barricade, nil))
    clientZed._owner = {}
    clientZed._ownerPlayer = ownerPlayer
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)

    local directRpc = clientRt.clientCommands[1]
    local label = (metal and "metal" or "wood") .. " barricade -> "
        .. tostring(exposedType or "missing")
    assertEqual(directRpc ~= nil, true, label .. " emits one direct RPC")
    if not directRpc then return end
    assertEqual(directRpc.args.targetType, "IsoBarricade",
        label .. " RPC preserves the destroyed target type")

    local serverRt = runtime({ server = true, logLevel = 5, toughness = toughness,
        scaleByToughness = true, damageMode = mode })
    if exposedType then serverRt:addWorldObject(target(exposedType)) end
    local serverZed = serverRt:addZombie(zombie(id, 1, "ZombieIdleState", nil, nil))
    serverZed._owner = {}
    serverZed._ownerPlayer = ownerPlayer

    -- Installed 42.20.2 ordering: removal first, BHZ RPC second, vanilla
    -- WorldSoundPacket third.
    serverRt.events.OnClientCommand.fire(
        directRpc.module, directRpc.command, ownerPlayer, directRpc.args)
    -- Damage scales with the ZombieLore tier, so the expectation must too.
    -- B42.20.2 spawn means / 1.65; Random keeps its individual HP variation.
    local scaleByTier = { [1] = 3.65 / 1.65, [2] = 1, [3] = 0.65 / 1.65, [4] = 1 }
    local scale = scaleByTier[toughness or 2] or 1
    local expectedHealth = 1 - (metal and 0.0625 or 0.05) * scale
    assertNear(serverZed._health, expectedHealth,
        label .. " strict fallback applies the reported damage once")
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)
    assertNear(serverZed._health, expectedHealth,
        label .. " later vanilla mirror applies no second damage")
    assertEqual(#serverRt.serverCommands, 0,
        label .. " later mirror never routes the newly exposed target")

    flushLog(serverRt)
    local log = fileText(serverRt, "BHZDebug-server.log")
    local hitId = directRpc.args.hitId
    local fallbackLine = findRecordLine(log, "RPC_VALIDATION_FALLBACK", "hitId=" .. tostring(hitId))
    local suppressedLine = findRecordLine(log, "CLIENT_DIRECT_MIRROR_SUPPRESSED", "hitId=" .. tostring(hitId))
    assertEqual(fallbackLine ~= nil, true,
        label .. " fallback diagnostic retains the original hit ID")
    assertContains(fallbackLine, "priorValidation=" .. priorValidation,
        label .. " fallback records the vanished/replacement resolution")
    assertEqual(suppressedLine ~= nil, true,
        label .. " mirror suppression retains the original hit ID")
    local appliedHitIds = extractHitIds(log)
    assertEqual(#appliedHitIds, 1,
        label .. " server records exactly one applied hit")
    assertEqual(appliedHitIds[1], hitId,
        label .. " applied hit keeps the client RPC identity")
end

exerciseRemovedBarricadeRpc(124, false, nil, "missing_target")
exerciseRemovedBarricadeRpc(125, false, "IsoDoor", "resolved_target_mismatch:IsoDoor")
exerciseRemovedBarricadeRpc(126, true, "IsoWindow", "resolved_target_mismatch:IsoWindow")

-- The server validates a destroyed-barricade RPC against its own recomputed
-- figure. Every MP test above runs at Normal toughness, where the scale is
-- exactly 1.0, so a scaled/unscaled mismatch is invisible there. Re-run the
-- same path on Tough and Fragile worlds, where the scale is not 1.
exerciseRemovedBarricadeRpc(127, false, nil, "missing_target", 1)
exerciseRemovedBarricadeRpc(128, true, "IsoWindow", "resolved_target_mismatch:IsoWindow", 1)
exerciseRemovedBarricadeRpc(129, false, nil, "missing_target", 3)
exerciseRemovedBarricadeRpc(130, true, "IsoWindow", "resolved_target_mismatch:IsoWindow", 2, 5)
exerciseRemovedBarricadeRpc(131, false, "IsoDoor", "resolved_target_mismatch:IsoDoor", 3, 5)

do
    local ownerPlayer = player(nil)
    local clientRt = runtime({ client = true, localPlayer = ownerPlayer })
    local barricade = target("IsoBarricade")
    local clientZed = clientRt:addZombie(zombie(127, 1, "ThumpState", barricade, nil))
    clientZed._owner = {}
    clientZed._ownerPlayer = ownerPlayer
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)
    local validArgs = clientRt.clientCommands[1].args

    local serverRt = runtime({ server = true, logLevel = 5 })
    local spoofCases = {
        { name = "target type", values = { targetType = "IsoWindow" } },
        { name = "coordinates", values = { targetX = 150 } },
        { name = "material", values = { mat = "METAL" } },
        { name = "base", values = { base = 0.17 } },
        { name = "object multiplier", values = { objectMult = 2, objectMultRaw = "2" } },
        { name = "owner", values = {}, wrongSender = true },
    }
    for index = 1, #spoofCases do
        local case = spoofCases[index]
        local args = copyTable(validArgs)
        args.id = 127 + index
        args.hitId = "spoof:" .. tostring(index)
        args.hp = 0.95
        for key, value in pairs(case.values) do args[key] = value end
        local serverZed = serverRt:addZombie(zombie(args.id, 1, "ZombieIdleState", nil, nil))
        serverZed._owner = {}
        serverZed._ownerPlayer = ownerPlayer
        local sender = case.wrongSender and player(nil) or ownerPlayer
        serverRt.events.OnClientCommand.fire("BHZ", "applyDamage", sender, args)
        assertNear(serverZed._health, 1,
            "removed-barricade fallback rejects spoofed " .. case.name)
    end
    flushLog(serverRt)
    local log = fileText(serverRt, "BHZDebug-server.log")
    assertEqual(countPlain(log, "RPC_VALIDATION_FALLBACK "), 0,
        "rejected barricade payloads never emit an accepted fallback record")
    assertEqual(#extractHitIds(log), 0,
        "rejected barricade payloads never reach damage application")
end

do
    local ownerPlayer = player(nil)
    local clientRt = runtime({ client = true, localPlayer = ownerPlayer })
    local clientWindow = target("IsoWindow")
    local clientZed = clientRt:addZombie(zombie(140, 1, "ThumpState", clientWindow, nil))
    clientZed._owner = {}
    clientZed._ownerPlayer = ownerPlayer
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)

    local firstRpc = clientRt.clientCommands[1]
    local secondRpc = clientRt.clientCommands[2]
    local serverRt = runtime({ server = true, logLevel = 5 })
    serverRt:addWorldObject(target("IsoWindow"))
    local serverZed = serverRt:addZombie(zombie(140, 1, "ZombieIdleState", nil, nil))
    serverZed._owner = {}
    serverZed._ownerPlayer = ownerPlayer
    serverRt.events.OnClientCommand.fire(firstRpc.module, firstRpc.command, ownerPlayer, firstRpc.args)
    serverRt.events.OnClientCommand.fire(secondRpc.module, secondRpc.command, ownerPlayer, secondRpc.args)
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)
    -- A third sound proves the two accepted entries were one-shot rather than
    -- leaving a broad square-level suppression flag behind.
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)

    assertNear(serverZed._health, 0.90,
        "two accepted direct hits apply exactly twice before their mirrors")
    assertEqual(#serverRt.serverCommands, 0,
        "direct-hit mirror FIFO never creates a routed command")
    flushLog(serverRt)
    local log = fileText(serverRt, "BHZDebug-server.log")
    assertEqual(countPlain(log, "CLIENT_DIRECT_MIRROR_SUPPRESSED "), 2,
        "two accepted direct hits consume exactly two mirror entries")
    local firstLine = findRecordLine(log, "CLIENT_DIRECT_MIRROR_SUPPRESSED",
        "hitId=" .. tostring(firstRpc.args.hitId))
    local secondLine = findRecordLine(log, "CLIENT_DIRECT_MIRROR_SUPPRESSED",
        "hitId=" .. tostring(secondRpc.args.hitId))
    local firstPosition = firstLine and string.find(log, firstLine, 1, true) or nil
    local secondPosition = secondLine and string.find(log, secondLine, 1, true) or nil
    assertEqual(firstPosition ~= nil and secondPosition ~= nil and firstPosition < secondPosition,
        true, "matching mirrors consume accepted direct hits in FIFO order")
end

do
    local localOwner = player(nil)
    local rt = runtime({ client = true, localPlayer = localOwner, timeMultiplier = 5, logLevel = 5 })
    local wall = target("IsoThumpable")
    local zed = rt:addZombie(zombie(11, 1, "ThumpState", wall, nil))
    zed._owner = {}
    zed._ownerPlayer = localOwner
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1,
        "owning client ignores both local and returned-server IsoThumpable sounds")
    assertEqual(#rt.clientCommands, 0,
        "owning client emits no direct IsoThumpable RPC before a server route")
    assertEqual(rt.getThumpMultiplierCalls(), 0,
        "IsoThumpable client callbacks never call the obsolete fast-forward helper")
    flushLog(rt)
    assertEqual(countPlain(fileText(rt, "BHZDebug-client.log"),
        "family=server_routed decision=await_server reason=await_server"), 2,
        "both indistinguishable owner callbacks explicitly await server authority")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, timeMultiplier = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(25, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1, "server defers delegated IsoDoor damage to the owner")
    assertEqual(#rt.serverCommands, 1, "server still routes delegated IsoDoor damage")
    assertNear(rt.serverCommands[1][4].dmg, 0.05,
        "delegated IsoDoor route does not infer the 5x game-time multiplier")
    assertEqual(rt.serverCommands[1][4].authorityFamily, "server_routed",
        "IsoDoor remains in the server-routed authority family")
    assertEqual(rt.serverCommands[1][4].eventCountModel, "per_callback",
        "IsoDoor route preserves the per-callback event model")
    assertEqual(rt.getThumpMultiplierCalls(), 0,
        "delegated IsoDoor routing never calls the obsolete fast-forward helper")
end

do
    local ownerPlayer = player(nil)
    local clientRt = runtime({ client = true, localPlayer = ownerPlayer, logLevel = 5 })
    local serverRt = runtime({ server = true, logLevel = 5 })
    local clientWall = target("IsoThumpable")
    local serverWall = target("IsoThumpable")
    local clientZed = clientRt:addZombie(zombie(12, 1, "ThumpState", clientWall, nil))
    local serverZed = serverRt:addZombie(zombie(12, 1, "ZombieIdleState", serverWall, nil))
    clientZed._owner = {}
    clientZed._ownerPlayer = ownerPlayer
    serverZed._owner = {}
    serverZed._ownerPlayer = ownerPlayer

    -- Exact ordinary MP sequence: owner-local sound, server reconstruction of
    -- that packet, authoritative server Thump sound, then the returned sound on
    -- the owner. The server-side target is deliberately cleared before the
    -- second callback to model a thumpable that destroyed itself.
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)
    assertEqual(#serverRt.serverCommands, 0,
        "first delegated IsoThumpable callback waits for its authoritative pair")
    serverRt.events.OnTick.fire()
    serverZed._thumpTarget = nil
    serverRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, serverZed)
    clientRt.events.OnWorldSound.fire(100, 200, 0, 20, 20, clientZed)

    assertEqual(#serverRt.serverCommands, 1,
        "matched server IsoThumpable pair emits exactly one owner route")
    assertNear(clientZed._health, 1,
        "local and returned sounds never mutate owner health before the route")
    assertEqual(#clientRt.clientCommands, 0,
        "local and returned sounds never emit direct owner RPCs")

    local route = serverRt.serverCommands[1]
    assertEqual(route[4].authorityFamily, "server_routed",
        "delegated IsoThumpable route uses the server-routed family")
    assertNear(route[4].dmg, 0.05,
        "paired IsoThumpable route preserves one fixed callback damage unit")
    clientRt.events.OnServerCommand.fire(route[2], route[3], route[4])
    assertNear(clientZed._health, 0.95,
        "one paired IsoThumpable route damages the owner exactly once")
    assertEqual(#clientRt.clientCommands, 1,
        "owner acknowledges one paired IsoThumpable route")
    local ack = clientRt.clientCommands[1]
    serverRt.events.OnClientCommand.fire(ack.module, ack.command, ownerPlayer, ack.args)
    assertNear(serverZed._health, 0.95,
        "one paired IsoThumpable route converges server health exactly once")

    flushLog(serverRt)
    local serverLog = fileText(serverRt, "BHZDebug-server.log")
    assertContains(serverLog, "decision=await_pair reason=delegated_thumpable_pair_first",
        "server records the first delegated IsoThumpable callback as pending")
    assertContains(serverLog, "THUMPABLE_PAIR_MATCH schemaVersion=3",
        "server records the matched delegated IsoThumpable callback pair")
    assertContains(serverLog, "reason=delegated_thumpable_pair_complete",
        "server route records pair completion as its authority reason")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local wall = target("IsoThumpable")
    local zed = rt:addZombie(zombie(109, 1, "ZombieIdleState", wall, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    for _ = 1, 121 do rt.events.OnTick.fire() end
    assertEqual(#rt.serverCommands, 0,
        "unmatched delegated IsoThumpable callback expires without guessed damage")
    flushLog(rt)
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "THUMPABLE_PAIR_EXPIRED", "unmatched IsoThumpable pair expiry is logged")
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "action=skip_damage severity=WARN",
        "unmatched IsoThumpable pair fails closed with warning severity")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true })
    rt:addWorldObject(target("IsoDoor"))
    local zed = rt:addZombie(zombie(16, 1, "ZombieIdleState", nil, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 1, "server infers a delegated packet target from the sound square")
    assertEqual(rt.serverCommands[1][4].mat, "WOOD", "inferred server target drives damage classification")
end

do
    local rt = runtime({ server = true })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(17, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = nil
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 0, "server never broadcasts a routed hit without an owner player")
    zed._owner = nil
    rt.events.OnTick.fire()
    assertNear(zed._health, 0.95, "queued route applies locally when server authority returns")
end

do
    local ownerA = player(nil)
    local ownerB = player(nil)
    ownerB.getOnlineID = function() return 2 end
    local rt = runtime({ server = true, logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(106, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerA
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 1, "routed door hit is initially sent to owner A")

    zed._ownerPlayer = ownerB
    rt.events.OnTick.fire()
    assertEqual(#rt.serverCommands, 2,
        "pending routed door hit follows an ownership transfer to owner B")
    assertEqual(rt.serverCommands[2][1], ownerB,
        "ownership-transfer resend targets the new owner player")

    local staleArgs = rt.serverCommands[1][4]
    staleArgs.hp = 0.95
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerA, staleArgs)
    assertNear(zed._health, 1, "stale owner A acknowledgement is rejected")
    local currentArgs = rt.serverCommands[2][4]
    currentArgs.hp = 0.95
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerB, currentArgs)
    assertNear(zed._health, 0.95, "new owner B acknowledgement applies the routed hit once")
    flushLog(rt)
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "SERVER_ROUTE_RESEND", "ownership transfer is explicit in diagnostics")
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "reason=owner_changed", "ownership-transfer resend records its cause")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(107, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 1, "door route is sent before server authority returns")
    local originalHitId = rt.serverCommands[1][4].hitId
    zed._owner = nil
    zed._ownerPlayer = nil
    rt.events.OnTick.fire()
    assertNear(zed._health, 0.95,
        "sent-but-unacknowledged door route applies once when server authority returns")
    rt.events.OnServerFinishSaving.fire()
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "SERVER_ROUTE_APPLY_AFTER_AUTH_RETURN hitId=" .. tostring(originalHitId),
        "authority-return apply terminal retains the original hit ID")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(112, 1, "ZombieIdleState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    local originalHitId = rt.serverCommands[1][4].hitId
    zed._health = 0.95 -- normal owner sync arrived before the route acknowledgement
    zed._owner = nil
    zed._ownerPlayer = nil
    rt.events.OnTick.fire()
    assertNear(zed._health, 0.95,
        "authority return does not reapply a route already visible in server health")
    rt.events.OnServerFinishSaving.fire()
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "SERVER_ROUTE_ALREADY_OBSERVED_AFTER_AUTH_RETURN hitId=" .. tostring(originalHitId),
        "already-observed authority-return terminal retains the original hit ID")
end

do
    local sender = player(nil)
    local rt = runtime({ server = true, logLevel = 5 })
    local window = rt:addWorldObject(target("IsoWindow"))
    local zed = rt:addZombie(zombie(108, 1, "ZombieIdleState", window, nil))
    zed._owner = {}
    zed._ownerPlayer = nil
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", sender, {
        id = 108, dmg = 0.05, hp = 0.95, blood = 1, src = "thump", mat = "WOOD",
        targetX = 100, targetY = 200, targetZ = 0,
    })
    assertNear(zed._health, 1,
        "delegated RPC fails closed while getOwnerPlayer is unavailable")
    flushLog(rt)
    assertContains(fileText(rt, "BHZDebug-server.log"),
        "RPC_REJECT reason=owner_player_unavailable",
        "nil owner-player rejection is explicit in diagnostics")
end

do
    local rt = runtime({ server = true })
    local window = target("IsoWindow")
    local zed = rt:addZombie(zombie(26, 1, "ThumpState", window, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95, "server-owned IsoWindow damage remains local")
    assertEqual(#rt.serverCommands, 0, "server-owned IsoWindow damage is never routed")
end

do
    local rt = runtime({ server = true })
    local wall = target("IsoThumpable")
    local zed = rt:addZombie(zombie(111, 1, "ThumpState", wall, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 0.95,
        "server-owned IsoThumpable applies its one authoritative callback immediately")
    assertEqual(#rt.serverCommands, 0,
        "server-owned IsoThumpable does not wait for a delegated callback pair")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true, baseDamage = 100 })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(13, 2, "ThumpState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    local routedArgs = rt.serverCommands[1][4]
    routedArgs.hp = 1
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerPlayer, routedArgs)
    assertNear(zed._health, 1, "valid 1.0 HP routed damage is not clamped to 0.5")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(15, 0.05, "ThumpState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    local routedArgs = rt.serverCommands[1][4]
    zed._health = 0
    routedArgs.hp = 0
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerPlayer, routedArgs)
    assertEqual(zed._killed, true, "server finalizes a routed kill after zero-health owner sync")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true })
    rt:addWorldObject(target("IsoThumpable"))
    local zed = rt:addZombie(zombie(18, 1, "ZombieIdleState", nil, nil))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerPlayer, {
        id = 18, dmg = 0.05, hp = 0.95, blood = 1, src = "thump", mat = "WOOD",
        targetX = 100, targetY = 200, targetZ = 0,
    })
    assertNear(zed._health, 1,
        "server rejects direct IsoThumpable RPCs that bypass paired server routing")
end

do
    local ownerPlayer = player(nil)
    local rt = runtime({ server = true })
    local car = vehicle()
    local zed = rt:addZombie(zombie(19, 1, "ZombieIdleState", nil, player(car)))
    zed._owner = {}
    zed._ownerPlayer = ownerPlayer
    rt.events.OnClientCommand.fire("BHZ", "applyDamage", ownerPlayer, {
        id = 19, dmg = 0.1875, hp = 0.8125, blood = 1.25, src = "vehicle", mat = "METAL",
        vehicleX = 99.5, vehicleY = 200.5, vehicleZ = 0,
    })
    assertNear(zed._health, 0.8125, "server validates a direct vehicle hit despite stale remote state")
end

do
    local localOwner = player(nil)
    local rt = runtime({ client = true, localPlayer = localOwner })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(14, 1, "ThumpState", door, nil))
    zed._owner = {}
    zed._ownerPlayer = localOwner
    local args = {
        id = 14, dmg = 0.05, blood = 1, src = "thump", mat = "WOOD",
        base = 0.05, materialMult = 1, objectMult = 1, objectMultRaw = "nil",
        timeScale = "1.00", target = "wall", event = "WorldSoundServerObserved", routeSeq = 7,
    }
    rt.events.OnServerCommand.fire("BHZ", "applyOwnedDamage", args)
    assertNear(zed._health, 0.95, "owning client applies server-routed damage")
    assertEqual(rt.clientCommands[1].args.routeSeq, 7, "route sequence is acknowledged to server")
end


-- Opt-in toughness scaling aligns tier means, not every individual health roll.
local function hitsToKill(rt, startingHealth)
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, startingHealth, "ThumpState", door, nil))
    local hits = 0
    while zed._health > 0 and hits < 1000 do
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        hits = hits + 1
    end
    return hits
end

do
    local fragile = hitsToKill(runtime({ baseDamage = 30, toughness = 3, scaleByToughness = true }), 0.65)
    local normal  = hitsToKill(runtime({ baseDamage = 30, toughness = 2, scaleByToughness = true }), 1.65)
    local tough   = hitsToKill(runtime({ baseDamage = 30, toughness = 1, scaleByToughness = true }), 3.65)
    assertEqual(normal, 6, "normal spawn mean needs the expected number of hits")
    assertEqual(fragile, normal, "scaled fragile mean needs the same hits as normal mean")
    assertEqual(tough, normal, "scaled tough mean needs the same hits as normal mean")
end

do
    local fragile = hitsToKill(runtime({ baseDamage = 30, toughness = 3, scaleByToughness = false }), 0.65)
    local tough   = hitsToKill(runtime({ baseDamage = 30, toughness = 1, scaleByToughness = false }), 3.65)
    assertEqual(fragile, 3, "disabling the scale restores raw fixed-HP behavior for fragile")
    assertEqual(tough, 13, "disabling the scale restores raw fixed-HP behavior for tough")
end

do
    local rt = runtime({ baseDamage = 30, scaleByToughness = true })
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1.0, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    local beforeChange = 1.0 - zed._health
    rt.env.SandboxVars.ZombieLore.Toughness = 3
    for _ = 1, 60 do rt.events.OnTick.fire() end
    local healthBefore = zed._health
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    local afterChange = healthBefore - zed._health
    assertNear(afterChange, beforeChange * 0.65 / 1.65,
        "a live ZombieLore change refreshes the opted-in scale without a reload")
end

do
    local rt = runtime({ baseDamage = 30, damageMode = 4 })
    local cases = {
        { label = "player barricade", object = target("IsoBarricade"), damaged = true },
        { label = "player wall built by the build system",
          object = target("IsoThumpable", { buildTable = {} }), damaged = true },
        { label = "modded buildable flagged dismantable only",
          object = target("IsoThumpable", { dismantable = true }), damaged = true },
        { label = "map fence with neither signal", object = target("IsoThumpable"), damaged = false },
        { label = "map door", object = target("IsoDoor"), damaged = false },
        { label = "map window", object = target("IsoWindow"), damaged = false },
    }
    for index, case in ipairs(cases) do
        local zed = rt:addZombie(zombie(-index, 1.0, "ThumpState", case.object, nil))
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        assertEqual(zed._health < 1.0, case.damaged,
            "player-built mode damage for " .. case.label)
    end
end

do
    local printedText = table.concat(runtime({ thumpOnConstruction = false }).printed, " ")
    assertContains(printedText, "Thump On Construction is OFF",
        "a world with construction thumping disabled warns that BHZ cannot work there")
end

do
    local printedText = table.concat(runtime({ thumpOnConstruction = false, damageMode = 3 }).printed, " ")
    assertEqual(string.find(printedText, "Thump On Construction is OFF", 1, true), nil,
        "the construction warning stays quiet when BHZ is disabled outright")
end

-- Source selection and conservative defaults: run the real handlers against
-- ordinary, built, moved, barricaded, and custom-multiplier targets.
do
    local cases = {
        { "wood barricade", "IsoBarricade", {}, {1, 2, 4, 5} },
        { "metal barricade", "IsoBarricade", {metal = true}, {1, 2, 4, 5} },
        { "map door", "IsoDoor", {}, {1, 2} },
        { "map window", "IsoWindow", {}, {1, 2} },
        { "door barricaded on the other side", "IsoDoor", {barricaded = true}, {1, 2} },
        { "map fence", "IsoThumpable", {}, {1, 2} },
        { "built wall", "IsoThumpable", {buildTable = {built = true}}, {1, 2, 4} },
        { "moved furniture", "IsoObject", {moved = true}, {2, 4} },
        { "unmoved furniture", "IsoObject", {}, {2} },
        { "custom map door", "IsoDoor", {modData = {BarricadeDamageMultiplier = 2}}, {1, 2, 6} },
        { "custom barricade", "IsoBarricade", {modData = {BarricadeDamageMultiplier = 2}}, {1, 2, 4, 5, 6} },
        { "custom wall", "IsoThumpable", {buildTable = {built = true}, modData = {BarricadeDamageMultiplier = 2}}, {1, 2, 4, 6} },
        { "custom zero damage", "IsoBarricade", {modData = {BarricadeDamageMultiplier = 0}}, {} },
    }
    for mode = 1, 6 do
        local rt = runtime({damageMode = mode, baseDamage = 0.5, vehicleBaseDamage = 5})
        for index, case in ipairs(cases) do
            local expected = false
            for _, allowed in ipairs(case[4]) do if allowed == mode then expected = true end end
            local zed = rt:addZombie(zombie(-index, 1, "ThumpState", target(case[2], case[3]), nil))
            rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
            assertEqual(zed._health < 1, expected, "mode " .. mode .. ": " .. case[1])
        end
        local car = vehicle()
        local zed = rt:addZombie(zombie(-99, 1, "AttackVehicleState", nil, player(car)))
        rt.events.OnZombieUpdate.fire(zed)
        zed._bumpFallType = "BHZVehicleHit"
        rt.events.OnZombieUpdate.fire(zed)
        rt.events.OnWorldSound.fire(0, 0, 0, 20, 20, car)
        assertNear(zed._health, (mode == 1 or mode == 2) and 0.9375 or 1,
            "mode " .. mode .. " respects vehicle eligibility at VehicleBaseDamage=5")
        assertEqual(zed._bumpFallType, nil, "mode " .. mode .. " clears vehicle marker")
    end
end

do
    local file = assert(io.open(corePath:gsub("lua[/\\]shared[/\\]BHZCore.lua$", "sandbox-options.txt"), "r"))
    local text = file:read("*a")
    file:close()
    local defaults = {}
    for name, body in text:gmatch("option BarricadesHurtZombies%.(%w+)%s*{(.-)}") do
        local value = body:match("default%s*=%s*([^,%s]+)")
        if value == "true" then defaults[name] = true
        elseif value == "false" then defaults[name] = false
        else defaults[name] = tonumber(value) end
    end
    assertNear(defaults.BaseDamage, 5, "packaged structure default removes 0.05 HP before multipliers")
    assertNear(defaults.VehicleBaseDamage, 5, "packaged vehicle default is conservative")
    assertEqual(defaults.DamageMode, 5, "packaged default is strict barricades only")
    assertEqual(defaults.ScaleByToughness, false, "packaged default preserves fixed HP and toughness")
    local rt = runtime()
    rt.env.SandboxVars.BarricadesHurtZombies = defaults
    rt.events.OnLoad.fire()
    local door = target("IsoDoor")
    local zed = rt:addZombie(zombie(-1, 1.655, "ThumpState", door, nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1.655, "fresh-world defaults leave an unbarricaded door harmless")
    zed._thumpTarget = target("IsoDoor", {resolvedTarget = target("IsoBarricade")})
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1.605, "fresh-world default follows the attacked barricade and removes 0.05 HP")
    defaults.DamageMode = 2
    zed._thumpTarget = door
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1.555, "changing source mode enables the next hit without waiting for a tick")
    rt.env.SandboxVars.BarricadesHurtZombies = {}
    rt.events.OnLoad.fire()
    zed._thumpTarget = target("IsoBarricade")
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 1.505, "missing sandbox fields use the same structure default")
end

do
    local normalHits = hitsToKill(runtime({baseDamage = 5}), 1.65)
    assertEqual(normalHits >= 33 and normalHits <= 34, true,
        "structure default needs about 33 actual hits for normal spawn-mean HP")
    local hits = hitsToKill(runtime({baseDamage = 0.5}), 1.65)
    assertEqual(hits >= 330 and hits <= 331, true,
        "custom structure value 0.5 remains honored rather than replaced by the default")
    local rt = runtime({baseDamage = 0.5, toughness = 1})
    local zed = rt:addZombie(zombie(-1, 3.65, "ThumpState", target("IsoBarricade"), nil))
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertNear(zed._health, 3.645, "missing scaling option does not change an existing world's damage")
    local random = runtime({baseDamage = 0.5, toughness = 4, scaleByToughness = true})
    local fragile = random:addZombie(zombie(-1, 0.65, "ThumpState", target("IsoBarricade"), nil))
    random.events.OnWorldSound.fire(100, 200, 0, 20, 20, fragile)
    assertNear(fragile._health, 0.645, "Random toughness preserves per-zombie variation with scaling enabled")
end

do
    local rt = runtime({server = true, logLevel = 5})
    local door = target("IsoDoor")
    door._square._objects[#door._square._objects + 1] = target("IsoWindow")
    door._square._objects[2]._square = door._square
    rt:addWorldObject(door)
    local zed = rt:addZombie(zombie(333, 1, "ZombieIdleState", nil, nil))
    zed._owner = {}
    zed._ownerPlayer = player(nil)
    rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
    assertEqual(#rt.serverCommands, 0, "server does not guess an attack target among different same-square objects")
    assertNear(zed._health, 1, "ambiguous target resolution leaves health untouched")
end

-- The fixture models vanilla taking the outfit snapshot inside Kill. The real
-- game renderer, loot contents, and corpse appearance still need a live test.
do
    for _, scenario in ipairs({"deferred", "initialized", "reanimated", "fake_dead", "no_id", "failure", "server"}) do
        local rt = runtime({baseDamage = 100, logLevel = 5, server = scenario == "server"})
        local zed = rt:addZombie(zombie(-1, 0.1, "ThumpState", target("IsoBarricade"), nil))
        local prepared = false
        local attempts = 0
        zed.isPersistentOutfitInit = function() return scenario == "initialized" end
        zed.isReanimatedPlayer = function() return scenario == "reanimated" end
        zed.wasFakeDead = function() return scenario == "fake_dead" end
        zed.getPersistentOutfitID = function() return scenario == "no_id" and 0 or 123 end
        zed.dressInPersistentOutfitID = function(_, id)
            attempts = attempts + 1
            if scenario == "failure" then error("outfit fixture failure") end
            assertEqual(id, 123, "deferred outfit keeps its existing identity")
            prepared = true
        end
        zed.Kill = function(self)
            self._outfitReadyAtKill = prepared
            self._health = 0
            self._killed = true
        end
        rt.events.OnWorldSound.fire(100, 200, 0, 20, 20, zed)
        assertEqual(zed._killed, true, scenario .. " still uses the normal kill path")
        assertEqual(zed._outfitReadyAtKill, scenario == "deferred", scenario .. " outfit treatment")
        assertEqual(attempts, (scenario == "deferred" or scenario == "failure") and 1 or 0,
            scenario .. " does not reroll or replace an existing outfit")
    end
end

-- Exercise the existing native-screen extension: installing the button never
-- mutates preferences; clicking stages fields and leaves saving to native UI.
do
    local controls = {}
    for _, key in ipairs({"BaseDamage", "VehicleBaseDamage", "DamageMode", "ScaleByToughness",
            "BloodEffects", "MetalMultiplier", "MetalHeavyMultiplier", "LightSpikeMultiplier",
            "HeavySpikeMultiplier", "ReinforcedMultiplier", "DebugMode", "LogLevel"}) do
        controls["BarricadesHurtZombies." .. key] = {
            text = "18", selected = key == "DamageMode" and 2 or {true}, y = 30,
            setText = function(self, text) self.text = text end,
            setY = function(self, y) self.y = y end,
            getY = function(self) return self.y end,
            getBottom = function(self) return self.y + 20 end,
        }
    end
    controls["BarricadesHurtZombies.LogLevel"].selected = 5
    local page = {settings = {{name = "BarricadesHurtZombies.BaseDamage"}}}
    local panel = {
        controls = controls, labels = {},
        getWidth = function() return 600 end,
        addChild = function() end,
        insertNewLineOfButtons = function() end,
        setScrollHeight = function() end,
    }
    local screen = {createPanel = function() return panel end}
    local nativeApplies, client = 0, false
    local appliedOptions = {
        {name="BarricadesHurtZombies.BaseDamage", value=0},
        {name="BarricadesHurtZombies.DamageMode", value=4},
        {name="BarricadesHurtZombies.ScaleByToughness", value=false},
        {name="OtherMod.Value", value=99},
    }
    local nativeOptions = {
        getNumOptions=function() return #appliedOptions end,
        getOptionByIndex=function(_, i)
            local option=appliedOptions[i+1]
            return {getName=function() return option.name end, getValue=function() return option.value end}
        end,
    }
    local env = setmetatable({
        isServer = function() return false end, isClient = function() return client end,
        getSandboxOptions=function() return nativeOptions end,
        SandboxVars={BarricadesHurtZombies={BaseDamage=18,DamageMode=2,ScaleByToughness=true},OtherMod={Value=7}},
        Events = {OnGameStart = event(), OnMainMenuEnter = event()},
        SandboxOptionsScreen = screen,
        ISServerSandboxOptionsUI = {createPanel = function() return panel end,
            onButtonApply=function() nativeApplies=nativeApplies+1 end},
        UIFont = {Small = 1}, getTextManager = function() return {getFontHeight = function() return 14 end} end,
        require = function() end, print = function() end,
        ISButton = {new = function(_, x, y, w, h, title, owner, callback)
            return {owner = owner, callback = callback, initialise = function() end,
                instantiate = function() end, getBottom = function() return y + h end}
        end},
    }, {__index = _G})
    assert(loadfile(corePath:gsub('BHZCore.lua$', 'BHZDefaultsUI.lua'), 't', env))()
    screen.createPanel({controls = controls}, page)
    assertEqual(controls['BarricadesHurtZombies.BaseDamage'].text, '18', 'button installation keeps custom damage')
    assertEqual(controls['BarricadesHurtZombies.DamageMode'].selected, 2, 'button installation keeps custom source mode')
    local button = panel.bhzDefaultsButton
    assertEqual(button ~= nil, true, 'native sandbox panel receives manual defaults control')
    button.callback(button.owner)
    assertNear(tonumber(controls['BarricadesHurtZombies.BaseDamage'].text), 5, 'manual restore stages structure damage 5')
    assertNear(tonumber(controls['BarricadesHurtZombies.VehicleBaseDamage'].text), 5, 'manual restore stages vehicle damage 5')
    assertEqual(controls['BarricadesHurtZombies.DamageMode'].selected, 5, 'manual restore stages barricades only')
    assertEqual(controls['BarricadesHurtZombies.ScaleByToughness'].selected[1], false, 'manual restore stages scaling off')
    assertEqual(controls['BarricadesHurtZombies.DebugMode'].selected[1], true, 'manual restore preserves debug preference')
    assertEqual(controls['BarricadesHurtZombies.LogLevel'].selected, 5, 'manual restore preserves log preference')
    env.Events.OnMainMenuEnter.fire()
    screen.createPanel({controls = controls}, page)
    assertEqual(panel.bhzDefaultsButton, button, 're-entering the menu does not duplicate the manual button')
    assertEqual(env.SandboxVars.BarricadesHurtZombies.BaseDamage,18,'staging defaults does not apply runtime values')
    env.ISServerSandboxOptionsUI:onButtonApply()
    assertEqual(nativeApplies,1,'native Apply still runs')
    assertEqual(env.SandboxVars.BarricadesHurtZombies.BaseDamage,0,'SP Apply propagates zero damage to runtime')
    assertEqual(env.SandboxVars.BarricadesHurtZombies.DamageMode,4,'SP Apply propagates source mode to runtime')
    assertEqual(env.SandboxVars.BarricadesHurtZombies.ScaleByToughness,false,'SP Apply propagates false values')
    assertEqual(env.SandboxVars.OtherMod.Value,7,'BHZ Apply wrapper preserves unrelated Lua options')
    client=true;appliedOptions[1].value=5
    env.ISServerSandboxOptionsUI:onButtonApply()
    assertEqual(nativeApplies,2,'MP retains the native Apply path')
    assertEqual(env.SandboxVars.BarricadesHurtZombies.BaseDamage,0,'MP waits for server synchronization')
end

io.write(string.format("BHZ core tests: %d passed, %d failed\n", passed, failed))
if failed > 0 then os.exit(1) end

--[[
    BHZ Debug Helper
    Only active when DebugMode is enabled in sandbox settings.
    Provides in-game diagnostic utilities for testing and troubleshooting
    the Barricades Hurt Zombies mod.

    Usage (from Lua console):
        BHZDebug.printConfig()          -- Show current mod configuration
        BHZDebug.printNearbyZombies()   -- List zombies within 3 tiles
        BHZDebug.printNearbyVehicles()  -- List vehicles within 5 tiles
        BHZDebug.printMaterialInfo()    -- Show material type of nearby thumpables
        BHZDebug.printPipelineState()   -- Explain active hit and MP paths
--]]

BHZDebug = {}

local function isDebugEnabled()
    local sv = SandboxVars
    if not sv or not sv.BarricadesHurtZombies then return false end
    return sv.BarricadesHurtZombies.DebugMode == true
end

-- Print current BHZ configuration summary
function BHZDebug.printConfig()
    if not isDebugEnabled() then
        print("[BHZDebug] Debug mode is not enabled in sandbox settings.")
        return
    end

    local sv = SandboxVars.BarricadesHurtZombies
    print("=== BHZ Configuration ===")
    print("  BaseDamage: " .. tostring(sv.BaseDamage) .. " (value / 100 fixed HP before multipliers)")
    print("  VehicleBaseDamage: " .. tostring(sv.VehicleBaseDamage) .. " (value / 100 fixed HP before multipliers)")
    print("  DamageMode: " .. tostring(sv.DamageMode))

    local modeNames = { [1] = "Normal (structures and vehicles)", [2] = "All objects",
        [3] = "Disabled", [4] = "Player-built and moved only",
        [5] = "Barricades only", [6] = "Modded defenses only" }
    print("  DamageMode meaning: " .. (modeNames[sv.DamageMode] or "Unknown"))

    print("  ScaleByToughness: " .. tostring(sv.ScaleByToughness == true))
    print("  MetalMultiplier: " .. tostring(sv.MetalMultiplier) .. "x")
    print("  MetalHeavyMultiplier: " .. tostring(sv.MetalHeavyMultiplier) .. "x")
    print("  LightSpikeMultiplier: " .. tostring(sv.LightSpikeMultiplier) .. "x")
    print("  HeavySpikeMultiplier: " .. tostring(sv.HeavySpikeMultiplier) .. "x")
    print("  ReinforcedMultiplier: " .. tostring(sv.ReinforcedMultiplier) .. "x")

    print("  BloodEffects: " .. tostring(sv.BloodEffects))
    print("  ThumpDamageCooldown: deprecated, ignored")
    print("  VehicleDamageCooldown: deprecated, ignored")

    print("  DebugMode: " .. tostring(sv.DebugMode))
    print("  VehicleDebugMode: " .. tostring(sv.VehicleDebugMode))
    print("  LogLevel: " .. tostring(sv.LogLevel))
    print("========================")
end

-- Print information about all zombies within a radius of the player
function BHZDebug.printNearbyZombies()
    if not isDebugEnabled() then
        print("[BHZDebug] Debug mode is not enabled.")
        return
    end

    local player = getPlayer()
    if not player then
        print("[BHZDebug] No player found.")
        return
    end

    local sq = player:getSquare()
    if not sq then
        print("[BHZDebug] Player has no square.")
        return
    end

    local cell = sq:getCell()
    if not cell then
        print("[BHZDebug] No cell available.")
        return
    end

    local px, py, pz = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    local count = 0
    local radius = 3

    print("=== Nearby Zombies (radius " .. radius .. ") ===")

    for ox = -radius, radius do
        for oy = -radius, radius do
            local sqr = cell:getGridSquare(px + ox, py + oy, pz)
            if sqr then
                local mo = sqr:getMovingObjects()
                if mo then
                    for i = 0, mo:size() - 1 do
                        local obj = mo:get(i)
                        if obj and instanceof(obj, "IsoZombie") then
                            count = count + 1
                            local hp = obj:getHealth()
                            local alive = obj:isAlive()
                            local id = obj:getOnlineID()
                            local target = obj:getThumpTarget()
                            local state = "unknown"
                            if obj.getCurrentStateName then
                                state = obj:getCurrentStateName() or "nil"
                            elseif obj.getCurrentState then
                                state = tostring(obj:getCurrentState())
                            end

                            local targetStr = "none"
                            if target then
                                if instanceof(target, "BaseVehicle") then
                                    targetStr = "Vehicle"
                                elseif instanceof(target, "IsoThumpable") then
                                    targetStr = "IsoThumpable"
                                elseif instanceof(target, "IsoBarricade") then
                                    targetStr = "IsoBarricade"
                                else
                                    targetStr = tostring(target)
                                end
                            end

                            local vehicleMarker = "unavailable"
                            if obj.getBumpFallType then
                                local okMarker, marker = pcall(obj.getBumpFallType, obj)
                                if okMarker then vehicleMarker = tostring(marker) end
                            end
                            print(string.format(
                                "  #%d: id=%d hp=%.3f alive=%s state=%s vehicleMarker=%s target=%s pos=(%.1f,%.1f)",
                                count, id, hp, tostring(alive), state, vehicleMarker, targetStr,
                                obj:getX(), obj:getY()
                            ))
                        end
                    end
                end
            end
        end
    end

    if count == 0 then
        print("  No zombies found nearby.")
    end
    print("Total: " .. count .. " zombies")
    print("========================")
end

-- Print information about nearby vehicles
function BHZDebug.printNearbyVehicles()
    if not isDebugEnabled() then
        print("[BHZDebug] Debug mode is not enabled.")
        return
    end

    local player = getPlayer()
    if not player then
        print("[BHZDebug] No player found.")
        return
    end

    local sq = player:getSquare()
    if not sq then
        print("[BHZDebug] Player has no square.")
        return
    end

    local cell = sq:getCell()
    if not cell then
        print("[BHZDebug] No cell available.")
        return
    end

    local vehicles = cell:getVehicles()
    if not vehicles then
        print("[BHZDebug] No vehicle list available.")
        return
    end

    local px, py = player:getX(), player:getY()
    local radius = 5
    local count = 0

    print("=== Nearby Vehicles (radius " .. radius .. ") ===")

    for i = 0, vehicles:size() - 1 do
        local v = vehicles:get(i)
        if v and instanceof(v, "BaseVehicle") and v.getX and v.getY then
            local vx, vy = v:getX(), v:getY()
            local dx = px - vx
            local dy = py - vy
            local dist = math.sqrt(dx * dx + dy * dy)

            if dist <= radius then
                count = count + 1
                local script = v:getScript()
                local vtype = "unknown"
                if script and script.getName then
                    vtype = script:getName() or "unknown"
                end

                local angleMethod = v.getAngleZ or v.getAngle
                local angle = "N/A"
                if angleMethod then
                    local a = angleMethod(v)
                    if a then
                        angle = string.format("%.2f", a)
                    end
                end

                print(string.format(
                    "  #%d: type=%s pos=(%.1f,%.1f) angle=%s dist=%.2f",
                    count, vtype, vx, vy, angle, dist
                ))

                -- List damageable parts
                local okPartCount, partCount = pcall(v.getPartCount, v)
                if okPartCount and partCount then
                    local partNames = {}
                    for j = 0, partCount - 1 do
                        local part = v:getPartByIndex(j)
                        if part then
                            local pid = part:getId()
                            if pid then
                                partNames[#partNames + 1] = pid
                            end
                        end
                    end
                    if #partNames > 0 then
                        print("    Parts: " .. table.concat(partNames, ", "))
                    end
                end
            end
        end
    end

    if count == 0 then
        print("  No vehicles found nearby.")
    end
    print("Total: " .. count .. " vehicles")
    print("========================")
end

local SOUND_PREFIX_MATERIAL = {
    WoodDoor = "WOOD", MetalDoor = "METAL", PrisonMetalDoor = "METAL_HEAVY",
    MetalGate = "METAL", MetalPoleGate = "METAL", MetalPoleGateDouble = "METAL",
    GarageDoor = "METAL_HEAVY", SlidingGlassDoor = "WOOD",
}

local THUMP_SOUND_MATERIAL = {
    ZombieThumpWood = "WOOD", ZombieThumpGeneric = "WOOD",
    ZombieThumpWindow = "WOOD", ZombieThumpWindowExtra = "WOOD",
    ZombieThumpMetal = "METAL", ZombieThumpMetalPoleGate = "METAL",
    ZombieThumpMetalPoleFence = "METAL", ZombieThumpChainlinkFence = "METAL",
    ZombieThumpGarageDoor = "METAL_HEAVY",
}

local function getSpriteProperty(object, property)
    local okSprite, sprite = pcall(object.getSprite, object)
    if not okSprite or not sprite then return nil end
    local okProps, props = pcall(sprite.getProperties, sprite)
    if not okProps or not props then return nil end
    local okHas, has = pcall(props.has, props, property)
    if not okHas or not has then return nil end
    local okValue, value = pcall(props.get, props, property)
    return okValue and value or nil
end

local function detectMaterial(object)
    if instanceof(object, "IsoBarricade") then
        local okMetal, metal = pcall(object.isMetal, object)
        local okBars, bars = pcall(object.isMetalBar, object)
        return (okMetal and metal or okBars and bars) and "METAL" or "WOOD"
    end
    if instanceof(object, "IsoWindow") then return "WOOD" end
    if instanceof(object, "IsoDoor") then
        local ok, prefix = pcall(object.getSoundPrefix, object)
        return ok and SOUND_PREFIX_MATERIAL[prefix] or "WOOD"
    end
    if instanceof(object, "IsoThumpable") then
        local okDoor, isDoor = pcall(object.isDoor, object)
        if okDoor and isDoor then
            local ok, prefix = pcall(object.getSoundPrefix, object)
            return ok and SOUND_PREFIX_MATERIAL[prefix] or "WOOD"
        end
        local thumpSound = getSpriteProperty(object, "ThumpSound")
        if thumpSound and THUMP_SOUND_MATERIAL[thumpSound] then
            return THUMP_SOUND_MATERIAL[thumpSound]
        end
        local okSprite, sprite = pcall(object.getSprite, object)
        local okName, spriteName = false, nil
        if okSprite and sprite then okName, spriteName = pcall(sprite.getName, sprite) end
        local lower = okName and spriteName and string.lower(tostring(spriteName)) or ""
        if string.find(lower, "chainlink", 1, true)
           or string.find(lower, "metal", 1, true)
           or string.find(lower, "bars", 1, true) then return "METAL" end
    end
    return "WOOD"
end

-- Print material type information for nearby thumpable objects
function BHZDebug.printMaterialInfo()
    if not isDebugEnabled() then
        print("[BHZDebug] Debug mode is not enabled.")
        return
    end

    local player = getPlayer()
    if not player then
        print("[BHZDebug] No player found.")
        return
    end

    local sq = player:getSquare()
    if not sq then
        print("[BHZDebug] Player has no square.")
        return
    end

    local cell = sq:getCell()
    if not cell then
        print("[BHZDebug] No cell available.")
        return
    end

    local px, py, pz = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    local radius = 2
    local count = 0

    print("=== Nearby Thumpable Materials (radius " .. radius .. ") ===")

    for ox = -radius, radius do
        for oy = -radius, radius do
            local sqr = cell:getGridSquare(px + ox, py + oy, pz)
            if sqr then
                local objects = sqr:getObjects()
                if objects then
                    for i = 0, objects:size() - 1 do
                        local obj = objects:get(i)
                        if obj then
                            local objType = "Other"
                            local material = "N/A"
                            local hasCustomMult = false
                            local customMult = nil

                            if instanceof(obj, "IsoThumpable")
                               or instanceof(obj, "IsoBarricade")
                               or instanceof(obj, "IsoDoor")
                               or instanceof(obj, "IsoWindow") then
                                if instanceof(obj, "IsoBarricade") then objType = "IsoBarricade"
                                elseif instanceof(obj, "IsoDoor") then objType = "IsoDoor"
                                elseif instanceof(obj, "IsoWindow") then objType = "IsoWindow"
                                else objType = "IsoThumpable" end
                                material = detectMaterial(obj)

                                if obj.getModData then
                                    local okData, md = pcall(obj.getModData, obj)
                                    if okData and md and md.BarricadeDamageMultiplier ~= nil then
                                        hasCustomMult = true
                                        customMult = md.BarricadeDamageMultiplier
                                    end
                                end

                                count = count + 1
                                local line = string.format(
                                    "  #%d: %s at (%d,%d) material=%s",
                                    count, objType, px + ox, py + oy, material
                                )
                                if hasCustomMult then line = line .. " customMult=" .. tostring(customMult) end
                                print(line)
                            end
                        end
                    end
                end
            end
        end
    end

    if count == 0 then
        print("  No thumpable objects found nearby.")
    end
    print("Total: " .. count .. " thumpable objects")
    print("========================")
end

function BHZDebug.printPipelineState()
    if not isDebugEnabled() then
        print("[BHZDebug] Debug mode is not enabled.")
        return
    end

    print("=== BHZ Damage Pipeline ===")
    print("  Gameplay cooldown settings are deprecated and inactive.")
    print("  Structures: one BHZ hit per real B42.20 ThumpFrame/OnWorldSound callback.")
    print("  Structure event model: eventCountModel=per_callback; timeScale=1.00.")
    print("  Structure callbacks carry authority/origin, correlation key, and target health telemetry.")
    print("  Vehicles: exact B42.20 AnimSet marker plus vanilla BaseVehicle thump world sound.")
    print("  Vehicle marker: BumpFallType=BHZVehicleHit, restored after consumption.")
    print("  MP windows/barricades: owning-client direct; delegated server mirrors are ignored.")
    print("  MP doors: server-routed to the current zombie owner.")
    print("  MP remote-owned IsoThumpable: owner awaits; server pairs callbacks before one route.")
    print("  MP listen-owned IsoThumpable: host pairs callbacks, then applies once locally without RPC.")
    print("  MP IsoThumpable unmatched pair halves expire fail-closed without damage.")
    print("  MP ACK: server validates route sequence, current owner, and nearby target coordinates.")
    local sv = SandboxVars
    if sv and sv.BarricadesHurtZombies then
        print("    ThumpDamageCooldown stored value: " .. tostring(sv.BarricadesHurtZombies.ThumpDamageCooldown))
        print("    VehicleDamageCooldown stored value: " .. tostring(sv.BarricadesHurtZombies.VehicleDamageCooldown))
    else
        print("    (sandbox settings not available)")
    end
    print("========================")
end

-- Retain the old console helper name for existing testing notes.
BHZDebug.printCooldowns = BHZDebug.printPipelineState

-- Initialization: runs on game load, prints a banner if debug is enabled
local function initDebug()
    if not isDebugEnabled() then return end

    print("========================================")
    print("[BHZDebug] Debug helper loaded.")
    print("[BHZDebug] Available commands:")
    print("  BHZDebug.printConfig()")
    print("  BHZDebug.printNearbyZombies()")
    print("  BHZDebug.printNearbyVehicles()")
    print("  BHZDebug.printMaterialInfo()")
    print("  BHZDebug.printPipelineState()")
    print("========================================")

    -- Auto-print config on load
    BHZDebug.printConfig()
end

if Events.OnLoad then
    Events.OnLoad.Add(initDebug)
end

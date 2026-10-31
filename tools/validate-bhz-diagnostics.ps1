param(
    [string]$CorePath = "BarricadesHurtZombiesB42/Contents/mods/BarricadesHurtZombies/42/media/lua/shared/BHZCore.lua"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $CorePath)) {
    Write-Error "Missing BHZCore.lua at $CorePath"
}

$text = Get-Content -LiteralPath $CorePath -Raw
$required = @(
    "TICK side=%s",
    "CALC %s side=%s",
    "event=%s",
    "hit=%s",
    "formula=%s",
    "readableFormula=(%s)",
    "base=%.4f",
    "materialMult=%.3f",
    "objectMult=%s",
    "computedDmg=%.4f",
    "actualRemoved=%.4f",
    "oldHp=%.3f",
    "newHp=%.3f",
    "hpAfter=%.3f",
    "ticksToKill=%s",
    "totalComputed=%.4f",
    "totalRemoved=%.4f",
    "cooldown=%s",
    "effectiveCooldown=%s",
    "timeScale=%s",
    "eventCountModel=%s",
    "target=[%s]",
    "vehicle=[%s]",
    "part=%s",
    "ZombieLore.Toughness",
    '"Environment"',
    '"Sandbox"',
    '"ZombieLore"',
    '"Mods"',
    "activeMods=[",
    "realHitRequired=true",
    "debugMode=%s",
    "vehicleDebug=%s",
    "debugFile=%s",
    "registered onLoad=%s onWorldSound=%s onZombieUpdate=%s onTick=%s onClientCommand=%s onServerCommand=%s",
    'DEBUG_LOG_FILE_PREFIX = "BHZDebug"',
    'debugLogFile = DEBUG_LOG_FILE_PREFIX .. "-" .. side',
    "BHZ.logToFile(output)",
    "Format: ts=<getTimestampMs> [BHZCore/<category>] EVENT key=value ...",
    "LOG_SCHEMA_VERSION = 3",
    "DEBUG_LOG_FLUSH_LINE_LIMIT",
    "DEBUG_LOG_MAX_SEGMENT_BYTES",
    "flushDebugLogBuffer",
    '" severity="',
    "LOGGING_DISABLED",
    "writeDebugSessionHeader",
    "BHZDebug sessionStart schemaVersion=%s ts=%s sessionId=%s runtimeId=%s worldId=%s segment=%s",
    "logLevel=%s logSeverity=%s logLevelInternal=%s",
    "BHZDebug sessionEnd schemaVersion=%s ts=%s runtimeId=%s worldId=%s reason=%s",
    "BHZDebug sessionCheckpoint schemaVersion=%s ts=%s runtimeId=%s worldId=%s reason=%s",
    "diagnosticsLifecycleEnded",
    "flushDiagnosticsAtLifecycleEnd",
    'flushDiagnosticsAtSaveCheckpoint("post_save")',
    'flushDiagnosticsAtSaveCheckpoint("server_finish_saving")',
    "emitDiagnosticsSnapshot",
    "HIT_APPLY schemaVersion=%s runtimeId=%s worldId=%s hitId=%s",
    "HEALTH_VERIFY hitId=%s",
    "warnIfLegacyStructureDamage",
    "matches the legacy v2.0 default",
    "wood=%.4fHP metal=%.4fHP@1x"
)

$behaviorRequired = @(
    "local DAMAGE_MODE",
    "DAMAGE_MODE = mode",
    "SKIP_ZERO_DAMAGE side=%s",
    "Events.OnWorldSound.Add(onWorldSound)",
    "WorldSoundThumpState",
    "WorldSoundServerObserved",
    "getStructureAuthorityFamily",
    "pendingDelegatedThumpablePairs",
    "THUMPABLE_PAIR_WAIT",
    "THUMPABLE_PAIR_MATCH",
    "THUMPABLE_PAIR_EXPIRED",
    "THUMPABLE_PAIR_AMBIGUOUS",
    "targetToken=%s",
    "delegated_thumpable_pair_first",
    "delegated_thumpable_pair_complete",
    'return nil, "await_server", family',
    'return "pair_local", "listen_owned_thumpable_pair", family',
    '":structure:"',
    '":vehicle:"',
    'eventCountModel = "per_callback"',
    'return "client_direct"',
    'return "server_routed"',
    'return nil, "delegated_client_direct", family',
    "STRUCTURE_SIGNAL schemaVersion=%s runtimeId=%s signalId=%s",
    "AUTHORITY_INVARIANT signalId=%s",
    "inferStructureTargetFromSoundSquare",
    "SERVER_TARGET_INFERRED",
    "pendingServerRouteCommands",
    "SERVER_ROUTE_APPLY_AFTER_AUTH_RETURN",
    "SERVER_ROUTE_ALREADY_OBSERVED_AFTER_AUTH_RETURN",
    "SERVER_ROUTE_APPLY_AFTER_AUTH_RETURN hitId=%s key=%s dmg=%s",
    "SERVER_ROUTE_ALREADY_OBSERVED_AFTER_AUTH_RETURN hitId=%s key=%s dmg=%s",
    "coordinatesAreNearZombie",
    "targetX",
    "vehicleX",
    "pcall(zombie.Kill, zombie, nil, BHZ.BLOOD_ENABLED)",
    "KILL_FINALIZE_FAILED",
    'wasLogEnabled and "runtime_change" or "runtime_enable"',
    "VehicleAnimSetMarker+WorldSound",
    "VEHICLE_DMG     = 0.05",
    "VehicleBaseDamage, 5, 0, 100",
    "VEHICLE_MARKER_HIT schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s",
    "VEHICLE_MARKER_QUEUED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s",
    "VEHICLE_MARKER_EXPIRED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s",
    "VEHICLE_MARKER_SUPERSEDED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s replacementHitId=%s",
    "VEHICLE_MARKER_REJECTED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s signalId=%s",
    "VEHICLE_HIT_MARKER",
    "VEHICLE_SOUND_WINDOW_TICKS",
    "pendingVehicleMarkersByVehicle",
    "vehicleSignalsMatch",
    "tableHasEntries",
    "signal=AnimSetMarker+WorldSound",
    "getBumpFallType",
    "setBumpFallType",
    "local candidateKey = zombie",
    "HIT_SIGNAL_UNAVAILABLE src=%s status=%s action=skip_damage",
    "RPC_REJECT reason=",
    "RPC_VALIDATION_FALLBACK schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s player=%s zombie=%s targetType=%s resolvedTargetType=%s",
    "CLIENT_DIRECT_MIRROR_EXPECTED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s",
    "CLIENT_DIRECT_MIRROR_SUPPRESSED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s mirrorSignalId=%s",
    "CLIENT_DIRECT_MIRROR_EXPIRED schemaVersion=%s runtimeId=%s worldId=%s hitId=%s clientHitSeq=%s rpcSignalId=%s",
    "onServerFinishSaving=%s",
    '"none"',
    'effectiveCooldown = "0.0"',
    'timeScale = "1.00"'
)

$forbidden = @(
    "fallback=state_cooldown",
    "state-plus-cooldown behavior",
    "getVanillaThumpDamageMultiplier",
    "ThumpState.getFastForwardDamageMultiplier",
    "structureDamageTickByZombie",
    "same_runtime_tick",
    "vanillaTimeMult",
    "timeScale = string.format",
    '"fallback:"',
    "SKIP_COOLDOWN side=%s zombie=%s hp=%.3f delta=%s cooldown=%s effectiveCooldown=%.1f timeScale=%.2f target=[%s]",
    "SKIP_COOLDOWN side=%s zombie=%s hp=%.3f delta=%s cooldown=%s effectiveCooldown=%.1f timeScale=%.2f vehicle=[%s]",
    "cooldownLabel = usesHitFrame",
    "THUMP_COOLDOWN",
    "DAMAGE_COOLDOWN",
    "readZombieThumpCondition",
    "shouldProcessStructureHit",
    "shouldProcessVehicleHit",
    "ZombieThumpCondition",
    "VehicleWindowDamage",
    "VehiclePartDamage",
    'sendServerCommand("BHZ", "applyOwnedDamage"',
    "pcall(zombie.Kill, zombie, zombie)",
    "SERVER_RPC_COOLDOWN",
    "getActionContext",
    "hasEventOccurred",
    "THUMPFRAME_GATE_UNAVAILABLE",
    "readZombieThumpFlag",
    "preThumpFlag",
    "FreshThumpFlag",
    "VehicleWorldSound+PartDelta",
    "VehicleAnimSetMarker+PartDelta",
    "AnimSetMarker+PartDelta",
    "missing_pre_hit_candidate",
    "missing_part_or_window",
    "next(bucket)",
    "local candidateKey = tostring(zombie)",
    "latestSet.previous",
    '"hitframe"',
    "getUsername",
    "getDisplayName",
    "tostring(owner)"
)

$structureStart = $text.IndexOf("local function calculateStructureDamage")
$vehicleStart = $text.IndexOf("local function calculateVehicleDamage", $structureStart + 1)
if ($structureStart -lt 0 -or $vehicleStart -le $structureStart) {
    Write-Error "Unable to isolate calculateStructureDamage for the B42.20 event-model contract"
}
$structureText = $text.Substring($structureStart, $vehicleStart - $structureStart)
$structureRequired = @(
    # The contract is base x materialMult x objectMult with no time term.
    # v2.3.0 scales the base by ZombieLore.Toughness before that product.
    'local scaledBase = BHZ.THUMP_DMG * Tuning.toughnessScale',
    'local damage = scaledBase * materialMultiplier * objectMultiplier',
    'eventCountModel = "per_callback"',
    'timeScale = "1.00"'
)
$structureForbidden = @(
    "timeMultiplier",
    "getVanillaThumpDamageMultiplier",
    "vanillaTimeMult"
)

$debugVehiclePatterns = @(
    '(?s)logAt\(LOG_LEVELS\.DEBUG,\s*"Vehicle",\s*string\.format\(\s*"VEHICLE_MARKER_HIT',
    '(?s)logAt\(LOG_LEVELS\.DEBUG,\s*"Vehicle",\s*string\.format\(\s*"VEHICLE_WORLD_SOUND',
    '(?s)logAt\(LOG_LEVELS\.DEBUG,\s*"Vehicle",\s*string\.format\(\s*"VEHICLE_MARKER_QUEUED'
)

$missing = @()
foreach ($needle in $required) {
    if (-not $text.Contains($needle)) {
        $missing += $needle
    }
}

foreach ($needle in $behaviorRequired) {
    if (-not $text.Contains($needle)) {
        $missing += $needle
    }
}

foreach ($needle in $structureRequired) {
    if (-not $structureText.Contains($needle)) {
        $missing += "structure-contract:$needle"
    }
}

foreach ($pattern in $debugVehiclePatterns) {
    if ($text -notmatch $pattern) {
        $missing += "debug-regex:$pattern"
    }
}

$presentForbidden = @()
foreach ($needle in $forbidden) {
    if ($text.Contains($needle)) {
        $presentForbidden += $needle
    }
}

foreach ($needle in $structureForbidden) {
    if ($structureText.Contains($needle)) {
        $presentForbidden += "structure-contract:$needle"
    }
}

if ($missing.Count -gt 0) {
    Write-Error ("Missing required diagnostic fields: " + ($missing -join ", "))
}

if ($presentForbidden.Count -gt 0) {
    Write-Error ("Forbidden fallback markers still present: " + ($presentForbidden -join ", "))
}

$coreDir = Split-Path -Parent $CorePath
$mediaRoot = Split-Path -Parent (Split-Path -Parent $coreDir)
$animRoot = Join-Path $mediaRoot "AnimSets/zombie/attackvehicle"
foreach ($name in @("thump.xml", "thumpSmallCar.xml")) {
    $animPath = Join-Path $animRoot $name
    if (-not (Test-Path -LiteralPath $animPath)) {
        Write-Error "Missing vehicle hit-marker AnimSet: $animPath"
    }
    $xml = [xml](Get-Content -LiteralPath $animPath -Raw)
    $events = @($xml.animNode.m_Events)
    if (@($events | Where-Object { $_.m_EventName -eq "ThumpFrame" }).Count -ne 1) {
        Write-Error "Expected one vanilla ThumpFrame in $animPath"
    }
    if (@($events | Where-Object {
        $_.m_EventName -eq "SetVariable" -and
        $_.m_ParameterValue -eq "BumpFallType=BHZVehicleHit"
    }).Count -ne 1) {
        Write-Error "Expected one BHZ vehicle hit marker in $animPath"
    }
}

Write-Host "BHZ diagnostics validation passed."

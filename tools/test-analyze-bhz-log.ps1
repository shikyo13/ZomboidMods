[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

$toolsRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$analyzer = Join-Path $toolsRoot "analyze-bhz-log.ps1"
$fixtures = Join-Path $toolsRoot "fixtures/bhz-logs"
$shell = (Get-Process -Id $PID).Path
$passed = 0
$failed = 0

function Invoke-AnalyzerFixture {
    param(
        [string[]]$Paths,
        [string[]]$ExtraArguments,
        [switch]$Json
    )

    $arguments = @("-NoProfile", "-File", $analyzer, "-Path") + $Paths
    if ($ExtraArguments) {
        $arguments += $ExtraArguments
    }
    if ($Json) {
        $arguments += "-Json"
    }
    $output = & $shell @arguments 2>&1 | Out-String
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output = $output
    }
}

function Assert-Analyzer {
    param(
        [string]$Name,
        [bool]$Condition,
        [string]$Details
    )

    if ($Condition) {
        $script:passed++
        Write-Output "PASS: $Name"
    } else {
        $script:failed++
        Write-Output "FAIL: $Name"
        Write-Output $Details
    }
}

$legacyClean = Join-Path $fixtures "legacy-clean.log"
$legacyDuplicate = Join-Path $fixtures "legacy-issue11-duplicate.log"
$legacyMirrorClient = Join-Path $fixtures "legacy-mirror-client.log"
$legacyMirrorServer = Join-Path $fixtures "legacy-mirror-server.log"
$legacyHeaderless = Join-Path $fixtures "legacy-headerless.log"
$schemaClean = Join-Path $fixtures "schema-v2-clean.log"
$schemaMissing = Join-Path $fixtures "schema-v2-missing-metadata.log"
$schemaAuthorityViolation = Join-Path $fixtures "schema-v2-authority-violation.log"
$schemaV3RotationBase = Join-Path $fixtures "schema-v3-rotation-base.log"
$schemaV3RotationPart2 = Join-Path $fixtures "schema-v3-rotation-part2.log"
$schemaV3AuthorityValid = Join-Path $fixtures "schema-v3-authority-valid.log"
$schemaV3Error = Join-Path $fixtures "schema-v3-error.log"
$schemaV3VehicleIds = Join-Path $fixtures "schema-v3-vehicle-ids.log"
$schemaV3VehicleMissingIds = Join-Path $fixtures "schema-v3-vehicle-missing-ids.log"
$schemaV3Multiworld = Join-Path $fixtures "schema-v3-multiworld.log"
$schemaV3RpcClient = Join-Path $fixtures "schema-v3-rpc-client.log"
$schemaV3RpcServer = Join-Path $fixtures "schema-v3-rpc-server.log"
$schemaV3RpcIncomplete = Join-Path $fixtures "schema-v3-rpc-incomplete.log"
$schemaV3HealthIncomplete = Join-Path $fixtures "schema-v3-health-incomplete.log"
$schemaV3ContinuationOnly = Join-Path $fixtures "schema-v3-continuation-only.log"
$schemaV3ThumpablePair = Join-Path $fixtures "schema-v3-thumpable-pair.log"
$schemaV3ThumpableExpired = Join-Path $fixtures "schema-v3-thumpable-expired.log"
$schemaV3SessionEndConflict = Join-Path $fixtures "schema-v3-session-end-conflict.log"
$schemaV3SessionEndMissing = Join-Path $fixtures "schema-v3-session-end-missing.log"
$schemaV3SessionEndTruncated = Join-Path $fixtures "schema-v3-session-end-truncated.log"
$schemaV3SessionEndStale = Join-Path $fixtures "schema-v3-session-end-stale.log"
$schemaV3ServerCheckpointBase = Join-Path $fixtures "schema-v3-server-checkpoint-base.log"
$schemaV3ServerCheckpointPart2 = Join-Path $fixtures "schema-v3-server-checkpoint-part2.log"
$schemaV3ServerCheckpointStale = Join-Path $fixtures "schema-v3-server-checkpoint-stale.log"
$schemaV3RouteAuthReturn = Join-Path $fixtures "schema-v3-route-auth-return.log"
$schemaV3RouteMultiworldCollision = Join-Path $fixtures "schema-v3-route-multiworld-collision.log"
$schemaV3RpcRejectTransientServer = Join-Path $fixtures "schema-v3-rpc-reject-transient-server.log"
$schemaV3RpcRejectInvalidServer = Join-Path $fixtures "schema-v3-rpc-reject-invalid-server.log"
$schemaV3RpcTerminalConflictServer = Join-Path $fixtures "schema-v3-rpc-terminal-conflict-server.log"
$schemaV3RuntimeChangeRotationBase = Join-Path $fixtures "schema-v3-runtime-change-rotation-base.log"
$schemaV3RuntimeChangeRotationPart2 = Join-Path $fixtures "schema-v3-runtime-change-rotation-part2.log"
$schemaV3SegmentMissing = Join-Path $fixtures "schema-v3-segment-missing.log"
$schemaV3ListenThumpablePair = Join-Path $fixtures "schema-v3-listen-thumpable-pair.log"
$schemaV3HitSignalUnavailable = Join-Path $fixtures "schema-v3-hit-signal-unavailable.log"
$schemaV3RequiredEventFalse = Join-Path $fixtures "schema-v3-required-event-false.log"
$schemaV3LogLevelLow = Join-Path $fixtures "schema-v3-loglevel-low.log"
$schemaV3LoggingDisabled = Join-Path $fixtures "schema-v3-logging-disabled.log"
$schemaV3VehicleFailclosed = Join-Path $fixtures "schema-v3-vehicle-failclosed.log"
$schemaV3VehicleLifecycleConflict = Join-Path $fixtures "schema-v3-vehicle-lifecycle-conflict.log"
$schemaV3ThumpableAmbiguous = Join-Path $fixtures "schema-v3-thumpable-ambiguous.log"
$schemaV3FinalBarricadeClient = Join-Path $fixtures "schema-v3-final-barricade-client.log"
$schemaV3FinalBarricadeServer = Join-Path $fixtures "schema-v3-final-barricade-server.log"
$schemaV3FinalBarricadeExpiredServer = Join-Path $fixtures "schema-v3-final-barricade-expired-server.log"
$schemaV3FinalBarricadeMirrorInvalid = Join-Path $fixtures "schema-v3-final-barricade-mirror-invalid.log"

$result = Invoke-AnalyzerFixture -Paths @($legacyClean)
Assert-Analyzer -Name "legacy clean log passes" -Condition ($result.ExitCode -eq 0) -Details $result.Output
Assert-Analyzer -Name "legacy metadata gap is visible" -Condition ($result.Output -match 'METADATA_GAP') -Details $result.Output
Assert-Analyzer -Name "warnings are counted without becoming implicit invariant failures" -Condition ($result.Output -match 'Warnings=1 errors=0') -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($legacyDuplicate)
Assert-Analyzer -Name "issue 11 duplicate fixture fails" -Condition ($result.ExitCode -eq 2) -Details $result.Output
Assert-Analyzer -Name "issue 11 duplicate has stable violation code" -Condition ($result.Output -match 'LEGACY_DUPLICATE_WINDOW') -Details $result.Output
Assert-Analyzer -Name "issue 11 duplicate count is one" -Condition ($result.Output -match 'legacyDuplicateWindowPairs=1') -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaClean) -Json
$jsonResult = $null
try {
    $jsonResult = $result.Output | ConvertFrom-Json
} catch {
    # Assertion below reports the raw output.
}
Assert-Analyzer -Name "schema v2 clean log passes" -Condition ($result.ExitCode -eq 0) -Details $result.Output
Assert-Analyzer -Name "schema v2 JSON is parseable" -Condition ($null -ne $jsonResult) -Details $result.Output
Assert-Analyzer -Name "schema v2 decision and RPC counts are exposed" -Condition (
    $null -ne $jsonResult -and
    @($jsonResult.Decisions | Where-Object { $_.Name -eq 'apply_local' -and $_.Count -eq 1 }).Count -eq 1 -and
    @($jsonResult.RPCs | Where-Object { $_.Name -eq 'RPC_SEND' -and $_.Count -eq 1 }).Count -eq 1
) -Details $result.Output
Assert-Analyzer -Name "schema v2 signal counts are exposed" -Condition (
    $null -ne $jsonResult -and
    @($jsonResult.Signals | Where-Object { $_.Name -eq 'WorldSoundThumpState' -and $_.Count -eq 1 }).Count -eq 1
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaMissing)
Assert-Analyzer -Name "schema v2 missing metadata fails" -Condition ($result.ExitCode -eq 2) -Details $result.Output
Assert-Analyzer -Name "schema v2 reports metadata and snapshot gaps" -Condition (
    $result.Output -match 'SCHEMA_METADATA_MISSING' -and
    $result.Output -match 'SCHEMA_STARTUP_SNAPSHOT_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaAuthorityViolation)
Assert-Analyzer -Name "client-direct server route fails" -Condition ($result.ExitCode -eq 2) -Details $result.Output
Assert-Analyzer -Name "authority mismatch has stable violation code" -Condition ($result.Output -match 'AUTHORITY_DECISION_MISMATCH') -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($legacyClean, $legacyDuplicate)
Assert-Analyzer -Name "multiple input logs are analyzed together" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'Files=2' -and $result.Output -match 'legacyDuplicateWindowPairs=1'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($legacyMirrorClient, $legacyMirrorServer)
Assert-Analyzer -Name "separate legacy process clocks are uncertain rather than a false invariant" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'LEGACY_MIRROR_CLOCK_UNCERTAIN' -and
    $result.Output -match 'legacyDuplicateWindowPairs=0'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "schema v3 rotated session passes as one evidence stream" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS"
) -Details $result.Output
Assert-Analyzer -Name "continuation segment is recognized without a false missing-header failure" -Condition (
    $null -ne $jsonResult -and $jsonResult.FileCount -eq 2 -and
    @($jsonResult.Files | Where-Object { $_.ContinuationHeaders -eq 1 }).Count -eq 1 -and
    @($jsonResult.Violations | Where-Object { $_.Code -eq "SCHEMA_HEADER_MISSING" }).Count -eq 0
) -Details $result.Output
Assert-Analyzer -Name "rotated health checkpoints are correlated" -Condition (
    $null -ne $jsonResult -and $jsonResult.HealthCheckpointCount -eq 2 -and
    @($jsonResult.EvidenceGaps).Count -eq 0
) -Details $result.Output
Assert-Analyzer -Name "rotated sessionEnd is aggregated and identical duplicates are idempotent" -Condition (
    $null -ne $jsonResult -and $jsonResult.SessionStartCount -eq 1 -and
    $jsonResult.SessionEndCount -eq 2 -and $jsonResult.DuplicateSessionEndCount -eq 1 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "SESSION_END_MISSING" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RuntimeChangeRotationBase, $schemaV3RuntimeChangeRotationPart2) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "rotated runtime-change session uses explicit segment ordering" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.SessionStartCount -eq 2 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "SESSION_END_STALE" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3SegmentMissing)
Assert-Analyzer -Name "schema v3 sessionStart requires an explicit positive segment" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'SCHEMA_METADATA_MISSING' -and
    $result.Output -match 'positive log segment'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3AuthorityValid) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "legitimate server-owned and listen client-direct applies pass" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.ClientDirectServerApplyCount -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3Error)
Assert-Analyzer -Name "known pre-severity error record fails" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'errors=1' -and
    $result.Output -match 'ERROR_RECORDS'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3VehicleIds) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "distinct schema v3 vehicle hit IDs pass" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.VehicleMarkerQueuedCount -eq 1 -and $jsonResult.VehicleMarkerHitCount -eq 2 -and
    $jsonResult.VehicleApplyCount -eq 2 -and
    @($jsonResult.Violations | Where-Object { $_.Code -eq "DUPLICATE_HIT_APPLY" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3VehicleFailclosed) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "vehicle fail-closed terminals cannot be masked by a good hit" -Condition (
    $result.ExitCode -eq 3 -and $null -ne $jsonResult -and
    $jsonResult.VehicleMarkerFailureCount -eq 3 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "VEHICLE_MARKER_SUPERSEDED" }).Count -eq 1 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "VEHICLE_MARKER_REJECTED" }).Count -eq 1 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "VEHICLE_MARKER_EXPIRED" }).Count -eq 1 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "VEHICLE_MARKER_REPLACEMENT_MISSING" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3VehicleLifecycleConflict)
Assert-Analyzer -Name "conflicting vehicle marker terminals and failure applies fail" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'VEHICLE_MARKER_TERMINAL_CONFLICT' -and
    $result.Output -match 'VEHICLE_MARKER_FAILURE_APPLY_CONFLICT'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3VehicleMissingIds) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "placeholder vehicle IDs produce incomplete evidence, not a false duplicate" -Condition (
    $result.ExitCode -eq 3 -and $null -ne $jsonResult -and
    $jsonResult.Result -eq "INCOMPLETE_EVIDENCE" -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "HIT_IDENTITY_UNAVAILABLE" }).Count -eq 2 -and
    @($jsonResult.Violations | Where-Object { $_.Code -eq "DUPLICATE_HIT_APPLY" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3Multiworld) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "duplicate keys include world identity" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and
    @($jsonResult.Violations | Where-Object { $_.Code -eq "DUPLICATE_HIT_APPLY" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RpcClient, $schemaV3RpcServer) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "complete schema v3 RPC lifecycle passes" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and
    $jsonResult.RpcLifecycleSendCount -eq 1 -and $jsonResult.RpcLifecycleTerminalCount -eq 1 -and
    $jsonResult.HealthCheckpointCount -eq 4
) -Details $result.Output
Assert-Analyzer -Name "mirror correlation tolerates cross-process clock skew" -Condition (
    $null -ne $jsonResult -and $jsonResult.ClientDirectMirrorPairCount -eq 1 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "CLIENT_DIRECT_MIRROR_UNCERTAIN" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3FinalBarricadeClient, $schemaV3FinalBarricadeServer) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "final-barricade validation fallback converges through one suppressed mirror" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.RpcValidationFallbackCount -eq 1 -and
    $jsonResult.ClientDirectMirrorExpectedCount -eq 1 -and
    $jsonResult.ClientDirectMirrorSuppressedCount -eq 1 -and
    $jsonResult.ClientDirectMirrorExpiredCount -eq 0 -and
    $jsonResult.ClientDirectMirrorPairCount -eq 1
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3FinalBarricadeClient, $schemaV3FinalBarricadeExpiredServer)
Assert-Analyzer -Name "expired final-barricade mirror is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and
    $result.Output -match 'EVIDENCE_GAP \[CLIENT_DIRECT_MIRROR_EXPIRED\]' -and
    $result.Output -match 'EVIDENCE_GAP \[RPC_VALIDATION_FALLBACK_MIRROR_INCOMPLETE\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3FinalBarricadeMirrorInvalid)
Assert-Analyzer -Name "orphan duplicate mirror suppressions fail lifecycle integrity" -Condition (
    $result.ExitCode -eq 2 -and
    $result.Output -match 'VIOLATION \[DUPLICATE_CLIENT_DIRECT_MIRROR_SUPPRESSED\]' -and
    $result.Output -match 'EVIDENCE_GAP \[CLIENT_DIRECT_MIRROR_EXPECTED_MISSING\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RpcIncomplete)
Assert-Analyzer -Name "missing RPC terminal is incomplete evidence with exit 3" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'INCOMPLETE_EVIDENCE' -and
    $result.Output -match 'RPC_APPLY_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3HealthIncomplete)
Assert-Analyzer -Name "missing retention checkpoint is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'HEALTH_RETENTION_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ContinuationOnly)
Assert-Analyzer -Name "orphan continuation is incomplete evidence, not malformed data" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'CONTINUATION_START_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ThumpablePair) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "delegated IsoThumpable await-pair lifecycle passes when matched once" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and
    $jsonResult.ThumpablePairWaitCount -eq 1 -and $jsonResult.ThumpablePairMatchCount -eq 1 -and
    $jsonResult.ThumpablePairExpiredCount -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ListenThumpablePair) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "listen-host IsoThumpable pair_local applies once without RPC" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.ThumpablePairMatchCount -eq 1 -and $jsonResult.ServerRouteOriginCount -eq 0 -and
    $jsonResult.RpcLifecycleSendCount -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ThumpableExpired)
Assert-Analyzer -Name "expired delegated IsoThumpable pair is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'Warnings=1' -and
    $result.Output -match 'EVIDENCE_GAP \[THUMPABLE_PAIR_EXPIRED\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ThumpableAmbiguous)
Assert-Analyzer -Name "ambiguous same-square IsoThumpable target prevents pass" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'EVIDENCE_GAP \[THUMPABLE_PAIR_AMBIGUOUS\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3HitSignalUnavailable)
Assert-Analyzer -Name "unavailable required hit signal cannot be masked by a good hit" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'EVIDENCE_GAP \[HIT_SIGNAL_UNAVAILABLE\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3SessionEndMissing)
Assert-Analyzer -Name "missing schema v3 sessionEnd is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'INCOMPLETE_EVIDENCE' -and
    $result.Output -match 'SESSION_END_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3SessionEndMissing, $schemaV3SessionEndTruncated)
Assert-Analyzer -Name "truncated schema v3 sessionEnd is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'SESSION_END_METADATA_INCOMPLETE' -and
    $result.Output -match 'SESSION_END_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2, $schemaV3SessionEndConflict)
Assert-Analyzer -Name "conflicting sessionEnd reasons fail lifecycle integrity" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'SESSION_END_REASON_CONFLICT'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ServerCheckpointBase, $schemaV3ServerCheckpointPart2) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "dedicated server final save checkpoint completes rotated evidence" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and $jsonResult.Result -eq "PASS" -and
    $jsonResult.SessionEndCount -eq 0 -and $jsonResult.SessionCheckpointCount -eq 1
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ServerCheckpointBase, $schemaV3ServerCheckpointPart2, $schemaV3ServerCheckpointStale)
Assert-Analyzer -Name "substantive evidence after dedicated checkpoint is incomplete" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'SERVER_CHECKPOINT_STALE'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RouteAuthReturn) -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "auth-return apply and already-observed records are valid route terminals" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and
    $jsonResult.ServerRouteOriginCount -eq 2 -and $jsonResult.ServerRouteApplyCount -eq 2 -and
    @($jsonResult.EvidenceGaps | Where-Object { $_.Code -eq "SERVER_ROUTE_APPLY_MISSING" }).Count -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RpcClient, $schemaV3RpcRejectTransientServer)
Assert-Analyzer -Name "transient RPC rejection is incomplete and never counts as convergence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'RPC_REJECTED' -and
    $result.Output -match 'RPC_APPLY_MISSING' -and $result.Output -notmatch 'RPC_REJECT_PROTOCOL_FAILURE'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RpcClient, $schemaV3RpcRejectInvalidServer)
Assert-Analyzer -Name "deterministic missing-sender RPC rejection fails" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'RPC_REJECT_PROTOCOL_FAILURE'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RpcClient, $schemaV3RpcTerminalConflictServer)
Assert-Analyzer -Name "conflicting and duplicate RPC terminals fail" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'RPC_TERMINAL_CONFLICT' -and
    $result.Output -match 'DUPLICATE_RPC_APPLY' -and $result.Output -match 'RPC_REJECT_CONFLICT'
) -Details $result.Output

$strictIdentity = @(
    "-RequireSchemaVersion", "3",
    "-ExpectedBhzVersion", "2.2.7",
    "-ExpectedPzVersionPrefix", "42.20",
    "-ExpectedPzRevision", "ffe7a8a4b1"
)

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RequiredEventFalse)
Assert-Analyzer -Name "generic historical analysis remains compatible with event flag snapshots" -Condition (
    $result.ExitCode -eq 0
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RequiredEventFalse) -ExtraArguments $strictIdentity
Assert-Analyzer -Name "strict live gate fails when a required gameplay event is unavailable" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'REQUIRED_EVENT_UNAVAILABLE' -and
    $result.Output -match 'onZombieUpdate'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3LogLevelLow) -ExtraArguments $strictIdentity
Assert-Analyzer -Name "strict live gate requires user-facing Debug or Trace log depth" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'REQUIRED_LOG_LEVEL_TOO_LOW'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3LoggingDisabled)
Assert-Analyzer -Name "logging disabled before lifecycle end is incomplete evidence" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'EVIDENCE_GAP \[LOGGING_DISABLED\]'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2) -ExtraArguments $strictIdentity -Json
$jsonResult = $null
try { $jsonResult = $result.Output | ConvertFrom-Json } catch {}
Assert-Analyzer -Name "strict release identity gate passes exact candidate" -Condition (
    $result.ExitCode -eq 0 -and $null -ne $jsonResult -and
    $jsonResult.RequiredSchemaVersion -eq 3 -and $jsonResult.ExpectedBhzVersion -eq "2.2.7" -and
    $jsonResult.ExpectedPzVersionPrefix -eq "42.20" -and $jsonResult.ExpectedPzRevision -eq "ffe7a8a4b1"
) -Details $result.Output

$wrongIdentity = @(
    "-RequireSchemaVersion", "3",
    "-ExpectedBhzVersion", "2.2.8",
    "-ExpectedPzVersionPrefix", "42.20",
    "-ExpectedPzRevision", "wrong-revision"
)
$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2) -ExtraArguments $wrongIdentity
Assert-Analyzer -Name "strict release identity mismatch fails" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'EXPECTED_BHZ_VERSION_MISMATCH' -and
    $result.Output -match 'EXPECTED_PZ_REVISION_MISMATCH'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2) -ExtraArguments @("-RequireSchemaVersion", "4")
Assert-Analyzer -Name "strict schema mismatch fails" -Condition (
    $result.ExitCode -eq 2 -and $result.Output -match 'EXPECTED_SCHEMA_MISMATCH'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3ContinuationOnly) -ExtraArguments $strictIdentity
Assert-Analyzer -Name "strict identity without session header is incomplete, never pass" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'EXPECTED_IDENTITY_HEADER_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2, $schemaV3SessionEndStale)
Assert-Analyzer -Name "substantive evidence after sessionEnd is incomplete" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'SESSION_END_STALE'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RouteMultiworldCollision)
Assert-Analyzer -Name "stable route hit IDs prevent cross-world route-key false correlation" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'SERVER_ROUTE_APPLY_MISSING' -and
    $result.Output -match 'SERVER_ROUTE_ORIGIN_MISSING'
) -Details $result.Output

$result = Invoke-AnalyzerFixture -Paths @($schemaV3RotationBase, $schemaV3RotationPart2, $legacyHeaderless) -ExtraArguments $strictIdentity
Assert-Analyzer -Name "strict candidate gate rejects an additional headerless legacy stream" -Condition (
    $result.ExitCode -eq 3 -and $result.Output -match 'EXPECTED_IDENTITY_STREAM_MISSING'
) -Details $result.Output

Write-Output "BHZ log analyzer tests: $passed passed, $failed failed"
if ($failed -gt 0) {
    exit 1
}
exit 0

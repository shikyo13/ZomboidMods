[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [Alias("LogPath")]
    [string[]]$Path,

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$AdditionalPath,

    [ValidateRange(1, 5000)]
    [int]$DuplicateWindowMs = 100,

    [int]$RequireSchemaVersion = 0,

    [string]$ExpectedBhzVersion,

    [string]$ExpectedPzVersionPrefix,

    [string]$ExpectedPzRevision,

    [switch]$Json
)

<#
.SYNOPSIS
Analyzes one or more Barricades Hurt Zombies diagnostic logs.

.DESCRIPTION
The analyzer understands the legacy v2.2.5 key/value log format as well as the
schema v3 startup contract. It reports record, signal, decision, RPC, warning,
error, and lifecycle counts. Rotated schema-v3 segments are joined to their
session by session/runtime/world identity instead of being treated as malformed
standalone logs.

Legacy logs predate an enforceable metadata schema. Their missing startup
sections are reported as non-failing metadata gaps. A schema v3 log must have:

  * a sessionStart header with schema, session, runtime, world, configuration
    revision, role, version, PZ version, log level, output file, and start reason;
  * Environment, BHZ Sandbox, ZombieLore, Mods, Config, and Events snapshots;
  * a terminal sessionEnd for each schema-v3 runtime/world capture, except that
    a dedicated-server role may end at a final server_finish_saving checkpoint.

Exit codes:
  0 - complete evidence with no invariant violations
  2 - one or more invariant violations were found
  3 - no invariant failed, but the supplied evidence is incomplete
 64 - invocation or input error

.EXAMPLE
./tools/analyze-bhz-log.ps1 -Path "$env:USERPROFILE/Zomboid/Lua/BHZDebug-*.log"

.EXAMPLE
./tools/analyze-bhz-log.ps1 -Path ./BHZDebug-client.log,./BHZDebug-server.log -Json

.EXAMPLE
./tools/analyze-bhz-log.ps1 -Path ./BHZDebug-*.log -RequireSchemaVersion 3 -ExpectedBhzVersion 2.2.8 -ExpectedPzVersionPrefix 42.20 -ExpectedPzRevision ffe7a8a4b1

Role-specific logs may be supplied together: BHZDebug-client.log,
BHZDebug-server.log, BHZDebug-listen.log, and BHZDebug-sp.log.
#>

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

if ($RequireSchemaVersion -lt 0) {
    [Console]::Error.WriteLine("BHZ log analyzer input error: RequireSchemaVersion must be zero or a positive integer.")
    exit 64
}

function ConvertFrom-BhzKeyValues {
    param([string]$Text)

    $values = @{}
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $values
    }

    # Values containing spaces are expected to use square brackets or quotes.
    # Parenthesized formulas are deliberately not reconstructed; the first
    # token is still sufficient for all analyzer invariants.
    $pattern = '(?<![A-Za-z0-9_])(?<key>[A-Za-z][A-Za-z0-9_]*)=(?<value>\[[^\]\r\n]*\]|"[^"\r\n]*"|\S+)'
    foreach ($match in [regex]::Matches($Text, $pattern)) {
        $key = $match.Groups["key"].Value
        $value = $match.Groups["value"].Value
        if ($value.Length -ge 2 -and $value[0] -eq '"' -and $value[$value.Length - 1] -eq '"') {
            $value = $value.Substring(1, $value.Length - 2)
        }
        $values[$key] = $value
    }
    return $values
}

function Get-BhzField {
    param(
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)][string[]]$Names
    )

    foreach ($name in $Names) {
        if ($Record.PSObject.Properties["Fields"] -and $Record.Fields -and $Record.Fields.ContainsKey($name)) {
            return [string]$Record.Fields[$name]
        }
    }
    if ($Record.PSObject.Properties["Header"] -and $Record.Header -and $Record.Header.Fields) {
        foreach ($name in $Names) {
            if ($Record.Header.Fields.ContainsKey($name)) {
                return [string]$Record.Header.Fields[$name]
            }
        }
    }
    return $null
}

function Test-BhzField {
    param(
        [hashtable]$Fields,
        [string[]]$Names
    )

    foreach ($name in $Names) {
        if ($Fields.ContainsKey($name) -and -not [string]::IsNullOrWhiteSpace([string]$Fields[$name])) {
            return $true
        }
    }
    return $false
}

function Add-BhzCount {
    param(
        [hashtable]$Table,
        [string]$Key
    )

    if ([string]::IsNullOrWhiteSpace($Key)) {
        $Key = "(none)"
    }
    if ($Table.ContainsKey($Key)) {
        $Table[$Key] = [int]$Table[$Key] + 1
    } else {
        $Table[$Key] = 1
    }
}

function Convert-BhzCountTable {
    param([hashtable]$Table)

    $rows = @()
    foreach ($key in $Table.Keys) {
        $rows += [pscustomobject]@{
            Name = [string]$key
            Count = [int]$Table[$key]
        }
    }
    return @($rows | Sort-Object -Property @{ Expression = "Count"; Descending = $true }, @{ Expression = "Name"; Descending = $false })
}

function Get-BhzSchemaVersion {
    param($FileResult)

    $versions = @()
    foreach ($header in $FileResult.Headers) {
        foreach ($name in @("schemaVersion", "schema")) {
            if ($header.Fields.ContainsKey($name) -and [string]$header.Fields[$name] -match '^\s*(\d+)') {
                $versions += [int]$Matches[1]
            }
        }
    }
    foreach ($record in $FileResult.Records) {
        foreach ($name in @("schemaVersion", "schema")) {
            if ($record.Fields.ContainsKey($name) -and [string]$record.Fields[$name] -match '^\s*(\d+)') {
                $versions += [int]$Matches[1]
            }
        }
    }
    if ($FileResult.PSObject.Properties["SessionEnds"]) {
        foreach ($sessionEnd in $FileResult.SessionEnds) {
            foreach ($name in @("schemaVersion", "schema")) {
                if ($sessionEnd.Fields.ContainsKey($name) -and [string]$sessionEnd.Fields[$name] -match '^\s*(\d+)') {
                    $versions += [int]$Matches[1]
                }
            }
        }
    }
    if ($FileResult.PSObject.Properties["SessionCheckpoints"]) {
        foreach ($checkpoint in $FileResult.SessionCheckpoints) {
            foreach ($name in @("schemaVersion", "schema")) {
                if ($checkpoint.Fields.ContainsKey($name) -and [string]$checkpoint.Fields[$name] -match '^\s*(\d+)') {
                    $versions += [int]$Matches[1]
                }
            }
        }
    }
    if ($versions.Count -eq 0) {
        return 0
    }
    return [int](($versions | Measure-Object -Maximum).Maximum)
}

function Get-BhzTargetInfo {
    param($Record)

    $targetClass = Get-BhzField -Record $Record -Names @("targetClass", "resolvedTargetClass", "rawTargetClass")
    $position = Get-BhzField -Record $Record -Names @("targetPos", "targetPosition", "pos")

    if ([string]::IsNullOrWhiteSpace($targetClass) -or [string]::IsNullOrWhiteSpace($position)) {
        $targetMatch = [regex]::Match(
            $Record.Message,
            'target=\[(?<class>[A-Za-z0-9_.$]+)\b[^\]]*?\bpos=(?<pos>-?\d+,-?\d+,-?\d+)'
        )
        if ($targetMatch.Success) {
            if ([string]::IsNullOrWhiteSpace($targetClass)) {
                $targetClass = $targetMatch.Groups["class"].Value
            }
            if ([string]::IsNullOrWhiteSpace($position)) {
                $position = $targetMatch.Groups["pos"].Value
            }
        }
    }

    return [pscustomobject]@{
        Class = $targetClass
        Position = $position
    }
}

function Test-BhzStartupSection {
    param(
        [object[]]$Records,
        [string]$Section
    )

    foreach ($record in $Records) {
        $recordType = [string]$record.RecordType
        $snapshot = Get-BhzField -Record $record -Names @("snapshot", "section", "startupSection")
        if ($record.Category -ieq $Section -or $recordType -ieq ("STARTUP_" + $Section) -or $snapshot -ieq $Section) {
            return $true
        }

        if ($Section -eq "BHZSandbox" -and $record.Category -ieq "Sandbox" -and $record.Message -match '^\s*BHZ(?:\s|$)') {
            return $true
        }
        if ($Section -eq "ZombieLore" -and $record.Category -ieq "Sandbox" -and $record.Message -match '^\s*ZombieLore(?:\s|$)') {
            return $true
        }
    }
    return $false
}

function Test-BhzStableId {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }
    return $Value.Trim() -notmatch '^(?i:none|nil|null|unknown|unavailable|missing|n/a|-)$'
}

function Get-BhzIdentityKey {
    param($Item)

    $sessionId = Get-BhzField -Record $Item -Names @("sessionId", "session")
    $runtimeId = Get-BhzField -Record $Item -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $Item -Names @("worldId", "world")
    if (-not (Test-BhzStableId $sessionId) -or
        -not (Test-BhzStableId $runtimeId) -or
        -not (Test-BhzStableId $worldId)) {
        return $null
    }
    return $sessionId + "|" + $runtimeId + "|" + $worldId
}

function Get-BhzRuntimeWorldKey {
    param($Item)

    $runtimeId = Get-BhzField -Record $Item -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $Item -Names @("worldId", "world")
    if (-not (Test-BhzStableId $runtimeId) -or -not (Test-BhzStableId $worldId)) {
        return $null
    }
    return $runtimeId + "|" + $worldId
}

function Get-BhzRuntimeWorldHitKey {
    param($Item)

    $runtimeWorld = Get-BhzRuntimeWorldKey -Item $Item
    $hitId = Get-BhzField -Record $Item -Names @("hitId")
    if (-not (Test-BhzStableId $runtimeWorld) -or -not (Test-BhzStableId $hitId)) {
        return $null
    }
    return $runtimeWorld + "|" + $hitId
}

function Get-BhzServerRouteKey {
    param($Record)

    $key = Get-BhzField -Record $Record -Names @("key", "routeKey")
    if (-not (Test-BhzStableId $key)) {
        $zombie = Get-BhzField -Record $Record -Names @("zombie", "zombieId")
        $sequence = Get-BhzField -Record $Record -Names @("seq", "routeSeq")
        if ((Test-BhzStableId $zombie) -and (Test-BhzStableId $sequence)) {
            $key = $zombie + ":" + $sequence
        }
    }
    $runtimeWorld = Get-BhzRuntimeWorldKey -Item $Record
    if ((Test-BhzStableId $key) -and (Test-BhzStableId $runtimeWorld)) {
        return $runtimeWorld + "|" + $key
    }
    return $null
}

function Get-BhzStreamOrdinal {
    param($Item)

    $line = if ($Item.PSObject.Properties["Line"]) { [long]$Item.Line } else { 0L }
    $segment = 1L
    $segmentText = Get-BhzField -Record $Item -Names @("segment")
    if (-not [string]::IsNullOrWhiteSpace($segmentText)) {
        $parsedSegment = 0L
        if ([long]::TryParse($segmentText, [ref]$parsedSegment) -and
            $parsedSegment -gt 0) {
            $segment = $parsedSegment
        }
    }
    return ($segment * 1000000000L) + $line
}

function Get-BhzRecordSeverity {
    param($Record)

    $explicit = Get-BhzField -Record $Record -Names @("severity", "level")
    if ($explicit -match '^(?i:error|fatal)$') { return "error" }
    if ($explicit -match '^(?i:warn|warning)$') { return "warning" }

    if ($Record.Category -match '^(?i:error|fatal)$' -or
        $Record.RecordType -match '^(?:ERROR|FATAL)(?:_|$)') {
        return "error"
    }
    if ($Record.Category -match '^(?i:warn|warning)$' -or
        $Record.RecordType -match '^WARN(?:ING)?(?:_|$)') {
        return "warning"
    }

    # Early schema-v3 builds did not serialize logAt's level. Keep those
    # failures release-blocking while accepting newer explicit severity fields.
    if ($Record.RecordType -match '^(?:KILL_FINALIZE_FAILED|SERVER_ROUTE_FAILED|SERVER_ROUTE_SEND_FAILED|SERVER_ROUTE_RETRY_FAILED|VEHICLE_MARKER_RESTORE_FAILED)$') {
        return "error"
    }
    if ($Record.RecordType -match '^(?:HEALTH_WRITE_DIVERGENCE|HIT_SIGNAL_UNAVAILABLE|INVALID_OBJECT_MULTIPLIER|AUTHORITY_INVARIANT|HEALTH_VERIFY_DIVERGENCE|SERVER_ROUTE_EXPIRED|SERVER_ROUTE_COMMAND_EXPIRED|THUMPABLE_PAIR_EXPIRED)$') {
        return "warning"
    }
    return "info"
}

$inputPaths = @(@($Path) + @($AdditionalPath) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
$resolvedPaths = @()
try {
    foreach ($candidate in $inputPaths) {
        $matches = @(Resolve-Path -Path $candidate -ErrorAction Stop)
        foreach ($match in $matches) {
            $item = Get-Item -LiteralPath $match.ProviderPath -ErrorAction Stop
            if ($item.PSIsContainer) {
                throw "Log path is a directory: $($item.FullName)"
            }
            if ($resolvedPaths -notcontains $item.FullName) {
                $resolvedPaths += $item.FullName
            }
        }
    }
} catch {
    [Console]::Error.WriteLine("BHZ log analyzer input error: " + $_.Exception.Message)
    exit 64
}

if ($resolvedPaths.Count -eq 0) {
    [Console]::Error.WriteLine("BHZ log analyzer input error: no log files resolved.")
    exit 64
}

$fileResults = @()
$allRecords = @()
$nextRecordId = 1

foreach ($resolvedPath in $resolvedPaths) {
    $headers = @()
    $sessionHeaders = @()
    $continuationHeaders = @()
    $sessionEnds = @()
    $sessionCheckpoints = @()
    $records = @()
    $lineNumber = 0
    $currentHeader = $null

    foreach ($line in [System.IO.File]::ReadLines($resolvedPath)) {
        $lineNumber++

        if ($line -match '^\s*BHZDebug\s+(?<kind>sessionStart|continuation)\b(?<metadata>.*)$') {
            $headerFields = ConvertFrom-BhzKeyValues -Text $Matches["metadata"]
            $currentHeader = [pscustomobject]@{
                Path = $resolvedPath
                Line = $lineNumber
                Kind = $Matches["kind"]
                Fields = $headerFields
                Text = $line
            }
            $headers += $currentHeader
            if ($currentHeader.Kind -eq "sessionStart") {
                $sessionHeaders += $currentHeader
            } else {
                $continuationHeaders += $currentHeader
            }
            continue
        }

        if ($line -match '^\s*BHZDebug\s+sessionEnd\b(?<metadata>.*)$') {
            $sessionEnds += [pscustomobject]@{
                Path = $resolvedPath
                Line = $lineNumber
                Kind = "sessionEnd"
                Fields = ConvertFrom-BhzKeyValues -Text $Matches["metadata"]
                Text = $line
                Header = $currentHeader
            }
            continue
        }

        if ($line -match '^\s*BHZDebug\s+sessionCheckpoint\b(?<metadata>.*)$') {
            $sessionCheckpoints += [pscustomobject]@{
                Path = $resolvedPath
                Line = $lineNumber
                Kind = "sessionCheckpoint"
                Fields = ConvertFrom-BhzKeyValues -Text $Matches["metadata"]
                Text = $line
                Header = $currentHeader
            }
            continue
        }

        $recordMatch = [regex]::Match(
            $line,
            '\bts=(?<timestamp>\d+)\s+\[BHZCore(?:/(?<category>[^\]]+))?\]\s*(?<message>.*)$'
        )
        if (-not $recordMatch.Success) {
            continue
        }

        $message = $recordMatch.Groups["message"].Value
        $recordType = "(message)"
        if ($message -cmatch '^\s*(?<recordType>[A-Z][A-Z0-9_]+)(?:\s|$)') {
            $recordType = $Matches["recordType"]
        }

        $record = [pscustomobject]@{
            Id = $nextRecordId
            Path = $resolvedPath
            Line = $lineNumber
            Timestamp = [long]$recordMatch.Groups["timestamp"].Value
            Category = $recordMatch.Groups["category"].Value
            RecordType = $recordType
            Message = $message
            Fields = ConvertFrom-BhzKeyValues -Text $message
            Header = $currentHeader
        }
        $nextRecordId++
        $records += $record
        $allRecords += $record
    }

    $fileResults += [pscustomobject]@{
        Path = $resolvedPath
        LineCount = $lineNumber
        Headers = @($headers)
        SessionHeaders = @($sessionHeaders)
        ContinuationHeaders = @($continuationHeaders)
        SessionEnds = @($sessionEnds)
        SessionCheckpoints = @($sessionCheckpoints)
        Records = @($records)
    }
}

$recordTypeCounts = @{}
$categoryCounts = @{}
$signalCounts = @{}
$decisionCounts = @{}
$rpcCounts = @{}
$routeCounts = @{}
$warningRecords = @()
$errorRecords = @()

foreach ($record in $allRecords) {
    Add-BhzCount -Table $recordTypeCounts -Key $record.RecordType
    Add-BhzCount -Table $categoryCounts -Key $record.Category

    $signal = Get-BhzField -Record $record -Names @("event", "signal")
    if (-not [string]::IsNullOrWhiteSpace($signal)) {
        Add-BhzCount -Table $signalCounts -Key $signal
    }

    $decision = Get-BhzField -Record $record -Names @("decision")
    if (-not [string]::IsNullOrWhiteSpace($decision)) {
        Add-BhzCount -Table $decisionCounts -Key $decision
    }

    if ($record.RecordType -match '^RPC_') {
        Add-BhzCount -Table $rpcCounts -Key $record.RecordType
    }
    if ($record.RecordType -match '^(?:SERVER_)?ROUTE_') {
        Add-BhzCount -Table $routeCounts -Key $record.RecordType
    }

    $severity = Get-BhzRecordSeverity -Record $record
    if ($severity -eq "error") {
        $errorRecords += $record
    } elseif ($severity -eq "warning") {
        $warningRecords += $record
    }
}

$violations = @()
$metadataGaps = @()
$evidenceGaps = @()

$allSessionHeaders = @()
$allContinuationHeaders = @()
$allSessionEnds = @()
$allSessionCheckpoints = @()
foreach ($fileResult in $fileResults) {
    $schemaVersion = Get-BhzSchemaVersion -FileResult $fileResult
    $fileResult | Add-Member -NotePropertyName SchemaVersion -NotePropertyValue $schemaVersion
    $allSessionHeaders += @($fileResult.SessionHeaders)
    $allContinuationHeaders += @($fileResult.ContinuationHeaders)
    $allSessionEnds += @($fileResult.SessionEnds)
    $allSessionCheckpoints += @($fileResult.SessionCheckpoints)

    if ($schemaVersion -eq 0) {
        $legacyMissing = @()
        foreach ($section in @("Environment", "BHZSandbox", "ZombieLore", "Mods", "Config", "Events")) {
            if (-not (Test-BhzStartupSection -Records $fileResult.Records -Section $section)) {
                $legacyMissing += $section
            }
        }
        if ($legacyMissing.Count -gt 0) {
            $metadataGaps += [pscustomobject]@{
                Path = $fileResult.Path
                SchemaVersion = 0
                Missing = @($legacyMissing)
                Message = "legacy/unversioned log; non-failing startup metadata gaps: " + ($legacyMissing -join ", ")
            }
        }
    } elseif ($fileResult.Headers.Count -eq 0) {
        $violations += [pscustomobject]@{
            Code = "SCHEMA_HEADER_MISSING"
            Path = $fileResult.Path
            Line = 0
            Message = "schema v$schemaVersion data has neither a sessionStart nor continuation header"
        }
    }
}

$sessionHeadersByIdentity = @{}
foreach ($header in $allSessionHeaders) {
    $schemaVersionText = Get-BhzField -Record $header -Names @("schemaVersion", "schema")
    $schemaVersion = if ($schemaVersionText -match '^\s*(\d+)') { [int]$Matches[1] } else { 0 }
    if ($schemaVersion -lt 2) { continue }

    $missingFields = @()
    $fieldContract = @(
        [pscustomobject]@{ Label = "schema"; Names = @("schemaVersion", "schema") },
        [pscustomobject]@{ Label = "session"; Names = @("sessionId", "session") },
        [pscustomobject]@{ Label = "runtime"; Names = @("runtimeId", "runtime") },
        [pscustomobject]@{ Label = "world"; Names = @("worldId", "world") },
        [pscustomobject]@{ Label = "configuration revision"; Names = @("configRevision") },
        [pscustomobject]@{ Label = "role"; Names = @("role", "side") },
        [pscustomobject]@{ Label = "BHZ version"; Names = @("version", "bhz") },
        [pscustomobject]@{ Label = "PZ version"; Names = @("pz", "pzVersion") },
        [pscustomobject]@{ Label = "log level"; Names = @("logLevel", "level") },
        [pscustomobject]@{ Label = "output file"; Names = @("file", "logFile") },
        [pscustomobject]@{ Label = "start reason"; Names = @("reason", "startReason", "snapshotReason") }
    )
    foreach ($requirement in $fieldContract) {
        if (-not (Test-BhzField -Fields $header.Fields -Names $requirement.Names)) {
            $missingFields += $requirement.Label
        }
    }
    if ($schemaVersion -ge 3) {
        $segmentText = Get-BhzField -Record $header -Names @("segment")
        $parsedSegment = 0
        if (-not [int]::TryParse($segmentText, [ref]$parsedSegment) -or $parsedSegment -lt 1) {
            $missingFields += "positive log segment"
        }
    }
    if ($missingFields.Count -gt 0) {
        $violations += [pscustomobject]@{
            Code = "SCHEMA_METADATA_MISSING"
            Path = $header.Path
            Line = $header.Line
            Message = "schema v$schemaVersion sessionStart missing: " + ($missingFields -join ", ")
        }
    }

    $identityKey = Get-BhzIdentityKey -Item $header
    if (Test-BhzStableId $identityKey) {
        if (-not $sessionHeadersByIdentity.ContainsKey($identityKey)) {
            $sessionHeadersByIdentity[$identityKey] = @()
        }
        $sessionHeadersByIdentity[$identityKey] += $header
    }
}

foreach ($header in $allContinuationHeaders) {
    $identityKey = Get-BhzIdentityKey -Item $header
    $continuationSchema = Get-BhzField -Record $header -Names @("schemaVersion", "schema")
    $continuationSegment = Get-BhzField -Record $header -Names @("segment")
    $parsedContinuationSegment = 0
    if ($continuationSchema -notmatch '^\s*(\d+)' -or [int]$Matches[1] -lt 2 -or
        -not (Test-BhzStableId $identityKey) -or
        -not [int]::TryParse($continuationSegment, [ref]$parsedContinuationSegment) -or
        $parsedContinuationSegment -lt 1) {
        $violations += [pscustomobject]@{
            Code = "CONTINUATION_METADATA_MISSING"
            Path = $header.Path
            Line = $header.Line
            Message = "continuation header requires schema, sessionId, runtimeId, worldId, and a positive segment"
        }
    } elseif (-not $sessionHeadersByIdentity.ContainsKey($identityKey)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "CONTINUATION_START_MISSING"
            Path = $header.Path
            Line = $header.Line
            Message = "continuation segment has no matching sessionStart in the supplied files"
        }
    }
}

if ($RequireSchemaVersion -gt 0 -or
    -not [string]::IsNullOrWhiteSpace($ExpectedBhzVersion) -or
    -not [string]::IsNullOrWhiteSpace($ExpectedPzVersionPrefix) -or
    -not [string]::IsNullOrWhiteSpace($ExpectedPzRevision)) {
    if ($allSessionHeaders.Count -eq 0) {
        $evidenceGaps += [pscustomobject]@{
            Code = "EXPECTED_IDENTITY_HEADER_MISSING"
            Path = "(multiple)"
            Line = 0
            Message = "strict candidate identity was requested, but no sessionStart header was supplied"
        }
    }
    foreach ($header in $allSessionHeaders) {
        if ($RequireSchemaVersion -gt 0) {
            $actualSchema = Get-BhzField -Record $header -Names @("schemaVersion", "schema")
            $parsedSchema = 0
            if ($actualSchema -notmatch '^\s*(\d+)') {
                $evidenceGaps += [pscustomobject]@{
                    Code = "EXPECTED_SCHEMA_MISSING"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "strict gate requires schemaVersion=$RequireSchemaVersion, but the header has no schema identity"
                }
            } else {
                $parsedSchema = [int]$Matches[1]
                if ($parsedSchema -ne $RequireSchemaVersion) {
                    $violations += [pscustomobject]@{
                        Code = "EXPECTED_SCHEMA_MISMATCH"
                        Path = $header.Path
                        Line = $header.Line
                        Message = "expected schemaVersion=$RequireSchemaVersion actual=$parsedSchema"
                    }
                }
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($ExpectedBhzVersion)) {
            $actualBhz = Get-BhzField -Record $header -Names @("version", "bhz", "bhzVersion")
            if (-not (Test-BhzStableId $actualBhz)) {
                $evidenceGaps += [pscustomobject]@{
                    Code = "EXPECTED_BHZ_VERSION_MISSING"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "strict gate requires BHZ version=$ExpectedBhzVersion, but the header has no BHZ identity"
                }
            } elseif ($actualBhz -ne $ExpectedBhzVersion) {
                $violations += [pscustomobject]@{
                    Code = "EXPECTED_BHZ_VERSION_MISMATCH"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "expected BHZ version=$ExpectedBhzVersion actual=$actualBhz"
                }
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($ExpectedPzVersionPrefix) -or
            -not [string]::IsNullOrWhiteSpace($ExpectedPzRevision)) {
            $actualPz = Get-BhzField -Record $header -Names @("pz", "pzVersion")
            if (-not (Test-BhzStableId $actualPz)) {
                $evidenceGaps += [pscustomobject]@{
                    Code = "EXPECTED_PZ_VERSION_MISSING"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "strict gate requires PZ prefix/revision identity, but the header has no PZ identity"
                }
            } elseif (-not [string]::IsNullOrWhiteSpace($ExpectedPzVersionPrefix) -and
                -not $actualPz.StartsWith($ExpectedPzVersionPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                $violations += [pscustomobject]@{
                    Code = "EXPECTED_PZ_VERSION_MISMATCH"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "expected PZ version prefix=$ExpectedPzVersionPrefix actual=$actualPz"
                }
            }
            if ((Test-BhzStableId $actualPz) -and
                -not [string]::IsNullOrWhiteSpace($ExpectedPzRevision) -and
                $actualPz.IndexOf($ExpectedPzRevision, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
                $violations += [pscustomobject]@{
                    Code = "EXPECTED_PZ_REVISION_MISMATCH"
                    Path = $header.Path
                    Line = $header.Line
                    Message = "expected PZ revision substring=$ExpectedPzRevision actual=$actualPz"
                }
            }
        }
    }
    foreach ($fileResult in $fileResults) {
        if ($fileResult.SessionHeaders.Count -gt 0) { continue }
        if ($fileResult.ContinuationHeaders.Count -gt 0) {
            $allContinuationsLinked = @($fileResult.ContinuationHeaders | Where-Object {
                $key = Get-BhzIdentityKey -Item $_
                (Test-BhzStableId $key) -and $sessionHeadersByIdentity.ContainsKey($key)
            }).Count -eq $fileResult.ContinuationHeaders.Count
            if ($allContinuationsLinked) { continue }
        }
        $evidenceGaps += [pscustomobject]@{
            Code = "EXPECTED_IDENTITY_STREAM_MISSING"
            Path = $fileResult.Path
            Line = 0
            Message = "strict candidate gate requires each supplied file to contain a sessionStart or a continuation linked to a gated session"
        }
    }
}

# Snapshot records may cross a rotation boundary. Validate the complete
# session/runtime/world stream rather than each physical file independently.
$strictSchemaV3Gate = $RequireSchemaVersion -eq 3
$strictEventsValidatedByIdentity = @{}
foreach ($header in $allSessionHeaders) {
    $headerSchema = Get-BhzField -Record $header -Names @("schemaVersion", "schema")
    if ($headerSchema -notmatch '^\s*(\d+)' -or [int]$Matches[1] -lt 2) {
        continue
    }
    $identityKey = Get-BhzIdentityKey -Item $header
    if (Test-BhzStableId $identityKey) {
        $headerRecords = @($allRecords | Where-Object {
            $null -ne $_.Header -and (Get-BhzIdentityKey -Item $_) -eq $identityKey
        })
    } else {
        $headerRecords = @($allRecords | Where-Object {
            $null -ne $_.Header -and $_.Header.Path -eq $header.Path -and
            $_.Header.Line -eq $header.Line
        })
    }
    $missingSections = @()
    foreach ($section in @("Environment", "BHZSandbox", "ZombieLore", "Mods", "Config", "Events")) {
        if (-not (Test-BhzStartupSection -Records $headerRecords -Section $section)) {
            $missingSections += $section
        }
    }
    if ($missingSections.Count -gt 0) {
        $schemaVersion = Get-BhzField -Record $header -Names @("schemaVersion", "schema")
        $violations += [pscustomobject]@{
            Code = "SCHEMA_STARTUP_SNAPSHOT_MISSING"
            Path = $header.Path
            Line = $header.Line
            Message = "schema v$schemaVersion startup snapshot missing: " + ($missingSections -join ", ")
        }
    }

    if ($strictSchemaV3Gate) {
        $logLevelText = Get-BhzField -Record $header -Names @("logLevel", "level")
        $parsedLogLevel = 0
        if (-not [int]::TryParse($logLevelText, [ref]$parsedLogLevel) -or $parsedLogLevel -lt 5) {
            $violations += [pscustomobject]@{
                Code = "REQUIRED_LOG_LEVEL_TOO_LOW"
                Path = $header.Path
                Line = $header.Line
                Message = "strict schema-v3 live evidence requires user-facing logLevel>=5 (Debug); actual=$logLevelText"
            }
        }

        $eventIdentity = Get-BhzIdentityKey -Item $header
        if (-not (Test-BhzStableId $eventIdentity)) {
            $eventIdentity = $header.Path + "|" + $header.Line
        }
        if (-not $strictEventsValidatedByIdentity.ContainsKey($eventIdentity)) {
            $strictEventsValidatedByIdentity[$eventIdentity] = $true
            $role = ([string](Get-BhzField -Record $header -Names @("role", "side"))).ToLowerInvariant()
            $requiredEvents = @("onLoad", "onWorldSound", "onZombieUpdate", "onTick")
            if ($role -eq "client") {
                $requiredEvents += "onServerCommand"
            } elseif ($role -eq "server") {
                $requiredEvents += @("onClientCommand", "onServerFinishSaving")
            } elseif ($role -eq "listen") {
                $requiredEvents += @("onClientCommand", "onServerCommand")
            }
            $eventRecords = @($headerRecords | Where-Object {
                $_.Category -ieq "Events" -or $_.RecordType -ieq "STARTUP_Events" -or
                (Get-BhzField -Record $_ -Names @("snapshot", "section", "startupSection")) -ieq "Events"
            })
            foreach ($eventRecord in $eventRecords) {
                $unavailableEvents = @($requiredEvents | Where-Object {
                    (Get-BhzField -Record $eventRecord -Names @($_)) -notmatch '^(?i:true|1|yes)$'
                })
                if ($unavailableEvents.Count -gt 0) {
                    $violations += [pscustomobject]@{
                        Code = "REQUIRED_EVENT_UNAVAILABLE"
                        Path = $eventRecord.Path
                        Line = $eventRecord.Line
                        Message = "strict schema-v3 role=$role requires registered events: " + ($unavailableEvents -join ", ")
                    }
                }
            }
        }
    }
}

# A schema-v3 PASS represents a complete capture, not merely a clean prefix.
# sessionEnd intentionally omits sessionId, so associate it using the stable
# runtime/world identity shared by sessionStart and every rotated segment.
$schemaV3LifecycleStarts = @($allSessionHeaders | Where-Object {
    $schema = Get-BhzField -Record $_ -Names @("schemaVersion", "schema")
    $schema -match '^\s*(\d+)' -and [int]$Matches[1] -ge 3
})
$lifecycleStartsByKey = @{}
foreach ($header in $schemaV3LifecycleStarts) {
    $key = Get-BhzRuntimeWorldKey -Item $header
    if (-not (Test-BhzStableId $key)) { continue }
    if (-not $lifecycleStartsByKey.ContainsKey($key)) { $lifecycleStartsByKey[$key] = @() }
    $lifecycleStartsByKey[$key] += $header
}

$sessionEndsByKey = @{}
foreach ($sessionEnd in $allSessionEnds) {
    $schema = Get-BhzField -Record $sessionEnd -Names @("schemaVersion", "schema")
    if ($schema -notmatch '^\s*(\d+)') {
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_END_METADATA_INCOMPLETE"
            Path = $sessionEnd.Path
            Line = $sessionEnd.Line
            Message = "sessionEnd is missing a valid schemaVersion"
        }
        continue
    }
    if ([int]$Matches[1] -lt 3) { continue }

    $key = Get-BhzRuntimeWorldKey -Item $sessionEnd
    $reason = Get-BhzField -Record $sessionEnd -Names @("reason", "endReason")
    $timestamp = Get-BhzField -Record $sessionEnd -Names @("ts", "timestamp")
    $parsedTimestamp = 0L
    if (-not (Test-BhzStableId $key) -or -not (Test-BhzStableId $reason) -or
        -not [long]::TryParse($timestamp, [ref]$parsedTimestamp)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_END_METADATA_INCOMPLETE"
            Path = $sessionEnd.Path
            Line = $sessionEnd.Line
            Message = "schema-v3 sessionEnd requires runtimeId, worldId, timestamp, and reason"
        }
        continue
    }
    $sessionEnd | Add-Member -NotePropertyName Timestamp -NotePropertyValue $parsedTimestamp
    if (-not $sessionEndsByKey.ContainsKey($key)) { $sessionEndsByKey[$key] = @() }
    $sessionEndsByKey[$key] += $sessionEnd
}

$sessionCheckpointsByKey = @{}
foreach ($checkpoint in $allSessionCheckpoints) {
    $schema = Get-BhzField -Record $checkpoint -Names @("schemaVersion", "schema")
    if ($schema -notmatch '^\s*(\d+)') {
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_CHECKPOINT_METADATA_INCOMPLETE"
            Path = $checkpoint.Path
            Line = $checkpoint.Line
            Message = "sessionCheckpoint is missing a valid schema-v3 schemaVersion"
        }
        continue
    }
    if ([int]$Matches[1] -lt 3) { continue }
    $key = Get-BhzRuntimeWorldKey -Item $checkpoint
    $reason = Get-BhzField -Record $checkpoint -Names @("reason", "checkpointReason")
    $timestamp = Get-BhzField -Record $checkpoint -Names @("ts", "timestamp")
    $parsedTimestamp = 0L
    if (-not (Test-BhzStableId $key) -or -not (Test-BhzStableId $reason) -or
        -not [long]::TryParse($timestamp, [ref]$parsedTimestamp)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_CHECKPOINT_METADATA_INCOMPLETE"
            Path = $checkpoint.Path
            Line = $checkpoint.Line
            Message = "schema-v3 sessionCheckpoint requires runtimeId, worldId, timestamp, and reason"
        }
        continue
    }
    $checkpoint | Add-Member -NotePropertyName Timestamp -NotePropertyValue $parsedTimestamp
    if (-not $sessionCheckpointsByKey.ContainsKey($key)) { $sessionCheckpointsByKey[$key] = @() }
    $sessionCheckpointsByKey[$key] += $checkpoint
}

foreach ($entry in $lifecycleStartsByKey.GetEnumerator()) {
    if ($sessionEndsByKey.ContainsKey($entry.Key)) {
        $latestEnd = @($sessionEndsByKey[$entry.Key] | Sort-Object {
            Get-BhzStreamOrdinal -Item $_
        })[-1]
        $latestEndOrdinal = Get-BhzStreamOrdinal -Item $latestEnd
        $postEndRecords = @($allRecords | Where-Object {
            (Get-BhzRuntimeWorldKey -Item $_) -eq $entry.Key -and
            (Get-BhzStreamOrdinal -Item $_) -gt $latestEndOrdinal
        })
        if ($postEndRecords.Count -gt 0) {
            $firstRecord = @($postEndRecords | Sort-Object -Property Timestamp)[0]
            $evidenceGaps += [pscustomobject]@{
                Code = "SESSION_END_STALE"
                Path = $firstRecord.Path
                Line = $firstRecord.Line
                Message = "substantive evidence follows sessionEnd; collect a later role-appropriate lifecycle terminal"
            }
        }
        continue
    }
    foreach ($header in @($entry.Value)) {
        $role = ([string](Get-BhzField -Record $header -Names @("role", "side"))).ToLowerInvariant()
        if ($role -ne "server") {
            $evidenceGaps += [pscustomobject]@{
                Code = "SESSION_END_MISSING"
                Path = $header.Path
                Line = $header.Line
                Message = "schema-v3 $role session has no matching terminal sessionEnd; durability checkpoints do not close this role"
            }
            continue
        }

        $terminalCheckpoints = @(if ($sessionCheckpointsByKey.ContainsKey($entry.Key)) {
            @($sessionCheckpointsByKey[$entry.Key] | Where-Object {
                (Get-BhzField -Record $_ -Names @("reason", "checkpointReason")) -eq "server_finish_saving"
            } | Sort-Object { Get-BhzStreamOrdinal -Item $_ })
        } else { @() })
        if ($terminalCheckpoints.Count -eq 0) {
            $evidenceGaps += [pscustomobject]@{
                Code = "SERVER_TERMINAL_CHECKPOINT_MISSING"
                Path = $header.Path
                Line = $header.Line
                Message = "dedicated-server session has neither sessionEnd nor a server_finish_saving checkpoint"
            }
            continue
        }

        $latestCheckpoint = $terminalCheckpoints[-1]
        $latestCheckpointOrdinal = Get-BhzStreamOrdinal -Item $latestCheckpoint
        $postCheckpointRecords = @($allRecords | Where-Object {
            (Get-BhzRuntimeWorldKey -Item $_) -eq $entry.Key -and
            (Get-BhzStreamOrdinal -Item $_) -gt $latestCheckpointOrdinal
        })
        if ($postCheckpointRecords.Count -gt 0) {
            $firstRecord = @($postCheckpointRecords | Sort-Object -Property Timestamp)[0]
            $evidenceGaps += [pscustomobject]@{
                Code = "SERVER_CHECKPOINT_STALE"
                Path = $firstRecord.Path
                Line = $firstRecord.Line
                Message = "substantive evidence follows the latest server_finish_saving checkpoint; collect a later checkpoint or sessionEnd"
            }
        }
    }
}

$duplicateSessionEndCount = 0
foreach ($entry in $sessionEndsByKey.GetEnumerator()) {
    if (-not $lifecycleStartsByKey.ContainsKey($entry.Key)) {
        $endRecord = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_START_MISSING_FOR_END"
            Path = $endRecord.Path
            Line = $endRecord.Line
            Message = "schema-v3 sessionEnd has no matching sessionStart in the supplied files"
        }
    }

    $ends = @($entry.Value)
    if ($ends.Count -le 1) { continue }
    $duplicateSessionEndCount += $ends.Count - 1
    $reasons = @($ends | ForEach-Object {
        Get-BhzField -Record $_ -Names @("reason", "endReason")
    } | Sort-Object -Unique)
    if ($reasons.Count -gt 1) {
        $violations += [pscustomobject]@{
            Code = "SESSION_END_REASON_CONFLICT"
            Path = $ends[1].Path
            Line = $ends[1].Line
            Message = "runtime/world has conflicting sessionEnd reasons: " + ($reasons -join ", ")
        }
    }
    # Repeated identical ends are idempotent. Count and expose them, but do not
    # turn a complete otherwise-clean capture into a false failure.
}

foreach ($entry in $sessionCheckpointsByKey.GetEnumerator()) {
    if (-not $lifecycleStartsByKey.ContainsKey($entry.Key)) {
        $checkpoint = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "SESSION_START_MISSING_FOR_CHECKPOINT"
            Path = $checkpoint.Path
            Line = $checkpoint.Line
            Message = "schema-v3 sessionCheckpoint has no matching sessionStart in the supplied files"
        }
    }
}

if ($errorRecords.Count -gt 0) {
    $violations += [pscustomobject]@{
        Code = "ERROR_RECORDS"
        Path = "(multiple)"
        Line = 0
        Message = "$($errorRecords.Count) error/fatal diagnostic record(s)"
    }
}

$explicitInvariantRecords = @($allRecords | Where-Object {
    $_.RecordType -match '^(?:PATH_COLLISION|DUPLICATE_ORIGIN|DUPLICATE_APPLY|HEALTH_DIVERGENCE|HEALTH_(?:WRITE|VERIFY)_DIVERGENCE|AUTHORITY_INVARIANT|INVARIANT(?:_VIOLATION)?)(?:_|$)'
})
if ($explicitInvariantRecords.Count -gt 0) {
    $violationTypeCounts = @{}
    foreach ($record in $explicitInvariantRecords) {
        Add-BhzCount -Table $violationTypeCounts -Key $record.RecordType
    }
    $description = @((Convert-BhzCountTable -Table $violationTypeCounts) | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ", "
    $violations += [pscustomobject]@{
        Code = "EXPLICIT_INVARIANT_RECORD"
        Path = "(multiple)"
        Line = 0
        Message = $description
    }
}

$authorityMismatchRecords = @()
foreach ($record in $allRecords) {
    $authority = Get-BhzField -Record $record -Names @("family", "authorityFamily", "targetAuthority", "authority")
    $decision = Get-BhzField -Record $record -Names @("decision")
    $side = Get-BhzField -Record $record -Names @("side", "role")
    if ([string]::IsNullOrWhiteSpace($authority) -or [string]::IsNullOrWhiteSpace($decision)) {
        continue
    }
    $authority = $authority.ToLowerInvariant()
    $decision = $decision.ToLowerInvariant()
    $side = ([string]$side).ToLowerInvariant()

    if ($authority -eq "client_direct" -and $decision -match '^(?:route|route_owner|server_route)$') {
        $authorityMismatchRecords += $record
    } elseif ($authority -eq "server_routed" -and $side -eq "client" -and $decision -match '^(?:apply|apply_local|local_apply)$') {
        $authorityMismatchRecords += $record
    }
}
if ($authorityMismatchRecords.Count -gt 0) {
    $violations += [pscustomobject]@{
        Code = "AUTHORITY_DECISION_MISMATCH"
        Path = "(multiple)"
        Line = 0
        Message = "$($authorityMismatchRecords.Count) decision(s) contradict their authority family"
    }
}

# A hit may be acknowledged in more than one runtime/world, but it must not be
# applied twice inside the same runtime and world. Placeholder IDs are not
# identities and must never collapse unrelated vehicle/SP hits into a false
# duplicate group.
$applyGroups = @{}
foreach ($record in $allRecords) {
    if ($record.RecordType -notmatch '^(?:HIT_APPLY|DAMAGE_APPLY)$') {
        continue
    }
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
    if (-not (Test-BhzStableId $hitId) -or -not (Test-BhzStableId $runtimeId) -or
        -not (Test-BhzStableId $worldId)) {
        continue
    }
    $key = $runtimeId + "|" + $worldId + "|" + $hitId
    if (-not $applyGroups.ContainsKey($key)) {
        $applyGroups[$key] = @()
    }
    $applyGroups[$key] += $record
}
$duplicateApplyGroups = @($applyGroups.GetEnumerator() | Where-Object { @($_.Value).Count -gt 1 })
if ($duplicateApplyGroups.Count -gt 0) {
    $violations += [pscustomobject]@{
        Code = "DUPLICATE_HIT_APPLY"
        Path = "(multiple)"
        Line = 0
        Message = "$($duplicateApplyGroups.Count) runtime/world/hitId tuple(s) contain more than one apply record"
    }
}

# Legacy issue #11 detector. It intentionally requires the exact physical
# client signal and server packet signal, the same zombie, the same window
# square, and a short positive delay. Doors are not included because their
# server route is expected behavior.
$legacyClients = @()
$legacyServers = @()
foreach ($record in $allRecords) {
    if ($record.RecordType -ne "CALC" -or $record.Message -notmatch '^CALC\s+thump\b') {
        continue
    }
    $side = Get-BhzField -Record $record -Names @("side")
    $event = Get-BhzField -Record $record -Names @("event")
    $zombie = Get-BhzField -Record $record -Names @("zombie")
    $damage = Get-BhzField -Record $record -Names @("damage", "dmg")
    $target = Get-BhzTargetInfo -Record $record
    if ($target.Class -ne "IsoWindow" -or [string]::IsNullOrWhiteSpace($target.Position) -or [string]::IsNullOrWhiteSpace($zombie)) {
        continue
    }

    $candidate = [pscustomobject]@{
        Record = $record
        Zombie = $zombie
        Position = $target.Position
        Damage = $damage
        Key = $zombie + "|" + $target.Position
    }
    if ($side -eq "client" -and $event -eq "WorldSoundZombieThump") {
        $legacyClients += $candidate
    } elseif ($side -eq "server" -and $event -eq "WorldSoundServerThumpPacket") {
        $legacyServers += $candidate
    }
}

$serversByKey = @{}
foreach ($candidate in $legacyServers) {
    if (-not $serversByKey.ContainsKey($candidate.Key)) {
        $serversByKey[$candidate.Key] = @()
    }
    $serversByKey[$candidate.Key] += $candidate
}

$usedServerRecords = @{}
$legacyDuplicatePairs = @()
$legacyUncertainPairs = @()
foreach ($client in @($legacyClients | Sort-Object { $_.Record.Timestamp })) {
    if (-not $serversByKey.ContainsKey($client.Key)) {
        continue
    }

    $best = $null
    $bestDelta = [long]::MaxValue
    $bestScore = [long]::MaxValue
    $bestUncertain = $false
    foreach ($server in $serversByKey[$client.Key]) {
        if ($usedServerRecords.ContainsKey([string]$server.Record.Id)) {
            continue
        }
        $delta = [long]$server.Record.Timestamp - [long]$client.Record.Timestamp
        $sameClock = $server.Record.Path -eq $client.Record.Path
        if ($sameClock -and ($delta -lt 0 -or $delta -gt $DuplicateWindowMs)) {
            continue
        }
        if (-not [string]::IsNullOrWhiteSpace($client.Damage) -and -not [string]::IsNullOrWhiteSpace($server.Damage)) {
            $clientDamage = 0.0
            $serverDamage = 0.0
            $numberStyle = [System.Globalization.NumberStyles]::Float
            $invariantCulture = [System.Globalization.CultureInfo]::InvariantCulture
            if ([double]::TryParse($client.Damage, $numberStyle, $invariantCulture, [ref]$clientDamage) -and
                [double]::TryParse($server.Damage, $numberStyle, $invariantCulture, [ref]$serverDamage)) {
                if ([math]::Abs($clientDamage - $serverDamage) -gt 0.00001) {
                    continue
                }
            }
        }
        $score = if ($sameClock) { $delta } else { [math]::Abs($delta) }
        if ($score -lt $bestScore) {
            $best = $server
            $bestDelta = $delta
            $bestScore = $score
            $bestUncertain = -not $sameClock
        }
    }

    if ($null -ne $best) {
        $usedServerRecords[[string]$best.Record.Id] = $true
        $pair = [pscustomobject]@{
            Zombie = $client.Zombie
            Position = $client.Position
            Damage = $client.Damage
            DeltaMs = $bestDelta
            ClientPath = $client.Record.Path
            ClientLine = $client.Record.Line
            ServerPath = $best.Record.Path
            ServerLine = $best.Record.Line
        }
        if ($bestUncertain) {
            $legacyUncertainPairs += $pair
        } else {
            $legacyDuplicatePairs += $pair
        }
    }
}

if ($legacyDuplicatePairs.Count -gt 0) {
    $deltaStats = $legacyDuplicatePairs | Measure-Object -Property DeltaMs -Minimum -Maximum -Average
    $violations += [pscustomobject]@{
        Code = "LEGACY_DUPLICATE_WINDOW"
        Path = "(multiple)"
        Line = 0
        Message = "$($legacyDuplicatePairs.Count) client/server IsoWindow pair(s) within ${DuplicateWindowMs}ms; delta min=$([math]::Round($deltaStats.Minimum, 2))ms avg=$([math]::Round($deltaStats.Average, 2))ms max=$([math]::Round($deltaStats.Maximum, 2))ms"
    }
}
if ($legacyUncertainPairs.Count -gt 0) {
    $evidenceGaps += [pscustomobject]@{
        Code = "LEGACY_MIRROR_CLOCK_UNCERTAIN"
        Path = "(multiple)"
        Line = 0
        Message = "$($legacyUncertainPairs.Count) possible legacy client/server mirror pair(s) span separate process clocks; correlation is uncertain, not an invariant failure"
    }
}

# 42.20 structure callbacks deliberately produce a client signal and a server
# observation for delegated client-direct objects. The pair is expected only
# when the server decision is skip_client_mirror. Match by the stable
# correlationKey so cross-tick and cross-runtime captures remain diagnosable.
$directClientSignals = @()
$directServerSignals = @()
foreach ($record in $allRecords) {
    if ($record.RecordType -ne "STRUCTURE_SIGNAL") { continue }
    $family = Get-BhzField -Record $record -Names @("family")
    $correlation = Get-BhzField -Record $record -Names @("correlationKey")
    $side = ([string](Get-BhzField -Record $record -Names @("side"))).ToLowerInvariant()
    $decision = ([string](Get-BhzField -Record $record -Names @("decision"))).ToLowerInvariant()
    if ($family -ne "client_direct" -or [string]::IsNullOrWhiteSpace($correlation)) { continue }
    $candidate = [pscustomobject]@{ Record = $record; CorrelationKey = $correlation }
    if ($side -eq "client" -and $decision -eq "apply_local") {
        $directClientSignals += $candidate
    } elseif (($side -eq "server" -or $side -eq "listen") -and $decision -eq "skip_client_mirror") {
        $directServerSignals += $candidate
    }
}

$directServerByKey = @{}
foreach ($candidate in $directServerSignals) {
    if (-not $directServerByKey.ContainsKey($candidate.CorrelationKey)) {
        $directServerByKey[$candidate.CorrelationKey] = @()
    }
    $directServerByKey[$candidate.CorrelationKey] += $candidate
}
$directSuppressionsBySignalId = @{}
foreach ($record in @($allRecords | Where-Object {
    $_.RecordType -eq "CLIENT_DIRECT_MIRROR_SUPPRESSED"
})) {
    $rpcSignalId = Get-BhzField -Record $record -Names @("rpcSignalId")
    if (-not (Test-BhzStableId $rpcSignalId)) { continue }
    if (-not $directSuppressionsBySignalId.ContainsKey($rpcSignalId)) {
        $directSuppressionsBySignalId[$rpcSignalId] = @()
    }
    $directSuppressionsBySignalId[$rpcSignalId] += $record
}
$usedDirectServer = @{}
$usedDirectSuppression = @{}
$directMirrorPairs = @()
foreach ($client in @($directClientSignals | Sort-Object { $_.Record.Timestamp })) {
    $best = $null
    $bestDelta = [long]::MaxValue
    if ($directServerByKey.ContainsKey($client.CorrelationKey)) {
        foreach ($server in $directServerByKey[$client.CorrelationKey]) {
            if ($usedDirectServer.ContainsKey([string]$server.Record.Id)) { continue }
            $delta = [long]$server.Record.Timestamp - [long]$client.Record.Timestamp
            # Client and server timestamps are different clocks. CorrelationKey
            # is the authority boundary; time is diagnostic only.
            if ([math]::Abs($delta) -lt [math]::Abs($bestDelta)) {
                $best = $server
                $bestDelta = $delta
            }
        }
    }
    if ($null -ne $best) {
        $usedDirectServer[[string]$best.Record.Id] = $true
        $directMirrorPairs += [pscustomobject]@{
            CorrelationKey = $client.CorrelationKey
            DeltaMs = $bestDelta
            ClientPath = $client.Record.Path
            ClientLine = $client.Record.Line
            ServerPath = $best.Record.Path
            ServerLine = $best.Record.Line
        }
        continue
    }

    # A validated final-barricade RPC may reserve and consume the mirrored
    # server world sound before target resolution, so no STRUCTURE_SIGNAL is
    # emitted for that mirror. rpcSignalId ties the suppression to the original
    # client STRUCTURE_SIGNAL without relying on process clocks.
    $clientSignalId = Get-BhzField -Record $client.Record -Names @("signalId")
    if ((Test-BhzStableId $clientSignalId) -and $directSuppressionsBySignalId.ContainsKey($clientSignalId)) {
        $suppression = @($directSuppressionsBySignalId[$clientSignalId] | Where-Object {
            -not $usedDirectSuppression.ContainsKey([string]$_.Id)
        } | Select-Object -First 1)
        if ($suppression.Count -eq 1) {
            $record = $suppression[0]
            $usedDirectSuppression[[string]$record.Id] = $true
            $directMirrorPairs += [pscustomobject]@{
                CorrelationKey = $client.CorrelationKey
                DeltaMs = [long]$record.Timestamp - [long]$client.Record.Timestamp
                ClientPath = $client.Record.Path
                ClientLine = $client.Record.Line
                ServerPath = $record.Path
                ServerLine = $record.Line
            }
        }
    }
}

$hasClientSchemaEvidence = @($allSessionHeaders | Where-Object {
    (Get-BhzField -Record $_ -Names @("role", "side")) -ieq "client"
}).Count -gt 0
$hasServerSchemaEvidence = @($allSessionHeaders | Where-Object {
    (Get-BhzField -Record $_ -Names @("role", "side")) -match '^(?i:server|listen)$'
}).Count -gt 0
if ($hasClientSchemaEvidence -and $hasServerSchemaEvidence) {
    # Use the pair count rather than timestamps: separate process clocks and
    # normal packet latency make millisecond ordering non-authoritative.
    $unmatchedClientCount = [math]::Max(0, $directClientSignals.Count - $directMirrorPairs.Count)
    $unmatchedServerCount = [math]::Max(0, $directServerSignals.Count - $directMirrorPairs.Count)
    if ($unmatchedClientCount -gt 0 -or $unmatchedServerCount -gt 0) {
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_UNCERTAIN"
            Path = "(multiple)"
            Line = 0
            Message = "correlationKey pairing incomplete: client=$unmatchedClientCount server=$unmatchedServerCount; timestamps were not treated as a cross-process invariant"
        }
    }
}

# A delegated server apply/route for client-direct authority is invalid. A
# server-owned zombie and a listen host's locally-owned zombie are legitimate
# local authority and must not be reported as false server mirror applies.
$directServerApplyRecords = @()
foreach ($record in $allRecords) {
    if ($record.RecordType -ne "STRUCTURE_SIGNAL") { continue }
    $family = Get-BhzField -Record $record -Names @("family")
    $correlation = Get-BhzField -Record $record -Names @("correlationKey")
    $side = ([string](Get-BhzField -Record $record -Names @("side"))).ToLowerInvariant()
    $decision = ([string](Get-BhzField -Record $record -Names @("decision"))).ToLowerInvariant()
    $reason = ([string](Get-BhzField -Record $record -Names @("reason"))).ToLowerInvariant()
    $ownerPresent = ([string](Get-BhzField -Record $record -Names @("ownerPresent"))).ToLowerInvariant()
    $legitimateLocalAuthority =
        ($side -eq "server" -and $decision -match '^(?:apply|apply_local|local_apply)$' -and
            $reason -eq "server_owned" -and $ownerPresent -ne "true") -or
        ($side -eq "listen" -and $decision -match '^(?:apply|apply_local|local_apply)$' -and
            $reason -eq "listen_authority")
    if (($family -eq "client_direct") -and (($side -eq "server") -or ($side -eq "listen")) -and
        ($decision -match '^(?:apply|apply_local|route|route_owner|server_route)$') -and
        (-not [string]::IsNullOrWhiteSpace($correlation)) -and
        (-not $legitimateLocalAuthority)) {
        $directServerApplyRecords += $record
    }
}
if ($directServerApplyRecords.Count -gt 0) {
    $violations += [pscustomobject]@{
        Code = "CLIENT_DIRECT_SERVER_APPLY"
        Path = "(multiple)"
        Line = 0
        Message = "$($directServerApplyRecords.Count) client-direct structure signal(s) were applied or routed on server/listen authority"
    }
}

# Schema-v3 release evidence must show that every observed mutation can be
# correlated and survives both the immediate and retention health checkpoints.
# MP sends additionally require a terminal server decision. Missing companion
# logs are incomplete evidence, not proof of a gameplay invariant failure.
$schemaV3Headers = @($allSessionHeaders | Where-Object {
    $value = Get-BhzField -Record $_ -Names @("schemaVersion", "schema")
    $value -match '^\s*(\d+)' -and [int]$Matches[1] -ge 3
})
$schemaV3Records = @($allRecords | Where-Object {
    $value = Get-BhzField -Record $_ -Names @("schemaVersion", "schema")
    $value -match '^\s*(\d+)' -and [int]$Matches[1] -ge 3
})
$schemaV3Applies = @($schemaV3Records | Where-Object { $_.RecordType -match '^(?:HIT_APPLY|DAMAGE_APPLY)$' })
$schemaV3Health = @($schemaV3Records | Where-Object { $_.RecordType -eq "HEALTH_VERIFY" })
$schemaV3RpcSends = @($schemaV3Records | Where-Object { $_.RecordType -eq "RPC_SEND" })
$schemaV3RpcApplies = @($schemaV3Records | Where-Object { $_.RecordType -eq "RPC_APPLY" })
$schemaV3RpcRejects = @($schemaV3Records | Where-Object { $_.RecordType -eq "RPC_REJECT" })
$schemaV3RpcTerminals = @($schemaV3RpcApplies + $schemaV3RpcRejects)

foreach ($record in @($schemaV3Records | Where-Object { $_.RecordType -eq "LOGGING_DISABLED" })) {
    $evidenceGaps += [pscustomobject]@{
        Code = "LOGGING_DISABLED"
        Path = $record.Path
        Line = $record.Line
        Message = "diagnostic logging was disabled before the capture ended; later gameplay cannot be proven"
    }
}
foreach ($record in @($schemaV3Records | Where-Object {
    $_.RecordType -eq "HIT_SIGNAL_UNAVAILABLE" -and
    (Get-BhzField -Record $_ -Names @("action")) -eq "skip_damage"
})) {
    $evidenceGaps += [pscustomobject]@{
        Code = "HIT_SIGNAL_UNAVAILABLE"
        Path = $record.Path
        Line = $record.Line
        Message = "required live hit signal was unavailable and damage was skipped"
    }
}
foreach ($record in @($schemaV3Records | Where-Object { $_.RecordType -eq "THUMPABLE_PAIR_AMBIGUOUS" })) {
    $evidenceGaps += [pscustomobject]@{
        Code = "THUMPABLE_PAIR_AMBIGUOUS"
        Path = $record.Path
        Line = $record.Line
        Message = "delegated IsoThumpable callback could not be assigned to one pending target and damage was skipped"
    }
}

$healthByApplyKey = @{}
foreach ($record in $schemaV3Health) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
    if (-not (Test-BhzStableId $hitId) -or -not (Test-BhzStableId $runtimeId) -or
        -not (Test-BhzStableId $worldId)) { continue }
    $key = $runtimeId + "|" + $worldId + "|" + $hitId
    if (-not $healthByApplyKey.ContainsKey($key)) { $healthByApplyKey[$key] = @() }
    $healthByApplyKey[$key] += $record
}

foreach ($record in $schemaV3Applies) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
    if (-not (Test-BhzStableId $hitId) -or -not (Test-BhzStableId $runtimeId) -or
        -not (Test-BhzStableId $worldId)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "HIT_IDENTITY_UNAVAILABLE"
            Path = $record.Path
            Line = $record.Line
            Message = "schema-v3 apply is missing a stable runtimeId, worldId, or hitId"
        }
        continue
    }

    $key = $runtimeId + "|" + $worldId + "|" + $hitId
    $checkpoints = @(if ($healthByApplyKey.ContainsKey($key)) { @($healthByApplyKey[$key]) } else { @() })
    if ($checkpoints.Count -eq 0) {
        $evidenceGaps += [pscustomobject]@{
            Code = "HEALTH_CHECKPOINT_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$hitId has no HEALTH_VERIFY record in runtime=$runtimeId world=$worldId"
        }
        continue
    }

    $checkpointNames = @($checkpoints | ForEach-Object {
        ([string](Get-BhzField -Record $_ -Names @("checkpoint"))).ToLowerInvariant()
    })
    if ($checkpointNames -notcontains "next_tick") {
        $evidenceGaps += [pscustomobject]@{
            Code = "HEALTH_NEXT_TICK_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$hitId has no next_tick health checkpoint"
        }
    }
    if ($checkpointNames -notcontains "retention") {
        $evidenceGaps += [pscustomobject]@{
            Code = "HEALTH_RETENTION_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$hitId has no retention health checkpoint"
        }
    }
    if (@($checkpoints | Where-Object {
        (Get-BhzField -Record $_ -Names @("status")) -ieq "unavailable"
    }).Count -gt 0) {
        $evidenceGaps += [pscustomobject]@{
            Code = "HEALTH_CHECKPOINT_UNAVAILABLE"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$hitId contains an unavailable health checkpoint"
        }
    }
}

$rpcApplyIds = @{}
foreach ($record in $schemaV3RpcApplies) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    if (Test-BhzStableId $hitId) {
        if (-not $rpcApplyIds.ContainsKey($hitId)) { $rpcApplyIds[$hitId] = @() }
        $rpcApplyIds[$hitId] += $record
    }
}
$rpcRejectIds = @{}
foreach ($record in $schemaV3RpcRejects) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $reason = Get-BhzField -Record $record -Names @("reason")
    $evidenceGaps += [pscustomobject]@{
        Code = "RPC_REJECTED"
        Path = $record.Path
        Line = $record.Line
        Message = "RPC_REJECT reason=$reason does not establish successful health convergence"
    }
    if ($reason -match '^(?:args_not_table|bad_zombie_id|bad_damage|missing_sender|owner_mismatch|unknown_route|route_owner_mismatch|damage_validation)$') {
        $violations += [pscustomobject]@{
            Code = "RPC_REJECT_PROTOCOL_FAILURE"
            Path = $record.Path
            Line = $record.Line
            Message = "deterministic malformed, authority, or validation rejection: reason=$reason"
        }
    }
    if (Test-BhzStableId $hitId) {
        if (-not $rpcRejectIds.ContainsKey($hitId)) { $rpcRejectIds[$hitId] = @() }
        $rpcRejectIds[$hitId] += $record
    }
}
$rpcSendIds = @{}
foreach ($record in $schemaV3RpcSends) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    if (-not (Test-BhzStableId $hitId)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_IDENTITY_UNAVAILABLE"
            Path = $record.Path
            Line = $record.Line
            Message = "RPC_SEND has no stable hitId"
        }
        continue
    }
    if (-not $rpcSendIds.ContainsKey($hitId)) { $rpcSendIds[$hitId] = @() }
    $rpcSendIds[$hitId] += $record
    if (-not $rpcApplyIds.ContainsKey($hitId)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_APPLY_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$hitId has RPC_SEND but no successful RPC_APPLY in the supplied logs"
        }
    }
}
foreach ($entry in $rpcApplyIds.GetEnumerator()) {
    if (-not $rpcSendIds.ContainsKey($entry.Key)) {
        $record = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_SEND_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$($entry.Key) has RPC_APPLY but no RPC_SEND in the supplied logs"
        }
    }
    if (@($entry.Value).Count -gt 1) {
        $record = @($entry.Value)[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_RPC_APPLY"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$($entry.Key) contains more than one RPC_APPLY terminal"
        }
    }
    if ($rpcRejectIds.ContainsKey($entry.Key)) {
        $record = @($rpcRejectIds[$entry.Key])[0]
        $violations += [pscustomobject]@{
            Code = "RPC_TERMINAL_CONFLICT"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$($entry.Key) contains both RPC_APPLY and RPC_REJECT terminals"
        }
    }
}
foreach ($entry in $rpcRejectIds.GetEnumerator()) {
    if (-not $rpcSendIds.ContainsKey($entry.Key)) {
        $record = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_SEND_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$($entry.Key) has RPC_REJECT but no RPC_SEND in the supplied logs"
        }
    }
    $reasons = @($entry.Value | ForEach-Object {
        Get-BhzField -Record $_ -Names @("reason")
    } | Sort-Object -Unique)
    if ($reasons.Count -gt 1) {
        $record = @($entry.Value)[1]
        $violations += [pscustomobject]@{
            Code = "RPC_REJECT_CONFLICT"
            Path = $record.Path
            Line = $record.Line
            Message = "hitId=$($entry.Key) contains mismatched RPC_REJECT reasons: " + ($reasons -join ", ")
        }
    }
}

# Accepted client-direct structure RPCs reserve one matching mirrored world
# sound. The final-barricade validation fallback uses the same hitId and must
# converge through RPC_APPLY before that reservation is suppressed.
$mirrorFallbacks = @($schemaV3Records | Where-Object { $_.RecordType -eq "RPC_VALIDATION_FALLBACK" })
$mirrorExpectations = @($schemaV3Records | Where-Object { $_.RecordType -eq "CLIENT_DIRECT_MIRROR_EXPECTED" })
$mirrorSuppressions = @($schemaV3Records | Where-Object { $_.RecordType -eq "CLIENT_DIRECT_MIRROR_SUPPRESSED" })
$mirrorExpirations = @($schemaV3Records | Where-Object { $_.RecordType -eq "CLIENT_DIRECT_MIRROR_EXPIRED" })
$mirrorFallbacksByKey = @{}
$mirrorExpectationsByKey = @{}
$mirrorSuppressionsByKey = @{}
$mirrorExpirationsByKey = @{}
foreach ($spec in @(
    [pscustomobject]@{ Records = $mirrorFallbacks; Table = $mirrorFallbacksByKey },
    [pscustomobject]@{ Records = $mirrorExpectations; Table = $mirrorExpectationsByKey },
    [pscustomobject]@{ Records = $mirrorSuppressions; Table = $mirrorSuppressionsByKey },
    [pscustomobject]@{ Records = $mirrorExpirations; Table = $mirrorExpirationsByKey }
)) {
    foreach ($record in @($spec.Records)) {
        $key = Get-BhzRuntimeWorldHitKey -Item $record
        if (-not (Test-BhzStableId $key)) {
            $evidenceGaps += [pscustomobject]@{
                Code = "CLIENT_DIRECT_MIRROR_IDENTITY_UNAVAILABLE"
                Path = $record.Path
                Line = $record.Line
                Message = "$($record.RecordType) requires stable runtimeId, worldId, and hitId"
            }
            continue
        }
        if (-not $spec.Table.ContainsKey($key)) { $spec.Table[$key] = @() }
        $spec.Table[$key] += $record
    }
}

foreach ($entry in $mirrorExpectationsByKey.GetEnumerator()) {
    $expected = @($entry.Value)
    if ($expected.Count -gt 1) {
        $record = $expected[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_CLIENT_DIRECT_MIRROR_EXPECTED"
            Path = $record.Path
            Line = $record.Line
            Message = "client-direct mirror identity=$($entry.Key) was reserved more than once"
        }
    }
    $terminals = @()
    if ($mirrorSuppressionsByKey.ContainsKey($entry.Key)) { $terminals += @($mirrorSuppressionsByKey[$entry.Key]) }
    if ($mirrorExpirationsByKey.ContainsKey($entry.Key)) { $terminals += @($mirrorExpirationsByKey[$entry.Key]) }
    if ($terminals.Count -eq 0) {
        $record = $expected[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_TERMINAL_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "expected client-direct mirror has no SUPPRESSED or EXPIRED terminal"
        }
    } elseif ($terminals.Count -gt 1) {
        $record = $terminals[1]
        $violations += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_TERMINAL_CONFLICT"
            Path = $record.Path
            Line = $record.Line
            Message = "client-direct mirror identity=$($entry.Key) has multiple terminal records"
        }
    }
}

foreach ($entry in $mirrorSuppressionsByKey.GetEnumerator()) {
    $suppressed = @($entry.Value)
    if ($suppressed.Count -gt 1) {
        $record = $suppressed[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_CLIENT_DIRECT_MIRROR_SUPPRESSED"
            Path = $record.Path
            Line = $record.Line
            Message = "client-direct mirror identity=$($entry.Key) was suppressed more than once"
        }
    }
    $record = $suppressed[0]
    if (-not $mirrorExpectationsByKey.ContainsKey($entry.Key)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_EXPECTED_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "CLIENT_DIRECT_MIRROR_SUPPRESSED has no matching EXPECTED origin"
        }
    }
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $rpcApplies = @(if ($rpcApplyIds.ContainsKey($hitId)) { @($rpcApplyIds[$hitId]) } else { @() })
    if ($rpcApplies.Count -eq 0) {
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_RPC_APPLY_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "suppressed client-direct mirror has no matching RPC_APPLY"
        }
    }
}

foreach ($entry in $mirrorExpirationsByKey.GetEnumerator()) {
    foreach ($record in @($entry.Value)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_EXPIRED"
            Path = $record.Path
            Line = $record.Line
            Message = "expected client-direct mirror expired without suppression: reason=" + (Get-BhzField -Record $record -Names @("reason"))
        }
    }
    if (-not $mirrorExpectationsByKey.ContainsKey($entry.Key)) {
        $record = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "CLIENT_DIRECT_MIRROR_EXPECTED_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "CLIENT_DIRECT_MIRROR_EXPIRED has no matching EXPECTED origin"
        }
    }
}

foreach ($entry in $mirrorFallbacksByKey.GetEnumerator()) {
    $fallbacks = @($entry.Value)
    $record = $fallbacks[0]
    if ($fallbacks.Count -gt 1) {
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_RPC_VALIDATION_FALLBACK"
            Path = $fallbacks[1].Path
            Line = $fallbacks[1].Line
            Message = "fallback identity=$($entry.Key) was accepted more than once"
        }
    }
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $rpcApplies = @(if ($rpcApplyIds.ContainsKey($hitId)) { @($rpcApplyIds[$hitId]) } else { @() })
    if ($rpcApplies.Count -ne 1) {
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_VALIDATION_FALLBACK_APPLY_INCOMPLETE"
            Path = $record.Path
            Line = $record.Line
            Message = "accepted validation fallback must correlate with exactly one RPC_APPLY"
        }
    }
    if (-not $mirrorExpectationsByKey.ContainsKey($entry.Key) -or
        -not $mirrorSuppressionsByKey.ContainsKey($entry.Key)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "RPC_VALIDATION_FALLBACK_MIRROR_INCOMPLETE"
            Path = $record.Path
            Line = $record.Line
            Message = "accepted validation fallback must correlate with one EXPECTED and SUPPRESSED mirror lifecycle"
        }
    }
}

# Vehicle marker lifecycle. A marker may be confirmed immediately when the
# matching world sound is already present, so VEHICLE_MARKER_HIT does not always
# have a QUEUED predecessor. Queued markers, however, must reach exactly one
# success or fail-closed terminal, and every successful marker must produce one
# local vehicle HIT_APPLY with the same runtime/world/hit identity.
$vehicleMarkerQueues = @($schemaV3Records | Where-Object { $_.RecordType -eq "VEHICLE_MARKER_QUEUED" })
$vehicleMarkerHits = @($schemaV3Records | Where-Object { $_.RecordType -eq "VEHICLE_MARKER_HIT" })
$vehicleMarkerFailures = @($schemaV3Records | Where-Object {
    $_.RecordType -match '^VEHICLE_MARKER_(?:EXPIRED|SUPERSEDED|REJECTED)$'
})
$vehicleApplies = @($schemaV3Applies | Where-Object {
    (Get-BhzField -Record $_ -Names @("eventCountModel")) -eq "vehicle_marker" -or
    (Get-BhzField -Record $_ -Names @("hitId")) -match ':vehicle:'
})
$vehicleQueuesByKey = @{}
$vehicleHitsByKey = @{}
$vehicleFailuresByKey = @{}
$vehicleAppliesByKey = @{}
$vehicleHitsByHitId = @{}
foreach ($spec in @(
    [pscustomobject]@{ Records = $vehicleMarkerQueues; Table = $vehicleQueuesByKey },
    [pscustomobject]@{ Records = $vehicleMarkerHits; Table = $vehicleHitsByKey },
    [pscustomobject]@{ Records = $vehicleMarkerFailures; Table = $vehicleFailuresByKey },
    [pscustomobject]@{ Records = $vehicleApplies; Table = $vehicleAppliesByKey }
)) {
    foreach ($record in @($spec.Records)) {
        $key = Get-BhzRuntimeWorldHitKey -Item $record
        if (-not (Test-BhzStableId $key)) {
            $evidenceGaps += [pscustomobject]@{
                Code = "VEHICLE_LIFECYCLE_IDENTITY_UNAVAILABLE"
                Path = $record.Path
                Line = $record.Line
                Message = "$($record.RecordType) requires stable runtimeId, worldId, and hitId"
            }
            continue
        }
        if (-not $spec.Table.ContainsKey($key)) { $spec.Table[$key] = @() }
        $spec.Table[$key] += $record
        if ($record.RecordType -eq "VEHICLE_MARKER_HIT") {
            $hitId = Get-BhzField -Record $record -Names @("hitId")
            if (-not $vehicleHitsByHitId.ContainsKey($hitId)) { $vehicleHitsByHitId[$hitId] = @() }
            $vehicleHitsByHitId[$hitId] += $record
        }
    }
}

foreach ($entry in $vehicleQueuesByKey.GetEnumerator()) {
    $queues = @($entry.Value)
    if ($queues.Count -gt 1) {
        $record = $queues[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_VEHICLE_MARKER_QUEUE"
            Path = $record.Path
            Line = $record.Line
            Message = "vehicle marker identity=$($entry.Key) was queued more than once"
        }
    }
    $terminals = @()
    if ($vehicleHitsByKey.ContainsKey($entry.Key)) { $terminals += @($vehicleHitsByKey[$entry.Key]) }
    if ($vehicleFailuresByKey.ContainsKey($entry.Key)) { $terminals += @($vehicleFailuresByKey[$entry.Key]) }
    if ($terminals.Count -eq 0) {
        $record = $queues[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "VEHICLE_MARKER_TERMINAL_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "queued vehicle marker has no HIT, EXPIRED, SUPERSEDED, or REJECTED terminal"
        }
    } elseif ($terminals.Count -gt 1) {
        $record = $terminals[1]
        $violations += [pscustomobject]@{
            Code = "VEHICLE_MARKER_TERMINAL_CONFLICT"
            Path = $record.Path
            Line = $record.Line
            Message = "queued vehicle marker identity=$($entry.Key) has multiple terminal records"
        }
    }
}

foreach ($entry in $vehicleHitsByKey.GetEnumerator()) {
    $hits = @($entry.Value)
    if ($hits.Count -gt 1) {
        $record = $hits[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_VEHICLE_MARKER_HIT"
            Path = $record.Path
            Line = $record.Line
            Message = "vehicle marker identity=$($entry.Key) was confirmed more than once"
        }
    }
    $applies = @(if ($vehicleAppliesByKey.ContainsKey($entry.Key)) {
        @($vehicleAppliesByKey[$entry.Key])
    } else { @() })
    if ($applies.Count -eq 0) {
        $record = $hits[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "VEHICLE_MARKER_APPLY_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "confirmed vehicle marker has no matching local vehicle HIT_APPLY"
        }
    } elseif ($applies.Count -gt 1) {
        $record = $applies[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_VEHICLE_MARKER_APPLY"
            Path = $record.Path
            Line = $record.Line
            Message = "confirmed vehicle marker identity=$($entry.Key) produced multiple local HIT_APPLY records"
        }
    }
}

foreach ($entry in $vehicleAppliesByKey.GetEnumerator()) {
    if ($vehicleHitsByKey.ContainsKey($entry.Key)) { continue }
    $record = @($entry.Value)[0]
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $runtimeWorld = Get-BhzRuntimeWorldKey -Item $record
    $hasServerConvergence = @($schemaV3RpcApplies | Where-Object {
        (Get-BhzField -Record $_ -Names @("hitId")) -eq $hitId -and
        (Get-BhzRuntimeWorldKey -Item $_) -eq $runtimeWorld
    }).Count -gt 0
    if ($hasServerConvergence -and $vehicleHitsByHitId.ContainsKey($hitId)) { continue }
    $evidenceGaps += [pscustomobject]@{
        Code = "VEHICLE_APPLY_MARKER_MISSING"
        Path = $record.Path
        Line = $record.Line
        Message = "vehicle HIT_APPLY has no matching marker hit or correlated server RPC convergence evidence"
    }
}

foreach ($entry in $vehicleFailuresByKey.GetEnumerator()) {
    $failures = @($entry.Value)
    foreach ($record in $failures) {
        $evidenceGaps += [pscustomobject]@{
            Code = $record.RecordType
            Path = $record.Path
            Line = $record.Line
            Message = "vehicle marker ended fail-closed: reason=" + (Get-BhzField -Record $record -Names @("reason"))
        }
    }
    if ($vehicleHitsByKey.ContainsKey($entry.Key) -or $vehicleAppliesByKey.ContainsKey($entry.Key)) {
        $record = $failures[0]
        $violations += [pscustomobject]@{
            Code = "VEHICLE_MARKER_FAILURE_APPLY_CONFLICT"
            Path = $record.Path
            Line = $record.Line
            Message = "fail-closed vehicle marker identity=$($entry.Key) also has a HIT or HIT_APPLY"
        }
    }
    $requiresQueue = @($failures | Where-Object {
        $_.RecordType -match '^VEHICLE_MARKER_(?:EXPIRED|SUPERSEDED)$'
    }).Count -gt 0
    if ($requiresQueue -and -not $vehicleQueuesByKey.ContainsKey($entry.Key)) {
        $record = $failures[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "VEHICLE_MARKER_QUEUE_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "$($record.RecordType) has no matching QUEUED origin"
        }
    }
    foreach ($record in @($failures | Where-Object { $_.RecordType -eq "VEHICLE_MARKER_SUPERSEDED" })) {
        $replacementHitId = Get-BhzField -Record $record -Names @("replacementHitId")
        $replacementKey = (Get-BhzRuntimeWorldKey -Item $record) + "|" + $replacementHitId
        if (-not (Test-BhzStableId $replacementHitId) -or
            -not $vehicleQueuesByKey.ContainsKey($replacementKey)) {
            $evidenceGaps += [pscustomobject]@{
                Code = "VEHICLE_MARKER_REPLACEMENT_MISSING"
                Path = $record.Path
                Line = $record.Line
                Message = "superseded vehicle marker has no matching replacement QUEUED identity"
            }
        }
    }
}

$serverRouteOrigins = @($schemaV3Records | Where-Object {
    $_.RecordType -match '^SERVER_ROUTE_(?:SEND|QUEUE|RETRY_QUEUE)$'
})
$serverRouteTerminals = @($schemaV3Records | Where-Object {
    $_.RecordType -match '^SERVER_ROUTE_(?:APPLY|APPLY_AFTER_AUTH_RETURN|ALREADY_OBSERVED_AFTER_AUTH_RETURN)$'
})
$serverRouteOriginsByHit = @{}
$serverRouteOriginsByKey = @{}
$serverRouteTerminalsByHit = @{}
$serverRouteTerminalsByKey = @{}
foreach ($record in $serverRouteOrigins) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $routeKey = Get-BhzServerRouteKey -Record $record
    if (-not (Test-BhzStableId $hitId) -and -not (Test-BhzStableId $routeKey)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SERVER_ROUTE_IDENTITY_UNAVAILABLE"
            Path = $record.Path
            Line = $record.Line
            Message = "$($record.RecordType) has neither a stable hitId nor route key"
        }
        continue
    }
    if (Test-BhzStableId $hitId) {
        if (-not $serverRouteOriginsByHit.ContainsKey($hitId)) { $serverRouteOriginsByHit[$hitId] = @() }
        $serverRouteOriginsByHit[$hitId] += $record
    } elseif (Test-BhzStableId $routeKey) {
        if (-not $serverRouteOriginsByKey.ContainsKey($routeKey)) { $serverRouteOriginsByKey[$routeKey] = @() }
        $serverRouteOriginsByKey[$routeKey] += $record
    }
}
foreach ($record in $serverRouteTerminals) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $routeKey = Get-BhzServerRouteKey -Record $record
    if (-not (Test-BhzStableId $hitId) -and -not (Test-BhzStableId $routeKey)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SERVER_ROUTE_IDENTITY_UNAVAILABLE"
            Path = $record.Path
            Line = $record.Line
            Message = "$($record.RecordType) has neither a stable hitId nor route key"
        }
        continue
    }
    if (Test-BhzStableId $hitId) {
        if (-not $serverRouteTerminalsByHit.ContainsKey($hitId)) { $serverRouteTerminalsByHit[$hitId] = @() }
        $serverRouteTerminalsByHit[$hitId] += $record
    } elseif (Test-BhzStableId $routeKey) {
        if (-not $serverRouteTerminalsByKey.ContainsKey($routeKey)) { $serverRouteTerminalsByKey[$routeKey] = @() }
        $serverRouteTerminalsByKey[$routeKey] += $record
    }
    $hasOrigin = if (Test-BhzStableId $hitId) {
        $serverRouteOriginsByHit.ContainsKey($hitId)
    } elseif (Test-BhzStableId $routeKey) {
        $serverRouteOriginsByKey.ContainsKey($routeKey)
    } else { $false }
    if (-not $hasOrigin) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SERVER_ROUTE_ORIGIN_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "$($record.RecordType) has no matching SEND/QUEUE origin in the supplied logs"
        }
    }
}
foreach ($record in $serverRouteOrigins) {
    $hitId = Get-BhzField -Record $record -Names @("hitId")
    $routeKey = Get-BhzServerRouteKey -Record $record
    $hasTerminal = if (Test-BhzStableId $hitId) {
        $serverRouteTerminalsByHit.ContainsKey($hitId)
    } elseif (Test-BhzStableId $routeKey) {
        $serverRouteTerminalsByKey.ContainsKey($routeKey)
    } else { $false }
    if (-not $hasTerminal) {
        $evidenceGaps += [pscustomobject]@{
            Code = "SERVER_ROUTE_APPLY_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "$($record.RecordType) has no APPLY, APPLY_AFTER_AUTH_RETURN, or ALREADY_OBSERVED_AFTER_AUTH_RETURN terminal"
        }
    }
}
foreach ($record in @($schemaV3Records | Where-Object {
    $_.RecordType -match '^SERVER_ROUTE_(?:EXPIRED|COMMAND_EXPIRED)$'
})) {
    $evidenceGaps += [pscustomobject]@{
        Code = "SERVER_ROUTE_EXPIRED"
        Path = $record.Path
        Line = $record.Line
        Message = "$($record.RecordType) indicates routed damage was not confirmed"
    }
}

$thumpablePairWaits = @($schemaV3Records | Where-Object { $_.RecordType -eq "THUMPABLE_PAIR_WAIT" })
$thumpablePairMatches = @($schemaV3Records | Where-Object { $_.RecordType -eq "THUMPABLE_PAIR_MATCH" })
$thumpablePairExpirations = @($schemaV3Records | Where-Object { $_.RecordType -eq "THUMPABLE_PAIR_EXPIRED" })
$pairWaitsByKey = @{}
$pairMatchesByKey = @{}
$pairExpirationsByKey = @{}
foreach ($spec in @(
    [pscustomobject]@{ Records = $thumpablePairWaits; Table = $pairWaitsByKey },
    [pscustomobject]@{ Records = $thumpablePairMatches; Table = $pairMatchesByKey },
    [pscustomobject]@{ Records = $thumpablePairExpirations; Table = $pairExpirationsByKey }
)) {
    foreach ($record in @($spec.Records)) {
        $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
        $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
        $pairId = Get-BhzField -Record $record -Names @("pairId", "hitId", "firstSignalId")
        if (-not (Test-BhzStableId $runtimeId) -or -not (Test-BhzStableId $worldId) -or
            -not (Test-BhzStableId $pairId)) {
            $evidenceGaps += [pscustomobject]@{
                Code = "THUMPABLE_PAIR_IDENTITY_UNAVAILABLE"
                Path = $record.Path
                Line = $record.Line
                Message = "$($record.RecordType) is missing runtimeId, worldId, or pairId"
            }
            continue
        }
        $key = $runtimeId + "|" + $worldId + "|" + $pairId
        if (-not $spec.Table.ContainsKey($key)) { $spec.Table[$key] = @() }
        $spec.Table[$key] += $record
    }
}
foreach ($entry in $pairWaitsByKey.GetEnumerator()) {
    $hasMatch = $pairMatchesByKey.ContainsKey($entry.Key)
    $hasExpiry = $pairExpirationsByKey.ContainsKey($entry.Key)
    if (-not $hasMatch -and -not $hasExpiry) {
        $record = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_TERMINAL_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "delegated IsoThumpable pair has WAIT but no MATCH or EXPIRED terminal record"
        }
    }
    if ($hasMatch -and $hasExpiry) {
        $record = @($entry.Value)[0]
        $violations += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_CONFLICTING_TERMINAL"
            Path = $record.Path
            Line = $record.Line
            Message = "delegated IsoThumpable pair contains both MATCH and EXPIRED terminal records"
        }
    }
}
foreach ($entry in $pairMatchesByKey.GetEnumerator()) {
    if (-not $pairWaitsByKey.ContainsKey($entry.Key)) {
        $record = @($entry.Value)[0]
        $evidenceGaps += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_WAIT_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "THUMPABLE_PAIR_MATCH has no matching WAIT in the supplied logs"
        }
    }
    if (@($entry.Value).Count -gt 1) {
        $record = @($entry.Value)[1]
        $violations += [pscustomobject]@{
            Code = "DUPLICATE_THUMPABLE_PAIR_MATCH"
            Path = $record.Path
            Line = $record.Line
            Message = "delegated IsoThumpable pair was matched more than once"
        }
    }
    $matchRecord = @($entry.Value)[0]
    $hitId = Get-BhzField -Record $matchRecord -Names @("hitId", "pairId")
    $runtimeId = Get-BhzField -Record $matchRecord -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $matchRecord -Names @("worldId", "world")
    $secondSignalId = Get-BhzField -Record $matchRecord -Names @("secondSignalId")
    $completionRecords = @($schemaV3Records | Where-Object {
        $_.RecordType -eq "STRUCTURE_SIGNAL" -and
        (Get-BhzField -Record $_ -Names @("runtimeId", "runtime")) -eq $runtimeId -and
        (Get-BhzField -Record $_ -Names @("worldId", "world")) -eq $worldId -and
        (Get-BhzField -Record $_ -Names @("signalId")) -eq $secondSignalId -and
        (Get-BhzField -Record $_ -Names @("reason")) -eq "delegated_thumpable_pair_complete"
    })
    $localCompletions = @($completionRecords | Where-Object {
        (Get-BhzField -Record $_ -Names @("decision")) -eq "apply_local" -and
        (Get-BhzField -Record $_ -Names @("side", "role")) -eq "listen"
    })
    if ($localCompletions.Count -eq 1) {
        $localApplies = @($schemaV3Applies | Where-Object {
            (Get-BhzField -Record $_ -Names @("runtimeId", "runtime")) -eq $runtimeId -and
            (Get-BhzField -Record $_ -Names @("worldId", "world")) -eq $worldId -and
            (Get-BhzField -Record $_ -Names @("hitId")) -eq $hitId
        })
        if ($localApplies.Count -eq 0) {
            $evidenceGaps += [pscustomobject]@{
                Code = "THUMPABLE_PAIR_LOCAL_APPLY_MISSING"
                Path = $matchRecord.Path
                Line = $matchRecord.Line
                Message = "listen-host pair_local completion hitId=$hitId has no matching HIT_APPLY"
            }
        }
        $localRpcSends = @($schemaV3RpcSends | Where-Object {
            (Get-BhzField -Record $_ -Names @("hitId")) -eq $hitId
        })
        if ($serverRouteOriginsByHit.ContainsKey($hitId) -or $localRpcSends.Count -gt 0) {
            $violations += [pscustomobject]@{
                Code = "THUMPABLE_PAIR_LOCAL_RPC_CONFLICT"
                Path = $matchRecord.Path
                Line = $matchRecord.Line
                Message = "listen-host pair_local completion hitId=$hitId must apply once locally without a server route or damage RPC"
            }
        }
    } elseif ((Test-BhzStableId $hitId) -and -not $serverRouteOriginsByHit.ContainsKey($hitId)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_ROUTE_MISSING"
            Path = $matchRecord.Path
            Line = $matchRecord.Line
            Message = "remote-client delegated IsoThumpable pair hitId=$hitId has no SERVER_ROUTE_SEND/QUEUE record"
        }
    }
}
foreach ($entry in $pairExpirationsByKey.GetEnumerator()) {
    $record = @($entry.Value)[0]
    $evidenceGaps += [pscustomobject]@{
        Code = "THUMPABLE_PAIR_EXPIRED"
        Path = $record.Path
        Line = $record.Line
        Message = "delegated IsoThumpable pair expired and deliberately skipped damage"
    }
}

foreach ($record in @($schemaV3Records | Where-Object {
    $_.RecordType -eq "STRUCTURE_SIGNAL" -and
    (Get-BhzField -Record $_ -Names @("reason")) -eq "delegated_thumpable_pair_first"
})) {
    $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
    $signalId = Get-BhzField -Record $record -Names @("signalId")
    $key = $runtimeId + "|" + $worldId + "|" + $signalId
    if ((Get-BhzField -Record $record -Names @("decision")) -ne "await_pair" -or
        -not $pairWaitsByKey.ContainsKey($key)) {
        $evidenceGaps += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_WAIT_RECORD_MISSING"
            Path = $record.Path
            Line = $record.Line
            Message = "first delegated IsoThumpable callback lacks its matching await_pair/THUMPABLE_PAIR_WAIT record"
        }
    }
}
foreach ($record in @($schemaV3Records | Where-Object {
    $_.RecordType -eq "STRUCTURE_SIGNAL" -and
    (Get-BhzField -Record $_ -Names @("reason")) -eq "delegated_thumpable_pair_complete"
})) {
    $runtimeId = Get-BhzField -Record $record -Names @("runtimeId", "runtime")
    $worldId = Get-BhzField -Record $record -Names @("worldId", "world")
    $signalId = Get-BhzField -Record $record -Names @("signalId")
    $matching = @($thumpablePairMatches | Where-Object {
        (Get-BhzField -Record $_ -Names @("runtimeId", "runtime")) -eq $runtimeId -and
        (Get-BhzField -Record $_ -Names @("worldId", "world")) -eq $worldId -and
        (Get-BhzField -Record $_ -Names @("secondSignalId")) -eq $signalId
    })
    $decision = Get-BhzField -Record $record -Names @("decision")
    $side = Get-BhzField -Record $record -Names @("side", "role")
    $validCompletion = $decision -eq "route_owner" -or
        ($decision -eq "apply_local" -and $side -eq "listen")
    if (-not $validCompletion -or $matching.Count -ne 1) {
        $evidenceGaps += [pscustomobject]@{
            Code = "THUMPABLE_PAIR_COMPLETION_MISMATCH"
            Path = $record.Path
            Line = $record.Line
            Message = "completed delegated IsoThumpable callback must route_owner remotely or apply_local on listen host and match exactly one THUMPABLE_PAIR_MATCH secondSignalId"
        }
    }
}

if ($schemaV3Headers.Count -gt 0 -and $schemaV3Applies.Count -eq 0) {
    $evidenceGaps += [pscustomobject]@{
        Code = "NO_DAMAGE_EVIDENCE"
        Path = "(multiple)"
        Line = 0
        Message = "schema-v3 sessions contain no HIT_APPLY records; startup is valid but no live damage path was exercised"
    }
}

$totalLines = ($fileResults | Measure-Object -Property LineCount -Sum).Sum
$schemaFiles = @($fileResults | Where-Object { $_.SchemaVersion -ge 2 }).Count
$legacyFiles = $fileResults.Count - $schemaFiles
$analysisResult = if ($violations.Count -gt 0) {
    "FAIL"
} elseif ($evidenceGaps.Count -gt 0) {
    "INCOMPLETE_EVIDENCE"
} else {
    "PASS"
}

$result = [pscustomobject]@{
    Result = $analysisResult
    RequiredSchemaVersion = $(if ($RequireSchemaVersion -gt 0) { $RequireSchemaVersion } else { $null })
    ExpectedBhzVersion = $(if ([string]::IsNullOrWhiteSpace($ExpectedBhzVersion)) { $null } else { $ExpectedBhzVersion })
    ExpectedPzVersionPrefix = $(if ([string]::IsNullOrWhiteSpace($ExpectedPzVersionPrefix)) { $null } else { $ExpectedPzVersionPrefix })
    ExpectedPzRevision = $(if ([string]::IsNullOrWhiteSpace($ExpectedPzRevision)) { $null } else { $ExpectedPzRevision })
    FileCount = $fileResults.Count
    TotalLines = [int]$totalLines
    ParsedRecords = $allRecords.Count
    SchemaFiles = $schemaFiles
    LegacyFiles = $legacyFiles
    WarningCount = $warningRecords.Count
    ErrorCount = $errorRecords.Count
    LegacyDuplicateWindowPairCount = $legacyDuplicatePairs.Count
    LegacyUncertainMirrorPairCount = $legacyUncertainPairs.Count
    ClientDirectMirrorPairCount = $directMirrorPairs.Count
    ClientDirectServerApplyCount = $directServerApplyRecords.Count
    RpcLifecycleSendCount = $schemaV3RpcSends.Count
    RpcLifecycleTerminalCount = $schemaV3RpcTerminals.Count
    RpcApplyCount = $schemaV3RpcApplies.Count
    RpcRejectCount = $schemaV3RpcRejects.Count
    RpcValidationFallbackCount = $mirrorFallbacks.Count
    ClientDirectMirrorExpectedCount = $mirrorExpectations.Count
    ClientDirectMirrorSuppressedCount = $mirrorSuppressions.Count
    ClientDirectMirrorExpiredCount = $mirrorExpirations.Count
    HealthCheckpointCount = $schemaV3Health.Count
    VehicleMarkerQueuedCount = $vehicleMarkerQueues.Count
    VehicleMarkerHitCount = $vehicleMarkerHits.Count
    VehicleMarkerFailureCount = $vehicleMarkerFailures.Count
    VehicleApplyCount = $vehicleApplies.Count
    ThumpablePairWaitCount = $thumpablePairWaits.Count
    ThumpablePairMatchCount = $thumpablePairMatches.Count
    ThumpablePairExpiredCount = $thumpablePairExpirations.Count
    ThumpablePairAmbiguousCount = @($schemaV3Records | Where-Object {
        $_.RecordType -eq "THUMPABLE_PAIR_AMBIGUOUS"
    }).Count
    ServerRouteOriginCount = $serverRouteOrigins.Count
    ServerRouteApplyCount = $serverRouteTerminals.Count
    SessionStartCount = $schemaV3LifecycleStarts.Count
    SessionEndCount = @($allSessionEnds | Where-Object {
        $schema = Get-BhzField -Record $_ -Names @("schemaVersion", "schema")
        $schema -match '^\s*(\d+)' -and [int]$Matches[1] -ge 3
    }).Count
    SessionCheckpointCount = @($allSessionCheckpoints | Where-Object {
        $schema = Get-BhzField -Record $_ -Names @("schemaVersion", "schema")
        $schema -match '^\s*(\d+)' -and [int]$Matches[1] -ge 3
    }).Count
    DuplicateSessionEndCount = $duplicateSessionEndCount
    RecordTypes = @(Convert-BhzCountTable -Table $recordTypeCounts)
    Categories = @(Convert-BhzCountTable -Table $categoryCounts)
    Signals = @(Convert-BhzCountTable -Table $signalCounts)
    Decisions = @(Convert-BhzCountTable -Table $decisionCounts)
    RPCs = @(Convert-BhzCountTable -Table $rpcCounts)
    Routes = @(Convert-BhzCountTable -Table $routeCounts)
    MetadataGaps = @($metadataGaps)
    EvidenceGaps = @($evidenceGaps)
    Violations = @($violations)
    DuplicateWindowSamples = @($legacyDuplicatePairs | Select-Object -First 5)
    Files = @($fileResults | ForEach-Object {
        [pscustomobject]@{
            Path = $_.Path
            Lines = $_.LineCount
            Records = $_.Records.Count
            Headers = $_.Headers.Count
            SessionHeaders = $_.SessionHeaders.Count
            ContinuationHeaders = $_.ContinuationHeaders.Count
            SessionEnds = $_.SessionEnds.Count
            SessionCheckpoints = $_.SessionCheckpoints.Count
            SchemaVersion = $_.SchemaVersion
        }
    })
}

if ($Json) {
    $result | ConvertTo-Json -Depth 8
} else {
    Write-Output "BHZ log analysis: $($result.Result)"
    Write-Output "Files=$($result.FileCount) lines=$($result.TotalLines) records=$($result.ParsedRecords) schema=$($result.SchemaFiles) legacy=$($result.LegacyFiles)"
    if ($RequireSchemaVersion -gt 0 -or $result.ExpectedBhzVersion -or $result.ExpectedPzVersionPrefix -or $result.ExpectedPzRevision) {
        Write-Output "Identity gate schema=$($result.RequiredSchemaVersion) bhz=$($result.ExpectedBhzVersion) pzPrefix=$($result.ExpectedPzVersionPrefix) pzRevision=$($result.ExpectedPzRevision)"
    }
    Write-Output "Warnings=$($result.WarningCount) errors=$($result.ErrorCount) legacyDuplicateWindowPairs=$($result.LegacyDuplicateWindowPairCount) clientDirectMirrorPairs=$($result.ClientDirectMirrorPairCount) clientDirectServerApply=$($result.ClientDirectServerApplyCount)"
    Write-Output "RPC sends=$($result.RpcLifecycleSendCount) applies=$($result.RpcApplyCount) rejects=$($result.RpcRejectCount) fallbacks=$($result.RpcValidationFallbackCount) mirrors=$($result.ClientDirectMirrorSuppressedCount)/$($result.ClientDirectMirrorExpectedCount) mirrorExpired=$($result.ClientDirectMirrorExpiredCount) healthCheckpoints=$($result.HealthCheckpointCount) vehicleMarkers=$($result.VehicleMarkerHitCount)/$($result.VehicleMarkerQueuedCount) vehicleFailures=$($result.VehicleMarkerFailureCount) thumpablePairs=$($result.ThumpablePairMatchCount)/$($result.ThumpablePairWaitCount) expired=$($result.ThumpablePairExpiredCount) ambiguous=$($result.ThumpablePairAmbiguousCount) evidenceGaps=$(@($result.EvidenceGaps).Count)"
    Write-Output "Lifecycle sessionStarts=$($result.SessionStartCount) sessionEnds=$($result.SessionEndCount) checkpoints=$($result.SessionCheckpointCount) duplicateIdempotentEnds=$($result.DuplicateSessionEndCount)"

    foreach ($section in @(
        [pscustomobject]@{ Name = "Record types"; Rows = $result.RecordTypes },
        [pscustomobject]@{ Name = "Signals"; Rows = $result.Signals },
        [pscustomobject]@{ Name = "Decisions"; Rows = $result.Decisions },
        [pscustomobject]@{ Name = "RPCs"; Rows = $result.RPCs },
        [pscustomobject]@{ Name = "Routes"; Rows = $result.Routes }
    )) {
        if (@($section.Rows).Count -eq 0) {
            continue
        }
        $summary = @($section.Rows | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ", "
        Write-Output "$($section.Name): $summary"
    }

    foreach ($gap in $metadataGaps) {
        Write-Output "METADATA_GAP $($gap.Path): $($gap.Message)"
    }
    foreach ($gap in $evidenceGaps) {
        $location = $gap.Path
        if ($gap.Line -gt 0) {
            $location += ":" + $gap.Line
        }
        Write-Output "EVIDENCE_GAP [$($gap.Code)] $location - $($gap.Message)"
    }
    foreach ($violation in $violations) {
        $location = $violation.Path
        if ($violation.Line -gt 0) {
            $location += ":" + $violation.Line
        }
        Write-Output "VIOLATION [$($violation.Code)] $location - $($violation.Message)"
    }
    foreach ($sample in @($legacyDuplicatePairs | Select-Object -First 5)) {
        Write-Output "  duplicate zombie=$($sample.Zombie) pos=$($sample.Position) deltaMs=$($sample.DeltaMs) client=$($sample.ClientPath):$($sample.ClientLine) server=$($sample.ServerPath):$($sample.ServerLine)"
    }
}

if ($violations.Count -gt 0) {
    exit 2
}
if ($evidenceGaps.Count -gt 0) {
    exit 3
}
exit 0

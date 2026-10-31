[CmdletBinding()]
param(
    [int]$MaxWorkshopDescriptionBytes = 7600,
    [string[]]$CompareRoot = @(),
    # Optional release gate. Left empty, the script still enforces that mod.info and
    # BHZCore.lua agree; it just does not care which version they agree on. Hardcoding
    # the number here is what let the check go stale across releases.
    [string]$ExpectedVersion = ""
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$packageRoot = Join-Path $repoRoot "BarricadesHurtZombiesB42"
$modRoot = Join-Path $packageRoot "Contents/mods/BarricadesHurtZombies"
$corePath = Join-Path $modRoot "42/media/lua/shared/BHZCore.lua"
$workshopPath = Join-Path $packageRoot "workshop.txt"
$descriptionPath = Join-Path $packageRoot "workshop-description.bbcode"
$translationRoot = Join-Path $modRoot "42/media/lua/shared/Translate"

$packageVersion = ""
$errors = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()

function Add-PackageError([string]$Message) {
    $script:errors.Add($Message)
}

function Normalize-Newlines([string]$Text) {
    return (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd("`n")
}

$requiredFiles = @(
    $corePath,
    (Join-Path $modRoot "42/media/lua/shared/BHZDefaultsUI.lua"),
    (Join-Path $modRoot "42/media/lua/shared/BHZDebug.lua"),
    (Join-Path $modRoot "42/media/AnimSets/zombie/attackvehicle/thump.xml"),
    (Join-Path $modRoot "42/media/AnimSets/zombie/attackvehicle/thumpSmallCar.xml"),
    (Join-Path $modRoot "42/media/sandbox-options.txt"),
    (Join-Path $modRoot "mod.info"),
    (Join-Path $modRoot "42/mod.info"),
    (Join-Path $modRoot "common/mod.info"),
    (Join-Path $modRoot "poster.png"),
    $workshopPath,
    $descriptionPath,
    (Join-Path $repoRoot "tools/analyze-bhz-log.ps1"),
    (Join-Path $repoRoot "tools/test-analyze-bhz-log.ps1"),
    (Join-Path $repoRoot "tools/test-bhz-core.lua"),
    (Join-Path $repoRoot "tools/validate-bhz-diagnostics.ps1"),
    (Join-Path $repoRoot "tools/validate-bhz-translations.ps1"),
    (Join-Path $repoRoot ".github/ISSUE_TEMPLATE/bhz-bug-report.yml")
)

foreach ($requiredFile in $requiredFiles) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        Add-PackageError "required file missing: $requiredFile"
    }
}

$modInfoPaths = @(
    (Join-Path $modRoot "mod.info"),
    (Join-Path $modRoot "42/mod.info"),
    (Join-Path $modRoot "common/mod.info")
)
if (-not ($modInfoPaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })) {
    $modInfoHashes = @($modInfoPaths | ForEach-Object {
        (Get-FileHash -Algorithm SHA256 -LiteralPath $_).Hash
    } | Select-Object -Unique)
    if ($modInfoHashes.Count -ne 1) {
        Add-PackageError "the three mod.info files are not byte-identical"
    }

    $modInfo = Get-Content -LiteralPath $modInfoPaths[0] -Raw
    if ($modInfo -notmatch '(?m)^version=(?<v>[0-9]+\.[0-9]+\.[0-9]+)\s*$') {
        Add-PackageError "mod.info does not declare a semantic version"
    } else {
        $script:packageVersion = $Matches['v']
        if ($ExpectedVersion -and $script:packageVersion -ne $ExpectedVersion) {
            Add-PackageError "mod.info declares $($script:packageVersion), expected $ExpectedVersion"
        }
    }
    if ($modInfo -notmatch '(?m)^versionMin=42\.20\.2\s*$') {
        Add-PackageError "mod.info does not declare versionMin 42.20.2"
    }
}

if (Test-Path -LiteralPath $corePath -PathType Leaf) {
    $core = Get-Content -LiteralPath $corePath -Raw
    if ($script:packageVersion) {
        $corePattern = 'VERSION\s*=\s*"' + [regex]::Escape($script:packageVersion) + '"'
        if ($core -notmatch $corePattern) {
            Add-PackageError "BHZCore.lua does not declare version $($script:packageVersion) from mod.info"
        }
    }
}

foreach ($animName in @("thump.xml", "thumpSmallCar.xml")) {
    $animPath = Join-Path $modRoot "42/media/AnimSets/zombie/attackvehicle/$animName"
    if (-not (Test-Path -LiteralPath $animPath -PathType Leaf)) { continue }
    try {
        [xml]$anim = Get-Content -LiteralPath $animPath -Raw
        $events = @($anim.animNode.m_Events)
        $thumpEvents = @($events | Where-Object { $_.m_EventName -eq "ThumpFrame" })
        $markerEvents = @($events | Where-Object {
            $_.m_EventName -eq "SetVariable" -and
            $_.m_ParameterValue -eq "BumpFallType=BHZVehicleHit"
        })
        if ($thumpEvents.Count -ne 1 -or $markerEvents.Count -ne 1) {
            Add-PackageError "$animName must contain exactly one ThumpFrame and one BHZ marker"
        } elseif ($thumpEvents[0].m_Time -ne $markerEvents[0].m_Time) {
            Add-PackageError "$animName BHZ marker is not on the vanilla ThumpFrame timing"
        }
    } catch {
        Add-PackageError "$animName is not valid XML: $($_.Exception.Message)"
    }
}

if ((Test-Path -LiteralPath $workshopPath -PathType Leaf) -and
    (Test-Path -LiteralPath $descriptionPath -PathType Leaf)) {
    $descriptionLines = @(
        Get-Content -LiteralPath $workshopPath | ForEach-Object {
            if ($_.StartsWith("description=")) { $_.Substring("description=".Length) }
        }
    )
    $submittedDescription = Normalize-Newlines ($descriptionLines -join "`n")
    $descriptionBytes = [Text.Encoding]::UTF8.GetByteCount($submittedDescription)
    if ($descriptionBytes -gt $MaxWorkshopDescriptionBytes) {
        Add-PackageError "Workshop description is $descriptionBytes bytes; live-test ceiling is $MaxWorkshopDescriptionBytes"
    }

    $descriptionSource = Normalize-Newlines (Get-Content -LiteralPath $descriptionPath -Raw)
    if ($submittedDescription -cne $descriptionSource) {
        Add-PackageError "workshop.txt description fields differ from workshop-description.bbcode"
    }
    Write-Output "WORKSHOP_DESCRIPTION_BYTES=$descriptionBytes"
}

if (Test-Path -LiteralPath $translationRoot -PathType Container) {
    $corruptTranslations = @(Get-ChildItem -LiteralPath $translationRoot -Recurse -File |
        Select-String -Pattern '218%%|718%%')
    if ($corruptTranslations.Count -gt 0) {
        Add-PackageError "$($corruptTranslations.Count) corrupted multiplier tooltip line(s) remain"
    }
}

foreach ($candidateRoot in $CompareRoot) {
    if (-not (Test-Path -LiteralPath $candidateRoot -PathType Container)) {
        Add-PackageError "comparison root missing: $candidateRoot"
        continue
    }

    $sourceFiles = @(Get-ChildItem -LiteralPath $modRoot -Recurse -File)
    $candidateFiles = @(Get-ChildItem -LiteralPath $candidateRoot -Recurse -File)
    $sourceRelative = @($sourceFiles | ForEach-Object {
        $_.FullName.Substring($modRoot.Length).TrimStart('\', '/')
    })
    $candidateRelative = @($candidateFiles | ForEach-Object {
        $_.FullName.Substring($candidateRoot.Length).TrimStart('\', '/')
    })

    $missing = @($sourceRelative | Where-Object { $_ -notin $candidateRelative })
    $extra = @($candidateRelative | Where-Object { $_ -notin $sourceRelative })
    $different = @()
    foreach ($relativePath in $sourceRelative) {
        if ($relativePath -in $missing) { continue }
        $sourceHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $modRoot $relativePath)).Hash
        $candidateHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $candidateRoot $relativePath)).Hash
        if ($sourceHash -ne $candidateHash) { $different += $relativePath }
    }

    if ($missing.Count -or $extra.Count -or $different.Count) {
        Add-PackageError ("package mismatch at {0}: missing={1} extra={2} different={3}" -f
            $candidateRoot, $missing.Count, $extra.Count, $different.Count)
    } else {
        Write-Output "PACKAGE_MATCH=$candidateRoot files=$($sourceFiles.Count)"
    }
}

if ($warnings.Count -gt 0) {
    $warnings | ForEach-Object { Write-Warning $_ }
}
if ($errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Error $_ -ErrorAction Continue }
    exit 1
}

Write-Output "BHZ package validation passed."
exit 0

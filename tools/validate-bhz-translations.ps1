param(
    [string]$TranslationRoot = "BarricadesHurtZombiesB42/Contents/mods/BarricadesHurtZombies/42/media/lua/shared/Translate",
    [string[]]$ExpectedLanguages = @("CH", "DE", "EN", "ES", "FR", "JP", "KR", "RU")
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $TranslationRoot -PathType Container)) {
    Write-Error "Missing BHZ translation root at $TranslationRoot"
}

$errors = [System.Collections.Generic.List[string]]::new()
$referenceKeys = $null

function Get-BhzJsonKeys {
    param([Parameter(Mandatory = $true)][string]$Path)

    try {
        $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        return @($json.psobject.Properties.Name | Sort-Object)
    } catch {
        $script:errors.Add("$Path is not valid JSON: $($_.Exception.Message)")
        return @()
    }
}

function Get-BhzTextKeys {
    param([Parameter(Mandatory = $true)][string]$Path)

    $text = Get-Content -LiteralPath $Path -Raw
    return @([regex]::Matches($text, '(?m)^\s*(?<key>Sandbox_BarricadesHurtZombies[A-Za-z0-9_]*)\s*=') |
        ForEach-Object { $_.Groups["key"].Value } |
        Sort-Object -Unique)
}

function Test-BhzLiteralPercents {
    param([Parameter(Mandatory = $true)][string]$Path)

    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $Path) {
        $lineNumber++
        # PZ translation placeholders such as %1 are valid. Every remaining
        # percent run represents literal output and must contain %% pairs.
        $withoutPlaceholders = [regex]::Replace($line, '%[1-9][0-9]*', '')
        foreach ($match in [regex]::Matches($withoutPlaceholders, '%+')) {
            if (($match.Length % 2) -ne 0) {
                $script:errors.Add("$Path`:$lineNumber contains an unescaped literal percent; use %%")
            }
        }
    }
}

foreach ($language in $ExpectedLanguages) {
    $languageRoot = Join-Path $TranslationRoot $language
    $jsonPath = Join-Path $languageRoot "Sandbox.json"
    $textPath = Join-Path $languageRoot ("Sandbox_{0}.txt" -f $language)

    foreach ($path in @($jsonPath, $textPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            $errors.Add("Missing translation file: $path")
        }
    }
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $textPath -PathType Leaf)) {
        continue
    }

    $jsonKeys = @(Get-BhzJsonKeys -Path $jsonPath)
    $textKeys = @(Get-BhzTextKeys -Path $textPath)
    if ($language -eq "EN") {
        $referenceKeys = @($jsonKeys)
    }

    if (($jsonKeys -join "|") -ne ($textKeys -join "|")) {
        $errors.Add("$language JSON and legacy text translation keys differ")
    }

    Test-BhzLiteralPercents -Path $jsonPath
    Test-BhzLiteralPercents -Path $textPath
}

if ($null -eq $referenceKeys -or $referenceKeys.Count -eq 0) {
    $errors.Add("Unable to establish the EN translation key contract")
} else {
    foreach ($language in $ExpectedLanguages) {
        $jsonPath = Join-Path (Join-Path $TranslationRoot $language) "Sandbox.json"
        if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) { continue }
        $keys = @(Get-BhzJsonKeys -Path $jsonPath)
        if (($keys -join "|") -ne ($referenceKeys -join "|")) {
            $errors.Add("$language JSON keys differ from the EN contract")
        }
    }
}

if ($errors.Count -gt 0) {
    Write-Error ("BHZ translation validation failed:`n - " + ($errors -join "`n - "))
}

Write-Host ("BHZ translation validation passed: {0} languages, {1} keys each." -f
    $ExpectedLanguages.Count, $referenceKeys.Count)

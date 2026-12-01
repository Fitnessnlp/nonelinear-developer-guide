<#
.SYNOPSIS
Configures Claude Code to use the NoneLinear Anthropic-compatible API on Windows.

.DESCRIPTION
Interactive by default. The script preserves unrelated settings, backs up the
original settings.json, validates all selected slot models, and never prints the
API key.
#>

[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Install', 'Restore')]
    [string]$Action = 'Menu',

    [string]$OpusModel,

    [string]$SonnetModel,

    [string]$HaikuModel,

    [string]$ClaudeHome,

    [string]$ApiBaseUrl = 'https://api.nonelinear.com.cn/anthropic',

    [switch]$SkipClientCheck,

    [switch]$SkipNetworkValidation
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptVersion = '0.1.1'
$OpusModels = @(
    'deepseek-v4-pro',
    'glm-5.2',
    'kimi-k3',
    'gpt-5.6-sol',
    'claude-opus-4.8'
)
$SonnetModels = @(
    'deepseek-v4-pro',
    'deepseek-v4-flash',
    'glm-5.2',
    'claude-sonnet-5',
    'kimi-k3',
    'gpt-5.6-terra'
)
$HaikuModels = @(
    'deepseek-v4-flash',
    'claude-haiku-4.5',
    'gpt-5.6-luna'
)
$ManagedEnvKeys = @(
    'ANTHROPIC_AUTH_TOKEN',
    'ANTHROPIC_BASE_URL',
    'ANTHROPIC_MODEL',
    'ANTHROPIC_DEFAULT_OPUS_MODEL',
    'ANTHROPIC_DEFAULT_OPUS_MODEL_NAME',
    'ANTHROPIC_DEFAULT_SONNET_MODEL',
    'ANTHROPIC_DEFAULT_SONNET_MODEL_NAME',
    'ANTHROPIC_DEFAULT_HAIKU_MODEL',
    'ANTHROPIC_DEFAULT_HAIKU_MODEL_NAME',
    'CLAUDE_CODE_ATTRIBUTION_HEADER'
)

function Write-Ok([string]$Message) {
    Write-Host '[OK] ' -ForegroundColor Green -NoNewline
    Write-Host $Message
}

function Write-Warn([string]$Message) {
    Write-Host '[!]  ' -ForegroundColor Yellow -NoNewline
    Write-Host $Message
}

function Stop-Setup([string]$Message) {
    throw $Message
}

function Assert-ApiBaseUrl {
    $uri = [uri]$ApiBaseUrl
    if ($uri.Scheme -ne 'https' -or
        $uri.Host -ne 'api.nonelinear.com.cn' -or
        $uri.AbsolutePath.TrimEnd('/') -ne '/anthropic') {
        Stop-Setup 'ApiBaseUrl must be https://api.nonelinear.com.cn/anthropic'
    }
}

function Get-ClaudeHomePath {
    if ($ClaudeHome) {
        return [System.IO.Path]::GetFullPath($ClaudeHome)
    }
    return Join-Path $HOME '.claude'
}

function Test-ClaudeCodeInstalled {
    return [bool](Get-Command claude -ErrorAction SilentlyContinue)
}

function Read-ApiKeySecurely {
    if ($env:NONELINEAR_API_KEY) {
        return $env:NONELINEAR_API_KEY
    }

    $secure = Read-Host 'Enter your NoneLinear API Key' -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

function Select-SlotModel([string]$SlotName, [string[]]$Models) {
    Write-Host ''
    Write-Host "Select the $SlotName slot model:"
    for ($i = 0; $i -lt $Models.Count; $i++) {
        Write-Host ("  {0}. {1}" -f ($i + 1), $Models[$i])
    }

    $choice = Read-Host 'Enter the model number'
    $selectedNumber = 0
    if (-not [int]::TryParse($choice, [ref]$selectedNumber) -or
        $selectedNumber -lt 1 -or $selectedNumber -gt $Models.Count) {
        Stop-Setup "Invalid $SlotName model selection."
    }
    return $Models[$selectedNumber - 1]
}

function Assert-SlotModel([string]$SlotName, [string]$Model, [string[]]$AllowedModels) {
    if (-not $Model) {
        Stop-Setup "$SlotName model is required."
    }
    if ($Model -notin $AllowedModels) {
        Stop-Setup "Model '$Model' is not available for the $SlotName slot."
    }
}

function Invoke-JsonRequest([string]$Uri, [hashtable]$Headers, [string]$Body) {
    $parameters = @{
        Method = 'Post'
        Uri = $Uri
        Headers = $Headers
        ContentType = 'application/json'
        Body = $Body
        TimeoutSec = 60
    }
    if ($PSVersionTable.PSVersion.Major -le 5) {
        $parameters.UseBasicParsing = $true
    }
    return Invoke-RestMethod @parameters
}

function Test-ModelAccess([string]$SlotName, [string]$Model, [string]$Key) {
    if ($SkipNetworkValidation) {
        return
    }

    $body = [ordered]@{
        model = $Model
        max_tokens = 16
        messages = @(
            [ordered]@{ role = 'user'; content = 'Reply with OK.' }
        )
    } | ConvertTo-Json -Depth 5 -Compress

    try {
        Invoke-JsonRequest `
            -Uri "$($ApiBaseUrl.TrimEnd('/'))/v1/messages" `
            -Headers @{
                'x-api-key' = $Key
                'anthropic-version' = '2023-06-01'
            } `
            -Body $body | Out-Null
        Write-Ok "$SlotName slot model '$Model' passed API validation."
    }
    catch {
        $statusCode = $null
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }
        if ($statusCode -in @(400, 401, 403, 404)) {
            Stop-Setup "The API Key or $SlotName slot model '$Model' could not be validated (HTTP $statusCode)."
        }
        Write-Warn "$SlotName slot model validation returned HTTP $statusCode. Continuing because authentication and model routing were not rejected."
    }
}

function Write-Utf8NoBom([string]$Path, [string]$Content) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Read-Settings([string]$SettingsPath) {
    if (-not (Test-Path -LiteralPath $SettingsPath)) {
        return [pscustomobject]@{}
    }

    $content = Get-Content -LiteralPath $SettingsPath -Raw -Encoding UTF8
    if (-not $content.Trim()) {
        return [pscustomobject]@{}
    }
    try {
        return $content | ConvertFrom-Json
    }
    catch {
        Stop-Setup "Existing settings.json is not valid JSON: $SettingsPath"
    }
}

function Ensure-ObjectProperty([object]$Object, [string]$Name, [object]$Value) {
    $property = $Object.PSObject.Properties[$Name]
    if ($property) {
        $property.Value = $Value
    }
    else {
        $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value
    }
}

function Set-ManagedEnvironment(
    [object]$Settings,
    [string]$Key,
    [string]$SelectedOpus,
    [string]$SelectedSonnet,
    [string]$SelectedHaiku
) {
    $envProperty = $Settings.PSObject.Properties['env']
    if (-not $envProperty -or $null -eq $envProperty.Value) {
        Ensure-ObjectProperty -Object $Settings -Name 'env' -Value ([pscustomobject]@{})
    }
    elseif ($envProperty.Value -isnot [pscustomobject]) {
        Stop-Setup 'The env field in settings.json must be a JSON object.'
    }

    $managedValues = [ordered]@{
        ANTHROPIC_AUTH_TOKEN = $Key
        ANTHROPIC_BASE_URL = $ApiBaseUrl
        ANTHROPIC_MODEL = $SelectedSonnet
        ANTHROPIC_DEFAULT_OPUS_MODEL = $SelectedOpus
        ANTHROPIC_DEFAULT_OPUS_MODEL_NAME = $SelectedOpus
        ANTHROPIC_DEFAULT_SONNET_MODEL = $SelectedSonnet
        ANTHROPIC_DEFAULT_SONNET_MODEL_NAME = $SelectedSonnet
        ANTHROPIC_DEFAULT_HAIKU_MODEL = $SelectedHaiku
        ANTHROPIC_DEFAULT_HAIKU_MODEL_NAME = $SelectedHaiku
        CLAUDE_CODE_ATTRIBUTION_HEADER = '0'
    }
    foreach ($name in $ManagedEnvKeys) {
        Ensure-ObjectProperty -Object $Settings.env -Name $name -Value $managedValues[$name]
    }
}

function Invoke-Install(
    [string]$Key,
    [string]$SelectedOpus,
    [string]$SelectedSonnet,
    [string]$SelectedHaiku
) {
    Assert-ApiBaseUrl
    if (-not $Key) {
        Stop-Setup 'A NoneLinear API Key is required.'
    }
    if ($Key.Contains("`r") -or $Key.Contains("`n")) {
        Stop-Setup 'The API Key contains unsupported newline characters.'
    }

    Assert-SlotModel -SlotName 'Opus' -Model $SelectedOpus -AllowedModels $OpusModels
    Assert-SlotModel -SlotName 'Sonnet' -Model $SelectedSonnet -AllowedModels $SonnetModels
    Assert-SlotModel -SlotName 'Haiku' -Model $SelectedHaiku -AllowedModels $HaikuModels
    Test-ModelAccess -SlotName 'Opus' -Model $SelectedOpus -Key $Key
    Test-ModelAccess -SlotName 'Sonnet' -Model $SelectedSonnet -Key $Key
    Test-ModelAccess -SlotName 'Haiku' -Model $SelectedHaiku -Key $Key

    $claudeHomePath = Get-ClaudeHomePath
    $settingsPath = Join-Path $claudeHomePath 'settings.json'
    $statePath = Join-Path $claudeHomePath 'nonelinear-setup-state.json'
    $backupRoot = Join-Path $claudeHomePath 'nonelinear-backups'
    if (-not (Test-Path -LiteralPath $claudeHomePath)) {
        New-Item -ItemType Directory -Path $claudeHomePath -Force | Out-Null
    }

    if (-not (Test-Path -LiteralPath $statePath)) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
        $backupDir = Join-Path $backupRoot $stamp
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        $originalSettingsExisted = Test-Path -LiteralPath $settingsPath
        if ($originalSettingsExisted) {
            Copy-Item -LiteralPath $settingsPath -Destination (Join-Path $backupDir 'settings.json')
        }
        $state = [ordered]@{
            script_version = $ScriptVersion
            installed_at = (Get-Date).ToString('o')
            backup_dir = $backupDir
            original_settings_existed = $originalSettingsExisted
        }
        Write-Utf8NoBom -Path $statePath -Content (($state | ConvertTo-Json -Depth 4) + "`r`n")
    }

    $settings = Read-Settings -SettingsPath $settingsPath
    Set-ManagedEnvironment `
        -Settings $settings `
        -Key $Key `
        -SelectedOpus $SelectedOpus `
        -SelectedSonnet $SelectedSonnet `
        -SelectedHaiku $SelectedHaiku

    $tempPath = "$settingsPath.nonelinear-tmp"
    try {
        Write-Utf8NoBom -Path $tempPath -Content (($settings | ConvertTo-Json -Depth 100) + "`r`n")
        Get-Content -LiteralPath $tempPath -Raw -Encoding UTF8 | ConvertFrom-Json | Out-Null
        Move-Item -LiteralPath $tempPath -Destination $settingsPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }

    Write-Ok "Configured Opus slot: $SelectedOpus"
    Write-Ok "Configured Sonnet/default slot: $SelectedSonnet"
    Write-Ok "Configured Haiku/recap slot: $SelectedHaiku"
    Write-Ok "Settings: $settingsPath"
    Write-Host 'Restart Claude Code for the change to take effect.'
}

function Invoke-Restore {
    $claudeHomePath = Get-ClaudeHomePath
    $settingsPath = Join-Path $claudeHomePath 'settings.json'
    $statePath = Join-Path $claudeHomePath 'nonelinear-setup-state.json'
    if (-not (Test-Path -LiteralPath $statePath)) {
        Stop-Setup 'No NoneLinear setup state was found.'
    }

    $state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $backupDir = [string]$state.backup_dir
    if (-not (Test-Path -LiteralPath $backupDir)) {
        Stop-Setup 'The NoneLinear backup directory is missing.'
    }

    if ([bool]$state.original_settings_existed) {
        Copy-Item -LiteralPath (Join-Path $backupDir 'settings.json') -Destination $settingsPath -Force
    }
    elseif (Test-Path -LiteralPath $settingsPath) {
        Remove-Item -LiteralPath $settingsPath -Force
    }
    Remove-Item -LiteralPath $statePath -Force
    Write-Ok 'Restored the Claude Code settings from before NoneLinear setup.'
    Write-Host "The backup remains at: $backupDir"
}

try {
    Write-Host "NoneLinear Claude Code Setup for Windows v$ScriptVersion"
    if (-not $SkipClientCheck -and -not (Test-ClaudeCodeInstalled)) {
        Stop-Setup 'Claude Code was not detected. Install and run Claude Code once before using this script.'
    }

    if ($Action -eq 'Menu') {
        Write-Host ''
        Write-Host '  1. Configure or update NoneLinear'
        Write-Host '  2. Restore the configuration from before NoneLinear setup'
        $menuChoice = Read-Host 'Enter 1 / 2'
        $Action = switch ($menuChoice) {
            '1' { 'Install' }
            '2' { 'Restore' }
            default { Stop-Setup 'Invalid selection.' }
        }
    }

    if ($Action -eq 'Restore') {
        Invoke-Restore
        return
    }

    $resolvedKey = Read-ApiKeySecurely
    $selectedOpus = if ($OpusModel) { $OpusModel } else { Select-SlotModel -SlotName 'Opus' -Models $OpusModels }
    $selectedSonnet = if ($SonnetModel) { $SonnetModel } else { Select-SlotModel -SlotName 'Sonnet' -Models $SonnetModels }
    $selectedHaiku = if ($HaikuModel) { $HaikuModel } else { Select-SlotModel -SlotName 'Haiku' -Models $HaikuModels }
    Invoke-Install `
        -Key $resolvedKey `
        -SelectedOpus $selectedOpus `
        -SelectedSonnet $selectedSonnet `
        -SelectedHaiku $selectedHaiku
}
catch {
    Write-Host ''
    Write-Host "[X] $($_.Exception.Message)" -ForegroundColor Red
    throw
}

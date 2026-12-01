<#
.SYNOPSIS
Adds NoneLinear custom models to WorkBuddy on Windows (PowerShell 5.1+).
.DESCRIPTION
Tested file format: WorkBuddy 5.9.3. Does not install WorkBuddy, change
permissions, or select a model in an existing conversation. Quit WorkBuddy
before configuring it. ConfigDir is for a separate profile or isolated tests.
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Install', 'Restore')][string]$Action = 'Menu',
    [string]$Model,
    [string]$ConfigDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ApiBase = 'https://api.nonelinear.com.cn/v1'
$Models = @('deepseek-v4.1-flash', 'gpt-6-luna', 'gpt-6.1-sol', 'gpt-5.6-terra', 'deepseek-v4-pro', 'glm-5.3')
$Utf8 = New-Object Text.UTF8Encoding($false)

function Get-Fingerprint([string]$Path) {
    if (Test-Path -LiteralPath $Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
    return 'absent'
}

function Write-Atomic([string]$Path, [byte[]]$Bytes) {
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllBytes($temp, $Bytes)
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    }
    finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Read-Key {
    if ($env:NONELINEAR_API_KEY) { return $env:NONELINEAR_API_KEY.Trim() }
    # Paste the API Key with a mouse right-click, not Ctrl+V; then press Enter.
    # Decode display text to keep this UTF-8/no-BOM script ASCII-safe for Windows PowerShell 5.1.
    Write-Host ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('6L6T5YWlIEFQSSBLZXkg5pe277yM6K+35L2/55So6byg5qCH5Y+z6ZSu57KY6LS077yM5LiN6KaB5oyJIEN0cmwrVuOAgueymOi0tOWQjuaMieWbnui9pu+8m+i+k+WFpeWGheWuueS4jeS8muaYjuaWh+aYvuekuuOAgg=='))) -ForegroundColor Yellow
    $secure = Read-Host 'Paste your NoneLinear API Key (hidden)' -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr).Trim() }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

function Select-Models([string]$Selection) {
    if ([string]::IsNullOrWhiteSpace($Selection)) { $Selection = '1' }
    $selected = New-Object 'System.Collections.Generic.List[string]'
    foreach ($part in @($Selection -split '[,\s\uFF0C]+' | Where-Object { $_ })) {
        $id = $part
        if ($part -match '^[0-9]+$') {
            $n = 0
            if (-not [int]::TryParse($part, [ref]$n) -or $n -lt 1 -or $n -gt $Models.Count) {
                throw 'Model number is outside the menu range. Nothing was changed.'
            }
            $id = $Models[$n - 1]
        }
        if ($id -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,199}$') { throw 'Invalid model ID. Nothing was changed.' }
        if (-not $selected.Contains($id)) { $selected.Add($id) }
    }
    if ($selected.Count -eq 0 -or $selected.Count -gt 50) { throw 'Choose between 1 and 50 distinct models.' }
    return $selected.ToArray()
}

function Test-Model([string]$Id, [string]$Key) {
    # WorkBuddy agents require tool calling. Verify the selected model rather
    # than inferring support from its name or from a successful HTTP status.
    $payload = @{
        model = $Id; stream = $false; max_tokens = 1024
        messages = @(@{ role = 'user'; content = 'Call nonelinear_setup_check with status set to ok.' })
        tools = @(@{ type = 'function'; function = @{
            name = 'nonelinear_setup_check'; description = 'Verify tool calling without executing anything.'
            parameters = @{ type = 'object'; properties = @{ status = @{ type = 'string'; enum = @('ok') } }; required = @('status') }
        } })
        tool_choice = @{ type = 'function'; function = @{ name = 'nonelinear_setup_check' } }
    }
    $params = @{
        Method = 'Post'; Uri = "$ApiBase/chat/completions"
        Headers = @{ Authorization = "Bearer $Key" }; ContentType = 'application/json'
        Body = ($payload | ConvertTo-Json -Depth 12 -Compress)
        TimeoutSec = 90; MaximumRedirection = 0
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try { $reply = Invoke-RestMethod @params }
    catch {
        $status = $null
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
            if ($_.Exception.Response.PSObject.Properties['StatusCode']) { $status = [int]$_.Exception.Response.StatusCode }
        }
        if ($status) { throw "Model check failed: HTTP $status. Check the API Key, model access and account balance. No configuration was written." }
        # Do not echo exception text: HTTP implementations can include headers.
        throw 'Cannot complete the model check (connection, TLS or timeout). No configuration was written.'
    }
    try {
        $calls = @($reply.choices[0].message.tool_calls)
        $valid = @($calls | Where-Object { $_.type -eq 'function' -and $_.function.name -eq 'nonelinear_setup_check' })
        if ($valid.Count -ne 1 -or ($valid[0].function.arguments | ConvertFrom-Json).status -ne 'ok') { throw 'Invalid tool call' }
    }
    catch { throw 'The model did not return the expected tool call. No configuration was written. Try another model.' }
}

Write-Host 'NoneLinear WorkBuddy Setup 0.2.0 (Windows)'
if ($Action -eq 'Menu') {
    Write-Host '1. Add / update models    2. Restore the original model configuration'
    $choice = Read-Host 'Choose [1]'
    if ($choice -eq '2') { $Action = 'Restore' }
    elseif ($choice -in @('', '1')) { $Action = 'Install' }
    else { throw 'Unknown option. Nothing was changed.' }
}

$defaultDir = Join-Path $env:USERPROFILE '.workbuddy'
if ($env:WORKBUDDY_CONFIG_DIR) { $defaultDir = $env:WORKBUDDY_CONFIG_DIR }
elseif ($env:CODEBUDDY_CONFIG_DIR) { $defaultDir = $env:CODEBUDDY_CONFIG_DIR }
if (-not $ConfigDir) { $ConfigDir = $defaultDir }
$ConfigDir = [IO.Path]::GetFullPath($ConfigDir).TrimEnd('\', '/')
if ($ConfigDir -eq [IO.Path]::GetFullPath($defaultDir).TrimEnd('\', '/')) {
    if (Get-Process -Name WorkBuddy -ErrorAction SilentlyContinue) {
        throw 'Quit WorkBuddy from its tray menu, then run setup again. Existing tasks and settings were not changed.'
    }
    if (-not (Test-Path -LiteralPath $ConfigDir -PathType Container)) {
        throw 'Install and open WorkBuddy once, then quit it before running setup.'
    }
}
Write-Host "Configuration folder: $ConfigDir"
$path = Join-Path $ConfigDir 'models.json'
$backupDir = Join-Path $ConfigDir 'nonelinear-setup-backup'
$statePath = Join-Path $backupDir 'original-state.json'
$originalPath = Join-Path $backupDir 'models.original.json'
$lock = $null
New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
try {
    # Serialize two setup processes; WorkBuddy itself must be closed for this profile.
    $lock = [IO.File]::Open((Join-Path $ConfigDir 'nonelinear-setup.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $before = Get-Fingerprint $path
    if ($Action -eq 'Restore') {
        if (-not (Test-Path -LiteralPath $statePath)) { throw 'No setup backup found. Nothing was changed.' }
        $state = [IO.File]::ReadAllText($statePath) | ConvertFrom-Json
        if ($state.version -ne 1 -or $state.originalHash -notmatch '^(absent|[A-F0-9]{64})$') { throw 'Invalid backup metadata. Nothing was changed.' }
        if ($state.originalHash -ne 'absent' -and (Get-Fingerprint $originalPath) -ne $state.originalHash) {
            throw 'The original backup is missing or has changed. Nothing was changed.'
        }
        if ($before -ne 'absent') {
            $saved = Join-Path $backupDir ('before-restore-' + [guid]::NewGuid().ToString('N') + '.json')
            [IO.File]::Copy($path, $saved, $false)
            Write-Host "Current model configuration saved to: $saved"
        }
        if ((Get-Fingerprint $path) -ne $before) { throw 'Configuration changed during setup. Close WorkBuddy and retry.' }
        if ($state.originalHash -eq 'absent') { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } }
        else { Write-Atomic $path ([IO.File]::ReadAllBytes($originalPath)) }
        # Start a fresh backup baseline on the next installation.
        [IO.File]::Move($statePath, (Join-Path $backupDir ('restored-' + [guid]::NewGuid().ToString('N') + '.json')))
        Write-Host '[OK] Original model configuration restored. Restart WorkBuddy.'
        return
    }

    $document = $null
    $entries = @()
    $objectRoot = $false
    if ($before -ne 'absent') {
        $raw = [IO.File]::ReadAllText($path).TrimStart([char]0xFEFF).Trim()
        try { $document = ConvertFrom-Json -InputObject $raw -ErrorAction Stop }
        catch { throw 'models.json is not valid JSON. Repair it in WorkBuddy first; nothing was overwritten.' }
        if ($raw.StartsWith('[')) { if ($null -ne $document) { $entries = @($document) } }
        elseif ($raw.StartsWith('{') -and $document.PSObject.Properties['models'] -and $document.models -is [array]) {
            $objectRoot = $true; $entries = @($document.models)
        }
        else { throw 'Unrecognized models.json format. Nothing was overwritten.' }
        foreach ($entry in $entries) {
            if (-not $entry -or -not $entry.PSObject.Properties['id']) { throw 'Invalid model entry. Nothing was overwritten.' }
        }
    }
    if (-not $Model) {
        for ($i = 0; $i -lt $Models.Count; $i++) { Write-Host ('{0}. {1}' -f ($i + 1), $Models[$i]) }
        $Model = Read-Host 'Choose models [1], e.g. 1,3 or exact model IDs separated by commas/spaces'
    }
    $selected = @(Select-Models $Model)
    foreach ($id in $selected) {
        $matching = @($entries | Where-Object { $_.id -ceq $id })
        if ($matching.Count -gt 1) { throw "Duplicate model ID: $id. Nothing was changed." }
        if ($matching.Count -eq 1) {
            if (-not $matching[0].PSObject.Properties['url'] -or $matching[0].url.TrimEnd('/') -cne $ApiBase) {
                throw "Model $id already uses another endpoint. Nothing was overwritten."
            }
        }
    }
    $key = Read-Key
    if (-not $key -or $key -match '[^\x21-\x7E]' -or $key.Contains('"') -or $key.Contains("'")) {
        throw 'API Key contains whitespace, quotes or non-ASCII characters. Copy the key itself and retry.'
    }
    Write-Host ("Checking {0} models; one small request per model, normal API charges apply." -f $selected.Count)
    $failedModels = @()
    $checked = 0
    foreach ($id in $selected) {
        $checked++
        Write-Host ("[{0}/{1}] Checking {2}..." -f $checked, $selected.Count, $id)
        try { Test-Model $id $key; Write-Host "[PASS] $id" }
        catch { $failedModels += $id; Write-Host ("[FAIL] {0}: {1}" -f $id, $_.Exception.Message) }
    }
    if ($failedModels.Count) {
        throw ("Failed models: {0}. This batch was not written. Check the errors or remove failed models and retry." -f ($failedModels -join ', '))
    }
    foreach ($id in $selected) {
        $matching = @($entries | Where-Object { $_.id -ceq $id })
        if ($matching.Count) {
            # Preserve any advanced options already chosen by the user.
            $updated = $matching[0]
            foreach ($name in @('apiKey', 'supportsToolCall', 'useCustomProtocol')) {
                $value = if ($name -eq 'apiKey') { $key } elseif ($name -eq 'supportsToolCall') { $true } else { $false }
                $updated | Add-Member -MemberType NoteProperty -Name $name -Value $value -Force
            }
        }
        else {
            $entries += [pscustomobject][ordered]@{
                id = $id; name = $id; vendor = 'Custom'; url = $ApiBase; apiKey = $key
                supportsToolCall = $true; supportsImages = $false; supportsReasoning = $false
                useCustomProtocol = $false; onlyReasoning = $false
            }
        }
    }
    if ($objectRoot) { $document.models = @($entries); $json = ConvertTo-Json -InputObject $document -Depth 100 }
    else { $json = ConvertTo-Json -InputObject @($entries) -Depth 100 }
    if ((Get-Fingerprint $path) -ne $before) { throw 'Configuration changed during setup. Close WorkBuddy and retry.' }
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    if (Test-Path -LiteralPath $statePath) {
        $state = [IO.File]::ReadAllText($statePath) | ConvertFrom-Json
        if ($state.version -ne 1 -or $state.originalHash -notmatch '^(absent|[A-F0-9]{64})$' -or
            ($state.originalHash -ne 'absent' -and (Get-Fingerprint $originalPath) -ne $state.originalHash)) {
            throw 'The original backup is invalid. Nothing was overwritten.'
        }
    }
    else {
        if ($before -ne 'absent') { Write-Atomic $originalPath ([IO.File]::ReadAllBytes($path)) }
        $metadata = @{ version = 1; originalHash = $before } | ConvertTo-Json
        Write-Atomic $statePath ($Utf8.GetBytes($metadata))
    }
    if ((Get-Fingerprint $path) -ne $before) { throw 'Configuration changed during setup. Close WorkBuddy and retry.' }
    Write-Atomic $path ($Utf8.GetBytes($json + "`n"))
    Write-Host ("[OK] Added / updated: " + ($selected -join ", "))
    Write-Host 'Restart WorkBuddy, open a NEW conversation and select a configured model under Custom models.'
    Write-Host 'Image input and reasoning toggles are not enabled automatically for new entries.'
    Write-Host "Backup: $backupDir (contains credentials; keep it private)."
    Write-Host 'Restore returns ALL model settings to before the first setup; later model edits are saved separately.'
}
finally {
    $key = $null
    if ($lock) { $lock.Dispose() }
}

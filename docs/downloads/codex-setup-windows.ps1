<#
.SYNOPSIS
Configures Codex CLI/App to use the NoneLinear Responses API on Windows.

.DESCRIPTION
Interactive by default. Use -Action and -Model in automated tests or managed
deployments. The script never prints the API key and only sends it to
api.nonelinear.com.cn.
#>

[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Install', 'Restore')]
    [string]$Action = 'Menu',

    [string]$Model,

    [string]$CodexHome,

    [string]$ApiBaseUrl = 'https://api.nonelinear.com.cn/v1',

    [switch]$SkipClientCheck,

    [switch]$SkipNetworkValidation,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptVersion = '0.2.3'
$ProviderId = 'nonelinear'
$ManagedTopStart = '# >>> NoneLinear Codex top-level configuration >>>'
$ManagedTopEnd = '# <<< NoneLinear Codex top-level configuration <<<'
$ManagedProviderStart = '# >>> NoneLinear Codex provider configuration >>>'
$ManagedProviderEnd = '# <<< NoneLinear Codex provider configuration <<<'
$RecommendedModels = @(
    [pscustomobject]@{ Id = 'deepseek-v4.1-flash'; Label = 'DeepSeek V4.1 Flash'; ContextWindow = 1048576 },
    [pscustomobject]@{ Id = 'gpt-6-luna'; Label = 'GPT-6 Luna'; ContextWindow = 1048576 },
    [pscustomobject]@{ Id = 'gpt-6.1-sol'; Label = 'GPT-6.1 Sol'; ContextWindow = 1048576 },
    [pscustomobject]@{ Id = 'gpt-5.6-terra'; Label = 'GPT-5.6 Terra'; ContextWindow = 1048576 },
    [pscustomobject]@{ Id = 'deepseek-v4-pro'; Label = 'DeepSeek V4 Pro'; ContextWindow = 1048576 },
    [pscustomobject]@{ Id = 'glm-5.3'; Label = 'GLM-5.3'; ContextWindow = 1048576 }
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

function Assert-HttpsUrl([string]$Value, [string]$ExpectedHost, [string]$Name) {
    $uri = [uri]$Value
    if ($uri.Scheme -ne 'https' -or $uri.Host -ne $ExpectedHost) {
        Stop-Setup "$Name must use https://$ExpectedHost"
    }
}

function Get-CodexHomePath {
    if ($CodexHome) {
        return [System.IO.Path]::GetFullPath($CodexHome)
    }
    if ($env:CODEX_HOME) {
        return [System.IO.Path]::GetFullPath($env:CODEX_HOME)
    }
    return Join-Path $HOME '.codex'
}

function Test-CodexClientInstalled {
    if (Get-Command codex -ErrorAction SilentlyContinue) {
        return $true
    }

    $appCandidates = @()
    if ($env:LOCALAPPDATA) { $appCandidates += Join-Path $env:LOCALAPPDATA 'Programs\Codex\Codex.exe' }
    if ($env:ProgramFiles) { $appCandidates += Join-Path $env:ProgramFiles 'Codex\Codex.exe' }
    if ($appCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1) {
        return $true
    }
    # The Windows Store installation does not necessarily expose codex on PATH.
    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        $package = Get-AppxPackage -Name '*Codex*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '(?i)(^|[._-])Codex($|[._-])' } |
            Select-Object -First 1
        if ($package) { return $true }
    }
    return $false
}

function Read-ApiKeySecurely {
    if ($env:NONELINEAR_API_KEY) {
        return $env:NONELINEAR_API_KEY
    }

    # Paste the API Key with a mouse right-click, not Ctrl+V; then press Enter.
    # Decode display text to keep this UTF-8/no-BOM script ASCII-safe for Windows PowerShell 5.1.
    Write-Host ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('6L6T5YWlIEFQSSBLZXkg5pe277yM6K+35L2/55So6byg5qCH5Y+z6ZSu57KY6LS077yM5LiN6KaB5oyJIEN0cmwrVuOAgueymOi0tOWQjuaMieWbnui9pu+8m+i+k+WFpeWGheWuueS4jeS8muaYjuaWh+aYvuekuuOAgg=='))) -ForegroundColor Yellow
    $secure = Read-Host 'Enter your NoneLinear API Key' -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

function Invoke-JsonRequest([string]$Method, [string]$Uri, [hashtable]$Headers = @{}, [string]$Body = '') {
    $parameters = @{
        Method = $Method
        Uri = $Uri
        Headers = $Headers
        TimeoutSec = 90
        MaximumRedirection = 0
    }
    if ($Body) {
        $parameters.ContentType = 'application/json'
        $parameters.Body = $Body
    }
    if ($PSVersionTable.PSVersion.Major -le 5) {
        $parameters.UseBasicParsing = $true
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }
    return Invoke-RestMethod @parameters
}

function Test-ModelAccess([string]$SelectedModel, [string]$Key) {
    $body = [ordered]@{
        model = $SelectedModel
        input = 'Reply with OK.'
        max_output_tokens = 256
    } | ConvertTo-Json -Compress

    try {
        $response = Invoke-JsonRequest -Method Post -Uri "$($ApiBaseUrl.TrimEnd('/'))/responses" -Headers @{
            Authorization = "Bearer $Key"
        } -Body $body
    }
    catch {
        $statusCode = $null
        # A timeout/DNS exception may have no Response property under StrictMode.
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
            $httpResponse = $_.Exception.Response
            if ($httpResponse.PSObject.Properties['StatusCode']) { $statusCode = [int]$httpResponse.StatusCode }
        }
        $reason = if ($null -ne $statusCode) { "HTTP $statusCode" } else { 'network/TLS/timeout error' }
        Stop-Setup "Model validation failed ($reason). Check the API Key, balance, model access and network, then retry. Existing Codex configuration was not changed."
    }
    if (-not $response -or -not $response.PSObject.Properties['status'] -or $response.status -ne 'completed' -or
        -not $response.PSObject.Properties['output']) {
        Stop-Setup 'The API did not return a completed Responses result. Existing Codex configuration was not changed.'
    }
    $visibleText = @(
        foreach ($item in @($response.output)) {
            if ($item -and $item.PSObject.Properties['content']) {
                foreach ($part in @($item.content)) {
                    if ($part -and $part.PSObject.Properties['type'] -and $part.type -eq 'output_text' -and
                        $part.PSObject.Properties['text'] -and -not [string]::IsNullOrWhiteSpace([string]$part.text)) {
                        [string]$part.text
                    }
                }
            }
        }
    )
    if ($visibleText.Count -eq 0) {
        Stop-Setup 'The API returned no visible answer. Existing Codex configuration was not changed.'
    }
    Write-Ok "API validation passed for '$SelectedModel'."
}

function Select-ModelInteractively {
    Write-Host ''
    Write-Host 'Select the default model:'
    for ($i = 0; $i -lt $RecommendedModels.Count; $i++) {
        Write-Host ("  {0}. {1}" -f ($i + 1), $RecommendedModels[$i].Id)
    }

    $choice = Read-Host 'Enter the model number'
    $selectedNumber = 0
    if (-not [int]::TryParse($choice, [ref]$selectedNumber) -or
        $selectedNumber -lt 1 -or $selectedNumber -gt $RecommendedModels.Count) {
        Stop-Setup 'Invalid model selection.'
    }
    return $RecommendedModels[$selectedNumber - 1].Id
}

function Assert-SelectedModel([string]$SelectedModel, [string]$Key) {
    if ($SelectedModel -notin @($RecommendedModels.Id)) {
        Stop-Setup "Model '$SelectedModel' is not available in this installer version."
    }
    if ($SkipNetworkValidation) {
        return
    }
    Test-ModelAccess -SelectedModel $SelectedModel -Key $Key
}

function Get-ModelCatalog([string]$SelectedModel) {
    $ids = New-Object System.Collections.Generic.List[string]
    $ids.Add($SelectedModel)
    foreach ($item in $RecommendedModels) {
        if (-not $ids.Contains($item.Id)) {
            $ids.Add($item.Id)
        }
    }

    $models = for ($i = 0; $i -lt $ids.Count; $i++) {
        $id = $ids[$i]
        $recommended = $RecommendedModels | Where-Object { $_.Id -eq $id } | Select-Object -First 1
        $displayName = if ($recommended) { $recommended.Label } else { $id }
        $baseInstructions = 'You are Codex, a coding agent. Work carefully in the user workspace, use tools when needed, preserve unrelated changes, and report completed work and verification clearly.'
        [ordered]@{
            slug = $id
            display_name = $displayName
            description = 'Text model served through NoneLinear.'
            default_reasoning_level = 'high'
            supported_reasoning_levels = @(
                [ordered]@{ effort = 'low'; description = 'Faster responses with lighter reasoning' },
                [ordered]@{ effort = 'high'; description = 'Greater reasoning depth for complex tasks' }
            )
            shell_type = 'shell_command'
            visibility = 'list'
            supported_in_api = $true
            priority = $i + 1
            base_instructions = $baseInstructions
            model_messages = [ordered]@{
                instructions_template = $baseInstructions
                instructions_variables = [ordered]@{
                    personality_default = ''
                    personality_friendly = ''
                    personality_pragmatic = ''
                }
            }
            supports_reasoning_summaries = $true
            default_reasoning_summary = 'none'
            support_verbosity = $true
            default_verbosity = 'low'
            apply_patch_tool_type = 'freeform'
            web_search_tool_type = 'text_and_image'
            truncation_policy = [ordered]@{
                mode = 'tokens'
                limit = 10000
            }
            supports_parallel_tool_calls = $true
            supports_image_detail_original = $true
            context_window = if ($recommended) { $recommended.ContextWindow } else { 1048576 }
            max_context_window = 1048576
            effective_context_window_percent = 95
            experimental_supported_tools = @()
            input_modalities = @('text', 'image')
            supports_search_tool = $true
        }
    }
    return [ordered]@{ models = @($models) }
}

function Remove-ManagedBlocks([string]$Content) {
    if (-not $Content) {
        return ''
    }
    $result = $Content
    foreach ($markers in @(
        @($ManagedTopStart, $ManagedTopEnd),
        @($ManagedProviderStart, $ManagedProviderEnd)
    )) {
        $escapedStart = [regex]::Escape($markers[0])
        $escapedEnd = [regex]::Escape($markers[1])
        $result = [regex]::Replace($result, "(?ms)^$escapedStart\r?\n.*?^$escapedEnd\r?\n?", '')
    }
    return $result.Trim()
}

function Remove-ConflictingTopLevelKeys([string]$Content) {
    $keys = @(
        'model',
        'model_provider',
        'preferred_auth_method',
        'forced_login_method',
        'model_reasoning_effort',
        'model_catalog_json'
    )
    $lines = $Content -split "`r?`n"
    $output = New-Object System.Collections.Generic.List[string]
    $inTopLevel = $true
    foreach ($line in $lines) {
        if ($line.TrimStart().StartsWith('[')) {
            $inTopLevel = $false
        }
        $isTarget = $false
        if ($inTopLevel) {
            foreach ($key in $keys) {
                if ($line -match "^\s*$([regex]::Escape($key))\s*=") {
                    $isTarget = $true
                    break
                }
            }
        }
        if (-not $isTarget) {
            $output.Add($line)
        }
    }
    return ($output -join "`r`n").TrimEnd()
}

function Remove-ProviderSection([string]$Content) {
    if (-not $Content) {
        return ''
    }
    $pattern = '(?ms)^\s*\[model_providers\.nonelinear\]\s*\r?\n.*?(?=^\s*\[|\z)'
    return ([regex]::Replace($Content, $pattern, '')).TrimEnd()
}

function Get-ManagedTopConfig([string]$SelectedModel, [string]$CatalogPath) {
    $safeCatalog = $CatalogPath.Replace('\', '/').Replace('"', '\"')
    return @"
$ManagedTopStart
model = "$SelectedModel"
model_provider = "$ProviderId"
forced_login_method = "api"
model_reasoning_effort = "high"
model_catalog_json = "$safeCatalog"
$ManagedTopEnd
"@
}

function Get-ManagedProviderConfig([string]$Key) {
    $safeKey = $Key.Replace('"', '\"')
    return @"
$ManagedProviderStart
[model_providers.$ProviderId]
name = "NoneLinear"
base_url = "$ApiBaseUrl"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
experimental_bearer_token = "$safeKey"
$ManagedProviderEnd
"@
}

function Write-Utf8NoBom([string]$Path, [string]$Content) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Invoke-Install([string]$SelectedModel, [string]$Key) {
    Assert-HttpsUrl -Value $ApiBaseUrl -ExpectedHost 'api.nonelinear.com.cn' -Name 'ApiBaseUrl'
    if (-not $Key) {
        Stop-Setup 'A NoneLinear API Key is required.'
    }
    if ($Key.Contains('"') -or $Key.Contains("`r") -or $Key.Contains("`n")) {
        Stop-Setup 'The API Key contains unsupported characters.'
    }

    Assert-SelectedModel -SelectedModel $SelectedModel -Key $Key

    $codexHomePath = Get-CodexHomePath
    $configPath = Join-Path $codexHomePath 'config.toml'
    $catalogPath = Join-Path $codexHomePath 'nonelinear-models.json'
    $statePath = Join-Path $codexHomePath 'nonelinear-setup-state.json'
    $backupRoot = Join-Path $codexHomePath 'nonelinear-backups'

    if (-not (Test-Path -LiteralPath $codexHomePath)) {
        New-Item -ItemType Directory -Path $codexHomePath -Force | Out-Null
    }

    $existingConfig = if (Test-Path -LiteralPath $configPath) {
        Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
    } else {
        ''
    }
    $isManaged = $existingConfig.Contains($ManagedTopStart) -and
        $existingConfig.Contains($ManagedTopEnd) -and
        $existingConfig.Contains($ManagedProviderStart) -and
        $existingConfig.Contains($ManagedProviderEnd)

    if (-not $isManaged) {
        if (Test-Path -LiteralPath $statePath) {
            Stop-Setup 'A previous NoneLinear setup state exists, but config.toml no longer contains the managed block. Restore or inspect the configuration before retrying.'
        }
        if (-not $Force -and ($existingConfig -match '(?m)^\s*\[model_providers\.nonelinear\]\s*$')) {
            Stop-Setup 'An unmanaged [model_providers.nonelinear] section already exists. Back it up or rerun with -Force to replace it.'
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
        $backupDir = Join-Path $backupRoot $stamp
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        $originalConfigExisted = Test-Path -LiteralPath $configPath
        $originalCatalogExisted = Test-Path -LiteralPath $catalogPath
        if ($originalConfigExisted) {
            Copy-Item -LiteralPath $configPath -Destination (Join-Path $backupDir 'config.toml')
        }
        if ($originalCatalogExisted) {
            Copy-Item -LiteralPath $catalogPath -Destination (Join-Path $backupDir 'nonelinear-models.json')
        }
        $state = [ordered]@{
            script_version = $ScriptVersion
            installed_at = (Get-Date).ToString('o')
            backup_dir = $backupDir
            original_config_existed = $originalConfigExisted
            original_catalog_existed = $originalCatalogExisted
        }
        Write-Utf8NoBom -Path $statePath -Content (($state | ConvertTo-Json -Depth 4) + "`r`n")
    }

    $cleanConfig = Remove-ManagedBlocks -Content $existingConfig
    $cleanConfig = Remove-ProviderSection -Content $cleanConfig
    $cleanConfig = Remove-ConflictingTopLevelKeys -Content $cleanConfig
    $managedTop = Get-ManagedTopConfig -SelectedModel $SelectedModel -CatalogPath $catalogPath
    $managedProvider = Get-ManagedProviderConfig -Key $Key
    $newConfig = if ($cleanConfig) {
        "$managedTop`r`n`r`n$cleanConfig`r`n`r`n$managedProvider"
    } else {
        "$managedTop`r`n`r`n$managedProvider"
    }

    $tempConfig = "$configPath.nonelinear-tmp"
    $tempCatalog = "$catalogPath.nonelinear-tmp"
    try {
        $catalog = Get-ModelCatalog -SelectedModel $SelectedModel
        Write-Utf8NoBom -Path $tempConfig -Content ($newConfig.TrimEnd() + "`r`n")
        Write-Utf8NoBom -Path $tempCatalog -Content (($catalog | ConvertTo-Json -Depth 10) + "`r`n")

        Get-Content -LiteralPath $tempCatalog -Raw -Encoding UTF8 | ConvertFrom-Json | Out-Null
        if ((Get-Content -LiteralPath $tempConfig -Raw -Encoding UTF8) -notmatch '\[model_providers\.nonelinear\]') {
            Stop-Setup 'Generated config.toml validation failed.'
        }

        Move-Item -LiteralPath $tempCatalog -Destination $catalogPath -Force
        Move-Item -LiteralPath $tempConfig -Destination $configPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempCatalog) { Remove-Item -LiteralPath $tempCatalog -Force }
        if (Test-Path -LiteralPath $tempConfig) { Remove-Item -LiteralPath $tempConfig -Force }
    }
    Write-Ok "Configured NoneLinear with model '$SelectedModel'."
    Write-Ok "Model catalog: $catalogPath"
    Write-Host 'Restart Codex and create a new conversation for the change to take effect.'
}

function Invoke-Restore {
    $codexHomePath = Get-CodexHomePath
    $configPath = Join-Path $codexHomePath 'config.toml'
    $catalogPath = Join-Path $codexHomePath 'nonelinear-models.json'
    $statePath = Join-Path $codexHomePath 'nonelinear-setup-state.json'
    if (-not (Test-Path -LiteralPath $statePath)) {
        Stop-Setup 'No NoneLinear setup state was found.'
    }

    $state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $backupDir = [string]$state.backup_dir
    if (-not (Test-Path -LiteralPath $backupDir)) {
        Stop-Setup 'The NoneLinear backup directory is missing.'
    }

    if ([bool]$state.original_config_existed) {
        Copy-Item -LiteralPath (Join-Path $backupDir 'config.toml') -Destination $configPath -Force
    }
    elseif (Test-Path -LiteralPath $configPath) {
        Remove-Item -LiteralPath $configPath -Force
    }

    if ([bool]$state.original_catalog_existed) {
        Copy-Item -LiteralPath (Join-Path $backupDir 'nonelinear-models.json') -Destination $catalogPath -Force
    }
    elseif (Test-Path -LiteralPath $catalogPath) {
        Remove-Item -LiteralPath $catalogPath -Force
    }

    Remove-Item -LiteralPath $statePath -Force
    Write-Ok 'Restored the Codex configuration from before NoneLinear setup.'
    Write-Host "The backup remains at: $backupDir"
}

try {
    Write-Host "NoneLinear Codex Setup for Windows v$ScriptVersion"
    if (-not $SkipClientCheck -and -not (Test-CodexClientInstalled)) {
        Stop-Setup 'Codex CLI/App was not detected. Install and run Codex once before using this script.'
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
    $selectedModel = if ($Model) { $Model } else { Select-ModelInteractively }
    Invoke-Install -SelectedModel $selectedModel -Key $resolvedKey
}
catch {
    Write-Host ''
    Write-Host "[X] $($_.Exception.Message)" -ForegroundColor Red
    throw
}

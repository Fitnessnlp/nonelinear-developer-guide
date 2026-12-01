param(
    [Parameter(Position=0)]
    [ValidatePattern('^(stable|latest|\d+\.\d+\.\d+(-[^\s]+)?)$')]
    [string]$Target = "latest"
)

# Ensure UTF-8 console encoding so Chinese output displays correctly (PS 5.1
# defaults to the system ANSI codepage, which mojibakes UTF-8 Chinese).
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
    chcp 65001 > $null
} catch { }
if ($PSVersionTable.PSVersion.Major -lt 6) {
    try { [Console]::InputEncoding = [System.Text.Encoding]::UTF8 } catch { }
}

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = 'SilentlyContinue'

# Check for 32-bit Windows
if (-not [Environment]::Is64BitProcess) {
    Write-Error "Claude Code does not support 32-bit Windows. Please use a 64-bit version of Windows."
    exit 1
}

$DOWNLOAD_BASE_URL = "https://downloads.claude.ai/claude-code-releases"
$DOWNLOAD_DIR = "$env:USERPROFILE\.claude\downloads"

# Use native ARM64 binary on ARM64 Windows, x64 otherwise
if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
    $platform = "win32-arm64"
} else {
    $platform = "win32-x64"
}
New-Item -ItemType Directory -Force -Path $DOWNLOAD_DIR | Out-Null

# Claude Code's native installer puts the launcher at ~/.local/bin/claude.exe.
# On Windows it does NOT add that directory to PATH: it only inspects the PATH it
# inherited and prints a "Native installation exists but ... is not in your PATH"
# setup note when the entry is missing. The helpers below keep `claude` reachable
# both for this session and for terminals started after this script exits.
$claudeBinDir = Join-Path $env:USERPROFILE ".local\bin"
$claudeExe = Join-Path $claudeBinDir "claude.exe"

function Test-PathEntry {
    param([string]$PathString, [string]$Dir)
    $target = $Dir.TrimEnd('\')
    foreach ($entry in ($PathString -split ';')) {
        $trimmed = $entry.Trim()
        if ($trimmed -eq '') { continue }
        if ($trimmed.TrimEnd('\') -ieq $target) { return $true }
        try {
            # Registry entries may still be in %VAR% form
            if ([Environment]::ExpandEnvironmentVariables($trimmed).TrimEnd('\') -ieq $target) { return $true }
        }
        catch { }
    }
    return $false
}

function Add-UserPathEntry {
    param([string]$Dir)
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    if ($null -eq $key) {
        throw "cannot open HKCU\Environment for writing"
    }
    try {
        $current = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if (Test-PathEntry $current $Dir) { return $true }
        # Preserve the existing value type: writing a REG_EXPAND_SZ PATH as plain
        # REG_SZ would stop %VAR%-style entries from expanding.
        $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($key.GetValueNames() -contains 'Path') { $kind = $key.GetValueKind('Path') }
        $entries = @($Dir.TrimEnd('\'))
        foreach ($entry in ($current -split ';')) {
            if ($entry.Trim() -ne '') { $entries += $entry }
        }
        $key.SetValue('Path', ($entries -join ';'), $kind)
    }
    finally {
        $key.Close()
    }
    # Tell Explorer the environment changed so newly started terminals pick it up
    try {
        if (-not ("Win32.NativeMethods" -as [type])) {
            Add-Type -Namespace Win32 -Name NativeMethods -MemberDefinition @"
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
"@
        }
        $result = [UIntPtr]::Zero
        [void][Win32.NativeMethods]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, "Environment", 2, 5000, [ref]$result)
    }
    catch { }
    return $true
}

# Always download latest version (which has the most up-to-date installer)
try {
    $version = Invoke-RestMethod -Uri "$DOWNLOAD_BASE_URL/latest" -ErrorAction Stop
}
catch {
    Write-Error "Failed to get latest version: $_"
    exit 1
}

# Reject non-version content (e.g. an HTML error page) before it reaches the manifest URL
if ($version -notmatch '^\d+\.\d+\.\d+') {
    Write-Error "Failed to get a valid version from downloads.claude.ai (got unexpected content). This can happen if the download service is unreachable or not available in your region - see https://www.anthropic.com/supported-countries"
    exit 1
}

try {
    $manifest = Invoke-RestMethod -Uri "$DOWNLOAD_BASE_URL/$version/manifest.json" -ErrorAction Stop
    $checksum = $manifest.platforms.$platform.checksum

    if (-not $checksum) {
        Write-Error "Platform $platform not found in manifest"
        exit 1
    }
}
catch {
    Write-Error "Failed to get manifest: $_"
    exit 1
}

# Download and verify
$binaryPath = "$DOWNLOAD_DIR\claude-$version-$platform.exe"
try {
    Invoke-WebRequest -Uri "$DOWNLOAD_BASE_URL/$version/$platform/claude.exe" -OutFile $binaryPath -ErrorAction Stop
}
catch {
    Write-Error "Failed to download binary: $_"
    if (Test-Path $binaryPath) {
        Remove-Item -Force $binaryPath
    }
    exit 1
}

# Calculate checksum
$actualChecksum = (Get-FileHash -Path $binaryPath -Algorithm SHA256).Hash.ToLower()

if ($actualChecksum -ne $checksum) {
    Write-Error "Checksum verification failed"
    Remove-Item -Force $binaryPath
    exit 1
}

# Run claude install to set up launcher and shell integration.
# Prepend the bin directory *before* the installer runs: the installer only looks
# at the PATH it inherited, so doing this afterwards would still print the
# misleading "not in your PATH" setup note on a clean machine.
if (-not (Test-PathEntry $env:PATH $claudeBinDir)) {
    $env:PATH = "$claudeBinDir;$env:PATH"
}

Write-Output "Setting up Claude Code..."
$installExitCode = 1
try {
    if ($Target) {
        & $binaryPath install $Target
    }
    else {
        & $binaryPath install
    }
    # Native exit codes don't trigger $ErrorActionPreference - capture explicitly
    $installExitCode = $LASTEXITCODE
}
finally {
    try {
        # Clean up downloaded file
        # Wait a moment for any file handles to be released
        Start-Sleep -Seconds 1
        Remove-Item -Force $binaryPath
    }
    catch {
        Write-Warning "Could not remove temporary file: $binaryPath"
    }
}

if ($installExitCode -ne 0) {
    Write-Error "Installation failed (exit code $installExitCode)"
    exit $installExitCode
}

Write-Output ""
Write-Output "$([char]0x2705) Claude Code $([char]0x5B89)$([char]0x88C5)$([char]0x5B8C)$([char]0x6210)$([char]0xFF01)"
Write-Output ""

# ============================================================
# NoneLinear API Key configuration
# ============================================================

# Step 1: Persist the install directory to the user PATH, then verify the install.
# The native installer never writes PATH itself - it only prints the instructions
# shown above - so without this, `claude` disappears as soon as this window closes.
Write-Output "$([char]0x6B63)$([char]0x5728)$([char]0x9A8C)$([char]0x8BC1) Claude Code $([char]0x5B89)$([char]0x88C5)..."

$pathPersisted = $false
if (Test-Path $claudeExe) {
    try {
        $pathPersisted = Add-UserPathEntry $claudeBinDir
    }
    catch {
        Write-Warning "Could not persist $claudeBinDir to the user PATH: $_"
    }
}
else {
    Write-Error "Claude Code launcher not found at $claudeExe - the native install did not complete."
}

# Make sure this session can still reach the launcher if the registry write failed
if (-not (Test-PathEntry $env:PATH $claudeBinDir)) {
    $env:PATH = "$claudeBinDir;$env:PATH"
}

try {
    & $claudeExe --version
    if ($LASTEXITCODE -ne 0) {
        Write-Error "claude --version failed (exit code $LASTEXITCODE). Please verify Claude Code is installed correctly."
        exit $LASTEXITCODE
    }
}
catch {
    Write-Error "Failed to run 'claude --version': $_"
    exit 1
}

if ($pathPersisted) {
    Write-Output "$([char]0x2705) $([char]0x5DF2)$([char]0x5C06) $claudeBinDir $([char]0x5199)$([char]0x5165)$([char]0x7528)$([char]0x6237) PATH$([char]0xFF08)$([char]0x65B0)$([char]0x5F00)$([char]0x7EC8)$([char]0x7AEF)$([char]0x751F)$([char]0x6548)$([char]0xFF09)"
}
else {
    Write-Warning "$([char]0x26A0) $([char]0x65E0)$([char]0x6CD5)$([char]0x81EA)$([char]0x52A8)$([char]0x5199)$([char]0x5165)$([char]0x7528)$([char]0x6237) PATH$([char]0xFF0C)$([char]0x8BF7)$([char]0x624B)$([char]0x52A8)$([char]0x6DFB)$([char]0x52A0)$([char]0xFF1A)$claudeBinDir"
}

Write-Output ""

# Step 2: Prompt user for NoneLinear API Key
Write-Output "$([char]0x5F00)$([char]0x59CB)$([char]0x914D)$([char]0x7F6E)$([char]0x975E)$([char]0x7EBF)$([char]0x667A)$([char]0x80FD) NoneLinear $([char]0x4E13)$([char]0x5C5E) API Key..."
Write-Output ""
$apiKey = $null

while ($true) {
    $apiKey = Read-Host "$([char]0x8BF7)$([char]0x8F93)$([char]0x5165) NonLinear $([char]0x4E13)$([char]0x5C5E) API Key$([char]0xFF08)$([char]0x4EE5) 'sk-' $([char]0x5F00)$([char]0x5934)$([char]0xFF0C)$([char]0x89C1)https://nonelinear.com.cn/static/apikey.html$([char]0xFF09):"
    if ($apiKey -and $apiKey.StartsWith('sk-', [System.StringComparison]::Ordinal)) {
        break
    }
    Write-Warning "API Key $([char]0x65E0)$([char]0x6548)$([char]0xFF1A)$([char]0x5FC5)$([char]0x987B)$([char]0x4E3A)$([char]0x4EE5) 'sk-' $([char]0x5F00)$([char]0x5934)$([char]0x7684)$([char]0x5B57)$([char]0x7B26)$([char]0x4E32)$([char]0xFF0C)$([char]0x8BF7)$([char]0x91CD)$([char]0x65B0)$([char]0x8F93)$([char]0x5165)$([char]0x3002)"
}

# Step 3: Backup existing settings.json (if present) then write NoneLinear configuration
$claudeDir = Join-Path $env:USERPROFILE ".claude"
$settingsPath = Join-Path $claudeDir "settings.json"

if (-not (Test-Path $claudeDir)) {
    New-Item -ItemType Directory -Force -Path $claudeDir | Out-Null
}

# If an existing settings.json is found, back it up before overwriting
if (Test-Path $settingsPath) {
    $timestamp = Get-Date -Format "yyyyMMddHHmmss"
    $backupPath = "$settingsPath.backup.$timestamp"
    Copy-Item -Path $settingsPath -Destination $backupPath -Force
    Write-Warning "$([char]0x68C0)$([char]0x6D4B)$([char]0x5230)$([char]0x5DF2)$([char]0x5B58)$([char]0x5728)$([char]0x7684) settings.json$([char]0xFF0C)$([char]0x5DF2)$([char]0x5907)$([char]0x4EFD)$([char]0x81F3)$([char]0xFF1A)$backupPath"
    Write-Output "$([char]0x6682)$([char]0x505C) 5 $([char]0x79D2)$([char]0xFF0C)$([char]0x8BF7)$([char]0x8BB0)$([char]0x5F55)$([char]0x5907)$([char]0x4EFD)$([char]0x6587)$([char]0x4EF6)$([char]0x8DEF)$([char]0x5F84)..."
    Start-Sleep -Seconds 5
    Write-Output ""
}

$settings = [PSCustomObject]@{
    env = [PSCustomObject]@{
        ANTHROPIC_AUTH_TOKEN            = $apiKey
        ANTHROPIC_BASE_URL             = "https://api.nonelinear.com.cn/anthropic"
        ANTHROPIC_MODEL                = "deepseek-v4.1-flash"
        ANTHROPIC_DEFAULT_SONNET_MODEL = "claude-sonnet-5.5"
        ANTHROPIC_DEFAULT_OPUS_MODEL   = "claude-opus-5.5"
        ANTHROPIC_DEFAULT_HAIKU_MODEL  = "glm-5.3"
        CLAUDE_CODE_ATTRIBUTION_HEADER = "0"
        CLAUDE_CODE_AUTO_MODE_SERVER   = "0"
    }
}

# Convert to JSON (depth 3 to capture nested env object)
$jsonContent = $settings | ConvertTo-Json -Depth 3

# Write settings.json with UTF-8 (no BOM) so Claude Code reads it correctly
[System.IO.File]::WriteAllText($settingsPath, $jsonContent, (New-Object System.Text.UTF8Encoding($false)))

# Step 4: Confirm success and launch claude
Write-Output ""
Write-Output "$([char]0x2705) $([char]0x975E)$([char]0x7EBF)$([char]0x667A)$([char]0x80FD)$([char]0x914D)$([char]0x7F6E)$([char]0x5DF2)$([char]0x4FDD)$([char]0x5B58)$([char]0x81F3)$([char]0xFF1A)$settingsPath"
Write-Output "$([char]0x2705) $([char]0x914D)$([char]0x7F6E)$([char]0x6210)$([char]0x529F)$([char]0xFF01)$([char]0x6B63)$([char]0x5728)$([char]0x542F)$([char]0x52A8) Claude Code..."
Write-Output ""
Write-Output "$([char]0x6682)$([char]0x505C) 5 $([char]0x79D2)$([char]0xFF0C)$([char]0x8BF7)$([char]0x9605)$([char]0x8BFB)$([char]0x914D)$([char]0x7F6E)$([char]0x6458)$([char]0x8981)..."
Start-Sleep -Seconds 5
Write-Output ""

# Launch claude (interactive). Use the absolute path so a leftover npm shim on
# PATH cannot shadow the native install we just verified.
& $claudeExe
exit $LASTEXITCODE
# get.ps1: install openset-llm with one command on Windows. It downloads the sources of the latest release, builds
# the engine for this machine with install.ps1, prepares the model, and adds an openset-llm command.
#
#   powershell -ExecutionPolicy Bypass -File .\get.ps1
#   powershell -ExecutionPolicy Bypass -File .\get.ps1 -Version v0.3.9 -Model 4b
#
# Then:  openset-llm            # start the server (API at http://127.0.0.1:8080/v1; any serve.ps1 option works)
#        openset-llm serve ...  # the server only
#        openset-llm check      # what this machine will get
#        openset-llm install -Model 9b   # add another model and make it the default
#        openset-llm update     # move the installed scripts to the latest release (keeps your engine and models)
#        openset-llm version
#
# Needs Windows PowerShell 5.1+, curl.exe, git, cmake, ninja and Python 3 (the installer finds or downloads the
# llvm-mingw toolchain when the engine must be built). Model weights come from Hugging Face.
# Settings: OPENSET_LLM_VERSION picks a release; OPENSET_LLM_MODEL prepares that model; OPENSET_LLM_HOME (default
# C:\openset-llm) holds the engine and models; OPENSET_LLM_APP (default %LOCALAPPDATA%\openset-llm\app) holds these
# scripts; OPENSET_LLM_BIN_DIR (default %LOCALAPPDATA%\openset-llm\bin) receives openset-llm.cmd.
$ErrorActionPreference = 'Stop'

function Say([string]$message) { [Console]::Out.WriteLine("==> $message") }
function Fail([string]$message, [int]$code = 1) {
    [Console]::Error.WriteLine("error: $message")
    exit $code
}
function Show-Usage {
    $lines = Get-Content -LiteralPath $PSCommandPath
    for ($i = 0; $i -lt $lines.Count -and $lines[$i].StartsWith('#'); $i++) {
        [Console]::Out.WriteLine(($lines[$i] -replace '^# ?', ''))
    }
}

$Version = if ($env:OPENSET_LLM_VERSION) { $env:OPENSET_LLM_VERSION } else { '' }
$App = if ($env:OPENSET_LLM_APP) { $env:OPENSET_LLM_APP } else { Join-Path $env:LOCALAPPDATA 'openset-llm\app' }
$BinDir = if ($env:OPENSET_LLM_BIN_DIR) { $env:OPENSET_LLM_BIN_DIR } else { Join-Path $env:LOCALAPPDATA 'openset-llm\bin' }
$Model = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }
$InstallExtra = @()
$Help = $false

for ($i = 0; $i -lt $args.Count; $i++) {
    $tok = [string]$args[$i]
    $name = $tok
    $inline = $null
    if ($tok -match '^(--?[A-Za-z][A-Za-z0-9-]*)=(.*)$') { $name = $Matches[1]; $inline = $Matches[2] }
    $key = $name.TrimStart('-').ToLowerInvariant()
    $val = $null
    if ($key -in @('version', 'app', 'bindir', 'model')) {
        if ($null -ne $inline) { $val = $inline }
        elseif ($i + 1 -lt $args.Count) { $i++; $val = [string]$args[$i] }
        else { Fail "$name needs a value" 2 }
    }
    switch ($key) {
        'h' { $Help = $true }
        'help' { $Help = $true }
        'version' { $Version = $val }
        'app' { $App = $val }
        'bindir' { $BinDir = $val }
        'model' { $Model = $val }
        'no-mtp' { $InstallExtra += '-NoMtp' }
        'nomtp' { $InstallExtra += '-NoMtp' }
        'vulkan' { $InstallExtra += '-Vulkan' }
        'no-vulkan' { $InstallExtra += '-NoVulkan' }
        'novulkan' { $InstallExtra += '-NoVulkan' }
        default { Fail "unknown option: $tok" 2 }
    }
}
if ($Help) { Show-Usage; exit 0 }

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
$Repo = 'https://github.com/opensetlabs/openset-llm'
if (-not $Version) {
    try {
        $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/opensetlabs/openset-llm/releases/latest' -Headers @{ 'User-Agent' = 'openset-llm-get' } -TimeoutSec 30
        $Version = [string]$release.tag_name
    } catch { Fail "could not find the latest release; pass -Version vX.Y.Z (e.g. -Version v0.3.9): $($_.Exception.Message)" }
}
if ($Version -notmatch '^v\d+\.\d+\.\d+') { Fail "unexpected release name: $Version (expected vX.Y.Z)" }

$parent = Split-Path -Parent $App
$stage = Join-Path $parent ('.stage-' + [Guid]::NewGuid().ToString('N'))
$zip = Join-Path $env:TEMP ('openset-llm-' + [Guid]::NewGuid().ToString('N') + '.zip')
$previous = "$App.previous"
$published = $false
try {
    New-Item -ItemType Directory -Force -Path $parent, $BinDir, $stage | Out-Null
    Say "Installing openset-llm $Version into $App"
    $archiveUrl = "$Repo/archive/refs/tags/$Version.zip"
    try { Invoke-WebRequest -UseBasicParsing -Uri $archiveUrl -OutFile $zip -TimeoutSec 300 }
    catch { Fail "could not download the sources of $Version from ${archiveUrl}: $($_.Exception.Message)" }
    Expand-Archive -LiteralPath $zip -DestinationPath $stage -Force
    $top = @(Get-ChildItem -LiteralPath $stage -Directory)
    if ($top.Count -eq 0) { Fail "the download of $Version is incomplete" }
    $srcRoot = $top[0].FullName
    foreach ($needed in @('install.ps1', 'serve.ps1', 'start.ps1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $srcRoot $needed) -PathType Leaf)) {
            Fail "$Version has no Windows $needed (this release predates native Windows support; pass a newer -Version)"
        }
    }

    $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $srcRoot 'install.ps1'))
    if ($Model) { $childArgs += @('-Model', $Model) }
    $childArgs += $InstallExtra
    & powershell.exe @childArgs
    if ($LASTEXITCODE -ne 0) { Fail "the install did not finish (exit $LASTEXITCODE); the previous scripts were left unchanged" }

    if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
    if (Test-Path -LiteralPath $App) { Move-Item -LiteralPath $App -Destination $previous }
    try {
        Move-Item -LiteralPath $srcRoot -Destination $App
    } catch {
        if ((Test-Path -LiteralPath $previous) -and -not (Test-Path -LiteralPath $App)) { Move-Item -LiteralPath $previous -Destination $App }
        throw
    }
    $published = $true
    [IO.File]::WriteAllText((Join-Path $App '.version'), "$Version`n", (New-Object Text.UTF8Encoding($false)))

    $quote = { param($s) $s.Replace("'", "''") }
    $appQ = & $quote $App
    $binQ = & $quote $BinDir
    $launcherTemplate = @'
$ErrorActionPreference = 'Stop'
$App = $PSScriptRoot
$BinDir = '__BINDIR__'
$cmd = if ($args.Count -eq 0) { 'start' } else { ([string]$args[0]).ToLowerInvariant() }
$rest = @()
if ($args.Count -gt 1) { $rest = @($args[1..($args.Count - 1)]) }
function Run([string]$script, [string[]]$extra) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $App $script)) + $extra
    & powershell.exe @all
    exit $LASTEXITCODE
}
switch ($cmd) {
    'start' { Run 'start.ps1' $rest }
    'serve' { Run 'serve.ps1' $rest }
    'check' { Run 'install.ps1' (@('-Check') + $rest) }
    'install' { Run 'install.ps1' (@('-ModelOnly') + $rest) }
    'version' { Get-Content -LiteralPath (Join-Path $App '.version') }
    'update' {
        $tmp = Join-Path $env:TEMP ('openset-llm-get-' + [Guid]::NewGuid().ToString('N') + '.ps1')
        try {
            Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/opensetlabs/openset-llm/main/get.ps1' -OutFile $tmp -TimeoutSec 60
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tmp -App $App -BinDir $BinDir
            exit $LASTEXITCODE
        } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    { $_ -in @('help', '-h', '--help') } {
        Write-Output 'openset-llm [start] [options]   start the server (API at http://127.0.0.1:8080/v1)'
        Write-Output 'openset-llm serve [options]     the server only (openset-llm serve -Help lists the options)'
        Write-Output 'openset-llm install -Model 9b   add another model (27b-2.5, 9b, 4b, 2b) and make it the default'
        Write-Output 'openset-llm check | version | update'
    }
    default { Run 'start.ps1' $args }
}
'@
    $launcherPs1 = $launcherTemplate.Replace('__BINDIR__', $binQ)
    [IO.File]::WriteAllText((Join-Path $App 'openset-llm.ps1'), $launcherPs1, (New-Object Text.UTF8Encoding($false)))
    $cmdText = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$($App.Replace('%', '%%'))\openset-llm.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n"
    [IO.File]::WriteAllText((Join-Path $BinDir 'openset-llm.cmd'), $cmdText, (New-Object Text.UTF8Encoding($false)))
} finally {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
        if ($published -and (Test-Path -LiteralPath $previous)) { Remove-Item -LiteralPath $previous -Recurse -Force -ErrorAction SilentlyContinue }
        if (-not (Test-Path -LiteralPath $zip) -and -not (Test-Path -LiteralPath $stage) -and (-not $published -or -not (Test-Path -LiteralPath $previous))) { break }
        Start-Sleep -Milliseconds 200
    }
}

Say "Done: openset-llm $Version"
$cmdPath = Join-Path $BinDir 'openset-llm.cmd'
if (($env:PATH -split ';') -contains $BinDir) { [Console]::Out.WriteLine('Start it:  openset-llm') }
else {
    [Console]::Out.WriteLine("Start it:  `"$cmdPath`"")
    [Console]::Out.WriteLine("($BinDir is not on your PATH. Add it, or run the command with its full path.)")
}

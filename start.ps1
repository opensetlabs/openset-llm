# start.ps1: one command for people who just want to use openset-llm on Windows. Installs on the first run and
# starts the server. With -Webui it opens the browser, but only if the engine actually includes a web UI. Ctrl+C stops it.
#
#   powershell -ExecutionPolicy Bypass -File .\start.ps1
#   powershell -ExecutionPolicy Bypass -File .\start.ps1 -Port 9000 -MemoryMode shared
#   powershell -ExecutionPolicy Bypass -File .\start.ps1 -Model 9b
# Any serve.ps1 option works here too (-MemoryMode ram|shared|vram, -NgL, -VramMb, -NoWebui, -Webui, -- extra flags).
$ErrorActionPreference = 'Stop'

function Show-Usage {
    $lines = Get-Content -LiteralPath $PSCommandPath
    for ($i = 0; $i -lt $lines.Count -and $lines[$i].StartsWith('#'); $i++) {
        [Console]::Out.WriteLine(($lines[$i] -replace '^# ?', ''))
    }
}

$Here = $PSScriptRoot
$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { 'C:\openset-llm' }
$env:OPENSET_LLM_HOME = $Prefix
$Tokens = @($args)
$WantModel = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }
$ExplicitModel = $false
$HostAddress = '127.0.0.1'
$Port = '8080'
$Webui = $false
$Help = $false
$AfterDoubleDash = $false

for ($i = 0; $i -lt $Tokens.Count; $i++) {
    $tok = [string]$Tokens[$i]
    if ($tok -eq '--') { $AfterDoubleDash = $true; continue }
    $keyTok = $tok
    $inline = $null
    if ($tok -match '^(--?[A-Za-z][A-Za-z0-9-]*)=(.*)$') {
        $keyTok = $Matches[1]
        $inline = $Matches[2]
    }
    $key = $keyTok.TrimStart('-').ToLowerInvariant()
    $nextVal = {
        param($index, $inlineValue)
        if ($null -ne $inlineValue) { return $inlineValue }
        if ($index + 1 -lt $Tokens.Count) { return [string]$Tokens[$index + 1] }
        return $null
    }
    if (-not $AfterDoubleDash) {
        if ($key -eq 'h' -or $key -eq 'help' -or $tok -eq '/?') { $Help = $true; continue }
        if ($key -eq 'model' -or $key -eq 'modelid') {
            $v = & $nextVal $i $inline
            if ($null -eq $v) { $WantModel = ''; $ExplicitModel = $true }
            else {
                $WantModel = $v; $ExplicitModel = $true
                if ($null -eq $inline) { $i++ }
            }
            continue
        }
    }
    if ($key -eq 'host') {
        $v = & $nextVal $i $inline
        if ($null -ne $v) { $HostAddress = $v; if ($null -eq $inline) { $i++ } }
        continue
    }
    if ($key -eq 'port') {
        $v = & $nextVal $i $inline
        if ($null -ne $v) { $Port = $v; if ($null -eq $inline) { $i++ } }
        continue
    }
    if ($key -eq 'no-webui' -or $key -eq 'nowebui') { $Webui = $false; continue }
    if ($key -eq 'webui') { $Webui = $true; continue }
}
if ($Help) { Show-Usage; exit 0 }

if (-not $WantModel) {
    $defaultFile = Join-Path $Prefix 'models\default'
    if (Test-Path -LiteralPath $defaultFile -PathType Leaf) {
        $WantModel = (Get-Content -LiteralPath $defaultFile -TotalCount 1).Trim()
    }
    if (-not $WantModel) { $WantModel = '27b' }
}
$modelFile = if ($WantModel -eq '27b') { Join-Path $Prefix 'models\model.gguf' } else { Join-Path $Prefix ("models\$WantModel\model.gguf") }
$engineFile = Join-Path $Prefix 'bin\llama-server.exe'
$installer = Join-Path $Here 'install.ps1'

function Invoke-Installer([string[]]$extra) {
    $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer) + $extra
    & powershell.exe @childArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

if (-not (Test-Path -LiteralPath $engineFile -PathType Leaf)) {
    [Console]::Out.WriteLine('First run: installing (this downloads the model and can take a while)...')
    $installArgs = @()
    if ($ExplicitModel) { $installArgs += @('-Model', $WantModel) }
    Invoke-Installer $installArgs
} elseif (-not (Test-Path -LiteralPath $modelFile -PathType Leaf)) {
    [Console]::Out.WriteLine("Installing the $WantModel model (this downloads it and can take a while)...")
    $installArgs = @('-ModelOnly')
    if ($ExplicitModel) { $installArgs += @('-Model', $WantModel) }
    Invoke-Installer $installArgs
}

$showHost = $HostAddress
if ($showHost -eq '0.0.0.0') { $showHost = '127.0.0.1' }
elseif ($showHost -eq '::') { $showHost = '[::1]' }
elseif ($showHost -match ':') { $showHost = "[$showHost]" }
$url = "http://${showHost}:$Port"

$job = $null
if (-not $Webui) {
    [Console]::Out.WriteLine("Starting the server (API: $url/v1).")
} else {
    [Console]::Out.WriteLine("Starting the server (API: $url/v1); opening $url in the browser if its web UI is available.")
    $job = Start-Job -ScriptBlock {
        param($target)
        for ($n = 0; $n -lt 600; $n++) {
            try {
                $resp = Invoke-WebRequest -UseBasicParsing -Uri ($target + '/health') -TimeoutSec 2
                if ($resp.StatusCode -eq 200) {
                    try {
                        $page = Invoke-WebRequest -UseBasicParsing -Uri ($target + '/') -TimeoutSec 2
                        if ($page.StatusCode -eq 200) { Start-Process $target }
                    } catch { }
                    break
                }
            } catch { }
            Start-Sleep -Seconds 1
        }
    } -ArgumentList $url
}
$serveScript = Join-Path $Here 'serve.ps1'
$serveArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $serveScript)
if (-not $Webui) { $serveArgs += '-NoWebui' }
$serveArgs += $Tokens
$code = 0
try {
    & powershell.exe @serveArgs
    $code = $LASTEXITCODE
} finally {
    if ($job) {
        Stop-Job -Job $job -ErrorAction SilentlyContinue
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
}
exit $code

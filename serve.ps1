# serve.ps1: OpenAI-compatible llama-server on the model installed by install.ps1 (native Windows).
#
# Memory placement (chosen at launch):
#   -MemoryMode ram      CPU/RAM only: no GPU offload (default)
#   -MemoryMode shared   GPU + RAM: as many trailing layers as fit in VRAM, the rest stays in RAM
#   -MemoryMode vram     GPU only: all layers + KV + recurrent state + MTP; fails clearly if it does not fit
# Also accepted: --memory ram|shared|vram, --memory=shared, OPENSET_LLM_MEMORY=...
#
#   powershell -ExecutionPolicy Bypass -File serve.ps1
#   powershell -ExecutionPolicy Bypass -File serve.ps1 -MemoryMode shared --ctx 8192
#   powershell -ExecutionPolicy Bypass -File serve.ps1 -MemoryMode vram -Ctx 4096
#   powershell -ExecutionPolicy Bypass -File serve.ps1 -MemoryMode shared -NgL 12 -VramMb 1200
#   powershell -ExecutionPolicy Bypass -File serve.ps1 -Model 4b -NoSpec -NoResume -NoWebui
#
# Options: -Host/-HostAddress, -Port, -Ctx, -Threads, -Multi, -Model, -MemoryMode, -NgL, -VramMb,
#          -ReserveMb, -Device, -Spec/--spec, -NoSpec/--no-spec, -SpecDepth, -SpecAdapt, -Fl128,
#          -Kv8, -Kv6, -Kv5, -NoX1, -Think, -NoResume, -NoWebui, -- <extra llama-server flags>.
# Defaults: 127.0.0.1:8080, ctx 4096 (single stream), threads = CPU count, speculation off unless --spec.
$ErrorActionPreference = 'Stop'

function Fail([string]$message, [int]$code = 2) {
    [Console]::Error.WriteLine("error: $message")
    exit $code
}

function Show-Usage {
    Get-Content -LiteralPath $PSCommandPath | Select-Object -First 18 | ForEach-Object {
        [Console]::Error.WriteLine(($_ -replace '^# ?', ''))
    }
}

$script:Tokens = @($args)
$script:Idx = 0
function Need-Value($opt, $inline) {
    if ($null -ne $inline) { return $inline }
    if ($script:Idx -ge $script:Tokens.Count) { Fail "$opt needs a value" }
    $v = [string]$script:Tokens[$script:Idx]
    $script:Idx++
    return $v
}

function To-Int([string]$opt, [string]$text, [int]$min = 0, [int]$max = 2147483647) {
    $v = [long]0
    if (-not [long]::TryParse($text, [ref]$v)) { Fail "$opt takes an integer (got: $text)" }
    if ($v -lt $min -or $v -gt $max) { Fail "$opt must be between $min and $max (got: $text)" }
    return [int]$v
}

$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { 'C:\openset-llm' }
$HostAddress = '127.0.0.1'
$Port = 8080
$Ctx = 0; $CtxSet = $false
$Threads = [Environment]::ProcessorCount
$Multi = 1
$ModelId = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }
$MemoryMode = if ($env:OPENSET_LLM_MEMORY) { $env:OPENSET_LLM_MEMORY } else { 'ram' }
$Ngl = 0; $NglSet = $false
$VramMb = 0; $VramSet = $false
$ReserveMb = 256
$Device = ''
$Spec = $false
$NoSpecFlag = $false
$SpecDepth = 0; $SpecDepthSet = $false
$SpecAdapt = $false
$Fl128 = $false
$Kv8 = $false
$Kvq = ''
$X1 = $true
$Think = $false
$Resume = $true
$Webui = $true
$ServerOverride = ''
$PythonOverride = ''
$Extra = @()
$Help = $false

while ($script:Idx -lt $script:Tokens.Count) {
    $tok = [string]$script:Tokens[$script:Idx]
    $script:Idx++
    if ($tok -eq '--') {
        while ($script:Idx -lt $script:Tokens.Count) {
            $Extra += [string]$script:Tokens[$script:Idx]
            $script:Idx++
        }
        break
    }
    $name = $tok
    $inline = $null
    if ($tok -match '^(--?[A-Za-z][A-Za-z0-9-]*)=(.*)$') {
        $name = $Matches[1]
        $inline = $Matches[2]
    } elseif ($tok -notmatch '^--?[A-Za-z]') {
        Fail "unknown argument: $tok (use -- for extra llama-server flags)"
    }
    $key = $name.TrimStart('-').ToLowerInvariant()

    switch ($key) {
        'h' { $Help = $true }
        'help' { $Help = $true }
        'host' { $HostAddress = Need-Value $name $inline }
        'hostaddress' { $HostAddress = Need-Value $name $inline }
        'port' { $Port = To-Int $name (Need-Value $name $inline) 0 65535 }
        'ctx' { $Ctx = To-Int $name (Need-Value $name $inline); $CtxSet = $true }
        'threads' { $Threads = To-Int $name (Need-Value $name $inline) 0 2147483647 }
        'multi' { $Multi = To-Int $name (Need-Value $name $inline) 1 8 }
        'model' { $ModelId = Need-Value $name $inline }
        'modelid' { $ModelId = Need-Value $name $inline }
        'memory' { $MemoryMode = (Need-Value $name $inline).ToLowerInvariant() }
        'memorymode' { $MemoryMode = (Need-Value $name $inline).ToLowerInvariant() }
        'ngl' { $Ngl = To-Int $name (Need-Value $name $inline) 0 2147483647; $NglSet = $true }
        'vram-mb' { $VramMb = To-Int $name (Need-Value $name $inline) 0 2147483647; $VramSet = $true }
        'vrammb' { $VramMb = To-Int $name (Need-Value $name $inline) 0 2147483647; $VramSet = $true }
        'reserve-mb' { $ReserveMb = To-Int $name (Need-Value $name $inline) 0 2147483647 }
        'reservemb' { $ReserveMb = To-Int $name (Need-Value $name $inline) 0 2147483647 }
        'device' { $Device = Need-Value $name $inline }
        'spec' { $Spec = $true; $NoSpecFlag = $false }
        'no-spec' { $Spec = $false; $NoSpecFlag = $true }
        'nospec' { $Spec = $false; $NoSpecFlag = $true }
        'spec-depth' { $SpecDepth = To-Int $name (Need-Value $name $inline) 0 2147483647; $SpecDepthSet = $true }
        'specdepth' { $SpecDepth = To-Int $name (Need-Value $name $inline) 0 2147483647; $SpecDepthSet = $true }
        'spec-adapt' { $SpecAdapt = $true; $Spec = $true }
        'specadapt' { $SpecAdapt = $true; $Spec = $true }
        'fl128' { $Fl128 = $true }
        'kv8' { $Kv8 = $true }
        'kv6' { $Kvq = '6' }
        'kv5' { $Kvq = '5' }
        'no-x1' { $X1 = $false }
        'nox1' { $X1 = $false }
        'think' { $Think = $true }
        'no-resume' { $Resume = $false }
        'noresume' { $Resume = $false }
        'no-webui' { $Webui = $false }
        'nowebui' { $Webui = $false }
        'webui' { $Webui = $true }
        'server' { $ServerOverride = Need-Value $name $inline }
        'python' { $PythonOverride = Need-Value $name $inline }
        default { Fail "unknown option: $tok (pass llama-server flags after --)" }
    }
}

if ($Help) { Show-Usage; exit 0 }
if ($Kv8 -and $Kvq -ne '') { Fail 'choose one of --kv8, --kv6, --kv5' }
if (@('ram', 'shared', 'vram') -notcontains $MemoryMode) {
    Fail "--memory takes ram, shared or vram (got: $MemoryMode)"
}
if ($NoSpecFlag -and $SpecDepthSet) { Fail '--no-spec cannot be combined with --spec-depth' }

# Model and engine locations.
if (-not $ModelId) {
    $defaultFile = Join-Path $Prefix 'models\default'
    if (Test-Path -LiteralPath $defaultFile) {
        $ModelId = (Get-Content -LiteralPath $defaultFile -TotalCount 1).Trim()
    } elseif (Test-Path -LiteralPath (Join-Path $Prefix 'models\4b\model.gguf')) {
        $ModelId = '4b'
    } elseif (Test-Path -LiteralPath (Join-Path $Prefix 'models\2b\model.gguf')) {
        $ModelId = '2b'
    } else {
        $ModelId = '27b'
    }
}
switch ($ModelId) {
    '27b' { $ModelDir = Join-Path $Prefix 'models' }
    { @('27b-2.5', '9b', '4b', '2b') -contains $_ } { $ModelDir = Join-Path $Prefix ("models\" + $ModelId) }
    default { Fail "unknown model: $ModelId (choose 27b, 27b-2.5, 9b, 4b or 2b)" }
}
$Model = Join-Path $ModelDir 'model.gguf'
$Server = if ($ServerOverride) { $ServerOverride } else { Join-Path $Prefix 'bin\llama-server.exe' }
if (-not (Test-Path -LiteralPath $Server -PathType Leaf)) {
    if ($ModelId -eq '27b') { Fail 'not installed: run install.ps1 first' 1 }
    Fail "the $ModelId model/engine is not installed: run install.ps1 -Model $ModelId first" 1
}
if (-not (Test-Path -LiteralPath $Model -PathType Leaf)) {
    if ($ModelId -eq '27b') { Fail 'not installed: run install.ps1 first' 1 }
    Fail "the $ModelId model is not installed: run install.ps1 -Model $ModelId first" 1
}

# Speculation is opt-in on Windows (this port targets AVX2 CPUs without AVX-512 VNNI).
if ($Spec -and (Test-Path -LiteralPath (Join-Path $ModelDir 'no-mtp'))) {
    [Console]::Error.WriteLine('note: this model has no MTP head: speculation off (--spec ignored)')
    $Spec = $false
}
if ($SpecAdapt -and -not $Spec) { $SpecAdapt = $false }

# Context defaulting.
if ($Multi -ge 2) {
    if ($Spec) {
        [Console]::Error.WriteLine('note: --multi turns speculation off (the two together are untested)')
        $Spec = $false; $SpecAdapt = $false
    }
    if (-not $CtxSet) {
        if ($Multi -le 4) { $Ctx = 2048 } else { $Ctx = 1024 }
    }
    if ($Ctx -le 0) { Fail '--ctx must be positive with --multi' }
    if ([long]$Ctx * [long]$Multi -gt 2147483647) { Fail '--ctx times --multi must not exceed 2147483647' }
} elseif (-not $CtxSet) {
    $Ctx = 4096
}
if ($Multi -gt 6) {
    [Console]::Error.WriteLine("warning: --multi $Multi > 6: measured 8 streams leave < 0.3 GB free on an 8 GB machine")
}

# Speculation settings. GPU modes use plain MTP; X1 is a CPU-memory feature and stays RAM-only.
$EffectiveSpecDepth = 0
$SpecName = 'off'
if ($Spec -and -not $NoSpecFlag) {
    if ($SpecDepthSet) {
        $EffectiveSpecDepth = $SpecDepth
    } elseif ($SpecAdapt) {
        $EffectiveSpecDepth = 3
    } else {
        $EffectiveSpecDepth = 2
    }
    if ($EffectiveSpecDepth -le 0) {
        $Spec = $false
    }
}
if ($Spec -and $MemoryMode -ne 'ram' -and $SpecAdapt) {
    [Console]::Error.WriteLine('note: --spec-adapt with a fixed --spec-depth is not planned on GPU; using fixed depth ' + $EffectiveSpecDepth)
    $SpecAdapt = $false
}

$DeviceToken = 'none'
$ChosenNgl = 0
$Plan = $null
$StartedFromPlanner = $false

if ($MemoryMode -ne 'ram') {
    if (-not $Spec) { $EffectiveSpecDepth = 0 }
    if ($PythonOverride) {
        $Python = $PythonOverride
    } elseif (Test-Path -LiteralPath (Join-Path $Prefix 'venv\Scripts\python.exe')) {
        $Python = Join-Path $Prefix 'venv\Scripts\python.exe'
    } else {
        $pyCmd = Get-Command python.exe -ErrorAction SilentlyContinue
        if ($pyCmd) { $Python = $pyCmd.Source } else { Fail 'Python 3 is required to plan GPU memory (install it or run install.ps1)' 1 }
    }
    $Planner = Join-Path $PSScriptRoot 'scripts\memory_plan.py'
    if (-not (Test-Path -LiteralPath $Planner -PathType Leaf)) { Fail "memory planner not found: $Planner" 1 }

    $planArgs = @($Planner, '--model', $Model, '--mode', $MemoryMode, '--ctx', "$Ctx",
                  '--multi', "$Multi", '--server', $Server, '--reserve-mb', "$ReserveMb",
                  '--spec-depth', "$EffectiveSpecDepth", '--format', 'json')
    if ($NglSet) { $planArgs += @('--ngl', "$Ngl") }
    if ($VramSet) { $planArgs += @('--vram-mb', "$VramMb") }
    if ($Device) { $planArgs += @('--device', $Device) }

    $planOut = & $Python @planArgs 2>&1
    $planCode = $LASTEXITCODE
    $planText = (($planOut | ForEach-Object { "$_" }) -join "`n").Trim()
    try {
        $Plan = $planText | ConvertFrom-Json
    } catch {
        Fail "memory planner failed (exit $planCode): $planText" 1
    }
    if (-not $Plan.ok -or $planCode -ne 0) {
        $msg = if ($Plan.error) { [string]$Plan.error } else { $planText }
        [Console]::Error.WriteLine("error: $msg")
        [Console]::Error.WriteLine("  model: $Model | mode: $MemoryMode | ctx: $Ctx")
        exit 2
    }
    foreach ($w in @($Plan.warnings)) {
        if ($w) { [Console]::Error.WriteLine("note: $w") }
    }
    if ($Spec -and [int]$Plan.nextn_layers -le 0 -and -not (Test-Path -LiteralPath (Join-Path $ModelDir 'no-mtp'))) {
        [Console]::Error.WriteLine('note: model has no MTP layer: speculation off')
        $Spec = $false; $SpecAdapt = $false; $EffectiveSpecDepth = 0
    }
    if ($Spec -and [int]$Plan.spec_depth -le 0) {
        $Spec = $false; $SpecAdapt = $false; $EffectiveSpecDepth = 0
    }
    $ChosenNgl = [int]$Plan.ngl
    $DeviceToken = if ($ChosenNgl -gt 0) { [string]$Plan.device } else { 'none' }
    $StartedFromPlanner = $true

    $reserveShown = [double]$Plan.reserve_mib
    $line = 'memory: {0} on {1} | budget {2} MiB (free {3} MiB, reserve {4} MiB)' -f $MemoryMode, $Plan.device,
        ([math]::Round([double]$Plan.budget_mib)), ([int]$Plan.device_free_mib), ([math]::Round($reserveShown))
    [Console]::Error.WriteLine($line)
    if ($ChosenNgl -gt 0) {
        $line = '  layers on GPU: {0}/{1} (weights {2} + KV {3} + recurrent {4} + compute {5} = {6} MiB, headroom {7} MiB)' -f `
            $ChosenNgl, $Plan.full_ngl, [math]::Round([double]$Plan.weights_gpu_mib),
            [math]::Round([double]$Plan.kv_gpu_mib), [math]::Round([double]$Plan.rs_gpu_mib),
            [math]::Round([double]$Plan.compute_mib), [math]::Round([double]$Plan.total_gpu_mib),
            [math]::Round([double]$Plan.headroom_mib)
        [Console]::Error.WriteLine($line)
    } else {
        [Console]::Error.WriteLine('  no layer offloaded: running on CPU/RAM only')
    }
} else {
    if (-not $Spec) { $EffectiveSpecDepth = 0 }
    $sizeMb = [math]::Round((Get-Item -LiteralPath $Model).Length / 1MB)
    [Console]::Error.WriteLine(("memory: ram (CPU only) | model {0} | ctx {1} | weights ~{2} MiB in RAM" -f (Split-Path -Leaf $Model), $Ctx, $sizeMb))
}

# GPU-only features are not used in GPU memory modes: KV compression and FL128 are CPU-only kernels.
if ($MemoryMode -ne 'ram') {
    if ($Kv8 -or $Kvq -ne '') {
        [Console]::Error.WriteLine('note: KV8/KV6/KV5 are CPU-only kernels; using the default f16 KV cache in GPU mode')
        $Kv8 = $false; $Kvq = ''
    }
    if ($Fl128) {
        [Console]::Error.WriteLine('note: --fl128 is a CPU-only kernel path; ignored in GPU mode')
        $Fl128 = $false
    }
    if ($Spec -and $X1) {
        [Console]::Error.WriteLine('note: X1 draft head/panels stay off in GPU modes (plain MTP draft is planned)')
        $X1 = $false
    }
}

$Ckpt = 1
$ResumeMode = 'full'
$NP = 1
if ($Multi -ge 2) {
    $NP = $Multi
    $CtxTotal = $Ctx * $Multi
    $Ckpt = 0
    $ResumeMode = 'prefix'
    if (-not $env:GGML_X2) { $env:GGML_X2 = '95' }
    if (-not $env:LLAMA_X2_SERIAL_PREFILL) { $env:LLAMA_X2_SERIAL_PREFILL = '1' }
    if (-not $env:LLAMA_X2_CKPT_SPLIT) { $env:LLAMA_X2_CKPT_SPLIT = '1' }
    if ($CtxTotal -gt 8192) {
        [Console]::Error.WriteLine("warning: $Multi streams x $Ctx tokens = $CtxTotal > 8192 total; measured safe on 8 GB: 4 x 2048, 6 x 1024")
    }
} else {
    $CtxTotal = $Ctx
    if ($Ctx -gt 8192 -and -not $Kv8 -and $Kvq -eq '') {
        try {
            Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
            $memGb = [math]::Round((New-Object Microsoft.VisualBasic.Devices.ComputerInfo).TotalPhysicalMemory / 1GB, 0)
        } catch {
            $memGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 0)
        }
        if ($memGb -lt 8) {
            [Console]::Error.WriteLine("warning: --ctx $Ctx > 8192 may exhaust RAM on this machine; use --kv8 or a smaller --ctx")
        }
    }
}

# Environment for the server process.
if ($Resume) {
    if (-not $env:LLAMA_RESUME) { $env:LLAMA_RESUME = '1' }
    if (-not $env:LLAMA_RESUME_DIR) { $env:LLAMA_RESUME_DIR = Join-Path $Prefix 'state' }
    if ($ResumeMode -eq 'prefix' -and -not $env:LLAMA_RESUME_PREFIX_ONLY) { $env:LLAMA_RESUME_PREFIX_ONLY = '1' }
} else {
    $env:LLAMA_RESUME = '0'
    $env:LLAMA_RESUME_DIR = ''
}
if ($Fl128) {
    if (-not $env:GGML_PTQ1_FL128) { $env:GGML_PTQ1_FL128 = '1' }
    if (-not $env:GGML_PTQ1_K4) { $env:GGML_PTQ1_K4 = '2' }
}

if ($Kv8 -and $Kvq -ne '') { Fail 'choose one of --kv8, --kv6, --kv5' }
if ($Kvq -ne '') {
    if ($Kvq -ne '6' -and $Kvq -ne '5') { Fail 'choose one of --kv8, --kv6, --kv5' }
}

$serverArgs = @()
$serverArgs += @('-m', $Model, '-t', "$Threads", '-c', "$CtxTotal", '-ub', '256', '-np', "$NP")
$serverArgs += @('--cache-ram', '0', '--ctx-checkpoints', "$Ckpt")
$serverArgs += @('--reasoning', $(if ($Think) { 'on' } else { 'off' }))
$serverArgs += @('--host', $HostAddress, '--port', "$Port")
if (-not $Webui) { $serverArgs += '--no-webui' }

$hasAlias = $false
foreach ($a in $Extra) { if ($a -eq '-a' -or $a -eq '--alias') { $hasAlias = $true } }
if (-not $hasAlias) { $serverArgs += @('--alias', 'openset-llm') }

if ($Kv8) { $serverArgs += @('-ctk', 'q8_K', '-ctv', 'q8_K') }
if ($Kvq -ne '') { $serverArgs += @('-ctk', "kv$Kvq", '-ctv', "kv$Kvq") }

if ($Spec) {
    $serverArgs += @('--spec-type', 'draft-mtp', '--spec-draft-n-max', "$EffectiveSpecDepth")
    if ($SpecAdapt) {
        $env:LLAMA_SPEC_ADAPT = if ($env:LLAMA_SPEC_ADAPT) { $env:LLAMA_SPEC_ADAPT } else { '1' }
        $SpecName = 'adaptive'
    } else {
        $SpecName = 'on'
    }
    if ($X1) {
        $ids = Join-Path $PSScriptRoot 'data\x1-draft-ids.txt'
        if (-not (Test-Path -LiteralPath $ids)) { $ids = Join-Path $Prefix 'x1-draft-ids.txt' }
        if (Test-Path -LiteralPath $ids) {
            if (-not $env:GGML_X1) { $env:GGML_X1 = '109' }
            if (-not $env:LLAMA_ARG_REPACK) { $env:LLAMA_ARG_REPACK = '0' }
            if (-not $env:X1_MTP_ANCHOR_ONLY) { $env:X1_MTP_ANCHOR_ONLY = '1' }
            if (-not $env:X1_DRAFT_VOCAB) { $env:X1_DRAFT_VOCAB = '65536' }
            if (-not $env:X1_DRAFT_IDS) { $env:X1_DRAFT_IDS = $ids }
            if (-not $env:X1_Q6_AS_Q4) { $env:X1_Q6_AS_Q4 = '1' }
            if (-not $env:X1_DRAFT_FALLBACK) { $env:X1_DRAFT_FALLBACK = '0.2' }
        } else {
            [Console]::Error.WriteLine('note: data/x1-draft-ids.txt was not found; using the lower-memory speculation mode (same outputs)')
        }
    }
}

if ($MemoryMode -eq 'ram') {
    $serverArgs += @('-dev', 'none', '-ngl', '0')
} else {
    $serverArgs += @('-dev', $DeviceToken, '-ngl', "$ChosenNgl")
}
$serverArgs += $Extra
# Strict budget: never let the fork's auto-fit silently rewrite the planned parameters.
$serverArgs += @('--fit', 'off')

$showHost = $HostAddress
if ($HostAddress -eq '0.0.0.0') { $showHost = '127.0.0.1' }
elseif ($HostAddress -eq '::') { $showHost = '::1' }
if ($showHost -match ':') { $showHost = "[$showHost]" }
$bindHost = $HostAddress
if ($bindHost -match ':') { $bindHost = "[$bindHost]" }
if ($Webui) {
    [Console]::Error.WriteLine("web: open http://${showHost}:$Port in a browser if this engine includes a web UI (the API is at /v1)")
}
$resumeText = if (-not $Resume) { 'off' } elseif ($ResumeMode -eq 'prefix') { 'on (shared prefix)' } else { 'on' }
[Console]::Error.WriteLine("serving on http://${bindHost}:$Port/v1 (model: $ModelId, memory: $MemoryMode, speculation: $SpecName, streams: $NP, ctx: $CtxTotal, thinking: $Think, resume: $resumeText)")

& $Server @serverArgs
exit $LASTEXITCODE

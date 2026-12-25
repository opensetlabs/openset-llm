# install.ps1: build the engine and download the model for openset-llm on native Windows. Then run .\serve.ps1.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Check
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Model 2b
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Model 9b -NoMtp
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Vulkan        # force the Vulkan GPU backend
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -NoVulkan      # CPU backend only
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -ModelOnly -Model 4b
#
# Models: 27b (default, 8 GB RAM), 27b-2.5 (8 GB RAM), 9b (4 GB RAM), 4b (4 GB RAM), 2b (2 GB RAM).
# Everything goes under OPENSET_LLM_HOME, default C:\openset-llm. The Vulkan backend is built automatically when
# a Vulkan SDK (VULKAN_SDK with Bin\glslc.exe, Include\vulkan\vulkan.h and Include\spirv\unified1\spirv.hpp)
# is found; otherwise the engine is CPU-only.
# GPU memory placement is chosen at run time: .\serve.ps1 -MemoryMode ram|shared|vram.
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
function Invoke-Logged([string]$exe, [string[]]$arguments, [string]$log, [switch]$Append) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $writer = New-Object IO.StreamWriter($log, [bool]$Append, (New-Object Text.UTF8Encoding($false)))
    try {
        & $exe @arguments 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $writer.WriteLine($_.Exception.Message) }
            else { $writer.WriteLine([string]$_) }
            $writer.Flush()
        }
        return $LASTEXITCODE
    } finally {
        $writer.Dispose()
        $ErrorActionPreference = $old
    }
}

$Model = ''
$NoMtp = $false
$ModelOnly = $false
$CheckOnly = $false
$Vulkan = 'auto'
$Help = $false

for ($i = 0; $i -lt $args.Count; $i++) {
    $tok = [string]$args[$i]
    $name = $tok
    $inline = $null
    if ($tok -match '^(--?[A-Za-z][A-Za-z0-9-]*)=(.*)$') {
        $name = $Matches[1]
        $inline = $Matches[2]
    }
    $key = $name.TrimStart('-').ToLowerInvariant()
    $value = $null
    if ($key -in @('model', 'modelid', 'vulkan', 'no-vulkan', 'novulkan')) {
        if ($key -eq 'vulkan' -or $key -eq 'no-vulkan' -or $key -eq 'novulkan') {
            $value = if ($null -ne $inline) { $inline } else { '1' }
        } else {
            if ($null -ne $inline) { $value = $inline }
            elseif ($i + 1 -lt $args.Count) { $i++; $value = [string]$args[$i] }
            else { Fail "$name needs a value (27b, 27b-2.5, 9b, 4b or 2b)" 2 }
        }
    }
    switch ($key) {
        'h' { $Help = $true }
        'help' { $Help = $true }
        'model' { $Model = $value }
        'modelid' { $Model = $value }
        'no-mtp' { $NoMtp = $true }
        'nomtp' { $NoMtp = $true }
        'model-only' { $ModelOnly = $true }
        'modelonly' { $ModelOnly = $true }
        'check' { $CheckOnly = $true }
        'vulkan' { $Vulkan = '1' }
        'no-vulkan' { $Vulkan = '0' }
        'novulkan' { $Vulkan = '0' }
        default { Fail "unknown option: $tok" 2 }
    }
}
if ($Help) { Show-Usage; exit 0 }

$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { 'C:\openset-llm' }
$env:OPENSET_LLM_HOME = $Prefix
$Here = $PSScriptRoot
$ForkUrl = 'https://github.com/PrismML-Eng/llama.cpp'
$ForkSha = 'e3de715222b2667c54a267441159a5729f11155e'
$HF = if ($env:HF_ENDPOINT) { $env:HF_ENDPOINT.TrimEnd('/') } else { 'https://huggingface.co' }
$EngineDiskGb = 2

# ---------------------------------------------------------------- model choice
if (-not $Model) {
    $defaultFile = Join-Path $Prefix 'models\default'
    if (Test-Path -LiteralPath $defaultFile -PathType Leaf) {
        $Model = (Get-Content -LiteralPath $defaultFile -TotalCount 1).Trim()
        if (-not $Model) { $Model = '27b' }
    } else { $Model = '27b' }
}
switch ($Model) {
    '27b' {
        $Cfg = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-27B-gguf'; BaseFile = 'Ternary-Bonsai-2-27B-PTQ1_0.gguf'
                  BaseRev = 'main'; BaseSha = ''
                  MtpRepo = 'unsloth/Qwen3.8-27B-GGUF'; MtpFile = 'MTP/mtp-Qwen3.8-27B-Q4_0.gguf'; MtpRev = 'main'; MtpSha = ''
                  Head = 'graft'; Mdir = (Join-Path $Prefix 'models'); MinRamKb = 7600000; PeakGb = 13; RamText = '8 GB'
                  Why = 'The model alone is ~6 GB resident and the server needs close to 8 GB at its peak; below 8 GB it will be OOM-killed.' }
    }
    '27b-2.5' {
        $Cfg = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2.5-27B-GGUF'; BaseFile = 'Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf'
                  BaseRev = '28a7093cc25bc151cc2b284c5570f12ce343fdcf'; BaseSha = 'e0fc5f3d47b9c926d52677d303b19df356a2376614b3e1cb9973865fc04ca431'
                  MtpRepo = ''; MtpFile = ''; MtpRev = ''; MtpSha = ''
                  Head = 'infile'; Mdir = (Join-Path $Prefix 'models\27b-2.5'); MinRamKb = 7600000; PeakGb = 7; RamText = '8 GB'; Why = '' }
    }
    '9b' {
        $Cfg = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-9B-gguf'; BaseFile = 'Ternary-Bonsai-2-9B-PTQ1_0.gguf'
                  BaseRev = '82265ccc78ddaac4700286a35e9badcc32376dd9'; BaseSha = '3561df7ac7d26a71ffa991ac2db740b10841c3a350aa2676ccd3ff5d428b4e8b'
                  MtpRepo = 'prism-ml/Ternary-Bonsai-2-9B-gguf'; MtpFile = 'Ternary-Bonsai-2-9B-PQ2_0-MTP-Q8_0.gguf'
                  MtpRev = '82265ccc78ddaac4700286a35e9badcc32376dd9'; MtpSha = 'c79fcdfaf6b7bf47089b50dadcfd11f9ce7d3e96adf3bbefde7912e5ef69e22b'
                  Head = 'graft'; Mdir = (Join-Path $Prefix 'models\9b'); MinRamKb = 3500000; PeakGb = 7; RamText = '4 GB'
                  Why = 'The server holds about 2.5 GB with this model; it was not tested in less than a 3 GB memory limit.' }
    }
    '4b' {
        $Cfg = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-4B-gguf'; BaseFile = 'Ternary-Bonsai-2-4B-PTQ1_0.gguf'
                  BaseRev = '50ebba61be85e5be07e8083db468ace0fc1bac43'; BaseSha = '56711263ec9a9ffeaa74a3a0e58dece8127cf9268404746c721113ca76994d60'
                  MtpRepo = 'prism-ml/Ternary-Bonsai-2-4B-gguf'; MtpFile = 'Ternary-Bonsai-2-4B-PQ2_0-MTP-Q8_0.gguf'
                  MtpRev = '50ebba61be85e5be07e8083db468ace0fc1bac43'; MtpSha = '0acf517de1dc3d85c403a60df6b8b07a4878ac174f368d4390be98406a4d6c0d'
                  Head = 'graft'; Mdir = (Join-Path $Prefix 'models\4b'); MinRamKb = 3500000; PeakGb = 4; RamText = '4 GB'
                  Why = 'The server holds about 1.7 GB with this model; inside a 2 GB memory limit it ran, but slower.' }
    }
    '2b' {
        $Cfg = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-2B-gguf'; BaseFile = 'Ternary-Bonsai-2-2B-PTQ1_0.gguf'
                  BaseRev = 'a6032a5089ac27e96be3a80c7b42d1ad0bd89887'; BaseSha = '36061ad406df8a4903a6db005be350c50fabfaf717f9ef0acf4b76adcd9929fa'
                  MtpRepo = ''; MtpFile = ''; MtpRev = ''; MtpSha = ''
                  Head = 'none'; Mdir = (Join-Path $Prefix 'models\2b'); MinRamKb = 1800000; PeakGb = 1; RamText = '2 GB'
                  Why = 'The server holds about 0.6 GB with this model; it was not tested in less than a 2 GB memory limit.' }
    }
    default { Fail "unknown model: $Model (choose 27b, 27b-2.5, 9b, 4b or 2b)" 2 }
}
$ModelDir = $Cfg.Mdir
$MinDiskGb = [int]$Cfg.PeakGb + $EngineDiskGb

# ---------------------------------------------------------------- RAM / environment check
$cpuName = try { (Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -ErrorAction Stop).ProcessorNameString.Trim() } catch { $null }
if (-not $cpuName) { $cpuName = try { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim() } catch { $env:PROCESSOR_ARCHITECTURE } }
Say "CPU: $cpuName"
$fileName = 'AVX2 / FMA / F16C 256-bit kernels (native build)'
Say "Path: $fileName"
$memKb = 0
try {
    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
    $memKb = [long]((New-Object Microsoft.VisualBasic.Devices.ComputerInfo).TotalPhysicalMemory / 1024)
} catch {
    try { $memKb = [long]((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1024) } catch { $memKb = 0 }
}
if ($memKb -gt 0) { Say ("RAM: {0} MiB" -f [math]::Floor($memKb / 1024)) }
Say "Model: $Model"
if ($memKb -gt 0 -and $memKb -lt [long]$Cfg.MinRamKb) {
    $hint = ''
    $small = ''
    if ([int]$Cfg.MinRamKb -gt 3500000 -and $memKb -ge 3500000) { $small = '9b' }
    elseif ([int]$Cfg.MinRamKb -gt 1800000 -and $memKb -ge 1800000) { $small = '2b' }
    if ($small) { $hint = "`n       A smaller model runs on this machine: install.ps1 -Model $small" }
    Fail ("the {0} model needs a machine with at least {1} of RAM (found {2} MiB).`n       {3}{4}" -f $Model, $Cfg.RamText, [math]::Floor($memKb / 1024), $Cfg.Why, $hint)
}

# ---------------------------------------------------------------- Vulkan / toolchain discovery
$VulkanInfo = $null
$sdkCandidates = @()
if ($env:VULKAN_SDK) { $sdkCandidates += $env:VULKAN_SDK }
$sdkRoot = 'C:\VulkanSDK'
if (Test-Path -LiteralPath $sdkRoot -PathType Container) {
    $sdkCandidates += @(Get-ChildItem -LiteralPath $sdkRoot -Directory | Sort-Object Name -Descending | ForEach-Object { $_.FullName })
}
foreach ($sdk in $sdkCandidates) {
    $glslc = Join-Path $sdk 'Bin\glslc.exe'
    $vulkanH = Join-Path $sdk 'Include\vulkan\vulkan.h'
    $spirvH = Join-Path $sdk 'Include\spirv\unified1\spirv.hpp'
    if ((Test-Path -LiteralPath $glslc -PathType Leaf) -and (Test-Path -LiteralPath $vulkanH -PathType Leaf) -and (Test-Path -LiteralPath $spirvH -PathType Leaf)) {
        $VulkanInfo = @{ Sdk = $sdk; Glslc = $glslc }
        break
    }
}
$VulkanBuild = $false
if ($Vulkan -eq '0') { $VulkanBuild = $false }
elseif ($Vulkan -eq '1') {
    if (-not $VulkanInfo) { Fail 'Vulkan SDK not found: install the LunarG Vulkan SDK (or set VULKAN_SDK) so Bin\glslc.exe, Include\vulkan\vulkan.h and Include\spirv\unified1\spirv.hpp exist, or omit -Vulkan' }
    $VulkanBuild = $true
} elseif ($VulkanInfo) { $VulkanBuild = $true }
if ($CheckOnly) {
    if ($VulkanInfo) {
        Say ("GPU: Vulkan backend will be built ({0}); ./serve.ps1 -MemoryMode shared|vram plans {1}" -f $VulkanInfo.Sdk, 'VRAM')
    } else {
        Say 'GPU: no Vulkan SDK found; the engine will be CPU-only (install the LunarG Vulkan SDK and rerun to add Vulkan)'
    }
    $engine = Join-Path $Prefix 'bin\llama-server.exe'
    if (Test-Path -LiteralPath $engine -PathType Leaf) { Say "Engine: already present in $(Join-Path $Prefix 'bin')" }
    else { Say 'Engine: will be built/installed on the next install run' }
    exit 0
}

New-Item -ItemType Directory -Force -Path (Join-Path $Prefix 'bin'), (Join-Path $Prefix 'models'), $ModelDir | Out-Null

# ---------------------------------------------------------------- disk check
$existing = 0.0
foreach ($part in @('base.gguf', 'base.gguf.part', 'mtp-sidecar.gguf', 'mtp-sidecar.gguf.part')) {
    $p = Join-Path $ModelDir $part
    if (Test-Path -LiteralPath $p -PathType Leaf) { $existing += (Get-Item -LiteralPath $p).Length / 1GB }
}
if (Test-Path -LiteralPath (Join-Path $ModelDir 'model.gguf') -PathType Leaf) { $needGb = $EngineDiskGb }
else { $needGb = [math]::Max($EngineDiskGb, $MinDiskGb - [math]::Floor($existing)) }
$probe = $Prefix
while (-not (Test-Path -LiteralPath $probe) -and (Split-Path -Parent $probe)) { $probe = Split-Path -Parent $probe }
$freeGb = 0.0
try {
    $root = [IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $probe).Path)
    $freeGb = ([IO.DriveInfo]::new($root)).AvailableFreeSpace / 1GB
} catch { $freeGb = 9999.0 }
if ($freeGb -lt $needGb) {
    Fail ("need ~{0} GB free disk under {1} (found {2:N1} GB). Set OPENSET_LLM_HOME to put it elsewhere." -f $needGb, $Prefix, $freeGb)
}

# ---------------------------------------------------------------- engine cache / tools
function Get-EngineFingerprint {
    $sha = [Security.Cryptography.SHA256]::Create()
    $ms = New-Object IO.MemoryStream
    try {
        $prefixBytes = [Text.Encoding]::UTF8.GetBytes("$ForkSha`nvulkan=$([int]$script:EngineVulkanBuild)`n")
        $ms.Write($prefixBytes, 0, $prefixBytes.Length)
        $files = @()
        $files += Get-Item -LiteralPath $PSCommandPath
        $apply = Join-Path $Here 'scripts\apply_patches.py'
        if (Test-Path -LiteralPath $apply) { $files += Get-Item -LiteralPath $apply }
        $files += @(Get-ChildItem -LiteralPath (Join-Path $Here 'patches') -Filter '*.patch' -File | Sort-Object Name)
        $files += @(Get-ChildItem -LiteralPath (Join-Path $Here 'kernels') -File | Sort-Object Name)
        foreach ($f in $files) {
            $nameBytes = [Text.Encoding]::UTF8.GetBytes($f.Name + "`n")
            $ms.Write($nameBytes, 0, $nameBytes.Length)
            $bytes = [IO.File]::ReadAllBytes($f.FullName)
            $bytes = [Text.Encoding]::UTF8.GetBytes([Text.Encoding]::UTF8.GetString($bytes).Replace("`r", ''))
            $ms.Write($bytes, 0, $bytes.Length)
        }
        $ms.Position = 0
        return ([BitConverter]::ToString($sha.ComputeHash($ms)) -replace '-', '').ToLowerInvariant()
    } finally { $ms.Dispose(); $sha.Dispose() }
}
$RequiredRuntimeDlls = @('libc++.dll', 'libomp.dll', 'libunwind.dll')
function Test-RuntimeDlls([string]$dir) {
    foreach ($dllName in $RequiredRuntimeDlls) {
        if (-not (Test-Path -LiteralPath (Join-Path $dir $dllName) -PathType Leaf)) { return $false }
    }
    return $true
}
$script:EngineVulkanBuild = $VulkanBuild
$Stamp = "$ForkSha portable=0 vulkan=$([int]$VulkanBuild) $(Get-EngineFingerprint)"
$EnginePath = Join-Path $Prefix 'bin\llama-server.exe'
$NeedBuild = $false
if (-not $ModelOnly) {
    $stampFile = Join-Path $Prefix 'bin\.stamp'
    $cached = $false
    if ((Test-Path -LiteralPath $EnginePath -PathType Leaf) -and (Test-Path -LiteralPath $stampFile -PathType Leaf) -and (Test-RuntimeDlls (Join-Path $Prefix 'bin'))) {
        $cached = ((Get-Content -LiteralPath $stampFile -TotalCount 1).Trim() -eq $Stamp)
    }
    if ($cached) { Say 'Engine already built for this source; skipping the build' }
    else { $NeedBuild = $true }
}

# ---------------------------------------------------------------- tools
function Find-Tool([string]$name) {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}
$CurlExe = Find-Tool 'curl.exe'
$PythonExe = Find-Tool 'python.exe'
if (-not $CurlExe) { Fail 'missing curl.exe (Windows 10 1803+ includes it; install curl and rerun)' }
if (-not $PythonExe) {
    $venvPy = Join-Path $Prefix 'venv\Scripts\python.exe'
    if (Test-Path -LiteralPath $venvPy -PathType Leaf) { $PythonExe = $venvPy }
}
if (-not $PythonExe) { Fail 'missing python.exe; install Python 3 (or make a venv under the prefix) and rerun' }
$GitExe = Find-Tool 'git.exe'
$CmakeExe = Find-Tool 'cmake.exe'
$NinjaExe = Find-Tool 'ninja.exe'
if ($NeedBuild) {
    if (-not $GitExe) { Fail 'missing git.exe; install Git for Windows (or add git to PATH) and rerun' }
    if (-not $CmakeExe) { Fail 'missing cmake.exe; install CMake (winget install Kitware.CMake) and rerun' }
    if (-not $NinjaExe) { Fail 'missing ninja.exe; install Ninja (winget install Ninja-build.Ninja) and rerun' }
}

# ---------------------------------------------------------------- engine source + build
$Src = Join-Path $Prefix 'src\llama.cpp'
if (-not (Test-Path -LiteralPath (Join-Path $Src '.git'))) {
    $alt = Join-Path $Prefix 'src\prism-llama'
    if (Test-Path -LiteralPath (Join-Path $alt '.git')) { $Src = $alt }
}

function Find-Toolchain {
    $candidates = @()
    if ($env:OPENSET_LLM_TOOLCHAIN) { $candidates += $env:OPENSET_LLM_TOOLCHAIN }
    $toolRoot = Join-Path $Prefix 'toolchain'
    if (Test-Path -LiteralPath $toolRoot -PathType Container) {
        $candidates += @(Get-ChildItem -LiteralPath $toolRoot -Directory | Sort-Object Name -Descending | ForEach-Object { $_.FullName })
    }
    foreach ($dir in $candidates) {
        $cli = Join-Path $dir 'bin\clang.exe'
        $clipp = Join-Path $dir 'bin\clang++.exe'
        if (-not (Test-Path -LiteralPath $cli)) { $cli = Join-Path $dir 'clang.exe'; $clipp = Join-Path $dir 'clang++.exe' }
        if ((Test-Path -LiteralPath $cli -PathType Leaf) -and (Test-Path -LiteralPath $clipp -PathType Leaf)) {
            return @{ Bin = (Split-Path -Parent $cli); Clang = $cli; ClangPP = $clipp }
        }
    }
    $cli = Find-Tool 'clang.exe'
    $clipp = Find-Tool 'clang++.exe'
    if ($cli -and $clipp) { return @{ Bin = (Split-Path -Parent $cli); Clang = $cli; ClangPP = $clipp } }
    return $null
}

if ($NeedBuild) {
    $Toolchain = Find-Toolchain
    if (-not $Toolchain) {
        $tcVersion = '20261215'
        $tcName = "llvm-mingw-$tcVersion-ucrt-x86_64"
        $tcUrl = if ($env:OPENSET_LLM_TOOLCHAIN_URL) { $env:OPENSET_LLM_TOOLCHAIN_URL } else { "https://github.com/mstorsjo/llvm-mingw/releases/download/$tcVersion/$tcName.zip" }
        $tcRoot = Join-Path $Prefix 'toolchain'
        New-Item -ItemType Directory -Force -Path $tcRoot | Out-Null
        $zip = Join-Path $tcRoot "$tcName.zip"
        Say "Downloading the llvm-mingw toolchain ($tcVersion)"
        & $CurlExe -fL --retry 3 -o $zip $tcUrl
        if ($LASTEXITCODE -ne 0) { Fail "could not download $tcUrl; install it manually with -D... and set OPENSET_LLM_TOOLCHAIN to its folder" }
        Expand-Archive -LiteralPath $zip -DestinationPath $tcRoot -Force
        Remove-Item -LiteralPath $zip -Force
        $Toolchain = Find-Toolchain
        if (-not $Toolchain) { Fail "downloaded toolchain has no bin\clang.exe and bin\clang++.exe under $tcRoot" }
    }
    $PathBeforeBuild = $env:PATH
    $env:PATH = "$($Toolchain.Bin);$env:PATH"
    if ($VulkanInfo) {
        $env:PATH = "$(Join-Path $VulkanInfo.Sdk 'Bin');$env:PATH"
        $env:VULKAN_SDK = $VulkanInfo.Sdk
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Src '.git'))) {
        Say "Cloning PrismML llama.cpp @ $($ForkSha.Substring(0, 7))"
        $cloned = $false
        for ($try = 1; $try -le 3; $try++) {
            if (Test-Path -LiteralPath $Src) { Remove-Item -LiteralPath $Src -Recurse -Force }
            & $GitExe clone -q $ForkUrl $Src
            if ($LASTEXITCODE -eq 0) { $cloned = $true; break }
            if ($try -lt 3) { Start-Sleep -Seconds 5 }
        }
        if (-not $cloned) { Fail "could not clone $ForkUrl after 3 tries; check the network and run this again" }
    }
    & $GitExe -C $Src checkout -q $ForkSha
    if ($LASTEXITCODE -ne 0) { Fail "could not check out $ForkSha in $Src" }
    Say 'Applying kernels and patches'
    & $PythonExe "$Here\scripts\apply_patches.py" $Src
    if ($LASTEXITCODE -ne 0) { Fail 'applying kernels/patches failed' }

    $buildSuffix = if ($VulkanBuild) { 'vulkan' } else { 'cpu' }
    $BuildDir = Join-Path $Src $(if ($VulkanBuild) { 'build-vulkan' } else { 'build' })
    $logDir = Join-Path $Prefix 'logs'
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $log = Join-Path $logDir "build-$buildSuffix.log"
    $jobs = [Math]::Max(1, [Environment]::ProcessorCount)
    Say "Building for this CPU (-march=native), jobs=$jobs, log=$log"
    if ($VulkanBuild) { Say 'Backend: Vulkan GPU + CPU (serve.ps1 picks ram, shared or vram at run time)' }

    $common = @('-S', $Src, '-B', $BuildDir, '-G', 'Ninja',
        '-DCMAKE_BUILD_TYPE=Release',
        "-DCMAKE_C_COMPILER=$($Toolchain.Clang)", "-DCMAKE_CXX_COMPILER=$($Toolchain.ClangPP)",
        '-DCMAKE_C_FLAGS=-D_WIN32_WINNT=0x0A00', '-DCMAKE_CXX_FLAGS=-D_WIN32_WINNT=0x0A00',
        '-DLLAMA_CURL=OFF', '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF',
        '-DLLAMA_BUILD_UI=OFF', '-DLLAMA_USE_PREBUILT_UI=OFF',
        '-DGGML_NATIVE=ON', '-DBUILD_SHARED_LIBS=OFF')
    if ($VulkanBuild) {
        $common += '-DGGML_VULKAN=ON'
        $common += "-DVulkan_GLSLC_EXECUTABLE=$($VulkanInfo.Glslc)"
        $common += "-DCMAKE_PREFIX_PATH=$($VulkanInfo.Sdk)"
        $spirvDir = Join-Path $VulkanInfo.Sdk 'Lib\cmake\SPIRV-Headers'
        if (Test-Path -LiteralPath $spirvDir) { $common += "-DSPIRV-Headers_DIR=$spirvDir" }
    }
    $code = Invoke-Logged $CmakeExe $common $log
    if ($code -ne 0) {
        Get-Content -LiteralPath $log -Tail 20 | ForEach-Object { [Console]::Error.WriteLine($_) }
        Fail "cmake configure failed (log: $log)"
    }
    $code = Invoke-Logged $CmakeExe @('--build', $BuildDir, '-j', "$jobs") $log -Append
    if ($code -ne 0) {
        Get-Content -LiteralPath $log -Tail 30 | ForEach-Object { [Console]::Error.WriteLine($_) }
        Fail "build failed (log: $log). If the Vulkan toolchain is the problem, rerun with -NoVulkan."
    }

    $builtBin = Join-Path $BuildDir 'bin'
    $serverBuilt = Join-Path $builtBin 'llama-server.exe'
    if (-not (Test-Path -LiteralPath $serverBuilt -PathType Leaf)) { Fail "build finished without $serverBuilt" }
    $stage = Join-Path $Prefix ('.bin.' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    try {
        Copy-Item -LiteralPath $serverBuilt -Destination $stage
        foreach ($name in @('llama-bench.exe', 'llama-cli.exe')) {
            $artifact = Join-Path $builtBin $name
            if (Test-Path -LiteralPath $artifact -PathType Leaf) { Copy-Item -LiteralPath $artifact -Destination $stage }
        }
        Get-ChildItem -LiteralPath $builtBin -Filter '*.dll' -File | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $stage }
        foreach ($dllName in $RequiredRuntimeDlls) {
            $stageDll = Join-Path $stage $dllName
            if (-not (Test-Path -LiteralPath $stageDll -PathType Leaf)) {
                $toolchainDll = Join-Path $Toolchain.Bin $dllName
                if (-not (Test-Path -LiteralPath $toolchainDll -PathType Leaf)) { Fail "the build did not produce $dllName and it is not in $($Toolchain.Bin)" }
                Copy-Item -LiteralPath $toolchainDll -Destination $stage
            }
        }
        $env:PATH = $PathBeforeBuild
        [IO.File]::WriteAllText((Join-Path $stage '.stamp'), "$Stamp`n", (New-Object Text.UTF8Encoding($false)))
        $code = Invoke-Logged (Join-Path $stage 'llama-server.exe') @('--version') $log -Append
        if ($code -ne 0) { Fail "the built engine cannot start (log: $log); keeping the previous engine" }
        $binDir = Join-Path $Prefix 'bin'
        $previous = Join-Path $Prefix 'bin.previous'
        if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
        if (Test-Path -LiteralPath $binDir) { Move-Item -LiteralPath $binDir -Destination $previous }
        try { Move-Item -LiteralPath $stage -Destination $binDir }
        catch {
            if ((Test-Path -LiteralPath $previous) -and -not (Test-Path -LiteralPath $binDir)) { Move-Item -LiteralPath $previous -Destination $binDir }
            throw
        }
        if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}
$EnginePath = Join-Path $Prefix 'bin\llama-server.exe'
$BinDir = Join-Path $Prefix 'bin'
if (-not (Test-Path -LiteralPath $EnginePath -PathType Leaf)) { Fail "no llama-server.exe in $BinDir" }
if (-not (Test-RuntimeDlls $BinDir)) { Fail "the engine in $BinDir is missing libc++.dll, libomp.dll or libunwind.dll; rerun install.ps1 to rebuild it" }

# ---------------------------------------------------------------- model
$Mtp = -not $NoMtp
$WantModel = Join-Path $ModelDir 'model.gguf'
$Graft = $Mtp -and ($Cfg.Head -eq 'graft') -and (-not (Test-Path -LiteralPath $WantModel -PathType Leaf))

function Get-GgufFile([string]$repo, [string]$file, [string]$dest, [string]$rev, [string]$sha) {
    if (Test-Path -LiteralPath $dest -PathType Leaf) { return }
    Say "Downloading $repo/$file"
    $url = "$HF/$repo/resolve/$rev/$file"
    $part = "$dest.part"
    $curlArgs = @('-fL', '--retry', '5', '-C', '-', '-o', $part)
    if ($env:HF_TOKEN) { $curlArgs += @('-H', "Authorization: Bearer $($env:HF_TOKEN)") }
    $curlArgs += $url
    & $CurlExe @curlArgs
    $code = $LASTEXITCODE
    if ($code -eq 33) {
        Say "The server does not support resuming $file; restarting the download"
        $curlArgs = @('-fL', '--retry', '5', '-o', $part)
        if ($env:HF_TOKEN) { $curlArgs += @('-H', "Authorization: Bearer $($env:HF_TOKEN)") }
        $curlArgs += $url
        & $CurlExe @curlArgs
        $code = $LASTEXITCODE
    }
    if ($code -ne 0) { Fail "the download of $file failed; run install.ps1 again to resume it" }
    $magic = ''
    $fs = [IO.File]::OpenRead($part)
    try {
        $buf = New-Object byte[] 4
        $n = $fs.Read($buf, 0, 4)
        if ($n -eq 4) { $magic = [Text.Encoding]::ASCII.GetString($buf) }
    } finally { $fs.Dispose() }
    if ($magic -ne 'GGUF') {
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        Fail "$file is not a GGUF model file: the download from $url did not start with a model header. The partial download was removed; run install.ps1 again to fetch it."
    }
    if ($sha) {
        $got = (Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($got -ne $sha.ToLowerInvariant()) {
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
            Fail "$file does not match its published checksum (expected $sha, got $got). The download was removed; run install.ps1 again to fetch it."
        }
    }
    Move-Item -LiteralPath $part -Destination $dest -Force
}

$GgufPy = Join-Path $Src 'gguf-py'
$GgufTemp = $null
if ($Graft) {
    $graftPython = $PythonExe
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $graftPython -I -c 'import numpy, yaml' 2>$null
    $importCode = $LASTEXITCODE
    $ErrorActionPreference = $oldEap
    if ($importCode -ne 0) {
        Say 'Setting up a Python venv with numpy + pyyaml (to attach the multi-token-prediction head)'
        $venv = Join-Path $Prefix 'venv'
        $vpy = Join-Path $venv 'Scripts\python.exe'
        if (-not (Test-Path -LiteralPath $vpy -PathType Leaf)) {
            & $PythonExe -m venv $venv
            if ($LASTEXITCODE -ne 0) { Fail 'could not create a Python venv for numpy + pyyaml; install them or rerun with -NoMtp' }
        }
        & $vpy -m pip install -q numpy pyyaml
        if ($LASTEXITCODE -ne 0) { Fail 'could not install numpy + pyyaml; install them or rerun with -NoMtp' }
        $graftPython = $vpy
    }
    if (-not (Test-Path -LiteralPath $GgufPy -PathType Container)) {
        if (-not $GitExe) { Fail 'git is needed to fetch gguf-py for the MTP graft (or rerun with -NoMtp / install the engine first)' }
        $ggufSrc = Join-Path $Prefix 'gguf-src'
        if (-not (Test-Path -LiteralPath (Join-Path $ggufSrc '.git'))) {
            & $GitExe init -q $ggufSrc
            if ($LASTEXITCODE -ne 0) { Fail 'could not initialize gguf-py checkout' }
            & $GitExe -C $ggufSrc fetch -q --depth 1 $ForkUrl $ForkSha
            if ($LASTEXITCODE -ne 0) { Fail 'could not fetch gguf-py from the fork (needs git and network)' }
            & $GitExe -C $ggufSrc checkout -q FETCH_HEAD
            if ($LASTEXITCODE -ne 0) { Fail 'could not check out gguf-py' }
        }
        $GgufPy = Join-Path $ggufSrc 'gguf-py'
        $GgufTemp = $ggufSrc
    }
}

if (-not (Test-Path -LiteralPath $WantModel -PathType Leaf)) {
    Get-GgufFile $Cfg.BaseRepo $Cfg.BaseFile (Join-Path $ModelDir 'base.gguf') $Cfg.BaseRev $Cfg.BaseSha
    $basePath = Join-Path $ModelDir 'base.gguf'
    $noMtpPath = Join-Path $ModelDir 'no-mtp'
    if ($Mtp -and $Cfg.Head -eq 'infile') {
        Move-Item -LiteralPath $basePath -Destination $WantModel -Force
        Remove-Item -LiteralPath $noMtpPath -Force -ErrorAction SilentlyContinue
    } elseif ($Mtp -and $Cfg.Head -eq 'graft') {
        $sidecar = Join-Path $ModelDir 'mtp-sidecar.gguf'
        Get-GgufFile $Cfg.MtpRepo $Cfg.MtpFile $sidecar $Cfg.MtpRev $Cfg.MtpSha
        Say 'Attaching the multi-token-prediction (MTP) head to the model (for speculative decoding)'
        $partOut = "$WantModel.part"
        & $graftPython -I "$Here\scripts\graft_mtp.py" --gguf-py $GgufPy $basePath $sidecar $partOut
        if ($LASTEXITCODE -ne 0) { Fail 'grafting the MTP head failed; base and sidecar files were kept for another try' }
        Move-Item -LiteralPath $partOut -Destination $WantModel -Force
        Remove-Item -LiteralPath $basePath, $sidecar, $noMtpPath -Force -ErrorAction SilentlyContinue
    } else {
        Move-Item -LiteralPath $basePath -Destination $WantModel -Force
        [IO.File]::WriteAllText($noMtpPath, '', (New-Object Text.UTF8Encoding($false)))
    }
}
if ($GgufTemp -and (Test-Path -LiteralPath $GgufTemp)) { Remove-Item -LiteralPath $GgufTemp -Recurse -Force }

# Last, once the model is complete: record it as the one serve.ps1 starts.
$defaultPath = Join-Path $Prefix 'models\default'
$defaultPart = "$defaultPath.part"
[IO.File]::WriteAllText($defaultPart, "$Model`n", (New-Object Text.UTF8Encoding($false)))
Move-Item -LiteralPath $defaultPart -Destination $defaultPath -Force
$modelSize = '{0:N1} GB' -f ((Get-Item -LiteralPath $WantModel).Length / 1GB)
Say "Done. $modelSize model ($Model) in $ModelDir"
[Console]::Out.WriteLine("Start it:           powershell -ExecutionPolicy Bypass -File `"$Here\start.ps1`"")
[Console]::Out.WriteLine("Then chat:          open http://127.0.0.1:8080 in a browser   (API for code: http://127.0.0.1:8080/v1)")

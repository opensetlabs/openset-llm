# build-win.ps1: build the openset-llm engine for Windows (llvm-mingw / clang).
#
# Applies the openset-llm patches to the PrismML llama.cpp fork (pinned commit) and
# builds llama-server on Windows. Requires:
#   - llvm-mingw (clang + winpthreads) on PATH or via $MinGW
#   - CMake (>= 3.16) and Ninja
#   - git (to apply the patches)
#
# The kernel changes for Windows (SRWLOCK mutex shim, _aligned_malloc) are in
# kernels/ and are applied to the fork's ggml-cpu sources by the patch flow.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File scripts\build-win.ps1
#
# Output: build\bin\llama-server.exe (and llama-bench, llama-cli)
param(
    [string]$ForkDir = "$PSScriptRoot\..\prism-llama",
    [string]$OpensetDir = "$PSScriptRoot\..",
    [string]$MinGW = ""
)

$ErrorActionPreference = "Stop"
if ($MinGW) {
    $Clang   = Join-Path $MinGW "bin\clang.exe"
    $ClangPP = Join-Path $MinGW "bin\clang++.exe"
} else {
    $Clang   = (Get-Command clang.exe -ErrorAction SilentlyContinue).Source
    $ClangPP = (Get-Command clang++.exe -ErrorAction SilentlyContinue).Source
    if (-not $Clang -or -not $ClangPP) { throw "clang.exe/clang++.exe not found on PATH; pass -MinGW <toolchain root>" }
}

Write-Host "==> 1/3 copy kernels to ggml-cpu"
$dst = Join-Path $ForkDir "ggml\src\ggml-cpu"
if (-not (Test-Path $dst)) { throw "ggml-cpu dir not found in $ForkDir" }
Copy-Item (Join-Path $OpensetDir "kernels\*") $dst -Force

Write-Host "==> 2/3 apply patches"
$patchDir = Join-Path $OpensetDir "patches"
Push-Location $ForkDir
try {
    $alreadyPatched = Select-String -Path (Join-Path $ForkDir "ggml\src\ggml-cpu\ggml-cpu.c") -Pattern 'ptq1f_mul_mat\(params, dst\)' -Quiet
    if ($alreadyPatched) {
        Write-Host "  patches already applied, skipping"
    } else {
        foreach ($p in (Get-ChildItem "$patchDir\0*.patch" | Sort-Object Name)) {
            Write-Host "  applying $(Split-Path $p.Name -Leaf)"
            git apply $p.FullName
            if ($LASTEXITCODE -ne 0) { throw "git apply failed for $($p.Name)" }
        }
    }
} finally { Pop-Location }

Write-Host "==> 3/3 cmake configure + build"
$buildDir = Join-Path $ForkDir "build"
if (Test-Path $buildDir) { Remove-Item $buildDir -Recurse -Force }
$cmake = (Get-Command cmake).Source
# _WIN32_WINNT=0x0A00 (Windows 10) is required by cpp-httplib (used by llama-server).
$configureArgs = @(
    "-S", $ForkDir, "-B", $buildDir,
    "-G", "Ninja",
    "-DCMAKE_C_COMPILER=$Clang",
    "-DCMAKE_CXX_COMPILER=$ClangPP",
    "-DCMAKE_BUILD_TYPE=Release",
    "-DLLAMA_CURL=OFF",
    "-DLLAMA_BUILD_TESTS=OFF",
    "-DLLAMA_BUILD_EXAMPLES=OFF",
    "-DGGML_NATIVE=ON",
    "-DBUILD_SHARED_LIBS=OFF",
    "-DCMAKE_C_FLAGS=-D_WIN32_WINNT=0x0A00",
    "-DCMAKE_CXX_FLAGS=-D_WIN32_WINNT=0x0A00"
)
& $cmake @configureArgs
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }
& $cmake --build $buildDir -j 14
if ($LASTEXITCODE -ne 0) { throw "build failed" }
Write-Host "==> DONE: $(Join-Path $buildDir 'bin\llama-server.exe')"

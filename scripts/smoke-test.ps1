# smoke-test.ps1: quick 3-check verification of a running openset-llm server (/health, /v1/models, /v1/chat/completions).
#
#   powershell -ExecutionPolicy Bypass -File .\scripts\smoke-test.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\smoke-test.ps1 -BaseUrl http://127.0.0.1:9000
param(
    [Parameter(Position = 0)][string]$BaseUrl = 'http://127.0.0.1:8080',
    [Alias('h')][switch]$Help
)
$ErrorActionPreference = 'Stop'

function Show-Usage {
    $lines = Get-Content -LiteralPath $PSCommandPath
    for ($i = 0; $i -lt $lines.Count -and $lines[$i].StartsWith('#'); $i++) {
        [Console]::Out.WriteLine(($lines[$i] -replace '^# ?', ''))
    }
}
if ($Help) { Show-Usage; exit 0 }
$BaseUrl = $BaseUrl.TrimEnd('/')

Write-Output "==> 1/3 Checking $BaseUrl/health"
$health = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/health" -TimeoutSec 10
if ($health.StatusCode -ne 200) { throw "unexpected status from /health: $($health.StatusCode)" }
Write-Output '    OK'

Write-Output "==> 2/3 Checking $BaseUrl/v1/models"
$models = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/v1/models" -TimeoutSec 10
if ($models.Content -notmatch '"data"') { throw "unexpected response from /v1/models: $($models.Content)" }
Write-Output '    OK'

Write-Output "==> 3/3 Running short completion on $BaseUrl/v1/chat/completions"
$body = '{"model":"openset-llm","max_tokens":16,"temperature":0,"messages":[{"role":"user","content":"Reply with the single word: ready"}]}'
$sw = [Diagnostics.Stopwatch]::StartNew()
$completion = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/v1/chat/completions" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 120
$sw.Stop()
if ($completion.StatusCode -ne 200 -or $completion.Content -notmatch '"choices"') {
    throw "unexpected response: $($completion.Content)"
}
Write-Output ("    OK ({0} ms)" -f [long]$sw.ElapsedMilliseconds)
Write-Output "All smoke checks passed for $BaseUrl"

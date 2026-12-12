$ErrorActionPreference = 'Stop'
$tool = Join-Path $PSScriptRoot '../Measure-Window.ps1'
$exe = Join-Path $PSHOME 'pwsh.exe'
$file = Join-Path $PSScriptRoot 'fixture.ps1'
$out = Join-Path $env:RUNNER_TEMP 'window-test.json'
$result = & $tool -Executable $exe -Arguments @('-NoProfile','-WindowStyle','Hidden','-File',$file) -Samples 2 -SettleSeconds 1 -Output $out
$data = Get-Content -Raw -LiteralPath $out | ConvertFrom-Json
if ($data.SampleCount -ne 2 -or $data.Samples.Count -ne 2) { throw 'Invalid sample count' }
if ($null -ne $data.ResponsiveWindowMs.P95) { throw 'P95 on too few samples' }
if ($data.WorkingSetBytes.Median -le 0 -or $data.PrivateBytes.Median -le 0) { throw 'No memory values' }
if ($data.Sha256 -ne (Get-FileHash -LiteralPath $exe).Hash) { throw 'Invalid binary identity' }
$median = ($data.Samples[0].ResponsiveWindowMs + $data.Samples[1].ResponsiveWindowMs) / 2
if ([math]::Abs($data.ResponsiveWindowMs.Median - $median) -gt .01) { throw 'Wrong median' }
if ((Get-Content -Raw -LiteralPath $out).Contains($file)) { throw 'Arguments were logged' }
$blocked = $false
try { & $tool -Executable $exe -Output $out }
catch { $blocked = $_.Exception.Message -like 'Output already exists*' }
if (!$blocked) { throw 'Overwrite should be blocked' }
$earlyExit = $false
try { & $tool -Executable $exe -Arguments @('-NoProfile','-Command','exit 3') -Samples 1 -Output "$out.failed" }
catch { $earlyExit = $true }
if (!$earlyExit -or (Test-Path -LiteralPath "$out.failed")) { throw 'Early exit should not create a result' }

# Recompute the published summaries from the samples, independently of the collector.
foreach ($app in 'path','pack') {
    $record = Get-Content -Raw (Join-Path $PSScriptRoot "../results/2026-12-12/$app.json") | ConvertFrom-Json
    if ($record.SampleCount -ne 20 -or $record.Samples.Count -ne 20) { throw "Incomplete series: $app" }
    if ($record.Executable -ne "$app.exe" -or $record.Sha256 -notmatch '^[0-9A-F]{64}$') { throw "Wrong executable: $app" }
    foreach ($metric in 'ResponsiveWindowMs','WorkingSetBytes','PrivateBytes') {
        $sorted = @($record.Samples | ForEach-Object { $_.$metric } | Sort-Object)
        $middle = ($sorted[9] + $sorted[10]) / 2
        if ($sorted[0] -le 0 -or [math]::Abs($middle - $record.$metric.Median) -gt .006 -or $sorted[18] -ne $record.$metric.P95) {
            throw "Summary mismatch for $metric in $app"
        }
    }
}

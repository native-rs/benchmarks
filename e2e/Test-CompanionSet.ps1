#Requires -Version 7.3
param([Parameter(Mandatory)][string]$Manifest,[Parameter(Mandatory)][string]$Cache,
      [Parameter(Mandatory)][string]$BridgeCheckout,[Parameter(Mandatory)][string]$Evidence)
$ErrorActionPreference='Stop'
# Owned integration fixture. Never place self-hosted machines behind this gate.
if(!$IsWindows -or !$env:RUNNER_TEMP -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
   $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or ![Environment]::UserInteractive) {
    throw 'Only an interactive, disposable hosted runner in native-rs/benchmarks is supported.'
}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){
    throw 'Server x64 CI only; use the separate Windows 11 acceptance checklist.'
}
$m=Get-Content -LiteralPath $Manifest -Raw | ConvertFrom-Json
$cachePath=(Resolve-Path -LiteralPath $Cache).Path
$bridge=(Resolve-Path -LiteralPath $BridgeCheckout).Path
$e=(New-Item -ItemType Directory -Path $Evidence -ErrorAction Stop).FullName
$expected='80cc2c43728a94cc52830760ac437de21b75ff17'
$actual=& git -C $bridge rev-parse HEAD
if($LASTEXITCODE -ne 0 -or $actual -cne $expected -or $actual -cne $m.pins.bridge){throw 'Wrong Bridge source'}
# Do not silently use the fixed historical Peek/Find/Disk workload for a candidate set.
if($m.kind -cne 'published-baseline-not-candidate'){throw 'Update product-specific E2E expectations for the candidate first.'}
foreach($n in 'find','disk','peek','path','shell','hub','native-host'){
    if(Get-Process -Name $n -ErrorAction SilentlyContinue){throw "Existing process: $n"}
    if(Test-Path (Join-Path $env:LOCALAPPDATA "native/components/native.$n.path")){throw "Existing registration: $n"}
}
$local=$env:LOCALAPPDATA; $programs=[Environment]::GetFolderPath('Programs')
$registry=@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKCU:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
function Rows([string]$n) {
    foreach($r in $registry) {
        if(!(Test-Path -LiteralPath $r)){continue}
        foreach($k in Get-ChildItem -LiteralPath $r) {
            if($k.PSChildName -match "^native[.]$n([.]|$)" -or [string]$k.GetValue('DisplayName') -match "^(native[. ]+)?$n( Preview)?$"){
                [pscustomobject]@{path=$k.Name;version=$k.GetValue('DisplayVersion');install=$k.GetValue('InstallLocation')}
            }
        }
    }
}
function StockRouteSnapshot {
    $values=[ordered]@{}
    foreach($pair in @(
        ('HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon','Shell'),
        ('HKLM:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon','Shell'),
        ('HKCU:\Software\Classes\Folder\shell\open\command',''),
        ('HKCU:\Software\Classes\Folder\shell\explore\command',''),
        ('HKCU:\Software\Classes\.zip',''),
        ('HKCU:\Software\Policies\Microsoft\TabletPC','DisableSnippingTool')
    )){
        $k=Get-Item -LiteralPath $pair[0] -ErrorAction SilentlyContinue
        $values[($pair -join '/')]=if($null -eq $k){'absent-key'}elseif($k.GetValueNames() -notcontains $pair[1]){'absent-value'}else{ 'value:'+ $k.GetValue($pair[1],$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    }
    return ($values|ConvertTo-Json -Compress)
}
function Setup([string]$path){
    $p=Start-Process -FilePath $path -ArgumentList '/silent' -PassThru
    try { if(!$p.WaitForExit(90000)){ $p.Kill(); throw "Setup timeout: $([IO.Path]::GetFileName($path))" }; if($p.ExitCode){throw "Setup failed $($p.ExitCode)"} } finally{$p.Dispose()}
}
$payloads=@{'find'='7268112b04f0cc4912069f06ce5ad3283255219cbc1a6c9ae6d587ed1be0f0f0';'disk'='6e0b2c169d3979892cf1c25ac6417adab7b2f39f1bfd6d809c47fe00f3602600'}
function Verify-App([string]$n){
    $a=@($m.packages|Where-Object {$_.component -ceq $n -and $_.mode -ceq 'primary'})
    if($a.Count -ne 1 -or $a[0].version -cne '0.1.2'){throw "Unexpected version $n"}
    $dir=Join-Path $local "Programs/native/apps/$n"; $exe=Join-Path $dir "$n.exe"
    $rows=@(Rows $n)
    if($rows.Count -ne 1 -or $rows[0].version -cne $a[0].version -or
        (!$rows[0].install) -or [IO.Path]::GetFullPath($rows[0].install).TrimEnd('\','/') -ine [IO.Path]::GetFullPath($dir).TrimEnd('\','/') -or
        (Get-Item $exe).VersionInfo.ProductVersion -cne $a[0].version -or
        (Get-FileHash $exe).Hash -ine $payloads[$n]){throw "Wrong, missing, or duplicate installation: $n"}
    $title=[Globalization.CultureInfo]::InvariantCulture.TextInfo.ToTitleCase($n)
    $lnk=Join-Path $programs "native./$title Preview.lnk"
    if(!(Test-Path -LiteralPath $lnk) -or (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath -ine [IO.Path]::GetFullPath($exe)){throw "Shortcut mismatch: $n"}
}
$before=StockRouteSnapshot
$receipt=[ordered]@{host='Windows Server x64';build=$os.BuildNumber;win11_tested=$false;shell_installed=$false;
  bridge=$actual;fixture_kind=$m.kind;result='incomplete';events=@();claims=@('historical published three-companion co-install','reference policy fallback only')}
try {
    foreach($n in 'find','disk','peek'){if(@(Rows $n).Count -or (Test-Path (Join-Path $local "Programs/native/apps/$n"))){throw "Preexisting $n"}}
    foreach($n in 'find','disk'){
        $a=@($m.packages|Where-Object {$_.component -ceq $n -and $_.mode -ceq 'primary'})[0]
        if($null -eq $a -or $a.asset -cnotmatch '^(Find|Disk)-Preview-Setup-0[.]1[.]2-x64[.]exe$'){throw "Unrecognized companion $n"}
        $f=Join-Path $cachePath $a.asset
        if((Get-Item $f).Length -ne $a.size -or (Get-FileHash $f).Hash -ine $a.sha){throw "$n installer mismatch"}
        Setup $f; Verify-App $n; $receipt.events+="installed:$n"
    }
    $env:PEEK_TEST_VERSION='0.1.2'; Push-Location $bridge
    try {
        # Existing immutable provider gate re-downloads byte-checked official Peek by itself.
        & './qa/released-provider/gate.ps1'
    } finally {Pop-Location}
    $dir=Join-Path $env:RUNNER_TEMP 'bridge-view-evidence'
    $p=Get-Content -LiteralPath (Join-Path $dir 'result.json') -Raw|ConvertFrom-Json
    $pa=@($m.packages | Where-Object {$_.component -ceq 'peek' -and $_.mode -ceq 'primary'})
    if($pa.Count -ne 1 -or $p.installer -cne $pa[0].sha -or $p.release -cne $pa[0].tag){throw 'Provider receipt belongs to a different package'}
    foreach($phase in 'end-to-end','explicit-off','pre-launch-sharing-refusal','known-pre-launch-refusal','provider-uninstalled'){
        if(@($p.checks|Where-Object phase -ceq $phase).Count -ne 1){throw "Missing or ambiguous $phase"}
    }
    $end=@($p.checks|Where-Object phase -ceq 'end-to-end')[0]
    if($end.result -cne 'PASS' -or !$end.file_preview_verified -or !$end.normal -or $end.normal -cne $end.named_pipe -or $end.normal -cne $end.without_broker -or $end.normal -ceq $end.unsupported_control){throw 'No visible foreground result across both modes'}
    $receipt.events+='named-pipe/live/no-host/off/uninstall/stock-reference'
    foreach($n in 'disk','find'){Verify-App $n}
    if(@(Rows 'peek').Count){throw 'Stale or duplicate Peek ARP after uninstall'}
    foreach($n in 'disk','find'){
        $dir=Join-Path $local "Programs/native/apps/$n"
        Setup (Join-Path $dir 'Uninstall.exe')
        if(@(Rows $n).Count -or (Test-Path (Join-Path $dir "$n.exe"))){throw "Did not remove $n"}
        if($n -ceq 'disk'){Verify-App 'find'}
        $receipt.events+="removed:$n"
    }
    if((StockRouteSnapshot) -cne $before){throw 'Stock defaults changed'}
    foreach($n in 'path','shell','hub'){
        if(@(Rows $n).Count -or (Test-Path (Join-Path $local "native/components/native.$n.path")) -or
           (Get-Process -Name $n -ErrorAction SilentlyContinue)){throw "Unexpected $n installed/active"}
    }
    $receipt.result='PASS'
}finally{
    $receipt|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $e 'cross-result.json') -Encoding utf8
}

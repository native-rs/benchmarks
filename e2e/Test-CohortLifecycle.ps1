#Requires -Version 7.3
param([Parameter(Mandatory)][string]$Manifest,[Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][ValidateSet('each-alone','all-together')][string]$Scenario)
$ErrorActionPreference='Stop'
if(!$IsWindows -or !$env:RUNNER_TEMP -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
   $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or ![Environment]::UserInteractive){throw 'Isolated interactive hosted machine only'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){throw 'Windows Server x64 required'}
$arpBase='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$m=Get-Content $Manifest -Raw|ConvertFrom-Json
$rows=@($m.packages|Where-Object mode -ceq 'primary')
if($m.kind -cne 'published-release-set' -or $rows.Count -ne 11){throw 'Wrong public set'}
$map=@{};foreach($r in $rows){$map[$r.component]=$r}
$installed=@{};$receipts=[ordered]@{scenario=$Scenario;result='incomplete';build=$os.BuildNumber;platform='Windows Server x64';win11=$false;events=@()}
function InstalledPath($r){[IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA ('Programs/'+$r.installed.dir+'/'+$r.installed.exe)))}
function Verify($r){
 $i=$r.installed;$key=Join-Path $arpBase $i.arp;$arp=Get-ItemProperty -LiteralPath $key
 $bin=Get-Item -LiteralPath (InstalledPath $r);$dir=[IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA ('Programs/'+$i.dir)))
 if($arp.DisplayVersion -cne $r.version -or !$arp.InstallLocation -or [IO.Path]::GetFullPath($arp.InstallLocation).TrimEnd('\') -ine $dir -or
    $bin.Length -ne $i.pe_size -or (Get-FileHash $bin.FullName).Hash -ine $i.pe){throw "Installed receipt mismatch: $($r.component), $($arp.DisplayVersion), $($arp.InstallLocation), $($bin.Length) bytes"}
}
function NoInstall($r){if((Test-Path -LiteralPath (Join-Path $arpBase $r.installed.arp)) -or (Test-Path -LiteralPath (InstalledPath $r))){throw "Unexpected remaining installation $($r.component)"}}
function Setup([string]$exe){$p=Start-Process -FilePath $exe -ArgumentList /silent -PassThru;try{if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "Installer failed $exe code=$($p.ExitCode)"}}finally{$p.Dispose()}}
function AddApp($r){
 $f=Get-Item (Join-Path $Cache $r.asset)
 if($f.Length -ne $r.size -or (Get-FileHash $f.FullName).Hash -ine $r.sha){throw "Wrong installer $($r.asset)"}
 Setup $f.FullName;Verify $r;$installed[$r.component]=$true
 $receipts.events+=@{action='installed';component=$r.component;release_id=$r.release_id;asset_id=$r.id;sha=$r.sha;pe=$r.installed.pe}
}
function RemoveApp($r){
 Verify $r
 $dir=[IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA ('Programs/'+$r.installed.dir)))
 Setup (Join-Path $dir 'Uninstall.exe');NoInstall $r;$installed.Remove($r.component)
 $receipts.events+=@{action='removed';component=$r.component}
}
function ConfirmState {
 foreach($r in $rows){if($installed.ContainsKey($r.component)){Verify $r}else{NoInstall $r}}
}
$desk0=@(Get-Process explorer|Where-Object SessionId -eq (Get-Process -Id $PID).SessionId|Select-Object -ExpandProperty Id)
if(!$desk0){throw 'No stock Explorer desktop'}
try {
 ConfirmState
 # Shell goes in last and comes out first; the other ten must remain valid in both states.
 $order=@('path','peek','find','disk','pack','flow','clip','srez','run','hub','shell')
 foreach($n in $order){
   AddApp $map[$n];ConfirmState
   if($Scenario -ceq 'each-alone'){RemoveApp $map[$n];ConfirmState}
 }
 if($Scenario -ceq 'all-together'){
   $receipts.events+=@{action='all-eleven-registered-and-byte-verified'}
   $ev=Join-Path $env:RUNNER_TEMP 'cohort-documents'
   & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -STA -File ./e2e/Test-DocumentsRoute.ps1 -Scenario enabled -AlreadyInstalled -Manifest $Manifest -Cache $Cache -Evidence $ev
   if($LASTEXITCODE){throw 'Documents did not open through the real Shell while all eleven were installed'}
   $actual=Get-Content (Join-Path $ev 'observed.json') -Raw|ConvertFrom-Json
   if(!$actual.already_installed_cohort -or $actual.result -cne 'PASS'){throw 'Missing all-installed UI receipt'}
   $receipts.events+=@{action='all-eleven-installed-Shell-Start-Documents-opened-in-Path';pid=$actual.window_pid;folder=$actual.displayed_path}
   # Only this isolated desktop's two verified binaries were started by the Documents test.
   foreach($n in 'path','shell') {
    $bin=InstalledPath $map[$n]
    foreach($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue|Where-Object {$_.Path -ieq $bin -and $_.SessionId -eq (Get-Process -Id $PID).SessionId})){
      $p.Kill();if(!$p.WaitForExit(5000)){throw "Unable to release tested $n window"}
    }
   }
   ConfirmState
   foreach($n in @('shell','hub','clip','srez','run','pack','flow','disk','peek','find','path')){RemoveApp $map[$n];ConfirmState}
 }
 if(!(@(Get-Process explorer).Id|Where-Object {$desk0 -contains $_})){throw 'Original Explorer session disappeared'}
 $receipts.result='PASS'
}catch{$receipts.failure=$_.Exception.Message;throw}
finally{
 $receipts|ConvertTo-Json -Depth 7|Set-Content (Join-Path $env:RUNNER_TEMP 'cohort-lifecycle.json') -Encoding utf8
}

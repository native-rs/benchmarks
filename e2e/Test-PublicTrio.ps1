#Requires -Version 7.3
param([Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][string]$Manifest)
$ErrorActionPreference='Stop'
if(!$IsWindows -or !$env:RUNNER_TEMP -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
   $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or ![Environment]::UserInteractive){throw 'Isolated interactive hosted machine only'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){throw 'Windows Server x64 required'}
$commit='8dcf947dfbbf8f2b9254df8222c6c04709ad7701'
if((git -C verified-route rev-parse HEAD) -cne $commit -or $LASTEXITCODE){throw 'Wrong UI driver'}
$local=$env:LOCALAPPDATA
$arpBase='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$base=Join-Path $local 'Programs/native Path Rebuilt Preview'
$exe=Join-Path $base 'current/Path.exe'
$peExpected='e9cbafb88bc426e60f8d8fea9ac565380ebe720589fd9bc222f8bcfa79b0bd0c'
$arp=Join-Path $arpBase 'native.Path.Rebuilt.Preview_is1'
function NoShellHub {
 foreach($n in 'shell','hub') {
   if((Get-Process -Name $n -ErrorAction SilentlyContinue) -or (Test-Path (Join-Path $local "native/components/native.$n.path")) -or
      (Test-Path (Join-Path $arpBase ('native.'+$n+'_is1'))) -or (Test-Path (Join-Path $local "Programs/native/$n/$n.exe"))){throw "Unexpected $n installed/running"}
 }
}
function Setup([string]$f){$p=Start-Process -FilePath $f -ArgumentList /silent -PassThru
 try{if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "Setup failed $f"}}finally{$p.Dispose()}}
$record=Join-Path $env:RUNNER_TEMP 'current-path-trio.json'
$receipt=[ordered]@{result='incomplete';build=$os.BuildNumber;platform='Windows Server x64';win11=$false;ui_driver=$commit;path=$null;apps=@();tests='Standalone companion windows with Path installed; command-palette foreground handoff and in-process fallback when absent/disabled; no Shell/Hub'}
$m=Get-Content $Manifest -Raw|ConvertFrom-Json
if($m.kind -cne 'published-release-set'){throw 'Public release set required'}
$metaDir=Join-Path $env:RUNNER_TEMP 'current-trio-packages'
[void](New-Item $metaDir -ItemType Directory -ErrorAction Stop)
# Reproduce the original receipt bytes exactly (CRLF with final newline).
# Origin: native-rs/path run 50998583960/artifact 17522231300 (archive SHA256 02170629382e40fe2755b5864fad224cea872aa36e8dea420022179d6ce69bd0).
$proofFile=Join-Path $metaDir 'proof.json'
$text=[IO.File]::ReadAllText((Resolve-Path 'e2e/receipts/light-v0.3.8-build.json').Path).Replace([string][char]13,'').TrimEnd([char]10).Replace([string][char]10,([string][char]13+[char]10))+[char]13+[char]10
[IO.File]::WriteAllText($proofFile,$text,[Text.UTF8Encoding]::new($false))
if((Get-FileHash $proofFile).Hash -ine 'fd4110fc9b2416f4e0bc998f16ac6fd23da8edd508ff3066f5d5e045f8ceb481'){throw 'Original build proof changed'}
$sealed=Get-Content $proofFile -Raw|ConvertFrom-Json
if($sealed.path_commit -cne $commit -or $sealed.apps.Count -ne 3){throw 'Wrong source receipt'}
foreach($a in $sealed.apps){
 $rows=@($m.packages|Where-Object {$_.component -ceq $a.slug -and $_.mode -ceq 'primary'})
 if($rows.Count -ne 1 -or $rows[0].version -cne '0.1.3' -or $rows[0].tag -cne 'light-v0.3.8' -or $rows[0].asset -cne $a.setup -or $rows[0].sha -cne $a.sha256){throw 'Public installer differs from producer receipt'}
 $row=$rows[0];$file=Get-Item (Join-Path $Cache $row.asset)
 if($file.Length -ne $row.size -or (Get-FileHash $file.FullName).Hash -ine $row.sha){throw 'Public bytes changed after verification'}
 Copy-Item -LiteralPath $file.FullName -Destination $metaDir
 $receipt.apps+=@{component=$a.slug;tag=$row.tag;asset_id=$row.id;installer=$row.sha;expected_pe=$a.exe_sha256}
}
$r=@($m.packages|Where-Object {$_.component -ceq 'path' -and $_.mode -ceq 'primary'})
if($r.Count -ne 1 -or $r[0].version -cne '0.3.78'){throw 'Refresh Path version and actual PE receipt together'}
$r=$r[0];$setup=Get-Item (Join-Path $Cache $r.asset)
if($setup.Length -ne $r.size -or (Get-FileHash $setup.FullName).Hash -ine $r.sha){throw 'Wrong full public setup'}
$installed=$false
try {
 NoShellHub
 if((Test-Path $base) -or (Test-Path $arp) -or (Get-Process -Name Path -ErrorAction SilentlyContinue)){throw 'Preexisting full Path'}
 Setup $setup.FullName
 $installed=$true;$pe=Get-Item $exe;$reg=Get-ItemProperty $arp
 if($pe.VersionInfo.ProductVersion -cne $r.version -or (Get-FileHash $exe).Hash -ine $peExpected -or
    $reg.DisplayVersion -cne $r.version -or [IO.Path]::GetFullPath($reg.InstallLocation).TrimEnd('\') -ine [IO.Path]::GetFullPath($base)){throw 'Wrong actual installed Path'}
 $receipt.path=@{tag=$r.tag;asset_id=$r.id;setup=$r.sha;pe=$peExpected}
 & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File verified-route/tools/companion-packaging/Check-PathRoute.ps1 -Binary $exe -CandidatePackages $metaDir -SourceCommit $commit
 if($LASTEXITCODE){throw 'Published Path/trio UI scenarios failed; inspect screenshots and step logs'}
 NoShellHub
 $receipt.result='PASS'
}catch{$receipt.failure=$_.Exception.Message;throw}
finally{
 try{if($installed){Setup (Join-Path $base 'Uninstall.exe');if((Test-Path $arp) -or (Test-Path $exe)){throw 'Full Path still installed'}}}
 catch{$receipt.result='FAIL';$receipt.cleanup_failure=$_.Exception.Message;throw}
 finally{$receipt|ConvertTo-Json -Depth 7|Set-Content -LiteralPath $record -Encoding utf8}
}

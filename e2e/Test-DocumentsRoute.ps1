#Requires -Version 7.3
param([Parameter(Mandatory)][ValidateSet('standalone','absent','enabled','disabled','removed','after-shell-removal')][string]$Scenario,
  [Parameter(Mandatory)][string]$Manifest,[Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][string]$Evidence,[switch]$AlreadyInstalled)
$ErrorActionPreference='Stop'
if(!$IsWindows -or !$env:RUNNER_TEMP -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
   $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or ![Environment]::UserInteractive){throw 'Isolated interactive hosted job only'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){throw 'Windows Server x64 required'}
$e=(New-Item -ItemType Directory -Path $Evidence -ErrorAction Stop).FullName
$m=Get-Content $Manifest -Raw|ConvertFrom-Json
if($m.kind -cne 'published-release-set'){throw 'No candidate binaries in public test'}
$ids=@{path=@{key='native.Path.Rebuilt.Preview_is1';exe="$env:LOCALAPPDATA/Programs/native Path Rebuilt Preview/current/Path.exe";dir="$env:LOCALAPPDATA/Programs/native Path Rebuilt Preview";sha=@{'0.3.78'='e9cbafb88bc426e60f8d8fea9ac565380ebe720589fd9bc222f8bcfa79b0bd0c'}};
 shell=@{key='native.Shell_is1';exe="$env:LOCALAPPDATA/Programs/native/Shell/Shell.exe";dir="$env:LOCALAPPDATA/Programs/native/Shell";sha=@{'0.1.4'='385e32b93bff9093f69931eb09b0e67aa106085e03c81d3b6fbd7b462259a6a8'}}}
$arpBase='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$reg=Join-Path $env:LOCALAPPDATA 'native/components'
$pref=Join-Path $env:LOCALAPPDATA 'native/Shell/settings.json'
$docs=[Environment]::GetFolderPath('MyDocuments')
$apps=New-Object -ComObject Shell.Application
$proof=[ordered]@{scenario=$Scenario;result='incomplete';build=$os.BuildNumber;platform='Windows Server x64';win11=$false;receipts=@();events=@();claimsExcluded=@('login shell replacement','physical Win11','UI toggle via Hub','entire catalogue as one installed profile')}
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$helper=Get-Content 'verified-shell/scripts/smoke-bottom-bar.ps1' -Raw
$part=[regex]::Match($helper,"(?s)Add-Type -TypeDefinition @'\r?\n(.+?)\r?\n'@")
if(!$part.Success -or $part.Groups[1].Value -notmatch 'class TaskbarSmoke'){throw 'Expected pinned Shell UI probe'}
Add-Type -TypeDefinition $part.Groups[1].Value
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class OwnedPoint {
 [StructLayout(LayoutKind.Sequential)] struct Point {public int x,y;}
 [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
 [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h,uint kind);
 [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")] static extern void mouse_event(uint flags,uint dx,uint dy,uint data,UIntPtr extra);
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 public static bool Click(IntPtr panel,int x,int y){
  if(panel==IntPtr.Zero || GetForegroundWindow()!=panel || !SetCursorPos(x,y))return false;
  IntPtr owner=GetAncestor(WindowFromPoint(new Point{x=x,y=y}),2);
  if(owner!=panel)return false;
  mouse_event(2,0,0,0,UIntPtr.Zero);mouse_event(4,0,0,0,UIntPtr.Zero);return true;}
}
'@
[void][TaskbarSmoke]::SetProcessDPIAware()
$desktop=[TaskbarSmoke]::GetShellWindow();$stockPid=[TaskbarSmoke]::Owner($desktop)
if(!$desktop -or (Get-Process -Id $stockPid).ProcessName -ine 'explorer' -or !(Test-Path -LiteralPath $docs -PathType Container)){throw 'Missing stock desktop or Documents'}
function Wait-For([string]$desc,[scriptblock]$test){$watch=[Diagnostics.Stopwatch]::StartNew();do{[Windows.Forms.Application]::DoEvents();$v=& $test
 if($v -and (($v -isnot [IntPtr]) -or $v -ne [IntPtr]::Zero)){return $v};Start-Sleep -Milliseconds 125}while($watch.Elapsed.TotalSeconds -lt 24);throw "Timeout: $desc"}
function Shot([IntPtr]$h,[string]$name){$r=[TaskbarSmoke+Rect]::new();if(![TaskbarSmoke]::GetWindowRect($h,[ref]$r)){throw 'No rectangle'}
 $bitmap=[Drawing.Bitmap]::new($r.Right-$r.Left,$r.Bottom-$r.Top);$g=[Drawing.Graphics]::FromImage($bitmap)
 try{$g.CopyFromScreen($r.Left,$r.Top,0,0,$bitmap.Size);$bitmap.Save((Join-Path $e ($name+'.png')),[Drawing.Imaging.ImageFormat]::Png)}finally{$g.Dispose();$bitmap.Dispose()}}
function Setup([string]$file){$p=Start-Process -FilePath $file -ArgumentList '/silent' -PassThru
 try{if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "Installer did not succeed: $file"}}finally{$p.Dispose()}}
function Install([string]$n){$row=@($m.packages|Where-Object {$_.component -eq $n -and $_.mode -eq 'primary'});if($row.Count -ne 1){throw "Wrong package count: $n"}
 $r=$row[0];$d=$ids[$n];$f=Join-Path $Cache $r.asset
 if((Get-Item $f).Length -ne $r.size -or (Get-FileHash $f).Hash -ine $r.sha){throw "$n installer mismatch"}
 if(!$AlreadyInstalled){Setup $f}
 $a=Get-ItemProperty -LiteralPath (Join-Path $arpBase $d.key)
 $bin=Get-Item -LiteralPath $d.exe
 $pe=(Get-FileHash -LiteralPath $bin.FullName).Hash
 $pv=[string]$bin.VersionInfo.ProductVersion
 if($a.DisplayVersion -cne $r.version -or $a.InstallLocation.TrimEnd('\') -ine [IO.Path]::GetFullPath($d.dir) -or $pe -ine $d.sha[$r.version]){
    throw "Installed $n identity: registered=$($a.DisplayVersion); folder=$($a.InstallLocation); PE SHA256=$pe"}
 if($n -ceq 'path' -and $pv -cne $r.version){throw "Unexpected Path PE ProductVersion '$pv'"}
 if($n -ceq 'shell'){
   # The authenticated 0.1.4 payload has ICON/GROUP_ICON only; do not infer a VERSIONINFO resource.
   $marker=(Get-Content -LiteralPath (Join-Path $reg 'native.shell.path') -Raw).Trim()
   if($a.Publisher -cne 'native.' -or $marker -ine $bin.FullName -or $pv){throw "Unexpected Shell publisher, provider marker or PE resource: '$pv'"}
 }
 $proof.receipts+=@{component=$n;version=$r.version;setup_sha256=$r.sha;pe_sha256=$pe.ToLowerInvariant();pe_product_version=$pv}
}
function Uninstall([string]$n){$d=$ids[$n];Setup (Join-Path $d.dir 'Uninstall.exe')
 if((Test-Path -LiteralPath $d.exe) -or (Test-Path -LiteralPath (Join-Path $arpBase $d.key))){throw "$n not removed"}
 $proof.events+="uninstalled:$n"}
function StockDocs {
 foreach($w in @($apps.Windows())){try{
   if(([string]$w.FullName -ieq (Join-Path $env:WINDIR 'explorer.exe')) -and ([string]$w.Document.Folder.Self.Path -ieq $docs) -and $w.HWND){$w}
 }catch{}}
}
function OpenMenuDocument {
 $psh=Start-Process -FilePath $ids.shell.exe -PassThru
 $bar=Wait-For 'native shell taskbar' {if($psh.HasExited){throw "Shell quit: $($psh.ExitCode)"};[TaskbarSmoke]::Preview($psh.Id)}
 if(![TaskbarSmoke]::ClickButton($bar,$psh.Id,'Пуск · Shell')){throw 'No clickable owned Start'}
 $panel=Wait-For 'owned foreground Start' {$p=[TaskbarSmoke]::OpenPanel($psh.Id,$bar);if($p -ne [IntPtr]::Zero -and [OwnedPoint]::GetForegroundWindow() -eq $p){$p}}
 Start-Sleep -Milliseconds 700;Shot $panel 'shell-before-documents'
 $r=[TaskbarSmoke+Rect]::new();[void][TaskbarSmoke]::GetWindowRect($panel,[ref]$r);$dpi=[TaskbarSmoke]::GetDpiForWindow($panel)/96.0
 # This product's fixed footer is anchored at the lower-left; physical hit + observed destination, not a call to open_home.
 if(![OwnedPoint]::Click($panel,$r.Left+[int](80*$dpi),$r.Bottom-[int](30*$dpi))){throw 'Document click missed owned panel'}
 $proof.events+='clicked:Shell Start/Documents'
}
function PathDocs { $p=Wait-For 'real foreground installed Path' {$h=[TaskbarSmoke]::GetForegroundWindow()
 if($h -ne [IntPtr]::Zero){$p=Get-Process -Id ([TaskbarSmoke]::Owner($h)) -ErrorAction SilentlyContinue
 if($p -and $p.Path -ieq [IO.Path]::GetFullPath($ids.path.exe) -and [TaskbarSmoke]::Responsive($h)){[pscustomobject]@{h=$h;p=$p}}}}
 Start-Sleep -Milliseconds 900;Shot $p.h 'path-documents'
 # This is the displayed edit value of the installed app, obtained by normal keyboard interaction, not its command line.
 Set-Clipboard -Value ('not-a-folder-'+[guid]::NewGuid().ToString('N'))
 foreach($keys in '^l','^a','^c'){if([TaskbarSmoke]::GetForegroundWindow() -ne $p.h){throw 'Path lost focus'};[Windows.Forms.SendKeys]::SendWait($keys);Start-Sleep -Milliseconds 180}
 $got=(Get-Clipboard -Raw).Trim().TrimEnd('\');if($got -ine $docs.TrimEnd('\')){throw "Wrong Path address: [$got] instead of [$docs]"}
 $proof.events+="Path address matched:$docs";$proof.visible_destination='installed Path';$proof.window_pid=$p.p.Id;$proof.displayed_path=$got
}
try {
 if($AlreadyInstalled -and $Scenario -ne 'enabled'){throw 'Only all-installed enabled fixture is supported'}
 if(!$AlreadyInstalled){foreach($n in 'shell','path'){if((Test-Path $ids[$n].dir) -or (Test-Path (Join-Path $arpBase $ids[$n].key)) -or (Get-Process -Name $n -ErrorAction SilentlyContinue)){throw "Not a clean profile: $n"}}}
 else{foreach($n in 'shell','path'){if(Get-Process -Name $n -ErrorAction SilentlyContinue){throw "Unexpected active $n on the cohort desktop"}}}
 if((Test-Path $pref) -or (@(StockDocs).Count) -or (Test-Path (Join-Path $reg 'native.path.off'))){throw 'Preexisting prefs, Documents window, or disabled marker'}
 if($Scenario -ne 'absent'){Install path}
 if($Scenario -ne 'standalone'){
   Install shell
   $prefDir=Split-Path -Parent $pref;[void][IO.Directory]::CreateDirectory($prefDir)
   # Explicit local test preference; not a claim that Settings UI was tested here.
   [IO.File]::WriteAllText($pref,'{"use_path":true,"pins":[]}',[Text.UTF8Encoding]::new($false))
 }
 if($Scenario -eq 'disabled'){
   & ./verified-sdk/target/release/examples/fixture-path-off.exe
   if($LASTEXITCODE -ne 0){throw 'SDK failed saving disabled intent'}
   $proof.events+='disabled:via published SDK'
 }
 if($Scenario -eq 'removed'){Uninstall path}
 if($Scenario -eq 'after-shell-removal'){Uninstall shell}
 if($Scenario -in 'standalone','after-shell-removal'){
   $f=(Get-Item $ids.path.exe).FullName
   $p=Start-Process -FilePath $f -ArgumentList ('"'+$docs+'"') -PassThru
   PathDocs
 }else{
   OpenMenuDocument
   if($Scenario -eq 'enabled'){PathDocs;if(@(StockDocs).Count){throw 'Native and stock both opened'}}
   else{
     $w=Wait-For 'single stock Explorer window showing Documents' {$all=@(StockDocs);if($all.Count -gt 1){throw 'Duplicate stock Documents windows'};if($all.Count -eq 1){$all[0]}}
     $h=[IntPtr]::new([long]$w.HWND);$owner=Get-Process -Id ([TaskbarSmoke]::Owner($h))
     if($owner.Path -ine (Join-Path $env:WINDIR 'explorer.exe') -or (Get-Process -Name Path -ErrorAction SilentlyContinue)){throw 'Expected only system Explorer for fallback'}
     Shot $h 'stock-documents';$proof.events+='stock Explorer enumerated exact Documents folder';$proof.visible_destination='Windows Explorer';$proof.displayed_path=[string]$w.Document.Folder.Self.Path
   }
 }
 if([TaskbarSmoke]::GetShellWindow() -ne $desktop -or [TaskbarSmoke]::Owner($desktop) -ne $stockPid){throw 'Unexpected change to system desktop'}
 $proof.result='PASS'
 if($AlreadyInstalled){$proof.already_installed_cohort=$true}
}catch{$proof.failure=$_.Exception.Message;throw}
finally{
 [TaskbarSmoke]::RestoreCursor()
 $proof|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $e 'observed.json') -Encoding utf8
}

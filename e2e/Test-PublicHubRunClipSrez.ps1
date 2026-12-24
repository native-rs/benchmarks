[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('clip','srez','hub-run-links')][string]$Scenario)
$ErrorActionPreference='Stop'
if(!$IsWindows -or !$env:RUNNER_TEMP -or !$env:GITHUB_ACTIONS -or
   $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or
   ![Environment]::UserInteractive){throw 'Disposable interactive benchmarks runner only'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){throw 'Windows Server x64 required'}
foreach($var in 'GH_TOKEN','GITHUB_TOKEN','NATIVE_GITHUB_TOKEN'){if([Environment]::GetEnvironmentVariable($var)){throw 'Only anonymous product and download access'}}
$work=(New-Item -Type Directory (Join-Path $env:RUNNER_TEMP ('cross-products-'+$Scenario))).FullName
$out=(New-Item -Type Directory (Join-Path $work 'observed')).FullName
$arp='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$base=$env:LOCALAPPDATA
$receipt=[ordered]@{scenario=$Scenario;result='incomplete';build=$os.BuildNumber;platform=$os.Caption;win11=$false;receipts=@();events=@();claimsExcluded=@('Win11','Win+V in this route fixture','full Windows shell replacement')}
$info=@{
 clip=@{repo='clip';v='0.9.12';name='Clip-Preview-Setup-0.9.12-x64.exe';size=6540156;sha='d18aba2cb3677e518051f9860031b8ff0565bb696fa6b3a214f78fd86feaa77b';pe='7773772fa75b96633a6643ef1a82612c8384bb26d81b16f840af1215eeb19e10';dir='Programs/native/Clip Preview';bin='Buffer.exe';key='native.Clip.Preview_is1'}
 srez=@{repo='srez';v='0.1.30';name='Srez-Preview-Setup-0.1.30-x64.exe';size=16869747;sha='2c61378e363cc0d453671fd11d34414a4252aa4110a085bf44e0e2221a27caf9';pe='e23b03a69df5d438c9f5f15931eadf64b22440739729b6add9ea2029dac59e47';dir='Programs/native/Srez Preview';bin='Srez.exe';key='native.Srez.Preview_is1'}
 run=@{repo='run';v='0.2.4';name='Run-Preview-Setup-0.2.4-x64.exe';size=5895392;sha='c380a884cc24ed394a88feea6544c523c9628ce31391efa66fc487f75923c688';pe='aa1658ee29b6905247e4edcf5c674f77939a6c01bbe0f978ad36eaf5583e16f5';dir='Programs/native/Run Preview';bin='Run.exe';key='native.Run.Preview_is1'}
 hub=@{repo='hub';v='0.6.15';name='Hub-Setup-0.6.15-x64.exe';size=7990156;sha='eba8612da9dfa38797ce672ee2d50ddaa6ecdc16c25a3c93a46854636d55d017';pe='935dece77798e7f17dfd314c1fabfe7d775773e0783e55f91a35fdade10b56ac';bin='Hub.exe';key='native.Hub_is1'}
}
function Bin([string]$n){$v=Get-ItemProperty -LiteralPath (Join-Path $arp $info[$n].key);Join-Path $v.InstallLocation $info[$n].bin}
function Install([string]$n){
 $i=$info[$n];$v=$i.v;$file=Join-Path $work $i.name;$key=Join-Path $arp $i.key
 if(Test-Path $key){throw "Preexisting $n"}
 $address="https://github.com/native-rs/$($i.repo)/releases/download/v$v/$($i.name)"
 Invoke-WebRequest $address -OutFile $file -TimeoutSec 100
 if((Get-Item $file).Length -ne $i.size -or (Get-FileHash $file).Hash -ine $i.sha){throw "$n installer different from public approved bytes"}
 $flags=if($n -ceq 'hub'){'/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'}else{'/silent'}
 $p=Start-Process $file -ArgumentList $flags -PassThru
 try{if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "$n setup failed"}}finally{$p.Dispose()}
 $k=Get-ItemProperty -LiteralPath $key;$bin=(Bin $n)
 if($k.DisplayVersion -cne $v -or (Get-FileHash -LiteralPath $bin).Hash -ine $i.pe){throw "$n wrong installed version or PE"}
 if($i.dir -and [IO.Path]::GetFullPath($k.InstallLocation).TrimEnd('\') -ine [IO.Path]::GetFullPath((Join-Path $base $i.dir))){throw "$n unexpected owned location"}
 $receipt.receipts+=@{product=$n;version=$v;url=$address;installer=$i.sha;pe=$i.pe;arp=$i.key;owned_path=$bin}
}
function Wait-Until([string]$label,[scriptblock]$test,[int]$seconds=13){$tm=[Diagnostics.Stopwatch]::StartNew()
 do{[Windows.Forms.Application]::DoEvents();if(&$test){return};Start-Sleep -Milliseconds 110}while($tm.Elapsed.TotalSeconds -lt $seconds);throw "Timed out: $label"}
function NoForeign([string[]]$names){foreach($n in $names){
 if((Get-Process -Name $n -ErrorAction SilentlyContinue) -or (Test-Path (Join-Path $base "native/components/native.$n.path"))){throw "Unexpected preexisting $n"}
}}
try{
 Add-Type -AssemblyName System.Windows.Forms,System.Drawing
 NoForeign @('shell','path','run','hub','clip','srez')
 if(Test-Path (Join-Path $base 'native')){throw 'Not a clean user profile'}
 if($Scenario -ceq 'clip'){
   $t=$info.clip
   # Direct public mode of the publisher's UI driver: downloads v0.9.12 again and AND-checks inner PE and outer hash.
   Push-Location $out
   try{& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -STA -File (Join-Path $env:GITHUB_WORKSPACE 'qa-clip/scripts/qa-released-window.ps1') -Version $t.v -SetupSha256 $t.sha -EngineSha256 $t.pe
     if($LASTEXITCODE){throw 'Released Clip standalone evidence failed'}
     $c=Get-Content 'released-ui/evidence.json' -Raw | ConvertFrom-Json
     if($c.source -cne 'published-release' -or $c.installedExe -ine $t.pe -or !$c.twoColumnsAndArrowRestore -or !$c.standalone){throw 'Not the released standalone Clip history test'}
     if(@($c.fullPreview).Count -lt 3){throw 'Missing uncropped previews'}
   }finally{Pop-Location}
   NoForeign @('shell','hub','path')
   $receipt.events+='real PNG from clipboard, full previews, keyboard restore without Shell or Hub'
 }elseif($Scenario -ceq 'srez'){
   Install srez
   & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -STA -File qa-srez/scripts/test-settings-keyboard.ps1 -Binary (Bin srez) -Output $out
   if($LASTEXITCODE -or !(Test-Path (Join-Path $out 'srez-settings-video-focus-60-raw.png'))){throw 'Released Srez did not persist 60/30 FPS via settings'}
   NoForeign @('shell','hub','path')
   $receipt.events+='real installed Srez settings: Tab, Enter, Space change 30→60→30 FPS; Esc closes settings'
 }else{
   . "$env:GITHUB_WORKSPACE/qa-hub/scripts/qa-live-binding/hub-link-menu.ps1"
   Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class RoutesOwner {
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
 [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string c,string t);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 public static uint Pid(IntPtr h){uint p;GetWindowThreadProcessId(h,out p);return p;}
}
'@
   function FgProc([string]$n){
     $h=[NativeHubLinkQa]::GetForegroundWindow();if($h -eq [IntPtr]::Zero){return $false}
     $q=Get-Process -Id ([RoutesOwner]::Pid($h)) -ErrorAction SilentlyContinue
     return ($q -and $q.Path -ieq (Bin $n) -and [RoutesOwner]::IsWindowVisible($h))
   }
   function Query([string]$value){
     $run.Refresh();[void]$keys.AppActivate($run.Id);[void][NativeHubLinkQa]::SetForegroundWindow($run.MainWindowHandle)
     Wait-Until 'Run foreground before action' {FgProc run}
     $keys.SendKeys('{F5}');Start-Sleep -Milliseconds 500;$keys.SendKeys('^f');$keys.SendKeys('^a')
     [Windows.Forms.Clipboard]::SetText($value);$keys.SendKeys('^v');Start-Sleep -Milliseconds 700
     if(!(FgProc run)){throw 'Lost Run foreground'};$keys.SendKeys('{ENTER}')
   }
   Install run;$run=Start-Process (Bin run) -PassThru;$keys=New-Object -ComObject WScript.Shell
   Wait-Until 'standalone Run window' {$run.Refresh();$run.MainWindowHandle -ne 0 -and $run.Responding -and (FgProc run)} 25
   $initial=$run.MainWindowHandle
   [void][NativeHubLinkQa]::ShowWindow($initial,6)
   Wait-Until 'minimized standalone Run' {[RoutesOwner]::IsIconic($initial)}
   $second=Start-Process (Bin run) -PassThru
   Wait-Until 'second invocation restores same Run window' {$second.Refresh();$second.HasExited -and ![RoutesOwner]::IsIconic($initial) -and (FgProc run)}
   $run.Refresh();if($run.HasExited -or $run.MainWindowHandle -ne $initial){throw 'Run standalone instance was replaced'}
   $receipt.events+='standalone Run: restored the same minimized HWND before installing other components'
   Install hub;Install clip;Install srez
   $prefs=Join-Path $base 'native/native.hub/catalog.json';[void][IO.Directory]::CreateDirectory((Split-Path $prefs))
   '{"automatic":false,"alphabetical":false,"list":true,"theme":"light"}' | Set-Content $prefs -Encoding utf8NoBOM
   $hub=Open-InstalledHubLink (Bin hub) $out;Start-Sleep -Seconds 4
   $receipt.events+='ordinary released Hub opened via its real Start menu shortcut'
   # The same public companion PEs are now co-installed. No direct fixture IPC or .off file writes.
   Query 'native.clip'
   Wait-Until 'Run opened real installed Clip' {FgProc clip} 25
   $clipId=[RoutesOwner]::Pid([NativeHubLinkQa]::GetForegroundWindow())
   $keys.SendKeys('{ESC}');Start-Sleep -Milliseconds 500
   Invoke-HubLinkMenu $hub 'native.clip' $false 'clip-off' -WaitSigned
   Query 'native.clip'
   Start-Sleep -Seconds 2
   if(!(FgProc run)){throw 'Disabled Clip still took foreground from Run'}
   Invoke-HubLinkMenu $hub 'native.clip' $true 'clip-on' -WaitSigned
   Query 'native.clip'
   Wait-Until 'Run reopened Clip after Hub enabled it' {FgProc clip}
   if([RoutesOwner]::Pid([NativeHubLinkQa]::GetForegroundWindow()) -ne $clipId){throw 'Clip replaced, not reactivated'}
   $keys.SendKeys('{ESC}')
   $receipt.events+='Run→installed Clip; disabled in Hub gives no activation; enabled in Hub reopens same owner'
   Query 'Srez Настройки'
   Wait-Until 'Run opened Srez settings' {(FgProc srez) -and ((Get-Process -Id ([RoutesOwner]::Pid([NativeHubLinkQa]::GetForegroundWindow()))).MainWindowTitle -like '*Настройки*')} 25
   $srezId=[RoutesOwner]::Pid([NativeHubLinkQa]::GetForegroundWindow());$keys.SendKeys('{ESC}');Start-Sleep -Milliseconds 500
   Invoke-HubLinkMenu $hub 'native.srez' $false 'srez-off' -WaitSigned
   Query 'Srez Настройки';Start-Sleep -Seconds 2
   if(!(FgProc run)){throw 'Disabled Srez still took foreground from Run'}
   Invoke-HubLinkMenu $hub 'native.srez' $true 'srez-on' -WaitSigned
   Query 'Srez Настройки'
   Wait-Until 'Srez settings reactivated after Hub enabled it' {(FgProc srez) -and ([RoutesOwner]::Pid([NativeHubLinkQa]::GetForegroundWindow()) -eq $srezId)}
   if(Test-Path (Join-Path $base 'Buffer/use-clip-win-v-v1')){throw 'Unexpected Clip shortcut opt-in'}
   $cfg=Join-Path $base 'Srez/settings.json'
   if((Test-Path $cfg) -and (Get-Content $cfg -Raw|ConvertFrom-Json).take_snipping_shortcut){throw 'Unexpected Srez shortcut opt-in'}
   NoForeign @('shell','path')
   $receipt.events+='Run→installed Srez settings; disabled in Hub gives no activation; on reopens same provider; no local hotkey consent manufactured'
 }
 $receipt.result='PASS'
}catch{$receipt.failure=$_.Exception.Message;throw}
finally{
 $receipt|ConvertTo-Json -Depth 7|Set-Content (Join-Path $out 'result.json') -Encoding utf8
}

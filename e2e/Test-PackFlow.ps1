#Requires -Version 7.3
# Selected physical-window routines from native-rs/pack 8d0822f, scripts/verify-redesign.ps1.
param([ValidateSet('pack','flow','chain')][string]$Scenario,[Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][string]$Manifest,[Parameter(Mandatory)][string]$Evidence)
$ErrorActionPreference='Stop'
if(!$IsWindows -or !$env:RUNNER_TEMP -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
   $env:GITHUB_REPOSITORY -cne 'native-rs/benchmarks' -or ![Environment]::UserInteractive -or
   [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA'){throw 'Fresh interactive hosted STA-only Windows QA'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -eq 1 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64'){throw 'Server x64 only'}
$stage=(New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'native-document-flow-pack')).FullName
$out=(New-Item -ItemType Directory -Path $Evidence).FullName
$work=$stage
$exe=$null;$script:pack=$null;$script:handle=[IntPtr]::Zero
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class PackSmoke {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetDoubleClickTime();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out Rect r, int size);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder name, int capacity);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
'@
[void][PackSmoke]::SetProcessDpiAwarenessContext([IntPtr](-4))
function Wait-Until([string]$What, [scriptblock]$Condition, [int]$Seconds = 12) {
    $time = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 70
    } while ($time.Elapsed.TotalSeconds -lt $Seconds)
    throw "Timeout: $What"
}
function Get-PackRect {
    $r = New-Object PackSmoke+Rect
    if ([PackSmoke]::DwmGetWindowAttribute($script:handle, 9, [ref]$r, 16) -ne 0) {
        if (!([PackSmoke]::GetWindowRect($script:handle, [ref]$r))) { throw 'Cannot get Pack window bounds' }
    }
    return $r
}
function Use-Foreground([IntPtr]$Expected) {
    if ([PackSmoke]::GetForegroundWindow() -ne $Expected) {
        [void][PackSmoke]::SetForegroundWindow($Expected)
        Wait-Until 'Pack foreground' { [PackSmoke]::GetForegroundWindow() -eq $Expected } 3
    }
}
function Send-Key([byte]$Key, [byte]$Modifier = 0, [IntPtr]$Target = $script:handle) {
    Use-Foreground $Target
    if ($Modifier) { [PackSmoke]::keybd_event($Modifier, 0, 0, [UIntPtr]::Zero) }
    try {
        [PackSmoke]::keybd_event($Key, 0, 0, [UIntPtr]::Zero)
        try { Start-Sleep -Milliseconds 35 } finally {
            [PackSmoke]::keybd_event($Key, 0, 2, [UIntPtr]::Zero)
        }
    } finally {
        if ($Modifier) { [PackSmoke]::keybd_event($Modifier, 0, 2, [UIntPtr]::Zero) }
    }
    Start-Sleep -Milliseconds 120
}
function Paste-Text([string]$Text, [IntPtr]$Target = $script:handle) {
    # Never paste unless foreground belongs to the test process. Restores text afterward.
    Use-Foreground $Target
    $hasText = [Windows.Forms.Clipboard]::ContainsText()
    $previous = if ($hasText) { [Windows.Forms.Clipboard]::GetText() } else { '' }
    try {
        [Windows.Forms.Clipboard]::SetText($Text)
        Send-Key 0x56 0x11 $Target
    } finally {
        if ($hasText -and $previous) { [Windows.Forms.Clipboard]::SetText($previous) }
        else { [Windows.Forms.Clipboard]::Clear() }
    }
}
function Click-Pack([int]$X, [int]$Y, [switch]$FromRight, [switch]$Double) {
    Use-Foreground $script:handle
    $r = Get-PackRect
    $scale = [PackSmoke]::GetDpiForWindow($script:handle) / 96.0
    if (!$scale) { throw 'Cannot determine Pack DPI' }
    $px = if ($FromRight) { $r.Right - [int]($X * $scale) } else { $r.Left + [int]($X * $scale) }
    $py = $r.Top + [int]($Y * $scale)
    if ($px -le $r.Left -or $px -ge $r.Right -or $py -le $r.Top -or $py -ge $r.Bottom) { throw 'Click offset outside Pack' }
    if (!([PackSmoke]::SetCursorPos($px,$py))) { throw 'Cannot position pointer' }
    $count = if ($Double) { 2 } else { 1 }
    for ($i=0; $i -lt $count; $i++) {
        [PackSmoke]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
        [PackSmoke]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
        if ($Double -and $i -eq 0) { Start-Sleep -Milliseconds ([Math]::Min(60, [PackSmoke]::GetDoubleClickTime() / 4)) }
    }
    [void][PackSmoke]::SetCursorPos($r.Left + 4,$r.Bottom - 6)
    Start-Sleep -Milliseconds 240
}
function Save-Capture([string]$Name) {
    Use-Foreground $script:handle
    $r = Get-PackRect
    $w = $r.Right - $r.Left
    $h = $r.Bottom - $r.Top
    if ($w -lt 320 -or $h -lt 200) { throw "Unexpected window dimensions: ${w}x${h}" }
    $b = New-Object Drawing.Bitmap($w,$h)
    $g = [Drawing.Graphics]::FromImage($b)
    try {
        $g.CopyFromScreen($r.Left,$r.Top,0,0,$b.Size)
        $b.Save((Join-Path $out ($Name + '.png')), [Drawing.Imaging.ImageFormat]::Png)
        $sample = $b.GetPixel([int]($w * .68),[int]($h * .72))
        return [pscustomobject]@{ Width=$w; Height=$h; Dpi=[PackSmoke]::GetDpiForWindow($script:handle); Background=$sample.R + $sample.G + $sample.B }
    } finally { $g.Dispose(); $b.Dispose() }
}
function Start-Pack([string]$CurrentTheme, [string]$Archive) {
    $profile = Join-Path $work ("profile-" + $CurrentTheme)
    $core = New-Item -ItemType Directory -Force -Path (Join-Path $profile 'native/core')
    @{schema=1; shared=@{theme=$CurrentTheme; notifications=$true}; shortcuts=@{}} |
        ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $core.FullName 'settings.v1.json') -Encoding Ascii
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $work
    $info.EnvironmentVariables['LOCALAPPDATA'] = $profile
    if ($Archive) { $info.Arguments = ('"{0}"' -f $Archive) }
    $script:pack = [Diagnostics.Process]::Start($info)
    Wait-Until 'responsive Pack window' {
        $script:pack.Refresh()
        if ($script:pack.HasExited) { throw "Pack exited early: $($script:pack.ExitCode)" }
        $script:handle = $script:pack.MainWindowHandle
        $script:handle -ne [IntPtr]::Zero -and $script:pack.Responding
    } 30
    Use-Foreground $script:handle
    Start-Sleep -Milliseconds 650
}
function Stop-Pack {
    if ($null -eq $script:pack) { return }
    try {
        if (!$script:pack.HasExited) {
            [void]$script:pack.CloseMainWindow()
            if (!$script:pack.WaitForExit(5000)) { $script:pack.Kill(); $script:pack.WaitForExit() }
        }
    } finally { $script:pack.Dispose(); $script:pack=$null; $script:handle=[IntPtr]::Zero }
}
function Fill-OwnedFileDialog([string]$Path) {
    $picker = [IntPtr]::Zero
    Wait-Until 'owned Windows file dialog' {
        $f = [PackSmoke]::GetForegroundWindow()
        [uint32]$owner = 0
        [void][PackSmoke]::GetWindowThreadProcessId($f,[ref]$owner)
        $name = New-Object Text.StringBuilder 256
        [void][PackSmoke]::GetClassName($f,$name,$name.Capacity)
        if ($f -ne $script:handle -and $owner -eq $script:pack.Id -and $name.ToString() -eq '#32770') {
            # Scriptblock runs in a child scope; pass the handle without a script-global temp.
            return $true
        }
        return $false
    }
    $picker = [PackSmoke]::GetForegroundWindow()
    [uint32]$dialogOwner = 0
    [void][PackSmoke]::GetWindowThreadProcessId($picker,[ref]$dialogOwner)
    if ($dialogOwner -ne $script:pack.Id -or $picker -eq $script:handle) { throw 'Open dialog lost focus' }
    Send-Key 0x4E 0x12 $picker # Alt+N, file name on the English hosted runner
    Send-Key 0x41 0x11 $picker
    Paste-Text $Path $picker
    Send-Key 0x0D 0 $picker
    Wait-Until 'file dialog closed' { [PackSmoke]::GetForegroundWindow() -eq $script:handle }
    Start-Sleep -Milliseconds 500
}


Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$ids=@{
 flow=@{v='0.3.8';file='Flow-Preview-Setup-0.3.8-x64.exe';sha='d2036542548c669392188648a0dfca03ce2cb3dbf672ccfd3a9707ebcb2375a4';pe='dedbcc1720f56260346270076b3ed862e76bd011df461ca1dfe36dea9021c70f';app='Flow'}
 pack=@{v='0.3.6';file='Pack-Preview-Setup-0.3.6-x64.exe';sha='0c09c2c5e516fa0aea3e9599216bdee59d3be64c6829ed5df6faf16d72eb694a';pe='761a442ad62ea392a29aa63434d1179c51b2492f2c3c283e3b949c688cc8c9d9';app='Pack'}
}
$m=Get-Content $Manifest -Raw|ConvertFrom-Json
if($m.kind -cne 'published-release-set'){throw 'Require public, not a candidate'}
$arp='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$rec=[ordered]@{result='incomplete';scenario=$Scenario;os=$os.Caption;build=$os.BuildNumber;win11=$false;receipts=@();observed=@()}
function Install-App($n){
 $i=$ids[$n];$r=@($m.packages|Where-Object {$_.component -ceq $n -and $_.mode -ceq 'primary'})
 if($r.Count -ne 1 -or $r[0].version -cne $i.v -or $r[0].asset -cne $i.file -or $r[0].sha -cne $i.sha){throw "$n pinned release missing"}
 $f=Join-Path $Cache $i.file
 if((Get-Item $f).Length -ne $r[0].size -or (Get-FileHash $f).Hash -ine $i.sha){throw "$n setup bytes differ"}
 $p=Start-Process $f -ArgumentList '/silent' -PassThru
 if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "$n install failed"}
 $dir=Join-Path $env:LOCALAPPDATA ("Programs/native/"+$i.app+" Preview")
 $e=[IO.Path]::GetFullPath((Join-Path $dir ($i.app+'.exe')));$key=Get-ItemProperty (Join-Path $arp ('native.'+$i.app+'.Preview_is1'))
 if($key.DisplayVersion -cne $i.v -or [IO.Path]::GetFullPath($key.InstallLocation).TrimEnd('\') -ine [IO.Path]::GetFullPath($dir).TrimEnd('\') -or (Get-FileHash $e).Hash -ine $i.pe){throw "$n installed identity mismatch"}
 $rec.receipts+=@{app=$n;tag=$r[0].tag;asset=$r[0].id;setup=$i.sha;executable=$i.pe}
 return $e
}
function NoOtherApps($names){
 foreach($n in $names){
   if((Get-Process -Name $n -ErrorAction SilentlyContinue) -or (Test-Path (Join-Path $env:LOCALAPPDATA "native/components/native.$n.path"))){throw "Unexpected registered or running $n"}
 }
}
function Copy-WithFlow([string]$flow,[string]$from,[string]$dest){
 $dir=Join-Path $env:LOCALAPPDATA 'native/Flow'
 [void][IO.Directory]::CreateDirectory($dir)
 # Bound the speed in this throwaway profile so closing during actual transfer is testable.
 [IO.File]::WriteAllText((Join-Path $dir 'speed.json'),'2')
 if(@(Get-ChildItem (Join-Path $dir 'status') -File -ErrorAction SilentlyContinue).Count){throw 'Fresh operation expected'}
 $command=(Get-Item -LiteralPath 'HKCU:\Software\Classes\Directory\Background\shell\native.Flow.Preview\command').GetValue('')
 if($command -ine ('"'+$flow+'" --paste-here "%V\."')){throw 'Wrong actual installed Explorer directory verb'}
 $files=[Collections.Specialized.StringCollection]::new();[void]$files.Add($from)
 [Windows.Forms.Clipboard]::SetFileDropList($files)
 # Start exactly the registered command with the selected directory substituted for Explorer's %V.
 $proc=Start-Process $flow -ArgumentList ('--paste-here "'+$dest+'\."') -PassThru
 Wait-Until 'Flow actual paste window' {$proc.Refresh();$proc.MainWindowHandle -ne [IntPtr]::Zero -and $proc.Responding} 30
 $h=$proc.MainWindowHandle;Use-Foreground $h
 $root=[Windows.Automation.AutomationElement]::FromHandle($h)
 $cond=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'copy')
 $null=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)
 $button=$null
 $deadline=[DateTime]::UtcNow.AddSeconds(12)
 while([DateTime]::UtcNow -lt $deadline){$button=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$cond);if($button -and !$button.Current.IsOffscreen -and $button.Current.Name -ceq 'Копировать'){break};Start-Sleep -Milliseconds 100}
 if(!$button -or $button.Current.Name -cne 'Копировать' -or $button.Current.ProcessId -ne $proc.Id -or $button.Current.IsOffscreen){throw 'Flow copy button not visible/owned'}
 $b=$button.Current.BoundingRectangle;if($b.IsEmpty -or $b.Width -lt 8){throw 'No visible Copy rectangle'}
 $script:handle=$h;$null=Save-Capture 'flow-copy-confirm'
 Use-Foreground $h
 if(![PackSmoke]::SetCursorPos([int]($b.Left+$b.Width/2),[int]($b.Top+$b.Height/2))){throw 'Cannot reach Copy'}
 [PackSmoke]::mouse_event(2,0,0,0,[UIntPtr]::Zero);[PackSmoke]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
 function Progress-Of{
   $f=@(Get-ChildItem (Join-Path $dir 'status') -File -Filter '*.json' -ErrorAction SilentlyContinue)
   if($f.Count -gt 1){throw 'Unexpected duplicate transfer'};if($f.Count -eq 1){return (Get-Content -LiteralPath $f[0].FullName -Raw|ConvertFrom-Json)}
 }
 Wait-Until 'real transfer in progress' {$snap=Progress-Of;$snap -and $snap.state -ceq 'running' -and $snap.bytes -gt 0 -and $snap.bytes -lt $snap.total} 30
 $id=(Progress-Of).operation_id
 if(!$proc.CloseMainWindow()){throw 'Could not close Flow window'}
 Wait-Until 'window closed' {$proc.Refresh();$proc.MainWindowHandle -eq [IntPtr]::Zero}
 $at=(Progress-Of).bytes
 Wait-Until 'original transfer advances while hidden' {$snap=Progress-Of;$snap.operation_id -ceq $id -and $snap.state -ceq 'running' -and $snap.bytes -gt $at} 15
 $again=Start-Process $flow -ArgumentList '--show-queue' -PassThru
 Wait-Until 'queue reopened in a visible, responsive fresh window' {$again.Refresh();!$again.HasExited -and $again.Responding -and $again.MainWindowHandle -ne [IntPtr]::Zero} 24
 $script:handle=$again.MainWindowHandle;$null=Save-Capture 'flow-queue-reopened'
 $hash=(Get-FileHash $from).Hash;$copy=Join-Path $dest (Split-Path $from -Leaf)
 Wait-Until 'original operation done' {$snap=Progress-Of;$snap.operation_id -ceq $id -and $snap.state -ceq 'done' -and $snap.bytes -eq $snap.total -and !$snap.skipped} 100
 if(!(Test-Path $copy) -or (Get-FileHash $copy).Hash -ine $hash -or !$proc.WaitForExit(16000)){throw 'Hidden worker leaked or lost file integrity'}
 if(!$again.CloseMainWindow() -or !$again.WaitForExit(16000)){throw 'Reopened queue did not exit when idle'}
 $rec.observed+=@{operation='Flow registered paste-here with file-drop clipboard and user-confirmed Copy';id=$id;bytes=(Get-Item $copy).Length;sha256=$hash;continued_hidden=$true;reopened_queue=$true}
 return $copy
}
try{
 NoOtherApps @('shell','hub','path','flow','pack')
 if($Scenario -ceq 'pack'){
  $exe=Install-App 'pack'
  $up=Get-Item -LiteralPath 'verified-pack/scripts/verify-redesign.ps1'
  & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -STA -File $up.FullName -Executable $exe -Output (Join-Path $out 'pack')
  if($LASTEXITCODE){throw 'Published Pack failed its physical window test'}
  $p=Get-Content (Join-Path $out 'pack/redesign-smoke.json') -Raw|ConvertFrom-Json
  if($p.BinarySha256 -ine $ids.pack.pe -or $p.Runs.Count -ne 2 -or @($p.Runs|Where-Object {!$_.CreatedThroughWindow -or !$_.NoClobber -or $_.VerifiedFiles -lt 3}).Count){throw 'Pack incomplete UI receipt'}
  NoOtherApps @('flow','shell','hub','path')
  $rec.observed+='Pack standalone real create/extract: both themes, original/foreign file preservation, verified member bytes'
 }else{
  $source=Join-Path $stage 'Рабочий документ.bin'
  $bytes=[byte[]]::new(32*1024*1024);[Random]::new(4711).NextBytes($bytes);[IO.File]::WriteAllBytes($source,$bytes);$bytes=$null
  $dest=[IO.Directory]::CreateDirectory((Join-Path $stage 'Новая папка')).FullName
  $flow=Install-App 'flow'
  if($Scenario -ceq 'flow'){NoOtherApps @('pack','shell','hub','path');$null=Copy-WithFlow $flow $source $dest}
  else{
   $exe=Install-App 'pack'
   $archive=Join-Path $stage 'Обмен.zip'
   Start-Pack 'light' ''
   Send-Key 0x4E 0x11;Fill-OwnedFileDialog $source;Send-Key 0x0D;Fill-OwnedFileDialog $archive
   Wait-Until 'ZIP finalized in Pack' {if(!(Test-Path $archive)){return $false};try{$z=[IO.Compression.ZipFile]::OpenRead($archive);try{$z.Entries.Count -eq 1 -and $z.Entries[0].FullName -ceq (Split-Path $source -Leaf) -and $z.Entries[0].Length -eq (Get-Item $source).Length}finally{$z.Dispose()}}catch{$false}} 60
   $null=Save-Capture 'pack-created';Stop-Pack
   $copy=Copy-WithFlow $flow $archive $dest
   Start-Pack 'light' $copy
   $null=Save-Capture 'pack-open-flow-result'
   Click-Pack 116 96 -FromRight
   $expect=Join-Path $dest ('Обмен/'+(Split-Path $source -Leaf))
   Wait-Until 'Pack extracted exact source bytes from transferred archive' {(Test-Path $expect) -and (Get-Item $expect).Length -eq (Get-Item $source).Length -and (Get-FileHash $expect).Hash -eq (Get-FileHash $source).Hash} 60
   $null=Save-Capture 'pack-extracted-transfer';Stop-Pack
   $rec.observed+=@{operation='Pack created ZIP -> Flow copied archive -> Pack extracted from copy';extracted_sha256=(Get-FileHash $expect).Hash}
  }
 }
 $rec.result='PASS'
}catch{$rec.failure=$_.Exception.Message;throw}
finally{
 if($script:pack){Stop-Pack}
 $rec|ConvertTo-Json -Depth 6|Set-Content (Join-Path $out 'receipt.json') -Encoding utf8
}

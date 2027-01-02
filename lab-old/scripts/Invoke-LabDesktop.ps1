#requires -Version 7.2
[CmdletBinding()]
param(
 [ValidateSet('Bind','Check','Open','Frame','Click','Text','Key','Display','Forget')]
 [string]$Action='Check',
 [string]$DesktopRoot,
 [switch]$Public,
 [ValidatePattern('^[0-9a-f]{32}$')][string]$Context,
 [ValidatePattern('^[0-9a-f]{16}$')][string]$Ticket,
 [int]$X=-1,[int]$Y=-1,
 [ValidateSet('left','right')][string]$Button='left',
 [ValidateRange(1,2)][int]$Clicks=1,
 [string]$Text,
 [ValidateSet('Undo','Escape','Tab','Up','Down','Left','Right','Home','End','PageUp','PageDown','Space','Enter','Find')][string]$Key,
 [int]$Display=-1,
 [switch]$Image,
 [int[]]$Crop,
 [ValidateRange(0,4096)][int]$PreviewWidth=0
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
if(!$IsWindows) {throw 'Windows PowerShell 7.2+ on the local workstation is required.'}
$runtime=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'LabOldDesktop'
$sshCheck=Join-Path $PSScriptRoot 'Test-LabOld.ps1'
$script:rpcId=0
function Write-Report($value){ $value | ConvertTo-Json -Depth 6 -Compress }
function Get-Sha([byte[]]$Data){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Data))}
function Assert-OrdinaryPath([string]$Path) {
 if((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected file link, refusing.'}
}
function Read-DeskSecret([string]$File){
 Assert-OrdinaryPath $runtime
 $path=Join-Path $runtime $File
 Assert-OrdinaryPath $path
 $bytes=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
 [Text.Encoding]::UTF8.GetString($bytes)
}
function Get-OldPeer {
 $binding=Read-DeskSecret 'binding-v1.bin' | ConvertFrom-Json -AsHashtable
 if($binding.peer -isnot [string] -or $binding.peer -cnotmatch '\A[0-9]{9}\z' -or
    $binding.server -ine $profileInfo.server -or $binding.remoteUser -ine $profileInfo.remoteUser -or
    $binding.workstation -ine $env:COMPUTERNAME -or $binding.account -ine [Environment]::UserName){
    throw 'Desktop pairing is missing or differs from the paired SSH workstation.'
 }
 $binding
}
function Register-DesktopPeer([string]$Folder) {
 # Run locally, once, by the operator. No passwords and no remote session.
 if(!$Folder){throw 'Specify -DesktopRoot as documented in references/desktop.md.'}
 $file=Join-Path $runtime 'binding-v1.bin'
 if(Test-Path -LiteralPath $file){throw 'Existing desktop binding kept. See desktop.md before re-pairing.'}
 Confirm-DeskFiles $Folder
 $peer=(Read-Host 'Enter the verified 9-digit RustDesk ID for this SSH host, not a password').Trim() -replace ' ',''
 if($peer -cnotmatch '\A[0-9]{9}\z'){throw 'Invalid device ID.'}
 $confirm=Read-Host ("Bind this workstation to the approved SSH server {0}, RustDesk ID ending {1}? Type BIND" -f $profileInfo.server,$peer.Substring(6))
 if($confirm -cne 'BIND'){throw 'Pairing cancelled.'}
 [void][IO.Directory]::CreateDirectory($runtime)
 Assert-OrdinaryPath $runtime
 $data=@{server=$profileInfo.server;remoteUser=$profileInfo.remoteUser;workstation=$env:COMPUTERNAME;account=[Environment]::UserName;peer=$peer;root=$Folder} | ConvertTo-Json -Compress
 $protected=[Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($data),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
 $out=[IO.File]::Open($file,'CreateNew','Write','None')
 try{$out.Write($protected,0,$protected.Length);$out.Flush($true)}finally{$out.Dispose()}
 $verify=Get-OldPeer
 if($verify.peer -cne $peer -or $verify.root -cne $Folder){throw 'Binding verification failed.'}
 Write-Report @{peerBound=$true;desktop='not_opened';package='verified_100_files'}
}
function Write-DeskState($State) {
 Assert-OrdinaryPath $runtime
 $dest=Join-Path $runtime 'session.bin'
 if(Test-Path -LiteralPath $dest){Assert-OrdinaryPath $dest}
 $State.touch=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
 $data=[Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Depth 6 -Compress))
 $new=[Security.Cryptography.ProtectedData]::Protect($data,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
 $tmp=Join-Path $runtime ([guid]::NewGuid().ToString('N')+'.tmp')
 [IO.File]::WriteAllBytes($tmp,$new)
 [IO.File]::Move($tmp,$dest,$true)
}
function Get-PairedProfile {
 Assert-OrdinaryPath $sshCheck
 $code=[IO.File]::ReadAllText($sshCheck).Replace(([string][char]13+[char]10),[string][char]10)
 if((Get-Sha ([Text.Encoding]::UTF8.GetBytes($code))) -cne '449E873C3CAB40268B3463E07CFDDEA72F4E228FF1481F1C9F1F55663E491B11'){
   throw 'Review the updated lab-old SSH verifier before use.'
 }
 & $sshCheck -Mode Local | ConvertFrom-Json
}
function Confirm-OldSsh {
 $r=& $sshCheck -Mode Check -NoOpen | ConvertFrom-Json
 if($r.ssh -cne 'OK' -or $r.computer -ine $profileInfo.server -or $r.user -ine $profileInfo.remoteUser){throw 'Unexpected or unavailable SSH identity.'}
 [string]$r.route
}
function Confirm-DesktopRoot([string]$Folder) {
 if($Folder -notmatch '\A[A-Za-z]:\\' -or ![IO.Path]::IsPathFullyQualified($Folder) -or $Folder -match '[\r\n]'){throw 'An absolute Windows directory is required.'}
 Assert-OrdinaryPath $Folder
 $ver=Join-Path $Folder 'v1.4.6-mcp.1'
 Assert-OrdinaryPath $ver
 Assert-OrdinaryPath (Join-Path $ver 'RustDeskMCP')
}
function Confirm-DeskFiles([string]$Folder) {
 Confirm-DesktopRoot $Folder
 $ver=Join-Path $Folder 'v1.4.6-mcp.1'
 $path=Join-Path $Folder 'packages\RustDeskMCP-windows-x64-v1.4.6.zip'
 Assert-OrdinaryPath $path
 $archive=[IO.File]::Open($path,'Open','Read','Read')
 try {
  $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($archive))
  if($hash -cne '940410DD10C877691D53C257C73A8861171B31F0756E913C0E1FB9B4C11F07F1'){throw 'Unexpected RustDeskMCP release ZIP.'}
  $archive.Position=0
  $zip=[IO.Compression.ZipArchive]::new($archive,[IO.Compression.ZipArchiveMode]::Read,$true)
  try{
   $count=0
   foreach($entry in $zip.Entries){
    if(!$entry.Name -or $entry.FullName -match '[\\/]$'){continue}
    $p=[IO.Path]::GetFullPath($entry.FullName,$ver)
    if(!$p.StartsWith($ver+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Package path mismatch.'}
    Assert-OrdinaryPath $p
    $stream=$entry.Open()
    try{$expected=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))}finally{$stream.Dispose()}
    if((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash -cne $expected){throw 'A package file changed.'}
    $count++
   }
   if($count -ne 100){throw 'Incomplete desktop package.'}
  }finally{$zip.Dispose()}
 }finally{$archive.Dispose()}
}
if(-not ('LabDeskPaths' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class LabDeskPaths {
    [DllImport("kernel32.dll", SetLastError=true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool QueryFullProcessImageName(IntPtr h, uint flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);
    public static string Image(uint pid) {
        IntPtr h=OpenProcess(0x1000, false, pid);
        if (h==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        try {
            int len=32768; var str=new StringBuilder(len);
            if (!QueryFullProcessImageName(h, 0, str, ref len)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return str.ToString();
        } finally { CloseHandle(h); }
    }
}
'@
}
function Get-DeskOwner {
 $links=@(Get-NetTCPConnection -State Listen -LocalPort 59940 -ErrorAction SilentlyContinue)
 if(!$links.Count){return $null}
 if($links.Count -ne 1 -or $links[0].LocalAddress -cne '127.0.0.1'){throw 'Not an exclusive loopback listener.'}
 $owner=Get-Process -Id $links[0].OwningProcess
 if($owner.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId -or [LabDeskPaths]::Image($owner.Id) -ine $exe){throw 'Unexpected MCP listener.'}
 if((Get-FileHash -LiteralPath $exe).Hash -cne '22B1BA590D4FFC305999D001613CC0F85D939A7214F5B03649231B720F39A6C1'){throw 'Program changed.'}
 '{0}-{1}' -f $owner.Id,$owner.StartTime.ToUniversalTime().Ticks
}
function Invoke-DeskRpc([string]$Method,[hashtable]$Payload) {
 $script:rpcId++
 $body=@{jsonrpc='2.0';id=$script:rpcId;method=$Method;params=$Payload} | ConvertTo-Json -Compress -Depth 9
 $reply=Invoke-RestMethod -Uri 'http://127.0.0.1:59940/mcp' -Method Post -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -NoProxy -MaximumRedirection 0 -TimeoutSec 28 -SkipHttpErrorCheck -StatusCodeVariable httpCode
 if($httpCode -eq 503 -and $reply.error.code -eq -32000){throw 'MCP_DISABLED'}
 if($httpCode -ne 200 -or $reply.id -ne $script:rpcId -or $reply.jsonrpc -cne '2.0' -or $reply.error){throw 'MCP protocol error. No automatic retry.'}
 if($reply.result.isError){
   $detail=[string]$reply.result.structuredContent.error
   if($detail -match 'did not open a desktop session'){throw 'OPEN_TIMEOUT. Inspect the visible RustDeskMCP window before retrying.'}
   if($detail -match 'not available|no desktop frame|not ready'){throw 'FRAME_NOT_READY. Check authentication and display.'}
   if($detail -match 'unknown desktop session'){throw 'SESSION_GONE. Reopen the specified desktop.'}
   throw ('MCP tool failed: '+$Payload.name+'. Check the app before retrying.')
 }
 $reply.result
}
function Confirm-DeskApi {
 $hello=Invoke-DeskRpc 'initialize' @{protocolVersion='2025-11-25';capabilities=@{};clientInfo=@{name='lab-old';version='1.0.0'}}
 if($hello.serverInfo.name -cne 'rustdesk'){throw 'Unexpected MCP product.'}
 $tools=(Invoke-DeskRpc 'tools/list' @{}).tools.name
 foreach($t in 'open_desktop_session','get_desktop_frame','select_desktop_display','mouse_click','keyboard_input','keyboard_hotkey'){if($tools -cnotcontains $t){throw 'Expected desktop tools unavailable.'}}
 [string]$hello.serverInfo.version
}
function Invoke-DesktopTool([ValidateSet('open_desktop_session','get_desktop_frame','select_desktop_display','mouse_click','keyboard_input','keyboard_hotkey')][string]$Name,[hashtable]$Parameters) {
 $result=Invoke-DeskRpc 'tools/call' @{name=$Name;arguments=$Parameters}
 $meta=$result.structuredContent
 if($meta.success -ne $true){throw 'Action not confirmed. Recheck without resending input.'}
 if($Name -ne 'open_desktop_session' -and ($meta.session -cne $state.handle -or $meta.actualSession -cne $state.actual)){throw 'Desktop session changed. Recheck the visible session.'}
 $result
}


function Read-DesktopFrame {
 $result=Invoke-DesktopTool 'get_desktop_frame' @{session=$state.handle}
 $meta=$result.structuredContent
 $images=@($result.content | Where-Object {$_.type -ceq 'image' -and $_.mimeType -ceq 'image/png'})
 if($images.Count -ne 1 -or $meta.width -lt 1 -or $meta.height -lt 1 -or $meta.width -gt 10000 -or $meta.height -gt 10000 -or $meta.width*$meta.height -gt 36000000){throw 'Missing or invalid remote PNG.'}
 $raw=[Convert]::FromBase64String($images[0].data)
 if($raw.Length -lt 24 -or [Convert]::ToHexString($raw[0..7]) -cne '89504E470D0A1A0A'){throw 'Invalid frame signature.'}
 [pscustomobject]@{meta=$meta;png=$raw}
}
function Get-DesktopPreview($Frame,[int[]]$Area,[int]$Size) {
 [int]$w=$Frame.meta.width
 [int]$h=$Frame.meta.height
 if(!$Area){$Area=@(0,0,$w,$h)}
 if($Area.Count -ne 4 -or $Area[0] -lt 0 -or $Area[1] -lt 0 -or $Area[2] -lt 1 -or $Area[3] -lt 1 -or ([long]$Area[0]+$Area[2]) -gt $w -or ([long]$Area[1]+$Area[3]) -gt $h){throw 'Crop must be left,top,width,height inside the full frame.'}
 $cw=$Area[2]
 $ch=$Area[3]
 if($Size -gt 0 -and $cw -gt $Size){$ch=[Math]::Max(1,[int]($ch*$Size/$cw));$cw=$Size}
 if($w -eq $cw -and $h -eq $ch){return [Convert]::ToBase64String($Frame.png)}
 Add-Type -AssemblyName System.Drawing
 $stream=[IO.MemoryStream]::new($Frame.png,$false)
 $out=[IO.MemoryStream]::new()
 $src=$null;$dst=$null;$g=$null
 try {
  $src=[Drawing.Image]::FromStream($stream)
  if($src.Width -ne $w -or $src.Height -ne $h){throw 'Wrong PNG dimensions.'}
  $dst=[Drawing.Bitmap]::new($cw,$ch)
  $g=[Drawing.Graphics]::FromImage($dst)
  $g.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.DrawImage($src,[Drawing.Rectangle]::new(0,0,$cw,$ch),[Drawing.Rectangle]::new($Area[0],$Area[1],$Area[2],$Area[3]),[Drawing.GraphicsUnit]::Pixel)
  $dst.Save($out,[Drawing.Imaging.ImageFormat]::Png)
  [Convert]::ToBase64String($out.ToArray())
 } finally {
  if($g){$g.Dispose()};if($dst){$dst.Dispose()};if($src){$src.Dispose()};$stream.Dispose();$out.Dispose()
 }
}
function Get-FrameTiles($Frame){
 # Only small digests survive between calls. A blinking caret or clock may alter one or two tiles.
 Add-Type -AssemblyName System.Drawing
 $stream=[IO.MemoryStream]::new($Frame.png,$false)
 $image=$null;$small=$null;$g=$null
 try{
   $image=[Drawing.Image]::FromStream($stream)
   if($image.Width -ne $Frame.meta.width -or $image.Height -ne $Frame.meta.height){throw 'Wrong PNG dimensions.'}
   $small=[Drawing.Bitmap]::new(192,120,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
   $g=[Drawing.Graphics]::FromImage($small)
   $g.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
   $g.DrawImage($image,0,0,192,120)
   $g.Dispose();$g=$null
   $bits=$small.LockBits([Drawing.Rectangle]::new(0,0,192,120),[Drawing.Imaging.ImageLockMode]::ReadOnly,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
   try {
     $hashes=[Collections.Generic.List[string]]::new()
     $tile=[byte[]]::new(192)
     foreach($j in 0..14){foreach($i in 0..23){
       foreach($row in 0..7){
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($bits.Scan0,(8*$j+$row)*$bits.Stride+24*$i),$tile,$row*24,24)
       }
       $hashes.Add((Get-Sha $tile).Substring(0,12))
     }}
     $hashes.ToArray()
   }finally{$small.UnlockBits($bits)}
 }finally{if($g){$g.Dispose()};if($small){$small.Dispose()};if($image){$image.Dispose()};$stream.Dispose()}
}

function Get-WorkStamp{
 $thread=[string]$env:CODEX_THREAD_ID
 if(!$thread){$thread='outside-codex:'+([IO.Path]::GetFullPath((Get-Location).Path)).ToLowerInvariant()}
 Get-Sha ([Text.Encoding]::UTF8.GetBytes($thread))
}
function Get-WorkState([string]$Intent,[string]$Scope,[string]$Key){
 $p=Join-Path $runtime 'session.bin'
 if(!(Test-Path -LiteralPath $p)){
   if($Intent -in 'Open','Forget'){return $null}
   throw 'No session. Open this workspace desktop first.'
 }
 $old=Read-DeskSecret 'session.bin' | ConvertFrom-Json -AsHashtable
 if($Intent -eq 'Open'){
   $idle=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-$old.touch
   if($old.scope -cne $Scope -and $idle -lt 120){throw 'Another Work recently used this desktop. Coordinate before reopening.'}
   # Invalidate the old action even if the replacement connection fails.
   $old.gate=$null;$old.abandoned=$true
   Write-DeskState $old
   return $null
 }
 if(!$Key -or $Key -cne $old.context -or $Scope -cne $old.scope){throw 'This Work does not own the session. Use its own Open result.'}
 if($Intent -ne 'Forget' -and $old.abandoned){throw 'Previous session was invalidated. Open again.'}
 $old
}
$mutex=[Threading.Mutex]::new($false,'Local\LabOldDesktop-MCP-v1')
try { $acquired=$mutex.WaitOne(2000) } catch [System.Threading.AbandonedMutexException] { $acquired=$true }
if(!$acquired){throw 'Desktop action in another Work. Retry after checking its state.'}
try {
 $scope=Get-WorkStamp
 if($Action -notin 'Check','Bind'){$state=Get-WorkState $Action $scope $Context}
 if($Action -eq 'Forget'){
  Assert-OrdinaryPath $runtime
  $dest=Join-Path $runtime 'session.bin'
  if(Test-Path -LiteralPath $dest){Assert-OrdinaryPath $dest; [IO.File]::Delete($dest)}
  Write-Report @{localSessionForgotten=$true;remoteWindowClosed=$false}
  return
 }
 $profileInfo=Get-PairedProfile
 if($Action -eq 'Bind'){
   Register-DesktopPeer $DesktopRoot
   return
 }
 $report=[ordered]@{ssh='not_checked';peerBound=$false;package='not_checked';mcp='not_checked';desktop='not_checked'}
 if($Action -in 'Check','Open'){
   try{$report.route=Confirm-OldSsh;$report.ssh='OK'}catch{$report.ssh='failed_or_changed';if($Action -eq 'Open'){throw 'SSH identity unavailable. Desktop not opened.'}}
 }
 if(!(Test-Path -LiteralPath (Join-Path $runtime 'binding-v1.bin'))){
   if($Action -eq 'Check'){$report.desktop='not_paired';Write-Report $report;return}
   throw 'No local desktop binding. See references/desktop.md.'
 }
 $peerInfo=Get-OldPeer
 $target=$peerInfo.peer
 $root=$peerInfo.root
 $exe=Join-Path $root 'v1.4.6-mcp.1\RustDeskMCP\RustDeskMCP.exe'
 $report.peerBound=$true
 if($Action -in 'Check','Open'){
   Confirm-DeskFiles $root
   $report.package='verified_100_files'
 }
 $bindingStamp=(Get-FileHash -LiteralPath (Join-Path $runtime 'binding-v1.bin')).Hash
 if($Action -notin 'Check','Open' -and $state.bindingStamp -cne $bindingStamp){throw 'Binding changed. Open again.'}
 $owner=Get-DeskOwner
 if(!$owner){$report.mcp='not_running';Write-Report $report;return}
 try{$report.version=Confirm-DeskApi;$report.mcp='ready'}catch{if($_.Exception.Message -ceq 'MCP_DISABLED'){$report.mcp='disabled';Write-Report $report;return};throw}
 if($Action -eq 'Check'){Write-Report $report;return}
 if($Action -eq 'Open'){
    $peer=if($Public){$target+'@public'}else{$target}
    $reply=Invoke-DesktopTool 'open_desktop_session' @{id=$peer}
    $meta=$reply.structuredContent
    if($meta.peerId -cnotin @($target,$peer) -or $meta.session -notmatch '^[a-fA-F0-9-]{36}$' -or $meta.actualSession -notmatch '^[a-fA-F0-9-]{36}$'){throw 'Unexpected peer response.'}
    $state=@{bindingStamp=$bindingStamp;context=[guid]::NewGuid().ToString('N');scope=$scope;abandoned=$false;owner=$owner;handle=$meta.session;actual=$meta.actualSession;created=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds();gate=$null;displays=@($meta.displays.index);public=[bool]$Public}
    Write-DeskState $state
    $report.context=$state.context
    $report.desktop=if($meta.connected){'connected_need_frame'}elseif($meta.needsPassword){'check_in_app_auth'}else{'opening'}
    $report.displays=@($meta.displays)
    $report.display=$meta.display
    Write-Report $report
    return
 }
 if($state.owner -cne $owner -or !$state.handle -or !$state.actual -or ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-$state.created) -notin (0..3600)){
    throw 'Old or changed process or expired session. Check and reopen.'
 }

 if($Action -eq 'Display'){
   if($Display -lt 0 -or $state.displays -notcontains $Display){throw 'Use a display index reported by a previous Open or Frame.'}
   $state.gate=$null;Write-DeskState $state
   $sel=Invoke-DesktopTool 'select_desktop_display' @{session=$state.handle;display=$Display}
   if($sel.structuredContent.display -ne $Display){throw 'Display change not confirmed.'}
   Write-Report @{display=$sel.structuredContent.display;next='Frame'}
   return
 }
 if($Action -eq 'Frame'){
   $state.gate=$null;Write-DeskState $state
   $frame=Read-DesktopFrame
   $m=$frame.meta
   $state.displays=@($m.displays.index)
   $response=[ordered]@{desktop='frame_received';display=$m.display;width=$m.width;height=$m.height;displays=@($m.displays);frameSha256=(Get-Sha $frame.png)}
   if($Image){
      $preview=Get-DesktopPreview $frame $Crop $PreviewWidth
      $bounds=if($Crop){$Crop}else{@(0,0,$m.width,$m.height)}
      $proof=[guid]::NewGuid().ToString('N').Substring(0,16)
      $state.gate=@{proof=$proof;time=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds();display=$m.display;width=$m.width;height=$m.height;bounds=$bounds;tiles=@(Get-FrameTiles $frame)}
      $response.ticket=$proof
      $response.region=$bounds
      $response.png=$preview
   }
   Write-DeskState $state
   Write-Report $response
   return
 }
 $gate=$state.gate
 if(!$gate -or !$Ticket -or $Ticket -cne $gate.proof -or ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-$gate.time) -notin (0..90)){throw 'A new remote Frame -Image is required for this action.'}
 $state.gate=$null;Write-DeskState $state
 $arg=@{session=$state.handle}
 switch($Action){
   'Click' {
      $area=$gate.bounds
      if($X -lt $area[0] -or $Y -lt $area[1] -or $X -ge ($area[0]+$area[2]) -or $Y -ge ($area[1]+$area[3])){throw 'Click is outside the inspected region.'}
      $tool='mouse_click'; $arg.x=$X; $arg.y=$Y; $arg.button=$Button; $arg.clicks=$Clicks
   }
   'Text' {
      if([string]::IsNullOrWhiteSpace($Text) -or $Text.Length -gt 180 -or $Text -match '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]'){throw 'Use a short single-line non-secret field.'}
      $tool='keyboard_input';$arg.text=$Text
   }
   'Key' {
      if(!$Key){throw 'Choose a named key.'}
      $tool='keyboard_hotkey'
      $arg.keys=@(switch($Key){'Undo'{'ctrl';'z'}'Find'{'ctrl';'f'}'Escape'{'esc'}default{$Key.ToLowerInvariant()}})
   }
   default {throw 'Unsupported desktop operation.'}
 }
 $fresh=Read-DesktopFrame
 if($fresh.meta.display -ne $gate.display -or $fresh.meta.width -ne $gate.width -or $fresh.meta.height -ne $gate.height){throw 'Display changed. Inspect it again.'}
 $now=@(Get-FrameTiles $fresh)
 if($now.Count -ne 360 -or $gate.tiles.Count -ne $now.Count){throw 'Preview guard failure.'}
 $delta=0
 for($k=0;$k -lt $now.Count;$k++){if($now[$k] -cne $gate.tiles[$k]){$delta++}}
 if($Action -eq 'Click'){
    $targetIndex=[int][Math]::Floor(15*$Y/$gate.height)*24+[int][Math]::Floor(24*$X/$gate.width)
    if($now[$targetIndex] -cne $gate.tiles[$targetIndex]){throw 'Clicked area changed. Inspect again.'}
 }
 if($delta -gt 5){throw 'Desktop changed. Inspect a new frame before sending input.'}
 if($owner -cne (Get-DeskOwner)){throw 'Listener changed. No input sent.'}
 if(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-$gate.time) -notin (0..90)){throw 'Input deadline expired during verification. Inspect again.'}
 $confirmation=Invoke-DesktopTool $tool $arg
 Write-Report @{action=$Action;sent=$true;effectVerified=$false;next='Frame';screenTilesChanged=$delta}
}finally{
 $mutex.ReleaseMutex()
 $mutex.Dispose()
}

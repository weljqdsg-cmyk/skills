#requires -Version 7.3
# Used only by the member branch of Test-LabOld. No installation, no system service.
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference=$false
. (Join-Path $PSScriptRoot 'LabMember.Common.ps1')
. (Join-Path $PSScriptRoot 'LabTransport.ps1')
$paths=Get-MemberPaths
Assert-MemberReady $paths
$cfg=Read-MemberRecord $paths.profile
$session=Get-LabMemberSession $paths $cfg
if($session.expires -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()){throw 'Member credential expired. Ask the administrator for renewal using the existing request.'}
if([Environment]::GetEnvironmentVariables().Keys |Where-Object {$_ -like 'ET_*'}){throw 'Unexpected EasyTier environment settings. Check the original profile.'}
Assert-MemberBundle $paths
$exe=Join-Path $paths.bin 'easytier-core.exe'
$cli=Join-Path $paths.bin 'easytier-cli.exe'
$ports=@(22023,31187)
$rpc='127.0.0.1:31187'
$remote=[Net.IPAddress]::Parse([string]$cfg.serverIP)
$local=[Net.IPAddress]::Parse([string]$cfg.memberIP)
foreach($a in @($remote,$local)){
 if($a.AddressFamily -ne 'InterNetwork' -or $a.GetAddressBytes()[0] -in 0,127){throw 'Unexpected virtual IP.'}
}
$profile=$session.etFile
$instance='lab-member-'+$cfg.pairingId.Substring(0,10)
$programArgs=@('--config-file',$profile,'--disable-env-parsing','--instance-name',$instance,'--hostname',$instance,
     '--no-tun','--private-mode','--latency-first','--disable-upnp','--disable-ipv6','--disable-relay-data',
     '--disable-quic-input','--disable-kcp-input','--udp-whitelist','0','--use-smoltcp','--bind-device=false',
     '--console-log-level','warn','--listeners','udp://0.0.0.0:0','--tcp-whitelist','0','--rpc-portal',$rpc,
     '--rpc-portal-whitelist','127.0.0.1/32','--ipv4',($local.ToString()+'/24'),
     '--port-forward',('tcp://127.0.0.1:22023/'+$remote.ToString()+':22'))
function Get-MemberListeners {
    @(Get-NetTCPConnection -LocalPort $ports -State Listen -ErrorAction SilentlyContinue)
}
function Confirm-MemberProcess($Listeners){
    if($Listeners.Count -ne 2 -or @($Listeners|Where-Object {$_.LocalAddress -ne '127.0.0.1' -or $_.OwningProcess -ne $Listeners[0].OwningProcess}).Count){throw 'Member ports are busy or not bound exclusively to loopback. Existing applications left intact.'}
    $owner=Get-CimInstance Win32_Process -Filter ('ProcessId = '+$Listeners[0].OwningProcess) -ErrorAction Stop
    if(!$owner -or $owner.ExecutablePath -ine $exe -or !$owner.CommandLine -or !$owner.CommandLine.Contains($profile) -or !$owner.CommandLine.Contains($instance) -or !$owner.CommandLine.Contains('--private-mode') -or !$owner.CommandLine.Contains('--disable-env-parsing') -or !$owner.CommandLine.Contains('--disable-relay-data')){
      throw 'Listener identity changed or an earlier invitation is still running. Confirm the old client is idle before restarting it.'
    }
}
$mutex=[Threading.Mutex]::new($false,'Local\LabOldMember-22023')
$started=$null
try{$got=$mutex.WaitOne(5000)}catch [Threading.AbandonedMutexException]{$got=$true}
if(!$got){$mutex.Dispose();throw 'Another connection check is active. Try again after it completes.'}
try{
   $items=@(Get-MemberListeners)
   if(!$items.Count){
     $si=[Diagnostics.ProcessStartInfo]::new($exe)
     $si.WorkingDirectory=$paths.device
     $si.UseShellExecute=$false
     $si.CreateNoWindow=$true
     foreach($a in $programArgs){$si.ArgumentList.Add($a)}
     $started=[Diagnostics.Process]::Start($si)
     $watch=[Diagnostics.Stopwatch]::StartNew()
     do{
       if($started.HasExited){throw 'EasyTier failed to start. Check the member configuration.'}
       Start-Sleep -Milliseconds 400
       $items=@(Get-MemberListeners)
       if($items.Count -eq 2){break}
     }while($watch.Elapsed.TotalSeconds -lt 15)
     if($items.Count -ne 2 -or $items[0].OwningProcess -ne $started.Id){throw 'Dedicated loopback listeners were not established.'}
   }
   Confirm-MemberProcess $items
   $wait=[Diagnostics.Stopwatch]::StartNew()
   do{
     $rows=@(& $cli -p $rpc -o json peer | ConvertFrom-Json -AsHashtable |Where-Object {$_['ipv4'] -eq $remote.ToString() -and $_['hostname'] -ceq 'lab-old-srv' -and $_['cost'] -match '^(p2p|relay\(2\))$'})
     if($LASTEXITCODE -eq 0 -and $rows.Count -eq 1){break}
     Start-Sleep -Milliseconds 850
   }while($wait.Elapsed.TotalSeconds -lt 32)
   if($LASTEXITCODE -or $rows.Count -gt 1){throw 'Cannot verify a unique EasyTier route.'}
   if(!$rows.Count){throw 'PeerUnavailable'}
   $verified=0
   # EasyTier omits false feature flags in verbose JSON.
   $public=@(& $cli -p $rpc -o json -v peer list |ConvertFrom-Json -AsHashtable |Where-Object {$_['route'] -and $_['route']['feature_flag'] -and $_['route']['feature_flag']['is_public_server'] -eq $true})
   if($LASTEXITCODE){throw 'Unable to verify relay identity.'}
   foreach($row in $public){
      foreach($link in $row.peer.conns){
        if($link.noise_remote_static_pubkey -cne $cfg.relayPin -or $link.secure_auth_level -cne 'PeerVerified'){throw 'RelayIdentityMismatch'}
        $verified++
      }
   }
   if($rows[0].cost -ceq 'relay(2)' -and $verified -lt 1){throw 'No trusted relay connection found.'}
   Confirm-MemberProcess @(Get-MemberListeners)
   $who=@(& $paths.ssh -T -n -F $session.sshConfig -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=15 -o ConnectionAttempts=1 lab-old whoami.exe 2>&1)
   if($LASTEXITCODE){throw (Get-LabFailure ($who -join ' '))}
   if($who.Count -ne 1 -or ([string]$who[0]).Trim() -ine ($session.server+'\'+$session.remoteUser)){throw 'UnexpectedRemoteIdentity'}
   [pscustomobject]@{ssh='OK';route=[string]$rows[0].cost}
}finally{
   if($started){$started.Dispose()}
   $mutex.ReleaseMutex()
   $mutex.Dispose()
}

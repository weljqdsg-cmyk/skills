# Local pairing. No remote commands are permitted by this function.
function Get-LabProfile {
    if(!$IsWindows){throw 'Windows with PowerShell 7.3 or later is required'}
    $paths=Get-MemberPaths
    Assert-MemberReady $paths
    if(!(Test-Path -LiteralPath $paths.profile -PathType Leaf)){throw 'Not enrolled. Use Join-LabOld.ps1 -Action Prepare on your own computer.'}
    Test-LabOrdinary $paths.sshDir
    $cfg=Read-MemberRecord $paths.profile
    $stamp=(Get-FileHash -LiteralPath $paths.profile).Hash
    if($cfg.Contains('memberSchema')){
        $s=Get-LabMemberSession $paths $cfg
        return [pscustomobject]@{
            server=$s.server;remoteUser=$s.remoteUser;jobs=$s.jobs;sshConfig=$s.sshConfig;expires=$s.expires
            member=$true;primary=22023;backup=22024;fileHash=$stamp;pinFile=$s.hosts
            pinHash=$cfg.hostsHash;ownerTag=$cfg.pairingId;launcher=$null
        }
    }
    foreach ($key in 'workstation','localUser','server','remoteUser','launcherDirectory','cmdSha256','scriptSha256') {
        if (!$cfg.ContainsKey($key) -or $cfg[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($cfg[$key])) {
            throw "Missing profile value: $key"
        }
    }
    if ($env:COMPUTERNAME -ine $cfg.workstation -or [Environment]::UserName -ine $cfg.localUser) {
        throw 'Use the Windows workstation and account that own this profile.'
    }
    if ($cfg.server -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,62}\z' -or
        $cfg.remoteUser -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,19}\z' -or
        $cfg.remoteUser -in @('Administrator','Guest','SYSTEM') -or
        $cfg.cmdSha256 -notmatch '\A[A-Fa-f0-9]{64}\z' -or $cfg.scriptSha256 -notmatch '\A[A-Fa-f0-9]{64}\z') {
        throw 'Unexpected server, user, or launcher digest in local profile.'
    }
    $base = $cfg.launcherDirectory
    if ($base -notmatch '\A[A-Za-z]:\\' -or $base -match '[%!"&|<>^\r\n]' -or
        ![IO.Path]::IsPathFullyQualified($base) -or !(Test-Path -LiteralPath $base -PathType Container) -or
        ((Get-Item -LiteralPath $base -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Use an absolute local launcher directory without shell metacharacters or junctions.'
    }
    $launcher = Join-Path $base 'Start-LabOld.cmd'
    $checks = @{
        'Start-LabOld.cmd' = $cfg.cmdSha256.ToUpperInvariant()
        'Start-LabOld.ps1' = $cfg.scriptSha256.ToUpperInvariant()
    }
    foreach ($name in $checks.Keys) {
        $path = Join-Path $base $name
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
            ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $checks[$name]) {
            throw "Launcher missing or changed. Review $name before using this skill."
        }
    }
    return [pscustomobject]@{
        server=$cfg.server;remoteUser=$cfg.remoteUser;jobs=(Join-Path $base '计算任务');sshConfig=$null;expires=$null
        member=$false;primary=22022;backup=22023;fileHash=$stamp;pinFile=$null;pinHash=$null
        ownerTag=('manual-'+$cfg.server+'-'+$cfg.remoteUser);launcher=$launcher
    }
}
function Assert-LabValid($Profile) {
    if($Profile.member -and $Profile.expires -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()){
        throw 'MemberExpired'
    }
}
function Get-LabConfigArgs($Profile) {
    if($Profile.member){'-F';[string]$Profile.sshConfig}
}
function Assert-LabSshOptions($Profile,[int]$Port) {
    Assert-LabValid $Profile
    if($Port -notin $Profile.primary,$Profile.backup){throw 'UnexpectedPort'}
    $exe=Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    Test-LabOrdinary $exe
    $extra=@(Get-LabConfigArgs $Profile)
    $opts=@(& $exe -G -T -p $Port @extra lab-old 2>$null)
    if($LASTEXITCODE){throw 'BadSshConfig'}
    foreach($line in 'hostname 127.0.0.1',"port $Port",('user '+$Profile.remoteUser),'hostkeyalias lab-old',
        'batchmode yes','identitiesonly yes','hostkeyalgorithms ssh-ed25519','passwordauthentication no',
        'preferredauthentications publickey','forwardagent no','clearallforwardings yes',
        'globalknownhostsfile none','permitlocalcommand no'){
        if($opts -notcontains $line){throw 'BadSshConfig'}
    }
    $pins=@($opts -match '^userknownhostsfile ')
    if($pins.Count -ne 1 -or !($opts -match '^stricthostkeychecking (true|yes)$') -or
       !($opts -match '^updatehostkeys (false|no)$') -or !($opts -match '^controlmaster (false|no)$') -or
       ($opts -match '^(proxycommand|proxyjump|localcommand|remotecommand|controlpath) ')){throw 'BadSshConfig'}
    $pin=($pins[0] -replace '^userknownhostsfile ','').Trim().Replace('/','\')
    if(![IO.Path]::IsPathFullyQualified($pin) -or $pin -notmatch '\A[A-Za-z]:\\'){throw 'InvalidHostPinFile'}
    Test-LabOrdinary $pin
    if($Profile.member){
        if($pin -ine $Profile.pinFile){throw 'HostPinFileChanged'}
        Assert-MemberFile $pin $Profile.pinHash
    }
    return (Get-FileHash -LiteralPath $pin).Hash
}
function Get-LabListener($Profile,[int]$Port,[string]$Image) {
    $rows=@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq $Port)
    if(!$rows.Count){return $null}
    if($rows.Count -ne 1 -or $rows[0].LocalAddress -cne '127.0.0.1'){throw 'UnexpectedListener'}
    $app=Get-Process -Id $rows[0].OwningProcess -ErrorAction Stop
    if(!$app.Path -or $app.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId){throw 'UnexpectedListener'}
    if($Port -eq $Profile.backup){
        if(!$Image -or $app.Path -ine $Image){throw 'UnexpectedListener'}
    }elseif($Port -eq $Profile.primary) {
        if($Profile.member){
            $paths=Get-MemberPaths
            if($app.Path -ine (Join-Path $paths.bin 'easytier-core.exe')){throw 'UnexpectedListener'}
            Assert-MemberFile $app.Path (Get-LabBundle).files['easytier-core.exe']
        }elseif($app.ProcessName -ine 'easytier-core'){throw 'UnexpectedListener'}
    }else{throw 'UnexpectedPort'}
    return [pscustomobject]@{pid=$app.Id;ticks=$app.StartTime.ToUniversalTime().Ticks;image=$app.Path}
}
function Get-LabFailure([string]$Message) {
    if($Message -match 'host key verification failed|identification has changed|fingerprint|no matching host key|possible DNS spoofing|offending .+ key|wrong server|unexpected host identity'){return 'HostIdentityMismatch'}
    if($Message -match 'permission denied|access denied|authentication fail|no supported authentication|too many authentication|bad owner|unprotected private key|bad permissions|signing failed|load key|publickey,password|credential expired'){return 'AuthenticationFailed'}
    if($Message -match 'configuration changed|unexpected profile|modified file|profile access|port .+ in use|identity did not match|belongs to a different process|cannot read the ssh alias|alias changed|settings changed'){return 'LocalIntegrityFailed'}
    if($Message -match 'relay public key did not match|pinned remote static pubkey mismatch|relay identity mismatch'){return 'RelayIdentityMismatch'}
    if($Message -match 'server not online yet|no verified connection to the configured relay'){return 'PeerUnavailable'}
    if($Message -match 'connection timed out|timed out during banner exchange|connection timeout|connection refused|connection reset|network is unreachable|no route to host|connection closed by|connection to .+ closed|operation timed out'){return 'TransientTransport'}
    return 'UnverifiedConnection'
}
function Get-LabPrimary($Profile) {
    if($Profile.member){
        $r=& (Join-Path $PSScriptRoot 'Start-LabMember.ps1')
        if($r.ssh -cne 'OK' -or $r.route -cnotin 'p2p','relay(2)'){throw 'UnexpectedRoute'}
        $route=$r.route
    }else{
        $launch=$Profile.launcher
        $start=@(& $launch check 2>&1)
        $expected=[regex]::Escape($Profile.server+'\'+$Profile.remoteUser)
        if($LASTEXITCODE -ne 0 -or !($start -match ('^SSH OK\s+'+$expected+'\s*$'))){throw (Get-LabFailure ($start -join ' '))}
        $cost=@($start | Where-Object {$_ -match '^Route: (p2p|relay\(2\))$'})
        if($cost.Count -ne 1){throw 'UnexpectedRoute'}
        $route=$cost[0].Substring(7)
    }
    $listener=Get-LabListener $Profile $Profile.primary ''
    if(!$listener){throw 'TransientTransport'}
    return @{route=$route;listener=$listener;opened=$false}
}

# Pairing metadata belongs only to this Windows user. No desktop control or password storage.
function Get-LabTunnelFile($Profile) {
    $base=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'LabOldTunnels'
    $tag=Get-MemberHash ([Text.Encoding]::UTF8.GetBytes($Profile.ownerTag))
    Join-Path $base ($tag+'.dpapi')
}
function Assert-LabRustDesk([string]$Path,[string]$Expected) {
    if($Path -notmatch '\A[A-Za-z]:\\' -or [IO.Path]::GetFileName($Path) -ine 'rustdesk.exe' -or
       ![IO.Path]::IsPathFullyQualified($Path)){throw 'InvalidRustDeskLocation'}
    Test-LabOrdinary $Path
    $digest=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if($Expected -and $digest -cne $Expected){throw 'RustDeskUpdatedRebind'}
    $signature=Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.GetNameInfo(
         [Security.Cryptography.X509Certificates.X509NameType]::SimpleName,$false) -cne 'Purslane'){throw 'RustDeskNotVerified'}
    return $digest
}
function Read-LabBinding($Profile) {
    $file=Get-LabTunnelFile $Profile
    if(!(Test-Path -LiteralPath $file -PathType Leaf)){return $null}
    Assert-MemberAccess (Split-Path -Parent $file)
    Test-LabOrdinary $file
    if((Get-Item -LiteralPath $file).Length -gt 16384){throw 'InvalidTunnelBinding'}
    try{
        $data=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($file),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        $pair=[Text.Encoding]::UTF8.GetString($data)|ConvertFrom-Json -AsHashtable
    }catch{throw 'InvalidTunnelBinding'}
    if($pair.schema -cne 'LabOld.Tunnel.1' -or $pair.owner -cne $Profile.ownerTag -or
       $pair.station -ine [Environment]::MachineName -or $pair.server -ine $Profile.server -or
       $pair.account -ine $Profile.remoteUser -or $pair.port -ne $Profile.backup -or
       $pair.pin -cnotmatch '\A[A-F0-9]{64}\z' -or $pair.hash -cnotmatch '\A[A-F0-9]{64}\z' -or
       $pair.autoOpen -isnot [bool] -or ($pair.autoOpen -and $pair.peer -cnotmatch '\A[0-9]{6,16}\z')){
        throw 'InvalidTunnelBinding'
    }
    return $pair
}
function Start-LabTunnelOnce($Profile,$Binding) {
    $base=Split-Path -Parent (Get-LabTunnelFile $Profile)
    $flag=Join-Path $base ('last-open-'+$Profile.backup+'.utc')
    if(Test-Path -LiteralPath $flag){
        Test-LabOrdinary $flag
        if(([DateTime]::UtcNow-[IO.File]::GetLastWriteTimeUtc($flag)).TotalSeconds -lt 90){throw 'TunnelPending'}
    }
    if(!$Binding.autoOpen -or [string]$Binding.peer -cnotmatch '\A[0-9]{6,16}\z'){throw 'TunnelNotOpen'}
    $null=Assert-LabRustDesk $Binding.image $Binding.hash
    $tmp=Join-Path $base ([guid]::NewGuid().ToString('N')+'.stamp')
    Write-MemberBytes $tmp ([byte[]]::new(0))
    [IO.File]::Move($tmp,$flag,$true)
    # Restore a previously paired port-forward window only. RustDesk handles its own login.
    try{
        Start-Process -FilePath $Binding.image -ArgumentList @('--port-forward',($Binding.peer+'@public')) -WindowStyle Hidden -WorkingDirectory (Split-Path -Parent $Binding.image) -ErrorAction Stop
    }catch{throw 'TunnelLaunchFailed'}
}
function Resolve-LabTunnel($Profile,[string]$Pin,[switch]$NoOpen) {
    Assert-LabValid $Profile
    $binding=Read-LabBinding $Profile
    if(!$binding){throw 'TunnelNotConfigured'}
    if($Pin -cne $binding.pin){throw 'HostPinFileChanged'}
    $null=Assert-LabRustDesk $binding.image $binding.hash
    $listener=Get-LabListener $Profile $Profile.backup $binding.image
    if($listener){return @{route='rustdesk';listener=$listener;opened=$false}}
    if($NoOpen -or !$binding.autoOpen){throw 'TunnelNotOpen'}
    $gate=[Threading.Mutex]::new($false,('Local\LabOldTunnel-'+$Profile.backup))
    $held=$false
    try {
        try{$held=$gate.WaitOne(23000)}catch [Threading.AbandonedMutexException]{$held=$true}
        if(!$held){throw 'TunnelPending'}
        $listener=Get-LabListener $Profile $Profile.backup $binding.image
        if($listener){return @{route='rustdesk';listener=$listener;opened=$false}}
        Start-LabTunnelOnce $Profile $binding
        $watch=[Diagnostics.Stopwatch]::StartNew()
        do{
            Start-Sleep -Milliseconds 450
            $listener=Get-LabListener $Profile $Profile.backup $binding.image
            if($listener){return @{route='rustdesk';listener=$listener;opened=$true}}
        }while($watch.Elapsed.TotalSeconds -lt 18)
        throw 'TunnelPending'
    }finally{
        if($held){$gate.ReleaseMutex()}
        $gate.Dispose()
    }
}

# Only the read-only preflight can change routes. A job never repeats a write on disconnect.
function Invoke-LabReadProbe($Profile,[string]$Mode,[int]$Port) {
$baseProbe = @'
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$ordinary=!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if(!$ordinary){throw 'Ordinary account required'}
if ($env:COMPUTERNAME -ine '__LAB_TARGET__' -or [Environment]::UserName -ine '__LAB_USER__') {throw 'Wrong server identity.'}
$casePath=Join-Path $env:USERPROFILE 'cases'
$caseItem=Get-Item -LiteralPath $casePath -Force
if (!$caseItem.PSIsContainer -or ($caseItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unexpected remote cases directory.'}
$null=Get-ChildItem -LiteralPath $casePath -ErrorAction Stop | Select-Object -First 1
$result=[ordered]@{ordinary=$ordinary;directoryReadable=$true;computer=$env:COMPUTERNAME;user=[Environment]::UserName;cases=$caseItem.FullName;freeGiB=[math]::Round([IO.DriveInfo]::new([IO.Path]::GetPathRoot($casePath)).AvailableFreeSpace/1GB,1);serverTime=(Get-Date).ToString('o')}
'@
$baseProbe = $baseProbe.Replace('__LAB_TARGET__', $Profile.server).Replace('__LAB_USER__', $Profile.remoteUser)
$extra = switch ($Mode) {
    'Status' {
        @'
$result.logicalProcessors=[Environment]::ProcessorCount
$result.visibleProcessCount=@(Get-Process -ErrorAction Stop | Where-Object {$_.ProcessName -match '^(MATLAB(?:Window)?|fluent|fl(?:uent)?_mpi[a-z0-9_]*|fl[0-9]+[a-z0-9_]*|cortex|fluent_[a-z0-9_]+|LabDetachedWorker)$'}).Count
'@
    }
    'Tools' {
        @'
$result.logicalProcessors=[Environment]::ProcessorCount
$result.visibleProcessCount=@(Get-Process -ErrorAction Stop | Where-Object {$_.ProcessName -match '^(MATLAB(?:Window)?|fluent|fl(?:uent)?_mpi[a-z0-9_]*|fl[0-9]+[a-z0-9_]*|cortex|fluent_[a-z0-9_]+|LabDetachedWorker)$'}).Count
$bins=@()
foreach ($tool in @('matlab.exe','fluent.exe')) {$item=Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1; if($item){$bins+=$item.Source}}
foreach ($var in @(Get-ChildItem Env: | Where-Object {$_.Name -match '^AWP_ROOT\d+$'})) {if($var.Value -match '^[A-Za-z]:\\'){$bins+=Join-Path $var.Value 'fluent\ntbin\win64\fluent.exe'}}
foreach ($root in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\MathWorks\MATLAB' -ErrorAction SilentlyContinue)) {$matlabRoot=(Get-ItemProperty -LiteralPath $root.PSPath -Name MATLABROOT -ErrorAction SilentlyContinue).MATLABROOT; if($matlabRoot -match '^[A-Za-z]:\\'){$bins+=Join-Path $matlabRoot 'bin\matlab.exe'}}
foreach ($pattern in @('\ANSYS Inc\v*\fluent\ntbin\win64\fluent.exe','\MATLAB\R*\bin\matlab.exe')) {$bins+=@(Get-Item -Path ($env:ProgramFiles+$pattern) -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)}
$bins=@($bins | Where-Object {$_ -match '^[A-Za-z]:\\' -and [IO.Path]::GetFileName($_) -in @('matlab.exe','fluent.exe')} | Sort-Object -Unique)
$result.programs=@(foreach ($bin in $bins) {if (Test-Path -LiteralPath $bin -PathType Leaf) {$exe=Get-Item -LiteralPath $bin;[pscustomobject]@{path=$bin;exists=$true;version=$exe.VersionInfo.ProductVersion}} else {[pscustomobject]@{path=$bin;exists=$false;version=$null}}})
'@
    }
    default { '$result.directoryReadable=$true' }
}
$probe = @($baseProbe.Trim(), $extra.Trim(), '$result | ConvertTo-Json -Depth 5 -Compress') -join '; '
$probe = $probe -replace '\r?\n', '; '
    if($probe.Contains('"') -or $probe.Contains('%') -or $probe.Length -gt 7300){throw 'UnsupportedProbe'}
    $command='powershell.exe -NoLogo -NoProfile -NonInteractive -Command "'+$probe+'"'
    $ssh=(Get-MemberPaths).ssh
    $flags=@(Get-LabConfigArgs $Profile)
    $out=@(& $ssh -T -n -p $Port @flags -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=20 -o ConnectionAttempts=1 -o ServerAliveInterval=10 -o ServerAliveCountMax=2 lab-old $command 2>&1)
    if($LASTEXITCODE){throw (Get-LabFailure ($out -join ' '))}
    if($out.Count -ne 1 -or $out[0] -isnot [string]){throw 'UnexpectedProbeResponse'}
    try{$data=ConvertFrom-Json -InputObject $out[0] -AsHashtable -ErrorAction Stop}catch{throw 'UnexpectedProbeResponse'}
    $want='\A[A-Za-z]:\\Users\\'+[regex]::Escape($Profile.remoteUser)+'\\cases\z'
    if($data.computer -ine $Profile.server -or $data.user -ine $Profile.remoteUser -or
       $data.cases -notmatch $want -or $data.directoryReadable -ne $true -or $data.ordinary -ne $true){
       throw 'UnexpectedRemoteIdentity'
    }
    return $data
}
function Test-LabSftpRead($Profile,[int]$Port,[string]$Expected) {
    $bin=Get-MemberPaths
    $options=@(Get-LabConfigArgs $Profile)
    $lines=@(@('cd cases','pwd','quit') | & $bin.sftp -P $Port -S $bin.ssh -b - @options -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=20 -o ConnectionAttempts=1 -o ServerAliveInterval=10 -o ServerAliveCountMax=2 lab-old 2>&1)
    if($LASTEXITCODE){throw (Get-LabFailure ($lines -join ' '))}
    $path=$Expected.Replace('\','/')
    $matchesFound=@($lines|Where-Object {([string]$_).Replace('\','/') -match ('^Remote working directory: /?'+[regex]::Escape($path)+'/?\s*$')})
    if($matchesFound.Count -ne 1){throw 'UnexpectedSftpHome'}
}
function Confirm-LabRoute($Profile,$Connection) {
    Assert-LabValid $Profile
    $now=Get-LabProfile
    if($Profile.fileHash -cne $now.fileHash -or $Connection.profileHash -cne $now.fileHash -or
       $Connection.computer -ine $now.server -or $Connection.user -ine $now.remoteUser -or
       $Connection.ssh -cne 'OK'){throw 'PairingChanged'}
    $image=''
    if($Connection.transport -ceq 'EasyTier' -and $Connection.route -cin 'p2p','relay(2)'){
        $port=$now.primary
    }elseif($Connection.transport -ceq 'RustDesk' -and $Connection.route -ceq 'rustdesk'){
        $port=$now.backup
        $bind=Read-LabBinding $now
        if(!$bind -or $bind.pin -cne $Connection.pin){throw 'TunnelBindingChanged'}
        $image=$bind.image
        $null=Assert-LabRustDesk $image $bind.hash
    }else{throw 'UnrecognisedTransport'}
    if($port -ne $Connection.port -or (Assert-LabSshOptions $now $port) -cne $Connection.pin){throw 'RouteChanged'}
    $owner=Get-LabListener $now $port $image
    if(!$owner -or $owner.pid -ne $Connection.listenerPid -or $owner.ticks -ne $Connection.listenerTicks){throw 'ListenerChanged'}
    return $port
}
function Get-LabConnection {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Profile,[ValidateSet('Check','Status','Tools','Sftp')][string]$Mode='Check',[switch]$NoOpen,[switch]$RequireSftp)
    Assert-LabValid $Profile
    $reason=$null
    $trusted=Assert-LabSshOptions $Profile $Profile.primary
    foreach($transport in 'EasyTier','RustDesk'){
        try{
            if($transport -ceq 'EasyTier'){
                $port=$Profile.primary
                $route=Get-LabPrimary $Profile
            }else{
                $port=$Profile.backup
                if((Assert-LabSshOptions $Profile $port) -cne $trusted){throw 'HostPinFileChanged'}
                $route=Resolve-LabTunnel $Profile $trusted -NoOpen:$NoOpen
            }
            $data=Invoke-LabReadProbe $Profile $Mode $port
            $data['mode']=$Mode
            $data['ssh']='OK'
            $data['transport']=$transport
            $data['route']=$route.route
            $data['port']=$port
            $data['fallbackReason']=$reason
            $data['listenerPid']=$route.listener.pid
            $data['listenerTicks']=$route.listener.ticks
            $data['tunnelOpened']=[bool]$route.opened
            $data['pin']=$trusted
            $data['profileHash']=$Profile.fileHash
            $null=Confirm-LabRoute $Profile $data
            if($Mode -eq 'Sftp' -or $RequireSftp){
                Test-LabSftpRead $Profile $port $data.cases
                $null=Confirm-LabRoute $Profile $data
                $data['sftp']='OK'
            }
            return $data
        }catch{
            $failure=$_.Exception.Message
            if($transport -ne 'EasyTier'){throw ("EasyTier: $reason. RustDesk: "+$failure)}
            if($failure -cnotin 'TransientTransport','PeerUnavailable','RelayIdentityMismatch'){throw}
            $reason=$failure
        }
    }
    throw 'NoVerifiedRoute'
}

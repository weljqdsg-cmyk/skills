#requires -Version 7.3
# Offline regression suite. No enrollment, listeners, connections, solver launch or desktop access.
[CmdletBinding()]
param([string]$Scratch=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$caseRoot=Join-Path $Scratch ('lab-old-qa-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $caseRoot
$repoRoot=Split-Path (Split-Path -Parent $PSScriptRoot) -Parent
$tools=Join-Path $repoRoot 'lab-old\scripts'
$count=0
function Confirm-Example([bool]$Condition,[string]$Note){
    if(!$Condition){throw "Check failed $Note"}
    $script:count++
}
function Confirm-Refusal([scriptblock]$Try,[string]$Expected){
    $errorText=$null
    try{$null=& $Try}catch{$errorText=$_.Exception.Message}
    Confirm-Example ($null -ne $errorText -and $errorText -match $Expected) "expected $Expected, received $errorText"
}
function Get-TestDefinition([string]$Path,[string]$Name){
    $errs=$null
    $parsed=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$null,[ref]$errs)
    if($errs.Count){throw 'Parse failed'}
    $def=$parsed.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $Name},$false)
    if(!$def){throw "Missing function $Name"}
    [scriptblock]::Create($def.Extent.Text)
}
foreach($file in (Get-ChildItem -LiteralPath $tools -Filter '*.ps1')){
    $errs=$null
    $null=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$errs)
    Confirm-Example ($errs.Count -eq 0) $file.Name
    $s=[IO.File]::ReadAllText($file.FullName)
    foreach($m in [regex]::Matches($s,"'([A-Za-z0-9._-]+\.(?:ps1|cs))'(?:=| )'([A-F0-9]{64})'")){
        $bytes=[Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText((Join-Path $tools $m.Groups[1].Value)).Replace(([string][char]13+[char]10),[string][char]10))
        Confirm-Example ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ceq $m.Groups[2].Value) $m.Groups[1].Value
    }
}
. (Join-Path $tools 'LabMember.Common.ps1')
. (Join-Path $tools 'LabTransport.ps1')
$control=Join-Path $tools 'Invoke-LabDetached.ps1'
foreach($n in 'Get-LabReadback','Assert-LabCapacity','Test-JobIdentity'){
    . (Get-TestDefinition $control $n)
}
. (Get-TestDefinition (Join-Path $tools 'LabJob.IO.ps1') 'Assert-SmallName')
$base=[pscustomobject]@{server='TEST-NODE';remoteUser='lm1234567890';member=$true;fileHash='A'*64;primary=22023;backup=22024
    pinFile=(Join-Path $caseRoot 'test-pin');sshConfig=(Join-Path $caseRoot 'test-config');expires=[DateTimeOffset]::UtcNow.AddHours(1).ToUnixTimeSeconds();pinHash=''}
# -G only expands an isolated configuration. No real host key or private key is used.
Write-MemberText $base.pinFile 'not a host key'
$base.pinHash=(Get-FileHash -LiteralPath $base.pinFile).Hash
$conf=@(
  'Host lab-old','    HostName 127.0.0.1','    Port 22023','    User lm1234567890',
  '    HostKeyAlias lab-old','    HostKeyAlgorithms ssh-ed25519',
  ('    UserKnownHostsFile "'+$base.pinFile.Replace('\','/')+'"'),
  '    StrictHostKeyChecking yes','    GlobalKnownHostsFile none','    UpdateHostKeys no',
  '    BatchMode yes','    IdentitiesOnly yes','    PreferredAuthentications publickey',
  '    PasswordAuthentication no','    ForwardAgent no','    ClearAllForwardings yes'
)
$conf|Set-Content -LiteralPath $base.sshConfig -Encoding utf8NoBOM
foreach($p in 22023,22024){Confirm-Example ((Assert-LabSshOptions $base $p) -ceq $base.pinHash) "SSH config $p"}
Confirm-Refusal {Assert-LabSshOptions $base 22} UnexpectedPort
$conf.Replace('StrictHostKeyChecking yes','StrictHostKeyChecking no')|Set-Content -LiteralPath $base.sshConfig -Encoding utf8NoBOM
Confirm-Refusal {Assert-LabSshOptions $base 22024} BadSshConfig
$conf|Set-Content -LiteralPath $base.sshConfig -Encoding utf8NoBOM
[IO.File]::AppendAllText($base.pinFile,'changed')
Confirm-Refusal {Assert-LabSshOptions $base 22024} 'Changed file'
foreach($row in @(
    @('Connection timed out','TransientTransport'),@('Relay identity mismatch','RelayIdentityMismatch'),
    @('Host key verification failed','HostIdentityMismatch'),@('permission denied (publickey)','AuthenticationFailed'),
    @('connection refused, wrong server','HostIdentityMismatch'),@('server not online yet','PeerUnavailable'),
    @('UNKNOWN','UnverifiedConnection'))){
    Confirm-Example ((Get-LabFailure $row[0]) -ceq $row[1]) $row[1]
}
& {
    $sim=@{issue='';backupChecks=0;secondaryIssue='';probeIssue='';sftpIssue='';readCount=0;pid=123;secondaryPin=$base.pinHash;sessionHash=$base.fileHash}
    function Get-LabProfile {$u=$base.psobject.Copy();$u.fileHash=$sim.sessionHash;return $u}
    function Assert-LabSshOptions($Profile,$Port){if($Port -eq 22024){return $sim.secondaryPin};$base.pinHash}
    function Get-LabListener($Profile,$Port,$Image){@{pid=$sim.pid;ticks=456;image='dummy'}}
    function Get-LabPrimary($Profile){if($sim.issue){throw $sim.issue};@{route='p2p';listener=(Get-LabListener);opened=$false}}
    function Read-LabBinding($Profile){@{image='dummy';pin=$base.pinHash;hash='ignored'}}
    function Assert-LabRustDesk($Path,$Expected){'mock'}
    function Resolve-LabTunnel($Profile,$Pin,[switch]$NoOpen){
        $sim.backupChecks++
        if(!$NoOpen){throw 'Test requires no GUI'}
        if($sim.secondaryIssue){throw $sim.secondaryIssue}
        @{route='rustdesk';listener=(Get-LabListener);opened=$false}
    }
    function Invoke-LabReadProbe($Profile,$Mode,$Port){
        if($sim.probeIssue -and $Port -eq $base.primary){throw $sim.probeIssue}
        @{user=$base.remoteUser;computer=$base.server;cases='C:\Users\lm1234567890\cases'}
    }
    function Test-LabSftpRead($Profile,$Port,$Expected){$sim.readCount++;if($sim.sftpIssue -and $Port -eq $base.primary){throw $sim.sftpIssue}}
    $r=Get-LabConnection $base -Mode Sftp -NoOpen
    Confirm-Example ($r.transport -eq 'EasyTier' -and $r.sftp -eq 'OK' -and $r.port -eq 22023 -and !$sim.backupChecks) 'primary'
    foreach($msg in 'TransientTransport','PeerUnavailable','RelayIdentityMismatch'){
        $sim.issue=$msg
        $r=Get-LabConnection $base -NoOpen
        Confirm-Example ($r.port -eq 22024 -and $r.transport -eq 'RustDesk' -and $r.fallbackReason -ceq $msg) $msg
    }
    $sim.pid++
    Confirm-Refusal {Confirm-LabRoute $base $r} 'ListenerChanged'
    $sim.pid--
    $sim.sessionHash='Z'*64
    Confirm-Refusal {Confirm-LabRoute $base $r} 'PairingChanged'
    $sim.sessionHash=$base.fileHash
    $sim.secondaryPin='x'
    Confirm-Refusal {Get-LabConnection $base -NoOpen} 'HostPinFileChanged'
    $sim.secondaryPin=$base.pinHash
    $sim.secondaryIssue='TunnelNotConfigured'
    Confirm-Refusal {Get-LabConnection $base -NoOpen} 'TunnelNotConfigured'
    $sim.secondaryIssue=''
    $prior=$sim.backupChecks
    foreach($msg in 'AuthenticationFailed','Unknown','UnexpectedListener','HostIdentityMismatch','LocalIntegrityFailed','UnexpectedRemoteIdentity','UnexpectedRoute'){
        $sim.issue=$msg
        Confirm-Refusal {Get-LabConnection $base -NoOpen} $msg
    }
    $expired=$base.psobject.Copy()
    $expired.expires=1
    Confirm-Refusal {Get-LabConnection $expired -NoOpen} MemberExpired
    Confirm-Example ($sim.backupChecks -eq $prior) 'fail closed'
    $sim.issue='';$sim.probeIssue='TransientTransport'
    $r=Get-LabConnection $base -NoOpen
    Confirm-Example ($r.port -eq 22024) 'fall back during read'
    $sim.probeIssue='';$sim.sftpIssue='TransientTransport'
    $r=Get-LabConnection $base -NoOpen -RequireSftp
    Confirm-Example ($r.port -eq 22024 -and $sim.readCount -eq 3) 'SFTP fallback'
    $sim.sftpIssue='';$r=Get-LabConnection $base -NoOpen
    Confirm-Example ($r.port -eq 22023) 'primary recovered'
}
$req=@{engine='Probe'}
$num='ld-20270101-120000-0123456789ab'
$stamp='F'*64
$reply=@{receipt=@{job=$num;token=$stamp;brokerPid=11;brokerTicks=123;pid=22;limits=2048;returned=0}
 state=@{job=$num;token=$stamp;pid=22;ticks=234;engine='Probe';phase='Running';independent=$true;code=$null;exported=$false}
 workerAlive=$true;brokerAlive=$false;solverLauncherAlive=$true}
$jobLocal=@{launch=$reply.receipt.Clone()}
function Get-Decision {Get-LabReadback $reply $jobLocal $req $num $stamp}
Confirm-Example (Get-Decision).canDisconnect 'independent'
$reply.brokerAlive=$true
Confirm-Example (!(Get-Decision).canDisconnect) 'broker still in session'
$reply.brokerAlive=$false
$reply.solverLauncherAlive=$false
Confirm-Example (!(Get-Decision).canDisconnect) 'child no longer live'
$reply.workerAlive=$false
Confirm-Example ((Get-Decision).handoff -eq 'NeedsReview') 'stale state'
$reply.state.phase='Exited';$reply.state.code=0;$reply.state.exported=$true
Confirm-Example ((Get-Decision).finished -and (Get-Decision).handoff -ceq 'Completed') 'finished'
$reply.state.pid=44
Confirm-Refusal {Get-Decision} 'Worker identity changed'
$reply.state.pid=22;$reply.receipt.token='X'
Confirm-Refusal {Get-Decision} 'Unexpected handoff'
$reply.receipt=$null;$reply.state=$null
Confirm-Example (!(Get-Decision).canDisconnect) 'no state'
Confirm-Refusal {Assert-LabCapacity @{visibleProcessCount=40;logicalProcessors=64} 1} 'SERVER_BUSY'
Confirm-Refusal {Assert-LabCapacity @{visibleProcessCount=0;logicalProcessors=8} 16} 'CORE_LIMIT'
Assert-LabCapacity @{visibleProcessCount=0;logicalProcessors=8} 8
foreach($f in '../x.out','mesh.cas.h5','trial.mat.log','a.exe.txt','a//log.csv','.ssh/key.txt','known_hosts.txt','CON.txt'){
    Confirm-Refusal {Assert-SmallName $f} 'Only named|Bad relative'
}
Assert-SmallName 'results/温度.csv'
Test-JobIdentity $num
Confirm-Refusal {Test-JobIdentity '../other'} 'Bad job'
$compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$runner=Join-Path $caseRoot 'WorkerSpec.exe'
$references=@('/noconfig','/nologo','/target:exe','/platform:x64','/optimize+','/warnaserror+','/r:System.dll','/r:System.Core.dll','/r:System.Web.Extensions.dll','/r:System.IO.Compression.dll','/r:System.IO.Compression.FileSystem.dll')
$oldLib=$env:LIB
try{
    $env:LIB=''
    & $compiler @references ('/out:'+$runner) '/main:LabOld.Offline.SpecTests' (Join-Path $tools 'LabDetachedWorker.cs') (Join-Path $PSScriptRoot 'WorkerSpec.cs')
    if($LASTEXITCODE){throw 'C# compile failed'}
}finally{$env:LIB=$oldLib}
& $runner
if($LASTEXITCODE){throw 'Worker checks failed'}
"OFFLINE_OK checks=$count scratch=$caseRoot"

#requires -Version 7.3
# Per-user controller. No live SSH worker is kept after the one-shot server handoff.
[CmdletBinding()]
param(
 [Parameter(Mandatory)][ValidateSet('Probe','Validate','Submit','List','Status','Fetch','Logs')][string]$Action,
 [ValidatePattern('^ld-[0-9]{8}-[0-9]{6}-[0-9a-f]{12}$')][string]$Job,
 [ValidateSet('MATLAB','Fluent','Probe')][string]$Engine,
 [string]$Source,[string]$Entry,[string]$Version,
 [ValidateSet('2d','2ddp','3d','3ddp')][string]$Model,
 [ValidateRange(1,48)][int]$Cores,
 [string[]]$Files=@(),
 [switch]$NoOpen
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference=$false
$components=[ordered]@{
    'LabMember.Common.ps1'='E5C43AB831E9576099A1E78FD7617A61BF0090CF459686E8F0859BAD8BB428E4'
    'Start-LabMember.ps1'='04DDBCE573EFC4DD7E2391FD5D451F0ADE6C6046592676F78FDD04DC340B04ED'
    'LabTransport.ps1'='8CA3880276FE2376CDC6FD3D41D10EC12608E386BACAA1AAD0F5A2FC77FCBA57'
}
function Assert-LabSource([string]$Name,[string]$Digest){
    $item=Get-Item -LiteralPath (Join-Path $PSScriptRoot $Name) -Force
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Length -gt 512KB){throw 'Unexpected component'}
    $bytes=[Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($item.FullName).Replace(([string][char]13+[char]10),[string][char]10))
    if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $Digest){throw "Changed component: $Name. Install the complete release."}
}
foreach($entryName in $components.Keys){Assert-LabSource $entryName $components[$entryName]}
. (Join-Path $PSScriptRoot 'LabMember.Common.ps1')
. (Join-Path $PSScriptRoot 'LabTransport.ps1')
Assert-LabSource 'LabJob.IO.ps1' '3CC5800CD6E8C89A364DD87179DB4322062D61A7B4495E2196BE6E75A0144252'
. (Join-Path $PSScriptRoot 'LabJob.IO.ps1')

$justSubmitted=$false
if($Action -in 'Fetch','Logs','Status' -and !$Job){throw 'Use an existing ld- job number.'}
if($Action -in 'Fetch','Logs','Status','List' -and $Files.Count){throw 'Reports are declared during Submit. Fetch retrieves the committed selection.'}
function Select-Program($Info,[string]$Kind,[string]$Release) {
    $file=if($Kind -eq 'MATLAB'){'matlab.exe'}else{'fluent.exe'}
    $progs=@($Info.programs|Where-Object {$_.exists -and [IO.Path]::GetFileName($_.path) -ieq $file -and (!$Release -or $_.version -eq $Release)})
    if ($progs.Count -ne 1) {throw 'Specify one installed product version from Test-LabOld.ps1 -Mode Tools.'}
    if ($progs[0].path -notmatch '^[A-Za-z]:\\[a-zA-Z0-9 ._\\()-]+\.exe$') {throw 'Unrecognised solver path.'}
    return $progs[0]
}
function New-LabWorker([string]$Folder) {
    $sourcePath=Join-Path $PSScriptRoot 'LabDetachedWorker.cs'
    $sourceHash='99ED43253567AF5AFFA27E4E5B8691C475CEFB7E03947A4C71B660A8006BDE92'
    Assert-LabSource 'LabDetachedWorker.cs' $sourceHash
    $sourceBytes=$utf8.GetBytes([IO.File]::ReadAllText($sourcePath).Replace(([string][char]13+[char]10),[string][char]10))
    if((Get-MemberHash $sourceBytes) -cne $sourceHash){throw 'Source changed during staging'}
    $sourceCopy=Join-Path $Folder 'LabDetachedWorker.cs'
    Write-MemberBytes $sourceCopy $sourceBytes
    Assert-MemberFile $sourceCopy $sourceHash
    $compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if(!(Test-Path -LiteralPath $compiler -PathType Leaf)){throw 'Install Windows .NET Framework 4.8 before submitting.'}
    Assert-PlainPath $compiler
    $exe=Join-Path $Folder 'LabDetachedWorker.exe'
    if(Test-Path -LiteralPath $exe){throw 'Unexpected worker'}
    $si=[Diagnostics.ProcessStartInfo]::new($compiler)
    $si.WorkingDirectory=$Folder
    $si.UseShellExecute=$false
    $si.CreateNoWindow=$true
    $si.RedirectStandardOutput=$true
    $si.RedirectStandardError=$true
    [void]$si.Environment.Remove('LIB')
    foreach($a in @('/noconfig','/nologo','/target:exe','/platform:x64','/optimize+','/warnaserror+',
        '/r:System.dll','/r:System.Core.dll','/r:System.Web.Extensions.dll','/r:System.IO.Compression.dll','/r:System.IO.Compression.FileSystem.dll',
        ('/out:'+$exe),$sourceCopy)){$si.ArgumentList.Add($a)}
    $p=[Diagnostics.Process]::Start($si)
    try{
        $stdout=$p.StandardOutput.ReadToEndAsync()
        $stderr=$p.StandardError.ReadToEndAsync()
        if(!$p.WaitForExit(60000)){throw 'Compiler timed out. No remote writes.'}
        if($p.ExitCode){throw "Local .NET compiler failed. No remote writes. $($stdout.Result) $($stderr.Result)"}
    }finally{$p.Dispose()}
    Assert-PlainPath $exe
    return (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
}
function Assert-LabCapacity($Info,[int]$Requested) {
    if($Info.visibleProcessCount -isnot [int] -and $Info.visibleProcessCount -isnot [long]){throw 'Unverified server occupancy.'}
    if($Info.visibleProcessCount -ne 0){throw 'SERVER_BUSY. Other solver or worker processes are present. No job submitted.'}
    if($Requested -lt 1 -or $Requested -gt $Info.logicalProcessors){throw 'CORE_LIMIT. Choose a smaller authorized core count.'}
}
function Assert-LabJobFolder {
    $anchor=$root
    while(!(Test-Path -LiteralPath $anchor -PathType Container)){
        $anchor=[IO.Path]::GetDirectoryName($anchor)
        if(!$anchor){throw 'Missing drive or invalid task location'}
    }
    Assert-PlainPath $anchor
    if(!(Test-Path -LiteralPath $root)){[void][IO.Directory]::CreateDirectory($root)}
    Assert-PlainPath $root
}
function Get-LabReadback($Stat,$Local,$Request,[string]$Number,[string]$Stamp){
    $h=$Stat.receipt
    $r=$Stat.state
    if($h -and ($h.job -cne $Number -or $h.token -cne $Stamp -or $h.returned -ne 0 -or $h.pid -lt 1 -or
        $h.brokerPid -lt 1 -or $h.brokerTicks -lt 1 -or ($h.limits -band 0x0800) -eq 0)){throw 'Unexpected handoff receipt'}
    if($h -and $Local -and $Local.launch -and ($h.pid -ne $Local.launch.pid -or
        $h.brokerPid -ne $Local.launch.brokerPid -or $h.brokerTicks -ne $Local.launch.brokerTicks)){throw 'Handoff identity changed'}
    $status='PendingVerification'
    $ready=$false
    $finished=$false
    if($r){
        if($r.job -cne $Number -or $r.token -cne $Stamp -or $r.engine -cne $Request.engine -or $r.independent -ne $true -or
           $r.pid -lt 1 -or $r.ticks -lt 1 -or ($h -and $h.pid -ne $r.pid)){throw 'Worker identity changed'}
        if($Stat.workerAlive -isnot [bool] -or $Stat.brokerAlive -isnot [bool] -or $Stat.solverLauncherAlive -isnot [bool]){throw 'Incomplete process status'}
        $ended=$r.phase -cin 'Exited','ReviewOutputs','SolverError','SetupError','NeedsReview'
        $finished=[bool]($ended -and !$Stat.workerAlive -and !$Stat.solverLauncherAlive)
        if($h -and !$Stat.brokerAlive -and $Stat.workerAlive -and $r.phase -ceq 'Running' -and $Stat.solverLauncherAlive){
            $status='ServerRunning'
            $ready=$true
        }elseif($finished -and $r.phase -ceq 'Exited' -and $r.code -eq 0 -and $r.exported -eq $true){
            $status='Completed'
        }elseif($finished -or ($r.phase -cin 'Starting','Running','Collecting','Preparing' -and !$Stat.workerAlive)){
            $status='NeedsReview'
        }
    }
    return [ordered]@{handoff=$status;canDisconnect=$ready;finished=$finished;receiptVerified=[bool]$h}
}
function New-JobUpload([IO.DirectoryInfo]$SourceDir,[array]$Items,[string]$Zip) {
  $prefix=$SourceDir.FullName.TrimEnd('\')+'\'
  $list=$Items;$archive=$Zip
    # Use only the enumerated inputs. Refuse links, changed files, and stale output names.
    $package=[IO.Compression.ZipFile]::Open($archive,[IO.Compression.ZipArchiveMode]::Create,$utf8)
    try{
        foreach($item in $list){
            $relative=$item.FullName.Substring($prefix.Length).Replace('\','/')
            $now=Get-Item -LiteralPath $item.FullName -Force
            if($now.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.PSIsContainer -ne $now.PSIsContainer){throw 'Staging tree changed.'}
            if($item.PSIsContainer){[void]$package.CreateEntry($relative+'/');continue}
            if($item.Length -ne $now.Length -or $item.LastWriteTimeUtc -ne $now.LastWriteTimeUtc){throw "Changed input: $relative"}
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($package,$item.FullName,$relative,[IO.Compression.CompressionLevel]::Fastest)
        }
    }finally{$package.Dispose()}
}
function Test-JobIdentity([string]$value){if($value -cnotmatch '\Ald-[0-9]{8}-[0-9]{6}-[a-f0-9]{12}\z'){throw 'Bad job identifier.'}}

if($Action -eq 'List' -and !(Test-Path -LiteralPath $root)){'[]';return}
if($Action -eq 'List'){Assert-PlainPath $root}
if($Action -eq 'List'){
 $all=@(foreach($folder in (Get-ChildItem -LiteralPath $root -Directory -Filter 'ld-*'|Sort-Object Name -Descending|Select-Object -First 80)){
   Test-JobIdentity $folder.Name; Assert-PlainPath $folder.FullName
   $m=Read-Record (Join-Path $folder.FullName 'job.json')
   if(!$m -or $m.id -cne $folder.Name -or $m['owner'] -cne $profileInfo.ownerTag -or $m['server'] -ine $profileInfo.server){continue}
   $receipt=Read-Record (Join-Path $folder.FullName 'receipt.json')
   $r=Read-Record (Join-Path $folder.FullName 'status.json')
   [pscustomobject]@{job=$m.id;engine=$m.engine;version=$m.version;entry=$m.entry;submitted=$m.submitted;lastKnown=if($r){$r.phase}elseif($receipt){$receipt.stage}else{'PendingVerification'}}
 })
 ConvertTo-Json -InputObject $all -Compress -Depth 5
 return
}
if($Action -in @('Submit','Validate','Probe')){
 if($Job){throw 'New jobs use a fresh job number.'}
 if($Action -eq 'Probe'){
    if($Engine -or $Source -or $Entry -or $Model -or $Cores -or $Version -or $Files.Count){throw 'Probe only runs the fixed arithmetic test.'}
    $Engine='Probe';$Entry='';$Cores=1;$Version='';$wanted=@('summary.csv');$size=0L;$list=@();$filesIn=@();$Source=''
 }else{
    if($Engine -eq 'Probe' -or !$Source -or !$Entry -or !$Engine -or !$Version){throw 'Validate with Engine, Version, Source and Entry.'}
    if($Files.Count -gt 32){throw 'Choose up to 32 reports.'}
    if($Entry -match '[\r\n]' -or $Entry -match '^(?:con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\.|$)'){throw 'Invalid entry'}
    if($Entry.Length -gt 95){throw 'Shorten the entry filename.'}
    if($Engine -eq 'MATLAB') {
        if($Entry -cnotmatch '^[A-Za-z][A-Za-z0-9_]{0,62}\.m$' -or $Model -or $Cores -gt 1){throw 'Use a top-level .m entry name. This MATLAB workflow is single-threaded.'}
        $Cores=1
    } elseif (!$Version -or !$Model -or !$Cores -or $Entry -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*\.jou$'){
        throw 'Fluent needs Version, Model, Cores and a simple top-level .jou file.'
    }
    $sourceDir=Get-Item -LiteralPath $Source -Force
    if(!$sourceDir.PSIsContainer -or $sourceDir.FullName.Length -lt 4){throw 'Use a prepared input directory, not an entire drive.'}
    Assert-PlainPath $sourceDir.FullName
    $prefix=$sourceDir.FullName.TrimEnd('\')+'\'
    if(($root.TrimEnd('\')+'\').StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or $prefix.StartsWith(($root.TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'Input folder includes the job registry.'}
    if(!(Test-Path -LiteralPath (Join-Path $prefix $Entry) -PathType Leaf)){throw 'Entry file missing.'}
    $list=@(Get-ChildItem -LiteralPath $prefix -Recurse -Force)
    $reserve=@('ld.stdout.log','ld.stderr.log','ld.matlab.log','lc.stdout.log','lc.stderr.log','lc.matlab.log')
    foreach($item in $list){
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'No links or junctions in the input tree.'}
        if($item.Name -in $reserve -or $item.Name -match '^(\.git|\.ssh|\.env(?:\..*)?|id_(?:dsa|ecdsa|rsa|ed25519)(?:_sk)?(?:\..*)?|\.aws|\.codex|\.gnupg|\.netrc|\.npmrc|credentials(?:\..*)?|known_hosts|authorized_keys|lab-old-skill\.json|LabOld\.request.*\.json|recipient\.dpapi|member\.toml)$|\.(?:pfx|pem|key|p12|ppk|kdbx|dpapi|labold)$'){throw "Remove private or reserved items from the staging copy: $($item.Name)"}
        if($item.Name -match '^[ ]|[. ]$|^(?:con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\.|$)'){throw 'Invalid input filename'}
        if($item.FullName.Substring($prefix.Length).Length -gt 165){throw 'Shorten an overlong input path.'}
    }
    $filesIn=@($list|Where-Object {!$_.PSIsContainer})
    $size=[int64](($filesIn|Measure-Object -Property Length -Sum).Sum)
    if($size -le 0 -or $size -gt 128GB -or $list.Count -gt 100000){throw 'Check input size/count'}
    $wanted=@(foreach($filename in $Files){Assert-SmallName $filename; $filename})
    if($wanted.Count -ne @($wanted | Sort-Object -Unique).Count){throw 'Duplicate output names.'}
    foreach($name in $wanted) {
        if (Test-Path -LiteralPath (Join-Path $prefix $name)){throw "Requested output already exists in the source. Use a fresh output name: $name"}
    }
    if ($Action -eq 'Validate') {
        [ordered]@{source=$sourceDir.FullName;entry=$Entry;engine=$Engine;inputFiles=$filesIn.Count;inputBytes=$size;expectedOutputs=$wanted;localOnly=$true}|ConvertTo-Json -Compress -Depth 4
        return
    }

    $Source=$sourceDir.FullName
 }
 if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt (1.04*$size+1GB)){throw 'Insufficient space for local staging.'}
 $info=Confirm-LabTarget
 Assert-LabCapacity $info $Cores
 Assert-LabJobFolder
 $programPath=''
 if($Engine -ne 'Probe'){
   $chosen=Select-Program $info $Engine $Version
   $programPath=$chosen.path
   if($Version -cne $chosen.version){throw 'Recheck application version.'}
 }
 if(($info.freeGiB*1GB) -lt (2.1*$size+1GB)){throw 'Insufficient space on old server.'}
 $Job='ld-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,12)
 Test-JobIdentity $Job
 $dir=Join-Path $root $Job
 [void](New-Item -ItemType Directory -Path $dir -ErrorAction Stop); Assert-PlainPath $dir
 $build=New-LabWorker $dir
 $archive=Join-Path $dir 'input.zip'
 $hash='';$need=1GB
 if($Engine -ne 'Probe'){
   New-JobUpload $sourceDir $list $archive
   $hash=(Get-FileHash -LiteralPath $archive).Hash
   $need+=$size+(Get-Item -LiteralPath $archive).Length
 }
 $req=[ordered]@{id=$Job;engine=$Engine;version=$Version;program=$programPath;model=$Model;cores=$Cores;entry=$Entry;files=@($wanted);inputBytes=[long]$size;hash=$hash;target=$info.computer;account=$info.user}
 $manifest=Join-Path $dir 'request.json'
 Write-Record $manifest $req
 $token=(Get-FileHash -LiteralPath $manifest).Hash
 $meta=[ordered]@{id=$Job;owner=$profileInfo.ownerTag;server=$profileInfo.server;submitted=(Get-Date).ToUniversalTime().ToString('o');source=$Source;engine=$Engine;entry=$Entry;version=$Version;cores=$Cores;model=$Model;files=@($wanted);inputBytes=$size;count=$filesIn.Count;inputHash=$hash;token=$token;build=$build;remote=$info.cases+'\'+$Job+'\work'}
 Write-Record (Join-Path $dir 'job.json') $meta
 $receipt=[ordered]@{job=$Job;local=$dir;remote=$meta.remote;submitted=$meta.submitted;stage='Creating';transport=$info.transport;launch=$null}
 $rp=Join-Path $dir 'receipt.json';Write-Record $rp $receipt
 try {
  $prepare=@'
if(Test-Path -LiteralPath $dir){throw 'Job exists'}
if(@(Get-Process -ErrorAction Stop | Where-Object {$_.ProcessName -match '^(MATLAB(?:Window)?|fluent|fl(?:uent)?_mpi[a-z0-9_]*|fl[0-9]+[a-z0-9_]*|cortex|fluent_[a-z0-9_]+|LabDetachedWorker)$'}).Count){throw 'SERVER_BUSY'}
if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt __NEED__){throw 'Server free space'}
if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Ordinary account only'}
$null=New-Item -ItemType Directory -Path $dir
CheckPath $dir
[pscustomobject]@{ok=$true}|ConvertTo-Json -Compress
'@
  $answer=Invoke-LabRemote ($prepare.Replace('__NEED__',[string]$need))
  if(!$answer.ok){throw 'No job directory'}
  $receipt.stage='Uploading';Write-Record $rp $receipt
  $uploads=@('put LabDetachedWorker.exe LabDetachedWorker.exe','put request.json request.json')
  if($Engine -ne 'Probe'){$uploads+=@('put input.zip input.zip')}
  Invoke-LabSftp $uploads
  $receipt.stage='CheckBeforeRetry';Write-Record $rp $receipt
  $execute=@'
function ConfirmFile([string]$name,[string]$expected){$path=Join-Path $dir $name;CheckPath $path;if((Get-FileHash -LiteralPath $path).Hash -cne $expected){throw 'Staging mismatch'}}
if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Ordinary account only'}
ConfirmFile 'LabDetachedWorker.exe' '__BUILD__'
ConfirmFile 'request.json' '__TOKEN__'
if('__HASH__'){ConfirmFile 'input.zip' '__HASH__'}
foreach($file in @('claimed','submitted','state.json','work','export','handoff.json')){if(Test-Path -LiteralPath (Join-Path $dir $file)){throw 'Existing job, do not launch twice'}}
$runner=Join-Path $dir 'LabDetachedWorker.exe'
$utc=[datetime]::UtcNow.ToString('o')
$dat=@(& $runner '__TOKEN__' submit)
if($LASTEXITCODE -or $dat.Count -ne 1){throw 'One-shot startup not confirmed'}
$reply=ConvertFrom-Json -InputObject $dat[0]
$receipt=[pscustomobject]@{job='__ID__';token='__TOKEN__';returned=[int]$reply.returned;pid=$reply.pid;limits=$reply.limits;serverSent=$utc;serverReply=[datetime]::UtcNow.ToString('o');brokerPid=$PID;brokerTicks=(Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks}
$raw=$receipt|ConvertTo-Json -Compress
[IO.File]::WriteAllText((Join-Path $dir 'handoff.json'),$raw)
Write-Output $raw
'@
  $reply=Invoke-LabRemote ($execute.Replace('__BUILD__',$build).Replace('__TOKEN__',$token).Replace('__HASH__',$hash).Replace('__ID__',$Job))
  $receipt['sshReturnedAt']=[datetime]::UtcNow.ToString('o')
  $receipt.launch=$reply
  if($reply.job -cne $Job -or $reply.token -cne $token -or $reply.returned -ne 0 -or !$reply.pid){$receipt.stage='LaunchFailed';Write-Record $rp $receipt;throw 'Windows refused one-shot job. Inspect receipt.'}
  $receipt.stage='PendingVerification';Write-Record $rp $receipt
  if($hash -and (Test-Path -LiteralPath $archive -PathType Leaf)){
    Assert-PlainPath $archive
    if((Get-Item -LiteralPath $archive).DirectoryName -eq $dir -and (Get-FileHash -LiteralPath $archive).Hash -ceq $hash){Remove-Item -LiteralPath $archive}
  }
  # The submission SSH has returned. Only read state over a fresh SSH command now.
  $justSubmitted=$true
  $Action='Status'
 }catch{throw ("Job $Job, stage "+$receipt.stage+". Check Status before resubmitting. "+$_.Exception.Message)}
}

Test-JobIdentity $Job
$dir=Join-Path $root $Job
Assert-PlainPath $dir
$meta=Read-Record (Join-Path $dir 'job.json')
$localRequest=Join-Path $dir 'request.json'
Assert-PlainPath $localRequest
if(!$meta -or $meta.id -cne $Job -or $meta['owner'] -cne $profileInfo.ownerTag -or $meta['server'] -ine $profileInfo.server -or $meta.token -cne (Get-FileHash -LiteralPath $localRequest).Hash){throw 'Inconsistent local job identity.'}
$req=Read-Record $localRequest
if(!$req -or $req.id -cne $Job -or $req.target -ine $profileInfo.server -or $req.account -ine $profileInfo.remoteUser){throw 'No matching request.'}
$receipt=Read-Record (Join-Path $dir 'receipt.json')
function Assert-RemoteState($Data) {
 if(!$Data -or $Data.job -cne $Job -or $Data.token -cne $meta.token -or $Data.schema -ne 1 -or $Data.engine -cne $req.engine){throw 'Stale or unexpected job record.'}
 if($receipt -and $receipt.launch -and $receipt.launch.pid -ne $Data.pid){throw 'Unexpected process identity.'}
 if($Data.phase -notin @('Preparing','Starting','Running','Collecting','Exited','NeedsReview','ReviewOutputs','SolverError','SetupError')){throw 'Unexpected phase.'}
}
if(!$justSubmitted){$null=Confirm-LabTarget}
$probe=@'
function ReadMeta([string]$name){$p=Join-Path $dir $name;if(Test-Path -LiteralPath $p -PathType Leaf){CheckPath $p;if((Get-Item -LiteralPath $p).Length -gt 65536){throw 'Large record'};return ([IO.File]::ReadAllText($p)|ConvertFrom-Json)}}
function Live([int]$idn,[long]$ticks){if(!$idn -or !$ticks){return $false};$p=Get-Process -Id $idn -ErrorAction SilentlyContinue;return [bool]($null -ne $p -and $p.StartTime -and $p.StartTime.ToUniversalTime().Ticks -eq $ticks)}
$s=ReadMeta 'state.json'
$h=ReadMeta 'handoff.json'
if($null -eq $s){$s=$null}
if($null -eq $h){$h=$null}
$exists=Test-Path -LiteralPath $dir -PathType Container
$log=Join-Path $work 'ld.stdout.log'
$last=$null
if(Test-Path -LiteralPath $log -PathType Leaf){CheckPath $log; $i=Get-Item -LiteralPath $log; $last=[pscustomobject]@{bytes=$i.Length;utc=$i.LastWriteTimeUtc.ToString('o')}}
[pscustomobject]@{exists=$exists;serverUtc=[datetime]::UtcNow.ToString('o');receipt=$h;state=$s;workerAlive=(Live $s.pid $s.ticks);solverLauncherAlive=(Live $s.solverPid $s.solverTicks);brokerAlive=(Live $h.brokerPid $h.brokerTicks);log=$last}|ConvertTo-Json -Compress -Depth 8
'@
try{
    $stat=Invoke-LabRemote $probe
    if($justSubmitted){
        for($k=0;$k -lt 3 -and (!$stat.state -or $stat.brokerAlive -or $stat.state.phase -in 'Preparing','Starting');$k++){
            Start-Sleep -Milliseconds 900
            $stat=Invoke-LabRemote $probe
        }
    }
}catch{throw ("Job $Job. Readback failed. Use Status only. "+$_.Exception.Message)}
$decision=Get-LabReadback $stat $receipt $req $Job $meta.token
if(!$stat.state -or !$stat.state.Contains('job')){
 [ordered]@{job=$Job;handoff=$decision.handoff;canDisconnect=$false;finished=$false;transport=$script:labLink.transport;remote=$stat;notice='No worker state yet. Verify the handoff before any rerun.'}|ConvertTo-Json -Compress -Depth 7
 return
}
$r=$stat.state
Assert-RemoteState $r
if($justSubmitted){
 $receipt.stage=$decision.handoff
 Write-Record (Join-Path $dir 'receipt.json') $receipt
}
Write-Record (Join-Path $dir 'status.json') $r
Write-Record (Join-Path $dir 'remote-check.json') $stat
if($Action -eq 'Status'){
 [ordered]@{job=$Job;handoff=$decision.handoff;canDisconnect=$decision.canDisconnect;finished=$decision.finished;receiptVerified=$decision.receiptVerified;transport=$script:labLink.transport;remote=$stat;local=$dir}|ConvertTo-Json -Depth 8 -Compress
 return
}

if($Action -eq 'Logs'){
 # Read only pre-capped log snapshots. No native solver files, or live inputs.
 $peek=@'
$stateFile=Join-Path $dir 'state.json'
CheckPath $stateFile
if((Get-Item -LiteralPath $stateFile).Length -gt 65536){throw 'Unexpected state size'}
$current=[IO.File]::ReadAllText($stateFile)|ConvertFrom-Json
if($current.job -cne '__ID__' -or $current.token -cne '__TOKEN__'){throw 'Unexpected job'}
$box=Join-Path $dir 'export'
CheckPath $box
$logInfo=@()
foreach($n in @('ld.stdout.log','ld.stderr.log','ld.matlab.log')){ $p=Join-Path $box $n; if(Test-Path -LiteralPath $p -PathType Leaf){CheckPath $p; $f=Get-Item -LiteralPath $p; if($f.Length -gt 131072){throw 'Snapshot too large'}; $logInfo+=@([pscustomobject]@{name=$n;bytes=$f.Length;sha256=(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash;utc=$f.LastWriteTimeUtc.ToString('o')})} }
[pscustomobject]@{job=$current.job;token=$current.token;phase=$current.phase;files=$logInfo;at=[datetime]::UtcNow.ToString('o')}|ConvertTo-Json -Compress -Depth 5
'@
 if($meta.token -cnotmatch '\A[A-F0-9]{64}\z'){throw 'Check job registration'}
 $snap=Invoke-LabRemote ($peek.Replace('__ID__',$Job).Replace('__TOKEN__',$meta.token))
 if($snap.job -cne $Job -or $snap.token -cne $meta.token -or $snap.files.Count -gt 3){throw 'Check log snapshot'}
 $cache=Join-Path $dir 'progress'
 if(!(Test-Path -LiteralPath $cache)){[void](New-Item -ItemType Directory -Path $cache)}
 Assert-PlainPath $cache
 $batch=@();$transfers=@();$names=@{}
 foreach($item in $snap.files){
   if($item.name -cnotin 'ld.stdout.log','ld.stderr.log','ld.matlab.log' -or $item.sha256 -cnotmatch '\A[A-F0-9]{64}\z' -or [long]$item.bytes -lt 0 -or [long]$item.bytes -gt 128KB -or $names.ContainsKey($item.name)){throw 'Unexpected log snapshot'}
   $names[$item.name]=$true
   $path=Join-Path $cache $item.name
   $part='ld-progress-'+[guid]::NewGuid().ToString('N')+'.part'
   $row=[ordered]@{name=$item.name;bytes=[long]$item.bytes;sha256=$item.sha256;serverUtc=$item.utc;path=$path;source='SFTP';temporary=(Join-Path $dir $part)}
   if(Test-Path -LiteralPath $path){
     Assert-PlainPath $path
     if((Get-FileHash -LiteralPath $path).Hash -ceq $item.sha256){$row.source='VerifiedLocal';$row.temporary=$null}
   }
   if($row.temporary){$batch+=@(('get export/'+$item.name+' '+$part))}
   $transfers+=@($row)
 }
 if($batch.Count){Invoke-LabSftp $batch}
 foreach($item in $transfers){
   if(!$item.temporary){continue}
   Assert-PlainPath $item.temporary
   if((Get-Item -LiteralPath $item.temporary).Length -ne $item.bytes -or (Get-FileHash -LiteralPath $item.temporary).Hash -cne $item.sha256){throw 'Log changed during transfer. Keep the prior snapshot and retry Logs only.'}
 }
 foreach($item in $transfers){
   if($item.temporary){
     Assert-PlainPath $cache
     if(Test-Path -LiteralPath $item.path){Assert-PlainPath $item.path}
     [IO.File]::Move($item.temporary,$item.path,$true)
   }
   $item.Remove('temporary')
   Assert-PlainPath $item.path
   if((Get-FileHash -LiteralPath $item.path).Hash -cne $item.sha256){throw 'Local progress copy changed'}
 }
 $checked=[ordered]@{job=$Job;phase=$snap.phase;at=$snap.at;scope='SSH-verified server log snapshots only';directory=$cache;logs=$transfers;next=if(!$transfers.Count){'No snapshot yet. Use Status.'}else{'Use Fetch for finished reports.'}}
 Write-Record (Join-Path $dir 'last-logs.json') $checked
 $checked|ConvertTo-Json -Depth 5 -Compress
 return
}

if($Action -ne 'Fetch'){throw 'Unexpected action.'}
if(!$decision.finished -or $r.phase -notin @('Exited','ReviewOutputs','SolverError','NeedsReview') -or $stat.workerAlive){
  [ordered]@{job=$Job;phase=$r.phase;source='SSH';directory=$dir;step=$r.step;done=$false;advice='Only retrieve committed exports after the worker exits.'}|ConvertTo-Json -Compress;return
}
if($r.items.Count -gt 35){throw 'Too many results.'}
$seen=@{};$total=0L;$batch=@();$plans=@()
foreach($item in $r.items){
 $remoteName=[string]$item.file
 $friendly=[string]$item.name
 if($remoteName -cmatch '\Ald\.(?:stdout|stderr|matlab)\.log\z'){
   if($friendly -cne $remoteName -or $item.bytes -gt 128KB){throw 'Unexpected log bound'}
 }elseif($remoteName -cmatch '\Aout([0-9]{2})\.(?:csv|tsv|txt|json|out|log|trn|rpt|png|jpg|jpeg|set)\z'){
   $n=[int]$Matches[1]-1
   Assert-SmallName $friendly
   if($n -lt 0 -or $n -ge $req.files.Count -or $req.files[$n] -cne $friendly -or [IO.Path]::GetExtension($remoteName) -ine [IO.Path]::GetExtension($friendly)){throw 'Unexpected result mapping.'}
 }else{throw 'Unexpected export filename.'}
 if($seen.ContainsKey($remoteName) -or $item.sha256 -cnotmatch '\A[A-F0-9]{64}\z' -or [long]$item.bytes -lt 0 -or [long]$item.bytes -gt 5MB){throw 'Result budget or fingerprint invalid.'}
 $seen[$remoteName]=$true;$total+=[long]$item.bytes
 if($total -gt 20MB){throw 'Result budget exceeded.'}
}
if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt 1GB+$total){throw 'Check local drive space'}
function Test-Snapshot([string]$File,$Spec){
 if(!(Test-Path -LiteralPath $File -PathType Leaf)){return $false}
 Assert-PlainPath $File
 if((Get-Item -LiteralPath $File).Length -ne [long]$Spec.bytes){return $false}
 return ((Get-FileHash -LiteralPath $File).Hash -ceq $Spec.sha256)
}
foreach($item in $r.items){
 $folder=$dir
 $parts=$item.name.Split('/')
 foreach($segment in (@('results')+@($parts|Select-Object -SkipLast 1))){
    $folder=Join-Path $folder $segment
    if(!(Test-Path -LiteralPath $folder)){[void](New-Item -Path $folder -ItemType Directory)}
    Assert-PlainPath $folder
 }
 $target=Join-Path $folder $parts[-1]
 $p=[ordered]@{name=$item.name;file=$item.file;sha256=$item.sha256;bytes=$item.bytes;tailOnly=$item.tail;path=$target;method='Existing';temporary=$null}
 if(!(Test-Snapshot $target $item)){
   if(Test-Path -LiteralPath $target){$p.path=Join-Path $folder ([IO.Path]::GetFileNameWithoutExtension($parts[-1])+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)+[IO.Path]::GetExtension($parts[-1]))}
   $tmp='ld-pull-'+[guid]::NewGuid().ToString('N')+'.part'
   $p.temporary=Join-Path $dir $tmp
   $batch+=@(('get export/'+$item.file+' '+$tmp));$p.method='SFTP+SSH'
 }
 $plans+=@($p)
}
if($batch.Count){Invoke-LabSftp $batch}
foreach($p in $plans){
  if($p.temporary -and !(Test-Snapshot $p.temporary $p)){throw 'Unverified snapshot. Keep results and retry Fetch only.'}
}
foreach($p in $plans){
  if($p.temporary){Assert-PlainPath ([IO.Path]::GetDirectoryName($p.path));[IO.File]::Move($p.temporary,$p.path)}
  $p.Remove('temporary')
  if(!(Test-Snapshot $p.path $p)){throw 'Re-open check failed.'}
}
$verified=[ordered]@{job=$Job;checked=[datetime]::UtcNow.ToString('o');verifiedAgainst='SSH';phase=$r.phase;solverCode=$r.code;remote=$meta.remote;bytes=$total;files=$plans;skipped=$r.skipped;checkErrorLog=[bool]@($plans|Where-Object {$_.name -eq 'ld.stderr.log' -and $_.bytes -gt 0}).Count}
Write-Record (Join-Path $dir 'last-fetch.json') $verified
$verified|ConvertTo-Json -Compress -Depth 6

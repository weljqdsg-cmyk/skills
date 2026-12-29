#requires -Version 7.0
# A foreground SSH connection is kept alive by one local worker per requested job.
# The server gets only the prepared inputs. No service, scheduled task or credentials are installed.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Validate','Submit','List','Status','Fetch','Worker')][string]$Action,
    [ValidatePattern('^lc-[0-9]{8}-[0-9]{6}-[0-9a-f]{12}$')][string]$Job,
    [ValidateSet('MATLAB','Fluent')][string]$Engine,
    [string]$Source, [string]$Entry, [string]$Version,
    [ValidateSet('2d','2ddp','3d','3ddp')][string]$Model,
    [ValidateRange(1,48)][int]$Cores,
    [string[]]$Files,
    [ValidateRange(0,100)][int]$Tail=0,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ManifestHash
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$check=Join-Path $PSScriptRoot 'Test-LabOld.ps1'
$ssh=Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$sftp=Join-Path $env:SystemRoot 'System32\OpenSSH\sftp.exe'
$sshFlags=@('-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','ConnectionAttempts=1','-o','ConnectTimeout=15','-o','ServerAliveInterval=20','-o','ServerAliveCountMax=6')
$utf8=[Text.UTF8Encoding]::new($false)
$OutputEncoding=$utf8
# On Windows a fresh hidden console may use GB2312, which can corrupt UTF-8 relay JSON.
if ($Action -eq 'Worker') {[Console]::OutputEncoding=$utf8}
if (!$IsWindows) { throw 'Use this skill on the paired Windows workstation.' }
if ((Get-Item -LiteralPath $check -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected verifier link.' }
# Pin the repository verifier while allowing Windows Git to check it out with CRLF.
$text=[IO.File]::ReadAllText($check).Replace(([string][char]13+[char]10),[string][char]10)
$sha=[Security.Cryptography.SHA256]::Create()
try { $digest=[BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($text))).Replace('-','') }
finally { $sha.Dispose() }
if ($digest -cne '6A35ECC75C9FA62494310E9D228714549A457052CCD55672F41111C5F161866C') { throw 'Review the changed lab-old verifier before submitting work.' }
$profileInfo=(& $check -Mode Local | ConvertFrom-Json)
$root=$profileInfo.jobs
if($profileInfo.PSObject.Properties['sshConfig']){
    $sshFlags=@('-F',[string]$profileInfo.sshConfig)+$sshFlags
}

function Assert-PlainPath([string]$Path) {
    $node=Get-Item -LiteralPath $Path -Force
    if ($node.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link or junction not allowed here: $Path" }
}
function Assert-RelativeFile([string]$Name) {
    if (!$Name -or $Name.Length -gt 164 -or $Name -match '[^a-zA-Z0-9_\- .()/\u3400-\u9FFF]') {throw "Unsupported result filename: $Name"}
    foreach ($part in $Name.Split('/')) {
        if (!$part -or $part -match '^[ ]|[. ]$|^(con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\.|$)') {throw 'Use an ordinary relative filename under the run folder.'}
    }
}
function Write-Record([string]$Path,$Data) {
    $tmp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.part'
    [IO.File]::WriteAllText($tmp,($Data|ConvertTo-Json -Compress -Depth 7),$utf8)
    [IO.File]::Move($tmp,$Path,$true)
}
function Read-Record([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) {Assert-PlainPath $Path; return ([IO.File]::ReadAllText($Path,$utf8)|ConvertFrom-Json -AsHashtable )}
}
function Confirm-LabTarget {
    $mode=if($Action -in @('Submit','Worker')){'Tools'}else{'Check'}
    $i=(& $check -Mode $mode | ConvertFrom-Json)
    $pattern='\A[A-Za-z]:\\Users\\'+[regex]::Escape($profileInfo.remoteUser)+'\\cases\z'
    if ($i.ssh -ne 'OK' -or $i.computer -ine $profileInfo.server -or $i.user -ine $profileInfo.remoteUser -or $i.cases -notmatch $pattern) {throw 'Unexpected SSH peer.'}
    return $i
}
function Select-Program($Info,[string]$Kind,[string]$Release) {
    $file=if($Kind -eq 'MATLAB'){'matlab.exe'}else{'fluent.exe'}
    $progs=@($Info.programs|Where-Object {$_.exists -and [IO.Path]::GetFileName($_.path) -ieq $file -and (!$Release -or $_.version -eq $Release)})
    if ($progs.Count -ne 1) {throw 'Specify one installed product version from Test-LabOld.ps1 -Mode Tools.'}
    if ($progs[0].path -notmatch '^[A-Za-z]:\\[a-zA-Z0-9 ._\\()-]+\.exe$') {throw 'Unrecognised solver path.'}
    return $progs[0]
}
function Invoke-LabSftp([string[]]$Lines) {
    Push-Location -LiteralPath $dir
    try {
        $messages=@(@(('cd cases/'+$Job)) + $Lines + @('quit') | & $sftp -b - @sshFlags lab-old 2>&1)
        if ($LASTEXITCODE -ne 0) {throw ('SFTP failed: '+(($messages|Select-Object -Last 3) -join ' '))}
    } finally {Pop-Location}
}
function Invoke-LabRemote([string]$Body) {
    $head=@'
$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -ine '__LAB_TARGET__' -or [Environment]::UserName -ine '__LAB_USER__'){throw 'Unexpected host'}
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$root=Join-Path $env:USERPROFILE 'cases'
function CheckPath([string]$p){if((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Link not allowed'}}
CheckPath $root
$dir=Join-Path $root '__JOB__'
$work=Join-Path $dir 'work'
if(Test-Path -LiteralPath $dir){CheckPath $dir}
if(Test-Path -LiteralPath $work){CheckPath $work}
'@
    $head=$head.Replace('__LAB_TARGET__',$profileInfo.server).Replace('__LAB_USER__',$profileInfo.remoteUser)
    $code=$head.Replace('__JOB__',$Job)+'; '+$Body.Trim()
    $code=($code.Trim() -split '\r?\n' | ForEach-Object {$_.Trim()} | Where-Object {$_}) -join '; '
    if($code.Contains('"') -or $code.Contains('%') -or $code.Length -gt 7400){throw 'Unexpected remote command format.'}
    $cmd='powershell.exe -NoLogo -NoProfile -NonInteractive -Command "'+$code+'"'
    $raw=@(& $ssh -T -n @sshFlags lab-old $cmd)
    if($LASTEXITCODE -ne 0 -or $raw.Count -ne 1){throw "No confirmed reply. Check Status for $Job before retrying."}
    return ($raw[0]|ConvertFrom-Json -AsHashtable )
}
function Receive-LabResult([string]$Name) {
    Assert-RelativeFile $Name
    # The encoded value is a relative filename, never executable code.
    $req=@'
$name=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PATH__'))
$p=$work
foreach($part in $name.Split('/')){if(!$part -or $part -match '[:\\]|[. ]$'){throw 'Bad result path'}; $p=Join-Path $p $part; CheckPath $p}
if(!(Test-Path -LiteralPath $p -PathType Leaf)){throw 'Missing result'}
[pscustomobject]@{bytes=(Get-Item -LiteralPath $p).Length;hash=(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash}|ConvertTo-Json -Compress
'@
    $meta=Invoke-LabRemote ($req.Replace('__PATH__',[Convert]::ToBase64String($utf8.GetBytes($Name))))
    $folder=$dir
    $components=$Name.Split('/')
    foreach($part in (@('results')+@($components|Select-Object -SkipLast 1))){
        $folder=Join-Path $folder $part
        if(!(Test-Path -LiteralPath $folder)){[void][IO.Directory]::CreateDirectory($folder)}
        Assert-PlainPath $folder
    }
    $target=Join-Path $folder $components[-1]
    if(Test-Path -LiteralPath $target) {
        Assert-PlainPath $target
        if((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $meta.hash){$target+='.'+[guid]::NewGuid().ToString('N').Substring(0,8)}
    }
    if(!(Test-Path -LiteralPath $target)) {
        $tmp='pull-'+[guid]::NewGuid().ToString('N')+'.part'
        $tempPath=Join-Path $dir $tmp
        if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($dir)).AvailableFreeSpace -lt ([int64]$meta.bytes+1MB)){throw "Insufficient local storage to retrieve $Name"}
        try{
            Invoke-LabSftp @(('get "work/'+$Name+'" '+$tmp))
            Assert-PlainPath $tempPath
            if((Get-Item -LiteralPath $tempPath).Length -ne $meta.bytes -or (Get-FileHash -LiteralPath $tempPath -Algorithm SHA256).Hash -ne $meta.hash){throw 'Result changed during transfer or failed verification. Fetch again when stable.'}
            [IO.File]::Move($tempPath,$target)
        }finally{
            if(Test-Path -LiteralPath $tempPath -PathType Leaf){
                Assert-PlainPath $tempPath
                $partial=Get-Item -LiteralPath $tempPath
                if($partial.DirectoryName -eq $dir -and $partial.Name -ceq $tmp -and $tmp -match '^pull-[a-f0-9]{32}\.part$'){Remove-Item -LiteralPath $partial.FullName}
            }
        }
    }
    return [ordered]@{name=$Name;path=$target;bytes=$meta.bytes;sha256=$meta.hash}
}

if ($Action -eq 'List' -and !(Test-Path -LiteralPath $root)){'[]';return}
if ($Action -eq 'Submit' -and !(Test-Path -LiteralPath $root)){[void][IO.Directory]::CreateDirectory($root)}
if($Action -ne 'Validate'){Assert-PlainPath $root}
if ($Action -eq 'List') {
    $rows=@(foreach($folder in (Get-ChildItem -LiteralPath $root -Directory -Filter 'lc-*' |Sort-Object Name -Descending|Select-Object -First 40)){
        Assert-PlainPath $folder.FullName
        $meta=Read-Record (Join-Path $folder.FullName 'job.json')
        if(!$meta){continue}
        $state=Read-Record (Join-Path $folder.FullName 'local.json')
        [pscustomobject]@{job=$folder.Name;engine=$meta.engine;version=$meta.version;entry=$meta.entry;submitted=$meta.submitted;lastKnown=if($state){$state.stage}else{'Staged'}}
    })
    ConvertTo-Json -InputObject $rows -Compress -Depth 4
    return
}
if ($Action -in @('Validate','Submit')) {
    if($Job -or !$Source -or !$Entry -or !$Engine){throw 'Use Submit with Engine, Source and Entry. A fresh job ID is assigned.'}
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
    if($sourceDir.FullName -match '(?i)(?:^|[\\/])(?:\.ssh|lab-old-member|lab-old-et|LabOldDesktop)(?:[\\/]|$)'){throw 'Do not stage input from a protected profile directory.'}
    $prefix=$sourceDir.FullName.TrimEnd('\')+'\'
    if(($root+'\').StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Input folder includes the job registry.'}
    if(!(Test-Path -LiteralPath (Join-Path $prefix $Entry) -PathType Leaf)){throw 'Entry file missing.'}
    $list=@(Get-ChildItem -LiteralPath $prefix -Recurse -Force)
    $reserve=@('lc.stdout.log','lc.stderr.log','lc.matlab.log')
    foreach($item in $list){
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'No links or junctions in the input tree.'}
        if($item.Name -in $reserve -or $item.Name -match '^(\.git|\.ssh|\.env(?:\..*)?|id_(?:dsa|ecdsa|rsa|ed25519)(?:_sk)?(?:\..*)?|\.aws|\.codex|\.gnupg|\.netrc|\.npmrc|credentials(?:\.json)?|known_hosts(?:_lab_old)?|authorized_keys|lab-old-member|lab-old-et|ssh_config|LabOld\.request\.json|lab-old-skill\.json|member\.toml|lab-relay\.toml|lab\.toml|binding-v\d+\.bin|session\.bin)$|\.(?:pfx|pem|key|p12|ppk|kdbx|dpapi|labold|p7m)$'){throw "Remove private or reserved items from the staging copy: $($item.Name)"}
        if($item.FullName.Substring($prefix.Length).Length -gt 165){throw 'Shorten an overlong input path.'}
    }
    $filesIn=@($list|Where-Object {!$_.PSIsContainer})
    $size=[int64](($filesIn|Measure-Object -Property Length -Sum).Sum)
    $wanted=@(foreach($filename in $Files){Assert-RelativeFile $filename; $filename})
    if($wanted.Count -ne @($wanted | Sort-Object -Unique).Count){throw 'Duplicate output names.'}
    foreach($name in $wanted) {
        if (Test-Path -LiteralPath (Join-Path $prefix $name)){throw "Requested output already exists in the source. Use a fresh output name: $name"}
    }
    if ($Action -eq 'Validate') {
        [ordered]@{source=$sourceDir.FullName;entry=$Entry;engine=$Engine;inputFiles=$filesIn.Count;inputBytes=$size;expectedOutputs=$wanted;localOnly=$true}|ConvertTo-Json -Compress -Depth 4
        return
    }
    if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt (1.03*$size+16MB)){throw 'Not enough local storage for staging.'}
    $info=Confirm-LabTarget
    $program=Select-Program $info $Engine $Version
    if(($info.freeGiB*1GB) -lt (2.05*$size+128MB)){throw 'Insufficient space to stage and extract on the server.'}
    $Job='lc-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,12)
    $dir=Join-Path $root $Job
    [void](New-Item -Path $dir -ItemType Directory -ErrorAction Stop)
    $archive=Join-Path $dir 'input.zip'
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
    $manifest=Join-Path $dir 'job.json'
    $meta=[ordered]@{id=$Job;submitted=(Get-Date).ToString('o');engine=$Engine;version=$program.version;model=$Model;cores=$Cores;entry=$Entry;files=$wanted;source=$sourceDir.FullName;count=$filesIn.Count;inputBytes=$size;hash=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash;remote=$info.cases+'\'+$Job+'\work'}
    Write-Record $manifest $meta
    $digest=(Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash
    $cli='-NoLogo -NoProfile -NonInteractive -File "'+$PSCommandPath+'" -Action Worker -Job '+$Job+' -ManifestHash '+$digest
    $worker=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList $cli -WindowStyle Hidden -WorkingDirectory $dir -RedirectStandardOutput (Join-Path $dir 'worker.out') -RedirectStandardError (Join-Path $dir 'worker.err') -PassThru
    $receipt=[ordered]@{job=$Job;engine=$Engine;version=$meta.version;local=$dir;remote=$meta.remote;worker=$worker.Id;startTicks=$worker.StartTime.ToUniversalTime().Ticks;manifestHash=$digest;stage='Staged'}
    Write-Record (Join-Path $dir 'receipt.json') $receipt
    $receipt|ConvertTo-Json -Compress
    return
}
if (!$Job){throw 'Specify a job returned by Submit or List.'}
$dir=Join-Path $root $Job
Assert-PlainPath $dir
$manifest=Join-Path $dir 'job.json'
$meta=Read-Record $manifest
if (!$meta -or $meta.id -cne $Job){throw 'Job record not found or inconsistent.'}
$record=Join-Path $dir 'local.json'
if ($Action -eq 'Status') {
    $local=Read-Record $record
    $receipt=Read-Record (Join-Path $dir 'receipt.json')
    $alive=$false
    if($receipt){
        $proc=Get-Process -Id $receipt.worker -ErrorAction SilentlyContinue
        $alive=($null -ne $proc -and $proc.ProcessName -ieq 'pwsh' -and $proc.StartTime -and $proc.StartTime.ToUniversalTime().Ticks -eq $receipt.startTicks)
    }
    $status=@'
$r=[ordered]@{exists=(Test-Path -LiteralPath $dir);serverTime=(Get-Date).ToString('o');workingFolder=(Test-Path -LiteralPath $work);run=$null;exit=$null;managerLive=$false;changes=@();tail=@()}
$r.launcher=$null
$r.launcherLive=$false
$launched=Join-Path $dir 'launched.json'
if(Test-Path -LiteralPath $launched){CheckPath $launched; $r.launcher=[IO.File]::ReadAllText($launched)|ConvertFrom-Json; $x=Get-Process -Id $r.launcher.pid -ErrorAction SilentlyContinue; $r.launcherLive=($null -ne $x -and $x.StartTime -and $x.StartTime.ToUniversalTime().Ticks -eq $r.launcher.ticks)}
$started=Join-Path $dir 'started.json'
$ended=Join-Path $dir 'ended.json'
if(Test-Path -LiteralPath $started){CheckPath $started; $r.run=[IO.File]::ReadAllText($started)|ConvertFrom-Json; $m=Get-Process -Id $r.run.hostPid -ErrorAction SilentlyContinue; $r.managerLive=($null -ne $m -and $m.ProcessName -eq 'powershell' -and $m.StartTime -and $m.StartTime.ToUniversalTime().Ticks -eq $r.run.ticks)}
if(Test-Path -LiteralPath $ended){CheckPath $ended; $r.exit=[IO.File]::ReadAllText($ended)|ConvertFrom-Json}
if(Test-Path -LiteralPath $work){$r.changes=@(Get-ChildItem -LiteralPath $work -File | Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 12 -Property Name,Length,@{Name='utc';Expression={$_.LastWriteTimeUtc.ToString('o')}})}
if(__TAIL__ -gt 0 -and $r.workingFolder){foreach($n in @('lc.matlab.log','lc.stdout.log','lc.stderr.log')){$f=Join-Path $work $n; if(Test-Path -LiteralPath $f -PathType Leaf){CheckPath $f; $r.tail+=@{name=$n;lines=@(Get-Content -LiteralPath $f -Tail __TAIL__|ForEach-Object {[string]$_.Substring(0,[Math]::Min(500,$_.Length))})}}}}
$r|ConvertTo-Json -Compress -Depth 6
'@
    $result=[ordered]@{job=$Job;workerAlive=$alive;local=$local;directory=$dir;remote=$null}
    $result.lastFetch=Read-Record (Join-Path $dir 'last-fetch.json')
    $result.reviewStderr=($null -ne $local -and @($local.received|Where-Object {$_.name -ieq 'lc.stderr.log' -and $_.bytes -gt 0}).Count -gt 0)
    try {$null=Confirm-LabTarget; $result.remote=Invoke-LabRemote ($status.Replace('__TAIL__',[string]$Tail))}
    catch {$result.remoteCheck='UNVERIFIED';$result.reason=$_.Exception.Message}
    if(!$alive -and (!$local -or $local.stage -in @('Preparing','Uploading','Running','InSession','Collecting'))){$result.notice='Local worker ended unexpectedly. Check remote evidence before resubmitting.'}
    $result|ConvertTo-Json -Compress -Depth 9
    return
}
if($Action -eq 'Fetch'){
    if(!$Files){throw 'Supply one or more result names relative to the work directory.'}
    foreach($item in $Files){Assert-RelativeFile $item}
    if($Files.Count -ne @($Files | Sort-Object -Unique).Count){throw 'Duplicate result names.'}
    $null=Confirm-LabTarget
    $fetched=@()
    foreach($item in $Files){
        $fetched+=@(Receive-LabResult $item)
        Write-Record (Join-Path $dir 'last-fetch.json') ([ordered]@{job=$Job;time=(Get-Date).ToString('o');files=$fetched;complete=($fetched.Count -eq $Files.Count)})
    }
    ConvertTo-Json -InputObject $fetched -Compress -Depth 5
    return
}

# Internal worker. A one-use local lock and a new remote directory prevent replay.
if(!$ManifestHash -or (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash -cne $ManifestHash){throw 'Manifest has changed.'}
$archive=Join-Path $dir 'input.zip'
Assert-PlainPath $archive
if((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $meta.hash){throw 'Input package has changed.'}
$claim=[IO.File]::Open((Join-Path $dir 'claimed'),[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
$claim.Dispose()
$st=[ordered]@{job=$Job;stage='Preparing';updated=(Get-Date).ToString('o');engine=$meta.engine;received=@();processExit=$null;message=''}
function Save-Stage([string]$Name){
    $st.stage=$Name; $st.updated=(Get-Date).ToString('o');Write-Record $record $st
}
try {
    Save-Stage 'Preparing'
    $info=Confirm-LabTarget
    $chosen=Select-Program $info $meta.engine $meta.version
    if($meta.engine -eq 'MATLAB' -and $meta.entry -cmatch '^[A-Za-z][A-Za-z0-9_]{0,62}\.m$') {
        $base=[IO.Path]::GetFileNameWithoutExtension($meta.entry)
        $options='-wait -nosplash -noFigureWindows -singleCompThread -sd '+$info.cases+'\'+$Job+'\work -logfile lc.matlab.log -batch '+$base
    } elseif($meta.engine -eq 'Fluent' -and $meta.entry -cmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*\.jou$' -and $meta.model -in @('2d','2ddp','3d','3ddp') -and [string]$meta.cores -match '^([1-9]|[1-3][0-9]|4[0-8])$'){
        $options=$meta.model+' -g -t'+$meta.cores+' -wait -i '+$meta.entry
    } else {throw 'Invalid job parameters.'}
    if($options -notmatch '^[a-zA-Z0-9: ._\\-]+$' -or $meta.hash -cnotmatch '^[A-F0-9]{64}$'){throw 'Invalid launch parameters.'}
    foreach($name in $meta.files){Assert-RelativeFile $name}
    $prepare=@'
if(Test-Path -LiteralPath $dir){throw 'Remote directory already exists'}
if([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt __NEED__){throw 'Insufficient space'}
$null=New-Item -Path $dir -ItemType Directory -ErrorAction Stop
[pscustomobject]@{created=$true}|ConvertTo-Json -Compress
'@
    $need=[int64]$meta.inputBytes+(Get-Item -LiteralPath $archive).Length+128MB
    $reply=Invoke-LabRemote ($prepare.Replace('__NEED__',[string]$need))
    if(!$reply.created){throw 'Remote directory not ready.'}
    Save-Stage 'Uploading'
    Invoke-LabSftp @('put input.zip input.zip')
    $setup=@'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$arc=Join-Path $dir 'input.zip'
CheckPath $arc
$hash=(Get-FileHash -LiteralPath $arc -Algorithm SHA256).Hash
if($hash -cne '__SHA__' -or (Test-Path -LiteralPath $work)){throw 'Invalid input archive or already unpacked'}
[IO.Compression.ZipFile]::ExtractToDirectory($arc,$work,[Text.Encoding]::UTF8)
CheckPath $work
$entry=Join-Path $work '__ENTRY__'
CheckPath $entry
if(!(Test-Path -LiteralPath $entry -PathType Leaf)){throw 'Missing entry'}
if($arc -ne (Join-Path $dir 'input.zip') -or !(Get-Item -LiteralPath $arc).FullName.StartsWith($root+'\')){throw 'Wrong staging folder'}
Remove-Item -LiteralPath $arc -ErrorAction Stop
[pscustomobject]@{hash=$hash;entryReady=$true}|ConvertTo-Json -Compress
'@
    $confirmed=Invoke-LabRemote ($setup.Replace('__SHA__',$meta.hash).Replace('__ENTRY__',$meta.entry))
    if($confirmed.hash -cne $meta.hash -or !$confirmed.entryReady){throw 'Cannot verify remote package.'}
    $st.inputSHA256=$confirmed.hash
    $st.command=$options
    $st.program=$chosen.path
    Save-Stage 'InSession'
    $execute=@'
$exe='__PROGRAM__'
$opts='__OPTIONS__'
$flag=Join-Path $dir 'started.json'
$result=Join-Path $dir 'ended.json'
$now=(Get-Date).ToString('o')
$hostProcess=Get-Process -Id $PID
$run=[ordered]@{start=$now;hostPid=$PID;ticks=$hostProcess.StartTime.ToUniversalTime().Ticks;program=(Get-Item -LiteralPath $exe).VersionInfo.ProductVersion;arguments=$opts}
if(Test-Path -LiteralPath $result){throw 'Job already ended'}
[IO.File]::WriteAllText(($flag+'.tmp'),($run|ConvertTo-Json -Compress))
[IO.File]::Move(($flag+'.tmp'),$flag)
Set-Location -LiteralPath $work
$process=Start-Process -FilePath $exe -ArgumentList $opts -WorkingDirectory $work -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $work 'lc.stdout.log') -RedirectStandardError (Join-Path $work 'lc.stderr.log')
$h=$process.Handle
$childTicks=0
try{$childTicks=$process.StartTime.ToUniversalTime().Ticks}catch{if(!$process.HasExited){throw}}
$launched=Join-Path $dir 'launched.json'
$child=[ordered]@{pid=$process.Id;ticks=$childTicks;time=(Get-Date).ToString('o')}
[IO.File]::WriteAllText(($launched+'.tmp'),($child|ConvertTo-Json -Compress))
[IO.File]::Move(($launched+'.tmp'),$launched)
$process.WaitForExit()
$process.Refresh()
$rc=$process.ExitCode
if($null -eq $rc){throw 'Solver launcher returned no exit code'}
$end=[ordered]@{ended=(Get-Date).ToString('o');launcher=$process.Id;code=$rc}
$json=$end|ConvertTo-Json -Compress
[IO.File]::WriteAllText(($result+'.tmp'),$json)
[IO.File]::Move(($result+'.tmp'),$result)
Write-Output $json
'@
    $end=Invoke-LabRemote ($execute.Replace('__PROGRAM__',$chosen.path).Replace('__OPTIONS__',$options))
    if($null -eq $end.code){throw 'No remote exit record.'}
    $st.processExit=$end.code
    $st.launcher=$end.launcher
    $st.ended=$end.ended
    Save-Stage 'Collecting'
    $requested=@('lc.stdout.log','lc.stderr.log') + @($meta.files)
    if($meta.engine -eq 'MATLAB'){$requested+=@('lc.matlab.log')}
    $st.missing=@()
    foreach($name in ($requested | Select-Object -Unique)){
        try{$st.received+=@(Receive-LabResult $name)}
        catch{$st.missing+=@($name);$st.message=$_.Exception.Message}
        Save-Stage 'Collecting'
    }
    $st.reviewStderr=(@($st.received|Where-Object {$_.name -ieq 'lc.stderr.log' -and $_.bytes -gt 0}).Count -gt 0)
    if($end.code -ne 0){Save-Stage 'SolverError'}
    elseif($st.missing.Count){Save-Stage 'CollectionIncomplete'}
    else{Save-Stage 'Exited'}
    if ($st.stage -eq 'Exited' -and (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ceq $meta.hash) {
        Assert-PlainPath $archive
        Remove-Item -LiteralPath $archive -ErrorAction Stop
    }
    $st|ConvertTo-Json -Depth 6 -Compress
    if($st.stage -ne 'Exited'){exit 1}
} catch {
    $previous=$st.stage
    $st.message=$_.Exception.Message
    Save-Stage ('Check'+$previous)
    throw
}

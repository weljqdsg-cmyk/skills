#requires -Version 7.3
# New submissions are independent. Legacy lc- jobs retain read-only status and retrieval.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Validate','Submit','List','Status','Fetch','Probe','Logs')][string]$Action,
    [ValidatePattern('\Al[cd]-[0-9]{8}-[0-9]{6}-[0-9a-f]{12}\z')][string]$Job,
    [ValidateSet('MATLAB','Fluent')][string]$Engine,
    [string]$Source, [string]$Entry, [string]$Version,
    [ValidateSet('2d','2ddp','3d','3ddp')][string]$Model,
    [ValidateRange(1,48)][int]$Cores,
    [string[]]$Files,
    [ValidateRange(0,100)][int]$Tail=0,
    [switch]$NoOpen
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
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
$detached=Join-Path $PSScriptRoot 'Invoke-LabDetached.ps1'
Assert-LabSource 'Invoke-LabDetached.ps1' '5B0A575006F1BA3E7903CFA9417AC8918437B3097218515DCAAE610EDDFECA2A'
if($Action -in 'Submit','Validate','Probe','Logs' -or $Job -like 'ld-*'){
    if($PSBoundParameters.ContainsKey('Tail')){throw 'Use Logs to retrieve bounded snapshots for independent jobs.'}
    & $detached @PSBoundParameters
    return
}
function Assert-RelativeFile([string]$Name) {
    if (!$Name -or $Name.Length -gt 164 -or $Name -match '[^a-zA-Z0-9_\- .()/\u3400-\u9FFF]') {throw "Unsupported result filename: $Name"}
    foreach ($part in $Name.Split('/')) {
        if (!$part -or $part -match '^[ ]|[. ]$|^(con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\.|$)') {throw 'Use an ordinary relative filename under the run folder.'}
    }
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
    if($meta.bytes -lt 0 -or $meta.bytes -gt 5MB -or $meta.hash -cnotmatch '\A[A-F0-9]{64}\z'){throw 'Legacy result size or hash rejected.'}
    $script:fetchedBytes += [long]$meta.bytes
    if($script:fetchedBytes -gt 20MB){throw 'Result budget exceeded.'}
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
if($Action -ne 'Validate'){Assert-PlainPath $root}
if ($Action -eq 'List') {
    $rows=@(foreach($folder in (Get-ChildItem -LiteralPath $root -Directory -Filter 'lc-*' |Sort-Object Name -Descending|Select-Object -First 40)){
        Assert-PlainPath $folder.FullName
        $meta=Read-Record (Join-Path $folder.FullName 'job.json')
        if(!$meta){continue}
        $state=Read-Record (Join-Path $folder.FullName 'local.json')
        [pscustomobject]@{job=$folder.Name;engine=$meta.engine;version=$meta.version;entry=$meta.entry;submitted=$meta.submitted;lastKnown=if($state){$state.stage}else{'Staged'}}
    })
    $independent=@((& $detached -Action List)|ConvertFrom-Json)
    $merged=@(($rows+$independent) | Where-Object {$_} | Sort-Object submitted -Descending)
    ConvertTo-Json -InputObject $merged -Compress -Depth 5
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
    $result=[ordered]@{job=$Job;legacy=$true;canDisconnect=$false;workerAlive=$alive;local=$local;directory=$dir;remote=$null}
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
    if($Files.Count -gt 32){throw 'Choose up to 32 small reports.'}
    $script:fetchedBytes=0L
    foreach($item in $Files){
        Assert-RelativeFile $item
        if($item -cnotin 'lc.stdout.log','lc.stderr.log','lc.matlab.log'){Assert-SmallName $item}
    }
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

# Freeze one verified route per operation. Never retry a write over an alternate transport.
$profileInfo=Get-LabProfile
$root=$profileInfo.jobs
$ssh=(Get-MemberPaths).ssh
$sftp=(Get-MemberPaths).sftp
$sshFlags=@(Get-LabConfigArgs $profileInfo)+@('-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','UpdateHostKeys=no','-o','ConnectionAttempts=1','-o','ConnectTimeout=20','-o','ServerAliveInterval=20','-o','ServerAliveCountMax=6')
$utf8=[Text.UTF8Encoding]::new($false)
$OutputEncoding=$utf8
$script:labLink=$null
function Confirm-LabTarget {
    $mode=if($Action -in 'Submit','Probe'){'Tools'}else{'Check'}
    $fileCheck=$Action -in 'Submit','Probe','Fetch','Logs'
    $i=Get-LabConnection $profileInfo -Mode $mode -NoOpen:$NoOpen -RequireSftp:$fileCheck
    $pattern='\A[A-Za-z]:\\Users\\'+[regex]::Escape($profileInfo.remoteUser)+'\\cases\z'
    if($i.ssh -cne 'OK' -or $i.computer -ine $profileInfo.server -or $i.user -ine $profileInfo.remoteUser -or
       $i.cases -notmatch $pattern -or ($fileCheck -and $i.sftp -cne 'OK')){throw 'Unexpected SSH peer or SFTP home.'}
    $script:labLink=$i
    return $i
}
function Invoke-LabSftp([string[]]$Lines) {
    $selectedPort=Confirm-LabRoute $profileInfo $script:labLink
    Assert-PlainPath $dir
    Push-Location -LiteralPath $dir
    try {
        $messages=@(@(('cd cases/'+$Job)) + $Lines + @('quit') | & $sftp -P $selectedPort -S $ssh -b - @sshFlags lab-old 2>&1)
        if($LASTEXITCODE -ne 0){throw "SFTP failed for $Job. No automatic replay. Check Status."}
    } finally {Pop-Location}
}
function Invoke-LabRemote([string]$Body) {
    $head=@'
$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -ine '__LAB_TARGET__' -or [Environment]::UserName -ine '__LAB_USER__'){throw 'Unexpected host'}
if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Ordinary account only'}
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$root=Join-Path $env:USERPROFILE 'cases'
if($root -ine '__LAB_CASES__'){throw 'Unexpected profile'}
function CheckPath([string]$p){while($p){if((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Link not allowed'}; $p=[IO.Path]::GetDirectoryName($p)}}
CheckPath $root
$dir=Join-Path $root '__JOB__'
$work=Join-Path $dir 'work'
if(Test-Path -LiteralPath $dir){CheckPath $dir}
if(Test-Path -LiteralPath $work){CheckPath $work}
'@
    $selectedPort=Confirm-LabRoute $profileInfo $script:labLink
    $head=$head.Replace('__LAB_TARGET__',$profileInfo.server).Replace('__LAB_USER__',$profileInfo.remoteUser).Replace('__LAB_CASES__',$script:labLink.cases)
    $code=$head.Replace('__JOB__',$Job)+'; '+$Body.Trim()
    $code=($code.Trim() -split '\r?\n' | ForEach-Object {$_.Trim()} | Where-Object {$_}) -join '; '
    if($code.Contains('"') -or $code.Contains('%') -or $code.Length -gt 7400){throw 'Unexpected remote command format.'}
    $cmd='powershell.exe -NoLogo -NoProfile -NonInteractive -Command "'+$code+'"'
    $raw=@(& $ssh -T -n -p $selectedPort @sshFlags lab-old $cmd 2>&1)
    if($LASTEXITCODE -ne 0 -or $raw.Count -ne 1 -or $raw[0] -isnot [string]){
        $known=@([regex]::Matches(($raw -join ' '),'\b(?:SERVER_BUSY|CORE_LIMIT|INDEPENDENT_EXECUTION_NOT_PERMITTED|SOLVER_NOT_REGISTERED|NO_SERVER_JOB|READ_JOB_LIMITS|SERVER_SESSION|VERSION|SERVER_ONLY|ORDINARY_ACCOUNT)\b')|ForEach-Object Value)
        if($known.Count){throw ("$Job "+$known[0]+'. Check Status. No automatic replay.')}
        throw "No confirmed reply. Check Status for $Job. Do not repeat Submit."
    }
    try{return ($raw[0]|ConvertFrom-Json -AsHashtable -ErrorAction Stop)}
    catch{throw "Unknown reply. Check Status for $Job. Do not repeat Submit."}
}
function Assert-PlainPath([string]$Path){
  $node=[IO.Path]::GetFullPath($Path)
  while($node){
    $e=Get-Item -LiteralPath $node -Force
    if($e.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Links in job paths are not supported.'}
    $node=[IO.Path]::GetDirectoryName($node)
  }
}
function Assert-SmallName([string]$Name){
 if(!$Name -or $Name.Length -gt 145 -or $Name -notmatch '\.(?:csv|tsv|txt|json|out|log|trn|rpt|png|jpg|jpeg|set)\z' -or $Name -match '(?:^|/)(?:ld\.|lc\.|credentials(?:\.|$)|authorized_keys(?:\.|$)|known_hosts(?:\.|$)|id_(?:rsa|ed25519)(?:\.|$))|\.(?:cas|dat|msh|h5|mat|zip|exe|dll|ps1|bat|cmd|vbs|pem|key|pfx|stl|step)(?:\.|$)'){throw 'Only named small reports or images. Native cases and binary data stay on the server.'}
 foreach($part in $Name.Split('/')){
   if($part.Length -gt 98 -or $part -cnotmatch '\A[A-Za-z0-9_ ()\u3400-\u9fff.\-]+\z' -or $part -match '^[. ]|[. ]$|^(con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\.|$)'){throw 'Bad relative result path'}
 }
}
function Write-Record([string]$Path,$Data) {
    $tmp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.part'
    [IO.File]::WriteAllText($tmp,($Data|ConvertTo-Json -Compress -Depth 7),$utf8)
    [IO.File]::Move($tmp,$Path,$true)
}
function Read-Record([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) {Assert-PlainPath $Path; if((Get-Item -LiteralPath $Path).Length -gt 512KB){throw 'Oversized record'}; return ([IO.File]::ReadAllText($Path,$utf8)|ConvertFrom-Json -AsHashtable )}
}

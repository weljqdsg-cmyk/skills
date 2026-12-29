#requires -Version 7.0
[CmdletBinding()]
param([ValidateSet('Check','Status','Tools','Local')][string]$Mode = 'Check')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'This skill requires Windows and PowerShell 7.' }
# Machine-specific values are local. The profile contains no login credentials.
$profilePath = Join-Path $env:USERPROFILE '.ssh\lab-old-skill.json'
if (!(Test-Path -LiteralPath $profilePath -PathType Leaf) -or
    ((Get-Item -LiteralPath $profilePath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Not enrolled. On a new computer use Join-LabOld.ps1 -Action Prepare. See references/enrollment.md.'
}
$cfg = [IO.File]::ReadAllText($profilePath) | ConvertFrom-Json -AsHashtable
$sshConfigArgs=@()
if($cfg.Contains('memberSchema')){
    . (Join-Path $PSScriptRoot 'LabMember.Common.ps1')
    $paths=Get-MemberPaths
    Assert-MemberReady $paths
    $s=Get-LabMemberSession $paths $cfg
    if($Mode -eq 'Local'){
        [ordered]@{server=$s.server;remoteUser=$s.remoteUser;jobs=$s.jobs;sshConfig=$s.sshConfig;expires=$s.expires} | ConvertTo-Json -Compress
        return
    }
    $memberResult=& (Join-Path $PSScriptRoot 'Start-LabMember.ps1')
    if($memberResult.ssh -ne 'OK' -or $memberResult.route -notmatch '^(p2p|relay\(2\))$'){throw 'Member verification failed.'}
    $route=@('Route: '+$memberResult.route)
    $sshConfigArgs=@('-F',$s.sshConfig)
} else {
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

# Read the verified workstation profile without starting a network connection.
if ($Mode -eq 'Local') {
    [ordered]@{
        server=$cfg.server
        remoteUser=$cfg.remoteUser
        jobs=(Join-Path $base '计算任务')
    } | ConvertTo-Json -Compress
    return
}

# The installed launcher checks the local network profile, peer, host key and account.
$start = @(& $launcher check)
$rc = $LASTEXITCODE
$expected = [regex]::Escape($cfg.server + '\' + $cfg.remoteUser)
if ($rc -ne 0 -or !($start -match ('^SSH OK\s+' + $expected + '\s*$'))) {
    $why = @($start | Where-Object { $_ -match '^ERROR: ' } | Select-Object -Last 1)
    throw ("Local launcher or SSH login failed (exit $rc). " + ($why -join ' '))
}
$route = @($start | Where-Object { $_ -match '^Route: (p2p|relay\(2\))$' })
if ($route.Count -ne 1) { throw 'The approved EasyTier route could not be confirmed.' }

}

# Only fixed, read-only remote probes. Nothing from the working directory is executed.
$baseProbe = @'
$ErrorActionPreference='Stop'
if ($env:COMPUTERNAME -ine '__LAB_TARGET__' -or [Environment]::UserName -ine '__LAB_USER__') {throw 'Wrong server identity.'}
$casePath=Join-Path $env:USERPROFILE 'cases'
$caseItem=Get-Item -LiteralPath $casePath -Force
if (!$caseItem.PSIsContainer -or ($caseItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unexpected remote cases directory.'}
$null=Get-ChildItem -LiteralPath $casePath -ErrorAction Stop | Select-Object -First 1
$result=[ordered]@{computer=$env:COMPUTERNAME;user=[Environment]::UserName;cases=$caseItem.FullName;freeGiB=[math]::Round([IO.DriveInfo]::new([IO.Path]::GetPathRoot($casePath)).AvailableFreeSpace/1GB,1);serverTime=(Get-Date).ToString('o')}
'@
$baseProbe = $baseProbe.Replace('__LAB_TARGET__', $cfg.server).Replace('__LAB_USER__', $cfg.remoteUser)
$extra = switch ($Mode) {
    'Status' {
        @'
$procs=@(Get-Process -ErrorAction Stop | Where-Object {$_.ProcessName -match '^(MATLAB|fluent|fl_mpi|fluent_mpi|fl[0-9]+[a-z0-9_]*|cortex|fluent_[a-z0-9_]+)$'})
$result.visibleProcessCount=$procs.Count
$result.visibleProcesses=@($procs | Sort-Object Id | Select-Object -First 32 -Property ProcessName,Id,@{Name='workingSetMiB';Expression={[math]::Round($_.WorkingSet64/1MB,1)}})
'@
    }
    'Tools' {
        @'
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
$command = 'powershell.exe -NoProfile -NonInteractive -Command "' + $probe + '"'
$ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$data = @(& $ssh -T -n @sshConfigArgs -o BatchMode=yes -o ConnectionAttempts=1 -o ConnectTimeout=12 -o StrictHostKeyChecking=yes lab-old $command)
if ($LASTEXITCODE -ne 0 -or $data.Count -ne 1) { throw 'Remote status probe failed. No compute job was submitted.' }
$info = ConvertFrom-Json -InputObject $data[0] -AsHashtable
$wantedPath = '\A[A-Za-z]:\\Users\\' + [regex]::Escape($cfg.remoteUser) + '\\cases\z'
if ($info.computer -ine $cfg.server -or $info.user -ine $cfg.remoteUser -or
    $info.cases -notmatch $wantedPath) { throw 'Unexpected remote host, account, or case directory.' }
$info['route'] = $route[0].Substring(7)
$info['mode'] = $Mode
$info['ssh'] = 'OK'
$info | ConvertTo-Json -Depth 6 -Compress

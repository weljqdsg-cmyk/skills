#requires -Version 7.3
[CmdletBinding()]
param([ValidateSet('Status','Bind','Disable')][string]$Action='Status',
      [string]$ClientPath,[switch]$AutoOpen,[switch]$ReadDeviceFromStdin)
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
if($ReadDeviceFromStdin -and (!$AutoOpen -or $Action -ne 'Bind' -or ![Console]::IsInputRedirected)){throw 'DeviceInputRequiresBinding'}
$profileInfo=Get-LabProfile
$port=$profileInfo.backup
$file=Get-LabTunnelFile $profileInfo
$base=Split-Path -Parent $file
if($Action -eq 'Status'){
    $current=Read-LabBinding $profileInfo
    [ordered]@{paired=[bool]$current;loopbackPort=$port;primaryPort=$profileInfo.primary;autoOpen=[bool]($current -and $current.autoOpen);sshTested=$false}|ConvertTo-Json -Compress
    return
}
if($Action -eq 'Disable'){
    if(Test-Path -LiteralPath $file){
        Assert-MemberAccess $base
        Test-LabOrdinary $file
        [IO.File]::Move($file,($file+'.disabled-'+[guid]::NewGuid().ToString('N')))
    }
    [ordered]@{paired=$false;stoppedProcesses=0}|ConvertTo-Json -Compress
    return
}
Assert-LabValid $profileInfo
# A person must open and authenticate the saved forward before enrolling it.
if(!$ClientPath){
    $rows=@(Get-NetTCPConnection -State Listen -ErrorAction Stop|Where-Object LocalPort -eq $port)
    if($rows.Count -ne 1 -or $rows[0].LocalAddress -cne '127.0.0.1'){throw "Open the saved RustDesk loopback forward on local port $port first."}
    $ClientPath=(Get-Process -Id $rows[0].OwningProcess).Path
}
$hash=Assert-LabRustDesk $ClientPath ''
$owner=Get-LabListener $profileInfo $port $ClientPath
if(!$owner){throw 'TunnelNotOpen'}
$pin=Assert-LabSshOptions $profileInfo $port
$info=Invoke-LabReadProbe $profileInfo 'Check' $port
Test-LabSftpRead $profileInfo $port $info.cases
$again=Get-LabListener $profileInfo $port $ClientPath
if(!$again -or $owner.pid -ne $again.pid -or $owner.ticks -ne $again.ticks -or $info['directoryReadable'] -ne $true){throw 'TunnelChanged'}
$number=''
if($AutoOpen){
    $number=if($ReadDeviceFromStdin){[Console]::ReadLine()}else{Read-Host 'RustDesk device number only, digits for the authorized public server (no password)'}
    $number=([string]$number).Trim().Replace(' ','')
    if($number -cnotmatch '\A[0-9]{6,16}\z'){throw 'Enter the device number in the local terminal. No password.'}
}
$pair=[ordered]@{schema='LabOld.Tunnel.1';owner=$profileInfo.ownerTag;server=$profileInfo.server;account=$profileInfo.remoteUser
    station=[Environment]::MachineName;port=$port;pin=$pin;image=$ClientPath;hash=$hash;autoOpen=[bool]$AutoOpen;peer=$number}
$sealed=[Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes(($pair|ConvertTo-Json -Compress)),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
if(!(Test-Path -LiteralPath $base)){New-MemberDirectory $base}
Assert-MemberAccess $base
if(Test-Path -LiteralPath $file){Test-LabOrdinary $file}
$tmp=Join-Path $base ([guid]::NewGuid().ToString('N')+'.part')
Write-MemberBytes $tmp $sealed
[IO.File]::Move($tmp,$file,$true)
$reopened=Read-LabBinding $profileInfo
if($reopened.pin -cne $pin -or $reopened.hash -cne $hash -or $reopened.autoOpen -ne [bool]$AutoOpen){throw 'BindingReadbackFailed'}
[ordered]@{paired=$true;loopbackPort=$port;autoOpen=[bool]$AutoOpen;ssh='OK';sftp='OK';directoryReadable=$true}|ConvertTo-Json -Compress

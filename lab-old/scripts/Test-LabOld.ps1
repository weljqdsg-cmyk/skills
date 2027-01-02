#requires -Version 7.3
[CmdletBinding()]
param([ValidateSet('Check','Status','Tools','Sftp','Local')][string]$Mode='Check',[switch]$NoOpen)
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
$profileInfo=Get-LabProfile
if($Mode -eq 'Local'){
    $localInfo=[ordered]@{server=$profileInfo.server;remoteUser=$profileInfo.remoteUser;jobs=$profileInfo.jobs;member=$profileInfo.member
        expires=$profileInfo.expires;primaryPort=$profileInfo.primary;backupPort=$profileInfo.backup;connected=$false}
    if($profileInfo.member){$localInfo['sshConfig']=$profileInfo.sshConfig}
    $localInfo|ConvertTo-Json -Compress
    return
}
$report=Get-LabConnection $profileInfo -Mode $Mode -NoOpen:$NoOpen
foreach($internal in 'pin','profileHash','listenerPid','listenerTicks'){$report.Remove($internal)}
$report|ConvertTo-Json -Depth 7 -Compress

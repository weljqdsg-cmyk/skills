#requires -Version 7.3
# Member-side installation only. No download, enrollment, login, service or process management.
[CmdletBinding()]
param([switch]$CheckOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(!$IsWindows -or ![Environment]::Is64BitProcess){throw 'Use PowerShell 7.3+ x64 on Windows.'}
$homeRoot=if($env:CODEX_HOME){$env:CODEX_HOME}else{Join-Path $HOME '.codex'}
if($homeRoot -notmatch '\A[A-Za-z]:\\' -or ![IO.Path]::IsPathFullyQualified($homeRoot) -or $homeRoot -match '[\r\n]'){throw 'Invalid CODEX_HOME'}
$homeRoot=[IO.Path]::GetFullPath($homeRoot).TrimEnd('\')
if($homeRoot.Length -lt 4){throw 'Choose a local Codex home folder'}
$source=Join-Path $PSScriptRoot 'lab-old'
$skills=Join-Path $homeRoot 'skills'
$destination=Join-Path $skills 'lab-old'
$backupBase=Join-Path $homeRoot 'lab-old-backups'
$expected=@{
    'agents/openai.yaml'='3DF1A69AC84D6E28D29120DE729F07B8A77B28920D8A48C3BC634C8D5775C76A'
    'references/background.md'='85C00C637B11581E697180423AB6DB1095B5144BBEE2B688EE648FF6EF17026A'
    'references/desktop.md'='EEB705595BFB1CF7A225A50AF9B4F3DB078D606B5C640F275E62B0CB6123618A'
    'references/enrollment.md'='A9B7DCEEBCFDB4C666EACC6313AEC6A6F6D8A5E747435012126D962F30204780'
    'references/routes.md'='DF5E2BFEBF3C09461183B1CC7F737068CA69C954D949AEF0789B3B155FB7886F'
    'references/sync.md'='2CE72D18311C325E2A2CCB0BB1A84A07113E62DECB83CB6516EFB9F36EA882DD'
    'scripts/Invoke-LabCase.ps1'='345FCD16C0E91D7FD7627BBD7AFDD975A3EB87EFEFB20DF8DBE2DF525D151844'
    'scripts/Invoke-LabDesktop.ps1'='E4F696BE9AFB10F44D8C68C1FCD52CE1AF705D5B6B64A99FD874D3E616E522B1'
    'scripts/Invoke-LabDetached.ps1'='5B0A575006F1BA3E7903CFA9417AC8918437B3097218515DCAAE610EDDFECA2A'
    'scripts/Join-LabOld.ps1'='9F864C384EBB94537D09C9E4C675D5D5A8413A9134BECCAA6E9B62AB53E34860'
    'scripts/LabDetachedWorker.cs'='99ED43253567AF5AFFA27E4E5B8691C475CEFB7E03947A4C71B660A8006BDE92'
    'scripts/LabJob.IO.ps1'='3CC5800CD6E8C89A364DD87179DB4322062D61A7B4495E2196BE6E75A0144252'
    'scripts/LabMember.Common.ps1'='E5C43AB831E9576099A1E78FD7617A61BF0090CF459686E8F0859BAD8BB428E4'
    'scripts/LabTransport.ps1'='8CA3880276FE2376CDC6FD3D41D10EC12608E386BACAA1AAD0F5A2FC77FCBA57'
    'scripts/Set-LabTunnel.ps1'='E9903F4A9D436D9EAB2F7EB2AEBEB904F994CBA456B7614ACD04545158D9A20C'
    'scripts/Start-LabMember.ps1'='04DDBCE573EFC4DD7E2391FD5D451F0ADE6C6046592676F78FDD04DC340B04ED'
    'scripts/Test-LabOld.ps1'='449E873C3CAB40268B3463E07CFDDEA72F4E228FF1481F1C9F1F55663E491B11'
    'SKILL.md'='239A7FDB49F9D31D9530E78D0140719B74E6DD1ACA8E1C492F92351E279E720A'
}
$v1=@{
    'agents/openai.yaml'='0F5A2C25EC8E9375722BECCE4568F84ACE82405A1C34122B53B012DBB24D1045'
    'references/background.md'='C88BD96B5BA48200B77924120D1F30B32CB5AF803D7A8D782C54FD181FA0EAB1'
    'references/desktop.md'='EEB705595BFB1CF7A225A50AF9B4F3DB078D606B5C640F275E62B0CB6123618A'
    'references/enrollment.md'='1E453D5C16EFEA4D8A0A9C4B13E254C2750500C37B3CE63CE2AFB6371232FED6'
    'scripts/Invoke-LabCase.ps1'='2F09F95D53EEFEE8D6A2F9204E2DE6E15E6CD80BC658F1DD1806D4A2ABB8484C'
    'scripts/Invoke-LabDesktop.ps1'='4AF00C4A1150B45D67B84291D5491AD5585C764F20B684E0BEBFB7B3DB661648'
    'scripts/Join-LabOld.ps1'='3ED645393B64BD1AB00B602F2B881787D3FB20F528004FB597EB4826BDCF10DF'
    'scripts/LabMember.Common.ps1'='E5C43AB831E9576099A1E78FD7617A61BF0090CF459686E8F0859BAD8BB428E4'
    'scripts/Start-LabMember.ps1'='B93056DACB614E85096262A66AB677C0FC551542A9A058EDBD4BF194BBA3E096'
    'scripts/Test-LabOld.ps1'='6A35ECC75C9FA62494310E9D228714549A457052CCD55672F41111C5F161866C'
    'SKILL.md'='F26F48A4A74CEED85561C8D24C46BCC42EE310A941465CC160FE7FCD69F93D50'
}
$v1Client=@{
    'agents/openai.yaml'='A1653BB7CC07C2FD01AE76CCFE5126A8428352EC2327B1B7F46EA9736EE5A0D2'
    'references/background.md'='52D777BC75FC7A3E1AFE9A416E863FBAFE97E6A530C8F388CCA00CBB50C1FF0B'
    'references/enrollment.md'='124BFC9F8AF3360010029A8FA65C3B289186468FBD408FC670258AC3D322D4EF'
    'references/sync.md'='15108917872B3A4568305D60B9AA8446CA88284FD003355BFD7B0992753484CD'
    'scripts/Invoke-LabCase.ps1'='361D1F0BC155852E5B591541AC72F95CAA20AF6D0219531330E3A5B8BCA3FF8F'
    'scripts/Join-LabOld.ps1'='AEBBFA4DB414B59231874DFEDB6FD4CE98386CB7D1BCC306BFD538133197D0DF'
    'scripts/LabMember.Common.ps1'='E5C43AB831E9576099A1E78FD7617A61BF0090CF459686E8F0859BAD8BB428E4'
    'scripts/Start-LabMember.ps1'='B93056DACB614E85096262A66AB677C0FC551542A9A058EDBD4BF194BBA3E096'
    'scripts/Test-LabOld.ps1'='246B4DFEE76420C90FB3ED0C4C05F22E21A1054BB82E1C28C69AA1CC86257CC1'
    'SKILL.md'='552B370004A6EACF7DE83919FAC37B78749D934AFE31C9FE428A004506A512D6'
}
function Assert-RealPath([string]$Path) {
    $x=[IO.Path]::GetFullPath($Path)
    while($x){
        if([IO.File]::Exists($x) -or [IO.Directory]::Exists($x)){
            $item=Get-Item -LiteralPath $x -Force -ErrorAction Stop
            if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Use a local directory without links or junctions.'}
        }
        $x=[IO.Path]::GetDirectoryName($x)
    }
}
function Get-Inventory([string]$Folder) {
    Assert-RealPath $Folder
    $inventory=@{}
    $walk=[Collections.Generic.Queue[string]]::new()
    $walk.Enqueue($Folder)
    while($walk.Count){
        foreach($file in Get-ChildItem -LiteralPath $walk.Dequeue() -Force){
            if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'A linked item was found in the skill. No changes made.'}
            if($file.PSIsContainer){
                if($file.FullName.Substring($Folder.Length+1) -cnotin 'agents','scripts','references'){throw 'Custom installation. Keep your current copy.'}
                $walk.Enqueue($file.FullName)
            }else{
                $name=$file.FullName.Substring($Folder.Length+1).Replace('\','/')
                if((!$expected.ContainsKey($name) -and !$v1Client.ContainsKey($name)) -or $file.Length -gt 524288){throw 'Private or custom files detected. Keep your current copy.'}
                $text=[IO.File]::ReadAllText($file.FullName,[Text.UTF8Encoding]::new($false,$true)).Replace(([string][char]13+[char]10),[string][char]10)
                $inventory[$name]=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text)))
            }
        }
    }
    return $inventory
}
function Test-Inventory($Actual,$ExpectedFiles){
    if($Actual.Count -ne $ExpectedFiles.Count){return $false}
    foreach($path in $ExpectedFiles.Keys){if($Actual[$path] -cne $ExpectedFiles[$path]){return $false}}
    return $true
}
if(!(Test-Inventory (Get-Inventory $source) $expected)){throw 'Package integrity error. Use a complete verified archive.'}
foreach($d in @($homeRoot,$skills,$destination,$backupBase)){Assert-RealPath $d}
$mode='Install'
if(Test-Path -LiteralPath $destination){
    $installed=Get-Inventory $destination
    if(Test-Inventory $installed $expected){$mode='Current'}
    elseif(Test-Inventory $installed $v1){$mode='Update';$priorFiles=$v1}
    elseif(Test-Inventory $installed $v1Client){$mode='Update';$priorFiles=$v1Client}
    else{throw 'This is not an unmodified public v1 installation. No files replaced.'}
}
$summary=[ordered]@{package='lab-old';version='2.0.0';operation=$mode;location=$destination;backup=$null;changed=$false;verified=$true;networkUsed=$false}
if($CheckOnly -or $mode -eq 'Current'){$summary|ConvertTo-Json -Compress;return}
# Stage outside the active skills directory and verify twice. Keep a rollback copy of v1.
$mutex=[Threading.Mutex]::new($false,'Local\LabOldMemberInstaller')
$held=$false
try {
    try{$held=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'Another member installation is active'}
    $null=[IO.Directory]::CreateDirectory($skills)
    $nonce=[guid]::NewGuid().ToString('N')
    $stage=Join-Path $homeRoot ('lab-old-stage-'+$nonce)
    if(Test-Path -LiteralPath $stage){throw 'Staging conflict'}
    foreach($name in $expected.Keys){
        $path=Join-Path $stage $name
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::Copy((Join-Path $source $name),$path,$false)
    }
    if(!(Test-Inventory (Get-Inventory $stage) $expected)){throw 'Staged copy check failed.'}
    if($mode -eq 'Update'){
        if(!(Test-Inventory (Get-Inventory $destination) $priorFiles)){throw 'Existing installation changed.'}
        $null=[IO.Directory]::CreateDirectory($backupBase)
        $backup=Join-Path $backupBase ('v1-'+$nonce)
        [IO.Directory]::Move($destination,$backup)
        $summary.backup=$backup
    }
    try{
        [IO.Directory]::Move($stage,$destination)
        if(!(Test-Inventory (Get-Inventory $destination) $expected)){throw 'Installed copy changed. Check backup.'}
        $summary.changed=$true
    }catch{
        if($summary.backup -and !(Test-Path -LiteralPath $destination)){[IO.Directory]::Move($summary.backup,$destination)}
        throw
    }
    $summary|ConvertTo-Json -Compress
}finally{
    if($held){$mutex.ReleaseMutex()}
    $mutex.Dispose()
}

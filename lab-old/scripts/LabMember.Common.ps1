# Windows client only. Never distribute a key or a workstation profile.
function Test-LabOrdinary([string]$Path) {
    $i=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'A link or redirected item was found in the pairing directory.'}
}
function Get-MemberHash([byte[]]$Data) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Data))
}
function Get-MemberPaths {
    if(!$IsWindows){throw 'Windows with OpenSSH is required.'}
    $homeDir=$env:USERPROFILE
    if($homeDir -notmatch '\A[A-Za-z]:\\' -or $homeDir -match '[%!"&|<>^#\r\n]'){throw 'Cannot safely build the local path.'}
    $sshDir=Join-Path $homeDir '.ssh'
    $device=Join-Path $sshDir 'lab-old-member'
    $sys=Join-Path $env:SystemRoot 'System32\OpenSSH'
    [ordered]@{
        sshDir=$sshDir; device=$device
        profile=(Join-Path $sshDir 'lab-old-skill.json')
        key=(Join-Path $device 'id_ed25519')
        request=(Join-Path $device 'LabOld.request.json')
        sealed=(Join-Path $device 'recipient.dpapi')
        own=(Join-Path $device 'owner.json')
        bin=(Join-Path $device 'bin')
        keygen=(Join-Path $sys 'ssh-keygen.exe')
        ssh=(Join-Path $sys 'ssh.exe')
        sftp=(Join-Path $sys 'sftp.exe')
        jobs=(Join-Path $homeDir 'LabOld\计算任务')
    }
}
function Assert-MemberAccess([string]$Folder) {
    Test-LabOrdinary $Folder
    $me=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl=Get-Acl -LiteralPath $Folder
    if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $me.Value -or !$acl.AreAccessRulesProtected){throw 'Pairing directory must be protected and owned by the signed-in user.'}
    $allowed=@($me.Value,'S-1-5-18','S-1-5-32-544')
    foreach($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){
      if($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $allowed){throw 'Unexpected access to the private pairing directory.'}
    }
}
function New-MemberDirectory([string]$Folder){
    if(Test-Path -LiteralPath $Folder){throw 'Destination exists. Refusing to overwrite.'}
    $null=New-Item -ItemType Directory -Path $Folder -ErrorAction Stop
    $me=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner($me)
    $acl.SetAccessRuleProtection($true,$false)
    foreach($id in @($me.Value,'S-1-5-18','S-1-5-32-544')){
      $sid=[Security.Principal.SecurityIdentifier]::new($id)
      $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    Set-Acl -LiteralPath $Folder -AclObject $acl
    Assert-MemberAccess $Folder
}
function Write-MemberBytes([string]$Path,[byte[]]$Data) {
    $io=[IO.File]::Open($Path,'CreateNew','Write','None')
    try{$io.Write($Data,0,$Data.Length);$io.Flush($true)}finally{$io.Dispose()}
}
function Write-MemberText([string]$Path,[string]$Data){
    Write-MemberBytes $Path ([Text.Encoding]::UTF8.GetBytes($Data))
}
function Read-MemberRecord([string]$Path) {
    Test-LabOrdinary $Path
    if((Get-Item -LiteralPath $Path).Length -gt 65536){throw 'Unexpected pairing file size.'}
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
}
function Get-LabBundle {
    [ordered]@{
        archive='easytier-windows-x86_64-v2.7.2.zip'
        zip='DB80FA6721DF18CD2A11DF9A9EE5061FC39D6CE2FFCA005F213EB2B5D9C8BC95'
        url='https://github.com/EasyTier/EasyTier/releases/download/v2.7.2/easytier-windows-x86_64-v2.7.2.zip'
        files=[ordered]@{
           'easytier-core.exe'='E0B4C1FDB1041E179235451AD6433D691E4B2978E87E8C762DB48CB7BAA747A9'
           'easytier-cli.exe'='2FE5D84768FA6E9942715310306F6759FC108A8F7715A446AC9E75EB6D3AC611'
           'wintun.dll'='E5DA8447DC2C320EDC0FC52FA01885C103DE8C118481F683643CACC3220DAFCE'
        }
    }
}
function Assert-MemberFile([string]$FileName,[string]$Digest) {
    Test-LabOrdinary $FileName
    if($Digest -cnotmatch '^[A-F0-9]{64}$' -or (Get-FileHash -LiteralPath $FileName -Algorithm SHA256).Hash -cne $Digest){throw ('Changed file: '+[IO.Path]::GetFileName($FileName))}
}
function Assert-MemberBundle($Paths) {
    Test-LabOrdinary $Paths.bin
    $bundle=Get-LabBundle
    foreach($name in $bundle.files.Keys){
      Assert-MemberFile (Join-Path $Paths.bin $name) $bundle.files[$name]
    }
    if(@(Get-ChildItem -LiteralPath $Paths.bin -Force).Count -ne $bundle.files.Count){throw 'Unexpected file in client program directory.'}
}
function Assert-MemberReady($Paths) {
    foreach($exe in $Paths.keygen,$Paths.ssh,$Paths.sftp){
        if(!(Test-Path -LiteralPath $exe -PathType Leaf)){throw 'Windows OpenSSH Client is required. Install the optional feature before continuing.'}
    }
    $real=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if([IO.Path]::GetFullPath($env:USERPROFILE) -ine $real -or $env:USERNAME -ine [Environment]::UserName){
      throw 'Run this in the signed-in Windows account. Do not prepare a key in a sandbox or service profile.'
    }
}
function Get-LabMemberSession($Paths,$Config){
    Test-LabOrdinary $Paths.sshDir
    Assert-MemberAccess $Paths.device
    $id=[string]$Config.pairingId
    if($id -cnotmatch '\A[a-f0-9]{32}\z' -or $Config.memberSchema -cne 'LabOld.Member.1' -or $Config.localUser -ine [Environment]::UserName -or $Config.workstation -ine $env:COMPUTERNAME -or $Config.remoteUser -cne ('lm'+$id.Substring(0,10)) -or $Config.server -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,62}\z'){
      throw 'Wrong device, user, or pairing record.'
    }
    $generation=[string]$Config.generation
    if($generation -cnotmatch '\A[a-f0-9]{32}\z'){throw 'Unexpected generation.'}
    $dir=Join-Path $Paths.device $generation
    Test-LabOrdinary $dir
    $conf=Join-Path $dir 'ssh_config'
    $pin=Join-Path $dir 'known_hosts'
    $et=Join-Path $dir 'member.toml'
    Assert-MemberFile $conf $Config.sshHash
    Assert-MemberFile $pin $Config.hostsHash
    Assert-MemberFile $et $Config.tunnelHash
    Test-LabOrdinary $Paths.key
    Assert-MemberFile ($Paths.key+'.pub') $Config.publicHash
    [pscustomobject]@{server=$Config.server;remoteUser=$Config.remoteUser;jobs=$Paths.jobs;sshConfig=$conf;etFile=$et;hosts=$pin;generation=$generation;expires=[long]$Config.expires}
}

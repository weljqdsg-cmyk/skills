#requires -Version 7.3
[CmdletBinding()]
param(
 [ValidateSet('Status','Prepare','Import')][string]$Action='Status',
 [string]$Approval,
 [ValidatePattern('\A[0-9a-fA-F]{64}\z')][string]$ApprovalSha256,
 [string]$Archive,
 [string]$DownloadDirectory
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'LabMember.Common.ps1')
$paths=Get-MemberPaths
$bundle=Get-LabBundle
function Get-LabPreparation {
    if(Test-Path -LiteralPath $paths.profile){
        $cur=Read-MemberRecord $paths.profile
        if(!$cur.Contains('memberSchema')){
            $localCheck=& (Join-Path $PSScriptRoot 'Test-LabOld.ps1') -Mode Local |ConvertFrom-Json
            if(!$localCheck.server -or !$localCheck.remoteUser){throw 'Existing profile is incomplete. Keep it and check the original launcher.'}
            return [ordered]@{state='already_configured';kind='original';untouched=$true}
        }
        $s=Get-LabMemberSession $paths $cur
        $status=if($s.expires -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()){'imported'}else{'renewal_required'}
        $saved=Read-MemberRecord $paths.own
        Assert-MemberFile $paths.request $saved.requestHash
        Assert-MemberFile ($paths.key+'.pub') $saved.publicHash
        return [ordered]@{state=$status;expiresUtc=[DateTimeOffset]::FromUnixTimeSeconds($s.expires).UtcDateTime.ToString('o');request=$paths.request;requestSha256=$saved.requestHash;untouched=$true}
    }
    if(Test-Path -LiteralPath $paths.device){
        Assert-MemberAccess $paths.device
        $own=Read-MemberRecord $paths.own
        if($own.user -ine [Environment]::UserName -or $own.workstation -ine $env:COMPUTERNAME){throw 'Wrong Windows account or computer.'}
        Assert-MemberFile $paths.request $own.requestHash
        Assert-MemberFile ($paths.key+'.pub') $own.publicHash
        Test-LabOrdinary $paths.key
        Test-LabOrdinary $paths.sealed
        return [ordered]@{state='waiting_for_approval';request=$paths.request;requestSha256=$own.requestHash;publicFingerprint=$own.publicFingerprint;upload='only_the_request_file'}
    }
    [ordered]@{state='new';hasOpenSsh=([bool]((Test-Path -LiteralPath $paths.keygen) -and (Test-Path -LiteralPath $paths.ssh) -and (Test-Path -LiteralPath $paths.sftp)));requiresNetwork=$false}
}
function New-DeviceRequest {
    if(!(Test-Path -LiteralPath $paths.sshDir)){[void][IO.Directory]::CreateDirectory($paths.sshDir)}
    Test-LabOrdinary $paths.sshDir
    $pending=Join-Path $paths.sshDir ('lab-old-preparing-'+[guid]::NewGuid().ToString('N'))
    New-MemberDirectory $pending
    $key=Join-Path $pending 'id_ed25519'
    $id=[guid]::NewGuid().ToString('N')
    $si=[Diagnostics.ProcessStartInfo]::new($paths.keygen)
    $si.UseShellExecute=$false
    $si.CreateNoWindow=$true
    $si.RedirectStandardInput=$true
    $si.RedirectStandardOutput=$true
    $si.RedirectStandardError=$true
    foreach($a in @('-q','-t','ed25519','-N','','-C','lab-old-member','-f',$key)){$si.ArgumentList.Add($a)}
    $process=[Diagnostics.Process]::Start($si)
    try{
       $process.StandardInput.Close()
       if(!$process.WaitForExit(20000)){if(!$process.HasExited){$process.Kill()};throw 'OpenSSH did not finish in time.'}
       if($process.ExitCode){throw 'Windows OpenSSH key generation failed.'}
    }finally{$process.Dispose()}
    $pub=[IO.File]::ReadAllText($key+'.pub').Trim()
    if($pub -cnotmatch '\Assh-ed25519 ([A-Za-z0-9+/]{68}) lab-old-member\z'){throw 'Invalid new public key.'}
    $public='ssh-ed25519 '+$Matches[1]
    $fingerprint=(& $paths.keygen -l -E sha256 -f ($key+'.pub'))
    if($LASTEXITCODE -ne 0 -or $fingerprint -cnotmatch '(SHA256:[A-Za-z0-9+/]{43})'){throw 'Cannot validate the new public key.'}
    $fp=$Matches[1]
    $rsa=[Security.Cryptography.RSA]::Create(3072)
    try{
      $r=[Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=LabOld-$id",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
      $r.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyEncipherment,$true))
      $cert=$r.CreateSelfSigned([DateTimeOffset]::UtcNow.AddHours(-1),[DateTimeOffset]::UtcNow.AddYears(3))
      $publicCert=[Convert]::ToBase64String($cert.RawData)
      $pfx=$rsa.ExportPkcs8PrivateKey()
      try{
        $dp=[Security.Cryptography.ProtectedData]::Protect($pfx,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        Write-MemberBytes (Join-Path $pending 'recipient.dpapi') $dp
      }finally{[Array]::Clear($pfx,0,$pfx.Length);$cert.Dispose()}
    }finally{$rsa.Dispose()}
    $req=[ordered]@{schema='LabOld.Request.1';id=$id;publicKey=$public;recipientCertificate=$publicCert}
    $file=Join-Path $pending 'LabOld.request.json'
    Write-MemberText $file ($req|ConvertTo-Json -Compress)
    $own=[ordered]@{user=[Environment]::UserName;workstation=$env:COMPUTERNAME;requestHash=(Get-FileHash -LiteralPath $file).Hash;publicHash=(Get-FileHash -LiteralPath ($key+'.pub')).Hash;publicFingerprint=$fp}
    Write-MemberText (Join-Path $pending 'owner.json') ($own|ConvertTo-Json -Compress)
    if((Test-Path -LiteralPath $paths.device) -or (Test-Path -LiteralPath $paths.profile)){throw 'Concurrent setup detected. Existing profile kept.'}
    if([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($pending)) -ine $paths.sshDir -or [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($paths.device)) -ine $paths.sshDir){throw 'Unexpected device location.'}
    [IO.Directory]::Move($pending,$paths.device)
}
function Assert-LabRelayRecord([string]$Endpoint,[string]$Pin){
    if($Endpoint -cnotmatch '\A(?:https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?/?|tcp://[a-zA-Z0-9.-]+:[0-9]{1,5})\z' -or
       $Pin -cnotmatch '\A[A-Za-z0-9+/]{43}=\z'){throw 'Unsupported relay.'}
    $url=$null
    if(![Uri]::TryCreate($Endpoint,[UriKind]::Absolute,[ref]$url) -or $url.Port -lt 1 -or $url.Port -gt 65535 -or
       $url.IsLoopback -or $url.IsUnc -or $url.HostNameType -notin 'Dns','IPv4' -or $url.Host -match '^(0\.|169\.254\.|255\.)'){throw 'Unsupported relay.'}
    $key=[Convert]::FromBase64String($Pin)
    if($key.Length -ne 32 -or [Convert]::ToBase64String($key) -cne $Pin -or [Linq.Enumerable]::SequenceEqual($key,[byte[]]::new(32))){throw 'Unexpected relay identity.'}
}
function Read-Approval {
    if(!$Approval -or !$ApprovalSha256){throw 'Supply the approved file and the SHA-256 supplied by the administrator through a trusted channel.'}
    $f=Get-Item -LiteralPath $Approval -Force
    if($f.Length -gt 65536 -or $f.Length -lt 256){throw 'Unexpected approval size.'}
    Test-LabOrdinary $f.FullName
    $bytes=[IO.File]::ReadAllBytes($f.FullName)
    if((Get-MemberHash $bytes) -ine $ApprovalSha256){throw 'Wrong approval checksum. No settings changed.'}
    $ownerInfo=Read-MemberRecord $paths.own
    Assert-MemberAccess $paths.device
    Assert-MemberFile $paths.request $ownerInfo.requestHash
    Assert-MemberFile ($paths.key+'.pub') $ownerInfo.publicHash
    Test-LabOrdinary $paths.sealed
    $req=Read-MemberRecord $paths.request
    $cert=$null;$pfx=$null
    try{
      $pfx=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($paths.sealed),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
      $cert=[Security.Cryptography.RSA]::Create()
      $consumed=0
      $cert.ImportPkcs8PrivateKey($pfx,[ref]$consumed)
      if($consumed -ne $pfx.Length){throw 'Unexpected recipient length.'}
      $cms=[Security.Cryptography.Pkcs.EnvelopedCms]::new()
      $cms.Decode($bytes)
      if($cms.RecipientInfos.Count -ne 1 -or $cms.ContentEncryptionAlgorithm.Oid.Value -ne '2.16.840.1.101.3.4.1.42'){throw 'Unexpected envelope.'}
      $cms.Decrypt($cms.RecipientInfos[0],$cert)
      $data=[Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content)|ConvertFrom-Json -AsHashtable
    }catch{throw 'Cannot open this invitation on this account. Use the same computer that created the request.'}
    finally{if($pfx){[Array]::Clear($pfx,0,$pfx.Length)};if($cert){$cert.Dispose()}}
    if($data.schema -cne 'LabOld.Grant.1' -or $data.requestHash -cne $ownerInfo.requestHash -or $data.id -cne $req.id -or $data.id -cnotmatch '\A[a-f0-9]{32}\z' -or $data.user -cne ('lm'+$req.id.Substring(0,10))){throw 'This invitation does not belong to this request.'}
    if([long]$data.expires -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()){throw 'This invitation expired. Ask the administrator to renew it.'}
    if($data.server -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}\z' -or $data.hostKey -cnotmatch '\Assh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}\z'){throw 'Invalid SSH target.'}
    if($data.network -cnotmatch '\A[A-Za-z0-9_.-]{1,100}\z' -or $data.credential -cnotmatch '\A[A-Za-z0-9+/]{43}=\z' -or $data.relayPin -cnotmatch '\A[A-Za-z0-9+/]{43}=\z'){throw 'Unexpected network profile.'}
    # All fields below are covered by the administrator's out-of-band approval digest.
    # Do not discover or replace a relay key from a live endpoint.
    Assert-LabRelayRecord $data.relay $data.relayPin
    $ip=[Net.IPAddress]::Parse([string]$data.serverIP)
    $addr=[Net.IPAddress]::Parse([string]$data.memberIP)
    if($ip.AddressFamily -ne 'InterNetwork' -or $addr.AddressFamily -ne 'InterNetwork' -or $ip.ToString() -cne $data.serverIP -or $addr.ToString() -cne $data.memberIP -or $ip -eq $addr -or $ip.ToString().Split('.')[0] -in '0','127' -or (($ip.ToString().Split('.')[0..2] -join '.') -ne ($addr.ToString().Split('.')[0..2] -join '.'))){throw 'Incorrect overlay addressing.'}
    return $data
}
function Install-LabBundle {
    if(Test-Path -LiteralPath $paths.bin){Assert-MemberBundle $paths;return}
    if($Archive -and $DownloadDirectory){throw 'Use either a local archive or an approved download directory.'}
    $zipPath=$Archive
    if(!$zipPath){
      if(!$DownloadDirectory){throw 'Select a local EasyTier ZIP with -Archive or an approved download folder with -DownloadDirectory.'}
      if($DownloadDirectory -notmatch '\A[A-Za-z]:\\'){throw 'Choose an absolute local download directory.'}
      [void][IO.Directory]::CreateDirectory($DownloadDirectory)
      Test-LabOrdinary $DownloadDirectory
      $zipPath=Join-Path $DownloadDirectory $bundle.archive
      if(!(Test-Path -LiteralPath $zipPath)){
        $temp=Join-Path $DownloadDirectory ('labold-'+[guid]::NewGuid().ToString('N')+'.part')
        $ProgressPreference='SilentlyContinue'
        Invoke-WebRequest -Uri $bundle.url -OutFile $temp -TimeoutSec 300 -MaximumRedirection 6 -ErrorAction Stop
        Assert-MemberFile $temp $bundle.zip
        [IO.File]::Move($temp,$zipPath)
      }
    }
    Assert-MemberFile $zipPath $bundle.zip
    $candidate=Join-Path $paths.device ('client-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($candidate)
    $z=[IO.Compression.ZipFile]::OpenRead($zipPath)
    try{
       foreach($name in $bundle.files.Keys){
           $ent=$z.GetEntry('easytier-windows-x86_64/'+$name)
           if(!$ent -or $ent.Length -gt 40MB){throw 'Unexpected client bundle.'}
           $path=Join-Path $candidate $name
           [IO.Compression.ZipFileExtensions]::ExtractToFile($ent,$path,$false)
           Assert-MemberFile $path $bundle.files[$name]
       }
    }finally{$z.Dispose()}
    if([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($candidate)) -ine $paths.device -or [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($paths.bin)) -ine $paths.device){throw 'Unexpected client path.'}
    [IO.Directory]::Move($candidate,$paths.bin)
    Assert-MemberBundle $paths
}
function Install-LabInvitation($d){
    $old=$null
    if(Test-Path -LiteralPath $paths.profile){
      $old=Read-MemberRecord $paths.profile
      $before=Get-LabMemberSession $paths $old
      if($d.id -cne $old.pairingId -or $d.server -ine $before.server -or $d.user -ine $before.remoteUser -or [IO.File]::ReadAllText($before.hosts).Trim() -cne ('lab-old '+$d.hostKey)){throw 'Identity or SSH host changed. Retain the previous profile and verify the host separately.'}
      if($old.approvalSha256 -ieq $ApprovalSha256){return [ordered]@{state='already_imported';untouched=$true}}
      if([long]$d.expires -le [long]$before.expires){throw 'An older or equivalent approval cannot replace the current one.'}
      $oldHash=(Get-FileHash -LiteralPath $paths.profile).Hash
    }
    Install-LabBundle
    $gen=[guid]::NewGuid().ToString('N')
    $dir=Join-Path $paths.device $gen
    $null=New-Item -ItemType Directory -Path $dir -ErrorAction Stop
    $pin=Join-Path $dir 'known_hosts'
    $cfgFile=Join-Path $dir 'ssh_config'
    $et=Join-Path $dir 'member.toml'
    $lf=[string][char]10
    $tag='lab-old '+$d.hostKey
    Write-MemberText $pin ($tag+$lf)
    $sshText=@(
      'Host lab-old','    HostName 127.0.0.1','    Port 22023',('    User '+$d.user),
      ('    IdentityFile "'+$paths.key.Replace('\','/')+'"'),
      '    HostKeyAlias lab-old','    HostKeyAlgorithms ssh-ed25519',
      ('    UserKnownHostsFile "'+$pin.Replace('\','/')+'"'),
      '    StrictHostKeyChecking yes','    GlobalKnownHostsFile none','    UpdateHostKeys no',
      '    BatchMode yes','    IdentitiesOnly yes','    PreferredAuthentications publickey',
      '    PasswordAuthentication no','    ForwardAgent no','    ClearAllForwardings yes',
      '    ConnectTimeout 12','    ConnectionAttempts 1'
    ) -join $lf
    Write-MemberText $cfgFile ($sshText+$lf)
    $settings=@(& $paths.ssh -G -T -F $cfgFile lab-old)
    if($LASTEXITCODE -ne 0 -or ('user '+$d.user) -notin $settings -or 'hostname 127.0.0.1' -notin $settings -or 'port 22023' -notin $settings -or !($settings -match '^stricthostkeychecking (true|yes)$')){throw 'OpenSSH rejected the isolated profile.'}
    $sshFp=& $paths.keygen -lf $pin -E sha256
    if($LASTEXITCODE -ne 0 -or $sshFp -cnotmatch '(SHA256:[A-Za-z0-9+/]{43})'){throw 'Invalid server host key.'}
    $sshFingerprint=$Matches[1]
    $toml=@('listeners = []','[network_identity]',('network_name = "'+$d.network+'"'),'network_secret = ""',
         '[secure_mode]','enabled = true',('local_private_key = "'+$d.credential+'"'),
         '[[peer]]',('uri = "'+$d.relay+'"'),('peer_public_key = "'+$d.relayPin+'"')) -join $lf
    Write-MemberText $et ($toml+$lf)
    $cfg=[ordered]@{
       memberSchema='LabOld.Member.1';pairingId=$d.id;generation=$gen;approvalSha256=$ApprovalSha256.ToUpperInvariant()
       server=$d.server;remoteUser=$d.user;workstation=$env:COMPUTERNAME;localUser=[Environment]::UserName
       serverIP=$d.serverIP;memberIP=$d.memberIP;relayPin=$d.relayPin;expires=[long]$d.expires
       sshHash=(Get-FileHash -LiteralPath $cfgFile).Hash;hostsHash=(Get-FileHash -LiteralPath $pin).Hash
       tunnelHash=(Get-FileHash -LiteralPath $et).Hash;publicHash=(Get-FileHash -LiteralPath ($paths.key+'.pub')).Hash
    }
    $null=Get-LabMemberSession $paths $cfg
    $stage=Join-Path $dir 'pending.json'
    Write-MemberText $stage ($cfg|ConvertTo-Json -Compress)
    if($old){
       Assert-MemberFile $paths.profile $oldHash
       [IO.File]::Replace($stage,$paths.profile,(Join-Path $dir 'previous.json'))
    }else{[IO.File]::Move($stage,$paths.profile)}
    [ordered]@{state='imported';serverFingerprint=$sshFingerprint;expiresUtc=([DateTimeOffset]::FromUnixTimeSeconds([long]$d.expires).UtcDateTime.ToString('o'));next='Test-LabOld.ps1 -Mode Check';connected=$false;renewed=[bool]$old}
}
function Publish-RequestCopy($Status){
    if($Status.state -notin 'waiting_for_approval','renewal_required','imported'){return $Status}
    # A member never has to open the directory that holds private keys.
    $folder=$env:USERPROFILE
    foreach($part in 'LabOld','Requests',$Status.requestSha256.Substring(0,16)){
        $folder=Join-Path $folder $part
        [void][IO.Directory]::CreateDirectory($folder)
        Test-LabOrdinary $folder
    }
    $copy=Join-Path $folder 'LabOld.request.json'
    if(!(Test-Path -LiteralPath $copy)){
        $content=[IO.File]::ReadAllBytes($Status.request)
        if((Get-MemberHash $content) -cne $Status.requestSha256){throw 'Request changed while preparing the public copy.'}
        $public=[Text.Encoding]::UTF8.GetString($content) |ConvertFrom-Json -AsHashtable
        if(($public.Keys -join ',') -cne 'schema,id,publicKey,recipientCertificate' -or $public.schema -cne 'LabOld.Request.1'){throw 'Unexpected request schema.'}
        Write-MemberBytes $copy $content
    }
    Assert-MemberFile $copy $Status.requestSha256
    $Status.request=$copy
    return $Status
}
if($Action -eq 'Status'){Get-LabPreparation | ConvertTo-Json -Compress;return}
Assert-MemberReady $paths
$now=Get-LabPreparation
if($Action -eq 'Prepare'){
   if($now.state -eq 'new'){New-DeviceRequest}
   Publish-RequestCopy (Get-LabPreparation) |ConvertTo-Json -Compress
   return
}
if($now.state -notin 'waiting_for_approval','renewal_required','imported'){throw 'Create a request on a new member account first. Existing workstation settings are never replaced.'}
$d=Read-Approval
Install-LabInvitation $d |ConvertTo-Json -Compress

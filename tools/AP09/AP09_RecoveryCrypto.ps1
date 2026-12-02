# KGVREC01: AES-256-GCM, PBKDF2-HMAC-SHA256 (600000), authenticated header.
function Get-RecHash([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}
function Read-RecPassword([string]$Prompt) {
    $s=Read-Host $Prompt -AsSecureString
    try { return [Net.NetworkCredential]::new('', $s).Password } finally { $s.Dispose() }
}
function Get-RecKey([string]$Password,[byte[]]$Salt) {
    $d=[Security.Cryptography.Rfc2898DeriveBytes]::new($Password,$Salt,600000,[Security.Cryptography.HashAlgorithmName]::SHA256)
    try { return ,$d.GetBytes(32) } finally { $d.Dispose() }
}
function Write-RecArchive([string]$Path,[byte[]]$Plain,[string]$Password) {
    if ($Plain.Length -gt 512MB -or $Plain.Length -eq 0) { throw 'RECOVERY_SIZE_LIMIT' }
    $salt=[Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
    $nonce=[Security.Cryptography.RandomNumberGenerator]::GetBytes(12)
    $header=[byte[]]([Text.Encoding]::ASCII.GetBytes('KGVREC01')+$salt+$nonce)
    $key=Get-RecKey $Password $salt
    $cipher=[byte[]]::new($Plain.Length); $tag=[byte[]]::new(16)
    $aes=[Security.Cryptography.AesGcm]::new($key,16)
    try {
        $aes.Encrypt($nonce,$Plain,$cipher,$tag,$header)
        $f=[IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {
            $f.Write($header,0,$header.Length); $f.Write($tag,0,$tag.Length); $f.Write($cipher,0,$cipher.Length); $f.Flush($true)
        } finally { $f.Dispose() }
    } finally { $aes.Dispose(); [Array]::Clear($key,0,$key.Length) }
}
function Read-RecArchive([string]$Path,[string]$Password) {
    $length=(Get-Item -LiteralPath $Path).Length
    if ($length -le 52 -or $length -gt (512MB+52)) {throw 'RECOVERY_FORMAT_INVALID'}
    $f=[IO.File]::ReadAllBytes($Path)
    if ($f.Length -le 52 -or $f.Length -gt (512MB+52) -or [Text.Encoding]::ASCII.GetString($f,0,8) -cne 'KGVREC01') {throw 'RECOVERY_FORMAT_INVALID'}
    $header=[byte[]]$f[0..35]; $salt=[byte[]]$f[8..23]; $nonce=[byte[]]$f[24..35]; $tag=[byte[]]$f[36..51]
    $cipher=[byte[]]::new($f.Length-52); [Array]::Copy($f,52,$cipher,0,$cipher.Length)
    $key=Get-RecKey $Password $salt
    $plain=[byte[]]::new($cipher.Length); $aes=[Security.Cryptography.AesGcm]::new($key,16)
    try { $aes.Decrypt($nonce,$cipher,$tag,$plain,$header); return ,$plain }
    catch { [Array]::Clear($plain,0,$plain.Length); throw 'RECOVERY_AUTHENTICATION_FAILED' }
    finally { $aes.Dispose(); [Array]::Clear($key,0,$key.Length) }
}
function Read-RecEntry($Entry) {
    if ($Entry.Length -gt 150MB) {throw 'RECOVERY_ENTRY_TOO_LARGE'}
    $s=$Entry.Open(); $m=[IO.MemoryStream]::new()
    try { $s.CopyTo($m); return ,$m.ToArray() } finally { $s.Dispose(); $m.Dispose() }
}
function Test-RecZip([byte[]]$Plain,[string]$Target,[string]$Commit,[string]$ExpectedRunId='') {
    $m=[IO.MemoryStream]::new($Plain,$false); $z=[IO.Compression.ZipArchive]::new($m,[IO.Compression.ZipArchiveMode]::Read)
    try {
        $names=@($z.Entries | ForEach-Object FullName)
        if (@($names | Select-Object -Unique).Count -ne $names.Count) { throw 'RECOVERY_DUPLICATE_ENTRY' }
        $entry=$z.GetEntry('inventory.json'); if ($null -eq $entry) {throw 'RECOVERY_MANIFEST_MISSING'}
        $meta=([Text.Encoding]::UTF8.GetString((Read-RecEntry $entry)) | ConvertFrom-Json -AsHashtable)
        if ($meta.target -cne $Target -or $meta.commit -cne $Commit -or $meta.format -cne 'KGVREC01' -or ($ExpectedRunId -and $meta.runId -cne $ExpectedRunId)) {throw 'RECOVERY_MANIFEST_MISMATCH'}
        if ($names.Count -ne ($meta.files.Count+1) -or @($meta.files | ForEach-Object name | Select-Object -Unique).Count -ne $meta.files.Count) {throw 'RECOVERY_ENTRY_COUNT'}
        foreach ($row in $meta.files) {
            $n=[string]$row.name
            if ($n -cnotmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or ($n -split '/') -contains '..' -or ($n -split '/') -contains '.') {throw 'RECOVERY_ENTRY_NAME'}
            $e=$z.GetEntry($n); if ($null -eq $e) {throw 'RECOVERY_ENTRY_MISSING'}
            $b=Read-RecEntry $e
            try { if ($b.Length -ne [long]$row.bytes -or (Get-RecHash $b) -cne $row.sha256) {throw 'RECOVERY_ENTRY_HASH'} }
            finally { [Array]::Clear($b,0,$b.Length) }
        }
        return $meta.files.Count
    } finally { $z.Dispose(); $m.Dispose() }
}
function Assert-RecProtectedWindows {
    if (-not $IsWindows) {throw 'RECOVERY_WINDOWS_REQUIRED'}
    $admin=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) {throw 'RECOVERY_ADMIN_REQUIRED'}
    $ok=$false
    try {
        $v=@(Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume | Where-Object DriveLetter -EQ 'C:')
        if ($v.Count -eq 1) {
            $p=Invoke-CimMethod -InputObject $v[0] -MethodName GetProtectionStatus
            $c=Invoke-CimMethod -InputObject $v[0] -MethodName GetConversionStatus
            $ok=($p.ReturnValue -eq 0 -and $p.ProtectionStatus -eq 1 -and $c.ReturnValue -eq 0 -and $c.ConversionStatus -eq 1 -and $c.EncryptionPercentage -eq 100)
        }
    } catch { }
    if (-not $ok) {
        $txt=(& manage-bde.exe -status C: 2>&1 | ForEach-Object {[string]$_}) -join "`n"; $ec=$LASTEXITCODE
        $ok=($ec -eq 0 -and $txt -match '(?im)^\s*(?:Schutzstatus:\s+Der Schutz ist aktiviert\.?|Protection Status:\s+Protection On)\s*$' -and $txt -match '(?im)^\s*(?:Verschlüsselt \(Prozent\)|Percentage Encrypted):\s+100(?:[,.]0+)?\s*%\s*$')
    }
    if (-not $ok) {throw 'RECOVERY_BITLOCKER_NOT_VERIFIED'}
    foreach($p in @(Get-CimInstance Win32_PageFileUsage)){if($p.Name -notmatch '^[Cc]:\\'){throw 'RECOVERY_PAGEFILE_NOT_PROTECTED'}}
    foreach($p in @($env:LOCALAPPDATA,$env:TEMP)){if([IO.Path]::GetFullPath($p) -notmatch '^[Cc]:\\'){throw 'RECOVERY_LOCAL_PATH_NOT_PROTECTED'}}
}

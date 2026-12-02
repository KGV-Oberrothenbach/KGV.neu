[CmdletBinding()]
param([Parameter(Mandatory)][string]$ResultPath,[ValidateSet('Probe','Frisch')][string]$Mode='Probe',[ValidatePattern('^[a-f0-9]{32}$')][string]$RunId=([guid]::NewGuid().ToString('N')))
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$prod='itjcabiibuodkxayhvjq'; $commit='f2dfae0e3a2872167259f56924e55fadbb770668'
$report=[ordered]@{purpose='AP09_PORTABLE_RECOVERY';schemaVersion=1;target=$prod;commit=$commit;runId=$RunId;mode=$Mode;productionReady=$false;writesToProduction=$false;writesToDemo=$false;status='OFFEN';startedUtc=[DateTime]::UtcNow.ToString('o');files=0;archiveVerified=$false;separatePhysicalDisk=$false;driveOriginalsIncluded=$false;phase='Initialisierung'}
. (Join-Path $PSScriptRoot 'AP09_RecoveryCrypto.ps1')
$plain=$null; $back=$null; $password=$null; $confirm=$null; $output=$null; $mem=$null; $zip=$null; $failure=$false
function Assert-NoReparse([string]$Path) {
    $p=[IO.Path]::GetFullPath($Path)
    while ($p) {
        if (-not (Test-Path -LiteralPath $p) -or ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'RECOVERY_PATH_NOT_VERIFIED'}
        $parent=Split-Path -Parent $p; if ($parent -eq $p) {break}; $p=$parent
    }
}
function Find-Source([string]$Prefix,[string[]]$Purposes,[string[]]$Names) {
    foreach ($d in @(Get-ChildItem -LiteralPath $env:LOCALAPPDATA -Directory -Filter ($Prefix+'*') | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($d.Name -cnotmatch ('^'+[regex]::Escape($Prefix)+'[0-9a-f]{32}$')) {continue}
        if ($Mode -ceq 'Frisch' -and $d.Name -cne ($Prefix+$RunId)) {continue}
        try {
            Assert-NoReparse $d.FullName
            $f=Join-Path $d.FullName 'Sicherungsmanifest.json'; Assert-NoReparse $f
            $m=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json -AsHashtable
            if ($m.target -cne $prod -or $m.commit -cne $commit -or $m.purpose -cnotin $Purposes -or ($Mode -ceq 'Frisch' -and $m.runId -cne $RunId)) {continue}
            $existing=@($m.files | ForEach-Object name)
            if (@($Names | Where-Object {$_ -cnotin $existing}).Count -ne 0 -or @($existing | Select-Object -Unique).Count -ne $existing.Count) {continue}
            return @{folder=$d.FullName;manifest=$m;names=$Names}
        } catch {continue}
    }
    throw 'RECOVERY_SOURCE_MANIFEST_NOT_FOUND'
}
function Add-VerifiedSource($Source,$Zip,$Inventory) {
    foreach ($n in $Source.names) {
        if ($n -cnotmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or ($n -split '/') -contains '..' -or ($n -split '/') -contains '.') {throw 'RECOVERY_SOURCE_NAME'}
        $r=@($Source.manifest.files | Where-Object {$_.name -ceq $n}); if ($r.Count -ne 1) {throw 'RECOVERY_SOURCE_ROW'}
        $f=Join-Path $Source.folder ('encrypted/'+$n+'.dpapi'); Assert-NoReparse $f
        if ((Get-Item -LiteralPath $f).Length -gt 150MB) {throw 'RECOVERY_SOURCE_SIZE'}
        $c=[IO.File]::ReadAllBytes($f)
        if ((Get-RecHash $c) -cne $r[0].encryptedSha256) {throw 'RECOVERY_SOURCE_CIPHER_HASH'}
        $b=[Security.Cryptography.ProtectedData]::Unprotect($c,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        try {
            if ($b.Length -ne [long]$r[0].bytes -or (Get-RecHash $b) -cne $r[0].sha256) {throw 'RECOVERY_SOURCE_PLAIN_HASH'}
            if (@($Inventory | Where-Object name -CEQ $n).Count -ne 0) {throw 'RECOVERY_DUPLICATE_NAME'}
            $entry=$Zip.CreateEntry($n,[IO.Compression.CompressionLevel]::Optimal); $s=$entry.Open()
            try { $s.Write($b,0,$b.Length) } finally { $s.Dispose() }
            $Inventory.Add([ordered]@{name=$n;bytes=$b.Length;sha256=$r[0].sha256;sourcePurpose=$Source.manifest.purpose})
        } finally { [Array]::Clear($b,0,$b.Length) }
    }
}
try {
    if (-not $IsWindows -or $PSVersionTable.PSVersion.Major -lt 7 -or -not [Security.Cryptography.AesGcm]::IsSupported) {throw 'RECOVERY_PLATFORM_UNSUPPORTED'}
    Assert-RecProtectedWindows
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $report.phase='Vorhandene Sicherungen lokalisieren'
    Assert-NoReparse $env:LOCALAPPDATA; Assert-NoReparse $env:TEMP
    $db=@('01-public-schema.sql','02-public-data.sql','03-auth-schema.sql','04-auth-data.sql','05-storage-schema.sql','06-storage-data.sql','07-roles.sql','08-history-schema.sql','09-history-data.sql')
    $combined=@('10-combined-schema.sql','11-combined-data.sql')
    $storage=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_Storage.tsv') -Delimiter "`t" | ForEach-Object {'pdf-templates/'+$_.path})
    $edge=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeRollback.tsv') -Delimiter "`t" | ForEach-Object {'edge/'+$_.slug+'/'+$_.file})+@('EdgeRollbackKonfiguration.json','DriveReferenzen.json')
    $config=@('AuthKonfiguration.json','DataAPIKonfiguration.json','StorageKonfiguration.json')
    if ($storage.Count -ne 32 -or $edge.Count -ne 28) {throw 'RECOVERY_INVENTORY_COUNT'}
    if ($Mode -ceq 'Probe') {
        $sources=@((Find-Source 'KGV_AP09_ProbeBackup_' @('PROBE_KEINE_FINALSICHERUNG') $db),(Find-Source 'KGV_AP09_CombinedProbe_' @('AP09_COMBINED_BACKUP_REHEARSAL') $combined),(Find-Source 'KGV_AP09_ProbeBackup_' @('PROBE_STORAGE_KEINE_FINALSICHERUNG') $storage),(Find-Source 'KGV_AP09_Components_' @('AP09_COMPONENT_PROBE_NOT_FINAL_BACKUP','AP09_COMPONENT_SUPPLEMENT') $edge),(Find-Source 'KGV_AP09_Components_' @('AP09_COMPONENT_SUPPLEMENT') $config))
        $count=74
    } else {
        $sources=@((Find-Source 'KGV_AP09_FinalBackup_' @('AP09_FRESH_DB_STORAGE') ($db+$combined+$storage)),(Find-Source 'KGV_AP09_FinalComponents_' @('AP09_FRESH_COMPONENTS') ($edge+$config+@('DriveManuell.json'))))
        $count=75
    }
    $report.phase='Separaten physischen Datenträger prüfen'
    $dest=(Read-Host 'Vorhandenen Sicherungsordner auf EXTERNEM Datenträger eingeben (z.B. E:\KGV)').Trim().Trim('"')
    if ($dest -cnotmatch '^[A-Za-z]:\\' -or -not (Test-Path -LiteralPath $dest -PathType Container)) {throw 'RECOVERY_DESTINATION_INVALID'}
    Assert-NoReparse $dest
    $dest=[IO.Path]::GetFullPath($dest); $letter=$dest.Substring(0,1).ToUpperInvariant()
    $cp=@(Get-Partition -DriveLetter C); $dp=@(Get-Partition -DriveLetter $letter)
    if ($cp.Count -ne 1 -or $dp.Count -ne 1 -or $cp[0].DiskNumber -eq $dp[0].DiskNumber) {throw 'RECOVERY_NOT_SEPARATE_DISK'}
    $disk=@(Get-Disk -Number $dp[0].DiskNumber)
    if ($disk.Count -ne 1 -or [string]$disk[0].BusType -cne 'USB') {throw 'RECOVERY_EXTERNAL_USB_NOT_VERIFIED'}
    $report.separatePhysicalDisk=$true
    $report.phase='Recovery-Passphrase lokal eingeben'
    Write-Host 'Mindestens 20 Zeichen, einzigartig, sicher getrennt vom Datenträger aufbewahren. Nicht in den Chat einfügen.'
    $password=Read-RecPassword 'Neue Recovery-Passphrase'; $confirm=Read-RecPassword 'Recovery-Passphrase wiederholen'
    if ($password.Length -lt 20 -or $password -cne $confirm) {throw 'RECOVERY_PASSPHRASE_INVALID'}
    $confirm=$null
    $report.phase='Entschlüsselung und Aufbau ausschließlich im Speicher'
    $mem=[IO.MemoryStream]::new(); $zip=[IO.Compression.ZipArchive]::new($mem,[IO.Compression.ZipArchiveMode]::Create,$true)
    $inventory=[Collections.Generic.List[object]]::new()
    foreach($src in $sources){Add-VerifiedSource $src $zip $inventory}
    if ($inventory.Count -ne $count) {throw 'RECOVERY_FILE_COUNT'}
    $meta=[ordered]@{format='KGVREC01';target=$prod;commit=$commit;mode=$Mode;runId=$RunId;createdUtc=[DateTime]::UtcNow.ToString('o');files=$inventory.ToArray();driveOriginalsIncluded=$false;notes=$(if($Mode -ceq 'Frisch'){'Laufgebundene Schema-/Daten-/Storage- und Komponentensicherung. Drive-Originale und Secret-Werte separat erhalten; DriveManuell.json enthaelt Inventar und Bedienerbestaetigung.'}else{'Probe ist kein aktueller konsistenter Cutover-Snapshot. Drive-Originale und Secret-Werte separat erhalten.'})}
    $mb=[Text.Encoding]::UTF8.GetBytes(($meta | ConvertTo-Json -Depth 10)); $entry=$zip.CreateEntry('inventory.json'); $s=$entry.Open()
    try {$s.Write($mb,0,$mb.Length)} finally {$s.Dispose()}
    $zip.Dispose(); $zip=$null
    if ($mem.Length -gt 512MB) {throw 'RECOVERY_SIZE_LIMIT'}
    $plain=$mem.ToArray()
    $report.phase='Verschlüsselte Kopie schreiben und vollständig rücklesen'
    $output=Join-Path $dest ('KGV_AP09_'+$Mode+'_'+$RunId+'.kgvrec')
    Write-RecArchive $output $plain $password
    $back=Read-RecArchive $output $password
    if ((Get-RecHash $back) -cne (Get-RecHash $plain)) {throw 'RECOVERY_ROUNDTRIP_HASH'}
    $verified=Test-RecZip $back $prod $commit $RunId
    if ($verified -ne $count) {throw 'RECOVERY_VERIFIED_COUNT'}
    # Authentifizierung muss auch bei falscher Passphrase scheitern.
    $rejected=$false
    try { $wrong=Read-RecArchive $output ($password+'-INVALID'); [Array]::Clear($wrong,0,$wrong.Length) } catch { if ($_.Exception.Message -ceq 'RECOVERY_AUTHENTICATION_FAILED') {$rejected=$true} }
    if (-not $rejected) {throw 'RECOVERY_WRONG_PASSWORD_NOT_REJECTED'}
    $report.phase='Portablen Leser mitliefern'
    foreach ($n in @('AP09_RecoveryCrypto.ps1','AP09_RecoveryLeser.ps1','AP09_Recoveryformat.md')) {
        $from=Join-Path $PSScriptRoot $n; $to=Join-Path $dest ($RunId+'_'+$n)
        [IO.File]::Copy($from,$to,$false)
        if ((Get-FileHash -LiteralPath $from).Hash -cne (Get-FileHash -LiteralPath $to).Hash) {throw 'RECOVERY_READER_HASH'}
    }
    $report.files=$count; $report.archiveVerified=$true; $report.wrongPasswordRejected=$true; $report.archiveSha256=(Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash.ToLowerInvariant(); $report.archiveBytes=(Get-Item -LiteralPath $output).Length
    $report.archiveName=[IO.Path]::GetFileName($output); $report.status='PORTABLE_RECOVERY_KOPIE_OK'
    Write-Host "Recovery-Kopie erfolgreich verifiziert: $output" -ForegroundColor Green
    Write-Host 'Passphrase getrennt und sicher aufbewahren. Datenträger erst nach sicherem Auswerfen abziehen.'
} catch {
    $failure=$true; $report.status='RECOVERY_ABGEBROCHEN'; $report.errorType=$_.Exception.GetType().Name; $report.line=$_.InvocationInfo.ScriptLineNumber
    if ($_.Exception.Message -cmatch '^RECOVERY_[A-Z_]+$') {$report.reason=$_.Exception.Message} else {$report.reason='UNEXPECTED_ERROR_NO_RAW_DATA'}
    Write-Warning ('Recovery-Probe abgebrochen: '+$report.reason)
} finally {
    if ($null -ne $zip) {$zip.Dispose()}; if ($null -ne $mem) { $buf=$mem.GetBuffer(); [Array]::Clear($buf,0,$buf.Length); $mem.Dispose() }
    if ($null -ne $plain) {[Array]::Clear($plain,0,$plain.Length)}; if ($null -ne $back) {[Array]::Clear($back,0,$back.Length)}
    $password=$null; $confirm=$null
    $report.finishedUtc=[DateTime]::UtcNow.ToString('o'); $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
if ($failure) {exit 1}; exit 0

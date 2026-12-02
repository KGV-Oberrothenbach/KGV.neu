[CmdletBinding()]
param([Parameter(Mandatory)][string]$ArchivePath,[string]$ExportZipPath='')
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$crypto=Join-Path $PSScriptRoot ($MyInvocation.MyCommand.Name -replace 'RecoveryLeser\.ps1$','RecoveryCrypto.ps1')
. $crypto
$plain=$null; $password=$null
try {
    Assert-RecProtectedWindows
    if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) {throw 'RECOVERY_ARCHIVE_MISSING'}
    $password=Read-RecPassword 'Separat aufbewahrte Recovery-Passphrase'
    $plain=Read-RecArchive $ArchivePath $password
    $n=Test-RecZip $plain 'itjcabiibuodkxayhvjq' 'f2dfae0e3a2872167259f56924e55fadbb770668'
    Write-Host "Authentifizierung und $n Dateiprüfsummen erfolgreich. Keine DPAPI-Anmeldung erforderlich." -ForegroundColor Green
    if ($ExportZipPath) {
        $out=[IO.Path]::GetFullPath($ExportZipPath)
        if ($out -notmatch '^[Cc]:\\' -or [IO.Path]::GetExtension($out) -ine '.zip' -or (Test-Path -LiteralPath $out)) {throw 'RECOVERY_EXPORT_PATH_INVALID'}
        $p=Split-Path -Parent $out
        while($p){
            if (-not (Test-Path -LiteralPath $p -PathType Container) -or ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'RECOVERY_EXPORT_PATH_UNVERIFIED'}
            $parent=Split-Path -Parent $p; if($parent -eq $p){break}; $p=$parent
        }
        if ((Read-Host 'Klartext-ZIP nur in privater geschützter Ablage erzeugen. Exakt eingeben: RECOVERY EXPORT') -cne 'RECOVERY EXPORT') {throw 'RECOVERY_EXPORT_NOT_CONFIRMED'}
        $s=[IO.File]::Open($out,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {$s.Write($plain,0,$plain.Length);$s.Flush($true)} finally {$s.Dispose()}
        Write-Host 'ZIP erzeugt. Enthält vertrauliche Vereinsdaten; nicht hochladen, nicht in Cloud oder Git kopieren.'
    }
} catch { Write-Warning 'Recovery-Lesen fehlgeschlagen; keine Rohdaten ausgegeben.'; exit 1 }
finally {if($null -ne $plain){[Array]::Clear($plain,0,$plain.Length)};$password=$null}

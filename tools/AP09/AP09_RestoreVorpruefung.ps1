[CmdletBinding()]
param([Parameter(Mandatory)][string]$ResultPath, [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}$')][string]$RunId)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$repo = 'C:\Programmieren\KGV\KGV.neu'
$prod = 'itjcabiibuodkxayhvjq'
$commit = 'f2dfae0e3a2872167259f56924e55fadbb770668'
$expected = 'AP09BASE_255_1e26e9b8a81757fee907547bf7d8f94f_97_80_112_0_4_12_11_0_32_18_ad25fb3672904b38c756227817a2bca6_END'
$report = [ordered]@{
    schemaVersion = 1; purpose = 'AP09_READ_ONLY_COMBINED_BACKUP_REHEARSAL'
    target = $prod; commit = $commit; productionReady = $false; writesToProduction = $false
    startedUtc = [DateTime]::UtcNow.ToString('o'); status = 'OFFEN'
    steps = [System.Collections.Generic.List[object]]::new()
    blockers = @('Keine verbindliche Produktivsicherung: Probe ohne Wartungsfenster.',
        'Wiederherstellung im isolierten Replay noch nachzuweisen.',
        'Unabhängige Recovery-Kopie und nachgewiesene Restore-Umgebung offen.')
}
$failure = $false
$stage = $null
$private = $null
$raw = $null
$linked = $false
$locationPushed = $false
$baselineBefore = $false
$before = @()
$script:diag = [ordered]@{}
$localManifest = [System.Collections.Generic.List[object]]::new()
$http=$null; $key=$null; $keys=$null; $keyText=$null; $previous=$null
function Step([string]$Name,[string]$Status,[object]$Details) {
    $report.steps.Add([ordered]@{name=$Name;status=$Status;details=$Details})
    Write-Host ('{0}: {1}' -f $Name,$Status)
}
function Stop-Probe([string]$Reason) {
    $script:diag['failedCheck']=$Reason
    throw $Reason
}
function Native([string]$Program,[string[]]$Arguments,[string]$Operation) {
    $script:diag = [ordered]@{operation=$Operation}
    $lines = @(& $Program @Arguments 2>&1 | ForEach-Object { [string]$_ })
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        $script:diag['exitCode'] = $code
        Stop-Probe 'Externer Befehl fehlgeschlagen; Rohdaten bleiben unveröffentlicht.'
    }
    return ($lines -join "`n")
}
function Sb([string[]]$Arguments,[string]$Operation) {
    Native 'npx' (@('--yes','supabase@2.121.0')+$Arguments) $Operation
}
function Assert-Target {
    $f = Join-Path (Get-Location).Path 'supabase/.temp/project-ref'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Stop-Probe 'Projektverknüpfung fehlt.' }
    if ((Get-Content -LiteralPath $f -Raw).Trim() -cne $prod) { Stop-Probe 'Falsches Zielprojekt.' }
}
function Failed([string]$Name,[System.Management.Automation.ErrorRecord]$ErrorRecord) {
    Step $Name 'FEHLER' @{errorType=$ErrorRecord.Exception.GetType().Name;scriptLine=$ErrorRecord.InvocationInfo.ScriptLineNumber;diagnostic=$script:diag}
}
function Baseline {
    Assert-Target
    $help = Sb @('db','query','--help') 'SQL-Hilfe'
    if ($help -notmatch '--linked' -or $help -notmatch '--file' -or $help -notmatch '--yes') {
        Stop-Probe 'Lesender SQL-Kanal mit eindeutiger Zielkontrolle nicht verfügbar.'
    }
    $queryArgs = @('db','query','--linked','--yes','--file',(Join-Path $PSScriptRoot 'AP09_Baseline.sql'))
    if ($help -match '--output-format') { $queryArgs += @('--output-format','json') }
    $out = Sb $queryArgs 'Ausschließlich SELECT: Ausgangsbestand'
    $markers = @([regex]::Matches($out,'AP09BASE_[0-9]+_[a-f0-9]{32}(?:_[0-9]+){10}_[a-f0-9]{32}_END') | ForEach-Object Value | Select-Object -Unique)
    if ($markers.Count -ne 1) { Stop-Probe 'SQL-Kontrollwert fehlt oder ist mehrdeutig.' }
    return ($markers[0] -ceq $expected)
}
function Secure-Directory([string]$Path) {
    New-Item -ItemType Directory -Path $Path | Out-Null
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($rule) }
    $own = [System.Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
    [void]$acl.AddAccessRule($own)
    Set-Acl -LiteralPath $Path -AclObject $acl
    $check = Get-Acl -LiteralPath $Path
    if (-not $check.AreAccessRulesProtected -or @($check.Access).Count -ne 1) { Stop-Probe 'Private ACL nicht eindeutig.' }
    if ($check.Access[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -ne $sid.Value) { Stop-Probe 'Private ACL stimmt nicht.' }
    # Rohdaten dürfen nur in verschlüsselter Ablage geschrieben werden.
    $method = $null
    try {
        if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
            $mount = [IO.Path]::GetPathRoot($Path).TrimEnd('\')
            $volume = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
            if ([string]$volume.ProtectionStatus -eq 'On' -and [string]$volume.VolumeStatus -eq 'FullyEncrypted') { $method = 'BITLOCKER' }
        }
    } catch { }
    if (-not $method) {
        $null = Native 'cipher.exe' @('/e',$Path) 'EFS für privaten Sicherungsordner'
        if ((Get-Item -LiteralPath $Path).Attributes -band [IO.FileAttributes]::Encrypted) { $method = 'EFS' }
    }
    if (-not $method) { Stop-Probe 'Keine nachgewiesene lokale Datenträgerverschlüsselung.' }
    return $method
}
function Protect-File([string]$Path,[string]$LogicalName,[string]$Destination) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Stop-Probe 'Sicherungsdatei fehlt.' }
    $info = Get-Item -LiteralPath $Path
    if ($info.Length -le 0 -or $info.Length -gt 134217728) { Stop-Probe 'Sicherungsdatei leer oder zu groß für DPAPI-Probe.' }
    $plain = [IO.File]::ReadAllBytes($Path)
    $decoded = $null
    try {
        $plainHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($plain)).ToLowerInvariant()
        $cipher = [System.Security.Cryptography.ProtectedData]::Protect($plain,$null,[System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $folder = Split-Path -Parent $Destination
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        if (Test-Path -LiteralPath $Destination) { Stop-Probe 'Sicherungsdatei existiert bereits.' }
        [IO.File]::WriteAllBytes($Destination,$cipher)
        $decoded = [System.Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($Destination),$null,[System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $decodedHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($decoded)).ToLowerInvariant()
        if ($decodedHash -cne $plainHash -or $decoded.Length -ne $plain.Length) { Stop-Probe 'Entschlüsselungsprüfung fehlgeschlagen.' }
        $localManifest.Add([ordered]@{name=$LogicalName;bytes=$plain.Length;sha256=$plainHash;encryptedSha256=(Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant();dpapiVerified=$true})
    }
    finally {
        if ($null -ne $plain) { [Array]::Clear($plain,0,$plain.Length) }
        if ($null -ne $decoded) { [Array]::Clear($decoded,0,$decoded.Length) }
    }
    Remove-Item -LiteralPath $Path -Force
}
function Copy-Count([string]$Path,[string]$Schema,[string]$Table) {
    $re = '^COPY\s+"?' + [regex]::Escape($Schema) + '"?\."?' + [regex]::Escape($Table) + '"?\s*\(.*\)\s+FROM stdin;\s*$'
    $reader = [IO.StreamReader]::new($Path)
    $found = $false; $closed = $false; $count = 0
    try {
        while (($line = $reader.ReadLine()) -ne $null) {
            if (-not $found) { if ($line -match $re) { $found = $true }; continue }
            if ($line -ceq '\.') { $closed = $true; break }
            $count++
        }
    } finally { $reader.Dispose() }
    if (-not $found -or -not $closed) { return -1 }
    return $count
}

try {
    if ($PSVersionTable.PSVersion.Major -lt 7 -or -not $IsWindows) { Stop-Probe 'Windows mit PowerShell 7 erforderlich.' }
    $version = Sb @('--version') 'CLI-Version'
    if ($version -notmatch '(?m)^\s*2\.121\.0\s*$') { Stop-Probe 'CLI-Version stimmt nicht.' }
    if ((Native 'git' @('-C',$repo,'rev-parse','HEAD') 'Git-HEAD').Trim() -cne $commit -or
        (Native 'git' @('-C',$repo,'branch','--show-current') 'Git-Branch').Trim() -cne 'main' -or
        -not [string]::IsNullOrWhiteSpace((Native 'git' @('-C',$repo,'status','--porcelain=v1') 'Git-Status'))) { Stop-Probe 'Git-Ausgangsstand weicht ab.' }
    $origin = (Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Remote').Trim()
    if ($origin -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Stop-Probe 'Unerwartetes Git-Repository.' }
    $remote = (Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim()
    if ($remote -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Stop-Probe 'GitHub-main weicht ab.' }
    Step 'Werkzeuge und fixierter Git-Stand' 'OK' @{cli='2.121.0';powershell=$PSVersionTable.PSVersion.ToString();gitClean=$true}
    $dockerAvailable = $false
    $dockerRunning = $false
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        $dockerAvailable = $true
        try { $null = Native 'docker' @('info','--format','{{.ServerVersion}}') 'Docker-Server'; $dockerRunning=$true } catch { }
    }
    Step 'Isolierte Replay-Werkzeuge' 'INFO' @{dockerInstalled=$dockerAvailable;dockerRunning=$dockerRunning;psqlAvailable=[bool](Get-Command psql -ErrorAction SilentlyContinue);sevenZipAvailable=[bool](Get-Command 7z -ErrorAction SilentlyContinue);rcloneAvailable=[bool](Get-Command rclone -ErrorAction SilentlyContinue)}
    $stage = Join-Path ([IO.Path]::GetTempPath()) ('KGV_AP09_BackupWork_'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    $arc = Join-Path $stage 'repo.zip'
    $null = Native 'git' @('-C',$repo,'-c','core.autocrlf=false','-c','core.eol=lf','archive','--format=zip',"--output=$arc",$commit,'supabase/config.toml','supabase/migrations') 'Isoliertes Git-Archiv'
    $work = Join-Path $stage 'work'
    Expand-Archive -LiteralPath $arc -DestinationPath $work
    Push-Location $work; $locationPushed=$true
    $null = Sb @('link','--project-ref',$prod) 'Lesender Projekt-Link'
    Assert-Target; $linked=$true
    $baselineBefore = Baseline
    if (-not $baselineBefore) { Stop-Probe 'Produktive Basis oder Benutzerrechte haben sich verändert.' }
    Step 'Direkter SQL-Ausgangsstand' 'OK' @{history=255;checkpointMatch=$true;roleFingerprintMatch=$true}
    $quiet = Sb @('db','query','--linked','--yes','--file',(Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql'),'--output-format','json') 'Lesende Bestandskontrolle'
    $before = @([regex]::Matches($quiet,'AP09QUIET_[a-f0-9]{32}_END') | ForEach-Object Value | Select-Object -Unique)
    if ($before.Count -ne 1) { Stop-Probe 'Bestandsmarker fehlt.' }
    if (-not $dockerRunning) { Stop-Probe 'Docker-Server für CLI-Sicherungsprobe nicht verfügbar.' }
    $private = Join-Path $env:LOCALAPPDATA ('KGV_AP09_CombinedProbe_'+$RunId)
    $method = Secure-Directory $private
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $raw = Join-Path $private 'raw'
    New-Item -ItemType Directory -Path $raw | Out-Null
    if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $raw).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'EFS-Vererbung fehlt.' }
    $encrypted = Join-Path $private 'encrypted'
    New-Item -ItemType Directory -Path $encrypted | Out-Null
    Step 'Geschützte lokale Ablage' 'OK' @{diskProtection=$method;privateAcl=$true;dpapiScope='CurrentUser';backupLeavesPc=$false}
    $dumpHelp = Sb @('db','dump','--help') 'Dump-Hilfe'
    foreach ($flag in @('--linked','--schema','--file','--data-only','--use-copy','--role-only')) {
        if ($dumpHelp -notmatch [regex]::Escape($flag)) { Stop-Probe 'Erforderlicher Dump-Parameter fehlt.' }
    }
    foreach ($entry in @(
        @{name='10-combined-schema.sql';args=@('--schema','public,auth,storage,supabase_migrations')},
        @{name='11-combined-data.sql';args=@('--schema','public,auth,storage,supabase_migrations','--data-only','--use-copy')}
    )) {
        Assert-Target
        $f=Join-Path $raw $entry.name
        $null=Sb (@('db','dump','--linked','--file',$f)+$entry.args) ('Lesende schemaübergreifende Sicherung '+$entry.name)
        if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'Dump nicht EFS-verschlüsselt.' }
        if ($entry.name -ceq '11-combined-data.sql') {
            foreach ($c in @(@{schema='public';table='mitglied';n=97},@{schema='public';table='zaehler';n=112},@{schema='auth';table='users';n=12},@{schema='storage';table='objects';n=32},@{schema='supabase_migrations';table='schema_migrations';n=255})) {
                if ((Copy-Count $f $c.schema $c.table) -ne $c.n) { Stop-Probe 'Schemaübergreifender Dump: Datensatzanzahl abweichend.' }
            }
        }
        Protect-File $f $entry.name (Join-Path $encrypted ($entry.name+'.dpapi'))
    }
    Step 'Schemaübergreifende Zusatzsicherung' 'OK' @{files=2;restoreTested=$false}
    $quiet = Sb @('db','query','--linked','--yes','--file',(Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql'),'--output-format','json') 'Lesende Bestandskontrolle nach Sicherung'
    $after = @([regex]::Matches($quiet,'AP09QUIET_[a-f0-9]{32}_END') | ForEach-Object Value | Select-Object -Unique)
    if ($after.Count -ne 1 -or $before[0] -cne $after[0]) { Stop-Probe 'Geschäftsbestand während der Probe verändert.' }
    Step 'Bestandsvergleich während Zusatzsicherung' 'OK' @{fingerprintsMatch=$true;writesToProduction=$false}
} catch { $failure=$true; Failed 'Abbruch der Sicherungsprobe' $_ }
finally {
    if ($linked -and $baselineBefore) {
        try {
            $same = Baseline
            if (-not $same) { $failure=$true }
            Step 'Direkter SQL-Nachkontrollwert' $(if ($same) {'OK'} else {'ABWEICHUNG'}) @{checkpointMatch=$same}
        } catch { $failure=$true; Failed 'Direkter SQL-Nachkontrollwert' $_ }
    }
    if ($locationPushed) { Pop-Location }
    if ($null -ne $raw -and (Test-Path -LiteralPath $raw -PathType Container)) {
        try { Remove-Item -LiteralPath $raw -Recurse -Force } catch { $failure=$true; Step 'Lokale Rohdatenbereinigung' 'FEHLER' @{} }
    }
    if ($null -ne $private -and (Test-Path -LiteralPath $private -PathType Container) -and $localManifest.Count -gt 0) {
        try {
            @{purpose='AP09_COMBINED_BACKUP_REHEARSAL';target=$prod;commit=$commit;runId=$RunId;files=$localManifest.ToArray()} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $private 'Sicherungsmanifest.json') -Encoding utf8
            Write-Host "Lokale verschlüsselte Probe: $private"
            Step 'Lokale verschlüsselte Dateien' 'INFO' @{count=$localManifest.Count;notInClipboard=$true;dpapiBoundToPcAndUser=$true}
        } catch { $failure=$true; Failed 'Lokales Sicherungsmanifest' $_ }
    }
    if ($null -ne $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
        try { Remove-Item -LiteralPath $stage -Recurse -Force } catch { $failure=$true; Step 'Arbeitsordnerbereinigung' 'FEHLER' @{} }
    }
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        $elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $fixed = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')
        $results = [Collections.Generic.List[object]]::new()
        $volumes = @()
        $providerAvailable = $false
        try {
            $volumes = @(Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -ErrorAction Stop)
            $providerAvailable = $true
        } catch { }
        foreach ($disk in $fixed) {
            $matches = @($volumes | Where-Object DriveLetter -EQ $disk.DeviceID)
            $protection = $null; $conversion = $null
            if ($matches.Count -eq 1) {
                try {
                    $p = Invoke-CimMethod -InputObject $matches[0] -MethodName GetProtectionStatus -ErrorAction Stop
                    $c = Invoke-CimMethod -InputObject $matches[0] -MethodName GetConversionStatus -ErrorAction Stop
                    if ($p.ReturnValue -eq 0) { $protection = [int]$p.ProtectionStatus }
                    if ($c.ReturnValue -eq 0) { $conversion = [int]$c.ConversionStatus }
                } catch { }
            }
            $results.Add(@{drive=$disk.DeviceID;protectionStatus=$protection;conversionStatus=$conversion;verifiedProtected=($null -ne $protection -and $null -ne $conversion -and $protection -eq 1 -and $conversion -eq 1)})
        }
        $pageFiles = @(Get-CimInstance Win32_PageFileUsage -ErrorAction Stop)
        $pageVolumes = @($pageFiles | ForEach-Object { [IO.Path]::GetPathRoot($_.Name).TrimEnd('\') } | Select-Object -Unique)
        $pageVerified = @($pageVolumes | Where-Object { $v=$_; @($results | Where-Object { $_.drive -ceq $v -and $_.verifiedProtected }).Count -ne 1 }).Count -eq 0
        Step 'Datenträgerschutz – lesende Diagnose' 'INFO' @{elevated=$elevated;providerAvailable=$providerAvailable;volumes=$results.ToArray();pageFileVolumes=$pageVolumes;pageFileVolumesProtected=$pageVerified;dockerDiskAndSwapExplicitlyVerified=$false;realDataRestored=$false}
    } catch { Step 'Datenträgerschutz – lesende Diagnose' 'INFO' @{providerAvailable=$false;realDataRestored=$false;dockerDiskAndSwapExplicitlyVerified=$false} }
    $report.status = if ($failure) {'PROBE_MIT_ABWEICHUNGEN'} else {'KOMBINIERTE_SICHERUNG_OK_RESTORE_OFFEN'}
    $report.finishedUtc = [DateTime]::UtcNow.ToString('o')
    $report | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
if ($failure) { exit 1 }
exit 0

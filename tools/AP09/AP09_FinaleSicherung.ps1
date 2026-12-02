[CmdletBinding()]
param([Parameter(Mandatory)][string]$ResultPath, [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}$')][string]$RunId, [ValidateSet('Schema','Frisch')][string]$Mode='Frisch')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$repo = $env:KGV_AP09_SOURCE_REPO
if ([string]::IsNullOrWhiteSpace($repo)) { $repo='C:\Programmieren\KGV\KGV.neu' }
$prod = 'itjcabiibuodkxayhvjq'
$commit = 'f2dfae0e3a2872167259f56924e55fadbb770668'
$expected = 'AP09BASE_255_1e26e9b8a81757fee907547bf7d8f94f_97_80_112_0_4_12_11_0_32_18_ad25fb3672904b38c756227817a2bca6_END'
$report = [ordered]@{
    schemaVersion = 1; purpose = 'AP09_READ_ONLY_FRESH_DATABASE_STORAGE_BACKUP'
    target = $prod; commit = $commit; productionReady = $false; writesToProduction = $false
    startedUtc = [DateTime]::UtcNow.ToString('o'); status = 'OFFEN'
    steps = [System.Collections.Generic.List[object]]::new()
    blockers = @('Keine verbindliche Produktivsicherung: Probe ohne Wartungsfenster.',
        'Wiederherstellung im isolierten Replay noch nachzuweisen.',
        'Drive-Originaldateien, Auth-Konfiguration, Edge-Rollback und individuelle Rechte noch nicht vollständig abgesichert.')
}
$failure = $false
$stage = $null
$private = $null
$raw = $null
$linked = $false
$locationPushed = $false
$baselineBefore = $false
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
    $null=Native 'git' @('-C',$repo,'merge-base','--is-ancestor',$commit,'HEAD') 'Git-Quellcommit als Vorfahr'
    $origin = (Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Remote').Trim()
    if ($origin -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Stop-Probe 'Unerwartetes Git-Repository.' }
    $remote = (Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim()
    if ($remote -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Stop-Probe 'GitHub-main weicht ab.' }
    Step 'Werkzeuge und fixierter Git-Stand' 'OK' @{cli='2.121.0';powershell=$PSVersionTable.PSVersion.ToString();fixedSourceArchive=$true}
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
    try {
        Assert-Target
        $secretHelp = Sb @('secrets','list','--help') 'Secret-Namen Hilfe'
        if ($secretHelp -notmatch '--project-ref') { Stop-Probe 'Projektbindung nicht verfügbar.' }
        $secrets = Sb @('secrets','list','--project-ref',$prod) 'Nur Secret-Namen prüfen'
        $known = @('GOOGLE_DRIVE_ROOT_FOLDER_ID','GOOGLE_DRIVE_CLIENT_ID','GOOGLE_DRIVE_CLIENT_SECRET','GOOGLE_DRIVE_REFRESH_TOKEN','KGV_DOCUMENT_ARCHIVE_PASSWORD_SHA256','SMTP_HOST','SMTP_PORT','SMTP_USER','SMTP_PASSWORD','smtpPassword','SMTP_Host','SMTP_From','SMTP_FROM','SMTP_TEST_RECIPIENT','PLAYSTORE_URL','KGV_SERVICE_ROLE_KEY','SERVICE_ROLE_KEY','SUPABASE_PUBLISHABLE_KEY','SUPABASE_SECRET_KEY')
        $found = @($known | Where-Object { $secrets -cmatch ('(?<![A-Z0-9_])'+[regex]::Escape($_)+'(?![A-Z0-9_])') })
        Step 'Secret-Namen (keine Werte)' 'INFO' @{knownNamesPresent=$found;knownNamesNotListed=@($known | Where-Object { $_ -cnotin $found });testRecipientNamePresent=('SMTP_TEST_RECIPIENT' -cin $found);legacySmtpPasswordPresent=('smtpPassword' -cin $found);smtpPasswordAliasPresent=('SMTP_PASSWORD' -cin $found);valuesVerified=$false}
        $secrets = $null
    } catch { $failure=$true; Failed 'Secret-Namen' $_ }
    if (-not $dockerRunning) { Stop-Probe 'Docker-Server für CLI-Sicherungsprobe nicht verfügbar.' }
    $private = Join-Path $env:LOCALAPPDATA ($(if ($Mode -ceq 'Schema') {'KGV_AP09_SchemaBackup_'} else {'KGV_AP09_FinalBackup_'})+$RunId)
    $method = Secure-Directory $private
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $raw = Join-Path $private 'raw'
    New-Item -ItemType Directory -Path $raw | Out-Null
    if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $raw).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'EFS-Vererbung fehlt.' }
    $encrypted = Join-Path $private 'encrypted'
    New-Item -ItemType Directory -Path $encrypted | Out-Null
    Step 'Geschützte lokale Ablage' 'OK' @{diskProtection=$method;privateAcl=$true;dpapiScope='CurrentUser';backupLeavesPc=$false}
    $checkFile=Join-Path $stage 'backup-guard-state.sql'
    $guardCheck=if($Mode -ceq 'Schema'){
        "select case when to_regnamespace('kgv_ap09_maintenance') is null then 'AP09_SCHEMA_BACKUP_OK_END' else 'AP09_SCHEMA_BACKUP_FAIL_END' end as marker;"
    }else{
        "select case when exists(select 1 from kgv_ap09_maintenance.state where singleton and project_ref='$prod' and run_id='$RunId' and expected_history=255) then 'AP09_SCHEMA_BACKUP_OK_END' else 'AP09_SCHEMA_BACKUP_FAIL_END' end as marker;"
    }
    [IO.File]::WriteAllText($checkFile,$guardCheck,[Text.UTF8Encoding]::new($false))
    $guardOut=Sb @('db','query','--linked','--yes','--file',$checkFile,'--output-format','json') 'Sicherung Wartungszustand'
    if ($guardOut -notmatch 'AP09_SCHEMA_BACKUP_OK_END') { Stop-Probe 'Schema-/Datensicherung im falschen Wartungszustand.' }
    if($Mode -ceq 'Frisch') {
        $source=Join-Path $env:LOCALAPPDATA ('KGV_AP09_SchemaBackup_'+$RunId)
        $m=Get-Content -LiteralPath (Join-Path $source 'Sicherungsmanifest.json') -Raw | ConvertFrom-Json -AsHashtable
        $required=@('01-public-schema.sql','03-auth-schema.sql','05-storage-schema.sql','07-roles.sql','08-history-schema.sql','10-combined-schema.sql')
        if($m.purpose -cne 'AP09_CLEAN_SCHEMA' -or $m.target -cne $prod -or $m.commit -cne $commit -or $m.runId -cne $RunId -or $m.files.Count -ne 6) {Stop-Probe 'Schema-Sicherung nicht dem Lauf zugeordnet.'}
        foreach($n in $required){
            $rows=@($m.files|Where-Object {$_['name'] -ceq $n});if($rows.Count -ne 1){Stop-Probe 'Schema-Datei fehlt.'};$r=$rows[0]
            $from=Join-Path $source ('encrypted/'+$n+'.dpapi');$to=Join-Path $encrypted ($n+'.dpapi')
            if((Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash.ToLowerInvariant() -cne $r.encryptedSha256){Stop-Probe 'Schema-Chiffrat abweichend.'}
            $bytes=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($from),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
            try {
                if($bytes.Length -ne [long]$r.bytes -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne $r.sha256 -or [Text.Encoding]::UTF8.GetString($bytes).Contains('kgv_ap09_maintenance')){Stop-Probe 'Sauberes Schema nicht verifiziert.'}
                [IO.File]::Copy($from,$to,$false)
                if((Get-FileHash -LiteralPath $to -Algorithm SHA256).Hash.ToLowerInvariant() -cne $r.encryptedSha256){Stop-Probe 'Schema-Kopie abweichend.'}
                $localManifest.Add($r)
            } finally {[Array]::Clear($bytes,0,$bytes.Length)}
        }
        Step 'Saubere Schema-Dateien desselben Laufs uebernommen' 'OK' @{files=6;runId=$RunId}
    }
    $dumpHelp = Sb @('db','dump','--help') 'Dump-Hilfe'
    foreach ($flag in @('--linked','--schema','--file','--data-only','--use-copy','--role-only')) {
        if ($dumpHelp -notmatch [regex]::Escape($flag)) { Stop-Probe 'Erforderlicher Dump-Parameter fehlt.' }
    }
    $dumpPlan = @(
        @{name='01-public-schema.sql';args=@('--schema','public');counts=@{}},
        @{name='02-public-data.sql';args=@('--schema','public','--data-only','--use-copy');counts=@{mitglied=97;parzelle=80;zaehler=112;app_user=11;dokument=4};schema='public'},
        @{name='03-auth-schema.sql';args=@('--schema','auth');counts=@{}},
        @{name='04-auth-data.sql';args=@('--schema','auth','--data-only','--use-copy');counts=@{users=12};schema='auth'},
        @{name='05-storage-schema.sql';args=@('--schema','storage');counts=@{}},
        @{name='06-storage-data.sql';args=@('--schema','storage','--data-only','--use-copy');counts=@{objects=32};schema='storage'},
        @{name='07-roles.sql';args=@('--role-only');counts=@{}},
        @{name='08-history-schema.sql';args=@('--schema','supabase_migrations');counts=@{}},
        @{name='09-history-data.sql';args=@('--schema','supabase_migrations','--data-only','--use-copy');counts=@{schema_migrations=255};schema='supabase_migrations'}
    )
    $dumpPlan=@($dumpPlan|Where-Object { if($Mode -ceq 'Schema'){ $_.name -match 'schema\.sql$|roles\.sql$' }else{$_.name -match 'data\.sql$'} })
    $dumpResults = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $dumpPlan) {
        try {
            Assert-Target
            $f = Join-Path $raw $entry.name
            $null = Sb (@('db','dump','--linked','--file',$f)+$entry.args) ('Lesende Sicherung '+$entry.name)
            if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'Dump nicht EFS-verschlüsselt.' }
            $counts = [ordered]@{}; $countsOk=$true
            foreach ($table in $entry.counts.Keys) {
                $n = Copy-Count $f $entry.schema $table
                $counts[$table] = @{expected=$entry.counts[$table];actual=$n}
                if ($n -ne $entry.counts[$table]) { $countsOk=$false }
            }
            if ($Mode -ceq 'Schema' -and [IO.File]::ReadAllText($f).Contains('kgv_ap09_maintenance')) { Stop-Probe 'Wartungsobjekt im Schema-Dump.' }
            Protect-File $f $entry.name (Join-Path $encrypted ($entry.name+'.dpapi'))
            $dumpResults.Add(@{name=$entry.name;encryptedVerified=$true;copyCounts=$counts;copyCountsOk=$countsOk})
            if (-not $countsOk) { $failure=$true }
            Write-Host ('DB-Sicherungsprobe: {0}/9' -f $dumpResults.Count)
        } catch { $failure=$true; Failed ('Dump '+$entry.name) $_; break }
    }
    $dumpOk =  $dumpResults.Count -eq $(if($Mode -ceq 'Schema'){5}else{4}) -and @($dumpResults | Where-Object { -not $_.copyCountsOk }).Count -eq 0
    Step 'DB-Sicherungsprobe' $(if ($dumpOk) {'OK'} else {'TEILWEISE'}) @{files=@($dumpResults.ToArray());restoreTested=$false}
    if (-not $dumpOk) { Stop-Probe 'Datenbanksicherung unvollständig.' }
    $combinedPlan=@(
        @{name='10-combined-schema.sql';args=@('--schema','public,auth,storage,supabase_migrations')},
        @{name='11-combined-data.sql';args=@('--schema','public,auth,storage,supabase_migrations','--data-only','--use-copy')}
    )
    foreach($entry in @($combinedPlan|Where-Object { if($Mode -ceq 'Schema'){ $_.name -ceq '10-combined-schema.sql' }else{$_.name -ceq '11-combined-data.sql'} })) {
        Assert-Target
        $f=Join-Path $raw $entry.name
        $null=Sb (@('db','dump','--linked','--file',$f)+$entry.args) ('Lesende schemaübergreifende Sicherung '+$entry.name)
        if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'Dump nicht EFS-verschlüsselt.' }
        if ($entry.name -ceq '11-combined-data.sql') {
            foreach ($c in @(@{schema='public';table='mitglied';n=97},@{schema='public';table='zaehler';n=112},@{schema='auth';table='users';n=12},@{schema='storage';table='objects';n=32},@{schema='supabase_migrations';table='schema_migrations';n=255})) {
                if ((Copy-Count $f $c.schema $c.table) -ne $c.n) { Stop-Probe 'Schemaübergreifender Dump: Datensatzanzahl abweichend.' }
            }
        }
        if ($Mode -ceq 'Schema' -and [IO.File]::ReadAllText($f).Contains('kgv_ap09_maintenance')) { Stop-Probe 'Wartungsobjekt im kombinierten Schema-Dump.' }
        Protect-File $f $entry.name (Join-Path $encrypted ($entry.name+'.dpapi'))
    }
    Step 'Schemaübergreifende Zusatzsicherung' 'OK' @{files=1;restoreTested=$false}
    if($Mode -ceq 'Schema'){
        if($localManifest.Count -ne 6){Stop-Probe 'Sauberes Schema unvollstaendig.'}
    }else{
    $storageResults = [System.Collections.Generic.List[object]]::new()
    try {
        $storage = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_Storage.tsv') -Delimiter "`t")
        if ($storage.Count -ne 32 -or @($storage | Select-Object -ExpandProperty path -Unique).Count -ne 32) { Stop-Probe 'Storage-Manifest nicht eindeutig.' }
        # Storage-GET via HTTPS: kein Windows-Pfadparser, keine Mutation.
        Assert-Target
        $keyHelp = Sb @('projects','api-keys','--help') 'API-Schlüssel-Hilfe'
        if ($keyHelp -notmatch '--project-ref' -or $keyHelp -notmatch '--output') { Stop-Probe 'Projektgebundene JSON-Schlüsselabfrage nicht verfügbar.' }
        $keyText = Sb @('projects','api-keys','--project-ref',$prod,'--output','json') 'API-Schlüssel ausschließlich im Prozessspeicher'
        $keyText = [regex]::Replace($keyText,'\x1b\[[0-?]*[ -/]*[@-~]','')
        $jsonMatch = [regex]::Match($keyText,'(?ms)^ *\[(?:\s*\{.*?\})?\s*\] *(?=\r?$)')
        if (-not $jsonMatch.Success) { Stop-Probe 'API-Schlüssel-JSON nicht eindeutig.' }
        $keys = @($jsonMatch.Value | ConvertFrom-Json -AsHashtable)
        $jsonMatch=$null
        $keyText=$null
        $legacy = @($keys | Where-Object { $_['name'] -ceq 'service_role' -and $_['api_key'] -is [string] -and $_['api_key'] -match '^eyJ[^.]+\.eyJ[^.]+\.[A-Za-z0-9_-]+$' })
        if ($legacy.Count -ne 1) { Stop-Probe 'Kein eindeutiger vorhandener Service-Role-Schlüssel für die Sicherung.' }
        $key = [string]$legacy[0]['api_key']
        # JWT-Payload lediglich als zusätzliche Zielprüfung; Server prüft Signatur.
        $payload = $key.Split('.')[1].Replace('-','+').Replace('_','/')
        $payload = $payload.PadRight($payload.Length+((4-$payload.Length%4)%4),'=')
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json -AsHashtable
        if ($claims['ref'] -cne $prod -or $claims['role'] -cne 'service_role') { Stop-Probe 'Schlüsselziel oder Rolle unzulässig.' }
        $keys=$null; $legacy=$null; $claims=$null; $payload=$null
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $false
        $http = [System.Net.Http.HttpClient]::new($handler)
        $http.Timeout = [TimeSpan]::FromSeconds(90)
        $http.DefaultRequestHeaders.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$key)
        $http.DefaultRequestHeaders.Add('apikey',$key)
        $key=$null
        Step 'Storage-Lesekanal' 'OK' @{method='HTTPS GET';targetBound=$true;redirectsAllowed=$false;keysLogged=$false}
        foreach ($asset in $storage) {
            if ($asset.path -cnotmatch '^templates/[a-z0-9-]+/v[0-9]+/(template\.pdf|field-spec\.json)$' -or $asset.sha256 -cnotmatch '^[a-f0-9]{64}$') { Stop-Probe 'Storage-Manifest ungültig.' }
            Assert-Target
            $f = Join-Path $raw ([string]$asset.path)
            New-Item -ItemType Directory -Path (Split-Path -Parent $f) -Force | Out-Null
            $script:diag = [ordered]@{operation='Storage-GET '+$asset.path}
            $uri = 'https://'+$prod+'.supabase.co/storage/v1/object/authenticated/pdf-templates/'+$asset.path
            $response = $http.GetAsync($uri,[System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            try {
                $script:diag['httpStatus']=[int]$response.StatusCode
                if ([int]$response.StatusCode -ne 200) { Stop-Probe 'Storage-GET fehlgeschlagen.' }
                $media = $response.Content.Headers.ContentType
                if ($null -eq $media -or $media.MediaType -cne $(if ($asset.path.EndsWith('.pdf')) {'application/pdf'} else {'application/json'})) { Stop-Probe 'Storage-MIME-Typ weicht ab.' }
                $stream = $response.Content.ReadAsStream()
                $file = [IO.File]::Open($f,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
                try {
                    $buffer = [byte[]]::new(65536); $total=0L
                    while (($read = $stream.Read($buffer,0,$buffer.Length)) -gt 0) {
                        $total += $read
                        if ($total -gt [long]$asset.bytes) { Stop-Probe 'Storage-Datei größer als Sollwert.' }
                        $file.Write($buffer,0,$read)
                    }
                } finally { $file.Dispose(); $stream.Dispose() }
            } finally { $response.Dispose() }
            $info = Get-Item -LiteralPath $f
            if ($method -eq 'EFS' -and -not ($info.Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'Storage-Datei nicht EFS-verschlüsselt.' }
            $hash = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
            $actualLength = $info.Length
            $match = $actualLength -eq [long]$asset.bytes -and $hash -ceq $asset.sha256
            Protect-File $f ('pdf-templates/'+$asset.path) (Join-Path $encrypted ('pdf-templates/'+$asset.path+'.dpapi'))
            $storageResults.Add(@{path=$asset.path;lengthOk=$actualLength -eq [long]$asset.bytes;hashOk=$hash -ceq $asset.sha256;encryptedVerified=$true})
            if (-not $match) { $failure=$true }
            Write-Host ('Storage-Sicherungsprobe: {0}/32' -f $storageResults.Count)
        }
    } catch { $failure=$true; Failed 'Storage-Download' $_ } finally { if ($null -ne $http) { $http.Dispose() }; $key=$null; $keys=$null; $keyText=$null }
    $storageOk = $storageResults.Count -eq 32 -and @($storageResults | Where-Object { -not $_.lengthOk -or -not $_.hashOk }).Count -eq 0
    Step 'Storage-Sicherungsprobe' $(if ($storageOk) {'OK'} else {'TEILWEISE'}) @{objects=@($storageResults.ToArray());restoreTested=$false}
    if(-not $storageOk -or $localManifest.Count -ne 43){Stop-Probe 'DB-/Storage-Sicherung unvollstaendig.'}
    }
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
            @{purpose=$(if($Mode -ceq 'Schema'){'AP09_CLEAN_SCHEMA'}else{'AP09_FRESH_DB_STORAGE'});target=$prod;commit=$commit;runId=$RunId;files=$localManifest.ToArray()} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $private 'Sicherungsmanifest.json') -Encoding utf8
            Write-Host "Lokale verschlüsselte Probe: $private"
            Step 'Lokale verschlüsselte Dateien' 'INFO' @{count=$localManifest.Count;notInClipboard=$true;dpapiBoundToPcAndUser=$true}
        } catch { $failure=$true; Failed 'Lokales Sicherungsmanifest' $_ }
    }
    if ($null -ne $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
        try { Remove-Item -LiteralPath $stage -Recurse -Force } catch { $failure=$true; Step 'Arbeitsordnerbereinigung' 'FEHLER' @{} }
    }
    $report.status = if ($failure) {'PROBE_MIT_ABWEICHUNGEN'} elseif($Mode -ceq 'Schema'){'SAUBERES_SCHEMA_GESICHERT'} else {'FRISCHE_DB_STORAGE_SICHERUNG_OK'}
    $report.finishedUtc = [DateTime]::UtcNow.ToString('o')
    $report | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
if ($failure) { exit 1 }
exit 0

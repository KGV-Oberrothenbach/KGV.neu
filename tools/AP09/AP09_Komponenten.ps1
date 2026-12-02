[CmdletBinding()]
param([Parameter(Mandatory)][string]$ResultPath, [ValidateSet('Ergaenzung','Frisch')][string]$Mode='Ergaenzung', [ValidatePattern('^[a-f0-9]{32}$')][string]$RunId=([guid]::NewGuid().ToString('N')), [switch]$RequestMissing)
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
    schemaVersion = 1; purpose = 'AP09_READ_ONLY_FINAL_COMPONENT_BACKUP'
    target = $prod; commit = $commit; productionReady = $false; writesToProduction = $false
    startedUtc = [DateTime]::UtcNow.ToString('o'); status = 'OFFEN'
    steps = [System.Collections.Generic.List[object]]::new()
    blockers = @('Keine verbindliche Produktivsicherung: Probe ohne Wartungsfenster.',
        'Echter Restore unter nachgewiesenem Datentraegerschutz noch offen.',
        'Endgueltiger Migrationsrunner und Ausfuehrungsfreigabe offen.')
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
function Query-ReadOnly([string]$File,[string]$Operation) {
    Assert-Target
    $help = Sb @('db','query','--help') 'SQL-Hilfe'
    foreach ($flag in @('--linked','--file','--yes','--output-format')) {
        if ($help -notmatch [regex]::Escape($flag)) { Stop-Probe 'Eindeutiger JSON-SQL-Lesekanal fehlt.' }
    }
    Sb @('db','query','--linked','--yes','--file',$File,'--output-format','json') $Operation
}
function Blob-Hash([byte[]]$Bytes) {
    $prefix = [Text.Encoding]::ASCII.GetBytes(('blob '+$Bytes.Length+[char]0))
    $sha = [System.Security.Cryptography.IncrementalHash]::CreateHash([System.Security.Cryptography.HashAlgorithmName]::SHA1)
    try { $sha.AppendData($prefix); $sha.AppendData($Bytes); return [Convert]::ToHexString($sha.GetHashAndReset()).ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function New-Http {
    $h = [Net.Http.HttpClientHandler]::new(); $h.AllowAutoRedirect=$false
    $c = [Net.Http.HttpClient]::new($h); $c.Timeout=[TimeSpan]::FromSeconds(90)
    return $c
}
function Get-Json([Net.Http.HttpClient]$Client,[string]$Uri,[string]$Operation) {
    $script:diag=[ordered]@{operation=$Operation}
    $r=$Client.GetAsync($Uri).GetAwaiter().GetResult()
    try {
        $script:diag['httpStatus']=[int]$r.StatusCode
        if ([int]$r.StatusCode -ne 200) { Stop-Probe 'Lesender HTTPS-Aufruf fehlgeschlagen.' }
        return ($r.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json -AsHashtable)
    } finally { $r.Dispose() }
}
function Save-ProtectedJson([object]$Value,[string]$Name) {
    if ($Name -cnotmatch '^[A-Za-z0-9_.-]+$') { Stop-Probe 'Lokaler Dateiname ungültig.' }
    $f=Join-Path $raw $Name
    $Value | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $f -Encoding utf8
    if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'EFS-Dateischutz fehlt.' }
    Protect-File $f $Name (Join-Path $encrypted ($Name+'.dpapi'))
}
function Read-LocalToken([string]$Prompt) {
    if (-not $RequestMissing) { return $null }
    $secure = Read-Host $Prompt -AsSecureString
    try {
        if ($secure.Length -eq 0) { return $null }
        return [System.Net.NetworkCredential]::new('', $secure).Password.Trim()
    } finally { $secure.Dispose() }
}
function Verify-SavedEdge {
    $expectedRows=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeRollback.tsv') -Delimiter "`t")
    if ($expectedRows.Count -ne 26) { Stop-Probe 'Edge-Manifest unvollständig.' }
    foreach ($candidate in @(Get-ChildItem -LiteralPath $env:LOCALAPPDATA -Directory -Filter 'KGV_AP09_Components_*' | Sort-Object LastWriteTime -Descending)) {
        if ($candidate.FullName -ceq $private -or ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        try {
            $mf=Join-Path $candidate.FullName 'Sicherungsmanifest.json'
            if (-not (Test-Path -LiteralPath $mf -PathType Leaf)) { continue }
            $saved=Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json -AsHashtable
            if ($saved['target'] -cne $prod -or $saved['commit'] -cne $commit -or -not $saved['edgeComplete']) { continue }
            $n=0
            foreach ($row in $expectedRows) {
                $logical='edge/'+$row.slug+'/'+$row.file
                $f=Join-Path $candidate.FullName ('encrypted/'+$logical+'.dpapi')
                $m=@($saved['files'] | Where-Object {$_['name'] -ceq $logical})
                if ($m.Count -ne 1 -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $m[0]['encryptedSha256']) { throw 'Edge-Chiffrat abweichend.' }
                $b=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($f),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
                try {
                    if ((Blob-Hash $b) -cne $row.gitBlobRaw -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant() -cne $m[0]['sha256']) { throw 'Edge-Originalhash abweichend.' }
                    $n++
                } finally { [Array]::Clear($b,0,$b.Length) }
            }
            $conf=@($saved['files'] | Where-Object {$_['name'] -ceq 'EdgeRollbackKonfiguration.json'})
            if ($conf.Count -ne 1) { throw 'Edge-Rollback-Konfiguration fehlt.' }
            $f=Join-Path $candidate.FullName 'encrypted/EdgeRollbackKonfiguration.json.dpapi'
            if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $conf[0]['encryptedSha256']) { throw 'Edge-Konfiguration abweichend.' }
            $b=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($f),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
            try {
                if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant() -cne $conf[0]['sha256']) { throw 'Edge-Konfiguration abweichend.' }
                $meta=@([Text.Encoding]::UTF8.GetString($b) | ConvertFrom-Json -AsHashtable)
                if ($meta.Count -ne 13) { throw 'Edge-Konfigurationsinventar unvollständig.' }
            } finally { [Array]::Clear($b,0,$b.Length) }
            if ($n -eq 26) { return $true }
        } catch { continue }
    }
    return $false
}
function Verify-SavedPlatformConfig {
    $required=@('AuthKonfiguration.json','DataAPIKonfiguration.json','StorageKonfiguration.json')
    foreach ($candidate in @(Get-ChildItem -LiteralPath $env:LOCALAPPDATA -Directory -Filter 'KGV_AP09_Components_*' | Sort-Object LastWriteTime -Descending)) {
        if ($candidate.FullName -ceq $private -or ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        try {
            $saved=Get-Content -LiteralPath (Join-Path $candidate.FullName 'Sicherungsmanifest.json') -Raw | ConvertFrom-Json -AsHashtable
            if ($saved['target'] -cne $prod -or $saved['commit'] -cne $commit -or $saved['authConfigRead'] -ne $true) { continue }
            $hook=$null; $uri=$null
            foreach ($name in $required) {
                $row=@($saved['files'] | Where-Object {$_['name'] -ceq $name})
                $f=Join-Path $candidate.FullName ('encrypted/'+$name+'.dpapi')
                if ($row.Count -ne 1 -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row[0]['encryptedSha256']) { throw 'Konfigurations-Chiffrat abweichend.' }
                $bytes=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($f),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
                try {
                    if ($bytes.Length -ne [long]$row[0]['bytes'] -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne $row[0]['sha256']) { throw 'Konfigurations-Hash abweichend.' }
                    $cfg=[Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable
                    if ($cfg.Count -eq 0) { throw 'Konfiguration leer.' }
                    if ($name -ceq 'AuthKonfiguration.json') { $hook=$cfg['hook_custom_access_token_enabled']; $uri=(-not [string]::IsNullOrWhiteSpace([string]$cfg['hook_custom_access_token_uri'])) }
                    $cfg=$null
                } finally { [Array]::Clear($bytes,0,$bytes.Length) }
            }
            return @{configurationEncrypted=$true;reusedVerified=$true;files=3;accessTokenHookEnabled=$hook;hookUriPresent=$uri;secretValuesNotReported=$true;secretRestorationNotProven=$true}
        } catch { continue }
    }
    return $null
}
$edgeOk=$false; $driveOk=$false; $authOk=$false; $driveToken=$null; $managementToken=$null; $phase='Initialisierung'; $backupRootReady=$false
try {
    if (-not $IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { Stop-Probe 'Windows PowerShell 7 erforderlich.' }
    $version=Sb @('--version') 'CLI-Version'
    if ($version -notmatch '(?m)^\s*2\.121\.0\s*$') { Stop-Probe 'CLI-Version weicht ab.' }
    $null=Native 'git' @('-C',$repo,'merge-base','--is-ancestor',$commit,'HEAD') 'Git-Quellcommit als Vorfahr'
    $origin=(Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Origin').Trim()
    if ($origin -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Stop-Probe 'Falsches Git-Repository.' }
    if ((Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim() -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Stop-Probe 'GitHub-main weicht ab.' }
    Step 'Fixierter Git-Stand und CLI' 'OK' @{cli='2.121.0';fixedSourceArchive=$true;commit=$commit}
    $private=Join-Path $env:LOCALAPPDATA ($(if ($Mode -ceq 'Frisch') {'KGV_AP09_FinalComponents_'} else {'KGV_AP09_Components_'})+$RunId)
    $method=Secure-Directory $private
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $raw=Join-Path $private 'raw'; $encrypted=Join-Path $private 'encrypted'
    New-Item -ItemType Directory -Path $raw,$encrypted | Out-Null
    if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $raw).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'EFS-Vererbung fehlt.' }
    $backupRootReady=$true
    Step 'Geschützte lokale Ablage' 'OK' @{diskProtection=$method;privateAcl=$true;dpapiScope='CurrentUser';backupLeavesPc=$false}
    $arc=Join-Path $raw 'repo.zip'; $work=Join-Path $raw 'work'
    $null=Native 'git' @('-C',$repo,'-c','core.autocrlf=false','-c','core.eol=lf','archive','--format=zip',"--output=$arc",$commit,'supabase/config.toml','supabase/migrations') 'Isoliertes Git-Archiv'
    Expand-Archive -LiteralPath $arc -DestinationPath $work
    Push-Location $work; $locationPushed=$true
    $null=Sb @('link','--project-ref',$prod) 'Lesender Projekt-Link'; Assert-Target; $linked=$true
    $baselineBefore=Baseline
    if (-not $baselineBefore) { Stop-Probe 'Produktiver Ausgangsstand hat sich geändert.' }
    Step 'Produktiver Ausgangsstand' 'OK' @{history=255;checkpointMatch=$true}
    # In der Ergänzung nur bereits gesicherte Edge-Dateien erneut verifizieren.
    $phase='Edge-Rollback-Sicherung'
    if ($Mode -ceq 'Ergaenzung') {
        $edgeOk=Verify-SavedEdge
        Step $phase $(if ($edgeOk) {'OK'} else {'BLOCKIERT'}) @{functions=$(if ($edgeOk) {13} else {0});files=$(if ($edgeOk) {26} else {0});reusedVerified=$edgeOk;runtimeRollbackTested=$false}
    } else {
    try {
        $rows=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeRollback.tsv') -Delimiter "`t")
        $groups=@($rows | Group-Object slug)
        if ($groups.Count -ne 13 -or $rows.Count -ne 26) { Stop-Probe 'Edge-Manifest ist unvollständig.' }
        $fallbackZip=Join-Path $raw 'git-edge-config.zip'; $fallback=Join-Path $raw 'git-edge-config'
        $fallbackPaths=@($rows | Where-Object file -CEQ 'deno.json' | ForEach-Object {'supabase/functions/'+$_.slug+'/'+$_.file})
        $null=Native 'git' (@('-C',$repo,'-c','core.autocrlf=false','-c','core.eol=lf','archive','--format=zip',"--output=$fallbackZip",$commit)+$fallbackPaths) 'Versionsgebundene Importkonfiguration'
        Expand-Archive -LiteralPath $fallbackZip -DestinationPath $fallback
        $help=Sb @('functions','download','--help') 'Edge-Download-Hilfe'
        if ($help -notmatch '--project-ref') { Stop-Probe 'Projektbindung beim Edge-Download fehlt.' }
        $metadataVerified=$false
        try {
            $listHelp=Sb @('functions','list','--help') 'Edge-Inventar-Hilfe'
            if ($listHelp -match '--project-ref' -and $listHelp -match '--output') {
                $listing=Sb @('functions','list','--project-ref',$prod,'--output','json') 'Edge-Inventar'
                $listing=[regex]::Replace($listing,'\x1b\[[0-?]*[ -/]*[@-~]','')
                $lm=[regex]::Match($listing,'(?ms)^ *\[.*?\] *(?=\r?$)')
                if ($lm.Success) {
                    $live=@($lm.Value | ConvertFrom-Json -AsHashtable)
                    $metadataVerified=$live.Count -eq 13
                    foreach ($g in $groups) {
                        $row=@($live | Where-Object {$_['slug'] -ceq $g.Name})
                        if ($row.Count -ne 1 -or [int]$row[0]['version'] -ne [int]$g.Group[0].version) { $metadataVerified=$false; break }
                        if ($row[0].Contains('verify_jwt') -and [bool]$row[0]['verify_jwt'] -ne ($g.Group[0].verifyJwt -ceq 'true')) { $metadataVerified=$false; break }
                    }
                }
            }
        } catch { $metadataVerified=$false }
        $verifiedFunctions=0; $verifiedFiles=0; $exactFiles=0; $reconstructed=0
        $edgeResults=[System.Collections.Generic.List[object]]::new()
        foreach ($g in $groups) {
            $slug=[string]$g.Name
            if ($slug -cnotmatch '^[a-z0-9-]+$') { Stop-Probe 'Edge-Name ungültig.' }
            Assert-Target
            $arg=@('functions','download',$slug,'--project-ref',$prod)
            if ($help -match '--use-api') { $arg+=@('--use-api') }
            $null=Sb $arg ('Edge-Download '+$slug)
            $folder=Join-Path $work ('supabase/functions/'+$slug)
            if (-not (Test-Path -LiteralPath $folder -PathType Container)) { Stop-Probe 'Edge-Quellordner fehlt.' }
            foreach ($r in $g.Group) {
                if ($r.file -cnotmatch '^[A-Za-z0-9_.-]+$' -or $r.gitBlobRaw -cnotmatch '^[a-f0-9]{40}$' -or $r.gitBlobLf -cnotmatch '^[a-f0-9]{40}$') { Stop-Probe 'Edge-Dateimanifest ungültig.' }
                $f=Join-Path $folder $r.file
                if (-not (Test-Path -LiteralPath $f -PathType Leaf) -and $r.file -ceq 'deno.json') {
                    $source=Join-Path $fallback ('supabase/functions/'+$slug+'/'+$r.file)
                    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { Stop-Probe 'Importkonfiguration fehlt.' }
                    Copy-Item -LiteralPath $source -Destination $f
                }
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Stop-Probe 'Erwartete Edge-Quelldatei fehlt.' }
                if ($method -eq 'EFS' -and -not ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::Encrypted)) { Stop-Probe 'Edge-Datei nicht EFS-geschützt.' }
                $b=[IO.File]::ReadAllBytes($f)
                if ((Blob-Hash $b) -ceq $r.gitBlobRaw) { $exactFiles++ }
                else {
                    $utf=[Text.UTF8Encoding]::new($false,$true); $lf=$utf.GetString($b).Replace("`r`n","`n")
                    if ((Blob-Hash ($utf.GetBytes($lf))) -cne $r.gitBlobLf) { Stop-Probe 'Edge-Quelltextabweichung.' }
                    $wanted=$utf.GetBytes($lf)
                    if ((Blob-Hash $wanted) -cne $r.gitBlobRaw) { $wanted=$utf.GetBytes($lf.Replace("`n","`r`n")) }
                    if ((Blob-Hash $wanted) -cne $r.gitBlobRaw) { Stop-Probe 'Originalbytes der Edge-Datei nicht rekonstruierbar.' }
                    [IO.File]::WriteAllBytes($f,$wanted); $reconstructed++
                }
                if ((Blob-Hash ([IO.File]::ReadAllBytes($f))) -cne $r.gitBlobRaw) { Stop-Probe 'Edge-Originalhash stimmt nicht.' }
                Protect-File $f ('edge/'+$slug+'/'+$r.file) (Join-Path $encrypted ('edge/'+$slug+'/'+$r.file+'.dpapi'))
                $verifiedFiles++
            }
            $verifiedFunctions++; $edgeResults.Add(@{slug=$slug;version=[int]$g.Group[0].version;files=$g.Count;verifyJwt=($g.Group[0].verifyJwt -ceq 'true');importMap=($g.Group[0].importMap -ceq 'true');entrypoint='index.ts';originalHashesVerified=$true})
            Write-Host ('Edge-Sicherung: {0}/13' -f $verifiedFunctions)
        }
        $edgeOk=$verifiedFunctions -eq 13 -and $verifiedFiles -eq 26 -and $metadataVerified
        Save-ProtectedJson @($edgeResults.ToArray()) 'EdgeRollbackKonfiguration.json'
        Step $phase $(if ($edgeOk) {'OK'} else {'TEILWEISE'}) @{functions=$verifiedFunctions;files=$verifiedFiles;exactBytes=$exactFiles;reconstructedBytes=$reconstructed;versionInventoryVerified=$metadataVerified;runtimeRollbackTested=$false}
    } catch { $failure=$true; Failed $phase $_ }
    }
    $phase='Vollständiges Drive-Referenzinventar'
    try {
        $out=Query-ReadOnly (Join-Path $PSScriptRoot 'AP09_DriveReferenzen.sql') 'Ausschließlich SELECT: Drive-Referenzen'
        $markers=@([regex]::Matches($out,'AP09DRV_([A-Za-z0-9+/=]+)_END') | ForEach-Object {$_.Groups[1].Value})
        $refs=@($markers | ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_)) | ConvertFrom-Json -AsHashtable })
        $out=$null; $markers=$null
        if ($refs.Count -ne 225 -or @($refs | ForEach-Object {$_['ref']} | Select-Object -Unique).Count -ne 225 -or
            @($refs | Where-Object {$_['source'] -ceq 'dokument.drive_file_id'}).Count -ne 4 -or
            @($refs | Where-Object {$_['source'] -ceq 'zaehler_ablesung.foto_drive_file_id'}).Count -ne 221) { Stop-Probe 'Drive-Inventar weicht vom bestätigten Bestand ab.' }
        if (@($refs | Where-Object {$_['ref'] -cnotmatch '^[A-Za-z0-9_-]{10,200}$'}).Count -ne 0) { Stop-Probe 'Drive-Datei-ID hat unerwartetes Format.' }
        Save-ProtectedJson $refs 'DriveReferenzen.json'
        Step $phase 'OK' @{references=225;documents=4;meterPhotos=221;privateIdsNotReported=$true}
        $phase='Drive-Originaldateien – manuelle Sicherung'
        if ($Mode -ceq 'Frisch') {
            # Die Bestätigung ist eine Bediener-Erklärung, kein automatischer Dateinachweis.
            # Verify readable bytes of the actual local backup and bind the digest to this run.
            # File names/IDs are not correlated automatically; the operator confirms this separately.
            $driveFolder=(Read-Host 'Aktuellen Ordner mit der manuellen Drive-Sicherung angeben').Trim().Trim('"')
            if (-not (Test-Path -LiteralPath $driveFolder -PathType Container)) { Stop-Probe 'Drive-Sicherungsordner fehlt.' }
            $driveFolder=[IO.Path]::GetFullPath($driveFolder)
            $entries=@(Get-ChildItem -LiteralPath $driveFolder -File -Recurse -Force | Sort-Object FullName)
            if ($entries.Count -lt 225) { Stop-Probe 'Drive-Sicherungsdateien unvollstaendig.' }
            $inventory=@(foreach($entry in $entries) {
                $before=$entry.Length
                $digest=(Get-FileHash -LiteralPath $entry.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                if ((Get-Item -LiteralPath $entry.FullName).Length -ne $before) { Stop-Probe 'Drive-Datei waehrend Pruefung veraendert.' }
                @{path=[IO.Path]::GetRelativePath($driveFolder,$entry.FullName);bytes=$before;sha256=$digest}
            })
            $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $inventory -Depth 5 -Compress)))).ToLowerInvariant()
            $answer=Read-Host 'Alle 225 referenzierten Originale enthalten und getrennte, geschuetzte Drive-Kopie vorhanden? Exakt: DRIVE 225 GESICHERT'
            if ($answer -cne 'DRIVE 225 GESICHERT') { Stop-Probe 'Manuelle Drive-Sicherung nicht bestätigt.' }
            Save-ProtectedJson @{mode='manual';operatorConfirmed=$true;required=225;automaticReferenceMapping=$false;backupBytesRead=$true;backupFileCount=$inventory.Count;backupInventorySha256=$hash;inventory=$inventory;confirmedUtc=[DateTime]::UtcNow.ToString('o');runId=$RunId} 'DriveManuell.json'
            $driveOk=$true
            Step $phase 'MANUELL_BESTAETIGT' @{operatorConfirmed=$true;required=225;backupFileCount=$inventory.Count;backupInventorySha256=$hash;automaticReferenceMapping=$false}
        } else {
            Step $phase 'MANUELL_OFFEN' @{operatorConfirmed=$false;required=225;automaticByteVerification=$false;downloaded=0;googleTokenRequired=$false}
        }
    } catch { $failure=$true; Failed $phase $_ }
    $phase='Auth-Dashboard-Konfiguration'
    try {
        if ($Mode -ceq 'Ergaenzung') {
            $savedCfg=Verify-SavedPlatformConfig
            if ($null -eq $savedCfg) { Step $phase 'BLOCKIERT' @{reason='Bisherige Konfigurationssicherung lokal nicht verifizierbar.'} }
            else { $authOk=$true; Step $phase 'OK' $savedCfg }
        } else {
        # Nur bei frischer Sicherung: vorhandenen Management-Zugang wiederverwenden.
        $managementToken=[Environment]::GetEnvironmentVariable('SUPABASE_ACCESS_TOKEN','Process')
        if (-not $managementToken) {
            $tf=Join-Path $env:USERPROFILE '.supabase/access-token'
            if (Test-Path -LiteralPath $tf -PathType Leaf) { $managementToken=(Get-Content -LiteralPath $tf -Raw).Trim() }
        }
        if ([string]::IsNullOrWhiteSpace($managementToken)) {
            $tf=Join-Path $env:LOCALAPPDATA 'KGV/TestSecrets/supabase-management.secret'
            if (Test-Path -LiteralPath $tf -PathType Leaf) {
                $sec=(Get-Content -LiteralPath $tf -Raw).Trim() | ConvertTo-SecureString
                try { $managementToken=[Net.NetworkCredential]::new('', $sec).Password } finally { $sec.Dispose() }
            }
        }
        if ([string]::IsNullOrWhiteSpace($managementToken)) { Step $phase 'BLOCKIERT' @{reason='CLI-Anmeldung vorhanden, aber kein lokal verfügbarer Management-API-Token.';secretsNotExported=$true} }
        elseif ($managementToken -cnotmatch '^[A-Za-z0-9_.-]{20,512}$') { Step $phase 'BLOCKIERT' @{reason='Management-Tokenformat nicht eindeutig.';secretsNotExported=$true} }
        else {
            $api=New-Http; $api.DefaultRequestHeaders.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$managementToken); $managementToken=$null
            try {
                $cfg=Get-Json $api ('https://api.supabase.com/v1/projects/'+$prod+'/config/auth') 'Lesende Auth-Konfiguration'
                if ($cfg.Count -eq 0) { Stop-Probe 'Auth-Konfiguration leer.' }
                Save-ProtectedJson $cfg 'AuthKonfiguration.json'
                # GET only. Preserve production config; never copy Demo secrets.
                foreach ($entry in @(@{uri='postgrest';name='DataAPIKonfiguration.json'},@{uri='config/storage';name='StorageKonfiguration.json'})) {
                    $other=Get-Json $api ('https://api.supabase.com/v1/projects/'+$prod+'/'+$entry.uri) 'Lesende Plattform-Konfiguration'
                    if ($other.Count -eq 0) { Stop-Probe 'Plattform-Konfiguration leer.' }
                    Save-ProtectedJson $other $entry.name
                    $other=$null
                }
                $enabled=$cfg['hook_custom_access_token_enabled']; $hookUri=$cfg['hook_custom_access_token_uri']
                $authOk=$true
                Step $phase 'OK' @{configurationEncrypted=$true;accessTokenHookEnabled=$enabled;hookUriPresent=(-not [string]::IsNullOrWhiteSpace([string]$hookUri));secretValuesNotReported=$true;secretRestorationNotProven=$true}
                $cfg=$null
            } finally { $api.Dispose() }
        }
        }
    } catch { $failure=$true; Failed $phase $_ } finally { $managementToken=$null }
    $phase='Tatsächliche Web-Versionen'
    $web=New-Http
    try {
        foreach ($hostName in @('test-app.a-b-i.net','app.a-b-i.net')) {
            try {
                $v=Get-Json $web ('https://'+$hostName+'/release-info.json') ('Web-Version '+$hostName)
                $display=[string]$v['displayVersion']
                if ($display -cnotmatch '^(?:Version )?\d+(?:\.\d+){2,3}(?:[-+][A-Za-z0-9. -]{1,30})?$') { Stop-Probe 'Web-Versionsformat unerwartet.' }
                $expectedVersion=if ($hostName -ceq 'app.a-b-i.net') {'0.8.2'} else {'0.8.2.20'}
                $versionOk=($display -ceq $expectedVersion -or $display -ceq ('Version '+$expectedVersion))
                if (-not $versionOk) {$failure=$true}
                Step $phase $(if ($versionOk) {'OK'} else {'ABWEICHUNG'}) @{host=$hostName;displayVersion=$display;expected=$expectedVersion;releaseCommitVerified=$false}
            } catch { $failure=$true; Failed $phase $_ }
        }
    } finally { $web.Dispose() }
    # Keine echten Personendaten in Docker laden. Erst Datenträger und Swap absichern.
    $phase='Wiederherstellungsumgebung – Datenträgerschutz'
    $fixed=@(); $protectedCount=0; $verified=$false
    try {
        $fixed=@(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop)
        if ($fixed.Count -gt 0 -and (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
            foreach ($disk in $fixed) {
                $vol=Get-BitLockerVolume -MountPoint $disk.DeviceID -ErrorAction Stop
                if ([string]$vol.ProtectionStatus -eq 'On' -and [string]$vol.VolumeStatus -eq 'FullyEncrypted') { $protectedCount++ }
            }
            $verified=$protectedCount -eq $fixed.Count
        }
    } catch { $verified=$false }
    Step $phase 'INFO' @{fixedVolumes=$fixed.Count;bitlockerProtected=$protectedCount;allFixedVolumesProtected=$verified;dockerDiskAndSwapExplicitlyVerified=$false;realDataRestored=$false}
} catch { $failure=$true; Failed $phase $_ }
finally {
    if ($linked -and $baselineBefore) {
        try { $same=Baseline; if (-not $same) {$failure=$true}; Step 'Produktiver Nachkontrollwert' $(if ($same) {'OK'} else {'ABWEICHUNG'}) @{checkpointMatch=$same} }
        catch { $failure=$true; Failed 'Produktiver Nachkontrollwert' $_ }
    }
    if ($locationPushed) { Pop-Location }
    if ($backupRootReady) {
        try {
            if ($localManifest.Count -gt 0) {
                @{purpose=$(if ($Mode -ceq 'Frisch') {'AP09_FRESH_COMPONENTS'} else {'AP09_COMPONENT_SUPPLEMENT'});target=$prod;commit=$commit;runId=$RunId;files=$localManifest.ToArray();edgeComplete=$edgeOk;driveComplete=$false;driveManualConfirmed=$driveOk;authConfigRead=($authOk -and $Mode -ceq 'Frisch')} | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $private 'Sicherungsmanifest.json') -Encoding utf8
                Write-Host "Lokale verschlüsselte Komponentenprobe: $private"
            }
        } catch { $failure=$true; Failed 'Sicherungsmanifest' $_ }
        try { if (Test-Path -LiteralPath $raw -PathType Container) { Remove-Item -LiteralPath $raw -Recurse -Force } } catch { $failure=$true; Step 'Geschützte Rohdatenbereinigung' 'FEHLER' @{} }
    }
    $driveToken=$null; $managementToken=$null
    $report.status=if ($failure) {'PROBE_MIT_ABWEICHUNGEN'} elseif ($edgeOk -and $driveOk -and $authOk) {'KOMPONENTENPROBE_OK_RESTORE_OFFEN'} elseif ($Mode -ceq 'Ergaenzung' -and $edgeOk -and $authOk) {'KOMPONENTEN_VERIFIZIERT_DRIVE_MANUELL_OFFEN'} else {'TEILPROBE_BLOCKER_OFFEN'}
    $report.finishedUtc=[DateTime]::UtcNow.ToString('o')
    $report | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
if ($failure -or -not ($edgeOk -and $authOk) -or ($Mode -ceq 'Frisch' -and -not $driveOk)) { exit 1 }
exit 0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResultPath,
    [ValidateSet('Pruefung','Migration')][string]$Mode='Pruefung',
    [switch]$RequestMissing
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference=$false
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Text.UTF8Encoding]::new($false)
$repo='C:\Programmieren\KGV\KGV.neu'
$prod='itjcabiibuodkxayhvjq'
$commit='f2dfae0e3a2872167259f56924e55fadbb770668'
$runId=[guid]::NewGuid().ToString('N')
$expectedBase='AP09BASE_255_1e26e9b8a81757fee907547bf7d8f94f_97_80_112_0_4_12_11_0_32_18_ad25fb3672904b38c756227817a2bca6_END'
# Doppelte Sperre: Dieses AP09-Paket kann keine Produktivänderungen ausführen.
# Eine spätere, separat überprüfte Auslieferung muss beide Sperren ausdrücklich freigeben.
$releaseEnabled=$false
$report=[ordered]@{
    schemaVersion=1; purpose='AP09_MIGRATION_RUNNER_CANDIDATE'; mode=$Mode
    target=$prod; commit=$commit; runId=$runId; productionReady=$false
    writesToProduction=$false; writeAttempted=$false; maintenanceMustRemainClosed=$false
    startedUtc=[DateTime]::UtcNow.ToString('o'); status='OFFEN'
    steps=[Collections.Generic.List[object]]::new()
    blockers=[Collections.Generic.List[string]]::new()
}
$stage=$null; $work=$null; $pushed=$false; $linked=$false; $phase='Initialisierung'; $diag=[ordered]@{}
$http=$null; $key=$null; $historyLocal=@(); $plan=$null; $gate=$null; $failure=$false
function Save-Report {
    $report | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
function Step([string]$Name,[string]$Status,[object]$Details) {
    $report.steps.Add([ordered]@{name=$Name;status=$Status;details=$Details;utc=[DateTime]::UtcNow.ToString('o')})
    Write-Host ('{0}: {1}' -f $Name,$Status)
    Save-Report
}
function Stop-Run([string]$Reason) { $script:diag['failedCheck']=$Reason; throw $Reason }
function Native([string]$Program,[string[]]$Arguments,[string]$Operation) {
    $script:diag=[ordered]@{operation=$Operation}
    $out=@(& $Program @Arguments 2>&1 | ForEach-Object {[string]$_})
    $exitCode=$LASTEXITCODE
    if ($exitCode -ne 0) {
        $script:diag['exitCode']=$exitCode
        $script:diag['migrationFiles']=@([regex]::Matches(($out -join "`n"),'\b\d{14}_[a-zA-Z0-9_-]+\.sql\b') | ForEach-Object Value | Select-Object -Unique | Select-Object -Last 4)
        $script:diag['sqlstates']=@([regex]::Matches(($out -join "`n"),'(?i)SQLSTATE\s+([0-9A-Z]{5})') | ForEach-Object {$_.Groups[1].Value} | Select-Object -Unique)
        Stop-Run 'Externer Befehl fehlgeschlagen. Keine Rohdaten im Chat-Bericht.'
    }
    return ($out -join "`n")
}
function Sb([string[]]$Arguments,[string]$Operation) { Native 'npx' (@('--yes','supabase@2.121.0')+$Arguments) $Operation }
function Assert-Target {
    if (-not $pushed -or (Get-Location).Path -cne $work) { Stop-Run 'Isolierter Arbeitsordner fehlt.' }
    $f=Join-Path $work 'supabase/.temp/project-ref'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf) -or (Get-Content -LiteralPath $f -Raw).Trim() -cne $prod) { Stop-Run 'Zielprojekt nicht eindeutig.' }
}
function Query([string]$File,[string]$Operation) {
    Assert-Target
    Sb @('db','query','--linked','--yes','--file',$File,'--output-format','json') $Operation
}
function Marker([string]$Text,[string]$Pattern) {
    $m=@([regex]::Matches($Text,$Pattern) | ForEach-Object Value | Select-Object -Unique)
    if ($m.Count -ne 1) { Stop-Run 'SQL-Kontrollmarker fehlt oder ist mehrdeutig.' }
    return $m[0]
}
function Get-AP09History {
    $x=Query (Join-Path $PSScriptRoot 'AP09_Historie.sql') 'Lesende Migrationshistorie'
    $matchesFound=@([regex]::Matches($x,'AP09H_((?:\d{14},)*\d{14})_END'))
    if ($matchesFound.Count -ne 1) { Stop-Run 'Aggregierte Migrationshistorie fehlt.' }
    $m=@($matchesFound[0].Groups[1].Value -split ',')
    if ($m.Count -eq 0 -or @($m | Select-Object -Unique).Count -ne $m.Count) { Stop-Run 'Migrationshistorie nicht eindeutig.' }
    return $m
}
function Assert-History([int]$Count) {
    $actual=@(Get-AP09History)
    if ($Count -lt 1 -or $Count -gt $historyLocal.Count -or $actual.Count -ne $Count -or ($actual -join ',') -cne ($historyLocal[0..($Count-1)] -join ',')) { Stop-Run 'Migrationshistorie weicht vom geplanten Präfix ab.' }
}
function Assert-Baseline {
    $m=Marker (Query (Join-Path $PSScriptRoot 'AP09_Baseline.sql') 'Lesender Ausgangsbestand') 'AP09BASE_[0-9]+_[a-f0-9]{32}(?:_[0-9]+){10}_[a-f0-9]{32}_END'
    if ($m -cne $expectedBase) { Stop-Run 'Produktiver Ausgangsbestand abweichend.' }
}
function Dry-Run {
    Assert-Target; Assert-History 255
    $out=Sb @('db','push','--dry-run','--linked') 'Ausschließlich Dry-Run'
    $f=@([regex]::Matches($out,'\b\d{14}_[A-Za-z0-9_-]+\.sql\b') | ForEach-Object Value | Select-Object -Unique)
    if ($f.Count -ne 62 -or ($f -join ',') -cne ($plan.pending.file -join ',')) { Stop-Run 'Dry-Run weicht vom 62er-Plan ab.' }
    return $f.Count
}
function Verify-Gate {
    # Vor jeder produktiven Mutation erneut geprüft. Bei AP09 immer gesperrt.
    if ($Mode -cne 'Migration' -or -not $releaseEnabled -or -not $gate.executionEnabled -or $gate.target -cne $prod -or $gate.commit -cne $commit) { Stop-Run 'AP09-Kandidat: Produktivänderungen sind technisch gesperrt.' }
    foreach ($name in @('userApproval','maintenanceProofReviewed','restoreEvidenceOrExplicitRiskApproval','postSqlRuntimeVerified','rightsReviewed','runtimeAuthEdgeConfigReviewed','webMauiCutoverReviewed')) {
        if ($gate.$name -ne $true) { Stop-Run 'Mindestens eine verbindliche Freigabe fehlt.' }
    }
    if ([string]::IsNullOrWhiteSpace([string]$gate.approvedUtc)) { Stop-Run 'Freigabezeitpunkt fehlt.' }
}
function Start-Write {
    Verify-Gate; Assert-Target
    # Bei verlorenem Prozess oder Fehler bleibt der Bericht auf writeAttempted=true.
    $report.writeAttempted=$true; $report.maintenanceMustRemainClosed=$true
    if ($report.writesToProduction -eq $false) {$report.writesToProduction=$null}
    Save-Report
}
function Validate-Package {
    $m=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SHA256SUMS.json') -Raw | ConvertFrom-Json -AsHashtable
    if (@(Get-ChildItem -LiteralPath $PSScriptRoot -Force).Count -ne ($m.Count+1)) { Stop-Run 'Paketstruktur stimmt nicht.' }
    foreach ($name in $m.Keys) {
        if ($name -cnotmatch '^[A-Za-z0-9_.-]+$') { Stop-Run 'Paketpfad ungültig.' }
        $f=Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $f -PathType Leaf) -or ((Get-Item -LiteralPath $f).Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash -cne ([string]$m[$name]).ToUpperInvariant()) { Stop-Run 'Paketprüfsumme abweichend.' }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.ps1')) {
        $tok=$null; $err=$null
        $null=[Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$tok,[ref]$err)
        if (@($err).Count -gt 0) { Stop-Run 'PowerShell-Parserprüfung nicht bestanden.' }
    }
}
function Verify-Backup([string]$Folder,[string]$Purpose,[string[]]$Required) {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    if (-not (Test-Path -LiteralPath $Folder -PathType Container) -or ((Get-Item -LiteralPath $Folder).Attributes -band [IO.FileAttributes]::ReparsePoint)) { Stop-Run 'Lokales Sicherungsverzeichnis fehlt.' }
    $m=Get-Content -LiteralPath (Join-Path $Folder 'Sicherungsmanifest.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($m['purpose'] -cne $Purpose -or $m['target'] -cne $prod -or $m['commit'] -cne $commit -or $m['runId'] -cne $runId) { Stop-Run 'Sicherungsmanifest nicht dem aktuellen Lauf zugeordnet.' }
    $names=@($m['files'] | ForEach-Object {$_['name']})
    if ($names.Count -ne $Required.Count -or @($names | Select-Object -Unique).Count -ne $names.Count -or @($Required | Where-Object {$_ -cnotin $names}).Count -ne 0) { Stop-Run 'Sicherungsdateiliste unvollständig.' }
    foreach ($entry in $m['files']) {
        $name=[string]$entry['name']
        if ($name -cnotmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or ($name -split '/') -contains '..' -or ($name -split '/') -contains '.') { Stop-Run 'Ungültiger Sicherungspfad.' }
        $f=Join-Path $Folder ('encrypted/'+$name+'.dpapi')
        if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $entry['encryptedSha256']) { Stop-Run 'Sicherungs-Chiffrat abweichend.' }
        $b=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($f),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        try {
            if ($b.Length -ne [long]$entry['bytes'] -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant() -cne $entry['sha256']) { Stop-Run 'Entschlüsselte Sicherungsdatei abweichend.' }
        } finally { [Array]::Clear($b,0,$b.Length) }
    }
    return $names.Count
}
function Run-Child([string]$Script,[string[]]$Arguments,[string]$OutputName) {
    $out=Join-Path $stage $OutputName
    $arg=@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $PSScriptRoot $Script),'-ResultPath',$out)+$Arguments
    & pwsh @arg | Out-Host
    $code=$LASTEXITCODE
    if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { Stop-Run 'Teilbericht fehlt.' }
    $child=Get-Content -LiteralPath $out -Raw | ConvertFrom-Json -AsHashtable
    # Nur die von unseren bereits prüfbaren Modulen erzeugten bereinigten Berichte.
    if ($child['target'] -cne $prod -or $child['commit'] -cne $commit -or $child['writesToProduction'] -ne $false) { Stop-Run 'Teilbericht nicht eindeutig.' }
    return @{exitCode=$code;report=$child}
}
function Get-StorageClient {
    Assert-Target
    $keyHelp=Sb @('projects','api-keys','--help') 'API-Schlüssel-Hilfe'
    if ($keyHelp -notmatch '--project-ref' -or $keyHelp -notmatch '--output') { Stop-Run 'Projektgebundene Schlüsselabfrage nicht verfügbar.' }
    $text=Sb @('projects','api-keys','--project-ref',$prod,'--output','json') 'Schlüssel nur im Arbeitsspeicher'
    $text=[regex]::Replace($text,'\x1b\[[0-?]*[ -/]*[@-~]','')
    $j=[regex]::Match($text,'(?ms)^ *\[(?:\s*\{.*?\})?\s*\] *(?=\r?$)')
    if (-not $j.Success) { Stop-Run 'API-Schlüssel-JSON nicht eindeutig.' }
    $keys=@($j.Value | ConvertFrom-Json -AsHashtable)
    $legacy=@($keys | Where-Object {$_['name'] -ceq 'service_role' -and $_['api_key'] -is [string] -and $_['api_key'] -match '^eyJ[^.]+\.eyJ[^.]+\.[A-Za-z0-9_-]+$'})
    if ($legacy.Count -ne 1) { Stop-Run 'Kein eindeutiger Service-Role-Schlüssel.' }
    $token=[string]$legacy[0]['api_key']
    $payload=$token.Split('.')[1].Replace('-','+').Replace('_','/')
    $payload=$payload.PadRight($payload.Length+((4-$payload.Length%4)%4),'=')
    $claims=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json -AsHashtable
    if ($claims['ref'] -cne $prod -or $claims['role'] -cne 'service_role') { Stop-Run 'Schlüsselziel stimmt nicht.' }
    $handler=[Net.Http.HttpClientHandler]::new(); $handler.AllowAutoRedirect=$false
    $client=[Net.Http.HttpClient]::new($handler); $client.Timeout=[TimeSpan]::FromSeconds(90)
    $client.DefaultRequestHeaders.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$token)
    $client.DefaultRequestHeaders.Add('apikey',$token)
    return $client
}
function Storage-Verify([string]$Path,[long]$Size,[string]$Sha,[string]$Mime) {
    if ($Path -cnotmatch '^templates/[a-z0-9-]+/v\d+/(template\.pdf|field-spec\.json)$') { Stop-Run 'Vorlagenpfad ungültig.' }
    $u='https://'+$prod+'.supabase.co/storage/v1/object/authenticated/pdf-templates/'+$Path
    $res=$http.GetAsync($u,[Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    try {
        if ([int]$res.StatusCode -ne 200 -or $res.Content.Headers.ContentType.MediaType -cne $Mime) { Stop-Run 'Vorlagen-Rückleseprüfung fehlgeschlagen.' }
        $stream=$res.Content.ReadAsStream(); $hasher=[Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
        try {
            $buf=[byte[]]::new(65536); $n=0L
            while (($l=$stream.Read($buf,0,$buf.Length)) -gt 0) { $n+=$l; if ($n -gt $Size) { Stop-Run 'Vorlagendatei zu groß.' }; $hasher.AppendData($buf,0,$l) }
            if ($n -ne $Size -or [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant() -cne $Sha) { Stop-Run 'Vorlagen-Byteintegrität abweichend.' }
        } finally { $hasher.Dispose(); $stream.Dispose() }
    } finally { $res.Dispose() }
}
function Upload-Asset($Asset) {
    Start-Write
    $path=[string]$Asset.storagePath
    if ($path -cnotmatch '^templates/[a-z0-9-]+/v\d+/(template\.pdf|field-spec\.json)$') { Stop-Run 'Vorlagenpfad ungültig.' }
    # Nie Upsert. Die Baseline und die vorherige SQL-Inventarprüfung verlangen Abwesenheit.
    $url='https://'+$prod+'.supabase.co/storage/v1/object/pdf-templates/'+$path
    $f=Join-Path $work ([string]$Asset.repositoryPath)
    $mime=if ($path.EndsWith('.pdf')) {'application/pdf'} else {'application/json'}
    $req=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,$url)
    $req.Content=[Net.Http.StreamContent]::new([IO.File]::OpenRead($f))
    $req.Content.Headers.ContentType=[Net.Http.Headers.MediaTypeHeaderValue]::new($mime)
    $req.Headers.Add('x-upsert','false')
    $res=$null
    try {
        $res=$http.SendAsync($req).GetAwaiter().GetResult()
        $script:diag=[ordered]@{operation='Vorlagen-Upload';asset=$path;httpStatus=[int]$res.StatusCode}
        if (-not $res.IsSuccessStatusCode) { Stop-Run 'Produktiver Vorlagen-Upload fehlgeschlagen.' }
        $report.writesToProduction=$true; Save-Report
    } finally { if ($null -ne $res) {$res.Dispose()}; $req.Dispose() }
    Storage-Verify $path ([long]$Asset.size) ([string]$Asset.sha256) $mime
}
function Read-FunctionInventory {
    Assert-Target
    $out=Sb @('functions','list','--project-ref',$prod,'--output','json') 'Edge-Inventar'
    $out=[regex]::Replace($out,'\x1b\[[0-?]*[ -/]*[@-~]','')
    $m=[regex]::Match($out,'(?ms)^ *\[.*?\] *(?=\r?$)')
    if (-not $m.Success) { Stop-Run 'Edge-Inventar nicht eindeutig.' }
    return @($m.Value | ConvertFrom-Json -AsHashtable)
}
try {
    if (-not $IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { Stop-Run 'Windows PowerShell 7 erforderlich.' }
    $phase='Paketintegrität und technische Freigabesperre'; Validate-Package
    $plan=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_Komponentenplan.json') -Raw | ConvertFrom-Json
    $gate=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_Freigabe.json') -Raw | ConvertFrom-Json
    if ($plan.prodRef -cne $prod -or $plan.commit -cne $commit -or @($plan.pending).Count -ne 62 -or @($plan.missingCatalogAssets).Count -ne 18 -or @($plan.edgeFunctions).Count -ne 13) { Stop-Run 'Manifest weicht ab.' }
    if ($Mode -ceq 'Migration') { Verify-Gate }
    Step $phase 'OK' @{packageVerified=$true;parserVerified=$true;productionWriteGateLocked=(-not $releaseEnabled);mode=$Mode}
    $phase='Fixierter Git-Stand und CLI'
    if ((Sb @('--version') 'CLI-Version') -notmatch '(?m)^\s*2\.121\.0\s*$') { Stop-Run 'CLI-Version abweichend.' }
    if ((Native 'git' @('-C',$repo,'rev-parse','HEAD') 'Git-HEAD').Trim() -cne $commit -or (Native 'git' @('-C',$repo,'branch','--show-current') 'Git-Branch').Trim() -cne 'main' -or -not [string]::IsNullOrWhiteSpace((Native 'git' @('-C',$repo,'status','--porcelain=v1') 'Git-Status'))) { Stop-Run 'Git-Ausgangsstand abweichend.' }
    if ((Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Origin').Trim() -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Stop-Run 'Falsches Git-Repository.' }
    if ((Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim() -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Stop-Run 'GitHub-main abweichend.' }
    Step $phase 'OK' @{gitClean=$true;cli='2.121.0'}
    $phase='Isolierte und bytegeprüfte Ausführungsdateien'
    $stage=Join-Path ([IO.Path]::GetTempPath()) ('KGV_AP09_Runner_'+$runId)
    New-Item -ItemType Directory -Path $stage | Out-Null
    $work=Join-Path $stage 'work'; $arc=Join-Path $stage 'repo.zip'
    $assetPaths=@($plan.missingCatalogAssets | ForEach-Object {[string]$_.repositoryPath})
    if (@($assetPaths | Where-Object {$_ -cnotmatch '^KGV\.Core/Templates/[a-z0-9-]+/v\d+/(template\.pdf|field-spec\.json)$'}).Count -ne 0) { Stop-Run 'Vorlagenpfad ungültig.' }
    $null=Native 'git' (@('-C',$repo,'-c','core.autocrlf=false','-c','core.eol=lf','archive','--format=zip',"--output=$arc",$commit,'supabase/config.toml','supabase/migrations','supabase/functions')+$assetPaths) 'Isoliertes Git-Archiv'
    Expand-Archive -LiteralPath $arc -DestinationPath $work
    $files=@(Get-ChildItem -LiteralPath (Join-Path $work 'supabase/migrations') -File -Filter '*.sql' | Sort-Object Name)
    if ($files.Count -ne 317 -or @($files | Where-Object Name -NotMatch '^\d{14}_[A-Za-z0-9_-]+\.sql$').Count -ne 0 -or ($files[255..316].Name -join ',') -cne ($plan.pending.file -join ',')) { Stop-Run 'Migrationsreihenfolge weicht ab.' }
    $historyLocal=@($files | ForEach-Object {$_.Name.Substring(0,14)})
    if (@($historyLocal | Select-Object -Unique).Count -ne 317 -or $historyLocal[254] -cne '20261121155022' -or $historyLocal[316] -cne '20261201171512') { Stop-Run 'Migrationsgrenzen ungültig.' }
    $treeText=Native 'git' @('-C',$repo,'ls-tree','-r','--full-tree',$commit,'--','supabase/migrations','supabase/config.toml','supabase/functions') 'Git-Tree'
    $tree=@{}
    foreach ($line in ($treeText -split "`n")) {
        if ($line -notmatch '^100(?:644|755) blob (?<sha>[0-9a-f]{40})\t(?<path>supabase/[A-Za-z0-9_./-]+)$') { Stop-Run 'Unerwarteter Git-Tree-Pfad.' }
        $tree[$Matches.path]=$Matches.sha
    }
    $rels=@($tree.Keys | Sort-Object)
    if (@($rels | Where-Object {$_ -match '^supabase/migrations/'}).Count -ne 317 -or -not $tree.ContainsKey('supabase/config.toml')) { Stop-Run 'Git-Tree unvollständig.' }
    foreach ($m in $plan.pending) { if ($tree['supabase/migrations/'+$m.file] -cne $m.gitBlobSha1) { Stop-Run 'Migrations-Manifest-Hash abweichend.' } }
    for ($i=0;$i -lt $rels.Count;$i+=20) {
        $batch=@($rels[$i..([Math]::Min($i+19,$rels.Count-1))]); $abs=@($batch | ForEach-Object {Join-Path $work $_})
        $hashes=@((Native 'git' (@('-C',$repo,'hash-object','--no-filters','--')+$abs) 'Git-Blobprüfung') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
        if ($hashes.Count -ne $batch.Count) { Stop-Run 'Git-Hashausgabe unvollständig.' }
        for ($j=0;$j -lt $batch.Count;$j++) { if ($hashes[$j] -cne $tree[$batch[$j]]) { Stop-Run 'Git-Archivbyteabweichung.' } }
    }
    foreach ($asset in $plan.missingCatalogAssets) {
        $f=Join-Path $work $asset.repositoryPath
        $h=(Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($asset.repositoryPath -ceq 'KGV.Core/Templates/mitgliedsantrag/v2/field-spec.json' -and $h -ceq '3acac7618043bbcbaf028deae9d1c44050d4166c23a52f971cc346652ed7336a') {
            $b=[IO.File]::ReadAllBytes($f); $str=[Text.Encoding]::ASCII.GetString($b)
            if ($b.Length -ne 8581 -or [regex]::Matches($str,"`n").Count -ne 495 -or $str.Contains("`r")) { Stop-Run 'CRLF-Rekonstruktionsanker abweichend.' }
            [IO.File]::WriteAllBytes($f,[Text.Encoding]::ASCII.GetBytes($str.Replace("`n","`r`n")))
        }
        if ((Get-Item -LiteralPath $f).Length -ne $asset.size -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $asset.sha256) { Stop-Run 'Vorlagenintegrität abweichend.' }
    }
    Step $phase 'OK' @{migrations=317;pending=62;templateAssets=18;gitBlobFiles=$rels.Count}
    $phase='Produktiver Ausgangsstand und Dry-Run'
    Push-Location $work; $pushed=$true
    $null=Sb @('link','--project-ref',$prod) 'Projektbindung'; Assert-Target; $linked=$true
    $help=Sb @('db','query','--help') 'SQL-Hilfe'
    foreach ($flag in @('--linked','--file','--yes','--output-format')) { if ($help -notmatch [regex]::Escape($flag)) { Stop-Run 'SQL-Abfrageparameter fehlen.' } }
    $help=Sb @('db','push','--help') 'Push-Hilfe'
    foreach ($flag in @('--linked','--dry-run')) { if ($help -notmatch [regex]::Escape($flag)) { Stop-Run 'Dry-Run-Parameter fehlen.' } }
    Assert-History 255; Assert-Baseline; $dry=Dry-Run
    $pre=Marker (Query (Join-Path $PSScriptRoot 'AP09_StorageVorpruefung.sql') 'Lesende Storage-Vorprüfung') 'AP09STORE_(OK|FAIL)_END'
    if ($pre -cne 'AP09STORE_OK_END') {Stop-Run 'Storage-Zielbestand abweichend.'}
    $quietBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Lesender Geschäftsbestand vor Sicherung') 'AP09QUIET_[a-f0-9]{32}_END'
    $dataBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Bestandsschutz.sql') 'Lesende stabile Geschäfts- und Identitätsfelder') 'AP09DATA_[a-f0-9]{32}_END'
    Step $phase 'OK' @{history=255;dryRunPending=$dry;inventoryFingerprintsRead=$true}
    if ($Mode -ceq 'Pruefung') {
        $phase='Nur fehlende Komponenten ergänzen'
        $arg=@('-Mode','Ergaenzung','-RunId',$runId)
        if ($RequestMissing) {$arg+=@('-RequestMissing')}
        $part=Run-Child 'AP09_Komponenten.ps1' $arg 'components.json'
        Step $phase $(if ($part.exitCode -eq 0) {'OK'} else {'TEILWEISE'}) $part
        Assert-History 255; Assert-Baseline
        $quietAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Lesender Geschäftsbestand nach Probe') 'AP09QUIET_[a-f0-9]{32}_END'
        if ($quietAfter -cne $quietBefore) { $report.blockers.Add('Ein Geschäftsbestand änderte sich während der Probe; vor Migration revalidieren.') }
        Step 'Schreibsperre des Kandidaten und Nachkontrolle' 'OK' @{historyUnchanged=$true;businessSnapshotUnchanged=($quietAfter -ceq $quietBefore);noWrites=$true}
        $report.blockers.Add('AP09-Freigabedatei und produktive Ausführung ausdrücklich gesperrt.')
        $report.blockers.Add('Real-SQL-Restore liegt als Probe vor; wirksames Wartungsfenster und frische Sicherung bleiben erforderlich.')
        $report.blockers.Add('Abschluss-SQL lokal bestanden; Ziel-Edge-Deployment und Web-/MAUI-Cutover benötigen noch Freigabe-/Laufzeitnachweise.')
        $report.blockers.Add('Manuelle Google-Drive-Sicherung aller 225 Referenzen vor Migration bestätigen; kein automatischer Dateinachweis.')
        if ($part.exitCode -ne 0) { $report.blockers.Add('Komponentensicherung lokal nicht vollständig verifiziert.') }
        $report.status=if ($part.exitCode -eq 0) {'KANDIDAT_GEPRUEFT_PRODUKTIV_GESPERRT'} else {'KANDIDAT_TEILPROBE_BLOCKER_OFFEN'}
        if ($part.exitCode -ne 0) {$failure=$true}
    } else {
        # Die folgenden Phasen sind ausschließlich für eine spätere separat freigegebene Auslieferung vorbereitet.
        Verify-Gate
        $phase='Wirksames Wartungsfenster'
        if ((Read-Host 'Nachgewiesene Schreibsperre aller Clients, API-Wege und Hintergrundjobs bestätigen: WARTUNGSFENSTER VDB') -cne 'WARTUNGSFENSTER VDB') { Stop-Run 'Wartungsfenster nicht bestätigt.' }
        $report.maintenanceMustRemainClosed=$true; Save-Report
        Assert-Baseline; Assert-History 255
        $quietBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe vor Sicherung') 'AP09QUIET_[a-f0-9]{32}_END'
        $dataBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Bestandsschutz.sql') 'Bestandsschutz vor Sicherung') 'AP09DATA_[a-f0-9]{32}_END'
        Step $phase 'OK' @{externalMaintenanceEvidenceRequired=$true;operatorConfirmed=$true}
        $phase='Frische vollständige Sicherung'
        $backup=Run-Child 'AP09_FinaleSicherung.ps1' @('-RunId',$runId) 'db-storage.json'
        Step 'Frische DB-/Storage-Sicherung' $(if ($backup.exitCode -eq 0) {'OK'} else {'FEHLER'}) $backup
        if ($backup.exitCode -ne 0 -or $backup.report['status'] -cne 'FRISCHE_DB_STORAGE_SICHERUNG_OK') { Stop-Run 'Frische DB-/Storage-Sicherung nicht vollständig.' }
        $args2=@('-Mode','Frisch','-RunId',$runId)
        if ($RequestMissing) {$args2+=@('-RequestMissing')}
        $components=Run-Child 'AP09_Komponenten.ps1' $args2 'components.json'
        Step 'Frische Komponentensicherung' $(if ($components.exitCode -eq 0) {'OK'} else {'FEHLER'}) $components
        if ($components.exitCode -ne 0 -or $components.report['status'] -cne 'KOMPONENTENPROBE_OK_RESTORE_OFFEN') { Stop-Run 'Frische Komponentensicherung nicht vollständig.' }
        $oldStorage=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_Storage.tsv') -Delimiter "`t")
        $dbNames=@('01-public-schema.sql','02-public-data.sql','03-auth-schema.sql','04-auth-data.sql','05-storage-schema.sql','06-storage-data.sql','07-roles.sql','08-history-schema.sql','09-history-data.sql','10-combined-schema.sql','11-combined-data.sql')+@($oldStorage | ForEach-Object {'pdf-templates/'+$_.path})
        $edgeRows=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeRollback.tsv') -Delimiter "`t")
        $componentNames=@($edgeRows | ForEach-Object {'edge/'+$_.slug+'/'+$_.file})+@('EdgeRollbackKonfiguration.json','DriveReferenzen.json','DriveManuell.json','AuthKonfiguration.json','DataAPIKonfiguration.json','StorageKonfiguration.json')
        $dbCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalBackup_'+$runId)) 'AP09_FRESH_DB_STORAGE' $dbNames
        $componentCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalComponents_'+$runId)) 'AP09_FRESH_COMPONENTS' $componentNames
        $recovery=Run-Child 'AP09_Recoverykopie.ps1' @('-Mode','Frisch','-RunId',$runId) 'recovery.json'
        Step 'Frische portable Recovery-Kopie' $(if ($recovery.exitCode -eq 0) {'OK'} else {'FEHLER'}) $recovery
        if ($recovery.exitCode -ne 0 -or $recovery.report['status'] -cne 'PORTABLE_RECOVERY_KOPIE_OK' -or $recovery.report['runId'] -cne $runId -or $recovery.report['files'] -ne 75 -or $recovery.report['archiveVerified'] -ne $true -or $recovery.report['separatePhysicalDisk'] -ne $true) { Stop-Run 'Frische unabhängige Recovery-Kopie fehlt.' }
        $quietAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe nach Sicherung') 'AP09QUIET_[a-f0-9]{32}_END'
        if ($quietAfter -cne $quietBefore) { Stop-Run 'Bestand während Sicherung verändert. Neue Freigabe und konsistente Sicherung nötig.' }
        Step $phase 'OK' @{databaseAndStorageFiles=$dbCount;componentFiles=$componentCount;automatedFilesVerified=$true;driveOperatorConfirmed=$true;driveBytesAutomaticallyVerified=$false;runId=$runId;recoveryTestGateRequired=$true}
        $phase='Letzte Ausführungsfreigabe'
        Assert-Baseline; Assert-History 255; $null=Dry-Run
        $required='MIGRATION '+$prod+' 255 AUF 317'
        if ((Read-Host ('Nur bei ausdrücklicher Ausführungsfreigabe exakt eingeben: '+$required)) -cne $required) { Stop-Run 'Ausführungsfreigabe nicht erteilt.' }
        Verify-Gate
        $quietAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe unmittelbar vor Migration') 'AP09QUIET_[a-f0-9]{32}_END'
        if ($quietAfter -cne $quietBefore) { Stop-Run 'Bestand seit Sicherung verändert.' }
        $edgeBefore=@(Read-FunctionInventory)
        foreach ($e in $plan.edgeFunctions) {
            $row=@($edgeBefore | Where-Object {$_['slug'] -ceq $e.slug})
            if ($row.Count -ne 1 -or [int]$row[0]['version'] -ne $e.vdbVersion -or -not $row[0].Contains('verify_jwt') -or [bool]$row[0]['verify_jwt'] -ne $e.verifyJwt) { Stop-Run 'Edge-Ausgangsinventar nicht vollständig verifiziert.' }
        }
        if ($edgeBefore.Count -ne 13) { Stop-Run 'Edge-Ausgangsbestand abweichend.' }
        $help=Sb @('functions','deploy','--help') 'Edge-Deploy-Hilfe'
        foreach ($flag in @('--project-ref','--no-verify-jwt','--use-api')) { if ($help -notmatch [regex]::Escape($flag)) { Stop-Run 'Erforderlicher Edge-Deploy-Parameter fehlt.' } }
        # Exakter Zielbestand der vorhandenen Storage-Metadaten wird vor Upload geprüft.
        $marker=Marker (Query (Join-Path $PSScriptRoot 'AP09_StorageVorpruefung.sql') 'Ausschließlich SELECT: Storage-Vorprüfung') 'AP09STORE_(OK|FAIL)_END'
        if ($marker -cne 'AP09STORE_OK_END') { Stop-Run 'Storage-Zielbestand abweichend.' }
        Step $phase 'OK' @{explicitApproval=$true;history=255;pending=62}
        $phase='18 Vorlagendateien vor SQL-Migration'
        $http=Get-StorageClient
        foreach ($asset in $plan.missingCatalogAssets) {
            Upload-Asset $asset
            Step 'Vorlagenobjekt übertragen und rückgelesen' 'OK' @{asset=$asset.storagePath}
        }
        $phase='62 SQL-Migrationen'
        Assert-History 255; $null=Dry-Run; Start-Write
        # Niemals History-Reparatur, --include-all, seed oder Remote-Reset.
        $null=Sb @('db','push','--linked','--yes') 'Freigegebene produktive SQL-Migrationen'
        $report.writesToProduction=$true; Assert-History 317
        Step $phase 'OK' @{history=317;applied=62}
        $phase='Transaktion Fachrechte und Vorlagenabschluss'
        Start-Write
        $out=Query (Join-Path $PSScriptRoot 'AP09_AbschlussSQL_GESPERRT.sql') 'Freigegebene Abschluss-SQL-Transaktion'
        if ((Marker $out 'AP09POST_OK') -cne 'AP09POST_OK') { Stop-Run 'Abschluss-SQL-Nachweis fehlt.' }
        Step $phase 'OK' @{roleCorrection=1;individualOverrides=0;templateV6Active=$true;historicalRows=5}
        $phase='Edge Functions einzeln bereitstellen'
        foreach ($e in @($plan.edgeFunctions | Where-Object action -CEQ 'UPDATE_AFTER_DATABASE')) {
            if ($e.slug -cnotmatch '^[a-z0-9-]+$') { Stop-Run 'Edge-Name ungültig.' }
            Start-Write
            $arg=@('functions','deploy',[string]$e.slug,'--project-ref',$prod,'--use-api')
            if (-not $e.verifyJwt) { $arg+=@('--no-verify-jwt') }
            $null=Sb $arg ('Freigegebenes Edge-Deployment '+$e.slug)
            Step 'Edge Function bereitgestellt' 'OK' @{slug=$e.slug;sourceCheckPending=$true}
        }
        $phase='Unabhängige Nachkontrolle'
        Assert-History 317
        $post=Marker (Query (Join-Path $PSScriptRoot 'AP09_Zielkontrolle.sql') 'Lesende produktive Zielkontrolle') 'AP09FINAL_(OK|FAIL)_END'
        if ($post -cne 'AP09FINAL_OK_END') { Stop-Run 'Produktive Zielkontrolle fehlgeschlagen.' }
        $dataAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Bestandsschutz.sql') 'Lesende stabile Geschäfts- und Identitätsfelder') 'AP09DATA_[a-f0-9]{32}_END'
        if ($dataAfter -cne $dataBefore) { Stop-Run 'Mindestens ein geschütztes Geschäfts- oder Identitätsfeld wurde verändert.' }
        foreach ($a in $oldStorage) { Storage-Verify $a.path ([long]$a.bytes) $a.sha256 $(if ($a.path.EndsWith('.pdf')) {'application/pdf'} else {'application/json'}) }
        foreach ($a in $plan.missingCatalogAssets) { Storage-Verify $a.storagePath ([long]$a.size) $a.sha256 $(if ($a.storagePath.EndsWith('.pdf')) {'application/pdf'} else {'application/json'}) }
        $edgeAfter=@(Read-FunctionInventory)
        if ($edgeAfter.Count -ne 13) { Stop-Run 'Edge-Zielinventar unvollständig.' }
        foreach ($e in $plan.edgeFunctions) {
            $row=@($edgeAfter | Where-Object {$_['slug'] -ceq $e.slug})
            if ($row.Count -ne 1 -or -not $row[0].Contains('verify_jwt') -or [bool]$row[0]['verify_jwt'] -ne $e.verifyJwt) { Stop-Run 'Edge-JWT-Zielkonfiguration abweichend.' }
            if (($e.action -ceq 'KEEP_SOURCE_IDENTICAL' -and [int]$row[0]['version'] -ne $e.vdbVersion) -or ($e.action -ceq 'UPDATE_AFTER_DATABASE' -and [int]$row[0]['version'] -le $e.vdbVersion)) { Stop-Run 'Edge-Versions-Nachkontrolle fehlgeschlagen.' }
        }
        # Unabhängiger Quelltextnachweis mittels Download in eigenen Ordner, nie Git-Quellordner überschreiben.
        $edgeCheck=Join-Path $stage 'edge-readback'; New-Item -ItemType Directory -Path (Join-Path $edgeCheck 'supabase') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $work 'supabase/config.toml') -Destination (Join-Path $edgeCheck 'supabase/config.toml')
        $deployFiles=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeZiel.tsv') -Delimiter "`t")
        $edgeDownloadHelp=Sb @('functions','download','--help') 'Edge-Rücklese-Hilfe'
        foreach ($g in @($deployFiles | Group-Object slug)) {
            Assert-Target
            Push-Location $edgeCheck
            try {
                $arg=@('functions','download',$g.Name,'--project-ref',$prod)
                if ($edgeDownloadHelp -match '--use-api') {$arg+=@('--use-api')}
                $null=Sb $arg ('Lesender Edge-Rückdownload '+$g.Name)
            } finally { Pop-Location }
            Assert-Target
            foreach ($f in $g.Group) {
                $rel='supabase/functions/'+$g.Name+'/'+$f.file
                $got=Join-Path $edgeCheck $rel; $want=Join-Path $work $rel
                if (-not (Test-Path -LiteralPath $got -PathType Leaf)) { Stop-Run 'Deploy-Quelldatei bei Rückleseprüfung fehlt.' }
                $utf=[Text.UTF8Encoding]::new($false,$true)
                $b=$utf.GetString([IO.File]::ReadAllBytes($got)).Replace("`r`n","`n")
                $c=$utf.GetString([IO.File]::ReadAllBytes($want)).Replace("`r`n","`n")
                if ($b -cne $c) { Stop-Run 'Edge-Quelltext-Nachkontrolle fehlgeschlagen.' }
            }
        }
        Step $phase 'OK' @{history=317;businessFieldsPreserved=$true;storageBytesVerified=50;edgeSourceVerified=$true;edgeFunctions=13}
        # Bewusst keine automatische Veröffentlichung oder Wiederöffnung.
        $report.status='MIGRIERT_WEITERE_FREIGABE_ERFORDERLICH'
        $report.blockers.Add('Wartungsfenster bleibt geschlossen bis unabhängiger Auth-/RLS-/HTTP-Nachkontrolle und freigegebenem Web-/MAUI-Cutover.')
    }
} catch {
    $failure=$true
    $report.status='ABGEBROCHEN'
    Step $phase 'FEHLER' @{errorType=$_.Exception.GetType().Name;scriptLine=$_.InvocationInfo.ScriptLineNumber;diagnostic=$diag}
} finally {
    if ($null -ne $http) {$http.Dispose()}
    if ($linked) {
        try {
            $actual=@(Get-AP09History); $prefix=$false
            if ($actual.Count -gt 0 -and $actual.Count -le $historyLocal.Count) { $prefix=($actual -join ',') -ceq ($historyLocal[0..($actual.Count-1)] -join ',') }
            $last=if ($actual.Count -gt 0) {$actual[-1]} else {$null}
            Step 'Letzter nachgewiesener DB-Stand' 'INFO' @{count=$actual.Count;last=$last;exactPlannedPrefix=$prefix;automaticResumeAllowed=$false}
            if ($Mode -ceq 'Pruefung' -and ($actual.Count -ne 255 -or -not $prefix)) {$failure=$true; $report.status='ABWEICHUNG_NACH_PROBE'}
        } catch { $failure=$true; Step 'DB-Endstand' 'FEHLER' @{diagnostic=$diag} }
    }
    if ($pushed) {Pop-Location}
    if ($null -ne $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
        try { Remove-Item -LiteralPath $stage -Recurse -Force } catch { $failure=$true; Step 'Eigener Arbeitsordner' 'FEHLER' @{} }
    }
    if ($report.writeAttempted -and $failure) { $report.maintenanceMustRemainClosed=$true; $report.blockers.Add('Keine automatische Wiederaufnahme oder Rücksicherung. Tatsächlichen Teilzustand separat prüfen.') }
    $report.finishedUtc=[DateTime]::UtcNow.ToString('o'); Save-Report
}
if ($failure) {exit 1}
exit 0

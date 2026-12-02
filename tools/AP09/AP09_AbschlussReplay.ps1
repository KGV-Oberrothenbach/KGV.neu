[CmdletBinding()]
param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$repo = 'C:\Programmieren\KGV\KGV.neu'
$commit = 'f2dfae0e3a2872167259f56924e55fadbb770668'
$project = 'kgvap09replay'+[guid]::NewGuid().ToString('N').Substring(0,12)
$container = 'supabase_db_'+$project
$work = $null; $stage=$null; $pushed=$false; $started=$false; $dbId=$null; $http=$null; $cleanupOk=$true
$phase='Initialisierung'; $failed=$false; $diag=[ordered]@{}
$report=[ordered]@{schemaVersion=4;packageRevision=4;purpose='AP09_LOCAL_COMPLETION_SQL_TEST';commit=$commit;productionReady=$false;writesToProduction=$false;writesToDemo=$false;realPersonalDataRestored=$false;status='OFFEN';steps=[System.Collections.Generic.List[object]]::new();startedUtc=[DateTime]::UtcNow.ToString('o')}
function Add-Step([string]$Name,[string]$Status,[object]$Details) {
    $report.steps.Add([ordered]@{name=$Name;status=$Status;details=$Details})
    Write-Host ('{0}: {1}' -f $Name,$Status)
}
function Fail([string]$Message) { $script:diag['failedCheck']=$Message; throw $Message }
function Native([string]$Program,[string[]]$Arguments,[string]$Operation,[string]$Stdin='') {
    $script:diag=[ordered]@{operation=$Operation}
    if ($Stdin.Length -gt 0) { $out=@($Stdin | & $Program @Arguments 2>&1 | ForEach-Object {[string]$_}) }
    else { $out=@(& $Program @Arguments 2>&1 | ForEach-Object {[string]$_}) }
    $code=$LASTEXITCODE
    if ($code -ne 0) {
        $script:diag['exitCode']=$code
        # Nur eng begrenzte, nicht vertrauliche Diagnosewerte, nie Rohtext.
        $text=$out -join "`n"
        $script:diag['sqlstates']=@([regex]::Matches($text,'(?im)(?:SQLSTATE\s+|ERROR:\s+)([0-9A-Z]{5})(?=[:\s)]|$)') | ForEach-Object {$_.Groups[1].Value} | Select-Object -Unique)
        $script:diag['migrationFiles']=@([regex]::Matches($text,'\b\d{14}_[a-zA-Z0-9_-]+\.sql\b') | ForEach-Object Value | Select-Object -Unique | Select-Object -Last 4)
        $markers=@([regex]::Matches($text,'(?m)^AP09STEP_([A-Z0-9_]+)\s*$') | ForEach-Object {$_.Groups[1].Value})
        if ($markers.Count -gt 0) { $script:diag['lastSqlStep']=$markers[-1] }
        # Nur fest definierte PostgreSQL-Diagnosemuster ohne Datenwerte.
        $safePattern='(?im)^ERROR:\s+(?:[0-9A-Z]{5}:\s+)?((?:cannot insert a non-DEFAULT value into column|cannot update column|column|relation|type|function) ["a-zA-Z0-9_.]+(?: does not exist)?|(?:duplicate key value violates unique constraint|new row for relation|insert or update on table|null value in column) ["a-zA-Z0-9_.]+(?: [a-z ]{1,100})?|AP09 [a-zA-Z0-9 _-]{1,120})(?:\r?$)'
        if ($Operation -in @('Synthetische Altbestandsanlage','Synthetische Vorlagenanker','Daten- und Rechtekontrolle','Nur lokale Aktivierungssimulation','Lokale Abschluss-SQL-Transaktion','Unabhängige lokale Zielkontrolle','Lokale Abschluss-SQL-Negativprobe')) {
            $safe=[regex]::Match($text,$safePattern)
            if ($safe.Success) { $script:diag['sqlErrorSummary']=$safe.Groups[1].Value }
            elseif ($text -match 'Foto-Provenance darf nur durch den geschützten Uploadpfad gespeichert werden') { $script:diag['sqlErrorSummary']='PHOTO_PROVENANCE_REQUIRES_TRUSTED_SERVICE' }
            elseif ($text -match 'must be owner of (?:table|relation) objects') { $script:diag['sqlErrorSummary']='STORAGE_OWNER_REQUIRED' }
            elseif ($text -match 'Direct deletion from storage tables is not allowed|Use the Storage API') { $script:diag['sqlErrorSummary']='STORAGE_API_REQUIRED' }
        }
        Fail 'Externer Befehl fehlgeschlagen; Rohtext nicht im Bericht.'
    }
    return ($out -join "`n")
}
function Assert-Local {
    if ((Get-Location).Path -cne $work -or (Test-Path -LiteralPath (Join-Path $work 'supabase/.temp/project-ref'))) { Fail 'Replay-Arbeitsordner ist nicht isoliert.' }
    $conf=Get-Content -LiteralPath (Join-Path $work 'supabase/config.toml') -Raw
    if ($conf -notmatch ('(?m)^project_id\s*=\s*"'+[regex]::Escape($project)+'"\s*$')) { Fail 'Lokales Projekt nicht eindeutig.' }
}
function Sb([string[]]$Arguments,[string]$Operation) {
    Assert-Local
    Native 'npx' (@('--yes','supabase@2.121.0')+$Arguments) $Operation
}
function Sql([string]$Query,[string]$Operation) {
    Assert-Local
    $id=(Native 'docker' @('inspect','--format','{{.Id}}',$container) 'Lokale Containeridentität').Trim()
    if ($id -cne $dbId -or $id -cnotmatch '^[a-f0-9]{64}$') { Fail 'Lokale Containeridentität stimmt nicht.' }
    Native 'docker' @('exec','-i',$dbId,'psql','-X','-qAt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-v','SHOW_CONTEXT=never','-U','postgres','-d','postgres') $Operation $Query
}
function Replace-One([string]$Content,[string]$Pattern,[string]$Replacement) {
    if ([regex]::Matches($Content,$Pattern).Count -ne 1) { Fail 'Konfigurationsanker nicht eindeutig.' }
    return [regex]::Replace($Content,$Pattern,$Replacement)
}
try {
    $phase='Git-Ausgangsstand und Docker'
    if (-not $IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { Fail 'Windows PowerShell 7 erforderlich.' }
    if ((Native 'git' @('-C',$repo,'rev-parse','HEAD') 'Git-HEAD').Trim() -cne $commit -or
        (Native 'git' @('-C',$repo,'branch','--show-current') 'Git-Branch').Trim() -cne 'main' -or
        -not [string]::IsNullOrWhiteSpace((Native 'git' @('-C',$repo,'status','--porcelain=v1') 'Git-Status'))) { Fail 'Git-Ausgangsstand weicht ab.' }
    $origin=(Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Remote').Trim()
    if ($origin -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Fail 'Falsches Repository.' }
    if ((Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim() -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Fail 'GitHub-HEAD abweichend.' }
    $version=Native 'npx' @('--yes','supabase@2.121.0','--version') 'CLI-Version'
    if ($version -notmatch '(?m)^\s*2\.121\.0\s*$') { Fail 'CLI-Version stimmt nicht.' }
    $context=(Native 'docker' @('context','inspect','--format','{{(index .Endpoints "docker").Host}}') 'Docker-Kontext').Trim()
    if ($context -notmatch '^npipe://') { Fail 'Docker-Endpunkt ist nicht lokal unter Windows.' }
    if ((Native 'docker' @('info','--format','{{.OSType}}') 'Docker-Server').Trim() -cne 'linux') { Fail 'Lokale Linux-Container erforderlich.' }
    if (-not [string]::IsNullOrWhiteSpace($env:DOCKER_HOST) -or -not [string]::IsNullOrWhiteSpace($env:DOCKER_CONTEXT)) { Fail 'Docker-Endpunkt wird durch Umgebungsvariable überschrieben; Ziel nicht eindeutig.' }
    $before=Native 'docker' @('ps','-a','--format','{{.Names}}') 'Vorhandene Container'
    if ($before -match [regex]::Escape($project)) { Fail 'Replay-Projektname bereits vorhanden.' }
    # Separate feste Ports; keine bestehenden Container oder Dienste anfassen.
    $ports=@(55420,55421,55422,55423,55424,55427,55429,18083)
    $listeners=@(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object {$_.LocalPort -in $ports})
    if ($listeners.Count -gt 0) { Fail 'Mindestens ein isolierter Replay-Port bereits belegt.' }
    Add-Step $phase 'OK' @{cli='2.121.0';gitClean=$true;dockerLocal=$true;portsFree=$true}
    $phase='Isolierte Replay-Dateien'
    $plan=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_Komponentenplan.json') -Raw | ConvertFrom-Json
    if ($plan.commit -cne $commit -or @($plan.pending).Count -ne 62 -or @($plan.missingCatalogAssets).Count -ne 18) { Fail 'Manifest weicht ab.' }
    $stage=Join-Path ([IO.Path]::GetTempPath()) ('KGV_AP09_Replay_'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    $arc=Join-Path $stage 'repo.zip'; $work=Join-Path $stage 'work'; $tail=Join-Path $stage 'tail'
    New-Item -ItemType Directory -Path $tail | Out-Null
    $legacyAssets=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_Storage.tsv') -Delimiter "`t")
    if ($legacyAssets.Count -ne 32 -or @($legacyAssets.path | Select-Object -Unique).Count -ne 32 -or @($legacyAssets | Where-Object {$_.path -cnotmatch '^templates/[a-z0-9-]+/v[0-9]+/(template\.pdf|field-spec\.json)$' -or $_.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $_.bytes -cnotmatch '^[1-9][0-9]*$'}).Count -ne 0) { Fail 'Altvorlagenmanifest ungueltig.' }
    $assetPaths=@($plan.missingCatalogAssets | ForEach-Object {[string]$_.repositoryPath})+@($legacyAssets | ForEach-Object {'KGV.Core/Templates/'+$_.path.Substring(10)})
    if (@($assetPaths | Select-Object -Unique).Count -ne 50) { Fail 'Vorlagenpfade ueberlappen.' }
    if (@($assetPaths | Where-Object {$_ -cnotmatch '^KGV\.Core/Templates/[a-z0-9-]+/v[0-9]+/(template\.pdf|field-spec\.json)$'}).Count -ne 0) { Fail 'Vorlagenpfad ungültig.' }
    $null=Native 'git' (@('-C',$repo,'-c','core.autocrlf=false','-c','core.eol=lf','archive','--format=zip',"--output=$arc",$commit,'supabase/config.toml','supabase/migrations','supabase/functions')+$assetPaths) 'Isoliertes Git-Archiv'
    Expand-Archive -LiteralPath $arc -DestinationPath $work
    $dir=Join-Path $work 'supabase/migrations'
    $files=@(Get-ChildItem -LiteralPath $dir -File -Filter '*.sql' | Sort-Object Name)
    if ($files.Count -ne 317 -or $files[254].Name.Substring(0,14) -cne '20261121155022' -or ($files[255..316].Name -join ',') -cne ($plan.pending.file -join ',')) { Fail 'Migrationsreihenfolge stimmt nicht.' }
    $treeText=Native 'git' @('-C',$repo,'ls-tree','-r','--full-tree',$commit,'--','supabase/migrations','supabase/config.toml') 'Git-Tree'
    $tree=@{}
    foreach ($line in ($treeText -split "`n")) { if ($line -match '^100(?:644|755) blob (?<sha>[0-9a-f]{40})\t(?<path>supabase/(?:config\.toml|migrations/\d{14}_[A-Za-z0-9_-]+\.sql))$') { $tree[$Matches.path]=$Matches.sha } }
    if ($tree.Count -ne 318) { Fail 'Git-Tree unvollständig.' }
    $rels=@($files | ForEach-Object {'supabase/migrations/'+$_.Name})+'supabase/config.toml'
    for ($i=0;$i -lt $rels.Count;$i+=20) {
        $batch=@($rels[$i..([Math]::Min($i+19,$rels.Count-1))])
        $abs=@($batch | ForEach-Object {Join-Path $work $_})
        $hashes=@((Native 'git' (@('-C',$repo,'hash-object','--no-filters','--')+$abs) 'Git-Blobprüfung') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
        if ($hashes.Count -ne $batch.Count) { Fail 'Git-Hashausgabe unvollständig.' }
        for ($j=0;$j -lt $batch.Count;$j++) { if ($hashes[$j] -cne $tree[$batch[$j]]) { Fail 'Git-Archivbyteabweichung.' } }
    }
    foreach ($m in $plan.pending) {
        if ($tree['supabase/migrations/'+$m.file] -cne $m.gitBlobSha1) { Fail 'Manifest-Blobabweichung.' }
        Move-Item -LiteralPath (Join-Path $dir $m.file) -Destination (Join-Path $tail $m.file)
    }
    foreach ($asset in $plan.missingCatalogAssets) {
        $f=Join-Path $work $asset.repositoryPath
        $h=(Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($asset.repositoryPath -ceq 'KGV.Core/Templates/mitgliedsantrag/v2/field-spec.json' -and $h -ceq '3acac7618043bbcbaf028deae9d1c44050d4166c23a52f971cc346652ed7336a') {
            $s=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($f)); [IO.File]::WriteAllBytes($f,[Text.Encoding]::ASCII.GetBytes($s.Replace("`n","`r`n")))
        }
        if ((Get-Item -LiteralPath $f).Length -ne $asset.size -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() -cne $asset.sha256) { Fail 'Vorlagenintegrität abweichend.' }
    }
    $conf=Join-Path $work 'supabase/config.toml'; $s=Get-Content -LiteralPath $conf -Raw
    $s=Replace-One $s '(?m)^project_id\s*=\s*"[^"\r\n]+"\s*$' ('project_id = "'+$project+'"')
    foreach ($old in @(54320,54321,54322,54323,54324,54327,54329)) { $s=Replace-One $s ('(?m)^(port|shadow_port)\s*=\s*'+$old+'\s*$') ('${1} = '+($old+1100)) }
    $s=Replace-One $s '(?m)^inspector_port\s*=\s*8083\s*$' 'inspector_port = 18083'
    $s=Replace-One $s '(?m)(^\[db\.seed\]\s*\r?\n(?:#[^\n]*\n)*)enabled\s*=\s*true\s*$' '${1}enabled = false'
    # Funktionscode ist archiviert, wird aber nicht bereitgestellt oder gestartet.
    $s=Replace-One $s '(?m)(^\[edge_runtime\]\s*\r?\n(?:#[^\n]*\n)*)enabled\s*=\s*true\s*$' '${1}enabled = false'
    [IO.File]::WriteAllText($conf,$s,[Text.UTF8Encoding]::new($false))
    # Keine produktiven Umgebungswerte in den separaten Replay-Prozess/Stack übernehmen.
    foreach ($v in @(Get-ChildItem Env: | Where-Object {$_.Name -match '^(SUPABASE_|KGV_|GOOGLE_DRIVE_|SMTP_|smtpPassword$|PGPASSWORD$|DATABASE_URL$)'})) { [Environment]::SetEnvironmentVariable($v.Name,$null,'Process') }
    Push-Location $work; $pushed=$true; Assert-Local
    Add-Step $phase 'OK' @{baseMigrations=255;pendingMigrations=62;hashesVerified=318;templateAssetsVerified=18;uniqueLocalProject=$true}
    $phase='Lokale Basismigrationen 1 bis 255'
    $help=Sb @('start','--help') 'Start-Hilfe'
    if ($help -notmatch '--exclude') { Fail 'Ausschluss nicht benötigter Dienste fehlt.' }
    $started=$true
    $null=Sb @('start','-x','studio,logflare,vector,realtime,imgproxy,mailpit,postgres-meta,supavisor') 'Isolierter Supabase-Start'
    $dbId=(Native 'docker' @('inspect','--format','{{.Id}}',$container) 'Lokale Containeridentität').Trim()
    if ($dbId -cnotmatch '^[a-f0-9]{64}$') { Fail 'Lokale DB-Container-ID fehlt.' }
    $base=(Sql "SELECT count(*)||':'||max(version) FROM supabase_migrations.schema_migrations;" 'Lokale Basishistorie').Trim()
    if ($base -cne '255:20261121155022') { Fail 'Lokale Basishistorie abweichend.' }
    Add-Step $phase 'OK' @{count=255;last='20261121155022';realData=$false}
    $phase='Synthetischer Altbestand und Vorlagenanker'
    $out=Sql (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_SynthetischerBestand.sql') -Raw) 'Synthetische Altbestandsanlage'
    if ($out -notmatch '(?m)^AP09_SYNTHETIC_BASE_OK\r?$' -or $out -notmatch '(?m)^AP09_PHOTO_GUARD_NEGATIVE_OK\r?$' -or $out -notmatch '(?m)^AP09_PHOTO_GUARD_CONTEXT_OK\r?$') { Fail 'Synthetischer Bestands- oder Foto-Schutz-Nachweis fehlt.' }
    Add-Step 'Synthetischer Altbestand inklusive Foto-Schutz' 'OK' @{members=97;parcels=80;meters=112;appUsers=11;authUsers=12;documents=4;syntheticPhotoReferences=221;photoGuardNegativePassed=$true;serviceContextReset=$true;synthetic=$true}
    $phase='Synthetischer Vorlagenkatalog'
    $out=Sql (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_Vorlagenanker.sql') -Raw) 'Synthetische Vorlagenanker'
    if ($out -notmatch '(?m)^AP09_ANCHORS_OK$') { Fail 'Vorlagenanker fehlen.' }
    $syntheticRoleFingerprint=(Sql "SELECT md5(string_agg(concat_ws('|',user_id,mitglied_id,role,permission_grants,permission_revocations,is_protected),';' ORDER BY user_id)) FROM public.app_user;" 'Synthetische Altrollen-Prüfsumme').Trim()
    $syntheticA09=(Sql "SELECT md5(user_id::text) FROM public.app_user WHERE user_id='00000000-0000-4000-8000-000000000009'::uuid AND mitglied_id=89009 AND role='vorstand' AND NOT is_protected;" 'Synthetische A09-Bindung').Trim()
    if ($syntheticRoleFingerprint -cnotmatch '^[a-f0-9]{32}$' -or $syntheticA09 -cnotmatch '^[a-f0-9]{32}$') { Fail 'Synthetische Fingerprints fehlen.' }
    Add-Step $phase 'OK' @{catalogRows=18;activeTemplates=7;synthetic=$true}
    $phase='Lokale API-Bindung und Bucket-Kontrolle'
    $envText=Sb @('status','-o','env') 'Lokale Statuswerte im Speicher'
    $apiMatch=[regex]::Matches($envText,'(?m)^API_URL="?(http://127\.0\.0\.1:55421)"?\s*$')
    $keyMatch=[regex]::Matches($envText,'(?m)^SERVICE_ROLE_KEY="?([A-Za-z0-9_.-]+)"?\s*$')
    if ($apiMatch.Count -ne 1 -or $keyMatch.Count -ne 1) { Fail 'Lokale API-Bindung oder Schlüssel fehlt.' }
    $kong='supabase_kong_'+$project
    $mapping=Native 'docker' @('port',$kong,'8000/tcp') 'Lokale API-Portbindung'
    if ($mapping -notmatch '(?m):55421\s*$') { Fail 'Lokale API-Portbindung nicht bestätigt.' }
    $handler=[Net.Http.HttpClientHandler]::new(); $handler.AllowAutoRedirect=$false; $handler.UseProxy=$false
    $http=[Net.Http.HttpClient]::new($handler); $http.Timeout=[TimeSpan]::FromSeconds(90)
    $key=$keyMatch[0].Groups[1].Value
    $http.DefaultRequestHeaders.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$key)
    $http.DefaultRequestHeaders.Add('apikey',$key)
    $key=$null; $envText=$null; $keyMatch=$null
    $bucket=(Sql "SELECT CASE WHEN count(*)=1 AND bool_and(NOT public AND file_size_limit=20971520 AND allowed_mime_types @> ARRAY['application/pdf','application/json']::text[] AND cardinality(allowed_mime_types)=2) THEN 'AP09_BUCKET_OK' ELSE 'AP09_BUCKET_INVALID' END FROM storage.buckets WHERE id='pdf-templates';" 'Lokale Storage-Bucket-Pruefung').Trim()
    if ($bucket -cne 'AP09_BUCKET_OK') { Fail 'Lokaler Vorlagenbucket weicht vom erwarteten privaten Bucket ab.' }
    $phase='Lokale Storage-Ausgangsfixture ueber API'
    $triggerSql="SELECT coalesce(md5(string_agg(tgname||':'||tgenabled::text||':'||pg_get_triggerdef(oid),';' ORDER BY tgname)),md5('')) FROM pg_trigger WHERE tgrelid='storage.objects'::regclass AND NOT tgisinternal;"
    $triggerBefore=(Sql $triggerSql 'Lokale Storage-Trigger vor Fixture').Trim()
    if ($triggerBefore -cnotmatch '^[a-f0-9]{32}$') { Fail 'Storage-Triggerfingerprint fehlt.' }
    $expected=@($legacyAssets | ForEach-Object {[string]$_.path})
    $allowedExtra=@($plan.missingCatalogAssets.storagePath)+@('templates/wartungsvertrag/v2/template.pdf','templates/wartungsvertrag/v2/field-spec.json','templates/wartungsvertrag-verlaengerung/v2/template.pdf','templates/wartungsvertrag-verlaengerung/v2/field-spec.json')
    $fixtureQuery="SELECT CASE WHEN bucket_id='pdf-templates' AND metadata=jsonb_build_object('local_replay_fixture',true) THEN 'FIXTURE|'||name ELSE 'UNEXPECTED' END FROM storage.objects ORDER BY name;"
    $inventory=@((Sql $fixtureQuery 'Lokale Storage-Fixture-Inventur') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
    $paths=@()
    foreach ($line in $inventory) {
        if ($line -cnotmatch '^FIXTURE\|(templates/[a-z0-9-]+/v[0-9]+/(?:template\.pdf|field-spec\.json))$') { Fail 'Unerwartetes Storage-Objekt: keine Entfernung.' }
        $paths+=@($Matches[1])
    }
    if (@($paths | Select-Object -Unique).Count -ne $paths.Count) { Fail 'Storage-Fixture-Pfade nicht eindeutig.' }
    $extra=@($paths | Where-Object {$_ -cnotin $expected})
    if (@($extra | Where-Object {$_ -cnotin $allowedExtra}).Count -ne 0) { Fail 'Unbekannter Storage-Fixture-Pfad: keine Entfernung.' }
    # Nur die nachweislich lokalen Metadatenplatzhalter ausserhalb des VDB-Altbestands entfernen.
    if ($extra.Count -gt 0) {
        Assert-Local
        $script:diag=[ordered]@{operation='Lokale Storage-API Platzhalter entfernen';fixtureCount=$extra.Count}
        $req=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Delete,'http://127.0.0.1:55421/storage/v1/object/pdf-templates')
        $req.Content=[Net.Http.StringContent]::new((@{prefixes=@($extra)} | ConvertTo-Json -Compress),[Text.Encoding]::UTF8,'application/json')
        $response=$null
        try {
            $response=$http.SendAsync($req).GetAwaiter().GetResult()
            if (-not $response.IsSuccessStatusCode) { $diag['httpStatus']=[int]$response.StatusCode; Fail 'Lokale Storage-API Entfernung fehlgeschlagen.' }
        } finally { if ($null -ne $response) {$response.Dispose()}; $req.Dispose() }
    }
    $remaining=@((Sql $fixtureQuery 'Lokale Storage-Nachkontrolle nach Entfernung') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
    $remainingPaths=@()
    foreach ($line in $remaining) {
        if ($line -cnotmatch '^FIXTURE\|(templates/[a-z0-9-]+/v[0-9]+/(?:template\.pdf|field-spec\.json))$') { Fail 'Unerwarteter Storage-Eintrag nach Entfernung.' }
        $remainingPaths+=@($Matches[1])
    }
    $keep=@($paths | Where-Object {$_ -cin $expected})
    if ((($remainingPaths | Sort-Object) -join '|') -cne (($keep | Sort-Object) -join '|')) { Fail 'Lokale Storage-API Entfernung nicht unabhaengig bestaetigt.' }
    # Fehlende Altdateien sind oeffentliche Vorlagen im fixierten Git-Archiv, keine echten Mitgliedsdokumente.
    # Vor API-Upload zwingend die erwarteten VDB-SHA256/Laenge pruefen; bei Textdateien nur bytegenaue LF/CRLF-Rekonstruktion.
    $oldUploaded=0
    foreach ($asset in @($legacyAssets | Where-Object {$_.path -cnotin $remainingPaths})) {
        Assert-Local
        $path=[string]$asset.path
        $script:diag=[ordered]@{operation='Lokale fehlende Altvorlage';asset=$path}
        $file=Join-Path $work ('KGV.Core/Templates/'+$path.Substring(10))
        $data=[IO.File]::ReadAllBytes($file)
        $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data)).ToLowerInvariant()
        if ($path.EndsWith('.json') -and $hash -cne $asset.sha256) {
            $encoding=[Text.UTF8Encoding]::new($false,$true)
            $lf=$encoding.GetString($data).Replace("`r`n","`n")
            foreach ($variant in @($lf,$lf.Replace("`n","`r`n"))) {
                $candidate=$encoding.GetBytes($variant)
                if ($candidate.Length -eq [long]$asset.bytes -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($candidate)).ToLowerInvariant() -ceq $asset.sha256) { $data=$candidate; break }
            }
        }
        if ($data.Length -ne [long]$asset.bytes -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data)).ToLowerInvariant() -cne $asset.sha256) { Fail 'Fehlende Altvorlage im Git-Archiv nicht bytegleich.' }
        $mime=if ($path.EndsWith('.pdf')) {'application/pdf'} else {'application/json'}
        $req=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,('http://127.0.0.1:55421/storage/v1/object/pdf-templates/'+$path))
        $req.Content=[Net.Http.ByteArrayContent]::new($data)
        $req.Content.Headers.ContentType=[Net.Http.Headers.MediaTypeHeaderValue]::new($mime)
        $response=$null
        try {
            $response=$http.SendAsync($req).GetAwaiter().GetResult()
            if (-not $response.IsSuccessStatusCode) {$diag['httpStatus']=[int]$response.StatusCode; Fail 'Lokaler Altvorlagen-Upload fehlgeschlagen.'}
        } finally {if ($null -ne $response) {$response.Dispose()}; $req.Dispose()}
        $script:diag['operation']='Lokale Altvorlage Ruecklesepruefung'
        $back=$http.GetByteArrayAsync('http://127.0.0.1:55421/storage/v1/object/authenticated/pdf-templates/'+$path).GetAwaiter().GetResult()
        if ($back.Length -ne [long]$asset.bytes -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($back)).ToLowerInvariant() -cne $asset.sha256) { Fail 'Lokale Altvorlage Ruecklesepruefung fehlgeschlagen.' }
        $metadata=(Sql "SELECT CASE WHEN count(*)=1 AND bool_and(metadata->>'size'='$($asset.bytes)' AND metadata->>'mimetype'='$mime' AND NOT (metadata ? 'local_replay_fixture')) THEN 'OK' ELSE 'INVALID' END FROM storage.objects WHERE bucket_id='pdf-templates' AND name='$path';" 'Lokale Altvorlagen-Metadaten').Trim()
        if ($metadata -cne 'OK') { Fail 'Lokale Altvorlagen-Metadaten abweichend.' }
        $oldUploaded++
    }
    $finalPaths=@((Sql "SELECT CASE WHEN bucket_id='pdf-templates' THEN name ELSE 'UNEXPECTED' END FROM storage.objects ORDER BY name;" 'Lokale Storage-Ausgangsmenge') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
    if ($finalPaths.Count -ne 32 -or (($finalPaths | Sort-Object) -join '|') -cne (($expected | Sort-Object) -join '|') -or ($remainingPaths.Count+$oldUploaded) -ne 32) { Fail 'Lokaler Storage-Ausgangsbestand nicht exakt 32 Pfade.' }
    if ((Sql $triggerSql 'Lokale Storage-Trigger nach Fixture').Trim() -cne $triggerBefore) { Fail 'Storage-Trigger unerwartet geaendert.' }
    Add-Step $phase 'OK' @{expectedPaths=32;removedLocalFixtures=$extra.Count;retainedMetadataOnly=$remainingPaths.Count;oldAssetsUploadedAndVerified=$oldUploaded;storageTriggersUnchanged=$true;noStorageSqlWrites=$true;localOnly=$true}
    $phase='Lokale Vorlagendateien vor Migrationsstart'
    $uploaded=0; $replacedFixtures=0; $newAssets=0
    foreach ($asset in $plan.missingCatalogAssets) {
        Assert-Local
        if ($asset.storagePath -cnotmatch '^templates/[a-z0-9-]+/v[0-9]+/(template\.pdf|field-spec\.json)$') { Fail 'Storage-Pfad ungültig.' }
        # Historische Frischaufbau-Migration 20261017124000 erzeugt reine Metadaten-Platzhalter.
        # Nur exakt markierte Platzhalter im eigenen lokalen Stack duerfen ersetzt werden.
        $path=[string]$asset.storagePath
        $existing=(Sql "SELECT CASE WHEN count(*)=0 THEN 'ABSENT' WHEN count(*)=1 AND bool_and(metadata=jsonb_build_object('local_replay_fixture',true)) THEN 'FIXTURE' ELSE 'UNEXPECTED' END FROM storage.objects WHERE bucket_id='pdf-templates' AND name='$path';" 'Lokaler Storage-Platzhalterstatus').Trim()
        $script:diag=[ordered]@{operation='Lokaler Vorlagen-Upload';asset=$path;existingState=$existing;uploadedBefore=$uploaded}
        if ($existing -cne 'ABSENT') { Fail 'Unerwartetes bestehendes Objekt: kein Ueberschreiben.' }
        $f=Join-Path $work $asset.repositoryPath
        $url='http://127.0.0.1:55421/storage/v1/object/pdf-templates/'+$asset.storagePath
        $data=[IO.File]::ReadAllBytes($f)
        $body=[Net.Http.ByteArrayContent]::new($data)
        $mime=if ($asset.storagePath.EndsWith('.pdf')) {'application/pdf'} else {'application/json'}
        $body.Headers.ContentType=[Net.Http.Headers.MediaTypeHeaderValue]::new($mime)
        $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,$url)
        $request.Content=$body
        $res=$null
        try {
            $res=$http.SendAsync($request).GetAwaiter().GetResult()
            if (-not $res.IsSuccessStatusCode) {
                $diag['httpStatus']=[int]$res.StatusCode
                $diag['storageErrorCategory']='OTHER'
                # Niemals den Antwortbody, Header, Token oder beliebige Fehlermeldungen ausgeben.
                $raw=$res.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                $categories=[ordered]@{
                    DUPLICATE='ResourceAlreadyExists|KeyAlreadyExists|Duplicate|already exists'
                    BUCKET='NoSuchBucket|Bucket not found|bucket does not exist'
                    MIME='InvalidMimeType|mime type|mimetype'
                    SIZE='EntityTooLarge|Payload too large|file size limit'
                    AUTH='InvalidJWT|AccessDenied|Unauthorized|row-level security|permission denied'
                    INVALID_REQUEST='InvalidRequest|InvalidKey|MissingContentLength|MissingParameter'
                    DATABASE='DatabaseError|DatabaseTimeout'
                    INTERNAL='InternalError|Internal Server Error'
                }
                foreach ($category in $categories.Keys) {
                    if ($raw -match $categories[$category]) { $diag['storageErrorCategory']=$category; break }
                }
                $raw=$null
                Fail 'Lokaler Vorlagen-Upload fehlgeschlagen.'
            }
        } finally {
            if ($null -ne $res) { $res.Dispose() }
            $request.Dispose()
        }
        $script:diag['operation']='Lokale Storage-Ruecklesepruefung'
        $back=$http.GetByteArrayAsync('http://127.0.0.1:55421/storage/v1/object/authenticated/pdf-templates/'+$asset.storagePath).GetAwaiter().GetResult()
        if ($back.Length -ne $asset.size -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($back)).ToLowerInvariant() -cne $asset.sha256) { Fail 'Lokale Storage-Rückleseprüfung fehlgeschlagen.' }
        $meta=(Sql "SELECT CASE WHEN count(*)=1 AND bool_and(metadata->>'size'='$($asset.size)' AND metadata->>'mimetype'='$mime' AND NOT (metadata ? 'local_replay_fixture')) THEN 'AP09_META_OK' ELSE 'AP09_META_INVALID' END FROM storage.objects WHERE bucket_id='pdf-templates' AND name='$path';" 'Lokale Storage-Metadatenkontrolle').Trim()
        $script:diag['asset']=$path
        if ($meta -cne 'AP09_META_OK') { Fail 'Lokale Storage-Metadaten stimmen nicht.' }
        if ($existing -ceq 'FIXTURE') { $replacedFixtures++ } else { $newAssets++ }
        $uploaded++
    }
    if ($uploaded -ne 18 -or $newAssets -ne 18 -or $replacedFixtures -ne 0) { Fail 'Lokaler Uploadbestand unvollstaendig oder Altbestand ueberlappt.' }
    $allExpected=@($expected)+@($plan.missingCatalogAssets.storagePath)
    $allActual=@((Sql "SELECT CASE WHEN bucket_id='pdf-templates' THEN name ELSE 'UNEXPECTED' END FROM storage.objects ORDER BY name;" 'Lokale Storage-Zielmenge vor Replay') -split "`n" | ForEach-Object {$_.Trim()} | Where-Object {$_})
    if ($allActual.Count -ne 50 -or (($allActual | Sort-Object) -join '|') -cne (($allExpected | Sort-Object) -join '|')) { Fail 'Lokaler Storage-Zielbestand nicht exakt 50 Pfade.' }
    Add-Step $phase 'OK' @{uploaded=$uploaded;downloadVerified=$uploaded;metadataVerified=$uploaded;localOnly=$true;replacedLocalFixtures=$replacedFixtures;newObjects=$newAssets}
    $phase='Replay der 62 ausstehenden Migrationen'
    foreach ($m in $plan.pending) { Move-Item -LiteralPath (Join-Path $tail $m.file) -Destination (Join-Path $dir $m.file) }
    $help=Sb @('migration','up','--help') 'Migration-up-Hilfe'
    if ($help -notmatch '--local') { Fail 'Expliziter lokaler Migrationsmodus fehlt.' }
    $null=Sb @('migration','up','--local') 'Nur lokales Replay der 62 Migrationen'
    $history=(Sql "SELECT count(*)||':'||max(version) FROM supabase_migrations.schema_migrations;" 'Lokale Zielhistorie').Trim()
    if ($history -cne '317:20261201171512') { Fail 'Lokale Zielhistorie abweichend.' }
    Add-Step $phase 'OK' @{pendingApplied=62;total=317;last='20261201171512'}
    $phase='Nachkontrolle des synthetischen Bestands'
    $out=Sql (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_ReplayNachkontrolle.sql') -Raw) 'Daten- und Rechtekontrolle'
    if ($out -notmatch '(?m)^AP09_REPLAY_COUNTS_OK$') { Fail 'Replay-Nachkontrolle nicht bestanden.' }
    $rights=@([regex]::Matches($out,'(?m)^AP09RIGHT_(A\d{2})_([a-z_]+)_(\d+)_(\d+)$') | ForEach-Object {@{account=$_.Groups[1].Value;role=$_.Groups[2].Value;rightRows=[int]$_.Groups[3].Value;allowed=[int]$_.Groups[4].Value}})
    if ($rights.Count -ne 11 -or @($rights | Where-Object {$_.rightRows -ne 55}).Count -ne 0) { Fail 'Rechtekatalog-Nachkontrolle unvollständig.' }
    $codeRows=@([regex]::Matches($out,'(?m)^AP09CODES_(A\d{2})\|([a-z0-9_.,]*)\r?$'))
    if ($codeRows.Count -ne 11) { Fail 'Rechtecodes-Nachkontrolle unvollständig.' }
    foreach ($r in $rights) {
        $row=@($codeRows | Where-Object {$_.Groups[1].Value -ceq $r.account})
        if ($row.Count -ne 1) { Fail 'Rechtecodes nicht eindeutig.' }
        $codes=@($row[0].Groups[2].Value -split ',' | Where-Object {$_})
        if ($codes.Count -ne $r.allowed -or @($codes | Select-Object -Unique).Count -ne $codes.Count) { Fail 'Rechtecode-Anzahl abweichend.' }
        $r['allowedCodes']=$codes
    }
    Add-Step $phase 'OK' @{roles=$rights;countsPreserved=$true;legacyMasksPreserved=$true;protectedAdminPreserved=$true;v6StillStaged=$true;realDataRestored=$false}
    $phase='Lokale Abschluss-SQL-Transaktion'
    $sqlText=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_AbschlussSQL_GESPERRT.sql') -Raw
    if ([regex]::Matches($sqlText,'ad25fb3672904b38c756227817a2bca6').Count -ne 1 -or [regex]::Matches($sqlText,'21b07f13871439e1048a226f1e1a3fd6').Count -ne 2) { Fail 'Abschluss-SQL Identitätsanker nicht eindeutig.' }
    # Nur die zwei produktiven Identitäts-Fingerprints durch synthetische Anker ersetzen.
    $testSql=$sqlText.Replace('ad25fb3672904b38c756227817a2bca6',$syntheticRoleFingerprint).Replace('21b07f13871439e1048a226f1e1a3fd6',$syntheticA09)
    $stateSql="SELECT md5(string_agg(h,',' ORDER BY h)) FROM (SELECT md5(to_jsonb(t)::text) h FROM public.app_user_hauptrolle t UNION ALL SELECT md5(to_jsonb(t)::text) FROM public.berechtigungs_audit t UNION ALL SELECT md5(to_jsonb(t)::text) FROM public.pdf_template_catalog t) x;"
    $beforeFailure=(Sql $stateSql 'Lokaler Zustand vor erzwungenem Transaktionsfehler').Trim()
    $guard='(SELECT count(*) FROM public.pdf_template_catalog)<>27'
    if ([regex]::Matches($testSql,[regex]::Escape($guard)).Count -ne 1) { Fail 'Rollback-Prüfanker fehlt.' }
    $badFinal=$testSql.Replace($guard,'(SELECT count(*) FROM public.pdf_template_catalog)<>28')
    $rollbackObserved=$false
    try { $null=Sql $badFinal 'Lokale Abschluss-SQL-Negativprobe' } catch {
        if ($diag['exitCode'] -eq 3 -and $diag.Contains('sqlErrorSummary') -and $diag['sqlErrorSummary'] -eq 'AP09 Zielkatalog abweichend') { $rollbackObserved=$true } else { throw }
    }
    if (-not $rollbackObserved -or $beforeFailure -cnotmatch '^[a-f0-9]{32}$' -or (Sql $stateSql 'Lokaler Zustand nach erzwungenem Transaktionsfehler').Trim() -cne $beforeFailure) { Fail 'Rollback nach später Zielprüfung nicht nachgewiesen.' }
    Add-Step 'Rollback nach erzwungenem Fehler im Abschluss' 'OK' @{lateFailureRejected=$true;unchangedRoleCatalogAudit=$true;onlyLocal=$true}
    $out=Sql $testSql 'Lokale Abschluss-SQL-Transaktion'
    if ($out -notmatch '(?m)^AP09POST_OK$') { Fail 'Abschluss-SQL nicht bestätigt.' }
    $targetSql=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AP09_Zielkontrolle.sql') -Raw
    $out=Sql $targetSql 'Unabhängige lokale Zielkontrolle'
    if ($out -notmatch '(?m)^AP09FINAL_OK_END$') { Fail 'Unabhängige lokale Zielkontrolle fehlgeschlagen.' }
    Add-Step $phase 'OK' @{identityAnchorsSynthetic=$true;roleA09='bauausschuss';historicalCatalogAdded=5;catalog=27;storageMetadata=50;activeTemplates=7;v6Active=$true;targetSqlUnchanged=$true;oldStorageBytesSimulated=$true}
    $phase='Wiederholung der Abschluss-SQL-Transaktion'
    $stateSql="SELECT md5(string_agg(h,',' ORDER BY h)) FROM (SELECT md5(to_jsonb(t)::text) h FROM public.app_user_hauptrolle t UNION ALL SELECT md5(to_jsonb(t)::text) FROM public.berechtigungs_audit t UNION ALL SELECT md5(to_jsonb(t)::text) FROM public.pdf_template_catalog t) x;"
    $before=(Sql $stateSql 'Lokaler Zustand vor Retry').Trim()
    $out=Sql $testSql 'Lokale Abschluss-SQL-Transaktion'
    $after=(Sql $stateSql 'Lokaler Zustand nach Retry').Trim()
    if ($out -notmatch '(?m)^AP09POST_OK$' -or $before -cnotmatch '^[a-f0-9]{32}$' -or $after -cne $before) { Fail 'Wiederholung nicht idempotent.' }
    Add-Step $phase 'OK' @{unchangedRoleCatalogAudit=$true}
    $phase='Negativtest und Transaktionsschutz'
    $invalid=$testSql.Replace($syntheticA09,'00000000000000000000000000000000')
    if ($invalid -ceq $testSql) { Fail 'Negativtestanker fehlt.' }
    $rejected=$false
    try { $null=Sql $invalid 'Lokale Abschluss-SQL-Negativprobe' } catch { if ($diag['exitCode'] -eq 3) { $rejected=$true } else { throw } }
    if (-not $rejected -or (Sql $stateSql 'Lokaler Zustand nach Negativprobe').Trim() -cne $before) { Fail 'Negativprobe oder Transaktionsschutz fehlgeschlagen.' }
    Add-Step $phase 'OK' @{wrongIdentityRejected=$true;unchangedRoleCatalogAudit=$true;onlyLocal=$true}
} catch {
    $failed=$true
    Add-Step $phase 'FEHLER' @{errorType=$_.Exception.GetType().Name;scriptLine=$_.InvocationInfo.ScriptLineNumber;diagnostic=$diag}
} finally {
    if ($null -ne $http) {$http.Dispose()}
    if ($started -and $pushed) {
        try {
            if ($null -ne $dbId) {
                try { $h=(Sql "SELECT count(*)||':'||coalesce(max(version),'') FROM supabase_migrations.schema_migrations;" 'Lokaler letzter Stand').Trim(); if ($h -match '^\d+:\d{14}$') {Add-Step 'Letzter lokaler Migrationsstand' 'INFO' @{history=$h}} } catch { }
            }
            $null=Sb @('stop','--no-backup') 'Ausschließlich neuen lokalen Stack beenden'
            $remaining=Native 'docker' @('ps','-a','--format','{{.Names}}') 'Container-Nachkontrolle'
            if ($remaining -match [regex]::Escape($project)) { Fail 'Lokale Replay-Container verbleiben.' }
            Add-Step 'Lokale Bereinigung' 'OK' @{onlyOwnProject=$true}
        } catch { $failed=$true; $cleanupOk=$false; Add-Step 'Lokale Bereinigung' 'FEHLER' @{project=$project;errorType=$_.Exception.GetType().Name;diagnostic=$diag} }
    }
    if ($pushed) {Pop-Location}
    if ($cleanupOk -and $null -ne $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {try {Remove-Item -LiteralPath $stage -Recurse -Force} catch {$failed=$true;Add-Step 'Replay-Arbeitsordner' 'FEHLER' @{}}}
    if (-not $cleanupOk) {Write-Host "Isolierter Replay-Arbeitsordner zur gezielten Bereinigung: $work"}
    $report.status=if ($failed) {'REPLAY_MIT_ABWEICHUNGEN'} else {'ABSCHLUSS_SQL_LOKAL_OK_ECHTER_RESTORE_OFFEN'}
    $report.finishedUtc=[DateTime]::UtcNow.ToString('o')
    $report | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}
if ($failed) {exit 1}
exit 0

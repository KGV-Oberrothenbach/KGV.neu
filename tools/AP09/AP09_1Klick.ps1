[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResultPath,
    [ValidateSet('Pruefung','Migration')][string]$Mode='Pruefung',
    [switch]$RequestMissing,
    [string]$RepositoryPath=$env:KGV_AP09_SOURCE_REPO
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference=$false
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Text.UTF8Encoding]::new($false)
$repo=$RepositoryPath
if ([string]::IsNullOrWhiteSpace($repo)) { $repo='C:\Programmieren\KGV\KGV.neu' }
$repo=[IO.Path]::GetFullPath($repo)
$oldSourceRepo=$env:KGV_AP09_SOURCE_REPO
$env:KGV_AP09_SOURCE_REPO=$repo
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
# Persistent DPAPI recovery state; not removed with temporary runner files.
$maintenanceStatePath=$null; $maintenanceRunFolder=$null; $maintenanceCheckNumber=0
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
function Invoke-MaintenanceController([ValidateSet('Aktivieren','Pruefen','Deaktivieren')][string]$ControllerMode,[string]$Challenge='', [int]$History=255,[int]$UsedAssets=0,[string]$TargetDigest='') {
    Verify-Gate; Assert-Target
    if ([string]::IsNullOrWhiteSpace($maintenanceStatePath) -or [string]::IsNullOrWhiteSpace($maintenanceRunFolder)) { Stop-Run 'Persistenter Wartungszustand fehlt.' }
    $controller=Join-Path $PSScriptRoot 'AP09_Wartungssteuerung.ps1'
    $planFile=Join-Path $PSScriptRoot 'AP09_Komponentenplan.json'
    $script:maintenanceCheckNumber++
    $out=Join-Path $maintenanceRunFolder ('controller-'+$maintenanceCheckNumber+'-'+$ControllerMode+'.json')
    if (Test-Path -LiteralPath $out) { Stop-Run 'Wartungsbericht existiert bereits.' }
    $arg=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$controller,'-Mode',$ControllerMode,'-ProjectRef',$prod,'-RunId',$runId,'-ExpectedHistory',[string]$History,'-ExpectedUsedAssets',[string]$UsedAssets,'-ResultPath',$out,'-StatePath',$maintenanceStatePath,'-RepositoryPath',$work,'-PlanPath',$planFile)
    if ($ControllerMode -cne 'Pruefen') { $arg+=@('-ApprovalChallenge',$Challenge); Start-Write }
    if ($ControllerMode -ceq 'Deaktivieren') { $arg+=@('-ConfirmEdgeTargetRestored','-TargetEdgeDigest',$TargetDigest) }
    & pwsh @arg | Out-Null
    $code=$LASTEXITCODE
    if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { Stop-Run 'Wartungsbericht fehlt; Zustand separat feststellen.' }
    $child=Get-Content -LiteralPath $out -Raw | ConvertFrom-Json -AsHashtable
    $expected=switch($ControllerMode){'Aktivieren'{'WARTUNG_AKTIVIERT_UND_VERIFIZIERT'} 'Pruefen'{'WARTUNG_WEITERHIN_AKTIV'} 'Deaktivieren'{'WARTUNG_KONTROLLIERT_BEENDET'}}
    if ($code -ne 0 -or $child['purpose'] -cne 'AP09_SIMPLIFIED_MAINTENANCE' -or $child['target'] -cne $prod -or $child['runId'] -cne $runId -or $child['mode'] -cne $ControllerMode -or $child['status'] -cne $expected -or $child['maintenanceActive'] -ne ($ControllerMode -cne 'Deaktivieren') -or -not (Test-Path -LiteralPath $maintenanceStatePath -PathType Leaf)) { Stop-Run 'Wartungscontroller nicht erfolgreich; Zustand und verschluesselte Recovery-Datei erhalten.' }
    $report.maintenanceMustRemainClosed=$true
    if ($ControllerMode -cne 'Pruefen') { $report.writesToProduction=$true }
    Step ('Wartungscontroller '+$ControllerMode) 'OK' @{runId=$runId;target=$prod;controllerSha256=(Get-FileHash -LiteralPath $controller -Algorithm SHA256).Hash.ToLowerInvariant();resultPath=$out;verified=$true}
}
function Assert-DataApi([bool]$Enabled) {
    Assert-Target
    $status=0
    foreach($attempt in 1..10) {
        $res=$http.GetAsync(('https://'+$prod+'.supabase.co/rest/v1/app_user?select=*&limit=0')).GetAwaiter().GetResult()
        try {$status=[int]$res.StatusCode} finally {$res.Dispose()}
        if (($Enabled -and $status -eq 200) -or (-not $Enabled -and $status -in @(404,503))) { break }
        Start-Sleep -Seconds 2
    }
    if (($Enabled -and $status -ne 200) -or (-not $Enabled -and $status -notin @(404,503))) { Stop-Run 'Data API nicht im erwarteten Zustand. Dashboard pruefen.' }
    Step 'Data API Rueckleseprobe' 'OK' @{enabledExpected=$Enabled;httpStatus=$status;probeOnly=$true}
}
function Schema-Fingerprint {
    Marker (Query (Join-Path $PSScriptRoot 'AP09_SchemaFingerprint.sql') 'Lesender Schema-Fingerprint') 'AP09SCHEMA_[a-f0-9]{32}_END'
}
function Assert-PlatformConfigOriginal {
    # Compare all readable original fields, including Google and before_user_created.
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $tf=Join-Path $env:LOCALAPPDATA 'KGV/TestSecrets/supabase-management.secret'
    if (-not (Test-Path -LiteralPath $tf -PathType Leaf)) { Stop-Run 'Vorhandene Management-Lesedatei fehlt.' }
    $token=(Get-Content -LiteralPath $tf -Raw).Trim() | ConvertTo-SecureString
    try {
        foreach($entry in @(@{uri='config/auth';name='AuthKonfiguration.json'},@{uri='postgrest';name='DataAPIKonfiguration.json'},@{uri='config/storage';name='StorageKonfiguration.json'})) {
            $from=Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalComponents_'+$runId+'/encrypted/'+$entry.name+'.dpapi')
            $plain=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($from),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
            try {
                $original=[Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -AsHashtable
                $actual=Invoke-RestMethod -Uri ('https://api.supabase.com/v1/projects/'+$prod+'/'+$entry.uri) -Method GET -Authentication Bearer -Token $token -TimeoutSec 60
                $actual=(ConvertTo-Json -InputObject $actual -Depth 100 -Compress) | ConvertFrom-Json -AsHashtable
                if ((Canonical-Config $original) -cne (Canonical-Config $actual)) { Stop-Run 'Urspruengliche Plattformkonfiguration wurde nicht exakt wiederhergestellt.' }
            } finally { [Array]::Clear($plain,0,$plain.Length) }
        }
    } finally { $token.Dispose() }
    Step 'Urspruengliche Plattformkonfiguration' 'OK' @{auth=$true;dataApi=$true;storage=$true;secretValuesNotReported=$true}
}
function Canonical-Config($Value) {
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [Collections.IDictionary]) {
        return ('{'+(@($Value.Keys | Sort-Object -CaseSensitive | ForEach-Object { (ConvertTo-Json -InputObject ([string]$_) -Compress)+':'+(Canonical-Config $Value[$_]) }) -join ',')+'}')
    }
    if ($Value -is [Collections.IEnumerable] -and $Value -isnot [string]) {return ('['+(@($Value | ForEach-Object {Canonical-Config $_}) -join ',')+']')}
    return (ConvertTo-Json -InputObject $Value -Compress -Depth 100)
}
function Assert-OriginalEdgeInventory {
    $rows=@(Read-FunctionInventory)
    if ($rows.Count -ne 13) { Stop-Run 'Edge-Ausgangsbestand abweichend.' }
    foreach ($e in $plan.edgeFunctions) {
        $row=@($rows | Where-Object {$_['slug'] -ceq $e.slug})
        if ($row.Count -ne 1 -or [int]$row[0]['version'] -ne $e.vdbVersion -or -not $row[0].Contains('verify_jwt') -or [bool]$row[0]['verify_jwt'] -ne $e.verifyJwt) { Stop-Run 'Edge-Ausgangsinventar nicht vollstaendig verifiziert.' }
    }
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
function Read-AssetCapability([string]$StateFile,[string]$Path) {
    if ([string]::IsNullOrWhiteSpace($StateFile) -or -not (Test-Path -LiteralPath $StateFile -PathType Leaf)) { Stop-Run 'Laufgebundener Wartungszustand fehlt.' }
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $plain=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($StateFile),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
    try {
        $state=[Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -AsHashtable
        if ([int]$state['schemaVersion'] -ne 2 -or $state['target'] -cne $prod -or $state['runId'] -cne $runId -or [int]$state['expectedHistory'] -ne 255) { Stop-Run 'Wartungszustand passt nicht zum Uploadlauf.' }
        $caps=$state['assetCapabilities']
        if ($null -eq $caps -or $caps.Count -ne 18) { Stop-Run 'Storage-Autorisierungsbestand fehlt.' }
        $cap=[string]$caps[$Path]
        if ($cap -cnotmatch '^[0-9a-f]{64}$') { Stop-Run 'Storage-Autorisierung fehlt.' }
        return $cap
    } finally { [Array]::Clear($plain,0,$plain.Length) }
}
function Upload-Asset($Asset,[string]$Capability) {
    if ($Capability -cnotmatch '^[0-9a-f]{64}$') { Stop-Run 'Laufgebundene Storage-Autorisierung fehlt.' }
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
    $req.Headers.Add('x-kgv-ap09-capability',$Capability)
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
    if ($Mode -ceq 'Migration') {
        Verify-Gate
        # Static gate and AP09_Freigabe.json remain locked in this candidate.
        # Do not toggle them without independent review of the final package/test evidence.
    }
    Step $phase 'OK' @{packageVerified=$true;parserVerified=$true;productionWriteGateLocked=(-not $releaseEnabled);mode=$Mode}
    $phase='Fixierter Git-Stand und CLI'
    if ((Sb @('--version') 'CLI-Version') -notmatch '(?m)^\s*2\.121\.0\s*$') { Stop-Run 'CLI-Version abweichend.' }
    $null=Native 'git' @('-C',$repo,'merge-base','--is-ancestor',$commit,'HEAD') 'Fixierten Git-Quellcommit bestaetigen'
    if ((Native 'git' @('-C',$repo,'remote','get-url','origin') 'Git-Origin').Trim() -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)KGV-Oberrothenbach/KGV\.neu(?:\.git)?/?$') { Stop-Run 'Falsches Git-Repository.' }
    if ((Native 'git' @('-C',$repo,'ls-remote','--exit-code','origin','refs/heads/main') 'GitHub-HEAD').Trim() -notmatch ('^'+$commit+'\s+refs/heads/main$')) { Stop-Run 'GitHub-main abweichend.' }
    Step $phase 'OK' @{fixedSourceArchive=$true;cli='2.121.0'}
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
        $report.status='KANDIDAT_VORPRUEFUNG_OK_PRODUKTIV_GESPERRT'
        $report.blockers.Add('Technischer Freigabestatus wird separat nach dem finalen Demo-Nachweis bewertet.')
    } else {
        # Die folgenden Phasen sind ausschließlich für eine spätere separat freigegebene Auslieferung vorbereitet.
        Verify-Gate
        $phase='Originale Plattform- und Edge-Sicherung vor Wartung'
        Assert-Baseline; Assert-History 255; Assert-OriginalEdgeInventory
        $args2=@('-Mode','Frisch','-RunId',$runId)
        if ($RequestMissing) {$args2+=@('-RequestMissing')}
        $components=Run-Child 'AP09_Komponenten.ps1' $args2 'components.json'
        Step 'Originalkomponentensicherung' $(if ($components.exitCode -eq 0) {'OK'} else {'FEHLER'}) $components
        if ($components.exitCode -ne 0 -or $components.report['status'] -cne 'KOMPONENTENPROBE_OK_RESTORE_OFFEN') { Stop-Run 'Frische Komponentensicherung nicht vollständig.' }
        $edgeRows=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeRollback.tsv') -Delimiter "`t")
        $componentNames=@($edgeRows | ForEach-Object {'edge/'+$_.slug+'/'+$_.file})+@('EdgeRollbackKonfiguration.json','DriveReferenzen.json','DriveManuell.json','AuthKonfiguration.json','DataAPIKonfiguration.json','StorageKonfiguration.json')
        $componentCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalComponents_'+$runId)) 'AP09_FRESH_COMPONENTS' $componentNames
        Assert-Baseline; Assert-History 255; Assert-OriginalEdgeInventory
        $phase='Sauberes Schema vor Wartung sichern'
        $schemaBefore=Schema-Fingerprint
        $schemaBackup=Run-Child 'AP09_FinaleSicherung.ps1' @('-Mode','Schema','-RunId',$runId) 'schema.json'
        if ($schemaBackup.exitCode -ne 0 -or $schemaBackup.report['status'] -cne 'SAUBERES_SCHEMA_GESICHERT' -or (Schema-Fingerprint) -cne $schemaBefore) { Stop-Run 'Saubere Schema-Sicherung nicht vollstaendig oder Schema veraendert.' }
        $schemaNames=@('01-public-schema.sql','03-auth-schema.sql','05-storage-schema.sql','07-roles.sql','08-history-schema.sql','10-combined-schema.sql')
        $schemaCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_SchemaBackup_'+$runId)) 'AP09_CLEAN_SCHEMA' $schemaNames
        Step $phase 'OK' @{files=$schemaCount;runId=$runId;noTemporaryTriggers=$true}
        $phase='Technische Wartungsaktivierung'
        if((Read-Host 'Kompatible Web-/MAUI-Auslieferung liegt fuer spaetere Bereitstellung vor; Nutzer informiert und externe Schreiber pausiert? Exakt: WARTUNG BEREIT') -cne 'WARTUNG BEREIT'){Stop-Run 'Wartungsfenster oder Zielclient noch nicht vorbereitet.'}
        Write-Host 'Grenzen: SQL-Restore-Probe bestanden; Storage-Restore und komplette Plattform-/Secret-Wiederherstellung nicht praktisch nachgewiesen. Drive-ID-Zuordnung manuell; Drive-Originale separat aufbewahren. Alte App-Versionen werden nach Wiederöffnung nicht serverseitig anhand Versionsnummer blockiert.' -ForegroundColor Yellow
        if((Read-Host 'Diese verbleibenden Grenzen verstanden und fuer diesen Lauf akzeptiert? Exakt: AP09 RESTGRENZEN AKZEPTIERT') -cne 'AP09 RESTGRENZEN AKZEPTIERT'){Stop-Run 'Restgrenzen nicht ausdruecklich akzeptiert.'}
        $maintenanceRunFolder=Join-Path $env:LOCALAPPDATA ('KGV/AP09/Runs/'+$runId)
        if (Test-Path -LiteralPath $maintenanceRunFolder) { Stop-Run 'Laufordner existiert bereits.' }
        New-Item -ItemType Directory -Path $maintenanceRunFolder | Out-Null
        $maintenanceStatePath=Join-Path $maintenanceRunFolder 'maintenance-state.dpapi'
        $report['maintenanceStatePath']=$maintenanceStatePath; Save-Report
        $challenge='AP09-MAINTENANCE-'+$prod+'-'+$runId
        if ((Read-Host ('Separate ausdrueckliche Wartungsfreigabe: '+$challenge)) -cne $challenge) { Stop-Run 'Wartungsaktivierung nicht freigegeben.' }
        $http=Get-StorageClient
        Assert-DataApi $true
        Start-Write
        Write-Host ('Im Supabase-Dashboard der VDB Data API ausschalten: https://supabase.com/dashboard/project/'+$prod+'/integrations/data_api/overview') -ForegroundColor Cyan
        if ((Read-Host 'Data API ausschliesslich fuer diese VDB deaktiviert? Exakt: DATA API AUS') -cne 'DATA API AUS') { Stop-Run 'Data API Abschaltung nicht bestaetigt.' }
        Assert-DataApi $false
        Invoke-MaintenanceController 'Aktivieren' $challenge
        Invoke-MaintenanceController 'Pruefen'
        if ((Schema-Fingerprint) -cne $schemaBefore) { Stop-Run 'Originalschema seit sauberer Schema-Sicherung veraendert.' }
        Assert-Baseline; Assert-History 255
        $quietBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe vor Sicherung') 'AP09QUIET_[a-f0-9]{32}_END'
        $dataBefore=Marker (Query (Join-Path $PSScriptRoot 'AP09_Bestandsschutz.sql') 'Bestandsschutz vor Sicherung') 'AP09DATA_[a-f0-9]{32}_END'
        Step $phase 'OK' @{technicalControllerVerified=$true;originalComponentsVerified=$componentCount;runId=$runId}
        $phase='Frische vollständige Sicherung'
        $backup=Run-Child 'AP09_FinaleSicherung.ps1' @('-Mode','Frisch','-RunId',$runId) 'db-storage.json'
        Step 'Frische DB-/Storage-Sicherung' $(if ($backup.exitCode -eq 0) {'OK'} else {'FEHLER'}) $backup
        if ($backup.exitCode -ne 0 -or $backup.report['status'] -cne 'FRISCHE_DB_STORAGE_SICHERUNG_OK') { Stop-Run 'Frische DB-/Storage-Sicherung nicht vollständig.' }
        Invoke-MaintenanceController 'Pruefen'
        $oldStorage=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_Storage.tsv') -Delimiter "`t")
        $dbNames=@('01-public-schema.sql','02-public-data.sql','03-auth-schema.sql','04-auth-data.sql','05-storage-schema.sql','06-storage-data.sql','07-roles.sql','08-history-schema.sql','09-history-data.sql','10-combined-schema.sql','11-combined-data.sql')+@($oldStorage | ForEach-Object {'pdf-templates/'+$_.path})
        $dbCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalBackup_'+$runId)) 'AP09_FRESH_DB_STORAGE' $dbNames
        $componentCount=Verify-Backup (Join-Path $env:LOCALAPPDATA ('KGV_AP09_FinalComponents_'+$runId)) 'AP09_FRESH_COMPONENTS' $componentNames
        $recovery=Run-Child 'AP09_Recoverykopie.ps1' @('-Mode','Frisch','-RunId',$runId) 'recovery.json'
        Step 'Frische portable Recovery-Kopie' $(if ($recovery.exitCode -eq 0) {'OK'} else {'FEHLER'}) $recovery
        if ($recovery.exitCode -ne 0 -or $recovery.report['status'] -cne 'PORTABLE_RECOVERY_KOPIE_OK' -or $recovery.report['runId'] -cne $runId -or $recovery.report['files'] -ne 75 -or $recovery.report['archiveVerified'] -ne $true -or $recovery.report['separatePhysicalDisk'] -ne $true) { Stop-Run 'Frische unabhängige Recovery-Kopie fehlt.' }
        if ((Schema-Fingerprint) -cne $schemaBefore) { Stop-Run 'Schema waehrend Datensicherung veraendert.' }
        Assert-DataApi $false
        $quietAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe nach Sicherung') 'AP09QUIET_[a-f0-9]{32}_END'
        if ($quietAfter -cne $quietBefore) { Stop-Run 'Bestand während Sicherung verändert. Neue Freigabe und konsistente Sicherung nötig.' }
        Step $phase 'OK' @{databaseAndStorageFiles=$dbCount;componentFiles=$componentCount;automatedFilesVerified=$true;driveOperatorConfirmed=$true;driveBytesAutomaticallyVerified=$false;runId=$runId;recoveryTestGateRequired=$true}
        $phase='Letzte Ausführungsfreigabe'
        Invoke-MaintenanceController 'Pruefen'
        Assert-Baseline; Assert-History 255; $null=Dry-Run
        $required='MIGRATION '+$prod+' 255 AUF 317 '+$runId
        if ((Read-Host ('Nur bei ausdrücklicher Ausführungsfreigabe exakt eingeben: '+$required)) -cne $required) { Stop-Run 'Ausführungsfreigabe nicht erteilt.' }
        Verify-Gate
        $quietAfter=Marker (Query (Join-Path $PSScriptRoot 'AP09_Schreibruhe.sql') 'Schreibruhe unmittelbar vor Migration') 'AP09QUIET_[a-f0-9]{32}_END'
        if ($quietAfter -cne $quietBefore) { Stop-Run 'Bestand seit Sicherung verändert.' }
        Invoke-MaintenanceController 'Pruefen'
        $help=Sb @('functions','deploy','--help') 'Edge-Deploy-Hilfe'
        foreach ($flag in @('--project-ref','--no-verify-jwt','--use-api')) { if ($help -notmatch [regex]::Escape($flag)) { Stop-Run 'Erforderlicher Edge-Deploy-Parameter fehlt.' } }
        # Exakter Zielbestand der vorhandenen Storage-Metadaten wird vor Upload geprüft.
        $marker=Marker (Query (Join-Path $PSScriptRoot 'AP09_StorageVorpruefung.sql') 'Ausschließlich SELECT: Storage-Vorprüfung') 'AP09STORE_(OK|FAIL)_END'
        if ($marker -cne 'AP09STORE_OK_END') { Stop-Run 'Storage-Zielbestand abweichend.' }
        Step $phase 'OK' @{explicitApproval=$true;history=255;pending=62}
        $phase='18 Vorlagendateien vor SQL-Migration'
        Assert-DataApi $false
        foreach ($asset in $plan.missingCatalogAssets) {
            $assetCapability=Read-AssetCapability $maintenanceStatePath ([string]$asset.storagePath)
            try { Upload-Asset $asset $assetCapability } finally { $assetCapability=$null }
            Step 'Vorlagenobjekt übertragen und rückgelesen' 'OK' @{asset=$asset.storagePath}
        }
        $phase='62 SQL-Migrationen'
        Assert-History 255; $null=Dry-Run; Invoke-MaintenanceController 'Pruefen' '' 255 18
        Assert-DataApi $false
        Start-Write
        $null=Sb @('db','push','--linked','--yes') 'Freigegebene 62 Migrationen ueber normalen CLI-Zugang'
        $report.writesToProduction=$true; Assert-History 317
        Invoke-MaintenanceController 'Pruefen' '' 317 18
        Step $phase 'OK' @{history=317;applied=62;normalCli=$true}
        $phase='Transaktion Fachrechte und Vorlagenabschluss'
        Start-Write
        $out=Query (Join-Path $PSScriptRoot 'AP09_AbschlussSQL_GESPERRT.sql') 'Freigegebene Abschluss-SQL-Transaktion'
        if ((Marker $out 'AP09POST_OK') -cne 'AP09POST_OK') { Stop-Run 'Abschluss-SQL-Nachweis fehlt.' }
        Step $phase 'OK' @{roleCorrection=1;individualOverrides=0;templateV6Active=$true;historicalRows=5}
        $phase='Edge Functions einzeln bereitstellen'
        Invoke-MaintenanceController 'Pruefen' '' 317 18
        Assert-DataApi $false
        foreach ($e in @($plan.edgeFunctions)) {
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
        $expectedImportMaps=@('kgv-delete-user','kgv-request-first-login-otp','kgv-send-club-documents','kgv-send-contract-documents','kgv-upload-document','kgv-upload-photo')
        if ($edgeAfter.Count -ne 13) { Stop-Run 'Edge-Zielinventar unvollständig.' }
        foreach ($e in $plan.edgeFunctions) {
            $row=@($edgeAfter | Where-Object {$_['slug'] -ceq $e.slug})
            if ($row.Count -ne 1 -or -not $row[0].Contains('verify_jwt') -or [bool]$row[0]['verify_jwt'] -ne $e.verifyJwt) { Stop-Run 'Edge-JWT-Zielkonfiguration abweichend.' }
            if ([int]$row[0]['version'] -le ([int]$e.vdbVersion+1) -or [string]$row[0]['ezbr_sha256'] -cnotmatch '^[0-9a-f]{64}$') { Stop-Run 'Edge-Zielversion nach Wartungsstub nicht aktualisiert.' }
            $hasMap=$e.slug -cin $expectedImportMaps
            if (-not $row[0].Contains('import_map') -or [bool]$row[0]['import_map'] -ne $hasMap) { Stop-Run 'Edge-Importmap-Konfiguration abweichend.' }
            if ($hasMap -and [string]$row[0]['import_map_path'] -cnotmatch ('/supabase/functions/'+[regex]::Escape([string]$e.slug)+'/deno\.json$')) { Stop-Run 'Edge-Importmap-Pfad abweichend.' }

        }
        # Unabhängiger Quelltextnachweis mittels Download in eigenen Ordner, nie Git-Quellordner überschreiben.
        $edgeCheck=Join-Path $stage 'edge-readback'; New-Item -ItemType Directory -Path (Join-Path $edgeCheck 'supabase') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $work 'supabase/config.toml') -Destination (Join-Path $edgeCheck 'supabase/config.toml')
        $deployFiles=@(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'AP09_EdgeZiel.tsv') -Delimiter "`t")
        # Include every source import map and npm config from the fixed Git archive.
        foreach($e in $plan.edgeFunctions){
            foreach($n in @('deno.json','.npmrc')){
                if((Test-Path -LiteralPath (Join-Path $work ('supabase/functions/'+$e.slug+'/'+$n)) -PathType Leaf) -and @($deployFiles|Where-Object {$_.slug -ceq $e.slug -and $_.file -ceq $n}).Count -eq 0){$deployFiles+=@([pscustomobject]@{slug=$e.slug;file=$n})}
            }
        }
        $unavailableEdgeConfig=[Collections.Generic.List[string]]::new()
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
                if (-not (Test-Path -LiteralPath $want -PathType Leaf)) { Stop-Run 'Git-Quelldatei fehlt.' }
                if (-not (Test-Path -LiteralPath $got -PathType Leaf)) {
                    # The managed download API can omit import maps and comment-only .npmrc.
                    # Never call this byte verification; inventory metadata and fixed source remain checked.
                    if ($f.file -ceq 'deno.json' -and $g.Name -cin $expectedImportMaps) { $unavailableEdgeConfig.Add($g.Name+'/'+$f.file);continue }
                    if ($f.file -ceq '.npmrc' -and @((Get-Content -LiteralPath $want) | Where-Object { $_ -notmatch '^\s*(?:[;#].*)?$' }).Count -eq 0) { $unavailableEdgeConfig.Add($g.Name+'/'+$f.file);continue }
                    Stop-Run 'Deploy-Quelldatei bei Rückleseprüfung fehlt.'
                }
                $utf=[Text.UTF8Encoding]::new($false,$true)
                $b=$utf.GetString([IO.File]::ReadAllBytes($got)).Replace("`r`n","`n")
                $c=$utf.GetString([IO.File]::ReadAllBytes($want)).Replace("`r`n","`n")
                if ($b -cne $c) { Stop-Run 'Edge-Quelltext-Nachkontrolle fehlgeschlagen.' }
            }
        }
        $edgeDigestText=@($edgeAfter|Sort-Object {$_['slug']}|ForEach-Object {"$($_['slug'])|$($_['version'])|$([bool]$_['verify_jwt'])|$($_['ezbr_sha256'])"}) -join "`n"
        $targetEdgeDigest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($edgeDigestText))).ToLowerInvariant()
        Step $phase 'OK' @{history=317;businessFieldsPreserved=$true;storageBytesVerified=50;edgeSourceFilesReturnedVerified=$true;edgeImportMapMetadataVerified=$true;edgeConfigFilesNotReturned=$unavailableEdgeConfig.ToArray();allEdgeConfigBytesVerified=($unavailableEdgeConfig.Count -eq 0);edgeFunctions=13;edgeTargetDigest=$targetEdgeDigest}
        if($unavailableEdgeConfig.Count -gt 0){
            Write-Host ('Nicht per API ruecklesbare Konfigurationsdateien: '+($unavailableEdgeConfig.ToArray() -join ', '))
            if((Read-Host 'Fixierte Git-Konfiguration und Importmap-Metadaten geprueft; fehlenden Byte-Ruecklesenachweis als Restrisiko akzeptieren? Exakt: EDGE CONFIG AKZEPTIERT') -cne 'EDGE CONFIG AKZEPTIERT'){Stop-Run 'Edge-Konfigurationsrestnachweis offen.'}
        }
        $phase='Web-/MAUI-Cutover und Wiederfreigabe'
        Assert-DataApi $false
        Write-Host 'Jetzt kompatiblen Web-/MAUI-Stand bereitstellen und alle wenigen Nutzer auf den Zielstand umstellen. Keine automatische Veroeffentlichung.' -ForegroundColor Cyan
        if((Read-Host 'Kompatible Web-/MAUI-Version jetzt bereitgestellt? Exakt: VERSION BEREIT') -cne 'VERSION BEREIT'){Stop-Run 'Client-Version noch nicht bereitgestellt.'}
        $web=Invoke-RestMethod -Method GET -Uri ('https://app.a-b-i.net/release-info.json?ap09='+$runId) -TimeoutSec 30 -Headers @{'Cache-Control'='no-cache'}
        if ([string]$web.displayVersion -cnotin @('0.8.2.20','Version 0.8.2.20')) { Stop-Run 'Kompatible produktive Web-Version 0.8.2.20 nicht nachgewiesen. Wartung bleibt geschlossen.' }
        if ((Read-Host 'MAUI Zielstand 0.8.2.20/231 bei Nutzern geprueft, Altclient-Restzugriffsrisiko verstanden? Exakt: CLIENTS BEREIT') -cne 'CLIENTS BEREIT') { Stop-Run 'Client-Cutover nicht bestaetigt.' }
        Step 'Client-Cutover' 'MANUELL_TECHNISCH' @{webVersion='0.8.2.20';mauiOperatorConfirmed=$true;minimumVersionEnforcedByServer=$false}
        $reopen='AP09-REOPEN-'+$prod+'-'+$runId
        if ((Read-Host ('Nur bei ausdruecklicher Freigabe zur Wiederöffnung: '+$reopen)) -cne $reopen) { Stop-Run 'Wiederöffnung nicht freigegeben.' }
        Invoke-MaintenanceController 'Deaktivieren' $reopen 317 18 $targetEdgeDigest
        Write-Host ('Data API im Dashboard wieder einschalten: https://supabase.com/dashboard/project/'+$prod+'/integrations/data_api/overview') -ForegroundColor Cyan
        if ((Read-Host 'Data API wieder wie vorher aktiviert? Exakt: DATA API AN') -cne 'DATA API AN') { Stop-Run 'Wiederöffnung der Data API nicht bestaetigt.' }
        Assert-DataApi $true
        Assert-PlatformConfigOriginal
        Assert-History 317
        $post=Marker (Query (Join-Path $PSScriptRoot 'AP09_Zielkontrolle.sql') 'Erneute Zielkontrolle nach Wiederöffnung') 'AP09FINAL_(OK|FAIL)_END'
        if ($post -cne 'AP09FINAL_OK_END') { Stop-Run 'Zielkontrolle nach Wiederöffnung fehlgeschlagen.' }
        if ((Read-Host 'Admin und normales Mitglied in Web/MAUI anmelden, erlaubte Lesefunktion sowie gesperrte Verwaltungsfunktion pruefen. Bei Fehler Data API wieder ausschalten. Exakt bei Erfolg: CLIENT SMOKE OK') -cne 'CLIENT SMOKE OK') { Stop-Run 'Bediener-Smoke nicht bestanden. Data API manuell wieder schliessen.' }
        $report.maintenanceMustRemainClosed=$false
        $report.status='MIGRIERT_WIEDEREROEFFNET_OPERATOR_SMOKE_BESTAETIGT'
        Step $phase 'OK' @{history=317;dataApiRestored=$true;operatorSmokeConfirmed=$true;fullProductionHttpE2e=$false;serverMinimumVersionEnforced=$false}
    }
} catch {
    $failure=$true
    $report.status='ABGEBROCHEN'
    Step $phase 'FEHLER' @{errorType=$_.Exception.GetType().Name;scriptLine=$_.InvocationInfo.ScriptLineNumber;diagnostic=$diag}
} finally {
    if ($null -ne $http) {$http.Dispose()}
    $env:KGV_AP09_SOURCE_REPO=$oldSourceRepo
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

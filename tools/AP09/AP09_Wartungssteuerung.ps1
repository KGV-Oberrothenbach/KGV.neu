[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Aktivieren','Pruefen','Deaktivieren')][string]$Mode,
    [Parameter(Mandatory)][ValidatePattern('^[a-z]{20}$')][string]$ProjectRef,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$RunId,
    [Parameter(Mandatory)][ValidateRange(1,10000)][int]$ExpectedHistory,
    [Parameter(Mandatory)][string]$ResultPath,
    [Parameter(Mandatory)][string]$StatePath,
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][string]$PlanPath,
    [string]$ManagementSecretPath,
    [string]$ApprovalChallenge,
    [switch]$Demo,
    [switch]$ConfirmEdgeTargetRestored
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)

$demoRef = 'ymxhszxfutjnljiuciyj'
$prodRef = 'itjcabiibuodkxayhvjq'
$isProduction = $ProjectRef -ceq $prodRef
$report = [ordered]@{
    schemaVersion = 1
    purpose = 'AP09_INTEGRIERTE_WARTUNGSSTEUERUNG'
    mode = $Mode
    target = $ProjectRef
    runId = $RunId
    writesToProduction = ($isProduction -and $Mode -cne 'Pruefen')
    startedUtc = [DateTime]::UtcNow.ToString('o')
    status = 'OFFEN'
    maintenanceActive = $null
    steps = [Collections.Generic.List[object]]::new()
}
$stage = $null
$failure = $false

function Save-Report {
    $parent = Split-Path -Parent $ResultPath
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $report | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResultPath -Encoding utf8
}

function Step([string]$Name, [string]$Status, [object]$Details) {
    $report.steps.Add([ordered]@{name=$Name;status=$Status;details=$Details;utc=[DateTime]::UtcNow.ToString('o')})
    Write-Host ('{0}: {1}' -f $Name,$Status)
    Save-Report
}

function Stop-Control([string]$Reason) { throw $Reason }

function Native([string]$Program, [string[]]$Arguments, [string]$Operation) {
    $out = @(& $Program @Arguments 2>&1 | ForEach-Object {[string]$_})
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        $diagnostic = @($out | Where-Object {$_ -match '(?i)(ERROR:|SQLSTATE|failed to|unauthorized|forbidden)'} | Select-Object -First 1)
        $safeDiagnostic = if ($diagnostic.Count -eq 1) {
            ([regex]::Replace($diagnostic[0],'(?i)(postgres(?:ql)?://|https://)[^\s]+','[endpoint-suppressed]') -replace '[^A-Za-z0-9ÄÖÜäöüß _.:,()/-]','_').Substring(0,[Math]::Min(240,([regex]::Replace($diagnostic[0],'(?i)(postgres(?:ql)?://|https://)[^\s]+','[endpoint-suppressed]') -replace '[^A-Za-z0-9ÄÖÜäöüß _.:,()/-]','_').Length))
        } else { 'Keine sichere Diagnose verfügbar.' }
        Step $Operation 'FEHLER' @{exitCode=$code;diagnostic=$safeDiagnostic;rawOutputSuppressed=$true}
        Stop-Control ('Externer Befehl fehlgeschlagen: '+$Operation)
    }
    return ($out -join "`n")
}

function Sb([string[]]$Arguments, [string]$Operation) {
    Native 'npx' (@('--yes','supabase@2.121.0')+$Arguments) $Operation
}

function Canonical-Value([object]$Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($key in @($Value.Keys | ForEach-Object {[string]$_} | Sort-Object)) {
            if ($key -in @('hook_custom_access_token_enabled','hook_custom_access_token_uri')) { continue }
            $ordered[$key] = Canonical-Value $Value[$key]
        }
        return $ordered
    }
    if ($Value -is [Management.Automation.PSCustomObject]) {
        $ordered = [ordered]@{}
        foreach ($property in @($Value.PSObject.Properties | Sort-Object Name)) {
            if ($property.Name -in @('hook_custom_access_token_enabled','hook_custom_access_token_uri')) { continue }
            $ordered[$property.Name] = Canonical-Value $property.Value
        }
        return $ordered
    }
    if ($Value -is [Collections.IEnumerable] -and $Value -isnot [string]) {
        return @($Value | ForEach-Object { Canonical-Value $_ })
    }
    return $Value
}

function Config-Hash([object]$Configuration) {
    $json = Canonical-Value $Configuration | ConvertTo-Json -Depth 100 -Compress
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant()
}

function Read-ManagementToken {
    if ([string]::IsNullOrWhiteSpace($ManagementSecretPath)) {
        $name = if ($Demo) {'supabase-management-demo.secret'} else {'supabase-management.secret'}
        $script:ManagementSecretPath = Join-Path $env:LOCALAPPDATA ('KGV\TestSecrets\'+$name)
    }
    if (-not (Test-Path -LiteralPath $ManagementSecretPath -PathType Leaf)) {
        Stop-Control 'Lokale DPAPI-Managementdatei fehlt.'
    }
    $secure = (Get-Content -LiteralPath $ManagementSecretPath -Raw).Trim() | ConvertTo-SecureString
    return $secure
}

function Invoke-AuthConfig([ValidateSet('GET','PATCH')][string]$Method, [hashtable]$Body) {
    $token = Read-ManagementToken
    try {
        $args = @{
            Uri = 'https://api.supabase.com/v1/projects/'+$ProjectRef+'/config/auth'
            Authentication = 'Bearer'
            Token = $token
            Method = $Method
            TimeoutSec = 60
        }
        if ($Method -ceq 'PATCH') {
            $args.ContentType = 'application/json'
            $args.Body = $Body | ConvertTo-Json -Compress
        }
        return Invoke-RestMethod @args
    } finally {
        $token.Dispose()
    }
}

function Protect-State([hashtable]$State) {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $parent = Split-Path -Parent $StatePath
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $plain = [Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Depth 30 -Compress))
    try {
        $cipher = [Security.Cryptography.ProtectedData]::Protect($plain,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        [IO.File]::WriteAllBytes($StatePath,$cipher)
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
    }
}

function Unprotect-State {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) { Stop-Control 'Verschlüsselter Wartungszustand fehlt.' }
    $plain = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($StatePath),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
    try {
        return [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -AsHashtable
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
    }
}

function Read-Plan {
    if (-not (Test-Path -LiteralPath $PlanPath -PathType Leaf)) { Stop-Control 'AP09-Komponentenplan fehlt.' }
    $value = Get-Content -LiteralPath $PlanPath -Raw | ConvertFrom-Json -AsHashtable
    if (@($value['edgeFunctions']).Count -ne 13 -or @($value['missingCatalogAssets']).Count -ne 18) {
        Stop-Control 'AP09-Komponentenplan ist unvollständig.'
    }
    return $value
}

function Render-Sql([string]$TemplateName, [hashtable]$Plan) {
    $template = Join-Path $PSScriptRoot $TemplateName
    $text = Get-Content -LiteralPath $template -Raw
    $text = $text.Replace('__RUN_ID__',$RunId).Replace('__PROJECT_REF__',$ProjectRef)
    $text = $text.Replace('__EXPECTED_HISTORY__',[string]$ExpectedHistory)
    $text = $text.Replace('__EXPECTED_ASSETS__',[string]@($Plan['missingCatalogAssets']).Count)
    if ($text.Contains('__ASSET_VALUES__')) {
        $values = @($Plan['missingCatalogAssets'] | ForEach-Object {
            $path = [string]$_['storagePath']
            if ($path -cnotmatch '^templates/[a-z0-9-]+/v\d+/(template\.pdf|field-spec\.json)$') {
                Stop-Control 'Ungültiger Storage-Ausnahmepfad im Komponentenplan.'
            }
            "('pdf-templates', '"+$path.Replace("'","''")+"')"
        }) -join ",`n"
        $text = $text.Replace('__ASSET_VALUES__',$values)
    }
    if ($text -match '__[A-Z_]+__') { Stop-Control 'SQL-Platzhalter blieb unersetzt.' }
    $file = Join-Path $stage ($TemplateName.Replace('.sql','-rendered.sql'))
    [IO.File]::WriteAllText($file,$text,[Text.UTF8Encoding]::new($false))
    return $file
}

function Query-Sql([string]$File, [string]$Operation) {
    Sb @('db','query','--linked','--project-ref',$ProjectRef,'--yes','--file',$File,'--output-format','json') $Operation
}

function Read-EdgeInventory {
    $raw = Sb @('functions','list','--project-ref',$ProjectRef,'--output','json') 'Edge-Inventar lesen'
    $raw = [regex]::Replace($raw,'\x1b\[[0-?]*[ -/]*[@-~]','')
    $match = [regex]::Match($raw,'(?ms)^\s*\[.*?\]\s*(?=\r?$)')
    if (-not $match.Success) { Stop-Control 'Edge-Inventar konnte nicht eindeutig gelesen werden.' }
    return @($match.Value | ConvertFrom-Json -AsHashtable)
}

function Target-Inventory([object[]]$Rows, [hashtable]$Plan) {
    $slugs = @($Plan['edgeFunctions'] | ForEach-Object {[string]$_['slug']})
    $target = @($Rows | Where-Object {$_['slug'] -cin $slugs} | Sort-Object {$_['slug']})
    if ($target.Count -ne 13 -or @($target | ForEach-Object {$_['slug']} | Select-Object -Unique).Count -ne 13) {
        Stop-Control 'Die 13 produktiven Edge Functions sind nicht eindeutig vorhanden.'
    }
    return $target
}

function Inventory-Digest([object[]]$Rows) {
    $safe = @($Rows | Sort-Object {$_['slug']} | ForEach-Object {
        [ordered]@{slug=$_['slug'];id=$_['id'];version=$_['version'];verifyJwt=$_['verify_jwt'];importMap=$_['import_map'];sha=$_['ezbr_sha256']}
    })
    $json = $safe | ConvertTo-Json -Depth 10 -Compress
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant()
}

function Deploy-MaintenanceEdge([hashtable]$Plan) {
    $config = Join-Path $RepositoryPath 'supabase/config.toml'
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { Stop-Control 'Supabase-Konfiguration fehlt.' }
    $supabase = Join-Path $stage 'edge-maintenance/supabase'
    New-Item -ItemType Directory -Path $supabase -Force | Out-Null
    Copy-Item -LiteralPath $config -Destination (Join-Path $supabase 'config.toml')
    $source = @'
const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
  "access-control-allow-methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
  "cache-control": "no-store",
  "retry-after": "300",
};

Deno.serve(() => new Response(
  JSON.stringify({ code: "KGV_MAINTENANCE", message: "Die Vereinsdatenbank wird gewartet." }),
  { status: 503, headers: { ...cors, "content-type": "application/json; charset=utf-8" } },
));
'@
    foreach ($edge in @($Plan['edgeFunctions'] | Sort-Object {$_['slug']})) {
        $slug = [string]$edge['slug']
        if ($slug -cnotmatch '^[a-z0-9-]+$') { Stop-Control 'Ungültiger Edge-Name.' }
        $sourceFolder = Join-Path $RepositoryPath ('supabase/functions/'+$slug)
        if (-not (Test-Path -LiteralPath $sourceFolder -PathType Container)) { Stop-Control ('Edge-Quellordner fehlt: '+$slug) }
        $functionsRoot = Join-Path $supabase 'functions'
        New-Item -ItemType Directory -Path $functionsRoot -Force | Out-Null
        Copy-Item -LiteralPath $sourceFolder -Destination $functionsRoot -Recurse
        $folder = Join-Path $functionsRoot $slug
        [IO.File]::WriteAllText((Join-Path $folder 'index.ts'),$source,[Text.UTF8Encoding]::new($false))
        $args = @('functions','deploy',$slug,'--project-ref',$ProjectRef,'--use-api','--workdir',(Split-Path -Parent $supabase))
        if (-not [bool]$edge['verifyJwt']) { $args += '--no-verify-jwt' }
        $null = Sb $args ('Wartungsdeployment '+$slug)
        Step 'Wartungsdeployment' 'OK' @{slug=$slug;verifyJwt=[bool]$edge['verifyJwt']}
    }
}

try {
    if (-not $IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { Stop-Control 'Windows PowerShell 7 ist erforderlich.' }
    if ($Demo -and $ProjectRef -cne $demoRef) { Stop-Control 'Demo-Schalter und Zielprojekt widersprechen sich.' }
    if (-not $Demo -and -not $isProduction) { Stop-Control 'Ohne Demo-Schalter ist ausschließlich die VDB zulässig.' }
    if ($isProduction) {
        $expected = if ($Mode -ceq 'Deaktivieren') {"AP09-REOPEN-$ProjectRef-$RunId"} else {"AP09-MAINTENANCE-$ProjectRef-$RunId"}
        if ($Mode -ne 'Pruefen' -and $ApprovalChallenge -cne $expected) { Stop-Control 'Explizite Laufzeitfreigabe für die Wartungssteuerung fehlt.' }
    }
    if (-not (Test-Path -LiteralPath $RepositoryPath -PathType Container)) { Stop-Control 'Repositorypfad fehlt.' }
    $plan = Read-Plan
    $stage = Join-Path ([IO.Path]::GetTempPath()) ('KGV_AP09_Maintenance_'+$RunId+'_'+$Mode)
    if (Test-Path -LiteralPath $stage) { Stop-Control 'Eigener Wartungs-Arbeitsordner existiert bereits.' }
    New-Item -ItemType Directory -Path $stage | Out-Null

    if ($Mode -ceq 'Aktivieren') {
        if (Test-Path -LiteralPath $StatePath) { Stop-Control 'Wartungszustand existiert bereits.' }
        $auth = Invoke-AuthConfig 'GET' @{}
        $uri = [string]$auth.hook_custom_access_token_uri
        if ([bool]$auth.hook_custom_access_token_enabled -or -not [string]::IsNullOrWhiteSpace($uri)) {
            Stop-Control 'Custom-Access-Token-Hook ist im Ausgangszustand bereits belegt.'
        }
        $otherHash = Config-Hash $auth
        $null = Invoke-AuthConfig 'PATCH' @{hook_custom_access_token_enabled=$false}
        $preflight = $null
        foreach ($attempt in 1..10) {
            $preflight = Invoke-AuthConfig 'GET' @{}
            if (-not [bool]$preflight.hook_custom_access_token_enabled -and (Config-Hash $preflight) -ceq $otherHash) { break }
            Start-Sleep -Seconds 1
        }
        if ([bool]$preflight.hook_custom_access_token_enabled -or (Config-Hash $preflight) -cne $otherHash) {
            Stop-Control 'Auth-Konfigurations-Preflight ist nicht neutral geblieben.'
        }
        Step 'Auth-Konfiguration vor Änderung' 'OK' @{customHookFree=$true;otherConfigurationHash=$otherHash;beforeUserCreatedHookPreserved=$true;googleProviderPreserved=$true}

        $allBefore = @(Read-EdgeInventory)
        $targetBefore = @(Target-Inventory $allBefore $plan)
        $otherBefore = @($allBefore | Where-Object {$_['slug'] -cnotin @($targetBefore | ForEach-Object {$_['slug']})})
        if (($Demo -and ($otherBefore.Count -ne 1 -or @($otherBefore | Where-Object {$_['slug'] -ceq 'clever-task'}).Count -ne 1)) -or (-not $Demo -and $otherBefore.Count -ne 0)) {
            Stop-Control 'Unerwarteter Edge-Ausgangsbestand.'
        }
        $state = @{
            schemaVersion=1;target=$ProjectRef;runId=$RunId;expectedHistory=$ExpectedHistory
            authOtherHash=$otherHash;customHookOriginallyEnabled=$false;customHookOriginallyUri=$null
            targetEdgeBefore=$targetBefore;otherEdgeDigest=(Inventory-Digest $otherBefore)
            activatedUtc=[DateTime]::UtcNow.ToString('o')
        }
        Protect-State $state
        Step 'Verschlüsselter Ausgangszustand' 'OK' @{stateEncrypted=$true;targetEdgeFunctions=13;otherEdgeFunctions=$otherBefore.Count}

        $activation = Render-Sql 'AP09_Wartung_Aktivieren.sql' $plan
        $out = Query-Sql $activation 'Datenbank-Wartungssperre aktivieren'
        if ($out -notmatch 'AP09_MAINTENANCE_ACTIVATED_[0-9]+_END') { Stop-Control 'Aktivierungsmarker fehlt.' }
        $report.maintenanceActive = $true; Save-Report
        Step 'Datenbank-, Auth- und Storage-Guards' 'OK' @{eventGuard=$true;newTablesCovered=$true;storageAssetExceptions=18;cronSuspended=$true}

        $hookUri = 'pg-functions://postgres/kgv_ap09_maintenance/access_token'
        $null = Invoke-AuthConfig 'PATCH' @{hook_custom_access_token_enabled=$true;hook_custom_access_token_uri=$hookUri}
        $hook = $null
        foreach ($attempt in 1..10) {
            $hook = Invoke-AuthConfig 'GET' @{}
            if ([bool]$hook.hook_custom_access_token_enabled -and [string]$hook.hook_custom_access_token_uri -ceq $hookUri -and (Config-Hash $hook) -ceq $otherHash) { break }
            Start-Sleep -Seconds 1
        }
        if (-not [bool]$hook.hook_custom_access_token_enabled -or [string]$hook.hook_custom_access_token_uri -cne $hookUri -or (Config-Hash $hook) -cne $otherHash) {
            Stop-Control 'Auth-Wartungshook wurde nicht eindeutig aktiviert.'
        }
        Step 'Auth-Wartungshook' 'OK' @{enabled=$true;uriVerified=$true;otherConfigurationUnchanged=$true}

        Deploy-MaintenanceEdge $plan
        $allAfter = @(Read-EdgeInventory)
        $targetAfter = @(Target-Inventory $allAfter $plan)
        foreach ($before in $targetBefore) {
            $after = @($targetAfter | Where-Object {$_['slug'] -ceq $before['slug']})
            if ($after.Count -ne 1 -or [int]$after[0]['version'] -le [int]$before['version'] -or [bool]$after[0]['verify_jwt'] -ne [bool]$before['verify_jwt']) {
                Stop-Control 'Edge-Wartungsdeployment ist nicht vollständig.'
            }
        }
        $otherAfter = @($allAfter | Where-Object {$_['slug'] -cnotin @($targetAfter | ForEach-Object {$_['slug']})})
        if ((Inventory-Digest $otherAfter) -cne $state.otherEdgeDigest) { Stop-Control 'Nicht produktive Edge Function wurde verändert.' }

        $verify = Render-Sql 'AP09_Wartung_Pruefen.sql' $plan
        $out = Query-Sql $verify 'Wartungssperre verifizieren'
        if ($out -notmatch 'AP09_MAINTENANCE_VERIFIED_[0-9]+_END') { Stop-Control 'Wartungsverifikationsmarker fehlt.' }
        Step 'Integrierte Wartungssperre' 'OK' @{databaseGuardsVerified=$true;authHookVerified=$true;edgeFunctionsInMaintenance=13;unrelatedEdgeUnchanged=$true}
        $report.status = 'WARTUNG_AKTIVIERT_UND_VERIFIZIERT'
    }
    elseif ($Mode -ceq 'Pruefen') {
        $state = Unprotect-State
        if ($state.target -cne $ProjectRef -or $state.runId -cne $RunId -or [int]$state.expectedHistory -ne $ExpectedHistory) { Stop-Control 'Wartungszustand passt nicht zum Lauf.' }
        $auth = Invoke-AuthConfig 'GET' @{}
        if (-not [bool]$auth.hook_custom_access_token_enabled -or [string]$auth.hook_custom_access_token_uri -cne 'pg-functions://postgres/kgv_ap09_maintenance/access_token' -or (Config-Hash $auth) -cne $state.authOtherHash) {
            Stop-Control 'Auth-Wartungshook oder übrige Auth-Konfiguration weicht ab.'
        }
        $verify = Render-Sql 'AP09_Wartung_Pruefen.sql' $plan
        $out = Query-Sql $verify 'Wartungssperre erneut verifizieren'
        if ($out -notmatch 'AP09_MAINTENANCE_VERIFIED_[0-9]+_END') { Stop-Control 'Wartungsverifikationsmarker fehlt.' }
        $target = @(Target-Inventory @(Read-EdgeInventory) $plan)
        foreach ($before in @($state.targetEdgeBefore)) {
            $after = @($target | Where-Object {$_['slug'] -ceq $before['slug']})
            if ($after.Count -ne 1 -or [int]$after[0]['version'] -le [int]$before['version'] -or [bool]$after[0]['verify_jwt'] -ne [bool]$before['verify_jwt']) {
                Stop-Control 'Edge-Wartungsbestand weicht ab.'
            }
        }
        $report.maintenanceActive = $true
        $report.status = 'WARTUNG_WEITERHIN_AKTIV'
        Step 'Wartungszustand' 'OK' @{database=$true;auth=$true;edge=13}
    }
    else {
        if (-not $ConfirmEdgeTargetRestored) { Stop-Control 'Edge-Zielbestand wurde nicht ausdrücklich als wiederhergestellt bestätigt.' }
        $state = Unprotect-State
        if ($state.target -cne $ProjectRef -or $state.runId -cne $RunId -or [int]$state.expectedHistory -ne $ExpectedHistory) { Stop-Control 'Wartungszustand passt nicht zum Lauf.' }
        $auth = Invoke-AuthConfig 'GET' @{}
        if ((Config-Hash $auth) -cne $state.authOtherHash) { Stop-Control 'Übrige Auth-Konfiguration wurde verändert.' }

        # Verbindliche Reihenfolge: erst deaktivieren, danach URI separat auf JSON null setzen.
        $null = Invoke-AuthConfig 'PATCH' @{hook_custom_access_token_enabled=$false}
        $disabled = $null
        foreach ($attempt in 1..10) {
            $disabled = Invoke-AuthConfig 'GET' @{}
            if (-not [bool]$disabled.hook_custom_access_token_enabled) { break }
            Start-Sleep -Seconds 1
        }
        if ([bool]$disabled.hook_custom_access_token_enabled) { Stop-Control 'Auth-Hook blieb aktiviert.' }
        Step 'Auth-Hook deaktivieren' 'OK' @{enabled=$false;otherConfigurationUnchanged=((Config-Hash $disabled) -ceq $state.authOtherHash)}

        $null = Invoke-AuthConfig 'PATCH' @{hook_custom_access_token_uri=$null}
        $cleared = $null
        foreach ($attempt in 1..10) {
            $cleared = Invoke-AuthConfig 'GET' @{}
            if (-not [bool]$cleared.hook_custom_access_token_enabled -and $null -eq $cleared.hook_custom_access_token_uri -and (Config-Hash $cleared) -ceq $state.authOtherHash) { break }
            Start-Sleep -Seconds 1
        }
        if ([bool]$cleared.hook_custom_access_token_enabled -or $null -ne $cleared.hook_custom_access_token_uri -or (Config-Hash $cleared) -cne $state.authOtherHash) {
            Stop-Control 'Auth-Hook-URI oder übrige Auth-Konfiguration wurde nicht exakt wiederhergestellt.'
        }
        Step 'Auth-Hook-URI separat zurücksetzen' 'OK' @{uriIsJsonNull=$true;otherConfigurationUnchanged=$true}

        $deactivate = Render-Sql 'AP09_Wartung_Deaktivieren.sql' $plan
        $out = Query-Sql $deactivate 'Datenbank-Wartungssperre kontrolliert entfernen'
        if ($out -notmatch 'AP09_MAINTENANCE_DEACTIVATED_END') { Stop-Control 'Deaktivierungsmarker fehlt.' }
        $report.maintenanceActive = $false
        $report.status = 'WARTUNG_KONTROLLIERT_BEENDET'
        Step 'Datenbank-Wartung beenden' 'OK' @{authHookFunctionRemovedAfterConfigControl=$true;guardsRemoved=$true;cronRestored=$true}
    }
} catch {
    $failure = $true
    $report.status = 'ABGEBROCHEN'
    Step 'Wartungssteuerung' 'FEHLER' @{errorType=$_.Exception.GetType().Name;scriptLine=$_.InvocationInfo.ScriptLineNumber;message=$_.Exception.Message;secretsSuppressed=$true}
} finally {
    if ($null -ne $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
        try { Remove-Item -LiteralPath $stage -Recurse -Force } catch { $failure=$true }
    }
    $report.finishedUtc = [DateTime]::UtcNow.ToString('o')
    Save-Report
}

if ($failure) { exit 1 }
exit 0

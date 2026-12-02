[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Aktivieren','Pruefen','Deaktivieren')][string]$Mode,
    [Parameter(Mandatory)][ValidateSet('itjcabiibuodkxayhvjq','ymxhszxfutjnljiuciyj')][string]$ProjectRef,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$RunId,
    [Parameter(Mandatory)][ValidateSet(255,317)][int]$ExpectedHistory,
    [ValidateSet(0,18)][int]$ExpectedUsedAssets=0,
    [Parameter(Mandatory)][string]$ResultPath,
    [Parameter(Mandatory)][string]$StatePath,
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][string]$PlanPath,
    [string]$ApprovalChallenge,
    [switch]$Demo,
    [switch]$ConfirmEdgeTargetRestored,
    [ValidatePattern('^[0-9a-f]{64}$')][string]$TargetEdgeDigest
)
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference=$false
$report=[ordered]@{purpose='AP09_SIMPLIFIED_MAINTENANCE';mode=$Mode;target=$ProjectRef;runId=$RunId;status='OFFEN';maintenanceActive=$null;writesToProduction=$false;steps=[Collections.Generic.List[object]]::new()}
$failure=$false; $stage=$null; $ownedStage=$false; $pushed=$false
function Save-Report { $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ResultPath -Encoding utf8 }
function Step([string]$Name,[object]$Details) { $report.steps.Add(@{name=$Name;pass=$true;details=$Details}); Save-Report; Write-Host ('Wartung: '+$Name) }
function Require([bool]$Condition,[string]$Code) { if (-not $Condition) {throw $Code} }
function Assert-Target {
    $link=Join-Path $RepositoryPath 'supabase/.temp/project-ref'
    Require ((Test-Path -LiteralPath $link -PathType Leaf) -and (Get-Content -LiteralPath $link -Raw).Trim() -ceq $ProjectRef) 'MAINTENANCE_PROJECT_MISMATCH'
    Require ((Get-Location).Path -ceq $RepositoryPath) 'MAINTENANCE_WORKDIR_MISMATCH'
}
function Sb([string[]]$Arguments,[string]$Label) {
    Assert-Target
    $out=@(& npx --yes supabase@2.121.0 @Arguments 2>&1 | ForEach-Object {[string]$_}); $code=$LASTEXITCODE
    if ($code -ne 0) { $report['failedOperation']=$Label; $report['nativeExitCode']=$code; throw 'MAINTENANCE_CLI_FAILED' }
    return ($out -join "`n")
}
function Save-State([hashtable]$State) {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $b=[Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Depth 20 -Compress))
    $t=$StatePath+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try {
        $c=[Security.Cryptography.ProtectedData]::Protect($b,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        [IO.File]::WriteAllBytes($t,$c)
        $r=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($t),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
        try {Require ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($r)) -ceq [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))) 'MAINTENANCE_STATE_HASH'} finally {[Array]::Clear($r,0,$r.Length)}
        [IO.File]::Move($t,$StatePath,$true)
    } finally {[Array]::Clear($b,0,$b.Length);if(Test-Path -LiteralPath $t){Remove-Item -LiteralPath $t -Force}}
}
function Load-State {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    Require (Test-Path -LiteralPath $StatePath -PathType Leaf) 'MAINTENANCE_STATE_MISSING'
    $b=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($StatePath),$null,[Security.Cryptography.DataProtectionScope]::CurrentUser)
    try {$s=[Text.Encoding]::UTF8.GetString($b) | ConvertFrom-Json -AsHashtable} finally {[Array]::Clear($b,0,$b.Length)}
    Require ($s.schemaVersion -eq 2 -and $s.target -ceq $ProjectRef -and $s.runId -ceq $RunId -and $s.assetCapabilities.Count -eq 18) 'MAINTENANCE_STATE_MISMATCH'
    return $s
}
function Render([string]$Name,[hashtable]$State) {
    $s=Get-Content -LiteralPath (Join-Path $PSScriptRoot $Name) -Raw
    $s=$s.Replace('__RUN_ID__',$RunId).Replace('__PROJECT_REF__',$ProjectRef).Replace('__EXPECTED_HISTORY__',[string]$ExpectedHistory).Replace('__INITIAL_HISTORY__',[string]$State.expectedHistory).Replace('__EXPECTED_USED_ASSETS__',[string]$ExpectedUsedAssets)
    if ($s.Contains('__ASSET_VALUES__')) {
        $rows=@(foreach($a in $plan.missingCatalogAssets){
            $p=[string]$a.storagePath; $cap=[string]$State.assetCapabilities[$p]
            Require ($p -cmatch '^templates/[a-z0-9-]+/v\d+/(template\.pdf|field-spec\.json)$' -and $cap -cmatch '^[0-9a-f]{64}$') 'MAINTENANCE_ASSET_INVALID'
            $h=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($cap))).ToLowerInvariant()
            "('pdf-templates','$p','$h')"
        })
        $s=$s.Replace('__ASSET_VALUES__',($rows -join ",`n"))
    }
    Require ($s -cnotmatch '__[A-Z_]+__') 'MAINTENANCE_SQL_PLACEHOLDER'
    $f=Join-Path $stage $Name; [IO.File]::WriteAllText($f,$s,[Text.UTF8Encoding]::new($false)); return $f
}
function Sql([string]$Name,[hashtable]$State,[string]$Marker) {
    $f=Render $Name $State
    $o=Sb @('db','query','--linked','--yes','--file',$f,'--output-format','json') $Name
    Require ($o -match $Marker) 'MAINTENANCE_SQL_MARKER_MISSING'
}
function Inventory {
    $o=Sb @('functions','list','--project-ref',$ProjectRef,'--output','json') 'EDGE_INVENTORY'
    $o=[regex]::Replace($o,'\x1b\[[0-?]*[ -/]*[@-~]','')
    $m=[regex]::Match($o,'(?ms)^ *\[.*?\] *(?=\r?$)'); Require $m.Success 'MAINTENANCE_EDGE_JSON'
    $rows=@($m.Value | ConvertFrom-Json -AsHashtable)
    Require ($rows.Count -eq $(if($Demo){14}else{13})) 'MAINTENANCE_EDGE_COUNT'
    $result=@(foreach($e in $plan.edgeFunctions){
        $x=@($rows | Where-Object {$_['slug'] -ceq $e.slug})
        Require ($x.Count -eq 1 -and $x[0].Contains('verify_jwt') -and [bool]$x[0].verify_jwt -eq [bool]$e.verifyJwt -and -not [string]::IsNullOrWhiteSpace([string]$x[0].ezbr_sha256)) 'MAINTENANCE_EDGE_METADATA'
        [ordered]@{slug=$e.slug;version=[int]$x[0].version;verifyJwt=[bool]$x[0].verify_jwt;hash=[string]$x[0].ezbr_sha256}
    })
    return $result
}
function Digest([object[]]$Rows) {
    $s=@($Rows|Sort-Object {$_['slug']}|ForEach-Object {"$($_.slug)|$($_.version)|$($_.verifyJwt)|$($_.hash)"}) -join "`n"
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()
}
try {
    Require ($IsWindows -and $PSVersionTable.PSVersion.Major -ge 7) 'MAINTENANCE_PLATFORM'
    Require (($Demo -and $ProjectRef -ceq 'ymxhszxfutjnljiuciyj') -or (-not $Demo -and $ProjectRef -ceq 'itjcabiibuodkxayhvjq')) 'MAINTENANCE_TARGET'
    if(-not $Demo -and $Mode -ne 'Pruefen') {
        $prefix=if($Mode -eq 'Aktivieren'){'AP09-MAINTENANCE-'}else{'AP09-REOPEN-'}
        Require ($ApprovalChallenge -ceq ($prefix+$ProjectRef+'-'+$RunId)) 'MAINTENANCE_APPROVAL_MISSING'
    }
    $plan=Get-Content -LiteralPath $PlanPath -Raw | ConvertFrom-Json -AsHashtable
    Require ($plan.prodRef -ceq 'itjcabiibuodkxayhvjq' -and $plan.demoRef -ceq 'ymxhszxfutjnljiuciyj' -and $plan.edgeFunctions.Count -eq 13 -and $plan.missingCatalogAssets.Count -eq 18) 'MAINTENANCE_PLAN'
    $RepositoryPath=[IO.Path]::GetFullPath($RepositoryPath); Push-Location $RepositoryPath; $pushed=$true; Assert-Target
    $stage=Join-Path $env:TEMP ('KGV_AP09_Simple_'+$RunId+'_'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $stage | Out-Null; $ownedStage=$true
    if($Mode -eq 'Aktivieren') {
        Require (-not (Test-Path -LiteralPath $StatePath)) 'MAINTENANCE_STATE_EXISTS'
        Require ($ExpectedHistory -eq $(if($Demo){317}else{255}) -and $ExpectedUsedAssets -eq 0) 'MAINTENANCE_START_HISTORY'
        $caps=@{}; foreach($a in $plan.missingCatalogAssets){Require (-not $caps.ContainsKey([string]$a.storagePath)) 'MAINTENANCE_DUPLICATE_ASSET';$caps[[string]$a.storagePath]=[Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()}
        $before=@(Inventory)
        if(-not $Demo){foreach($e in $plan.edgeFunctions){$r=@($before|Where-Object {$_['slug'] -ceq $e.slug});Require ($r.Count -eq 1 -and $r[0].version -eq $e.vdbVersion) 'MAINTENANCE_ORIGINAL_EDGE_VERSION'}}
        $state=@{schemaVersion=2;target=$ProjectRef;runId=$RunId;expectedHistory=$ExpectedHistory;assetCapabilities=$caps;targetEdgeBefore=$before;phase='PREPARED';createdUtc=[DateTime]::UtcNow.ToString('o')}
        Save-State $state; Step 'Originalzustand verschluesselt' @{edges=13;assets=18}
        if(-not $Demo){$report.writesToProduction=$null;Save-Report}
        Sql 'AP09_Wartung_Aktivieren.sql' $state 'AP09_MAINTENANCE_ACTIVATED_[0-9]+_END'
        $report.maintenanceActive=$true; if(-not $Demo){$report.writesToProduction=$true};$state.phase='SQL_LOCKED';Save-State $state;Step 'SQL-Guards aktiv' @{nativeAdminAllowed=$true;authHookChanged=$false}
        # Never touch the repository checkout: each stub is built in our own directory.
        $edgeStage=Join-Path $stage 'edges'; New-Item -ItemType Directory -Path (Join-Path $edgeStage 'supabase/functions') -Force|Out-Null
        $stub=@'
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, GET, OPTIONS" };
Deno.serve(req => req.method === "OPTIONS" ? new Response(null, {status:204,headers:cors}) : new Response(JSON.stringify({code:"KGV_MAINTENANCE",message:"Die Vereinsdatenbank wird gewartet."}), {status:503,headers:{...cors,"content-type":"application/json"}}));
'@
        $config=@('project_id = "kgv-ap09-maintenance"')
        foreach($e in $plan.edgeFunctions){
            Require ([string]$e.slug -cmatch '^[a-z0-9-]+$') 'MAINTENANCE_EDGE_SLUG'
            $dir=Join-Path $edgeStage ('supabase/functions/'+$e.slug);New-Item -ItemType Directory -Path $dir|Out-Null;[IO.File]::WriteAllText((Join-Path $dir 'index.ts'),$stub,[Text.UTF8Encoding]::new($false))
            $config+=@('','[functions.'+$e.slug+']',('verify_jwt = '+([bool]$e.verifyJwt).ToString().ToLowerInvariant()))
        }
        [IO.File]::WriteAllLines((Join-Path $edgeStage 'supabase/config.toml'),[string[]]$config,[Text.UTF8Encoding]::new($false))
        foreach($e in $plan.edgeFunctions){
            $args2=@('functions','deploy',[string]$e.slug,'--project-ref',$ProjectRef,'--use-api','--workdir',$edgeStage)
            if(-not $e.verifyJwt){$args2+='--no-verify-jwt'}
            $null=Sb $args2 ('EDGE_STUB_'+$e.slug)
            $state.phase='EDGE_STUB_'+$e.slug;Save-State $state
        }
        $after=@(Inventory)
        foreach($r in $before){$a=@($after|Where-Object {$_['slug'] -ceq $r.slug});Require ($a.Count -eq 1 -and $a[0].version -gt $r.version -and $a[0].hash -cne $r.hash) 'MAINTENANCE_EDGE_STUB_NOT_DEPLOYED'}
        $state['maintenanceEdgeDigest']=Digest $after; $state.phase='LOCKED';Save-State $state
        Sql 'AP09_Wartung_Pruefen.sql' $state 'AP09_MAINTENANCE_VERIFIED_END'
        Step 'Wartungsbestand verifiziert' @{edgeFunctions=13;assets=18;nativeAdminAllowed=$true};$report.status='WARTUNG_AKTIVIERT_UND_VERIFIZIERT'
    } elseif($Mode -eq 'Pruefen') {
        $state=Load-State;Require ($state.phase -ceq 'LOCKED') 'MAINTENANCE_PHASE'
        Sql 'AP09_Wartung_Pruefen.sql' $state 'AP09_MAINTENANCE_VERIFIED_END'
        Require ((Digest @(Inventory)) -ceq $state.maintenanceEdgeDigest) 'MAINTENANCE_EDGE_DIGEST_CHANGED'
        $report.maintenanceActive=$true;$report.status='WARTUNG_WEITERHIN_AKTIV';Step 'Wartung verifiziert' @{expectedHistory=$ExpectedHistory;usedAssets=$ExpectedUsedAssets}
    } else {
        Require $ConfirmEdgeTargetRestored.IsPresent 'MAINTENANCE_TARGET_EDGE_APPROVAL_MISSING'
        $state=Load-State; Require ($state.phase -ceq 'LOCKED' -and $ExpectedHistory -eq 317 -and $ExpectedUsedAssets -eq 18) 'MAINTENANCE_REOPEN_PRECONDITION'
        Sql 'AP09_Wartung_Pruefen.sql' $state 'AP09_MAINTENANCE_VERIFIED_END'
        $current=@(Inventory);Require (-not [string]::IsNullOrWhiteSpace($TargetEdgeDigest) -and (Digest $current) -ceq $TargetEdgeDigest -and $TargetEdgeDigest -cne $state.maintenanceEdgeDigest) 'MAINTENANCE_TARGET_EDGE_CHANGED'
        if(-not $Demo){$report.writesToProduction=$null;Save-Report}
        Sql 'AP09_Wartung_Deaktivieren.sql' $state 'AP09_MAINTENANCE_DEACTIVATED_END'
        $state.phase='SQL_REOPENED';Save-State $state;$report.maintenanceActive=$false;if(-not $Demo){$report.writesToProduction=$true};$report.status='WARTUNG_KONTROLLIERT_BEENDET';Step 'SQL-Sperren entfernt' @{guardsRemoved=$true}
    }
} catch {
    $failure=$true;$report.status='ABGEBROCHEN';$report['failure']=if($_.Exception.Message -cmatch '^MAINTENANCE_[A-Z0-9_]+$'){$_.Exception.Message}else{'MAINTENANCE_UNEXPECTED_ERROR'};$report['line']=$_.InvocationInfo.ScriptLineNumber
} finally {
    if($pushed){Pop-Location}
    if($ownedStage -and (Test-Path -LiteralPath $stage)){try{Remove-Item -LiteralPath $stage -Recurse -Force}catch{$failure=$true}}
    $report['finishedUtc']=[DateTime]::UtcNow.ToString('o');Save-Report
}
if($failure){exit 1};exit 0

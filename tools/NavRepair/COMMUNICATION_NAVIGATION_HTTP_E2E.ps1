param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Url = 'https://ymxhszxfutjnljiuciyj.supabase.co'
$Report = [ordered]@{ purpose='COMMUNICATION_NAVIGATION_HTTP_E2E'; project='ymxhszxfutjnljiuciyj'; testMemberId=990000401; status='OFFEN'; checks=@(); cleanup='nicht erforderlich'; error=$null }
$Admin=$null; $Member=$null; $Changed=$false; $Target=$null; $MemberSecretPath=$null
$Reason='Demo HTTP E2E Vorgangsmenue 20261203'
function Check([string]$Name,[bool]$Pass,[int]$Http=0) {
    $Report.checks += [ordered]@{name=$Name; pass=$Pass; http=$Http}
    if (-not $Pass) { throw "Pruefung fehlgeschlagen: $Name (HTTP $Http)" }
}
function Http([string]$Path,[string]$Token,[object]$Body,[string]$Method='POST') {
    $H=@{apikey=$Key}; if ($Token) {$H.Authorization="Bearer $Token"}
    $Args=@{Uri="$Url/$Path"; Method=$Method; Headers=$H; SkipHttpErrorCheck=$true; TimeoutSec=45; ErrorAction='Stop'}
    if ($null -ne $Body) { $Args.ContentType='application/json'; $Args.Body=ConvertTo-Json -InputObject $Body -Depth 15 -Compress }
    $R=Invoke-WebRequest @Args
    $Data=$null; if ($R.Content) { try {$Data=ConvertFrom-Json -InputObject $R.Content -NoEnumerate -Depth 30} catch {} }
    [pscustomobject]@{Status=[int]$R.StatusCode; Data=$Data}
}
function Login([string]$Email,[string]$Name) {
    $Path=if ($Name -eq 'admin') { Join-Path $env:LOCALAPPDATA 'KGV\TestSecrets\admin.secret' } else { $MemberSecretPath }
    if (!$Path -or !(Test-Path -LiteralPath $Path -PathType Leaf)) {throw "DPAPI-Testdatei fehlt: $Name"}
    $Raw=(Get-Content -LiteralPath $Path -Raw).Trim()
    if ($Raw.StartsWith('<') -or $Raw.StartsWith('#< CLIXML')) {
        $Stored=Import-Clixml -LiteralPath $Path
        if ($Stored -is [System.Management.Automation.PSCredential]) {
            if ($Stored.UserName -ne $Email) {throw 'DPAPI-Konto stimmt nicht mit Testidentitaet ueberein.'}
            $Secure=$Stored.Password
        } elseif ($Stored -is [System.Security.SecureString]) { $Secure=$Stored }
        else { throw 'DPAPI-Dateiformat nicht unterstuetzt.' }
    } else { $Secure=ConvertTo-SecureString -String $Raw -ErrorAction Stop }
    Remove-Variable Raw -ErrorAction SilentlyContinue
    $Ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        $Pwd=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($Ptr)
        $R=Http 'auth/v1/token?grant_type=password' '' @{email=$Email;password=$Pwd}
        Check "Anmeldung $Name" ($R.Status -eq 200) $R.Status
        return [pscustomobject]@{Token=[string]$R.Data.access_token; Id=[string]$R.Data.user.id}
    } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($Ptr); Remove-Variable Pwd -ErrorAction SilentlyContinue }
}
function Rpc([string]$Name,[string]$Token,[hashtable]$Body=@{}) { Http "rest/v1/rpc/$Name" $Token $Body }
function ExpectBool([string]$Name,[object]$R,[bool]$Expected) { Check $Name ($R.Status -eq 200 -and $R.Data -is [bool] -and $R.Data -eq $Expected) $R.Status }
function Denied([string]$Name,[object]$R) { Check $Name ($R.Status -in @(401,403)) $R.Status }
function ReadAccounts {
    $R=Rpc 'ap02_list_user_access' $Admin.Token
    Check 'Kontenliste' ($R.Status -eq 200 -and $null -ne $R.Data) $R.Status
    return @($R.Data)
}
function SetOverride([string]$Right,[string]$Decision) {Rpc 'ap02_set_permission_override' $Admin.Token @{p_user_id=$Target;p_fachrecht=$Right;p_entscheidung=$Decision;p_grund=$Reason}}
function Right([string]$Code,[bool]$Expected) {ExpectBool "Bestehendes Mitglied-JWT: $Code = $Expected" (Rpc 'ap02_has_effective_right' $Member.Token @{p_fachrecht=$Code}) $Expected}
function Reset { Rpc 'ap02_reset_to_role_standard' $Admin.Token @{p_user_id=$Target;p_grund=$Reason} }
function VerifyMemberBaseline {
    $Rows=@(ReadAccounts | Where-Object {$_.user_id -eq $Target})
    Check 'Mitgliedsstandard persistent: Rolle, Zusatzrollen, Ausnahmen' ($Rows.Count -eq 1 -and $Rows[0].hauptrolle_code -eq 'mitglied' -and @($Rows[0].zusatzrollen).Count -eq 0 -and $Rows[0].anzahl_ausnahmen -eq 0)
    $R=Rpc 'ap02_preview_effective_rights' $Member.Token
    Check 'Mitgliedsstandard persistent: keine Sonderrechte' ($R.Status -eq 200 -and @($R.Data).Count -eq 55 -and @($R.Data | Where-Object {$_.erlaubt}).Count -eq 0) $R.Status
}
function ExpectAreas([string]$Name,[string[]]$Expected) {
    $R=Rpc 'fr209_my_communication_areas' $Member.Token
    $Actual=@($R.Data | Sort-Object)
    $Sorted=@($Expected | Sort-Object)
    Check $Name ($R.Status -eq 200 -and $null -ne $R.Data -and $Actual.Count -eq $Sorted.Count -and ($Actual -join ',') -ceq ($Sorted -join ',')) $R.Status
}
function ReadFixture([string]$Token) {
    Http 'rest/v1/kommunikationsvorgang?id=eq.17&select=id,dokumenttyp,vorgangstyp,status,mitglied_id,parzelle_id,revision,zugewiesen_an' $Token $null 'GET'
}
function FixtureOwnedBy([object]$Expected) {
    $R=ReadFixture $Admin.Token
    $Rows=@($R.Data)
    Check 'Unabhaengige Fixture-Persistenz' ($R.Status -eq 200 -and $Rows.Count -eq 1 -and $Rows[0].id -eq 17 -and $Rows[0].dokumenttyp -eq 'ap07_close_claim_test_20261127' -and $Rows[0].vorgangstyp -eq 'dokument_erzeugung' -and $Rows[0].status -eq 'vorbereitet' -and $Rows[0].mitglied_id -eq 990000420 -and $null -eq $Rows[0].parzelle_id -and $Rows[0].revision -eq 1 -and $Rows[0].zugewiesen_an -eq $Expected) $R.Status
}
function Grant([string]$Code) {ExpectBool "Testrecht $Code gewaehren" (SetOverride $Code 'grant') $true}
function RemoveTestOverrides {ExpectBool 'Testausnahmen entfernen' (Reset) $true}
try {
    $Key=$env:KGV_DEMO_PUBLISHABLE_KEY; if (!$Key) {$Key=$env:KGV_DEMO_ANON_KEY}
    if (!$Key -or !$env:KGV_DEMO_ADMIN_EMAIL -or !$env:KGV_DEMO_MEMBER_EMAIL) {throw 'Lokale Demo-Konfiguration fehlt (KGV_DEMO_PUBLISHABLE_KEY oder KGV_DEMO_ANON_KEY; KGV_DEMO_ADMIN_EMAIL; KGV_DEMO_MEMBER_EMAIL). Keine Geheimnisse im Bericht.'}
    if ($Key -notmatch '^sb_publishable_') {
        $Parts=$Key.Split('.'); if ($Parts.Count -ne 3) {throw 'Kein zulaessiger Publishable-/Anon-Key.'}
        $P=$Parts[1].Replace('-','+').Replace('_','/'); $P=$P.PadRight($P.Length + (4-$P.Length%4)%4,'=')
        $Claims=ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($P)))
        if ($Claims.role -ne 'anon' -or $Claims.ref -ne 'ymxhszxfutjnljiuciyj') {throw 'Kein Demo-Anon-Key.'}
    }
    if ($env:KGV_DEMO_ADMIN_EMAIL -ne 'braendy97@gmail.com' -or $env:KGV_DEMO_MEMBER_EMAIL -ne 'fr2-e2e04-990000401@example.com') {throw 'Nur die vorgesehenen Demo-Testkonten sind erlaubt.'}
    $Root=Join-Path $env:LOCALAPPDATA 'KGV'
    $Files=@(Get-ChildItem -LiteralPath $Root -File -Recurse -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match '(?i)(secret|dpapi|clixml|password|passwort)' -and $_.Name -notin @('admin.secret','mitglied.secret')
    })
    $MatchesC=@($Files | Where-Object { $_.FullName -match '(?i)990000401|fr2-e2e04|account[-_ ]?c(?:[._\\-]|$)|konto[-_ ]?c(?:[._\\-]|$)|[\\]c\.(?:secret|dpapi|clixml)' })
    if ($MatchesC.Count -eq 1) { $MemberSecretPath=$MatchesC[0].FullName }
    else {
        Write-Host 'Lokale verschluesselte Datei fuer synthetisches Konto C (990000401) auswaehlen.'
        if ($Files.Count -gt 0) {
            for ($i=0; $i -lt $Files.Count; $i++) { Write-Host ("{0}: {1}" -f ($i+1),$Files[$i].FullName) }
        }
        $Choice=Read-Host 'Nummer der Datei oder lokaler Dateipfad (leer = Abbruch; KEIN Passwort)'
        if ([string]::IsNullOrWhiteSpace($Choice)) {throw 'DPAPI-Testdatei fehlt: synthetisches Konto C nicht eindeutig gefunden.'}
        $N=0
        if ([int]::TryParse($Choice,[ref]$N)) {
            if ($N -lt 1 -or $N -gt $Files.Count) {throw 'DPAPI-Testdatei fehlt: ungueltige Auswahl.'}
            $MemberSecretPath=$Files[$N-1].FullName
        } else { $MemberSecretPath=$Choice.Trim().Trim('"') }
    }
    if (!(Test-Path -LiteralPath $MemberSecretPath -PathType Leaf)) {throw 'DPAPI-Testdatei fehlt: synthetisches Konto C.'}
    $MemberSecretPath=(Get-Item -LiteralPath $MemberSecretPath).FullName
    if ([IO.Path]::GetFileName($MemberSecretPath) -in @('admin.secret','mitglied.secret')) {throw 'Nur die separate DPAPI-Datei fuer Konto C verwenden.'}
    $Admin=Login $env:KGV_DEMO_ADMIN_EMAIL 'admin'
    $Member=Login $env:KGV_DEMO_MEMBER_EMAIL 'mitglied'
    $Target=$Member.Id
    $Accounts=@(ReadAccounts)
    $A=@($Accounts | Where-Object {$_.user_id -eq $Admin.Id -and $_.mitglied_id -eq 910001 -and $_.ist_geschuetzt})
    $M=@($Accounts | Where-Object {$_.user_id -eq $Target -and $_.mitglied_id -eq 990000401 -and !$_.ist_geschuetzt})
    Check 'Nur vorgesehene Demo-Testkonten' ($A.Count -eq 1 -and $M.Count -eq 1 -and $Admin.Id -ne $Target)
    VerifyMemberBaseline
    FixtureOwnedBy $null
    ExpectAreas 'Mitglied ohne Vorgangsmenue' @()
    $R=Rpc 'fr209_list_board_reviews' $Member.Token @{p_bearbeitung_id=$null}
    Check 'Mitglied: keine fremden Vorstandsdaten' ($R.Status -eq 200 -and @($R.Data).Count -eq 0) $R.Status
    $R=ReadFixture $Member.Token
    Check 'Mitglied: fremde Fixture unsichtbar' ($R.Status -eq 200 -and @($R.Data).Count -eq 0) $R.Status
    Denied 'Mitglied: Claim ohne Fachrecht' (Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17})
    Denied 'Mitglied: Release ohne Fachrecht' (Rpc 'fr209_release_kommunikationsvorgang' $Member.Token @{p_id=17})
    $R=Rpc 'fr209_my_communication_areas' $Admin.Token
    Check 'Admin: Vorstand in serverseitiger Bereichsliste' ($R.Status -eq 200 -and 'board' -in @($R.Data)) $R.Status
    $R=Rpc 'fr209_list_board_reviews' $Admin.Token @{p_bearbeitung_id=$null}
    Check 'Berechtigter Vorstand: vorhandene Faelle lesbar' ($R.Status -eq 200 -and @($R.Data).Count -gt 0) $R.Status
    ExpectBool 'Admin hat kein Entscheidungsrecht' (Rpc 'kann_mitgliedsaufnahme_entscheiden' $Admin.Token) $false
    $Decision=@{p_bearbeitung_id=0;p_ergebnis='ablehnen';p_weg='vorstandssitzung';p_sitzungsdatum='2026-12-03';p_begruendung=$Reason;p_aufnahmedatum=$null}
    Denied 'Vereinsamt ohne Entscheidungsrecht: kein Abschluss' (Rpc 'entscheide_mitgliedsaufnahme' $Admin.Token $Decision)
    $Changed=$true
    Grant 'druck.verwalten'
    ExpectAreas 'Altes JWT: nur Druckausgabe' @('print')
    Denied 'Druckrecht erlaubt keinen Claim' (Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17})
    RemoveTestOverrides
    ExpectAreas 'Altes JWT nach Druckentzug: leer' @()
    Grant 'vertrag.versenden'
    ExpectAreas 'Altes JWT: nur Mailausgang und Versendet' @('mail','sent')
    Denied 'Versandrecht erlaubt keinen Claim' (Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17})
    RemoveTestOverrides
    Grant 'vorgang.lesen'
    ExpectAreas 'Leserecht: sechs Lesebereiche ohne Vorstand' @('signature','documents','mail','sent','print','history')
    Denied 'Leserecht erlaubt keinen Claim' (Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17})
    $R=ReadFixture $Member.Token
    Check 'Leserecht: fremdes unzugeordnetes Objekt unsichtbar' ($R.Status -eq 200 -and @($R.Data).Count -eq 0) $R.Status
    RemoveTestOverrides
    Grant 'mitgliedschaft.entscheiden'
    ExpectBool 'Entscheidungsrecht ohne Amt reicht nicht' (Rpc 'kann_mitgliedsaufnahme_entscheiden' $Member.Token) $false
    Denied 'Entscheidungsrecht ohne Amt: kein Abschluss' (Rpc 'entscheide_mitgliedsaufnahme' $Member.Token $Decision)
    ExpectAreas 'Entscheidungsrecht ohne Amt: kein Vorstandsmenue' @()
    RemoveTestOverrides
    Grant 'vorgang.bearbeiten'
    Grant 'mitglied.lesen'
    ExpectAreas 'Bearbeitungsrecht: sechs Bereiche ohne Vorstand' @('signature','documents','mail','sent','print','history')
    $R=Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17}
    Check 'Positiver Claim der synthetischen Fixture 17' ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].id -eq 17 -and $R.Data[0].zugewiesen_an -eq $Target) $R.Status
    FixtureOwnedBy $Target
    $R=Rpc 'fr209_release_kommunikationsvorgang' $Member.Token @{p_id=17}
    Check 'Positiver Release der Fixture 17' ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].id -eq 17 -and $null -eq $R.Data[0].zugewiesen_an) $R.Status
    FixtureOwnedBy $null
    RemoveTestOverrides
    ExpectAreas 'Altes JWT nach Rechteentzug: kein Vorgangsmenue' @()
    Denied 'Altes JWT nach Entzug: Claim gesperrt' (Rpc 'fr209_claim_kommunikationsvorgang' $Member.Token @{p_id=17})
    Denied 'Altes JWT nach Entzug: Release gesperrt' (Rpc 'fr209_release_kommunikationsvorgang' $Member.Token @{p_id=17})
    VerifyMemberBaseline
    FixtureOwnedBy $null
    $Report.status='HTTP_TESTS_OK'
} catch { $Report.error='HTTP-Test abgebrochen; letzter Pruefpunkt siehe checks. ' + $(if($_.Exception.Message -match '^(Pruefung fehlgeschlagen:|Lokale Demo-Konfiguration fehlt|DPAPI-Testdatei fehlt|Kein |Nur )') {$_.Exception.Message} else {$_.Exception.GetType().Name}); $Report.status='HTTP_TESTS_FEHLER' }
finally {
    if ($Changed) {
        try {
            $R=ReadFixture $Admin.Token
            $Rows=@($R.Data)
            if ($R.Status -ne 200 -or $Rows.Count -ne 1 -or $Rows[0].dokumenttyp -ne 'ap07_close_claim_test_20261127' -or $Rows[0].status -ne 'vorbereitet' -or $Rows[0].mitglied_id -ne 990000420 -or $Rows[0].revision -ne 1) {throw 'Fixture abweichend; keine automatische Bereinigung.'}
            if ($Rows[0].zugewiesen_an -eq $Target) {
                $Release=Rpc 'fr209_release_kommunikationsvorgang' $Member.Token @{p_id=17}
                Check 'Bereinigung Fixture Release' ($Release.Status -eq 200 -and @($Release.Data).Count -eq 1 -and $null -eq $Release.Data[0].zugewiesen_an) $Release.Status
            } elseif ($null -ne $Rows[0].zugewiesen_an) {throw 'Fremder Bearbeiter; keine automatische Bereinigung.'}
            $Rows=@(ReadAccounts | Where-Object {$_.user_id -eq $Target})
            if ($Rows.Count -ne 1 -or $Rows[0].hauptrolle_code -ne 'mitglied' -or @($Rows[0].zusatzrollen).Count -ne 0) {throw 'Fremder Kontostand; keine automatische Bereinigung.'}
            if ($Rows[0].anzahl_ausnahmen -ne 0) {ExpectBool 'Bereinigung Testausnahmen' (Reset) $true}
            VerifyMemberBaseline
            FixtureOwnedBy $null
            $Report.cleanup='Testkonto und Fixture-Zuordnung wieder auf Ausgangsstand; Audit/Bearbeitungszeit bleiben erhalten'
        } catch { $Report.cleanup='FEHLER: unabhängige Kontrolle und ggf. Wiederherstellung erforderlich'; $Report.status='BEREINIGUNG_OFFEN' }
    }
    if ($Member) { try {$null=Http 'auth/v1/logout?scope=local' $Member.Token $null} catch {} }
    if ($Admin) { try {$null=Http 'auth/v1/logout?scope=local' $Admin.Token $null} catch {} }
    $Report.finishedUtc=[DateTime]::UtcNow.ToString('o')
    [IO.File]::WriteAllText($ResultPath,(ConvertTo-Json -InputObject $Report -Depth 12),[Text.UTF8Encoding]::new($false))
}
if ($Report.status -ne 'HTTP_TESTS_OK') {exit 1}

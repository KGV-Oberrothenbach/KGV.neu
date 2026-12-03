param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Url = 'https://ymxhszxfutjnljiuciyj.supabase.co'
$Report = [ordered]@{ purpose='SERIENBRIEF_HTTP_E2E'; project='ymxhszxfutjnljiuciyj'; testMemberId=990000401; status='OFFEN'; checks=@(); cleanup='nicht erforderlich'; error=$null; runId='5fcce8d7-00bc-4790-8d16-0ce912033301'; outputs=@(); mailAttempted=$false; mailConfirmed=$false }
$Admin=$null; $Member=$null; $Changed=$false; $Target=$null; $MemberSecretPath=$null
$Reason='Demo HTTP E2E Serienbrief 20261203'
function Check([string]$Name,[bool]$Pass,[int]$Http=0) {
    $Report.checks += [ordered]@{name=$Name; pass=$Pass; http=$Http}
    if (-not $Pass) { throw "Pruefung fehlgeschlagen: $Name (HTTP $Http)" }
}
function Http([string]$Path,[string]$Token,[object]$Body,[string]$Method='POST') {
    $H=@{apikey=$Key}; if ($Token) {$H.Authorization="Bearer $Token"}
    $Args=@{Uri="$Url/$Path"; Method=$Method; Headers=$H; SkipHttpErrorCheck=$true; TimeoutSec=120; ErrorAction='Stop'}
    if ($null -ne $Body) { $Args.ContentType='application/json'; $Args.Body=ConvertTo-Json -InputObject $Body -Depth 30 -Compress }
    $R=Invoke-WebRequest @Args
    $Data=$null; $Bytes=$null; $RawJson=$null; $ContentType=[string]($R.Headers['Content-Type'] -join ';')
    if ($ContentType -like 'application/pdf*') {
        if ($R.Content -is [byte[]]) { $Bytes=$R.Content } else { $Bytes=$R.RawContentStream.ToArray() }
    } elseif ($R.Content) { try {$RawJson=[string]$R.Content; $Data=ConvertFrom-Json -InputObject $RawJson -NoEnumerate -Depth 30} catch {} }
    [pscustomobject]@{Status=[int]$R.StatusCode; Data=$Data; Bytes=$Bytes; ContentType=$ContentType; RawJson=$RawJson}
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
function Edge([string]$Token,[hashtable]$Body) { Http 'functions/v1/kgv-upload-document' $Token $Body }
function Grant([string]$Code) {
    ExpectBool "Testrecht $Code gewaehren" (SetOverride $Code 'grant') $true
    Right $Code $true
}
function PdfHash([string]$Name,[object]$Response) {
    Check $Name ($Response.Status -eq 200 -and $Response.ContentType -like 'application/pdf*' -and $null -ne $Response.Bytes -and $Response.Bytes.Length -gt 5 -and [Text.Encoding]::ASCII.GetString($Response.Bytes,0,5) -eq '%PDF-') $Response.Status
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$Response.Bytes)).ToLowerInvariant()
}
function ListRun {
    $R=Rpc 'fr213_list_serial_runs' $Member.Token @{p_run=$Report.runId}
    Check 'Gespeicherter Lauf mit genau zwei Briefen' ($R.Status -eq 200 -and @($R.Data).Count -eq 2 -and @($R.Data | ForEach-Object {$_.brief_id} | Sort-Object -Unique).Count -eq 2 -and @($R.Data | Where-Object {$_.run_id -ne $Report.runId}).Count -eq 0) $R.Status
    return @($R.Data)
}
function ReadOutput([long]$Id) {
    $R=Http "rest/v1/kommunikationsvorgang?select=id,vorgangstyp,dokumenttyp,status,mitglied_id,parzelle_id,final_dokument_id,zugewiesen_an,gedruckt_am,gedruckt_von,versendet_am,versendet_von&id=eq.$Id" $Admin.Token $null 'GET'
    Check "Unabhaengige Ausgabe-Persistenz $Id" ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].id -eq $Id -and $R.Data[0].dokumenttyp -eq 'serienbrief') $R.Status
    return $R.Data[0]
}
function AssignOutput([long]$Id,[bool]$Claim) {
    $R=Rpc 'fr213_serial_assign_output' $Member.Token @{p_id=$Id;p_claim=$Claim}
    $Expected=if ($Claim) {$Target} else {$null}
    Check "Ausgabezuweisung $Id claim=$Claim" ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].id -eq $Id -and $R.Data[0].zugewiesen_an -eq $Expected) $R.Status
    $O=ReadOutput $Id
    Check "Zuweisung persistent $Id" ($O.zugewiesen_an -eq $Expected)
}
function CheckDocument([long]$Doc,[long]$MemberId,[long]$OutputId) {
    $R=Http "rest/v1/dokument?select=id,mitglied_id,parzelle_id,mime_type,size_bytes,source_kommunikationsvorgang_id,source_revision,archiviert_at&id=eq.$Doc" $Admin.Token $null 'GET'
    Check "Archivdokument $Doc unabhaengig gelesen" ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].id -eq $Doc -and $R.Data[0].mitglied_id -eq $MemberId -and $null -eq $R.Data[0].parzelle_id -and $R.Data[0].mime_type -eq 'application/pdf' -and $R.Data[0].size_bytes -gt 5 -and $R.Data[0].source_revision -eq 1 -and $R.Data[0].source_kommunikationsvorgang_id -gt 0 -and $null -eq $R.Data[0].archiviert_at) $R.Status
    $G=ReadOutput ([long]$R.Data[0].source_kommunikationsvorgang_id)
    Check 'Dokumententstehung und Ausgabe sind eindeutig verknuepft' ($G.id -ne $OutputId -and $G.vorgangstyp -eq 'dokument_erzeugung' -and $G.status -eq 'erledigt' -and $G.mitglied_id -eq $MemberId -and $G.final_dokument_id -eq $Doc)
}
$AllowedRights=@('serienbrief.erstellen','auswertung.lesen','export.ausfuehren','zaehler.lesen','mitglied.lesen','parzelle.lesen','druck.verwalten','vertrag.versenden')
try {
    $Repo='C:\Programmieren\KGV\KGV.neu'
    $Head=git -C $Repo rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $Head -ne '23429add6c10d8ae4cebbc793058ec17d7a61c8f') {throw 'Git-Basis stimmt nicht.'}
    $Branch=git -C $Repo branch --show-current
    if ($LASTEXITCODE -ne 0 -or $Branch -ne 'main') {throw 'Git-Branch stimmt nicht.'}
    $Tree=git -C $Repo write-tree
    if ($LASTEXITCODE -ne 0 -or $Tree -ne '88b7f146e00a96537d534c01764737165d99cc12') {throw 'Getesteter Index-Tree stimmt nicht.'}
    git -C $Repo diff --quiet
    if ($LASTEXITCODE -ne 0) {throw 'Nicht gestagte Aenderungen gefunden.'}
    git -C $Repo diff --cached --check
    if ($LASTEXITCODE -ne 0) {throw 'Git-Diff-Pruefung fehlgeschlagen.'}
    $Remote=git -C $Repo ls-remote --exit-code origin refs/heads/main
    if ($LASTEXITCODE -ne 0 -or ($Remote -split '\s+')[0] -ne $Head) {throw 'Git-Remote stimmt nicht.'}
    $Untracked=@(git -C $Repo ls-files --others --exclude-standard)
    if ($LASTEXITCODE -ne 0 -or $Untracked.Count -ne 0) {throw 'Nicht gestagte Dateien gefunden.'}
    $Report['indexTree']=$Tree
    $Key='sb_publishable_ar5R_6j8MUkW8-zAJzxwIQ_77rBe6U-'
    if (!$Key) {throw 'Lokale Demo-Konfiguration fehlt (KGV_DEMO_PUBLISHABLE_KEY oder KGV_DEMO_ANON_KEY; KGV_DEMO_ADMIN_EMAIL; KGV_DEMO_MEMBER_EMAIL). Keine Geheimnisse im Bericht.'}
    if ($Key -notmatch '^sb_publishable_') {
        $Parts=$Key.Split('.'); if ($Parts.Count -ne 3) {throw 'Kein zulaessiger Publishable-/Anon-Key.'}
        $P=$Parts[1].Replace('-','+').Replace('_','/'); $P=$P.PadRight($P.Length + (4-$P.Length%4)%4,'=')
        $Claims=ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($P)))
        if ($Claims.role -ne 'anon' -or $Claims.ref -ne 'ymxhszxfutjnljiuciyj') {throw 'Kein Demo-Anon-Key.'}
    }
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
    $Admin=Login 'braendy97@gmail.com' 'admin'
    $Member=Login 'fr2-e2e04-990000401@example.com' 'mitglied'
    $Target=$Member.Id
    $Accounts=@(ReadAccounts)
    $A=@($Accounts | Where-Object {$_.user_id -eq $Admin.Id -and $_.mitglied_id -eq 910001 -and $_.ist_geschuetzt})
    $M=@($Accounts | Where-Object {$_.user_id -eq $Target -and $_.mitglied_id -eq 990000401 -and !$_.ist_geschuetzt})
    Check 'Nur vorgesehene Demo-Testkonten' ($A.Count -eq 1 -and $M.Count -eq 1 -and $Admin.Id -ne $Target)
    VerifyMemberBaseline
    $Template=@{vorlagenName='FR213-SB-E2E';betreff='DEMO TEST - Zaehler {{zaehlernummer}}';anredeModus='briefanrede';htmlInhalt='<p><strong>Nur ein synthetischer Demo-Testbrief.</strong></p><p>Zaehler {{zaehlernummer}}, Garten {{parzelle}}. Termin: {{termin}}.</p><ul><li>Kein echter Vereinsvorgang.</li><li>Test von PDF, Archiv und Ausgabe.</li></ul>';freieFelder=@(@{schluessel='termin';anzeigename='Testtermin';typ='date';pflicht=$true;sortierung=1})}
    $Request=@{action='serienbrief_begin';run_id=$Report.runId;export_key='zaehler_eichfaelligkeit';parameters=@{p_medium='strom'};row_keys=@(('0'*64));vorlage=$Template;werte=@{termin='2027-03-31'}}
    Denied 'Mitglied ohne Serienbriefrecht: Lauf verboten' (Edge $Member.Token $Request)
    Denied 'Anonym: Lauf verboten' (Edge '' $Request)
    $R=Rpc 'fr213_list_serial_runs' $Member.Token @{p_run=$Report.runId}
    Check 'Ohne Serienbriefrecht keine Laufdaten' ($R.Status -eq 200 -and @($R.Data).Count -eq 0) $R.Status
    $Changed=$true
    foreach ($Code in $AllowedRights[0..5]) { Grant $Code }
    Right 'vorgang.bearbeiten' $false
    Right 'dokument.verwalten' $false
    Right 'druck.verwalten' $false
    Right 'vertrag.versenden' $false
    $R=Rpc 'rpc_execute_export' $Member.Token @{p_export_key='zaehler_eichfaelligkeit';p_parameters=@{p_medium='strom'}}
    Check 'Autorisierter Zaehlerexport' ($R.Status -eq 200 -and $null -ne $R.Data) $R.Status
    $Rows=@($R.Data | Where-Object { $_.PSObject.Properties.Name -contains 'mitglied_id' -and $_.mitglied_id -in @(990003301,990003302) })
    Check 'Ausschliesslich zwei synthetische Empfaenger ausgewaehlt' ($Rows.Count -eq 2)
    $HashFile=Join-Path $PSScriptRoot 'hash-rows.mjs'
    $Hashes=$R.RawJson | & node $HashFile
    if ($LASTEXITCODE -ne 0) {throw 'Export-Fingerprint-Pruefung fehlgeschlagen.'}
    $HashRows=ConvertFrom-Json -InputObject ($Hashes -join '') -NoEnumerate
    Check 'Eindeutige Export-Fingerprints' (@($HashRows).Count -eq 2 -and $HashRows[0].memberId -eq 990003301 -and $HashRows[1].memberId -eq 990003302 -and @($HashRows | Where-Object {$_.rowKey -notmatch '^[0-9a-f]{64}$'}).Count -eq 0)
    $Request.row_keys=@($HashRows | ForEach-Object {$_.rowKey})
    $Forged=$Request.Clone();$Forged.run_id='5fcce8d7-00bc-4790-8d16-0ce912033399';$Forged.row_keys=@(('0'*64))
    $R=Edge $Member.Token $Forged
    Check 'Manipulierter Export-Fingerprint abgewiesen' ($R.Status -eq 409) $R.Status
    $R=Edge $Member.Token $Request
    Check 'Positiver Serienbrieflauf' ($R.Status -eq 200 -and $R.Data.run_id -eq $Report.runId) $R.Status
    $First=@(ListRun)
    $R=Edge $Member.Token $Request
    Check 'Wiederholung derselben Lauf-ID' ($R.Status -eq 200 -and $R.Data.run_id -eq $Report.runId) $R.Status
    $Again=@(ListRun)
    Check 'Keine doppelten Briefe bei Wiederholung' ((@($First.brief_id | Sort-Object) -join ',') -eq (@($Again.brief_id | Sort-Object) -join ','))
    $Modified=$Request.Clone();$Modified.vorlage=$Template.Clone();$Modified.vorlage.betreff='Unzulaessige Aenderung'
    $R=Edge $Member.Token $Modified
    Check 'Eingefrorener Lauf lehnt abweichenden Inhalt ab' ($R.Status -in @(403,409)) $R.Status
    $R=Rpc 'fr213_serial_history' $Member.Token
    Check 'Laufhistorie zur Wiederaufnahme' ($R.Status -eq 200 -and @($R.Data | Where-Object {$_.run_id -eq $Report.runId -and $_.anzahl -eq 2}).Count -eq 1) $R.Status
    $R=Rpc 'fr213_list_serial_runs' $Admin.Token @{p_run=$Report.runId}
    Check 'Anderes Konto sieht keine privaten Laufdaten' ($R.Status -eq 200 -and @($R.Data).Count -eq 0) $R.Status
    foreach ($Entry in @(@{name='Druck FR213-SB-E2E';member=990003301;route='druck'},@{name='Mail FR213-SB-E2E';member=990003302;route='mail'})) {
        $Match=@($Again | Where-Object {$_.recipient_name -eq $Entry.name})
        Check "Exakter synthetischer Empfaenger $($Entry.route)" ($Match.Count -eq 1)
        $Letter=[string]$Match[0].brief_id
        Denied 'Fremder Brief: PDF verweigert' (Edge $Admin.Token @{action='serienbrief_preview';letter_id=$Letter})
        Denied 'Fremder Brief: Archivierung verweigert' (Edge $Admin.Token @{action='serienbrief_archive';letter_id=$Letter})
        $Hash=PdfHash "Verbindliche PDF-Vorschau $($Entry.route)" (Edge $Member.Token @{action='serienbrief_preview';letter_id=$Letter})
        $Hash2=PdfHash 'PDF-Vorschau erneut' (Edge $Member.Token @{action='serienbrief_preview';letter_id=$Letter})
        Check 'Vorschau byteidentisch' ($Hash -eq $Hash2)
        $Before=@(ListRun | Where-Object {$_.brief_id -eq $Letter})
        Check 'Vorschau erzeugt keinen Archiv- oder Ausgabeauftrag' ($Before.Count -eq 1 -and $Before[0].document_id -eq $Match[0].document_id -and $Before[0].output_id -eq $Match[0].output_id)
        $R=Edge $Member.Token @{action='serienbrief_archive';letter_id=$Letter}
        Check "Echte Drive-Archivierung $($Entry.route)" ($R.Status -eq 200 -and $R.Data.letter_id -eq $Letter -and $R.Data.document_id -gt 0 -and $R.Data.output_id -gt 0) $R.Status
        $Doc=[long]$R.Data.document_id;$Output=[long]$R.Data.output_id
        $Report.outputs += [ordered]@{letterId=$Letter;memberId=$Entry.member;documentId=$Doc;outputId=$Output;route=$Entry.route;sha256=$Hash;dispatchId=$null}
        $R=Edge $Member.Token @{action='serienbrief_archive';letter_id=$Letter}
        Check 'Archiv-Retry mit identischen Objekt-IDs' ($R.Status -eq 200 -and $R.Data.document_id -eq $Doc -and $R.Data.output_id -eq $Output) $R.Status
        $ArchivedHash=PdfHash 'Archiv-PDF erneut von Drive lesen' (Edge $Member.Token @{action='serienbrief_preview';letter_id=$Letter})
        Check 'Vorschau und Archiv-PDF SHA256 identisch' ($ArchivedHash -eq $Hash)
        CheckDocument $Doc $Entry.member $Output
        $O=ReadOutput $Output
        Check 'Ausgabeweg und Objektbezug persistent' ($O.vorgangstyp -eq $Entry.route -and $O.mitglied_id -eq $Entry.member -and $O.parzelle_id -eq $Entry.member -and $O.final_dokument_id -eq $Doc)
        Check 'Archivierung hat nicht versendet oder gedruckt (neuer Lauf)' (($null -ne $Match[0].document_id) -or ($O.status -eq $(if ($Entry.route -eq 'mail') {'mail_bereit'} else {'druck_bereit'}) -and $null -eq $O.zugewiesen_an -and $null -eq $O.gedruckt_am -and $null -eq $O.versendet_am))
        Denied 'Ausgabe ohne Spezialrecht: Uebernahme verweigert' (Rpc 'fr213_serial_assign_output' $Member.Token @{p_id=$Output;p_claim=$true})
        Denied 'Ausgabe ohne Spezialrecht: PDF verweigert' (Edge $Member.Token @{action='serienbrief_output_download';output_id=$Output})
    }
    $P=@($Report.outputs | Where-Object {$_.route -eq 'druck'})[0]
    $Mail=@($Report.outputs | Where-Object {$_.route -eq 'mail'})[0]
    Denied 'Druckabschluss ohne Druckrecht' (Rpc 'fr213_complete_print' $Member.Token @{p_id=$P.outputId})
    Grant 'druck.verwalten'
    Denied 'Druckrecht erlaubt keine Mailuebernahme' (Rpc 'fr213_serial_assign_output' $Member.Token @{p_id=$Mail.outputId;p_claim=$true})
    $O=ReadOutput $P.outputId
    if ($O.status -eq 'druck_bereit') {
        AssignOutput $P.outputId $true
        AssignOutput $P.outputId $true
        AssignOutput $P.outputId $false
        Denied 'Freigegebenes PDF ohne Zuweisung verweigert' (Edge $Member.Token @{action='serienbrief_output_download';output_id=$P.outputId})
        AssignOutput $P.outputId $true
    } else {Check 'Wiederaufnahme bestaetigter Druckausgabe' ($O.status -eq 'erledigt' -and $O.gedruckt_von -eq $Target -and $O.zugewiesen_an -eq $Target -and $null -ne $O.gedruckt_am)}
    $Hash=PdfHash 'Zugewiesenes Druck-PDF herunterladen' (Edge $Member.Token @{action='serienbrief_output_download';output_id=$P.outputId})
    Check 'Druck-PDF stimmt mit Archiv ueberein' ($Hash -eq $P.sha256)
    $R=Rpc 'fr213_complete_print' $Member.Token @{p_id=$P.outputId}
    Check 'Positiver simulierter Druckabschluss ohne allgemeines Bearbeitungsrecht' ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].status -eq 'erledigt' -and $R.Data[0].gedruckt_von -eq $Target -and $null -ne $R.Data[0].gedruckt_am) $R.Status
    $Stamp=$R.Data[0].gedruckt_am
    $R=Rpc 'fr213_complete_print' $Member.Token @{p_id=$P.outputId}
    Check 'Druckabschluss-Retry ohne erneuten Zeitstempel' ($R.Status -eq 200 -and @($R.Data).Count -eq 1 -and $R.Data[0].gedruckt_am -eq $Stamp) $R.Status
    $O=ReadOutput $P.outputId
    Check 'Druckabschluss persistent' ($O.status -eq 'erledigt' -and $O.gedruckt_von -eq $Target -and $O.gedruckt_am -eq $Stamp)
    Grant 'vertrag.versenden'
    $O=ReadOutput $Mail.outputId
    if ($O.status -eq 'mail_bereit') {AssignOutput $Mail.outputId $true}
    else {Check 'Mail-Wiederaufnahme: kein unklarer SMTP-Status' ($O.status -eq 'erledigt' -and $O.versendet_von -eq $Target -and $null -ne $O.versendet_am -and $O.zugewiesen_an -eq $Target)}
    $Hash=PdfHash 'Zugewiesenes Mail-PDF herunterladen' (Edge $Member.Token @{action='serienbrief_output_download';output_id=$Mail.outputId})
    Check 'Mail-Anhang stimmt mit Archiv ueberein' ($Hash -eq $Mail.sha256)
    $R=Rpc 'fr213_serial_dispatch_id' $Member.Token @{p_id=$Mail.outputId}
    Check 'Versandinstanz persistent zugeordnet' ($R.Status -eq 200 -and $R.Data -gt 0) $R.Status
    $Dispatch=[long]$R.Data;$Mail.dispatchId=$Dispatch
    Denied 'Fremdes Konto: Mailversand nicht freigegeben' (Http 'functions/v1/kgv-send-contract-documents' $Admin.Token @{versandinstanz_id=$Dispatch})
    $O=ReadOutput $Mail.outputId
    if ($O.status -eq 'mail_bereit') {
        # Only the deployed Demo handler with compulsory SMTP_TEST_RECIPIENT redirect is used.
        $Report.mailAttempted=$true
        $R=Http 'functions/v1/kgv-send-contract-documents' $Member.Token @{versandinstanz_id=$Dispatch}
        Check 'Positiver Demo-SMTP-Testversand' ($R.Status -eq 200 -and $R.Data.success -eq $true -and $R.Data.versandinstanz_id -eq $Dispatch -and $R.Data.fehlgeschlagen -eq 0) $R.Status
    }
    $O=ReadOutput $Mail.outputId
    Check 'Mailabschluss persistent' ($O.status -eq 'erledigt' -and $O.versendet_von -eq $Target -and $null -ne $O.versendet_am)
    $Report.mailConfirmed=$true
    Denied 'Doppelversand derselben Instanz verhindert' (Http 'functions/v1/kgv-send-contract-documents' $Member.Token @{versandinstanz_id=$Dispatch})
    $All=@(ListRun)
    Check 'Genau zwei vollstaendig archivierte und abgeschlossene Briefe' (@($All | Where-Object {$_.document_id -gt 0 -and $_.output_id -gt 0 -and $_.output_status -eq 'erledigt'}).Count -eq 2)
    $R=Rpc 'fr213_serial_history' $Member.Token
    Check 'Laufhistorie zeigt zwei archivierte Briefe' ($R.Status -eq 200 -and @($R.Data | Where-Object {$_.run_id -eq $Report.runId -and $_.anzahl -eq 2 -and $_.fertig -eq 2}).Count -eq 1) $R.Status
    ExpectBool 'Testausnahmen entfernen' (Reset) $true
    VerifyMemberBaseline
    Denied 'Alter JWT nach Entzug: Archiv-PDF verweigert' (Edge $Member.Token @{action='serienbrief_preview';letter_id=$P.letterId})
    Denied 'Alter JWT nach Entzug: Ausgabe-PDF verweigert' (Edge $Member.Token @{action='serienbrief_output_download';output_id=$P.outputId})
    Denied 'Alter JWT nach Entzug: Druckabschluss verweigert' (Rpc 'fr213_complete_print' $Member.Token @{p_id=$P.outputId})
    $Report.status='HTTP_TESTS_OK'
} catch {
    $Report.error='HTTP-Test abgebrochen; letzter Pruefpunkt siehe checks. ' + $(if($_.Exception.Message -match '^(Pruefung fehlgeschlagen:|Lokale Demo-Konfiguration fehlt|DPAPI-Testdatei fehlt|Kein |Nur |Git-|Getesteter Index|Nicht gestagte|Export-Fingerprint)') {$_.Exception.Message} else {$_.Exception.GetType().Name});$Report.status='HTTP_TESTS_FEHLER'
} finally {
    if ($Changed) {
        try {
            $Rows=@(ReadAccounts | Where-Object {$_.user_id -eq $Target})
            if ($Rows.Count -ne 1 -or $Rows[0].hauptrolle_code -ne 'mitglied' -or @($Rows[0].zusatzrollen).Count -ne 0) {throw 'Fremder Zustand; keine automatische Bereinigung.'}
            $R=Rpc 'ap02_preview_effective_rights' $Member.Token
            if ($R.Status -ne 200) {throw 'Rechtezustand unklar.'}
            $Granted=@($R.Data | Where-Object {$_.erlaubt})
            if (@($Granted | Where-Object {$_.code -notin $AllowedRights}).Count -ne 0 -or $Rows[0].anzahl_ausnahmen -ne $Granted.Count -or @($R.Data | Where-Object {$_.individuell_entzogen}).Count -ne 0) {throw 'Unerwartete Ausnahmen; keine automatische Bereinigung.'}
            if ($Rows[0].anzahl_ausnahmen -ne 0) {ExpectBool 'Bereinigung Testausnahmen' (Reset) $true}
            VerifyMemberBaseline
            $Report.cleanup='Konto C wieder auf Ausgangsstand; synthetische Testdaten, Lauf, Dokumente, Ausgaben und Audit bleiben erhalten'
        } catch { $Report.cleanup='FEHLER: unabhängige Kontrolle und ggf. Wiederherstellung erforderlich';$Report.status='BEREINIGUNG_OFFEN' }
    }
    if ($Member) {try {$null=Http 'auth/v1/logout?scope=local' $Member.Token $null} catch {}}
    if ($Admin) {try {$null=Http 'auth/v1/logout?scope=local' $Admin.Token $null} catch {}}
    $Report.finishedUtc=[DateTime]::UtcNow.ToString('o')
    [IO.File]::WriteAllText($ResultPath,(ConvertTo-Json -InputObject $Report -Depth 12),[Text.UTF8Encoding]::new($false))
}
if ($Report.status -ne 'HTTP_TESTS_OK') {exit 1}

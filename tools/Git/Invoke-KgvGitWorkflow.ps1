param(
    [Parameter(Mandatory)]
    [ValidateSet('AwrPreflight','AwrFinalize','AwrVerify','Cpt')]
    [string]$Mode,

    [string]$ExpectedBranch,

    [string]$ExpectedHead,

    [string]$Message
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

$Repo = 'C:\Programmieren\KGV\KGV.neu'
$Access = Join-Path $env:LOCALAPPDATA `
    'KGV\GitHubCLI\KgvGitAccess.ps1'

$Report = [ordered]@{
    purpose = 'KGV_GIT_WORKFLOW'
    mode = $Mode
    status = 'OFFEN'
    branch = $null
    commit = $null
    remoteCommit = $null
    pushed = $false
    error = $null
}

$ExitCode = 1

try {
    if (
        $env:COMPUTERNAME -ne 'PC-WZ' -or
        [Environment]::UserName -ne 'Andreas' -or
        $PSVersionTable.PSVersion.Major -ne 7
    ) {
        throw 'Falsche KGV-Arbeitsumgebung'
    }

    if (-not (Test-Path -LiteralPath $Access)) {
        throw 'KGV PAT-Zugang fehlt'
    }

    . $Access

    $AllowedPaths = @()

    if ($Mode -eq 'Cpt') {
        # Nur lokale Bestandsaufnahme, kein Remote-Zugriff.
        $GitExe = (
            Get-Command git.exe -CommandType Application |
                Select-Object -First 1
        ).Source

        $UnsafeEnvironment = @(
            Get-ChildItem Env: | Where-Object {
                $_.Name -match '^GIT_' -and
                $_.Name -notmatch '^GIT_(TRACE.*|CURL_VERBOSE|OPTIONAL_LOCKS|CONFIG_GLOBAL|TERMINAL_PROMPT)$'
            }
        )

        if ($UnsafeEnvironment.Count -gt 0) {
            throw 'Fremde Git-Umgebung'
        }

        $ExpectedBranch = (
            & $GitExe -C $Repo branch --show-current 2>$null |
                Out-String
        ).Trim()

        if ($LASTEXITCODE -ne 0 -or -not $ExpectedBranch) {
            throw 'Arbeitsbranch nicht ermittelbar'
        }

        $ExpectedHead = (
            & $GitExe -C $Repo rev-parse HEAD 2>$null |
                Out-String
        ).Trim()

        if ($LASTEXITCODE -ne 0) {
            throw 'HEAD nicht ermittelbar'
        }

        $Untracked = @(
            & $GitExe -C $Repo ls-files `
                --others --exclude-standard 2>$null
        )

        if ($LASTEXITCODE -ne 0) {
            throw 'Dateibestand nicht ermittelbar'
        }

        if (@($Untracked | Where-Object {$_}).Count -gt 0) {
            throw 'Ungetrackte Dateien vorhanden; CPT gesperrt'
        }

        $AllowedPaths = @(
            foreach ($Arguments in @(
                ,@('diff','--no-renames','--name-only')
                ,@('diff','--cached','--no-renames','--name-only')
            )) {
                $Result = & $GitExe -C $Repo @Arguments 2>$null

                if ($LASTEXITCODE -ne 0) {
                    throw 'Dateiaenderungen nicht ermittelbar'
                }

                $Result
            }
        ) | Where-Object {$_} | Sort-Object -Unique

        $AllowedPaths = @($AllowedPaths)
    }

    if ($Mode -eq 'AwrFinalize') {
        $AllowedPaths = @('KGV.Maui/KGV.Maui.csproj')
    }

    if (
        -not $ExpectedBranch -or
        $ExpectedHead -cnotmatch '^[a-f0-9]{40}$'
    ) {
        throw 'Branch oder erwarteter HEAD ungueltig'
    }

    Invoke-KgvGitContext `
        -ExpectedBranch $ExpectedBranch `
        -ExpectedHead $ExpectedHead `
        -AllowedDirtyPaths $AllowedPaths `
        -Action {

        $Report.branch = $KgvBranch
        $Report.commit = $KgvStartHead

        if ($Mode -in @('AwrPreflight','AwrVerify')) {
            if ((Invoke-KgvGit @(
                'status','--porcelain'
            )) -ne '') {
                throw 'Arbeitsbaum nicht sauber'
            }

            $Remote = Invoke-KgvApi (
                "repos/KGV-Oberrothenbach/KGV.neu/git/ref/heads/$KgvBranch"
            )

            if ($Remote.object.sha -cne $KgvStartHead) {
                throw 'Lokaler und veroeffentlichter Commit unterscheiden sich'
            }

            $Report.remoteCommit = $Remote.object.sha

            if (
                $Mode -eq 'AwrPreflight' -and
                $KgvBranch -eq 'main'
            ) {
                $Approval = Read-Host `
                    'AWR auf main starten? [J/N]'

                if ($Approval -ine 'J') {
                    throw 'Keine Freigabe fuer main'
                }
            }

            $Report.status = 'KGV_PREFLIGHT_VERIFIED'
            return
        }

        $AllowMain = $false

        if ($KgvBranch -eq 'main') {
            $Approved = if ($Mode -eq 'AwrFinalize') {
                (Read-Host 'Commit und Push nach main freigeben? [J/N]') -ieq 'J'
            } else {
                (Read-Host 'Commit und Push nach main freigeben: MAIN eingeben') -ceq 'MAIN'
            }

            if (-not $Approved) {
                throw 'Keine Freigabe fuer main'
            }

            $AllowMain = $true
        }

        $CommitPaths = @(Get-KgvChangedPaths)
        $CommitMessage = $Message

        if ($Mode -eq 'Cpt') {
            if ($CommitPaths.Count -eq 0) {
                $Remote = Invoke-KgvApi (
                    "repos/KGV-Oberrothenbach/KGV.neu/git/ref/heads/$KgvBranch"
                )

                if ($Remote.object.sha -cne $KgvStartHead) {
                    throw 'Kein Commit noetig, aber Remote weicht ab'
                }

                $Report.remoteCommit = $Remote.object.sha
                $Report.status = 'KGV_NO_CHANGES_VERIFIED'
                return
            }

            Write-Host ''
            Write-Host "Gepruefter Branch: $KgvBranch"
            Write-Host 'Dateien fuer den Commit:'

            foreach ($Path in $CommitPaths) {
                Write-Host "  $Path"
            }

            $CommitMessage = Read-Host 'Commit-Nachricht'

            if ([string]::IsNullOrWhiteSpace($CommitMessage)) {
                throw 'Commit-Nachricht fehlt'
            }

            $Approval = Read-Host `
                'Sind die erforderlichen Tests erfolgreich? JA eingeben'

            if ($Approval -cne 'JA') {
                throw 'Keine Testfreigabe'
            }
        }
        else {
            if (
                $CommitPaths.Count -ne 1 -or
                $CommitPaths[0] -cne 'KGV.Maui/KGV.Maui.csproj'
            ) {
                throw 'Unerwartete AWR-Dateiaenderungen'
            }

            if ([string]::IsNullOrWhiteSpace($CommitMessage)) {
                throw 'AWR Commit-Nachricht fehlt'
            }
        }

        $Result = Complete-KgvDevelopmentBlock `
            -Message $CommitMessage `
            -Paths $CommitPaths `
            -TestsPassed `
            -AllowMain:$AllowMain

        $Report.commit = $Result.commit
        $Report.remoteCommit = $Result.remoteCommit
        $Report.pushed = $true
        $Report.status = $Result.status
    }

    $ExitCode = 0
}
catch {
    $Failure = $_
    $Report.status = 'KGV_GIT_WORKFLOW_FEHLER'

    $Report.error = [ordered]@{
        type = $Failure.Exception.GetType().Name
        line = $Failure.InvocationInfo.ScriptLineNumber
        category = [string]$Failure.CategoryInfo.Category
        message = 'Git-Sicherheitspruefung oder Git-Abschluss fehlgeschlagen'
    }

    # Keine Zugangsdaten oder nativen Credential-Ausgaben protokollieren.
    Write-Host $Report.error.message -ForegroundColor Red
}
finally {
    $Report.finishedUtc = [DateTime]::UtcNow.ToString('o')

    $Json = ConvertTo-Json -InputObject $Report -Depth 10
    Write-Host $Json

    # AWR besitzt bereits einen eigenen Abschlusssound.
    if ($Mode -eq 'Cpt') {
        try {
            Set-Clipboard -Value $Json
        } catch {
            Write-Warning 'Zwischenablage fehlgeschlagen'
        }

        $Player = $null

        try {
            $Player = [System.Media.SoundPlayer]::new(
                'C:\Users\Andreas\Music\phantom_oper_benachrichtigung.wav'
            )
            $Player.PlaySync()
        }
        catch {
            try { [Console]::Beep(1000,500) } catch {}
        }
        finally {
            if ($null -ne $Player) {
                $Player.Dispose()
            }
        }
    }
}

exit $ExitCode

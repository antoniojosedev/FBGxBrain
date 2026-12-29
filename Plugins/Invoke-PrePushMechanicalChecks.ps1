[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$BaseRef = 'origin/main',

    [string]$UpstreamRef = 'upstream/main',

    [int]$ArtifactRetentionDays = 7,

    [switch]$AsJson
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:Phases = [System.Collections.Generic.List[object]]::new()
$script:BlockedReasons = [System.Collections.Generic.List[string]]::new()
$script:Advisories = [System.Collections.Generic.List[object]]::new()
$script:TempRoot = if ([string]::IsNullOrWhiteSpace($env:TEMP)) { [System.IO.Path]::GetTempPath() } else { $env:TEMP }
$script:LogRoot = Join-Path $script:TempRoot ('gxbrain-pre-push-' + [guid]::NewGuid().ToString('N'))

function Protect-PrePushText {
    param([AllowNull()][string]$Line)

    if ([string]::IsNullOrEmpty($Line)) { return '' }
    $redacted = $Line
    $redacted = [regex]::Replace($redacted, '(?i)(Authorization\s*:\s*Bearer\s+)[^\s''"]+', '$1[REDACTED]')
    $redacted = [regex]::Replace($redacted, '\b(gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})\b', '[REDACTED_GH_TOKEN]')
    $redacted = [regex]::Replace($redacted, '(?i)((?:Password|Pwd)\s*=\s*)[^;"''\s]+', '$1[REDACTED]')
    return $redacted
}

function Write-PhaseLog {
    param(
        [Parameter(Mandatory)]
        [string]$PhaseName,

        [AllowEmptyCollection()]
        [string[]]$Lines = @()
    )

    if ($Lines.Count -eq 0) { return $null }
    if (-not (Test-Path -LiteralPath $script:LogRoot -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $script:LogRoot -Force)
    }

    $slug = $PhaseName -replace '[^A-Za-z0-9_.-]', '-'
    $path = Join-Path $script:LogRoot "$slug.log"
    $suffix = 2
    while (Test-Path -LiteralPath $path -PathType Leaf) {
        $path = Join-Path $script:LogRoot "$slug-$suffix.log"
        $suffix++
    }

    $cleanLines = @($Lines | ForEach-Object { Protect-PrePushText -Line $_ })
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText(
        $path,
        (($cleanLines -join [Environment]::NewLine) + [Environment]::NewLine),
        $utf8NoBom
    )
    return $path
}

function Remove-StalePrePushArtifacts {
    param(
        [string]$RootDir,
        [int]$RetentionDays
    )

    if ([string]::IsNullOrWhiteSpace($RootDir) -or $RetentionDays -lt 0) { return }
    if (-not (Test-Path -LiteralPath $RootDir -PathType Container)) { return }

    $cutoff = [DateTime]::UtcNow.AddDays(-1 * $RetentionDays)
    foreach ($item in @(Get-ChildItem -LiteralPath $RootDir -Filter 'gxbrain-pre-push-*' -Force -ErrorAction SilentlyContinue)) {
        if ($item.LastWriteTimeUtc -ge $cutoff) { continue }
        try {
            Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
        } catch {
            # Best-effort pruning; ignore locked artifacts.
        }
    }
}

function Add-Phase {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet('pass', 'blocked', 'skipped')]
        [string]$Status,

        [string]$Detail = '',

        [AllowNull()]
        [string]$OutputPath = $null,

        [AllowEmptyCollection()]
        [object[]]$Advisories = @(),

        [AllowEmptyCollection()]
        [string[]]$Blocking = @(),

        [AllowEmptyCollection()]
        [string[]]$NoiseLines = @()
    )

    [void]$script:Phases.Add([pscustomobject][ordered]@{
        name = $Name
        status = $Status
        detail = $Detail
        outputPath = $OutputPath
        advisories = @($Advisories)
        blocking = @($Blocking)
        noiseLines = @($NoiseLines)
    })
}

function Add-BlockedReason {
    param([Parameter(Mandatory)][string]$Message)
    [void]$script:BlockedReasons.Add($Message)
}

function Invoke-GitCapture {
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$UseCLocale
    )

    $hadLcAll = Test-Path Env:LC_ALL
    $previousLcAll = if ($hadLcAll) { $env:LC_ALL } else { $null }
    try {
        if ($UseCLocale) { $env:LC_ALL = 'C' }
        $output = @(& git -C $script:RepoRoot @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
        $lines = @($output | ForEach-Object { [string]$_ })
        return [pscustomobject]@{
            ExitCode = $exitCode
            Lines = $lines
        }
    } finally {
        if ($UseCLocale) {
            if ($hadLcAll) {
                $env:LC_ALL = $previousLcAll
            } else {
                Remove-Item Env:LC_ALL -ErrorAction SilentlyContinue
            }
        }
    }
}

function New-WhitespaceAdvisory {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Line,
        [Parameter(Mandatory)][string]$Reason
    )

    $normalizedPath = if ($Path.Length -ge 2 -and $Path.StartsWith('"') -and $Path.EndsWith('"')) {
        $Path.Substring(1, $Path.Length - 2)
    } else {
        $Path.Replace('\', '/')
    }

    return [pscustomobject][ordered]@{
        path = $normalizedPath
        line = [int]$Line
        reason = $Reason
    }
}

function Get-WhitespaceClassification {
    param([AllowNull()][string[]]$Lines)

    $advisories = [System.Collections.Generic.List[object]]::new()
    $blocking = [System.Collections.Generic.List[string]]::new()
    $noiseLines = [System.Collections.Generic.List[string]]::new()
    $pending = $false

    foreach ($rawLine in @($Lines)) {
        $line = [string]$rawLine
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        $record = [regex]::Match($line, '^(?<path>"?.+?"?):(?<line>\d+): (?<reason>.*)$')
        if ($record.Success) {
            $pending = $false
            $reason = $record.Groups['reason'].Value
            if ($reason -ceq 'trailing whitespace.') {
                [void]$advisories.Add((New-WhitespaceAdvisory -Path $record.Groups['path'].Value -Line $record.Groups['line'].Value -Reason 'trailing whitespace'))
                $pending = $true
            } elseif ($reason -ceq 'new blank line at EOF.') {
                [void]$advisories.Add((New-WhitespaceAdvisory -Path $record.Groups['path'].Value -Line $record.Groups['line'].Value -Reason 'new blank line at EOF'))
            } elseif ($reason -ceq 'space before tab in indent.') {
                [void]$blocking.Add($line)
                $pending = $true
            } elseif ($reason -ceq 'leftover conflict marker') {
                [void]$blocking.Add($line)
            } else {
                # Razão não reconhecida: falha fechada.
                [void]$blocking.Add($line)
            }
            continue
        }

        if ($pending -and $line -cmatch '^\+') {
            $pending = $false
            continue
        }

        if ($line -cmatch "^(?i)warning: in the working copy of '.+', (LF will be replaced by CRLF|CRLF will be replaced by LF) the next time Git touches it$") {
            [void]$noiseLines.Add($line)
            continue
        }

        [void]$blocking.Add($line)
        $pending = $false
    }

    return [pscustomobject]@{
        Advisories = $advisories.ToArray()
        Blocking = $blocking.ToArray()
        NoiseLines = $noiseLines.ToArray()
    }
}

function Add-DiffCheckPhase {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [string[]]$ExtraArguments = @()
    )

    $gitArgs = @(
        '-c', 'color.ui=never',
        '-c', 'core.quotePath=false',
        '-c', 'core.whitespace=blank-at-eol,blank-at-eof,space-before-tab',
        'diff', '--check', '--no-color'
    )
    if ($ExtraArguments.Count -gt 0) {
        $gitArgs += $ExtraArguments
    }

    $result = Invoke-GitCapture -Arguments $gitArgs -UseCLocale
    $outputPath = Write-PhaseLog -PhaseName $Name -Lines $result.Lines

    if ($result.ExitCode -notin @(0, 1, 2)) {
        $detail = "git diff --check retornou código inesperado $($result.ExitCode)."
        Add-Phase -Name $Name -Status 'blocked' -Detail $detail -OutputPath $outputPath -Blocking $result.Lines
        Add-BlockedReason("$Name falhou com código inesperado ($($result.ExitCode)).")
        return
    }

    $classification = Get-WhitespaceClassification -Lines $result.Lines
    foreach ($adv in $classification.Advisories) {
        [void]$script:Advisories.Add([pscustomobject][ordered]@{
            phase = $Name
            path = $adv.path
            line = $adv.line
            reason = $adv.reason
        })
    }

    if ($classification.Blocking.Count -gt 0) {
        $detail = "$($classification.Blocking.Count) apontamento(s) bloqueante(s); $($classification.Advisories.Count) advisory(s) de whitespace."
        Add-Phase -Name $Name -Status 'blocked' -Detail $detail -OutputPath $outputPath `
            -Advisories $classification.Advisories -Blocking $classification.Blocking -NoiseLines $classification.NoiseLines
        Add-BlockedReason("$Name encontrou apontamento(s) bloqueante(s).")
        return
    }

    if ($classification.Advisories.Count -gt 0) {
        $detail = "$($classification.Advisories.Count) advisory(s) de whitespace (não bloqueante)."
        Add-Phase -Name $Name -Status 'pass' -Detail $detail -OutputPath $outputPath `
            -Advisories $classification.Advisories -NoiseLines $classification.NoiseLines
        return
    }

    Add-Phase -Name $Name -Status 'pass' -Detail 'git diff --check sem apontamentos.' -OutputPath $outputPath `
        -NoiseLines $classification.NoiseLines
}

$branch = $null
$head = $null
$baseCommit = $null
$upstreamCommit = $null
$commitsAhead = $null
$commitsBehind = $null
$changedPaths = @()
$forkOnlyChangedPaths = @()
$upstreamCommitsInRange = $null
$workingTreeClean = $false
$fatalError = $null

try {
    Remove-StalePrePushArtifacts -RootDir $script:TempRoot -RetentionDays $ArtifactRetentionDays

    if ($BaseRef.StartsWith('-')) {
        Add-Phase -Name 'baseRef' -Status 'blocked' -Detail 'A referência-base não pode começar com hífen.'
        Add-BlockedReason('A referência-base informada é inválida.')
    } else {
        $branchResult = Invoke-GitCapture -Arguments @('branch', '--show-current')
        if ($branchResult.ExitCode -eq 0) {
            $branch = if ($branchResult.Lines.Count -gt 0) { $branchResult.Lines[0].Trim() } else { '' }
            if ($branch -eq 'main') {
                Add-Phase -Name 'branch' -Status 'pass' -Detail 'Branch atual: main.'
            } else {
                Add-Phase -Name 'branch' -Status 'blocked' -Detail "Branch atual: '$branch'; esta rotina exige main."
                Add-BlockedReason("A branch atual é '$branch'; a política do repositório exige main.")
            }
        } else {
            Add-Phase -Name 'branch' -Status 'blocked' -Detail ($branchResult.Lines -join ' | ')
            Add-BlockedReason('Não foi possível identificar a branch atual.')
        }

        $headResult = Invoke-GitCapture -Arguments @('rev-parse', '--verify', 'HEAD^{commit}')
        if ($headResult.ExitCode -eq 0 -and $headResult.Lines.Count -gt 0) {
            $head = $headResult.Lines[0].Trim()
        } else {
            Add-Phase -Name 'head' -Status 'blocked' -Detail ($headResult.Lines -join ' | ')
            Add-BlockedReason('Não foi possível resolver HEAD.')
        }

        $baseExpression = $BaseRef + '^{commit}'
        $baseResult = Invoke-GitCapture -Arguments @('rev-parse', '--verify', '--end-of-options', $baseExpression)
        if ($baseResult.ExitCode -eq 0 -and $baseResult.Lines.Count -gt 0) {
            $baseCommit = $baseResult.Lines[0].Trim()
            Add-Phase -Name 'baseRef' -Status 'pass' -Detail "Base $BaseRef resolvida para $baseCommit."
        } else {
            Add-Phase -Name 'baseRef' -Status 'blocked' -Detail "A referência '$BaseRef' não resolve para um commit local."
            Add-BlockedReason("A referência-base '$BaseRef' não existe localmente. Atualize-a explicitamente antes da revisão.")
        }

        if (-not [string]::IsNullOrWhiteSpace($UpstreamRef) -and -not $UpstreamRef.StartsWith('-')) {
            $upstreamResult = Invoke-GitCapture -Arguments @('rev-parse', '--verify', '--end-of-options', ($UpstreamRef + '^{commit}'))
            if ($upstreamResult.ExitCode -eq 0 -and $upstreamResult.Lines.Count -gt 0) {
                $upstreamCommit = $upstreamResult.Lines[0].Trim()
            }
        }

        if ($null -ne $baseCommit -and $null -ne $head) {
            $countResult = Invoke-GitCapture -Arguments @('rev-list', '--left-right', '--count', "$baseCommit...$head")
            if ($countResult.ExitCode -eq 0 -and $countResult.Lines.Count -gt 0) {
                $counts = @($countResult.Lines[0].Trim() -split '\s+')
                if ($counts.Count -eq 2) {
                    $commitsBehind = [int]$counts[0]
                    $commitsAhead = [int]$counts[1]

                    $rangeStatus = 'pass'
                    if ($commitsAhead -lt 1) {
                        $rangeStatus = 'blocked'
                        Add-BlockedReason('Não há commits locais à frente da referência-base.')
                    }
                    if ($commitsBehind -gt 0) {
                        $rangeStatus = 'blocked'
                        Add-BlockedReason("A branch está $commitsBehind commit(s) atrás da referência-base.")
                    }
                    Add-Phase -Name 'commitRange' -Status $rangeStatus -Detail "À frente: $commitsAhead; atrás: $commitsBehind."
                } else {
                    Add-Phase -Name 'commitRange' -Status 'blocked' -Detail ($countResult.Lines -join ' | ')
                    Add-BlockedReason('A contagem do intervalo de commits veio em formato inesperado.')
                }
            } else {
                Add-Phase -Name 'commitRange' -Status 'blocked' -Detail ($countResult.Lines -join ' | ')
                Add-BlockedReason('Não foi possível calcular o intervalo de commits.')
            }

            $pathsResult = Invoke-GitCapture -Arguments @('diff', '--name-only', '--no-renames', "$baseCommit..$head")
            if ($pathsResult.ExitCode -eq 0) {
                $changedPaths = @($pathsResult.Lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                Add-Phase -Name 'changedPaths' -Status 'pass' -Detail "$($changedPaths.Count) caminho(s) no intervalo commitado."
            } else {
                Add-Phase -Name 'changedPaths' -Status 'blocked' -Detail ($pathsResult.Lines -join ' | ')
                Add-BlockedReason('Não foi possível listar os caminhos alterados no intervalo.')
            }

            if ($null -ne $upstreamCommit) {
                $forkPathsResult = Invoke-GitCapture -Arguments @('diff', '--name-only', '--no-renames', "$upstreamCommit..$head")
                if ($forkPathsResult.ExitCode -eq 0) {
                    $forkOnlyChangedPaths = @($forkPathsResult.Lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                }
                $upstreamCountResult = Invoke-GitCapture -Arguments @('rev-list', '--count', "$baseCommit..$head", "^$upstreamCommit")
                if ($upstreamCountResult.ExitCode -eq 0 -and $upstreamCountResult.Lines.Count -gt 0 -and $null -ne $commitsAhead) {
                    $forkCommits = [int]$upstreamCountResult.Lines[0].Trim()
                    $upstreamCommitsInRange = [Math]::Max(0, $commitsAhead - $forkCommits)
                }
                Add-Phase -Name 'originAttribution' -Status 'pass' -Detail "Fork vs ${UpstreamRef}: $($forkOnlyChangedPaths.Count) arquivo(s) exclusivo(s) do fork; $upstreamCommitsInRange commit(s) já presentes em $UpstreamRef."
            } else {
                Add-Phase -Name 'originAttribution' -Status 'skipped' -Detail "Referência upstream '$UpstreamRef' não encontrada localmente."
            }

            Add-DiffCheckPhase -Name 'committedDiffCheck' -ExtraArguments @("$baseCommit..$head")
        } else {
            Add-Phase -Name 'commitRange' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
            Add-Phase -Name 'changedPaths' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
            Add-Phase -Name 'originAttribution' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
            Add-Phase -Name 'committedDiffCheck' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
        }
    }

    $statusResult = Invoke-GitCapture -Arguments @('status', '--porcelain=v1', '--untracked-files=all')
    if ($statusResult.ExitCode -eq 0) {
        $workingTreeClean = $statusResult.Lines.Count -eq 0
        if ($workingTreeClean) {
            Add-Phase -Name 'workingTree' -Status 'pass' -Detail 'Árvore de trabalho limpa.'
        } else {
            $statusLogPath = Write-PhaseLog -PhaseName 'workingTree' -Lines $statusResult.Lines
            Add-Phase -Name 'workingTree' -Status 'blocked' -Detail "$($statusResult.Lines.Count) entrada(s) modificada(s), staged ou não rastreada(s)." -OutputPath $statusLogPath
            Add-BlockedReason('A árvore de trabalho não está limpa.')
        }
    } else {
        Add-Phase -Name 'workingTree' -Status 'blocked' -Detail ($statusResult.Lines -join ' | ')
        Add-BlockedReason('Não foi possível verificar o estado da árvore de trabalho.')
    }

    Add-DiffCheckPhase -Name 'stagedDiffCheck' -ExtraArguments @('--cached')
    Add-DiffCheckPhase -Name 'workingDiffCheck'

    $trackedScriptsResult = Invoke-GitCapture -Arguments @('ls-files', '--', '*.ps1')
    if ($trackedScriptsResult.ExitCode -ne 0) {
        Add-Phase -Name 'powershellParse' -Status 'blocked' -Detail ($trackedScriptsResult.Lines -join ' | ')
        Add-BlockedReason('Não foi possível enumerar os scripts PowerShell versionados.')
    } else {
        $scriptPaths = [System.Collections.Generic.List[string]]::new()
        foreach ($relativePath in $trackedScriptsResult.Lines) {
            if ([string]::IsNullOrWhiteSpace($relativePath)) { continue }
            $fullPath = [System.IO.Path]::GetFullPath((Join-Path $script:RepoRoot $relativePath))
            if (-not ($scriptPaths -contains $fullPath)) {
                [void]$scriptPaths.Add($fullPath)
            }
        }

        $currentScript = [System.IO.Path]::GetFullPath($PSCommandPath)
        if (-not ($scriptPaths -contains $currentScript)) {
            [void]$scriptPaths.Add($currentScript)
        }

        $parseFailures = [System.Collections.Generic.List[string]]::new()
        foreach ($scriptPath in @($scriptPaths | Sort-Object)) {
            $tokens = $null
            $parseErrors = $null
            try {
                [void][System.Management.Automation.Language.Parser]::ParseFile(
                    $scriptPath,
                    [ref]$tokens,
                    [ref]$parseErrors
                )
                $relativeScriptPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $scriptPath)
                foreach ($parseError in @($parseErrors)) {
                    [void]$parseFailures.Add(
                        ('{0}:{1}: {2}' -f $relativeScriptPath, $parseError.Extent.StartLineNumber, $parseError.Message)
                    )
                }
            } catch {
                [void]$parseFailures.Add(
                    ('{0}: não foi possível analisar: {1}' -f $scriptPath, $_.Exception.Message)
                )
            }
        }

        if ($parseFailures.Count -eq 0) {
            Add-Phase -Name 'powershellParse' -Status 'pass' -Detail "$($scriptPaths.Count) script(s) analisado(s) sem erros de sintaxe."
        } else {
            $parseLogPath = Write-PhaseLog -PhaseName 'powershellParse' -Lines $parseFailures.ToArray()
            Add-Phase -Name 'powershellParse' -Status 'blocked' -Detail ($parseFailures -join ' | ') -OutputPath $parseLogPath
            Add-BlockedReason('Há script(s) PowerShell com erro de análise sintática.')
        }
    }
} catch {
    $fatalError = $_.Exception.Message
    Add-Phase -Name 'execution' -Status 'blocked' -Detail $fatalError
    Add-BlockedReason('A rotina terminou com erro inesperado.')
}

$pushReadiness = if ($script:BlockedReasons.Count -eq 0) { 'readyLocal' } else { 'blocked' }
$logRootUsed = if (Test-Path -LiteralPath $script:LogRoot -PathType Container) { $script:LogRoot } else { $null }
$report = [ordered]@{
    schema = 'fbgxbrain-pre-push/2'
    generatedAt = (Get-Date).ToString('o')
    repositoryRoot = $script:RepoRoot
    logRoot = $logRootUsed
    baseRef = $BaseRef
    baseCommit = $baseCommit
    upstreamRef = $UpstreamRef
    upstreamCommit = $upstreamCommit
    upstreamCommitsInRange = $upstreamCommitsInRange
    branch = $branch
    head = $head
    commitsAhead = $commitsAhead
    commitsBehind = $commitsBehind
    workingTreeClean = $workingTreeClean
    changedPaths = @($changedPaths)
    forkOnlyChangedPaths = @($forkOnlyChangedPaths)
    advisories = @($script:Advisories)
    phases = @($script:Phases)
    blockedReasons = @($script:BlockedReasons)
    pushReadiness = $pushReadiness
    operations = [ordered]@{
        fetchPerformed = $false
        buildPerformed = $false
        testsPerformed = $false
        repairsMade = $false
        commitCreated = $false
        pushPerformed = $false
    }
    limits = @(
        'A referência-base local pode estar desatualizada; atualize origin explicitamente antes da comparação remota.',
        'Revisão semântica, build GeneXus, testes, CI remoto e autorização de publicação não são verificados.',
        'Advisories de whitespace (trailing whitespace, new blank line at EOF) não bloqueiam; defeitos em código do upstream devem ser reportados, não corrigidos localmente.'
    )
}

if ($AsJson) {
    $report | ConvertTo-Json -Depth 8
} else {
    Write-Output "Pré-push mecânico: $pushReadiness"
    Write-Output "Base: $BaseRef ($baseCommit) | Branch: $branch | Ahead: $commitsAhead | Behind: $commitsBehind"
    if ($null -ne $upstreamCommit) {
        Write-Output "Origem vs ${UpstreamRef}: $($forkOnlyChangedPaths.Count) arquivo(s) exclusivo(s) do fork | $upstreamCommitsInRange commit(s) já no upstream"
    }
    Write-Output "Árvore de trabalho limpa: $workingTreeClean"
    Write-Output "Arquivos no intervalo commitado: $($changedPaths.Count) | Advisories de whitespace: $($script:Advisories.Count)"
    if ($null -ne $logRootUsed) {
        Write-Output "Logs redigidos: $logRootUsed"
    }
    foreach ($phase in $script:Phases) {
        Write-Output ("{0}: {1} {2}" -f $phase.name, $phase.status, $phase.detail)
    }
    foreach ($adv in $script:Advisories) {
        Write-Output ("Advisory [{0}] {1}:{2}: {3}" -f $adv.phase, $adv.path, $adv.line, $adv.reason)
    }
    foreach ($reason in $script:BlockedReasons) {
        Write-Output "Bloqueio: $reason"
    }
}

if ($pushReadiness -eq 'readyLocal') {
    exit 0
}
exit 1

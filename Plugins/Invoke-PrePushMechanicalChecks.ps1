[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$BaseRef = 'origin/main',

    [switch]$AsJson
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:Phases = [System.Collections.Generic.List[object]]::new()
$script:BlockedReasons = [System.Collections.Generic.List[string]]::new()

function Add-Phase {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet('pass', 'blocked', 'skipped')]
        [string]$Status,

        [string]$Detail = ''
    )

    [void]$script:Phases.Add([pscustomobject][ordered]@{
        name = $Name
        status = $Status
        detail = $Detail
    })
}

function Add-BlockedReason {
    param([Parameter(Mandatory)][string]$Message)
    [void]$script:BlockedReasons.Add($Message)
}

function Invoke-GitCapture {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $output = @(& git -C $script:RepoRoot @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    $lines = @($output | ForEach-Object { [string]$_ })

    return [pscustomobject]@{
        ExitCode = $exitCode
        Lines = $lines
    }
}

function Add-DiffCheckPhase {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    $result = Invoke-GitCapture -Arguments $Arguments
    if ($result.ExitCode -eq 0) {
        Add-Phase -Name $Name -Status 'pass' -Detail 'git diff --check sem apontamentos.'
        return
    }

    $detail = $result.Lines -join ' | '
    Add-Phase -Name $Name -Status 'blocked' -Detail $detail
    Add-BlockedReason("$Name falhou.")
}

$branch = $null
$head = $null
$baseCommit = $null
$commitsAhead = $null
$commitsBehind = $null
$changedPaths = @()
$workingTreeClean = $false
$fatalError = $null

try {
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

            Add-DiffCheckPhase -Name 'committedDiffCheck' -Arguments @('diff', '--check', "$baseCommit..$head")
        } else {
            Add-Phase -Name 'commitRange' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
            Add-Phase -Name 'changedPaths' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
            Add-Phase -Name 'committedDiffCheck' -Status 'skipped' -Detail 'HEAD e a referência-base precisam ser resolvidos.'
        }
    }

    $statusResult = Invoke-GitCapture -Arguments @('status', '--porcelain=v1', '--untracked-files=all')
    if ($statusResult.ExitCode -eq 0) {
        $workingTreeClean = $statusResult.Lines.Count -eq 0
        if ($workingTreeClean) {
            Add-Phase -Name 'workingTree' -Status 'pass' -Detail 'Árvore de trabalho limpa.'
        } else {
            Add-Phase -Name 'workingTree' -Status 'blocked' -Detail "$($statusResult.Lines.Count) entrada(s) modificada(s), staged ou não rastreada(s)."
            Add-BlockedReason('A árvore de trabalho não está limpa.')
        }
    } else {
        Add-Phase -Name 'workingTree' -Status 'blocked' -Detail ($statusResult.Lines -join ' | ')
        Add-BlockedReason('Não foi possível verificar o estado da árvore de trabalho.')
    }

    Add-DiffCheckPhase -Name 'stagedDiffCheck' -Arguments @('diff', '--cached', '--check')
    Add-DiffCheckPhase -Name 'workingDiffCheck' -Arguments @('diff', '--check')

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
            Add-Phase -Name 'powershellParse' -Status 'blocked' -Detail ($parseFailures -join ' | ')
            Add-BlockedReason('Há script(s) PowerShell com erro de análise sintática.')
        }
    }
} catch {
    $fatalError = $_.Exception.Message
    Add-Phase -Name 'execution' -Status 'blocked' -Detail $fatalError
    Add-BlockedReason('A rotina terminou com erro inesperado.')
}

$pushReadiness = if ($script:BlockedReasons.Count -eq 0) { 'readyLocal' } else { 'blocked' }
$report = [ordered]@{
    schema = 'fbgxbrain-pre-push/1'
    generatedAt = (Get-Date).ToString('o')
    repositoryRoot = $script:RepoRoot
    baseRef = $BaseRef
    baseCommit = $baseCommit
    branch = $branch
    head = $head
    commitsAhead = $commitsAhead
    commitsBehind = $commitsBehind
    workingTreeClean = $workingTreeClean
    changedPaths = @($changedPaths)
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
        'Revisão semântica, build GeneXus, testes, CI remoto e autorização de publicação não são verificados.'
    )
}

if ($AsJson) {
    $report | ConvertTo-Json -Depth 8
} else {
    Write-Output "Pré-push mecânico: $pushReadiness"
    Write-Output "Base: $BaseRef ($baseCommit) | Branch: $branch | Ahead: $commitsAhead | Behind: $commitsBehind"
    Write-Output "Árvore de trabalho limpa: $workingTreeClean"
    Write-Output "Arquivos no intervalo commitado: $($changedPaths.Count)"
    foreach ($phase in $script:Phases) {
        Write-Output ("{0}: {1} {2}" -f $phase.name, $phase.status, $phase.detail)
    }
    foreach ($reason in $script:BlockedReasons) {
        Write-Output "Bloqueio: $reason"
    }
}

if ($pushReadiness -eq 'readyLocal') {
    exit 0
}
exit 1

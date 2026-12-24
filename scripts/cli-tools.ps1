function global:Invoke-RequiredExternalCommand {
    param(
        [Parameter(Mandatory)]
        [string] $CommandName,

        [string] $DisplayName = $CommandName,

        [string[]] $CommandArgs = @(),

        [switch] $PreferExternalScript
    )

    # Windows 上 pnpm、Codex 等工具通常同时提供 .cmd 和 .ps1 启动器。
    # 默认优先使用应用程序启动器，避免 PowerShell 执行策略阻止同名 .ps1 脚本。
    $commandTypes = if ($PreferExternalScript) {
        @("ExternalScript", "Application")
    } else {
        @("Application", "ExternalScript")
    }
    $resolvedCommand = $null
    foreach ($commandType in $commandTypes) {
        $resolvedCommand = Get-Command $CommandName -CommandType $commandType -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($resolvedCommand) {
            break
        }
    }

    if (-not $resolvedCommand) {
        Write-Error "未找到 $DisplayName 命令，请确认已安装并在 PATH 中。"
        return
    }

    & $resolvedCommand.Source @CommandArgs
    $commandSucceeded = $?
    $exitCode = $LASTEXITCODE

    if ($resolvedCommand.CommandType -eq [System.Management.Automation.CommandTypes]::Application) {
        if ($exitCode -ne 0) {
            Write-Error "$DisplayName 执行失败，退出码：$exitCode。"
        }
    }
    elseif (-not $commandSucceeded) {
        Write-Error "$DisplayName 脚本执行失败。"
    }
}

function global:Start-OptionalCommand {
    param(
        [Parameter(Mandatory)]
        [string] $CommandName,

        [string] $DisplayName = $CommandName,

        [string[]] $CommandArgs = @()
    )

    $resolvedCommand = Get-Command $CommandName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $resolvedCommand) {
        $resolvedCommand = Get-Command $CommandName -CommandType ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
    }

    if (-not $resolvedCommand) {
        Write-Warning "未找到 $DisplayName 命令；请先安装或把它加入 PATH，然后重新打开此启动项。"
        return
    }

    & $resolvedCommand.Source @CommandArgs
    $commandSucceeded = $?
    $exitCode = $LASTEXITCODE

    if ($resolvedCommand.CommandType -eq [System.Management.Automation.CommandTypes]::Application) {
        if ($exitCode -ne 0) {
            Write-Error "$DisplayName 执行失败，退出码：$exitCode。"
        }
    }
    elseif (-not $commandSucceeded) {
        Write-Error "$DisplayName 脚本执行失败。"
    }
}

function global:Start-CodexYolo {
    & (Join-Path $PSScriptRoot "install-ai-cli.ps1") -Launch codex
}

function global:Start-ClaudeDangerously {
    & (Join-Path $PSScriptRoot "install-ai-cli.ps1") -Launch claude
}

function global:Start-GeminiYolo {
    Invoke-RequiredExternalCommand -CommandName "gemini" -DisplayName "Gemini CLI" -CommandArgs @("--approval-mode", "yolo")
}

function global:Update-PnpmCli {
    # self-update 会重写 pnpm.cmd；改用 PowerShell 启动器，避免 cmd.exe 继续读取被覆盖后的批处理文件。
    Invoke-RequiredExternalCommand -CommandName "pnpm" -DisplayName "pnpm" -CommandArgs @("self-update") -PreferExternalScript
}

function global:Resolve-GitBashPath {
    $gitBash = "D:\software\Git\bin\bash.exe"
    if (Test-Path -LiteralPath $gitBash -PathType Leaf) {
        return $gitBash
    }

    $git = Get-Command "git" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) {
        $gitRoot = Split-Path -Parent (Split-Path -Parent $git.Source)
        $candidate = Join-Path $gitRoot "bin\bash.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    return $null
}

function global:Start-GitBash {
    $gitBash = Resolve-GitBashPath
    if (-not $gitBash) {
        Write-Error "未找到 Git Bash，请确认 Git 已安装并在 PATH 中。"
        return
    }

    $commandArgs = @("--login", "-i")
    & $gitBash @commandArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Error "Git Bash 执行失败，退出码：$LASTEXITCODE。"
    }
}

$gitWorktreeToolsScript = Join-Path $PSScriptRoot "git-worktree-tools.ps1"
if (Test-Path $gitWorktreeToolsScript) {
    . $gitWorktreeToolsScript
}

Set-Alias -Name cxy -Value Start-CodexYolo -Scope Global -Force
Set-Alias -Name ccd -Value Start-ClaudeDangerously -Scope Global -Force
Set-Alias -Name gay -Value Start-GeminiYolo -Scope Global -Force
Set-Alias -Name pnu -Value Update-PnpmCli -Scope Global -Force
Set-Alias -Name gitbash -Value Start-GitBash -Scope Global -Force
Set-Alias -Name ai -Value (Join-Path $PSScriptRoot "ai.ps1") -Scope Global -Force

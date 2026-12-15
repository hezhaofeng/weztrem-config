param(
    [switch] $Json,
    [switch] $SkipWezTermConfigCheck
)

$ErrorActionPreference = "Continue"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Results = [System.Collections.Generic.List[object]]::new()
. (Join-Path $PSScriptRoot "cli-tools.ps1")

function Add-CheckResult {
    param(
        [Parameter(Mandatory)]
        [ValidateSet("OK", "WARN", "MISS")]
        [string] $Status,

        [Parameter(Mandatory)]
        [string] $Category,

        [Parameter(Mandatory)]
        [string] $Name,

        [string] $Version = "",
        [string] $Path = "",
        [string] $Note = "",
        [string] $InstallHint = ""
    )

    $Results.Add([pscustomobject]@{
        Status = $Status
        Category = $Category
        Name = $Name
        Version = $Version
        Path = $Path
        Note = $Note
        InstallHint = $InstallHint
    })
}

function ConvertTo-CommandLine {
    param(
        [string[]] $Arguments = @()
    )

    ($Arguments | ForEach-Object {
        if ($_ -match '^[A-Za-z0-9_./:=+\-]+$') {
            $_
        } else {
            '"' + ($_ -replace '\\(?=")', '\\' -replace '"', '\"') + '"'
        }
    }) -join " "
}

function Invoke-ExternalVersion {
    param(
        [Parameter(Mandatory)]
        [string] $Source,

        [string[]] $Arguments = @(),
        [int] $TimeoutMilliseconds = 3000
    )

    if ($Arguments.Count -eq 0) {
        return [pscustomobject]@{ Version = ""; Error = "" }
    }

    $fileName = $Source
    $processArguments = ConvertTo-CommandLine -Arguments $Arguments

    if ($Source -like "*.ps1") {
        $fileName = if (Get-Command "pwsh" -CommandType Application -ErrorAction SilentlyContinue) { "pwsh" } else { "powershell" }
        $processArguments = ConvertTo-CommandLine -Arguments (@("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $Source) + $Arguments)
    } elseif ($Source -like "*.cmd" -or $Source -like "*.bat") {
        $fileName = "cmd"
        $processArguments = ConvertTo-CommandLine -Arguments (@("/c", $Source) + $Arguments)
    }

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $fileName
    $startInfo.Arguments = $processArguments
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo

    try {
        [void] $process.Start()
        # 同时读取两条输出流，避免等待进程时管道写满导致误判超时。
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            $process.Kill()
            return [pscustomobject]@{ Version = ""; Error = "版本检测超时（${TimeoutMilliseconds}ms）。" }
        }

        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            $detail = ((@($stderr, $stdout) -join "`n") -split "`r?`n" |
                Where-Object { $_.Trim() } | Select-Object -First 1)
            return [pscustomobject]@{ Version = ""; Error = "版本检测失败，退出码：$($process.ExitCode)。$detail" }
        }

        $version = ((@($stdout, $stderr) -join "`n") -split "`r?`n" |
            Where-Object { $_.Trim() } | Select-Object -First 1)
        if (-not $version) {
            return [pscustomobject]@{ Version = ""; Error = "版本命令未返回版本信息。" }
        }
        return [pscustomobject]@{ Version = $version.Trim(); Error = "" }
    } catch {
        return [pscustomobject]@{ Version = ""; Error = "无法执行版本检测：$($_.Exception.Message)" }
    } finally {
        if ($process) {
            $process.Dispose()
        }
    }
}

function Get-CommandVersion {
    param(
        [Parameter(Mandatory)]
        [string] $CommandName,

        [string[]] $VersionArgs = @("--version")
    )

    # 与实际启动命令保持一致，优先使用应用程序启动器。
    $command = $null
    foreach ($commandType in @("Application", "ExternalScript", "Cmdlet")) {
        $command = Get-Command $CommandName -CommandType $commandType -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($command) { break }
    }

    if (-not $command) {
        return $null
    }

    $version = ""
    $versionError = ""
    if ($command.CommandType -in @("Application", "ExternalScript")) {
        $versionResult = Invoke-ExternalVersion -Source $command.Source -Arguments $VersionArgs
        $version = $versionResult.Version
        $versionError = $versionResult.Error
    } elseif ($command.Version) {
        $version = $command.Version.ToString()
    }

    [pscustomobject]@{
        Name = $CommandName
        Version = $version
        Error = $versionError
        Source = if ($command.Source) { $command.Source } else { $command.Name }
    }
}

function Test-CommandTool {
    param(
        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [string] $Category,

        [ValidateSet("Required", "Optional")]
        [string] $Level = "Optional",

        [string] $DisplayName = $Name,
        [string] $Note = "",
        [string] $InstallHint = "",
        [string[]] $VersionArgs = @("--version")
    )

    $command = Get-CommandVersion -CommandName $Name -VersionArgs $VersionArgs
    if ($command) {
        $status = if ($command.Error) { "WARN" } else { "OK" }
        $checkNote = (@($Note, $command.Error) | Where-Object { $_ }) -join " "
        Add-CheckResult -Status $status -Category $Category -Name $DisplayName -Version $command.Version -Path $command.Source -Note $checkNote -InstallHint $InstallHint
        return
    }

    $status = if ($Level -eq "Required") { "MISS" } else { "WARN" }
    Add-CheckResult -Status $status -Category $Category -Name $DisplayName -Note $Note -InstallHint $InstallHint
}

function Test-PathItem {
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [string] $Category,

        [Parameter(Mandatory)]
        [string] $Name,

        [ValidateSet("Required", "Optional")]
        [string] $Level = "Optional",

        [string] $Note = ""
    )

    if (Test-Path -LiteralPath $Path) {
        Add-CheckResult -Status "OK" -Category $Category -Name $Name -Path $Path -Note $Note
        return
    }

    $status = if ($Level -eq "Required") { "MISS" } else { "WARN" }
    Add-CheckResult -Status $status -Category $Category -Name $Name -Path $Path -Note $Note
}

function Test-FontName {
    param(
        [Parameter(Mandatory)]
        [string] $Name,

        [ValidateSet("Required", "Optional")]
        [string] $Level = "Optional"
    )

    $registeredFonts = @()
    $fontRegistryPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts",
        "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
    )

    foreach ($registryPath in $fontRegistryPaths) {
        if (Test-Path -LiteralPath $registryPath) {
            $registeredFonts += (Get-ItemProperty -LiteralPath $registryPath).PSObject.Properties |
                Where-Object { $_.Name -like "*$Name*" }
        }
    }

    if ($registeredFonts.Count -gt 0) {
        Add-CheckResult -Status "OK" -Category "字体" -Name $Name -Path ($registeredFonts[0].Value)
        return
    }

    $fontRoots = @(
        "$env:WINDIR\Fonts",
        "$env:LOCALAPPDATA\Microsoft\Windows\Fonts"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $font = $fontRoots |
        ForEach-Object { Get-ChildItem -LiteralPath $_ -File -ErrorAction SilentlyContinue } |
        Where-Object { $_.BaseName -like "*$Name*" } |
        Select-Object -First 1

    if ($font) {
        Add-CheckResult -Status "OK" -Category "字体" -Name $Name -Path $font.FullName
        return
    }

    $status = if ($Level -eq "Required") { "MISS" } else { "WARN" }
    Add-CheckResult -Status $status -Category "字体" -Name $Name -Note "配置中用于终端文字或 Nerd Font 图标显示。"
}

function Invoke-WezTermConfigCheck {
    if ($SkipWezTermConfigCheck) {
        Add-CheckResult -Status "WARN" -Category "WezTerm" -Name "配置加载检查" -Note "已通过 -SkipWezTermConfigCheck 跳过。"
        return
    }

    $wezterm = Get-Command "wezterm" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $wezterm) {
        Add-CheckResult -Status "MISS" -Category "WezTerm" -Name "配置加载检查" -Note "未找到 wezterm，无法执行配置加载检查。"
        return
    }

    $configFile = Join-Path $RepoRoot "wezterm.lua"
    try {
        # 完整消费输出后再取摘要，避免提前关闭管道而丢失真实退出码。
        $output = @(& $wezterm.Source --config-file $configFile show-keys 2>&1)
        $exitCode = $LASTEXITCODE
        $note = (($output | Select-Object -First 3 | Out-String).Trim())
        if ($exitCode -eq 0) {
            Add-CheckResult -Status "OK" -Category "WezTerm" -Name "配置加载检查" -Path $configFile -Note $note
        } else {
            Add-CheckResult -Status "MISS" -Category "WezTerm" -Name "配置加载检查" -Path $configFile -Note "退出码：$exitCode。$note"
        }
    } catch {
        Add-CheckResult -Status "MISS" -Category "WezTerm" -Name "配置加载检查" -Path $configFile -Note $_.Exception.Message
    }
}

function Write-TextReport {
    $groups = $Results | Group-Object Category | Sort-Object Name
    foreach ($group in $groups) {
        Write-Host ""
        Write-Host "[$($group.Name)]"
        foreach ($item in ($group.Group | Sort-Object Status, Name)) {
            $symbol = switch ($item.Status) {
                "OK" { "[OK]" }
                "WARN" { "[WARN]" }
                "MISS" { "[MISS]" }
            }

            $line = "{0} {1}" -f $symbol, $item.Name
            if ($item.Version) { $line += " | $($item.Version)" }
            if ($item.Path) { $line += " | $($item.Path)" }
            Write-Host $line

            if ($item.Note) {
                Write-Host "     说明：$($item.Note)"
            }
            if ($item.InstallHint) {
                Write-Host "     建议：$($item.InstallHint)"
            }
        }
    }

    $missCount = @($Results | Where-Object Status -eq "MISS").Count
    $warnCount = @($Results | Where-Object Status -eq "WARN").Count
    Write-Host ""
    Write-Host "汇总：缺失 $missCount 项，提醒 $warnCount 项。"
}

$psVersion = $PSVersionTable.PSVersion.ToString()
Add-CheckResult -Status "OK" -Category "系统" -Name "PowerShell 当前版本" -Version $psVersion -Path $PSHOME
Add-CheckResult -Status "OK" -Category "系统" -Name "操作系统" -Version ([System.Environment]::OSVersion.VersionString)
Add-CheckResult -Status "OK" -Category "系统" -Name "当前仓库" -Path $RepoRoot

Test-CommandTool -Name "wezterm" -Category "WezTerm" -Level Required -DisplayName "WezTerm CLI" -InstallHint "winget install wez.wezterm"
Invoke-WezTermConfigCheck
Test-PathItem -Path (Join-Path $RepoRoot "wezterm.lua") -Category "WezTerm" -Name "入口配置 wezterm.lua" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\pwsh-wezterm.ps1") -Category "WezTerm" -Name "PowerShell 启动脚本" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\cli-tools.ps1") -Category "WezTerm" -Name "CLI 别名脚本" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\ai.ps1") -Category "WezTerm" -Name "AI 工具管理命令" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\install-ai-cli.ps1") -Category "WezTerm" -Name "AI 工具安装脚本" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\environment-tools.ps1") -Category "WezTerm" -Name "环境刷新脚本" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "scripts\git-worktree-tools.ps1") -Category "WezTerm" -Name "Git worktree 辅助脚本" -Level Required
Test-PathItem -Path (Join-Path $RepoRoot "backdrops\space.png") -Category "WezTerm" -Name "背景图片 space.png" -Level Optional -Note "配置当前使用纯色背景，该图片未启用，保留备用。"

Test-CommandTool -Name "powershell" -Category "Shell/启动项" -Level Required -DisplayName "Windows PowerShell" -Note "Windows 下的稳定启动入口；PowerShell 7 缺失时由此运行。" -VersionArgs @("-NoLogo", "-NoProfile", "-Command", '$PSVersionTable.PSVersion.ToString()')
Test-CommandTool -Name "pwsh" -Category "Shell/启动项" -Level Optional -DisplayName "PowerShell 7（可选）" -Note "存在时默认启动脚本会自动切换，否则回退到 Windows PowerShell 5.1。" -InstallHint "winget install Microsoft.PowerShell" -VersionArgs @("-NoLogo", "-NoProfile", "-Command", '$PSVersionTable.PSVersion.ToString()')
Test-CommandTool -Name "cmd" -Category "Shell/启动项" -Level Required -DisplayName "命令提示符" -VersionArgs @("/c", "ver")
Test-CommandTool -Name "git" -Category "Shell/启动项" -Level Required -DisplayName "Git CLI" -InstallHint "winget install Git.Git"
Test-CommandTool -Name "nu" -Category "Shell/启动项" -Level Optional -DisplayName "Nushell" -InstallHint "winget install Nushell.Nushell"
$gitBash = Resolve-GitBashPath
if ($gitBash) {
    Test-PathItem -Path $gitBash -Category "Shell/启动项" -Name "Git Bash" -Level Optional
} else {
    Add-CheckResult -Status "WARN" -Category "Shell/启动项" -Name "Git Bash" -Note "固定路径和 PATH 中的 Git 安装目录均未找到 bash.exe。"
}

Test-CommandTool -Name "codex" -Category "AI CLI/启动项" -Level Optional -DisplayName "Codex CLI" -Note "此项检测 PATH；cxy 按原生、pnpm、npm 查找已有安装。" -InstallHint "ai ls codex 查看安装来源；ai codex 安装"
Test-CommandTool -Name "claude" -Category "AI CLI/启动项" -Level Optional -DisplayName "Claude CLI" -Note "此项检测 PATH；ccd 按原生、pnpm、npm 查找已有安装。" -InstallHint "ai ls claude 查看安装来源；ai claude 安装"
Test-CommandTool -Name "gemini" -Category "AI CLI/启动项" -Level Optional -DisplayName "Gemini CLI" -InstallHint "ai ls gemini 查看安装来源；ai gemini 安装"
Test-CommandTool -Name "agy" -Category "AI CLI/启动项" -Level Optional -DisplayName "Antigravity CLI"
Test-CommandTool -Name "pnpm" -Category "AI CLI/启动项" -Level Optional -DisplayName "pnpm" -InstallHint "corepack enable 或 winget install pnpm.pnpm"

Test-CommandTool -Name "stylua" -Category "开发工具" -Level Optional -DisplayName "StyLua 格式化" -Note "AGENTS.md 约定改动 Lua 后执行 stylua ." -InstallHint "winget install JohnnyMorganz.StyLua"
Test-CommandTool -Name "selene" -Category "开发工具" -Level Optional -DisplayName "Selene 静态检查" -Note "AGENTS.md 约定改动 Lua 后执行 selene ." -InstallHint "cargo install selene，或从 GitHub Releases 下载"

Test-FontName -Name "JetBrainsMono" -Level Required
Test-FontName -Name "MesloLGM" -Level Required
Test-FontName -Name "Microsoft YaHei" -Level Required
Test-FontName -Name "Segoe UI Emoji" -Level Required

if ($Json) {
    $Results | ConvertTo-Json -Depth 4
} else {
    Write-TextReport
}

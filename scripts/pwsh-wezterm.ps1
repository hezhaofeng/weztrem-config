function global:Start-WezTermPowerShell {
    param(
        [Parameter(Mandatory)]
        [string] $ProfilePath
    )

    if ($PSVersionTable.PSEdition -ne "Desktop") {
        return
    }

    $pwsh = Get-Command "pwsh" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pwsh) {
        & $pwsh.Source -NoLogo -NoProfile -ExecutionPolicy Bypass -NoExit -File $ProfilePath
        $exitCode = if ($null -eq $LASTEXITCODE) { 0 } else { $LASTEXITCODE }
        exit $exitCode
    }

    Write-Warning "未找到 PowerShell 7（pwsh），回退到 Windows PowerShell 5.1。"
}

$env:VSCODE_SHELL_INTEGRATION = "0"
$env:VSCODE_NONCE = $null
$env:VSCODE_STABLE = $null
$env:VSCODE_SHELL_ENV_REPORTING = $null
$env:LANG = "zh_CN.UTF-8"
$env:LC_ALL = "zh_CN.UTF-8"
$env:PYTHONUTF8 = "1"
$env:PYTHONIOENCODING = "utf-8"

function Use-Utf8ConsoleEncoding {
    # 让 PowerShell 和原生命令都按 UTF-8 读写，避免中文输出乱码。
    chcp.com 65001 > $null
    $env:LANG = "zh_CN.UTF-8"
    $env:LC_ALL = "zh_CN.UTF-8"
    $env:PYTHONUTF8 = "1"
    $env:PYTHONIOENCODING = "utf-8"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [Console]::InputEncoding = $utf8NoBom
    [Console]::OutputEncoding = $utf8NoBom
    $script:OutputEncoding = $utf8NoBom
    $global:OutputEncoding = $utf8NoBom
}

Use-Utf8ConsoleEncoding

if (Test-Path $PROFILE) {
    . $PROFILE
    Use-Utf8ConsoleEncoding
}

if ((Test-Path Variable:\Global:__VSCodeState) -and $Global:__VSCodeState) {
    if ($Global:__VSCodeState.OriginalPSConsoleHostReadLine) {
        Set-Item -Path Function:\global:PSConsoleHostReadLine -Value $Global:__VSCodeState.OriginalPSConsoleHostReadLine
    }

    Remove-Variable -Name __VSCodeState -Scope Global -ErrorAction SilentlyContinue
}

function global:prompt {
    $location = $executionContext.SessionState.Path.CurrentLocation
    if ($location.Provider.Name -eq "FileSystem") {
        # OSC 7：向 WezTerm 报告当前目录，新标签页/分屏/启动器项由此继承 cwd。
        $esc = [char]27
        $providerPath = $location.ProviderPath -replace "\\", "/"
        Write-Host -NoNewline "$esc]7;file://$env:COMPUTERNAME/$providerPath$esc\"
    }
    "PS $location$('>' * ($nestedPromptLevel + 1)) "
}

$cliToolsScript = Join-Path $PSScriptRoot "cli-tools.ps1"
if (Test-Path $cliToolsScript) {
    . $cliToolsScript
}

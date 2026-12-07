#requires -Version 5.1
<#
.SYNOPSIS
    通过本机 HTTP 代理安装 Windows 版 AI 命令行工具，也可配置或卸载已安装的工具。
.EXAMPLE
    .\install-ai-cli.ps1 -tool codex
.EXAMPLE
    .\install-ai-cli.ps1 -Tool codex -Uninstall
.EXAMPLE
    .\install-ai-cli.ps1 -Tool codex -Update
.EXAMPLE
    .\install-ai-cli.ps1 -help
#>
[CmdletBinding(DefaultParameterSetName = 'Install')]
param(
    [ValidateSet('all', 'claude', 'codex', 'gemini', 'omp')]
    [string[]] $Tool = 'all',
    [Parameter(ParameterSetName = 'Install')]
    [Parameter(ParameterSetName = 'Configure')]
    [Parameter(ParameterSetName = 'Update')]
    [ValidatePattern('^https?://')]
    [uri] $Proxy = 'http://127.0.0.1:7890',
    [Parameter(Mandatory, ParameterSetName = 'Configure')]
    [switch] $ConfigureOnly,
    [Parameter(Mandatory, ParameterSetName = 'Uninstall')]
    [switch] $Uninstall,
    [Parameter(ParameterSetName = 'Uninstall')]
    [ValidateSet('ProgramOnly', 'Full')]
    [string] $UninstallMode,
    [Parameter(Mandatory, ParameterSetName = 'List')]
    [switch] $List,
    [Parameter(Mandatory, ParameterSetName = 'Check')]
    [switch] $Check,
    [Parameter(Mandatory, ParameterSetName = 'Update')]
    [switch] $Update,
    [Parameter(Mandatory, ParameterSetName = 'Launch')]
    [ValidateSet('codex', 'claude')]
    [string] $Launch,
    [switch] $Help
)

if ($Help) {
    @'
在 WezTerm 的 PowerShell 中运行：

  ai ls              列出已安装的 CLI、安装方式和当前命令，可加工具名筛选
  ai check           只读检查环境变量名、API 密钥名和 PATH，可加工具名筛选
  ai update [工具]   更新已安装 CLI；省略工具名时更新全部已安装工具
  ai omp             安装 OMP
  ai cfg omp         配置已安装的 OMP
  ai rm omp          卸载时选择范围，回车保留数据
  ai rm omp keep     只卸载程序和全局包
  ai rm omp full     同时清除本机数据、CLI 入口、环境变量和 API 密钥
  ai                 查看帮助

工具名：claude、codex、gemini、omp。多个用空格隔开，如 ai codex gemini；全部用 all。
update 只更新已检测到的安装，不会安装缺失的工具；原生安装使用官方安装器，全局包更新到 latest。
完整清除前请退出使用同一数据的客户端。full 会删除所选工具的用户级和系统级变量及已知 API 密钥，共用密钥的其他程序也会受影响。
OpenAI、Anthropic、Google 的共享密钥分别随 codex、claude、gemini 清除。omp 清除 Oh My Pi 专用变量和令牌。
只删除 .local\bin 中所选工具的入口和升级残留。目录清空后才移除目录及其 PATH 项。涉及系统级修改时请使用管理员 PowerShell。

安装代理默认为 http://127.0.0.1:7890。在 WezTerm 配置根目录可自定义代理：
  .\scripts\install-ai-cli.ps1 -Tool omp -Proxy http://127.0.0.1:8080
'@
    exit 0
}

$ErrorActionPreference = 'Stop'
$nativeInstallers = @{
    claude = 'https://claude.ai/install.ps1'
    codex  = 'https://chatgpt.com/codex/install.ps1'
    omp    = 'https://omp.sh/install.ps1'
}
$packages = [ordered]@{
    claude = '@anthropic-ai/claude-code'
    codex  = '@openai/codex'
    gemini = '@google/gemini-cli'
    omp    = '@oh-my-pi/pi-coding-agent'
}

function Get-NativeBin ([string] $Name, [switch] $Default) {
    switch ($Name) {
        claude { return Join-Path $env:USERPROFILE '.local\bin' }
        codex  {
            if (!$Default -and $env:CODEX_INSTALL_DIR) { return $env:CODEX_INSTALL_DIR }
            return Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin'
        }
        omp    {
            if (!$Default -and $env:PI_INSTALL_DIR) { return $env:PI_INSTALL_DIR }
            return Join-Path $env:LOCALAPPDATA 'omp'
        }
    }
}

function Get-InstalledNativeBins ([string] $Name) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($bin in @(Get-NativeBin $Name; Get-NativeBin $Name -Default)) {
        if (!$bin -or ![IO.Path]::IsPathRooted($bin)) { continue }
        $binary = [IO.Path]::GetFullPath([IO.Path]::Combine($bin, "$Name.exe"))
        if ([IO.File]::Exists($binary) -and $seen.Add($binary)) { [IO.Path]::GetDirectoryName($binary) }
    }
}

function Set-ProcessEnvironmentValue ([string] $Name, $Value) {
    if ($null -eq $Value) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue }
    else { [Environment]::SetEnvironmentVariable($Name, $Value, 'Process') }
}

function Get-GlobalPackageNames ([string] $ManagerPath) {
    $listing = & $ManagerPath list -g --depth=0 --json
    if ($LASTEXITCODE -ne 0) { throw "查询全局安装失败，退出码 $LASTEXITCODE。" }
    $projects = ConvertFrom-Json -InputObject ($listing -join "`n") -ErrorAction Stop
    foreach ($project in $projects) {
        if ($project.dependencies) { $project.dependencies.PSObject.Properties.Name }
    }
}

function Get-GlobalBin ([string] $ManagerName, [string] $ManagerPath) {
    $binArgs = if ($ManagerName -eq 'pnpm') { 'bin', '-g' } else { 'prefix', '-g' }
    $bin = & $ManagerPath @binArgs | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0 -or !$bin -or ![IO.Path]::IsPathRooted($bin.Trim())) { throw '无法确定全局命令目录。' }
    return $bin.Trim()
}

# Windows 包管理器为同一入口生成 .ps1、.cmd 及无后缀脚本，列表合并显示一份。
function Get-CliEntryKey ([string] $Path) {
    $ext = [IO.Path]::GetExtension($Path)
    if ($ext -in '.ps1', '.cmd', '.bat') { return $Path.Substring(0, $Path.Length - $ext.Length) }
    return $Path
}

function Get-InstalledCli ([string] $Name, $Managers) {
    $entries = [ordered]@{}
    foreach ($manager in $Managers) {
        if ($manager.Packages -notcontains $packages[$Name]) { continue }
        $entry = $null
        if ($manager.Bin) {
            foreach ($ext in '.ps1', '.cmd', '.bat', '', '.exe') {
                $candidate = Join-Path $manager.Bin ($Name + $ext)
                if ([IO.File]::Exists($candidate)) { $entry = $candidate; break }
            }
        }
        $key = if ($entry) { Get-CliEntryKey $entry } else { "package:$($manager.Name)" }
        $method = "$($manager.Name) 全局"
        if ($entries.Contains($key)) { $entries[$key].Method += " / $method" }
        else { $entries[$key] = @{ Method = $method; Path = $entry } }
    }
    if ($nativeInstallers.ContainsKey($Name)) {
        foreach ($bin in Get-InstalledNativeBins $Name) {
            $entry = Join-Path $bin "$Name.exe"
            if ([IO.File]::Exists($entry) -and !$entries.Contains($entry)) {
                $entries[$entry] = @{ Method = '原生（独立程序）'; Path = $entry }
            }
        }
    }

    $commands = @(Get-Command $Name -All -ErrorAction SilentlyContinue)
    $active = $commands | Select-Object -First 1
    if ($active -is [Management.Automation.AliasInfo]) { $active = $active.ResolvedCommand }
    $activeKey = if ($active.Path) { Get-CliEntryKey $active.Path }
    foreach ($command in @($active) + $commands) {
        if (!$command.Path) { continue }
        $key = Get-CliEntryKey $command.Path
        if (!$entries.Contains($key)) { $entries[$key] = @{ Method = '来源未确认'; Path = $command.Path } }
    }
    if ($commands.Count -and !$activeKey) { Write-Warning "$Name 当前由 PowerShell 的别名或函数等命令接管。" }
    foreach ($key in $entries.Keys) {
        $item = $entries[$key]
        $path = if ($key -eq $activeKey) { $active.Path } elseif ($item.Path) { $item.Path } else { '（全局包已登记，未定位到命令入口）' }
        [pscustomobject]@{ CLI = $Name; '安装方式' = $item.Method; '当前' = $(if ($key -eq $activeKey) { '是' } else { '—' }); '命令路径' = $path }
    }
}

function Show-InstalledCli ([string[]] $Names) {
    $complete = $true
    $managers = @(foreach ($managerName in 'pnpm', 'npm') {
        $cmd = Get-Command $managerName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (!$cmd) { continue }
        try { $installed = @(Get-GlobalPackageNames $cmd.Source) }
        catch { Write-Warning "$managerName 检测不完整：$($_.Exception.Message)"; $complete = $false; continue }
        if (!($Names | Where-Object { $installed -contains $packages[$_] })) { continue }
        $bin = $null
        try { $bin = Get-GlobalBin $managerName $cmd.Source }
        catch { Write-Warning "$managerName 入口检测不完整：$($_.Exception.Message)"; $complete = $false }
        [pscustomobject]@{ Name = $managerName; Bin = $bin; Packages = $installed }
    })
    $rows = @(foreach ($name in $Names) { Get-InstalledCli $name $managers })
    if ($rows.Count) { $rows | Format-Table -AutoSize -Wrap | Out-Host }
    $missing = @($Names | Where-Object { $rows.CLI -notcontains $_ })
    if ($missing.Count) { Write-Host "未检测到：$($missing -join '、')" }
    return $complete
}

function Install-GlobalPackage ([string] $ManagerName, [string] $ManagerPath, [string] $Package) {
    if ($ManagerName -eq 'pnpm') {
        $installArgs = @('add', '-g')
        # 这两个包需要 postinstall 放置可执行文件，只放行当前安装的包。
        if ($Package -in 'bun', '@anthropic-ai/claude-code' -and ((& $ManagerPath add --help) -match '--allow-build')) {
            $installArgs += "--allow-build=$Package"
        }
    } else {
        $installArgs = @('install', '-g')
    }
    & $ManagerPath @installArgs "${Package}@latest" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$ManagerName 安装 $Package 失败，退出码 $LASTEXITCODE。" }
}

function Uninstall-GlobalPackage ([string] $Package, [switch] $AllowMissingManagers) {
    $managers = @(foreach ($name in 'pnpm', 'npm') {
        Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    })
    if (!$managers.Count) {
        if ($AllowMissingManagers) { Write-Host '未找到 pnpm 或 npm，跳过全局包检查。'; return }
        throw "找不到 pnpm 或 npm，无法检查 $Package 的全局安装。"
    }

    $removed = $false
    $failures = @()
    foreach ($manager in $managers) {
        try {
            # 两个包管理器可能各自装有一份，只卸载全局直接依赖。
            if (@(Get-GlobalPackageNames $manager.Source) -notcontains $Package) { continue }

            & $manager.Source remove -g $Package | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "卸载失败，退出码 $LASTEXITCODE。" }
            if (@(Get-GlobalPackageNames $manager.Source) -contains $Package) { throw "卸载后仍检测到全局包 $Package。" }
            $removed = $true
            Write-Host "已从 $($manager.Name) 卸载 $Package。"
        } catch { $failures += "$($manager.Name) $($_.Exception.Message)" }
    }
    if ($failures.Count) { throw ($failures -join '；') }
    if (!$removed) { Write-Host "未检测到 $Package 的全局安装，已跳过。" }
}

function Assert-GeminiRemoved {
    $remaining = Get-Command gemini -CommandType Application, ExternalScript -All -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($remaining) { throw "Gemini 入口仍存在，已保留用户数据：$($remaining.Source)" }
    $bins = @($env:PNPM_HOME, $env:npm_config_prefix, (Join-Path $env:APPDATA 'npm'), (Join-Path $env:USERPROFILE '.local\bin'))
    if ($env:PNPM_HOME) { $bins += Join-Path $env:PNPM_HOME 'bin' }
    foreach ($managerName in 'pnpm', 'npm') {
        $manager = Get-Command $managerName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($manager) { $bins += Get-GlobalBin $managerName $manager.Source }
    }
    foreach ($bin in $bins) {
        if (!$bin) { continue }
        foreach ($suffix in '.exe', '.cmd', '.bat', '.ps1', '') {
            $entry = Join-Path $bin ('gemini' + $suffix)
            if ([IO.File]::Exists($entry)) { throw "Gemini 入口仍存在，已保留用户数据：$entry" }
        }
    }
}

function Uninstall-ClaudeNative {
    $profileDir = (Get-Item -LiteralPath $env:USERPROFILE -Force).FullName
    $binary = Join-Path $profileDir '.local\bin\claude.exe'
    $versions = Join-Path $profileDir '.local\share\claude'
    # 父目录若被重定向，先报出实际路径，避免跨目录删除。
    foreach ($relative in '.local', '.local\bin', '.local\share', '.local\share\claude') {
        $path = Join-Path $profileDir $relative
        if ((Test-Path -LiteralPath $path) -and
            ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "安装路径包含目录链接，请手动检查：$path"
        }
    }
    $hasBinary = Test-Path -LiteralPath $binary
    $hasVersions = Test-Path -LiteralPath $versions
    if (!$hasBinary -and !$hasVersions) { Write-Host '未检测到 Claude Code 原生安装，已跳过。'; return }
    if ($hasVersions) {
        $link = Get-ChildItem -LiteralPath $versions -Directory -Attributes ReparsePoint -Recurse -Force |
            Select-Object -First 1
        if ($link) { throw "版本目录包含目录链接，请手动检查：$($link.FullName)" }
    }
    if ($hasBinary) { [IO.File]::Delete($binary) }
    if ($hasVersions) { [IO.Directory]::Delete($versions, $true) }
    Write-Host '已卸载 Claude Code 原生程序。'
}

function Uninstall-CodexNative {
    $configDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $configDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($configDir)
    $packagesDir = Join-Path $configDir 'packages'
    $root = Join-Path $packagesDir 'standalone'
    $current = Join-Path $root 'current'
    $releasePrefix = (Join-Path $root 'releases') + '\'
    $bin = Get-Item -LiteralPath (Get-NativeBin 'codex') -Force -ErrorAction SilentlyContinue
    foreach ($dir in $configDir, $packagesDir, $root) {
        $item = Get-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Codex 安装目录包含链接，请手动检查：$dir"
        }
    }
    $lock = $null
    $lockPath = Join-Path $root 'install.lock'
    try {
        if (Test-Path -LiteralPath $root -PathType Container) {
            # 与官方安装器共用文件锁，避免在更新期间清理版本目录。
            $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            $links = @(Get-ChildItem -LiteralPath $root -Recurse -Force -Directory -Attributes ReparsePoint)
            foreach ($link in $links) {
                if ($link.FullName -ne $current -or $link.LinkType -ne 'Junction' -or
                    !([string]$link.Target).StartsWith($releasePrefix, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Codex 版本目录包含未知链接，请手动检查：$($link.FullName)"
                }
            }
        }
        # 可见 bin 是官方安装器创建的目录联接。自定义目录可能含有其他程序。
        if ($bin -and $bin.LinkType -eq 'Junction') {
            $destination = [string]$bin.Target
            if ($destination -in $current, (Join-Path $current 'bin') -or
                $destination.StartsWith($releasePrefix, [StringComparison]::OrdinalIgnoreCase)) {
                [IO.Directory]::Delete($bin.FullName)
            }
        }
        if (!$lock) { return }
        foreach ($link in $links) { [IO.Directory]::Delete($link.FullName) }
        foreach ($entry in Get-ChildItem -LiteralPath $root -Force) {
            if ($entry.FullName -eq $lockPath) { continue }
            if ($entry.PSIsContainer) { [IO.Directory]::Delete($entry.FullName, $true) }
            else { [IO.File]::Delete($entry.FullName) }
        }
    } finally { if ($lock) { $lock.Dispose() } }
    [IO.File]::Delete($lockPath)
    [IO.Directory]::Delete($root)
    Write-Host '已卸载 Codex 原生程序。'
}

function Uninstall-Tool ([string] $Name) {
    $failures = @()
    try {
        switch ($Name) {
            claude { Uninstall-ClaudeNative }
            codex  { Uninstall-CodexNative }
            omp    {
                foreach ($bin in Get-InstalledNativeBins 'omp') {
                    $binary = Join-Path $bin 'omp.exe'
                    Assert-DataPath $binary @() @()
                    [IO.File]::Delete($binary)
                    Write-Host "已卸载 Oh My Pi 原生程序：$binary"
                }
            }
        }
    } catch { $failures += $_.Exception.Message }
    try { Uninstall-GlobalPackage $packages[$Name] -AllowMissingManagers:($nativeInstallers.ContainsKey($Name) -or $UninstallMode -eq 'Full') }
    catch { $failures += $_.Exception.Message }
    if ($failures.Count) { throw ($failures -join '；') }
    if ($UninstallMode -eq 'Full' -and $Name -eq 'gemini') { Assert-GeminiRemoved }
}

function Select-UninstallMode ([string[]] $Names) {
    Write-Host "将卸载：$($Names -join ', ')"
    Write-Host '  1  只卸载程序和全局包，保留配置和对话（默认）'
    Write-Host '  2  完整清除，同时永久删除配置、登录信息、扩展、对话、.local\bin 入口、用户级和系统级变量及 API 密钥。共用数据或密钥的程序也会受影响。'
    Write-Host '  0  取消'
    while ($true) {
        try { $answer = Read-Host '请选择 1、2 或 0' }
        catch [System.Management.Automation.PSInvalidOperationException] { return 'ProgramOnly' }
        switch (([string]$answer).Trim()) {
            ''  { return 'ProgramOnly' }
            '1' { return 'ProgramOnly' }
            '2' { return 'Full' }
            '0' { return 'Cancel' }
            default { Write-Host '请输入 1、2 或 0。' }
        }
    }
}

function New-DataLocation ([string] $Path, [string] $Contents, [switch] $FileOnly, [string] $DedicatedName) {
    # 全部目标都用绝对文件系统路径。拒绝盘符相对路径、设备路径、ADS 和目录回退。
    if ($Path -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^?.\\/][^\\/]*[\\/][^\\/]+)' -or
        $Path -match '(?:^|[\\/])\.\.(?:$|[\\/])' -or $Path.Substring(2).Contains(':')) {
        throw "无法安全定位用户数据：$Path"
    }
    $normalized = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    if ($DedicatedName -and [IO.Path]::GetFileName($normalized) -eq $DedicatedName) { $Contents = '' }
    [pscustomobject]@{ Path = $normalized; Contents = $Contents; FileOnly = $FileOnly.IsPresent }
}

function Get-CliDataLocations ([string] $Name) {
    $profileDir = $env:USERPROFILE
    switch ($Name) {
        claude {
            New-DataLocation (Join-Path $profileDir '.claude')
            foreach ($file in '.claude.json', '.claude.json.backup', '.claude-custom-oauth.json') {
                New-DataLocation (Join-Path $profileDir $file) -FileOnly
            }
            foreach ($file in Get-ChildItem -LiteralPath $profileDir -Filter '.claude*.json.backup.*' -File -Force) {
                if ($file.Name -match '^\.claude(?:-custom-oauth)?\.json\.backup\.\d+$') { New-DataLocation $file.FullName -FileOnly }
            }
            if ($env:CLAUDE_CONFIG_DIR) {
                New-DataLocation $env:CLAUDE_CONFIG_DIR '^(?:\.(?:claude(?:-custom-oauth)?\.json(?:\.backup(?:\.\d+)?)?|credentials\.json|config\.json)|settings(?:\.local)?\.json|history\.jsonl|CLAUDE\.md|projects|backups|cache|debug|downloads|file-history|paste-cache|plans|plugins|skills|agents|commands|sessions|tasks|teams|todos|telemetry|shell-snapshots|stats-cache\.json)$' -DedicatedName '.claude'
            }
            New-DataLocation (Join-Path $env:LOCALAPPDATA 'claude-cli-nodejs\Cache')
            foreach ($base in @([IO.Path]::GetTempPath(), $env:CLAUDE_CODE_TMPDIR) | Where-Object { $_ }) {
                New-DataLocation (Join-Path $base 'claude')
            }
        }
        codex {
            New-DataLocation (Join-Path $profileDir '.codex')
            if ($env:CODEX_HOME) {
                New-DataLocation $env:CODEX_HOME '^(?:auth\.json|config\.(?:toml|json)|history\.jsonl|session_index\.jsonl|(?:state|logs|goals|memories)(?:_\d+)?\.sqlite(?:-wal|-shm|-journal)?|models_cache\.json|version\.json|AGENTS(?:\.override)?\.md|sessions|archived_sessions|memories|skills|plugins|prompts|rules|hooks|log|logs|cache|tmp|shell_snapshots|installation_id|instructions\.md|config_backup.*|\.codex-global-state\.json(?:\.backup)?|\.credentials\.json)$' -DedicatedName '.codex'
            }
            if ($env:CODEX_SQLITE_HOME) {
                New-DataLocation $env:CODEX_SQLITE_HOME '^(?:state|logs|goals|memories)(?:_\d+)?\.sqlite(?:-wal|-shm|-journal)?$'
            }
        }
        gemini {
            foreach ($base in @($profileDir, $env:GEMINI_CLI_HOME) | Where-Object { $_ }) {
                New-DataLocation (Join-Path $base '.gemini')
            }
        }
        omp {
            New-DataLocation (Join-Path $profileDir '.omp')
            if ($env:PI_CONFIG_DIR) {
                if ([IO.Path]::IsPathRooted($env:PI_CONFIG_DIR)) { throw 'PI_CONFIG_DIR 应为用户主目录下的相对目录名。' }
                New-DataLocation (Join-Path $profileDir $env:PI_CONFIG_DIR) '^(?:agent|profiles|plugins|cache|webcache|marketplaces\.json|(?:stats|autoqa)\.db(?:-wal|-shm)?)$' -DedicatedName '.omp'
            }
            if ($env:PI_CODING_AGENT_DIR) {
                New-DataLocation $env:PI_CODING_AGENT_DIR '^(?:(?:agent|history|models|transcripts|skill-descriptions)\.db(?:-wal|-shm|-journal)?|config\.ya?ml|(?:settings|auth|models|mcp|ssh)\.json|sessions|custom-session-files|terminal-sessions|memories|extensions|skills|themes|commands|tools|modules|prompts|blobs|cache|omp-(?:debug|crash)\.log)$'
            }
            if ($env:PI_CODING_AGENT_SESSION_DIR) {
                New-DataLocation $env:PI_CODING_AGENT_SESSION_DIR '^(?:--.+--|\d{4}-\d{2}-\d{2}T.+\.jsonl)$'
            }
        }
    }
}

function Assert-DataPath ([string] $Path, [string[]] $Protected, [string[]] $OtherData) {
    $full = [IO.Path]::GetFullPath($Path)
    $prefix = $Path + '\'
    if ($Path.TrimEnd('\') -eq [IO.Path]::GetPathRoot($full).TrimEnd('\')) { throw "拒绝清理卷根目录：$Path" }
    foreach ($systemDir in $env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
        if ($systemDir -and $Path.StartsWith($systemDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "数据路径位于系统目录内：$Path"
        }
    }
    foreach ($dir in $Protected + $OtherData) {
        if ($dir -and ($Path -eq $dir -or $dir.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase))) {
            throw "数据路径与受保护目录重叠：$Path（$dir）"
        }
    }
    foreach ($dir in $OtherData) {
        if ($Path.StartsWith($dir + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "数据路径位于其他工具目录内：$Path" }
    }
    for ($dir = [IO.Directory]::GetParent($full); $dir; $dir = $dir.Parent) {
        if ($dir.Exists -and ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "数据路径经过目录链接：$($dir.FullName)" }
    }
}

function Get-PurgePlan ([string[]] $Names) {
    $locations = @{}
    foreach ($name in $packages.Keys) {
        $items = [Collections.Generic.List[object]]::new()
        try { Get-CliDataLocations $name | ForEach-Object { $items.Add($_) } }
        catch { if ($Names -contains $name) { throw } }
        $locations[$name] = $items.ToArray()
    }
    $protected = @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $env:ProgramData, $env:SystemRoot,
        $env:ProgramFiles, ${env:ProgramFiles(x86)}, [IO.Path]::GetTempPath(), $PSScriptRoot, $PWD.Path)
    $protected += foreach ($folder in 'DesktopDirectory', 'MyDocuments', 'UserProfile', 'CommonApplicationData') {
        [Environment]::GetFolderPath($folder)
    }
    $protected += foreach ($leaf in 'Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music', 'AppData') { Join-Path $env:USERPROFILE $leaf }
    $protected = @($protected | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\') })
    $plan = @{}
    foreach ($name in $Names) {
        $other = @($packages.Keys | Where-Object { $_ -ne $name } | ForEach-Object { $locations[$_].Path })
        $seen = @{}
        $plan[$name] = @(foreach ($item in $locations[$name]) {
            if ($seen.ContainsKey($item.Path)) { continue }
            $seen[$item.Path] = $true
            Assert-DataPath $item.Path $protected $other
            if (Test-Path -LiteralPath $item.Path) {
                $entry = Get-Item -LiteralPath $item.Path -Force
                if ($item.FileOnly -eq [bool]$entry.PSIsContainer) { throw "数据路径类型不符：$($item.Path)" }
                if ($entry.PSIsContainer -and !($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
                    (Test-Path -LiteralPath (Join-Path $item.Path '.git'))) { throw "数据路径是 Git 工作区：$($item.Path)" }
                if (!$item.Contents -and $entry.PSIsContainer -and (Test-ContainsGitWorkspace $entry)) {
                    throw "数据目录包含 Git 工作区，已停止完整卸载：$($item.Path)"
                }
                Write-Host "$name 本机数据：$($item.Path)"
            }
            $item
        })
    }
    return $plan
}

function Remove-DataItem ([IO.FileSystemInfo] $Item) {
    # 只枚举已校验目录的直接子项。联接和符号链接只解除链接，不遍历目标。
    $Item.Refresh()
    if ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $Item.Delete(); return }
    if ($Item -is [IO.DirectoryInfo]) {
        foreach ($child in $Item.EnumerateFileSystemInfos()) { Remove-DataItem $child }
    } elseif ($Item.IsReadOnly) { $Item.IsReadOnly = $false }
    $Item.Delete()
}

function Test-ContainsGitWorkspace ([IO.DirectoryInfo] $Directory) {
    if ($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
    foreach ($child in $Directory.EnumerateFileSystemInfos()) {
        if ($child.Name -eq '.git') { return $true }
        if ($child -is [IO.DirectoryInfo] -and (Test-ContainsGitWorkspace $child)) { return $true }
    }
    return $false
}

function Remove-CliUserData ($Locations) {
    foreach ($location in $Locations) {
        Assert-DataPath $location.Path @() @()
        if (!(Test-Path -LiteralPath $location.Path)) { continue }
        $item = Get-Item -LiteralPath $location.Path -Force
        if ($location.FileOnly -eq [bool]$item.PSIsContainer) { throw "数据路径类型已变化：$($item.FullName)" }
        if (!$location.Contents -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            if ($item.PSIsContainer -and (Test-ContainsGitWorkspace $item)) { throw "数据目录包含 Git 工作区，已停止清除：$($item.FullName)" }
            Remove-DataItem $item
            continue
        }
        foreach ($child in $item.EnumerateFileSystemInfos()) {
            if ($child.Name -notmatch $location.Contents) { continue }
            if ($child -is [IO.DirectoryInfo] -and (Test-ContainsGitWorkspace $child)) {
                Write-Warning "自定义目录内含有 Git 工作区，已保留：$($child.FullName)"
                continue
            }
            Remove-DataItem $child
        }
        if (@($item.EnumerateFileSystemInfos()).Count -eq 0) { $item.Delete() }
        else { Write-Warning "自定义目录含有无法归属的内容，已保留：$($item.FullName)" }
    }
}

function Remove-CliCredentials ([string] $Name) {
    # cmdkey /list 只返回凭据元数据；仅匹配对应 CLI 的通用凭据目标，不输出账户名。
    $pattern = switch ($Name) {
        codex  { '^(?:cli\|[0-9a-f]{16}\.Codex Auth|.+[|:][0-9a-f]{16}\.Codex MCP Credentials)$' }
        gemini { '^(?:gemini-cli-(?:oauth|api-key)/.+|Gemini CLI Extensions .+/.+)$' }
        default { return }
    }
    $cmdKey = Join-Path ([Environment]::SystemDirectory) 'cmdkey.exe'
    $records = & $cmdKey /list
    if ($LASTEXITCODE -ne 0) { throw '无法检查当前用户的 Windows 凭据管理器。' }
    foreach ($line in $records) {
        if ($line -notmatch '^\s*[^:：]+[:：]\s*(LegacyGeneric:target=(.+))\s*$') { continue }
        $target = $Matches[1].TrimEnd()
        if ($Matches[2].TrimEnd() -notmatch $pattern) { continue }
        & $cmdKey "/delete:$target" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "无法删除 $Name 的 Windows 凭据。" }
    }
}

function Get-CliEnvironmentPattern ([string] $Name) {
    switch ($Name) {
        claude { return '^(?:CLAUDECODE|(?:CLAUDE|ANTHROPIC)_.+)$' }
        codex  { return '^(?:CODEX_.+|OPENAI_.+|AZURE_OPENAI_API_KEY)$' }
        gemini { return '^(?:GEMINI_.+|GOOGLE_(?:API_KEY|GENAI_.+|GEMINI_.+))$' }
        omp    {
            # OMP_ 也是 OpenMP 的前缀，不能直接按前缀删除。PI_ 仅限 Oh My Pi 已知的变量名。
            return '^(?:PI_(?:AI_.+|CODING_AGENT_.+|CONFIG_.+|INSTALL_DIR|API_KEY|AUTH_.+|PROFILE|SESSION_.+|ANTHROPIC_.+|OPENAI_.+|CODEX_.+|OPENROUTER_.+|PERPLEXITY_.+' +
                '|ALLOW_SIXEL_PASSTHROUGH|AUTO_QA(?:_PUSH(?:_TOKEN|_URL)?)?|BASH_NO_(?:CI|LOGIN)|BLOCKED_AGENT|BROWSER_(?:RELAY(?:_KEEP_FRONT)?|WEBKIT(?:_PATH)?)' +
                '|BUILD_URL|CACHE_RETENTION|COMMIT_(?:NO_FALLBACK|TEST_FALLBACK)|DEBUG_(?:REDRAW|STARTUP)|DISABLE_(?:LSPMUX|UUTILS_BUILTINS)|EDIT_(?:FUZZY(?:_THRESHOLD)?|VARIANT)' +
                '|FORCE_IMAGE_PROTOCOL|GRAMMARS_URL|HARDWARE_CURSOR|INTENT_(?:DESC|PROMPT|TRACING)|JS|KITTY_PLACEHOLDERS|LINK_(?:HOST|SCHEME)|LOOP_SAMPLER|MAX_FPS|MOTION|NATIVES_DIR' +
                '|NO_(?:DECCARA|DESKTOP_NOTIFY|GLYPH_PROTOCOL|INTERLEAVED_THINKING|KITTY_PLACEHOLDERS|PTY|SYNC_OUTPUT|THINKING_LOOP_GUARD|TITLE)|NOTIFICATIONS|PACKAGE_DIR|PLAN_MODEL' +
                '|PY|PYTHON_(?:IPC_TRACE|SKIP_CHECK)|REQUEST_COMPRESSION|RPC_EMIT_TITLE|SHELL_PREFIX|SLOW_MODEL|SMOL_MODEL|SPINNER_INTERVAL|SPOTLIGHT_.+|STREAM_.+|STRICT_EDIT_MODE' +
                '|TASK_MAX_OUTPUT_(?:BYTES|LINES)|TERMINAL_OWNER_PID|TIMING|TINY_(?:DEVICE|DTYPE)|TOOL_CALL_ID|TUI_.+|WALK_WORKERS)' +
                '|OMP_(?:API_KEY|AUTH_BROKER_.+|AUTORESEARCH_DB_DIR|BUILD_LABEL|DAEMON_IDLE_GRACE_MS|GITHUB_CACHE_DB|LOG_LEVEL|MCP_.+|NO_WEBP|PROFILE|PROMPT_PERTURBATION|SKIP_SETUP|WORKTREE_DIR))$'
        }
    }
}

function Get-CliFilePattern ([string[]] $Names) {
    $entries = '(?:' + ($Names -join '|') + ')(?:\.(?:exe|cmd|ps1|bat)|\.exe\.old(?:\.\d+){0,2})?'
    if ($Names -contains 'omp') { $entries += '|omp\.exe\.\d+\.\d+\.\d+\.bak' }
    return '^(?:' + $entries + ')$'
}

function Clear-CliBins ([string[]] $Names, [switch] $Preview) {
    $localBin = Join-Path $env:USERPROFILE '.local\bin'
    # 验证入口文件的所有上层目录，包括共享的 bin 目录本身。
    Assert-DataPath (Join-Path $localBin 'entry') @() @()
    $bins = @($localBin) + @(foreach ($name in $Names) {
        if ($name -in 'codex', 'omp') {
            $bin = Get-NativeBin $name -Default
            if ((Get-NativeBin $name) -eq $bin) { $bin }
        }
    })
    $entryPattern = Get-CliFilePattern $Names
    $ompFiles = Get-CliFilePattern 'omp'
    $codexBin = Get-NativeBin codex -Default
    $ompBin = Get-NativeBin omp -Default
    foreach ($bin in $bins) {
        Assert-DataPath $bin @($env:USERPROFILE, $env:LOCALAPPDATA) @()
        try { $dir = Get-Item -LiteralPath $bin -Force -ErrorAction Stop }
        catch [System.Management.Automation.ItemNotFoundException] { $dir = $null }
        if ($dir) {
            if (!$dir.PSIsContainer) { continue }
            if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                # Codex 原生卸载会验证并解除其专用目录联接。
                if ($Preview -and $bin -eq $codexBin) { $bin }
                continue
            }
            $hasOther = $false
            foreach ($entry in $dir.EnumerateFileSystemInfos()) {
                if ($entry -is [IO.FileInfo] -and (($bin -eq $localBin -and $entry.Name -match $entryPattern) -or
                    ($bin -eq $ompBin -and $entry.Name -match $ompFiles))) {
                    if (!$Preview) { $entry.Delete() }
                    continue
                }
                $hasOther = $true
            }
            if ($hasOther) { continue }
            if (!$Preview) { $dir.Delete() } # 非递归，遇到并发写入的新文件会失败。
        }
        if (!$Preview -and $bin -eq $codexBin) {
            $parent = [IO.Directory]::GetParent($bin)
            if ($parent.Exists -and !@($parent.EnumerateFileSystemInfos()).Count) { $parent.Delete() }
        }
        $bin
    }
}

function Open-CliEnvironmentKey ([string] $Scope, [bool] $Writable) {
    if ($Scope -eq 'Machine') {
        return [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $Writable)
    }
    return [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $Writable)
}

function Show-CliEnvironment ([string[]] $Names) {
    $patterns = foreach ($name in $Names) { Get-CliEnvironmentPattern $name }
    $pattern = $patterns -join '|'
    $files = Get-CliFilePattern $Names
    $localBin = Join-Path $env:USERPROFILE '.local\bin'
    $installVars = @{ codex = 'CODEX_INSTALL_DIR'; omp = 'PI_INSTALL_DIR' }
    $dirNames = @{ claude = 'claude|claude-code'; gemini = 'gemini|gemini-cli'; codex = 'codex'; omp = 'omp|oh-my-pi|pi-coding-agent' }
    $segments = ($Names | ForEach-Object { $dirNames[$_] }) -join '|'
    $dirPattern = '(?:^|[\\/])\.?(?:' + $segments + ')(?:[\\/]|$)'
    $scanned = @{}
    $complete = $true
    foreach ($scope in 'User', 'Machine', 'Process') {
        $key = $null
        $knownBins = @(foreach ($name in $Names) { Get-NativeBin $name -Default; Get-NativeBin $name })
        if ($scope -eq 'Process') {
            $vars = [Environment]::GetEnvironmentVariables('Process').Keys
            $raw = $env:Path
        } else {
            $key = Open-CliEnvironmentKey $scope $false
            $vars = @()
            $raw = ''
            if ($key) {
                try {
                    $vars = $key.GetValueNames()
                    $raw = $key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    foreach ($name in $Names) {
                        if ($installVars.ContainsKey($name)) { $knownBins += $key.GetValue($installVars[$name], '') }
                    }
                } finally { $key.Dispose() }
            }
        }
        $found = @($vars -match $pattern | Sort-Object)
        $label = @{ User = '用户'; Machine = '系统'; Process = '当前进程' }[$scope]
        if ($found.Count) { Write-Host "$label 环境变量和密钥名：$($found -join '、')" }
        else { Write-Host "$label 环境变量和密钥名：未发现匹配项" }
        $rows = @(foreach ($entry in ($raw -split ';' | Select-Object -Unique)) {
            $dir = [Environment]::ExpandEnvironmentVariables($entry.Trim().Trim('"')).Replace('/', '\')
            if (!$dir) { continue }
            $path = $dir.TrimEnd('\')
            $shared = $path -eq $localBin
            $known = $path -in $knownBins -or $path -match $dirPattern
            if (!$scanned.ContainsKey($dir)) {
                try {
                    $scanned[$dir] = @([IO.DirectoryInfo]::new($dir).EnumerateFiles() | Where-Object Name -match $files | ForEach-Object Name)
                } catch [IO.DirectoryNotFoundException], [IO.DriveNotFoundException] { $scanned[$dir] = @() }
                catch { $complete = $false; $scanned[$dir] = @(); Write-Warning "无法检查此 PATH 目录内的文件：$entry" }
            }
            $matchesFound = $scanned[$dir]
            if ($matchesFound.Count) { "$entry  [$($matchesFound -join '、')]" }
            elseif ($shared) { "$entry  [共享目录]" }
            elseif ($known) { "$entry  [匹配工具目录名或安装路径]" }
        })
        if (!$rows.Count) { Write-Host "$label PATH：未发现匹配项" }
        else { foreach ($row in $rows) { Write-Host "$label PATH：$row" } }
    }
    return $complete
}

function Get-CleanedPath ([string] $Raw, [string[]] $Bins, [string] $Scope) {
    $entries = foreach ($entry in ($Raw -split ';')) {
        $path = $entry.Trim().Trim('"')
        # 机器级 %USERPROFILE% 等模板供其他用户使用，只处理指向本用户目录的具体路径。
        if ($Scope -ne 'Machine') { $path = [Environment]::ExpandEnvironmentVariables($path) }
        if ($Bins -notcontains $path.Replace('/', '\').TrimEnd('\')) { $entry }
    }
    return $entries -join ';'
}

function Update-CliEnvironment ([string] $Pattern, [string[]] $Bins, [switch] $CheckOnly) {
    foreach ($scope in 'Machine', 'User') {
        $key = Open-CliEnvironmentKey $scope $false
        if (!$key) { continue }
        try {
            $names = @($key.GetValueNames() -match $Pattern)
            $raw = $key.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $changePath = $raw -is [string] -and (Get-CleanedPath $raw $Bins $scope) -cne $raw
            if (!$names.Count -and !$changePath) { continue }
        } finally { $key.Dispose() }
        try { $key = Open-CliEnvironmentKey $scope $true }
        catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
            if ($scope -eq 'Machine') { throw '清理系统级环境变量或 PATH 需要写入权限，请以管理员身份打开 PowerShell 后重试。' }
            throw
        }
        if (!$key) { throw "无法打开 $scope 环境变量进行写入。" }
        try {
            if ($CheckOnly) { continue }
            # 以写入时的 PATH 为准，保留其他条目的顺序、原文和注册表类型。
            $raw = $key.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($raw -is [string]) {
                $clean = Get-CleanedPath $raw $Bins $scope
                if ($raw -cne $clean) {
                    $key.SetValue('Path', $clean, $key.GetValueKind('Path'))
                    $script:environmentChanged = $true
                }
            }
            foreach ($name in ($key.GetValueNames() -match $Pattern)) {
                $key.DeleteValue($name, $false)
                $script:environmentChanged = $true
                Write-Host "已清除 $scope 环境变量 $name"
            }
        } finally { $key.Dispose() }
    }
    if (!$CheckOnly) {
        $env:Path = Get-CleanedPath $env:Path $Bins 'Process'
        foreach ($name in ([Environment]::GetEnvironmentVariables('Process').Keys -match $Pattern)) {
            Set-ProcessEnvironmentValue $name $null
        }
    }
}

function Send-EnvironmentChange {
    if (!('AiCli.EnvironmentNotice' -as [type])) {
        $method = '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr SendMessageTimeout(System.IntPtr window, uint message, System.UIntPtr wParam, string setting, uint flags, uint timeout, out System.UIntPtr result);'
        Add-Type -Namespace AiCli -Name EnvironmentNotice -MemberDefinition $method
    }
    $result = [UIntPtr]::Zero
    [void][AiCli.EnvironmentNotice]::SendMessageTimeout([IntPtr]65535, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 1000, [ref]$result)
}

function Get-VerifiedCli ([string] $Bin, [string] $Name, [switch] $Native, [switch] $Quiet) {
    # 从实际安装目录验证，避免 PATH 上已有的另一份同名程序造成误判。
    $extensions = if ($Native) { '.exe' } else { '.exe', '.cmd', '.bat', '.ps1' }
    foreach ($ext in $extensions) {
        $entry = Join-Path $Bin ($Name + $ext)
        if (Test-Path -LiteralPath $entry -PathType Leaf) {
            $versionArgs = @('--version')
            if ($Quiet) { & $entry @versionArgs > $null; $ok = $? } else { & $entry @versionArgs | Out-Host; $ok = $? }
            if (!$ok -or ($ext -ne '.ps1' -and $LASTEXITCODE -ne 0)) { throw "$entry --version 验证失败。" }
            if (!$Quiet) { Write-Host "已验证 $entry" }
            return $entry
        }
    }
    throw "安装命令已结束，但在 $Bin 中找不到 $Name 的启动文件。"
}

function Get-PathNativeBins ([string] $Name, [string[]] $Known) {
    $onPath = @(Get-Command "$Name.exe" -CommandType Application -All -ErrorAction SilentlyContinue |
        ForEach-Object { [IO.Path]::GetDirectoryName($_.Path) } | Where-Object { $_ -notin $Known } | Select-Object -Unique)
    if (!$onPath.Count) { return }
    $globalBins = @(foreach ($managerName in 'pnpm', 'npm') {
        $manager = Get-Command $managerName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($manager) {
            try { (Get-GlobalBin $managerName $manager.Source).TrimEnd('\') }
            catch { Write-Warning "无法识别 $managerName 的全局目录，继续检查 PATH 入口。" }
        }
    })
    $onPath | Where-Object { $_ -notin $globalBins }
}

function Resolve-InstalledCli ([string] $Name, [switch] $ForConfiguration, [switch] $Optional) {
    $known = @(Get-InstalledNativeBins $Name)
    $failures = @()
    foreach ($source in '原生', 'PATH 原生', 'pnpm', 'npm') {
        $native = $source -in '原生', 'PATH 原生'
        try {
            if ($source -eq '原生') {
                $bins = $known
            } elseif ($source -eq 'PATH 原生') {
                $bins = @(Get-PathNativeBins $Name $known)
            } else {
                $manager = Get-Command $source -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if (!$manager -or @(Get-GlobalPackageNames $manager.Source) -notcontains $packages[$name]) { continue }
                $bins = @(Get-GlobalBin $source $manager.Source)
            }
        } catch { $failures += "$source 来源检查失败：$($_.Exception.Message)"; continue }

        foreach ($bin in $bins) {
            try {
                return Get-VerifiedCli $bin $name -Native:$native -Quiet
            } catch { $failures += "$source 的 $name 不可用：$($_.Exception.Message)" }
        }
    }
    if ($ForConfiguration) {
        foreach ($command in Get-Command $Name -CommandType Application -All -ErrorAction SilentlyContinue) {
            if ([IO.Path]::GetExtension($command.Path) -notin '.cmd', '.bat') { continue }
            try {
                $versionArgs = @('--version')
                & $command.Path @versionArgs > $null
                if ($LASTEXITCODE -eq 0) { return $command.Path }
                throw "退出码 $LASTEXITCODE"
            } catch { $failures += "$($command.Path) 版本检查失败：$($_.Exception.Message)" }
        }
    }
    if ($failures.Count) { throw ($failures -join '；') }
    if ($Optional) { return }
    throw "没有可用的 $name 安装（已依次尝试原生、pnpm、npm）。可用 ai ls $name 检查，或用 ai $name 安装。"
}

function Install-NativeCli ([string] $Name, [switch] $Update) {
    # 子进程隔离官方安装器的 exit、交互选项和代理设置。
    $bootstrap = {
        param($url, $toolName)
        $ErrorActionPreference = 'Stop'
        $PSDefaultParameterValues['Invoke-WebRequest:UseBasicParsing'] = $true
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        [Net.WebRequest]::DefaultWebProxy = New-Object Net.WebProxy($env:HTTPS_PROXY)
        $response = Invoke-WebRequest -Uri $url -Proxy $env:HTTPS_PROXY
        $source = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray()).TrimStart([char]0xFEFF)
        if (!$source -or $source.TrimStart().StartsWith('<')) { throw "官方安装地址返回了空内容或网页：$url" }
        $installer = [scriptblock]::Create($source)
        if ($toolName -eq 'omp') { & $installer -Binary } else {
            if ($toolName -eq 'codex') { $env:CODEX_NON_INTERACTIVE = '1' }
            & $installer
        }
    }
    $url = $nativeInstallers[$Name]
    $invoke = "& { $bootstrap } '$url' '$Name'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($invoke))
    $action = if ($Update) { '更新' } else { '安装' }
    Write-Host "正在使用官方安装器$action $Name ..."
    & powershell.exe -NoLogo -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Name 原生安装失败，退出码 $LASTEXITCODE。" }
    Get-VerifiedCli (Get-NativeBin $Name) $Name -Native
}

function Install-BunIfNeeded ([string] $ManagerName, [string] $ManagerPath, [string] $Bin) {
    $bun = Get-Command bun -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($bun) {
        $version = & $bun.Source --version | Select-Object -Last 1
        if ($LASTEXITCODE -eq 0 -and $version -match '^(\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge [version]'1.4.4') {
            return
        }
    }
    Write-Host '正在安装 Oh My Pi 所需的 Bun 运行时。'
    Install-GlobalPackage $ManagerName $ManagerPath 'bun'
    Get-VerifiedCli $Bin 'bun' | Out-Null
}

function Install-Tool ([string] $Name) {
    if ($nativeInstallers.ContainsKey($Name)) {
        try { return Install-NativeCli $Name }
        catch { Write-Warning "$($_.Exception.Message) 将尝试全局包安装。" }
    }

    $originalPath = $env:Path
    foreach ($managerName in 'pnpm', 'npm') {
        $command = Get-Command $managerName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (!$command) { continue }
        try {
            $bin = Get-GlobalBin $managerName $command.Source
            $env:Path = "$bin;$originalPath"
            Write-Host "正在使用 $managerName 安装 $Name ..."
            if ($Name -eq 'omp') { Install-BunIfNeeded $managerName $command.Source $bin }
            Install-GlobalPackage $managerName $command.Source $packages[$Name]
            $cli = Get-VerifiedCli $bin $Name
            if (($originalPath -split ';').TrimEnd('\') -notcontains $bin.TrimEnd('\')) {
                Write-Warning "要在新终端中运行 $Name，请将 $bin 加入用户 PATH。"
            }
            return $cli
        } catch {
            $env:Path = $originalPath
            Write-Warning "$managerName 安装 $Name 失败：$($_.Exception.Message)"
        }
    }
    throw "$Name 的安装方式均不可用或未通过版本验证。"
}

function Update-Tool ([string] $Name) {
    $cli = $null
    $failures = @()
    $installDirVariable = @{ codex = 'CODEX_INSTALL_DIR'; omp = 'PI_INSTALL_DIR' }[$Name]
    $originalInstallDir = if ($installDirVariable) { [Environment]::GetEnvironmentVariable($installDirVariable, 'Process') }
    foreach ($bin in @(Get-InstalledNativeBins $Name)) {
        try {
            if ($installDirVariable) { Set-ProcessEnvironmentValue $installDirVariable $bin }
            $updatedCli = Install-NativeCli $Name -Update
            if (!$cli) { $cli = $updatedCli }
        } catch { $failures += "原生安装（$bin）：$($_.Exception.Message)" }
        finally {
            if ($installDirVariable) { Set-ProcessEnvironmentValue $installDirVariable $originalInstallDir }
        }
    }

    foreach ($managerName in 'pnpm', 'npm') {
        $manager = Get-Command $managerName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (!$manager) { continue }
        try {
            if (@(Get-GlobalPackageNames $manager.Source) -notcontains $packages[$Name]) { continue }
            $bin = Get-GlobalBin $managerName $manager.Source
            $originalPath = $env:Path
            try {
                $env:Path = "$bin;$originalPath"
                if ($Name -eq 'omp') { Install-BunIfNeeded $managerName $manager.Source $bin }
                Write-Host "正在使用 $managerName 更新 $Name ..."
                Install-GlobalPackage $managerName $manager.Source $packages[$Name]
                $updatedCli = Get-VerifiedCli $bin $Name
                if (!$cli) { $cli = $updatedCli }
            } finally { $env:Path = $originalPath }
        } catch { $failures += "$managerName：$($_.Exception.Message)" }
    }

    if ($failures.Count) { throw ($failures -join '；') }
    if ($cli) { return $cli }
    if (Get-Command $Name -All -ErrorAction SilentlyContinue | Where-Object Path | Select-Object -First 1) {
        throw "检测到 $Name 命令，但无法确认其安装来源；请先运行 ai ls 检查。"
    }
    return $null
}

# 只改指定字段的文本，保留其他值的精度、大小写、格式及 Gemini 允许的 JSON 注释。
$jsonString = '"(?:\\.|[^"\\])*"'
$jsonComment = '//[^\r\n]*|/\*[\s\S]*?\*/'
$jsonTokens = [regex]"(?>\s+|$jsonComment)*(?<token>$jsonString|[{}\[\],:]|[^\s{}\[\],:/]+)"

function Set-JsonField ([string] $Text, [string[]] $Keys, $Value) {
    $tokens = $jsonTokens.Matches($Text)
    $index = 0
    for ($level = 0; $level -lt $Keys.Count; $level++) {
        $open = $tokens[$index].Groups['token']
        if ($open.Value -ne '{') { throw '配置字段的上级必须是 JSON 对象。' }
        $index++
        $first = $index
        while ($tokens[$index].Groups['token'].Value -ne '}') {
            if ($index + 2 -ge $tokens.Count -or $tokens[$index + 1].Groups['token'].Value -ne ':') {
                throw '无法定位配置中的 JSON 字段。'
            }
            $token = $tokens[$index].Groups['token'].Value
            if (!$token.StartsWith('"')) { throw '配置中的字段名应使用双引号。' }
            $name = if ($token.Contains('\')) { $token | ConvertFrom-Json } else { $token.Trim('"') }
            $index += 2
            $start = $tokens[$index].Groups['token']
            $found = $name -ceq $Keys[$level]
            if ($found -and $level -lt $Keys.Count - 1) { break }
            # 跳过整个值，包括嵌套的数组和对象。
            $depth = 0
            do {
                if ($index -ge $tokens.Count) { throw '配置中的 JSON 值不完整。' }
                $end = $tokens[$index].Groups['token']
                if ($end.Value -in '{', '[') { $depth++ }
                if ($end.Value -in '}', ']') { $depth-- }
                $index++
            } while ($depth -gt 0)
            if ($found) {
                $replacement = ConvertTo-Json -InputObject $Value -Compress
                return $Text.Remove($start.Index, $end.Index + $end.Length - $start.Index).Insert($start.Index, $replacement)
            }
            if ($tokens[$index].Groups['token'].Value -eq ',') { $index++ }
        }
        if ($tokens[$index].Groups['token'].Value -eq '}') {
            for ($i = $Keys.Count - 1; $i -gt $level; $i--) { $Value = @{ $Keys[$i] = $Value } }
            $member = '"' + $Keys[$level] + '": ' + (ConvertTo-Json -InputObject $Value -Compress)
            if ($index -gt $first) { $member += ',' }
            return $Text.Insert($open.Index + 1, $member)
        }
    }
}

function Update-FirstRunJson ([string] $Path, [scriptblock] $Edit) {
    $exists = [IO.File]::Exists($Path)
    $original = if ($exists) { [IO.File]::ReadAllText($Path) } else { '{}' }
    try {
        $plain = [regex]::Replace($original, "$jsonString|$jsonComment", {
            param($match)
            if ($match.Value.StartsWith('"')) { return $match.Value }
            return ' '
        })
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            $config = ConvertFrom-Json -InputObject $plain -AsHashtable -ErrorAction Stop
        } else {
            Add-Type -AssemblyName System.Web.Extensions
            $reader = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
            $reader.MaxJsonLength = [int]::MaxValue
            $config = $reader.DeserializeObject($plain)
        }
        if ($config -isnot [Collections.IDictionary] -or !$plain.TrimStart().StartsWith('{')) { throw 'object expected' }
    } catch { throw "配置文件不是有效的 JSON 对象，请检查 $Path。" }
    $updated = & $Edit $config $original
    if ($updated -ceq $original) { return }

    $dir = [IO.Path]::GetDirectoryName($Path)
    [void][IO.Directory]::CreateDirectory($dir)
    $temp = Join-Path $dir ([IO.Path]::GetRandomFileName())
    try {
        if ($exists) {
            # 配置可能已有凭据。临时副本写入内容前，先沿用原文件的访问权限。
            [IO.File]::Create($temp).Dispose()
            Set-Acl -LiteralPath $temp -AclObject (Get-Acl -LiteralPath $Path)
        }
        [IO.File]::WriteAllText($temp, $updated, [Text.UTF8Encoding]::new($false))
        if ($exists) {
            if ([IO.File]::ReadAllText($Path) -cne $original) { throw "配置已被其他进程修改，请重试：$Path" }
            [IO.File]::Replace($temp, $Path, [System.Management.Automation.Language.NullString]::Value)
        } else {
            [IO.File]::Move($temp, $Path)
        }
    } finally { [IO.File]::Delete($temp) }
}

function Initialize-Claude {
    $base = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { $env:USERPROFILE }
    $filename = if ($env:CLAUDE_CODE_CUSTOM_OAUTH_URL) { '.claude-custom-oauth.json' } else { '.claude.json' }
    $path = Join-Path $base $filename
    $legacyDir = if ($env:CLAUDE_CONFIG_DIR) { $base } else { Join-Path $base '.claude' }
    $legacy = Join-Path $legacyDir '.config.json'
    if ([IO.File]::Exists($legacy) -and ((Get-Item -LiteralPath $legacy -Force).Length -gt 0 -or ![IO.File]::Exists($path))) {
        $path = $legacy
    }
    Update-FirstRunJson $path {
        param($config, $raw)
        if ($config.hasCompletedOnboarding -isnot [bool] -or !$config.hasCompletedOnboarding) {
            $raw = Set-JsonField $raw 'hasCompletedOnboarding' $true
        }
        if (![string]::IsNullOrWhiteSpace($env:ANTHROPIC_API_KEY)) {
            $key = $env:ANTHROPIC_API_KEY.Trim()
            # 与 Claude 交互确认时使用相同的标识，保留用户之前拒绝的密钥。
            $suffix = $key.Substring([Math]::Max(0, $key.Length - 20))
            $responses = $config.customApiKeyResponses
            if ($responses.approved -cnotcontains $suffix -and $responses.rejected -cnotcontains $suffix) {
                if ($key.Length -le 20) {
                    Write-Warning 'Claude 的密钥确认记录保留末 20 个字符；当前短密钥会完整保存在用户配置中。'
                }
                $approved = [string[]](@($responses.approved | Where-Object { $_ }) + $suffix)
                $raw = Set-JsonField $raw @('customApiKeyResponses', 'approved') $approved
            }
        }
        return $raw
    }
    Write-Host 'Claude Code 已配置为跳过首次向导。调用模型仍需有效账号、密钥或供应商配置。'
}

function Initialize-Gemini {
    $base = if ($env:GEMINI_CLI_HOME) { $env:GEMINI_CLI_HOME } else { $env:USERPROFILE }
    $dir = Join-Path $base '.gemini'
    Update-FirstRunJson (Join-Path $dir 'settings.json') {
        param($config, $raw)
        if ($config.security.auth.selectedType -or $config.security.auth.useExternal) {
            Write-Host 'Gemini CLI 已有认证方式。'
            return $raw
        }
        $type = if ($config.security.auth.enforcedType) { $config.security.auth.enforcedType }
                elseif ($env:GEMINI_DEFAULT_AUTH_TYPE -in 'gemini-api-key', 'vertex-ai', 'oauth-personal', 'compute-default-credentials', 'gateway', 'cloud-shell') { $env:GEMINI_DEFAULT_AUTH_TYPE }
                elseif ($env:GOOGLE_GENAI_USE_GCA -eq 'true') { 'oauth-personal' }
                elseif ($env:GOOGLE_GENAI_USE_VERTEXAI -eq 'true') { 'vertex-ai' }
                elseif ($env:GOOGLE_GEMINI_BASE_URL) { 'gateway' }
                elseif ($env:GEMINI_API_KEY) { 'gemini-api-key' }
                elseif ($env:GOOGLE_API_KEY) { 'vertex-ai' }
                elseif ($env:GEMINI_CLI_USE_COMPUTE_ADC -eq 'true' -or $env:CLOUD_SHELL -eq 'true') { 'compute-default-credentials' }
                elseif ([IO.File]::Exists((Join-Path $dir 'oauth_creds.json'))) { 'oauth-personal' }
        if (!$type) {
            Write-Warning 'Gemini CLI 未找到预配的认证方式；可设置 GEMINI_API_KEY 后重跑 -Tool gemini -ConfigureOnly。'
            return $raw
        }
        Write-Host "Gemini CLI 预选认证方式 $type。"
        return Set-JsonField $raw @('security', 'auth', 'selectedType') $type
    }
}

function Initialize-Codex ([string] $Cli) {
    # Windows PowerShell 5.1 会把原生命令的 stderr 包装成 ErrorRecord。
    $ErrorActionPreference = 'Continue'
    $status = & $Cli login status 2>&1
    if ($LASTEXITCODE -eq 0) { Write-Host 'Codex 已有登录状态。'; return }
    if (($status | ForEach-Object { "$_".Trim() }) -notcontains 'Not logged in') {
        throw 'Codex 登录状态检查失败，请运行 codex login status 查看原因。'
    }
    if ([string]::IsNullOrWhiteSpace($env:OPENAI_API_KEY)) {
        Write-Warning 'Codex 未检测到已有登录或 OPENAI_API_KEY；默认服务首次使用仍需认证。'
        return
    }
    # 某些 PowerShell 配置会给管道加 BOM，Codex 会将它当成密钥的第一个字符。
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $oldEncoding = [Console]::InputEncoding
    try {
        [Console]::InputEncoding = $OutputEncoding
        $env:OPENAI_API_KEY | & $Cli login --with-api-key *> $null
        if ($LASTEXITCODE -ne 0) { throw 'Codex 导入 OPENAI_API_KEY 失败。' }
    } finally { [Console]::InputEncoding = $oldEncoding }
    Write-Host 'Codex 已通过标准输入保存 API 密钥。'
}

if ($Launch) {
    try {
        $entry = Resolve-InstalledCli $Launch
        [string[]]$launchArgs = if ($Launch -eq 'codex') { '--yolo' } else { '--dangerously-skip-permissions' }
        & $entry @launchArgs
        exit $LASTEXITCODE
    } catch {
        Write-Error $_ -ErrorAction Continue
        exit 1
    }
}

$targets = if ($Tool -contains 'all') { @($packages.Keys) } else { $Tool | Select-Object -Unique }
if ($Check) {
    if (Show-CliEnvironment $targets) { exit 0 }
    exit 1
}
if ($List) {
    if (Show-InstalledCli $targets) { exit 0 }
    exit 1
}
$purgePlan = @{}
if ($Uninstall) {
    if (!$UninstallMode) {
        $choice = Select-UninstallMode $targets
        if ($choice -eq 'Cancel') { Write-Host '已取消卸载。'; exit 0 }
        $UninstallMode = $choice
    }
    if ($UninstallMode -eq 'Full') {
        $purgePlan = Get-PurgePlan $targets
        $patterns = foreach ($name in $targets) { Get-CliEnvironmentPattern $name }
        $candidateBins = @(Clear-CliBins $targets -Preview)
        Update-CliEnvironment ($patterns -join '|') $candidateBins -CheckOnly
    }
}
$environmentChanged = $false
$oldPath = $env:Path
$savedProxy = @{}
$failed = @()
try {
    if (!$ConfigureOnly -and !$Uninstall) {
        foreach ($key in 'HTTP_PROXY', 'HTTPS_PROXY', 'npm_config_proxy', 'npm_config_https_proxy') {
            $savedProxy[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
            [Environment]::SetEnvironmentVariable($key, $Proxy.AbsoluteUri, 'Process')
        }
        Write-Host "使用代理 $($Proxy.Scheme)://$($Proxy.Authority)"
    }
    foreach ($target in $targets) {
        try {
            if ($Uninstall) {
                Uninstall-Tool $target
                if ($UninstallMode -eq 'Full') {
                    Remove-CliUserData $purgePlan[$target]
                    Remove-CliCredentials $target
                    $emptyBins = @(Clear-CliBins $target)
                    Update-CliEnvironment (Get-CliEnvironmentPattern $target) $emptyBins
                }
                continue
            }
            if ($ConfigureOnly) {
                $cli = Resolve-InstalledCli $target -ForConfiguration -Optional:($Tool -contains 'all')
                if (!$cli) {
                    Write-Warning "未找到 $target，已跳过。"
                    continue
                }
            } elseif ($Update) {
                $cli = Update-Tool $target
                if (!$cli) {
                    if ($Tool -contains 'all') {
                        Write-Host "未检测到 $target，已跳过。"
                        continue
                    }
                    throw "未检测到已安装的 $target；更新操作不会安装新工具。"
                }
            } else {
                $cli = Install-Tool $target
            }
            if (!$Update) {
                switch ($target) {
                    claude { Initialize-Claude }
                    codex  { Initialize-Codex $cli }
                    gemini { Initialize-Gemini }
                    omp    {
                        & $cli config set startup.setupWizard false | Out-Host
                        if ($LASTEXITCODE -ne 0) { throw 'Oh My Pi 设置首次向导失败。' }
                    }
                }
            }
        } catch {
            $failed += $target
            Write-Warning "$target 处理失败：$($_.Exception.Message)"
        } finally { if (!$Uninstall) { $env:Path = $oldPath } }
    }
} finally {
    if (!$Uninstall) { $env:Path = $oldPath }
    if ($environmentChanged) {
        Send-EnvironmentChange
        Write-Host '持久环境变量已更新。请重新打开其他终端和使用这些变量的程序。'
    }
    foreach ($key in $savedProxy.Keys) {
        Set-ProcessEnvironmentValue $key $savedProxy[$key]
    }
}

if ($failed.Count) {
    Write-Warning "需要重试的工具：$($failed -join ', ')"
    exit 1
}
if ($Uninstall) { Write-Host '卸载处理完毕。' }
elseif ($Update) { Write-Host '更新处理完毕。' }
else { Write-Host '首次启动配置处理完毕。' }
exit 0

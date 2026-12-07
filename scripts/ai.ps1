#requires -Version 5.1
param()

$entry = Join-Path $PSScriptRoot 'install-ai-cli.ps1'
# 兼容空格、逗号和 PowerShell 直接传入的数组。
$tools = @(foreach ($argument in $args) {
    foreach ($word in $argument) {
        foreach ($part in (([string]$word) -split ',')) { $part.Trim() }
    }
})
if (!$tools.Count -or ($tools.Count -eq 1 -and $tools[0] -in 'help', '-h', '-help', '--help', '-?')) {
    & $entry -Help
    exit $LASTEXITCODE
}

$options = @{}
switch ($tools[0]) {
    'rm'  { $options.Uninstall = $true }
    'cfg' { $options.ConfigureOnly = $true }
    'ls'  { $options.List = $true }
    'list' { $options.List = $true }
    'check' { $options.Check = $true }
    'update' { $options.Update = $true }
    'up' { $options.Update = $true }
}
if ($options.Count) { $tools = @($tools | Select-Object -Skip 1) }
if ($options.Uninstall -and $tools.Count -and $tools[-1] -in 'keep', 'full') {
    $options.UninstallMode = if ($tools[-1] -eq 'full') { 'Full' } else { 'ProgramOnly' }
    $tools = @($tools | Select-Object -SkipLast 1)
}
if (!$tools.Count -and ($options.List -or $options.Check -or $options.Update)) { $tools = @('all') }
if (!$tools.Count) {
    Write-Error '请指定工具名。操作全部工具时请写 all，例如 ai rm all。'
    exit 2
}
if ($tools.Count -gt 1 -and $tools -contains 'all') {
    Write-Error 'all 代表全部工具，请单独使用。'
    exit 2
}

& $entry -Tool $tools @options
if (!$?) { exit 1 }
exit $LASTEXITCODE

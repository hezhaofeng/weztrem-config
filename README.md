# WezTerm 个人配置

这是一个模块化的 WezTerm 配置，主要面向 Windows 使用，同时保留 macOS/Linux 的基础启动项。入口文件是 `wezterm.lua`，具体配置拆分在 `config/`、事件逻辑拆分在 `events/`，PowerShell 辅助脚本放在 `scripts/`。

## 当前特性

- 默认 Shell：Windows 下通过 `powershell.exe` 启动 `scripts/pwsh-wezterm.ps1`；检测到 PowerShell 7 时自动切换到 `pwsh`，否则使用 Windows PowerShell 5.1。
- 渲染后端：`WebGpu`，优先使用高性能 GPU，`max_fps = 60`；光标缓动为 Constant，`animation_fps = 1` 以降低空闲功耗。
- 主题配色：`Gruvbox dark, medium (base16)`。
- 默认字体：`JetBrainsMono NF`，字号 13。
- 背景：使用纯色 `#161A22`，关闭透明和 Windows 背景特效以降低全屏/还原时的合成压力。
- 标签栏：自定义胶囊标签、进程图标、管理员标识、未读输出提示。
- 状态栏：右侧显示日期时间和电池状态。
- 快捷键：禁用默认键盘绑定；保留 WezTerm 默认鼠标绑定，以支持 Codex、Claude 等全屏终端程序。
- 窗口：启动时自动最大化，规避跨 DPI 显示器切换时窗口自行缩小的上游问题（wezterm/wezterm#4915、#5022）；仅对启动时的首个窗口生效。
- 启动器：集成 PowerShell、cmd、Nushell、Codex、Git worktree、Claude、Gemini、Antigravity、pnpm 更新和 Git Bash。

## 目录结构

```text
.
├── wezterm.lua              # 入口文件
├── config/
│   ├── appearance.lua       # 外观、背景、标签栏、窗口配置
│   ├── bindings.lua         # 键盘和鼠标绑定
│   ├── fonts.lua            # 字体配置
│   ├── general.lua          # 通用行为、链接规则、状态刷新间隔
│   ├── init.lua             # 配置合并辅助
│   └── launch.lua           # 默认 Shell 和启动菜单
├── events/
│   ├── gui-startup.lua      # 启动时最大化窗口
│   ├── new-tab-button.lua   # 新建标签按钮行为
│   ├── right-status.lua     # 右侧状态栏
│   └── tab-title.lua        # 自定义标签标题
├── scripts/
│   ├── ai.ps1               # ai 命令入口
│   ├── install-ai-cli.ps1   # AI CLI 安装、检查、更新和卸载
│   ├── check-env.ps1        # 迁移/环境检测脚本
│   ├── cli-tools.ps1        # Codex、Claude、Gemini、pnpm 辅助别名
│   ├── environment-tools.ps1 # 两种 PowerShell 共用的环境刷新逻辑
│   ├── git-worktree-tools.ps1 # Git worktree 工作流别名
│   └── pwsh-wezterm.ps1     # WezTerm 专用 PowerShell 启动脚本
├── backdrops/               # 背景图片（当前未启用，保留备用）
└── screenshots/             # 截图
```

## 依赖

### 必需项

- WezTerm
- Windows PowerShell 5.1：`powershell.exe`（Windows 必备）
- PowerShell 7：`pwsh`（可选，存在时默认启动脚本自动切换）
- Nerd Font：
  - `JetBrainsMono NF`
  - `MesloLGM Nerd Font`
- 系统字体：
  - `Microsoft YaHei`
  - `Segoe UI Emoji`

### 启动菜单相关可选项

- Nushell：`nu`
- Codex CLI：`codex`
- Claude CLI：`claude`
- Gemini CLI：`gemini`
- Antigravity CLI：`agy`，启动和更新使用本地代理 `127.0.0.1:7890`
- pnpm：`pnpm`
- Git Bash：优先使用 `D:\software\Git\bin\bash.exe`，不存在时从 PATH 中的 Git 安装位置查找

启动菜单和 `gitbash` 别名共用 `scripts/cli-tools.ps1` 中的 `Start-GitBash`，环境检测使用同一套路径解析逻辑。

## 安装与迁移

将本仓库放到 WezTerm 默认配置目录：

```powershell
C:\Users\<你的用户名>\.config\wezterm
```

启动前建议先运行环境检测：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-env.ps1
```

导出 JSON 报告：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-env.ps1 -Json
```

这个脚本只做检测，不会安装软件，也不会修改系统。它会检查 WezTerm 配置加载、启动项、AI CLI、字体和背景图片是否就绪。PowerShell 7 是可选项，只有 Windows PowerShell 5.1 缺失时才会阻塞启动。

## 启动项

Windows 下默认启动入口始终使用系统自带的 `powershell.exe`，不会在 WezTerm 配置加载阶段探测外部进程：

```text
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -NoExit -Command ". 'scripts\pwsh-wezterm.ps1'; Start-WezTermPowerShell -ProfilePath 'scripts\pwsh-wezterm.ps1'"
```

启动脚本在运行时查找 `pwsh`。如果新机器只有 Windows PowerShell 5.1，会直接继续运行；如果安装了 PowerShell 7，则自动把当前终端交给 PowerShell 7。所有 `scripts/*.ps1` 均使用 UTF-8 BOM，以兼容 Windows PowerShell 5.1 对中文脚本的读取。

启动菜单包含：

| 启动项 | 说明 |
| --- | --- |
| 打开 Windows PowerShell | 加载 WezTerm 专用 PowerShell 环境 |
| 打开 PowerShell 7 | 检测到 `pwsh` 时启动 PowerShell 7，否则回退到 Windows PowerShell 5.1 |
| 打开命令提示符 | 使用 UTF-8 代码页启动 cmd |
| 打开 Nushell | 可选 Shell，未安装时显示提示 |
| cxy：以 YOLO 模式启动 Codex | 按原生 → pnpm → npm 查找已安装的 Codex，用第一个通过版本检查的入口运行 `--yolo` |
| gwn：创建 Git worktree 并进入目录 | 按任务分支创建 worktree，然后进入新目录 |
| ccd：启动 Claude 并跳过权限确认 | 按原生 → pnpm → npm 查找已安装的 Claude，用第一个通过版本检查的入口运行 `--dangerously-skip-permissions` |
| gay：以 YOLO 模式启动 Gemini | 调用 `gemini --approval-mode yolo` |
| agd：启动 Antigravity 并跳过权限确认 | 将 `HTTP_PROXY`/`HTTPS_PROXY` 设为 `http://127.0.0.1:7890` 后调用 `agy --dangerously-skip-permissions` |
| agu：更新 Antigravity 版本 | 临时设置本地代理 `127.0.0.1:7890` 后调用 `agy update` |
| pnu：更新 pnpm 版本 | 调用 `pnpm self-update` |
| 打开 Git Bash | 优先使用固定安装路径，不存在时自动从 PATH 查找 |

## PowerShell 辅助命令

`scripts/pwsh-wezterm.ps1` 会设置 UTF-8 环境，并加载 `scripts/cli-tools.ps1`。可用命令包括：

| 命令 | 作用 |
| --- | --- |
| `gitbash` | 从当前 PowerShell 启动 Git Bash |
| `refreshenv` | 刷新系统和用户环境变量，保留进程临时 PATH |
| `ai` | 显示 AI 工具管理帮助；`ai ls` 列出安装情况 |
| `cxy` | 按原生 → pnpm → npm 启动已安装的 Codex；退出会话后不会再启动另一份 |
| `ccd` | 按原生 → pnpm → npm 启动已安装的 Claude，跳过权限确认；退出会话后不会再启动另一份 |
| `gay` | 运行 `gemini --approval-mode yolo`，自动批准工具调用，仅在可信目录中使用 |
| `agd` | 经本地代理 `127.0.0.1:7890` 启动 Antigravity CLI 并跳过权限确认，代理仅在本次调用期间生效 |
| `agu` | 经本地代理 `127.0.0.1:7890` 更新 Antigravity CLI，代理仅在本次调用期间生效 |
| `pnu` | 更新 pnpm |
| `gwl` | 查看当前主仓库关联的 worktree |
| `gwn` | 创建 Git worktree 并进入新目录 |
| `gwr` | 删除 Git worktree，默认先确认且不强制删除未提交修改 |
| `gwp` | 执行 `git worktree prune` 并重新列出 worktree |

### 管理 AI 命令行工具

`ai` 不带参数只显示帮助，不会自动安装。支持 `claude`、`codex`、`gemini`、`omp`，多个名称可用空格分隔：

```powershell
ai ls                 # 列出已安装的工具
ai check codex        # 检查环境变量名和 PATH，不显示密钥值
ai codex gemini       # 安装并执行首次配置
ai cfg claude         # 只配置已安装的工具
ai update codex claude # 更新已安装的 Codex 和 Claude，包括检测到的各个安装来源
ai update             # 更新所有已安装且受支持的 AI 工具，不安装缺失的工具
ai rm gemini keep     # 卸载 Gemini，但保留用户数据
```

安装和更新默认通过本机代理 `http://127.0.0.1:7890`。`ai rm <工具> full` 会永久删除该工具的配置、对话、凭据和匹配的环境变量，共用密钥的其他程序也会受影响。如果准备整目录清除的数据中含有 Git 工作区，脚本会停止；如果卸载后仍检测到 Gemini 入口，也不会清除它的用户数据。只想卸载程序时请用 `keep`。

### 环境刷新与 Git worktree

本机 PowerShell 7 和 Windows PowerShell 5.1 的用户 Profile 均加载 `scripts/environment-tools.ps1` 并调用 `Update-Environment`。
迁移时，可在两种 Shell 各自的 `$PROFILE` 中加入以下内容：

```powershell
. "$env:USERPROFILE\.config\wezterm\scripts\environment-tools.ps1"
Update-Environment
```

刷新会移除本会话曾同步、后来从系统设置中删除且未被临时覆盖的变量和注册 PATH 项。
首次刷新无法区分父进程遗留的旧值与临时变量，因此保留来源未知的进程变量和路径；需要彻底刷新继承环境时，应重新启动 WezTerm。

`gwn/gwl/gwr/gwp` 默认根据当前路径解析主仓库，在主仓库或任意关联 worktree 中执行都会定位到主仓库；如果确实要从别处操作，可以显式传入 `-MainRepo`。新分支默认基于主仓库当前 HEAD，可用 `-From` 指定基点。例如：

```powershell
cd D:\work\spider-data-go-copy
gwn -Branch feature/demo
gwn -Branch feature/demo2 -From origin/main
gwn -Branch bugfix/login -Remote
gwl
gwr -WorktreePath D:\work\spider-data-go-copy-feature-demo
gwp
```

## 常用命令

使用当前配置启动 WezTerm：

```powershell
wezterm --config-file .\wezterm.lua start
```

检查配置能否加载：

```powershell
wezterm --config-file .\wezterm.lua show-keys
```

格式化 Lua 文件：

```powershell
stylua .
```

静态检查 Lua 文件：

```powershell
selene .
```

当前机器没有安装 `stylua` 时，格式化命令会失败，需要先安装对应工具。

## 快捷键

完整快捷键见 [快捷键.md](./快捷键.md)。

Git worktree 快捷指令的完整用法和工作原理见 [git-worktree-快捷指令.md](./git-worktree-快捷指令.md)。

最常用的 Windows/Linux 快捷键：

| 快捷键 | 作用 |
| --- | --- |
| `F2` | 打开命令面板 |
| `F3` | 打开启动器 |
| `Alt+t` | 新建标签页 |
| `Alt+[` / `Alt+]` | 切换上一个/下一个标签页 |
| `Alt+q` | 快速选取模式（抓取屏幕上的路径/URL/哈希） |
| `Alt+e` | 打开 emoji/符号选择器 |
| `Alt+Ctrl+/` | 垂直分屏 |
| `Alt+Ctrl+\` | 水平分屏 |
| `Alt+Ctrl+h/j/k/l` | 切换窗格 |
| `Alt+Ctrl+p` | 窗格选择模式（按数字跳转） |
| `Ctrl+Shift+R` | 重命名当前标签页 |
| `Ctrl+Shift+Space` 后按 `p` | 进入窗格调整模式 |
| `Ctrl+Shift+Space` 后按 `f` | 进入字体调整模式 |

## 右键菜单参考

如果需要在资源管理器右键菜单中添加 “Open WezTerm Here”，可以在注册表中为目录背景添加命令。命令示例：

```text
"D:\software\WezTerm\wezterm.exe" start --no-auto-connect --cwd "%V\"
```

不同机器上的 WezTerm 安装路径可能不同，请按实际路径调整。

# 快捷脚本 / Script Commands

[中文](#中文) | [English](#english) · [README](../README.md)

<a id="中文"></a>
## 中文

快捷脚本让你在启动器或全局快捷键中直接运行本机 Shell、Python、AppleScript 与 Node.js 脚本，支持单参数输入、桌面进度提示与本地运行历史。

### 创建、编辑与导入

- **新建与编辑**：在启动器输入 `scrc` 新建脚本；在「设置 › 启动器 › 快捷脚本」点击新建、编辑或双击自建脚本也会打开同一个双栏启动器表单。行末的「更多」菜单提供编辑与删除。
- **双栏表单交互**：滚动右侧表单时左侧编辑框保持固定；左栏代码超过一屏时可将指针移入编辑框单独滚动，按 `⌥Tab` 缩进代码。使用 `Tab` / `⇧Tab` 在输入框、下拉菜单、文件夹按钮和「试运行」间切换，按空格、回车或 `↑` / `↓` 展开菜单，按 `Esc` 收起菜单。
- **工作目录与试运行**：「工作目录」可直接输入路径或点击文件夹图标选择。填写「参数提示」后，右栏会显示「试跑参数」；点击「试运行」即可预览输出或错误。按 `⌘↵` 保存时不会保存试跑参数。
- **别名与快捷键**：表单与设置行共用同一个别名，全局快捷键在设置行录制。在设置中可分别配置搜索（`scr`）、新建（`scrc`）和运行历史（`scrh`）指令的别名、全局快捷键与启用状态。
- **导入外部脚本**：支持导入 Shell、Python、AppleScript 和 Node.js 脚本，导入时会自动识别 Raycast 脚本元数据中的标题、输出模式、首个参数提示与工作目录。

### 搜索与运行

在启动器输入「搜索快捷脚本」或默认别名 `scr`，可在双栏视图中筛选脚本并预览源码（左栏在名称右侧显示别名）。也可直接输入脚本名称、别名，或按全局快捷键运行。

| 操作 | 默认快捷键 |
| --- | --- |
| 运行选中脚本 | `↵` |
| 新建 / 编辑脚本 | `⌘N` / `⌘E` |
| 复制源码 | `⌘↵` |
| 打开运行历史 | `⌘H` |

- **参数与输出模式**：设置「参数提示」后，启动器会先接收一段文本作为单个参数传给脚本。运行成功后可选择显示轻提示、打开输出面板、静默完成，或将标准输出复制到剪贴板。
- **收起与进度提示**：从主搜索或 `scr` 运行后启动器立即收起（在「自动返回首页」时长内重新打开可回到刚才的列表）。脚本运行超过 180 ms 时，屏幕底部会显示不抢焦点、不拦截点击的进度提示（全局快捷键与 `asky://` 同样生效），完成或出错时原地更新。
- **报错直达历史**：脚本出错时，点击底部提示中的「查看详情」可直接打开运行历史并选中该次运行，查看参数、退出码与日志（其余区域点击透传给下方窗口）。按 `Esc` 依次清空筛选词、返回首页、收起启动器。

### 运行历史

在启动器输入 `scrh` 或在脚本列表按 `⌘H` 打开运行历史，支持按脚本名、参数、输出与错误搜索。

| 操作 | 默认快捷键 |
| --- | --- |
| 用原参数原地重跑当前版本 | `↵` 或 `⌘R` |
| 编辑对应脚本 | `⌘E` |
| 复制输出 | `⌘C` |
| 删除当前记录 | `⌃⌫` |

- 输出面板同样支持 `⌘R` 原地重跑与一键复制全文。
- 本机保留最近 200 次正式运行记录，每条输出上限 64 KiB；试运行不留记录。
- 运行历史不参与配置备份和 iCloud 同步；删除脚本后仍可查看历史，可在「更多」中清空。

### 安全与隐私

- 脚本以当前用户的系统权限运行，运行第三方脚本前请核对源码。
- 保存脚本不会执行代码；应用内 AI 每次新建、修改或运行脚本均需你明确确认，即使已开启「完全访问权限」。
- 导出配置备份时会包含脚本源码，请勿在脚本中硬编码密钥或凭据。

---

<a id="english"></a>
## English

Script Commands let you run local Shell, Python, AppleScript, and Node.js scripts directly from the launcher or a global hotkey, with single-argument prompts, non-blocking progress feedback, and local run history.

### Create, Edit & Import

- **Create and edit**: Enter `scrc` in the launcher to create a script, or create, edit, or double-click a saved script in **Settings › Launcher › Script Commands** to open the same two-column launcher form. The row's **More** menu provides **Edit** and **Delete**.
- **Two-column form navigation**: The left editor stays fixed while scrolling fields on the right; hover inside the editor to scroll long scripts independently and press `⌥Tab` to indent. Use `Tab` / `⇧Tab` to move across inputs, menus, the folder picker, and **Test Run**; press Space, Return, or `↑` / `↓` to open a menu and `Esc` to close it.
- **Working directory and test runs**: Type a working directory path or choose one with the folder button. Filling **Argument Hint** reveals **Test Argument** below it; click **Test Run** to inspect output or errors. Saving with `⌘↵` excludes the test argument.
- **Aliases and shortcuts**: The script form and Settings row share one alias, and global hotkeys are recorded in Settings. You can also customize aliases, hotkeys, or enabled states for the search (`scr`), create (`scrc`), and history (`scrh`) commands individually.
- **Import existing scripts**: Import Shell, Python, AppleScript, and Node.js files. Imports automatically recognize Raycast metadata for title, output mode, first argument placeholder, and working directory.

### Search & Run

Enter **Search Script Commands** or the default alias `scr` to filter scripts and preview source code in a two-pane view (configured aliases appear to the right of each name). You can also launch any script directly by name, alias, or global hotkey.

| Action | Default shortcut |
| --- | --- |
| Run selected script | `↵` |
| Create / edit script | `⌘N` / `⌘E` |
| Copy source code | `⌘↵` |
| Open run history | `⌘H` |

- **Arguments and output modes**: When an argument placeholder is set, the launcher prompts for text and passes it as a single argument. On success, scripts can show a brief toast, open the output panel, stay silent, or copy standard output to the clipboard.
- **Auto-dismiss and progress HUD**: Running from main search or `scr` dismisses the launcher immediately (reopening within the reset interval returns to the list). Runs exceeding 180 ms show a non-focus-stealing, click-through progress HUD at the bottom of the screen (including via global hotkeys and `asky://` links) that updates in place on completion or error.
- **Jump from error to history**: When a run fails, click **View Details** on the HUD to open run history with that run selected, showing its argument, exit code, and output (clicks elsewhere pass through). Press `Esc` to clear any filter, return to main search, and then close the launcher.

### Run History

Enter `scrh` in the launcher or press `⌘H` in the script list to search past runs by script name, argument, output, or error.

| Action | Default shortcut |
| --- | --- |
| Rerun current script in place with original argument | `↵` or `⌘R` |
| Edit script | `⌘E` |
| Copy output | `⌘C` |
| Delete record | `⌃⌫` |

- The output panel also supports `⌘R` to rerun in place and copying full output.
- Asky stores the last 200 non-test runs locally with up to 64 KiB of output per run. Test runs are not recorded.
- Run history is excluded from configuration backups and iCloud sync. Deleting a script keeps its history until cleared from **More**.

### Security & Privacy

- Scripts execute with your macOS user permissions—review source code before running third-party scripts.
- Saving never executes a script. In-app AI always requires explicit approval before creating, editing, or running a script, even when Full Access is enabled.
- Configuration backups include script source code; avoid hardcoding secrets or credentials inside scripts.

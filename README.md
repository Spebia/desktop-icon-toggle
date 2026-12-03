# 桌面图标开关插件 · Desktop Icon Toggle

> 给 Windows 桌面图标加一个「一键显示 / 隐藏」的悬浮开关。

![预览](preview.png)

Windows 10 / 11 的「显示桌面图标」只能通过桌面右键菜单操作，没有系统级快捷键。
这个小工具会在桌面上放一条可拖动的悬浮窗，**单击即可切换桌面图标的显示状态**。
用系统自带的 PowerShell + WPF 实现，**不需要安装任何第三方软件**。

## 特性

- **一键切换**：直接调用资源管理器自己的「显示桌面图标」命令，效果与桌面右键菜单一致
- **悬浮窗**：可拖动、记住位置、可调不透明度、可关闭「始终置顶」
- **托盘图标**：左键切换图标；右键菜单的「显示悬浮窗」带 ✔ 状态，可直接隐藏 / 恢复
- **全局快捷键**：`Ctrl+Alt+D`，可在菜单里关闭
- **开机自启**：登录后自动出现，随时可取消
- **状态同步**：每 1.5 秒与系统设置同步，用其它方式切换过也会自动跟上
- **绿色免安装**：纯脚本，改坏了删掉重下即可

## 环境要求

| 项目       | 要求                       |
| ---------- | -------------------------- |
| 系统       | Windows 10 / 11            |
| PowerShell | 5.1（系统自带）            |
| 权限       | 普通用户即可，不需要管理员 |
| 依赖       | 无                         |

## 快速开始

1. 下载本仓库（`Code` → `Download ZIP`），或 `git clone` 到本地。
2. 双击 **`Launch.vbs`**。
3. 桌面右下角出现悬浮条，点一下试试。

> 请用 `Launch.vbs` 启动，不要直接双击 `.ps1`：前者会隐藏控制台窗口，
> 并带上执行策略参数，避免被系统拦住。

## 使用说明

### 悬浮窗

| 操作     | 效果                     |
| -------- | ------------------------ |
| 左键单击 | 显示 / 隐藏桌面图标      |
| 按住拖动 | 移动位置（位置会被记住） |
| 右键单击 | 打开设置菜单             |
| 鼠标悬停 | 变清晰，并显示操作提示   |

状态灯：**绿色** = 图标显示中，**灰色** = 已隐藏。

### 右键菜单

- **切换桌面图标显示**（快捷键 `Ctrl+Alt+D`）
- **窗口始终置顶**：取消后悬浮窗可以被其它窗口盖住，更像「桌面摆件」
- **不透明度**：100% / 95% / 85% / 70%
- **全局快捷键**：`Ctrl+Alt+D`，被其它程序占用时会提示并自动取消
- **开机自动启动**：在「启动」文件夹创建快捷方式，登录后自动出现
- **显示悬浮窗**：带 ✔ 表示悬浮窗当前显示；点一下即可隐藏，再点一下恢复
- **退出**

> 隐藏悬浮窗后，托盘右键菜单里的「显示悬浮窗」会取消 ✔，再点一下就能恢复；
> 悬浮窗自己的右键菜单里也是同一项，两边状态同步。

### 托盘图标

- **左键**：切换桌面图标
- **右键**：显示悬浮窗（✔ = 当前显示）/ 切换桌面图标 / 退出

### 全局快捷键

默认启用 `Ctrl+Alt+D`，在任何窗口下都能切换桌面图标。
如果和别的软件冲突，在右键菜单里取消勾选「全局快捷键」即可。

## 命令行参数

| 参数           | 说明                               |
| -------------- | ---------------------------------- |
| `-ToggleOnce`  | 只切换一次然后退出，不创建窗口     |
| `-NoTray`      | 不创建托盘图标                     |
| `-StartHidden` | 启动时先隐藏悬浮窗（需要托盘可用） |

```powershell
# 正常启动（会带一个控制台窗口）
powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1

# 只切换一次，方便绑定到 PowerToys、AutoHotkey 等工具
powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1 -ToggleOnce

# 无托盘 / 启动即隐藏
powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1 -NoTray
powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1 -StartHidden
```

## 数据与配置

| 内容                                 | 位置                                                                       |
| ------------------------------------ | -------------------------------------------------------------------------- |
| 窗口位置、置顶、不透明度、快捷键开关 | `%LOCALAPPDATA%\DesktopIconToggle\config.json`                             |
| 启动失败日志                         | `%TEMP%\DesktopIconToggle-error.log`                                       |
| 开机启动快捷方式                     | `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\桌面图标开关.lnk` |

删除 `config.json` 即可恢复默认设置。

## 工作原理

Windows 的「显示桌面图标」本质上是资源管理器的一条命令（`WM_COMMAND 0x7402`）。
工具按以下顺序尝试，任何一步成功就停止：

1. **Shell 原生命令**：向桌面的 `SHELLDLL_DefView` 窗口发送 `WM_COMMAND 0x7402`，
   与桌面右键菜单执行的是同一条命令，由资源管理器自己完成切换和刷新；
2. **COM 回退**：`Shell.Application.ToggleDesktop()`；
3. **注册表回退**：写 `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\HideIcons`
   （`1` = 隐藏，`0` = 显示），再用 `SHChangeNotify` + `WM_SETTINGCHANGE` 通知外壳刷新。

当前状态从注册表 `HideIcons` 读取，每 1.5 秒同步一次，
所以即使用桌面右键菜单切换过，悬浮窗显示的状态也会自动跟上。

## 文件结构

```
DesktopIconToggle.ps1   主程序：悬浮窗、切换逻辑、托盘、快捷键、开机自启
Launch.vbs              静默启动器，避免弹出控制台窗口
preview.png             效果预览图
README.md               本说明
.gitignore              忽略日志等临时文件
```

## 常见问题

**双击后没有任何反应？**
先退出已经在运行的实例（托盘右键 → 退出）再重新启动。
仍然不行的话，用右键「使用 PowerShell 运行」`DesktopIconToggle.ps1` 查看报错，
或检查 `%TEMP%\DesktopIconToggle-error.log`。

**提示「无法加载文件，因为在此系统上禁止运行脚本」？**
`Launch.vbs` 已经带上 `-ExecutionPolicy Bypass`。如果是直接右键运行 `.ps1`，
请改用 `Launch.vbs`，或在 PowerShell 中执行
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`。

**隐藏悬浮窗后找不回来了？**
托盘图标右键 → 「显示悬浮窗」，勾选状态 ✔ 就表示它当前是否显示。

**快捷键 `Ctrl+Alt+D` 没反应？**
多半被其它软件占用。菜单里该项会自动取消勾选，关掉占用它的程序或改脚本顶部的
`$script:HotkeyMods` / `$script:HotkeyVk` 即可。

**托盘图标不见了？**
Windows 11：设置 → 个性化 → 任务栏 → 其它系统托盘图标，把「桌面图标开关」打开。

**杀毒软件提示 `Launch.vbs` 可疑？**
它只有十几行，作用是用 `wscript` 在后台启动 PowerShell，可以打开查看。
不放心的话可以删掉它，自己给 `DesktopIconToggle.ps1` 建快捷方式并把运行方式设为「最小化」。

**切换后桌面图标没变化？**
确认资源管理器运行正常；如果你用了第三方桌面 / 开始菜单工具，可能改写了相关设置，
可以先用桌面右键菜单里的「显示桌面图标」对照测试。

## 更新日志

### 1.1

- 托盘 / 窗口右键菜单的「显示悬浮窗」改为可勾选开关，✔ 表示当前显示，点击即可隐藏或恢复
- 修复上一个实例异常退出后，单实例锁被遗弃导致新实例无法启动的问题
- 托盘提示文字会随悬浮窗显示状态变化

### 1.0

- 首个版本：悬浮窗、托盘、全局快捷键、开机自启、位置记忆

## 许可

个人自用项目，未附带开源许可证。你可以自由修改自用；
如果要公开发布，建议自行补充一份 `LICENSE`（例如 MIT）。

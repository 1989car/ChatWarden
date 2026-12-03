# ChatWarden

魔兽世界（Forever / 无限）聊天过滤插件：按关键词、自动评分与黑名单过滤公共频道的骚扰消息，把被拦截的内容集中显示在专用聊天 tab，并提供游戏原生设置菜单。

## 功能

- **关键词过滤**：内置 7 条硬拦截词表（代练、代打、工作室、外挂、脚本、代售、秒团），命中即拦；支持「包含」与「整词」两种匹配模式，大小写不敏感。关键词不加分，评分完全由行为信号决定。
- **自动评分**：从重复内容、刷屏速率、垃圾联系方式、链接、无意义字符、变体内容六类信号累积分值，达到阈值后屏蔽；分值按半衰期衰减，跌破阈值自动恢复。变体内容用字符级相似度识别「同一句话换写法重复发」，只加分不直接拦截。同一玩家 15 秒内重复相同消息会在第 2 条直接拦下。
- **黑名单**：精确名或角色名（跨 realm 前缀匹配），优先于一切规则生效。
- **白名单**：精确匹配完整名，命中后该玩家在任何受检频道都不被过滤、不参与计分；右键菜单可直接加入。
- **过滤信息 tab**：被拦截的消息带时间、原因、发送者与频道写入专用聊天窗口，最多保留 200 条（可配 50–500）。
- **设置菜单**：注册在「设置 → 插件」下的折叠分类；点击 ChatWarden 即显示常规开关与滑块（滑块右侧显示当前数值），下挂关键词/评分/黑名单/白名单/过滤信息列表编辑器。
- **右键菜单**：在聊天里右键玩家名，直接加入黑名单、白名单或关键词。

## 从 0.1.0 升级

本版把关键词收敛成「命中即拦」一种形态：7 个泛商业内置词（招募、收徒、拉人、出售、带本、带刷、私聊我）从词表移除，评分不再有「关键词命中」这一路加分。

- 升级后这 7 个词不再出现在关键词列表里，也不再给发送者加分——日常的交易与组队聊天不会被误伤。
- 想恢复旧行为：把对应的词自己加进「设置 → 插件 → ChatWarden → 关键词」，默认就是命中即拦。
- 你自建的关键词行为不变，仍然是命中即拦；自动评分列表里的「+1」「-1」按钮已移除，分值只由插件算出。

## 安装

把仓库目录放到客户端的 `Interface/AddOns/ChatWarden`，确保 `ChatWarden.toc` 位于该目录根部，然后重启客户端或 `/reload`。

### link 模式（开发用，目录联接）

不想来回拷贝文件时，可以把游戏目录里的 `ChatWarden` 做成指向仓库的 **NTFS 目录联接（junction）**。文件只有一份、始终留在仓库里，改完直接 `/reload` 就能看到效果：

```powershell
$repo = 'D:\path\to\ChatWarden'   # 改成你这份仓库的实际路径

New-Item -ItemType Junction `
  -Path 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\ChatWarden' `
  -Target $repo
```

要点：

- **不需要管理员权限**：客户端的 `Interface\AddOns` 目录对 `BUILTIN\Users` 已是 FullControl，普通用户即可创建联接。若创建时报「访问被拒绝」，先确认路径拼写与目标目录是否存在。
- **只有一份文件**：联接指向仓库，仓库里的改动立即对游戏生效，不会出现两份不同步的副本。
- **改 Lua 用 `/reload` 即可**；但**新增文件或改 `ChatWarden.toc` 必须完整重启游戏**——运行中的客户端不会重新枚举插件目录，新文件不会出现在 `.toc` 的加载列表里。
- **移除联接**（保留仓库文件）：删掉联接本身即可，PowerShell 5.1 的 `Remove-Item` 与 `cmd /c rmdir` 都只删链接、不动目标目录：

  ```powershell
  Remove-Item 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\ChatWarden' -Recurse -Force
  ```

- 联接是纯文件系统功能，不需要游戏侧的安装工具，也不影响插件本身的行为。

详见 [开发与测试](docs/development.md) 的「link 模式开发流程」。

## 斜杠命令

| 命令 | 作用 |
| --- | --- |
| `/chatwarden` | 打开 ChatWarden 设置分类 |
| `/chatwarden tab` | 显示或隐藏过滤信息聊天 tab |
| `/chatwarden status` | 输出当前生效的设置与评分名单概览 |
| `/chatwarden reset scores` | 清空所有评分记录 |
| `/chatwarden test` | 跑一次关键词匹配自检并输出结果 |

命令名不是 `/cw`：国服客户端的 `/cw` 是自带的密语命令，插件若占用它，点击聊天里的玩家名就无法进入密语（详见 [开发与测试](docs/development.md)）。

## 文档

- [架构与数据流](docs/architecture.md)
- [评分算法](docs/scoring.md)
- [设置项说明](docs/settings.md)
- [开发与测试](docs/development.md)
- [游戏内手工验证清单](docs/verification-checklist.md)
- [与 Acamar 的对比](docs/comparison-acamar.md)

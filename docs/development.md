# 开发与测试

## 目录结构

```text
ChatWarden.toc      插件元数据与加载顺序
ChatWarden.lua      引导：模块装配、事件注册、斜杠命令
Core/               纯逻辑层，不依赖游戏 API
API/                适配层，唯一接触游戏 API 的地方
tests/              离线断言
docs/               文档
```

`.toc` 里的加载顺序有意义：先 `Core/`，再 `API/Locale.lua`（其余 API 文件在加载时就要取文本），然后其余 API 文件，最后 `ChatWarden.lua` 做装配。

## 本地离线测试

```bash
lua5.1 tests/run.lua
```

期望输出 `PASS: <N> 项断言全部通过`，退出码 0；失败时逐条打印 `FAIL` 并返回非 0 退出码。

测试只覆盖能脱游戏运行的部分：`Core/` 七个模块（名单条目增删在 `tests/test_listeditor.lua`），加上 `API/ChatHook.lua`（`DedupeKey` 等真机接口直接测；`EvaluateKeywords`、`ResolvePlayerVerdict`、`BuildDecision` 等纯逻辑收敛在 `ChatHook._test` 测试面上，还有一段 stub 游戏全局驱动 `Enable()` 注册回调的全路径集成）、`API/ChatPayload.lua`（`tests/test_chatpayload.lua`，离线走无 Ambiguate / 无 C_ChatInfo 的保守缺省路径）、`API/FilterLog.lua`（`tests/test_filterlog.lua`，回调分发与容错）、`API/RawLog.lua`（`tests/test_rawlog.lua`，语料缓冲、ChatHook 捕获接线与导出往返）、`API/PipelineWatchdog.lua`（`tests/test_watchdog.lua`，`Evaluate` 阈值判定与 `_tick` 状态机用显式时钟 + `ns.ChatHook` 桩驱动），以及 `API/ScoreStore.lua` 的 `GetVisibleList`。名单条目升级与旧评分迁移分别在 `tests/test_playerregistry.lua`（`UpgradeNameEntries`）与 `tests/test_storage.lua`（`MergeLegacyScores`）里测。`tests/harness.lua` 提供 `assertEqual`、`assertTrue`、`assertFalse`、`assertNil`、`assertNotNil`、`assertContains` 等断言，`H.loadModule(path)` 以 `(ADDON_NAME, ns)` 作为参数加载插件文件，`H.loadModuleWithNS(path, ns)` 可注入依赖后加载 API 层文件。

## 原始聊天语料导出

把真实聊天固化成离线测试语料的完整流程（调试功能，见 `API/RawLog.lua` 顶部注释）：

1. 游戏里打开设置面板的「记录原始聊天语料」开关（`rawLogEnabled`，默认关）。之后每条消息的原始载荷与当时的判定结果进入存档里的环形缓冲，最多 1000 条、旧的先被挤出。
2. 正常游玩攒语料，然后**登出或 `/reload`**——客户端在这一刻才把存档写入 `WTF\Account\<账号>\SavedVariables\ChatWarden.lua`。
3. 用本机 Lua 把缓冲抽成独立语料文件：

   ```bash
   lua5.1 tests/export_corpus.lua "WTF/Account/<账号>/SavedVariables/ChatWarden.lua"
   ```

   产物是 `return { ... }` 形式的记录数组（字段说明见 `API/RawLog.lua` 顶部注释）。**语料统一放在 `tests/corpus.lua`**（不带 `-o` 时的默认位置，约定：真实语料一律放 `tests/` 目录）。**语料内容是真实聊天记录（个人信息），`.gitignore` 已挡住 `corpus*.lua`，不要提交、也不要把它发给无关的人。**

4. 重放语料，看当前代码怎么判每条消息：

   ```bash
   lua5.1 tests/replay_corpus.lua tests/corpus.lua                     # 汇总 + 逐条明细打到屏幕
   lua5.1 tests/replay_corpus.lua tests/corpus.lua > after.txt         # 改规则后重跑一次，diff 两次输出
   ```

   输出每行是一条消息在「现在这段代码」下的判定（拦截 / 精简改写 / 放行与原因）加上语料里当时的判定，`与当时判定一致 N` 是天然的回归指标。重放口径：时钟走语料的 `time` 字段（重复窗口 / 最小间隔 / 评分衰减按捕获时间线重演），评分与名单从空白档开始；好友 / 公会 / 队伍豁免一律按「不豁免」处理，当时因豁免放行的消息重放后可能被拦；带 `restricted` 标记的记录（捕获时发送者不可读）重放不出受限路径，按无发送者消息跳过；捕获那次的**历史评分分值不在语料里**，重放从零开始——当时靠历史分拦截的消息重放时会放行，这类不一致是口径差异而非回归。语料没记捕获时的设置快照（命令行重放固定用存档默认档，精简现行默认开启）；对精简默认还关闭时期导出的旧语料，可用 `Replay(records, { condenseEnabled = false })` 对齐捕获侧的开关状态。

边界：机密值消息（过图聊天锁定期间）不可读，不入缓冲，机密值字段也绝不进存档；语料只覆盖插件已注册的 14 个聊天事件，且只在插件总开关开启期间捕获。`/cwz rawlog` 查看状态，`/cwz rawlog clear` 清空缓冲。导出与重放都被 `tests/test_rawlog.lua` 覆盖：导出走往返断言（构造模拟存档 → `Export` → `dofile` 载回逐字段断言），重放走合成语料断言（关键词记录复现拦截、`condenseEnabled` 对齐后改写记录复现、受限记录按无发送者跳过）。

## 静态检查

```bash
luac5.1 -p ChatWarden.lua API/*.lua Core/*.lua tests/*.lua
```

只做语法校验。计划中提到的无限工坊桥接 `mcp__wuxian__check`（检查缺失 API、误用事件、机密值误用）需要客户端环境，本机没有该工具，发布前在工坊环境补跑一次。

## 游戏内验证

逐项操作与判定标准见 [游戏内手工验证清单](verification-checklist.md)；下面只是最短的冒烟路径。

1. 把仓库目录放到客户端 `Interface/AddOns/ChatWarden`（开发时推荐用下面的 link 模式，免拷贝）。
2. 改代码后在游戏里执行 `/reload` 重载 UI。
3. 用 `/cwz status` 确认设置与评分概览，`/cwz tab` 确认过滤窗口能显示。
4. 打开「设置 → 插件 → ChatWarden」，确认父分类里就是常规内容（七个开关、四个滑块、频道开关），五个子分类（过滤信息、关键词、自动评分、黑名单、白名单）都在、两级折叠正常。
5. 重启客户端后确认 `ChatWardenDB` 仍被加载（评分与名单还在）。

## link 模式开发流程

用 NTFS 目录联接（junction）把游戏的插件目录指向仓库，让工作区与客户端读同一份文件：

```powershell
$repo = 'D:\path\to\ChatWarden'   # 改成你这份仓库的实际路径

New-Item -ItemType Junction `
  -Path 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\ChatWarden' `
  -Target $repo
```

### 建立与检查

```powershell
Get-Item 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\ChatWarden' |
  Select-Object FullName, LinkType, Target
```

`LinkType` 应为 `Junction`，`Target` 指向仓库根。联接创建不需要管理员权限（`Interface\AddOns` 对 `BUILTIN\Users` 是 FullControl）；若被工具的文件沙箱拦下，需要对该命令单独放行工作区外写入。

客户端的插件列表是在启动时枚举的，所以**首次启用联接必须完整重启游戏**，不是 `/reload`。

### 迭代节奏

| 改动 | 生效方式 |
| --- | --- |
| 改 `Core/`、`API/`、`ChatWarden.lua` 里的 Lua | `/reload` 即可 |
| 新增或删除 Lua 文件 | 完整重启游戏（还要同步改 `ChatWarden.toc`） |
| 改 `ChatWarden.toc` | 完整重启游戏 |

改 Lua 后用 `/reload` 走的是客户端的重载路径：它会重建插件命名空间并完整初始化，比单文件热载更干净。

### 热载时出现「设置变量重复注册」属正常现象

用 WoWBridge 之类的工具把插件热载进正在运行的游戏时，控制台会出现：

```
Setting variable 'CHATWARDEN_enabled' was previously registered.
...
attempt to call a nil value        -- 紧接着的连带报错
```

原因是暴雪设置面板的设置变量名在**一次 UI 会话内只能注册一次**（`Blizzard_Settings_Shared/Blizzard_SettingsPanel.lua` 里模块级的 `reservedVariables`），而热载等于把插件再执行一遍，于是第二次注册同名变量就报错，后面依赖该设置的控件拿到 `nil` 再连着报错。

这只影响热载调试循环本身：正常游戏、`/reload` 重载、插件重启都不受影响。排查时以 `/reload` 之后的实际行为为准，不要被热载的报错带偏。

### 移除

只删联接、保留仓库文件：

```powershell
Remove-Item 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\ChatWarden' -Recurse -Force
```

PowerShell 5.1 的 `Remove-Item`（含 `-Recurse`）与 `cmd /c rmdir` 都只删除链接本身，不会递归删除目标目录里的文件；删完可用 `Test-Path` 确认仓库目录仍在。

## Forever 适配注意事项

以下行为由 Forever（Interface 16001）客户端源码决定，改动相关代码前先确认。

### 过滤器在每个聊天框各调一次

`ChatFrameUtil.AddMessageEventFilter` 注册的回调会在每个聊天框的消息处理里各调用一次，同一条消息可能进回调 N 次。因此 `API/ChatHook.lua` 用 `lineID`（载荷第 11 位）作去重键，同一 `lineID` 只处理一次；键里还拼上频道身份（载荷第 9 位 `channelBaseName`），避免不同频道的同号消息被误判成重复；`lineID` 缺失或为 0 时退化为「事件 + 发送者 + 文本 + 秒」组合键。去掉这一步会让刷屏者的得分翻倍。

### 机密值

受限状态（聊天锁定，以及副本等沟通受限地图）下，载荷字段可能变成机密值，直接参与字符串操作（`tostring`、比较、取长度）会报错。暴雪的过滤器包装层只检查正文（arg1）可读就放行回调（`ChatFrameFilters.lua:115-118`），其余字段可能单独是机密值——2026-12-20 副本战斗里 `tostring(arg9)` 连报 58 次实锤。因此 `API/ChatHook.lua` 在入口保留自己的机密值前置检查（整条不可读→放行；名字不可读→受限身份路径），凡参与运算的字段——去重键里的 `lineID` 与 `channelBaseName`、频道键缓存、`ChannelContext` 里的 `zoneChannelID` 与基名、`guid`、成员 `UnitGUID` 比较、`GetPlayerInfoByGUID` 的职业键、`GetChannelInfoFromIdentifier` 返回表——都逐个过守卫，不可读按缺失处理。改写回传的参数不在此列：机密值作为值原样回传给客户端是安全的，只有读内容才报错。`C_ChatInfo.InChatMessagingLockdown()` 在锁定态也可能返回机密值，看门狗巡检对查询结果同样先过守卫。

守卫判定统一收在 `Core/SecretGuard.lua`（`CanAccess` / `CanAccessTable` / `Accessible` / `AccessibleString`），全局探针 `canaccessvalue` / `canaccesstable` 只在该文件出现：探针缺失（离线测试未打桩）按可读处理，探针抛错按不可读处理。ChatHook、ChatPayload、PipelineWatchdog 的逐字段守卫都从这里取函数；新增触碰载荷字段的代码时也用它，不要再内联 `canaccessvalue` 判断。

两处兜底诊断：① 过滤回调体按阶段推进（guards / restriction-gate / normalize / pipeline 内的 context / dedupe / capture / decide / store），体内任何报错都带阶段名重新抛出——受限状态下 `debugstack` 本身是机密（BugGrabber 只存得下「debugstack() returned secrets」），Bugsack 里「阶段名: 原错误」是唯一定位手段；② 看门狗巡检的报错带「watchdog-tick:」前缀。

暂停门（2026-12-20，用户要求的默认行为）：任一「会导致聊天载荷机密」的限制生效——聊天锁定（Chat）、沟通受限地图（Map，副本/团队本）、首领战（Encounter）、挑战模式（ChallengeMode）、PvP 对局（PvPMatch）——过滤回调在心跳记录后立即返回，整条放行、不拦不计分，`suspendedMessages` 计数在 `/cwz status` 非零时显示「副本机密暂停：已放行 N 条」。Combat 不影响聊天载荷可读性（2026-12-06 实测），不参与判定。状态聚合在 `ChatPayload.ChatRestrictionActive`（查询全部 pcall，结果不可读按受限处理=失败安全；查询设施缺失按未受限处理，离线测试由逐字段守卫兜底），由 `ADDON_RESTRICTION_STATE_CHANGED` 事件即时刷新、每秒懒刷新兜底，无轮询循环。暂停门放在心跳之后：暂停期间回调仍被调用，看门狗不会把有意暂停误判成失联；包装层整条跳过（arg1 机密）时心跳照旧冻结，锁定卡死提示逻辑不受影响。代价：副本里关键词与精简不再生效——实测副本载荷本来就几乎全部不可读（正常路径零处理），实际损失接近零。

锁定**可能卡死不解除**（2026-12-19 真机实锤：换层后锁定持续到登出，4 个多小时里回调一次都没被调用、零报错，过滤静默失效——消息照常显示，用户只会觉得「怎么没拦」）。这种失联靠 `API/PipelineWatchdog.lua` 发现：监听帧记聊天事件心跳，`ChatHook.LastInvocationAt` 记回调心跳，事件在到而回调不来持续约 2 分钟即失联，锁定中提示 `/reload`、否则自动重注册。看门狗与过滤器同开同关（`SettingsPanel.SetEnabled` 是唯一启停入口），停用插件时回调不来属正常，看门狗必须休眠。

### 队伍与团队豁免用 GUID 判定

`UnitInParty` / `UnitInRaid` 接受的是 unitToken（`"party1"`、`"raid3"`），传玩家名恒为 false。因此 `API/ChatPayload.lua` 用载荷第 12 位 `guid` 逐个比对 `UnitGUID("raid"..i)` / `UnitGUID("party"..i)` 判定队伍与团队成员。

### 玩家唯一键就是载荷第 12 位

同一个 `guid` 也是插件内部的玩家唯一键：有 GUID 用 GUID，没有（NPC、系统消息、少数战网场景）退回 `name:` + 小写完整名。载荷第 2 位 `senderName` 在跨服时带 `-Realm` 后缀，同服不带，因此「完整名」能把同名跨服的玩家区分开。

改玩家键相关代码前先读 [player-identity.md](player-identity.md)：键的形态、名单语义、旧存档迁移都在那里。名单条目是 GUID 键与名字键混排的表，键形如 `Player-1234-0000ABCD` 或 `name:张三-凤凰之神`；旧版「小写名字」键的条目无法再命中，插件启动时直接丢弃并提示一次。

### 过滤信息 tab 的三处修正

`FCF_OpenTemporaryWindow("CHAT_WARDEN_FILTERED", nil, DEFAULT_CHAT_FRAME)` 创建的是带标签的临时聊天窗，创建后必须做三件事：

1. `FCF_SetWindowName(frame, "过滤信息", true)`——第三个参数 `doNotSave` 为真，否则窗口名会被写进玩家的聊天窗口设置存档。
2. 隐藏 `frame.editBox`——否则玩家在窗口里按回车会走到 `SendChatMessage` 并失败。**不要禁用它**：点击记录里的发送者名字时，客户端会照正常聊天窗的流程激活输入框并写入密语目标（`ChatFrameUtil.ActivateChat` → `editBox:Show()`），输入框被禁用的话密语正文就打完不了。
3. 不注册任何消息组——`CHAT_WARDEN_FILTERED` 不在 `ChatTypeGroup` 里，`AddMessageGroup` 是空操作，窗口内容完全由插件写入。

关闭「启用过滤信息 tab」只是停止写入，不销毁窗口。窗口被玩家关闭后 `frame.inUse` 会变回 false，下次写入时 `FilteredTab.Ensure()` 会重新取一个临时窗（FCF 会复用已关闭的那个）并把存档里最近 `logLimit` 条记录回填进去，避免玩家看到空窗；窗口显示条数同样用 `SetMaxLines(logLimit)` 对齐存档上限。

### 设置菜单的两级折叠

父分类用 `Settings.RegisterVerticalLayoutCategory`，子分类用 `Settings.RegisterVerticalLayoutSubcategory`（原生控件）或 `Settings.RegisterCanvasLayoutSubcategory`（自建界面）。侧栏只在父分类展开时渲染子分类，这是原生行为，不需要额外代码；注册完所有子分类后再调 `Settings.RegisterAddOnCategory`，否则分类不会出现在插件列表里。

常规项（开关、滑块、频道开关）直接注册在父分类上，没有单独的「常规」子分类：父分类本身就是垂直布局，`SettingsPanel:DisplayLayout` 会把该分类布局里的 initializer 交给设置列表显示（`Blizzard_SettingsPanel.lua` 的 `DisplayLayout`）。侧栏里父分类仍是一个条目，点击它就显示这些常规项。

滑块右侧的数值靠原生 formatter：`Settings.CreateSliderOptions` 得到的 options 上调 `SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, fn)`（`Label` 枚举顺序是 Left/Right/Top/Min/Max，Right 取值 2）。不设 formatter 时 `MinimalSliderWithSteppersMixin:FormatValue` 直接返回，滑块右侧什么都不显示。设置值被外部改动（「恢复默认值」）时不会触发滑块的 `OnValueChanged`，所以还要给 initializer 的 data 打上 `reinitializeOnValueChanged = true`。

### 右键菜单

聊天里右键玩家名，暴雪会走 `FriendsFrame_ShowDropdown` → `UnitPopup_OpenMenu("FRIEND"/"FRIEND_OFFLINE", contextData)`，菜单根描述符的 tag 是 `MENU_UNIT_FRIEND` / `MENU_UNIT_FRIEND_OFFLINE`（`UnitPopupShared.lua` 里 `SetTag("MENU_UNIT_"..which, contextData)`）。因此插件用 `Menu.ModifyMenu(tag, callback)` 往这套菜单里追加条目，回调签名是 `(ownerRegion, rootDescription, contextData)`，玩家名取自 `contextData.name`（可能带 `-Realm`）。`Menu.ModifyMenu` 对已生成与后续生成的同 tag 菜单都生效，不需要自己弹菜单。

不要再用 `EventRegistry:RegisterCallback("ChatFrame.OnHyperlinkClick", ...)` 自建菜单：`Menu.ModifyMenu` 只能改已有的 tag，为聊天消息新建菜单会与暴雪玩家菜单同时弹出、互相干扰。

### 自定义 chatType 的 ChatTypeInfo

任何 `FCF_OpenTemporaryWindow` 调用之前，`API/FilteredTab.lua` 必须在文件加载时补登记 `ChatTypeInfo["CHAT_WARDEN_FILTERED"]`（含 `r`/`g`/`b`）。`FCF_SetTemporaryWindowType` 会无条件读 `ChatTypeInfo[chatType].r/g/b` 给标签上色，缺这条会在创建窗口时直接报错。

### 斜杠命令不能与客户端自带命令同名

客户端把每个 `SLASH_*` 别名同时写进两张表（`Blizzard_ChatFrameBase/Shared/ChatFrameUtil.lua` 的 `ImportListToHash`）：`hash_SlashCmdList`（命令 → 处理函数）和 `hash_ChatTypeInfoList`（命令 → 聊天类型）。两张表由所有插件共用，后写入的覆盖先写入的。

国服客户端的密语命令就是 `/cw`（`SLASH_WHISPER1`）。插件若也注册 `/cw`，`hash_ChatTypeInfoList["/CW"]` 会从 `WHISPER` 变成插件自己的键：点击聊天里的玩家名时，客户端走 `ChatFrameUtil.SendTellWithMessage` 把 `/cw 名字` 送进输入框（`ChatFrameEditBox.lua` 的 `ParseText` → `HandleChatType` → `ProcessChatType`），拿到的聊天类型不存在就直接返回，密语模式进不去，只在输入框里留下一行字。

因此 `ChatWarden.lua` 在文件开头先扫一遍 `_G` 里所有 `SLASH_*` 全局，挑一个没被占用的命令名（候选顺序 `/cwz` → `/cwarden` → `/chatwarden`，正常生效 `/cwz`），注册时只写 `SLASH_CHATWARDEN1` 与 `SlashCmdList["CHATWARDEN"]`。改名时要同步 `API/Locale.lua` 的用法提示、`README.md` 与 `docs/` 里的命令表。

运行时改 `hash_ChatTypeInfoList` 修不好这个问题：输入框每次解析命令前都会重新调用 `ChatFrameUtil.ImportAllListsToHash()`，覆盖会被重建。

### 目标客户端

`.toc` 写 `## Interface: 16001`。接口号的数值大小不代表 API 家族，不要套用正式服（Retail）的接口号做版本判断；版本检测以运行时 `select(4, GetBuildInfo())` 的第四返回值为准，发布前与客户端实际值核对。

## 改动的检查清单

- 新增或修改 `Core/` 逻辑：先补 `tests/` 断言，跑通 `lua5.1 tests/run.lua`。
- 新增界面文本：只加到 `API/Locale.lua`。
- 新增 API 文件：同时更新 `ChatWarden.toc` 的加载顺序。
- 修改分层边界：`Core/` 里不得出现 `CreateFrame`、`GetTime`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry` 等游戏标识符。
- 改玩家身份、名单或评分记录的键：先确认 `Core/PlayerRegistry.lua` 的键生成、`Core/Blacklist.lua` 的精确命中语义，以及旧存档的迁移路径（见 [player-identity.md](player-identity.md)）。

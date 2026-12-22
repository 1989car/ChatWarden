# 架构与数据流

## 分层

插件分两层：`Core/` 是纯逻辑层，不调用任何游戏 API，时间戳一律由调用方传入，因此可以用本地 Lua 5.1 离线跑断言；`API/` 是适配层，唯一接触游戏 API 的地方，负责把聊天事件翻译成 Core 的输入，再把判定结果变成游戏里的动作。

```text
ChatWarden.toc      元数据、加载顺序、SavedVariables
ChatWarden.lua      引导：模块装配、事件注册、斜杠命令
Core/               纯逻辑层（无游戏 API，可离线测试）
API/                适配层（唯一接触游戏 API 的地方）
tests/              离线断言
```

## 文件职责

| 文件 | 职责 |
| --- | --- |
| `Core/SecretGuard.lua` | 机密值守卫：把「受限状态下载荷值可能是机密值」的平台不变量收敛成四个函数——`CanAccess`（值守卫，探针缺失按可读处理、探针抛错按不可读处理）、`CanAccessTable`（表守卫）、`Accessible`（可访问返回原值否则 nil）、`AccessibleString`（可访问非空字符串）。ChatHook / ChatPayload / PipelineWatchdog 的逐字段守卫都从这里取，全局探针 `canaccessvalue` / `canaccesstable` 只在本文件出现 |
| `Core/Storage.lua` | 存档结构、默认值、读盘补全、幂等归一化（`NormalizeKeywords` 折旧数组形态关键词、`NormalizeKeywordActions` 收敛旧动作模型）、`removedBuiltin` 记录与版本号（`CURRENT_VERSION = 4`）；`GetDB()` 保证存档存在，是引导之后所有读写方的取库入口；`ActiveDB()` = GetDB + EnsureDefaults，**仅限引导期**（ADDON_LOADED）调用，负责一次性补默认与迁移归一化；`keywordsVersion` 只在词表内容真的被改动（迁移/内置词注入/SetKeyword/RemoveKeyword）时递增；词表写入统一走 `SetKeyword` / `RemoveKeyword`（内置词删除记入 removedBuiltin、版本号自动递增） |
| `Core/KeywordFilter.lua` | 关键词匹配（包含 / 整词，大小写不敏感） |
| `Core/ScoreEngine.lua` | 五类评分信号、递减加分、半衰期衰减、阈值判定、文本归一化、字符级相似度 |
| `Core/HalfLife.lua` | 半衰期档位（96 档非均匀：分钟/小时/天）与档位号↔分钟数双向映射、人话格式化 `Format(minutes, locale)`（格式串由调用方注入，Core 不依赖 Locale）。设置面板滑块与 `/cwz status` 共用，UI 不再持有评分域概念 |
| `Core/Behavior.lua` | 会话级行为状态：同玩家最小间隔、节奏采样、整段重复文本精简（纯内存，不落存档） |
| `Core/Policy.lua` | 频道分类与豁免判定 |
| `Core/Blacklist.lua` | 玩家名单查询（按玩家唯一键精确命中：GUID 键或名字键；不含跨 realm 通配） |
| `Core/PlayerRegistry.lua` | 玩家身份登记表：唯一键生成（GUID 优先，缺 GUID 时用 `name:` + 小写全名）、名字反查、历史别名、旧名单条目清理 |
| `Core/ListEditor.lua` | 名单条目的增删构造：设置面板、右键菜单、评分一键拉黑三处写入方共用一套条目结构（`{name, fullName, guid, addedAt}`）与身份解析（GUID 优先 → 完整名反查 → 名字键兜底） |
| `API/Locale.lua` | 全部界面文本（简体中文） |
| `API/ChatPayload.lua` | 聊天载荷适配：机密值保护（`AccessibleGuid`）、发送者规范化（`NormalizeSender`）、好友 / 公会 / 队伍豁免查询、频道上下文判定——ChatHook 里所有触碰游戏 API 与载荷机密值的代码都在这里 |
| `API/FilterLog.lua` | 过滤日志总线：判定回调注册（`OnDecision`）与一对多分发（`Notify`），单个监听者出错只打印不影响其余 |
| `API/RawLog.lua` | 原始聊天语料缓冲（调试，`rawLogEnabled` 默认关）：`Begin` 把载荷快照写入存档环形缓冲 `rawLog`（容量 5000，旧的先挤出），`Complete` 补记判定结果；随 SavedVariables 落盘，由 `tests/export_corpus.lua` 导出成离线测试语料、`tests/replay_corpus.lua` 重放回过滤管线做判定级回归 |
| `API/ChatHook.lua` | 过滤器注册/注销、去重环、统一判定管线（`runPipeline`：频道判定 → 去重 → 语料捕获 → 判定 → 记账/重放，正常身份与受限身份两条路径共用同一骨架、只有判定一步不同——受限身份走 `decideRestricted`，只做文本级关键词与精简）、改写与多聊天框重放；`Reset()` 一次性清空本模块全部记忆化缓存（频道键、评分引擎、机密限制门、心跳），`Disable` 内部调用，启停循环从干净状态开始；纯逻辑函数收敛在 `ChatHook._test` 测试面，真机导出面只留运行期接口（`Enable`/`Disable`/`Reset`/`Now`/`DedupeKey`/`PruneRecentMessages`/`SecretStats`） |
| `API/ScoreStore.lua` | 评分记录周期清理、登出写盘、可见列表排序 |
| `API/FilteredTab.lua` | 过滤信息聊天 tab 的创建、写入、清空、显隐 |
| `API/ContextMenu.lua` | 向暴雪玩家菜单（`MENU_UNIT_FRIEND`）追加条目 |
| `API/SettingsPanel.lua` | 设置分类（常规项挂在父分类上）、五个子分类与四个列表编辑器（关键词 / 自动评分 / 黑名单 / 白名单） |
| `API/Lifecycle.lua` | 启停协调唯一入口 `SetRunning(bool)`：写 `settings.enabled`、启停 `ChatHook` 与 `PipelineWatchdog`（同开同关）、刷新小地图图标色。设置面板复选框、小地图左键与引导期三条路径都走它，触发方只负责决定开关值 |

`Core/` 中不得出现 `CreateFrame`、`GetTime`、`time(`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry` 等游戏标识符，也不使用 `os.time`、`io`、`require`。

## 消息处理流程

`API/ChatHook.lua` 的 `onChatEvent` 是唯一入口，顺序如下：

```text
聊天事件 CHAT_MSG_*
   │
   ├─ 副本机密暂停门（受限状态整条放行不计数入判定，ChatPayload.ChatRestrictionActive
   │   聚合聊天锁定 / 沟通受限地图 / 首领战 / 挑战模式 / PvP 对局五类限制，
   │   事件刷新 + 每秒懒刷新）→ 放行并累计 suspendedMessages
   ├─ 存档字段缺失（settings / scores 非表）？ → 放行
   ├─ 总开关关闭？ ─────────────────────────→ 放行
   ├─ canaccessvalue 检查失败（整条载荷不可读）？ → 放行（正文可读而名字不可读走受限身份路径，
   │   两条路径汇入同一套 runPipeline：频道判定 → 去重 → 语料捕获 → 判定 → 记账/重放）
   ├─ 后续载荷字段逐个过 SecretGuard（Core/SecretGuard.lua 统一封装 canaccessvalue /
   │   canaccesstable：lineID / 频道基名 / zoneChannelID 不可读按缺失处理，
   │   副本等沟通受限地图上字段可能单独是机密值，2026-12-20 修复点）
   ├─ ChatPayload.NormalizeSender（载荷第 12 位 GUID → 玩家唯一键 pid；缺 GUID 时退回名字键）
   ├─ 登记玩家（GUID / 完整名 / 短名写入 Core/PlayerRegistry 的登记表）
   ├─ 去重（lineID 优先）───────────────────→ 重复则放行
   ├─ 语料捕获（调试开关 rawLogEnabled 开启时：先记原始载荷快照，
   │   判定完成后补记拦截 / 精简改写 / 放行；关闭时整条路径零写入）
   ├─ Policy.Classify → 频道类别
   │
   ├─ resolvePlayerVerdict
   │     ├─ 黑名单命中 → 拦截（不看频道开关与豁免）
   │     └─ 白名单命中 → 放行（只认同一个玩家，不跨 realm、不跨改名）
   ├─ Policy.ShouldInspect → 不管辖则放行
   ├─ 节奏采样（Behavior.Sample，按玩家 + 频道分桶）→ 命中稳定节奏则给本条加周期分
   ├─ 短窗口重复（10 秒内同文本）→ 命中则拦截，原因「重复消息」（仍继续算分）
   ├─ 关键词：命中即拦（整词 / 包含两种匹配），不再折算分值
   ├─ 同玩家最小间隔：距上次放行不足 N 秒 → 拦截，原因「间隔过短」
   └─ ScoreEngine.Evaluate → 分值 ≥ 阈值：拦截
         │
         ├─ FilterLog.Notify(decision)
         │     ├─ ScoreStore：记录显示名与最后一条消息
         │     └─ FilteredTab：写入聊天 tab 与存档 filteredLog
         │
         └─ 返回 true，该聊天框不显示这条消息

   放行时：刷新该玩家的「上次放行时间」（间隔计时起点）；
          开启「精简重复内容」且频道可精简时，把整段重复的文本压成一行摘要，
          按框架契约回传 14 个参数（改写后的文本 + arg2..arg14，数量必须一致）。
```

黑名单必须先于豁免判定：否则被豁免的玩家会逃过黑名单。返回 `true` 是 `ChatFrameUtil.AddMessageEventFilter` 约定的「不显示」语义。

关键词命中**不短路评分**：即使关键词已经决定拦截，`ScoreEngine.Evaluate` 仍会执行，行为信号照常累积。用户删除某个词后，该玩家的历史分值仍然有效。短窗口重复同理：命中后只把拦截原因提到最高优先级，评分照常累加。

变体内容信号同样只影响评分，不改变拦截原因的优先级：`Core/ScoreEngine.lua` 在计算「重复内容」时顺带比较该玩家最近 3 条文本，命中相似度阈值就加一条 `variantContent` 信号——它不产生任何拦截原因，最终是否拦截仍由累计分值与阈值决定。

行为规则由 `Core/Behavior.lua` 提供：节奏采样、同玩家最小间隔、整段重复文本精简。它的状态**只存在于内存**，客户端重启即清空，不写进存档；写进存档的只有两个设置项本身（`minIntervalSamePlayer`、`condenseEnabled`）。采样按「玩家 + 频道」分桶，间隔按玩家计时，被拦下的消息**不刷新**间隔计时——持续刷屏的人必须真的等一会儿才能继续发出去。精简只作用于公共频道与喊话，密语与私密频道不参与：队友的话有实际语义，压缩掉会让人误读。精简的准入门槛很低（整段重复且至少 12 个字符、重复单元最长 48 个字符），真正的收益判断在改写时做——压缩后不比原文短就不改写；末组不完整但与重复单元前缀一致时按多出一组并入次数，避免摘要末尾原样多出一份重复文本。追踪的条目有上限（玩家 256、样本分组 1024），超限后淘汰最久没有活动的那些条目，避免长时间挂机后内存无限增长。

玩家身份由 `Core/PlayerRegistry.lua` 统一管理：内部键是 GUID（拿不到时退回 `name:` + 小写全名），前台一律显示完整名。名单只做精确身份命中，不再跨 realm 通配；改名后仍能命中，靠的是 GUID 键而不是名字。详见 [player-identity.md](player-identity.md)。

## 模块装配

`ChatWarden.lua` 在 `ADDON_LOADED` 后按序执行：

1. `Storage.GetDB()` + `EnsureDefaults()`——读盘并补齐缺失字段。
2. `PlayerRegistry.NormalizeIdentity(db)`——清理旧版按名字存的名单条目（键形态已过时，留着永远匹配不上），有条目被清理时在聊天框提示一次。
3. `ScoreStore.Start()`——启动 60 秒定时清理，并注册登出写盘。
4. `FilterLog.OnDecision(...)`——把拦截记录接到过滤 tab。
5. `SettingsPanel.Register()`、`ContextMenu.Register()`——注册界面。
6. 设置项 `enabled` 为真时 `ChatHook.Enable()`。

`Core/` 各模块在文件末尾把自身挂到插件私有表 `ns`，`ChatWarden.lua` 里另有 `or {}` 兜底，避免缺文件时引导崩溃。

## 扩展方式

| 目标 | 改动点 |
| --- | --- |
| 新增评分信号 | `Core/ScoreEngine.lua` 的 `Evaluate` 里 `addSignal`，同时把信号名加进 `SIGNAL_KINDS` 与 `API/Locale.lua` 的 `SIGNAL_NAMES`，并补 `tests/test_scoreengine.lua` 断言 |
| 新增关键词匹配类型 | `Core/KeywordFilter.lua` 的匹配判定（`isWholeWord`）、`Core/Storage.lua` 的词条默认 `type`、`API/ChatHook.lua` 的 `evaluateKeywords`、`API/SettingsPanel.lua` 的词条渲染（右侧显示「匹配模式 · 拦截」）、`API/Locale.lua` 的 `ACTION_BLOCK`，并补 `tests/test_keywordfilter.lua` 断言 |
| 新增频道类别 | `Core/Policy.lua` 的 `CHANNEL_KINDS` 与 `Classify`，`API/ChatHook.lua` 的 `FILTER_EVENTS`，`Core/Storage.lua` 的 `DEFAULT_CHANNEL_FLAGS`，`API/SettingsPanel.lua` 的频道开关 |
| 新增设置项 | `Core/Storage.lua` 的 `DEFAULT_SETTINGS` + `API/SettingsPanel.lua` 的 `registerToggle`/`registerSlider` |
| 新增行为规则 | `Core/Behavior.lua` 新增纯函数 + `API/ChatHook.lua` 的判定链接入 + `API/Locale.lua` 的文案 + `tests/test_behavior.lua` 断言 |
| 新增玩家身份来源 | `Core/PlayerRegistry.lua` 的键生成与登记 + `API/ChatPayload.lua` 取 GUID / 规范化发送者的地方 + `API/Locale.lua` 的文案 + `tests/test_playerregistry.lua` 断言 |
| 新增界面文本 | 只加到 `API/Locale.lua`，不在其它文件里硬编码中文 |

# 与 Acamar 的对比

本文把 ChatWarden 与第三方插件 Acamar 放在同一组维度上逐项比较，回答两个问题：ChatWarden 相对成熟插件还缺什么、Acamar 有哪些能力值得借鉴。

对比对象是本地参考副本 `acamar/`（作者 Acamar@DaggerRidge，目标客户端 Classic Era，Interface 11304）。该目录已被 `.gitignore` 忽略，不随本仓库分发；本文所有行号引用都指向该副本的 commit `8274616`（2021-06-22）。ChatWarden 侧的引用指向本仓库当前 `main`（commit `f832543`）。

## 结论摘要

ChatWarden 在功能覆盖、单条消息性能、架构可测性与工程质量四个维度占优；Acamar 是统计分析型插件，独有「消息精简改写、周期采样识别、可视化主界面」三项 ChatWarden 尚未具备的能力。

一句话区分两者定位：Acamar 回答「这个玩家像不像刷屏的」，ChatWarden 回答「这条消息要不要拦」。

## 对比口径

两侧目标客户端不同（ChatWarden → Forever / Interface 16001；Acamar → Classic Era / Interface 11304），因此本文不比较界面观感，只比较**判定逻辑、数据结构与运行开销**。

规模基线：

| | ChatWarden | Acamar |
| --- | --- | --- |
| 首方代码 | 2623 行（`Core/` 1081 + `API/` 1386 + 引导 156） | 5815 行（`Modules/FilterProcessor.lua` 单文件占 2444，42%） |
| 第三方依赖 | 无 | Ace3 系列 + LibDBIcon + LibParse + LibSharedMedia（55 个 `.lua`，18433 行；另 23 个 `.xml` 清单） |
| 自动化测试 | 319 项断言，9 个测试文件，Lua 5.1 与 5.4 双版本通过 | 内置测试已损坏，无法运行（见下文） |
| 提交历史 | 67 commits | 53 commits，2020-05-21 至 2021-06-22 后停更 |

性能数据来自离线基准，方法与偏差方向见「性能对比」一节。

## 功能覆盖

| 能力 | ChatWarden | Acamar |
| --- | --- | --- |
| 钩子 API | `ChatFrameUtil.AddMessageEventFilter`（`API/ChatHook.lua:374`） | `ChatFrame_AddMessageEventFilter`（`Modules/Message.lua:439`，旧接口） |
| 覆盖频道 | 14 个事件，含 `CHAT_MSG_INSTANCE_CHAT`、`CHAT_MSG_OFFICER`、`CHAT_MSG_RAID_LEADER`、`CHAT_MSG_COMMUNITIES_CHANNEL`（`API/ChatHook.lua:16-31`） | 4 档预设集合，每档最多 8 个事件（`Modules/Message.lua:21-59`）；从不覆盖实例聊天、官员频道、团长频道 |
| 频道粒度 | 每个频道独立开关 | 只能整体切 4 档，无法单独配置某个频道 |
| 关键词系统 | 有：内置 7 条 + 用户可编辑，含「包含 / 整词」两种模式与 UTF-8 中文词边界 | **完全没有**，全仓库无关键词相关代码 |
| 硬性重复规则 | 同一玩家 10 秒内同文本，第 2 条直接拦（`API/ChatHook.lua:383-423`） | 依赖画像统计，没有固定时间窗的硬规则 |
| 评分信号 | 5 类：重复内容、变体内容、刷屏速率、链接、周期刷屏（`Core/ScoreEngine.lua`） | 6 张查表信号：bot、小时速率、总速率、链接、图标、相似刷屏（`Modules/FilterProcessor.lua:1272-1558`） |
| 分数衰减 | 半衰期衰减，默认 30 分钟，可配 1 分钟–14 天（`Core/ScoreEngine.lua:254-274`） | 靠 `feature_score_keep_time` 的分值保留期做迟滞（`Modules/FilterProcessor.lua:1248-1269`） |
| 好友豁免 | 好友 + 公会成员 + 队伍 / 团队全员自动豁免（`API/ChatHook.lua:88-102`） | 仅好友（`IsFriend`），公会与团队成员不豁免 |
| 黑名单 / 白名单 | 两者都只认同一个玩家：GUID 优先，拿不到 GUID 时退回「小写完整名」，不跨 realm、不跨改名 | 有；`AcamarAPIHelper.IsBlock` 收 GUID、`IsBL` 收短名，两者键空间不一致 |
| 最小间隔限制 | 无 | 有：同玩家 / 同消息最小间隔（`Modules/FilterProcessor.lua:823-860`），默认关闭 |
| 周期采样识别 | 无 | 有：识别固定周期刷屏（`Modules/FilterProcessor.lua:1039-1072`） |
| 消息精简 / 改写 | 不改写原消息 | 有：`remove_dups_fast` 去重后加 `[RW] ` 前缀（`Modules/Message.lua:75`） |
| 过滤信息 tab | 有，带时间 / 原因 / 发送者 / 频道与四色原因标注 | 无独立 tab，在主界面列表里看 |
| 主界面 | 暴雪原生设置面板（6 分类）+ 过滤 tab + 好友右键菜单 | 自绘 `AcamarFrame` + 小地图按钮 + 6 分组配置 |
| 对外公共 API | 无 | `AcamarAPIHelper`：`IsBlock` / `IsBL` / `SpamScore`（`Modules/AcamarAPI.lua:9-26`） |

频道覆盖上有一处反向差异：`CHAT_MSG_EMOTE` 与 `CHAT_MSG_TEXT_EMOTE` 在 Acamar 的频道集合里（`Modules/Message.lua:23-59`），但不在 ChatWarden 的 `FILTER_EVENTS` 里（`API/ChatHook.lua:16-31`）。表情频道目前只有 Acamar 会检查，ChatWarden 是缺口。

## 判定链路

ChatWarden 的链路是「逐条消息、确定性、可解释」，命中即返回 `true` 不显示：

```text
聊天事件 CHAT_MSG_*
   │
   ├─ 存档字段异常 / 总开关关闭 / 聊天被锁 → 放行
   ├─ 发送者规范化 + 事件级去重（200 条环形缓存）
   │
   ├─ 黑名单命中 ────────────────────────→ 拦截（优先于一切）
   ├─ 白名单命中 ────────────────────────→ 放行
   ├─ Policy.ShouldInspect（私密频道 / 豁免对象）→ 放行
   │
   ├─ 10 秒内同文本重复 ────────────────→ 拦截（仍继续计分）
   ├─ 关键词命中 ─────────────────────────→ 拦截（仍继续计分）
   └─ ScoreEngine.Evaluate → 分值 ≥ 阈值 → 拦截
```

Acamar 的链路是「先画像、后判定」，且画像与判定跨消息、跨时间窗：

```text
聊天事件 CHAT_MSG_*
   │
   ├─ msgdata 建表（from / guid / 频道 / 文本 / receive_time）
   ├─ 系统消息 / 怪物 / GM / 邀请 → 放行
   ├─ 黑名单命中 ────────────────────────→ 拦截
   ├─ IsFriend → 放行
   ├─ 白名单命中 ────────────────────────→ 放行
   ├─ line_id 与上一条相同 → 走重复分支
   └─ OnNewMessage
        ├─ PreLearning：小时 / 天 / 5 天惩罚窗口门控
        ├─ LearnMessage：按 (频道号 + 文本哈希) 记入画像
        ├─ GetMsgSpec：算 4 类特征（长度 / 异常字符 / 无意义字符 / 图标 / 链接）
        ├─ Sampling：检测固定周期
        └─ 消息精简：remove_dups_fast 去重，输出加 [RW] 前缀
```

两条链路的结构差异直接解释了性能差异：Acamar 每条消息都要抽特征、写画像、查哈希表；ChatWarden 每条消息只做关键词匹配加一次有限候选的相似度比较，并把「重复」「频率」抽成不依赖画像的硬规则。

## 性能对比

单条消息处理耗时，Lua 5.1 标准解释器离线实测，单位微秒：

| 场景 | ChatWarden | Acamar | 倍数 |
| --- | --- | --- | --- |
| 完整事件回调（重复文本） | 68.7 | 528.6 | 7.7× |
| 完整事件回调（文本变化） | 253.9 | 712.9 | 2.8× |
| 判定核心 | 31.2 – 236.8 | 480.5 – 514.3 | — |
| 特征分析 | 无独立特征层 | 435.5（占单条约 85%） | — |
| 消息精简 | 不做 | 169.0 | — |

成本来源拆解：

| 成本来源 | ChatWarden | Acamar |
| --- | --- | --- |
| 好友 / 成员查询 | O(1) API 调用，不遍历列表 | 每条消息遍历整个好友列表（150 人约 22 µs） |
| 定时任务 | 1 个 ticker（60 秒刷盘，`API/ScoreStore.lua:107`） | 2 个：分析 pass 每 300 秒（`Modules/Options.lua:81-83`）、压缩库每 500 秒 |
| 分析 pass 的执行位置 | 不适用 | `C_Timer.NewTimer` 回调，跑在主线程（`Modules/FilterProcessor.lua:1562`）；`Modules/FilterProcessor.lua:686` 注释称「threaded process to avoid blocking current thread」与实现不符 |
| 每条消息分配 | 约 25–35 次短命分配 | 2 次 Unicode 全量解码 + 哈希表写入 |
| 最坏复杂度 | 固定 3 条候选 × 字符级 Levenshtein | `remove_dups_tbl_fast` 三重嵌套循环（`Modules/FilterProcessor.lua:2168`），最坏 O(n³) 次字符比较 |

### 基准方法

- 解释器：系统 Lua 5.1，直接 `loadfile` 双方真实源码运行，不做改写。
- Acamar 侧需要 mock 的部分：`LibStub`（`AceLocale-3.0` / `AceGUI-3.0` / `AceDB-3.0` 等）、`C_Timer`、`time` / `date`、`UnitGUID`、`GetPlayerInfoByGUID`、好友列表 API。Acamar 的 `FilterProcessor` 强依赖 `Message.lua` 留下的全局 `msgdata`，基准中须先注入该全局才能调用其入口。
- 每项测量独立进程，测时关闭 GC，各取 20000 次样。
- ChatWarden 侧时钟按每条消息 +1 秒推进，贴近真实消息间隔；否则 10 秒重复窗口不裁剪，重复检测会退化成 O(n²)，测出来的数字没有意义。

### 偏差方向

基准**不含**真实客户端的 C API 边界开销、真实好友与公会查询开销、真实字符串与 Unicode 解码开销。这些成本全部偏向 Acamar（它每条消息要解码两遍 Unicode、要遍历好友列表），因此真实环境下的差距只会比表中更大。

同时，Acamar 每 300 秒一次的全量分析 pass 不在单条消息路径上，未计入上表；它对挂机场景的影响需要单独评估。

## 架构与工程质量

| 维度 | ChatWarden | Acamar |
| --- | --- | --- |
| 分层 | `Core/` 零游戏 API → `API/` 承载全部 WoW API，严格单向依赖 | 6 个 AceAddon 模块，靠约 25 个文件级全局变量充当总线 |
| 依赖注入 | 插件私有表 `ns` 注入 `Core/`，不写全局 | `msgdata`（`Modules/Message.lua:283`）、`hashstr`、`prelearning_user`、`new_spammer_counter` 等全局量 |
| 全局污染 | 仅 2 个（`SLASH_CHARTWARDEN1`、`SlashCmdList`） | 25+ 文件级全局，外加运行期新建的全局 Frame |
| 内部可测性 | `Core/` 5 个模块全部离线覆盖 | `FilterProcessor` 依赖全局 `msgdata`，无法独立调用，只能靠 `Message.lua` 偶然喂数据 |
| 状态管理 | 显式 db + 纯函数返回 decision，判定链可预测 | 隐式全局状态机，多模块互相读写 |
| 存档迁移 | 幂等归一化函数，不依赖版本号门控（`Core/Storage.lua:97`） | 单一版本号门控 |
| 调试开关 | 无硬编码调试开关 | `Modules/Acamar.lua:40` 硬编码 `addon.isDebug = true` |
| 死代码与死依赖 | 无 | `LibParse` 进 `.toc` 但零调用；`AceComm-3.0` 与 `ChatThrottleLib` 未进 `.toc`，从不加载；`LibSharedMedia-3.0` 已加载但无 `Register` / `Fetch`；`Media/chat-bubble.blp` 等素材从未被引用——聊天气泡替换功能实际未实现 |

## Acamar 已确认的缺陷

以下每条都已在源码中定位到具体行并复核成因。

| 位置 | 缺陷 | 影响 |
| --- | --- | --- |
| `Modules/FilterProcessor.lua:1621` | `msgcounter` 在删除消息**之前**自增，判断 `msgcounter == 0` 恒为假 | `plist` 中的玩家节点永不回收，长期挂机内存无界增长 |
| `Modules/FilterProcessor.lua:771` | `pdata.daywindow = daywindow` 右侧的 `daywindow` 是未定义的全局（文件中 `daywindow` 只作为表字段出现于 `:52`、`:725`），实际读到 `nil`；对照 `:764` 的小时分支正确使用了 `hournumber` | 跨天后 `pdata.daywindow` 被写成 `nil`，`pdata.daywindow == daynumber` 恒为假，`dailycount` 每次被重置为 1，`daily_learning_threshold`（默认 30，`Modules/Options.lua:103`）再也无法触发，每日学习规则永久失效 |
| `Modules/FilterProcessor.lua:1465` | 图标信号查表误用 `pfeature.links`，应为 `pfeature.icons` | 图标类 spam 信号判定错误 |
| `Modules/FilterProcessor.lua:823`、`:879` | `CalcLimitationTriggerInMem` 与 `UpdateLimitationTriggerInMem` 无参数却读全局 `msgdata` | 函数无法独立调用，只能靠 `Message.lua` 偶然喂数据 |
| `Modules/FilterProcessor.lua:576` | `UpdateFilterScore(key)` 忽略入参，直接读 `addon.db.global.filtering_level` | 传入的阈值被静默丢弃 |
| `Modules/Message.lua:143` | 每次打开右键菜单都 `CreateFrame("Frame", "TopicMenuFrame", ...)` | 反复开关菜单泄漏全局 Frame 对象 |
| `Modules/Options.lua:512` | `OP_ADDDEL_IDX` 分支为空操作 | 按索引增删名单不生效 |
| `Modules/Options.lua:140` | 猴补丁 `C_FriendList.AddIgnore` 时只回传 `arg[1]` | 原函数的多余参数被丢弃 |
| `Widgets/AcamarEntry.lua:167` | `SetColor` 只设了默认值，真正生效的 `SetVertexColor` 一行被注释掉 | 条目颜色不随状态变化 |
| `Modules/Acamar.lua:40` | 硬编码 `addon.isDebug = true` | 调试日志直接打进玩家聊天框 |
| `Modules/FilterProcessor.lua`（`pfeatures` 表） | 只写不删，无任何淘汰策略 | 特征库随时间单调增长 |
| `Modules/FilterProcessor.lua:2236-2444` | 内置测试硬编码开发者路径 `/Users/acamar/Downloads/tmp/Acamar.lua`，并调用不存在的 `remove_char_repeats` | 唯一的测试无法运行，等于没有测试 |

`Modules/FilterProcessor.lua` 另有 `hournumber` / `daynumber` / `penaltynumber` 三个全局赋值（`:709-711`），属于同类风格问题，但当前未直接造成错误行为。

## ChatWarden 自身的欠债

对比中同时暴露了 ChatWarden 需要补的账：

| 位置 | 问题 | 影响 |
| --- | --- | --- |
| `docs/verification-checklist.md` | 结果栏全空，从未实际走查 | 手工验证流程形同虚设 |
| `API/FilteredTab.lua`、`API/SettingsPanel.lua`、`API/ContextMenu.lua` | 离线零覆盖 | 这三个文件依赖游戏 API，重构时没有回归保护 |
| `API/ChatHook.lua:167` | 每条消息重建并排序整张关键词表 | 词表变长后成为可测的固定开销 |
| `API/ChatHook.lua:256-260` | 每条消息新建评分引擎并两次拷贝 config | 重复分配 |
| `Core/ScoreEngine.lua:236` | 每条候选文本都重新切分字符 | 变体检测的主要分配来源 |
| 全仓库 | 无 CI、无版本 tag | 缺少自动化回归与发布标记 |

## 值得从 Acamar 借鉴的能力

| 能力 | Acamar 实现位置 | 移植到 ChatWarden 的建议 |
| --- | --- | --- |
| 消息精简与改写 | `Modules/FilterProcessor.lua:2121` | 作为可选的「折叠刷屏」开关移植；重复字符率 ≥ 0.33 才进热路径的设计值得保留，但需用 O(n·log n) 替代表替 O(n³) 的实现 |
| 最小间隔限制 | `Modules/FilterProcessor.lua:823-860` | 补同玩家 / 同消息最小间隔，直接复用 `ChatHook.Now()` 的时间戳，不引入新状态层 |
| 周期采样识别 | `Modules/FilterProcessor.lua:1039-1072` | ChatWarden 现有 `floodRate` 只看 10 秒窗口，识别不了 60 秒一次的准周期骚扰 |
| 行为画像可视化 | `Widgets/AcamarFrame.lua` | 若要做「谁在刷屏」的可视化，可参考其列表与分档展示思路；但需先解决 ChatWarden 目前无任何画像存储的问题 |

## 如何复核

本文结论均可自行验证：

- 功能与行号：直接阅读 `acamar/`（该目录需自行获取），以及本仓库的 `Core/`、`API/`。
- 测试状态：`lua5.1 tests/run.lua` 与 `lua5.4 tests/run.lua`，两者均应输出 `PASS: 319 项断言全部通过`。
- 性能：本文基准未随仓库保留脚本（避免污染工作区），复核时可按「基准方法」一节重建：分别 `loadfile` 双方源码，Acamar 侧补齐 `LibStub` 与 WoW API 的 mock，独立进程、关闭 GC、20000 次取样。

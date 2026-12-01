# ChatWarden 设计文档

- 日期：2026-11-29
- 目标客户端：魔兽世界：无限（Forever），Interface 16001
- 状态：已实施（2026-11-29 ~ 2026-11-30）。本文为初版设计稿；其中「内置默认词表（14 条）」「关键词命中计入评分」「七类信号」等条款已被 [关键词只保留拦截类](2026-11-30-keyword-block-only-design.md) 取代，现行规则见 [评分算法](../../scoring.md)

## 1. 目标与范围

ChatWarden 是一个聊天过滤插件，用于清理魔兽世界：无限里的垃圾与无效聊天信息。

核心能力：

1. 按关键词列表过滤聊天消息。
2. 对玩家聊天行为打分，超过阈值的玩家被屏蔽；分值随时间衰减，跌破阈值自动恢复。
3. 用户维护黑名单，黑名单玩家的聊天内容始终被过滤。
4. 插件自动创建「过滤信息」聊天 tab，被过滤的消息全部显示在其中。
5. 在游戏「设置 → 插件」下创建设置菜单，使用暴雪原生的两级折叠结构。

不在本次范围内：跨服与战网消息的独立策略、聊天记录导出、过滤规则的云端同步、其它客户端（零售/经典）兼容。

## 2. 客户端适配要点

以下结论来自 Forever 分支源码（Gethe/wow-ui-source，提交 `d9c22e32cb240afb82bb2ecefbb78ef935333f59`，版本 1.60.1.71139），并与无限工坊 API 索引（客户端 1.60.1.71037）交叉核对。

| 主题 | 结论 |
| --- | --- |
| 过滤入口 | `ChatFrameUtil.AddMessageEventFilter(event, callback)`。旧的全局 `ChatFrame_AddMessageEventFilter` 在本客户端不存在。 |
| 回调签名 | `callback(chatFrame, event, arg1…arg14)`。第一个返回值 `true` 表示该聊天框不显示这条消息。 |
| 调用次数 | 过滤器在每个聊天框的消息处理函数内各调用一次，同一条消息会被调用 N 次（`Mainline/ChatFrameOverrides.lua` 中 `ChatFrameMixin:MessageEventHandler`）。 |
| 调用方式 | 暴雪以 `securecallfunction` 包裹回调，回调出错不会打断聊天，消息放行。 |
| 机密值 | 聊天锁定（`C_ChatInfo.InChatMessagingLockdown()`）期间消息为机密值。暴雪的过滤器包装层先做 `canaccessvalue(...)` 判断，不可访问时**不调用**我们的回调。 |
| 设置菜单 | `Settings.RegisterAddOnCategory`、`Settings.RegisterVerticalLayoutSubcategory`、`Settings.RegisterCanvasLayoutSubcategory`。旧式 `InterfaceOptions_*` API 不在本设计中使用。 |
| 两级折叠 | 侧栏在父分类 `IsExpanded()` 为真时才以缩进 10 像素渲染子分类（`Blizzard_CategoryList.lua` 的 `CreateSection`）。这是原生折叠行为。 |
| 过滤信息 tab | `FCF_OpenTemporaryWindow(chatType, chatTarget, sourceChatFrame, selectWindow)` 创建带标签的浮动聊天窗并停靠。临时窗口不占 `CHAT_FRAMES` 编号槽位（ID > `MaxChatWindows`）。创建后需 `FCF_SetWindowName(frame, name, true)` 跳过 `SetChatWindowName` 写入，并禁用其编辑框。详见第 6 节。 |
| 载荷字段 | 所有 `CHAT_MSG_*` 事件的 14 个载荷字段顺序一致：`text`(1) `playerName`(2) `languageName`(3) `channelName`(4) `playerName2`(5) `specialFlags`(6) `zoneChannelID`(7) `channelIndex`(8) `channelBaseName`(9) `languageID`(10) `lineID`(11) `guid`(12) `bnSenderID`(13) `isMobile`(14)。 |
| 玩家名 | 载荷里的 `playerName` 是带 realm 的完整名；`Ambiguate(name, "none")` 去掉 realm 后缀。 |

发布前必须用 `select(4, GetBuildInfo())` 核对客户端实际构建号与 `.toc` 中的 Interface 值。

## 3. 架构

### 3.1 分层

```
ChatWarden.toc            元数据、加载顺序、SavedVariables
ChatWarden.lua            引导：初始化、模块装配、事件注册
Core/                     纯逻辑层——不调用任何游戏 API
  KeywordFilter.lua       关键词匹配
  ScoreEngine.lua         评分信号计算与分值维护
  Policy.lua              频道分类与豁免判定规则
  Blacklist.lua           黑名单判定
  Storage.lua             存档结构、默认值、读写
API/                      适配层——唯一接触游戏 API 的地方
  ChatHook.lua            过滤器注册与注销、消息字段提取
  ScoreStore.lua          评分状态持久化与周期写盘
  FilteredTab.lua         过滤信息 tab
  ContextMenu.lua         玩家右键菜单（加入黑名单 / 白名单 / 关键词）
  SettingsPanel.lua       设置菜单
  Locale.lua              全部界面文本
```

**2026-12-01 修订**：本节补上落地时新增的 `API/ContextMenu.lua`（玩家右键菜单模块，见 7.3）。上面的列表按层归类，实际加载顺序以 `ChatWarden.toc` 为准：`Core/Storage` → `KeywordFilter` → `ScoreEngine` → `Policy` → `Blacklist` → `API/Locale` → `ChatHook` → `ScoreStore` → `FilteredTab` → `ContextMenu` → `SettingsPanel` → `ChatWarden.lua`。

`Core/` 层的约束：

- 不出现 `CreateFrame`、`GetTime`、`ChatFrameUtil`、`C_` 系列等任何游戏 API。
- 不使用 `os.time`、`time()`、`os.date`。**所有时间戳由调用方以参数传入**。这条约束同时满足 AGENTS.md 对 WoW 沙箱的限制，并让核心逻辑可以脱离游戏离线测试。
- 不使用 `io`、`loadfile`、`require`。

### 3.2 消息处理流程

1. `ChatHook` 为需要过滤的事件各注册一次 `ChatFrameUtil.AddMessageEventFilter(event, cb)`。
2. 回调收到 `(chatFrame, event, arg1…arg14)`。
3. **前置守卫**：插件总开关关闭、存档字段缺失，或 `text` / `playerName` 是不可访问的机密值（聊天锁定期间）时，直接放行。取值前先过 `canaccessvalue()`。
4. **提取**：`text`(1)、`playerName`(2)、`zoneChannelID`(7)、`channelBaseName`(9)、`lineID`(11)、`guid`(12)。玩家名经 `Ambiguate(name, "none")` 去掉 realm 后缀并 `strlower` 作键，另存显示名。
5. **去重**：用 `lineID`（第 11 位载荷）作为消息实例标识。同一 `lineID` 只在首次出现时真正处理，避免玩家开多个聊天窗口时刷屏者得分翻倍。`lineID` 缺失或为 0 时退化为「同一事件 + 同一发送者 + 同一文本 + 同一秒」的组合键。
6. **频道分类**：`Policy.Classify` 依据事件名与频道上下文（`zoneChannelID`、`channelBaseName`）判定频道类别，不依赖本地化字符串。
7. **玩家级判定**：黑名单命中即过滤；**白名单命中（精确匹配，含 realm）即放行**，语义是「这个玩家永远不拦」。
8. **管辖判定**：`Policy.ShouldInspect` 给出该频道类别是否启用检查（频道开关），以及该发送者是否豁免（豁免规则）。任一为「不检查」就放行。
9. **重复否决**：同一玩家 15 秒内发两条归一化后完全相同的消息，第 2 条直接拦。记录放在独立的 `db.recentMessages`，不与评分记录共用——评分记录会被 `ScoreStore` 的清理删掉，且关闭自动评分时根本不更新。
10. **关键词匹配**：命中即过滤，返回首个命中的词名。
11. **评分累积与判定**：该玩家分值 ≥ 阈值即过滤。关键词命中**不短路**评分——被关键词拦下的消息仍累积行为信号，玩家之后删词时历史分值依然有效。
12. 各关皆未命中则放行。任一关命中则记录到 `FilteredTab`（附原因）与 `ScoreStore`（持久化）。

第 7 步与第 8 步的顺序不可交换：黑名单必须先于豁免判定，否则被豁免的玩家（好友 / 队伍成员 / 已关闭的频道）会逃过黑名单；白名单同理必须先于豁免判定，否则「这个玩家永远不拦」的语义会被频道开关或好友豁免打断。

**2026-12-01 修订**：相对初版设计，本节新增了第 7 步的白名单判定与第 9 步的短窗口重复否决，并把关键词计分改为「命中即拦、不短路评分」。实现上，第 7～9 步都在 `API/ChatHook.lua` 的 `onChatEvent` 里按 `守卫 → 提取 → 去重 → 频道分类 → 玩家级判定 → 管辖判定 → BuildDecision` 的顺序串起来；`BuildDecision` 内部再依次跑重复否决、关键词匹配、评分累积，拦截原因的优先级是重复 > 关键词 > 分数：重复比关键词更具体，关键词比分值更可解释。

### 3.3 数据流

```
聊天事件
   │
   ├─ ChatHook（提取字段、去重、机密值检查）
   │      │
   │      ├─ Blacklist ──→ 命中：过滤（优先于一切）
   │      │
   │      ├─ Whitelist ──→ 命中：放行（精确匹配，永久不拦）
   │      │
   │      ├─ Policy ──→ 放行（频道开关 / 豁免）
   │      │
   │      ├─ 重复否决 ──→ 15 秒内同文：过滤
   │      │
   │      ├─ KeywordFilter ──→ 命中：过滤（不计分）
   │      │
   │      └─ ScoreEngine ──→ 分值 ≥ 阈值：过滤
   │                    │
   └────────────────────┴─→ FilteredTab（写入拦截记录 + 原因）
                          └─→ ScoreStore（周期写盘）
```

**2026-12-01 修订**：补上白名单与短窗口重复否决两个节点，并把黑名单提到最前（黑名单优先于一切，白名单紧随其后）。关键词节点现只拦截、不计分，但被它拦下的消息仍会走到 `ScoreEngine` 累积分值。

## 4. 判定规则

### 4.1 管辖范围（Policy）

**默认范围**：公共频道（综合、交易、寻求组队、自定义频道等）、说、喊，以及**陌生人密语**。

**默认豁免**：

| 类别 | 处理 |
| --- | --- |
| 公会、小队、团队、实例聊天 | 一律豁免，不过滤也不记分。 |
| 密语 | 仅当发送者是好友、公会成员、队伍成员或团队成员时豁免；陌生人密语纳入管辖。 |

**频道开关**：设置菜单里可逐类别开关（综合/交易/寻求组队/自定义频道/说/喊/密语）。豁免规则与频道开关是两套独立机制：频道开关决定「这类频道是否检查」，豁免规则决定「这类频道里的这个人是否检查」。

**豁免好友与队友**是总开关，关闭后好友/队友在公共频道里也会被纳入管辖并记分。

频道归属由事件名与载荷判定，且**不依赖本地化字符串**：

- `CHAT_MSG_SAY` / `CHAT_MSG_YELL` 各自成类。
- `CHAT_MSG_WHISPER` 与 `CHAT_MSG_BN_WHISPER` 归入密语。
- `CHAT_MSG_GUILD` / `PARTY` / `RAID` / `INSTANCE_CHAT` / `OFFICER` 归入私密类（默认豁免）。
- `CHAT_MSG_CHANNEL` 归入公共频道类。其中再按「区域频道 / 自定义频道」细分：区域频道的判定用载荷里的 `zoneChannelID`（第 7 位）与 `C_ChatInfo.GetGeneralChannelID()` 比较得到综合频道，其余区域频道（含交易、寻求组队）统一归入「其它区域频道」；自定义频道用 `C_ChatInfo.GetChannelInfoFromIdentifier(channelBaseName)` 的 `channelType` 字段判断（`Enum.PermanentChatChannelType.Custom`），这样不依赖「交易」「寻求组队」等本地化名称。

设置项的频道开关按上述类别分组，用户看到的中文标签由插件自己定义，与游戏本地化无关。

### 4.2 关键词匹配

- 大小写不敏感；中文按原样匹配。
- 默认「包含」模式：子串命中即算（`代练` 命中「求代练」）。
- 可选「整词」模式：中文以「前后不是汉字」判定边界，英文以词边界判定，避免 `代练` 误伤「代练师」「代练员」这类更长的词。
  **使用须知**：整词模式要求关键词前后都不是汉字，因此「求代练」这类前后都是汉字的写法在整词模式下**不会**命中。中文关键词想要拦住「求代练」应使用默认的包含模式；整词模式主要适合 `GG`、`WTS`、`AFK` 这类有真实词边界的英文缩写，或用户明确知道只想要独立成词的场景。
- 一条消息命中多个关键词只算一次。
- 命中后是否计入评分由设置项「关键词命中计入评分」决定（默认开）。
  **2026-12-01 修订**：关键词不再参与评分，该设置项已删除。关键词只有「命中即拦」一种行为；被关键词拦下的消息仍照常进入评分链路，由行为信号计分。

**内置默认词表（14 条，保守集合）**：

`代练` `代打` `带本` `带刷` `工作室` `脚本` `外挂` `秒团` `拉人` `招募` `收徒` `出售` `代售` `私聊我`

**2026-12-01 修订**：内置词表收敛为 7 条——`代练` `代打` `工作室` `外挂` `脚本` `代售` `秒团`，都是几乎只出现在广告里的词。原表里的 7 个交易/组队日常词（`带本` `带刷` `拉人` `招募` `收徒` `出售` `私聊我`）不再内置，避免「求带本」「公会招募」这类正常聊天被误伤；升级时它们从词表移除并记入 `removedBuiltin`，需要拦的话用户自己加。现行词表见 [设置项说明](../../settings.md)。

内置词与用户词分开存放。用户删除某条内置词时记入 `removedBuiltin`，插件升级新增的内置词不会覆盖用户已有选择。

### 4.3 黑名单

- 存储键为 `strlower(完整名)`，另存显示名。
- **跨 realm 前缀匹配**：用户填 `张三` 时，屏蔽所有 realm 的 `张三`；填 `张三-凤凰之神` 时只屏蔽该 realm。展开在添加时完成一次，存入表里的是完整名。
- 黑名单优先于一切：即使相关频道被关闭，或该玩家在豁免名单里，黑名单依然生效。

### 4.4 评分信号

分值只从**通过 Policy 判定**的消息上累积。私密频道与豁免对象永远不加分。

| 信号 | 判定 | 分值 |
| --- | --- | --- |
| 重复内容 | 归一化文本与该玩家近 10 分钟内说过的文本重复 | +2 |
| 刷屏速率 | 10 秒滑动窗口内消息数超过 5 条，每超一条 | +1 |
| 垃圾联系方式 | QQ 号、微信/加V、纯长数字串、电话、邮箱 | +5 |
| 链接 | `http`、`www`、常见域名后缀 | +3 |
| 无意义字符 | 同一字符连续重复 5 次以上，或短消息乱码 | +2 |
| 关键词命中 | 命中过滤关键词（受设置项控制） | +1 |

**2026-12-01 修订**：上表「关键词命中」一行已删除——关键词不再产生分数，命中即拦。现行六类信号为重复内容、刷屏速率、垃圾联系方式、链接、无意义字符、变体内容，其中「变体内容」是 2026-11-30 新增的（字符级相似度 ≥ 80%、长度 6–48 字符，与该玩家近期文本比较），替代了原来由关键词承担的计分角色。表内其余判定与分值（10 分钟重复窗口、10 秒内超过 5 条刷屏、单项封顶 5 分、分值上限 100）仍然成立。信号与分值对照见 [评分算法](../../scoring.md)。

**防误伤规则**：

1. 单条消息的**加分合计**最多 5 分。单项分值可以超过 5（如「垃圾联系方式」+5），但多项同时命中时合计封顶 5。例如一条消息同时含联系方式（+5）与链接（+3），合计只加 5 分。这样一条塞满广告内容的消息不会直接把玩家顶到阈值。
2. 同类信号每条消息只计一次。
3. 重复内容与刷屏速率的加分按次数递减：第 2 次 +2、第 3 次 +1、第 4 次及以后 +0.5（刷屏速率同规则）。
4. 分值只从被检查频道的消息累积。
5. 好友、公会成员、队伍成员不记分。

### 4.5 衰减与恢复

- 衰减公式：`分值(t) = 分值 × 0.5^(Δt / 半衰期)`，默认半衰期 30 分钟。
- 不使用定时器。存储「上次计算的分值 + 时间戳」，读取时按当前时间现算。
- 某条消息累积后使分值 ≥ 阈值（默认 20）时，**该消息本身被过滤**，该玩家进入屏蔽状态。
- 分值缓慢下降，只要仍 ≥ 阈值就继续屏蔽；跌破阈值自动恢复正常，无需人工干预。
- 分值上限 100。

**2026-12-01 修订**：默认半衰期由 10 分钟改为 30 分钟，默认阈值由 10 改为 20（提交 `8d5e813`，`Core/Storage.lua` 的 `DEFAULT_SETTINGS`）。衰减公式本身未变。

### 4.6 可解释性

被拦截的消息都带原因，写入过滤 tab 与评分记录：

- `[关键词:代练]` —— 命中了哪个词
- `[分值 22.4 ≥ 20]` —— 当前分值与阈值
- `[黑名单]` —— 黑名单拦截

## 5. 数据存储

存档表 `ChatWardenDB`，账号级（`.toc` 中写 `## SavedVariables: ChatWardenDB`，不加 `PerCharacter`——换角色不应丢失配置）。

```
ChatWardenDB = {
    version = 3,
    settings = { ... },
    keywords = { [名称] = { type = "包含"|"整词", builtin = true/false } },
    removedBuiltin = { [名称] = true },
    blacklist = { [小写完整名] = { name = "显示名", addedAt = 时间戳 } },
    whitelist = { [小写完整名] = { name = "显示名（含 realm）", addedAt = 时间戳 } },
    recentMessages = { [小写完整名] = { [归一化文本] = 时间戳 } },
    scores = { [小写完整名] = { score = 22.4, updated = 时间戳, displayName = "显示名", recentTexts = {...}, recentTimes = {...}, reasons = {...} } },
    filteredLog = { { time = ..., channel = ..., sender = ..., text = ..., reason = ... }, ... },
}
```

**2026-12-01 修订**：示例从 `version = 1` 更新到当前结构。`whitelist` 与 `recentMessages` 是后加的两张表——前者存白名单（键是去掉 realm 之前的**小写完整名**，因此白名单只做精确匹配），后者存短窗口重复否决用的「归一化文本 → 时间戳」；`scores` 条目原先只写了 `lastMessage`，现改为实际字段 `displayName` / `recentTexts` / `recentTimes` / `reasons`。

**写入时机**：

- 设置变更、名单变更 → 立即写。
- 评分状态 → 每 60 秒写一次，`PLAYER_LOGOUT` 时再写一次。
- `filteredLog` 只保留最近 200 条（可配置 50–500），超出丢最旧。

**读盘完整性**：`ADDON_LOADED` 后校验 `ChatWardenDB`。缺字段用默认值补齐，不崩溃；整个表为空按首次运行处理（写入默认词表）。存档带 `version` 字段（当前 `Storage.CURRENT_VERSION = 3`），结构变化时按版本迁移，不覆盖用户数据。

**2026-12-01 修订**：迁移已不再按版本号门控，改为**幂等归一化**——`Storage.EnsureDefaults` 每次读盘都跑一遍 `Storage.NormalizeKeywords` 与 `Storage.NormalizeKeywordActions`：

- 旧版数组形态的关键词折成按词名索引（否则与新写入的内置词混在一起排序会抛 `attempt to compare string with number`）。
- 被移除的 7 个计分内置词从词表删掉并写入 `removedBuiltin`，防止以后重新注入；用户显式改成「拦截」的除外。
- 词条上残留的 `action` / `weight` 字段清除，收敛为 `{ type, builtin }`。
- 已删除的 `settings.keywordCountsAsScore` 孤儿字段清掉。

这样无论存档来自哪个版本都能得到同一份结构，跑多少遍结果都一样，也不覆盖用户数据。`version` 只作为存档形态的标记，不参与迁移判断——上一轮线上崩溃的根因正是「存档写着 `version = 2`，却仍是旧形态」，说明版本号本身不能作为迁移依据。

Forever 早期构建曾有 SavedVariables「写入但未恢复」的报告，因此读盘路径需要在真实客户端上验证一次。

## 6. 过滤信息 tab

**创建**：`FCF_OpenTemporaryWindow("CHAT_WARDEN_FILTERED", nil, DEFAULT_CHAT_FRAME)`。这是暴雪为弹出聊天窗提供的原生机制，生成带标签的浮动聊天窗并停靠到聊天标签栏。不占普通聊天窗槽位（临时窗的 ID 大于 `MaxChatWindows`），不受暴雪「重置聊天窗口」影响。

**创建后必须做的三处修正**（否则会出问题）：

1. **窗口名不要写进玩家设置**。`FCF_SetTemporaryWindowType` 内部会调用 `FCF_SetWindowName(frame, name)`，而它会执行 `SetChatWindowName(frame:GetID(), name)`——把名字写进暴雪的聊天窗口设置存档（临时窗 ID 超出正常范围）。因此创建后要调用 `FCF_SetWindowName(frame, "过滤信息", true)`，第三个参数 `doNotSave` 为真时跳过写入，同时自行设置 tab 文本。
2. **输入框不可用**。`FCF_SetTemporaryWindowType` 会执行 `editBox:SetChatType("CHAT_WARDEN_FILTERED")`。该窗口只用于查看，不接受输入，需禁用其编辑框（隐藏并取消焦点），避免玩家在窗口里按回车走到 `C_ChatInfo.SendChatMessage(text, "CHAT_WARDEN_FILTERED", ...)` 而失败。
3. **消息组注册是空操作，安全**。`FCF_SetTemporaryWindowType` 会调用 `AddMessageGroup("CHAT_WARDEN_FILTERED")`，而 `ChatTypeGroup` 里没有这个键，源码有 `if info then` 保护，不会注册任何事件、不会收到任何聊天消息。窗口内容完全由插件写入。

**写入格式**：

```
[12:31:05] [关键词:代练] 张三-凤凰之神 (综合) 求代练，价优
[12:31:20] [分值 22.4 ≥ 20] 李四-死亡之翼 (综合) 顶顶顶顶顶
[12:31:48] [重复消息] 李四-死亡之翼 (综合) 顶顶顶顶顶
[12:32:01] [黑名单] 王五-基隆达 (密语) ...
```

**2026-12-01 修订**：示例的阈值改为当前默认 20，并补上「重复消息」这一种拦截原因。四种原因文本取自 `API/Locale.lua`：`黑名单`、`重复消息`、`关键词:%s`、`分值 %.1f ≥ %.0f`（阈值取当前设置值，不是写死的常量）。

原因用不同颜色区分：关键词=黄、分值=橙、黑名单=红。

**生命周期**：

- 窗口可能已被玩家关闭。每次写入前检查窗口存在性，不存在则重建。
- 关闭「启用过滤信息 tab」时不销毁窗口（保留内容供查看），只是停止写入。
- 设置菜单提供「清空过滤记录」。
- 保留条数由设置项「过滤记录条数上限」决定（50–500，默认 200），与过滤 tab 的显示上限一致。超出时丢最旧的记录。

## 7. 设置菜单

**位置**：游戏「设置 → 插件（AddOns）」分类下的 `ChatWarden`，用 `Settings.RegisterAddOnCategory(category)` 注册。

**两级折叠结构**：

```
插件 (AddOns)
└── ChatWarden              父分类，可折叠/展开
    ├── 常规项                直接显示在父分类上：开关、滑块、频道复选框组
    ├── 过滤信息              垂直布局，清空过滤记录
    ├── 关键词                画布布局，列表编辑器
    ├── 自动评分              画布布局，评分名单
    ├── 黑名单                画布布局，黑名单
    └── 白名单                画布布局，白名单
```

父分类用 `Settings.RegisterVerticalLayoutSubcategory(parent, name)` 建子分类；子分类在父分类展开时才渲染，缩进 10 像素，点击父分类箭头展开/收起，完全是原生行为。

**2026-12-01 修订**：常规项不再单独占一个「常规」子分类，而是直接注册在父分类上（提交 `6dfed30`），点击「ChatWarden」看到的就是这些开关与滑块；另新增「白名单」子分类。当前共 5 个子分类：过滤信息、关键词、自动评分、黑名单、白名单。

### 7.1 常规项（垂直布局，原生控件，直接显示在父分类上）

| 控件 | 类型 | 默认 |
| --- | --- | --- |
| 启用插件 | 复选框 | 开 |
| 启用关键词过滤 | 复选框 | 开 |
| 启用自动评分 | 复选框 | 开 |
| 启用过滤信息 tab | 复选框 | 开 |
| 屏蔽阈值 | 滑块 5–50 | 20 |
| 半衰期（分钟） | 滑块 1–60 | 30 |
| 过滤频道 | 复选框组：综合/交易/寻求组队/自定义频道/说/喊/密语 | 综合、交易、寻求组队、自定义频道、说、喊全开；密语开（仅陌生人密语受检，好友与队友密语按豁免规则跳过） |
| 豁免好友与队友 | 复选框 | 开 |
| 过滤记录条数上限 | 滑块 50–500 | 200 |

**2026-12-01 修订**：删去「关键词命中计入评分」开关——关键词只拦不加分（提交 `a171581`），旧存档里残留的这个字段会在加载时被清掉；屏蔽阈值默认值改为 20、半衰期默认值改为 30（提交 `8d5e813`）。滑块范围（阈值 5–50、半衰期 1–60、记录条数 50–500）未变。

### 7.2 「关键词」「自动评分」「黑名单」「白名单」子分类（画布布局）

垂直布局只支持复选框、滑块、下拉框，做不了文本输入和列表，因此这四个子分类用 `Settings.RegisterCanvasLayoutSubcategory(parent, frame, name)`，画布内自建原生控件：

- 顶部输入框 + 「添加」按钮。
- 下方可滚动列表，每行显示名称、分值、原因、删除按钮。
- 评分名单按分值降序排列，可手动加分、减分、清零，或直接把某人加进黑名单。
- 名单编辑立即生效并写盘，不依赖设置面板的「应用」按钮。

### 7.3 右键菜单

实现方式：监听 `EventRegistry:RegisterCallback("ChatFrame.OnHyperlinkClick", ...)`。暴雪的 `ChatFrameMixin:OnHyperlinkClick` 会先派发这个事件再调用 `SetItemRef`，回调收到 `(chatFrame, link, text, button)`。当 `button == "RightButton"` 且 `link` 以 `player:` 开头（`LinkTypes.Player`）时，解析出玩家名并弹出上下文菜单。

菜单用暴雪的菜单系统：`MenuUtil.CreateContextMenu(ownerRegion, generator)`，在 generator 里用 `rootDescription:CreateButton(text, callback)` 添加条目（"加入黑名单"、"加入关键词"）。`Blizzard_Menu` 在本客户端始终加载，且 camelot 有专属的 `Camelot\Menu.xml`。

这是添加黑名单最快的路径。注意 `Menu.ModifyMenu` **不适用**于聊天消息——它只能修改暴雪已注册标签的菜单（客户端里唯一的用例是小地图追踪菜单），无法为聊天消息新建菜单。

**2026-12-01 修订**：本节描述的实现在落地时改用了另一条路——没有监听 `ChatFrame.OnHyperlinkClick`，而是用 `Menu.ModifyMenu("MENU_UNIT_FRIEND", "MENU_UNIT_FRIEND_OFFLINE")` 改写暴雪的好友下拉菜单：`UnitPopup_OpenMenu` 建出的菜单根描述符 tag 就是这两个，`Menu.lua:2767-2788` 对已生成与将来生成的菜单都会持续生效，所以不需要自己弹菜单。菜单条目现为三个：「加入黑名单」「加入白名单」「加入关键词」。见 `API/ContextMenu.lua`。

## 8. 健壮性

| 风险 | 处理 |
| --- | --- |
| 回调出错 | 暴雪以 `securecallfunction` 调用，出错时消息放行，聊天不会坏。我们额外用 `pcall` 包住回调，把错误记入插件日志，并在过滤 tab 显示一行「插件内部错误」。 |
| 机密值 | 聊天锁定期间消息为机密值，暴雪包装层会跳过我们的回调。核心逻辑不缓存、不比较载荷原值；所有字段进入 `Core/` 前先过 `canaccessvalue()`，不可访问则整条放行。 |
| 玩家名是机密值 | `playerName` 无 `NeverSecret` 标记，可能为机密值。取名前先 `canaccessvalue()`，再 `Ambiguate(name, "none")`。 |
| 存档结构变化 | `version` 字段 + 读盘时补齐缺失字段 + 幂等归一化（`Storage.NormalizeKeywords` / `Storage.NormalizeKeywordActions`），不按版本号门控，不覆盖用户数据。 |
| 聊天窗被关 | 每次写入过滤 tab 前检查窗口存在性，必要时重建。 |
| 写入客户端目录 | 只在仓库 `D:\WOWinterface\ChatWarden` 内写文件；测试通过无限工坊桥接的 `check`/`load`（支持完整路径）热加载，不修改游戏安装目录。 |

## 9. 测试

### 9.1 本地离线回归（主力）

用 `D:\Dev\lua-5.1.5_Win64_bin\lua5.1.exe` 运行 `tests/run.lua`。`Core/` 层不依赖游戏 API，因此可脱离 WoW 执行。

```bash
"D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

断言脚本输出 `PASS`/`FAIL` 计数，失败时退出码非 0。

覆盖用例：

- 关键词：大小写不敏感、子串命中、整词模式不命中「代练师」「代练员」、一条消息命中多词只算一次。
- 评分：六类信号各自加分；单条消息最多 5 分；同类信号递减。**2026-11-30 修订**：新增「变体内容」信号。**2026-12-01 修订**：关键词计分通道删除后，信号总数回到六类——重复内容、刷屏速率、垃圾联系方式、链接、无意义字符、变体内容（详见 [评分算法](../../scoring.md)）。
- 衰减：按半衰期下降；跌破阈值自动恢复；读档后分值仍正确衰减。
- 去重：同一条消息经两个聊天框只记一次分。
- 豁免：公会/小队消息不记分不被拦；好友密语不记分。
- 黑名单：优先于一切，包括频道关闭时。

### 9.2 游戏内集成验证

- `mcp__wuxian__check` 做静态检查（Lua 5.1 语法、缺失 API、误用事件、秘密值误用），不需要游戏运行。
- `mcp__wuxian__run` / `try` 在真实客户端执行同一批断言，验证 Forever 上 API 的实际行为：
  - `ChatFrameUtil.AddMessageEventFilter` 存在，回调签名与返回值语义符合预期。
  - 机密值跳过逻辑生效：聊天锁定期间回调不被调用。
  - `Settings.RegisterAddOnCategory` 与两种子分类注册成功，设置面板能打开并显示两级折叠结构。
  - 过滤信息 tab 能创建、停靠、写入消息，且窗口名没有写进玩家的聊天设置（`/console` 或聊天设置界面中不应出现多余的窗口名）。
  - 存档读写：写入后重载仍存在。

### 9.3 手工验证清单

进游戏 → 朋友发一条带「代练」的消息 → 主聊天窗不显示、过滤 tab 显示 → 在设置菜单把该玩家加进黑名单 → 后续消息全部被拦 → `/reload` 后配置仍在 → 重启游戏后存档仍在。

### 9.4 验证记录（2026-11-30，2026-12-01 更新）

- 离线断言：`lua5.1 tests/run.lua` → `PASS: 157 项断言全部通过`，退出码 0。覆盖 `Core/` 五个模块与 `API/ChatHook.lua` 的 `DedupeKey`。
- 语法检查：`luac5.1 -p ChatWarden.lua API/*.lua Core/*.lua tests/*.lua` 通过，无报错。
- 分层约束：`Core/` 未出现 `CreateFrame`、`GetTime`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry` 等游戏标识符。
- 桩环境冒烟（临时脚本，未入库）：用最小化的 WoW API 桩按 `.toc` 顺序加载全部文件并模拟 `ADDON_LOADED`，35 项断言通过——过滤器注册、关键词拦截写入过滤 tab、`lineID` 去重、评分累积、过期清理、设置列表增删、`/cw` 各子命令、右键菜单均按预期执行。
- 静态检查（`mcp__wuxian__check`）：**待验证**，本机无无限工坊桥接，发布前在工坊环境补跑。
- 游戏内集成验证（9.2 各条）：**待验证**，需客户端在线环境。特别是以下三项只能在真机确认：回调在每个聊天框的调用与去重、机密值跳过、过滤 tab 的窗口名未写入聊天设置。
- 关键词计分：已接通。关键词命中后仍会把 `keywordHit = true` 传给 `ScoreEngine.Evaluate`（受「关键词命中计入评分」控制），拦截原因优先显示关键词。
  **2026-12-01 修订**：本条描述的是初版动作模型，现已作废。关键词不再向 `ScoreEngine.Evaluate` 传 `keywordHit`，也不存在「关键词命中计入评分」开关；关键词只做拦截。被关键词拦下的消息仍照常进入评分链路，由行为信号计分（`API/ChatHook.lua` 的 `BuildDecision`：重复原因优先于关键词，关键词优先于分数）。
- 黑名单优先级：`API/ChatHook.lua` 在 `Policy.ShouldInspect` 之前判定黑名单，频道关闭与好友/队友豁免都不会让黑名单失效。
- 豁免范围对齐（2026-11-30）：`Core/Policy.lua` 的 `ShouldInspect` 原先只在密语分支检查 `exemptFriends`，与 4.1 的「频道开关与豁免是两套独立机制」不一致。已把豁免判定移出密语分支，使其如设计所述作用于**所有受检频道**（公共频道也豁免好友、公会成员、队伍与团队成员）；私密频道整体豁免，频道开关仍优先于豁免。`tests/test_policy.lua` 补充公共频道、开关优先级、私密频道与缺省参数的用例，`lua5.1 tests/run.lua` 为 `PASS: 193 项断言全部通过`。
- **2026-12-01 更新**：上面的「离线断言 157 项」「豁免范围对齐 193 项」是当日的历史记录。当前 `lua5.1 tests/run.lua` 输出 `PASS: 319 项断言全部通过`（退出码 0），用例覆盖黑名单、聊天钩子（含去重与硬规则）、关键词过滤、策略（频道开关与豁免）、评分引擎（含变体信号）、评分存储与存档（含白名单与存档归一化）。9.2 的游戏内集成验证仍未执行。

## 10. 文档产出

| 文件 | 内容 |
| --- | --- |
| `README.md` | 简介、安装、功能说明、斜杠命令 |
| `docs/architecture.md` | 架构、模块职责、数据流 |
| `docs/scoring.md` | 评分算法详解：信号表、权重、衰减公式、设计理由 |
| `docs/settings.md` | 每个设置项的含义与默认值 |
| `docs/development.md` | 本地开发流程、测试方法、Forever 适配注意事项 |

文档用中文撰写（符合 AGENTS.md 与项目既有约定）。按 markdownlint 默认规则书写；AGENTS.md 提到的 `npx markdownlint docs/` 当前无法在本机执行（本机无 Node），待有 Node 环境后补校验。

## 11. 斜杠命令

- `/cw` — 打开设置菜单（`Settings.OpenToCategory`）。
- `/cw tab` — 显示或隐藏过滤信息 tab。
- `/cw status` — 打印当前生效的设置与评分名单概览（输出到玩家自己的聊天框）。
- `/cw reset scores` — 清空所有评分记录。
- `/cw test` — 在游戏内执行断言脚本，输出结果。

## 12. 实施顺序建议

1. 骨架：`.toc`、`ChatWarden.lua`、`Core/` 各模块的空实现与 `Storage` 默认值。
2. `Core/` 全部逻辑 + `tests/run.lua` 离线断言跑通。
3. `API/ChatHook.lua` 接入过滤器，`API/ScoreStore.lua` 持久化。
4. `API/FilteredTab.lua` 过滤信息 tab。
5. `API/SettingsPanel.lua` 设置菜单（常规项直接放在父分类 → 四个列表子分类：关键词 / 自动评分 / 黑名单 / 白名单）。
6. `Locale.lua` 文本收口。
7. 集成验证与手工清单走查。

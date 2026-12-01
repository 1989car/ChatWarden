# 设计稿：同玩家最小间隔、周期采样识别、消息精简与改写

本文是 [与 Acamar 的对比](comparison-acamar.md) 的后续设计。把 Acamar 独有的三项能力按
ChatWarden 的架构落地，不引入 Acamar 的全局状态与自造算法。

## 1. 目标

| 能力 | 一句话目标 | 形态 |
|---|---|---|
| 同玩家最小间隔 | 同一玩家连着发消息时，只放行第一条 | 硬规则，直接拦截 |
| 周期采样识别 | 识别「每隔固定时间发一条」的骚扰节奏 | 第 7 类评分信号，累加分 |
| 消息精简与改写 | 把整段重复的内容压成一行摘要 | 显示层改写，独立开关 |

三项能力互相独立，可以分别开关，互不影响。

## 2. 不做什么

- **不做「同内容间隔」维度。** Acamar 的 `min_interval_same_message` 与 ChatWarden 已有的
  15 秒同文本规则（`API/ChatHook.lua:187-220`）重叠，而两者口径相反：前者是「上次出现」，
  后者是「上次放行」。加进来会出现「玩家以为是新消息，实际被当成重复」的困惑。
- **不做 Acamar 的可视化主界面。** 那是界面工程量，不是能力缺口。
- **不把行为状态写进存档。** 理由见 §4。
- **不改写密语与私密频道的内容。** 队友的话有实际语义，压缩掉会让人误读。

## 3. 分层

| 层 | 模块 | 职责 | 状态 |
|---|---|---|---|
| 行为状态 | `Core/Behavior.lua`（新增） | 间隔计时、节奏采样、文本精简 | 纯内存，会话级 |
| 判定 | `Core/ScoreEngine.lua`、`API/ChatHook.lua` | 把行为层的结果变成拦截决定与分值 | 分值沿用 `db.scores` |
| 显示 | `API/Locale.lua` | 全部界面文案 | — |

行为层是纯逻辑模块：时间由参数传入，不读时钟、不读存档、不碰游戏 API，
和 `Core/ScoreEngine.lua`、`Core/Policy.lua` 同一风格（见 `docs/architecture.md`）。

`Core/Behavior.lua` 自己实现 UTF-8 切分，不复用 `Core/ScoreEngine.lua:105-116` 的
`SplitChars`：Core 层模块之间目前互不依赖（每个文件只在自己的 `addonNS` 上挂一个名字），
保持这条约定可以让 `tests/` 里的 `H.loadModule("Core/Behavior.lua")` 单独加载。

## 4. 行为状态为什么不进存档

最小间隔的计时器和周期采样的样本都是**会话内**才有意义的东西：

- 周期采样跨会话混算，会把「昨天晚上的规律」算到今天头上。玩家换了作息，
  昨天的样本会让今天的判定失真。
- 最小间隔跨会话没有参考价值：客户端重开后的第一条消息本来就不该被「间隔过短」拦掉。

所以行为状态是纯内存表，客户端重启即清空。**设置项本身仍然进 `db.settings`**，随存档保留——
用户调过的阈值不该每次重开都恢复默认。

这带来一个已知后果：重开客户端后的第一段时间内，行为规则处于「冷启动」状态
（还没有任何样本，周期采样不会命中），这与 Acamar 的行为一致。

## 5. 判定链

在现有判定链（`docs/architecture.md` §3.2）上插入三步，其余顺序不变：

| 步 | 位置 | 条件 | 结果 |
|---|---|---|---|
| 1–8 | `API/ChatHook.lua:318-361` | 存档守卫、总开关、机密值、去重、黑名单、白名单、豁免、频道开关 | 不变 |
| 9 | **新增** `API/ChatHook.lua` | 记录本次消息的时间戳到该玩家在该频道的样本队列 | 可能判定为「周期模式」 |
| 10 | `API/ChatHook.lua:250` | 15 秒内同文本 | 拦截，原因 `duplicate` |
| 11 | **新增** `API/ChatHook.lua` | 同玩家最小间隔 | 拦截，原因 `interval` |
| 12 | `API/ChatHook.lua:252` | 关键词命中 | 拦截，原因 `keyword` |
| 13 | `API/ChatHook.lua:285` | 分值达阈值 | 拦截，原因 `score` |
| 14 | **新增** `API/ChatHook.lua` | 以上都不命中 | 放行，并刷新「上次放行时间」 |

### 原因优先级

沿用现有代码的既有约定（`API/ChatHook.lua:273-288` 的注释：更具体的原因优先）：

```
duplicate > keyword > interval > score
```

- `duplicate` 最具体：同一条内容刚出现过。
- `keyword` 次之：内容命中了用户自己配的词。
- `interval` 是时间形态的证据，比 `score` 更容易让人理解「为什么这条被拦」。
- `score` 是兜底：只说明分值到了。

**分值永远照常累加。** 即使某条消息被 `duplicate` 或 `interval` 拦下，
它的行为信号仍然计入 `db.scores`——和关键词命中不短路评分的既有约定一致
（`API/ChatHook.lua:247-248`）。用户事后关掉某个规则，历史分值仍然成立。

### 计时与采样的适用范围

只有**进入检查阶段**的消息才参与行为计时：

- 黑名单玩家（直接拦下）、白名单玩家（永远放行）、豁免好友与队友、
  私密频道、被关掉的频道——都不采样、不计时。
- 这保证了「豁免」语义完整：被豁免的玩家不会因为行为规则被拦，也不会污染
  其他玩家的采样池。

## 6. 同玩家最小间隔

### 6.1 规则

- 计时器按**玩家**维护（`senderKey`），不按玩家+内容、不按频道。
- 计时器记录的是**上一次被放行**的时刻，不是上一次出现的时刻。
- 判定：`now - 上次放行时刻 < 阈值` → 拦截。
- 阈值 `0` 表示关闭该规则。
- 默认阈值 **3 秒**（用户在方案讨论中选定）。

### 6.2 为什么用「上次放行」

用「上次出现」的话，一个持续刷屏的人每条消息都会刷新计时器，于是规则永远只拦第二条、
放行第一条——和 Acamar 的 `last_accept_time` 一样（`Modules/FilterProcessor.lua:879-892`）。

用「上次放行」，被拦下的消息不刷新计时器，玩家要想继续发出去就必须真的等一会儿。
这正是限流该有的语义：**被拒绝的消息不消耗你的配额**。

### 6.3 时钟

用 `GetTime()` 而不是 `time()`：

- `time()` 是整秒，3 秒阈值会被截断成 2～4 秒，边界行为不可预测。
- `time()` 是墙钟，系统时间回拨会出现负间隔。
- `GetTime()` 是单调浮点时钟（客户端启动以来的秒数），Forever 的 UI 源码大量使用
  （例如 `wow-ui-source-forever/Interface/AddOns/Blizzard_ChatFrameBase/Mainline/ChatFrameOverrides.lua:695`）。

评分与去重仍然用 `time()`——那部分状态要存进存档，跨会话需要墙钟。
所以 `API/ChatHook.lua` 里会有两个时钟函数，名字要能一眼分清：

| 函数 | 时钟 | 用途 |
|---|---|---|
| `ChatHook.Now()` | `time()` | 评分、去重键、存档里的时间戳 |
| `ChatHook.BehaviorNow()` | `GetTime()` | 会话内的间隔计时与节奏采样 |

## 7. 周期采样识别

### 7.1 规则

样本按 `(玩家, 频道)` 分组存放，频道键为 `event .. "|" .. tostring(arg9)`
（`arg9` 是频道基名，见 `Core/ScoreEngine.lua` 之外的权威定义
`wow-ui-source-forever/Interface/AddOns/Blizzard_ChatFrameBase/Shared/ChatFrameUtil.lua:1076-1077`）。

| 参数 | 取值 | 说明 |
|---|---|---|
| 样本窗口 | 300 秒 | 超过窗口的样本直接丢弃 |
| 每组样本上限 | 6 个 | 环形队列，只保留最近 6 个时间戳 |
| 命中所需样本数 | ≥ 5 个 | 即至少 4 个间隔 |
| 命中所需间隔数 | 4 个连续间隔都稳定 | 见下 |
| 间隔下限 | 3 秒 | 小于 3 秒的间隔视为「连发」，交给 `floodRate` 处理 |
| 相对偏差上限 | 25% | 与 Acamar 的 `deviation_threshold = 0.25` 一致 |

**判定式**：设最近 5 个样本时间为 `t1 < t2 < t3 < t4 < t5`，
间隔 `d1 = t2-t1, d2 = t3-t2, d3 = t4-t3, d4 = t5-t4`，则命中当且仅当：

```
d1, d2, d3, d4 全部 ≥ 3 秒
且 dev(d1,d2) ≤ 0.25 且 dev(d2,d3) ≤ 0.25 且 dev(d3,d4) ≤ 0.25
其中 dev(a,b) = |a - b| / b
```

也就是：**连续三次「这一段和上一段差不多长」**。人打字的间隔抖动很大，
机器的定时器则非常准——这就是这个信号的价值。

### 7.2 命中后做什么

命中一次记 **+3 分**，作为新的评分信号 `periodicPattern` 参与累加与衰减
（半衰期与其它信号共用 `settings.halfLifeMinutes`）。

**为什么不用递减加分。** `Core/ScoreEngine.lua:59-65` 的 `diminishingPoints` 是为
「同一现象反复出现」设计的：第 2 次 2 分、第 3 次 1 分、第 4 次起 0.5 分。
周期采样每一次命中都是一条**独立的新消息**，不是同一现象的重复计数，
所以本设计取固定 +3 分（评审时从 +4 下调，取更保守的一档）。若日后更倾向
递减，改成 3 / 2 / 1 / 1… 只需改一行（见 §14）。

单条消息 5 分封顶（`Core/ScoreEngine.lua:19`）仍然生效：周期信号本身 3 分，
若同时命中其它信号，合计被压到 5 分。

按默认阈值 20 分算，采样要到第 5 条才攒够 4 个间隔并首次命中，之后每条
命中加 3 分，因此一个保持稳定节奏的玩家在第 11 条周期消息时被拦下
（3×7 = 21）。3 秒一条的节奏约 33 秒。

### 7.3 误报风险

周期模式是「看起来像机器」的证据，不是「确实是垃圾」的证据。可能误报的场景：

- 玩家在公共频道里每 30 秒回一句固定的话（「1」「收到」「好的」）。
- 玩家在喊话频道里做倒计时。

缓解手段：

- 私密频道（公会、队伍、团队、实例、官员、社区）整体豁免，不参与采样——
  团队频道里最常见的正是这种整齐的报数。
- 间隔下限 3 秒 + 连续三次稳定，把「人打字」排除在外：人连续三次间隔
  偏差都在 25% 以内的概率很低。
- 该信号只加分不直接拦，用户可以在过滤 tab 里看到「周期刷屏」这条原因，
  觉得不对就把阈值调高。

## 8. 消息精简与改写

### 8.1 适用范围

| 频道种类 | 是否精简 | 理由 |
|---|---|---|
| `general` / `zone` / `custom` / `say` / `yell` | 是 | 公共噪音，压缩收益大 |
| `whisper` | 否 | 密语内容有实际语义，压缩会让人误读 |
| `private` | 否 | 私密频道整体不检查 |

判定函数放 `Core/Policy.lua`（频道分类的唯一归属地）：

```lua
Policy.CONDENSABLE_KINDS = { general = true, zone = true, custom = true, say = true, yell = true }
function Policy.CanCondense(kind)
    return Policy.CONDENSABLE_KINDS[kind] == true
end
```

### 8.2 算法

对文本做 UTF-8 字符切分，用 KMP 前缀函数求**最小周期** `p`：

```
n = 字符数
p = n - pi[n]            -- 最小周期
k = floor(n / p)         -- 完整重复次数
head = 前 p 个字符
tail = 剩余 n - k*p 个字符（可为空）
```

输出 `head ×k`，尾部非空时追加 ` tail`。例如：

| 原文本 | 结果 |
|---|---|
| `刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏刷屏`（30 字） | `[精简] 刷屏 ×15` |
| `abcabcabcabcabcabcabcabcabcabc` + `XY` | `[精简] abc ×10 XY` |

**只处理整段重复。** 不是整段重复的文本一律不改写——一半改写一半保留，
读起来比原文更费劲。

**门槛**：字符数 ≥ 30。太短的文本压缩后信息量不划算（例如 3 个字的
「好的好的」压成「好的 ×2」没有意义）。30 这个数字定在 `Core/Behavior.lua` 里，
不做成设置项。

复杂度 O(n)：KMP 前缀函数一遍扫描，`head`/`tail` 拼装一遍。
比 Acamar 的 `remove_dups_tbl_fast`（`Modules/FilterProcessor.lua:2168-2229`，
三重嵌套、最坏 O(n³)）好两个数量级。

### 8.3 回传契约

改写要落到聊天框里，靠的是暴雪过滤框架的「第二个返回值起替换参数」机制
（`wow-ui-source-forever/Interface/AddOns/Blizzard_ChatFrameBase/Shared/ChatFrameFilters.lua:160-170`）：

```lua
if results[2] then
    transformedArguments = SafePack(SafeUnpack(results, 2));
end
```

框架会把 `results[2]` 起的所有值**整体**当成新的参数列表，所以回传的数量必须正好。

当前 `onChatEvent` 的签名只到 `arg12`（`API/ChatHook.lua:314`），要扩到 `arg14`：

| 参数 | 含义 | 来源 |
|---|---|---|
| `arg1` | 消息正文 | 被改写的目标 |
| `arg2` | 发送者 | 原样回传 |
| `arg3`–`arg10` | 语言、频道名、特殊标记、zoneChannelID、channelIndex、channelBaseName、languageID | 原样回传 |
| `arg11` | lineID | 原样回传 |
| `arg12` | senderGUID | 原样回传 |
| `arg13` | bnSenderID | 原样回传（漏掉会让战网密语玩家链接退化成纯文本） |
| `arg14` | isMobile | 原样回传 |

参数顺序以 `ChatFrameUtil.GetDecoratedSenderName` 为准
（`wow-ui-source-forever/Interface/AddOns/Blizzard_ChatFrameBase/Shared/ChatFrameUtil.lua:1076-1077`）。
ChatWarden 现有的 `arg7`/`arg9`/`arg11`/`arg12` 映射与之一致，不用改。

回传写法：

```lua
return false, condensedText, arg2, arg3, ..., arg14
```

`false` 表示「不丢弃这条消息」，`condensedText` 替换 `arg1`，其余 13 个参数原样回传，
合计 14 个替换值 + 1 个布尔值。框架最终
`return shouldDiscardMessage, SafeUnpack(transformedArguments)`，
参数个数与原消息一致。

改写只在**放行**的路径上发生。被拦下的消息不会走到这里。

### 8.4 这会打破一个既有不变量

`docs/architecture.md` 写的是「要么原样显示，要么完全拦截」。改写引入了第三种状态：
**显示的不是玩家原话**。

这是有意的取舍，配套措施：

- 开关**默认关闭**，老用户升级后行为不变。
- 改写后的文本带 `[精简] ` 前缀，让「这句话被改过」在界面上是显式的。
- 前缀与格式串都放在 `API/Locale.lua`，Core 层不持有界面文本。

## 9. 设置项

| 键 | 类型 | 默认 | 范围 | 界面文案 |
|---|---|---|---|---|
| `minIntervalSamePlayer` | number | 3 | 0–60 秒，步长 1，0 = 关闭 | 「同玩家最小间隔」 |
| `condenseEnabled` | boolean | false | — | 「精简重复内容」 |

两个键都进 `db.settings`，由 `Core/Storage.lua` 的 `EnsureDefaults` 幂等补齐
（`Core/Storage.lua:201-279`）。**不需要 bump 存档版本号**——现有归一化逻辑就是
版本无关的（`Core/Storage.lua:97-99` 的注释说明了原因）。

界面注册在「常规」分类下（`API/SettingsPanel.lua:254-266`）：

```lua
registerToggle(category, "condenseEnabled", L.TOGGLE_CONDENSE, L.TOGGLE_CONDENSE_TOOLTIP, false)
registerSlider(category, "minIntervalSamePlayer", L.SLIDER_MIN_INTERVAL, L.SLIDER_MIN_INTERVAL_TOOLTIP,
    0, 60, 1, 3, sliderValueFormatter(L.SLIDER_VALUE_MIN_INTERVAL))
```

新增文案（`API/Locale.lua`）：

| 键 | 值 |
|---|---|
| `L.TOGGLE_CONDENSE` | `精简重复内容` |
| `L.TOGGLE_CONDENSE_TOOLTIP` | `把整段重复的发言压缩成一行摘要。只影响公共频道与喊话。` |
| `L.SLIDER_MIN_INTERVAL` | `同玩家最小间隔` |
| `L.SLIDER_MIN_INTERVAL_TOOLTIP` | `同一玩家两次发言的最小间隔秒数。被拦下的发言不刷新计时。0 表示关闭。` |
| `L.SLIDER_VALUE_MIN_INTERVAL` | `%d 秒` |
| `L.REASON_INTERVAL` | `间隔过短` |
| `L.CONDENSE_PREFIX` | `[精简] ` |
| `L.CONDENSE_REPEAT_FMT` | `%s ×%d` |
| `L.SIGNAL_NAMES.periodicPattern` | `周期刷屏` |

## 10. 接口契约

### `Core/Behavior.lua`（新增）

```lua
-- 全部函数都是纯逻辑：时间与外部状态由参数传入。
ns.Behavior = {}

-- 该玩家该频道的消息节奏。返回 true 表示「当前处于稳定周期中」。
function Behavior.Sample(now, senderKey, channelKey) -> boolean

-- 该玩家是否触发了最小间隔。minInterval <= 0 时恒返回 false。
function Behavior.CheckInterval(now, senderKey, minInterval) -> boolean

-- 记录一次放行，作为间隔计时的起点。
function Behavior.MarkAccepted(now, senderKey)

-- 文本精简。不可精简时返回 nil，否则返回 { head = string, count = number, tail = string }。
function Behavior.Condense(text) -> table | nil

-- 清空全部行为状态（客户端重启即自然清空；此函数供测试与将来的手动重置使用）。
function Behavior.Reset()
```

### `Core/ScoreEngine.lua`（改动）

- `ScoreEngine.SIGNAL_KINDS` 增加 `periodicPattern = true`（`Core/ScoreEngine.lua:8-15`）。
- `ScoreEngine.Evaluate(engine, entry, message, now)` 读取 `message.periodic`，
  为真时 `addSignal("periodicPattern", 3)`（在 `Core/ScoreEngine.lua:356` 附近）。
  `message` 表新增字段是向后兼容的：现有调用方（`API/ChatHook.lua:265`、
  `ChatWarden.lua:116`）传的 `{ text = ... }` 不带该字段即为假。

### `API/ChatHook.lua`（改动）

- `ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now, behavior)`
  增加第 8 个可选参数 `behavior`：
  ```lua
  behavior = {
      now = <单调浮点时钟>,       -- 行为计时用的当前时刻
      channelKey = <string>,     -- event .. "|" .. tostring(arg9)
      periodic = <boolean>,      -- 本次消息是否处于稳定周期中
  }
  ```
  `behavior` 为 nil 时，行为规则整体不启用（间隔不判定、不加周期信号）。
  这条约定让既有的离线测试不需要改动。
- `ChatHook.BehaviorNow()`：返回 `GetTime()`（不存在时退回 `time()`）。
- `onChatEvent` 的签名从 `arg1..arg12` 扩到 `arg1..arg14`，
  并在放行路径上返回改写后的参数。

### `Core/Policy.lua`（改动）

- 新增 `Policy.CONDENSABLE_KINDS` 与 `Policy.CanCondense(kind)`。

## 11. 改动清单

| 文件 | 改动 | 性质 |
|---|---|---|
| `Core/Behavior.lua` | 新增：间隔计时、节奏采样、文本精简 | 新文件 |
| `Core/Policy.lua` | 新增 `CONDENSABLE_KINDS` / `CanCondense` | 小改 |
| `Core/ScoreEngine.lua` | 新增 `periodicPattern` 信号种类；`Evaluate` 读取 `message.periodic` | 小改 |
| `Core/Storage.lua` | `DEFAULT_SETTINGS` 增加两个键；`EnsureDefaults` 归一化 | 小改 |
| `API/Locale.lua` | 新增 8 条文案 + 1 个信号显示名 | 小改 |
| `API/ChatHook.lua` | `BuildDecision` 加参数与间隔判定；`onChatEvent` 扩到 arg14 并回传改写 | 中改 |
| `API/SettingsPanel.lua` | 注册 1 个开关 + 1 个滑块 | 小改 |
| `ChatWarden.toc` | 加载 `Core\Behavior.lua` | 小改 |
| `tests/test_behavior.lua` | 新增：行为层单元测试 | 新文件 |
| `tests/test_chathook.lua` | 扩展：间隔判定与周期信号 | 小改 |
| `docs/architecture.md` | 补判定链的新三步 | 文档 |

`Core/Behavior.lua` 在 `.toc` 里的位置：放在 `Core\ScoreEngine.lua` 之后、
`API\Locale.lua` 之前（它不依赖任何模块，但保持 Core 在 API 之前的既有分组）。

## 12. 测试计划

### `tests/test_behavior.lua`（新增）

采样：

| 用例 | 输入 | 期望 |
|---|---|---|
| 样本不足 | 4 个样本 | 不命中 |
| 等间隔 | 间隔 10/10/10/10 | 命中 |
| 抖动 | 间隔 10/13/9/20 | 不命中 |
| 间隔过短 | 间隔 2/2/2/2 | 不命中（小于 3 秒下限） |
| 样本过期 | 首个样本距今 400 秒 | 该样本被丢弃，重新累计 |
| 频道隔离 | 同一玩家两个频道分别采样 | 互不影响 |
| 玩家隔离 | 两个玩家同频道采样 | 互不影响 |

间隔：

| 用例 | 输入 | 期望 |
|---|---|---|
| 无历史 | 首次调用 | 不命中 |
| 间隔不足 | 上次放行于 t0，t0+2，阈值 3 | 命中 |
| 间隔足够 | 上次放行于 t0，t0+3，阈值 3 | 不命中 |
| 阈值关闭 | 阈值 0 | 恒不命中 |
| 被拦不刷新 | 命中后不调 `MarkAccepted`，再等 1 秒仍命中 | 命中 |

精简：

| 用例 | 输入 | 期望 |
|---|---|---|
| 太短 | 6 个字 | nil |
| 中文整段重复 | 15 个「刷屏」 | `{ head = "刷屏", count = 15, tail = "" }` |
| 带尾部 | `abc` × 10 + `XY` | `{ head = "abc", count = 10, tail = "XY" }` |
| 无重复 | 30 个不重复字符 | nil |
| 字符计数 | 15 个中文字（45 字节） | 判定为 15 字，不是 45 字节 |

### `tests/test_chathook.lua`（扩展）

- `BuildDecision` 传 `behavior`：`interval` 命中时返回的拦截原因是 `interval`。
- `BuildDecision` 传 `behavior` 且 `periodic = true`：结果里的 `signals` 含
  `periodicPattern`，分值增加 3。
- `BuildDecision` 不传 `behavior`：行为规则不启用，既有断言不受影响。

### 现有测试

`lua5.1 tests/run.lua` 必须仍然全绿（当前 319 项断言）。

## 13. 风险与取舍

| 风险 | 说明 | 缓解 |
|---|---|---|
| 3 秒间隔误伤正常玩家 | 同一玩家连续发两条（哪怕内容不同）会被拦 | 阈值可调；默认 3 秒是用户选定值；被拦原因在过滤 tab 里可见 |
| 周期信号误报 | 整齐报数的玩家可能被加分 | 只加分不拦；私密频道不采样；需连续三次稳定才命中 |
| 改写丢失信息 | 显示的不是玩家原话 | 默认关闭；带 `[精简] ` 前缀；尾部一定保留 |
| 改写影响其它过滤器 | 改写后的文本会传给后续过滤器 | 这是框架的既定语义（`ChatFrameFilters.lua:160-167`），暴雪自己的过滤器也在同一条链上 |
| `GetTime()` 与 `time()` 两套时钟 | 行为计时与评分时间不同源 | 行为状态不跨会话，两套时钟各自自洽；函数名区分（`Now` / `BehaviorNow`） |
| `arg13` 漏传 | 战网密语的玩家链接会退化成纯文本 | 回传时完整带 `arg2..arg14`；`tests/` 里加断言校验回传个数 |

## 14. 评审决议与剩余可选项

设计稿评审通过，以下四项在评审时定案：

1. **周期信号固定 +3 分**（§7.2）。理由是每次命中都是一条独立的新消息；
   从初稿的 +4 下调到 +3，取更保守的一档。
2. **精简只覆盖公共频道**（§8.1）。密语与队伍、团队、公会等私密频道保持原话。
3. **最小间隔默认 3 秒**（§6）。阈值可在设置面板里调 0–60 秒，0 表示关闭。
4. **不加 `/cw reset behavior` 命令**。行为状态本来就会随重启清空。

仍可日后调整，且都只需改一行或一处配置：

- 周期信号改成递减 3 / 2 / 1：改 `Core/ScoreEngine.lua` 里的 `addSignal` 参数。
- 精简放开到密语：在 `Policy.CONDENSABLE_KINDS` 里加 `whisper = true`。
- 间隔默认值改 0（关闭）或 5 秒：改 `Core/Storage.lua` 的 `DEFAULT_SETTINGS`。

## 15. 落地顺序建议

1. `Core/Behavior.lua` + `tests/test_behavior.lua`（纯逻辑，可独立验证）。
2. 最小间隔：`Core/Storage.lua`、`API/Locale.lua`、`API/SettingsPanel.lua`、
   `API/ChatHook.lua` 的 `BuildDecision`。
3. 周期采样：`Core/ScoreEngine.lua` 的新信号 + `API/ChatHook.lua` 的采样调用。
4. 消息精简：`Core/Policy.lua`、`API/Locale.lua`、`API/ChatHook.lua` 的
   `onChatEvent` 回传。
5. 补 `docs/architecture.md` 的判定链与 `tests/ingame/verify.lua` 的走查项。

前四步可以分成两个提交：行为判定（2、3）一个，显示改写（4）一个。

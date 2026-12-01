# 同玩家最小间隔、周期采样识别、消息精简与改写 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 给 ChatWarden 加上三项 Acamar 独有、ChatWarden 目前没有的能力——同玩家最小间隔（硬拦截）、周期采样识别（第 7 类评分信号）、消息精简与改写（显示层改写）。三项能力互相独立、分别开关，且全部落在可离线断言的纯逻辑层。

**架构：** 新增 `Core/Behavior.lua` 作为会话级行为状态模块（间隔计时、节奏采样、文本精简），时间与外部状态一律由参数传入，不读时钟、不读存档、不碰游戏 API；`Core/ScoreEngine.lua` 增加 `periodicPattern` 信号种类；`API/ChatHook.lua` 在判定链里插入「采样 → 间隔判定 → 放行后刷新」三步，并在放行路径上把改写后的文本按暴雪过滤器的参数替换契约回传。行为状态只存在于内存，不落存档；只有两个设置项进 `db.settings`。

**技术栈：** Lua 5.1（魔兽世界沙箱，无 `io`/`os`/`require`/`loadfile`）、暴雪 `ChatFrameUtil.AddMessageEventFilter` 过滤器框架、暴雪原生 `Settings.RegisterVerticalLayoutCategory` 设置面板、`tests/harness.lua` 离线断言（`lua5.1 tests/run.lua`）。

**规格：** `docs/superpowers/specs/2026-12-01-interval-periodic-condense-design.md`

## 全局约束

每一条都来自仓库既有约定，违反即视为实现缺陷（不是风格偏好）：

- **Core 层禁止游戏标识符。** `Core/` 里不得出现 `CreateFrame`、`GetTime`、`time(`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry`，也不得用 `os.time`、`io`、`require`（`docs/architecture.md:31`）。因此 `Core/Behavior.lua` 的时间一律由参数传入。
- **Core 模块之间互不依赖。** 每个 Core 文件只在自己的 `addonNS` 上挂一个名字（`Core/Policy.lua:78-83` 是范式）。`Core/Behavior.lua` 必须自带 UTF-8 切分，不复用 `Core/ScoreEngine.lua` 的 `SplitChars`。
- **界面文本只加到 `API/Locale.lua`**，其它文件不硬编码中文（`docs/architecture.md:88`）。
- **存档归一化幂等且与版本无关。** 新设置项只写进 `Core/Storage.lua:63-73` 的 `DEFAULT_SETTINGS`，`EnsureDefaults`（`Core/Storage.lua:222-236`）会自动补齐；**不 bump `CURRENT_VERSION`**。
- **Lua 5.1 方言。** 用 `unpack`（不是 `table.unpack`）、不用 `//`、不用 `goto`、不用位运算。
- **离线测试基线。** `lua5.1 tests/run.lua` 当前输出 `PASS: 319 项断言全部通过`；任何一步之后都不得出现 FAIL。新增测试文件必须同时加进 `tests/run.lua:7-15` 的 `TEST_FILES`。
- **提交粒度 = 一个任务一次提交**，提交信息沿用仓库风格：`feat:` / `test:` / `fix:` / `docs:` + 中文描述（见 `git log --oneline`）。

## 审查重点

规格容易写对、但实现容易写错的五处，逐条对照检查：

1. **回传参数个数与 nil 位置。** 暴雪框架 `ChatFrameFilters.lua:165-167` 用 `SafePack(SafeUnpack(results, 2))` **整体**替换参数列表，`SafeUnpack` 按 `tbl.n` 解包（`TableUtil.lua:414-423`）。回传少于 14 个值会让 `arg13`（bnSenderID）、`arg14`（isMobile）变 nil，战网密语的玩家链接退化成纯文本。回传多于 14 个会多出参数。**必须恰好 14 个。**
2. **被拦下的消息不能刷新间隔计时器。** 计时语义是「上次放行」（规格 §6.2）。若命中后仍调 `MarkAccepted`，持续刷屏的玩家每条都被刷新成「刚刚放行」，限流等于不存在——每条只拦第二条、其余全放行。
3. **周期样本不能跨玩家、跨频道串味。** 样本键必须是 `(玩家, 频道)`，不是只按玩家。一个玩家的整齐节奏不能让另一个玩家命中周期信号。
4. **精简只处理整段重复，且不能改写私密与密语。** `whisper`（密语）与 `private`（公会/队伍/团队/实例/官员/社区）内容有实际语义，压成「×N」会让人误读队友的话；非整段重复的文本一律不改写。
5. **改写不能短于原文。** 命中重复但压缩后反而更长时必须放弃改写——否则「改写」会凭空拉长消息。

## 任务 1：行为层骨架与最小间隔

**文件：**
- 新建 `Core/Behavior.lua`
- 新建 `tests/test_behavior.lua`
- 改 `tests/run.lua`（挂进 `TEST_FILES`）
- 改 `ChatWarden.toc`（加载 `Core\Behavior.lua`）
- 改 `ChatWarden.lua`（`ns.Behavior` 兜底）

### 步骤 1：先写失败测试

新建 `tests/test_behavior.lua`：

```lua
-- 覆盖 Core/Behavior.lua 的行为状态：最小间隔、节奏采样、文本精简。
-- 纯逻辑：时间由参数传入，测试里直接用数字当时间戳。
local H = require("tests.harness")

local Behavior = H.loadModule("Core/Behavior.lua")

-- ---------- 最小间隔 ----------

local function testNoHistoryNeverTriggers()
    Behavior.Reset()
    H.assertFalse(Behavior.CheckInterval(1000, "张三-甲", 3),
        "没有历史记录时不应触发间隔")
end

local function testIntervalTooShortTriggers()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertTrue(Behavior.CheckInterval(1002, "张三-甲", 3),
        "距上次放行 2 秒（阈值 3）应触发间隔")
end

local function testIntervalLongEnoughPasses()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1003, "张三-甲", 3),
        "距上次放行 3 秒（阈值 3）不应触发间隔")
end

local function testZeroThresholdDisabled()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1001, "张三-甲", 0),
        "阈值为 0 时应关闭该规则")
end

local function testBlockedMessageDoesNotRefreshTimer()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertTrue(Behavior.CheckInterval(1002, "张三-甲", 3), "首次应触发")
    -- 命中后不调 MarkAccepted：计时器仍停在 1000
    H.assertTrue(Behavior.CheckInterval(1003, "张三-甲", 3),
        "被拦下的消息不刷新计时器，1 秒后仍应触发")
end

local function testIntervalIsPerPlayer()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1001, "李四-甲", 3),
        "其它玩家的计时器不应受影响")
end
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `加载测试文件失败: tests.test_behavior`（`Core/Behavior.lua` 还不存在）。**看到失败再往下写。**

### 步骤 3：实现 `Core/Behavior.lua`

```lua
-- 行为状态：同玩家最小间隔、消息节奏采样、文本精简。
-- 纯逻辑：时间由调用方传入，不读时钟、不读存档、不调用游戏 API，
-- 因此可以像 Core/ScoreEngine.lua 一样离线跑断言。
-- 状态只存在于内存（会话级），不写存档——
-- 理由见 docs/superpowers/specs/2026-12-01-interval-periodic-condense-design.md 第 4 节。
local M = {}

local Behavior = M

-- 每个玩家最后一次被「放行」的时刻（单调浮点时钟）。
local lastAccepted = {}

-- 该玩家是否触发了最小间隔。
-- minInterval <= 0 表示关闭该规则；没有历史记录时不触发。
function Behavior.CheckInterval(now, senderKey, minInterval)
    if type(minInterval) ~= "number" or minInterval <= 0 then
        return false
    end
    local last = lastAccepted[senderKey]
    if last == nil then
        return false
    end
    return (now - last) < minInterval
end

-- 记录一次放行，作为该玩家间隔计时的起点。
-- 被拦下的消息不应调用它：被拒绝的消息不消耗配额。
function Behavior.MarkAccepted(now, senderKey)
    lastAccepted[senderKey] = now
end

-- 清空全部行为状态（客户端重启即自然清空；供测试与将来的手动重置使用）。
function Behavior.Reset()
    lastAccepted = {}
end

local _, addonNS = ...
if addonNS then
    addonNS.Behavior = M
end

return M
```

### 步骤 4：把测试文件挂进 `tests/run.lua`

在 `tests/run.lua:7-15` 的 `TEST_FILES` 里，`"tests.test_scoreengine",` 之后加一行：

```lua
    "tests.test_behavior",
```

### 步骤 5：加载顺序与引导兜底

- `ChatWarden.toc`：在 `Core\ScoreEngine.lua` 之后、`Core\Policy.lua` 之前加一行 `Core\Behavior.lua`（Core 组内保持「被依赖者在前」的习惯；Behavior 不依赖任何模块，放在 Core 组任意位置都能工作）。
- `ChatWarden.lua`：在 `ns.ScoreEngine = ns.ScoreEngine or {}` 之后加一行 `ns.Behavior = ns.Behavior or {}`（与 `ChatWarden.lua:10-14` 的兜底风格一致）。

### 步骤 6：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 326 项断言全部通过`（319 + 7），退出码 0。

### 步骤 7：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/Behavior.lua tests/test_behavior.lua tests/run.lua ChatWarden.toc ChatWarden.lua && git commit -m "feat(core): 新增行为状态模块，记录同玩家最小间隔"
```

## 任务 2：周期采样

**文件：** 改 `Core/Behavior.lua`、改 `tests/test_behavior.lua`

### 步骤 1：先写失败测试

追加到 `tests/test_behavior.lua`（放在「最小间隔」那组之后）：

```lua
-- ---------- 周期采样 ----------

-- 往采样器里灌一组时间戳，返回最后一次调用的结果
local function feed(times, senderKey, channelKey)
    senderKey = senderKey or "张三-甲"
    channelKey = channelKey or "CHAT_MSG_CHANNEL|综合"
    local result = false
    for _, t in ipairs(times) do
        result = Behavior.Sample(t, senderKey, channelKey)
    end
    return result
end

local function testSampleNeedsFiveTimestamps()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 20, 30 }), "4 个样本（3 个间隔）不应命中")
end

local function testSampleHitsOnSteadyRhythm()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "等间隔 10 秒应命中")
end

local function testSampleRejectsJitter()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 23, 32, 52 }), "抖动明显的节奏不应命中")
end

local function testSampleRejectsTooFast()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 2, 4, 6, 8 }), "间隔小于 3 秒属于连发，不应由周期规则命中")
end

local function testSampleDropsExpiredTimestamps()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 20, 30 }), "4 个样本不应命中")
    -- 第 5 个样本到来时，300 秒窗口外的旧样本应被丢弃，节奏重新累计
    H.assertFalse(feed({ 400 }), "窗口外的旧样本应被丢弃，节奏重新累计")
end

local function testSampleIsolatesChannels()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "综合频道应命中")
    H.assertFalse(feed({ 0 }, "张三-甲", "CHAT_MSG_CHANNEL|其它"),
        "另一频道应独立累计，不能借用别的频道的样本")
end

local function testSampleIsolatesPlayers()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "张三-甲应命中")
    H.assertFalse(feed({ 0 }, "李四-甲", "CHAT_MSG_CHANNEL|综合"),
        "其它玩家应独立累计，不能借用别的玩家的样本")
end
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `加载测试文件失败: tests.test_behavior`（`Behavior.Sample` 不存在，调用它会直接报错中断）。

### 步骤 3：实现 `Behavior.Sample`

在 `Core/Behavior.lua` 的 `function Behavior.Reset()` **之前**插入下面这段：

```lua
-- 样本窗口（秒）：超过窗口的样本直接丢弃
local SAMPLE_WINDOW = 300
-- 每组最多保留的样本数
local SAMPLE_LIMIT = 6
-- 间隔下限（秒）：小于它算「连发」，交给 ScoreEngine 的 floodRate 处理
local SAMPLE_MIN_INTERVAL = 3
-- 相邻间隔的相对偏差上限，与 Acamar 的 deviation_threshold 一致
local DEVIATION_LIMIT = 0.25

-- 每个 (玩家, 频道) 的最近消息时间戳
local samples = {}

-- 相对偏差：|a-b| / b
local function deviation(a, b)
    if b <= 0 then
        return math.huge
    end
    return math.abs(a - b) / b
end

-- 采样并判断当前是否处于稳定周期。
-- 返回 true 表示节奏稳定（连续三个间隔彼此相近，且都不短于 3 秒）。
function Behavior.Sample(now, senderKey, channelKey)
    local key = senderKey .. "\0" .. channelKey
    local times = samples[key]
    if not times then
        times = {}
        samples[key] = times
    end

    -- 丢掉窗口外的样本
    local kept = {}
    for i = 1, #times do
        if now - times[i] <= SAMPLE_WINDOW then
            kept[#kept + 1] = times[i]
        end
    end
    times = kept
    times[#times + 1] = now
    -- 只保留最近 SAMPLE_LIMIT 个样本
    while #times > SAMPLE_LIMIT do
        table.remove(times, 1)
    end
    samples[key] = times

    -- 需要 5 个样本，也就是 4 个间隔
    if #times < 5 then
        return false
    end

    local d1 = times[2] - times[1]
    local d2 = times[3] - times[2]
    local d3 = times[4] - times[3]
    local d4 = times[5] - times[4]
    if d1 < SAMPLE_MIN_INTERVAL or d2 < SAMPLE_MIN_INTERVAL
        or d3 < SAMPLE_MIN_INTERVAL or d4 < SAMPLE_MIN_INTERVAL then
        return false
    end

    return deviation(d1, d2) <= DEVIATION_LIMIT
        and deviation(d2, d3) <= DEVIATION_LIMIT
        and deviation(d3, d4) <= DEVIATION_LIMIT
end
```

并把 `Reset` 改成：

```lua
function Behavior.Reset()
    lastAccepted = {}
    samples = {}
end
```

### 步骤 4：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 336 项断言全部通过`（326 + 10），退出码 0。

### 步骤 5：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/Behavior.lua tests/test_behavior.lua && git commit -m "feat(core): 行为层新增周期采样，识别稳定刷屏节奏"
```

## 任务 3：文本精简

**文件：** 改 `Core/Behavior.lua`、改 `tests/test_behavior.lua`

**算法说明（与规格 §8.2 有出入，实现时以本节为准）：** 规格写的是「KMP 前缀函数求最小周期」。但规格给的例子 `abc×10 + "XY"` 用「整串最小周期」算不出来（整串最小周期是 32，答案是 3）。实际实现改为：**候选周期枚举**——从小到大试候选周期 `d`（上限 16），取 `k = floor(n/d)`，检查前 `k*d` 个字符是否恰为 `d` 字符的完整重复；第一个成立的 `d` 即为答案，其余字符作为尾部。复杂度 `O(16n)`，候选上限是常量，因此仍是线性。

### 步骤 1：先写失败测试

追加到 `tests/test_behavior.lua`：

```lua
-- ---------- 文本精简 ----------

local function repeatText(unit, times)
    local parts = {}
    for i = 1, times do
        parts[i] = unit
    end
    return table.concat(parts)
end

local function testCondenseRejectsShortText()
    Behavior.Reset()
    H.assertNil(Behavior.Condense("短短短短"), "少于 30 个字符不值得压缩")
end

local function testCondenseChineseRepetition()
    Behavior.Reset()
    local result = Behavior.Condense(repeatText("刷屏", 15))
    H.assertNotNil(result, "整段重复的中文应被压缩")
    H.assertEqual(result.head, "刷屏", "重复单元应是「刷屏」")
    H.assertEqual(result.count, 15, "重复次数应是 15")
    H.assertEqual(result.tail, "", "没有尾部")
end

local function testCondenseKeepsTail()
    Behavior.Reset()
    local result = Behavior.Condense(repeatText("abc", 10) .. "XY")
    H.assertNotNil(result, "带尾部的重复文本应被压缩")
    H.assertEqual(result.head, "abc", "重复单元应是 abc")
    H.assertEqual(result.count, 10, "重复次数应是 10")
    H.assertEqual(result.tail, "XY", "尾部应原样保留")
end

local function testCondenseRejectsNonRepeatingText()
    Behavior.Reset()
    -- 36 个互不相同的字符：任何周期都不可能重复，必然不改写
    H.assertNil(Behavior.Condense("abcdefghijklmnopqrstuvwxyz0123456789"),
        "没有整段重复的文本不应被改写")
end

local function testCondenseCountsUnitsNotBytes()
    Behavior.Reset()
    local text = repeatText("刷屏", 15)
    H.assertEqual(string.len(text), 90, "前置条件：15 组「刷屏」共 30 个字、90 字节")
    local result = Behavior.Condense(text)
    H.assertEqual(result.count, 15, "次数应按重复单元的个数算，而不是字节数")
end
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `加载测试文件失败: tests.test_behavior`（`Behavior.Condense` 不存在）。

### 步骤 3：实现 `Behavior.Condense`

在 `Core/Behavior.lua` 的 `function Behavior.Reset()` **之前**插入：

```lua
-- 少于这么多字符不值得压缩（压缩后的前缀与计数会吃掉收益）
local CONDENSE_MIN_LENGTH = 30
-- 候选周期上限：超过这个长度的重复单元不压缩（压缩后几乎不省空间）
local CONDENSE_MAX_PERIOD = 16

-- 按 UTF-8 切分字符（Core 层自带，不依赖 ScoreEngine）
local function utf8Chars(text)
    local chars = {}
    local i = 1
    local n = #text
    while i <= n do
        local b = string.byte(text, i)
        local len = 1
        if b >= 240 then
            len = 4
        elseif b >= 224 then
            len = 3
        elseif b >= 192 then
            len = 2
        end
        chars[#chars + 1] = string.sub(text, i, i + len - 1)
        i = i + len
    end
    return chars
end

-- 把整段重复的文本压成「重复单元 + 次数 + 尾部」。
-- 只处理整段重复：不是整段重复的文本一律不改写。
-- 不可压缩时返回 nil，否则返回 { head = string, count = number, tail = string }。
function Behavior.Condense(text)
    if type(text) ~= "string" then
        return nil
    end
    local chars = utf8Chars(text)
    local n = #chars
    if n < CONDENSE_MIN_LENGTH then
        return nil
    end

    for d = 1, CONDENSE_MAX_PERIOD do
        local k = math.floor(n / d)
        if k < 2 then
            break
        end
        local repeated = true
        for i = d + 1, k * d do
            if chars[i] ~= chars[i - d] then
                repeated = false
                break
            end
        end
        if repeated then
            local head = {}
            for i = 1, d do
                head[i] = chars[i]
            end
            local tail = {}
            for i = k * d + 1, n do
                tail[#tail + 1] = chars[i]
            end
            return {
                head = table.concat(head),
                count = k,
                tail = table.concat(tail),
            }
        end
    end

    return nil
end
```

### 步骤 4：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 349 项断言全部通过`（336 + 13），退出码 0。

### 步骤 5：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/Behavior.lua tests/test_behavior.lua && git commit -m "feat(core): 行为层新增整段重复文本精简"
```

## 任务 4：设置项与文案

**文件：** 改 `Core/Storage.lua`、改 `API/Locale.lua`、改 `tests/test_storage.lua`

### 步骤 1：先写失败测试

在 `tests/test_storage.lua` 末尾追加（沿用该文件已有的 `Storage` 局部变量名）：

```lua
-- ---------- 新增设置项 ----------

local function testBehaviorSettingsHaveDefaults()
    local db = {}
    Storage.EnsureDefaults(db)
    H.assertEqual(db.settings.minIntervalSamePlayer, 3, "同玩家最小间隔默认 3 秒")
    H.assertEqual(db.settings.condenseEnabled, false, "精简默认关闭")
end

local function testBehaviorSettingsAreIdempotent()
    local db = {}
    Storage.EnsureDefaults(db)
    db.settings.minIntervalSamePlayer = 10
    Storage.EnsureDefaults(db)
    H.assertEqual(db.settings.minIntervalSamePlayer, 10, "已有设置不应被默认值覆盖")
end
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `FAIL: 2 项失败, 350 项通过`（`minIntervalSamePlayer` 与 `condenseEnabled` 都是 nil）。

### 步骤 3：加默认值

`Core/Storage.lua:63-73` 的 `DEFAULT_SETTINGS` 末尾加两行：

```lua
    minIntervalSamePlayer = 3,
    condenseEnabled = false,
```

`EnsureDefaults` 不需要改：`Core/Storage.lua:222-236` 会把缺失的标量键补上（`db.settings[key] == nil` 才补），所以幂等且不需要 bump `CURRENT_VERSION`。

### 步骤 4：加文案

`API/Locale.lua` 里补这些键（开关类放在 `L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP` 之后，滑块类放在 `L.SLIDER_LOG_LIMIT_TOOLTIP` 之后，数值格式放在 `L.SLIDER_VALUE_LOG_LIMIT` 之后，信号名放进 `L.SIGNAL_NAMES`）：

```lua
L.TOGGLE_CONDENSE = "精简重复内容"
L.TOGGLE_CONDENSE_TOOLTIP = "把整段重复的发言压缩成一行摘要。只影响公共频道与喊话。"
L.SLIDER_MIN_INTERVAL = "同玩家最小间隔"
L.SLIDER_MIN_INTERVAL_TOOLTIP = "同一玩家两次发言的最小间隔秒数。被拦下的发言不刷新计时。0 表示关闭。"
L.SLIDER_VALUE_MIN_INTERVAL = "%d 秒"
L.REASON_INTERVAL = "间隔过短"
L.CONDENSE_PREFIX = "[精简] "
L.CONDENSE_REPEAT_FMT = "%s ×%d"
```

`L.SIGNAL_NAMES` 表里加一行：

```lua
    periodicPattern = "周期刷屏",
```

### 步骤 5：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 352 项断言全部通过`（349 + 3），退出码 0。

### 步骤 6：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/Storage.lua API/Locale.lua tests/test_storage.lua && git commit -m "feat(settings): 新增最小间隔与精简重复内容两个设置项"
```

## 任务 5：判定链接入最小间隔

**文件：** 改 `API/ChatHook.lua`、改 `tests/test_chathook.lua`

### 步骤 1：先写失败测试

`tests/test_chathook.lua` 顶部的 ns 注入块里加一行（`ns.ScoreEngine = ...` 之后）：

```lua
ns.Behavior = H.loadModule("Core/Behavior.lua")
```

`ns.Locale` 字典里加一行：

```lua
    REASON_INTERVAL = "间隔过短",
```

在文件末尾（现有用例调用序列之后）追加：

```lua
-- ---------- 同玩家最小间隔 ----------

local function intervalSettings()
    local settings = decisionSettings()
    settings.minIntervalSamePlayer = 3
    return settings
end

local function testIntervalBlocksSecondMessage()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    local second = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1002,
        { now = 1002 })
    H.assertNotNil(second, "2 秒内的第二条应被拦")
    if second then
        H.assertEqual(second.reasonKey, "interval", "原因应为间隔过短")
        H.assertEqual(second.reason, "间隔过短", "拦截原因文案应来自 Locale")
    end
end

local function testIntervalPassesAfterThreshold()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    H.assertNil(ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1003,
        { now = 1003 }), "满 3 秒后不应再被拦")
end

local function testIntervalDisabledByZero()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    settings.minIntervalSamePlayer = 0
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    H.assertNil(ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1001,
        { now = 1001 }), "阈值为 0 时不应拦截")
end

local function testIntervalOffWhenBehaviorIsAbsent()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    H.assertNil(ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1001),
        "不传 behavior 时行为规则整体不启用")
end

testIntervalBlocksSecondMessage()
testIntervalPassesAfterThreshold()
testIntervalDisabledByZero()
testIntervalOffWhenBehaviorIsAbsent()
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `FAIL: 1 项失败, 352 项通过`——`BuildDecision` 还不认第 8 个参数，间隔判定不存在，第二条消息不会被拦。

### 步骤 3：`API/ChatHook.lua` 加行为时钟

在 `ChatHook.Now()` 附近加：

```lua
-- 行为计时用的单调时钟。GetTime() 是客户端启动以来的秒数，
-- 不会被系统时间回拨影响；取不到时退回 time()。
function ChatHook.BehaviorNow()
    if type(GetTime) == "function" then
        return GetTime()
    end
    return time()
end
```

### 步骤 4：`BuildDecision` 加第 8 个参数与间隔判定

把 `API/ChatHook.lua:249` 的签名改成：

```lua
function ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now, behavior)
```

在关键词分支（`API/ChatHook.lua:280-283`）之后、分值分支（`:285`）之前插入：

```lua
    -- 同玩家最小间隔：比分值更容易解释「为什么这条被拦」。
    -- behavior 为 nil 时行为规则整体不启用（既有调用方与离线测试不受影响）。
    if behavior and behavior.now and settings.minIntervalSamePlayer
        and settings.minIntervalSamePlayer > 0
        and ns.Behavior.CheckInterval(behavior.now, senderKey, settings.minIntervalSamePlayer) then
        return makeDecision(kind, senderKey, displayName, text,
            ns.Locale.REASON_INTERVAL, "interval", score)
    end
```

### 步骤 5：`onChatEvent` 传入行为时间并刷新放行时间

`API/ChatHook.lua:363` 改成：

```lua
    local behaviorNow = ChatHook.BehaviorNow()
    local decision = ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now,
        { now = behaviorNow })
    if decision then
        ChatHook.NotifyDecisions(decision)
        return true
    end

    -- 放行：刷新「上次放行时间」，作为间隔计时的起点。
    -- 被拦下的消息走不到这里，所以被拒绝的消息不消耗配额。
    ns.Behavior.MarkAccepted(behaviorNow, senderKey)
```

### 步骤 6：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 358 项断言全部通过`（352 + 6），退出码 0。

### 步骤 7：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add API/ChatHook.lua tests/test_chathook.lua && git commit -m "feat(chat): 判定链接入同玩家最小间隔，命中时给出可解释的原因"
```

## 任务 6：周期采样接入评分

**文件：** 改 `Core/ScoreEngine.lua`、改 `API/ChatHook.lua`、改 `tests/test_scoreengine.lua`、改 `tests/test_chathook.lua`

### 步骤 1：先写失败测试

`tests/test_scoreengine.lua` 末尾追加：

```lua
-- ---------- 周期刷屏信号 ----------

local function testPeriodicSignalAddsThreePoints()
    local engine = ScoreEngine.New()
    ScoreEngine.SetConfig(engine, { threshold = 99, halfLifeMinutes = 30 })
    local entry = { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
    local result = ScoreEngine.Evaluate(engine, entry, { text = "第一条", periodic = true }, 100)
    H.assertEqual(result.score, 3, "周期信号应加 3 分")
    H.assertEqual(result.signals[1].kind, "periodicPattern", "信号种类应为 periodicPattern")
end

local function testWithoutPeriodicFlagNoSignal()
    local engine = ScoreEngine.New()
    ScoreEngine.SetConfig(engine, { threshold = 99, halfLifeMinutes = 30 })
    local entry = { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
    local result = ScoreEngine.Evaluate(engine, entry, { text = "第一条" }, 100)
    H.assertEqual(result.score, 0, "没有 periodic 标记时不应加周期分")
end
```

`tests/test_chathook.lua` 末尾追加：

```lua
-- ---------- 周期信号进入判定 ----------

local function testPeriodicSignalReachesScore()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = decisionSettings()
    settings.threshold = 2
    local decision = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000,
        { now = 1000, periodic = true })
    H.assertNotNil(decision, "周期信号达到阈值时应产生拦截")
    if decision then
        H.assertEqual(decision.reasonKey, "score", "周期信号走分值拦截")
        H.assertEqual(db.scores["张三-甲"].score, 3, "周期信号应加 3 分")
    end
end

testPeriodicSignalReachesScore()
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `FAIL: 3 项失败, 358 项通过`（`periodic` 标记还没有被评分引擎读取）。

### 步骤 3：`Core/ScoreEngine.lua` 增加信号种类

`Core/ScoreEngine.lua:8-15` 的 `SIGNAL_KINDS` 加一行：

```lua
    periodicPattern = true,
```

### 步骤 4：`Evaluate` 读取 `message.periodic`

在 `Core/ScoreEngine.lua:356-358`（`detectGarbage` 那段之后）插入：

```lua
    -- 周期刷屏：行为层判定出「节奏稳定」时加固定分。
    -- 固定分而非递减：每一次命中都是一条独立的新消息，不是同一现象的重复计数。
    if type(message) == "table" and message.periodic then
        addSignal("periodicPattern", 3)
    end
```

### 步骤 5：`onChatEvent` 采样并把结果传给评分

`API/ChatHook.lua` 的 `onChatEvent` 里，把任务 5 加的这段：

```lua
    local behaviorNow = ChatHook.BehaviorNow()
    local decision = ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now,
        { now = behaviorNow })
```

改成：

```lua
    local behaviorNow = ChatHook.BehaviorNow()
    -- 频道键：事件名 + 频道基名（arg9），保证样本按频道隔离
    local channelKey = event .. "|" .. tostring(arg9)
    local periodic = ns.Behavior.Sample(behaviorNow, senderKey, channelKey)
    local decision = ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now,
        { now = behaviorNow, channelKey = channelKey, periodic = periodic })
```

### 步骤 6：`BuildDecision` 把 `periodic` 传进 `Evaluate`

`API/ChatHook.lua:265` 的

```lua
        result = ns.ScoreEngine.Evaluate(engine, entry, { text = text }, now)
```

改成

```lua
        local periodic = behavior and behavior.periodic or false
        result = ns.ScoreEngine.Evaluate(engine, entry, { text = text, periodic = periodic }, now)
```

### 步骤 7：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 364 项断言全部通过`（358 + 6），退出码 0。

### 步骤 8：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/ScoreEngine.lua API/ChatHook.lua tests/test_scoreengine.lua tests/test_chathook.lua && git commit -m "feat(score): 新增周期刷屏信号，稳定节奏累加固定分"
```

## 任务 7：消息精简与改写回传

**文件：** 改 `Core/Policy.lua`、改 `API/ChatHook.lua`、改 `tests/test_chathook.lua`

### 步骤 1：先写失败测试

`tests/test_chathook.lua` 顶部 ns 注入块里加一行（`ns.Blacklist = ...` 之后）：

```lua
ns.Policy = H.loadModule("Core/Policy.lua")
```

`ns.Locale` 字典里加两行：

```lua
    CONDENSE_PREFIX = "[精简] ",
    CONDENSE_REPEAT_FMT = "%s ×%d",
```

在文件末尾追加：

```lua
-- ---------- 消息精简与改写 ----------

local function condenseArgs(text)
    -- arg1..arg14，与暴雪过滤器的参数顺序一致
    return { text, "发送者", "通用语", "", "", "", 0, 0, "综合", 0, 12345, "玩家GUID", "bn-1234", false }
end

local function testCondenseDisabledReturnsNil()
    H.assertNil(ChatHook.BuildTransformedArgs("say", condenseArgs(string.rep("刷屏", 15)), false),
        "开关关闭时不应改写")
end

local function testCondenseRewritesRepeatingText()
    local out = ChatHook.BuildTransformedArgs("say", condenseArgs(string.rep("刷屏", 15)), true)
    H.assertNotNil(out, "整段重复的文本应被改写")
    if out then
        H.assertEqual(out[1], "[精简] 刷屏 ×15", "改写后的文本应带前缀与次数")
    end
end

local function testCondenseKeepsArgumentPositions()
    local args = condenseArgs(string.rep("刷屏", 15))
    local out = ChatHook.BuildTransformedArgs("say", args, true)
    if out then
        H.assertEqual(select("#", unpack(out, 1, 14)), 14, "回传参数必须恰好 14 个")
        H.assertEqual(out[2], "发送者", "arg2 原样回传")
        H.assertEqual(out[9], "综合", "arg9 原样回传")
        H.assertEqual(out[11], 12345, "arg11 原样回传")
        H.assertEqual(out[12], "玩家GUID", "arg12 原样回传")
        H.assertEqual(out[13], "bn-1234", "arg13 原样回传")
        H.assertEqual(out[14], false, "arg14 原样回传")
    end
end

local function testCondenseSkipsWhisper()
    H.assertNil(ChatHook.BuildTransformedArgs("whisper", condenseArgs(string.rep("刷屏", 15)), true),
        "密语不应被改写")
end

local function testCondenseSkipsPrivate()
    H.assertNil(ChatHook.BuildTransformedArgs("private", condenseArgs(string.rep("刷屏", 15)), true),
        "私密频道不应被改写")
end

local function testCondenseKeepsNonRepeatingText()
    H.assertNil(ChatHook.BuildTransformedArgs("say",
        condenseArgs("abcdefghijklmnopqrstuvwxyz0123456789"), true),
        "非整段重复的文本不应被改写")
end

local function testCondenseSkipsWhenNotShorter()
    -- 30 个字符：重复单元 11 字符 ×2 + 尾部 8 字符。
    -- 压缩成「[精简] xxxxxxxxxxxxx ×2 + 尾部」后反而比原文长，应当放弃改写。
    local text = string.rep("x", 22) .. "12345678"
    H.assertNil(ChatHook.BuildTransformedArgs("say", condenseArgs(text), true),
        "改写后不比原文短时应放弃改写")
end

testCondenseDisabledReturnsNil()
testCondenseRewritesRepeatingText()
testCondenseKeepsArgumentPositions()
testCondenseSkipsWhisper()
testCondenseSkipsPrivate()
testCondenseKeepsNonRepeatingText()
testCondenseSkipsWhenNotShorter()
```

### 步骤 2：跑测试，确认失败

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：报 `加载测试文件失败: tests.test_chathook`（`ChatHook.BuildTransformedArgs` 不存在）。

### 步骤 3：`Core/Policy.lua` 增加可精简的频道集合

在 `Core/Policy.lua:16`（`CHANNEL_KINDS` 表结束后）插入：

```lua
-- 可以做「精简显示」的频道种类。
-- 密语与私密频道不在其中：队友的话有实际语义，压缩掉会让人误读。
Policy.CONDENSABLE_KINDS = {
    general = true,
    zone = true,
    custom = true,
    say = true,
    yell = true,
}

function Policy.CanCondense(kind)
    return Policy.CONDENSABLE_KINDS[kind] == true
end
```

### 步骤 4：`API/ChatHook.lua` 增加参数组装函数

在 `ChatHook.BuildDecision` 之后、`ChatHook.OnDecision` 之前插入：

```lua
-- 组装过滤器回传用的 14 个参数：第 1 个是（可能改写过的）文本，
-- 其余 13 个是 arg2..arg14 的原样回传。
-- 返回 nil 表示不改写——框架收到 nil 的第二个返回值时会跳过参数替换
-- （见 Blizzard_ChatFrameBase/Shared/ChatFrameFilters.lua:165-167）。
function ChatHook.BuildTransformedArgs(kind, args, condenseEnabled)
    if not condenseEnabled then
        return nil
    end
    if type(args) ~= "table" or args[1] == nil then
        return nil
    end
    if not ns.Policy.CanCondense(kind) then
        return nil
    end
    local condensed = ns.Behavior.Condense(args[1])
    if not condensed then
        return nil
    end
    local text = ns.Locale.CONDENSE_PREFIX
        .. string.format(ns.Locale.CONDENSE_REPEAT_FMT, condensed.head, condensed.count)
        .. condensed.tail
    -- 压缩后不比原文短就不改写：改写没有收益，反而让人多读一遍
    if string.len(text) >= string.len(args[1]) then
        return nil
    end
    local out = { text }
    for i = 2, 14 do
        out[i] = args[i]
    end
    return out
end
```

### 步骤 5：`onChatEvent` 回传改写后的参数

`API/ChatHook.lua:314` 的签名扩到 arg14：

```lua
local function onChatEvent(chatFrame, event, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
```

把 `onChatEvent` 末尾改成：

```lua
    -- 放行：刷新「上次放行时间」，作为间隔计时的起点。
    -- 被拦下的消息走不到这里，所以被拒绝的消息不消耗配额。
    ns.Behavior.MarkAccepted(behaviorNow, senderKey)

    -- 显示层改写：默认关闭；开启时把整段重复的内容压成一行摘要。
    -- 回传 14 个参数（改写后的文本 + arg2..arg14），数量必须与原消息一致，
    -- 否则 arg13 / arg14 会丢失（战网密语玩家链接会退化成纯文本）。
    local transformed = ChatHook.BuildTransformedArgs(kind,
        { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14 },
        settings.condenseEnabled)
    if transformed then
        -- unpack 的上界必须写死 14：args 里可能含 nil（普通玩家的 arg13 就是 nil），
        -- 用 #out 取长度会被 nil 截断，导致参数个数不对。
        return false, unpack(transformed, 1, 14)
    end
end
```

### 步骤 6：跑测试，确认通过

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 379 项断言全部通过`（364 + 15），退出码 0。

### 步骤 7：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add Core/Policy.lua API/ChatHook.lua tests/test_chathook.lua && git commit -m "feat(chat): 新增重复发言精简显示，回传参数保持 14 个不变"
```

## 任务 8：设置面板注册与文档同步

**文件：** 改 `API/SettingsPanel.lua`、改 `docs/architecture.md`、改 `tests/ingame/verify.lua`

### 步骤 1：注册设置项

`API/SettingsPanel.lua:259`（`registerToggle(category, "exemptFriends", ...)` 之后）加一行：

```lua
    registerToggle(category, "condenseEnabled", L.TOGGLE_CONDENSE, L.TOGGLE_CONDENSE_TOOLTIP, false)
```

`API/SettingsPanel.lua:266`（`registerSlider(category, "logLimit", ...)` 之后）加：

```lua
    registerSlider(category, "minIntervalSamePlayer", L.SLIDER_MIN_INTERVAL, L.SLIDER_MIN_INTERVAL_TOOLTIP,
        0, 60, 1, 3, sliderValueFormatter(L.SLIDER_VALUE_MIN_INTERVAL))
```

### 步骤 2：同步 `docs/architecture.md`

- §文件职责表：加一行 `| `Core/Behavior.lua` | 会话级行为状态：同玩家最小间隔、节奏采样、整段重复文本精简（纯内存，不落存档） |`
- §消息处理流程：把流程图改成包含新三步，并在正文补一段说明「行为状态只存在于内存，客户端重启即清空；设置项本身仍进存档」。
- §扩展方式表：加一行 `| 新增行为规则 | `Core/Behavior.lua` 新增纯函数 + `API/ChatHook.lua` 的判定链接入 + `API/Locale.lua` 的文案 + `tests/test_behavior.lua` 断言 |`
- §文件职责表里 `Core/ScoreEngine.lua` 一行的「六类评分信号」改成「七类评分信号」。

### 步骤 3：补真机走查项

`tests/ingame/verify.lua` 追加一组 H（放在现有 G 组之后）：

```lua
    -- H. 行为规则：间隔拦截与精简改写。
    do
        runGroup("H. 行为规则（最小间隔 / 精简改写）", function()
            local utilExists = type(ChatFrameUtil) == "table"
            check(utilExists, "ChatFrameUtil 全局应存在")
            if not utilExists then
                return
            end

            local repeated = string.rep("刷屏", 15)
            local discarded, returnedText, returnedSender = ChatFrameUtil.ProcessMessageEventFilters(
                { name = "假聊天框" }, "CHAT_MSG_SAY",
                repeated, "验证玩家-不存在的服务器", "通用语", "", "", "",
                0, 0, "", 0, 771602, "", 0, false)
            check(discarded == false, "未命中过滤规则时消息应放行")
            check(returnedSender == "验证玩家-不存在的服务器",
                "改写后 arg2 仍应是发送者")
            manual("精简改写需要开启设置项「精简重复内容」并在说频道发一条整段重复的消息肉眼确认。")

            manual("最小间隔需要真实连续发言才能确认：开启 3 秒阈值后连发两条，观察第二条是否消失。")
        end)
    end
```

### 步骤 4：全量验收

```bash
cd /home/otter/WorkSpace/ChatWarden && lua5.1 tests/run.lua
```

期望：`PASS: 379 项断言全部通过`，退出码 0。

再做一次静态自检：

```bash
cd /home/otter/WorkSpace/ChatWarden && grep -nE "CreateFrame|GetTime|[^a-zA-Z]time\(|C_[A-Z]|Settings|FCF_|EventRegistry|os\.time|require\(" Core/Behavior.lua
```

期望：**无输出**（`Core/Behavior.lua` 不得出现任何游戏标识符）。

```bash
cd /home/otter/WorkSpace/ChatWarden && grep -rn "精简\|间隔过短\|周期刷屏" --include=*.lua Core/ API/ | grep -v "API/Locale.lua"
```

期望：**无输出**（界面文本只允许出现在 `API/Locale.lua`）。

### 步骤 5：提交

```bash
cd /home/otter/WorkSpace/ChatWarden && git add API/SettingsPanel.lua docs/architecture.md tests/ingame/verify.lua && git commit -m "feat(settings): 注册最小间隔与精简开关，同步架构文档与真机走查项"
```

## 落地后

按仓库既有惯例（`f832543`「移除已落地的实现计划与设计文档」），实现验收通过后：

1. 删除 `docs/superpowers/specs/2026-12-01-interval-periodic-condense-design.md` 与 `docs/superpowers/plans/2026-12-01-interval-periodic-condense.md`；
2. 规格里仍然有效的知识已经分别落进 `docs/architecture.md`（判定链、扩展方式）与 `docs/settings.md`（两个新设置项）；
3. 这一步由用户确认后再执行——保留文档也是一个合理选择。

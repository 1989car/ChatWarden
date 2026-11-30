# 短窗口否决与跨会话时间戳 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 让 15 秒内重复的相同消息在第 2 条就被拦下，并让存档时间戳跨客户端重启仍然可比。

**架构：** `ChatHook.Now()` 改用 epoch 秒，`ScoreEngine.DecayedScore` 对负 elapsed 返回 0；新增 `db.recentMessages` 存放短窗口记录，`ChatHook.TrackDuplicate` 负责判定，`BuildDecision` 优先返回重复原因；聊天主判定路径不再执行存档补默认。

**技术栈：** Lua 5.1（WoW 沙箱）、离线断言 `lua tests/run.lua`、游戏内验证脚本 `tests/ingame/verify.lua`。

**规格：** [2026-11-30-p0-hard-rules-design.md](../specs/2026-11-30-p0-hard-rules-design.md)

## 全局约束

- Lua 5.1；`Core/` 不得出现 `CreateFrame`、`GetTime`、`time(`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry`、`os.time`、`io`、`require`。时间一律由调用方传入。
- 界面文本只写在 `API/Locale.lua`。
- 不新增 `.lua` 文件，不修改 `ChatWarden.toc`，不升存档版本号（新字段由 `EnsureDefaults` 补空表）。
- 每个任务结束时 `lua tests/run.lua` 必须全绿。

## 审查重点（Review Focus）

1. **跨重启后衰减被冻结。** 存档里的 `updated` 仍是上一会话的 `GetTime()` 小数值，若只改 `Now()` 而漏掉负值兜底，玩家分值会永久保留。
2. **关闭自动评分后短窗口消失。** `TrackDuplicate` 若挂在评分分支里，关掉评分就等于关掉这条硬规则。
3. **15 秒窗口误伤正常玩家。** 窗口过长或归一化过宽（例如合并空格）会把「我先去吃饭」「我先去吃饭」这类正常重复判成刷屏。
4. **补默认移出后存档字段缺失时报错。** `db.scores` 为 nil 时 `BuildDecision` 会直接索引报错。
5. **短窗口记录无限增长。** 只写不清理会让 `db.recentMessages` 随玩家数无限膨胀。

---

### 任务 1：时间源与负 elapsed 兜底

**文件：**

- 修改：`API/ChatHook.lua`、`Core/ScoreEngine.lua`
- 测试：`tests/test_scoreengine.lua`

- [ ] **步骤 1：新增失败测试**

```lua
local function testNegativeElapsedDecaysToZero()
    -- 客户端重启后 GetTime() 归零、存档里是上次会话的大数值，
    -- 负 elapsed 必须视为「早已过期」，而不是原样保留分值。
    local e = newEngine()
    local entry = { score = 10, updated = 1000, recentTexts = {}, recentTimes = {}, reasons = {} }
    H.assertEqual(ScoreEngine.DecayedScore(e, entry, 500), 0, "负 elapsed 应衰减到 0")
end
```

加进文件末尾的调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，实际为 10。

- [ ] **步骤 3：改实现**

1. `Core/ScoreEngine.lua` 的 `DecayedScore`：`elapsed < 0` 时 `return 0`；`elapsed == 0` 仍返回原分值。
2. `API/ChatHook.lua` 的 `ChatHook.Now()` 返回 `time()`，注释说明存档时间戳跨会话可比，代价是 1 秒粒度。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add Core/ScoreEngine.lua API/ChatHook.lua tests/test_scoreengine.lua
git commit -m "fix: 时间戳改用 epoch，负 elapsed 视为过期"
```

---

### 任务 2：短窗口重复否决

**文件：**

- 修改：`Core/Storage.lua`、`Core/ScoreEngine.lua`、`API/ChatHook.lua`、`API/Locale.lua`、`API/FilteredTab.lua`
- 测试：`tests/test_storage.lua`、`tests/test_chathook.lua`

**产出接口：**

```lua
ScoreEngine.NormalizeText(text) -> string          -- 从局部函数提升为公开函数，归一化规则只此一份
ChatHook.TrackDuplicate(db, senderKey, text, now) -> boolean   -- 命中即返回 true，窗口常量 15 秒
ChatHook.PruneRecentMessages(db, now) -> number    -- 返回清理掉的玩家数
```

- [ ] **步骤 1：新增失败测试**

`tests/test_storage.lua`：

```lua
local function testRecentMessagesIsInitialized()
    local db = {}
    Storage.EnsureDefaults(db)
    H.assertEqual(type(db.recentMessages), "table", "短窗口记录应初始化为空表")
end
```

`tests/test_chathook.lua`：

```lua
local function duplicateDb()
    return { keywords = keywords(), scores = {}, recentMessages = {} }
end

local function testDuplicateWithinWindowIsBlocked()
    local db = duplicateDb()
    local settings = decisionSettings()
    H.assertNil(ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000),
        "第一条不应被拦")
    local second = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1010)
    H.assertNotNil(second, "15 秒内的相同消息应被拦")
    H.assertEqual(second.reasonKey, "duplicate", "原因应为重复消息")
end

local function testDuplicateOutsideWindowPasses()
    local db = duplicateDb()
    local settings = decisionSettings()
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000)
    local later = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1016)
    H.assertNil(later, "超过 15 秒的相同消息不应被拦")
end

local function testSpacedTextIsNotDuplicate()
    local db = duplicateDb()
    local settings = decisionSettings()
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "求带本", 1000)
    local spaced = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "求 带 本", 1010)
    H.assertNil(spaced, "归一化不合并空格，加空格不算重复")
end

local function testDuplicateWorksWhenScoringDisabled()
    local db = duplicateDb()
    local settings = decisionSettings()
    settings.scoreEnabled = false
    settings.keywordEnabled = false
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1000)
    local second = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1005)
    H.assertNotNil(second, "关闭评分与关键词后短窗口仍应生效")
    H.assertEqual(second.reasonKey, "duplicate", "原因应为重复消息")
end

local function testPruneRemovesStalePlayers()
    local db = { recentMessages = { ["张三-甲"] = { ["旧消息"] = 1000 } } }
    H.assertEqual(ChatHook.PruneRecentMessages(db, 3000), 1, "过期玩家应被清理")
    H.assertNil(db.recentMessages["张三-甲"], "空玩家条目应整条移除")
end

local function testPruneKeepsFreshEntries()
    local db = { recentMessages = {
        ["张三-甲"] = { ["新消息"] = 2990, ["旧消息"] = 1000 },
        ["李四-甲"] = { ["新消息"] = 2995 },
    } }
    H.assertEqual(ChatHook.PruneRecentMessages(db, 3000), 0, "没有整条过期的玩家时不应计数")
    H.assertNotNil(db.recentMessages["张三-甲"]["新消息"], "窗口内的条目应保留")
    H.assertNil(db.recentMessages["张三-甲"]["旧消息"], "窗口外的条目应删除")
end
```

加进对应文件的调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`ChatHook.TrackDuplicate` / `PruneRecentMessages` 为 nil。

- [ ] **步骤 3：改实现**

1. `Core/Storage.lua`：在 `whitelist` 之后补 `db.recentMessages` 的空表初始化。
2. `Core/ScoreEngine.lua`：把局部的 `normalizeText` 改名为公开的 `ScoreEngine.NormalizeText`，内部所有调用点同步。
3. `API/ChatHook.lua`：
   - 常量 `DUPLICATE_WINDOW = 15`。
   - `ChatHook.TrackDuplicate(db, senderKey, text, now)`：取 `db.recentMessages[senderKey]`（缺则建），先删掉超过窗口的条目（删空则移除玩家键），再判断归一化文本是否存在；存在则更新时间为 `now` 并返回 true，否则写入并返回 false。
   - `ChatHook.PruneRecentMessages(db, now)`：遍历玩家表，删除超过窗口的文本条目，空表则移除玩家键，返回清理的玩家数。
   - `BuildDecision` 在 `EvaluateKeywords` 之前调用 `TrackDuplicate`，命中时仍继续算分，最后按「重复 > 关键词 > 分值」的顺序返回决定。
4. `API/Locale.lua`：新增 `L.REASON_DUPLICATE = "重复消息"`。
5. `API/FilteredTab.lua`：`REASON_COLORS` 增加 `duplicate = "|cff40c0ff"`。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add Core/Storage.lua Core/ScoreEngine.lua API/ChatHook.lua API/Locale.lua API/FilteredTab.lua tests/test_storage.lua tests/test_chathook.lua
git commit -m "feat: 15 秒内重复消息直接拦截"
```

---

### 任务 3：热路径清理与文档同步

**文件：**

- 修改：`API/ChatHook.lua`、`API/ScoreStore.lua`、`docs/scoring.md`、`docs/architecture.md`、`docs/verification-checklist.md`

- [ ] **步骤 1：改实现**

1. `API/ChatHook.lua` 的 `onChatEvent`：删除 `ns.Storage.EnsureDefaults(db)`；在取到 `db` 后加守卫——`db.settings` 或 `db.scores` 不是表就 `return`。
2. `API/ScoreStore.lua` 的 60 秒定时回调：在 `ScoreStore.Flush()` 之后调用 `ns.ChatHook.PruneRecentMessages(current, ns.ChatHook.Now())`。

- [ ] **步骤 2：验证**

运行：`lua tests/run.lua`
预期：PASS（回调本体依赖游戏 API，离线断言只验证纯函数未被破坏）。

再逐个 `lua -e "assert(loadfile('<文件>'))"` 校验 `API/ChatHook.lua`、`API/ScoreStore.lua` 的语法。

- [ ] **步骤 3：更新文档**

- `docs/scoring.md`：在「六类信号」之前新增「硬规则」一节，说明 15 秒重复否决、原因 `[重复消息]`、仍进评分、密语受检而私密频道豁免。
- `docs/architecture.md`：消息处理流程在「管辖判定」之后插入「短窗口重复 → 拦截」；`Core/ScoreEngine.lua` 职责补「时间衰减与归一化文本」。
- `docs/verification-checklist.md`：新增 2.11–2.13（15 秒内第 2 条被拦、第 16 秒不拦、加空格不算重复）；10.7（跨重启后分值与窗口正常）。

- [ ] **步骤 4：Commit**

```bash
git add API/ChatHook.lua API/ScoreStore.lua docs/scoring.md docs/architecture.md docs/verification-checklist.md
git commit -m "perf: 聊天主判定路径不再补默认，并同步硬规则文档"
```

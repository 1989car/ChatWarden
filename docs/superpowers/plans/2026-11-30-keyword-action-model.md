# 关键词动作模型 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 让每个关键词带「拦截 / 加分」动作，内置词按确定性重新分组，并给公开发布的用户一条误拦纠正通道（白名单）。

**架构：** 存档层为每个关键词补 `action`/`weight` 字段并做 v1→v2 迁移；评分引擎的关键词信号从布尔改为分值；`API/ChatHook.lua` 新增三个可离线测的纯函数（`EvaluateKeywords`、`ResolvePlayerVerdict`、`BuildDecision`）承载新判定；白名单复用 `Core/Blacklist.lua` 的精确匹配模式；界面只在 `API/Locale.lua` 加文案。

**技术栈：** Lua 5.1（WoW 沙箱）、离线断言 `lua tests/run.lua`、游戏内验证脚本 `tests/ingame/verify.lua`。

**规格：** [2026-11-30-keyword-action-model-design.md](../specs/2026-11-30-keyword-action-model-design.md)

## 全局约束

- Lua 5.1；`Core/` 不得出现 `CreateFrame`、`GetTime`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry`、`os.time`、`io`、`require`。
- 界面文本只写在 `API/Locale.lua`，其它文件不得硬编码中文。
- 不新增 `.lua` 文件，不修改 `ChatWarden.toc`。
- 存档向后兼容：`Storage.CURRENT_VERSION = 2`，v1 存档必须能直接升级。
- 每个任务结束时 `lua tests/run.lua` 必须全绿。
- 提交信息用中文 Conventional Commits（`feat:` / `test:` / `refactor:` / `docs:`）。逐任务提交；若用户在执行前声明不提交，跳过所有 commit 步骤。

## 审查重点（Review Focus）

1. **老存档没有 `version` 字段被当成 v2，迁移整体跳过。** 玩家升级后内置词仍按旧语义拦截，与发布说明不符。
2. **迁移覆盖用户改过的 `type`，或复活已删除的内置词。** 用户的配置被插件改写。
3. **关闭「启用关键词过滤」后仍产生关键词分或拦截。** 开关名字与行为矛盾。
4. **白名单退化成前缀匹配，放行同角色名的陌生人。** 这是本设计最危险的回归方向。
5. **被 `block` 词拦下的消息不再累积评分。** 广告号的信誉清零，后续阈值屏蔽失效。

---

### 任务 1：存档结构、内置词表与迁移

**文件：**

- 修改：`Core/Storage.lua`
- 测试：`tests/test_storage.lua`

**产出接口：**

```lua
Storage.CURRENT_VERSION = 2
Storage.BUILTIN_KEYWORDS = { { word = "代练", action = "block" }, … }   -- 14 条
function Storage.Migrate(db, fromVersion) -> number                      -- 返回被迁移的条目数
```

- [ ] **步骤 1：替换 `tests/test_storage.lua` 中与内置词表相关的断言，并新增迁移用例**

把 `testBuiltinKeywordsArePresent` 改成：

```lua
local function testBuiltinKeywordsCarryAction()
    local db = {}
    Storage.EnsureDefaults(db)
    H.assertEqual(#Storage.BUILTIN_KEYWORDS, 14, "内置词表 14 条")
    H.assertNotNil(db.keywords["代练"], "应包含内置词「代练」")
    H.assertEqual(db.keywords["代练"].type, "包含", "默认匹配方式为包含")
    H.assertEqual(db.keywords["代练"].action, "block", "广告词默认拦截")
    H.assertEqual(db.keywords["代练"].builtin, true, "内置词应标记 builtin")
    H.assertEqual(db.keywords["招募"].action, "score", "泛商业词默认计分")
    H.assertEqual(db.keywords["招募"].weight, 2, "计分词权重为 2")
end
```

新增：

```lua
local function testLegacySaveWithoutVersionIsMigrated()
    -- 老存档没有 version 字段，不能被当成 v2 而跳过迁移
    local db = { keywords = { ["代练"] = { type = "包含", builtin = true } } }
    Storage.EnsureDefaults(db)
    H.assertEqual(db.version, 2, "迁移后版本号应为 2")
    H.assertEqual(db.keywords["代练"].action, "block", "内置广告词应迁为拦截")
end

local function testMigrationPreservesUserEdits()
    local db = { keywords = {
        ["招募"] = { type = "整词", builtin = true },
        ["我的词"] = { type = "整词", builtin = false },
    } }
    Storage.EnsureDefaults(db)
    H.assertEqual(db.keywords["招募"].action, "score", "内置泛商业词迁为计分")
    H.assertEqual(db.keywords["招募"].type, "整词", "用户改过的匹配模式不应被覆盖")
    H.assertEqual(db.keywords["我的词"].action, "block", "用户自建词默认拦截")
    H.assertEqual(db.keywords["我的词"].type, "整词", "用户自建词的匹配模式不变")
end

local function testMigrationDoesNotResurrectRemovedBuiltin()
    local db = { keywords = {}, removedBuiltin = { ["代练"] = true } }
    Storage.EnsureDefaults(db)
    H.assertNil(db.keywords["代练"], "用户删过的内置词不应被加回")
end

local function testWhitelistIsInitialized()
    local db = {}
    Storage.EnsureDefaults(db)
    H.assertEqual(type(db.whitelist), "table", "白名单应初始化为空表")
end
```

文件末尾的调用列表同步改为：`testDefaultsAreFilled`、`testBuiltinKeywordsCarryAction`、`testLegacySaveWithoutVersionIsMigrated`、`testMigrationPreservesUserEdits`、`testMigrationDoesNotResurrectRemovedBuiltin`、`testWhitelistIsInitialized`、`testRemovedBuiltinStaysRemoved`、`testUserValuesAreNotOverwritten`、`testCopyDefaultsReturnsFreshTable`、`testGetDBCreatesMissingGlobal`、`testEnsureDefaultsHandlesNonTable`、`testEnsureDefaultsKeepsExistingSave`。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`db.keywords["代练"].action` 实际为 `nil`；`#Storage.BUILTIN_KEYWORDS` 断言通过但元素是字符串。

- [ ] **步骤 3：改 `Core/Storage.lua`**

1. `Storage.CURRENT_VERSION = 2`。
2. `Storage.BUILTIN_KEYWORDS` 改为记录数组，逐条照抄规格 4.4 节的 7 条 `block` 与 7 条 `score`（score 带 `weight = 2`）。文件作用域建 `local BUILTIN_BY_NAME = {}` 并遍历填充。
3. 新增 `Storage.Migrate(db, fromVersion)`：`fromVersion >= 2` 直接返回 0；否则遍历 `db.keywords`，对 `type(entry) == "table"` 且 `entry.action == nil` 的条目：`entry.builtin` 为真且 `BUILTIN_BY_NAME[name]` 存在 → 按内置记录写 `action`（有 `weight` 时一并写）；其余 → `action = "block"`。只写 `action`/`weight`，绝不写 `type`。返回迁移条数。
4. `EnsureDefaults` 开头取 `local oldVersion = tonumber(db.version) or 1`；补内置词时写入 `action` 与 `weight`（`weight` 仅 score 词有）；补 `db.whitelist`；在补齐所有字段**之后**调用 `Storage.Migrate(db, oldVersion)`，**再**写 `db.version = Storage.CURRENT_VERSION`。
5. 删除原有第 65 行的 `db.version = db.version or Storage.CURRENT_VERSION`——它会让老存档在迁移前就被标成 v2。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS，全部断言通过。

- [ ] **步骤 5：Commit**

```bash
git add Core/Storage.lua tests/test_storage.lua
git commit -m "feat: 关键词支持拦截与计分动作，存档升级到 v2"
```

---

### 任务 2：黑名单模块支持精确匹配模式

**文件：**

- 修改：`Core/Blacklist.lua`
- 测试：`tests/test_blacklist.lua`

**产出接口：**

```lua
function Blacklist.New(blacklistTable, options)   -- options = { exactOnly = true }
```

- [ ] **步骤 1：新增失败测试**

```lua
local function testExactOnlyDoesNotMatchOtherRealm()
    local b = Blacklist.New({ ["张三"] = { name = "张三" } }, { exactOnly = true })
    H.assertTrue(b:Contains("张三"), "完全相同的键应命中")
    H.assertFalse(b:Contains("张三-甲"), "精确模式下不应按前缀命中其它 realm")
    H.assertFalse(b:Contains("张三-乙"), "精确模式下不应按前缀命中其它 realm")
end

local function testExactOnlyDoesNotExpandFullName()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } }, { exactOnly = true })
    H.assertFalse(b:Contains("张三-乙"), "精确模式下完整名不跨 realm")
end
```

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`b:Contains("张三-甲")` 返回 `true`。

- [ ] **步骤 3：改 `Core/Blacklist.lua`**

`New(blacklistTable, options)` 里保存 `self.exactOnly = options and options.exactOnly and true or false`。`Contains` 在精确查表失败后，若 `self.exactOnly` 为真则直接 `return false`，不再走向下钻与前缀扫描。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS，原有黑名单用例（跨 realm 前缀、完整名）全部仍通过。

- [ ] **步骤 5：Commit**

```bash
git add Core/Blacklist.lua tests/test_blacklist.lua
git commit -m "feat: 名单模块支持只做精确匹配的模式"
```

---

### 任务 3：评分引擎接收关键词分值

**文件：**

- 修改：`Core/ScoreEngine.lua`、`tests/test_scoreengine.lua`

**产出接口：**

```lua
-- message = { text = string, keywordPoints = number }
function ScoreEngine.Evaluate(engine, entry, message, now)
```

- [ ] **步骤 1：更新测试**

把 `tests/test_scoreengine.lua` 中所有 `keywordHit = false` 替换为 `keywordPoints = 0`，`keywordHit = true` 替换为 `keywordPoints = 1`。删除 `testKeywordHitOnlyCountsWhenEnabled`（这条语义移到任务 4 的 `ChatHook`），并在其位置新增：

```lua
local function testKeywordPointsAreAdded()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 3 }, 1000)
    H.assertNear(result.score, 3, 0.01, "关键词分值应直接计入总分")
end

local function testZeroKeywordPointsAddNothing()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertEqual(result.score, 0, "0 分不应产生关键词信号")
end
```

同时把文件末尾的调用列表改为包含这两个新函数、去掉被删的那个。

再新增一条覆盖规格验收标准 4 的算数用例：

```lua
local function testRepeatedScoreWordBlocksAtFourth()
    local e = newEngine()
    local entry = newEntry()
    local blockedAt = nil
    for i = 1, 4 do
        local result = ScoreEngine.Evaluate(e, entry, { text = "求带本", keywordPoints = 2 }, 1000 + i)
        if result.blocked and blockedAt == nil then
            blockedAt = i
        end
    end
    H.assertEqual(blockedAt, 4, "同一玩家连发 4 条同文本的计分关键词应被拦在第 4 条")
end
```

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`testKeywordPointsAreAdded` 的分数为 0。

- [ ] **步骤 3：改 `Core/ScoreEngine.lua`**

第 234 行的判定改为：

```lua
local keywordPoints = message and message.keywordPoints or 0
if keywordPoints > 0 then
    addSignal("keyword", keywordPoints)
end
```

同时从 `copyConfig` 中删除 `keywordCountsAsScore` 字段与该字段的读取——该设置从此只由 `API/ChatHook.lua` 使用。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add Core/ScoreEngine.lua tests/test_scoreengine.lua
git commit -m "refactor: 评分引擎的关键词信号改为接收分值"
```

---

### 任务 4：ChatHook 的关键词动作与白名单判定

**文件：**

- 修改：`API/ChatHook.lua`
- 测试：`tests/test_chathook.lua`

**产出接口：**

```lua
function ChatHook.EvaluateKeywords(db, settings, text) -> blockedName, points
function ChatHook.ResolvePlayerVerdict(db, senderKey) -> "block" | "allow" | "inspect"
function ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now) -> decision | nil
```

- [ ] **步骤 1：新增失败测试**

把 `tests/test_chathook.lua` 的加载方式换成注入依赖：

```lua
local H = require("tests.harness")

local ns = {}
ns.KeywordFilter = H.loadModule("Core/KeywordFilter.lua")
ns.ScoreEngine = H.loadModule("Core/ScoreEngine.lua")
ns.Blacklist = H.loadModule("Core/Blacklist.lua")
ns.Locale = {
    REASON_KEYWORD_FMT = "关键词:%s",
    REASON_SCORE_FMT = "分值 %.1f ≥ %.0f",
    REASON_BLACKLIST = "黑名单",
    PLUGIN_ERROR = "错误：%s",
}
local ChatHook = H.loadModuleWithNS("API/ChatHook.lua", ns)
```

保留原有 `DedupeKey` 用例，新增：

```lua
local function keywords()
    return {
        ["代练"] = { type = "包含", action = "block", builtin = true },
        ["招募"] = { type = "包含", action = "score", weight = 2, builtin = true },
        ["出售"] = { type = "包含", action = "score", weight = 3, builtin = true },
    }
end

local function testEvaluateKeywordsSplitsByAction()
    local db = { keywords = keywords() }
    local blocked, points = ChatHook.EvaluateKeywords(db, { keywordEnabled = true }, "代练私聊")
    H.assertEqual(blocked, "代练", "block 词应返回词名")
    H.assertEqual(points, 0, "只有 block 词时不给分")

    local blocked2, points2 = ChatHook.EvaluateKeywords(db, { keywordEnabled = true }, "公会招募")
    H.assertNil(blocked2, "score 词不应产生拦截")
    H.assertEqual(points2, 2, "score 词应按权重给分")
end

local function testEvaluateKeywordsTakesMaxWeight()
    local db = { keywords = keywords() }
    local _, points = ChatHook.EvaluateKeywords(db, { keywordEnabled = true }, "招募并出售")
    H.assertEqual(points, 3, "多条 score 词取最大权重")
end

local function testKeywordsDisabledAddsNoPoints()
    local db = { keywords = keywords() }
    local blocked, points = ChatHook.EvaluateKeywords(db, { keywordEnabled = false }, "代练招募")
    H.assertNil(blocked, "关闭关键词过滤后不应拦截")
    H.assertEqual(points, 0, "关闭关键词过滤后不应计分")
end

local function testResolvePlayerVerdictOrdersLists()
    local db = {
        blacklist = { ["张三-甲"] = { name = "张三" } },
        whitelist = { ["李四-甲"] = { name = "李四" }, ["张三-甲"] = { name = "张三" } },
    }
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "张三-甲"), "block", "黑名单优先于白名单")
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "李四-甲"), "allow", "白名单命中应放行")
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "王五-甲"), "inspect", "都不命中应继续检查")
end

local function testBlockedMessageStillScores()
    local db = { keywords = keywords(), scores = {} }
    local settings = { keywordEnabled = true, scoreEnabled = true, threshold = 99,
        halfLifeMinutes = 10, keywordCountsAsScore = true }
    local first = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练刷屏", 1000)
    H.assertNotNil(first, "block 词应产生拦截决定")
    local afterFirst = db.scores["张三-甲"].score
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练刷屏", 1005)
    local afterSecond = db.scores["张三-甲"].score
    H.assertEqual(first.reasonKey, "keyword", "block 词应产生关键词拦截")
    H.assertTrue(afterSecond > afterFirst, "被关键词拦下的消息仍应累积评分")
    H.assertTrue(afterFirst > 0, "block 词在开关开启时应给 1 分")
end

local function testKeywordPointsRespectGlobalSwitch()
    local db = { keywords = keywords(), scores = {} }
    local base = { keywordEnabled = false, scoreEnabled = true, threshold = 99,
        halfLifeMinutes = 10, keywordCountsAsScore = true }
    H.assertNil(ChatHook.BuildDecision(db, base, "say", "张三-甲", "张三", "代练", 1000),
        "关闭关键词过滤后不应拦截")
    H.assertEqual(db.scores["张三-甲"].score, 0, "关闭关键词过滤后不应有关键词分")

    db.scores = {}
    base.keywordEnabled = true
    ChatHook.BuildDecision(db, base, "say", "张三-甲", "张三", "代练", 1000)
    H.assertEqual(db.scores["张三-甲"].score, 1, "block 词在开关开启时给 1 分")
end
```

把这些函数加入文件末尾的调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，报 "attempt to call field 'EvaluateKeywords' (a nil value)"。

- [ ] **步骤 3：改 `API/ChatHook.lua`**

1. 新增 `ChatHook.EvaluateKeywords(db, settings, text)`：先判 `settings.keywordEnabled`，为假返回 `nil, 0`；否则 `ns.KeywordFilter.New(db.keywords):MatchAll(text)`，按 `db.keywords[name].action` 分桶（缺省 `"block"`；`score` 取 `weight`，缺省 2，夹取到 1–5，取最大值），返回首个 block 词名与最大分值。
2. 新增 `ChatHook.ResolvePlayerVerdict(db, senderKey)`：先 `ns.Blacklist.New(db.blacklist):Contains(senderKey)` → `"block"`；再 `ns.Blacklist.New(db.whitelist or {}, { exactOnly = true }):Contains(senderKey)` → `"allow"`；否则 `"inspect"`。
3. 把原 `local function buildDecision` 改为 `function ChatHook.BuildDecision(db, settings, kind, senderKey, displayName, text, now)`，内部用 `EvaluateKeywords` 的返回值算出 `keywordPoints`（有 score 词 → 取该分值；只有 block 词且 `settings.keywordCountsAsScore` 为真 → 1；两类都有取较大值），再把 `{ text = text, keywordPoints = keywordPoints }` 传给 `ScoreEngine.Evaluate`。
4. `BuildDecision` 的返回优先级不变：关键词命中先返回 `reasonKey == "keyword"` 的决定，其次才是分值达阈值。
5. `onChatEvent` 中把黑名单独段判定替换为 `ResolvePlayerVerdict`：`"block"` → 记录黑名单拦截并 `return true`；`"allow"` → `return`（放行）；`"inspect"` → 继续走 `Policy.ShouldInspect` 与 `BuildDecision`。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add API/ChatHook.lua tests/test_chathook.lua
git commit -m "feat: 关键词按动作分流拦截与计分，并接入白名单判定"
```

---

### 任务 5：界面文本与右键「加入白名单」

**文件：**

- 修改：`API/Locale.lua`、`API/ContextMenu.lua`、`tests/ingame/verify.lua`

- [ ] **步骤 1：加文案到 `API/Locale.lua`**

新增以下键（值照抄）：

```lua
L.CATEGORY_WHITELIST = "白名单"
L.ACTION_BLOCK = "拦截"
L.ACTION_SCORE_FMT = "加分 %.0f"
L.BUTTON_SET_BLOCK = "设为拦截"
L.BUTTON_SET_SCORE = "设为加分"
L.INPUT_PLACEHOLDER_WHITELIST = "输入 名字-服务器 后回车添加"
L.INPUT_WHITELIST_HINT = "精确匹配；只填角色名不会跨服生效"
L.LIST_EMPTY_WHITELIST = "白名单是空的。"
L.CONTEXT_ADD_WHITELIST = "加入白名单"
```

同时把 `L.TOGGLE_KEYWORD_COUNTS_TOOLTIP` 改为 `"被拦截的关键词消息是否也给发送者加分。"`。

- [ ] **步骤 2：改 `API/ContextMenu.lua`**

新增 `addToWhitelist(name)`（写 `db.whitelist[string.lower(name)] = { name = name, addedAt = ns.ChatHook.Now() }` 后 `RebuildLists`），并在 `modifyPlayerMenu` 里按「黑名单 → 白名单 → 关键词」的顺序追加按钮。

- [ ] **步骤 3：同步 `tests/ingame/verify.lua` 的 F 组**

在 `EnumerateElementDescriptions` 循环里增加 `whitelistButtons` 计数（匹配 `"加入白名单"`），并新增断言：

```lua
check(whitelistButtons == 1, tag .. " 应恰好追加一个“加入白名单”按钮")
```

把该组末尾的人工确认文案改为「确认三个按钮和暴雪原有条目共存且顺序正常」。

- [ ] **步骤 4：验证**

运行：`lua tests/run.lua`
预期：PASS（本次不新增离线断言，只需确认没有破坏既有用例）。

- [ ] **步骤 5：Commit**

```bash
git add API/Locale.lua API/ContextMenu.lua tests/ingame/verify.lua
git commit -m "feat: 玩家右键菜单支持加入白名单"
```

---

### 任务 6：设置面板的关键词动作与白名单列表

**文件：**

- 修改：`API/SettingsPanel.lua`、`tests/ingame/verify.lua`

- [ ] **步骤 1：改关键词列表行**

`rebuildKeywords` 中，右侧文本改为 `tostring(entry.type) .. " · " .. actionText`（`actionText` 为 `L.ACTION_BLOCK` 或 `string.format(L.ACTION_SCORE_FMT, weight or 2)`），内置词仍追加 `L.LIST_KEYWORD_BUILTIN_SUFFIX`。

动作切换复用 `placeRow` 的 `blacklist` 槽位：

```lua
actions = {
    blacklist = function() ... end,   -- 固定回调名，见 placeRow 的 ROW_BUTTONS
    remove = function() ... end,
}
```

在回调里按当前 `action` 翻转（`block` ↔ `score`，`score` 写 `weight = 2`），并调用 `SettingsPanel.RebuildLists()`。

该槽位按钮的文案在创建时被固定为 `L.BUTTON_BLACKLIST`（`acquireRow` 第 157 行），必须在 `rebuildKeywords` 里按当前动作改写，否则关键词行会显示「黑名单」：

```lua
local row = placeRow(list, i, name, rightText, { blacklist = toggle, remove = remove })
row.blacklist:SetText(entry.action == "score" and L.BUTTON_SET_BLOCK or L.BUTTON_SET_SCORE)
```

`rebuildScores` 里也要显式 `row.blacklist:SetText(L.BUTTON_BLACKLIST)`，因为行对象按序号复用，关键词列表改过文案后会被评分列表复用。

- [ ] **步骤 2：新增白名单子分类**

在 `SettingsPanel.Register` 里、`Settings.RegisterAddOnCategory(category)` 之前，照 `blacklist` 的写法新增：

```lua
SettingsPanel.whitelistCategory, SettingsPanel.whitelistFrame =
    createListCategory(category, "ChatWardenWhitelistFrame", L.CATEGORY_WHITELIST)
```

顺序必须排在黑名单之后，供 verify.lua 按索引断言。

- [ ] **步骤 3：新增 `rebuildWhitelist`**

照 `rebuildBlacklist` 实现：列表数据用 `ns.Blacklist.New(current.whitelist or {}, { exactOnly = true }):List()`，行右侧显示 `entry.key`，只有「删除」按钮；输入框提示用 `L.INPUT_PLACEHOLDER_WHITELIST`，标签提示用 `L.INPUT_WHITELIST_HINT`；空列表提示 `L.LIST_EMPTY_WHITELIST`；在 `RebuildLists` 里调用。

- [ ] **步骤 4：同步 `tests/ingame/verify.lua` 的 C 组**

子分类数量断言从 `#subcategories == 5` 改为 `== 6`，`expected` 列表追加 `{ name = "白名单", layout = "Canvas" }`，并把人工确认文案改为「六个子分类」。

- [ ] **步骤 5：验证**

运行：`lua tests/run.lua`
预期：PASS。

游戏内（用户自行执行）：`/reload` 后依次确认关键词行显示「包含 · 拦截」、点「设为加分」后行为与显示同步、白名单列表可增删、右键「加入白名单」后该玩家不再被拦。

- [ ] **步骤 6：Commit**

```bash
git add API/SettingsPanel.lua tests/ingame/verify.lua
git commit -m "feat: 设置面板支持切换关键词动作与管理白名单"
```

---

### 任务 7：文档同步

**文件：**

- 修改：`docs/scoring.md`、`docs/settings.md`、`docs/architecture.md`、`README.md`

- [ ] **步骤 1：更新 `docs/scoring.md`**

- 信号表的「关键词命中」一行改为「关键词动作」：`block` 词 +1（受「关键词命中计入评分」控制），`score` 词按权重（默认 2，取同条消息最大值）。
- 「关键词计分」一节重写为「关键词动作」：解释 `block`/`score`、总开关控制整个关键词阶段、被拦消息仍累积评分。
- 「屏蔽与恢复」保持不变。

- [ ] **步骤 2：更新 `docs/settings.md`**

- 常规表：`keywordCountsAsScore` 的作用改为「被拦截的关键词消息是否也加分」。
- 关键词一节：说明每行显示「匹配模式 · 动作」、行内「设为加分 / 设为拦截」、新增词默认拦截。
- 新增「白名单」一节：精确匹配、不跨服、位于黑名单之后。

- [ ] **步骤 3：更新 `docs/architecture.md`**

- 文件职责表：`Core/Storage.lua` 补「v1→v2 迁移」，`Core/Blacklist.lua` 补「精确匹配选项」。
- 消息处理流程：在黑名单之后插入白名单分支，并注明「关键词命中不短路评分」。
- 扩展方式表：新增评分信号、新增频道类别两行保持；补一行「新增关键词动作」的改动点。

- [ ] **步骤 4：更新 `README.md`**

功能列表的两条改为新的默认分组描述（7 条内置词拦截、7 条计分），并补一条「白名单」。

- [ ] **步骤 5：验证并提交**

运行：`lua tests/run.lua`（预期 PASS）、`npx markdownlint docs/*.md`（只允许既有的 MD013 行长告警）

```bash
git add docs/scoring.md docs/settings.md docs/architecture.md README.md
git commit -m "docs: 同步关键词动作模型与白名单说明"
```

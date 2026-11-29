# ChatWarden Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 构建一个魔兽世界：无限（Forever）的聊天过滤插件，按关键词过滤聊天、对刷屏玩家自动评分并屏蔽、维护黑名单、把被过滤的消息集中显示在专用聊天 tab，并在游戏设置菜单里提供原生两级折叠的配置界面。

**Architecture:** 分为 Core（纯逻辑层，不调用任何游戏 API）与 API（适配层，唯一接触游戏 API 的地方）两层。Core 层的所有时间戳由调用方以参数传入，因此可以用本地 Lua 5.1 解释器离线跑断言测试。API 层负责把聊天事件转成 Core 的输入、把 Core 的判定结果转成游戏里的动作（隐藏消息、写聊天 tab、注册设置项）。

**Tech Stack:** Lua 5.1（WoW 沙箱）、WoW `Settings` 框架（垂直布局 + 画布布局子分类）、`ChatFrameUtil.AddMessageEventFilter` 过滤器、`FCF_OpenTemporaryWindow` 临时聊天窗、本地测试用 `D:\Dev\lua-5.1.5_Win64_bin\lua5.1.exe`。

**Spec:** `docs/superpowers/specs/2026-11-29-chat-warden-design.md`

---

## Global Constraints

以下约束适用于每一个任务。实现时不得违反。

**语言与客户端**

- 目标客户端：魔兽世界：无限（Forever），Interface `16001`。`.toc` 中写 `## Interface: 16001`。
- 发布前用 `select(4, GetBuildInfo())` 核对实际构建号。
- 插件界面文本**仅简体中文**，全部集中在 `API/Locale.lua`，不使用客户端的本地化字符串（频道名等按第 4 节的规则自行判定）。

**代码规范**

- 严格 Lua 5.1 语法：禁止 `//` 注释、`goto`、位运算符、`utf8` 库、`table.unpack`（用 `unpack`）。
- WoW 沙箱禁止：`io`、`require`、`dofile`、`loadfile`、`loadstring`、`debug` 库、完整的 `os` 表（只有全局 `date`、`time`、`difftime`）。
- 插件代码不写 `os.time`；`Core/` 层完全不碰时间函数，时间戳一律由参数传入。
- 命名空间：每个文件用 `local ADDON_NAME, ns = ...` 取插件私有表，所有导出挂在 `ns` 下，不写全局。
- 事件驱动，不用 `OnUpdate` 轮询。

**分层约束（硬性）**

- `Core/` 层的任何文件都**不得**出现以下标识符：`CreateFrame`、`GetTime`、`ChatFrameUtil`、`C_`、`Settings`、`SetChatWindowName`、`FCF_`、`Ambiguate`、`EventRegistry`、`MenuUtil`、`StrSplit`、`GetPlayerInfoByGUID`。
- `Core/` 层只能使用 Lua 5.1 标准库（`string`、`table`、`math`、`coroutine`）与 `select`。
- `Core/` 层的函数签名里不能出现 `frame`、`ui` 之类与游戏 UI 相关的对象。

**测试约束**

- 离线测试命令固定为：`"D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua`
- `tests/run.lua` 退出码非 0 表示失败；成功时输出 `PASS` 计数且退出码为 0。
- 每个任务的「写测试」步骤必须真的失败一次（确认测试能捕获缺陷），再写实现。

**数据存储**

- 存档表名 `ChatWardenDB`，账号级（`.toc` 写 `## SavedVariables: ChatWardenDB`，不加 `PerCharacter`）。
- 存档根字段含 `version`（整数）。读盘时缺字段用默认值补齐，不覆盖用户已有数据。

**不做的事（YAGNI）**

- 不做跨服/战网消息的独立策略（`CHAT_MSG_BN` 系列不注册过滤器）。
- 不做聊天记录导出、云同步、其它客户端（零售/经典）兼容。
- 不引入 Ace3 等第三方库。
- 不做插件自带的图形化配置窗口——配置界面一律用暴雪原生设置菜单。

---

## File Structure

```
ChatWarden.toc              元数据：Interface、Title、Version、SavedVariables、加载顺序
ChatWarden.lua              引导：初始化、模块装配、事件注册、斜杠命令
Core/                       纯逻辑层（不依赖游戏 API，可离线测试）
  Storage.lua               存档结构、默认值、版本迁移
  KeywordFilter.lua         关键词匹配（包含 / 整词）
  ScoreEngine.lua           评分信号计算、累加、衰减、阈值判定
  Policy.lua                频道分类与豁免判定
  Blacklist.lua             黑名单查询（含跨 realm 前缀匹配）
API/                        适配层（唯一接触游戏 API 的地方）
  Locale.lua                全部界面文本（中文）
  ChatHook.lua              过滤器注册/注销、消息字段提取、去重
  ScoreStore.lua            评分状态持久化与周期写盘
  FilteredTab.lua           过滤信息聊天 tab
  SettingsPanel.lua         设置菜单（两级折叠结构）
tests/                      离线测试
  run.lua                   测试入口：加载 Core 文件并执行断言
  harness.lua               断言辅助函数
  test_storage.lua          Storage 的断言
  test_keywordfilter.lua    KeywordFilter 的断言
  test_scoreengine.lua      ScoreEngine 的断言
  test_policy.lua           Policy 的断言
  test_blacklist.lua        Blacklist 的断言
docs/                       项目文档
  architecture.md           架构与数据流
  scoring.md                评分算法详解
  settings.md               设置项说明
  development.md            开发与测试流程
```

**文件职责边界**

- `Core/` 每个文件只做一件事，且不依赖其他 `Core/` 文件之外的东西（`Core/` 内部允许互相调用，但不允许反向依赖 `API/`）。
- `API/ChatHook.lua` 是唯一知道「聊天事件长什么样」的文件；`Core/Policy.lua` 只接收已经归类好的频道标识。
- `API/SettingsPanel.lua` 是唯一知道「设置项怎么注册」的文件；它只读写 `Storage` 暴露的接口。

---

## Task 1: 骨架、测试运行器与存储层

**Files:**
- Create: `ChatWarden.toc`
- Create: `ChatWarden.lua`
- Create: `Core/Storage.lua`
- Create: `tests/harness.lua`
- Create: `tests/run.lua`
- Create: `tests/test_storage.lua`

**Interfaces:**
- Consumes: 无（首个任务）
- Produces:
  - `ns.Storage` 模块，提供：
    - `Storage.GetDB()` → 返回 `ChatWardenDB` 表；若全局不存在则**创建并回写**该全局，保证默认值补齐链路不失效
    - `Storage.EnsureDefaults(db)` → 补齐缺失字段，返回 `db`；传入非表时创建新表并回写到 `ChatWardenDB`
    - `Storage.CopyDefaults()` → 设置项默认值的新表（深拷贝嵌套的 `channels`）
    - `Storage.BUILTIN_KEYWORDS` → 内置关键词数组（14 条，只读）
    - `Storage.CURRENT_VERSION` → 整数 `1`

- [ ] **Step 1: 写失败的测试**

创建 `tests/harness.lua`：

```lua
-- 极简断言工具：只依赖 Lua 5.1 标准库
local H = {}

H.failures = {}
H.passed = 0

-- 加载一个 Core 模块文件。
-- Core 文件的写法是「局部表 + return 该表」，因此这里用 loadfile 直接执行，
-- 拿到它 return 的模块表。loadfile / setfenv 只在本地解释器里可用，
-- 这些文件不会进入游戏。
local function loadModule(path)
    local chunk = assert(loadfile(path))
    return chunk()
end

H.loadModule = loadModule

function H.assertEqual(actual, expected, message)
    if actual == expected then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望: %s\n    实际: %s",
            message or "断言失败",
            tostring(expected),
            tostring(actual)
        )
    end
end

function H.assertTrue(value, message)
    H.assertEqual(value and true or false, true, message)
end

function H.assertFalse(value, message)
    H.assertEqual(value and true or false, false, message)
end

function H.assertNil(value, message)
    H.assertEqual(value, nil, message)
end

function H.assertNotNil(value, message)
    H.assertEqual(value ~= nil, true, message)
end

function H.assertNear(actual, expected, tolerance, message)
    if type(actual) == "number" and math.abs(actual - expected) <= tolerance then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望: %s (+/- %s)\n    实际: %s",
            message or "数值断言失败",
            tostring(expected), tostring(tolerance), tostring(actual)
        )
    end
end

function H.assertContains(haystack, needle, message)
    if type(haystack) == "string" and haystack:find(needle, 1, true) then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望包含: %s\n    实际: %s",
            message or "字符串包含断言失败", tostring(needle), tostring(haystack)
        )
    end
end

function H.report()
    if #H.failures == 0 then
        print(string.format("PASS: %d 项断言全部通过", H.passed))
        return 0
    end
    print(string.format("FAIL: %d 项失败, %d 项通过", #H.failures, H.passed))
    for i = 1, #H.failures do
        print(string.format("  [%d] %s", i, H.failures[i]))
    end
    return 1
end

return H
```

创建 `tests/test_storage.lua`（本任务的测试）：

```lua
local H = require("tests.harness")
local Storage = H.loadModule("Core/Storage.lua")

local function testDefaultsAreFilled()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.settings, "settings 应被补齐")
    H.assertEqual(db.settings.enabled, true, "插件默认启用")
    H.assertEqual(db.settings.keywordEnabled, true, "关键词过滤默认启用")
    H.assertEqual(db.settings.scoreEnabled, true, "自动评分默认启用")
    H.assertEqual(db.settings.filteredTabEnabled, true, "过滤信息 tab 默认启用")
    H.assertEqual(db.settings.threshold, 10, "屏蔽阈值默认 10")
    H.assertEqual(db.settings.halfLifeMinutes, 10, "半衰期默认 10 分钟")
    H.assertEqual(db.settings.exemptFriends, true, "默认豁免好友与队友")
    H.assertEqual(db.settings.keywordCountsAsScore, true, "关键词命中默认计入评分")
    H.assertEqual(db.settings.logLimit, 200, "过滤记录上限默认 200")
    H.assertEqual(db.version, Storage.CURRENT_VERSION, "版本号应写入")
end

local function testBuiltinKeywordsArePresent()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertEqual(#Storage.BUILTIN_KEYWORDS, 14, "内置词表 14 条")
    H.assertNotNil(db.keywords["代练"], "应包含内置词「代练」")
    H.assertEqual(db.keywords["代练"].type, "包含", "默认匹配方式为包含")
    H.assertEqual(db.keywords["代练"].builtin, true, "内置词应标记 builtin")
end

local function testRemovedBuiltinStaysRemoved()
    local db = { removedBuiltin = { ["代练"] = true } }
    Storage.EnsureDefaults(db)

    H.assertNil(db.keywords["代练"], "用户移除的内置词不应被加回")
    H.assertNotNil(db.keywords["代打"], "未移除的内置词仍应存在")
end

local function testUserValuesAreNotOverwritten()
    local db = {
        settings = { threshold = 25 },
        keywords = { ["我的词"] = { type = "整词", builtin = false } },
        blacklist = { ["张三-甲"] = { name = "张三" } },
    }
    Storage.EnsureDefaults(db)

    H.assertEqual(db.settings.threshold, 25, "已有设置不应被默认值覆盖")
    H.assertEqual(db.keywords["我的词"].type, "整词", "已有关键词不应被覆盖")
    H.assertNotNil(db.blacklist["张三-甲"], "已有黑名单不应被覆盖")
end

local function testCopyDefaultsReturnsFreshTable()
    local a = Storage.CopyDefaults()
    local b = Storage.CopyDefaults()
    a.threshold = 99
    H.assertEqual(b.threshold, 10, "CopyDefaults 每次应返回新表")

    -- 嵌套表也必须独立，否则改一份会污染另一份
    a.channels.general = false
    H.assertEqual(b.channels.general, true, "CopyDefaults 的嵌套 channels 表也应是独立副本")
    H.assertEqual(Storage.CopyDefaults().channels.general, true, "模块级默认值不应被外部改写")
end

local function testGetDBCreatesMissingGlobal()
    _G.ChatWardenDB = nil
    local db = Storage.GetDB()
    H.assertNotNil(db, "全局缺席时 GetDB 应创建存档表")
    H.assertEqual(_G.ChatWardenDB, db, "GetDB 创建的表应回写到全局")
    Storage.EnsureDefaults(db)
    H.assertNotNil(db.keywords["代练"], "全局缺席时也应写入默认词表")
    _G.ChatWardenDB = nil
end

local function testEnsureDefaultsHandlesNonTable()
    local db = Storage.EnsureDefaults(nil)
    H.assertNotNil(db, "EnsureDefaults 传入非表时应返回一张表")
    H.assertEqual(_G.ChatWardenDB, db, "EnsureDefaults 应把补齐后的表回写到全局")
    H.assertNotNil(db.keywords["代练"], "非表入参也应写入默认词表")
    _G.ChatWardenDB = nil
end

local function testEnsureDefaultsKeepsExistingSave()
    -- 入参非表但全局已有真实存档时，不能覆盖用户数据
    local saved = { settings = { threshold = 33 }, keywords = { ["我的词"] = { type = "整词" } } }
    _G.ChatWardenDB = saved
    local db = Storage.EnsureDefaults(nil)
    H.assertEqual(db, saved, "应复用已有的全局存档")
    H.assertEqual(db.settings.threshold, 33, "已有设置不能被默认值覆盖")
    H.assertNotNil(db.keywords["我的词"], "已有关键词不能被覆盖")
    _G.ChatWardenDB = nil
end

testDefaultsAreFilled()
testBuiltinKeywordsArePresent()
testRemovedBuiltinStaysRemoved()
testUserValuesAreNotOverwritten()
testCopyDefaultsReturnsFreshTable()
testGetDBCreatesMissingGlobal()
testEnsureDefaultsHandlesNonTable()
testEnsureDefaultsKeepsExistingSave()
```

创建 `tests/run.lua`：

```lua
-- 测试入口：加载 Core 层并执行断言
-- 用法: "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
package.path = "./?.lua;" .. package.path

local H = require("tests.harness")

local TEST_FILES = {
    "tests.test_storage",
    "tests.test_keywordfilter",
    "tests.test_scoreengine",
    "tests.test_policy",
    "tests.test_blacklist",
}

for _, name in ipairs(TEST_FILES) do
    local ok, err = pcall(require, name)
    if not ok then
        print(string.format("加载测试文件失败: %s\n%s", name, tostring(err)))
        os.exit(1)
    end
end

os.exit(H.report())
```

> 注意：`tests/run.lua` 只在本地解释器里运行，允许用 `require` / `os.exit`。它不在插件的 `.toc` 里，不会进入游戏。

- [ ] **Step 2: 运行测试，确认失败**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望输出：加载 `tests.test_storage` 失败，因为 `Core/Storage` 还不存在（报错含 `module 'Core.Storage' not found`）。退出码非 0。

- [ ] **Step 3: 实现 `Core/Storage.lua`**

```lua
-- 存档结构、默认值与版本迁移。不依赖任何游戏 API。
local M = {}

local Storage = M

Storage.CURRENT_VERSION = 1

-- 只读：消费方不得修改本数组，否则会污染模块状态
Storage.BUILTIN_KEYWORDS = {
    "代练", "代打", "带本", "带刷", "工作室", "脚本", "外挂",
    "秒团", "拉人", "招募", "收徒", "出售", "代售", "私聊我",
}

local DEFAULT_CHANNEL_FLAGS = {
    general = true,      -- 综合频道
    zone = true,         -- 其它区域频道（交易、寻求组队等）
    custom = true,       -- 自定义频道
    say = true,          -- 说
    yell = true,         -- 喊
    whisper = true,      -- 密语
}

local DEFAULT_SETTINGS = {
    enabled = true,
    keywordEnabled = true,
    scoreEnabled = true,
    filteredTabEnabled = true,
    threshold = 10,
    halfLifeMinutes = 10,
    exemptFriends = true,
    keywordCountsAsScore = true,
    logLimit = 200,
    channels = DEFAULT_CHANNEL_FLAGS,
}

function Storage.CopyDefaults()
    local copy = {}
    for key, value in pairs(DEFAULT_SETTINGS) do
        if type(value) == "table" then
            local inner = {}
            for k, v in pairs(value) do
                inner[k] = v
            end
            copy[key] = inner
        else
            copy[key] = value
        end
    end
    return copy
end

function Storage.EnsureDefaults(db)
    if type(db) ~= "table" then
        -- 入参不是表时，优先复用已有的全局存档——直接新建会覆盖用户数据。
        -- 只有全局也不存在时才创建并回写，保证「首次运行写入默认词表」这条链路不失效。
        local existing = _G.ChatWardenDB
        if type(existing) == "table" then
            db = existing
        else
            db = {}
            _G.ChatWardenDB = db
        end
    end

    db.version = db.version or Storage.CURRENT_VERSION

    if type(db.settings) ~= "table" then
        db.settings = {}
    end
    local defaults = Storage.CopyDefaults()
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            if type(db.settings[key]) ~= "table" then
                db.settings[key] = {}
            end
            for k, v in pairs(value) do
                if db.settings[key][k] == nil then
                    db.settings[key][k] = v
                end
            end
        elseif db.settings[key] == nil then
            db.settings[key] = value
        end
    end

    if type(db.keywords) ~= "table" then
        db.keywords = {}
    end
    if type(db.removedBuiltin) ~= "table" then
        db.removedBuiltin = {}
    end
    if type(db.blacklist) ~= "table" then
        db.blacklist = {}
    end
    if type(db.scores) ~= "table" then
        db.scores = {}
    end
    if type(db.filteredLog) ~= "table" then
        db.filteredLog = {}
    end

    for _, word in ipairs(Storage.BUILTIN_KEYWORDS) do
        if db.keywords[word] == nil and not db.removedBuiltin[word] then
            db.keywords[word] = { type = "包含", builtin = true }
        end
    end

    return db
end

function Storage.GetDB()
    -- 客户端通常会在插件代码执行前创建 ChatWardenDB 全局；
    -- 但本客户端早期版本有过「写入但未恢复」的报告，所以这里兜住全局缺席的情况，
    -- 否则整条「读盘→补默认→写回」链路会静默失效。
    local db = _G.ChatWardenDB
    if type(db) ~= "table" then
        db = {}
        _G.ChatWardenDB = db
    end
    return db
end

local _, addonNS = ...
if addonNS then
    addonNS.Storage = M
end

return M
```

- [ ] **Step 5: 创建 `ChatWarden.toc`**

```
## Interface: 16001
## Title: ChatWarden
## Author: Oishi
## Version: 0.1.0
## Notes: 聊天过滤插件：关键词过滤、自动评分屏蔽、黑名单、过滤信息 tab
## SavedVariables: ChatWardenDB
## IconTexture: Interface\ChatFrame\UI-ChatIcon-Chat-Up

Core\Storage.lua
ChatWarden.lua
```

> 后续任务会往 `.toc` 里追加自己创建的文件行。本任务只列出已存在的文件——
> 缺失的文件会让 `check` 报「.toc 行指向不存在的文件」。

- [ ] **Step 6: 创建 `ChatWarden.lua`（引导骨架）**

```lua
-- ChatWarden 引导
local ADDON_NAME, ns = ...

ns.addonName = ADDON_NAME

-- 各模块在此挂载到 ns 上（后续任务补充装配代码）

-- 斜杠命令占位，具体实现见 Task 9
```

- [ ] **Step 7: 运行测试，确认通过**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：仍会因 `tests.test_keywordfilter` 等文件不存在而报错——**先把 `tests/run.lua` 里的 `TEST_FILES` 临时只留 `tests.test_storage`**，跑通后再恢复。

改后的 `TEST_FILES`：

```lua
local TEST_FILES = {
    "tests.test_storage",
}
```

期望输出：`PASS: 32 项断言全部通过`，退出码 0。

- [ ] **Step 8: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add ChatWarden.toc ChatWarden.lua Core/Storage.lua tests/ && git commit -m "feat: 搭建插件骨架、测试运行器与存储层"
```

---

## Task 2: 关键词匹配

**Files:**
- Create: `Core/KeywordFilter.lua`
- Create: `tests/test_keywordfilter.lua`
- Modify: `tests/run.lua`（把 `tests.test_keywordfilter` 加回 `TEST_FILES`）
- Modify: `ChatWarden.toc`（追加 `Core\KeywordFilter.lua`）

**Interfaces:**
- Consumes: `ns.Storage`（`Storage.EnsureDefaults` 产出的 `db.keywords` 结构）
- Produces:
  - `ns.KeywordFilter.New(keywords)` → 匹配器对象
  - 匹配器方法 `Match(text)` → `keywordName`（命中的关键词）或 `nil`。**只返回这一个值**——内部查找函数会带回匹配位置，实现必须只透出关键词名，否则调用方 `table.insert(t, f:Match(x))` 会因「参数个数不对」报错。
  - 匹配器方法 `MatchAll(text)` → 命中关键词数组（**按关键词名排序**，用于「命中多个只算一次」的判定）。关键词表以名字为键，注册顺序不可恢复，排序是唯一确定的顺序；`Match` 返回的也是这份排序里的第一个。
  - 匹配器方法 `IsEmpty()` → `boolean`

- [ ] **Step 1: 写失败的测试**

创建 `tests/test_keywordfilter.lua`：

```lua
local H = require("tests.harness")
local KeywordFilter = H.loadModule("Core/KeywordFilter.lua")

local function newFilter()
    return KeywordFilter.New({
        ["代练"] = { type = "包含", builtin = true },
        ["带本"] = { type = "整词", builtin = true },
    })
end

local function testCaseInsensitive()
    local f = newFilter()
    H.assertEqual(f:Match("求DAI练"), nil, "英文大写不应影响中文匹配")
    H.assertNotNil(f:Match("求代练"), "应命中「代练」")

    -- 大小写不敏感必须用 ASCII 关键词验证——纯中文的用例删掉 lower 也不会失败。
    -- 关键词侧也要覆盖：用户添加的缩写常是大写（如 WTS），必须能匹配小写文本。
    local ascii = KeywordFilter.New({ ["spam"] = { type = "包含" } })
    H.assertEqual(ascii:Match("这里有SPAM广告"), "spam", "大写 ASCII 关键词应命中")
    H.assertEqual(ascii:Match("这里有spam广告"), "spam", "小写 ASCII 关键词应命中")
    H.assertEqual(ascii:Match("这里有Spam广告"), "spam", "混合大小写应命中")

    local upper = KeywordFilter.New({ ["WTS"] = { type = "包含" } })
    H.assertEqual(upper:Match("这里有wts广告"), "WTS", "大写关键词应匹配小写文本")
    H.assertEqual(upper:Match("这里有WTS广告"), "WTS", "大写关键词应匹配大写文本")
end

local function testMatchReturnsExactlyOneValue()
    local f = newFilter()
    H.assertEqual(select("#", f:Match("求代练")), 1, "Match 命中时只应返回一个值")
    H.assertEqual(select("#", f:Match("无关内容")), 1, "Match 未命中时也只应返回一个值")

    -- 调用方常见的写法：直接塞进 table.insert，参数个数不对会报错
    local collected = {}
    table.insert(collected, f:Match("求代练"))
    H.assertEqual(#collected, 1, "Match 的返回值应能直接传给 table.insert")
end

local function testEmptyAndBlankKeywordsAreSkipped()
    local f = KeywordFilter.New({ [""] = { type = "包含" } })
    H.assertTrue(f:IsEmpty(), "空关键词名应被跳过")
    H.assertNil(f:Match("任意内容"), "空关键词名不应命中任何文本")

    local blank = KeywordFilter.New({ ["   "] = { type = "包含" } })
    H.assertTrue(blank:IsEmpty(), "纯空白关键词名应被跳过")
    H.assertNil(blank:Match("任意 内容"), "纯空白关键词名不应命中任何文本")
end

local function testSubstringMatch()
    local f = newFilter()
    H.assertEqual(f:Match("求代练加微信"), "代练", "包含模式应命中子串")
    H.assertNil(f:Match("找人带本一起"), "整词模式下前后紧邻汉字时应不命中")
end

local function testWholeWordRejectsAdjacentHan()
    local f = newFilter()
    H.assertNil(f:Match("带本子"), "整词模式不应命中「带本子」")
    H.assertEqual(f:Match("带本!"), "带本", "整词模式应命中后接非汉字的情况")
    H.assertEqual(f:Match("(带本)"), "带本", "整词模式应命中被符号包围的情况")
    H.assertEqual(f:Match("带本 "), "带本", "整词模式应命中后接空格的情况")
end

local function testWholeWordRejectsRealFalsePositive()
    -- 真实的误伤场景：整词模式用于避免「代练」命中「代练师」「代练员」这类更长的词。
    -- 注意整词模式的判定是「前后不是汉字」——因此「求代练」这种前后都是汉字的写法
    -- 在整词模式下**不**命中；需要拦它请用默认的包含模式。
    local f = KeywordFilter.New({ ["代练"] = { type = "整词" } })
    H.assertNil(f:Match("代练师"), "整词模式不应命中「代练师」")
    H.assertNil(f:Match("代练员"), "整词模式不应命中「代练员」")
    H.assertNil(f:Match("我找代练师"), "整词模式不应命中「我找代练师」")
    H.assertNil(f:Match("求代练"), "整词模式要求前后不是汉字，「求代练」不命中")
    H.assertEqual(f:Match("代练"), "代练", "整词模式应命中完全相等的词")
    H.assertEqual(f:Match("[代练]"), "代练", "整词模式应命中被符号包围的情况")

    -- 包含模式（默认）才是拦「求代练」的那一个
    local contains = KeywordFilter.New({ ["代练"] = { type = "包含" } })
    H.assertEqual(contains:Match("求代练"), "代练", "包含模式应命中「求代练」")
    H.assertEqual(contains:Match("代练师"), "代练", "包含模式应命中「代练师」")
end

local function testMatchAllReturnsEachKeywordOnce()
    local f = newFilter()
    local all = f:MatchAll("代练 带本 代练")
    H.assertEqual(#all, 2, "同一关键词重复出现只算一次")
    H.assertEqual(all[1], "代练", "第一个命中是代练")
    H.assertEqual(all[2], "带本", "第二个命中是带本")
end

local function testEmptyFilterNeverMatches()
    local f = KeywordFilter.New({})
    H.assertTrue(f:IsEmpty(), "空词表应报告为空")
    H.assertNil(f:Match("代练"), "空词表不应命中")
end

local function testBuiltInTypeDefault()
    local f = KeywordFilter.New({ ["工作室"] = { builtin = true } })
    H.assertEqual(f:Match("某工作室招人"), "工作室", "缺省 type 应按包含处理")
end

testCaseInsensitive()
testMatchReturnsExactlyOneValue()
testEmptyAndBlankKeywordsAreSkipped()
testSubstringMatch()
testWholeWordRejectsAdjacentHan()
testWholeWordRejectsRealFalsePositive()
testMatchAllReturnsEachKeywordOnce()
testEmptyFilterNeverMatches()
testBuiltInTypeDefault()
```

- [ ] **Step 2: 运行测试，确认失败**

先把 `tests.test_keywordfilter` 加入 `tests/run.lua` 的 `TEST_FILES`，然后：

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：报错含 `module 'Core.KeywordFilter' not found`，退出码非 0。

- [ ] **Step 3: 实现 `Core/KeywordFilter.lua`**

```lua
-- 关键词匹配。纯逻辑：输入文本与关键词表，输出命中的关键词。
local M = {}

local KeywordFilter = M

-- 判断一个 UTF-8 字节是否属于中日韩统一表意文字（三字节，首字节 0xE4..0xE9）
local function isHanLeadByte(byte)
    return byte ~= nil and byte >= 0xE4 and byte <= 0xE9
end

-- 判断位置 pos 处的字符是否为汉字。
-- 汉字是 3 字节序列，首字节 0xE4..0xE9。
-- pos 指向字符的首字节；若 pos 落在某字符的续字节上，向前找到它的首字节再判断。
local function isHanAt(text, pos)
    local byte = string.byte(text, pos)
    if byte == nil then
        return false
    end
    if byte < 0x80 then
        return false                       -- ASCII 字符，一定不是汉字
    end
    if byte >= 0xC0 then
        return isHanLeadByte(byte)         -- 首字节
    end
    local scan = pos
    while scan >= 1 do
        local b = string.byte(text, scan)
        if b == nil or b < 0x80 or b >= 0xC0 then
            break
        end
        scan = scan - 1
    end
    return isHanLeadByte(string.byte(text, scan))
end

-- 整词判定：匹配片段的前后不能紧邻「会延长该词」的字符。
-- 汉字邻居一律 disqualify；ASCII 字母数字邻居只在关键词本身是字母数字时才 disqualify。
local function isWholeWord(text, startPos, endPos, keywordIsAlnum)
    local function disqualifies(neighborPos)
        local neighbor = string.byte(text, neighborPos)
        if neighbor == nil then
            return false
        end
        if isHanAt(text, neighborPos) then
            return true
        end
        if keywordIsAlnum then
            local isAlnum = (neighbor >= 0x30 and neighbor <= 0x39)
                or (neighbor >= 0x41 and neighbor <= 0x5A)
                or (neighbor >= 0x61 and neighbor <= 0x7A)
            return isAlnum
        end
        return false
    end

    if startPos > 1 and disqualifies(startPos - 1) then
        return false
    end
    if disqualifies(endPos + 1) then
        return false
    end
    return true
end

-- 找到首个命中，返回关键词名与结束位置
local function findFirst(self, text, lowerText)
    for i = 1, #self.entries do
        local entry = self.entries[i]
        local startPos = string.find(lowerText, entry.lower, 1, true)
        if startPos then
            local endPos = startPos + #entry.lower - 1
            if entry.wholeWord and not isWholeWord(text, startPos, endPos, entry.isAlnum) then
                -- 整词不成立时继续找下一个出现位置
                local searchFrom = startPos + 1
                while true do
                    startPos = string.find(lowerText, entry.lower, searchFrom, true)
                    if not startPos then
                        break
                    end
                    endPos = startPos + #entry.lower - 1
                    if isWholeWord(text, startPos, endPos, entry.isAlnum) then
                        return entry.name, startPos, endPos
                    end
                    searchFrom = startPos + 1
                end
            else
                return entry.name, startPos, endPos
            end
        end
    end
    return nil
end

function KeywordFilter.New(keywords)
    local self = { entries = {} }
    if type(keywords) == "table" then
        -- 按键排序，保证 MatchAll 的顺序稳定
        local names = {}
        for name in pairs(keywords) do
            names[#names + 1] = name
        end
        table.sort(names)
        for _, name in ipairs(names) do
            -- 空关键词名（或纯空白名）会让 string.find(text, "", 1, true) 恒真，
            -- 也就是每条消息都会被拦——必须跳过。
            if name:match("^%s*$") == nil then
                local entry = keywords[name]
                self.entries[#self.entries + 1] = {
                    name = name,
                    lower = string.lower(name),
                    wholeWord = entry and entry.type == "整词",
                    isAlnum = name:match("^[%a%d]+$") ~= nil,
                }
            end
        end
    end

    -- 实例方法挂在实例上，调用形式为 matcher:Match(text)
    function self:IsEmpty()
        return #self.entries == 0
    end

    function self:Match(text)
        if type(text) ~= "string" or text == "" then
            return nil
        end
        -- findFirst 会带回匹配位置，这里只透出关键词名：
        -- 否则调用方 table.insert(t, f:Match(x)) 会因参数个数不对报错。
        local name = findFirst(self, text, string.lower(text))
        return name
    end

    function self:MatchAll(text)
        local results = {}
        if type(text) ~= "string" or text == "" then
            return results
        end
        local lowerText = string.lower(text)
        for i = 1, #self.entries do
            local entry = self.entries[i]
            local searchFrom = 1
            while true do
                local startPos = string.find(lowerText, entry.lower, searchFrom, true)
                if not startPos then
                    break
                end
                local endPos = startPos + #entry.lower - 1
                if not entry.wholeWord or isWholeWord(text, startPos, endPos, entry.isAlnum) then
                    results[#results + 1] = entry.name
                    break
                end
                searchFrom = startPos + 1
            end
        end
        return results
    end

    return self
end

local _, addonNS = ...
if addonNS then
    addonNS.KeywordFilter = M
end

return M
```

- [ ] **Step 4: 运行测试，确认通过**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：`PASS: 66 项断言全部通过`，退出码 0。

- [ ] **Step 5: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add Core/KeywordFilter.lua tests/test_keywordfilter.lua tests/run.lua ChatWarden.toc && git commit -m "feat: 实现关键词匹配（包含与整词两种模式）"
```

---

## Task 3: 评分引擎

**Files:**
- Create: `Core/ScoreEngine.lua`
- Create: `tests/test_scoreengine.lua`
- Modify: `tests/run.lua`
- Modify: `ChatWarden.toc`（追加 `Core\ScoreEngine.lua`）

**Interfaces:**
- Consumes: 无（自包含）
- Produces:
  - `ns.ScoreEngine.New()` → 引擎对象
  - `ns.ScoreEngine.SetConfig(engine, config)` → `config = { threshold = 10, halfLifeMinutes = 10, keywordCountsAsScore = true }`
  - `ns.ScoreEngine.Evaluate(engine, entry, message, now)` → 结果表 `{ score = number, blocked = boolean, signals = { {kind=, points=}, ... }, applied = number, capped = boolean, entry = table }`
    - `entry`：该玩家的评分记录 `{ score = number, updated = number, recentTexts = { [text] = { count = 次数, last = 时间戳 } }, recentTimes = { 秒级时间戳, ... }, reasons = { [kind] = true } }`
      （`recentTexts` 的值是 `{ count, last }` 两字段的表；读到旧版存档里的扁平数字值时会被就地升级）
    - `message`：`{ text = string, keywordHit = boolean }`
    - `now`：秒级时间戳（由调用方传入）
    - `signals[i].points` 是该信号的**名义分值**（与规格表一致）；`applied` 才是本条实际计入的分值（单条封顶 5 分），`capped` 表示是否因封顶被压缩。
  - `ns.ScoreEngine.DecayedScore(engine, entry, now)` → 衰减后的分值（不改 entry）
  - `ns.ScoreEngine.SIGNAL_KINDS` → 全部信号种类的集合（`{ repeatContent = true, ... }`）。**Core 层不持有中文显示名**——显示名在 `API/Locale.lua` 的 `SIGNAL_NAMES`。

- [ ] **Step 1: 写失败的测试**

创建 `tests/test_scoreengine.lua`：

```lua
local H = require("tests.harness")
local ScoreEngine = H.loadModule("Core/ScoreEngine.lua")

local function newEngine()
    local e = ScoreEngine.New()
    ScoreEngine.SetConfig(e, {
        threshold = 10,
        halfLifeMinutes = 10,
        keywordCountsAsScore = true,
    })
    return e
end

local function newEntry()
    return { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
end

local function testContactInfoScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789 详聊", keywordHit = false }, 1000)
    H.assertTrue(result.score > 0, "联系方式应加分")
    H.assertTrue(result.score <= 5, "单条消息合计不超过 5 分")
end

local function testSingleMessageCapsAtFive()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry,
        { text = "加QQ 123456789 www.abc.com 顶顶顶顶顶", keywordHit = true }, 1000)
    H.assertTrue(result.score <= 5, "多信号命中时合计仍应封顶 5 分")
end

local function testLinkScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "详见 http://example.com", keywordHit = false }, 1000)
    H.assertTrue(result.score > 0, "链接应加分")
end

local function testRepeatTextScoresMoreThanOnce()
    local e = newEngine()
    local entry = newEntry()
    local first = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    local second = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010)
    H.assertTrue(second.score > first.score, "重复内容应继续加分")
end

local function testRepeatDiminishes()
    -- 增量里混入了衰减，只能断言「严格递减」，具体分值由下面的用例覆盖
    local e = newEngine()
    local entry = newEntry()
    -- 第 1 次出现不记分，作为基线
    local s1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000).score
    local s2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010).score
    local s3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1020).score
    local s4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1030).score
    local inc2 = s2 - s1
    local inc3 = s3 - s2
    local inc4 = s4 - s3
    H.assertTrue(inc2 > 0, "第 2 次重复应有加分")
    H.assertTrue(inc3 < inc2, "第三次重复的增量应小于第二次")
    H.assertTrue(inc4 < inc3, "第四次重复的增量应继续递减")
end

local function testRepeatSignalPointsDiminish()
    -- 直接检查信号分值本身（增量里混入了衰减，只能断言严格递减）
    local e = newEngine()
    local entry = newEntry()
    local function signalPoints(result)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "repeatContent" then
                return signal.points
            end
        end
        return 0
    end

    -- 第 1 次出现不计分（还没有「重复」），第 2 次起才计分并递减
    local r1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    local r2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010)
    local r3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1020)
    local r4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1030)
    local r5 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1040)

    H.assertEqual(signalPoints(r1), 0, "第 1 次出现不算重复")
    H.assertEqual(signalPoints(r2), 2, "第 2 次重复得 2 分")
    H.assertEqual(signalPoints(r3), 1, "第 3 次重复得 1 分")
    H.assertEqual(signalPoints(r4), 0.5, "第 4 次重复得 0.5 分")
    H.assertEqual(signalPoints(r5), 0.5, "第 5 次重复仍是 0.5 分")
end

local function testFloodRateScores()
    local e = newEngine()
    local entry = newEntry()
    local result
    for i = 1, 5 do
        result = ScoreEngine.Evaluate(e, entry, { text = "消息" .. i, keywordHit = false }, 1000 + i)
    end
    H.assertEqual(result.score, 0, "10 秒内 5 条不应触发刷屏加分")
    result = ScoreEngine.Evaluate(e, entry, { text = "消息6", keywordHit = false }, 1006)
    H.assertTrue(result.score > 0, "第 6 条应触发刷屏加分")
end

local function testDecayHalvesScore()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 8
    entry.updated = 1000
    local after = ScoreEngine.DecayedScore(e, entry, 1000 + 600)
    H.assertNear(after, 4, 0.01, "一个半衰期后分值应减半")
end

local function testBlockedWhenAboveThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 10.5
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertTrue(result.blocked, "分值超过阈值应被屏蔽")
    H.assertEqual(result.score, 10.5, "普通消息不应额外加分")
end

local function testNotBlockedBelowThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 9.5
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertFalse(result.blocked, "分值低于阈值不应被屏蔽")
    H.assertEqual(result.score, 9.5, "普通消息不应额外加分")
end

local function testScoreAtThresholdBlocks()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 10
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertTrue(result.blocked, "等于阈值也应被屏蔽")
end

local function testKeywordHitOnlyCountsWhenEnabled()
    local e = newEngine()
    ScoreEngine.SetConfig(e, { threshold = 10, halfLifeMinutes = 10, keywordCountsAsScore = false })
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "代练", keywordHit = true }, 1000)
    H.assertEqual(result.score, 0, "关闭后关键词命中不计分")

    local e2 = newEngine()
    local entry2 = newEntry()
    local result2 = ScoreEngine.Evaluate(e2, entry2, { text = "代练", keywordHit = true }, 1000)
    H.assertTrue(result2.score > 0, "开启后关键词命中应计分")
end

local function testScoreCapsAtHundred()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 99
    entry.updated = 1000
    -- 必须始终传入同一个 entry（不是 Evaluate 的返回值），
    -- 否则每次迭代都拿到一张新的空记录，重复信号永远不累积，测不到上限。
    local result
    for i = 1, 20 do
        result = ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789", keywordHit = false }, 1000 + i)
    end
    H.assertEqual(entry.score, 100, "分值应被压在 100 上限")
    H.assertTrue(result.score <= 100, "返回值也不应超过 100")

    -- 继续发消息仍不应突破上限
    ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789", keywordHit = false }, 1021)
    H.assertEqual(entry.score, 100, "继续触发也不应突破 100 上限")
end

local function testSignalPointsMatchSpec()
    -- 规格表里的名义分值必须精确成立，而不只是「大于 0」
    local function pointsFor(kind, text, keywordHit)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordHit = keywordHit }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == kind then return signal.points end
        end
        return 0
    end

    H.assertEqual(pointsFor("contact", "加QQ 123456789", false), 5, "垃圾联系方式名义分值 5")
    H.assertEqual(pointsFor("link", "详见 http://example.com", false), 3, "链接名义分值 3")
    H.assertEqual(pointsFor("keyword", "代练", true), 1, "关键词命中名义分值 1")
end

local function testSignalsKeepNominalPointsWhenCapped()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry,
        { text = "加QQ 123456789 www.abc.com 顶顶顶顶顶", keywordHit = true }, 1000)
    H.assertEqual(result.applied, 5, "单条实际计入的分值应为 5")
    H.assertTrue(result.capped, "应标记为被封顶")
    -- 名义分值保持与规格表一致，不被压缩成小数
    local seen = {}
    for _, signal in ipairs(result.signals) do
        seen[signal.kind] = signal.points
    end
    H.assertEqual(seen.contact, 5, "联系方式的名义分值应为 5（不是被压缩后的小数）")
    H.assertEqual(seen.link, 3, "链接的名义分值应为 3")
end

local function testRepeatWindowExpires()
    local e = newEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    -- 超过 10 分钟（600 秒）后，同一文本不再算重复
    local result = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000 + 601)
    local repeatPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "repeatContent" then repeatPoints = signal.points end
    end
    H.assertEqual(repeatPoints, 0, "超过 10 分钟后不再算重复内容")
end

local function testFloodWindowExpires()
    local e = newEngine()
    local entry = newEntry()
    -- 10 秒窗口内连发 6 条
    for i = 1, 6 do
        ScoreEngine.Evaluate(e, entry, { text = "消息" .. i, keywordHit = false }, 1000 + i)
    end
    -- 间隔超过 10 秒后，窗口内的记录应被清空，不再触发刷屏
    local result = ScoreEngine.Evaluate(e, entry, { text = "消息7", keywordHit = false }, 1000 + 100)
    local floodPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "floodRate" then floodPoints = signal.points end
    end
    H.assertEqual(floodPoints, 0, "超过 10 秒后刷屏窗口应失效")
end

local function testRecoveryWhenScoreFallsBelowThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 12
    entry.updated = 1000
    local blocked = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertTrue(blocked.blocked, "超过阈值时应被屏蔽")

    -- 一个半衰期后，分值减半到 6，低于阈值 10，应自动恢复
    local later = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000 + 600)
    H.assertFalse(later.blocked, "分值衰减到阈值以下后应自动恢复")
end

local function testRecentTextWindowIsCapped()
    local e = newEngine()
    local entry = newEntry()
    -- 发送 15 条不同文本，超过 10 条的记忆上限
    for i = 1, 15 do
        ScoreEngine.Evaluate(e, entry, { text = "文本" .. i, keywordHit = false }, 1000 + i)
    end
    local count = 0
    for _ in pairs(entry.recentTexts) do
        count = count + 1
    end
    H.assertTrue(count <= 10, "记住的最近文本不应超过 10 条")
end

local function testLongDigitRunDetected()
    -- 只有长数字串、没有 qq/微信 等其它特征——用来单独验证「6 位及以上数字串」这条规则。
    -- 注意末尾不能加 %f[%D] frontier：加了之后只匹配「恰好 6 位」，
    -- 真实的 8~10 位 QQ 号反而匹配不到。
    local function pointsFor(text)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordHit = false }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "contact" then return signal.points end
        end
        return 0
    end

    H.assertEqual(pointsFor("87654321"), 5, "8 位数字串应判为联系方式")
    H.assertEqual(pointsFor("1234567890"), 5, "10 位数字串应判为联系方式")
    H.assertEqual(pointsFor("我的号码是87654321"), 5, "句中的 8 位数字串应判为联系方式")
    H.assertEqual(pointsFor("13812345678"), 5, "11 位手机号应判为联系方式")
    H.assertEqual(pointsFor("12345"), 0, "5 位数字不算长数字串")
end

local function testRepeatWithinWindowCounts()
    -- 10 分钟以内仍算重复——用来钉住 REPEAT_WINDOW = 600 这个常量
    local e = newEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000 + 300)
    local repeatPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "repeatContent" then repeatPoints = signal.points end
    end
    H.assertEqual(repeatPoints, 2, "10 分钟以内重复应得 2 分")
end

local function testShortEnglishWordsAreNotGarbage()
    -- 普通英文短词不是乱码——否则玩家发 5 条「ok」就会被误判并屏蔽
    local function garbagePoints(text)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordHit = false }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "garbage" then return signal.points end
        end
        return 0
    end

    H.assertEqual(garbagePoints("ok"), 0, "「ok」不应判为乱码")
    H.assertEqual(garbagePoints("hi"), 0, "「hi」不应判为乱码")
    H.assertEqual(garbagePoints("gg"), 0, "「gg」不应判为乱码")
    H.assertEqual(garbagePoints("lol"), 0, "「lol」不应判为乱码")
    H.assertEqual(garbagePoints("asdfgh"), 2, "「asdfgh」应判为乱码")
    H.assertEqual(garbagePoints("a1b2c3"), 2, "「a1b2c3」应判为乱码")
end

testLongDigitRunDetected()
testRepeatWithinWindowCounts()
testShortEnglishWordsAreNotGarbage()
testContactInfoScores()
testSingleMessageCapsAtFive()
testLinkScores()
testRepeatTextScoresMoreThanOnce()
testRepeatDiminishes()
testRepeatSignalPointsDiminish()
testFloodRateScores()
testDecayHalvesScore()
testBlockedWhenAboveThreshold()
testNotBlockedBelowThreshold()
testScoreAtThresholdBlocks()
testKeywordHitOnlyCountsWhenEnabled()
testScoreCapsAtHundred()
testSignalPointsMatchSpec()
testSignalsKeepNominalPointsWhenCapped()
testRepeatWindowExpires()
testFloodWindowExpires()
testRecoveryWhenScoreFallsBelowThreshold()
testRecentTextWindowIsCapped()
```

> 注意：`testScoreCapsAtHundred` 里 `Evaluate` 返回的是结果表而非 entry，实现时要保证 `result.score` 与 `entry.score` 同步更新，或在测试里改用 `result.score`。上面的写法假定 `Evaluate` 会就地更新 `entry`，实现时必须满足这一点（见 Step 3）。

- [ ] **Step 2: 运行测试，确认失败**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：报错含 `module 'Core.ScoreEngine' not found`，退出码非 0。

- [ ] **Step 3: 实现 `Core/ScoreEngine.lua`**

```lua
-- 评分引擎：信号检测、累加、衰减与阈值判定。纯逻辑，时间由参数传入。
local M = {}

local ScoreEngine = M

-- Core 层不持有界面文本（约束：界面文本集中在 API/Locale.lua），
-- 这里只导出信号「种类」的集合；中文显示名在 API/Locale.lua 的 SIGNAL_NAMES。
ScoreEngine.SIGNAL_KINDS = {
    repeatContent = true,
    floodRate = true,
    contact = true,
    link = true,
    garbage = true,
    keyword = true,
}

local MAX_SCORE = 100
local MAX_SINGLE_MESSAGE_POINTS = 5
local REPEAT_WINDOW = 600          -- 10 分钟
local FLOOD_WINDOW = 10            -- 10 秒
local FLOOD_LIMIT = 5              -- 窗口内超过 5 条开始计分
local REPEAT_TEXT_LIMIT = 10       -- 每个玩家最多记住 10 条最近文本

local function copyConfig(config)
    local out = { threshold = 10, halfLifeMinutes = 10, keywordCountsAsScore = true }
    if type(config) == "table" then
        if type(config.threshold) == "number" then out.threshold = config.threshold end
        if type(config.halfLifeMinutes) == "number" then out.halfLifeMinutes = config.halfLifeMinutes end
        if config.keywordCountsAsScore ~= nil then out.keywordCountsAsScore = config.keywordCountsAsScore and true or false end
    end
    return out
end

function ScoreEngine.New()
    return { config = copyConfig(nil) }
end

function ScoreEngine.SetConfig(engine, config)
    engine.config = copyConfig(config)
end

-- 归一化文本用于重复检测：去掉首尾空白、压缩连续空白、转小写
local function normalizeText(text)
    if type(text) ~= "string" then
        return ""
    end
    local lowered = string.lower(text)
    local trimmed = string.gsub(lowered, "^%s*(.-)%s*$", "%1")
    local collapsed = string.gsub(trimmed, "%s+", " ")
    return collapsed
end

-- 同一信号重复触发时的递减加分：第 2 次 2 分，第 3 次 1 分，第 4 次起 0.5 分
local function diminishingPoints(count)
    if count <= 1 then return 0 end
    if count == 2 then return 2 end
    if count == 3 then return 1 end
    return 0.5
end

-- 垃圾联系方式。关键词大小写不敏感，因此在转小写后的文本上匹配 ASCII 部分。
local function detectContact(text)
    local lower = string.lower(text)
    if string.find(lower, "qq", 1, true) then return true end
    if string.find(text, "扣扣") then return true end
    if string.find(text, "微信") then return true end
    if string.find(text, "威信") then return true end
    if string.find(lower, "加v", 1, true) then return true end
    if string.find(lower, "wx", 1, true) then return true end
    -- 手机号：1 开头共 11 位。注意末尾**不能**加 %f[%D] frontier——
    -- 那会要求第 11 位后面紧跟非数字，导致 12 位以上的号码反而漏判。
    if string.find(lower, "%f[%d]1[3-9]%d%d%d%d%d%d%d%d%d") then return true end
    -- 纯长数字串（6 位及以上）。同样不能加末尾 frontier——
    -- 加了之后只匹配「恰好 6 位」，真实的 8~10 位 QQ 号反而匹配不到。
    if string.find(lower, "%f[%d]%d%d%d%d%d%d") then return true end
    -- 邮箱
    if string.find(lower, "[%w%.%-_]+@[%w%.%-_]+%.%a+") then return true end
    return false
end

local function detectLink(text)
    if string.find(text, "http://") or string.find(text, "https://") then return true end
    if string.find(text, "www%.") then return true end
    if string.find(text, "%.com") or string.find(text, "%.cn") or string.find(text, "%.net") then return true end
    if string.find(text, "%.cc") or string.find(text, "%.top") or string.find(text, "%.xyz") then return true end
    if string.find(text, "%.vip") or string.find(text, "%.shop") or string.find(text, "%.info") then return true end
    return false
end

-- 统计 UTF-8 字符数（汉字按 3 字节计 1 个字符）
local function countChars(text)
    local count = 0
    local i = 1
    local len = #text
    while i <= len do
        local b = string.byte(text, i)
        local charLen = 1
        if b >= 0xF0 then charLen = 4 elseif b >= 0xE0 then charLen = 3 elseif b >= 0xC0 then charLen = 2 end
        count = count + 1
        i = i + charLen
    end
    return count
end

-- 同一字符连续出现 5 次以上，或短消息乱码
local function detectGarbage(text)
    local runChar, runLen = nil, 0
    local i = 1
    local len = #text
    while i <= len do
        local b = string.byte(text, i)
        local charLen = 1
        if b >= 0xF0 then charLen = 4 elseif b >= 0xE0 then charLen = 3 elseif b >= 0xC0 then charLen = 2 end
        local char = string.sub(text, i, i + charLen - 1)
        if char == runChar then
            runLen = runLen + 1
        else
            runChar = char
            runLen = 1
        end
        if runLen >= 5 then
            return true
        end
        i = i + charLen
    end
    -- 乱码短消息：只有「不含汉字」且「字母数字混杂」或「全小写字母」才算乱码。
    -- 注意不能仅用「长度 <= 3」判断——"代练"、"好的"、"消息1" 都是正常中文短消息。
    local charCount = countChars(text)
    -- 乱码短消息：只有「不含汉字」且「字母数字混杂」或「较长的小写字母串」才算乱码。
    -- 注意不能仅用「长度 <= 3」判断——"代练"、"好的"、"消息1" 都是正常中文短消息。
    -- 纯小写分支要求至少 4 个字符：否则 "ok"、"hi"、"gg"、"lol" 这类普通英文词
    -- 也会被判成乱码，攒够 5 条就会误伤正常玩家。
    local charCount = countChars(text)
    if charCount >= 2 and charCount <= 6 and not string.find(text, "[\128-\255]") then
        local hasLetter = string.find(text, "%a") ~= nil
        local hasDigit = string.find(text, "%d") ~= nil
        if hasLetter and hasDigit then
            return true                      -- 如 "a1b2c3"
        end
        if charCount >= 4 and hasLetter and string.find(text, "%l") and not string.find(text, "%u") then
            return true                      -- 如 "asdfgh"
        end
    end
    return false
end

function ScoreEngine.DecayedScore(engine, entry, now)
    if type(entry) ~= "table" then
        return 0
    end
    local score = entry.score or 0
    local updated = entry.updated or 0
    if score <= 0 then
        return 0
    end
    local elapsed = now - updated
    if elapsed <= 0 then
        return score
    end
    local halfLife = math.max((engine.config or {}).halfLifeMinutes or 10, 0.01) * 60
    return score * (0.5 ^ (elapsed / halfLife))
end

function ScoreEngine.Evaluate(engine, entry, message, now)
    if engine.config == nil then
        engine.config = copyConfig(nil)
    end
    if type(entry) ~= "table" then
        entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
    end
    entry.recentTexts = entry.recentTexts or {}
    entry.recentTimes = entry.recentTimes or {}
    entry.reasons = entry.reasons or {}

    -- 存档里的 recentTexts 可能是旧版本的扁平结构（{ [text] = count }）。
    -- 遇到非表值就当作一条新的记录重建，避免 info.count 取值报错。
    for key, value in pairs(entry.recentTexts) do
        if type(value) ~= "table" then
            entry.recentTexts[key] = { count = value, last = entry.updated or now }
        end
    end

    local text = type(message) == "table" and message.text or ""
    local normalized = normalizeText(text)

    -- 1) 先把旧分值衰减到当前时刻
    local score = ScoreEngine.DecayedScore(engine, entry, now)

    -- 2) 清理过期窗口，只保留 FLOOD_WINDOW 秒内的消息时间戳
    local keptTimes = {}
    for i = 1, #entry.recentTimes do
        if now - entry.recentTimes[i] <= FLOOD_WINDOW then
            keptTimes[#keptTimes + 1] = entry.recentTimes[i]
        end
    end
    entry.recentTimes = keptTimes
    entry.recentTimes[#entry.recentTimes + 1] = now

    -- 3) 计算各类信号
    local signals = {}
    local function addSignal(kind, points)
        if points > 0 then
            signals[#signals + 1] = { kind = kind, points = points }
        end
    end

    -- 重复内容：仅当该文本在 10 分钟窗口内出现过才算重复。
    -- recentTexts[文本] = { count = 出现次数, last = 最近一次出现的时间戳 }
    local info = entry.recentTexts[normalized]
    if info and (now - info.last) <= REPEAT_WINDOW then
        local count = info.count + 1
        addSignal("repeatContent", diminishingPoints(count))
        info.count = count
        info.last = now
    else
        entry.recentTexts[normalized] = { count = 1, last = now }
    end

    -- 刷屏速率：窗口内消息数超出上限后开始计分。
    -- 溢出 1 条时是「第 2 次」触发（对应递减表的 +2），所以传入 overflow + 1。
    if #entry.recentTimes > FLOOD_LIMIT then
        addSignal("floodRate", diminishingPoints(#entry.recentTimes - FLOOD_LIMIT + 1))
    end

    if detectContact(text) then
        addSignal("contact", 5)
    end

    if detectLink(text) then
        addSignal("link", 3)
    end

    if detectGarbage(text) then
        addSignal("garbage", 2)
    end

    if message and message.keywordHit and engine.config.keywordCountsAsScore then
        addSignal("keyword", 1)
    end

    -- 4) 单条消息合计封顶 5 分。
    -- signals 里保留每个信号的「名义分值」（与规格表一致），
    -- 只有实际计入分值的合计被压缩到 5 分——否则过滤信息 tab 会显示
    -- 「垃圾联系方式 3.57 分」这种与规格表对不上的小数。
    local nominal = 0
    for i = 1, #signals do
        nominal = nominal + signals[i].points
    end
    local capped = nominal > MAX_SINGLE_MESSAGE_POINTS
    local applied = capped and MAX_SINGLE_MESSAGE_POINTS or nominal
    local total = applied

    score = score + total
    if score > MAX_SCORE then
        score = MAX_SCORE
    end

    -- 5) 记住的最近文本数量有上限
    -- 5) 记住的最近文本数量有上限：超出时淘汰最久未出现的一条
    local textCount = 0
    for _ in pairs(entry.recentTexts) do
        textCount = textCount + 1
    end
    if textCount > REPEAT_TEXT_LIMIT then
        local oldest = nil
        local oldestTime = nil
        for key, value in pairs(entry.recentTexts) do
            if oldestTime == nil or value.last < oldestTime then
                oldestTime = value.last
                oldest = key
            end
        end
        if oldest then
            entry.recentTexts[oldest] = nil
        end
    end

    -- 6) 记录触发过的原因
    for i = 1, #signals do
        entry.reasons[signals[i].kind] = true
    end

    entry.score = score
    entry.updated = now

    return {
        score = score,
        blocked = score >= engine.config.threshold,
        signals = signals,
        applied = applied,     -- 本条实际计入的分值（已封顶）
        capped = capped,       -- 是否因单条封顶而被压缩
        entry = entry,         -- 就地更新后的评分记录（调用方可取用）
    }
end

local _, addonNS = ...
if addonNS then
    addonNS.ScoreEngine = M
end

return M
```

> 说明：`entry.recentTexts[文本] = { count = 出现次数, last = 最近出现时间戳 }`。`count` 用于递减加分，`last` 用于 10 分钟窗口判定与上限淘汰时的“最久未出现”比较。

- [ ] **Step 4: 运行测试，确认通过**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：`PASS: 116 项断言全部通过`，退出码 0。

- [ ] **Step 5: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add Core/ScoreEngine.lua tests/test_scoreengine.lua tests/run.lua ChatWarden.toc && git commit -m "feat: 实现评分引擎（六类信号、递减加分、半衰期衰减）"
```

---

## Task 4: 管辖范围与黑名单

**Files:**
- Create: `Core/Policy.lua`
- Create: `Core/Blacklist.lua`
- Create: `tests/test_policy.lua`
- Create: `tests/test_blacklist.lua`
- Modify: `tests/run.lua`
- Modify: `ChatWarden.toc`（追加 `Core\Policy.lua`、`Core\Blacklist.lua`）

**Interfaces:**
- Consumes: 无（自包含）
- Produces:
  - `ns.Policy.CHANNEL_KINDS` → 频道种类常量表：`general`、`zone`、`custom`、`say`、`yell`、`whisper`、`private`
  - `ns.Policy.Classify(event, context)` → 频道种类字符串
    - `event`：如 `"CHAT_MSG_CHANNEL"`
    - `context`：`{ isGeneralChannel = boolean, isCustomChannel = boolean }`（由 API 层从 `zoneChannelID` 与 `GetChannelInfoFromIdentifier` 得到）
  - `ns.Policy.ShouldInspect(kind, settings, senderInfo)` → `boolean`
    - `settings.channels`：各类别开关表
    - `senderInfo`：`{ isFriend = bool, isGuildMember = bool, isPartyMember = bool, isRaidMember = bool }`
  - `ns.Blacklist.New(blacklistTable)` → 查询对象
  - 查询对象方法 `Contains(fullName)` → `boolean`
  - 查询对象方法 `Add(fullName, displayName)` → 成功返回 `true`，已存在返回 `false`
  - 查询对象方法 `Remove(fullName)` → `boolean`
  - 查询对象方法 `List()` → 数组 `{ { key = ..., name = ... }, ... }`

- [ ] **Step 1: 写失败的测试**

创建 `tests/test_policy.lua`：

```lua
local H = require("tests.harness")
local Policy = H.loadModule("Core/Policy.lua")

local function settingsWith(overrides)
    local s = {
        channels = {
            general = true, zone = true, custom = true,
            say = true, yell = true, whisper = true,
        },
        exemptFriends = true,
    }
    for k, v in pairs(overrides or {}) do
        s[k] = v
    end
    return s
end

local function testClassifyPrivateEvents()
    H.assertEqual(Policy.Classify("CHAT_MSG_GUILD", {}), Policy.CHANNEL_KINDS.private, "公会归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_PARTY", {}), Policy.CHANNEL_KINDS.private, "小队归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_RAID", {}), Policy.CHANNEL_KINDS.private, "团队归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_INSTANCE_CHAT", {}), Policy.CHANNEL_KINDS.private, "副本归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_OFFICER", {}), Policy.CHANNEL_KINDS.private, "官员归私密")
end

local function testClassifySayYellWhisper()
    H.assertEqual(Policy.Classify("CHAT_MSG_SAY", {}), Policy.CHANNEL_KINDS.say, "说")
    H.assertEqual(Policy.Classify("CHAT_MSG_YELL", {}), Policy.CHANNEL_KINDS.yell, "喊")
    H.assertEqual(Policy.Classify("CHAT_MSG_WHISPER", {}), Policy.CHANNEL_KINDS.whisper, "密语")
    H.assertEqual(Policy.Classify("CHAT_MSG_BN_WHISPER", {}), Policy.CHANNEL_KINDS.whisper, "战网密语归入密语")
end

local function testClassifyChannelVariants()
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isGeneralChannel = true }), Policy.CHANNEL_KINDS.general, "综合频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isGeneralChannel = false }), Policy.CHANNEL_KINDS.zone, "其它区域频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isCustomChannel = true }), Policy.CHANNEL_KINDS.custom, "自定义频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_COMMUNITIES_CHANNEL", {}), Policy.CHANNEL_KINDS.private, "社区频道归私密")
end

local function testPrivateAlwaysExempt()
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.private, settingsWith(), {}), "私密频道默认豁免")
end

local function testChannelSwitchDisables()
    local s = settingsWith()
    s.channels.say = false
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.say, s, {}), "关闭「说」后不检查")
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.yell, s, {}), "关闭「说」不影响「喊」")
end

local function testWhisperExemptsFriends()
    local sender = { isFriend = true }
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), sender), "好友密语应豁免")
    local stranger = { isFriend = false, isGuildMember = false, isPartyMember = false, isRaidMember = false }
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), stranger), "陌生人密语应检查")
end

local function testGuildPartyRaidExempt()
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isGuildMember = true }), "公会成员密语豁免")
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isPartyMember = true }), "队友密语豁免")
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isRaidMember = true }), "团队友密语豁免")
end

local function testExemptSwitchOff()
    local s = settingsWith({ exemptFriends = false })
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, s, { isFriend = true }), "关闭豁免后好友密语也被检查")
end

local function testPublicChannelFriendStillInspected()
    -- 好友在公共频道里仍可能被垃圾信息刷屏，因此不豁免
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.general, settingsWith(), { isFriend = true }), "公共频道不豁免好友")
end

testClassifyPrivateEvents()
testClassifySayYellWhisper()
testClassifyChannelVariants()
testPrivateAlwaysExempt()
testChannelSwitchDisables()
testWhisperExemptsFriends()
testGuildPartyRaidExempt()
testExemptSwitchOff()
testPublicChannelFriendStillInspected()
```

创建 `tests/test_blacklist.lua`：

```lua
local H = require("tests.harness")
local Blacklist = H.loadModule("Core/Blacklist.lua")

local function testContainsExact()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    H.assertTrue(b:Contains("张三-甲"), "完整名应命中")
    H.assertFalse(b:Contains("李四-甲"), "其他人不应命中")
end

local function testCrossRealmPrefix()
    local b = Blacklist.New({ ["张三"] = { name = "张三" } })
    H.assertTrue(b:Contains("张三-甲"), "只填名字应命中任意 realm")
    H.assertTrue(b:Contains("张三-乙"), "只填名字应命中任意 realm")
    H.assertFalse(b:Contains("张三丰-甲"), "前缀不应匹配更长的名字")
end

local function testFullNameOnlyMatchesExactRealm()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    H.assertFalse(b:Contains("张三-乙"), "填完整名时不应命中其它 realm")
end

local function testAddAndRemove()
    local b = Blacklist.New({})
    H.assertTrue(b:Add("李四-甲", "李四"), "首次添加应成功")
    H.assertFalse(b:Add("李四-甲", "李四"), "重复添加应返回 false")
    H.assertTrue(b:Contains("李四-甲"), "添加后应命中")
    H.assertTrue(b:Remove("李四-甲"), "删除应成功")
    H.assertFalse(b:Contains("李四-甲"), "删除后不应命中")
    H.assertFalse(b:Remove("李四-甲"), "重复删除应返回 false")
end

local function testListReturnsEntries()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    b:Add("李四-甲", "李四")
    local list = b:List()
    H.assertEqual(#list, 2, "列表应有两项")
end

testContainsExact()
testCrossRealmPrefix()
testFullNameOnlyMatchesExactRealm()
testAddAndRemove()
testListReturnsEntries()
```

- [ ] **Step 2: 运行测试，确认失败**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：报错含 `module 'Core.Policy' not found`，退出码非 0。

- [ ] **Step 3: 实现 `Core/Policy.lua`**

```lua
-- 频道分类与豁免判定。纯逻辑：输入事件名与已知的频道信息，输出是否需要检查。
local M = {}

local Policy = M

Policy.CHANNEL_KINDS = {
    general = "general",
    zone = "zone",
    custom = "custom",
    say = "say",
    yell = "yell",
    whisper = "whisper",
    private = "private",
}

local PRIVATE_EVENTS = {
    CHAT_MSG_GUILD = true,
    CHAT_MSG_PARTY = true,
    CHAT_MSG_PARTY_LEADER = true,
    CHAT_MSG_RAID = true,
    CHAT_MSG_RAID_LEADER = true,
    CHAT_MSG_INSTANCE_CHAT = true,
    CHAT_MSG_INSTANCE_CHAT_LEADER = true,
    CHAT_MSG_OFFICER = true,
    CHAT_MSG_COMMUNITIES_CHANNEL = true,
}

function Policy.Classify(event, context)
    if event == "CHAT_MSG_SAY" then
        return Policy.CHANNEL_KINDS.say
    elseif event == "CHAT_MSG_YELL" then
        return Policy.CHANNEL_KINDS.yell
    elseif event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_BN_WHISPER" then
        return Policy.CHANNEL_KINDS.whisper
    elseif event == "CHAT_MSG_CHANNEL" then
        context = context or {}
        if context.isCustomChannel then
            return Policy.CHANNEL_KINDS.custom
        elseif context.isGeneralChannel then
            return Policy.CHANNEL_KINDS.general
        end
        return Policy.CHANNEL_KINDS.zone
    elseif PRIVATE_EVENTS[event] then
        return Policy.CHANNEL_KINDS.private
    end
    return Policy.CHANNEL_KINDS.private
end

function Policy.ShouldInspect(kind, settings, senderInfo)
    if kind == Policy.CHANNEL_KINDS.private then
        return false
    end

    settings = settings or {}
    local channels = settings.channels or {}
    if channels[kind] == false then
        return false
    end

    if kind == Policy.CHANNEL_KINDS.whisper then
        local exempt = settings.exemptFriends
        if exempt == false then
            return true
        end
        senderInfo = senderInfo or {}
        if senderInfo.isFriend or senderInfo.isGuildMember
            or senderInfo.isPartyMember or senderInfo.isRaidMember then
            return false
        end
    end

    return true
end

local _, addonNS = ...
if addonNS then
    addonNS.Policy = M
end

return M
```

- [ ] **Step 4: 实现 `Core/Blacklist.lua`**

```lua
-- 黑名单查询。键为小写的完整玩家名，支持只填名字时的跨 realm 前缀匹配。
local M = {}

local Blacklist = M

local function normalizeKey(name)
    if type(name) ~= "string" then
        return nil
    end
    local trimmed = string.gsub(name, "^%s*(.-)%s*$", "%1")
    if trimmed == "" then
        return nil
    end
    return string.lower(trimmed)
end

function Blacklist.New(blacklistTable)
    local self = { entries = {} }
    if type(blacklistTable) == "table" then
        for key, value in pairs(blacklistTable) do
            self.entries[string.lower(key)] = {
                key = string.lower(key),
                name = (type(value) == "table" and value.name) or key,
            }
        end
    end

    -- 实例方法挂在实例上，调用形式为 list:Contains(name)
    function self:Contains(fullName)
        local key = normalizeKey(fullName)
        if key == nil then
            return false
        end
        if self.entries[key] then
            return true
        end

        local dash = string.find(key, "-", 1, true)
        if dash then
            -- 输入的是完整名：只允许精确匹配，或黑名单里只存了角色名时的跨 realm 匹配
            local bare = string.sub(key, 1, dash - 1)
            return self.entries[bare] ~= nil
        end

        -- 输入的是角色名（不含 realm）：匹配任何以它开头且后面紧跟 '-' 的条目
        local prefix = key .. "-"
        for entryKey in pairs(self.entries) do
            if string.sub(entryKey, 1, #prefix) == prefix then
                return true
            end
        end
        return false
    end

    function self:Add(fullName, displayName)
        local key = normalizeKey(fullName)
        if key == nil then
            return false
        end
        if self.entries[key] then
            return false
        end
        self.entries[key] = { key = key, name = displayName or fullName }
        return true
    end

    function self:Remove(fullName)
        local key = normalizeKey(fullName)
        if key == nil or not self.entries[key] then
            return false
        end
        self.entries[key] = nil
        return true
    end

    function self:List()
        local list = {}
        for _, entry in pairs(self.entries) do
            list[#list + 1] = { key = entry.key, name = entry.name }
        end
        table.sort(list, function(a, b)
            if a.name == b.name then
                return a.key < b.key
            end
            return a.name < b.name
        end)
        return list
    end

    return self
end

local _, addonNS = ...
if addonNS then
    addonNS.Blacklist = M
end

return M
```

- [ ] **Step 5: 运行测试，确认通过**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：`PASS: 139 项断言全部通过`，退出码 0。

- [ ] **Step 6: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add Core/Policy.lua Core/Blacklist.lua tests/test_policy.lua tests/test_blacklist.lua tests/run.lua ChatWarden.toc && git commit -m "feat: 实现管辖范围判定与黑名单查询"
```

---

## Task 5: 聊天过滤器接入

**Files:**
- Create: `API/Locale.lua`
- Create: `API/ChatHook.lua`
- Modify: `ChatWarden.lua`
- Modify: `ChatWarden.toc`（追加 `API\Locale.lua`、`API\ChatHook.lua`）

**Interfaces:**
- Consumes: `ns.Storage`（`GetDB` / `EnsureDefaults`）、`ns.KeywordFilter`、`ns.Policy`、`ns.Blacklist`、`ns.ScoreEngine`
- Produces:
  - `ns.ChatHook.Enable()` → 注册过滤器
  - `ns.ChatHook.Disable()` → 注销过滤器
  - `ns.ChatHook.IsEnabled()` → `boolean`
  - `ns.ChatHook.OnDecision(callback)` → **追加**一个判定监听者 `callback(decision)`，`decision = { blocked = bool, reason = string, sender = string, text = string, kind = string, score = number }`。支持多个监听者，互不覆盖；`ns.ChatHook` 在过滤前逐个调用它们（每个都用 `pcall` 包裹，出错不影响其它监听者）。
  - `ns.ChatHook.NotifyDecisions(decision)` → 手动派发一次判定给所有监听者（内部使用，一般不直接调用）
  - `ns.ChatHook.Now()` → 当前秒级时间戳（`GetTime()` 封装，便于测试替换）
  - `ns.Locale` → 全部界面文本表

- [ ] **Step 1: 写失败的测试**

在 `tests/` 下新增 `tests/test_chathook.lua`，只测**纯逻辑部分**（去重键与字段提取），游戏 API 部分留给集成验证：

```lua
local H = require("tests.harness")
local ChatHook = H.loadModule("API/ChatHook.lua")

local function testDedupeKeyPrefersLineID()
    H.assertEqual(ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 12345, 1000),
        "CHAT_MSG_CHANNEL:12345", "有 lineID 时用 lineID 作去重键")
end

local function testDedupeKeyFallsBack()
    local key = ChatHook.DedupeKey("CHAT_MSG_SAY", "张三", "你好", nil, 1000)
    H.assertNotNil(key, "无 lineID 时应有回退键")
    H.assertContains(key, "张三", "回退键应包含发送者")
    H.assertContains(key, "你好", "回退键应包含文本")
end

local function testDedupeKeyDiffersByLineID()
    local a = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 1, 1000)
    local b = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 2, 1000)
    H.assertTrue(a ~= b, "不同 lineID 应产生不同键")
end

testDedupeKeyPrefersLineID()
testDedupeKeyFallsBack()
testDedupeKeyDiffersByLineID()
```

> `API/ChatHook.lua` 顶部会引用游戏 API，因此本测试只调用其中的纯函数。文件里对游戏 API 的引用全部放在函数体内，不在文件加载时执行。

- [ ] **Step 2: 运行测试，确认失败**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：报错含 `module 'API.ChatHook' not found`，退出码非 0。

- [ ] **Step 3: 实现 `API/Locale.lua`**

```lua
-- 全部界面文本（简体中文）。
local _, ns = ...

ns.Locale = ns.Locale or {}

local L = ns.Locale

L.ADDON_NAME = "ChatWarden"

-- 设置菜单
L.CATEGORY_GENERAL = "常规"
L.CATEGORY_KEYWORDS = "关键词"
L.CATEGORY_SCORES = "自动评分"
L.CATEGORY_BLACKLIST = "黑名单"
L.CATEGORY_FILTERED = "过滤信息"

L.TOGGLE_ENABLED = "启用插件"
L.TOGGLE_ENABLED_TOOLTIP = "总开关。关闭后插件不处理任何聊天消息。"
L.TOGGLE_KEYWORD = "启用关键词过滤"
L.TOGGLE_KEYWORD_TOOLTIP = "按关键词列表过滤聊天消息。"
L.TOGGLE_SCORE = "启用自动评分"
L.TOGGLE_SCORE_TOOLTIP = "对玩家聊天行为打分，超过阈值的玩家被屏蔽，分值随时间衰减。"
L.TOGGLE_FILTERED_TAB = "启用过滤信息 tab"
L.TOGGLE_FILTERED_TAB_TOOLTIP = "被过滤的消息全部显示在这个聊天 tab 中。"
L.TOGGLE_EXEMPT_FRIENDS = "豁免好友与队友"
L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP = "好友、公会成员、队伍与团队成员不参与过滤与计分。"
L.TOGGLE_KEYWORD_COUNTS = "关键词命中计入评分"
L.TOGGLE_KEYWORD_COUNTS_TOOLTIP = "命中关键词的消息也给发送者加分。"

L.SLIDER_THRESHOLD = "屏蔽阈值"
L.SLIDER_THRESHOLD_TOOLTIP = "玩家分值达到该值后被屏蔽。"
L.SLIDER_HALF_LIFE = "半衰期（分钟）"
L.SLIDER_HALF_LIFE_TOOLTIP = "分值每隔这段时间减半。越小恢复越快。"
L.SLIDER_LOG_LIMIT = "过滤记录条数上限"
L.SLIDER_LOG_LIMIT_TOOLTIP = "过滤信息 tab 与存档中最多保留多少条记录。"

L.CHANNEL_HEADER = "过滤频道"
L.CHANNEL_GENERAL = "综合频道"
L.CHANNEL_ZONE = "其它区域频道"
L.CHANNEL_CUSTOM = "自定义频道"
L.CHANNEL_SAY = "说"
L.CHANNEL_YELL = "喊"
L.CHANNEL_WHISPER = "密语"

L.BUTTON_ADD = "添加"
L.BUTTON_REMOVE = "删除"
L.BUTTON_CLEAR = "清空"
L.BUTTON_RESET_SCORES = "清空评分记录"
L.INPUT_PLACEHOLDER_KEYWORD = "输入关键词后回车添加"
L.INPUT_PLACEHOLDER_PLAYER = "输入玩家名后回车添加"
L.LIST_EMPTY_KEYWORDS = "还没有关键词。"
L.LIST_EMPTY_SCORES = "还没有评分记录。"
L.LIST_EMPTY_BLACKLIST = "黑名单是空的。"
L.LIST_SCORE_FORMAT = "%s：%.1f 分"
L.LIST_REASON_FORMAT = "触发：%s"

L.CONTEXT_ADD_BLACKLIST = "加入黑名单"
L.CONTEXT_ADD_KEYWORD = "加入关键词"

-- 评分信号的中文显示名。Core 层只导出信号种类（ns.ScoreEngine.SIGNAL_KINDS），
-- 显示名集中在这里——符合「界面文本集中在 API/Locale.lua」的约束。
L.SIGNAL_NAMES = {
    repeatContent = "重复内容",
    floodRate = "刷屏速率",
    contact = "垃圾联系方式",
    link = "链接",
    garbage = "无意义字符",
    keyword = "关键词命中",
}

-- 斜杠命令
L.SLASH_STATUS = "当前生效的设置与评分概览已输出。"
L.SLASH_RESET_DONE = "评分记录已清空。"

-- 过滤 tab
L.TAB_NAME = "过滤信息"
L.REASON_KEYWORD = "关键词"
L.REASON_SCORE = "分值"
L.REASON_BLACKLIST = "黑名单"
L.FILTERED_LOG_FORMAT = "[%s] [%s] %s (%s) %s"
L.PLUGIN_ERROR = "ChatWarden 内部错误：%s"
```

- [ ] **Step 4: 实现 `API/ChatHook.lua`**

```lua
-- 聊天过滤器接入：注册过滤器、提取字段、去重、调用 Core 层判定。
--
-- 双环境文件：在游戏里由 .toc 加载，此时 ... 是插件私有表；
-- 在离线测试里由 loadfile 加载，此时 ... 为 nil。
-- 因此这里同时兼容两种情况，并在末尾 return 模块表供测试取用。
local _, ns = ...
ns = ns or {}

ns.ChatHook = ns.ChatHook or {}

local ChatHook = ns.ChatHook

-- 需要注册过滤器的聊天事件
local FILTER_EVENTS = {
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_GUILD",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_RAID",
    "CHAT_MSG_INSTANCE_CHAT",
    "CHAT_MSG_OFFICER",
    "CHAT_MSG_COMMUNITIES_CHANNEL",
}

local registered = false
local seenKeys = {}
local seenOrder = {}
local SEEN_LIMIT = 200

-- 当前时间戳。抽成函数便于测试替换。
function ChatHook.Now()
    return GetTime()
end

-- 去重键：同一 lineID 代表同一条消息实例
function ChatHook.DedupeKey(event, sender, text, lineID, now)
    if lineID and lineID ~= 0 then
        return string.format("%s:%s", event, tostring(lineID))
    end
    return string.format("%s:%s:%s:%s", event or "", sender or "", text or "", tostring(math.floor(now or 0)))
end

local function markSeen(key)
    if seenKeys[key] then
        return false
    end
    seenKeys[key] = true
    seenOrder[#seenOrder + 1] = key
    while #seenOrder > SEEN_LIMIT do
        local oldest = table.remove(seenOrder, 1)
        seenKeys[oldest] = nil
    end
    return true
end

-- 读取与规范化玩家名。载荷里是带 realm 的完整名。
local function normalizeSender(rawName)
    if type(rawName) ~= "string" or rawName == "" then
        return nil, nil
    end
    local shortName = rawName
    if Ambiguate then
        shortName = Ambiguate(rawName, "none")
    else
        local dash = string.find(shortName, "-", 1, true)
        if dash then
            shortName = string.sub(shortName, 1, dash - 1)
        end
    end
    return string.lower(rawName), shortName
end

-- 判断发送者是否属于豁免对象。
-- 注意：UnitInRaid 的返回值在部分状态下是机密值，直接参与布尔判断会报错，
-- 因此先判断 canaccessvalue。好友判定用 pcall 兜住「社交系统未加载」的情况。
local function senderExemptions(shortName, guid)
    local info = { isFriend = false, isGuildMember = false, isPartyMember = false, isRaidMember = false }
    if not shortName then
        return info
    end
    if C_FriendList and C_FriendList.IsFriend and guid then
        local ok, result = pcall(C_FriendList.IsFriend, guid)
        info.isFriend = (ok and result) and true or false
    end
    if C_GuildInfo and C_GuildInfo.MemberExistsByName then
        local ok, result = pcall(C_GuildInfo.MemberExistsByName, shortName)
        info.isGuildMember = (ok and result) and true or false
    end
    if UnitInParty then
        local ok, result = pcall(UnitInParty, shortName)
        info.isPartyMember = (ok and result) and true or false
    end
    if UnitInRaid then
        local ok, result = pcall(UnitInRaid, shortName)
        if ok and result ~= nil and canaccessvalue(result) then
            info.isRaidMember = result and true or false
        end
    end
    return info
end

-- 频道上下文：由 zoneChannelID 与 GetChannelInfoFromIdentifier 判定
local function channelContext(zoneChannelID, channelBaseName)
    local context = { isGeneralChannel = false, isCustomChannel = false }
    if type(zoneChannelID) == "number" and zoneChannelID > 0 and C_ChatInfo then
        local generalID = C_ChatInfo.GetGeneralChannelID()
        if generalID and zoneChannelID == generalID then
            context.isGeneralChannel = true
            return context
        end
    end
    if type(channelBaseName) == "string" and channelBaseName ~= "" and C_ChatInfo then
        local info = C_ChatInfo.GetChannelInfoFromIdentifier(channelBaseName)
        if info and info.channelType == Enum.PermanentChatChannelType.Custom then
            context.isCustomChannel = true
        end
    end
    return context
end

local function buildDecision(db, settings, kind, senderKey, displayName, text, lineID, now)
    local keywordFilter = ns.KeywordFilter.New(db.keywords)
    local blacklist = ns.Blacklist.New(db.blacklist)

    -- 黑名单优先于一切
    if blacklist:Contains(senderKey) then
        return { blocked = true, reason = "黑名单", reasonKey = "blacklist", sender = displayName, text = text, kind = kind, score = 0 }
    end

    -- 关键词
    if settings.keywordEnabled then
        local hits = keywordFilter:MatchAll(text)
        if #hits > 0 then
            return { blocked = true, reason = "关键词:" .. hits[1], reasonKey = "keyword", sender = displayName, text = text, kind = kind, score = 0 }
        end
    end

    -- 评分
    if settings.scoreEnabled then
        local engine = ns.ScoreEngine.New()
        ns.ScoreEngine.SetConfig(engine, {
            threshold = settings.threshold,
            halfLifeMinutes = settings.halfLifeMinutes,
            keywordCountsAsScore = settings.keywordCountsAsScore,
        })
        local entry = db.scores[senderKey]
        if type(entry) ~= "table" then
            entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
        end
        local result = ns.ScoreEngine.Evaluate(engine, entry, { text = text, keywordHit = false }, now)
        db.scores[senderKey] = entry
        if result.blocked then
            return {
                blocked = true,
                reason = string.format("分值 %.1f ≥ %d", result.score, settings.threshold),
                reasonKey = "score",
                sender = displayName, text = text, kind = kind, score = result.score,
            }
        end
    end

    return nil
end

-- 判定回调可以有多个监听者（过滤信息 tab、评分持久化都要收到），
-- 因此这里用数组保存，而不是单个变量——否则后注册的会覆盖先注册的。
local decisionCallbacks = {}

function ChatHook.OnDecision(callback)
    decisionCallbacks[#decisionCallbacks + 1] = callback
end

function ChatHook.NotifyDecisions(decision)
    for i = 1, #decisionCallbacks do
        local ok, err = pcall(decisionCallbacks[i], decision)
        if not ok then
            print(string.format(ns.Locale.PLUGIN_ERROR, tostring(err)))
        end
    end
end

function ChatHook.IsEnabled()
    return registered
end

local function onChatEvent(chatFrame, event, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12)
    local db = ns.Storage.GetDB()
    if type(db) ~= "table" then
        return
    end
    ns.Storage.EnsureDefaults(db)
    local settings = db.settings
    if not settings.enabled then
        return
    end

    -- 机密值保护：聊天锁定期间消息内容不可读，直接放行
    if not canaccessvalue(arg1) or not canaccessvalue(arg2) then
        return
    end

    local text = arg1
    local senderKey, displayName = normalizeSender(arg2)
    if not senderKey then
        return
    end

    local now = ChatHook.Now()
    local key = ChatHook.DedupeKey(event, senderKey, text, arg11, now)
    if not markSeen(key) then
        return
    end

    local kind = ns.Policy.Classify(event, channelContext(arg7, arg9))
    local senderInfo = senderExemptions(displayName, arg12)
    if not ns.Policy.ShouldInspect(kind, settings, senderInfo) then
        return
    end

    local decision = buildDecision(db, settings, kind, senderKey, displayName, text, arg11, now)
    if decision then
        ChatHook.NotifyDecisions(decision)
        return true
    end
end

function ChatHook.Enable()
    if registered then
        return
    end
    for _, event in ipairs(FILTER_EVENTS) do
        ChatFrameUtil.AddMessageEventFilter(event, onChatEvent)
    end
    registered = true
end

function ChatHook.Disable()
    if not registered then
        return
    end
    for _, event in ipairs(FILTER_EVENTS) do
        ChatFrameUtil.RemoveMessageEventFilter(event, onChatEvent)
    end
    registered = false
end

return ChatHook
```

- [ ] **Step 5: 实现 `API/Locale.lua` 之外的引导接线**

修改 `ChatWarden.lua`：

```lua
-- ChatWarden 引导
local ADDON_NAME, ns = ...

ns.addonName = ADDON_NAME

-- Core 层模块用「局部表 + return 该表」的方式定义（便于离线测试加载），
-- 这里在引导时把它们挂到插件私有表 ns 上，供 API 层使用。
-- Core 文件按 .toc 的加载顺序先于本文件加载，因此它们的返回值需要单独取。
ns.Storage = ns.Storage or {}
ns.KeywordFilter = ns.KeywordFilter or {}
ns.ScoreEngine = ns.ScoreEngine or {}
ns.Policy = ns.Policy or {}
ns.Blacklist = ns.Blacklist or {}

local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end

EventUtil.ContinueOnAddOnLoaded(ADDON_NAME, onAddonLoaded)
```

> **注意**：Core 层模块用 `return M` 的写法时，在游戏里无法像普通插件文件那样直接把返回值传给下一个文件。解决办法是在每个 Core 文件的**末尾**同时挂到 `ns` 上。修改 Task 1–4 里每个 Core 文件的末尾，把单独的 `return M` 改成：

> ```lua
> -- 游戏环境：挂到插件私有表，供 API 层调用
> local _, addonNS = ...
> if addonNS then
>     addonNS.Storage = M
> end
>
> -- 离线测试环境：返回模块表
> return M
> ```

> 例如 `Core/Storage.lua` 末尾改为：

> ```lua
> local _, addonNS = ...
> if addonNS then
>     addonNS.Storage = M
> end
>
> return M
> ```

> `Core/KeywordFilter.lua`、`Core/ScoreEngine.lua`、`Core/Policy.lua`、`Core/Blacklist.lua` 同理，分别挂到 `addonNS.KeywordFilter` / `addonNS.ScoreEngine` / `addonNS.Policy` / `addonNS.Blacklist`。

> 离线测试里 `...` 为 nil，`addonNS` 也是 nil，因此跳过挂载，只 `return M`——两种环境都不受影响。

- [ ] **Step 6: 运行离线测试，确认通过**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：全部通过，退出码 0。

> `tests/test_chathook.lua` 加载 `API.ChatHook` 时，文件顶部的 `local _, ns = ...` 在离线环境下 `ns` 为 nil。**修正**：`API/ChatHook.lua` 的第一行改为 `local _, ns = ...` 之后立刻 `ns = ns or {}`，其余 `API/` 文件同样处理。这样离线加载不会崩。

- [ ] **Step 7: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。warning 里若出现「缺少的 API」，逐条确认是尚未实现的任务（`FilteredTab`、`SettingsPanel`、`ScoreStore`）导致，属预期。

- [ ] **Step 8: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add API/Locale.lua API/ChatHook.lua ChatWarden.lua ChatWarden.toc tests/test_chathook.lua tests/run.lua && git commit -m "feat: 接入聊天过滤器，实现去重与三级判定"
```

---

## Task 6: 评分持久化

**Files:**
- Create: `API/ScoreStore.lua`
- Modify: `ChatWarden.lua`
- Modify: `ChatWarden.toc`

**Interfaces:**
- Consumes: `ns.Storage`、`ns.ChatHook.OnDecision`
- Produces:
  - `ns.ScoreStore.Start()` → 开始周期写盘（每 60 秒一次）与登出写盘
  - `ns.ScoreStore.Stop()` → 停止
  - `ns.ScoreStore.Flush()` → 立即写盘
  - `ns.ScoreStore.PruneExpired(db, now, halfLifeMinutes)` → 清理衰减后低于阈值的记录，返回被清理的数量
  - `ns.ScoreStore.GetVisibleList(db, now)` → 按当前分值降序返回 `{ { key, name, score, reasons }, ... }`

- [ ] **Step 1: 实现 `API/ScoreStore.lua`**

```lua
-- 评分状态持久化：周期写盘、登出写盘、过期记录清理。
local _, ns = ...

ns.ScoreStore = ns.ScoreStore or {}

local ScoreStore = ns.ScoreStore

local WRITE_INTERVAL = 60
local timer = nil

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

function ScoreStore.Flush()
    -- SavedVariables 由游戏在登出时自动落盘，这里只保证内存里的最新状态可用。
    -- 如需立即落盘，可调用本函数预留的钩子；当前实现为空操作。
end

function ScoreStore.PruneExpired(db, now, halfLifeMinutes)
    if type(db) ~= "table" or type(db.scores) ~= "table" then
        return 0
    end
    local engine = ns.ScoreEngine.New()
    ns.ScoreEngine.SetConfig(engine, { threshold = 0, halfLifeMinutes = halfLifeMinutes or 10 })
    local pruned = 0
    for key, entry in pairs(db.scores) do
        local decayed = ns.ScoreEngine.DecayedScore(engine, entry, now)
        if decayed < 0.5 then
            db.scores[key] = nil
            pruned = pruned + 1
        else
            entry.score = decayed
            entry.updated = now
        end
    end
    return pruned
end

function ScoreStore.GetVisibleList(db, now)
    local result = {}
    if type(db) ~= "table" or type(db.scores) ~= "table" then
        return result
    end
    local engine = ns.ScoreEngine.New()
    ns.ScoreEngine.SetConfig(engine, { halfLifeMinutes = 10 })
    for key, entry in pairs(db.scores) do
        local score = ns.ScoreEngine.DecayedScore(engine, entry, now)
        if score >= 0.5 then
            result[#result + 1] = {
                key = key,
                name = entry.displayName or key,
                score = score,
                reasons = entry.reasons or {},
            }
        end
    end
    table.sort(result, function(a, b)
        if a.score == b.score then
            return a.key < b.key
        end
        return a.score > b.score
    end)
    return result
end

function ScoreStore.Start()
    if timer then
        return
    end
    timer = C_Timer.NewTicker(WRITE_INTERVAL, function()
        ScoreStore.Flush()
    end)
    ns.ChatHook.OnDecision(function(decision)
        if decision and decision.senderKey then
            local current = db()
            local entry = current.scores[decision.senderKey]
            if type(entry) == "table" then
                entry.displayName = decision.sender
                entry.lastMessage = decision.text
            end
        end
    end)
end

function ScoreStore.Stop()
    if timer then
        timer:Cancel()
        timer = nil
    end
end
```

- [ ] **Step 2: 接线**

修改 `ChatWarden.lua` 的 `onAddonLoaded`：

```lua
local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

    ns.ScoreStore.Start()

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end
```

并在文件末尾追加：

```lua
Frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        ns.ScoreStore.Flush()
    end
end)
```

> `Frame` 需要先创建。在 `ChatWarden.lua` 顶部加 `local frame = CreateFrame("Frame")`，并在 `onAddonLoaded` 里 `frame:RegisterEvent("PLAYER_LOGOUT")`。

- [ ] **Step 3: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。

- [ ] **Step 4: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add API/ScoreStore.lua ChatWarden.lua ChatWarden.toc && git commit -m "feat: 实现评分状态持久化与过期清理"
```

---

## Task 7: 过滤信息聊天 tab

**Files:**
- Create: `API/FilteredTab.lua`
- Modify: `ChatWarden.lua`
- Modify: `ChatWarden.toc`

**Interfaces:**
- Consumes: `ns.ChatHook.OnDecision`、`ns.Storage`、`ns.Locale`
- Produces:
  - `ns.FilteredTab.Get()` → 聊天窗对象（不存在时创建）
  - `ns.FilteredTab.Ensure()` → 确保窗口存在，返回 `frame` 或 `nil`
  - `ns.FilteredTab.Write(decision)` → 写入一条记录
  - `ns.FilteredTab.Clear()` → 清空窗口内容与存档里的 `filteredLog`
  - `ns.FilteredTab.Toggle()` → 显示/隐藏
  - `ns.FilteredTab.IsShown()` → `boolean`

- [ ] **Step 1: 实现 `API/FilteredTab.lua`**

```lua
-- 过滤信息聊天 tab。基于暴雪的临时聊天窗机制。
local _, ns = ...

ns.FilteredTab = ns.FilteredTab or {}

local FilteredTab = ns.FilteredTab

local CHAT_TYPE = "CHAT_WARDEN_FILTERED"
local frame = nil
local hookInstalled = false

local REASON_COLORS = {
    keyword = "|cffffd100",
    score = "|cffff8000",
    blacklist = "|cffff4040",
}

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

local function formatTime(timestamp)
    local seconds = math.floor(timestamp) % 60
    local minutes = math.floor(timestamp / 60) % 60
    local hours = math.floor(timestamp / 3600) % 24
    return string.format("%02d:%02d:%02d", hours, minutes, seconds)
end

function FilteredTab.Ensure()
    if frame and frame:IsShown() then
        return frame
    end
    local existing = _G["ChatWardenFilteredFrame"]
    if existing then
        frame = existing
    else
        frame = FCF_OpenTemporaryWindow(CHAT_TYPE, nil, DEFAULT_CHAT_FRAME)
        if not frame then
            return nil
        end
        -- 名字不写入玩家的聊天窗口设置
        FCF_SetWindowName(frame, ns.Locale.TAB_NAME, true)
        _G["ChatWardenFilteredFrame"] = frame
        -- 该窗口只用于查看，输入框不可用
        if frame.editBox then
            frame.editBox:Hide()
            frame.editBox:SetEnabled(false)
        end
    end
    return frame
end

function FilteredTab.Get()
    return frame
end

function FilteredTab.Write(decision)
    if not decision or not decision.blocked then
        return
    end
    local current = db()
    if not current.settings.filteredTabEnabled then
        return
    end

    local window = FilteredTab.Ensure()
    if not window then
        return
    end

    local now = ns.ChatHook.Now()
    local color = REASON_COLORS[decision.reasonKey] or "|cffffffff"
    local line = string.format(
        ns.Locale.FILTERED_LOG_FORMAT,
        formatTime(now),
        color .. decision.reason .. "|r",
        decision.sender or "?",
        decision.kind or "?",
        decision.text or ""
    )
    window:AddMessage(line)

    current.filteredLog[#current.filteredLog + 1] = {
        time = now,
        channel = decision.kind,
        sender = decision.sender,
        text = decision.text,
        reason = decision.reason,
    }
    local limit = current.settings.logLimit or 200
    while #current.filteredLog > limit do
        table.remove(current.filteredLog, 1)
    end
end

function FilteredTab.Clear()
    local current = db()
    current.filteredLog = {}
    if frame then
        frame:Clear()
    end
end

function FilteredTab.Toggle()
    local window = FilteredTab.Ensure()
    if not window then
        return
    end
    if window:IsShown() then
        window:Hide()
        local tab = _G[window:GetName() .. "Tab"]
        if tab then
            tab:Hide()
        end
    else
        window:Show()
        local tab = _G[window:GetName() .. "Tab"]
        if tab then
            tab:Show()
        end
    end
end

function FilteredTab.IsShown()
    return frame ~= nil and frame:IsShown()
end
```

- [ ] **Step 2: 接线**

在 `ChatWarden.lua` 的 `onAddonLoaded` 中，在 `ns.ScoreStore.Start()` 之后加：

```lua
    ns.ChatHook.OnDecision(function(decision)
        ns.FilteredTab.Write(decision)
    end)
```

> `ns.ScoreStore.Start()` 也会调用 `ns.ChatHook.OnDecision(...)`。
> `OnDecision` 支持多个监听者（Task 5 已实现为 `decisionCallbacks` 数组），
> 因此两处注册互不覆盖。

- [ ] **Step 3: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。

- [ ] **Step 4: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add API/FilteredTab.lua API/ChatHook.lua ChatWarden.lua ChatWarden.toc && git commit -m "feat: 实现过滤信息聊天 tab"
```

---

## Task 8: 设置菜单（常规子分类）

**Files:**
- Create: `API/SettingsPanel.lua`
- Modify: `ChatWarden.lua`
- Modify: `ChatWarden.toc`

**Interfaces:**
- Consumes: `ns.Storage`、`ns.Locale`、`ns.ChatHook`、`ns.FilteredTab`
- Produces:
  - `ns.SettingsPanel.Register()` → 注册设置分类与子分类，返回 `category`
  - `ns.SettingsPanel.Open()` → 打开设置面板到 ChatWarden 分类
  - `ns.SettingsPanel.RebuildLists()` → 重建三个列表子分类的内容（供 Task 9 使用）

- [ ] **Step 1: 实现 `API/SettingsPanel.lua` 的骨架与「常规」子分类**

```lua
-- 设置菜单：暴雪原生两级折叠结构（父分类 + 子分类）。
local _, ns = ...

ns.SettingsPanel = ns.SettingsPanel or {}

local SettingsPanel = ns.SettingsPanel

local L = ns.Locale
local category = nil
local settings = nil

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- 注册一个代理设置：值存放在 db.settings 的指定键上
local function registerToggle(categoryTbl, key, label, tooltip, default)
    local current = db()
    local function GetValue()
        local value = db()
        return value.settings[key] and true or false
    end
    local function SetValue(newValue)
        local value = db()
        value.settings[key] = newValue and true or false
        if key == "enabled" then
            if value.settings.enabled then
                ns.ChatHook.Enable()
            else
                ns.ChatHook.Disable()
            end
        end
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_" .. key,
        Settings.VarType.Boolean, label, default, GetValue, SetValue)
    Settings.CreateCheckbox(categoryTbl, setting, tooltip)
    return setting
end

local function registerSlider(categoryTbl, key, label, tooltip, minValue, maxValue, step, default)
    local function GetValue()
        local value = db()
        return value.settings[key]
    end
    local function SetValue(newValue)
        local value = db()
        value.settings[key] = newValue
    end
    local options = Settings.CreateSliderOptions(minValue, maxValue, step)
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_" .. key,
        Settings.VarType.Number, label, default, GetValue, SetValue)
    Settings.CreateSlider(categoryTbl, setting, options, tooltip)
    return setting
end

local function registerChannelToggle(categoryTbl, key, label)
    local function GetValue()
        local value = db()
        return value.settings.channels[key] and true or false
    end
    local function SetValue(newValue)
        local value = db()
        value.settings.channels[key] = newValue and true or false
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_CHANNEL_" .. key,
        Settings.VarType.Boolean, label, true, GetValue, SetValue)
    Settings.CreateCheckbox(categoryTbl, setting)
    return setting
end

function SettingsPanel.Register()
    if category then
        return category
    end

    category, _ = Settings.RegisterVerticalLayoutCategory(L.ADDON_NAME)

    -- 子分类：常规（垂直布局，原生控件）
    local general, _ = Settings.RegisterVerticalLayoutSubcategory(category, L.CATEGORY_GENERAL)

    registerToggle(general, "enabled", L.TOGGLE_ENABLED, L.TOGGLE_ENABLED_TOOLTIP, true)
    registerToggle(general, "keywordEnabled", L.TOGGLE_KEYWORD, L.TOGGLE_KEYWORD_TOOLTIP, true)
    registerToggle(general, "scoreEnabled", L.TOGGLE_SCORE, L.TOGGLE_SCORE_TOOLTIP, true)
    registerToggle(general, "filteredTabEnabled", L.TOGGLE_FILTERED_TAB, L.TOGGLE_FILTERED_TAB_TOOLTIP, true)
    registerToggle(general, "exemptFriends", L.TOGGLE_EXEMPT_FRIENDS, L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP, true)
    registerToggle(general, "keywordCountsAsScore", L.TOGGLE_KEYWORD_COUNTS, L.TOGGLE_KEYWORD_COUNTS_TOOLTIP, true)

    registerSlider(general, "threshold", L.SLIDER_THRESHOLD, L.SLIDER_THRESHOLD_TOOLTIP, 5, 50, 1, 10)
    registerSlider(general, "halfLifeMinutes", L.SLIDER_HALF_LIFE, L.SLIDER_HALF_LIFE_TOOLTIP, 1, 60, 1, 10)
    registerSlider(general, "logLimit", L.SLIDER_LOG_LIMIT, L.SLIDER_LOG_LIMIT_TOOLTIP, 50, 500, 10, 200)

    -- 过滤频道
    Settings.CreateCheckbox(general, nil, nil) -- 占位会被跳过，仅为分隔
    registerChannelToggle(general, "general", L.CHANNEL_GENERAL)
    registerChannelToggle(general, "zone", L.CHANNEL_ZONE)
    registerChannelToggle(general, "custom", L.CHANNEL_CUSTOM)
    registerChannelToggle(general, "say", L.CHANNEL_SAY)
    registerChannelToggle(general, "yell", L.CHANNEL_YELL)
    registerChannelToggle(general, "whisper", L.CHANNEL_WHISPER)

    -- 子分类：过滤信息（垂直布局）
    local filtered, _ = Settings.RegisterVerticalLayoutSubcategory(category, L.CATEGORY_FILTERED)
    local clearSetting = Settings.RegisterProxySetting(filtered, "CHATWARDEN_CLEAR_LOG",
        Settings.VarType.Boolean, L.BUTTON_CLEAR, false,
        function() return false end,
        function()
            ns.FilteredTab.Clear()
        end)
    Settings.CreateCheckbox(filtered, clearSetting, L.BUTTON_CLEAR)

    -- 三个列表子分类（画布布局）在 Task 9 实现
    SettingsPanel.RebuildLists()

    Settings.RegisterAddOnCategory(category)
    return category
end

function SettingsPanel.Open()
    if not category then
        SettingsPanel.Register()
    end
    if category then
        Settings.OpenToCategory(category:GetID())
    end
end

function SettingsPanel.RebuildLists()
    -- Task 9 填充
end
```

> **删除上面 `Settings.CreateCheckbox(general, nil, nil)` 这一行**——它没有意义，且会因 `setting` 为 nil 而报错。用一个空行或 `Settings.CreateSlider` 之外的分组标题代替即可；本任务直接删掉该行。

- [ ] **Step 2: 接线**

修改 `ChatWarden.lua`：

```lua
local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

    ns.ScoreStore.Start()

    ns.ChatHook.OnDecision(function(decision)
        ns.FilteredTab.Write(decision)
    end)

    ns.SettingsPanel.Register()

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end
```

- [ ] **Step 3: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。

- [ ] **Step 4: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add API/SettingsPanel.lua ChatWarden.lua ChatWarden.toc && git commit -m "feat: 实现设置菜单的常规子分类"
```

---

## Task 9: 设置菜单的三个列表子分类与右键菜单

**Files:**
- Modify: `API/SettingsPanel.lua`
- Modify: `ChatWarden.lua`
- Modify: `ChatWarden.toc`（无新增文件）

**Interfaces:**
- Consumes: `ns.Storage`、`ns.Locale`、`ns.Blacklist`、`ns.ScoreStore`、`ns.KeywordFilter`
- Produces:
  - `ns.SettingsPanel.RebuildLists()` → 重建三个画布子分类的内容
  - `ns.ContextMenu.Register()` → 注册右键菜单监听

- [ ] **Step 1: 在 `API/SettingsPanel.lua` 中加入画布子分类**

在 `SettingsPanel.Register()` 里，把 `SettingsPanel.RebuildLists()` 之前的占位改为真正注册三个画布子分类：

```lua
    -- 子分类：关键词 / 自动评分 / 黑名单（画布布局，自建列表编辑器）
    local keywordsFrame = CreateFrame("Frame", "ChatWardenKeywordsFrame", UIParent)
    keywordsFrame:SetSize(600, 400)
    SettingsPanel.keywordCategory = Settings.RegisterCanvasLayoutSubcategory(category, keywordsFrame, L.CATEGORY_KEYWORDS)

    local scoresFrame = CreateFrame("Frame", "ChatWardenScoresFrame", UIParent)
    scoresFrame:SetSize(600, 400)
    SettingsPanel.scoresCategory = Settings.RegisterCanvasLayoutSubcategory(category, scoresFrame, L.CATEGORY_SCORES)

    local blacklistFrame = CreateFrame("Frame", "ChatWardenBlacklistFrame", UIParent)
    blacklistFrame:SetSize(600, 400)
    SettingsPanel.blacklistCategory = Settings.RegisterCanvasLayoutSubcategory(category, blacklistFrame, L.CATEGORY_BLACKLIST)
```

> 注意：`Settings.RegisterCanvasLayoutSubcategory(parentCategory, frame, name)` 的第三个参数是子分类名称。返回的第一个值是子分类对象，第二个是布局对象。

- [ ] **Step 2: 实现列表编辑器控件**

在 `API/SettingsPanel.lua` 末尾加入：

```lua
-- ---------- 列表编辑器 ----------

local function createScrollList(parent, name)
    local scroll = CreateFrame("ScrollFrame", name, parent, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -40)
    scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -32, 20)

    local content = CreateFrame("Frame", name .. "Content", scroll)
    content:SetSize(560, 0)
    scroll:SetScrollChild(content)

    local editBox = CreateFrame("EditBox", name .. "EditBox", parent, "InputBoxTemplate")
    editBox:SetSize(300, 24)
    editBox:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -8)
    editBox:SetAutoFocus(false)

    -- 本客户端没有 SetPlaceholderText，用独立标签代替占位提示
    local hint = editBox:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("LEFT", editBox, "RIGHT", 8, 0)
    hint:SetText("")

    local addButton = CreateFrame("Button", name .. "AddButton", parent, "UIPanelButtonTemplate")
    addButton:SetSize(80, 22)
    addButton:SetPoint("TOPLEFT", editBox, "TOPRIGHT", 8, 0)

    return { scroll = scroll, content = content, editBox = editBox, addButton = addButton, hint = hint }
end

local function clearContent(content)
    for _, child in ipairs(content:GetChildren()) do
        child:Hide()
    end
end

local function buildRow(parent, index, text, rightText, onRemove)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(560, 24)

    local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("LEFT", row, "LEFT", 0, 0)
    label:SetWidth(320)
    label:SetJustifyH("LEFT")
    label:SetText(text)

    local right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    right:SetPoint("LEFT", label, "RIGHT", 10, 0)
    right:SetWidth(140)
    right:SetJustifyH("LEFT")
    right:SetText(rightText or "")

    local remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    remove:SetSize(56, 20)
    remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    remove:SetText(L.BUTTON_REMOVE)
    remove:SetScript("OnClick", onRemove)

    row.label = label
    row.right = right
    return row
end

function SettingsPanel.RebuildLists()
    if not SettingsPanel.keywordCategory then
        return
    end

    local current = db()

    -- 关键词列表
    local kw = SettingsPanel.keywordList
    if not kw then
        kw = createScrollList(SettingsPanel.keywordFrame, "ChatWardenKeywordList")
        SettingsPanel.keywordList = kw
        kw.addButton:SetText(L.BUTTON_ADD)
        kw.hint:SetText(L.INPUT_PLACEHOLDER_KEYWORD)
        kw.addButton:SetScript("OnClick", function()
            local text = kw.editBox:GetText()
            if text == nil or text == "" then
                return
            end
            local value = db()
            value.keywords[text] = value.keywords[text] or { type = "包含", builtin = false }
            kw.editBox:SetText("")
            SettingsPanel.RebuildLists()
        end)
        kw.editBox:SetScript("OnEnterPressed", function()
            kw.addButton:Click()
        end)
    end

    clearContent(kw.content)
    local kwNames = {}
    for name in pairs(current.keywords) do
        kwNames[#kwNames + 1] = name
    end
    table.sort(kwNames)
    local y = 0
    for _, name in ipairs(kwNames) do
        local entry = current.keywords[name]
        local row = buildRow(kw.content, #kwNames, name, entry.builtin and "内置" or entry.type, function()
            local value = db()
            if entry.builtin then
                value.removedBuiltin[name] = true
            end
            value.keywords[name] = nil
            SettingsPanel.RebuildLists()
        end)
        row:SetPoint("TOPLEFT", kw.content, "TOPLEFT", 0, -y)
        row:Show()
        y = y + 26
    end
    kw.content:SetHeight(math.max(y, 1))

    -- 评分名单
    local sc = SettingsPanel.scoreList
    if not sc then
        sc = createScrollList(SettingsPanel.scoresFrame, "ChatWardenScoreList")
        SettingsPanel.scoreList = sc
        sc.addButton:SetText(L.BUTTON_CLEAR)
        sc.addButton:SetScript("OnClick", function()
            local value = db()
            value.scores = {}
            SettingsPanel.RebuildLists()
        end)
        sc.editBox:Hide()
    end

    clearContent(sc.content)
    local list = ns.ScoreStore.GetVisibleList(current, ns.ChatHook.Now())
    local sy = 0
    for i, item in ipairs(list) do
        local reasonNames = {}
        for kind in pairs(item.reasons or {}) do
            reasonNames[#reasonNames + 1] = ns.Locale.SIGNAL_NAMES[kind] or kind
        end
        table.sort(reasonNames)
        local rightText = string.format(L.LIST_SCORE_FORMAT, "", item.score)
        if #reasonNames > 0 then
            rightText = rightText .. "  " .. string.format(L.LIST_REASON_FORMAT, table.concat(reasonNames, "、"))
        end
        local row = buildRow(sc.content, i, item.name, rightText, function()
            local value = db()
            value.scores[item.key] = nil
            SettingsPanel.RebuildLists()
        end)
        row:SetPoint("TOPLEFT", sc.content, "TOPLEFT", 0, -sy)
        row:Show()
        sy = sy + 26
    end
    sc.content:SetHeight(math.max(sy, 1))

    -- 黑名单
    local bl = SettingsPanel.blacklistList
    if not bl then
        bl = createScrollList(SettingsPanel.blacklistFrame, "ChatWardenBlacklistList")
        SettingsPanel.blacklistList = bl
        bl.addButton:SetText(L.BUTTON_ADD)
        bl.hint:SetText(L.INPUT_PLACEHOLDER_PLAYER)
        bl.addButton:SetScript("OnClick", function()
            local text = bl.editBox:GetText()
            if text == nil or text == "" then
                return
            end
            local value = db()
            value.blacklist[string.lower(text)] = { name = text }
            bl.editBox:SetText("")
            SettingsPanel.RebuildLists()
        end)
        bl.editBox:SetScript("OnEnterPressed", function()
            bl.addButton:Click()
        end)
    end

    clearContent(bl.content)
    local blacklist = ns.Blacklist.New(current.blacklist)
    local entries = blacklist:List()
    local by = 0
    for i, entry in ipairs(entries) do
        local row = buildRow(bl.content, i, entry.name, entry.key, function()
            local value = db()
            value.blacklist[entry.key] = nil
            SettingsPanel.RebuildLists()
        end)
        row:SetPoint("TOPLEFT", bl.content, "TOPLEFT", 0, -by)
        row:Show()
        by = by + 26
    end
    bl.content:SetHeight(math.max(by, 1))
end
```

- [ ] **Step 3: 实现右键菜单**

新建 `API/ContextMenu.lua`：

```lua
-- 聊天消息右键菜单：把玩家加入黑名单或关键词。
local _, ns = ...

ns.ContextMenu = ns.ContextMenu or {}

local ContextMenu = ns.ContextMenu

local registered = false

local function parsePlayerName(link)
    if type(link) ~= "string" then
        return nil
    end
    -- 链接格式: player:名字-Realm 或 player:名字-Realm:lineID:chatType:chatTarget
    local linkType, options = string.match(link, "^([^:]+):(.+)$")
    if linkType ~= "player" then
        return nil
    end
    local name = string.match(options, "^([^:]+)")
    return name
end

local function onHyperlinkClick(chatFrame, link, text, button)
    if button ~= "RightButton" then
        return
    end
    local playerName = parsePlayerName(link)
    if not playerName then
        return
    end

    MenuUtil.CreateContextMenu(chatFrame, function(owner, rootDescription)
        rootDescription:SetTag("MENU_CHATWARDEN_PLAYER");
        rootDescription:CreateTitle(playerName);

        rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_BLACKLIST, function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            db.blacklist[string.lower(playerName)] = { name = playerName }
            if ns.SettingsPanel and ns.SettingsPanel.RebuildLists then
                ns.SettingsPanel.RebuildLists()
            end
        end);

        rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_KEYWORD, function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            db.keywords[playerName] = db.keywords[playerName] or { type = "包含", builtin = false }
            if ns.SettingsPanel and ns.SettingsPanel.RebuildLists then
                ns.SettingsPanel.RebuildLists()
            end
        end);
    end)
end

function ContextMenu.Register()
    if registered then
        return
    end
    EventRegistry:RegisterCallback("ChatFrame.OnHyperlinkClick", onHyperlinkClick)
    registered = true
end
```

- [ ] **Step 4: 接线并加入 `.toc`**

在 `ChatWarden.toc` 追加 `API\ContextMenu.lua`（放在 `API\SettingsPanel.lua` 之前）。

在 `ChatWarden.lua` 的 `onAddonLoaded` 里加：

```lua
    ns.ContextMenu.Register()
```

- [ ] **Step 5: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。若 `check` 报告 `InputBoxTemplate` 不存在，改用 `CreateFrame("EditBox", nil, parent)`（不带模板）并自行设置背景；若报告 `UIPanelScrollFrameTemplate` 不存在，改用 `CreateFrame("ScrollFrame", name, parent)` 并调用 `scroll:SetScrollChild(content)`。

- [ ] **Step 6: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add API/SettingsPanel.lua API/ContextMenu.lua ChatWarden.lua ChatWarden.toc && git commit -m "feat: 实现关键词、评分与黑名单列表界面及右键菜单"
```

---

## Task 10: 斜杠命令与整体接线

**Files:**
- Modify: `ChatWarden.lua`

**Interfaces:**
- Consumes: `ns.SettingsPanel`、`ns.FilteredTab`、`ns.ScoreStore`、`ns.Storage`
- Produces: 斜杠命令 `/cw`（打开设置）、`/cw tab`（切换过滤 tab）、`/cw status`（输出概览）、`/cw reset scores`（清空评分）、`/cw test`（跑离线断言的精简版）

- [ ] **Step 1: 实现斜杠命令**

在 `ChatWarden.lua` 末尾追加：

```lua
-- ---------- 斜杠命令 ----------

local function printToPlayer(text)
    local frame = DEFAULT_CHAT_FRAME
    if frame then
        frame:AddMessage("|cff33ff99ChatWarden|r: " .. text)
    else
        print("ChatWarden: " .. text)
    end
end

local function printStatus()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    local settings = db.settings
    printToPlayer(string.format("启用=%s 关键词=%s 评分=%s 过滤tab=%s 阈值=%d 半衰期=%d分钟",
        tostring(settings.enabled), tostring(settings.keywordEnabled),
        tostring(settings.scoreEnabled), tostring(settings.filteredTabEnabled),
        settings.threshold, settings.halfLifeMinutes))
    local list = ns.ScoreStore.GetVisibleList(db, ns.ChatHook.Now())
    printToPlayer(string.format("评分记录 %d 条", #list))
    for i = 1, math.min(#list, 5) do
        printToPlayer(string.format("  %s %.1f 分", list[i].name, list[i].score))
    end
end

local function handleSlash(input)
    local command = string.match(input or "", "^%s*([^%s]+)")
    command = command and string.lower(command) or ""

    if command == "tab" then
        ns.FilteredTab.Toggle()
    elseif command == "status" then
        printStatus()
    elseif command == "reset" then
        local rest = string.match(input or "", "^%s*reset%s+(%S+)")
        if rest == "scores" then
            local db = ns.Storage.GetDB()
            db.scores = {}
            ns.SettingsPanel.RebuildLists()
            printToPlayer(ns.Locale.SLASH_RESET_DONE)
        else
            printToPlayer("用法: /cw reset scores")
        end
    elseif command == "test" then
        local ok, err = pcall(function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            local filter = ns.KeywordFilter.New(db.keywords)
            local hit = filter:Match("求代练的联系方式")
            printToPlayer("关键词匹配测试: " .. tostring(hit))
        end)
        if not ok then
            printToPlayer(string.format(ns.Locale.PLUGIN_ERROR, tostring(err)))
        end
    else
        ns.SettingsPanel.Open()
    end
end

SLASH_CHATWARDEN1 = "/cw"
SlashCmdList["CHATWARDEN"] = handleSlash
```

- [ ] **Step 2: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error。若 `check` 报告 `SLASH_CHATWARDEN1` 是全局写入，确认警告内容为「全局变量」，可接受（斜杠命令的 Blizzard 标准做法就是写全局）。

- [ ] **Step 3: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add ChatWarden.lua && git commit -m "feat: 添加斜杠命令与整体接线"
```

---

## Task 11: 集成验证与文档

**Files:**
- Create: `docs/architecture.md`
- Create: `docs/scoring.md`
- Create: `docs/settings.md`
- Create: `docs/development.md`
- Create: `README.md`
- Modify: `docs/superpowers/specs/2026-11-29-chat-warden-design.md`（把验证结果补进第 9 节）

**Interfaces:**
- Consumes: 全部已完成的功能
- Produces: 文档与验证记录

- [ ] **Step 1: 跑通离线测试**

```bash
cd "D:/WOWinterface/ChatWarden" && "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
```

期望：`PASS: 152 项断言全部通过`，退出码 0。（Task 4 结束时 139 项 Core 断言 + 5 项 ChatHook 断言 + Task 5 新增项）

- [ ] **Step 2: 静态检查**

```bash
cd "D:/WOWinterface/ChatWarden" && mcp__wuxian__check {"target": "D:/WOWinterface/ChatWarden"}
```

期望：无 error、无 warning（若有 warning，逐条读并修复或记录原因）。

- [ ] **Step 3: 游戏内验证（需要游戏运行）**

按顺序执行，每步记录结果：

1. `mcp__wuxian__load {"target": "D:/WOWinterface/ChatWarden"}` —— 热加载插件，期望无 error。
2. `mcp__wuxian__run {"code": "return select(4, GetBuildInfo())"}` —— 记录实际构建号，与 `.toc` 的 `## Interface: 16001` 核对。
3. `mcp__wuxian__run {"code": "return type(ChatFrameUtil.AddMessageEventFilter), type(Settings.RegisterVerticalLayoutSubcategory), type(FCF_OpenTemporaryWindow), type(MenuUtil.CreateContextMenu), type(EventRegistry.RegisterCallback)"}` —— 期望五个都是 `function`。
4. `mcp__wuxian__run {"code": "return type(ChatWarden)"}` —— 确认插件命名空间存在。
5. `mcp__wuxian__try {"slash": "/cw status"}` —— 期望打印出当前设置与评分概览。
6. `mcp__wuxian__run {"code": "local f = ChatWarden.FilteredTab.Ensure(); return f and f:GetName() or \"nil\""}` —— 期望返回临时窗名字。
7. `mcp__wuxian__run {"code": "return ChatWarden.ChatHook.IsEnabled()"}` —— 期望 `true`。

> 第 2–7 步需要游戏处于在线状态。若游戏未运行，跳过本步骤并在设计文档第 9 节标注「待验证」，**不要**声称已验证。

- [ ] **Step 4: 写文档**

`docs/architecture.md`——描述两层结构、各文件职责、消息处理流程（用设计文档第 3.2 节的流程，配 ASCII 图）、扩展方式。

`docs/scoring.md`——六类信号的判定规则与分值表、递减规则、单条 5 分封顶、半衰期衰减公式（给出数值示例：8 分在 10 分钟后是 4 分、20 分钟后是 2 分）、防误伤的五条规则。

`docs/settings.md`——逐个设置项：名称、默认值、作用、影响的代码位置。

`docs/development.md`——目录结构、本地测试命令、静态检查命令、游戏内热加载流程、Forever 适配注意事项（过滤器按聊天框多次调用需去重、机密值跳过机制、临时窗的三处修正）。

`README.md`——简介、功能清单、安装（拷到 `Interface\AddOns\ChatWarden`）、斜杠命令、设置入口。

- [ ] **Step 5: 更新设计文档的验证状态**

在 `docs/superpowers/specs/2026-11-29-chat-warden-design.md` 第 9 节末尾追加实际验证结果：

```markdown
### 9.4 验证记录（2026-11-29）

- 离线断言：<断言总数> 项全部通过。
- 静态检查：<check 的结果>。
- 游戏内验证：<逐条列出实际结果；未验证的项标注原因>。
```

- [ ] **Step 6: 提交**

```bash
cd "D:/WOWinterface/ChatWarden" && git add docs/ README.md && git commit -m "📝 docs: 补充架构、评分、设置与开发文档"
```

---

## 附录 A：任务依赖关系

```
Task 1 (骨架+存储+测试运行器)
  ├─> Task 2 (关键词)  ─┐
  ├─> Task 3 (评分)    ─┤
  ├─> Task 4 (策略+黑名单) ─┤
  └──────────────────────┴─> Task 5 (过滤器接入)
                                  ├─> Task 6 (评分持久化)
                                  ├─> Task 7 (过滤信息 tab)
                                  ├─> Task 8 (设置菜单·常规)
                                  │     └─> Task 9 (三个列表子分类 + 右键菜单)
                                  └─> Task 10 (斜杠命令)
                                            └─> Task 11 (集成验证 + 文档)
```

Task 2、3、4 彼此独立，可并行。

## 附录 B：常见问题排查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 刷屏者得分是预期的两倍 | 过滤器在每个聊天框各调一次，未去重 | 检查 `ChatHook.DedupeKey` 是否用了 `lineID` |
| 聊天锁定期间插件报错 | 机密值参与了字符串操作 | 检查 `canaccessvalue` 判断是否在所有取值之前 |
| 过滤信息 tab 名字写进了聊天设置 | 未传 `doNotSave` | `FCF_SetWindowName(frame, name, true)` |
| 过滤 tab 里按回车发不出消息 | 输入框仍可输入 | 隐藏并禁用 `frame.editBox` |
| 设置菜单里找不到 ChatWarden | 没调用 `Settings.RegisterAddOnCategory` | 在注册完子分类后调用 |
| 子分类不显示 | 父分类未展开 | 源码行为：父分类 `IsExpanded()` 为真才渲染子分类 |
| 右键菜单没反应 | 没监听 `ChatFrame.OnHyperlinkClick` | `EventRegistry:RegisterCallback("ChatFrame.OnHyperlinkClick", ...)` |
| 离线测试报 `module 'X' not found` | `package.path` 未包含仓库根目录 | `tests/run.lua` 首行 `package.path = "./?.lua;" .. package.path` |

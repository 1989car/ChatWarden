-- 覆盖 API/ScoreStore.lua 的纯逻辑部分（PruneExpired / GetVisibleList）。
-- 该文件需要插件私有表与存档、时间源，因此用 H.loadModuleWithNS 注入最小桩，
-- 评分计算仍走真实的 Core/ScoreEngine.lua。
local H = require("tests.harness")
local ScoreEngine = H.loadModule("Core/ScoreEngine.lua")
local PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua")

local NOW = 1000000
local HALF_LIFE = 10                     -- 10 分钟
local MINUTE = 60

local db = nil

-- 构造一个只含必要字段的存档，并加载一份新的 ScoreStore
-- chatHook 可注入额外桩，用于验证定时器的接线
local function makeStore(scores, halfLifeMinutes, chatHook)
    db = {
        settings = { halfLifeMinutes = halfLifeMinutes or HALF_LIFE, threshold = 10 },
        scores = scores or {},
        blacklist = {},
        recentMessages = {},
    }
    local ns = {
        ScoreEngine = ScoreEngine,
        PlayerRegistry = PlayerRegistry,
        Storage = {
            ActiveDB = function() return db end,
            GetDB = function() return db end,
        },
        ChatHook = chatHook or { Now = function() return NOW end },
        FilterLog = H.loadModuleWithNS("API/FilterLog.lua", { Locale = { PLUGIN_ERROR = "错误：%s" } }),
    }
    H.loadModuleWithNS("API/ScoreStore.lua", ns)
    -- API 层文件把模块挂在插件私有表上（ns.ScoreStore），不像 Core 层那样返回值
    return ns.ScoreStore
end

-- ---------- PruneExpired ----------

local function testPruneRebasesDecayedScore()
    local store = makeStore({ ["张三"] = { score = 8, updated = NOW - 20 * MINUTE } })
    local pruned = store.PruneExpired(db, NOW, HALF_LIFE)

    H.assertEqual(pruned, 0, "20 分钟（两个半衰期）后 8 分仍高于清理阈值，不该被清理")
    H.assertNear(db.scores["张三"].score, 2.0, 0.01, "20 分钟后分值应从 8 衰减到 2")
    H.assertEqual(db.scores["张三"].updated, NOW, "保留的记录应把 updated 重基准化到 now")
end

local function testPruneRemovesTinyScore()
    local store = makeStore({ ["李四"] = { score = 0.4, updated = NOW } })
    local pruned = store.PruneExpired(db, NOW, HALF_LIFE)

    H.assertEqual(pruned, 1, "低于 0.5 分的记录应被清理并计入返回数量")
    H.assertNil(db.scores["李四"], "被清理的记录应从存档中删除")
end

local function testPruneIgnoresInvalidInput()
    local store = makeStore({})
    H.assertEqual(store.PruneExpired(nil, NOW, HALF_LIFE), 0, "入参不是表时返回 0")
    H.assertEqual(store.PruneExpired("坏数据", NOW, HALF_LIFE), 0, "入参是字符串时返回 0")
    H.assertEqual(store.PruneExpired({}, NOW, HALF_LIFE), 0, "缺少 scores 字段时返回 0")
end

-- ---------- 定时器接线 ----------

local function testStartWiresRecentMessagePruning()
    local pruned, captured = 0, nil
    local store = makeStore({}, HALF_LIFE, {
        Now = function() return NOW end,
        OnDecision = function() end,
        PruneRecentMessages = function(current)
            pruned = pruned + 1
            captured = current
        end,
    })

    local tick = nil
    local originalTicker = rawget(_G, "C_Timer")
    _G.C_Timer = {
        NewTicker = function(_, callback)
            tick = callback
            return { Cancel = function() end }
        end,
    }
    local ok, err = pcall(store.Start)
    _G.C_Timer = originalTicker
    if not ok then
        error(err)
    end

    H.assertNotNil(tick, "Start 应注册一个定时器")
    H.assertEqual(pruned, 0, "注册时不应立即执行清理")
    tick()
    H.assertEqual(pruned, 1, "每次 tick 应调用一次短窗口清理")
    H.assertEqual(captured, db, "应把当前存档传给清理函数")
    store.Stop()
end

-- ---------- GetVisibleList ----------

local function testVisibleListSortsByDecayedScore()
    local store = makeStore({
        -- 旧的高分经过两个半衰期后只剩 2.5，应排在新加的 4 分之后
        old = { score = 10, updated = NOW - 20 * MINUTE },
        new = { score = 4, updated = NOW },
    })
    local list = store.GetVisibleList(db, NOW)

    H.assertEqual(#list, 2, "两条记录都应出现在可见列表中")
    H.assertEqual(list[1].key, "new", "衰减后分值更高的记录应排在前面")
    H.assertNear(list[1].score, 4, 0.01, "未衰减记录的分值应保持不变")
    H.assertEqual(list[2].key, "old", "衰减后分值更低的记录应排在后面")
    H.assertNear(list[2].score, 2.5, 0.01, "10 分经过两个半衰期应衰减为 2.5")
end

local function testVisibleListSortsTieByKey()
    local store = makeStore({
        b = { score = 5, updated = NOW },
        a = { score = 5, updated = NOW },
    })
    local list = store.GetVisibleList(db, NOW)

    H.assertEqual(list[1].key, "a", "同分时按 key 升序，a 应在前")
    H.assertEqual(list[2].key, "b", "同分时按 key 升序，b 应在后")
end

local function testVisibleListSkipsTinyAndFallsBackToKey()
    local store = makeStore({
        tiny = { score = 0.4, updated = NOW },
        named = { score = 3, updated = NOW, displayName = "王五" },
    })
    local list = store.GetVisibleList(db, NOW)

    H.assertEqual(#list, 1, "低于 0.5 分的记录不应出现在可见列表中")
    H.assertEqual(list[1].name, "王五", "有 displayName 时应使用显示名")

    local store2 = makeStore({ nokey = { score = 3, updated = NOW } })
    local list2 = store2.GetVisibleList(db, NOW)
    H.assertEqual(list2[1].name, "nokey", "没有 displayName 时 name 回退为 key")
end

local function testVisibleListFallsBackToRegistryName()
    -- 键是 GUID，直接显示没有意义：没有 displayName 时回玩家登记表取完整名。
    local store = makeStore({ ["Player-1-1"] = { score = 3, updated = NOW } })
    db.players = { ["Player-1-1"] = { guid = "Player-1-1", fullName = "张三-甲", name = "张三" } }
    local list = store.GetVisibleList(db, NOW)

    H.assertEqual(list[1].name, "张三-甲", "没有 displayName 时应回登记表取完整名")
end

local function testVisibleListUsesSettingsHalfLife()
    local entries = { ["张"] = { score = 8, updated = NOW - 10 * MINUTE } }

    local store = makeStore(entries, 10)
    H.assertNear(store.GetVisibleList(db, NOW)[1].score, 4.0, 0.01,
        "半衰期 10 分钟时，10 分钟后分值应减半")

    store = makeStore(entries, 5)
    H.assertNear(store.GetVisibleList(db, NOW)[1].score, 2.0, 0.01,
        "半衰期 5 分钟时，10 分钟后分值应衰减到四分之一")
end

testPruneRebasesDecayedScore()
testPruneRemovesTinyScore()
testPruneIgnoresInvalidInput()
testVisibleListSortsByDecayedScore()
testVisibleListSortsTieByKey()
testVisibleListSkipsTinyAndFallsBackToKey()
testVisibleListFallsBackToRegistryName()
testVisibleListUsesSettingsHalfLife()
testStartWiresRecentMessagePruning()

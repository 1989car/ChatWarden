-- 覆盖 API/ChatHook.lua 里的纯逻辑：去重键、关键词动作、白名单判定、判定构造。
-- 过滤回调本体依赖游戏 API（Ambiguate、C_FriendList 等），留到游戏内集成都验证。
local H = require("tests.harness")

-- 注入依赖，让 ChatHook 的纯函数能在离线环境里跑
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

local function testDedupeKeyPrefersLineID()
    H.assertEqual(ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 12345, 1000),
        "CHAT_MSG_CHANNEL:12345:", "有 lineID 时用 lineID 作去重键，频道身份缺省为空")
end

local function testDedupeKeyIncludesChannel()
    H.assertEqual(ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 12345, 1000, "交易"),
        "CHAT_MSG_CHANNEL:12345:交易", "去重键应带上频道身份")
end

local function testDedupeKeyDiffersByChannel()
    local general = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 7, 1000, "综合")
    local custom = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 7, 1000, "组队")
    H.assertTrue(general ~= custom, "同 lineID 但不同频道应产生不同键")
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

-- ---------- 关键词动作 ----------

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

-- ---------- 黑名单 / 白名单 ----------

local function testResolvePlayerVerdictOrdersLists()
    local db = {
        blacklist = { ["张三-甲"] = { name = "张三" } },
        whitelist = {
            ["李四-甲"] = { name = "李四" },
            ["张三-甲"] = { name = "张三" },
        },
    }
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "张三-甲"), "block", "黑名单优先于白名单")
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "李四-甲"), "allow", "白名单命中应放行")
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "王五-甲"), "inspect", "都不命中应继续检查")
end

local function testWhitelistExactOnlyAcrossRealm()
    -- 白名单只填角色名时不能放行带 realm 的同名玩家：
    -- 这条是「白名单退化成跨服放行」的唯一回归护栏，删掉 exactOnly 必须让它变红。
    local db = { blacklist = {}, whitelist = { ["张三"] = { name = "张三" } } }
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "张三-凤凰之神"), "inspect",
        "白名单只填角色名时不应放行带 realm 的发送者")
    H.assertEqual(ChatHook.ResolvePlayerVerdict(db, "张三"), "allow", "完全相同的键应放行")
end

-- ---------- 判定构造 ----------

local function decisionSettings()
    return {
        keywordEnabled = true,
        scoreEnabled = true,
        threshold = 99,
        halfLifeMinutes = 10,
        keywordCountsAsScore = true,
    }
end

local function testBlockedMessageStillScores()
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()

    local first = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练刷屏", 1000)
    H.assertNotNil(first, "block 词应产生拦截决定")
    local afterFirst = db.scores["张三-甲"].score

    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练刷屏", 1005)
    local afterSecond = db.scores["张三-甲"].score

    H.assertEqual(first.reasonKey, "keyword", "block 词应产生关键词拦截")
    H.assertTrue(afterFirst > 0, "block 词在开关开启时应给 1 分")
    H.assertTrue(afterSecond > afterFirst, "被关键词拦下的消息仍应累积评分")
end

local function testKeywordPointsRespectGlobalSwitch()
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()
    settings.keywordEnabled = false

    H.assertNil(ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练", 1000),
        "关闭关键词过滤后不应拦截")
    H.assertEqual(db.scores["张三-甲"].score, 0, "关闭关键词过滤后不应有关键词分")

    db.scores = {}
    settings.keywordEnabled = true
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练", 1000)
    H.assertEqual(db.scores["张三-甲"].score, 1, "block 词在开关开启时给 1 分")
end

local function testScoreThresholdProducesDecision()
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()
    settings.threshold = 2

    local decision = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "公会招募", 1000)
    H.assertNotNil(decision, "计分词使分值达到阈值时应产生拦截")
    H.assertEqual(decision.reasonKey, "score", "计分词导致的拦截原因应为分值")
end

local function testScoreOnlyHitRecordsDisplayName()
    -- 只被计分词命中的玩家不会产生拦截决定，评分列表里若不写显示名，
    -- 就会显示小写完整名。改成 7 个高频计分词后这条路径会被大量触发。
    local db = { keywords = keywords(), scores = {} }
    ChatHook.BuildDecision(db, decisionSettings(), "say", "zhangsan-甲", "张三", "公会招募", 1000)
    H.assertEqual(db.scores["zhangsan-甲"].displayName, "张三", "只被计分词命中的玩家也应记录显示名")
end

testDedupeKeyPrefersLineID()
testDedupeKeyIncludesChannel()
testDedupeKeyDiffersByChannel()
testDedupeKeyFallsBack()
testDedupeKeyDiffersByLineID()
testEvaluateKeywordsSplitsByAction()
testEvaluateKeywordsTakesMaxWeight()
testKeywordsDisabledAddsNoPoints()
testResolvePlayerVerdictOrdersLists()
testWhitelistExactOnlyAcrossRealm()
testBlockedMessageStillScores()
testKeywordPointsRespectGlobalSwitch()
testScoreThresholdProducesDecision()
testScoreOnlyHitRecordsDisplayName()

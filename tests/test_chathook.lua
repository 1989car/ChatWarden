-- 覆盖 API/ChatHook.lua 里的纯逻辑：去重键、关键词动作、白名单判定、判定构造。
-- 过滤回调本体依赖游戏 API（Ambiguate、C_FriendList 等），留到游戏内集成都验证。
local H = require("tests.harness")

-- 注入依赖，让 ChatHook 的纯函数能在离线环境里跑
local ns = {}
ns.SecretGuard = H.loadModule("Core/SecretGuard.lua")
ns.KeywordFilter = H.loadModule("Core/KeywordFilter.lua")
ns.ScoreEngine = H.loadModule("Core/ScoreEngine.lua")
ns.Behavior = H.loadModule("Core/Behavior.lua")
ns.Blacklist = H.loadModule("Core/Blacklist.lua")
ns.PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua")
ns.Policy = H.loadModule("Core/Policy.lua")
ns.Locale = {
    REASON_KEYWORD_FMT = "关键词:%s",
    REASON_SCORE_FMT = "分值 %.1f ≥ %.0f",
    REASON_BLACKLIST = "黑名单",
    REASON_DUPLICATE = "重复消息",
    REASON_INTERVAL = "间隔过短",
    CONDENSE_PREFIX = "[精简] ",
    CONDENSE_REPEAT_FMT = "%s ×%d",
    PLUGIN_ERROR = "错误：%s",
}

local ChatHook = H.loadModuleWithNS("API/ChatHook.lua", ns)

-- 纯逻辑函数收敛在 _test 测试面上；真机导出面只留运行期接口
local T = ChatHook._test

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

-- ---------- 关键词 ----------

local function keywords()
    return {
        ["代练"] = { type = "包含", builtin = true },
        ["招募"] = { type = "包含", builtin = true },
        ["出售"] = { type = "包含", builtin = true },
    }
end

local function testEvaluateKeywordsReturnsFirstHit()
    local db = { keywords = keywords() }

    local blocked = T.EvaluateKeywords(db, { keywordEnabled = true }, "代练私聊")
    H.assertEqual(blocked, "代练", "命中时应返回词名")

    local blocked2 = T.EvaluateKeywords(db, { keywordEnabled = true }, "公会招募")
    H.assertEqual(blocked2, "招募", "词表里的每个词都会拦截")
end

local function testKeywordsDisabledBlocksNothing()
    local db = { keywords = keywords() }
    local blocked = T.EvaluateKeywords(db, { keywordEnabled = false }, "代练招募")
    H.assertNil(blocked, "关闭关键词过滤后不应拦截")
end

-- ---------- 黑名单 / 白名单 ----------

local GUID_A = "Player-1234-0000AAAA"
local GUID_B = "Player-1234-0000BBBB"
local GUID_C = "Player-1234-0000CCCC"

local function testResolvePlayerVerdictOrdersLists()
    local db = {
        blacklist = { [GUID_A] = { name = "张三", fullName = "张三-甲", guid = GUID_A } },
        whitelist = {
            [GUID_B] = { name = "李四", fullName = "李四-甲", guid = GUID_B },
            [GUID_A] = { name = "张三", fullName = "张三-甲", guid = GUID_A },
        },
    }
    H.assertEqual(T.ResolvePlayerVerdict(db, GUID_A, "张三-甲"), "block", "黑名单优先于白名单")
    H.assertEqual(T.ResolvePlayerVerdict(db, GUID_B, "李四-甲"), "allow", "白名单命中应放行")
    H.assertEqual(T.ResolvePlayerVerdict(db, GUID_C, "王五-甲"), "inspect", "都不命中应继续检查")
end

local function testNameEntryDoesNotCrossRealm()
    -- 名单只认精确身份：只按名字登记的条目不跨 realm 通配。
    -- 「张三」与「张三-凤凰之神」是两个人，放行前者不该放行后者。
    local db = { blacklist = {}, whitelist = { ["name:张三"] = { name = "张三" } } }
    H.assertEqual(T.ResolvePlayerVerdict(db, "name:张三-凤凰之神", "张三-凤凰之神"), "inspect",
        "只按名字登记的白名单不应放行别的 realm")
    H.assertEqual(T.ResolvePlayerVerdict(db, "name:张三", "张三"), "allow",
        "完全相同的名字键应放行")
end

local function testGuidEntryMatchesAfterRename()
    -- GUID 键认的是身份：玩家改名后仍然是名单里那个人。
    local db = { blacklist = { [GUID_A] = { name = "张三", fullName = "张三-甲", guid = GUID_A } } }
    H.assertEqual(T.ResolvePlayerVerdict(db, GUID_A, "李四-甲"), "block",
        "改名后仍应命中黑名单")
end

-- ---------- 判定构造 ----------

local function decisionSettings()
    return {
        keywordEnabled = true,
        scoreEnabled = true,
        threshold = 99,
        halfLifeMinutes = 10,
    }
end

local function testBlockedMessageDoesNotScore()
    -- 关键词只负责拦截，不再给发送者加分：分值只由行为信号决定。
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()

    local first = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练接单", 1000)
    H.assertNotNil(first, "block 词应产生拦截决定")
    H.assertEqual(first.reasonKey, "keyword", "block 词应产生关键词拦截")
    H.assertEqual(db.scores["张三-甲"].score, 0, "关键词命中不应给发送者加分")

    -- 再发一条不同的消息：不触发重复内容信号，分值仍应保持 0
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练刷副本", 1005)
    H.assertEqual(db.scores["张三-甲"].score, 0, "被关键词拦下的消息也不应累积关键词分")
end

local function testKeywordDisabledProducesNoDecision()
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()
    settings.keywordEnabled = false

    H.assertNil(T.BuildDecision(db, settings, "say", "张三-甲", "张三", "代练", 1000),
        "关闭关键词过滤后不应拦截")
    H.assertEqual(db.scores["张三-甲"].score, 0, "关闭关键词过滤后不应加分")
end

local function testScoreThresholdProducesDecision()
    local db = { keywords = keywords(), scores = {} }
    local settings = decisionSettings()
    settings.threshold = 2

    local decision = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "详见 www.example.com", 1000)
    H.assertNotNil(decision, "含链接的消息达到阈值时应产生拦截")
    H.assertEqual(decision.reasonKey, "score", "行为信号导致的拦截原因应为分值")
end

local function testScoreOnlyHitRecordsDisplayName()
    -- 只被行为信号记分的玩家不会产生关键词拦截决定，评分列表里若不写显示名，
    -- 就会显示小写完整名。
    local db = { keywords = keywords(), scores = {} }
    T.BuildDecision(db, decisionSettings(), "say", "zhangsan-甲", "张三", "详见 www.example.com", 1000)
    H.assertEqual(db.scores["zhangsan-甲"].displayName, "张三", "只被行为信号记分的玩家也应记录显示名")
end

-- ---------- 短窗口重复否决 ----------

local function duplicateDb()
    return { keywords = keywords(), scores = {}, recentMessages = {} }
end

local function testDuplicateWithinWindowIsBlocked()
    local db = duplicateDb()
    local settings = decisionSettings()
    H.assertNil(T.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000),
        "第一条不应被拦")
    local second = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1003)
    H.assertNotNil(second, "10 秒内的相同消息应被拦")
    H.assertEqual(second.reasonKey, "duplicate", "原因应为重复消息")
    H.assertEqual(second.reason, "重复消息", "拦截原因文案应来自 Locale")
end

local function testDuplicateOutsideWindowPasses()
    local db = duplicateDb()
    local settings = decisionSettings()
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000)
    local later = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1011)
    H.assertNil(later, "超过 10 秒的相同消息不应被拦")
end

local function testSpacedTextIsDuplicate()
    -- 归一化删除所有空白后，「求 带 本」与「求带本」是同一条消息
    local db = duplicateDb()
    local settings = decisionSettings()
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "求带本", 1000)
    local spaced = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "求 带 本", 1003)
    H.assertNotNil(spaced, "仅差空白的消息应被判为重复")
    H.assertEqual(spaced.reasonKey, "duplicate", "原因应为重复消息")
end

local function testDuplicateWorksWhenScoringDisabled()
    local db = duplicateDb()
    local settings = decisionSettings()
    settings.scoreEnabled = false
    settings.keywordEnabled = false
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1000)
    local second = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1003)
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
        ["张三-甲"] = { ["新消息"] = 2998, ["旧消息"] = 1000 },
        ["李四-甲"] = { ["新消息"] = 2999 },
    } }
    H.assertEqual(ChatHook.PruneRecentMessages(db, 3000), 0, "没有整条过期的玩家时不应计数")
    H.assertNotNil(db.recentMessages["张三-甲"]["新消息"], "窗口内的条目应保留")
    H.assertNil(db.recentMessages["张三-甲"]["旧消息"], "窗口外的条目应删除")
end

local function testFutureTimestampIsNotDuplicate()
    -- 时间戳在「未来」（系统时钟回拨）时必须视为陈旧，而不是当场判重复
    local db = { recentMessages = { ["张三-甲"] = { ["明天"] = 2000 } } }
    H.assertFalse(T.TrackDuplicate(db, "张三-甲", "明天", 1000),
        "未来时间戳不应被判为重复")
end

local function testPruneRemovesFutureTimestamps()
    local db = { recentMessages = { ["张三-甲"] = { ["明天"] = 2000 } } }
    H.assertEqual(ChatHook.PruneRecentMessages(db, 1000), 1, "未来时间戳应视为过期并清理")
end

local function testDuplicateStillAccumulatesScore()
    -- 规格 §3.3：被短窗口拦下的消息仍进评分，用户调低阈值后历史仍有效
    local db = duplicateDb()
    local settings = decisionSettings()
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1000)
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1003)
    H.assertTrue(db.scores["张三-甲"].score > 0, "重复消息也应累积评分")
end

local function testDuplicateRefreshesTimestamp()
    -- 0 秒、7 秒、14 秒：第 3 条距第 1 条已超窗口，但只要命中时刷新时间戳就仍应被拦
    local db = duplicateDb()
    local settings = decisionSettings()
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1000)
    T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1007)
    local third = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "收金", 1014)
    H.assertNotNil(third, "命中后刷新时间戳，持续刷屏者每次都应被拦")
    H.assertEqual(third.reasonKey, "duplicate", "第 3 条原因也应为重复消息")
end

testDedupeKeyPrefersLineID()
testDedupeKeyIncludesChannel()
testDedupeKeyDiffersByChannel()
testDedupeKeyFallsBack()
testDedupeKeyDiffersByLineID()
testEvaluateKeywordsReturnsFirstHit()
testKeywordsDisabledBlocksNothing()
testResolvePlayerVerdictOrdersLists()
testNameEntryDoesNotCrossRealm()
testGuidEntryMatchesAfterRename()
testBlockedMessageDoesNotScore()
testKeywordDisabledProducesNoDecision()
testScoreThresholdProducesDecision()
testScoreOnlyHitRecordsDisplayName()
testDuplicateWithinWindowIsBlocked()
testDuplicateOutsideWindowPasses()
testSpacedTextIsDuplicate()
testDuplicateWorksWhenScoringDisabled()
testPruneRemovesStalePlayers()
testPruneKeepsFreshEntries()
testFutureTimestampIsNotDuplicate()
testPruneRemovesFutureTimestamps()
testDuplicateStillAccumulatesScore()
testDuplicateRefreshesTimestamp()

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
    local second = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1002,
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
    H.assertNil(T.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1003,
        { now = 1003 }), "满 3 秒后不应再被拦")
end

local function testIntervalDisabledByZero()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    settings.minIntervalSamePlayer = 0
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    H.assertNil(T.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1001,
        { now = 1001 }), "阈值为 0 时不应拦截")
end

local function testIntervalOffWhenBehaviorIsAbsent()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = intervalSettings()
    ns.Behavior.MarkAccepted(1000, "张三-甲")
    H.assertNil(T.BuildDecision(db, settings, "say", "张三-甲", "张三", "换个说法", 1001),
        "不传 behavior 时行为规则整体不启用")
end

testIntervalBlocksSecondMessage()
testIntervalPassesAfterThreshold()
testIntervalDisabledByZero()
testIntervalOffWhenBehaviorIsAbsent()

-- ---------- 周期信号进入判定 ----------

local function testPeriodicSignalReachesScore()
    ns.Behavior.Reset()
    local db = duplicateDb()
    local settings = decisionSettings()
    settings.threshold = 2
    local decision = T.BuildDecision(db, settings, "say", "张三-甲", "张三", "今天天气不错", 1000,
        { now = 1000, periodic = true })
    H.assertNotNil(decision, "周期信号达到阈值时应产生拦截")
    if decision then
        H.assertEqual(decision.reasonKey, "score", "周期信号走分值拦截")
        H.assertEqual(db.scores["张三-甲"].score, 3, "周期信号应加 3 分")
    end
end

testPeriodicSignalReachesScore()

-- ---------- 真实频道名 ----------

local function testChannelNameForChannelKinds()
    -- general / zone / custom 都来自 CHAT_MSG_CHANNEL，arg9 的基名应取到
    local context = { channelName = "交易" }
    H.assertEqual(ChatHook.ChannelNameFor("zone", context), "交易", "区域频道应取基名")
    H.assertEqual(ChatHook.ChannelNameFor("general", context), "交易", "综合频道同样取基名")
    H.assertEqual(ChatHook.ChannelNameFor("custom", context), "交易", "自定义频道同样取基名")
end

local function testChannelNameForNonChannelKinds()
    -- 说/喊/密语/私密类没有频道名：给什么都不要，保持种类名显示
    local context = { channelName = "碰巧有值" }
    H.assertNil(ChatHook.ChannelNameFor("say", context), "说不应带频道名")
    H.assertNil(ChatHook.ChannelNameFor("whisper", context), "密语不应带频道名")
    H.assertNil(ChatHook.ChannelNameFor("private", context), "私密类不应带频道名")
end

local function testChannelNameForMissingNameOrContext()
    H.assertNil(ChatHook.ChannelNameFor("zone", nil),
        "频道上下文缺失（受限身份路径读不了 arg9）应返回 nil")
    H.assertNil(ChatHook.ChannelNameFor("custom", { isCustomChannel = true }),
        "基名不可读时上下文没有 channelName，应返回 nil")
end

local function testBuildDecisionCarriesChannelName()
    local db = duplicateDb()
    local settings = decisionSettings()
    T.BuildDecision(db, settings, "zone", "张三-甲", "张三", "收金", 1000, nil, "交易")
    local decision = T.BuildDecision(db, settings, "zone", "张三-甲", "张三", "收金", 1003, nil, "交易")
    H.assertNotNil(decision, "10 秒内重复发言应被拦")
    if decision then
        H.assertEqual(decision.reasonKey, "duplicate", "重复消息应先于其它原因")
        H.assertEqual(decision.channelName, "交易", "判定记录应带上真实频道名")
    end
end

testChannelNameForChannelKinds()
testChannelNameForNonChannelKinds()
testChannelNameForMissingNameOrContext()
testBuildDecisionCarriesChannelName()

-- ---------- 消息精简与改写 ----------

local function condenseArgs(text)
    -- arg1..arg14，与暴雪过滤器的参数顺序一致
    return { text, "发送者", "通用语", "", "", "", 0, 0, "综合", 0, 12345, "玩家GUID", "bn-1234", false }
end

local function testCondenseDisabledReturnsNil()
    H.assertNil(T.BuildTransformedArgs("say", condenseArgs(string.rep("刷屏", 15)), false),
        "开关关闭时不应改写")
end

local function testCondenseRewritesRepeatingText()
    local out = T.BuildTransformedArgs("say", condenseArgs(string.rep("刷屏", 15)), true)
    H.assertNotNil(out, "整段重复的文本应被改写")
    if out then
        H.assertEqual(out[1], "[精简] 刷屏 ×15", "改写后的文本应带前缀与次数")
    end
end

local function testCondenseShortTradeSpam()
    -- 真实案例（交易频道刷屏）：3 组「[召唤大地公主]」共 24 个字符，
    -- 低于旧的 30 字符门槛而漏过；字节收益检查应放行这次改写。
    local out = T.BuildTransformedArgs("general", condenseArgs(string.rep("[召唤大地公主]", 3)), true)
    H.assertNotNil(out, "短单元刷屏应被改写")
    if out then
        H.assertEqual(out[1], "[精简] [召唤大地公主] ×3", "改写后的文本应带前缀与次数")
    end
end

local function testCondenseKeepsArgumentPositions()
    local args = condenseArgs(string.rep("刷屏", 15))
    local out = T.BuildTransformedArgs("say", args, true)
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
    H.assertNil(T.BuildTransformedArgs("whisper", condenseArgs(string.rep("刷屏", 15)), true),
        "密语不应被改写")
end

local function testCondenseSkipsPrivate()
    H.assertNil(T.BuildTransformedArgs("private", condenseArgs(string.rep("刷屏", 15)), true),
        "私密频道不应被改写")
end

local function testCondenseKeepsNonRepeatingText()
    H.assertNil(T.BuildTransformedArgs("say",
        condenseArgs("abcdefghijklmnopqrstuvwxyz0123456789"), true),
        "非整段重复的文本不应被改写")
end

local function testCondenseSkipsWhenNotShorter()
    -- 30 个字符：重复单元 11 字符 ×2 + 尾部 8 字符。
    -- 压缩成「[精简] xxxxxxxxxxxxx ×2 + 尾部」后反而比原文长，应当放弃改写。
    local text = string.rep("x", 22) .. "12345678"
    H.assertNil(T.BuildTransformedArgs("say", condenseArgs(text), true),
        "改写后不比原文短时应放弃改写")
end

testCondenseDisabledReturnsNil()
testCondenseRewritesRepeatingText()
testCondenseShortTradeSpam()
testCondenseKeepsArgumentPositions()
testCondenseSkipsWhisper()
testCondenseSkipsPrivate()
testCondenseKeepsNonRepeatingText()
testCondenseSkipsWhenNotShorter()

-- ---------- 过滤回调全路径（stub 游戏环境） ----------
-- 回调本体依赖游戏全局（canaccessvalue / Ambiguate / ChatFrameUtil / time 等），
-- 这里全部换成可替换的 stub，驱动 ChatHook.Enable() 注册出的真实回调，覆盖：
--   1. 开「精简重复内容」后整段重复消息被改写（主链路回归）；
--   2. 发送者身份是机密值（聊天锁定期间收到）时走受限身份路径：
--      精简与关键词仍然生效，按人规则（登记/评分）全部跳过；
--   3. 整条载荷都不可读时原样放行并计数；
--   4. SecretStats 计数与查询；
--   5. 多聊天框重放；
--   6/7. 部分机密载荷（副本等沟通受限地图）：正文与发送者可读，arg9/arg11
--      单独是机密值时回调必须照常完成判定（2026-12-20 副本战斗报错回归）。
do
    -- 保存并替换游戏全局；结束时逐项还原，避免影响后续测试文件。
    -- 注意 saved[name] = nil 不会存进表（pairs 遍历不到），所以要单独记下名字列表。
    local saved = {}
    local stubbedNames = {}
    local function stubGlobal(name, value)
        saved[name] = _G[name]
        stubbedNames[#stubbedNames + 1] = name
        _G[name] = value
    end

    local SECRET = "\1secret\1" -- canaccessvalue 对它返回 false 的哨兵值
    stubGlobal("canaccessvalue", function(value)
        return value ~= SECRET
    end)
    -- 模拟真机 kstring 引擎：机密值上 tostring 直接报错（文案与真机一致）。
    -- 离线 Lua 没有机密值机制，不打这个桩的话，「守卫被移除」的回归在离线
    -- 会安静通过（tostring(哨兵串) 本身合法），测试就失去了检测意义。
    local rawToString = tostring
    stubGlobal("tostring", function(value)
        if value == SECRET then
            error("attempt to perform string conversion on a secret string value", 2)
        end
        return rawToString(value)
    end)
    stubGlobal("Ambiguate", function(name) return name end)
    stubGlobal("time", os.time)
    stubGlobal("GetTime", function() return 1000 end)
    stubGlobal("Enum", { PermanentChatChannelType = { Custom = 3 } })
    stubGlobal("C_ChatInfo", {
        GetGeneralChannelID = function() return 2 end,
        GetChannelInfoFromIdentifier = function() return { channelType = 3 } end,
    })
    local captured = nil
    stubGlobal("ChatFrameUtil", {
        AddMessageEventFilter = function(_, callback) captured = callback end,
        RemoveMessageEventFilter = function() end,
    })

    -- onChatEvent 会用到 ns.Storage / ns.Locale.SENDER_RESTRICTED，这里补齐
    -- 载荷适配与判定总线已拆成独立模块，同样注入 stub 环境
    if not ns.Storage then
        ns.Storage = H.loadModule("Core/Storage.lua")
    end
    ns.ChatPayload = H.loadModuleWithNS("API/ChatPayload.lua", ns)
    ns.FilterLog = H.loadModuleWithNS("API/FilterLog.lua", ns)
    ns.Locale.SENDER_RESTRICTED = "（身份受限）"

    -- 捕获判定总线上的记录，核对判定记录里挂的字段（频道名等）
    local decisions = {}
    ns.FilterLog.OnDecision(function(decision)
        decisions[#decisions + 1] = decision
    end)

    local function callFilter(text, playerName, lineID, event)
        return { captured(nil, event or "CHAT_MSG_SAY", text,
            playerName, "通用", "测试频道", playerName, "", 37, 9, "大脚世界频道",
            1, lineID, 0, "Player-1096-00000001", nil, nil) }
    end

    ChatHook.Enable()
    H.assertTrue(captured ~= nil, "Enable 后应能取到注册的过滤回调")

    -- 1) 正常发送者：开了精简后整段重复消息应被改写
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.condenseEnabled = true
    _G.ChatWardenDB.settings.minIntervalSamePlayer = 0
    local normal = callFilter(string.rep("刷屏", 15), "张三", 111)
    H.assertFalse(normal[1] == true, "整段重复消息不应被拦截")
    H.assertEqual(normal[2], "[精简] 刷屏 ×15", "整段重复消息应被改写成摘要")
    H.assertTrue(next(_G.ChatWardenDB.players) ~= nil, "正常消息应登记发送者身份")

    -- 2) 受限身份：名字不可读但文本可读，精简仍然生效，身份不登记
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.condenseEnabled = true
    local statsBefore = ChatHook.SecretStats().restrictedSender
    local restricted = callFilter(string.rep("广告", 20), SECRET, 222, "CHAT_MSG_CHANNEL")
    H.assertFalse(restricted[1] == true, "受限身份的普通消息不应被拦截")
    H.assertEqual(restricted[2], "[精简] 广告 ×20", "受限身份的整段重复消息应被精简改写")
    local playersAfter = 0
    for _ in pairs(_G.ChatWardenDB.players) do playersAfter = playersAfter + 1 end
    H.assertEqual(playersAfter, 0, "受限身份不应登记进玩家表")
    H.assertEqual(ChatHook.SecretStats().restrictedSender, statsBefore + 1,
        "受限身份路径应累计 restrictedSender 计数")

    -- 3) 受限身份 + 命中关键词：仍然拦截（文本级规则）
    local keywordHit = callFilter("代练看这里 " .. string.rep("广告", 15), SECRET, 333, "CHAT_MSG_CHANNEL")
    H.assertTrue(keywordHit[1] == true, "受限身份命中关键词的消息应被拦截")
    H.assertEqual(ChatHook.SecretStats().restrictedSender, statsBefore + 2,
        "关键词路径同样应累计 restrictedSender 计数")
    -- 发送者不可读但频道基名（arg9）可读：判定记录同样应带上真实频道名
    local restrictedDecision = decisions[#decisions]
    H.assertNotNil(restrictedDecision, "受限身份的关键词拦截应通知判定总线")
    H.assertEqual(restrictedDecision.senderKey, "restricted", "受限身份应走受限键")
    H.assertEqual(restrictedDecision.channelName, "大脚世界频道", "受限身份路径也应带真实频道名")

    -- 3b) 受限身份去重键必须带频道维度：同一线号在不同频道是不同的消息。
    --     旧实现的受限键是「事件:线号」，跨频道会误判重复——第二个频道的
    --     首条消息会被重放第一个频道的决定（该频道的首条拦截没有判定记录）。
    --     用判定记录计数区分首帧与重放：首帧拦截各通知一次判定总线。
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    local function callFilterChannel(text, playerName, lineID, channel)
        return { captured(nil, "CHAT_MSG_CHANNEL", text, playerName, "通用", "测试频道",
            playerName, "", 37, 9, channel, 1, lineID, 0, nil, nil, nil) }
    end
    local decisionsBeforeCross = #decisions
    local crossFirst = callFilterChannel("代练速来", SECRET, 9001, "大脚世界频道")
    H.assertTrue(crossFirst[1] == true, "受限身份跨频道首条应拦截")
    H.assertEqual(#decisions, decisionsBeforeCross + 1, "第一条应产生新的判定记录")
    local crossSecond = callFilterChannel("代练速来", SECRET, 9001, "交易频道")
    H.assertTrue(crossSecond[1] == true, "不同频道同线号也应拦截")
    H.assertEqual(#decisions, decisionsBeforeCross + 2,
        "不同频道同线号应各自首帧判定（去重键带频道维度），不共用决定")
    -- 同频道同线号：第二帧重放，不产生新判定记录
    local crossReplay = callFilterChannel("代练速来", SECRET, 9001, "交易频道")
    H.assertTrue(crossReplay[1] == true, "同频道同线号第二帧仍应拦截（重放决定）")
    H.assertEqual(#decisions, decisionsBeforeCross + 2, "同频道同线号重放不应产生新判定记录")

    -- 4) 整条载荷不可读：原样放行并计数
    local lockedBefore = ChatHook.SecretStats().lockedAll
    local locked = callFilter(SECRET, SECRET, 444)
    H.assertNil(locked[1], "载荷整体不可读时应放行且不改写")
    H.assertEqual(#locked, 0, "载荷整体不可读时不应回传参数")
    H.assertEqual(ChatHook.SecretStats().lockedAll, lockedBefore + 1,
        "载荷整体不可读应累计 lockedAll 计数")

    H.assertNotNil(ChatHook.SecretStats(), "SecretStats 应可查询")

    -- 5) 多聊天框重放：同一条消息在第二个及之后的聊天框回调时，
    --    必须重放第一个聊天框的决定（旧实现按原文放行，被拦/被改写的消息会漏出来）
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.condenseEnabled = true

    -- 5a. 拦截重放：命中关键词的消息在两个聊天框都被拦
    local firstBlock = callFilter("代练速来", "李四", 555, "CHAT_MSG_CHANNEL")
    H.assertTrue(firstBlock[1] == true, "第一个聊天框应拦截关键词消息")
    local secondBlock = callFilter("代练速来", "李四", 555, "CHAT_MSG_CHANNEL")
    H.assertTrue(secondBlock[1] == true, "第二个聊天框必须重放拦截决定，不能放行原文")
    -- 正常路径：判定记录挂频道基名（桩环境里 arg7=37 不等于综合频道 ID，
    -- GetChannelInfoFromIdentifier 返回 Custom 类型，因此种类是 custom）
    local blockedDecision = decisions[#decisions]
    H.assertNotNil(blockedDecision, "关键词拦截应通知判定总线")
    H.assertEqual(blockedDecision.kind, "custom", "桩环境里该频道应归入自定义频道")
    H.assertEqual(blockedDecision.channelName, "大脚世界频道", "正常路径判定应带真实频道名")

    -- 5b. 改写重放：整段重复消息在两个聊天框得到同一份摘要
    local firstRewrite = callFilter(string.rep("刷屏", 15), "王五", 666, "CHAT_MSG_CHANNEL")
    H.assertEqual(firstRewrite[2], "[精简] 刷屏 ×15", "第一个聊天框应改写")
    local secondRewrite = callFilter(string.rep("刷屏", 15), "王五", 666, "CHAT_MSG_CHANNEL")
    H.assertEqual(secondRewrite[2], "[精简] 刷屏 ×15", "第二个聊天框必须重放改写结果")

    -- 5c. 重放不重复记账：评分只在第一帧做，重放不新增评分记录
    local scoreEntries = 0
    for _ in pairs(_G.ChatWardenDB.scores) do scoreEntries = scoreEntries + 1 end
    callFilter(string.rep("刷屏", 15), "王五", 666, "CHAT_MSG_CHANNEL")
    local scoreEntriesAfter = 0
    for _ in pairs(_G.ChatWardenDB.scores) do scoreEntriesAfter = scoreEntriesAfter + 1 end
    H.assertEqual(scoreEntriesAfter, scoreEntries, "重放不应新增评分记录")

    -- 5d. 受限身份路径的重放：第二个聊天框同样得到改写结果
    local rFirst = callFilter(string.rep("广告", 20), SECRET, 777, "CHAT_MSG_CHANNEL")
    H.assertEqual(rFirst[2], "[精简] 广告 ×20", "受限身份第一帧应改写")
    local rSecond = callFilter(string.rep("广告", 20), SECRET, 777, "CHAT_MSG_CHANNEL")
    H.assertTrue(rSecond[1] ~= true, "受限身份重放不应拦截")
    H.assertEqual(rSecond[2], "[精简] 广告 ×20", "受限身份第二帧必须重放改写结果")

    -- 6) 副本 / 沟通受限地图的部分机密载荷（2026-12-20 副本战斗报错回归）：
    --    暴雪包装层只检查正文（arg1）可读就放行回调，正文与发送者都可读时，
    --    频道基名（arg9）可能单独是机密值——旧实现在去重键 tostring(arg9) 与
    --    频道键比较上直接报错，整条回调中断。
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.condenseEnabled = true
    -- 王五在第 5b 节发过消息且 GetTime 桩恒为 1000，不清零间隔就会先被
    -- 「同玩家最小间隔」拦下，轮不到验证本节的目标行为
    _G.ChatWardenDB.settings.minIntervalSamePlayer = 0

    -- 与 callFilter 同布局，仅 arg9 换成机密哨兵
    local function callFilterSecretArg9(text, playerName, lineID)
        return { captured(nil, "CHAT_MSG_CHANNEL", text, playerName, "通用", "测试频道",
            playerName, "", 37, 9, SECRET, 1, lineID, 0, "Player-1096-00000001", nil, nil) }
    end

    -- 先验证改写（此时王五还是干净分数；关键词拦截会累积行为信号，放在后面）
    local secretBaseRewrite = callFilterSecretArg9(string.rep("广告", 20), "王五", 889)
    H.assertEqual(secretBaseRewrite[2], "[精简] 广告 ×20", "arg9 机密时精简改写仍应生效")

    local secretBaseBlock = callFilterSecretArg9("代练速来", "王五", 888)
    H.assertTrue(secretBaseBlock[1] == true, "arg9 机密时关键词拦截仍应生效（回调不得报错中断）")
    local secretBaseDecision = decisions[#decisions]
    H.assertNotNil(secretBaseDecision, "arg9 机密的拦截应通知判定总线")
    H.assertNil(secretBaseDecision.channelName, "arg9 机密时判定记录不带频道名")

    -- arg9 机密不得污染频道键缓存：之后同事件的普通消息照常带出频道名
    local afterSecret = callFilter("代练速来", "孙七", 890, "CHAT_MSG_CHANNEL")
    H.assertTrue(afterSecret[1] == true, "arg9 恢复可读后关键词拦截照常")
    local afterSecretDecision = decisions[#decisions]
    H.assertEqual(afterSecretDecision.channelName, "大脚世界频道",
        "机密基名不得污染频道键缓存，后续可读消息照常带频道名")

    -- 7) lineID（arg11）是机密值：去重键退回「事件+发送者+文本+时间」，回调照常完成
    local function callFilterSecretArg11(text, playerName)
        return { captured(nil, "CHAT_MSG_CHANNEL", text, playerName, "通用", "测试频道",
            playerName, "", 37, 9, "大脚世界频道", 1, SECRET, 0, "Player-1096-00000001", nil, nil) }
    end
    local secretLineBlock = callFilterSecretArg11("代练速来", "赵六")
    H.assertTrue(secretLineBlock[1] == true, "arg11 机密时关键词拦截仍应生效（回调不得报错中断）")
    local secretLineReplay = callFilterSecretArg11("代练速来", "赵六")
    H.assertTrue(secretLineReplay[1] == true, "arg11 机密时同键第二帧应重放拦截决定")

    -- 8) 管线兜底验证：回调体内任何报错都带阶段名重新抛出。受限状态下堆栈本身
    --    是机密（BugGrabber 只能存下「debugstack() returned secrets」），
    --    Bugsack 里「阶段名: 原错误」是唯一定位手段，报错不静默吞掉。
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.minIntervalSamePlayer = 0
    local realSample = ns.Behavior.Sample
    ns.Behavior.Sample = function()
        error("attempt to perform string conversion on a secret string value")
    end
    local ok, pipelineErr = pcall(captured, nil, "CHAT_MSG_CHANNEL", "代练速来", "钱八", "通用", "测试频道",
        "钱八", "", 37, 9, "大脚世界频道", 1, 991, 0, "Player-1096-00000001", nil, nil)
    ns.Behavior.Sample = realSample
    H.assertFalse(ok, "回调体内的报错应重新抛出（诊断可见）")
    H.assertContains(tostring(pipelineErr), "decide:", "抛出的错误应带阶段名前缀")
    H.assertContains(tostring(pipelineErr), "secret string", "阶段前缀后应保留原始错误信息")

    -- 8b) 阶段标记必须是文件局部变量：声明位置若晚于受限路径的赋值点，
    --     Lua 会把赋值落成全局 _G.stage，既污染全局命名空间，也使错误前缀失效。
    --     跑完正常与受限两条管线后，全局里不应出现 stage。
    H.assertNil(rawget(_G, "stage"), "管线运行后不应泄漏全局 _G.stage")

    -- 9) 副本机密暂停门：受限期间整条放行并计数，限制解除后自动恢复处理。
    --    RefreshRestriction(true) 跳过懒刷新节流（GetTime 桩恒定，节流会挡住重查）。
    _G.ChatWardenDB = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB.settings.condenseEnabled = true
    _G.ChatWardenDB.settings.minIntervalSamePlayer = 0
    stubGlobal("C_RestrictedActions", {
        IsAddOnRestrictionActive = function(t) return t == 5 end, -- Map 生效（副本）
    })
    stubGlobal("Enum", {
        PermanentChatChannelType = { Custom = 3 },
        AddOnRestrictionType = { Chat = 6, Map = 5, Combat = 1, Encounter = 2, ChallengeMode = 3, PvPMatch = 4 },
    })
    T.RefreshRestriction(true)
    local suspendedBefore = ChatHook.SecretStats().suspendedMessages
    local decisionCountBefore = #decisions
    local suspendedMsg = callFilter("代练速来", "周九", 992, "CHAT_MSG_CHANNEL")
    H.assertNil(suspendedMsg[1], "受限期间消息应整条放行")
    H.assertEqual(#suspendedMsg, 0, "受限期间不应回传任何参数")
    H.assertEqual(ChatHook.SecretStats().suspendedMessages, suspendedBefore + 1,
        "受限期间应累计 suspendedMessages 计数")
    H.assertEqual(#decisions, decisionCountBefore, "受限期间不应产生判定记录")

    -- 限制解除：恢复处理
    _G.C_RestrictedActions.IsAddOnRestrictionActive = function() return false end
    T.RefreshRestriction(true)
    local resumed = callFilter("代练速来", "周九", 993, "CHAT_MSG_CHANNEL")
    H.assertTrue(resumed[1] == true, "限制解除后应恢复关键词拦截")

    -- 还原全局
    for _, name in ipairs(stubbedNames) do
        _G[name] = saved[name]
    end
    _G.ChatWardenDB = nil
end

-- Reset / Disable 联动：停用过滤器后本模块记忆化缓存全部归零，
-- 重新启用从干净状态开始（禁用→启用循环不携带上一段会话的缓存）。
do
    local saved = {}
    local stubbedNames = {}
    local function stubGlobal(name, value)
        saved[name] = _G[name]
        stubbedNames[#stubbedNames + 1] = name
        _G[name] = value
    end
    -- Enable/Disable 只触达注册与限制门框架，不跑回调本体
    stubGlobal("CreateFrame", function()
        return { RegisterEvent = function() end, SetScript = function() end }
    end)
    stubGlobal("ChatFrameUtil", {
        AddMessageEventFilter = function() end,
        RemoveMessageEventFilter = function() end,
    })

    ChatHook.Enable()
    ChatHook.Disable()
    H.assertEqual(ChatHook.LastInvocationAt(), 0, "停用后心跳归零（Disable 内部走 Reset）")
    ChatHook.Reset() -- 幂等：重复调用不报错
    H.assertEqual(ChatHook.LastInvocationAt(), 0, "重复 Reset 仍归零")

    for _, name in ipairs(stubbedNames) do
        _G[name] = saved[name]
    end
end

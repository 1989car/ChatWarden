-- 覆盖 API/RawLog.lua：语料环形缓冲、开关门控、判定补记、容量挤出；
-- ChatHook 第一帧路径上的捕获接线（含受限身份路径）；
-- tests/export_corpus.lua 的导出往返。
local H = require("tests.harness")

-- ---------- RawLog 单元 ----------

local function loadRawLog()
    local ns = {}
    return H.loadModuleWithNS("API/RawLog.lua", ns)
end

local function rawDb(enabled)
    return { settings = { rawLogEnabled = enabled and true or false } }
end

local function testBeginRespectsToggle()
    local RawLog = loadRawLog()
    local db = rawDb(false)
    H.assertNil(RawLog.Begin(db, "CHAT_MSG_SAY", 1000, { [1] = "你好" }),
        "开关关闭时不应记录")
    H.assertNil(db.rawLog, "开关关闭时不应创建缓冲")
end

local function testBeginRecordsPayload()
    local RawLog = loadRawLog()
    local db = rawDb(true)
    local record = RawLog.Begin(db, "CHAT_MSG_SAY", 1234, { [1] = "你好", [2] = "张三-甲" })
    H.assertNotNil(record, "开关打开时应返回记录")
    H.assertEqual(RawLog.Count(db), 1, "记录应入缓冲")
    H.assertEqual(record.time, 1234, "记录应带时间戳")
    H.assertEqual(record.event, "CHAT_MSG_SAY", "记录应带事件名")
    H.assertEqual(record.args[1], "你好", "记录应带原始文本")
    H.assertEqual(record.args[2], "张三-甲", "记录应带发送者")
    H.assertNil(record.restricted, "普通路径不应带受限标记")
end

local function testBeginMarksRestricted()
    local RawLog = loadRawLog()
    local db = rawDb(true)
    local record = RawLog.Begin(db, "CHAT_MSG_CHANNEL", 1, { [1] = "文本" }, true)
    H.assertTrue(record.restricted == true, "受限身份路径应带 restricted 标记")
end

local function testCompleteVerdicts()
    local RawLog = loadRawLog()
    local db = rawDb(true)
    local blocked = RawLog.Begin(db, "CHAT_MSG_SAY", 1, { [1] = "代练" })
    RawLog.Complete(blocked, true, nil, { reason = "关键词:代练" })
    H.assertEqual(blocked.verdict, "block", "拦截应记 block")
    H.assertEqual(blocked.reason, "关键词:代练", "拦截应记原因")

    local rewritten = RawLog.Begin(db, "CHAT_MSG_SAY", 2, { [1] = string.rep("刷", 30) })
    RawLog.Complete(rewritten, false, { "[精简] 刷 ×30" }, nil)
    H.assertEqual(rewritten.verdict, "rewrite", "改写应记 rewrite")
    H.assertEqual(rewritten.text, "[精简] 刷 ×30", "改写应记改写后文本")
    H.assertEqual(rewritten.args[1], string.rep("刷", 30), "改写时 args[1] 仍是原文")

    local passed = RawLog.Begin(db, "CHAT_MSG_SAY", 3, { [1] = "平常一句" })
    RawLog.Complete(passed, false, nil, nil)
    H.assertEqual(passed.verdict, "pass", "放行应记 pass")

    -- 白名单 / 豁免放行没有判定表，同样是 pass
    local exempt = RawLog.Begin(db, "CHAT_MSG_SAY", 4, { [1] = "白名单发言" })
    RawLog.Complete(exempt, false, nil, nil)
    H.assertEqual(exempt.verdict, "pass", "没有判定表的放行也应记 pass")
end

local function testCapacityEvictsOldest()
    local RawLog = loadRawLog()
    local db = rawDb(true)
    for i = 1, RawLog.CAPACITY do
        RawLog.Begin(db, "CHAT_MSG_SAY", i, { [1] = "m" .. i })
    end
    H.assertEqual(RawLog.Count(db), RawLog.CAPACITY, "写满后条数应等于容量")
    RawLog.Begin(db, "CHAT_MSG_SAY", RawLog.CAPACITY + 1, { [1] = "new" })
    H.assertEqual(RawLog.Count(db), RawLog.CAPACITY, "超限后条数应保持容量")
    H.assertEqual(db.rawLog[1].args[1], "m2", "最旧一条应被挤出")
    H.assertEqual(db.rawLog[RawLog.CAPACITY].args[1], "new", "最新一条应在尾部")
end

local function testOversizeBufferTrimmedOnBegin()
    -- 手改过的超大缓冲（或容量下调后的旧缓冲）：下一次 Begin 时批量修剪回容量。
    -- 直接塞条目构造超限，绕过 Begin 自身的逐条挤出。
    local RawLog = loadRawLog()
    local db = rawDb(true)
    db.rawLog = {}
    for i = 1, RawLog.CAPACITY + 5 do
        db.rawLog[i] = { time = i, event = "CHAT_MSG_SAY", args = { [1] = "m" .. i } }
    end
    RawLog.Begin(db, "CHAT_MSG_SAY", RawLog.CAPACITY + 6, { [1] = "new" })
    H.assertEqual(RawLog.Count(db), RawLog.CAPACITY, "超大缓冲应被修剪")
    H.assertEqual(db.rawLog[1].args[1], "m7", "修剪应从最旧开始")
    H.assertEqual(db.rawLog[RawLog.CAPACITY].args[1], "new", "最新一条应在尾部")
end

local function testCountAndClear()
    local RawLog = loadRawLog()
    H.assertEqual(RawLog.Count(nil), 0, "db 缺失时条数为 0")
    H.assertEqual(RawLog.Count({}), 0, "缓冲缺失时条数为 0")
    local db = rawDb(true)
    RawLog.Begin(db, "CHAT_MSG_SAY", 1, { [1] = "a" })
    RawLog.Clear(db)
    H.assertEqual(RawLog.Count(db), 0, "清空后条数为 0")
    H.assertTrue(type(db.rawLog) == "table", "清空后缓冲仍是表")
end

testBeginRespectsToggle()
testBeginRecordsPayload()
testBeginMarksRestricted()
testCompleteVerdicts()
testCapacityEvictsOldest()
testOversizeBufferTrimmedOnBegin()
testCountAndClear()

-- ---------- 存档默认值 ----------

local function testEnsureDefaultsAddsRawLog()
    local Storage = H.loadModule("Core/Storage.lua")
    local db = Storage.EnsureDefaults({})
    H.assertTrue(type(db.rawLog) == "table", "EnsureDefaults 应补齐语料缓冲")
    H.assertFalse(db.settings.rawLogEnabled, "语料开关默认应关闭")
end

testEnsureDefaultsAddsRawLog()

-- ---------- ChatHook 捕获接线（stub 游戏环境） ----------
-- 与 test_chathook 同一套 stub，驱动 ChatHook.Enable() 注册出的真实回调：
--   1. 开关打开：普通消息记一条 pass 语料，载荷字段逐位核对；
--   2. 同一条消息的第二个聊天框回调不重复记录；
--   3. 开关关闭：不新增记录；
--   4. 关键词拦截：verdict=block + 原因；
--   5. 精简改写：verdict=rewrite + 改写文本，args[1] 保留原文；
--   6. 整条载荷不可读：不记录（机密值不得入缓冲）；
--   7. 受限身份路径：restricted 标记 + 只存可读字段，拦/改/放三种判定都补记。
do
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

    local ns = {}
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
        SENDER_RESTRICTED = "（身份受限）",
    }
    ns.RawLog = H.loadModuleWithNS("API/RawLog.lua", ns)
    ns.Storage = H.loadModule("Core/Storage.lua")
    ns.SecretGuard = H.loadModule("Core/SecretGuard.lua")
    ns.ChatPayload = H.loadModuleWithNS("API/ChatPayload.lua", ns)
    ns.FilterLog = H.loadModuleWithNS("API/FilterLog.lua", ns)

    local ChatHook = H.loadModuleWithNS("API/ChatHook.lua", ns)
    ChatHook.Enable()
    H.assertTrue(captured ~= nil, "Enable 后应能取到注册的过滤回调")

    -- 载荷按真实的 14 字段布局：arg11=lineID，arg12=GUID，arg13=bnSenderID，arg14=isMobile
    local function callFilter(text, playerName, lineID, event)
        return { captured(nil, event or "CHAT_MSG_SAY", text,
            playerName, "通用语", "测试频道", playerName, "", 37, 9, "大脚世界频道",
            1, lineID, "Player-1096-00000001", nil, false) }
    end

    -- 1) 开关打开：普通消息记一条 pass 语料
    local db = ns.Storage.EnsureDefaults({})
    _G.ChatWardenDB = db
    db.settings.rawLogEnabled = true
    db.settings.minIntervalSamePlayer = 0

    callFilter("平常一句", "张三", 1001)
    H.assertEqual(ns.RawLog.Count(db), 1, "开关打开时应记录一条")
    local record = db.rawLog[1]
    H.assertEqual(record.event, "CHAT_MSG_SAY", "语料应记事件名")
    H.assertEqual(record.args[1], "平常一句", "语料应记原文")
    H.assertEqual(record.args[2], "张三", "语料应记发送者")
    H.assertEqual(record.args[9], "大脚世界频道", "语料应记频道基名")
    H.assertEqual(record.args[11], 1001, "语料应记 lineID")
    H.assertEqual(record.args[12], "Player-1096-00000001", "语料应记 GUID")
    H.assertEqual(record.verdict, "pass", "普通消息应记 pass")

    -- 2) 第二个聊天框重放同一消息：不新增记录
    callFilter("平常一句", "张三", 1001)
    H.assertEqual(ns.RawLog.Count(db), 1, "同一条消息的第二个聊天框不应重复记录")

    -- 3) 开关关闭：不新增记录
    db.settings.rawLogEnabled = false
    callFilter("另一句话", "李四", 1002)
    H.assertEqual(ns.RawLog.Count(db), 1, "开关关闭后不应新增记录")
    db.settings.rawLogEnabled = true

    -- 4) 关键词拦截：verdict=block + 原因
    callFilter("代练速来", "王五", 1003)
    record = db.rawLog[#db.rawLog]
    H.assertEqual(record.verdict, "block", "关键词命中应记 block")
    H.assertContains(record.reason, "代练", "拦截原因应含词名")
    H.assertEqual(record.args[1], "代练速来", "被拦消息同样记原文")

    -- 5) 精简改写：verdict=rewrite + 改写文本，args[1] 保留原文
    db.settings.condenseEnabled = true
    local longText = string.rep("刷屏", 15)
    callFilter(longText, "赵六", 1004)
    record = db.rawLog[#db.rawLog]
    H.assertEqual(record.verdict, "rewrite", "精简改写应记 rewrite")
    H.assertEqual(record.text, "[精简] 刷屏 ×15", "语料应记改写后文本")
    H.assertEqual(record.args[1], longText, "args[1] 应保留原文")
    db.settings.condenseEnabled = false

    -- 6) 整条载荷不可读：不记录（机密值不得进缓冲，缓冲会随存档写盘）
    local before = ns.RawLog.Count(db)
    callFilter(SECRET, SECRET, 1005)
    H.assertEqual(ns.RawLog.Count(db), before, "整条载荷不可读时不应记录")

    -- 7) 受限身份路径：restricted 标记 + 只存可读字段
    local spamText = string.rep("广告", 20)
    callFilter(spamText, SECRET, 1006, "CHAT_MSG_CHANNEL")
    record = db.rawLog[#db.rawLog]
    H.assertEqual(record.restricted, true, "受限身份消息应带 restricted 标记")
    H.assertEqual(record.args[1], spamText, "受限身份仍应记可读文本")
    H.assertNil(record.args[2], "机密值发送者不得入缓冲")
    H.assertEqual(record.args[9], "大脚世界频道", "可读的频道基名应入缓冲")
    H.assertEqual(record.args[11], 1006, "可读的 lineID 应入缓冲")
    H.assertEqual(record.verdict, "pass", "不命中规则的受限消息应记 pass")

    -- 7a) 受限身份 + 命中关键词：block + 原因
    callFilter("代练加我 " .. string.rep("广告", 15), SECRET, 1007, "CHAT_MSG_CHANNEL")
    record = db.rawLog[#db.rawLog]
    H.assertEqual(record.verdict, "block", "受限身份命中关键词应记 block")
    H.assertContains(record.reason, "代练", "受限身份的拦截原因同样应记录")

    -- 7b) 受限身份 + 精简改写：rewrite + 改写文本
    db.settings.condenseEnabled = true
    callFilter(string.rep("广告", 20), SECRET, 1008, "CHAT_MSG_CHANNEL")
    record = db.rawLog[#db.rawLog]
    H.assertEqual(record.verdict, "rewrite", "受限身份的精简改写应记 rewrite")
    H.assertEqual(record.text, "[精简] 广告 ×20", "受限身份的改写文本应记录")
    db.settings.condenseEnabled = false

    -- 还原全局
    for _, name in ipairs(stubbedNames) do
        _G[name] = saved[name]
    end
    _G.ChatWardenDB = nil
end

-- ---------- 导出脚本往返 ----------

local function testExportRoundTrip()
    local exporter = H.loadModule("tests/export_corpus.lua")
    local tmpIn = os.tmpname()
    local tmpOut = os.tmpname()

    -- 模拟 SavedVariables 形态：全局赋值 + 无关字段 + 稀疏 args
    local fin = assert(io.open(tmpIn, "w"))
    fin:write([[
ChatWardenDB = {
    ["settings"] = { ["rawLogEnabled"] = true },
    ["scores"] = {},
    ["rawLog"] = {
        { ["time"] = 1000, ["event"] = "CHAT_MSG_SAY",
          ["args"] = { [1] = "你好", [2] = "张三", [11] = 7 }, ["verdict"] = "pass" },
        { ["time"] = 1005, ["event"] = "CHAT_MSG_CHANNEL",
          ["args"] = { [1] = "代练", [9] = "交易" },
          ["verdict"] = "block", ["reason"] = "关键词:代练" },
        { ["time"] = 1010, ["event"] = "CHAT_MSG_SAY",
          ["args"] = { [1] = "x", [3] = "洞" },
          ["verdict"] = "rewrite", ["text"] = "[精简] x" },
    },
}
]])
    fin:close()

    local count = exporter.Export(tmpIn, tmpOut)
    H.assertEqual(count, 3, "导出应报告记录条数")

    local records = dofile(tmpOut)
    H.assertEqual(#records, 3, "导出文件应载回同等条数")
    H.assertEqual(records[1].time, 1000, "第一条应保留时间戳")
    H.assertEqual(records[1].args[1], "你好", "第一条应保留原文")
    H.assertEqual(records[1].args[11], 7, "稀疏键应原样保留")
    H.assertEqual(records[2].verdict, "block", "第二条应保留判定")
    H.assertEqual(records[2].reason, "关键词:代练", "第二条应保留原因")
    H.assertEqual(records[3].args[3], "洞", "带洞的稀疏表应原样保留")
    H.assertEqual(records[3].text, "[精简] x", "改写文本应保留")
    H.assertEqual(records[1].event, "CHAT_MSG_SAY", "事件名应保留")

    os.remove(tmpIn)
    os.remove(tmpOut)
end

local function testExportRejectsMissingBuffer()
    local exporter = H.loadModule("tests/export_corpus.lua")
    local tmpIn = os.tmpname()
    local fin = assert(io.open(tmpIn, "w"))
    fin:write('ChatWardenDB = { ["settings"] = {} }\n')
    fin:close()

    local ok, err = pcall(exporter.Export, tmpIn, os.tmpname())
    H.assertFalse(ok, "存档没有语料缓冲时应报错")
    H.assertContains(tostring(err), "rawLog", "报错信息应提到 rawLog")

    os.remove(tmpIn)
end

testExportRoundTrip()
testExportRejectsMissingBuffer()

-- ---------- 语料重放（tests/replay_corpus.lua） ----------

local function testReplayCorpus()
    local replayer = H.loadModule("tests/replay_corpus.lua")
    -- 三条记录：唯一放行、关键词拦截（重放应复现）、记录为精简改写
    --（重放默认档现在默认开启精简，改写记录应复现 rewrite）
    local corpus = {
        { time = 1000, event = "CHAT_MSG_SAY",
          args = { [1] = "平常的一句", [2] = "张三", [11] = 1, [12] = "Player-1-AAAA" },
          verdict = "pass" },
        { time = 1010, event = "CHAT_MSG_SAY",
          args = { [1] = "代练速来", [2] = "李四", [11] = 2, [12] = "Player-1-BBBB" },
          verdict = "block", reason = "关键词:代练" },
        { time = 1020, event = "CHAT_MSG_SAY",
          args = { [1] = string.rep("刷屏", 15), [2] = "王五", [11] = 3, [12] = "Player-1-CCCC" },
          verdict = "rewrite", text = "[精简] 刷屏 ×15" },
    }

    local result = replayer.Replay(corpus)
    H.assertEqual(result.total, 3, "重放应处理全部记录")
    H.assertEqual(result.counts.block, 1, "关键词消息重放后仍应拦截")
    H.assertEqual(result.counts.pass, 1, "默认档下唯一文本应放行")
    H.assertEqual(result.counts.rewrite, 1, "默认档下精简改写记录应复现")
    H.assertEqual(result.reasons.keyword, 1, "拦截原因应归入 keyword")

    H.assertEqual(result.verdicts[1].replay, "pass", "唯一文本应重放为放行")
    H.assertEqual(result.verdicts[2].replay, "block", "关键词消息应重放为拦截")
    H.assertContains(result.verdicts[2].reason or "", "代练", "重放拦截应带原因")
    H.assertEqual(result.verdicts[3].replay, "rewrite", "默认档（精简开）改写记录应复现 rewrite")

    -- 判定一致计数：默认档三条全部一致
    H.assertEqual(result.matches, 3, "一致计数应按 verdict 逐条比对")

    -- restricted 记录重放不出受限路径：没有发送者，管线跳过、按放行计入
    local restrictedResult = replayer.Replay({
        { time = 1000, event = "CHAT_MSG_CHANNEL", restricted = true,
          args = { [1] = "广告", [9] = "交易", [11] = 7 },
          verdict = "pass" },
    })
    H.assertEqual(restrictedResult.verdicts[1].replay, "pass", "受限记录按无发送者放行")
    H.assertEqual(restrictedResult.matches, 1, "受限记录的放行判定应与记录一致")

    -- 报告格式：汇总行 + 逐条明细
    local report = replayer.FormatReport(result)
    H.assertContains(report, "共 3 条", "报告应带汇总行")
    H.assertContains(report, "[2] 重放=block(关键词:代练) 记录=block(关键词:代练)",
        "明细行应同时给出重放判定与记录判定")

    -- opts.condenseEnabled=false 对齐精简默认还关闭时捕获的旧语料：改写记录重放为放行
    local legacyOff = replayer.Replay(corpus, { condenseEnabled = false })
    H.assertEqual(legacyOff.counts.pass, 2, "关闭精简后改写记录与普通消息都应放行")
    H.assertEqual(legacyOff.matches, 2, "关闭精简后只有前两条与记录一致")

    -- opts.condenseEnabled=true 时，精简改写记录应复现 rewrite
    local condensed = replayer.Replay(corpus, { condenseEnabled = true })
    H.assertEqual(condensed.counts.rewrite, 1, "重放开精简后改写记录应复现")
    H.assertEqual(condensed.verdicts[3].replay, "rewrite", "第 3 条应重放为精简改写")
    H.assertEqual(condensed.verdicts[3].text, "[精简] 刷屏 ×15", "改写文本应与记录一致")
    H.assertEqual(condensed.matches, 3, "设置对齐后三条应全部一致")
end

testReplayCorpus()

print("PASS: test_rawlog")

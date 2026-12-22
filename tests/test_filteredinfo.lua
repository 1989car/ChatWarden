-- 覆盖设置面板「过滤信息」子分类用到的纯逻辑：
-- 原因计数、最近记录预览、预览行数据与颜色、UTF-8 截断。
-- 这些都在 API/FilteredTab.lua 里，控件怎么摆不在测试范围内。
local H = require("tests.harness")

local db = nil

-- 载入真实的界面文本与 FilteredTab，返回它挂在 ns 上的模块表
local function makeTab(log, settings)
    db = {
        settings = settings or { logLimit = 200, filteredTabEnabled = true },
        filteredLog = log or {},
    }
    local ns = {
        Storage = {
            ActiveDB = function() return db end,
            GetDB = function() return db end,
        },
        ChatHook = { Now = function() return 1000000 end },
        -- 身份表：测试里把玩家键直接当 GUID 用
        PlayerRegistry = {
            GuidFromPid = function(_, pid) return pid end,
        },
    }
    H.loadModuleWithNS("API/Locale.lua", ns)
    H.loadModuleWithNS("API/FilteredTab.lua", ns)
    return ns.FilteredTab, ns.Locale
end

-- 临时替换全局（客户端 API），结束后恢复
local function withGlobals(overrides, fn)
    local saved = {}
    for key, value in pairs(overrides) do
        saved[key] = rawget(_G, key)
        _G[key] = value
    end
    local ok, err = pcall(fn)
    for key in pairs(overrides) do
        _G[key] = saved[key]
    end
    if not ok then
        error(err, 0)
    end
end

-- 假聊天窗：只实现写消息要用到的接口
local function fakeChatFrame()
    local frame = { lines = {} }
    function frame:AddMessage(line)
        self.lines[#self.lines + 1] = line
    end
    function frame:SetMaxLines() end
    frame.inUse = true
    return frame
end

-- 造一条存档记录
local function entry(reasonKey, reason, sender, text, timeText)
    return {
        time = 1000000,
        timeText = timeText or "12:34:56",
        reasonKey = reasonKey,
        channel = "general",
        sender = sender or "张三",
        text = text or "消息内容",
        reason = reason or reasonKey,
    }
end

-- ---------- 原因种类与界面文本的一致性 ----------

local function testReasonKeysCoverAllFiveCauses()
    local tab = makeTab()
    local expected = { "keyword", "score", "blacklist", "duplicate", "interval" }

    H.assertEqual(#tab.REASON_KEYS, 5, "原因种类应为 5 类")
    for index = 1, #expected do
        H.assertEqual(tab.REASON_KEYS[index], expected[index],
            "第 " .. index .. " 类原因应为 " .. expected[index])
    end
end

local function testEveryReasonHasLabelDescAndColor()
    local tab, L = makeTab()
    for index = 1, #tab.REASON_KEYS do
        local key = tab.REASON_KEYS[index]
        H.assertNotNil(L.REASON_LABEL[key], key .. " 应有界面名称")
        H.assertNotNil(L.REASON_DESC[key], key .. " 应有图例说明")
        local color = tab.REASON_COLORS[key]
        H.assertNotNil(color, key .. " 应有颜色")
        H.assertEqual(#color, 10, key .. " 的颜色串应是 |cff 加 6 位十六进制")
        H.assertEqual(string.sub(color, 1, 4), "|cff", key .. " 的颜色串应以 |cff 开头")
    end
end

local function testReasonColorMatchesChatLogColor()
    -- 聊天窗口里写进日志的颜色与图例色块必须一致，
    -- 否则玩家按颜色对不上记录。
    local tab = makeTab()
    H.assertEqual(tab.REASON_COLORS.keyword, "|cffffd100", "关键词应为黄色")
    H.assertEqual(tab.REASON_COLORS.score, "|cffff8000", "评分应为橙色")
    H.assertEqual(tab.REASON_COLORS.blacklist, "|cffff4040", "黑名单应为红色")
    H.assertEqual(tab.REASON_COLORS.duplicate, "|cff40c0ff", "重复消息应为蓝色")
    H.assertEqual(tab.REASON_COLORS.interval, "|cffa335ee", "间隔过短应为紫色")
end

local function testGetReasonRgbReturnsNormalizedComponents()
    local tab = makeTab()
    local red, green, blue = tab.GetReasonRGB("keyword")
    H.assertNear(red, 1.0, 0.001, "关键词的红色分量应为 1")
    H.assertNear(green, 209 / 255, 0.001, "关键词的绿色分量应与色串一致")
    H.assertNear(blue, 0.0, 0.001, "关键词的蓝色分量应为 0")
    H.assertNil(tab.GetReasonRGB("不存在的原因"), "未知原因应返回 nil")
end

-- ---------- 原因计数 ----------

local function testCountByReasonCountsEachCause()
    local tab = makeTab({
        entry("keyword", "关键词:广告", "甲", "a"),
        entry("keyword", "关键词:广告", "乙", "b"),
        entry("score", "分值 30.0 ≥ 20", "丙", "c"),
        entry("blacklist", "黑名单", "丁", "d"),
    })
    local counts = tab.CountByReason()

    H.assertEqual(counts.keyword, 2, "关键词命中 2 次")
    H.assertEqual(counts.score, 1, "评分超阈值 1 次")
    H.assertEqual(counts.blacklist, 1, "黑名单 1 次")
    H.assertNil(counts.duplicate, "没有重复消息时不应出现该键")
    H.assertNil(counts.interval, "没有间隔过短时不应出现该键")
end

local function testCountByReasonIgnoresEntriesWithoutKey()
    local tab = makeTab({
        entry("keyword", "关键词:广告", "甲", "a"),
        { time = 1, timeText = "00:00:01", sender = "乙", text = "b" },
    })
    local counts = tab.CountByReason()

    H.assertEqual(counts.keyword, 1, "只统计有 reasonKey 的记录")
    local total = 0
    for _, value in pairs(counts) do
        total = total + value
    end
    H.assertEqual(total, 1, "没有 reasonKey 的记录不应计入任何一类")
end

local function testCountByReasonOnEmptyLog()
    local tab = makeTab({})
    local counts = tab.CountByReason()
    H.assertEqual(next(counts), nil, "空存档不应有任何计数")
end

-- ---------- 最近记录 ----------

local function testGetRecentReturnsNewestFirst()
    local tab = makeTab({
        entry("keyword", "关键词:广告", "甲", "第一条"),
        entry("score", "分值 30.0 ≥ 20", "乙", "第二条"),
        entry("blacklist", "黑名单", "丙", "第三条"),
    })
    local recent = tab.GetRecent(10)

    H.assertEqual(#recent, 3, "应返回全部三条")
    H.assertEqual(recent[1].text, "第三条", "最新的应排在最前")
    H.assertEqual(recent[2].text, "第二条", "次新的排在第二")
    H.assertEqual(recent[3].text, "第一条", "最旧的排在最后")
end

local function testGetRecentRespectsLimit()
    local log = {}
    for index = 1, 10 do
        log[index] = entry("keyword", "关键词:广告", "甲", "第" .. index .. "条")
    end
    local tab = makeTab(log)
    local recent = tab.GetRecent(3)

    H.assertEqual(#recent, 3, "应只返回最近 3 条")
    H.assertEqual(recent[1].text, "第10条", "应从最新一条开始")
    H.assertEqual(recent[3].text, "第8条", "第 3 条应是第 8 条记录")
end

local function testGetRecentOnEmptyLog()
    local tab = makeTab({})
    H.assertEqual(#tab.GetRecent(10), 0, "空存档的预览应为空")
end

-- ---------- 预览行数据 ----------

local function testBuildPreviewProvidesMetaAndText()
    local tab, L = makeTab({
        entry("keyword", "关键词:广告", "张三", "内容甲", "10:11:12"),
    })
    local rows, total = tab.BuildPreview(50, 12, 40)

    H.assertEqual(total, 1, "存档总数应为 1")
    H.assertEqual(#rows, 1, "应生成一行预览")
    H.assertEqual(rows[1].timeText, "10:11:12", "预览行应带时间")
    H.assertEqual(rows[1].reason, "关键词:广告", "预览行应带原因文本")
    H.assertEqual(rows[1].sender, "张三", "预览行应带发送者")
    H.assertEqual(rows[1].text, "内容甲", "预览行应带消息内容")
    H.assertEqual(rows[1].color, tab.REASON_COLORS.keyword, "预览行应带原因颜色")
end

local function testBuildPreviewTruncatesLongText()
    local longText = string.rep("字", 80)
    local tab = makeTab({
        entry("score", "分值 30.0 ≥ 20", "张三", longText),
    })
    local rows = tab.BuildPreview(50, 12, 40)

    -- 截断按「字」算：一个汉字 3 字节，40 个字是 120 字节，加省略号 3 字节
    H.assertEqual(#rows[1].text, 40 * 3 + 3, "超长内容应截断到 40 字并加省略号")
    H.assertEqual(string.sub(rows[1].text, -3), "…", "截断后应带省略号")
end

local function testBuildPreviewUsesReasonKeyWhenReasonMissing()
    local tab = makeTab({
        { time = 1, timeText = "10:11:12", reasonKey = "interval", sender = "乙", text = "x" },
    })
    local rows = tab.BuildPreview(50, 12, 40)

    H.assertEqual(rows[1].reason, "interval", "没有原因文本时应退回用 reasonKey")
    H.assertEqual(rows[1].color, tab.REASON_COLORS.interval, "颜色仍按 reasonKey 取")
end

local function testBuildPreviewKeepsNewestFirst()
    local tab = makeTab({
        entry("keyword", "关键词:广告", "甲", "旧"),
        entry("keyword", "关键词:广告", "乙", "新"),
    })
    local rows = tab.BuildPreview(50, 12, 40)

    H.assertEqual(rows[1].text, "新", "预览应把最新的排在第一行")
    H.assertEqual(rows[2].text, "旧", "较旧的排在第二行")
end

-- ---------- 行格式与发送者显示 ----------

local function testFormatLineWrapsSenderInBrackets()
    local tab = makeTab()
    local line = tab.FormatLine("12:34:56", "keyword", "关键词:代练", "[张三]", "general", "求代练")

    H.assertContains(line, "[12:34:56]", "行首应是时间")
    H.assertContains(line, "[|cffffd100关键词:代练|r]", "原因应带方括号与颜色")
    H.assertContains(line, "[张三]", "发送者应带方括号")
    H.assertContains(line, "(综合频道)", "发送者后面是频道")
    H.assertContains(line, "求代练", "行尾是消息内容")
    -- 格式串不给发送者位包括号（显示文本自带一层），否则真机上是「[[名字]]」
    H.assertEqual(line:find("[[张三]]", 1, true), nil, "发送者不应出现两层方括号")
end

-- ---------- 真实频道名（种类名的回退顺序） ----------

local function testFormatLinePrefersRealChannelName()
    local tab = makeTab()
    local line = tab.FormatLine("12:34:56", "keyword", "关键词:代练", "[张三]", "zone", "求代练", "交易")

    H.assertContains(line, "(交易)", "有真实频道名时应显示频道名")
    H.assertEqual(line:find("其它区域频道", 1, true), nil, "有真实频道名时不应再显示种类名")
end

local function testFormatLineFallsBackToKindName()
    local tab = makeTab()
    local blank = tab.FormatLine("12:34:56", "keyword", "关键词:代练", "[张三]", "zone", "求代练", "")
    H.assertContains(blank, "(其它区域频道)", "空频道名应退回种类名")
    -- 说/喊/密语没有频道名：不传时保持种类名
    local say = tab.FormatLine("12:34:56", "keyword", "关键词:代练", "[张三]", "say", "求代练", nil)
    H.assertContains(say, "(说)", "说不传频道名时应显示种类名")
end

local function testFormattedLineHasSingleBracketAroundSender()
    -- 完整链路：BuildSenderText 生成的链接显示文本自带一层括号，
    -- FormatLine 不再叠加，渲染结果恰好是「[名字]」
    local tab = makeTab()
    withGlobals({
        GetPlayerLink = function(name, display)
            return "|Hfake:" .. name .. "|h" .. display .. "|h"
        end,
    }, function()
        local senderText = tab.BuildSenderText("张三", "Player-1-2")
        local line = tab.FormatLine("12:34:56", "keyword", "关键词:代练", senderText, "general", "求代练")
        H.assertContains(line, "[张三]", "发送者应恰好一层方括号")
        H.assertEqual(line:find("[[张三]]", 1, true), nil, "发送者不应出现两层方括号")
    end)
end

local function testBuildSenderTextMakesPlayerLink()
    local tab = makeTab()
    withGlobals({
        GetPlayerLink = function(name, display)
            return "|Hfake:" .. name .. "|h" .. display .. "|h"
        end,
    }, function()
        local text = tab.BuildSenderText("张三", "Player-1-2")
        H.assertContains(text, "|Hfake:张三|h", "发送者应做成玩家链接")
        H.assertContains(text, "[张三]", "链接显示文本应带方括号")
    end)
end

local function testBuildSenderTextColorsByClass()
    local tab = makeTab()
    local colors = {
        MAGE = {
            WrapTextInColorCode = function(_, text)
                return "|cff0070dd" .. text .. "|r"
            end,
        },
    }
    withGlobals({
        GetPlayerInfoByGUID = function()
            return "法师", "MAGE"
        end,
        RAID_CLASS_COLORS = colors,
    }, function()
        local text = tab.BuildSenderText("张三", "Player-1-2")
        H.assertContains(text, "|cff0070dd张三|r", "发送者应按职业上色")
    end)
end

local function testBuildSenderTextFallsBackWithoutClientApis()
    local tab = makeTab()
    -- 客户端 API 缺失时不能报错：退回「[名字]」
    local text = tab.BuildSenderText("张三", "Player-1-2")
    H.assertEqual(text, "[张三]", "没有客户端 API 时应退回纯文本")
end

local function testWriteStoresSenderTextAndGuid()
    local tab = makeTab()
    local frame = fakeChatFrame()
    withGlobals({
        date = function()
            return "12:34:56"
        end,
        FCF_OpenTemporaryWindow = function()
            return frame
        end,
        FCF_SetWindowName = function() end,
        GetPlayerLink = function(name, display)
            return "|Hfake:" .. name .. "|h" .. display .. "|h"
        end,
    }, function()
        tab.Write({
            blocked = true,
            reasonKey = "keyword",
            reason = "关键词:代练",
            sender = "张三",
            senderKey = "Player-1-2",
            kind = "general",
            text = "求代练",
        })
    end)
    _G.ChatWardenFilteredFrame = nil

    local record = db.filteredLog[1]
    H.assertNotNil(record, "写入后存档里应有记录")
    H.assertEqual(record.sender, "张三", "存档应存纯名字（预览用）")
    H.assertContains(record.senderText, "[张三]", "存档应存格式化后的发送者")
    H.assertEqual(record.guid, "Player-1-2", "存档应存 GUID")
    H.assertContains(frame.lines[1], "[张三]", "窗口里写出的行应带方括号发送者")
end

local function testWriteStoresChannelNameAndShowsIt()
    local tab = makeTab()
    local frame = fakeChatFrame()
    withGlobals({
        date = function()
            return "12:34:56"
        end,
        FCF_OpenTemporaryWindow = function()
            return frame
        end,
        FCF_SetWindowName = function() end,
        GetPlayerLink = function(name, display)
            return "|Hfake:" .. name .. "|h" .. display .. "|h"
        end,
    }, function()
        tab.Write({
            blocked = true,
            reasonKey = "keyword",
            reason = "关键词:代练",
            sender = "张三",
            senderKey = "Player-1-2",
            kind = "zone",
            channelName = "交易",
            text = "求代练",
        })
    end)
    _G.ChatWardenFilteredFrame = nil

    local record = db.filteredLog[1]
    H.assertEqual(record.channel, "zone", "存档仍存频道种类（回退显示用）")
    H.assertEqual(record.channelName, "交易", "存档应存真实频道名（回填还原频道位用）")
    H.assertContains(frame.lines[1], "(交易)", "窗口行应显示真实频道名而不是种类名")
end

local function testBackfillUsesStoredSenderText()
    local tab = makeTab({
        {
            time = 1,
            timeText = "12:34:56",
            reasonKey = "keyword",
            reason = "关键词:代练",
            channel = "general",
            sender = "张三",
            senderText = "[已存文本]",
            guid = "Player-1-2",
            text = "求代练",
        },
    })
    local frame = fakeChatFrame()
    withGlobals({
        date = function()
            return "12:34:56"
        end,
        FCF_OpenTemporaryWindow = function()
            return frame
        end,
        FCF_SetWindowName = function() end,
    }, function()
        tab.Ensure()
    end)
    _G.ChatWardenFilteredFrame = nil

    H.assertEqual(#frame.lines, 1, "重建窗口应回填一条记录")
    H.assertContains(frame.lines[1], "[已存文本]", "回填应沿用存档里的发送者文本")
end

local function testBackfillPrefersStoredChannelName()
    local tab = makeTab({
        {
            time = 1,
            timeText = "12:34:56",
            reasonKey = "keyword",
            reason = "关键词:代练",
            channel = "zone",
            channelName = "交易",
            sender = "张三",
            senderText = "[张三]",
            guid = "Player-1-2",
            text = "求代练",
        },
    })
    local frame = fakeChatFrame()
    withGlobals({
        date = function()
            return "12:34:56"
        end,
        FCF_OpenTemporaryWindow = function()
            return frame
        end,
        FCF_SetWindowName = function() end,
    }, function()
        tab.Ensure()
    end)
    _G.ChatWardenFilteredFrame = nil

    H.assertContains(frame.lines[1], "(交易)", "回填应沿用存档里的真实频道名")
end

local function testBackfillOldEntriesFallBackToKindName()
    -- 旧存档记录没有 channelName 字段：回填退回种类名，频道位不能变成空白
    local tab = makeTab({
        {
            time = 1,
            timeText = "12:34:56",
            reasonKey = "keyword",
            reason = "关键词:代练",
            channel = "zone",
            sender = "张三",
            senderText = "[张三]",
            text = "求代练",
        },
    })
    local frame = fakeChatFrame()
    withGlobals({
        date = function()
            return "12:34:56"
        end,
        FCF_OpenTemporaryWindow = function()
            return frame
        end,
        FCF_SetWindowName = function() end,
    }, function()
        tab.Ensure()
    end)
    _G.ChatWardenFilteredFrame = nil

    H.assertContains(frame.lines[1], "(其它区域频道)", "旧记录回填应退回种类名")
end

-- ---------- UTF-8 截断 ----------

local function testTruncateCharsCountsChineseAsOneChar()
    local tab = makeTab()
    local text = string.rep("中", 10)

    H.assertEqual(tab.TruncateChars(text, 10), text, "刚好等于上限时不应截断")
    local cut = tab.TruncateChars(text, 5)
    H.assertEqual(#cut, 5 * 3 + 3, "应保留 5 个汉字加省略号（3 字节）")
    H.assertEqual(string.sub(cut, -3), "…", "截断后应带省略号")
end

local function testTruncateCharsHandlesAscii()
    local tab = makeTab()
    H.assertEqual(tab.TruncateChars("abcdef", 3), "abc…", "英文按字符截断")
    H.assertEqual(tab.TruncateChars("abc", 10), "abc", "未超长时原样返回")
end

local function testTruncateCharsOnNonString()
    local tab = makeTab()
    H.assertEqual(tab.TruncateChars(nil, 10), "", "nil 应返回空串")
    H.assertEqual(tab.TruncateChars(123, 10), "", "非字符串应返回空串")
end

-- ---------- 清空 ----------

local function testClearEmptiesStoredLog()
    local tab = makeTab({
        entry("keyword", "关键词:广告", "甲", "a"),
        entry("score", "分值 30.0 ≥ 20", "乙", "b"),
    })
    tab.Clear()

    H.assertEqual(#db.filteredLog, 0, "清空后存档里不应还有记录")
    H.assertEqual(#tab.GetLog(), 0, "清空后取不到记录")
    H.assertEqual(next(tab.CountByReason()), nil, "清空后各原因计数都应为 0")
end

testReasonKeysCoverAllFiveCauses()
testEveryReasonHasLabelDescAndColor()
testReasonColorMatchesChatLogColor()
testGetReasonRgbReturnsNormalizedComponents()
testCountByReasonCountsEachCause()
testCountByReasonIgnoresEntriesWithoutKey()
testCountByReasonOnEmptyLog()
testGetRecentReturnsNewestFirst()
testGetRecentRespectsLimit()
testGetRecentOnEmptyLog()
testBuildPreviewProvidesMetaAndText()
testBuildPreviewTruncatesLongText()
testBuildPreviewUsesReasonKeyWhenReasonMissing()
testBuildPreviewKeepsNewestFirst()
testFormatLineWrapsSenderInBrackets()
testFormatLinePrefersRealChannelName()
testFormatLineFallsBackToKindName()
testFormattedLineHasSingleBracketAroundSender()
testBuildSenderTextMakesPlayerLink()
testBuildSenderTextColorsByClass()
testBuildSenderTextFallsBackWithoutClientApis()
testWriteStoresSenderTextAndGuid()
testWriteStoresChannelNameAndShowsIt()
testBackfillUsesStoredSenderText()
testBackfillPrefersStoredChannelName()
testBackfillOldEntriesFallBackToKindName()
testTruncateCharsCountsChineseAsOneChar()
testTruncateCharsHandlesAscii()
testTruncateCharsOnNonString()
testClearEmptiesStoredLog()

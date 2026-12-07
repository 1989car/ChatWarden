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

-- 旧存档可能把关键词存成数组（数字键）。这类条目不是关键词名：
-- 既不能参与匹配，也不该让排序抛 "attempt to compare string with number"。
local function testMalformedKeywordTableIsIgnored()
    local f = KeywordFilter.New({
        ["代练"] = { type = "包含", builtin = true },
        [1] = { word = "卖号", action = "block" },
        [2] = "接单",
    })
    H.assertEqual(f:Match("求代练"), "代练", "字符串键关键词仍应命中")
    H.assertNil(f:Match("卖号"), "数字键条目不应参与匹配")
    H.assertNil(f:Match("接单"), "数字键的字符串条目也不应参与匹配")
end

local function testNonTableEntryIsTreatedAsContains()
    local f = KeywordFilter.New({ ["代练"] = true })
    H.assertEqual(f:Match("求代练"), "代练", "值不是表的条目也应能参与匹配")
end

testCaseInsensitive()
testMatchReturnsExactlyOneValue()
testMalformedKeywordTableIsIgnored()
testNonTableEntryIsTreatedAsContains()
testEmptyAndBlankKeywordsAreSkipped()
testSubstringMatch()
testWholeWordRejectsAdjacentHan()
testWholeWordRejectsRealFalsePositive()
testMatchAllReturnsEachKeywordOnce()
testEmptyFilterNeverMatches()
testBuiltInTypeDefault()

-- ---------- For(db)：缓存失效收在模块内 ----------

local function testForReturnsCachedMatcherUntilTableOrVersionChanges()
    local db = { keywords = { ["代练"] = { type = "包含" } }, keywordsVersion = 1 }
    local first = KeywordFilter.For(db)
    H.assertNotNil(first:Match("代练接单"), "首次应命中")
    H.assertEqual(KeywordFilter.For(db), first, "词表与版本未变时应返回缓存实例")

    -- 编辑词表 + 递增版本号（Storage.SetKeyword 的职责）后，热路径立即可见
    db.keywords["工作室"] = { type = "包含" }
    db.keywordsVersion = 2
    local second = KeywordFilter.For(db)
    H.assertTrue(second ~= first, "版本号变化应重编匹配器")
    H.assertNotNil(second:Match("找个工作室"), "编辑后新词应立即生效")

    -- 换一张词表（引用变化）即使版本号相同也要重编
    local db2 = { keywords = { ["外挂"] = { type = "包含" } }, keywordsVersion = 2 }
    local third = KeywordFilter.For(db2)
    H.assertTrue(third ~= second, "词表引用变化应重编匹配器")
    H.assertNotNil(third:Match("卖外挂"), "新词表应生效")
end

testForReturnsCachedMatcherUntilTableOrVersionChanges()

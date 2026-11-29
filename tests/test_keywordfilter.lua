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
testSubstringMatch()
testWholeWordRejectsAdjacentHan()
testMatchAllReturnsEachKeywordOnce()
testEmptyFilterNeverMatches()
testBuiltInTypeDefault()

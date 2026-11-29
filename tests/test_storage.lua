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
end

testDefaultsAreFilled()
testBuiltinKeywordsArePresent()
testRemovedBuiltinStaysRemoved()
testUserValuesAreNotOverwritten()
testCopyDefaultsReturnsFreshTable()

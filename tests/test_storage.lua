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

local function testRecentMessagesIsInitialized()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertEqual(type(db.recentMessages), "table", "短窗口记录应初始化为空表")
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
testBuiltinKeywordsCarryAction()
testLegacySaveWithoutVersionIsMigrated()
testMigrationPreservesUserEdits()
testMigrationDoesNotResurrectRemovedBuiltin()
testWhitelistIsInitialized()
testRecentMessagesIsInitialized()
testRemovedBuiltinStaysRemoved()
testUserValuesAreNotOverwritten()
testCopyDefaultsReturnsFreshTable()
testGetDBCreatesMissingGlobal()
testEnsureDefaultsHandlesNonTable()
testEnsureDefaultsKeepsExistingSave()

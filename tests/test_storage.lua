local H = require("tests.harness")
local Storage = H.loadModule("Core/Storage.lua")

local function countKeys(t)
    local count = 0
    for _ in pairs(t) do
        count = count + 1
    end
    return count
end

local function testDefaultsAreFilled()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.settings, "settings 应被补齐")
    H.assertEqual(db.settings.enabled, true, "插件默认启用")
    H.assertEqual(db.settings.keywordEnabled, true, "关键词过滤默认启用")
    H.assertEqual(db.settings.scoreEnabled, true, "自动评分默认启用")
    H.assertEqual(db.settings.filteredTabEnabled, true, "过滤信息 tab 默认启用")
    H.assertEqual(db.settings.threshold, 20, "屏蔽阈值默认 20")
    H.assertEqual(db.settings.halfLifeMinutes, 360, "半衰期默认 6 小时")
    H.assertEqual(db.settings.exemptFriends, true, "默认豁免好友与队友")
    H.assertEqual(db.settings.logLimit, 500, "过滤记录上限默认 500")
    H.assertFalse(db.settings.channels.whisper, "密语频道默认不检查")
    H.assertNil(db.settings.keywordCountsAsScore, "已删除的开关不应留在存档里")
    H.assertEqual(db.version, Storage.CURRENT_VERSION, "版本号应写入")
end

local function testBuiltinKeywordsAreBlockOnly()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertEqual(#Storage.BUILTIN_KEYWORDS, 7, "内置词表 7 条")
    H.assertNotNil(db.keywords["代练"], "应包含内置词「代练」")
    H.assertEqual(db.keywords["代练"].type, "包含", "默认匹配方式为包含")
    H.assertEqual(db.keywords["代练"].builtin, true, "内置词应标记 builtin")
    H.assertNil(db.keywords["代练"].action, "词条上不应残留 action")
    H.assertNil(db.keywords["代练"].weight, "词条上不应残留 weight")

    for _, word in ipairs({ "招募", "收徒", "拉人", "出售", "带本", "带刷", "私聊我" }) do
        H.assertNil(db.keywords[word], "旧的计分内置词「" .. word .. "」不应进词表")
    end
end

local function testSaveWithoutVersionGetsCurrentVersion()
    -- 老存档没有 version 字段：版本号只是形态标记，不参与迁移判断
    local db = { keywords = { ["代练"] = { type = "包含", builtin = true } } }
    Storage.EnsureDefaults(db)

    H.assertEqual(db.version, Storage.CURRENT_VERSION, "补齐后版本号应为当前版本")
    H.assertEqual(db.keywords["代练"].type, "包含", "内置词不应被改动")
end

local function testUserEditsArePreserved()
    local db = { keywords = {
        ["我的词"] = { type = "整词", builtin = false },
    } }
    Storage.EnsureDefaults(db)

    H.assertEqual(db.keywords["我的词"].type, "整词", "用户改过的匹配模式不应被覆盖")
    H.assertEqual(db.keywords["我的词"].builtin, false, "用户自建词不应被标成内置")
    H.assertNil(db.keywords["我的词"].action, "词条上不应残留 action")
end

local function testScoreBuiltinWordsAreRemoved()
    local db = { keywords = {
        ["招募"] = { type = "包含", action = "score", weight = 2, builtin = true },
        ["收徒"] = { type = "包含", action = "score", weight = 2, builtin = true },
    } }
    Storage.EnsureDefaults(db)

    H.assertNil(db.keywords["招募"], "旧的计分内置词应从词表移除")
    H.assertNil(db.keywords["收徒"], "旧的计分内置词应从词表移除")
    H.assertEqual(db.removedBuiltin["招募"], true, "移除的计分内置词应记入 removedBuiltin")
    H.assertEqual(db.removedBuiltin["收徒"], true, "移除的计分内置词应记入 removedBuiltin")
end

local function testUserBlockedScoreBuiltinIsKept()
    -- 用户把计分内置词手动改成拦截：那是用户留下的意图，不该被迁移删掉
    local db = { keywords = {
        ["带本"] = { type = "整词", action = "block", builtin = true },
    } }
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.keywords["带本"], "用户改成拦截的计分内置词应保留")
    H.assertEqual(db.keywords["带本"].type, "整词", "匹配模式不应被覆盖")
    H.assertNil(db.keywords["带本"].action, "词条上不应残留 action")
end

local function testUserScoreKeywordBecomesBlockKeyword()
    local db = { keywords = {
        ["我的计分词"] = { type = "包含", action = "score", weight = 3 },
    } }
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.keywords["我的计分词"], "用户自建的词应保留")
    H.assertNil(db.keywords["我的计分词"].action, "计分动作应被清掉")
    H.assertNil(db.keywords["我的计分词"].weight, "权重应被清掉")
    H.assertEqual(db.keywords["我的计分词"].type, "包含", "匹配模式不变")
end

local function testNormalizationIsIdempotent()
    local db = { keywords = {
        ["招募"] = { type = "包含", action = "score", weight = 2, builtin = true },
        ["我的词"] = { type = "整词", action = "block" },
    } }
    Storage.EnsureDefaults(db)

    local function snapshot()
        local result = {}
        for name, entry in pairs(db.keywords) do
            result[name] = tostring(entry.type) .. "/" .. tostring(entry.builtin)
        end
        return result
    end

    local first = snapshot()
    Storage.EnsureDefaults(db)
    local second = snapshot()

    H.assertEqual(countKeys(second), countKeys(first), "重复归一化后词表条目数不应变化")
    for name, value in pairs(first) do
        H.assertEqual(second[name], value, "重复归一化后词条应一致：" .. name)
    end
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

local function testPlayerRegistryIsInitialized()
    local db = {}
    Storage.EnsureDefaults(db)

    H.assertEqual(type(db.players), "table", "玩家登记表应初始化为空表")
    H.assertEqual(type(db.playerNames), "table", "玩家名字索引应初始化为空表")
end

local function testEnsureDefaultsKeepsExistingRegistry()
    local db = { players = { ["Player-1-1"] = { guid = "Player-1-1" } } }
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.players["Player-1-1"], "已有玩家登记不应被清空")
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
    H.assertEqual(b.threshold, 20, "CopyDefaults 每次应返回新表")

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

local function testActiveDBReturnsFilledDB()
    _G.ChatWardenDB = nil
    local db = Storage.ActiveDB()
    H.assertEqual(_G.ChatWardenDB, db, "ActiveDB 应取当前全局存档")
    H.assertNotNil(db.settings, "ActiveDB 返回的存档应已补齐默认值")
    H.assertEqual(db.settings.threshold, 20, "补齐结果与 EnsureDefaults 一致")
    H.assertNotNil(db.keywords["代练"], "默认词表应已写入")
    -- 幂等：二次调用返回同一张表且不改变已补齐字段。
    local again = Storage.ActiveDB()
    H.assertEqual(again, db, "重复调用应返回同一张存档表")
    H.assertEqual(again.settings.threshold, 20, "重复调用不应改写已有配置")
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

-- 旧版存档把关键词存成数组：{ {word="代练", score=2, action="block"}, ... }。
-- 数字键和字符串键混在一张表里时，table.sort 会拿数字和字符串比较，
-- 直接报 "attempt to compare string with number"——设置面板与关键词匹配一起崩。
local function testLegacyArrayKeywordsAreNormalized()
    local db = { keywords = {
        { word = "卖号", score = 2, action = "block" },
        { word = "代练", score = 2, action = "block" },
    } }
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.keywords["卖号"], "旧版数组词条应迁成按词名索引")
    H.assertEqual(db.keywords["卖号"].type, "包含", "旧版词条缺匹配方式时按包含处理")
    H.assertEqual(db.keywords["卖号"].builtin, false, "旧版自定义词不应标成内置")
    H.assertNil(db.keywords["卖号"].action, "旧版词条的动作应被丢弃")
    H.assertNil(db.keywords[1], "旧版数组的数字键应被清掉")
    H.assertNil(db.keywords[2], "旧版数组的数字键应被清掉")

    -- 迁移后的表必须能安全排序：只要还剩一个数字键，排序就会炸
    local names = {}
    for name in pairs(db.keywords) do
        names[#names + 1] = name
    end
    local ok = pcall(table.sort, names)
    H.assertTrue(ok, "迁移后的关键词表键应全是字符串，能安全排序")
end

local function testLegacyArrayScoreBuiltinIsRemoved()
    -- 旧版数组里的计分内置词（拉人）不该作为自定义词留下来
    local db = { keywords = { { word = "拉人", score = 3, action = "score" } } }
    Storage.EnsureDefaults(db)

    H.assertNil(db.keywords["拉人"], "旧版计分内置词数组条目应被移除")
    H.assertEqual(db.removedBuiltin["拉人"], true, "移除的计分内置词应记入 removedBuiltin")
end

local function testLegacyStringArrayKeywordsAreNormalized()
    local db = { keywords = { "卖号", "代练" } }
    Storage.EnsureDefaults(db)

    H.assertNotNil(db.keywords["卖号"], "旧版字符串词条也应迁成按词名索引")
    H.assertNil(db.keywords[1], "旧版字符串数组的数字键应被清掉")
    H.assertNil(db.keywords[2], "旧版字符串数组的数字键应被清掉")
end

testDefaultsAreFilled()
testBuiltinKeywordsAreBlockOnly()
testSaveWithoutVersionGetsCurrentVersion()
testUserEditsArePreserved()
testScoreBuiltinWordsAreRemoved()
testUserBlockedScoreBuiltinIsKept()
testUserScoreKeywordBecomesBlockKeyword()
testNormalizationIsIdempotent()
testLegacyArrayKeywordsAreNormalized()
testLegacyArrayScoreBuiltinIsRemoved()
testLegacyStringArrayKeywordsAreNormalized()
testMigrationDoesNotResurrectRemovedBuiltin()
testWhitelistIsInitialized()
testRecentMessagesIsInitialized()
testPlayerRegistryIsInitialized()
testEnsureDefaultsKeepsExistingRegistry()
testRemovedBuiltinStaysRemoved()
testUserValuesAreNotOverwritten()
testCopyDefaultsReturnsFreshTable()
testGetDBCreatesMissingGlobal()
testActiveDBReturnsFilledDB()
testEnsureDefaultsHandlesNonTable()
testEnsureDefaultsKeepsExistingSave()

-- ---------- 新增设置项 ----------

local function testBehaviorSettingsHaveDefaults()
    local db = {}
    Storage.EnsureDefaults(db)
    H.assertEqual(db.settings.minIntervalSamePlayer, 3, "同玩家最小间隔默认 3 秒")
    H.assertEqual(db.settings.condenseEnabled, true, "精简默认开启")
end

local function testBehaviorSettingsAreIdempotent()
    local db = {}
    Storage.EnsureDefaults(db)
    db.settings.minIntervalSamePlayer = 10
    Storage.EnsureDefaults(db)
    H.assertEqual(db.settings.minIntervalSamePlayer, 10, "已有设置不应被默认值覆盖")
end

testBehaviorSettingsHaveDefaults()
testBehaviorSettingsAreIdempotent()

-- ---------- MergeLegacyScores：旧名字键评分记录并入 GUID 键 ----------

local ns = {
    ScoreEngine = H.loadModule("Core/ScoreEngine.lua"),
    PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua"),
}
Storage = H.loadModuleWithNS("Core/Storage.lua", ns)

local function testMergeLegacyScoresMergesOldNameKey()
    -- 旧版评分记录按「小写完整名」索引。换成 GUID 键后，
    -- 同一个人的历史分值要并到 GUID 键上，不能从头计分。
    local db = {
        scores = {
            ["张三-甲"] = { score = 8, updated = 1000, recentTexts = {}, recentTimes = {},
                reasons = { link = true } },
        },
        players = {},
        playerNames = {},
    }
    ns.PlayerRegistry.Touch(db, "GUID_A", "张三-甲", "张三", 1000)
    local merged = Storage.MergeLegacyScores(db, "GUID_A", "张三-甲", 1000, 30)
    H.assertEqual(merged, 1, "应合并一条旧记录")
    H.assertTrue(db.scores["张三-甲"] == nil, "旧键应被移除")
    H.assertNotNil(db.scores["GUID_A"], "历史分值应并到 GUID 键")
    H.assertTrue(db.scores["GUID_A"].score >= 8, "合并后的分值不应低于原分值")
    H.assertTrue(db.scores["GUID_A"].reasons.link, "触发原因应一并合并")
end

local function testMergeLegacyScoresMissingDepsReturnsZero()
    -- 依赖缺失（如未注入 ScoreEngine 的加载环境）时安静返回 0，与迁移前守卫一致。
    local bareStorage = H.loadModuleWithNS("Core/Storage.lua", {})
    H.assertEqual(bareStorage.MergeLegacyScores({ scores = {} }, "GUID_A", "张三-甲", 1000, 30),
        0, "依赖缺失时应返回 0")
end

testMergeLegacyScoresMergesOldNameKey()
testMergeLegacyScoresMissingDepsReturnsZero()

-- ---------- SetKeyword / RemoveKeyword：词表写入统一走这里 ----------

local function testSetKeywordAddsAndBumpsVersion()
    local db = { keywords = {} }
    Storage.SetKeyword(db, "工作室")
    H.assertNotNil(db.keywords["工作室"], "新词应写入词表")
    H.assertEqual(db.keywords["工作室"].type, "包含", "默认匹配方式为包含")
    H.assertEqual(db.keywords["工作室"].builtin, false, "用户词不应标记 builtin")
    H.assertTrue((db.keywordsVersion or 0) > 0, "版本号应递增")

    local version = db.keywordsVersion
    Storage.SetKeyword(db, "工作室")
    H.assertEqual(db.keywords["工作室"].type, "包含", "已存在的词不应被覆盖")
    H.assertTrue(db.keywordsVersion > version, "重复添加也应递增版本号（幂等写）")
end

local function testRemoveKeywordHandlesBuiltinAndVersion()
    local db = {
        keywords = {
            ["代练"] = { type = "包含", builtin = true },
            ["自定义"] = { type = "整词", builtin = false },
        },
        removedBuiltin = {},
    }
    Storage.RemoveKeyword(db, "代练")
    H.assertTrue(db.keywords["代练"] == nil, "内置词应被移除")
    H.assertTrue(db.removedBuiltin["代练"], "内置词删除应记入 removedBuiltin")

    local version = db.keywordsVersion
    Storage.RemoveKeyword(db, "自定义")
    H.assertTrue(db.keywords["自定义"] == nil, "用户词应被移除")
    H.assertNil(db.removedBuiltin["自定义"], "用户词不应记入 removedBuiltin")
    H.assertTrue(db.keywordsVersion > version, "删除应递增版本号")
end

testSetKeywordAddsAndBumpsVersion()
testRemoveKeywordHandlesBuiltinAndVersion()

-- 版本号语义：「词表内容变了」才递增。重复 EnsureDefaults 是读路径曾经的副作用，
-- 不应稀释这个语义（热路径据此判断匹配器是否过期）。
local function testEnsureDefaultsStableKeepsVersion()
    local db = Storage.EnsureDefaults({})
    local version = db.keywordsVersion
    H.assertTrue((version or 0) > 0, "首次初始化应有版本号")

    Storage.EnsureDefaults(db)
    H.assertEqual(db.keywordsVersion, version, "词表未变时重复 EnsureDefaults 不应递增版本号")

    -- 词表被迁移改动时仍要递增：模拟用户词带残留 action 的旧形态
    db.keywords["旧词"] = { type = "包含", action = "block" }
    local before = db.keywordsVersion
    Storage.EnsureDefaults(db)
    H.assertEqual(db.keywords["旧词"].action, nil, "残留 action 应被清除")
    H.assertTrue(db.keywordsVersion > before, "迁移改动词表后应递增版本号")
end

testEnsureDefaultsStableKeepsVersion()

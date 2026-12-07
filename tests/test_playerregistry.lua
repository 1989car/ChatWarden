-- 玩家身份登记表：GUID 与名字的对应关系。
--
-- 这是「插件内部用 GUID 当唯一键」的核心：改名不换键、同名能区分、
-- 手打名字能反查到具体角色。
local H = require("tests.harness")
local PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua")

local GUID_A = "Player-1234-0000AAAA"
local GUID_B = "Player-1234-0000BBBB"

local function newDB()
    return { players = {}, playerNames = {} }
end

local function testPlayerIdPrefersGuid()
    H.assertEqual(PlayerRegistry.PlayerId(GUID_A, "张三-甲"), GUID_A, "有 GUID 时键就是 GUID")
    H.assertEqual(PlayerRegistry.PlayerId(nil, "张三-甲"), "name:张三-甲", "没有 GUID 时退回名字键")
    H.assertEqual(PlayerRegistry.PlayerId("", "张三-甲"), "name:张三-甲", "空 GUID 视同没有")
    H.assertEqual(PlayerRegistry.NameId("张三-甲"), "name:张三-甲", "名字键与 PlayerId 一致")
end

local function testIsPlayerKey()
    H.assertTrue(PlayerRegistry.IsPlayerKey(GUID_A), "GUID 是玩家键")
    H.assertTrue(PlayerRegistry.IsPlayerKey("name:张三-甲"), "名字键是玩家键")
    H.assertFalse(PlayerRegistry.IsPlayerKey("张三-甲"), "旧版的小写名字键不是玩家键")
    H.assertFalse(PlayerRegistry.IsPlayerKey(""), "空串不是玩家键")
end

local function testTouchRecordsPlayer()
    local db = newDB()
    local pid = PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    H.assertEqual(pid, GUID_A, "登记应返回玩家键")
    local record = PlayerRegistry.Get(db, GUID_A)
    H.assertEqual(record.guid, GUID_A, "登记应记住 GUID")
    H.assertEqual(record.fullName, "张三-甲", "登记应记住完整名")
    H.assertEqual(record.name, "张三", "登记应记住短名")
    H.assertEqual(record.lastSeen, 100, "登记应记住最后出现时间")
end

local function testTouchKeepsAliasesAfterRename()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    PlayerRegistry.Touch(db, GUID_A, "李四-甲", "李四", 200)
    local record = PlayerRegistry.Get(db, GUID_A)
    H.assertEqual(record.fullName, "李四-甲", "改名后应更新当前名")
    H.assertEqual(#record.aliases, 2, "改名后应保留两个历史名")
    H.assertEqual(record.aliases[1], "张三-甲", "第一个历史名应是改名前的名字")
    -- 旧名字仍能反查到同一个人
    local resolved = PlayerRegistry.Resolve(db, "张三-甲")
    H.assertEqual(resolved.status, "ok", "旧名字仍应能解析")
    H.assertEqual(resolved.pid, GUID_A, "旧名字应解析到同一个玩家")
end

local function testResolveByFullName()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    local resolved = PlayerRegistry.Resolve(db, "张三-甲")
    H.assertEqual(resolved.status, "ok", "完整名应唯一命中")
    H.assertEqual(resolved.pid, GUID_A, "应解析到对应 GUID")
end

local function testResolveAmbiguousForSameNameAcrossRealms()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    PlayerRegistry.Touch(db, GUID_B, "张三-乙", "张三", 100)
    local resolved = PlayerRegistry.Resolve(db, "张三")
    H.assertEqual(resolved.status, "ambiguous", "同名跨服应判为歧义")
    H.assertEqual(#resolved.candidates, 2, "歧义时应列出两个候选")
end

local function testResolveUnknown()
    local db = newDB()
    local resolved = PlayerRegistry.Resolve(db, "李四-甲")
    H.assertEqual(resolved.status, "unknown", "没见过的玩家应判为未知")
end

local function testFindByFullName()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    local matches = PlayerRegistry.FindByFullName(db, "张三-甲")
    H.assertEqual(#matches, 1, "按完整名应找到一个")
    H.assertEqual(matches[1], GUID_A, "应找到对应玩家键")
    H.assertEqual(#PlayerRegistry.FindByFullName(db, "不存在"), 0, "不存在的名字应为空")
end

local function testLegacyScoreKeysIncludeAliases()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    PlayerRegistry.Touch(db, GUID_A, "李四-甲", "李四", 200)
    local keys = PlayerRegistry.LegacyScoreKeys(db, GUID_A, "李四-甲")
    H.assertEqual(#keys, 2, "旧评分键应包含当前名与历史名")
    local found = {}
    for _, key in ipairs(keys) do
        found[key] = true
    end
    H.assertTrue(found["张三-甲"] == true, "应包含改名前的名字")
    H.assertTrue(found["李四-甲"] == true, "应包含当前名字")
end

local function testGuidFromPid()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    H.assertEqual(PlayerRegistry.GuidFromPid(db, GUID_A), GUID_A, "GUID 键直接返回 GUID")
    H.assertEqual(PlayerRegistry.GuidFromPid(db, "name:李四-甲"), nil, "没登记过的名字键取不到 GUID")
    H.assertEqual(PlayerRegistry.GuidFromPid(db, ""), nil, "空键取不到 GUID")
    H.assertEqual(PlayerRegistry.GuidFromPid(db, nil), nil, "nil 键取不到 GUID")
end

local function testNormalizeIdentityDropsLegacyEntries()
    local db = {
        blacklist = {
            ["张三-甲"] = { name = "张三" },          -- 旧版名字键
            [GUID_A] = { name = "张三", guid = GUID_A }, -- 新版 GUID 键
            ["name:李四-甲"] = { name = "李四-甲" },   -- 新版名字键
        },
        whitelist = {
            ["王五-甲"] = { name = "王五" },
        },
    }
    local dropped = PlayerRegistry.NormalizeIdentity(db)
    H.assertEqual(dropped.blacklist, 1, "应丢弃一条旧黑名单")
    H.assertEqual(dropped.whitelist, 1, "应丢弃一条旧白名单")
    H.assertTrue(db.blacklist["张三-甲"] == nil, "旧黑名单条目应被清掉")
    H.assertTrue(db.blacklist[GUID_A] ~= nil, "GUID 条目应保留")
    H.assertTrue(db.blacklist["name:李四-甲"] ~= nil, "名字条目应保留")
    H.assertTrue(db.whitelist["王五-甲"] == nil, "旧白名单条目应被清掉")
end

local function testForgetRemovesNameIndex()
    local db = newDB()
    PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    H.assertTrue(PlayerRegistry.Forget(db, GUID_A), "删除应成功")
    H.assertTrue(PlayerRegistry.Get(db, GUID_A) == nil, "登记应被删掉")
    H.assertEqual(#PlayerRegistry.FindByFullName(db, "张三-甲"), 0, "名字索引应同步清理")
end

local function testPruneKeepsTableBounded()
    local db = newDB()
    for i = 1, 520 do
        PlayerRegistry.Touch(db, string.format("Player-0000-%04d", i), string.format("玩家%d", i),
            string.format("玩家%d", i), i)
    end
    local count = 0
    for _ in pairs(db.players) do
        count = count + 1
    end
    H.assertTrue(count <= 500, "登记表应不超过 500 条，实际 " .. count)
end

local function testUpgradeNameEntriesConvertsToGuid()
    -- 右键添加时拿不到 GUID，只能按名字记；等这个玩家的 GUID 已知，
    -- 条目要升级成 GUID 键——之后他改名也不会脱身。
    local db = {
        blacklist = { ["name:张三-甲"] = { name = "张三-甲", addedAt = 1 } },
        whitelist = {},
    }
    local upgraded = PlayerRegistry.UpgradeNameEntries(db, "GUID_A", "张三-甲", "GUID_A")
    H.assertEqual(upgraded, 1, "应升级一条条目")
    H.assertTrue(db.blacklist["name:张三-甲"] == nil, "旧的名字条目应被移除")
    H.assertNotNil(db.blacklist["GUID_A"], "应生成 GUID 条目")
    H.assertEqual(db.blacklist["GUID_A"].guid, "GUID_A", "条目应记录 GUID")
end

local function testUpgradeNameEntriesAddsOnlyWhenMissing()
    -- 已有同 GUID 条目时只清理名字条目，不覆盖现有记录。
    local db = {
        blacklist = {
            ["name:张三-甲"] = { name = "张三-甲", addedAt = 1 },
            ["GUID_A"] = { name = "旧名", fullName = "旧名-甲", guid = "GUID_A", addedAt = 5 },
        },
        whitelist = {},
    }
    local upgraded = PlayerRegistry.UpgradeNameEntries(db, "GUID_A", "张三-甲", "GUID_A")
    H.assertEqual(upgraded, 1, "仍应清理名字条目")
    H.assertEqual(db.blacklist["GUID_A"].name, "旧名", "已有 GUID 条目不应被覆盖")
end

testPlayerIdPrefersGuid()
testUpgradeNameEntriesConvertsToGuid()
testUpgradeNameEntriesAddsOnlyWhenMissing()
testIsPlayerKey()
testTouchRecordsPlayer()
testTouchKeepsAliasesAfterRename()
testResolveByFullName()
testResolveAmbiguousForSameNameAcrossRealms()
testResolveUnknown()
testFindByFullName()
testLegacyScoreKeysIncludeAliases()
testNormalizeIdentityDropsLegacyEntries()
testGuidFromPid()
testForgetRemovesNameIndex()
testPruneKeepsTableBounded()

-- 名单查询：只认精确身份。
--
-- 旧语义「只填角色名就跨 realm 通配」已取消：同名不同服是不同的人，
-- 通配会拦错人。现在名单有两种条目：
--   - GUID 键：认的是身份，改名也不受影响；
--   - 名字键（name: 前缀）：同名同服才算命中。
local H = require("tests.harness")
local Blacklist = H.loadModule("Core/Blacklist.lua")

local GUID_A = "Player-1234-0000AAAA"
local GUID_B = "Player-1234-0000BBBB"

local function testGuidKeyMatchesOnlyThatPlayer()
    local b = Blacklist.New({ [GUID_A] = { name = "张三", fullName = "张三-甲", guid = GUID_A } })
    H.assertTrue(b:Contains(GUID_A), "GUID 键应命中本人")
    H.assertFalse(b:Contains(GUID_B), "GUID 键不应命中别人")
end

local function testNameKeyDoesNotCrossRealm()
    -- 名字键只和「同名同服」匹配：不再跨 realm 通配。
    local b = Blacklist.New({ ["name:张三"] = { name = "张三", fullName = "张三" } })
    H.assertTrue(b:Contains("name:张三"), "名字键应命中同名同服")
    H.assertFalse(b:Contains("name:张三-甲"), "名字键不应命中别的 realm")
    H.assertFalse(b:Contains("name:张三丰"), "前缀不应匹配更长的名字")
end

local function testFallbackKeyMatchesSamePlayer()
    -- 有身份的玩家（GUID 键）与只按名字登记的条目（名字键）指向同一个人时，
    -- 名单要能命中：回退键用于这种「名字 → 身份」的等价匹配。
    -- 回退键必须是「被查询玩家自己的」名字键，不能拿别人的名字键来比。
    local b = Blacklist.New({ ["name:张三-甲"] = { name = "张三", fullName = "张三-甲" } })
    H.assertTrue(b:Contains(GUID_A, "name:张三-甲"), "回退键应命中同一个人")
    H.assertFalse(b:Contains(GUID_B, "name:李四-甲"), "回退键不应命中名字不同的玩家")
end

local function testAddAndRemove()
    local b = Blacklist.New({})
    H.assertTrue(b:Add(GUID_A, "张三", "张三-甲", GUID_A), "首次添加应成功")
    H.assertFalse(b:Add(GUID_A, "张三", "张三-甲", GUID_A), "重复添加应返回 false")
    H.assertTrue(b:Contains(GUID_A), "添加后应命中")
    H.assertTrue(b:Remove(GUID_A), "删除应成功")
    H.assertFalse(b:Contains(GUID_A), "删除后不应命中")
    H.assertFalse(b:Remove(GUID_A), "重复删除应返回 false")
end

local function testListReturnsEntries()
    local b = Blacklist.New({ [GUID_A] = { name = "张三", fullName = "张三-甲", guid = GUID_A } })
    b:Add(GUID_B, "李四", "李四-甲", GUID_B)
    local list = b:List()
    H.assertEqual(#list, 2, "列表应有两项")
    H.assertEqual(list[1].name, "张三", "列表按显示名排序")
    H.assertEqual(list[1].guid, GUID_A, "列表应带 GUID")
    H.assertEqual(list[1].fullName, "张三-甲", "列表应带完整名")
end

local function testKeysAreTrimmedOnConstruction()
    -- 录入时带了首尾空白（复制粘贴常见），查询侧会 trim，存储侧也必须 trim，
    -- 否则条目光鲜地躺在列表里却永远不生效。
    local b = Blacklist.New({ [" " .. GUID_A .. " "] = { name = "张三" } })
    H.assertTrue(b:Contains(GUID_A), "存储侧的键应去掉首尾空白")
end

testGuidKeyMatchesOnlyThatPlayer()
testNameKeyDoesNotCrossRealm()
testFallbackKeyMatchesSamePlayer()
testAddAndRemove()
testListReturnsEntries()
testKeysAreTrimmedOnConstruction()

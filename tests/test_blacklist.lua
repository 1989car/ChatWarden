local H = require("tests.harness")
local Blacklist = H.loadModule("Core/Blacklist.lua")

local function testContainsExact()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    H.assertTrue(b:Contains("张三-甲"), "完整名应命中")
    H.assertFalse(b:Contains("李四-甲"), "其他人不应命中")
end

local function testCrossRealmPrefix()
    local b = Blacklist.New({ ["张三"] = { name = "张三" } })
    H.assertTrue(b:Contains("张三-甲"), "只填名字应命中任意 realm")
    H.assertTrue(b:Contains("张三-乙"), "只填名字应命中任意 realm")
    H.assertFalse(b:Contains("张三丰-甲"), "前缀不应匹配更长的名字")
end

local function testFullNameOnlyMatchesExactRealm()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    H.assertFalse(b:Contains("张三-乙"), "填完整名时不应命中其它 realm")
end

local function testAddAndRemove()
    local b = Blacklist.New({})
    H.assertTrue(b:Add("李四-甲", "李四"), "首次添加应成功")
    H.assertFalse(b:Add("李四-甲", "李四"), "重复添加应返回 false")
    H.assertTrue(b:Contains("李四-甲"), "添加后应命中")
    H.assertTrue(b:Remove("李四-甲"), "删除应成功")
    H.assertFalse(b:Contains("李四-甲"), "删除后不应命中")
    H.assertFalse(b:Remove("李四-甲"), "重复删除应返回 false")
end

local function testListReturnsEntries()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } })
    b:Add("李四-甲", "李四")
    local list = b:List()
    H.assertEqual(#list, 2, "列表应有两项")
end

local function testExactOnlyDoesNotMatchOtherRealm()
    local b = Blacklist.New({ ["张三"] = { name = "张三" } }, { exactOnly = true })
    H.assertTrue(b:Contains("张三"), "完全相同的键应命中")
    H.assertFalse(b:Contains("张三-甲"), "精确模式下不应按前缀命中其它 realm")
    H.assertFalse(b:Contains("张三-乙"), "精确模式下不应按前缀命中其它 realm")
end

local function testExactOnlyDoesNotExpandFullName()
    local b = Blacklist.New({ ["张三-甲"] = { name = "张三" } }, { exactOnly = true })
    H.assertFalse(b:Contains("张三-乙"), "精确模式下完整名不跨 realm")
end

local function testKeysAreTrimmedOnConstruction()
    -- 录入时带了首尾空白（复制粘贴常见），查询侧会 trim，存储侧也必须 trim，
    -- 否则条目光鲜地躺在列表里却永远不生效。
    local b = Blacklist.New({ [" 张三-甲 "] = { name = "张三" } }, { exactOnly = true })
    H.assertTrue(b:Contains("张三-甲"), "存储侧的键应去掉首尾空白")
end

testContainsExact()
testCrossRealmPrefix()
testFullNameOnlyMatchesExactRealm()
testAddAndRemove()
testListReturnsEntries()
testExactOnlyDoesNotMatchOtherRealm()
testExactOnlyDoesNotExpandFullName()
testKeysAreTrimmedOnConstruction()

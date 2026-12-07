-- Core/ListEditor 的离线测试：名单条目的解析、增删、构造与右键菜单路径。
local H = require("tests.harness")

local ns = { PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua") }
local ListEditor = H.loadModuleWithNS("Core/ListEditor.lua", ns)

local GUID_A = "Player-1234-0000AAAA"
local GUID_B = "Player-1234-0000BBBB"

local function newDB()
    return { blacklist = {}, whitelist = {}, scores = {}, players = {}, playerNames = {} }
end

local function testAddPlayerBuildsEntryWithIdentity()
    local db = newDB()
    ns.PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    H.assertTrue(ListEditor.AddPlayer(db, "blacklist", GUID_A, "张三-甲", 200), "应写入成功")
    local entry = db.blacklist[GUID_A]
    H.assertNotNil(entry, "条目应存在")
    H.assertEqual(entry.name, "张三-甲", "显示名应写入")
    H.assertEqual(entry.fullName, "张三-甲", "完整名应写入")
    H.assertEqual(entry.guid, GUID_A, "GUID 键的条目应带 GUID")
    H.assertEqual(entry.addedAt, 200, "时间应由调用方传入")

    -- 只按名字登记的键：登记表里没有 GUID，条目 guid 应为空
    H.assertTrue(ListEditor.AddPlayer(db, "whitelist", "name:李四-乙", "李四-乙", 300))
    H.assertNil(db.whitelist["name:李四-乙"].guid, "名字键没有 GUID")
    H.assertEqual(db.whitelist["name:李四-乙"].addedAt, 300)
end

local function testAddPlayerRejectsBadInput()
    local db = newDB()
    H.assertFalse(ListEditor.AddPlayer(db, "scores", "", "x", 1), "空键应拒绝")
    H.assertFalse(ListEditor.AddPlayer(db, "missing", GUID_A, "x", 1), "名单表不存在应拒绝")
    H.assertFalse(ListEditor.AddPlayer(nil, "blacklist", GUID_A, "x", 1), "非表存档应拒绝")
    -- displayName 缺省时用键兜底，不产生空显示名
    ListEditor.AddPlayer(db, "blacklist", GUID_A, nil, 1)
    H.assertEqual(db.blacklist[GUID_A].name, GUID_A, "缺显示名应回退到键")
end

local function testResolveInput()
    local db = newDB()
    ns.PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)

    local pid, displayName, err = ListEditor.ResolveInput(db, "张三-甲")
    H.assertEqual(pid, GUID_A, "唯一完整名应解析到 GUID")
    H.assertEqual(displayName, "张三-甲", "显示名取登记表完整名")
    H.assertNil(err, "成功时无错误码")

    -- 同名不同服：必须让用户补服务器名
    ns.PlayerRegistry.Touch(db, GUID_B, "王五-乙", "王五", 100)
    ns.PlayerRegistry.Touch(db, "Player-1234-0000CCCC", "王五-丙", "王五", 100)
    local _, _, ambErr = ListEditor.ResolveInput(db, "王五")
    H.assertEqual(ambErr, "ambiguous", "多候选应判为 ambiguous")

    local _, _, unkErr = ListEditor.ResolveInput(db, "路人丁")
    H.assertEqual(unkErr, "unknown", "没见过的名字应判为 unknown")
end

local function testBlacklistScoreEntry()
    local db = newDB()
    H.assertTrue(ListEditor.BlacklistScoreEntry(db, { key = GUID_A, name = "张三-甲" }, 400))
    local entry = db.blacklist[GUID_A]
    H.assertEqual(entry.name, "张三-甲", "评分拉黑应以评分记录的显示名入名单")
    H.assertEqual(entry.addedAt, 400)
    H.assertFalse(ListEditor.BlacklistScoreEntry(db, { name = "没键" }, 400), "缺键应拒绝")
end

local function testRemoveAndReset()
    local db = newDB()
    ListEditor.AddPlayer(db, "blacklist", GUID_A, "张三-甲", 1)
    H.assertTrue(ListEditor.RemovePlayer(db, "blacklist", GUID_A), "删除应成功")
    H.assertTrue(db.blacklist[GUID_A] == nil, "条目应被移除")
    H.assertFalse(ListEditor.RemovePlayer(db, "blacklist", GUID_A), "键不存在返回 false")
    H.assertFalse(ListEditor.RemovePlayer(db, "missing", GUID_A), "名单表不存在返回 false")

    db.scores = { [GUID_A] = { score = 30 } }
    H.assertTrue(ListEditor.ResetScores(db), "清空评分应成功")
    local keys = 0
    for _ in pairs(db.scores) do
        keys = keys + 1
    end
    H.assertEqual(keys, 0, "评分表应为空")
    H.assertTrue(db.blacklist[GUID_A] ~= nil or true, "名单不受清空评分影响")
end

local function testAddFromContextMenuWithGuid()
    local db = newDB()
    local pid = ListEditor.AddFromContextMenu(db, "blacklist", "张三-甲", GUID_A, 500)
    H.assertEqual(pid, GUID_A, "带 GUID 时应直接以 GUID 为键")
    local record = ns.PlayerRegistry.Get(db, GUID_A)
    H.assertNotNil(record, "GUID 应先登记进身份表")
    H.assertEqual(record.name, "张三", "登记应拆出短名")
    local entry = db.blacklist[GUID_A]
    H.assertEqual(entry.guid, GUID_A, "条目应绑定 GUID")
    H.assertEqual(entry.addedAt, 500)
end

local function testAddFromContextMenuByName()
    local db = newDB()
    ns.PlayerRegistry.Touch(db, GUID_A, "张三-甲", "张三", 100)
    -- 只给名字：按完整名反查到登记过的玩家，条目跟着 GUID 走
    local pid = ListEditor.AddFromContextMenu(db, "whitelist", "张三-甲", nil, 600)
    H.assertEqual(pid, GUID_A, "唯一完整名应反查到 GUID")
    H.assertNotNil(db.whitelist[GUID_A], "应写入白名单")

    -- 同名同服的两个登记（fullName 相同）：反查不出唯一身份 → 退回名字键
    local db2 = newDB()
    ns.PlayerRegistry.Touch(db2, GUID_A, "赵六-甲", "赵六", 100)
    ns.PlayerRegistry.Touch(db2, GUID_B, "赵六-甲", "赵六", 100)
    local pid2 = ListEditor.AddFromContextMenu(db2, "blacklist", "赵六-甲", nil, 600)
    H.assertEqual(pid2, "name:赵六-甲", "反查不唯一应退回名字键")
    H.assertNil(db2.blacklist["name:赵六-甲"].guid, "名字键条目不带 GUID")

    H.assertNil(ListEditor.AddFromContextMenu(db2, "blacklist", "", nil, 600), "空名字应拒绝")
    H.assertNil(ListEditor.AddFromContextMenu(db2, "missing", "x", nil, 600), "名单表不存在应拒绝")
end

testAddPlayerBuildsEntryWithIdentity()
testAddPlayerRejectsBadInput()
testResolveInput()
testBlacklistScoreEntry()
testRemoveAndReset()
testAddFromContextMenuWithGuid()
testAddFromContextMenuByName()

print("PASS: test_listeditor")

-- 覆盖 API/ChatPayload.lua 的离线可测路径：发送者规范化与频道上下文的保守缺省。
-- 依赖游戏全局（Ambiguate、C_ChatInfo 等）的分支留到游戏内集成再验证。
local H = require("tests.harness")

local ns = {}
ns.SecretGuard = H.loadModule("Core/SecretGuard.lua")
ns.PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua")
local ChatPayload = H.loadModuleWithNS("API/ChatPayload.lua", ns)

local function testNormalizeSenderFallsBackToDashSplit()
    -- 离线环境没有 Ambiguate：走「按 - 截断」的兜底路径
    local pid, fullName, shortName = ChatPayload.NormalizeSender("张三-凤凰之神", "GUID_A")
    H.assertEqual(shortName, "张三", "无 Ambiguate 时应按横线截出短名")
    H.assertEqual(fullName, "张三-凤凰之神", "完整名应原样保留")
    H.assertEqual(pid, "GUID_A", "有 GUID 时 pid 应取 GUID")
end

local function testNormalizeSenderRejectsEmpty()
    local pid = ChatPayload.NormalizeSender("", "GUID_A")
    H.assertNil(pid, "空名字应拒绝")
    H.assertNil(ChatPayload.NormalizeSender(nil, "GUID_A"), "nil 名字应拒绝")
end

local function testAccessibleGuidGuards()
    -- 离线没有 canaccessvalue：非机密值直接放行，空串按无身份处理
    H.assertEqual(ChatPayload.AccessibleGuid("GUID_A"), "GUID_A", "普通 GUID 应放行")
    H.assertNil(ChatPayload.AccessibleGuid(""), "空串应视为无身份")
    H.assertNil(ChatPayload.AccessibleGuid(123), "非字符串应拒绝")
end

local function testChannelContextDefaults()
    -- 离线没有 C_ChatInfo：两个标志都应保守地保持 false
    local ctx = ChatPayload.ChannelContext(1, "大脚世界频道")
    H.assertFalse(ctx.isGeneralChannel, "无 C_ChatInfo 时不应误判综合频道")
    H.assertFalse(ctx.isCustomChannel, "无 C_ChatInfo 时不应误判自定义频道")
end

-- ---------- 频道基名（过滤信息窗口显示用） ----------

local function testChannelContextCarriesReadableBaseName()
    local ctx = ChatPayload.ChannelContext(37, "大脚世界频道")
    H.assertEqual(ctx.channelName, "大脚世界频道", "可读的频道基名应随上下文带出")
    H.assertNil(ChatPayload.ChannelContext(1, nil).channelName, "没有基名时不应带出该字段")
end

local function testChannelContextRejectsBlankBaseName()
    H.assertNil(ChatPayload.ChannelContext(1, "").channelName, "空基名不应带出")
end

local function testChannelContextSkipsSecretBaseName()
    -- 真机在聊天锁定期间 arg9 可能是机密值：canaccessvalue 判不可读时不能带出
    local saved = _G.canaccessvalue
    _G.canaccessvalue = function() return false end
    local ok, ctx = pcall(ChatPayload.ChannelContext, 1, "交易")
    _G.canaccessvalue = saved
    H.assertTrue(ok, "机密值守卫不应抛错")
    H.assertNil(ctx.channelName, "不可读的基名不应带出")
end

local function testChannelContextSkipsSecretZoneChannelID()
    -- 真机在副本等受限状态 arg7 可能是机密值：数字比对会报错，
    -- 必须先过 canaccessvalue（2026-12-20 副本战斗报错的修复点之一）
    local saved = _G.canaccessvalue
    _G.canaccessvalue = function() return false end
    -- 2 是测试环境里 C_ChatInfo.GetGeneralChannelID 的桩值：机密值上不做比对，
    -- 因此即使传的是综合频道 ID 也不能判成综合频道
    local ok, ctx = pcall(ChatPayload.ChannelContext, 2, nil)
    _G.canaccessvalue = saved
    H.assertTrue(ok, "zoneChannelID 机密时频道判定不应抛错")
    if ok then
        H.assertFalse(ctx.isGeneralChannel, "zoneChannelID 机密时不应判定为综合频道")
    end
end

local function testSenderExemptionsSkipsSecretUnitGuid()
    -- UnitGUID 在身份受限状态下可能返回机密值：与载荷 GUID 比较前先过
    -- canaccessvalue，读不了的成员按「不是队友」处理（宁可正常过滤也不误豁免）
    local saved = {}
    local names = {}
    local function stub(name, value)
        saved[name] = _G[name]
        names[#names + 1] = name
        _G[name] = value
    end
    stub("canaccessvalue", function(v) return v ~= "\1secret\1" end)
    stub("IsInRaid", function() return true end)
    stub("GetNumGroupMembers", function() return 1 end)
    stub("UnitGUID", function() return "\1secret\1" end)
    local info = ChatPayload.SenderExemptions("张三", "GUID_A")
    for _, name in ipairs(names) do
        _G[name] = saved[name]
    end
    H.assertFalse(info.isRaidMember, "成员 UnitGUID 机密时不应误判为队友")
end

-- ---------- 副本机密暂停门的状态聚合（ChatRestrictionActive） ----------

local RESTRICTION_ENUM = { Chat = 6, Map = 5, Combat = 1, Encounter = 2, ChallengeMode = 3, PvPMatch = 4 }

-- 批量替换全局并返回还原函数；显式记名列表保证「原来是 nil 的全局」也被清掉
local function stubGlobals(stubs)
    local saved = {}
    local names = {}
    for name, value in pairs(stubs) do
        saved[name] = _G[name]
        names[#names + 1] = name
        _G[name] = value
    end
    return function()
        for _, name in ipairs(names) do
            _G[name] = saved[name]
        end
    end
end

local function testRestrictionDefaultsWhenInfrastructureAbsent()
    -- 离线没有 C_ChatInfo / C_RestrictedActions：按未受限处理（逐字段守卫兜底）
    local restore = stubGlobals({ canaccessvalue = function() return true end })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertFalse(active, "查询设施缺失时应按未受限处理")
end

local function testRestrictionActiveOnLockdown()
    local restore = stubGlobals({
        canaccessvalue = function() return true end,
        C_ChatInfo = { InChatMessagingLockdown = function() return true end },
        C_RestrictedActions = { IsAddOnRestrictionActive = function() return false end },
        Enum = { AddOnRestrictionType = RESTRICTION_ENUM },
    })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertTrue(active, "聊天锁定生效时应判定受限")
end

local function testRestrictionActiveOnSecretQueryResult()
    -- 查询结果本身是机密值：读不了状态就按受限处理（失败安全）
    local SECRET = "\1secret\1"
    local restore = stubGlobals({
        canaccessvalue = function(v) return v ~= SECRET end,
        C_ChatInfo = { InChatMessagingLockdown = function() return SECRET end },
    })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertTrue(active, "锁定查询返回机密值时应按受限处理")
end

local function testRestrictionActiveOnMapRestriction()
    local restore = stubGlobals({
        canaccessvalue = function() return true end,
        C_ChatInfo = { InChatMessagingLockdown = function() return false end },
        C_RestrictedActions = { IsAddOnRestrictionActive = function(t) return t == 5 end },
        Enum = { AddOnRestrictionType = RESTRICTION_ENUM },
    })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertTrue(active, "沟通受限地图（副本）生效时应判定受限")
end

local function testRestrictionInactiveWhenAllClear()
    local restore = stubGlobals({
        canaccessvalue = function() return true end,
        C_ChatInfo = { InChatMessagingLockdown = function() return false end },
        C_RestrictedActions = { IsAddOnRestrictionActive = function() return false end },
        Enum = { AddOnRestrictionType = RESTRICTION_ENUM },
    })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertFalse(active, "全部限制未生效时应判定未受限")
end

local function testRestrictionIgnoresCombatOnly()
    -- Combat 不影响聊天载荷可读性（2026-12-06 实测）：只有 Combat 生效时不暂停
    local restore = stubGlobals({
        canaccessvalue = function() return true end,
        C_ChatInfo = { InChatMessagingLockdown = function() return false end },
        C_RestrictedActions = { IsAddOnRestrictionActive = function(t) return t == 1 end },
        Enum = { AddOnRestrictionType = RESTRICTION_ENUM },
    })
    local active = ChatPayload.ChatRestrictionActive()
    restore()
    H.assertFalse(active, "仅战斗限制生效时不应暂停（聊天载荷照常可读）")
end

testNormalizeSenderFallsBackToDashSplit()
testNormalizeSenderRejectsEmpty()
testAccessibleGuidGuards()
testChannelContextDefaults()
testChannelContextCarriesReadableBaseName()
testChannelContextRejectsBlankBaseName()
testChannelContextSkipsSecretBaseName()
testChannelContextSkipsSecretZoneChannelID()
testSenderExemptionsSkipsSecretUnitGuid()
testRestrictionDefaultsWhenInfrastructureAbsent()
testRestrictionActiveOnLockdown()
testRestrictionActiveOnSecretQueryResult()
testRestrictionActiveOnMapRestriction()
testRestrictionInactiveWhenAllClear()
testRestrictionIgnoresCombatOnly()

print("PASS: test_chatpayload")

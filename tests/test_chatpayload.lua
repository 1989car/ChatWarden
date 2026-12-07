-- 覆盖 API/ChatPayload.lua 的离线可测路径：发送者规范化与频道上下文的保守缺省。
-- 依赖游戏全局（Ambiguate、C_ChatInfo 等）的分支留到游戏内集成再验证。
local H = require("tests.harness")

local ns = {}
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

testNormalizeSenderFallsBackToDashSplit()
testNormalizeSenderRejectsEmpty()
testAccessibleGuidGuards()
testChannelContextDefaults()
testChannelContextCarriesReadableBaseName()
testChannelContextRejectsBlankBaseName()
testChannelContextSkipsSecretBaseName()

print("PASS: test_chatpayload")

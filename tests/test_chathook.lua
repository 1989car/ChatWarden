-- 只覆盖 API/ChatHook.lua 里的纯逻辑部分（DedupeKey）。
-- 过滤回调本体依赖游戏 API（Ambiguate、C_FriendList 等），留到游戏内集成都验证。
local H = require("tests.harness")
local ChatHook = H.loadModule("API/ChatHook.lua")

local function testDedupeKeyPrefersLineID()
    H.assertEqual(ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 12345, 1000),
        "CHAT_MSG_CHANNEL:12345:", "有 lineID 时用 lineID 作去重键，频道身份缺省为空")
end

local function testDedupeKeyIncludesChannel()
    H.assertEqual(ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 12345, 1000, "交易"),
        "CHAT_MSG_CHANNEL:12345:交易", "去重键应带上频道身份")
end

local function testDedupeKeyDiffersByChannel()
    local general = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 7, 1000, "综合")
    local custom = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 7, 1000, "组队")
    H.assertTrue(general ~= custom, "同 lineID 但不同频道应产生不同键")
end

local function testDedupeKeyFallsBack()
    local key = ChatHook.DedupeKey("CHAT_MSG_SAY", "张三", "你好", nil, 1000)
    H.assertNotNil(key, "无 lineID 时应有回退键")
    H.assertContains(key, "张三", "回退键应包含发送者")
    H.assertContains(key, "你好", "回退键应包含文本")
end

local function testDedupeKeyDiffersByLineID()
    local a = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 1, 1000)
    local b = ChatHook.DedupeKey("CHAT_MSG_CHANNEL", "张三", "你好", 2, 1000)
    H.assertTrue(a ~= b, "不同 lineID 应产生不同键")
end

testDedupeKeyPrefersLineID()
testDedupeKeyIncludesChannel()
testDedupeKeyDiffersByChannel()
testDedupeKeyFallsBack()
testDedupeKeyDiffersByLineID()

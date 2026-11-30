local H = require("tests.harness")
local Policy = H.loadModule("Core/Policy.lua")

local function settingsWith(overrides)
    local s = {
        channels = {
            general = true, zone = true, custom = true,
            say = true, yell = true, whisper = true,
        },
        exemptFriends = true,
    }
    for k, v in pairs(overrides or {}) do
        s[k] = v
    end
    return s
end

local function testClassifyPrivateEvents()
    H.assertEqual(Policy.Classify("CHAT_MSG_GUILD", {}), Policy.CHANNEL_KINDS.private, "公会归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_PARTY", {}), Policy.CHANNEL_KINDS.private, "小队归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_RAID", {}), Policy.CHANNEL_KINDS.private, "团队归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_INSTANCE_CHAT", {}), Policy.CHANNEL_KINDS.private, "副本归私密")
    H.assertEqual(Policy.Classify("CHAT_MSG_OFFICER", {}), Policy.CHANNEL_KINDS.private, "官员归私密")
end

local function testClassifySayYellWhisper()
    H.assertEqual(Policy.Classify("CHAT_MSG_SAY", {}), Policy.CHANNEL_KINDS.say, "说")
    H.assertEqual(Policy.Classify("CHAT_MSG_YELL", {}), Policy.CHANNEL_KINDS.yell, "喊")
    H.assertEqual(Policy.Classify("CHAT_MSG_WHISPER", {}), Policy.CHANNEL_KINDS.whisper, "密语")
    H.assertEqual(Policy.Classify("CHAT_MSG_BN_WHISPER", {}), Policy.CHANNEL_KINDS.whisper, "战网密语归入密语")
end

local function testClassifyChannelVariants()
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isGeneralChannel = true }), Policy.CHANNEL_KINDS.general, "综合频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isGeneralChannel = false }), Policy.CHANNEL_KINDS.zone, "其它区域频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_CHANNEL", { isCustomChannel = true }), Policy.CHANNEL_KINDS.custom, "自定义频道")
    H.assertEqual(Policy.Classify("CHAT_MSG_COMMUNITIES_CHANNEL", {}), Policy.CHANNEL_KINDS.private, "社区频道归私密")
end

local function testPrivateAlwaysExempt()
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.private, settingsWith(), {}), "私密频道默认豁免")
end

local function testChannelSwitchDisables()
    local s = settingsWith()
    s.channels.say = false
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.say, s, {}), "关闭「说」后不检查")
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.yell, s, {}), "关闭「说」不影响「喊」")
end

local function testWhisperExemptsFriends()
    local sender = { isFriend = true }
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), sender), "好友密语应豁免")
    local stranger = { isFriend = false, isGuildMember = false, isPartyMember = false, isRaidMember = false }
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), stranger), "陌生人密语应检查")
end

local function testGuildPartyRaidExempt()
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isGuildMember = true }), "公会成员密语豁免")
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isPartyMember = true }), "队友密语豁免")
    H.assertFalse(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, settingsWith(), { isRaidMember = true }), "团队友密语豁免")
end

local function testExemptSwitchOff()
    local s = settingsWith({ exemptFriends = false })
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.whisper, s, { isFriend = true }), "关闭豁免后好友密语也被检查")
end

local function testPublicChannelFriendStillInspected()
    -- 好友在公共频道里仍可能被垃圾信息刷屏，因此不豁免
    H.assertTrue(Policy.ShouldInspect(Policy.CHANNEL_KINDS.general, settingsWith(), { isFriend = true }), "公共频道不豁免好友")
end

testClassifyPrivateEvents()
testClassifySayYellWhisper()
testClassifyChannelVariants()
testPrivateAlwaysExempt()
testChannelSwitchDisables()
testWhisperExemptsFriends()
testGuildPartyRaidExempt()
testExemptSwitchOff()
testPublicChannelFriendStillInspected()

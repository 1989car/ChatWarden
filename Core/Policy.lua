-- 频道分类与豁免判定。纯逻辑：输入事件名与已知的频道信息，输出是否需要检查。
-- 豁免语义：私密频道整体豁免；频道开关优先于豁免；「豁免好友与队友」作用于所有
-- 受检频道（公共频道、说、喊、密语），与设置项文案「不参与过滤与计分」一致。
local M = {}

local Policy = M

Policy.CHANNEL_KINDS = {
    general = "general",
    zone = "zone",
    custom = "custom",
    say = "say",
    yell = "yell",
    whisper = "whisper",
    private = "private",
}

-- 可以做「重复文本压缩显示」的频道种类。
-- 密语与私密频道不在其中：队友的话有实际语义，压缩掉会让人误读。
Policy.CONDENSABLE_KINDS = {
    general = true,
    zone = true,
    custom = true,
    say = true,
    yell = true,
}

function Policy.CanCondense(kind)
    return Policy.CONDENSABLE_KINDS[kind] == true
end

local PRIVATE_EVENTS = {
    CHAT_MSG_GUILD = true,
    CHAT_MSG_PARTY = true,
    CHAT_MSG_PARTY_LEADER = true,
    CHAT_MSG_RAID = true,
    CHAT_MSG_RAID_LEADER = true,
    CHAT_MSG_INSTANCE_CHAT = true,
    CHAT_MSG_INSTANCE_CHAT_LEADER = true,
    CHAT_MSG_OFFICER = true,
    CHAT_MSG_COMMUNITIES_CHANNEL = true,
}

function Policy.Classify(event, context)
    if event == "CHAT_MSG_SAY" then
        return Policy.CHANNEL_KINDS.say
    elseif event == "CHAT_MSG_YELL" then
        return Policy.CHANNEL_KINDS.yell
    elseif event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_BN_WHISPER" then
        return Policy.CHANNEL_KINDS.whisper
    elseif event == "CHAT_MSG_CHANNEL" then
        context = context or {}
        if context.isCustomChannel then
            return Policy.CHANNEL_KINDS.custom
        elseif context.isGeneralChannel then
            return Policy.CHANNEL_KINDS.general
        end
        return Policy.CHANNEL_KINDS.zone
    elseif PRIVATE_EVENTS[event] then
        return Policy.CHANNEL_KINDS.private
    end
    return Policy.CHANNEL_KINDS.private
end

-- 是否需要检查这条消息。判定顺序：
-- 1. 私密频道（公会、小队、团队、实例、官员、社区）整体豁免；
-- 2. 频道开关关闭即不检查，优先级高于豁免；
-- 3. 开了「豁免好友与队友」时，好友、公会成员、队伍与团队成员在所有受检频道都不检查。
function Policy.ShouldInspect(kind, settings, senderInfo)
    if kind == Policy.CHANNEL_KINDS.private then
        return false
    end

    settings = settings or {}
    local channels = settings.channels or {}
    if channels[kind] == false then
        return false
    end

    -- 豁免作用于所有受检频道，不限于密语：公共频道里的好友同样豁免。
    if settings.exemptFriends ~= false then
        senderInfo = senderInfo or {}
        if senderInfo.isFriend or senderInfo.isGuildMember
            or senderInfo.isPartyMember or senderInfo.isRaidMember then
            return false
        end
    end

    return true
end

local _, addonNS = ...
if addonNS then
    addonNS.Policy = M
end

return M

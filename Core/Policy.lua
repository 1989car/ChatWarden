-- 频道分类与豁免判定。纯逻辑：输入事件名与已知的频道信息，输出是否需要检查。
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

function Policy.ShouldInspect(kind, settings, senderInfo)
    if kind == Policy.CHANNEL_KINDS.private then
        return false
    end

    settings = settings or {}
    local channels = settings.channels or {}
    if channels[kind] == false then
        return false
    end

    if kind == Policy.CHANNEL_KINDS.whisper then
        local exempt = settings.exemptFriends
        if exempt == false then
            return true
        end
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

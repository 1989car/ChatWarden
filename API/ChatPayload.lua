-- WoW 聊天载荷适配：把聊天事件参数（arg1..arg14）翻译成插件内部概念。
--
-- 这是 ChatHook 里所有「触碰游戏 API / 载荷机密值」的代码的归属地：
-- 机密值保护、发送者规范化、豁免查询、频道判定。过滤管线本身
-- （去重、判定、通知）留在 API/ChatHook.lua，不接触这些全局。
--
-- 双环境文件：游戏里由 .toc 加载（... 是插件私有表），
-- 离线测试由 loadModuleWithNS 加载。全局函数（canaccessvalue、
-- C_ChatInfo 等）取不到时都走保守路径。
local _, ns = ...
ns = ns or {}

ns.ChatPayload = ns.ChatPayload or {}

local ChatPayload = ns.ChatPayload

-- 载荷里的 GUID 在聊天锁定期间可能是机密值，对它做任何字符串操作都可能报错。
-- 先确认可访问再用；取不到就按「没有身份」处理，退回名字键。
function ChatPayload.AccessibleGuid(guid)
    if type(guid) ~= "string" then
        return nil
    end
    if canaccessvalue and not canaccessvalue(guid) then
        return nil
    end
    if guid == "" then
        return nil
    end
    return guid
end

-- 读取并规范化发送者信息。
-- 载荷 arg2 是带 realm 的完整名，arg12 是发送者 GUID。
-- 返回三个值：玩家唯一键（pid）、完整名（显示用，跨服玩家带 realm 后缀）、短名（去掉 realm）。
-- 内部一律用 pid 做键，前台一律用完整名显示——这样同名不同服的玩家在列表里分得开。
function ChatPayload.NormalizeSender(rawName, guid)
    if type(rawName) ~= "string" or rawName == "" then
        return nil, nil, nil
    end
    local shortName = rawName
    if Ambiguate then
        shortName = Ambiguate(rawName, "none")
    else
        local dash = string.find(shortName, "-", 1, true)
        if dash then
            shortName = string.sub(shortName, 1, dash - 1)
        end
    end
    local pid = ns.PlayerRegistry and ns.PlayerRegistry.PlayerId(ChatPayload.AccessibleGuid(guid), rawName) or nil
    if not pid then
        return nil, nil, nil
    end
    return pid, rawName, shortName
end

-- 队伍 / 团队成员判定。UnitInParty / UnitInRaid 接受的是 unitToken（"party1"、"raid3"），
-- 传玩家名恒为 false，因此只能用载荷里的 GUID 逐个比对。
-- UnitGUID 在身份受限状态下可能返回机密值，与载荷 GUID 比较前先过 canaccessvalue，
-- 读不了的成员按「不是队友」处理（宁可正常过滤也不误豁免）。
local function isGroupMemberByGUID(guid)
    if type(guid) ~= "string" or guid == "" or not canaccessvalue(guid) then
        return false
    end
    if IsInRaid and IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local unitGuid = UnitGUID("raid"..i)
            if unitGuid ~= nil and (not canaccessvalue or canaccessvalue(unitGuid))
                and unitGuid == guid then
                return true
            end
        end
    elseif IsInGroup and IsInGroup() then
        for i = 1, GetNumGroupMembers() do
            local unitGuid = UnitGUID("party"..i)
            if unitGuid ~= nil and (not canaccessvalue or canaccessvalue(unitGuid))
                and unitGuid == guid then
                return true
            end
        end
    end
    return false
end

-- 判断发送者是否属于豁免对象。
-- 好友判定用 pcall 兜住「社交系统未加载」的情况；队伍与团队统一算「队友」。
function ChatPayload.SenderExemptions(shortName, guid)
    local info = { isFriend = false, isGuildMember = false, isPartyMember = false, isRaidMember = false }
    local inGroup = isGroupMemberByGUID(guid)
    info.isPartyMember = inGroup
    info.isRaidMember = inGroup
    if not shortName then
        return info
    end
    if C_FriendList and C_FriendList.IsFriend and guid then
        local ok, result = pcall(C_FriendList.IsFriend, guid)
        info.isFriend = (ok and result) and true or false
    end
    if C_GuildInfo and C_GuildInfo.MemberExistsByName then
        local ok, result = pcall(C_GuildInfo.MemberExistsByName, shortName)
        info.isGuildMember = (ok and result) and true or false
    end
    return info
end

-- 频道上下文：由 zoneChannelID 与 GetChannelInfoFromIdentifier 判定。
-- 副本等沟通受限地图上 zoneChannelID 与频道基名都可能单独是机密值：
-- 数字比对、字符串比较都会报错，先过 canaccessvalue，不可读的按缺失处理。
function ChatPayload.ChannelContext(zoneChannelID, channelBaseName)
    local context = { isGeneralChannel = false, isCustomChannel = false }
    -- 频道基名（综合、交易、自定义频道名……）可读时随上下文带出，过滤信息窗口的
    -- 频道位用它代替「其它区域频道」这类种类名。机密值上不能读内容，与
    -- AccessibleGuid 同一套守卫顺序：先 type 再 canaccessvalue，通过后才比对空串。
    if type(channelBaseName) == "string"
            and (not canaccessvalue or canaccessvalue(channelBaseName))
            and channelBaseName ~= "" then
        context.channelName = channelBaseName
    end
    if type(zoneChannelID) == "number"
            and (not canaccessvalue or canaccessvalue(zoneChannelID))
            and zoneChannelID > 0 and C_ChatInfo then
        local generalID = C_ChatInfo.GetGeneralChannelID()
        if generalID and zoneChannelID == generalID then
            context.isGeneralChannel = true
            return context
        end
    end
    -- 自定义频道判定只对可读基名发起：机密值既不能做比较，也不能传给
    -- GetChannelInfoFromIdentifier（文档 SecretArguments: AllowedWhenUntainted，
    -- 插件这类被污染调用方传机密值会被拒）。context.channelName 在上方已确认
    -- 可读且非空，直接复用，不再碰原始参数。返回的 info 表在受限状态下
    -- 也可能是机密表，索引前先过 canaccesstable，读不了按未知频道处理。
    if context.channelName and C_ChatInfo then
        local info = C_ChatInfo.GetChannelInfoFromIdentifier(context.channelName)
        if type(info) == "table"
                and (not canaccesstable or canaccesstable(info))
                and info.channelType == Enum.PermanentChatChannelType.Custom then
            context.isCustomChannel = true
        end
    end
    return context
end

-- 会导致聊天载荷变机密值的限制类型（Enum.AddOnRestrictionType 的成员名）。
-- 聊天锁定（Chat）与沟通受限地图（Map，副本/团队本）之外，首领战（Encounter）、
-- 挑战模式（ChallengeMode）、PvP 对局（PvPMatch）生效期间载荷同样机密
-- （事件文档 SecretInChatMessagingLockdown 的触发条件）。Combat 不影响聊天
-- 载荷可读性（2026-12-06 实测），不参与判定。
local CHAT_RESTRICTION_TYPES = { "Chat", "Map", "Encounter", "ChallengeMode", "PvPMatch" }

-- 聊天处理是否应暂停：任一相关限制生效即为 true。
-- 查询结果不可读（机密值）按「受限」处理——读不了状态就别处理消息；
-- 查询设施缺失（离线测试 / 旧客户端）按「未受限」处理，交给逐字段守卫兜底。
-- 返回值恒为 boolean，不抛错（内部查询全部 pcall）。
function ChatPayload.ChatRestrictionActive()
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
        local ok, value = pcall(C_ChatInfo.InChatMessagingLockdown)
        if not ok then
            return true
        end
        if not canaccessvalue or not canaccessvalue(value) then
            return true
        end
        if value then
            return true
        end
    end
    if not (C_RestrictedActions and C_RestrictedActions.IsAddOnRestrictionActive) then
        return false
    end
    local types = Enum and Enum.AddOnRestrictionType
    if not types then
        return false
    end
    for i = 1, #CHAT_RESTRICTION_TYPES do
        local restrictionType = types[CHAT_RESTRICTION_TYPES[i]]
        if restrictionType ~= nil then
            local ok, value = pcall(C_RestrictedActions.IsAddOnRestrictionActive, restrictionType)
            if not ok then
                return true
            end
            if not canaccessvalue or not canaccessvalue(value) then
                return true
            end
            if value then
                return true
            end
        end
    end
    return false
end

return ChatPayload

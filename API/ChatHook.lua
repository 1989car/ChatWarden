-- 聊天过滤器接入：注册过滤器、提取字段、去重、调用 Core 层判定。
--
-- 双环境文件：在游戏里由 .toc 加载，此时 ... 是插件私有表；
-- 在离线测试里由 loadfile 加载，此时 ... 为 nil。
-- 因此这里同时兼容两种情况，并在末尾 return 模块表供测试取用。
local _, ns = ...
ns = ns or {}

ns.ChatHook = ns.ChatHook or {}

local ChatHook = ns.ChatHook

-- 需要注册过滤器的聊天事件
-- 队长频道是独立事件（不是 CHAT_MSG_PARTY 的重复触发），黑名单要对所有频道生效，
-- 因此必须一并注册。它们由 Policy 归入私密类。
local FILTER_EVENTS = {
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_GUILD",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID",
    "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_INSTANCE_CHAT",
    "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_OFFICER",
    "CHAT_MSG_COMMUNITIES_CHANNEL",
}

local registered = false
local seenKeys = {}
local seenOrder = {}
local seenHead = 1
local SEEN_LIMIT = 200

-- 频道键的上一份结果：连续消息通常来自同一个事件和频道，记住即可。
local lastChannelEvent = nil
local lastChannelName = nil
local lastChannelKey = nil

-- 当前时间戳。抽成函数便于测试替换。
-- 用 epoch 秒而不是 GetTime()：updated、recentTexts.last、recentTimes 都会写进
-- SavedVariables，GetTime() 在客户端重启后归零，会让跨会话的比较全部失真。
-- 代价是 1 秒粒度，对 10 秒与 15 秒的窗口足够。
function ChatHook.Now()
    return time()
end

-- 行为计时用的单调时钟。GetTime() 是客户端启动以来的秒数，
-- 不会被系统时间回拨影响；取不到时退回 time()。
function ChatHook.BehaviorNow()
    if type(GetTime) == "function" then
        return GetTime()
    end
    return time()
end

-- 去重键：同一 lineID 代表同一条消息实例。
-- 同一条 lineID 在不同频道（channelBaseName）下是不同的消息，因此把频道身份也拼进键里，
-- 否则综合频道与某个自定义频道里的同号消息会被误判成重复。
-- 这里用字符串拼接而不是 string.format：热路径上每条消息都要拼一次，
-- format 的参数解析比拼接慢一个量级。
function ChatHook.DedupeKey(event, sender, text, lineID, now, channelBaseName)
    if lineID and lineID ~= 0 then
        return tostring(event) .. ":" .. tostring(lineID) .. ":" .. tostring(channelBaseName or "")
    end
    return tostring(event or "") .. ":" .. tostring(sender or "") .. ":" .. tostring(text or "")
        .. ":" .. tostring(math.floor(now or 0))
end

-- 去重记录。seenOrder 是定长环形缓冲：写满后覆盖最旧的一条，
-- 不用 table.remove(seenOrder, 1)——那会把整张表搬一遍，每条消息都是 O(n)。
local function markSeen(key)
    if seenKeys[key] then
        return false
    end
    seenKeys[key] = true
    local evicted = seenOrder[seenHead]
    if evicted ~= nil then
        seenKeys[evicted] = nil
    end
    seenOrder[seenHead] = key
    seenHead = seenHead + 1
    if seenHead > SEEN_LIMIT then
        seenHead = 1
    end
    return true
end

-- 载荷里的 GUID 在聊天锁定期间可能是机密值，对它做任何字符串操作都可能报错。
-- 先确认可访问再用；取不到就按「没有身份」处理，退回名字键。
local function accessibleGuid(guid)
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
local function normalizeSender(rawName, guid)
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
    local pid = ns.PlayerRegistry and ns.PlayerRegistry.PlayerId(accessibleGuid(guid), rawName) or nil
    if not pid then
        return nil, nil, nil
    end
    return pid, rawName, shortName
end

-- 队伍 / 团队成员判定。UnitInParty / UnitInRaid 接受的是 unitToken（"party1"、"raid3"），
-- 传玩家名恒为 false，因此只能用载荷里的 GUID 逐个比对。
local function isGroupMemberByGUID(guid)
    if type(guid) ~= "string" or guid == "" or not canaccessvalue(guid) then
        return false
    end
    if IsInRaid and IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            if UnitGUID("raid"..i) == guid then return true end
        end
    elseif IsInGroup and IsInGroup() then
        for i = 1, GetNumGroupMembers() do
            if UnitGUID("party"..i) == guid then return true end
        end
    end
    return false
end

-- 判断发送者是否属于豁免对象。
-- 好友判定用 pcall 兜住「社交系统未加载」的情况；队伍与团队统一算「队友」。
local function senderExemptions(shortName, guid)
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

-- 频道上下文：由 zoneChannelID 与 GetChannelInfoFromIdentifier 判定
local function channelContext(zoneChannelID, channelBaseName)
    local context = { isGeneralChannel = false, isCustomChannel = false }
    if type(zoneChannelID) == "number" and zoneChannelID > 0 and C_ChatInfo then
        local generalID = C_ChatInfo.GetGeneralChannelID()
        if generalID and zoneChannelID == generalID then
            context.isGeneralChannel = true
            return context
        end
    end
    if type(channelBaseName) == "string" and channelBaseName ~= "" and C_ChatInfo then
        local info = C_ChatInfo.GetChannelInfoFromIdentifier(channelBaseName)
        if info and info.channelType == Enum.PermanentChatChannelType.Custom then
            context.isCustomChannel = true
        end
    end
    return context
end

local function makeDecision(kind, pid, displayName, text, reason, reasonKey, score)
    return {
        blocked = true,
        reason = reason,
        reasonKey = reasonKey,
        senderKey = pid,      -- 玩家唯一键（GUID），评分记录与设置面板用它索引
        sender = displayName, -- 完整名（含 realm），前台显示用
        text = text,
        kind = kind,
        score = score,
    }
end

-- 关键词匹配：命中即拦截，返回首个命中的词名。
-- 词表里只有「拦截」一种动作——评分完全由行为信号决定，关键词不再折算分值。
-- settings.keywordEnabled 控制整个关键词阶段：关掉后既不拦截也不影响其它判定。
--
-- 匹配器按词表版本号缓存：编译一次匹配器（排序 + 逐词预处理）要几十微秒，
-- 每条消息重编一次是纯浪费。词表内容变化时由写入方递增 db.keywordsVersion，
-- 这里发现版本变了就重编。旧存档没有版本号 → 补一个，之后照常走缓存；
-- 词表的写入方（设置面板、存储层归一化）都会递增版本号。
local cachedKeywordFilter = nil
local cachedKeywordVersion = nil

local function keywordFilterFor(db)
    local version = db.keywordsVersion
    if version == nil then
        version = 1
        db.keywordsVersion = 1
    end
    if cachedKeywordFilter == nil or cachedKeywordVersion ~= version then
        cachedKeywordFilter = ns.KeywordFilter.New((db and db.keywords) or {})
        cachedKeywordVersion = version
    end
    return cachedKeywordFilter
end

function ChatHook.EvaluateKeywords(db, settings, text)
    settings = settings or {}
    if not settings.keywordEnabled then
        return nil
    end

    -- Match 只找首个命中；MatchAll(...)[1] 命中的是同一个词
    --（两者都按词名排序后依次找），但 Match 命中即停，不用再扫后面的词。
    return keywordFilterFor(db or {}):Match(text or "")
end

-- 玩家级判定。黑名单优先于一切；白名单只放行被明确记录的人。
-- 两个名单都是「精确身份」语义：GUID 键命中即命中（改名也不影响），
-- 名字键只在同名同服时命中——旧版「只填角色名就跨服通配」的语义已取消。
function ChatHook.ResolvePlayerVerdict(db, pid, fullName)
    db = db or {}
    -- 只按名字登记的条目：同名同服才算命中
    local namePid = ns.PlayerRegistry and ns.PlayerRegistry.NameId(fullName) or nil
    -- 直接查名单原始表，不再为每条消息重建一份快照。
    if ns.Blacklist.Contains(db.blacklist, pid, namePid) then
        return "block"
    end
    if ns.Blacklist.Contains(db.whitelist or {}, pid, namePid) then
        return "allow"
    end
    return "inspect"
end

-- 名单字段名。模块级常量：每条消息都会走升级检查，
-- 不必每次新建一张表。
local LIST_FIELDS = { "blacklist", "whitelist" }

-- 把「只按名字登记」的名单条目升级成 GUID 条目。
-- 聊天里右键添加时拿不到 GUID，只能按名字记；等这个玩家再次发言拿到 GUID 后，
-- 把条目换成 GUID 键——之后他改名也不会从名单里脱身。
-- 返回升级的条目数。
function ChatHook.UpgradeNameEntries(db, pid, fullName, guid)
    if type(db) ~= "table" or type(guid) ~= "string" or guid == "" then
        return 0
    end
    if not ns.PlayerRegistry then
        return 0
    end
    local namePid = ns.PlayerRegistry.NameId(fullName)
    if not namePid then
        return 0
    end
    local upgraded = 0
    for _, field in ipairs(LIST_FIELDS) do
        local list = db[field]
        if type(list) == "table" and type(list[namePid]) == "table" then
            local entry = list[namePid]
            if list[pid] == nil then
                list[pid] = {
                    name = entry.fullName or entry.name or fullName,
                    fullName = entry.fullName or fullName,
                    guid = guid,
                    addedAt = entry.addedAt,
                }
            end
            list[namePid] = nil
            upgraded = upgraded + 1
        end
    end
    return upgraded
end

-- 合并两条评分记录：分值先各自衰减到当前时刻再相加，
-- 文本计数取并集（同一文本保留较大的计数与较新的时间戳），信号原因取并集。
local function mergeScoreEntries(engine, target, source, now)
    local targetScore = ns.ScoreEngine.DecayedScore(engine, target, now)
    local sourceScore = ns.ScoreEngine.DecayedScore(engine, source, now)
    target.score = targetScore + sourceScore
    target.updated = now

    if type(target.recentTexts) ~= "table" then
        target.recentTexts = {}
    end
    for key, info in pairs(source.recentTexts or {}) do
        local existing = target.recentTexts[key]
        if type(info) == "table" then
            if type(existing) == "table" then
                existing.count = math.max(existing.count or 0, info.count or 0)
                existing.last = math.max(existing.last or 0, info.last or 0)
            else
                target.recentTexts[key] = { count = info.count or 0, last = info.last or 0 }
            end
        elseif existing == nil then
            -- 旧版存档里 recentTexts 可能是扁平的 { [文本] = 次数 }，原样搬过去，
            -- 下次 Evaluate 会把它归一化。
            target.recentTexts[key] = info
        end
    end

    if type(target.recentTimes) ~= "table" then
        target.recentTimes = {}
    end
    for _, stamp in ipairs(source.recentTimes or {}) do
        target.recentTimes[#target.recentTimes + 1] = stamp
    end

    if type(target.reasons) ~= "table" then
        target.reasons = {}
    end
    for kind, hit in pairs(source.reasons or {}) do
        target.reasons[kind] = hit
    end
    return target
end

-- 旧版评分记录按「小写完整名」索引。换成 GUID 键之后，同一个人的历史分值会留在旧键上
-- （改名更是直接断掉关联）。这里把该玩家用过的名字键合并到 GUID 键上。
-- 返回合并掉的记录数。
function ChatHook.MigrateLegacyScores(db, pid, fullName, now, halfLifeMinutes)
    if type(db) ~= "table" or type(db.scores) ~= "table" then
        return 0
    end
    if not ns.PlayerRegistry then
        return 0
    end
    local legacyKeys = ns.PlayerRegistry.LegacyScoreKeys(db, pid, fullName)
    if #legacyKeys == 0 then
        return 0
    end
    -- 先确认真的有待合并的旧记录，再建评分引擎：这条路径每条消息都会走到。
    local pending = {}
    for _, legacyKey in ipairs(legacyKeys) do
        if legacyKey ~= pid and type(db.scores[legacyKey]) == "table" then
            pending[#pending + 1] = legacyKey
        end
    end
    if #pending == 0 then
        return 0
    end
    local engine = ns.ScoreEngine.New()
    ns.ScoreEngine.SetConfig(engine, {
        threshold = 0,
        halfLifeMinutes = halfLifeMinutes or 30,
    })
    local merged = 0
    for _, legacyKey in ipairs(pending) do
        local legacy = db.scores[legacyKey]
        if type(legacy) == "table" then
            local target = db.scores[pid]
            if type(target) ~= "table" then
                target = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
            end
            mergeScoreEntries(engine, target, legacy, now)
            db.scores[pid] = target
            db.scores[legacyKey] = nil
            merged = merged + 1
        end
    end
    return merged
end

-- 短窗口重复否决：同一玩家在 15 秒内发两条归一化后完全相同的消息，第 2 条直接拦。
-- 记录放在独立的 db.recentMessages 里，不跟评分记录共用——评分记录会被
-- ScoreStore 的清理删掉，且关闭自动评分时根本不更新。
local DUPLICATE_WINDOW = 15

-- 返回 true 表示本次命中重复。命中时同样更新时间戳，
-- 这样持续刷屏者每次都会被拦，而不是隔一条放行一次。
-- normalized 可由调用方传入：同一条消息的重复检查与评分要算同一份归一化文本，
-- 算两遍是浪费。
function ChatHook.TrackDuplicate(db, senderKey, text, now, normalized)
    if type(db) ~= "table" then
        return false
    end
    if type(db.recentMessages) ~= "table" then
        db.recentMessages = {}
    end
    local texts = db.recentMessages[senderKey]
    if type(texts) ~= "table" then
        texts = {}
        db.recentMessages[senderKey] = texts
    end

    for key, stamp in pairs(texts) do
        -- stamp 在 now 之后说明时间戳不可信（时钟回拨/改表），按陈旧处理；
        -- 与 ScoreEngine.DecayedScore 对负 elapsed 的口径保持一致。
        if stamp > now or now - stamp > DUPLICATE_WINDOW then
            texts[key] = nil
        end
    end

    if normalized == nil then
        normalized = ns.ScoreEngine.NormalizeText(text)
    end
    if normalized == "" then
        return false
    end

    local duplicate = texts[normalized] ~= nil
    texts[normalized] = now
    return duplicate
end

-- 定时清理：把窗口外的文本条目删掉，整条过期的玩家直接移除。返回清理的玩家数。
function ChatHook.PruneRecentMessages(db, now)
    if type(db) ~= "table" or type(db.recentMessages) ~= "table" then
        return 0
    end
    local removed = 0
    for senderKey, texts in pairs(db.recentMessages) do
        if type(texts) ~= "table" then
            db.recentMessages[senderKey] = nil
            removed = removed + 1
        else
            for key, stamp in pairs(texts) do
                if stamp > now or now - stamp > DUPLICATE_WINDOW then
                    texts[key] = nil
                end
            end
            if next(texts) == nil then
                db.recentMessages[senderKey] = nil
                removed = removed + 1
            end
        end
    end
    return removed
end

-- 评分引擎缓存。引擎本身不保存状态，只有 config 有意义，
-- 阈值与半衰期没变时就复用同一个实例，省掉每条消息两次建表。
local cachedEngine = nil
local cachedEngineThreshold = nil
local cachedEngineHalfLife = nil

local function scoringEngine(settings)
    local threshold = settings.threshold
    local halfLifeMinutes = settings.halfLifeMinutes
    if cachedEngine == nil
        or cachedEngineThreshold ~= threshold
        or cachedEngineHalfLife ~= halfLifeMinutes then
        cachedEngine = ns.ScoreEngine.New()
        ns.ScoreEngine.SetConfig(cachedEngine, {
            threshold = threshold,
            halfLifeMinutes = halfLifeMinutes,
        })
        cachedEngineThreshold = threshold
        cachedEngineHalfLife = halfLifeMinutes
    end
    return cachedEngine
end

-- 关键词与评分两关。关键词命中不短路评分：被拦下的消息仍累积行为信号，
-- 用户之后删词时，该玩家的历史仍然有效。
function ChatHook.BuildDecision(db, settings, kind, pid, displayName, text, now, behavior)
    -- 重复检查与评分用的是同一份归一化文本，这里算一次两处用；
    -- 小写文本也一并复用，评分里的联系方式检测不用再转一次小写。
    local lowered, normalized = ns.ScoreEngine.PrepareText(text)

    local duplicate = ChatHook.TrackDuplicate(db, pid, text, now, normalized)

    local blockedName = ChatHook.EvaluateKeywords(db, settings, text)

    local result = nil
    if settings.scoreEnabled then
        local engine = scoringEngine(settings)
        local entry = db.scores[pid]
        if type(entry) ~= "table" then
            entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
        end
        local periodic = behavior and behavior.periodic or false
        result = ns.ScoreEngine.Evaluate(engine, entry, { text = text, periodic = periodic }, now, normalized, lowered)
        -- 评分列表的显示名只能在这里补，否则列表里会出现 GUID。
        entry.displayName = displayName
        db.scores[pid] = entry
    end

    local score = result and result.score or 0

    -- 重复消息比关键词更具体，优先作为拦截原因
    if duplicate then
        return makeDecision(kind, pid, displayName, text,
            ns.Locale.REASON_DUPLICATE, "duplicate", score)
    end

    -- 关键词原因对用户更可解释，优先于分值
    if blockedName then
        return makeDecision(kind, pid, displayName, text,
            string.format(ns.Locale.REASON_KEYWORD_FMT, blockedName), "keyword", score)
    end

    -- 同玩家最小间隔：比分值更容易解释「为什么这条被拦」。
    -- behavior 为 nil 时行为规则整体不启用（既有调用方与离线测试不受影响）。
    if behavior and behavior.now and settings.minIntervalSamePlayer
        and settings.minIntervalSamePlayer > 0
        and ns.Behavior.CheckInterval(behavior.now, pid, settings.minIntervalSamePlayer) then
        return makeDecision(kind, pid, displayName, text,
            ns.Locale.REASON_INTERVAL, "interval", score)
    end

    if result and result.blocked then
        return makeDecision(kind, pid, displayName, text,
            string.format(ns.Locale.REASON_SCORE_FMT, result.score, settings.threshold), "score", score)
    end

    return nil
end

-- 组装过滤器回传用的 14 个参数：第 1 个是（可能改写过的）文本，
-- 其余 13 个是 arg2..arg14 的原样回传。
-- 返回 nil 表示不改写——框架收到 nil 的第二个返回值时会跳过参数替换
-- （见 Blizzard_ChatFrameBase/Shared/ChatFrameFilters.lua:165-167）。
function ChatHook.BuildTransformedArgs(kind, args, condenseEnabled)
    if not condenseEnabled then
        return nil
    end
    if type(args) ~= "table" or args[1] == nil then
        return nil
    end
    if not ns.Policy.CanCondense(kind) then
        return nil
    end
    local condensed = ns.Behavior.Condense(args[1])
    if not condensed then
        return nil
    end
    local text = ns.Locale.CONDENSE_PREFIX
        .. string.format(ns.Locale.CONDENSE_REPEAT_FMT, condensed.head, condensed.count)
        .. condensed.tail
    -- 压缩后不比原文短就不改写：改写没有收益，反而让人多读一遍
    if string.len(text) >= string.len(args[1]) then
        return nil
    end
    local out = { text }
    for i = 2, 14 do
        out[i] = args[i]
    end
    return out
end

-- 判定回调可以有多个监听者（过滤信息 tab、评分持久化都要收到），
-- 因此这里用数组保存，而不是单个变量——否则后注册的会覆盖先注册的。
local decisionCallbacks = {}

function ChatHook.OnDecision(callback)
    decisionCallbacks[#decisionCallbacks + 1] = callback
end

function ChatHook.NotifyDecisions(decision)
    for i = 1, #decisionCallbacks do
        local ok, err = pcall(decisionCallbacks[i], decision)
        if not ok then
            print(string.format(ns.Locale.PLUGIN_ERROR, tostring(err)))
        end
    end
end

function ChatHook.IsEnabled()
    return registered
end

local function onChatEvent(chatFrame, event, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    local db = ns.Storage.GetDB()
    -- 不再在每条消息上跑 EnsureDefaults：同一消息会在 N 个聊天框各触发一次回调，
    -- 补默认已由 ADDON_LOADED 执行一次。这里只做守卫，字段缺失就放行。
    if type(db) ~= "table" or type(db.settings) ~= "table" or type(db.scores) ~= "table" then
        return
    end
    local settings = db.settings
    if not settings.enabled then
        return
    end

    -- 机密值保护：聊天锁定期间消息内容不可读，直接放行
    if not canaccessvalue(arg1) or not canaccessvalue(arg2) then
        return
    end

    local text = arg1
    -- arg2 是完整名（跨服带 realm），arg12 是发送者 GUID。
    -- 内部键用 pid（GUID 优先），显示用完整名。
    local guid = accessibleGuid(arg12)
    local pid, fullName, shortName = normalizeSender(arg2, guid)
    if not pid then
        return
    end

    local now = ChatHook.Now()

    -- 登记玩家身份：名字 → GUID 的对应关系，之后可以在设置面板里按名字反查身份。
    -- pid 已经算过了，传进去省一次重复的规范化。
    if ns.PlayerRegistry then
        ns.PlayerRegistry.Touch(db, guid, fullName, shortName, now, pid)
    end

    -- 名单里「只按名字登记」的条目，等这个玩家的 GUID 已知后升级成 GUID 条目。
    ChatHook.UpgradeNameEntries(db, pid, fullName, guid)

    -- 旧版评分记录按小写完整名索引，这里并到 GUID 键上（改名也不丢历史分值）。
    ChatHook.MigrateLegacyScores(db, pid, fullName, now, settings.halfLifeMinutes)

    local key = ChatHook.DedupeKey(event, pid, text, arg11, now, arg9)
    if not markSeen(key) then
        return
    end

    local kind = ns.Policy.Classify(event, channelContext(arg7, arg9))

    -- 黑名单优先于一切：设计 §3.2 第 7 步要求它先于豁免判定，
    -- 否则被豁免的玩家（好友 / 队伍成员 / 已关闭的频道）会逃过黑名单。
    -- 白名单紧随其后、先于频道开关与豁免，语义是「这个玩家永远不拦」。
    local verdict = ChatHook.ResolvePlayerVerdict(db, pid, fullName)
    if verdict == "block" then
        ChatHook.NotifyDecisions(makeDecision(kind, pid, fullName, text,
            ns.Locale.REASON_BLACKLIST, "blacklist", 0))
        return true
    end
    if verdict == "allow" then
        return
    end

    -- 豁免判定只有开了「豁免好友」才用得到发送者信息；
    -- 关掉时不做好友/公会查询（那两次 pcall 每条消息都要花时间）。
    local senderInfo = nil
    if settings.exemptFriends ~= false then
        senderInfo = senderExemptions(shortName, guid)
    end
    if not ns.Policy.ShouldInspect(kind, settings, senderInfo) then
        return
    end

    local behaviorNow = ChatHook.BehaviorNow()
    -- 频道键：事件名 + 频道基名（arg9），保证样本按频道隔离。
    -- 频道键在多条消息之间是同一个，记住上一次的结果省掉每条消息一次的拼接。
    if event ~= lastChannelEvent or arg9 ~= lastChannelName then
        lastChannelEvent = event
        lastChannelName = arg9
        lastChannelKey = event .. "|" .. tostring(arg9)
    end
    local channelKey = lastChannelKey
    local periodic = ns.Behavior.Sample(behaviorNow, pid, channelKey)
    local decision = ChatHook.BuildDecision(db, settings, kind, pid, fullName, text, now,
        { now = behaviorNow, channelKey = channelKey, periodic = periodic })
    if decision then
        ChatHook.NotifyDecisions(decision)
        return true
    end

    -- 放行：刷新「上次放行时间」，作为间隔计时的起点。
    -- 被拦下的消息走不到这里，所以被拒绝的消息不消耗配额。
    ns.Behavior.MarkAccepted(behaviorNow, pid)

    -- 显示层改写：默认关闭；开启时把整段重复的内容压成一行摘要。
    -- 回传 14 个参数（改写后的文本 + arg2..arg14），数量必须与原消息一致，
    -- 否则 arg13 / arg14 会丢失（战网密语玩家链接会退化成纯文本）。
    local transformed = ChatHook.BuildTransformedArgs(kind,
        { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14 },
        settings.condenseEnabled)
    if transformed then
        -- unpack 的上界必须写死 14：args 里可能含 nil（普通玩家的 arg13 就是 nil），
        -- 用 #out 取长度会被 nil 截断，导致参数个数不对。
        return false, unpack(transformed, 1, 14)
    end
end

function ChatHook.Enable()
    if registered then
        return
    end
    for _, event in ipairs(FILTER_EVENTS) do
        ChatFrameUtil.AddMessageEventFilter(event, onChatEvent)
    end
    registered = true
end

function ChatHook.Disable()
    if not registered then
        return
    end
    for _, event in ipairs(FILTER_EVENTS) do
        ChatFrameUtil.RemoveMessageEventFilter(event, onChatEvent)
    end
    registered = false
end

return ChatHook

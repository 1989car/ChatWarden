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

-- 机密值统计（本会话累计，诊断用；/reload 后归零）：
--   lockedAll        —— 整条载荷都不可读（聊天锁定期间收到的消息），只能原样放行；
--   restrictedSender —— 文本可读但发送者身份不可读，走了受限身份路径。
-- 玩家消息在过图读图等受限状态到达时，客户端会把载荷换成机密值（见 api 手册
-- CHAT_MSG_* 的 SecretInChatMessagingLockdown 标记），这是「刷屏没有被拦/精简」
-- 的已知来源之一；这两个计数用来在事后确认它真的发生过。
-- 注意暴雪包装层只检查正文（arg1）可读就放行回调（ChatFrameFilters.lua:115-118），
-- 所以除了上面两种整块状态，还有第三种「部分机密」：正文与发送者可读，
-- 但 arg7/arg9/arg11 等后续字段单独是机密值（副本等沟通受限地图实测，2026-12-20）。
-- 这类载荷走正常路径，进入键与频道判定的字段在下方逐个过 accessible()，
-- 不可读按缺失处理；改写回传的参数不在此列——机密值作为值原样回传是安全的。
-- 第四种应对是「整条让路」：受限期间（副本等沟通受限地图）管线直接暂停，
-- 消息原样放行并计数（suspendedMessages，见下方的暂停门）——这是用户要求的
-- 默认行为：进入副本就不再处理，恢复后自动继续。逐字段守卫与阶段化报错
-- 仍然保留，作为暂停门判断偏差时的兜底。
local secretStats = { lockedAll = 0, restrictedSender = 0, suspendedMessages = 0 }

-- 受限身份路径用的占位玩家键：身份不可读时没有真实键可写进判定记录。
function ChatHook.SecretStats()
    return secretStats
end

-- 管线心跳：onChatEvent 每被客户端调用一次就刷新一次（单调时钟，GetTime 基准）。
-- 聊天锁定期间暴雪包装层会跳过我们的回调（消息照常显示），这个时间戳就会落后于
-- 事件流——API/PipelineWatchdog.lua 靠「事件在到、回调不来」的差值发现失联。
local lastInvocation = 0

function ChatHook.LastInvocationAt()
    return lastInvocation
end

local RESTRICTED_SENDER_KEY = "restricted"

-- 频道键的上一份结果：连续消息通常来自同一个事件和频道，记住即可。
local lastChannelEvent = nil
local lastChannelName = nil
local lastChannelKey = nil

-- 当前时间戳。抽成函数便于测试替换。
-- 用 epoch 秒而不是 GetTime()：updated、recentTexts.last、recentTimes 都会写进
-- SavedVariables，GetTime() 在客户端重启后归零，会让跨会话的比较全部失真。
-- 代价是 1 秒粒度，对 10 秒级的窗口足够。
function ChatHook.Now()
    return time()
end

-- 行为计时用的单调时钟。GetTime() 是客户端启动以来的秒数，
-- 不会被系统时间回拨影响；取不到时退回 time()。
local function behaviorNow()
    if type(GetTime) == "function" then
        return GetTime()
    end
    return time()
end

-- 机密值过滤：受限状态下正文之后的载荷字段可能单独变机密值，而机密值上
-- tostring、比较、算术都直接报错。进入去重键、频道键、频道判定的字段先过这里，
-- 不可读的按 nil 处理（下游按「上下文缺失」走保守路径）。
-- canaccessvalue 缺失（离线测试未打桩）时视为可读，保持纯函数可测。
local function accessible(value)
    if value == nil or not canaccessvalue or canaccessvalue(value) then
        return value
    end
    return nil
end

-- 去重键：同一 lineID 代表同一条消息实例。
-- 同一条 lineID 在不同频道（channelBaseName）下是不同的消息，因此把频道身份也拼进键里，
-- 否则综合频道与某个自定义频道里的同号消息会被误判成重复。
-- 这里用字符串拼接而不是 string.format：热路径上每条消息都要拼一次，
-- format 的参数解析比拼接慢一个量级。
-- lineID 与频道基名在受限状态可能是机密值，tostring 直接报错（2026-12-20 副本
-- 战斗报错的修复点），先过滤再拼；lineID 不可读时退回「事件+发送者+文本+时间」键。
function ChatHook.DedupeKey(event, sender, text, lineID, now, channelBaseName)
    lineID = accessible(lineID)
    channelBaseName = accessible(channelBaseName)
    if lineID and lineID ~= 0 then
        return tostring(event) .. ":" .. tostring(lineID) .. ":" .. tostring(channelBaseName or "")
    end
    return tostring(event or "") .. ":" .. tostring(sender or "") .. ":" .. tostring(text or "")
        .. ":" .. tostring(math.floor(now or 0))
end

-- 去重记录：键 → 决策记录 { discard = boolean, args = table|nil }。
-- 同一条消息会在每个聊天框各回调一次；只有第一个处理的聊天框做完整判定，
-- 之后的聊天框重放这份决定——否则被拦的消息会在第 2 个及之后的聊天框
-- 按原文漏出来，精简改写同理。args 为 nil 表示「放行不改写」。
-- PENDING 是占位哨兵：键已认领、决定还没写回（回调是同步的，正常到不了），
-- 防御未来的重入改动。seenOrder 是定长环形缓冲：写满后覆盖最旧的一条，
-- 不用 table.remove(seenOrder, 1)——那会把整张表搬一遍，每条消息都是 O(n)。
local PENDING = {}

-- 判定通知：分发收在 API/FilterLog（多监听者 + 单监听者容错）。
-- 这里只转发；FilterLog 未加载（异常环境）时安静跳过。
local function notifyDecision(decision)
    if ns.FilterLog and ns.FilterLog.Notify then
        ns.FilterLog.Notify(decision)
    end
end

-- 认领一个键。返回 false 表示不是第一个处理的聊天框，调用方应重放决定。
local function claimSeen(key)
    if seenKeys[key] then
        return false
    end
    seenKeys[key] = PENDING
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

-- 写回第一个聊天框的决定。
local function storeOutcome(key, discard, args)
    seenKeys[key] = { discard = discard and true or false, args = args }
end

-- 重放决定：true = 拦截；false, ... = 改写回传；nil = 放行不改写。
local function replayOutcome(key)
    local record = seenKeys[key]
    if record == nil or record == PENDING then
        -- 占位还没填（同步流程里不该发生）：保守放行
        return nil
    end
    if record.discard then
        return true
    end
    if record.args then
        return false, unpack(record.args, 1, 14)
    end
    return nil
end

local function makeDecision(kind, pid, displayName, text, reason, reasonKey, score, channelName)
    return {
        blocked = true,
        reason = reason,
        reasonKey = reasonKey,
        senderKey = pid,      -- 玩家唯一键（GUID），评分记录与设置面板用它索引
        sender = displayName, -- 完整名（含 realm），前台显示用
        text = text,
        kind = kind,
        score = score,
        channelName = channelName, -- 真实频道名（基名），可为 nil，显示时退回种类名
    }
end

-- 携带真实频道名的频道种类：只有 CHAT_MSG_CHANNEL 事件（arg9 是频道基名，
-- 如「综合」「交易」与自定义频道名）会被归入这三种。
-- 说/喊/密语等事件没有频道名，过滤信息窗口继续显示 Locale.KIND_NAMES 的种类名。
local KINDS_WITH_CHANNEL_NAME = {
    general = true,
    zone = true,
    custom = true,
}

-- 取判定记录要带的频道基名。种类不带频道名、频道上下文缺失（受限身份路径
-- 读不了 arg9 时传 nil）或基名本身不可读（ChannelContext 里已守卫）都返回 nil，
-- 显示层退回 Locale.KIND_NAMES 的种类名。
function ChatHook.ChannelNameFor(kind, context)
    if not KINDS_WITH_CHANNEL_NAME[kind] or type(context) ~= "table" then
        return nil
    end
    return context.channelName
end

-- 语料用的载荷快照（调试，见 API/RawLog.lua）：逐字段过 canaccessvalue，
-- 机密值不入缓冲——缓冲会随 SavedVariables 序列化写盘，而机密值不能进存档。
-- 不可读的槽位留空，快照因此可能带洞；离线重放按 [n] 显式键取值不受影响。
local function capturePayloadArgs(arg1, arg2, arg3, arg4, arg5, arg6,
        arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    local raw = { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9,
        arg10, arg11, arg12, arg13, arg14 }
    local out = {}
    for i = 1, 14 do
        local value = raw[i]
        if value ~= nil and canaccessvalue(value) then
            out[i] = value
        end
    end
    return out
end

-- 关键词匹配：命中即拦截，返回首个命中的词名。
-- 词表里只有「拦截」一种动作——评分完全由行为信号决定，关键词不再折算分值。
-- settings.keywordEnabled 控制整个关键词阶段：关掉后既不拦截也不影响其它判定。
--
local function evaluateKeywords(db, settings, text)
    settings = settings or {}
    if not settings.keywordEnabled then
        return nil
    end

    -- 匹配器缓存收在 KeywordFilter.For 里（按词表引用 + 版本号失效），
    -- 词表写入方走 Storage.SetKeyword / RemoveKeyword，版本号自动递增。
    -- Match 只找首个命中；MatchAll(...)[1] 命中的是同一个词
    --（两者都按词名排序后依次找），但 Match 命中即停，不用再扫后面的词。
    return ns.KeywordFilter.For(db or {}):Match(text or "")
end

-- 玩家级判定。黑名单优先于一切；白名单只放行被明确记录的人。
-- 两个名单都是「精确身份」语义：GUID 键命中即命中（改名也不影响），
-- 名字键只在同名同服时命中——旧版「只填角色名就跨服通配」的语义已取消。
local function resolvePlayerVerdict(db, pid, fullName)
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

-- 短窗口重复否决：同一玩家在 10 秒内发两条归一化后完全相同的消息，第 2 条直接拦。
-- 记录放在独立的 db.recentMessages 里，不跟评分记录共用——评分记录会被
-- ScoreStore 的清理删掉，且关闭自动评分时根本不更新。
local DUPLICATE_WINDOW = 10

-- 返回 true 表示本次命中重复。命中时同样更新时间戳，
-- 这样持续刷屏者每次都会被拦，而不是隔一条放行一次。
-- normalized 可由调用方传入：同一条消息的重复检查与评分要算同一份归一化文本，
-- 算两遍是浪费。
local function trackDuplicate(db, senderKey, text, now, normalized)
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
local function buildDecision(db, settings, kind, pid, displayName, text, now, behavior, channelName)
    -- 重复检查与评分用的是同一份归一化文本，这里算一次两处用；
    -- 小写文本也一并复用，评分里的检测不用再转一次小写。
    local lowered, normalized = ns.ScoreEngine.PrepareText(text)

    local duplicate = trackDuplicate(db, pid, text, now, normalized)

    local blockedName = evaluateKeywords(db, settings, text)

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
            ns.Locale.REASON_DUPLICATE, "duplicate", score, channelName)
    end

    -- 关键词原因对用户更可解释，优先于分值
    if blockedName then
        return makeDecision(kind, pid, displayName, text,
            string.format(ns.Locale.REASON_KEYWORD_FMT, blockedName), "keyword", score, channelName)
    end

    -- 同玩家最小间隔：比分值更容易解释「为什么这条被拦」。
    -- behavior 为 nil 时行为规则整体不启用（既有调用方与离线测试不受影响）。
    if behavior and behavior.now and settings.minIntervalSamePlayer
        and settings.minIntervalSamePlayer > 0
        and ns.Behavior.CheckInterval(behavior.now, pid, settings.minIntervalSamePlayer) then
        return makeDecision(kind, pid, displayName, text,
            ns.Locale.REASON_INTERVAL, "interval", score, channelName)
    end

    if result and result.blocked then
        return makeDecision(kind, pid, displayName, text,
            string.format(ns.Locale.REASON_SCORE_FMT, result.score, settings.threshold), "score", score, channelName)
    end

    return nil
end

-- 组装过滤器回传用的 14 个参数：第 1 个是（可能改写过的）文本，
-- 其余 13 个是 arg2..arg14 的原样回传。
-- 返回 nil 表示不改写——框架收到 nil 的第二个返回值时会跳过参数替换
-- （见 Blizzard_ChatFrameBase/Shared/ChatFrameFilters.lua:165-167）。
local function buildTransformedArgs(kind, args, condenseEnabled)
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

-- 受限身份路径：文本可读，但发送者名字（arg2）是机密值。
-- 只做文本级的两件事——关键词拦截与整段重复精简；凡是按人算的规则
-- （名单、评分、去重窗口、最小间隔、身份登记）都没有可用的发送者键，全部跳过。
-- 机密值上不允许做取长度、取子串这类字符串操作，因此本路径绝不碰 arg2。
-- 返回值形状与 onChatEvent 一致：true=拦截；false, ...=改写回传；nil=放行不改写。
local function handleRestrictedSender(event, arg1, arg2, arg3, arg4, arg5, arg6,
        arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14, settings, db)
    stage = "restricted-context"
    -- 频道字段（arg9 / arg7）同样可能不可读：arg9 可读才做频道判定，Policy 会按
    -- 「其它区域频道」这一保守值处理，精简与关键词对它依然生效
    --（arg7 的守卫在 ChatPayload.ChannelContext 内部）。
    -- 基名可读时随上下文带出，判定记录同样带上真实频道名（限频道类种类）。
    local context = nil
    if canaccessvalue(arg9) then
        context = ns.ChatPayload.ChannelContext(arg7, arg9)
    end
    local kind = ns.Policy.Classify(event, context)
    local channelName = ChatHook.ChannelNameFor(kind, context)

    if not ns.Policy.ShouldInspect(kind, settings, nil) then
        return
    end

    -- 去重只靠可读字段拼键：lineID 不可读时退回文本。
    -- 同一条消息会在每个聊天框各回调一次，只有第一个做完整判定，其余重放决定。
    stage = "restricted-key"
    local key
    if canaccessvalue(arg11) and (arg11 or 0) ~= 0 then
        key = tostring(event) .. ":" .. tostring(arg11)
    else
        key = tostring(event) .. ":t:" .. tostring(arg1)
    end
    if not claimSeen(key) then
        return replayOutcome(key)
    end

    -- 语料记录：受限身份路径只有逐字段确认过可读的部分能入缓冲
    --（arg1 在入口已确认；arg9 可读时 context 才存在；arg11 与去重键同一条件）。
    -- 发送者（arg2）与其余未确认字段一律不进缓冲。
    local record = nil
    if ns.RawLog then
        local snapshot = { [1] = arg1 }
        if context then
            snapshot[9] = arg9
        end
        if canaccessvalue(arg11) and (arg11 or 0) ~= 0 then
            snapshot[11] = arg11
        end
        record = ns.RawLog.Begin(db, event, ChatHook.Now(), snapshot, true)
    end

    local discard = false
    local args = nil
    local decision = nil
    stage = "restricted-decide"
    local blockedName = evaluateKeywords(db, settings, arg1)
    if blockedName then
        decision = makeDecision(kind, RESTRICTED_SENDER_KEY,
            ns.Locale.SENDER_RESTRICTED, arg1,
            string.format(ns.Locale.REASON_KEYWORD_FMT, blockedName), "keyword", 0, channelName)
        notifyDecision(decision)
        discard = true
    else
        -- 精简改写：BuildTransformedArgs 只看文本（arg1），对机密值的其余参数
        -- 原样回传，不做任何加工——客户端自己会处理它们。
        -- 开关与频道检查在前：不做精简就不组装参数表。
        if settings.condenseEnabled and ns.Policy.CanCondense(kind) then
            args = buildTransformedArgs(kind,
                { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14 },
                settings.condenseEnabled)
        end
    end
    storeOutcome(key, discard, args)
    if record then
        ns.RawLog.Complete(record, discard, args, decision)
    end
    if discard then
        return true
    end
    if args then
        -- unpack 的上界必须写死 14：机密值参数可能让 #out 取到错误长度
        return false, unpack(args, 1, 14)
    end
end

-- 第一帧的完整判定：只有第一个收到这条消息的聊天框走这里，
-- 之后同键的回调直接重放它的决定（见 onChatEvent 末尾的 claim/store/replay）。
-- 返回 discard（是否拦截）、args（改写后的 14 参数表，nil = 放行不改写）
-- 与 decision（判定记录表，放行路径为 nil；语料补记用它取原因文案）。
-- 只在这一个地方写过滤日志（FilterLog.Notify）与行为状态（Sample / MarkAccepted），
-- 保证多聊天框不会重复记账、重复扣分。
local function decideFirstFrame(db, settings, event, pid, fullName, shortName, guid, text, now,
        arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    local context = ns.ChatPayload.ChannelContext(arg7, arg9)
    local kind = ns.Policy.Classify(event, context)
    -- 真实频道名（如「交易」）挂进判定记录，过滤信息窗口的频道位优先显示它；
    -- 说/喊/密语等没有频道名，窗口继续显示「种类名」。
    local channelName = ChatHook.ChannelNameFor(kind, context)

    -- 黑名单优先于一切：设计 §3.2 第 7 步要求它先于豁免判定，
    -- 否则被豁免的玩家（好友 / 队伍成员 / 已关闭的频道）会逃过黑名单。
    -- 白名单紧随其后、先于频道开关与豁免，语义是「这个玩家永远不拦」。
    local verdict = resolvePlayerVerdict(db, pid, fullName)
    if verdict == "block" then
        local decision = makeDecision(kind, pid, fullName, text,
            ns.Locale.REASON_BLACKLIST, "blacklist", 0, channelName)
        notifyDecision(decision)
        return true, nil, decision
    end
    if verdict == "allow" then
        return false, nil, nil
    end

    -- 豁免判定只有开了「豁免好友」才用得到发送者信息；
    -- 关掉时不做好友/公会查询（那两次 pcall 每条消息都要花时间）。
    local senderInfo = nil
    if settings.exemptFriends ~= false then
        senderInfo = ns.ChatPayload.SenderExemptions(shortName, guid)
    end
    if not ns.Policy.ShouldInspect(kind, settings, senderInfo) then
        return false, nil, nil
    end

    local behaviorNow = behaviorNow()
    -- 频道键：事件名 + 频道基名（arg9），保证样本按频道隔离。
    -- 频道键在多条消息之间是同一个，记住上一次的结果省掉每条消息一次的拼接。
    -- 基名可能是机密值：比较与 tostring 都会报错，而且缓存里绝不能存进机密值
    -- （之后与可读基名的比较同样会炸），先按可访问性过滤成可读值或 nil。
    local channelBaseName = accessible(arg9)
    if event ~= lastChannelEvent or channelBaseName ~= lastChannelName then
        lastChannelEvent = event
        lastChannelName = channelBaseName
        lastChannelKey = event .. "|" .. tostring(channelBaseName or "")
    end
    local channelKey = lastChannelKey
    local periodic = ns.Behavior.Sample(behaviorNow, pid, channelKey)
    local decision = buildDecision(db, settings, kind, pid, fullName, text, now,
        { now = behaviorNow, channelKey = channelKey, periodic = periodic }, channelName)
    if decision then
        notifyDecision(decision)
        return true, nil, decision
    end

    -- 放行：刷新「上次放行时间」，作为间隔计时的起点。
    -- 被拦下的消息走不到这里，所以被拒绝的消息不消耗配额。
    ns.Behavior.MarkAccepted(behaviorNow, pid)

    -- 显示层改写：默认关闭；开启时把整段重复的内容压成一行摘要。
    -- 开关与频道检查放在最前：关闭或频道不可精简时，不组装 14 参数表——
    -- 放行路径每条消息都走这里，白建一张表就是白白制造垃圾。
    -- 回传 14 个参数（改写后的文本 + arg2..arg14），数量必须与原消息一致，
    -- 否则 arg13 / arg14 会丢失（战网密语玩家链接会退化成纯文本）。
    local transformed = nil
    if settings.condenseEnabled and ns.Policy.CanCondense(kind) then
        transformed = buildTransformedArgs(kind,
            { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14 },
            settings.condenseEnabled)
    end
    if transformed then
        return false, transformed, nil
    end
    return false, nil, nil
end

-- 出错阶段标记：受限状态下堆栈本身是机密（debugstack 拿不到行号，BugGrabber
-- 只能存下「debugstack() returned secrets」），回调体里任何一次报错都把当前
-- 阶段名拼进错误信息重新抛出——Bugsack 里「阶段名: 原错误」直接指明哪一步
-- 漏了守卫，不用再等下一次复现去猜。
local stage = "entry"

-- 副本机密暂停门：受限状态（聊天锁定 / 沟通受限地图等）下聊天载荷整条或逐字段
-- 变机密值，管线无法处理——与其每条消息擦着机密值边界走，不如受限期间整条让路：
-- 回调立即返回（消息照常显示），限制解除后自动继续。
-- 状态缓存 + 事件刷新（ADDON_RESTRICTION_STATE_CHANGED，见 ensureRestrictionFrame）
-- + 每秒懒刷新兜底（防事件漏发）。失败安全语义见 ChatPayload.ChatRestrictionActive。
local restrictionCache = nil
local restrictionCheckedAt = 0
local RESTRICTION_CHECK_INTERVAL = 1

-- force=true 跳过懒刷新节流立即重查（事件回调与测试用）。
local function refreshRestriction(force)
    local now = behaviorNow()
    if not force and restrictionCache ~= nil
        and now - restrictionCheckedAt < RESTRICTION_CHECK_INTERVAL then
        return restrictionCache
    end
    restrictionCheckedAt = now
    if ns.ChatPayload and ns.ChatPayload.ChatRestrictionActive then
        restrictionCache = ns.ChatPayload.ChatRestrictionActive() and true or false
    else
        restrictionCache = false
    end
    return restrictionCache
end

local restrictionFrame = nil

-- 受限状态变化事件：即时刷新缓存。帧创建一次常驻——插件停用时过滤回调本就
-- 未注册，缓存多刷新几次没有代价。
local function ensureRestrictionFrame()
    if restrictionFrame or type(CreateFrame) ~= "function" then
        return
    end
    restrictionFrame = CreateFrame("Frame", "ChatWardenRestrictionGate")
    restrictionFrame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
    restrictionFrame:SetScript("OnEvent", function()
        refreshRestriction(true)
    end)
end

local function onChatEventInner(chatFrame, event, arg1, arg2, arg3, arg4, arg5, arg6,
        arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    stage = "guards"
    -- 心跳先行：哪怕后面任何守卫提前放行，「回调被调用过」这个事实本身要记下。
    -- 暂停门也在这之后：暂停期间回调仍被调用（只是立即返回），LastInvocationAt
    -- 照常推进，看门狗不会把「有意暂停」误判成管线失联。
    lastInvocation = behaviorNow()
    -- 副本机密暂停门：受限期间整条放行，不碰载荷。
    stage = "restriction-gate"
    if refreshRestriction(false) then
        secretStats.suspendedMessages = secretStats.suspendedMessages + 1
        return
    end
    stage = "guards"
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

    -- 机密值保护：聊天锁定期间（过图读图等受限状态）消息内容不可读，只能原样放行。
    -- 文本可读但发送者身份不可读时，走受限身份路径：关键词与精简照常生效，
    -- 按人统计的规则跳过（见 handleRestrictedSender）。
    if not canaccessvalue(arg1) then
        secretStats.lockedAll = secretStats.lockedAll + 1
        return
    end
    if not canaccessvalue(arg2) then
        secretStats.restrictedSender = secretStats.restrictedSender + 1
        return handleRestrictedSender(event, arg1, arg2, arg3, arg4, arg5, arg6,
            arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14, settings, db)
    end

    local text = arg1
    -- arg2 是完整名（跨服带 realm），arg12 是发送者 GUID。
    -- 内部键用 pid（GUID 优先），显示用完整名。
    stage = "normalize"
    local guid = ns.ChatPayload.AccessibleGuid(arg12)
    local pid, fullName, shortName = ns.ChatPayload.NormalizeSender(arg2, guid)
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
    ns.PlayerRegistry.UpgradeNameEntries(db, pid, fullName, guid)

    -- 旧版评分记录按小写完整名索引，这里并到 GUID 键上（改名也不丢历史分值）。
    ns.Storage.MergeLegacyScores(db, pid, fullName, now, settings.halfLifeMinutes)

    -- 同一条消息会在每个聊天框各回调一次。只有第一个处理的聊天框做完整判定；
    -- 其余聊天框必须重放同一个决定——拦截要一起拦、改写要一起改，
    -- 否则被拦的消息会在第二个聊天框按原文漏出来（多 tab 看同一频道时）。
    stage = "dedupe"
    local key = ChatHook.DedupeKey(event, pid, text, arg11, now, arg9)
    if not claimSeen(key) then
        return replayOutcome(key)
    end

    -- 语料记录（调试，默认关）：第一帧先记原始载荷快照，判定完成后补记结果。
    -- Begin 在 rawLogEnabled 关闭时返回 nil，后续 Complete 跳过，整条路径零写入。
    local record = nil
    if ns.RawLog then
        record = ns.RawLog.Begin(db, event, now, capturePayloadArgs(
            arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14))
    end

    local discard, args, decision
    stage = "decide"
    discard, args, decision = decideFirstFrame(db, settings, event, pid, fullName, shortName, guid,
        text, now, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    stage = "store"
    storeOutcome(key, discard, args)
    if record then
        ns.RawLog.Complete(record, discard, args, decision)
    end
    if discard then
        return true
    end
    if args then
        -- unpack 的上界必须写死 14：args 里可能含 nil（普通玩家的 arg13 就是 nil），
        -- 用 #args 取长度会被 nil 截断，导致参数个数不对。
        return false, unpack(args, 1, 14)
    end
end

-- 成功时原样转发全部返回值（改写路径要回传 14 个参数，不能截断）；
-- 失败时把阶段名拼进错误信息重新抛出——报错行为与旧版一致（包装层照样
-- 收到错误、消息照常放行），只是 Bugsack 里能直接看到出错环节。
local function forwardPipelineError(ok, err, ...)
    if not ok then
        error(stage .. ": " .. tostring(err), 0)
    end
    return err, ...
end

local function onChatEvent(chatFrame, event, arg1, arg2, arg3, arg4, arg5, arg6,
        arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14)
    return forwardPipelineError(pcall(onChatEventInner, chatFrame, event,
        arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, arg11, arg12, arg13, arg14))
end

function ChatHook.Enable()
    if registered then
        return
    end
    ensureRestrictionFrame()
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

-- 离线测试导出：仅供 tests/test_chathook.lua 使用，不属于插件接口。
-- 真机接口只有：Enable / Disable / Now / DedupeKey / PruneRecentMessages / SecretStats
-- / LastInvocationAt（管线看门狗取心跳用），ChannelNameFor 是本模块内部用的纯函数。
-- RefreshRestriction 供测试在改完限制桩后强制刷新暂停门缓存（真机由事件驱动）。
ChatHook._test = {
    BehaviorNow = behaviorNow,
    RefreshRestriction = refreshRestriction,
    EvaluateKeywords = evaluateKeywords,
    ResolvePlayerVerdict = resolvePlayerVerdict,
    TrackDuplicate = trackDuplicate,
    BuildDecision = buildDecision,
    BuildTransformedArgs = buildTransformedArgs,
}

return ChatHook
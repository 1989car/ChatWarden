-- 评分状态持久化：周期清理衰减后的过期记录、登出前写盘。
--
-- 存档落盘由客户端在登出时统一完成，这里做两件事：
-- 1) 每 60 秒把衰减后的分值「重基准化」一次，并清掉已归零的记录；
-- 2) 记录判定结果里的显示名与最后一条消息，供设置菜单与 /chatwarden status 展示。
local _, ns = ...

ns.ScoreStore = ns.ScoreStore or {}

local ScoreStore = ns.ScoreStore

local WRITE_INTERVAL = 60
local PRUNE_THRESHOLD = 0.5

local timer = nil
local hooked = false

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- 立即写盘。SavedVariables 由客户端在登出时自动落盘，
-- 这里保留入口，供 PLAYER_LOGOUT 与外部调用统一走同一条链路。
function ScoreStore.Flush()
    local current = db()
    ScoreStore.PruneExpired(current, ns.ChatHook.Now(), current.settings.halfLifeMinutes)
end

-- 清理衰减后低于阈值的记录，返回清理掉的数量。
-- 保留下来的记录把分值重基准化到 now，避免每次读取都从旧时间点重复衰减。
function ScoreStore.PruneExpired(current, now, halfLifeMinutes)
    if type(current) ~= "table" or type(current.scores) ~= "table" then
        return 0
    end
    local engine = ns.ScoreEngine.New()
    ns.ScoreEngine.SetConfig(engine, { threshold = 0, halfLifeMinutes = halfLifeMinutes or 30 })
    local pruned = 0
    for key, entry in pairs(current.scores) do
        local decayed = ns.ScoreEngine.DecayedScore(engine, entry, now)
        if decayed < PRUNE_THRESHOLD then
            current.scores[key] = nil
            pruned = pruned + 1
        else
            entry.score = decayed
            entry.updated = now
        end
    end
    return pruned
end

-- 显示名：优先用判定时记下的完整名；没有就回玩家登记表查。
-- 键是 GUID，直接显示没有意义——列表里要看到的是玩家名。
local function displayNameOf(current, key)
    if type(current) == "table" and ns.PlayerRegistry then
        local record = ns.PlayerRegistry.Get(current, key)
        if record and record.fullName then
            return record.fullName
        end
    end
    return key
end

-- 按当前（衰减后）分值降序返回可见列表，不改动存档。
function ScoreStore.GetVisibleList(current, now)
    local result = {}
    if type(current) ~= "table" or type(current.scores) ~= "table" then
        return result
    end
    local halfLife = (type(current.settings) == "table" and current.settings.halfLifeMinutes) or 30
    local engine = ns.ScoreEngine.New()
    ns.ScoreEngine.SetConfig(engine, { halfLifeMinutes = halfLife })
    for key, entry in pairs(current.scores) do
        local score = ns.ScoreEngine.DecayedScore(engine, entry, now)
        if score >= PRUNE_THRESHOLD then
            result[#result + 1] = {
                key = key,
                name = entry.displayName or displayNameOf(current, key),
                score = score,
                reasons = entry.reasons or {},
            }
        end
    end
    table.sort(result, function(a, b)
        if a.score == b.score then
            return a.key < b.key
        end
        return a.score > b.score
    end)
    return result
end

-- 判定回调只注册一次：Stop/Start 往返不会产生重复监听者，
-- 否则同一名玩家会被重复写入、且回调数量随时间增长。
local function hookDecision()
    if hooked then
        return
    end
    hooked = true
    ns.ChatHook.OnDecision(function(decision)
        if not decision or not decision.senderKey then
            return
        end
        local current = db()
        local entry = current.scores[decision.senderKey]
        if type(entry) == "table" then
            entry.displayName = decision.sender
            entry.lastMessage = decision.text
        end
    end)
end

function ScoreStore.Start()
    hookDecision()
    if timer then
        return
    end
    timer = C_Timer.NewTicker(WRITE_INTERVAL, function()
        ScoreStore.Flush()
        -- 顺带清理短窗口记录，避免长时间运行后 db.recentMessages 随玩家数增长
        ns.ChatHook.PruneRecentMessages(db(), ns.ChatHook.Now())
    end)
end

function ScoreStore.Stop()
    if timer then
        timer:Cancel()
        timer = nil
    end
end

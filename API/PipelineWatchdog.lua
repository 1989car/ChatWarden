-- 聊天管线心跳看门狗：发现「聊天事件在到、过滤回调不来」的失联，给出原因与自救提示。
--
-- 已实锤的故障形态（2026-12-19 真机）：换层（TARDIS_LAYER）后客户端聊天锁定
-- 不解除，暴雪的过滤器包装层对每条消息做 canaccessvalue 判断、不可读就静默
-- 跳过我们的回调——消息照常显示，但插件收不到任何东西，过滤/精简/评分全部
-- 静默失效（当日 17:35 卡死到登出，共 4 小时）。这种失联没有任何 Lua 报错，
-- 只能靠心跳差值发现：监听帧收到聊天事件（事件系统不受锁定影响）时记时间戳，
-- 过滤回调每被调用一次也记时间戳；事件持续在到而回调持续不来即失联。
--
-- 失联分两种，处理不同：
--   锁定中（C_ChatInfo.InChatMessagingLockdown() 为 true）——插件无解，提示 /reload；
--   其它（疑似注册丢失）——先自动 Disable+Enable 重注册一次，仍失联再升级提示。
--
-- 双环境文件：Start/Stop 只在游戏里调用（用到 CreateFrame/C_Timer）；
-- 纯判定逻辑（Evaluate 与 _tick 状态机）导出在模块表上，离线测试可直接驱动。
local _, ns = ...
ns = ns or {}

ns.PipelineWatchdog = ns.PipelineWatchdog or {}

local Watchdog = ns.PipelineWatchdog

local L = ns.Locale

-- 机密值守卫（Core/SecretGuard.lua）。防御式取用：离线测试只注入判定逻辑时
-- 不带 Core 层，此时按「读得到」处理，与旧的内联守卫语义一致。
local SecretGuard = ns.SecretGuard

-- 单调时钟，与 ChatHook 的 behaviorNow 同一基准（客户端重启后 GetTime 归零，
-- 这里只做会话内比较，不受影响）。游戏里 GetTime / time 都可用；
-- 离线测试环境两者皆无，退回 os.time。
local function behaviorNow()
    if type(GetTime) == "function" then
        return GetTime()
    end
    if type(time) == "function" then
        return time()
    end
    return os and os.time and os.time() or 0
end

-- 心跳监听的聊天事件：公共频道的全部入口。任一事件到达都算「聊天事件在到」。
local HEARTBEAT_EVENTS = {
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
}

local TICK_INTERVAL = 30      -- 巡检周期（秒）
local EVENT_ACTIVE_WINDOW = 120 -- 「事件在到」的判定窗口：最近这么久内收到过事件
local STALL_THRESHOLD = 120   -- 失联判定：事件到达时间戳领先回调时间戳这么多秒
local REMIND_INTERVAL = 600   -- 锁定/升级提示的重播间隔（秒）
local ESCALATE_AFTER = 120    -- 重注册后再等多久仍失联就升级提示（秒）

-- 运行期状态
local printToPlayer = nil
local heartbeatFrame = nil
local ticker = nil
local running = false

local lastEventSeen = nil   -- 最近一次收到聊天事件的单调时间戳
local state = "healthy"     -- healthy / lockdown / rereg / escalated
local remindAt = 0          -- 下次重播提示的单调时间戳
local escalateAt = 0        -- 重注册后升级提示的截止时间戳
local graceUntil = 0        -- 宽限期截止：Start 后回调时间戳还是旧值（或 0），
                            -- 没等到第一条消息就巡检会把「尚无消息」误判成失联
local stats = {
    incidents = 0,          -- 本次会话累计失联次数（进入任一失联分支算一次）
    reregisters = 0,        -- 自动重注册次数
    lockdown = false,       -- 最近一次巡检的锁定状态
}

function Watchdog.Evaluate(now, eventSeen, processed)
    if eventSeen == nil or processed == nil then
        return false
    end
    -- 事件最近在到，且回调时间戳落后事件超过阈值：事件在派发、回调没被调。
    return (now - eventSeen) <= EVENT_ACTIVE_WINDOW
        and (eventSeen - processed) >= STALL_THRESHOLD
end

local function announce(text)
    if printToPlayer then
        printToPlayer(text)
    end
end

-- 巡检核心。now 与 lockdown 由调用方给：生产路径用真实时钟与
-- C_ChatInfo.InChatMessagingLockdown()，测试直接喂值驱动状态机。
-- 返回本 tick 采取的动作（"none" / "recover" / "lockdown" / "remind" / "rereg" / "escalate"），测试断言用。
function Watchdog._tick(now, lockdown)
    if now < graceUntil then
        return "none"
    end
    local processed = ns.ChatHook and ns.ChatHook.LastInvocationAt and ns.ChatHook.LastInvocationAt() or now
    stats.lockdown = lockdown and true or false

    if not Watchdog.Evaluate(now, lastEventSeen, processed) then
        if state ~= "healthy" then
            state = "healthy"
            announce(L.WATCHDOG_RECOVERED)
            return "recover"
        end
        return "none"
    end

    local duration = math.floor(lastEventSeen - processed)

    if lockdown then
        -- 锁定失联：插件无解，提示 /reload。首次进此分支报一次，之后按间隔重播。
        if state ~= "lockdown" then
            if state == "healthy" then
                stats.incidents = stats.incidents + 1
            end
            state = "lockdown"
            remindAt = now + REMIND_INTERVAL
            announce(string.format(L.WATCHDOG_LOCKDOWN_FMT, duration))
            return "lockdown"
        end
        if now >= remindAt then
            remindAt = now + REMIND_INTERVAL
            announce(string.format(L.WATCHDOG_LOCKDOWN_REMIND_FMT, duration))
            return "remind"
        end
        return "none"
    end

    -- 非锁定失联：先自动重注册一次；仍失联则升级提示。
    if state ~= "rereg" and state ~= "escalated" then
        stats.incidents = stats.incidents + 1
        state = "rereg"
        stats.reregisters = stats.reregisters + 1
        if ns.ChatHook and ns.ChatHook.Disable then
            ns.ChatHook.Disable()
        end
        if ns.ChatHook and ns.ChatHook.Enable then
            ns.ChatHook.Enable()
        end
        escalateAt = now + ESCALATE_AFTER
        announce(L.WATCHDOG_REREGISTERED)
        return "rereg"
    end
    if state == "rereg" and now >= escalateAt then
        state = "escalated"
        announce(L.WATCHDOG_ESCALATED)
        remindAt = now + REMIND_INTERVAL
        return "escalate"
    end
    if state == "escalated" and now >= remindAt then
        remindAt = now + REMIND_INTERVAL
        announce(L.WATCHDOG_ESCALATED)
        return "remind"
    end
    return "none"
end

-- /cwz 状态里的一小段：当前管线健康描述。
function Watchdog.Describe()
    local processed = ns.ChatHook and ns.ChatHook.LastInvocationAt and ns.ChatHook.LastInvocationAt() or 0
    local now = behaviorNow()
    if now >= graceUntil and Watchdog.Evaluate(now, lastEventSeen, processed) then
        if stats.lockdown then
            return string.format(L.PIPELINE_LOCKDOWN_FMT,
                math.floor(lastEventSeen - processed))
        elseif state == "escalated" then
            return L.PIPELINE_ESCALATED
        elseif state == "rereg" then
            return L.PIPELINE_REREGISTERED
        end
    end
    return L.PIPELINE_OK
end

function Watchdog.GetStats()
    return stats
end

local function onHeartbeat()
    lastEventSeen = behaviorNow()
end

-- 巡检一次。InChatMessagingLockdown() 在受限状态下（副本就是沟通受限地图）
-- 可能返回机密值，对它做真值判断会报错（2026-12-20 副本战斗连报数百次的
-- 头号疑点：30 秒一拍 × 锁定持续数小时，次数与 BugGrabber 计数吻合）；
-- 读不了就按未锁定处理，交给重注册分支兜底。
local function tickInner()
    local lockdown = false
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
        local ok, value = pcall(C_ChatInfo.InChatMessagingLockdown)
        if ok and (not SecretGuard or SecretGuard.CanAccess(value)) then
            lockdown = value and true or false
        end
    end
    Watchdog._tick(behaviorNow(), lockdown)
end

local function onTick()
    local ok, err = pcall(tickInner)
    if not ok then
        -- 巡检体内的任何报错都带模块前缀抛出：受限状态下堆栈是机密，
        -- Bugsack 里的「watchdog-tick:」前缀是唯一定位手段
        error("watchdog-tick: " .. tostring(err), 0)
    end
end

-- 开始巡检。仅游戏环境可用（需要 CreateFrame / C_Timer）；重复调用只生效一次。
function Watchdog.Start()
    if running or type(CreateFrame) ~= "function" or not C_Timer then
        return false
    end
    if not heartbeatFrame then
        heartbeatFrame = CreateFrame("Frame", "ChatWardenPipelineWatchdog")
        for _, event in ipairs(HEARTBEAT_EVENTS) do
            heartbeatFrame:RegisterEvent(event)
        end
        heartbeatFrame:SetScript("OnEvent", onHeartbeat)
    end
    lastEventSeen = behaviorNow()
    -- 宽限期：给管线留出收到第一条消息的时间，避免把「刚启动还没消息」当成失联
    graceUntil = lastEventSeen + STALL_THRESHOLD
    running = true
    ticker = C_Timer.NewTicker(TICK_INTERVAL, onTick)
    return true
end

function Watchdog.Stop()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    running = false
    -- 停用期间的回调空白是插件自己造成的，不算事故：状态归位，
    -- 否则重新启用后的第一拍会把停用期间的静默算成失联
    state = "healthy"
    remindAt = 0
    escalateAt = 0
end

function Watchdog.IsRunning()
    return running
end

-- 测试注入：换掉时钟与打印出口，让离线测试能驱动整个状态机。
function Watchdog._inject(printer, eventSeen)
    printToPlayer = printer
    lastEventSeen = eventSeen
end

-- 测试复位：状态机与统计归零（仅测试用，游戏路径不调）。
function Watchdog._reset()
    state = "healthy"
    remindAt = 0
    escalateAt = 0
    graceUntil = 0
    stats.incidents = 0
    stats.reregisters = 0
    stats.lockdown = false
end

-- 测试注入宽限期截止（仅测试用；游戏路径由 Start 设置）。
function Watchdog._setGrace(until_)
    graceUntil = until_
end

return Watchdog

-- 性能基准：测量「每条聊天消息」在插件内部走一遍判定链的 CPU 开销。
--
-- 测量对象是插件自己的 Lua 工作，不含客户端 API 的真实耗时：
-- 聊天过滤器回调从拿到消息到返回决定，这段是插件在运行期反复执行的热点。
-- 客户端 API（好友、公会、组队）在这里被打桩成常数开销的桩函数，
-- 因此读数是「插件逻辑本身」的成本。
--
-- 用法：lua5.1 tests/bench.lua [迭代次数]
-- 输出：总耗时、单条均耗时（微秒）、每秒可处理消息数。
package.path = "./?.lua;" .. package.path

local H = require("tests.harness")

-- ---------- 客户端 API 打桩 ----------

local fakeClock = 0
local fakeEpoch = 1700000000

_G.time = function()
    fakeEpoch = fakeEpoch + 1
    return fakeEpoch
end

_G.GetTime = function()
    fakeClock = fakeClock + 1
    return fakeClock
end

_G.canaccessvalue = function()
    return true
end

_G.Ambiguate = function(name, kind)
    if kind == "none" then
        return (string.gsub(name, "%-[^-]*$", ""))
    end
    return name
end

_G.Enum = { PermanentChatChannelType = { Custom = 1 } }

_G.C_ChatInfo = {
    GetGeneralChannelID = function()
        return 1
    end,
    GetChannelInfoFromIdentifier = function(base)
        if base == "自定义频道" then
            return { channelType = Enum.PermanentChatChannelType.Custom }
        end
        return nil
    end,
}

_G.C_FriendList = {
    IsFriend = function()
        return false
    end,
}

_G.C_GuildInfo = {
    MemberExistsByName = function()
        return false
    end,
}

_G.IsInRaid = function()
    return false
end

_G.IsInGroup = function()
    return false
end

_G.GetNumGroupMembers = function()
    return 0
end

local filters = {}
_G.ChatFrameUtil = {
    AddMessageEventFilter = function(event, fn)
        filters[event] = fn
    end,
    RemoveMessageEventFilter = function(event)
        filters[event] = nil
    end,
}

_G.C_Timer = {
    NewTicker = function()
        return { Cancel = function() end }
    end,
}

_G.print = function(text)
    io.write(text, "\n")
end

-- ---------- 加载插件模块 ----------

local ns = {}
ns.SecretGuard = H.loadModule("Core/SecretGuard.lua")
ns.Storage = H.loadModule("Core/Storage.lua")
ns.KeywordFilter = H.loadModule("Core/KeywordFilter.lua")
ns.ScoreEngine = H.loadModule("Core/ScoreEngine.lua")
ns.Behavior = H.loadModule("Core/Behavior.lua")
ns.Policy = H.loadModule("Core/Policy.lua")
ns.Blacklist = H.loadModule("Core/Blacklist.lua")
ns.PlayerRegistry = H.loadModule("Core/PlayerRegistry.lua")
H.loadModuleWithNS("API/Locale.lua", ns)
H.loadModuleWithNS("API/ChatPayload.lua", ns)
H.loadModuleWithNS("API/ChatHook.lua", ns)

-- ---------- 准备存档 ----------

local db = ns.Storage.GetDB()
ns.Storage.EnsureDefaults(db)

-- 用户自建关键词（真实使用中常见的规模）
for i = 1, 13 do
    db.keywords["代练广告" .. i] = { type = "包含" }
end
db.keywords["工作室招募"] = { type = "整词" }

-- 名单：黑名单 60 条、白名单 30 条
for i = 1, 60 do
    local key = "Player-1000-" .. string.format("%08X", i)
    db.blacklist[key] = { name = "广告号" .. i, fullName = "广告号" .. i, guid = key }
end
for i = 1, 30 do
    local key = "Player-2000-" .. string.format("%08X", i)
    db.whitelist[key] = { name = "好友" .. i, fullName = "好友" .. i, guid = key }
end

-- 已有评分记录：模拟已经聊过一阵子的世界
for i = 1, 80 do
    local key = "Player-3000-" .. string.format("%08X", i)
    db.scores[key] = {
        score = i,
        updated = fakeEpoch,
        recentTexts = {
            ["加qq123456"] = { count = 3, last = fakeEpoch },
            ["www.taobao.com"] = { count = 2, last = fakeEpoch },
            ["代练一二三四五六七八"] = { count = 5, last = fakeEpoch },
        },
        recentTimes = { fakeEpoch, fakeEpoch, fakeEpoch },
        reasons = { link = true },
        displayName = "路人" .. i,
    }
end

-- ---------- 消息样本 ----------

local MESSAGES = {
    { text = "大家晚上好，今天团本还缺人吗", name = "法师阿强", guid = "Player-1001-00000001" },
    { text = "求代练 本人WAR3 15年老玩家 价格好商量 加微信 abc123", name = " 代练小号 ", guid = "Player-1002-00000002" },
    { text = "www.example.com 打折代购", name = "广告号9", guid = "Player-1003-00000003" },
    { text = "加qq123456 便宜卖号", name = "号商", guid = "Player-1004-00000004" },
    { text = "asdfghjkl", name = "刷屏的", guid = "Player-1005-00000005" },
    { text = "工作室招募收徒 一对一教学 代练代打都有", name = "工作室", guid = "Player-1006-00000006" },
    { text = "同上", name = "法师阿强", guid = "Player-1001-00000001" },
    { text = "13700138000", name = "号商", guid = "Player-1004-00000004" },
}

local COUNT = tonumber(arg and arg[1]) or 20000
local REPS = tonumber(arg and arg[2]) or 5
-- 消息模式：
--   unique（默认）：每条消息内容都不同——真实聊天里玩家发的都是新内容，
--                   插件要走「变体检测」这条最贵的路径。
--   repeat：反复发同样几条消息——重复检测命中，是插件最省的路径。
local MODE = (arg and arg[3]) or "unique"

-- ---------- 执行 ----------

ns.ChatHook.Enable()
local filter = filters["CHAT_MSG_SAY"]
if not filter then
    print("未捕获到聊天过滤器回调")
    os.exit(1)
end

local function run(count)
    for i = 1, count do
        local m = MESSAGES[i % #MESSAGES + 1]
        local text = m.text
        if MODE == "unique" then
            -- 追加序号：让每条消息都是「没见过的内容」，
            -- 同时保留关键词/链接等特征，走真实的判定路径。
            text = text .. " " .. i
        end
        filter(nil, "CHAT_MSG_SAY", text, m.name, nil, nil, nil, nil, "综合", nil, i, m.guid)
    end
end

-- 预热：让代码路径跑热，并让重复窗口、评分衰减、采样表进入稳态。
-- 只跑 200 条的话前半段还在「首次出现」的路径上，测的不是稳态开销。
run(math.floor(COUNT / 2))

-- 机器上常有别的负载，单次计时会被噪声拉高：
-- 跑多轮取最小值——最小值最接近「这条路径不被打扰时的真实成本」。
local best = math.huge
local sum = 0
local bestElapsed = 0
for _ = 1, REPS do
    local start = os.clock()
    run(COUNT)
    local elapsed = os.clock() - start
    local perMessage = elapsed / COUNT * 1e6
    if perMessage < best then
        best = perMessage
        bestElapsed = elapsed
    end
    sum = sum + perMessage
end

print(string.format("消息数: %d（每轮），轮数: %d", COUNT, REPS))
print(string.format("单条均耗时（最好一轮）: %.3f us", best))
print(string.format("单条均耗时（各轮平均）: %.3f us", sum / REPS))
print(string.format("吞吐（最好一轮）: %.0f 条/秒", COUNT / bestElapsed))


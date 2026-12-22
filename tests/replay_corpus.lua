-- 语料重放：把 export_corpus.lua 导出的语料逐条回放进「当前这段代码」的过滤管线，
-- 输出每条消息现在的判定（拦截 / 精简改写 / 放行与原因）以及与语料里当时判定的异同。
-- 改动关键词、评分或行为规则前后各跑一次、diff 两次输出，就是判定级别的回归对比。
--
-- 本文件跑在本机解释器里（不是游戏环境），用法：
--   lua5.1.exe tests/replay_corpus.lua tests/corpus.lua
--   lua5.1.exe tests/replay_corpus.lua tests/corpus.lua > replay-after.txt   # 输出供 diff
--
-- 重放口径（与捕获当时的环境差异，读结果时要心里有数）：
--   * 时钟走语料里的 time 字段（ChatHook.Now 与 GetTime 都换成它）——重复窗口、
--     最小间隔、评分衰减按捕获时的时间线重演；
--   * 评分 / 名单 / 行为状态从空白档开始，与捕获那次的存档无关；
--   * 好友 / 公会 / 队伍豁免一律按「不豁免」处理（离线拿不到当时的社交状态），
--     当时因豁免放行的消息重放后可能被拦——这类不一致是重放口径的固有差异；
--   * restricted 标记的记录（捕获时发送者不可读）重放不出受限路径：
--     机密值字段不在语料里，重放时按「没有发送者」的消息处理，直接跳过。

local M = {}

-- 读语料文件（export_corpus.lua 的产物：return { 记录... }）
function M.LoadCorpus(path)
    local chunk, err = loadfile(path)
    if not chunk then
        error("无法读取语料文件 " .. path .. "：" .. tostring(err))
    end
    local records = chunk()
    if type(records) ~= "table" then
        error("语料文件应 return 一张记录数组表：" .. path)
    end
    return records
end

local function loadPlain(path)
    local chunk = assert(loadfile(path))
    return chunk()
end

local function loadWithNS(path, ns)
    local chunk = assert(loadfile(path))
    return chunk("ChatWarden", ns)
end

-- 重放一批记录。返回结果表：
--   total / counts = { block, rewrite, pass } / reasons = { [reasonKey] = n }
--   matches —— 重放判定与记录里 verdict 一致的条数
--   verdicts —— 每条 { index, replay, reason, recorded, recordedReason }
-- opts.condenseEnabled：重放档案的「精简重复内容」取值（不传时用 Core/Storage 的存档默认档，
-- 当前默认开启）。语料没记捕获时的设置快照，捕获侧开关状态与当前默认不一致时（如精简
-- 默认还关闭时期导出的旧语料）用它对齐。
function M.Replay(records, opts)
    -- stub 游戏环境（与 tests/test_chathook.lua 同一套口径），结束后逐项还原。
    -- 注意 saved[name] = nil 不会存进表（pairs 遍历不到），所以要单独记下名字列表。
    local saved = {}
    local stubbedNames = {}
    local function stubGlobal(name, value)
        saved[name] = _G[name]
        stubbedNames[#stubbedNames + 1] = name
        _G[name] = value
    end

    -- 语料在捕获时已过滤掉机密值字段，剩下的值全部可读
    stubGlobal("canaccessvalue", function() return true end)
    stubGlobal("Ambiguate", function(name) return name end)
    -- 合成时钟：每条记录重放前拨到记录的 time 字段
    local clock = 0
    stubGlobal("time", function() return clock end)
    stubGlobal("GetTime", function() return clock end)
    stubGlobal("Enum", { PermanentChatChannelType = { Custom = 3 } })
    stubGlobal("C_ChatInfo", {
        GetGeneralChannelID = function() return 2 end,
        GetChannelInfoFromIdentifier = function() return { channelType = 3 } end,
    })
    local captured = nil
    stubGlobal("ChatFrameUtil", {
        AddMessageEventFilter = function(_, callback) captured = callback end,
        RemoveMessageEventFilter = function() end,
    })
    -- C_FriendList / C_GuildInfo / IsInRaid 等社交全局不 stub：
    -- ChatPayload.SenderExemptions 里都有 pcall / 存在性守卫，缺席即按不豁免处理。

    local ns = {}
    ns.SecretGuard = loadPlain("Core/SecretGuard.lua")
    ns.KeywordFilter = loadPlain("Core/KeywordFilter.lua")
    ns.ScoreEngine = loadPlain("Core/ScoreEngine.lua")
    ns.Behavior = loadPlain("Core/Behavior.lua")
    ns.Blacklist = loadPlain("Core/Blacklist.lua")
    ns.PlayerRegistry = loadPlain("Core/PlayerRegistry.lua")
    ns.Policy = loadPlain("Core/Policy.lua")
    -- Locale.lua 没有 return，靠内部把表挂到 ns 上，加载后直接用 ns.Locale
    loadWithNS("API/Locale.lua", ns)
    ns.Storage = loadPlain("Core/Storage.lua")
    ns.ChatPayload = loadWithNS("API/ChatPayload.lua", ns)
    ns.FilterLog = loadWithNS("API/FilterLog.lua", ns)
    local ChatHook = loadWithNS("API/ChatHook.lua", ns)
    -- 故意不加载 ns.RawLog：重放不应再往缓冲里记一遍

    local db = ns.Storage.EnsureDefaults({})
    if opts and opts.condenseEnabled ~= nil then
        db.settings.condenseEnabled = opts.condenseEnabled and true or false
    end
    _G.ChatWardenDB = db
    ns.Behavior.Reset()

    -- 捕获判定总线上的拦截原因（拦截时回调同步通知，重放是单聊天框、逐条进行）
    local lastDecision = nil
    ns.FilterLog.OnDecision(function(decision)
        lastDecision = decision
    end)

    local result = { total = 0, counts = { block = 0, rewrite = 0, pass = 0 },
        reasons = {}, matches = 0, verdicts = {} }

    local ok, err = pcall(function()
        ChatHook.Enable()
        for index, record in ipairs(records) do
            clock = record.time or (clock + 1)
            result.total = result.total + 1

            local entry = { index = index,
                recorded = record.verdict, recordedReason = record.reason }

            if type(record.args) ~= "table" or record.args[1] == nil then
                -- 没有可重放的文本（异常记录）：按放行计入，不进管线
                entry.replay = "skip"
                result.counts.pass = result.counts.pass + 1
            else
                lastDecision = nil
                local returned = { captured(nil, record.event or "CHAT_MSG_SAY",
                    unpack(record.args, 1, 14)) }
                if returned[1] == true then
                    entry.replay = "block"
                    entry.reason = lastDecision and lastDecision.reason or nil
                    entry.reasonKey = lastDecision and lastDecision.reasonKey or nil
                    result.counts.block = result.counts.block + 1
                    if entry.reasonKey then
                        result.reasons[entry.reasonKey] = (result.reasons[entry.reasonKey] or 0) + 1
                    end
                elseif returned[2] ~= nil then
                    entry.replay = "rewrite"
                    entry.text = returned[2]
                    result.counts.rewrite = result.counts.rewrite + 1
                else
                    entry.replay = "pass"
                    result.counts.pass = result.counts.pass + 1
                end
            end

            if entry.replay == entry.recorded then
                result.matches = result.matches + 1
            end
            result.verdicts[result.total] = entry
        end
    end)

    for _, name in ipairs(stubbedNames) do
        _G[name] = saved[name]
    end
    _G.ChatWardenDB = nil

    if not ok then
        error("重放第 " .. (result.total + 1) .. " 条附近出错：" .. tostring(err))
    end
    return result
end

-- 把结果格式化成可 diff 的报告：逐条明细 + 顶部汇总
function M.FormatReport(result)
    local lines = {}
    lines[#lines + 1] = string.format("语料重放：共 %d 条｜拦截 %d（关键词 %d / 分值 %d / 重复 %d / 黑名单 %d / 间隔 %d）｜精简改写 %d｜放行 %d｜与当时判定一致 %d",
        result.total,
        result.counts.block,
        result.reasons.keyword or 0,
        result.reasons.score or 0,
        result.reasons.duplicate or 0,
        result.reasons.blacklist or 0,
        result.reasons.interval or 0,
        result.counts.rewrite,
        result.counts.pass,
        result.matches)
    for _, entry in ipairs(result.verdicts) do
        local recordedText = entry.recorded or "?"
        if entry.recordedReason then
            recordedText = recordedText .. "(" .. entry.recordedReason .. ")"
        end
        local replayText = entry.replay
        if entry.reason then
            replayText = replayText .. "(" .. entry.reason .. ")"
        elseif entry.text then
            replayText = replayText .. "(" .. entry.text .. ")"
        end
        lines[#lines + 1] = string.format("[%d] 重放=%s 记录=%s",
            entry.index, replayText, recordedText)
    end
    return table.concat(lines, "\n")
end

-- 命令行入口：被测试文件 loadfile 时 arg[1] 为空，直接跳过
if arg and arg[1] then
    print(M.FormatReport(M.Replay(M.LoadCorpus(arg[1]))))
end

return M

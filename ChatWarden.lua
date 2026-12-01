-- ChatWarden 引导
local ADDON_NAME, ns = ...

ns.addonName = ADDON_NAME

-- Core 层模块用「局部表 + return 该表」的方式定义（便于离线测试加载），
-- 这里在引导时把它们挂到插件私有表 ns 上，供 API 层使用。
-- Core 文件按 .toc 的加载顺序先于本文件加载，已在各自末尾挂到 ns；
-- 这里的 `or {}` 是兜底，防止某个模块缺失时引导崩溃。
ns.Storage = ns.Storage or {}
ns.KeywordFilter = ns.KeywordFilter or {}
ns.ScoreEngine = ns.ScoreEngine or {}
ns.Behavior = ns.Behavior or {}
ns.Policy = ns.Policy or {}
ns.Blacklist = ns.Blacklist or {}
ns.PlayerRegistry = ns.PlayerRegistry or {}

local logoutFrame = nil

local function printToPlayer(text)
    local frame = DEFAULT_CHAT_FRAME
    if frame then
        frame:AddMessage("|cff33ff99ChatWarden|r: " .. text)
    else
        print("ChatWarden: " .. text)
    end
end

local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

    -- 玩家键值升级为 GUID：旧存档里「按名字存储」的名单条目永远匹配不上，
    -- 直接丢弃并提示用户重新添加。评分记录不丢，观测到该玩家时会自动合并。
    local notice = ns.Locale and ns.Locale.MIGRATE_IDENTITY_NOTICE
    if ns.PlayerRegistry.NormalizeIdentity then
        local dropped = ns.PlayerRegistry.NormalizeIdentity(db)
        if dropped and (dropped.blacklist > 0 or dropped.whitelist > 0) and notice then
            printToPlayer(notice)
        end
    end

    -- 评分状态：每 60 秒清理过期记录，登出前再 flush 一次
    ns.ScoreStore.Start()
    if not logoutFrame then
        logoutFrame = CreateFrame("Frame")
        logoutFrame:SetScript("OnEvent", function(_, event)
            if event == "PLAYER_LOGOUT" then
                ns.ScoreStore.Flush()
            end
        end)
        logoutFrame:RegisterEvent("PLAYER_LOGOUT")
    end

    -- 被拦截的消息写入过滤信息 tab
    ns.ChatHook.OnDecision(function(decision)
        ns.FilteredTab.Write(decision)
    end)

    ns.SettingsPanel.Register()
    ns.ContextMenu.Register()

    -- 预热过滤信息窗口：避免第一次拦截消息时在聊天回调里创建聊天窗
    if db.settings.filteredTabEnabled then
        ns.FilteredTab.Ensure()
    end

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end

EventUtil.ContinueOnAddOnLoaded(ADDON_NAME, onAddonLoaded)

-- ---------- 斜杠命令 ----------

local function printStatus()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    local settings = db.settings
    printToPlayer(string.format("启用=%s 关键词=%s 评分=%s 过滤tab=%s 阈值=%d 半衰期=%d分钟",
        tostring(settings.enabled), tostring(settings.keywordEnabled),
        tostring(settings.scoreEnabled), tostring(settings.filteredTabEnabled),
        settings.threshold, settings.halfLifeMinutes))
    local list = ns.ScoreStore.GetVisibleList(db, ns.ChatHook.Now())
    printToPlayer(string.format("评分记录 %d 条", #list))
    for i = 1, math.min(#list, 5) do
        printToPlayer(string.format("  %s %.1f 分", list[i].name, list[i].score))
    end
end

-- /cw test：跑一组不依赖客户端状态的断言，把结果打印给玩家
local function runSelfCheck()
    local L = ns.Locale
    local passed = 0
    local failures = {}

    local function check(condition, name)
        if condition then
            passed = passed + 1
        else
            failures[#failures + 1] = name
        end
    end

    local ok, err = pcall(function()
        -- 去重：同一条消息（同 lineID + 同频道）只处理一次
        local first = ns.ChatHook.DedupeKey("CHAT_MSG_SAY", "张三", "你好", 1, 0, "综合")
        local again = ns.ChatHook.DedupeKey("CHAT_MSG_SAY", "张三", "你好", 1, 0, "综合")
        local other = ns.ChatHook.DedupeKey("CHAT_MSG_SAY", "张三", "你好", 2, 0, "综合")
        check(first == again, L.SELFCHECK_DEDUPE_SAME)
        check(first ~= other, L.SELFCHECK_DEDUPE_DIFF)

        -- 关键词：默认「包含」模式应命中子串
        local filter = ns.KeywordFilter.New({ ["代练"] = { type = "包含" } })
        check(filter:Match("求代练") ~= nil, L.SELFCHECK_KEYWORD)

        -- 频道分类：公会归入私密类（默认豁免）
        check(ns.Policy.Classify("CHAT_MSG_GUILD") == "private", L.SELFCHECK_POLICY_PRIVATE)

        -- 评分阈值：一条含 QQ 号的消息在低阈值下应被屏蔽
        local engine = ns.ScoreEngine.New()
        ns.ScoreEngine.SetConfig(engine, {
            threshold = 5,
            halfLifeMinutes = 10,
        })
        local entry = { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
        local result = ns.ScoreEngine.Evaluate(engine, entry, { text = "加qq123456" }, 0)
        check(result ~= nil and result.blocked == true, L.SELFCHECK_SCORE_BLOCKED)
    end)
    if not ok then
        failures[#failures + 1] = string.format(L.PLUGIN_ERROR, tostring(err))
    end

    printToPlayer(string.format(L.SELFCHECK_SUMMARY_FMT, passed, #failures))
    for i = 1, #failures do
        printToPlayer(string.format(L.SELFCHECK_FAIL_FMT, failures[i]))
    end
end

local function handleSlash(input)
    local command = string.match(input or "", "^%s*([^%s]+)")
    command = command and string.lower(command) or ""

    if command == "tab" then
        ns.FilteredTab.Toggle()
    elseif command == "status" then
        printStatus()
    elseif command == "reset" then
        local rest = string.match(input or "", "^%s*reset%s+(%S+)")
        if rest == "scores" then
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            db.scores = {}
            ns.SettingsPanel.RebuildLists()
            printToPlayer(ns.Locale.SLASH_RESET_DONE)
        else
            printToPlayer(ns.Locale.SLASH_USAGE_RESET)
        end
    elseif command == "test" then
        runSelfCheck()
    else
        ns.SettingsPanel.Open()
    end
end

SLASH_CHATWARDEN1 = "/cw"
SlashCmdList["CHATWARDEN"] = handleSlash

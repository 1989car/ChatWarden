-- ChatWarden 引导
local ADDON_NAME, ns = ...

ns.addonName = ADDON_NAME

-- 斜杠命令名必须在插件加载时就定下来（onAddonLoaded 可能在本文件执行完之前
-- 就被 EventUtil 立刻回调）。
--
-- 命令名必须避开客户端自带的命令。客户端的 ChatFrameUtil.ImportListToHash
-- 会把每个 SLASH_ 别名同时写进 hash_SlashCmdList 与 hash_ChatTypeInfoList，
-- 后者决定输入框把这条命令当成哪种聊天类型处理。国服客户端的 "/cw" 正是密语
-- 命令（SLASH_WHISPER1）：插件若也占用它，聊天里点击玩家名时客户端发来的
-- "/cw 名字" 就进不了密语模式，只会在输入框里留下一行文字。注册前先扫描
-- 客户端已登记的命令名，挑一个没有被占用的。
local SLASH_COMMAND_CANDIDATES = { "/cwz", "/cwarden", "/chatwarden" }

-- 扫一遍全局里所有 SLASH_* 命令名，收集已占用的（值都是命令字符串）。
-- 客户端自带的命令（/cw、/w、/密语 等）在插件加载前就已经定义好，
-- 所以这一步能把它们挡住。
local function collectTakenSlashTags()
    local taken = {}
    for name, value in pairs(_G) do
        if type(name) == "string"
            and string.sub(name, 1, 6) == "SLASH_"
            and string.sub(name, 1, 15) ~= "SLASH_CHATWARDEN" then
            -- 少数全局在受限状态下可能是机密值，取值会报错，忽略即可
            local ok, text = pcall(function()
                if type(value) == "string" then return value end
                return nil
            end)
            if ok and type(text) == "string" then
                taken[string.upper(text)] = true
            end
        end
    end
    return taken
end

local function pickSlashCommand()
    local taken = collectTakenSlashTags()
    for i = 1, #SLASH_COMMAND_CANDIDATES do
        if not taken[string.upper(SLASH_COMMAND_CANDIDATES[i])] then
            return SLASH_COMMAND_CANDIDATES[i]
        end
    end
    -- 候选都被别的插件占用了：加数字后缀继续找
    local suffix = 2
    while taken[string.upper("/chatwarden" .. suffix)] do
        suffix = suffix + 1
    end
    return "/chatwarden" .. suffix
end

ns.SlashCommand = pickSlashCommand()

-- Core 层模块用「局部表 + return 该表」的方式定义（便于离线测试加载），
-- 这里在引导时把它们挂到插件私有表 ns 上，供 API 层使用。
-- Core 文件按 .toc 的加载顺序先于本文件加载，已在各自末尾挂到 ns；
-- 这里的 `or {}` 是兜底，防止某个模块缺失时引导崩溃。
ns.Storage = ns.Storage or {}
ns.SecretGuard = ns.SecretGuard or {}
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
    -- 引导期唯一一次全量补默认 + 迁移归一化；此后所有读写直接 GetDB。
    local db = ns.Storage.ActiveDB()

    -- 斜杠命令改名提示：只提示一次
    if not db.settings.slashCommandNotice and ns.Locale and ns.Locale.SLASH_RENAMED_NOTICE then
        db.settings.slashCommandNotice = true
        printToPlayer(string.format(ns.Locale.SLASH_RENAMED_NOTICE, ns.SlashCommand))
    end

    -- 记住本次生效的命令名：下次加载若变了（候选被其它插件抢占后换名），
    -- 不能静默——改名提示只在首装出现过一次，老用户早忘了，换了名连备选都想不起来。
    -- 旧存档只有上面的布尔标记，没有本字段：首次对比按 nil 处理，静默补记，不打扰。
    if db.settings.slashCommand ~= ns.SlashCommand then
        local previous = db.settings.slashCommand
        db.settings.slashCommand = ns.SlashCommand
        if previous and ns.Locale and ns.Locale.SLASH_CHANGED_NOTICE_FMT then
            printToPlayer(string.format(ns.Locale.SLASH_CHANGED_NOTICE_FMT,
                ns.SlashCommand, previous))
        end
    end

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
    ns.FilterLog.OnDecision(function(decision)
        ns.FilteredTab.Write(decision)
    end)

    ns.SettingsPanel.Register()
    ns.ContextMenu.Register()

    -- 小地图按钮：左键启停（图标颜色同步），右键打开设置面板
    ns.MinimapButton.Init()

    -- 预热过滤信息窗口：避免第一次拦截消息时在聊天回调里创建聊天窗
    if db.settings.filteredTabEnabled then
        ns.FilteredTab.Ensure()
    end

    if db.settings.enabled then
        ns.ChatHook.Enable()
        -- 管线看门狗：过滤回调被客户端静默跳过（聊天锁定卡死）时给出提示。
        -- 与过滤器同开同关：插件停用时回调不来是正常状态，看门狗必须休眠。
        if ns.PipelineWatchdog then
            ns.PipelineWatchdog.Start()
        end
    end
end

EventUtil.ContinueOnAddOnLoaded(ADDON_NAME, onAddonLoaded)

-- ---------- 斜杠命令 ----------

local function printStatus()
    -- 引导已完成补默认，这里只读
    local db = ns.Storage.GetDB()
    local settings = db.settings
    printToPlayer(string.format("启用=%s 关键词=%s 评分=%s 过滤tab=%s 阈值=%d 半衰期=%s",
        tostring(settings.enabled), tostring(settings.keywordEnabled),
        tostring(settings.scoreEnabled), tostring(settings.filteredTabEnabled),
        settings.threshold, ns.SettingsPanel.FormatHalfLifeText(settings.halfLifeMinutes)))
    -- 机密值计数：过图读图等受限状态收到的消息客户端不给内容，插件只能放行。
    -- 这两个数字用来解释「刚才那几条刷屏为什么没被拦/没被精简」。
    if ns.ChatHook.SecretStats then
        local stats = ns.ChatHook.SecretStats()
        printToPlayer(string.format("机密值消息：整条不可读 %d 条，受限身份 %d 条",
            stats.lockedAll, stats.restrictedSender))
        -- 副本机密暂停计数：受限期间管线整条让路，消息原样放行。
        -- 只在非零时显示，平时不打扰状态输出。
        if stats.suspendedMessages and stats.suspendedMessages > 0 then
            printToPlayer(string.format("副本机密暂停：已放行 %d 条（受限期间不拦不计分）",
                stats.suspendedMessages))
        end
    end
    -- 管线健康：聊天锁定卡死或注册丢失时，过滤在静默失效，这里看得见
    if ns.PipelineWatchdog then
        local incidentInfo = ""
        local wdStats = ns.PipelineWatchdog.GetStats()
        if wdStats.incidents > 0 then
            incidentInfo = string.format("（本次会话失联 %d 次，重注册 %d 次）",
                wdStats.incidents, wdStats.reregisters)
        end
        printToPlayer(string.format(ns.Locale.SLASH_PIPELINE_STATUS_FMT,
            ns.PipelineWatchdog.Describe()) .. incidentInfo)
    end
    -- 语料记录（调试）：状态里带上开关与缓冲占用量
    if ns.RawLog then
        printToPlayer(string.format(ns.Locale.SLASH_RAWLOG_STATUS_FMT,
            tostring(settings.rawLogEnabled), ns.RawLog.Count(db), ns.RawLog.CAPACITY))
    end
    local list = ns.ScoreStore.GetVisibleList(db, ns.ChatHook.Now())
    printToPlayer(string.format("评分记录 %d 条", #list))
    for i = 1, math.min(#list, 5) do
        printToPlayer(string.format("  %s %.1f 分", list[i].name, list[i].score))
    end
end

-- 斜杠命令 test：跑一组不依赖客户端状态的断言，把结果打印给玩家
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

        -- 评分阈值：一条含链接的消息在低阈值下应被屏蔽
        local engine = ns.ScoreEngine.New()
        ns.ScoreEngine.SetConfig(engine, {
            threshold = 3,
            halfLifeMinutes = 10,
        })
        local entry = { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
        local result = ns.ScoreEngine.Evaluate(engine, entry, { text = "详情见 www.example.com" }, 0)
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

-- 语料记录子命令：无参数显示状态，clear 清空缓冲（见 API/RawLog.lua）
local function handleRawLog(subCommand)
    -- 引导已完成补默认；语料写入只动 db.rawLog，不需要全量归一化
    local db = ns.Storage.GetDB()
    if subCommand == "clear" then
        ns.RawLog.Clear(db)
        printToPlayer(ns.Locale.SLASH_RAWLOG_CLEARED)
        return
    end
    if subCommand then
        printToPlayer(string.format(ns.Locale.SLASH_USAGE_RAWLOG, ns.SlashCommand))
        return
    end
    printToPlayer(string.format(ns.Locale.SLASH_RAWLOG_STATUS_FMT,
        tostring(db.settings.rawLogEnabled), ns.RawLog.Count(db), ns.RawLog.CAPACITY))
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
            -- 只清 db.scores，词表与名单不受影响，无需全量归一化
            local db = ns.Storage.GetDB()
            db.scores = {}
            ns.SettingsPanel.RebuildLists()
            printToPlayer(ns.Locale.SLASH_RESET_DONE)
        else
            printToPlayer(string.format(ns.Locale.SLASH_USAGE_RESET, ns.SlashCommand))
        end
    elseif command == "test" then
        runSelfCheck()
    elseif command == "rawlog" then
        handleRawLog(string.match(input or "", "^%s*rawlog%s+(%S+)"))
    else
        ns.SettingsPanel.Open()
    end
end

-- 命令名在文件开头就选好（见顶部的 pickSlashCommand），这里只做注册。
SLASH_CHATWARDEN1 = ns.SlashCommand
SlashCmdList["CHATWARDEN"] = handleSlash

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
ns.Policy = ns.Policy or {}
ns.Blacklist = ns.Blacklist or {}

local logoutFrame = nil

local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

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

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end

EventUtil.ContinueOnAddOnLoaded(ADDON_NAME, onAddonLoaded)

-- ---------- 斜杠命令 ----------

local function printToPlayer(text)
    local frame = DEFAULT_CHAT_FRAME
    if frame then
        frame:AddMessage("|cff33ff99ChatWarden|r: " .. text)
    else
        print("ChatWarden: " .. text)
    end
end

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
            printToPlayer("用法: /cw reset scores")
        end
    elseif command == "test" then
        local ok, err = pcall(function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            local filter = ns.KeywordFilter.New(db.keywords)
            local hit = filter:Match("求代练的联系方式")
            printToPlayer("关键词匹配测试: " .. tostring(hit))
        end)
        if not ok then
            printToPlayer(string.format(ns.Locale.PLUGIN_ERROR, tostring(err)))
        end
    else
        ns.SettingsPanel.Open()
    end
end

SLASH_CHATWARDEN1 = "/cw"
SlashCmdList["CHATWARDEN"] = handleSlash

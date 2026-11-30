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

local function onAddonLoaded()
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)

    if db.settings.enabled then
        ns.ChatHook.Enable()
    end
end

EventUtil.ContinueOnAddOnLoaded(ADDON_NAME, onAddonLoaded)

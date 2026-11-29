-- 存档结构、默认值与版本迁移。不依赖任何游戏 API。
local M = {}

local Storage = M

Storage.CURRENT_VERSION = 1

Storage.BUILTIN_KEYWORDS = {
    "代练", "代打", "带本", "带刷", "工作室", "脚本", "外挂",
    "秒团", "拉人", "招募", "收徒", "出售", "代售", "私聊我",
}

local DEFAULT_CHANNEL_FLAGS = {
    general = true,      -- 综合频道
    zone = true,         -- 其它区域频道（交易、寻求组队等）
    custom = true,       -- 自定义频道
    say = true,          -- 说
    yell = true,         -- 喊
    whisper = true,      -- 密语
}

local DEFAULT_SETTINGS = {
    enabled = true,
    keywordEnabled = true,
    scoreEnabled = true,
    filteredTabEnabled = true,
    threshold = 10,
    halfLifeMinutes = 10,
    exemptFriends = true,
    keywordCountsAsScore = true,
    logLimit = 200,
    channels = DEFAULT_CHANNEL_FLAGS,
}

function Storage.CopyDefaults()
    local copy = {}
    for key, value in pairs(DEFAULT_SETTINGS) do
        if type(value) == "table" then
            local inner = {}
            for k, v in pairs(value) do
                inner[k] = v
            end
            copy[key] = inner
        else
            copy[key] = value
        end
    end
    return copy
end

function Storage.EnsureDefaults(db)
    if type(db) ~= "table" then
        return Storage.EnsureDefaults({})
    end

    db.version = db.version or Storage.CURRENT_VERSION

    if type(db.settings) ~= "table" then
        db.settings = {}
    end
    local defaults = Storage.CopyDefaults()
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            if type(db.settings[key]) ~= "table" then
                db.settings[key] = {}
            end
            for k, v in pairs(value) do
                if db.settings[key][k] == nil then
                    db.settings[key][k] = v
                end
            end
        elseif db.settings[key] == nil then
            db.settings[key] = value
        end
    end

    if type(db.keywords) ~= "table" then
        db.keywords = {}
    end
    if type(db.removedBuiltin) ~= "table" then
        db.removedBuiltin = {}
    end
    if type(db.blacklist) ~= "table" then
        db.blacklist = {}
    end
    if type(db.scores) ~= "table" then
        db.scores = {}
    end
    if type(db.filteredLog) ~= "table" then
        db.filteredLog = {}
    end

    for _, word in ipairs(Storage.BUILTIN_KEYWORDS) do
        if db.keywords[word] == nil and not db.removedBuiltin[word] then
            db.keywords[word] = { type = "包含", builtin = true }
        end
    end

    return db
end

function Storage.GetDB()
    return _G.ChatWardenDB
end

local _, addonNS = ...
if addonNS then
    addonNS.Storage = M
end

return M

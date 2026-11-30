-- 设置菜单：暴雪原生两级折叠结构（父分类 + 子分类）。
--
-- 常规 / 过滤信息 用垂直布局的原生控件；
-- 关键词 / 自动评分 / 黑名单 用画布布局，画布内自建输入框与可滚动列表。
local _, ns = ...

ns.SettingsPanel = ns.SettingsPanel or {}

local SettingsPanel = ns.SettingsPanel

local L = ns.Locale

local category = nil

local ROW_HEIGHT = 26
local CONTENT_WIDTH = 560

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- ---------- 垂直布局的代理设置 ----------

-- 值存放在 db.settings 的指定键上
local function registerToggle(categoryTbl, key, label, tooltip, default)
    local function GetValue()
        local value = db()
        return value.settings[key] and true or false
    end
    local function SetValue(newValue)
        local value = db()
        value.settings[key] = newValue and true or false
        if key == "enabled" then
            if value.settings.enabled then
                ns.ChatHook.Enable()
            else
                ns.ChatHook.Disable()
            end
        end
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_" .. key,
        Settings.VarType.Boolean, label, default, GetValue, SetValue)
    Settings.CreateCheckbox(categoryTbl, setting, tooltip)
    return setting
end

local function registerSlider(categoryTbl, key, label, tooltip, minValue, maxValue, step, default)
    local function GetValue()
        return db().settings[key]
    end
    local function SetValue(newValue)
        db().settings[key] = newValue
    end
    local options = Settings.CreateSliderOptions(minValue, maxValue, step)
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_" .. key,
        Settings.VarType.Number, label, default, GetValue, SetValue)
    Settings.CreateSlider(categoryTbl, setting, options, tooltip)
    return setting
end

local function registerChannelToggle(categoryTbl, key, label)
    local function GetValue()
        return db().settings.channels[key] and true or false
    end
    local function SetValue(newValue)
        db().settings.channels[key] = newValue and true or false
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_CHANNEL_" .. key,
        Settings.VarType.Boolean, label, true, GetValue, SetValue)
    Settings.CreateCheckbox(categoryTbl, setting)
    return setting
end

-- ---------- 画布布局的列表编辑器 ----------

local function createScrollList(parent, name)
    local scroll = CreateFrame("ScrollFrame", name, parent, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -40)
    scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -32, 20)

    local content = CreateFrame("Frame", name .. "Content", scroll)
    content:SetSize(CONTENT_WIDTH, 1)
    scroll:SetScrollChild(content)

    local editBox = CreateFrame("EditBox", name .. "EditBox", parent, "InputBoxTemplate")
    editBox:SetSize(300, 24)
    editBox:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -8)
    editBox:SetAutoFocus(false)

    -- 本客户端没有 SetPlaceholderText，用独立标签代替占位提示
    local hint = editBox:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("LEFT", editBox, "RIGHT", 8, 0)
    hint:SetText("")

    local addButton = CreateFrame("Button", name .. "AddButton", parent, "UIPanelButtonTemplate")
    addButton:SetSize(80, 22)
    addButton:SetPoint("TOPLEFT", editBox, "TOPRIGHT", 8, 0)

    return {
        scroll = scroll,
        content = content,
        editBox = editBox,
        addButton = addButton,
        hint = hint,
        rows = {},
    }
end

-- 行对象按序号复用，避免每次重建列表都新增 Frame
local function acquireRow(list, index)
    local row = list.rows[index]
    if row then
        return row
    end

    row = CreateFrame("Frame", nil, list.content)
    row:SetSize(CONTENT_WIDTH, ROW_HEIGHT)

    local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("LEFT", row, "LEFT", 0, 0)
    label:SetWidth(280)
    label:SetJustifyH("LEFT")

    local right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    right:SetPoint("LEFT", label, "RIGHT", 10, 0)
    right:SetWidth(190)
    right:SetJustifyH("LEFT")

    local remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    remove:SetSize(56, 20)
    remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    remove:SetText(L.BUTTON_REMOVE)

    row.label = label
    row.right = right
    row.remove = remove
    list.rows[index] = row
    return row
end

local function placeRow(list, index, text, rightText, onRemove)
    local row = acquireRow(list, index)
    row.label:SetText(text)
    row.right:SetText(rightText or "")
    row.remove:SetScript("OnClick", onRemove)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", list.content, "TOPLEFT", 0, -((index - 1) * ROW_HEIGHT))
    row:Show()
    return row
end

local function finishRows(list, count)
    for i = count + 1, #list.rows do
        list.rows[i]:Hide()
    end
    list.content:SetHeight(math.max(count * ROW_HEIGHT, 1))
end

-- ---------- 三个列表子分类的注册 ----------

local function createListCategory(categoryTbl, globalName, title)
    local frame = CreateFrame("Frame", globalName, UIParent)
    frame:SetSize(600, 420)
    frame.OnRefresh = function()
        SettingsPanel.RebuildLists()
    end
    local subcategory = Settings.RegisterCanvasLayoutSubcategory(categoryTbl, frame, title)
    return subcategory, frame
end

-- ---------- 注册 ----------

function SettingsPanel.Register()
    if category then
        return category
    end

    category = Settings.RegisterVerticalLayoutCategory(L.ADDON_NAME)

    -- 子分类：常规
    local general = Settings.RegisterVerticalLayoutSubcategory(category, L.CATEGORY_GENERAL)

    registerToggle(general, "enabled", L.TOGGLE_ENABLED, L.TOGGLE_ENABLED_TOOLTIP, true)
    registerToggle(general, "keywordEnabled", L.TOGGLE_KEYWORD, L.TOGGLE_KEYWORD_TOOLTIP, true)
    registerToggle(general, "scoreEnabled", L.TOGGLE_SCORE, L.TOGGLE_SCORE_TOOLTIP, true)
    registerToggle(general, "filteredTabEnabled", L.TOGGLE_FILTERED_TAB, L.TOGGLE_FILTERED_TAB_TOOLTIP, true)
    registerToggle(general, "exemptFriends", L.TOGGLE_EXEMPT_FRIENDS, L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP, true)
    registerToggle(general, "keywordCountsAsScore", L.TOGGLE_KEYWORD_COUNTS, L.TOGGLE_KEYWORD_COUNTS_TOOLTIP, true)

    registerSlider(general, "threshold", L.SLIDER_THRESHOLD, L.SLIDER_THRESHOLD_TOOLTIP, 5, 50, 1, 10)
    registerSlider(general, "halfLifeMinutes", L.SLIDER_HALF_LIFE, L.SLIDER_HALF_LIFE_TOOLTIP, 1, 60, 1, 10)
    registerSlider(general, "logLimit", L.SLIDER_LOG_LIMIT, L.SLIDER_LOG_LIMIT_TOOLTIP, 50, 500, 10, 200)

    registerChannelToggle(general, "general", L.CHANNEL_GENERAL)
    registerChannelToggle(general, "zone", L.CHANNEL_ZONE)
    registerChannelToggle(general, "custom", L.CHANNEL_CUSTOM)
    registerChannelToggle(general, "say", L.CHANNEL_SAY)
    registerChannelToggle(general, "yell", L.CHANNEL_YELL)
    registerChannelToggle(general, "whisper", L.CHANNEL_WHISPER)

    -- 子分类：过滤信息
    local filtered = Settings.RegisterVerticalLayoutSubcategory(category, L.CATEGORY_FILTERED)
    local clearSetting = Settings.RegisterProxySetting(filtered, "CHATWARDEN_CLEAR_LOG",
        Settings.VarType.Boolean, L.BUTTON_CLEAR, false,
        function() return false end,
        function()
            ns.FilteredTab.Clear()
        end)
    Settings.CreateCheckbox(filtered, clearSetting, L.BUTTON_CLEAR)

    -- 子分类：关键词 / 自动评分 / 黑名单（画布布局）
    SettingsPanel.keywordCategory, SettingsPanel.keywordFrame =
        createListCategory(category, "ChatWardenKeywordsFrame", L.CATEGORY_KEYWORDS)
    SettingsPanel.scoresCategory, SettingsPanel.scoresFrame =
        createListCategory(category, "ChatWardenScoresFrame", L.CATEGORY_SCORES)
    SettingsPanel.blacklistCategory, SettingsPanel.blacklistFrame =
        createListCategory(category, "ChatWardenBlacklistFrame", L.CATEGORY_BLACKLIST)

    Settings.RegisterAddOnCategory(category)

    SettingsPanel.RebuildLists()
    return category
end

function SettingsPanel.Open()
    if not category then
        SettingsPanel.Register()
    end
    if category then
        Settings.OpenToCategory(category:GetID())
    end
end

-- ---------- 列表重建 ----------

local function rebuildKeywords(current)
    local list = SettingsPanel.keywordList
    if not list then
        list = createScrollList(SettingsPanel.keywordFrame, "ChatWardenKeywordList")
        list.addButton:SetText(L.BUTTON_ADD)
        list.hint:SetText(L.INPUT_PLACEHOLDER_KEYWORD)

        local function addKeyword()
            local text = list.editBox:GetText()
            if type(text) ~= "string" or text == "" then
                return
            end
            local value = db()
            value.keywords[text] = value.keywords[text] or { type = "包含", builtin = false }
            list.editBox:SetText("")
            SettingsPanel.RebuildLists()
        end
        list.addButton:SetScript("OnClick", addKeyword)
        list.editBox:SetScript("OnEnterPressed", function()
            addKeyword()
        end)
        SettingsPanel.keywordList = list
    end

    local names = {}
    for name in pairs(current.keywords) do
        names[#names + 1] = name
    end
    table.sort(names)

    for i, name in ipairs(names) do
        local entry = current.keywords[name]
        if type(entry) == "table" then
            local rightText = entry.builtin and (tostring(entry.type) .. "（内置）") or tostring(entry.type)
            placeRow(list, i, name, rightText, function()
                local value = db()
                if entry.builtin then
                    value.removedBuiltin[name] = true
                end
                value.keywords[name] = nil
                SettingsPanel.RebuildLists()
            end)
        end
    end
    finishRows(list, #names)
end

local function rebuildScores(current)
    local list = SettingsPanel.scoreList
    if not list then
        list = createScrollList(SettingsPanel.scoresFrame, "ChatWardenScoreList")
        list.editBox:Hide()
        list.hint:SetText("")
        list.addButton:SetText(L.BUTTON_RESET_SCORES)
        list.addButton:SetScript("OnClick", function()
            local value = db()
            value.scores = {}
            SettingsPanel.RebuildLists()
        end)
        SettingsPanel.scoreList = list
    end

    local entries = ns.ScoreStore.GetVisibleList(current, ns.ChatHook.Now())
    for i, item in ipairs(entries) do
        local reasonNames = {}
        for kind in pairs(item.reasons or {}) do
            reasonNames[#reasonNames + 1] = L.SIGNAL_NAMES[kind] or kind
        end
        table.sort(reasonNames)

        local rightText = string.format(L.LIST_SCORE_ONLY_FORMAT, item.score)
        if #reasonNames > 0 then
            rightText = rightText .. "  " .. string.format(L.LIST_REASON_FORMAT, table.concat(reasonNames, "、"))
        end
        placeRow(list, i, item.name, rightText, function()
            local value = db()
            value.scores[item.key] = nil
            SettingsPanel.RebuildLists()
        end)
    end
    finishRows(list, #entries)
end

local function rebuildBlacklist(current)
    local list = SettingsPanel.blacklistList
    if not list then
        list = createScrollList(SettingsPanel.blacklistFrame, "ChatWardenBlacklistList")
        list.addButton:SetText(L.BUTTON_ADD)
        list.hint:SetText(L.INPUT_PLACEHOLDER_PLAYER)

        local function addPlayer()
            local text = list.editBox:GetText()
            if type(text) ~= "string" or text == "" then
                return
            end
            local value = db()
            value.blacklist[string.lower(text)] = { name = text, addedAt = ns.ChatHook.Now() }
            list.editBox:SetText("")
            SettingsPanel.RebuildLists()
        end
        list.addButton:SetScript("OnClick", addPlayer)
        list.editBox:SetScript("OnEnterPressed", function()
            addPlayer()
        end)
        SettingsPanel.blacklistList = list
    end

    local entries = ns.Blacklist.New(current.blacklist):List()
    for i, entry in ipairs(entries) do
        placeRow(list, i, entry.name, entry.key, function()
            local value = db()
            value.blacklist[entry.key] = nil
            SettingsPanel.RebuildLists()
        end)
    end
    finishRows(list, #entries)
end

function SettingsPanel.RebuildLists()
    if not SettingsPanel.keywordFrame then
        return
    end

    local current = db()
    rebuildKeywords(current)
    rebuildScores(current)
    rebuildBlacklist(current)
end

-- 设置菜单：暴雪原生结构（父分类 + 子分类）。
--
-- 常规项（开关 / 滑块 / 频道开关）直接注册在父分类上——
-- 在设置菜单点击「ChatWarden」显示的就是这些内容，没有额外的「常规」子分类；
-- 过滤信息 用垂直布局的原生控件；
-- 关键词 / 自动评分 / 黑名单 / 白名单 用画布布局，画布内自建输入框与可滚动列表。
local _, ns = ...

ns.SettingsPanel = ns.SettingsPanel or {}

local SettingsPanel = ns.SettingsPanel

local L = ns.Locale

local category = nil

local ROW_HEIGHT = 26
local CONTENT_WIDTH = 560
-- 行内列宽：名称 200 + 右侧信息 150 + 两个按钮（44+64）与一处 4px 间距 = 462，不超过 560
local LABEL_WIDTH = 200
local RIGHT_WIDTH = 150
local BUTTON_WIDTH_TEXT = 44     -- 删除
-- 「黑名单」是三字文案，44px 的宽度在简中客户端的 ARKai_T 15px 字体下会溢出。
local BUTTON_WIDTH_ACTION = 64   -- 黑名单
local BUTTON_GAP = 4

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- 玩家键 → GUID。GUID 键本身就是 GUID；「name:」开头的名字键没有 GUID。
local function guidOf(value, key)
    if not ns.PlayerRegistry or type(key) ~= "string" then
        return nil
    end
    local record = ns.PlayerRegistry.Get(value, key)
    if record and record.guid then
        return record.guid
    end
    if string.sub(key, 1, 5) ~= "name:" and ns.PlayerRegistry.IsPlayerKey(key) then
        return key
    end
    return nil
end

-- 把输入框里的名字解析成一个可入名单的玩家键。
-- 返回 pid、显示名、错误码（nil 表示成功）：
--   unknown   —— 没见过这个名字，无法定位到具体角色
--   ambiguous —— 同名但分属不同服务器，需要用户补服务器名
local function resolvePlayerInput(value, text)
    if not ns.PlayerRegistry then
        return nil, nil, "unknown"
    end
    local resolved = ns.PlayerRegistry.Resolve(value, text)
    if resolved.status ~= "ok" then
        return nil, nil, resolved.status
    end
    local record = resolved.record
    local displayName = (record and record.fullName) or text
    return resolved.pid, displayName, nil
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

-- 原生 MinimalSliderWithSteppers 的标签枚举顺序是 Left / Right / Top / Min / Max，
-- Right 的取值是 2；数值显示在滑块右侧。
local SLIDER_LABEL_RIGHT = 2

-- 滑块数值取整后按给定格式串显示
local function sliderValueFormatter(format)
    return function(value)
        return string.format(format, math.floor(value + 0.5))
    end
end

local function registerSlider(categoryTbl, key, label, tooltip, minValue, maxValue, step, default, formatValue)
    local function GetValue()
        return db().settings[key]
    end
    local function SetValue(newValue)
        db().settings[key] = newValue
    end
    local options = Settings.CreateSliderOptions(minValue, maxValue, step)
    if formatValue then
        -- 不设 formatter 时原生滑块右侧什么都不显示：
        -- MinimalSliderWithSteppersMixin:FormatValue 在没有 formatters 时直接返回。
        options:SetLabelFormatter(SLIDER_LABEL_RIGHT, formatValue)
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_" .. key,
        Settings.VarType.Number, label, default, GetValue, SetValue)
    local initializer = Settings.CreateSlider(categoryTbl, setting, options, tooltip)
    -- 设置值被外部改动（设置面板的「恢复默认值」）时重新格式化右侧数值：
    -- 滑块自己的 SetValue 不触发 OnValueChanged，暴雪靠这个标记补一次刷新。
    if initializer and initializer.GetData then
        initializer:GetData().reinitializeOnValueChanged = true
    end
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

    -- 空列表提示：列表没有内容时显示在 content 顶部
    local emptyText = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyText:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    emptyText:SetText("")
    emptyText:Hide()

    return {
        scroll = scroll,
        content = content,
        editBox = editBox,
        addButton = addButton,
        hint = hint,
        emptyText = emptyText,
        rows = {},
    }
end

local function createRowButton(row, text, width)
    local button = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    button:SetSize(width, 20)
    button:SetText(text)
    button:Hide()
    return button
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
    label:SetWidth(LABEL_WIDTH)
    label:SetJustifyH("LEFT")

    local right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    right:SetPoint("LEFT", label, "RIGHT", 10, 0)
    right:SetWidth(RIGHT_WIDTH)
    right:SetJustifyH("LEFT")

    -- 按钮在行右侧从右往左依次为：删除、黑名单。
    -- 关键词与白名单列表只用到「删除」，其余由 placeRow 隐藏。
    local remove = createRowButton(row, L.BUTTON_REMOVE, BUTTON_WIDTH_TEXT)
    remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)

    local blacklist = createRowButton(row, L.BUTTON_BLACKLIST, BUTTON_WIDTH_ACTION)
    blacklist:SetPoint("RIGHT", remove, "LEFT", -BUTTON_GAP, 0)

    row.label = label
    row.right = right
    row.remove = remove
    row.blacklist = blacklist
    list.rows[index] = row
    return row
end

-- 行内按钮的字段名，顺序与从右往左的排布一致
local ROW_BUTTONS = { "remove", "blacklist" }

-- actions = { remove = fn, blacklist = fn, down = fn, up = fn }
-- 未提供回调的按钮一律隐藏，这样同一套行对象能同时服务三个列表。
local function placeRow(list, index, text, rightText, actions)
    local row = acquireRow(list, index)
    row.label:SetText(text)
    row.right:SetText(rightText or "")

    actions = actions or {}
    for i = 1, #ROW_BUTTONS do
        local button = row[ROW_BUTTONS[i]]
        local handler = actions[ROW_BUTTONS[i]]
        button:SetScript("OnClick", handler)
        if handler then
            button:Show()
        else
            button:Hide()
        end
    end

    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", list.content, "TOPLEFT", 0, -((index - 1) * ROW_HEIGHT))
    row:Show()
    return row
end

local function finishRows(list, count, emptyMessage)
    for i = count + 1, #list.rows do
        list.rows[i]:Hide()
    end
    if count == 0 and emptyMessage then
        list.emptyText:SetText(emptyMessage)
        list.emptyText:Show()
    else
        list.emptyText:Hide()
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

    -- 常规项直接注册在父分类上：点击「ChatWarden」显示的就是这些开关与滑块。
    registerToggle(category, "enabled", L.TOGGLE_ENABLED, L.TOGGLE_ENABLED_TOOLTIP, true)
    registerToggle(category, "keywordEnabled", L.TOGGLE_KEYWORD, L.TOGGLE_KEYWORD_TOOLTIP, true)
    registerToggle(category, "scoreEnabled", L.TOGGLE_SCORE, L.TOGGLE_SCORE_TOOLTIP, true)
    registerToggle(category, "filteredTabEnabled", L.TOGGLE_FILTERED_TAB, L.TOGGLE_FILTERED_TAB_TOOLTIP, true)
    registerToggle(category, "exemptFriends", L.TOGGLE_EXEMPT_FRIENDS, L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP, true)
    registerToggle(category, "condenseEnabled", L.TOGGLE_CONDENSE, L.TOGGLE_CONDENSE_TOOLTIP, false)

    registerSlider(category, "threshold", L.SLIDER_THRESHOLD, L.SLIDER_THRESHOLD_TOOLTIP, 5, 50, 1, 20,
        sliderValueFormatter(L.SLIDER_VALUE_THRESHOLD))
    registerSlider(category, "halfLifeMinutes", L.SLIDER_HALF_LIFE, L.SLIDER_HALF_LIFE_TOOLTIP, 1, 60, 1, 30,
        sliderValueFormatter(L.SLIDER_VALUE_HALF_LIFE))
    registerSlider(category, "logLimit", L.SLIDER_LOG_LIMIT, L.SLIDER_LOG_LIMIT_TOOLTIP, 50, 500, 10, 200,
        sliderValueFormatter(L.SLIDER_VALUE_LOG_LIMIT))
    registerSlider(category, "minIntervalSamePlayer", L.SLIDER_MIN_INTERVAL, L.SLIDER_MIN_INTERVAL_TOOLTIP,
        0, 60, 1, 3, sliderValueFormatter(L.SLIDER_VALUE_MIN_INTERVAL))

    registerChannelToggle(category, "general", L.CHANNEL_GENERAL)
    registerChannelToggle(category, "zone", L.CHANNEL_ZONE)
    registerChannelToggle(category, "custom", L.CHANNEL_CUSTOM)
    registerChannelToggle(category, "say", L.CHANNEL_SAY)
    registerChannelToggle(category, "yell", L.CHANNEL_YELL)
    registerChannelToggle(category, "whisper", L.CHANNEL_WHISPER)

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
    SettingsPanel.whitelistCategory, SettingsPanel.whitelistFrame =
        createListCategory(category, "ChatWardenWhitelistFrame", L.CATEGORY_WHITELIST)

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
            -- 词表变了：让热路径重编关键词匹配器
            ns.Storage.BumpKeywordsVersion(value)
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
        -- 数字键不是关键词名（旧版数组形态存档的残留）：
        -- 混进排序就会报 "attempt to compare string with number"，直接跳过。
        if type(name) == "string" then
            names[#names + 1] = name
        end
    end
    table.sort(names)

    for i, name in ipairs(names) do
        local entry = current.keywords[name]
        if type(entry) == "table" then
            -- 右侧显示「匹配模式 · 拦截」，内置词再追加标记。
            -- 词表里只有拦截一种动作：命中即拦，评分交给行为信号。
            local rightText = tostring(entry.type) .. " · " .. L.ACTION_BLOCK
            if entry.builtin then
                rightText = rightText .. L.LIST_KEYWORD_BUILTIN_SUFFIX
            end

            placeRow(list, i, name, rightText, {
                remove = function()
                    local value = db()
                    if entry.builtin then
                        value.removedBuiltin[name] = true
                    end
                    value.keywords[name] = nil
                    -- 词表变了：让热路径重编关键词匹配器
                    ns.Storage.BumpKeywordsVersion(value)
                    SettingsPanel.RebuildLists()
                end,
            })
        end
    end
    finishRows(list, #names, L.LIST_EMPTY_KEYWORDS)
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
        placeRow(list, i, item.name, rightText, {
            remove = function()
                local value = db()
                value.scores[item.key] = nil
                SettingsPanel.RebuildLists()
            end,
            blacklist = function()
                local value = db()
                value.blacklist[item.key] = {
                    name = item.name,
                    fullName = item.name,
                    guid = guidOf(value, item.key),
                    addedAt = ns.ChatHook.Now(),
                }
                SettingsPanel.RebuildLists()
            end,
        })
    end
    finishRows(list, #entries, L.LIST_EMPTY_SCORES)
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
            local pid, displayName, err = resolvePlayerInput(value, text)
            if not pid then
                -- 名单只按精确身份命中：定位不到具体角色时宁可不加，
                -- 也不要加一条「可能命中很多人」的条目。
                if err == "ambiguous" then
                    list.hint:SetText(L.INPUT_PLAYER_AMBIGUOUS)
                else
                    list.hint:SetText(L.INPUT_PLAYER_UNRESOLVED)
                end
                return
            end
            value.blacklist[pid] = {
                name = displayName,
                fullName = displayName,
                guid = guidOf(value, pid),
                addedAt = ns.ChatHook.Now(),
            }
            list.editBox:SetText("")
            list.hint:SetText(L.INPUT_PLACEHOLDER_PLAYER)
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
        -- 右侧说明这条记录绑定的是身份（GUID）还是仅仅一个名字。
        placeRow(list, i, entry.fullName or entry.name,
            entry.guid and L.LIST_IDENTITY_BOUND or L.LIST_IDENTITY_NAME, {
            remove = function()
                local value = db()
                value.blacklist[entry.key] = nil
                SettingsPanel.RebuildLists()
            end,
        })
    end
    finishRows(list, #entries, L.LIST_EMPTY_BLACKLIST)
end

-- 白名单与黑名单同规则：只认精确身份。
-- 列表里同时显示显示名与身份类型，让用户一眼看出这条记录认的是谁。
local function rebuildWhitelist(current)
    local list = SettingsPanel.whitelistList
    if not list then
        list = createScrollList(SettingsPanel.whitelistFrame, "ChatWardenWhitelistList")
        list.addButton:SetText(L.BUTTON_ADD)
        list.hint:SetText(L.INPUT_WHITELIST_HINT)

        local function addPlayer()
            local text = list.editBox:GetText()
            if type(text) ~= "string" or text == "" then
                return
            end
            local value = db()
            local pid, displayName, err = resolvePlayerInput(value, text)
            if not pid then
                if err == "ambiguous" then
                    list.hint:SetText(L.INPUT_PLAYER_AMBIGUOUS)
                else
                    list.hint:SetText(L.INPUT_PLAYER_UNRESOLVED)
                end
                return
            end
            value.whitelist[pid] = {
                name = displayName,
                fullName = displayName,
                guid = guidOf(value, pid),
                addedAt = ns.ChatHook.Now(),
            }
            list.editBox:SetText("")
            list.hint:SetText(L.INPUT_WHITELIST_HINT)
            SettingsPanel.RebuildLists()
        end
        list.addButton:SetScript("OnClick", addPlayer)
        list.editBox:SetScript("OnEnterPressed", function()
            addPlayer()
        end)
        SettingsPanel.whitelistList = list
    end

    local entries = ns.Blacklist.New(current.whitelist or {}):List()
    for i, entry in ipairs(entries) do
        placeRow(list, i, entry.fullName or entry.name,
            entry.guid and L.LIST_IDENTITY_BOUND or L.LIST_IDENTITY_NAME, {
            remove = function()
                local value = db()
                value.whitelist[entry.key] = nil
                SettingsPanel.RebuildLists()
            end,
        })
    end
    finishRows(list, #entries, L.LIST_EMPTY_WHITELIST)
end

function SettingsPanel.RebuildLists()
    if not SettingsPanel.keywordFrame then
        return
    end

    local current = db()
    rebuildKeywords(current)
    rebuildScores(current)
    rebuildBlacklist(current)
    rebuildWhitelist(current)
end

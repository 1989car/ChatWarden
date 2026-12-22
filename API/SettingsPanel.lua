-- 设置菜单：暴雪原生结构（父分类 + 子分类）。
--
-- 常规项（开关 / 滑块 / 频道开关）直接注册在父分类上——
-- 在设置菜单点击「ChatWarden」显示的就是这些内容，没有额外的「常规」子分类；
-- 过滤信息 / 关键词 / 自动评分 / 黑名单 / 白名单 用画布布局，
-- 画布内自建控件与可滚动列表。
local _, ns = ...

ns.SettingsPanel = ns.SettingsPanel or {}

local SettingsPanel = ns.SettingsPanel

local L = ns.Locale

local category = nil

local ROW_HEIGHT = 26
-- 画布子分类由暴雪拉伸到 settingsCanvas（默认 665px 宽），
-- 滚动区右边再留 32px 给滚动条，所以列表可视宽度约 633px。
-- 这里是兜底值：面板还没测量到宽度时先按它排。
local CONTENT_WIDTH = 633
-- 名字列宽度：按列表里最长的名字测量，超出上限就截断成「…」。
local LABEL_WIDTH_MAX = 150
local LABEL_WIDTH_MIN = 40
-- 中间列（分值 + 触发理由）的最小宽度：名字列太长时先给它让位。
local MIDDLE_WIDTH_MIN = 140
-- 名字列与中间列之间、中间列与按钮组之间的间距
local COLUMN_GAP = 8
local BUTTON_WIDTH_TEXT = 44     -- 删除
-- 「黑名单」是三字文案，44px 的宽度在简中客户端的 ARKai_T 15px 字体下会溢出。
local BUTTON_WIDTH_ACTION = 64   -- 黑名单
local BUTTON_GAP = 4

local function db()
    -- 引导（ADDON_LOADED）已完成字段补齐与迁移归一化，读路径直接取库即可；
    -- 词表写入的缓存失效由 Storage.SetKeyword / RemoveKeyword 负责。
    return ns.Storage.GetDB()
end

-- 名单的解析、增删、条目构造全部收在 Core/ListEditor：
-- 这个文件只负责画列表、收输入、把动作转交给 ListEditor，再刷新显示。

-- ---------- 垂直布局的代理设置 ----------

-- 应用「启用插件」开关：写存档 + 启停聊天过滤器 + 同步小地图按钮颜色。
-- 设置面板的复选框与小地图左键共用这一个入口，保证两条路径行为一致。
function SettingsPanel.SetEnabled(newValue)
    local value = db()
    value.settings.enabled = newValue and true or false
    if value.settings.enabled then
        ns.ChatHook.Enable()
        -- 看门狗与过滤器同开同关：插件停用时回调不来是正常状态
        if ns.PipelineWatchdog then
            ns.PipelineWatchdog.Start()
        end
    else
        ns.ChatHook.Disable()
        if ns.PipelineWatchdog then
            ns.PipelineWatchdog.Stop()
        end
    end
    if ns.MinimapButton then
        ns.MinimapButton.Refresh()
    end
end

-- 值存放在 db.settings 的指定键上
local function registerToggle(categoryTbl, key, label, tooltip, default)
    local function GetValue()
        local value = db()
        return value.settings[key] and true or false
    end
    local function SetValue(newValue)
        if key == "enabled" then
            SettingsPanel.SetEnabled(newValue)
            return
        end
        db().settings[key] = newValue and true or false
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

-- 半衰期的统一显示：整小时以小时计（7200 → 「120 小时」），其余分钟（30 → 「30 分钟」），
-- 整天以天计（1440 → 「1 天」）。滑块与 /cwz status 共用这一份，量程上限 14 天。
function SettingsPanel.FormatHalfLifeText(value)
    local minutes = math.floor((tonumber(value) or 0) + 0.5)
    if minutes >= 1440 and minutes % 1440 == 0 then
        return string.format(L.SLIDER_VALUE_HALF_LIFE_DAYS, minutes / 1440)
    end
    if minutes >= 60 and minutes % 60 == 0 then
        return string.format(L.SLIDER_VALUE_HALF_LIFE_HOURS, minutes / 60)
    end
    return string.format(L.SLIDER_VALUE_HALF_LIFE, minutes)
end

-- ---------- 半衰期滑块的非均匀档位 ----------
-- 原生滑块只支持均匀步进，这里走「档位」映射：底层滑块范围 1..#HALF_LIFE_STOPS、
-- 步进 1（模板 obeyStepOnDrag=true，拖动自动吸附档位），GetValue/SetValue 在
-- 档位号与真实分钟数之间转换。调节节奏：1 小时内每档 1 分钟，
-- 1–24 小时每档 1 小时，再往上每档 1 天（上限 14 天 = 20160 分钟）。
local HALF_LIFE_STOPS = {}
for minutes = 1, 60 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = minutes
end
for hours = 2, 24 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = hours * 60
end
for days = 2, 14 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = days * 1440
end

-- 存储的分钟数 → 滑块档位号。取最近档位；同为最近时取较大一档（四舍五入口径）。
-- 旧档位之外的历史存档值（如 90 分钟）会在下次拖动时吸附到最近档位。
function SettingsPanel.HalfLifeMinutesToPosition(minutes)
    minutes = math.floor((tonumber(minutes) or 0) + 0.5)
    local best = 1
    for index = 1, #HALF_LIFE_STOPS do
        if math.abs(HALF_LIFE_STOPS[index] - minutes) <= math.abs(HALF_LIFE_STOPS[best] - minutes) then
            best = index
        end
    end
    return best
end

-- 滑块档位号 → 存储的分钟数。拖动可能给出小数，先取整再夹回范围。
function SettingsPanel.HalfLifePositionToMinutes(position)
    local index = math.floor((tonumber(position) or 1) + 0.5)
    if index < 1 then
        index = 1
    elseif index > #HALF_LIFE_STOPS then
        index = #HALF_LIFE_STOPS
    end
    return HALF_LIFE_STOPS[index]
end

-- formatValue：滑块右侧的数值格式化（收滑块原始值）。
-- toStorage / fromStorage：可选的存储转换钩子，滑块值 → 存档值 / 存档值 → 滑块值
-- （半衰期的档位映射用）。staticLabels：两端的静态标签（Label 枚举 4 = Min、5 = Max，
-- 不注册就不显示）。
local function registerSlider(categoryTbl, key, label, tooltip, minValue, maxValue, step, default,
        formatValue, toStorage, fromStorage, staticLabels)
    local function GetValue()
        local stored = db().settings[key]
        if fromStorage then
            return fromStorage(stored)
        end
        return stored
    end
    local function SetValue(newValue)
        if toStorage then
            newValue = toStorage(newValue)
        end
        db().settings[key] = newValue
    end
    local options = Settings.CreateSliderOptions(minValue, maxValue, step)
    if formatValue then
        -- 不设 formatter 时原生滑块右侧什么都不显示：
        -- MinimalSliderWithSteppersMixin:FormatValue 在没有 formatters 时直接返回。
        options:SetLabelFormatter(SLIDER_LABEL_RIGHT, formatValue)
    end
    if staticLabels then
        for labelType, text in pairs(staticLabels) do
            options:SetLabelFormatter(labelType, text)
        end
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

-- 频道开关的重置默认值，从 Storage 取，不写死：频道默认值改动时这里自动跟随。
-- 独立成函数是因为离线测试覆盖不到 Register 本体（需要游戏 API），
-- 而 CopyDefaults 返回的就是 settings 内容表本身，不包 .settings 一层——
-- 这层形状曾在真机上炸过（attempt to index field 'settings'），离线断言锁住它。
function SettingsPanel.ChannelDefault(key)
    return ns.Storage.CopyDefaults().channels[key] and true or false
end

local function registerChannelToggle(categoryTbl, key, label)
    local function GetValue()
        return db().settings.channels[key] and true or false
    end
    local function SetValue(newValue)
        db().settings.channels[key] = newValue and true or false
    end
    local setting = Settings.RegisterProxySetting(categoryTbl, "CHATWARDEN_CHANNEL_" .. key,
        Settings.VarType.Boolean, label, SettingsPanel.ChannelDefault(key), GetValue, SetValue)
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

-- 文本测量：用一块隐藏的 FontString 量出文字的自然宽度（不换行）。
local textMeasurers = {}
local function measureText(text, template)
    local fs = textMeasurers[template]
    if not fs then
        fs = CreateFrame("Frame"):CreateFontString(nil, "OVERLAY", template)
        fs:Hide()
        textMeasurers[template] = fs
    end
    fs:SetWordWrap(false)
    fs:SetText(text or "")
    return fs:GetStringWidth()
end

-- 行对象按序号复用，避免每次重建列表都新增 Frame
local function acquireRow(list, index)
    local row = list.rows[index]
    if row then
        return row
    end

    row = CreateFrame("Frame", nil, list.content)
    row:SetHeight(ROW_HEIGHT)
    -- 行宽跟随内容宽度：左右各锚一条，列表可视宽度变了行也跟着变。
    row:SetPoint("TOPLEFT", list.content, "TOPLEFT", 0, 0)
    row:SetPoint("TOPRIGHT", list.content, "TOPRIGHT", 0, 0)

    local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("LEFT", row, "LEFT", 0, 0)
    label:SetJustifyH("LEFT")
    -- 单行显示：放不下时引擎自己截断成「…」。
    -- 不这么设的话长文字会换行，26px 的行高压不住第二行，字会叠到下一行上。
    label:SetWordWrap(true)
    label:SetMaxLines(1)

    local right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    right:SetPoint("LEFT", label, "RIGHT", COLUMN_GAP, 0)
    right:SetJustifyH("LEFT")
    right:SetWordWrap(true)
    right:SetMaxLines(1)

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
    local layout = list.layout
    row.label:SetWidth(layout.labelWidth)
    row.right:SetWidth(layout.middleWidth)
    -- 每次渲染都重申「单行」：行对象是复用的，规则写在渲染里才不会因为
    -- 换了代码而保留旧的换行行为。
    row.label:SetWordWrap(true)
    row.label:SetMaxLines(1)
    row.right:SetWordWrap(true)
    row.right:SetMaxLines(1)
    row.label:SetText(text or "")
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
    row:SetPoint("TOPRIGHT", list.content, "TOPRIGHT", 0, -((index - 1) * ROW_HEIGHT))
    row:Show()
    return row
end

-- 一批行的排版：
--   名字列 | 中间列（分值 + 触发理由） | 按钮组
-- 名字列按本批最长的名字测量（封顶 LABEL_WIDTH_MAX），
-- 中间列拿走剩下的全部空间，按钮组永远贴在行的最右端。
-- rows = { { text = 名字, rightText = 中间信息, actions = { remove = fn, blacklist = fn } } }
local function renderRows(list, rows)
    -- 列表可视宽度：滚动区宽度（滚动条在滚动区外侧 6px 处，不占内容宽度）。
    local width = list.scroll:GetWidth()
    if not width or width < 1 then
        width = CONTENT_WIDTH
    end
    width = math.floor(width)
    list.content:SetWidth(width)

    -- 按钮组宽度：这一批里出现过的按钮都算上，同一批的行保持一致。
    local buttonsWidth = 0
    for i = 1, #rows do
        local actions = rows[i].actions
        if actions then
            local w = 0
            if actions.remove then
                w = w + BUTTON_WIDTH_TEXT
            end
            if actions.blacklist then
                if w > 0 then
                    w = w + BUTTON_GAP
                end
                w = w + BUTTON_WIDTH_ACTION
            end
            if w > buttonsWidth then
                buttonsWidth = w
            end
        end
    end

    -- 名字列：取最长名字的宽度，留 4px 余量后封顶
    local labelWidth = 0
    for i = 1, #rows do
        local w = measureText(rows[i].text, "GameFontNormal")
        if w > labelWidth then
            labelWidth = w
        end
    end
    labelWidth = math.min(labelWidth + 4, LABEL_WIDTH_MAX)

    -- 名字列与中间列一起分剩下的宽度；中间列不能窄于 MIDDLE_WIDTH_MIN。
    local available = width - (2 * COLUMN_GAP) - buttonsWidth
    local maxLabelWidth = available - MIDDLE_WIDTH_MIN
    if labelWidth > maxLabelWidth then
        labelWidth = maxLabelWidth
    end
    if labelWidth < LABEL_WIDTH_MIN then
        labelWidth = LABEL_WIDTH_MIN
    end
    local middleWidth = available - labelWidth
    if middleWidth < 0 then
        middleWidth = 0
    end

    list.layout = {
        labelWidth = labelWidth,
        middleWidth = middleWidth,
    }

    for i = 1, #rows do
        local row = rows[i]
        placeRow(list, i, row.text, row.rightText, row.actions)
    end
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

-- ---------- 过滤信息子分类（画布布局） ----------

-- 预览区最多显示多少条记录。存档上限由「过滤记录条数上限」滑块决定（50–500），
-- 这里只取最近的一段，免得在面板里塞进几百行。
local FILTERED_PREVIEW_LIMIT = 50
local FILTERED_ROW_HEIGHT = 18
local FILTERED_PREVIEW_ROW_HEIGHT = 16
local FILTERED_REASON_CHARS = 12
local FILTERED_TEXT_CHARS = 40

-- 建「过滤信息」子分类的画布：统计、颜色图例、只读预览与两个按钮。
local function buildFilteredInfoUI(frame)
    local ui = {}
    local keys = ns.FilteredTab.REASON_KEYS

    -- 原因色块：颜色取自 FilteredTab，与聊天窗口里写的颜色同源
    local function createSwatch(parent, key)
        local swatch = parent:CreateTexture(nil, "ARTWORK")
        swatch:SetSize(12, 12)
        local red, green, blue = ns.FilteredTab.GetReasonRGB(key)
        if red then
            swatch:SetColorTexture(red, green, blue)
        end
        return swatch
    end

    -- 顶部：打开过滤信息 tab / 清空记录 / 操作反馈
    ui.openButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    ui.openButton:SetSize(150, 22)
    ui.openButton:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -8)
    ui.openButton:SetText(L.BUTTON_OPEN_FILTERED_TAB)

    ui.clearButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    ui.clearButton:SetSize(110, 22)
    ui.clearButton:SetPoint("TOPLEFT", ui.openButton, "TOPRIGHT", 8, 0)
    ui.clearButton:SetText(L.BUTTON_CLEAR_LOG)

    ui.feedback = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.feedback:SetPoint("TOPLEFT", ui.clearButton, "TOPRIGHT", 10, 0)
    ui.feedback:SetWidth(320)
    ui.feedback:SetJustifyH("LEFT")
    ui.feedback:SetWordWrap(true)
    ui.feedback:SetMaxLines(1)
    ui.feedback:SetText("")

    -- 「启用过滤信息 tab」关掉时的常驻提示
    ui.disabledHint = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ui.disabledHint:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -34)
    ui.disabledHint:SetWidth(600)
    ui.disabledHint:SetJustifyH("LEFT")
    ui.disabledHint:SetMaxLines(1)

    -- 统计块：每类原因各占一行，右边是条数
    ui.statsTitle = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    ui.statsTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -60)
    ui.statsTitle:SetText(L.FILTERED_STATS_TITLE)

    ui.statsRows = {}
    for i = 1, #keys do
        local key = keys[i]
        local row = CreateFrame("Frame", nil, frame)
        row:SetSize(320, FILTERED_ROW_HEIGHT)
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -82 - ((i - 1) * FILTERED_ROW_HEIGHT))
        local swatch = createSwatch(row, key)
        swatch:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 3)
        local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("LEFT", swatch, "RIGHT", 8, 0)
        label:SetWidth(96)
        label:SetJustifyH("LEFT")
        label:SetText(L.REASON_LABEL[key] or key)
        -- 条数紧跟在原因名后面，别甩到行的另一头去
        local count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        count:SetPoint("LEFT", label, "RIGHT", 12, 0)
        count:SetJustifyH("LEFT")
        ui.statsRows[key] = { row = row, count = count }
    end

    -- 图例块：色块 + 原因名 + 说明
    ui.legendTitle = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    ui.legendTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -186)
    ui.legendTitle:SetText(L.FILTERED_LEGEND_TITLE)

    ui.legendRows = {}
    for i = 1, #keys do
        local key = keys[i]
        local row = CreateFrame("Frame", nil, frame)
        row:SetSize(600, FILTERED_ROW_HEIGHT)
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -208 - ((i - 1) * FILTERED_ROW_HEIGHT))
        local swatch = createSwatch(row, key)
        swatch:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 3)
        local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("LEFT", swatch, "RIGHT", 8, 0)
        label:SetWidth(96)
        label:SetJustifyH("LEFT")
        label:SetText(L.REASON_LABEL[key] or key)
        local desc = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        desc:SetPoint("LEFT", row, "LEFT", 130, 0)
        desc:SetJustifyH("LEFT")
        desc:SetText(L.REASON_DESC[key] or "")
        ui.legendRows[key] = row
    end

    -- 预览块：只读列表，最新的在最上面
    ui.previewTitle = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    ui.previewTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -314)
    ui.previewTitle:SetText(L.FILTERED_PREVIEW_TITLE)

    ui.previewSummary = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.previewSummary:SetPoint("LEFT", ui.previewTitle, "RIGHT", 12, 0)
    ui.previewSummary:SetJustifyH("LEFT")

    ui.previewScroll = CreateFrame("ScrollFrame", "ChatWardenFilteredPreviewScroll", frame, "UIPanelScrollFrameTemplate")
    ui.previewScroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -338)
    ui.previewScroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -32, 20)

    ui.previewContent = CreateFrame("Frame", "ChatWardenFilteredPreviewContent", ui.previewScroll)
    ui.previewContent:SetSize(CONTENT_WIDTH, 1)
    ui.previewScroll:SetScrollChild(ui.previewContent)

    ui.previewEmpty = ui.previewContent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ui.previewEmpty:SetPoint("TOPLEFT", ui.previewContent, "TOPLEFT", 0, 0)
    ui.previewEmpty:SetText(L.FILTERED_PREVIEW_EMPTY)

    ui.previewRows = {}

    -- 操作反馈文字：按钮点了给一句话说明，过一会儿自动收回
    local feedbackToken = 0
    local function showFeedback(text, seconds)
        feedbackToken = feedbackToken + 1
        local token = feedbackToken
        ui.feedback:SetText(text)
        if seconds and C_Timer and C_Timer.After then
            C_Timer.After(seconds, function()
                if token == feedbackToken then
                    ui.feedback:SetText("")
                end
            end)
        end
    end
    ui.showFeedback = showFeedback

    -- 「打开过滤信息 tab」：点了必定打开，不会把已经开着的窗口关掉
    ui.openButton:SetScript("OnClick", function()
        if ns.FilteredTab.Open() then
            showFeedback(L.FILTERED_TAB_OPENED_HINT, 6)
        else
            showFeedback(L.FILTERED_TAB_OPEN_FAILED, 6)
        end
    end)

    -- 「清空记录」：两步确认。第一次点只把按钮变成「确认清空？」，
    -- 5 秒内再点一次才真的清空，避免手滑把记录一次抹掉。
    local clearArmed = false
    local clearToken = 0
    local function disarmClear()
        clearArmed = false
        clearToken = clearToken + 1
        ui.clearButton:SetText(L.BUTTON_CLEAR_LOG)
    end
    ui.clearButton:SetScript("OnClick", function()
        if not clearArmed then
            clearArmed = true
            clearToken = clearToken + 1
            local token = clearToken
            ui.clearButton:SetText(L.BUTTON_CLEAR_LOG_CONFIRM)
            showFeedback(string.format(L.FILTERED_CLEAR_HINT, L.BUTTON_CLEAR_LOG_CONFIRM))
            if C_Timer and C_Timer.After then
                C_Timer.After(5, function()
                    if token == clearToken then
                        disarmClear()
                        ui.feedback:SetText("")
                    end
                end)
            end
            return
        end

        disarmClear()
        ns.FilteredTab.Clear()
        SettingsPanel.RebuildFilteredInfo()
        showFeedback(L.FILTERED_CLEAR_DONE, 6)
    end)

    return ui
end

-- 建「过滤信息」子分类：画布里放统计、颜色图例、只读预览与两个按钮。
local function createFilteredInfoCategory(categoryTbl, globalName, title)
    local frame = CreateFrame("Frame", globalName, UIParent)
    frame:SetSize(600, 420)
    frame.OnRefresh = function()
        SettingsPanel.RebuildFilteredInfo()
    end
    local subcategory = Settings.RegisterCanvasLayoutSubcategory(categoryTbl, frame, title)
    SettingsPanel.filteredInfo = buildFilteredInfoUI(frame)
    return subcategory, frame
end

-- 刷新「过滤信息」子分类：统计条数、预览列表与状态提示。
function SettingsPanel.RebuildFilteredInfo()
    local ui = SettingsPanel.filteredInfo
    if not ui then
        return
    end

    local counts = ns.FilteredTab.CountByReason()
    for key, row in pairs(ui.statsRows) do
        row.count:SetText(tostring(counts[key] or 0))
    end

    -- 预览数据由 FilteredTab 生成（最新的在前），这里只负责摆控件
    local rows, total = ns.FilteredTab.BuildPreview(FILTERED_PREVIEW_LIMIT,
        FILTERED_REASON_CHARS, FILTERED_TEXT_CHARS)
    local shown = #rows
    for index = 1, shown do
        local data = rows[index]
        local row = ui.previewRows[index]
        if not row then
            row = CreateFrame("Frame", nil, ui.previewContent)
            row:SetSize(CONTENT_WIDTH, FILTERED_PREVIEW_ROW_HEIGHT)
            local meta = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            meta:SetPoint("LEFT", row, "LEFT", 0, 0)
            meta:SetWidth(250)
            meta:SetJustifyH("LEFT")
            meta:SetWordWrap(true)
            meta:SetMaxLines(1)
            local text = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            text:SetPoint("LEFT", meta, "RIGHT", 8, 0)
            text:SetWidth(CONTENT_WIDTH - 258)
            text:SetJustifyH("LEFT")
            text:SetWordWrap(true)
            text:SetMaxLines(1)
            row.meta = meta
            row.text = text
            ui.previewRows[index] = row
        end

        row.meta:SetText(string.format(L.FILTERED_PREVIEW_META_FORMAT,
            data.timeText, data.color .. data.reason .. "|r", data.sender))
        row.text:SetText(data.text)

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", ui.previewContent, "TOPLEFT", 0, -((index - 1) * FILTERED_PREVIEW_ROW_HEIGHT))
        row:Show()
    end
    for index = shown + 1, #ui.previewRows do
        ui.previewRows[index]:Hide()
    end

    ui.previewContent:SetHeight(math.max(shown * FILTERED_PREVIEW_ROW_HEIGHT, 1))
    if shown == 0 then
        ui.previewEmpty:Show()
    else
        ui.previewEmpty:Hide()
    end
    ui.previewSummary:SetText(string.format(L.FILTERED_PREVIEW_SUMMARY, shown, total))

    -- 「启用过滤信息 tab」关掉时，提示玩家为什么没有新记录
    if db().settings.filteredTabEnabled then
        ui.disabledHint:SetText("")
    else
        ui.disabledHint:SetText(L.FILTERED_DISABLED_HINT)
    end
end

-- ---------- 注册 ----------

function SettingsPanel.Register()
    if category then
        return category
    end

    category = Settings.RegisterVerticalLayoutCategory(L.ADDON_NAME)

    -- 常规项直接注册在父分类上：点击「ChatWarden」显示的就是这些开关与滑块。
    -- 注册时传入的默认值只喂给暴雪设置界面的「默认设置」重置按钮，
    -- 必须与 Core/Storage.lua 的 DEFAULT_SETTINGS / DEFAULT_CHANNEL_FLAGS 保持一致。
    registerToggle(category, "enabled", L.TOGGLE_ENABLED, L.TOGGLE_ENABLED_TOOLTIP, true)
    registerToggle(category, "keywordEnabled", L.TOGGLE_KEYWORD, L.TOGGLE_KEYWORD_TOOLTIP, true)
    registerToggle(category, "scoreEnabled", L.TOGGLE_SCORE, L.TOGGLE_SCORE_TOOLTIP, true)
    registerToggle(category, "filteredTabEnabled", L.TOGGLE_FILTERED_TAB, L.TOGGLE_FILTERED_TAB_TOOLTIP, true)
    registerToggle(category, "exemptFriends", L.TOGGLE_EXEMPT_FRIENDS, L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP, true)
    registerToggle(category, "condenseEnabled", L.TOGGLE_CONDENSE, L.TOGGLE_CONDENSE_TOOLTIP, true)
    registerToggle(category, "rawLogEnabled", L.TOGGLE_RAWLOG, L.TOGGLE_RAWLOG_TOOLTIP, false)

    registerSlider(category, "threshold", L.SLIDER_THRESHOLD, L.SLIDER_THRESHOLD_TOOLTIP, 5, 50, 1, 20,
        sliderValueFormatter(L.SLIDER_VALUE_THRESHOLD))
    -- 半衰期：底层滑块走档位号（1..96），存储值始终是分钟数。
    -- 两端静态标签 Label.Min/Max = 4/5；右值 formatter 把档位换算回分钟再格式化。
    registerSlider(category, "halfLifeMinutes", L.SLIDER_HALF_LIFE, L.SLIDER_HALF_LIFE_TOOLTIP,
        1, #HALF_LIFE_STOPS, 1, SettingsPanel.HalfLifeMinutesToPosition(360),
        function(position)
            return SettingsPanel.FormatHalfLifeText(SettingsPanel.HalfLifePositionToMinutes(position))
        end,
        SettingsPanel.HalfLifePositionToMinutes,
        SettingsPanel.HalfLifeMinutesToPosition,
        { [4] = "1 分钟", [5] = "14 天" })
    registerSlider(category, "logLimit", L.SLIDER_LOG_LIMIT, L.SLIDER_LOG_LIMIT_TOOLTIP, 50, 500, 10, 500,
        sliderValueFormatter(L.SLIDER_VALUE_LOG_LIMIT))
    registerSlider(category, "minIntervalSamePlayer", L.SLIDER_MIN_INTERVAL, L.SLIDER_MIN_INTERVAL_TOOLTIP,
        0, 60, 1, 3, sliderValueFormatter(L.SLIDER_VALUE_MIN_INTERVAL))

    registerChannelToggle(category, "general", L.CHANNEL_GENERAL)
    registerChannelToggle(category, "zone", L.CHANNEL_ZONE)
    registerChannelToggle(category, "custom", L.CHANNEL_CUSTOM)
    registerChannelToggle(category, "say", L.CHANNEL_SAY)
    registerChannelToggle(category, "yell", L.CHANNEL_YELL)
    registerChannelToggle(category, "whisper", L.CHANNEL_WHISPER)

    -- 子分类：过滤信息（画布布局：统计、颜色图例、只读预览）
    SettingsPanel.filteredCategory, SettingsPanel.filteredFrame =
        createFilteredInfoCategory(category, "ChatWardenFilteredInfoFrame", L.CATEGORY_FILTERED)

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
            -- 词表写入统一走 Storage.SetKeyword：版本号在那里递增，热路径缓存自动失效
            ns.Storage.SetKeyword(value, text)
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

    local rows = {}
    for _, name in ipairs(names) do
        local entry = current.keywords[name]
        if type(entry) == "table" then
            -- 右侧显示「匹配模式 · 拦截」，内置词再追加标记。
            -- 词表里只有拦截一种动作：命中即拦，评分交给行为信号。
            local rightText = tostring(entry.type) .. " · " .. L.ACTION_BLOCK
            if entry.builtin then
                rightText = rightText .. L.LIST_KEYWORD_BUILTIN_SUFFIX
            end

            rows[#rows + 1] = {
                text = name,
                rightText = rightText,
                actions = {
                    remove = function()
                        -- 内置词记入 removedBuiltin 的处理也在 Storage.RemoveKeyword 里
                        ns.Storage.RemoveKeyword(db(), name)
                        SettingsPanel.RebuildLists()
                    end,
                },
            }
        end
    end
    renderRows(list, rows)
    finishRows(list, #rows, L.LIST_EMPTY_KEYWORDS)
end

local function rebuildScores(current)
    local list = SettingsPanel.scoreList
    if not list then
        list = createScrollList(SettingsPanel.scoresFrame, "ChatWardenScoreList")
        list.editBox:Hide()
        list.hint:SetText("")
        list.addButton:SetText(L.BUTTON_RESET_SCORES)
        list.addButton:SetScript("OnClick", function()
            ns.ListEditor.ResetScores(db())
            SettingsPanel.RebuildLists()
        end)
        SettingsPanel.scoreList = list
    end

    local entries = ns.ScoreStore.GetVisibleList(current, ns.ChatHook.Now())
    local rows = {}
    for _, item in ipairs(entries) do
        local reasonNames = {}
        for kind in pairs(item.reasons or {}) do
            reasonNames[#reasonNames + 1] = L.SIGNAL_NAMES[kind] or kind
        end
        table.sort(reasonNames)

        local rightText = string.format(L.LIST_SCORE_ONLY_FORMAT, item.score)
        if #reasonNames > 0 then
            rightText = rightText .. "  " .. string.format(L.LIST_REASON_FORMAT, table.concat(reasonNames, "、"))
        end
        rows[#rows + 1] = {
            text = item.name,
            rightText = rightText,
            actions = {
                remove = function()
                    ns.ListEditor.RemovePlayer(db(), "scores", item.key)
                    SettingsPanel.RebuildLists()
                end,
                blacklist = function()
                    ns.ListEditor.BlacklistScoreEntry(db(), item, ns.ChatHook.Now())
                    SettingsPanel.RebuildLists()
                end,
            },
        }
    end
    renderRows(list, rows)
    finishRows(list, #rows, L.LIST_EMPTY_SCORES)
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
            local pid, displayName, err = ns.ListEditor.ResolveInput(value, text)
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
            ns.ListEditor.AddPlayer(value, "blacklist", pid, displayName, ns.ChatHook.Now())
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
    local rows = {}
    for _, entry in ipairs(entries) do
        -- 右侧说明这条记录绑定的是身份（GUID）还是仅仅一个名字。
        rows[#rows + 1] = {
            text = entry.fullName or entry.name,
            rightText = entry.guid and L.LIST_IDENTITY_BOUND or L.LIST_IDENTITY_NAME,
            actions = {
                remove = function()
                    ns.ListEditor.RemovePlayer(db(), "blacklist", entry.key)
                    SettingsPanel.RebuildLists()
                end,
            },
        }
    end
    renderRows(list, rows)
    finishRows(list, #rows, L.LIST_EMPTY_BLACKLIST)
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
            local pid, displayName, err = ns.ListEditor.ResolveInput(value, text)
            if not pid then
                if err == "ambiguous" then
                    list.hint:SetText(L.INPUT_PLAYER_AMBIGUOUS)
                else
                    list.hint:SetText(L.INPUT_PLAYER_UNRESOLVED)
                end
                return
            end
            ns.ListEditor.AddPlayer(value, "whitelist", pid, displayName, ns.ChatHook.Now())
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
    local rows = {}
    for _, entry in ipairs(entries) do
        rows[#rows + 1] = {
            text = entry.fullName or entry.name,
            rightText = entry.guid and L.LIST_IDENTITY_BOUND or L.LIST_IDENTITY_NAME,
            actions = {
                remove = function()
                    ns.ListEditor.RemovePlayer(db(), "whitelist", entry.key)
                    SettingsPanel.RebuildLists()
                end,
            },
        }
    end
    renderRows(list, rows)
    finishRows(list, #rows, L.LIST_EMPTY_WHITELIST)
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

return SettingsPanel

--[[
ChatWarden 真机验证脚本（魔兽世界：无限 / Interface 16001）

本文件是独立测试脚本，不进入 ChatWarden.toc，也不是插件运行代码。
脚本只在本地构造事件、菜单描述和临时聊天窗；不会调用 SendChatMessage，
不会向公共频道或密语发送消息，也不会点击菜单里的“加入黑名单/加入白名单”。

前置条件：
1. ChatWarden 已启用，且本次修改插件后已经执行 /reload。
2. 已执行 /console scriptErrors 1，以便发现被 securecallfunction 包装的错误。
3. 建议先执行 /chatwarden status，确认“启用=true”；机密值前置检查需要插件过滤器已注册。
4. 建议按 docs/verification-checklist.md 的说明先备份 ChatWardenDB 存档。

运行方式一：无限工坊桥接（推荐）
- 用 mcp__wuxian__run（或 try）执行时，把“本文件完整内容”放进桥接工具的
  Lua 代码/脚本正文参数中加载；传文件全文，不要只传路径，也不要加 require/loadfile。
- 保留最外层 do ... end，整段作为同一个 Lua chunk 一次执行。

运行方式二：/run
- 在支持完整 Lua chunk 的 /run 输入环境中，粘贴本文件全文并一次执行。
- 普通聊天输入框有长度限制，不能把本文件拆成多段分别 /run；每段的局部变量和
  清理逻辑会失去上下文。受限输入环境请改用上述桥接方式。

脚本可重复执行。每组由 pcall 隔离，失败不会中断后续组；临时过滤器、黑名单、
设置值、聊天窗与存档测试键均会清理。输出中的“需人工确认”不计入 FAIL。
--]]

do
    local totalPassed = 0
    local totalFailed = 0
    local totalManual = 0
    local currentGroup = nil

    local function output(text)
        local message = "|cff33ff99ChatWarden 真机验证|r: " .. tostring(text)
        if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
            DEFAULT_CHAT_FRAME:AddMessage(message)
        else
            print(message)
        end
    end

    local function check(condition, description)
        if condition then
            currentGroup.passed = currentGroup.passed + 1
        else
            currentGroup.failures[#currentGroup.failures + 1] = description
        end
    end

    local function manual(description)
        currentGroup.manuals[#currentGroup.manuals + 1] = description
    end

    local function runGroup(name, body, cleanup)
        currentGroup = { passed = 0, failures = {}, manuals = {} }
        output("【" .. name .. "】")

        local ok, err = pcall(body)
        if not ok then
            currentGroup.failures[#currentGroup.failures + 1] = "组内异常：" .. tostring(err)
        end

        -- 即使断言组中途报错，也要恢复它改动的状态。
        if cleanup then
            local cleanupOK, cleanupErr = pcall(cleanup)
            if not cleanupOK then
                currentGroup.failures[#currentGroup.failures + 1] = "清理异常：" .. tostring(cleanupErr)
            end
        end

        for _, failure in ipairs(currentGroup.failures) do
            output("FAIL - " .. failure)
        end
        for _, item in ipairs(currentGroup.manuals) do
            output("需人工确认 - " .. item)
        end
        output(string.format("本组 PASS %d / FAIL %d / 需人工确认 %d",
            currentGroup.passed, #currentGroup.failures, #currentGroup.manuals))

        totalPassed = totalPassed + currentGroup.passed
        totalFailed = totalFailed + #currentGroup.failures
        totalManual = totalManual + #currentGroup.manuals
        currentGroup = nil
    end

    -- A. 过滤器注册、返回值语义与多聊天框调用计数。
    do
        local event = "CHAT_MSG_CHATWARDEN_VERIFY"
        local callback = nil
        local registered = false

        runGroup("A. 聊天事件过滤器", function()
            local utilExists = type(ChatFrameUtil) == "table"
            check(utilExists, "ChatFrameUtil 全局应存在")
            if not utilExists then
                return
            end

            local addExists = type(ChatFrameUtil.AddMessageEventFilter) == "function"
            local removeExists = type(ChatFrameUtil.RemoveMessageEventFilter) == "function"
            local processExists = type(ChatFrameUtil.ProcessMessageEventFilters) == "function"
            check(addExists, "ChatFrameUtil.AddMessageEventFilter 应为函数")
            check(removeExists, "ChatFrameUtil.RemoveMessageEventFilter 应为函数")
            check(processExists, "ChatFrameUtil.ProcessMessageEventFilters 应为函数")
            if not (addExists and removeExists and processExists) then
                return
            end

            local callCount = 0
            local callsByFrame = {}
            local signatureOK = true
            local lineID = 771601

            callback = function(chatFrame, receivedEvent, ...)
                callCount = callCount + 1
                callsByFrame[chatFrame] = (callsByFrame[chatFrame] or 0) + 1

                local argc = select("#", ...)
                local arg1, arg2, arg3 = ...
                local arg11 = select(11, ...)
                if receivedEvent ~= event or argc ~= 14 or arg2 ~= "验证玩家-不存在的服务器"
                    or arg3 ~= "通用语" or arg11 ~= lineID then
                    signatureOK = false
                end

                if arg1 == "本地假事件：拦截" then
                    return true
                end
                return false
            end

            ChatFrameUtil.AddMessageEventFilter(event, callback)
            registered = true

            local frameA = { name = "假聊天框 A" }
            local frameB = { name = "假聊天框 B" }
            local function dispatch(frame, text)
                return ChatFrameUtil.ProcessMessageEventFilters(frame, event,
                    text, "验证玩家-不存在的服务器", "通用语", "", "", "",
                    0, 0, "", 0, lineID, "", 0, false)
            end

            local discarded, returnedText, returnedSender = dispatch(frameA, "本地假事件：放行")
            check(discarded == false, "过滤器返回 false 时消息应放行")
            check(returnedText == "本地假事件：放行" and returnedSender == "验证玩家-不存在的服务器",
                "未改写消息时，后续载荷应保持不变")

            discarded = dispatch(frameA, "本地假事件：拦截")
            check(discarded == true, "过滤器第一个返回值 true 应表示不显示消息")

            discarded = dispatch(frameB, "本地假事件：放行")
            check(discarded == false, "第二个聊天框也应能独立处理同一假事件")
            check(callCount == 3, "三次聊天框消息处理应恰好调用回调三次")
            check(callsByFrame[frameA] == 2 and callsByFrame[frameB] == 1,
                "回调应按聊天框分别计数：A 两次、B 一次")
            check(signatureOK, "回调签名应为 (chatFrame, event, arg1…arg14)，且字段位置不变")

            ChatFrameUtil.RemoveMessageEventFilter(event, callback)
            registered = false
            local beforeRemoval = callCount
            dispatch(frameA, "本地假事件：放行")
            check(callCount == beforeRemoval, "注销过滤器后不应再调用回调")

            manual("真实消息在每个已订阅聊天框中的重复调用及 lineID 去重，仍需两个聊天框配合真实发言确认。")
        end, function()
            if registered and callback and type(ChatFrameUtil) == "table"
                and ChatFrameUtil.RemoveMessageEventFilter then
                ChatFrameUtil.RemoveMessageEventFilter(event, callback)
                registered = false
            end
        end)
    end

    -- B. 机密值防护。普通 Lua 无法构造真正的 Blizzard secret value，因此分成
    -- “模拟不可访问文本时 ChatHook 放行”的自动断言和“真实聊天锁定”的人工项。
    do
        local event = "CHAT_MSG_OFFICER"
        local sender = "ChatWarden验证-不存在的服务器"
        -- 名单键是玩家唯一键：这个假发送者没有 GUID，用「名字键」形态
        -- （name: + 小写完整名），与 ChatHook 的回退键一致。
        local senderKey = "name:" .. string.lower(sender)
        local markerText = "ChatWarden 本地机密值模拟"
        local probeCallback = nil
        local probeRegistered = false
        local originalCanAccessValue = nil
        local mockInstalled = false
        local db = nil
        local oldBlacklistEntry = nil
        local blacklistChanged = false
        local oldFilteredTabEnabled = nil
        local filteredTabChanged = false

        runGroup("B. 机密值防护", function()
            local accessExists = type(canaccessvalue) == "function"
            check(accessExists, "canaccessvalue 全局应为函数")
            if not accessExists then
                return
            end
            check(canaccessvalue("普通文本") == true, "普通 Lua 文本应通过 canaccessvalue 检查")

            db = ChatWardenDB
            check(type(db) == "table" and type(db.settings) == "table" and type(db.blacklist) == "table",
                "ChatWardenDB、settings 与 blacklist 应已初始化")
            if type(db) ~= "table" or type(db.settings) ~= "table" or type(db.blacklist) ~= "table" then
                return
            end
            check(db.settings.enabled == true, "机密值模拟前应保持插件启用，否则 ChatHook 不会注册")
            if db.settings.enabled ~= true then
                manual("插件当前未启用；启用并重载后，再执行模拟不可访问值的自动断言。")
                return
            end
            check(type(ChatFrameUtil) == "table"
                and type(ChatFrameUtil.ProcessMessageEventFilters) == "function",
                "机密值模拟需要 ChatFrameUtil.ProcessMessageEventFilters")
            if type(ChatFrameUtil) ~= "table"
                or type(ChatFrameUtil.ProcessMessageEventFilters) ~= "function" then
                return
            end

            -- 临时黑名单让“前置检查失效”必然表现为拦截；探测过滤器排在 ChatHook 后，
            -- 正常放行时一定会继续执行。探测失败时禁用过滤 tab 写入，避免污染记录。
            oldBlacklistEntry = db.blacklist[senderKey]
            db.blacklist[senderKey] = { name = sender, fullName = sender, addedAt = 0 }
            blacklistChanged = true
            oldFilteredTabEnabled = db.settings.filteredTabEnabled
            db.settings.filteredTabEnabled = false
            filteredTabChanged = true

            local probeCalls = 0
            probeCallback = function()
                probeCalls = probeCalls + 1
                return false
            end
            ChatFrameUtil.AddMessageEventFilter(event, probeCallback)
            probeRegistered = true

            local guardCalls = 0
            originalCanAccessValue = canaccessvalue
            _G.canaccessvalue = function(value, ...)
                if value == markerText then
                    guardCalls = guardCalls + 1
                    return false
                end
                return originalCanAccessValue(value, ...)
            end
            mockInstalled = true

            local lineID = math.floor((GetTime and GetTime() or 0) * 1000) % 2000000000
            if lineID == 0 then
                lineID = 1
            end
            local discarded = ChatFrameUtil.ProcessMessageEventFilters({}, event,
                markerText, sender, "通用语", "", "", "",
                0, 0, "", 0, lineID, "", 0, false)

            check(guardCalls > 0, "ChatHook 前置路径应对消息文本调用 canaccessvalue")
            check(probeCalls == 1 and discarded == false,
                "模拟文本不可访问时，ChatHook 应放行，后续过滤器仍应执行")

            manual("真实聊天锁定期间，暴雪包装层应在 canaccessvalue 失败时跳过插件回调；普通 Lua 无法构造真实机密值，需配合锁定场景确认。")
        end, function()
            if db then
                if blacklistChanged then
                    db.blacklist[senderKey] = oldBlacklistEntry
                    blacklistChanged = false
                end
                if filteredTabChanged then
                    db.settings.filteredTabEnabled = oldFilteredTabEnabled
                    filteredTabChanged = false
                end
            end
            if mockInstalled then
                _G.canaccessvalue = originalCanAccessValue
                mockInstalled = false
            end
            if probeRegistered and probeCallback and type(ChatFrameUtil) == "table"
                and ChatFrameUtil.RemoveMessageEventFilter then
                ChatFrameUtil.RemoveMessageEventFilter(event, probeCallback)
                probeRegistered = false
            end
        end)
    end

    -- C. 不另建测试分类，直接检查插件已注册的分类，避免重复注册无法撤销。
    runGroup("C. 设置分类与两级结构", function()
        local settingsExists = type(Settings) == "table"
        check(settingsExists, "Settings 全局应存在")
        if not settingsExists then
            return
        end

        check(type(Settings.RegisterAddOnCategory) == "function",
            "Settings.RegisterAddOnCategory 应为函数")
        check(type(Settings.RegisterVerticalLayoutSubcategory) == "function",
            "Settings.RegisterVerticalLayoutSubcategory 应为函数")
        check(type(Settings.RegisterCanvasLayoutSubcategory) == "function",
            "Settings.RegisterCanvasLayoutSubcategory 应为函数")
        check(type(Settings.GetCategory) == "function", "Settings.GetCategory 应为函数")
        check(SettingsPanel and type(SettingsPanel.GetAllCategories) == "function",
            "SettingsPanel:GetAllCategories 应可用")
        check(SettingsPanel and type(SettingsPanel.GetLayout) == "function",
            "SettingsPanel:GetLayout 应可用")
        if not (SettingsPanel and SettingsPanel.GetAllCategories and Settings.GetCategory) then
            return
        end

        local category = nil
        for _, candidate in ipairs(SettingsPanel:GetAllCategories()) do
            if candidate:GetName() == "ChatWarden" and candidate:GetParentCategory() == nil then
                category = candidate
                break
            end
        end
        check(category ~= nil, "设置 → 插件中应存在已注册的 ChatWarden 父分类")
        if not category then
            return
        end

        local categoryID = category:GetID()
        check(type(categoryID) == "number", "ChatWarden 父分类的 category:GetID() 应返回数字")
        check(Settings.GetCategory(categoryID) == category,
            "Settings.GetCategory(category:GetID()) 应取回同一个父分类")
        check(category:GetCategorySet() == Settings.CategorySet.AddOns,
            "父分类应通过 RegisterAddOnCategory 归入插件分类")

        local subcategories = category:GetSubcategories()
        check(type(subcategories) == "table" and #subcategories == 5,
            "ChatWarden 下应恰好有五个直接子分类")
        if type(subcategories) ~= "table" then
            return
        end

        local expected = {
            { name = "过滤信息", layout = "Vertical" },
            { name = "关键词", layout = "Canvas" },
            { name = "自动评分", layout = "Canvas" },
            { name = "黑名单", layout = "Canvas" },
            { name = "白名单", layout = "Canvas" },
        }
        for index, expectation in ipairs(expected) do
            local subcategory = subcategories[index]
            check(subcategory ~= nil and subcategory:GetName() == expectation.name,
                "第 " .. index .. " 个子分类应为“" .. expectation.name .. "”")
            if subcategory then
                check(subcategory:GetParentCategory() == category,
                    "“" .. expectation.name .. "”应直接挂在 ChatWarden 父分类下")
                check(type(subcategory.GetSubcategories) ~= "function"
                    or #subcategory:GetSubcategories() == 0,
                    "“" .. expectation.name .. "”下不应再有第三级分类")
                check(Settings.GetCategory(subcategory:GetID()) == subcategory,
                    "Settings.GetCategory 应能按 ID 取回“" .. expectation.name .. "”")

                local layout = SettingsPanel:GetLayout(subcategory)
                local actualLayout = layout and layout:GetLayoutType()
                local expectedLayout = SettingsLayoutMixin
                    and SettingsLayoutMixin.LayoutType[expectation.layout]
                check(actualLayout ~= nil and actualLayout == expectedLayout,
                    "“" .. expectation.name .. "”应使用 " .. expectation.layout .. " 布局")
            end
        end

        -- 常规项直接挂在父分类上：父分类自身的布局里应有 15 项设置（6 开关 + 3 滑块 + 6 频道开关）
        local parentLayout = SettingsPanel:GetLayout(category)
        local parentLayoutType = parentLayout and parentLayout:GetLayoutType()
        local verticalType = SettingsLayoutMixin
            and SettingsLayoutMixin.LayoutType.Vertical
        check(parentLayoutType ~= nil and parentLayoutType == verticalType,
            "ChatWarden 父分类自身应使用 Vertical 布局")
        local parentInitializers = parentLayout and parentLayout:GetInitializers()
        check(type(parentInitializers) == "table" and #parentInitializers == 15,
            "ChatWarden 父分类自身应注册 15 项常规设置（6 开关 + 3 滑块 + 6 频道开关）")
        if type(parentInitializers) == "table" then
            local sliderCount, formattedCount = 0, 0
            for _, initializer in ipairs(parentInitializers) do
                local data = initializer and initializer.GetData and initializer:GetData()
                local options = data and data.options
                if options and options.minValue and options.maxValue then
                    sliderCount = sliderCount + 1
                    if options.formatters and options.formatters[2] then
                        formattedCount = formattedCount + 1
                    end
                end
            end
            check(sliderCount == 3, "父分类里应有三个滑块")
            check(formattedCount == 3,
                "三个滑块都应设置右侧数值 formatter（MinimalSlider 的 Label.Right = 2）")
        end

        manual("打开“设置 → 插件 → ChatWarden”，目视确认：父分类展开即显示原来的常规内容"
            .. "（开关、三个滑块、频道开关），滑块右侧显示当前数值；五个子分类缩进与画布内容正常。")
    end)

    -- D. 创建独立临时窗验证 API；不传 sourceChatFrame，避免复制或移除主聊天框历史。
    do
        local testFrame = nil

        runGroup("D. 过滤信息临时聊天窗", function()
            check(type(FCF_OpenTemporaryWindow) == "function", "FCF_OpenTemporaryWindow 应为函数")
            check(type(FCF_SetWindowName) == "function", "FCF_SetWindowName 应为函数")
            check(type(FCF_Close) == "function", "FCF_Close 应为函数")
            check(type(GetChatWindowInfo) == "function", "GetChatWindowInfo 应为函数")
            local maxWindows = Constants and Constants.ChatFrameConstants
                and Constants.ChatFrameConstants.MaxChatWindows
            check(type(maxWindows) == "number", "Constants.ChatFrameConstants.MaxChatWindows 应为数字")
            check(type(ChatTypeInfo) == "table" and type(ChatTypeInfo.CHAT_WARDEN_FILTERED) == "table",
                "创建临时窗前应已登记 ChatTypeInfo.CHAT_WARDEN_FILTERED")
            if not (FCF_OpenTemporaryWindow and FCF_SetWindowName and FCF_Close
                and GetChatWindowInfo and type(maxWindows) == "number"
                and type(ChatTypeInfo) == "table" and ChatTypeInfo.CHAT_WARDEN_FILTERED) then
                return
            end

            testFrame = FCF_OpenTemporaryWindow("CHAT_WARDEN_FILTERED", nil, nil)
            check(testFrame ~= nil, "FCF_OpenTemporaryWindow 应创建并返回聊天窗 frame")
            if not testFrame then
                return
            end

            check(testFrame.isTemporary == true and testFrame.inUse == true,
                "新窗口应处于使用中的临时窗口状态")
            local frameID = testFrame:GetID()
            check(type(frameID) == "number" and frameID > maxWindows,
                "临时聊天窗 ID 应大于 MaxChatWindows")
            check(testFrame.isDocked and true or false, "临时聊天窗创建后应停靠到聊天标签栏")
            local tab = _G[testFrame:GetName() .. "Tab"]
            check(tab ~= nil, "临时聊天窗应带有对应标签")

            local testName = "ChatWarden验证临时窗"
            FCF_SetWindowName(testFrame, testName, true)
            check(testFrame.name == testName and tab and tab:GetText() == testName,
                "doNotSave=true 仍应更新本窗口及标签文本")

            local marker = "[ChatWarden 真机验证] 仅写入本地临时窗，未发送"
            local oldMessageCount = testFrame:GetNumMessages()
            testFrame:AddMessage(marker)
            check(testFrame:GetNumMessages() == oldMessageCount + 1,
                "AddMessage 后临时窗消息数应增加一")
            local found = false
            for index = 1, testFrame:GetNumMessages() do
                local text = testFrame:GetMessageInfo(index)
                if text == marker then
                    found = true
                    break
                end
            end
            check(found, "写入临时窗的消息应能通过 GetMessageInfo 读回")

            local savedName = GetChatWindowInfo(frameID)
            check(savedName ~= testName,
                "FCF_SetWindowName(..., true) 不应把验证窗口名写入 GetChatWindowInfo")

            -- 同时扫描普通窗口 ID 与当前所有临时窗，防止名称出现在另一个 ID 上。
            local testNameWritten = false
            local pluginNameWritten = false
            for id = 1, maxWindows do
                if GetChatWindowInfo(id) == testName then
                    testNameWritten = true
                end
            end
            local inspected = {}
            local function inspectTemporaryFrame(frame)
                if frame and frame.GetID then
                    local id = frame:GetID()
                    if id and not inspected[id] then
                        inspected[id] = true
                        local name = GetChatWindowInfo(id)
                        if name == testName then
                            testNameWritten = true
                        end
                        if name == "过滤信息" then
                            pluginNameWritten = true
                        end
                    end
                end
            end
            if type(CHAT_FRAMES) == "table" then
                for _, frameName in ipairs(CHAT_FRAMES) do
                    local frame = _G[frameName]
                    if frame and frame.isTemporary then
                        inspectTemporaryFrame(frame)
                    end
                end
            end
            inspectTemporaryFrame(testFrame)
            inspectTemporaryFrame(_G.ChatWardenFilteredFrame)
            check(not testNameWritten, "聊天窗口设置列表不应多出验证临时窗名")
            check(not pluginNameWritten, "临时窗设置中不应出现插件的“过滤信息”窗口名")

            manual("打开游戏聊天设置的窗口列表，目视确认没有“过滤信息”或“ChatWarden验证临时窗”多余条目。")
        end, function()
            if testFrame then
                testFrame:Clear()
                if testFrame.inUse then
                    FCF_Close(testFrame)
                end
                -- 清空测试标签；临时 ID 大于 3 时 doNotSave=true 不会写聊天设置。
                FCF_SetWindowName(testFrame, nil, true)
            end
        end)
    end

    runGroup("E. 自定义聊天类型", function()
        check(type(ChatTypeInfo) == "table", "ChatTypeInfo 全局应为表")
        if type(ChatTypeInfo) ~= "table" then
            return
        end
        local info = ChatTypeInfo.CHAT_WARDEN_FILTERED
        check(type(info) == "table", "ChatTypeInfo.CHAT_WARDEN_FILTERED 应已登记")
        if type(info) == "table" then
            check(type(info.r) == "number", "自定义聊天类型应含数字字段 r")
            check(type(info.g) == "number", "自定义聊天类型应含数字字段 g")
            check(type(info.b) == "number", "自定义聊天类型应含数字字段 b")
        end
        manual("客户端其它按聊天类型查表的路径（标签上色、窗口列表、聊天类型下拉）仍需目视确认无报错。")
    end)

    -- F. 直接生成带 tag 的菜单描述，触发插件已注册的 ModifyMenu 回调；
    -- 不打开菜单、不执行按钮 responder，因此不会写黑名单或关键词。
    runGroup("F. 玩家右键菜单描述", function()
        check(type(Menu) == "table" and type(Menu.ModifyMenu) == "function",
            "Menu.ModifyMenu 应为函数")
        check(type(Menu) == "table" and type(Menu.PopulateDescription) == "function",
            "Menu.PopulateDescription 应为函数")
        check(type(MenuUtil) == "table" and type(MenuUtil.CreateRootMenuDescription) == "function",
            "MenuUtil.CreateRootMenuDescription 应为函数")
        check(type(MenuVariants) == "table"
            and type(MenuVariants.GetDefaultContextMenuMixin) == "function",
            "MenuVariants.GetDefaultContextMenuMixin 应为函数")
        if not (Menu and Menu.PopulateDescription and MenuUtil
            and MenuUtil.CreateRootMenuDescription and MenuVariants
            and MenuVariants.GetDefaultContextMenuMixin) then
            return
        end

        local tags = { "MENU_UNIT_FRIEND", "MENU_UNIT_FRIEND_OFFLINE" }
        for _, tag in ipairs(tags) do
            local description = MenuUtil.CreateRootMenuDescription(
                MenuVariants.GetDefaultContextMenuMixin())
            description:SetTag(tag, { name = "验证玩家-不存在的服务器" })
            local actualTag, contextData = description:GetTag()
            check(actualTag == tag and type(contextData) == "table",
                tag .. " 测试描述应带正确 tag 与 contextData")

            Menu.PopulateDescription(function() end, DEFAULT_CHAT_FRAME, description)

            local blacklistButtons = 0
            local whitelistButtons = 0
            local keywordButtons = 0
            for _, element in description:EnumerateElementDescriptions() do
                local text = MenuUtil.GetElementText(element)
                if text == "加入黑名单" then
                    blacklistButtons = blacklistButtons + 1
                elseif text == "加入白名单" then
                    whitelistButtons = whitelistButtons + 1
                elseif text == "加入关键词" then
                    keywordButtons = keywordButtons + 1
                end
            end
            check(blacklistButtons == 1, tag .. " 应恰好追加一个“加入黑名单”按钮")
            check(whitelistButtons == 1, tag .. " 应恰好追加一个“加入白名单”按钮")
            check(keywordButtons == 0, tag .. " 不应再追加“加入关键词”按钮")
        end

        manual("分别在聊天玩家名与好友列表中右键在线、离线玩家，确认两个按钮和暴雪原有条目共存且顺序正常。")
    end)

    -- G. 临时键保留旧值并在组末恢复；真正的 SavedVariables 落盘不能由脚本自动重载验证。
    do
        local db = nil
        local oldValue = nil
        local wroteValue = false

        runGroup("G. 存档读写", function()
            db = ChatWardenDB
            check(type(db) == "table", "ChatWardenDB 应可读取且为表")
            if type(db) ~= "table" then
                return
            end

            oldValue = db.__verify
            db.__verify = 1
            wroteValue = true
            check(ChatWardenDB.__verify == 1, "写入 ChatWardenDB.__verify=1 后应立即读回 1")

            db.__verify = oldValue
            wroteValue = false
            check(ChatWardenDB.__verify == oldValue, "临时存档键应恢复为脚本执行前的值")

            manual("SavedVariables“写入后重载仍存在”需人工 /reload 后确认；脚本不会自动重载，也不会把临时键留进存档。")
        end, function()
            if db and wroteValue then
                db.__verify = oldValue
                wroteValue = false
            end
        end)
    end

    -- H. 行为规则：间隔拦截与精简改写。
    do
        runGroup("H. 行为规则（最小间隔 / 精简改写）", function()
            local utilExists = type(ChatFrameUtil) == "table"
            check(utilExists, "ChatFrameUtil 全局应存在")
            if not utilExists then
                return
            end

            local repeated = string.rep("刷屏", 15)
            local discarded, returnedText, returnedSender = ChatFrameUtil.ProcessMessageEventFilters(
                { name = "假聊天框" }, "CHAT_MSG_SAY",
                repeated, "验证玩家-不存在的服务器", "通用语", "", "", "",
                0, 0, "", 0, 771602, "", 0, false)
            check(discarded == false, "未命中过滤规则时消息应放行")
            check(returnedSender == "验证玩家-不存在的服务器",
                "改写后 arg2 仍应是发送者")
            manual("精简改写需要开启设置项「精简重复内容」并在说频道发一条整段重复的消息肉眼确认。")

            manual("最小间隔需要真实连续发言才能确认：开启 3 秒阈值后连发两条，观察第二条是否消失。")
        end)
    end

    output(string.format("全部结束：PASS %d / FAIL %d / 需人工确认 %d",
        totalPassed, totalFailed, totalManual))
    if totalFailed > 0 then
        output("请查看以上 FAIL 明细；需人工确认项不计入失败。")
    end
end

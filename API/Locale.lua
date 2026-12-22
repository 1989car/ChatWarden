-- 全部界面文本（简体中文）。
local _, ns = ...

ns.Locale = ns.Locale or {}

local L = ns.Locale

L.ADDON_NAME = "ChatWarden"

-- 设置菜单
L.CATEGORY_KEYWORDS = "关键词"
L.CATEGORY_SCORES = "自动评分"
L.CATEGORY_BLACKLIST = "黑名单"
L.CATEGORY_WHITELIST = "白名单"
L.CATEGORY_FILTERED = "过滤信息"

L.TOGGLE_ENABLED = "启用插件"
L.TOGGLE_ENABLED_TOOLTIP = "总开关。关闭后插件不处理任何聊天消息。"
L.TOGGLE_KEYWORD = "启用关键词过滤"
L.TOGGLE_KEYWORD_TOOLTIP = "按关键词列表过滤聊天消息。"
L.TOGGLE_SCORE = "启用自动评分"
L.TOGGLE_SCORE_TOOLTIP = "对玩家聊天行为打分，超过阈值的玩家被屏蔽，分值随时间衰减。"
L.TOGGLE_FILTERED_TAB = "启用过滤信息 tab"
L.TOGGLE_FILTERED_TAB_TOOLTIP = "被过滤的消息全部显示在这个聊天 tab 中。"
L.TOGGLE_EXEMPT_FRIENDS = "豁免好友与队友"
L.TOGGLE_EXEMPT_FRIENDS_TOOLTIP = "好友、公会成员、队伍与团队成员不参与过滤与计分。"
L.TOGGLE_CONDENSE = "精简重复内容"
L.TOGGLE_CONDENSE_TOOLTIP = "把整段重复的发言压缩成一行摘要。只影响公共频道与喊话。"
L.TOGGLE_RAWLOG = "记录原始聊天语料"
L.TOGGLE_RAWLOG_TOOLTIP = "调试用：把最近的聊天消息（原始载荷与当时的判定结果）存进存档，最多 5000 条，登出或 /reload 时写入存档文件。用仓库里的 tests/export_corpus.lua 可导出成测试语料。"

L.SLIDER_THRESHOLD = "屏蔽阈值"
L.SLIDER_THRESHOLD_TOOLTIP = "玩家分值达到该值后被屏蔽。"
L.SLIDER_HALF_LIFE = "半衰期（分钟）"
L.SLIDER_HALF_LIFE_TOOLTIP = "分值每隔这段时间减半，越小恢复越快。滑块分段步进：1 小时内每格 1 分钟，1–24 小时每格 1 小时，更久每格 1 天（上限 14 天）。"
L.SLIDER_LOG_LIMIT = "过滤记录条数上限"
L.SLIDER_LOG_LIMIT_TOOLTIP = "过滤信息 tab 与存档中最多保留多少条记录。"
L.SLIDER_MIN_INTERVAL = "同玩家最小间隔"
L.SLIDER_MIN_INTERVAL_TOOLTIP = "同一玩家两次发言的最小间隔秒数。被拦下的发言不刷新计时。0 表示关闭。"

-- 滑块右侧显示的当前数值
L.SLIDER_VALUE_THRESHOLD = "%d 分"
L.SLIDER_VALUE_HALF_LIFE = "%d 分钟"
-- 半衰期达到整小时时改用小时显示（再往上以天显示，「4320 分钟」这类数值读不动）
L.SLIDER_VALUE_HALF_LIFE_HOURS = "%d 小时"
-- 24 小时及以上以天显示（与滑块的「按天调节」一致）
L.SLIDER_VALUE_HALF_LIFE_DAYS = "%d 天"
L.SLIDER_VALUE_LOG_LIMIT = "%d 条"
L.SLIDER_VALUE_MIN_INTERVAL = "%d 秒"

L.CHANNEL_GENERAL = "综合频道"
L.CHANNEL_ZONE = "其它区域频道"
L.CHANNEL_CUSTOM = "自定义频道"
L.CHANNEL_SAY = "说"
L.CHANNEL_YELL = "喊"
L.CHANNEL_WHISPER = "密语"
L.CHANNEL_PRIVATE = "私密"

L.BUTTON_ADD = "添加"
L.BUTTON_REMOVE = "删除"
L.BUTTON_RESET_SCORES = "清空评分记录"
L.BUTTON_BLACKLIST = "黑名单"
L.INPUT_PLACEHOLDER_KEYWORD = "输入关键词后回车添加"
L.INPUT_PLACEHOLDER_PLAYER = "输入玩家名后回车添加（需先见过该玩家）"
L.INPUT_WHITELIST_HINT = "输入玩家名后回车添加（同名跨服需补服务器名）"
-- 名单只按精确身份命中：定位不到具体角色、或同名跨服无法区分时，明确告诉用户怎么办
L.INPUT_PLAYER_UNRESOLVED = "定位不到该玩家：先等他在聊天里说话，或直接用右键菜单添加。"
L.INPUT_PLAYER_AMBIGUOUS = "同名但分属不同服务器：请补上服务器名，例如 张三-凤凰之神。"
-- 关键词只有「拦截」一种动作：命中即拦，评分交给行为信号
L.ACTION_BLOCK = "拦截"
-- 三个列表的空状态提示，列表为空时显示在内容顶部
L.LIST_EMPTY_KEYWORDS = "还没有关键词。"
L.LIST_EMPTY_SCORES = "还没有评分记录。"
L.LIST_EMPTY_BLACKLIST = "黑名单是空的。"
L.LIST_EMPTY_WHITELIST = "白名单是空的。"
L.LIST_SCORE_ONLY_FORMAT = "%.1f 分"
L.LIST_REASON_FORMAT = "触发：%s"
-- 内置关键词在列表右侧的标记（只在内置词后追加，不含逗号）
L.LIST_KEYWORD_BUILTIN_SUFFIX = "（内置）"
-- 名单行右侧的身份标记：认的是 GUID 身份，还是仅仅一个名字
L.LIST_IDENTITY_BOUND = "已绑定身份"
L.LIST_IDENTITY_NAME = "仅按名字"

L.CONTEXT_ADD_BLACKLIST = "加入黑名单"
L.CONTEXT_ADD_WHITELIST = "加入白名单"

-- 频道种类的显示名。键与 Core/Policy.lua 的 CHANNEL_KINDS 一致。
-- 过滤信息窗口的频道位优先显示真实频道名（判定记录的 channelName），
-- 这张表是回退：说/喊/密语等非频道事件、老存档记录与频道名不可读时用它。
L.KIND_NAMES = {
    general = L.CHANNEL_GENERAL,
    zone = L.CHANNEL_ZONE,
    custom = L.CHANNEL_CUSTOM,
    say = L.CHANNEL_SAY,
    yell = L.CHANNEL_YELL,
    whisper = L.CHANNEL_WHISPER,
    private = L.CHANNEL_PRIVATE,
}

-- 评分信号的中文显示名。Core 层只导出信号种类（ns.ScoreEngine.SIGNAL_KINDS），
-- 显示名集中在这里——符合「界面文本集中在 API/Locale.lua」的约束。
L.SIGNAL_NAMES = {
    repeatContent = "重复内容",
    floodRate = "刷屏速率",
    link = "链接",
    variantContent = "变体内容",
    periodicPattern = "周期刷屏",
}

-- 斜杠命令
L.SLASH_RESET_DONE = "评分记录已清空。"
-- %s 是实际生效的命令名（见 ChatWarden.lua 的 pickSlashCommand）
L.SLASH_USAGE_RESET = "用法：%s reset scores"
-- 语料记录状态：开关、当前条数、容量
L.SLASH_RAWLOG_STATUS_FMT = "语料记录：%s，已存 %d/%d 条"
L.SLASH_RAWLOG_CLEARED = "语料记录已清空。"
L.SLASH_USAGE_RAWLOG = "用法：%s rawlog [clear]"
-- 斜杠命令改名提示（只显示一次）
L.SLASH_RENAMED_NOTICE = "斜杠命令已改为 %s：原来的 /cw 与游戏自带的密语命令同名，会导致点击聊天里的玩家名无法进入密语。"
-- 命令名变化提示：第 1 个 %s 是现在的命令，第 2 个是上次生效的命令。
-- 变化原因可能不止「被其它插件占用」（也可能是候选顺序调整），措辞不下结论。
L.SLASH_CHANGED_NOTICE_FMT = "ChatWarden 斜杠命令变更为 %s（原为 %s）。"
-- 玩家键值升级为 GUID 后的一次性提示：旧的按名字存储的名单条目已丢弃
L.MIGRATE_IDENTITY_NOTICE = "玩家标识已升级为 GUID：旧的名单条目（按名字存储）已清空，需要重新添加；评分记录已自动合并。"

-- 管线看门狗（API/PipelineWatchdog.lua）：聊天事件在到、过滤回调不来的失联诊断。
-- 已实锤的故障形态（2026-12-19）：换层后客户端聊天锁定不解除，暴雪包装层静默跳过
-- 所有插件的过滤回调，消息照常显示但插件收不到——过滤、精简、评分全部失效。
L.WATCHDOG_LOCKDOWN_FMT = "聊天管线被客户端锁定已 %d 秒（换层/过图后偶发不解除）：过滤、精简与评分全部暂停，输入 /reload 恢复。"
L.WATCHDOG_LOCKDOWN_REMIND_FMT = "聊天管线仍被客户端锁定（已 %d 秒），过滤暂停中，/reload 可恢复。"
L.WATCHDOG_REREGISTERED = "过滤器与聊天事件失联，已自动重新注册；若本提示反复出现，请 /reload。"
L.WATCHDOG_ESCALATED = "过滤器重新注册后仍未恢复，建议 /reload 重建聊天管线。"
L.WATCHDOG_RECOVERED = "聊天管线已恢复。"
-- /cwz 状态里的管线一行：%s 是健康描述
L.SLASH_PIPELINE_STATUS_FMT = "管线：%s"
L.PIPELINE_OK = "正常"
L.PIPELINE_LOCKDOWN_FMT = "客户端聊天锁定中（已 %d 秒）"
L.PIPELINE_REREGISTERED = "失联（已自动重注册）"
L.PIPELINE_ESCALATED = "失联（重注册无效，建议 /reload）"

-- 斜杠命令 test 自检
L.SELFCHECK_KEYWORD = "包含模式应命中「求代练」"
L.SELFCHECK_POLICY_PRIVATE = "公会频道应归入私密类"
L.SELFCHECK_SCORE_BLOCKED = "含链接的单条消息在低阈值下应被判为屏蔽"
L.SELFCHECK_SUMMARY_FMT = "自检：PASS %d / FAIL %d"
L.SELFCHECK_FAIL_FMT = "自检失败：%s"
L.SELFCHECK_DEDUPE_SAME = "同 lineID 应产生相同去重键"
L.SELFCHECK_DEDUPE_DIFF = "不同 lineID 应产生不同去重键"

-- 过滤 tab
L.TAB_NAME = "过滤信息"
L.REASON_BLACKLIST = "黑名单"
L.REASON_DUPLICATE = "重复消息"
-- 拦截原因文本，格式与设计文档 §4.6 一致
L.REASON_KEYWORD_FMT = "关键词:%s"
L.REASON_SCORE_FMT = "分值 %.1f ≥ %.0f"
L.REASON_INTERVAL = "间隔过短"
L.CONDENSE_PREFIX = "[精简] "
L.CONDENSE_REPEAT_FMT = "%s ×%d"
-- 发送者身份是机密值（聊天锁定期间收到）时的占位显示名
L.SENDER_RESTRICTED = "（身份受限）"
-- 过滤信息窗口的行格式：时间、原因、发送者、频道、内容。
-- 发送者位不再包方括号：玩家链接的显示文本自带「[名字]」（与正常聊天窗一致），
-- 这里再包一层会显示成「[[名字]]」。
L.FILTERED_LOG_FORMAT = "[%s] [%s] %s (%s) %s"
L.PLUGIN_ERROR = "ChatWarden 内部错误：%s"

-- 过滤信息子分类（画布布局）：原因统计、颜色图例与只读预览
L.FILTERED_STATS_TITLE = "拦截原因统计（存档全部记录）"
L.FILTERED_LEGEND_TITLE = "颜色图例"
L.FILTERED_PREVIEW_TITLE = "最近记录预览（只读，最新在前）"
L.FILTERED_PREVIEW_EMPTY = "还没有被拦截的记录。"
L.FILTERED_PREVIEW_SUMMARY = "预览最近 %d 条 / 存档共 %d 条"
-- 预览行左半段：时间、原因、发送者
L.FILTERED_PREVIEW_META_FORMAT = "[%s] [%s] [%s]"
L.FILTERED_DISABLED_HINT = "「启用过滤信息 tab」已关闭：新的拦截消息不再记录。"
L.FILTERED_TAB_OPENED_HINT = "过滤信息 tab 已打开（若被设置面板挡住，关闭设置面板即可看到）。"
L.FILTERED_TAB_OPEN_FAILED = "过滤信息 tab 打不开：聊天窗口没能创建。"
L.FILTERED_CLEAR_HINT = "再点一次「%s」即可清空全部记录（5 秒内有效）。"
L.FILTERED_CLEAR_DONE = "过滤记录已清空。"

L.BUTTON_OPEN_FILTERED_TAB = "打开过滤信息 tab"
L.BUTTON_CLEAR_LOG = "清空记录"
L.BUTTON_CLEAR_LOG_CONFIRM = "确认清空？"

-- 小地图按钮
L.MINIMAP_STATUS_FORMAT = "状态：%s"
L.MINIMAP_STATUS_ENABLED = "|cff00ff00已启用|r"
L.MINIMAP_STATUS_DISABLED = "|cffff5030已停用|r"
L.MINIMAP_HINT_LEFT = "|cffffd100左键：启用 / 停用|r"
L.MINIMAP_HINT_RIGHT = "|cffffd100右键：打开设置|r"
L.MINIMAP_HINT_DRAG = "|cffffd100拖动：调整位置|r"
L.MINIMAP_TOGGLED_ON = "已启用聊天过滤。"
L.MINIMAP_TOGGLED_OFF = "已停用聊天过滤。"
L.MINIMAP_SETTINGS_COMBAT = "战斗中无法打开设置面板，请脱离战斗后再试。"

-- 原因种类（键与 ChatHook 写出的 reasonKey 一致）：统计与图例共用
L.REASON_LABEL = {
    keyword = "关键词",
    score = "评分",
    blacklist = "黑名单",
    duplicate = "重复消息",
    interval = "间隔过短",
}
L.REASON_DESC = {
    keyword = "命中过滤关键词",
    score = "发送者评分超过阈值",
    blacklist = "发送者已在黑名单中",
    duplicate = "短时间内重复发送同一内容",
    interval = "同一玩家两次发言间隔过短",
}

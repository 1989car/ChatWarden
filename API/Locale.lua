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

L.SLIDER_THRESHOLD = "屏蔽阈值"
L.SLIDER_THRESHOLD_TOOLTIP = "玩家分值达到该值后被屏蔽。"
L.SLIDER_HALF_LIFE = "半衰期（分钟）"
L.SLIDER_HALF_LIFE_TOOLTIP = "分值每隔这段时间减半。越小恢复越快。"
L.SLIDER_LOG_LIMIT = "过滤记录条数上限"
L.SLIDER_LOG_LIMIT_TOOLTIP = "过滤信息 tab 与存档中最多保留多少条记录。"
L.SLIDER_MIN_INTERVAL = "同玩家最小间隔"
L.SLIDER_MIN_INTERVAL_TOOLTIP = "同一玩家两次发言的最小间隔秒数。被拦下的发言不刷新计时。0 表示关闭。"

-- 滑块右侧显示的当前数值
L.SLIDER_VALUE_THRESHOLD = "%d 分"
L.SLIDER_VALUE_HALF_LIFE = "%d 分钟"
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
L.BUTTON_CLEAR = "清空"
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
L.CONTEXT_ADD_KEYWORD = "加入关键词"

-- 频道种类的显示名。键与 Core/Policy.lua 的 CHANNEL_KINDS 一致，
-- 写入过滤 tab 时把内部种类名换成中文。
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
    contact = "垃圾联系方式",
    link = "链接",
    garbage = "无意义字符",
    variantContent = "变体内容",
    periodicPattern = "周期刷屏",
}

-- 斜杠命令
L.SLASH_RESET_DONE = "评分记录已清空。"
L.SLASH_USAGE_RESET = "用法：/cw reset scores"
-- 玩家键值升级为 GUID 后的一次性提示：旧的按名字存储的名单条目已丢弃
L.MIGRATE_IDENTITY_NOTICE = "玩家标识已升级为 GUID：旧的名单条目（按名字存储）已清空，需要重新添加；评分记录已自动合并。"

-- /cw test 自检
L.SELFCHECK_KEYWORD = "包含模式应命中「求代练」"
L.SELFCHECK_POLICY_PRIVATE = "公会频道应归入私密类"
L.SELFCHECK_SCORE_BLOCKED = "含联系方式的单条消息在低阈值下应被判为屏蔽"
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
L.FILTERED_LOG_FORMAT = "[%s] [%s] %s (%s) %s"
L.PLUGIN_ERROR = "ChatWarden 内部错误：%s"

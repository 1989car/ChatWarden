-- Core 层的文案常量。API 层的界面文本在 API/Locale.lua。
-- 写法约定：模块用局部表定义，末尾 return 该表。
-- 这样离线测试可以用 loadfile 直接加载并拿到模块表。
local M = {}

M.STORAGE_KEYWORDS_TABLE = "关键词"
M.STORAGE_BLACKLIST_TABLE = "黑名单"
M.STORAGE_SCORES_TABLE = "自动评分"

return M

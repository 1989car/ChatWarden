# 设置项说明

设置入口：游戏「设置 → 插件 → ChatWarden」，或输入 `/cw`。父分类 ChatWarden 自身直接显示常规内容（六个开关、四个滑块、频道开关），下挂「关键词」「自动评分」「黑名单」「白名单」「过滤信息」五个子分类。

所有设置存放在账号级存档 `ChatWardenDB.settings` 下，换角色不丢失；改动立即生效并写入存档，没有「应用」按钮。

## 常规（父分类自身）

四个滑块（屏蔽阈值、半衰期、过滤记录条数上限、同玩家最小间隔）在滑块右侧同步显示当前数值，拖动时实时更新。

| 设置项 | 键名 | 默认值 | 作用 | 代码位置 |
| --- | --- | --- | --- | --- |
| 启用插件 | `enabled` | 开 | 总开关。关闭时注销全部聊天过滤器，不拦截任何消息 | `API/SettingsPanel.lua` 的 `registerToggle`，`API/ChatHook.lua` 的 `Enable`/`Disable` |
| 启用关键词过滤 | `keywordEnabled` | 开 | 是否启用整个关键词阶段：关闭后关键词不拦截（关键词本来就不参与评分） | `API/ChatHook.lua` 的 `EvaluateKeywords` |
| 启用自动评分 | `scoreEnabled` | 开 | 是否对消息累加评分并按阈值拦截 | `API/ChatHook.lua` 的 `BuildDecision` |
| 启用过滤信息 tab | `filteredTabEnabled` | 开 | 关闭后不再向过滤 tab 写入（窗口与已有内容保留） | `API/FilteredTab.lua` 的 `Write` |
| 豁免好友与队友 | `exemptFriends` | 开 | 好友、公会成员、队伍与团队成员不参与过滤与计分。作用于所有受检频道（综合、其它区域、自定义频道、说、喊、密语），公共频道同样豁免 | `Core/Policy.lua` 的 `ShouldInspect` |
| 精简重复内容 | `condenseEnabled` | 关 | 开启后把整段重复的发言压缩成一行摘要显示（如 `[精简] 刷屏 ×15`）。只影响公共频道与喊话，密语与私密频道不压缩。压缩后不比原文短就不改写 | `API/ChatHook.lua` 的 `BuildTransformedArgs`，`Core/Behavior.lua` 的 `Condense` |
| 屏蔽阈值 | `threshold` | 20 | 分值达到该值时拦截该消息并进入屏蔽状态，范围 5–50 | `Core/ScoreEngine.lua` 的 `Evaluate` |
| 半衰期（分钟） | `halfLifeMinutes` | 30 | 分值每隔这么久减半，范围 1–60，越小恢复越快 | `Core/ScoreEngine.lua` 的 `DecayedScore` |
| 过滤记录条数上限 | `logLimit` | 200 | 过滤 tab 与存档 `filteredLog` 最多保留的条数，范围 50–500 | `API/FilteredTab.lua` 的 `Write` |
| 同玩家最小间隔 | `minIntervalSamePlayer` | 3 | 同一玩家两次发言的最小间隔秒数，范围 0–60，0 表示关闭。被拦下的发言不刷新计时，所以持续刷屏的人必须真的等一会儿 | `Core/Behavior.lua` 的 `CheckInterval`/`MarkAccepted` |

行为规则（最小间隔、节奏采样、重复内容压缩）的状态只存在于内存，客户端重启即清空，不写进存档；写进存档的只有上面那两个设置项本身。

### 过滤频道

六个开关存在 `ChatWardenDB.settings.channels` 下，默认全开，由 `Core/Policy.lua` 的 `ShouldInspect` 读取。

| 设置项 | 键名 | 覆盖范围 |
| --- | --- | --- |
| 综合频道 | `general` | `CHAT_MSG_CHANNEL` 且 `zoneChannelID` 等于 `C_ChatInfo.GetGeneralChannelID()` |
| 其它区域频道 | `zone` | 其余 `CHAT_MSG_CHANNEL`（交易、寻求组队等） |
| 自定义频道 | `custom` | `CHAT_MSG_CHANNEL` 且频道类型为 `Enum.PermanentChatChannelType.Custom` |
| 说 | `say` | `CHAT_MSG_SAY` |
| 喊 | `yell` | `CHAT_MSG_YELL` |
| 密语 | `whisper` | `CHAT_MSG_WHISPER`、`CHAT_MSG_BN_WHISPER`，默认开了「豁免好友与队友」时只检查陌生人 |

公会、小队、团队、实例聊天不在开关范围内——它们恒定豁免，不过滤也不记分。

频道开关关闭时该频道一律不检查，优先级高于「豁免好友与队友」；豁免规则则只决定「这个人是否检查」，对上面六个受检频道一视同仁（公共频道里的好友、队友同样不拦不计分）。

## 关键词

画布布局列表编辑器：顶部输入框 + 「添加」按钮，回车等价于点击添加；下方列表按名称排序，每行显示「匹配模式 · 拦截」并带一个「删除」按钮。

- 新增词默认为「包含」模式，命中即拦下该条消息（`代练` 命中「求代练」）。
- 关键词不加分：评分只由行为信号决定，见 [scoring.md](scoring.md)。
- 内置 7 条默认词：代练、代打、工作室、外挂、脚本、代售、秒团——都是几乎只出现在广告里的词。交易与组队频道的日常词（招募、出售、带本等）不在内置表里，避免误伤正常聊天；需要的话自己加。
- 删除内置词会记入 `ChatWardenDB.removedBuiltin`，插件升级不会把它加回来。
- 关键词匹配规则见 [architecture.md](architecture.md) 与 `Core/KeywordFilter.lua`。

### 旧版存档的关键词形态

旧版插件把关键词存成数组：`keywords = { {word="代练", score=2, action="block"}, ... }`。这种表里数字下标与词名混在一起，一旦拿去排序就会触发 `attempt to compare string with number`（设置面板与聊天匹配两处都会崩）。

插件加载时会自动归一化：把数组条目折成按词名索引（`keywords["代练"] = { type = "包含", builtin = true }`），数字下标全部清掉，与内置词同名的条目以新形态为准。归一化由 `Core/Storage.lua` 的 `Storage.NormalizeKeywords` 完成，与存档 `version` 无关——旧存档即使已经写过 `version = 2`，只要留着数组形态也会被处理。

旧版「每词一个动作」模型（`action` = 拦截 / 加分，`weight` = 权重）的存档同样会被归一化：7 个计分类内置词（招募、收徒、拉人、出售、带本、带刷、私聊我）从词表移除并记入 `removedBuiltin`（用户自己改成过「拦截」的除外），其余词条上残留的 `action` / `weight` 字段被删除，词条收敛为 `{ type, builtin }`。这一步由 `Storage.NormalizeKeywordActions` 完成，同样幂等、与版本号无关。

## 自动评分

画布布局列表：按当前（衰减后）分值降序列出被记分的玩家，每行显示名字、分值与触发过的信号种类，行右侧从右往左依次为「删除」「黑名单」；顶部「清空评分记录」按钮会清空 `ChatWardenDB.scores`。

- 「黑名单」把该玩家写入 `ChatWardenDB.blacklist`，键是该玩家的唯一键（GUID；没有 GUID 时是 `name:` + 小写完整名），不需要再手输名字。
- 列表内容来自 `API/ScoreStore.lua` 的 `GetVisibleList`，只显示衰减后 ≥ 0.5 分的记录。打开设置面板时自动重建（画布的 `OnRefresh`）。
- 列表为空时在内容顶部显示一行灰色提示（`LIST_EMPTY_*`），有内容时隐藏。关键词与黑名单列表同样如此。
- 分值只能由插件按行为算出：旧版的「+1」「-1」手动加减分按钮已移除。

## 黑名单

画布布局列表：输入玩家名后回车或点「添加」。内部键是玩家的唯一键，前台显示完整名。

- 输入框按玩家名解析身份：唯一命中时存 GUID 条目，列表右侧显示「已绑定身份」；玩家名同名跨服时提示补上服务器名；插件从没见过这个玩家时提示先等对方发言或用聊天右键菜单添加。
- **只认精确身份**：填 `张三-凤凰之神` 只拦这一名角色，`张三-其它服` 不受影响；旧版「只填角色名就跨 realm 通配」的行为已取消。
- 玩家改名后仍在黑名单里——这靠 GUID 而不是名字。
- 黑名单优先于一切规则：即使对应频道被关闭、或该玩家在豁免名单里，仍然拦截。

## 白名单

画布布局列表：输入玩家名后回车或点「添加」，解析规则与黑名单一致。

- **只认精确身份**，不做跨 realm 扩展：白名单里放行 `张三-凤凰之神` 时，`张三-其它服` 仍会被过滤。
- 白名单命中后该玩家在**所有受检频道**都不被拦截，也不参与计分；但黑名单优先于白名单，同时在两者里的玩家仍被拦。
- 白名单早于频道开关判定，关闭某个频道不影响白名单放行。

## 过滤信息

- 「清空」复选框：勾选即清空过滤 tab 的显示内容与存档 `filteredLog`（值本身不会被保存，刷新后回到未勾选）。
- 被拦截消息的写入格式：`[时:分:秒] [原因] 发送者 (频道) 内容`，原因用颜色区分——关键词黄色、分值橙色、黑名单红色、重复消息蓝色、间隔过短紫色。

## 右键菜单

在任意聊天窗口里对玩家名点右键，可直接「加入黑名单」「加入白名单」或「加入关键词」，写入后立即生效，设置面板的列表同步刷新。

右键菜单能拿到暴雪传来的玩家 GUID 时，名单条目直接绑定身份（列表右侧显示「已绑定身份」）；拿不到时按完整名登记（显示「仅按名字」），等该玩家下次发言拿到 GUID 后自动升级为身份条目。

玩家身份、唯一键与迁移规则详见 [player-identity.md](player-identity.md)。

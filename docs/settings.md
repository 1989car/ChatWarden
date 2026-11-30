# 设置项说明

设置入口：游戏「设置 → 插件 → ChatWarden」，或输入 `/cw`。父分类 ChatWarden 自身直接显示常规内容（开关、三个滑块、频道开关），下挂「关键词」「自动评分」「黑名单」「白名单」「过滤信息」五个子分类。

所有设置存放在账号级存档 `ChatWardenDB.settings` 下，换角色不丢失；改动立即生效并写入存档，没有「应用」按钮。

## 常规（父分类自身）

三个滑块（屏蔽阈值、半衰期、过滤记录条数上限）在滑块右侧同步显示当前数值，拖动时实时更新。

| 设置项 | 键名 | 默认值 | 作用 | 代码位置 |
| --- | --- | --- | --- | --- |
| 启用插件 | `enabled` | 开 | 总开关。关闭时注销全部聊天过滤器，不拦截任何消息 | `API/SettingsPanel.lua` 的 `registerToggle`，`API/ChatHook.lua` 的 `Enable`/`Disable` |
| 启用关键词过滤 | `keywordEnabled` | 开 | 是否启用整个关键词阶段：关闭后关键词既不拦截也不计分，其它评分信号照常 | `API/ChatHook.lua` 的 `EvaluateKeywords` |
| 启用自动评分 | `scoreEnabled` | 开 | 是否对消息累加评分并按阈值拦截 | `API/ChatHook.lua` 的 `BuildDecision` |
| 启用过滤信息 tab | `filteredTabEnabled` | 开 | 关闭后不再向过滤 tab 写入（窗口与已有内容保留） | `API/FilteredTab.lua` 的 `Write` |
| 豁免好友与队友 | `exemptFriends` | 开 | 好友、公会成员、队伍与团队成员不参与过滤与计分。作用于所有受检频道（综合、其它区域、自定义频道、说、喊、密语），公共频道同样豁免 | `Core/Policy.lua` 的 `ShouldInspect` |
| 关键词命中计入评分 | `keywordCountsAsScore` | 开 | 被 `block` 关键词拦截的消息是否也给发送者 +1 分；`score` 词始终按权重计分 | `API/ChatHook.lua` 的 `BuildDecision` |
| 屏蔽阈值 | `threshold` | 20 | 分值达到该值时拦截该消息并进入屏蔽状态，范围 5–50 | `Core/ScoreEngine.lua` 的 `Evaluate` |
| 半衰期（分钟） | `halfLifeMinutes` | 30 | 分值每隔这么久减半，范围 1–60，越小恢复越快 | `Core/ScoreEngine.lua` 的 `DecayedScore` |
| 过滤记录条数上限 | `logLimit` | 200 | 过滤 tab 与存档 `filteredLog` 最多保留的条数，范围 50–500 | `API/FilteredTab.lua` 的 `Write` |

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

画布布局列表编辑器：顶部输入框 + 「添加」按钮，回车等价于点击添加；下方列表按名称排序，每行显示「匹配模式 · 动作」并带「设为拦截 / 设为加分」与「删除」两个按钮。

- 新增词默认为「包含」模式 + 「拦截」动作，即子串命中就拦（`代练` 命中「求代练」）。
- 动作为「拦截」时，命中即拦下该条消息；动作是「加分」时只计入评分（默认 2 分），由阈值与衰减决定是否屏蔽。
- 内置 14 条默认词：7 条广告词为「拦截」，7 条泛商业词（招募、收徒、拉人、出售、带本、带刷、私聊我）为「加分」，避免误伤正常的交易与组队聊天。
- 删除内置词会记入 `ChatWardenDB.removedBuiltin`，插件升级不会把它加回来。
- 关键词匹配规则见 [architecture.md](architecture.md) 与 `Core/KeywordFilter.lua`，动作语义见 [scoring.md](scoring.md)。

### 旧版存档的关键词形态

旧版插件把关键词存成数组：`keywords = { {word="代练", score=2, action="block"}, ... }`。这种表里数字下标与词名混在一起，一旦拿去排序就会触发 `attempt to compare string with number`（设置面板与聊天匹配两处都会崩）。

插件加载时会自动归一化：把数组条目折成按词名索引（`keywords["代练"] = { type = "包含", action = "block", builtin = true }`），数字下标全部清掉，用户原有的动作与权重保留，与内置词同名的条目以新形态为准。归一化只做一次，之后存档里不再出现数组形态。归一化由 `Core/Storage.lua` 的 `Storage.NormalizeKeywords` 完成，与存档 `version` 无关——旧存档即使已经写过 `version = 2`，只要留着数组形态也会被处理。

## 自动评分

画布布局列表：按当前（衰减后）分值降序列出被记分的玩家，每行显示名字、分值与触发过的信号种类，行右侧从右往左依次为「删除」「黑名单」「-1」「+1」；顶部「清空评分记录」按钮会清空 `ChatWardenDB.scores`。

- 「+1」/「-1」手动加减 1 分并刷新 `updated`，加到 100 封顶，减到 0 时直接删掉该条记录。
- 「黑名单」把该玩家写入 `ChatWardenDB.blacklist`（键为该玩家名的小写形式），不需要再手输名字。
- 列表内容来自 `API/ScoreStore.lua` 的 `GetVisibleList`，只显示衰减后 ≥ 0.5 分的记录。打开设置面板时自动重建（画布的 `OnRefresh`）。
- 列表为空时在内容顶部显示一行灰色提示（`LIST_EMPTY_*`），有内容时隐藏。关键词与黑名单列表同样如此。

## 黑名单

画布布局列表：输入玩家名后回车或点「添加」。键为小写的完整名，另存显示名。

- 只填角色名（如 `张三`）时屏蔽所有 realm 的同名角色。
- 填 `张三-凤凰之神` 时只屏蔽该 realm。
- 黑名单优先于一切规则：即使对应频道被关闭、或该玩家在豁免名单里，仍然拦截。

## 白名单

画布布局列表：输入 `名字-服务器` 后回车或点「添加」。键为小写的完整名，另存显示名。

- **只做精确匹配**，不做跨 realm 扩展：白名单里写 `张三-凤凰之神` 时，只放行这一名角色，`张三-其它服` 仍会被过滤。
- 因此手输时建议写完整名；右键菜单「加入白名单」会自动填入完整名。
- 白名单命中后该玩家在**所有受检频道**都不被拦截，也不参与计分；但黑名单优先于白名单，同时在两者里的玩家仍被拦。
- 白名单早于频道开关判定，关闭某个频道不影响白名单放行。

## 过滤信息

- 「清空」复选框：勾选即清空过滤 tab 的显示内容与存档 `filteredLog`（值本身不会被保存，刷新后回到未勾选）。
- 被拦截消息的写入格式：`[时:分:秒] [原因] 发送者 (频道) 内容`，原因用颜色区分——关键词黄色、分值橙色、黑名单红色。

## 右键菜单

在任意聊天窗口里对玩家名点右键，可直接「加入黑名单」「加入白名单」或「加入关键词」，写入后立即生效，设置面板的列表同步刷新。

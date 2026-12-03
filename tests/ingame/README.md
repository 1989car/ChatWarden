# ChatWarden 真机验证脚本

`verify.lua` 用于在魔兽世界：无限（Forever，Interface 16001）真实客户端里验证离线测试覆盖不到的 API 行为。它是独立测试脚本，**不加入 `.toc`**，不会被插件自动加载，也不替代 `lua5.1 tests/run.lua`。

脚本不会调用 `SendChatMessage`，不会向频道或密语发言，也不会点击菜单按钮。消息通过过滤器回调或本地聊天框 `AddMessage` 构造。

## 前置条件

1. 把插件放入客户端并启用 ChatWarden，修改插件后先 `/reload`。
2. 执行 `/console scriptErrors 1`，避免被 `securecallfunction` 包装的错误静默漏掉。
3. 执行 `/chatwarden status`，确认“启用=true”。机密值模拟需要 ChatHook 已注册。
4. 建议先备份账号级 `ChatWardenDB.lua` 存档；详细步骤见[游戏内手工验证清单](../../docs/verification-checklist.md)。

## 运行方式

### 无限工坊桥接（推荐）

把 `verify.lua` 的**完整文件内容**放入 `mcp__wuxian__run` 或 `try` 的 Lua 代码/脚本正文参数，一次执行整个 chunk。传入的是文件全文，不是文件路径；不要添加 `require`、`loadfile`，也不要删去最外层 `do ... end`。

### `/run`

在支持完整 Lua chunk 的 `/run` 输入环境中粘贴全文并一次执行。普通聊天输入框有长度限制，不能把脚本拆成多段分别运行，否则局部状态和清理逻辑会丢失；这种情况下改用桥接方式。

## 输出解读

脚本按 A–G 分组输出：

- `PASS n`：通过的自动断言数。
- `FAIL m`：失败的自动断言数；每个失败项前有 `FAIL -` 明细，组内异常和清理异常也计入失败。
- `需人工确认 n`：自动脚本不能可靠覆盖的真机场景，不计入失败。

每组用 `pcall` 隔离，单组失败不会中断后续组。最后输出总计。可重复执行：临时过滤器会注销，临时黑名单与设置值会还原，测试聊天窗会关闭，`ChatWardenDB.__verify` 会恢复旧值。

## 自动覆盖范围

| 组 | 验证内容 |
| --- | --- |
| A | 过滤器 API 存在、注册/注销、`true` 表示拦截、回调签名与两个假聊天框的调用计数 |
| B | `canaccessvalue` 存在；模拟文本不可访问时 ChatHook 前置检查放行 |
| C | 已注册的 ChatWarden 分类可按 ID 取回，父分类自身的常规项与五个子分类、两级关系及垂直/画布布局正确 |
| D | 临时聊天窗创建、ID、停靠、消息写入/读回，以及 `doNotSave=true` 不写窗口名 |
| E | `ChatTypeInfo.CHAT_WARDEN_FILTERED` 已登记且含 `r/g/b` |
| F | 两种好友菜单 tag 各追加一个“加入黑名单”和一个“加入白名单”描述 |
| G | `ChatWardenDB` 临时键写入、读回与清理 |

## 仍需人工确认真机行为

1. **真实多聊天框与 `lineID` 去重**：A 组只直接调用过滤器处理链。用两个订阅同一频道的聊天框配合真实发言，确认过滤记录只有一条、评分不重复增加。
2. **真实聊天锁定**：普通 Lua 不能构造暴雪机密值。B 组只模拟 `canaccessvalue` 对文本返回 `false`；锁定期间暴雪包装层是否跳过回调，仍需配合真实锁定场景观察。
3. **设置面板视觉效果**：点击 ChatWarden 父分类，确认常规内容（开关、三个滑块、频道开关）直接显示、滑块右侧有当前数值；展开/收起确认五个子分类缩进、两级折叠及画布内容显示正常。
4. **聊天设置与自定义类型路径**：打开聊天设置窗口列表，确认没有“过滤信息”或“ChatWarden验证临时窗”多余条目；观察标签上色、窗口列表和聊天类型下拉是否报错。
5. **真实右键入口**：分别在聊天玩家名与好友列表中右键在线、离线玩家，确认两个按钮与暴雪原有条目共存、没有重复项。F 组不打开菜单，也不执行按钮回调。
6. **重载后的持久化**：G 组会立即删除临时键，不能证明 SavedVariables 已落盘；脚本不会自动 `/reload`。

持久化可用一个独立临时键手工验证：

```text
/run ChatWardenDB.__verifyReload = 1
/reload
/dump ChatWardenDB.__verifyReload
```

第三条应输出 `1`。随后清理并再次重载，避免把测试键写进真实存档：

```text
/run ChatWardenDB.__verifyReload = nil
/reload
```

其它需要真实玩家配合的功能测试，继续按[游戏内手工验证清单](../../docs/verification-checklist.md)执行。

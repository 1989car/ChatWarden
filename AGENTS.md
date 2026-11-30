---
name: wow_addon_dev
description: ChatWarden —— 魔兽世界插件项目（Lua 5.1）开发指南
---

## 项目概述

ChatWarden 是一个魔兽世界（World of Warcraft）插件项目。

- 使用魔兽世界沙箱化的 **Lua 5.1** 环境（无标准库 `io`/`os`/`require` 等，只能调用暴雪提供的 API）
- 插件由 **`.toc` 元数据文件**、Lua 脚本组成，可选 XML 布局文件
- 目标客户端版本 魔兽世界：无限，Interface: 16001，编码时需注意 API 的版本差异

## 领域知识参考

魔兽世界界面自定义（UI/API）的权威参考：

- **<https://warcraft.wiki.gg/wiki/Warcraft_Wiki:Interface_customization>**

- **本项目根目录下的'wow-ui-source-forever'**

涵盖：插件结构（`.toc`）、事件系统、Widget API、FrameXML、脱字符与聊天系统、宏与斜杠命令等。编写或查阅 API 时以此为第一来源。

## 文件结构（目标约定）

当前仓库尚在初始化阶段，插件按魔兽世界标准结构组织：

- `ChatWarden.toc` – 插件元数据与加载顺序
- `*.lua` – 插件逻辑代码（按 `.toc` 中声明的顺序加载）
- `*.xml` – （可选）布局与模板
- `docs/` – 项目文档
- `tests/` – 测试

## 常用命令

- 游戏内测试：`/reload`（重载 UI，验证改动）
- 文档校验：`npx markdownlint docs/`
- 纯 Lua 插件无需构建步骤；目前没有打包/构建系统

## 代码规范

- 遵守 Lua 5.1 语法与 WoW 沙箱限制（禁止 `io`、`os.execute`、`loadfile` 等不可用函数）
- 事件驱动：优先使用事件注册/回调，避免 `OnUpdate` 轮询
- 命名空间：使用 `local` 与插件私有表，避免污染全局命名空间
- Forever（魔兽世界：无限，Interface 16001）专属：
  - `.toc` 中写 `## Interface: 16001`；接口号的数值大小不代表 API 家族，不要套用 Retail 接口号做版本测试
  - 版本/兼容检测以运行时 `select(4, GetBuildInfo())` 的第四返回值为准，发布前与客户端实际值核对
  - 不杜撰 Forever 专属的项目 ID 或常量；无法唯一区分客户端时，采用分目标打包配置 + 运行时构建校验

## 文档规范

行文简明、具体、信息密度高。
写作要让刚接触本代码库的新开发者也能理解，不要假设读者是你所写主题或领域的专家。

## 行为边界

- ✅ **必须做：** 新文档写入 `docs/`，遵循风格示例；Lua 代码遵守 WoW API 与 5.1 环境限制
- ⚠️ **先询问：** 对现有文档或插件核心结构进行大幅修改之前
- 🚫 **禁止：** 修改魔兽世界客户端安装目录下的任何文件、编辑与本插件无关的配置、提交机密信息
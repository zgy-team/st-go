<div align="center">

# ST-Go

**把酒馆带在身边，把生成留给电脑。**

SillyTavern 独立手机客户端 · Android 优先 · 原生阅读 · 远程控制

![Platform](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)
![Flutter](https://img.shields.io/badge/Flutter-Dart-02569B?logo=flutter&logoColor=white)
![Status](https://img.shields.io/badge/Status-Development-F59E0B)

[功能介绍](#功能介绍) · [快速开始](#快速开始) · [开发路线](#开发路线) · [开发指南](AGENTS.md)

</div>

---

## 关于 ST-Go

ST-Go 面向希望在手机上轻松使用 SillyTavern（酒馆）的用户。手机是遥控器和阅读器，电脑继续负责酒馆原生生成、模型调用和扩展运行。

它不是一个嵌套酒馆网页的浏览器，也不是手机端重新实现一整套酒馆。阅读、聊天管理和遥控交互由 Flutter 原生界面承载；需要执行生成或楼层操作时，通过配套的 [st-remote](https://github.com/zgy-team/st-remote) 插件交给电脑。

```mermaid
flowchart LR
    A["📱 ST-Go<br/>阅读 · 输入 · 遥控"] <-->|HTTPS · 快照与任务回执| B["SillyTavern<br/>st-remote 插件"]
    B <--> C["🖥️ 电脑酒馆<br/>原生生成 · 扩展"]
    C --> D["模型 / 生图服务"]
```

> [!IMPORTANT]
> 当前为开发预览阶段，尚未发布正式稳定版。遥控核心已落码并完成部分主机侧测试，真实 Android、同源配图真机加载、长聊天性能和断线恢复仍需验收。建议使用独立测试账号和非重要聊天，不要直接用于关键数据。

## 功能介绍

### 已实现的开发版功能

| 功能 | 说明 |
| :--- | :--- |
| 📚 角色与聊天 | 登录（登录页安全记忆最近 5 个成功登录的服务器地址，不含账号/密码/Cookie）、角色列表、角色详情、聊天列表和头像加载 |
| 📖 原生阅读 | 全局/角色级正文标签投影（角色覆盖优先、可恢复回落全局，按服务器 + 账号 + 角色隔离）、酒馆显示正则、白名单 HTML/安全 Markdown 原生渲染、超长正文折叠、窗口化渲染缓存、历史快照（v1.15.0+20 起缓存首屏只读最新一页，向上滚动/失败重试按需前插更早页并拒绝迟到旧页；在线快照仍全量替换为权威列表，搜索/导出/楼层操作/旧楼深链按需补全缓存并保留阅读锚点，仅主机 L1/L2）、本地搜索、楼层定位、只读查看不同回复版本、楼层长按复制当前版本原始正文、同源聊天配图加载/全屏缩放查看/保存/失败重试、离屏取消在途配图下载、设备内存档位缓存（低档 32MiB 图片/80 楼窗口，标准 64MiB/160 楼）、低内存回调清理缓存与全屏降采样、电脑追加新楼时累计「有新内容」提示且不强制跳底（点击定位最新）、断网离线横幅与恢复联网自动完整对账、320dp/200% 字体下操作面板可滚动与弹窗可用（主机侧 L1/L2 通过，真机待验）；v1.19.0+24 起真实用户向上拖动接近窗口顶部（距顶部≤2 楼）时在占位 loader 进入视口前预取更早一页并保留锚点，仍仅主机 L1/L2、真机待验。v1.20.0+25 起显示正则的已编译 pattern 按宏替换后的最终文本做 128 条有界 LRU 复用（区分 flags、缓存非法 pattern 跳过结果），短正文 4 脚本 4 万次调用约 13.3→9.7µs/轮、2000 楼冷渲染中位约 903→867ms（主机 L1 小幅改善，真机与真实金样待验）；v1.21.0+26 起正文标签/清洗热路径静态正则预编译与 unwrap 标签集有界 LRU、修复 CRLF 交互文档围栏漏判，2000 楼冷渲染中位约 866.5→778.6ms（约 -10%，主机 L1，真机与真实金样待验）；v1.22.0+27 起未变化楼层复用已渲染 Widget、深度顺移不再使普通正则楼层的渲染缓存整窗失效（新增/编辑一楼只重新投影变化楼；主机 L1/L2，真机与真实金样待验）；v1.23.0+28 起显示正则执行语义对照真实 SillyTavern 1.19.0 公开源码（`regexFromString`、unicode `u`、`substituteRegex` 0/1/2/其他、`$$`/`$&` 字面、`$12`/`$<name>` 捕获与 `{{match}}`/trim 顺序）对齐，13 项 L1 源码契约金样旧 Dart 实现 10 项失败、新实现全部通过（仅主机 L1，真实运行酒馆+插件 L3/真机与复杂卡片待验）；v1.24.0+29 起 `SillyTavernClient.settingsGet()` 解析真实 ST 1.19 `/api/settings/get` 的 `settings` JSON 字符串（兼容对象与 `data.settings` 包装，畸形响应报 BAD_RESPONSE），修复真实酒馆显示正则在客户端被静默当空的问题；隔离真实 ST 1.19.0 + st-remote 0.1.22 L3 客户端读路径与插件浏览器原生回归已跑通（仅主机隔离环境，Android 应用端到端 L3 与真机待验）；v1.25.0+30 起阅读器按楼层 memo 复用未变化楼层的 `DisplayRequest` 与 FNV 请求 key（消息对象、swipe、depth、标签值与正则对象不变才复用，切账号/聊天/窗口重载/内存压力清空），主机 5 个长正文楼层×300 次列表重建的 key 路径中位约 19.5→4.6ms（约 -77%，仅 L1 微基准，真机/真实金样待验）；v1.26.0+31 起阅读器底部输入栏新增「跳转到楼层」：按 1-based 楼层号直达并高亮目标（预填当前可视顶楼，支持回车/按钮提交与取消），非法或越界输入在弹窗内提示不跳转；窗口化旧楼先一次性补全完整缓存并保留阅读锚点，加载期间若在线快照更换或缩短则作废旧目标、越界提示当前总楼数且不误跳；跳转只读、不产生服务器写请求并保留草稿；320dp+200% 字体入口/弹窗/跳转后页面不溢出（主机 L1/L2，真机与真实酒馆 L3 待验）；v1.27.0+32 起编辑楼层弹窗改用独立 `_EditFloorDialog` State 持有输入控制器并在退场时自动释放，去除点击「发送编辑」后的固定 250ms 延时，立即进入既有核对/入队流程；取消不产生写请求、保留原文与草稿，320dp+200% 字体可用（主机 L1/L2，真机与真实酒馆 L3 待验）；v1.28.0+33 起导出确认弹窗对消息列表做不可变快照并按当前格式/时间戳选项缓存导出字符串，确认期间后台列表追加不会混入已确认内容；复制加入忙态/防重复提交与失败内联提示，复制/保存/分享在途时阻止遮罩与返回关闭，完成后仍关闭并提示（主机 L1/L2，真机与真实酒馆 L3 待验）；v1.31.0+36 起聊天配图缓存 `refresh` 替换同路径条目前先调用 `_dropEntry` 同步扣除旧条目字节，修复重试已由其它楼层缓存的图片时字节账本重复累计（4→8）并误淘汰预算内图片的问题；3 项缓存单测 + 1 项真实重试 Widget 回归在旧实现 `+20 -4` 失败，新实现定向 image 24 项三轮、全量 app 179 三轮、各包 analyze 0、format 118 files 0 changed（主机 L1/L2，真机与真实酒馆 L3 待验；代码提交 `70685025e74aece8101b2439307a4d0a6f4b4fd8`（`7068502`，基点 `2bf0b9a`），CI run `51841498436` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/image 24 各三轮、全量 app 179 三轮、各包 analyze 0、format 118 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.31-validation-post-2026-12-26.txt`；v1.35.0+40 起配图 refresh 立即取消同路径旧可取消 HTTP 请求，旧调用方继承替代请求的结果/错误而不误显示缺失，连续 refresh 与离屏 release 语义保持（4 项缓存单测 + 1 项同路径双楼层重试 Widget 回归，旧实现前 3 项 `+24 -3` 失败；主机 L1/L2，真机与真实酒馆 L3 待验） |
| 🔄 免刷新同步 | 任务与快照双通道：文字完成、电脑主动编辑/追加、迟到图片字段/占位槽与真实配图自动更新；监听设备网络状态，离线暂停空闲轮询并显示离线横幅、保留草稿与待定请求，恢复联网立即 `observe`、用原 `requestId` 对账并强制完整快照刷新（即使聊天版本未变）；保留搜索与草稿；快照只改一楼或尾部追加时未变化楼层复用 Widget 不重建（v1.22.0+27，主机侧 L1/L2，真机网络切换与滚动性能待验）；v1.33.0+38 起快照替换后按发送时间/完整内容指纹把只读 swipe 视图一对一迁移到原楼新下标，电脑删除前楼或插入新楼后仍展示原楼所选版本而不套到下一楼，无法证明归属或目标版本不足时保守丢弃（仅主机 L1/L2，真机待验）；v1.34.0+39 起阅读器被通知/聊天入口的新阅读页覆盖时暂停协调器同步，返回原阅读页后经 `RouteObserver` 自动重新挂接并补拉覆盖期间的文字与迟到图片、继续跟踪后续更新（主机 L1/L2，真机与真实酒馆 L3 待验） |
| 🎮 电脑遥控 | 查询接单状态、发送消息、编辑 / 删除 / 重新生成楼层、同角色聊天切换、柏宝绘手动 tag（助手楼、能力门 + 确认弹窗、不自动重试；主机侧 L1/L2 通过，真实插件待验） |
| 🔐 账号隔离与凭据 | 缓存、草稿、阅读偏好与待定请求按服务器 + 已认证账号隔离；安全存储失败不回退明文，网络层强制 HTTPS；v1.32.0+37 起注销先落只含旧 session_id 的无凭据墓碑，凭据清除失败明确提示且重启不恢复旧会话，晚到旧注销不清理新登录会话 |
| 📝 草稿与任务 | 本地草稿、请求先落盘再发送、超时/失联结果核对待定状态，未知结果不重复提交；v1.36.0+41 起草稿异步加载期间已输入的内容不再被迟到旧草稿覆盖并自动防抖落库（按账号/仓库守卫，主机 L1/L2）；v1.37.0+42 起切换账号/同步协调器前先把旧仓库仍在 400ms 防抖期的新草稿或已清空的删除落盘，显式指定旧仓库避免草稿串到新账号（双仓库真实 Widget+SQLite 回归，主机 L1/L2） |
| 🔔 后台与通知 | Android 前台服务、通知入口和聊天深链已接入，实际后台行为待真机验收 |
| 🎨 阅读外观 | 跟随系统 / 浅色 / 深色、字号和行高调整；v1.38.0+43 起按服务器+账号加载阅读样式时，迟到的旧偏好不会覆盖用户刚调整的字号/行高或恢复默认，旧值丢弃、新选择落盘 |
| 📤 聊天导出 | TXT / Markdown / JSON，复制、保存及系统分享；「包含时间戳」关闭后正文、JSON 与保存/分享文件名都不含发送或导出时间；分享前请检查内容 |
| 🧰 诊断 | 连接与本地缓存基础诊断 |

### 下一步重点

- 真实酒馆显示正则金样、复杂卡片保真与可取消的后台 isolate 投影/正则（v1.20.0+25 已补显示正则编译结果有界 LRU 复用，v1.21.0+26 已消除正文标签与清洗热路径逐次构造 RegExp，v1.22.0+27 已补逐楼 Widget 复用与普通正则 depth 缓存键归一化；v1.23.0+28 已按真实 SillyTavern 1.19.0 公开源码直接执行生成 13 项 L1 显示正则契约金样并对齐 Dart 语义；v1.24.0+29 已补客户端解析真实 ST 1.19 `settings` JSON 字符串并在隔离真实 ST L3 验证显示正则生效、插件浏览器 native 回归通过，但 Android 应用端到端真实酒馆 L3、复杂卡片保真、列表容器级优化与 isolate 仍待补；v1.25.0+30 已补逐楼请求/key memo 复用（仅主机 L1/L2），列表容器级全量 `itemBuilder`、isolate 与持久化渲染缓存仍待补）。
- 同源配图与柏宝绘手动 tag 的真实插件/真机验收、Android 真机低内存档探测与缓存表现验证；楼层管理进一步强化（已补本地复制正文）与移动端单手/大字体视觉体验；v1.26.0+31 已补底部输入栏「跳转到楼层」窗口旧楼补全、非法/越界与并发快照保护、320dp+200% 字体回归（仅主机 L1/L2，真机待验）；v1.27.0+32 已修复编辑楼层弹窗固定 250ms 延时释放 controller 的问题，改由弹窗 State 持有/释放并即时提交（仅主机 L1/L2，真机待验）；v1.28.0+33 修复导出确认弹窗复制失败无反馈、在途可被遮罩关闭丢失结果、确认内容与导出内容可能不一致（仅主机 L1/L2，真机待验）。
- Android 模拟器（Pixel9_API36，非真机）已验证 debug/release 构建、安装与登录页启动，并跑通 2000 楼 fixture 独立 bench（`md`/`mixed` 各 3 轮冷启动：build p50 4.8–5.5ms、raster p50 27.7–31.1ms 受 SwiftShader 软件光栅限制、PSS 158.7–159.6MB）；v1.14.0+19 在 `android/app/build.gradle.kts` 启用 `jniLibs.useLegacyPackaging=true` 压缩 native 库后，同代码同版本 arm64 release split 从 28,474,812 bytes（27.16MiB，未过门禁）受控降到 13,736,572 bytes，终包 v1.14.0+19 为 13,736,552 bytes（13.10MiB，-51.76%），通过 ≤25MiB 体积子门禁；v1.14.0+19 arm64（2019）与 x86_64（4019）release split 均干净安装成功，登录页各 3 次冷启动正常（arm64 3467/3857/3391ms、PSS 190,310KB；x86_64 2148/1250/1195ms、PSS 94,078KB，仅软件模拟器冒烟）、logcat 无 FATAL/MissingPlugin/UnsatisfiedLink，`tooling/check_apk_size.py` 终包各复跑三次通过。最近服务器列表真实登录持久化未在模拟器验收，生产阅读器 2000 楼（DB/图片管线）、耗电、真实网络切换、参考真机 A/B 与真实酒馆 L3 仍需补验，M0.5 阶段门禁未通过。v1.14.0+19 交付提交 `9626a42`，CI `51793394512` 成功，实际 SHA 复跑协议 19/客户端 33/渲染 34/应用 148 通过；v1.15.0+20 进一步把快照分页接入阅读器（尾窗首屏、向上按需前插、迟到页拒绝、权威全量替换与搜索/导出/楼层操作补全），新增 6 项阅读器窗口回归与 1 项主机 DB 微基准，全量 app 155 项通过（真机窗口性能待验）。v1.16.0+21 将渲染请求/缓存 key 的 64 位 FNV-1a 从逐字符 BigInt 改为原生 64 位整数回绕实现，10k 正文哈希 0.73–0.81ms→0.011–0.012ms、缓存命中 0.74–0.79ms→0.017–0.018ms，输出 key 金样逐位一致（主机 L1，非真机）；v1.17.0+22 修复离线期间在飞 `observe` 成功回执清掉 `OFFLINE` 错误的竞态（旧代码确定性回归失败、新代码通过，联网后重新对账），全量 app 156 项、render 包 37 项通过；提交 `3e4b66a`（v1.16.0+21）与 `5b0fe57`（v1.17.0+22），CI run `51802808384` / `51803297085` 成功；v1.18.0+23 预编译 HTML 清洗/显示管线的静态正则并跳过无属性标签的空属性解析，10k 混合正文冷渲染 3.16–3.24ms→2.75–2.78ms（约 13–14%，主机 L1 非真机），新增 3 项源码约束/清洗回归，render 包 40 项通过；提交 `77d5266`（基点 `d30fa32`），CI run `51805457561` 成功，推送后实际 SHA 复跑 render 40 / client 33 / protocol 19 / app 156、analyze 0、format 0 changed。v1.19.0+24 阅读器窗口预取：真实用户向上滚近窗口顶部（`ScrollStart/ScrollUpdate` 带 `dragDetails` 置位）时在占位 loader 进入视口前触发更早一页前插，保留一页大小、锚点恢复、`fetchedAt/totalCount/相邻下标/generation` 校验、在线权威全量替换与搜索/导出/楼层操作补全；新增 1 项真实入口 Widget 回归（旧仅 loader 触发逻辑 `Expected: <1> Actual: <0>` 失败，新逻辑通过），`reader_window_test.dart` 7 项三轮、全量 app 157 项三轮、analyze 0、format 0 changed；仅主机 L1/L2，真机窗口性能/耗电待验；提交 `eb107c9`（基点 `f3373b8`），CI run `51807942864` success，推送后实际 SHA 复跑 reader_window 7 项三轮、全量 app 157、render 40、client 33、protocol 19、analyze 0、format 0 changed。v1.20.0+25 显示正则编译缓存：`display_regex.dart` 为 `applyDisplayRegexScript` 增加按宏替换后最终 pattern 文本索引的 128 条有界 LRU（保留 flags 隔离、非法 pattern 缓存跳过），避免每楼/每次重渲染重复解析并编译 RegExp；新增 `display_regex_cache_test.dart` 3 项回归（静态复用计数、宏/flags 隔离、LRU 淘汰与非法跳过）三轮通过，render 包 43 项、全量 app 157 项三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed；主机 L1 短正文 4 脚本×10000 轮（4 万次）旧中位 130ms→新中位 97ms（约 -25%，13.3→9.7µs/轮），2000 楼冷渲染中位 903.2→866.5ms（约 -4%，JIT 噪声内小幅改善，p95 约 3.06→2.98ms），输出/渲染 key 语义不变；提交 `a6891fc`（基点 `b851785`），CI run `51810309163` success，推送后实际 SHA 复跑 app 157 项三轮、cache 回归三轮、render 43、client 33、protocol 19、analyze 0、format 112 files 0 changed。v1.23.0+28 显示正则对照真实 SillyTavern 1.19.0 公开源码（提交 06bde939f）由 Node 直接执行 engine.js/utils.js 生成 13 项 L1 源码契约金样（输入全合成、仅 mock char/user/newline 宏环境；不读取真实账号/聊天）；旧 Dart 实现确定性失败 10 项（裸 pattern 与 `/foo`、`/foo/`、`//` 边界、unicode `u`、`$$` 字面、`$12` 捕获编号、`$<missing>`、`substituteRegex=2` 转义 `/`、未知值不展开等），新实现按 ST `regexFromString` 与替换引擎语义对齐并通过；新增 `display_regex_st119_golden_test.dart` 13 项，render 包 63 项三轮、app 158 项三轮、analyze 0 issue、format 113 files 0 changed；主机 2000 楼冷渲染中位 732.7→735.0ms（+0.3%，JIT 噪声内，非性能优化）、两侧 totalChars=3410490 一致；仅主机 L1，真实运行酒馆+插件 L3/复杂卡片保真/真机与 isolate 仍待验。提交 `468ab1d`（`fix(render): align display regex semantics with SillyTavern 1.19`，基点 `eed1242`，完整 SHA `468ab1dead7b6a8d4746521bd11b239002c247dc`），CI run `51819216019` success；推送后实际 SHA 复跑 `st_protocol` 19、`st_client` 33、`st_render_assets` 63 项三轮、`display_regex_st119_golden_test.dart` 13 项三轮、全量 app 158 项三轮，`flutter analyze --no-pub`/`dart analyze` 0 issue，format 113 files 0 changed，`app/pubspec.lock` 未改写，工作树干净。
- 继续完善窗口化阅读（v1.15.0+20 已接入缓存尾页/向上按需分页/搜索导出补全；v1.16.0+21 已消除渲染 key 哈希的 BigInt 热点、v1.17.0+22 已修复离线/在飞 observe 竞态、v1.18.0+23 已预编译清洗热路径静态正则并跳过无属性标签空属性解析，v1.19.0+24 已补真实用户接近窗口顶部时的提前一页预取，v1.22.0+27 已补未变化楼层 Widget 复用与 depth 缓存 key 归一化（仅主机 L1/L2），仍待补 isolate 投影、列表容器/ScrollablePositionedList 全量 itemBuilder 优化、持久化渲染缓存与真实设备窗口性能；差量写入已于 v1.2.0+3 落码：`AppDb.saveSnapshot` 事务内按 payload 只 upsert 变化楼层并删除缺失楼）；v1.23.0+28 已对齐显示正则与真实 ST 1.19.0 公开源码契约（13 项 L1 金样）；v1.24.0+29 已修复 `settingsGet` 解析真实 ST 1.19 字符串设置；v1.25.0+30 已补阅读器逐楼请求/key memo 复用（未变化楼层在列表重建时不重复哈希长正文，仅主机 L1/L2）。
- v1.21.0+26 正文标签/清洗热路径去逐次 RegExp 与 CRLF 交互围栏隔离（主机 L1/L2，三轮回归通过；提交 `63ca746`，CI run `51813014084` success，推送后实际 SHA 复跑通过；真机/APK/真实酒馆金样与 isolate 仍待验）。
- v1.22.0+27 未变化楼层 Widget 复用与普通正则 depth 缓存 key 归一化（主机 L1/L2，三轮回归通过，追加场景主机微基准约 -95%；真机/APK/真实酒馆金样与 isolate 仍待验；提交 `48e6e10`，CI run `51815895897` success，推送后实际 SHA 复跑 app 158 项三轮、render 50 项三轮、live 5 项三轮、protocol 19、client 33、format/analyze 通过）。
- v1.24.0+29 真实 SillyTavern 1.19.0 `/api/settings/get` 的 settings JSON 字符串解析修复与隔离 L3 验证（主机 L1/L2/L3 客户端读路径与插件浏览器 native 回归；旧 client 回归 `+3 -3`、新 client 6 项三轮、app 新增集成回归通过、全量 app 159/client 36/render 63/protocol 19 三轮与 analyze/format 通过；提交 `400fd97`（完整 SHA `400fd97d938dac3f0443973adea8f6b3c0990128`），CI run `51822875563` success，推送后实际 SHA 复跑 protocol 19/client 36/render 63/app 159 三轮与隔离 L3 settings probe 通过（`docs/performance/raw/v1.24-validation-post-2026-12-26.txt`）；Android 应用端到端 L3、复杂卡片、isolate、真机性能/省电仍待验）。
- v1.25.0+30 阅读器逐楼请求/key memo 复用（主机 L1/L2，三轮回归通过；5 个长正文楼层×300 次列表重建的 key 路径主机微基准约 -77%，提交 `0f9146d` / CI run `51825913361` success，推送后实际 SHA 复跑记录见 M1.5 第 19 节；真机/APK/真实酒馆 L3、列表容器级优化与 isolate 仍待验）。
- v1.26.0+31 阅读器按楼层号跳转（M3，主机 L1/L2，三轮回归通过；窗口旧楼先补全缓存、越界/非法提示、在线快照缩短与加载期间替换保护、320dp+200% 字体可用；提交 `7755491`（完整 SHA `775549162e7890f42db9d122507d45220ace4e1d`，基点 `120f8ca`），CI run `51829255304` success；推送后实际 SHA 复跑 protocol 19/client 36/render 64/app 164 项三轮、window 11 与 a11y 1 三轮、analyze 0、format 115 files 0 changed，见 [M3 验收记录](docs/performance/M3.md) 第 10 节与 [post raw](docs/performance/raw/v1.26-validation-post-2026-12-26.txt)）。
- v1.27.0+32 修复编辑楼层弹窗生命周期与即时提交（M3，主机 L1/L2，三轮回归通过；旧实现点击发送编辑后需固定 250ms 延时才核对/入队，新实现由 `_EditFloorDialog` State 持有并释放输入控制器、提交后立即进入既有核对/入队流程，取消零写请求、保留原文与草稿，320dp+200% 字体可用；提交 `944527e`（完整 SHA `944527e74da0e87f02d8f20ded976cc383ace615`，基点 `738efce`），CI run `51832078317` success；推送后实际 SHA 复跑 protocol 19/client 36/render 64/app 166 均三轮、编辑弹窗回归 2 项三轮、analyze 0、format 116 files 0 changed；验证 raw 见 [pre raw](docs/performance/raw/v1.27-validation-pre-2026-12-26.txt)、[post raw](docs/performance/raw/v1.27-validation-post-2026-12-26.txt) 与 [fail-first raw](docs/performance/raw/v1.27-edit-dialog-fail-first-2026-12-26.txt)；真机/APK/真实酒馆 L3 与 isolate 仍待验）。
- v1.28.0+33 修复导出确认弹窗健壮性与确认内容一致性（M3，主机 L1/L2，三轮回归通过；导出弹窗对消息列表取不可变快照并按格式/时间戳选项缓存 `buildExport`，确认期间外部列表追加不会混入最终文件；复制设置忙态防重复提交、捕获剪贴板异常并内联显示「复制失败：…」可重试，复制/保存/分享在途时由 `PopScope(canPop: !_busy)` 阻止遮罩/返回关闭并在完成后关闭与提示；旧实现新增 4 项回归确定性失败 `+2 -4`；提交 `717e685`（完整 SHA `717e6854ba066853851d4f16ac3f120717389cf3`，基点 `09f7ed9`），CI run `51834765944` success；推送后实际 SHA 复跑 protocol 19/client 36/render 64/export 6/app 170 均三轮、analyze 0、format 116 files 0 changed，见 [pre raw](docs/performance/raw/v1.28-validation-pre-2026-12-26.txt)、[post raw](docs/performance/raw/v1.28-validation-post-2026-12-26.txt) 与 [fail-first raw](docs/performance/raw/v1.28-export-dialog-fail-first-2026-12-26.txt)；真机/APK/真实酒馆 L3 与 isolate 仍待验）。
- v1.31.0+36 修复聊天配图缓存 refresh 字节账本（M3，主机 L1/L2，旧实现 `+20 -4` 捕获；refresh/替换先扣除旧条目字节，超限/空/失败不残留，重试同路径缓存不虚增占用；定向 image 24 项三轮、全量 app 179 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 118 files 0 changed；原始证据 `docs/performance/raw/v1.31-image-cache-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.31-image-cache-targeted-2026-12-26.txt`；提交 `7068502`（完整 SHA `70685025e74aece8101b2439307a4d0a6f4b4fd8`，基点 `2bf0b9a`），CI run `51841498436` success，推送后实际 SHA 复跑 protocol 19/client 36/render 64/image 24 各三轮、全量 app 179 三轮、analyze 0、format 118 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.31-validation-post-2026-12-26.txt`，详见 M3 第 15 节）。
- v1.32.0+37 修复注销凭据清除失败静默与旧注销晚到误删新会话（M2.1，主机 L1/L2；`SessionStore` 串行化会话保存/读取/清理并写入只含旧 `session_id` 的无凭据墓碑，`clear()`/`logout()` 清除失败向上抛存储错误、设置页明确 SnackBar 提示；`SessionNotifier` 以 auth epoch 阻止晚到旧注销清理新登录；旧实现首轮 4 项新回归全部失败 `+0 -4`（fail-first raw 保留）；自查后追加 1 项 legacy 明文与墓碑并存回归，新实现定向 5 项三轮、全量 app 184 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 120 files 0 changed；代码提交 `2efd440`（完整 SHA `2efd4408276668b24cc424890c6c0c5a000bbbcd`，基点 `006798f`），CI run `51844492935` success（headSha 一致）；推送后实际 SHA 复跑 protocol 19/client 36/render 64/logout 5 各三轮、全量 app 184 三轮、各包 analyze 0、format 120 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.32-validation-post-2026-12-26.txt`；未重建 APK，真机与真实酒馆 L3 待验，M0.5/M1.5/M2/M3 门禁不变）。
- v1.33.0+38 修复电脑主动变更后只读回复版本视图错位（M2.2/M3，主机 L1/L2；`ReaderPage` 旧逻辑仅删除越界 `_swipeView`，电脑删除前楼后下标顺移的同一楼 B 丢失只读版本、旧下标反而套到下一楼 C；新增 `remapSwipeViews` 先按新/旧列表各自唯一的发送时间 + isUser 匹配同一楼，重复/缺失时仅按两侧唯一的完整楼层指纹迁移，最后只在同下标完整指纹相等时保守保留，目标楼 swipe 数不足则丢弃覆盖。新增 `swipe_test.dart` 5 项与 `reader_swipe_sync_test.dart` 1 项真实 ReaderPage+SQLite+Coordinator 删除前楼 Widget 回归；旧代码 `+0 -1` 确定性失败，新实现定向 9 项三轮、全量 app 190 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 121 files 0 changed、lock 无 diff。原始证据 `docs/performance/raw/v1.33-swipe-view-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.33-validation-pre-2026-12-26.txt`；仅主机侧，未重建 APK，真机与真实酒馆 L3 待验，M0.5/M1.5/M2/M3 门禁不变，详见 M2.2 第 13 节与 M3 第 16 节；代码提交 `0ec3c06`（完整 SHA `0ec3c068a67b08cfd2b3f61e5aabf133d7cca403`，基点 `40cfd73`），CI run `51846450195` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/swipe 定向 9 各三轮、全量 app 190 三轮、各包 analyze 0、format 121 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.33-validation-post-2026-12-26.txt`）
- v1.34.0+39 修复阅读器被新聊天路由覆盖返回后自动同步停止（M2.2，主机 L1/L2；旧实现从通知或聊天入口打开另一阅读页时，新页 `attachReader` 会把旧页会话 `readerAttached=false` 并移出空闲轮询，返回旧页后既无路由恢复也无重新挂接，文字与迟到图停止自动更新且手动刷新也无法触发快照；新增全局 `readerRouteObserver` 并让 `ReaderPage` 实现 `RouteAware`：被覆盖/弹出时暂停并从协调器 detach，返回 `didPopNext` 自动 reattach，使 `attachReader` 标记强制快照并恢复后续跟踪；未改变协议、SQLite、只读语义或手动刷新兜底。新增路由观察者挂载单测与 1 项真实 Widget 回归，旧实现确定性失败（等待超时：返回旧聊天后自动补拉文字），新实现定向 `reader_live_update_test.dart` 8 项三轮、读者组合 26 项通过、全量 app 192 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 121 files 0 changed、lock 无 diff。原始证据 `docs/performance/raw/v1.34-route-resume-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.34-live-update-round1-2026-12-26.txt`～`round3`、`docs/performance/raw/v1.34-reader-targeted-2026-12-26.txt`、`docs/performance/raw/v1.34-validation-pre-2026-12-26.txt`；仅主机 L1/L2，未重建 APK/未跑模拟器或真机，真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、真机视觉与省电待验，M0.5/M1.5/M2/M3 阶段门禁不变；提交 `9eb1c86`（完整 SHA `9eb1c867a746147778462cb63cd0ca2dc16f0c9f`，基点 `2d55d2731a4868bbf70f3d713ae99e4102ebb134`），CI run `51849210141` success（headSha 一致），推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/live update 8 各三轮、全量 app 192 三轮、analyze 0、format 121 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.34-validation-post-2026-12-26.txt`）
- v1.35.0+40 修复聊天配图 refresh 取消旧在途请求并继承替代结果（M3，主机 L1/L2；旧 `ChatImageCache.load(refresh:true)` 仅作废旧结果而不取消旧可取消请求，且同路径刷新取消旧等待调用方后让其收到 CANCELED→null 误显示缺失；新实现在 refresh 时 `cancel()` 旧请求并建立按代 `_ImageLoadSlot.replacement`，旧调用方跟随替代请求的成功/异常，新结果仍按原 epoch/字节/LRU/dispose 语义落缓存，release/dispose 后取消返回 null、连续 refresh 跟随最新请求；新增 4 项缓存单测与 1 项真实双楼层重试 Widget 回归，旧实现初步 3 项新回归 `+24 -3`，新实现定向 image 29 项三轮、全量 app 197 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 121 files 0 changed、lock 无 diff；fail-first raw `docs/performance/raw/v1.35-image-refresh-cancel-fail-first-2026-12-26.txt`、定向 raw `docs/performance/raw/v1.35-image-targeted-round1-2026-12-26.txt`～`round3`、pre raw `docs/performance/raw/v1.35-validation-pre-2026-12-26.txt`；仅主机 L1/L2，未重建 APK/未跑 Android 真机或模拟器，真实酒馆 L3、真机视觉与省电待验，M0.5/M1.5/M2/M3 阶段门禁不变；，提交 `34511b8`（完整 SHA `34511b8d3d0c677b7e181f95253a4f53dc7d8d5c`，基点 `36960c7` / `36960c733eaccd71015e934cdc94e24ac4585750`），CI run `51851523503` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/image 定向 29 各三轮、全量 app 197 三轮、各包 analyze 0、format 121 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.35-validation-post-2026-12-26.txt`）。
- v1.36.0+41 修复阅读器草稿异步加载窗口内输入不落库（M2.2/M3，主机 L1/L2；旧 `_loadDraft` 完成后无条件把 `_draftSeenText` 记为当前输入，用户若在读取完成前键入且之后不再按键，400ms 防抖不会启动、仅 dispose 才尝试落库，冷启动/进程被异常杀死时可能丢草稿；新实现以磁盘草稿内容为基准，仅在输入框为空时回填迟到旧草稿，不覆盖用户输入，差异通过既有 `_onInputChanged` 防抖保存，保留同仓库/账号守卫与按账号隔离。新增 `_DelayedDraftRepository` + 真实 ReaderPage Widget 回归：旧代码 `Expected: '加载中输入' Actual: '旧草稿'` 失败，新实现通过；`reader_live_update_test.dart` 9 项三轮、全量 app 198 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 121 files 0 changed、lock 无 diff；原始证据 `docs/performance/raw/v1.36-draft-load-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.36-live-update-round1-2026-12-26.txt`、`docs/performance/raw/v1.36-validation-pre-2026-12-26.txt`；仅主机 L1/L2，未重建 APK/Android 真机或模拟器/真实酒馆 L3/省电待验，见 M2.2 第 15 节、M3 第 19 节；代码提交 `dba22b9`（完整 SHA `dba22b9bcbbff7356d282261b432467668e8a540`，基点 `04cdca5` / `04cdca529cc0061b9a57a8cc9a6b6e526fd74a76`），已推送 `origin/main`（未强推），CI run `51853477272` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/reader live 9 各三轮、全量 app 198 三轮、各包 analyze 0、format 121 files 0 changed、lock 无 diff，post raw `docs/performance/raw/v1.36-validation-post-2026-12-26.txt`）。
- v1.37.0+42 修复切换账号/同步协调器时防抖期草稿丢失与已清空草稿复活（M2.2/M3，主机 L1/L2；`ReaderPage._bindCoordinator` 旧逻辑在账号/协调器变化重建时直接取消 400ms 草稿防抖 Timer、清空输入并重置 `_draftLoaded/_repoRef`，用户在防抖期内刚输入的内容不落旧仓库而丢失，用户清空已加载草稿后立即切换则删除被取消、旧草稿下次加载复活。新实现在重置前判断旧仓库有效且防抖待落库/输入非空时，以显式旧 `repo` 参数调用 `_persistDraft(_input.text, repo: oldRepo)`（非空保存、trim 空删除），未加载完成且输入为空时不误删未读旧草稿；不改变草稿按服务器+账号+聊天隔离、发送成功清草稿及失败静默语义。`app/test/reader_live_update_test.dart` 新增 `_ActiveRepoNotifier`/`_ActiveCoordinatorNotifier` 动态 Provider 与 2 项真实 Widget+SQLite 双账号回归：① 防抖期内输入「切换前草稿」后立即切到 bob 仓库/协调器，alice 旧仓库落盘、bob 仓库无泄漏、新输入框为空；② 预存「旧草稿」加载后清空输入并立即切换，旧仓库草稿被删除；旧代码确定性 `+9 -2`（`Actual: <null>` / 仍为 `旧草稿`），新实现通过。`reader_live_update_test.dart` 11 项三轮 `+11`、全量 app 200 三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 121 files 0 changed、lock 无 diff；原始证据 `docs/performance/raw/v1.37-draft-flush-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.37-live-update-round1-2026-12-26.txt`～`round3`、`docs/performance/raw/v1.37-validation-pre-2026-12-26.txt`；仅主机 L1/L2，未重建 APK、未跑 Android 真机/模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、真实杀进程与原生安全存储切账号待验，M0.5/M1.5/M2/M3 阶段门禁不变；无协议/DTO/DB schema/依赖/锁文件变更，无需升级 st-remote，可 `git revert` 回滚；代码提交 `548a126`（完整 SHA `548a126990a9ecc7397121a208fdc46ced1ebc1d`，基点 `62bda32183cb053ce93638c0fd25283f5b358124` / `62bda32`），已推送 `origin/main`（未强推），CI run `51855328306` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/reader live 11 各三轮、全量 app 200 三轮、各包 analyze 0、format 121 files 0 changed、lock 无 diff（post raw `docs/performance/raw/v1.37-validation-post-2026-12-26.txt`），详见 M2.2 第 16 节与 M3 第 20 节）。
- v1.38.0+43 修复阅读样式初始加载晚到覆盖用户调整（M2.1/M3，主机 L1/L2；`ReaderStyleNotifier` 旧 `_load` 仅有 `_scope` 守卫，初始 KV 读取挂起期间用户调整字号/行高或恢复默认后，迟到的旧值仍写回 `state`，阅读页与设置页样式被静默回退；新实现以 `_revision` 在每次 setFontSize/setLineHeight/reset 时递增、_load 完成后丢弃旧 revision 结果，保留服务器+账号 `_scope` 隔离、保存夹紧与既有全部样式能力。新增 `app/test/reader_style_race_test.dart`：`_DelayedStyleDb` 延迟 `loadKv` + 2 项 provider 回归（调整字号、恢复默认）与 1 项真实 SettingsPage 字号滑杆 Widget 回归，旧代码 `+0 -3` 确定性失败；新实现定向 3 项三轮、全量 app 203 三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 122 files 0 changed、lock 无 diff；原始证据 `docs/performance/raw/v1.38-style-race-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.38-style-race-round1-2026-12-26.txt`～`round3`、`docs/performance/raw/v1.38-validation-pre-2026-12-26.txt`；仅主机 L1/L2，未重建 APK/未跑 Android 真机或模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 L3、省电验收，M0.5/M1.5/M2/M3 门禁不变；无协议/DTO/DB schema/依赖/锁文件变更，无需升级 st-remote，可 `git revert` 回滚；代码提交 `dc3313d`（完整 SHA `dc3313d22d1b6563cec2aeedfe37956a0f8b8e7b`，基点 `ac8e731d827be2f910d55a83f346fa41e78d7dff` / `ac8e731`），已推送 `origin/main`（未强推），CI run `51857377347` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/reader style 定向 3 各三轮、全量 app 203 三轮、各包 analyze 0、format 122 files 0 changed、lock 无 diff（post raw `docs/performance/raw/v1.38-validation-post-2026-12-26.txt`），详见 M3 第 21 节）。
- v1.39.0+44 修复本地阅读窗口缓存遇到损坏行时后续楼层错位/消失（M2.2/M3 本地缓存韧性，主机 L1/L2；`AppDb._decodeMessageRows` 旧逻辑直接跳过非法 payload/非对象 JSON/解码异常行，`totalCount` 仍包含该行，窗口列表下标与楼层 `index` 不再对应，损坏行之后的真实正文全部显示空白；新逻辑保留原 `idx` 的安全占位消息（`isSystem:true`、空 `raw`，不伪造可编辑/可删除的 `floorRef`，显示损坏提示并跳过正文标签投影），下一次正常快照覆盖后占位自愈。新增 1 项真实 SQLite 窗口/全量/前插分页回归与 1 项真实 `ReaderPage` Widget 回归，旧实现确定性失败；新实现 `app_db_window_test.dart` + `reader_window_test.dart` 17 项三轮、全量 app 205 项三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 122 files 0 changed、lock 无 diff。仅主机 L1/L2，未重建 APK/未跑 Android 真机或模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、真机视觉与后台省电待验；M0.5/M1.5/M2/M3 阶段门禁不变。无协议 DTO/DB schema/依赖/锁变更，无需升级电脑插件，可 `git revert` 回滚。- 真实酒馆与 Android 真机上的账号切换、断网恢复、后台通知和耗电验收。提交 `827cbfa`（完整 SHA `827cbfac97d2953e44465a3193ec95444b6656e4`），基点 `35a3608a5d7757727daff684c58f79eaa96dece7` / `35a3608`；已推送 `origin/main`（未强推）；CI run `51859932247` success 且 headSha 与提交一致；推送后在该实际 SHA 重跑 protocol 19/client 36/render 64/定向 17 项各三轮、全量 app 205 项三轮、各包 analyze 0 问题、format 122 files 0 changed、lock 无 diff 并归档 `docs/performance/raw/v1.39-validation-post-2026-12-26.txt`（见 M3 第 22 节）。
- v1.40.0+45 修复已知离线时阅读器手动刷新进度条常驻/刷新按钮失效（M2.2，主机 L1/L2；同步协调器 `_observeOnce` 入口识别离线直接结算、不再发起网络 observe；`ReaderPage._refresh` 处理 `refreshNow` 返回 null 的离线结算并清理加载状态，且仅在页面/协调器/目标仍有效时更新；离线时抑制与离线横幅重复的网络错误横幅。新增协调器与真实 ReaderPage Widget 回归各 1 项，旧实现 `+23 -2` 确定性失败；修复后定向 25 项三轮、全量 app 207 项三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 122 files 0 changed、lock 无 diff。仅主机 L1/L2，未重建 APK、未跑 Android 真机或模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、后台省电待验；M0.5/M1.5/M2/M3 阶段门禁不变。无协议/schema/依赖/锁变更，可 `git revert` 回滚。提交 `4b7274c`（完整 SHA `4b7274cdf7f93e4417822175220f2cbcef208477`），见 M2.2 第 17 节、M3 第 23 节）。
- v1.41.0+46 修复发送入队超时/未确认时提前清空输入与删除草稿（M2.2，主机 L1/L2；旧 `_send` 把 `unconfirmed` 当作已发送，入队超时或断连就清空输入并删除持久化草稿，违反“未确认不清草稿”；现在未确认只保留输入与草稿并提示“没拿到回执”，继续跟踪同一 requestId；只有电脑确认接单且输入未被用户继续修改时才清空输入/草稿，等待期间用户新输入不会被旧回执覆盖；重复点击不新建请求。新增 2 项真实 ReaderPage Widget+SQLite 回归，旧实现确定性失败；修复后 `reader_live_update_test.dart` 14 项三轮、全量 app 209 项三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 122 files 0 changed、lock 无 diff。仅主机 L1/L2，未重建 APK/未跑 Android 真机或模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、真实入队超时与后台省电待验；M0.5/M1.5/M2/M3 阶段门禁不变。无协议/schema/依赖/锁变更，无需升级电脑插件，可 `git revert` 回滚。提交 `a5536e4`（完整 SHA `a5536e4e25d6585ce63f630756d707c81fae3748`），见 M2.2 第 18 节、M3 第 24 节）。
- v1.42.0+47 修复旧注销期间新登录失败导致旧账号会话残留并重启复活（M2.1，主机 L1/L2；`SessionStore.clear` 支持按旧 `session_id` 条件清理：只有当前持久化凭据仍属于该旧会话才写无凭据退役墓碑并删除，新账号已落盘时旧注销为空操作；读取校验失败时仅写旧 token 墓碑并抛 `SECURE_STORAGE_UNAVAILABLE`，不盲删未验证凭据。`SessionNotifier` 捕获保存返回的 `sessionId`，注销不再因 auth epoch 变化跳过凭据清理，晚到旧登录落盘也会被条件作废，失败的新登录不能阻断旧会话清理。旧实现首项回归确定性失败 `+0 -1`（失败的 bob 登录使 auth epoch 改变，旧注销提前返回，`store.load()` 仍返回 alice、安全存储旧凭据仍在）；新实现 `session_store_test.dart` 11 项 + `session_logout_test.dart` 6 项 + `settings_logout_dialog_test.dart` 1 项共 18 项连续三轮通过，全量 app 213 项三轮、protocol 19/client 36/render 64 各三轮通过，各包 analyze 0、format 122 files 0 changed、lock 无 diff。原始证据 `docs/performance/raw/v1.42-logout-resurrect-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.42-session-targeted-round1-2026-12-26.txt`～`round3`、docs/performance/raw/v1.42-validation-pre-2026-12-26.txt 与 docs/performance/raw/v1.42-validation-post-2026-12-26.txt。仅主机 L1/L2；未重建 APK、未跑 Android 真机/模拟器、真实 Keystore 切账号与杀进程、真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3、后台省电与真机性能待验，M0.5/M1.5/M2/M3 阶段门禁不变。无协议/DTO/DB schema/依赖/锁文件变更，无需升级 st-remote，可 `git revert` 回滚。见 M2 验收表与 M3 第 25 节。提交 `71248f2`（完整 SHA `71248f2cdca539ab051758e1cfe9e401d00cd0b3`，基点 `75c48852cec0187509f48751e0964ef18bb12c83`），已推送 `origin/main`（未强推），CI run `51866355035` success；推送后在该实际 SHA 复跑并归档 post raw（`docs/performance/raw/v1.42-validation-post-2026-12-26.txt`）。)
- v1.43.0+48 修复旧库迁移后草稿表缺失与已标 v4 损坏库草稿不可用（M2.1，主机 L1/L2；旧 `AppDb.open` 在 v1/v2 → v4 迁移时只建 `draft_v4` 却漏掉改名为 `draft`，升级后草稿读写与 `stats()` 均报 `no such table: draft`；旧缺陷版本若已把库的 `user_version` 写成 4，之后仅修 `onUpgrade` 也不会再触发迁移。新实现保持 `schemaVersion=4`：旧版本迁移建表后与每次成功打开后统一调用幂等 `_ensureDraftTable`——已有 `draft` 不动、仅有 `draft_v4` 原地改名、两者皆无则补建；不执行会清空账号归属的 v4 重建，v3 旧行仍保留在空账号隔离区，健康 v4 与损坏库中已归账号的快照/KV/草稿/待定请求均不串号；打开修复失败会关闭连接并上抛。新增 `app/test/app_db_migration_test.dart` 4 项：v1→v4、v2→v4、v4 但只剩 `draft_v4` 自愈、健康 v4 保留；旧代码 `+1 -3` 确定性失败（3 项均 `no such table: draft`），新实现定向 `app_db_migration_test.dart` + `draft_test.dart` + `account_scope_test.dart` + `pending_request_test.dart` 共 21 项三轮通过，全量 app 217 项三轮、protocol 19/client 36/render 64 各三轮通过，各包 analyze 0、format 123 files 0 changed、lock 无 diff。原始证据 `docs/performance/raw/v1.43-migration-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.43-migration-targeted-round1-2026-12-26.txt`～`round3`、`docs/performance/raw/v1.43-validation-pre-2026-12-26.txt`。仅主机 L1/L2；未重建 APK、未跑 Android 真机/模拟器真实旧库升级与杀进程、真实 SillyTavern 1.19 + st-remote 0.1.22 L3、后台省电与真机性能，M0.5/M1.5/M2/M3 阶段门禁不变。无 schema 升版/协议 DTO/依赖/锁变更，无需升级电脑插件，可 `git revert` 回滚（回滚后旧库草稿问题会重现）。代码提交 `fde034c`（完整 SHA `fde034c6cb439c18d6f903328491a1838e34ff8f`，基点 `5700630a1430690206f4eafcd7441c3c1345e5b3` / `5700630`），已推送 `origin/main`（未强推），CI run `51868131618` success（headSha 一致）；推送后在该实际 SHA 复跑 migration 定向 21 项三轮、全量 app 217 项三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 123 files 0 changed、lock 无 diff，归档 `docs/performance/raw/v1.43-validation-post-2026-12-26.txt`。详见 M2.1 第 8 节、M3 第 26 节。
- v1.44.0+49 修复关闭“包含时间戳”后仍泄漏导出时间（M3，主机 L1/L2；旧 `buildExport` 的 JSON 顶层 `exported_at` 无条件写入，`exportFileName` 保存/分享文件名固定带 `yyyyMMdd-HHmmss`，关闭选项仍暴露时间。现在 `includeDates=false` 时 JSON 不写 `exported_at` 与 `send_date`、TXT/Markdown 不写发送时间，`exportFileName(includeDates: false)` 返回 `st-go-<角色>.<ext>`，导出确认弹窗的保存与分享都传入当前时间戳选项；默认 `includeDates=true` 与旧调用保持兼容。新增 JSON 去时间与文件名测试、真实弹窗关闭时间戳后的分享及导出文件 Widget 回归；旧实现 `+10 -3` 三项新回归确定性失败。修复后 export 定向 14 项三轮、全量 app 221 项三轮、protocol 19/client 36/render 64 各三轮通过，各包 analyze 0、format 123 files 0 changed、lock 无 diff，原始证据 `docs/performance/raw/v1.44-export-dates-fail-first-2026-12-26.txt`、`v1.44-export-dates-round1`～`round3`、`v1.44-validation-pre-2026-12-26.txt`。仅主机 L1/L2；未重建 APK、未跑 Android 真机/模拟器与真实 SillyTavern 1.19 + st-remote 0.1.22 L3、真机视觉/后台省电，M0.5/M1.5/M2/M3 阶段门禁不变。无协议/DTO/DB schema/依赖/锁变更，无需升级电脑插件，可 `git revert` 回滚。代码提交 `3ee4e41`（完整 SHA `3ee4e41d22cac2f6a541ba0d34db07b93b28c09a`，基点 `358a3b4d4a0eddd6cb3633da0fa168cb247df789` / `358a3b4`），已推送 `origin/main`（未强推），CI run `51870127493` success（headSha 一致）；推送后在该实际 SHA 复跑 export 定向 14 项三轮、全量 app 221 项三轮、protocol 19/client 36/render 64 各三轮、各包 analyze 0、format 123 files 0 changed、lock 无 diff，归档 `docs/performance/raw/v1.44-validation-post-2026-12-26.txt`。
- v1.45.0+50 修复损坏 KV 缓存导致启动或离线回退崩溃（M2.1/M3，主机 L1/L2；旧 `AppDb.loadKv` 直接 `jsonDecode`，被杀或旧版本遗留的截断/非法 JSON 会抛 `FormatException`：主入口读取 `setting|theme_mode` 在 `runApp` 前失败，离线角色回退也绕过 `StException` 分支泄漏解析异常。现在非字符串或 `FormatException` 的 KV 行按缓存未命中返回 null，不删除或改写健康行与其他账号数据，下一次正常保存覆盖坏值自愈。新增 `app/test/kv_corruption_test.dart` 2 项真实 SQLite FFI 回归：损坏主题/角色缓存返回 null、其他账号健康行不受影响、重写后恢复，以及离线加载角色保留原始 `StException(OFFLINE)` 不泄漏 `FormatException`；旧代码 `+0 -2` 两项均确定性失败。修复后定向 kv+repository 3 项三轮、全量 app 223 项三轮、protocol 19/client 36/render 64 各三轮通过，各包 analyze 0、format 124 files 0 changed、lock 无 diff，原始证据 `docs/performance/raw/v1.45-kv-corruption-fail-first-2026-12-26.txt`、`v1.45-kv-corruption-round1`～`round3`、`v1.45-validation-pre-2026-12-26.txt`。仅主机 L1/L2；未重建 APK、未跑 Android 真机/模拟器、真实 SillyTavern 1.19 + st-remote 0.1.22 L3、真机视觉/后台省电，M0.5/M1.5/M2/M3 阶段门禁不变。无协议/DTO/DB schema/依赖/锁变更，无需升级电脑插件，可 `git revert` 回滚。详见 M2.1 第 9 节、M3 第 28 节。代码与本次文档/版本随同一提交推送 `origin/main`（未强推）；实际 commit SHA、CI run 与推送后同 SHA 复验证据待归档。
- 多服务器管理（已补登录页最近服务器地址记忆，完整档案切换待做）、复杂设置 Web 入口，以及电脑免开浏览器运行的探索。

## 快速开始

### 运行条件

| 项目 | 当前基线 |
| :--- | :--- |
| 手机 | Android 8.0（API 26）及以上；优先 arm64-v8a |
| 酒馆 | SillyTavern 1.19.0 |
| 电脑插件 | st-remote-poc 0.1.22 |
| 网络 | 手机能够通过 HTTPS 访问酒馆服务 |
| 电脑接单 | 当前仍需保持酒馆页面打开，并启用 st-remote 电脑接单 |

1. 在电脑端运行 SillyTavern，按照 [st-remote 安装说明](https://github.com/zgy-team/st-remote) 安装对应插件。
2. 打开要使用的已保存单人聊天，在插件面板启用电脑接单。
3. 在 ST-Go 输入酒馆 HTTPS 地址与账号登录；如部署使用兼容的站点统一认证，先完成站点认证。
4. 选择角色及聊天，在「电脑」页确认连接状态，然后读取或测试发送。

**下载与安装：** 正式签名 APK 发布后将在 [Releases](https://github.com/zgy-team/st-go/releases) 提供。目前可自行从源码构建测试包，尚无正式发布包。

## 开发路线

| 阶段 | 目标 | 状态 |
| :--- | :--- | :--- |
| M0 | 工程骨架、协议金样、客户端基础 | 已落码 |
| M0.5 | 2000 楼渲染与真机性能基准 | 主机初测；Android 模拟器登录页冒烟与 2000 楼独立 bench（profile，md/mixed 各 3 轮）通过（非真机）；v1.14.0+19 native 库压缩后 arm64 release split 13.10MiB ≤25MiB，体积子门禁通过；真机 A/B、生产阅读器 2000 楼、耗电与真实酒馆 L3 待验 |
| M1 | 登录、角色、聊天、阅读器与缓存 | 已落码；M1.5 全局/角色级正文标签、显示正则、安全渲染、窗口缓存（DB keyset 分页、阅读器尾窗/向上按需补全与接近顶部预取）与同源配图主机侧 L1/L2 通过，isolate 与真机验收待补；v1.21.0+26 正文标签/清洗热路径去逐次 RegExp 与 CRLF 交互围栏隔离、v1.22.0+27 逐楼 Widget 复用与 depth 归一化、v1.23.0+28 显示正则对照真实 ST 1.19.0 源码契约金样（13 项 L1）、v1.24.0+29 客户端解析真实 ST 1.19 `settings` JSON 字符串并完成隔离 L3 客户端读路径与插件浏览器 native 回归已补主机 L1/L2/L3 隔离验证；v1.25.0+30 阅读器逐楼请求/key memo 复用（主机 L1/L2，Android 应用端到端 L3/真机待验） |
| M2 | 遥控、请求恢复、账号隔离与免刷新同步 | 主机侧 L1/L2 通过（M2.1/M2.2，含网络状态监听与断线恢复自动对账）；真实端到端与真机网络切换待验；v1.29.0+34 修复电脑页切聊天旧任务生命周期隔离（见 M3 记录第 13 节；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.30.0+35 修复设置页诊断弹窗复制失败无提示、连点重复打开与在途可关闭（见 M3 记录第 14 节；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.34.0+39 修复阅读器被新聊天路由覆盖返回后自动同步停止（见 M2.2 记录第 14 节；主机 L1/L2，真机与真实酒馆 L3 待验） |
| M3 | 完善阅读、美化、图片及管理体验 | 部分通过（主机侧 L1/L2：手动 tag、同源配图、离屏取消在途配图下载、设备内存档位分级缓存、楼层本地复制正文、内存压力清理、320dp 大字体操作面板修复、登录页最近服务器地址安全记忆）；Android 模拟器 debug/release 构建与登录页启动已补验（非真机）；真机视觉、真机低内存档、真实服务器登录持久化与真实插件待验；v1.26.0+31 阅读器底部输入栏按楼层号跳转（窗口旧楼补全、范围校验、并发快照保护、320dp+200% 字体弹窗不溢出；主机 L1/L2，真机视觉/真实插件仍待验）；v1.27.0+32 修复编辑楼层弹窗固定 250ms 延时与 controller 生命周期（独立 `_EditFloorDialog` State 持有/释放、提交即时核对/入队、取消零写请求且保留原文与草稿、320dp+200% 字体无异常；主机 L1/L2，真机视觉/真实插件 L3 待验）；v1.28.0+33 修复导出确认弹窗健壮性与确认内容一致性（不可变快照/内容缓存、复制忙态与失败可重试、在途阻止遮罩/返回关闭；export 6 项三轮、全量 app 170 项三轮、CI `51834765944` success；主机 L1/L2，真机视觉与真实酒馆 L3 待验）；v1.29.0+34 修复电脑页切换聊天旧任务生命周期（等待回执时更换目标或离页后旧尝试不再弹旧提示/改新目标/清忙碌态，finally 安全收尾不访问已销毁 ref；旧代码新回归 `+0 -2` 捕获，新代码 remote 定向 2 项三轮、全量 app 172 三轮、提交 `c5f4d77`（CI run `51837012944` success，推送后实际 SHA 复跑 protocol 19/client 36/render 64/全量 app 172 三轮、remote 组合 19、analyze 0、format 117 files 0 changed）；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.30.0+35 修复设置页诊断弹窗复制异常泄漏/在途重复提交与关闭、统计连续点击防重入（复制失败内联提示可重试、成功关闭并提示、在途禁按钮与遮罩返回关闭；提交 a9a824f（CI run 51839623555 success，推送后实际 SHA 复跑 protocol 19/client 36/render 64 各三轮、全量 app 175 三轮、format 118 files 0 changed）；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.31.0+36 修复聊天配图缓存 refresh 替换字节账本（旧实现新回归 `+20 -4` 捕获，`_dropEntry` 同步扣旧字节、超限/空/失败不残留、重试同路径缓存不虚增；定向 image 24 三轮、全量 app 179 三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 118 files 0 changed；主机 L1/L2，真机与真实酒馆 L3 待验，提交 `7068502`，CI run `51841498436` success，post 复跑通过，见 M3 第 15 节）；v1.35.0+40 修复配图 refresh 取消旧在途请求并继承替代结果（4 项缓存单测 + 1 项双楼层重试 Widget，旧实现初步 3 项失败；定向 image 29 三轮、全量 app 197 三轮；主机 L1/L2，真机与真实酒馆 L3 待验，提交 `34511b8`，CI run `51851523503` success，post 复跑通过，见 M3 第 18 节） |
| M4 | st-host 电脑免人工打开页面 | 规划中 |
| M5 | iOS / 桌面等平台适配 | 按需评估 |

具体功能范围、协议、性能预算及退出条件见 [技术设计](docs/app-design.md)。阶段代码完成不等于发布验收通过。

## 从源码构建

需要 Flutter SDK（仓库当前工具链 3.50.4）、Dart（随 Flutter）、JDK 17 和 Android SDK。Windows / Linux / macOS 可参与开发，实际平台的构建与验收应在对应系统完成。环境搭建及已知版本差异见 [工具链说明](docs/environment.md)。

```bash
git clone https://github.com/zgy-team/st-go.git
cd st-go/app
flutter pub get
flutter analyze
flutter test
flutter run
```

生成 Android 测试包：

```bash
flutter build apk --debug
```

输出路径：`app/build/app/outputs/flutter-apk/app-debug.apk`。测试包不是正式签名发行版。

### 目录

```text
app/                Flutter 应用、页面、Android 宿主
packages/
  st_protocol/      协议模型、楼层身份、状态机与金样
  st_client/        登录、网络与遥控 API
  st_render_assets/ 渲染资源与规则包（建设中）
tooling/            协议金样和性能测试工具
docs/               技术设计、环境与验收记录
```

## 文档与协作

- [AGENTS.md](AGENTS.md)：多平台、多设备协作及工程交付规范。
- [项目设计](docs/app-design.md)：功能地图、客户端架构与阶段计划。
- [迭代开发路线](docs/ITERATION-ROADMAP.md)：当前优先级、修复路径与验收标准。
- [M0.5 性能记录](docs/performance/M0.5.md)：基准方法、实测数据和待完成项。
- [M2 验收记录](docs/performance/M2.md)：遥控实现与测试边界。
- [M2.1 验收记录](docs/performance/M2.1.md)：账号隔离、凭据安全与请求幂等。
- [M2.2 验收记录](docs/performance/M2.2.md)：任务/快照双通道同步、生命周期与主机验收边界。
- [M1.5 验收记录](docs/performance/M1.5.md)：正文标签/显示正则/安全清洗、窗口缓存与主机微基准边界。
- [M3 验收记录](docs/performance/M3.md)：柏宝绘手动 tag、同源聊天配图、失败记录与真机阻塞。
- [Issues](https://github.com/zgy-team/st-go/issues)：反馈问题与建议，建议附平台、版本、复现步骤和脱敏日志。

## 隐私与边界

ST-Go 以酒馆为聊天事实源，本地维护阅读快照与遥控记录。请勿公开会话正文、密码、Cookie 或包含个人信息的诊断文件。当前版本仍处于安全与账号隔离验收阶段。

ST-Go 为独立项目，非 SillyTavern 官方客户端。第三方组件遵循其各自许可证。

---

<div align="center">

**ST-Go · 让手机阅读与电脑生成各司其职。**

</div>

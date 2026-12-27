# ST-Go · Relay 品牌视觉与动效 v1.2

> 设计资产独立迭代。v1.2 延续 v1.1 的交织 S 形，精修曲线、负形、笔画和小尺寸识别；当前为品牌设计交付，不代表 ST-Go App 已完成集成或发布。功能开发正在并行进行，本次只维护 `design/brand/`，不改 app、协议、依赖锁、版本或业务状态。

![视觉总览](brand-preview.png)

## 01 / 品牌

**Relay / 接力。** 两条等重圆角路径相对交织，组成开放的 S，表示手机和电脑之间的双向接力。紫蓝代表阅读与输入，青绿代表生成结果和返回。不是刷新图标、加载圈或连接状态灯。图标的颜色常驻不随在线状态变化。

- 标准字：ST-Go（保留连字符，大小写固定）。横排标识已转曲，无需安装字体。Inter 字形来源与 OFL 见 [Inter-OFL.txt](Inter-OFL.txt)。
- 标语：把酒馆带在身边，把生成留给电脑。
- 品牌使用：本资源用于识别 ST-Go。第三方修改版、Fork 或自行构建的发行包应清楚注明非官方，不得造成官方身份或背书的误认。该说明不额外限制 [AGPL v3](../../LICENSE) 授予的软件权利；字体及其他第三方组件仍适用各自许可。
- 256 × 256 主网格，圆角 54，两个 22 单位等宽圆端路径（较 v1.1 的 19 增加约 16%）；外侧中心线间距 116，平行内外水平轨道的净空由约 12 增至 18，视口最小边距 53；两条路径严格绕 (128,128) 旋转 180° 对称，椭圆肩部双三次 Bézier 与水平切线连续；内部与外部端点保留圆端。以小尺寸辨识为优先，不使用压力笔触或额外勾角。不加发光描边、叠层玻璃、噪点、阴影、额外箭头。
- 应用图标使用深墨蓝固定底色；平台商店用不带预制圆角的方形不透明源图，由系统遮罩裁剪。深浅色 UI 按材质使用独立 mark；16px 状态栏优先独立紧凑单色符号；检测实际平台遮罩，不使用带底图形。

| 资源 | 用法 |
| --- | --- |
| [logo-app.svg](logo-app.svg) | 独立带底图标、README、网页展示 |
| [logo-store.svg](logo-store.svg) / [store-icon-1024.png](store-icon-1024.png) | 商店及平台图标源；不透明，不再次预裁圆角 |
| [logo-mark-dark.svg](logo-mark-dark.svg) / [logo-mark-light.svg](logo-mark-light.svg) | 无背景主题标志 |
| [logo-mono.svg](logo-mono.svg) / [logo-mono-inverse.svg](logo-mono-inverse.svg) | 单色，按背景选 |
| [wordmark-dark.svg](wordmark-dark.svg) / [wordmark-light.svg](wordmark-light.svg) | 完整转曲横排 logo |
| [android-adaptive-foreground.xml](android-adaptive-foreground.xml) | Android adaptive 前景 VectorDrawable，缩放 85% 以适配中心安全区 |
| [android-adaptive-monochrome.xml](android-adaptive-monochrome.xml) | Android 13+ 系统主题单色标志 |
| [android-example/res](android-example/res) | Android 完整资源布局示例：legacy 五档密度、API26+/33+ 自适应、主题单色 |
| [android-adaptive-icon.xml](android-adaptive-icon.xml) / [v33](android-adaptive-icon-v33.xml) | API26+ / API33+ 图标配置模板 |
| [logo-symbol-small.svg](logo-symbol-small.svg) | 16–24px 极小单色标志，独立紧凑视口，不用于 adaptive 前景 |
| [tokens.json](tokens.json) | 核心色彩和动效参数 |
| [preview.html](preview.html) | 自包含交互原型，下载到本地浏览器打开；模拟状态，不接后端 |
| [launch-motion.gif](launch-motion.gif) | 静音启动动效预览（演示循环；实际 App **只播放一次**） |

## 02 / 颜色与阅读

| Token | 深色 | 浅色 |
| --- | --- | --- |
| 背景 | #101625 | #F4F5FA |
| 卡片 | #192238 | #FFFFFF |
| 正文 | #F3F5FF | #1D2335 |
| 次要文字 | #A8B1C9 | #5C657D |
| 主品牌色 | #B1BAFF | #4B50BA |
| 接力辅助色 | #64E4D1 | #087B72 |

品牌色只做重点信息和主要操作，不作为整个阅读区着色。连接状态必须有文字和图标，不允许仅依靠紫蓝/青绿区别。已连接服务、电脑在线、可接单、生成中、图像生成中、请求结果未知是不同状态。危险操作沿用 App 语义错误色，不使用品牌 teal 表示失败或未知。正文仍遵循用户字号、行高与主题配置。

## 03 / 动效语言

统一曲线 `cubic-bezier(0.2,0.8,0.2,1)`；不做全屏循环、弹跳、视差和持续发光。

| 场景 | 动效 | 触发与结束 |
| --- | --- | --- |
| 冷启动 | 0–520ms：左右两条路径由 ±10/±3 网格单位进场、透明度递增；140–500ms 字标淡入并上移 6dp | 只在真正冷启动执行一次；系统启动页静态同源 Logo。数据/路由就绪立即切换，绝不为播完动效增加等待；过渡至内容 ≤160ms |
| 触按 | 90ms scale 1→0.97，释放复位 | 禁用与不可用控件不响应；不改命中范围 |
| 页面转场 | 220ms 小位移 ≤8dp + 淡入 | 路由变化时执行；返回优先平台原生交互；不要让聊天列表整体重建 |
| 连接请求 | 1000ms 单点沿双端连线移动 | **仅真实连接或重新核对请求进行中**；不作百分比进度；退出、超时、离页、前后台切换立即停动效 |
| 连接成功 | 240ms 点收束为稳定连接线 | 真实会话/连接确认后；只表示连接，不能直接推出可接单 |
| 连接失败 | 180ms 文字淡入 + 静态相应错误图标 | 明确状态；不摇晃、不反复闪烁 |
| 发送/排队/接单 | 文字+静态 chip；必要时单次 ≤180ms 过渡 | 根据真实回执；未知状态“等待核对”，不自动假装完成、不通过动画触发重试 |
| 新回复/迟到图片 | 180ms 小提示从 +6dp 淡入；同一楼层图片区就地占位 | 保持阅读锚点，非贴底时不抢滚动；用户点击才定位。新图不触发整楼重绘动画 |
| 降低动态效果 | 时长归零，连接中静态文本+点 | 跟随系统减少动效设置；依旧保留真实连接、任务和错误状态 |

动效与网络/任务状态完全解耦。不能在动画完成 callback 中保存聊天、发送命令或确认任务。页面退出/离线/销毁应释放动画控制器和 ticker；长列表中不使用逐楼常驻 ticker。背景无有效可视区域不循环动画。低端机优先静态反馈，不依赖 Lottie、视频、大图序列或 shader 。

## 04 / 并行集成指导

1. 集成 Agent 从最新 main 取本目录，先检查自己的工作区，避免修改正在开发的登录、状态协调器、DB 和 reader。
2. Android：前景 XML 复制到宿主 drawable，独立背景颜色 `#17213A`，adaptive-icon 由 mipmap-anydpi-v26 引用前景与背景；旧平台从无圆角商店源按系统密度导出；API31+ 的系统启动页用静态向量，API26–30 的 launch theme 保持相同底色。使用 85% 等比缩放的前景资源，不在 adaptive 遮罩中再缩小或将带底矢量混作前景；API33+ 采用单色模板。预览已做圆形/圆角方形的几何模拟；各厂商的实际遮罩、图标运动和主题着色仍需真机确认。老版 mipmap 从带圆角独立应用图标按对应密度导出，保留透明边角；商店源 1024px 则必须不透明无预裁圆角。不要直接把旧带圆角 PNG 填入 adaptive 前景。
3. Flutter：采用两条 Path + CustomPainter，坐标和 strokeWidth 直接沿用 SVG / tokens.json geometry；只对 paths 变换、透明度进行插值；`RepaintBoundary` 隔离。首屏使用静态图标即可，若数据先就绪则取消剩余动画。系统 `MediaQuery.disableAnimationsOf(context)` 或平台 accessibility 设置关闭动效；`TickerMode` 管理可见性，dispose controller。无需增加依赖。
4. 连接和任务只消费真实 provider/service 状态，连接动画不能充当任务回执；reader 的“有新内容”由同聊天快照差分触发，图片/正文更新与任务终态相互独立。
5. iOS / 桌面：使用同一方形源图、对应平台生成 icon，保持官方遮罩和系统启动约定；此处不承诺已支持或完成实机验收。
6. 功能开发 Agent 接入后独立 commit，按 AGENTS 统一版本；本设计资产提交无需提升 App 版本。不改动后端、协议或数据模型。需要在集成 SHA 上执行下面验收。

## 05 / 验收

- [x] SVG 矢量渲染、16/24/32/48/64px 缩放、深浅色、单色源资产；商店源 1024 × 1024 全不透明；adaptive 设计几何预检中心安全圈。
- [x] 视觉稿与静音 GIF 来自同一图形几何；GIF 解码校验、色彩对比及 HTML/JS 静态校验。
- [x] Chromium 131 headless：1200px 深色、390px 浅色、320px 深色；连接/断开、新内容提示、重播、减少动效、无横向溢出及 JS 错误；减少动效时启动标题不因延迟隐藏。详见 [validation.txt](validation.txt)。
- [ ] Flutter 真实入口/Android launcher、系统启动页、深浅色、字号放大和 Android 8/12+ 真机，旋转、锁屏/退后台、快速反复连接/离页、断网恢复、连接成功与不可接单分别验收。
- [ ] 在 2000 楼 profile/release 基准上比较修改前后 p95/p99、PSS、后台 ticker；目标不影响首屏/长聊天性能，并记录实测。禁止把设计图、GIF 或预览当作真实客户端测试。


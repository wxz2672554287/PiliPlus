<div align="center">
    <img width="200" height="200" src="assets/images/logo/logo.png">
</div>



<div align="center">
    <h1>PiliPlus</h1>
<div align="center">

中文 | [English](README.en.md)

![GitHub repo size](https://img.shields.io/github/repo-size/bggRGjQaUbCoE/PiliPlus) 
![GitHub Repo stars](https://img.shields.io/github/stars/bggRGjQaUbCoE/PiliPlus) 
![GitHub all releases](https://img.shields.io/github/downloads/bggRGjQaUbCoE/PiliPlus/total) 
</div>
    <p>使用Flutter开发的BiliBili第三方客户端</p>
    
<img src="assets/screenshots/510shots_so.png" width="32%" alt="home" />
<img src="assets/screenshots/174shots_so.png" width="32%" alt="home" />
<img src="assets/screenshots/850shots_so.png" width="32%" alt="home" />
<br/>
<img src="assets/screenshots/main_screen.png" width="96%" alt="home" />
<br/>
</div>


<br/>

<!-- CUSTOM_FORK_DECLARATION_START -->
> **本仓库是 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus) 的定制 fork（`custom` 分支），非官方发布。**
>
> **我们做了哪些修改与回馈：**
> 1. **4483 端口 CDN 播放修复与加固**：修复部分带 4483 端口的 UPOS 链接播放失败问题，规范端口到 https/443，并修复正则未匹配端口号导致误换源 403 的问题（已反馈上游：[Issue #3795](https://github.com/bggRGjQaUbCoE/PiliPlus/issues/3795)）；同时合并了社区 PR #3788 的播放线路重试逻辑，收紧 `upgcxcode` 判断避免误改 PCDN 地址。
> 2. **非大会员会员画质解锁（实验性）**：通过官方 `PlayViewUnite` 试看接口，让非大会员账号在片源本身支持的前提下使用 HDR 真彩 / 4K / 1080P60 画质（可在「设置 → 其他设置 → 解锁会员画质」开关）。实现方式参考了 BiliRoamingX 的相关思路。
> 3. **空降助手默认源更新**：默认服务器改为 `https://bsb.prts.cc` 并修复双协议握手问题。
>
> 日常持续编译与私有维护在私有仓进行，本公开 fork 主要用于向上游提交 Issue / PR、交流修复代码。版权归原项目所有，请优先支持上游官方仓库。
<!-- CUSTOM_FORK_DECLARATION_END -->

## 定制版说明（custom 分支）

本仓库是基于上游 PiliPlus `2.2.2` 的二次定制分支，最新版本 **`2.2.2+5864`**（最终集成 commit `1ec706ff5`）。本轮合入上游 main 的 65 个提交（`b73039838`，merge-base `531510cc`），保留既有定制功能并完成适配。

### 下载

- 本轮产物（2027-01-01 归档）位于本地目录 `D:\个人github项目\PiliPlus定制版\安装包\新版_2.2.2+5864_1ec706ff5\`：
  - `PiliPlus_windows_2.2.2+5864_x64_setup.exe`（Windows 安装包，内置静态运行时 `pili_mux.dll`）
  - `PiliPlus_windows_2.2.2+5864_x64_portable.zip`（Windows 便携包，含 `piliplus.exe` 与 `pili_mux.dll`）
  - `PiliPlus_android_2.2.2-1ec706ff5+5864_arm64-v8a.apk`（Android arm64 固定签名，含 `lib/arm64-v8a/libpili_mux.so`）
  - `PiliPlus_ios_2.2.2+5864.ipa`（iOS arm64 未签名）
- 构建 run（三端 success）：https://github.com/wxz2672554287/PiliPlus-custom/actions/runs/53026153159
- GitHub Release 已发布，tag `v2.2.2-custom.5864`：公开仓 https://github.com/wxz2672554287/PiliPlus/releases/tag/v2.2.2-custom.5864 ｜ 私有仓 https://github.com/wxz2672554287/PiliPlus-custom/releases/tag/v2.2.2-custom.5864 。Release 资产：`PiliPlus_2.2.2-5864_windows-x64_setup.exe`、`PiliPlus_2.2.2-5864_android-arm64.apk`、`PiliPlus_2.2.2-5864_ios-unsigned.ipa`（portable zip 在本地归档目录，不作为 Release 资产）；5858 / 5862 归档保留作历史对照。

### 本轮更新（最终交付版 2.2.2+5864）

1. **上游合并与适配**：合入上游 65 个提交（含 Akamai Range 下载修复 #3733、CDN 重试、播放器自动恢复 PlayOwner 守卫等）；保留非大会员画质解锁、解锁画质离线下载、4483 端口 / 第三方 PCDN 修复、多 CDN 自动恢复、空降助手。
2. **Windows 滚轮默认改回 Flutter 原生**：5858 的自定义平滑滚轮在真实鼠标下首页 / 热门 / 视频评论右栏失效（旧默认 `PiliSmoothScrollController` 的弹簧依赖的 Scrollable Ticker 在运行期被 `TickerMode` 静音，滚轮事件被消费但位移不推进）。最终默认普通 `ScrollController`、`SliverWheelSignalInterceptor` 默认 passthrough；自定义平滑仅 `PILIPLUS_SMOOTH_SCROLL=1|true|on|yes` opt-in，并新增 Ticker 静音 / 动画中途静音自动回退原生。5862/5864 实测首页 / 热门 / 视频右栏滚轮恢复、快速交替 20 次正常、Tab 位置保活。
3. **性能优化与探针**：骨架屏静态化、保活页 `TickerMode`、`IndexedWidgetCache` 有界 LRU（256 条）与 Loading/Error 清理、评论卡片缓存感知原地修改、图片淡入 60ms / 头像 120ms；`PERF_PROBE` 支持运行期 `PILIPLUS_PERF_PROBE=1` 与 `PILIPLUS_PERF_PROBE_FILE=<path>` 文件日志（默认关、失败静默），自动按帧间隔众数识别真实刷新率（实测 `target_fps=180`），`PILIPLUS_PERF_PROBE_TARGET_FPS` 可覆盖，输入停顿分离为 `pauses` / `max_pause_ms`；关闭硬解显式 `hwdec=no` 与 `HwDecConfig`；播放信息面板显示 `hwdec` / `hwdec-current`；`PILIPLUS_GPU_PREFERENCE=high|low`（opt-in）。
4. **UI GPU 加速 A/B 开关**（默认全关，opt-in）：`PILIPLUS_IMPELLER=1`、`PILIPLUS_UI_ZERO_IMAGE_FADE=1`、`PILIPLUS_UI_FLAT_CARDS=1`；Windows 读取环境变量使用 Win32 `GetEnvironmentVariableA`。
5. **下载 DASH 分轨自动合并**：原生 `pili_mux` 内核（FFmpeg 8.0.4 LGPL，流复制不转码）自动合并音画为 MP4 / MKV，源 `m4s` 保留以支持离线播放；支持批量多选、单条入口「合并并保存到本地…」/「导出音频…」、重名（自动重命名 / 跳过 / 覆盖确认）、取消与失败提示、任务面板与任务条；三端权限与目录适配。**Windows `pili_mux.dll` 改为 `-static -static-libgcc` 静态运行时**（修复旧包依赖 `libwinpthread-1.dll` 导致 loading error 127），新增 `smoke_windows.ps1` 隔离加载校验（version=8.0.4、exports=10）并接入 CI。真实 GUI 验收：多选 MP4、单条 MKV、重名自动重命名三项全部成功，源 m4s SHA-256 不变、staging 清空、离线回放正常。

### 安装与签名说明

- **Windows**：运行 setup 覆盖安装即可，用户数据保留；便携包解压后需保持 `piliplus.exe` 与 `pili_mux.dll` 同目录（包内已自带）。本机 `D:\ProgramData\piliplus` 已安装 2.2.2+5864（Hive 数据 16 个条目保留、`pili_mux.dll` 为静态运行时版），启动运行 PID 55428。
- **Android**：arm64-v8a、固定签名（证书 SHA-256：`ee7f70ae8a6b9f9599199093805f20b4acf850f7128807e6f9f521dd24b653eb`），可直接覆盖旧定制版；**首次从官方原版切换需先导出数据备份，再卸载原版安装并导入恢复**（签名证书不同）。APK 内含 `lib/arm64-v8a/libpili_mux.so`；其它 ABI 包不含该库。
- **iOS**：IPA 为未签名包（无 `embedded.mobileprovision`），不能直接安装，需自行签名（自签工具 / TrollStore 等）。`Runner` 含 10 个 `_pili_mux_*` 符号。

### 已知限制

- Android / iOS 真机未安装实测（仅 CI 编译、单测与 iOS 符号核验）；iOS 为未签名 IPA，无法直接真机安装，APK 未真机安装。
- 旧版失败任务记录持久化：旧 5858 `jobs.json` 的 `failed engine_unavailable` 记录会在 5862/5864 启动时继续恢复旧失败角标并混入横幅（可能显示「保存失败 1 项」即使新成功 3 项），为新批次显示 P2 遗留问题，新任务本身成功。
- 合并任务 188–310 ms 极快完成，未捕捉中间进度条/任务条，也未观察到任务条遮挡底部最后一项。
- 缓存仅有 H.264 1080p30 样本，HDR / HEVC / AV1 / 4K 60fps 与硬解矩阵、PiP、截图、media_kit ANGLE 回退需真机验证。
- 合并容器 auto 未探测输入 MKV（B 站缓存源为 m4s，低影响）；`main_reply` 定位高亮为基线既有缺口；`seasonPanel` 未纳入 opt-in 平滑覆盖（P3）；`tools/qa/说明.md` 等旧 tiny 问题保留。
- A/B 脚本（`final_1ec706ff5/ab/`）本轮未逐场景执行；PresentMon 已下载但未采集；视频播放 + 弹幕/纹理合成场景、真实系统级物理鼠标（非 CUA 窗口定向）尚未复测；308 项自动测试全通过但真实设备行为仍需以安装包复测。
- 既有待办：CDN 切换弹窗「自动测速」结果不正确；自动化 GUI 点不到「更多设置」按钮（缺显式语义标签、控制栏自动隐藏）。入口分别为 `lib/pages/setting/widgets/select_dialog.dart` 与播放器顶栏 `lib/pages/video/widgets/header_control.dart`。

### 文档

- [更新说明_2.2.2+5864.md](更新说明_2.2.2+5864.md)：最终交付版功能、修复、测试结果、产物核验、GUI/性能实测与已知限制
- [开发与性能调试指南.md](开发与性能调试指南.md)：环境、构建流水线、测试命令、Debug/Profile/Release、日志入口、开关速查表与 A/B 注意事项
- [定制说明与上游同步指南.md](定制说明与上游同步指南.md)：定制功能涉及文件、签名/CI、上游同步流程
- [排查与编写经验记录.md](排查与编写经验记录.md)：历史排错与工程经验（含 5864 最终版补充）
- [更新说明_2.2.2+5858.md](更新说明_2.2.2+5858.md)：历史版本归档（已被 5864 取代）

---

## 适配平台

- [x] Android
- [x] iOS
- [x] Pad
- [x] Windows
- [x] Linux

[![Packaging status](https://repology.org/badge/vertical-allrepos/piliplus.svg)](https://repology.org/project/piliplus/versions)

## refactor

- [ ] gRPC [wip]
- [x] 用户界面
- [x] 其他

## feat

- [x] 编辑动态
- [x] DLNA 投屏
- [x] 离线缓存/播放
- [x] 移动端支持点击弹幕悬停，点赞、复制、举报 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] 播放音频
- [x] 跳过番剧片头/片尾
- [x] 安卓端 `loudnorm` 适配 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] Win/Mac 支持极验、短信登录 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] 视频截取动图 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] AI 原声翻译
- [x] SuperChat
- [x] 播放课堂视频
- [x] 发起投票
- [x] 发布动态/评论支持`富文本编辑`/`表情显示`/`@用户`
- [x] 修改消息设置
- [x] 修改聊天设置
- [x] 展示折叠消息
- [x] 查看用户图文
- [x] 动态话题
- [x] 直播分区
- [x] 分享`视频`/`番剧`/`动态`/`专栏`/`直播`至消息
- [x] 创建/修改/删除关注分组
- [x] 移除粉丝
- [x] 直播弹幕发送表情
- [x] 收藏夹排序
- [x] 稍后再看 ~~`未看`~~ / `未看完` / ~~`已看完`~~ 分类
- [x] WebDAV 备份/恢复设置
- [x] 保存评论/动态
- [x] 高级弹幕 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] 取消/置顶评论
- [x] 记笔记
- [x] 多账号支持 by [@My-Responsitories](https://github.com/My-Responsitories)
- [x] 屏蔽带货动态/评论
- [x] 互动视频
- [x] 发评/动态反诈
- [x] 高能进度条
- [x] 滑动跳转预览视频缩略图
- [x] Live Photo
- [x] 复制/移动/排序收藏夹/稍后再看视频
- [x] 超分辨率
- [x] 合并弹幕
- [x] 会员彩色弹幕
- [x] 播放全部/继续播放/倒序播放
- [x] Cookie登录
- [x] 显示视频分段信息
- [x] 调节字幕大小
- [x] 调节全屏弹幕大小
- [x] 收藏夹/稍后再看多选删除
- [x] 搜索用户动态
- [x] 直播弹幕
- [x] 修改头像/用户名/签名/性别/生日
- [x] 创建/编辑/删除收藏夹
- [x] 评论楼中楼查看对话
- [x] 评论楼中楼定位点击查看的评论
- [x] 评论楼中楼按热度/时间排序
- [x] 评论点踩
- [x] 私信发图
- [x] 投币动画
- [x] 取消/追番，更新追番状态
- [x] 取消/订阅合集
- [x] SponsorBlock
- [x] 显示视频完整合集
- [x] 三连动画
- [x] 番剧三连
- [x] 带图评论
- [x] 视频TAG
- [x] 筛选搜索
- [x] 转发动态
- [x] 合集图片
- [x] 删除/置顶/撤回私信
- [x] 举报用户/评论/视频/动态
- [x] 删除/发布/置顶文本/图片动态
- [x] 其他

## opt

- [x] 专栏界面
- [x] 私信界面
- [x] 收藏面板
- [x] PIP
- [x] 视频封面
- [x] 回复界面
- [x] 系统通知
- [x] 评论显示
- [x] 亮度调节
- [x] 视频播放
- [x] 视频staff
- [x] 防止bottomsheet遮挡全屏视频
- [x] 其他

## fix

- [x] 番剧分集点赞/投币/收藏
- [x] bugs

<br/>

## 功能

- [x] 推荐视频列表(app端)
- [x] 最热视频列表
- [x] 热门直播
- [x] 番剧列表
- [x] 屏蔽黑名单内用户视频
- [x] 无痕模式（播放视为未登录）
- [x] 游客模式（推荐视为未登录）

- [x] 用户相关
  - [x] 粉丝、关注用户、拉黑用户查看
  - [x] 用户主页查看
  - [x] 关注/取关用户
  - [x] 离线缓存
  - [x] 稍后再看
  - [x] 观看记录
  - [x] 我的收藏
  - [x] 站内私信
  
- [x] 动态相关
  - [x] 全部、投稿、番剧分类查看
  - [x] 动态评论查看
  - [x] 动态评论回复功能

- [x] 视频播放相关
  - [x] 双击快进/快退
  - [x] 双击播放/暂停
  - [x] 垂直方向调节亮度/音量
  - [x] 垂直方向上滑全屏、下滑退出全屏
  - [x] 水平方向手势快进/快退
  - [x] 全屏方向设置
  - [x] 倍速选择/长按2倍速
  - [x] 硬件加速（视机型而定）
  - [x] 画质选择（高清画质未解锁）
  - [x] 音质选择（视视频而定）
  - [x] 解码格式选择（视视频而定）
  - [x] 弹幕
  - [x] 字幕
  - [x] 记忆播放
  - [x] 视频比例：高度/宽度适应、填充、包含等
     
- [x] 搜索相关
  - [x] 热搜
  - [x] 搜索历史
  - [x] 默认搜索词
  - [x] 投稿、番剧、直播间、用户搜索
  - [x] 视频搜索排序、按时长筛选
    
- [x] 视频详情页相关
  - [x] 视频选集(分p)切换
  - [x] 点赞、投币、收藏/取消收藏
  - [x] 相关视频查看
  - [x] 评论用户身份标识
  - [x] 评论(排序)查看、二楼评论查看
  - [x] 主楼、二楼评论回复功能
  - [x] 评论点赞
  - [x] 评论笔记图片查看、保存

- [x] 设置相关
  - [x] 画质、音质、解码方式预设      
  - [x] 图片质量设定
  - [x] 主题模式：亮色/暗色/跟随系统
  - [x] 震动反馈(可选)
  - [x] 高帧率
  - [x] 自动全屏
  - [x] 横屏适配
- [ ] 等等

<br/>

## 下载

可以从 [Releases](https://github.com/bggRGjQaUbCoE/PiliPlus/releases) 下载，或克隆仓库拉取代码后在本地编译。

<br/>

## 声明

此项目（PiliPlus）是个人为了兴趣而开发，仅用于学习和测试，请于下载后24小时内删除。
所用API皆从官方网站收集，不提供任何破解内容。
在此致敬原作者：[guozhigq/pilipala](https://github.com/guozhigq/pilipala)
在此致敬上游作者：[orz12/PiliPalaX](https://github.com/orz12/PiliPalaX)
本仓库做了更激进的修改，感谢原作者的开源精神。

感谢使用


<br/>

## 致谢

- [bilibili-API-collect](https://github.com/SocialSisterYi/bilibili-API-collect)
- [flutter_meedu_videoplayer](https://github.com/zezo357/flutter_meedu_videoplayer)
- [media-kit](https://github.com/media-kit/media-kit)
- [dio](https://pub.dev/packages/dio)
- 等等

<br/>
<br/>
<br/>

## Star History

<a href="https://star-history.dera.page/#bggRGjQaUbCoE/PiliPlus&Date">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://star-history.dera.page/svg?repos=bggRGjQaUbCoE/PiliPlus&type=Date&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://star-history.dera.page/svg?repos=bggRGjQaUbCoE/PiliPlus&type=Date" />
   <img alt="Star History Chart" src="https://star-history.dera.page/svg?repos=bggRGjQaUbCoE/PiliPlus&type=Date" />
 </picture>
</a>

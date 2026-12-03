# Lumina PDF

全能 PDF 阅读与批注工具（Flutter · Windows / Android）。界面采用 Material You 配色 × 液态玻璃（参照 FlClash 的设计规范独立实现），批注以**标准 PDF 批注**写入文件本身，任何阅读器和 AI 都能读到。

## 功能

- **批注**：高亮 / 下划线 / 删除线（拖动时自动吸附文字行）、压感钢笔与荧光笔（双指缩放不打断书写，可开“仅触控笔”防误触）、矩形 / 圆角框 / 椭圆 / 直线 / 箭头、便签、文本框、橡皮擦；点选批注可改色、写批注、复制原文、拖动、调整图形端点；完整撤销 / 重做。
- **写入 PDF**：批注作为 `/Highlight` `/Underline` `/StrikeOut` `/Ink` `/Square` `/Circle` `/Line` `/Text` `/FreeText` 标准对象写入，并带外观流（Acrobat、Edge/Chrome、WPS、macOS 预览、手机阅读器显示一致）。采用增量更新：原文件字节完整保留，可一键还原；再次保存会替换 Lumina 上一次的修订而不会无限增长。
- **AI 可读**：高亮的 `/Contents` 写入“批注内容 + 原文”，其它批注写入批注内容，作者 `/T`、时间 `/M` 齐全；“导出给 AI”会在副本末尾追加真实文本的批注索引页（页码、类型、原文、批注），只做文本抽取的 agent 也能读到。Lumina 另存私有键 `/LuminaData` 用于无损回读（换设备、别人发来的 PDF 用 Lumina 打开仍可编辑）。
- **Markdown 一键导出 / 复制**：YAML 元信息、按页分组、引用原文（按高亮/下划线/删除线样式）、所在整句上下文、批注内容、颜色/作者/时间、书签；墨迹和图形会提取圈住的原文，便签附近原句也会带上。其它软件（Acrobat 等）留下的批注同样会被列出。
- **阅读**：连续 / 单页 / 双页 / 横向排版，显式「适应宽度 / 适应整页 / 100%」缩放，原色 / 护眼 / 夜间 / 水墨滤镜（批注保持原色），加密 PDF 密码输入解锁，全文搜索与结果列表，缩略图、目录、书签、批注面板，页码拖动条（拖动时预览页面），手机滚动自动隐藏工具栏。拖动选区手柄时，选区边缘和手柄每一帧都跟着手指走（选中的字符仍按字符吸附），松手后平滑落到最近的字符边上。单排顶栏在标题过长时横向往返滚动；书写状态以颜色圆点表示，悬停、长按或读屏可获取完整说明。
- **书架**：继续阅读、批注统计、本周阅读曲线、封面缩略图、置顶 / 重命名 / 筛选 / 排序（置顶始终优先）/ 网格与列表视图、移动文件后一键「重新定位」保留书签与本地批注；批注页实时汇总所有文档的批注并支持按文档名与正文搜索，点开某条批注会直接打开到那一处并选中它，返回后批注页停在原来的位置。
- **分享与文件位置**：书架、阅读器和批注页可以调用系统分享（Android 分享面板、Windows 10 1809 及以后的共享界面）。分享的 PDF 带有当前批注：批注已写入文件时直接分享原文件，否则先生成带批注的临时副本；批注也可以作为 Markdown 文本分享。Windows 上可以「打开文件所在位置」，在资源管理器中选中该文件。Android 导入的 PDF 保存在应用持久私有目录（清缓存不丢失），可通过分享或另存为导出。
- **打开方式**：Windows 支持把一个或多个 PDF 路径作为启动参数（“打开方式”），也支持直接将 PDF 文件拖入窗口打开；Android 支持从文件管理器 / 聊天软件“用 Lumina 打开”以及单/多文件“分享到 Lumina”。
- **液态交互**：开关、分段控件（tab）、底部导航栏、阅读器工具栏的选中块按住后会“浮起”成透明玻璃透镜，可拖动、随速度拉伸、停下时果冻般回弹，并放大经过的图标；连体按钮（搜索与书签、撤销与重做等）的胶囊、图标、角标和点击区域一起缩放、偏移；分开的玻璃按钮按住拖动时会被手指“拉长”（橡皮筋阻尼，松手果冻回弹，拖动 44 px 内仍算点击），相邻按钮鼓起并与邻居融合出“液桥”；桌面上鼠标悬停时玻璃在指针处微微发亮。阅读工具坞的标记、钢笔、橡皮随透镜位置连续填充，长按停稳后弹簧暂停，下一次拖动重新启动。
- **变形与转场**：阅读器的搜索框由搜索与书签共用的胶囊连续伸展和收回。按钮会整体变成它的菜单（参照 FlClash 的弹出方式）：按钮隐去，一颗与按钮同形、带着按钮图标的玻璃水滴被从按钮中心长出的面板吸收；面板先圆后方、胀过头再回落，内容随之放大并由模糊变清晰；菜单盖在按钮所在位置。收起时面板流回按钮，水滴在原位重新长成按钮。卡片、列表行等较大的对象和右键位置弹出的菜单，则从最近的一点长出并开在旁边。手指按在菜单上时玻璃微微鼓起并在指下发亮，拖出边缘时面板向手指拉伸，松手后果冻回弹；菜单高亮在行间滑动拉伸，按住时浮起成玻璃透镜，可按住滑动、松手即选，展开子菜单时面板以同一弹簧伸长；书架 / 批注 / 设置以及阅读器侧栏各页按方向滑入；在打开的文档间切换时沿标签顺序滑动；手机上向下滚动时底栏收缩成当前页的小水滴，上滑或点击复原；卡片按下会轻微下沉回弹；提示条落下时拉伸、可向下拽。
- **Android**：预测性返回手势（阅读器随手势缩小、变圆角，松手后连贯地收回书架）；玻璃按控件坐标从共享纹理采样，支持窗口变换与预测返回时的缩放；窄屏 / 横屏 / 刘海屏边距自适应。

- **折叠屏阅读**：有实体铰链或半折折痕时，左右布局分别显示正文和页面导航，上下半折把工具坞与面板放到下半屏。平展且不遮挡内容的折痕恢复单画布。菜单和对话框留在发起操作的分区。
- **页码与阅读位置**：点击标题胶囊或页面面板中的页码可以跳页。页面面板提供上一页与下一页；使用更多菜单或快捷键可以回到页码、目录、搜索结果或批注跳转前的位置。
- **打开文档**：阅读器在固定视口中绘制。文件扫描与渲染副本写入在后台 isolate 完成，批注面板缩略图、目录和文本标记索引按需加载。Android 外部文件流在后台导入，来源或内容不同的同名文件单独保存。

## 快捷键（桌面）

| 快捷键 | 作用 |
| --- | --- |
| `V` `H` `U` `P` `M` `R` `N` `T` `E` | 浏览、高亮、下划线、钢笔、荧光笔、图形、便签、文字、橡皮 |
| `Ctrl+S` | 把批注写入当前 PDF |
| `Ctrl+Shift+M` | 复制全部批注为 Markdown |
| `Ctrl+F` / `Ctrl+B` | 搜索 / 书签 |
| `Ctrl+G` / `Alt+←` / `Alt+→` | 跳转页码 / 返回上一处 / 前进到下一处 |
| `Ctrl+Z` / `Ctrl+Y` | 撤销 / 重做 |
| `Ctrl+=` `Ctrl+-` `Ctrl+0` / `Ctrl+Shift+2` `3` | 缩放 / 适应宽度 / 适应整页 |
| `Delete` | 删除选中批注 |
| `Ctrl+Tab` / `Ctrl+W` | 切换 / 关闭文档 |
| `Ctrl+1` `Ctrl+2` `Ctrl+3` | 书架 / 批注 / 设置 |
| `F1` | 快捷键一览 |

## 结构

```
lib/
  design/     设计系统：配色(seededColorScheme/表面层级)、液态玻璃(LiquidGlass / GooGlass，glass_capture.dart 共享背景，shaders/liquid_glass.frag 光学采样)、
              融合形状(goo：最多 6 个任意摆放的圆角块的平滑并集，轮廓与着色器同一距离场)、弹簧动效(motion：SpringValue/LiquidMotion)、
              按钮/融合按钮行/开关/分段控件、LiquidSelector(底栏与工具栏共用的液态选择器)、菜单/弹窗/面板/提示
  pdf/        pdf_core：PDF 解析(xref 表/流、对象流、PNG 预测器、损坏修复)与序列化
              pdf_annotations：批注读写、外观流、增量更新、渲染副本剥离、AI 索引页
  services/   文件准备与保存、Markdown 导出、页面文字索引(吸附/原句)、缩略图、存储、示例文档
  state/      AppController(偏好/书架/打开的文档)、ReaderController(批注/撤销/工具/写入状态)
  screens/    外壳(玻璃底栏 + 书架到阅读器的纸面展开、正文与工具栏渐入)、书架、批注汇总、设置、阅读器
  widgets/reader/  页面批注层、工具坞、面板、顶栏/搜索/页码拖动条、编辑器
```

阅读器渲染的是缓存目录里的一份副本（已剥离 Lumina 自己的批注，改由叠加层实时绘制以便编辑），因此写入用户原文件时不会与渲染器冲突。

## 运行

```powershell
flutter pub get
flutter run -d windows
flutter test
```

- Windows 和 Android 的 Impeller 后端会使用独立的折射着色器。Skia 使用共享背景的磨砂和饱和度处理。遇到平台视图等无法重画到纹理的内容时，控件切换到原生磨砂。
- 视觉调试：`--dart-define=LUMINA_DEMO=panel,select,menu,pen` 打开阅读器后自动展示对应状态；`-t lib/dev/glass_lab.dart` 是液态玻璃实验页（`--dart-define=LG_DEBUG=1` 显示着色器坐标）；`-t lib/dev/liquid_lab.dart` 用合成触摸驱动真实控件，展示按住、拖动、融合中的状态（`--dart-define=LAB_DARK=true` 深色）；`-t lib/dev/liquid_lab2.dart` 展示按钮被拉长、搜索框伸展、底栏收缩、卡片下沉（`--dart-define=LAB_MENU=true` 演示菜单高亮滑动）；`-t lib/dev/reader_shots.dart --dart-define=SHOTS_OUT=<目录>` 用合成的触摸和鼠标事件驱动真实阅读器，把选区、手柄放大镜和选区工具条（按下、滑动、悬停、长按选色）在浅色、深色、夜间、护眼下的截图写入该目录，菜单的展开中、按住和拖出边缘也会截图，跑完自动退出。
- 用 `--dart-define=LG_NO_REFRACTION=true` 检查磨砂，用 `LG_DEBUG=1` 或 `LG_DEBUG=2` 检查采样坐标和折射边缘。通过 `--dart-define=LG_PROFILE=true` 可启用共享背景捕获和像素计数。
- 使用 `flutter run --profile -d windows -t lib/dev/glass_profile.dart` 跑图书列表、实际 PDF、工具拖动、菜单和搜索测试。测试程序生成临时文档和独立书架，输出明暗截图与帧耗时到测试程序的 `glass-profile` 目录。Android 输出位于测试应用自己的外部文件目录。验证数据见 [玻璃渲染验证](docs/glass-validation.md)。

- 新增批注的开销：`flutter build windows --profile -t lib/dev/annotate_profile.dart` 后运行生成的程序，它在真实阅读器里反复添加高亮和钢笔笔画（包括一份已有 580 条批注的文档），输出每帧的 UI / 光栅耗时以及 UI 线程被阻塞的最长时间。

开档性能、连体控件与折叠布局的验证方法及结果见 [阅读器交互验证](docs/reader-opening-fold.md)。

## 发布构建

```powershell
flutter build windows --release
```

```powershell
flutter build apk --release --split-per-abi --target-platform android-arm64
```

- 版本号取自 `pubspec.yaml` 的 `version`。Windows 文件属性和「设置 → 开源许可」都显示这个版本。
- Windows 版分发 `build/windows/x64/runner/Release/` 整个文件夹。
- 只出 ARM64 安装包时，`--target-platform android-arm64` 必须和 `--split-per-abi` 一起用。单加前者时引擎只有 arm64，插件却仍带着 armeabi-v7a 和 x86_64 的原生库，32 位设备能装上，打开就崩溃。拆分后 versionCode 自动加 2000，例如 `1.5.0+6` 对应 2006。
- 正式签名：在 `android/key.properties` 中写入 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`。没有这个文件时，release 构建退回 debug 签名，只能用于测试，不能上架。`key.properties` 和密钥库已被 `android/.gitignore` 排除。
- 应用图标由 `python tool/generate_icons.py`（SDF 极简「切角纸 + 单道光痕」设计，需要 numpy 和 Pillow）生成，会覆盖 Windows 的 `app_icon.ico`、Android 各密度的启动图标和自适应/单色主题图标，以及 `branding/` 下的母版。加 `--preview` 时另外输出各尺寸对照图 `branding/icon-preview.png`。

## 下载与安装

前往 [GitHub Releases](https://github.com/Gurara-nya/Lumina-PDF/releases) 下载最新版本：

- **Windows x64**：下载 `Lumina-PDF-<版本>-Windows-x64.zip`，解压后运行 `Lumina PDF/lumina_pdf.exe`（Windows 10/11 64 位）。
- **Android ARM64**：下载 `Lumina-PDF-<版本>-Android-arm64.apk` 直接安装（正式签名构建）。

## 许可说明

本项目采用 **GNU General Public License v3.0 (GPL-3.0)** 开源协议，详见 [LICENSE](LICENSE)。

- Copyright (C) 2026 Gurara
- 你可以自由使用、研究、修改和分发本软件，但任何修改后的版本或衍生作品均须以 **GPL-3.0** 协议开源并保留原作者版权声明。
- 界面风格参考了 FlClash（GPL-3.0）公开的设计规范与实测参数，代码为独立实现，未复制其 `prism_ui` 源码。
- 内置 PDF 渲染引擎使用 PDFium（预编译库来自 [bblanchon/pdfium-binaries](https://github.com/bblanchon/pdfium-binaries)，BSD-3-Clause）。

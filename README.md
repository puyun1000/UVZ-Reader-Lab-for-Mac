# UVZ Reader Lab 0.42.1

独立实现的原生macOS扫描图书阅读与整理应用。支持UVZ／ZIP、PDZ、EPUB、PDG及PDG文件夹、PDF、DjVu和多页TIFF。适用于Apple芯片Mac、macOS14及以上；当前使用临时签名，未经Apple公证。

补书签支持在浙图核对同册后尝试读取原生 XML 或文字目录，也能按物理页范围识别本书目录。自动识别结果先进入可核对的编辑草稿。

**历史版本：[版本历史与下载](Docs/VersionHistory.md) · [每次更新记录](CHANGELOG.md) · [全部发行版](https://github.com/puyun1000/UVZ-Reader-Lab-for-Mac/releases)**。原包、仅源码和仅文字记录分别标明；历史附件长期保留。

## 0.42.1 · 2026.12.27

- “补书签”与“在线目录”共用浙图登录。可修改检索书名或 ISBN，按同册编号核对详情。尝试读取页面提供的原生 XML 或文字目录，增加独立的“超星 DX…”目录入口，支持导入 XML、JSON、BookContents.dat 和五段式 TXT。
- 单本和批量窗口可选择“识别本书目录页…”，填写物理页范围，在本机识别后送入目录草稿。无页面标签的 PDF 可同时指定正文第 1 页所在物理页。
- 合并扫描书页面类型识别改进，根据相邻印刷页码和版式区分折页、辅文、占号图页和额外插图。冲突位置标记待核对。
- 原生目录读取为实验功能，实测读秀试读样本未取得原生目录，超星 DX 样本均返回空列表。联网查询不执行 OCR。OCR 结果需核对页码与层级。安装包适用于 Apple 芯片 Mac、macOS 14 及以上，临时签名，未经 Apple 公证。

## 联网题录

在“图书信息”中点“联网检索”，在批量规范命名中点“检索书单”。默认逐本判断并向多个平台提交 ISBN 或书名，手动选择可限定单一平台。英语注册组不能单独确定美国。可在“核对与导入…”查看推荐依据、选择版本和导入本地题录。详见[功能说明第 3.6 节](Resources/UserGuide.md)。

新增站点仍属实验功能，网页变更、访问权限和超时均可能影响提取。仅发送检索词，不上传图书和扫描页。登录由读者在所属机构网页完成。

阅读器保留单页／双页／连续显示、首页单独、从右至左、裁边、OCR与目录框选识别、独立目录编辑、页面编码校对、图书信息及重命名等功能。

## 安装与使用

安装到“应用程序”后打开一次，以注册Quick Look扩展。选中UVZ按空格预览，可查看后续页；更新后需要关闭旧预览窗口再打开。如系统未启用，在“系统设置 → 通用 → 登录项与扩展 → 快速查看”中选择本应用。

图书信息与命名在阅读窗口或“文件”菜单中，批量规范命名使用⇧⌘B，转换工作台使用⇧⌘K。识别和名称建议只更改草稿，保存／应用后才写文件；批量保存核对信息并改名。功能说明与更新说明统一在“帮助”中。

0.18.0修复DjVu原始像素、JPEG图层及超星照片页的行序和颜色，补齐原始DPI、EXIF方向和损坏图像校验；详见[保真说明](Docs/Raster-Fidelity-0.18.md)。0.17.1修复编辑文字位置、内嵌PDF/DjVu目录、批量书目保存、可调目录栏及长行目录编辑；0.16.0修复无信息字典PDF保存及改名失败，补充旧版PDG、预处理编码、内嵌DjVu与JPEG2000页面支持。机制、来源和边界见[解码扩展说明](Docs/Decoder-0.3.0.md)。

完整使用说明见[UserGuide](Resources/UserGuide.md)，更新记录见[ReleaseNotes](Resources/ReleaseNotes.md)，书目提取结构与限制见[解析说明](Docs/BibliographicExtraction.md)，转换路径与限制见[转换说明](Docs/Conversion.md)，在线服务机制与验证见[研究记录](Docs/OnlineReferences.md)。

## 构建与验证

使用macOS自带命令行开发工具运行 `./build.sh`，输出应用包及应用ZIP；运行时无需Python或Homebrew。DjVuLibre许可与对应源码随包提供。

`Tests/`包含归档与解码、格式、目录、信息保存、页面地址、编码纠正、书目解析及批量改名测试。`--naming-model-tests`验证字段推荐和格式管理；`QuickLook/Tests/PreviewControllerTests.swift`验证多页预览控制器。发布验证结果见[验证摘要](Docs/Validation-0.42.1.md)。

图书信息推荐依赖本机OCR和规则，不能替代人工书目核对。单一冲突来源、书法竖排、模糊扫描、多个丛书／ISBN及多卷合订仍可能无法准确分解。批量执行逐本完成，尚不提供执行后整批撤销。

## 参考与致谢

**网友阿虚开发的 macOS「UVZ阅读器」是本项目开发的基础和首要参考。** 感谢阿虚制作并持续更新这款应用；UVZ Reader Lab 从它的阅读体验与功能出发，按本项目的需求独立实现。用户于2026-10-19提供的版本记录表明，阿虚的应用已更新至 0.2.1；本项目早期研究记录对应较早的 0.1.9 版，后续持续跟进其更新进展。

也感谢网上读书园地的**stronghorse（老马）**开发的系列 Windows 工具：[UnicornViewer、Pdg2Pic、PdgCntEditor、PdgRenamer、PdgThumbViewer](https://www.cnblogs.com/stronghorse/) 等。它们的作者说明帮助本项目理解 PDG 页面分类、目录编辑与阅读导航；具体参考范围见[设计参考记录](ReferenceDesign.md)。本项目沿用独立原生界面，未打包参考应用的可执行程序及界面资源。0.23.0 的 PDZ 容器适配来自阿虚 0.3.11 源码，具体来源见 ThirdParty/Axu。实际改编或随包使用的第三方代码和工具另见[第三方声明](ThirdPartyNotices.txt)。


转换工作台流程参考PDG2PDF for Mac。在线目录获取使用应用内网页解析与浙江图书馆读者授权会话，不使用或复制第三方书签服务的接口、代码及图像资源。封面编号推算采用 [Wenbin Fan 的 DuXiu iid v3 Decoder 代码本](https://github.com/wbfan95/Duxiu-iid-v3-Decoder-JS)（CC BY 4.0），保留原始表格，用 Swift 实现离线候选查找。

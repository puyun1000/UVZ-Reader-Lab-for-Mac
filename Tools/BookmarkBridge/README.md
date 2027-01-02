# 按号取书签 · 可选的本机联动

Reader Lab 仅在用户发起查询时调用原版《自动解压合成PDF》5.3.4 的“获取书签”页。原工具及服务归其作者和运营方所有，使用须符合各自授权。此处提供连接程序源码和已验证组件的校验清单。安装包不含 Windows 程序、Wine、.NET Framework、用户书目或访问凭据。

## 1. 运行条件

本机验证环境为 Apple 芯片 Mac、Rosetta、Wine Stable 11、微软 .NET Framework 4.8。还需系统支持所用隔离配置。请自行取得可信、获准使用的组件。不要复用日常 Wine 盘，专用目录下不能放入个人文件。

在当前用户的「资源库 → Application Support → UVZ Reader Lab → BookmarkBridge」下准备以下内容。仅当前用户应有权读写该目录。

- Wine Stable.app/Contents/Resources/wine/bin/wine 是 Wine 入口。
- home 和 cache 是专用空目录。
- prefix 是已装好 .NET Framework 4.8 和中文字体的独立 64 位 Wine 环境。使用 Windows 10 模式，dosdevices 中仅保留指向 ../drive_c 的 c: 盘。不要映射 Mac 主目录、其他磁盘或网络盘。
准备好上述环境后，在 Reader Lab 选择“补书签 → 本机或原工具… → 配置联动… → 选择原版 ZIP…”。选择自己获准使用的《自动解压合成PDF》5.3.4 完整压缩包。应用在本机根据 Files.json 逐项校验，使用框架编译器生成连接程序，通过检查后才启用 prefix/drive_c/test/app534。若已有同名目录但校验不符，不会覆盖。请保留原件，检查后将异常目录移出专用环境，再重新配置。

应用安装到系统或个人的“应用程序”目录后，启动时及配置完成时会检查新版。若已通过检查且联动空闲，将 prefix/drive_c/test/app 下符合 5.3.2 清单的程序文件移到废纸篓。旧版主程序不匹配、忙碌或新版未通过检查时保留原状，下次启动重试。设置、其他软件和自己的 ZIP 不会清理。直接使用 WBFan、SQLite 或获授权的 XML 服务无需安装本工具。

如需手工配置，将完整 5.3.4 文件与 DirectoryHost.cs 放入专用的 app534 目录，在该 Windows 环境执行下列命令。

~~~bat
cd /d C:\test\app534
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /codepage:65001 /platform:x64 /r:System.Windows.Forms.dll /r:System.Core.dll /r:System.Drawing.dll /out:DirectoryHost.exe DirectoryHost.cs
copy 自动解压合成PDF.exe.config DirectoryHost.exe.config
~~~

## 2. 查询及核对

可直接在“按号取书签…”中选择“联动 5.3.4”。每次均需手动选择并授权启动，不作为常用来源。切换到其他来源时不会在后台调用原工具。

在“补书签”或“在线目录”中选择“本机或原工具…”，核实本册 SS 号或 DX 号，选择“原工具联网…”并确认。请勿同时操作原工具界面。连接程序运行原版程序集，切到获取书签页，输入 SS 数字或带 DX 号的详情页地址。获取的是原工具返回的目录文本。没有独立的读秀书签 API，也没有使用 OCR 补造结果。

原工具会自行连接第三方服务，部分通信使用明文 HTTP。Reader Lab 使用受限环境，不向其传入原书、文件路径、登录会话或个人信息。隔离配置限制文件访问、写入位置及出站端口，无法保证第三方服务的可用性、内容真实性或保密性。请在可信网络使用。如需验证、升级或服务不可用，请按原工具的正规提示处理，联动不会代为完成。

每次请求有独立编号。Reader Lab 核对本次编号、书号、层级、标题及正文页码后显示结果。外部服务可能返回错误的版本或册次，请对照原书核实。仅接受带正整数正文页码的条目。无页号分组及其他页面类型请使用原生 DAT、XML 等导入。也可导入 UTF-8 的 TAB 缩进文本，每行以 TAB 和正文页码结尾。保存前可撤销或放弃草稿。

专用环境中只允许映射独立 C 盘。若 Wine 为挂载的 Reader Lab 安装镜像建立了单对额外盘符，程序在启动前移除符合预期名称和设备格式的映射，不会卸载镜像。其他额外映射会阻止启动。

## 3. 验证

“查本机书库”不依赖此连接程序，可单独使用。验证命令为 `--verify-library-bookmarks 本机书籍路径 SS或DX 对应书号 书库目录`。书库内应只有一个其他匹配来源，否则需要人工选取。验证在编辑草稿处停止。

离线运行主程序的 --online-model-tests 可检查回包和目录校验。仅在明确同意外部服务和明文通信后，才可选用 --verify-local-bookmarks 本机书籍路径 SS或DX 对应书号 --allow-external-http 进行单册联动验证。此命令在本机形成目录草稿，输出标题、层级及物理页号，不保存图书。不要发布输出内容。

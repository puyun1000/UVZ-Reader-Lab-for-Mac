import Foundation
import CryptoKit

/// Optional local adapter. Never pass an archive, its path or a library session.
enum NumberDirectory {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/UVZ Reader Lab/BookmarkBridge",isDirectory:true)
    private static let bin = root.appendingPathComponent("Wine Stable.app/Contents/Resources/wine/bin")
    private static let folder = root.appendingPathComponent("prefix/drive_c/test")
    static let missing = "按号查询需另配《自动解压合成PDF》5.3.4、Wine 和本机连接程序。请参阅帮助 6.3，也可直接导入原生目录。"
    static func validate(_ kind:String,_ value:String) throws {
        guard (kind=="SS" && value.count==8 || kind=="DX" && (6...20).contains(value.count)),
              value.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw ReaderFailure("请填写 8 位 SS 号或 6 至 20 位 DX 号，只输入数字并保留开头的零。")
        }
    }

    static func parse(_ data:Data,ticket:String,kind:String,number:String) throws -> String {
        let invalid = ReaderFailure("原工具返回的目录格式或层级异常，未导入。请核对原工具结果。")
        guard data.count<=2097152,let raw=String(data:data,encoding:.utf8) else { throw invalid }
        let parts=raw.replacingOccurrences(of:"\r\n",with:"\n").split(separator:"\n",maxSplits:4,omittingEmptySubsequences:false)
        guard parts.count==5,parts[0]==ticket,parts[1]==kind,parts[2]==number else {
            throw ReaderFailure("返回的查询编号或书号与本次请求不符，未导入。")
        }
        switch parts[3] {
        case "ok": break
        case "empty": throw ReaderFailure("原工具没有返回书签。请核对书号，或尝试导入同册原生目录。")
        case "timeout": throw ReaderFailure("原工具未及时返回书签，请查看其窗口提示。")
        case "layout": throw ReaderFailure("无法识别原工具的获取书签窗口，请检查版本。")
        default: throw ReaderFailure("原工具已退出或无法完成查询。请检查原工具的启动、更新或验证提示。")
        }
        return try parseText(String(parts[4]))
    }

    static func parseText(_ input:String) throws -> String {
        let invalid=ReaderFailure("目录应为 TAB 缩进的标题、TAB 和正文页码。请核对层级、标题与页码。")
        var lines=[String](),last = -1
        let rows=input.replacingOccurrences(of:"\r\n",with:"\n").split(separator:"\n").filter{!$0.allSatisfy(\.isWhitespace)}
        for (index,raw) in rows.enumerated() {
            // Some exports indent the opening preface alone. Never flatten chapter gaps.
            let isolated=index==0 && rows.count>1 && rows[1].first != "\t" && raw.first=="\t" &&
                ["绪论","緒論","序","前言","导言","導言","引言"].contains(String(raw.dropFirst().prefix(while:{$0 != "\t"})))
            let line=isolated ? raw.dropFirst():raw
            let depth=line.prefix(while:{$0=="\t"}).count
            let pair=line.dropFirst(depth).split(separator:"\t",omittingEmptySubsequences:false)
            let page=pair.count==2 ? String(pair[1]):""
            let group=(page.isEmpty || page=="0") && index+1<rows.count && rows[index+1].prefix(while:{$0=="\t"}).count==depth+1
            guard lines.count<10000,depth<=last+1,(1...2).contains(pair.count),
                  !pair[0].localizedCaseInsensitiveContains("<html"),!pair[0].contains("\r"),
                  page.utf8.allSatisfy({(48...57).contains($0)}),let n=Int(group ? "0":page),group || n>0 else {throw invalid}
            lines.append(try NativeDirectory.format(String(pair[0]),level:depth,page:n,type:group ? 0:6))
            last=depth
        }
        guard !lines.isEmpty else { throw invalid }
        return lines.joined(separator:"\n")
    }

    static var installed: Bool {
        let fm=FileManager.default
        return fm.isReadableFile(atPath:folder.appendingPathComponent("app534/自动解压合成PDF.exe").path) && fm.isExecutableFile(atPath:bin.appendingPathComponent("wine").path)
            && fm.isExecutableFile(atPath:"/usr/bin/sandbox-exec")
            && fm.isReadableFile(atPath:folder.appendingPathComponent("app534/DirectoryHost.exe").path)
    }

    // Dedicated prefix, no macOS home volume mapping, no inherited credentials.
    private static let profile = #"""
(version 1)
(allow default)
(deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/root") (subpath "/private/var/folders") (subpath "/private/tmp"))
(allow file-read-metadata (literal "/Users") (literal (param "USERHOME")) (literal (param "LIB")) (literal (param "SUPPORT")) (literal (param "PARENT")))
(allow file-read* (subpath (param "ROOT")) (regex #"^/private/tmp/\.wine-"))
(deny file-write*)
(allow file-write* (subpath (param "PREFIX")) (subpath (param "HOME")) (subpath (param "CACHE")) (subpath "/dev") (regex #"^/private/tmp/\.wine-"))
(deny file-write* (subpath (param "DRIVES")))
(deny file-read* file-write* (regex #"^/dev/r?disk[0-9]"))
(deny network*)
(allow network* (local unix-socket) (remote unix-socket))
(allow network-outbound (remote tcp "*:80") (remote tcp "*:443"))
(deny network-outbound (remote ip "localhost:*"))
(allow network-outbound (remote tcp "*:6099"))
(allow network-outbound (remote tcp "*:8068"))
"""#
    // Wine may recreate a drive pair while the Reader Lab installer is mounted.
    // Only unlink that pair in our own prefix. Never follow or unmount its targets.
    static func prepareDrives(_ folder:URL) throws {
        let fm=FileManager.default
        let bad=ReaderFailure("专用 Wine 环境存在未知盘符或 C 盘设置异常。请核对盘符，或改用本机书库查询。")
        guard (try? folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false else {throw bad}
        func target(_ name:String)->String? {
            try? fm.destinationOfSymbolicLink(atPath:folder.appendingPathComponent(name).path)
        }
        let names=Set(try fm.contentsOfDirectory(atPath:folder.path))
        guard target("c:")=="../drive_c",names.contains("c:") else {throw bad}
        let extra=names.subtracting(["c:"])
        if extra.isEmpty {return}
        guard let drive=extra.first(where:{$0.range(of:#"^[d-y]:$"#,options:.regularExpression) != nil}),
              extra==[drive,drive+":"],
              let volume=target(drive),volume.range(of:#"\A/Volumes/UVZ Reader Lab [0-9]+\.[0-9]+\.[0-9]+(?: [0-9]+)?\z"#,options:.regularExpression) != nil,
              let device=target(drive+":"),device.range(of:#"\A/dev/rdisk[0-9]+(?:s[0-9]+)*\z"#,options:.regularExpression) != nil else {throw bad}
        for name in [drive+":",drive] {
            guard unlink(folder.appendingPathComponent(name).path)==0 else {throw bad}
        }
        guard try fm.contentsOfDirectory(atPath:folder.path)==["c:"],target("c:")=="../drive_c" else {throw bad}
    }

    private static func process(_ args:[String],work:URL)->Process {
        let fm=FileManager.default,prefix=root.appendingPathComponent("prefix"),drives=prefix.appendingPathComponent("dosdevices")
        let home=root.appendingPathComponent("home").path,cache=root.appendingPathComponent("cache").path
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        p.currentDirectoryURL=work
        p.environment=["HOME":home,"CFFIXED_USER_HOME":home,"PATH":bin.path+":/usr/bin:/bin:/usr/sbin:/sbin",
                       "TMPDIR":cache+"/","LANG":"zh_CN.UTF-8","LC_ALL":"zh_CN.UTF-8","USER":"test","LOGNAME":"test",
                       "WINEPREFIX":prefix.path,"WINEDEBUG":"-all","WINEDLLOVERRIDES":"winemenubuilder.exe=d;mshtml=d;mscoree=n"]
        let params=["DRIVES":drives.path,"ROOT":root.path,"HOME":home,"PREFIX":prefix.path,"CACHE":cache,"USERHOME":fm.homeDirectoryForCurrentUser.path,
                    "PARENT":root.deletingLastPathComponent().path,"SUPPORT":root.deletingLastPathComponent().deletingLastPathComponent().path,
                    "LIB":fm.homeDirectoryForCurrentUser.appendingPathComponent("Library").path]
        p.arguments=params.flatMap { ["-D",$0.key+"="+$0.value] } + ["-p",profile,bin.appendingPathComponent("wine").path]+args
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        return p
    }

    static func fetch(_ kind:String,_ number:String) throws -> String {
        try validate(kind,number)
        guard installed else {throw ReaderFailure(missing)}
        let fm=FileManager.default
        let prefix=root.appendingPathComponent("prefix")
        let lock=open(root.appendingPathComponent("lookup.lock").path,O_WRONLY|O_CREAT|O_NOFOLLOW,0o600)
        guard lock>=0 else {throw ReaderFailure(missing)}
        defer { close(lock) }
        guard flock(lock,LOCK_EX|LOCK_NB)==0 else {throw ReaderFailure("另一次按号查询尚未结束，请稍后再试。")}
        try validateInstallation()
        let drives=prefix.appendingPathComponent("dosdevices")
        try prepareDrives(drives)
        let ticket=UUID().uuidString.replacingOccurrences(of:"-",with:"")
        let path=folder.appendingPathComponent(ticket+".txt")
        defer {
            try? fm.removeItem(at:path)
            try? fm.removeItem(at:folder.appendingPathComponent(ticket+".tmp"))
        }
        let p=process([#"C:\test\app534\DirectoryHost.exe"#,kind,number,ticket],work:folder)
        try Task.checkCancellation()
        try p.run()
        let deadline=ProcessInfo.processInfo.systemUptime+60
        while p.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime>=deadline {
                p.terminate()
                for _ in 0..<10 where p.isRunning {Thread.sleep(forTimeInterval:0.05)}
                if p.isRunning {kill(p.processIdentifier,SIGKILL)}
                try Task.checkCancellation()
                throw ReaderFailure("按号查询超时，未导入结果。")
            }
            Thread.sleep(forTimeInterval:0.10)
        }
        try Task.checkCancellation()
        guard p.terminationStatus==0,let info=try? path.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile==true,info.isSymbolicLink==false,(info.fileSize ?? Int.max)<=2097152 else {
            throw ReaderFailure("未收到本次查询结果。请检查专用运行环境及原工具提示。")
        }
        return try parse(Data(contentsOf:path),ticket:ticket,kind:kind,number:number)
    }
}

extension NumberDirectory {
    private struct Versions:Decodable {
        let current:[String:String],legacy:[String:String]
        static func load()throws->Self {
            guard let url=Bundle.main.url(forResource:"Files",withExtension:"json") else {throw ReaderFailure("缺少联动程序版本清单。")}
            return try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        }
    }
    private static func hash(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private static func regular(_ url:URL,under base:URL,expected:String?=nil)->Bool {
        guard url.standardizedFileURL==url.resolvingSymlinksInPath().standardizedFileURL,
              url.path.hasPrefix(base.path+"/"),
              let attr=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              attr.isRegularFile==true,(attr.fileSize ?? 0)>0,(attr.fileSize ?? Int.max)<=32*1024*1024 else {return false}
        guard let expected else {return true}
        return (try? Data(contentsOf:url,options:.mappedIfSafe)).map(hash)==expected
    }
    static func prerequisites() -> [String] {
        var needs=[String]()
        let fm=FileManager.default
        if !fm.isExecutableFile(atPath:bin.appendingPathComponent("wine").path) {needs.append("专用 Wine Stable 运行环境")}
        if !fm.isReadableFile(atPath:root.appendingPathComponent("prefix/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/csc.exe").path) {needs.append("专用 64 位 Windows 环境与 .NET Framework 4.8")}
        if !fm.isExecutableFile(atPath:"/usr/bin/sandbox-exec") {needs.append("系统隔离工具")}
        return needs
    }
    static func validateInstallation(at location:URL?=nil)throws {
        let app=location ?? folder.appendingPathComponent("app534")
        guard prerequisites().isEmpty else {throw ReaderFailure(missing)}
        let v=try Versions.load()
        for (name,digest) in v.current {
            guard regular(app.appendingPathComponent(name),under:app,expected:digest) else {
                throw ReaderFailure("5.3.4 的 \(name) 缺失或校验不符，未运行。")
            }
        }
        guard let source=Bundle.main.url(forResource:"DirectoryHost",withExtension:"cs"),
              regular(app.appendingPathComponent("DirectoryHost.cs"),under:app,expected:hash(try Data(contentsOf:source))),
              regular(app.appendingPathComponent("DirectoryHost.exe"),under:app),
              regular(app.appendingPathComponent("DirectoryHost.exe.config"),under:app,expected:v.current["自动解压合成PDF.exe.config"]) else {throw ReaderFailure("请重新配置 5.3.4 连接程序。")}
    }
    static func install(_ zip:URL,rehearsal:Bool=false)throws {
        guard prerequisites().isEmpty else {throw ReaderFailure(missing)}
        let fm=FileManager.default
        let v=try Versions.load()
        guard (try zip.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)<=64*1024*1024,
              let source=Bundle.main.url(forResource:"DirectoryHost",withExtension:"cs") else {throw ReaderFailure("请选择原版 5.3.4 ZIP。")}
        let data=try Data(contentsOf:zip,options:.mappedIfSafe),entries=try BookArchive.readDirectory(data)
        let lock=open(root.appendingPathComponent("lookup.lock").path,O_WRONLY|O_CREAT|O_NOFOLLOW,0o600)
        guard lock>=0 else {throw ReaderFailure(missing)}
        defer {close(lock)}
        guard flock(lock,LOCK_EX|LOCK_NB)==0 else {throw ReaderFailure("已有联动任务，请稍后再试。")}
        try prepareDrives(root.appendingPathComponent("prefix/dosdevices"))
        let live=folder.appendingPathComponent("app534")
        guard rehearsal || !fm.fileExists(atPath:live.path) else {
            try validateInstallation()
            return
        }
        let stage=folder.appendingPathComponent("setup-"+UUID().uuidString)
        guard root.resolvingSymlinksInPath().path==root.path,folder.resolvingSymlinksInPath().path==folder.path else {throw ReaderFailure("专用目录不能指向其他位置。")}
        try fm.createDirectory(at:stage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:stage)}
        for (name,digest) in v.current {
            let matches=entries.filter{$0.name==name || $0.name=="自动解压合成PDF/"+name}
            guard matches.count==1,let item=matches.first,item.size<32*1024*1024 else {throw ReaderFailure("安装文件不是已验证的 5.3.4 版本。")}
            let bytes=try BookArchive.read(item,from:data)
            guard hash(bytes)==digest else {throw ReaderFailure("原程序组件校验不符，已停止。")}
            let dest=stage.appendingPathComponent(name)
            try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
            try bytes.write(to:dest)
        }
        try fm.copyItem(at:source,to:stage.appendingPathComponent("DirectoryHost.cs"))
        try fm.copyItem(at:stage.appendingPathComponent("自动解压合成PDF.exe.config"),to:stage.appendingPathComponent("DirectoryHost.exe.config"))
        let p=process([#"C:\windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#,"/codepage:65001","/platform:x64","/r:System.Windows.Forms.dll","/r:System.Core.dll","/r:System.Drawing.dll","/out:DirectoryHost.exe","DirectoryHost.cs"],work:stage)
        try p.run()
        let deadline=ProcessInfo.processInfo.systemUptime+90
        while p.isRunning {
            if ProcessInfo.processInfo.systemUptime>deadline {p.terminate();throw ReaderFailure("编译连接程序超时。")}
            Thread.sleep(forTimeInterval:0.1)
        }
        guard p.terminationStatus==0 else {throw ReaderFailure("连接程序未编译成功，请检查 .NET Framework 4.8。")}
        try validateInstallation(at:stage)
        if !rehearsal {try fm.moveItem(at:stage,to:live)}
    }
    // Only files from the known 5.3.2 installation are eligible. User
    // preferences and unknown files are retained, even inside the old folder.
    private static func retireOld(in old:URL,move:(URL)throws->Void = {try FileManager.default.trashItem(at:$0,resultingItemURL:nil)})throws->Int {
        let fm=FileManager.default
        guard fm.fileExists(atPath:old.path),old.resolvingSymlinksInPath().path==old.path else {return 0}
        let legacy=try Versions.load().legacy
        let marker="自动解压合成PDF.exe"
        guard let digest=legacy[marker],regular(old.appendingPathComponent(marker),under:old,expected:digest) else {return 0}
        var moved=0
        for name in legacy.keys.sorted().filter({$0 != marker})+[marker] {
            let url=old.appendingPathComponent(name)
            guard regular(url,under:old,expected:legacy[name]) else {continue}
            try move(url);moved+=1
        }
        return moved
    }
    // Test only on copies of recognized program files. Never read user settings.
    static func rehearseUpgrade(_ zip:URL)throws->Int {
        try install(zip,rehearsal:true)
        let fm=FileManager.default,legacy=try Versions.load().legacy
        let old=folder.appendingPathComponent("app")
        let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:tmp)}
        var copied=0
        for (name,digest) in legacy {
            let src=old.appendingPathComponent(name),dest=tmp.appendingPathComponent(name)
            guard regular(src,under:old,expected:digest) else {continue}
            try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.copyItem(at:src,to:dest);copied+=1
        }
        let keep=["softset.ini","private.txt","autoUpdate.exe"].map { tmp.appendingPathComponent($0) }
        if fm.fileExists(atPath:keep[2].path) {copied-=1}
        let data=Data("test".utf8)
        for url in keep {try data.write(to:url,options:.atomic)}
        let n=try retireOld(in:tmp) {try fm.moveItem(at:$0,to:tmp.appendingPathComponent(UUID().uuidString))}
        guard n>0,n==copied,keep.allSatisfy({(try? Data(contentsOf:$0))==data}),
              try retireOld(in:tmp,move:{_ in throw ReaderFailure("重复清理")})==0 else {throw ReaderFailure("升级演练失败。")}
        return n
    }
    static func retireIfInstalled() {
        let path=Bundle.main.bundleURL.standardizedFileURL.path
        guard path.hasPrefix("/Applications/") || path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path+"/Applications/"),
              installed,folder.appendingPathComponent("app").resolvingSymlinksInPath().path==folder.appendingPathComponent("app").path else {return}
        DispatchQueue.global(qos:.utility).async {
            let lock=open(root.appendingPathComponent("lookup.lock").path,O_WRONLY|O_CREAT|O_NOFOLLOW,0o600)
            guard lock>=0 else {return}
            defer {close(lock)}
            guard flock(lock,LOCK_EX|LOCK_NB)==0 else {return}
            do {
                let old=folder.appendingPathComponent("app")
                guard FileManager.default.fileExists(atPath:old.appendingPathComponent("自动解压合成PDF.exe").path) else {return}
                try validateInstallation()
                try prepareDrives(root.appendingPathComponent("prefix/dosdevices"))
                _=try retireOld(in:old)
            }
            catch {NSLog("旧版联动组件暂未清理，请检查新版配置。")}
        }
    }
}

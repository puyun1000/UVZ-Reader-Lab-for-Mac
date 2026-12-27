import Foundation
import CryptoKit

/// Optional local adapter. Never pass an archive, its path or a library session.
enum NumberDirectory {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/UVZ Reader Lab/BookmarkBridge",isDirectory:true)
    private static let bin = root.appendingPathComponent("Wine Stable.app/Contents/Resources/wine/bin")
    private static let folder = root.appendingPathComponent("prefix/drive_c/test")
    static let missing = "按号查询需另配《自动解压合成PDF》5.3.2、Wine 和本机连接程序。请参阅帮助 6.3，也可直接导入原生目录。"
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
        for line in input.replacingOccurrences(of:"\r\n",with:"\n").split(separator:"\n") {
            let depth=line.prefix(while:{$0=="\t"}).count
            let pair=line.dropFirst(depth).split(separator:"\t",omittingEmptySubsequences:false)
            guard lines.count<10000,depth<=last+1,pair.count==2,
                  !pair[0].localizedCaseInsensitiveContains("<html"),!pair[0].contains("\r"),
                  pair[1].utf8.allSatisfy({(48...57).contains($0)}),let n=Int(pair[1]),n>0 else {throw invalid}
            lines.append(try NativeDirectory.format(String(pair[0]),level:depth,page:n,type:6))
            last=depth
        }
        guard !lines.isEmpty else { throw invalid }
        return lines.joined(separator:"\n")
    }

    static var installed: Bool {
        let fm=FileManager.default
        return fm.isExecutableFile(atPath:bin.appendingPathComponent("wine").path)
            && fm.isExecutableFile(atPath:"/usr/bin/sandbox-exec")
            && fm.isReadableFile(atPath:folder.appendingPathComponent("app/DirectoryHost.exe").path)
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
(deny network*)
(allow network* (local unix-socket) (remote unix-socket))
(allow network-outbound (remote tcp "*:80") (remote tcp "*:443"))
(deny network-outbound (remote ip "localhost:*"))
(allow network-outbound (remote tcp "*:6099"))
(allow network-outbound (remote tcp "*:8068"))
"""#
    static func fetch(_ kind:String,_ number:String) throws -> String {
        try validate(kind,number)
        guard installed else {throw ReaderFailure(missing)}
        let fm=FileManager.default
        let prefix=root.appendingPathComponent("prefix")
        guard try fm.contentsOfDirectory(atPath:prefix.appendingPathComponent("dosdevices").path)==["c:"],
              try fm.destinationOfSymbolicLink(atPath:prefix.appendingPathComponent("dosdevices/c:").path)=="../drive_c" else {
            throw ReaderFailure("请使用仅映射独立 C 盘的专用 Wine 环境。")
        }
        let original=try Data(contentsOf:folder.appendingPathComponent("app/自动解压合成PDF.exe"))
        guard SHA256.hash(data:original).map({String(format:"%02x",$0)}).joined()=="97503c5142a2cdddf8d01beba853b27748b8fe5e99536bbd51868835e20ccda8" else {
            throw ReaderFailure("原工具与已验证的 5.3.2 版本不同，已停止联动。")
        }
        let lock=open(root.appendingPathComponent("lookup.lock").path,O_WRONLY|O_CREAT|O_NOFOLLOW,0o600)
        guard lock>=0 else {throw ReaderFailure(missing)}
        defer { close(lock) }
        guard flock(lock,LOCK_EX|LOCK_NB)==0 else {throw ReaderFailure("另一次按号查询尚未结束，请稍后再试。")}
        let ticket=UUID().uuidString.replacingOccurrences(of:"-",with:"")
        let path=folder.appendingPathComponent(ticket+".txt")
        defer {
            try? fm.removeItem(at:path)
            try? fm.removeItem(at:folder.appendingPathComponent(ticket+".tmp"))
        }
        let home=root.appendingPathComponent("home").path,cache=root.appendingPathComponent("cache").path
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        p.currentDirectoryURL=folder
        p.environment=["HOME":home,"CFFIXED_USER_HOME":home,"PATH":bin.path+":/usr/bin:/bin:/usr/sbin:/sbin",
                       "TMPDIR":cache+"/","LANG":"zh_CN.UTF-8","LC_ALL":"zh_CN.UTF-8","USER":"test","LOGNAME":"test",
                       "WINEPREFIX":prefix.path,"WINEDEBUG":"-all","WINEDLLOVERRIDES":"winemenubuilder.exe=d;mshtml=d;mscoree=n"]
        let params=["ROOT":root.path,"HOME":home,"PREFIX":prefix.path,"CACHE":cache,"USERHOME":fm.homeDirectoryForCurrentUser.path,
                    "PARENT":root.deletingLastPathComponent().path,"SUPPORT":root.deletingLastPathComponent().deletingLastPathComponent().path,
                    "LIB":fm.homeDirectoryForCurrentUser.appendingPathComponent("Library").path]
        p.arguments=params.flatMap { ["-D",$0.key+"="+$0.value] } + ["-p",profile,bin.appendingPathComponent("wine").path,
                        #"C:\test\app\DirectoryHost.exe"#,kind,number,ticket]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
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

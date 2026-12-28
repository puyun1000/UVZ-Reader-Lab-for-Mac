import Foundation

/// Searches only an explicitly chosen local library. No account, network or helper process.
enum LibraryDirectory {
    struct IDs: Equatable {
        let ss,dx:String
        init?(_ text:String) {
            var ss=Set<String>(),dx=Set<String>()
            for line in text.replacingOccurrences(of:"\u{feff}",with:"").components(separatedBy:.newlines) {
                guard let sep=line.firstIndex(where:{"=:：".contains($0)}) else {continue}
                let key=line[..<sep].trimmingCharacters(in:.whitespaces).uppercased()
                let value=line[line.index(after:sep)...].trimmingCharacters(in:.whitespaces)
                guard !value.isEmpty else {continue}
                switch key {
                case "SS号","SS號","SSID":ss.insert(value)
                case "DX号","DX號","DXID","DXNUMBER":dx.insert(value)
                default:continue
                }
            }
            guard ss.count<=1,dx.count<=1 else {return nil}
            func valid(_ kind:String,_ n:String?) -> String {
                guard let n,n.contains(where:{$0 != "0"}),(try? NumberDirectory.validate(kind,n)) != nil else {return ""}
                return n
            }
            self.ss=valid("SS",ss.first);self.dx=valid("DX",dx.first)
            if self.ss.isEmpty && self.dx.isEmpty {return nil}
        }
        func matches(_ kind:String,_ value:String,ss expectedSS:String,dx expectedDX:String)->Bool {
            (kind=="SS" ? ss==value:dx==value) &&
            (expectedSS.isEmpty || ss.isEmpty || expectedSS==ss) &&
            (expectedDX.isEmpty || dx.isEmpty || expectedDX==dx)
        }
    }
    struct Match {
        let url:URL,ids:IDs
    }
    struct Search {
        var candidates=[Match]()
        var scanned=0,skipped=0,conflicts=0
    }
    private final class Cached: NSObject {
        let ids:IDs?
        init(_ ids:IDs?) {self.ids=ids}
    }
    // Cache identifiers only in process memory. Always reopen and verify before previewing.
    private static let cache:NSCache<NSString,Cached> = {
        let c=NSCache<NSString,Cached>();c.countLimit=20000;return c
    }()
    private static func read(_ url:URL,expected:IDs?=nil,pages:[BookPage]=[]) throws -> (IDs,String?)? {
        let bytes=try Data(contentsOf:url,options:.alwaysMapped)
        var info:ArchiveEntry?,toc:ArchiveEntry?
        func path(_ entry:ArchiveEntry)->NSString {entry.name.replacingOccurrences(of:"\\",with:"/") as NSString}
        for e in try BookArchive.readDirectory(bytes) {
            guard e.name.utf8.count>=12,e.name.suffix(4).lowercased()==".dat" else {continue}
            let name=path(e)
            guard !name.hasPrefix("__MACOSX/") else {continue}
            switch name.lastPathComponent.lowercased() {
            case "bookinfo.dat":guard info==nil else {return nil};info=e
            case "bookcontents.dat":guard toc==nil else {return nil};toc=e
            default:continue
            }
        }
        guard let info,let toc,path(info).deletingLastPathComponent==path(toc).deletingLastPathComponent,
              [info,toc].allSatisfy({$0.size>0 && $0.size<=2_097_152 && $0.packedSize<=2_101_248}),
              let text=BookArchive.legacyText(try BookArchive.read(info,from:bytes)),let ids=IDs(text) else {return nil}
        guard let expected else {return (ids,nil)}
        guard ids==expected else {return nil}
        return (ids,try NativeDirectory.parse(BookArchive.read(toc,from:bytes),xml:false,pages:pages))
    }
    static func load(_ match:Match,pages:[BookPage]=[]) throws -> String {
        guard let text=try read(match.url,expected:match.ids,pages:pages)?.1 else {throw ReaderFailure("来源书号或目录已变化，请重新查询。")}
        return text
    }
    static func find(_ folder:URL,kind:String,number:String,ss:String,dx:String,excluding:URL?=nil) throws -> Search {
        try NumberDirectory.validate(kind,number)
        let keys:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]
        var result=Search()
        guard folder.isFileURL,FileManager.default.isReadableFile(atPath:folder.path),
              let walker=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsPackageDescendants],errorHandler:{_,_ in result.skipped+=1;return true}) else {
            throw ReaderFailure("无法读取书库，请重新选择文件夹。")
        }
        let omit=excluding?.resolvingSymlinksInPath().standardizedFileURL
        for case let url as URL in walker {
            try Task.checkCancellation()
            guard ["uvz","zip"].contains(url.pathExtension.lowercased()) else {continue}
            do {
                let v=try url.resourceValues(forKeys:keys)
                guard v.isRegularFile==true,v.isSymbolicLink==false,
                      !(v.isUbiquitousItem==true && v.ubiquitousItemDownloadingStatus == .notDownloaded),
                      url.standardizedFileURL != omit else {continue}
                result.scanned+=1
                let key="\(url.path)\n\(v.fileSize ?? -1)\n\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)" as NSString
                let ids:IDs?
                if let hit=cache.object(forKey:key) {ids=hit.ids}
                else {
                    ids=try autoreleasepool {try read(url)?.0}
                    if v.contentModificationDate != nil {cache.setObject(Cached(ids),forKey:key)}
                }
                guard let ids,(kind=="SS" ? ids.ss:ids.dx)==number else {continue}
                guard ids.matches(kind,number,ss:ss,dx:dx) else {result.conflicts+=1;continue}
                result.candidates.append(Match(url:url,ids:ids))
            } catch {result.skipped+=1}
        }
        result.candidates.sort{$0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending}
        return result
    }
}

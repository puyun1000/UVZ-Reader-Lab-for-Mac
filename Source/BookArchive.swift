import Foundation
import CoreFoundation
import PDFKit
import ImageIO
import CryptoKit
import Darwin

@_silgen_name("lab_inflate")
private func inflateRaw(_ source: UnsafePointer<UInt8>, _ count: Int,
                        _ destination: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int32
@_silgen_name("lab_crc32")
private func crc32Bytes(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32
@_silgen_name("lab_inflate_zlib")
private func inflateZlib(_ source: UnsafePointer<UInt8>, _ count: Int,
                         _ destination: UnsafeMutablePointer<UInt8>, _ capacity: Int) -> Int
@_silgen_name("lab_inflate_contents_without_adler")
private func inflateContentsWithoutAdler(_ source: UnsafePointer<UInt8>, _ count: Int,
                                         _ destination: UnsafeMutablePointer<UInt8>, _ capacity: Int) -> Int
@_silgen_name("lab_inflate_prefix")
private func inflatePrefix(_ source: UnsafePointer<UInt8>, _ count: Int, _ destination: UnsafeMutablePointer<UInt8>, _ capacity: Int) -> Int

@_silgen_name("pdz_to_uvz")
private func decodePDZ(_ source:UnsafePointer<UInt8>,_ count:Int,_ output:UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,_ length:UnsafeMutablePointer<Int>,_ error:UnsafeMutablePointer<CChar>,_ capacity:Int)->Int32
@_silgen_name("lab_pdg_free")
private func freePDZ(_ bytes:UnsafeMutableRawPointer)
struct ReaderFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct PageKey: Comparable {
    // Persisted group IDs are independent of the reading order. Keep the
    // original eight IDs stable in both DAT targets and native page maps.
    static let titles = ["封面","书名","版权","前言","目录","正文","附录","封底","前折页","后折页","插图","拉页","跨页","书脊","文前辅文","文后辅文","文后彩插","文后图版","文前彩插","文前图版","其他"]
    static let prefixes = ["cov","bok","leg","fow","!","","att","bac","ffl","bfl","plt","fld","spr","spn","pre","pst","cpl","tpl","fcp","ftp"]
    static let readingOrder = [0,8,14,1,2,18,19,3,4,5,6,15,16,17,9,7,10,11,12,13]
    static let supplements = 10...13
    var isSupplement:Bool {Self.supplements.contains(group)}
    static let rank = Dictionary(uniqueKeysWithValues:readingOrder.enumerated().map{($1,$0)})
    let group: Int
    let number: Int
    let name: String
    static func < (a: Self, b: Self) -> Bool {
        if a.group != b.group { return (rank[a.group] ?? Int.max) < (rank[b.group] ?? Int.max) }
        if a.number != b.number { return a.number < b.number }
        return a.name < b.name
    }
}

/// Compatibility behavior reconstructed from the reference application's pageKey function.
func pageKey(_ filename: String) -> PageKey {
    let name = (filename as NSString).lastPathComponent.lowercased()
    let stem = (name as NSString).deletingPathExtension
    let first = stem.split(separator: "_").first.map(String.init) ?? ""
    let number = Int(String(first.filter(\.isNumber))) ?? 0
    let prefix = String(stem.prefix(while: { !$0.isNumber }))
    let group: Int
    switch prefix {
    case "cov": group = number < 2 ? 0 : 7
    case "bok": group = 1
    case "leg": group = 2
    case "fow": group = 3
    case "!": group = 4
    case "": group = 5
    case "att": group = 6
    case "bac": group = 7
    case "ffl": group = 8
    case "bfl": group = 9
    case "plt": group = 10
    case "fld": group = 11
    case "spr": group = 12
    case "spn": group = 13
    case "pre": group = 14
    case "pst": group = 15
    case "cpl": group = 16
    case "tpl": group = 17
    case "fcp": group = 18
    case "ftp": group = 19
    default: group = PageKey.prefixes.count
    }
    return PageKey(group: group, number: number, name: name)
}

/// Original publisher labels are preferred to inferred page types.
enum PublisherPageLabels {
    static let aliases: [(String,Int)] = [
        ("文前彩插",18),("文前彩版",18),("文前图版",19),("文前圖版",19),("文前辅文",14),("文前輔文",14),("文前辅助文字",14),("文后辅文",15),("文後輔文",15),
        ("文后彩插",16),("文後彩插",16),("彩色图版",16),("彩色圖版",16),("彩插",16),("彩版",16),
        ("文后图版",17),("文後圖版",17),("图版",17),("圖版",17),
        ("前折页",8),("前折頁",8),("后折页",9),("後折頁",9),("书名页",1),("書名頁",1),
        ("扉页",1),("扉頁",1),("版权页",2),("版權頁",2),("封面",0),("封底",7),
        ("序言",3),("译序",3),("譯序",3),("序",3),("凡例",3),("出版说明",3),("出版說明",3),
        ("前言页",3),("前言頁",3),("目录页",4),("目錄頁",4),("目次",4),("正文页",5),("正文頁",5),("附录页",6),("附錄頁",6),
        ("书名",1),("書名",1),("版权",2),("版權",2),("前言",3),("目录",4),("目錄",4),
        ("正文",5),("附录",6),("附錄",6),("插图",10),("插圖",10),("拉页",11),("跨页",12),("书脊",13)]
    static func parse(_ raw:String) -> (Int,Int?)? {
        let normalized=raw.precomposedStringWithCompatibilityMapping
        let label=String(normalized.unicodeScalars.filter{!CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)}).lowercased()
        if let n=Int(label),n>=0,n<1_000_000 {return (5,n)}
        let pairs=aliases+PageKey.prefixes.enumerated().filter{!$0.element.isEmpty}.map{($0.element,$0.offset)}
        for (prefix,g) in pairs where label.hasPrefix(prefix) {
            let suffix=String(label.dropFirst(prefix.count)).trimmingCharacters(in:CharacterSet(charactersIn:"·:-："))
            if suffix.isEmpty {return (g,nil)}
            if let n=Int(suffix) ?? ChinesePageNumber.parse(suffix).flatMap(Int.init),n>=0,n<1_000_000 {
                return (g==0 && prefix=="cov" && n>=2 ? 7:g,n)
            }
        }
        return nil
    }
    /// Import only a complete, unambiguous map with typed labels. Ordinary numbered PDFs
    /// and Roman or alphabetic front matter remain available for review.
    static func classified(_ labels:[String])->[(Int,Int?)?] {
        var parsed=labels.map(parse)
        let body=parsed.indices.filter{parsed[$0]?.0==5}
        for i in labels.indices {
            guard let (g,n)=parsed[i],[16,17].contains(g) else {continue}
            let raw=labels[i].trimmingCharacters(in:.whitespacesAndNewlines)
            // Generic plate labels require position to establish the series.
            // Explicit cpl/tpl and 文后 labels already identify the series.
            guard ["彩色","彩版","彩插","图版","圖版"].contains(where:raw.hasPrefix) else {continue}
            if let first=body.first,i<first {parsed[i]=(g==16 ? 18:19,n)}
            else if let first=body.first,let last=body.last,i>first,i<last {parsed[i]=(10,n)}
        }
        return parsed
    }
    static func keys(_ labels:[String],name:String)->[PageKey]? {
        var counters=[Int:Int](),seen=Set<Int>(),result=[PageKey]()
        for label in classified(labels) {
            guard let (group,number)=label else {return nil}
            let n=number ?? (counters[group] ?? 0)+1
            guard seen.insert(group*1_000_000+n).inserted else {return nil}
            counters[group]=n
            result.append(PageKey(group:group,number:n,name:name))
        }
        return result.contains{$0.group != 5} ? result:nil
    }
}

enum ChinesePageNumber {
    static let characters = "〇零○一二兩两三四五六七八九十百千万萬壹貳贰參叁肆伍陸陆柒捌玖拾佰仟廿卅卌"

    static func parse(_ text: String) -> String? {
        let value = text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
        guard (1...12).contains(value.count) else { return nil }
        let groups = ["〇零○", "一壹", "二兩两貳贰", "三參叁", "四肆", "五伍", "六陸陆", "七柒", "八捌", "九玖"]
        func digit(_ character: Character) -> Int? {
            if character.isASCII { return character.wholeNumberValue }
            return groups.firstIndex { $0.contains(character) }
        }
        let decimal = value.compactMap(digit)
        if decimal.count == value.count, decimal.count <= 6 {
            let number = Int(decimal.map(String.init).joined()) ?? 0
            return number > 0 ? String(number) : nil
        }
        let units: [Character: Int] = ["十":10,"拾":10,"百":100,"佰":100,"千":1000,"仟":1000,"万":10000,"萬":10000]
        let tens: [Character: Int] = ["廿":20,"卅":30,"卌":40]
        var result = 0, section = 0, lastUnit = 10_000, pending: Int?, hasZero = false
        for (index, character) in value.enumerated() {
            if let digit = digit(character) {
                guard pending == nil, digit != 0 || ((section > 0 || result > 0) && !hasZero) else { return nil }
                if digit == 0 { hasZero = true }
                else { pending = digit }
            } else if let ten = tens[character], index == 0 {
                section = ten
                lastUnit = 10
            } else if let unit = units[character] {
                if unit == 10_000 {
                    guard result == 0, section > 0 || pending != nil else { return nil }
                    result = (section + (pending ?? 0)) * unit
                    section = 0
                    lastUnit = unit
                } else {
                    guard unit < lastUnit, pending != nil || (unit == 10 && index == 0) else { return nil }
                    section += (pending ?? 1) * unit
                    lastUnit = unit
                }
                pending = nil
                hasZero = false
            } else { return nil }
        }
        if pending != nil, lastUnit > 10, !hasZero { return nil }
        let number = result + section + (pending ?? 0)
        return (1...999_999).contains(number) ? String(number) : nil
    }
}

struct ArchiveEntry {
    let name: String
    let rawName: Data
    let flags: UInt16
    let method: UInt16
    let crc: UInt32
    let packedSize: Int
    let size: Int
    let offset: Int
    let centralOffset: Int
    let centralLength: Int
}

/// Only noncanonical ZIP orders need a manifest. A stale or foreign
/// manifest must never hide a page or substitute a different archive entry.
struct ArchivePageOrder: Codable {
    static let file = "ReaderLabPageOrder.v1.json"
    let leaves:[String]
    static func decode(_ entry:ArchiveEntry,bytes:Data) throws -> ArchivePageOrder {
        guard entry.size<=8*1024*1024,
              let value=try? JSONDecoder().decode(Self.self,from:BookArchive.read(entry,from:bytes)),
              value.leaves.count<=100_000 else {throw ReaderFailure("包内页序表无法读取，未覆盖。")}
        return value
    }
}

struct BookPage {
    let entry: Int
    let name: String
    let key: PageKey
    var pdfPage: Int? = nil
    var number: Int { key.number + (pdfPage ?? 0) }
    var label: String {
        let titles = PageKey.titles
        return "\(titles[key.group]) · \(number)"
    }
}

struct DATPageTarget: Hashable {
    let type: Int
    let number: Int

    var token: String {
        let prefixes = PageKey.prefixes
        return (type == 1 && number >= 2 ? "封面" : prefixes[type - 1]) + String(number)
    }
}

struct BookChapter {
    let title: String
    let pageIndex: Int
    let level: Int
    let path: String?
    var unresolvedDAT: DATPageTarget? = nil
    var pdfOutlineIndex: Int? = nil
}

final class BookArchive {
    let url: URL
    let title: String
    let metadata: [String: String]
    let pages: [BookPage]
    let hasElectronicContents: Bool
    let chapters: [BookChapter]
    let contentsNotice: String?
    let hasUnreadableContents: Bool
    func checkOrderEntry(_ entry:ArchiveEntry) throws {
        _ = try ArchivePageOrder.decode(entry,bytes:bytes)
    }
    private let bytes: Data
    let isPDZ:Bool
    let entries: [ArchiveEntry]
    private(set) var loose: LooseBook?
    private(set) var archiveFolder = ""
    private(set) var sourceDigest = Data()
    private var archiveComment = Data()
    private let pdfDocuments = NSCache<NSNumber, PDFDocument>()
    private let pdfLock = NSLock()
    private static let maxEntryBytes = 128 * 1024 * 1024

    init(url: URL) throws {
        self.url = url.standardizedFileURL
        guard url.pathExtension.lowercased() != "epub" else{throw ReaderFailure("EPUB 请在章节阅读窗口打开。")}
        if LooseBook.accepts(url) {
            let source = try LooseBook(url: url)
            loose = source; bytes = Data(); entries = [];isPDZ=false
            pages = source.pages; title = source.title; metadata = source.metadata
            chapters = source.chapters; hasElectronicContents = source.hasContents; contentsNotice = source.notice; hasUnreadableContents = source.hasUnreadableContents
            return
        }
        let original = try Data(contentsOf: url, options: .mappedIfSafe)
        isPDZ=original.starts(with:Data("%pdg".utf8))
        let bytes:Data
        if isPDZ {
            guard original.count<=512*1024*1024 else{throw ReaderFailure("PDZ 文件超过 512 MB。")}
            var output:UnsafeMutablePointer<UInt8>?,length=0,error=[CChar](repeating:0,count:512)
            let code=original.withUnsafeBytes { raw in decodePDZ(raw.baseAddress!.assumingMemoryBound(to:UInt8.self),original.count,&output,&length,&error,error.count) }
            guard code==0,let output else{throw ReaderFailure(String(cString:error))}
            bytes=Data(bytesNoCopy:output,count:length,deallocator:.custom {pointer,_ in freePDZ(pointer)})
        } else {bytes=original}
        let entries = try Self.readDirectory(bytes)
        for at in stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1) {
            if try bytes.u32(at) == 0x06054b50, at + 22 + Int(try bytes.u16(at + 20)) == bytes.count {
                archiveComment = bytes.subdata(in: at + 22..<bytes.count); break
            }
        }
        let candidates = entries.enumerated().filter {
            $0.element.name.lowercased().hasSuffix(".pdg") &&
            !$0.element.name.split(separator: "/").contains("__MACOSX")
        }
        guard !candidates.isEmpty else { throw ReaderFailure("压缩包中没有 PDG 页面。") }
        guard candidates.count <= 100_000 else { throw ReaderFailure("页面数量超过实验版的限制。") }
        let folders = Set(candidates.map { ($0.element.name as NSString).deletingLastPathComponent })
        guard folders.count == 1 else { throw ReaderFailure("压缩包包含多个 PDG 文件夹，请先选择单本书籍。") }
        let folder = folders.first!
        archiveFolder = folder
        var basePages = candidates.map { BookPage(entry: $0.offset, name: ($0.element.name as NSString).lastPathComponent, key: pageKey($0.element.name)) }.sorted { $0.key < $1.key }
        guard Set(basePages.map { $0.name.lowercased() }).count == basePages.count else {
            throw ReaderFailure("书籍存在重复页面文件名。")
        }
        let orderName=(folder.isEmpty ? "":folder+"/")+ArchivePageOrder.file
        var staleOrder=false
        if let entry=entries.first(where:{$0.name==orderName}) {
            let byName=Dictionary(uniqueKeysWithValues:basePages.map{($0.name,$0)})
            if let custom=try? ArchivePageOrder.decode(entry,bytes:bytes),
               custom.leaves.count==basePages.count,Set(custom.leaves)==Set(byName.keys) {
                basePages=custom.leaves.compactMap{byName[$0]}
            } else {staleOrder=true}
        }
        var pages: [BookPage] = []
        for page in basePages {
            let entry = entries[page.entry]
            let head = try Self.prefix(entry, from: bytes)
            if head.starts(with: Data("%PDF-".utf8)) || (head.count >= 4 && head[0] == 0x48 && head[1] == 0x48 && head[2] != 1 && head[3] == 0x46) {
                let count = try autoreleasepool {
                    let decoded = try PageDecoder.decodedData(Self.read(entry, from: bytes))
                    guard let document = PDFDocument(data: decoded), !document.isLocked, document.pageCount > 0 else { throw ReaderFailure("无法读取文本 PDG 的 PDF 页面。") }
                    return document.pageCount
                }
                guard count <= 100_000 - pages.count else { throw ReaderFailure("书籍总页数超出限制。") }
                for i in 0..<count {
                    pages.append(BookPage(entry: page.entry, name: page.name, key: page.key, pdfPage: i))
                }
            } else { pages.append(page) }
            guard pages.count <= 100_000 else { throw ReaderFailure("书籍总页数超出限制。") }
        }
        var metadata: [String: String] = [:]
        if let info = entries.first(where: {
            ($0.name as NSString).lastPathComponent.lowercased() == "bookinfo.dat" &&
            ($0.name as NSString).deletingLastPathComponent == folder
        }) {
            guard info.size <= 2 * 1024 * 1024 else { throw ReaderFailure("书籍信息文件过大。") }
            let raw = try Self.read(info, from: bytes)
            if let text = Self.legacyText(raw) {
                for line in text.components(separatedBy: .newlines) {
                    let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    if pair.count == 2 { metadata[String(pair[0]).trimmingCharacters(in: .whitespacesAndNewlines)] = String(pair[1]).trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
        }
        let contentsEntry = entries.first {
            ($0.name as NSString).lastPathComponent.lowercased() == "bookcontents.dat" &&
            ($0.name as NSString).deletingLastPathComponent == folder
        }
        var chapters: [BookChapter] = [], notice: String?, unreadable = false
        if let contentsEntry {
            do {
                guard contentsEntry.size <= 2 * 1024 * 1024 else { throw ReaderFailure("电子目录文件过大。") }
                let parsed = try Self.parseContents(Self.read(contentsEntry, from: bytes), pages: pages)
                chapters = parsed.0
                notice = parsed.1
                unreadable = parsed.2
            } catch { notice = "电子目录未能读取：" + error.localizedDescription; unreadable = true }
        }
        self.chapters = chapters
        self.contentsNotice = staleOrder ? "包内自定页序与文件不符，已按页面类型显示。" : notice
        self.hasUnreadableContents = unreadable
        self.bytes = bytes
        sourceDigest = Data(SHA256.hash(data: original))
        self.entries = entries
        self.pages = pages
        self.metadata = metadata
        self.title = metadata["书名"].flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        self.hasElectronicContents = contentsEntry != nil
        pdfDocuments.countLimit = 4
    }

    func pageDescription(at index:Int,width:Int,height:Int) -> String {
        let data = try? (loose.map {try $0.originalPageData(at:index)} ?? Self.read(entries[pages[index].entry],from:bytes))
        var type=url.pathExtension.uppercased()
        if let data,data.starts(with:[0x48,0x48]),data.count>=16 {
            if data[2]==1,data.count>=56 {
                let mode=(0..<4).reduce(0){$0 | Int(data[7+$1]) << ($1*8)}
                type="PDG V1 · 预处理 \(mode)"
            } else {type="PDG V\(data[2]) · 编码 \(String(format:"%02X",data[15]))H"}
        }
        let role=(loose?.kind=="pdf" || pages[index].pdfPage != nil) ? "分析图像 ":""
        return "\(type) · \(role)\(width) × \(height) 像素"
    }
    func pageData(at index: Int) throws -> Data {
        guard pages.indices.contains(index) else { throw ReaderFailure("页码超出范围。") }
        if let loose { return try loose.pageData(at: index) }
        return try PageDecoder.decodedData(Self.read(entries[pages[index].entry], from: bytes))
    }

    private let vectorDocuments=NSCache<NSNumber,PDFDocument>()
    // A PDFPage refers weakly to its document. NSCache can evict a just
    // inserted segment at the count limit before the caller draws its first page.
    private var activeVectorDocument:PDFDocument?
    func vectorPage(at index:Int) throws -> PDFPage? {
        guard pages.indices.contains(index) else {return nil}
        if let loose {return try loose.vectorPage(at:index)}
        guard let number=pages[index].pdfPage else {return nil}
        pdfLock.lock();defer{pdfLock.unlock()}
        let key=NSNumber(value:pages[index].entry)
        let doc:PDFDocument
        vectorDocuments.countLimit=8
        if let cached=vectorDocuments.object(forKey:key) {doc=cached}
        else {guard let parsed=PDFDocument(data:try pageData(at:index)) else{return nil};vectorDocuments.setObject(parsed,forKey:key);doc=parsed}
        activeVectorDocument=doc
        return doc.page(at:number)
    }
    func pageImage(at index: Int, thumbnailLimit:Int? = nil) throws -> CGImage {
        guard pages.indices.contains(index) else { throw ReaderFailure("页码超出范围。") }
        if let loose { return try loose.pageImage(at: index, thumbnailLimit:thumbnailLimit) }
        let page = pages[index]
        if let pdfPage = page.pdfPage {
            pdfLock.lock(); defer { pdfLock.unlock() }
            let key = NSNumber(value: page.entry)
            let document: PDFDocument
            if let cached = pdfDocuments.object(forKey: key) { document = cached }
            else {
                guard let parsed = PDFDocument(data: try pageData(at: index)) else { throw ReaderFailure("PDF 无法读取。") }
                document = parsed; pdfDocuments.setObject(parsed, forKey: key)
            }
            return try PageDecoder.image(document, at: pdfPage, thumbnailLimit:thumbnailLimit)
        }
        return try PageDecoder.image(pageData(at: index), thumbnailLimit:thumbnailLimit)
    }

    /// Conversion reads the same decoded payload without applying reading appearance options.
    func exportData(at index: Int) throws -> Data? {
        guard pages.indices.contains(index) else {throw ReaderFailure("页码超出范围。")}
        if let loose { return loose.kind == "pdf" || ["djvu","djv"].contains(loose.kind) ? nil : try loose.pageData(at:index) }
        return try pageData(at:index)
    }
    func exportImage(at index: Int) throws -> CGImage {
        if let loose,["djvu","djv"].contains(loose.kind) { return try DjVuTools.render(url,page:index+1,fullResolution:true) }
        if loose?.kind=="pdf" || pages[index].pdfPage != nil {return try pageImage(at:index)}
        return try PageDecoder.image(pageData(at:index),pdfPage:exportImageIndex(index),applyOrientation:false)
    }
    func exportDPI(at index:Int)throws->Double? {
        if let loose,["djvu","djv"].contains(loose.kind) {return try DjVuTools.resolution(url,page:index+1)}
        return nil
    }
    var exportImageIndex: (Int)->Int { { [self] index in ["tif","tiff"].contains(loose?.kind ?? "") ? index : 0 } }
    var hasExportContentsOverride: Bool {loose?.storedMetadata["bookcontents.dat"] != nil}
    var exportNeedsPDFContext: Bool {url.pathExtension.lowercased() == "pdf" || pages.contains {$0.pdfPage != nil}}
    private static func prefix(_ entry: ArchiveEntry, from data: Data) throws -> Data {
        guard entry.flags & 1 == 0, entry.method == 0 || entry.method == 8 else { return Data() }
        guard entry.size <= maxEntryBytes, entry.packedSize <= maxEntryBytes,
              entry.offset <= data.count - 30, try data.u32(entry.offset) == 0x04034b50 else { throw ReaderFailure("ZIP 页面数据异常。") }
        let start = entry.offset + 30 + Int(try data.u16(entry.offset + 26)) + Int(try data.u16(entry.offset + 28))
        guard start <= data.count, entry.packedSize <= data.count - start else { throw ReaderFailure("ZIP 页面数据越界。") }
        let count = min(140, entry.size)
        if entry.method == 0 { return data.subdata(in: start..<start + min(count, entry.packedSize)) }
        guard count > 0, entry.packedSize > 0 else { return Data() }
        var output = Data(count: count)
        let actual = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                inflatePrefix(src.baseAddress!.advanced(by: start).assumingMemoryBound(to: UInt8.self), entry.packedSize, dst.baseAddress!.assumingMemoryBound(to: UInt8.self), count)
            }
        }
        guard actual >= 0 else { throw ReaderFailure("ZIP 页面头部解压失败。") }
        output.count = actual
        return output
    }

    static func legacyText(_ bytes: Data) -> String? {
        if let text = String(data: bytes, encoding: .utf8) { return text }
        let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: bytes, encoding: String.Encoding(rawValue: encoding))
    }

    // DAT titles sometimes contain ASCII bars. Read the four structural
    // columns from the right, preserving the original tail for page remaps.
    static func directoryFields(_ line:String,editable:Bool=false)->[String] {
        let fields=line.components(separatedBy:"|")
        guard fields.count>5,let end=fields.lastIndex(where:{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}),end>4 else {return fields}
        let path=fields[end-3].trimmingCharacters(in:.whitespaces)
        guard !path.isEmpty,path.count<=128,path.utf8.allSatisfy({(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)}),
              fields[(end-2)...end].allSatisfy({Int($0.trimmingCharacters(in:.whitespacesAndNewlines)) != nil}) else {return fields}
        return [fields.prefix(end-3).joined(separator:editable ? "｜":"|")]+Array(fields[(end-3)...])
    }

    static func parseContents(_ raw: Data, pages: [BookPage], retainUnmatched: Bool = true) throws -> ([BookChapter], String?, Bool) {
        let text = try contentsText(raw, pages: pages)
        var pageIndices: [DATPageTarget: [Int]] = [:]
        for (index, page) in pages.enumerated() {
            let target = DATPageTarget(type: page.key.group + 1, number: page.number)
            pageIndices[target, default: []].append(index)
        }
        var result: [BookChapter] = [], ignored = 0, unresolved = 0
        for line in text.components(separatedBy: .newlines) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let fields = Self.directoryFields(line,editable:true)
            guard fields.count >= 5,
                  let number = Int(fields[2].trimmingCharacters(in: .whitespaces)),
                  let type = Int(fields[4].trimmingCharacters(in: .whitespaces)),
                  ((1...PageKey.prefixes.count).contains(type) && number >= 0) || (type == 0 && number == 0) else {
                ignored += 1
                continue
            }
            let title = fields[0].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { ignored += 1; continue }
            let target = DATPageTarget(type: type, number: number)
            let matches = pageIndices[target] ?? []
            let missing = type > 0 && matches.count != 1
            if missing && !retainUnmatched { ignored += 1; continue }
            if missing { unresolved += 1 }
            let path = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let hierarchical = (2...128).contains(path.count) && path.count % 2 == 0 && path.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }
            result.append(BookChapter(title: title, pageIndex: missing ? -1 : matches.first ?? -1,
                                      level: hierarchical ? path.count / 2 - 1 : 0,
                                      path: hierarchical ? path.lowercased() : nil,
                                      unresolvedDAT: missing ? target : nil))
        }
        var notices: [String] = []
        if unresolved > 0 { notices.append("有 \(unresolved) 条旧目录暂未定位，保留原页号。") }
        if ignored > 0 { notices.append("有 \(ignored) 条目录记录无法解析，原目录暂不可覆盖。") }
        return (result, notices.isEmpty ? nil : notices.joined(separator: " "), ignored > 0)
    }

    // Certain PdgCntEditor archives assign 8 to att instead of the Reader Lab
    // back-cover code. Resolve the entire set together, never guess per row.
    static func appendixContents(_ raw: Data, text: String, pages: [BookPage]) -> String? {
        guard raw.count > 40, raw.starts(with: Data("SSCNTS".utf8)),
              raw[12..<32].elementsEqual("Made by PdgCntEditor".utf8),
              !pages.contains(where: { $0.key.group == 7 }) else { return nil }
        var counts = [Int:Int]()
        for page in pages where page.key.group == 6 { counts[page.number, default: 0] += 1 }
        guard !counts.isEmpty else { return nil }
        var rows = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var changed = false
        for i in rows.indices where !rows[i].trimmingCharacters(in: .whitespaces).isEmpty {
            var fields = Self.directoryFields(rows[i])
            guard fields.count >= 5, let type = Int(fields[4].trimmingCharacters(in: .whitespaces)),
                  let number = Int(fields[2].trimmingCharacters(in: .whitespaces)) else { return nil }
            guard type == 8 else { continue }
            guard number > 0, counts[number] == 1 else { return nil }
            fields[4] = "7"
            rows[i] = fields.joined(separator: "|")
            changed = true
        }
        return changed ? rows.joined(separator: "\n") : nil
    }

    static func contentsText(_ raw: Data, pages: [BookPage] = []) throws -> String {
        var textData = raw
        if raw.starts(with: Data("SSCNTS".utf8)) {
            guard raw.count > 40 else { throw ReaderFailure("电子目录压缩头被截断。") }
            let packed = raw.subdata(in: 40..<raw.count)
            let isPdgCntEditor = raw[12..<32].elementsEqual("Made by PdgCntEditor".utf8)
            var output = Data(count: 2 * 1024 * 1024)
            let capacity = output.count
            let size = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                packed.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    let source = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    let destination = dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    let standardLength = inflateZlib(source, packed.count, destination, capacity)
                    guard standardLength < 0, isPdgCntEditor else { return standardLength }
                    return inflateContentsWithoutAdler(source, packed.count, destination, capacity)
                }
            }
            guard size >= 0, size <= capacity else { throw ReaderFailure("电子目录解压失败或超过 2 MB。") }
            output.count = size
            textData = output
        }
        guard let text = legacyText(textData) else { throw ReaderFailure("无法识别电子目录文字编码。") }
        return appendixContents(raw, text: text, pages: pages) ?? text
    }

    static func readDirectory(_ data: Data) throws -> [ArchiveEntry] {
        guard data.count >= 22 else { throw ReaderFailure("文件过短，不是完整的 ZIP / UVZ。") }
        var eocd: Int?
        for at in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if try data.u32(at) == 0x06054b50,
               at + 22 + Int(try data.u16(at + 20)) == data.count { eocd = at; break }
        }
        guard let end = eocd else { throw ReaderFailure("找不到 ZIP 中央目录。") }
        guard try data.u16(end + 4) == 0, try data.u16(end + 6) == 0,
              try data.u16(end + 8) == data.u16(end + 10) else { throw ReaderFailure("实验版暂不支持分卷压缩包。") }
        let count = Int(try data.u16(end + 10))
        let size = Int(try data.u32(end + 12)), start = Int(try data.u32(end + 16))
        guard count != 0xffff, size != 0xffffffff, start != 0xffffffff else { throw ReaderFailure("实验版暂不支持 ZIP64。") }
        guard start <= end, size <= end - start else { throw ReaderFailure("ZIP 中央目录范围异常。") }
        var result: [ArchiveEntry] = [], at = start
        for _ in 0..<count {
            guard at + 46 <= start + size, try data.u32(at) == 0x02014b50 else { throw ReaderFailure("ZIP 目录条目损坏。") }
            let flags = try data.u16(at + 8), method = try data.u16(at + 10)
            let packed = Int(try data.u32(at + 20)), length = Int(try data.u32(at + 24))
            let nameLength = Int(try data.u16(at + 28)), extra = Int(try data.u16(at + 30)), comment = Int(try data.u16(at + 32))
            guard try data.u16(at + 34) == 0 else { throw ReaderFailure("实验版暂不支持分卷条目。") }
            let next = at + 46 + nameLength + extra + comment
            guard next <= start + size else { throw ReaderFailure("ZIP 条目超出目录范围。") }
            let rawName = data.subdata(in: at + 46 ..< at + 46 + nameLength)
            let name: String?
            if flags & 0x800 != 0 { name = String(data: rawName, encoding: .utf8) }
            else { name = legacyText(rawName) }
            guard let name else { throw ReaderFailure("无法识别 ZIP 文件名编码。") }
            let localOffset = Int(try data.u32(at + 42))
            guard packed != 0xffffffff, length != 0xffffffff, localOffset != 0xffffffff else { throw ReaderFailure("实验版暂不支持 ZIP64 条目。") }
            result.append(ArchiveEntry(name: name, rawName: rawName, flags: flags, method: method, crc: try data.u32(at + 16), packedSize: packed, size: length, offset: localOffset, centralOffset: at, centralLength: next - at))
            at = next
        }
        guard at == start + size else { throw ReaderFailure("ZIP 目录含有未识别数据。") }
        return result
    }

    static func read(_ entry: ArchiveEntry, from data: Data) throws -> Data {
        guard entry.flags & 1 == 0 else { throw ReaderFailure("实验版暂不支持带密码的压缩包。") }
        guard entry.method == 0 || entry.method == 8 else { throw ReaderFailure("不支持的 ZIP 压缩方式：\(entry.method)。") }
        guard entry.size <= maxEntryBytes, entry.packedSize <= maxEntryBytes else { throw ReaderFailure("单个页面超出 128 MB 限制。") }
        let at = entry.offset
        guard at <= data.count - 30, try data.u32(at) == 0x04034b50,
              try data.u16(at + 6) == entry.flags, try data.u16(at + 8) == entry.method else { throw ReaderFailure("ZIP 页面头部与目录不一致。") }
        let nameLength = Int(try data.u16(at + 26)), extra = Int(try data.u16(at + 28))
        let start = at + 30 + nameLength + extra
        guard start <= data.count, entry.packedSize <= data.count - start else { throw ReaderFailure("ZIP 页面数据越界。") }
        guard data.subdata(in: at + 30 ..< at + 30 + nameLength) == entry.rawName else { throw ReaderFailure("ZIP 页面文件名不一致。") }
        let packed = data.subdata(in: start ..< start + entry.packedSize)
        let output: Data
        if entry.method == 0 {
            guard packed.count == entry.size else { throw ReaderFailure("ZIP 页面长度不一致。") }
            output = packed
        } else if entry.size == 0 {
            output = Data()
        } else {
            var unpacked = Data(count: entry.size)
            let result = unpacked.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
                packed.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int32 in
                    guard let src = source.baseAddress, let dst = destination.baseAddress else { return -1 }
                    return inflateRaw(src.assumingMemoryBound(to: UInt8.self), packed.count, dst.assumingMemoryBound(to: UInt8.self), entry.size)
                }
            }
            guard result == 0 else { throw ReaderFailure("ZIP 页面解压失败或长度不符。") }
            output = unpacked
        }
        let crc: UInt32 = output.isEmpty ? 0 : output.withUnsafeBytes { crc32Bytes($0.baseAddress!.assumingMemoryBound(to: UInt8.self), output.count) }
        guard crc == entry.crc else { throw ReaderFailure("页面 CRC 校验失败，文件可能损坏。") }
        return output
    }
}

private extension Data {
    func u16(_ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { throw ReaderFailure("文件数据被截断。") }
        return UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }
    func u32(_ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { throw ReaderFailure("文件数据被截断。") }
        return UInt32(self[offset]) | UInt32(self[offset + 1]) << 8 | UInt32(self[offset + 2]) << 16 | UInt32(self[offset + 3]) << 24
    }
}

struct BookEditDraft: Codable {
    struct Chapter: Codable, Equatable { var title: String; var page: Int; var level: Int; var unresolvedTarget: String? = nil; var pdfOutlineIndex: Int? = nil }
    var chapters: [Chapter]
    var metadata: [String: String]
    init(book: BookArchive) {
        chapters = book.chapters.map { Chapter(title: $0.title, page: $0.pageIndex + 1, level: $0.level, unresolvedTarget: $0.unresolvedDAT?.token, pdfOutlineIndex: $0.pdfOutlineIndex) }
        metadata = book.metadata
    }
    func validated(for book: BookArchive, inferPDFIdentities: Bool = true) throws -> [BookChapter] {
        guard chapters.count <= 50_000 else { throw ReaderFailure("目录项不能超过 50000 条。") }
        var previous = -1, counters = [Int](repeating: 0, count: 33)
        let original = BookEditDraft(book: book).chapters
        let rows = inferPDFIdentities ? Self.inheritingPDFIdentities(chapters, from: original) : chapters
        var retained = book.chapters.compactMap(\.unresolvedDAT).reduce(into: [String: [DATPageTarget]]()) { $0[$1.token, default: []].append($1) }
        var usedPDFIdentities = Set<Int>()
        return try rows.map { row in
            var unresolvedDAT: DATPageTarget?
            if let token = row.unresolvedTarget {
                guard row.page == 0, book.usesPDGNumbering, retained[token]?.isEmpty == false else {
                    throw ReaderFailure("新增或修改的页号未匹配：" + token + "，请核对后保存。")
                }
                unresolvedDAT = retained[token]?.removeLast()
            }
            var outlineIndex: Int?
            if let identity = row.pdfOutlineIndex, original.indices.contains(identity),
               original[identity].pdfOutlineIndex == identity, original[identity].page == row.page {
                guard usedPDFIdentities.insert(identity).inserted else { throw ReaderFailure("PDF 目录项标识重复，请重新打开目录。") }
                outlineIndex = identity
            }
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !title.contains("|"), !title.contains("\n"), !title.contains("\r"), title.count <= 1000 else { throw ReaderFailure("目录名称不能为空，也不能包含竖线或换行。") }
            guard (0...book.pages.count).contains(row.page), row.level >= 0, row.level <= 32, row.level <= previous + 1 else { throw ReaderFailure("目录页码须在文档范围内；首项层级为 1，相邻项最多加深一级。") }
            counters[row.level] += 1
            if !book.storesNativeInformation && counters[row.level] >= 36 * 36 {
                throw ReaderFailure("同一层级的兄弟目录不能超过 1295 项。")
            }
            if row.level < 32 { for i in row.level+1...32 { counters[i] = 0 } }
            previous = row.level
            let path: String? = !book.storesNativeInformation
                ? counters.prefix(row.level + 1).map { value in (value < 36 ? "0" : "") + String(value, radix: 36) }.joined()
                : nil
            return BookChapter(title: title, pageIndex: row.page - 1, level: row.level, path: path, unresolvedDAT: unresolvedDAT, pdfOutlineIndex: outlineIndex)
        }
    }
    private struct OutlineKey: Hashable {
        let title: String
        let page: Int

        init(_ chapter: Chapter) {
            title = chapter.title.trimmingCharacters(in: .whitespaces)
            page = chapter.page
        }
    }

    // Text carries page and level, but not PDF coordinates. Match existing
    // targets where there is a correspondence; leave unmatched rows with a
    // whole-page target rather than forbidding changes to a page's outline.
    static func inheritingPDFIdentities(_ edited: [Chapter], from original: [Chapter]) -> [Chapter] {
        var used = Set(edited.compactMap(\.pdfOutlineIndex))
        let existing = original.filter { item in item.pdfOutlineIndex.map { !used.contains($0) } ?? false }
        guard !existing.isEmpty else { return edited }
        var rows = edited
        let oldByKey = Dictionary(grouping: existing, by: OutlineKey.init)
        let anonymous = edited.indices.filter { edited[$0].pdfOutlineIndex == nil && edited[$0].unresolvedTarget == nil }
        let newByKey = Dictionary(grouping: anonymous) { OutlineKey(edited[$0]) }
        func attach(_ indices: [Int], to old: [Chapter]) {
            for (index, item) in zip(indices, old) {
                guard let id = item.pdfOutlineIndex else { continue }
                rows[index].pdfOutlineIndex = id
                used.insert(id)
            }
        }
        for (key, indices) in newByKey {
            guard let old = oldByKey[key] else { continue }
            if old.count == indices.count {
                attach(indices, to: old)
            } else {
                // An added child can share both the parent's title and page.
                // Use the existing level to distinguish unique exact matches.
                let oldByLevel = Dictionary(grouping: old, by: \.level)
                let newByLevel = Dictionary(grouping: indices) { edited[$0].level }
                for (level, matches) in newByLevel where matches.count == 1 {
                    if let originals = oldByLevel[level], originals.count == 1 { attach(matches, to: originals) }
                }
            }
        }
        let remaining = existing.filter { !used.contains($0.pdfOutlineIndex!) }
        let oldByPage = Dictionary(grouping: remaining, by: \.page)
        let newByPage = Dictionary(grouping: anonymous.filter { rows[$0].pdfOutlineIndex == nil }) { rows[$0].page }
        for (page, indices) in newByPage {
            guard let old = oldByPage[page], old.count == indices.count else { continue }
            attach(indices, to: old)
        }
        return rows
    }
    func encodedInfo() throws -> Data {
        for (key, value) in metadata {
            guard !key.trimmingCharacters(in: .whitespaces).isEmpty, !key.contains("="), !key.contains("\n"), !key.contains("\r"), !value.contains("\n"), !value.contains("\r") else { throw ReaderFailure("书籍信息每项一行，字段名不能包含等号。") }
        }
        let data = Data(metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)\r\n" }.joined().utf8)
        guard data.count <= 2 * 1024 * 1024 else { throw ReaderFailure("书籍信息超过 2 MB。") }
        return data
    }
}

extension BookArchive {
    var editingLocation: String {
        if storesNativeInformation {return "文档内的目录书签和图书信息"}
        if let loose { return loose.metadataDirectory.path + "/Bookcontents.dat、BookInfo.dat" }
        return "压缩包内的 " + (archiveFolder.isEmpty ? "" : archiveFolder + "/") + "Bookcontents.dat、BookInfo.dat"
    }
    var isZip: Bool { loose == nil }
    var usesPDGNumbering: Bool { loose?.typedPages == true || loose == nil || loose?.kind == "folder" || loose?.kind == "pdg" }
    var indexedBodyPageCount: Int? {
        guard usesPDGNumbering else { return nil }
        let count = pages.lazy.filter { $0.key.group == 5 }.count
        return count > 0 ? count : nil
    }
    /// Saves both DAT files as one ZIP replacement, retaining compressed page bytes unchanged.
    @discardableResult func saveEdits(_ draft: BookEditDraft, backup: Bool = false, preserveDates: Bool = true, writeContents: Bool = true, writeInfo: Bool = true, inferPDFIdentities: Bool = true) throws -> [URL] {
        guard !isPDZ else{throw ReaderFailure("PDZ 以只读方式打开，可在转换工作台另存为 PDF。")}
        guard !writeContents || !hasUnreadableContents else {
            throw ReaderFailure("原目录含无法解析的记录，保存会丢失这些内容。请先修复原目录。")
        }
        if storesNativeInformation,let loose {
            if !writeContents && !writeInfo {return []}
            let chapters=writeContents ? try draft.validated(for:self, inferPDFIdentities: inferPDFIdentities) : nil
            if writeInfo {_ = try draft.encodedInfo()}
            return try saveNativeInformation(writeInfo ? draft.metadata : metadata,to:url,source:loose,backup:backup,preserveDates:preserveDates,contents:chapters).backups
        }
        let sourceDates = try FileDateRecord(url)
        let chapters = writeContents ? try draft.validated(for: self) : []
        let info = writeInfo ? try draft.encodedInfo() : Data()
        let pageTargets = Dictionary(grouping: pages.indices) { index in
            DATPageTarget(type: pages[index].key.group + 1, number: pages[index].number)
        }
        var lines: [String] = []
        for chapter in chapters {
            if let target = chapter.unresolvedDAT {
                lines.append("\(chapter.title)|\(chapter.path!)|\(target.number)|0|\(target.type)\r\n")
                continue
            }
            if chapter.pageIndex < 0 { lines.append("\(chapter.title)|\(chapter.path!)|0|0|0\r\n"); continue }
            let page = pages[chapter.pageIndex]
            let target = DATPageTarget(type: page.key.group + 1, number: page.number)
            guard target.type <= PageKey.prefixes.count, pageTargets[target] == [chapter.pageIndex] else {
                throw ReaderFailure("该页无法唯一表示为 DAT 页码，请选择具有唯一页号的页面。")
            }
            lines.append("\(chapter.title)|\(chapter.path!)|\(page.number)|0|\(page.key.group + 1)\r\n")
        }
        let contents = Data(lines.joined().utf8)
        guard contents.count <= 2 * 1024 * 1024 else { throw ReaderFailure("目录文件超过 2 MB。") }
        if let loose {
            let folder = loose.metadataDirectory
            for name in ["bookcontents.dat", "bookinfo.dat"] {
                let current = try LooseBook.find(name, in: folder).map { try LooseBook.smallData($0) }
                guard current == loose.storedMetadata[name] else { throw ReaderFailure("DAT 文件已被其他程序修改，请重新打开再编辑。") }
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let allTargets = [try LooseBook.find("bookcontents.dat", in: folder) ?? folder.appendingPathComponent("Bookcontents.dat"),
                              try LooseBook.find("bookinfo.dat", in: folder) ?? folder.appendingPathComponent("BookInfo.dat")]
            let changes = zip(allTargets, [contents, info]).enumerated().filter { $0.offset == 0 ? writeContents : writeInfo }.map(\.element)
            let targets = changes.map(\.0)
            let dates = try Dictionary(uniqueKeysWithValues: targets.filter { FileManager.default.fileExists(atPath: $0.path) }.map { ($0, try FileDateRecord($0)) })
            var backups: [URL] = [], originals: [URL: Data] = [:], written: [URL] = []
            for target in targets where FileManager.default.fileExists(atPath: target.path) {
                originals[target] = try Data(contentsOf: target)
                if backup { let copy = Self.backupURL(target); try FileManager.default.copyItem(at: target, to: copy); backups.append(copy) }
            }
            do {
                for (target, value) in changes {
                    try value.write(to: target, options: .atomic); written.append(target)
                    if preserveDates { try dates[target]?.restore(to: target) }
                }
                if preserveDates { try sourceDates.restore(to: url) }
            } catch {
                for target in written { if let old = originals[target] { try? old.write(to: target, options: .atomic) } else { try? FileManager.default.removeItem(at: target) } }
                throw error
            }
            return backups
        }
        guard Data(SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))) == sourceDigest else { throw ReaderFailure("压缩包已被其他程序修改，请重新打开再编辑。") }
        let prefix = archiveFolder.isEmpty ? "" : archiveFolder + "/"
        let changes = zip([prefix + "Bookcontents.dat", prefix + "BookInfo.dat"], [contents, info]).enumerated().filter { $0.offset == 0 ? writeContents : writeInfo }.map(\.element)
        let output = try rewrittenArchive(replacements:Dictionary(uniqueKeysWithValues:changes))
        var backups: [URL] = []
        if backup { let copy = Self.backupURL(url); try FileManager.default.copyItem(at: url, to: copy); backups.append(copy) }
        try output.write(to: url, options: .atomic)
        if preserveDates { try sourceDates.restore(to: url) }
        return backups
    }
    private static func zipTimestamp(_ date: Date) -> (dos: Data, extra: Data) {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 1980
        var dos = Data()
        if year < 1980 {
            dos.put16(0); dos.put16(0x0021) // 1980-01-01
        } else if year > 2107 {
            dos.put16(0xbf7d); dos.put16(0xff9f) // 2107-12-31 23:59:58
        } else {
            let hour = parts.hour ?? 0, minute = parts.minute ?? 0, second = parts.second ?? 0
            let month = parts.month ?? 1, day = parts.day ?? 1
            dos.put16(UInt16((hour << 11) | (minute << 5) | (second / 2)))
            dos.put16(UInt16(((year - 1980) << 9) | (month << 5) | day))
        }
        // The extended timestamp stores the same modification time in UTC
        // with one-second resolution. Older readers can use the DOS fields.
        var extra = Data()
        if let seconds = Int32(exactly: date.timeIntervalSince1970.rounded(.down)) {
            extra.put16(0x5455); extra.put16(5); extra.append(1)
            extra.put32(UInt32(bitPattern: seconds))
        }
        return (dos, extra)
    }

    func rewrittenArchive(replacements: [String:Data], removed:Set<String> = [], inserted:[String:Data] = [:], renames: [String:String] = [:], files: [String:URL] = [:], stream: FileHandle? = nil, checkpoint: () throws -> Void = {}) throws -> Data {
        var names = Array(replacements.keys) + Array(files.keys)
        let replaced = Set(names.map { $0.lowercased() }).union(removed.map{$0.lowercased()})
        names += inserted.keys.sorted()
        let timestamp = Self.zipTimestamp(Date())
        let extraLength = UInt16(timestamp.extra.count)
        var output = Data(), central = Data(), count = 0, position = 0
        func emit(_ data: Data) throws {
            guard data.count <= Int(UInt32.max) - position else { throw ReaderFailure("编辑后需要 ZIP64，暂不能保存。") }
            if let stream { try stream.write(contentsOf: data) } else { output.append(data) }
            position += data.count
        }
        func append(_ name: String, method: UInt16, packed: Data, size: Int, crc: UInt32) throws {
            let utf8 = Data(name.utf8)
            guard utf8.count < 65536, packed.count <= Int(UInt32.max), size <= Int(UInt32.max), position < Int(UInt32.max) else { throw ReaderFailure("编辑后需要 ZIP64，暂不能保存。") }
            let offset = UInt32(position)
            var local = Data()
            local.put32(0x04034b50); local.put16(20); local.put16(0x0800); local.put16(method)
            local.append(timestamp.dos); local.put32(crc); local.put32(UInt32(packed.count)); local.put32(UInt32(size))
            local.put16(UInt16(utf8.count)); local.put16(extraLength); local.append(utf8); local.append(timestamp.extra)
            try emit(local); try emit(packed)
            central.put32(0x02014b50); central.put16(20); central.put16(20); central.put16(0x0800); central.put16(method)
            central.append(timestamp.dos); central.put32(crc); central.put32(UInt32(packed.count)); central.put32(UInt32(size))
            central.put16(UInt16(utf8.count)); central.put16(extraLength); central.put16(0); central.put16(0); central.put16(0)
            central.put32(name.hasSuffix("/") ? 16 : 0); central.put32(offset); central.append(utf8); central.append(timestamp.extra)
            count += 1
        }
        for entry in entries where !replaced.contains(entry.name.lowercased()) {
            try checkpoint()
            try autoreleasepool { _ = try Self.read(entry, from: bytes) } // Verify every original member before creating a replacement.
            let start = entry.offset + 30 + Int(try bytes.u16(entry.offset + 26)) + Int(try bytes.u16(entry.offset + 28))
            var end = start + entry.packedSize
            if entry.flags & 8 != 0 {
                let signature = try bytes.u32(end) == 0x08074b50
                let descriptor = end + (signature ? 4 : 0)
                guard try bytes.u32(descriptor) == entry.crc, try bytes.u32(descriptor + 4) == UInt32(entry.packedSize), try bytes.u32(descriptor + 8) == UInt32(entry.size) else { throw ReaderFailure("ZIP 数据描述符异常，未保存修改。") }
                end = descriptor + 12
            }
            guard end <= bytes.count, position < Int(UInt32.max) else { throw ReaderFailure("ZIP 条目范围或大小异常。") }
            var record = bytes.subdata(in: entry.centralOffset..<entry.centralOffset + entry.centralLength)
            let offset = UInt32(position)
            for i in 0..<4 { record[42 + i] = UInt8(truncatingIfNeeded: offset >> (i * 8)) }
            if let renamed = renames[entry.name], renamed != entry.name {
                let name = Data(renamed.utf8)
                guard name.count < 65536 else { throw ReaderFailure("页面文件名过长。") }
                func cleanExtra(_ extra: Data) throws -> Data {
                    var result = Data(), at = 0
                    while at < extra.count {
                        guard at + 4 <= extra.count else { throw ReaderFailure("ZIP 扩展字段被截断。") }
                        let kind = try extra.u16(at), size = Int(try extra.u16(at+2))
                        guard size <= extra.count - at - 4 else { throw ReaderFailure("ZIP 扩展字段被截断。") }
                        if kind != 0x7075 { result.append(extra.subdata(in: at..<at+4+size)) }
                        at += 4 + size
                    }
                    return result
                }
                let localName = Int(try bytes.u16(entry.offset+26)), localExtra = Int(try bytes.u16(entry.offset+28))
                let extra = try cleanExtra(bytes.subdata(in: entry.offset+30+localName..<entry.offset+30+localName+localExtra))
                var header = bytes.subdata(in: entry.offset..<entry.offset+30)
                func set16(_ data: inout Data, _ at: Int, _ value: UInt16) { data[at] = UInt8(truncatingIfNeeded:value); data[at+1] = UInt8(truncatingIfNeeded:value >> 8) }
                set16(&header,6,entry.flags | 0x0800); set16(&header,26,UInt16(name.count)); set16(&header,28,UInt16(extra.count))
                try emit(header); try emit(name); try emit(extra); try emit(bytes.subdata(in:start..<end))
                let oldName = Int(try record.u16(28)), oldExtra = Int(try record.u16(30)), oldComment = Int(try record.u16(32))
                let centralExtra = try cleanExtra(record.subdata(in:46+oldName..<46+oldName+oldExtra))
                let comment = record.subdata(in:46+oldName+oldExtra..<46+oldName+oldExtra+oldComment)
                record = record.subdata(in:0..<46)
                set16(&record,8,entry.flags | 0x0800); set16(&record,28,UInt16(name.count)); set16(&record,30,UInt16(centralExtra.count))
                record.append(name); record.append(centralExtra); record.append(comment); central.append(record)
            } else { try emit(bytes.subdata(in: entry.offset..<end)); central.append(record) }
            count += 1
        }
        for name in names {
            try checkpoint()
            try autoreleasepool {
                let data = try inserted[name] ?? replacements[name] ?? Data(contentsOf: files[name]!, options: .mappedIfSafe)
                guard data.count <= Self.maxEntryBytes else { throw ReaderFailure("编辑后的单个 PDG 分段超过 128 MB。") }
                let crc: UInt32 = data.isEmpty ? 0 : data.withUnsafeBytes { crc32Bytes($0.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count) }
                try append(name, method: 0, packed: data, size: data.count, crc: crc)
            }
        }
        guard count < 65535, position < Int(UInt32.max), central.count < Int(UInt32.max) else { throw ReaderFailure("编辑后需要 ZIP64，暂不能保存。") }
        let offset = position
        try emit(central)
        var end = Data()
        end.put32(0x06054b50); end.put16(0); end.put16(0); end.put16(UInt16(count)); end.put16(UInt16(count)); end.put32(UInt32(central.count)); end.put32(UInt32(offset)); end.put16(UInt16(archiveComment.count)); end.append(archiveComment)
        try emit(end)
        return output
    }

    func writeAdjustedArchive(_ replacements: [Int:URL], to target: URL, checkpoint: () throws -> Void) throws {
        guard loose == nil, !isPDZ, !replacements.isEmpty, replacements.keys.allSatisfy(entries.indices.contains) else {
            throw ReaderFailure("无法为这种归档写入调整后的页面。")
        }
        let files = Dictionary(uniqueKeysWithValues: replacements.map { (entries[$0.key].name, $0.value) })
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw ReaderFailure("无法创建图书副本。") }
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        _ = try rewrittenArchive(replacements: [:], files: files, stream: handle, checkpoint: checkpoint)
        try handle.synchronize()
    }
    static func backupURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.path + ".backup-" + UUID().uuidString.prefix(8))
    }
    func renameDestination(stem: String) throws -> URL {
        guard canRename else { throw ReaderFailure("文件夹请在访达中重命名；此处可保存书籍信息。") }
        let name = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else { throw ReaderFailure("文件名不能为空，也不能包含斜线或冒号。") }
        guard (name + "." + url.pathExtension).utf16.count <= 255 else { throw ReaderFailure("文件名过长，请精简书名或减少组合字段。") }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name + "." + url.pathExtension)
        guard destination != url else { return url }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw ReaderFailure("目标文件已存在，请使用其他名称。") }
        if loose != nil {
            let sidecar = URL(fileURLWithPath: destination.path + ".uvzmeta")
            guard !FileManager.default.fileExists(atPath: sidecar.path) else { throw ReaderFailure("目标名称的书籍信息文件夹已存在，请使用其他名称。") }
        }
        return destination
    }
    var canRename: Bool { loose?.kind != "folder" }
    func renamedURL(stem: String, preserveDates: Bool = true) throws -> URL {
        let destination = try renameDestination(stem: stem)
        if destination != url {
            let fm = FileManager.default, dates = try FileDateRecord(url)
            let oldSidecar = URL(fileURLWithPath: url.path + ".uvzmeta"), newSidecar = URL(fileURLWithPath: destination.path + ".uvzmeta")
            var movedSidecar = false
            try fm.moveItem(at: url, to: destination)
            do {
                if loose != nil, fm.fileExists(atPath: oldSidecar.path) { try fm.moveItem(at: oldSidecar, to: newSidecar); movedSidecar = true }
                if preserveDates { try dates.restore(to: destination) }
                else { try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path) }
            } catch {
                if movedSidecar { try? fm.moveItem(at: newSidecar, to: oldSidecar) }
                try? fm.moveItem(at: destination, to: url)
                throw error
            }
        }
        return destination
    }
    private func saveNativeInformation(_ metadata: [String:String],to destination: URL,source: LooseBook,backup: Bool,preserveDates: Bool,contents: [BookChapter]? = nil) throws -> (url:URL,backups:[URL]) {
        let fm = FileManager.default, dates = try FileDateRecord(url)
        func unchanged() throws {
            guard Data(SHA256.hash(data:try Data(contentsOf:url,options:.mappedIfSafe))) == source.nativeDigest else { throw ReaderFailure("文档已被其他程序修改，请重新打开再保存。") }
            for name in ["bookcontents.dat","bookinfo.dat"] {
                guard try LooseBook.find(name,in:source.metadataDirectory).map(LooseBook.smallData) == source.storedMetadata[name] else {throw ReaderFailure("目录或图书信息已被其他程序修改，请重新打开。")}
            }
        }
        try unchanged()
        let migratedContents=contents ?? (source.storedMetadata["bookcontents.dat"] != nil && contentsNotice == nil ? chapters : nil)
        let stage = url.deletingLastPathComponent().appendingPathComponent(".uvz-info-"+UUID().uuidString+"."+url.pathExtension)
        defer { try? fm.removeItem(at:stage) }
        try NativeDocumentMetadata.write(metadata,from:url,to:stage,contents:migratedContents)
        let permissions = try fm.attributesOfItem(atPath:url.path)[.posixPermissions]
        if let permissions { try fm.setAttributes([.posixPermissions:permissions],ofItemAtPath:stage.path) }
        if preserveDates { try dates.restore(to:stage) }
        try unchanged()
        var backups:[URL]=[]
        if backup {let copy=Self.backupURL(url);try fm.copyItem(at:url,to:copy);backups.append(copy)}
        let oldFolder = source.metadataDirectory,newFolder = URL(fileURLWithPath:destination.path+".uvzmeta",isDirectory:true)
        let oldInfo = try LooseBook.find("bookinfo.dat",in:oldFolder)
        let oldContents=migratedContents == nil ? nil : try LooseBook.find("bookcontents.dat",in:oldFolder)
        let retired=[oldInfo,oldContents].compactMap {$0}
        if backup { for file in retired {let copy=Self.backupURL(file);try fm.copyItem(at:file,to:copy);backups.append(copy)} }
        let remaining = (try? fm.contentsOfDirectory(at:oldFolder,includingPropertiesForKeys:nil))?.filter {!retired.contains($0) && $0.lastPathComponent != ".DS_Store"} ?? []
        var movedFolder = false
        if destination != url,!remaining.isEmpty,fm.fileExists(atPath:oldFolder.path) {
            try fm.moveItem(at:oldFolder,to:newFolder); movedFolder = true
        }
        do {
            if destination == url {
                guard Darwin.rename(stage.path,url.path) == 0 else { throw ReaderFailure("无法替换文档："+String(cString:strerror(errno))) }
            } else {
                try fm.moveItem(at:stage,to:destination)
                do { try fm.removeItem(at:url) } catch { try? fm.removeItem(at:destination); throw error }
            }
        } catch { if movedFolder { try? fm.moveItem(at:newFolder,to:oldFolder) }; throw error }
        // Only retire DAT files whose contents were embedded and verified above.
        for file in retired {try? fm.removeItem(at:movedFolder ? newFolder.appendingPathComponent(file.lastPathComponent) : file)}
        if remaining.isEmpty,fm.fileExists(atPath:oldFolder.path) { try? fm.removeItem(at:oldFolder) }
        return (destination,backups.map {movedFolder && $0.deletingLastPathComponent() == oldFolder ? newFolder.appendingPathComponent($0.lastPathComponent) : $0})
    }
    /// Preflight both names, move companion metadata together, then save metadata only.
    func updateInformation(stem: String, metadata: [String: String]?, backup: Bool = false, preserveDates: Bool = true) throws -> URL {
        guard !isPDZ else{throw ReaderFailure("PDZ 当前支持阅读和转换，书目信息请在输出 PDF 中编辑。")}
        let destination = canRename ? try renameDestination(stem: stem) : url
        if let metadata { var draft = BookEditDraft(book: self); draft.metadata = metadata; _ = try draft.encodedInfo() }
        // Check the original snapshot before reopening under a new name. Reopening first
        // would otherwise accept external changes made while the information sheet was open.
        if metadata != nil {
            if let loose {
                for name in ["bookcontents.dat", "bookinfo.dat"] {
                    let current = try LooseBook.find(name, in: loose.metadataDirectory).map { try LooseBook.smallData($0) }
                    guard current == loose.storedMetadata[name] else { throw ReaderFailure("DAT 文件已被其他程序修改，请重新打开再编辑。") }
                }
            } else {
                guard Data(SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))) == sourceDigest else { throw ReaderFailure("压缩包已被其他程序修改，请重新打开再编辑。") }
            }
        }
        if storesNativeInformation,let metadata,let loose {
            return try saveNativeInformation(metadata,to:destination,source:loose,backup:backup,preserveDates:preserveDates).url
        }
        let originalDates = try FileDateRecord(url)
        let moved = canRename ? try renamedURL(stem: stem, preserveDates: preserveDates) : url
        do {
            if let metadata {
                let source = moved == url ? self : try BookArchive(url: moved)
                var draft = BookEditDraft(book: source); draft.metadata = metadata
                try source.saveEdits(draft, backup: backup, preserveDates: preserveDates, writeContents: false)
            }
            if preserveDates { try originalDates.restore(to: moved) }
            else if metadata != nil { try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: moved.path) }
            return destination
        } catch {
            if moved != url {
                let companion = URL(fileURLWithPath: moved.path + ".uvzmeta")
                if loose != nil, FileManager.default.fileExists(atPath: companion.path) { try? FileManager.default.moveItem(at: companion, to: URL(fileURLWithPath: url.path + ".uvzmeta")) }
                try? FileManager.default.moveItem(at: moved, to: url)
            }
            throw error
        }
    }
}

struct FileDateRecord {
    private let attributes: [FileAttributeKey: Any]
    init(_ url: URL) throws {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        attributes = values.filter { $0.key == .creationDate || $0.key == .modificationDate }
    }
    func restore(to url: URL) throws { try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path) }
}

private extension Data {
    mutating func put16(_ value: UInt16) { append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8)) }
    mutating func put32(_ value: UInt32) { put16(UInt16(truncatingIfNeeded: value)); put16(UInt16(truncatingIfNeeded: value >> 16)) }
}

struct PageCorrection: Codable, Equatable {
    let page: Int // One-based physical position in the original snapshot.
    let group: Int
    let number: Int
}
struct PageCorrectionPlan {
    let changes: [PageCorrection]
    let renames: [String:String]
    let keys: [PageKey]
    init(book: BookArchive, changes: [PageCorrection]) throws {
        guard book.canCorrectPages, !changes.isEmpty else { throw ReaderFailure("请选择 ZIP／UVZ 或 PDG 文件夹中的页面。") }
        guard Set(changes.map(\.page)).count == changes.count else { throw ReaderFailure("同一页面不能重复设置。") }
        let prefixes = PageKey.prefixes
        var renames: [String:String] = [:], keys = book.pages.map { PageKey(group:$0.key.group,number:$0.number,name:$0.key.name) }
        for change in changes {
            guard book.pages.indices.contains(change.page-1), prefixes.indices.contains(change.group), (0...999999).contains(change.number) else { throw ReaderFailure("页面类型或页号无效；页号须在 0—999999 之间。") }
            let page = book.pages[change.page-1]
            guard page.pdfPage == nil else { throw ReaderFailure("多页文本 PDG 暂不支持逐页改编码；请使用独立扫描页面。") }
            let width = change.group == 5 || change.group == 4 ? 6 : 3
            let name = prefixes[change.group] + String(format:"%0*d",width,change.number) + ".pdg"
            let key = pageKey(name)
            guard key.group == change.group else { throw ReaderFailure("封面使用 0 或 1；其他封面请选封底类型。") }
            renames[page.name] = name; keys[change.page-1] = key
        }
        let names = book.pages.map { renames[$0.name] ?? $0.name }
        guard Set(names.map { $0.lowercased() }).count == Set(book.pages.map { $0.name.lowercased() }).count else { throw ReaderFailure("修改后页面文件名重名，未保存。请调整目标页号，或同时调整冲突页面。") }
        let counts = keys.reduce(into:[String:Int]()) { $0["\($1.group):\($1.number)",default:0] += 1 }
        for change in changes {
            let key = keys[change.page-1]
            guard counts["\(key.group):\(key.number)"] == 1 else { throw ReaderFailure("修改后类型内页号重复，未保存。") }
        }
        self.changes = changes; self.renames = renames; self.keys = keys
    }
    func indexMap(from old: BookArchive, to new: BookArchive) throws -> [Int:Int] {
        let lookup = Dictionary(uniqueKeysWithValues: new.pages.indices.map { (new.pages[$0].name.lowercased()+":\(new.pages[$0].pdfPage ?? -1)",$0) })
        return try Dictionary(uniqueKeysWithValues:old.pages.indices.map { index in
            let page = old.pages[index], name = renames[page.name] ?? page.name
            guard let mapped = lookup[name.lowercased()+":\(page.pdfPage ?? -1)"] else { throw ReaderFailure("保存后的页面映射不完整。") }
            return (index,mapped)
        })
    }
}
extension BookArchive {
    var canCorrectPages: Bool { !isPDZ && (loose == nil || loose?.kind == "folder" || storesNativeInformation) }
    func contentsData() throws -> Data? {
        if let loose { return loose.storedMetadata["bookcontents.dat"] }
        return try entries.first { ($0.name as NSString).lastPathComponent.lowercased() == "bookcontents.dat" && ($0.name as NSString).deletingLastPathComponent == archiveFolder }.map { try Self.read($0,from:bytes) }
    }
    private func correctedContents(_ plan: PageCorrectionPlan) throws -> Data? {
        guard let data = try contentsData() else { return nil }
        let original = try Self.contentsText(data)
        let text = Self.appendixContents(data, text: original, pages: pages) ?? original
        var firstKeys: [String:PageKey] = [:]
        for index in pages.indices {
            let old = pages[index], id = "\(old.key.group):\(old.number)"
            if firstKeys[id] == nil { firstKeys[id] = plan.keys[index] }
        }
        var changed = text != original
        let lines = text.components(separatedBy:"\n").map { line -> String in
            let cr = line.hasSuffix("\r"), value = cr ? String(line.dropLast()) : line
            var fields = Self.directoryFields(value)
            guard fields.count >= 5, let number = Int(fields[2].trimmingCharacters(in:.whitespaces)), let type = Int(fields[4].trimmingCharacters(in:.whitespaces)), type > 0,
                  let key = firstKeys["\(type-1):\(number)"], key.group != type-1 || key.number != number else { return line }
            fields[2] = String(key.number); fields[4] = String(key.group+1); changed = true
            return fields.joined(separator:"|") + (cr ? "\r" : "")
        }
        return changed ? Data(lines.joined(separator:"\n").utf8) : nil
    }
    /// Rename page members, keep image payloads, and retarget existing DAT records as one save.
    func correctPages(_ changes: [PageCorrection], backup: Bool = false, preserveDates: Bool = true) throws -> [URL] {
        let plan = try PageCorrectionPlan(book:self,changes:changes), sourceDates = try FileDateRecord(url)
        let fm = FileManager.default, contents = try correctedContents(plan)
        if let loose {
            guard loose.kind=="folder" else {throw ReaderFailure("请在页面校对窗口应用文档页序。")}
            for name in ["bookcontents.dat","bookinfo.dat"] {
                let current = try LooseBook.find(name,in:url).map { try LooseBook.smallData($0) }
                guard current == loose.storedMetadata[name] else { throw ReaderFailure("图书信息或目录已被其他程序修改，请重新打开。") }
            }
            func snapshot() throws -> [String:Data] {
                guard let files = fm.enumerator(at:url,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw ReaderFailure("无法校验原图书文件夹。") }
                var result: [String:Data] = [:]
                for case let file as URL in files {
                    let attributes = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    let relative = String(file.path.dropFirst(url.path.count))
                    if attributes.isSymbolicLink == true { result[relative] = Data(try fm.destinationOfSymbolicLink(atPath:file.path).utf8) }
                    else if attributes.isRegularFile == true { result[relative] = Data(SHA256.hash(data:try Data(contentsOf:file,options:.mappedIfSafe))) }
                }
                return result
            }
            let before = try snapshot(), stage = url.deletingLastPathComponent().appendingPathComponent(".uvz-page-stage-"+UUID().uuidString)
            let rollback = backup ? Self.backupURL(url) : url.deletingLastPathComponent().appendingPathComponent(".uvz-page-original-"+UUID().uuidString)
            defer { try? fm.removeItem(at:stage) }
            try fm.copyItem(at:url,to:stage)
            var temporary: [(URL,URL)] = []
            for (old,new) in plan.renames where old != new {
                let target = stage.appendingPathComponent(new), temp = stage.appendingPathComponent(".uvz-page-"+UUID().uuidString)
                guard !fm.fileExists(atPath:target.path) || plan.renames.keys.contains(where: { $0.lowercased() == new.lowercased() }) else { throw ReaderFailure("目标页面文件已存在。") }
                try fm.moveItem(at:stage.appendingPathComponent(old),to:temp); temporary.append((temp,target))
            }
            for (temp,target) in temporary { try fm.moveItem(at:temp,to:target) }
            if let contents, let file = try LooseBook.find("bookcontents.dat",in:stage) {
                let dates = try FileDateRecord(file); try contents.write(to:file,options:.atomic); if preserveDates { try dates.restore(to:file) }
            }
            let verified = try BookArchive(url:stage); _ = try plan.indexMap(from:self,to:verified)
            guard try snapshot() == before else { throw ReaderFailure("页面在保存期间发生变化，未应用修改。") }
            try fm.moveItem(at:url,to:rollback)
            do {
                try fm.moveItem(at:stage,to:url)
                if preserveDates { try sourceDates.restore(to:url) }
            } catch {
                if fm.fileExists(atPath:url.path) { try? fm.moveItem(at:url,to:stage) }
                try? fm.moveItem(at:rollback,to:url); throw error
            }
            if !backup { try? fm.removeItem(at:rollback) }
            return backup ? [rollback] : []
        }
        let prefix = archiveFolder.isEmpty ? "" : archiveFolder+"/"
        let renames = Dictionary(uniqueKeysWithValues:plan.renames.map { (prefix+$0.key,prefix+$0.value) })
        let allNames = entries.map { (renames[$0.name] ?? $0.name).lowercased() }
        guard Set(allNames).count == allNames.count else { throw ReaderFailure("目标页面与压缩包已有文件重名，未保存。") }
        guard Data(SHA256.hash(data:try Data(contentsOf:url,options:.mappedIfSafe))) == sourceDigest else { throw ReaderFailure("图书已被其他程序修改，请重新打开。") }
        var replacements: [String:Data] = [:]
        if let contents, let entry = entries.first(where: { $0.name.lowercased() == (prefix+"Bookcontents.dat").lowercased() }) { replacements[entry.name] = contents }
        if let entry=entries.first(where:{$0.name==prefix+ArchivePageOrder.file}) {
            try checkOrderEntry(entry)
            replacements[entry.name]=try JSONEncoder().encode(ArchivePageOrder(leaves:pages.map{plan.renames[$0.name] ?? $0.name}))
        }
        let output = try rewrittenArchive(replacements:replacements,renames:renames)
        let stage = url.deletingLastPathComponent().appendingPathComponent(".uvz-page-"+UUID().uuidString+".uvz")
        defer { try? fm.removeItem(at:stage) }; try output.write(to:stage,options:.atomic)
        let verified = try BookArchive(url:stage); _ = try plan.indexMap(from:self,to:verified)
        guard Data(SHA256.hash(data:try Data(contentsOf:url,options:.mappedIfSafe))) == sourceDigest else { throw ReaderFailure("图书在保存期间发生变化，未应用修改。") }
        var backups: [URL] = []
        if backup { let copy = Self.backupURL(url); try fm.copyItem(at:url,to:copy); backups.append(copy) }
        try output.write(to:url,options:.atomic)
        if preserveDates { try sourceDates.restore(to:url) }
        return backups
    }
}

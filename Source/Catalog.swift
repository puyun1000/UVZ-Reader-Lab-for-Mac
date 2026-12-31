// Reader Lab, offline bibliographic identifier experiment.
// Mapping data and profiles adapted from Wenbin Fan, CC BY 4.0.
// https://github.com/wbfan95/Duxiu-iid-v3-Decoder-JS
import Foundation

struct CoverIndex {
    struct Format {
        let size: Int, slot: Int, tail: Int
        var position: Int { size == 144 ? 54 : 48 }
    }
    static let formats = [Format(size:112,slot:1,tail:1), Format(size:128,slot:0,tail:0),
        Format(size:128,slot:3,tail:1), Format(size:128,slot:4,tail:0),
        Format(size:128,slot:5,tail:2), Format(size:144,slot:2,tail:0)]
    static let tables = ["shared_3digit_selector6_by_shift_slot", "final_2digit_primary_selector5_by_shift_slot",
        "final_2digit_fallback_selector5_by_shift_slot","final_2digit_fallback_c_selector5_by_shift_slot"]
    enum Invalid: Error { case codebook }
    private var keys = [[String:String]](repeating:[:],count:6)
    private var lookups = [[String:String]]()

    init(folder:URL) throws {
        func table(_ name:String, rows:Int, columns:Int) throws -> [[String]] {
            let data = try String(contentsOf:folder.appendingPathComponent(name + ".tsv"),encoding:.utf8)
            let lines = data.split(whereSeparator: \.isNewline).map { $0.split(separator:"\t",omittingEmptySubsequences:false).map(String.init) }
            guard lines.count == rows + 1, lines.allSatisfy({ $0.count == columns }) else { throw Invalid.codebook }
            return lines
        }
        let map = try table("layout_slot_key_to_shift_slot",rows:10,columns:6)
        guard map[0] == ["canonical_shift_slot","v3_112_slot_key","v3_144_slot_key","v3_128_fallback_a_slot_key",
                         "v3_128_fallback_b_slot_key","v3_128_fallback_c_slot_key"] else { throw Invalid.codebook }
        for row in map.dropFirst() {
            for (i,k) in row.enumerated() {
                guard k.count == 2, k.allSatisfy(\.isHexDigit), keys[i].updateValue(row[0],forKey:k) == nil else { throw Invalid.codebook }
            }
        }
        for (i,name) in Self.tables.enumerated() {
            var lookup = [String:String]()
            let source = try table(name,rows:i == 0 ? 1000:100,columns:11)
            guard Set(source[0].dropFirst()) == Set(keys[0].keys) else { throw Invalid.codebook }
            for (index,row) in source.dropFirst().enumerated() {
                guard row[0] == String(format:i == 0 ? "%03d":"%02d",index) else { throw Invalid.codebook }
                for j in 1...10 {
                    let entry = row[j]
                    guard entry.count == (i == 0 ? 6:5),entry.allSatisfy(\.isHexDigit),
                          lookup.updateValue(row[0],forKey:source[0][j]+entry) == nil else { throw Invalid.codebook }
                }
            }
            lookups.append(lookup)
        }
    }

    // Return all possible values. A candidate never authorizes a write.
    func candidates(_ iid:String) -> Set<String> {
        guard [112,128,144].contains(iid.utf8.count),iid.utf8.allSatisfy({(48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)}) else { return [] }
        let bytes = Array(iid.lowercased().utf8)
        func part(_ start:Int, _ count:Int) -> String { String(decoding:bytes[start..<(start+count)],as:UTF8.self) }
        var values = Set<String>()
        for f in Self.formats where bytes.count == f.size {
            guard let k = keys[f.slot][part(f.position,2)], let a = lookups[0][k+part(0,6)],
                  let b = lookups[0][k+part(16,6)], let c = lookups[1+f.tail][k+part(32,5)] else { continue }
            if a+b+c != "00000000" { values.insert(a+b+c) }
        }
        return values
    }
}

struct RecordIDs {
    fileprivate(set) var ss = Set<String>(), dx = Set<String>(), inferred = Set<String>()
    private(set) var linkDX = Set<String>()
    var allDX:Set<String> { dx.union(linkDX) }
    var conflict:Bool { allDX.count > 1 || ss.union(inferred).count > 1 }
    static func digits(_ s:String, _ range:ClosedRange<Int>) -> Bool {
        range.contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) } && s.contains { $0 != "0" }
    }
    // Verify the nested detail URL independently. A number elsewhere in the
    // proxy prefix, filename, timestamp or query is never a book identifier.
    static func readerPath(_ url:URL) -> (ss:String,dx:String)? {
        guard url.absoluteString.utf8.count<=8192,
              let u=URLComponents(url:url,resolvingAgainstBaseURL:false),
              u.scheme=="https",u.user==nil,u.password==nil,u.port==nil,u.fragment==nil,
              let host=u.host?.lowercased() else {return nil}
        let proxy=host=="erm.zjlib.cn"
        let path=u.percentEncodedPath
        let ids=BookMetadata.captures(#"/jpgfs/book/base/([0-9]{8})(?=/)"#,path)
        guard ids.count==1,let ss=ids.first?.first,digits(ss,8...8),
              path.components(separatedBy:"/jpgfs/book/base/").count==2,
              !path.contains("/../"),!path.contains("/./"),
              proxy ? path.hasPrefix("/goto/"):path.hasPrefix("/jpgfs/book/base/"),
              proxy || host.hasSuffix(".duxiu.com") || host.hasSuffix(".chaoxing.com") || host.hasSuffix(".superlib.net") else {return nil}
        let params=u.queryItems ?? []
        let back=params.filter{$0.name.lowercased()=="url"}
        guard back.count==1,let raw=back.first?.value,let link=URLComponents(string:raw),
              let target=link.host?.lowercased(),link.scheme=="https",link.user==nil,link.password==nil,link.port==nil,link.fragment==nil else {return nil}
        let detail=link.percentEncodedPath.lowercased()
        if proxy {
            guard target==host,detail.hasPrefix("/goto/"),detail.hasSuffix("/bookdetail.jsp") else {return nil}
        } else {
            let knownPair=["img.duxiu.com","img1.duxiu.com"].contains(host) && ["book.duxiu.com","book1.duxiu.com"].contains(target)
            guard (target==host || knownPair),detail=="/bookdetail.jsp" ||
                    (target==host && detail.range(of:#"^/views/specific/[0-9]+/bookdetail\.jsp$"#,options:.regularExpression) != nil) else {return nil}
        }
        let nested=link.queryItems ?? []
        let dx=nested.filter{["dxnumber","dxid"].contains($0.name.lowercased())}
        guard dx.count==1,let id=dx.first?.value,digits(id,6...20) else {return nil}
        for (items,names,expected) in [(params,["dxnumber","dxid"],id),(params,["ssid","ssnumber"],ss),(nested,["ssid","ssnumber"],ss)] {
            let copies=items.filter{names.contains($0.name.lowercased())}
            guard copies.count<=1,copies.allSatisfy({$0.value==expected}) else {return nil}
        }
        return (ss,id)
    }
    // This function never opens the clipboard URL or returns its query parameters.
    static func verifiedTrial(_ raw:String,expectedSS:String,expectedDX:String)throws->(ss:String,dx:String) {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count<=8192,!text.contains(where:\.isWhitespace),
              let u=URL(string:text.replacingOccurrences(of:"&amp;",with:"&"),encodingInvalidCharacters:false),
              let pair=readerPath(u) else {throw ReaderFailure("请复制一条含同册回链的读秀试读网址。未访问该地址。")}
        guard expectedSS.isEmpty || expectedSS==pair.ss,expectedDX.isEmpty || expectedDX==pair.dx else {
            throw ReaderFailure("试读链接中的书号与本书或输入的书号不符，未填入。")
        }
        return pair
    }
    mutating func readURL(_ text:String, index:CoverIndex?) {
        guard text.utf8.count<=8192,
          let u=URLComponents(string:text.replacingOccurrences(of:"&amp;",with:"&")),
          ["http","https"].contains(u.scheme?.lowercased() ?? ""),u.user==nil,u.password==nil,u.port==nil,
          let host=u.host?.lowercased(), let q=u.queryItems else { return }
        if let url=u.url,let identity=Self.readerPath(url) {
            ss.insert(identity.ss);linkDX.insert(identity.dx);return
        }
        let path=u.path.lowercased()
        let proxy=host=="erm.zjlib.cn" && u.scheme=="https" && path.hasPrefix("/goto/")
        let specific = path.range(of:"^/views/specific/[0-9]+/bookdetail[.]jsp$",options:.regularExpression) != nil
        let detail = (["book.duxiu.com","book1.duxiu.com"].contains(host) && path=="/bookdetail.jsp")
            || (["book.wxgjgx.zjlib.cn","book.dlib.superlib.net","book.ucdrs.superlib.net"].contains(host) && specific)
            || (proxy && path.hasSuffix("/bookdetail.jsp"))
        if detail {
            for p in q where ["dxnumber","dxid"].contains(p.name.lowercased()) {
                if let v=p.value, Self.digits(v,6...20) { linkDX.insert(v) }
            }
        }
        if (proxy || host=="unicover.duxiu.com") && path.hasSuffix("/covernew.dll") {
            let ids=q.filter{$0.name.lowercased()=="iid"}
            if let index,ids.count==1,let v=ids[0].value { inferred.formUnion(index.candidates(v)) }
        }
    }
}

/// A result belongs to one edition. Only selected fields can reach a naming draft.
struct CatalogRecord {
    typealias Fields = [String:String]
    var values: Fields
    var inferredSS = false
    var warning = ""
    var source = "题录"
    var comparison:CatalogAudit?
    static let coverIndex = Bundle.main.resourceURL.flatMap { try? CoverIndex(folder:$0.appendingPathComponent("ReaderCatalog")) }
    static let names = ["ss号":"SS号","ss號":"SS号","ssid":"SS号","dx号":"DX号","dx號":"DX号","dxnumber":"DX号","dxid":"DX号",
        "isbn":"ISBN","isbn号":"ISBN","题名":"书名","书名":"书名","责任者":"作者","出版年":"出版日期","丛书名称":"丛书名",
        "分类号":"中图法分类号","原价":"原书定价","价格":"原书定价","出版时间":"出版日期","内容摘要":"摘要","简介":"摘要","图书简介":"摘要","圖書簡介":"摘要","内容介绍":"摘要","內容介紹":"摘要","书籍简介":"摘要"]
    static func field(_ name:String)->String {
        let k=name.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
        return names[k.lowercased()] ?? BookMetadata.aliases[k] ?? k
    }
    static func local(_ input:Fields) -> Fields {
        var out = input
        for key in ["SS号","DX号"] {
            let pairs = input.filter { field($0.key)==key }
            let nonempty = Set(pairs.values.map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty})
            if nonempty.count == 1, let value = nonempty.first, MetadataResolver.usable(key,value) {
                for k in pairs.keys { out.removeValue(forKey:k) }
                out[key] = value
            }
        }
        if !input.contains(where:{field($0.key)=="DX号" && !$0.value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}) {
            var ids=RecordIDs()
            for (k,v) in input where ["url","试读链","试读链接","全文阅读链接","详情链接"].contains(k.lowercased()) { ids.readURL(v,index:nil) }
            if ids.linkDX.count==1 {out["DX号"]=ids.linkDX.first}
        }
        return BookMetadata.canonical(out)
    }
    static func filenameSS(_ stem:String)->String? {
        let ids=Set(stem.components(separatedBy:"_").filter {
            RecordIDs.digits($0,8...8) && $0.range(of:"^(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])$",options:.regularExpression)==nil
        })
        return ids.count==1 ? ids.first:nil
    }
    static func isbn(_ value:String?) -> String? {
        guard let value,value.utf8.count<=60 else {return nil}
        let num=value.uppercased().replacingOccurrences(of:"[-－\\s]",with:"",options:.regularExpression)
        guard num.utf8.allSatisfy({(48...57).contains($0) || $0==88}),CopyrightMetadata.validISBN(num) else {return nil}
        if num.count==13 { return num.hasPrefix("978") || num.hasPrefix("979") ? num:nil }
        let stem="978"+num.prefix(9)
        return (0...9).map{stem+String($0)}.first(where:CopyrightMetadata.validISBN)
    }
    static func parse(_ text:String) throws -> [CatalogRecord] {
        guard text.utf8.count<=2*1024*1024 else {throw ReaderFailure("题录超过 2 MB，请分批导入。")}
        let lines=text.components(separatedBy:.newlines).filter{!$0.trimmingCharacters(in:.whitespaces).isEmpty}
        guard let first=lines.first else {throw ReaderFailure("请先复制题录或选择 BookInfo.dat。")}
        var records=[CatalogRecord]()
        if first.contains("\t") && first.components(separatedBy:"\t").map(field).contains("书名") {
            let columns=first.components(separatedBy:"\t").map(field)
            guard columns.contains("书名"),lines.count<=2001 else {throw ReaderFailure("请保留含书名的表头，每批最多 2000 条。")}
            for line in lines.dropFirst() {
                let cells=line.components(separatedBy:"\t")
                guard cells.count==columns.count else {throw ReaderFailure("列数与表头不符，请检查空列或单元格内的换行。")}
                if let record=try fromPairs(Array(zip(columns,cells))) { records.append(record) }
            }
        } else {
            let pairs=lines.compactMap { line -> (String,String)? in
                if line.lowercased().hasPrefix("https://") || line.lowercased().hasPrefix("http://") {return ("URL",line)}
                guard let sep=line.firstIndex(where:{"=:：".contains($0)}) else {return nil}
                return (field(String(line[..<sep])),String(line[line.index(after:sep)...]))
            }
            if let record=try fromPairs(pairs) {records=[record]}
        }
        guard !records.isEmpty else {throw ReaderFailure("未找到可用字段。支持单条题录、详情链接或带表头的制表符表格。")}
        return records
    }
    static func fromPairs(_ pairs:[(String,String)]) throws -> CatalogRecord? {
        var fields=Fields(), ids=RecordIDs()
        for (key,raw) in pairs {
            let v=raw.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !v.isEmpty else {continue}
            if ["url","试读链","试读链接","全文阅读链接","详情链接","封面链接","封面"].contains(key.lowercased()) {
                ids.readURL(v,index:coverIndex);continue
            }
            guard BookMetadata.fields.contains(key) else {continue}
            guard fields[key]==nil || fields[key]==v else {throw ReaderFailure("同条题录中有多个不同的“"+key+"”，请分开导入。")}
            fields[key]=v
        }
        if let v=fields["SS号"] {ids.ss.insert(v)}
        if let v=fields["DX号"] {ids.dx.insert(v)}
        var warnings=[String]()
        if ids.conflict {fields.removeValue(forKey:"SS号");fields.removeValue(forKey:"DX号");warnings.append("编号冲突，已排除")}
        else {fields["DX号"]=ids.allDX.first;fields["SS号"]=ids.ss.first ?? ids.inferred.first}
        for key in ["SS号","DX号","ISBN"] {
            if let v=fields[key], !(key=="ISBN" ? isbn(v) != nil : RecordIDs.digits(v,key=="SS号" ? 8...8 : 6...20)) {
                fields.removeValue(forKey:key);warnings.append(key+" 无效，已排除")
            }
        }
        if let publisher=fields["出版社"],let split=publisher.firstIndex(where:{"：:".contains($0)}),fields["出版地"]==nil {
            fields["出版地"]=String(publisher[..<split]).trimmingCharacters(in:.whitespaces)
            fields["出版社"]=String(publisher[publisher.index(after:split)...]).trimmingCharacters(in:.whitespaces)
        }
        if let pages=fields["页数"] {fields["页数"]=pages.trimmingCharacters(in:CharacterSet(charactersIn:" 页頁"))}
        if let price=fields["原书定价"],let match=BookMetadata.captures(#"^(CNY|RMB|￥|¥|人民币)?\s*([0-9]+(?:\.[0-9]{1,2})?)\s*元?$"#,price).first {
            fields["原书定价"]=match[1]
            if !match[0].isEmpty || price.hasSuffix("元") { fields["币种"]=fields["币种"] ?? "CNY" }
        }
        if let title=fields["书名"],title.hasPrefix("《"),title.hasSuffix("》") {fields["书名"]=String(title.dropFirst().dropLast())}
        for name in ["页数","出版日期"] {
            if let v=fields[name],!MetadataResolver.usable(name,v) {fields[name]=nil;warnings.append(name+"格式待核对，已排除")}
        }
        let result=BookMetadata.canonical(fields).filter{BookMetadata.formFields.contains($0.key) && !$0.value.isEmpty}
        if result.isEmpty {return nil}
        return CatalogRecord(values:result,inferredSS:ids.ss.isEmpty && !ids.inferred.isEmpty,warning:warnings.joined(separator:" · "))
    }
    func conflicts(_ old:Fields) -> [String] {
        ["ISBN","书名","作者","出版社","出版日期","版本说明","数字版次","SS号","DX号"].filter { key in
            guard let a=old[key],let b=values[key],!a.isEmpty,!b.isEmpty else {return false}
            if key=="ISBN",let x=Self.isbn(a),let y=Self.isbn(b) {return x != y}
            if key=="SS号" || key=="DX号" {return a != b}
            return !BatchNaming.equivalent(key,a,b)
        }
    }
    func matches(_ old:Fields)->Bool {
        guard warning.isEmpty,let a=old["书名"],let b=values["书名"],!a.isEmpty,a==b,
              let id=Self.isbn(old["ISBN"]),id==Self.isbn(values["ISBN"]),conflicts(old).isEmpty else {return false}
        return true
    }
    func missing(_ old:Fields)->Set<String> {
        Set(values.keys.filter{ old[$0,default:""].isEmpty && !($0=="SS号" && inferredSS) })
    }
}

extension CatalogRecord {
    static func matchesForList(_ records:[CatalogRecord], items:[BatchNamingItem])->[(Int,Fields)] {
        let byISBN=Dictionary(grouping:records){isbn($0.values["ISBN"]) ?? ""}
        return items.enumerated().compactMap { i,item in
            guard !item.included,!item.reviewed,item.outcome==nil,let old=item.proposal?.metadata,
                  let id=isbn(old["ISBN"]),let group=byISBN[id],group.count==1,let row=group.first,row.matches(old) else {return nil}
            let keys=row.missing(old).subtracting(item.manuallyEdited)
            return keys.isEmpty ? nil:(i,row.values.filter{keys.contains($0.key)})
        }
    }
}

/// One result set for one submitted query. Keep candidates available for manual review.
/// Bibliographic identity used only for comparison. The displayed title is preserved.
struct CatalogPart {
    let title:String
    let volumes:[String]
    let edition:String?
    let inconsistent:Bool
    private static let numbers:[String:String] = {
        let digits=Array("零一二三四五六七八九")
        var result=["初":"1","两":"2"]
        for n in 1...99 {
            let chinese=(n>=20 ? String(digits[n/10]):"")+(n>=10 ? "十":"")+(n%10>0 ? String(digits[n%10]):"")
            result[chinese]=String(n)
        }
        return result
    }()
    static func number(_ text:String)->String? {
        if let n=Int(text),n>0,n<10000 {return String(n)}
        return numbers[text]
    }
    private static let years=try! NSRegularExpression(pattern:#"(?<![〇零一二三四五六七八九])(?:一九|二[〇零])[〇零一二三四五六七八九]{2}(?=年)"#)
    static func normalize(_ source:String)->String {
        let text=source.replacingOccurrences(of:"説",with:"說").replacingOccurrences(of:"敎",with:"教").replacingOccurrences(of:"硏",with:"研")
        var result=text
        for m in years.matches(in:text,range:NSRange(text.startIndex...,in:text)).reversed() {
            guard let range=Range(m.range,in:result) else {continue}
            let digits=result[range].compactMap{$0.wholeNumberValue}.map(String.init).joined()
            if digits.count==4 {result.replaceSubrange(range,with:digits)}
        }
        return PageInspection.normalized(result)
    }
    private static let pattern = try! NSRegularExpression(pattern:
        #"(全|共|第)?([0-9]{1,4}|[零一二三四五六七八九十两初]{1,3})([卷册辑部集编篇版])"#)
    init(_ fields:CatalogRecord.Fields) {
        let source=fields["书名",default:""]
        var value=Self.normalize(source)
        var parts=[String](),editions=Set<String>()
        if let e=fields["数字版次"],!e.isEmpty {
            let digits=PageInspection.normalized(e).trimmingCharacters(in:CharacterSet(charactersIn:"第版"))
            editions.insert(Self.number(digits) ?? e)
        }
        let original=value
        for match in Self.pattern.matches(in:original,range:NSRange(original.startIndex...,in:original)).reversed() {
            let ns=original as NSString
            let prefix=match.range(at:1).location==NSNotFound ? "":ns.substring(with:match.range(at:1))
            let kind=ns.substring(with:match.range(at:3))
            let raw=ns.substring(with:match.range(at:2))
            guard let n=Self.number(raw),let range=Range(match.range,in:value) else {continue}
            let end=range.upperBound==value.endIndex
            // Do not reinterpret 四部丛刊, 一卷书 or years as ordinals.
            if prefix.isEmpty && (!end || (raw.count==4 && kind=="版")) {continue}
            if kind=="版" {
                guard end,range.lowerBound != value.startIndex else {continue}
                editions.insert(n);value.removeSubrange(range);continue
            }
            let marker=(prefix=="全" || prefix=="共" ? "全":"第")+n+kind
            parts.insert(marker,at:0)
            value.replaceSubrange(range,with:marker)
        }
        if let side=BookMetadata.captures(#"(上中下|上下|上|中|下)(册|巻|卷|篇|编|部|集)?$"#,value).first,
           !side[1].isEmpty || source.range(of:#"(?:[（(【\s]|[：:])(?:上中下|上下|上|中|下)[）)】]?\s*$"#,options:.regularExpression) != nil {
            let key=side[0]+(side[1].isEmpty || side[1]=="巻" ? "册":side[1])
            parts.append(key)
            if side[1].isEmpty {value+="册"} else if side[1]=="巻" {value=String(value.dropLast())+"册"}
        }
        title=value;volumes=parts;edition=editions.first;inconsistent=editions.count>1
    }
    func compatible(with other:CatalogPart)->Bool {
        if inconsistent || other.inconsistent || volumes != other.volumes {return false}
        if let a=edition,let b=other.edition {return a==b}
        return true
    }
}

struct CatalogHits {
    typealias Fields = CatalogRecord.Fields
    var records: [CatalogRecord]
    var partial = false

    static func terms(_ fields: Fields) -> [String] {
        var terms = CatalogRecord.isbn(fields["ISBN"]).map { [$0] } ?? []
        let title = fields["书名",default:""].trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        if !title.isEmpty, title.count <= 180, !title.contains("/"), !title.contains("\\"),
           !title.contains("://"), !title.contains(where: { $0.isNewline }),
           !RecordIDs.digits(title,6...20), !terms.contains(title) { terms.append(title) }
        return terms
    }

    static func titleKey(_ title:String) -> String {
        let part=CatalogPart(["书名":title])
        return part.title+(part.edition.map{"第"+$0+"版"} ?? "")
    }
    func uniqueIndex(for fields:Fields) -> Int? {
        guard !partial,!records.isEmpty else {return nil}
        let local=CatalogPart(fields),title=local.title
        let isbn = CatalogRecord.isbn(fields["ISBN"])
        let eligible = records.indices.filter { i in
            let row = records[i], r = row.values
            guard row.warning.isEmpty, !r["书名",default:""].isEmpty,
                  row.conflicts(fields).allSatisfy({$0=="书名" || ($0=="主题词" && Self.optionalSubjects(fields,candidate:r,mainlandSource:row.source.contains("读秀")))}),
                  local.compatible(with:CatalogPart(r)),title.isEmpty || title==CatalogPart(r).title else {return false}
            for key in ["页数","丛书名"] {
                if let a=fields[key],!a.isEmpty,let b=r[key],!b.isEmpty,!BatchNaming.equivalent(key,a,b) {return false}
            }
            if let isbn {return isbn == CatalogRecord.isbn(r["ISBN"])}
            guard !title.isEmpty,fields["ISBN",default:""].isEmpty else {return false}
            if let dx=r["DX号"],dx == fields["DX号"] {return true}
            if !row.inferredSS,let ss=r["SS号"],ss==fields["SS号"] {return true}
            let same = ["作者","出版社","出版日期"].filter {
                guard let a=fields[$0],let b=r[$0],!a.isEmpty,!b.isEmpty else {return false}
                return BatchNaming.equivalent($0,a,b)
            }
            return same.count>=2
                || (same.count>=1 && r["SS号"] != nil && r["SS号"]==fields["SS号"])
        }
        return eligible.count == 1 ? eligible.first : nil
    }
    static func optionalSubjects(_ local:Fields, candidate:Fields = [:], mainlandSource:Bool = false) -> Bool {
        let merged=local.filter{!$0.value.isEmpty}.merging(candidate){a,_ in a}
        let region=PublicationRegion.infer(merged).0
        let mainland=region == .mainland || (region==nil && mainlandSource)
        guard mainland else {return false}
        let date=BookMetadata.date(merged["出版日期"] ?? "")
        let parts=date.split(separator:".").compactMap{Int($0)}
        guard let year=parts.first else {return false}
        return year>2024 || (year==2024 && (parts.count==1 || parts[1]>=4))
    }
    func additions(_ fields:Fields, locked:Set<String>) -> Fields? {
        let record:CatalogRecord
        if let audit=records.first?.comparison {
            guard audit.matched>0 else {return nil}
            record=records[0]
        } else {
            guard let i=uniqueIndex(for:fields) else {return nil}
            record=records[i]
        }
        var keys=record.missing(fields).subtracting(locked)
        if Self.optionalSubjects(fields,candidate:record.values,mainlandSource:record.source.contains("读秀")) {keys.remove("主题词")}
        // Do not mix an existing price with an unrelated currency.
        if !keys.contains("原书定价") {keys.remove("币种")}
        if let local=fields["币种"],!local.isEmpty,let currency=record.values["币种"],local != currency {keys.remove("原书定价")}
        return record.values.filter { keys.contains($0.key) }
    }
}

extension CatalogRecord {
    mutating func mergeDetail(_ detail:CatalogRecord) {
        guard let dx=values["DX号"],detail.values["DX号"]==dx,
              let title=values["书名"],let other=detail.values["书名"],
              CatalogHits.titleKey(title)==CatalogHits.titleKey(other) else {
            warning="详情与检索结果不符";return
        }
        if let ss=detail.values["SS号"],let old=values["SS号"],ss != old {
            values["SS号"]=nil;inferredSS=false;warning="阅读链接与封面编号冲突";return
        }
        guard detail.warning.isEmpty,detail.conflicts(values).isEmpty else {
            warning="详情字段需核对";return
        }
        if detail.values["SS号"] != nil {
            inferredSS=false
            if warning=="封面编号未确定" {warning=""}
        }
        values.merge(detail.values){old,_ in old}
    }
}

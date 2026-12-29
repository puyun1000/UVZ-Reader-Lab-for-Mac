import AppKit

/// Opening a website is an explicit, single-book action. These destinations
/// never participate in the unattended metadata search or share its session.
enum ReferenceSite:String,CaseIterable {
    case google="Google 图书",baidu="百度阅读",amazon="Amazon",amazonJP="Amazon 日本"
    case dangdang="当当",jd="京东",taobao="淘宝",kong="孔夫子旧书网",sanmin="三民书局"
    case china="国家图书馆",taiwan="台湾国图馆藏",hk="香港公共图书馆",hkall="香港高校联合目录"
    case japan="日本国会图书馆",loc="美国国会图书馆",open="Open Library"
    func url(_ term:String)->URL? {
        let query=term.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty,query.utf8.count<=600,!query.contains(where:\.isNewline) else{return nil}
        let base:String,name:String
        switch self {
        case .google:
            if let isbn=CatalogRecord.isbn(query) {return URL(string:"https://books.google.com/books?vid=ISBN"+isbn)}
            base="https://books.google.com/books";name="q"
        case .baidu:base="https://yd.baidu.com/search";name="word"
        case .amazon,.amazonJP:base=self == .amazon ? "https://www.amazon.com/s?i=stripbooks":"https://www.amazon.co.jp/s?i=stripbooks";name="k"
        case .dangdang:base="https://search.dangdang.com/";name="key"
        case .jd:base="https://search.jd.com/Search?enc=utf-8";name="keyword"
        case .taobao:base="https://s.taobao.com/search";name="q"
        case .kong:return CatalogSource.kong.queryURL(query)
        case .sanmin:return CatalogSource.sanmin.queryURL(query)
        case .china:return CatalogSource.nlc.queryURL(query)
        case .taiwan:return CatalogSource.primo.queryURL(query)
        case .hk:return CatalogSource.hk.queryURL(query)
        case .hkall:return CatalogSource.hkall.queryURL(query)
        case .japan:return CatalogSource.ndl.queryURL(query)
        case .loc:return CatalogSource.loc.queryURL(query)
        case .open:return CatalogSource.open.queryURL(query)
        }
        var parts=URLComponents(string:base)!
        parts.queryItems=(parts.queryItems ?? [])+[URLQueryItem(name:name,value:query)]
        parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return parts.url
    }
    static func menu(_ title:String,action:Selector,target:AnyObject)->NSPopUpButton {
        let menu=NSPopUpButton(frame:.zero,pullsDown:true)
        menu.addItem(withTitle:title)
        for (i,site) in allCases.enumerated() {
            if site == .amazon || site == .china {menu.menu?.addItem(.separator())}
            let item=NSMenuItem(title:site.rawValue,action:action,keyEquivalent:"")
            item.target=target;item.tag=i;menu.menu?.addItem(item)
        }
        menu.setAccessibilityLabel(title)
        menu.toolTip="在默认浏览器中打开所选来源，核对版本后复制需要的内容。"
        return menu
    }
}

extension PublicDirectory {
    enum Provider:String,CaseIterable {case douban="豆瓣读书",library="Open Library",sanmin="三民书局",compare="多来源核对"}
    static func library(_ data:Data,isbn:String,book:BookArchive?,base:Int?) throws -> Result {
        let key="ISBN:"+isbn
        guard data.count<=2_097_152,CatalogRecord.isbn(isbn)==isbn,
              let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let item=root[key] as? [String:Any],item["bib_key"] as? String==key,
              let info=item["details"] as? [String:Any],let ref=info["key"] as? String,
              ref.range(of:#"^/books/OL[0-9]+M\z"#,options:.regularExpression) != nil,
              let url=URL(string:"https://openlibrary.org"+ref),
              let title=info["title"] as? String,!title.isEmpty,title.count<600 else {
            throw ReaderFailure("Open Library 未返回可核对的版本。")
        }
        let ids=Set(["isbn_13","isbn_10"].flatMap{info[$0] as? [String] ?? []}.compactMap{CatalogRecord.isbn($0)})
        guard ids.contains(isbn) else {throw ReaderFailure("Open Library 版本 ISBN 不符。")}
        guard let toc=info["table_of_contents"] as? [[String:Any]],!toc.isEmpty,toc.count<=5000 else {
            throw ReaderFailure("Open Library 有此版题录，但未提供可用目录。")
        }
        let map=book.map{PageAddressing($0,base:base ?? 1)}
        var notes=[String](),rows=[String](),last = -1,missing=0,previous=0,reset=false
        if ids.count>1 {notes.append("来源记录含多个 ISBN，请核对版次")}
        for row in toc {
            let invalid=ReaderFailure("来源目录标题或层级异常，未载入。")
            guard let raw=row["title"] as? String else {throw invalid}
            let name=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            let label=(row["label"] as? String ?? "").trimmingCharacters(in:.whitespaces)
            let heading=(label.isEmpty ? "":label+" ")+name
            guard !name.isEmpty,heading.count<1000,!heading.contains("|"),
                  heading.rangeOfCharacter(from:.controlCharacters.union(.newlines))==nil else {throw invalid}
            let depth:Int
            if let field=row["level"] {
                guard let n=field as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let level=Int(n.stringValue),level>=0,level<=32,level<=last+1 else {throw invalid}
                depth=level
            } else {depth=0}
            last=depth
            let p=(row["pagenum"] as? String ?? "").trimmingCharacters(in:.whitespaces)
            var token=""
            if p.range(of:#"^[0-9]{1,6}$"#,options:.regularExpression) != nil,let n=Int(p),n>0 {
                if n<previous {reset=true}
                previous=n
                if !reset,let map,(map.book.usesPDGNumbering || base != nil),(try? map.resolve(String(n))) != nil {
                    token="\t"+String(n)
                }
            }
            if token.isEmpty {
                missing+=1
                if !p.isEmpty {notes.append("第 \(rows.count+1) 项原页码 "+String(p.prefix(20)))}
            }
            rows.append(String(repeating:"\t",count:depth)+heading+token)
        }
        if reset {notes.insert("来源页码回退，回退处及以后仅载入标题",at:0)}
        return Result(title:title,url:url,text:rows.joined(separator:"\n"),unresolved:missing,warnings:notes)
    }

    /// Paste only the contents block, never scan a whole shop page for numbers.
    static func copied(_ content:String,sourceISBN:String,expected:String,book:BookArchive?,base:Int?) throws ->Result {
        guard let isbn=CatalogRecord.isbn(sourceISBN),isbn==CatalogRecord.isbn(expected) else {
            throw ReaderFailure("请填写来源详情页的 ISBN，需与本书一致。")
        }
        guard content.utf8.count<=500000 else {throw ReaderFailure("请只粘贴本册目录，最多 500 KB。")}
        var lines=[String]()
        let marc=try NSRegularExpression(pattern:#"^=?505\s+0[0 #\\]?\s*[$ǂ‡]a\s*(.+)$"#)
        for raw in content.components(separatedBy:.newlines) {
            let line=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            if line.isEmpty || ["目录","目錄","目次","Contents","Table of Contents"].contains(line) {continue}
            if let m=marc.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)),let range=Range(m.range(at:1),in:line) {
                let block=String(line[range])
                guard block.range(of:#"[$ǂ‡][a-z0-9]"#,options:.regularExpression)==nil else {throw ReaderFailure("复杂附注请先整理为每行一个标题。")}
                lines+=block.components(separatedBy:" -- ")
            } else {
                guard line.range(of:#"(?i)(?:https?://|ISBN|加入购物车|猜你喜欢|购物车|商品详情|推荐商品|作者简介|内容简介|展开全部|查看更多|^=?[0-9]{3}\s+[0-9 #\\]{1,2}\s*[$ǂ‡])"#,options:.regularExpression)==nil else {
                    throw ReaderFailure("包含非目录字段或未支持的馆藏附注。请仅粘贴本册目录正文。")
                }
                lines.append(line)
            }
            guard lines.count<=5000 else {throw ReaderFailure("目录超过五千项。")}
        }
        return try draft(lines.joined(separator:"\n"),title:"手动核对",url:URL(string:"about:blank")!,book:book,base:base)
    }
}

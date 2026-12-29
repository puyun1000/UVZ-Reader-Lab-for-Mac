import Foundation

/// Single-edition public links only. A successful HTTP response is not an
/// identity check: the visible book may have a different ISBN from the URL.
enum EditionLookup {
    static func fetch(_ url:URL) async throws -> String {
        let cfg=URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage=nil;cfg.urlCache=nil;cfg.urlCredentialStorage=nil
        cfg.timeoutIntervalForRequest=14;cfg.timeoutIntervalForResource=22
        cfg.httpAdditionalHeaders=["User-Agent":"UVZReaderLab/0.42.10 (Macintosh; macOS; public book catalogue)"]
        if url.host=="books.google.com" {cfg.httpAdditionalHeaders?["Accept-Language"]="en-US"}
        let session=URLSession(configuration:cfg,delegate:BookmarkStore.Remote(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        let (stream,response)=try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse,http.url==url else {throw SiteBrowser.AccessIssue.unavailable}
        switch http.statusCode {
        case 200:break
        case 300..<400 where url.host=="search.jd.com",403,429:throw SiteBrowser.AccessIssue.verification
        case 404:return ""
        default:throw SiteBrowser.AccessIssue.unavailable
        }
        guard http.mimeType=="text/html" else {throw SiteBrowser.AccessIssue.unavailable}
        var data=Data()
        for try await b in stream {
            guard data.count<2_097_152 else {throw ReaderFailure("书目页过大，已停止读取。")}
            data.append(b)
        }
        if let html=String(data:data,encoding:.utf8) {return html}
        if let charset=response.textEncodingName?.lowercased(),["gb2312","gbk","gb18030"].contains(charset),
           let html=BookArchive.legacyText(data) {return html}
        // Some public book pages declare Latin-1 and include C1 bytes in
        // scripts. Decode their visible numeric entities after extracting cells.
        let header=String(decoding:data.prefix(4096),as:UTF8.self).lowercased()
        if url.host=="books.google.com",
           response.textEncodingName?.lowercased().contains("8859")==true || header.contains("iso-8859-1") {
            return String(String.UnicodeScalarView(data.map{UnicodeScalar($0)}))
        }
        throw ReaderFailure("无法读取网页文字。")
    }

    // Decode entities once, within bounded visible text fields.
    static func plain(_ raw:String)->String {
        let s=raw.replacingOccurrences(of:"<[^>]*>",with:"",options:.regularExpression)
        let pattern=#"&#([0-9]{1,7});"#
        var result="",last=s.startIndex
        if let rx=try? NSRegularExpression(pattern:pattern) {
            for m in rx.matches(in:s,range:NSRange(s.startIndex...,in:s)) {
                guard let r=Range(m.range,in:s),let n=Range(m.range(at:1),in:s),
                      let code=Int(s[n]),let c=UnicodeScalar(code) else {continue}
                result+=s[last..<r.lowerBound]+String(c)
                last=r.upperBound
            }
        }
        result+=s[last...]
        return result.replacingOccurrences(of:"&nbsp;",with:" ").replacingOccurrences(of:"&quot;",with:"\"")
            .replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }

    @MainActor private static var nextQuery=Date.distantPast
    @MainActor static func google(_ isbn:String) async throws->CatalogHits {
        guard let number=CatalogRecord.isbn(isbn),let url=URL(string:"https://books.google.com/books?vid=ISBN"+number+"&hl=en") else {
            throw ReaderFailure("Google 图书的自动核对需要有效 ISBN。")
        }
        let delay=max(0,nextQuery.timeIntervalSinceNow)
        guard delay<12 else {throw SiteBrowser.AccessIssue.unavailable}
        nextQuery=Date().addingTimeInterval(delay+2)
        if delay>0 {try await Task.sleep(nanoseconds:UInt64(delay*1e9))}
        try Task.checkCancellation()
        let html=try await fetch(url)
        return try googlePage(html,isbn:number)
    }
    static func googlePage(_ html:String,isbn:String)throws->CatalogHits {
        guard CatalogRecord.isbn(isbn)==isbn,html.utf8.count<=2_097_152 else {throw PublicDirectory.noISBN}
        if html.isEmpty {return CatalogHits(records:[])}
        var info=[String:String](),part=false
        let pattern=#"(?is)<tr class="metadata_row">\s*<td class="metadata_label">(.*?)</td>\s*<td class="metadata_value">(.*?)</td>"#
        for pair in BookMetadata.captures(pattern,html) {
            guard pair[0].count<300,pair[1].utf8.count<=20000 else {continue}
            let label=plain(pair[0])
            let field=["书名":"Title","作者":"Author","出版商":"Publisher","出版社":"Publisher","页数":"Length","版本":"Edition"][label] ?? label
            guard ["Title","Author","Authors","Publisher","ISBN","Length","Edition"].contains(field) else {continue}
            guard info[field]==nil else {throw ReaderFailure("书目页出现多条版本记录，请人工核对。")}
            let chunks=pair[1].components(separatedBy:"<br>")
            if field=="Title",chunks.count>1 {part=true}
            info[field]=plain(chunks[0])
        }
        guard let title=info["Title"],!title.isEmpty,let codes=info["ISBN"] else {
            throw ReaderFailure("Google 图书未显示可核实的版本字段。")
        }
        let ids=codes.components(separatedBy:",").map{CatalogRecord.isbn($0)}
        guard ids.allSatisfy({$0==isbn}) else {throw ReaderFailure("Google 图书实际显示的 ISBN 不符或涉及多版，未采用。")}
        var fields=["书名":title,"ISBN":isbn]
        fields["作者"]=info["Author"] ?? info["Authors"]
        if let value=info["Publisher"],let match=BookMetadata.captures(#"^(.+),\s*((?:1[5-9]|20)\d\d)$"#,value).first {
            fields["出版社"]=match[0];fields["出版日期"]=match[1]
        }
        let edition=info["Edition"] ?? ""
        if let n=BookMetadata.captures(#"^([1-9][0-9]?)(?:st|nd|rd|th)?$"#,edition).first?.first {
            fields["数字版次"]="第"+n+"版"
        }
        if !part,let raw=info["Length"],let n=BookMetadata.captures(#"^([1-9]\d{0,4})\s*(?:pages|页)$"#,raw).first?.first {
            fields["页数"]=n
        }
        var hits=try CatalogSource.google.hits(fields,term:isbn)
        if part || (!edition.isEmpty && fields["数字版次"]==nil) {
            for i in hits.records.indices {hits.records[i].warning="分卷、系列或版次说明需人工确认，仅供核对"}
        }
        return hits
    }

    static func sanminPage(_ html:String,url:URL,isbn:String,book:BookArchive?,base:Int?) throws ->PublicDirectory.Result {
        guard url.scheme=="https",url.host=="www.sanmin.com.tw",url.port==nil,url.user==nil,url.password==nil,
              url.query==nil,url.fragment==nil,url.path.range(of:#"^/product/index/[0-9]{5,12}$"#,options:.regularExpression) != nil,
              html.utf8.count<=2_097_152,let record=try SanminCatalog.parse(html),let title=record.values["书名"],
              CatalogRecord.isbn(record.values["ISBN"])==isbn,!title.contains("電子書") else {
            throw ReaderFailure("三民书局未匹配到同一 ISBN 的纸本版本。")
        }
        let pattern=#"(?is)<h2\b[^>]*\bid="Intro[0-9]+"[^>]*>\s*(?:<i[^>]*></i>)?\s*(?:目次|目錄|&#30446;&#27425;|&#30446;&#37636;)\s*</h2>\s*<div class="SectionBody">(.*?)</div>"#
        let blocks=BookMetadata.captures(pattern,html)
        guard blocks.count==1,let block=blocks.first?.first,block.utf8.count<500000,
              block.range(of:#"(?i)<(?:script|a\b|img|div|iframe)|閱讀更多|展開全部"#,options:.regularExpression)==nil else {
            throw ReaderFailure("三民书局没有可用的独立文字目次。")
        }
        let lines=block.replacingOccurrences(of:#"(?i)<(?:br\s*/?|/?p(?:\s+[^>]*)?)>"#,with:"\n",options:.regularExpression)
            .components(separatedBy:.newlines).map(plain).filter{!$0.isEmpty}
        guard lines.count>=2 else {throw ReaderFailure("三民书局目次没有分行，请人工核对。")}
        return try PublicDirectory.draft(lines.joined(separator:"\n"),title:title,url:url,book:book,base:base)
    }
    static func sanmin(_ isbn:String,book:BookArchive?,base:Int?) async throws->PublicDirectory.Result {
        guard CatalogRecord.isbn(isbn)==isbn,let url=URL(string:"https://www.sanmin.com.tw/search?isbn="+isbn) else {throw PublicDirectory.noISBN}
        let page=try await fetch(url)
        let links=BookMetadata.captures(#"href="/product/index/(\d{5,12})"[^>]*>\d+\.<h3>([^<]+)</h3>"#,page)
        let ids=Set(links.filter{!plain($0[1]).contains("電子書")}.map{$0[0]})
        guard ids.count==1,let id=ids.first,let detail=URL(string:"https://www.sanmin.com.tw/product/index/"+id) else {
            throw ReaderFailure("三民书局未找到唯一的纸本候选，请在网页核对。")
        }
        try Task.checkCancellation()
        return try sanminPage(try await fetch(detail),url:detail,isbn:isbn,book:book,base:base)
    }
}

extension PublicDirectory {
    static func compare(_ key:Key,book:BookArchive?,base:Int?) async throws ->Result {
        var sources=[(Provider,Result)](),failed=[String]()
        // Explicit single-book action. No files or platform identifiers leave the Mac.
        for site in [Provider.douban,.library,.sanmin] {
            try Task.checkCancellation()
            do {
                let result=try await lookup(key,book:book,base:base,provider:site)
                sources.append((site,result))
            } catch {
                try Task.checkCancellation()
                failed.append(site.rawValue+" · "+error.localizedDescription)
            }
        }
        return try reconcile(sources,failed:failed)
    }
    /// Use one intact outline. Never manufacture a hierarchy by splicing
    /// retailer/edition rows, or make two spelling variants count as two votes.
    static func reconcile(_ sources:[(Provider,Result)],failed:[String]=[])throws->Result {
        struct Line {
            let title:String,depth:Int,page:String
            init(_ s:String) {
                depth=s.prefix(while:{$0=="\t"}).count
                let parts=s.dropFirst(depth).components(separatedBy:"\t")
                title=CatalogPart.normalize(parts[0])
                page=parts.count==2 ? parts[1]:""
            }
        }
        guard !sources.isEmpty else {throw ReaderFailure(failed.joined(separator:"\n"))}
        func score(_ r:Result)->(Int,Int) {
            let rows=r.text.split(separator:"\n")
            return (rows.filter{$0.drop(while:{$0=="\t"}).contains("\t")}.count,rows.count)
        }
        let index=sources.indices.max{score(sources[$0].1)<score(sources[$1].1)}!
        let (chosen,original)=sources[index]
        let title=CatalogPart(["书名":original.title])
        var output=original.text.components(separatedBy:"\n")
        let entries=output.map(Line.init)
        let byTitle=Dictionary(grouping:entries.indices,by:{entries[$0].title})
        var conflicts=Set<Int>(),notes=[String]()
        for (i,item) in sources.enumerated() where i != index {
            let (site,other)=item
            let part=CatalogPart(["书名":other.title])
            guard !title.title.isEmpty,part.title==title.title,title.compatible(with:part),title.edition==part.edition else {
                notes.append(site.rawValue+" 题名、版次或分卷不一致，未参与核对")
                continue
            }
            let others=Dictionary(grouping:other.text.components(separatedBy:"\n").map(Line.init),by:\.title)
            var same=0,agree=0,different=0,levels=0
            for (key,indices) in byTitle where indices.count==1 && key.count>=2 {
                guard let list=others[key],list.count==1,let b=list.first,let pos=indices.first else {continue}
                let a=entries[pos]
                same+=1
                if a.depth != b.depth {levels+=1}
                guard !a.page.isEmpty,!b.page.isEmpty else {continue}
                if a.page==b.page {agree+=1} else {different+=1;conflicts.insert(pos)}
            }
            notes.append("\(site.rawValue) 同名 \(same) 项，跳页一致 \(agree) 项，冲突 \(different) 项，层级差异 \(levels) 项")
        }
        for pos in conflicts {
            if let tab=output[pos].lastIndex(of:"\t") {output[pos]=String(output[pos][..<tab])}
        }
        let status=sources.count==1 ? "仅一家返回目录，未互证":"保留单一来源层级"
        let missing=conflicts.isEmpty ? "":"，已清空冲突行 "+conflicts.sorted().prefix(8).map{String($0+1)}.joined(separator:"、")
        notes.insert("采用"+chosen.rawValue+"，"+status+missing,at:0)
        notes+=failed
        notes+=original.warnings
        return Result(title:original.title,url:original.url,text:output.joined(separator:"\n"),
                      unresolved:original.unresolved+conflicts.count,warnings:notes)
    }
}

extension EditionLookup {
    // Limit automatic store visits to a single ISBN and one unambiguous product.
    // No advertising slots, related books, offers, retailer price or seller data.
    static func retailLinks(_ html:String,site:CatalogSource)throws->[URL] {
        guard site.retail,html.utf8.count<=2_097_152 else {throw SiteBrowser.AccessIssue.unavailable}
        if html.prefix(2000).range(of:"安全验证|访问受限|请完成验证|滑块验证|京东登录",options:.regularExpression) != nil {
            throw SiteBrowser.AccessIssue.verification
        }
        let pattern=site == .dangdang
            ? #"(?is)<a\b(?=[^>]{1,1600}\bname=["']itemlist-title["'])[^>]{0,1600}\bhref=["'](?:https:)?//product\.dangdang\.com/([0-9]{5,14})\.html(?:\?[^"']*)?["']"#
            : #"(?is)<li\b(?=[^>]{1,400}\bclass=["'][^"']*\bgl-item\b)[^>]{0,400}\bdata-sku=["']([0-9]{5,16})["']"#
        let root=site == .dangdang ? "https://product.dangdang.com/":"https://item.jd.com/"
        let clean=html.replacingOccurrences(of:#"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#,with:"",options:.regularExpression)
        var list=clean
        if site == .dangdang {
            let cards=BookMetadata.captures(#"(?is)<li\b(?=[^>]{1,300}\bddt-pit=)[^>]{0,300}\bid=["']p([0-9]+)["'][^>]*>(.*?)</li>"#,clean)
            if !cards.isEmpty {
                list=cards.compactMap{ row -> String? in
                    let body=row[1]
                    guard !body.contains("search_shangjia"),!body.contains("icon_shangjia"),
                          body.contains("search_book_author"),body.contains("itemlist-author"),
                          body.contains("product.dangdang.com/"+row[0]+".html") else {return nil}
                    return body
                }.joined(separator:"\n")
            }
        }
        let ids=Set(BookMetadata.captures(pattern,list).compactMap{$0.first})
        guard ids.count<=1 else {throw ReaderFailure("店铺返回多种商品，未自动选取。请打开书店网页核对具体版本。")}
        return ids.compactMap{URL(string:root+$0+".html")}
    }
    static func retailPage(_ html:String,site:CatalogSource,isbn:String)throws->CatalogHits {
        guard site.retail,CatalogRecord.isbn(isbn)==isbn,html.utf8.count<=2_097_152 else {throw PublicDirectory.noISBN}
        let unavailable=ReaderFailure("商品详情缺少可确认的单册 ISBN 或书名，未采用。")
        let content=html.replacingOccurrences(of:#"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#,with:"",options:.regularExpression)
        func one(_ pat:String,_ source:String)->String? {
            let values=Set(BookMetadata.captures(pat,source).compactMap{$0.first}.map(plain).filter{!$0.isEmpty})
            return values.count==1 ? values.first:nil
        }
        let dd=site == .dangdang
        let group=dd ? #"(?is)<ul\b[^>]*class=["']key clearfix["'][^>]*>(.*?)</ul>"#
                     : #"(?is)<ul\b[^>]*(?:id=["']parameter2["']|class=["'][^"']*parameter2[^"']*["'])[^>]*>(.*?)</ul>"#
        let groups=BookMetadata.captures(group,content)
        guard groups.count==1,let specs=groups.first?.first else {throw unavailable}
        let pairs=BookMetadata.captures(#"(?is)<li\b[^>]*>(.*?)</li>"#,specs)
        var fields=[String:String](),listed=[String]()
        let labels=["ISBN":"ISBN","国际标准书号ISBN":"ISBN","作者":"作者","出版社":"出版社","出版时间":"出版日期","页数":"页数","丛书名":"丛书名","版次":"数字版次","书名":"书名"]
        for pair in pairs {
            guard let raw=pair.first,raw.utf8.count<2048 else {continue}
            let p=plain(raw).split(maxSplits:1,whereSeparator:{"：:".contains($0)})
            guard p.count==2 else {continue}
            let key=p[0].filter{!$0.isWhitespace},value=p[1].trimmingCharacters(in:.whitespacesAndNewlines)
            if key=="是否套装",value != "否" {throw unavailable}
            guard let field=labels[key],!value.isEmpty else {continue}
            if field=="ISBN" {listed.append(value);continue}
            guard fields[field]==nil || fields[field]==value else {throw unavailable}
            fields[field]=value
        }
        guard listed.count==1,listed[0].range(of:#"^[0-9Xx -]{10,20}$"#,options:.regularExpression) != nil,
              CatalogRecord.isbn(listed[0])==isbn else {throw unavailable}
        fields["ISBN"]=isbn
        if dd {
            for (k,pat) in [("作者",#"(?is)<span\b[^>]*id=["']author["'][^>]*>\s*作者\s*[:：](.*?)</span>"#),
                            ("出版社",#"(?is)<span\b[^>]*dd_name=["']出版社["'][^>]*>\s*出版社\s*[:：](.*?)</span>"#),
                            ("出版日期",#"(?is)<span\b[^>]*>\s*出版时间\s*[:：](.{4,60}?)</span>"#)] {
                if let v=one(pat,content),v.count<150 {fields[k]=v}
            }
        } else if fields["作者"]==nil {
            fields["作者"]=one(#"(?is)<div\b[^>]*id=["']p-author["'][^>]*>(.*?)</div>"#,content)
        }
        let heading=dd ? #"(?is)<h1\b[^>]*>(.*?)</h1>"# : #"(?is)<div\b[^>]*class=["']sku-name["'][^>]*>(.*?)</div>"#
        if fields["书名"]==nil {fields["书名"]=one(heading,content)}
        return try retailRecord(fields,site:site,isbn:isbn)
    }
    static func retailRecord(_ raw:[String:String],site:CatalogSource,isbn:String)throws->CatalogHits {
        var fields=raw.filter{["书名","ISBN","作者","出版社","出版日期","丛书名","页数","数字版次"].contains($0.key)}
        guard site.retail,let title=fields["书名"],!title.isEmpty,title.count<190,
              title.range(of:#"套装|全套|套书|共[0-9一二三四五六七八九十]+册|[【\[][^】\]]*(?:特价|包邮|赠|抢购|现货|促销|套装|正版)"#,options:.regularExpression)==nil,
              CatalogRecord.isbn(isbn)==isbn,CatalogRecord.isbn(fields["ISBN"])==isbn else {
            throw ReaderFailure("书店商品的版本或套装信息需人工确认。")
        }
        // A store heading can contain the author's name, imprint and an
        // advertisement. Remove only an explicit author + publisher boundary.
        if let author=fields["作者"],let press=fields["出版社"],!author.isEmpty,press.count>=2,
           let range=title.range(of:" "+author+" "+press),range.lowerBound != title.startIndex,
           title[range.upperBound...].range(of:"版|册|卷|辑|套装",options:.regularExpression)==nil {
            fields["书名"]=String(title[..<range.lowerBound])
        }
        if let n=fields["页数"],n.range(of:#"^[1-9][0-9]{0,4}页?$"#,options:.regularExpression)==nil {fields["页数"]=nil}
        if let d=fields["出版日期"],d.range(of:#"^(?:19|20)[0-9]{2}(?:[年./-](?:0?[1-9]|1[0-2])(?:月|[-./]\d{1,2}日?)?)?$"#,options:.regularExpression)==nil {fields["出版日期"]=nil}
        return try site.hits(fields,term:isbn)
    }
    @MainActor private static var nextStoreVisit=[CatalogSource:Date]()
    @MainActor static func retail(_ term:String,site:CatalogSource) async throws ->CatalogHits {
        guard site.retail,let isbn=CatalogRecord.isbn(term),let url=site.queryURL(isbn) else {throw PublicDirectory.noISBN}
        let wait=nextStoreVisit[site]?.timeIntervalSinceNow ?? 0
        if wait>0 {try await Task.sleep(nanoseconds:UInt64(wait*1e9))}
        try Task.checkCancellation()
        nextStoreVisit[site]=Date().addingTimeInterval(3)
        let html=try await fetch(url)
        guard let link=try retailLinks(html,site:site).first else {
            if html.contains("没有找到") || html.contains("未找到") {return CatalogHits(records:[])}
            throw SiteBrowser.AccessIssue.unavailable
        }
        try Task.checkCancellation()
        return try retailPage(try await fetch(link),site:site,isbn:isbn)
    }
}

import Foundation
import Vision

/// Single-book, user-initiated public catalogue lookup. Never send the SS/DX,
/// book path or the user's mapping file to the remote site.
enum PublicDirectory {
    struct Key: Equatable {
        let ss:String, dx:String, isbn:String
    }
    struct Result {
        let title:String, url:URL, text:String, unresolved:Int, warnings:[String]
    }
    static let noISBN = ReaderFailure("当前书号缺少对应的 ISBN。请指定本机书目表，或核对后选择 ISBN 查询。")
    static func identify(_ kind:String, _ number:String, current:Key, table:URL?) throws -> Key {
        let known=CatalogRecord.isbn(current.isbn)
        if kind=="ISBN" {
            guard let isbn=CatalogRecord.isbn(number),known==nil || known==isbn else {
                throw ReaderFailure("ISBN 无效或与本书不一致。")
            }
            return Key(ss:current.ss,dx:current.dx,isbn:isbn)
        }
        try NumberDirectory.validate(kind,number)
        let existing=kind=="SS" ? current.ss:current.dx
        guard existing.isEmpty || existing==number else {throw ReaderFailure("书号与当前册次不符。")}
        if table==nil,existing==number,let known {return Key(ss:current.ss,dx:current.dx,isbn:known)}
        guard let table,table.isFileURL,try table.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {throw noISBN}
        let file=try FileHandle(forReadingFrom:table)
        defer {try? file.close()}
        var found:Key?,pending=Data()
        let needle=Array(number.utf8)
        while true {
            try Task.checkCancellation()
            let chunk=try file.read(upToCount:1<<20) ?? Data()
            pending.append(chunk)
            let done=chunk.isEmpty
            let read=try pending.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) -> Int in
                guard let ptr=bytes.baseAddress else{return 0}
                var i=0
                while i<bytes.count {
                    let nl=memchr(ptr+i,10,bytes.count-i)
                    if nl==nil && !done {break}
                    let end=nl.map{UnsafeRawPointer($0)-ptr} ?? bytes.count
                    var start=i
                    i=end+1
                    if end-start>=3 && bytes[start]==239 && bytes[start+1]==187 && bytes[start+2]==191 {start+=3}
                    let pos=start+(kind=="DX" ? 9:0),after=pos+needle.count
                    guard end-start>=16,after<end,[9,44].contains(bytes[start+8]),bytes[after]==bytes[start+8],
                          memcmp(ptr+pos,needle,needle.count)==0 else {continue}
                    let row=String(decoding:bytes[start..<end],as:UTF8.self)
                    let cols=row.components(separatedBy:bytes[start+8]==9 ? "\t":",")
                    guard cols.count>=3,let isbn=CatalogRecord.isbn(cols.last?.trimmingCharacters(in:.whitespacesAndNewlines)) else {throw noISBN}
                    try NumberDirectory.validate("SS",cols[0])
                    try NumberDirectory.validate("DX",cols[1])
                    let key=Key(ss:cols[0],dx:cols[1],isbn:isbn)
                    guard (found==nil || found==key),(current.ss.isEmpty || key.ss==current.ss),
                          (current.dx.isEmpty || key.dx==current.dx),known==nil || isbn==known else {
                        throw ReaderFailure("书目表中有冲突的 SS、DX 或 ISBN，已停止查询。")
                    }
                    found=key
                }
                return min(i,bytes.count)
            }
            if done {break}
            pending=Data(pending.dropFirst(read))
            guard pending.count<=1_048_576 else {throw ReaderFailure("书目表单行过长。")}
        }
        guard let found else {throw noISBN}
        return found
    }

    static func isSubject(_ url:URL)->Bool {
        url.scheme=="https" && url.host=="book.douban.com" && url.port==nil && url.user==nil && url.password==nil &&
        url.query==nil && url.fragment==nil && url.path.range(of:#"^/subject/[0-9]+/?$"#,options:.regularExpression) != nil
    }
    private final class Redirect:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
            guard let url=request.url,isSubject(url),response.url?.path.hasPrefix("/isbn/")==true else {completionHandler(nil);return}
            completionHandler(URLRequest(url:url))
        }
    }
    static func lookup(_ key:Key,book:BookArchive?,base:Int?,provider:Provider = .douban) async throws -> Result {
        guard let isbn=CatalogRecord.isbn(key.isbn),let url=URL(string:provider == .library ? "https://openlibrary.org/api/books?bibkeys=ISBN:\(isbn)&format=json&jscmd=details" : "https://book.douban.com/isbn/\(isbn)/") else {throw noISBN}
        if provider == .sanmin {return try await EditionLookup.sanmin(isbn,book:book,base:base)}
        if provider == .compare {return try await compare(key,book:book,base:base)}
        let cfg=URLSessionConfiguration.ephemeral
        cfg.httpAdditionalHeaders=["User-Agent":"UVZReaderLab/0.42.17 (Macintosh; macOS; public book catalogue)"]
        cfg.urlCache=nil;cfg.httpCookieStorage=nil;cfg.urlCredentialStorage=nil
        cfg.timeoutIntervalForResource=22;cfg.timeoutIntervalForRequest=14
        let session=URLSession(configuration:cfg,delegate:Redirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        let (stream,response)=try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse,let actual=http.url,http.statusCode==200,
              (provider == .library ? (actual==url && http.mimeType=="application/json"):(isSubject(actual) && http.mimeType=="text/html")) else {
            let code=(response as? HTTPURLResponse)?.statusCode ?? 0
            throw ReaderFailure(provider.rawValue+"未提供可核对的公开书页（HTTP \(code)）。请稍后重试或手工核对。")
        }
        var data=Data()
        for try await b in stream {
            if data.count>=2_097_152 {throw ReaderFailure("书页响应过大，已停止读取。")}
            data.append(b)
        }
        if provider == .library {return try library(data,isbn:isbn,book:book,base:base)}
        return try parse(String(decoding:data,as:UTF8.self),url:actual,isbn:isbn,book:book,base:base)
    }
    static func parse(_ html:String,url:URL,isbn:String,book:BookArchive?,base:Int?)throws->Result {
        func capture(_ pattern:String) -> String? {
            guard let regex=try? NSRegularExpression(pattern:pattern,options:[.caseInsensitive,.dotMatchesLineSeparators]),
                  let match=regex.firstMatch(in:html,range:NSRange(html.startIndex...,in:html)),
                  let range=Range(match.range(at:1),in:html) else {return nil}
            return String(html[range])
        }
        guard isSubject(url),let json=capture(#"<script\b[^>]*application/ld\+json[^>]*>(.*?)</script>"#),
              let info=try? JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
              info["@type"] as? String=="Book",let name=info["name"] as? String,!name.isEmpty,
              let link=info["url"] as? String,let canonical=URL(string:link),isSubject(canonical),
              canonical.lastPathComponent==url.lastPathComponent,CatalogRecord.isbn(info["isbn"] as? String)==isbn else {
            throw ReaderFailure("公开书页缺少对应版本的 ISBN 或书目身份不符，未取用目录。")
        }
        let id=url.lastPathComponent
        guard var block=capture(#"<div\b[^>]*\bid\s*=\s*["']dir_\#(id)_full["'][^>]*>(.*?)</div>"#)
                ?? capture(#"<div\b[^>]*\bid\s*=\s*["']dir_\#(id)_short["'][^>]*>(.*?)</div>"#),
              block.utf8.count<500000,!block.contains("更多</a>") else {
            throw ReaderFailure("此版公开书页没有可用的完整目录。")
        }
        if let anchor=block.range(of:"<a ",options:.caseInsensitive) {block=String(block[..<anchor.lowerBound])}
        block=block.replacingOccurrences(of:#"(?i)<br\s*/?>"#,with:"\n",options:.regularExpression)
        guard !block.contains("<") else {throw ReaderFailure("网页目录结构已变化，请人工核对。")}
        for (entity,literal) in [("&nbsp;"," "),("&lt;","<"),("&gt;",">"),("&quot;","\""),("&#39;","'"),("&amp;","&")] {
            block=block.replacingOccurrences(of:entity,with:literal)
        }
        return try draft(block,title:name,url:url,book:book,base:base)
    }
    /// A typed preface can start with flaps and advertisements. Trust only a
    /// corroborated run of printed folios; this does not generate chapter text.
    private static func prefaceStart(_ map:PageAddressing) throws -> Int? {
        let pages=map.pages(in:3)
        if pages.count==1 {return pages.first}
        var start:Int?
        for index in pages.prefix(8) {
            try Task.checkCancellation()
            let number:Int?=autoreleasepool {
                guard let image=try? map.book.pageImage(at:index) else {return nil}
                let r=VNRecognizeTextRequest()
                r.recognitionLanguages=["en-US"]
                r.usesLanguageCorrection=false
                r.recognitionLevel = .accurate
                r.regionOfInterest=CGRect(x:0,y:0,width:1,height:0.11)
                do {try VNImageRequestHandler(cgImage:image).perform([r])} catch {return nil}
                let nums=(r.results ?? []).compactMap { observation -> Int? in
                    guard let s=observation.topCandidates(1).first?.string.trimmingCharacters(in:.whitespaces),
                          s.utf8.count<=4,s.utf8.allSatisfy({(48...57).contains($0)}) else{return nil}
                    return Int(s)
                }
                return nums.count==1 ? nums.first:nil
            }
            if number==1 {start=index;continue}
            guard let first=start,let n=number,n==index-first+1,pages.contains(index-1) else {start=nil;continue}
            if n==3 {return first}
        }
        return nil
    }
    static func draft(_ block:String,title:String,url:URL,book:BookArchive?,base:Int?)throws->Result {
        let map=book.map{PageAddressing($0,base:base ?? 1)}
        let typed=book?.usesPDGNumbering==true
        let suffix=try NSRegularExpression(pattern:#"(?:[/／]|[.·…．。⋯]{2,}|\s{2,})\s*([0-9]{1,6})\s*$"#)
        let heading=try NSRegularExpression(pattern:#"^第\s*[一二三四五六七八九十百千零〇两0-9]+\s*(部分|部|篇|卷|章|节|節)"#)
        var result=[String](),issues=[String](),unresolved=0,numbered=0
        var parents=[Int](),front=true,checkedPreface=false
        var firstPreface:Int?
        for line in block.components(separatedBy:.newlines) {
            var text=line.replacingOccurrences(of:"\t",with:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            guard text.contains(where:{$0.isLetter || $0.isNumber}) else {continue}
            guard text.count<1000,result.count<5000,!text.contains("|") else {throw ReaderFailure("目录格式异常，请人工核对。")}
            var page:Int?
            if let m=suffix.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
               let p=Range(m.range(at:1),in:text),let r=Range(m.range,in:text),let n=Int(text[p]),n>0 {
                page=n
                text=String(text[..<r.lowerBound]).trimmingCharacters(in:.whitespaces)
            }
            guard !text.isEmpty else {throw ReaderFailure("目录有缺少标题的行。")}
            let compact=text.filter{!$0.isWhitespace}
            let isPreface=front && ["前言","自序","序言","序","序一","序二","出版说明","译序","代序","总序"].contains(compact)
            let isContents=front && ["目录","目次"].contains(compact)
            let tail=["尾声","后记","结语","结论","附录","参考文献","索引","跋","致谢","出版后记","尾聲","後記","結語","結論","附錄","參考文獻","致謝","出版後記"].contains(where:{compact.hasPrefix($0)})
            if !isPreface && !isContents {front=false}
            if tail {parents=[]}
            var level=parents.count
            if let m=heading.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),let r=Range(m.range(at:1),in:text) {
                let mark=String(text[r])
                let rank=["节","節"].contains(mark) ? 2:(mark=="章" ? 1:0)
                while let last=parents.last,last>=rank {parents.removeLast()}
                level=parents.count
                parents.append(rank)
            }
            var token=""
            if let n=page {
                numbered+=1
                let frontMatter=isPreface || isContents
                let candidate=(isContents ? "!":isPreface ? "fow":"")+String(n)
                if isPreface,typed,let map {
                    if !checkedPreface {
                        firstPreface=try prefaceStart(map)
                        checkedPreface=true
                    }
                    if let first=firstPreface,map.pages(in:3).contains(first+n-1),
                       let folio=try? map.resolve(map.token(first+n)),folio==first+n {
                        token="\t"+map.token(folio)
                    } else {issues.append("\(result.count+1) 行（前言 \(n)）")}
                } else if let map,(typed || (!frontMatter && base != nil)),(try? map.resolve(candidate)) != nil {
                    token="\t"+candidate
                } else {issues.append("\(result.count+1) 行（原页码 \(n)）")}
            }
            if token.isEmpty {unresolved+=1}
            result.append(String(repeating:"\t",count:level)+text+token)
        }
        guard !result.isEmpty else {throw ReaderFailure("本页没有可用目录。")}
        if numbered==0 {issues.append("只有标题，需另行填写页码")}
        return Result(title:title,url:url,text:result.joined(separator:"\n"),unresolved:unresolved,warnings:issues)
    }
}

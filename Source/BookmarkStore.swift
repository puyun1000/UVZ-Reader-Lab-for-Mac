import Foundation
import SQLite3
import CoreFoundation

// Compatible with the published dx_bookmark c/p JSON interchange. Only the
// identifier reaches a configured service. Files and mapping stay on the Mac.
enum BookmarkStore {
    static let limit = 2_097_152
    struct Result {
        let ss:String, text:String,remaining:Int?,insertions:Int
        init(ss:String,text:String,remaining:Int?=nil,insertions:Int=0){self.insertions=insertions;self.ss=ss;self.text=text;self.remaining=remaining}
    }
    static func decode(_ data:Data, ss:String, dx:String="") throws ->String {
        let malformed=ReaderFailure("书签库未返回有效的 c、p 目录记录，未导入。")
        guard data.count <= limit,let rows=(try? JSONSerialization.jsonObject(with:data)) as? [[String:Any]] else {throw malformed}
        guard !rows.isEmpty else {throw ReaderFailure("书签库返回空目录。")}
        guard rows.count<=10000 else {throw ReaderFailure("目录超过一万条。")}
        var previous = -1, expectedDX=dx
        func integer(_ value:Any?) -> String? {
            if let s=value as? String {return s.trimmingCharacters(in:.whitespaces)}
            guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID() else{return nil}
            return n.stringValue
        }
        var needsChild:Int?
        let result=try rows.map { item in
            for (k,v) in item {
                switch k.lowercased() {
                case "ssid","ssnumber":
                    guard integer(v)==ss else {throw ReaderFailure("书签条目与查询的 SS 号不符。")}
                case "dxid","dxnumber":
                    guard let value=v as? String,expectedDX.isEmpty || value==expectedDX else {throw ReaderFailure("书签条目与 DX 号不符。")}
                    try NumberDirectory.validate("DX",value)
                    expectedDX=value
                default:break
                }
            }
            let absent=item["p"]==nil || item["p"] is NSNull || integer(item["p"])==""
            guard let title=item["c"] as? String,!title.contains("|"),!title.contains("\n"),!title.contains("\r"),
                  let page=integer(absent ? "0":item["p"]),let number=Int(page),number>=0 else {throw malformed}
            let tabs=title.prefix(while:{$0=="\t"}).count
            var level=tabs
            if let depth=item["level"] {
                guard let raw=integer(depth),let value=Int(raw),tabs==0 || tabs==value else {throw malformed}
                level=value
            }
            var type=number==0 ? 0:6
            if let field=item["PageType"] {
                guard let raw=integer(field),let t=Int(raw) else {throw malformed}
                type=t
            }
            guard (0...32).contains(level),level<=previous+1 else {throw ReaderFailure("书签库返回的目录层级跳号。")}
            guard needsChild==nil || level>needsChild! else {throw malformed}
            needsChild=absent ? level:nil
            if absent {
                guard type==0 || type==6 else {throw malformed}
                type=0
            }
            previous=level
            return try NativeDirectory.format(String(title.dropFirst(tabs)),level:level,page:number,type:type)
        }.joined(separator:"\n")
        guard needsChild==nil else {throw malformed}
        return result
    }

    // Read only the first two unquoted, ASCII numeric fields, without loading
    // the entire multi-million-entry bibliography or indexing personal titles.
    static func mappedSS(_ dx:String, file:URL) throws ->String {
        try NumberDirectory.validate("DX",dx)
        let stream=try FileHandle(forReadingFrom:file)
        defer {try? stream.close()}
        var found:String?,tail=Data()
        let needle=Array(dx.utf8)
        while true {
            try Task.checkCancellation()
            let block=try stream.read(upToCount:1<<20) ?? Data()
            let final=block.isEmpty
            tail.append(block)
            let consumed=try tail.withUnsafeBytes { (raw:UnsafeRawBufferPointer) -> Int in
                var i=0
                guard let ptr=raw.baseAddress else{return 0}
                while i<raw.count {
                    let stop=memchr(ptr+i,10,raw.count-i)
                    if stop==nil && !final {break}
                    let end=stop.map{UnsafeRawPointer($0)-ptr} ?? raw.count
                    var start=i
                    i=end+1
                    if end-start>=3,raw[start]==239,raw[start+1]==187,raw[start+2]==191 {start+=3}
                    guard end-start>=9+needle.count,[9,44].contains(raw[start+8]) else {continue}
                    let last=start+9+needle.count
                    guard last==end || [9,13,44].contains(raw[last]),
                          memcmp(ptr+start+9,needle,needle.count)==0 else {continue}
                    let ss=String(decoding:raw[start..<start+8],as:UTF8.self)
                    try NumberDirectory.validate("SS",ss)
                    guard found==nil || found==ss else {throw ReaderFailure("同一 DX 号对应多个 SS 号，请改用核实后的 SS 号。")}
                    found=ss
                }
                return min(i,raw.count)
            }
            if final {break}
            tail=Data(tail.dropFirst(consumed))
            guard tail.count<=limit else {throw ReaderFailure("对照表单行过长。")}
        }
        guard let found else {throw ReaderFailure("对照表中没有该 DX 号。请确认前两列依次为 SS、DX 号。")}
        return found
    }

    static func lookup(kind:String,number:String,ss:String,dx:String,db:URL?,map:URL?,server:String?,form:Bool=false) async throws ->Result {
        try NumberDirectory.validate(kind,number)
        let expected=kind=="SS" ? ss:dx
        guard expected.isEmpty || expected==number else {throw ReaderFailure("输入的书号与本书不符。")}
        let targetDX=kind=="DX" ? number:dx
        var target=kind=="SS" ? number:""
        if kind=="DX" {
            if let map {target=try mappedSS(number,file:map)}
            else if number==dx {target=ss}
            guard ss.isEmpty || target.isEmpty || target==ss else {throw ReaderFailure("DX 对照结果与本书 SS 号不符。")}
        }
        try Task.checkCancellation()
        if let db {return try local(db,ss:target,dx:targetDX,expectedSS:ss)}
        if form {
            guard !target.isEmpty else {throw ReaderFailure("该表单只接受 SS 号，请先核实本册双号或指定对照表。")}
            return try await Remote().submit(target)
        }
        if let server,let template=try Remote.xmlTemplate(server) {
            guard template.kind==kind else {throw ReaderFailure("查询编号类型与 XML 地址末尾的占位符不符。")}
            var address=template.base.appendingPathComponent(number)
            if let field=template.query {
                guard var parts=URLComponents(url:template.base,resolvingAgainstBaseURL:false) else {throw ReaderFailure("目录服务地址无效。")}
                parts.queryItems=[URLQueryItem(name:field,value:number)]
                guard let u=parts.url else {throw ReaderFailure("目录服务地址无效。")}
                address=u
            }
            let data=try await Remote().read(URLRequest(url:address),form:false)
            let result=try NativeDirectory.parseXML(data,expectedSS:target.isEmpty ? ss:target,
                                                   expectedDX:targetDX,onlineKind:kind)
            return Result(ss:result.ss,text:result.text,insertions:result.insertions)
        }
        guard let server,!target.isEmpty else {throw ReaderFailure("在线服务需要 SS 号。请先指定 DX 对照表，或核实本册的两个书号。")}
        let data=try await Remote().fetch(server,ss:target)
        return Result(ss:target,text:try decode(data,ss:target,dx:targetDX))
    }

    static func local(_ url:URL,ss:String,dx:String,expectedSS:String) throws ->Result {
        guard url.isFileURL,try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {throw ReaderFailure("请选择 SQLite 书签库文件。")}
        // Only static snapshots are supported. Never create journals or WAL files.
        guard !["-wal","-journal"].contains(where:{FileManager.default.fileExists(atPath:url.path+$0)}) else {throw ReaderFailure("书签库可能正在更新，请选择已完整导出的静态副本。")}
        var connection:OpaquePointer?
        guard sqlite3_open_v2(url.absoluteString+"?immutable=1",&connection,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI,nil)==SQLITE_OK,let connection else {
            sqlite3_close(connection);throw ReaderFailure("无法只读打开书签库。")
        }
        defer {sqlite3_close(connection)}
        sqlite3_exec(connection,"PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;",nil,nil,nil)
        sqlite3_limit(connection,SQLITE_LIMIT_LENGTH,Int32(limit+4096))
        sqlite3_progress_handler(connection,5000,{_ in Task.isCancelled ? 1:0},nil)
        let invalid=ReaderFailure("请使用含“读秀书签”表、ssid 和 marklist 两列的 SQLite 书签库。")
        func prepare(_ sql:String)throws->OpaquePointer {
            var handle:OpaquePointer?
            guard sqlite3_prepare_v2(connection,sql,-1,&handle,nil)==SQLITE_OK,let handle else {throw invalid}
            return handle
        }
        func column(_ stmt:OpaquePointer,_ index:Int32)->String {
            guard let p=sqlite3_column_text(stmt,index) else{return ""}
            return String(decoding:UnsafeBufferPointer(start:p,count:Int(sqlite3_column_bytes(stmt,index))),as:UTF8.self)
        }
        let schema=try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='读秀书签' AND upper(sql) LIKE 'CREATE TABLE%'")
        defer {sqlite3_finalize(schema)}
        guard sqlite3_step(schema)==SQLITE_ROW else {throw invalid}
        let cols=try prepare("PRAGMA table_info('读秀书签')")
        defer {sqlite3_finalize(cols)}
        var names=Set<String>()
        while sqlite3_step(cols)==SQLITE_ROW { names.insert(column(cols,1).lowercased()) }
        guard names.isSuperset(of:["ssid","marklist"]) else {throw invalid}
        let dxCol=["dxid","dxnumber","DX号"].first{names.contains($0.lowercased())}
        guard !ss.isEmpty || dxCol != nil else {throw ReaderFailure("此库仅支持 SS 号，请选择 SS、DX 对照表。")}
        let key = ss.isEmpty ? dxCol!:"ssid"
        let sql="SELECT ssid,marklist,"+(dxCol ?? "NULL")+" FROM [读秀书签] WHERE "+key+" = ?1 OR "+key+" = ?2 LIMIT 2"
        let stmt=try prepare(sql)
        defer {sqlite3_finalize(stmt)}
        let value=ss.isEmpty ? dx:ss
        try NumberDirectory.validate(ss.isEmpty ? "DX":"SS",value)
        sqlite3_bind_text(stmt,1,value,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        if !ss.isEmpty,let n=Int64(value){sqlite3_bind_int64(stmt,2,n)}
        func next()throws->Bool {
            let rc=sqlite3_step(stmt)
            try Task.checkCancellation()
            guard rc==SQLITE_ROW || rc==SQLITE_DONE else {throw ReaderFailure("书签库读取失败或记录过大。")}
            return rc==SQLITE_ROW
        }
        guard try next() else {throw ReaderFailure("此库没有匹配记录，请核对书号和来源。")}
        let actual=column(stmt,0),payload=column(stmt,1),actualDX=column(stmt,2)
        try NumberDirectory.validate("SS",actual)
        guard (expectedSS.isEmpty || expectedSS==actual),(ss.isEmpty || ss==actual),
              (dx.isEmpty || actualDX.isEmpty || dx==actualDX) else {throw ReaderFailure("库内 SS、DX 号与本书不符。")}
        guard try !next() else {throw ReaderFailure("同一书号查到多条记录，未合并。请先核对来源。")}
        return Result(ss:actual,text:try decode(Data(payload.utf8),ss:actual,dx:dx.isEmpty ? actualDX:dx))
    }

    final class Remote:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
        // Explicit opt-in only. A placeholder is a complete final path segment,
        // no credentials, extra parameters, or caller-supplied query values.
        static func xmlTemplate(_ value:String)throws->(base:URL,kind:String,query:String?)? {
            guard value.contains("{") || value.contains("}") else {return nil}
            for (kind,names) in [("SS",["ssid","ssNumber"]),("DX",["dxNumber","dxid"])] {
                for name in names {
                    let suffix="?"+name+"={"+kind+"}"
                    guard value.hasSuffix(suffix) else {continue}
                    let base=String(value.dropLast(suffix.count))
                    guard !base.contains("{"),!base.contains("}") else {throw ReaderFailure("服务地址只可包含一个书号占位符。")}
                    return (try validatedURL(base),kind,name)
                }
            }
            let base=String(value.dropLast(5))
            guard value.hasSuffix("/{SS}") || value.hasSuffix("/{DX}"),
                  !base.contains("{"),!base.contains("}"),!base.hasSuffix("/") else {
                throw ReaderFailure("XML 服务须以 /{SS}、/{DX}、?ssid={SS} 或 ?dxNumber={DX} 结尾。")
            }
            return (try validatedURL(base),value.hasSuffix("/{SS}") ? "SS":"DX",nil)
        }
        static func configuration(_ value:String)throws->String {
            if try xmlTemplate(value) != nil {return value}
            return try endpoint(value).absoluteString
        }
        private static func validatedURL(_ base:String)throws->URL {
            guard let u=URLComponents(string:base),let host=u.host,!host.isEmpty,u.user==nil,u.password==nil,u.query==nil,u.fragment==nil,
                  u.scheme=="https" || (u.scheme=="http" && ["127.0.0.1","localhost"].contains(host)),
                  let url=u.url else {throw ReaderFailure("请输入授权服务的 HTTPS 地址，不含账号、密码、参数或片段。")}
            return url
        }
        static func endpoint(_ base:String)throws->URL {
            let url=try validatedURL(base)
            return url.lastPathComponent=="bookmark" ? url:url.appendingPathComponent("bookmark")
        }
        func fetch(_ base:String,ss:String) async throws->Data {
            try NumberDirectory.validate("SS",ss)
            let url=try Self.endpoint(base).appendingPathComponent(ss)
            return try await read(URLRequest(url:url),form:false)
        }

        // Same single-SSID public form as the website. No credentials, retries,
        // service discovery, automatic fallback or batch requests.
        static func formRequest(_ ss:String)throws->URLRequest {
            try NumberDirectory.validate("SS",ss)
            var request=URLRequest(url:URL(string:"https://wbfan.site/duxiu/bookmark/api/bookmark")!)
            request.httpMethod="POST"
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody=try JSONEncoder().encode(["ssid":ss])
            return request
        }
        static func formResult(_ data:Data,ss:String)throws->Result {
            struct Response:Decodable {
                struct Entry:Decodable {let ssid:String,text:String}
                struct Quota:Decodable {let remaining:Int?}
                let result:Entry
                let quota:Quota?
            }
            guard data.count<=limit,let parsed=try? JSONDecoder().decode(Response.self,from:data),
                  parsed.result.ssid==ss else {throw ReaderFailure("WBFan 未返回同一 SS 的有效结果。")}
            let text=parsed.result.text.replacingOccurrences(of:"\u{feff}",with:"")
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw ReaderFailure("WBFan 返回空白目录。")
            }
            let value=text.contains("|") ? try NativeDirectory.parse(Data(text.utf8),xml:false):try NumberDirectory.parseText(text)
            return Result(ss:ss,text:value,remaining:parsed.quota?.remaining.flatMap{$0>=0 ? $0:nil})
        }
        func submit(_ ss:String) async throws ->Result {
            let request=try Self.formRequest(ss)
            let data=try await read(request,form:true)
            return try Self.formResult(data,ss:ss)
        }
        fileprivate func read(_ request:URLRequest,form:Bool) async throws ->Data {
            let config=URLSessionConfiguration.ephemeral
            config.urlCache=nil;config.httpCookieStorage=nil;config.urlCredentialStorage=nil
            config.timeoutIntervalForResource=25;config.timeoutIntervalForRequest=15
            let session=URLSession(configuration:config,delegate:self,delegateQueue:nil)
            defer {session.invalidateAndCancel()}
            let (stream,response)=try await session.bytes(for:request)
            guard let http=response as? HTTPURLResponse else {throw ReaderFailure("书签服务响应无效。")}
            if form,http.statusCode != 200 {
                switch http.statusCode {
                case 404:throw ReaderFailure("WBFan 未找到这本书的书签。请核实 SS 号或改用其他来源。")
                case 429:throw ReaderFailure("WBFan 已限制查询次数，请在额度恢复后再使用。")
                case 401,403,300..<400:throw ReaderFailure("WBFan 要求验证或跳转，本次查询已停止。")
                default:throw ReaderFailure("WBFan 服务暂不可用（HTTP \(http.statusCode)），尚不能判断本书是否有目录。")
                }
            }
            switch http.statusCode {
            case 200:break
            case 404:throw ReaderFailure("服务未找到书签或服务地址有误。")
            case 401,403:throw ReaderFailure("此服务需要授权，未读取目录。")
            case 300..<400:throw ReaderFailure("服务要求跳转，已停止查询。")
            default:throw ReaderFailure("书签服务暂不可用（HTTP \(http.statusCode)）。")
            }
            var data=Data()
            for try await b in stream {
                guard data.count<limit else {throw ReaderFailure("书签记录超过 2 MB。")}
                data.append(b)
            }
            return data
        }
    }
}

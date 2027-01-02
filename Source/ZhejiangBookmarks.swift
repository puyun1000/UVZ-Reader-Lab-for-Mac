import Foundation
import CoreFoundation

/// One directory entry read from the book's detail page inside the reader's
/// own authenticated Zhejiang Library session. Depth is 0-based.
struct ZhejiangDirectoryRow: Equatable {
    let title: String
    let depth: Int
    let page: Int
}

struct ZhejiangDirectoryResult {
    let ssid: String
    let rows: [ZhejiangDirectoryRow]
    let text: String
    var note: String = ""
}

/// Validates and normalizes directory rows without inventing pages or levels.
enum ZhejiangBookmarkCodec {
    static func ssid(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^[0-9]{8}$", options: .regularExpression) != nil else {
            throw ReaderFailure("请填写8位数字SS号。")
        }
        return value
    }

    // Reject bad targets as a unit. Dropping a parent or clamping a page
    // would silently change where the remaining tree points.
    static func rows(from payload: Any?) throws -> [ZhejiangDirectoryRow] {
        guard let root = payload as? [String: Any],
              let raw = root["rows"] as? [[String: Any]] else {return []}
        guard raw.count<=10000 else {throw ReaderFailure("目录超过一万项，未截取部分目录。")}
        func integer(_ value:Any?) -> Int? {
            if let number=value as? NSNumber {
                guard CFGetTypeID(number) != CFBooleanGetTypeID() else {return nil}
                return Int(number.stringValue)
            }
            return (value as? String).flatMap(Int.init)
        }
        var result=[ZhejiangDirectoryRow](), bytes=0
        for (i,item) in raw.enumerated() {
            let invalid=ReaderFailure("第 \(i+1) 项的标题、层级或页码无效，未导入部分目录。")
            guard let source=item["title"] as? String,let depth=integer(item["depth"]),
                  let page=integer(item["page"]),(0...99999).contains(page),
                  (0...32).contains(depth),depth<=(result.last?.depth ?? -1)+1 else {throw invalid}
            let title=source.components(separatedBy:.controlCharacters).joined(separator:" ")
                .replacingOccurrences(of:"\u{00a0}",with:" ")
                .replacingOccurrences(of:"|",with:"｜")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            guard !title.isEmpty,title.count<=1000 else {throw invalid}
            bytes+=title.utf8.count+depth+1+(page==0 ? 0:String(page).count+1)
            guard bytes<=2097153 else {throw ReaderFailure("目录超过 2 MB，未截取部分目录。")}
            result.append(ZhejiangDirectoryRow(title:title.replacingOccurrences(of:" +",with:" ",options:.regularExpression),depth:depth,page:page))
        }
        return result
    }

    /// Rebuilds the five-field bookmark record understood by
    /// `OnlineReferenceClient.directoryText`: title | path | page | reserved | type.
    static func archiveLines(_ rows: [ZhejiangDirectoryRow]) -> String {
        rows.map { row in
            let path = String(repeating: "01", count: row.depth + 1)
            let type = row.page > 0 ? 6 : 0
            return "\(row.title)|\(path)|\(row.page)|0|\(type)"
        }.joined(separator: "\n")
    }

    static func directoryText(_ rows: [ZhejiangDirectoryRow]) -> String {
        rows.map { String(repeating:"\t",count:$0.depth)+$0.title+($0.page>0 ? "\t"+String($0.page):"") }.joined(separator:"\n")
    }
}

/// Read the native records as supplied. In particular, a title ending in a
/// number must not pass through the OCR cleanup rules.
final class NativeDirectory: NSObject, XMLParserDelegate {
    private var lines=[String]()
    private var invalid=false
    private var depth=0
    private var ids=Set<String>()
    private var gradeOnly:Bool?
    private var hasGrade:Bool?
    private var nonzeroInsertions=0
    private var needsChild:Int?
    private var gradeParents=[String]()
    private var parents=[String]()
    private var openNodes=[(depth:Int,id:String,level:Int)]()
    private var identity=Identity()
    private var identityFailure:Error?

    // A missing identifier leaves the file subject to manual verification.
    // Once an identifier occurs, later rows and aliases must agree with it.
    private struct Identity {
        var ss="",dx=""
        mutating func check(_ fields:[String:Any]) throws {
            for (name,raw) in fields {
                let key=name.lowercased()
                let isSS=key=="ssid" || key=="ssnumber"
                guard isSS || key=="dxid" || key=="dxnumber" else {continue}
                let kind=isSS ? "SS":"DX"
                let value:String
                if let text=raw as? String {value=text.trimmingCharacters(in:.whitespaces)}
                else if isSS,let n=raw as? Int {value=String(n)}
                else {throw ReaderFailure("目录中的 "+kind+" 号格式不完整，请核对原始书号。")}
                try NumberDirectory.validate(kind,value)
                let expected=isSS ? ss:dx
                guard expected.isEmpty || expected==value else {
                    throw ReaderFailure("目录中的 "+kind+" 号与本书或其他目录项不一致，未导入。")
                }
                if isSS {ss=value} else {dx=value}
            }
        }
    }

    // A chapter range is a printed page interval, not a pair of physical pages.
    static func jsonDirectory(_ bytes:Data,expectedDX:String?=nil,expectedSS:String="")throws->String {
        let invalid=ReaderFailure("没有取得完整的超星 JSON 目录，请检查登录、书号及目录格式。")
        guard bytes.count<=2_097_152,
              let rows=(try? JSONSerialization.jsonObject(with:bytes)) as? [[String:Any]],
              (1...10000).contains(rows.count) else {throw invalid}
        var identity=Identity(ss:expectedSS,dx:expectedDX ?? "")
        return try rows.map { row in
            try identity.check(row)
            guard let title=row["content"] as? String,let raw=row["page"] as? String else {throw invalid}
            let range=raw.components(separatedBy:"-").map{$0.trimmingCharacters(in:.whitespaces)}
            guard range.count<=2,range.allSatisfy({RecordIDs.digits($0,1...5)}),
                  let start=Int(range[0]),start>0,(Int(range.last!) ?? 0)>=start else {throw invalid}
            return try format(title,level:0,page:start,type:6)
        }.joined(separator:"\n")
    }

    static func parse(_ bytes:Data,xml:Bool,pages:[BookPage]=[],expectedSS:String="",expectedDX:String="") throws -> String {
        guard bytes.count<=2_097_152 else {throw ReaderFailure("目录超过 2 MB，请先核对来源。")}
        if !xml {
            let rows=try BookArchive.contentsText(bytes,pages:pages).replacingOccurrences(of:"\u{feff}",with:"").components(separatedBy:.newlines).filter{!$0.trimmingCharacters(in:.whitespaces).isEmpty}
            guard !rows.isEmpty,rows.count<=10000 else {throw ReaderFailure("电子目录为空或超过一万条。")}
            var previous = -1
            return try rows.map { line -> String in
                let fields=BookArchive.directoryFields(line,editable:true)
                guard fields.count>=5,let n=Int(fields[2]),let t=Int(fields[4]),fields[1].count%2==0,
                      !fields[1].isEmpty,fields[1].count<=66 else {throw ReaderFailure("电子目录中存在不完整的五段记录。")}
                let level=fields[1].count/2-1
                guard level<=previous+1,fields[1].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
                    throw ReaderFailure("目录层级跳号或路径格式异常，未导入。")
                }
                previous=level
                return try format(fields[0],level:level,page:n,type:t)
            }.joined(separator:"\n")
        }
        return try parseXML(bytes,expectedSS:expectedSS,expectedDX:expectedDX).text
    }

    // Online XML must identify the requested edition in the response itself.
    // A manually chosen file can still be reviewed when it has no identifiers.
    static func parseXML(_ bytes:Data, expectedSS:String, expectedDX:String,
                         onlineKind:String?=nil) throws -> (text:String,ss:String,insertions:Int) {
        guard bytes.count<=2_097_152 else {throw ReaderFailure("目录超过 2 MB，请先核对来源。")}
        guard let source=BookArchive.legacyText(bytes),!source.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !source.localizedCaseInsensitiveContains("<!ENTITY") else {throw ReaderFailure("无法读取该目录 XML 的编码或文档声明。")}
        let utf8=source.replacingOccurrences(of:#"^\s*<\?xml[^>]*\?>"#,with:"",options:.regularExpression)
        let reader=NativeDirectory()
        if onlineKind==nil {reader.identity=Identity(ss:expectedSS,dx:expectedDX)}
        let parser=XMLParser(data:Data(utf8.utf8))
        parser.shouldResolveExternalEntities=false
        parser.delegate=reader
        let parsed=parser.parse()
        if let error=reader.identityFailure {throw error}
        guard parsed,parser.parserError==nil,!reader.invalid,reader.needsChild==nil,!reader.lines.isEmpty else {
            throw ReaderFailure("未能完整解析超星 XML 目录，请核对标题、层级和页号。")
        }
        if let onlineKind {
            let ids=reader.identity
            guard !ids.ss.isEmpty,expectedSS.isEmpty || expectedSS==ids.ss else {
                throw ReaderFailure("XML 服务未返回可核实的同册 SS 号。")
            }
            guard (onlineKind != "DX" || !ids.dx.isEmpty),
                  expectedDX.isEmpty || (onlineKind=="SS" && ids.dx.isEmpty) || ids.dx==expectedDX else {
                throw ReaderFailure("XML 服务未返回可核实的同册 DX 号。")
            }
        }
        return (reader.lines.joined(separator:"\n"),reader.identity.ss,reader.nonzeroInsertions)
    }

    static func format(_ raw:String,level:Int,page:Int,type:Int)throws->String {
        let title=raw.replacingOccurrences(of:"|",with:"｜").components(separatedBy:.controlCharacters).joined(separator:" ").trimmingCharacters(in:.whitespaces)
        guard !title.isEmpty,title.count<=1000,(0...32).contains(level),(0...99999).contains(page),
              (type==0 && page==0) || (1...PageKey.prefixes.count).contains(type) else {
            throw ReaderFailure("目录标题、页号或类型超出支持范围。")
        }
        let target=type==0 ? "" : "\t"+PageKey.prefixes[type-1]+String(page)
        return String(repeating:"\t",count:level)+title+target
    }

    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,
                qualifiedName:String?,attributes fields:[String:String]) {
        depth+=1
        guard depth<64,lines.count<10000 else {invalid=true;parser.abortParsing();return}
        do {try identity.check(fields)} catch {
            identityFailure=error;invalid=true;parser.abortParsing();return
        }
        guard fields["Caption"] != nil || fields["PageNumber"] != nil else {return}
        let rawPage=(fields["PageNumber"] ?? "").trimmingCharacters(in:.whitespaces)
        guard let title=fields["Caption"],let n=Int(rawPage.isEmpty ? "0":rawPage) else {
            invalid=true;parser.abortParsing();return
        }
        // Grade is a path of 2-character components in compatible DAT-style
        // exports. Do not infer a level or a page offset from an unverified InsertPage.
        let identifier=fields["id"] ?? fields["ID"]
        let grade=fields["Grade"] ?? fields["grade"]
        if let raw=fields["InsertPage"] ?? fields["insertpage"],!raw.isEmpty,Int(raw) != 0 {
            nonzeroInsertions+=1
        }
        let useGrade=identifier==nil
        guard hasGrade==nil || hasGrade==(grade != nil) else {invalid=true;parser.abortParsing();return}
        hasGrade=grade != nil
        guard gradeOnly==nil || gradeOnly==useGrade else {invalid=true;parser.abortParsing();return}
        gradeOnly=useGrade
        var gradeDepth:Int?
        if let grade {
            let g=Array(grade.utf8)
            guard (2...66).contains(g.count),g.count%2==0,
                  g.allSatisfy({(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)}) else {
                invalid=true;parser.abortParsing();return
            }
            let d=g.count/2-1
            guard d<=gradeParents.count,d==0 || String(grade.dropLast(2))==gradeParents[d-1] else {
                invalid=true;parser.abortParsing();return
            }
            gradeParents.removeLast(gradeParents.count-d);gradeParents.append(grade)
            gradeDepth=d
        }
        guard let key=identifier ?? grade,!key.isEmpty,ids.insert(key).inserted else {
            invalid=true;parser.abortParsing();return
        }
        let path=key.components(separatedBy:"-")
        // Some catalogs express hierarchy through XML containment. A flat
        // record must still specify the complete chain of preceding IDs.
        let nested=openNodes.last
        let derived=path.count==1 ? (nested.map{$0.level+1} ?? 0) : path.count-1
        let level=gradeDepth ?? derived
        guard (nested==nil && path.count==1) || derived==level else {invalid=true;parser.abortParsing();return}
        guard level<=32,level<=parents.count,!path.contains(""),
              nested==nil || nested!.level+1==level,
              path.count==1 || path.dropLast().joined(separator:"-")==parents[level-1],
              nested==nil || parents[level-1]==nested!.id else {
            invalid=true;parser.abortParsing();return
        }
        parents.removeLast(parents.count-level)
        parents.append(key)
        openNodes.append((depth,key,level))
        // A zero without a page type is a section heading.
        guard needsChild==nil || level>needsChild! else {invalid=true;parser.abortParsing();return}
        var type=fields["PageType"].map{Int($0) ?? -1} ?? (n==0 ? 0:6)
        needsChild=rawPage.isEmpty ? level:nil
        if rawPage.isEmpty,type==6 {type=0}
        guard let line=try? Self.format(title,level:level,page:n,type:type) else {
            invalid=true;parser.abortParsing();return
        }
        lines.append(line)
    }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
        if openNodes.last?.depth==depth {openNodes.removeLast()}
        depth-=1
    }
}

extension CatalogPage {
    /// Reads visible table-of-contents entries from a book detail page. The
    /// script never logs in, submits forms, or follows links; it only reports
    /// what the reader's authorized session already displays.
    static let directory = #"""
    (() => {
      const visible = el => !!el && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden' && getComputedStyle(el).display !== 'none';
      const clean = s => (s || '').replace(/\u00a0/g, ' ').replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/[ \t]+/g, ' ').trim();
      if (document.querySelector('input[type=password]') && Array.from(document.querySelectorAll('input[type=password]')).some(visible)) return {state:'login',rows:[]};
      if (!/\/bookDetail\.jsp$/i.test(location.pathname || '')) return {state: 'notdetail', rows: []};
      const bodyText = document.body ? (document.body.innerText || '') : '';
      if (/系统登录|请使用账号进行登录|会话已过期|登录已失效/.test(bodyText.slice(0, 800))) return {state: 'login', rows: []};
      if (/访问过于频繁|访问频繁|操作频繁|安全验证|请输入验证码|拖动滑块|访问异常|请完成验证/.test(bodyText.slice(0, 1500))) return {state: 'verify', rows: []};
      const noise = /^(?:首页|上一页|下一页|末页|返回|登录|注册|收藏|分享|购买|试读|阅读|目录|展开|收起|更多|相关推荐|图书详情|版权声明|帮助|客服)$/;
      const skipTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'SELECT', 'OPTION', 'TEXTAREA', 'INPUT', 'BUTTON']);
      const blockTags = ['LI', 'DD', 'DT', 'TR', 'P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'DIV'];
      const blockSel = blockTags.join(',').toLowerCase();
      const parseLine = (raw, allowBare) => {
        const text = clean(raw);
        if (!text || noise.test(text)) return null;
        const m = text.match(/^(.*?)(?:[\s.．·…⋯\-—_]+)[（(]?([0-9]{1,5})[）)]?\s*$/);
        if (m) {
          const title = clean(m[1]).replace(/[\s.．·…⋯\-—_]+$/, '');
          if (title.length >= 1 && !/^[0-9]+$/.test(title)) return {title, page: Number(m[2])};
        }
        if (allowBare && /^(?:第[0-9０-９一二三四五六七八九十百千零〇两]+[章节篇部卷回集]|Chapter\s+\d+|(?:序|序言|前言|后记|跋|附录|参考文献|索引|致谢|绪论|导论|结语)(?:\s|$|：|:))/.test(text)) {
          return {title: text, page: 0};
        }
        return null;
      };
      const scanDoc = doc => {
        const root = doc.body;
        if (!root) return [];
        const isOurs = el => visible(el) && !skipTags.has(el.tagName) && !el.closest('script,style,noscript,select,option,textarea,button');
        const styleOf = el => {
          const view = doc.defaultView || window;
          const cs = view.getComputedStyle(el);
          return (parseFloat(cs.paddingLeft) || 0) + (parseFloat(cs.marginLeft) || 0);
        };
        const collectFrom = (container, allowBare) => {
          const blocks = Array.from(container.querySelectorAll(blockSel)).filter(el => {
            if (!isOurs(el)) return false;
            if (Array.from(el.children).some(child => blockTags.includes(child.tagName))) return false;
            return clean(el.innerText).length > 0;
          });
          const indents = blocks.map(styleOf);
          const base = indents.reduce((a,b)=>Math.min(a,b),Infinity);
          const out = [];
          blocks.forEach((el, i) => {
            el.innerText.split(/\r?\n+/).forEach(line => {
              const parsed = parseLine(line, allowBare);
              if (!parsed) return;
              let depth = 0;
              if (indents[i] > 0) depth = Math.max(0, Math.round((indents[i] - base) / 16));
              let nesting = 0, p = el.parentElement;
              while (p && p !== container && nesting < 35) {
                if (/^(UL|OL|DL|TABLE|TBODY)$/.test(p.tagName)) nesting += 1;
                p = p.parentElement;
              }
              if (nesting > 0) depth = Math.max(depth, nesting - 1);
              // Decorative margins are not evidence for skipping levels.
              depth = Math.min(depth,out.length ? out[out.length-1].depth+1 : 0);
              out.push({title: parsed.title, page: parsed.page, depth});
            });
          });
          return out;
        };
        const headingRe = /^(?:图书目录|圖書目錄|本书目录|本書目錄|全书目录|目\s*[录錄]|目次)$/;
        const containers = Array.from(root.querySelectorAll('[id],[class],[role="tabpanel"]'))
          .filter(el => isOurs(el) && /(?:^|[ _-])(?:toc|mulu|bookDirectory|bookContents|catalogList)(?:$|[ _-])/i.test(el.id+' '+el.className));
        const headings = Array.from(root.querySelectorAll('h1,h2,h3,h4,h5,h6,dt,div,span,p,li,strong,b,td,th,a'))
          .filter(el => isOurs(el) && el.children.length <= 2 && headingRe.test(clean(el.innerText)));
        for (const h of headings) {
          const controlled = h.getAttribute('aria-controls') || (h.getAttribute('href') || '').match(/^#([\w-]+)$/)?.[1];
          if (controlled) containers.push(doc.getElementById(controlled));
          containers.push(h.nextElementSibling);
          if (h.parentElement && headingRe.test(clean(h.parentElement.innerText))) containers.push(h.parentElement.nextElementSibling);
        }
        for (const box of containers) {
          if (!box || !isOurs(box) || box.closest('nav,header,footer') || box.querySelector('form') || /^(?:相关推荐|相关图书|猜你喜欢|推荐阅读)/.test(clean(box.innerText))) continue;
          let rows = collectFrom(box,true);
          if (!rows.length) rows = box.innerText.split(/\r?\n+/).map(t=>parseLine(t,true)).filter(Boolean)
              .map(r=>({...r,depth:0}));
          if (rows.length) return rows;
        }
        return [];
      };
      const docs = [document];
      for (const frame of document.querySelectorAll('iframe')) {
        if (!visible(frame)) continue;
        try { if (frame.contentDocument && frame.contentDocument.body) docs.push(frame.contentDocument); } catch (e) {}
      }
      let rows = [];
      for (const doc of docs) {
        rows = scanDoc(doc);
        if (rows.length) break;
      }
      // Preserve repeated labels in distinct branches and flag oversized
      // results instead of silently importing a prefix.
      if(rows.length>10000 || rows.some(row=>Array.from(row.title).length>1000))return {state:'oversize',rows:[]};
      return rows.length ? {state: 'directory', rows} : {state: 'none', rows: []};
    })()
    """#
}

extension CatalogPage {

    // An accessible tree must identify its book, headings and body page numbers.
    // Reject virtualized, collapsed or ambiguous lists, including recommendations.
    static let visibleBookTree = #"""
    (() => {
      const visible=e=>e.getClientRects().length>0 && getComputedStyle(e).visibility==='visible';
      const trees=Array.from(document.querySelectorAll('[role=tree]')).filter(e=>
        visible(e)&&/^(?:图书|圖書|本书|本書|全书|全書)?目[录錄]$/.test((e.getAttribute('aria-label')||'').trim()) &&
        !e.closest('nav,header,footer,aside[aria-label*=推荐]'));
      if(!trees.length)return null;
      if(trees.length!==1)return {state:'ambiguous'};
      const tree=trees[0];
      if(tree.matches('[aria-busy=true],[aria-expanded=false]')||tree.querySelector('[aria-expanded=false],[aria-busy=true],[role=tree]'))return null;
      for(const e of [tree,...tree.querySelectorAll('[data-ssid],[data-dxnumber],[data-dxid]')]){
        for(const [name,id] of [['data-ssid',ss],['data-dxnumber',dx],['data-dxid',dx]])
          if(e.hasAttribute(name)&&e.getAttribute(name)!==id)return {state:'conflict'};
      }
      const nodes=Array.from(tree.querySelectorAll('[role=treeitem]'));
      if(nodes.length<1||nodes.length>10000)return null;
      const containers=new Map();
      const rows=[];
      for(const el of nodes){
        if(!visible(el) || el.closest('[aria-hidden=true]'))return null;
        let level=1;
        for(let p=el.parentElement;p && p!==tree;p=p.parentElement){
          if(p.matches('[role=treeitem]'))level++;
        }
        const depth=el.hasAttribute('aria-level') ? Number(el.getAttribute('aria-level'))-1 : level-1;
        if(level>1 && depth!==level-1)return null;
        const label=el.getAttribute('aria-label')||'';
        const title=(label||(!el.querySelector('[role=treeitem],[role=group]') ? el.innerText:'')).trim();
        const page=el.getAttribute('data-body-page')||'';
        if(!title||Array.from(title).length>1000||!Number.isInteger(depth)||depth<0||depth>32||
           depth>(rows.length ? rows[rows.length-1].depth+1:0)||!/^(?:0|[1-9]\d{0,4})?$/.test(page))return null;
        const prior=rows[rows.length-1];
        if(prior && prior.page===0 && depth!==prior.depth+1)return null;
        if(el.hasAttribute('aria-setsize')){
          const parent=el.parentElement;
          if(!containers.has(parent))containers.set(parent,parent.querySelectorAll(':scope > [role=treeitem]').length);
          if(Number(el.getAttribute('aria-setsize'))!==containers.get(parent))return null;
        }
        rows.push({title,depth,page:Number(page)});
      }
      return rows[rows.length-1].page===0 ? null : {rows};
    })()
    """#

    // Use only the catalog link published by this book in its current
    // authorized origin. Never synthesize parameters or change hosts.
    static let catalogXML = #"""
    const tree=document.querySelector('#ztree[param]');
    if(!tree)return null;
    const url=new URL(tree.getAttribute('param'),location.href);
    if(url.origin!==location.origin||url.protocol!=='https:'||url.username||url.password||
        !/\/cat\/cat2xml\.dll$/i.test(url.pathname)||!url.search)return null;
    const control=new AbortController();
    const timer=setTimeout(()=>control.abort(),8000);
    try {
        const response=await fetch(url,{credentials:'same-origin',redirect:'error',signal:control.signal});
        if([401,403,429].includes(response.status))return 'denied';
        if(response.status===204 || response.status===404 || response.status===410)return null;
        if(!response.ok)return 'unavailable';
        if(Number(response.headers.get('Content-Length'))>2097152)return 'oversize';
        const reader=response.body.getReader();
        const chunks=[];
        let total=0;
        for(;;) {
            const {done,value}=await reader.read();
            if(done)break;
            total+=value.length;
            if(total>2097152){await reader.cancel();return 'oversize'}
            for(let i=0;i<value.length;i+=8192)chunks.push(String.fromCharCode(...value.subarray(i,i+8192)));
        }
        return total ? btoa(chunks.join('')) : null;
    } catch {return 'unavailable'} finally {clearTimeout(timer)}
    """#
    static let sameLibraryBook = #"""
    const ids=new URL(location.href).searchParams;
    let found=false;
    for(const [name,expected] of [['dxid',dx],['dxnumber',dx],['ssid',ss]]) {
        const values=Array.from(ids).filter(([key])=>key.toLowerCase()===name).map(([,v])=>v);
        for(const item of document.querySelectorAll('input[type=hidden][name],input[type=hidden][id]')) {
            if([item.name,item.id].some(k=>k.toLowerCase()===name))values.push(item.value);
        }
        for(const value of values){if(value!==expected)return false;found=true}
    }
    return found;
    """#
    static let readerState = #"""
    (() => {
      const visible=e=>e.getClientRects().length && getComputedStyle(e).visibility!=='hidden';
      if(Array.from(document.querySelectorAll('input[type=password]')).some(visible) ||
          /登录已失效|会话已过期|安全验证|请输入验证码|拖动滑块|访问过于频繁|请完成验证/.test((document.body?.innerText||'').slice(0,1500)))return 'verify';
      if(document.querySelector('#ztree[param]'))return 'tree';
      if(document.readyState==='complete' && Array.from(document.querySelectorAll('[role=tree]')).some(e=>visible(e)&&/目[录錄]$/.test((e.getAttribute('aria-label')||'').trim())))return 'directory';
      if(document.readyState==='complete' && document.querySelector('#pageinfo,[role=tree]'))return 'viewer';
      return 'waiting';
    })()
    """#
    static let openDirectoryReader = #"""
    const entries=Array.from(document.links).filter(a=>{
        if(!a.getClientRects().length||getComputedStyle(a).visibility==='hidden'||
           !/^(目录页|目錄頁|全文阅读|全文閱讀|在线阅读|線上閱讀|電子全文|电子全文|试读|試讀|在线试读|線上試讀)$/.test(a.innerText.trim()))return false;
        let u;try{u=new URL(a.href)}catch{return false}
        if(u.origin!==location.origin||u.protocol!=='https:'||u.username||u.password||u.port||
           !/\/readDetail\.jsp$/i.test(u.pathname))return false;
        const ids=Array.from(u.searchParams).filter(([key])=>/^(?:dxNumber|dxid)$/i.test(key));
        const books=Array.from(u.searchParams).filter(([key])=>/^(?:ssid|ssNumber)$/i.test(key));
        return ids.length===1 && ids[0][1]===dx && books.length<=1 && books.every(([,v])=>v===ss);
    });
    const link=entries.find(e=>/全文|阅读|閱讀/.test(e.innerText)) || entries[0];
    if(!link)return false;
    link.click();return true;
    """#
}

extension CatalogPage {
    // Use only the book tab's visible “目次” and “在结果中检索” controls.
    // A hit list is not a native tree. Never request hidden rows or infer depth.
    static let chapterSearch = #"""
    const shown=e=>e&&e.getClientRects().length&&getComputedStyle(e).visibility==='visible';
    const all=(p,s)=>Array.from(p.querySelectorAll(s)).filter(shown);
    if(!document.body||document.readyState==='loading')return {state:'wait'};
    if(all(document,'input[type=password],input[autocomplete=one-time-code]').length||
       /访问频繁|安全验证|请输入验证码|拖动滑块|访问异常|请完成验证|登录已失效/.test(document.body.innerText.slice(0,1200)))return {state:'verify'};
    const field=document.querySelector('#slt6'),input=document.querySelector('#topsw');
    if(!shown(field)||!shown(input)||field.type!=='radio'||input.type!=='text'||
       !/^目次$/.test(field.closest('label')?.innerText.trim()||''))return {state:'unsupported'};
    const same=(a,file)=>{
      let u;try{u=new URL(a.href)}catch{return false}
      if(u.protocol!=='https:'||u.origin!==location.origin||u.username||u.password||!u.pathname.endsWith('/'+file+'.jsp'))return false;
      const ids=[...u.searchParams].filter(([key])=>/^(dxNumber|dxid)$/i.test(key));
      return ids.length===1&&ids[0][1]===dx;
    };
    if(!begin&&(!field.checked||input.value.trim()!==keyword))return {state:'mismatch'};
    const links=all(document,'dt.books-title a[href]').filter(a=>same(a,'bookDetail')&&/^《.+》$/.test(a.innerText.trim()));
    if(links.length!==1)return {state:links.length?'mismatch':'empty'};
    const book=links[0].closest('dl');
    if(!book||all(book,'dt.books-title').length!==1||
       all(book,'a[href*="bookDetail.jsp"]').some(a=>!a.closest('.catalog-wrap')&&/bookDetail\.jsp$/i.test(a.pathname)&&!same(a,'bookDetail')))return {state:'mismatch'};
    if(begin){
      const within=all(document,'a').filter(x=>x.innerText.trim()==='在结果中检索');
      if(within.length!==1||field.disabled||input.disabled)return {state:'unsupported'};
      if(!field.checked)field.click();
      if(!field.checked)return {state:'unsupported'};
      input.value=keyword;input.dispatchEvent(new Event('input',{bubbles:true}));
      within[0].click();return {state:'submitted'};
    }
    const labels=all(book,'label').filter(l=>/^目录\s*[：:]$/.test(l.innerText.trim()));
    const box=labels[0]?.nextElementSibling;
    if(labels.length!==1||!shown(box)||!box.matches('.flex-1'))return {state:'empty'};
    const preview=all(box,':scope > a[href]').filter(a=>!a.matches('.catalog-more'));
    if(!preview.length||preview.some(a=>!same(a,'goreadqw')))return {state:'mismatch'};
    const more=box.querySelector(':scope > .catalog-more');
    let text=box.innerText;
    if(more){
      const content=box.querySelector('.catalog-wrap .catalog-main__content-bottom');
      if(!shown(content)){
        if(expand&&shown(more)&&/^更多[. …]*$/.test(more.innerText.trim()))more.click();
        return {state:'expanding'};
      }
      // The expanded heading may wrap its same-book link in a JavaScript
      // action. Never invoke it. Compare the visible title and any DX echo.
      const modal=content.closest('.catalog-wrap');
      const headings=all(modal,'.catalog-main__content-header a');
      if(headings.length!==1||headings[0].innerText.trim()!==links[0].innerText.trim())return {state:'mismatch'};
      const echo=Array.from((headings[0].getAttribute('href')||'').matchAll(/[?&](?:dxNumber|dxid)=([0-9]+)/ig),m=>m[1]);
      if(echo.length!==1||echo[0]!==dx)return {state:'mismatch'};
      text=content.innerText;
    }
    if(text.length>100000)return {state:'invalid'};
    const rows=[];
    for(const line of text.trim().split(/\n+/)){
      const m=line.trim().match(/^第\s*([1-9]\d{0,4})\s*页\s*(.+)$/);
      if(!m||m[2].length>500||/[|\t]|(?:\.{3}|…)$/.test(m[2]))return {state:'invalid'};
      rows.push({title:m[2].trim(),page:Number(m[1]),depth:0});
    }
    // A modal must contain the same leading hits as this book's visible links.
    const key=t=>t.replace(/\s+/g,'');
    if(rows.length>200||preview.some((a,i)=>!rows[i]||key(a.innerText)!==key(rows[i].title)||
        key(a.previousElementSibling?.innerText||'')!=='第'+rows[i].page+'页'))return {state:'mismatch'};
    if(more)box.querySelector('.catalog__close')?.click();
    return {state:'hits',rows};
    """#
}

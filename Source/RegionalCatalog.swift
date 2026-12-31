import AppKit
import WebKit

enum PublicationRegion:String,CaseIterable {
    case mainland="中国大陆",taiwan="台湾",hongKong="香港",japan="日本",us="美国",uk="英国"
    var places:String {
        switch self {
        case .mainland:return "中国大陆|中國大陸|北京|上海|天津|重庆|重慶|宁波|無錫|无锡|呼和浩特|拉萨|乌鲁木齐|银川|西宁|广州|廣州|深圳|南京|武汉|武漢|成都|杭州|西安|长沙|長沙|合肥|郑州|鄭州|苏州|蘇州|沈阳|瀋陽|福州|济南|濟南|厦门|廈門|桂林|南宁|南寧|昆明|贵阳|貴陽|南昌|海口|兰州|蘭州|石家庄|长春|長春|太原|哈尔滨|青岛|大连|浙江|江苏|广东|河北|福建|山东|四川|云南|湖北|河南|安徽|辽宁|山西|广西|\\b(beijing|shanghai|guangzhou|nanjing)\\b"
        case .taiwan:return "台湾|台灣|臺灣|[臺台][北中南東东]|新北|桃園|桃园|新竹|高雄|花蓮|花莲|彰化|宜蘭|基隆|屏東|嘉義|\\b(taiwan|taipei|kaohsiung|taichung)\\b"
        case .hongKong:return "香港|九龍|九龙|新界|\\b(hong kong|hongkong|kowloon)\\b"
        case .japan:return "日本|東京|东京|(?<!北)京都|大阪|札幌|神戸|横浜|名古屋|仙台|福岡|\\b(japan|tokyo|kyoto|osaka|yokohama)\\b"
        case .uk:return "英国|英國|伦敦|倫敦|\\b(united kingdom|england|london|cambridge,? (?:uk|england)|oxford,? uk)\\b"
        case .us:return "美国|美國|紐約|纽约|波士顿|波士頓|芝加哥|旧金山|舊金山|费城|洛杉矶|\\b(usa|u\\.s\\.a|united states|new york|boston|chicago|los angeles|san francisco|seattle|philadelphia|princeton|berkeley|cambridge,? (?:ma|massachusetts)|washington,? d\\.?c|new haven|baltimore|stanford|minneapolis)\\b"
        }
    }
    var publishers:String {
        switch self {
        case .mainland:return "人民出版社|中国社会科学出版社|中西书局|中華書局北京|中国.*出版社|二十一世纪出版社|中信出版社|中国藏学出版社"
        case .taiwan:return "國立臺灣|國立故宮博物院|新文豐出版|秀威資訊|國立清華大學出版社|聯經出版|联经出版|遠流出版|遠景出版|時報文化|時報出版|麥田出版|五南圖書|三民書局|三民书局|中央研究院|商周出版|臺灣商務"
        case .hongKong:return "香港|中文大學出版社|牛津大學出版社（港|三聯書店（香港"
        case .japan:return "東洋文庫|春秋社|平楽寺書店|平樂寺書店|岩波書店|岩波书店|講談社|新潮社|集英社|小学館|吉川弘文館|平凡社|角川書店|筑摩書房"
        case .uk:return "british library publishing|london university press"
        case .us:return "harvard university press|princeton university press|university of california press|yale university press|mit press|stanford university press|university of chicago press|columbia university press"
        }
    }
    static func infer(_ fields:CatalogRecord.Fields)->(PublicationRegion?,String) {
        var evidence=[(PublicationRegion,String)]()
        var place=fields["出版地",default:""].trimmingCharacters(in:.whitespacesAndNewlines)
        if ["中国","中國","china"].contains(place.lowercased()) {place="中国大陆"}
        let publisher=fields["出版社",default:""]
        for region in allCases {
            if place.range(of:region.places,options:[.regularExpression,.caseInsensitive]) != nil {
                evidence.append((region,"出版地"))
            }
        }
        if !place.isEmpty,evidence.isEmpty {return (nil,"出版地未收录，请指定来源")}
        for region in allCases {
            if publisher.range(of:"(?:\(region.publishers))|^(?:\(region.places))",options:[.regularExpression,.caseInsensitive]) != nil {
                evidence.append((region,"出版社"))
            }
        }
        if let isbn=CatalogRecord.isbn(fields["ISBN"]) {
            let groups:[(PublicationRegion,[String])]=[(.mainland,["9787"]),(.taiwan,["978626","978957","978986"]),(.hongKong,["978962","978988"]),(.japan,["9784"]),(.us,["9798"])]
            for (region,prefixes) in groups where prefixes.contains(where:isbn.hasPrefix) {evidence.append((region,"ISBN"))}
        }
        guard let first=evidence.first else {return (nil,"缺少明确的出版地线索，请指定来源")}
        guard evidence.allSatisfy({$0.0==first.0}) else {return (nil,"出版地区线索冲突，请指定来源")}
        return (first.0,first.0.rawValue+" · 依据"+evidence.map{$0.1}.joined(separator:"、"))
    }
}

enum CatalogSource:String,CaseIterable {
    case automatic="按出版地",zhejiang="读秀 · 浙图",direct="读秀 · 官网",carsi="读秀 · CARSI",nlc="国家图书馆",douban="豆瓣读书",kong="孔夫子旧书网"
    case sanmin="三民书局",taiwan="台湾国图 ISBN",primo="台湾国图馆藏",hk="香港公共图书馆",hkall="香港高校联合目录",ndl="日本国会图书馆",loc="美国国会图书馆",open="Open Library",google="Google 图书"
    case dangdang="当当图书",jd="京东图书"
    var retail:Bool {self == .dangdang || self == .jd}
    var isbnOnly:Bool {self == .google || retail}
    var duxiu:Bool {self == .zhejiang || self == .direct || self == .carsi}
    static func recommendation(_ fields:CatalogRecord.Fields)->(CatalogSource?,String) {
        let (region,note)=PublicationRegion.infer(fields)
        let source:CatalogSource
        switch region {
        case .mainland:
            let hasID=RecordIDs.digits(fields["SS号",default:""],8...8) || RecordIDs.digits(fields["DX号",default:""],6...20)
            source = hasID ? .zhejiang:.nlc
        case .taiwan:source = .taiwan
        case .hongKong:source = .hkall
        case .japan:source = .ndl
        case .uk:source = .open
        case .us:source = CatalogRecord.isbn(fields["ISBN"])==nil ? .loc:.open
        case nil:return (nil,note)
        }
        return (source,note+" → "+source.rawValue)
    }
    func resolve(_ fields:CatalogRecord.Fields)->CatalogSource? {
        self == .automatic ? Self.recommendation(fields).0:self
    }
    func queryURL(_ term:String)->URL? {
        let base:String,items:[(String,String)]
        switch self {
        case .nlc:base="https://meta.nlc.cn/v2/search";items=[("q",term),("searchWay",CatalogRecord.isbn(term)==nil ? "TIT":"ISB")]
        case .douban:base="https://search.douban.com/book/subject_search";items=[("search_text",term)]
        case .kong:base="https://search.kongfz.com/product/";items=[("keyword",term),("actionPath","keyword")]
        case .sanmin:base="https://www.sanmin.com.tw/search";items=[("k",term)]
        case .taiwan:base="https://isbn.ncl.edu.tw/NEW_ISBNNet/";items=[]
        case .primo:base="https://ncltw.primo.exlibrisgroup.com/nde/search";items=[("vid","886NCL_INST:LIB"),("lang","zh-tw"),("query","any,contains,"+term)]
        case .hkall:base="https://julac-cuhk.primo.exlibrisgroup.com/discovery/search";items=[("vid","852JULAC_CUHK:CUHK"),("tab","HKALL"),("search_scope","DiscoveryNetwork"),("lang","zh-tw"),("query","any,contains,"+term)]
        case .hk:base="https://webcat.hkpl.gov.hk/search/query";items=[("term_1",term),("theme","WEB"),("locale","zh_TW")]
        case .ndl:base="https://ndlsearch.ndl.go.jp/search";items=[("cs","bib"),("keyword",term)]
        case .loc:base="https://search.catalog.loc.gov/search";items=[("option","keyword"),("query",term)]
        case .google:return ReferenceSite.google.url(term)
        case .dangdang:return ReferenceSite.dangdang.url(term)
        case .jd:return ReferenceSite.jd.url(term)
        case .open:base="https://openlibrary.org/search";items=[("q",term)]
        case .direct,.carsi:return URL(string:"https://www.duxiu.com/")
        case .zhejiang:return CatalogBrowser.portal
        case .automatic:return nil
        }
        var u=URLComponents(string:base)!
        if !items.isEmpty {u.queryItems=items.map{URLQueryItem(name:$0.0,value:$0.1)};u.percentEncodedQuery=u.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")}
        return u.url
    }
    func isISBNForm(_ url:URL)->Bool {
        guard self == .taiwan,allows(url) else {return false}
        // Foundation's URL.path drops the trailing slash of directory URLs.
        return ["/NEW_ISBNNet","/NEW_ISBNNet/"].contains(url.path(percentEncoded:false))
    }
    func allows(_ u:URL)->Bool {
        guard u.scheme=="https",u.user==nil,u.password==nil,u.port==nil,let host=u.host?.lowercased() else {return false}
        switch self {
        case .google:return host=="books.google.com"
        case .dangdang:return ["search.dangdang.com","product.dangdang.com"].contains(host)
        case .jd:return ["search.jd.com","item.jd.com"].contains(host)
        case .kong:return ["search.kongfz.com","item.kongfz.com","book.kongfz.com","login.kongfz.com","www.kongfz.com"].contains(host)
        case .douban:return ["search.douban.com","book.douban.com","www.douban.com","accounts.douban.com"].contains(host)
        case .loc:return ["search.catalog.loc.gov","catalog.loc.gov","www.loc.gov"].contains(host)
        default:return queryURL("")?.host==host
        }
    }
}
final class SourcePicker:NSPopUpButton {
    init() {
        super.init(frame:.zero,pullsDown:false)
        addItems(withTitles:CatalogSource.allCases.map(\.rawValue))
        setAccessibilityLabel("题录检索来源")
        widthAnchor.constraint(equalToConstant:143).isActive=true
        toolTip="按出版地、出版社及 ISBN 排序，逐站核对与补缺。线索不足时不发起请求。也可直接指定检索平台。"
    }
    required init?(coder:NSCoder){fatalError()}
    private var snapshot:[String:String]?
    func indicate(_ fields:CatalogRecord.Fields) {
        let hints=fields.filter{["出版地","出版社","ISBN","SS号","DX号"].contains($0.key)}
        guard hints != snapshot else {return}
        snapshot=hints
        let (_,note)=CatalogSource.recommendation(hints)
        let region=PublicationRegion.infer(hints).0
        item(at:0)?.title=region.map{"自动 · "+$0.rawValue} ?? "按出版地"
        let order=CatalogSource.automatic.priority(hints).map(\.rawValue)
        toolTip=(order.isEmpty ? note:order.joined(separator:" → "))+"。选择其他来源时只查该站。"
    }
    var source:CatalogSource {
        get {CatalogSource.allCases[max(0,indexOfSelectedItem)]}
        set {selectItem(at:CatalogSource.allCases.firstIndex(of:newValue) ?? 0)}
    }
}

extension CatalogSource {
    @MainActor func search(_ fields:CatalogRecord.Fields,on parent:NSWindow,query:String?=nil,allowSkip:Bool=false,
                           progress:@escaping(String)->Void) async throws ->CatalogHits {
        guard let selected=resolve(fields) else {throw ReaderFailure(Self.recommendation(fields).1)}
        let terms=query.map{[$0]} ?? CatalogHits.terms(fields)
        guard let term=terms.first,!term.isEmpty else {throw ReaderFailure("请填写 ISBN 或书名。")}
        let lookupTerm=SetCatalog.query(term,selected)
        progress(lookupTerm)
        if selected.duxiu {
            return try await CatalogBrowser.shared.search(fields,on:parent,query:query,source:selected,allowSkip:allowSkip,progress:progress)
        }
        if selected.retail {return try await EditionLookup.retail(term,site:selected,parent:parent)}
        if selected == .google {return try await EditionLookup.google(term)}
        if selected == .sanmin {return try await SanminCatalog.search(lookupTerm,fields)}
        if selected == .open,let isbn=CatalogRecord.isbn(term) {
            return try await Self.openLibrary(isbn)
        }
        if selected == .ndl {
            do {
                let hits=try await NDLFeed.search(lookupTerm)
                if !hits.records.isEmpty {return hits}
            } catch is CancellationError {throw CancellationError()}
            catch SiteBrowser.AccessIssue.unavailable {throw SiteBrowser.AccessIssue.unavailable}
            catch {try Task.checkCancellation()}
        }
        return try await SiteBrowser.worker(selected).lookup(selected,term:lookupTerm,parent:parent,fields:fields)
    }
    static func cancel(_ parent:NSWindow) {
        CatalogBrowser.shared.cancel(parent);SiteBrowser.cancelAll(parent)
    }
    @MainActor private static var lastOpen=Date.distantPast
    @MainActor private static func openLibrary(_ isbn:String) async throws ->CatalogHits {
        let wait=1.2+lastOpen.timeIntervalSinceNow
        if wait>0 {try await Task.sleep(nanoseconds:UInt64(wait*1e9))}
        try Task.checkCancellation()
        lastOpen=Date()
        let url=URL(string:"https://openlibrary.org/api/books?bibkeys=ISBN:"+isbn+"&format=json&jscmd=data")!
        var request=URLRequest(url:url,timeoutInterval:18)
        request.setValue("UVZReaderLab/0.39 (https://github.com/puyun1000/UVZ-Reader-Lab-for-Mac)",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await URLSession.shared.data(for:request)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,response.url?.host=="openlibrary.org",data.count<2_000_000,
              let root=try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw ReaderFailure("Open Library 暂未返回可用题录。")}
        guard let item=root["ISBN:"+isbn] as? [String:Any],let title=item["title"] as? String else {return CatalogHits(records:[])}
        let ids=item["identifiers"] as? [String:Any]
        let numbers=["isbn_13","isbn_10"].flatMap{ids?[$0] as? [String] ?? []}.compactMap{CatalogRecord.isbn($0)}
        guard numbers.contains(isbn) else {throw ReaderFailure("Open Library 返回的版本与 ISBN 不一致。")}
        func names(_ key:String)->[String] {(item[key] as? [[String:Any]] ?? []).compactMap{$0["name"] as? String}}
        var fields=["书名":title,"ISBN":isbn,"作者":names("authors").joined(separator:"，"),"主题词":names("subjects").prefix(10).joined(separator:"；")]
        fields["摘要"]=(item["description"] as? String) ?? (item["description"] as? [String:Any])?["value"] as? String
        if let sub=item["subtitle"] as? String,!sub.isEmpty {fields["书名"]=title+": "+sub}
        fields["出版社"]=names("publishers").first;fields["出版地"]=names("publish_places").first
        if let pages=item["number_of_pages"] as? Int {fields["页数"]=String(pages)}
        if let raw=item["publish_date"] as? String {
            let parser=DateFormatter();parser.locale=Locale(identifier:"en_US_POSIX")
            for pattern in ["MMMM d, yyyy","MMMM yyyy","yyyy-MM-dd","yyyy-MM","yyyy"] {
                parser.dateFormat=pattern
                if let date=parser.date(from:raw) {
                    parser.dateFormat=pattern=="yyyy" ? "yyyy":"yyyy.MM"
                    fields["出版日期"]=parser.string(from:date);break
                }
            }
        }
        return try CatalogSource.open.hits(fields,term:isbn)
    }
    func hits(_ input:[String:String],term:String) throws ->CatalogHits {
        var fields=input.filter{BookMetadata.fields.contains($0.key) && !["SS号","DX号","币种"].contains($0.key) && ($0.key=="摘要" ? MetadataResolver.usable("摘要",$0.value) : $0.value.count<5000)}
        guard let title=fields["书名"],!title.isEmpty,title.count<400,fields.count>=2 else {throw ReaderFailure("请先打开单本图书详情，或选择“粘贴题录”。")}
        if var edition=fields["数字版次"] {
            if (self == .taiwan || self == .primo || self == .hkall),let digit=BookMetadata.captures("^第?([一二三四五六七八九十])版$",edition).first?.first,
               let n=Array("一二三四五六七八九十").firstIndex(where:{String($0)==digit}) {
                edition="第\(n+1)版"
            }
            if let value=BookMetadata.numericEdition(edition) ?? BookMetadata.numericEdition(edition+"版") {
                fields["数字版次"]=value
            } else if self == .nlc,edition.range(of:#"^第?[一二三四五六七八九十百0-9]+[辑輯集册冊卷部]$"#,options:.regularExpression) != nil {
                if !title.hasSuffix(edition) {fields["书名"]=title+" "+edition}
                fields["数字版次"]=nil
            } else {
                fields["数字版次"]=nil
            }
        }
        if let raw=fields["原书定价"] {
            let amount=raw.uppercased().replacingOccurrences(of:#"\s+"#,with:"",options:.regularExpression)
            let currencies=["TWD":#"NTD|TWD|NT\$|新臺幣|新台幣"#,"HKD":#"HKD|HK\$|港幣|港币|港元"#,
                            "USD":#"USD|US\$|美元"#,"JPY":"JPY|日元|日圓|日円"]
            for (currency,pattern) in currencies {
                let unit="(?:"+pattern+")"
                if let match=BookMetadata.captures("^(?:"+unit+"([0-9]+(?:[.][0-9]{1,2})?)元?|([0-9]+(?:[.][0-9]{1,2})?)元?"+unit+")$",amount).first,
                   let number=match.first(where:{!$0.isEmpty}) {
                    fields["原书定价"]=number;fields["币种"]=currency
                    break
                }
            }
        }
        if let i=CatalogRecord.isbn(fields["ISBN"]) {fields["ISBN"]=i}
        if let year=fields["出版日期"],let parts=BookMetadata.captures(#"^(\d{4})(?:[-./年](\d{1,2}))?"#,year).first {
            fields["出版日期"]=parts[0]+(Int(parts[1]).flatMap{(1...12).contains($0) ? String(format:".%02d",$0):nil} ?? "")
        }
        guard var row=try CatalogRecord.fromPairs(fields.map{($0.key,$0.value)}) else {return CatalogHits(records:[])}
        row.source=rawValue
        if let isbn=CatalogRecord.isbn(term),CatalogRecord.isbn(row.values["ISBN"]) != isbn {
            row.warning="ISBN 未确认或与检索词不符，仅供核对"
        }
        return CatalogHits(records:[row],partial:CatalogRecord.isbn(term)==nil)
    }
}

/// Interpret visible bibliographic labels only. Never treat an offer, seller
/// location, recommendation, search box or search term as edition metadata.
enum SitePage {
    static let inspect = #"""
    (async()=>{
      const host=location.hostname,path=location.pathname;
      const visible=e=>e&&e.getClientRects().length&&getComputedStyle(e).visibility!=='hidden';
      const text=(document.body?.innerText||'').slice(0,95000);
      const clean=s=>String(s||'').replace(/\s+/g,' ').trim();
      const first=s=>clean(Array.from(document.querySelectorAll(s)).find(visible)?.innerText);
      const lines=text.split(/\n/).map(clean).filter(Boolean);
      const links=Array.from(document.links).filter(a=>visible(a)&&a.protocol==='https:'&&!a.username&&!a.password&&!a.port);
      const f={};
      const put=(k,v)=>{v=clean(v);if(v&&!f[k]&&v.length<=(k==="摘要"?32768:1199))f[k]=v};
      // Extract only this edition's synopsis. Many product pages also have an
      // author bio, a preview, an unrelated recommendations tab and a TOC.
      const synopsisTitle=/^(?:[◎【\[]\s*)?(?:内容简介|图书简介|内容提要|内容介绍|书籍简介|图书介绍|內容簡介|圖書簡介|商品簡介|內容提要|本書簡介)(?:\s*[】\]])?\s*[:：]?$/;
      const expand=/^[（(]?\s*(?:展开全部|显示全部|阅读全文|展开全文|查看全部|展开更多|展開全部|顯示全部|展开|更多)\s*[）)]?$/;
      const control=/^(?:收起(?:全文|全部)?|隐藏|收合|顯示較少)$/;
      const excluded='script,style,noscript,template,iframe,svg,form,nav,aside,button,[role=button],.recommend,.comment,.author-intro,.ad,.more-link,.short-link';
      const readText=node=>{
        if(!node)return '';
        const copy=node.cloneNode(true);
        for(const e of copy.querySelectorAll(excluded))e.remove();
        for(const e of copy.querySelectorAll('a,span')){
          const label=clean(e.textContent);
          if(expand.test(label)||control.test(label))e.remove();
        }
        for(const e of copy.querySelectorAll('br,p,li,div,h2,h3,h4'))e.after('\n');
        const paragraphs=[];
        for(const line of copy.textContent.split(/\n+/).map(clean)){
          if(!line||synopsisTitle.test(line)||expand.test(line)||control.test(line))continue;
          if(/^[◎【\[]?\s*(?:作者简介|作者介绍|作者簡介|編者簡介|编辑推荐|目\s*录|目錄|媒体评论|精彩书摘|前言|商品评论)\s*[】\]]?[:：]?$/.test(line))break;
          paragraphs.push(line);
        }
        return clean(paragraphs.join(' '));
      };
      const synopsis=async(selectors,region='',douban=false)=>{
        const locate=()=>{
          for(const selector of selectors){
            const nodes=document.querySelectorAll(selector);
            if(nodes.length>1)return null;
            if(nodes.length===1)return nodes[0];
          }
          if(!region)return null;
          const titles=Array.from(document.querySelectorAll(region)).filter(e=>synopsisTitle.test(clean(e.textContent))&&!e.closest('aside,.recommend,.comment'));
          if(titles.length!==1)return null;
          const title=titles[0];
          const body=title.nextElementSibling||title.parentElement?.nextElementSibling;
          return body?.matches('.descrip,.book-detail-content,.content,.item-detail,.text,.book_intro,.con,.bd,dd,p')?body:null;
        };
        const extract=()=>{
          const section=locate();
          if(!section||section.closest('aside,.recommend,.comment'))return {};
          // The hidden .all and visible .short are two versions of the same
          // synopsis. Never join them or include the neighbouring author's bio.
          const full=section.querySelector(douban?'.all .intro, .all.intro':'.intro-full, .full-text')||section.querySelector('.all');
          const body=full||(douban?section.querySelector('.intro'):section.querySelector('.descrip,.book-detail-content,.item-detail'))||section;
          const text=readText(body);
          const more=Array.from(section.querySelectorAll('a,button,[role=button]')).find(e=>visible(e)&&expand.test(clean(e.innerText)));
          const preview=more||body.closest('.short')||body.querySelector('.short')||/(?:…|\.\.\.|[（(]展开全部[）)])$/.test(text);
          if(text&&(full||!preview))return {text};
          return {more,text:'',preview:text};
        };
        let result=extract();
        const button=result.more;
        const link=button?.closest('a');
        if(button&&!button.closest('form')&&!link?.hasAttribute('target')&&!link?.hasAttribute('download')&&
          /^(?:#|javascript:\s*(?:void\s*\(\s*0\s*\)\s*;?|;))?$/i.test((link?.getAttribute('href')||'').trim())&&
          !button.dataset.readerExpanded){
          button.dataset.readerExpanded='1';
          button.click();
          for(let i=0;i<12;++i){
            await new Promise(r=>setTimeout(r,100));
            const after=extract();
            if(after.text&&after.text!==result.preview){result=after;break}
          }
        }
        put('摘要',result.text);
      };
      const next=(k)=>{let i=lines.indexOf(k);return i<0?'':lines[i+1]};
      const isbn=s=>clean(s).match(/(?:97[89][ -]?)?\d(?:[ -]?\d){8}[ -]?[\dX](?!\d)/i)?.[0];
      const pages=s=>clean(s).match(/(\d+)\s*(?:页|頁|p\b|pages|$)/i)?.[1];
      const labeled=(block,labels)=>{
        const keys=Object.keys(labels).sort((a,b)=>b.length-a.length).join('|');
        const re=new RegExp('('+keys+')\\s*[:：]\\s*([^\\n]*?)(?=(?:'+keys+')\\s*[:：]|\\n|$)','gi');
        for(const m of block.matchAll(re)){
          const k=labels[m[1]];if(!k)continue;
          put(k,k==='ISBN'?isbn(m[2]):k==='页数'?pages(m[2]):m[2]);
        }
      };
      if(host.endsWith('.dangdang.com')&&Array.from(document.scripts).some(s=>s.textContent.slice(0,3000).includes('CF_APP_WAF')))return {verify:true};
      if(document.documentElement.querySelector('form#nocaptcha-form,#nocaptcha,.nc-container,#captchaWrap')||
         /验证访问|安全验证|访问验证|访问受限|访问过于频繁/.test(document.title))return {verify:true};
      if(!text.trim())return {};
      if(/请完成验证|访问过于频繁|請輸入驗證碼|人机验证|异常请求|安全验证/.test(text.slice(0,750))||
        Array.from(document.querySelectorAll('input[type=password]')).some(visible))return {verify:true};
      if(host==='julac-cuhk.primo.exlibrisgroup.com'&&path.endsWith('/search')&&/沒有找到符合|無符合您|沒有符合您|沒有搜尋結果|未找到任何結果|No results found/i.test(text))return {empty:true};
      if(/找到\s*0\s*筆|沒有符合.+的檢索結果|系統建議使用|没有关于 .+ 的结果|未找到相关图书|共\s*0\s*个搜索结果|検索結果\s*0\s*件/.test(text))return {empty:true};
      const labels={'著者':'作者','作者':'作者','出版年':'出版日期','出版时间':'出版日期','出版社':'出版社','ISBN':'ISBN','页数':'页数','定价':'原书定价','版次':'数字版次','丛书':'丛书名','丛书名':'丛书名','出版地':'出版地','正文页数':'页数','原书定价':'原书定价','中图分类号':'中图法分类号','中图法分类号':'中图法分类号'};
      // Compare printed ISBN-10/13 pairs, reject records mixing distinct editions.
      const singleISBN=values=>{
        const ids=[...new Set(values.flatMap(v=>Array.from(v.matchAll(/(?:^|[^\d])((?:97[89][ -]?)?\d(?:[ -]?\d){8}[ -]?[\dX])(?!\d)/gi),m=>m[1].replace(/[ -]/g,'').toUpperCase())))];
        const a=ids.filter(x=>x.length===13),b=ids.filter(x=>x.length===10);
        const valid=x=>x.length===10 ? [...x].reduce((n,v,i)=>n+(v==='X'?10:Number(v))*(10-i),0)%11===0 :
          [...x].reduce((n,v,i)=>n+Number(v)*(1+2*(i%2)),0)%10===0;
        if(ids.length===0||!ids.every(valid)||a.length>1||b.length>1||(a.length&&b.length&&!a[0].startsWith('978'+b[0].slice(0,9))))return '';
        return a[0]||b[0];
      };
      if((host==='item.jd.com'||host==='product.dangdang.com')&&/^\/\d+\.html$/.test(path)){
        const dd=host==='product.dangdang.com';
        const shops=[...new Set(Array.from(document.querySelectorAll(dd?'.shop-name-wrap .shop-name,.shop-name-wrap .shop-name a':'.shop-name .name,#popbox .name a,.seller-infor .name,.top-shop-info .top-name'))
          .filter(visible).map(el=>clean(el.innerText)).filter(Boolean))];
        const jdOwn=!dd&&Array.from(document.querySelectorAll('#summary-service .jd-service,.shop-name .u-jd,.seller-infor .u-jd,#popbox .u-jd'))
          .some(el=>visible(el)&&/^(?:京东)?自营$/.test(clean(el.innerText)));
        if(jdOwn&&shops.length<=1)put('店铺','京东自营');
        else if(shops.length===1)put('店铺',!dd&&/^.{1,48}京东自营旗舰店$/.test(shops[0])?'京东自营':shops[0]);
        // Load the product's own lazily rendered section. No form submissions,
        // purchase controls, recommendations or third-party links.
        if(dd&&!document.querySelector('#content.section')){
          const details=document.querySelector('#detail_describe');
          if(details&&!details.dataset.labVisited){
            details.dataset.labVisited='1';details.scrollIntoView({block:'start'});
          }
        }
        if(!dd&&document.querySelector('.page-right-skuname .sku-title-name')){
          const tab=document.getElementById('SPXQ-tab-column');
          if(tab&&!tab.dataset.labVisited&&visible(tab)&&clean(tab.innerText)==='商品详情'&&
             tab.matches('div.item')&&!tab.closest('form,a,button')&&!tab.querySelector('a,button,input')){
            tab.dataset.labVisited='1';tab.click();
          }
          const spec=document.querySelectorAll('#SPXQ-title + div .attrs');
          if(spec.length!==1||!visible(spec[0]))return {};
          let sku='',code='';
          for(const row of spec[0].querySelectorAll(':scope > .item')){
            const k=clean(row.querySelector(':scope > .label')?.innerText),v=clean(row.querySelector(':scope > .value')?.innerText);
            if(!k||!v)continue;
            if(k==='商品编号'){if(sku)return {ambiguous:true};sku=v;continue}
            if(k==='ISBN'){if(code)return {ambiguous:true};code=v;continue}
            if(k==='是否套装'&&v!=='否')return {ambiguous:true};
            const field=labels[k];if(!field)continue;
            if(f[field]&&f[field]!==v)return {ambiguous:true};
            put(field,v);
          }
          if(path!=='/'+sku+'.html'||!/^[0-9Xx -]{10,20}$/.test(code)||!singleISBN([code]))return {};
          put('ISBN',singleISBN([code]));put('书名',first('.page-right-skuname .sku-title-name'));
          put('作者',first('.page-right-content .author-info-panel'));
          const prices=[...new Set(Array.from(document.querySelectorAll('.page-right-content .product-price--gray'))
            .filter(visible).map(e=>clean(e.innerText).match(/^([¥￥]\s*[\d.]+)\s*定价$/)?.[1]).filter(Boolean))];
          if(prices.length===1)put('原书定价',prices[0]);
          await synopsis([],'#detail-main .audio-visual-book .item > .title');
          return f['书名']?{fields:f}:{};
        }
        const nodes=Array.from(document.querySelectorAll(dd?'#detail_describe ul.key,ul.key.clearfix':'ul.parameter2,ul#parameter2')).filter(visible);
        if(nodes.length!==1)return {};
        const ids=[];
        for(const li of nodes[0].querySelectorAll(':scope>li')){
          if(!visible(li))continue;
          const m=clean(li.innerText).match(/^([^：:]+)[：:]\s*(.+)$/);if(!m)continue;
          const k=m[1].replace(/\s/g,''),v=m[2];
          if(k==='是否套装'&&v!=='否')return {ambiguous:true};
          if(['ISBN','国际标准书号ISBN','国际标准书号'].includes(k)){ids.push(v);continue}
          const name=k==='书名'?k:labels[k];
          if(!name)continue;
          if(f[name]&&f[name]!==v)return {ambiguous:true};
          put(name,v);
        }
        if(ids.length!==1||!singleISBN(ids)||!/^[0-9Xx -]{10,20}$/.test(ids[0]))return {};
        put('ISBN',singleISBN(ids));put('书名',first(dd?'h1':'.sku-name'));
        if(dd){
          const box=document.querySelector('.show_info .messbox_info,.messbox_info')||document;
          for(const [selector,name,key] of [['#author','作者','作者'],['[dd_name="出版社"]','出版社','出版社'],['[dd_name="出版时间"]','出版时间','出版日期']]){
            const values=Array.from(box.querySelectorAll(selector)).filter(visible);
            if(values.length===1)put(key,clean(values[0].innerText).replace(new RegExp('^'+name+'\\s*[:：]\\s*'),''));
          }
          const dates=Array.from(box.querySelectorAll('span')).filter(visible).map(e=>clean(e.innerText).match(/^出版时间\s*[:：]\s*(\d{4}(?:[年.\/-]\d{1,2}月?)?)$/)?.[1]).filter(Boolean);
          if(dates.length===1)put('出版日期',dates[0]);
          labeled(first('.show_info .messbox_info'),{...labels,'查看作品':'','出品方':''});
          put('原书定价',first('#original-price,#dd_dingjia,.price_m .price_m_data').replace(/^定价\s*[:：]?\s*/,''));
          await synopsis(['#detail_describe #content','#content.section','#content[dd_name="内容简介"]','#abstract-content','#book-intro','#content .descrip'],
                         '#detail_describe .title,#detail_describe h3,#detail_describe h4,#detail_describe .title span,.section .title span');
        }else{
          put('作者',first('#p-author').replace(/^作者\s*[:：]\s*/,''));
          await synopsis(['#detail-tag-id-3 .book-detail-content','#detail-tag-id-3 .item-detail','#book-intro','#detail .book-intro'],
                         '#detail .item-mt h3,#detail h3,#detail .book-detail-h2,#detail .title,.book-detail-h2');
        }
        return f['书名']?{fields:f}:{};
      }
      if(host==='meta.nlc.cn'&&path.startsWith('/v2/detail/')){
        const b=text.split('馆藏分布')[0];
        put('书名',b.split('著者：')[0].trim().split('\n').pop());
        labeled(b,{...labels,'语种':'','中图分类':'中图法分类号','价格':'原书定价','相关主题':'主题词'});
      }else if(host==='book.douban.com'&&/^\/subject\/\d+\/?$/.test(path)){
        const title=first('h1 [property="v:itemreviewed"]')||first('h1')||document.title.replace(/\s*\(豆瓣\).*$/,'');
        const info=document.getElementById('info');
        if(!info||!visible(info)||!title)return {};
        const block=info.innerText;
        const sub=first('#info [property="v:subtitle"]')||block.match(/副标题\s*[:：]\s*([^\n]+)/)?.[1];
        put('书名',title+(sub&&!title.includes(sub)?'：'+clean(sub):''));
        labeled(block,{...labels,'ISBN':'','作者':'','著者':'','译者':'','原作名':'','出品方':'','副标题':'','装帧':''});
        const codes=Array.from(block.matchAll(/ISBN\s*[:：]\s*([^\n]+)/gi),m=>m[1]);
        if(codes.length&&!singleISBN(codes))return {ambiguous:true};
        put('ISBN',singleISBN(codes));
        const people=key=>{
          const value=block.match(new RegExp('(?:^|\\n)\\s*(?:'+key+')\\s*[:：]\\s*([^\\n]+)'))?.[1];
          return clean(value).split(/\s+\/\s+/).map(s=>s.replace(/^[【\[]([^】\]]{1,12})[】\]]\s*/,'（$1）')).join('，');
        };
        const author=people('作者|著者'),translator=people('译者');
        if(author)put('作者',author+(translator?'；'+translator+(/译$/.test(translator)?'':'译'):''));
        await synopsis(['#link-report'], '',true);
      }else if(host==='item.kongfz.com'&&/^\/(?:item\/)?book\/\d+/.test(path)){
        put('书名',first('h1')||text.split('编辑封面')[0].trim().split('\n').pop());
        labeled(text.split(/\d+人买过|在售商品/)[0].slice(0,1300),labels);
        await synopsis(['#bookIntro','.book-intro .content','.book-intro-content','.book-detail .book-intro'],'.book-detail h3,.book-detail .title,.book-info h2');
      }else if(host==='ndlsearch.ndl.go.jp'&&path.startsWith('/books/')){
        put('书名',next('タイトル')||first('h1'));put('作者',next('著者・編者')||next('著者'));
        put('ISBN',isbn(next('ISBN')));put('出版日期',next('出版年'));put('出版社',next('出版者'));
        put('丛书名',next('シリーズタイトル'));put('页数',pages(next('ページ数・大きさ等')));
        put('出版地',next('出版地'));put('版本说明',next('版'));
        put('摘要',next('要約等')||next('内容紹介'));
      }else if(host==='webcat.hkpl.gov.hk'&&path.includes('/lib/item')){
        const body=text.split(/你可能有興趣|讀者也借閱|其他讀者|相似館藏|相關書目|推薦書目|相關項目/)[0];
        const fields=body.split(/\n/).map(clean).filter(Boolean);
        const values=name=>fields.flatMap((l,i)=>{
          const m=l.match(new RegExp('^(?:'+name+')(?:\\s*[:：]\\s*|\\s+|$)(.*)$'));
          return m?[m[1]||fields[i+1]||'']:[];
        });
        const get=name=>values(name)[0];
        const display=get('題名|書名|Title')||fields.find(l=>l.includes(' / '));
        // A single label can govern several lines, one per binding or edition.
        const codes=[];
        let readingNumbers=false;
        for(const line of fields){
          const label=line.match(/^(?:標準號碼|國際標準書號|ISBN(?:-1[03])?|Standard Number)(?:\s*[:：]\s*|\s+|$)(.*)$/i);
          if(label){
            readingNumbers=true;
            if(label[1])codes.push(label[1]);
          }else if(readingNumbers&&/^(?:97[89][ -]?)?\d(?:[ -]?\d){8}[ -]?[\dX](?!\d)/i.test(line)){
            codes.push(line);
          }else readingNumbers=false;
        }
        if(codes.length&&!singleISBN(codes))return {ambiguous:true};
        put('ISBN',singleISBN(codes));
        put('书名',display?.split(' / ')[0]);put('作者',display?.split(' / ')[1]?.replace(/\.$/,'')||get('著者|作者|Author'));
        put('出版地',get('出版地|Place of Publication')?.replace(/[\[\]:：]/g,''));
        put('出版社',get('出版者|出版社|Publisher')?.replace(/,$/,''));
        put('出版日期',get('出版年份|出版年|Date of Publication')?.match(/(?:19|20)\d{2}/)?.[0]);
        const pub=get('出版項|出版資料|Publication')?.match(/^\[?([^:：]{1,22}?)\]?\s*[:：]\s*([^,，]{2,80})[,，]\s*\[?((?:19|20)\d{2})/);
        if(pub){put('出版地',pub[1]);put('出版社',pub[2]);put('出版日期',pub[3])}
        const extent=get('著錄|稽核項|形態項|Physical Description');
        if(extent&&!/\d+\s*(卷|冊|volumes)/i.test(extent))put('页数',pages(extent.replace(/面/g,'頁')));
        put('丛书名',get('叢書名|集叢名|Series')?.split(/\s*[;；]/)[0]);
        put('数字版次',get('版本|版次|Edition'));put('摘要',get('摘要|提要|Summary'));
        return f['书名']&&Object.keys(f).length>=2?{fields:f}:{};
      }else if(host==='www.sanmin.com.tw' && path.includes('/product/index/')){
        put('书名',document.querySelector('h1')?.innerText?.replace(/[（(](平|精)[）)]$/,''));
        for(const node of document.querySelectorAll('li.ga h3')){
          const [key,value]=node.innerText.split('：');
          const field={'ISBN13':'ISBN','出版社':'出版社','作者':'作者','出版日':'出版日期'}[key];
          if(field && value)put(field,value);
        }
      }else if(host==='isbn.ncl.edu.tw'  && path.endsWith('/main_DisplayRecord.php')){
        const detail=text.split('顯示書目資料').pop();
        const cols=detail.split('\n').map(l=>l.split('\t').map(clean).filter(Boolean));
        const field=k=>cols.find(c=>c[0]===k)?.[1];
        put('书名',field('書名'));put('作者',field('作者'));put('出版社',field('出版機構'));
        put('摘要',field('內容簡介')||field('圖書簡介')||field('摘要'));
        put('主题词',field('主題標題')?.replace(/[;；\s]+$/,''));put('丛书名',field('叢書名'));
        put('数字版次',field('出版版次'));
        // Retain a common publication month even when the binding is ambiguous.
        const editions=cols.filter(c=>c.length>=3&&isbn(c[0]));
        // Different bindings can have different prices under a common title.
        // A matching ISBN selects the binding, never a physical volume.
        const selected=editions.length>1 && typeof requestedISBN==='string' ?
          editions.filter(c=>isbn(c[0]).replace(/[- ]/g,'')===requestedISBN):editions;
        const dates=[...new Set(editions.map(c=>c.find(v=>/^\d{2,3}\/\d\d$/.test(v))))];
        if(editions.length>1 && dates.length===1 && dates[0]){
          const [y,m]=dates[0].split('/');
          put('出版日期',String(Number(y)+1911)+'.'+m);
        }
        if(selected.length===1){
          const row=selected[0],d=row.find(v=>/^\d{2,3}\/\d\d$/.test(v));
          put('ISBN',isbn(row[0]));
          if(d)put('出版日期',(Number(d.split('/')[0])+1911)+'.'+d.split('/')[1]);
          if(row.length>=5 && /^\d{1,5}(?:頁|面)?$/.test(row[1]))put('页数',pages(row[1]));
          put('原书定价',row.find(v=>/^NT\$\s*\d/.test(v)));
        }
      }else if(host==='search.catalog.loc.gov'&&path.startsWith('/instances/')){
        put('书名',next('Book')?.replace(/\.$/,''));put('作者',text.match(/(?:贡献者|Contributors?)[:：]\s*([^\n]+)/)?.[1]);
        put('ISBN',isbn(next('ISBN')));put('页数',pages(next('物理描述')||next('Physical description')));
        const pub=next('出版商')||next('Publisher');
        if(pub){const p=pub.split(', ');put('出版社',p[0]);if(p.length===2)put('出版地',p[1])}
        put('出版日期',text.match(/(?:已出版|Published)[:：][^\n]*?(\d{4})/)?.[1]);
        put('摘要',next('摘要')||next('Summary'));
        if(lines.filter(l=>isbn(l)===l).length>1)delete f.ISBN;
      }else if(host==='julac-cuhk.primo.exlibrisgroup.com' && path==='/discovery/fulldisplay'){
        if(!/詳細書目|詳細資料/.test(text))return {};
        const detail=clean(text).split(/詳細書目|詳細資料/).pop().split(/連結|相關書目|推薦書目|其他版本/)[0].trim();
        const numbers=detail.split('識別號').slice(1).join(' ').split(/Note|附註|備註|目次/)[0]||'';
        const ids=Array.from(numbers.matchAll(/ISBN(?:-1[03])?\s*[:：]?\s*((?:97[89][ -]?)?\d(?:[ -]?\d){8}[ -]?[\dX])(?!\d)/gi),m=>m[1]);
        const code=singleISBN(ids);
        if(!code)return ids.length>1?{ambiguous:true}:{};
        put('ISBN',code);
        const creator=detail.match(/(?:創建者|主要作者|著者)\s+(.+?)\s+(?:貢獻者|主題|摘要|出版商|出版項|出版者|版本|建立日期|格式)/)?.[1];
        if(creator&&!/^\d+$/.test(creator)&&creator.length<120)put('作者',creator);
        const title=detail.match(/^(?:題名|書名)\s+(.+?)\s+(?:創建者|主要作者|著者|貢獻者|摘要|主題|出版商|出版項|出版者|版本|建立日期|格式)/)?.[1];
        // Separate a catalogued parallel title only when it adds no volume information.
        const pair=title?.split(/\s+=\s+/);
        put('书名',pair?.length===2 && /[一-鿿]/.test(pair[0]) && /^[a-z]/i.test(pair[1]) &&
            !/(?:\bvol(?:ume)?s?\.?|\bpart|\bedition|\bbook\s+\d|\d+(?:nd|st|rd|th)\b|[冊册卷版])/i.test(pair[1]) ? pair[0]:title);
        const imprint=detail.match(/(?:出版商|出版者|出版項)\s+([^:：;；]{1,22})\s*[:：]\s*([^;；]+?)\s+(?:版本|連續出版物|建立日期|格式|語言|識別號)/);
        if(imprint){
          put('出版地',imprint[1]);
          put('出版社',imprint[2].replace(/[,，]\s*\[?(?:19|20)\d{2}\]?\.?$/,''));
        }
        put('数字版次',detail.match(/版本\s+(第?[一二三四五六七八九十0-9]+版)/)?.[1]);
        put('出版日期',detail.match(/建立日期\s+\[?((?:19|20)\d{2})\b/)?.[1]);
        put('页数',detail.match(/格式\s+(?:[ivxlcdm]+,\s*)?(\d+)\s*(?:面|頁|pages)/i)?.[1]);
        put('丛书名',detail.match(/連續出版物\s+(.+?)(?:\s*[;；]|\s+建立日期)/)?.[1]);
        return f['书名']?{fields:f}:{};
      }else if(host==='ncltw.primo.exlibrisgroup.com'&&/\/fulldisplay\/?$/.test(path)){
        // Only the detailed record. The summary and related books repeat the title and IDs.
        const detail=clean(text).split('詳細書目').pop().split(/瀏覽相關書籍|MMS ID/)[0];
        const labels='題名|書名|著者|作者|其他著者|版次|出版項|格式|識別號|叢書名|集叢名|一般註|標題|語文|內容註|附註|出版地|出版者|索書號|摘要|統一題名|其他題名|並列題名|書刊名|資源類型';
        const field=k=>detail.match(new RegExp('(?:^|\\s)(?:'+k+')\\s+(.+?)(?=\\s+(?:'+labels+')\\s+|$)'))?.[1];
        const ids=[...new Set(Array.from((field('識別號')||'').matchAll(/ISBN(?:-1[03])?\s*[:：]?\s*((?:97[89]-?)?\d(?:-?\d){8}-?[\dX])(?!\d)/gi),x=>x[1]))];
        if(ids.length>1&&!singleISBN(ids))return {ambiguous:true};
        if(singleISBN(ids)){
          put('ISBN',singleISBN(ids));put('书名',field('題名|書名'));put('数字版次',field('版次'));
          put('页数',field('格式')?.match(/(\d+)\s*(?:面|頁|页)/)?.[1]);
          put('丛书名',field('叢書名|集叢名'));put('摘要',field('摘要'));
          const pub=field('出版項')||'';
          const pair=pub.match(/^([^:：;；]{1,22})\s*[:：]\s*([^,，;；]{1,120})/);
          if(pair){put('出版地',pair[1]);put('出版社',pair[2])}
          put('出版日期',pub.match(/\b(?:19|20)\d\d(?:[.\/-]\d{1,2})?\b/)?.[0]);
          const authors=field('著者|作者');
          if(authors)put('作者',authors.replace(/(編著|主編|譯|著|編)\s+(?=\S)/g,'$1；'));
        }
      }else if(host==='openlibrary.org'){
        const terms={'書名':'书名','題名':'书名','Title':'书名','作者':'作者','Author':'作者','責任者':'作者','出版者':'出版社','出版社':'出版社','Publisher':'出版社','出版地':'出版地','頁數':'页数','Pages':'页数','出版年月':'出版日期','出版日期':'出版日期','Publication Date':'出版日期','ISBN':'ISBN','叢書名':'丛书名','版本':'版本说明','出版年':'出版日期','標準號碼':'ISBN'};
        if(!/\/search\/?$/.test(path)&&!document.querySelector('#searchbook')){
          for(const [key,name] of Object.entries(terms)){
            const v=next(key);if(v&&!terms[v])put(name,name==='ISBN'?isbn(v):name==='页数'?pages(v):v);
          }
          if(f['ISBN'])put('书名',first('h1'));
        }
      }
      if(f['书名']&&Object.keys(f).length>=2)return {fields:f};
      if(host==='ncltw.primo.exlibrisgroup.com' && path.includes('/fulldisplay'))return {};
      const match=a=>
        (a.hostname==='meta.nlc.cn'&&a.pathname.startsWith('/v2/detail/'))||
        (a.hostname==='book.douban.com'&&/^\/subject\/\d+\/?$/.test(a.pathname))||
        (a.hostname==='item.kongfz.com'&&/^\/(?:item\/)?book\/\d+/.test(a.pathname))||
        (a.hostname==='julac-cuhk.primo.exlibrisgroup.com'&&a.pathname==='/discovery/fulldisplay'&&new URL(a.href).searchParams.has('docid'))||
        (a.hostname==='webcat.hkpl.gov.hk'&&a.pathname==='/lib/item')||
        (a.hostname==='ncltw.primo.exlibrisgroup.com'&&/^\/(?:nde|discovery)\/fulldisplay\/?$/i.test(a.pathname)&&new URL(a.href).searchParams.has('docid'))||
        (a.hostname==='ndlsearch.ndl.go.jp'&&a.pathname.startsWith('/books/'))||
        (a.hostname==='openlibrary.org'&&/^\/books\/OL\d+M/.test(a.pathname))||
        (a.hostname==='isbn.ncl.edu.tw'&&a.pathname.endsWith('/main_DisplayRecord.php'))||
        (a.hostname==='search.catalog.loc.gov'&&a.pathname.startsWith('/instances/'));
      if(host==='julac-cuhk.primo.exlibrisgroup.com' && path==='/discovery/search'){
        const rows=links.filter(a=>a.hostname===host&&match(a));
        const all=[...new Set(rows.map(a=>a.href))];
        // Scope each clue to one visible holding, never to the search input or facets.
        const titles={},years={},editions={},imprints=[];
        for(const a of rows){
          titles[a.href]=clean(a.innerText);
          for(let p=a.parentElement,i=0;p&&i<12;i++,p=p.parentElement){
            if(p.querySelectorAll('a[href*="fulldisplay"]').length>1)break;
            const row=clean(p.innerText);
            if(row.length>900)break;
            const info=row.match(/香港\s*[:：]\s*[^:：]{1,130}?\s+\[?((?:19|20)\d{2})\b/);
            if(!info)continue;
            years[a.href]=info[1];imprints.push(a.href);
            const ed=row.match(/(?:^|\s)(第?[一二三四五六七八九十0-9]+版)(?:\s|$)/);
            if(ed)editions[a.href]=ed[1];
            break;
          }
        }
        return {links:all,titles,years,editions,imprints};
      }
      const list=[...new Set(links.filter(match).map(a=>a.href))];
      if(host==='isbn.ncl.edu.tw' && list.length>1){
        const years={},titles={};
        for(const a of links.filter(match)){
          const row=a.closest('tr,li');
          if(!row||Array.from(row.querySelectorAll('a[href]')).some(x=>match(x)&&x.href!==a.href))continue;
          const summary=clean(row.innerText).slice(0,700);
          titles[a.href]=summary;
          const dates=[...new Set(Array.from(summary.matchAll(/(?:^|\D)((?:19|20)\d{2})(?=\D|$)/g),m=>m[1]))];
          if(dates.length===1)years[a.href]=dates[0];
        }
        return {links:list.slice(0,40),titles,years};
      }
      if(host==='ncltw.primo.exlibrisgroup.com' && !list.length && path.endsWith('/search')){
        const groups=[...new Set(links.filter(a=>a.hostname===host && a.pathname==='/nde/frbrversionslist').map(a=>a.href))];
        if(groups.length)return {links:groups.slice(0,20),group:true};
      }
      if(host==='ncltw.primo.exlibrisgroup.com'&&list.length>1&&list.length<=20){
        const years={};
        for(const a of links.filter(match)){
          let p=a;
          for(let i=0;i<12&&p;i++,p=p.parentElement){
            const row=clean(p.innerText);
            if(row.length>1100)break;
            const dates=[...row.matchAll(/出版於\s*((?:19|20)\d\d(?:[.\/-]\d{1,2})?)/g)];
            if(dates.length!==1)continue;
            if(Array.from(p.querySelectorAll("a[href]")).some(x=>match(x)&&x.href!==a.href))break;
            years[a.href]=dates[0][1];break;
          }
        }
        return {links:list,years};
      }
      return {links:list.slice(0,20)};
    })()
    """#
}

/// An isolated, short-lived WebKit view per query. Only same-site temporary data is reused. An interactive lookup
/// keeps the view until the user adopts a public record or closes it.
final class SiteBrowser:NSObject,WKNavigationDelegate,WKUIDelegate,NSWindowDelegate {
    static let shared=SiteBrowser()
    private static var workers=[CatalogSource:SiteBrowser]()
    private let temporaryData=WKWebsiteDataStore.nonPersistent()
    static func worker(_ site:CatalogSource)->SiteBrowser {
        if let instance=workers[site] {return instance}
        let instance=SiteBrowser()
        workers[site]=instance
        return instance
    }
    static func cancelAll(_ parent:NSWindow) {
        shared.cancel(parent)
        for instance in workers.values {instance.cancel(parent)}
    }
    private weak var owner:NSWindow?
    private var web:WKWebView?
    private var source=CatalogSource.automatic
    private var query=""
    private var receive:(([CatalogRecord])->Void)?
    private let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:1080,height:740),styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
    private let status=NSTextField(labelWithString:"")
    private var last=Date.distantPast
    private var committed=false
    private var failed=false
    private var lostConnection=false
    private var submitted=false
    private func start(_ site:CatalogSource,_ term:String,_ parent:NSWindow,product:URL?=nil) throws -> WKWebView {
        guard web==nil,let url=product ?? site.queryURL(term),site.allows(url) else {throw ReaderFailure("请先完成或关闭其他检索窗口。")}
        source=site;query=term;owner=parent;committed=false;failed=false;lostConnection=false;submitted=false
        let config=WKWebViewConfiguration()
        config.websiteDataStore = Self.worker(site).temporaryData
        config.preferences.inactiveSchedulingPolicy = .none
        let w=WKWebView(frame:NSRect(x:0,y:0,width:1040,height:640),configuration:config)
        web=w;w.navigationDelegate=self;w.uiDelegate=self
        w.load(URLRequest(url:url,timeoutInterval:site == .hkall || site == .primo || site == .taiwan ? 34:18))
        return w
    }
    func cancel(_ parent:NSWindow){if owner===parent {close()}}
    @objc private func close() {
        web?.navigationDelegate=nil;web?.uiDelegate=nil;web?.stopLoading()
        web=nil;receive=nil;owner=nil
        if window.parent != nil {NativeDialog.dismiss(window)}
        window.contentView=nil
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {close();return false}
    func browse(_ site:CatalogSource,term:String,parent:NSWindow,receive:@escaping ([CatalogRecord])->Void) throws {
        let w=try start(site,term,parent)
        self.receive=receive
        window.delegate=self;window.isReleasedWhenClosed=false;window.minSize=NSSize(width:750,height:530)
        status.stringValue="请打开对应版本，再点“采用本页题录”。"
        status.lineBreakMode = .byTruncatingTail
        let top=NamingFormLayout.row([NSButton(title:"后退",target:w,action:#selector(WKWebView.goBack(_:))),status,NSView(),
            NSButton(title:"采用本页题录",target:self,action:#selector(readPage)),NSButton(title:"关闭",target:self,action:#selector(close))])
        CatalogWindow.embed(NamingFormLayout.column([top,w],spacing:10),in:window)
        window.title=site.rawValue+" · "+term
        NativeDialog.present(window,on:parent)
    }
    @objc private func readPage() {
        guard let w=web,let url=w.url,source.allows(url),committed else {status.stringValue="请等待网页加载完成。";return}
        Task { @MainActor in
            var state=await inspect(w)
            if source.retail {
                for _ in 0..<8 {
                    if state["verify"] != nil || state["ambiguous"] != nil ||
                       (state["fields"] as? [String:String])?["摘要"] != nil { break }
                    try? await Task.sleep(nanoseconds:400_000_000)
                    guard self.web===w,w.url==url else {return}
                    state=await inspect(w)
                }
            }
            guard self.web===w,w.url==url,let receive else {return}
            do {
                if state["verify"] as? Bool==true {throw AccessIssue.verification}
                if state["ambiguous"] as? Bool==true {throw ReaderFailure("详情涉及多个版本或套装，请核对单册。")}
                let fields=state["fields"] as? [String:String] ?? [:]
                let hits=try source.retail ? EditionLookup.retailRecord(fields,site:source,isbn:CatalogRecord.isbn(query) ?? ""):source.hits(fields,term:query)
                guard !hits.records.isEmpty else {throw ReaderFailure("未找到可用字段。")}
                close();receive(hits.records)
            } catch {status.stringValue=error.localizedDescription}
        }
    }
    // Only an interactive window can follow JD's sign-in/verification pages.
    // Never inspect those pages, pass credentials to a lookup, or persist them.
    private func canNavigate(_ url: URL) -> Bool {
        if source.allows(url) { return true }
        return receive != nil && source == .jd && url.scheme == "https" && url.port == nil &&
            url.user == nil && url.password == nil && ["passport.jd.com","aq.jd.com"].contains(url.host ?? "")
    }
    func webView(_ w:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        if action.targetFrame?.isMainFrame==false {decisionHandler(.allow);return}
        guard w===web,let u=action.request.url,canNavigate(u) else {
            status.stringValue="跳转超出当前检索源范围。";decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ w:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures)->WKWebView? {
        if action.targetFrame==nil,let u=action.request.url,canNavigate(u) {w.load(action.request)}
        return nil
    }
    func webView(_ w:WKWebView,didFailProvisionalNavigation n:WKNavigation!,withError e:Error) {
        guard w===web,(e as NSError).code != NSURLErrorCancelled else {return}
        lostConnection=(e as? URLError)?.code == .networkConnectionLost
        failed=true;status.stringValue="网页连接失败，请稍后重试或更换来源。"
    }
    func webView(_ w:WKWebView,didStartProvisionalNavigation n:WKNavigation!) {
        if w===web {committed=false}
    }
    func webView(_ w:WKWebView,didCommit navigation:WKNavigation!) {
        if w===web {committed=true;failed=false}
    }
    func webView(_ w:WKWebView,didFinish navigation:WKNavigation!) {
        guard w===web,let url=w.url,source.allows(url) else {return}
        window.title=source.rawValue+" · "+(url.host ?? "")
        submitTaiwan(w)
    }
    private func submitTaiwan(_ w:WKWebView) {
        guard w===web,source == .taiwan,!submitted,let url=w.url,source.isISBNForm(url) else {return}
        submitted=true
        w.callAsyncJavaScript(#"""
          const form=document.getElementById("F1"),input=document.getElementById("searchbook");
          if(document.readyState==="loading"||!form||!input||!form.contains(input))return false;
          const select=form.querySelector('select[name="FO_SearchField0"]'),button=form.querySelector('button');
          if(!select||!button||button.disabled)return false;
          select.value=field;input.value=term;
          if(select.value!==field||input.value!==term)return false;
          button.click();return true;
        """#,arguments:["term":query,"field":CatalogRecord.isbn(query)==nil ? "Title":"ISBN"],in:nil,in:.defaultClient){ [weak self,weak w] result in
            if self?.web===w, (try? result.get()) as? Bool != true {self?.submitted=false}
        }
    }
    @MainActor private func inspect(_ view:WKWebView) async ->[String:Any] {
        guard let u=view.url,source.allows(u) else {return [:]}
        return await withCheckedContinuation { continuation in
            view.callAsyncJavaScript("return "+SitePage.inspect,arguments:["requestedISBN":CatalogRecord.isbn(query) ?? ""],in:nil,in:.defaultClient){result in
                continuation.resume(returning:(try? result.get()) as? [String:Any] ?? [:])
            }
        }
    }
    /// Fixture runner for the same DOM reader used by both interactive and batch lookup.
    /// No website scripts, network resources or navigation from the supplied HTML.
    @MainActor static func fixture(_ html:String,url:URL,site:CatalogSource,isbn:String,store:EditionLookup.StoreProduct?=nil) async throws ->CatalogHits {
        guard html.utf8.count<=2_097_152,site.allows(url),
              html.range(of:#"(?i)<meta\b[^>]*http-equiv"#,options:.regularExpression)==nil else {throw AccessIssue.unavailable}
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript=false
        let view=WKWebView(frame:NSRect(x:0,y:0,width:1050,height:720),configuration:config)
        defer {view.stopLoading()}
        let policy = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">"#
        view.loadHTMLString(policy+html,baseURL:url)
        for _ in 0..<90 {
            try await Task.sleep(nanoseconds:50_000_000)
            guard !view.isLoading,view.url==url else {continue}
            let result=try await view.callAsyncJavaScript("return "+SitePage.inspect,arguments:["requestedISBN":isbn],in:nil,contentWorld:.defaultClient)
            guard let state=result as? [String:Any],let fields=state["fields"] as? [String:String] else {throw AccessIssue.unavailable}
            return try site.retail ? EditionLookup.retailRecord(fields,site:site,isbn:isbn,product:store):site.hits(fields,term:isbn)
        }
        throw AccessIssue.timeout
    }
    enum AccessIssue:LocalizedError {
        case verification,unavailable,timeout
        var errorDescription:String? {
            if self == .timeout {return "等待题录超时"}
            return self == .verification ? "请打开检索网页完成验证并核对题录。":"暂时无法读取题录，请打开检索网页或切换来源。"
        }
    }
    // Choose a page to inspect. The full record must still qualify independently.
    nonisolated static func holdings(_ links:[String],fields:CatalogRecord.Fields,term:String,
        titles:[String:String],years:[String:String],editions:[String:String],imprints:[String])->[String] {
        guard (2...20).contains(links.count) else {return links}
        let local=CatalogPart(fields),byISBN=CatalogRecord.isbn(term) != nil
        guard !local.inconsistent else {return []}
        var ranked=[(String,Int)]()
        for link in links {
            let part=CatalogPart(["书名":titles[link] ?? "","数字版次":editions[link] ?? ""])
            guard local.compatible(with:part) else {continue}
            let sameTitle = !local.title.isEmpty && local.title==part.title
            guard sameTitle || byISBN else {continue}
            var score=sameTitle ? 4:0
            if let date=fields["出版日期"],date.count>=4,let year=years[link] {
                guard date.prefix(4)==year.prefix(4) else {continue}
                score+=2
            }
            if local.edition != nil && part.edition != nil {score+=4}
            if imprints.contains(link) {score+=1}
            ranked.append((link,score))
        }
        let best=ranked.map{$0.1}.max()
        return ranked.filter{$0.1==best}.map{$0.0}
    }
    nonisolated static func detailLink(_ links:[String],years:[String:String],date:String?,term:String,site:CatalogSource)->URL? {
        let candidates:[String]
        if links.count>1,site == .primo,CatalogRecord.isbn(term) != nil,let date,date.count>=4 {
            candidates=links.filter { link in
                guard let year=years[link],year.count>=4 else {return false}
                return BatchNaming.equivalent("出版日期",date,year)
            }
        } else {candidates=links}
        guard candidates.count==1,let url=URL(string:candidates[0]),site.allows(url) else {return nil}
        return url
    }
    @MainActor func lookup(_ site:CatalogSource,term:String,parent:NSWindow,fields:CatalogRecord.Fields=[:],product:URL?=nil,store:EditionLookup.StoreProduct?=nil) async throws ->CatalogHits {
        let delay=1.4+last.timeIntervalSinceNow
        if delay>0 {try await Task.sleep(nanoseconds:UInt64(delay*1e9))}
        try Task.checkCancellation()
        let view=try start(site,term,parent,product:product)
        window.contentView=view
        last=Date()
        defer {if web===view {close()}}
        // Only replay a known public HKPL/HKALL GET. Never resubmit a form, a
        // sign-in page or a challenge. Each list/detail step gets one retry.
        var retryURL=(site == .hk || site == .hkall) ? site.queryURL(term):nil
        var transition:URL?
        var opened=product != nil,expanded=false
        var productReady:Date?
        let budget:TimeInterval
        switch site {
        case .taiwan:
            // The Taiwan ISBN service is a fallback for Hong Kong publications.
            budget=PublicationRegion.infer(["ISBN":term]).0 == .hongKong ? 10:36
        case .hk:budget=16
        case .hkall:budget=44
        case .primo:budget=38
        default:budget=16
        }
        var deadline=Date().addingTimeInterval(budget)
        while Date()<deadline {
            try await Task.sleep(nanoseconds:450_000_000)
            guard web===view else {throw CancellationError()}
            if failed {
                guard lostConnection,let retry=retryURL,site.allows(retry) else {throw AccessIssue.unavailable}
                retryURL=nil;lostConnection=false;failed=false;committed=false
                try await Task.sleep(nanoseconds:1_500_000_000)
                guard web===view else {throw CancellationError()}
                last=Date()
                view.load(URLRequest(url:retry,timeoutInterval:14))
                deadline=max(deadline,Date().addingTimeInterval(12))
                continue
            }
            guard committed,let current=view.url else {continue}
            if current==transition {continue}
            transition=nil
            submitTaiwan(view)
            if let product,current.host != product.host || current.path != product.path {throw AccessIssue.verification}
            let data=await inspect(view)
            try Task.checkCancellation()
            guard web===view,view.url==current else {continue}
            if data["verify"] as? Bool==true {throw AccessIssue.verification}
            if data["ambiguous"] as? Bool==true {throw ReaderFailure("详情涉及多个版本或套装，请核对单册。")}
            if data["empty"] as? Bool==true {return CatalogHits(records:[])}
            if let fields=data["fields"] as? [String:String],!view.isLoading || fields["ISBN"] != nil {
                if site.retail {
                    // Allow the product's own script to populate late description tabs.
                    if productReady==nil {productReady=Date()}
                    if fields["摘要"]==nil,let ready=productReady,Date().timeIntervalSince(ready)<3.2 {continue}
                    return try EditionLookup.retailRecord(fields,site:site,isbn:term,product:store)
                }
                if site == .douban,fields["摘要"]==nil,view.isLoading {continue}
                return try site.hits(fields,term:term)
            }
            if !opened,let links=data["links"] as? [String],!links.isEmpty {
                var candidates=links
                if site == .taiwan,links.count>1,let titles=data["titles"] as? [String:String] {
                    let year=String(fields["出版日期",default:""].prefix(4))
                    let press=SetCatalog.press(fields["出版社"] ?? "")
                    let author=CatalogPart.normalize(fields["作者"]?.components(separatedBy:"，").first ?? "")
                        .replacingOccurrences(of:"(著|主编|编|注译释|注译|译)$",with:"",options:.regularExpression)
                    let years=data["years"] as? [String:String] ?? [:]
                    candidates=links.filter { link in
                        let text=CatalogPart.normalize(titles[link] ?? "")
                        let exact=CatalogRecord.isbn(term).map{text.contains($0)} ?? false
                        return exact || (year.count==4 && years[link]==year && text.contains(CatalogPart.normalize(term)) &&
                                       (press.count>=2 && text.contains(press) || author.count>=2 && text.contains(author)))
                    }
                }
                if site == .hkall,links.count>1 {
                    candidates=Self.holdings(links,fields:fields,term:term,
                        titles:data["titles"] as? [String:String] ?? [:],
                        years:data["years"] as? [String:String] ?? [:],
                        editions:data["editions"] as? [String:String] ?? [:],
                        imprints:data["imprints"] as? [String] ?? [])
                }
                guard let url=Self.detailLink(candidates,years:data["years"] as? [String:String] ?? [:],date:fields["出版日期"],term:term,site:site),current != url else {
                    throw ReaderFailure("有多个版本，请打开检索网页选择对应图书。")
                }
                if data["group"] as? Bool==true {
                    guard !expanded else {throw ReaderFailure("馆藏版本尚未确定，请手动选择。")}
                    expanded=true
                } else {opened=true}
                deadline=max(deadline,Date().addingTimeInterval(site == .hkall || site == .primo ? 22:9))
                if site == .primo {
                    // The versions route depends on the live search page's client state.
                    transition=current
                    let clicked:Bool=await withCheckedContinuation { reply in
                        view.callAsyncJavaScript("""
                        const a=Array.from(document.links).find(a=>a.href===target && a.getClientRects().length);
                        if(!a)return false;
                        a.click();return true;
                        """,arguments:["target":url.absoluteString],in:nil,in:.defaultClient){ result in
                            reply.resume(returning:(try? result.get()) as? Bool == true)
                        }
                    }
                    guard clicked else {throw AccessIssue.unavailable}
                } else {
                    committed=false
                    if site == .hk || site == .hkall {retryURL=url}
                    view.load(URLRequest(url:url,timeoutInterval:site == .hkall ? 23:16))
                }
            }
        }
        throw AccessIssue.timeout
    }
}

/// The title used for discovery may omit a volume. Never remove the volume
/// when comparing results or naming a document.
enum SetCatalog {
    static func base(_ title:String)->String {
        title.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of:#"\s*【[^】]+】(?=\s*\(全)"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"(?:\s+|[:.]\s*|\s*\()(?:上中下|上下|上|中|下|(?:全|第)[一二三四五六七八九十0-9]+)(?:册|冊|巻|卷|集|部)?\)?\s*$"#,with:"",options:.regularExpression)
            .trimmingCharacters(in:.whitespaces)
    }
    static func query(_ term:String,_ site:CatalogSource)->String {
        guard CatalogRecord.isbn(term)==nil,[.taiwan,.primo,.ndl,.sanmin].contains(site) else {return term}
        let title=base(term)
        guard title.count>=2 else {return term}
        if site == .ndl {return title.components(separatedBy:":").first ?? title}
        return title.applyingTransform(StringTransform("Simplified-Traditional"),reverse:false) ?? title
    }
    static func press(_ raw:String)->String {
        let normalized=CatalogPart.normalize(raw).replacingOccurrences(of:"(?:股份)?有限公司$",with:"",options:.regularExpression)
        if ["联经","联经出版","联经出版事业","联经出版公司"].contains(normalized) {return "联经出版事业"}
        if ["台大出版中心","台湾大学出版中心","国立台湾大学出版中心"].contains(normalized) {return "国立台湾大学出版中心"}
        return normalized=="三民" ? "三民书局":normalized
    }
    // A complete sequence of separately catalogued Japanese fascicles can
    // corroborate a set's subject. No volume identifiers or extents cross over.
    static func sequence(_ rows:[CatalogRecord],_ fields:CatalogRecord.Fields)->CatalogRecord? {
        let title=fields["书名",default:""].precomposedStringWithCompatibilityMapping
        guard let count=BookMetadata.captures(#"\(全(\d{1,2})[冊册巻卷]\)$"#,title).first?.first.flatMap(Int.init),
              (2...80).contains(count),let imprint=fields["出版社"],!imprint.isEmpty else {return nil}
        let base=CatalogPart.normalize(base(title))
        var indices=Set<Int>(),subjects=Set<String>(),years=Set<String>()
        for row in rows where row.warning.isEmpty && row.values["出版社"].map(press)==press(imprint) {
            guard let m=BookMetadata.captures(#"^(.+?)[. ]*第(\d+)分[冊册]$"#,row.values["书名"] ?? "").first,
                  CatalogPart.normalize(m[0])==base,let n=Int(m[1]) else {continue}
            indices.insert(n)
            if let s=row.values["主题词"] {subjects.insert(s)}
            if let y=row.values["出版日期"] {years.insert(String(y.prefix(4)))}
        }
        let dates=fields["出版日期",default:""].components(separatedBy:"-")
        guard dates.count==2,years.min()==dates.first,years.max()==dates.last,
              indices==Set(1...count),subjects.count==1,var row=rows.first else {return nil}
        row.values=["主题词":subjects.first!]
        return row
    }
    static func shared(_ remote:CatalogRecord,_ local:CatalogRecord.Fields,site:CatalogSource)->Bool {
        guard [.taiwan,.primo,.ndl,.sanmin].contains(site),let a=local["书名"],let b=remote.values["书名"],
              !CatalogPart(local).volumes.isEmpty,CatalogPart(remote.values).volumes.isEmpty,
              CatalogPart.normalize(base(a))==CatalogPart.normalize(b),!CatalogPart(local).inconsistent,
              remote.warning.isEmpty || remote.warning=="ISBN 未确认或与检索词不符，仅供核对" && remote.values["ISBN"]==nil else {return false}
        let m=remote.values
        for k in ["ISBN","数字版次","版本说明"] where remote.conflicts(local).contains(k){return false}
        func author(_ s:String)->String {
            CatalogPart.normalize(String(s.split(separator:"；").first ?? "")).replacingOccurrences(of:"(?:主编|著|着|注译释|注译|编|译)$",with:"",options:.regularExpression)
        }
        let x=author(local["作者"] ?? ""),y=author(m["作者"] ?? "")
        let u=press(local["出版社"] ?? ""),v=press(m["出版社"] ?? "")
        let year=String(local["出版日期",default:""].prefix(4)),other=String(m["出版日期",default:""].prefix(4))
        let isbn=CatalogRecord.isbn(local["ISBN"])
        let aligned=isbn != nil && isbn==CatalogRecord.isbn(m["ISBN"])
        if !u.isEmpty && !v.isEmpty && u != v {return false}
        if !x.isEmpty && !y.isEmpty && x != y {return false}
        if year.count==4 && other.count==4 && year != other {return false}
        return (aligned && ((x.count>=2 && x==y) || (u.count>=2 && u==v))) ||
            (u.count>=2 && u==v && x.count>=2 && x==y && year.count==4 && year==other)
    }
}

final class NDLFeed:NSObject,XMLParserDelegate {
    var rows=[CatalogRecord](),total=0
    private var fields=CatalogRecord.Fields(),inside=false,tag="",buffer="",kind=""
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]=[:]) {
        if name=="item" {inside=true;fields=[:]}
        tag=name;buffer="";kind=attributes["xsi:type"] ?? ""
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) {if buffer.count<8000 {buffer+=string}}
    func parser(_ parser:XMLParser,foundCDATA data:Data) {self.parser(parser,foundCharacters:String(decoding:data,as:UTF8.self))}
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        let text=buffer.trimmingCharacters(in:.whitespacesAndNewlines)
        if name=="openSearch:totalResults" {total=Int(text) ?? 0}
        guard inside else {return}
        if name=="item" {
            inside=false
            guard let title=fields["书名"],!title.isEmpty,rows.count<100 else {return}
            if let volume=fields.removeValue(forKey:"volume"),!title.hasSuffix(volume) {fields["书名"]=title+" "+volume}
            if let record=try? CatalogRecord.fromPairs(fields.map{($0.key,$0.value)}) {rows.append(record)}
            return
        }
        guard name==tag,!text.isEmpty,text.count<1500 else {return}
        switch name {
        case "dc:title":fields["书名"]=text
        case "dcndl:volume":fields["volume"]=text
        case "dc:creator":
            let author=text.replacingOccurrences(of:#",?\s*\d{4}-\d{0,4}$"#,with:"",options:.regularExpression).replacingOccurrences(of:", ",with:"")
            fields["作者"]=[fields["作者"],author].compactMap{$0}.joined(separator:"；")
        case "dc:publisher":fields["出版社"]=text
        case "dc:identifier" where kind=="dcndl:ISBN":
            if let num=CatalogRecord.isbn(text) {fields["ISBN"]=num}
        case "dc:subject" where kind.isEmpty:
            fields["主题词"]=[fields["主题词"],text].compactMap{$0}.joined(separator:"；")
        case "dcndl:edition":
            if let e=BookMetadata.numericEdition(text) {fields["数字版次"]=e}
            else {fields["版本说明"]=text}
        case "dcndl:seriesTitle":fields["丛书名"]=text
        case "dc:extent":fields["页数"]=BookMetadata.captures(#"^(\d+)p\b"#,text).first?.first
        case "dcterms:issued","dc:date":
            if let year=BookMetadata.captures(#"^((?:18|19|20)\d\d)(?:[-.](\d\d?))?"#,text).first {
                fields["出版日期"]=year[0]+(year[1].isEmpty ? "":String(format:".%02d",Int(year[1]) ?? 0))
            }
        default:break
        }
    }
    static func decode(_ data:Data)throws->CatalogHits {
        guard data.count<5_000_000,data.range(of:Data("<!DOCTYPE".utf8))==nil else {throw ReaderFailure("题录数据不符合预期。")}
        let feed=NDLFeed(),xml=XMLParser(data:data)
        xml.shouldResolveExternalEntities=false;xml.delegate=feed
        guard xml.parse() else {throw ReaderFailure("未能解析日本国会图书馆题录。")}
        var unique=[CatalogRecord]()
        for row in feed.rows where !unique.contains(where:{$0.values==row.values}) {
            var record=row;record.source=CatalogSource.ndl.rawValue;unique.append(record)
        }
        return CatalogHits(records:unique,partial:feed.total>feed.rows.count)
    }
    @MainActor static var last=Date.distantPast
    @MainActor static func search(_ term:String) async throws ->CatalogHits {
        let delay=1.5+last.timeIntervalSinceNow
        if delay>0 {try await Task.sleep(nanoseconds:UInt64(delay*1e9))}
        last=Date()
        var u=URLComponents(string:"https://ndlsearch.ndl.go.jp/api/opensearch")!
        u.queryItems=[URLQueryItem(name:CatalogRecord.isbn(term)==nil ? "title":"isbn",value:term),URLQueryItem(name:"cnt",value:"80")]
        let (data,response)=try await URLSession.shared.data(for:URLRequest(url:u.url!,timeoutInterval:30))
        guard let http=response as? HTTPURLResponse,http.url?.host=="ndlsearch.ndl.go.jp",http.statusCode==200 else {
            throw SiteBrowser.AccessIssue.unavailable
        }
        return try decode(data)
    }
}

// Read ordinary public result links, then verify the bibliographic detail.
// Never use a sale price, reprint date, advertising copy or retailer category.
enum SanminCatalog {
    static func clean(_ html:String)->String {
        let stripped=html.replacingOccurrences(of:"<[^>]*>",with:"",options:.regularExpression)
        var result=stripped.replacingOccurrences(of:"&nbsp;",with:" ").replacingOccurrences(of:"&amp;",with:"&")
        for pair in BookMetadata.captures(#"&#(\d{2,7});"#,stripped) {
            if let n=Int(pair[0]),let c=UnicodeScalar(n) {result=result.replacingOccurrences(of:"&#"+pair[0]+";",with:String(c))}
        }
        return result.replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces)
    }
    static func title(_ raw:String)->String {
        clean(raw).replacingOccurrences(of:#"[（(](平|精|精裝|平裝)[）)]$"#,with:"",options:.regularExpression)
    }
    static func parse(_ html:String)throws->CatalogRecord? {
        guard let raw=BookMetadata.captures(#"(?s)<h1[^>]*>(.*?)</h1>"#,html).first?.first else {return nil}
        var fields=["书名":title(raw)]
        for pair in BookMetadata.captures(#"(?s)<li class="ga">\s*<h3>(.*?)</h3>"#,html) {
            let pieces=clean(pair[0]).split(separator:"：",maxSplits:1).map(String.init)
            guard pieces.count==2 else {continue}
            let value=pieces[1]
            switch pieces[0] {
            case "ISBN13":fields["ISBN"]=CatalogRecord.isbn(value)
            case "出版社":fields["出版社"]=value
            case "出版日":fields["出版日期"]=BookMetadata.captures(#"^(\d{4}/\d\d)"#,value).first?.first?.replacingOccurrences(of:"/",with:".")
            case "裝訂／頁數":fields["页数"]=BookMetadata.captures(#"／(\d+)頁$"#,value).first?.first
            case "版次":
                if let n=CatalogPart.number(value),Int(n) != nil {fields["数字版次"]="第"+n+"版"}
            case "作者":fields["作者"]=value.replacingOccurrences(of:#"(注譯|校注|主編|整理|著|譯|編)\s*[;；]\s*"#,with:"$1；",options:.regularExpression).replacingOccurrences(of:#"\s*;\s*"#,with:"，",options:.regularExpression).replacingOccurrences(of:"-(?=注譯|譯|著|編|校注)",with:"",options:.regularExpression)
            default:break
            }
        }
        if let price=BookMetadata.captures(#"定價</div>\s*：NT\$\s*([0-9,]+)\s*元"#,html).first?.first {
            fields["原书定价"]=price.replacingOccurrences(of:",",with:"")
            fields["币种"]="TWD"
        }
        guard fields["ISBN"] != nil,fields["出版社"] != nil else {return nil}
        return try CatalogRecord.fromPairs(fields.map{($0.key,$0.value)})
    }
    static func get(_ url:URL) async throws ->String {
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false
        config.timeoutIntervalForResource=40
        let session=URLSession(configuration:config)
        defer {session.finishTasksAndInvalidate()}
        let (data,response)=try await session.data(from:url)
        guard let u=response.url,u.scheme=="https",u.host=="www.sanmin.com.tw",
              (response as? HTTPURLResponse)?.statusCode==200,data.count<4_000_000,
              let html=String(data:data,encoding:.utf8) else {throw SiteBrowser.AccessIssue.unavailable}
        return html
    }
    static func search(_ term:String,_ local:CatalogRecord.Fields) async throws ->CatalogHits {
        guard let url=CatalogSource.sanmin.queryURL(term) else {throw SiteBrowser.AccessIssue.unavailable}
        let html=try await get(url)
        if let r=try parse(html) {
            if let id=CatalogRecord.isbn(term),id != r.values["ISBN"] {return CatalogHits(records:[])}
            return CatalogHits(records:[r])
        }
        let links=BookMetadata.captures(#"href="/product/index/(\d{5,12})"[^>]*>\d+\.<h3>([^<]+)</h3>"#,html)
        let isbn=CatalogRecord.isbn(term)
        let titleKey=CatalogHits.titleKey(local["书名"] ?? term)
        let possible=links.filter {
            let t=title($0[1])
            return isbn != nil || CatalogHits.titleKey(t)==titleKey || CatalogPart(["书名":t]).title==CatalogPart(local).title
        }
        guard !possible.isEmpty else {return CatalogHits(records:[])}
        var found=[CatalogRecord]()
        for pair in possible.prefix(3) {
            try Task.checkCancellation()
            guard let page=URL(string:"https://www.sanmin.com.tw/product/index/"+pair[0]),
                  let record=try parse(try await get(page)),isbn==nil || isbn==record.values["ISBN"] else {continue}
            found.append(record)
        }
        return CatalogHits(records:found,partial:possible.count>3)
    }
}

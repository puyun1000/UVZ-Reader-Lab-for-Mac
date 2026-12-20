import AppKit
import WebKit

enum PublicationRegion:String,CaseIterable {
    case mainland="中国大陆",taiwan="台湾",hongKong="香港",japan="日本",us="美国"
    var places:String {
        switch self {
        case .mainland:return "中国大陆|中國大陸|北京|上海|天津|重庆|重慶|宁波|無錫|无锡|呼和浩特|拉萨|乌鲁木齐|银川|西宁|广州|廣州|深圳|南京|武汉|武漢|成都|杭州|西安|长沙|長沙|合肥|郑州|鄭州|苏州|蘇州|沈阳|瀋陽|福州|济南|濟南|厦门|廈門|桂林|南宁|南寧|昆明|贵阳|貴陽|南昌|海口|兰州|蘭州|石家庄|长春|長春|太原|哈尔滨|青岛|大连|浙江|江苏|广东|河北|福建|山东|四川|云南|湖北|河南|安徽|辽宁|山西|广西|\\b(beijing|shanghai|guangzhou|nanjing)\\b"
        case .taiwan:return "台湾|台灣|臺灣|[臺台][北中南東东]|新北|桃園|桃园|新竹|高雄|花蓮|花莲|彰化|宜蘭|基隆|屏東|嘉義|\\b(taiwan|taipei|kaohsiung|taichung)\\b"
        case .hongKong:return "香港|九龍|九龙|新界|\\b(hong kong|hongkong|kowloon)\\b"
        case .japan:return "日本|東京|东京|(?<!北)京都|大阪|札幌|神戸|横浜|名古屋|仙台|福岡|\\b(japan|tokyo|kyoto|osaka|yokohama)\\b"
        case .us:return "美国|美國|紐約|纽约|波士顿|波士頓|芝加哥|旧金山|舊金山|费城|洛杉矶|\\b(usa|u\\.s\\.a|united states|new york|boston|chicago|los angeles|san francisco|seattle|philadelphia|princeton|berkeley|cambridge,? (?:ma|massachusetts)|washington,? d\\.?c|new haven|baltimore|stanford|minneapolis)\\b"
        }
    }
    var publishers:String {
        switch self {
        case .mainland:return "人民出版社|中国社会科学出版社|中西书局|中華書局北京|中国.*出版社|二十一世纪出版社"
        case .taiwan:return "國立臺灣|聯經出版|联经出版|遠流出版|遠景出版|時報文化|時報出版|麥田出版|五南圖書|三民書局|中央研究院|商周出版|臺灣商務"
        case .hongKong:return "香港|中文大學出版社|牛津大學出版社（港|三聯書店（香港"
        case .japan:return "春秋社|平楽寺書店|平樂寺書店|岩波書店|岩波书店|講談社|新潮社|集英社|小学館|吉川弘文館|平凡社|角川書店|筑摩書房"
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
    case taiwan="台湾国图 ISBN",primo="台湾国图馆藏",hk="香港公共图书馆",ndl="日本国会图书馆",loc="美国国会图书馆",open="Open Library"
    var duxiu:Bool {self == .zhejiang || self == .direct || self == .carsi}
    static func recommendation(_ fields:CatalogRecord.Fields)->(CatalogSource?,String) {
        let (region,note)=PublicationRegion.infer(fields)
        let source:CatalogSource
        switch region {
        case .mainland:
            let hasID=RecordIDs.digits(fields["SS号",default:""],8...8) || RecordIDs.digits(fields["DX号",default:""],6...20)
            source = hasID ? .zhejiang:.nlc
        case .taiwan:source = .taiwan
        case .hongKong:source = .hk
        case .japan:source = .ndl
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
        case .taiwan:base="https://isbn.ncl.edu.tw/NEW_ISBNNet/";items=[]
        case .primo:base="https://ncltw.primo.exlibrisgroup.com/nde/search";items=[("vid","886NCL_INST:LIB"),("lang","zh-tw"),("query","any,contains,"+term)]
        case .hk:base="https://webcat.hkpl.gov.hk/search/query";items=[("term_1",term),("theme","WEB"),("locale","zh_TW")]
        case .ndl:base="https://ndlsearch.ndl.go.jp/search";items=[("cs","bib"),("keyword",term)]
        case .loc:base="https://search.catalog.loc.gov/search";items=[("option","keyword"),("query",term)]
        case .open:base="https://openlibrary.org/search";items=[("q",term)]
        case .direct,.carsi:return URL(string:"https://www.duxiu.com/")
        case .zhejiang:return CatalogBrowser.portal
        case .automatic:return nil
        }
        var u=URLComponents(string:base)!
        if !items.isEmpty {u.queryItems=items.map{URLQueryItem(name:$0.0,value:$0.1)};u.percentEncodedQuery=u.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")}
        return u.url
    }
    func allows(_ u:URL)->Bool {
        guard u.scheme=="https",u.user==nil,u.password==nil,u.port==nil,let host=u.host?.lowercased() else {return false}
        switch self {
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
        progress(term)
        if selected.duxiu {
            return try await CatalogBrowser.shared.search(fields,on:parent,query:query,source:selected,allowSkip:allowSkip,progress:progress)
        }
        if selected == .open,let isbn=CatalogRecord.isbn(term) {
            return try await Self.openLibrary(isbn)
        }
        return try await SiteBrowser.worker(selected).lookup(selected,term:term,parent:parent)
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
        request.setValue("UVZReaderLab/0.37 (https://github.com/puyun1000/UVZ-Reader-Lab-for-Mac)",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await URLSession.shared.data(for:request)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,response.url?.host=="openlibrary.org",data.count<2_000_000,
              let root=try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw ReaderFailure("Open Library 暂未返回可用题录。")}
        guard let item=root["ISBN:"+isbn] as? [String:Any],let title=item["title"] as? String else {return CatalogHits(records:[])}
        let ids=item["identifiers"] as? [String:Any]
        let numbers=["isbn_13","isbn_10"].flatMap{ids?[$0] as? [String] ?? []}.compactMap{CatalogRecord.isbn($0)}
        guard numbers.contains(isbn) else {throw ReaderFailure("Open Library 返回的版本与 ISBN 不一致。")}
        func names(_ key:String)->[String] {(item[key] as? [[String:Any]] ?? []).compactMap{$0["name"] as? String}}
        var fields=["书名":title,"ISBN":isbn,"作者":names("authors").joined(separator:"，"),"主题词":names("subjects").prefix(10).joined(separator:"；")]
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
        var fields=input.filter{BookMetadata.fields.contains($0.key) && !["SS号","DX号","币种"].contains($0.key) && $0.value.count<5000}
        guard let title=fields["书名"],!title.isEmpty,title.count<400,fields.count>=2 else {throw ReaderFailure("请先打开单本图书详情，或选择“粘贴题录”。")}
        if let edition=fields["数字版次"] {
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
    (()=>{
      const host=location.hostname,path=location.pathname;
      const visible=e=>e&&e.getClientRects().length&&getComputedStyle(e).visibility!=='hidden';
      const text=(document.body?.innerText||'').slice(0,95000);
      const clean=s=>String(s||'').replace(/\s+/g,' ').trim();
      const first=s=>clean(Array.from(document.querySelectorAll(s)).find(visible)?.innerText);
      const lines=text.split(/\n/).map(clean).filter(Boolean);
      const links=Array.from(document.links).filter(a=>visible(a)&&a.protocol==='https:'&&!a.username&&!a.password&&!a.port);
      const f={};
      const put=(k,v)=>{v=clean(v);if(v&&!f[k]&&v.length<1200)f[k]=v};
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
      if(!text.trim())return {};
      if(/请完成验证|访问过于频繁|請輸入驗證碼|人机验证|异常请求|安全验证/.test(text.slice(0,750))||
        Array.from(document.querySelectorAll('input[type=password]')).some(visible))return {verify:true};
      if(/找到\s*0\s*筆|沒有符合.+的檢索結果|系統建議使用|没有关于 .+ 的结果|未找到相关图书|共\s*0\s*个搜索结果|検索結果\s*0\s*件/.test(text))return {empty:true};
      const labels={'著者':'作者','作者':'作者','出版年':'出版日期','出版时间':'出版日期','出版社':'出版社','ISBN':'ISBN','页数':'页数','定价':'原书定价','版次':'数字版次','丛书':'丛书名'};
      if(host==='meta.nlc.cn'&&path.startsWith('/v2/detail/')){
        const b=text.split('馆藏分布')[0];
        put('书名',b.split('著者：')[0].trim().split('\n').pop());
        labeled(b,{...labels,'语种':'','中图分类':'中图法分类号','价格':'原书定价','相关主题':'主题词'});
      }else if(host==='book.douban.com'&&/^\/subject\/\d+/.test(path)){
        const title=first('h1 [property="v:itemreviewed"],h1')||document.title.replace(/\s*\(豆瓣\).*$/,'');
        const block=document.getElementById('info')?.innerText||text.split('豆瓣评分')[0];
        const sub=first('[property="v:subtitle"]')||block.match(/副标题\s*[:：]\s*([^\n]+)/)?.[1];
        put('书名',title+(sub&&!title.includes(sub)?'：'+sub:''));
        labeled(block,labels);
        if(f['作者']&&block.match(/译者\s*[:：]\s*([^\n]+)/)?.[1])
          f['作者']+='；'+clean(block.match(/译者\s*[:：]\s*([^\n]+)/)[1])+'译';
        put('摘要',first('#link-report .intro, #link-report .all'));
      }else if(host==='item.kongfz.com'&&/^\/(?:item\/)?book\/\d+/.test(path)){
        put('书名',first('h1')||text.split('编辑封面')[0].trim().split('\n').pop());
        labeled(text.split(/\d+人买过|在售商品/)[0].slice(0,1300),labels);
      }else if(host==='ndlsearch.ndl.go.jp'&&path.startsWith('/books/')){
        put('书名',next('タイトル')||first('h1'));put('作者',next('著者・編者')||next('著者'));
        put('ISBN',isbn(next('ISBN')));put('出版日期',next('出版年'));put('出版社',next('出版者'));
        put('丛书名',next('シリーズタイトル'));put('页数',pages(next('ページ数・大きさ等')));
        put('出版地',next('出版地'));put('版本说明',next('版'));
      }else if(host==='webcat.hkpl.gov.hk'&&path.includes('/lib/item')){
        const title=lines.find(l=>l.includes(' / '));
        put('书名',title?.split(' / ')[0]);put('作者',title?.split(' / ')[1]||next('著者'));
        put('出版地',next('出版地')?.replace(/[\[\]:：]/g,''));put('出版社',next('出版者')?.replace(/,$/,''));
        put('出版日期',next('出版年份')?.match(/\d{4}/)?.[0]);put('ISBN',isbn(next('標準號碼')));
        put('页数',pages(next('著錄')));put('丛书名',next('叢書名'));
      }else if(host==='isbn.ncl.edu.tw' && path.endsWith('/main_DisplayRecord.php')){
        const detail=text.split('顯示書目資料').pop();
        const cols=detail.split('\n').map(l=>l.split('\t').map(clean).filter(Boolean));
        const field=k=>cols.find(c=>c[0]===k)?.[1];
        put('书名',field('書名'));put('作者',field('作者'));put('出版社',field('出版機構'));
        put('主题词',field('主題標題'));put('丛书名',field('叢書名'));
        const editions=cols.filter(c=>c.length>=3&&isbn(c[0]));
        if(editions.length===1){
          const row=editions[0],d=row.find(v=>/^\d{2,3}\/\d\d$/.test(v));
          put('ISBN',isbn(row[0]));
          if(d)put('出版日期',(Number(d.split('/')[0])+1911)+'.'+d.split('/')[1]);
          if(row.length>=6)put('页数',pages(row[1]));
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
      }else if(host==='ncltw.primo.exlibrisgroup.com'||host==='openlibrary.org'){
        const terms={'書名':'书名','題名':'书名','Title':'书名','作者':'作者','Author':'作者','責任者':'作者','出版者':'出版社','出版社':'出版社','Publisher':'出版社','出版地':'出版地','頁數':'页数','Pages':'页数','出版年月':'出版日期','出版日期':'出版日期','Publication Date':'出版日期','ISBN':'ISBN','叢書名':'丛书名','版本':'版本说明','出版年':'出版日期','標準號碼':'ISBN'};
        if(!/\/search\/?$/.test(path)&&!document.querySelector('#searchbook')){
          for(const [key,name] of Object.entries(terms)){
            const v=next(key);if(v&&!terms[v])put(name,name==='ISBN'?isbn(v):name==='页数'?pages(v):v);
          }
          if(f['ISBN'])put('书名',first('h1'));
        }
      }
      if(f['书名']&&Object.keys(f).length>=2)return {fields:f};
      const match=a=>
        (a.hostname==='meta.nlc.cn'&&a.pathname.startsWith('/v2/detail/'))||
        (a.hostname==='book.douban.com'&&/^\/subject\/\d+\/?$/.test(a.pathname))||
        (a.hostname==='item.kongfz.com'&&/^\/(?:item\/)?book\/\d+/.test(a.pathname))||
        (a.hostname==='webcat.hkpl.gov.hk'&&a.pathname==='/lib/item')||
        (a.hostname==='ncltw.primo.exlibrisgroup.com'&&/^\/(?:nde|discovery)\/fulldisplay\/?$/i.test(a.pathname)&&new URL(a.href).searchParams.has('docid'))||
        (a.hostname==='ndlsearch.ndl.go.jp'&&a.pathname.startsWith('/books/'))||
        (a.hostname==='openlibrary.org'&&/^\/books\/OL\d+M/.test(a.pathname))||
        (a.hostname==='isbn.ncl.edu.tw'&&a.pathname.endsWith('/main_DisplayRecord.php'))||
        (a.hostname==='search.catalog.loc.gov'&&a.pathname.startsWith('/instances/'));
      const list=[...new Set(links.filter(match).map(a=>a.href))];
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
    private var submitted=false
    private func start(_ site:CatalogSource,_ term:String,_ parent:NSWindow) throws -> WKWebView {
        guard web==nil,let url=site.queryURL(term),site.allows(url) else {throw ReaderFailure("请先完成或关闭其他检索窗口。")}
        source=site;query=term;owner=parent;committed=false;failed=false;submitted=false
        let config=WKWebViewConfiguration()
        config.websiteDataStore = Self.worker(site).temporaryData
        config.preferences.inactiveSchedulingPolicy = .none
        let w=WKWebView(frame:NSRect(x:0,y:0,width:1040,height:640),configuration:config)
        web=w;w.navigationDelegate=self;w.uiDelegate=self
        w.load(URLRequest(url:url,timeoutInterval:18))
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
            let state=await inspect(w)
            guard self.web===w,w.url==url,let receive else {return}
            do {
                let hits=try source.hits(state["fields"] as? [String:String] ?? [:],term:query)
                guard !hits.records.isEmpty else {throw ReaderFailure("未找到可用字段。")}
                close();receive(hits.records)
            } catch {status.stringValue=error.localizedDescription}
        }
    }
    func webView(_ w:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        if action.targetFrame?.isMainFrame==false {decisionHandler(.allow);return}
        guard w===web,let u=action.request.url,source.allows(u) else {
            status.stringValue="跳转超出当前检索源范围。";decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ w:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures)->WKWebView? {
        if action.targetFrame==nil,let u=action.request.url,source.allows(u) {w.load(action.request)}
        return nil
    }
    func webView(_ w:WKWebView,didFailProvisionalNavigation n:WKNavigation!,withError e:Error) {
        if w===web,(e as NSError).code != NSURLErrorCancelled {failed=true;status.stringValue="网页连接失败，请稍后重试或更换来源。"}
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
        guard w===web,source == .taiwan,!submitted,let url=w.url,source.allows(url),url.path=="/NEW_ISBNNet/" else {return}
        submitted=true
        w.callAsyncJavaScript(#"""
          const form=document.getElementById("F1"),input=document.getElementById("searchbook");
          if(document.readyState==="loading"||!form||!input||!form.contains(input))return false;
          form.querySelector("select").value=field;input.value=term;
          form.querySelector("button").click();return true;
        """#,arguments:["term":query,"field":CatalogRecord.isbn(query)==nil ? "Title":"ISBN"],in:nil,in:.defaultClient){ [weak self,weak w] result in
            if self?.web===w, (try? result.get()) as? Bool == false {self?.submitted=false}
        }
    }
    @MainActor private func inspect(_ view:WKWebView) async ->[String:Any] {
        guard let u=view.url,source.allows(u) else {return [:]}
        return await withCheckedContinuation { continuation in
            view.evaluateJavaScript(SitePage.inspect,in:nil,in:.defaultClient){result in
                continuation.resume(returning:(try? result.get()) as? [String:Any] ?? [:])
            }
        }
    }
    enum AccessIssue:LocalizedError {
        case verification,unavailable,timeout
        var errorDescription:String? {
            if self == .timeout {return "等待题录超时"}
            return self == .verification ? "请打开检索网页完成验证并核对题录。":"暂时无法读取题录，请打开检索网页或切换来源。"
        }
    }
    @MainActor func lookup(_ site:CatalogSource,term:String,parent:NSWindow) async throws ->CatalogHits {
        let delay=1.4+last.timeIntervalSinceNow
        if delay>0 {try await Task.sleep(nanoseconds:UInt64(delay*1e9))}
        try Task.checkCancellation()
        let view=try start(site,term,parent)
        window.contentView=view
        last=Date()
        defer {if web===view {close()}}
        var opened=false
        let budget:TimeInterval
        switch site {
        case .taiwan:
            // The Taiwan ISBN service is a fallback for Hong Kong publications.
            budget=PublicationRegion.infer(["ISBN":term]).0 == .hongKong ? 10:23
        case .hk:budget=23
        case .primo:budget=12
        default:budget=16
        }
        var deadline=Date().addingTimeInterval(budget)
        while Date()<deadline {
            try await Task.sleep(nanoseconds:450_000_000)
            guard web===view else {throw CancellationError()}
            if failed {throw AccessIssue.unavailable}
            guard committed,let current=view.url else {continue}
            submitTaiwan(view)
            let data=await inspect(view)
            try Task.checkCancellation()
            guard web===view,view.url==current else {continue}
            if data["verify"] as? Bool==true {throw AccessIssue.verification}
            if data["empty"] as? Bool==true {return CatalogHits(records:[])}
            if let fields=data["fields"] as? [String:String],!view.isLoading || fields["ISBN"] != nil {
                return try site.hits(fields,term:term)
            }
            if !opened,let links=data["links"] as? [String],!links.isEmpty {
                guard links.count==1,let url=URL(string:links[0]),site.allows(url),current != url else {
                    throw ReaderFailure("有多个版本，请打开检索网页选择对应图书。")
                }
                opened=true;committed=false
                deadline=max(deadline,Date().addingTimeInterval(8))
                view.load(URLRequest(url:url,timeoutInterval:16))
            }
        }
        throw AccessIssue.timeout
    }
}

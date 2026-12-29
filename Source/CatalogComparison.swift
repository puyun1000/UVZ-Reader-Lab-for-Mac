import AppKit

extension CatalogSource {
    /// One query per provider. All three institutional entry points search the same database.
    func priority(_ fields:CatalogRecord.Fields) -> [CatalogSource] {
        guard self == .automatic else {return [self]}
        var order=regional(fields)
        if !order.isEmpty,CatalogRecord.isbn(fields["ISBN"]) != nil {
            if PublicationRegion.infer(fields).0 == .mainland {order += [.dangdang,.jd]}
            order.append(.google)
        }
        return order
    }
    private func regional(_ fields:CatalogRecord.Fields)->[CatalogSource] {
        switch PublicationRegion.infer(fields).0 {
        case .mainland:
            return resolve(fields) == .zhejiang ? [.zhejiang,.nlc,.douban,.kong] : [.nlc,.douban,.kong,.zhejiang]
        case .taiwan:
            if SetCatalog.press(fields["出版社"] ?? "")==SetCatalog.press("三民書局") {
                return [.sanmin,.taiwan,.primo,.douban,.open]
            }
            if CatalogRecord.isbn(fields["ISBN"]) != nil {return [.taiwan,.sanmin,.primo,.douban,.open]}
            return [.taiwan,.primo,.sanmin,.douban,.open]
        case .hongKong:return [.hkall,.hk,.douban,.taiwan,.open]
        case .japan:return [.ndl,.open,.loc,.douban]
        case .uk:return [.open,.loc,.ndl]
        case .us:return resolve(fields) == .open ? [.open,.loc,.ndl] : [.loc,.open,.ndl]
        case nil:return []
        }
    }
}

struct CatalogComparison {
    typealias Fields=CatalogRecord.Fields
    var steps=[String]()
    var sources=[String]()
    var evidence=[String:[String]]()
    var conflicts=Set<String>()
    private var review=[String:[String]]()
    var values=Fields()
    var originals=[CatalogRecord]()
    private var accepted=[CatalogRecord]()
    var headline:String {
        let matched=sources.isEmpty ? "无确定匹配":"\(sources.count) 个来源匹配"
        return matched+(conflicts.isEmpty ? "":" · \(conflicts.count) 项待核对")
    }
    var result:CatalogHits {
        var combined=CatalogRecord(values:values,source:"综合比对")
        combined.comparison=CatalogAudit(steps:steps,headline:headline,evidence:evidence.merging(review){$0+$1},conflicts:conflicts,matched:sources.count)
        return CatalogHits(records:[combined]+originals)
    }
    func complete(_ local:Fields)->Bool {
        guard sources.count>=2,conflicts.isEmpty else {return false}
        let available=local.filter{!$0.value.isEmpty}.merging(values){a,_ in a}
        var required=["书名","ISBN","作者","出版地","出版社","页数","原书定价","出版日期","中图法分类号","摘要"]
        if !CatalogHits.optionalSubjects(local,candidate:values,mainlandSource:sources.contains(where:{$0.contains("读秀")})) {required.append("主题词")}
        return required.allSatisfy{!available[$0,default:""].isEmpty} && available["出版日期",default:""].count>=7
    }
    private static func place(_ raw:String)->String {
        let key=PageInspection.normalized(raw)
        let aliases=["xianggang":"香港","hongkong":"香港","taipei":"台北","taibei":"台北","taibeishi":"台北市","taipeishi":"台北市",
                     "beijing":"北京","shanghai":"上海","tokyo":"东京","kyoto":"京都","osaka":"大阪"]
        return aliases[key] ?? key
    }
    private static func firstCredit(_ value:String?)->String {
        guard let raw=value?.components(separatedBy:"；").first else {return ""}
        let primary=raw.replacingOccurrences(of:#"[（(][a-zA-Z][^()（）]{1,80}[）)]"#,with:"",options:.regularExpression)
        return PageInspection.normalized(primary).replacingOccurrences(of:"(主编|编著|编着|撰|著|着|编|译)$",with:"",options:.regularExpression)
    }
    private static func same(_ key:String,_ a:String,_ b:String)->Bool {
        if a==b {return true}
        switch key {
        case "ISBN":return CatalogRecord.isbn(a) != nil && CatalogRecord.isbn(a)==CatalogRecord.isbn(b)
        case "出版地":return place(a)==place(b)
        case "出版社":
            if SetCatalog.press(a).count>=2 && SetCatalog.press(a)==SetCatalog.press(b) {return true}
        case "书名":return CatalogHits.titleKey(a)==CatalogHits.titleKey(b)
        case "币种","SS号","DX号","中图法分类号":return false
        case "原书定价":
            if let x=Double(a),let y=Double(b) {return x==y}
            return false
        case "作者":
            let roles=["编著","主编","编校","校注","点校","整理","撰","译注","选编","著","编","译"]
            func role(_ s:String)->String? {
                let simple=s.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? s
                return roles.first{simple.hasSuffix($0)}
            }
            if let x=role(a),let y=role(b),x != y {return false}
        default:break
        }
        return BatchNaming.equivalent(key,a,b)
    }
    // Only compare a missing/extra Han character or a single Han substitution.
    // Numerals and volume markers aren't typographical noise.
    private static func closeTitle(_ a:String,_ b:String)->Bool {
        let x=Array(a),y=Array(b)
        guard min(x.count,y.count)>=7,abs(x.count-y.count)<=1 else {return false}
        let start=zip(x,y).prefix(while:{$0==$1}).count
        let left=x.dropFirst(start),right=y.dropFirst(start)
        let edits=[left.count>=right.count ? left.first:nil,right.count>=left.count ? right.first:nil].compactMap{$0}
        guard !edits.isEmpty,edits.allSatisfy({ c in
            String(c).range(of:"[一-鿿]",options:.regularExpression) != nil && !c.isNumber && !"上下中前后正续增修校订版第卷册辑部篇集编补新初终全".contains(c)
        }) else {return false}
        return left.dropFirst(left.count>=right.count ? 1:0).elementsEqual(right.dropFirst(right.count>=left.count ? 1:0))
    }
    // A short catalog title is useful only when it ends at a real subtitle boundary.
    // The removed part must never be a volume, edition or a time range.
    private static func subtitle(_ long:String,_ shortKey:String)->Bool {
        guard shortKey.count>=2,let colon=long.firstIndex(where:{"：:".contains($0)}),
              CatalogHits.titleKey(String(long[..<colon]))==shortKey else {return false}
        let suffix=String(long[long.index(after:colon)...]).trimmingCharacters(in:.whitespaces)
        let markers=#"[0-9０-９]|[卷冊册辑輯集篇編编版部]|^[（(]?[上中下前后後一二三四五六七八九十甲乙丙丁][）)]?$|第[一二三四五六七八九十百]"#
        return suffix.count>=3 && suffix.range(of:markers,options:.regularExpression)==nil
    }
    private static func imprint(_ x:String?,_ y:String?,city:String?)->Bool {
        func clean(_ raw:String?)->String {
            var name=PageInspection.normalized(raw ?? "")
            name=name.replacingOccurrences(of:"(?:股份)?有限公司$",with:"",options:.regularExpression)
            if let city,!city.isEmpty {
                let place=PageInspection.normalized(city)
                if name.hasPrefix(place),name.count>=place.count+4 {name=String(name.dropFirst(place.count))}
            }
            return name
        }
        let a=clean(x),b=clean(y)
        return a.count>=3 && a==b
    }
    // Some library exports romanize both title and imprint. Only compare
    // complete titles with the same ISBN, year and publisher. No fuzzy pinyin.
    private static func romanized(_ value:String)->String {
        let simplified=value.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? value
        let latin=simplified.applyingTransform(.toLatin,reverse:false) ?? simplified
        return PageInspection.normalized(latin.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX")))
    }
    private static func matchesRomanized(_ local:Fields,_ remote:Fields)->Bool {
        guard let title=local["书名"],let foreign=remote["书名"],
              title.range(of:"[一-鿿]",options:.regularExpression) != nil,
              foreign.range(of:"[A-Za-z]{2}",options:.regularExpression) != nil,
              let l=local["出版社"],let r=remote["出版社"] else {return false}
        let main=foreign.components(separatedBy:" = ").first ?? foreign
        let key=romanized(title)
        guard key.count>=12,key==romanized(main) else {return false}
        func imprintKey(_ p:String)->String {
            romanized(p).replacingOccurrences(of:"(gufen)?youxiangongsi$",with:"",options:.regularExpression)
        }
        let press=imprintKey(l),other=imprintKey(r)
        guard min(press.count,other.count)>=8 else {return false}
        if press==other {return true}
        // Hong Kong imprint suffix (香港) and 出版/出版社 are catalogue variants.
        return (l.contains("（香港）") && press==other+"xianggang") ||
            (l.contains("出版有限公司") && press+"she"==other)
    }
    private static func qualify(_ row:CatalogRecord,local:Fields,partial:Bool,site:CatalogSource)->String? {
        guard row.warning.isEmpty || row.warning=="封面编号未确定" else {return nil}
        let m=row.values
        let expected=CatalogPart(local),candidate=CatalogPart(m)
        guard expected.compatible(with:candidate) else {return nil}
        let a=expected.title,b=candidate.title
        let id=CatalogRecord.isbn(local["ISBN"]),other=CatalogRecord.isbn(m["ISBN"])
        if site.retail {
            guard let id,id==other,!a.isEmpty,a==b,!partial else {return nil}
        }
        let differences=row.conflicts(local)
        guard !b.isEmpty,!differences.contains(where:{["ISBN","SS号","DX号","数字版次","版本说明"].contains($0)}) else {return nil}
        func agrees(_ k:String)->Bool {
            guard let x=local[k],!x.isEmpty,let y=m[k],!y.isEmpty else {return false}
            return same(k,x,y)
        }
        let author=agrees("作者"),press=agrees("出版社"),date=agrees("出版日期")
        let linked=site.duxiu && (agrees("DX号") || (!row.inferredSS && agrees("SS号")))
        let isbn=id != nil && id==other
        if [.taiwan,.primo,.sanmin].contains(site),!partial {
            let publisher=SetCatalog.press(local["出版社"] ?? "")
            let samePublisher=publisher.count>=2 && publisher==SetCatalog.press(m["出版社"] ?? "")
            let year=String(local["出版日期",default:""].prefix(4))
            let sameYear=year.count==4 && year==String(m["出版日期",default:""].prefix(4))
            let credit=firstCredit(local["作者"])
            let sameWriter=credit.count>=2 && credit==firstCredit(m["作者"])
            if isbn,samePublisher,sameYear,sameWriter,expected.volumes==candidate.volumes,
               a==b || closeTitle(a,b) {return "台湾 ISBN、责任者、出版社及出版年吻合"}
            if !a.isEmpty,a==b,samePublisher,sameYear,(author || sameWriter),other != nil,
               (expected.edition ?? "1")==(candidate.edition ?? "1"),local["版本说明"]==m["版本说明"],
               date || local["出版日期"]?.count==4 {
                return "台湾题名、分册、责任者与出版项互证"
            }
        }
        if site == .taiwan,isbn,date,!partial,expected.volumes.isEmpty,candidate.volumes.isEmpty {
            let raw=local["书名",default:""]
            let seriesTitle=raw.replacingOccurrences(of:#"^\d{1,3}\s+"#,with:"",options:.regularExpression)
            let numbered=seriesTitle != raw && !local["丛书名",default:""].isEmpty && CatalogPart.normalize(seriesTitle)==b
            let credits=Set(local["作者",default:""].components(separatedBy:"；").map(CatalogPart.normalize).filter{$0.count>=3})
            let otherCredits=Set(m["作者",default:""].components(separatedBy:"；").map(CatalogPart.normalize))
            let publisher=SetCatalog.press(m["出版社"] ?? "")
            let imprint=publisher.count>=2 && local["出版社",default:""].components(separatedBy:"，").contains {
                SetCatalog.press($0).replacingOccurrences(of:"书局$",with:"",options:.regularExpression)==publisher
            }
            if (numbered || a==b) && (press || imprint) && !credits.isDisjoint(with:otherCredits) {
                return "台湾 ISBN、出版项与责任者互证"
            }
        }
        if site == .ndl, !partial,!a.isEmpty,a==b,press,
           firstCredit(local["作者"]).count>=2,firstCredit(local["作者"])==firstCredit(m["作者"]),
           date || isbn || local["出版日期"].map({String($0.prefix(4))})==m["出版日期"] && m["出版日期"]?.count==4 {return "日本国会图书馆题名、卷次与出版信息核准"}
        if differences.contains("出版日期"),local["出版日期"]?.prefix(4) != m["出版日期"]?.prefix(4) {return nil}
        let samePress=press || imprint(local["出版社"],m["出版社"],city:local["出版地"])
        let credit=firstCredit(local["作者"])
        let mainCredit=credit.count>=2 && credit==firstCredit(m["作者"])
        if site == .open,isbn,date,!partial,expected.volumes.isEmpty,
           expected.edition==candidate.edition,local["版本说明",default:""]==m["版本说明",default:""],
           matchesRomanized(local,m) {
            return "ISBN、题名拼音、出版年和出版社核准"
        }
        if differences.contains("作者") && differences.contains("出版社") && !samePress && !mainCredit {return nil}
        // A truncated result list cannot establish uniqueness. A public title
        // search returns one opened detail (partial because the query was a title).
        if partial && (site.duxiu || other==nil) {return nil}
        if isbn,linked,date,author,!a.isEmpty,
           let series=local["丛书名"],!series.isEmpty,agrees("丛书名"),
           b==CatalogHits.titleKey(series)+a {
            return "读秀编号、ISBN 与去丛书名前缀后的完整题名核准"
        }
        if isbn,author,press,date,a != b,expected.volumes.isEmpty {
            func withoutArticle(_ text:String)->String {
                PageInspection.normalized(text.replacingOccurrences(of:#"(?i)^(?:a|an|the)\s+"#,with:"",options:.regularExpression))
            }
            let key=withoutArticle(local["书名",default:""])
            if key.count>=8,key==withoutArticle(m["书名",default:""]) {return "ISBN、英文题名与出版信息核准"}
        }
        if a==b || a.isEmpty {
            if linked {return "读秀编号核准"}
            if isbn {return "ISBN 核准"}
            if id==nil,other != nil,(author && (press || date) || press && date && agrees("页数")),
               !differences.contains("作者"),!differences.contains("出版社") {return "题名与出版信息互证"}
        } else if isbn && date && (author || (samePress && (mainCredit || min(a.count,b.count)>=4))) &&
                  (subtitle(local["书名",default:""],b) || subtitle(m["书名",default:""],a)) {
            return "ISBN、主标题与出版信息核准"
        } else if isbn && (author || press) && date && !differences.contains("作者") && !differences.contains("出版社"),
                  closeTitle(a,b) {
            return "ISBN 与出版信息吻合，题名差一字"
        }
        return nil
    }
    mutating func include(_ hits:CatalogHits,site:CatalogSource,local:Fields) {
        let name=site.rawValue
        let rows=hits.records.map { record -> CatalogRecord in
            var r=record;r.source=name;return r
        }
        originals+=rows
        guard !rows.isEmpty else {steps.append(name+" 未找到");return}
        // Only a unique, complete edition may contribute. A mismatched volume cannot cast a vote.
        let key=CatalogRecord.isbn(local["ISBN"])
        var candidates=rows.compactMap { row -> (CatalogRecord,String)? in
            guard let reason=Self.qualify(row,local:local,partial:hits.partial,site:site) else {return nil}
            return (row,reason)
        }
        if candidates.isEmpty,!hits.partial,!site.retail {
            let shared=rows.filter{SetCatalog.shared($0,local,site:site)}
            if shared.count==1,var common=shared.first {
                // An independently identified parent can supply only shared fields.
                common.values=common.values.filter{["作者","丛书名","出版社","出版地","主题词"].contains($0.key)}
                if !common.values.isEmpty {candidates=[(common,"整套题录仅核对共用字段")]}
            }
        }
        if site == .ndl,candidates.isEmpty,!hits.partial {
            if let group=SetCatalog.sequence(rows,local){candidates=[(group,"全套分册与出版起止年互证")]}
            else {
                let expected=CatalogPart(local),credit=Self.firstCredit(local["作者"])
                let works=rows.filter { item in
                    let m=item.values,part=CatalogPart(m)
                    return item.warning.isEmpty && !expected.title.isEmpty && part.title==expected.title &&
                        expected.compatible(with:part) && credit.count>=2 && credit==Self.firstCredit(m["作者"]) &&
                        local["出版社"] != nil && local["出版社"]==m["出版社"] &&
                        m["版本说明"]==local["版本说明"] && m["数字版次"]==local["数字版次"] &&
                        !item.conflicts(local).contains("ISBN")
                }
                let topics=works.compactMap{$0.values["主题词"]}
                if var common=works.first,let first=topics.first,Set(topics.map(CatalogPart.normalize)).count==1 {
                    common.values=["主题词":first]
                    candidates=[(common,"同著作与卷次，仅核对主题词")]
                }
            }
        }
        guard candidates.count==1,var record=candidates.first?.0,let reason=candidates.first?.1 else {
            let expected=CatalogPart(local)
            if let key,let entry=rows.first(where:{CatalogRecord.isbn($0.values["ISBN"])==key}),
               !expected.compatible(with:CatalogPart(entry.values)) {
                steps.append(name+" 同号题录的分册或版次不一致，仅供核对")
            } else {steps.append(name+" 仅供核对")}
            // Keep different titles/volumes separate, even when ISBN matches a whole set.
            if let key,rows.count==1,let row=rows.first,CatalogRecord.isbn(row.values["ISBN"])==key {
                for (field,value) in row.values where !value.isEmpty {
                    review[field,default:[]].append(name+"（仅核对）  "+value)
                }
            }
            return
        }
        if reason=="台湾 ISBN、出版项与责任者互证" {
            record.values=record.values.filter{["ISBN","主题词","出版地","原书定价","币种","页数"].contains($0.key)}
        }
        if reason=="ISBN、题名拼音、出版年和出版社核准" {
            // Retain the original entry for review. A romanized record can
            // credit the translator rather than the principal author.
            record.values=record.values.filter{["ISBN","出版日期","主题词","出版地"].contains($0.key)}
            if let city=record.values["出版地"] {
                let place=Self.place(city)
                record.values["出版地"]=place.range(of:"[一-鿿]",options:.regularExpression) != nil ? place:nil
            }
        }
        if site.isbnOnly {
            // Retain the verbatim record for manual comparison. A bare year
            // cannot replace a month, nor a romanized imprint a Chinese one.
            if record.values["书名",default:""].range(of:"[一-鿿]",options:.regularExpression) != nil,
               record.values["出版社",default:""].range(of:"[一-鿿]",options:.regularExpression)==nil {
                record.values["出版社"]=nil
            }
            if let author=local["作者"],!author.isEmpty,let value=record.values["作者"],
               Self.firstCredit(author)==Self.firstCredit(value),author.count>value.count {
                record.values["作者"]=nil
            }
        }
        if record.inferredSS {record.values["SS号"]=nil}
        if CatalogHits.optionalSubjects(local,candidate:record.values,mainlandSource:site.duxiu) {
            record.values["主题词"]=nil // Original title record remains available for manual adoption.
        }
        let matched=record.values
        var different=[String]()
        for (field,value) in matched where !value.isEmpty {
            evidence[field,default:[]].append(name+"  "+value)
            if field != "参考文献格式",let old=local[field],!old.isEmpty,!Self.same(field,old,value) {conflicts.insert(field);different.append(field)}
        }
        steps.append(name+" · "+reason+(different.isEmpty ? "":" · 待核对 "+different.sorted().joined(separator:"、")))
        sources.append(name)
        accepted.append(record)
        // Never combine unrelated editions when the local record lacks an identifier.
        for field in ["ISBN","SS号","DX号","版本说明","数字版次"] {
            let ids=accepted.compactMap{$0.values[field]}.filter{!$0.isEmpty}
            if let first=ids.first,ids.dropFirst().contains(where:{!Self.same(field,first,$0)}) {
                conflicts.insert(field);steps.append("来源版本冲突，暂停补齐");values=[:];return
            }
        }
        // Compare every pair. A year alone must not mask two different months.
        values=[:]
        for field in BookMetadata.formFields {
            let supplied=accepted.compactMap{$0.values[field]}.filter{!$0.isEmpty}
            guard var best=supplied.first else {continue}
            for value in supplied.dropFirst() {
                if !Self.same(field,best,value) {conflicts.insert(field);break}
                if field=="出版地",value.range(of:"[一-鿿]",options:.regularExpression) != nil {best=value}
                if ["出版日期","作者"].contains(field),value.count>best.count {best=value}
            }
            // A catalog may count the whole physical volume instead of the numbered body.
            if field=="页数",supplied.count<2 {continue}
            if field=="出版地",best.range(of:"^[a-zA-Z ]+$",options:.regularExpression) != nil {
                let chinese=Self.place(best)
                if chinese.range(of:"[一-鿿]",options:.regularExpression) != nil {best=chinese}
            }
            if !conflicts.contains(field) {values[field]=best}
        }
        if conflicts.contains("原书定价") || conflicts.contains("币种") {
            values["原书定价"]=nil;values["币种"]=nil
        }
        if !conflicts.isDisjoint(with:["作者","书名","出版地","出版社","出版日期","数字版次","版本说明"]) {
            values["参考文献格式"]=nil
        }
    }
}

struct CatalogAudit {
    let steps:[String],headline:String,evidence:[String:[String]],conflicts:Set<String>,matched:Int
}

@MainActor final class CatalogRun {
    private var unavailable=Set<CatalogSource>()
    // A slow fallback on foreign imprints must not disable a region's primary catalog.
    private struct TimeoutKey:Hashable {let site:CatalogSource;let region:PublicationRegion?}
    private var timeouts=[TimeoutKey:Int]()
    private var retryAfter=[TimeoutKey:Date]()
    var clock:()->Date = {Date()}
    private struct Key:Hashable {
        let site:CatalogSource,term:String,edition:[String]
        init(site:CatalogSource,term:String,fields:CatalogRecord.Fields) {
            self.site=site;self.term=term
            edition=["书名","作者","出版社","数字版次","版本说明","出版日期","ISBN","SS号","DX号"].map{fields[$0,default:""]}
        }
    }
    private var cache=[Key:CatalogHits]()
    typealias Request=@MainActor (CatalogSource,CatalogRecord.Fields,String?,@escaping(String)->Void) async throws -> CatalogHits
    func search(_ choice:CatalogSource,fields:CatalogRecord.Fields,on parent:NSWindow,query:String?=nil,
                progress:@escaping(String)->Void) async throws ->CatalogHits {
        try await collect(choice,fields:fields,query:query,parallel:true,progress:progress) { site,input,term,report in
            try await site.search(input,on:parent,query:term,allowSkip:choice == .automatic,progress:report)
        }
    }
    func collect(_ choice:CatalogSource,fields:CatalogRecord.Fields,query:String?=nil,parallel:Bool=false,progress:@escaping(String)->Void,
                 request:@escaping Request) async throws ->CatalogHits {
        let order=choice.priority(fields)
        guard !order.isEmpty else {throw ReaderFailure(CatalogSource.recommendation(fields).1)}
        let region=PublicationRegion.infer(fields).0
        func paused(_ site:CatalogSource)->Bool {
            if unavailable.contains(site) {return true}
            let key=TimeoutKey(site:site,region:region)
            if let date=retryAfter[key] {return clock()<date}
            return false
        }
        var check=CatalogComparison()
        // At most two different providers in flight. Only prefetch the same verified ISBN.
        // Apply responses in priority order, never completion order.
        var ahead:(Key,Task<CatalogHits,Error>)?
        defer {ahead?.1.cancel()}
        func fetch(_ site:CatalogSource,_ input:CatalogRecord.Fields,_ term:String?,
                   _ report:@escaping(String)->Void) async throws ->CatalogHits {
            let key=Key(site:site,term:term ?? CatalogHits.terms(input).first ?? "",fields:input)
            let reusable=parallel && choice == .automatic && !site.duxiu
            if reusable,let hit=cache[key] {
                check.steps.append(site.rawValue+" 复用本批结果")
                return hit
            }
            let hit:CatalogHits
            if let (expected,task)=ahead,expected.site==site,expected != key {
                // An earlier provider may have supplied an ISBN while a title
                // lookup occupied this same WebKit controller. Release it first.
                ahead=nil;task.cancel();_=await task.result
                try Task.checkCancellation()
            }
            if let (expected,task)=ahead,expected==key {
                ahead=nil
                hit=try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
            } else {
                hit=try await request(site,input,term,report)
            }
            try Task.checkCancellation()
            if reusable,!hit.records.isEmpty,!hit.partial,cache.count<128 {cache[key]=hit}
            return hit
        }
        // A Taiwanese title is already in the local draft. Prefetch one independent public
        // catalogue when no ISBN is available, then consume in source priority order.
        if parallel,choice == .automatic,region == .taiwan,query==nil,CatalogRecord.isbn(fields["ISBN"])==nil,
           let term=CatalogHits.terms(fields).first,let second=order.dropFirst().first(where:{!paused($0) && !$0.duxiu && $0 != .open}),
           !paused(order[0]) {
            let key=Key(site:second,term:term,fields:fields)
            if cache[key]==nil {ahead=(key,Task { @MainActor in try await request(second,fields,nil){_ in} })}
        }
        for (i,site) in order.enumerated() {
            try Task.checkCancellation()
            if site.isbnOnly,choice == .automatic,let query,CatalogRecord.isbn(query)==nil {continue}
            if region == .taiwan,choice == .automatic,site == .open,CatalogRecord.isbn(fields["ISBN"]) == nil,CatalogRecord.isbn(check.values["ISBN"]) == nil {continue}
            if choice == .automatic,paused(site) {
                check.steps.append(site.rawValue+(unavailable.contains(site) ? " 本轮暂停":" 暂时连接失败，稍后恢复"))
                continue
            }
            let prefix="\(i+1)/\(order.count) "+site.rawValue
            progress(prefix)
            do {
                var input=fields
                if query==nil,fields["ISBN",default:""].isEmpty,let isbn=CatalogRecord.isbn(check.values["ISBN"]) {
                    input["ISBN"]=isbn
                }
                if parallel,choice == .automatic,ahead==nil,i+1<order.count,
                   let isbn=CatalogRecord.isbn(input["ISBN"]),query==nil || query==isbn,
                   let other=order.dropFirst(i+1).first(where:{!paused($0)}),!other.duxiu,!other.isbnOnly {
                    let hk=CatalogHits.terms(input).dropFirst().first
                    let prefetchTerm=other == .hk && query==nil && (hk?.count ?? 0)>=4 ? hk ?? isbn:isbn
                    let key=Key(site:other,term:prefetchTerm,fields:input)
                    if cache[key]==nil {
                        let snapshot=input
                        ahead=(key,Task { @MainActor in
                            try Task.checkCancellation()
                            return try await request(other,snapshot,other == .hk ? prefetchTerm:query){_ in}
                        })
                    }
                }
                // HKPL can replace a valid ISBN with a different suggested number.
                // With a usable title, query that first, but still check the original ISBN.
                let hkTitle=CatalogHits.terms(input).dropFirst().first
                let titleFirst=site == .hk && choice == .automatic && query==nil &&
                    CatalogRecord.isbn(input["ISBN"]) != nil && (hkTitle?.count ?? 0)>=4
                var hits=try await fetch(site,input,titleFirst ? hkTitle:query){progress(prefix+" · "+$0)}
                try Task.checkCancellation()
                if choice == .automatic,!site.duxiu,site != .open,!site.isbnOnly,hits.records.isEmpty,
                   !(site == .taiwan && region == .hongKong),site != .hkall,
                   let isbn=CatalogRecord.isbn(input["ISBN"]),query==nil || CatalogRecord.isbn(query)==isbn,
                   let title=CatalogHits.terms(input).dropFirst().first,
                   title.range(of:"(出版社|出版公司|出版会|書店|书店|書局|书局)$",options:.regularExpression)==nil {
                    let label=titleFirst ? "书名未找到，改查 ISBN":"ISBN 未找到，改查书名"
                    check.steps.append(site.rawValue+" "+label)
                    hits=try await fetch(site,input,titleFirst ? isbn:title){progress(prefix+" · "+label+" · "+$0)}
                    try Task.checkCancellation()
                    // A title hit from a public detail page must still carry the exact ISBN.
                    if hits.records.count==1,CatalogRecord.isbn(hits.records[0].values["ISBN"])==isbn {
                        hits.partial=false
                    }
                }
                timeouts[TimeoutKey(site:site,region:region)]=nil
                retryAfter[TimeoutKey(site:site,region:region)]=nil
                try Task.checkCancellation()
                if choice != .automatic {return hits}
                check.include(hits,site:site,local:fields)
                if check.complete(fields) {break}
            } catch {
                if Task.isCancelled || error is CancellationError {throw CancellationError()}
                let transient=error as? SiteBrowser.AccessIssue == .unavailable || (error as? URLError)?.code == .networkConnectionLost
                if error as? SiteBrowser.AccessIssue == .timeout || (error as? URLError)?.code == .timedOut ||
                    (transient && !site.duxiu) {
                    let key=TimeoutKey(site:site,region:region)
                    timeouts[key,default:0]+=1
                    if timeouts[key,default:0]>=2 {retryAfter[key]=clock().addingTimeInterval(region == .taiwan ? 180:60)}
                } else if error is SiteBrowser.AccessIssue || error is URLError || (site.duxiu && choice == .automatic) {
                    unavailable.insert(site)
                }
                if choice != .automatic {throw error}
                check.steps.append(site.rawValue+" · "+error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        return check.result
    }
}

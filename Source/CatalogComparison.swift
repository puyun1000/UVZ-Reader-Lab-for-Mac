import AppKit

extension CatalogSource {
    /// One query per provider. All three institutional entry points search the same database.
    func priority(_ fields:CatalogRecord.Fields) -> [CatalogSource] {
        guard self == .automatic else {return [self]}
        switch PublicationRegion.infer(fields).0 {
        case .mainland:
            return resolve(fields) == .zhejiang ? [.zhejiang,.nlc,.douban,.kong] : [.nlc,.douban,.kong,.zhejiang]
        case .taiwan:return [.taiwan,.primo,.douban,.open]
        case .hongKong:return [.hk,.douban,.taiwan,.open]
        case .japan:return [.ndl,.open,.loc,.douban]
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
        let required=["书名","ISBN","作者","出版地","出版社","页数","原书定价","出版日期","中图法分类号","主题词","摘要"]
        return required.allSatisfy{!available[$0,default:""].isEmpty} && available["出版日期",default:""].count>=7
    }
    private static func same(_ key:String,_ a:String,_ b:String)->Bool {
        if a==b {return true}
        switch key {
        case "ISBN":return CatalogRecord.isbn(a) != nil && CatalogRecord.isbn(a)==CatalogRecord.isbn(b)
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
    mutating func include(_ hits:CatalogHits,site:CatalogSource,local:Fields) {
        let name=site.rawValue
        let rows=hits.records.map { record -> CatalogRecord in
            var r=record;r.source=name;return r
        }
        originals+=rows
        guard !rows.isEmpty else {steps.append(name+" 未找到");return}
        // Only a unique, complete edition may contribute. A mismatched volume cannot cast a vote.
        let key=CatalogRecord.isbn(local["ISBN"])
        let title=CatalogHits.titleKey(local["书名",default:""])
        var candidates=[CatalogRecord]()
        if !hits.partial,let key {
            candidates=rows.filter { row in
                let other=CatalogHits.titleKey(row.values["书名",default:""])
                guard row.warning.isEmpty, !other.isEmpty,title.isEmpty || title==other,
                      CatalogRecord.isbn(row.values["ISBN"])==key else {return false}
                return row.conflicts(local).allSatisfy{!["SS号","DX号","数字版次","版本说明"].contains($0)}
            }
        } else if let index=hits.uniqueIndex(for:local) {
            candidates=[rows[index]]
        }
        guard candidates.count==1,var record=candidates.first else {
            steps.append(name+" 仅供核对")
            // Keep different titles/volumes separate, even when ISBN matches a whole set.
            if let key,rows.count==1,let row=rows.first,CatalogRecord.isbn(row.values["ISBN"])==key {
                for (field,value) in row.values where !value.isEmpty {
                    review[field,default:[]].append(name+"（仅核对）  "+value)
                }
            }
            return
        }
        if record.inferredSS {record.values["SS号"]=nil}
        let matched=record.values
        let reasons=record.conflicts(local).filter{$0 != "书名"}
        let mismatch=reasons.contains(where:{["出版社","出版日期","作者"].contains($0)}) ||
            ["页数","丛书名"].contains{ k in
                guard let a=local[k],!a.isEmpty,let b=matched[k],!b.isEmpty else {return false}
                return !Self.same(k,a,b)
            }
        for (field,value) in matched where !value.isEmpty {
            evidence[field,default:[]].append(name+"  "+value)
            if field != "参考文献格式",let old=local[field],!old.isEmpty,!Self.same(field,old,value) {conflicts.insert(field)}
        }
        if mismatch {
            steps.append(name+" 版本待核对")
        } else {
            steps.append(name+" 匹配")
            sources.append(name)
            accepted.append(record)
        }
        // Compare every pair. A year alone must not mask two different months.
        values=[:]
        for field in BookMetadata.formFields {
            let supplied=accepted.compactMap{$0.values[field]}.filter{!$0.isEmpty}
            guard var best=supplied.first else {continue}
            for value in supplied.dropFirst() {
                if !Self.same(field,best,value) {conflicts.insert(field);break}
                if ["出版日期","作者"].contains(field),value.count>best.count {best=value}
            }
            // A catalog may count the whole physical volume instead of the numbered body.
            if field=="页数",supplied.count<2 {continue}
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
    private var timeouts=[CatalogSource:Int]()
    typealias Request=(CatalogSource,CatalogRecord.Fields,String?,@escaping(String)->Void) async throws -> CatalogHits
    func search(_ choice:CatalogSource,fields:CatalogRecord.Fields,on parent:NSWindow,query:String?=nil,
                progress:@escaping(String)->Void) async throws ->CatalogHits {
        try await collect(choice,fields:fields,query:query,progress:progress) { site,input,term,report in
            try await site.search(input,on:parent,query:term,allowSkip:choice == .automatic,progress:report)
        }
    }
    func collect(_ choice:CatalogSource,fields:CatalogRecord.Fields,query:String?=nil,progress:@escaping(String)->Void,
                 request:Request) async throws ->CatalogHits {
        let order=choice.priority(fields)
        guard !order.isEmpty else {throw ReaderFailure(CatalogSource.recommendation(fields).1)}
        var check=CatalogComparison()
        for (i,site) in order.enumerated() {
            try Task.checkCancellation()
            if choice == .automatic,unavailable.contains(site) {
                check.steps.append(site.rawValue+" 本轮暂停")
                continue
            }
            let prefix="\(i+1)/\(order.count) "+site.rawValue
            progress(prefix)
            do {
                var input=fields
                if query==nil,fields["ISBN",default:""].isEmpty,let isbn=CatalogRecord.isbn(check.values["ISBN"]) {
                    input["ISBN"]=isbn
                }
                var hits=try await request(site,input,query){progress(prefix+" · "+$0)}
                try Task.checkCancellation()
                if choice == .automatic,!site.duxiu,site != .open,hits.records.isEmpty,
                   let isbn=CatalogRecord.isbn(input["ISBN"]),query==nil || CatalogRecord.isbn(query)==isbn,
                   let title=CatalogHits.terms(input).dropFirst().first,
                   title.range(of:"(出版社|出版公司|出版会|書店|书店|書局|书局)$",options:.regularExpression)==nil {
                    check.steps.append(site.rawValue+" ISBN 未找到，改查书名")
                    hits=try await request(site,input,title){progress(prefix+" · 改查书名 · "+$0)}
                    try Task.checkCancellation()
                    // A title hit from a public detail page must still carry the exact ISBN.
                    if hits.records.count==1,CatalogRecord.isbn(hits.records[0].values["ISBN"])==isbn {
                        hits.partial=false
                    }
                }
                timeouts[site]=nil
                try Task.checkCancellation()
                if choice != .automatic {return hits}
                check.include(hits,site:site,local:input)
                if check.complete(fields) {break}
            } catch {
                if Task.isCancelled || error is CancellationError {throw CancellationError()}
                if error as? SiteBrowser.AccessIssue == .timeout || (error as? URLError)?.code == .timedOut {
                    timeouts[site,default:0]+=1
                    if timeouts[site,default:0]>=2 {unavailable.insert(site)}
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

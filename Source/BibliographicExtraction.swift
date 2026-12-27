import AppKit

struct BibliographicValue: Codable {
    let field: String
    let value: String
    let source: String
    var inferred = false
}
struct BibliographicAnalysis {
    var values: [String:String]
    var evidence: [BibliographicValue]
    var notes: [String]
}
/// Keep description, subject access and registration separate.
/// GB/T 12451-2001 §§4–7; GB/T 12451-2023 §§5,7,8 and Appendix A.
/// Unknown layouts stay unresolved. No character or date is silently invented.
enum BibliographicExtraction {
    static func isCopyright(_ text: String) -> Bool {
        text.range(of:"(?i)ISBN|在版[编編]目|[版版][权權]|出版品預行編目|copyright|all rights reserved|初版.*[発發]行|[発發]行[者所日]",options:.regularExpression) != nil
    }
    static func clean(_ text: String) -> String { text.trimmingCharacters(in:CharacterSet(charactersIn:" \t\n.。—–―−－─-、,，;；")) }
    static func normalize(_ text: String) -> String {
        var value = text.components(separatedBy:"\r").map { line in
            guard line.range(of:#"[①-⑩]"#,options:.regularExpression) != nil else {return line.precomposedStringWithCompatibilityMapping}
            return line.map { ch in
                "①②③④⑤⑥⑦⑧⑨⑩".contains(ch) ? String(ch):String(ch).precomposedStringWithCompatibilityMapping
            }.joined()
        }.joined(separator:"\n")
        // Normalize labels only; retain traditional characters in bibliographic values.
        for (a,b) in [("圖書在版編目","图书在版编目"),("國家圖書館出版品預行編目","图书在版编目"),("出版品預行編目","图书在版编目")] { value = value.replacingOccurrences(of:a,with:b) }
        for (a,b) in [("出版機構","出版社"),("出版單位","出版社"),("出版機关","出版社"),("出版日期","出版日期"),("初版日期","出版日期"),("初版年月","出版日期"),("出版年月","出版年月"),("總經銷","总经销"),("書名","书名"),("叢書名","丛书名"),("叢書","丛书"),("出版時間","出版时间"),("出版發行","出版发行"),("總頁數","总页数"),("頁數","页数"),("責任編輯","责任编辑"),("內容提要","内容提要"),("內容簡介","内容简介"),("編著","编著"),("著譯者","著译者")] {
            value = value.replacingOccurrences(of:"(?m)^"+a+"(?=[ \\t:：=]|$)",with:b,options:.regularExpression)
        }

        return value.replacingOccurrences(of:"(?m)^(作|著|编)[ \\t]*\\n[ \\t]*(者|著)",with:"$1$2",options:.regularExpression)
    }
    static func first(_ pattern: String,_ text: String) -> String? { BookMetadata.captures(pattern,text).first?.first }
    static func validDate(_ text: String) -> String? {
        let value = clean(text)
        let eraValue=value.replacingOccurrences(of:" ",with:"")
        if let era = BookMetadata.captures("^(?:中華)?(民國|民国|令和|平成|昭和)(元|[0-9]{1,3})年[ ]*(0?[1-9]|1[0-2])月(?:[0-9]{1,2}日)?$",eraValue).first,let base = ["民國":1911,"民国":1911,"令和":2018,"平成":1988,"昭和":1925][era[0]],let year = era[1] == "元" ? 1 : Int(era[1]),let month = Int(era[2]) {
            return String(base+year)+String(format:".%02d",month)
        }
        let months = ["January","February","March","April","May","June","July","August","September","October","November","December"]
        for (index,month) in months.enumerated() {
            let pattern = "^(?:"+month+"|"+String(month.prefix(3))+"[.]?)[ ]+(?:[0-9]{1,2}[,]?[ ]+)?([12][0-9]{3})$"
            if let year = first(pattern,value) { return year+String(format:".%02d",index+1) }
        }
        guard let groups = BookMetadata.captures("^([12][0-9]{3})(?:[.年/-]\\s*(0?[1-9]|1[0-2])月?(?:[./-][0-9]{1,2})?)?$",value).first else { return nil }
        return groups[0] + (Int(groups[1]).map { String(format:".%02d",$0) } ?? "")
    }
    static func isbns(_ text: String) -> [String] {
        // ISBN may wrap after a hyphen, including a final isolated check digit.
        let lines = text.components(separatedBy:.newlines)
        var output: [String] = []
        for (index,line) in lines.enumerated() {
            guard var raw = first("(?:ISBN|IS[BE]N|ISBV|TSBN)\\s*[:：]?\\s*([0-9][0-9Xx \\t－–-]{0,40})",line) ?? (line.trimmingCharacters(in:.whitespaces).uppercased() == "ISBN" ? "" : nil) else { continue }
            var next = index+1
            while next<lines.count && next<=index+2 {
                let digits = raw.filter { $0.isNumber || $0 == "X" || $0 == "x" }
                if digits.count>=13 { break }
                let continuation = lines[next].trimmingCharacters(in:.whitespaces)
                guard continuation.range(of:"^[0-9Xx－– -]+$",options:.regularExpression) != nil else { break }
                raw += continuation; next += 1
            }
            let digits = raw.filter { $0.isNumber || $0 == "X" || $0 == "x" }.uppercased()
            if CopyrightMetadata.validISBN(digits) { output.append(digits) }
        }
        return output
    }
    static func labels(_ lines: [String]) -> [String:String] {
        var result: [String:String] = [:]
        let patterns: [(String,String)] = [
            ("书名","(?:书\\s*名|書\\s*名|タイトル|Title|Book Title)"),("作者","(?:作\\s*者|著\\s*者|编\\s*著|著\\s*译\\s*者|著者名|編者|Author(?:s)?|Written by)"),
            ("丛书名","(?:(?:丛|从)\\s*书\\s*名|丛\\s*书|叢書名|シリーズ(?:名)?|Series)"),("出版社","(?:出\\s*版\\s*社|出版发行|出版者|[発發]行(?:所|者)|Publisher|Published by)"),
            ("出版日期","(?:出版日期|出版时间|出版年月|初版日期|初版年月|初版|[発發]行(?:年月日|日)|Publication date|Date of publication|Published)"),("页数","(?:总页数|页数|ページ数|Pages|Page count)"),
            ("出版地","(?:出版地|出版地点)"),("形态项","(?:形态项|形态|形態項|形態)"),
            ("中图法分类号","(?:中图法分类号|中图分类号|中圖分類號|中圖法分類號|分类号|分類號)"),("主题词","(?:主题词|主題詞)"),
            ("参考文献格式","(?:参考文献格式|引文格式)"),("版本说明","(?:版本说明|版本)"),("数字版次","版次"),
            ("SS号","(?:SS\\s*号|SSID)"),("DX号","(?:DX\\s*号|DXID)"),
            ("摘要","(?:摘要|内容提要|内容简介|Abstract|Summary)")]
        func production(_ line: String) -> Bool { line.range(of:"^(?:责任编辑|责任校对|装帧设计|封面设计|版式设计|印刷|定价|开本|字数|电话|地址|书号|ISBN|.*第.*[版印])",options:.regularExpression) != nil }
        for (index,line) in lines.enumerated() {
            for (key,label) in patterns where result[key] == nil {
                var value = first("^(?:"+label+")[ \\t:：=]+(.+)$",line)
                if value == nil,line.range(of:"^(?:"+label+")[ \\t:：=]*$",options:.regularExpression) != nil,index+1<lines.count,!production(lines[index+1]) { value = lines[index+1] }
                if let value, (!production(value) || ["数字版次","版本说明"].contains(key)) { result[key] = clean(value) }
            }
        }
        // Explicit bibliographic dates only, not an arbitrary year elsewhere in the imprint.
        if let value = result["出版日期"] {
            let trimmed = value.replacingOccurrences(of:"([12][0-9]{3}年[0-9]{1,2}月)[0-9]{1,2}日.*$",with:"$1",options:.regularExpression)
            result["出版日期"] = validDate(trimmed)
        }
        for key in ["页数","SS号","DX号"] {
            if let value = result[key] { result[key] = first("^([0-9]{1,20})(?:\\s*(?:页|頁|ページ|pages?))?$",value) }
        }
        return result
    }
    static func priceFields(_ text: String) -> [String: String] {
        let text = text.precomposedStringWithCompatibilityMapping
        let label = #"(?i)(?:原[书書])?定\s*[价價]\s*[:：=]?\s*"#
        let currency = #"人民币|人民幣|CNY|RMB|港币|港幣|HKD|HK\$|新台幣|新臺幣|台幣|臺幣|TWD|NT\$|USD|US\$|¥|\$"#
        let amount = #"([0-9]{1,7}(?:\.[0-9]{1,2})?)"#
        let pattern = label + "(?:(" + currency + #")\s*)?"# + amount
            + #"(?![0-9.])\s*(?:("# + currency + #")|[元圆圓])?(?=\s|$|[，,。；;）)])"#
        let matches = BookMetadata.captures(pattern,text).compactMap { entry -> (String, Decimal, String)? in
            guard let value = Decimal(string: entry[1], locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
            let codes = ["人民币":"CNY","人民幣":"CNY","CNY":"CNY","RMB":"CNY","¥":"CNY",
                         "港币":"HKD","港幣":"HKD","HKD":"HKD","HK$":"HKD",
                         "新台幣":"TWD","新臺幣":"TWD","台幣":"TWD","臺幣":"TWD","TWD":"TWD","NT$":"TWD",
                         "USD":"USD","US$":"USD"]
            return (entry[1], value, codes[(entry[0].isEmpty ? entry[2] : entry[0]).uppercased()] ?? "")
        }
        guard let first = matches.first, matches.allSatisfy({ $0.1 == first.1 }) else { return [:] }
        let currencies = Set(matches.map { $0.2 }.filter { !$0.isEmpty })
        guard currencies.count <= 1 else { return [:] }
        let amountText = matches.max { $0.0.count < $1.0.count }!.0
        var fields = ["原书定价": amountText]
        fields["币种"] = currencies.first
        return fields
    }

    // Match access points only within the CIP block. The modern single I.
    // carries a classification, while the older III. and IV. are distinct.
    private static func accessFields(_ block:String,notes:inout [String])->[String:String] {
        let source=block.replacingOccurrences(of:#"\s+"#,with:"",options:.regularExpression)
        let last=#"(?:IV|W|(?<![0-9.])4)[.、:]"#
        var result=[String:String]()
        let explicit=first(#"(?:III|(?<![0-9.])3)[.、:](.+?)(?="#+last+")",source)
        // OCR sometimes loses a stroke in III. Require all three access
        // positions and a compound subject, never just an author fragment.
        let repaired=first(#"^I[.、:].*?II[.、:].*?(?<!I)I{1,2}[.、:]①([^.…⋯•]+[-—][^.…⋯•]+)(?="#+last+")",source)
        if let subjects=explicit ?? repaired {
            let values=subjects.components(separatedBy:CharacterSet(charactersIn:"①②③④⑤⑥⑦⑧⑨⑩;；"))
                .map {clean($0).replacingOccurrences(of:#"^[1-9](?=\p{Han})"#,with:"",options:.regularExpression)}
                .filter{!$0.isEmpty}
            if !values.isEmpty,values.allSatisfy({ $0.count<=90 && $0.range(of:#"\p{Han}"#,options:.regularExpression) != nil &&
                $0.range(of:#"ISBN|版本馆|版本图书馆|核字|责任编辑|\.\.\.|⋯|•"#,options:.regularExpression)==nil }) {
                result["主题词"]=values.joined(separator:"；")
                if explicit==nil {notes.append("主题项序号识别不清，请核对主题词")}
            }
        }
        let code=#"[A-Z]{1,2}[0-9]+(?:[.+=:/-][0-9]+)*(?:\([0-9]+\))?"#
        let section=first(last+"(.+)$",source) ?? first(#"^[I1][.、:]([^…⋯•\p{Han}]+)$"#,source)
        if let section {
            var raw=section.replacingOccurrences(of:#"[—–−]"#,with:"-",options:.regularExpression)
            // A circled item number may become a stray D before a D class
            // followed by another item introduced by an OCR'd circled number.
            if raw.range(of:#"^DD[0-9].*[@②][A-Z][0-9]"#,options:.regularExpression) != nil {raw.removeFirst()}
            let parts=raw.components(separatedBy:CharacterSet(charactersIn:"①②③④⑤⑥⑦⑧⑨⑩;；,，、@")).filter{!$0.isEmpty}
            let classes=parts.compactMap {first("^[)]?[1-9]?("+code+")[.]?$",$0)}
            if !classes.isEmpty,classes.count==parts.count {
                result["中图法分类号"]=classes.joined(separator:"；")
                if section.contains("@") || section.contains("②)") || source.contains("W.") || section.hasPrefix("DD") {
                    notes.append("分类号的分项符号识别不清，请核对原页")
                }
            }
        }
        return result
    }

    static func analyse(_ text: String) -> BibliographicAnalysis {
        // Preserve circled item delimiters across NFKC normalization.
        let normalized=normalize(text).replacingOccurrences(of:#"(?<=[IV])\p{Co}"#,with:".",options:.regularExpression)
        let lines = normalized.components(separatedBy:.newlines).map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        var accessLines=[String](), cipLines: [String] = [], outside: [String] = [], notes: [String] = []
        var inside = false, sawHeader = false, sawISBN = false, access = false, hasEnd = false
        for line in lines {
            let compact = line.replacingOccurrences(of:"\\s+",with:"",options:.regularExpression)
            if compact.contains("图书在版编目") || compact.range(of:"^[(（]?CIP[)）]?数据",options:.regularExpression) != nil {
                if sawHeader { notes.append("识别到多段CIP，需核对卷册或合订关系") }
                inside = true; sawHeader = true; sawISBN = false; access = false; continue
            }
            if inside {
                // Both old numeric and new mixed alphanumeric registration identifiers end the CIP block.
                if (compact.contains("核字") || compact.contains("核學") || compact.contains("核学")) && (compact.contains("CIP") || compact.contains("版本")) {
                    inside = false; hasEnd = true; continue
                }
                if sawISBN || compact.contains("ISBN") {
                    if let start=line.range(of:#"(?<![A-Za-z])(?:III|II|IV|I|W|^[1-4])\s*[.、:]"#,options:.regularExpression) {
                        let preceding=String(line[..<start.lowerBound])
                        if !preceding.isEmpty {
                            if access {accessLines.append(preceding)} else {cipLines.append(preceding)}
                        }
                        accessLines.append(String(line[start.lowerBound...]))
                        sawISBN=true;access=true;continue
                    }
                }
                let imprintStart = line.range(of:"^(?:书\\s*名|作\\s*者|著\\s*者|出版发行|出版者|责任编辑|责任校对|装帧设计|封面设计|版式设计|开本|字数|印刷|出版日期|出版时间|SS号|SSID|DX号|DXID|内容提要|摘要)(?:[ \\t:：=]|$)",options:.regularExpression) != nil || line.range(of:"[12][0-9]{3}年.*第.*[版印]",options:.regularExpression) != nil
                if sawISBN && imprintStart { inside = false; outside.append(line); continue }
                if access {accessLines.append(line)}
                if !access { cipLines.append(line); if compact.range(of:"(?:ISBN|ISEN|ISBV|TSBN)",options:.regularExpression) != nil { sawISBN = true } }
            } else { outside.append(line) }
        }
        if sawHeader && !hasEnd { notes.append("CIP结束标记未确认，请核对区域边界") }
        var cip = cipLines.joined(separator:" ").replacingOccurrences(of:"(?<=[\\p{Han}0-9])\\s+(?=[\\p{Han}0-9])",with:"",options:.regularExpression)
        if text.contains("預行編目") {
            cip = cip.replacingOccurrences(of:"(?<=[,，])\\s*民?國?([0-9]{2,3})[.]([0-9]{1,2})",with:" 民國$1年$2月",options:.regularExpression)
            for m in BookMetadata.captures("民國([0-9]{2,3})年([0-9]{1,2})月",cip) {
                if let year = Int(m[0]),let month = Int(m[1]),(1...12).contains(month) { cip = cip.replacingOccurrences(of:"民國"+m[0]+"年"+m[1]+"月",with:String(year+1911)+String(format:".%02d",month)) }
            }
        }
        // Remove only OCR line-wrap spaces, preserving Latin word boundaries.
        var cv: [String:String] = [:]
        if sawHeader {
            if !notes.contains(where:{$0.contains("多段CIP")}) {
                cv=accessFields(accessLines.joined(separator:" "),notes:&notes)
                let labeled=labels(cipLines+accessLines)
                for field in ["中图法分类号","主题词","丛书名"] {
                    if let value=labeled[field] {cv[field]=value}
                }
            }
            let description = (cip.components(separatedBy:"ISBN").first ?? cip)
                .replacingOccurrences(of: #"([.。])\s*一(?=[\p{Han}]{2,16}\s*[:：])"#,
                                      with: "$1—", options: .regularExpression)
            let publication = try? NSRegularExpression(pattern:"([\\p{Han}A-Za-z·]{2,20})\\s*[:：]\\s*([^,，/／—－=]{2,100})\\s*[,，]\\s*([12][0-9]{3})(?:\\s*[.年/-]\\s*(0?[1-9]|1[0-2])(?=[^0-9]|$)月?)?")
            if let match = publication?.firstMatch(in:description,range:NSRange(description.startIndex...,in:description)) {
                let src = description as NSString, placeStart = match.range.location
                cv["出版地"] = BookMetadata.publicationPlace(clean(src.substring(with:match.range(at:1))))
                let pub = clean(src.substring(with:match.range(at:2))).replacingOccurrences(of:"\\s+(?=[\\p{Han}])",with:"",options:.regularExpression)
                if !pub.isEmpty { cv["出版社"] = pub }
                let year = src.substring(with:match.range(at:3)), month = match.range(at:4).location == NSNotFound ? nil : Int(src.substring(with:match.range(at:4)))
                cv["出版日期"] = year+(month.map { String(format:".%02d",$0) } ?? "")
                var before = clean(src.substring(to:placeStart))
                // Edition area is separate from the responsibility statement.
                before = before.replacingOccurrences(of:"[.。]\\s*[—－-]+\\s*(?:[0-9一二三四五六七八九十]+版|初版|修訂版|修订版|增訂版|增订版|重印本)[\\s\\S]*$",with:"",options:.regularExpression)
                let pieces = before.components(separatedBy:CharacterSet(charactersIn:"/／"))
                if let title = pieces.first,!clean(title).isEmpty { cv["书名"] = clean(title) }
                if pieces.count == 2 { cv["作者"] = BookMetadata.author(clean(pieces[1])) }
                else if pieces.count>2 { notes.append("CIP含多个责任说明或合订作品，需逐项核对书名与作者") }
                let afterIndex = match.range.location+match.range.length
                let after = src.substring(from:afterIndex)
                let area=(cip as NSString).substring(from:afterIndex)
                let series = BookMetadata.captures("[（(]([^()（）]+)[)）]",area).compactMap(\.first).filter {
                    $0.range(of:#"重印|ISBN|精装|平装|装帧|套装|全[0-9一二三四五六七八九十]+[册卷]|^[0-9]|^第?.{1,4}版$|原价|定价|印次"#,options:.regularExpression)==nil &&
                    $0.range(of:#"[\p{Han}A-Za-z]{2}"#,options:.regularExpression) != nil
                }
                if let firstSeries = series.first {
                    let name = firstSeries.components(separatedBy:CharacterSet(charactersIn:"/／;；")).first ?? firstSeries
                    cv["丛书名"] = clean(name)
                    if series.count>1 { notes.append("CIP含多个丛书项，请选择命名采用的丛书") }
                }
                if let pages = first("(?:^|[.。—－ -])([1-9][0-9]{0,4})\\s*页(?:[ :：;；.。]|$)",after) { cv["页数"] = pages }
            } else { notes.append("CIP出版项未完整解析，书名与责任说明未自动截取") }
            if cv["丛书名"]==nil {
                let wrapped=BookMetadata.captures(#"[(]([^();/]{2,60}(?:丛书|叢書|文库|文庫|书系|書系|论丛|論叢|文丛|文叢|大系|系列|丛刊|叢刊))\s*[);/]"#,cip)
                if let value=wrapped.first?.first {cv["丛书名"]=clean(value)}
                for line in cipLines where cv["丛书名"]==nil {
                    if let name=first(#"^[. —-]*[(]?\s*([^()/;:]{2,50}(?:丛书|叢書|文库|文庫|书系|書系|论丛|論叢|文丛|文叢|大系|系列|丛刊|叢刊))\s*(?:[)/;]|$)"#,line) {
                        cv["丛书名"]=clean(name);break
                    }
                }
            }
            if let isbn = isbns(cipLines.joined(separator:"\n")).first { cv["ISBN"] = isbn }
            if isbns(cipLines.joined(separator:"\n")).count>1 { notes.append("CIP有多个ISBN，请核对分册与套装关系") }
        }
        var iv = labels(outside)
        if let isbn = isbns(outside.joined(separator:"\n")).first { iv["ISBN"] = isbn }
        if iv["出版社"] == nil { iv["出版社"] = outside.first { $0.range(of:"^[\\p{Han}A-Za-z·]{2,40}(?:出版社|書局|书局|出版公司|出版股份有限公司|書房|出版)$",options:.regularExpression) != nil } }
        // A first/current edition date is useful; a printing date is not a publication date.
        let editions = BookMetadata.captures("([12][0-9]{3})\\s*年\\s*(0?[1-9]|1[0-2])\\s*月\\s*第\\s*([0-9]+|一|二|三|四|五|六|七|八|九|十)\\s*版",outside.joined(separator:" "))
        if iv["出版日期"] == nil,let edition = editions.last,let month = Int(edition[1]) { iv["出版日期"] = edition[0]+String(format:".%02d",month) }
        if iv["出版日期"] == nil {
            let first = BookMetadata.captures("([12][0-9]{3})年\\s*(0?[1-9]|1[0-2])月(?:[0-9]{1,2}日)?\\s*(?:初版|第[0-9一二三四五六七八九十]+版)[ \\t]*(?:[発發]行)?",outside.joined(separator:" ")).first
            if let first,let month = Int(first[1]) { iv["出版日期"] = first[0]+String(format:".%02d",month) }
        }
        if iv["页数"] == nil { iv["页数"] = outside.compactMap { first("^([1-9][0-9]{0,4})\\s*页$",$0) }.first }
        if iv["丛书名"] == nil { iv["丛书名"] = outside.first { $0.range(of:"^[\\p{Han}A-Za-z·]{2,50}(?:丛书|叢書|文库|文庫|书系|書系|论丛|論叢|文丛|文叢|大系|系列)$",options:.regularExpression) != nil } }

        iv = BookMetadata.canonical(iv)
        iv.merge(priceFields(outside.joined(separator: "\n"))) { _, price in price }
        if let edition = editions.last, iv["数字版次"] == nil {
            let digits = ["一":"1","二":"2","三":"3","四":"4","五":"5","六":"6","七":"7","八":"8","九":"9","十":"10"]
            iv["数字版次"] = BookMetadata.numericEdition("第" + (digits[edition[2]] ?? edition[2]) + "版")
        }
        if iv["版本说明"] == nil {
            let descriptions = Set(outside.compactMap { first(#"^(新版|修[订訂]版|增[订訂]版|校[订訂]版|改[订訂]版|重[订訂]版)$"#, $0) })
            if descriptions.count == 1 { iv["版本说明"] = descriptions.first }
        }
        if let extracted = iv["数字版次"], let normalized = BookMetadata.numericEdition(extracted) { iv["数字版次"] = normalized }
        // Explicit credit labels distinguish authors, editors and translators.
        let credits = outside.compactMap { line -> String? in
            guard let match = BookMetadata.captures(#"^(著者|编著|編著|编者|編者|主编|主編|译者|譯者|整理者|校注者)\s*[:：=]\s*(.+)$"#, line).first else { return nil }
            let role = match[0].hasSuffix("者") ? String(match[0].dropLast()) : match[0]
            let value = clean(match[1])
            return value.hasSuffix(role) ? value : value + role
        }
        if !credits.isEmpty {
            let hasMainCredit = outside.contains { $0.range(of: #"^(著者|编著|編著|编者|編者|主编|主編)\s*[:：=]"#, options: .regularExpression) != nil }
            let base = hasMainCredit ? nil : (iv["作者"] ?? cv["作者"])
            iv["作者"] = BookMetadata.author(([base].compactMap { $0 } + credits).joined(separator: "；"))
        } else if let value = iv["作者"] { iv["作者"] = BookMetadata.author(value) }

        // Keep contradictory sources separate even though only one suggestion can fill a field.
        var values = cv
        for (key,value) in iv where values[key] == nil || key == "作者" { values[key] = value }
        if let date = cv["出版日期"],date.count == 4,let detail = iv["出版日期"],detail.hasPrefix(date+".") { values["出版日期"] = detail }
        var evidence: [BibliographicValue] = []
        for key in BookMetadata.fields {
            if let value = cv[key],!value.isEmpty { evidence.append(.init(field:key,value:value,source:"CIP著录")) }
            if let value = iv[key],!value.isEmpty { evidence.append(.init(field:key,value:value,source:"出版信息")) }
        }
        if sawHeader && cv["ISBN"] == nil { notes.append("CIP的ISBN未通过完整校验，请核对识别文字") }
        return BibliographicAnalysis(values:values,evidence:evidence,notes:Array(Set(notes)).sorted())
    }
}

/// A second, enlarged reading of the small CIP block improves scan OCR without changing the image.
/// It replaces the same region's first pass, so two OCR passes never count as two independent sources.
enum BibliographicOCR {
    // A fresh, opaque RGB buffer avoids reusing an unsupported page format
    // or the same failed Vision request. Keep the original page untouched.
    private static let bookPageSlot=NSLock()
    static func resilientLines(_ image:CGImage,options:RecognitionOptions,
                               read:(CGImage,RecognitionOptions)throws->[PageInspection.EvidenceLine]=lines)throws->[PageInspection.EvidenceLine] {
        bookPageSlot.lock()
        defer {bookPageSlot.unlock()}
        do {return try autoreleasepool {try read(image,options)}}
        catch {
            Thread.sleep(forTimeInterval:0.15)
            let ratio=min(0.85,2048/Double(max(image.width,image.height)))
            let w=max(1,Int(Double(image.width)*ratio)),h=max(1,Int(Double(image.height)*ratio))
            guard let buffer=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {throw error}
            buffer.setFillColor(gray:1,alpha:1);buffer.fill(CGRect(x:0,y:0,width:w,height:h))
            buffer.interpolationQuality = .high
            buffer.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            guard let copy=buffer.makeImage() else {throw error}
            do {return try read(copy,options)}
            catch {throw ReaderFailure("系统识别重试后仍未成功，请单独核对本页。")}
        }
    }
    // Vision frequently separates the Roman markers and the access
    // entries. Sort fragments within a physical row using its actual height.
    private static func orderedRows(_ lines:[PageInspection.EvidenceLine])->[PageInspection.EvidenceLine] {
        var rows=[[PageInspection.EvidenceLine]]()
        for line in lines.sorted(by:{$0.box.midY>$1.box.midY}) {
            if let first=rows.last?.first,abs(first.box.midY-line.box.midY)<min(first.box.height,line.box.height)*0.55 {
                rows[rows.count-1].append(line)
            } else {rows.append([line])}
        }
        return rows.flatMap{$0.sorted{$0.box.minX<$1.box.minX}}
    }
    static func lines(_ image: CGImage, options: RecognitionOptions = .saved) throws -> [PageInspection.EvidenceLine] {
        let full = try TextRecognition.lines(image,options:options)
        let sorted = TextRecognition.ordered(full)
        guard let header = sorted.first(where:{ BibliographicExtraction.normalize($0.text).contains("图书在版编目") }),
              let end = sorted.first(where:{$0.box.midY<header.box.midY && $0.text.contains("核") && ($0.text.contains("CIP") || $0.text.contains("版本"))}) else { return sorted }
        let top = min(1,header.box.maxY+0.012),bottom = max(0,end.box.minY-0.012)
        guard top-bottom>0.05 else { return sorted }
        let bounds = CGRect(x:0,y:CGFloat(image.height)*(1-top),width:CGFloat(image.width),height:CGFloat(image.height)*(top-bottom)).integral
        guard let crop = image.cropping(to:bounds) else { return sorted }
        let scale = max(1,min(2.5,2200/CGFloat(crop.width)))
        guard let context = CGContext(data:nil,width:Int(CGFloat(crop.width)*scale),height:Int(CGFloat(crop.height)*scale),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return sorted }
        context.interpolationQuality = .high; context.draw(crop,in:CGRect(x:0,y:0,width:context.width,height:context.height))
        guard let enlarged = context.makeImage(),let focus = try? TextRecognition.lines(enlarged,options:options),!focus.isEmpty else { return sorted }
        let mapped = orderedRows(focus).map { line in PageInspection.EvidenceLine(text:line.text,box:CGRect(x:line.box.minX,y:bottom+line.box.minY*(top-bottom),width:line.box.width,height:line.box.height*(top-bottom)),confidence:line.confidence) }
        // Keep the original if the focused pass lost the block header or a previously valid ISBN.
        let before = sorted.filter { $0.box.midY>=bottom && $0.box.midY<=top }.map(\.text).joined(separator:"\n")
        let after = mapped.map(\.text).joined(separator:"\n")
        guard BibliographicExtraction.normalize(after).contains("图书在版编目"),BibliographicExtraction.isbns(before).isEmpty || !BibliographicExtraction.isbns(after).isEmpty else { return sorted }
        return sorted.filter {$0.box.midY>top} + mapped + sorted.filter {$0.box.midY<bottom}
    }
}

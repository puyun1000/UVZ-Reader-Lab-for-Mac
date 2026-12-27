import AppKit
import Vision

/// Canonical bibliographic fields; unknown BookInfo keys always survive editing.
enum BookMetadata {
    static let fields = ["ISBN", "书名", "作者", "版本说明", "丛书名", "出版地", "出版社", "出版日期", "数字版次", "页数", "形态项", "原书定价", "币种", "中图法分类号", "主题词", "SS号", "DX号", "参考文献格式", "摘要"]
    static let formFields = fields.filter { $0 != "形态项" }
    static let aliases = ["正文页数":"页数", "正文頁數":"页数", "形態項":"形态项", "原書定價":"原书定价", "參考文獻格式":"参考文献格式", "形态":"形态项", "定价":"原书定价", "中图分类号":"中图法分类号", "版次":"数字版次", "書名":"书名", "叢書名":"丛书名", "出版年月":"出版日期", "頁數":"页数", "總頁數":"页数", "內容簡介":"摘要", "年份": "出版日期", "出版时间": "出版日期", "丛书": "丛书名", "总页数": "页数", "内容提要": "摘要", "内容简介": "摘要", "ISBN号": "ISBN", "DXID": "DX号", "SSID": "SS号"]
    static func publicationPlace(_ raw:String)->String {
        let city=raw.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"—–―−－─━﹘﹣‐‑‒ー⸺⸻-·.。​﻿")))
        // Only treat OCR's 一 as a dash before a known place.
        if city.hasPrefix("一"),let place=captures("^(?:一\\s*){1,2}("+PublicationRegion.mainland.places+"|[臺台]北市?|新北市|[臺台]中市?|高雄市?|香港)$",city).first?.first {return place}
        return city
    }
    static func canonical(_ input: [String: String]) -> [String: String] {
        var output = input
        for (old, key) in aliases.sorted(by: { $0.key < $1.key }) where output[key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let value = input[old] { output[key] = value }
        }
        for key in aliases.keys { output.removeValue(forKey: key) }
        if let title = output["书名"], let match = captures(#"^(.+?)\s*[（(](新版|修[订訂]版|增[订訂]版|校[订訂]版|改[订訂]版|重[订訂]版)[）)]$"#, title).first {
            if output["版本说明", default: ""].isEmpty { output["版本说明"] = match[1] }
            if output["版本说明"] == match[1] { output["书名"] = match[0] }
        }
        if let value = output["出版日期"] {
            if let match = captures(#"^(.+?)[（(]\s*((?:第\s*)?(?:[0-9０-９]+|一)\s*版|初版)\s*[）)]$"#, value).first {
                if output["数字版次", default: ""].isEmpty { output["数字版次"] = match[1] }
                output["出版日期"] = date(match[0])
            } else { output["出版日期"] = date(value) }
        }
        if let edition = output["数字版次"], let normalized = numericEdition(edition) { output["数字版次"] = normalized }
        if let value = output["版本说明"] {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            output["版本说明"] = captures(#"^[（(](.+)[）)]$"#, clean).first?.first ?? clean
        }
        if let place = output["出版地"] {
            output["出版地"] = publicationPlace(place)
        }
        if output["页数", default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let statement = output["形态项"],
           let count = captures(#"^(?:(?:[IVXLCDM]+|[0-9]+)\s*[,，]\s*)?([1-9][0-9]{0,5})\s*[页頁](?:\s*[;；:,，：].*)?$"#,
                                     statement.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)).first?.first {
            output["页数"] = count
        }
        if let value = output["作者"] { output["作者"] = author(value) }
        return output
    }
    static func citationDraft(_ fields: [String: String]) -> String? {
        let info = canonical(fields)
        guard let title = info["书名"], !title.isEmpty else { return nil }
        let version = info["版本说明"].flatMap { $0.isEmpty ? nil : "（" + $0 + "）" } ?? ""
        let author = info["作者"].flatMap { $0.isEmpty ? nil : $0 + ". " } ?? ""
        let publication = [info["出版地", default: ""], info["出版社", default: ""]]
            .filter { !$0.isEmpty }.joined(separator: "：")
        let date = info["出版日期", default: ""]
        let imprint = [publication, date].filter { !$0.isEmpty }.joined(separator: "，")
        return author + title + version + "[M]." + (imprint.isEmpty ? "" : " " + imprint + ".")
    }

    static func label(_ key: String) -> String {
        ["页数": "正文页数", "摘要": "内容提要"][key] ?? key
    }

    static func numericEdition(_ value: String) -> String? {
        let text = value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: #"^(?:初版|(?:第\s*)?一\s*版)$"#, options: .regularExpression) != nil { return "第1版" }
        guard let digits = captures(#"^(?:第\s*)?([0-9]{1,4})\s*版$"#, text).first?.first,
              let number = Int(digits), number > 0 else { return nil }
        return "第\(number)版"
    }

    static let creditRole = #"(?:编著|編著|主编|主編|编校|編校|校注|点校|點校|校订|校訂|整理|选编|選編|译注|譯注|著|撰|编|編|译|譯)"#

    static func author(_ value: String) -> String {
        let prefix = #"(^|[，,、；;]\s*)[\[［〔【(（]\s*([\p{Han}]{1,12})\s*[\]］〕】)）]\s*"#
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: prefix, with: "$1（$2）", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\p{Han})[ \t]*[・‧•．][ \t]*(?=\p{Han})"#, with: "·", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[A-Za-z])[．。](?=\s|[A-Za-z]|$)"#, with: ".", options: .regularExpression)
        // A period between Han name components can be confirmed as a name
        // separator. Latin initials and suffixes keep their original periods.
        let marked = name.replacingOccurrences(of: #"(?<=\p{Han})\.(?=\p{Han})"#, with: "·", options: .regularExpression)
        let explicitGroups = marked.components(separatedBy: CharacterSet(charactersIn: ";；"))
        return explicitGroups.map { group in
            // Commas between Latin surname/suffix components can belong to the name.
            let parts = group.replacingOccurrences(of: #"[,](?=\s*(?:Jr\.|Sr\.|I{2,3}(?:\b|$)))"#, with: "\u{E000}", options: .regularExpression)
                .components(separatedBy: CharacterSet(charactersIn: "，,、"))
                .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{E000}", with: ",") }
                .filter { !$0.isEmpty }
            let ending = parts.map { captures("(" + creditRole + #")\s*$"#, $0).first?.first }
            var text = ""
            for i in parts.indices {
                if i > 0 {
                    let nextRole = ending[i...].compactMap { $0 }.first
                    text += ending[i-1] != nil && nextRole != nil && ending[i-1] != nextRole ? "；" : "，"
                }
                text += parts[i]
            }
            return text
        }.filter { !$0.isEmpty }.joined(separator: "；")
    }

    static func date(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = captures("^([12][0-9]{3})[年./－-]\\s*(0?[1-9]|1[0-2])(?:月|[./-][0-9]{1,2}日?)?$", text).first,
           let month = Int(match[1]) { return "\(match[0])." + String(format: "%02d", month) }
        return text
    }
    static func captures(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
            (1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
        }
    }
    /// Fills only truly empty fields. Values already supplied by the user are authoritative.
    static func filling(_ original: [String: String], with candidates: [String: String]) -> [String: String] {
        var result = canonical(original)
        for (key, value) in candidates where result[key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !value.isEmpty { result[key] = value }
        return result
    }
    static func rows(_ metadata: [String: String], title: String) -> [(String, String)] {
        let values = canonical(metadata)
        return fields.map { ($0, values[$0] ?? "") } + values.keys.filter { !fields.contains($0) }.sorted().map { ($0, values[$0]!) }
    }
}

enum FilenameTemplate {
    static let presets = ["{书名}_{作者}_{出版社}_{出版日期}_{SS号}", "【{丛书名}】{书名}_{作者}_{出版社}_{出版日期}_{SS号}"]
    static func render(_ template: String, metadata: [String: String]) throws -> String {
        let regex = try NSRegularExpression(pattern: "\\{([^{}]+)\\}")
        let source = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: source.length))
        guard !template.isEmpty, template.count <= 2000 else { throw ReaderFailure("请填写命名格式（最多 2000 字符）。") }
        let canonical = BookMetadata.canonical(metadata)
        var values = canonical
        // Keep the first edition in the book record, but omit it in every
        // naming format, including an explicitly placed edition placeholder.
        if values["数字版次"] == "第1版" { values.removeValue(forKey: "数字版次") }
        for (key, extra) in [("书名", "版本说明"), ("出版日期", "数字版次")] {
            guard !template.contains("{"+extra+"}"), let base = values[key], !base.isEmpty,
                  let suffix = values[extra], !suffix.isEmpty, !base.hasSuffix("（" + suffix + "）"),
                  !base.hasSuffix("(" + suffix + ")") else { continue }
            if key == "出版日期" && BookMetadata.numericEdition(suffix) == nil { continue }
            values[key] = base + "（" + suffix + "）"
        }
        var result = template
        for match in matches.reversed() {
            let key = source.substring(with: match.range(at: 1))
            guard BookMetadata.fields.contains(key) || key == "年份" || ["正文页数","内容提要"].contains(key) else { throw ReaderFailure("未知命名字段：{\(key)}。请使用下方列出的字段。") }
            let value = key == "年份" ? String(values["出版日期", default: ""].prefix(4)) : values[BookMetadata.aliases[key] ?? key, default: ""]
            result = (result as NSString).replacingCharacters(in: match.range, with: FilenameDraft.clean(value))
        }
        guard !result.contains("{"), !result.contains("}") else { throw ReaderFailure("命名格式中的花括号未配对。") }
        // Omit empty optional fields and their common separators without stripping literal words.
        for pair in ["【】", "[]", "（）", "()"] { result = result.replacingOccurrences(of: pair, with: "") }
        result = result.replacingOccurrences(of: "_{2,}", with: "_", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "_ \t"))
        guard !result.isEmpty, !result.contains("/"), !result.contains(":"), result.rangeOfCharacter(from: .controlCharacters) == nil else { throw ReaderFailure("生成的文件名为空或包含非法字符，请修改格式。") }
        return result
    }
}

struct MetadataRecognition {
    var values: [String: String]
    var text: String
    var pages: [Int]
    var evidence: [NamingEvidence] = []
    var notes: [String] = []
}

/// Local OCR with conservative, evidence-based extraction. No model/network dependency.
enum CopyrightMetadata {
    static func extract(_ text: String) -> [String: String] {
        BibliographicExtraction.analyse(text).values
    }
    static func validISBN(_ value: String) -> Bool {
        let values = value.map { $0 == "X" ? 10 : $0.wholeNumberValue ?? -1 }
        if values.count == 13, values.allSatisfy({ (0...9).contains($0) }) { return values.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) } % 10 == 0 }
        if values.count == 10, values.dropLast().allSatisfy({ (0...9).contains($0) }), (0...10).contains(values[9]) { return values.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) } % 11 == 0 }
        return false
    }
    static func recognize(_ image: CGImage) throws -> String {
        try TextRecognition.lines(image).map(\.text).joined(separator:"\n")
    }
    static func candidates(_ book: BookArchive, currentPage: Int? = nil) -> [Int] {
        if let currentPage { return [min(book.pages.count - 1, max(0, currentPage))] }
        if book.url.pathExtension.lowercased() == "pdf" {
            return Array(Set(book.pages.indices.prefix(10)).union(book.pages.indices.suffix(10))).sorted()
        }
        let copyright = book.pages.indices.filter { book.pages[$0].key.group == 2 }
        var pages = copyright.isEmpty ? Array(book.pages.indices.prefix(6)) : Array(copyright.prefix(4))
        if book.usesPDGNumbering, let back = book.pages.lastIndex(where: { $0.key.group == 7 }), !pages.contains(back) {
            pages.append(back)
        }
        return pages
    }
    static func recognize(book: BookArchive, currentPage: Int? = nil, cached: [Int: String] = [:], options: RecognitionOptions = .saved, read: (CGImage,RecognitionOptions)throws->[PageInspection.EvidenceLine]=BibliographicOCR.lines) throws -> MetadataRecognition {
        var pages = candidates(book, currentPage: currentPage)
        if currentPage == nil {
            for group in [0,1] { if let index = book.pages.firstIndex(where:{$0.key.group == group}),!pages.contains(index) { pages.append(index) } }
        }
        var text = "", evidence: [NamingEvidence] = [], notes: [String] = [], visited: [Int] = []
        let source=book.url.pathExtension.lowercased()=="pdf" ? try? NamingSource(book.url):nil
        for page in pages {
            let group = book.usesPDGNumbering ? book.pages[page].key.group : nil
            var pageOptions = options
            if (group == 2 || group == 7), options.layout == "vertical" { pageOptions.layout = "auto" }
            var lines=[PageInspection.EvidenceLine]()
            // Explicit single-page recognition remains available for imperfect text layers.
            var native=currentPage==nil && options.layout != "vertical" ? source?.nativeText(at:page):nil
            if native==nil {
                do {
                    lines=try autoreleasepool {
                        try BibliographicOCR.resilientLines(book.pageImage(at:page),options:pageOptions,read:read)
                    }
                } catch {
                    native=source?.nativeText(at:page) ?? cached[page]
                    if native?.isEmpty != false {
                        notes.append("物理第\(page+1)页识别未完成，已跳过，请核对原页")
                        continue
                    }
                    notes.append("物理第\(page+1)页已改用文字层或已有识别结果")
                }
            }
            if lines.contains(where:{$0.confidence<0.35}) { notes.append("物理第\(page+1)页部分文字识别不清，请核对原图") }
            let fresh = native ?? lines.map(\.text).joined(separator:"\n")
            let recognized = fresh.isEmpty ? cached[page] ?? "" : fresh
            let role = group == 0 ? "封面" : group == 1 ? "书名页" : group == 7 ? "封底"
                : group == 2 || BibliographicExtraction.isCopyright(recognized) ? "版权页"
                : page == 0 ? "封面" : page == book.pages.count - 1 ? "书末候选页" : "书名页"
            visited.append(page+1); text += "—— \(role) · 物理第 \(page+1) 页 ——\n"+recognized+"\n"
            if ["封底", "书末候选页"].contains(role) {
                evidence += BibliographicExtraction.priceFields(recognized).map {
                    NamingEvidence(field: $0.key, value: $0.value, source: role, page: page + 1, inferred: false)
                }
            } else if role == "版权页" || currentPage != nil {
                let analysis = BibliographicExtraction.analyse(recognized)
                notes += analysis.notes
                evidence += analysis.evidence.map { NamingEvidence(field:$0.field,value:$0.value,source:$0.source,page:page+1,inferred:$0.inferred) }
            } else {
                let (values,inferred) = BatchNaming.pageValues(lines,role:role,anchors:book.metadata)
                evidence += values.map { NamingEvidence(field:$0.key,value:$0.value,source:role,page:page+1,inferred:inferred.contains($0.key)) }
            }
        }
        guard !visited.isEmpty else {throw ReaderFailure("所选页面均未能识别，请选择其他页面或框选文字区域重试。")}
        let ranking = ["CIP著录":0,"出版信息":1,"封底":2,"书名页":3,"封面":4]
        evidence = evidence.enumerated().sorted { a,b in
            let x = ranking[a.element.source,default:4],y = ranking[b.element.source,default:4]
            return x != y ? x<y : a.offset<b.offset
        }.map(\.element)
        let proposal = BatchNaming.merge(original:[:],evidence:evidence,notes:notes)
        for key in BookMetadata.fields where evidence.contains(where:{$0.field == key && !BatchNaming.equivalent(key,$0.value,proposal.metadata[key,default:""])}) { notes.append(key+"的来源信息有差异，请逐项核对") }
        let original = CatalogRecord.local(book.metadata)
        for key in BookMetadata.fields where !original[key,default:""].isEmpty && !proposal.metadata[key,default:""].isEmpty && !BatchNaming.equivalent(key,original[key]!,proposal.metadata[key]!) { notes.append(key+"与原有图书信息不同，已参与自动比对") }
        let stored = original.filter { BookMetadata.fields.contains($0.key) && !$0.value.isEmpty }.map { NamingEvidence(field:$0.key,value:$0.value,source:book.usesPDGNumbering && !book.storesNativeInformation ? "BookInfo.dat" : "文档信息",page:nil,inferred:false) }
        return MetadataRecognition(values:MetadataResolver.select(original:original,evidence:stored+evidence).values,text:text,pages:visited,evidence:stored+evidence,notes:Array(Set(notes)).sorted())
    }
}

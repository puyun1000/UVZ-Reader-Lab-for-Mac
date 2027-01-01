import AppKit
import PDFKit
import CryptoKit
import UniformTypeIdentifiers

/// Nonnegative identities always refer to the opened snapshot. Negative ones
/// refer to inserts and never participate in the original bookmark lookup.
struct PageSequence {
    struct Insert { let reference:Int; let marked:Bool }
    let book:BookArchive
    var order:[Int]
    var keys:[Int:PageKey]
    var inserts=[Int:Insert]()
    private var nextID = -1
    // Sparse user marks travel with page identity even while the table
    // is filtered. The committed keys remain a separate preview.
    private(set) var marks=[Int:Int]()
    private(set) var unnumbered=Set<Int>()
    var needsNumbering:Bool {!unnumbered.isEmpty}
    private(set) var normalizedNames=false
    enum Numbering { case sorted, inPlace }
    mutating func useCurrentTypes() {
        marks.removeAll()
        var previous=5
        for id in order {
            guard let group=keys[id]?.group else {continue}
            if (group != 5 || previous != 5) && PageKey.prefixes.indices.contains(group) {marks[id]=group}
            if !PageKey.supplements.contains(group) {previous=group}
        }
        unnumbered.removeAll()
    }
    mutating func adoptRecognition(_ proposal:PageTypeRecognition) throws {
        guard order.elementsEqual(book.pages.indices),!changed,!needsNumbering else {throw ReaderFailure("已有页面调整，请先撤销或保存后再自动识别。")}
        keys=proposal.keys
        useCurrentTypes()
    }
    mutating func mark(_ ids:[Int],group:Int?) {
        for id in ids where keys[id] != nil {marks[id]=group}
        unnumbered.formUnion(ids)
    }
    mutating func renumber(_ mode:Numbering,bodyStart:Int=1) throws {
        guard (0...999999).contains(bodyStart) else {throw ReaderFailure("正文起号须在 0—999999 之间。")}
        if localOnly && mode == .sorted {throw ReaderFailure("本机校对不改变页序，请使用按行编号。")}
        var counters=[5:bodyStart-1,7:1],previous=5,frontSeen=false
        var result=[Int:PageKey]()
        for id in order {
            let category=marks[id] ?? (mode == .inPlace ? previous:5)
            guard PageKey.prefixes.indices.contains(category) else {throw ReaderFailure("页面类型无法编号。")}
            // An isolated front cover is not the start of a run of back covers.
            if !PageKey.supplements.contains(category) {previous=(localOnly && category==0) ? 5:category}
            // cov001 is the front. Further cov marks share the back
            // cover counter with explicit back-cover marks.
            let group=category == 0 && frontSeen ? 7:category
            if category==0 {frontSeen=true}
            let n=(counters[group] ?? 0)+1
            guard n<=999999 else {throw ReaderFailure("累计页号超过 999999，请调低正文起号。")}
            counters[group]=n
            result[id]=Self.key(group,n)
        }
        keys=result
        if mode == .sorted {sortByKey()}
        normalizedNames=true
        unnumbered.removeAll()
    }
    private mutating func sortByKey() {
        let old=order
        // Keep each run of unpaginated leaves attached to the preceding
        // physical page. Leading leaves stay at the beginning.
        var normal=[Int](),extras=[Int:[Int]](),leading=[Int]()
        for id in order {
            // Front matter can interrupt any front section. Keep its physical
            // anchor without changing numbering or the on-disk group codes.
            let anchored = [14,18,19].contains(keys[id]!.group) &&
                normal.last.map { [0,8,1,2,3,4,5].contains(keys[$0]!.group) } == true
            if keys[id]?.isSupplement==true || anchored {
                if let prior=normal.last {extras[prior,default:[]].append(id)}
                else {leading.append(id)}
            } else {normal.append(id)}
        }
        let positions=Dictionary(uniqueKeysWithValues:old.enumerated().map{($1,$0)})
        normal.sort { a,b in
            let x=keys[a]!,y=keys[b]!
            // End matter may be printed before or after independent plate sections.
            // Keep their actual relative positions while sorting all other types.
            if (15...17).contains(x.group) && (15...17).contains(y.group) {return positions[a]!<positions[b]!}
            return x<y
        }
        order=leading
        for id in normal {order.append(id);if let run=extras[id] {order+=run}}
        refreshSupplements()
        if order != old {remapGaps(from:old)}
    }
    private mutating func refreshSupplements() {
        var counts=[Int:Int]()
        for id in order {
            guard let k=keys[id],k.isSupplement else {continue}
            counts[k.group,default:0]+=1
            keys[id]=Self.key(k.group,counts[k.group]!)
        }
    }
    private mutating func remapGaps(from old:[Int]) {
        guard !gaps.isEmpty else {return}
        let positions=Dictionary(uniqueKeysWithValues:order.enumerated().map{($1,$0)})
        for (index,gap) in gaps where old.indices.contains(gap.slot) {
            gaps[index]?.slot=positions[old[gap.slot]] ?? gap.slot
        }
    }
    // Keep each bookmark's identity even when it temporarily shares a page
    // with an unrelated bookmark. A gap is a boundary in the current order.
    private(set) var anchors:[Int]
    private var redirected=[Int:Int]()
    private struct Gap:Codable {
        var slot:Int
        var rank:Int
    }
    private var gaps=[Int:Gap]()
    private static let gapCache="readerlab.deletedBookmarkSlots.v1"
    private static func cacheKey(_ book:BookArchive)->String {
        var hash=SHA256()
        hash.update(data:Data(book.url.standardizedFileURL.path.utf8))
        hash.update(data:book.loose?.nativeDigest ?? book.sourceDigest)
        return Data(hash.finalize()).base64EncodedString()
    }
    private func storeGaps(for updated:BookArchive) {
        let store=UserDefaults.standard
        var cache=store.dictionary(forKey:Self.gapCache) as? [String:Data] ?? [:]
        let key=Self.cacheKey(updated)
        if gaps.isEmpty && cache[key]==nil {return}
        if cache.count>=64,cache[key]==nil,!gaps.isEmpty,let victim=cache.keys.first {cache[victim]=nil}
        cache[key]=gaps.isEmpty ? nil:try? JSONEncoder().encode(gaps)
        store.set(cache,forKey:Self.gapCache)
    }
    func affected(_ ids:Set<Int>)->[Int] {
        anchors.indices.filter{anchors[$0] != Int.min && ids.contains(anchors[$0])}
    }
    enum Fallback { case next, previous, page(Int) }

    init(_ book:BookArchive) {
        self.book=book; order=Array(book.pages.indices)
        anchors=book.chapters.map{$0.pageIndex<0 ? Int.min:$0.pageIndex}
        if let cache=UserDefaults.standard.dictionary(forKey:Self.gapCache) as? [String:Data],
           let data=cache[Self.cacheKey(book)],let saved=try? JSONDecoder().decode([Int:Gap].self,from:data) {
            gaps=saved.filter{book.chapters.indices.contains($0.key) && (0...book.pages.count).contains($0.value.slot) && $0.value.rank>=0}
        }
        keys=Dictionary(uniqueKeysWithValues:book.pages.enumerated().map{($0.offset,$0.element.key)})
        useCurrentTypes()
    }
    var removed:Set<Int> {Set(book.pages.indices).subtracting(order)}
    var changed:Bool {
        guard order.elementsEqual(book.pages.indices) else {return true}
        return order.contains { id in
            let page=book.pages[id]
            return keys[id]?.group != page.key.group || keys[id]?.number != page.number ||
                (normalizedNames && book.isZip && keys[id]?.name != page.name)
        }
    }
    var map:[Int:Int] {
        var result=[Int:Int]()
        for (i,old) in order.enumerated() where old>=0 {result[old]=i}
        let insertsByID=Dictionary(uniqueKeysWithValues:order.enumerated().compactMap{ i,id in id<0 ? (id,i):nil })
        for (old,id) in redirected where old>=0 {result[old]=result[id] ?? insertsByID[id]}
        return result
    }
    var encoded:String {
        var runs=[String](),offset=0
        while offset<order.count {
            let k=keys[order[offset]]!
            var end=offset+1
            while end<order.count,let next=keys[order[end]],next.group==k.group,next.number==k.number+end-offset {end+=1}
            runs.append("\(k.group),\(k.number),\(end-offset)");offset=end
        }
        return runs.joined(separator:";")
    }
    static func key(_ group:Int,_ number:Int)->PageKey {
        let prefix=group==7 && number>=2 ? "cov":(PageAddressing.prefixes.indices.contains(group) ? PageAddressing.prefixes[group]:"other")
        let name=prefix+String(format:"%0*d",[4,5].contains(group) ? 6:3,number)+".pdg"
        return PageKey(group:group,number:number,name:name)
    }
    mutating func recode(_ ids:[Int],group:Int,number:Int) {
        let wasSorted=zip(order,order.dropFirst()).allSatisfy{keys[$0]! <= keys[$1]!}
        for (i,id) in ids.enumerated() {keys[id]=Self.key(group,number+i);marks[id]=group}
        unnumbered.subtract(ids)
        if !localOnly && wasSorted {sortByKey()}
    }
    /// Gap is in the full draft, before the selected pages are lifted.
    mutating func drop(_ selected:Set<Int>,at gap:Int) throws {
        guard (0...order.count).contains(gap),selected.allSatisfy({keys[$0] != nil}) else {
            throw ReaderFailure("拖动页面或插入位置已失效。")
        }
        let lifted=order.prefix(gap).lazy.filter(selected.contains).count
        try move(selected,to:gap-lifted)
    }
    mutating func move(_ selected:Set<Int>,to destination:Int) throws {
        let picked=order.filter(selected.contains)
        guard !picked.isEmpty,destination>=0,destination<=order.count-picked.count else {throw ReaderFailure("请输入移动后首张所在的有效物理页。")}
        let old=order,layout=order.map {keys[$0]!}.filter{!$0.isSupplement}
        order.removeAll(where:selected.contains)
        order.insert(contentsOf:picked,at:destination)
        let regular=order.filter{keys[$0]?.isSupplement != true}
        for (id,k) in zip(regular,layout) {keys[id]=k}
        refreshSupplements()
        remapGaps(from:old)
        if !needsNumbering {useCurrentTypes()}
    }
    @discardableResult mutating func insert(by id:Int,before:Bool,marked:Bool) throws ->Int {
        guard let position=order.firstIndex(of:id),let k=keys[id],order.count<100000 else {throw ReaderFailure("请选择相邻页面。")}
        let at=position+(before ? 0:1)
        let ref=inserts[id]?.reference ?? id
        let left=at>0 ? keys[order[at-1]]:nil
        let right=at<order.count ? keys[order[at]]:nil
        let group:Int
        if k.group==0 && !before && right?.group != 0 {group=right?.group ?? 5}
        else if k.group==7 && before && left?.group != 7 {group=left?.group ?? 5}
        else {group=k.group}
        let n:Int
        if group==0 && before && k.number==1 {n=0}
        else if let left=order.prefix(at).reversed().first(where:{keys[$0]?.group==group}),
                let prior=keys[left] {n=prior.number+1}
        else if let right,right.group==group,right.number>1 {n=right.number-1}
        else {n=1}
        var target=n
        for item in order.dropFirst(at) {
            guard let prior=keys[item],prior.group==group else {continue}
            guard prior.number==target else {break}
            keys[item]=Self.key(group,target+1);target+=1
        }
        let newID=nextID;nextID-=1
        keys[newID]=Self.key(group,n)
        inserts[newID]=Insert(reference:ref,marked:marked)
        for (index,gap) in gaps where gap.slot>=at {
            if marked && gap.slot==at && gap.rank==0 {anchors[index]=newID;gaps[index]=nil}
            else {
                gaps[index]?.slot+=1
                if marked && gap.slot==at {gaps[index]?.rank-=1}
            }
        }
        order.insert(newID,at:at)
        if !needsNumbering {useCurrentTypes()}
        return newID
    }
    mutating func replaceWithMarkers(_ selected:Set<Int>) throws -> [Int] {
        guard !selected.isEmpty,selected.isSubset(of:Set(order)) else {throw ReaderFailure("请重新选择页面。")}
        var ids=[Int]()
        for i in order.indices where selected.contains(order[i]) {
            let old=order[i],new=nextID;nextID-=1
            inserts[new]=Insert(reference:inserts[old]?.reference ?? old,marked:true)
            if unnumbered.remove(old) != nil {unnumbered.insert(new)}
            marks[new]=marks.removeValue(forKey:old)
            keys[new]=keys.removeValue(forKey:old);inserts[old]=nil
            for index in affected([old]) {anchors[index]=new;gaps[index]=nil}
            for (src,dst) in redirected where dst==old {redirected[src]=new}
            if old>=0 {redirected[old]=new}
            order[i]=new;ids.append(new)
        }
        return ids
    }
    mutating func delete(_ selected:Set<Int>,fallback:Fallback = .next) throws {
        guard !selected.isEmpty,order.contains(where:{!selected.contains($0)}) else {throw ReaderFailure("图书至少要保留一页。")}
        let survivors=order.filter{!selected.contains($0)}
        var offsets=[0]
        for id in order {offsets.append(offsets.last!+(selected.contains(id) ? 0:1))}
        for (index,gap) in gaps {gaps[index]?.slot=offsets[gap.slot]}
        var replacements=[Int:Int](),slots=[Int:Gap](),ranks=[Int:Int]()
        for (i,id) in order.enumerated() where selected.contains(id) {
            let slot=offsets[i]
            slots[id]=Gap(slot:slot,rank:ranks[slot,default:0])
            ranks[slot,default:0]+=1
            switch fallback {
            case .next:replacements[id]=survivors[min(slot,survivors.count-1)]
            case .previous:replacements[id]=survivors[max(slot-1,0)]
            case .page(let target):
                guard keys[target] != nil,!selected.contains(target) else {throw ReaderFailure("书签目标须为未删除的页面。")}
                replacements[id]=target
            }
        }
        for i in affected(selected) {
            let id=anchors[i]
            if case .next=fallback {gaps[i]=slots[id]} else {gaps[i]=nil}
            anchors[i]=replacements[id]!
        }
        for (src,dst) in redirected where selected.contains(dst) {redirected[src]=replacements[dst]}
        for (id,target) in replacements where id>=0 {redirected[id]=target}
        var shifts=[Int:Int]()
        for id in order {
            let key=keys[id]!
            if selected.contains(id) {
                unnumbered.remove(id);marks[id]=nil;shifts[key.group,default:0]+=1;inserts[id]=nil;keys[id]=nil
            } else if let delta=shifts[key.group] {keys[id]=Self.key(key.group,key.number-delta)}
        }
        order.removeAll(where:selected.contains)
        if !needsNumbering {useCurrentTypes()}
    }
    var localOnly:Bool {book.loose?.localMapReason != nil}

    // The local record may only change logical page labels. All physical
    // identities, bookmarks and bytes stay in the original document.
    private static let localLock=NSLock()
    func persistLocalMap(clear:Bool=false) throws -> (BookArchive,[Int:Int]) {
        guard localOnly,let source=book.loose,let file=LooseBook.mapURL(source.nativeDigest) else {
            throw ReaderFailure("当前图书不使用本机校对记录。")
        }
        if !clear {try validate()}
        Self.localLock.lock();defer {Self.localLock.unlock()}
        let fm=FileManager.default
        let previous=fm.fileExists(atPath:file.path) ? try String(contentsOf:file,encoding:.utf8):nil
        guard previous==source.localMap,
              Data(SHA256.hash(data:try Data(contentsOf:book.url,options:.mappedIfSafe)))==source.nativeDigest else {
            throw ReaderFailure("原书或本机校对记录已变更，请重新打开后核对。")
        }
        let next=clear ? nil:encoded
        if !clear { _=try LooseBook.pageKeys(next,count:book.pages.count,name:book.url.lastPathComponent) }
        func store(_ text:String?) throws {
            if let text {
                try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try Data(text.utf8).write(to:file,options:.atomic)
            } else if fm.fileExists(atPath:file.path) {try fm.removeItem(at:file)}
        }
        try store(next)
        do {
            let updated=try BookArchive(url:book.url)
            guard updated.loose?.nativeDigest==source.nativeDigest,updated.loose?.localMap==next,
                  updated.pages.count==book.pages.count,clear || PageSequence(updated).encoded==next else {
                throw ReaderFailure("本机页号回读校验失败。")
            }
            return (updated,Dictionary(uniqueKeysWithValues:updated.pages.indices.map{($0,$0)}))
        } catch {
            try store(previous)
            throw error
        }
    }
    func validate() throws {
        guard book.canCorrectPages,book.isZip || book.storesNativeInformation,!order.isEmpty,order.count<=100000,Set(order).count==order.count else {throw ReaderFailure("页面顺序无效。")}
        if localOnly {
            guard order.elementsEqual(book.pages.indices),inserts.isEmpty,redirected.isEmpty,
                  anchors==book.chapters.map({$0.pageIndex<0 ? Int.min:$0.pageIndex}) else {
                throw ReaderFailure("本机校对只保存类型和页号，不支持增删、移动页面或改指书签。")
            }
        } else if book.hasUnreadableContents {throw ReaderFailure("原目录无法完整读取，未修改图书。")}
        if book.isZip,book.pages.contains(where:{$0.pdfPage != nil}) {throw ReaderFailure("多页文本 PDG 请先转为 PDF 再调整页序。")}
        guard !needsNumbering else {throw ReaderFailure("类型已标记，请先选择一种重新编号方式。")}
        var seen=Set<Int>()
        for id in order {
            guard (book.pages.indices.contains(id) || inserts[id] != nil),let k=keys[id],PageKey.prefixes.indices.contains(k.group),(0...999999).contains(k.number),(!book.isZip || pageKey(k.name).group==k.group) else {throw ReaderFailure("请核对页面类型及页号。压缩包的封面只支持 0、1，其他封面可改为封底。")}
            guard seen.insert(k.group*1000000+k.number).inserted else {throw ReaderFailure("\(PageAddressing.titles[k.group])第 \(k.number) 页重复，请调整冲突页或用移动功能交换位置。")}
        }
    }
    func chapters()->[BookChapter] {
        let positions=Dictionary(uniqueKeysWithValues:order.enumerated().map{($1,$0)})
        return book.chapters.enumerated().map { i,item in
            BookChapter(title:item.title,pageIndex:positions[anchors[i]] ?? item.pageIndex,level:item.level,path:item.path,unresolvedDAT:item.unresolvedDAT,pdfOutlineIndex:anchors[i]==item.pageIndex ? item.pdfOutlineIndex:nil)
        }
    }
    func blank(_ insert:Insert) throws -> CGImage {
        let image=try book.pageImage(at:insert.reference)
        return try Self.paper(image.width,image.height,marked:insert.marked)
    }
    static func paper(_ w:Int,_ h:Int,marked:Bool) throws -> CGImage {
        guard w>0,h>0,w<=45_000_000/h,let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {throw ReaderFailure("相邻页尺寸超出插页限制。")}
        let rect=CGRect(x:0,y:0,width:w,height:h)
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(rect)
        if marked {
            c.setFillColor(CGColor(gray:0,alpha:1))
            for path in try missingPaths(rect.size) {c.addPath(path);c.fillPath()}
        }
        guard let result=c.makeImage() else {throw ReaderFailure("无法创建空白页。")}
        return result
    }
    private func writeZip(_ target:URL) throws {
        let prefix=book.archiveFolder.isEmpty ? "":book.archiveFolder+"/"
        var renames=[String:String](),extra=[String:Data](),replace=[String:Data]()
        var omit=Set(removed.map{prefix+book.pages[$0].name})
        var leaves=[String]()
        for id in order {
            let k=keys[id]!
            let keepName=id>=0 && !normalizedNames && k.group==book.pages[id].key.group && k.number==book.pages[id].number
            let leaf=keepName ? book.pages[id].name:k.name,dest=prefix+leaf
            leaves.append(leaf)
            if let item=inserts[id] {
                let image=try blank(item),bytes=NSMutableData()
                guard let output=CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil) else {throw ReaderFailure("无法创建插页。")}
                CGImageDestinationAddImage(output,image,nil)
                guard CGImageDestinationFinalize(output) else {throw ReaderFailure("无法编码插页。")}
                extra[dest]=bytes as Data
            } else {
                let p=book.pages[id]
                if leaf != p.name {renames[prefix+p.name]=dest}
            }
        }
        let orderName=prefix+ArchivePageOrder.file
        let existing=book.entries.first{$0.name==orderName}
        if let existing {try book.checkOrderEntry(existing)}
        if zip(order,order.dropFirst()).contains(where:{keys[$0]! > keys[$1]!}) {
            let bytes=try JSONEncoder().encode(ArchivePageOrder(leaves:leaves))
            if existing != nil {replace[orderName]=bytes} else {extra[orderName]=bytes}
        } else if existing != nil {omit.insert(orderName)}
        let names=book.entries.filter{!omit.contains($0.name)}.map{renames[$0.name] ?? $0.name}+Array(extra.keys)
        guard Set(names.map{$0.lowercased()}).count==names.count else {throw ReaderFailure("修改后的页面与已有成员重名。")}
        if let data=try book.contentsData(),let name=names.first(where:{$0.lowercased()==(prefix+"bookcontents.dat").lowercased()}) {
            let original=try BookArchive.contentsText(data)
            let raw=BookArchive.appendixContents(data,text:original,pages:book.pages) ?? original
            var index=0
            let mapped=raw.components(separatedBy:"\n").map { line -> String in
                guard !line.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,index<anchors.count else {return line}
                defer {index+=1}
                var fields=BookArchive.directoryFields(line)
                guard fields.count>=5,let key=keys[anchors[index]] else {return line}
                let cr=fields[4].hasSuffix("\r") ? "\r":""
                fields[2]=String(key.number);fields[4]=String(key.group+1)+cr
                return fields.joined(separator:"|")
            }.joined(separator:"\n")
            if original != mapped {replace[name]=Data(mapped.utf8)}
        }
        FileManager.default.createFile(atPath:target.path,contents:nil)
        let stream=try FileHandle(forWritingTo:target);defer{try? stream.close()}
        _=try book.rewrittenArchive(replacements:replace,removed:omit,inserted:extra,renames:renames,stream:stream)
    }
    // Use the same glyph outlines for vector PDF pages and raster placeholders.
    private static func missingPaths(_ size:CGSize) throws ->[CGPath] {
        let em=min(size.width*0.46,size.height/6.4)
        let font=CTFontCreateWithName("STSongti-SC-Regular" as CFString,em,nil)
        var text=Array("原书缺页".utf16),glyphs=[CGGlyph](repeating:0,count:4)
        guard CTFontGetGlyphsForCharacters(font,&text,&glyphs,4) else {throw ReaderFailure("未找到缺页提示字体。")}
        return try glyphs.enumerated().map {index,glyph in
            guard let raw=CTFontCreatePathForGlyph(font,glyph,nil) else {throw ReaderFailure("无法绘制缺页提示。")}
            let bounds=raw.boundingBoxOfPath
            var transform=CGAffineTransform(translationX:size.width/2-bounds.midX,
                y:size.height/2+(1.5-CGFloat(index))*em*1.25-bounds.midY)
            guard let path=raw.copy(using:&transform) else {throw ReaderFailure("无法定位缺页文字。")}
            return path
        }
    }
    static func pdfMark(_ size:CGSize) throws ->String {
        var output="0 g\n"
        for path in try missingPaths(size) {
            func point(_ p:CGPoint)->String {String(format:"%.3f %.3f",Double(p.x),Double(p.y))}
            var current=CGPoint.zero
            path.applyWithBlock { item in
                let p=item.pointee.points
                switch item.pointee.type {
                case .moveToPoint:output+=point(p[0])+" m\n";current=p[0]
                case .addLineToPoint:output+=point(p[0])+" l\n";current=p[0]
                case .addCurveToPoint:output+=point(p[0])+" "+point(p[1])+" "+point(p[2])+" c\n";current=p[2]
                case .addQuadCurveToPoint:
                    func control(_ a:CGPoint)->CGPoint {CGPoint(x:(a.x+2*p[0].x)/3,y:(a.y+2*p[0].y)/3)}
                    output+=point(control(current))+" "+point(control(p[1]))+" "+point(p[1])+" c\n";current=p[1]
                case .closeSubpath:output+="h\n"
                @unknown default:break
                }
            }
            output+="f\n"
        }
        return output
    }
    private func writePDF(_ target:URL,folder:URL) throws {
        guard let doc=PDFDocument(url:book.url),!doc.isEncrypted,doc.pageCount==book.pages.count else {throw ReaderFailure("PDF 已加密或无法完整读取。")}
        var added=[Int:(CGSize,String)]()
        for (id,insert) in inserts {
            guard let page=doc.page(at:insert.reference) else {throw ReaderFailure("无法读取参照页。")}
            var size=page.bounds(for:.cropBox).size
            if page.rotation%180 != 0 {size=CGSize(width:size.height,height:size.width)}
            guard size.width>=1,size.height>=1,size.width<1_000_000,size.height<1_000_000 else {throw ReaderFailure("PDF 参照页尺寸异常。")}
            added[id]=(size,insert.marked ? try Self.pdfMark(size):"")
        }
        let rewrite=book.chapters.indices.contains {book.chapters[$0].pageIndex>=0 && anchors[$0] != book.chapters[$0].pageIndex}
        let stage=rewrite ? folder.appendingPathComponent("pages.pdf"):target
        try NativePDFOutline.arrange(order,inserts:added,map:encoded,source:book.url,target:stage)
        if rewrite {
            guard let interim=PDFDocument(url:stage) else {throw ReaderFailure("无法核对中间 PDF。")}
            try NativePDFOutline.write(chapters(),attributes:interim.documentAttributes ?? [:],from:stage,to:target)
        }
    }
    private func writeDjVu(_ target:URL,folder:URL) throws {
        let source=book.url,script=folder.appendingPathComponent("commands")
        let bundled=folder.appendingPathComponent("source.djvu"),output=folder.appendingPathComponent("reordered.djvu")
        let quote=NativeDocumentMetadata.quote
        func run(_ commands:String,_ input:URL) throws {
            try commands.write(to:script,atomically:true,encoding:.utf8)
            _=try DjVuTools.run("djvused",["-u","-f",script.path,input.path],limit:180)
        }
        let original=String(decoding:try DjVuTools.run("djvused",["-u","-e","print-outline",source.path]),as:UTF8.self)
        let count=original.components(separatedBy:"(\"").count-1
        guard count==book.chapters.count else {throw ReaderFailure("DjVu 含未能识别的书签目标，请先核对目录。")}
        try run("save-bundled "+quote(bundled.path)+"\n",source)
        for (id,insert) in inserts {
            try autoreleasepool {
                let ppm=folder.appendingPathComponent("blank.ppm"),dest=folder.appendingPathComponent("insert-\(-id).djvu")
                try PageAdjustmentWriter.writePPM(blank(insert),to:ppm)
                let dpi=Int(try book.exportDPI(at:insert.reference) ?? 300)
                _=try DjVuTools.run("c44",["-slice","97","-dpi",String(dpi),ppm.path,dest.path],limit:120)
            }
        }
        try order.map{String($0<0 ? $0:$0+1)}.joined(separator:"\n").write(to:folder.appendingPathComponent("order.txt"),atomically:true,encoding:.utf8)
        _=try DjVuTools.run("lab-djvu-replace",[bundled.path,folder.path,output.path,"reorder"],limit:180)
        var raw=try NativeDocumentMetadata.djvuRaw(source)
        raw[LooseBook.mapKey]=encoded
        let entries=raw.sorted{$0.key<$1.key}.map{$0.key+"\t"+quote($0.value)}.joined(separator:"\n")
        var commands="select; set-meta\n"+entries+"\n.\n"
        if !book.chapters.isEmpty {
            var text="(bookmarks\n",depth=0
            for chapter in chapters(){
                while depth>chapter.level {text+=")\n";depth-=1}
                text+="("+quote(chapter.title)+" "+quote(chapter.pageIndex<0 ? "":"#\(chapter.pageIndex+1)")+"\n";depth+=1
            }
            let outline=folder.appendingPathComponent("outline")
            try (text+String(repeating:")\n",count:depth)+")\n").write(to:outline,atomically:true,encoding:.utf8)
            commands+="set-outline "+quote(outline.path)+"\n"
        }
        try run(commands+"save-bundled "+quote(target.path)+"\n",output)
        guard try NativeDocumentMetadata.djvuRaw(target)==raw else {throw ReaderFailure("DjVu 原有信息未完整保留。")}
    }
    func save(backup:Bool,preserveDates:Bool) throws -> (BookArchive,[Int:Int]) {
        try validate()
        guard !localOnly else {throw ReaderFailure("此 PDF 仅支持在 Reader Lab 本机保存页面类型与页号，原书未修改。")}
        let fm=FileManager.default,url=book.url,dates=try FileDateRecord(url)
        func verifySource() throws {
            if let loose=book.loose,!loose.storedMetadata.isEmpty {throw ReaderFailure("文档还有旧版外置题录。请先在图书信息窗口保存到文档内，再进行页面调整。")}
            let digest=Data(SHA256.hash(data:try Data(contentsOf:url,options:.mappedIfSafe)))
            guard digest==(book.loose?.nativeDigest ?? book.sourceDigest) else {throw ReaderFailure("原书已被修改，未写入。请重新打开。")}
        }
        try verifySource()
        let folder=url.deletingLastPathComponent().appendingPathComponent(".reader-pages-"+UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:folder)}
        let stage=folder.appendingPathComponent("checked."+url.pathExtension)
        if book.isZip {try writeZip(stage)}
        else if url.pathExtension.lowercased()=="pdf" {try writePDF(stage,folder:folder)}
        else {try writeDjVu(stage,folder:folder)}
        let check=try BookArchive(url:stage),expected=chapters()
        guard check.loose?.stalePageMap != true,check.pages.count==order.count,check.metadata==book.metadata,
              zip(check.pages,order).allSatisfy({ $0.key.group==keys[$1]?.group && $0.number==keys[$1]?.number }),
              check.chapters.count==expected.count,zip(check.chapters,expected).allSatisfy({$0.title==$1.title && $0.level==$1.level && ($0.pageIndex==$1.pageIndex || $1.unresolvedDAT != nil)}) else {throw ReaderFailure("页序、目录或图书信息回读不符，原书未替换。")}
        for (i,id) in order.enumerated() where id<0 {
            try autoreleasepool {
                let image=try check.pageImage(at:i),original=try book.pageImage(at:inserts[id]!.reference)
                guard image.width==original.width,image.height==original.height else {throw ReaderFailure("插页尺寸与参照页不一致。")}
            }
        }
        let mode=try fm.attributesOfItem(atPath:url.path)[.posixPermissions]
        if let mode {try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:stage.path)}
        if preserveDates {try dates.restore(to:stage)}
        if backup {try fm.copyItem(at:url,to:BookArchive.backupURL(url))}
        try verifySource()
        guard Darwin.rename(stage.path,url.path)==0 else {throw ReaderFailure("未能替换原书，请检查权限。")}
        let reopened=try BookArchive(url:url)
        storeGaps(for:reopened)
        return (reopened,map)
    }
}

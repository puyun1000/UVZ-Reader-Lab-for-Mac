import AppKit
import PDFKit
import ImageIO

func emit(_ value: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data)
    print("")
}

let args = CommandLine.arguments
// Development checks exercise only explicit inputs. No session URLs, cookies or credentials are printed.
if args.count==5,args[1]=="--verify-dx-lookup" {
    _=NSApplication.shared
    // Keep a diagnostic session from occupying the installed app's identity indefinitely.
    NSApp.setActivationPolicy(.accessory)
    DispatchQueue.main.asyncAfter(deadline:.now()+300) {
        fputs("核验已结束，请重新打开核验窗口。\n",stderr)
        exit(2)
    }
    let host=NSWindow(contentRect:NSRect(x:0,y:0,width:820,height:260),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    host.title="按号取书签 · 同册核验";host.center();host.makeKeyAndOrderFront(nil)
    Task { @MainActor in
        do {
            let ss:String
            if args[3]=="--mobile" {ss=try await DXReader(args[2]).lookup(on:host)}
            else {ss=try await DXReader.resolve(args[2],fields:["书名":args[3]],on:host) { note in fputs(note+"\n",stderr) }}
            guard ss==args[4] else {throw ReaderFailure("核出的 SS 号与对照不相符，已停止。")}
            let result=try await BookmarkStore.Remote().submit(ss)
            try emit(["sameBook":true,"count":result.text.split(separator:"\n").count,"text":result.text]);exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    RunLoop.main.run()
}
if args.count==6,args[1]=="--verify-store-edition" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            guard let site=CatalogSource(rawValue:args[2]),site.retail || site == .douban else {throw ReaderFailure("请选择书店。")}
            let local=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:URL(fileURLWithPath:args[3])))
            guard let isbn=CatalogRecord.isbn(local["ISBN"]) else {throw PublicDirectory.noISBN}
            let hits:CatalogHits
            if args[4]=="--online" {hits=try await EditionLookup.retail(isbn,site:site,parent:NSWindow())}
            else if site == .douban {
                hits=try await SiteBrowser.fixture(String(contentsOfFile:args[5],encoding:.utf8),url:URL(string:"https://book.douban.com/subject/1/")!,site:site,isbn:isbn)
            }
            else {
                let list=try String(contentsOfFile:args[4],encoding:.utf8)
                guard let link=try EditionLookup.retailProduct(list,site:site) else {throw ReaderFailure("没有单品链接。")}
                hits=try await SiteBrowser.fixture(String(contentsOfFile:args[5],encoding:.utf8),url:link.url,site:site,isbn:isbn,store:link)
            }
            var audit=CatalogComparison()
            audit.include(hits,site:site,local:local)
            try emit(["record":hits.records.first?.values ?? [:],"matches":audit.sources.count,
                      "values":audit.values,"conflicts":Array(audit.conflicts),"steps":audit.steps])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    RunLoop.main.run()
}
// Only synthetic fixture files or explicit single-ISBN smoke checks.
if args.count==5 && args[1]=="--verify-edition" {
    Task { @MainActor in
        do {
            guard let isbn=CatalogRecord.isbn(args[2]) else {throw PublicDirectory.noISBN}
            let data=try Data(contentsOf:URL(fileURLWithPath:args[4]))
            let local=try JSONDecoder().decode([String:String].self,from:data)
            let hits:CatalogHits
            if args[3]=="--online" {hits=try await EditionLookup.google(isbn)}
            else {hits=try EditionLookup.googlePage(String(contentsOfFile:args[3],encoding:.utf8),isbn:isbn)}
            var audit=CatalogComparison()
            audit.include(hits,site:.google,local:local)
            try emit(["record":hits.records.first?.values ?? [:],"matches":audit.sources.count,
                      "values":audit.values,"conflicts":Array(audit.conflicts),"steps":audit.steps])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    RunLoop.main.run()
}
if args.count==5 && args[1]=="--verify-catalogues" {
    do {
        let payload=try Data(contentsOf:URL(fileURLWithPath:args[4]))
        let result:PublicDirectory.Result
        if args[2]=="compare" {
            let entries=try JSONDecoder().decode([[String]].self,from:payload)
            guard !entries.isEmpty,entries.count<=3,entries.allSatisfy({$0.count==2}) else {throw ReaderFailure("无效样例。")}
            let sites:[PublicDirectory.Provider]=[.douban,.library,.sanmin]
            result=try PublicDirectory.reconcile(entries.enumerated().map{ i,row in
                (sites[i],.init(title:row[0],url:URL(string:"about:blank")!,text:row[1],unresolved:0,warnings:[]))
            })
        } else {
            let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
            guard let isbn=CatalogRecord.isbn(args[3]) else {throw PublicDirectory.noISBN}
            result=try EditionLookup.sanminPage(String(decoding:payload,as:UTF8.self),url:URL(string:"https://www.sanmin.com.tw/product/index/123456")!,isbn:isbn,book:book,base:nil)
        }
        try emit(["text":result.text,"unresolved":result.unresolved,"notes":result.warnings]);exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==4 && args[1]=="--verify-ssid-form" {
    do {
        let request=try BookmarkStore.Remote.formRequest(args[2])
        let result=try BookmarkStore.Remote.formResult(Data(contentsOf:URL(fileURLWithPath:args[3])),ss:args[2])
        try emit(["text":result.text,"payload":try JSONSerialization.jsonObject(with:request.httpBody!),"method":request.httpMethod ?? ""])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==4 && args[1]=="--verify-volume-review" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        let panel=OnlineReferences(ssid:"",fields:[:],mode:.bookmarks)
        panel.sourceBook=book
        let original=try String(contentsOfFile:args[3],encoding:.utf8)
        panel.receiveDirectory(original,ssid:"")
        let result=try panel.applyVolume(confirm:false)
        let rows=try ContentsTextCodec.chapters(panel.text.string,book:book)
        let content=panel.text.string
        panel.restore()
        let sites=ReferenceSite.allCases.compactMap{$0.url("test & + #")?.absoluteString}
        try emit(["pages":rows.map(\.page),"levels":rows.map(\.level),"corrected":result.corrected,
                  "outside":result.outside,"structural":result.structural,"restored":panel.text.string==original,
                  "details":result.details,"content":content,"sites":sites])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
// A read-only local fixture path and an explicit opt-in live test share the reader's parser.
if args.count==7 && args[1]=="--verify-public-directory" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
            let draft=FilenameDraft(book:book)
            let panel=OnlineReferences(ssid:draft.ss,fields:draft.metadata,mode:.bookmarks)
            panel.sourceBook=book
            let editor=BookEditor(book:book)
            panel.onDirectory={editor.insertReferenceContents($0)}
            if ["--online","--library","--sanmin","--compare"].contains(args[5]) {
                panel.requestPublic(args[3],args[4],table:args[6]=="-" ? nil:URL(fileURLWithPath:args[6]),provider:args[5]=="--library" ? .library:args[5]=="--sanmin" ? .sanmin:args[5]=="--compare" ? .compare:.douban,confirm:false)
                while !panel.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            } else if ["--fixture","--edition","--pasted"].contains(args[5]) {
                let url=URL(string:"https://book.douban.com/subject/123456/")!
                let key=try PublicDirectory.identify(args[3],args[4],current:.init(ss:draft.ss,dx:draft.metadata["DX号"] ?? "",isbn:draft.metadata["ISBN"] ?? ""),table:nil)
                let page:PublicDirectory.Result
                if args[5]=="--edition" {
                    page=try PublicDirectory.library(Data(contentsOf:URL(fileURLWithPath:args[6])),isbn:key.isbn,book:book,base:nil)
                } else if args[5]=="--pasted" {
                    page=try PublicDirectory.copied(String(contentsOfFile:args[6],encoding:.utf8),sourceISBN:args[4],expected:key.isbn,book:book,base:nil)
                } else {
                    page=try PublicDirectory.parse(String(contentsOfFile:args[6],encoding:.utf8),url:url,isbn:key.isbn,book:book,base:nil)
                }
                panel.receiveDirectory(page.text,ssid:key.ss)
            } else {throw ReaderFailure("请指定测试方式。")}
            guard panel.adopt.isEnabled else {throw ReaderFailure(panel.status.stringValue)}
            let content=panel.text.string
            let check=try BookmarkReview(content,book:book)
            panel.transfer(replacing:false)
            guard editor.textView.string.hasSuffix(content) else {throw ReaderFailure("目录草稿文本不同。")}
            let rows=try ContentsTextCodec.chapters(content,book:book)
            try emit(["count":rows.count,"status":check.summary,"pages":rows.map(\.page),"levels":rows.map(\.level),"text":content,"draft":true])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
if args.count==2,args[1]=="--verify-reader-tree" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            let checks=try await CatalogBrowser.verifyReaderTree()
            try emit(["checks":checks,"passed":checks.count]);exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
// End-to-end diagnostic. Only the throwaway copy can reach the save code.
if (5...6).contains(args.count) && args[1]=="--verify-native-workflow" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        let fm=FileManager.default
        let folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        var status:Int32=1
        do {
            let origin=URL(fileURLWithPath:args[2])
            guard ["pdf","zip","uvz","djvu","djv"].contains(origin.pathExtension.lowercased()),
                  try origin.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {throw ReaderFailure("需要普通图书文件。")}
            try fm.createDirectory(at:folder,withIntermediateDirectories:false)
            let url=folder.appendingPathComponent(origin.lastPathComponent)
            try fm.copyItem(at:origin,to:url)
            let book=try BookArchive(url:url)
            let draft=FilenameDraft(book:book)
            let panel=OnlineReferences(ssid:draft.ss,fields:draft.metadata,mode:.bookmarks)
            panel.sourceBook=book
            let editor=BookEditor(book:book)
            var received=false,saved=false
            panel.onDirectory={ [weak panel] text in
                received=editor.insertReferenceContents(text,firstBodyPage:panel?.firstBodyPage,replace:panel?.replaceExisting==true)
                return received
            }
            panel.show()
            if args[4].hasPrefix("--chaoxing=") {
                panel.requestTrial(args[3],title:String(args[4].dropFirst("--chaoxing=".count)))
                while !panel.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            } else if args[4].hasPrefix("--database=") || args[4].hasPrefix("--endpoint=") {
                let suite="test."+UUID().uuidString
                let settings=UserDefaults(suiteName:suite)!
                defer {settings.removePersistentDomain(forName:suite)}
                for fallback in [2,3] {
                    settings.set(fallback,forKey:"BookmarkSource")
                    guard OnlineReferences.primaryChoice(settings)==nil else {throw ReaderFailure("备选不能成为首选。")}
                }
                if args[4].hasPrefix("--database=") {
                    settings.set(0,forKey:"BookmarkSource")
                    settings.set(URL(fileURLWithPath:String(args[4].dropFirst(11))),forKey:"BookmarkStoreFile")
                } else {
                    settings.set(1,forKey:"BookmarkSource")
                    settings.set(String(args[4].dropFirst(11)),forKey:"BookmarkStoreServer")
                }
                guard OnlineReferences.primaryChoice(settings) != nil else {throw ReaderFailure("服务配置无效。")}
                panel.ssid.stringValue=args[3];panel.requestPrimary(settings)
                while !panel.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            } else {
                let input=try String(contentsOfFile:args[4],encoding:.utf8)
                panel.receiveDirectory(input,ssid:args[3])
            }
            guard panel.adopt.isEnabled,let proof=panel.proof else {throw ReaderFailure(panel.status.stringValue)}
            let original=panel.text.string
            if args.last=="--check-indent" {
                let selection=(original as NSString).lineRange(for:NSRange(location:0,length:original.utf16.count))
                panel.text.setSelectedRange(selection);panel.indentSelection()
                let expected=original.components(separatedBy:"\n").map{"\t"+$0}.joined(separator:"\n")
                guard panel.text.string==expected else {throw ReaderFailure("批量缩进校验失败。")}
                panel.outdentSelection()
                guard panel.text.string==original else {throw ReaderFailure("批量提升校验失败。")}
            }
            panel.arrange()
            let arranged=panel.text.string
            panel.restoreSource()
            guard original==panel.text.string else {throw ReaderFailure("未恢复原稿。")}
            panel.arrange()
            guard arranged==panel.text.string else {throw ReaderFailure("排版不稳定。")}
            var fixed=false
            if !book.usesPDGNumbering,args.count==6,args[5].hasPrefix("--base="),
               let first=Int(args[5].dropFirst(7)),(1...book.pages.count).contains(first) {
                proof.showPage(first-1);panel.useCurrentBase()
            }
            let report=try BookmarkDraft(arranged,book:book,base:panel.firstBodyPage ?? 1)
            if let bad=report.issues.first,args.last=="--check-indent",report.issues.count==1 {
                panel.focusIssue()
                guard panel.text.selectedRange()==report.rows[bad].range else {throw ReaderFailure("问题定位不符。")}
                proof.showPage(book.pages.count-1);panel.assignPage();fixed=true
            }
            let shared=report.parents
            if args.last=="--clear-parent" {
                panel.text.setSelectedRange(report.rows[0].range);panel.clearParentTarget()
            }
            if let flag=args.last,flag.hasPrefix("--review-parents=") {
                for value in flag.dropFirst("--review-parents=".count).split(separator:",") {
                    let current=try BookmarkDraft(panel.text.string,book:book,base:panel.firstBodyPage ?? 1)
                    guard let i=Int(value),current.parents.contains(i),let page=current.rows[i].page else {throw ReaderFailure("需选取父子同页项目。")}
                    let before=panel.text.string
                    panel.text.setSelectedRange(current.rows[i].range)
                    panel.checkParent()
                    while !panel.text.isEditable {try await Task.sleep(nanoseconds:100_000_000)}
                    guard panel.text.string==before,panel.text.selectedRange()==current.rows[i].range else {throw ReaderFailure("未确认前书签内容或选区已变。")}
                    if let p=proof.page,p != page-1 {panel.assignPage()}
                }
            }
            if args.last=="--check-parent" {
                panel.checkParent()
                while !panel.text.isEditable {try await Task.sleep(nanoseconds:100_000_000)}
                guard panel.text.string==arranged,proof.page==1 else {throw ReaderFailure("上级标题原页建议不符。"+panel.status.stringValue)}
                panel.assignPage()
            }
            let expected=try ContentsTextCodec.chapters(panel.text.string,book:book,base:panel.firstBodyPage ?? 1)
            let ready=try BookmarkDraft(panel.text.string,book:book,base:panel.firstBodyPage ?? 1)
            guard !expected.isEmpty,expected.count==ready.rows.count else {throw ReaderFailure("目录项数量不符。")}
            for j in Set([0,expected.count/2,expected.count-1]) where expected[j].page>0 {
                panel.text.setSelectedRange(ready.rows[j].range)
                guard proof.page==expected[j].page-1 else {throw ReaderFailure("预览与目标不符。")}
            }
            let proofSize=proof.bounds.size
            if let path=ProcessInfo.processInfo.environment["READERLAB_TEST_CAPTURE"],let view=panel.window.contentView {
                try await Task.sleep(nanoseconds:400_000_000)
                if let image=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                    view.cacheDisplay(in:view.bounds,to:image)
                    try image.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path))
                }
            }
            panel.transfer(replacing:true)
            guard received,editor.textView.string==panel.text.string else {throw ReaderFailure("草稿未完整交接。"+panel.status.stringValue)}
            panel.close()
            editor.onSaved={_ in saved=true}
            editor.window.makeKeyAndOrderFront(nil)
            editor.saveDraft()
            while editor.isSaving {try await Task.sleep(nanoseconds:100_000_000)}
            guard saved else {throw ReaderFailure("临时副本未保存。")}
            let reopened=try BookArchive(url:url)
            guard reopened.chapters.count==expected.count,reopened.pages.count==book.pages.count,
                  zip(reopened.chapters,expected).allSatisfy({$0.title==$1.title && $0.level==$1.level && $0.pageIndex+1==$1.page})
            else {throw ReaderFailure("保存回读的目录层级、题名或页码不符。")}
            try emit(["stored":true,"fixed":fixed,"shared":shared,"width":proofSize.width,"height":proofSize.height,
                      "pages":expected.map(\.page),"levels":expected.map(\.level),"titles":expected.map(\.title)])
            status=0
        } catch {fputs(error.localizedDescription+"\n",stderr)}
        try? fm.removeItem(at:folder)
        exit(status)
    }
    NSApp.run()
}

// Read-only source and correction tests. No automatic service discovery.
if args.count==7 && args[1]=="--verify-bookmark-store" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
            let draft=FilenameDraft(book:book)
            let panel=OnlineReferences(ssid:draft.ss,fields:draft.metadata,mode:.bookmarks)
            panel.sourceBook=book
            let editor=BookEditor(book:book)
            panel.onDirectory={editor.insertReferenceContents($0)}
            let remote=args[5].hasPrefix("http://") || args[5].hasPrefix("https://")
            panel.requestStore(args[3],args[4],db:remote || args[5]=="--wbfan" ? nil:URL(fileURLWithPath:args[5]),map:args[6]=="-" ? nil:URL(fileURLWithPath:args[6]),server:remote ? args[5]:nil,form:args[5]=="--wbfan")
            while !panel.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            guard panel.adopt.isEnabled else {throw ReaderFailure(panel.status.stringValue)}
            let before=panel.text.string
            let check=try BookmarkReview(before,book:book)
            let delta=check.suggestion ?? 0
            if delta != 0 {
                try panel.applyShift(delta,confirm:false)
                panel.restore()
                guard before==panel.text.string else {throw ReaderFailure("还原失败")}
                try panel.applyShift(delta,confirm:false)
            }
            panel.transfer(replacing:false)
            guard editor.textView.string.hasSuffix(panel.text.string) else {throw ReaderFailure("未添加到草稿。")}
            let rows=try ContentsTextCodec.chapters(panel.text.string,book:book)
            try emit(["count":rows.count,"ss":panel.ssid.stringValue,"originalCount":book.chapters.count,"matchedBeforeShift":check.orderedMatches,"titles":rows.map(\.title),"offset":delta,"pages":rows.map(\.page),"levels":rows.map(\.level)])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
if args.count==3 && args[1]=="--check-bookmark-upgrade" {
    do {try emit(["retiredCopies":NumberDirectory.rehearseUpgrade(URL(fileURLWithPath:args[2]))]);exit(0)}
    catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==4 && args[1]=="--verify-vector-export" {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        guard let result=PDFDocument(url:URL(fileURLWithPath:args[3])),result.pageCount==book.pages.count else {throw ReaderFailure("页数不符")}
        var total=0,geometry=0,strings=0,pixels=0
        func render(_ page:PDFPage)throws ->Data {
            let frame=page.bounds(for:.cropBox)
            guard frame.width>0,frame.height>0,frame.width<=4096,frame.height<=4096,
                  let ctx=CGContext(data:nil,width:Int(ceil(frame.width)),height:Int(ceil(frame.height)),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw ReaderFailure("页面尺寸异常")}
            ctx.setFillColor(CGColor.white);ctx.fill(CGRect(x:0,y:0,width:ctx.width,height:ctx.height))
            page.draw(with:.cropBox,to:ctx)
            guard let data=ctx.data else {throw ReaderFailure("无法读取图像")}
            return Data(bytes:data,count:ctx.height*ctx.bytesPerRow)
        }
        for i in book.pages.indices {
            try autoreleasepool {
                guard let a=try book.vectorPage(at:i),let b=result.page(at:i) else {return}
                guard let owner=a.document,b.document != nil else {throw ReaderFailure("页对象已失去所属文档")}
                defer {withExtendedLifetime(owner) {}}
                total+=1
                if a.rotation != b.rotation || a.bounds(for:.mediaBox) != b.bounds(for:.mediaBox) || a.bounds(for:.cropBox) != b.bounds(for:.cropBox) {geometry+=1}
                if a.string != b.string {strings+=1}
                if try render(a) != render(b) {pixels+=1}
            }
        }
        try emit(["vectorPages":total,"geometry":geometry,"text":strings,"pixels":pixels])
        exit(total>0 && geometry+strings+pixels==0 ? 0:1)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==2 && args[1]=="--check-bookmark-bridge" {
    do {try NumberDirectory.validateInstallation();print("5.3.4 OK");exit(0)}
    catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==4 && args[1]=="--review-number-directory" {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        let raw=try String(contentsOfFile:args[3],encoding:.utf8)
        let result=try BookmarkReconciliation(raw,book:book,base:1)
        let check=try BookmarkReview(result.text,book:book)
        try emit(["levels":result.levels,"auxiliary":result.auxiliary,"offsets":result.offsets,"sections":result.sections,"matched":check.orderedMatches,"text":result.text,"review":check.summary])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==5 && args[1]=="--verify-bookmark-shift" {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        let source=try String(contentsOfFile:args[3],encoding:.utf8)
        let review=try BookmarkReview(source,book:book)
        let delta:Int
        if args[4]=="probe" {delta=try review.probe().0}
        else if let n=Int(args[4]) {delta=n}
        else {throw ReaderFailure("请输入偏移量。")}
        let text=try review.shifted(by:delta)
        try emit(["offset":delta,"matched":review.orderedMatches,"differentBook":review.differentBook,"summary":review.summary,"suggested":review.suggestion as Any? ?? NSNull(),"text":text])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
// Explicit online integration test. Only the selected numeric identifier goes to the adapter.
if args.count==6,(args[1]=="--verify-local-bookmarks" && args[5]=="--allow-external-http") || args[1]=="--verify-library-bookmarks" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            try NumberDirectory.validate(args[3],args[4])
            let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
            let draft=FilenameDraft(book:book)
            let query=OnlineReferences(ssid:draft.ss,fields:draft.metadata,mode:.bookmarks)
            query.sourceBook=book
            let editor=BookEditor(book:book)
            var added=false
            query.onDirectory={ added=editor.insertReferenceContents($0);return added }
            query.show()
            query.requestNumber(args[3],args[4],library:args[1]=="--verify-library-bookmarks" ? URL(fileURLWithPath:args[5]):nil)
            while !query.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            guard query.adopt.isEnabled else {throw ReaderFailure(query.status.stringValue)}
            query.transfer(replacing:false)
            let text=query.text.string
            guard added,editor.textView.string.hasSuffix(text) else {throw ReaderFailure("草稿与查询文本不一致")}
            let rows=try ContentsTextCodec.chapters(text,book:book,base:1,defaultGroup:5,allowUnresolved:false)
            try emit(["draft":true,"chapters":rows.map{["title":$0.title,"level":$0.level,"page":$0.page]}])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
if args.count==6,args[1]=="--verify-directory-pages" {
    _=NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
            guard let first=Int(args[3]),let last=Int(args[4]),first>0,last>=first,last<=book.pages.count else {throw ReaderFailure("目录页范围无效")}
            let query=OnlineReferences(ssid:FilenameDraft(book:book).ss)
            let editor=BookEditor(book:book)
            query.sourceBook=book
            query.base.stringValue=args[5]
            var imported=false
            query.onDirectory={ [weak query] text in
                imported=editor.insertReferenceContents(text,firstBodyPage:query?.firstBodyPage)
                return imported
            }
            query.show()
            query.recognizePages(first...last,in:book)
            while !query.bookmarkButton.isEnabled {try await Task.sleep(nanoseconds:100_000_000)}
            guard query.adopt.isEnabled else {throw ReaderFailure(query.status.stringValue)}
            query.transfer(replacing:false)
            let text=query.text.string
            guard imported,editor.textView.string.contains(text.trimmingCharacters(in:.whitespacesAndNewlines)) else {throw ReaderFailure("目录草稿不一致")}
            let rows=text.split(separator:"\n")
            try emit(["lines":rows.count,"targets":rows.filter{$0.contains("\t")}.count,"editorBase":editor.baseField.integerValue,"draft":true])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
let chapterTest=args.count>=6 && args[1]=="--verify-zhejiang-chapters"
let directoryStride=chapterTest ? 4:3
if args.count>=5,(args.count-2)%directoryStride==0,(chapterTest || args[1]=="--verify-zhejiang-directory") {
    _=NSApplication.shared
    // Keep a diagnostic session from occupying the installed app's identity indefinitely.
    NSApp.setActivationPolicy(.accessory)
    DispatchQueue.main.asyncAfter(deadline:.now()+300) {
        fputs("核验已结束，请重新打开核验窗口。\n",stderr)
        exit(2)
    }
    let parent=NSWindow(contentRect:NSRect(x:0,y:0,width:620,height:180),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    parent.title="浙图目录实测"; parent.center();parent.makeKeyAndOrderFront(nil)
    Task { @MainActor in
        do {
            for i in stride(from:2,to:args.count,by:directoryStride) {
                let supplied=args[i]=="-" ? "":args[i]
                let fields=["书名":args[i+1],"SS号":supplied,"DX号":args[i+2]]
                let result:ZhejiangDirectoryResult
                if chapterTest {
                    result=try await CatalogBrowser.shared.chapters(args[i+3],fields:fields,on:parent){fputs($0+"\n",stderr)}
                } else {
                    result=try await CatalogBrowser.shared.fetchDirectory(ssid:supplied,fields:fields,on:parent,verifiedSS:{_ in fputs("已从同册题录核实 SS 号。\n",stderr)}) { fputs($0+"\n",stderr) }
                }
                let lines=result.text.split(separator:"\n")
                let pages=lines.compactMap { line -> Int? in
                    guard let tab=line.lastIndex(of:"\t") else{return nil}
                    return Int(line[line.index(after:tab)...])
                }
                try emit(["count":lines.count,"targets":pages,"status":result.note])
                if i+directoryStride<args.count {try await Task.sleep(nanoseconds:2_000_000_000)}
            }
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    NSApp.run()
}
if args.count==2,args[1]=="--page-type-tests" {
    do {
        var checks=[String]()
        func check(_ ok:Bool,_ name:String)throws {
            guard ok else {throw ReaderFailure(name)}
            checks.append(name)
        }
        let labels=["cov1","ffl1","文前辅文一","bok1","leg1","文前彩插一","ftp1","!1","1","2","pst1","彩版一","彩版二","图版一","bfl1","bac2"]
        let parsed=PublisherPageLabels.keys(labels,name:"fixture.pdf")
        try check(parsed?.map(\.group)==[0,8,14,1,2,18,19,4,5,5,15,16,16,17,9,7],"出版方标签与独立类别")
        try check(PublisherPageLabels.keys(["1","2"],name:"fixture.pdf")==nil,"纯数字物理页保持原模式")
        try check(PublisherPageLabels.keys(["cov1","彩版一","1","彩版一","2","彩版一","bac2"],name:"fixture.pdf")?.map(\.group)==[0,18,5,10,5,16,7],"通用彩版标签按正文前中后独立归类")
        try check(!CatalogHits.optionalSubjects(["出版地":"台北","出版日期":"2026"],mainlandSource:true),"读秀其他地区书目保留主题词")
        try check(PublisherPageLabels.keys(["cov1","i","1"],name:"fixture.pdf")==nil,"混合未知标签须核对")
        try check(PublisherPageLabels.keys(["cov1","cov1","1"],name:"fixture.pdf")==nil,"重复标签不直接导入")
        try check(PageTypeRecognition.plate("彩版一〇〇\n说明")?.1==100 && PageTypeRecognition.plate("图版九一\n说明")?.0==17,"文后图版汉字序号识别")
        try check(PageTypeRecognition.plate("本文参见图版一百") == nil,"正文引用不判为图版")
        try check(PageTypeRecognition.heading("目 录\n第一章")==4 && PageTypeRecognition.heading("图书在版编目（CIP）数据")==2,"目录和版权页首")
        let aligned=PageTypeRecognition.alignBody(count:8,observations:[0:1,1:2,3:3,4:4,5:5,6:6,7:7])
        try check(aligned.inserts==[2] && aligned.numbered[3]==3 && aligned.numbered[7]==7,"插页不使后续正文编号偏移")
        try check(PageTypeRecognition.alignBody(count:5,observations:[0:1,4:5]).numbered.isEmpty,"缺少连续印刷页码时不猜测连续编号")
        let body=Array(0..<36)
        let printed=Dictionary(uniqueKeysWithValues:body.map{($0,$0+1)})
        var evidence=ScannedPageEvidence()
        for i in body {evidence.layout[i] = .init(aspect:0.65)}
        evidence.layout[7] = .init(aspect:0.65,picture:true)
        var hidden=printed;hidden[7]=nil
        let occupied=evidence.align(body:body,observations:hidden)
        try check(occupied.inserts.isEmpty && occupied.numbered[7]==8,"章首页或通栏图未印数字仍占正文号")
        try check(evidence.align(body:body,observations:printed).inserts.isEmpty,"有连续页码的图片保留在正文")
        var extra=hidden
        for i in 8..<36 {extra[i]=i}
        let inserted=evidence.align(body:body,observations:extra)
        try check(inserted.inserts==[7] && inserted.numbered[8]==8 && inserted.numbered[35]==35,"插图后较长的正文段不导致起页偏移")
        try check(ScannedPageEvidence.bodyStart(extra,after:-1,count:36)==0,"由夹页两侧读数恢复早段起点")
        var faded=extra
        faded[8]=nil
        try check(ScannedPageEvidence.bodyStart(faded,after:-1,count:36)==0,"夹页前一个页码模糊仍保留正文起页")
        evidence.folios=[30:17,31:18,35:22,36:23]
        try check(evidence.continuousBody(at:34,start:14) && !evidence.continuousBody(at:34,start:12),"原目录中的前言可在正文中连续编号")
        evidence.folios=[:]
        evidence.layout[7] = .init(aspect:0.65)
        try check(evidence.align(body:body,observations:extra).inserts.isEmpty,"无图像证据的页号错位不直接判断为插图")
        var transient=printed
        for i in 13...19 {transient[i]=i-7}
        let recovered=evidence.align(body:body,observations:transient)
        try check(recovered.inserts.isEmpty && recovered.numbered==printed,"短段数字误读后原序列恢复")
        evidence.layout[1] = .init(aspect:0.32)
        try check(evidence.narrow(1) && !evidence.narrow(2),"比较正文版幅区分折页候选")
        try check(ScannedPageEvidence.matter("編輯委員會",front:true) && ScannedPageEvidence.matter("本叢書已出版",front:false),"繁体文前与文后辅文")
        try check(!ScannedPageEvidence.matter("附录一",front:false) && !ScannedPageEvidence.matter("参考文献",front:false),"附录和文献不视为宣传页")
        try check(ScannedPageEvidence.imprint("出版社  责任编辑  印刷  定价") && !ScannedPageEvidence.imprint("定价 50元"),"版权组合证据")
        try check(PageTypeRecognition.heading("目\n錄\n第一章")==4 && PageTypeRecognition.heading("前\n言")==3,"拆开的页首标题")
        try check(PageTypeRecognition.heading("日录\n篇一……...\n篇二……...")==4 && PageTypeRecognition.heading("日录")==nil,"模糊目录需点线或数字列佐证")
        try check(ScannedPageEvidence.bodyStart([3:1,4:2,5:3,6:4,7:5,8:6,14:1,15:2,16:3,17:4,18:5,19:6,20:7],after:8,count:46)==14,"目录之前重新起号的前言不影响正文")
        let missing=Dictionary(uniqueKeysWithValues:(0..<36).map{($0,$0<13 ? $0+1:$0+2)})
        try check(ScannedPageEvidence.bodyStart(missing,after:-1,count:36)==0,"正文早段缺页不前移正文起点")
        var noisy=Dictionary(uniqueKeysWithValues:(5..<36).map{($0,$0<18 ? $0-4:$0-3)})
        noisy[16]=13
        try check(ScannedPageEvidence.bodyStart(noisy,after:-1,count:36)==5,"跳号前的单次误读不改变起点")
        let gap=evidence.align(body:body,observations:missing)
        try check(gap.numbered[13]==15 && gap.review.contains(13) && gap.inserts.isEmpty,"正文跳号位置提示核对且不虚构夹页")
        let sparse=Dictionary(uniqueKeysWithValues:stride(from:0,to:36,by:5).map{($0,$0+1)})
        try check(evidence.align(body:body,observations:sparse).numbered==printed,"多处稀疏印刷数字共同支持连续页号")
        try check(PageInspection.folio("4＼ 书眉")==4 && PageInspection.folio("书眉 ／105")==105,"书眉斜线两侧的页码")
        try check(CatalogHits.optionalSubjects(["出版地":"北京","出版日期":"2024.04"]) && !CatalogHits.optionalSubjects(["出版地":"北京","出版日期":"2024.03"]),"新版 CIP 生效月份")
        try check(!CatalogHits.optionalSubjects(["出版地":"台北","出版日期":"2026.01"]) && CatalogHits.optionalSubjects(["出版日期":"2025"],mainlandSource:true),"地区与读秀来源限定")
        var row=CatalogRecord(values:["书名":"测试","ISBN":"9787030606020","主题词":"无关","出版日期":"2025.01"],source:"读秀 · 浙图")
        row.comparison=CatalogAudit(steps:[],headline:"测试",evidence:[:],conflicts:[],matched:1)
        try check(CatalogHits(records:[row]).additions(["书名":"测试","出版日期":"2025.01"],locked:[])?.keys.contains("主题词")==false,"新版题录不自动填入主题词")
        try emit(["passed":checks.count,"checks":checks]);exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==3 || args.count==4,args[1]=="--page-type-preview" {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        let proposal=try PageTypeRecognition.scan(book)
        var sequence=PageSequence(book);try sequence.adoptRecognition(proposal)
        if args.count==4,args[3]=="--apply",sequence.changed {_=try sequence.save(backup:false,preserveDates:true)}
        try emit(["count":book.pages.count,"changed":proposal.changed,"groups":book.pages.indices.map{proposal.keys[$0]!.group},"numbers":book.pages.indices.map{proposal.keys[$0]!.number},"originalGroups":book.pages.map{$0.key.group},"originalChapters":book.chapters.count,"review":proposal.findings.map{$0.text}]);exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==2,args[1]=="--pdf-studio-tests" {
    do {
        _=NSApplication.shared
        let fm=FileManager.default,folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:folder)}
        var checks=[String]()
        func check(_ ok:Bool,_ name:String)throws {guard ok else {throw ReaderFailure(name)};checks.append(name)}
        func url(_ name:String)->URL {folder.appendingPathComponent(name+".pdf")}
        let bounds=CGRect(x:0,y:0,width:400,height:600),box=CGRect(x:20,y:100,width:210,height:40)
        let source=try StudioEngine.draw([StudioEdit(box:box,text:"Original")],in:bounds)
        for name in ["a","b"] {try source.write(to:url(name))}
        var draft=try StudioBook(url("a"))
        let objects=try StudioEngine.objects(source,0)
        try check(objects.first?.text=="Original","读取原文字对象")
        draft.pages[0].changes=[StudioEdit(remove:objects.first?.index,box:box,text:"Revised")]
        try draft.insert([url("b")],at:1)
        draft.blank(after:1);draft.move([1,2],to:0);draft.pages[0].angle=90
        try draft.write([(url("copy"),draft.pages)])
        guard let copy=PDFDocument(url:url("copy")) else {throw ReaderFailure("另存结果不可读")}
        try check(copy.pageCount==3 && copy.page(at:0)?.rotation==90 && copy.page(at:1)?.bounds(for:.mediaBox)==bounds,"合并、移动、空白页、旋转")
        let content=copy.page(at:2)?.string ?? ""
        try check(content.contains("Revised") && !content.contains("Original"),"文字替换后原对象已移除")
        try check(try Data(contentsOf:url("a"))==source,"另存不修改来源")
        try draft.write([(url("one"),[draft.pages[0]]),(url("two"),Array(draft.pages.suffix(2)))])
        try check(PDFDocument(url:url("one"))?.pageCount==1 && PDFDocument(url:url("two"))?.pageCount==2,"提取和拆分")
        var rejected=false
        do {try draft.write([(url("other"),draft.pages),(url("one"),draft.pages)])}catch{rejected=true}
        try check(rejected && !fm.fileExists(atPath:url("other").path),"拆分冲突不留下部分结果")
        draft.pages.remove(at:1)
        try draft.write([(draft.original,draft.pages)],direct:true)
        try check(PDFDocument(url:draft.original)?.pageCount==2,"删除页与直接保存")
        rejected=false
        do {try draft.write([(draft.original,draft.pages)],direct:true)}catch{rejected=true}
        try check(rejected,"拒绝覆盖已经变化的文件")
        let extended=["书名":"测试图书","作者":"张明著","出版日期":"2026.03","出版地":"台北","主题词":"书目","出版社":"测试出版社","SS号":"12345678"]
        try NativeDocumentMetadata.write(extended,from:url("a"),to:url("info"))
        var stamped=try StudioBook(url("info"))
        stamped.blank(after:0)
        try stamped.write([(url("info-out"),stamped.pages)])
        let info=try BookArchive(url:url("info-out"))
        try check(extended.allSatisfy{info.metadata[$0.key]==$0.value},"页面整理后保留完整图书信息")
        let spread=PDFDocument(),inputDoc=PDFDocument(data:source)!
        spread.insert(inputDoc.page(at:0)!.copy() as! PDFPage,at:0)
        let parent=PDFOutline()
        for (index,x) in [40,350].enumerated() {
            let item=PDFOutline();item.label="目标 \(index)"
            item.destination=PDFDestination(page:spread.page(at:0)!,at:CGPoint(x:x,y:250))
            parent.insertChild(item,at:index)
        }
        spread.outlineRoot=parent
        try spread.dataRepresentation()!.write(to:url("pair"))
        try check(PDFDocument(url:url("pair"))?.outlineRoot?.numberOfChildren==2,"拼页输入含两个书签")
        var half=SpreadPlan();half.choose(.pair)
        var pair=try StudioBook(url("pair"))
        try pair.splitSpreads([half])
        let result=try pair.output(pair.pages)
        guard let reread=PDFDocument(data:result),let toc=reread.outlineRoot else {throw ReaderFailure("切分后书签丢失")}
        try check(reread.pageCount==2 && toc.numberOfChildren==2 && toc.child(at:0)?.destination?.page === reread.page(at:0) && toc.child(at:1)?.destination?.page === reread.page(at:1),"拼页按书签目标横坐标区分左右页")
        let original=try StudioBook(url("pair"))
        for angle in [0,90,180,270] {
            var page=original.pages[0];page.angle=angle
            let parts=try half.segments(page)
            try check(parts.count==2 && parts[0].visible.union(parts[1].visible)==bounds && !parts[0].visible.intersects(parts[1].visible.insetBy(dx:1,dy:1)),"旋转 \(angle)° 切分完整且不重叠")
        }
        half.flip()
        var reverse=original;try reverse.splitSpreads([half])
        let rtl=PDFDocument(data:try reverse.output(reverse.pages))!
        try check(rtl.outlineRoot?.child(at:1)?.destination?.page === rtl.page(at:0),"右起拼页首张为右半页，目录随之调整")
        var dust=SpreadPlan();dust.choose(.spine)
        var jacket=original;jacket.blank(after:0)
        try jacket.splitSpreads([dust,SpreadPlan()])
        try jacket.write([(url("jacket"),jacket.pages)])
        let typed=try BookArchive(url:url("jacket"))
        try check(typed.pages.map{$0.key.group}==[0,8,5,13,9,7],"整张书衣分为封面、前折页、书脊、后折页和封底，正文独立编号")
        var mirror=original;dust.flip()
        try mirror.splitSpreads([dust])
        try check(mirror.pages.first!.visible.midX<200 && mirror.pages.last!.visible.midX>200,"反向装订的书衣可镜像切分")
        var invalid=half;invalid.cuts=[0]
        rejected=false
        do {_=try invalid.segments(original.pages[0])} catch {rejected=true}
        try check(rejected,"拒绝零宽度切分")
        var edited=original.pages[0]
        edited.changes=[StudioEdit(box:box,text:"First")]
        let moved=box.offsetBy(dx:20,dy:25)
        try edited.revise(StudioEdit(box:moved,text:"Moved"),slot:0)
        try check(edited.pendingObjects.count==1 && edited.pendingObjects.first?.bounds==moved && edited.pendingObjects.first?.text=="Moved","待保存对象二次编辑与移动")
        try edited.revise(StudioEdit(box:.zero),slot:0)
        try check(edited.changes.isEmpty,"删除新对象不影响原稿")
        edited.changes=[StudioEdit(remove:0,box:box,text:"Replaced")]
        try edited.revise(StudioEdit(box:moved,text:"Revised"),slot:0)
        try check(edited.changes.first?.remove==0,"再次修改保留被替换对象的索引")
        let filename=BatchNaming.filenameValues(URL(fileURLWithPath:"/2010-王明注譯.新譯測試上.三民書局股份有限公司_12345678.pdf"))
        try check(filename["书名"]=="新譯測試（上）" && filename["出版日期"]=="2010" && filename["作者"]=="王明注譯","台湾分册文件名解析")
        let html="<h1>測試（上）</h1><li class=\"ga\"><h3>ISBN13：9789571438962</h3></li><li class=\"ga\"><h3>出版社：三民書局</h3></li><li class=\"ga\"><h3>出版日：2012/06/10</h3></li><li class=\"ga\"><h3>最新刷日期：2021/12</h3></li><div>定價</div>：NT$ 300 元"
        let listing=try SanminCatalog.parse(html)
        try check(listing?.values["原书定价"]=="300" && listing?.values["币种"]=="TWD" && listing?.values["出版日期"]=="2012.06","书局只取定价和出版日期，不误用刷次")
        let credits=try SanminCatalog.parse(html+"<li class=\"ga\"><h3>作者：張三;李四-著;王明-譯</h3></li>")
        try check(credits?.values["作者"]=="張三，李四著；王明譯","责任方式分组")
        if let credits {
            for (name,year,ok) in [("測試（上）","2012",true),("測試（下）","2012",false),("測試（上）","2011",false)] {
                var compare=CatalogComparison()
                compare.include(CatalogHits(records:[credits]),site:.sanmin,local:["书名":name,"作者":"張三，李四著；王明譯","出版日期":year,"出版社":"三民書局"])
                try check((!compare.sources.isEmpty)==ok,"分册和年份互证 \(name) \(year)")
            }
        }
        var attempts=0
        let bitmap=CGContext(data:nil,width:200,height:250,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!.makeImage()!
        let _=try BibliographicOCR.resilientLines(bitmap,options:.saved) { image,_ in
            attempts+=1
            if attempts==1 {throw NSError(domain:"TextRecognition.CRImageReaderError",code:1)}
            try check(image.width<bitmap.width && image.bitsPerPixel==32,"识别失败后重建 RGB 缓冲区")
            return []
        }
        try emit(["passed":checks.count,"checks":checks]);exit(0)
    } catch {FileHandle.standardError.write(Data(error.localizedDescription.utf8));exit(1)}
}
if args.count==4,["--page-sequence","--local-page-map"].contains(args[1]) {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2]))
        var draft=PageSequence(book)
        if args[1]=="--local-page-map",args[3]=="clear" {
            let (updated,_)=try draft.persistLocalMap(clear:true)
            try emit(["cleared":updated.loose?.localMap==nil]);exit(0)
        }
        let operations=try JSONDecoder().decode([[Int]].self,from:Data(args[3].utf8))
        for op in operations {
            guard op.count>=2,op[1]>0,op[1]<=draft.order.count else {throw ReaderFailure("页序操作越界。")}
            let id=draft.order[op[1]-1]
            switch op[0] {
            case 0: try draft.delete([id])
            case 5:_=try draft.replaceWithMarkers([id])
            case 6:try draft.delete([id],fallback:.previous)
            case 7 where op.count==3 && (1...draft.order.count).contains(op[2]):try draft.delete([id],fallback:.page(draft.order[op[2]-1]))
            case 1,2: try draft.insert(by:id,before:op.last==0,marked:op[0]==2)
            case 3 where op.count==3 && op[2]>0:try draft.move([id],to:op[2]-1)
            case 8 where op.count==3 && (-1..<PageKey.prefixes.count).contains(op[2]):draft.mark([id],group:op[2]<0 ? nil:op[2])
            case 9,10:try draft.renumber(op[0]==9 ? .sorted:.inPlace,bodyStart:op.count==3 ? op[2]:1)
            case 11:draft.mark(draft.order,group:nil)
            case 12 where op.count>=4 && op.dropFirst(3).allSatisfy({(1...draft.order.count).contains($0)}):
                try draft.drop(Set(([id]+op.dropFirst(3).map{draft.order[$0-1]})),at:op[2])
            case 4 where op.count==4 && PageKey.prefixes.indices.contains(op[2]) && (0...999999).contains(op[3]):draft.recode([id],group:op[2],number:op[3])
            default:throw ReaderFailure("未知的页面调整。")
            }
        }
        let (updated,_)=try args[1]=="--local-page-map" ? draft.persistLocalMap():draft.save(backup:false,preserveDates:true)
        try emit(["pages":updated.pages.map{$0.label},"chapters":updated.chapters.map{$0.pageIndex+1}])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count == 6, args[1] == "--adjust-pages" {
    do {
        let source = URL(fileURLWithPath: args[2]), target = URL(fileURLWithPath: args[3])
        let edit = try JSONDecoder().decode(PageAdjustment.self, from: Data(args[5].utf8))
        let pages = try PageAdjustment.pages(args[4], count: 100_000)
        try PageAdjustmentWriter.save(from: source, to: target, pages: pages, edit: edit)
        try emit(["adjusted": pages.count])
        exit(0)
    } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
}
if args.count==2,args[1]=="--display-filter-tests" {
    do {
        let c=CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(CGRect(x:0,y:0,width:100,height:100))
        let white=c.makeImage()!
        func rgb(_ image:CGImage)->NSColor {
            var bytes=[UInt8](repeating:0,count:4)
            bytes.withUnsafeMutableBytes { raw in
                let sample=CGContext(data:raw.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                sample.draw(image,in:CGRect(x:-50,y:-50,width:100,height:100))
            }
            return NSColor(srgbRed:Double(bytes[0])/255,green:Double(bytes[1])/255,blue:Double(bytes[2])/255,alpha:1)
        }
        var options=PageDisplayOptions();options.warm=true
        let warm=rgb(try PageDisplayFilters.render(white,options:options))
        guard abs(warm.redComponent-245.0/255)<0.03,abs(warm.blueComponent-204.0/255)<0.03 else{throw ReaderFailure("护眼白底映射不符。")}
        options = .init();options.brightness = -0.3
        guard rgb(try PageDisplayFilters.render(white,options:options)).redComponent<0.9 else{throw ReaderFailure("亮度调整未生效。")}
        c.setFillColor(CGColor(red:1,green:0,blue:0,alpha:1));c.fill(CGRect(x:0,y:0,width:100,height:100))
        guard PageDisplayFilters.blackWhiteRange(c.makeImage()!)==nil else{throw ReaderFailure("照片颜色被错误拉伸。")}
        c.setFillColor(CGColor(gray:0.65,alpha:1));c.fill(CGRect(x:0,y:0,width:50,height:100))
        c.setFillColor(CGColor(gray:0.95,alpha:1));c.fill(CGRect(x:50,y:0,width:50,height:100))
        guard PageDisplayFilters.blackWhiteRange(c.makeImage()!) != nil else{throw ReaderFailure("灰度扫描页未形成自动对比范围。")}
        let migrated=try JSONDecoder().decode(ReadingState.self,from:Data("{\"page\":0}".utf8))
        guard migrated.contrast==1,migrated.gamma==1,!migrated.automaticContrast else{throw ReaderFailure("旧阅读状态迁移失败。")}
        try emit(["passed":5,"checks":["护眼色映射","手动亮度","彩色页保护","灰度自动对比","旧状态迁移"]]);exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count==4,["--epub-ui-test","--reader-features-ui-test","--page-adjustment-ui-test"].contains(args[1]) {
    let app=NSApplication.shared
    let test=FeatureUITest(input:URL(fileURLWithPath:args[2]),output:URL(fileURLWithPath:args[3]),epub:args[1]=="--epub-ui-test", adjustment:args[1]=="--page-adjustment-ui-test")
    app.delegate=test;app.setActivationPolicy(.accessory);withExtendedLifetime(test) {app.run()};exit(0)
}
if args.count==3,args[1]=="--epub-inspect" {
    do {
        let book=try EPUBArchive(url:URL(fileURLWithPath:args[2]))
        try emit(["title":book.title,"metadata":book.metadata,"spine":book.spine,"chapters":book.chapters.map {["title":$0.title,"path":$0.path,"level":$0.level]}])
        exit(0)
    } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count>=3,args[1]=="--pdf-reader-display-test" {
    let app=NSApplication.shared;app.setActivationPolicy(.accessory)
    let domain=Bundle.main.bundleIdentifier ?? "local.uvzreaderlab.rebuild",saved=UserDefaults.standard.persistentDomain(forName:Bundle.main.bundleIdentifier ?? "local.uvzreaderlab.rebuild")
    let reader=ReaderController();reader.smokeMode=true;reader.open(URL(fileURLWithPath:args[2]))
    func waitVector()->Bool {let end=Date().addingTimeInterval(30);while Date()<end {RunLoop.current.run(until:Date().addingTimeInterval(0.05));if reader.hasVectorDisplay {return true}};return false}
    var checks=0
    if waitVector(){checks+=1;reader.rotatePage();if waitVector(){checks+=1};reader.invertedColor();if waitVector(){checks+=1};reader.originalColor();reader.fitWidth();if waitVector(){checks+=1}}
    reader.window.close();if let saved {UserDefaults.standard.setPersistentDomain(saved,forName:domain)} else {UserDefaults.standard.removePersistentDomain(forName:domain)}
    print("{\"passed\":\(checks),\"vectorLayerInstalled\":\(checks==4)}");exit(checks==4 ? 0:1)
}

if args.count>=4,args[1]=="--pdf-vector-test" {
    do {
        let book=try BookArchive(url:URL(fileURLWithPath:args[2])),index=min(5,book.pages.count-1)
        guard let page=try book.vectorPage(at:index) else {throw ReaderFailure("未取得矢量页面。")}
        let base=try book.pageImage(at:index),rect=page.orientedCropSize
        var values:[[String:Any]]=[]
        for scale:CGFloat in [2,4,8] {
            let width=Int(rect.width*scale),height=Int(rect.height*scale)
            guard width*height<60_000_000,let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw ReaderFailure("测试页面超出限制。")}
            let view=VectorPageView(page:page,rotation:0,crop:0,invert:false);view.frame=CGRect(x:0,y:0,width:width,height:height)
            NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:false);view.draw(view.bounds);NSGraphicsContext.restoreGraphicsState()
            guard let sharp=context.makeImage() else {throw ReaderFailure("测试绘制失败。")}
            if scale==8 {let bitmap=NSBitmapImageRep(cgImage:sharp);try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:args[3]))}
            // Compare against PDFKit drawing directly at the same output scale.
            guard let oracle=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw ReaderFailure("测试分配失败。")}
            oracle.setFillColor(CGColor(gray:1,alpha:1));oracle.fill(CGRect(x:0,y:0,width:width,height:height));oracle.scaleBy(x:CGFloat(width)/rect.width,y:CGFloat(height)/rect.height);page.draw(with:.cropBox,to:oracle)
            let count=width*height*4,a=context.data!.assumingMemoryBound(to:UInt8.self),b=oracle.data!.assumingMemoryBound(to:UInt8.self)
            var delta:UInt64=0;for n in 0..<count {delta+=UInt64(abs(Int(a[n])-Int(b[n])))}
            let mean=Double(delta)/Double(count);guard mean<1 else {throw ReaderFailure("矢量绘制与原生PDFKit不符：\(mean)")}
            values.append(["scale":scale,"width":width,"height":height,"nativePDFKitMeanDifference":mean])
        }
        let result:[String:Any]=["passed":values.count,"baselineWidth":base.width,"baselineHeight":base.height,"renders":values]
        let data=try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]);print(String(decoding:data,as:UTF8.self));exit(0)
    } catch {fputs("\(error.localizedDescription)\n",stderr);exit(1)}
}

if args.count>=4,args[1]=="--page-information" {
    do {let book=try BookArchive(url:URL(fileURLWithPath:args[2])),index=(Int(args[3]) ?? 0)-1
        guard book.pages.indices.contains(index) else {throw ReaderFailure("页码超出范围。")}
        let image=try book.pageImage(at:index)
        let value:[String:Any]=["description":book.pageDescription(at:index,width:image.width,height:image.height),"width":image.width,"height":image.height]
        let data=try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]);print(String(decoding:data,as:UTF8.self));exit(0)
    } catch {fputs("\(error.localizedDescription)\n",stderr);exit(1)}
}

if args.count == 2,args[1] == "--text-conversion-tests" {
    var checks:[String]=[]
    func check(_ yes:Bool,_ label:String) throws {guard yes else {throw ReaderFailure(label)};checks.append(label)}
    do {
        try check(TextConversion.apply("繁體漢語 ABC",0)=="繁体汉语 ABC","繁体转简体保留英文")
        try check(TextConversion.apply("简体汉语 ABC",1)=="簡體漢語 ABC","简体转繁体使用系统规则")
        try check(TextConversion.apply("ＡＢＣ１２３",2)=="ABC123","全角转半角")
        try check(TextConversion.apply("ABC123",3)=="ＡＢＣ１２３","半角转全角")
        try check(TextConversion.apply("Abc 中文",4)=="ABC 中文" && TextConversion.apply("AbC 中文",5)=="abc 中文","大小写仅改变字母")
        try check(TextConversion.apply("the BOOK title",6)=="The Book Title","英文词首大写")
        try check(TextConversion.apply("书名:研究,资料;说明?是!",7)=="书名：研究，资料；说明？是！","汉字上下文中文标点")
        try check(TextConversion.apply("English: A, B; C? Yes! ISBN: 1234 2026.03",7)=="English: A, B; C? Yes! ISBN: 1234 2026.03","英文段落、ISBN标签与日期保持原样")
        try check(TextConversion.apply("\t第一章\t12\n\t\t子项\t34",0)=="\t第一章\t12\n\t\t子项\t34","转换保留目录TAB层级和页码")
        try check(TextConversion.apply("“书名”，内容：说明；结束。",8)=="\"书名\",内容:说明;结束.","可显式转为英文标点")
        let suite="UVZColorTests."+UUID().uuidString,d=UserDefaults(suiteName:suite)!;defer {d.removePersistentDomain(forName:suite)}
        try check(AppSettings(defaults:d).pageColor == 1 && ReadingState().color == 1,"未配置时默认页面原色")
        for color in [0,1,2] {AppSettings(defaults:d).set(color,"color");try check(AppSettings(defaults:UserDefaults(suiteName:suite)!).readingState.color == color,"默认配色持久保存 \(color)")}
        try emit(["passed":checks.count,"checks":checks]);exit(0)
    } catch {fputs("\(error.localizedDescription)\n",stderr);exit(1)}
}
if args.count == 2,args[1] == "--online-model-tests" {
    var checks:[String]=[]
    func check(_ yes:Bool,_ label:String) throws {guard yes else {throw ReaderFailure(label)};checks.append(label)}
    do {
        let trialBase="https://readsvr.sslibrary.com/n/readsvr/book/chaoxing/12345678/fixture"
        try check(ChaoxingReader.matches(URL(string:trialBase)!,ss:"12345678"),"同册试读页的独立 SS 核验")
        for value in [trialBase+"?ssid=12345678&ssNumber=12345678",trialBase+"?ssNumber=87654321",trialBase.replacingOccurrences(of:"https:",with:"http:"),trialBase.replacingOccurrences(of:"12345678",with:"12345679"),trialBase.replacingOccurrences(of:".com/",with:".com.example.org/")] {
            try check(!ChaoxingReader.matches(URL(string:value)!,ss:"12345678"),"拒绝混合编号、异册及非官方试读地址")
        }
        let fixedGroup="第一章……2020\n\t第一节\t2"
        try check(try BookmarkDraft.format(fixedGroup,preserveStructure:true)==fixedGroup,"原生无目标标题的年份不作页码")
        let sampleIDs=LibraryDirectory.IDs("SS号=12345678\r\nDX號：000000012345")
        try check(sampleIDs?.matches("DX","000000012345",ss:"12345678",dx:"")==true,"书库保留 DX 前导零")
        try check(sampleIDs?.matches("SS","12345678",ss:"",dx:"000000012346")==false,"书库拒绝第二书号冲突")
        try check(LibraryDirectory.IDs("SS号=12345678\nSSID=12345679")==nil,"书库拒绝多册混用")
        let drives=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:drives,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:drives)}
        for (k,v) in ["c:":"../drive_c","d:":"/Volumes/UVZ Reader Lab 1.2.3","d::":"/dev/rdisk9s1"] {
            try FileManager.default.createSymbolicLink(atPath:drives.appendingPathComponent(k).path,withDestinationPath:v)
        }
        try NumberDirectory.prepareDrives(drives)
        try check(try FileManager.default.contentsOfDirectory(atPath:drives.path)==["c:"],"仅清除专用环境安装盘映射")
        try FileManager.default.createSymbolicLink(atPath:drives.appendingPathComponent("z:").path,withDestinationPath:"/")
        try check((try? NumberDirectory.prepareDrives(drives))==nil,"拒绝未知盘符")
        let numberSample="卷一\t1\r\n\t章一\t1\r\n\t\t节一\t20\r\n"
        func envelope(_ body:String,_ ticket:String="A",_ status:String="ok")throws->String {
            try NumberDirectory.parse(Data("\(ticket)\nDX\n00000001\n\(status)\n\(body)".utf8),ticket:"A",kind:"DX",number:"00000001")
        }
        try NumberDirectory.validate("DX","00000001")
        try check(try NumberDirectory.parseText(numberSample)==envelope(numberSample),"原工具 TXT 与联网目录解析一致")
        try check(try envelope("\t绪论\t1\n第一章\t2\n\t\t")=="绪论\t1\n第一章\t2","孤立绪论和末尾空白行")
        try check((try? envelope("\t第一章\t1\n第二章\t2"))==nil,"不擅自提升正文首项")
        try check(!PublicDirectory.isSubject(URL(string:"https://book.douban.com.example.org/subject/123/")!),"公开书页不接受其他域名")
        try check(!PublicDirectory.isSubject(URL(string:"https://book.douban.com/subject/123/?token=x")!),"拒绝含参数的跳转地址")
        try check(try envelope(numberSample)=="卷一\t1\n\t章一\t1\n\t\t节一\t20","联动保留同页父子目录和原始页码")
        try check((try? envelope(numberSample,"B"))==nil,"拒绝上一次查询结果")
        try check((try? envelope(numberSample,"A","empty"))==nil,"空结果不复用旧内容")
        try check((try? envelope("卷一\t1\n\t\t节一\t2"))==nil,"拒绝跳级的目录")
        try check((try? envelope("卷一\t1\n异常\t0"))==nil,"不丢弃错误条目后继续导入")
        try check((try? NumberDirectory.validate("SS","1234567x"))==nil,"拒绝带字母的 SS 号")
        try check((try? NumberDirectory.validate("DX","000001&x"))==nil,"拒绝 DX 号夹带网址参数")
        // Bookmark record conversion (原书签记录格式保持不变)
        try check(BookmarkDraft.titleMatches("近代城市形成和变迁","近代城市的形成和变迁") &&
                  !BookmarkDraft.titleMatches("城市形成","城市的形成") &&
                  !BookmarkDraft.titleMatches("近代城市的形成和变","近代城市的形成和变迁"),"长竖排标题只容许漏一个的，不忽略其他字或短标题差异")
        let parsed=OnlineReferenceClient.directoryText("分组|01|0|0|0\n正文|0101|2|0|6\n版权|02|1|0|3")
        try check(parsed == "分组\n\t正文\t2\n版权\tleg1","DAT分组、层级与类型页号转换")
        try check(OnlineReferenceClient.directoryText("章一\t10") == "章一\t10","普通文本保持可编辑格式")
        try check(OnlineReferenceClient.directoryText("坏行|01|1|0|99").contains("坏行"),"类型越界行保留标题供人工核对")
        try check(OnlineReferenceClient.directoryText("深|01" + String(repeating:"01",count:40) + "|0|0|0") == String(repeating:"\t",count:32) + "深","层级缩进封顶32级")
        let xml=Data(#"<Tree><Node id="1" Caption="第1卷 2020" PageNumber="0"/><Node id="1-1" Caption="A &amp; B" PageNumber="5"/><Node id="1-2" Caption="序" PageNumber="1" PageType="4"/></Tree>"#.utf8)
        let chapter=Data(#"[{"content":"卷 2024","page":"3-12","dxid":"00000001"},{"content":"尾声","page":"13"}]"#.utf8)
        try check(try NativeDirectory.jsonDirectory(chapter,expectedDX:"00000001")=="卷 2024\t3\n尾声\t13","超星目录区间取起页并保留数字标题")
        try check((try? NativeDirectory.jsonDirectory(chapter,expectedDX:"00000002"))==nil,"超星 JSON 拒绝异册")
        try check((try? NativeDirectory.jsonDirectory(Data(#"[{"content":"合法","page":"1"},{"content":"异常","page":"9-2"}]"#.utf8)))==nil,"异常页段不静默丢行")
        try check(try NativeDirectory.parse(xml,xml:true)=="第1卷 2020\n\tA & B\t5\n\t序\tfow1","原生 XML 标题数字、层级、类型与实体")
        try check(try NativeDirectory.parse(Data("卷 2024|01|0|0|0|\r\n第一章|0101|1|0|6|".utf8),xml:false)=="卷 2024\n\t第一章\t1","DAT 中标题数字不改写为目标页")
        try check((try? NativeDirectory.parse(Data("<html>error</html>".utf8),xml:true))==nil,"服务错误页面不作为书签")
        try check((try? NativeDirectory.parse(Data("<!DOCTYPE tree><tree/>".utf8),xml:true))==nil,"拒绝 XML 文档类型定义")
        let same=Data(#"<tree dxNumber="00000001"><n id="1" Caption="章" PageNumber="1" ssid="12345678"/><n id="1-1" Caption="节" PageNumber="1"/></tree>"#.utf8)
        try check(try NativeDirectory.parse(same,xml:true,expectedSS:"12345678",expectedDX:"00000001")=="章\t1\n\t节\t1","XML 同页父子保留层级及前导零书号")
        try check((try? NativeDirectory.parse(same,xml:true,expectedSS:"12345679"))==nil,"XML 拒绝条目 SS 冲突")
        try check((try? NativeDirectory.parse(same,xml:true,expectedDX:"00000002"))==nil,"XML 拒绝根节点 DX 冲突")
        let wrongParent=Data(#"<tree><n id="1" Caption="章" PageNumber="1"/><n id="2-1" Caption="节" PageNumber="1"/></tree>"#.utf8)
        try check((try? NativeDirectory.parse(wrongParent,xml:true))==nil,"XML 不把缺失父项的子项挂到其他章")
        let mixed=Data(#"[{"content":"甲","page":"1","ssId":12345678},{"content":"乙","page":"1","SSID":"12345679"}]"#.utf8)
        try check((try? NativeDirectory.jsonDirectory(mixed))==nil,"无本书编号时也拒绝 JSON 混册")
        try check((try? NativeDirectory.jsonDirectory(Data(#"[{"content":"甲","page":"1","ssid":"12345678"}]"#.utf8),expectedSS:"12345679"))==nil,"JSON 拒绝异册 SS")
        try check((try? NativeDirectory.parse(Data("章|01|1|0|6\n条|010101|1|0|6".utf8),xml:false))==nil,"五段目录拒绝跳级")
        // SS 号校验
        try check((try? ZhejiangBookmarkCodec.ssid(" 12345678 ")) == "12345678","SS号去空白后接受8位数字")
        for bad in ["bad","1234567","123456789","1234abcd"] {
            do {_ = try ZhejiangBookmarkCodec.ssid(bad);throw ReaderFailure("accepted ssid")} catch let e as ReaderFailure where e.message != "accepted ssid" {checks.append("拒绝无效SS号 \(bad)")}
        }
        // 读取详情页脚本返回的目录条目
        let payload:[String:Any] = ["state":"directory","rows":[
            ["title":" 第一章  绪论\t","depth":0,"page":1],
            ["title":"第一章  绪论","depth":0,"page":1],
            ["title":"第一节 背景","depth":1,"page":"2"],
            ["title":"附录|资料","depth":0,"page":0]
        ]]
        let rows=try ZhejiangBookmarkCodec.rows(from:payload)
        let longTitle=String(repeating:"长",count:240)
        let longRows=try ZhejiangBookmarkCodec.rows(from:["rows":[["title":longTitle,"depth":0,"page":1]]])
        try check(longRows.first?.title==longTitle,"长标题完整保留")
        try check((try? ZhejiangBookmarkCodec.rows(from:["rows":[["title":String(repeating:"长",count:1001),"depth":0,"page":1]]]))==nil,"超限目录不截断导入")
        try check(rows.count == 4 && rows[1]==rows[0] && rows[0] == ZhejiangDirectoryRow(title:"第一章 绪论",depth:0,page:1),"清洗空白并保留连续重复条目")
        try check(rows[2] == ZhejiangDirectoryRow(title:"第一节 背景",depth:1,page:2),"字符串页码与层级解析")
        try check(rows[3] == ZhejiangDirectoryRow(title:"附录｜资料",depth:0,page:0),"竖线转全角，保留分组")
        for bad in [["title":"页号异常","depth":0,"page":-4],["title":"层级异常","depth":33,"page":3],["title":"","depth":0,"page":3],["title":"非法数字","depth":0,"page":true],["title":"非整数","depth":0,"page":1.2]] as [[String:Any]] {
            try check((try? ZhejiangBookmarkCodec.rows(from:["rows":[bad]]))==nil,"拒绝错误条目，避免截短目录或误设页号")
        }
        try check(try ZhejiangBookmarkCodec.rows(from:["rows":"not-an-array"]).isEmpty,"结构不符返回空目录")
        // 重新编码为五段记录并复用书签转换
        let lines=ZhejiangBookmarkCodec.archiveLines(rows)
        try check(lines == "第一章 绪论|01|1|0|6\n第一章 绪论|01|1|0|6\n第一节 背景|0101|2|0|6\n附录｜资料|01|0|0|0","五段记录保留层级、页码与类型")
        let text=ZhejiangBookmarkCodec.directoryText(rows)
        try check(text == "第一章 绪论\t1\n第一章 绪论\t1\n\t第一节 背景\t2\n附录｜资料","目录文本复用TAB层级与页号")
        try check(rows.allSatisfy { $0.title.count <= 200 && $0.depth <= 32 && $0.page >= 0 },"条目清洗结果满足边界约束")
        try check(try ZhejiangBookmarkCodec.rows(from:["state":"none"]).isEmpty,"无目录结果返回空条目")
        try check(!CatalogPage.directory.isEmpty && CatalogPage.directory.contains("bookDetail"),"详情页目录脚本已内置")
        try emit(["passed":checks.count,"checks":checks]);exit(0)
    } catch {fputs("\(error.localizedDescription)\n",stderr);exit(1)}
}
if args.count==3,args[1]=="--audit-conversion" {
    do {try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(ConversionReview.deep(URL(fileURLWithPath:args[2]),cancelled:{false},progress:{_,_ in})));exit(0)}
    catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
}
if args.count>=4,args[1] == "--convert-pdf" {
    do {
        let source=URL(fileURLWithPath:args[2]),target=URL(fileURLWithPath:args[3]);var options=ConversionOptions();var cancel=false
        options.outputDirectory=target.deletingLastPathComponent().path;options.skipBadPages=args.contains("--skip-bad");options.writeBookmarks = !args.contains("--no-bookmarks");options.writeMetadata = !args.contains("--no-metadata")
        if let raw=args.first(where:{$0.hasPrefix("--dpi=")}) {options.fallbackDPI=Double(raw.dropFirst(6)) ?? 0}
        let cancelAfter=args.first(where:{$0.hasPrefix("--cancel-after=")}).flatMap {Int($0.dropFirst(15))}
        options.optimize = !args.contains("--standard-flate")
        options.partitions=args.contains("--section-bookmarks")
        if let raw=args.first(where:{$0.hasPrefix("--confirmed-missing=")}) {
            options.confirmed=try ConversionReview.numbers(String(raw.dropFirst("--confirmed-missing=".count)))
        }
        let result=try ConversionService.convert(source,stem:target.deletingPathExtension().lastPathComponent,options:options,cancelled:{cancel},progress:{p in if let limit=cancelAfter,p.completed>=limit {cancel=true}})
        try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(result));print("");exit(0)
    } catch {fputs("\(error.localizedDescription)\n",stderr);exit(1)}
}
if args.count >= 3,args[1] == "--ocr-image" {
    do {
        let url = URL(fileURLWithPath:args[2])
        guard let src = CGImageSourceCreateWithURL(url as CFURL,nil),let image = CGImageSourceCreateImageAtIndex(src,0,nil) else { throw ReaderFailure("图像无法读取。") }
        let options = RecognitionOptions(language:args.first(where:{$0.hasPrefix("--language=")}).map {String($0.dropFirst(11))} ?? "auto",layout:args.first(where:{$0.hasPrefix("--layout=")}).map {String($0.dropFirst(9))} ?? "auto")
        let lines = try BibliographicOCR.lines(image,options:options),text = TextRecognition.ordered(lines).map(\.text).joined(separator:"\n")
        let a = BibliographicExtraction.analyse(text)
        try emit(["text":text,"metadata":a.values,"verticalLines":lines.filter(\.vertical).count,"lines":lines.map {["text":$0.text,"confidence":$0.confidence,"vertical":$0.vertical]}]);exit(0)
    } catch { fputs("\(error.localizedDescription)\n",stderr);exit(1) }
}
if args.count >= 4, ["--apply-draft", "--rename-book", "--update-information"].contains(args[1]) {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
        if args[1] == "--apply-draft" {
            let draft = try JSONDecoder().decode(BookEditDraft.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
            let backups = try book.saveEdits(draft, backup: args.contains("--backup"), preserveDates: !args.contains("--update-dates"), writeInfo: !args.contains("--contents-only"))
            try emit(["saved": true, "backups": backups.map(\.path), "location": book.editingLocation])
        } else if args[1] == "--update-information" {
            let change = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [String: Any]
            let path = try book.updateInformation(stem: change["stem"] as? String ?? book.url.deletingPathExtension().lastPathComponent, metadata: change["metadata"] as? [String: String], backup: args.contains("--backup"), preserveDates: !args.contains("--update-dates"))
            try emit(["path": path.path])
        } else { try emit(["path": try book.renamedURL(stem: args[3], preserveDates: !args.contains("--update-dates")).path]) }
        exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count >= 3,["--batch-propose","--batch-apply","--batch-merge"].contains(args[1]) {
    do {
        if args[1] == "--batch-propose" {
            let urls = try BatchNaming.discover(URL(fileURLWithPath:args[2]),recursive:args.contains("--recursive"))
            var rows: [[String:Any]] = []
            for url in urls {
                do {
                    let proposal = try autoreleasepool { try BatchNaming.analyse(url,ocr:!args.contains("--no-ocr"),forcePDFOCR:args.contains("--pdf-full-ocr")) }
                    let data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(proposal)) as! [String:Any]
                    rows.append(["path":url.path,"proposal":data,"candidates":proposal.candidates,"suggestedName":proposal.suggestedName,"reviewReasons":proposal.reviewReasons])
                } catch { rows.append(["path":url.path,"error":error.localizedDescription]) }
            }
            try emit(["books":rows,"count":urls.count]); exit(0)
        }
        if args[1] == "--batch-merge" {
            let input = try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:args[2]))) as! [String:Any]
            let evidence = try JSONDecoder().decode([NamingEvidence].self,from:JSONSerialization.data(withJSONObject:input["evidence"] ?? []))
            let proposal = BatchNaming.merge(original:input["original"] as? [String:String] ?? [:],evidence:evidence)
            try emit(["metadata":proposal.metadata,"candidates":proposal.candidates,"suggestedName":proposal.suggestedName,"reviewReasons":proposal.reviewReasons]); exit(0)
        }
        let input = try JSONDecoder().decode([BatchNameRequest].self,from:Data(contentsOf:URL(fileURLWithPath:args[2])))
        let errors = BatchNaming.preflight(input)
        guard errors.isEmpty else { try emit(["saved":false,"errors":errors.map { ["row":$0.key,"error":$0.value] }]); exit(1) }
        var outcomes: [BatchNameOutcome] = []
        for request in input {
            do { let url = try BatchNaming.apply(request,backup:args.contains("--backup"),preserveDates:!args.contains("--update-dates")); outcomes.append(BatchNameOutcome(original:request.path,destination:url.path,error:nil)) }
            catch { outcomes.append(BatchNameOutcome(original:request.path,destination:nil,error:error.localizedDescription)) }
        }
        try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(outcomes)); print(""); exit(outcomes.allSatisfy{$0.error == nil} ? 0 : 1)
    } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count >= 3, args[1] == "--page-audit" || args[1] == "--correct-pages" || args[1] == "--plan-pages" {
    do {
        let book = try BookArchive(url:URL(fileURLWithPath:args[2]))
        if args[1] == "--page-audit" {
            let extraFile = args.dropFirst(3).first(where:{ !$0.hasPrefix("--") })
            let extra: [InspectionTarget] = try extraFile.map { try JSONDecoder().decode([InspectionTarget].self,from:Data(contentsOf:URL(fileURLWithPath:$0))) } ?? []
            var findings = args.contains("--ocr") ? try PageInspection.scan(book,extra:extra) : PageInspection.structural(book)
            if let option = args.first(where:{$0.hasPrefix("--current-page=")}),let physical = Int(option.dropFirst("--current-page=".count)),book.pages.indices.contains(physical-1) {
                findings += try PageInspection.currentPage(book,index:physical-1,image:book.pageImage(at:physical-1))
            }
            try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(findings)); print("")
        } else {
            guard args.count > 3 else { throw ReaderFailure("缺少修改列表。") }
            let changes = try JSONDecoder().decode([PageCorrection].self,from:Data(contentsOf:URL(fileURLWithPath:args[3])))
            let plan = try PageCorrectionPlan(book:book,changes:changes)
            if args[1]=="--correct-pages" && book.storesNativeInformation {
                var draft=PageSequence(book)
                for change in changes {draft.recode([change.page-1],group:change.group,number:change.number)}
                _=try draft.save(backup:args.contains("--backup"),preserveDates:!args.contains("--update-dates"))
            } else if args[1] == "--correct-pages" { _ = try book.correctPages(changes,backup:args.contains("--backup"),preserveDates:!args.contains("--update-dates")) }
            try emit(["renames":plan.renames,"saved":args[1] == "--correct-pages"])
        }; exit(0)
    } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count >= 3, args[1] == "--ocr-metadata" || args[1] == "--extract-metadata" {
    do {
        if args[1] == "--extract-metadata" { let analysis = BibliographicExtraction.analyse(try String(contentsOfFile:args[2],encoding:.utf8)); try emit(["metadata":analysis.values,"evidence":try JSONSerialization.jsonObject(with:JSONEncoder().encode(analysis.evidence)),"notes":analysis.notes]) }
        else {
            let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
            let result = try CopyrightMetadata.recognize(book: book, currentPage: args.count > 3 ? (Int(args[3]) ?? 1) - 1 : nil)
            try emit(["metadata": result.values, "filled": BookMetadata.filling(book.metadata, with: result.values), "text": result.text, "pages": result.pages,"evidence":try JSONSerialization.jsonObject(with:JSONEncoder().encode(result.evidence)),"notes":result.notes])
        }
        exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count == 4, args[1] == "--decode-page" {
    do { try PageDecoder.decodedData(Data(contentsOf: URL(fileURLWithPath: args[2]))).write(to: URL(fileURLWithPath: args[3])); exit(0) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count == 5, ["--render-page","--render-thumbnail"].contains(args[1]) {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
        let image = try book.pageImage(at: (Int(args[3]) ?? 1) - 1,thumbnailLimit:args[1]=="--render-thumbnail" ? 384:nil)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ReaderFailure("PNG 输出失败。") }
        try png.write(to: URL(fileURLWithPath: args[4])); exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count == 5, args[1] == "--resolve-page" {
    do {
        let book = try BookArchive(url:URL(fileURLWithPath:args[2])), group = Int(args[3]) ?? 5
        let map = PageAddressing(book), token = group == -1 ? "@" + args[4] : args[4]
        let physical = try map.resolve(token,defaultGroup:group), page = book.pages[physical - 1]
        try emit(["physical":physical,"file":page.name,"group":page.key.group,"number":page.number,"token":map.token(physical),"range":map.range(in:page.key.group)]); exit(0)
    } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count == 3, args[1] == "--export-contents-text" {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
        let text = ContentsTextCodec.text(BookEditDraft(book: book).chapters, book: book)
        FileHandle.standardOutput.write(Data(text.utf8)); exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count >= 4, args[1] == "--parse-contents-text" {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
        let text = try String(contentsOfFile: args[3], encoding: .utf8), base = args.count > 4 ? Int(args[4]) ?? 1 : 1
        let chapters = try ContentsTextCodec.chapters(text, book: book, base: base, defaultGroup: args.count > 5 ? Int(args[5]) ?? 5 : 5, allowUnresolved: args.contains("--draft"))
        var draft = BookEditDraft(book: book); draft.chapters = chapters
        if !args.contains("--draft") { _ = try draft.validated(for: book) }
        try emit(["unresolvedTargets":chapters.map { $0.unresolvedTarget as Any? ?? NSNull() }, "chapters": chapters.map { ["title": $0.title, "page": $0.page, "level": $0.level] }, "metadata": book.metadata,
                  "text": ContentsTextCodec.text(chapters, book: book, base: base), "split": ContentsTextCodec.splitTrailingNumbers(text)])
        exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count >= 8, args[1] == "--ocr-region" {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2])), page = (Int(args[3]) ?? 1)-1
        guard (0..<book.pages.count).contains(page), let x=Double(args[4]),let y=Double(args[5]),let width=Double(args[6]),let height=Double(args[7]) else { throw ReaderFailure("框选参数无效。") }
        let image = try book.pageImage(at: page), cropped = try RegionGeometry.crop(image,rect: CGRect(x: x,y: y,width: width,height: height))
        let text = try ContentsRegionRecognizer.recognize(cropped,headings:book.chapters.map(\.title))
        try emit(["text":text,"contentsText":ContentsOCRText.prepare(text),"width":cropped.width,"height":cropped.height]); exit(0)
    } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count==2,args[1]=="--catalog-routing-tests" {
    _=Task { @MainActor in
        do {
            var checks=[String]()
            func check(_ condition:Bool,_ description:String) throws {
                guard condition else {throw ReaderFailure(description)}
                checks.append(description)
            }
            let auto=CatalogSource.automatic
            var local=["ISBN":"9787539135601","书名":"测试书","出版地":"上海"]
            try check(!auto.priority(["出版地":"上海","书名":"测试"]).contains(where:\.retail),"未提供 ISBN 时不向书店发送书名")
            let dxFixture="000000123456"
            let mobile=try DXReader.entry(dxFixture)
            try check(mobile.query=="dxNumber="+dxFixture && DXReader.trusted(mobile),"移动图书馆仅提交保留前导零的 DX")
            let trialLink=URL(string:"https://img.duxiu.com/jpgfs/book/base/12345678/a/b.shtml")!
            let derived=try DXReader.target(trialLink,dx:dxFixture,direct:true)
            try check(derived=="12345678","仅采用同次阅读详情明确的 SS")
            try check((try? DXReader.target(trialLink,dx:dxFixture,direct:false))==nil,"无同册证据的试读链接拒绝")
            try check((try? DXReader.target(URL(string:trialLink.absoluteString+"?dxNumber=000000123457")!,dx:dxFixture,direct:true))==nil,"不同 DX 号拒绝")
            try check((try? DXReader.target(URL(string:trialLink.absoluteString+"/jpgfs/book/base/87654321/")!,dx:dxFixture,direct:true))==nil,"多 SS 路径拒绝")
            try check(!DXReader.trusted(URL(string:"https://m.5read.com.example.org/")!),"拒绝仿冒登录域名")
            var linked=CatalogRecord(values:["DX号":dxFixture,"SS号":"12345678"])
            try check((try? DXReader.matchedSS(dxFixture,records:[linked],fields:[:]))=="12345678","浙图同册唯一双号")
            try check((try? DXReader.matchedSS(dxFixture,records:[linked,linked],fields:[:]))==nil,"重复题录不核号")
            var secondVolume=linked
            secondVolume.values["书名"]="测试书 下册"
            try check((try? DXReader.matchedSS(dxFixture,records:[secondVolume],fields:["书名":"测试书 上册"]))==nil,"即使号码相符也拦截卷次冲突")
            secondVolume.values=["DX号":dxFixture,"SS号":"12345678","数字版次":"第3版"]
            try check((try? DXReader.matchedSS(dxFixture,records:[secondVolume],fields:["数字版次":"第2版"]))==nil,"即使号码相符也拦截版次冲突")
            linked.inferredSS=true
            try check((try? DXReader.matchedSS(dxFixture,records:[linked],fields:[:]))==nil,"不使用封面推测号")
            let merchant=CatalogHits(records:[CatalogRecord(values:["ISBN":"9787539135601","书名":"测试书","作者":"甲","出版社":"甲社"])])
            var bookseller=CatalogComparison()
            bookseller.include(merchant,site:.dangdang,local:local)
            bookseller.include(CatalogHits(records:[CatalogRecord(values:["ISBN":"9787539135601","书名":"测试书","作者":"甲","出版社":"乙社"])]),site:.jd,local:local)
            try check(bookseller.conflicts.contains("出版社") && bookseller.values["出版社"]==nil,"两家书店出版项冲突不覆盖")
            var wrongProduct=CatalogComparison()
            wrongProduct.include(merchant,site:.jd,local:["ISBN":"9787539135601","书名":"另一册"])
            try check(wrongProduct.sources.isEmpty,"书店同号异名不补入")
            try check(auto.priority(local)==[.nlc,.douban,.kong,.zhejiang,.dangdang,.jd,.google],"大陆优先国家图书馆，最后按 ISBN 查 Google 图书")
            local["SS号"]="12345678"
            try check(auto.priority(local)==[.zhejiang,.nlc,.douban,.kong,.dangdang,.jd,.google],"SS 线索优先读秀且不重复入口")
            try check(auto.priority(["出版地":"臺北"]).prefix(2)==[.taiwan,.primo],"台湾优先国图两种目录")
            try check(auto.priority(["出版地":"九龙"]).prefix(2)==[.hkall,.hk],"香港优先高校联合目录与公图")
            try check(auto.priority(["出版地":"東京"]).first == .ndl,"日本优先国会图书馆")
            try check(auto.priority(["出版地":"Boston"]).first == .loc,"美国按书名优先国会图书馆")
            try check(auto.priority(["出版地":"Boston","ISBN":"9780140328721"]).first == .open,"美国按 ISBN 优先 Open Library")
            try check(auto.priority(["出版地":"上海","ISBN":"9780140328721"]).first == .nlc && auto.priority(["出版地":"香港","ISBN":"9787539135601"]).isEmpty,"地区冲突停止，英语组不覆盖出版地")
            let base=["ISBN":"9787539135601","书名":"测试书"]
            func rows(_ fields:[String:String]) -> CatalogHits {
                CatalogHits(records:[CatalogRecord(values:base.merging(fields){_,b in b})])
            }
            var calls=[CatalogSource]()
            let run=CatalogRun()
            let result=try await run.collect(auto,fields:local,progress:{_ in}) { s,_,_,_ in
                calls.append(s)
                switch s {
                case .google,.zhejiang,.dangdang,.jd:return CatalogHits(records:[])
                case .nlc:return rows(["出版社":"甲社","出版日期":"2021","原书定价":"39"])
                case .douban:return rows(["作者":"张三","出版日期":"2021.05","原书定价":"40"])
                default:return rows(["作者":"张三著","页数":"321"])
                }
            }
            try check(calls==auto.priority(local),"无结果及字段不全顺序换源")
            let changes=result.additions(local,locked:[]) ?? [:]
            try check(changes["作者"]=="张三著" && changes["出版社"]=="甲社" && changes["页数"]==nil,"合并互补信息并保留责任方式")
            try check(changes["出版日期"]=="2021.05","同年保留月份")
            try check(changes["原书定价"]==nil && result.records.first?.comparison?.conflicts.contains("原书定价")==true,"定价冲突不写入并提示")
            try check(result.records.count==4 && result.records.first?.comparison?.evidence["作者"]?.count==2,"保留分来源原值")
            try check(result.additions(local,locked:["页数"])?["页数"]==nil,"人工清空不回填")
            calls=[]
            let complete=["出版地":"上海","作者":"张三著","出版社":"甲社","出版日期":"2021.05","页数":"123","原书定价":"50","中图法分类号":"A","主题词":"甲","摘要":"摘要"]
            _=try await run.collect(auto,fields:local,progress:{_ in}){s,_,_,_ in calls.append(s);return rows(complete)}
            try check(calls==[.zhejiang,.nlc],"完整题录再查一家后停止")
            var mismatch=CatalogComparison()
            mismatch.include(rows(["书名":"测试书 第二卷","作者":"乙"]),site:.nlc,local:local)
            mismatch.include(rows(["ISBN":"9780140328721","出版社":"乙社"]),site:.douban,local:local)
            try check(mismatch.result.additions(local,locked:[])==nil,"同号异卷和异号同名均不能补入")
            calls=[]
            _=try await run.collect(.kong,fields:local,progress:{_ in}){s,_,_,_ in calls.append(s);return rows([:])}
            try check(calls==[.kong],"手动指定只查一家")
            var editions=CatalogComparison()
            let editionLocal=local.merging(["数字版次":"第1版"]){_,b in b}
            let store=try CatalogSource.kong.hits(base.merging(["数字版次":"1","页数":"244"]){_,b in b},term:"9787539135601")
            editions.include(store,site:.kong,local:editionLocal)
            editions.include(rows(["页数":"232","中图法分类号":"A"]),site:.zhejiang,local:editionLocal)
            try check(editions.sources.count==2 && editions.conflicts.contains("页数") && editions.values["页数"]==nil && editions.values["中图法分类号"]=="A","数字版次视同第几版，冲突页数留空，其余可用项照常补入")
            let part=try CatalogSource.nlc.hits(base.merging(["数字版次":"二集"]){_,b in b},term:"9787539135601")
            try check(part.records.first?.values["书名"]=="测试书 二集" && part.records.first?.values["数字版次"]==nil,"卷集归入题名并保留同号分册差异")
            try check(mismatch.result.records.first?.comparison?.evidence["书名"]?.count==1,"同号异卷可查看原值，异号候选单独查看")
            var currency=CatalogComparison()
            currency.include(rows(["原书定价":"100","币种":"TWD"]),site:.taiwan,local:local)
            currency.include(rows(["原书定价":"100","币种":"CNY"]),site:.douban,local:local)
            try check(currency.values["原书定价"]==nil && currency.values["币种"]==nil,"同价不同币种整组保留待核对")
            var pagination=CatalogComparison()
            pagination.include(rows(["页数":"321"]),site:.nlc,local:local)
            try check(pagination.values["页数"]==nil && pagination.evidence["页数"]?.count==1,"单方页数留待核对")
            pagination.include(rows(["页数":"321"]),site:.douban,local:local)
            try check(pagination.values["页数"]=="321","两家页数相同可补空项")
            var queries=[String]()
            let retry=try await run.collect(auto,fields:base,progress:{_ in}){s,f,q,_ in
                queries.append(q ?? CatalogHits.terms(f)[0])
                if s == .nlc && q==nil {return CatalogHits(records:[])}
                var h=rows(complete);h.partial=q != nil;return h
            }
            try check(queries==["9787539135601","测试书","9787539135601"] && retry.records.first?.comparison?.matched==2,"ISBN 查空后改查题名，仍须核对原 ISBN")
            let interrupted=CatalogRun()
            calls=[]
            for _ in 1...2 {
                _=try await interrupted.collect(auto,fields:local,progress:{_ in}){s,_,_,_ in
                    calls.append(s)
                    if s == .zhejiang {throw SiteBrowser.AccessIssue.verification}
                    return rows(complete)
                }
            }
            try check(calls==[.zhejiang,.nlc,.douban,.nlc,.douban],"本轮跳过要求验证的站点并继续其他来源")
            calls=[]
            do {
                _=try await run.collect(auto,fields:local,progress:{_ in}){s,_,_,_ in calls.append(s);throw CancellationError()}
                throw ReaderFailure("取消未生效")
            } catch is CancellationError {try check(calls.count==1,"停止时不再换源")}
            let printed=local.merging(["页数":"331","丛书名":"原丛书","出版日期":"2021.05","出版社":"甲社","作者":"张三著"]){_,b in b}
            var mixed=CatalogComparison()
            mixed.include(rows(["页数":"321","丛书名":"其他丛书","主题词":"历史"]),site:.nlc,local:printed)
            try check(mixed.result.additions(printed,locked:[])==["主题词":"历史"] && mixed.conflicts.isSuperset(of:["页数","丛书名"]),"同一版的局部差异不妨碍独立字段补缺")
            mixed.include(rows(["出版日期":"2022","摘要":"不应出现"]),site:.kong,local:printed)
            try check(mixed.values["摘要"]==nil && mixed.sources.count==1,"异年出版不参与补齐")
            let typo=printed.merging(["书名":"中国古代历吏研究上册"]){_,b in b}
            var near=CatalogComparison()
            near.include(rows(["书名":"中国古代历史研究上册","出版社":"甲社","出版日期":"2021.05","主题词":"历史"]),site:.nlc,local:typo)
            try check(near.result.additions(typo,locked:[])==["主题词":"历史"] && near.conflicts.contains("书名"),"一字误识须同时有 ISBN 和出版项支持，保留原题名")
            let upper=printed.merging(["书名":"中国古代历史研究上册"]){_,b in b}
            var volumes=CatalogComparison()
            volumes.include(rows(["书名":"中国古代历史研究下册","出版社":"甲社","出版日期":"2021.05","主题词":"历史"]),site:.nlc,local:upper)
            try check(volumes.sources.isEmpty,"上下册不能按错字处理")
            var noID=printed;noID["ISBN"]=nil
            var found=CatalogComparison()
            var detail=rows(["作者":"张三著","出版社":"甲社"]);detail.partial=true
            found.include(detail,site:.nlc,local:noID)
            try check(found.values["ISBN"]==base["ISBN"],"按题名查到同作者同出版社的唯一详情可以补 ISBN")
            found.include(rows(["作者":"张三著","出版社":"甲社","ISBN":"9780140328721"]),site:.kong,local:noID)
            try check(found.values.isEmpty && found.conflicts.contains("ISBN"),"多个 ISBN 无法确定版本，暂停自动补齐")
            let parsed=BatchNaming.filenameValues(URL(fileURLWithPath:"/测试题名（四）_张三著_甲书局_2021.03_9787539135601_0000000000XXXX.pdf"))
            try check(parsed["书名"]=="测试题名（四）" && parsed["ISBN"]==base["ISBN"] && parsed["作者"]=="张三著","结构化文件名保留卷册，去除有效 ISBN 后的附码")
            let subtitled=printed.merging(["书名":"测试书：从文字看历史"]){_,b in b}
            var subtitle=CatalogComparison()
            subtitle.include(rows(["作者":"张三著","出版社":"上海甲社","出版日期":"2021","中图法分类号":"K"]),site:.nlc,local:subtitled)
            try check(subtitle.values["中图法分类号"]=="K" && subtitle.conflicts.contains("书名"),"编目只列主标题时保留本地副标题")
            var division=CatalogComparison()
            division.include(rows(["作者":"张三著","出版社":"甲社","出版日期":"2021","主题词":"不应出现"]),site:.nlc,local:printed.merging(["书名":"测试书：第三卷"]){_,b in b})
            try check(division.sources.isEmpty,"冒号后的卷次不能省略")
            var location=CatalogComparison()
            location.include(rows(["出版地":"香港"]),site:.hk,local:base)
            location.include(rows(["出版地":"Xianggang"]),site:.open,local:base)
            try check(location.values["出版地"]=="香港" && location.evidence["出版地"]?.count==2,"出版地不同拼写保留原文并采用中文")
            var draft=BatchNaming.merge(original:[:],evidence:[])
            draft.metadata=["书名":"张三著","作者":"张三著"]
            BatchNaming.reconcileFilename(parsed,proposal:&draft)
            try check(draft.metadata["书名"]=="测试题名（四）" && draft.fieldStatus("书名")=="文件名校正","误将责任者识别为题名时恢复文件名并提示依据")
            var stored=BatchNaming.merge(original:["书名":"张三著"],evidence:[])
            BatchNaming.reconcileFilename(parsed,proposal:&stored)
            try check(stored.metadata["书名"]=="张三著","文件名纠正不覆盖已有内嵌题名")
            for (raw,currency) in [("NTD320","TWD"),("320元港币","HKD"),("NT$ 320","TWD")] {
                let quote=try CatalogSource.douban.hits(base.merging(["原书定价":raw]){_,b in b},term:base["ISBN"]!)
                try check(quote.records.first?.values["原书定价"]=="320" && quote.records.first?.values["币种"]==currency,"定价与币种分开核对 "+raw)
            }
            var translator=BatchNaming.merge(original:[:],evidence:[])
            translator.metadata=["书名":"歷史概説","作者":"張三譯","出版日期":"2012"]
            BatchNaming.reconcileFilename(["书名":"歷史概說","作者":"李四著；張三譯","出版社":"甲社","出版日期":"2012"],proposal:&translator)
            try check(translator.metadata["书名"]=="歷史概說" && translator.metadata["作者"]=="李四著；張三譯","异体字归一核对，找回结构文件名中同译者的完整责任方式")
            var roman=CatalogComparison()
            roman.include(rows(["出版地":"Xianggang"]),site:.open,local:base)
            try check(roman.values["出版地"]=="香港" && roman.evidence["出版地"]?.first?.contains("Xianggang")==true,"明确地名拼写转为中文且来源值仍可见")
            let cooldown=CatalogRun()
            var attempts=0
            for city in ["香港","香港","香港","臺北"] {
                _=try await cooldown.collect(auto,fields:["出版地":city,"书名":"测试书"],progress:{_ in}) {site,_,_,_ in
                    if site == .taiwan {attempts+=1;throw SiteBrowser.AccessIssue.timeout}
                    return CatalogHits(records:[])
                }
            }
            try check(attempts==3,"跨区备用目录超时不影响本地区首选目录")
            let fast=CatalogRun()
            var active=0,peak=0,visits=0
            for _ in 0..<2 {
                let result=try await fast.collect(auto,fields:base,parallel:true,progress:{_ in}) { site,_,_,_ in
                    active+=1;peak=max(active,peak);visits+=1
                    defer {active-=1}
                    try await Task.sleep(nanoseconds:site == .nlc ? 40_000_000:5_000_000)
                    return rows(complete)
                }
                try check(result.records.dropFirst().map(\.source)==[CatalogSource.nlc.rawValue,CatalogSource.douban.rawValue],"并发和缓存结果均按来源优先级显示")
            }
            try check(peak==2 && active==0 && visits==2,"独立站点同时查询，同一批次复用成功结果")
            let taiwan=CatalogSource.taiwan
            try check(taiwan.isISBNForm(taiwan.queryURL("")!) && taiwan.isISBNForm(URL(string:"https://isbn.ncl.edu.tw/NEW_ISBNNet")!),"国图 ISBN 首页兼容系统两种末尾斜杠处理")
            try check(!taiwan.isISBNForm(URL(string:"https://isbn.ncl.edu.tw/NEW_ISBNNet/main_DisplayRecord.php")!) && !taiwan.isISBNForm(URL(string:"https://example.org/NEW_ISBNNet/")!),"台湾查询不在详情或其他网站重复提交")
            let links=["https://ncltw.primo.exlibrisgroup.com/nde/fulldisplay?docid=1","https://ncltw.primo.exlibrisgroup.com/nde/fulldisplay?docid=2"]
            let yearMap=[links[0]:"2012.11",links[1]:"2023.05"]
            func versionLink(_ date:String,_ map:[String:String])->URL? {
                SiteBrowser.detailLink(links,years:map,date:date,term:"9787539135601",site:.primo)
            }
            try check(versionLink("2012",yearMap)?.absoluteString==links.first && versionLink("2023.05",yearMap)?.absoluteString==links.last,"馆藏多版本仅打开唯一日期相符的详情")
            try check(versionLink("2012",[links[0]:"2012.11",links[1]:"2012.12"])==nil && versionLink("2011",yearMap)==nil,"多个同年版本或异年时不代选")
            let tw=try taiwan.hits(base.merging(["数字版次":"三版"]){_,b in b},term:"9787539135601")
            try check(tw.records.first?.values["数字版次"]=="第3版","台湾国图中文数字版次归一")
            var withSeries=printed;withSeries["丛书名"]="测试文丛"
            var joined=["书名":"测试文丛 测试书","丛书名":"测试文丛","作者":"张三著","出版日期":"2021.05","SS号":"12345678","主题词":"历史"]
            var series=CatalogComparison()
            series.include(rows(joined),site:.zhejiang,local:withSeries)
            try check(series.sources.count==1 && series.result.additions(withSeries,locked:[])?["主题词"]=="历史","同册编号与出版项支持的丛书名前缀")
            joined["书名"]="测试文丛 测试书（上）"
            var wrong=CatalogComparison()
            wrong.include(rows(joined),site:.zhejiang,local:withSeries)
            try check(wrong.sources.isEmpty,"去丛书前缀不抹掉卷次")
            let paired=CatalogHits(records:["上册","下册"].map { CatalogRecord(values:["ISBN":base["ISBN"]!,"书名":"测试书"+$0]) })
            let upperPart=["ISBN":base["ISBN"]!,"书名":"測試書（上）"]
            try check(paired.uniqueIndex(for:upperPart)==0 && paired.uniqueIndex(for:base)==nil,"单册同号按上下册判定，缺卷号不默认第一本")
            try check(CatalogHits.titleKey("文稿 第十二冊")==CatalogHits.titleKey("文稿 12册") && CatalogHits.titleKey("文稿（全2冊）") != CatalogHits.titleKey("文稿 第2册"),"中文卷次与阿拉伯数字归一，套装与单册分开")
            try check(CatalogHits.titleKey("四部丛刊")=="四部丛刊" && CatalogHits.titleKey("一卷书")=="一卷书","普通题名不解释为分卷")
            let versionFields=["ISBN":base["ISBN"]!,"书名":"测试书（第二版）"]
            let partEditions=CatalogHits(records:["第1版","第2版"].map {CatalogRecord(values:base.merging(["数字版次":$0]){_,b in b})})
            try check(partEditions.uniqueIndex(for:versionFields)==1 && partEditions.uniqueIndex(for:base)==nil,"书名所带的中文版本号与独立版次互证")
            var mixedVolume=CatalogComparison()
            mixedVolume.include(paired,site:.zhejiang,local:upperPart)
            try check(mixedVolume.sources.count==1 && mixedVolume.values["书名"]=="测试书上册","比较时同号异册不能投票")
            try check(CatalogPart(["书名":"测试书（第2版）","数字版次":"第1版"]).inconsistent,"内部冲突版次不自动判断")
            try check(CatalogHits.titleKey("学报 二〇二四年第二辑 总第五十辑")==CatalogHits.titleKey("學報 2024年第2輯 总第50輯"),"年份与总辑次分别核对")
            try check(CatalogHits.titleKey("学报 2024年第2辑 总第50辑") != CatalogHits.titleKey("学报 2024年第2辑 总第49辑"),"年度分辑相同但总辑次不同仍分开")
            let holds=["a","b","c"]
            let volumeLinks=SiteBrowser.holdings(holds,fields:upperPart,term:base["ISBN"]!,titles:["a":"測試書 上冊","b":"測試書 下冊","c":"測試書 全二冊"],years:[:],editions:[:],imprints:[])
            try check(volumeLinks==["a"],"高校馆藏列表按卷册确定待核对详情")
            let vlinks=SiteBrowser.holdings(holds,fields:versionFields,term:base["ISBN"]!,titles:["a":"测试书","b":"测试书","c":"测试书"],years:[:],editions:["a":"第2版","b":"初版","c":"第3版"],imprints:[])
            try check(vlinks==["a"],"高校馆藏多个版本按明确版次选取")
            let undecided=SiteBrowser.holdings(holds,fields:base,term:base["ISBN"]!,titles:["a":"测试书","b":"测试书","c":"测试书"],years:[:],editions:[:],imprints:[])
            try check(undecided.count==3,"无可靠区分线索时保留多个候选")
            var volumeDraft=BatchNaming.merge(original:[:],evidence:[])
            volumeDraft.metadata=["书名":"典籍选编","出版社":"三民","出版日期":"2005"]
            BatchNaming.reconcileFilename(["书名":"2005-典籍選編(下)-三民書局"],proposal:&volumeDraft)
            try check(volumeDraft.metadata["书名"]=="典籍選編(下)","著录信息一致时恢复文件名分册")
            let partsRun=CatalogRun()
            var visitsByPart=0
            for title in ["选集（上）","选集（下）","选集（下）"] {
                _=try await partsRun.collect(auto,fields:["ISBN":base["ISBN"]!,"书名":title],parallel:true,progress:{_ in}) { site,f,_,_ in
                    if site == .nlc {visitsByPart+=1}
                    return rows(["书名":f["书名"]!])
                }
            }
            try check(visitsByPart==2,"同书号异册隔离缓存，同册再次查询可复用")
            let recovering=CatalogRun()
            var time=Date(),probes=0
            recovering.clock={time}
            for delay in [0,1,1,61] {
                time=time.addingTimeInterval(Double(delay))
                _=try await recovering.collect(auto,fields:["出版地":"香港","书名":"测试文集"],progress:{_ in}) {site,_,_,_ in
                    if site == .hkall {probes+=1;throw SiteBrowser.AccessIssue.timeout}
                    return CatalogHits(records:[])
                }
            }
            try check(probes==3,"临时断线冷却后在同一批恢复")
            var translit=CatalogComparison()
            let romanLocal=["书名":"中国文化与历史","出版社":"香港大学出版社","出版日期":"2021","ISBN":base["ISBN"]!]
            translit.include(rows(["书名":"Zhongguo wen hua yu li shi","出版社":"Xianggang da xue chu ban she","作者":"Anonymous","主题词":"History","出版地":"Xianggang","出版日期":"2021"]),site:.open,local:romanLocal)
            try check(translit.values["出版地"]=="香港" && translit.values["作者"]==nil && translit.values["书名"]==nil,"完整拼音题名与出版信息互证只补有限字段")
            let unit=["书名":"新譯文集（下）","出版社":"三民書局","作者":"王明注譯","出版日期":"2002"]
            let setRow=CatalogRecord(values:["书名":"新譯文集","作者":"王明注譯","出版社":"三民","出版日期":"2002","主题词":"文學","页数":"988","原书定价":"910","ISBN":"9780306406157"])
            var matchSet=CatalogComparison()
            matchSet.include(CatalogHits(records:[setRow]),site:.taiwan,local:unit)
            try check(matchSet.values["主题词"]=="文學" && matchSet.values["ISBN"]==nil && matchSet.values["页数"]==nil && matchSet.values["原书定价"]==nil,"整套信息不覆盖分册的页数、价格或 ISBN")
            var oppositePart=setRow;oppositePart.values["书名"]="新譯文集（上）"
            try check(!SetCatalog.shared(oppositePart,unit,site:.taiwan),"不从其他卷册借用字段")
            let completeSeries=["书名":"史料目録（全2册）","出版日期":"1990-1991","出版社":"甲文庫"]
            let parts=(1...2).map{CatalogRecord(values:["书名":"史料目録 第\($0)分冊","出版日期":"199\($0-1)","出版社":"甲文庫","主题词":"史料","页数":"44"])}
            try check(SetCatalog.sequence(parts,completeSeries)?.values==["主题词":"史料"] && SetCatalog.sequence([parts[1]],completeSeries)==nil,"日本分册必须齐全并核对整套出版起止年")
            let hkInput=["书名":"港版测试书","ISBN":"9789880000003","出版地":"香港"]
            var hkTerms=[String]()
            let hkRun=CatalogRun()
            for _ in 0..<2 {
                _=try await hkRun.collect(auto,fields:hkInput,progress:{_ in}) { site,_,term,_ in
                    if site == .hk {
                        hkTerms.append(term ?? "")
                        if hkTerms.count==1 {throw SiteBrowser.AccessIssue.unavailable}
                    }
                    return CatalogHits(records:[])
                }
            }
            try check(hkTerms==["港版测试书","港版测试书","9789880000003"],"香港单次连接失败不影响下一本，书名查空后查 ISBN")
            try emit(["passed":checks.count,"checks":checks])
            exit(0)
        } catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
    RunLoop.main.run()
}

if args.count == 2,args[1] == "--naming-model-tests" {
 var checks: [String] = []
 func check(_ yes: Bool,_ title: String) throws { guard yes else {throw ReaderFailure(title)}; checks.append(title) }
 func e(_ field: String,_ value: String,_ source: String,_ inferred: Bool = false,_ page: Int? = 1) -> NamingEvidence { NamingEvidence(field:field,value:value,source:source,page:page,inferred:inferred) }
 let suite = "UVZNamingTests."+UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
 defer { defaults.removePersistentDomain(forName:suite) }
 do {
  try check(ContentsOCRText.prepare("玛丽·比尔德 ◦ ○. . • （十二）\n绪论 · 19\n目录●●●\t23")=="玛丽·比尔德\t12\n绪论\t19\n目录\t23","混合圆点、圆括号及分离页码，保留人名间隔号")
  try check(ContentsRegionRecognizer.confirmedTitle("历史研究","历史的研究")=="历史的研究" && ContentsRegionRecognizer.confirmedTitle("历史研究","歷史的研究")==nil,"仅在复核读到的字且余字完全一致时补回")
  let auto=CatalogSource.automatic
  try check(auto.resolve(["出版地":"北京"]) == .nlc && auto.resolve(["ISBN":"9787539135601","SS号":"12345678"]) == .zhejiang,"大陆按读秀线索区分国图和浙图")
  try check(auto.resolve(["出版地":"臺北市"]) == .taiwan && auto.resolve(["ISBN":"9789573342229"]) == .taiwan,"台湾出版地与 ISBN 组")
  try check(auto.resolve(["出版地":"Hong Kong, China"]) == .hkall && auto.resolve(["出版社":"香港中文大學出版社"]) == .hkall,"香港中英文地名与出版机构")
  try check(auto.resolve(["ISBN":"4-10-101001-3"]) == .ndl && auto.resolve(["出版社":"東京大学出版会"]) == .ndl,"日本十位 ISBN 与出版社")
  try check(auto.resolve(["出版地":"New York","ISBN":"9780140328721"]) == .open && auto.resolve(["出版地":"Boston"]) == .loc,"美国按检索词选择来源")
  try check(auto.resolve(["ISBN":"9780140328721"]) == nil && auto.resolve(["出版地":"London","ISBN":"9787539135601"]) == nil,"英语注册组及未覆盖地区不自动查询")
  try check(auto.resolve(["出版地":"臺北","ISBN":"9787539135601"]) == nil && auto.resolve(["书名":"東京"]) == nil && auto.resolve(["SS号":"12345678"]) == nil,"地区冲突、题名地名和孤立编号不作为检索依据")
  try check(CatalogSource.direct.resolve([:]) == .direct && CatalogSource.carsi.duxiu && CatalogSource.kong.resolve(["出版地":"大阪"]) == .kong,"允许手动指定平台")
  let searchTerm="甲 + B&C#1"
  try check(CatalogSource.douban.queryURL(searchTerm).flatMap{URLComponents(url:$0,resolvingAgainstBaseURL:false)?.queryItems?.first?.value} == searchTerm,"检索词保留符号且不增加参数")
  try check(!CatalogSource.douban.allows(URL(string:"https://book.douban.com.invalid/")!) && !CatalogSource.hk.allows(URL(string:"http://webcat.hkpl.gov.hk/")!),"拒绝其他站点及非安全连接")
  let substitute=try CatalogSource.hk.hits(["书名":"甲","ISBN":"9780141387451"],term:"9780140328721")
  try check(substitute.additions(["书名":"甲","ISBN":"9780140328721"],locked:[])==nil && substitute.records.first?.warning.isEmpty == false,"替代版本仅供核对")
  let tw=try CatalogSource.taiwan.hits(["书名":"甲","ISBN":"9789573342229","原书定价":"NT$540","出版日期":"2025.1"],term:"9789573342229")
  let additions=tw.additions(["书名":"甲","ISBN":"9789573342229"],locked:[])
  try check(additions?["原书定价"]=="540" && additions?["币种"]=="TWD" && additions?["出版日期"]=="2025.01","台湾定价保留新台币及月份")
  try check(tw.additions(["书名":"甲","ISBN":"9789573342229"],locked:["原书定价"])?["币种"]==nil,"人工锁定定价后不单独补币种")
  let weak=try CatalogSource.ndl.hits(["书名":"甲","作者":"乙","出版社":"新潮社"],term:"甲")
  try check(weak.partial && weak.additions(["书名":"甲","作者":"乙","出版社":"新潮社"],locked:[])==nil,"普通网页按书名查询需人工核对")
  let dat=try CatalogRecord.parse("书名：甲：乙\r\nss号=12345678\nURL=https://book.duxiu.com/bookDetail.jsp?dxNumber=000006050222&other=value")
  try check(dat.first?.values==["书名":"甲：乙","SS号":"12345678","DX号":"000006050222"],"题录保留前导零和标题冒号，忽略会话地址")
  try check(CatalogRecord.local(["ss号":"12345678","dxNumber":"000012345678"])==["SS号":"12345678","DX号":"000012345678"],"内嵌编号别名")
  try check(CatalogRecord.filenameSS("测试_9787030606020")==nil && CatalogRecord.filenameSS("书_20201231")==nil,"ISBN 和日期不生成 SS 号")
  let table=try CatalogRecord.parse("书名\tISBN号\t作者\t出版社\t出版年\n乙\t9780306406157\t\t北京：甲社\t2020.4\n甲\t\t乙著\t\t")
  try check(table.count==2 && table[0].matches(["书名":"乙","ISBN":"0-306-40615-2"]) && table[0].values["出版地"]=="北京","表格空列与 ISBN 换算")
  try check(!table[0].matches(["书名":"乙 下册","ISBN":"9780306406157"]),"拒绝卷册不一致")
  let iid="cef61f"+String(repeating:"0",count:10)+"13e828"+String(repeating:"0",count:10)+"8bda3"+String(repeating:"0",count:11)+"14"+String(repeating:"0",count:62)
  let record=try CatalogPage.records(["state":"list","rows":[["fields":["书名":"《甲》"],"dx":["000006050222"],"iid":iid]]])[0]
  try check(record.values["SS号"]=="11857706" && !record.missing([:]).contains("SS号"),"代码本随包且推算号不默认采用")
  let mismatch=try CatalogPage.records(["state":"list","rows":[["fields":["书名":"《甲》"],"dx":["000006050222"],"iid":iid,"ambiguous":true]]])[0]
  try check(mismatch.values["SS号"]==nil && mismatch.values["DX号"]==nil && !mismatch.warning.isEmpty,"错配封面不采用编号")
  try check(CatalogRecord.local(["DX号":"","URL":"https://book.duxiu.com/bookDetail.jsp?dxNumber=000006050222"])["DX号"]=="000006050222","空白 DX 字段允许从同册链接补齐")
  let suspicious=try CatalogRecord.parse("书名=甲\nURL=https://book.duxiu.com.invalid/bookDetail.jsp?dxNumber=000006050222")
  try check(suspicious[0].values["DX号"]==nil,"不从不受支持的地址提取编号")
  let example="https://erm.zjlib.cn/goto/sample/n/jpgfs/book/base/12345678/test/preview.shtml?url=https%3A%2F%2Ferm.zjlib.cn%2Fgoto%2Fsample%2FbookDetail.jsp%3FdxNumber%3D000006050222"
  let fromReader=try CatalogRecord.parse(example)[0]
  try check(fromReader.values==["SS号":"12345678","DX号":"000006050222"] && !fromReader.inferredSS,"试读地址按路径和同站回链提取编号，不保留网址")
  let wrongHost=example.replacingOccurrences(of:"%2Ferm.zjlib.cn",with:"%2Ferm.zjlib.cn.invalid")
  try check(RecordIDs.readerPath(URL(string:wrongHost)!)==nil,"试读回链主机不符不采信")
  try check(RecordIDs.readerPath(URL(string:example+"&url=other")!)==nil,"多个回链不采用")
  let directTrial="https://img.duxiu.com/jpgfs/book/base/12345678/test/preview.shtml?url=https%3A%2F%2Fbook.duxiu.com%2FbookDetail.jsp%3Fdxid%3D000006050222"
  let pair=try RecordIDs.verifiedTrial(directTrial,expectedSS:"",expectedDX:"000006050222")
  try check(pair.ss=="12345678" && pair.dx=="000006050222","以正规图片试读路径和同册回链核实双号")
  try check((try? RecordIDs.verifiedTrial(example,expectedSS:"",expectedDX:"000006050221"))==nil,"试读回链不同 DX 停止")
  try check((try? RecordIDs.verifiedTrial(example,expectedSS:"99999999",expectedDX:""))==nil,"试读路径不同 SS 停止")
  try check((try? RecordIDs.verifiedTrial(example+"&ssid=11111111",expectedSS:"",expectedDX:""))==nil,"外层 SS 与路径冲突")
  try check((try? RecordIDs.verifiedTrial(example+"&dxid=000006050221",expectedSS:"",expectedDX:""))==nil,"外层 DX 与回链冲突")
  try check((try? RecordIDs.verifiedTrial(example+"%26ssid%3D11111111",expectedSS:"",expectedDX:""))==nil,"内层编号与试读冲突")
  try check((try? RecordIDs.verifiedTrial(example+"%26dxid%3D000006050222",expectedSS:"",expectedDX:""))==nil,"内层 DX 重复拒绝")
  try check((try? RecordIDs.verifiedTrial(example+"\\n"+example,expectedSS:"",expectedDX:""))==nil,"剪贴板多链接不采用")
  try check((try? RecordIDs.verifiedTrial(directTrial.replacingOccurrences(of:"book.duxiu.com",with:"book.duxiu.com.example.org"),expectedSS:"",expectedDX:""))==nil,"非指定回链主机拒绝")
  let wrongID=try CatalogRecord.parse("书名=甲\nDX号=000006050333\n"+example)[0]
  try check(wrongID.values["SS号"]==nil && !wrongID.warning.isEmpty,"同册编号冲突不补齐")
  let baseline=["书名":"示例集第4辑","ISBN":"0306406152"]
  let sample=CatalogRecord(values:["书名":"示例集 第四辑","ISBN":"9780306406157","作者":"甲著","出版社":"乙社","出版日期":"2022.04"])
  let hits=CatalogHits(records:[sample])
  try check(CatalogHits.terms(baseline)==["9780306406157","示例集第4辑"] && CatalogHits.terms(["SS号":"12345678","DX号":"000006050222"]).isEmpty,"只用 ISBN 和书名检索")
  try check(hits.additions(baseline,locked:["作者"])==["出版社":"乙社","出版日期":"2022.04"],"卷次数字正规化且不覆盖手工清空的字段")
  try check(hits.uniqueIndex(for:["书名":"示例集第三辑","ISBN":"0306406152"])==nil,"相同 ISBN 不混用不同辑次")
  try check(CatalogHits(records:[sample,sample]).uniqueIndex(for:baseline)==nil && CatalogHits(records:[sample],partial:true).uniqueIndex(for:baseline)==nil,"重复题录和未读全的检索结果需要人工核对")
  try check(hits.uniqueIndex(for:["书名":"示例集第四辑"])==nil && hits.uniqueIndex(for:["书名":"示例集第四辑","作者":"甲著","出版日期":"2022.04"])==0,"仅同名不补齐，作者和年月相符可补齐")
  var enriched=record
  enriched.mergeDetail(CatalogRecord(values:["书名":"甲","SS号":"11857706","DX号":"000006050222","出版社":"甲社"]))
  try check(!enriched.inferredSS && enriched.values["出版社"]=="甲社" && enriched.missing([:]).contains("SS号"),"同册详情直读编号可确认封面推算值")
  enriched.mergeDetail(CatalogRecord(values:["书名":"甲","DX号":"000006050333","页数":"350"]))
  try check(enriched.values["页数"]==nil && !enriched.warning.isEmpty,"拒绝其他详情页字段")
  let item=BatchNamingItem(URL(fileURLWithPath:"sample.pdf"))
  item.proposal=BatchNaming.merge(original:["书名":"乙","ISBN":"0306406152"],evidence:[])
  let matches=CatalogRecord.matchesForList(table.reversed(),items:[item])
  try check(matches.count==1 && matches.first?.1["出版社"]=="甲社" && matches.first?.1["ISBN"]==nil,"按等价 ISBN 和题名匹配倒序题录，只补空缺")
  try check(CatalogRecord.matchesForList(table+table,items:[item]).isEmpty,"一号多条不批量自动采用")
  item.manuallyEdited.insert("出版社")
  try check(CatalogRecord.matchesForList(table,items:[item]).first?.1["出版社"]==nil,"保留手工清空的值")
  item.reviewed=true
  try check(CatalogRecord.matchesForList(table,items:[item]).isEmpty,"已核对草稿不参与自动匹配")
  let duplicate=try CatalogRecord.parse("书名=甲\nDX号=000000100000\nURL=https://book.duxiu.com/bookDetail.jsp?dxNumber=000000200000")[0]
  try check(!duplicate.warning.isEmpty && duplicate.values["DX号"]==nil,"链接与题录冲突时不填入编号")
  let automatic = NamingPreferences.automatic
  try check(NamingPreferences.pattern(automatic,metadata:["丛书名":"丛书"],defaults:defaults)==FilenameTemplate.presets[1],"有丛书名自动选择含丛书格式")
  try check(NamingPreferences.pattern(automatic,metadata:["丛书名":"  "],defaults:defaults)==FilenameTemplate.presets[0],"空丛书名自动选择无丛书格式")
  let namingPattern = "{书名}_{出版日期}（{数字版次}）"
  try check(try FilenameTemplate.render(namingPattern, metadata:["书名":"样书","出版日期":"2021.08","数字版次":"第1版"]) == "样书_2021.08",
            "自定义格式的数字版次占位符省略第1版及空括号")
  try check(try FilenameTemplate.render(namingPattern, metadata:["书名":"样书","出版日期":"2021.08","数字版次":"第2版"]) == "样书_2021.08（第2版）",
            "自定义格式的数字版次占位符可写入第2版")
  let a = try NamingPreferences.save(name:"按书名",pattern:"{书名}_{SS号}",defaults:defaults)
  let b = try NamingPreferences.save(name:"按作者",pattern:"{作者}·{书名}",defaults:defaults)
  try check(NamingPreferences.library(defaults).count == 2 && NamingPreferences.library(UserDefaults(suiteName:suite)!) == NamingPreferences.library(defaults),"多条格式持久保存，重新读取不丢失")
  _ = try NamingPreferences.save(id:a,name:"书名及日期",pattern:"{书名}_{出版日期}",defaults:defaults)
  try check(NamingPreferences.library(defaults).count == 2 && NamingPreferences.library(defaults).first!.name == "书名及日期","更新原格式保留ID及条数")
  do { _ = try NamingPreferences.save(name:"按作者",pattern:"{书名}",defaults:defaults); throw ReaderFailure("accepted duplicate") } catch let err as ReaderFailure where err.message != "accepted duplicate" { checks.append("重名自定义格式拒绝") }
  do { _ = try NamingPreferences.save(name:"无效",pattern:"{不存在}",defaults:defaults); throw ReaderFailure("accepted token") } catch let err as ReaderFailure where err.message != "accepted token" { checks.append("无效占位符在保存前拒绝") }
  defaults.set(b,forKey:"settings.namingStyle"); NamingPreferences.delete(b,defaults:defaults)
  try check(NamingPreferences.library(defaults).count == 1 && NamingPreferences.preferred(defaults)==automatic,"删除当前格式后回退自动命名")
  let evidence = [e("书名","研究丛书  实际书名","BookInfo.dat"),e("书名","实际书名","CIP著录"),e("书名","实际书名","出版信息"),e("作者","张三著；李四总主编","BookInfo.dat"),e("作者","张三著","CIP著录"),e("作者","张三","出版信息"),e("书名","广告语","封面",true)]
  let original = ["书名":"研究丛书  实际书名","作者":"张三著；李四总主编","自定义":"保留"]
  let d = MetadataResolver.select(original:original,evidence:evidence)
  try check(d.values["书名"] == "实际书名" && d.values["作者"] == "张三著" && d.values["自定义"] == "保留","CIP与出版信息印证后替换原值，分清丛书与总主编，保留未知字段")
  try check(!d.uncertain.contains("书名"),"不把低质量封面推测当作可靠反证")
  let locked = MetadataResolver.select(original:original,evidence:evidence,locked:["作者"])
  try check(locked.values["作者"] == original["作者"] && locked.values["书名"] == "实际书名","手工修改字段保护，不阻止其他字段自动比较")
  let ambiguous = MetadataResolver.select(original:["书名":"原书"],evidence:[e("书名","原书","BookInfo.dat"),e("书名","另一书","CIP著录")])
  try check(ambiguous.values["书名"] == "原书" && ambiguous.uncertain.contains("书名"),"单一冲突来源保留原值并提示核对")
  let repeated = MetadataResolver.select(original:["书名":"原书"],evidence:[e("书名","原书","BookInfo.dat")]+Array(repeating:e("书名","另一书","CIP著录"),count:10))
  try check(repeated.values["书名"] == "原书","重复识别的同一来源不增加票数")
  let date = MetadataResolver.select(original:["出版日期":"2020"],evidence:[e("出版日期","2020","BookInfo.dat"),e("出版日期","2020.08","出版信息")])
  try check(date.values["出版日期"] == "2020.08","同年明确月份自动补全")
  let bad = MetadataResolver.select(original:["ISBN":"9780306406158"],evidence:[e("ISBN","9780306406157","CIP著录")])
  try check(bad.values["ISBN"] == "9780306406157","无效ISBN原值可由校验通过的著录替换")
  let noise = MetadataResolver.select(original:["作者":"张三"],evidence:[e("作者","责任编辑 李四","出版信息"),e("作者","王五","封面",true)])
  try check(noise.values["作者"] == "张三","编辑人员和低质量推测不覆盖原作者")
  let noInfo = MetadataResolver.select(original:[:],evidence:[e("书名","推测书名","封面",true)])
  try check(noInfo.values["书名"] == "推测书名" && noInfo.uncertain.contains("书名"),"仅有版面推测时给出草稿并提示核对")
  let publisher = MetadataResolver.select(original:["出版社":"示例出版社"],evidence:[e("出版社","示例出版社","CIP著录"),e("出版社","另一出版社","出版信息")])
  try check(publisher.uncertain.contains("出版社"),"多个明确出版项不一致时保持冲突提示")
  try emit(["passed":checks.count,"checks":checks]); exit(0)
 } catch { fputs("NAMING_MODEL_FAILED \(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count == 2, args[1] == "--region-model-tests" {
    var checks: [String] = []
    func check(_ value: Bool,_ title: String) throws { guard value else { throw ReaderFailure(title) }; checks.append(title) }
    do {
        try check(TitleReading.consensus("古代文献",["古代的文献","古代的文献"])=="古代的文献","复读一致才按位置补缺字")
        try check(TitleReading.consensus("第八章",["第九章","第七章"])=="第八章" && TitleReading.consensus("文的研究",["文研究","文研究"])=="文的研究","复读有冲突时保留原字，保护已有的字")
        try check(TitleReading.consensus("文字其源",["文字起源","文字起源"])=="文字起源" && TitleReading.consensus("文字12",["文字13","文字13"])=="文字12","多数复读修正标题，不改页码")
        try check(TitleReading.consensus("古書中「引文」",["古書中的「引文」","古書中的「引文」"])=="古書中的「引文」","引号旁的缺字需要复读印证")
        func tens(_ starts:[Int])->Int? {
            TextRecognition.tensBars(starts.map{$0..<($0+4)},width:64,ink:Array(repeating:48,count:100))
        }
        try check(tens([0,22,52])==2 && tens([0,29,52])==nil && tens([0,12,25,54])==3,"压缩竖排页码区分一二、二一和三一")
        let image = CGRect(x: 50,y: 30,width: 800,height: 1000)
        let rect = RegionGeometry.normalized(CGPoint(x: 250,y: 430),CGPoint(x: 650,y: 830),in: image)
        try check(rect == CGRect(x: 0.25,y: 0.4,width: 0.5,height: 0.4),"视图框选换算为从页面左上角开始的归一化坐标")
        try check(RegionGeometry.normalized(CGPoint(x: 650,y: 830),CGPoint(x: 250,y: 430),in: image)==rect,"反方向拖动得到相同识别范围")
        try check(RegionGeometry.normalized(CGPoint(x: 40,y: 10),CGPoint(x: 950,y: 1200),in: image)==CGRect(x: 0,y: 0,width: 1,height: 1),"超出图像的拖动裁在图像边界")
        try check(try RegionGeometry.pixels(rect!,width: 1600,height: 2000)==CGRect(x: 400,y: 800,width: 800,height: 800),"缩放视图范围映射到原图像素，不识别区域外内容")
        do { _ = try RegionGeometry.pixels(CGRect(x: 0,y: 0,width: 0.001,height: 0.001),width: 100,height: 100); throw ReaderFailure("tiny accepted") } catch let error as ReaderFailure where error.message != "tiny accepted" { checks.append("极小或无效范围拒绝识别") }
        try check(ContentsOCRText.prepare("第一章……12\n第二章 . . . 25\n第三章   36\n第四章 /74")=="第一章\t12\n第二章\t25\n第三章\t36\n第四章\t74","目录点线及空格页码分离，不推测目录层级")
        try check(ContentsOCRText.prepare("\t子项\t@15\n分组标题")=="\t子项\t@15\n分组标题","已有TAB、无跳转分组与物理页定位保持")
        let scannedContents = "第一節（修訂）……（三十五）\n（六六） 卷首\n八十三　第二節\n\t校記 ── (２０３)\n一、 保留序號"
        let organizedContents = "第一節（修訂）\t35\n卷首\t66\n第二節\t83\n\t校記\t２０３\n一、 保留序號"
        try check(ContentsOCRText.prepare(scannedContents) == organizedContents.replacingOccurrences(of: "２０３", with: "203"),
                  "目录点线、页码括号、前置页码和全角数字整理后保留标题与层级")
        try check(ContentsOCRText.prepare("目錄 …… 二百零三\n（廿八）條例\n補遺（附註）") == "目錄\t203\n條例\t28\n補遺（附註）",
                  "转换中文位值与旧式合数，保留标题自身的括注")
        try check(ContentsOCRText.prepare("（一）研究方法\\19\n2022 年会议……7\n黄精｜五")=="（一）研究方法\t19\n2022 年会议\t7\n黄精\t5","保留分项与年份，识别反斜杠、竖线页码")
        try check(ContentsRegionRecognizer.verifyHeadings("历史 变化\t12",["历史的变化"])=="历史 的变化\t12" && ContentsRegionRecognizer.verifyHeadings("历史变化\t1",["历史的变化","历史变化"])=="历史变化\t1","原目录仅佐证缺字，保留页码及冲突项")
        try check(PageInspection.folio("（第一百零三頁）")==103 && PageInspection.folio("二〇七")==207,"中文页码与数字串")
        try check(PageInspection.folio("004 书眉")==4 && PageInspection.folio("2025")==nil,"书眉页码与年份")
        try check(PageInspection.implied([10,nil,12],1)==11 && PageInspection.implied([10,nil,11],1)==nil,"仅在前后页码一致时推算")
        let side=PageInspection.EvidenceLine(text:"３７",box:CGRect(x:0.01,y:0.50,width:0.04,height:0.06),confidence:0.98)
        try check(PageInspection.printedNumber([side])==37,"侧边页码")
        try check(!PageInspection.discontinuities([108,109,10,111,112]).contains{$0.text.contains("疑似缺")}, "排除孤立误读造成的长段缺页")
        let old = "已有目录\t1\n结尾目录\t2"
        let (value,range) = ContentsOCRText.inserting("识别目录\t3",into: old,at: 0)
        try check((old as NSString).replacingCharacters(in: range,with: value)=="识别目录\t3\n"+old,"识别结果插在光标所在行前，不覆盖选区或旧目录")
        let (tail,end) = ContentsOCRText.inserting("识别目录\t3",into: old,at: (old as NSString).length)
        try check((old as NSString).replacingCharacters(in: end,with: tail)==old+"\n识别目录\t3","识别结果追加到末尾时保留原目录且正确分行")
        let (middle,location) = ContentsOCRText.inserting("新项\t3",into: old,at: 2)
        try check((old as NSString).replacingCharacters(in: location,with: middle)=="已有目录\t1\n新项\t3\n结尾目录\t2","光标在行内时插在该行之后，不切断已有标题")
        let fragments = [ContentsRegionRecognizer.Line(text: "12",box: CGRect(x: 0.9,y: 0.8,width: 0.04,height: 0.03)),.init(text: "第一章",box: CGRect(x: 0.05,y: 0.8,width: 0.4,height: 0.04)),.init(text: "25",box: CGRect(x: 0.9,y: 0.6,width: 0.04,height: 0.03)),.init(text: "第二章",box: CGRect(x: 0.05,y: 0.6,width: 0.4,height: 0.04))]
        try check(ContentsRegionRecognizer.assemble(fragments)=="第一章\t12\n第二章\t25","同一行单独识别的右侧页码与标题拼接，不混合相邻行")
        try emit(["passed": checks.count,"checks": checks]); exit(0)
    } catch { fputs("REGION_MODEL_FAILED \(error.localizedDescription)\n",stderr); exit(1) }
}
if args.count == 2, args[1] == "--editing-model-tests" {
    var checks: [String] = []
    func check(_ condition: Bool, _ text: String) throws { guard condition else { throw ReaderFailure(text) }; checks.append(text) }
    do {
        try check(BookMetadata.date("2026年3月") == "2026.03" && BookMetadata.date("2026-12") == "2026.12" && BookMetadata.date("2026.03.01") == "2026.03", "出版年月规范化，丢弃日而非月份")
        try check(BookMetadata.date("2026") == "2026" && BookMetadata.date("2026.13") == "2026.13", "只有年份不猜月份，非法月份不自动修正")
        let values = ["书名": "示例书", "作者": "甲", "出版社": "出版社", "出版日期": "2026.03", "SS号": "12345678", "丛书名": "研究丛书"]
        try check(try FilenameTemplate.render(FilenameTemplate.presets[0], metadata: values) == "示例书_甲_出版社_2026.03_12345678", "常用命名格式保留出版月份")
        try check(try FilenameTemplate.render("【{丛书名}】{书名}（{年份}）_{ISBN}_{SS号}", metadata: values) == "【研究丛书】示例书（2026）_12345678", "自定义字段顺序、固定文字、兼容年份和空字段处理")
        try check(try FilenameTemplate.render("【{丛书名}】{书名}_{SS号}", metadata: ["书名": "含/斜:线"]) == "含－斜－线", "缺失丛书省略空括号、字段非法字符清理")
        for format in ["{未知}", "{书名", "../{书名}"] {
            do { _ = try FilenameTemplate.render(format, metadata: values); throw ReaderFailure("错误模板被接受") } catch let e as ReaderFailure where e.message != "错误模板被接受" { checks.append("非法命名格式拒绝：" + format) }
        }
        let text = "图书在版编目(CIP)数据\n示例书 / 张三著. — 北京 : 示例出版社, 2026.3\n(学术研究丛书)\nISBN 978-0-306-40615-7\n2026年3月第1版\n268页\nSS号: 12345678\nDXID: 000123456789\n内容提要: 这是一段摘要"
        let extracted = CopyrightMetadata.extract(text)
        try check(extracted["书名"] == "示例书" && extracted["作者"] == "张三著", "版权页CIP书名与作者提取")
        try check(extracted["出版日期"] == "2026.03" && extracted["出版社"] == "示例出版社" && extracted["丛书名"] == "学术研究丛书", "版权页出版年月、出版社和丛书提取")
        try check(extracted["页数"] == "268" && extracted["SS号"] == "12345678" && extracted["DX号"] == "000123456789" && extracted["摘要"] == "这是一段摘要", "版权页页数、编号和摘要提取")
        try check(CopyrightMetadata.validISBN("9780306406157") && !CopyrightMetadata.validISBN("9780306406158") && CopyrightMetadata.validISBN("0306406152"), "ISBN十位和十三位校验，拒绝误识别校验码")
        let filled = BookMetadata.filling(["书名": "已有标题", "作者": " ", "自定义": "保留"], with: extracted)
        try check(filled["书名"] == "已有标题" && filled["作者"] == "张三著" && filled["自定义"] == "保留", "识别只补空缺，不覆盖已有元数据和自定义字段")
        func chapter(_ title: String, _ level: Int) -> BookEditDraft.Chapter { .init(title: title, page: 1, level: level) }
        let tree = [chapter("A", 0), chapter("A1", 1), chapter("B", 0), chapter("B1", 1), chapter("C", 0), chapter("D", 0)]
        let lowered = try ContentsOperations.apply(.indent, chapters: tree, selected: IndexSet([2, 4]))
        try check(lowered.chapters.map(\.level) == [0,1,1,2,1,0] && lowered.selection == IndexSet([2,4]), "多选降级保留各自子树及选区")
        let raised = try ContentsOperations.apply(.outdent, chapters: lowered.chapters, selected: lowered.selection)
        try check(raised.chapters.map(\.title) == tree.map(\.title) && raised.chapters.map(\.level) == tree.map(\.level), "多选升级保留其他兄弟的父级且顺序稳定")
        let both = try ContentsOperations.apply(.indent, chapters: tree, selected: IndexSet([2,3]))
        try check(both.chapters.map(\.level) == [0,1,1,2,0,0], "父子同时选择时只移动一次")
        let moved = try ContentsOperations.apply(.up, chapters: tree, selected: IndexSet([2,4]))
        try check(moved.chapters.map(\.title) == ["B","B1","C","A","A1","D"], "连续多项上移时子树完整并保持选中顺序")
        let back = try ContentsOperations.apply(.down, chapters: moved.chapters, selected: moved.selection)
        try check(back.chapters.map(\.title) == tree.map(\.title), "多项下移恢复原顺序")
        let deleted = try ContentsOperations.apply(.delete, chapters: tree, selected: IndexSet([0,1,4]))
        try check(deleted.chapters.map(\.title) == ["B","B1","D"], "删除多项及后代，重叠选择不重复删除")
        do { _ = try ContentsOperations.apply(.indent, chapters: tree, selected: IndexSet([0,2])); throw ReaderFailure("首项降级被接受") } catch let error as ReaderFailure where error.message != "首项降级被接受" { checks.append("包含同级首项的无效批量调整整批拒绝") }
        let suite = "UVZReaderLab.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        try check(!settings.backups && settings.restoreSession && settings.rememberPosition && settings.metadataOCR, "设置初始值：备份关闭，恢复和版权页补齐开启")
        settings.set(true, "backups"); settings.set(3, "displayMode"); settings.set(true, "rightToLeft"); settings.set(false, "coverAlone")
        try check(settings.backups && settings.readingState.doublePages && settings.readingState.continuous && settings.readingState.rightToLeft && !settings.readingState.coverAlone, "设置持久化并驱动新书阅读默认值")
        try emit(["passed": checks.count, "checks": checks]); exit(0)
    } catch { fputs("EDITING_MODEL_FAILED \(error.localizedDescription)\n", stderr); exit(1) }
}
if args.count == 2, args[1] == "--model-tests" {
    func check(_ condition: @autoclosure () -> Bool, _ description: String) {
        if !condition() { fputs("MODEL_TEST_FAILED \(description)\n", stderr); exit(1) }
    }
    var options = ReadingState(); options.fit = 1; options.page = 0; options.doublePages = true; options.coverAlone = false
    let sizes = Array(repeating: CGSize(width: 1000, height: 1500), count: 12), viewport = CGSize(width: 800, height: 600)
    let spread = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(spread.frames.count == 2 && spread.frames[0]!.minX < spread.frames[1]!.minX, "双页并排")
    options.fit = 0
    let fitted = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(fitted.size.width <= viewport.width + 0.001, "双页适宽不产生额外横向滚动")
    options.fit = 1
    options.rightToLeft = true
    let rtl = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(rtl.frames[0]!.minX > rtl.frames[1]!.minX, "右至左页序")
    options.continuous = true; options.doublePages = false; options.fit = 0
    let continuous = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(continuous.frames.count == 12 && continuous.frames[0]!.maxY < continuous.frames[1]!.minY, "连续模式页面不重叠")
    let y = continuous.frames[5]!.minY + continuous.frames[5]!.height * 0.4
    check(continuous.page(at: y) == 5 && abs(continuous.fraction(page: 5, y: y) - 0.4) < 0.001, "连续页定位与页内进度")
    let saved = try! JSONEncoder().encode(options)
    let restored = try! JSONDecoder().decode(ReadingState.self, from: saved)
    check(restored.continuous && restored.rightToLeft && restored.page == 0, "阅读选项恢复")
    let legacy = try! JSONDecoder().decode(ReadingState.self, from: Data("{\"page\":14,\"rotation\":1,\"crop\":0.05,\"bookmarks\":[4]}".utf8))
    check(legacy.page == 14 && legacy.rotation == 1 && !legacy.continuous, "旧版状态迁移，不沿用收藏式书签")
    let context = CGContext(data: nil, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 400,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
    let white = context.makeImage()!
    let rotated = try! PageImageFactory.prepare(white, rotation: 1, crop: 0, invert: false)
    check(rotated.width == 200 && rotated.height == 100, "旋转后的像素尺寸")
    let cropped = try! PageImageFactory.prepare(white, rotation: 1, crop: 0.1, invert: false)
    check(cropped.width == 160 && cropped.height == 80, "裁边和旋转组合")
    let inverted = try! PageImageFactory.prepare(white, rotation: 0, crop: 0, invert: true)
    context.draw(inverted, in: CGRect(x: 0, y: 0, width: 100, height: 200))
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    check(Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2]) <= 3, "白色页面反色成为黑色")
    options = ReadingState(); options.doublePages = true; options.coverAlone = true; options.fit = 0
    var covered = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(Set(covered.frames.keys) == [0], "封面独立单页")
    check(ReadingLayout.destination(from: 0, direction: 1, count: 12, state: options) == 1, "封面前进一页进入首组")
    check(ReadingLayout.destination(from: 1, direction: -1, count: 12, state: options) == 0, "首组返回封面")
    options.page = 2
    covered = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(Set(covered.frames.keys) == [1, 2], "任意跳转仍保持稳定配对")
    check(ReadingLayout.destination(from: 2, direction: 1, count: 12, state: options) == 3, "组内页前进不跳漏")
    options.rightToLeft = true
    covered = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(covered.frames[1]!.minX > covered.frames[2]!.minX, "封面选项与右至左配套")
    options.continuous = true
    covered = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(covered.frames.count == 12 && covered.frames[1]!.minY == covered.frames[2]!.minY && covered.frames[0]!.maxY < covered.frames[1]!.minY, "双页连续保持封面单页")
    check(covered.page(at: covered.frames[1]!.minY) == 1, "双页连续以逻辑首项定位")
    check(covered.size.width <= viewport.width + 0.001, "双页连续适宽")
    options.page = 11; options.continuous = false
    covered = ReadingLayout.make(sizes: sizes, viewport: viewport, state: options)
    check(Set(covered.frames.keys) == [11] && ReadingLayout.destination(from: 11, direction: 1, count: 12, state: options) == 11, "末页单页且不越界")
    let migrated = try! JSONDecoder().decode(ReadingState.self, from: Data("{\"page\":1}".utf8))
    check(migrated.coverAlone && migrated.wheelTurnsPages, "旧状态迁移到首页单独与滚轮设置")
    let current = try! JSONDecoder().decode(ReadingState.self, from: JSONEncoder().encode(options))
    check(current.coverAlone && current.doublePages && current.rightToLeft, "配套选项保存恢复")
    options.coverAlone = false; options.page = 11
    check(ReadingLayout.destination(from: 11, direction: 1, count: 12, state: options) == 11, "配对末页继续前进不回跳")
    check(ReadingLayout.spread(containing: 11, count: 12, state: options) == [10, 11], "关闭首页独立时偶数组稳定")
    try! emit(["passed": 24]); exit(0)
}
if args.count >= 3, args[1] == "--inspect" || args[1] == "--verify" || args[1] == "--sample-verify" {
    do {
        let book = try BookArchive(url: URL(fileURLWithPath: args[2]))
        var report: [String: Any] = ["title": book.title, "metadata": book.metadata, "filenameSuggestion": FilenameDraft(book: book).name(style: 0),
            "pageCount": book.pages.count, "hasElectronicContents": book.hasElectronicContents,
            "chapters": book.chapters.map { ["title": $0.title, "page": $0.pageIndex + 1, "level": $0.level] },
            "contentsNotice": book.contentsNotice as Any? ?? NSNull(),
            "unresolvedTargets": book.chapters.map { $0.unresolvedDAT?.token as Any? ?? NSNull() },
            "fallbackNavigation": navigationNodes(for: book, includePages: false).map(\.title),
            "pages": book.pages.enumerated().map { ["index": $0.offset + 1, "file": $0.element.name, "group": $0.element.key.group, "number": $0.element.number] }]
        if args[1] == "--verify" || args[1] == "--sample-verify" {
            let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            var passed = 0, failures: [[String: Any]] = []
            let indices: [Int]
            if args[1] == "--sample-verify" {
                indices = Array(Set((0..<min(12, book.pages.count)).map { $0 * (book.pages.count - 1) / max(1, min(12, book.pages.count) - 1) })).sorted()
            } else { indices = Array(book.pages.indices) }
            report["checkedIndices"] = indices.map { $0 + 1 }
            for i in indices {
                autoreleasepool {
                    do {
                        let image = try book.pageImage(at: i)
                        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
                        passed += 1
                    } catch { failures.append(["index": i + 1, "file": book.pages[i].name, "error": error.localizedDescription]) }
                }
            }
            report["renderedPages"] = passed
            report["failures"] = failures
            try emit(report)
            exit(failures.isEmpty ? 0 : 1)
        }
        try emit(report)
        exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}

let app = NSApplication.shared
if args.count==4,args[1]=="--workflow-ui-test" {
    let test=WorkflowUITest(folder:URL(fileURLWithPath:args[2]),output:URL(fileURLWithPath:args[3]));app.delegate=test;app.setActivationPolicy(.accessory);app.run();exit(0)
}
let delegate = AppDelegate()
if args.count >= 4, args[1] == "--smoke-test" || args[1] == "--editor-ui-test" || args[1] == "--metadata-ui-test" || args[1] == "--region-ui-test" || args[1] == "--paging-ui-test" || args[1] == "--repair-ui-test" {
    delegate.repairTest = args[1] == "--repair-ui-test"
    delegate.pagingTest = args[1] == "--paging-ui-test"
    delegate.editorTest = args[1] == "--editor-ui-test"
    delegate.metadataTest = args[1] == "--metadata-ui-test"
    delegate.regionTest = args[1] == "--region-ui-test"
    delegate.initialURL = URL(fileURLWithPath: args[2])
    delegate.smokeOutput = URL(fileURLWithPath: args[3])
} else if args.count == 4,args[1] == "--conversion-ui-test" {
    delegate.conversionTest=true;delegate.batchFolderURL=URL(fileURLWithPath:args[2]);delegate.smokeOutput=URL(fileURLWithPath:args[3])
} else if args.count == 4,args[1] == "--policy-ui-test" {
    delegate.policyTest = true; delegate.batchFolderURL = URL(fileURLWithPath:args[2]); delegate.smokeOutput = URL(fileURLWithPath:args[3])
} else if args.count == 4,args[1] == "--batch-ui-test" {
    delegate.batchTest = true; delegate.batchFolderURL = URL(fileURLWithPath:args[2]); delegate.smokeOutput = URL(fileURLWithPath:args[3])
} else if args.count == 3,args[1] == "--identity-ui-test" {
    delegate.identityTest = true; delegate.smokeOutput = URL(fileURLWithPath:args[2])
} else if args.count >= 2, !args[1].hasPrefix("-") {
    delegate.initialURL = URL(fileURLWithPath: args[1])
}
app.setActivationPolicy(delegate.smokeOutput == nil || delegate.identityTest ? .regular : .accessory)
AppIdentity.installIcon()
app.delegate = delegate
app.run()

import AppKit
import WebKit

final class FeatureUITest:NSObject,NSApplicationDelegate {
    let input:URL,output:URL,epubMode:Bool
    let adjustmentMode: Bool
    var batch: BatchNamingWindow?
    var original: Data?
    var reader:ReaderController?,epub:EPUBReader?,source:NamingSourceWindow?
    var stage=0,checks:[String]=[],deadline=Date().addingTimeInterval(90),waiting=false
    init(input:URL,output:URL,epub:Bool,adjustment:Bool = false) {self.input=input;self.output=output;epubMode=epub;adjustmentMode=adjustment}
    func applicationDidFinishLaunching(_ notification:Notification) {
        if epubMode {epub=EPUBReader(url:input);epub?.smokeMode=true}
        else if adjustmentMode {
            let batch = BatchNamingWindow()
            self.batch = batch
            batch.useOCR.state = .off
            batch.show()
            batch.loadFolder(input)
        } else {let reader=ReaderController();reader.smokeMode=true;self.reader=reader;reader.window.makeKeyAndOrderFront(nil);reader.open(input.appendingPathComponent("first.uvz"))}
        tick()
    }
    func check(_ condition:Bool,_ text:String) throws {
        guard condition else{throw ReaderFailure(text)}
        checks.append(text)
    }
    func finish() throws {
        let result:[String:Any]=["passed":checks.count,"checks":checks]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output)
        print("FEATURE_UI_OK");exit(0)
    }
    func fail(_ error:Error)->Never {fputs("FEATURE_UI_FAILED \(error.localizedDescription) stage=\(stage)\n",stderr);exit(1)}
    func tick() {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [self] in
            do {
                guard Date()<deadline else{throw ReaderFailure("界面验证超时。")}
                if adjustmentMode {try testAdjustment()} else if epubMode {try testEPUB()} else {try testReader()}
                tick()
            } catch {fail(error)}
        }
    }
    func testEPUB() throws {
        guard let epub,let web=epub.web,!web.isLoading,web.url != nil,!waiting else{return}
        waiting=true
        web.evaluateJavaScript("document.body.innerText") { [self] value,error in
            waiting=false
            do {
                if let error {throw error}
                let text=value as? String ?? ""
                if stage==0 {
                    try check(text.contains("第一章内容"),"EPUB正文实际渲染")
                    try check(epub.book?.chapters.count==2,"EPUB目录可用")
                    epub.nextChapter();stage=1
                } else {
                    try check(text.contains("第二章内容"),"EPUB下一节实际加载新内容")
                    epub.closeBook()
                    try check(epub.book==nil && epub.window.isVisible,"EPUB关闭书籍后保留窗口")
                    try finish()
                }
            } catch {fail(error)}
        }
    }
    func testAdjustment() throws {
        guard let batch else { return }
        let pdf = input.appendingPathComponent("a.pdf").standardizedFileURL
        let outputBook = output.deletingPathExtension().appendingPathExtension("pdf")
        switch stage {
        case 0:
            guard batch.items.count == 2, !batch.isAnalysing, batch.bookPreview.canvas.hasPage else { return }
            try check(batch.bookPreview.url == pdf && batch.bookPreview.pageCount == 32, "固定预览打开完整 PDF")
            try check(batch.bookPreview.canvas.documentView is VectorPageView, "固定预览采用矢量页")
            batch.window.contentView?.layoutSubtreeIfNeeded()
            let viewport = batch.table.enclosingScrollView!.frame
            let host = batch.window.contentView!
            let listRect = batch.table.enclosingScrollView!.convert(batch.table.enclosingScrollView!.bounds, to: host)
            let previewRect = batch.bookPreview.convert(batch.bookPreview.bounds, to: host)
            try check(viewport.width > host.bounds.width * 0.88 && listRect.midY > previewRect.midY && previewRect.height > 300,
                      "书单横跨窗口上方，原页和图书信息在下方并列")
            let titleRect = batch.fields[1].convert(batch.fields[1].bounds, to: host)
            let nameRect = batch.finalName.convert(batch.finalName.bounds, to: host)
            try check(titleRect.minX >= previewRect.maxX && nameRect.maxY < titleRect.minY && nameRect.width > 200,
                      "批量原页与图书信息并列，命名栏位于图书信息下方")
            let edition = batch.fields[3], series = batch.fields[4]
            try check(edition.bounds.width > 140 && abs(edition.bounds.width - series.bounds.width) < 2,
                      "批量并排字段占满双列表单")
            try check(batch.items.allSatisfy { !$0.included }, "选书与自动分析均不勾选未操作的图书")
            let normalSize = batch.window.contentView!.bounds.size
            batch.window.setContentSize(NSSize(width: 1040, height: 650))
            batch.window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
            let narrowList = batch.table.enclosingScrollView!.frame.width
            let narrowPreview = batch.bookPreview.frame.width
            guard narrowList > narrowPreview && narrowPreview >= 340 else {
                throw ReaderFailure("窄窗口尺寸未通过，书单 \(narrowList)，预览 \(narrowPreview)")
            }
            try check(true, "窄窗口仍同时显示全宽书单与下方原页")
            func findExpandButton(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == "展开书单" { return button }
                return view.subviews.lazy.compactMap(findExpandButton).first
            }
            guard let expand = findExpandButton(host) else { throw ReaderFailure("缺少展开书单按钮") }
            expand.performClick(nil)
            for index in [0, 1, 0] {
                batch.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                batch.window.contentView?.layoutSubtreeIfNeeded()
                let title = batch.fields[1]
                try check(!title.isHiddenOrHasHiddenAncestor && title.visibleRect.height >= title.bounds.height - 1 &&
                          !title.stringValue.isEmpty && batch.vectorPDF.isHiddenOrHasHiddenAncestor == (index == 1),
                          "窄窗口展开书单并切换 PDF／UVZ 时，图书信息及格式选项正确显示（第 \(index + 1) 行）")
            }
            expand.performClick(nil)
            batch.window.setContentSize(normalSize)
            batch.window.contentView?.layoutSubtreeIfNeeded()
            batch.finalName.stringValue = "手工文件名"
            batch.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: batch.finalName))
            try check(batch.items[0].customName == "手工文件名" && !batch.items[0].reviewed && !batch.items[0].included,
                      "只编辑文件名时仍需核对书目")
            let field = batch.fields[1]
            field.stringValue = "人工核对书名"
            batch.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:field))
            try check(batch.items[0].reviewed && batch.items[0].included && !batch.items[1].included,
                      "改书目信息只自动勾选当前图书")

            try check(batch.items[0].stem == "手工文件名", "修改书目字段后保留手工文件名")
            try check(!batch.vectorPDF.isHidden && batch.vectorPDF.state == .off, "PDF精度不足时不自动加标记")
            batch.vectorPDF.state = .on
            batch.vectorChanged()
            try check(batch.items[0].stem == "手工文件名【印前矢量】", "勾选矢量PDF更新最终文件名并保留手工名称")
            batch.vectorPDF.state = .off
            batch.vectorChanged()
            try check(batch.items[0].stem == "手工文件名", "取消勾选移除末尾标记")

            let firstRow = batch.table.rect(ofRow: 0), secondRow = batch.table.rect(ofRow: 1)
            let start = batch.table.convert(NSPoint(x: 80, y: firstRow.midY), to: nil)
            let end = batch.table.convert(NSPoint(x: 135, y: secondRow.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: batch.window.windowNumber, context: nil, eventNumber: 1,
                                   clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(mouse(.leftMouseDragged, end), atStart: false)
            NSApp.postEvent(mouse(.leftMouseUp, end), atStart: false)
            batch.table.mouseDown(with: mouse(.leftMouseDown, start))
            try check(batch.items.allSatisfy(\.included) && !batch.items[1].reviewed,
                      "在文件名单元格内拖框可同时勾选多本并保留核对状态")
            batch.toggleAll()
            try check(batch.items.allSatisfy { !$0.included }, "表头可取消框选后的全部勾选")
            batch.bookPreview.pageField.stringValue = "16"
            _ = NSApplication.shared.sendAction(batch.bookPreview.pageField.action!, to: batch.bookPreview.pageField.target, from: batch.bookPreview.pageField)
            stage = 1
        case 1:
            guard batch.bookPreview.canvas.hasPage else { return }
            try check(batch.bookPreview.page == 15, "可跳到不在首尾候选范围内的正文页")
            try screenshot(batch.window, "batch-preview")
            batch.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            stage = 2
        case 2:
            guard batch.bookPreview.canvas.hasPage, batch.bookPreview.url?.lastPathComponent == "b.uvz" else { return }
            try check(batch.bookPreview.page == 0 && batch.bookPreview.pageCount == 6, "点击另一行时同一窗格实时换书")
            try check(batch.bookPreview.canvas.documentView is PageProofImageView, "UVZ 显示原始图像")
            batch.reviewed.state = .on
            batch.reviewChanged()
            try check(batch.items[1].included && !batch.items[0].included, "手动确认核对后自动勾选选中图书")
            batch.supplementBookmarks()
            stage = 7
        case 7:
            guard let query = batch.referenceWindow else { return }
            try check(query.mode == .bookmarks && query.bookmarkButton.title == "查询书签" && query.text.enclosingScrollView != nil, "批量补书签窗口仅提供目录查询")
            try check(query.ssid.stringValue == "22222222", "补书签自动带入选中书目的 SS 号")
            let book = batch.items[1].url
            original = try Data(contentsOf: book)
            query.receiveDirectory("测试书签\t1", ssid: "22222222")
            query.adoptDirectory()
            guard let editor = batch.bookmarkEditor else { throw ReaderFailure("未打开目录草稿") }
            let unchanged = try Data(contentsOf: book) == original
            try check(editor.textView.string.contains("测试书签") && unchanged, "采用书签后先进入目录草稿")
            editor.saveDraft()
            stage = 8
        case 8:
            guard batch.bookmarkEditor == nil, batch.bookPreview.canvas.hasPage,
                  batch.items[1].proposal?.fingerprint == (try BatchNaming.fingerprint(batch.items[1].url)) else { return }
            let saved = try BookArchive(url: batch.items[1].url)
            try check(saved.chapters.contains { $0.title == "测试书签" } && batch.items[1].included,
                      "保存书签后更新批量草稿文件指纹并保留勾选")
            batch.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            stage = 9
        case 9:
            guard batch.bookPreview.canvas.hasPage else { return }
            try check(batch.bookPreview.page == 15, "切回图书恢复上次预览页码")
            batch.closeWindow()
            let reader = ReaderController()
            reader.smokeMode = true
            self.reader = reader
            reader.window.makeKeyAndOrderFront(nil)
            reader.open(pdf)
            stage = 3
        case 3:
            guard let reader, reader.hasRenderedImage else { return }
            if let book=reader.book {try testGridKeys(book)}
            func button(_ title: String, in view: NSView) -> NSButton? {
                if let view = view as? NSButton, view.title == title { return view }
                return view.subviews.lazy.compactMap { button(title, in: $0) }.first
            }
            let view = reader.window.contentView!
            guard let query = button("补书签…", in: view), let bar = query.superview as? NSStackView,
                  let i = bar.arrangedSubviews.firstIndex(where: { $0 === query }), i + 1 < bar.arrangedSubviews.count else {
                throw ReaderFailure("找不到在线查询工具栏按钮")
            }
            try check((bar.arrangedSubviews[i+1] as? NSButton)?.title == "图书信息…", "在线查询入口紧邻图书信息")
            query.performClick(nil)
            try check(reader.onlineReferences?.mode == .bookmarks && reader.onlineReferences?.bookmarkButton.title == "查询书签", "阅读按钮打开仅查询书签的窗口")
            reader.onlineReferences?.close()
            button("调整页面…", in: view)?.performClick(nil)
            try check(reader.adjustmentWindow != nil, "工具栏打开页面调整")
            stage = 4
        case 4:
            guard let editor = reader?.adjustmentWindow, editor.before.hasPage, editor.after.hasPage else { return }
            editor.scope.selectItem(at: 1)
            editor.range.stringValue = "1,3-4"
            editor.rotation.selectItem(at: 1)
            editor.cropFields[0].stringValue = "10"
            editor.refresh()
            stage = 5
        case 5:
            guard let editor = reader?.adjustmentWindow, editor.before.hasPage, editor.after.hasPage,
                  editor.after.size.width == editor.before.size.height else { return }
            try check(editor.after.size.height < editor.before.size.width, "同屏显示裁边和旋转效果")
            try screenshot(editor.window, "page-adjustment")
            original = try Data(contentsOf: pdf)
            try editor.saveCopy(to: outputBook)
            stage = 6
        default:
            guard reader?.adjustmentWindow == nil, FileManager.default.fileExists(atPath: outputBook.path) else { return }
            let copy = try BookArchive(url: outputBook)
            let unchanged = try Data(contentsOf: pdf) == original
            try check(copy.pages.count == 32 && unchanged, "范围另存通过原生界面并保留原书")
            try finish()
        }
    }
    private func testGridKeys(_ book:BookArchive) throws {
        let proof=PageRepairWindow(book:book,current:0)
        defer {proof.closeWindow()}
        proof.window.makeKeyAndOrderFront(nil)
        proof.selectPhysical(1)
        proof.displayMode.selectedSegment=1;proof.changeDisplay()
        let grid=proof.grid
        try check(proof.window.firstResponder === grid,"切换缩略图后可直接使用键盘")
        func press(_ code:UInt16,_ character:String,shift:Bool=false) {
            var flags:NSEvent.ModifierFlags=code==49 ? []:[.function]
            if shift {flags.insert(.shift)}
            let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:proof.window.windowNumber,
                context:nil,characters:character,charactersIgnoringModifiers:character,isARepeat:false,keyCode:code)!
            proof.window.sendEvent(event)
            grid.layoutSubtreeIfNeeded()
        }
        press(121,"\u{f72d}")
        let step=proof.pageTable.selectedRow
        try check(step>1 && grid.selectionIndexes==IndexSet(integer:step) && proof.physicalField.integerValue==step+1,
                  "Page Down 按屏选页并联动页码")
        press(116,"\u{f72c}")
        try check(proof.pageTable.selectedRow==0,"Page Up 回到原选页")
        press(121,"\u{f72d}",shift:true)
        try check(proof.pageTable.selectedRowIndexes==IndexSet(integersIn:0...step),"Shift 翻页连续扩选")
        press(116,"\u{f72c}",shift:true)
        press(124,"\u{f703}")
        try check(grid.selectionIndexes==IndexSet(integer:1),"Shift 反向收回并支持方向键")
        press(119,"\u{f72b}");press(121,"\u{f72d}")
        let end=book.pages.count-1
        let frame=grid.layoutAttributesForItem(at:IndexPath(item:end,section:0))?.frame
        try check(proof.pageTable.selectedRow==end && frame?.intersects(grid.visibleRect)==true,"末页可见，继续翻页不越界（选中 \(proof.pageTable.selectedRow+1)，末页 \(frame ?? .zero)，视区 \(grid.visibleRect)）")
        press(115,"\u{f729}");press(49," ");press(49," ");press(49," ",shift:true)
        proof.displayMode.selectedSegment=0;proof.changeDisplay()
        try check(proof.pageTable.selectedRow==1 && proof.physicalField.integerValue==2,
                  "首尾跳转、空格逐页与返回列表保持同步")
    }
    private func screenshot(_ window: NSWindow, _ name: String) throws {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent(name + ".png"))
    }
    func testReader() throws {
        guard let reader else{return}
        switch stage {
        case 0:
            guard reader.hasRenderedImage else{return}
            reader.showOnlineReferences()
            guard let online=reader.onlineReferences else{throw ReaderFailure("在线查询未打开")}
            try check(online.ssid.stringValue=="11111111","自动读取当前图书SS号")
            online.receiveDirectory("第一节\t1",ssid:"11111111")
            try check(online.adopt.isEnabled,"结果提供直接添加按钮")
            online.adoptDirectory()
            try check(reader.onlineReferences==nil && reader.editor?.textView.string.contains("第一节")==true,"添加结果打开目录编辑并写入草稿")
            reader.editor?.cancel()
            reader.open(input.appendingPathComponent("second.uvz"));stage=1
        case 1:
            guard reader.hasRenderedImage else{return}
            reader.showOnlineReferences()
            guard let online=reader.onlineReferences else{throw ReaderFailure("第二本查询未打开")}
            try check(online.ssid.stringValue=="22222222","切换书籍更新SS号")
            online.receiveDirectory("错误书目\t1",ssid:"11111111")
            try check(!online.adopt.isEnabled,"来源SS号不匹配时禁止导入")
            online.close()
            reader.setTestOptions(color:3,automaticContrast:true,contrast:1.4,gamma:0.9)
            stage=2
        case 2:
            guard reader.hasRenderedImage else{return}
            try check(reader.state.color==3 && reader.state.automaticContrast && reader.state.contrast==1.4,"护眼色与对比度组合可渲染")
            let pdf=input.appendingPathComponent("crop.pdf")
            let p=NamingPage(physical:1,file:"crop.pdf",role:"版权页",text:"核对文字",textLayer:true)
            let proposal=BatchNaming.merge(original:[:],evidence:[],pages:[p],fingerprint:try BatchNaming.fingerprint(pdf))
            source=NamingSourceWindow(url:pdf,proposal:proposal);source?.show(on:reader.window);stage=3
        default:
            guard let source,source.pdfView.document != nil,!source.pdfView.isHidden else{return}
            try check(source.pdfView.displayBox == .cropBox,"原图核对采用PDF成书裁切框")
            source.fitPage();let fit=source.pdfView.scaleFactor
            source.zoomIn();try check(source.pdfView.scaleFactor>fit,"原图可矢量放大")
            source.fitWidth();try check(abs(source.pdfView.scaleFactor*(source.pdfView.currentPage?.orientedCropSize.width ?? 0)-source.pdfView.bounds.width)<3,"原图按成书宽度适配")
            if let view=source.window.contentView,let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])?.write(to:output.deletingPathExtension().appendingPathExtension("png"))
            }
            source.closeWindow();try finish()
        }
    }
}

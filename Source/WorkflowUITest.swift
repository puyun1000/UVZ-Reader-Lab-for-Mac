import AppKit

/// Runs only against generated, disposable fixtures supplied by Tests/test_workflow_ui.py.
final class WorkflowUITest:NSObject,NSApplicationDelegate {
    let folder:URL,output:URL
    var reader:ReaderController!,editor:BookEditor?,batch:BatchNamingWindow?
    var naming: RenameSheet?
    var stage=0,checks:[String]=[],deadline=Date().addingTimeInterval(55)
    let defaults=UserDefaults.standard
    var savedSidebar:Any?
    var pdfOutlineSaved = false
    init(folder:URL,output:URL){self.folder=folder;self.output=output;super.init();savedSidebar=defaults.object(forKey:"reading.sidebarWidth")}
    func applicationDidFinishLaunching(_ notification:Notification) {
        guard folder.lastPathComponent.hasPrefix("uvz-workflow017-") else {finish("需要临时测试书籍目录。");return}
        defaults.set(260.0, forKey: "reading.sidebarWidth")
        reader=ReaderController();reader.smokeMode=true;reader.includePageNumbers=false
        do {let book=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).first {$0.pathExtension=="uvz"}!;reader.open(book)}catch {finish(error.localizedDescription);return}
        tick()
    }
    func check(_ value:Bool,_ message:String)throws{if !value{throw ReaderFailure(message)};checks.append(message)}
    func finish(_ error:String? = nil){
        if let savedSidebar {defaults.set(savedSidebar,forKey:"reading.sidebarWidth")}else{defaults.removeObject(forKey:"reading.sidebarWidth")}
        do {try JSONSerialization.data(withJSONObject:["passed":error == nil,"checks":checks,"error":error ?? ""],options:.prettyPrinted).write(to:output)}catch{}
        if let error {fputs("WORKFLOW_UI_FAILED: \(error) stage=\(stage)\n",stderr)}
        exit(error == nil ? 0:1)
    }
    func tick(){DispatchQueue.main.asyncAfter(deadline:.now()+0.15){[self] in
        do {
            if Date()>deadline {throw ReaderFailure("测试超时。")}
            switch stage {
            case 0:
                guard reader.hasRenderedImage,let book=reader.book else {tick();return}
                reader.window.contentView?.layoutSubtreeIfNeeded();let original=reader.scroll.frame.width
                reader.readingSplit.setPosition(430,ofDividerAt:0);reader.window.contentView?.layoutSubtreeIfNeeded()
                try check(abs(reader.readingSplit.arrangedSubviews[0].frame.width-430)<3,"目录分隔线改变实际显示宽度")
                try check(reader.scroll.frame.width<original,"加宽目录后阅读区同步缩小")
                reader.toggleSidebar();try check(reader.readingSplit.arrangedSubviews[0].isHidden,"可以隐藏目录栏")
                reader.toggleSidebar();reader.window.contentView?.layoutSubtreeIfNeeded()
                try check(abs(reader.readingSplit.arrangedSubviews[0].frame.width-430)<3,"重新显示目录保留调整后的宽度")
                let visible = (0..<reader.outline.numberOfRows).compactMap { reader.outline.item(atRow: $0) as? NavigationNode }
                try check(visible.map(\.title) == ["封面", "自定前言", "原目录", "封底"],
                          "阅读侧栏显示实际前言书签和独立封底，默认前言不重复")
                guard let backCover = visible.last else { throw ReaderFailure("封底入口缺失") }
                reader.outline.selectRowIndexes(IndexSet(integer: reader.outline.row(forItem: backCover)), byExtendingSelection: false)
                try check(reader.state.page == book.pages.count - 1, "点选封底跳到实际封底页")
                reader.jump(1)
                try check(reader.outline.selectedRow == -1, "阅读书签尚未覆盖的同类型起始页时不误选封面")
                reader.jump(0)
                let single=RenameSheet(book:book)
                single.window.setContentSize(NamingFormLayout.reviewSize(on:reader.window))
                NativeDialog.present(single.window,on:reader.window)
                let reviewSize=single.window.frame.size
                single.openCatalog()
                guard let dialog=single.catalog else {throw ReaderFailure("题录窗口未显示")}
                let longValue=String(repeating:"新书内容与题录比对",count:22)
                dialog.load(try CatalogRecord.parse("作者=原作者\n内容提要="+longValue))
                dialog.window.contentView?.layoutSubtreeIfNeeded()
                let columns=(dialog.list.documentView as? NSStackView)?.arrangedSubviews.compactMap{$0 as? NSStackView}.flatMap{$0.arrangedSubviews.compactMap{$0 as? NSTextField}} ?? []
                guard let source=columns.first(where:{$0.stringValue==longValue}) else {throw ReaderFailure("题录长文无法显示")}
                try check(source.frame.width>170 && source.frame.height>44 && source.lineBreakMode == .byCharWrapping,"空项来源值占满列宽并多行显示")
                dialog.load(try CatalogRecord.parse("书名=测试书\ndxNumber=000006050222"))
                dialog.window.contentView?.layoutSubtreeIfNeeded()
                try check(dialog.visibleFields==2,"题录对照行完整显示")
                dialog.adopt()
                try check(single.metadataSnapshot["DX号"]=="000006050222" && book.metadata["DX号"]==nil,"单本题录仅填入草稿")
                single.close()
                let proof=PageRepairWindow(book:book,current:4)
                proof.show(on:reader.window)
                proof.startScan()
                proof.window.contentView?.layoutSubtreeIfNeeded()
                try check(proof.window.frame.size==reviewSize,"页面校对与图书信息窗口默认大小一致")
                try check(proof.preview.bounds.height>200 && proof.preview.bounds.width>=319 && proof.preview.imageAlignment == .alignCenter && proof.preview.imageScaling == .scaleProportionallyUpOrDown,"整页预览居中等比缩放")
                proof.selectPhysical(5)
                proof.compareFolios()
                try check(proof.window.childWindows?.contains(where:{$0.title=="相邻原页与印刷读数" && $0.contentView!.bounds.width>400})==true,"校对窗口可打开相邻页对照")
                let insert=NSButton();insert.tag=2;proof.modifyPages(insert)
                try check(proof.pageTable.numberOfRows==book.pages.count+1,"校对窗口新插缺页加入草稿")
                insert.tag=3;proof.modifyPages(insert)
                try check(proof.pageTable.numberOfRows==book.pages.count,"校对窗口可删除选中页面")
                proof.removeSelection()
                try check(proof.pageTable.numberOfRows==book.pages.count+1,"撤销删除后恢复缺页提示")
                proof.closeWindow()
                let controller=BookEditor(book:book);editor=controller;controller.show(on:reader.window)
                controller.textView.string=String(repeating:"长目录文字",count:80)+"\t3\n无页码分组";controller.textView.refreshExtent();stage=1
            case 1:
                guard let editor, editor.pagePreview.canvas.hasPage else { tick(); return }
                let text = editor.textView, manager = text.layoutManager!, container = text.textContainer!
                try check(editor.window.toolbar?.items.count == 4, "目录编辑使用原生工具栏")
                try check(editor.pagePreview.frame.width >= 278, "同窗保留足够宽度的原页预览")
                try check(editor.pagePreview.page == 0, "目录预览从阅读位置打开")
                editor.window.makeFirstResponder(text)
                text.setSelectedRange(NSRange(location: 2, length: 0))
                let previewTarget = reader.book?.pages.firstIndex { $0.key.group == 5 && $0.number == 3 }
                try check(previewTarget != nil && editor.pagePreview.page == previewTarget, "文本光标所在条目联动目标物理页")
                editor.showStructureTab()
                editor.contentsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                try check(editor.pagePreview.page == previewTarget, "树形模式选中条目保留同页预览")
                editor.togglePagePreview()
                try check(editor.pagePreview.isHidden, "可折叠预览并为目录释放空间")
                editor.togglePagePreview()
                try check(!editor.pagePreview.isHidden && editor.pagePreview.page == previewTarget, "重新显示预览保留目标页")
                editor.showContentsTab()
                manager.ensureLayout(for:container)
                let position=(text.string as NSString).range(of:"\t3").location+1
                let first=manager.lineFragmentRect(forGlyphAt:0,effectiveRange:nil)
                let lastGlyph=manager.glyphIndexForCharacter(at:position)
                let last=manager.lineFragmentRect(forGlyphAt:lastGlyph,effectiveRange:nil)
                try check(abs(first.minY-last.minY)<1,"长目录标题与末尾页码保持同一行")
                try check(text.frame.width>text.enclosingScrollView!.contentSize.width,"长行扩展文档宽度并可横向滚动")
                text.scrollRangeToVisible(NSRange(location:position,length:1))
                try check(text.enclosingScrollView!.contentView.bounds.minX>0,"可横向滚动到末尾页码")
                text.string="甲 甲 甲";text.setSelectedRange(NSRange(location:0,length:0))
                let find=ContentsFindWindow(text:text);find.find.stringValue="甲";find.replacement.stringValue="乙";find.nextMatch();find.replaceAll()
                try check(text.string=="乙 乙 乙","查找选中一处后，全部替换仍修改全文三处")
                text.string="甲 甲 甲";text.setSelectedRange(NSRange(location:0,length:1));find.show(on:editor.window);find.selectionOnly.state = .on;find.replaceAll()
                try check(text.string=="乙 甲 甲","明确选择仅选区时，范围不扩展")
                find.window.close()
                let cg=try reader.book!.pageImage(at:0),imageWindow=PageImageWindow(image:cg,title:"测试页面")
                imageWindow.show();imageWindow.larger();imageWindow.fit()
                try check(imageWindow.canvas.imageRect.width>0,"单页图像窗口能显示、缩放并恢复整页")
                imageWindow.window.close()
                editor.window.close();self.editor=nil
                batch=BatchNamingWindow();batch!.useOCR.state = .off;batch!.loadFolder(folder);stage=2
            case 2:
                guard let batch,!batch.isAnalysing,!batch.items.isEmpty,batch.items.allSatisfy({$0.proposal != nil}) else {tick();return}
                batch.table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
                batch.openCatalog()
                guard let lookup=batch.catalog else {throw ReaderFailure("批量题录窗口未显示")}
                lookup.load(try CatalogRecord.parse("DX号：000019025713"))
                lookup.adopt()
                try check(batch.items[0].proposal?.metadata["DX号"]=="000019025713" && batch.items[0].reviewed && batch.items[0].included,"批量逐条采用题录并勾选")
                let item=batch.items[0];item.proposal!.metadata["书名"]="批量核对后书名";item.proposal!.metadata["作者"]="修订作者";item.proposal!.metadata["出版日期"]="2024.08";item.proposal!.metadata["自定义"]="核对值保留"
                item.customName="批量保存与改名";item.included=true;item.reviewed=true
                batch.preserveDates.state = .on;batch.applySelected();stage=3
            case 3:
                guard let batch,!batch.isApplying,let item=batch.items.first else {tick();return}
                try check(item.outcome == "已完成","批量界面完成保存与重命名")
                let reopened=try BookArchive(url:item.url)
                try check(item.url.deletingPathExtension().lastPathComponent=="批量保存与改名","批量界面写回规范名称")
                try check(reopened.metadata == item.proposal!.metadata,"批量界面将全部核对信息写回书籍")
                try check(reopened.chapters.map(\.title)==["自定前言","原目录"],"批量信息修改保留原目录")
                batch.window.close()
                let pdf = try BookArchive(url: folder.appendingPathComponent("pdf/same-page.pdf"))
                let controller = BookEditor(book: pdf)
                editor = controller; controller.show(on: reader.window)
                let find = ContentsFindWindow(text: controller.textView)
                find.find.stringValue = "Original "; find.replacement.stringValue = "Edited "; find.replaceAll()
                try check(controller.textView.string.contains("Edited first") && controller.textView.string.contains("Edited second"),
                          "全部替换修改指向同一 PDF 物理页的两个标题")
                controller.showStructureTab()
                try check(!controller.isTextMode && controller.draft.chapters.map(\.pdfOutlineIndex) == [0, 1],
                          "两条标题一起修改后可切换树形，仍对应各自原书签")
                controller.showContentsTab()
                controller.onSaved = { [weak self] _ in self?.pdfOutlineSaved = true }
                controller.saveDraft()
                stage = 4
            case 4:
                guard pdfOutlineSaved else {tick();return}
                let url = folder.appendingPathComponent("pdf/same-page.pdf")
                let pdf = try BookArchive(url: url)
                try check(pdf.chapters.map(\.title) == ["Edited first", "Edited second"],
                          "从文本模式保存后，两条改名均写入 PDF")
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent("pdf/text-saved.pdf"))
                let controller = BookEditor(book: pdf)
                editor = controller; controller.show(on: reader.window); controller.showStructureTab()
                controller.contentsTable.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                controller.removeChapter()
                controller.contentsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                controller.addChapter()
                pdfOutlineSaved = false
                controller.onSaved = { [weak self] _ in self?.pdfOutlineSaved = true }
                controller.saveDraft()
                stage = 5
            case 5:
                guard pdfOutlineSaved else {tick();return}
                let pdf = try BookArchive(url: folder.appendingPathComponent("pdf/same-page.pdf"))
                try check(pdf.chapters.map(\.title) == ["Edited first","新目录"],
                          "树形模式可删除并在同页新建书签")
                let book = try BookArchive(url: folder.appendingPathComponent("pdf/parent-child.pdf"))
                let controller = BookEditor(book: book)
                editor = controller; controller.show(on: reader.window)
                controller.textView.string = "新父项\t1\n\t新子项\t1"
                pdfOutlineSaved = false
                controller.onSaved = { [weak self] _ in self?.pdfOutlineSaved = true }
                controller.saveDraft()
                stage = 6
            case 6:
                guard pdfOutlineSaved else {tick();return}
                let book = try BookArchive(url: folder.appendingPathComponent("pdf/parent-child.pdf"))
                try check(book.chapters.map(\.title) == ["新父项","新子项"] &&
                          book.chapters.map(\.level) == [0,1] && book.chapters.map(\.pageIndex) == [0,0],
                          "文本模式将一个旧书签换为同页父子项，可直接保存且层级不变")
                let info = RenameSheet(book: book)
                naming = info
                info.present(on: reader.window)
                stage = 7
            case 7:
                guard let info = naming, info.originalPreview.canvas.hasPage else { tick(); return }
                let host = info.window.contentView!
                host.layoutSubtreeIfNeeded()
                let title = info.fields[info.keys.firstIndex(of: "书名")!]
                let titleRect = title.convert(title.bounds, to: host)
                let originalRect = info.originalPreview.convert(info.originalPreview.bounds, to: host)
                let nameRect = info.nameField.convert(info.nameField.bounds, to: host)
                let edition = info.fields[info.keys.firstIndex(of: "版本说明")!]
                let series = info.fields[info.keys.firstIndex(of: "丛书名")!]
                try check(edition.bounds.width > 140 && abs(edition.bounds.width - series.bounds.width) < 2,
                          "单本并排字段占满双列表单")
                try check(titleRect.width > 300 && titleRect.maxX <= originalRect.minX && originalRect.height > 250,
                          "单本窗口左侧显示分组字段，右侧保留原页")
                try check(nameRect.minX <= titleRect.minX + 5 && nameRect.width > originalRect.width && nameRect.maxY < originalRect.minY,
                          "单本命名及最终文件名横跨底部")
                let canvas = info.originalPreview.canvas
                func fullPage() -> Bool {
                    host.layoutSubtreeIfNeeded()
                    guard let doc = canvas.documentView else {return false}
                    let r = doc.convert(doc.bounds, to: canvas)
                    let visible = canvas.visibleRect.intersection(canvas.contentView.frame)
                    return r.width > 0 && r.height > 0 && visible.contains(r)
                        && abs(r.midX - visible.midX) < 2 && abs(r.midY - visible.midY) < 2
                        && max(r.width/visible.width,r.height/visible.height) > 0.9
                }
                try check(fullPage(), "单本默认窗口内 PDF 四边可见并居中")
                let oldFrame = info.window.frame
                info.window.setFrame(NSRect(origin:oldFrame.origin,size:NSSize(width:950,height:720)),display:true)
                try check(fullPage(), "缩小图书信息窗口后仍能看到整页")
                canvas.zoom(1.6)
                try check(!fullPage(), "原页手动放大未被重新布局覆盖")
                canvas.fitPage()
                try check(fullPage(), "点整页恢复完整预览")
                info.window.setFrame(oldFrame,display:true)
                try check(fullPage(), "恢复窗口后原页重新居中")
                let editionField = info.fields[info.keys.firstIndex(of: "数字版次")!]
                editionField.stringValue = "第１版"
                info.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editionField))
                let dateField = info.fields[info.keys.firstIndex(of: "出版日期")!]
                dateField.stringValue = "2024.08"
                info.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: dateField))
                try check(info.metadataSnapshot["数字版次"] == "第1版" && !info.nameField.stringValue.contains("版"),
                          "单本文件名省略第一版")
                try check(!info.keys.contains("形态项") && info.metadataSnapshot["参考文献格式"]?.contains("2024.08") == true,
                          "单本表单统一正文页数，引文更新到出版月份")
                try captureWorkflowWindow(info.window, to: output.deletingPathExtension().appendingPathExtension("single.png"))
                try check(info.hasChanges,"已修改的图书信息会触发关闭保护")
                info.close()
                reader.open(folder.appendingPathComponent("pdf/parent-child.pdf"))
                stage=11
            case 11:
                guard let current=reader.book,current.url.lastPathComponent=="parent-child.pdf",reader.hasRenderedImage else {tick();return}
                reader.editInfo()
                guard let sheet=reader.renameSheet,let idx=sheet.keys.firstIndex(of:"书名") else {throw ReaderFailure("无法从阅读窗口修改 PDF 信息")}
                try check(!sheet.hasChanges,"打开单本窗口不产生虚假的修改提示")
                var studio=try StudioBook(folder.appendingPathComponent("pdf/text-saved.pdf"))
                studio.pages[0].changes.append(StudioEdit(box:CGRect(x:10,y:50,width:160,height:38),text:"测试文本"))
                try studio.write([(folder.appendingPathComponent("pdf/text-only.pdf"),studio.pages)])
                try check(studio.pages.count>0,"含同页不同跳转目标的 PDF 可单独添加图文")
                sheet.fields[idx].stringValue="测试校订本"
                sheet.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:sheet.fields[idx]))
                sheet.saveInformation()
                try check(sheet.isSaving && !sheet.canSaveInformation,"仅保存信息时阻止重复提交")
                sheet.rename()
                stage=12
            case 12:
                guard reader.renameSheet==nil,let current=reader.book,current.metadata["书名"]=="测试校订本",reader.hasRenderedImage else {tick();return}
                try check(current.url.lastPathComponent=="parent-child.pdf" && current.chapters.map(\.title)==["新父项","新子项"],"仅保存信息保留文件名和同页父子目录")
                reader.editBook()
                guard let controller=reader.editor else {throw ReaderFailure("信息写入后无法编辑目录")}
                try check(!controller.hasChanges,"打开目录不误报未保存")
                controller.textView.string="父项\t1\n\t校订子项\t1\n\t增补子项\t1"
                try check(controller.hasChanges,"目录文本修改触发关闭保护")
                controller.showStructureTab();controller.showContentsTab()
                controller.saveDraft()
                try check(controller.isSaving && !controller.canSave,"目录提交期间暂停编辑并防止重复写入")
                controller.saveDraft()
                stage=13
            case 13:
                guard reader.editor==nil,let current=reader.book,reader.hasRenderedImage else {tick();return}
                try check(current.metadata["书名"]=="测试校订本" && current.chapters.map(\.title)==["父项","校订子项","增补子项"],"再保存目录保留图书信息和同页多个子项")
                reader.editInfo()
                guard let sheet=reader.renameSheet,let idx=sheet.keys.firstIndex(of:"作者") else {throw ReaderFailure("目录写入后无法修改图书信息")}
                sheet.fields[idx].stringValue="张明著"
                sheet.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:sheet.fields[idx]))
                sheet.nameField.stringValue="same-page"
                sheet.rename()
                stage=14
            case 14:
                guard let sheet=reader.renameSheet,!sheet.isSaving else {tick();return}
                try check(sheet.metadataSnapshot["作者"]=="张明著" && sheet.canSaveInformation,"同名冲突后保留手工输入并允许改名重试")
                sheet.nameField.stringValue="书目与目录联测"
                sheet.rename();stage=15
            case 15:
                guard reader.renameSheet==nil,let current=reader.book,reader.hasRenderedImage else {tick();return}
                try check(current.metadata["作者"]=="张明著" && current.url.lastPathComponent=="书目与目录联测.pdf" && current.chapters.map(\.level)==[0,1,1] && !FileManager.default.fileExists(atPath:current.url.path+".uvzmeta"),"改名后自动重开，保留信息及目录层级且不生成旁存文件夹")
                guard let url = batch?.items.first?.url else { throw ReaderFailure("缺少测试用 UVZ") }
                reader.open(url)
                stage = 8
            case 8:
                guard reader.hasRenderedImage, let book = reader.book, book.url == batch?.items.first?.url else {tick();return}
                try check(PageInspection.structural(book).contains { $0.id == "gap:5:4" },
                          "正文断号仍有独立的页面校对提示")
                reader.editBook()
                guard let controller = reader.editor else { throw ReaderFailure("无法打开目录编辑") }
                try check(controller.canSave && controller.textView.string.contains("原目录"),
                          "带页面校对提示的 PdgCntEditor 目录正常载入，保存可用")
                controller.textView.string = controller.textView.string.replacingOccurrences(of: "原目录", with: "修订目录")
                controller.saveDraft()
                stage = 9
            case 9:
                guard reader.editor == nil, let book = reader.book,
                      book.chapters.map(\.title) == ["自定前言", "修订目录"] else {tick();return}
                try check(book.pages.count == 8 && book.contentsNotice == nil,
                          "目录编辑保存后自动重读，页数及原前言书签保留")
                let failures = folder.appendingPathComponent("unreadable")
                try FileManager.default.createDirectory(at: failures, withIntermediateDirectories: false)
                try Data("damaged fixture".utf8).write(to: failures.appendingPathComponent("broken.uvz"))
                let inspector = BatchNamingWindow()
                batch = inspector
                inspector.useOCR.state = .off
                inspector.show()
                inspector.loadFolder(failures)
                stage = 10
            default:
                guard let batch, !batch.isAnalysing, let item = batch.items.first else { tick(); return }
                batch.window.contentView?.layoutSubtreeIfNeeded()
                try check(item.error != nil && batch.analysisStatus.stringValue.hasPrefix("分析失败：") &&
                          batch.analysisStatus.visibleRect.height > 0 && !batch.fields[1].isEnabled,
                          "无法读取图书时，图书信息区显示失败原因并禁用编辑")
                batch.closeWindow()
                finish();return
            }
            tick()
        }catch{finish(error.localizedDescription)}
    }}
}

func captureWorkflowWindow(_ window: NSWindow, to url: URL) throws {
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw ReaderFailure("无法截取窗口。")
    }
    view.cacheDisplay(in: view.bounds, to: image)
    guard let data = image.representation(using: .png, properties: [:]) else {
        throw ReaderFailure("无法生成窗口截图。")
    }
    try data.write(to: url)
}

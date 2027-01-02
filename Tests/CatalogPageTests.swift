import WebKit
import AppKit
@main @MainActor final class Fixture:NSObject,WKNavigationDelegate {
    static let instance=Fixture()
    static func main() {
        _=NSApplication.shared
        instance.start()
        NSApp.run()
    }
    let web=WKWebView(frame:NSRect(x:0,y:0,width:920,height:700))
    func start(){
        web.navigationDelegate=self
        let html="""
            <title>甲 第四辑_图书搜索</title>
            <dl><dt>甲 第四辑</dt><dd>作者<br>：<br>张三主编</dd><dd>出版发行： 北京：甲社 , 2019.01</dd><dd>I S B N 号： 978-0-306-40615-7</dd><dd>页数：401</dd><dd>原书定价：108.00</dd><dd>开本：abc</dd><dd>中图法分类号<br>：<br>K294.11-53 ( 历史 )</dd><dd>内容提要：例子</dd><dd>参考文献格式：例子[M]</dd>
            <dd>图书概览：<a href="javascript:window.open('readDetail.jsp?dxNumber=000000123456&more=1')">正文页(试读)</a>
            <a href="https://book.duxiu.com/readDetail.jsp?dxNumber=000000123456&ssid=12345678">全文阅读</a>
            <a href="https://book.duxiu.com/readDetail.jsp?dxNumber=000000123457&ssid=99999999">在线阅读</a></dd></dl>
            """
        web.loadHTMLString(html,baseURL:URL(string:"https://book.duxiu.com/bookDetail.jsp?dxNumber=000000123456")!)
    }
    func webView(_ webView:WKWebView,didFinish navigation: WKNavigation!) {
        if index==fixtures.count {
            web.callAsyncJavaScript(LoginPage.fillLibraryLogin,arguments:["username":"placeholder","secret":"placeholder","automatic":self.formIndex != 0],in:nil,in:.defaultClient){result in
                guard (try? result.get()) as? Bool == ([0,4,10].contains(self.formIndex)) else {print("Login fixture",self.formIndex);exit(1)}
                if self.formIndex==10 {
                    let check="""
                    const a=document.querySelector('#form_item_readerId'),p=document.querySelector('#form_item_password');
                    if(a.value!==username||p.value!==secret||document.querySelector('#form_item_agree').checked)return false;
                    p.value='';
                    const fill=async()=>{\(LoginPage.fillLibraryLogin)};
                    if(await fill() || p.value)return false;
                    const f=document.querySelector('form');
                    f.replaceWith(f.cloneNode(true));
                    return await fill();
                    """
                    webView.callAsyncJavaScript(check,arguments:["username":"placeholder","secret":"placeholder","automatic":true],in:nil,in:.defaultClient){r in
                        guard (try? r.get()) as? Bool==true else {print("new form check");exit(1)}
                        self.formIndex+=1;self.nextPage()
                    }
                } else {self.formIndex+=1;self.nextPage()}
            }
            return
        }
        if web.url?.host != "book.duxiu.com" {inspectSite();return}
        web.callAsyncJavaScript("return "+CatalogPage.inspect,arguments:[:],in:nil,in:.defaultClient){r in
            do {
                let value=try r.get() as? [String:Any]
                guard let row=(value?["rows"] as? [[String:Any]])?.first,let fields=row["fields"] as? [String:String],fields["作者"]=="张三主编",fields["出版社"]=="北京：甲社",fields["出版日期"]=="2019.01",fields["ISBN"]=="978-0-306-40615-7",fields["中图法分类号"]=="K294.11-53",fields["参考文献格式"]=="例子[M]",row["ss"] as? [String]==["12345678"],value?["trial"] as? Bool==true else {exit(1)}
                self.checkTrial()
            } catch {print(error);exit(1)}
        }
    }
    func checkTrial() {
        let script = """
        const locate=\(CatalogPage.trialAnchor);
        const dx='000000123456';
        const has=(href)=>{
          document.body.innerHTML='<a>目錄試讀</a>';
          document.querySelector('a').href=href;
          return !!locate(dx);
        };
        if(!has('readDetail.jsp?x=1&dxNumber='+dx)||!has('readDetail.jsp?dxid='+dx))return false;
        if(has('readDetail.jsp?dxNumber='+dx+'&dxid='+dx)||has('readDetail.jsp?dxNumber='+dx+'0'))return false;
        if(has('https://example.org/readDetail.jsp?dxNumber='+dx)||has('wrong.jsp?dxNumber='+dx))return false;
        has('readDetail.jsp?DXNumber='+dx);
        let clicks=0;
        document.querySelector('a').addEventListener('click',e=>{clicks++;e.preventDefault()});
        const perform=()=>{\(CatalogPage.openTrial)};
        return perform()&&clicks===1;
        """
        web.callAsyncJavaScript(script,arguments:[:],in:nil,in:.defaultClient){r in
            guard (try? r.get()) as? Bool==true else {print("trial fixture");exit(1)}
            self.checkSession()
        }
    }
    func checkSession() {
        let directoryTest = """
        const read=()=>\(CatalogPage.directory);
        document.body.innerHTML='<h3>目录</h3><div><p>绪论 …… 1<br>方法 （12）<br>第三章</p></div>';
        const rows=read().rows;
        if(rows.length!==3 || rows[0].page!==1 || rows[1].page!==12 || rows[2].page!==0)return false;
        document.body.innerHTML='<h3>相关推荐</h3><ul><li>甲 20</li><li>乙 30</li><li>丙 40</li><li>丁 50</li></ul>';
        if(read().rows.length!==0)return false;
        const ss='12345678',dx='000000123456';
        const visibleTree=()=>\(CatalogPage.visibleBookTree);
        document.body.innerHTML='<ul role="tree" aria-label="图书目录" data-ssid="12345678"><li role="treeitem" aria-level="1" aria-label="第一篇" data-body-page="1">第一篇</li><li role="treeitem" aria-level="2" aria-label="第二节" data-body-page="1">第二节</li></ul>';
        if(visibleTree()?.rows[1]?.depth!==1||visibleTree().rows[1].page!==1)return false;
        const tree=document.querySelector('ul');
        for(const [name,value] of [['data-dxid','99999999'],['aria-label','其他书目'],['aria-busy','true']]){
          const prior=tree.getAttribute(name);
          tree.setAttribute(name,value);
          if(name==='data-dxid'?visibleTree()?.state!=='conflict':visibleTree())return false;
          if(prior===null)tree.removeAttribute(name);else tree.setAttribute(name,prior);
        }
        tree.lastChild.removeAttribute('data-body-page');if(visibleTree())return false;
        tree.firstChild.removeAttribute('data-body-page');
        tree.lastChild.setAttribute('data-body-page','8');
        const grouped=visibleTree();
        if(grouped?.rows[0]?.page!==0||grouped.rows[1].page!==8)return false;
        tree.lastChild.setAttribute('aria-level','1');
        if(visibleTree())return false;
        tree.innerHTML=Array.from({length:3014},(_,i)=>'<li role="treeitem" aria-label="条目'+i+'" aria-level="1" data-body-page="1" aria-setsize="3014">单</li>').join('');
        if(visibleTree()?.rows.length!==3014)return false;
        document.body.innerHTML='<div id="toc"><p>甲部 …… 1</p><p>同名 …… 2</p><p>乙部 …… 2</p><p>同名 …… 2</p></div>';
        if(read().rows.length!==4)return false;
        const chapter=(begin=false,expand=true)=>{\(CatalogPage.chapterSearch)};
        const keyword='标题';
        const template='<label><input id="slt6" type="radio" checked>目次</label><input type="text" id="topsw" value="标题"><a>在结果中检索</a>'+
          '<dl><dt class="books-title"><a href="bookDetail.jsp?dxNumber='+dx+'">《书名》</a></dt>'+
          '<dd><label>目录：</label><div class="flex-1"><font>第23页</font> <a href="goreadqw.jsp?dxNumber='+dx+'">标题甲</a><br>'+
          '<font>第23页</font> <a href="goreadqw.jsp?dxNumber='+dx+'">标题乙</a></div></dd></dl>';
        document.body.innerHTML=template;
        let clicks=0;
        document.querySelector('a').onclick=()=>clicks++;
        if(chapter(true).state!=='submitted'||clicks!==1)return false;
        const hits=chapter().rows;
        if(hits?.length!==2||hits[1].page!==23||hits[1].title!=='标题乙'||hits[0].depth!==0)return false;
        const box=document.querySelector('.flex-1');
        box.insertAdjacentHTML('beforeend','<a class="catalog-more">更多...</a><div class="catalog-wrap" style="display:none"><div class="catalog-main__content-header"><a href="javascript:void(0)?dxNumber='+dx+'">《书名》</a></div><div class="catalog-main__content-bottom">第23页 标题甲<br>第23页 标题乙<br>第37页 标题丙</div></div>');
        box.querySelector('.catalog-more').onclick=()=>box.querySelector('.catalog-wrap').style.display='block';
        if(chapter().state!=='expanding'||chapter(false,false).rows?.length!==3)return false;
        box.querySelector('.catalog-main__content-bottom').innerText='第24页 标题甲';
        if(chapter().state!=='mismatch')return false;
        for(const [key,replacement] of [
          ['goreadqw.jsp?dxNumber='+dx,'goreadqw.jsp?dxNumber=000000999999'],
          ['bookDetail.jsp?dxNumber='+dx,'bookDetail.jsp?dxNumber='+dx+'&dxid=111111'],
          ['bookDetail.jsp','https://example.org/bookDetail.jsp'],
          ['第23页','第?页'],['value="标题"','value="其他"'],['checked','']
        ]) {
            document.body.innerHTML=template.replace(key,replacement);
            if(chapter().rows)return false;
        }
        document.body.innerHTML=template+template;
        if(chapter().state!=='mismatch')return false;
        document.body.innerHTML=template+'<input type="password">';
        if(chapter().state!=='verify')return false;
        const state=()=>\(CatalogPage.readerState);
        document.body.innerHTML='<input type="password"><div id="ztree" param="a"></div>';
        if(state()!=='verify')return false;
        document.body.innerHTML='<div id="toc"><p>'+('甲'.repeat(250))+' …… 1</p></div>';
        if(read().rows[0]?.title.length!==250)return false;
        const openBook=()=>{\(CatalogPage.openDirectoryReader)};
        document.body.innerHTML='<a href="readDetail.jsp?dxid='+dx+'&ssid=87654321">试读</a>';
        const entry=document.querySelector('a');
        let opened=0;entry.onclick=e=>{e.preventDefault();opened++};
        if(openBook())return false;
        entry.href='readDetail.jsp?dxid='+dx+'&dxNumber='+dx;
        if(openBook())return false;
        entry.href='https://example.org/readDetail.jsp?dxid='+dx;
        if(openBook())return false;
        entry.href='readDetail.jsp?dxid='+dx+'&ssid='+ss;
        if(!openBook()||opened!==1)return false;
        let status=403;
        const fetch=async (url,options)=>{
          if(url.origin!==location.origin||options.redirect!=='error'||options.credentials!=='same-origin')throw Error();
          return new Response('abc',{status,headers:{'Content-Length':status===200?'2097153':'3'}});
        };
        const listing=search=>{\(Trial.listing)};
        const nextPage=(location)=>{\(Trial.nextResult)};
        const trialLink=()=>{\(Trial.readLink)};
        document.body.innerHTML='<div class="good_text"><a href="/ebook/detail_fixture.html">书</a><div ssID="12345678"></div></div>'+
          '<ul class="list"><li class="clearfix"><a href="/ebook/detail_fixture.html">书</a><div ssID="12345678"></div></li></ul>';
        if(!listing(false)[0]?.endsWith('/ebook/detail_fixture.html')||listing(true).length!==0)return false;
        const oldTitle=document.title;
        document.title='甲 检索结果';
        if(!listing(true)[0]?.endsWith('/ebook/detail_fixture.html'))return false;
        const other=document.querySelector('li.clearfix');
        other.insertAdjacentHTML('beforeend','<span ssid="99999999"></span>');
        if(listing(true)!=='conflict')return false;
        other.lastChild.remove();
        const loc={href:'https://book.chaoxing.com/search/name/test/bookList1_.html'};
        document.body.insertAdjacentHTML('beforeend','<a id="next" href="https://book.chaoxing.com/search/name/test/bookList2_.html">下一页</a>');
        if(!nextPage(loc)?.endsWith('/bookList2_.html'))return false;
        const nextLink=document.querySelector('#next');
        nextLink.href='https://book.chaoxing.com/search/name/other/bookList2_.html';
        if(nextPage(loc))return false;
        nextLink.href='https://example.org/search/name/test/bookList2_.html';
        if(nextPage(loc))return false;
        document.title=oldTitle;
        document.body.innerHTML='<a class="shidu" href="/ebook/read_fixture.html">试读17页</a>';
        if(!trialLink()[0]?.endsWith('/ebook/read_fixture.html'))return false;
        document.body.innerHTML='<input type="password">';
        if(trialLink()!=='verify')return false;
        const trialTree=(location,allowOpen)=>{\(Trial.tree)};
        const reader={hostname:'readsvr.sslibrary.com',pathname:'/n/readsvr/book/chaoxing/'+ss+'/sample'};
        document.body.innerHTML='<ul id="ztree"><li>章</li></ul>';
        const parent={level:0,name:'章',page:'1',children:[{}],isParent:true};
        const child={level:1,name:'节',page:1,getParentNode:()=>parent};
        parent.children=[child];
        window.jQuery={fn:{zTree:{getZTreeObj:()=>({getNodes:()=>[parent],transformToArray:x=>[parent,child]})}}};
        const same=trialTree(reader,false);
        if(same.rows[1].depth!==1||same.rows[0].page!==same.rows[1].page)return false;
        child.level=2;if(trialTree(reader,false)!=='invalid')return false;
        child.level=1;parent.page='';if(trialTree(reader,false).rows[0].page!==0)return false;
        child.page=[1];if(trialTree(reader,false)!=='invalid')return false;
        child.page=1;child.isAjaxing=true;if(trialTree(reader,false)!==null)return false;
        child.isAjaxing=false;parent.children.push({});if(trialTree(reader,false)!=='invalid')return false;
        parent.children.pop();document.querySelector('#ztree').dataset.ssid='99999999';
        if(trialTree(reader,false)!=='mismatch')return false;
        delete window.jQuery;
        const getXML=async()=>{\(CatalogPage.catalogXML)};
        document.body.innerHTML='<div id="ztree" param="https://example.org/cat/cat2xml.dll?fixture"></div>';
        if((await getXML())!==null)return false;
        document.getElementById('ztree').setAttribute('param','/unrelated?fixture');
        if((await getXML())!==null)return false;
        document.getElementById('ztree').setAttribute('param','/cat/cat2xml.dll?fixture');
        if(state()!=='tree'||(await getXML())!=='denied')return false;
        status=404;if((await getXML())!==null)return false;
        status=200;if((await getXML())!=='oversize')return false;
        status=201;return (await getXML())==='YWJj';
        """
        web.callAsyncJavaScript(directoryTest,arguments:[:],in:nil,in:.defaultClient){r in
            guard (try? r.get()) as? Bool==true else {print("Directory fixtures failed",r);exit(1)}
            self.checkLongTree()
        }
    }
    func checkLongTree() {
        let js="""
        const ss='12345678',dx='000000123456';
        document.body.innerHTML='<div role="tree" aria-label="图书目录" data-ssid="'+ss+'">'+
          Array.from({length:3014},(_,i)=>'<div role="treeitem" aria-label="'+(i<2?'分组'+i:i<4?'同名':'条目'+i)+
          '" aria-level="'+(i===0?1:i%1100===1?2:3)+'" '+(i<2?'':'data-body-page="'+(1+Math.floor(i/1100))+'"')+'>条目</div>').join('')+'</div>';
        if(\(CatalogPage.readerState)!=='directory')return null;
        return \(CatalogPage.visibleBookTree);
        """
        web.callAsyncJavaScript(js,arguments:[:],in:nil,in:.defaultClient){r in
            do {
                let rows=try ZhejiangBookmarkCodec.rows(from:r.get())
                guard rows.count==3014,rows[2]==rows[3],rows.last?.page==3 else {exit(2)}
                try ZhejiangBookmarkCodec.directoryText(rows).write(toFile:CommandLine.arguments[1],atomically:true,encoding:.utf8)
            } catch {print(error);exit(3)}
            self.checkDrive()
        }
    }
    func checkDrive() {
        let js="""
        const drive=(mode)=>{\(CatalogPage.drive)};
        document.body.innerHTML='<input type="password">';
        if(drive('submit')!=='login')return false;
        document.body.innerHTML='<input type="text" id="topsw"><input type="radio" id="slt0"><button id="ch_search">检索</button>';
        let sent=0;
        document.getElementById("ch_search").addEventListener("click",()=>sent++);
        if(drive('connect')!=='ready'||sent!==0||document.getElementById('topsw').value!=='')return false;
        return drive('submit')==='submitted'&&sent===1&&document.getElementById('topsw').value===term;
        """
        web.callAsyncJavaScript(js,arguments:["term":"9787539135601","field":"slt0","isBook":true,"canEnter":true],in:nil,in:.defaultClient){ result in
            guard (try? result.get()) as? Bool==true else {print("session fixture",result);exit(1)}
            self.nextPage()
        }
    }
    let fixtures:[(String,String,[String:String])]=[
        ("webcat.hkpl.gov.hk/lib/item","乙 / 甲<br>標準號碼<br>9780140328721<br>9780141387451",["state":"ambiguous"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細書目 題名 測試書 創建者 乙 識別號 ISBN : 9780140328721 識別號 ISBN : 9780141387451",["state":"ambiguous"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細資料 書名 測試書 主要作者 乙著 出版項 香港 ： 甲社，2021 建立日期 2021 格式 350 pages 識別號 ISBN : 978-0-14-032872-1 其他版本 ISBN : 9780141387451",["书名":"測試書","作者":"乙著","ISBN":"9780140328721","出版社":"甲社","出版日期":"2021"]),
        ("webcat.hkpl.gov.hk/lib/item","題名：測試書 / 甲著.<br>出版項：香港 : 甲社, 2025.<br>標準號碼：9780140328721<br>標準號碼：0140328726<BR>著錄：xii, 302 面<br>推薦書目<br>標準號碼：9780141387451",["书名":"測試書","作者":"甲著","ISBN":"9780140328721","出版日期":"2025","页数":"302"]),
        ("webcat.hkpl.gov.hk/lib/item","乙 / 甲<br>標準號碼<br>9780140328721<br>標準號碼<br>9780141387451",["state":"ambiguous"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細資料 書名 測試書 主要作者 乙著 出版商 香港 : 甲社 建立日期 2021 格式 350 pages 識別號 ISBN : 978-0-14-032872-1 其他版本 ISBN : 9780141387451",["书名":"測試書","作者":"乙著","ISBN":"9780140328721"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細書目 題名 測試書 創建者 甲 識別號 ISBN : 9780140328721 ISBN : 9780141387451",["state":"ambiguous"]),
        ("item.jd.com/1000001.html","<div class='sku-name'>测试书</div><ul id='parameter2'><li>出版社：甲社</li><li>ISBN：9780140328721</li></ul><aside>推荐 ISBN：9780141387451</aside>",["书名":"测试书","ISBN":"9780140328721","出版社":"甲社"]),
        ("product.dangdang.com/123456.html","<h1>测试书</h1><div id='detail_describe'><ul class='key'><li>国际标准书号ISBN：9780140328721</li></ul></div>",["书名":"测试书","ISBN":"9780140328721"]),
        ("meta.nlc.cn/v2/detail/1","测试书<br>著者：甲编著<br>出版社：甲社<br>ISBN：9787539135601<br>馆藏分布",["书名":"测试书","作者":"甲编著","ISBN":"9787539135601"]),
        ("book.douban.com/subject/1/","<h1>甲</h1><div id='info'>副标题: 乙<br>作者: 丙<br>出版年: 2020-12</div>",["书名":"甲：乙","作者":"丙","出版日期":"2020-12"]),
        ("item.kongfz.com/item/book/1","<h1>甲</h1>作者: 乙 著<br>定价: 38.00<br>101人买过<br>定价: 8.00",["书名":"甲","原书定价":"38.00"]),
        ("isbn.ncl.edu.tw/NEW_ISBNNet/main_DisplayRecord.php","<table><tr><td>書名</td><td>甲</td></tr><tr><td>9789573342229</td><td>352頁</td><td>平裝</td><td>114/01</td><td>NT$540</td><td>初版</td></tr></table>",["书名":"甲","出版日期":"2025.01","原书定价":"NT$540","页数":"352"]),
        ("isbn.ncl.edu.tw/NEW_ISBNNet/main_DisplayRecord.php","<table><tr><td>書名</td><td>選集</td></tr><tr><td>9780141387451 (精裝)</td><td>310</td><td>21</td><td>NT$650</td><td>114/01</td></tr><tr><td>9780140328721 (平裝)</td><td>306</td><td>21</td><td>NT$300</td><td>114/02</td></tr></table>",["ISBN":"9780140328721","书名":"選集","页数":"306","出版日期":"2025.02","原书定价":"NT$300"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細書目 題名 測試文集 = Sample Essays 創建者 甲 出版商 香港 : 甲社 建立日期 2021 格式 125 pages 識別號 ISBN : 0140328726",["书名":"測試文集","ISBN":"0140328726","页数":"125"]),
        ("ncltw.primo.exlibrisgroup.com/nde/fulldisplay","相關書 ISBN: 9780141387451<br>詳細書目<br>題名<br>測試書<br>著者<br>甲著 乙譯<br>版次<br>三版<br>出版項<br>臺北市 : 甲出版社 ; 新北市 : 乙發行, 2012.11<br>格式<br>248面 : 圖 ; 21公分<br>識別號<br>ISBN: 9789573342229<br>MMS ID 123",["书名":"測試書","ISBN":"9789573342229","出版地":"臺北市","出版社":"甲出版社","出版日期":"2012.11","作者":"甲著；乙譯","页数":"248"]),
        ("ncltw.primo.exlibrisgroup.com/nde/search","<a href='/nde/frbrversionslist?vid=1'>其他可用版本</a>",["state":"group"]),
        ("julac-cuhk.primo.exlibrisgroup.com/discovery/fulldisplay","詳細書目 題名 測試書 創建者 甲 出版商 香港 : 甲社 版本 第2版 連續出版物 測試叢書 ; 2 建立日期 2020 格式 iii, 356 pages 語言 中文 識別號 ISBN : 9780140328721 ISBN : 0140328726 連結 ISBN : 9780141387451",["书名":"測試書","ISBN":"9780140328721","出版地":"香港","出版社":"甲社","丛书名":"測試叢書","页数":"356"]),
        ("webcat.hkpl.gov.hk/lib/item","甲 / 乙<br>出版地<br>[香港] :<br>標準號碼<br>9780141387451",["书名":"甲","作者":"乙","出版地":"香港","ISBN":"9780141387451"]),
        ("ndlsearch.ndl.go.jp/books/1","タイトル<br>甲<br>著者・編者<br>乙 著<br>ISBN<br>4-10-101001-3<br>ページ数・大きさ等<br>610p",["书名":"甲","ISBN":"4-10-101001-3","页数":"610"]),
        ("search.catalog.loc.gov/instances/1","Book<br>Title.<br>Publisher<br>Press, Boston<br>Published: 2020<br>Physical description<br>126 pages",["书名":"Title","出版地":"Boston","出版日期":"2020","页数":"126"]),
        ("webcat.hkpl.gov.hk/search/query","系統建議使用 9780141387451",["state":"empty"]),
        ("book.douban.com/subject/1/","<h1>甲</h1><div id='info'>作者: 乙</div><div id='link-report'><div class='intro'>节选…<a href='#' onclick=\"setTimeout(()=>this.parentNode.innerHTML='首段。<br>末段。',140);return false\">展开全部</a></div></div>",["摘要":"首段。 末段。"]),
        ("item.kongfz.com/item/book/1","<h1>甲</h1>作者: 乙<br><div class='book-detail'><h3>图书简介</h3><div class='content'>甲书介绍</div><h3>作者简介</h3><p>乙作者</p></div>",["摘要":"甲书介绍"]),
        ("product.dangdang.com/123456.html","<div id='nocaptcha'></div><script>const appkey='CF_APP_WAF'</script>",["state":"verify"]),
        ("book.douban.com/subject/1/","<input type='password'>请登录",["state":"verify"])
    ]
    var index=0
    var formIndex=0
    func nextPage(){
        guard index<fixtures.count else {
            let controls="<form class='login-form'><input type='text' id='form_item_readerId'><input type='password' id='form_item_password'><input type='checkbox' id='form_item_agree'></form>"
            let samples=[("www.zjlib.cn",controls),("example.org",controls),("www.zjlib.cn",controls+controls),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"<form ",with:"<form action='https://example.org/' ")),
                         ("www.zjlib.cn",controls+"<input placeholder='检索'>"),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"type='text'",with:"type='text' value='partial'")),
                         ("www.zjlib.cn","<input type='text'><input type='password'>"),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"</form>",with:"<button formaction='https://example.org/'></button></form>")),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"form_item_readerId",with:"form_item_phone")),
                         ("www.zjlib.cn","<div style='display:none'>"+controls+"</div>"),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"type='text'",with:"type='text' value='placeholder'")),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"type='password'",with:"type='password' value='manual'")),
                         ("www.zjlib.cn",controls.replacingOccurrences(of:"type='text'",with:"type='text' maxlength='4'"))]
            if formIndex>=samples.count {exit(0)}
            let f=samples[formIndex]
            web.loadHTMLString(f.1,baseURL:URL(string:"https://"+f.0+"/")!)
            return
        }
        let entry=fixtures[index]
        web.loadHTMLString(entry.1,baseURL:URL(string:"https://"+entry.0)!)
    }
    func inspectSite(){
        let entry=fixtures[index]
        web.callAsyncJavaScript("return "+SitePage.inspect,arguments:["requestedISBN":"9780140328721"],in:nil,in:.defaultClient){r in
            guard let result=(try? r.get()) as? [String:Any] else {print(entry.0);exit(1)}
            let fields=result["fields"] as? [String:String]
            for (key,value) in entry.2 {
                guard key=="state" ? (result[value] as? Bool)==true : fields?[key]==value else {
                    print(entry.0,key,result);exit(1)
                }
            }
            self.index+=1;self.nextPage()
        }
    }
}

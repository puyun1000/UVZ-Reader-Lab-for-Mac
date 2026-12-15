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
        web.callAsyncJavaScript("return "+CatalogPage.inspect,arguments:[:],in:nil,in:.defaultClient){r in
            do {
                let value=try r.get() as? [String:Any]
                guard let row=(value?["rows"] as? [[String:Any]])?.first,let fields=row["fields"] as? [String:String],fields["作者"]=="张三主编",fields["出版社"]=="北京：甲社",fields["出版日期"]=="2019.01",fields["ISBN"]=="978-0-306-40615-7",fields["中图法分类号"]=="K294.11-53",fields["参考文献格式"]=="例子[M]",row["ss"] as? [String]==["12345678"],value?["trial"] as? Bool==true else {exit(1)}
                exit(0)
            } catch {print(error);exit(1)}
        }
    }
}

"""Synthetic bookshop search / single-edition fixtures. Never visits a live site."""
import json
import io
import zipfile
from PIL import Image
from pypdf import PdfWriter
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
exe = root / 'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
isbn='9787539135601'
card='<li ddt-pit="1" id="p123456"><a name="itemlist-title" href="//product.dangdang.com/123456.html">图书</a><span class="search_book_author"><a name="itemlist-author">甲</a></span></li>'
dd_self='<span class="shop-name-wrap"><span class="shop-name dang_red">当当自营</span></span>'
store=dd_self+'<h1>测试书  甲 甲社 书店推荐</h1><span id="author">作者:<a>甲</a></span><span dd_name="出版社">出版社:<a>甲社</a></span><span>出版时间:2022年08月&nbsp;</span><ul class="key clearfix"><li>国际标准书号ISBN：'+isbn+'</li><li>是否套装：否</li></ul>售价：8.00'
jd='<li class="gl-item" data-sku="1234567"><i class="goods-icons">自营</i></li>'
jd_self='<div id="popbox"><i class="u-jd">京东自营</i></div>'
item=jd_self+'<div class="sku-name">测试书</div><ul id="parameter2"><li>出版社：甲社</li><li>ISBN：'+isbn+'</li><li>出版时间：2022-08-01</li><li>页数：320</li></ul>推荐 ISBN：9780140328721'
with tempfile.TemporaryDirectory() as td:
    folder=Path(td)
    def run(a,b,shop='当当图书',fail=False):
        for n,t in [('meta',json.dumps({'ISBN':isbn,'书名':'测试书'})),('list',a),('item',b)]:
            (folder/n).write_text(t,encoding='utf8')
        result=subprocess.run([exe,'--verify-store-edition',shop,folder/'meta',folder/'list',folder/'item'],capture_output=True,text=True,timeout=18)
        assert bool(result.returncode)==fail,(a[:78],b[:130],result.stderr,result.stdout[:160])
        return None if fail else json.loads(result.stdout)
    def check(cond,n):
        assert cond,n
        checks.append(n)
    r=run(card+card.replace('123456','333333').replace('search_book_author','search_shangjia search_book_author'),store)
    check(r['matches']==1 and r['record']['作者']=='甲' and r['record']['出版日期']=='2022.08','剔除商家报价及推广尾注')
    check('原书定价' not in r['record'],'售价不等于原价')
    r=run(jd,item,'京东图书')
    check(r['matches']==1 and r['record']['ISBN']==isbn and r['record']['页数']=='320','京东仅采用商品规格')
    check(run(jd,item.replace('测试书','另一册'),'京东图书')['matches']==0,'同号异名不进入综合结果')
    for a,b,n in [(card,store.replace(isbn,'9780140328721'),'详情异号'),
                  (card,store.replace('：否','：是'),'套装'),
                  (card,store.replace('测试书','全套测试书'),'标题为套书'),
                  (card,store.replace(isbn,'')+'<aside>'+isbn+'</aside>','推荐 ISBN 不算'),
                  (card+card.replace('123456','777777'),store,'多商品'),
                  (card.replace('dangdang.com','dangdang.com.example.org'),store,'站外链接'),
                  ('安全验证'+card,store,'验证页'),
                  ('<script>'+card+'</script>',store,'脚本伪结果')]:
        try: run(a,b,fail=True)
        except AssertionError as e: raise AssertionError(n) from e
        checks.append('拒绝'+n)
    # Merchant identity must come from the listing and the linked product.
    flag=card.replace("123456","111111").replace('</li>','<p class="search_shangjia"><a name="itemlist-shop-name">甲出版社官方旗舰店</a></p></li>')
    flagstore=store.replace('甲社','甲出版社').replace('当当自营','甲出版社官方旗舰店')
    check(run(flag+card,store)['matches']==1,'当当自营优先于出版社旗舰店')
    check(run(flag,flagstore)['record']['出版社']=='甲出版社','当当出版社店名与出版者相符')
    check(run(flag,flagstore.replace('甲出版社','乙出版社',1),fail=True) is None,'详情店名不符')
    check(run(flag,store.replace('当当自营','甲出版社官方旗舰店'),fail=True) is None,'旗舰店不得代售其他出版社')
    check(run(card,store.replace(dd_self,'').replace('测试书','当当自营 测试书'),fail=True) is None,'标题不能冒充自营')
    check(run(card,store.replace('甲</a>','甲，某品牌出品</a>'))['record']['作者']=='甲','作者不带出品方')
    badge='<i class="goods-icons">自营</i>'
    other=jd.replace('1234567','7654321').replace(badge,'<div class="p-shop"><a>普通图书旗舰店</a></div>')
    official=other.replace('普通图书旗舰店','甲出版社官方旗舰店')
    direct=item.replace(jd_self,'<div class="shop-name"><a class="name">甲出版社官方旗舰店</a></div>').replace('甲社','甲出版社')
    check(run(official+jd,item,'京东图书')['matches']==1,'京东自营优先')
    check(run(other.replace('7654321','8765432')+official,direct,'京东图书')['matches']==1,'京东排除普通店铺')
    check(run(other,item,'京东图书',fail=True) is None,'京东普通旗舰店')
    check(run(official,direct.replace('：甲出版社','：乙出版社'),'京东图书',fail=True) is None,'京东核对出版者')
    check(run(jd,item.replace(jd_self,''),'京东图书',fail=True) is None,'京东详情无自营标志')
    check(run(jd+jd.replace('1234567','9876543'),item,'京东图书',fail=True) is None,'多自营商品不自动选')
    params=[('ISBN',isbn),('出版时间','2022-08-01'),('页数','320'),('商品编号','1234567'),('出版社','甲社'),('丛书名','文库')]
    modern=('<div class="top-shop-info"><div class="top-name">甲社京东自营旗舰店</div></div>'
            '<div class="page-right-skuname"><span class="sku-title-name">测试书</span></div>'
            '<div id="SPXQ-title">商品详情</div><div><div class="attrs">'+''.join(
                f'<div class="item"><div class="label"><span>{k}</span></div><div class="value"><div>{v}</div></div></div>' for k,v in params)+
            '</div></div><div id="detail-main"><div class="audio-visual-book"><div class="item">'
            '<div class="title">内容简介</div><div class="content"><p>第一段</p><p>第二段</p></div></div>'
            '<div class="item"><div class="title">作者简介</div><div class="content">排除</div></div></div></div>')
    got=run(jd,modern,'京东图书')['record']
    check(got['摘要']=='第一段 第二段' and got['页数']=='320' and got['丛书名']=='文库','新版京东参数及独立简介')
    check(run(jd,modern.replace('1234567','1234569'),'京东图书',fail=True) is None,'京东详情商品编号须匹配')
    # The synopsis must survive the browser reader, edition guards and the merged catalogue.
    dd='<div id="detail_describe">'+store+'<div id="content" class="section"><div class="title">内容简介</div><div class="descrip"><p>开头&amp;说明</p><p>末尾。</p></div></div><div id="authorIntroduction">作者简介 干扰</div></div>'
    r=run(card,dd)
    check(r['record']['摘要']==r['values']['摘要']=='开头&说明 末尾。','当当简介独立于作者简介')
    r=run(card,dd.replace('售价：8.00','<span id="original-price">￥48.00</span>售价：8.00'))
    check(r['record']['原书定价']=='48.00','仅原书定价')
    jdtext='<div id="detail"><div class="item-mt"><h3>图书简介</h3></div><div class="item-detail"><p>第一段。</p><p>第二段。</p></div><h3>目录</h3><div class="item-detail">泄入</div></div>'
    check(run(jd,item+jdtext,'京东图书')['record']['摘要']=='第一段。 第二段。','京东图书简介')
    base='<h1>测试书</h1><div id="info">作者: [英] 作者甲 / 作者乙<br>译者: 译甲 / 译乙<br>出版社: 甲社<br>出版时间: 2023-4<br>ISBN: '+isbn+'<br>页数: 330<br>丛书: 书系</div>'
    short='<span class="short"><div class="intro">前段……<a href="#">(展开全部)</a></div></span>'
    long='甲乙。'*2100
    full='<span class="all hidden" style="display:none"><div class="intro"><p>前段</p><p>'+long+'结束。</p><a href="#">收起</a></div></span>'
    def db(text):
        return run('',base+'<div id="link-report">'+text+'</div><div class="intro">作者简介，不能混入。</div>','豆瓣读书')
    r=db(short+full)
    check(r['record']['摘要']==r['values']['摘要']=='前段 '+long+'结束。','豆瓣长简介只取全文一次')
    plan=folder/'save.json'
    plan.write_text(json.dumps({'stem':'long','metadata':r['values']},ensure_ascii=False),encoding='utf8')
    for ext in ['pdf','uvz']:
        file=folder/('long.'+ext)
        if ext=='pdf':
            document=PdfWriter()
            document.add_blank_page(420,610)
            document.write(file)
        else:
            image=io.BytesIO()
            Image.new('RGB',(160,230),'white').save(image,format='PNG')
            with zipfile.ZipFile(file,'w') as z:
                z.writestr('000001.pdg',image.getvalue())
        subprocess.run([exe,'--update-information',file,plan],capture_output=True,check=True,timeout=20)
        saved=json.loads(subprocess.check_output([exe,'--inspect',file],timeout=20))
        check(saved['metadata']['摘要']==r['record']['摘要'],ext+'长简介保存回读')
    check(r['record']['丛书名']=='书系' and r['record']['页数']=='330' and r['record']['出版日期']=='2023.04','书系页数年月')
    check(r['record']['作者']=='（英）作者甲，作者乙；译甲，译乙译','多作者与多译者')
    check(db('<div class="intro"><p>内容简介</p><p>开头。<br>结尾。</p></div>')['record']['摘要']=='开头。 结尾。','未折叠段落')
    check('摘要' not in db('<span class="short"><div class="intro">残缺…</div></span>')['record'],'未取得全文不用节选')
    check('摘要' not in db('<div class="intro">残缺……<a href="https://example.invalid/">展开全部</a></div>')['record'],'不点开外站')
    check('摘要' not in db('<div class="intro">'+'甲'*32769+'</div>')['record'],'超长内容不截取冒充全文')
    check('摘要' not in run(card,store+'<div id="recommend"><h3>内容简介</h3><p>其他版本</p></div>')['record'],'排除推荐书')
    check(run(card,dd.replace(isbn,'9780140328721'),fail=True) is None,'简介不能绕过异号检查')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))

"""Synthetic bookshop search / single-edition fixtures. Never visits a live site."""
import json
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
exe = root / 'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
isbn='9787539135601'
card='<li ddt-pit="1" id="p123456"><a name="itemlist-title" href="//product.dangdang.com/123456.html">图书</a><span class="search_book_author"><a name="itemlist-author">甲</a></span></li>'
store='<h1>测试书  甲 甲社 书店推荐</h1><span id="author">作者:<a>甲</a></span><span dd_name="出版社">出版社:<a>甲社</a></span><span>出版时间:2022年08月&nbsp;</span><ul class="key clearfix"><li>国际标准书号ISBN：'+isbn+'</li><li>是否套装：否</li></ul>售价：8.00'
jd='<li class="gl-item" data-sku="1234567"></li>'
item='<div class="sku-name">测试书</div><ul id="parameter2"><li>出版社：甲社</li><li>ISBN：'+isbn+'</li><li>出版时间：2022-08-01</li><li>页数：320</li></ul>推荐 ISBN：9780140328721'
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
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))

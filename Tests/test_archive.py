"""Integration tests against the compiled reader, using small synthetic archives."""
from pathlib import Path
import io
import json
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
EXECUTABLE = ROOT / 'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
# A tiny valid PNG. Structural tests do not require third-party Python modules.
import base64
PNG = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jrL8AAAAASUVORK5CYII=')

def run(path, mode='--inspect'):
    result = subprocess.run([str(EXECUTABLE), mode, str(path)], capture_output=True, text=True, timeout=30)
    return result.returncode, result.stdout, result.stderr

def write(path, files, method=zipfile.ZIP_DEFLATED):
    with zipfile.ZipFile(path, 'w', compression=method) as archive:
        for name, data in files:
            archive.writestr(name, data)

def main():
    passed = []
    with tempfile.TemporaryDirectory(prefix='uvz-lab-tests-') as folder:
        root = Path(folder)
        ordered = root / 'ordered.uvz'
        names = ['cov002.pdg', '000010.pdg', 'fow002.pdg', '!00002.pdg', 'leg001.pdg',
                 'cov001.pdg', '000002.pdg', 'att001.pdg', 'bok001.pdg', '!00001.pdg', 'fow001.pdg']
        write(ordered, [(f'书籍/{name}', PNG) for name in names] + [('书籍/Bookinfo.dat', '书名=中文测试\r\n作者=测试者'.encode('gb18030'))])
        code, out, err = run(ordered)
        assert code == 0, err
        result = json.loads(out)
        assert result['title'] == '中文测试', result
        expected = ['cov001.pdg', 'bok001.pdg', 'leg001.pdg', 'fow001.pdg', 'fow002.pdg', '!00001.pdg', '!00002.pdg', '000002.pdg', '000010.pdg', 'att001.pdg', 'cov002.pdg']
        assert [p['file'] for p in result['pages']] == expected
        passed.append('中文 UTF-8 文件名、GB18030 元数据与页面排序')

        underscore = root / 'underscore.zip'
        write(underscore, [('000010_0001.pdg', PNG), ('000002_9999.pdg', PNG)])
        code, out, err = run(underscore)
        assert code == 0, err
        assert [p['number'] for p in json.loads(out)['pages']] == [2, 10]
        passed.append('下划线后缀不干扰正文页序')

        contents_text = '第一章|01|1|0|6\r\n第一节|0101|2|0|6\r\n失效项|02|999|0|6\r\n'
        contents = root / 'contents.zip'
        write(contents, [('000001.pdg', PNG), ('000002.pdg', PNG), ('Bookcontents.dat', contents_text.encode('gb18030'))])
        code, out, err = run(contents)
        assert code == 0, err
        report = json.loads(out)
        assert report['chapters'] == [{'title': '第一章', 'page': 1, 'level': 0}, {'title': '第一节', 'page': 2, 'level': 1},
                                      {'title': '失效项', 'page': 0, 'level': 0}], report
        assert report['unresolvedTargets'] == [None, None, '999']
        assert '1 条' in report['contentsNotice'], report
        passed.append('明文电子目录的层级、页码对应与失效记录处理')

        compressed = root / 'compressed-contents.zip'
        compressed_data = b'SSCNTS' + bytes(34) + zlib.compress(contents_text.encode('gb18030'))
        write(compressed, [('000001.pdg', PNG), ('000002.pdg', PNG), ('Bookcontents.dat', compressed_data)])
        code, out, err = run(compressed)
        assert code == 0, err
        assert json.loads(out)['chapters'] == report['chapters']
        passed.append('SSCNTS 目录的 40 字节头与 zlib 解压')

        # Saving another title must round-trip old missing and ambiguous targets.
        edit = root / 'edit.json'
        rows = [dict(chapter) for chapter in report['chapters']]
        rows[0]['title'] = '校订标题'
        rows[-1]['unresolvedTarget'] = '999'
        edit.write_text(json.dumps({'chapters': rows, 'metadata': {}}, ensure_ascii=False))
        result = subprocess.run([str(EXECUTABLE), '--apply-draft', str(compressed), str(edit), '--contents-only'], capture_output=True, text=True)
        assert result.returncode == 0, result.stderr
        with zipfile.ZipFile(compressed) as archive:
            assert '失效项|02|999|0|6' in archive.read('Bookcontents.dat').decode()
        unchanged = compressed.read_bytes()
        rows[-1]['unresolvedTarget'] = '1000'
        edit.write_text(json.dumps({'chapters': rows, 'metadata': {}}, ensure_ascii=False))
        result = subprocess.run([str(EXECUTABLE), '--apply-draft', str(compressed), str(edit), '--contents-only'], capture_output=True, text=True)
        assert result.returncode != 0 and compressed.read_bytes() == unchanged, result.stderr
        passed.append('保存保留原失配页号并拒绝新失配页号，原件不被部分替换')

        editor_header = b'SSCNTS' + bytes(6) + b'Made by PdgCntEditor' + bytes(8)
        appendix = root / 'appendix.uvz'
        appendix_rows = '附录|01|1|0|8|\r\n年表|0101|1|0|8|\r\n后记|0102|2|0|8|\r\n'.encode('gb18030')
        def inspect_appendix(header=editor_header, extra=(), missing=False):
            pages = ['000001','att001'] + ([] if missing else ['att002']) + list(extra)
            toc = header + zlib.compress(appendix_rows) if header else appendix_rows
            write(appendix, [(name+'.pdg',PNG) for name in pages]+[('BookContents.dat',toc)])
            before = appendix.read_bytes()
            code,out,err=run(appendix)
            assert not code and before==appendix.read_bytes(),err
            return json.loads(out)
        for label,kwargs in [('无编辑器头',dict(header=b'')),('普通压缩头',dict(header=b'SSCNTS'+bytes(34))),
                             ('附录缺号',dict(missing=True)),('附录重号',dict(extra=['att0001']))]:
            assert inspect_appendix(**kwargs)['unresolvedTargets']==['bac1','bac1','bac2']
            passed.append(label+'不推断类型码 8')
        for back in ['cov002','bac002']:
            report8=inspect_appendix(extra=[back])
            assert report8['unresolvedTargets']==['bac1','bac1',None] and report8['chapters'][2]['page']==4
            passed.append(back+' 存在时保持整组封底语义')
        report8=inspect_appendix()
        assert [(r['level'],r['page']) for r in report8['chapters']]==[(0,2),(1,2),(1,3)]
        passed.append('PdgCntEditor 附录同页父子与第二个目标均唯一定位')
        plan=root/'appendix-move.json'
        plan.write_text(json.dumps([dict(page=2,group=6,number=3)]))
        subprocess.run([str(EXECUTABLE),'--correct-pages',appendix,plan],check=True,capture_output=True)
        report8=json.loads(run(appendix)[1])
        assert not any(report8['unresolvedTargets']) and [r['page'] for r in report8['chapters']]==[3,3,2]
        passed.append('附录重新编号后父子目标同步，其他附录目标不变')
        source_text = contents_text.replace('\r\n', '|\r\n').encode('gb18030')
        stream = zlib.compress(source_text)
        payload = [('000001.pdg', PNG), ('000002.pdg', PNG), ('BookInfo.dat', b'SS=12345678')]
        editor_contents = root / 'editor-contents.uvz'
        write(editor_contents, payload + [('BookContents.dat', editor_header + stream[:-4])])
        code, out, err = run(editor_contents)
        assert code == 0, err
        assert json.loads(out)['chapters'] == report['chapters']
        edit.write_text(json.dumps({'chapters': rows[:2] + [dict(rows[-1], unresolvedTarget='999')], 'metadata': {}}))
        result = subprocess.run([str(EXECUTABLE), '--apply-draft', str(editor_contents), str(edit), '--contents-only'], capture_output=True, text=True)
        assert result.returncode == 0, result.stderr
        code, out, err = run(editor_contents)
        assert code == 0 and json.loads(out)['chapters'][0]['title'] == '校订标题', (out, err)
        with zipfile.ZipFile(editor_contents) as archive:
            assert all(archive.read(name) == data for name, data in payload)
            assert [name for name in archive.namelist() if name.lower() == 'bookcontents.dat'] == ['Bookcontents.dat']
        passed.append('保留缺少 Adler-32 的完整 PdgCntEditor 目录，支持编辑、保存和回读')

        for name, data in [
            ('deflate-truncated', editor_header + stream[:-5]),
            ('wrong-adler', editor_header + stream[:-1] + bytes([stream[-1] ^ 1])),
            ('adler-truncated', editor_header + stream[:-2]),
            ('padded', editor_header + stream[:-4] + b'\x00'),
            ('unknown-producer', compressed_data[:-4]),
        ]:
            invalid = root / f'{name}.uvz'
            write(invalid, payload + [('Bookcontents.dat', data)])
            before = invalid.read_bytes()
            code, out, err = run(invalid)
            assert code == 0 and '未能读取' in json.loads(out)['contentsNotice'], (name, out, err)
            result = subprocess.run([str(EXECUTABLE), '--apply-draft', str(invalid), str(edit), '--contents-only'], capture_output=True, text=True)
            assert result.returncode != 0 and invalid.read_bytes() == before, (name, result.stderr)
        passed.append('拒绝损坏或截断的 SSCNTS，原目录字节保持不变')

        damaged = root / 'unreadable-contents.zip'
        write(damaged, [('000001.pdg', PNG), ('Bookcontents.dat', b'broken\r\n')])
        unchanged = damaged.read_bytes()
        edit.write_text(json.dumps({'chapters': [], 'metadata': {}}))
        result = subprocess.run([str(EXECUTABLE), '--apply-draft', str(damaged), str(edit), '--contents-only'], capture_output=True, text=True)
        assert result.returncode != 0 and damaged.read_bytes() == unchanged, result.stderr
        passed.append('无法解析的旧目录拒绝覆盖')


        multi = root / 'multi.zip'
        write(multi, [('a/000001.pdg', PNG), ('b/000002.pdg', PNG)])
        code, out, err = run(multi)
        assert code != 0 and '多个 PDG 文件夹' in err, (code, out, err)
        passed.append('多本书混装时明确拒绝')

        duplicate = root / 'duplicate.zip'
        write(duplicate, [('000001.pdg', PNG), ('000001.PDG', PNG)])
        code, out, err = run(duplicate)
        assert code != 0 and '重复页面' in err, (code, out, err)
        passed.append('大小写变体的重复页面被识别')

        truncated = root / 'truncated.zip'
        truncated.write_bytes(ordered.read_bytes()[:-10])
        code, out, err = run(truncated)
        assert code != 0 and '中央目录' in err, (code, out, err)
        passed.append('截断压缩包返回错误')

        corrupt = root / 'corrupt.zip'
        write(corrupt, [('000001.pdg', PNG)], zipfile.ZIP_STORED)
        data = bytearray(corrupt.read_bytes())
        start = 30 + struct.unpack_from('<H', data, 26)[0]
        data[start + 10] ^= 0x55
        corrupt.write_bytes(data)
        code, out, err = run(corrupt, '--verify')
        assert code != 0
        assert 'CRC' in json.loads(out)['failures'][0]['error']
        passed.append('受损页面通过 CRC 被拒绝')

        inconsistent = root / 'inconsistent.zip'
        write(inconsistent, [('000001.pdg', PNG)], zipfile.ZIP_STORED)
        data = bytearray(inconsistent.read_bytes()); data[30] ^= 1; inconsistent.write_bytes(data)
        code, out, err = run(inconsistent, '--verify')
        assert code != 0 and '文件名不一致' in json.loads(out)['failures'][0]['error']
        passed.append('本地页头与中央目录不一致时拒绝')

        encoded = root / 'encoded.zip'
        write(encoded, [('000001.pdg', b'HH' + b'\0' * 138)])
        code, out, err = run(encoded, '--verify')
        assert code != 0 and 'PDG' in json.loads(out)['failures'][0]['error']
        passed.append('无有效数据范围的 PDG 文件明确报错')

    print(json.dumps({'passed': len(passed), 'checks': passed}, ensure_ascii=False, indent=2))

if __name__ == '__main__':
    main()

import Foundation

/// One directory entry read from the book's detail page inside the reader's
/// own authenticated Zhejiang Library session. Depth is 0-based.
struct ZhejiangDirectoryRow: Equatable {
    let title: String
    let depth: Int
    let page: Int
}

struct ZhejiangDirectoryResult {
    let ssid: String
    let rows: [ZhejiangDirectoryRow]
    let text: String
}

/// Validates and normalizes directory rows without inventing pages or levels.
enum ZhejiangBookmarkCodec {
    static func ssid(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^[0-9]{8}$", options: .regularExpression) != nil else {
            throw ReaderFailure("请填写8位数字SS号。")
        }
        return value
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func rows(from payload: Any?) throws -> [ZhejiangDirectoryRow] {
        guard let root = payload as? [String: Any],
              let raw = root["rows"] as? [[String: Any]] else { return [] }
        var result: [ZhejiangDirectoryRow] = []
        for item in raw {
            guard let source = item["title"] as? String else { continue }
            var title = source
                .components(separatedBy: .controlCharacters).joined(separator: " ")
                .replacingOccurrences(of: "\u{00a0}", with: " ")
                .replacingOccurrences(of: "|", with: "｜")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            while let range = title.range(of: "[ \\t]{2,}", options: .regularExpression) {
                title.replaceSubrange(range, with: " ")
            }
            guard !title.isEmpty, title.count <= 200 else { continue }
            let depth = min(32, max(0, integer(item["depth"]) ?? 0))
            let page = min(99999, max(0, integer(item["page"]) ?? 0))
            if let last = result.last, last.title == title, last.page == page, last.depth == depth {
                continue
            }
            result.append(ZhejiangDirectoryRow(title: title, depth: depth, page: page))
            if result.count >= 3000 { break }
        }
        return result
    }

    /// Rebuilds the five-field bookmark record understood by
    /// `OnlineReferenceClient.directoryText`: title | path | page | reserved | type.
    static func archiveLines(_ rows: [ZhejiangDirectoryRow]) -> String {
        rows.map { row in
            let path = String(repeating: "01", count: row.depth + 1)
            let type = row.page > 0 ? 6 : 0
            return "\(row.title)|\(path)|\(row.page)|0|\(type)"
        }.joined(separator: "\n")
    }

    static func directoryText(_ rows: [ZhejiangDirectoryRow]) -> String {
        OnlineReferenceClient.directoryText(archiveLines(rows))
    }
}

extension CatalogPage {
    /// Reads visible table-of-contents entries from a book detail page. The
    /// script never logs in, submits forms, or follows links; it only reports
    /// what the reader's authorized session already displays.
    static let directory = #"""
    (() => {
      const visible = el => !!el && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden' && getComputedStyle(el).display !== 'none';
      const clean = s => (s || '').replace(/\u00a0/g, ' ').replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/[ \t]+/g, ' ').trim();
      if (!/\/bookDetail\.jsp$/i.test(location.pathname || '')) return {state: 'notdetail', rows: []};
      const bodyText = document.body ? (document.body.innerText || '') : '';
      if (/系统登录|请使用账号进行登录|会话已过期|登录已失效/.test(bodyText.slice(0, 800))) return {state: 'login', rows: []};
      if (/访问过于频繁|访问频繁|操作频繁|安全验证|请输入验证码|拖动滑块|访问异常|请完成验证/.test(bodyText.slice(0, 1500))) return {state: 'verify', rows: []};
      const noise = /^(?:首页|上一页|下一页|末页|返回|登录|注册|收藏|分享|购买|试读|阅读|目录|展开|收起|更多|相关推荐|图书详情|版权声明|帮助|客服)$/;
      const skipTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'SELECT', 'OPTION', 'TEXTAREA', 'INPUT', 'BUTTON']);
      const blockTags = ['LI', 'DD', 'DT', 'TR', 'P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'DIV'];
      const blockSel = blockTags.join(',').toLowerCase();
      const parseLine = (raw, allowBare) => {
        const text = clean(raw);
        if (!text || text.length > 240 || noise.test(text)) return null;
        const m = text.match(/^(.*?)[\s.．·…⋯\-—_]*([0-9]{1,5})\s*$/);
        if (m) {
          const title = clean(m[1]).replace(/[\s.．·…⋯\-—_]+$/, '');
          if (title.length >= 1 && title.length <= 200 && !/^[0-9]+$/.test(title)) return {title, page: Number(m[2])};
        }
        if (allowBare && /^(?:第[0-9０-９一二三四五六七八九十百千零〇两]+[章节篇部卷回集]|Chapter\s+\d+|(?:序|序言|前言|后记|跋|附录|参考文献|索引|致谢|绪论|导论|结语)(?:\s|$|：|:))/.test(text)) {
          return {title: text, page: 0};
        }
        return null;
      };
      const scanDoc = doc => {
        const root = doc.body;
        if (!root) return [];
        const isOurs = el => visible(el) && !skipTags.has(el.tagName) && !el.closest('script,style,noscript,select,option,textarea,button');
        const styleOf = el => {
          const view = doc.defaultView || window;
          const cs = view.getComputedStyle(el);
          return (parseFloat(cs.paddingLeft) || 0) + (parseFloat(cs.marginLeft) || 0);
        };
        const collectFrom = (container, allowBare) => {
          const blocks = Array.from(container.querySelectorAll(blockSel)).filter(el => {
            if (!isOurs(el)) return false;
            if (Array.from(el.children).some(child => blockTags.includes(child.tagName))) return false;
            return clean(el.innerText).length > 0;
          });
          const indents = blocks.map(styleOf);
          const positive = indents.filter(v => v > 0);
          const base = positive.length ? Math.min(...positive) : 0;
          const out = [];
          blocks.forEach((el, i) => {
            clean(el.innerText).split(/\n+/).forEach(line => {
              const parsed = parseLine(line, allowBare);
              if (!parsed) return;
              let depth = 0;
              if (indents[i] > 0) depth = Math.min(10, Math.max(0, Math.round((indents[i] - base) / 16)));
              let nesting = 0, p = el.parentElement;
              while (p && p !== container && nesting < 14) {
                if (/^(UL|OL|DL|TABLE|TBODY)$/.test(p.tagName)) nesting += 1;
                p = p.parentElement;
              }
              if (nesting > 0) depth = Math.max(depth, Math.min(10, nesting - 1));
              out.push({title: parsed.title, page: parsed.page, depth});
            });
          });
          return out;
        };
        const headingRe = /^(?:图书目录|本书目录|全书目录|目\s*录)$/;
        const headings = Array.from(root.querySelectorAll('h1,h2,h3,h4,h5,h6,dt,div,span,p,li,strong,b,td,th'))
          .filter(el => isOurs(el) && el.children.length <= 2 && headingRe.test(clean(el.innerText)));
        for (const h of headings) {
          let scope = h.parentElement;
          for (let up = 0; up < 4 && scope && scope !== root; up += 1) {
            if (scope.querySelectorAll('li,dd,tr,p,div').length >= 1) break;
            scope = scope.parentElement;
          }
          if (!scope) continue;
          const rows = collectFrom(scope, true).filter(r => !headingRe.test(r.title));
          if (rows.length) return rows;
        }
        const lists = Array.from(root.querySelectorAll('ol,ul,dl,table,tbody')).filter(el => isOurs(el) && !el.closest('nav,header,footer'));
        let best = [];
        for (const list of lists) {
          const rows = collectFrom(list, false).filter(r => r.page > 0);
          const distinct = new Set(rows.map(r => r.title + '\t' + r.page)).size;
          if (rows.length >= 4 && distinct >= 3 && rows.length > best.length) best = rows;
        }
        return best;
      };
      const docs = [document];
      for (const frame of document.querySelectorAll('iframe')) {
        if (!visible(frame)) continue;
        try { if (frame.contentDocument && frame.contentDocument.body) docs.push(frame.contentDocument); } catch (e) {}
      }
      let rows = [];
      for (const doc of docs) {
        rows = scanDoc(doc);
        if (rows.length) break;
      }
      const seen = new Set();
      rows = rows.filter(r => {
        const key = r.depth + '\t' + r.title + '\t' + r.page;
        if (seen.has(key)) return false;
        seen.add(key);
        return true;
      }).slice(0, 3000);
      return rows.length ? {state: 'directory', rows} : {state: 'none', rows: []};
    })()
    """#
}

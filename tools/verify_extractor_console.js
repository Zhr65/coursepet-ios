// ════════ 教务课表提取器 · 真实页面验证脚本 ════════
// 用法：在 iPhone Safari/Chrome 打开教务课表页并登录后，
//      把本文件全部内容粘到「网页检查器 Console」里回车。
//      （手机上可用 eruda 之类的控制台，或直接在电脑浏览器登录教务后粘）
// 这段代码与 App 内 JiaoWuWebView 执行的完全一致（从 School.swift 原样抽取）。
(function(){
  var RESULT = (function(){
      var CN_NUM = {'一':1,'二':2,'三':3,'四':4,'五':5,'六':6,'七':7,'八':8,'九':9};
      var CN_DAY = {'一':1,'二':2,'三':3,'四':4,'五':5,'六':6,'日':7};
      function cnNum(s){
        if (!s) return null;
        if (/^\d+$/.test(s)) return parseInt(s, 10);
        if (s === '十') return 10;
        if (s.length === 1) return CN_NUM[s] || null;
        if (s.indexOf('十') === 0) return 10 + (CN_NUM[s[1]] || 0);
        if (s.indexOf('十') === 1) return (CN_NUM[s[0]] || 0) * 10;
        if (s.indexOf('十') === 2) return (CN_NUM[s[0]] || 0) * 10 + (CN_NUM[s[2]] || 0);
        return null;
      }
      // 全角括号转半角：周次/节次行两种写法都见过
      function clean(s){ return (s || '').replace(/\s+/g, ' ').replace(/（/g, '(').replace(/）/g, ')').trim(); }
      function isWeek(line){ return /\d[\d,\-]*\s*周/.test(line); }
      // 地点行特征：金智教室一律带【】；个别只写 "xx楼xx室"
      function looksLikeLocation(line){
        return line.indexOf('【') >= 0 || /(室|楼|馆|场|校区|园区)/.test(line);
      }
      // 把单元格 DOM 拍平成文本行：<br> 与块级子元素都算换行（金智一格多课两种排法都见过）
      function cellLines(cell){
        var lines = [], cur = '';
        (function walk(node){
          for (var n = node.firstChild; n; n = n.nextSibling) {
            if (n.nodeType === 3) { cur += n.textContent; continue; }
            if (n.nodeType !== 1) continue;
            if (n.tagName === 'BR') { lines.push(cur); cur = ''; continue; }
            var isBlock = (n.tagName === 'DIV' || n.tagName === 'P' || n.tagName === 'LI');
            if (isBlock && cur.trim()) { lines.push(cur); cur = ''; }
            walk(n);
            if (isBlock && cur.trim()) { lines.push(cur); cur = ''; }
          }
        })(cell);
        if (cur.trim()) lines.push(cur);
        return lines.map(clean).filter(function(s){ return s.length > 0; });
      }
      // 单元格文本行 → 课程块 [{name, teacher, weekline, loc[]}]
      // 状态机：名称 → (教师：下一行即周次行时才存在) → 周次行 → 地点行(可多行)
      function parseBlocks(lines){
        var blocks = [];
        var i = 0;
        while (i < lines.length) {
          var name = lines[i];
          var j = i + 1;
          var teacher = '';
          if (j + 1 < lines.length && !isWeek(lines[j]) && isWeek(lines[j + 1])) {
            teacher = lines[j]; j += 1;
          }
          if (j >= lines.length || !isWeek(lines[j])) { i += 1; continue; }
          var weekline = lines[j];
          j += 1;
          var loc = [];
          while (j < lines.length && looksLikeLocation(lines[j])) { loc.push(lines[j]); j += 1; }
          if (name && !isWeek(name)) {
            blocks.push({ name: name, teacher: teacher, weekline: weekline, loc: loc });
          }
          i = j;
        }
        return blocks;
      }
      // 按 colspan/rowspan 建网格：备注行跨列、空单元格被 HTML 省略时列号都不错位
      function buildGrid(table){
        var grid = [];
        Array.from(table.querySelectorAll('tr')).forEach(function(tr, r){
          var col = 0;
          Array.from(tr.querySelectorAll('td,th')).forEach(function(cell){
            var rs = parseInt(cell.getAttribute('rowspan') || '1', 10) || 1;
            var cs = parseInt(cell.getAttribute('colspan') || '1', 10) || 1;
            while (grid[r] && grid[r][col]) col++;
            for (var dr = 0; dr < rs; dr++)
              for (var dc = 0; dc < cs; dc++){
                if (!grid[r + dr]) grid[r + dr] = [];
                grid[r + dr][col + dc] = cell;
              }
            col += cs;
          });
        });
        return grid;
      }
      // 「第a-b节」直接给区间；「第N大节」→ 2N-1,2N 节；「第N节」→ N 节
      function sectionPeriods(section){
        var s = section || '';
        var r = s.match(/第(\d+)\s*-\s*(\d+)节/);
        if (r) return [parseInt(r[1], 10), parseInt(r[2], 10)];
        var m = s.match(/第([一二三四五六七八九十\d]+)大?节/);
        if (!m) return null;
        var n = cnNum(m[1]);
        if (!n) return null;
        return s.indexOf('大节') >= 0 ? [2 * n - 1, 2 * n] : [n, n];
      }
      // CAS 登录页检测：Apereo CAS 标准表单 id，兜底「密码框 + 验证码文案」
      function isCasDoc(doc){
        if (doc.getElementById('fm1') || doc.getElementById('casLoginForm')) return true;
        var pwd = doc.querySelector('input[type="password"]');
        if (pwd) {
          var t = (doc.body && doc.body.innerText) || '';
          if (t.indexOf('验证码') >= 0) return true;
        }
        return false;
      }
      // 周次下拉当前值：找 options 里含「第N周」的下拉，取选中项数字；全周视图返回 null
      function weekContextOf(doc){
        var sels = doc.querySelectorAll('select');
        for (var i = 0; i < sels.length; i++) {
          var sel = sels[i];
          if (!sel.options || sel.options.length < 2) continue;
          var hasWeek = false;
          for (var j = 0; j < sel.options.length; j++) {
            if (/^第\d+周$/.test((sel.options[j].text || '').replace(/\s/g, ''))) { hasWeek = true; break; }
          }
          if (!hasWeek) continue;
          var cur = sel.options[sel.selectedIndex];
          if (!cur) continue;
          var m = (cur.text || '').replace(/\s/g, '').match(/(\d+)/);
          if (m) return parseInt(m[1], 10);
        }
        return null;
      }
      function scanDoc(doc){
        var out = { courses: [], tables: 0, header: false, sections: 0 };
        var tables = Array.from(doc.querySelectorAll('table'));
        out.tables = tables.length;
        // 找网格表：某一行同时含 星期一 和 星期日（排除下方「无课表课程」等附表）
        var gridTable = null, headerRowIdx = -1;
        for (var ti = 0; ti < tables.length && !gridTable; ti++) {
          var trs = Array.from(tables[ti].querySelectorAll('tr'));
          for (var hi = 0; hi < trs.length; hi++) {
            var t = (trs[hi].textContent || '').replace(/\s/g, '');
            if (t.indexOf('星期一') >= 0 && t.indexOf('星期日') >= 0) {
              gridTable = tables[ti]; headerRowIdx = hi; break;
            }
          }
        }
        if (!gridTable) return out;
        out.header = true;
        var grid = buildGrid(gridTable);
        var colDay = {};
        (grid[headerRowIdx] || []).forEach(function(cell, col){
          if (!cell) return;
          var m = clean(cell.textContent).match(/星期([一二三四五六日])/);
          if (m) colDay[col] = CN_DAY[m[1]];
        });
        function parseWeekSpec(spec){
          var weeks = [];
          spec.split(',').forEach(function(part){
            part = part.trim();
            var r = part.match(/^(\d+)\s*-\s*(\d+)$/);
            if (r) { var a = +r[1], b = +r[2]; for (var i = a; i <= b; i++) weeks.push(i); }
            else if (/^\d+$/.test(part)) weeks.push(+part);
          });
          return weeks;
        }
        for (var r = headerRowIdx + 1; r < grid.length; r++) {
          var row = grid[r] || [];
          var section = row[0] ? clean(row[0].textContent).replace(/\s/g, '') : '';
          // 放宽：行首列只要含「第…节」就算节次行（兼容带时间的「第一大节 08:00-09:40」）
          if (!/第.+节/.test(section)) continue;
          var per = sectionPeriods(section);
          if (!per) continue;
          out.sections++;
          var seenCells = [];   // colspan 单元格在网格里占多列，只认第一个列号
          Object.keys(colDay).forEach(function(colStr){
            var col = parseInt(colStr, 10);
            var cell = row[col];
            if (!cell || seenCells.indexOf(cell) >= 0) return;
            seenCells.push(cell);
            parseBlocks(cellLines(cell)).forEach(function(b){
              var name = b.name.replace(/^备注[:：]\s*/, '').trim();
              if (!name) return;
              var weeks = parseWeekSpec((b.weekline.match(/([\d,\-]+)\s*周/) || [null, ''])[1] || '');
              var pm = b.weekline.match(/\((\d+)\s*-\s*(\d+)节\)/);
              var sp = pm ? +pm[1] : null, ep = pm ? +pm[2] : null;
              if (sp === null) { sp = per[0]; ep = per[1]; }
              if (!weeks.length) return;
              var parity = 'both';
              if (weeks.every(function(w){ return w % 2 === 1; })) parity = 'single';
              else if (weeks.every(function(w){ return w % 2 === 0; })) parity = 'double';
              out.courses.push({
                name: name,
                teacher: b.teacher,
                location: b.loc.join(' ').trim(),
                day: colDay[col],
                startWeek: Math.min.apply(null, weeks),
                endWeek: Math.max.apply(null, weeks),
                parity: parity,
                startPeriod: sp, endPeriod: ep || sp
              });
            });
          });
        }
        return out;
      }
      // 顶层找不到网格表 → 递归 iframe/frame（同源才能读 contentDocument，跨域静默跳过）
      var res = scanDoc(document);
      if (!res.header) {
        var fr = document.querySelectorAll('iframe,frame');
        for (var fi = 0; fi < fr.length; fi++) {
          var fdoc = null;
          try { fdoc = fr[fi].contentDocument; } catch (e) { fdoc = null; }
          if (!fdoc) continue;
          var r2 = scanDoc(fdoc);
          if (r2.header) { res = r2; break; }
        }
      }
      // 周次上下文：页面切到第 N 周时，可见课块即该周真实课表 → parity 强制按 N 奇偶
      var wk = weekContextOf(document);
      if (wk) {
        res.courses.forEach(function(c){
          c.parity = (wk % 2 === 1) ? 'single' : 'double';
        });
      }
      var diag = { tables: res.tables, header: res.header, sections: res.sections, week: wk, cas: isCasDoc(document) };
      return JSON.stringify({ courses: res.courses, diag: diag });
    })()
  ;
  try { window.__COURSEPET_EXTRACT__ = RESULT; } catch(_) {}
  return RESULT;
})();

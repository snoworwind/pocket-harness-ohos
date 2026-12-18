const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const ts = require('typescript');
const source = fs.readFileSync('entry/src/main/ets/pages/TerminalSelection.ts', 'utf8');
const api = {};
require('node:vm').runInNewContext(ts.transpile(source, { target: ts.ScriptTarget.ES2020,
  module: ts.ModuleKind.CommonJS }), { exports: api });

function grid(cols, ...lines) {
  const buf = new ArrayBuffer(cols * lines.length * 16);
  const view = new DataView(buf);
  lines.forEach((line, row) => {
    let i = row * cols;
    if (Array.isArray(line)) {
      view.setUint8(i * 16 + 14, 1);
      line = line[0];
    }
    for (const ch of line) {
      const width = ch === '中' ? 2 : 1;
      view.setUint32(i * 16, ch.codePointAt(0), true);
      view.setUint8(i * 16 + 13, width);
      i += width;
    }
  });
  return new api.TerminalSelection(buf, cols, 16);
}

test('wrapped paths join across rows, unlike an equally full hard newline', () => {
  const s = grid(5, ['git /'], ['abcde'], 'f.txt', 'other');
  s.word(7);
  assert.equal(s.text(), '/abcdef.txt');
  s.expand(false);
  assert.equal(s.text(), 'git /abcdef.txt');
  s.expand(true);
  assert.equal(s.text(), 'git /abcdef.txt\nother');
});

test('retain spaces at a soft break and stop at a partial selection', () => {
  const s = grid(4, ['abc '], ' def');
  s.word(1);
  s.move(6);
  assert.equal(s.text(), 'abc  de');
});

test('a wide glyph pushed to the next row does not insert a spacer', () => {
  const s = grid(4, ['abc'], '中d');
  for (const index of [1, 4]) {
    s.word(index);
    assert.equal(s.text(), 'abc中d');
  }
});

test('long press selects a path; both ends move independently', () => {
  const s = grid(16, 'cd /a/b.sh &&');
  s.word(6);
  assert.equal(s.text(), '/a/b.sh');
  s.left = true;
  s.move(6);
  assert.equal(s.text(), 'b.sh');
  s.left = false;
  s.move(7);
  assert.equal(s.text(), 'b.');
});

test('dragging through the opposite handle preserves the fixed character', () => {
  const s = grid(5, 'abc', 'def');
  s.word(1);
  s.left = true;
  s.move(6);
  assert.equal(s.text(), 'c\nde');
  assert.equal(s.left, false);
  s.move(0);
  assert.equal(s.text(), 'abc');
  assert.equal(s.left, true);
});

test('fine adjustment skips continuation cells and clamps at the screen edges', () => {
  const s = grid(4, 'a中b');
  s.word(2);
  s.step(-1);
  assert.equal(s.text(), 'a中');
  s.step(-1);
  s.step(-1);
  assert.equal(s.text(), 'a');
  for (let i = 0; i < 3; i++) s.step(1);
  assert.equal(s.text(), 'a中b');
});

test('whole rows and screen omit trailing spaces but preserve indentation', () => {
  const s = grid(6, ' a b ', '', '  中', '');
  s.word(3);
  s.expand(false);
  assert.equal(s.text(), ' a b');
  s.expand(true);
  assert.equal(s.text(), ' a b\n\n  中');
});

test('manual selection spanning space-filled rows drops only trailing padding', () => {
  const s = grid(80, 'git  status'.padEnd(80), ' '.repeat(80), '  中   ', ' '.repeat(80));
  s.word(0);
  s.move(319);
  assert.equal(s.text(), 'git  status\n\n  中');
  s.expand(true);
  assert.equal(s.end, 162);
  s.word(85);
  s.expand(false);
  assert.equal(s.text(), '');
});

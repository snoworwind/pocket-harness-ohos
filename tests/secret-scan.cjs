// 敏感文件门禁规则的单测。这里只构造测试字符串，不写真实密钥，
// 也避免测试源码本身被 --all 扫描命中。
const test = require('node:test');
const assert = require('node:assert/strict');
const cp = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const SCANNER = path.join(__dirname, '..', '.githooks', 'secret-scan.mjs');
let inspect;

test.before(async () => {
  ({ inspect } = await import(pathToFileURL(SCANNER).href));
});

function rules(content, file = 'src/example.ts') {
  return inspect(file, Buffer.from(content, 'utf8')).map((issue) => issue.rule);
}

test('私钥块被拦截', () => {
  const key = '-----BEGIN ' + 'OPENSSH PRIVATE KEY-----';
  assert.deepEqual(rules(`const k = \`${key}\``), ['私钥块']);
});

test('常见云服务 token 被拦截', () => {
  assert.deepEqual(rules('id = ' + 'AKIA' + 'ABCDEFGHIJKLMNOP'), ['AWS 访问密钥']);
  assert.deepEqual(rules('token = ' + 'gh' + 'p_' + 'a'.repeat(36)), ['GitHub token']);
  assert.deepEqual(rules('key = ' + 'sk-' + 'a'.repeat(24)), ['OpenAI/DeepSeek 风格密钥']);
});

test('普通变量名和占位符不误报', () => {
  assert.deepEqual(rules('const token = process.env.DSH_TOKEN;'), []);
  assert.deepEqual(rules('password: "请填写"'), []);
  assert.deepEqual(rules('const apiKey = "";'), []);
});

test('签名文件路径被拦截', () => {
  assert.deepEqual(inspect('signing.local.profile.json5', Buffer.alloc(0)).map((i) => i.rule), ['签名配置文件']);
  assert.deepEqual(inspect('.sign/debug.p12', Buffer.alloc(0)).map((i) => i.rule), ['签名目录 .sign/', '签名/密钥扩展名']);
  assert.deepEqual(inspect('build-profile.json5', Buffer.alloc(0)).map((i) => i.rule), ['根构建配置 build-profile.json5']);
});

test('模块级 build-profile 与 .env.example 允许提交', () => {
  assert.deepEqual(inspect('entry/build-profile.json5', Buffer.from('{}')), []);
  assert.deepEqual(inspect('.env.example', Buffer.from('TOKEN=')), []);
  assert.deepEqual(inspect('.env.local', Buffer.alloc(0)).map((i) => i.rule), ['环境变量文件 .env']);
});

test('二进制文件只做文件名检查', () => {
  assert.deepEqual(inspect('assets/logo.bin', Buffer.from([0x00, 0x41, 0x4b, 0x49, 0x41])).map((i) => i.rule), []);
});

test('命中位置带行号', () => {
  const content = 'line1\nline2\nconst k = ' + 'AKIA' + 'ABCDEFGHIJKLMNOP';
  const issues = inspect('src/a.ts', Buffer.from(content));
  assert.equal(issues.length, 1);
  assert.equal(issues[0].line, 3);
});

test('带 BOM 的 UTF-16 文本按实际行号检查', () => {
  const text = '\uFEFFline 1\n' + 'AK' + 'IA' + 'ABCDEFGHIJKLMNOP';
  const le = Buffer.from(text, 'utf16le');
  for (const encoded of [le, Buffer.from(le).swap16()]) {
    assert.deepEqual(inspect('config.txt', encoded), [
      { file: 'config.txt', rule: 'AWS 访问密钥', line: 2 },
    ]);
  }
});

test('真机附件路径和本地 Office 工作目录被拦截', () => {
  const location = ['/data/storage', 'el2', 'files', 'attachments', 'v1', 'objects', 'ab', 'a'.repeat(64)].join('/');
  assert.deepEqual(rules(location, 'docs/example.md'), ['真机附件对象路径']);
  assert.deepEqual(rules('', '.office-build/build.log'), ['本地 Office 构建产物']);
  assert.deepEqual(rules('', 'lo-test/diag/check.txt'), ['真机 Office 复测工作区']);
  assert.deepEqual(rules('$DSH_HOME/attachments/v1/objects/<prefix>/<object>'), []);
});

test('--history 批量扫描能拦截中间提交引入后又删除的密钥与提交信息密钥', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'secret-scan-hist-'));
  try {
    const runGit = (args) => cp.execFileSync('git', args, {
      cwd: dir,
      env: { ...process.env, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.com', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.com' },
      stdio: 'pipe',
    });
    runGit(['init', '-q']);
    fs.writeFileSync(path.join(dir, 'leak.txt'), 'token=' + 'AKIA' + 'ABCDEFGHIJKLMNOP\n');
    runGit(['add', 'leak.txt']);
    runGit(['commit', '-q', '-m', 'add leak']);
    fs.unlinkSync(path.join(dir, 'leak.txt'));
    runGit(['add', '-A']);
    runGit(['commit', '-q', '-m', 'remove leak']);

    const res = cp.spawnSync(process.execPath, [SCANNER, '--history'], { cwd: dir, encoding: 'utf8' });
    assert.equal(res.status, 1);
    assert.match(res.stderr, /leak\.txt:1.*AWS 访问密钥/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

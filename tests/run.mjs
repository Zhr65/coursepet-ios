// CoursePet 自动化测试平台 —— 统一入口
// 分层：
//   1) Web 原型逻辑（prototype/tests）
//   2) iOS 内嵌 JS 抽取器（tests/test_xjit_extractor）
//   3) 后端纯逻辑单测（tests/test_backend_logic.py，无 DB/网络）
//   4) Swift 静态检查（括号平衡 / Dictionary-ForEach 类型风险）
//   5) 契约检查（前后端字段一致性、API 路径存在性）
// 用法：node tests/run.mjs  （在仓库根目录执行）
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
let failed = 0;

function run(label, cwd, cmd, args) {
  const r = spawnSync(cmd, args, { cwd, stdio: 'inherit' });
  if (r.status !== 0) {
    failed++;
    console.error(`✘ ${label} 失败（exit ${r.status}）`);
  }
}

console.log('══ CoursePet 自动化测试平台 ══\n');

console.log('── 1. Web 原型逻辑 ──');
run('prototype', join(root, 'prototype'), process.execPath, ['tests/run.mjs']);

console.log('\n── 2. iOS 内嵌 JS 课表抽取器 ──');
run('xjit-extractor', root, process.execPath, ['tests/test_xjit_extractor.mjs']);

console.log('\n── 3. 后端纯逻辑单测（课表周次/流式协议/契约）──');
const PY = process.env.COURSEPET_PY || 'python3';
run('backend-logic', root, PY, ['tests/test_backend_logic.py']);

console.log('\n── 4. Swift 静态检查 ──');
run('swift-balance', root, PY, ['tools/swift_balance.py']);
run('swift-type-risks', root, PY, ['tools/swift_type_risks.py']);

console.log('\n── 5. 前后端契约检查 ──');
run('contract', root, PY, ['tests/test_contract.py']);

console.log('\n── 6. iOS 16.1 兼容性检查 ──');
run('compatibility', root, PY, ['tests/test_compatibility.py']);

if (failed) {
  console.error(`\n✘ ${failed} 组测试失败`);
  process.exit(1);
}
console.log('\n✔ 全部测试通过');

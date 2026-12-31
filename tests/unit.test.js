'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
const firstScript = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]).find(x => x.includes('TripSplit'));
const sandbox = {window: {}, console};
vm.createContext(sandbox);
vm.runInContext(firstScript, sandbox);
const T = sandbox.window.TripSplit;
const plain = x => JSON.parse(JSON.stringify(x));
assert.ok(T, 'TripSplit pure logic exposed');

const M = [
  {id:'m1', name:'Max'}, {id:'m2', name:'小明'},
  {id:'m3', name:'小華'}, {id:'m4', name:'阿玲'}];
function mockDay() {
  const expenses = [
    {id:'e1', date:'2026-12-30', title:'早餐店', total:480, payer_id:'m1', mode:'equal'},
    {id:'e2', date:'2026-12-30', title:'景點門票', total:800, payer_id:'m2', mode:'equal'},
    {id:'e3', date:'2026-12-30', title:'午餐火鍋', total:2400, payer_id:'m3', mode:'mixed', shared_amount:2000},
    {id:'e4', date:'2026-12-30', title:'咖啡店', total:560, payer_id:'m4', mode:'individual'},
    {id:'e5', date:'2026-12-30', title:'住宿', total:4200, payer_id:'m2', mode:'individual'}];
  const P = (expense_id, member_id, amount, extra_amount=null) =>
    ({expense_id, member_id, amount, extra_amount});
  const participants = [
    ...M.map(m => P('e1', m.id, 120)),
    ...M.map(m => P('e2', m.id, 200)),
    P('e3','m1',500,150), P('e3','m2',500,100), P('e3','m3',500,80), P('e3','m4',500,70),
    P('e4','m1',160), P('e4','m2',140), P('e4','m3',130), P('e4','m4',130),
    P('e5','m1',1200), P('e5','m2',1000), P('e5','m3',1000), P('e5','m4',1000)];
  return {expenses, participants};
}

test('equal split with remainder to chosen member', () => {
  assert.deepStrictEqual(plain(T.splitEqual(1000, ['a','b','c'], 'a')), {a:334, b:333, c:333});
  assert.deepStrictEqual(plain(T.splitEqual(1000, ['a','b','c'], 'c')), {a:333, b:333, c:334});
  assert.deepStrictEqual(plain(T.splitEqual(480, ['a','b','c','d'], 'a')),
    {a:120, b:120, c:120, d:120});
  assert.deepStrictEqual(plain(T.splitEqual(0, ['a','b'], 'a')), {a:0, b:0});
});

test('individual: null is pending, 0 is filled', () => {
  const e = {mode:'individual', total:650};
  let st = T.expenseStatus(e, [{amount:650}, {amount:null}]);
  assert.strictEqual(st.state, 'pending');
  assert.strictEqual(st.unfilled, 1);
  st = T.expenseStatus(e, [{amount:650}, {amount:0}]);
  assert.strictEqual(st.state, 'complete');
});

test('mixed: shared share + extra, extra null pending, extra 0 filled', () => {
  const e = {mode:'mixed', total:2400, shared_amount:2000};
  const parts = [
    {amount:500, extra_amount:150}, {amount:500, extra_amount:100},
    {amount:500, extra_amount:80}, {amount:500, extra_amount:null}];
  assert.strictEqual(T.expenseStatus(e, parts).state, 'pending');
  parts[3].extra_amount = 70;
  const st = T.expenseStatus(e, parts);
  assert.strictEqual(st.state, 'complete');
  assert.strictEqual(st.filledSum, 2400);
  parts[3].extra_amount = 0;
  assert.strictEqual(T.expenseStatus({...e, total:2330}, parts).state, 'complete');
});

test('mismatch: diff shown, never auto-split, excluded from settlement', () => {
  const e = {id:'x', date:'2026-12-30', title:'晚餐', total:2850, payer_id:'m1', mode:'individual'};
  const parts = M.map((m,i) => ({expense_id:'x', member_id:m.id,
    amount:[850,700,650,500][i], extra_amount:null}));
  const st = T.expenseStatus(e, parts);
  assert.strictEqual(st.state, 'mismatch');
  assert.strictEqual(st.diff, 150);
  const over = T.expenseStatus(e, parts.map(p => ({...p, amount:p.amount + 100})));
  assert.strictEqual(over.diff, -250);
  const s = T.computeSettlement(M, [e], parts);
  assert.strictEqual(s.total, 0);
  assert.strictEqual(s.incompleteCount, 1);
  assert.strictEqual(s.transfers.length, 0);
});

test('mock day overview: total 8440 and per-person due/paid', () => {
  const {expenses, participants} = mockDay();
  const s = T.computeSettlement(M, expenses, participants);
  assert.strictEqual(s.total, 8440);
  assert.strictEqual(s.completed, 5);
  const due = Object.fromEntries(s.per.map(p => [p.name, p.due]));
  assert.deepStrictEqual(due, {'Max':2330, '小明':2060, '小華':2030, '阿玲':2020});
  const paid = Object.fromEntries(s.per.map(p => [p.name, p.paid]));
  assert.deepStrictEqual(paid, {'Max':480, '小明':5000, '小華':2400, '阿玲':560});
});

test('settlement minimal transfers settle all balances', () => {
  const {expenses, participants} = mockDay();
  const s = T.computeSettlement(M, expenses, participants);
  assert.deepStrictEqual(plain(s.transfers.map(t => [t.from, t.to, t.amount])), [
    ['Max','小明',1850], ['阿玲','小明',1090], ['阿玲','小華',370]]);
  const bal = Object.fromEntries(s.per.map(p => [p.name, p.balance]));
  for (const t of s.transfers) { bal[t.from] += t.amount; bal[t.to] -= t.amount; }
  assert.deepStrictEqual(bal, {'Max':0, '小明':0, '小華':0, '阿玲':0});
});

test('copy text has totals/transfers/incomplete and no token', () => {
  const {expenses, participants} = mockDay();
  expenses.push({id:'e6', date:'2026-12-30', title:'夜市', total:300, payer_id:'m1', mode:'individual'});
  participants.push({expense_id:'e6', member_id:'m1', amount:100, extra_amount:null},
    {expense_id:'e6', member_id:'m2', amount:null, extra_amount:null});
  const s = T.computeSettlement(M, expenses, participants);
  const text = T.buildCopyText('宜蘭出遊', s);
  assert.match(text, /Max：應付 \$2,330/);
  assert.match(text, /Max → 小明 \$1,850/);
  assert.match(text, /尚未完成/);
  assert.match(text, /夜市/);
  assert.doesNotMatch(text, /[?&]t=|token/i);
  const withPay = T.buildCopyText('宜蘭出遊', s, {m2:'玉山 808 1234567890'});
  assert.match(withPay, /Max → 小明 \$1,850（收款：玉山 808 1234567890）/);
  const remind = T.buildReminderText('宜蘭出遊', expenses, participants, M);
  assert.match(remind, /夜市.*小明 還沒填/);
  assert.doesNotMatch(remind, /[?&]t=|token/i);
});

test('OCR parser: 合計 line, commas, shop, Gregorian date', () => {
  const r = T.parseReceiptText(
    '海鮮餐廳\n2026/12/30 19:20\n烤魚 1,200\n小計 2,700\n服務費 150\n合計 2,850\n謝謝光臨');
  assert.strictEqual(r.total, 2850);
  assert.strictEqual(r.date, '2026-12-30');
  assert.strictEqual(r.shop, '海鮮餐廳');
});

test('OCR parser: TOTAL line and ROC date, fullwidth digits', () => {
  const r = T.parseReceiptText('民國115年12月30日\n咖啡店\n拿鐵 １６０\nTOTAL ５６０');
  assert.strictEqual(r.total, 560);
  assert.strictEqual(r.date, '2026-12-30');
});

test('OCR parser: 應付金額 and fallback largest amount', () => {
  assert.strictEqual(T.parseReceiptText('門票\n應付金額：800').total, 800);
  assert.strictEqual(T.parseReceiptText('停車費 100\n找零 900').total, 900);
  assert.strictEqual(T.parseReceiptText('').total, null);
});

test('setup.sql static review: isolation, RLS, grants, hash seed', () => {
  const sql = fs.readFileSync(path.join(root, 'setup.sql'), 'utf8');
  const tables = [...sql.matchAll(/create table if not exists public\.(\w+)/g)].map(m => m[1]);
  assert.deepStrictEqual(tables.sort(),
    ['trip_admin','trip_expenses','trip_history','trip_members','trip_participants',
     'trip_receipts','trip_stops','trips'].sort());
  assert.strictEqual((sql.match(/enable row level security/g) || []).length, 8);
  assert.doesNotMatch(sql, /create policy/i);
  assert.doesNotMatch(sql, /grant\s+(select|insert|update|delete|all)\s+on\s+(table\s+)?public\./i);
  assert.match(sql, /grant execute on function/);
  assert.doesNotMatch(sql, /service_role/i);
  assert.doesNotMatch(sql, /__ADMIN_HASH__/);
  assert.match(sql, /insert into public\.trip_admin \(id, token_hash\) values \(1, '[0-9a-f]{64}'\)/);
  for (const fn of ['trip_whoami','trip_admin_list_trips','trip_admin_create_trip',
    'trip_admin_update_trip','trip_admin_delete_trip','trip_admin_add_member',
    'trip_admin_regenerate_member','trip_admin_deactivate_member','trip_admin_add_self','trip_get_trip',
    'trip_create_expense','trip_update_expense','trip_delete_expense',
    'trip_update_my_amount','trip_add_receipt','trip_get_receipt',
    'trip_delete_receipt','trip_resolve_difference']) {
    assert.match(sql, new RegExp('create or replace function public\\.' + fn + '\\b'), fn);
  }
  // no writes to pre-existing (non-trip) tables
  assert.doesNotMatch(sql, /(insert into|update|delete from|alter table|drop table)\s+public\.(?!trip|trips\b)/i);
  // regression (live 2026-12-30): create-expense history must not reference the
  // unassigned v_old record; old values go through scalar vars initialized null
  assert.doesNotMatch(sql, /else v_old\.(total|mode) end/);
  assert.match(sql, /v_old_total int := null; v_old_mode text := null;/);
  // regression (live 2026-12-30): delete-trip must remove receipts before members
  assert.ok(sql.indexOf('delete from public.trip_receipts') <
            sql.indexOf('delete from public.trip_members where trip_id'),
            'delete trip FK-safe order');
});

test('index.html: version badge, no service key, token cleaned from URL', () => {
  assert.match(html, /v1\.24 · 2026-12-31/);
  assert.doesNotMatch(html, /service_role/i);
  assert.match(html, /sb_publishable_/);
  assert.match(html, /history\.replaceState/);
  assert.match(html, /tesseract\.js@5\.1\.0/);
  assert.match(html, /class="bottombar/); // 下欄只留綠色新增按鈕
  assert.match(html, /class="tabs/); // 總覽/結算/成員在上方切換
  assert.match(html, /toggle-new-trip/); // 建立新旅程收進綠色按鈕
  assert.match(html, /add-self/); // 管理者自動是成員，不用另外填自己
  assert.match(html, /renderManage/); // 旅程管理獨立管理頁，不跟成員混
  assert.match(html, /S\.tab === 'overview'\) h \+= '<div class="bottombar/); // 新增支出只在總覽頁
  assert.doesNotMatch(html, /在這天新增支出/); // 不跟下欄新增重複
  assert.match(html, /給他專屬連結/);
  assert.match(html, /填寫金額/); assert.doesNotMatch(html, /待我填寫/); assert.match(html, /自己輸入負擔金額/); assert.match(html, /card pending/); assert.match(html, /加入桌面/); assert.match(html, /data-ocr-item/); assert.ok(T.parseOcrItems('牛肉麵 180\n滷蛋 20\n合計 200').length === 2); assert.match(html, /beforeinstallprompt/); assert.match(html, /x-safari-https/); assert.match(html, /intent:\/\//); assert.match(html, /browserGate/); assert.match(html, /manifest\.json/); assert.doesNotMatch(html, /我沒參與/); assert.doesNotMatch(html, /你負擔多少/); assert.doesNotMatch(html, /填完就消失/); assert.doesNotMatch(html, /平分我那份/);
  assert.doesNotMatch(html, /複製提醒文字/); assert.doesNotMatch(html, /<label>項目<\/label>/); assert.doesNotMatch(html, /fDate/); assert.doesNotMatch(html, /筆還沒完成/); assert.match(html, /<label>地點<\/label>/); assert.match(html, /tripDateDefault/); assert.doesNotMatch(html, /fCategory/); assert.doesNotMatch(html, /<label>類別<\/label>/); assert.doesNotMatch(html, /fRemainder/); assert.doesNotMatch(html, /settlement:結算/); assert.doesNotMatch(html, /manage:管理/); assert.doesNotMatch(html, /data-act="filter"/); assert.match(html, /我的收款資訊/);
  assert.match(html, /mode: expense \? expense\.mode : 'equal'/); assert.match(html, /停用此成員/); assert.doesNotMatch(html, />產生新連結</);
  assert.ok(fs.existsSync(path.join(root, '.gitignore')));
  assert.match(fs.readFileSync(path.join(root, '.gitignore'), 'utf8'), /ADMIN_LINK\.txt/);
});

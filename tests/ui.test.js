'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
let JSDOM;
try { ({JSDOM} = require('jsdom')); }
catch (e) {
  ({JSDOM} = require('/home/hatch/workspace/construction-camera/tests/node_modules/jsdom'));
}
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
const sleep = ms => new Promise(r => setTimeout(r, ms));

const MEMBERS = [
  {id:'m1', name:'Max', active:true, sort:1}, {id:'m2', name:'小明', active:true, sort:2},
  {id:'m3', name:'小華', active:true, sort:3}, {id:'m4', name:'阿玲', active:true, sort:4}];

function fixture() {
  const E = (id,time,title,total,payer_id,mode,extra={}) => Object.assign({
    id, trip_id:'t1', stop_id:'s-'+id, date:'2026-12-30', time, title,
    category:'餐飲', total, payer_id, creator_id:payer_id, mode,
    shared_amount: mode==='mixed'?2000:(mode==='equal'?total:null),
    remainder_member_id:payer_id, no_receipt:false, note:'', deleted:false}, extra);
  const expenses = [
    E('e1','08:30:00','早餐店',480,'m1','equal'),
    E('e2','10:00:00','景點門票',800,'m2','equal'),
    E('e3','12:30:00','午餐火鍋',2400,'m3','mixed'),
    E('e4','15:00:00','咖啡店',560,'m4','individual'),
    E('e5','20:00:00','住宿',4200,'m2','individual')];
  const P = (expense_id, member_id, amount, extra_amount=null) =>
    ({expense_id, member_id, amount, extra_amount, filled_at:null, updated_by:null});
  const participants = [
    ...MEMBERS.map(m => P('e1', m.id, 120)),
    ...MEMBERS.map(m => P('e2', m.id, 200)),
    P('e3','m1',500,150), P('e3','m2',500,100), P('e3','m3',500,80), P('e3','m4',500,70),
    P('e4','m1',160), P('e4','m2',140), P('e4','m3',130), P('e4','m4',130),
    P('e5','m1',1200), P('e5','m2',1000), P('e5','m3',1000), P('e5','m4',1000)];
  return {
    me:{role:'member', member_id:'m1', trip_id:'t1', member_name:'Max'},
    trip:{id:'t1', name:'宜蘭出遊', start_date:'2026-12-30', end_date:null,
      locked:false, archived:false},
    members: JSON.parse(JSON.stringify(MEMBERS)),
    stops: expenses.map(e => ({id:'s-'+e.id, trip_id:'t1', date:e.date,
      time:e.time, name:e.title})),
    expenses, participants,
    receipts:[{id:'r1', expense_id:'e1', mime:'image/jpeg', width:800, height:600,
      size_bytes:1000, uploaded_by:'m1', created_at:'2026-12-30T00:00:00Z'}],
    history:[]};
}

function makeApp(data) {
  const calls = [];
  let copied = null;
  const dom = new JSDOM(html, {
    url:'https://example.github.io/trip-split/?t=MEMBER-TOKEN-1234567890',
    runScripts:'dangerously', pretendToBeVisual:true,
    beforeParse(window) {
      window.alert = msg => { window.__lastAlert = String(msg); };
      window.confirm = () => true;
      try { Object.defineProperty(window, 'crypto', {value: globalThis.crypto}); } catch (e) {}
      window.TextEncoder = require('util').TextEncoder;
      Object.defineProperty(window.navigator, 'clipboard', {value:{
        writeText: async t => { copied = t; }}});
      window.fetch = async (url, opts) => {
        const name = String(url).split('/rpc/')[1];
        const body = JSON.parse(opts.body || '{}');
        calls.push({name, body});
        let out = null;
        if (name === 'trip_whoami') out = data.me;
        else if (name === 'trip_admin_list_trips')
          out = [{id:'t1', name:data.trip.name, start_date:'2026-12-30',
            end_date:null, locked:false, archived:false, member_count:4,
            expense_count:data.expenses.length}];
        else if (name === 'trip_get_trip') {
          out = JSON.parse(JSON.stringify(data));
          if (body.p_as_member_id) {
            const m = data.members.find(x => x.id === body.p_as_member_id);
            out.me = {role:'member', member_id:m.id, trip_id:'t1',
              member_name:m.name, on_behalf:true};
          }
        }
        else if (name === 'trip_get_receipt')
          out = {id:'r1', mime:'image/jpeg', data_base64:'aGVsbG8=', width:8, height:8};
        else if (name === 'trip_create_expense') {
          const p = body.p_payload;
          const id = 'new-' + calls.length;
          data.expenses.push({id, trip_id:'t1', stop_id:null, date:p.date,
            time:p.time ? p.time + ':00' : null, title:p.title, category:p.category,
            total:p.total, payer_id:p.payer_id, creator_id:'m1', mode:p.mode,
            shared_amount:p.mode==='mixed'?p.shared_amount:(p.mode==='equal'?p.total:null),
            remainder_member_id:p.remainder_member_id || p.payer_id,
            no_receipt:p.no_receipt, note:p.note, deleted:false});
          const shares = p.mode === 'individual' ? {}
            : window.TripSplit.splitEqual(
                p.mode === 'equal' ? p.total : p.shared_amount,
                p.participant_ids, p.remainder_member_id || p.payer_id);
          for (const mid of p.participant_ids) {
            data.participants.push({expense_id:id, member_id:mid,
              amount: p.mode==='individual'
                ? (mid==='m1' ? p.my_amount : null) : shares[mid],
              extra_amount: p.mode==='mixed'
                ? (mid==='m1' ? p.my_extra : null) : null,
              filled_at:null, updated_by:null});
          }
          out = {id};
        }
        else if (name === 'trip_set_amounts') {
          const e = data.expenses.find(x => x.id === body.p_expense_id);
          for (const [mid, v] of Object.entries(body.p_amounts)) {
            const row = data.participants.find(x =>
              x.expense_id === body.p_expense_id && x.member_id === mid);
            if (e.mode === 'mixed') row.extra_amount = v; else row.amount = v;
          }
          out = {ok:true, changed:Object.keys(body.p_amounts).length};
        }
        else if (name === 'trip_admin_get_member_link')
          out = {token:'FIXED-MEMBER-TOKEN-123', name:'小明', created:false};
        else if (name === 'trip_update_my_amount') {
          const e = data.expenses.find(x => x.id === body.p_expense_id);
          const row = data.participants.find(x =>
            x.expense_id === body.p_expense_id && x.member_id === 'm1');
          if (e.mode === 'mixed') row.extra_amount = body.p_value;
          else row.amount = body.p_value;
          out = {ok:true};
        }
        else out = {ok:true};
        return {ok:true, status:200, text: async () => JSON.stringify(out)};
      };
    }});
  return {dom, calls, getCopied: () => copied,
    doc: dom.window.document, window: dom.window};
}
const click = (app, sel) => {
  const el = app.doc.querySelector(sel);
  assert.ok(el, 'element exists: ' + sel);
  el.dispatchEvent(new app.window.MouseEvent('click', {bubbles:true}));
};

test('overview renders mock day, token cleaned from URL, badge visible', async () => {
  const app = makeApp(fixture());
  await sleep(80);
  const text = app.doc.body.textContent;
  assert.match(text, /v1\.49 · 2026-12-31/);
  assert.match(text, /宜蘭出遊/); assert.doesNotMatch(text, /總覽/); assert.match(text, /新增支出/); assert.ok(app.doc.querySelector('.newExpenseBtn')); assert.ok(app.doc.querySelector('.payerTag')); assert.ok(app.doc.querySelector('.settleCard')); assert.ok(app.doc.querySelector('.membersBtn'));
  assert.match(text, /\$8,440/);
  assert.match(text, /午餐火鍋/);
  assert.match(text, /混合/);
  assert.doesNotMatch(app.window.location.search, /t=/);
  assert.strictEqual(app.window.localStorage.getItem('tripSplitToken'),
    'MEMBER-TOKEN-1234567890');
  assert.doesNotMatch(app.doc.querySelector('#app').textContent, /旅程管理|加入成員/);
  click(app, '[data-act="open-members"]'); await sleep(20);
  const msheet = app.doc.querySelector('.sheet').textContent;
  assert.doesNotMatch(msheet, /複製他的連結|看他的介面|停用此成員|加入成員/);
  assert.match(msheet, /我的收款資訊/);
  app.dom.window.close();
});

test('create expense in each mode via form, own amount only', async () => {
  const data = fixture();
  const app = makeApp(data);
  await sleep(80);

  // individual
  click(app, '[data-act="new-expense"]'); await sleep(20);
  click(app, '[data-act="form-mode"][data-id="individual"]'); await sleep(20);
  app.doc.querySelector('#fTitle').value = '夜市小吃';
  app.doc.querySelector('#fTotal').value = '900';
  app.doc.querySelector('#fMyAmount').value = '300';
  app.doc.querySelector('#fNoReceipt').checked = true;
  app.doc.querySelector('#fNote').value = '夜市現金無收據';
  click(app, '[data-act="submit-expense"]'); await sleep(60);
  let create = app.calls.filter(c => c.name === 'trip_create_expense').pop();
  assert.strictEqual(create.body.p_payload.mode, 'individual');
  assert.strictEqual(create.body.p_payload.my_amount, 300);
  assert.strictEqual(create.body.p_payload.payer_id, 'm1');
  assert.match(app.doc.body.textContent, /夜市小吃/);
  assert.match(app.doc.body.textContent, /待填寫/);

  // fill own amount on the pending expense detail (already open)
  const newId = data.expenses[data.expenses.length - 1].id;
  click(app, '[data-act="toggle-expense"][data-id="' + newId + '"]'); await sleep(20);
  assert.match(app.doc.body.textContent, /關閉/);
  { const sheet = app.doc.querySelector('.sheet').textContent;
    assert.ok(sheet.indexOf('存每人金額') < sheet.indexOf('收據照片'),
      '每人應付在菜單照片最上面');
    assert.ok(sheet.indexOf('收據照片') < sheet.indexOf('拍收據或從相簿選')); }
  // payer (m1) fills everyone's amount in the blue block at once
  app.doc.querySelector('#amt-' + newId + '-m1').value = '250';
  app.doc.querySelector('#amt-' + newId + '-m2').value = '300';
  click(app, '[data-act="save-amounts"]'); await sleep(60);
  const upd = app.calls.filter(c => c.name === 'trip_set_amounts').pop();
  assert.deepStrictEqual(upd.body.p_amounts, {m1:250, m2:300});

  // equal
  click(app, '[data-act="new-expense"]'); await sleep(20);
  click(app, '[data-act="form-mode"][data-id="equal"]'); await sleep(20);
  app.doc.querySelector('#fTitle').value = '計程車';
  app.doc.querySelector('#fTotal').value = '1000';
  click(app, '[data-act="submit-expense"]'); await sleep(60);
  create = app.calls.filter(c => c.name === 'trip_create_expense').pop();
  assert.strictEqual(create.body.p_payload.mode, 'equal');
  assert.match(app.doc.body.textContent, /計程車/);

  // mixed
  click(app, '[data-act="new-expense"]'); await sleep(20);
  click(app, '[data-act="form-mode"][data-id="mixed"]'); await sleep(20);
  app.doc.querySelector('#fTitle').value = '燒烤';
  app.doc.querySelector('#fTotal').value = '2400';
  app.doc.querySelector('#fShared').value = '2000';
  app.doc.querySelector('#fMyExtra').value = '150';
  click(app, '[data-act="submit-expense"]'); await sleep(60);
  create = app.calls.filter(c => c.name === 'trip_create_expense').pop();
  assert.strictEqual(create.body.p_payload.mode, 'mixed');
  assert.strictEqual(create.body.p_payload.shared_amount, 2000);
  assert.strictEqual(create.body.p_payload.my_extra, 150);
  app.dom.window.close();
});

test('mismatch banner, settlement excludes it, copy text has no token', async () => {
  const data = fixture();
  data.expenses.push({id:'e9', trip_id:'t1', stop_id:null, date:'2026-12-30',
    time:'21:00:00', title:'晚餐海鮮', category:'餐飲', total:2850, payer_id:'m1',
    creator_id:'m1', mode:'individual', shared_amount:null, remainder_member_id:'m1',
    no_receipt:false, note:'', deleted:false});
  [850,700,650,500].forEach((amt, i) => data.participants.push({
    expense_id:'e9', member_id:MEMBERS[i].id, amount:amt, extra_amount:null,
    filled_at:null, updated_by:null}));
  const app = makeApp(data);
  await sleep(80);
  assert.match(app.doc.body.textContent, /金額未對上/);
  click(app, '[data-act="toggle-expense"][data-id="e9"]'); await sleep(20);
  assert.match(app.doc.body.textContent, /還差 \$150 未分配/);
  // 結算已併入總覽頁，往下滑就是結算
  const text = app.doc.body.textContent;
  assert.match(text, /Max → 小明/);
  assert.match(text, /\$1,850/);
  assert.match(text, /尚未完成/);
  click(app, '[data-act="copy-settlement"]'); await sleep(40);
  const copied = app.getCopied();
  assert.ok(copied, 'copied text captured');
  assert.match(copied, /分帳結算/);
  assert.doesNotMatch(copied, /MEMBER-TOKEN|[?&]t=/);
  app.dom.window.close();
});

test('detail: GPS nav orange button to photo coords, paste-link fallback stays', async () => {
  const data = fixture();
  data.expenses[0].nav_place =
    'https://www.google.com/maps/dir/?api=1&destination=24.310000,120.720000';
  const app = makeApp(data);
  await sleep(80);
  click(app, '[data-act="toggle-expense"][data-id="e1"]'); await sleep(20);
  const link = [...app.doc.querySelectorAll('a')].find(a =>
    a.getAttribute('href') ===
      'https://www.google.com/maps/dir/?api=1&destination=24.310000,120.720000');
  assert.ok(link, 'orange nav link to photo coordinates');
  assert.match(link.textContent, /導航（照片位置）/);
  assert.ok(app.doc.querySelector('#navPlace-e1'), 'paste-link fallback input');
  assert.match(app.doc.querySelector('#navPlace-e1').getAttribute('placeholder'),
    /貼上導航連結/);
  app.dom.window.close();
});

test('v1.45 admin: manage on trip list, members modal, preview member view', async () => {
  const data = fixture();
  data.me = {role:'admin', member_id:'m1', trip_id:null, member_name:'Max'};
  data.members[0].is_admin = true;
  const app = makeApp(data);
  await sleep(80);
  // trip list: management merged here, beside create-new-trip
  let text = app.doc.querySelector('#app').textContent;
  assert.match(text, /管理此旅程/);
  assert.match(text, /建立新旅程/);
  assert.doesNotMatch(text, /儲存名稱與日期/);
  click(app, '[data-act="toggle-manage-trip"][data-id="t1"]');
  await sleep(20);
  text = app.doc.querySelector('#app').textContent;
  assert.match(text, /儲存名稱與日期/);
  assert.match(text, /鎖定結算/);
  assert.match(text, /封存旅程/);
  assert.match(text, /刪除整趟旅程/);
  app.doc.querySelector('#tripName-t1').value = '宜蘭出遊改名';
  click(app, '[data-act="save-trip"][data-id="t1"]');
  await sleep(60);
  const upd = app.calls.filter(c => c.name === 'trip_admin_update_trip').pop();
  assert.strictEqual(upd.body.p_trip_id, 't1');
  assert.strictEqual(upd.body.p_patch.name, '宜蘭出遊改名');
  click(app, '[data-act="toggle-lock"][data-id="t1"]'); await sleep(60);
  assert.deepStrictEqual(
    app.calls.filter(c => c.name === 'trip_admin_update_trip').pop().body.p_patch,
    {locked:true});
  click(app, '[data-act="toggle-archive"][data-id="t1"]'); await sleep(60);
  assert.deepStrictEqual(
    app.calls.filter(c => c.name === 'trip_admin_update_trip').pop().body.p_patch,
    {archived:true});
  // open trip: no management block, one members button after settlement
  click(app, '[data-act="open-trip"][data-id="t1"]');
  await sleep(60);
  text = app.doc.querySelector('#app').textContent;
  assert.ok(!app.doc.querySelector('[data-act="tab"]'), 'no tab buttons');
  assert.match(text, /2026-12-30 · Max、小明、小華、阿玲/);
  assert.doesNotMatch(text, /旅程管理|加入成員|複製他的連結|我的收款資訊/);
  assert.ok(text.indexOf('全程結算') < text.indexOf('成員管理'));
  // click member name by date -> copies fixed link
  click(app, '.dayhead [data-act="copy-member-link"][data-id="m2"]');
  await sleep(60);
  assert.match(app.getCopied(), /\?t=FIXED-MEMBER-TOKEN-123/);
  // members modal: list -> add member -> my pay info
  click(app, '[data-act="open-members"]');
  await sleep(20);
  const sheet = app.doc.querySelector('.sheet').textContent;
  assert.match(sheet, /複製他的連結/);
  assert.match(sheet, /看他的介面/);
  assert.match(sheet, /停用此成員/);
  assert.ok(sheet.indexOf('複製他的連結') < sheet.indexOf('加入成員'));
  assert.ok(sheet.indexOf('加入成員') < sheet.indexOf('我的收款資訊'));
  app.doc.querySelector('#newMemberName').value = '阿哲';
  click(app, '.sheet [data-act="add-member"]'); await sleep(80);
  assert.ok(app.doc.querySelector('.sheet'), 'modal stays open after add member');
  assert.match(app.doc.querySelector('.sheet').textContent, /阿哲 的專屬連結/);
  app.doc.querySelector('#myPayInfo').value = '玉山 808 123';
  click(app, '.sheet [data-act="save-pay-info"]'); await sleep(60);
  assert.ok(app.calls.some(c => c.name === 'trip_update_my_pay_info'));
  assert.ok(app.doc.querySelector('.sheet'), 'modal stays open after pay info');
  // preview as 小明 from modal; modal closes, member view has no admin actions
  click(app, '.sheet [data-act="preview-member"][data-id="m2"]');
  await sleep(60);
  assert.match(app.doc.querySelector('#app').textContent, /正在看 小明 的介面/);
  assert.doesNotMatch(app.doc.querySelector('#app').textContent, /旅程管理/);
  const gt = app.calls.filter(c => c.name === 'trip_get_trip').pop();
  assert.strictEqual(gt.body.p_as_member_id, 'm2');
  click(app, '[data-act="open-members"]');
  await sleep(20);
  const psheet = app.doc.querySelector('.sheet').textContent;
  assert.doesNotMatch(psheet, /複製他的連結|看他的介面|停用此成員|加入成員/);
  assert.match(psheet, /我的收款資訊/);
  click(app, '.sheet button[data-act="close-members"]');
  await sleep(20);
  assert.ok(!app.doc.querySelector('.sheet'), 'members modal closed');
  click(app, '[data-act="exit-preview"]');
  await sleep(60);
  assert.doesNotMatch(app.doc.querySelector('#app').textContent, /正在看/);
  assert.doesNotMatch(app.doc.querySelector('#app').textContent, /旅程管理/);
  assert.match(app.doc.querySelector('#app').textContent, /成員管理/);
  app.dom.window.close();
});

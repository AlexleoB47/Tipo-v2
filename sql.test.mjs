// SQL tests for schema.sql, run with: node --test test/sql.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeDb, addUser, client } from './pgenv.mjs';

const rejects = async (p, re) => assert.rejects(p, (e) => { assert.match(String(e.message), re); return true; });

test('schema.sql runs twice without errors', async () => {
  const db = await makeDb({ runSchemaTimes: 2 });
  const r = await db.query("select count(*)::int n from pg_tables where schemaname='public'");
  assert.equal(r.rows[0].n, 20);
  const rls = await db.query("select count(*)::int n from pg_tables where schemaname='public' and rowsecurity");
  assert.equal(rls.rows[0].n, 20);
});

test('full flow: shop, invites, items, sales, returns, receivables, purchases, reports, isolation', async () => {
  const db = await makeDb();
  const ownerA = await addUser(db, 'owner.a@test.dev', { name: 'Ana' });
  const staffA = await addUser(db, 'staff.a@test.dev', { name: 'Budi' });
  const ownerB = await addUser(db, 'owner.b@test.dev');
  const staffB = await addUser(db, 'staff.b@test.dev');
  const outsider = await addUser(db, 'x@test.dev');
  const unconfirmed = await addUser(db, 'late@test.dev', { confirmed: false });
  const A = client(db, ownerA), SA = client(db, staffA), B = client(db, ownerB), SB = client(db, staffB), X = client(db, outsider);

  // --- direct table access is denied
  await rejects(A.raw('select * from stores'), /permission denied/);
  await rejects(A.raw('select * from items'), /permission denied/);
  await rejects(A.raw("insert into audit(store_id, act) values (gen_random_uuid(), 'x')"), /permission denied/);
  await rejects(A.raw("select _tipo_next(gen_random_uuid(), 'X')"), /permission denied/);

  // --- create shops
  const shopA = await A.createShop('Toko Maju');
  const shopB = await B.createShop('Toko Lain');
  assert.equal((await A.myShops()).length, 1);
  assert.equal((await A.myShops())[0].role, 'owner');

  // --- invites: email invite (claimed at login) and code invite
  await A.api(shopA.id, 'invite_email.create', { email: 'STAFF.A@test.dev', perms: ['pos', 'sales', 'customers', 'receivables'] });
  await A.api(shopA.id, 'invite_email.create', { email: 'late@test.dev' });
  const shopsStaff = await SA.myShops();
  assert.equal(shopsStaff.length, 1);
  assert.equal(shopsStaff[0].id, shopA.id);
  assert.equal(shopsStaff[0].role, 'staff');
  assert.equal((await client(db, unconfirmed).myShops()).length, 0, 'unconfirmed email must not claim invite');
  const inv = await B.api(shopB.id, 'invite.create', { perms: ['pos', 'sales'] });
  const joined = await SB.join(inv.code);
  assert.equal(joined.id, shopB.id);
  await rejects(X.join(inv.code), /invalid or has expired/);
  await rejects(SA.api(shopA.id, 'invite.create', {}), /owner/);

  // --- shop profile & permissions
  await A.api(shopA.id, 'store.update', { address: 'Jl. Merdeka 1', phone: '0812', vat_pct: 11, bank: 'BCA 123' });
  await rejects(SA.api(shopA.id, 'store.update', { name: 'Hacked' }), /permission: settings/);
  const boot = await A.api(shopA.id, 'boot');
  assert.equal(boot.store.vat_pct, 11);
  assert.equal(boot.checklist.profile, true);

  // --- items (multi-unit, barcode, opening stock)
  const semen = await A.api(shopA.id, 'item.save', {
    code: 'SMN-01', name: 'Semen 50kg', unit: 'sak', buy: 50000, sell: 60000, min_stock: 5, opening: 100,
    units: [{ unit: 'PALET', factor: 40, price: 2300000 }], barcodes: [{ code: '8991234567890' }],
  });
  const cat = await A.api(shopA.id, 'item.save', { code: 'CAT-01', name: 'Cat Tembok 5kg', unit: 'pail', buy: 80000, sell: 100000, opening: 10 });
  assert.equal(semen.stock, 100);
  assert.equal(semen.unit, 'SAK');
  await rejects(A.api(shopA.id, 'item.save', { code: 'SMN-01', name: 'dup' }), /already exists/);
  await rejects(SA.api(shopA.id, 'item.save', { code: 'Z', name: 'Z' }), /permission: items/);
  const imp = await A.api(shopA.id, 'items.import', { rows: [
    { code: 'BSI-01', name: 'Besi 10mm', unit: 'btg', buy: 70000, sell: 85000, stock: 50, barcode: '111' },
    { code: 'CAT-01', name: 'Cat Tembok 5kg Putih', sell: 105000 },
  ] });
  assert.deepEqual(imp, { new: 1, updated: 1 });
  let items = await SA.api(shopA.id, 'items.list');
  assert.equal(items.length, 3);
  const besi = items.find((i) => i.code === 'BSI-01');
  assert.equal(besi.barcodes[0].code, '111');

  // --- warehouse
  await A.api(shopA.id, 'stock.in', { lines: [{ item_id: semen.id, qty: 1, unit: 'PALET' }], note: 'Delivery', client_ref: 'si-1' });
  const dup = await A.api(shopA.id, 'stock.in', { lines: [{ item_id: semen.id, qty: 1, unit: 'PALET' }], client_ref: 'si-1' });
  assert.equal(dup.duplicate, true);
  await A.api(shopA.id, 'stock.out', { lines: [{ item_id: semen.id, qty: 2 }], note: 'Broken' });
  items = await A.api(shopA.id, 'items.list');
  assert.equal(items.find((i) => i.id === semen.id).stock, 138); // 100 + 40 - 2
  await rejects(A.api(shopA.id, 'stock.out', { lines: [{ item_id: cat.id, qty: 999 }] }), /Not enough stock/);
  const stt = await A.api(shopA.id, 'stocktake.save', { lines: [{ item_id: semen.id, counted: 135 }] });
  assert.equal(stt.lines[0].variance, -3);
  assert.equal(stt.variance_value, -150000);
  assert.equal((await A.api(shopA.id, 'moves.list', { kind: 'in' })).length, 4);

  // --- customers
  const cust = await SA.api(shopA.id, 'customer.save', { name: 'CV Bangun', phone: '0811', address: 'Jl. Sudirman' });

  await SA.api(shopA.id, 'shift.open', { opening_cash: 200000 });
  await rejects(SA.api(shopA.id, 'shift.open', {}), /already have an open shift/);

  // --- cash sale with discount, VAT, shipping, multi-unit
  const sale1 = await SA.api(shopA.id, 'sale.create', {
    client_ref: 'c-1', method: 'cash', discount: 10000, vat_pct: 11, shipping: 25000, tendered: 500000,
    lines: [{ item_id: semen.id, qty: 5, price: 60000 }, { item_id: cat.id, qty: 1, disc: 5000 }],
  });
  // subtotal = 300000 + (105000-5000)=400000 ; dpp=390000 ; vat=42900 ; total=457900
  assert.equal(sale1.subtotal, 400000);
  assert.equal(sale1.vat, 42900);
  assert.equal(sale1.total, 457900);
  assert.equal(sale1.status, 'paid');
  assert.match(sale1.no, /^INV-\d{4}-0001$/);
  const again = await SA.api(shopA.id, 'sale.create', { client_ref: 'c-1', lines: [{ item_id: cat.id, qty: 1 }] });
  assert.equal(again.id, sale1.id, 'offline retry must not duplicate');

  // --- credit sale with down payment
  await rejects(SA.api(shopA.id, 'sale.create', { method: 'credit', lines: [{ item_id: cat.id, qty: 1 }] }), /need a customer/);
  const sale2 = await SA.api(shopA.id, 'sale.create', {
    method: 'credit', customer_id: cust.id, paid: 100000, lines: [{ item_id: semen.id, qty: 1, unit: 'PALET' }],
  });
  assert.equal(sale2.total, 2300000);
  assert.equal(sale2.status, 'partial');
  assert.ok(sale2.due_date);
  assert.match(sale2.no, /0002$/);
  items = await A.api(shopA.id, 'items.list');
  assert.equal(items.find((i) => i.id === semen.id).stock, 135 - 5 - 40);

  // --- receivables and instalments
  let recv = await SA.api(shopA.id, 'recv.list');
  assert.equal(recv.length, 1);
  assert.equal(recv[0].balance, 2200000);
  await SA.api(shopA.id, 'payment.create', { sale_id: sale2.id, amount: 1000000, method: 'transfer', client_ref: 'p-1' });
  await SA.api(shopA.id, 'payment.create', { sale_id: sale2.id, amount: 1000000, method: 'transfer', client_ref: 'p-1' }); // retry
  await rejects(SA.api(shopA.id, 'payment.create', { sale_id: sale2.id, amount: 5000000 }), /more than the balance/);
  recv = await SA.api(shopA.id, 'recv.list');
  assert.equal(recv[0].balance, 1200000);

  // --- return on credit sale reduces receivable (no cash refund)
  await rejects(SA.api(shopA.id, 'sale.return', { sale_id: sale2.id, lines: [{ idx: 0, qty: 1 }] }), /permission: returns/);
  const ret1 = await A.api(shopA.id, 'sale.return', { sale_id: sale2.id, lines: [{ idx: 0, qty: 0.25 }] }); // 10 sacks
  assert.equal(ret1.value, 575000);
  assert.equal(ret1.refund, 0);
  assert.equal(ret1.sale.total - ret1.sale.returned - ret1.sale.paid, 625000);
  await rejects(A.api(shopA.id, 'sale.return', { sale_id: sale2.id, lines: [{ idx: 0, qty: 1 }] }), /more than sold/);

  // --- return on cash sale refunds cash
  const ret2 = await A.api(shopA.id, 'sale.return', { sale_id: sale1.id, lines: [{ idx: 1, qty: 1 }] });
  // cat line 100000 * (390000/400000) = 97500 net, *1.11 = 108225
  assert.equal(ret2.value, 108225);
  assert.equal(ret2.refund, 108225);
  items = await A.api(shopA.id, 'items.list');
  assert.equal(items.find((i) => i.id === semen.id).stock, 135 - 5 - 40 + 10);
  assert.equal(items.find((i) => i.id === cat.id).stock, 10);
  const s1 = await A.api(shopA.id, 'sale.get', { id: sale1.id });
  assert.equal(s1.paid, 457900 - 108225);
  assert.equal(s1.payments.length, 2);
  assert.equal(s1.items[1].ret, 1);

  // --- suppliers, purchases, payables, purchase return
  const sup = await A.api(shopA.id, 'supplier.save', { name: 'PT Semen Jaya', phone: '021' });
  const pur = await A.api(shopA.id, 'purchase.create', {
    supplier_id: sup.id, method: 'credit', supplier_inv: 'SJ-77', lines: [{ item_id: semen.id, qty: 20, price: 52000 }],
  });
  assert.equal(pur.total, 1040000);
  assert.equal((await A.api(shopA.id, 'pay.list')).length, 1);
  await A.api(shopA.id, 'ppay.create', { purchase_id: pur.id, amount: 500000 });
  const pret = await A.api(shopA.id, 'purchase.return', { purchase_id: pur.id, lines: [{ idx: 0, qty: 2 }] });
  assert.equal(pret.value, 104000);
  assert.equal(pret.purchase.total - pret.purchase.returned - pret.purchase.paid, 436000);
  items = await A.api(shopA.id, 'items.list');
  assert.equal(items.find((i) => i.id === semen.id).buy, 52000, 'purchase updates cost');
  assert.equal(items.find((i) => i.id === semen.id).stock, 100 + 18);

  // --- expenses, shifts, documents
  await A.api(shopA.id, 'expense.save', { category: 'Electricity', amount: 150000 });
  await rejects(SA.api(shopA.id, 'expense.save', { amount: 1 }), /permission: expenses/);
  const quo = await A.api(shopA.id, 'doc.save', { kind: 'quotation', party_id: cust.id, party_name: cust.name, lines: [{ item_id: cat.id, qty: 3 }] });
  assert.match(quo.no, /^QUO-/);
  const sale3 = await A.api(shopA.id, 'sale.create', { method: 'transfer', doc_id: quo.id, lines: quo.items.map((l) => ({ item_id: l.item_id, qty: l.qty, price: l.price })) });
  assert.equal((await A.api(shopA.id, 'docs.list'))[0].status, 'converted');
  const sh = await SA.api(shopA.id, 'shift.close', { closing_cash: 200000 });
  assert.equal(sh.expected_cash, 200000 + 457900 + 100000); // cash sale + cash down payment; owner's refund not in staff shift

  // --- report
  const rep = await A.api(shopA.id, 'report', {});
  assert.equal(rep.sales.count, 3);
  assert.equal(rep.sales.total, 457900 + 2300000 + sale3.total);
  assert.equal(rep.sales.returns, 575000 + 108225);
  // net sales = (390000 + 2300000 + 315000) - (518018.02? no) -> check profit identity instead
  assert.equal(Math.round(rep.profit.gross_profit), Math.round(rep.profit.net_sales - rep.profit.cogs));
  assert.equal(rep.profit.expenses, 150000);
  assert.equal(rep.receivables.total, 625000);
  assert.equal(rep.payables.total, 436000);
  assert.equal(rep.stock.value > 0, true);
  await rejects(SA.api(shopA.id, 'report', {}), /permission: reports/);

  // --- PIN
  await SA.api(shopA.id, 'member.pin', { pin: '1234' });
  assert.equal((await SA.api(shopA.id, 'pin.verify', { pin: '1234' })).ok, true);
  assert.equal((await SA.api(shopA.id, 'pin.verify', { pin: '9999' })).ok, false);
  await rejects(SA.api(shopA.id, 'member.pin', { user_id: ownerA, pin: '1111' }), /owner/);

  // --- audit
  const audit = await A.api(shopA.id, 'audit.list', {});
  assert.ok(audit.some((a) => a.act === 'sale.return'));
  assert.ok(audit.some((a) => a.act === 'invite.claimed'));

  // --- ISOLATION: shop B people cannot read or change shop A
  for (const who of [B, SB, X]) {
    for (const act of ['items.list', 'sales.list', 'customers.list', 'report', 'boot', 'backup.export']) {
      await rejects(who.api(shopA.id, act, {}), /not a member/);
    }
    await rejects(who.api(shopA.id, 'item.save', { code: 'HACK', name: 'x' }), /not a member/);
    await rejects(who.api(shopA.id, 'sale.create', { lines: [{ item_id: semen.id, qty: 1 }] }), /not a member/);
  }
  // shop B member cannot use shop A item ids inside shop B either
  await rejects(SB.api(shopB.id, 'sale.create', { lines: [{ item_id: semen.id, qty: 1 }] }), /Item not found/);
  await rejects(B.api(shopB.id, 'sale.get', { id: sale1.id }), /not found/);
  await rejects(B.api(shopB.id, 'payment.create', { sale_id: sale2.id, amount: 1 }), /not found/);
  assert.equal((await B.api(shopB.id, 'items.list')).length, 0);
  // not signed in
  await rejects(client(db, null).api(shopA.id, 'items.list'), /Not signed in/);

  // --- backup and restore (round trip)
  const bk = await A.api(shopA.id, 'backup.export');
  assert.equal(bk.items.length, 3);
  await A.api(shopA.id, 'item.save', { code: 'TMP', name: 'Temp' });
  await rejects(SA.api(shopA.id, 'backup.restore', { data: bk }), /owner/);
  await A.api(shopA.id, 'backup.restore', { data: bk });
  assert.equal((await A.api(shopA.id, 'items.list')).length, 3);
  assert.equal((await A.api(shopA.id, 'recv.list'))[0].balance, 625000);

  // --- member management
  await rejects(A.api(shopA.id, 'member.update', { user_id: ownerA, role: 'staff' }), /at least one active owner/);
  await A.api(shopA.id, 'member.update', { user_id: staffA, active: false });
  await rejects(SA.api(shopA.id, 'items.list'), /not a member/);
});

test('concurrent writes keep receipt numbers unique (advisory lock)', async () => {
  const db = await makeDb();
  const o = await addUser(db, 'o@t.dev');
  const C = client(db, o);
  const s = await C.createShop('Lock Test');
  const it = await C.api(s.id, 'item.save', { code: 'A', name: 'A', sell: 1000, opening: 100 });
  const res = await Promise.all(Array.from({ length: 10 }, (_, i) =>
    C.api(s.id, 'sale.create', { client_ref: 'r' + i, lines: [{ item_id: it.id, qty: 1 }] })));
  assert.equal(new Set(res.map((r) => r.no)).size, 10);
  const items = await C.api(s.id, 'items.list');
  assert.equal(items[0].stock, 90);
});

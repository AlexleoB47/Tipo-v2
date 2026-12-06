// UI tests (Playwright + local Supabase emulator on PGlite).
// Run: NODE_PATH=/opt/npm-tools/node_modules node --test test/e2e.test.mjs
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { startServer } from './server.mjs';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const { PDFDocument } = require('pdf-lib');
const SHOTS = new URL('./shots/', import.meta.url).pathname;
mkdirSync(SHOTS, { recursive: true });

let srv, browser, ctx, page;
const errors = [];
before(async () => {
  srv = await startServer(8791);
  browser = await chromium.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', args: ['--no-sandbox'] });
  ctx = await browser.newContext({ viewport: { width: 1280, height: 860 } });
  page = await ctx.newPage();
  page.on('pageerror', (e) => errors.push('pageerror: ' + e.message + ' ' + (e.stack || '').split('\n').slice(1, 3).join(' ')));
  page.on('console', (m) => { if (m.type() === 'error' && !/favicon|Failed to load resource/.test(m.text())) errors.push('console: ' + m.text()); });
});
after(async () => { await browser?.close(); await srv?.close(); });

const go = async (h) => { await page.evaluate((x) => (location.hash = x), h); await page.waitForTimeout(250); };
const toastHas = (re) => page.waitForFunction((src) => [...document.querySelectorAll('.toast')].some((t) => new RegExp(src).test(t.textContent)), re.source, { timeout: 8000 });
const shot = (n) => page.screenshot({ path: SHOTS + n + '.png', fullPage: false });
const stockOf = (code) => page.evaluate(async (c) => { await refreshCache(); const it = S.items.find((i) => i.code === c); if (!it) throw new Error('no item ' + c + ' in ' + JSON.stringify(S.items.map((i) => [i.code, i.name, i.stock]))); return it.stock; }, code);
function lum(rgb) { const [r, g, b] = rgb.match(/\d+/g).slice(0, 3).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; }
const contrast = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };

test('sign up, create shop and starter checklist', async () => {
  await page.goto(srv.url + '/index.html');
  await page.click('.tabs button[data-m=signup]');
  await page.fill('input[name=name]', 'Ana Owner');
  await page.fill('input[name=email]', 'owner@tipo.test');
  await page.fill('input[name=password]', 'secret123');
  await page.click('button[type=submit]');
  await page.waitForSelector('#fnew');
  await shot('01-create-shop');
  await page.fill('#fnew input[name=name]', 'Toko Bangunan Jaya');
  await page.click('#fnew button');
  await page.waitForSelector('#starter');
  assert.equal(await page.locator('#starter li').count(), 3);
  assert.match(await page.textContent('.brand small'), /Toko Bangunan Jaya/);
  await shot('02-dashboard-dark');
});

test('shop profile', async () => {
  await go('#/shop');
  await page.fill('#c1 textarea[name=address]', 'Jl. Raya Bogor No. 12, Jakarta Timur');
  await page.fill('#c1 input[name=phone]', '0812-3456-7890');
  await page.fill('#c1 input[name=bank]', 'BCA 1234567890 a.n. Toko Bangunan Jaya');
  await page.click('#s1');
  await toastHas(/profile saved/);
});

test('add items (with extra unit) and customer', async () => {
  await go('#/items');
  for (const it of [['SMN-01', 'Semen Portland 50kg', 'SAK', '50000', '62000', '100', 'PALET:40:2400000'], ['CAT-01', 'Cat Tembok Putih 5kg', 'PAIL', '80000', '105000', '20', '']]) {
    await page.click('#newItem');
    const m = page.locator('.modal');
    await m.locator('[name=code]').fill(it[0]); await m.locator('[name=name]').fill(it[1]); await m.locator('[name=unit]').fill(it[2]);
    await m.locator('[name=buy]').fill(it[3]); await m.locator('[name=sell]').fill(it[4]); await m.locator('[name=opening]').fill(it[5]);
    await m.locator('[name=units]').fill(it[6]); await m.locator('[name=barcodes]').fill(it[0] === 'SMN-01' ? '8991234567890' : '');
    await m.locator('footer .primary').click();
    await page.waitForSelector('.modal', { state: 'detached' });
  }
  await page.waitForFunction(() => document.querySelectorAll('#itemsTable tbody tr').length === 2, null, { timeout: 8000 }).catch(async (e) => { console.log('DEBUG', await page.evaluate(() => [location.hash, document.querySelectorAll('#itemsTable').length, [...document.querySelectorAll('.toast')].map((t) => t.textContent), document.querySelector('#page').innerText.slice(0, 300)])); throw e; });
  // sort by name
  await page.click('#itemsTable th[data-k=name]');
  assert.match(await page.textContent('#itemsTable tbody tr:first-child'), /Cat Tembok/);
  assert.equal(await stockOf('SMN-01'), 100);
  await go('#/customers');
  await page.click('text=＋ New customer');
  await page.fill('.modal [name=name]', 'CV Maju Terus');
  await page.fill('.modal [name=phone]', '0811111111');
  await page.fill('.modal [name=address]', 'Jl. Sudirman 5, Bekasi');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal', { state: 'detached' });
  await page.waitForSelector('#page tbody tr:has-text("CV Maju Terus")');
});

let cashNo;
test('cash sale with barcode, discount, VAT, shipping; receipt prints', async () => {
  await go('#/pos');
  await page.fill('#q', '8991234567890'); await page.press('#q', 'Enter');
  await page.fill('#q', 'CAT-01'); await page.press('#q', 'Enter');
  await page.fill('#q', 'CAT-01'); await page.press('#q', 'Enter'); // qty 2
  assert.equal(await page.locator('#lines .cline').count(), 2);
  await page.fill('#disc', '4000'); await page.dispatchEvent('#disc', 'change');
  await page.fill('#vat', '11'); await page.dispatchEvent('#vat', 'change');
  await page.fill('#ship', '25000'); await page.dispatchEvent('#ship', 'change');
  // subtotal 62000 + 210000 = 272000 ; dpp 268000 ; vat 29480 ; total 322480
  if (!/322\.480/.test(await page.textContent('#grand'))) console.log('DEBUG', await page.evaluate(() => JSON.stringify({ items: S.items.map((i) => [i.code, i.sell, i.unit]), cart: JSON.parse(localStorage.getItem('tipo.cart.' + S.sid)) })));
  assert.match(await page.textContent('#grand'), /322\.480/);
  await page.fill('#tend', '400000');
  assert.match(await page.textContent('#chg'), /77\.520/);
  await shot('03-pos-dark');
  await page.click('#payBtn');
  await page.waitForSelector('.modal:has-text("Receipt INV-")');
  cashNo = (await page.textContent('.modal header h2')).replace('Receipt ', '');
  assert.match(cashNo, /^INV-\d{4}-0001$/);
  await shot('04-receipt-view');
  await page.click('.modal [data-a=form]');
  await page.waitForSelector('.modal:has-text("SALES RECEIPT") #pv svg');
  await shot('05-form-preview');
  await page.keyboard.press('Escape'); await page.keyboard.press('Escape');
  assert.equal(await stockOf('SMN-01'), 99);
  assert.equal(await stockOf('CAT-01'), 18);
});

test('credit sale, receivable instalment, and return', async () => {
  await go('#/pos');
  await page.fill('#q', 'SMN-01'); await page.press('#q', 'Enter');
  await page.selectOption('#lines select[data-f=unit]', 'PALET');
  const custId = await page.evaluate(() => S.customers.find((c) => c.name === 'CV Maju Terus')?.id);
  assert.ok(custId, 'customer exists in POS list');
  await page.selectOption('#cust', custId);
  await page.click('#meth [data-m=credit]');
  await page.fill('#vat', '0'); await page.dispatchEvent('#vat', 'change');
  await page.fill('#dp', '400000');
  assert.match(await page.textContent('#grand'), /2\.400\.000/);
  await page.click('#payBtn');
  await page.waitForSelector('.modal:has-text("Receipt INV-")');
  assert.match(await page.textContent('.modal #sbal'), /2\.000\.000/);
  await page.keyboard.press('Escape');
  assert.equal(await stockOf('SMN-01'), 59);

  await go('#/recv');
  await page.waitForSelector('#page tbody tr:has-text("CV Maju Terus")');
  await page.click('#page tbody tr:has-text("CV Maju Terus") [data-act=pay]');
  await page.fill('.modal [name=amount]', '500000');
  await page.selectOption('.modal [name=method]', 'transfer');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal', { state: 'detached' });
  await page.waitForFunction(() => /1\.500\.000/.test(document.querySelector('#rk').textContent));
  await shot('06-receivables');

  // return 1 bag of cement from the cash receipt (cash refund)
  await go('#/sales');
  await page.waitForSelector(`#page tbody tr:has-text("${cashNo}")`);
  await page.click(`#page tbody tr:has-text("${cashNo}") [data-act=v]`);
  await page.click('.modal [data-a=ret]');
  await page.fill('.modal >> nth=-1 >> input[data-i="0"]', '1');
  await page.click('.modal >> nth=-1 >> footer .danger');
  await toastHas(/Return RET-\d{4}-0001 saved/);
  assert.equal(await stockOf('SMN-01'), 60);
  // return 10 bags (0.25 pallet) from the credit receipt reduces the receivable
  await page.keyboard.press('Escape');
  const credit = await page.evaluate(async () => (await api('recv.list'))[0]);
  await page.evaluate((id) => showSale(id), credit.id);
  await page.click('.modal [data-a=ret]');
  await page.fill('.modal >> nth=-1 >> input[data-i="0"]', '0.25');
  await page.click('.modal >> nth=-1 >> footer .danger');
  await toastHas(/Return RET-\d{4}-0002 saved/);
  assert.equal(await stockOf('SMN-01'), 70);
  const recv = await page.evaluate(async () => (await api('recv.list'))[0].balance);
  assert.equal(recv, 1500000 - 600000);
  await page.keyboard.press('Escape');
});

test('reports reflect sales, returns, receivables, stock', async () => {
  await go('#/reports');
  await page.waitForSelector('.kpi:has-text("Total sales")');
  const kp = await page.locator('#out .kpi').allTextContents();
  const val = (label) => kp.find((k) => k.startsWith(label));
  assert.match(val('Receipts'), /2/);
  assert.match(val('Total sales'), /2\.722\.480/); // 322480 + 2400000
  // returns: cement 62000*(268000/272000)*1.11 = 67807.94 -> 67808 (Rp has no decimals) ; pallet 0.25*2400000 = 600000
  assert.match(val('Returns'), /667\.808$/);
  await page.click('.tabs button[data-k=profit]');
  await page.waitForSelector('.kpi:has-text("Gross profit")');
  await page.click('.tabs button[data-k=recv]');
  await page.waitForSelector('.kpi:has-text("Open total")');
  assert.match(await page.textContent('#out .kpi'), /900\.000/);
  await shot('07-reports');
});

test('form receipt and delivery note render to 9.5 x 5.5 inch PDF and fill the page; JPG matches', async () => {
  const id = await page.evaluate(async () => (await api('sales.list', {}))[1].id);
  for (const kind of ['receipt', 'delivery']) {
    const n = await page.evaluate(async ([sid, k]) => preparePrintForm(saleDoc(await api('sale.get', { id: sid }), k)), [id, kind]);
    assert.equal(n, 1);
    await page.emulateMedia({ media: 'print' });
    const box = await page.locator('#printArea svg').first().boundingBox();
    assert.ok(Math.abs(box.width - 912) < 1 && Math.abs(box.height - 528) < 1, `svg is 9.5x5.5in, got ${box.width}x${box.height}`);
    const pdf = await page.pdf({ preferCSSPageSize: true, printBackground: true });
    writeFileSync(SHOTS + `${kind}.pdf`, pdf);
    const doc = await PDFDocument.load(pdf);
    assert.equal(doc.getPageCount(), 1);
    const { width, height } = doc.getPage(0).getSize();
    assert.ok(Math.abs(width - 684) < 1 && Math.abs(height - 396) < 1, `pdf page ${width}x${height}`);
    await page.emulateMedia({ media: 'screen' });
    await page.evaluate(() => document.body.classList.remove('printing'));
  }
  // table stretches to the footer: bottom table line sits right above the footer on the last page
  const geo = await page.evaluate(() => { const svg = formPages(sampleDoc(3))[0]; const ys = [...svg.matchAll(/<line x1="25" y1="([\d.]+)" x2="925"/g)].map((m) => +m[1]); return { ys, B: FORM.B, foot: FORM.footLast }; });
  assert.equal(Math.max(...geo.ys), geo.B - geo.foot);
  // delivery note: no prices, remarks column, three signatures
  const dn = await page.evaluate(async (sid) => formPages(saleDoc(await api('sale.get', { id: sid }), 'delivery'))[0], id);
  assert.ok(dn.includes('>Remarks<') && !dn.includes('>Price<') && !dn.includes('>Amount<'));
  assert.ok(dn.includes('>Received by<') && dn.includes('>Driver<') && dn.includes('>Authorized<'));
  // many items continue on the next form with the same header and page numbers
  const pages = await page.evaluate(() => formPages(sampleDoc(45)));
  assert.ok(pages.length >= 3);
  pages.forEach((p, i) => { assert.ok(p.includes('>SALES RECEIPT<')); assert.ok(p.includes(`>${i + 1} / ${pages.length}<`)); assert.ok(p.includes('>Toko Bangunan Jaya<')); });
  assert.ok(pages[0].includes('Continued on next page'));
  const rows = pages.map((p) => (p.match(/>BRG-\d+</g) || []).length);
  assert.equal(rows.reduce((a, b) => a + b, 0), 45);
  // JPG is rendered from the same SVG: same aspect ratio, compare pixels with the printed SVG raster
  const jpg = await page.evaluate(async () => { const r = await formJPG(sampleDoc(3)); const url = URL.createObjectURL(r.blob); const img = new Image(); await new Promise((o) => { img.onload = o; img.src = url; }); const c = document.createElement('canvas'); c.width = 950; c.height = 550; c.getContext('2d').drawImage(img, 0, 0, 950, 550); const a = c.getContext('2d').getImageData(0, 0, 950, 550).data; const s = await svgToImage(formPages(sampleDoc(3))[0].replace('width="9.5in" height="5.5in"', 'width="950" height="550"')); const c2 = document.createElement('canvas'); c2.width = 950; c2.height = 550; const g2 = c2.getContext('2d'); g2.fillStyle = '#fff'; g2.fillRect(0, 0, 950, 550); g2.drawImage(s, 0, 0); const b = g2.getImageData(0, 0, 950, 550).data; let diff = 0; for (let i = 0; i < a.length; i += 4) diff += Math.abs(a[i] - b[i]); return { w: r.width, h: r.height, meanDiff: diff / (a.length / 4) }; });
  assert.equal(jpg.w, 1900); assert.equal(jpg.h, 1100);
  assert.ok(jpg.meanDiff < 6, 'JPG differs from form: ' + jpg.meanDiff);
  // thermal text widths
  const widths = await page.evaluate(() => [32, 48, 80].map((w) => Math.max(...textReceipt(sampleDoc(4), w).map((l) => l.t.length))));
  assert.deepEqual(widths.map((w, i) => w <= [32, 48, 80][i]), [true, true, true]);
  const bytes = await page.evaluate(() => Array.from(escpos(textReceipt(sampleDoc(1), 32))).slice(0, 2));
  assert.deepEqual(bytes, [0x1b, 0x40]);
});

test('offline sale is queued and synced when back online', async () => {
  await go('#/pos');
  await ctx.setOffline(true);
  await page.evaluate(() => window.dispatchEvent(new Event('offline')));
  await page.fill('#q', 'CAT-01'); await page.press('#q', 'Enter');
  await page.click('#payBtn');
  await toastHas(/saved offline/);
  assert.match(await page.textContent('#net'), /Offline · 1/);
  await ctx.setOffline(false);
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await toastHas(/1 offline transaction\(s\) synced/);
  assert.match(await page.textContent('#net'), /Online/);
  const n = await page.evaluate(async () => (await api('sales.list', {})).length);
  assert.equal(n, 3);
  assert.equal(await stockOf('CAT-01'), 17); // 20 -2 +1 return? (cat not returned) -> 20-2-1
});


test('purchasing, warehouse, finance, quotation and settings pages work', async () => {
  // supplier + credit purchase + payable payment
  await go('#/suppliers');
  await page.click('text=＋ New supplier');
  await page.fill('.modal [name=name]', 'PT Semen Nusantara');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal', { state: 'detached' });
  await go('#/buy');
  await page.waitForSelector('#ed input[type=search]');
  const supId = await page.evaluate(() => S.suppliers[0].id);
  await page.selectOption('[name=sup]', supId);
  await page.selectOption('[name=meth]', 'credit');
  await page.fill('#ed input[type=search]', 'SMN-01'); await page.press('#ed input[type=search]', 'Enter');
  await page.fill('#ed input[data-f=qty]', '10'); await page.dispatchEvent('#ed input[data-f=qty]', 'change');
  await page.fill('#ed input[data-f=price]', '52000'); await page.dispatchEvent('#ed input[data-f=price]', 'change');
  await page.click('#save');
  await toastHas(/Purchase saved: PUR-/);
  const before = await stockOf('SMN-01');
  await go('#/payables');
  await page.waitForSelector('#page tbody tr:has-text("PT Semen Nusantara")');
  await page.click('#page tbody tr:has-text("PT Semen Nusantara") [data-act=pay]');
  await page.fill('.modal [name=amount]', '200000');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal', { state: 'detached' });
  await page.waitForFunction(() => /320\.000/.test(document.querySelector('#pk').textContent));
  // stock in / out / stocktake
  await go('#/stockin');
  await page.fill('#ed input[type=search]', 'CAT-01'); await page.press('#ed input[type=search]', 'Enter');
  await page.fill('#ed input[data-f=qty]', '5'); await page.dispatchEvent('#ed input[data-f=qty]', 'change');
  await page.click('#save'); await toastHas(/^Saved$/);
  await go('#/stockout');
  await page.fill('#ed input[type=search]', 'CAT-01'); await page.press('#ed input[type=search]', 'Enter');
  await page.click('#save'); await toastHas(/^Saved$/);
  assert.equal(await stockOf('CAT-01'), 17 + 5 - 1);
  await go('#/stocktake');
  await page.fill('#ed input[type=search]', 'CAT-01'); await page.press('#ed input[type=search]', 'Enter');
  await page.fill('#ed input[data-f=counted]', '20'); await page.dispatchEvent('#ed input[data-f=counted]', 'change');
  await page.click('#save'); await toastHas(/Stocktake ST-\d{4}-0001 saved/);
  assert.equal(await stockOf('CAT-01'), 20);
  await shot('13-stocktake');
  // expense
  await go('#/expenses');
  await page.click('text=＋ New expense');
  await page.fill('.modal [name=category]', 'Electricity');
  await page.fill('.modal [name=amount]', '150000');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal', { state: 'detached' });
  await page.waitForFunction(() => /150\.000/.test(document.querySelector('#et').textContent));
  // quotation -> sale
  await go('#/docs');
  await page.click('text=＋ New');
  const custId = await page.evaluate(() => S.customers[0].id);
  await page.selectOption('.modal [name=party]', custId);
  await page.fill('.modal input[type=search]', 'CAT-01'); await page.press('.modal input[type=search]', 'Enter');
  await page.click('.modal footer .primary');
  await toastHas(/Saved QUO-/);
  await page.click('#page tbody tr:has-text("QUO-")');
  await page.click('.modal footer >> text=Convert to sale');
  await page.waitForSelector('#lines .cline');
  assert.match(await page.textContent('#payBtn'), /from quotation/);
  await page.click('#payBtn');
  await page.waitForSelector('.modal:has-text("Receipt INV-")');
  await page.keyboard.press('Escape');
  await go('#/docs');
  await page.waitForSelector('#page tbody tr:has-text("Converted")');
  // shifts
  await go('#/shifts');
  await page.click('#open');
  await page.fill('.modal [name=opening_cash]', '100000');
  await page.click('.modal footer .primary');
  await page.waitForSelector('#close');
  await page.click('#close');
  await page.fill('.modal [name=closing_cash]', '100000');
  await page.click('.modal footer .primary');
  await page.waitForSelector('.modal:has-text("Shift closed")');
  await page.keyboard.press('Escape');
  await page.click('.tabs button[data-t=a]');
  await page.waitForSelector('#page tbody tr:has-text("shift.close")');
  await shot('14-activity');
  // backup export
  await go('#/backup');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#ex')]);
  assert.match(dl.suggestedFilename(), /^tipo-backup-.*\.json$/);
  // every page renders without error
  for (const p of ['dash', 'stocklist', 'pos', 'sales', 'docs', 'recv', 'customers', 'buy', 'purchases', 'payables', 'suppliers', 'items', 'stockin', 'stockout', 'stocktake', 'expenses', 'reports', 'shop', 'staff', 'shifts', 'backup', 'appearance', 'account']) {
    await go('#/' + p);
    await page.waitForTimeout(150);
    assert.equal(await page.locator('#page:has-text("Could not load this page")').count(), 0, 'page ' + p);
  }
  await go('#/shop'); await shot('15-shop-settings');
});

test('themes are readable (contrast) in dark and light', async () => {
  for (const th of ['dark', 'light']) {
    await go('#/appearance');
    await page.click(`#theme [data-t=${th}]`);
    assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), th);
    const c = await page.evaluate(() => { const cs = (el, p) => getComputedStyle(el)[p]; const body = document.body; const card = document.querySelector('.card'); const muted = document.createElement('span'); muted.className = 'muted'; card.append(muted); const btn = document.querySelector('.seg button.on'); const r = { text: cs(body, 'color'), bg: cs(body, 'backgroundColor'), card: cs(card, 'backgroundColor'), muted: cs(muted, 'color'), btnFg: cs(btn, 'color'), btnBg: cs(btn, 'backgroundColor') }; muted.remove(); return r; });
    assert.ok(contrast(c.text, c.bg) >= 12, `${th} text contrast ${contrast(c.text, c.bg)}`);
    assert.ok(contrast(c.text, c.card) >= 12, `${th} card text contrast`);
    assert.ok(contrast(c.muted, c.card) >= 4.5, `${th} muted contrast ${contrast(c.muted, c.card)}`);
    assert.ok(contrast(c.btnFg, c.btnBg) >= 4.5, `${th} primary button contrast ${contrast(c.btnFg, c.btnBg)}`);
    await go('#/dash'); await page.waitForSelector('.kpi b'); await shot(`08-dashboard-${th}`);
    await go('#/pos'); await shot(`09-pos-${th}`);
  }
  await page.click('#thBtn');
  assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), 'dark');
});

test('mobile layout: off-canvas menu and POS', async () => {
  await page.setViewportSize({ width: 390, height: 844 });
  await go('#/dash');
  assert.ok(await page.isVisible('#mbtn'));
  const x = (await page.locator('.side').boundingBox()).x;
  assert.ok(x < -100, 'sidebar hidden on mobile');
  await page.click('#mbtn');
  await page.waitForTimeout(300);
  assert.ok((await page.locator('.side').boundingBox()).x >= 0);
  await shot('10-mobile-menu');
  await page.click('.nav[data-p=pos]');
  await page.waitForTimeout(300);
  await shot('11-mobile-pos');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  assert.ok(overflow <= 1, 'no horizontal scroll on mobile, got ' + overflow);
  for (const th of ['light']) { await page.evaluate((t) => applyTheme(t), th); await shot('12-mobile-pos-' + th); }
  await page.evaluate(() => applyTheme('dark'));
  await page.setViewportSize({ width: 1280, height: 860 });
});

test('staff invited by email joins automatically with limited menu', async () => {
  await go('#/staff');
  await page.fill('#iem', 'kasir@tipo.test');
  await page.click('#ibtn');
  await toastHas(/Invite saved/);
  const c2 = await browser.newContext({ viewport: { width: 1280, height: 860 } });
  const p2 = await c2.newPage();
  p2.on('pageerror', (e) => errors.push('staff pageerror: ' + e.message));
  await p2.goto(srv.url + '/index.html');
  await p2.click('.tabs button[data-m=signup]');
  await p2.fill('input[name=email]', 'kasir@tipo.test');
  await p2.fill('input[name=password]', 'secret123');
  await p2.click('button[type=submit]');
  await p2.waitForSelector('.brand small:has-text("Toko Bangunan Jaya")');
  assert.ok(await p2.isVisible('.nav[data-p=pos]'));
  assert.equal(await p2.locator('.nav[data-p=reports]').count(), 0);
  assert.equal(await p2.locator('.nav[data-p=items]').count(), 0);
  // direct navigation to a forbidden page is blocked, and the API refuses too
  await p2.evaluate(() => (location.hash = '#/reports'));
  await p2.waitForSelector('text=You do not have access');
  const err = await p2.evaluate(async () => { try { await api('report', {}); return 'no error'; } catch (e) { return e.message; } });
  assert.match(err, /permission: reports/);
  await c2.close();
});

test('no console errors during the run', () => {
  assert.deepEqual(errors, []);
});

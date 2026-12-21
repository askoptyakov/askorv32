// Проверка расчётов в Node и редактора в браузере. Сборка ПЛИС не запускается.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve, dirname } = require('node:path');
const { pathToFileURL } = require('node:url');
const vm = require('node:vm');

const original = JSON.parse(readFileSync(resolve(__dirname, '../../../fw/boards/mpm_can/mpm_can.gwsoc')));
const html = resolve(__dirname, process.env.GWSOC_HTML || '../web/index.html');
const lab = { ...original, board: { id: 'mpm', title: 'MPM + MCB, ViennaMCB' },
  paths: { ...original.paths, generator: '../build.py' }, firmware: { rtos: 'freertos', tickHz: 1000 } };
// Глубина на канал, объём в U10 в КиБ, делитель, Мвыб/с на канал, блоки BSRAM очереди RAW.
const hyperram = [[512, 8, 2, 30, 0], [1024, 16, 2, 30, 0], [2048, 48, 3, 20, 0], [4096, 80, 3, 20, 0],
  [8192, 144, 2, 30, 0], [16384, 272, 2, 30, 0], [32768, 528, 2, 30, 2]];

function checkHyperram(text, [n, size, divider, rate, queueBlocks]) {
  assert.ok(text.includes(`2 буфера · ${n / 64} КиБ исходных данных`));
  assert.equal(text.includes('MIN/MAX · 512 интервалов · 2 × 8 КиБ в U10'), n >= 2048);
  const queue = queueBlocks ? '2 блока BSRAM для очереди RAW' : '0 блоков BSRAM';
  assert.ok(text.includes(`Всего в U10 · ${size} КиБ · ${queue}`));
  assert.ok(text.includes(`Минимальный делитель ${divider} · до ${rate} Мвыб/с на канал`));
}

test('SCOPE memory and rates without a browser', () => {
  // Достаточно заглушек для регистрации обработчиков, DOM и браузер не требуются.
  const stub = { addEventListener() {}, getElementById() { return this; } };
  const ctx = vm.createContext({ window: { addEventListener() {} }, document: stub });
  for (const file of ['devices.js', 'app.js']) {
    vm.runInContext(readFileSync(resolve(dirname(html), file), 'utf8'), ctx, { filename: file });
  }
  const read = scope => {
    ctx.input = structuredClone({ ...lab, scope });
    return vm.runInContext(`setDevice(input.device); model = normalize(input); renderResources();
      ({ blocks: bsramBlocks(model), form: coreForm(), header: document.innerHTML })`, ctx);
  };
  for (const row of hyperram) {
    const r = read({ storage: 'hyperram', depth: row[0] });
    const queueBlocks = row[4];
    assert.equal(r.blocks, 20 + queueBlocks);
    assert.ok(r.header.includes(`${20 + queueBlocks}/46`));
    assert.equal(r.header.includes('SCOPE'), queueBlocks > 0);
    checkHyperram(r.form, row);
  }
  for (const [depth, blocks] of [[512, 24], [1024, 28], [2048, 36], [4096, 36]]) {
    const r = read({ storage: 'bsram', depth });
    assert.equal(r.blocks, blocks);
    assert.match(r.header, /SCOPE/);
    assert.doesNotMatch(r.form, /MIN\/MAX|Всего в U10|Мвыб\/с на канал/);
  }
  assert.doesNotMatch(read({ storage: 'hyperram', depth: 65536 }).form, /Всего в U10|Мвыб\/с на канал/);
});

test('SCOPE in the Eclipse editor', async t => {
  const { chromium } = require('playwright');
  const browser = await chromium.launch(process.platform === 'win32' ? { channel: 'msedge' } : {});
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1450, height: 840 } });
  page.setDefaultTimeout(3000);
  await page.goto(pathToFileURL(html).href);
  const load = cfg => page.evaluate(s => {
    window.calls = [];
    window.gwsocHost = (...args) => { window.calls.push(args); };
    window.gwsoc.load(s);
  }, JSON.stringify(cfg));
  const depth = page.locator('#scopeDepth');
  const storage = page.locator('#scopeStorage');
  const settings = page.locator('#settings');
  const memory = page.locator('#res [title^="Блоки памяти BSRAM"]');
  const map = page.locator('#amap');
  const build = page.locator('#build');

  await load(original);
  await page.getByText('CPU', { exact: true }).first().click();
  assert.equal(await depth.count(), 0);
  assert.equal(await storage.count(), 0);
  assert.doesNotMatch(await map.innerText(), /QSPI2|SCOPE|MPMADC/);
  assert.equal(await page.evaluate(() => 'scope' in JSON.parse(gwsoc.getJson())), false);
  const base = Number((await settings.innerText()).match(/BSRAM: (\d+)/)[1]);
  await load(lab);
  assert.match(await map.innerText(), /0x1B00_0000\s+QSPI2/);
  assert.match(await map.innerText(), /0x1D00_0000\s+MPMADC/);
  assert.match(await map.innerText(), /0x1E00_0000\s+SCOPE/);
  assert.equal(await depth.inputValue(), '1024');
  assert.equal(await storage.inputValue(), 'bsram');
  assert.deepEqual(await depth.locator('option').allTextContents(), ['512', '1024', '2048', '4096']);
  for (const n of [2048, 4096, 512, 1024]) {
    await depth.selectOption(String(n));
    const banks = n === 4096 ? 1 : 2;
    const text = await settings.innerText();
    assert.ok(text.includes(`4 канала × 16 бит · ${n / 128} КиБ на кадр`));
    assert.ok(text.includes(`${banks === 1 ? '1 буфер' : '2 буфера'} · ${banks * n / 128} КиБ всего`));
    assert.ok(text.includes(`BSRAM: ${base + banks * n / 256} из 46`));
    assert.ok(!text.includes('MIN/MAX'));
    await build.click();
    assert.ok(await depth.isDisabled());
    assert.ok(await storage.isDisabled());
    const calls = await page.evaluate(() => window.calls.splice(0));
    assert.deepEqual(calls.map(c => c[0]), ['dirty', 'build']);
    const cfg = JSON.parse(calls[1][1]);
    assert.deepEqual(cfg.scope, { depth: n, storage: 'bsram' });
    assert.equal(cfg.paths.generator, '../build.py');
    assert.deepEqual(cfg.firmware, lab.firmware);
    assert.deepEqual(cfg.periph.map(i => i.type), lab.periph.map(i => i.type));
    await page.evaluate(() => gwsoc.buildDone(true));
    assert.ok(await depth.isEnabled());
    assert.ok(await storage.isEnabled());
    await load(cfg);
    assert.equal(await depth.inputValue(), String(n));
  }
  // Ранее сохранённый проект Lab4 без выбора памяти сохраняет глубину и счётчик BSRAM.
  await load({ ...lab, scope: { depth: 2048 } });
  assert.equal(await storage.inputValue(), 'bsram');
  assert.equal(await depth.inputValue(), '2048');
  await storage.selectOption('hyperram');
  assert.equal(await depth.inputValue(), '2048');
  assert.deepEqual(await depth.locator('option').allTextContents(), hyperram.map(([n]) => String(n)));
  for (const row of hyperram) {
    const [n, , , , queueBlocks] = row;
    await depth.selectOption(String(n));
    const text = await settings.innerText();
    assert.ok(text.includes(`4 канала × 16 бит · ${n / 128} КиБ на кадр`));
    checkHyperram(text, row);
    assert.ok(text.includes(`BSRAM: ${base + queueBlocks} из 46`));
    assert.equal(await memory.innerText(), `${base + queueBlocks}/46`);
    assert.equal((await memory.getAttribute('title')).includes('SCOPE'), queueBlocks > 0);
    assert.match(text, /Пакетная запись/);
    assert.match(text, /пульт считывает из ПЛИС минимальный делитель/);
    assert.doesNotMatch(text, /делитель ≥ 160|375 кГц/);
    assert.doesNotMatch(text, /Второй буфер включается автоматически/);
    await build.click();
    const call = await page.evaluate(() => window.calls.at(-1));
    assert.equal(call[0], 'build');
    const cfg = JSON.parse(call[1]);
    assert.deepEqual(cfg.scope, { depth: n, storage: 'hyperram' });
    await page.evaluate(() => gwsoc.buildDone(true));
    await load(cfg);
    assert.equal(await storage.inputValue(), 'hyperram');
    assert.equal(await depth.inputValue(), String(n));
  }
  await storage.selectOption('bsram');
  assert.doesNotMatch(await settings.innerText(), /MIN\/MAX/);
  assert.equal(await memory.innerText(), `${base + 16}/46`);
  assert.doesNotMatch(await settings.innerText(), /Пакетная запись/);
  assert.equal(await depth.inputValue(), '4096');
  assert.deepEqual(await depth.locator('option').allTextContents(), ['512', '1024', '2048', '4096']);
  assert.match(await settings.innerText(), /1 буфер · 32 КиБ всего/);
  assert.match(await settings.innerText(), /Второй буфер включается автоматически/);
  await page.locator('[name=imemKb]').selectOption('16');
  assert.match(await settings.innerText(), /2 буфера · 64 КиБ всего/);
  assert.match(await settings.innerText(), /BSRAM: 44 из 46/);
  await build.click();
  const local = JSON.parse(await page.evaluate(() => window.calls.at(-1)[1]));
  assert.equal(local.core.imem.kb, 16);
  assert.equal(local.scope.depth, 4096);
  await page.evaluate(() => gwsoc.buildDone(true));
  await load(local);
  assert.match(await settings.innerText(), /2 буфера · 64 КиБ всего/);
  await page.locator('[name=dmemKb]').selectOption('16');
  assert.match(await settings.innerText(), /1 буфер · 32 КиБ всего/);
  await page.locator('[name=dmemType]').selectOption('synth');
  assert.match(await settings.innerText(), /2 буфера · 64 КиБ всего/);
  await load({ ...original, scope: { futureField: 3 } });
  assert.equal(await storage.count(), 0);
  assert.doesNotMatch(await map.innerText(), /QSPI2|MPMADC/);
  assert.ok((await settings.innerText()).includes(`BSRAM: ${base + 4} из 46`));
  assert.deepEqual(await page.evaluate(() => JSON.parse(gwsoc.getJson()).scope), { depth: 1024, futureField: 3 });
  for (const field of [{ base: '0x1B000000' }, { base: '0x1D000000' }, { base: '0x1E000000' },
    { name: 'Scope' }, { name: 'QSPI2' }, { name: 'mpmadc' }]) {
    await load({ ...lab, periph: [{ ...lab.periph[0], ...field }, lab.periph[1]] });
    assert.ok(await page.evaluate(() => gwsoc.hasErrors()));
    assert.equal(await page.evaluate(() => gwsoc.getJson()), null);
    await page.locator('#save').click();
    await build.click();
    assert.deepEqual(await page.evaluate(() => window.calls), []);
  }
  // Осталось 11 окон для auto. Следующее назначение не должно затереть MPMADC или SCOPE.
  const blocks = Array.from({ length: 12 }, (_, i) => ({ type: 'gpio', name: 'GPIO' + i, base: 'auto' }));
  await load({ ...lab, periph: blocks.slice(0, 11) });
  assert.ok(await page.evaluate(() => gwsoc.getJson()));
  assert.match(await map.innerText(), /0x1C00_0000\s+GPIO10/);
  await load({ ...lab, periph: blocks });
  assert.equal(await page.evaluate(() => gwsoc.getJson()), null);
  assert.match(await page.locator('#status').innerText(), /нет свободного окна/);
  for (const scope of [null, [], { depth: '1024' }, { depth: 256 }, { depth: 1536 }, { depth: 8192 },
    { storage: 'ddr' }, { storage: null }, { storage: 'hyperram', depth: 65536 }, { storage: 'bsram', depth: 32768 }]) {
    await load({ ...lab, scope });
    assert.ok(await page.evaluate(() => gwsoc.hasErrors()));
    assert.equal(await page.evaluate(() => gwsoc.getJson()), null);
    await build.click();
    assert.deepEqual(await page.evaluate(() => window.calls), []);
  }
});

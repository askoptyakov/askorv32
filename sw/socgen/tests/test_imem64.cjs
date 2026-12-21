// Проверка меню, расчёта ресурсов и содержимого .gwsoc для GW2A-18 и MPM v0.0.1.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve, dirname } = require('node:path');
const { pathToFileURL } = require('node:url');
const vm = require('node:vm');

const base = JSON.parse(readFileSync(resolve(__dirname, '../../../fw/boards/mpm_can/mpm_can.gwsoc')));
const html = resolve(__dirname, process.env.GWSOC_HTML || '../web/index.html');
const lab = { ...base, board: { id: 'mpm', title: 'MPM + MCB, ViennaMCB' },
  scope: { storage: 'hyperram', depth: 32768 },
  periph: [
    { type: 'qspi3', name: 'QSPI3', base: 'auto', sclk: 'C4', cs_n: 'B5', mosi: 'E6', miso: 'E8' },
    { type: 'stim', name: 'STIM', base: 'auto', width: 16, out: null, irq: 'plic' }
  ],
  pins: { H11: { net: 'CLOCK' }, T10: { net: 'RESET' }, C4: { net: 'QSPI3_SCLK' },
    B5: { net: 'QSPI3_CS' }, E6: { net: 'QSPI3_SD0' }, E8: { net: 'QSPI3_SD1' } }
};
function memory(profile, imem, dmem = 8, rfType = 'lut') {
  const cfg = structuredClone(profile);
  cfg.core.imem.kb = imem;
  cfg.core.dmem.kb = dmem;
  cfg.core.rfType = rfType;
  return cfg;
}

test('IMEM 64 KiB, board limits and fixed ports', () => {
  const stub = { addEventListener() {}, getElementById() { return this; } };
  const ctx = vm.createContext({ window: { addEventListener() {} }, document: stub });
  for (const file of ['devices.js', 'app.js'])
    vm.runInContext(readFileSync(resolve(dirname(html), file), 'utf8'), ctx, { filename: file });
  function read(cfg) {
    ctx.input = structuredClone(cfg);
    return vm.runInContext(`setDevice(input.device); model = normalize(input); renderResources();
      ({ blocks: bsramBlocks(model), err: memoryError(model), header: document.innerHTML, form: coreForm(),
         issues: validate(model).issues.filter(i => i.lvl === 'err').map(i => i.text).join(' '),
         warnings: validate(model).issues.filter(i => i.lvl === 'warn').map(i => i.text).join(' '),
         pins: pinOptions(null, '', false) })`, ctx);
  }
  const main = read(memory(base, 64));
  assert.equal(main.err, '');
  assert.equal(main.issues, '');
  assert.equal(main.blocks, 36);
  assert.match(main.header, /10\/207/);
  assert.match(main.header, /1\/4/);
  assert.match(read(memory({ ...base, device: 'GW1NR-LV9QN88PC6/I5' }, 64)).err, /GW2A-18/);
  assert.match(read(memory(base, 32, 64)).err, /DMEM/);
  assert.match(read(memory(base, 64, 32)).err, /48 блоков/);
  for (const fpgaConfig of [true, false]) {
    const cfg = memory(base, 64);
    cfg.periph.push({ type: 'spiflash', name: 'SPIFLASH', base: 'auto', fpgaConfig,
      sck: 'L10', cs: 'M9', mosi: 'R10', miso: 'P10' });
    const r = read(cfg);
    assert.equal(r.err, '');
    assert.equal(r.warnings.includes('SPI-загрузчик принимает до 64 КиБ'), fpgaConfig);
  }

  const cfg = memory(lab, 64);
  const external = read(cfg);
  assert.equal(external.issues, '');
  assert.equal(external.blocks, 38);
  assert.match(external.header, /54\/207/);
  assert.match(external.header, /3\/4/);
  assert.match(external.pins, /value="N1" disabled[^<]+MPMADC/);
  assert.match(external.pins, /value="J3" disabled[^<]+U10/);
  assert.equal(read(memory(lab, 64, 8, 'bsram')).blocks, 40);
  for (const [depth, blocks, banks] of [[512, 40, 2], [1024, 44, 2], [2048, 44, 1], [4096, 52, 1]]) {
    const r = read({ ...cfg, scope: { storage: 'bsram', depth } });
    assert.equal(r.blocks, blocks);
    assert.ok(r.form.includes(banks === 2 ? '2 буфера' : '1 буфер'));
    assert.equal(Boolean(r.err), blocks > 46);
    assert.match(r.header, /42\/207/);
    assert.match(r.header, /2\/4/);
    assert.doesNotMatch(r.pins, /value="J3" disabled/);
  }
  cfg.periph[0].sclk = 'N1';
  assert.match(read(cfg).issues, /N1 занят MPMADC/);
  cfg.periph[0].sclk = 'J3';
  assert.match(read(cfg).issues, /J3 занят U10/);
});

test('Eclipse editor saves 64 KiB and rejects an overfilled project', async t => {
  const { chromium } = require('playwright');
  const browser = await chromium.launch(process.platform === 'win32' ? { channel: 'msedge' } : {});
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1450, height: 840 } });
  page.setDefaultTimeout(4000);
  await page.goto(pathToFileURL(html).href);
  const load = cfg => page.evaluate(s => {
    window.calls = [];
    window.gwsocHost = (...args) => window.calls.push(args);
    window.gwsoc.load(s);
  }, JSON.stringify(cfg));
  const imem = page.locator('[name=imemKb]'), dmem = page.locator('[name=dmemKb]');
  const choices = el => el.locator('option:not(:disabled)').evaluateAll(rows => rows.map(o => Number(o.value)));
  await load(lab);
  await page.getByText('CPU', { exact: true }).first().click();
  assert.deepEqual(await choices(imem), [8, 16, 32, 64]);
  assert.deepEqual(await choices(dmem), [8, 16, 32]);
  await imem.selectOption('64');
  assert.match(await page.locator('#settings').innerText(), /BSRAM: 38 из 46/);
  await page.locator('#build').click();
  assert.ok(await imem.isDisabled());
  assert.ok(await dmem.isDisabled());
  const call = await page.evaluate(() => window.calls.at(-1));
  assert.equal(call[0], 'build');
  const saved = JSON.parse(call[1]);
  assert.equal(saved.core.imem.kb, 64);
  assert.equal(saved.core.dmem.kb, 8);
  assert.deepEqual(saved.scope, lab.scope);
  assert.deepEqual(Object.keys(saved.pins).sort(), Object.keys(lab.pins).sort());
  await page.evaluate(() => gwsoc.buildDone(true));
  await load(saved);
  assert.equal(await imem.inputValue(), '64');
  const depth = page.locator('#scopeDepth');
  await depth.selectOption('2048');
  await page.locator('#scopeStorage').selectOption('bsram');
  assert.equal(await depth.inputValue(), '2048');
  assert.match(await page.locator('#settings').innerText(), /1 буфер · 16 КиБ всего/);
  await depth.selectOption('4096');
  assert.equal(await imem.inputValue(), '64');
  assert.equal(await depth.inputValue(), '4096');
  assert.deepEqual(await choices(imem), [8, 16, 32]);
  assert.equal(await page.evaluate(() => gwsoc.getJson()), null);
  await page.locator('#save').click();
  await page.locator('#build').click();
  assert.equal(await page.evaluate(() => window.calls.some(([k]) => k === 'save' || k === 'build')), false);
  await imem.selectOption('32');
  assert.equal(await page.evaluate(() => JSON.parse(gwsoc.getJson()).scope.depth), 4096);
  await load(base);
  assert.equal(await imem.inputValue(), String(base.core.imem.kb));
  assert.equal(await depth.count(), 0);
  assert.deepEqual(await choices(imem), [8, 16, 32, 64]);
  await dmem.selectOption('32');
  assert.deepEqual(await choices(imem), [8, 16, 32]);
});

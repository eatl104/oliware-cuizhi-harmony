#!/usr/bin/env node
/**
 * 「萃志」核心纯逻辑模块单元测试（直接编译并运行真实 .ets 源码）。
 * 运行方式：
 *   /Applications/DevEco-Studio.app/Contents/tools/node/bin/node tests/core.test.mjs
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, it } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const etsRoot = path.resolve(__dirname, '../entry/src/main/ets');
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'cuizhi-ets-test-'));

const PURE_MODULES = [
  'model/Model',
  'model/Logic',
  'model/Bookoo',
  'model/BrewSession',
  'model/BeanDraft',
  'data/BeanScan'
];

const interfaceNames = new Set();
for (const rel of PURE_MODULES) {
  const code = fs.readFileSync(path.join(etsRoot, `${rel}.ets`), 'utf8');
  for (const m of code.matchAll(/export\s+interface\s+([A-Za-z0-9_]+)/g)) {
    interfaceNames.add(m[1]);
  }
}

for (const rel of PURE_MODULES) {
  const srcPath = path.join(etsRoot, `${rel}.ets`);
  const dstPath = path.join(tmpRoot, `${rel}.ts`);
  fs.mkdirSync(path.dirname(dstPath), { recursive: true });
  let code = fs.readFileSync(srcPath, 'utf8');
  // 为接口导入加上 type 标记，并补上 .ts 后缀以适配 Node 24 原生 TS 剥离器
  code = code.replace(/import\s*\{([\s\S]*?)\}\s*from\s*'(\.[^']+)'/g, (_, specList, modPath) => {
    const specs = specList
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean)
      .map((s) => (interfaceNames.has(s) ? `type ${s}` : s));
    return `import { ${specs.join(', ')} } from '${modPath}.ts'`;
  });
  fs.writeFileSync(dstPath, code, 'utf8');
}

const Model = await import(pathToFileURL(path.join(tmpRoot, 'model/Model.ts')).href);
const Logic = await import(pathToFileURL(path.join(tmpRoot, 'model/Logic.ts')).href);
const Bookoo = await import(pathToFileURL(path.join(tmpRoot, 'model/Bookoo.ts')).href);
const BrewMod = await import(pathToFileURL(path.join(tmpRoot, 'model/BrewSession.ts')).href);
const DraftMod = await import(pathToFileURL(path.join(tmpRoot, 'model/BeanDraft.ts')).href);
const BeanScan = await import(pathToFileURL(path.join(tmpRoot, 'data/BeanScan.ts')).href);

process.on('exit', () => {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
});

describe('Bookoo 蓝牙秤协议解析与指令构造', () => {
  it('正确校验 XOR 并解析 0x0B 实时称重帧（含负数与盎司换算）', () => {
    const pkt = new Uint8Array(20);
    pkt[0] = 0x03;
    pkt[1] = 0x0b;
    // elapsedMs = 27500 (0x006B6C)
    pkt[2] = 0x00; pkt[3] = 0x6b; pkt[4] = 0x6c;
    pkt[5] = 0x01; // 克
    pkt[6] = 0x2b; // '+'
    // weight * 100 = 3620 -> 36.20g (0x000E24)
    pkt[7] = 0x00; pkt[8] = 0x0e; pkt[9] = 0x24;
    pkt[10] = 0x2b;
    // flow * 100 = 185 -> 1.85 g/s (0x00B9)
    pkt[11] = 0x00; pkt[12] = 0xb9;
    pkt[13] = 88; // battery
    pkt[14] = 0x00; pkt[15] = 150; // 15.0 min
    pkt[16] = 2;
    pkt[17] = 1;
    let xor = 0;
    for (let i = 0; i < 19; i++) xor ^= pkt[i];
    pkt[19] = xor;

    const r = Bookoo.parseMeasurement(pkt.buffer);
    assert.ok(r !== null);
    assert.equal(r.elapsedMs, 27500);
    assert.equal(r.weight, 36.2);
    assert.equal(r.flow, 1.85);
    assert.equal(r.battery, 88);
    assert.equal(r.smoothing, true);

    // 破坏 XOR 校验应返回 null
    pkt[19] ^= 0xff;
    assert.equal(Bookoo.parseMeasurement(pkt.buffer), null);
  });

  it('正确解析 Ultra 0x0D 自动事件帧并识别设备型号', () => {
    const pkt = new Uint8Array(20);
    pkt[0] = 0x03;
    pkt[1] = 0x0d;
    pkt[2] = 0; // stopped
    pkt[3] = 0x00; pkt[4] = 0x6d; pkt[5] = 0x60; // 28000 ms
    pkt[6] = 0x2b;
    pkt[7] = 0x00; pkt[8] = 0x0e; pkt[9] = 0x10; // 36.00 g
    pkt[10] = 0x2b;
    pkt[11] = 0x00; pkt[12] = 0xc8; // 2.00 ratio
    let xor = 0;
    for (let i = 0; i < 19; i++) xor ^= pkt[i];
    pkt[19] = xor;

    const ev = Bookoo.parseAutoEvent(pkt.buffer);
    assert.ok(ev !== null);
    assert.equal(ev.state, 'stopped');
    assert.equal(ev.elapsedMs, 28000);
    assert.equal(ev.weight, 36);
    assert.equal(ev.result, 2);

    assert.equal(Bookoo.modelOf('BOOKOO_SC_U_1234'), Bookoo.ULTRA);
    assert.equal(Bookoo.modelOf('BOOKOO_SC_9988'), Bookoo.MINI);
  });
});

describe('BeanScan 包装 OCR 文本解析', () => {
  it('从正反面 OCR 文本提取品牌、名称、产地、处理法、烘焙度、日期、风味与建议参数', () => {
    const ocr = [
      'INCANTO',
      '花魁 8.0 单品意式咖啡豆 SOE',
      '净含量：227g',
      '产地：埃塞俄比亚 古吉 罕贝拉',
      '海拔：2100-2300m',
      '处理法：日晒',
      '烘焙度：中浅烘',
      '烘焙日期：2026.12.01',
      '风味描述：茉莉、草莓、柑橘、蜂蜜',
      '建议参数：粉量 18-19g 出液量 34-36g 时间 26-30s 水温 92-93℃'
    ].join('\n');

    const res = BeanScan.parseBeanText(ocr);
    assert.equal(res.brand, 'INCANTO');
    assert.ok(res.name.includes('花魁'));
    assert.equal(res.packG, '227');
    assert.equal(res.country, '埃塞俄比亚');
    assert.ok(res.region.includes('古吉'));
    assert.equal(res.altitude, '2100-2300');
    assert.equal(res.process, '日晒');
    assert.equal(res.roast, '中浅烘');
    assert.equal(res.date, '2026-12-01');
    assert.equal(res.soe, 1);
    assert.ok(res.flavors.includes('花香'));
    assert.ok(res.flavors.includes('莓果'));
    assert.ok(res.recipe.includes('粉 18-19 g'));
    assert.ok(res.recipe.includes('液 34-36 g'));
    assert.ok(res.recipe.includes('26-30 s'));
  });
});

describe('Logic 合并、对比与 O(N) 预计算', () => {
  it('mergeDocs 支持墓碑时间戳复活、过期墓碑清理以及非空设备间词表与配置合并', () => {
    const now = Date.now();
    const local = Model.newDoc();
    local.updatedAt = now - 5000;
    local.customTags = ['白桃'];
    local.tasterNames = ['妈妈'];
    local.beans = [{
      id: 'b1', name: '旧豆名', roast: '中烘', roastDate: '2026-12-01',
      baseline: Logic.copySnapshot(Model.DEFAULT_BASE), note: '', packG: '200', packPrice: '68',
      packLeft: '', packLeftAt: '', img: '', updatedAt: now - 10000
    }];
    local.shots = [{
      id: 's1', createdAt: '2026-12-10T08:00:00.000Z', schema: Model.SCHEMA, beanId: 'b1', presetId: 'kd360x',
      dose: '18', grind: '22', temp: '92', yield: '36', time: '28', mode: '恒压', pressure: '9',
      curve: '', pre: '时间:4s', ramp: '高', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'pressure', opMode: '预设分段', taste: ['柑橘'], star: 4, sensory: Model.zeroSensory(),
      defects: [], note: '', tasters: [], machine: { espresso: 'A', grinder: 'B' }, beanAge: 9,
      updatedAt: now - 2000 // 比远端墓碑更新！应当被保留（复活）
    }];
    // 超过 180 天的陈旧墓碑应被 GC 清理
    local.deleted = [{ id: 'ancient', kind: 'shot', at: now - 200 * 86400000 }];

    const remote = Model.newDoc();
    remote.updatedAt = now;
    remote.nickname = '新昵称';
    remote.customTags = ['话梅', '白桃'];
    remote.tasterNames = ['爸爸'];
    remote.modes = [...remote.modes, '低温长萃'];
    remote.deleted = [
      { id: 's1', kind: 'shot', at: now - 8000 }, // 早于 s1.updatedAt
      { id: 'b1', kind: 'bean', at: now - 1000 }  // 晚于 b1.updatedAt -> b1 应被删
    ];

    const merged = Logic.mergeDocs(local, remote);
    assert.equal(merged.beans.length, 0, '旧于墓碑的豆子应被删除');
    assert.equal(merged.shots.length, 1, '新于墓碑修改过的记录应保留而非误删');
    assert.ok(!merged.deleted.some((t) => t.id === 'ancient'), '超过 180 天的墓碑应被自动回收');
    assert.ok(!merged.deleted.some((t) => t.id === 's1'), '已复活记录的旧墓碑应被移除');
    assert.deepEqual(merged.customTags, ['白桃', '话梅'], '非空设备间应合并自定义风味词');
    assert.deepEqual(merged.tasterNames, ['妈妈', '爸爸'], '非空设备间应合并品鉴人列表');
    assert.ok(merged.modes.includes('低温长萃'), '新设备添加的自定义模式应同步');
    assert.equal(merged.nickname, '新昵称', '较新文档的昵称应同步');
  });

  it('恒流模式对比文案显示流速而非压力，无星级记录取最新一杯，且预计算索引准确', () => {
    assert.equal(Logic.diffLabelOf('pressure', 'kd360x', '恒流'), '流速');
    assert.equal(Logic.diffLabelOf('pressure', 'kd360x', '恒压'), '压力');

    const doc = Model.newDoc();
    doc.beans = [{
      id: 'b1', name: '耶加', roast: '浅烘', roastDate: '2026-12-01',
      baseline: Logic.copySnapshot(Model.DEFAULT_BASE), note: '', packG: '200', packPrice: '80',
      packLeft: '', packLeftAt: '', img: '', updatedAt: 1
    }];
    const newer = {
      id: 's-new', createdAt: '2026-12-12T09:00:00.000Z', schema: Model.SCHEMA, beanId: 'b1', presetId: 'kd360x',
      dose: '18.0', grind: '21', temp: '93', yield: '36', time: '29', mode: '恒流', pressure: '2.2',
      curve: '', pre: '时间:4s', ramp: '高', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'flow', opMode: '预设分段', taste: ['花香', '柑橘'], star: 0,
      sensory: { acidity: 4, sweetness: 5, body: 3, aftertaste: 4, bitterness: 1 },
      defects: [], note: '', tasters: [], machine: { espresso: 'A', grinder: 'B' }, beanAge: 11, updatedAt: 2
    };
    const older = {
      ...newer,
      id: 's-old',
      createdAt: '2026-12-11T09:00:00.000Z',
      grind: '22',
      pressure: '2.0',
      updatedAt: 1
    };
    doc.shots = [newer, older];

    // 均未打星时应取最新一杯 s-new，而非最早调磨杯 s-old
    assert.equal(Logic.bestShotOf(doc.shots).id, 's-new');

    const an = Logic.buildDocAnalytics(doc, new Date('2026-12-13T12:00:00.000Z').getTime());
    assert.equal(an.stockSummary.grams, 164); // 200 - 36
    const diffPrev = an.diffPrevByShot.get('s-new');
    assert.ok(diffPrev.includes('研磨度 22→21'));
    assert.ok(diffPrev.includes('流速 2→2.2'), `实际 diff: ${diffPrev}`);
  });
});

describe('BrewSession 蓝牙秤称豆与萃取状态机 & BeanDraft', () => {
  it('称豆稳定 5 秒后自动产出粉量，萃取流量归零 2.5 秒后自动落数', () => {
    const s = new BrewMod.BrewSession();
    s.armDose();
    let ev = s.onReading({ elapsedMs: 0, weight: 18.2, flow: 0.02, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 1000);
    assert.equal(ev.kind, 'none');
    ev = s.onReading({ elapsedMs: 0, weight: 18.2, flow: 0.01, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 6100);
    assert.equal(ev.kind, 'dose');
    assert.equal(ev.doseText, '18.2');

    // 开始萃取：首滴 -> 流速采样 -> 流量归零 2.6 秒自动结束
    s.beginBrew('28', 10000);
    s.onReading({ elapsedMs: 1000, weight: 1.2, flow: 1.4, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 13000);
    s.onReading({ elapsedMs: 26000, weight: 36.2, flow: 1.1, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 38000);
    s.onReading({ elapsedMs: 27000, weight: 36.4, flow: 0.02, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 38500);
    const finEv = s.onReading({ elapsedMs: 27000, weight: 36.4, flow: 0.0, battery: 90, standbyMin: 10, beep: 1, smoothing: true }, 41100);
    assert.equal(finEv.kind, 'brew-finished');
    assert.equal(finEv.finish.yieldText, '36.4');
    assert.equal(finEv.finish.timeText, '25.0');
    assert.ok(finEv.finish.samples.length >= 2);
  });

  it('BeanDraft 统一新建与编辑草稿，支持保守填充扫描结果而不覆盖已有值', () => {
    let draft = DraftMod.newBeanDraft(false);
    draft = DraftMod.draftSetField(draft, 'name', '手填名称');
    const applied = DraftMod.applyScanToDraft(draft, {
      name: 'OCR名称', brand: 'SOE LAB', packG: '250', roast: '浅烘', date: '2026-12-05',
      country: '巴拿马', region: '波奎特', altitude: '1750', variety: '瑰夏', process: '水洗',
      soe: 1, flavors: ['花香', '柑橘'], recipe: '粉 18 g · 液 36 g'
    });
    assert.equal(applied.draft.name, '手填名称', '手填过的字段不应被扫描覆盖');
    assert.equal(applied.draft.brand, 'SOE LAB');
    assert.equal(applied.draft.roast, '浅烘');
    assert.equal(applied.draft.soe, true);
    assert.deepEqual(applied.draft.flavor, ['花香', '柑橘']);
  });
});

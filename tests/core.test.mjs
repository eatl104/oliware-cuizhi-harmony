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

  it('analyzeScreenProfile 正确计算平滑液流、首滴时间、粉饼阻力与疑似通道效应', () => {
    const samples = [];
    // 0..4s 预浸（无液重）
    for (let ms = 0; ms <= 4000; ms += 200) {
      samples.push({ ms, pressure: 2.0, flow: 2.5, weight: 0, state: 1 });
    }
    // 4.2..14s 稳定出液：9 bar，液流 1.5 g/s -> R ≈ 9 / 2.25 = 4.0
    let w = 0;
    for (let ms = 4200; ms <= 14000; ms += 200) {
      w += 0.3; // 1.5 g/s
      samples.push({ ms, pressure: 9.0, flow: 1.5, weight: Math.round(w * 10) / 10, state: 2 });
    }
    // 14.2..20s 通道效应：压力仍在 9 bar，但液流突增到 3.5 g/s -> R 骤降到 ≈ 0.73 (< 62%)
    for (let ms = 14200; ms <= 20000; ms += 200) {
      w += 0.7; // 3.5 g/s
      samples.push({ ms, pressure: 9.0, flow: 3.5, weight: Math.round(w * 10) / 10, state: 2 });
    }
    const profile = {
      version: 2, duration: 20, preinfSec: 4, mode: '实时直采',
      hasPressure: true, hasFlow: true, pressureMax: 9, flowMax: 3.5,
      weightMax: w, status: 'ok', samples, extractedAt: '2026-12-24T00:00:00.000Z'
    };
    const res = Logic.analyzeScreenProfile(profile);
    assert.equal(res.hasLiquidFlow, true);
    assert.equal(res.hasResistance, true);
    assert.ok(res.firstDripSec >= 4.0 && res.firstDripSec <= 5.0, `首滴时间异常: ${res.firstDripSec}`);
    assert.ok(res.peakLiquidFlow >= 2.8 && res.peakLiquidFlow <= 4.0, `峰值液流异常: ${res.peakLiquidFlow}`);
    assert.ok(res.channelingMs >= 14200 && res.channelingMs <= 18000, `应检测到通道效应: ${res.channelingMs}`);
  });

  it('parseOliwareShotBin 精确解析 Oliware v4 机内萃取 .bin 曲线', () => {
    const channelLen = 10;
    const traceCount = 4;
    const buf = new Uint8Array(64 + channelLen + traceCount * 10);
    const dv = new DataView(buf.buffer);
    buf[0] = 4; // rec_v
    dv.setUint16(2, 42, true); // shot number
    dv.setUint32(8, 28000, true); // duration_ms
    dv.setUint16(12, 5000, true); // preinf_ms
    dv.setUint16(14, 200, true); // period_ms
    dv.setUint16(16, channelLen, true);
    dv.setInt16(18, 365, true); // weight_dg = 36.5g
    buf[30] = 93; // temperature_c
    dv.setUint16(32, traceCount, true);
    const name = 'Classic';
    for (let i = 0; i < name.length; i++) buf[40 + i] = name.charCodeAt(i);

    const traceOff = 64 + channelLen;
    const pts = [
      [0, 200, 200, 150, 0],
      [50, 300, 300, 120, 10],
      [150, 900, 900, 210, 180],
      [280, 880, 880, 190, 365]
    ];
    pts.forEach((p, idx) => {
      const o = traceOff + idx * 10;
      dv.setUint16(o, p[0], true);
      dv.setUint16(o + 2, p[1], true);
      dv.setUint16(o + 4, p[2], true);
      dv.setUint16(o + 6, p[3], true);
      dv.setUint16(o + 8, p[4], true);
    });

    const parsed = Logic.parseOliwareShotBin(buf);
    assert.ok(parsed !== null);
    assert.equal(parsed.number, 42);
    assert.equal(parsed.profileName, 'Classic');
    assert.equal(parsed.durationSec, 28);
    assert.equal(parsed.preinfSec, 5);
    assert.equal(parsed.weightG, 36.5);
    assert.equal(parsed.tempC, 93);
    assert.equal(parsed.peakBar, 9);
    assert.equal(parsed.profile.samples.length, 4);
    assert.equal(parsed.profile.samples[2].pressure, 9);
    assert.equal(parsed.profile.samples[2].targetPressure, 9);
    assert.equal(parsed.profile.targetTemp, 93);
    assert.equal(parsed.profile.samples[2].flow, 2.1);
    assert.equal(parsed.profile.samples[3].weight, 36.5);

    const planBin = Logic.buildTargetPlan(parsed.profile, null);
    assert.equal(planBin.source, 'bin');
    assert.equal(planBin.targetTemp, 93);
    assert.equal(planBin.pressurePoints.length, 4);
    assert.ok(planBin.markers.some((m) => m.label === '主萃'), '应包含主萃阶段标记');

    // 验证 AI 调参诊断 Prompt 完整包含豆子、曲线特征与历史对比
    const bean = {
      id: 'b1', name: '耶加雪菲日晒', roaster: '某烘焙商', country: '埃塞俄比亚',
      process: '日晒', roast: '浅烘', roastDate: '2026-12-10',
      baseline: Logic.copySnapshot(Model.DEFAULT_BASE), note: '花香明显',
      packG: '200', packPrice: '98', packLeft: '', packLeftAt: '', img: '', updatedAt: 1
    };
    const shot = {
      id: 's1', createdAt: '2026-12-24T08:00:00.000Z', schema: Model.SCHEMA, beanId: 'b1', presetId: 'kd360x',
      dose: '18.0', grind: '21', temp: '93', yield: '36.5', time: '28', mode: '恒压', pressure: '9',
      curve: '', pre: '时间:5s', ramp: '中', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'pressure', opMode: '预设分段', taste: ['柑橘', '茉莉'], star: 4,
      sensory: { acidity: 4, sweetness: 4, body: 3, aftertaste: 4, bitterness: 1 },
      defects: [], note: '尾段偏快', tasters: [], machine: { espresso: 'Oliware', grinder: 'DF64' },
      beanAge: 14, screenProfile: parsed.profile, updatedAt: 2
    };
    const prompt = Logic.buildAiBrewPrompt(bean, shot, [shot]);
    assert.ok(prompt.includes('耶加雪菲日晒'), '应包含豆名');
    assert.ok(prompt.includes('埃塞俄比亚'), '应包含产地');
    assert.ok(prompt.includes('峰值压力 9.0 bar'), '应包含曲线峰值压');
    assert.ok(prompt.includes('柑橘 / 茉莉'), '应包含风味词');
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

describe('Web 同步优化：暖白编辑风统一配色、方案名称映射、安全限幅与单条分享', () => {
  it('统一使用暖白编辑风（非黑色背景）且 themeOf 对任意主题名均返回暖白香槟金配色', () => {
    const doc = Model.newDoc();
    assert.equal(Model.themeOf('').bg, '#F4F1EA');
    assert.equal(Model.themeOf('obsidian').bg, '#F4F1EA');
    assert.equal(Model.themeOf('classic').brand, '#B6873C');
    assert.equal(Model.themeOf(doc.theme).onBrand, '#FFFFFF');
  });

  it('dispProfileName 支持精确匹配、最长前缀匹配与自定义别名覆盖，并过滤危险键', () => {
    const raw = JSON.parse('{"__proto__":{"polluted":1},"constructor":"bad","prototype":"bad","Classic":"自定义经典","MyProf":"我的方案"}');
    const clean = Logic.sanitizeProfileAliases(raw);
    assert.equal(Object.prototype.hasOwnProperty.call(clean, '__proto__'), false);
    assert.equal(Object.prototype.hasOwnProperty.call(clean, 'constructor'), false);
    assert.equal(Object.prototype.hasOwnProperty.call(clean, 'prototype'), false);
    assert.equal(clean.Classic, '自定义经典');
    assert.equal(clean.MyProf, '我的方案');

    assert.equal(Logic.dispProfileName('Classic'), '经典意式');
    assert.equal(Logic.dispProfileName('Classic · 93C'), '经典意式 · 93C');
    assert.equal(Logic.dispProfileName('Classic · 93C', clean), '自定义经典 · 93C');
    assert.equal(Logic.dispProfileName('MyProf', clean), '我的方案');
    assert.equal(Logic.inferModeFromProfile('Flow'), '变流');
    assert.equal(Logic.inferModeFromProfile('Lever'), '变压');
    assert.equal(Logic.inferModeFromProfile('Classic'), '恒压');
  });

  it('normalizeDoc 对星级与五维打分做 0..5 限幅，防止超大数值或 NaN 异常', () => {
    const dirty = {
      theme: '',
      profileAliases: JSON.parse('{"constructor":"x","Lever":"拉杆自定义"}'),
      shots: [{
        id: 's-bad',
        createdAt: '2026-12-24T08:00:00.000Z',
        star: 999999,
        sensory: { acidity: -3, sweetness: 12, body: NaN, aftertaste: Infinity, bitterness: 3 }
      }]
    };
    const norm = Logic.normalizeDoc(dirty);
    assert.equal(norm.theme, 'obsidian');
    assert.equal(norm.shots[0].star, 5);
    assert.equal(norm.shots[0].sensory.acidity, 0);
    assert.equal(norm.shots[0].sensory.sweetness, 5);
    assert.equal(norm.shots[0].sensory.body, 0);
    assert.equal(norm.shots[0].sensory.aftertaste, 0);
    assert.equal(norm.shots[0].sensory.bitterness, 3);
    assert.equal(norm.profileAliases.Lever, '拉杆自定义');
    assert.equal(Object.prototype.hasOwnProperty.call(norm.profileAliases, 'constructor'), false);
    assert.equal(Logic.starStr(999999), '★★★★★');
    assert.equal(Logic.starStr(NaN), '☆☆☆☆☆');
  });

  it('buildSingleShotExport 与 buildShotShareText 生成与网页版互通的单条分享载荷', () => {
    const shot = {
      id: 's-share', createdAt: '2026-12-24T08:00:00.000Z', schema: Model.SCHEMA, beanId: 'b1', presetId: 'kd360x',
      dose: '18.0', grind: '22', temp: '93', yield: '36.0', time: '28', mode: '变压', pressure: '9',
      curve: 'Lever · 93C', pre: '时间:4s', ramp: '高', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'pressure', opMode: '预设分段', taste: ['柑橘', '蜂蜜'], star: 5,
      sensory: Model.zeroSensory(), defects: [], note: '甜感突出', tasters: [],
      machine: { espresso: 'Oliware', grinder: 'DF64' }, beanAge: 10, updatedAt: 1
    };
    const bean = {
      id: 'b1', name: '花魁 8.0', roast: '中浅烘', roastDate: '2026-12-14',
      baseline: Logic.copySnapshot(Model.DEFAULT_BASE), note: '', packG: '200', packPrice: '88',
      packLeft: '', packLeftAt: '', img: '', updatedAt: 1
    };
    const exp = Logic.buildSingleShotExport(shot, bean, shot.machine, { 'Lever': '手拉杆' });
    assert.equal(exp.kind, 'single-shot');
    assert.equal(exp.shots[0].id, 's-share');
    assert.equal(exp.beans[0].name, '花魁 8.0');
    assert.equal(exp.profileAliases.Lever, '手拉杆');

    const txt = Logic.buildShotShareText(shot, bean, { 'Lever': '手拉杆' });
    assert.ok(txt.includes('花魁 8.0'));
    assert.ok(txt.includes('手拉杆 · 93C'));
    assert.ok(txt.includes('粉 18.0g → 液 36.0g'));
  });
});

describe('代码审核修复与方案 2（单卡多批次复购）', () => {
  it('copyScreenProfile 保留 targetFlow 字段', () => {
    const sp = {
      version: 2, duration: 28, mode: 'Flow', hasPressure: true, hasFlow: true,
      pressureMax: 8.5, flowMax: 2.5, status: 'ok', extractedAt: '2026-12-24T08:00:00.000Z',
      samples: [
        { ms: 1000, pressure: 6.2, flow: 2.0, targetPressure: 6.5, targetFlow: 2.2 },
        { ms: 2000, pressure: 8.5, flow: 2.4, targetPressure: 9.0, targetFlow: 2.5 }
      ]
    };
    const copied = Logic.copyScreenProfile(sp);
    assert.equal(copied.samples[0].targetPressure, 6.5);
    assert.equal(copied.samples[0].targetFlow, 2.2);
    assert.equal(copied.samples[1].targetFlow, 2.5);
  });

  it('mergeImportedPayload 在单条分享导入时不覆盖本地主题、昵称与设备', () => {
    const local = Model.newDoc();
    local.updatedAt = 1000;
    local.theme = 'obsidian';
    local.nickname = '本机咖啡师';
    local.machine = { espresso: 'KD-360X · Oliware', grinder: 'DF64V3' };

    const incoming = Model.newDoc();
    incoming.updatedAt = 9999999999999; // 远大于本机
    incoming.theme = 'classic';
    incoming.nickname = '他人昵称';
    incoming.machine = { espresso: '他人机器', grinder: '他人磨豆机' };
    incoming.profileAliases = { 'CustomFlow': '自定义变流' };
    incoming.shots = [{
      id: 's-shared', createdAt: '2026-12-24T09:00:00.000Z', schema: Model.SCHEMA, beanId: '', presetId: 'kd360x',
      dose: '18', grind: '20', temp: '93', yield: '36', time: '28', mode: '变流', pressure: '2.2',
      curve: 'CustomFlow', pre: '无', ramp: '中', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'flow', opMode: '预设分段', taste: ['花香'], star: 5, sensory: Model.zeroSensory(),
      defects: [], note: '', tasters: [], machine: { espresso: '他人机器', grinder: '他人磨豆机' },
      beanAge: 7, updatedAt: 9999999999999
    }];

    const merged = Logic.mergeImportedPayload(local, incoming, true);
    assert.equal(merged.theme, 'obsidian', '单条分享不应覆盖本机皮肤');
    assert.equal(merged.nickname, '本机咖啡师', '单条分享不应覆盖本机昵称');
    assert.equal(merged.machine.espresso, 'KD-360X · Oliware', '单条分享不应覆盖本机设备');
    assert.equal(merged.profileAliases.CustomFlow, '自定义变流', '应合并分享携带的方案别名');
    assert.equal(merged.shots.length, 1);
    assert.equal(merged.shots[0].id, 's-shared');
  });

  it('单卡多批次：复购新批自动归档旧批、隔离本包余量、保留历史养豆天数与基线', () => {
    const bean = {
      id: 'b-multi', name: '花魁 8.0', roast: '中浅烘', roastDate: '2026-11-01',
      baseline: Logic.copySnapshot(Model.DEFAULT_BASE), note: '', packG: '250', packPrice: '98',
      packLeft: '', packLeftAt: '', img: '', lifeStatus: '已喝完', updatedAt: 1000
    };
    const oldShot = {
      id: 's-old-batch', createdAt: '2026-11-11T08:00:00.000Z', schema: Model.SCHEMA, beanId: 'b-multi', presetId: 'kd360x',
      dose: '20', grind: '21', temp: '93', yield: '40', time: '28', mode: '恒压', pressure: '9',
      curve: '', pre: '无', ramp: '中', rpm: '', grindNote: '', misc: '', segs: [],
      segKind: 'pressure', opMode: '预设分段', taste: [], star: 4, sensory: Model.zeroSensory(),
      defects: [], note: '', tasters: [], machine: { espresso: 'Oliware', grinder: 'DF64' },
      beanAge: 10, updatedAt: 1001
    };

    // 登记复购第 2 批
    const updated = Logic.addBeanBatch(bean, '2026-12-20', '200', '88', '双十二复购', '2026-12-21T00:00:00.000Z');
    assert.equal(Logic.batchCountOf(updated), 2);
    assert.equal(updated.lifeStatus, '正在喝', '复购后应自动切回正在喝');
    assert.equal(updated.roastDate, '2026-12-20', '顶层字段应镜像当前批次烘焙日');
    assert.equal(updated.packG, '200', '顶层字段应镜像当前批次包装克重');
    assert.equal(updated.packPrice, '88');
    assert.ok(updated.batches[0].finishedAt, '第 1 批应自动标记归档时间');
    assert.ok(!updated.batches[1].finishedAt, '第 2 批应为当前活跃批次');

    const active = Logic.activeBatchOf(updated);
    assert.equal(active.id, updated.batches[1].id);

    // 第 2 批喝掉 18g
    const newShot = {
      ...oldShot,
      id: 's-new-batch',
      batchId: active.id,
      createdAt: '2026-12-24T08:00:00.000Z',
      dose: '18',
      beanAge: 4,
      updatedAt: 2000
    };

    // beanUsage 仅扣除第 2 批的 18g（200 - 18 = 182g），不扣第 1 批的 20g
    const u = Logic.beanUsage(updated, [newShot, oldShot]);
    assert.equal(u.used, 18);
    assert.equal(u.left, 182);

    // 历史杯养豆天数保持 10 天，新批次杯为 4 天
    assert.equal(Logic.shotBeanAge(updated, oldShot), 10);
    assert.equal(Logic.shotBeanAge(updated, newShot), 4);

    // 校准当前批次余量并同步到 batches
    updated.packLeft = '150';
    updated.packLeftAt = '2026-12-24T09:00:00.000Z';
    Logic.syncActiveBatchFromBean(updated);
    assert.equal(updated.batches[1].packLeft, '150');
    assert.equal(updated.batches[0].packLeft, '');

    // 编辑豆卡表单不应丢失 batches 列表
    const draft = DraftMod.editBeanDraft(updated);
    const savedFromDraft = DraftMod.buildBeanFromDraft(draft, updated, null);
    assert.equal(Logic.batchCountOf(savedFromDraft), 2);
    assert.equal(savedFromDraft.batches[1].packLeft, '150');
  });
});

describe('机内萃取方案解析（GET /api/profiles）与自动填充映射', () => {
  it('parseOliwareProfilesJson 精确解析固件对象数组并兼容纯字符串数组', () => {
    const fwJson = JSON.stringify({
      active: 1,
      profiles: [
        { i: 0, n: 'Classic', m: 0, tc: 92, tw: 36, pre: 4, c: [[90, 28, 2]] },
        { i: 1, n: 'Lever', m: 0, tc: 93, tw: 40, pre: 6, c: [[30, 5, 1], [90, 15, 2], [60, 12, 3]] },
        { i: 2, n: 'Flow · Light', m: 1, tc: 94, tw: 45, pre: 0, c: [[20, 10, 1], [28, 20, 2]] },
        { i: 3, n: 'Manual Pressure', m: 0, tc: 92, tw: 0, pre: 0, c: [] }
      ]
    });
    const list = Logic.parseOliwareProfilesJson(fwJson);
    assert.equal(list.length, 4);
    assert.equal(list[0].active, false);
    assert.equal(list[1].active, true);
    assert.equal(list[1].name, 'Lever');
    assert.equal(list[1].targetTemp, 93);
    assert.equal(list[1].targetWeight, 40);
    assert.equal(list[1].preinfSec, 6);
    assert.equal(list[1].steps.length, 3);
    assert.equal(list[1].steps[1].target, 9);

    const legacy = Logic.parseOliwareProfilesJson(JSON.stringify({ active: 0, profiles: ['Classic', 'Flow'] }));
    assert.equal(legacy.length, 2);
    assert.equal(legacy[0].active, true);
    assert.equal(legacy[1].mode, 1);
  });

  it('mapMachineProfileToParams 正确映射恒压、变压分段、变流分段与手动方案', () => {
    const classic = Logic.mapMachineProfileToParams({
      idx: 0, name: 'Classic', active: true, mode: 0, targetTemp: 92, targetWeight: 36, preinfSec: 4,
      steps: [{ target: 9, durSec: 28, rampSec: 2 }]
    });
    assert.equal(classic.mode, '恒压');
    assert.equal(classic.segKind, 'pressure');
    assert.equal(classic.temp, '92');
    assert.equal(classic.yield, '36');
    assert.equal(classic.preMode, '时间');
    assert.equal(classic.preVal, '4');
    assert.equal(classic.pressure, '9');
    assert.equal(classic.curve, 'Classic');

    const lever = Logic.mapMachineProfileToParams({
      idx: 1, name: 'Lever', active: false, mode: 0, targetTemp: 93, targetWeight: 40, preinfSec: 6,
      steps: [
        { target: 3, durSec: 5, rampSec: 1 },
        { target: 9, durSec: 15, rampSec: 2 },
        { target: 6, durSec: 0, rampSec: 2 }
      ]
    });
    assert.equal(lever.mode, '变压');
    assert.equal(lever.segs.length, 3);
    assert.equal(lever.segs[0].p, '3');
    assert.equal(lever.segs[0].trig, '到时间');
    assert.equal(lever.segs[0].until, '5 s');
    assert.equal(lever.segs[2].trig, '到液量');
    assert.equal(lever.segs[2].until, '40 ml');
    assert.equal(lever.pressure, '9');

    const flow = Logic.mapMachineProfileToParams({
      idx: 2, name: 'Flow · Light', active: false, mode: 1, targetTemp: 94, targetWeight: 45, preinfSec: 0,
      steps: [
        { target: 2, durSec: 10, rampSec: 1 },
        { target: 2.8, durSec: 20, rampSec: 2 }
      ]
    });
    assert.equal(flow.mode, '变流');
    assert.equal(flow.segKind, 'flow');
    assert.equal(flow.preMode, '无');
    assert.equal(flow.preVal, '0');
    assert.equal(flow.segs[1].flow, '2.8');

    const manual = Logic.mapMachineProfileToParams({
      idx: 3, name: 'Manual Pressure', active: false, mode: 0, targetTemp: 92, targetWeight: 0, preinfSec: 0,
      steps: []
    });
    assert.equal(manual.mode, '变压');
    assert.equal(manual.opMode, '手动实时');
    assert.equal(manual.yield, '');

    const plan = Logic.buildMachineProfilePlan({
      idx: 1, name: 'Lever', active: true, mode: 0, targetTemp: 93, targetWeight: 40, preinfSec: 5,
      steps: [{ target: 9, durSec: 15, rampSec: 2 }, { target: 6, durSec: 10, rampSec: 3 }]
    });
    assert.ok(plan !== null);
    assert.equal(plan.mode, 'pressure');
    assert.equal(plan.preinfSec, 5);
    assert.equal(plan.totalSec, 30);
    assert.ok(plan.points.length >= 6);
    assert.equal(Logic.buildMachineProfilePlan(null), null);
  });

  it('豆子默认萃取方案（defaultProfile）在 BeanDraft 与 normalizeDoc 中完整保存与透传', () => {
    let draft = DraftMod.newBeanDraft(false);
    draft = DraftMod.draftSetField(draft, 'name', '花魁日晒');
    draft = DraftMod.draftSetField(draft, 'defaultProfile', 'Lever');
    assert.equal(DraftMod.draftGetField(draft, 'defaultProfile'), 'Lever');

    const created = DraftMod.buildBeanFromDraft(draft, undefined, null);
    assert.equal(created.defaultProfile, 'Lever');

    const editDraft = DraftMod.editBeanDraft(created);
    assert.equal(editDraft.defaultProfile, 'Lever');
    const clearedDraft = DraftMod.draftSetField(editDraft, 'defaultProfile', '');
    const updated = DraftMod.buildBeanFromDraft(clearedDraft, created, null);
    assert.equal(updated.defaultProfile, undefined);

    const doc = Model.newDoc();
    doc.beans = [{ ...created, defaultProfile: '  Bloom  ' }, { ...updated, id: 'b2', defaultProfile: '   ' }];
    const norm = Logic.normalizeDoc(doc);
    assert.equal(norm.beans[0].defaultProfile, 'Bloom');
    assert.equal(norm.beans[1].defaultProfile, undefined);
  });

  it('保存方式/自定义养豆期与规则生效，常温不叠加 storageExtraDays', () => {
    let draft = DraftMod.newBeanDraft(false);
    draft = DraftMod.draftSetField(draft, 'name', '测试豆');
    draft = DraftMod.draftSetField(draft, 'roast', '浅烘');
    draft = DraftMod.draftSetField(draft, 'date', '2026-12-01');
    draft = DraftMod.draftSetField(draft, 'storageMode', '冷藏');
    draft = DraftMod.draftSetField(draft, 'storageExtra', '20');
    draft = DraftMod.draftSetField(draft, 'restMin', '5');
    draft = DraftMod.draftSetField(draft, 'restMax', '30');
    const bean = DraftMod.buildBeanFromDraft(draft, undefined, null);
    assert.equal(bean.storageMode, '冷藏');
    assert.equal(bean.storageExtraDays, 20);
    assert.equal(bean.restMinDays, 5);
    assert.equal(bean.restMaxDays, 30);
    const win = Logic.effectiveRestWindow(bean, {});
    assert.equal(win.min, 5);
    assert.equal(win.max, 50);

    draft = DraftMod.draftSetField(draft, 'storageMode', '常温');
    const normal = DraftMod.buildBeanFromDraft(draft, undefined, null);
    assert.equal(normal.storageMode, undefined);
    assert.equal(normal.storageExtraDays, undefined);
    assert.equal(Logic.effectiveRestWindow(normal, {}).max, 30);

    const rules = { 'brand:测试烘焙': { min: 10, max: 20 }, 'roast:浅烘': { min: 3, max: 8 } };
    const ruleBean = { ...normal, brand: '测试烘焙' };
    const ruleWin = Logic.effectiveRestWindow(ruleBean, rules);
    assert.equal(ruleWin.min, 5);
    assert.equal(ruleWin.max, 30);
  });

  it('addDaysIso 与分装克重计算边界', () => {
    assert.equal(Logic.addDaysIso('2026-12-01', 30), '2026-12-31');
    assert.equal(Logic.addDaysIso('2026-02-28', 1), '2026-03-01');
    assert.equal(Logic.addDaysIso('', 5), '');
  });
});

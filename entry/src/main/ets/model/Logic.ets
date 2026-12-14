import {
  AppDoc, Bean, BeanUsageRow, CmpRow, DEFAULT_BASE, FlowSample, LogFilter, MachineCombo,
  PRESETS, Preset, SENS, Sensory, Seg, ScreenProfile, ScreenSample, Shot, Snapshot, StockSummary,
  TasteCount, Taster, Tombstone, sensorOf, zeroSensory
} from './Model';

export interface Derived {
  ratio: string;
  flow: string;
}

export interface Diff {
  k: string;
  a: string;
  b: string;
}

export interface Usage {
  pg: number;
  pp: number;
  used: number;
  left: number;
  calib: boolean;
  calibAt: string;
  after: number;
}

export interface RestWindow {
  min: number;
  max: number;
  tip: string;
}

export interface PreParts {
  mode: string;
  val: number;
  bar: string;
  flow: string;
}

export function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function iso(d: Date): string {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export function todayIso(): string {
  return iso(new Date());
}

export function uuid(): string {
  return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
}

export function num(v: string): number {
  const n: number = parseFloat(v);
  return isNaN(n) ? 0 : n;
}

export function daysSince(dateStr: string): number {
  if (!dateStr) {
    return 0;
  }
  const t: number = new Date(`${dateStr}T00:00:00`).getTime();
  if (isNaN(t)) {
    return 0;
  }
  const d: number = Math.floor((Date.now() - t) / 86400000);
  return d < 0 ? 0 : d;
}

export function ageOn(roastDate: string, createdAt: string): number {
  if (!roastDate) {
    return -1;
  }
  const base: Date = createdAt ? new Date(createdAt) : new Date();
  const t: number = base.getTime() - new Date(`${roastDate}T00:00:00`).getTime();
  const d: number = Math.floor(t / 86400000);
  return d < 0 ? 0 : d;
}

export function restWindow(roast: string): RestWindow {
  if (/深/.test(roast) && !/中深/.test(roast)) {
    return { min: 5, max: 14, tip: '深烘排气快' };
  }
  if (/中深/.test(roast)) {
    return { min: 6, max: 18, tip: '中深烘' };
  }
  if (/浅/.test(roast) && !/中浅/.test(roast)) {
    return { min: 10, max: 21, tip: '浅烘排气慢' };
  }
  if (/中浅/.test(roast)) {
    return { min: 8, max: 20, tip: '中浅烘' };
  }
  return { min: 7, max: 21, tip: '中烘' };
}

export function fmtN(g: number): string {
  const r: number = Math.round(g);
  return r >= 1000 ? `${(r / 1000).toFixed(1)}k` : `${r}`;
}

export function derive(dose: string, yieldG: string, time: string): Derived {
  const d: number = num(dose);
  const y: number = num(yieldG);
  const t: number = num(time);
  return {
    ratio: d ? `1:${(y / d).toFixed(1)}` : '—',
    flow: t ? `${(y / t).toFixed(2)} g/s` : '—'
  };
}

export function starStr(n: number): string {
  const v: number = Math.max(0, Math.min(5, Math.round(n)));
  let s: string = '';
  for (let i = 0; i < 5; i++) {
    s += i < v ? '★' : '☆';
  }
  return s;
}

export function presetOf(id: string): Preset {
  if (id === 'generic') {
    return PRESETS.generic;
  }
  return PRESETS.kd360x;
}

export function modeKind(presetId: string, mode: string): string {
  const p: Preset = presetOf(presetId);
  const k: string | undefined = p.modeKind[mode];
  if (k !== undefined) {
    return k;
  }
  if (/恒流|恒速/.test(mode)) {
    return 'constFlow';
  }
  if (/变流|变速/.test(mode)) {
    return 'flow';
  }
  if (/内置|预设曲线|出厂曲线/.test(mode)) {
    return 'presetCurve';
  }
  if (/变压|多段|分段|拨杆|超萃/.test(mode)) {
    return 'pressure';
  }
  return 'const';
}

export function normMode(m: string): string {
  if (!m) {
    return m;
  }
  if (/内置|预设曲线|出厂曲线/.test(m)) {
    return '机器内置曲线';
  }
  if (/恒流|恒速/.test(m)) {
    return '恒流';
  }
  if (/变流|变速|超萃/.test(m)) {
    return '变流';
  }
  if (/变压|多段|分段|拨杆|四段/.test(m)) {
    return '变压';
  }
  if (/恒压|定量|低压|高压|配方/.test(m)) {
    return '恒压';
  }
  return m;
}

export function normTrig(t: string): string {
  if (!t) {
    return '到液量';
  }
  if (t === '到液量' || t === '到时间' || t === '手动切换') {
    return t;
  }
  if (t === '到量自动停') {
    return '到液量';
  }
  if (/时间|计时|s$/.test(t)) {
    return '到时间';
  }
  if (/点屏|拨杆|降速|手动|停/.test(t)) {
    return '手动切换';
  }
  return '到液量';
}

export function segDefaults(presetId: string, mode: string): Seg[] {
  const p: Preset = presetOf(presetId);
  const list: Seg[] | undefined = p.segMap[mode];
  if (list !== undefined) {
    return list.map((s: Seg): Seg => copySeg(s));
  }
  if (/变流|恒流|变速/.test(mode)) {
    return [{ p: '', flow: '2', until: '36 ml', trig: '到液量', sug: '', sugUnit: 's' }];
  }
  if (/分段|变压|多段|预浸/.test(mode)) {
    return [
      { p: '6', flow: '', until: '', trig: '手动切换', sug: '', sugUnit: 's' },
      { p: '9', flow: '', until: '36 ml', trig: '到液量', sug: '', sugUnit: 's' }
    ];
  }
  return [{ p: '9', flow: '', until: '36 ml', trig: '到液量', sug: '', sugUnit: 's' }];
}

export function copySeg(s: Seg): Seg {
  return { p: s.p || '', flow: s.flow || '', until: s.until || '', trig: s.trig || '到液量',
    sug: s.sug || '', sugUnit: s.sugUnit || 's' };
}

export function cmpFields(presetId: string, mode: string): string[] {
  const k: string = modeKind(presetId, mode);
  if (k === 'const' || k === 'constFlow') {
    return ['dose', 'grind', 'temp', 'yield', 'time', 'mode', 'pressure'];
  }
  if (k === 'presetCurve') {
    return ['dose', 'grind', 'temp', 'yield', 'time', 'mode', 'curve'];
  }
  return ['dose', 'grind', 'temp', 'yield', 'time', 'mode', 'segs', 'op'];
}

export function diffLabelOf(k: string, presetId: string = 'kd360x', mode: string = ''): string {
  if (k === 'dose') {
    return '粉量';
  }
  if (k === 'grind') {
    return '研磨度';
  }
  if (k === 'temp') {
    return '水温';
  }
  if (k === 'yield') {
    return '液重';
  }
  if (k === 'time') {
    return '时间';
  }
  if (k === 'mode') {
    return '模式';
  }
  if (k === 'pressure') {
    return modeKind(presetId, mode) === 'constFlow' ? '流速' : '压力';
  }
  if (k === 'curve') {
    return '曲线';
  }
  if (k === 'op') {
    return '操作';
  }
  if (k === 'segs') {
    return '分段';
  }
  return k;
}

export function shotRow(r: Shot): CmpRow {
  return {
    mode: r.mode, dose: r.dose, grind: r.grind, temp: r.temp, yield: r.yield, time: r.time,
    pressure: r.pressure, curve: r.curve, opMode: r.opMode, segKind: r.segKind, segs: r.segs
  };
}

export function snapRow(b: Snapshot): CmpRow {
  return {
    mode: b.mode, dose: b.dose, grind: b.grind, temp: b.temp, yield: b.yield, time: b.time,
    pressure: b.pressure, curve: b.curve, opMode: b.opMode, segKind: b.segKind, segs: b.segs
  };
}

function cmpVal(r: CmpRow, k: string): string {
  if (k === 'mode') {
    return r.mode || '';
  }
  if (k === 'dose' || k === 'grind' || k === 'temp' || k === 'yield' || k === 'time' || k === 'pressure') {
    let raw: string = '';
    if (k === 'dose') {
      raw = r.dose || '';
    } else if (k === 'grind') {
      raw = r.grind || '';
    } else if (k === 'temp') {
      raw = r.temp || '';
    } else if (k === 'yield') {
      raw = r.yield || '';
    } else if (k === 'time') {
      raw = r.time || '';
    } else {
      raw = r.pressure || '';
    }
    raw = raw.trim();
    if (raw === '') {
      return '';
    }
    const n: number = parseFloat(raw);
    return isNaN(n) ? raw : `${parseFloat(n.toFixed(3))}`;
  }
  if (k === 'curve') {
    return r.curve || '';
  }
  if (k === 'op') {
    return r.opMode || '预设分段';
  }
  if (k === 'segs') {
    if (!r.segs || r.segs.length === 0) {
      return '';
    }
    const f: boolean = r.segKind === 'flow' || /变流|变速|恒流/.test(r.mode || '');
    return r.segs.map((sg: Seg): string => {
      const set: string = f ? `流${sg.flow || '0'}` : `压${sg.p || '0'}`;
      const need: boolean = sg.trig === '到液量' || sg.trig === '到时间';
      const cut: string = `${sg.trig || ''}${need && sg.until ? `(${sg.until})` : ''}`;
      return `${set}→${cut}`;
    }).join('|');
  }
  return '';
}

export function compareRows(presetId: string, prev: CmpRow, cur: CmpRow): Diff[] {
  const modeChanged: boolean = (prev.mode || '') !== (cur.mode || '');
  const keys: string[] = modeChanged ? ['dose', 'grind', 'temp', 'yield', 'time', 'mode']
    : cmpFields(presetId, cur.mode || prev.mode);
  const out: Diff[] = [];
  keys.forEach((k: string) => {
    const a: string = cmpVal(prev, k);
    const b: string = cmpVal(cur, k);
    if (a !== b) {
      out.push({ k: k, a: a, b: b });
    }
  });
  return out;
}

export function snapshotFromShot(r: Shot): Snapshot {
  return {
    dose: r.dose, yield: r.yield, temp: r.temp, grind: r.grind, time: r.time, mode: r.mode,
    pressure: r.pressure, curve: r.curve, pre: r.pre, ramp: r.ramp, rpm: r.rpm,
    grindNote: r.grindNote, segKind: r.segKind, opMode: r.opMode,
    segs: (r.segs || []).map((s: Seg): Seg => copySeg(s))
  };
}

export function copySnapshot(s: Snapshot): Snapshot {
  const base: Snapshot = s || DEFAULT_BASE;
  return {
    dose: base.dose !== undefined ? base.dose : DEFAULT_BASE.dose,
    yield: base.yield !== undefined ? base.yield : DEFAULT_BASE.yield,
    temp: base.temp !== undefined ? base.temp : DEFAULT_BASE.temp,
    grind: base.grind !== undefined ? base.grind : DEFAULT_BASE.grind,
    time: base.time !== undefined ? base.time : DEFAULT_BASE.time,
    mode: base.mode !== undefined ? base.mode : DEFAULT_BASE.mode,
    pressure: base.pressure !== undefined ? base.pressure : DEFAULT_BASE.pressure,
    curve: base.curve || '',
    pre: base.pre || DEFAULT_BASE.pre,
    ramp: base.ramp || DEFAULT_BASE.ramp,
    rpm: base.rpm || '',
    grindNote: base.grindNote || '',
    segKind: base.segKind || 'pressure',
    opMode: base.opMode || '预设分段',
    segs: (base.segs || []).map((x: Seg): Seg => copySeg(x))
  };
}

export function segBrief(r: CmpRow): string {
  const mode: string = r.mode || '';
  if (r.opMode === '手动实时') {
    return '手动实时（过程见备注）';
  }
  if (/内置曲线/.test(mode)) {
    return r.curve || '按机器内置曲线';
  }
  const isFlow: boolean = /变流|恒流|变速/.test(mode);
  const unit: string = isFlow ? ' ml/s' : ' bar';
  if (/恒压|恒流|恒定/.test(mode)) {
    const v: string = r.pressure || '';
    return v ? `恒定 ${v}${unit}` : '—';
  }
  const arr: string[] = (r.segs || [])
    .map((s: Seg): string => (isFlow ? s.flow : s.p) || '')
    .filter((x: string): boolean => x !== '');
  if (arr.length === 0) {
    return '—';
  }
  if (arr.length === 1) {
    return `${arr[0]}${unit}`;
  }
  return `${arr.join(' → ')}${unit}`;
}

export function preShort(pre: string): string {
  if (!pre) {
    return '—';
  }
  if (pre === '不预浸' || pre === '无') {
    return '无';
  }
  return pre.replace('时间:', '').replace('容量:', '').replace('流量:', '');
}

export function encodePre(mode: string, valText: string, bar: string, flow: string): string {
  if (mode === '无') {
    return '不预浸';
  }
  let val: number = num(valText);
  if (val < 0) {
    val = 0;
  }
  if (val > 30) {
    val = 30;
  }
  if (val <= 0) {
    return '不预浸';
  }
  let core: string = mode === '流量' ? `流量:${val}ml` : `时间:${val}s`;
  if (bar) {
    core += `@${bar}bar`;
  }
  if (flow) {
    core += `@${flow}ml/s`;
  }
  return core;
}

export function decodePre(s: string): PreParts {
  let body: string = s || '';
  let bar: string = '';
  let flow: string = '';
  const at: number = body.indexOf('@');
  if (at > 0) {
    const tail: string = body.slice(at + 1);
    const fm: RegExpMatchArray | null = tail.match(/([\d.]+)ml\/s/);
    if (fm !== null) {
      flow = fm[1];
    }
    const bm: RegExpMatchArray | null = tail.match(/([\d.]+)bar/);
    if (bm !== null) {
      bar = bm[1];
    }
    body = body.slice(0, at);
  }
  if (body.indexOf('时间:') === 0) {
    return { mode: '时间', val: num(body.slice(3)) || 4, bar: bar, flow: flow };
  }
  if (body.indexOf('容量:') === 0 || body.indexOf('流量:') === 0) {
    return { mode: '流量', val: num(body.slice(3)) || 8, bar: bar, flow: flow };
  }
  if (body === '不预浸' || body === '无') {
    return { mode: '无', val: 0, bar: bar, flow: flow };
  }
  const sec: RegExpMatchArray | null = body.match(/(\d+(?:\.\d+)?)\s*s/);
  if (sec !== null) {
    return { mode: '时间', val: num(sec[1]), bar: bar, flow: flow };
  }
  return { mode: '时间', val: 0, bar: bar, flow: flow };
}

export function preBarHint(roast: string, mode: string): string {
  if (mode === '容量' || mode === '流量') {
    if (/深/.test(roast) && !/中深/.test(roast)) {
      return '建议：深烘约粉量 1 倍（18 g 粉→18 ml 水）或跳过';
    }
    if (/浅/.test(roast) && !/中浅/.test(roast)) {
      return '建议：浅烘约粉量 1.5 倍（18 g 粉→27 ml 水）';
    }
    return '建议：约粉量 1–1.5 倍（18 g 粉→18–27 ml 水）';
  }
  if (/深/.test(roast) && !/中深/.test(roast)) {
    return '建议：深烘 2–4 s 或跳过';
  }
  if (/中深/.test(roast)) {
    return '建议：中深 3–6 s';
  }
  if (/浅/.test(roast) && !/中浅/.test(roast)) {
    return '建议：浅烘 8–12 s';
  }
  if (/中浅/.test(roast)) {
    return '建议：中浅 6–9 s';
  }
  return '建议：中烘 4–8 s';
}

export function beanUsage(b: Bean, shots: Shot[]): Usage {
  const pg: number = num(b.packG);
  const pp: number = num(b.packPrice);
  const calib: number = num(b.packLeft);
  const calibAt: number = b.packLeftAt ? new Date(b.packLeftAt).getTime() : 0;
  const isCalib: boolean = b.packLeft !== '' && b.packLeft !== null && !isNaN(calib) && calib >= 0;
  const rows: Shot[] = shots.filter((r: Shot): boolean => r.beanId === b.id);
  let used: number = 0;
  let left: number = 0;
  let after: number = 0;
  if (isCalib) {
    rows.forEach((r: Shot) => {
      const t: number = new Date(r.createdAt).getTime();
      if (calibAt && t > calibAt) {
        after += num(r.dose);
      }
    });
    left = Math.max(0, calib - after);
    used = Math.max(0, pg - left);
  } else {
    rows.forEach((r: Shot) => {
      used += num(r.dose);
    });
    left = Math.max(0, pg - used);
  }
  return { pg: pg, pp: pp, used: used, left: left, calib: isCalib, calibAt: b.packLeftAt || '', after: after };
}

export function sensoryStr(s: Sensory | null): string {
  if (s === null) {
    return '';
  }
  return SENS.map((x) => `${x.label}${sensorOf(s, x.key) || '–'}`).join(' ');
}

export function filteredShots(shots: Shot[], f: LogFilter): Shot[] {
  let tStart: number = 0;
  let tEnd: number = 0;
  if (f.time && f.time !== 'all') {
    if (f.time === 'custom') {
      if (f.from) {
        tStart = new Date(`${f.from}T00:00:00`).getTime();
      }
      if (f.to) {
        tEnd = new Date(`${f.to}T23:59:59`).getTime();
      }
    } else if (f.time === 'year') {
      tStart = new Date(`${new Date().getFullYear()}-01-01T00:00:00`).getTime();
    } else {
      const d: number = parseInt(f.time, 10);
      if (d > 0) {
        tStart = Date.now() - d * 86400000;
      }
    }
  }
  return shots.filter((r: Shot): boolean => {
    if (f.bean !== 'all') {
      const id: string = r.beanId || '_none';
      if (id !== f.bean) {
        return false;
      }
    }
    if (f.mode !== 'all' && r.mode !== f.mode) {
      return false;
    }
    if (f.star && (r.star || 0) < f.star) {
      return false;
    }
    if (tStart || tEnd) {
      const ct: number = new Date(r.createdAt).getTime();
      if (tStart && ct < tStart) {
        return false;
      }
      if (tEnd && ct > tEnd) {
        return false;
      }
    }
    if (f.kw) {
      const kws: string[] = f.kw.toLowerCase().split(/[\s,，、;；]+/).filter((x: string): boolean => x.length > 0);
      if (kws.length > 0) {
        const hay: string = `${(r.taste || []).join(' ')} ${(r.defects || []).join(' ')} ${r.note || ''} ${r.misc || ''}`.toLowerCase();
        if (!kws.every((k: string): boolean => hay.indexOf(k) >= 0)) {
          return false;
        }
      }
    }
    return true;
  });
}

/** 清洗旧备份或远端数据里的流速采样，最多保留最近 60 个点。 */
export function copyFlowSamples(samples: FlowSample[] | undefined): FlowSample[] {
  if (!Array.isArray(samples)) {
    return [];
  }
  const out: FlowSample[] = [];
  samples.forEach((p: FlowSample) => {
    if (p === null || p === undefined) {
      return;
    }
    const ms: number = Number(p.ms);
    const flow: number = Number(p.flow);
    if (isNaN(ms) || isNaN(flow) || !isFinite(ms) || !isFinite(flow)) {
      return;
    }
    out.push({ ms: Math.max(0, Math.round(ms)), flow: Math.max(0, flow) });
  });
  out.sort((a: FlowSample, b: FlowSample): number => a.ms - b.ms);
  const unique: FlowSample[] = [];
  out.forEach((p: FlowSample) => {
    if (unique.length === 0 || unique[unique.length - 1].ms !== p.ms) {
      unique.push(p);
    }
  });
  while (unique.length > 60) {
    unique.shift();
  }
  return unique;
}

export function cloneDoc(d: AppDoc): AppDoc {
  return JSON.parse(JSON.stringify(d)) as AppDoc;
}

/** 清洗屏幕识别结果；旧记录没有这个字段时返回 undefined。 */
export function copyScreenProfile(p: ScreenProfile | undefined): ScreenProfile | undefined {
  if (p === undefined || p === null || !Array.isArray(p.samples)) {
    return undefined;
  }
  const duration: number = Number(p.duration);
  if (isNaN(duration) || !isFinite(duration) || duration <= 0 || duration > 600) {
    return undefined;
  }
  const samples: ScreenSample[] = [];
  p.samples.forEach((s: ScreenSample) => {
    if (s === undefined || s === null) {
      return;
    }
    const ms: number = Number(s.ms);
    const pressure: number = Number(s.pressure);
    const flow: number = Number(s.flow);
    if (isNaN(ms) || isNaN(pressure) || isNaN(flow) ||
      !isFinite(ms) || !isFinite(pressure) || !isFinite(flow)) {
      return;
    }
    samples.push({
      ms: Math.max(0, Math.min(Math.round(duration * 1000), Math.round(ms))),
      pressure: Math.round(Math.max(0, Math.min(20, pressure)) * 100) / 100,
      flow: Math.round(Math.max(0, Math.min(12, flow)) * 100) / 100
    });
  });
  samples.sort((a: ScreenSample, b: ScreenSample): number => a.ms - b.ms);
  const unique: ScreenSample[] = [];
  samples.forEach((s: ScreenSample) => {
    if (unique.length === 0 || unique[unique.length - 1].ms !== s.ms) {
      unique.push(s);
    }
  });
  if (unique.length < 2) {
    return undefined;
  }
  const finalSamples: ScreenSample[] = [];
  if (unique.length <= 61) {
    unique.forEach((s: ScreenSample) => finalSamples.push(s));
  } else {
    for (let i: number = 0; i < 61; i++) {
      finalSamples.push(unique[Math.round(i * (unique.length - 1) / 60)]);
    }
  }
  const hasPressure: boolean = p.hasPressure === true;
  const hasFlow: boolean = p.hasFlow === true;
  let pressureMax: number = 0;
  let flowMax: number = 0;
  finalSamples.forEach((s: ScreenSample) => {
    pressureMax = Math.max(pressureMax, s.pressure);
    flowMax = Math.max(flowMax, s.flow);
  });
  return {
    version: 1,
    duration: Math.round(duration * 100) / 100,
    mode: typeof p.mode === 'string' ? p.mode : '',
    hasPressure: hasPressure,
    hasFlow: hasFlow,
    pressureMax: hasPressure ? Math.round(pressureMax * 100) / 100 : 0,
    flowMax: hasFlow ? Math.round(flowMax * 100) / 100 : 0,
    status: hasPressure && hasFlow ? 'ok' : 'partial',
    samples: finalSamples,
    extractedAt: typeof p.extractedAt === 'string' ? p.extractedAt : ''
  };
}

/** 读盘/同步来的文档补齐字段：老备份缺的数组、基线、感官值都补上。 */
export function normalizeDoc(raw: AppDoc): AppDoc {
  const d: AppDoc = cloneDoc(raw);
  if (!Array.isArray(d.beans)) {
    d.beans = [];
  }
  if (!Array.isArray(d.shots)) {
    d.shots = [];
  }
  if (!Array.isArray(d.deleted)) {
    d.deleted = [];
  }
  if (!Array.isArray(d.modes) || d.modes.length === 0) {
    d.modes = ['恒压', '恒流', '变压', '变流', '机器内置曲线'];
  }
  if (!Array.isArray(d.machineCombos)) {
    d.machineCombos = [];
  }
  if (!Array.isArray(d.customTags)) {
    d.customTags = [];
  }
  if (!Array.isArray(d.tasterNames)) {
    d.tasterNames = [];
  }
  if (!d.machine) {
    d.machine = { espresso: 'KD-360X · 1.2.9', grinder: 'DF64V3 · 红钛平刀' };
  }
  d.beans = d.beans.filter((b: Bean): boolean => !!b && !!b.id).map((b: Bean): Bean => {
    const nb: Bean = b;
    nb.baseline = copySnapshot(b.baseline ? b.baseline : DEFAULT_BASE);
    nb.packG = b.packG || '';
    nb.packPrice = b.packPrice || '';
    nb.packLeft = b.packLeft === undefined || b.packLeft === null ? '' : b.packLeft;
    nb.packLeftAt = b.packLeftAt || '';
    nb.note = b.note || '';
    nb.roast = b.roast || '中烘';
    nb.roastDate = b.roastDate || todayIso();
    nb.img = b.img || '';
    nb.lifeStatus = b.lifeStatus && ['想买', '正在喝', '已喝完'].indexOf(b.lifeStatus) >= 0 ? b.lifeStatus : '';
    nb.favorite = b.favorite === true;
    nb.cardColor = b.cardColor || '';
    nb.cardStyle = b.cardStyle || '纯色';
    nb.updatedAt = b.updatedAt || 0;
    return nb;
  });
  d.shots = d.shots.filter((s: Shot): boolean => !!s && !!s.id).map((s: Shot): Shot => {
    const ns: Shot = s;
    ns.taste = Array.isArray(s.taste) ? s.taste : [];
    ns.defects = Array.isArray(s.defects) ? s.defects : [];
    ns.tasters = Array.isArray(s.tasters) ? s.tasters : [];
    ns.segs = Array.isArray(s.segs) ? s.segs.map((x: Seg): Seg => copySeg(x)) : [];
    ns.sensory = s.sensory ? s.sensory : zeroSensory();
    ns.star = s.star || 0;
    ns.mode = s.mode || '恒压';
    ns.note = s.note || '';
    ns.misc = s.misc || '';
    ns.curve = s.curve || '';
    ns.flowSamples = copyFlowSamples(s.flowSamples);
    ns.photo = typeof s.photo === 'string' ? s.photo : '';
    ns.screenProfile = copyScreenProfile(s.screenProfile);
    ns.updatedAt = s.updatedAt || new Date(s.createdAt).getTime() || 0;
    return ns;
  });
  d.shots.sort((a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());
  d.theme = d.theme || 'classic';
  d.cmpBase = d.cmpBase === 'base' ? 'base' : 'prev';
  d.exportedAt = d.exportedAt || new Date().toISOString();
  d.updatedAt = d.updatedAt || Date.now();
  return d;
}

const TOMBSTONE_RETENTION_MS: number = 180 * 86400000;

function mergeUniqueStrings(a: string[], b: string[]): string[] {
  const out: string[] = [];
  const seen: Set<string> = new Set<string>();
  const push = (list: string[] | undefined): void => {
    if (!Array.isArray(list)) {
      return;
    }
    list.forEach((item: string) => {
      const s: string = (item || '').trim();
      if (s !== '' && !seen.has(s)) {
        seen.add(s);
        out.push(s);
      }
    });
  };
  push(a);
  push(b);
  return out;
}

function mergeMachineCombos(a: MachineCombo[], b: MachineCombo[]): MachineCombo[] {
  const map: Map<string, MachineCombo> = new Map<string, MachineCombo>();
  if (Array.isArray(a)) {
    a.forEach((c: MachineCombo) => {
      if (c && c.name) {
        map.set(c.name, { name: c.name, espresso: c.espresso || '', grinder: c.grinder || '' });
      }
    });
  }
  if (Array.isArray(b)) {
    b.forEach((c: MachineCombo) => {
      if (c && c.name) {
        map.set(c.name, { name: c.name, espresso: c.espresso || '', grinder: c.grinder || '' });
      }
    });
  }
  return Array.from(map.values());
}

/** 取一组同豆记录（按 createdAt 降序）中最满意的一杯；若都未打星，取最新一杯。 */
export function bestShotOf(shots: Shot[]): Shot | null {
  if (shots.length === 0) {
    return null;
  }
  let maxStar: number = 0;
  shots.forEach((r: Shot) => {
    maxStar = Math.max(maxStar, r.star || 0);
  });
  if (maxStar > 0) {
    const found: Shot | undefined = shots.find((r: Shot): boolean => r.star === maxStar);
    return found !== undefined ? found : shots[0];
  }
  return shots[0];
}

/** 把同步来的文档并进本地：按 id 取新，墓碑删掉更旧的记录，并合并全局词表与较新配置。 */
export function mergeDocs(local: AppDoc, remote: AppDoc): AppDoc {
  const out: AppDoc = cloneDoc(local);
  const localEmpty: boolean = local.shots.length === 0 && local.beans.length === 0;
  const remoteNewer: boolean = (remote.updatedAt || 0) > (local.updatedAt || 0);

  const bmap: Map<string, Bean> = new Map<string, Bean>();
  out.beans.forEach((b: Bean) => bmap.set(b.id, b));
  remote.beans.forEach((rb: Bean) => {
    const lb: Bean | undefined = bmap.get(rb.id);
    if (lb === undefined || (rb.updatedAt || 0) > (lb.updatedAt || 0)) {
      bmap.set(rb.id, rb);
    }
  });

  const smap: Map<string, Shot> = new Map<string, Shot>();
  out.shots.forEach((s: Shot) => smap.set(s.id, s));
  remote.shots.forEach((rs: Shot) => {
    const ls: Shot | undefined = smap.get(rs.id);
    const rsTime: number = rs.updatedAt || new Date(rs.createdAt).getTime() || 0;
    const lsTime: number = ls !== undefined ? (ls.updatedAt || new Date(ls.createdAt).getTime() || 0) : -1;
    if (ls === undefined || rsTime > lsTime) {
      smap.set(rs.id, rs);
    }
  });

  const dmap: Map<string, Tombstone> = new Map<string, Tombstone>();
  out.deleted.forEach((t: Tombstone) => dmap.set(`${t.kind}:${t.id}`, t));
  remote.deleted.forEach((t: Tombstone) => {
    const old: Tombstone | undefined = dmap.get(`${t.kind}:${t.id}`);
    if (old === undefined || t.at > old.at) {
      dmap.set(`${t.kind}:${t.id}`, t);
    }
  });

  const revivedKeys: Set<string> = new Set<string>();
  out.beans = Array.from(bmap.values()).filter((b: Bean): boolean => {
    const key: string = `bean:${b.id}`;
    const tomb: Tombstone | undefined = dmap.get(key);
    if (tomb === undefined) {
      return true;
    }
    if ((b.updatedAt || 0) > tomb.at) {
      revivedKeys.add(key);
      return true;
    }
    return false;
  });

  out.shots = Array.from(smap.values()).filter((s: Shot): boolean => {
    const key: string = `shot:${s.id}`;
    const tomb: Tombstone | undefined = dmap.get(key);
    if (tomb === undefined) {
      return true;
    }
    const sTime: number = s.updatedAt || new Date(s.createdAt).getTime() || 0;
    if (sTime > tomb.at) {
      revivedKeys.add(key);
      return true;
    }
    return false;
  });

  const cutoff: number = Date.now() - TOMBSTONE_RETENTION_MS;
  out.deleted = Array.from(dmap.values()).filter((t: Tombstone): boolean => {
    if (revivedKeys.has(`${t.kind}:${t.id}`)) {
      return false;
    }
    return !t.at || t.at >= cutoff;
  });

  out.shots.sort((a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());

  // 增量词表在所有设备间取去重并集
  out.customTags = mergeUniqueStrings(local.customTags, remote.customTags);
  out.tasterNames = mergeUniqueStrings(local.tasterNames, remote.tasterNames);
  out.machineCombos = mergeMachineCombos(local.machineCombos, remote.machineCombos);

  if (localEmpty || remoteNewer) {
    if (remote.presetId) {
      out.presetId = remote.presetId;
    }
    if (Array.isArray(remote.modes) && remote.modes.length > 0) {
      out.modes = mergeUniqueStrings(remote.modes, local.modes);
    }
    if (remote.machine && remote.machine.espresso) {
      out.machine.espresso = remote.machine.espresso;
    }
    if (remote.machine && remote.machine.grinder) {
      out.machine.grinder = remote.machine.grinder;
    }
    if (remote.nickname) {
      out.nickname = remote.nickname;
    }
    if (remote.theme) {
      out.theme = remote.theme;
    }
    if (remote.cmpBase) {
      out.cmpBase = remote.cmpBase === 'base' ? 'base' : 'prev';
    }
  } else if (Array.isArray(remote.modes) && remote.modes.length > 0) {
    out.modes = mergeUniqueStrings(local.modes, remote.modes);
  }
  out.updatedAt = Math.max(local.updatedAt || 0, remote.updatedAt || 0);
  return out;
}

export interface DocAnalytics {
  beanMap: Map<string, Bean>;
  shotsByBean: Map<string, Shot[]>;
  usageByBean: Map<string, Usage>;
  bestByBean: Map<string, Shot>;
  diffPrevByShot: Map<string, string>;
  diffBaseByShot: Map<string, string>;
  recentBeanIds: string[];
  stockSummary: StockSummary;
  originSummary: string;
  inStockCount: number;
  weekShotsCount: number;
  weekUsageG: number;
  weekSeries: number[];
  weekUsageRows: BeanUsageRow[];
  allBeanUsageRows: BeanUsageRow[];
  totalStatsText: string;
  avgStarText: string;
  sensoryAvg: Sensory;
  sensoryCount: number;
  topTastes: TasteCount[];
}

export function emptyAnalytics(): DocAnalytics {
  return {
    beanMap: new Map<string, Bean>(),
    shotsByBean: new Map<string, Shot[]>(),
    usageByBean: new Map<string, Usage>(),
    bestByBean: new Map<string, Shot>(),
    diffPrevByShot: new Map<string, string>(),
    diffBaseByShot: new Map<string, string>(),
    recentBeanIds: [],
    stockSummary: { packs: 0, grams: 0, cap: 0, pct: 0 },
    originSummary: '',
    inStockCount: 0,
    weekShotsCount: 0,
    weekUsageG: 0,
    weekSeries: [0, 0, 0, 0, 0, 0, 0],
    weekUsageRows: [],
    allBeanUsageRows: [],
    totalStatsText: '累计 0 g · 0 杯 · 平均 0.0 g/杯',
    avgStarText: '—',
    sensoryAvg: zeroSensory(),
    sensoryCount: 0,
    topTastes: []
  };
}

function formatDiffList(presetId: string, prev: CmpRow | null, cur: CmpRow, isBase: boolean): string {
  if (prev === null) {
    return isBase ? '与基线相同' : '同豆首杯 / 复刻';
  }
  const ch: Diff[] = compareRows(presetId, prev, cur);
  if (ch.length === 0) {
    return isBase ? '与基线相同' : '同豆首杯 / 复刻';
  }
  const refMode: string = cur.mode || prev.mode || '';
  return ch.map((c: Diff): string => `${diffLabelOf(c.k, presetId, refMode)} ${c.a || '空'}→${c.b || '空'}`).join(' · ');
}

/** 单次 O(N) 扫描预计算豆仓、记录对比行与看板聚合数据，避免渲染期 O(N^2) 与重复计算。 */
export function buildDocAnalytics(doc: AppDoc, nowMs: number = Date.now()): DocAnalytics {
  const beanMap: Map<string, Bean> = new Map<string, Bean>();
  doc.beans.forEach((b: Bean) => {
    beanMap.set(b.id, b);
  });

  const shotsByBean: Map<string, Shot[]> = new Map<string, Shot[]>();
  const recentBeanIds: string[] = [];
  const recentSeen: Set<string> = new Set<string>();
  const tasteMap: Map<string, number> = new Map<string, number>();

  const todayZero: Date = new Date(nowMs);
  todayZero.setHours(0, 0, 0, 0);
  const weekFrom: number = todayZero.getTime() - 6 * 86400000;
  const weekSeries: number[] = [0, 0, 0, 0, 0, 0, 0];
  let weekShotsCount: number = 0;
  let weekUsageG: number = 0;
  const weekUsageMap: Map<string, BeanUsageRow> = new Map<string, BeanUsageRow>();
  const allUsageMap: Map<string, BeanUsageRow> = new Map<string, BeanUsageRow>();

  let totalDose: number = 0;
  let totalStar: number = 0;
  let sensoryCount: number = 0;
  let sumAcid: number = 0;
  let sumSweet: number = 0;
  let sumBody: number = 0;
  let sumAfter: number = 0;
  let sumBitter: number = 0;

  doc.shots.forEach((r: Shot) => {
    const bid: string = r.beanId || '_none';
    let arr: Shot[] | undefined = shotsByBean.get(bid);
    if (arr === undefined) {
      arr = [];
      shotsByBean.set(bid, arr);
    }
    arr.push(r);

    if (!recentSeen.has(bid) && beanMap.has(bid)) {
      recentSeen.add(bid);
      recentBeanIds.push(bid);
    }

    const doseG: number = num(r.dose);
    totalDose += doseG;
    totalStar += r.star || 0;

    let allRow: BeanUsageRow | undefined = allUsageMap.get(bid);
    if (allRow === undefined) {
      const bObj: Bean | undefined = beanMap.get(bid);
      allRow = { id: bid, name: bObj !== undefined ? bObj.name : '已删除豆子', g: 0, n: 0, pct: 0, sub: '' };
      allUsageMap.set(bid, allRow);
    }
    allRow.g += doseG;
    allRow.n += 1;

    const ct: number = new Date(r.createdAt).getTime();
    if (ct >= weekFrom) {
      weekShotsCount++;
      weekUsageG += doseG;
      let dayIdx: number = Math.floor((ct - weekFrom) / 86400000);
      if (dayIdx < 0) {
        dayIdx = 0;
      } else if (dayIdx > 6) {
        dayIdx = 6;
      }
      weekSeries[dayIdx] += doseG;

      let wRow: BeanUsageRow | undefined = weekUsageMap.get(bid);
      if (wRow === undefined) {
        const bObj: Bean | undefined = beanMap.get(bid);
        wRow = { id: bid, name: bObj !== undefined ? bObj.name : '已删除豆子', g: 0, n: 0, pct: 0, sub: '' };
        weekUsageMap.set(bid, wRow);
      }
      wRow.g += doseG;
      wRow.n += 1;
    }

    (r.taste || []).forEach((w: string) => {
      tasteMap.set(w, (tasteMap.get(w) || 0) + 1);
    });

    if ((r.star || 0) >= 4 && r.sensory &&
      (r.sensory.acidity + r.sensory.sweetness + r.sensory.body + r.sensory.aftertaste + r.sensory.bitterness > 0)) {
      sensoryCount++;
      sumAcid += r.sensory.acidity;
      sumSweet += r.sensory.sweetness;
      sumBody += r.sensory.body;
      sumAfter += r.sensory.aftertaste;
      sumBitter += r.sensory.bitterness;
    }
  });

  const usageByBean: Map<string, Usage> = new Map<string, Usage>();
  const bestByBean: Map<string, Shot> = new Map<string, Shot>();
  const diffPrevByShot: Map<string, string> = new Map<string, string>();
  const diffBaseByShot: Map<string, string> = new Map<string, string>();

  doc.beans.forEach((b: Bean) => {
    const bShots: Shot[] = shotsByBean.get(b.id) || [];
    usageByBean.set(b.id, beanUsage(b, bShots));
    const best: Shot | null = bestShotOf(bShots);
    if (best !== null) {
      bestByBean.set(b.id, best);
    }
  });

  shotsByBean.forEach((list: Shot[], bid: string) => {
    const bObj: Bean | undefined = beanMap.get(bid);
    const baseRow: CmpRow | null = bObj !== undefined ? snapRow(bObj.baseline) : null;
    for (let i = 0; i < list.length; i++) {
      const curShot: Shot = list[i];
      const curRow: CmpRow = shotRow(curShot);
      const prevRow: CmpRow | null = i + 1 < list.length ? shotRow(list[i + 1]) : null;
      diffPrevByShot.set(curShot.id, formatDiffList(doc.presetId, prevRow, curRow, false));
      diffBaseByShot.set(curShot.id, formatDiffList(doc.presetId, baseRow, curRow, true));
    }
  });

  let inStockCount: number = 0;
  let stockGrams: number = 0;
  let stockCap: number = 0;
  const origins: string[] = [];
  doc.beans.forEach((b: Bean) => {
    if (b.lifeStatus !== '想买' && b.lifeStatus !== '已喝完') {
      inStockCount++;
      const u: Usage | undefined = usageByBean.get(b.id);
      if (u !== undefined && (u.pg > 0 || u.calib)) {
        stockGrams += u.left;
        stockCap += u.pg > 0 ? u.pg : u.left;
      }
      if (b.country && origins.indexOf(b.country) < 0) {
        origins.push(b.country);
      }
    }
  });
  const stockSummary: StockSummary = {
    packs: inStockCount,
    grams: stockGrams,
    cap: stockCap,
    pct: stockCap > 0 ? Math.round(stockGrams / stockCap * 100) : 0
  };

  const weekList: BeanUsageRow[] = Array.from(weekUsageMap.values()).sort((a: BeanUsageRow, b: BeanUsageRow) => b.g - a.g);
  let weekMax: number = 1;
  weekList.forEach((x: BeanUsageRow) => {
    weekMax = Math.max(weekMax, x.g);
  });
  weekList.forEach((x: BeanUsageRow) => {
    x.pct = Math.round(x.g / weekMax * 100);
  });

  const allList: BeanUsageRow[] = Array.from(allUsageMap.values()).sort((a: BeanUsageRow, b: BeanUsageRow) => b.g - a.g);
  let allMax: number = 1;
  allList.forEach((x: BeanUsageRow) => {
    allMax = Math.max(allMax, x.g);
  });
  allList.forEach((x: BeanUsageRow) => {
    x.pct = Math.round(x.g / allMax * 100);
    const bObj: Bean | undefined = beanMap.get(x.id);
    const u: Usage | undefined = usageByBean.get(x.id);
    if (bObj !== undefined && u !== undefined && u.pg > 0) {
      const doseB: number = num(bObj.baseline.dose) || 18;
      x.sub = `整包 ${fmtN(u.pg)}g${u.pp > 0 ? ` · ¥${bObj.packPrice} → ¥${(u.pp / u.pg * doseB).toFixed(1)}/杯` : ''} · 剩 ${fmtN(u.left)}g（约 ${Math.floor(u.left / doseB)} 杯）`;
    }
  });

  const shotCount: number = doc.shots.length;
  const avgDose: number = shotCount > 0 ? totalDose / shotCount : 0;
  const totalStatsText: string = `累计 ${totalDose.toFixed(0)} g · ${shotCount} 杯 · 平均 ${avgDose.toFixed(1)} g/杯`;
  const avgStarText: string = shotCount > 0 ? (totalStar / shotCount).toFixed(1) : '—';

  const sensoryAvg: Sensory = sensoryCount > 0 ? {
    acidity: sumAcid / sensoryCount,
    sweetness: sumSweet / sensoryCount,
    body: sumBody / sensoryCount,
    aftertaste: sumAfter / sensoryCount,
    bitterness: sumBitter / sensoryCount
  } : zeroSensory();

  const topTastes: TasteCount[] = [];
  tasteMap.forEach((cnt: number, word: string) => {
    topTastes.push({ word: word, count: cnt });
  });
  topTastes.sort((a: TasteCount, b: TasteCount) => b.count - a.count);

  return {
    beanMap: beanMap,
    shotsByBean: shotsByBean,
    usageByBean: usageByBean,
    bestByBean: bestByBean,
    diffPrevByShot: diffPrevByShot,
    diffBaseByShot: diffBaseByShot,
    recentBeanIds: recentBeanIds,
    stockSummary: stockSummary,
    originSummary: origins.slice(0, 3).join(' · '),
    inStockCount: inStockCount,
    weekShotsCount: weekShotsCount,
    weekUsageG: weekUsageG,
    weekSeries: weekSeries,
    weekUsageRows: weekList.slice(0, 5),
    allBeanUsageRows: allList,
    totalStatsText: totalStatsText,
    avgStarText: avgStarText,
    sensoryAvg: sensoryAvg,
    sensoryCount: sensoryCount,
    topTastes: topTastes.slice(0, 12)
  };
}

export function emptySensory(): Sensory {
  return zeroSensory();
}

export function clampStar(n: number): number {
  return Math.max(0, Math.min(5, Math.round(n)));
}

export function tasterText(list: Taster[]): string {
  return (list || []).map((t: Taster): string => `${t.who}：${t.text}`).join('；');
}

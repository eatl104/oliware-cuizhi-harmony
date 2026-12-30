import {
  APPNAME, AUTHOR, AppDoc, Bean, BeanBatch, BeanUsageRow, CmpRow, DEFAULT_BASE, FlowSample, LogFilter, Machine,
  MachineCombo, OliwareProfileItem, OliwareProfileStep, PRESETS, Preset, RestRuleItem, SCHEMA, SENS, Sensory, Seg, ScreenProfile,
  ScreenSample, Shot, Snapshot, StockSummary, TasteCount, Taster, Tombstone, seg, sensorOf, zeroSensory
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

export function defaultStorageExtraDays(storageMode: string): number {
  if (storageMode === '冷藏') {
    return 14;
  }
  if (storageMode === '冷冻') {
    return 90;
  }
  return 0;
}

export function addDaysIso(isoDate: string, deltaDays: number): string {
  if (!isoDate || isoDate.length < 10) {
    return '';
  }
  const base: Date = new Date(`${isoDate.slice(0, 10)}T00:00:00`);
  if (isNaN(base.getTime())) {
    return '';
  }
  base.setDate(base.getDate() + Math.round(deltaDays));
  const y: number = base.getFullYear();
  const m: string = `${base.getMonth() + 1}`.padStart(2, '0');
  const day: string = `${base.getDate()}`.padStart(2, '0');
  return `${y}-${m}-${day}`;
}

/**
 * 计算单支咖啡豆的有效最佳赏味期：
 * 优先级：单支豆自定义 > 烘焙商自定义规则 > 烘焙度自定义规则 > 内置默认；
 * 再叠加保存方式（冷藏/冷冻）延长天数（常温不叠加）。
 */
export function effectiveRestWindow(b: Bean, rules?: Record<string, RestRuleItem>): RestWindow {
  let base: RestWindow = restWindow(b.roast || '中烘');
  let sourceTag: string = base.tip;
  if (rules !== undefined && rules !== null) {
    const rKey: string = `roast:${(b.roast || '中烘').trim()}`;
    const rRule: RestRuleItem | undefined = rules[rKey];
    if (rRule !== undefined && rRule !== null &&
      typeof rRule.min === 'number' && typeof rRule.max === 'number' &&
      isFinite(rRule.min) && isFinite(rRule.max) && rRule.min >= 0 && rRule.max >= rRule.min) {
      base = { min: Math.round(rRule.min), max: Math.round(rRule.max), tip: `${b.roast || '中烘'}自定义` };
      sourceTag = base.tip;
    }
    const brand: string = (b.brand || '').trim();
    if (brand !== '') {
      const bKey: string = `brand:${brand}`;
      const bRule: RestRuleItem | undefined = rules[bKey];
      if (bRule !== undefined && bRule !== null &&
        typeof bRule.min === 'number' && typeof bRule.max === 'number' &&
        isFinite(bRule.min) && isFinite(bRule.max) && bRule.min >= 0 && bRule.max >= bRule.min) {
        base = { min: Math.round(bRule.min), max: Math.round(bRule.max), tip: `${brand}规则` };
        sourceTag = base.tip;
      }
    }
  }
  let minD: number = Math.max(0, Math.min(60, Math.round(base.min)));
  let maxD: number = Math.max(minD, Math.min(365, Math.round(base.max)));
  if (b.restMinDays !== undefined && typeof b.restMinDays === 'number' && isFinite(b.restMinDays) && b.restMinDays >= 0) {
    minD = Math.max(0, Math.min(60, Math.round(b.restMinDays)));
    sourceTag = '单豆自定义';
  }
  if (b.restMaxDays !== undefined && typeof b.restMaxDays === 'number' && isFinite(b.restMaxDays) && b.restMaxDays >= 0) {
    maxD = Math.max(0, Math.min(365, Math.round(b.restMaxDays)));
    sourceTag = '单豆自定义';
  }
  if (maxD < minD) {
    maxD = minD;
  }
  const mode: string = b.storageMode === '冷藏' || b.storageMode === '冷冻' ? b.storageMode : '常温';
  if (mode !== '常温') {
    const extra: number = b.storageExtraDays !== undefined && typeof b.storageExtraDays === 'number' &&
      isFinite(b.storageExtraDays) && b.storageExtraDays >= 0
      ? Math.min(365, Math.round(b.storageExtraDays))
      : defaultStorageExtraDays(mode);
    if (extra > 0) {
      maxD += extra;
      sourceTag = `${sourceTag} · ${mode}+${extra}天`;
    } else {
      sourceTag = `${sourceTag} · ${mode}`;
    }
  }
  return { min: minD, max: maxD, tip: sourceTag };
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

export function copyBeanBatch(batch: BeanBatch): BeanBatch {
  const out: BeanBatch = {
    id: (batch.id || '').trim() || uuid(),
    roastDate: batch.roastDate || todayIso(),
    packG: batch.packG || '',
    packPrice: batch.packPrice || '',
    packLeft: batch.packLeft === undefined || batch.packLeft === null ? '' : batch.packLeft,
    packLeftAt: batch.packLeftAt || '',
    openedAt: batch.openedAt || new Date().toISOString()
  };
  if (typeof batch.finishedAt === 'string' && batch.finishedAt.trim() !== '') {
    out.finishedAt = batch.finishedAt.trim();
  }
  if (typeof batch.note === 'string' && batch.note.trim() !== '') {
    out.note = batch.note.trim();
  }
  return out;
}

export function normalizeBatches(batches: BeanBatch[] | undefined): BeanBatch[] | undefined {
  if (!Array.isArray(batches) || batches.length === 0) {
    return undefined;
  }
  const out: BeanBatch[] = [];
  const seen: Set<string> = new Set<string>();
  batches.forEach((item: BeanBatch) => {
    if (item === null || item === undefined || typeof item !== 'object') {
      return;
    }
    const c: BeanBatch = copyBeanBatch(item);
    if (!seen.has(c.id)) {
      seen.add(c.id);
      out.push(c);
    }
  });
  return out.length > 0 ? out : undefined;
}

export function activeBatchOf(b: Bean | null | undefined): BeanBatch | null {
  if (b === null || b === undefined || !Array.isArray(b.batches) || b.batches.length === 0) {
    return null;
  }
  for (let i: number = b.batches.length - 1; i >= 0; i--) {
    if (!b.batches[i].finishedAt) {
      return b.batches[i];
    }
  }
  return b.batches[b.batches.length - 1];
}

export function batchCountOf(b: Bean | null | undefined): number {
  if (b === null || b === undefined || !Array.isArray(b.batches) || b.batches.length === 0) {
    return 1;
  }
  return b.batches.length;
}

export function batchOfShot(b: Bean | null | undefined, shot: Shot): BeanBatch | null {
  if (b === null || b === undefined || !Array.isArray(b.batches) || b.batches.length === 0) {
    return null;
  }
  if (shot.batchId && shot.batchId.trim() !== '') {
    const hit: BeanBatch | undefined = b.batches.find((x: BeanBatch): boolean => x.id === shot.batchId);
    if (hit !== undefined) {
      return hit;
    }
  }
  const ct: number = new Date(shot.createdAt).getTime();
  if (!isNaN(ct)) {
    let matched: BeanBatch | null = null;
    for (let i: number = 0; i < b.batches.length; i++) {
      const openMs: number = new Date(b.batches[i].openedAt).getTime();
      if (!isNaN(openMs) && openMs <= ct) {
        matched = b.batches[i];
      }
    }
    if (matched !== null) {
      return matched;
    }
  }
  return b.batches[0];
}

export function shotBeanAge(b: Bean | null | undefined, shot: Shot): number {
  const batch: BeanBatch | null = batchOfShot(b, shot);
  if (batch !== null && batch.roastDate) {
    return ageOn(batch.roastDate, shot.createdAt);
  }
  if (b !== null && b !== undefined && Array.isArray(b.batches) && b.batches.length > 1 && shot.beanAge >= 0) {
    return shot.beanAge;
  }
  if (b !== null && b !== undefined && b.roastDate) {
    return ageOn(b.roastDate, shot.createdAt);
  }
  return shot.beanAge || 0;
}

export function syncActiveBatchFromBean(b: Bean): void {
  const active: BeanBatch | null = activeBatchOf(b);
  if (active === null) {
    return;
  }
  active.roastDate = b.roastDate || active.roastDate;
  active.packG = b.packG || '';
  active.packPrice = b.packPrice || '';
  active.packLeft = b.packLeft === undefined || b.packLeft === null ? '' : b.packLeft;
  active.packLeftAt = b.packLeftAt || '';
}

/**
 * 在同一张豆卡下登记同款复购新批次：保留原豆卡 ID、风味、基线与历史记录，
 * 把旧批次归档到 batches，新批次置为当前活跃批次并同步到顶层字段。
 */
export function addBeanBatch(
  b: Bean,
  roastDate: string,
  packG: string,
  packPrice: string,
  note: string = '',
  nowIso?: string
): Bean {
  const out: Bean = JSON.parse(JSON.stringify(b)) as Bean;
  const now: string = nowIso && nowIso.trim() !== '' ? nowIso.trim() : new Date().toISOString();
  const list: BeanBatch[] = [];
  if (Array.isArray(out.batches) && out.batches.length > 0) {
    out.batches.forEach((item: BeanBatch) => {
      const c: BeanBatch = copyBeanBatch(item);
      if (!c.finishedAt) {
        c.finishedAt = now;
      }
      list.push(c);
    });
  } else {
    const firstOpen: string = out.roastDate ? `${out.roastDate}T00:00:00.000Z` : now;
    list.push({
      id: `b1-${out.id}`,
      roastDate: out.roastDate || todayIso(),
      packG: out.packG || '',
      packPrice: out.packPrice || '',
      packLeft: out.packLeft || '',
      packLeftAt: out.packLeftAt || '',
      openedAt: firstOpen,
      finishedAt: now
    });
  }
  const rd: string = roastDate.trim() || todayIso();
  const pg: string = packG.trim();
  const pp: string = packPrice.trim();
  const nextBatch: BeanBatch = {
    id: uuid(),
    roastDate: rd,
    packG: pg,
    packPrice: pp,
    packLeft: '',
    packLeftAt: '',
    openedAt: now
  };
  if (note.trim() !== '') {
    nextBatch.note = note.trim();
  }
  list.push(nextBatch);
  out.batches = list;
  out.roastDate = rd;
  out.packG = pg;
  out.packPrice = pp;
  out.packLeft = '';
  out.packLeftAt = '';
  out.lifeStatus = '正在喝';
  out.updatedAt = Date.now();
  return out;
}

export function beanUsage(b: Bean, shots: Shot[]): Usage {
  const active: BeanBatch | null = activeBatchOf(b);
  const pgStr: string = active !== null ? active.packG : b.packG;
  const ppStr: string = active !== null ? active.packPrice : b.packPrice;
  const leftStr: string = active !== null ? active.packLeft : b.packLeft;
  const leftAtStr: string = active !== null ? active.packLeftAt : b.packLeftAt;
  const pg: number = num(pgStr);
  const pp: number = num(ppStr);
  const calib: number = num(leftStr);
  const calibAt: number = leftAtStr ? new Date(leftAtStr).getTime() : 0;
  const isCalib: boolean = leftStr !== '' && leftStr !== null && !isNaN(calib) && calib >= 0;
  const activeOpenMs: number = active !== null && active.openedAt ? new Date(active.openedAt).getTime() : 0;
  const rows: Shot[] = shots.filter((r: Shot): boolean => {
    if (r.beanId !== b.id) {
      return false;
    }
    if (active === null) {
      return true;
    }
    if (r.batchId && r.batchId.trim() !== '') {
      return r.batchId === active.id;
    }
    if (activeOpenMs > 0) {
      const t: number = new Date(r.createdAt).getTime();
      return !isNaN(t) && t >= activeOpenMs;
    }
    return true;
  });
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
  return { pg: pg, pp: pp, used: used, left: left, calib: isCalib, calibAt: leftAtStr || '', after: after };
}

export function sensoryStr(s: Sensory | null): string {
  if (s === null) {
    return '';
  }
  return SENS.map((x) => `${x.label}${sensorOf(s, x.key) || '–'}`).join(' ');
}

export const PROFILE_ZH_MAP: Record<string, string> = {
  'Manual Pressure': '手动压力',
  'Manual Flow': '手动流量',
  'Classic': '经典意式',
  'Lever': '拉杆萃取',
  'Bloom': '闷蒸',
  'Manual': '手动'
};

export const FAULT_MAP: Record<number, string> = {
  1: '水箱缺水',
  2: '锅炉不加热',
  3: '冲煮头不加热',
  4: '蒸汽不加热',
  5: '锅炉温度传感器故障',
  6: '冲煮头温度传感器故障',
  7: '蒸汽温度传感器故障',
  8: '电源故障',
  9: '锅炉过温保护'
};

export function faultText(code: number): string {
  const hit: string | undefined = FAULT_MAP[code];
  return hit !== undefined ? hit : `故障码 #${code}`;
}

export function sanitizeProfileAliases(raw: Record<string, string> | undefined | null): Record<string, string> {
  const out: Record<string, string> = {};
  if (raw === undefined || raw === null || typeof raw !== 'object') {
    return out;
  }
  const keys: string[] = Object.keys(raw);
  for (let i: number = 0; i < keys.length; i++) {
    const k: string = keys[i].trim();
    if (k === '' || k === '__proto__' || k === 'constructor' || k === 'prototype') {
      continue;
    }
    const vRaw: string = raw[keys[i]];
    if (typeof vRaw === 'string') {
      const v: string = vRaw.trim();
      if (v !== '') {
        out[k] = v;
      }
    }
  }
  return out;
}

/**
 * 方案名称中文映射：
 * 1) 精确匹配用户本地别名表；
 * 2) 精确匹配内置 PROFILE_ZH_MAP；
 * 3) 最长前缀匹配（固件后缀如 "Classic · 9bar" -> "经典意式 · 9bar"）。
 */
export function dispProfileName(name: string, aliases?: Record<string, string>): string {
  const raw: string = (name || '').trim();
  if (raw === '') {
    return '';
  }
  const merged: Record<string, string> = {};
  Object.keys(PROFILE_ZH_MAP).forEach((k: string) => {
    merged[k] = PROFILE_ZH_MAP[k];
  });
  if (aliases !== undefined && aliases !== null) {
    const clean: Record<string, string> = sanitizeProfileAliases(aliases);
    Object.keys(clean).forEach((k: string) => {
      merged[k] = clean[k];
    });
  }
  const exact: string | undefined = merged[raw];
  if (exact !== undefined) {
    return exact;
  }
  const prefixKeys: string[] = Object.keys(merged).sort((a: string, b: string): number => b.length - a.length);
  for (let i: number = 0; i < prefixKeys.length; i++) {
    const pk: string = prefixKeys[i];
    if (raw.length > pk.length && raw.startsWith(pk)) {
      const nextCh: string = raw.charAt(pk.length);
      if (/[\s·\-(\/:]/.test(nextCh)) {
        return `${merged[pk]}${raw.slice(pk.length)}`;
      }
    }
  }
  return raw;
}

export function shotProfileRaw(s: Shot): string {
  if (s.curve && s.curve.trim() !== '') {
    return s.curve.trim();
  }
  if (s.screenProfile !== undefined && s.screenProfile.mode && s.screenProfile.mode.trim() !== '') {
    return s.screenProfile.mode.trim();
  }
  return '';
}

export function shotProfileLabel(s: Shot, aliases?: Record<string, string>): string {
  const raw: string = shotProfileRaw(s);
  if (raw === '') {
    return '';
  }
  return dispProfileName(raw, aliases);
}

export function inferModeFromProfile(name: string): string {
  const low: string = (name || '').toLowerCase();
  if (low.indexOf('flow') >= 0 || low.indexOf('流') >= 0) {
    return '变流';
  }
  if (low.indexOf('classic') >= 0 || low.indexOf('经典') >= 0) {
    return '恒压';
  }
  return '变压';
}

interface RawOliwareProfileObj {
  i?: number;
  n?: string;
  m?: number;
  tc?: number;
  tw?: number;
  pre?: number;
  c?: number[][];
}

interface RawOliwareProfilesResp {
  active?: number;
  profiles?: (RawOliwareProfileObj | string)[];
}

function fmtProfileNum(v: number): string {
  const r: number = Math.round(v * 10) / 10;
  return `${r}`;
}

/**
 * 解析 Oliware 固件 GET /api/profiles 的 JSON 响应。
 * 固件标准结构：{"active":0,"profiles":[{"i":0,"n":"Classic","m":0,"tc":92,"tw":36,"pre":5,"c":[[90,25,2]]}]}
 * 同时兼容旧版纯字符串数组回退。
 */
export function parseOliwareProfilesJson(rawJson: string): OliwareProfileItem[] {
  try {
    const parsed: RawOliwareProfilesResp = JSON.parse(rawJson) as RawOliwareProfilesResp;
    if (!parsed || !Array.isArray(parsed.profiles)) {
      return [];
    }
    const activeIdx: number = typeof parsed.active === 'number' && isFinite(parsed.active) ? Math.round(parsed.active) : -1;
    const out: OliwareProfileItem[] = [];
    for (let i: number = 0; i < parsed.profiles.length; i++) {
      const rawItem: RawOliwareProfileObj | string = parsed.profiles[i];
      if (typeof rawItem === 'string') {
        const sName: string = rawItem.trim();
        if (sName !== '') {
          out.push({
            idx: i,
            name: sName,
            active: i === activeIdx,
            mode: inferModeFromProfile(sName) === '变流' ? 1 : 0,
            targetTemp: 0,
            targetWeight: 0,
            preinfSec: 0,
            steps: []
          });
        }
        continue;
      }
      if (rawItem === null || rawItem === undefined || typeof rawItem !== 'object') {
        continue;
      }
      const pIdx: number = typeof rawItem.i === 'number' && isFinite(rawItem.i) ? Math.round(rawItem.i) : i;
      const pName: string = typeof rawItem.n === 'string' ? rawItem.n.trim() : '';
      if (pName === '') {
        continue;
      }
      const pMode: number = rawItem.m === 1 ? 1 : 0;
      const pTemp: number = typeof rawItem.tc === 'number' && isFinite(rawItem.tc) && rawItem.tc >= 50 && rawItem.tc <= 110
        ? Math.round(rawItem.tc * 10) / 10 : 0;
      const pWeight: number = typeof rawItem.tw === 'number' && isFinite(rawItem.tw) && rawItem.tw > 0 && rawItem.tw <= 300
        ? Math.round(rawItem.tw * 10) / 10 : 0;
      const pPre: number = typeof rawItem.pre === 'number' && isFinite(rawItem.pre) && rawItem.pre > 0 && rawItem.pre <= 60
        ? Math.round(rawItem.pre * 10) / 10 : 0;
      const steps: OliwareProfileStep[] = [];
      if (Array.isArray(rawItem.c)) {
        for (let j: number = 0; j < rawItem.c.length; j++) {
          const tuple: number[] = rawItem.c[j];
          if (!Array.isArray(tuple) || tuple.length < 2) {
            continue;
          }
          const tgtRaw: number = Number(tuple[0]);
          const durRaw: number = Number(tuple[1]);
          const rampRaw: number = tuple.length >= 3 ? Number(tuple[2]) : 0;
          const condRaw: number = tuple.length >= 4 ? Number(tuple[3]) : 0;
          const cvalRaw: number = tuple.length >= 5 ? Number(tuple[4]) : 0;
          if (!isFinite(tgtRaw) || !isFinite(durRaw)) {
            continue;
          }
          steps.push({
            target: Math.max(0, Math.round(tgtRaw) / 10),
            durSec: Math.max(0, Math.round(durRaw)),
            rampSec: isFinite(rampRaw) ? Math.max(0, Math.round(rampRaw)) : 0,
            cond: isFinite(condRaw) && condRaw >= 0 && condRaw <= 3 ? Math.round(condRaw) : 0,
            cval: isFinite(cvalRaw) && cvalRaw >= 0 ? Math.round(cvalRaw) : 0
          });
        }
      }
      out.push({
        idx: pIdx,
        name: pName,
        active: pIdx === activeIdx,
        mode: pMode,
        targetTemp: pTemp,
        targetWeight: pWeight,
        preinfSec: pPre,
        steps: steps
      });
    }
    return out;
  } catch (e) {
    return [];
  }
}

export interface MachineProfileAutoFill {
  curve: string;
  mode: string;
  segKind: string;
  opMode: string;
  temp: string;
  yield: string;
  preMode: string;
  preVal: string;
  pressure: string;
  segs: Seg[];
}

interface StepExitMeta {
  until: string;
  trig: string;
}

function resolveStepExit(st: OliwareProfileStep, targetWeight: number, isLast: boolean, isSingleStep: boolean): StepExitMeta {
  const cond: number = st.cond !== undefined ? st.cond : 0;
  const cval: number = st.cval !== undefined ? st.cval : 0;
  if (cond === 1 && cval > 0) {
    return { until: `${fmtProfileNum(cval)} g`, trig: '到液量' };
  }
  if (cond === 2 && cval > 0) {
    return { until: `${fmtProfileNum(cval / 10)} bar`, trig: '到压力' };
  }
  if (cond === 3 && cval > 0) {
    return { until: `${fmtProfileNum(cval / 10)} ml/s`, trig: '到流速' };
  }
  if (isSingleStep && targetWeight > 0) {
    return { until: `${fmtProfileNum(targetWeight)} ml`, trig: '到液量' };
  }
  if (st.durSec > 0) {
    return { until: `${st.durSec} s`, trig: '到时间' };
  }
  if (isLast && targetWeight > 0) {
    return { until: `${fmtProfileNum(targetWeight)} ml`, trig: '到液量' };
  }
  return { until: '', trig: '手动切换' };
}

/** 将机内方案（GET /api/profiles 条目）映射为「记一杯」表单自动填充参数。 */
export function mapMachineProfileToParams(p: OliwareProfileItem): MachineProfileAutoFill {
  const isFlow: boolean = p.mode === 1;
  const steps: OliwareProfileStep[] = Array.isArray(p.steps) ? p.steps : [];
  const isManual: boolean = p.name.toLowerCase().indexOf('manual') >= 0 || p.name.indexOf('手动') >= 0;
  let mode: string = isFlow ? '恒流' : '恒压';
  let segKind: string = isFlow ? 'flow' : 'pressure';
  let opMode: string = '预设分段';
  let pressure: string = '';
  const segs: Seg[] = [];

  if (steps.length > 1) {
    mode = isFlow ? '变流' : '变压';
    let maxTgt: number = 0;
    for (let i: number = 0; i < steps.length; i++) {
      const st: OliwareProfileStep = steps[i];
      if (st.target > maxTgt) {
        maxTgt = st.target;
      }
      const valStr: string = fmtProfileNum(st.target);
      const isLast: boolean = i === steps.length - 1;
      const exitMeta: StepExitMeta = resolveStepExit(st, p.targetWeight, isLast, false);
      segs.push(seg(isFlow ? '' : valStr, isFlow ? valStr : '', exitMeta.until, exitMeta.trig));
    }
    pressure = maxTgt > 0 ? fmtProfileNum(maxTgt) : '';
  } else if (steps.length === 1) {
    mode = isFlow ? '恒流' : '恒压';
    const valStr: string = fmtProfileNum(steps[0].target);
    pressure = steps[0].target > 0 ? valStr : '';
    const exitMeta: StepExitMeta = resolveStepExit(steps[0], p.targetWeight, true, true);
    segs.push(seg(isFlow ? '' : valStr, isFlow ? valStr : '', exitMeta.until, exitMeta.trig));
  } else if (isManual) {
    mode = isFlow ? '变流' : '变压';
    opMode = '手动实时';
  } else {
    mode = inferModeFromProfile(p.name);
    segKind = (mode === '变流' || mode === '恒流') ? 'flow' : 'pressure';
  }

  return {
    curve: p.name,
    mode: mode,
    segKind: segKind,
    opMode: opMode,
    temp: p.targetTemp >= 50 && p.targetTemp <= 110 ? fmtProfileNum(p.targetTemp) : '',
    yield: p.targetWeight > 0 ? fmtProfileNum(p.targetWeight) : '',
    preMode: p.preinfSec > 0 ? '时间' : '无',
    preVal: p.preinfSec > 0 ? fmtProfileNum(p.preinfSec) : '0',
    pressure: pressure,
    segs: segs
  };
}

export interface SingleShotExportDoc {
  app: string;
  author: string;
  schema: string;
  kind: string;
  exportedAt: string;
  updatedAt: number;
  machine: Machine;
  beans: Bean[];
  shots: Shot[];
  profileAliases?: Record<string, string>;
}

export function buildSingleShotExport(shot: Shot, bean: Bean | null, machine: Machine, aliases?: Record<string, string>): SingleShotExportDoc {
  const rawProf: string = shotProfileRaw(shot);
  const exportAliases: Record<string, string> = {};
  if (rawProf !== '' && aliases !== undefined) {
    const clean: Record<string, string> = sanitizeProfileAliases(aliases);
    Object.keys(clean).forEach((k: string) => {
      if (rawProf === k || (rawProf.length > k.length && rawProf.startsWith(k) && /[\s·\-(\/:]/.test(rawProf.charAt(k.length)))) {
        exportAliases[k] = clean[k];
      }
    });
  }
  const out: SingleShotExportDoc = {
    app: APPNAME,
    author: AUTHOR,
    schema: SCHEMA,
    kind: 'single-shot',
    exportedAt: new Date().toISOString(),
    updatedAt: Date.now(),
    machine: { espresso: machine.espresso || '', grinder: machine.grinder || '' },
    beans: bean !== null ? [JSON.parse(JSON.stringify(bean)) as Bean] : [],
    shots: [JSON.parse(JSON.stringify(shot)) as Shot]
  };
  if (Object.keys(exportAliases).length > 0) {
    out.profileAliases = exportAliases;
  }
  return out;
}

export function buildShotShareText(shot: Shot, bean: Bean | null, aliases?: Record<string, string>): string {
  const lines: string[] = [];
  const title: string = bean !== null ? bean.name : (shot.machineShotFile || '未关联豆卡');
  const prof: string = shotProfileLabel(shot, aliases);
  const d: Derived = derive(shot.dose, shot.yield, shot.time);
  lines.push(`【豆迹萃取记录】${title}`);
  const meta: string[] = [iso(new Date(shot.createdAt))];
  if (prof !== '') {
    meta.push(`方案:${prof}`);
  }
  if (shot.mode) {
    meta.push(shot.mode);
  }
  lines.push(meta.join(' · '));
  lines.push(`参数：粉 ${shot.dose || '—'}g → 液 ${shot.yield || '—'}g（${d.ratio}）｜${shot.time || '—'}s（${d.flow}）`);
  const ext: string[] = [];
  if (shot.grind) ext.push(`研磨 ${shot.grind}`);
  if (shot.temp) ext.push(`水温 ${shot.temp}℃`);
  if (shot.pre && shot.pre !== '不预浸') ext.push(`预浸 ${preShort(shot.pre)}`);
  if (ext.length > 0) {
    lines.push(ext.join(' · '));
  }
  if (shot.star > 0) {
    lines.push(`评分：${starStr(shot.star)} (${shot.star}/5)`);
  }
  if (shot.taste && shot.taste.length > 0) {
    lines.push(`风味：${shot.taste.join(' / ')}`);
  }
  if (shot.note) {
    lines.push(`备注：${shot.note}`);
  }
  return lines.join('\n');
}

export function filteredShots(shots: Shot[], f: LogFilter, aliases?: Record<string, string>): Shot[] {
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
        const profRaw: string = shotProfileRaw(r);
        const profZh: string = shotProfileLabel(r, aliases);
        const hay: string = `${(r.taste || []).join(' ')} ${(r.defects || []).join(' ')} ${r.note || ''} ${r.misc || ''} ${profRaw} ${profZh} ${r.machineShotFile || ''}`.toLowerCase();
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
    const sample: ScreenSample = {
      ms: Math.max(0, Math.min(Math.round(duration * 1000), Math.round(ms))),
      pressure: Math.round(Math.max(0, Math.min(20, pressure)) * 100) / 100,
      flow: Math.round(Math.max(0, Math.min(12, flow)) * 100) / 100
    };
    const wt: number = Number(s.weight);
    if (!isNaN(wt) && isFinite(wt) && wt >= -10 && wt < 2000) {
      sample.weight = Math.round(Math.max(0, wt) * 10) / 10;
    }
    const gt: number = Number(s.groupTemp);
    if (!isNaN(gt) && isFinite(gt) && gt > 0 && gt < 200) {
      sample.groupTemp = Math.round(gt * 10) / 10;
    }
    const bt: number = Number(s.boilerTemp);
    if (!isNaN(bt) && isFinite(bt) && bt > 0 && bt < 200) {
      sample.boilerTemp = Math.round(bt * 10) / 10;
    }
    const st: number = Number(s.steamTemp);
    if (!isNaN(st) && isFinite(st) && st > 0 && st < 200) {
      sample.steamTemp = Math.round(st * 10) / 10;
    }
    const stCode: number = Number(s.state);
    if (!isNaN(stCode) && isFinite(stCode) && stCode >= 0 && stCode <= 16) {
      sample.state = Math.round(stCode);
    }
    const tp: number = Number(s.targetPressure);
    if (!isNaN(tp) && isFinite(tp) && tp >= 0 && tp <= 20) {
      sample.targetPressure = Math.round(tp * 100) / 100;
    }
    const tf: number = Number(s.targetFlow);
    if (!isNaN(tf) && isFinite(tf) && tf >= 0 && tf <= 12) {
      sample.targetFlow = Math.round(tf * 100) / 100;
    }
    samples.push(sample);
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
  if (unique.length <= 181) {
    unique.forEach((s: ScreenSample) => finalSamples.push(s));
  } else {
    for (let i: number = 0; i < 181; i++) {
      finalSamples.push(unique[Math.round(i * (unique.length - 1) / 180)]);
    }
  }
  const hasPressure: boolean = p.hasPressure === true;
  const hasFlow: boolean = p.hasFlow === true;
  let pressureMax: number = 0;
  let flowMax: number = 0;
  let weightMax: number = 0;
  finalSamples.forEach((s: ScreenSample) => {
    pressureMax = Math.max(pressureMax, s.pressure);
    flowMax = Math.max(flowMax, s.flow);
    if (s.weight !== undefined && s.weight > weightMax) {
      weightMax = s.weight;
    }
  });
  const preinf: number = Number(p.preinfSec);
  const out: ScreenProfile = {
    version: typeof p.version === 'number' && p.version >= 2 ? Math.round(p.version) : 1,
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
  if (!isNaN(preinf) && isFinite(preinf) && preinf > 0 && preinf <= duration) {
    out.preinfSec = Math.round(preinf * 10) / 10;
  }
  const tTemp: number = Number(p.targetTemp);
  if (!isNaN(tTemp) && isFinite(tTemp) && tTemp >= 60 && tTemp <= 110) {
    out.targetTemp = Math.round(tTemp * 10) / 10;
  }
  if (weightMax > 0) {
    out.weightMax = Math.round(weightMax * 10) / 10;
  } else if (typeof p.weightMax === 'number' && isFinite(p.weightMax) && p.weightMax > 0) {
    out.weightMax = Math.round(p.weightMax * 10) / 10;
  }
  return out;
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
    nb.defaultProfile = typeof b.defaultProfile === 'string' && b.defaultProfile.trim() !== ''
      ? b.defaultProfile.trim() : undefined;
    nb.storageMode = b.storageMode === '常温' || b.storageMode === '冷藏' || b.storageMode === '冷冻'
      ? b.storageMode : undefined;
    nb.storageExtraDays = (nb.storageMode === '冷藏' || nb.storageMode === '冷冻') &&
      typeof b.storageExtraDays === 'number' && isFinite(b.storageExtraDays) && b.storageExtraDays >= 0
      ? Math.min(365, Math.round(b.storageExtraDays)) : undefined;
    nb.restMinDays = typeof b.restMinDays === 'number' && isFinite(b.restMinDays) && b.restMinDays >= 0
      ? Math.min(60, Math.round(b.restMinDays)) : undefined;
    nb.restMaxDays = typeof b.restMaxDays === 'number' && isFinite(b.restMaxDays) && b.restMaxDays >= 0
      ? Math.min(365, Math.round(b.restMaxDays)) : undefined;
    if (nb.restMinDays !== undefined && nb.restMaxDays !== undefined && nb.restMaxDays < nb.restMinDays) {
      nb.restMaxDays = nb.restMinDays;
    }
    nb.batches = normalizeBatches(b.batches);
    nb.updatedAt = b.updatedAt || 0;
    return nb;
  });
  d.shots = d.shots.filter((s: Shot): boolean => !!s && !!s.id).map((s: Shot): Shot => {
    const ns: Shot = s;
    ns.taste = Array.isArray(s.taste) ? s.taste : [];
    ns.defects = Array.isArray(s.defects) ? s.defects : [];
    ns.tasters = Array.isArray(s.tasters) ? s.tasters : [];
    ns.segs = Array.isArray(s.segs) ? s.segs.map((x: Seg): Seg => copySeg(x)) : [];
    const rawSens: Sensory = s.sensory ? s.sensory : zeroSensory();
    ns.sensory = {
      acidity: clampStar(Number(rawSens.acidity) || 0),
      sweetness: clampStar(Number(rawSens.sweetness) || 0),
      body: clampStar(Number(rawSens.body) || 0),
      aftertaste: clampStar(Number(rawSens.aftertaste) || 0),
      bitterness: clampStar(Number(rawSens.bitterness) || 0)
    };
    const rawStar: number = Number(s.star);
    ns.star = isFinite(rawStar) ? clampStar(rawStar) : 0;
    ns.mode = s.mode || '恒压';
    ns.note = s.note || '';
    ns.misc = s.misc || '';
    ns.curve = s.curve || '';
    ns.flowSamples = copyFlowSamples(s.flowSamples);
    ns.photo = typeof s.photo === 'string' ? s.photo : '';
    ns.screenProfile = copyScreenProfile(s.screenProfile);
    ns.batchId = typeof s.batchId === 'string' && s.batchId.trim() !== '' ? s.batchId.trim() : undefined;
    ns.updatedAt = s.updatedAt || new Date(s.createdAt).getTime() || 0;
    return ns;
  });
  d.shots.sort((a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());
  d.theme = d.theme || 'obsidian';
  d.cmpBase = d.cmpBase === 'base' ? 'base' : 'prev';
  d.profileAliases = sanitizeProfileAliases(d.profileAliases);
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
  const localAliases: Record<string, string> = sanitizeProfileAliases(local.profileAliases);
  const remoteAliases: Record<string, string> = sanitizeProfileAliases(remote.profileAliases);
  const mergedAliases: Record<string, string> = {};
  const firstAliases: Record<string, string> = (localEmpty || remoteNewer) ? localAliases : remoteAliases;
  const secondAliases: Record<string, string> = (localEmpty || remoteNewer) ? remoteAliases : localAliases;
  Object.keys(firstAliases).forEach((k: string) => {
    mergedAliases[k] = firstAliases[k];
  });
  Object.keys(secondAliases).forEach((k: string) => {
    mergedAliases[k] = secondAliases[k];
  });
  out.profileAliases = mergedAliases;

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

/**
 * 合并外部导入载荷：当 preserveSettings=true（如单条分享 JSON）时，
 * 仅合并 beans / shots / profileAliases，不覆盖本机主题、设备名、昵称与对比基线等全局设置。
 */
export function mergeImportedPayload(local: AppDoc, incoming: AppDoc, preserveSettings: boolean): AppDoc {
  if (!preserveSettings) {
    return mergeDocs(local, incoming);
  }
  const out: AppDoc = cloneDoc(local);
  const bmap: Map<string, Bean> = new Map<string, Bean>();
  out.beans.forEach((b: Bean) => bmap.set(b.id, b));
  incoming.beans.forEach((rb: Bean) => {
    const lb: Bean | undefined = bmap.get(rb.id);
    if (lb === undefined || (rb.updatedAt || 0) > (lb.updatedAt || 0)) {
      bmap.set(rb.id, rb);
    }
  });
  out.beans = Array.from(bmap.values());

  const smap: Map<string, Shot> = new Map<string, Shot>();
  out.shots.forEach((s: Shot) => smap.set(s.id, s));
  incoming.shots.forEach((rs: Shot) => {
    const ls: Shot | undefined = smap.get(rs.id);
    const rsTime: number = rs.updatedAt || new Date(rs.createdAt).getTime() || 0;
    const lsTime: number = ls !== undefined ? (ls.updatedAt || new Date(ls.createdAt).getTime() || 0) : -1;
    if (ls === undefined || rsTime > lsTime) {
      smap.set(rs.id, rs);
    }
  });
  out.shots = Array.from(smap.values());
  out.shots.sort((a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());

  const mergedAliases: Record<string, string> = sanitizeProfileAliases(local.profileAliases);
  const incAliases: Record<string, string> = sanitizeProfileAliases(incoming.profileAliases);
  Object.keys(incAliases).forEach((k: string) => {
    if (mergedAliases[k] === undefined) {
      mergedAliases[k] = incAliases[k];
    }
  });
  out.profileAliases = mergedAliases;
  out.updatedAt = Date.now();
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
  curveCount: number;
  stablePct: number;
  channelingCount: number;
  avgFirstDripSec: number;
  avgLiquidFlow: number;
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
    topTastes: [],
    curveCount: 0,
    stablePct: 0,
    channelingCount: 0,
    avgFirstDripSec: 0,
    avgLiquidFlow: 0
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
  let curveCount: number = 0;
  let channelingCount: number = 0;
  let sumDrip: number = 0;
  let cntDrip: number = 0;
  let sumAvgLf: number = 0;
  let cntAvgLf: number = 0;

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

    const bObj: Bean | undefined = beanMap.get(bid);
    if (bObj !== undefined) {
      let allRow: BeanUsageRow | undefined = allUsageMap.get(bid);
      if (allRow === undefined) {
        allRow = { id: bid, name: bObj.name, g: 0, n: 0, pct: 0, sub: '' };
        allUsageMap.set(bid, allRow);
      }
      allRow.g += doseG;
      allRow.n += 1;
    }

    const ct: number = new Date(r.createdAt).getTime();
    if (ct >= weekFrom && bObj !== undefined) {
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
        wRow = { id: bid, name: bObj.name, g: 0, n: 0, pct: 0, sub: '' };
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

    if (r.screenProfile !== undefined && Array.isArray(r.screenProfile.samples) && r.screenProfile.samples.length >= 2) {
      curveCount++;
      const cs: CurveAnalytics = analyzeScreenProfile(r.screenProfile);
      if (cs.channelingMs >= 0) {
        channelingCount++;
      }
      if (cs.firstDripSec >= 0) {
        sumDrip += cs.firstDripSec;
        cntDrip++;
      }
      if (cs.avgLiquidFlow > 0) {
        sumAvgLf += cs.avgLiquidFlow;
        cntAvgLf++;
      }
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
    topTastes: topTastes.slice(0, 12),
    curveCount: curveCount,
    stablePct: curveCount > 0 ? Math.round(((curveCount - channelingCount) / curveCount) * 100) : 0,
    channelingCount: channelingCount,
    avgFirstDripSec: cntDrip > 0 ? Math.round((sumDrip / cntDrip) * 10) / 10 : 0,
    avgLiquidFlow: cntAvgLf > 0 ? Math.round((sumAvgLf / cntAvgLf) * 100) / 100 : 0
  };
}

export function emptySensory(): Sensory {
  return zeroSensory();
}

export function clampStar(n: number): number {
  if (!isFinite(n) || isNaN(n)) {
    return 0;
  }
  return Math.max(0, Math.min(5, Math.round(n)));
}

export function tasterText(list: Taster[]): string {
  return (list || []).map((t: Taster): string => `${t.who}：${t.text}`).join('；');
}

export interface CurveDerivedPoint {
  ms: number;
  /** 平滑液流速度（g/s），无蓝牙秤数据时为 -1 */
  liquidFlow: number;
  /** 顺应性质量平衡粉饼有效流量 Q_puck（ml/s） */
  puckFlow: number;
  /** 粉饼阻力 sqrt(P)/Q_puck（s·sqrt(bar)/ml，封顶 25），无效段为 -1 */
  resistance: number;
}

export interface CurvePhaseStat {
  name: string;
  durS: number;
  avgP: number;
  avgF: number;
  dW: number | null;
  avgT: number | null;
  tSpan: number | null;
  avgR: number | null;
}

export interface CurveAnalytics {
  points: CurveDerivedPoint[];
  hasLiquidFlow: boolean;
  hasResistance: boolean;
  /** 首滴时间（秒），未检测到为 -1 */
  firstDripSec: number;
  peakLiquidFlow: number;
  avgLiquidFlow: number;
  /** 疑似通道效应时刻（ms），未检测到为 -1 */
  channelingMs: number;
  channelingR: number;
}

/**
 * 咖啡师进阶曲线分析（纯计算，零副作用）：
 * 1) 对蓝牙秤重量做 1.0s 滑动窗口最小二乘斜率 + EMA 平滑，得到抗抖动的实时液流速度（g/s）与首滴时间；
 * 2) 按 GaggiMate-Primus 顺应性质量平衡模型计算粉饼有效流量 Q_puck 与阻力 sqrt(P)/Q_puck（封顶 25）；
 * 3) 在主萃取段检测压力未主动下调前提下的阻力骤降（跌破峰值 75%），标记疑似通道效应。
 */
export function analyzeScreenProfile(profile: ScreenProfile): CurveAnalytics {
  const samples: ScreenSample[] = profile.samples || [];
  const n: number = samples.length;
  const outPoints: CurveDerivedPoint[] = [];
  if (n < 2) {
    return {
      points: outPoints,
      hasLiquidFlow: false,
      hasResistance: false,
      firstDripSec: -1,
      peakLiquidFlow: 0,
      avgLiquidFlow: 0,
      channelingMs: -1,
      channelingR: 0
    };
  }

  let hasWeight: boolean = false;
  for (let i: number = 0; i < n; i++) {
    if (samples[i].weight !== undefined && (samples[i].weight as number) > 0.2) {
      hasWeight = true;
      break;
    }
  }

  // 1) 平滑液流速度（g/s）：1.0s 窗口线性回归斜率 + EMA(alpha=0.35)
  const rawLf: number[] = [];
  const smoothLf: number[] = [];
  let emaLf: number = 0;
  let emaLfInit: boolean = false;

  for (let i: number = 0; i < n; i++) {
    if (!hasWeight || samples[i].weight === undefined) {
      rawLf.push(-1);
      smoothLf.push(-1);
      continue;
    }
    const tCur: number = samples[i].ms;
    let sumT: number = 0;
    let sumW: number = 0;
    let sumTT: number = 0;
    let sumTW: number = 0;
    let cnt: number = 0;
    for (let j: number = i; j >= 0; j--) {
      if (tCur - samples[j].ms > 1000) {
        break;
      }
      if (samples[j].weight === undefined) {
        continue;
      }
      const dt: number = (samples[j].ms - tCur) / 1000;
      const wv: number = samples[j].weight as number;
      sumT += dt;
      sumW += wv;
      sumTT += dt * dt;
      sumTW += dt * wv;
      cnt += 1;
    }
    let slope: number = 0;
    if (cnt >= 2) {
      const denom: number = cnt * sumTT - sumT * sumT;
      if (denom > 1e-6) {
        slope = (cnt * sumTW - sumT * sumW) / denom;
      }
    }
    const clamped: number = Math.max(0, Math.min(8.0, slope));
    rawLf.push(clamped);
    if (!emaLfInit) {
      emaLf = clamped;
      emaLfInit = true;
    } else {
      emaLf = 0.35 * clamped + 0.65 * emaLf;
    }
    smoothLf.push(Math.round(emaLf * 100) / 100);
  }

  // 2) 首滴时间检测：首次 weight >= 0.3g 且连续 2 帧液流 >= 0.2 g/s
  let firstDripMs: number = -1;
  let dripStreak: number = 0;
  if (hasWeight) {
    for (let i: number = 0; i < n; i++) {
      const wv: number = samples[i].weight !== undefined ? (samples[i].weight as number) : 0;
      const lf: number = smoothLf[i];
      if (wv >= 0.3 && lf >= 0.2) {
        dripStreak += 1;
        if (dripStreak >= 2) {
          firstDripMs = samples[Math.max(0, i - 1)].ms;
          break;
        }
      } else {
        dripStreak = 0;
      }
    }
  }

  // 3) GaggiMate-Primus 顺应性质量平衡粉饼流量与阻力模型（C0 = 0.85 mL）
  //    Q_puck = clamp(Q_pump - (0.85 / max(0.5, P)) * dP/dt, 0, 20)
  //    R_puck = min(25, sqrt(P) / Q_puck)
  let prevMs: number = -1;
  let prevP: number = samples[0].pressure || 0;
  let dPdt: number = 0;
  let qPuck: number = samples[0].flow || 0;
  let rEma: number = 0;
  let hasResistance: boolean = false;
  let peakLf: number = 0;
  let sumLf: number = 0;
  let cntLf: number = 0;
  const resArr: number[] = [];

  for (let i: number = 0; i < n; i++) {
    const s: ScreenSample = samples[i];
    const lf: number = smoothLf[i];
    const curP: number = s.pressure || 0;
    const curF: number = s.flow || 0;
    if (lf >= 0) {
      if (lf > peakLf) {
        peakLf = lf;
      }
      if (firstDripMs >= 0 && s.ms >= firstDripMs && lf > 0.05) {
        sumLf += lf;
        cntLf += 1;
      }
    }
    const valveOpen: boolean = s.state !== 3 && (s.state === 1 || s.state === 2 || curP > 0.2 || curF > 0.1);
    if (valveOpen) {
      if (prevMs < 0 || s.ms <= prevMs || (s.ms - prevMs) > 1000) {
        prevP = curP;
        dPdt = 0;
        qPuck = curF;
        prevMs = s.ms;
      } else {
        const dtS: number = (s.ms - prevMs) / 1000;
        if (dtS >= 0.04) {
          const rawDp: number = Math.max(-15, Math.min(15, (curP - prevP) / dtS));
          const alphaDp: number = dtS / (0.25 + dtS);
          dPdt += alphaDp * (rawDp - dPdt);
          prevP = curP;
          prevMs = s.ms;
          const cEff: number = 0.85 / Math.max(0.5, curP);
          const rawQ: number = Math.max(0, Math.min(20, curF - cEff * dPdt));
          const alphaQ: number = dtS / (0.35 + dtS);
          qPuck += alphaQ * (rawQ - qPuck);
          if ((qPuck < 0.02 && curF < 0.02 && Math.abs(dPdt) < 0.1) || (curF < 0.05 && dPdt < -0.5)) {
            qPuck = 0;
          }
        }
      }
    } else {
      qPuck = 0;
      dPdt = 0;
      prevP = curP;
      prevMs = -1;
    }
    let rVal: number = -1;
    if (valveOpen && curP > 0.8 && curF > 0.05 && qPuck > 0.15) {
      const rawR: number = Math.min(25.0, Math.sqrt(curP) / qPuck);
      rEma = rEma <= 0.01 ? rawR : (0.75 * rEma + 0.25 * rawR);
      rVal = Math.round(rEma * 100) / 100;
      hasResistance = true;
    } else if (!valveOpen || curP <= 0.5) {
      rEma = 0;
    }
    resArr.push(rVal);
    outPoints.push({
      ms: s.ms,
      liquidFlow: lf,
      puckFlow: Math.round(qPuck * 100) / 100,
      resistance: rVal
    });
  }

  // 4) 疑似通道效应检测：跳过首滴后 2.5s 建流稳定期，主萃取段压力未主动下调（>=85%），但阻力在 1.2–2.6s 内跌破峰值 75%
  let channelingMs: number = -1;
  let channelingR: number = 0;
  const stableStartMs: number = firstDripMs >= 0 ? (firstDripMs + 2500) : 5000;
  for (let i: number = 0; i < n; i++) {
    const curR: number = resArr[i];
    if (curR < 0) {
      continue;
    }
    const curMs: number = samples[i].ms;
    const curP: number = samples[i].pressure;
    if (curP < 2.0 || curMs < stableStartMs + 1200) {
      continue;
    }
    for (let j: number = i - 1; j >= 0; j--) {
      if (samples[j].ms < stableStartMs) {
        break;
      }
      const dt: number = curMs - samples[j].ms;
      if (dt < 1200) {
        continue;
      }
      if (dt > 2600) {
        break;
      }
      const pR: number = resArr[j];
      const pP: number = samples[j].pressure;
      if (pR >= 1.2 && pP >= 2.0 && curP >= pP * 0.85 && curR <= pR * 0.75) {
        channelingMs = curMs;
        channelingR = curR;
        break;
      }
    }
    if (channelingMs >= 0) {
      break;
    }
  }

  return {
    points: outPoints,
    hasLiquidFlow: hasWeight && peakLf > 0.05,
    hasResistance: hasResistance,
    firstDripSec: firstDripMs >= 0 ? Math.round(firstDripMs / 100) / 10 : -1,
    peakLiquidFlow: Math.round(peakLf * 100) / 100,
    avgLiquidFlow: cntLf > 0 ? Math.round((sumLf / cntLf) * 100) / 100 : 0,
    channelingMs: channelingMs,
    channelingR: channelingR
  };
}

export interface ParsedOliwareShot {
  number: number;
  profileName: string;
  durationSec: number;
  preinfSec: number;
  weightG: number;
  tempC: number;
  peakBar: number;
  profile: ScreenProfile;
  sourceFile?: string;
  shotTs?: number;
}

function readU16LE(b: Uint8Array, off: number): number {
  return b[off] | (b[off + 1] << 8);
}

function readI16LE(b: Uint8Array, off: number): number {
  const v: number = b[off] | (b[off + 1] << 8);
  return v >= 0x8000 ? v - 0x10000 : v;
}

function readU32LE(b: Uint8Array, off: number): number {
  return (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) >>> 0;
}

export function decodeUtf8Name(bytes: Uint8Array, off: number, maxLen: number): string {
  let end: number = off;
  const limit: number = Math.min(bytes.length, off + maxLen);
  while (end < limit && bytes[end] !== 0) {
    end++;
  }
  let out: string = '';
  let i: number = off;
  while (i < end) {
    const b0: number = bytes[i++];
    if (b0 < 0x80) {
      if (b0 >= 32) {
        out += String.fromCharCode(b0);
      }
    } else if ((b0 & 0xe0) === 0xc0 && i < end && (bytes[i] & 0xc0) === 0x80) {
      const b1: number = bytes[i++];
      const cp: number = ((b0 & 0x1f) << 6) | (b1 & 0x3f);
      if (cp >= 0x80) {
        out += String.fromCharCode(cp);
      }
    } else if ((b0 & 0xf0) === 0xe0 && i + 1 < end && (bytes[i] & 0xc0) === 0x80 && (bytes[i + 1] & 0xc0) === 0x80) {
      const b1: number = bytes[i++];
      const b2: number = bytes[i++];
      const cp: number = ((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
      if (cp >= 0x800) {
        out += String.fromCharCode(cp);
      }
    } else if ((b0 & 0xf8) === 0xf0 && i + 2 < end && (bytes[i] & 0xc0) === 0x80 && (bytes[i + 1] & 0xc0) === 0x80 && (bytes[i + 2] & 0xc0) === 0x80) {
      const b1: number = bytes[i++];
      const b2: number = bytes[i++];
      const b3: number = bytes[i++];
      const cp: number = (((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f)) - 0x10000;
      if (cp >= 0 && cp <= 0xfffff) {
        out += String.fromCharCode(0xd800 | (cp >> 10), 0xdc00 | (cp & 0x3ff));
      }
    }
  }
  return out.trim();
}

export function analyzeScreenPhases(profile: ScreenProfile | undefined, stats?: CurveAnalytics): CurvePhaseStat[] {
  if (!profile || !profile.samples || profile.samples.length < 4) {
    return [];
  }
  const samples: ScreenSample[] = profile.samples;
  const n: number = samples.length;
  const pts: CurveDerivedPoint[] = stats ? stats.points : [];
  const totalMs: number = samples[n - 1].ms;
  const preMs: number = profile.preinfSec !== undefined && profile.preinfSec > 0 ? Math.round(profile.preinfSec * 1000) : 0;
  let peakP: number = 0;
  for (let i: number = 0; i < n; i++) {
    if ((samples[i].pressure || 0) > peakP) {
      peakP = samples[i].pressure || 0;
    }
  }
  let rampEndMs: number = preMs;
  if (peakP >= 2.5) {
    const thr: number = peakP * 0.85;
    for (let i: number = 0; i < n; i++) {
      if (samples[i].ms >= preMs && (samples[i].pressure || 0) >= thr) {
        rampEndMs = samples[i].ms;
        break;
      }
    }
  }
  const postStart: number = Math.max(preMs, rampEndMs);
  const postDur: number = Math.max(0, totalMs - postStart);
  const tailStart: number = postStart + Math.round(postDur * 0.7);
  const names: string[] = [];
  const starts: number[] = [];
  const ends: number[] = [];
  if (preMs > 300) { names.push('预浸段'); starts.push(0); ends.push(preMs); }
  if (rampEndMs - preMs > 400) { names.push('升压段'); starts.push(preMs); ends.push(rampEndMs); }
  if (tailStart - postStart > 500) { names.push('主萃段'); starts.push(postStart); ends.push(tailStart); }
  if (totalMs - tailStart > 500) { names.push('尾段'); starts.push(tailStart); ends.push(totalMs + 1); }
  if (names.length === 0) { names.push('全程'); starts.push(0); ends.push(totalMs + 1); }
  const out: CurvePhaseStat[] = [];
  for (let k: number = 0; k < names.length; k++) {
    const idxs: number[] = [];
    for (let i: number = 0; i < n; i++) {
      if (samples[i].ms >= starts[k] && samples[i].ms < ends[k]) {
        idxs.push(i);
      }
    }
    if (idxs.length < 2) {
      continue;
    }
    let sP: number = 0;
    let sF: number = 0;
    let sR: number = 0;
    let cR: number = 0;
    let sT: number = 0;
    let cT: number = 0;
    let tMin: number = 999;
    let tMax: number = -999;
    let wA: number | null = null;
    let wB: number | null = null;
    for (let m: number = 0; m < idxs.length; m++) {
      const idx: number = idxs[m];
      const s: ScreenSample = samples[idx];
      const dp: CurveDerivedPoint | undefined = pts[idx];
      sP += s.pressure || 0;
      sF += s.flow || 0;
      if (dp !== undefined && dp.resistance >= 0) {
        sR += dp.resistance;
        cR++;
      }
      if (s.groupTemp !== undefined && s.groupTemp >= 50 && s.groupTemp <= 120) {
        sT += s.groupTemp;
        cT++;
        if (s.groupTemp < tMin) tMin = s.groupTemp;
        if (s.groupTemp > tMax) tMax = s.groupTemp;
      }
      if (s.weight !== undefined) {
        if (wA === null) wA = s.weight;
        wB = s.weight;
      }
    }
    const durS: number = Math.max(0.1, (samples[idxs[idxs.length - 1]].ms - samples[idxs[0]].ms) / 1000);
    out.push({
      name: names[k],
      durS: Math.round(durS * 10) / 10,
      avgP: Math.round((sP / idxs.length) * 10) / 10,
      avgF: Math.round((sF / idxs.length) * 100) / 100,
      dW: (wA !== null && wB !== null) ? Math.max(0, Math.round((wB - wA) * 10) / 10) : null,
      avgT: cT > 0 ? Math.round((sT / cT) * 10) / 10 : null,
      tSpan: cT > 0 ? Math.round((tMax - tMin) * 10) / 10 : null,
      avgR: cR > 0 ? Math.round((sR / cR) * 100) / 100 : null
    });
  }
  return out;
}

/**
 * 解析 Oliware v0.23.0 机内 /o1y/shots/XXXX.bin 原始萃取二进制文件。
 * 格式由原厂 _k1b6 / _kb42 确认：
 * - [0..63] 64B header: rec_v(+0)=4, number(+2 u16), duration_ms(+8 u32), preinf_ms(+12 u16),
 *   period_ms(+14 u16), channel_len(+16 u16 <=1500), weight_dg(+18 i16), mode(+21 u8),
 *   temperature_c(+30 u8), trace_count(+32 u16 <=300), profile_name(+40..63)
 * - [64 .. 64+channel_len-1] channel[]
 * - [64+channel_len ..] trace_count * 10B: (t_dms, p_cdbar, pdl_cdbar, f_cdml_s, w_dg) 5x u16 LE
 */
export function parseOliwareShotBin(bytes: Uint8Array): ParsedOliwareShot | null {
  if (!bytes || bytes.length < 64) {
    return null;
  }
  const recV: number = bytes[0];
  if (recV !== 4) {
    return null;
  }
  const shotNo: number = readU16LE(bytes, 2);
  const durationMs: number = readU32LE(bytes, 8);
  const preinfMs: number = readU16LE(bytes, 12);
  const channelLen: number = readU16LE(bytes, 16);
  const weightDg: number = readI16LE(bytes, 18);
  const tempC: number = bytes[30];
  const traceCount: number = readU16LE(bytes, 32);
  if (channelLen > 1500 || traceCount > 300) {
    return null;
  }
  const traceOff: number = 64 + channelLen;
  if (traceCount < 2 || traceOff + traceCount * 10 > bytes.length) {
    return null;
  }
  const profileName: string = decodeUtf8Name(bytes, 40, 24) || `机内记录 #${shotNo}`;
  const samples: ScreenSample[] = [];
  let pMax: number = 0;
  let fMax: number = 0;
  let wMax: number = 0;
  const hasScaleHeader: boolean = weightDg > 0;

  for (let i: number = 0; i < traceCount; i++) {
    const base: number = traceOff + i * 10;
    const tDms: number = readU16LE(bytes, base);
    const pCdbar: number = readU16LE(bytes, base + 2);
    const pdlCdbar: number = readU16LE(bytes, base + 4);
    const fCdml: number = readU16LE(bytes, base + 6);
    const wDgRaw: number = readU16LE(bytes, base + 8);

    const ms: number = tDms * 100;
    const pressure: number = Math.round(pCdbar) / 100;
    const targetPressure: number | undefined = pdlCdbar <= 2000 ? Math.round(pdlCdbar) / 100 : undefined;
    const flow: number = Math.round(fCdml) / 100;
    const validW: boolean = wDgRaw !== 0xffff && wDgRaw <= 30000 && (hasScaleHeader || wDgRaw > 0);
    const weight: number | undefined = validW ? Math.round(wDgRaw) / 10 : undefined;

    if (pressure > pMax) {
      pMax = pressure;
    }
    if (flow > fMax) {
      fMax = flow;
    }
    if (weight !== undefined && weight > wMax) {
      wMax = weight;
    }

    samples.push({
      ms: ms,
      pressure: pressure,
      flow: flow,
      weight: weight,
      groupTemp: tempC >= 60 && tempC <= 110 ? tempC : undefined,
      state: preinfMs > 0 && ms <= preinfMs ? 1 : 2,
      targetPressure: targetPressure
    });
  }

  const lastMs: number = samples.length > 0 ? samples[samples.length - 1].ms : 0;
  const durSec: number = Math.max(1, Math.round(Math.max(durationMs, lastMs) / 1000));
  const preSec: number = preinfMs >= 500 ? Math.round(preinfMs / 100) / 10 : 0;
  const finalWeightG: number = weightDg > 0 ? Math.round(weightDg) / 10 : (wMax >= 0.5 ? Math.round(wMax * 10) / 10 : 0);

  const profile: ScreenProfile = {
    version: 2,
    duration: durSec,
    preinfSec: preSec > 0 ? preSec : undefined,
    targetTemp: tempC >= 60 && tempC <= 110 ? tempC : undefined,
    mode: profileName,
    hasPressure: true,
    hasFlow: true,
    pressureMax: Math.round(pMax * 10) / 10,
    flowMax: Math.round(fMax * 10) / 10,
    weightMax: finalWeightG > 0 ? finalWeightG : undefined,
    status: 'ok',
    samples: samples,
    extractedAt: new Date().toISOString()
  };

  return {
    number: shotNo,
    profileName: profileName,
    durationSec: durSec,
    preinfSec: preSec,
    weightG: finalWeightG,
    tempC: tempC >= 60 && tempC <= 110 ? tempC : 0,
    peakBar: Math.round(pMax * 10) / 10,
    profile: profile
  };
}

export interface TargetCurvePt {
  ms: number;
  val: number;
}

export interface PhaseMarker {
  ms: number;
  label: string;
  color: string;
  priority: number;
}

export interface TargetPlan {
  targetTemp: number;
  pressurePoints: TargetCurvePt[];
  markers: PhaseMarker[];
  source: string;
}

export interface MachineProfilePlan {
  mode: string;
  totalSec: number;
  preinfSec: number;
  points: TargetCurvePt[];
}

/**
 * 将机内方案（GET /api/profiles 条目）转为待机预设目标曲线点序列，
 * 用于在实时曲线卡片待机态预览当前激活方案的目标压力/流速走势。
 */
export function buildMachineProfilePlan(p: OliwareProfileItem | null | undefined): MachineProfilePlan | null {
  if (p === null || p === undefined || !Array.isArray(p.steps) || p.steps.length === 0) {
    return null;
  }
  const mode: string = p.mode === 1 ? 'flow' : 'pressure';
  const preSec: number = p.preinfSec > 0 ? p.preinfSec : 0;
  const points: TargetCurvePt[] = [];
  let tMs: number = 0;
  let prevVal: number = 0;

  if (preSec > 0) {
    const preVal: number = mode === 'flow' ? 1.5 : 2.5;
    points.push({ ms: 0, val: preVal });
    tMs = Math.round(preSec * 1000);
    points.push({ ms: tMs, val: preVal });
    prevVal = preVal;
  }

  for (let i: number = 0; i < p.steps.length; i++) {
    const st: OliwareProfileStep = p.steps[i];
    const cond: number = st.cond !== undefined ? st.cond : 0;
    const cval: number = st.cval !== undefined ? st.cval : 0;
    const estDur: number = (cond === 1 && cval > 0) ? Math.max(5, Math.min(45, Math.round(cval / 1.8))) : 15;
    const durSec: number = st.durSec > 0 ? st.durSec : estDur;
    const rampSec: number = st.rampSec > 0 ? Math.min(st.rampSec, durSec) : 0;
    const tgt: number = Math.max(0, st.target);
    if (points.length === 0) {
      points.push({ ms: 0, val: rampSec > 0 ? 0 : tgt });
    } else if (rampSec === 0 && prevVal !== tgt) {
      points.push({ ms: tMs, val: tgt });
    }
    if (rampSec > 0) {
      points.push({ ms: tMs + Math.round(rampSec * 1000), val: tgt });
    }
    tMs += Math.round(durSec * 1000);
    points.push({ ms: tMs, val: tgt });
    prevVal = tgt;
  }

  if (points.length < 2 || tMs <= 0) {
    return null;
  }
  return {
    mode: mode,
    totalSec: Math.round((tMs / 1000) * 10) / 10,
    preinfSec: preSec,
    points: points
  };
}

/**
 * 从机内 .bin 曲线（pdl_cdbar / temperature_c / preinfSec）与 App 萃取记录（shot.temp / pre / pressure / segs）
 * 综合生成 Gaggimate 风格的目标虚线与阶段标记节点，供图表渲染与全屏分析复用。
 */
export function buildTargetPlan(profile: ScreenProfile, shot?: Shot | null, stats?: CurveAnalytics | null): TargetPlan {
  const samples: ScreenSample[] = profile.samples || [];
  let totalMs: number = Math.max(1000, Math.round((profile.duration || 0) * 1000));
  if (samples.length > 0 && samples[samples.length - 1].ms > totalMs) {
    totalMs = samples[samples.length - 1].ms;
  }

  let targetTemp: number = 0;
  if (profile.targetTemp !== undefined && profile.targetTemp >= 60 && profile.targetTemp <= 110) {
    targetTemp = profile.targetTemp;
  } else if (shot !== undefined && shot !== null) {
    const st: number = num(shot.temp);
    if (st >= 60 && st <= 110) {
      targetTemp = st;
    }
  }

  let preMs: number = profile.preinfSec !== undefined && profile.preinfSec > 0
    ? Math.round(profile.preinfSec * 1000)
    : 0;
  if (preMs === 0) {
    samples.forEach((s: ScreenSample) => {
      if (s.state === 1 && s.ms > preMs) {
        preMs = s.ms;
      }
    });
  }
  let preBarFromShot: number = 0;
  if (shot !== undefined && shot !== null && shot.pre) {
    const preParsed = decodePre(shot.pre);
    if (preMs === 0 && preParsed.mode === '时间' && preParsed.val > 0) {
      preMs = Math.round(preParsed.val * 1000);
    }
    const pb: number = num(preParsed.bar);
    if (pb > 0 && pb <= 15) {
      preBarFromShot = pb;
    }
  }
  if (preMs >= totalMs) {
    preMs = 0;
  }

  const pressurePoints: TargetCurvePt[] = [];
  const rawMarkers: PhaseMarker[] = [];
  let source: string = '';

  // 1) 优先使用机内 .bin 逐点目标/拨杆压力（pdl_cdbar）
  let hasBinTarget: boolean = false;
  for (let i: number = 0; i < samples.length; i++) {
    const tp: number | undefined = samples[i].targetPressure;
    if (tp !== undefined && tp > 0.05) {
      hasBinTarget = true;
      break;
    }
  }
  if (hasBinTarget) {
    source = 'bin';
    samples.forEach((s: ScreenSample) => {
      if (s.targetPressure !== undefined) {
        pressurePoints.push({ ms: s.ms, val: s.targetPressure });
      }
    });
  } else if (shot !== undefined && shot !== null) {
    // 2) 回退到 App 萃取记录中的目标设定（预浸 + 恒压 / 分段 segs）
    const isFlowMode: boolean = shot.segKind === 'flow' || /变流|恒流|变速/.test(shot.mode || '');
    if (!isFlowMode) {
      if (preMs > 0 && preBarFromShot > 0) {
        pressurePoints.push({ ms: 0, val: preBarFromShot });
        pressurePoints.push({ ms: preMs, val: preBarFromShot });
      }
      const validSegs: Seg[] = (shot.segs || []).filter((sg: Seg): boolean => num(sg.p) > 0);
      if (validSegs.length > 0 && /变压|分段/.test(shot.mode || '')) {
        source = 'segs';
        let curMs: number = preMs;
        const remainSegs: number = validSegs.length;
        for (let i: number = 0; i < validSegs.length; i++) {
          const sg: Seg = validSegs[i];
          const pVal: number = num(sg.p);
          let segDurMs: number = 0;
          if (sg.trig === '到时间' && num(sg.until) > 0) {
            segDurMs = Math.round(num(sg.until) * 1000);
          } else {
            const leftSlots: number = Math.max(1, remainSegs - i);
            segDurMs = Math.max(1000, Math.round((totalMs - curMs) / leftSlots));
          }
          const nextMs: number = i === validSegs.length - 1 ? totalMs : Math.min(totalMs, curMs + segDurMs);
          pressurePoints.push({ ms: curMs, val: pVal });
          pressurePoints.push({ ms: nextMs, val: pVal });
          if (i > 0 || preMs === 0) {
            rawMarkers.push({ ms: curMs, label: `${pVal}bar`, color: '#60A5FA', priority: 3 });
          }
          curMs = nextMs;
          if (curMs >= totalMs) {
            break;
          }
        }
      } else {
        const flatP: number = num(shot.pressure);
        if (flatP > 0 && flatP <= 16) {
          source = 'const';
          pressurePoints.push({ ms: preMs, val: flatP });
          pressurePoints.push({ ms: totalMs, val: flatP });
        }
      }
    }
  }

  // 3) 阶段竖线与顶部胶囊标记（按优先级去重，避免横轴拥挤重叠）
  const cs: CurveAnalytics = stats !== undefined && stats !== null ? stats : analyzeScreenProfile(profile);
  if (preMs > 0) {
    rawMarkers.push({ ms: 0, label: '预浸', color: '#4ADE80', priority: 1 });
    rawMarkers.push({ ms: preMs, label: '主萃', color: '#38BDF8', priority: 4 });
  }
  if (cs.firstDripSec >= 0) {
    rawMarkers.push({ ms: Math.round(cs.firstDripSec * 1000), label: '首滴', color: '#22D3EE', priority: 5 });
  }
  if (cs.channelingMs >= 0) {
    rawMarkers.push({ ms: cs.channelingMs, label: '通道', color: '#FB923C', priority: 6 });
  }
  // 峰值压力时刻
  let peakMs: number = -1;
  let peakVal: number = 0;
  samples.forEach((s: ScreenSample) => {
    if (s.pressure > peakVal) {
      peakVal = s.pressure;
      peakMs = s.ms;
    }
  });
  if (peakMs > 0 && peakVal >= 3.0) {
    rawMarkers.push({ ms: peakMs, label: `峰${peakVal.toFixed(1)}`, color: '#F87171', priority: 2 });
  }

  // 按优先级从高到低挑选，保持至少 11% 时间轴间距避免胶囊互相遮挡
  rawMarkers.sort((a: PhaseMarker, b: PhaseMarker): number => b.priority - a.priority);
  const picked: PhaseMarker[] = [];
  const minGapMs: number = totalMs * 0.11;
  rawMarkers.forEach((m: PhaseMarker) => {
    const clash: boolean = picked.some((p: PhaseMarker): boolean => Math.abs(p.ms - m.ms) < minGapMs);
    if (!clash) {
      picked.push(m);
    }
  });
  picked.sort((a: PhaseMarker, b: PhaseMarker): number => a.ms - b.ms);

  return {
    targetTemp: targetTemp,
    pressurePoints: pressurePoints,
    markers: picked,
    source: source
  };
}

/**
 * 将咖啡豆信息、本次萃取参数、过程曲线关键特征（首滴/液流/阻力/通道）及同豆近期历史
 * 整理为结构化中文调参诊断 Prompt，既可直接复制给任意大模型，也可供 App 内 API 直连分析。
 */
export function buildAiBrewPrompt(bean: Bean | null, shot: Shot, sameBeanShots: Shot[]): string {
  const lines: string[] = [];
  lines.push('你是一位资深意式咖啡师与萃取数据工程师。请结合以下豆子档案、萃取参数、曲线特征与感官反馈，给出精准的诊断与下一杯调参建议。');
  lines.push('');

  lines.push('【一、咖啡豆信息】');
  if (bean !== null) {
    const age: number = shotBeanAge(bean, shot);
    const matchedBatch: BeanBatch | null = batchOfShot(bean, shot);
    const effRoastDate: string = matchedBatch !== null && matchedBatch.roastDate ? matchedBatch.roastDate : bean.roastDate;
    const meta: string[] = [];
    if (bean.brand) {
      meta.push(`烘焙商:${bean.brand}`);
    }
    if (bean.country) meta.push(`产地:${bean.country}`);
    if (bean.process) meta.push(`处理法:${bean.process}`);
    if (bean.roast) meta.push(`烘焙度:${bean.roast}`);
    if (effRoastDate) meta.push(`烘焙日:${effRoastDate}（养豆第 ${age} 天）`);
    lines.push(`- 豆名：${bean.name}${meta.length > 0 ? `（${meta.join(' · ')}）` : ''}`);
    if (bean.note) {
      lines.push(`- 豆卡备注：${bean.note}`);
    }
  } else {
    lines.push(`- 豆名：未关联豆卡（养豆第 ${shot.beanAge || 0} 天）`);
  }

  const d: Derived = derive(shot.dose, shot.yield, shot.time);
  lines.push('');
  lines.push('【二、本次萃取参数】');
  lines.push(`- 设备：${shot.machine.espresso || '未知咖啡机'} + ${shot.machine.grinder || '未知磨豆机'}`);
  lines.push(`- 粉量/液重/时长：${shot.dose || '—'} g → ${shot.yield || '—'} g（粉液比 ${d.ratio}），用时 ${shot.time || '—'} s（均流 ${d.flow}）`);
  lines.push(`- 研磨度：${shot.grind || '—'} ｜ 水温：${shot.temp || '—'} ℃ ｜ 预浸：${preShort(shot.pre)} ｜ 模式：${shot.mode}（${segBrief(shotRow(shot))}）`);
  const profLabel: string = shot.curve || (shot.screenProfile ? shot.screenProfile.mode : '');
  if (profLabel !== '' || (shot.segs && shot.segs.length > 0)) {
    const segPart: string = (shot.segs && shot.segs.length > 0)
      ? shot.segs.map((sg: Seg): string => {
          const val: string = shot.segKind === 'flow' ? `${sg.flow || sg.p}ml/s` : `${sg.p || sg.flow}bar`;
          return `${val}/${sg.until || ''}${sg.trig === 'weight' ? 'g' : 's'}`;
        }).join(' → ')
      : '';
    lines.push(`- 本杯机内执行方案：${profLabel || '—'}${segPart !== '' ? `（设定分段：${segPart}）` : ''}`);
  }

  if (shot.screenProfile !== undefined && shot.screenProfile.samples.length >= 2) {
    const sp: ScreenProfile = shot.screenProfile;
    const cs: CurveAnalytics = analyzeScreenProfile(sp);
    lines.push('');
    lines.push('【三、过程曲线关键特征】');
    const summary: string[] = [
      `总时长 ${sp.duration}s`,
      `预浸 ${sp.preinfSec !== undefined ? `${sp.preinfSec}s` : '无'}`,
      `峰值压力 ${sp.pressureMax.toFixed(1)} bar`,
      `峰值泵流 ${sp.flowMax.toFixed(1)} ml/s`
    ];
    if (sp.weightMax !== undefined && sp.weightMax > 0) {
      summary.push(`液重 ${sp.weightMax.toFixed(1)} g`);
    }
    if (cs.firstDripSec >= 0) {
      const effSec: number = Math.max(0, sp.duration - cs.firstDripSec);
      summary.push(`首滴时间 ${cs.firstDripSec.toFixed(1)} s（有效出液 ${effSec.toFixed(1)} s）`);
    }
    if (cs.hasLiquidFlow) {
      summary.push(`平滑液流 峰 ${cs.peakLiquidFlow.toFixed(2)} / 均 ${cs.avgLiquidFlow.toFixed(2)} g/s`);
    }
    summary.push(cs.channelingMs >= 0
      ? `疑似通道效应：是（@${(cs.channelingMs / 1000).toFixed(1)}s，阻力骤降至 ${cs.channelingR.toFixed(1)}）`
      : '疑似通道效应：未检出');
    lines.push(`- 摘要：${summary.join(' · ')}`);

    // 均匀抽样最多 8 个关键时间点给 AI 看曲线走势
    const totalPts: number = sp.samples.length;
    const pickCount: number = Math.min(8, totalPts);
    const ptStrs: string[] = [];
    for (let k: number = 0; k < pickCount; k++) {
      const idx: number = pickCount === 1 ? 0 : Math.round(k * (totalPts - 1) / (pickCount - 1));
      const s: ScreenSample = sp.samples[idx];
      const dp: CurveDerivedPoint | undefined = cs.points[idx];
      const tSec: string = (s.ms / 1000).toFixed(1);
      const wPart: string = s.weight !== undefined ? `/${s.weight.toFixed(1)}g` : '';
      const rPart: string = dp !== undefined && dp.resistance >= 0 ? `/R=${dp.resistance.toFixed(1)}` : '';
      ptStrs.push(`${tSec}s:${s.pressure.toFixed(1)}bar/${s.flow.toFixed(1)}ml${wPart}${rPart}`);
    }
    lines.push(`- 关键节点：${ptStrs.join(' → ')}`);
    const phases: CurvePhaseStat[] = analyzeScreenPhases(sp, cs);
    if (phases.length > 0) {
      const phStrs: string[] = phases.map((p: CurvePhaseStat): string => {
        const wPart: string = p.dW !== null ? `/出液${p.dW}g` : '';
        const rPart: string = p.avgR !== null ? `/均阻${p.avgR}` : '';
        const tPart: string = p.avgT !== null ? `/${p.avgT}℃` : '';
        return `${p.name}(${p.durS}s: 均压${p.avgP}bar/均流${p.avgF}ml${wPart}${rPart}${tPart})`;
      });
      lines.push(`- 分阶段汇总：${phStrs.join('；')}`);
    }
  }

  lines.push('');
  lines.push('【四、感官与品鉴反馈】');
  lines.push(`- 评分：${shot.star > 0 ? `${shot.star}/5 星` : '未打星'}`);
  if (shot.sensory && (shot.sensory.acidity + shot.sensory.sweetness + shot.sensory.body + shot.sensory.aftertaste + shot.sensory.bitterness > 0)) {
    lines.push(`- 五维：${sensoryStr(shot.sensory)}`);
  }
  if (shot.taste && shot.taste.length > 0) {
    lines.push(`- 风味：${shot.taste.join(' / ')}`);
  }
  if (shot.defects && shot.defects.length > 0) {
    lines.push(`- 缺陷：${shot.defects.join(' / ')}`);
  }
  if (shot.note) {
    lines.push(`- 备注：${shot.note}`);
  }

  // 附带同豆最近 2 杯历史（不含当前杯）便于观察调磨趋势
  const others: Shot[] = sameBeanShots.filter((x: Shot): boolean => x.id !== shot.id).slice(0, 2);
  if (others.length > 0) {
    lines.push('');
    lines.push('【五、同豆近期对比】');
    others.forEach((o: Shot, idx: number) => {
      lines.push(`- 历史#${idx + 1}（${iso(new Date(o.createdAt))}）：研磨 ${o.grind || '—'} · ${o.dose || '—'}→${o.yield || '—'}g · ${o.time || '—'}s · ${o.temp || '—'}℃ · ${o.star}星${o.taste.length > 0 ? ` · ${o.taste.join('/')}` : ''}`);
    });
  }

  lines.push('');
  lines.push('请按以下结构简明回复（文字部分控制在 350 字以内，末尾 JSON 不计入字数）：');
  lines.push('1. 萃取状态诊断（结合机内设定分段、有效出液时长、液流、阻力与养豆期判断，勿把柔压方案的目标限压误判为建压不足）；');
  lines.push('2. 下一杯最优先的单一调整项（明确数值方向，例如研磨粗/细、水温或液重，一次尽量只动一个核心变量）；');
  lines.push('3. 若仍不理想时的备选微调方案；');
  lines.push('4. 最后用 ```json 代码块附一版针对本豆与本杯曲线定制的 oliware-profile/1 方案（严禁照抄通用 9bar 模板；字段要求：format="oliware-profile/1"、name(简洁中文<=18字)、mode("pressure"或"flow")、temp_c(50..98)、target_weight_g(0..250)、preinf_sec(0..20)、steps(1~5段，每段含 target、seconds、ramp_sec、exit:"time"|"weight"|"pressure"|"flow"、可选 exit_val)）。');
  return lines.join('\n');
}

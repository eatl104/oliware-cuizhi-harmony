/**
 * 统一的咖啡豆表单草稿与豆卡视觉样式计算工具。
 * 用单份 BeanDraft 同时服务「新建」和「编辑」，彻底消除 bn* / be* 双套重复状态。
 */
import { ScanResult } from '../data/BeanScan';
import {
  Bean, BEAN_COLORS, BEAN_LIFE_STATUSES, COUNTRIES, DEFAULT_BASE, PROCESSES, RestRuleItem, ROASTS, Snapshot, STORAGE_MODES
} from './Model';
import { copySnapshot, daysSince, effectiveRestWindow, fmtN, normalizeBatches, num, restWindow, syncActiveBatchFromBean, todayIso, Usage, uuid } from './Logic';

export interface BeanDraft {
  /** 空串表示新建，非空表示正在编辑的豆子 ID */
  editId: string;
  name: string;
  brand: string;
  roast: string;
  date: string;
  packG: string;
  packPrice: string;
  packLeft: string;
  img: string;
  from: string;
  country: string;
  process: string;
  region: string;
  altitude: string;
  variety: string;
  soe: boolean;
  rating: number;
  flavor: string[];
  recipe: string;
  life: string;
  favorite: boolean;
  color: string;
  style: string;
  dose: string;
  yield: string;
  temp: string;
  grind: string;
  time: string;
  mode: string;
  defaultProfile: string;
  storageMode: string;
  storageExtra: string;
  restMin: string;
  restMax: string;
}

export interface ScanApplyOutcome {
  draft: BeanDraft;
  summary: string;
}

export function newBeanDraft(hasExistingBeans: boolean): BeanDraft {
  return {
    editId: '',
    name: '',
    brand: '',
    roast: '中烘',
    date: todayIso(),
    packG: '',
    packPrice: '',
    packLeft: '',
    img: '',
    from: hasExistingBeans ? 'copy' : 'default',
    country: '',
    process: '',
    region: '',
    altitude: '',
    variety: '',
    soe: false,
    rating: 0,
    flavor: [],
    recipe: '',
    life: '',
    favorite: false,
    color: '',
    style: '纯色',
    dose: DEFAULT_BASE.dose,
    yield: DEFAULT_BASE.yield,
    temp: DEFAULT_BASE.temp,
    grind: DEFAULT_BASE.grind,
    time: DEFAULT_BASE.time,
    mode: DEFAULT_BASE.mode,
    defaultProfile: '',
    storageMode: '常温',
    storageExtra: '',
    restMin: '',
    restMax: ''
  };
}

export function editBeanDraft(b: Bean): BeanDraft {
  return {
    editId: b.id,
    name: b.name,
    brand: b.brand || '',
    roast: b.roast || '中烘',
    date: b.roastDate || todayIso(),
    packG: b.packG || '',
    packPrice: b.packPrice || '',
    packLeft: b.packLeft || '',
    img: b.img || '',
    from: 'default',
    country: b.country || '',
    process: b.process || '',
    region: b.region || '',
    altitude: b.altitude || '',
    variety: b.variety || '',
    soe: b.soe === true,
    rating: b.rating || 0,
    flavor: Array.isArray(b.flavor) ? [...(b.flavor as string[])] : [],
    recipe: b.recipe || '',
    life: b.lifeStatus || '',
    favorite: b.favorite === true,
    color: b.cardColor || '',
    style: b.cardStyle || '纯色',
    dose: b.baseline.dose,
    yield: b.baseline.yield,
    temp: b.baseline.temp,
    grind: b.baseline.grind,
    time: b.baseline.time,
    mode: b.baseline.mode,
    defaultProfile: b.defaultProfile || '',
    storageMode: b.storageMode || '常温',
    storageExtra: b.storageExtraDays !== undefined ? `${b.storageExtraDays}` : '',
    restMin: b.restMinDays !== undefined ? `${b.restMinDays}` : '',
    restMax: b.restMaxDays !== undefined ? `${b.restMaxDays}` : ''
  };
}

export function cloneBeanDraft(d: BeanDraft): BeanDraft {
  return {
    editId: d.editId,
    name: d.name,
    brand: d.brand,
    roast: d.roast,
    date: d.date,
    packG: d.packG,
    packPrice: d.packPrice,
    packLeft: d.packLeft,
    img: d.img,
    from: d.from,
    country: d.country,
    process: d.process,
    region: d.region,
    altitude: d.altitude,
    variety: d.variety,
    soe: d.soe,
    rating: d.rating,
    flavor: [...d.flavor],
    recipe: d.recipe,
    life: d.life,
    favorite: d.favorite,
    color: d.color,
    style: d.style,
    dose: d.dose,
    yield: d.yield,
    temp: d.temp,
    grind: d.grind,
    time: d.time,
    mode: d.mode,
    defaultProfile: d.defaultProfile,
    storageMode: d.storageMode,
    storageExtra: d.storageExtra,
    restMin: d.restMin,
    restMax: d.restMax
  };
}

export function draftOptions(key: string, modes: string[]): string[] {
  if (key === 'roast') {
    return ROASTS;
  }
  if (key === 'country') {
    return COUNTRIES;
  }
  if (key === 'process') {
    return PROCESSES;
  }
  if (key === 'mode') {
    return modes;
  }
  if (key === 'from') {
    return ['用通用默认基线', '沿用当前豆的基线'];
  }
  if (key === 'life') {
    return ['不设', ...BEAN_LIFE_STATUSES];
  }
  if (key === 'storageMode') {
    return STORAGE_MODES;
  }
  return [];
}

export function draftGetField(d: BeanDraft, key: string): string {
  if (key === 'name') { return d.name; }
  if (key === 'brand') { return d.brand; }
  if (key === 'packG') { return d.packG; }
  if (key === 'packPrice') { return d.packPrice; }
  if (key === 'packLeft') { return d.packLeft; }
  if (key === 'roast') { return d.roast; }
  if (key === 'date') { return d.date; }
  if (key === 'country') { return d.country; }
  if (key === 'process') { return d.process; }
  if (key === 'region') { return d.region; }
  if (key === 'altitude') { return d.altitude; }
  if (key === 'variety') { return d.variety; }
  if (key === 'recipe') { return d.recipe; }
  if (key === 'life') { return d.life === '' ? '不设' : d.life; }
  if (key === 'dose') { return d.dose; }
  if (key === 'yield') { return d.yield; }
  if (key === 'temp') { return d.temp; }
  if (key === 'grind') { return d.grind; }
  if (key === 'time') { return d.time; }
  if (key === 'mode') { return d.mode; }
  if (key === 'defaultProfile') { return d.defaultProfile; }
  if (key === 'storageMode') { return d.storageMode || '常温'; }
  if (key === 'storageExtra') { return d.storageExtra; }
  if (key === 'restMin') { return d.restMin; }
  if (key === 'restMax') { return d.restMax; }
  if (key === 'from') { return d.from === 'copy' ? '沿用当前豆的基线' : '用通用默认基线'; }
  return '';
}

export function draftSetField(d0: BeanDraft, key: string, v: string): BeanDraft {
  const d: BeanDraft = cloneBeanDraft(d0);
  if (key === 'name') { d.name = v; }
  else if (key === 'brand') { d.brand = v; }
  else if (key === 'packG') { d.packG = v; }
  else if (key === 'packPrice') { d.packPrice = v; }
  else if (key === 'packLeft') { d.packLeft = v; }
  else if (key === 'roast') { d.roast = v; }
  else if (key === 'date') { d.date = v; }
  else if (key === 'country') { d.country = v; }
  else if (key === 'process') { d.process = v; }
  else if (key === 'region') { d.region = v; }
  else if (key === 'altitude') { d.altitude = v; }
  else if (key === 'variety') { d.variety = v; }
  else if (key === 'recipe') { d.recipe = v; }
  else if (key === 'life') { d.life = v === '不设' ? '' : v; }
  else if (key === 'dose') { d.dose = v; }
  else if (key === 'yield') { d.yield = v; }
  else if (key === 'temp') { d.temp = v; }
  else if (key === 'grind') { d.grind = v; }
  else if (key === 'time') { d.time = v; }
  else if (key === 'mode') { d.mode = v; }
  else if (key === 'defaultProfile') { d.defaultProfile = v; }
  else if (key === 'storageMode') {
    d.storageMode = v || '常温';
    if (d.storageMode === '常温') {
      d.storageExtra = '';
    }
  }
  else if (key === 'storageExtra') { d.storageExtra = v; }
  else if (key === 'restMin') { d.restMin = v; }
  else if (key === 'restMax') { d.restMax = v; }
  else if (key === 'from') { d.from = v.indexOf('沿用') === 0 ? 'copy' : 'default'; }
  return d;
}

function applyStorageAndRestFields(d: BeanDraft, target: Bean): void {
  const mode: string = d.storageMode === '冷藏' || d.storageMode === '冷冻' ? d.storageMode : '常温';
  target.storageMode = mode !== '常温' ? mode : undefined;
  if (mode !== '常温' && d.storageExtra.trim() !== '') {
    const n: number = Number(d.storageExtra);
    target.storageExtraDays = isFinite(n) && n >= 0 ? Math.min(365, Math.round(n)) : undefined;
  } else {
    target.storageExtraDays = undefined;
  }
  if (d.restMin.trim() !== '') {
    const n: number = Number(d.restMin);
    target.restMinDays = isFinite(n) && n >= 0 ? Math.min(60, Math.round(n)) : undefined;
  } else {
    target.restMinDays = undefined;
  }
  if (d.restMax.trim() !== '') {
    const n: number = Number(d.restMax);
    target.restMaxDays = isFinite(n) && n >= 0 ? Math.min(365, Math.round(n)) : undefined;
  } else {
    target.restMaxDays = undefined;
  }
  if (target.restMinDays !== undefined && target.restMaxDays !== undefined && target.restMaxDays < target.restMinDays) {
    target.restMaxDays = target.restMinDays;
  }
}

export function previewBeanFromDraft(
  d: BeanDraft,
  existingBean: Bean | undefined,
  currentBean: Bean | null
): Bean {
  const isEdit: boolean = d.editId !== '';
  const src: Snapshot = isEdit && existingBean !== undefined
    ? copySnapshot(existingBean.baseline)
    : (d.from === 'copy' && currentBean !== null ? copySnapshot(currentBean.baseline) : copySnapshot(DEFAULT_BASE));
  if (isEdit) {
    src.dose = d.dose.trim();
    src.yield = d.yield.trim();
    src.temp = d.temp.trim();
    src.grind = d.grind.trim();
    src.time = d.time.trim();
    src.mode = d.mode;
  }
  const preview: Bean = {
    id: isEdit ? d.editId : 'preview-new',
    name: d.name.trim() || '咖啡豆名称',
    roast: d.roast || '中烘',
    roastDate: d.date || todayIso(),
    baseline: src,
    note: existingBean !== undefined ? existingBean.note : '',
    packG: d.packG.trim(),
    packPrice: d.packPrice.trim(),
    packLeft: isEdit ? d.packLeft.trim() : '',
    packLeftAt: existingBean !== undefined ? existingBean.packLeftAt : '',
    img: d.img,
    updatedAt: 0,
    brand: d.brand.trim(),
    country: d.country,
    process: d.process,
    region: d.region.trim(),
    altitude: d.altitude.trim(),
    variety: d.variety.trim(),
    soe: d.soe,
    rating: d.rating,
    flavor: [...d.flavor],
    recipe: d.recipe.trim(),
    lifeStatus: d.life,
    favorite: d.favorite,
    cardColor: d.color,
    cardStyle: d.style,
    defaultProfile: d.defaultProfile.trim() !== '' ? d.defaultProfile.trim() : undefined
  };
  applyStorageAndRestFields(d, preview);
  return preview;
}

export function buildBeanFromDraft(
  d: BeanDraft,
  existingBean: Bean | undefined,
  currentBean: Bean | null
): Bean {
  const isEdit: boolean = d.editId !== '' && existingBean !== undefined;
  if (isEdit && existingBean !== undefined) {
    const base: Snapshot = copySnapshot(existingBean.baseline);
    base.dose = d.dose.trim();
    base.yield = d.yield.trim();
    base.temp = d.temp.trim();
    base.grind = d.grind.trim();
    base.time = d.time.trim();
    base.mode = d.mode;
    const packLeftChanged: boolean = (existingBean.packLeft || '') !== d.packLeft.trim();
    const updated: Bean = {
      id: existingBean.id,
      name: d.name.trim(),
      roast: d.roast,
      roastDate: d.date || todayIso(),
      baseline: base,
      note: existingBean.note,
      packG: d.packG.trim(),
      packPrice: d.packPrice.trim(),
      packLeft: d.packLeft.trim(),
      packLeftAt: packLeftChanged ? (d.packLeft.trim() !== '' ? new Date().toISOString() : '') : existingBean.packLeftAt,
      img: d.img,
      updatedAt: Date.now(),
      brand: d.brand.trim(),
      country: d.country,
      process: d.process,
      region: d.region.trim(),
      altitude: d.altitude.trim(),
      variety: d.variety.trim(),
      soe: d.soe,
      rating: d.rating,
      flavor: [...d.flavor],
      recipe: d.recipe.trim(),
      lifeStatus: d.life,
      favorite: d.favorite,
      cardColor: d.color,
      cardStyle: d.style,
      defaultProfile: d.defaultProfile.trim() !== '' ? d.defaultProfile.trim() : undefined,
      batches: normalizeBatches(existingBean.batches)
    };
    applyStorageAndRestFields(d, updated);
    syncActiveBatchFromBean(updated);
    return updated;
  }
  const src: Snapshot = d.from === 'copy' && currentBean !== null ? currentBean.baseline : DEFAULT_BASE;
  const created: Bean = {
    id: uuid(),
    name: d.name.trim(),
    roast: d.roast,
    roastDate: d.date || todayIso(),
    baseline: copySnapshot(src),
    note: '',
    packG: d.packG.trim(),
    packPrice: d.packPrice.trim(),
    packLeft: '',
    packLeftAt: '',
    img: d.img,
    updatedAt: Date.now(),
    brand: d.brand.trim(),
    country: d.country,
    process: d.process,
    region: d.region.trim(),
    altitude: d.altitude.trim(),
    variety: d.variety.trim(),
    soe: d.soe,
    rating: d.rating,
    flavor: [...d.flavor],
    recipe: d.recipe.trim(),
    lifeStatus: d.life,
    favorite: d.favorite,
    cardColor: d.color,
    cardStyle: d.style,
    defaultProfile: d.defaultProfile.trim() !== '' ? d.defaultProfile.trim() : undefined
  };
  applyStorageAndRestFields(d, created);
  return created;
}

export function applyScanToDraft(d0: BeanDraft, r: ScanResult): ScanApplyOutcome {
  let d: BeanDraft = cloneBeanDraft(d0);
  const hits: string[] = [];
  const fill = (key: string, v: string, label: string): void => {
    if (v === '') {
      return;
    }
    if (draftGetField(d, key).trim() === '') {
      d = draftSetField(d, key, v);
      hits.push(`${label} ${v}`);
    }
  };
  fill('name', r.name, '名称');
  fill('brand', r.brand, '烘焙商');
  fill('packG', r.packG, '入库');
  fill('country', r.country, '产地');
  fill('process', r.process, '处理法');
  fill('region', r.region, '产区');
  fill('altitude', r.altitude, '海拔');
  fill('variety', r.variety, '品种');
  fill('recipe', r.recipe, '建议意式');
  if (r.roast !== '' && (d.roast === '' || d.roast === '中烘')) {
    d.roast = r.roast;
    hits.push(`烘焙度 ${r.roast}`);
  }
  if (r.date !== '' && (d.date.trim() === '' || (d.editId === '' && d.date === todayIso()))) {
    d.date = r.date;
    hits.push(`烘焙日期 ${r.date}`);
  }
  if (r.flavors.length > 0) {
    let added: number = 0;
    const merged: string[] = [...d.flavor];
    r.flavors.forEach((w: string) => {
      if (merged.indexOf(w) < 0) {
        merged.push(w);
        added++;
      }
    });
    if (added > 0) {
      d.flavor = merged;
      hits.push(`风味 +${added}`);
    }
  }
  if (r.soe === 1) {
    d.soe = true;
    hits.push('单品 SOE');
  } else if (r.soe === 0) {
    d.soe = false;
  }
  const summary: string = hits.length === 0
    ? '读到了文字，但没有能自动填的字段；可以照原文手动补。'
    : `已填：${hits.join(' · ')}。不对的直接改。`;
  return { draft: d, summary: summary };
}

// ---- 豆卡共享视觉计算 ----

export function beanToneOf(b: Bean): string {
  if (b.cardColor !== undefined && b.cardColor !== '') {
    return b.cardColor;
  }
  let h: number = 0;
  for (let i = 0; i < b.id.length; i++) {
    h = (h * 31 + b.id.charCodeAt(i)) % 100000;
  }
  return BEAN_COLORS[h % BEAN_COLORS.length];
}

export function beanInkOf(b: Bean): string {
  const hex: string = beanToneOf(b).replace('#', '');
  const r: number = parseInt(hex.substring(0, 2), 16);
  const g: number = parseInt(hex.substring(2, 4), 16);
  const bl: number = parseInt(hex.substring(4, 6), 16);
  const lum: number = (0.2126 * r + 0.7152 * g + 0.0722 * bl) / 255;
  return lum > 0.58 ? '#231B12' : '#FFFFFF';
}

export function beanSubInkOf(b: Bean): string {
  return beanInkOf(b) === '#231B12' ? '#5A4630' : '#F1E9DD';
}

export function beanStatusTextOf(roast: string, roastDate: string): string {
  const d: number = daysSince(roastDate || todayIso());
  const w = restWindow(roast);
  if (d < w.min) {
    return '养豆中';
  }
  if (d > w.max) {
    return '偏老';
  }
  return '已养好';
}

export function beanStatusTextOfBean(b: Bean, rules?: Record<string, RestRuleItem>): string {
  const d: number = daysSince(b.roastDate || todayIso());
  const w = effectiveRestWindow(b, rules);
  if (d < w.min) {
    return '养豆中';
  }
  if (d > w.max) {
    return '偏老';
  }
  return '已养好';
}

export function beanBadgeTextOf(b: Bean, rules?: Record<string, RestRuleItem>): string {
  return b.lifeStatus !== undefined && b.lifeStatus !== '' ? b.lifeStatus : beanStatusTextOfBean(b, rules);
}

export function beanFlavorLineOf(b: Bean): string {
  if (b.flavor !== undefined && b.flavor.length > 0) {
    return b.flavor.join(' · ');
  }
  return '还没有风味词，编辑档案里可以补';
}

export function beanOriginLineOf(b: Bean): string {
  const parts: string[] = [];
  if (b.country) {
    parts.push(b.country);
  }
  if (b.region) {
    parts.push(b.region);
  }
  if (b.altitude) {
    parts.push(`${b.altitude} m`);
  }
  return parts.join(' · ');
}

export function beanProcessLineOf(b: Bean): string {
  const parts: string[] = [];
  if (b.process) {
    parts.push(b.process);
  }
  if (b.variety) {
    parts.push(b.variety);
  }
  return parts.join(' · ');
}

export function beanCardMetaOf(b: Bean): string {
  const parts: string[] = [beanOriginLineOf(b), beanProcessLineOf(b)];
  return parts.filter((x: string): boolean => x !== '').join(' · ');
}

export function beanDeckStockOf(b: Bean, u: Usage): string {
  if (u.pg <= 0) {
    return u.calib ? `剩 ${fmtN(u.left)}g` : '';
  }
  const cups: number = Math.floor(u.left / (num(b.baseline.dose) || 18));
  if (u.used <= 0) {
    return `整包 ${fmtN(u.pg)}g${cups > 0 ? ` · 约 ${cups} 杯` : ''}`;
  }
  return `已用 ${fmtN(u.used)}g · 剩 ${fmtN(u.left)}g${cups > 0 ? ` · 约 ${cups} 杯` : ''}`;
}

export function beanStockLineOf(b: Bean, u: Usage): string {
  const doseB: number = num(b.baseline.dose) || 18;
  if (u.pg > 0) {
    let s: string = `整包 ${fmtN(u.pg)}g`;
    if (u.pp > 0) {
      s += ` · ¥${b.packPrice} → ¥${(u.pp / u.pg * doseB).toFixed(1)}/杯`;
    }
    s += ` · 已用 ${fmtN(u.used)}g · 剩 ${fmtN(u.left)}g（约 ${Math.floor(u.left / doseB)} 杯）`;
    if (u.calib) {
      s += ' · 已按实测校准';
    }
    return s;
  }
  if (u.calib) {
    return `剩 ${fmtN(u.left)}g（约 ${Math.floor(u.left / doseB)} 杯）· 已按实测校准`;
  }
  return '未录整包克重 / 实际剩余，点「实际剩余」可校准用量';
}

export function beanLeftPctOf(u: Usage): number {
  if (u.pg <= 0) {
    return 0;
  }
  return Math.max(0, Math.min(100, Math.round(u.left / u.pg * 100)));
}

export function beanStockShortOf(u: Usage): string {
  if (u.pg <= 0) {
    return u.calib ? `剩 ${fmtN(u.left)}g` : '未录克重';
  }
  return `${fmtN(u.left)} / ${fmtN(u.pg)} g`;
}

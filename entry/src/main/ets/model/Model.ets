/**
 * 「萃志」原生版数据模型。
 * 字段名与网页版保持一致（dose 等一律是字符串），
 * 这样 NAS 上的 coffee.json 与旧版导出的 JSON 可以互相读懂。
 */
export const SCHEMA: string = 'coffee-log/1.3';
export const AUTHOR: string = 'disx';
export const APPNAME: string = '萃志';
export const MODE_VER: number = 4;

export interface Seg {
  p: string;
  flow: string;
  until: string;
  trig: string;
  sug: string;
  sugUnit: string;
}

export interface Sensory {
  acidity: number;
  sweetness: number;
  body: number;
  aftertaste: number;
  bitterness: number;
}

export interface Taster {
  who: string;
  text: string;
}

export interface Snapshot {
  dose: string;
  yield: string;
  temp: string;
  grind: string;
  time: string;
  mode: string;
  pressure: string;
  curve: string;
  pre: string;
  ramp: string;
  rpm: string;
  grindNote: string;
  segKind: string;
  opMode: string;
  segs: Seg[];
}

/** 同款咖啡豆的单次复购批次；最新一条为当前在喝批次，并镜像到 Bean 顶层字段保持向后兼容。 */
export interface BeanBatch {
  id: string;
  roastDate: string;
  packG: string;
  packPrice: string;
  packLeft: string;
  packLeftAt: string;
  openedAt: string;
  finishedAt?: string;
  note?: string;
}

export interface Bean {
  id: string;
  name: string;
  roast: string;
  roastDate: string;
  baseline: Snapshot;
  note: string;
  packG: string;
  packPrice: string;
  packLeft: string;
  packLeftAt: string;
  img: string;
  updatedAt: number;
  /** 以下为豆仓卡片用，旧档案没有也能正常显示 */
  brand?: string;
  country?: string;
  process?: string;
  region?: string;
  altitude?: string;
  variety?: string;
  soe?: boolean;
  rating?: number;
  flavor?: string[];
  /** 包装/烘焙商建议的意式参数，扫描时识别出来存这里，如「粉 18-19 g · 液 32-34 g · 24-28 s · 92-93.5 ℃」 */
  recipe?: string;
  /** 手动豆仓状态，与按日期计算的赏味期分开。 */
  lifeStatus?: string;
  favorite?: boolean;
  cardColor?: string;
  cardStyle?: string;
  /** 同款复购历史批次（可选；仅在登记复购后存在，旧档案无此字段）。 */
  batches?: BeanBatch[];
}

/** 豆仓卡片底色：低饱和、深色字都能看清。 */
export const BEAN_COLORS: string[] = [
  '#E9A93F', '#E995A8', '#B7C68B', '#D9A06A', '#9DB4CE', '#B8A3CE', '#C8C0B4', '#C9C178'
];

export const BEAN_COLOR_NAMES: string[] = [
  '琥珀', '莓粉', '抹茶', '焦糖', '雾蓝', '丁香', '燕麦', '橄榄'
];

export const CARD_STYLES: string[] = ['纯色', '条纹', '描边'];

export const BEAN_LIFE_STATUSES: string[] = ['想买', '正在喝', '已喝完'];
export const BEAN_LIFE_FILTERS: string[] = ['全部', '想买', '正在喝', '已喝完', '收藏'];

export const COUNTRIES: string[] = [
  '埃塞俄比亚', '哥伦比亚', '巴西', '巴拿马', '肯尼亚', '危地马拉', '哥斯达黎加',
  '洪都拉斯', '秘鲁', '印尼', '越南', '中国云南', '卢旺达', '坦桑尼亚', '其他'
];

export const PROCESSES: string[] = [
  '水洗', '日晒', '蜜处理', '厌氧日晒', '厌氧水洗', '二氧化碳浸渍', '湿刨', '酒桶处理', '其他'
];

export interface Machine {
  espresso: string;
  grinder: string;
}

/** 秤采集的流速点；ms 从第一滴出液开始计算。 */
export interface FlowSample {
  ms: number;
  flow: number;
}

/** 咖啡机过程曲线的一个时间点；压力 bar，流量 ml/s，液重 g，温度 °C，阶段 s，目标压力 bar（均可选，向后兼容旧记录）。 */
export interface ScreenSample {
  ms: number;
  pressure: number;
  flow: number;
  weight?: number;
  groupTemp?: number;
  boilerTemp?: number;
  steamTemp?: number;
  state?: number;
  /** 目标/拨杆压力（bar，来自机内 .bin 的 pdl_cdbar） */
  targetPressure?: number;
  /** 目标流速（ml/s，来自实时遥测） */
  targetFlow?: number;
}

/** 咖啡机萃取过程曲线（支持实时直采与历史兼容）。 */
export interface ScreenProfile {
  version: number;
  /** 屏幕显示的总萃取秒数。 */
  duration: number;
  /** 预浸秒数（可选）。 */
  preinfSec?: number;
  /** 目标水温 °C（可选，来自机内 .bin 头或萃取设定）。 */
  targetTemp?: number;
  /** 屏幕上的杯型或模式文字，例如「实时直采」。 */
  mode: string;
  /** 两条曲线是否各自有足够像素完成刻度还原。 */
  hasPressure: boolean;
  hasFlow: boolean;
  pressureMax: number;
  flowMax: number;
  /** 本杯最大液重 g（可选）。 */
  weightMax?: number;
  /** ok=曲线齐全；partial=部分数据。 */
  status: string;
  samples: ScreenSample[];
  extractedAt: string;
}

/** 对比用的最小参数集：可来自一杯记录，也可来自基线快照。 */
export interface CmpRow {
  mode: string;
  dose: string;
  grind: string;
  temp: string;
  yield: string;
  time: string;
  pressure: string;
  curve: string;
  opMode: string;
  segKind: string;
  segs: Seg[];
}

export interface Shot {
  id: string;
  createdAt: string;
  schema: string;
  beanId: string;
  presetId: string;
  dose: string;
  grind: string;
  temp: string;
  yield: string;
  time: string;
  mode: string;
  pressure: string;
  curve: string;
  pre: string;
  ramp: string;
  rpm: string;
  grindNote: string;
  misc: string;
  segs: Seg[];
  segKind: string;
  opMode: string;
  taste: string[];
  star: number;
  sensory: Sensory;
  defects: string[];
  note: string;
  tasters: Taster[];
  machine: Machine;
  beanAge: number;
  updatedAt: number;
  /** 可选；旧记录没有采集过流速曲线。 */
  flowSamples?: FlowSample[];
  /** 可选；咖啡机屏幕照片，压缩后的 JPEG data URI，随记录一起同步。 */
  photo?: string;
  /** 可选；从屏幕照片或实时/机内记录提取的萃取时间、压力与流量曲线。 */
  screenProfile?: ScreenProfile;
  /** 可选；关联的机内 /o1y/shots/ 文件名（如 "0014.bin"），用于批量补录自动去重。 */
  machineShotFile?: string;
  /** 可选；所属豆子复购批次 ID，用于单卡多批次独立计量与历史养豆天数保真。 */
  batchId?: string;
}

export interface MachineCombo {
  name: string;
  espresso: string;
  grinder: string;
}

export interface LogFilter {
  bean: string;
  star: number;
  mode: string;
  kw: string;
  time: string;
  from: string;
  to: string;
}

export interface Tombstone {
  id: string;
  kind: string; // 'bean' | 'shot'
  at: number;
}

export interface BeanUsageRow {
  id: string;
  name: string;
  g: number;
  n: number;
  pct: number;
  sub: string;
}

export interface StockSummary {
  packs: number;
  grams: number;
  cap: number;
  pct: number;
}

export interface TasteCount {
  word: string;
  count: number;
}

/** 落盘 / 同步的整份文档。 */
export interface AppDoc {
  app: string;
  author: string;
  schema: string;
  exportedAt: string;
  updatedAt: number;
  presetId: string;
  modes: string[];
  presetVer: number;
  machine: Machine;
  machineCombos: MachineCombo[];
  beans: Bean[];
  shots: Shot[];
  deleted: Tombstone[];
  nickname: string;
  tasterNames: string[];
  customTags: string[];
  cmpBase: string;
  theme: string;
  logFilter: LogFilter;
  /** 本地维护的方案中文名称映射表（原始英文名 -> 中文显示名） */
  profileAliases?: Record<string, string>;
}

export interface SensorDef {
  key: string;
  label: string;
}

export interface FlavorGroup {
  g: string;
  w: string[];
}

export interface Preset {
  name: string;
  machine: string;
  grinder: string;
  modes: string[];
  modeKind: Record<string, string>;
  opDefault: Record<string, string>;
  segMap: Record<string, Seg[]>;
  constP: string;
  grindHint: string;
}

export interface Theme {
  brand: string;
  brand2: string;
  onBrand: string;
  coffee: string;
  bg: string;
  screen: string;
  card: string;
  line: string;
  ink: string;
  muted: string;
  faint: string;
  ok: string;
  warn: string;
  danger: string;
  field: string;
  soft: string;
  chip: string;
  okbg: string;
  okline: string;
  warnbg: string;
  warnline: string;
}

export function seg(p: string, flow: string, until: string, trig: string): Seg {
  return { p: p, flow: flow, until: until, trig: trig, sug: '', sugUnit: 's' };
}

export const DEFAULT_BASE: Snapshot = {
  dose: '18.0', yield: '36', temp: '92', grind: '22', time: '28',
  mode: '恒压', pressure: '9', curve: '', pre: '时间:4s',
  ramp: '高', rpm: '', grindNote: '', segKind: 'pressure', opMode: '预设分段', segs: []
};

export const BASE_KEYS: string[] = ['dose', 'grind', 'temp', 'yield', 'time', 'mode', 'pressure'];
export const SNAP_KEYS: string[] = ['dose', 'grind', 'temp', 'yield', 'time', 'mode', 'pressure',
  'curve', 'pre', 'ramp', 'rpm', 'grindNote', 'segKind', 'opMode'];

export const SENS: SensorDef[] = [
  { key: 'acidity', label: '酸质' },
  { key: 'sweetness', label: '甜感' },
  { key: 'body', label: '醇厚度' },
  { key: 'aftertaste', label: '余韵' },
  { key: 'bitterness', label: '苦感' }
];

export const FLAVORS: FlavorGroup[] = [
  { g: '花香 Floral', w: ['茉莉', '玫瑰', '洋甘菊', '花香'] },
  { g: '果香·柑橘 Citrus', w: ['柑橘', '柠檬', '橙皮', '柚子'] },
  { g: '果香·莓果 Berry', w: ['莓果', '草莓', '蓝莓', '黑加仑'] },
  { g: '果香·核果 Stone fruit', w: ['核果', '桃', '杏', '樱桃'] },
  { g: '果香·其它 Fruit', w: ['苹果', '葡萄', '热带水果', '果汁感'] },
  { g: '坚果 / 可可 Nutty·Cocoa', w: ['坚果', '杏仁', '榛果', '花生', '巧克力', '可可'] },
  { g: '甜感 Sweet', w: ['焦糖', '蜂蜜', '红糖', '太妃糖', '焦糖布丁'] },
  { g: '烘焙 Roasted', w: ['烤面包', '谷物', '烟熏', '麦芽'] },
  { g: '香料 Spices', w: ['香料', '肉桂', '丁香', '胡椒'] },
  { g: '发酵 / 茶感 Fermented·Tea', w: ['发酵/酒香', '酒香', '红茶', '酸香'] }
];

export const COMMON_TASTE: string[] = ['花香', '柑橘', '莓果', '核果', '坚果', '巧克力',
  '焦糖', '红茶', '葡萄干', '发酵/酒香', '烤面包', '蜂蜜', '苹果'];

export const DEFECTS: string[] = ['涩感', '焦苦', '发酵味', '尖酸', '水感', '杂味'];
export const ROASTS: string[] = ['浅烘', '中浅烘', '中烘', '中深烘', '深烘'];
export const CURVES: string[] = ['经典浓缩', 'E61曲线', '柔和低酸', '醇厚'];
export const RAMPS: string[] = ['低', '中', '高'];
export const TRIGS: string[] = ['到液量', '到时间', '手动切换'];
export const OP_MODES: string[] = ['预设分段', '手动实时'];

export interface PresetTable {
  kd360x: Preset;
  generic: Preset;
}

export const PRESETS: PresetTable = {
  kd360x: {
    name: 'KD-360X + DF64V3',
    machine: 'KD-360X · 1.2.9',
    grinder: 'DF64V3 · 红钛平刀',
    modes: ['恒压', '恒流', '变压', '变流', '机器内置曲线'],
    modeKind: {
      '恒压': 'const', '恒流': 'constFlow', '变压': 'pressure',
      '变流': 'flow', '机器内置曲线': 'presetCurve'
    },
    opDefault: { '变压': '预设分段', '变流': '预设分段' },
    segMap: {
      '恒压': [seg('9', '', '36 ml', '到液量')],
      '恒流': [seg('', '2', '36 ml', '到液量')],
      '变压': [seg('3', '', '5 s', '到时间'), seg('9', '', '36 ml', '到液量')],
      '变流': [seg('', '5', '30 ml', '手动切换'), seg('', '3', '80 ml', '到液量')],
      '机器内置曲线': [seg('', '', '按机器曲线', '到液量')]
    },
    constP: '9',
    grindHint: '研磨度以本机零点为准；换机器后旧记录的研磨度要带备注才可比。'
  },
  generic: {
    name: '通用机型（任意意式机）',
    machine: '（自填机型，如：E61 单锅炉）',
    grinder: '（自填磨豆机）',
    modes: ['恒压', '恒流', '变压', '变流', '机器内置曲线'],
    modeKind: {
      '恒压': 'const', '恒流': 'constFlow', '变压': 'pressure',
      '变流': 'flow', '机器内置曲线': 'presetCurve'
    },
    opDefault: { '变压': '预设分段', '变流': '预设分段' },
    segMap: {
      '恒压': [seg('9', '', '36 ml', '到液量')],
      '恒流': [seg('', '2', '36 ml', '到液量')],
      '变压': [seg('6', '', '12 ml', '到液量'), seg('9', '', '36 ml', '到液量')],
      '变流': [seg('', '3', '36 ml', '到液量')],
      '机器内置曲线': [seg('', '', '按机器曲线', '到液量')]
    },
    constP: '9',
    grindHint: '研磨度因机而异，务必在「研磨度备注」里记零点/刀盘，否则脱离机型就没有可比性。'
  }
};

export const THEME_NAMES: string[] = ['obsidian', 'classic', 'dark', 'warm', 'graphite', 'rose', 'amber'];
export const THEME_LABELS: string[] = ['曜石金', '经典蓝', '深墨', '暖白', '石墨', '粉系', '橙系'];

export interface ThemeTable {
  obsidian: Theme;
  classic: Theme;
  dark: Theme;
  warm: Theme;
  graphite: Theme;
  rose: Theme;
  amber: Theme;
}

export const THEMES: ThemeTable = {
  obsidian: {
    brand: '#dbbb7d', brand2: '#e3c68d', onBrand: '#171309', coffee: '#86d7f5', bg: '#000000', screen: '#0c0c0b',
    card: '#141413', line: '#272726', ink: '#f0ede6', muted: '#999995', faint: '#6d6c68',
    ok: '#8ad6bb', warn: '#ee9b7b', danger: '#f87171', field: '#121211', soft: '#1c1c1b',
    chip: '#191918', okbg: '#102218', okline: '#235737', warnbg: '#29160d', warnline: '#7c3a1a'
  },
  classic: {
    brand: '#1f3a5f', brand2: '#2c5282', onBrand: '#ffffff', coffee: '#8a5a3b', bg: '#eef1f5', screen: '#f7f8fa',
    card: '#ffffff', line: '#dfe4ea', ink: '#1b2733', muted: '#66707d', faint: '#929ba6',
    ok: '#2f7d5b', warn: '#b0631a', danger: '#b4453f', field: '#f4f6f8', soft: '#f7f9fb',
    chip: '#f0f2f5', okbg: '#eef7f1', okline: '#cfe6d8', warnbg: '#fff6ea', warnline: '#f0dcbf'
  },
  dark: {
    brand: '#5c8fc4', brand2: '#6fa0d4', onBrand: '#ffffff', coffee: '#d3a077', bg: '#141a21', screen: '#1b232c',
    card: '#232d38', line: '#34404e', ink: '#e6ebf0', muted: '#aab5c1', faint: '#7d8a97',
    ok: '#5cbf8f', warn: '#d9a24a', danger: '#d97b74', field: '#2b3642', soft: '#242f3b',
    chip: '#2b3642', okbg: '#213a30', okline: '#33584a', warnbg: '#3d3120', warnline: '#5c4826'
  },
  warm: {
    brand: '#6d5a45', brand2: '#8a7358', onBrand: '#ffffff', coffee: '#a07450', bg: '#f5f1ea', screen: '#faf7f1',
    card: '#fffdf9', line: '#e7dfd2', ink: '#3a332a', muted: '#7d7466', faint: '#a9a091',
    ok: '#5c8a6a', warn: '#b8823a', danger: '#b45a52', field: '#f2ede4', soft: '#faf6ef',
    chip: '#f0ebe1', okbg: '#eef4ea', okline: '#d3e2cd', warnbg: '#faf0dd', warnline: '#ecd5a8'
  },
  graphite: {
    brand: '#37474f', brand2: '#4a5c66', onBrand: '#ffffff', coffee: '#7d8a6f', bg: '#e8ebed', screen: '#f2f4f5',
    card: '#ffffff', line: '#d5dadd', ink: '#263238', muted: '#60707a', faint: '#9aa5ac',
    ok: '#4e8065', warn: '#9d7533', danger: '#a94f49', field: '#eef1f2', soft: '#f5f7f8',
    chip: '#ebedef', okbg: '#ecf3ef', okline: '#c9dbd0', warnbg: '#f8f1e4', warnline: '#e5d3b2'
  },
  rose: {
    brand: '#9c4a63', brand2: '#b45c76', onBrand: '#ffffff', coffee: '#a8616f', bg: '#f7eef1', screen: '#fcf6f8',
    card: '#ffffff', line: '#edd9e0', ink: '#3d2b31', muted: '#8a7078', faint: '#b49aa2',
    ok: '#5a9c78', warn: '#b8823a', danger: '#b4455f', field: '#f9f0f3', soft: '#fdf8fa',
    chip: '#f7ecf0', okbg: '#eef6f0', okline: '#cfe4d5', warnbg: '#fbf1e2', warnline: '#ecd6b4'
  },
  amber: {
    brand: '#a85a1e', brand2: '#c06f28', onBrand: '#ffffff', coffee: '#a86a35', bg: '#faf1e8', screen: '#fdf8f2',
    card: '#ffffff', line: '#efdfcb', ink: '#3a2e22', muted: '#85725e', faint: '#b1a08c',
    ok: '#5c8a5e', warn: '#b0631a', danger: '#a94b3f', field: '#f8f1e8', soft: '#fdf8f2',
    chip: '#f6ecdf', okbg: '#eef5ec', okline: '#cfdfc9', warnbg: '#fbf0df', warnline: '#ecd1a8'
  }
};

export function themeOf(name: string): Theme {
  if (name === 'classic') {
    return THEMES.classic;
  }
  if (name === 'dark') {
    return THEMES.dark;
  }
  if (name === 'warm') {
    return THEMES.warm;
  }
  if (name === 'graphite') {
    return THEMES.graphite;
  }
  if (name === 'rose') {
    return THEMES.rose;
  }
  if (name === 'amber') {
    return THEMES.amber;
  }
  return THEMES.obsidian;
}

export function sensorOf(s: Sensory | null, key: string): number {
  if (s === null) {
    return 0;
  }
  if (key === 'acidity') {
    return s.acidity;
  }
  if (key === 'sweetness') {
    return s.sweetness;
  }
  if (key === 'body') {
    return s.body;
  }
  if (key === 'aftertaste') {
    return s.aftertaste;
  }
  return s.bitterness;
}

export function zeroSensory(): Sensory {
  return { acidity: 0, sweetness: 0, body: 0, aftertaste: 0, bitterness: 0 };
}

export function defaultFilter(): LogFilter {
  return { bean: 'all', star: 0, mode: 'all', kw: '', time: 'all', from: '', to: '' };
}

export function newDoc(): AppDoc {
  const p: Preset = PRESETS.kd360x;
  return {
    app: APPNAME, author: AUTHOR, schema: SCHEMA,
    exportedAt: new Date().toISOString(), updatedAt: Date.now(),
    presetId: 'kd360x', modes: p.modes.slice(), presetVer: MODE_VER,
    machine: { espresso: p.machine, grinder: p.grinder },
    machineCombos: [], beans: [], shots: [], deleted: [],
    nickname: '', tasterNames: [], customTags: [],
    cmpBase: 'prev', theme: 'obsidian', logFilter: defaultFilter(), profileAliases: {}
  };
}

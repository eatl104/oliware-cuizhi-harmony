/**
 * 「豆迹」原生版数据模型。
 * 字段名与网页版保持一致（dose 等一律是字符串），
 * 这样 NAS 上的 coffee.json 与旧版导出的 JSON 可以互相读懂。
 */
export const SCHEMA: string = 'coffee-log/1.3';
export const AUTHOR: string = 'disx';
export const APPNAME: string = '豆迹';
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
  /** 默认关联的咖啡机萃取方案名（原始机内名），选豆时自动带入并尝试切机 */
  defaultProfile?: string;
  /** 保存方式：常温 | 冷藏 | 冷冻（影响赏味期延长天数） */
  storageMode?: string;
  /** 保存方式自定义延长天数（可选，未填时常温0 / 冷藏+14 / 冷冻+90） */
  storageExtraDays?: number;
  /** 单支豆自定义养豆起始天数（覆盖烘焙商/烘焙度规则） */
  restMinDays?: number;
  /** 单支豆自定义最佳赏味截止天数（覆盖烘焙商/烘焙度规则） */
  restMaxDays?: number;
  /** 同款复购历史批次（可选；仅在登记复购后存在，旧档案无此字段）。 */
  batches?: BeanBatch[];
}

export interface RestRuleItem {
  min: number;
  max: number;
}

export const STORAGE_MODES: string[] = ['常温', '冷藏', '冷冻'];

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

/** 咖啡机方案的单个分段步骤（来自 GET /api/profiles 的 c: [[tgt_x10, dur_s, ramp_s, cond, cval], ...]）。 */
export interface OliwareProfileStep {
  /** 目标压力（bar）或目标流速（ml/s），已从 tgt_x10 / 10 还原 */
  target: number;
  /** 持续秒数 */
  durSec: number;
  /** 缓升秒数 */
  rampSec: number;
  /** 退出条件：0=按时间，1=按重量(g)，2=按压力(×10 bar)，3=按流量(×10 ml/s) */
  cond?: number;
  /** 退出条件阈值原始值 */
  cval?: number;
}

/** 咖啡机内萃取方案定义（来自 GET /api/profiles）。 */
export interface OliwareProfileItem {
  idx: number;
  name: string;
  active: boolean;
  /** 控制模式：0=压力（bar），1=流量（ml/s） */
  mode: number;
  /** 目标冲煮水温 °C（0 表示未设） */
  targetTemp: number;
  /** 目标液重 g（0 表示未设） */
  targetWeight: number;
  /** 预浸泡秒数（0 表示关闭） */
  preinfSec: number;
  /** 分段步骤列表 */
  steps: OliwareProfileStep[];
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

/** 统一暖白编辑风（参考 Oliware 原型：暖雪花石膏浅底 + 香槟金主色 + 冰蓝流速强调）。 */
export const APP_THEME: Theme = {
  brand: '#B6873C',
  brand2: '#C89B4F',
  onBrand: '#FFFFFF',
  coffee: '#2684AB',
  bg: '#F4F1EA',
  screen: '#FBF9F5',
  card: '#FFFFFF',
  line: '#E6E0D5',
  ink: '#1F1C18',
  muted: '#6E685F',
  faint: '#9C958B',
  ok: '#2D7F62',
  warn: '#C26B35',
  danger: '#C04842',
  field: '#F3EFE7',
  soft: '#F6EFE2',
  chip: '#EFECE5',
  okbg: '#EBF6F1',
  okline: '#C2E3D4',
  warnbg: '#FDF2EA',
  warnline: '#F0D1BA'
};

export function themeOf(_name?: string): Theme {
  return APP_THEME;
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

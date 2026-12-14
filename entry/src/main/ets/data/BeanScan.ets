/**
 * 扫描包装图上的文字后，把能认出来的豆子信息整理成表单能直接用的一组字段。
 * 只做保守推断：认不出就留空，不猜。
 */

export interface ScanResult {
  name: string;
  brand: string;
  packG: string;
  roast: string;
  date: string;
  country: string;
  region: string;
  altitude: string;
  variety: string;
  process: string;
  /** 1 = 单品 / SOE，0 = 拼配，-1 = 没看出来 */
  soe: number;
  flavors: string[];
  /** 包装上的建议意式参数（一行文字），认不出就是空 */
  recipe: string;
}

function toHalfWidth(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const ch = s.charAt(i);
    const code = s.charCodeAt(i);
    if (code >= 0xFF01 && code <= 0xFF5E) {
      out += String.fromCharCode(code - 0xFEE0);
    } else if (code === 0x3000 || ch === '丨' || ch === '｜' || ch === '•' || ch === '・') {
      out += ' ';
    } else {
      out += ch;
    }
  }
  return out;
}

/** 关键词匹配用：去空格、去分隔符、转小写。 */
function compactOf(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const ch = s.charAt(i);
    if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '·' ||
      ch === '-' || ch === '_' || ch === '/' || ch === '\\' || ch === '|' ||
      ch === ':' || ch === '、' || ch === '，' || ch === ',' || ch === '。' || ch === '.') {
      continue;
    }
    out += ch.toLowerCase();
  }
  return out;
}

function stripBullet(s: string): string {
  let t = s.trim();
  while (t.length > 0) {
    const c = t.charAt(0);
    if (c === '•' || c === '·' || c === '・' || c === '-' || c === '*' || c === '【' ||
      c === '[' || c === ' ' || c === '|' || c === '丨') {
      t = t.substring(1);
    } else {
      break;
    }
  }
  return t.trim();
}

/** 名称：带「拼配 / 单品 / 咖啡豆 / 浓缩」的那一行，排除通用词和说明行。 */
function findName(lines: string[]): string {
  const deny = /净含量|净重|重量|产地|处理法|烘焙度|烘焙日期|风味|价格|元|折|立减|赠|系列|海拔|品种/;
  let weak = '';
  for (let i = 0; i < lines.length; i++) {
    const line = stripBullet(lines[i]);
    if (line.length < 2 || line.length > 28) {
      continue;
    }
    if (deny.test(line)) {
      continue;
    }
    if (!/拼配|单品|咖啡豆|意式浓缩|espresso|blend|soe/i.test(line)) {
      continue;
    }
    const squash = line.replace(/\s/g, '');
    if (squash === '意式咖啡豆' || squash === '咖啡豆' || squash === '意式拼配' ||
      squash === '拼配' || squash === '意式浓缩' || squash === '浓缩咖啡豆' ||
      squash === '意式浓缩咖啡豆') {
      continue;
    }
    // 去掉品类词之后总得剩点真正像名字的内容，否则「SOE 单品」这类标签行不算名称
    const core = squash.replace(/意式|拼配|单品|咖啡豆|浓缩|soe|espresso|blend|singleorigin/gi, '');
    let coreLen = 0;
    for (let k = 0; k < core.length; k++) {
      if (/[A-Za-z一-龥0-9]/.test(core.charAt(k))) {
        coreLen++;
      }
    }
    if (coreLen < 2) {
      continue;
    }
    if (/拼配|单品|espresso|blend|soe/i.test(line)) {
      return line;
    }
    if (weak === '') {
      weak = line;
    }
  }
  return weak;
}

const BRAND_STOP: string[] = ['SPECIALTY', 'COFFEE', 'ESPRESSO', 'ELEGANT', 'SMOOTH', 'TRADE',
  'MARK', 'ITALIAN', 'CLASSIC', 'NEW', 'DIVA', 'SOE', 'LOW', 'HIGH', 'NET', 'WT', 'WEIGHT',
  'THE', 'SINCE', 'ROAST', 'ROASTED', 'ORIGIN', 'BEAN', 'BEANS', 'BLEND', 'SINGLE'];

function editDistance(a: string, b: string): number {
  const n = a.length;
  const m = b.length;
  if (n === 0) {
    return m;
  }
  if (m === 0) {
    return n;
  }
  const prev: number[] = [];
  for (let j = 0; j <= m; j++) {
    prev.push(j);
  }
  for (let i = 1; i <= n; i++) {
    let last = prev[0];
    prev[0] = i;
    for (let j = 1; j <= m; j++) {
      const old = prev[j];
      const cost = a.charAt(i - 1) === b.charAt(j - 1) ? 0 : 1;
      let v = prev[j] + 1;
      if (prev[j - 1] + 1 < v) {
        v = prev[j - 1] + 1;
      }
      if (last + cost < v) {
        v = last + cost;
      }
      prev[j] = v;
      last = old;
    }
  }
  return prev[m];
}

/** 和英文版面上的常用装饰词只差一两个字母，基本是 OCR 认花了，不当品牌。 */
function nearStop(word: string): boolean {
  const limit = word.length >= 6 ? 2 : 1;
  for (let i = 0; i < BRAND_STOP.length; i++) {
    const s = BRAND_STOP[i];
    if (Math.abs(s.length - word.length) > limit) {
      continue;
    }
    if (editDistance(s, word) <= limit) {
      return true;
    }
  }
  return false;
}

/** 品牌：全大写拉丁行（如 INCANTO），优先单词型，避开英文版面上的装饰字。 */
function findBrand(lines: string[]): string {
  let multi = '';
  const limit = Math.min(lines.length, 8);
  for (let i = 0; i < limit; i++) {
    const raw = lines[i].trim();
    if (/[一-龥]/.test(raw) || raw.length < 3 || raw.length > 24) {
      continue;
    }
    let line = raw.replace(/[®™©]/g, '').trim();
    while (line.length > 0 && /[^A-Za-z0-9.&'\- ]/.test(line.charAt(0))) {
      line = line.substring(1);
    }
    while (line.length > 0 && /[^A-Za-z0-9.&'\- ]/.test(line.charAt(line.length - 1))) {
      line = line.substring(0, line.length - 1);
    }
    if (!/^[A-Z0-9][A-Z0-9 .&'\-]*$/.test(line)) {
      continue;
    }
    if (line.length < 3 || line.length > 20) {
      continue;
    }
    if (!/[A-Z]{3}/.test(line)) {
      continue;
    }
    const key = line.replace(/[^A-Z0-9]/g, '');
    if (BRAND_STOP.indexOf(key) >= 0 || nearStop(key)) {
      continue;
    }
    if (line.indexOf(' ') < 0) {
      return line.trim();
    }
    if (multi === '') {
      multi = line.trim();
    }
  }
  return multi;
}

/** 净含量：取第一个 50–3000 g 的数字；kg 先换算。 */
function findPackG(raw: string): string {
  const kg = raw.match(/(\d+(?:\.\d+)?)\s*(?:kg|KG|千克|公斤)/);
  if (kg !== null) {
    const v = parseFloat(kg[1]) * 1000;
    if (v >= 100 && v <= 5000) {
      return String(Math.round(v));
    }
  }
  const re = /(\d{2,4})\s*(?:g|G|克)(?![A-Za-z])/g;
  let m = re.exec(raw);
  while (m !== null) {
    const v = parseInt(m[1], 10);
    if (v >= 50 && v <= 3000) {
      return String(v);
    }
    m = re.exec(raw);
  }
  return '';
}

function findRoast(compact: string): string {
  if (/中浅烘|中浅焙|中浅|mediumlight/.test(compact)) {
    return '中浅烘';
  }
  if (/中深烘|中深焙|中深|mediumdark/.test(compact)) {
    return '中深烘';
  }
  if (/极浅|浅烘|浅焙|lightroast/.test(compact)) {
    return '浅烘';
  }
  if (/深烘|深焙|深度烘焙|darkroast/.test(compact)) {
    return '深烘';
  }
  if (/中度烘焙|中烘|中焙|mediumroast|medium/.test(compact)) {
    return '中烘';
  }
  return '';
}

/** [规范名, 别名...] */
const COUNTRY_ALIASES: string[][] = [
  ['埃塞俄比亚', '埃塞俄比亚', '衣索比亚', 'ethiopia', '耶加雪菲', '西达摩', '古吉', 'guji',
    'yirgacheffe', 'sidamo', '花魁'],
  ['哥伦比亚', '哥伦比亚', 'colombia', '慧兰', '惠兰', 'huila', '考卡', 'cauca', '娜玲珑', 'narino'],
  ['巴西', '巴西', 'brazil', '喜拉多', 'cerrado', '摩吉安娜', 'moguiana'],
  ['巴拿马', '巴拿马', 'panama', '波奎特', 'boquete'],
  ['肯尼亚', '肯尼亚', 'kenya', '涅里', 'nyeri', '基安布', 'kiambu'],
  ['危地马拉', '危地马拉', 'guatemala', '安提瓜', 'antigua', '薇薇特南果', 'huehuetenango'],
  ['哥斯达黎加', '哥斯达黎加', 'costarica', '塔拉珠', 'tarrazu'],
  ['洪都拉斯', '洪都拉斯', 'honduras', '圣塔芭芭拉', 'santabarbara'],
  ['秘鲁', '秘鲁', 'peru', '卡哈马卡', 'cajamarca'],
  ['印尼', '印尼', '印度尼西亚', 'indonesia', '苏门答腊', 'sumatra', '曼特宁', 'mandheling',
    '爪哇', 'java', '苏拉威西', 'sulawesi'],
  ['越南', '越南', 'vietnam'],
  ['中国云南', '云南', 'yunnan', '普洱', '保山'],
  ['卢旺达', '卢旺达', 'rwanda'],
  ['坦桑尼亚', '坦桑尼亚', 'tanzania', '乞力马扎罗', 'kilimanjaro']
];

const REGION_ALIASES: string[][] = [
  ['耶加雪菲', '耶加雪菲', 'yirgacheffe'],
  ['西达摩', '西达摩', 'sidamo'],
  ['古吉', '古吉', 'guji'],
  ['慧兰', '慧兰', '惠兰', 'huila'],
  ['考卡', '考卡', 'cauca'],
  ['安提瓜', '安提瓜', 'antigua'],
  ['薇薇特南果', '薇薇特南果', 'huehuetenango'],
  ['塔拉珠', '塔拉珠', 'tarrazu'],
  ['曼特宁', '曼特宁', 'mandheling'],
  ['苏门答腊', '苏门答腊', 'sumatra'],
  ['波奎特', '波奎特', 'boquete'],
  ['喜拉多', '喜拉多', 'cerrado']
];

const PROCESS_ALIASES: string[][] = [
  ['二氧化碳浸渍', '二氧化碳浸渍', '二氧化碳', 'carbonic'],
  ['厌氧日晒', '厌氧日晒', 'anaerobicnatural'],
  ['厌氧水洗', '厌氧水洗', 'anaerobicwashed'],
  ['酒桶处理', '酒桶处理', '酒桶', 'barrel'],
  ['湿刨', '湿刨', 'wethulled', 'wet-hulled'],
  ['蜜处理', '蜜处理', 'honeyprocess', 'honey'],
  ['水洗', '水洗', 'washed'],
  ['日晒', '日晒', 'natural']
];

const VARIETY_ALIASES: string[][] = [
  ['瑰夏', '瑰夏', 'gesha', 'geisha'],
  ['卡杜拉', '卡杜拉', 'caturra'],
  ['波旁', '波旁', 'bourbon'],
  ['铁皮卡', '铁皮卡', 'typica'],
  ['帕卡马拉', '帕卡马拉', 'pacamara'],
  ['SL28', 'sl28'],
  ['SL34', 'sl34'],
  ['卡蒂姆', '卡蒂姆', 'catimor'],
  ['卡图艾', '卡图艾', 'catuai']
];

/** 返回按出现位置排序的匹配项，首个调用方自己决定怎么用。 */
function matchAliases(compact: string, table: string[][]): string[] {
  const hits: string[] = [];
  const pos: number[] = [];
  for (let i = 0; i < table.length; i++) {
    let best = -1;
    for (let j = 1; j < table[i].length; j++) {
      const idx = compact.indexOf(table[i][j]);
      if (idx >= 0 && (best < 0 || idx < best)) {
        best = idx;
      }
    }
    if (best >= 0) {
      hits.push(table[i][0]);
      pos.push(best);
    }
  }
  for (let i = 0; i < hits.length; i++) {
    for (let j = i + 1; j < hits.length; j++) {
      if (pos[j] < pos[i]) {
        const t = hits[i];
        hits[i] = hits[j];
        hits[j] = t;
        const p = pos[i];
        pos[i] = pos[j];
        pos[j] = p;
      }
    }
  }
  return hits;
}

/** 风味词表：别名 -> 表单里的风味 chip。 */
const FLAVOR_ALIASES: string[][] = [
  ['花香', '花香', '茉莉', '玫瑰', '洋甘菊', '橙花', 'floral', 'jasmine'],
  ['柑橘', '柑橘', '橙皮', '橙子', '柠檬', '柚子', '西柚', 'citrus', 'orange', 'lemon'],
  ['莓果', '莓果', '草莓', '蓝莓', '黑加仑', '覆盆子', '蔓越莓', 'berry', 'berries', 'strawberry'],
  ['核果', '核果', '桃子', '杏', '樱桃', '李子', 'stonefruit', 'peach', 'apricot', 'cherry'],
  ['坚果', '坚果', '杏仁', '榛果', '花生', '核桃', 'nutty', 'almond', 'hazelnut'],
  ['巧克力', '巧克力', '可可', 'chocolate', 'cocoa'],
  ['焦糖', '焦糖', '太妃', 'caramel', 'toffee'],
  ['红茶', '红茶', '茶感', '乌龙', '伯爵', 'blacktea'],
  ['发酵/酒香', '酒香', '发酵', '朗姆', '威士忌', 'rum', 'winey', 'fermented'],
  ['烤面包', '烤面包', '谷物', '麦芽', 'toast', 'grain'],
  ['蜂蜜', '蜂蜜', 'honey'],
  ['苹果', '苹果', 'apple'],
  ['葡萄干', '葡萄干', '果干', '无花果', '红枣', 'raisin', 'driedfruit']
];

function findFlavors(compact: string): string[] {
  const hits: string[] = [];
  const pos: number[] = [];
  for (let i = 0; i < FLAVOR_ALIASES.length; i++) {
    let best = -1;
    for (let j = 1; j < FLAVOR_ALIASES[i].length; j++) {
      const idx = compact.indexOf(FLAVOR_ALIASES[i][j]);
      if (idx >= 0 && (best < 0 || idx < best)) {
        best = idx;
      }
    }
    if (best >= 0) {
      hits.push(FLAVOR_ALIASES[i][0]);
      pos.push(best);
    }
  }
  for (let i = 0; i < hits.length; i++) {
    for (let j = i + 1; j < hits.length; j++) {
      if (pos[j] < pos[i]) {
        const t = hits[i];
        hits[i] = hits[j];
        hits[j] = t;
        const p = pos[i];
        pos[i] = pos[j];
        pos[j] = p;
      }
    }
  }
  return hits.length > 8 ? hits.slice(0, 8) : hits;
}

/** 海拔：优先「海拔 1800」或「1600-1800m」。 */
function findAltitude(raw: string, compact: string): string {
  const range = raw.match(/(\d{3,4})\s*(?:-|—|–|~|至)\s*(\d{3,4})\s*(?:m|M|米)(?![A-Za-z])/);
  if (range !== null) {
    const a = parseInt(range[1], 10);
    const b = parseInt(range[2], 10);
    if (a >= 500 && a <= 3000 && b >= 500 && b <= 3000) {
      return `${a}-${b}`;
    }
  }
  const idx = compact.indexOf('海拔');
  if (idx >= 0) {
    const tail = compact.substring(idx, Math.min(compact.length, idx + 24));
    const m = tail.match(/(\d{3,4})/);
    if (m !== null) {
      const v = parseInt(m[1], 10);
      if (v >= 500 && v <= 3000) {
        return String(v);
      }
    }
  }
  return '';
}

/** 烘焙/生产日期，只认真正带年份的写法。 */
function findDate(lines: string[]): string {
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!/烘焙|生产|日期|roast|roasted/i.test(line)) {
      continue;
    }
    const m = line.match(/(20\d{2})\s*[.\-\/年]\s*(\d{1,2})\s*[.\-\/月]\s*(\d{1,2})/);
    if (m !== null) {
      const y = parseInt(m[1], 10);
      const mo = parseInt(m[2], 10);
      const d = parseInt(m[3], 10);
      if (y >= 2015 && y <= 2035 && mo >= 1 && mo <= 12 && d >= 1 && d <= 31) {
        return `${m[1]}-${mo < 10 ? '0' : ''}${mo}-${d < 10 ? '0' : ''}${d}`;
      }
    }
  }
  return '';
}

/** 建议参数里的一项数值，带单位；unit 只有 g / s / temp 三种。 */
interface RecipeTok {
  text: string;
  unit: string;
}

/** 建议参数解析结果，空串表示没认出来。 */
interface RecipeFields {
  dose: string;
  yieldG: string;
  time: string;
  temp: string;
}

const RECIPE_LABEL_RE: RegExp = /粉量|粉重|液重|液量|出液量|出液|咖啡液|时间|时长|水温|温度/g;
const RECIPE_TOK_RE: RegExp = /(\d{1,3}(?:\.\d)?)(?:\s*[-~—–至到]\s*(\d{1,3}(?:\.\d)?))?\s*(g|s|秒|℃|°c|°|度)/gi;

function emptyRecipe(): RecipeFields {
  return { dose: '', yieldG: '', time: '', temp: '' };
}

function keyOfLabel(w: string): string {
  if (w === '粉量' || w === '粉重') {
    return 'dose';
  }
  if (w === '时间' || w === '时长') {
    return 'time';
  }
  if (w === '水温' || w === '温度') {
    return 'temp';
  }
  return 'yieldG';
}

function hasRecipeKey(f: RecipeFields, k: string): boolean {
  if (k === 'dose') {
    return f.dose !== '';
  }
  if (k === 'yieldG') {
    return f.yieldG !== '';
  }
  if (k === 'time') {
    return f.time !== '';
  }
  return f.temp !== '';
}

function setRecipeKey(f: RecipeFields, k: string, v: string): void {
  if (k === 'dose') {
    f.dose = v;
  } else if (k === 'yieldG') {
    f.yieldG = v;
  } else if (k === 'time') {
    f.time = v;
  } else {
    f.temp = v;
  }
}

function recipeFilled(f: RecipeFields): number {
  let n: number = 0;
  if (f.dose !== '') {
    n++;
  }
  if (f.yieldG !== '') {
    n++;
  }
  if (f.time !== '') {
    n++;
  }
  if (f.temp !== '') {
    n++;
  }
  return n;
}

/** 合理区间：粉 5-40g，液 8-250g，时间 3-180s，水温 60-110℃。 */
function recipeOk(k: string, v: string): boolean {
  if (v === '') {
    return false;
  }
  let lo: number = 5;
  let hi: number = 40;
  if (k === 'yieldG') {
    lo = 8;
    hi = 250;
  } else if (k === 'time') {
    lo = 3;
    hi = 180;
  } else if (k === 'temp') {
    lo = 60;
    hi = 110;
  }
  const parts: string[] = v.split('-');
  const a: number = parseFloat(parts[0]);
  const b: number = parts.length > 1 ? parseFloat(parts[1]) : a;
  return !isNaN(a) && !isNaN(b) && b >= a && a >= lo && b <= hi;
}

function tokenUnit(u: string): string {
  const s: string = u.toLowerCase();
  if (s === 's' || s === '秒') {
    return 's';
  }
  if (s === 'g') {
    return 'g';
  }
  return 'temp';
}

/** 一行里出现的标签，按出现顺序去重。 */
function labelsIn(line: string): string[] {
  const out: string[] = [];
  const words: RegExpMatchArray | null = line.match(RECIPE_LABEL_RE);
  if (words === null) {
    return out;
  }
  for (const w of words) {
    const k: string = keyOfLabel(w);
    if (out.indexOf(k) < 0) {
      out.push(k);
    }
  }
  return out;
}

/** 一行里所有「数字[范围]+单位」的片段，按出现顺序。 */
function tokensIn(line: string): RecipeTok[] {
  const out: RecipeTok[] = [];
  const raws: RegExpMatchArray | null = line.match(RECIPE_TOK_RE);
  if (raws === null) {
    return out;
  }
  for (const raw of raws) {
    const m: RegExpMatchArray | null = raw.match(/^(\d{1,3}(?:\.\d)?)(?:\s*[-~—–至到]\s*(\d{1,3}(?:\.\d)?))?\s*(g|s|秒|℃|°c|°|度)$/i);
    if (m === null) {
      continue;
    }
    const a: number = parseFloat(m[1]);
    let text: string = m[1];
    if (m[2]) {
      const b: number = parseFloat(m[2]);
      if (!isNaN(b) && b >= a) {
        text = `${m[1]}-${m[2]}`;
      }
    }
    const unit: string = tokenUnit(m[3]);
    const item: RecipeTok = { text: text, unit: unit };
    out.push(item);
  }
  return out;
}

/**
 * 标签一行、数值一行（或标签和数值在同一行）的排版：
 * 按标签出现顺序和数值出现顺序，用单位对上号。
 * 粉量和液重都是 g，靠先后顺序区分（先粉后液）。
 */
function recipeByRows(lines: string[]): RecipeFields {
  for (let i = 0; i < lines.length; i++) {
    const labels: string[] = labelsIn(lines[i]);
    if (labels.length < 2) {
      continue;
    }
    for (let j = i; j < lines.length && j < i + 3; j++) {
      const toks: RecipeTok[] = tokensIn(lines[j]);
      if (toks.length < 2) {
        continue;
      }
      const f: RecipeFields = emptyRecipe();
      let ti: number = 0;
      for (const k of labels) {
        const want: string = k === 'dose' || k === 'yieldG' ? 'g' : k;
        let hit: number = -1;
        for (let t = ti; t < toks.length; t++) {
          if (toks[t].unit === want) {
            hit = t;
            break;
          }
        }
        if (hit >= 0) {
          setRecipeKey(f, k, toks[hit].text);
          ti = hit + 1;
        }
      }
      if (recipeFilled(f) >= 2) {
        return f;
      }
    }
  }
  return emptyRecipe();
}

/**
 * 标签和数值被拆成多行（每个标签后跟自己那行数值）时，
 * 沿文字顺序走：认一个标签就取它后面最近的数值，再接着往后找。
 */
function recipeSequential(flat: string): RecipeFields {
  const f: RecipeFields = emptyRecipe();
  let cur: number = 0;
  while (cur < flat.length) {
    const lm: RegExpMatchArray | null = flat.substring(cur).match(/粉量|粉重|液重|液量|出液量|出液|咖啡液|时间|时长|水温|温度/);
    if (lm === null) {
      break;
    }
    const k: string = keyOfLabel(lm[0]);
    const after: number = cur + (lm.index || 0) + lm[0].length;
    const tm: RegExpMatchArray | null = flat.substring(after, after + 16).match(RECIPE_TOK_RE);
    if (tm !== null) {
      const tok: RecipeTok[] = tokensIn(tm[0]);
      if (tok.length > 0 && !hasRecipeKey(f, k)) {
        setRecipeKey(f, k, tok[0].text);
      }
      cur = after + (tm.index || 0) + tm[0].length;
    } else {
      cur = after;
    }
  }
  return f;
}

/**
 * 包装上常见的「建议意式参数」：粉量 / 液重 / 时间 / 水温 / 比例。
 * 先按「标签行→数值行」对照，再退回按文字顺序逐项取；
 * 时间、水温没有标签时，按带单位的最常见写法兜底。
 */
function findRecipe(norm: string): string {
  const flat: string = norm.replace(/\s+/g, ' ');
  const lines: string[] = norm.split('\n');
  let f: RecipeFields = recipeByRows(lines);
  if (recipeFilled(f) < 2) {
    f = recipeSequential(flat);
  }
  if (!recipeOk('time', f.time)) {
    const mTime: RegExpMatchArray | null = flat.match(/(\d{1,3})\s*[-~—–至]\s*(\d{1,3})\s*(?:s|秒)/i);
    const alt: string = mTime === null ? '' : (mTime[2] ? `${mTime[1]}-${mTime[2]}` : mTime[1]);
    f.time = recipeOk('time', alt) ? alt : '';
  }
  if (!recipeOk('temp', f.temp)) {
    const mTemp: RegExpMatchArray | null = flat.match(/(\d{2,3}(?:\.\d)?)\s*[-~—–至]\s*(\d{2,3}(?:\.\d)?)\s*(?:℃|°c|度)/i);
    const alt: string = mTemp === null ? '' : `${mTemp[1]}-${mTemp[2]}`;
    f.temp = recipeOk('temp', alt) ? alt : '';
  }
  if (!recipeOk('dose', f.dose)) {
    f.dose = '';
  }
  if (!recipeOk('yieldG', f.yieldG)) {
    f.yieldG = '';
  }
  const dose: string = f.dose;
  const yieldG: string = f.yieldG;
  const time: string = f.time;
  const temp: string = f.temp;

  const ratios: string[] = [];
  const ris: RegExpMatchArray | null = flat.match(/1\s*[:：]\s*(\d{1,2}(?:\.\d)?)/g);
  if (ris !== null) {
    for (let i = 0; i < ris.length && ratios.length < 3; i++) {
      const raw: string = ris[i];
      const at: number = flat.indexOf(raw);
      const ctx: string = flat.substring(Math.max(0, at - 12), Math.min(flat.length, at + raw.length + 12));
      let tag: string = '';
      if (ctx.indexOf('美式') >= 0) {
        tag = '美式 ';
      } else if (ctx.indexOf('奶咖') >= 0 || ctx.indexOf('拿铁') >= 0) {
        tag = '奶咖 ';
      }
      const item: string = tag + raw.replace(/\s+/g, '');
      if (ratios.indexOf(item) < 0) {
        ratios.push(item);
      }
    }
  }

  const parts: string[] = [];
  if (dose !== '') {
    parts.push(`粉 ${dose} g`);
  }
  if (yieldG !== '') {
    parts.push(`液 ${yieldG} g`);
  }
  if (time !== '') {
    parts.push(`${time} s`);
  }
  if (temp !== '') {
    parts.push(`${temp} ℃`);
  }
  if (ratios.length > 0) {
    parts.push(ratios.join(' / '));
  }
  if (parts.length < 2) {
    return '';
  }
  return parts.join(' · ');
}

export function parseBeanText(text: string): ScanResult {
  const norm = toHalfWidth(text);
  const compact = compactOf(norm);
  const lines: string[] = norm.split('\n');

  const name = findName(lines);
  const brand = findBrand(lines);
  const packG = findPackG(norm);
  const roast = findRoast(compact);
  const date = findDate(lines);
  const altitude = findAltitude(norm, compact);
  const varieties = matchAliases(compact, VARIETY_ALIASES);
  const processes = matchAliases(compact, PROCESS_ALIASES);
  const countries = matchAliases(compact, COUNTRY_ALIASES);

  let country = '';
  let region = '';
  if (countries.length > 0) {
    country = countries[0];
    if (countries.length > 1) {
      region = countries.slice(1).join('、');
    }
  }
  const regions = matchAliases(compact, REGION_ALIASES);
  if (regions.length > 0) {
    if (country === '') {
      // 只认出了产区：按产区补国家
      if (regions[0] === '耶加雪菲' || regions[0] === '西达摩' || regions[0] === '古吉') {
        country = '埃塞俄比亚';
      } else if (regions[0] === '曼特宁' || regions[0] === '苏门答腊') {
        country = '印尼';
      } else if (regions[0] === '波奎特') {
        country = '巴拿马';
      }
    }
    if (region === '') {
      region = regions[0];
    } else if (region.indexOf(regions[0]) < 0) {
      region = `${region}、${regions[0]}`;
    }
  }

  let soe = -1;
  if (/单品|单产地|singleorigin|soe/.test(compact)) {
    soe = 1;
  } else if (/拼配|blend/.test(compact)) {
    soe = 0;
  }

  return {
    name: name,
    brand: brand,
    packG: packG,
    roast: roast,
    date: date,
    country: country,
    region: region,
    altitude: altitude,
    variety: varieties.length > 0 ? varieties.join(' / ') : '',
    process: processes.length > 0 ? processes[0] : '',
    soe: soe,
    flavors: findFlavors(compact),
    recipe: findRecipe(norm)
  };
}

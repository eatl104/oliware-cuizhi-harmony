/**
 * Oliware 局域网只读 WebSocket 遥测客户端（ws://<host>:8080/ws）。
 * 接收机端推送的实时 JSON 帧：{"s":0,"b":93,"g":92,"st":128,"p":8.9,"f":2.1,"t":12400}
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { http, webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppDoc, OliwareProfileItem, ScreenProfile, Shot } from '../model/Model';
import { copyScreenProfile, ParsedOliwareShot, parseOliwareProfilesJson, parseOliwareShotBin } from '../model/Logic';

const TAG: string = 'OliwareClient';

export interface OliwareFrame {
  /** 机器/萃取状态：0=待机，非0=运行/萃取/预浸/冲洗等 */
  state: number;
  /** 锅炉温度 °C */
  boilerTemp: number;
  /** 冲煮头温度 °C */
  groupTemp: number;
  /** 蒸汽温度 °C */
  steamTemp: number;
  /** 实时压力 bar */
  pressure: number;
  /** 实时流速 ml/s */
  flow: number;
  /** 咖啡机是否已连接蓝牙秤 */
  scaleConnected: boolean;
  /** 咖啡机蓝牙秤实时液重 g */
  weight: number;
  /** 当前运行阶段已持续毫秒 */
  elapsedMs: number;
  /** 目标冲煮水温 °C */
  brewTarget: number;
  /** 当前方案索引 */
  profileIdx: number;
  /** 当前方案原始名 */
  profileName: string;
  /** 目标模式：0=压力，1=流量 */
  targetMode: number;
  /** 目标值（bar 或 ml/s） */
  targetVal: number;
  /** 故障码（0=无故障） */
  fault: number;
  /** 补水状态 */
  refilling: boolean;
  /** 拨杆开度 */
  paddle: number;
  /** 当前步序号（1-based） */
  curStep: number;
  /** 总步数 */
  totalSteps: number;
  /** 蒸汽锅炉是否启用 */
  steamEnabled: boolean;
  /** 蒸汽档位（0=关，1..7） */
  steamLevel: number;
  /** 周末自动启蒸汽策略是否启用 */
  steamWeekendAuto: boolean;
}

interface RawOliwarePayload {
  s?: number;
  b?: number;
  g?: number;
  st?: number;
  p?: number;
  f?: number;
  sc?: number;
  w?: number;
  t?: number;
  bt?: number;
  pi?: number;
  pf?: string;
  tm?: number;
  tp?: number;
  fl?: number;
  rf?: number;
  pad?: number;
  cs?: number;
  ts?: number;
  se?: number;
  sl?: number;
  sw?: number;
}

export function normalizeOliwareHttpBase(hostInput: string): string {
  let h: string = hostInput.trim();
  if (h === '') {
    return '';
  }
  if (h.startsWith('ws://')) {
    h = h.slice(5);
  } else if (h.startsWith('wss://')) {
    h = h.slice(6);
  } else if (h.startsWith('http://')) {
    h = h.slice(7);
  } else if (h.startsWith('https://')) {
    h = h.slice(8);
  }
  h = h.replace(/\/+.*$/, '');
  if (h === '') {
    return '';
  }
  if (h.indexOf(':') < 0) {
    h = `${h}:8080`;
  }
  return `http://${h}`;
}

export async function triggerOliwareTare(hostInput: string): Promise<boolean> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return false;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/tare`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Oliware-Client': 'cuizhi'
      },
      connectTimeout: 2000,
      readTimeout: 2000
    });
    return res.responseCode === 200 && String(res.result).indexOf('true') >= 0;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'tare failed: %{public}s', JSON.stringify(e));
    return false;
  } finally {
    req.destroy();
  }
}

interface BackupShotEntry {
  f: string;
  sz: number;
}

interface BackupManifest {
  profiles_sz?: number;
  shots?: BackupShotEntry[];
}

interface BackupShotPayload {
  file: string;
  size: number;
  base64: string;
}

interface MachineBackupBundle {
  version: number;
  exportedAt: string;
  host: string;
  profilesBinBase64: string;
  shots: BackupShotPayload[];
}

async function fetchBinaryBase64(url: string): Promise<string> {
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 4000,
      readTimeout: 12000
    });
    if (res.responseCode !== 200 || !(res.result instanceof ArrayBuffer)) {
      return '';
    }
    const bytes: Uint8Array = new Uint8Array(res.result as ArrayBuffer);
    return new util.Base64Helper().encodeToStringSync(bytes, util.Type.BASIC);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch binary failed %{public}s: %{public}s', url, JSON.stringify(e));
    return '';
  } finally {
    req.destroy();
  }
}

/**
 * 一键导出咖啡机只读整机备份（profiles.bin + 全部 /o1y/shots/*.bin）到手机本地 JSON 文件。
 */
export async function exportOliwareMachineBackup(ctx: common.UIAbilityContext, hostInput: string): Promise<string> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return '请先配置咖啡机局域网地址';
  }
  const req: http.HttpRequest = http.createHttp();
  let manifest: BackupManifest | null = null;
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/backup/manifest`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 4000,
      readTimeout: 8000
    });
    if (res.responseCode !== 200) {
      return `获取咖啡机备份清单失败（HTTP ${res.responseCode}），请确认固件已更新`;
    }
    manifest = JSON.parse(String(res.result)) as BackupManifest;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch manifest failed: %{public}s', JSON.stringify(e));
    return '连接咖啡机失败，请确认机器在线且与手机在同一局域网';
  } finally {
    req.destroy();
  }

  const profilesB64: string = (manifest !== null && (manifest.profiles_sz || 0) > 0)
    ? await fetchBinaryBase64(`${base}/api/backup/profiles`)
    : '';

  const shotItems: BackupShotEntry[] = (manifest !== null && Array.isArray(manifest.shots)) ? manifest.shots : [];
  const shotsOut: BackupShotPayload[] = [];
  for (let i: number = 0; i < shotItems.length; i++) {
    const item: BackupShotEntry = shotItems[i];
    if (!item || !item.f) {
      continue;
    }
    const b64: string = await fetchBinaryBase64(`${base}/api/shots/raw?f=${encodeURIComponent(item.f)}`);
    if (b64 !== '') {
      shotsOut.push({ file: item.f, size: item.sz || 0, base64: b64 });
    }
  }

  const bundle: MachineBackupBundle = {
    version: 1,
    exportedAt: new Date().toISOString(),
    host: hostInput.trim(),
    profilesBinBase64: profilesB64,
    shots: shotsOut
  };

  try {
    const d: Date = new Date();
    const ymd: string = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    const docPicker = new picker.DocumentViewPicker(ctx);
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [`oliware-machine-backup-${ymd}.json`];
    const uris: string[] = await docPicker.save(opts);
    if (!uris || uris.length === 0) {
      return '已取消导出';
    }
    const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, JSON.stringify(bundle));
      fs.fsyncSync(file.fd);
    } finally {
      fs.closeSync(file);
    }
    return `已备份咖啡机：方案库${profilesB64 !== '' ? '已含' : '无'} · 历史 ${shotsOut.length} 条`;
  } catch (e) {
    hilog.error(0x0000, TAG, 'save machine backup failed: %{public}s', JSON.stringify(e));
    return '保存咖啡机备份文件失败';
  }
}

export interface OliwareShotFile {
  f: string;
  sz: number;
  no?: number;
  pf?: string;
  dur?: number;
  w?: number;
  tc?: number;
  ts?: number;
}

export interface OliwareSteamState {
  enabled: boolean;
  level: number;
  defaultLevel: number;
  weekendAuto: boolean;
  weekday: number;
}

interface RawSteamState {
  enabled?: boolean;
  level?: number;
  default_level?: number;
  weekend_auto?: boolean;
  weekday?: number;
}

export interface SetSteamOptions {
  enabled?: boolean;
  level?: number;
  weekendAuto?: boolean;
}

export interface EditProfileParams {
  idx: number;
  tc?: number;
  tw?: number;
  pre?: number;
  mode?: number;
  steps?: string;
}

export interface OliwareMaintenance {
  totalShots: number;
  sinceBackflush: number;
  sinceDescale: number;
  sinceFilter: number;
  bfBase: number;
  dsBase: number;
  fltBase: number;
}

interface RawMaintenance {
  total_shots?: number;
  since_backflush?: number;
  since_descale?: number;
  since_filter?: number;
  bf_base?: number;
  ds_base?: number;
  flt_base?: number;
}

/** 读取蒸汽锅炉状态与周末自动启用策略（GET /api/steam）。 */
export async function fetchOliwareSteam(hostInput: string): Promise<OliwareSteamState | null> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return null;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/steam`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 2500,
      readTimeout: 3000
    });
    if (res.responseCode !== 200) {
      return null;
    }
    const raw: RawSteamState = JSON.parse(String(res.result)) as RawSteamState;
    return {
      enabled: raw.enabled === true,
      level: typeof raw.level === 'number' ? Math.round(raw.level) : 0,
      defaultLevel: typeof raw.default_level === 'number' ? Math.round(raw.default_level) : 4,
      weekendAuto: raw.weekend_auto === true,
      weekday: typeof raw.weekday === 'number' ? Math.round(raw.weekday) : -1
    };
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch steam failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    req.destroy();
  }
}

/** 控制蒸汽锅炉开关、档位或周末自动启用策略（POST /api/steam）。 */
export async function setOliwareSteam(hostInput: string, opts: SetSteamOptions): Promise<boolean> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return false;
  }
  const qs: string[] = [];
  if (opts.enabled !== undefined) {
    qs.push(`enabled=${opts.enabled ? 1 : 0}`);
  }
  if (opts.level !== undefined) {
    qs.push(`level=${Math.max(0, Math.min(7, Math.round(opts.level)))}`);
  }
  if (opts.weekendAuto !== undefined) {
    qs.push(`weekend_auto=${opts.weekendAuto ? 1 : 0}`);
  }
  if (qs.length === 0) {
    return false;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/steam?${qs.join('&')}`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Oliware-Client': 'cuizhi'
      },
      connectTimeout: 2500,
      readTimeout: 3000
    });
    return res.responseCode === 200 || res.responseCode === 202;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'set steam failed: %{public}s', JSON.stringify(e));
    return false;
  } finally {
    req.destroy();
  }
}

/** 在线编辑指定方案参数或压力/流量曲线（POST /api/profile/edit，仅待机态有效）。 */
export async function editOliwareProfile(hostInput: string, params: EditProfileParams): Promise<boolean> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '' || params.idx < 0) {
    return false;
  }
  const qs: string[] = [`idx=${Math.round(params.idx)}`];
  if (params.tc !== undefined && isFinite(params.tc)) {
    qs.push(`tc=${Math.max(50, Math.min(98, Math.round(params.tc)))}`);
  }
  if (params.tw !== undefined && isFinite(params.tw)) {
    qs.push(`tw=${Math.max(0, Math.min(250, Math.round(params.tw)))}`);
  }
  if (params.pre !== undefined && isFinite(params.pre)) {
    qs.push(`pre=${Math.max(0, Math.min(30, Math.round(params.pre)))}`);
  }
  if (params.mode !== undefined) {
    qs.push(`m=${params.mode === 1 ? 1 : 0}`);
  }
  if (params.steps !== undefined && params.steps.trim() !== '') {
    qs.push(`steps=${encodeURIComponent(params.steps.trim())}`);
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/profile/edit?${qs.join('&')}`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Oliware-Client': 'cuizhi'
      },
      connectTimeout: 3000,
      readTimeout: 4000
    });
    return res.responseCode === 200 || res.responseCode === 202;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'edit profile failed: %{public}s', JSON.stringify(e));
    return false;
  } finally {
    req.destroy();
  }
}

/**
 * 从本地选择 profiles.bin 或 oliware-machine-backup-*.json 恢复咖啡机方案库（POST /api/backup/profiles）。
 */
export async function restoreOliwareProfiles(ctx: common.UIAbilityContext, hostInput: string): Promise<string> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return '请先配置咖啡机局域网地址';
  }
  let file: fs.File | null = null;
  let binBytes: Uint8Array | null = null;
  try {
    const docPicker = new picker.DocumentViewPicker(ctx);
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.bin', '.json'];
    const uris: string[] = await docPicker.select(opts);
    if (!uris || uris.length === 0) {
      return '已取消恢复';
    }
    file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
    const st = fs.statSync(file.fd);
    if (st.size <= 0 || st.size > 40 * 1024 * 1024) {
      return '所选文件大小异常';
    }
    const buf: ArrayBuffer = new ArrayBuffer(st.size);
    fs.readSync(file.fd, buf);
    fs.closeSync(file);
    file = null;

    const raw: Uint8Array = new Uint8Array(buf);
    if (raw.length >= 69 && raw.length <= 1677 && raw[0] === 1 && raw[1] >= 1 && raw[1] <= 25 &&
      raw.length === 2 + raw[1] * 67) {
      binBytes = raw;
    } else {
      try {
        const text: string = util.TextDecoder.create('utf-8').decodeToString(raw);
        const bundle: MachineBackupBundle = JSON.parse(text) as MachineBackupBundle;
        if (bundle && typeof bundle.profilesBinBase64 === 'string' && bundle.profilesBinBase64 !== '') {
          const decoded: Uint8Array = new util.Base64Helper().decodeSync(bundle.profilesBinBase64);
          if (decoded.length >= 69 && decoded.length <= 1677 && decoded[0] === 1 && decoded[1] >= 1 && decoded[1] <= 25 &&
            decoded.length === 2 + decoded[1] * 67) {
            binBytes = decoded;
          }
        }
      } catch (parseErr) {
        hilog.info(0x0000, TAG, 'backup file is neither valid profiles.bin nor backup JSON: %{public}s', JSON.stringify(parseErr));
        binBytes = null;
      }
    }
  } catch (e) {
    hilog.warn(0x0000, TAG, 'read profiles backup failed: %{public}s', JSON.stringify(e));
    return '读取方案备份文件失败';
  } finally {
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (e) {
        // ignore close error
      }
    }
  }

  if (binBytes === null) {
    return '未找到有效的咖啡机方案库（需为 profiles.bin 或整机备份 JSON）';
  }

  const count: number = binBytes[1];
  const payloadBuf: ArrayBuffer = binBytes.buffer.slice(binBytes.byteOffset, binBytes.byteOffset + binBytes.byteLength);
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/backup/profiles`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/octet-stream',
        'X-Oliware-Client': 'cuizhi'
      },
      extraData: payloadBuf,
      connectTimeout: 4000,
      readTimeout: 8000
    });
    if (res.responseCode === 200 || res.responseCode === 202) {
      return `已恢复方案库（共 ${count} 个方案），咖啡机已重载`;
    }
    if (res.responseCode === 409) {
      return '恢复失败：请确认咖啡机处于待机状态';
    }
    return `恢复方案库失败（HTTP ${res.responseCode}）`;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'restore profiles failed: %{public}s', JSON.stringify(e));
    return '上传方案库失败，请确认咖啡机在线';
  } finally {
    req.destroy();
  }
}

function parseMaintenance(raw: RawMaintenance): OliwareMaintenance {
  return {
    totalShots: typeof raw.total_shots === 'number' ? Math.max(0, Math.round(raw.total_shots)) : 0,
    sinceBackflush: typeof raw.since_backflush === 'number' ? Math.max(0, Math.round(raw.since_backflush)) : 0,
    sinceDescale: typeof raw.since_descale === 'number' ? Math.max(0, Math.round(raw.since_descale)) : 0,
    sinceFilter: typeof raw.since_filter === 'number' ? Math.max(0, Math.round(raw.since_filter)) : 0,
    bfBase: typeof raw.bf_base === 'number' ? Math.max(0, Math.round(raw.bf_base)) : 0,
    dsBase: typeof raw.ds_base === 'number' ? Math.max(0, Math.round(raw.ds_base)) : 0,
    fltBase: typeof raw.flt_base === 'number' ? Math.max(0, Math.round(raw.flt_base)) : 0
  };
}

/** 获取基于原厂累计萃取杯数的耗材与保养计数（GET /api/maintenance）。 */
export async function fetchOliwareMaintenance(hostInput: string): Promise<OliwareMaintenance | null> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return null;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/maintenance`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 2500,
      readTimeout: 3000
    });
    if (res.responseCode !== 200) {
      return null;
    }
    return parseMaintenance(JSON.parse(String(res.result)) as RawMaintenance);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch maintenance failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    req.destroy();
  }
}

/** 重置某项保养计数（POST /api/maintenance?reset=backflush|descale|filter|all）。 */
export async function resetOliwareMaintenance(hostInput: string, target: string): Promise<OliwareMaintenance | null> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '' || target.trim() === '') {
    return null;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/maintenance?reset=${encodeURIComponent(target)}`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Oliware-Client': 'cuizhi'
      },
      connectTimeout: 2500,
      readTimeout: 3000
    });
    if (res.responseCode !== 200) {
      return null;
    }
    return parseMaintenance(JSON.parse(String(res.result)) as RawMaintenance);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'reset maintenance failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    req.destroy();
  }
}

/** 获取咖啡机方案列表（GET /api/profiles）。 */
export async function fetchOliwareProfiles(hostInput: string): Promise<OliwareProfileItem[]> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return [];
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/profiles`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 3000,
      readTimeout: 5000
    });
    if (res.responseCode !== 200) {
      return [];
    }
    return parseOliwareProfilesJson(String(res.result));
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch profiles failed: %{public}s', JSON.stringify(e));
    return [];
  } finally {
    req.destroy();
  }
}

/** 切换咖啡机当前激活方案（POST /api/profile?idx=...，固件返回 202 排队或 200）。 */
export async function switchOliwareProfile(hostInput: string, idx: number): Promise<boolean> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '' || idx < 0) {
    return false;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/profile?idx=${idx}`, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Oliware-Client': 'cuizhi'
      },
      connectTimeout: 2500,
      readTimeout: 3000
    });
    return res.responseCode === 200 || res.responseCode === 202;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'switch profile failed: %{public}s', JSON.stringify(e));
    return false;
  } finally {
    req.destroy();
  }
}

/** 读取咖啡机实时诊断信息（GET /api/diag）。 */
export async function fetchOliwareDiag(hostInput: string): Promise<string> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return '';
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/diag`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 3000,
      readTimeout: 5000
    });
    if (res.responseCode !== 200) {
      return `HTTP ${res.responseCode}`;
    }
    const raw: string = String(res.result || '').trim();
    try {
      const obj: Object = JSON.parse(raw) as Object;
      return JSON.stringify(obj, null, 2);
    } catch (e) {
      return raw;
    }
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch diag failed: %{public}s', JSON.stringify(e));
    return '';
  } finally {
    req.destroy();
  }
}

export interface BackupShotOption {
  title: string;
  subtitle: string;
  parsed: ParsedOliwareShot;
}

/** 从咖啡机获取 /api/shots 列表（按文件名倒序，最新在前）。 */
export async function fetchOliwareShotList(hostInput: string): Promise<OliwareShotFile[]> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '') {
    return [];
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/shots`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 4000,
      readTimeout: 6000
    });
    if (res.responseCode !== 200) {
      return [];
    }
    const arr: OliwareShotFile[] = JSON.parse(String(res.result)) as OliwareShotFile[];
    if (!Array.isArray(arr)) {
      return [];
    }
    return arr.slice().sort((a: OliwareShotFile, b: OliwareShotFile) => b.f.localeCompare(a.f));
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch shot list failed: %{public}s', JSON.stringify(e));
    return [];
  } finally {
    req.destroy();
  }
}

/** 从咖啡机下载单条 /api/shots/raw?f=... 并解码为标准萃取曲线。 */
export async function fetchOliwareShotProfile(hostInput: string, fileName: string): Promise<ParsedOliwareShot | null> {
  const base: string = normalizeOliwareHttpBase(hostInput);
  if (base === '' || !fileName) {
    return null;
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/shots/raw?f=${encodeURIComponent(fileName)}`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 4000,
      readTimeout: 10000
    });
    if (res.responseCode !== 200 || !(res.result instanceof ArrayBuffer)) {
      return null;
    }
    const parsed: ParsedOliwareShot | null = parseOliwareShotBin(new Uint8Array(res.result as ArrayBuffer));
    if (parsed !== null) {
      parsed.sourceFile = fileName;
    }
    return parsed;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'fetch shot raw failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    req.destroy();
  }
}

/**
 * 从手机本地选择备份文件补充萃取曲线：
 * - 支持单个机内 .bin 文件（如 0012.bin）
 * - 支持「一键备份咖啡机」导出的 oliware-machine-backup-*.json
 * - 支持「萃志」导出的 cuizhi-backup-*.json（提取其中含 screenProfile 的历史记录）
 */
export async function pickBackupShotProfiles(ctx: common.UIAbilityContext): Promise<BackupShotOption[]> {
  let file: fs.File | null = null;
  try {
    const docPicker = new picker.DocumentViewPicker(ctx);
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.bin', '.json'];
    const uris: string[] = await docPicker.select(opts);
    if (!uris || uris.length === 0) {
      return [];
    }
    file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
    const st = fs.statSync(file.fd);
    if (st.size <= 0 || st.size > 40 * 1024 * 1024) {
      return [];
    }
    const buf: ArrayBuffer = new ArrayBuffer(st.size);
    fs.readSync(file.fd, buf);
    fs.closeSync(file);
    file = null;

    const bytes: Uint8Array = new Uint8Array(buf);
    // 1) 直接是 Oliware 原始 .bin 文件（rec_v == 4）
    if (bytes.length >= 64 && bytes[0] === 4) {
      const parsed: ParsedOliwareShot | null = parseOliwareShotBin(bytes);
      if (parsed !== null) {
        return [{
          title: `#${parsed.number} · ${parsed.profileName}`,
          subtitle: `${parsed.durationSec}s · ${parsed.peakBar.toFixed(1)} bar${parsed.weightG > 0 ? ` · ${parsed.weightG.toFixed(1)}g` : ''}`,
          parsed: parsed
        }];
      }
    }

    // 2) JSON 备份包（oliware-machine-backup 或 cuizhi-backup）
    const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
    const rawObj: Object = JSON.parse(text) as Object;
    const results: BackupShotOption[] = [];

    // 2a) 咖啡机整机备份包：{ shots: [{ file, size, base64 }] }
    const bundle: MachineBackupBundle = rawObj as MachineBackupBundle;
    if (bundle && Array.isArray(bundle.shots) && bundle.shots.length > 0 &&
      typeof (bundle.shots[0] as BackupShotPayload).base64 === 'string') {
      const b64Helper = new util.Base64Helper();
      for (let i: number = bundle.shots.length - 1; i >= 0; i--) {
        const item: BackupShotPayload = bundle.shots[i];
        if (!item || !item.base64) {
          continue;
        }
        try {
          const decoded: Uint8Array = b64Helper.decodeSync(item.base64);
          const parsed: ParsedOliwareShot | null = parseOliwareShotBin(decoded);
          if (parsed !== null) {
            results.push({
              title: `${item.file} · ${parsed.profileName}`,
              subtitle: `${parsed.durationSec}s · ${parsed.peakBar.toFixed(1)} bar${parsed.weightG > 0 ? ` · ${parsed.weightG.toFixed(1)}g` : ''}`,
              parsed: parsed
            });
          }
        } catch (e) {
          // 跳过单条损坏条目
        }
      }
      return results;
    }

    // 2b) 「萃志」JSON 备份：{ shots: Shot[] }
    const appDoc: AppDoc = rawObj as AppDoc;
    if (appDoc && Array.isArray(appDoc.shots)) {
      appDoc.shots.forEach((s: Shot, idx: number) => {
        if (s && s.screenProfile && Array.isArray(s.screenProfile.samples) && s.screenProfile.samples.length >= 2) {
          const prof: ScreenProfile | undefined = copyScreenProfile(s.screenProfile);
          if (prof !== undefined) {
            const dt: string = (s.createdAt || '').slice(0, 16).replace('T', ' ');
            const wG: number = prof.weightMax || parseFloat(s.yield || '0') || 0;
            const tC: number = parseInt(s.temp || '0', 10) || 0;
            results.push({
              title: `${dt || `记录 #${idx + 1}`} · ${prof.mode || s.mode || '萃取曲线'}`,
              subtitle: `${prof.duration}s · ${prof.pressureMax.toFixed(1)} bar${wG > 0 ? ` · ${wG.toFixed(1)}g` : ''}`,
              parsed: {
                number: idx + 1,
                profileName: prof.mode || s.mode || '备份曲线',
                durationSec: prof.duration,
                preinfSec: prof.preinfSec || 0,
                weightG: wG,
                tempC: tC,
                peakBar: prof.pressureMax,
                profile: prof
              }
            });
          }
        }
      });
    }
    return results;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'pickBackupShotProfiles failed: %{public}s', JSON.stringify(e));
    return [];
  } finally {
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (e) {
        // ignore close error
      }
    }
  }
}

export interface DiscoveredMachine {
  host: string;
  ip: string;
  firmware: string;
}

interface RawHaInfo {
  ip?: string;
}

interface RawVersionInfo {
  firmware?: string;
}

/**
 * 自动发现局域网 Oliware 咖啡机：
 * 优先解析 mDNS 主机名 oliware.local:8080，读取 /api/ha 返回的实际局域网 IP 与 /api/version 确认身份。
 */
export async function discoverOliwareMachine(): Promise<DiscoveredMachine | null> {
  const base: string = 'http://oliware.local:8080';
  const req: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await req.request(`${base}/api/ha`, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 2500,
      readTimeout: 2500
    });
    if (res.responseCode === 200) {
      let ip: string = '';
      try {
        const ha: RawHaInfo = JSON.parse(String(res.result)) as RawHaInfo;
        if (ha && typeof ha.ip === 'string' && ha.ip.indexOf('.') > 0) {
          ip = ha.ip.trim();
        }
      } catch (e) {
        // ignore parse error
      }
      let fw: string = 'Oliware';
      try {
        const vReq: http.HttpRequest = http.createHttp();
        try {
          const vRes: http.HttpResponse = await vReq.request(`${base}/api/version`, {
            method: http.RequestMethod.GET,
            expectDataType: http.HttpDataType.STRING,
            connectTimeout: 1500,
            readTimeout: 1500
          });
          if (vRes.responseCode === 200) {
            const vi: RawVersionInfo = JSON.parse(String(vRes.result)) as RawVersionInfo;
            if (vi && vi.firmware) {
              fw = vi.firmware;
            }
          }
        } finally {
          vReq.destroy();
        }
      } catch (e) {
        // ignore version fetch error
      }
      return {
        host: ip !== '' ? `${ip}:8080` : 'oliware.local:8080',
        ip: ip,
        firmware: fw
      };
    }
    return null;
  } catch (e) {
    hilog.warn(0x0000, TAG, 'discover oliware failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    req.destroy();
  }
}

export function normalizeOliwareWsUrl(hostInput: string): string {
  let h: string = hostInput.trim();
  if (h === '') {
    return '';
  }
  if (h.startsWith('ws://') || h.startsWith('wss://')) {
    return h.indexOf('/ws') >= 0 ? h : `${h.replace(/\/+$/, '')}/ws`;
  }
  if (h.startsWith('http://')) {
    h = h.slice(7);
  } else if (h.startsWith('https://')) {
    h = h.slice(8);
  }
  h = h.replace(/\/+.*$/, '');
  if (h === '') {
    return '';
  }
  if (h.indexOf(':') < 0) {
    h = `${h}:8080`;
  }
  return `ws://${h}/ws`;
}

export function parseOliwareFrame(raw: string): OliwareFrame | null {
  try {
    const obj: RawOliwarePayload = JSON.parse(raw) as RawOliwarePayload;
    if (obj === null || typeof obj !== 'object') {
      return null;
    }
    const s: number = typeof obj.s === 'number' && isFinite(obj.s) ? Math.round(obj.s) : 0;
    const b: number = typeof obj.b === 'number' && isFinite(obj.b) ? obj.b : 0;
    const g: number = typeof obj.g === 'number' && isFinite(obj.g) ? obj.g : 0;
    const st: number = typeof obj.st === 'number' && isFinite(obj.st) ? obj.st : 0;
    const p: number = typeof obj.p === 'number' && isFinite(obj.p) ? Math.max(0, obj.p) : 0;
    const f: number = typeof obj.f === 'number' && isFinite(obj.f) ? Math.max(0, obj.f) : 0;
    const sc: boolean = obj.sc === 1;
    const w: number = typeof obj.w === 'number' && isFinite(obj.w) ? obj.w : 0;
    const t: number = typeof obj.t === 'number' && isFinite(obj.t) ? Math.max(0, Math.round(obj.t)) : 0;
    const bt: number = typeof obj.bt === 'number' && isFinite(obj.bt) ? obj.bt : 0;
    const pi: number = typeof obj.pi === 'number' && isFinite(obj.pi) ? Math.round(obj.pi) : -1;
    const pf: string = typeof obj.pf === 'string' ? obj.pf.trim() : '';
    const tm: number = typeof obj.tm === 'number' && isFinite(obj.tm) ? Math.round(obj.tm) : 0;
    const tp: number = typeof obj.tp === 'number' && isFinite(obj.tp) ? Math.max(0, obj.tp) : 0;
    const fl: number = typeof obj.fl === 'number' && isFinite(obj.fl) ? Math.max(0, Math.round(obj.fl)) : 0;
    const rf: boolean = obj.rf === 1;
    const pad: number = typeof obj.pad === 'number' && isFinite(obj.pad) ? obj.pad : 0;
    const cs: number = typeof obj.cs === 'number' && isFinite(obj.cs) ? Math.max(0, Math.round(obj.cs)) : 0;
    const ts: number = typeof obj.ts === 'number' && isFinite(obj.ts) ? Math.max(0, Math.round(obj.ts)) : 0;
    const se: boolean = obj.se === 1;
    const sl: number = typeof obj.sl === 'number' && isFinite(obj.sl) ? Math.max(0, Math.min(7, Math.round(obj.sl))) : 0;
    const sw: boolean = obj.sw === 1;
    return {
      state: s,
      boilerTemp: b,
      groupTemp: g,
      steamTemp: st,
      pressure: p,
      flow: f,
      scaleConnected: sc,
      weight: w,
      elapsedMs: t,
      brewTarget: bt,
      profileIdx: pi,
      profileName: pf,
      targetMode: tm,
      targetVal: tp,
      fault: fl,
      refilling: rf,
      paddle: pad,
      curStep: cs,
      totalSteps: ts,
      steamEnabled: se,
      steamLevel: sl,
      steamWeekendAuto: sw
    };
  } catch (e) {
    return null;
  }
}

export class OliwareClient {
  private ws: webSocket.WebSocket | null = null;
  private url: string = '';
  private wantConnected: boolean = false;
  private reconnectTimer: number = -1;
  private watchdogTimer: number = -1;
  private lastFrameMs: number = 0;
  private lastFrameState: number = 0;
  private openStartMs: number = 0;
  private failCount: number = 0;

  onStatus: (connected: boolean, text: string) => void = () => {};
  onFrame: (frame: OliwareFrame) => void = () => {};

  connect(hostInput: string): void {
    const nextUrl: string = normalizeOliwareWsUrl(hostInput);
    if (nextUrl === '') {
      this.disconnect();
      this.onStatus(false, '未配置咖啡机地址');
      return;
    }
    this.url = nextUrl;
    this.wantConnected = true;
    this.failCount = 0;
    this.clearReconnect();
    this.startWatchdog();
    this.openSocket();
  }

  disconnect(): void {
    this.wantConnected = false;
    this.clearReconnect();
    this.clearWatchdog();
    this.closeSocket();
    this.onStatus(false, '未连接');
  }

  private clearReconnect(): void {
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private clearWatchdog(): void {
    if (this.watchdogTimer !== -1) {
      clearInterval(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
  }

  private startWatchdog(): void {
    this.clearWatchdog();
    this.watchdogTimer = setInterval(() => {
      if (!this.wantConnected || this.ws === null) {
        return;
      }
      const now: number = Date.now();
      if (this.lastFrameMs > 0) {
        const limitMs: number = (this.lastFrameState === 1 || this.lastFrameState === 2) ? 1500 : 3000;
        if (now - this.lastFrameMs > limitMs) {
          this.lastFrameMs = 0;
          this.failCount++;
          this.closeSocket();
          this.onStatus(false, '连接超时，重连中…');
          this.scheduleReconnect();
        }
      } else if (this.openStartMs > 0 && now - this.openStartMs > 4500) {
        this.failCount++;
        this.closeSocket();
        this.onStatus(false, '连接超时，重连中…');
        this.scheduleReconnect();
      }
    }, 500);
  }

  private scheduleReconnect(): void {
    if (!this.wantConnected || this.reconnectTimer !== -1) {
      return;
    }
    const delay: number = this.failCount <= 1 ? 1000 : (this.failCount <= 3 ? 2500 : 5000);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.wantConnected) {
        this.openSocket();
      }
    }, delay);
  }

  private closeSocket(): void {
    const cur: webSocket.WebSocket | null = this.ws;
    this.ws = null;
    if (cur !== null) {
      try {
        cur.close();
      } catch (e) {
        // 忽略关闭异常
      }
    }
  }

  private openSocket(): void {
    this.closeSocket();
    this.lastFrameMs = 0;
    this.openStartMs = Date.now();
    this.onStatus(false, '连接中…');
    try {
      const sock: webSocket.WebSocket = webSocket.createWebSocket();
      this.ws = sock;

      sock.on('open', (_err: BusinessError) => {
        if (this.ws !== sock) {
          return;
        }
        this.lastFrameMs = Date.now();
        this.failCount = 0;
        this.onStatus(true, '已连接');
      });

      sock.on('message', (_err: BusinessError, value: string | ArrayBuffer) => {
        if (this.ws !== sock || typeof value !== 'string') {
          return;
        }
        const frame: OliwareFrame | null = parseOliwareFrame(value);
        if (frame !== null) {
          this.lastFrameMs = Date.now();
          this.lastFrameState = frame.state;
          this.failCount = 0;
          this.onFrame(frame);
        }
      });

      sock.on('close', (_err: BusinessError) => {
        if (this.ws !== sock) {
          return;
        }
        this.ws = null;
        this.lastFrameMs = 0;
        this.failCount++;
        this.onStatus(false, this.wantConnected ? '断开，重连中…' : '未连接');
        this.scheduleReconnect();
      });

      sock.on('error', (err: BusinessError) => {
        hilog.warn(0x0000, TAG, 'ws error: %{public}s', JSON.stringify(err));
        if (this.ws !== sock) {
          return;
        }
        this.ws = null;
        this.lastFrameMs = 0;
        this.failCount++;
        this.onStatus(false, this.wantConnected ? '连接异常，重连中…' : '未连接');
        this.scheduleReconnect();
      });

      sock.connect(this.url, (err: BusinessError) => {
        if (err && this.ws === sock) {
          hilog.warn(0x0000, TAG, 'ws connect failed: %{public}s', JSON.stringify(err));
          this.ws = null;
          this.lastFrameMs = 0;
          this.failCount++;
          this.onStatus(false, '连接失败，重连中…');
          this.scheduleReconnect();
        }
      });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'ws create failed: %{public}s', JSON.stringify(e));
      this.failCount++;
      this.onStatus(false, '连接失败');
      this.scheduleReconnect();
    }
  }
}

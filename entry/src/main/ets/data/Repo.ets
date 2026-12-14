import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppDoc, Bean, Shot, newDoc } from '../model/Model';
import { cloneDoc, mergeDocs, normalizeDoc, todayIso } from '../model/Logic';

const TAG: string = 'CuizhiRepo';
const FILE_NAME: string = 'cuizhi-data.json';
const MEDIA_DIR_NAME: string = 'media';
const PREF_NAME: string = 'cuizhi_settings';
const JPEG_DATA_PREFIX: string = 'data:image/jpeg;base64,';
const PNG_DATA_PREFIX: string = 'data:image/png;base64,';
export const DEFAULT_SYNC_URL: string = 'http://192.168.10.66:8080/api/coffee/data';

export interface SyncOutcome {
  ok: boolean;
  message: string;
  doc: AppDoc | null;
}

interface RemoteGetResult {
  ok: boolean;
  message: string;
  doc: AppDoc | null;
  etag: string;
}

interface RemotePutResult {
  ok: boolean;
  conflict: boolean;
}

/** 快速确定性双 32 位哈希（FNV-1a 变体），用于给本地拆分存储的图片生成稳定文件名。 */
function mediaHashName(dataUri: string, ext: string): string {
  let h1: number = 0x811c9dc5;
  let h2: number = 0x01000193;
  const step: number = dataUri.length > 8192 ? Math.max(1, Math.floor(dataUri.length / 4096)) : 1;
  for (let i = 0; i < dataUri.length; i += step) {
    const c: number = dataUri.charCodeAt(i);
    h1 = Math.imul(h1 ^ c, 0x01000193) >>> 0;
    h2 = Math.imul(h2 ^ (c + (i & 0xff)), 0x85ebca6b) >>> 0;
  }
  return `img-${h1.toString(16)}-${h2.toString(16)}-${dataUri.length}.${ext}`;
}

function extractEtag(headerObj: Object | undefined): string {
  if (headerObj === undefined || headerObj === null) {
    return '';
  }
  try {
    const raw: string = JSON.stringify(headerObj);
    const m: RegExpMatchArray | null = raw.match(/"etag"\s*:\s*("(?:\\.|[^"])*")/i);
    if (m !== null && m[1]) {
      return JSON.parse(m[1]) as string;
    }
  } catch (e) {
    // 忽略响应头解析异常，退化为无 ETag PUT
  }
  return '';
}

function buildAuthHeader(token: string): string {
  const t: string = token.trim();
  if (t === '') {
    return '';
  }
  if (t.startsWith('Bearer ') || t.startsWith('Basic ')) {
    return t;
  }
  return `Bearer ${t}`;
}

export class Repo {
  private dir: string = '';
  private pref: preferences.Preferences | null = null;
  private saveTimer: number = -1;
  private pendingDoc: AppDoc | null = null;
  /** 内存缓存：媒体文件名 -> Base64 data URI，避免反复同步时重复读盘编码。 */
  private mediaDataCache: Map<string, string> = new Map<string, string>();

  init(ctx: common.Context): AppDoc {
    this.dir = ctx.filesDir;
    this.ensureMediaDir();
    try {
      this.pref = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, '初始化 preferences 失败 code=%{public}d msg=%{public}s', err.code, err.message);
      this.pref = null;
    }
    const path: string = this.dataPath();
    try {
      if (fs.accessSync(path)) {
        const text: string = fs.readTextSync(path);
        const doc: AppDoc = JSON.parse(text) as AppDoc;
        if (Array.isArray(doc.shots) && Array.isArray(doc.beans)) {
          return this.externalizeDocMedia(doc);
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '读取本地数据失败 code=%{public}d msg=%{public}s', err.code, err.message);
    }
    return this.externalizeDocMedia(this.blankFromBackup());
  }

  private ensureMediaDir(): string {
    const mdir: string = `${this.dir}/${MEDIA_DIR_NAME}`;
    if (!this.dir) {
      return '';
    }
    try {
      if (!fs.accessSync(mdir)) {
        fs.mkdirSync(mdir);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, '创建 media 目录失败 code=%{public}d msg=%{public}s', err.code, err.message);
    }
    return mdir;
  }

  /**
   * 将 data:image/... 内联图片落盘到 filesDir/media/<hash>.jpg，返回 file:// 沙箱 URI。
   * 这样日常增删改查和 cuizhi-data.json 落盘无需反复序列化几十 MB 的 Base64。
   */
  storeMediaRef(ref: string): string {
    if (!ref || !this.dir) {
      return ref || '';
    }
    let prefix: string = '';
    let ext: string = 'jpg';
    if (ref.startsWith(JPEG_DATA_PREFIX)) {
      prefix = JPEG_DATA_PREFIX;
      ext = 'jpg';
    } else if (ref.startsWith(PNG_DATA_PREFIX)) {
      prefix = PNG_DATA_PREFIX;
      ext = 'png';
    } else {
      return ref;
    }
    const mdir: string = this.ensureMediaDir();
    if (!mdir) {
      return ref;
    }
    const fileName: string = mediaHashName(ref, ext);
    const fullPath: string = `${mdir}/${fileName}`;
    try {
      if (!fs.accessSync(fullPath)) {
        const tmpPath: string = `${fullPath}.tmp`;
        const bytes: Uint8Array = new util.Base64Helper().decodeSync(ref.substring(prefix.length));
        const buf: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        const f = fs.openSync(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(f.fd, buf);
          fs.fsyncSync(f.fd);
        } finally {
          fs.closeSync(f);
        }
        fs.renameSync(tmpPath, fullPath);
      }
      this.mediaDataCache.set(fileName, ref);
      return fileUri.getUriFromPath(fullPath);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, '落盘媒体文件失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return ref;
    }
  }

  /** 把文档中的所有内联 Base64 图片外置为本地沙箱媒体文件 URI。 */
  externalizeDocMedia(doc: AppDoc): AppDoc {
    if (!this.dir) {
      return doc;
    }
    doc.beans.forEach((b: Bean) => {
      if (b.img && b.img.startsWith('data:image/')) {
        b.img = this.storeMediaRef(b.img);
      }
    });
    doc.shots.forEach((s: Shot) => {
      if (s.photo && s.photo.startsWith('data:image/')) {
        s.photo = this.storeMediaRef(s.photo);
      }
    });
    return doc;
  }

  /** 同步到 NAS 或导出备份前，将本地沙箱媒体 URI 还原为标准 data URI，保持与 Web / NAS 100% 兼容。 */
  private hydrateMediaRef(ref: string): string {
    if (!ref || ref.startsWith('data:image/') || !this.dir) {
      return ref || '';
    }
    const marker: string = `/${MEDIA_DIR_NAME}/`;
    const idx: number = ref.lastIndexOf(marker);
    if (idx < 0) {
      return ref;
    }
    const fileName: string = ref.substring(idx + marker.length);
    if (!fileName) {
      return ref;
    }
    const cached: string | undefined = this.mediaDataCache.get(fileName);
    if (cached !== undefined) {
      return cached;
    }
    const fullPath: string = `${this.dir}/${MEDIA_DIR_NAME}/${fileName}`;
    let file: fs.File | null = null;
    try {
      if (!fs.accessSync(fullPath)) {
        return ref;
      }
      file = fs.openSync(fullPath, fs.OpenMode.READ_ONLY);
      const st = fs.statSync(file.fd);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      fs.readSync(file.fd, buf);
      const b64: string = new util.Base64Helper().encodeToStringSync(new Uint8Array(buf), util.Type.BASIC);
      const mime: string = fileName.endsWith('.png') ? PNG_DATA_PREFIX : JPEG_DATA_PREFIX;
      const dataUri: string = `${mime}${b64}`;
      if (this.mediaDataCache.size > 80) {
        this.mediaDataCache.clear();
      }
      this.mediaDataCache.set(fileName, dataUri);
      return dataUri;
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, '读取媒体文件失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return ref;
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

  hydrateDocForTransfer(doc: AppDoc): AppDoc {
    const out: AppDoc = cloneDoc(doc);
    out.beans.forEach((b: Bean) => {
      if (b.img) {
        b.img = this.hydrateMediaRef(b.img);
      }
    });
    out.shots.forEach((s: Shot) => {
      if (s.photo) {
        s.photo = this.hydrateMediaRef(s.photo);
      }
    });
    return out;
  }

  private blankFromBackup(): AppDoc {
    try {
      const bak: string = `${this.dataPath()}.bak`;
      if (fs.accessSync(bak)) {
        const doc: AppDoc = JSON.parse(fs.readTextSync(bak)) as AppDoc;
        if (Array.isArray(doc.shots) && Array.isArray(doc.beans)) {
          return doc;
        }
      }
    } catch (e) {
      // 备份也不可用时，交给调用方用空文档兜底。
    }
    return newDoc();
  }

  private dataPath(): string {
    return `${this.dir}/${FILE_NAME}`;
  }

  /** 高频输入防抖落盘：合并连续按键写盘，避免每次敲字同步 fsync。 */
  saveDebounced(doc: AppDoc, delayMs: number = 360): void {
    this.pendingDoc = doc;
    if (this.saveTimer !== -1) {
      clearTimeout(this.saveTimer);
    }
    this.saveTimer = setTimeout(() => {
      this.saveTimer = -1;
      const d: AppDoc | null = this.pendingDoc;
      this.pendingDoc = null;
      if (d !== null) {
        this.save(d);
      }
    }, delayMs);
  }

  flushPendingSave(): boolean {
    if (this.saveTimer !== -1) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    if (this.pendingDoc !== null) {
      const d: AppDoc = this.pendingDoc;
      this.pendingDoc = null;
      return this.save(d);
    }
    return true;
  }

  save(doc: AppDoc): boolean {
    if (this.saveTimer !== -1) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    this.pendingDoc = null;
    this.externalizeDocMedia(doc);
    const path: string = this.dataPath();
    const tmp: string = `${path}.tmp`;
    try {
      if (fs.accessSync(path)) {
        fs.copyFileSync(path, `${path}.bak`);
      }
      const text: string = JSON.stringify(doc);
      const file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(tmp, path);
      return true;
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '写入本地数据失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return false;
    }
  }

  getSetting(key: string, def: string): string {
    if (this.pref === null) {
      return def;
    }
    try {
      const v: preferences.ValueType = this.pref.getSync(key, def);
      return typeof v === 'string' ? v : def;
    } catch (e) {
      return def;
    }
  }

  getBool(key: string, def: boolean): boolean {
    if (this.pref === null) {
      return def;
    }
    try {
      const v: preferences.ValueType = this.pref.getSync(key, def);
      return typeof v === 'boolean' ? v : def;
    } catch (e) {
      return def;
    }
  }

  setSetting(key: string, value: string | boolean): void {
    if (this.pref === null) {
      return;
    }
    try {
      this.pref.putSync(key, value);
      this.pref.flush();
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, '写入配置失败 code=%{public}d msg=%{public}s', err.code, err.message);
    }
  }

  /**
   * 与 NAS 同步：支持 ETag / If-Match 并发保护（412 自动重拉合并一次）与可选鉴权 Token。
   * 注意：不在此函数内部直接覆盖本地磁盘，交由调用方确认本机 docRev 未变后再原子落盘。
   */
  async sync(local: AppDoc, url: string, authToken: string = ''): Promise<SyncOutcome> {
    const target: string = (url || DEFAULT_SYNC_URL).trim();
    if (!target) {
      return { ok: false, message: '还没填 NAS 地址', doc: null };
    }
    this.flushPendingSave();
    const base: AppDoc = this.prepare(local);

    for (let attempt = 0; attempt < 2; attempt++) {
      const got: RemoteGetResult = await this.getRemote(target, authToken);
      if (!got.ok && got.message !== 'empty') {
        return { ok: false, message: got.message, doc: null };
      }

      let merged: AppDoc = base;
      if (got.doc !== null) {
        try {
          const remoteLocalMedia: AppDoc = this.externalizeDocMedia(this.normalizeRemote(got.doc));
          merged = mergeDocs(base, remoteLocalMedia);
        } catch (e) {
          hilog.error(0x0000, TAG, '合并远端数据失败 %{public}s', JSON.stringify(e));
          return { ok: false, message: '远端数据格式不对，已保留本机数据', doc: null };
        }
      }
      merged.updatedAt = Date.now();
      merged.exportedAt = new Date().toISOString();

      const transferDoc: AppDoc = this.hydrateDocForTransfer(merged);
      const putRes: RemotePutResult = await this.putRemote(target, transferDoc, got.etag, authToken);
      if (putRes.ok) {
        this.externalizeDocMedia(merged);
        return { ok: true, message: got.doc === null ? '已上传到 NAS' : '已和 NAS 同步', doc: merged };
      }
      if (putRes.conflict && attempt === 0) {
        hilog.info(0x0000, TAG, 'NAS ETag 冲突（412），重新拉取合并一次');
        continue;
      }
      return {
        ok: false,
        message: putRes.conflict ? 'NAS 正在被其他设备更新，请稍后再试' : '写回 NAS 失败，已保存在本机',
        doc: null
      };
    }
    return { ok: false, message: '写回 NAS 失败，已保存在本机', doc: null };
  }

  /** 导出完整自包含 JSON 备份到用户指定文件（含内联图片，跨设备/网页版通用）。 */
  async exportBackup(ctx: common.UIAbilityContext, doc: AppDoc): Promise<string> {
    try {
      this.flushPendingSave();
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [`cuizhi-backup-${todayIso()}.json`];
      const uris: string[] = await docPicker.save(opts);
      if (!uris || uris.length === 0) {
        return '已取消导出';
      }
      const outDoc: AppDoc = this.hydrateDocForTransfer(this.prepare(doc));
      outDoc.exportedAt = new Date().toISOString();
      const payload: string = JSON.stringify(outDoc);
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, payload);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      return `已导出备份（${outDoc.beans.length} 支豆 · ${outDoc.shots.length} 杯）`;
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '导出备份失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return '导出失败，请稍后再试';
    }
  }

  /** 从本地 JSON 备份文件导入并与当前数据按 ID 合并（不会冲掉本机更新的数据）。 */
  async importBackup(ctx: common.UIAbilityContext, currentDoc: AppDoc): Promise<SyncOutcome> {
    let file: fs.File | null = null;
    try {
      this.flushPendingSave();
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.json'];
      const uris: string[] = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return { ok: false, message: '', doc: null };
      }
      file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      const st = fs.statSync(file.fd);
      if (st.size <= 0 || st.size > 80 * 1024 * 1024) {
        return { ok: false, message: '备份文件为空或超过 80 MB 上限', doc: null };
      }
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      fs.readSync(file.fd, buf);
      fs.closeSync(file);
      file = null;

      const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      const parsed: AppDoc = JSON.parse(text) as AppDoc;
      if (!parsed || (!Array.isArray(parsed.beans) && !Array.isArray(parsed.shots))) {
        return { ok: false, message: '不是有效的「萃志」备份文件', doc: null };
      }
      const normalized: AppDoc = this.externalizeDocMedia(normalizeDoc(parsed));
      const merged: AppDoc = mergeDocs(this.prepare(currentDoc), normalized);
      merged.updatedAt = Date.now();
      merged.exportedAt = new Date().toISOString();
      this.save(merged);
      return {
        ok: true,
        message: `已合并备份：现共 ${merged.beans.length} 支豆 · ${merged.shots.length} 杯`,
        doc: merged
      };
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '导入备份失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return { ok: false, message: '读取备份失败，请确认文件是有效 JSON', doc: null };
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

  private prepare(doc: AppDoc): AppDoc {
    const out: AppDoc = cloneDoc(doc);
    out.shots.sort((a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());
    return out;
  }

  private normalizeRemote(raw: AppDoc): AppDoc {
    const out: AppDoc = normalizeDoc(raw);
    out.updatedAt = raw.updatedAt || 0;
    return out;
  }

  private async getRemote(url: string, authToken: string): Promise<RemoteGetResult> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = { 'Accept': 'application/json' };
      const auth: string = buildAuthHeader(authToken);
      if (auth !== '') {
        headers['Authorization'] = auth;
      }
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 4000,
        readTimeout: 20000,
        header: headers
      });
      const etag: string = extractEtag(resp.header);
      if (resp.responseCode === 404) {
        return { ok: true, message: 'empty', doc: null, etag: '' };
      }
      if (resp.responseCode === 401 || resp.responseCode === 403) {
        return { ok: false, message: 'NAS 鉴权失败，请检查同步口令', doc: null, etag: '' };
      }
      if (resp.responseCode !== 200) {
        return { ok: false, message: `NAS 返回 ${resp.responseCode}`, doc: null, etag: '' };
      }
      const text: string = resp.result as string;
      if (!text || text.trim().length === 0) {
        return { ok: true, message: 'empty', doc: null, etag: etag };
      }
      return { ok: true, message: 'got', doc: JSON.parse(text) as AppDoc, etag: etag };
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'GET 失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return { ok: false, message: `连不上 NAS（${err.message || err.code}）`, doc: null, etag: '' };
    } finally {
      req.destroy();
    }
  }

  private async putRemote(url: string, doc: AppDoc, etag: string, authToken: string): Promise<RemotePutResult> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = { 'Content-Type': 'application/json; charset=utf-8' };
      if (etag !== '') {
        headers['If-Match'] = etag;
      }
      const auth: string = buildAuthHeader(authToken);
      if (auth !== '') {
        headers['Authorization'] = auth;
      }
      const resp = await req.request(url, {
        method: http.RequestMethod.PUT,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 4000,
        readTimeout: 30000,
        header: headers,
        extraData: JSON.stringify(doc)
      });
      if (resp.responseCode >= 200 && resp.responseCode < 300) {
        return { ok: true, conflict: false };
      }
      if (resp.responseCode === 412) {
        return { ok: false, conflict: true };
      }
      hilog.error(0x0000, TAG, 'PUT 返回 %{public}d: %{public}s', resp.responseCode, `${resp.result}`);
      return { ok: false, conflict: false };
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'PUT 失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return { ok: false, conflict: false };
    } finally {
      req.destroy();
    }
  }
}

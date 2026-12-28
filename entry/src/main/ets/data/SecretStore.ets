/**
 * 本机敏感配置存储：优先使用系统 Asset Store（加密）保存 AI API Key 与同步口令；
 * 设备不支持时回退到 Preferences 明文，保证功能可用。
 * 旧版本写在 Preferences 的 aiApiKey / token 会自动迁移到 Asset Store 后删除。
 */
import { asset } from '@kit.AssetStoreKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CuizhiSecret';
const PREF_NAME: string = 'cuizhi_settings';
const AI_PREF_KEY: string = 'aiApiKey';
const AI_ALIAS: string = 'cuizhi.ai.apiKey';
const SYNC_PREF_KEY: string = 'token';
const SYNC_ALIAS: string = 'cuizhi.sync.token';
/** 直接比较数值，避免个别设备上 asset.ErrorCode 枚举不可用时抛异常。 */
const ASSET_NOT_FOUND: number = 24000002;
const ASSET_DUPLICATED: number = 24000003;

export interface SaveSecretResult {
  ok: boolean;
  encrypted: boolean;
}

function aliasBytes(alias: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(alias);
}

function encodeSecret(key: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(key);
}

function decodeSecret(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(bytes);
}

/** 仅含 ALIAS 的匹配条件，专用于 asset.update / asset.remove（不带查询专用 RETURN_TYPE）。 */
function aliasMatch(alias: string): asset.AssetMap {
  const q: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  q.set(asset.Tag.ALIAS, aliasBytes(alias));
  return q;
}

/** 含 RETURN_TYPE.ALL 的查询条件，专用于 asset.query 读取明文。 */
function aliasQueryAll(alias: string): asset.AssetMap {
  const q: asset.AssetMap = aliasMatch(alias);
  q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  return q;
}

function errorCodeOf(e: Object): number {
  const be = e as BusinessError;
  return be.code;
}

function getPref(ctx: common.Context): preferences.Preferences | null {
  try {
    return preferences.getPreferencesSync(ctx, { name: PREF_NAME });
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'open preferences failed code=%{public}d msg=%{public}s', be.code, be.message);
    return null;
  }
}

function readLegacyKey(ctx: common.Context, prefKey: string): string {
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return '';
  }
  try {
    const v: preferences.ValueType = pref.getSync(prefKey, '');
    return typeof v === 'string' ? v : '';
  } catch (e) {
    return '';
  }
}

async function clearLegacyKey(ctx: common.Context, prefKey: string): Promise<boolean> {
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return false;
  }
  try {
    pref.deleteSync(prefKey);
    await pref.flush();
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'clear legacy key failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function readAssetKey(alias: string): Promise<string | null> {
  try {
    const rows: Array<asset.AssetMap> = await asset.query(aliasQueryAll(alias));
    if (rows.length === 0) {
      return null;
    }
    const secret: asset.Value | undefined = rows[0].get(asset.Tag.SECRET);
    if (secret instanceof Uint8Array) {
      return decodeSecret(secret);
    }
    return '';
  } catch (e) {
    if (errorCodeOf(e) === ASSET_NOT_FOUND) {
      return null;
    }
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset query failed code=%{public}d msg=%{public}s', be.code, be.message);
    return null;
  }
}

async function writeAssetKey(alias: string, key: string): Promise<boolean> {
  try {
    const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attrs.set(asset.Tag.ALIAS, aliasBytes(alias));
    attrs.set(asset.Tag.SECRET, encodeSecret(key));
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    try {
      await asset.add(attrs);
      return true;
    } catch (e) {
      if (errorCodeOf(e) !== ASSET_DUPLICATED) {
        const addErr = e as BusinessError;
        hilog.warn(0x0000, TAG, 'asset add failed code=%{public}d msg=%{public}s', addErr.code, addErr.message);
        return false;
      }
    }
    const update: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    update.set(asset.Tag.SECRET, encodeSecret(key));
    await asset.update(aliasMatch(alias), update);
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset write failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function removeAssetKey(alias: string): Promise<boolean> {
  try {
    await asset.remove(aliasMatch(alias));
    return true;
  } catch (e) {
    if (errorCodeOf(e) === ASSET_NOT_FOUND) {
      return true;
    }
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset remove failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function loadSecret(ctx: common.Context, prefKey: string, alias: string): Promise<string> {
  let fromAsset: string | null = null;
  try {
    fromAsset = await readAssetKey(alias);
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset read failed code=%{public}d msg=%{public}s', be.code, be.message);
  }
  const legacy: string = readLegacyKey(ctx, prefKey);
  if (fromAsset !== null) {
    if (legacy !== '') {
      await clearLegacyKey(ctx, prefKey);
    }
    return fromAsset;
  }
  if (legacy === '') {
    return '';
  }
  const migrated: boolean = await writeAssetKey(alias, legacy);
  if (migrated) {
    await clearLegacyKey(ctx, prefKey);
  }
  return legacy;
}

async function saveSecret(ctx: common.Context, prefKey: string, alias: string, value: string): Promise<SaveSecretResult> {
  const trimmed: string = (value || '').trim();
  if (trimmed === '') {
    const removedAsset: boolean = await removeAssetKey(alias);
    const clearedLegacy: boolean = await clearLegacyKey(ctx, prefKey);
    let assetEmpty: boolean = removedAsset;
    if (!removedAsset) {
      assetEmpty = (await readAssetKey(alias)) === null;
    }
    return { ok: (removedAsset || assetEmpty) && clearedLegacy, encrypted: removedAsset };
  }
  const stored: boolean = await writeAssetKey(alias, trimmed);
  if (stored) {
    await clearLegacyKey(ctx, prefKey);
    return { ok: true, encrypted: true };
  }
  // 防止旧 Asset 值残留，导致下次启动用旧 Asset 值覆盖并清掉回退写入的新明文
  const clearedOldAsset: boolean = await removeAssetKey(alias);
  if (!clearedOldAsset) {
    return { ok: false, encrypted: false };
  }
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return { ok: false, encrypted: false };
  }
  try {
    pref.putSync(prefKey, trimmed);
    await pref.flush();
    return { ok: true, encrypted: false };
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'fallback save failed code=%{public}d msg=%{public}s', be.code, be.message);
    return { ok: false, encrypted: false };
  }
}

/** 读取 AI Key：Asset Store 优先；为空时迁移旧 Preferences 值。 */
export async function loadAiApiKey(ctx: common.Context): Promise<string> {
  return loadSecret(ctx, AI_PREF_KEY, AI_ALIAS);
}

/** 保存 AI Key：空串表示清除；Asset Store 不可用时先清理旧加密项再回退 Preferences 明文。 */
export async function saveAiApiKey(ctx: common.Context, key: string): Promise<SaveSecretResult> {
  return saveSecret(ctx, AI_PREF_KEY, AI_ALIAS, key);
}

/** 读取同步口令：Asset Store 优先；为空时迁移旧 Preferences 值（key=token）。 */
export async function loadSyncToken(ctx: common.Context): Promise<string> {
  return loadSecret(ctx, SYNC_PREF_KEY, SYNC_ALIAS);
}

/** 保存同步口令：空串表示清除；Asset Store 不可用时回退 Preferences。 */
export async function saveSyncToken(ctx: common.Context, token: string): Promise<SaveSecretResult> {
  return saveSecret(ctx, SYNC_PREF_KEY, SYNC_ALIAS, token);
}

/**
 * 本机敏感配置存储：优先使用系统 Asset Store（加密）保存 AI API Key；
 * 设备不支持时回退到 Preferences 明文，保证功能可用。
 * 旧版本写在 Preferences 的 aiApiKey 会自动迁移到 Asset Store 后删除。
 */
import { asset } from '@kit.AssetStoreKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CuizhiSecret';
const PREF_NAME: string = 'cuizhi_settings';
const PREF_KEY: string = 'aiApiKey';
const ASSET_ALIAS: string = 'cuizhi.ai.apiKey';
/** 直接比较数值，避免个别设备上 asset.ErrorCode 枚举不可用时抛异常。 */
const ASSET_NOT_FOUND: number = 24000002;
const ASSET_DUPLICATED: number = 24000003;

export interface SaveSecretResult {
  ok: boolean;
  encrypted: boolean;
}

function aliasBytes(): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(ASSET_ALIAS);
}

function encodeSecret(key: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(key);
}

function decodeSecret(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(bytes);
}

/** 仅含 ALIAS 的匹配条件，专用于 asset.update / asset.remove（不带查询专用 RETURN_TYPE）。 */
function aliasMatch(): asset.AssetMap {
  const q: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  q.set(asset.Tag.ALIAS, aliasBytes());
  return q;
}

/** 含 RETURN_TYPE.ALL 的查询条件，专用于 asset.query 读取明文。 */
function aliasQueryAll(): asset.AssetMap {
  const q: asset.AssetMap = aliasMatch();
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

function readLegacyKey(ctx: common.Context): string {
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return '';
  }
  try {
    const v: preferences.ValueType = pref.getSync(PREF_KEY, '');
    return typeof v === 'string' ? v : '';
  } catch (e) {
    return '';
  }
}

async function clearLegacyKey(ctx: common.Context): Promise<boolean> {
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return false;
  }
  try {
    pref.deleteSync(PREF_KEY);
    await pref.flush();
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'clear legacy key failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function readAssetKey(): Promise<string | null> {
  try {
    const rows: Array<asset.AssetMap> = await asset.query(aliasQueryAll());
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

async function writeAssetKey(key: string): Promise<boolean> {
  try {
    const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attrs.set(asset.Tag.ALIAS, aliasBytes());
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
    await asset.update(aliasMatch(), update);
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset write failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function removeAssetKey(): Promise<boolean> {
  try {
    await asset.remove(aliasMatch());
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

/** 读取 AI Key：Asset Store 优先；为空时迁移旧 Preferences 值。 */
export async function loadAiApiKey(ctx: common.Context): Promise<string> {
  let fromAsset: string | null = null;
  try {
    fromAsset = await readAssetKey();
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'asset read failed code=%{public}d msg=%{public}s', be.code, be.message);
  }
  const legacy: string = readLegacyKey(ctx);
  if (fromAsset !== null) {
    if (legacy !== '') {
      // 两处都有值说明旧明文残留：以 Asset 为准并清理
      await clearLegacyKey(ctx);
    }
    return fromAsset;
  }
  if (legacy === '') {
    return '';
  }
  const migrated: boolean = await writeAssetKey(legacy);
  if (migrated) {
    await clearLegacyKey(ctx);
  }
  return legacy;
}

/** 保存 AI Key：空串表示清除；Asset Store 不可用时先清理旧加密项再回退 Preferences 明文。 */
export async function saveAiApiKey(ctx: common.Context, key: string): Promise<SaveSecretResult> {
  const trimmed: string = (key || '').trim();
  if (trimmed === '') {
    const removedAsset: boolean = await removeAssetKey();
    const clearedLegacy: boolean = await clearLegacyKey(ctx);
    let assetEmpty: boolean = removedAsset;
    if (!removedAsset) {
      assetEmpty = (await readAssetKey()) === null;
    }
    return { ok: (removedAsset || assetEmpty) && clearedLegacy, encrypted: removedAsset };
  }
  const stored: boolean = await writeAssetKey(trimmed);
  if (stored) {
    await clearLegacyKey(ctx);
    return { ok: true, encrypted: true };
  }
  // 防止旧 Asset 值残留，导致下次启动用旧 Asset 值覆盖并清掉回退写入的新明文 Key
  const clearedOldAsset: boolean = await removeAssetKey();
  if (!clearedOldAsset) {
    return { ok: false, encrypted: false };
  }
  const pref: preferences.Preferences | null = getPref(ctx);
  if (pref === null) {
    return { ok: false, encrypted: false };
  }
  try {
    pref.putSync(PREF_KEY, trimmed);
    await pref.flush();
    return { ok: true, encrypted: false };
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x0000, TAG, 'fallback save failed code=%{public}d msg=%{public}s', be.code, be.message);
    return { ok: false, encrypted: false };
  }
}

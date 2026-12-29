/**
 * 应用内轻量错误中心：持久化最近 10 条同步/补录/打印/提醒失败记录，便于设置页排查。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CuizhiErrorCenter';
const PREF_NAME: string = 'cuizhi_settings';
const PREF_KEY: string = 'recentErrors';
const MAX_ITEMS: number = 10;

export interface RecentError {
  at: number;
  source: string;
  message: string;
}

interface RawRecentError {
  at?: number;
  source?: string;
  message?: string;
}

export async function loadRecentErrors(ctx: common.Context): Promise<RecentError[]> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    const raw: string = String(await pref.get(PREF_KEY, '[]'));
    const arr: RawRecentError[] = JSON.parse(raw) as RawRecentError[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: RecentError[] = [];
    for (let i: number = 0; i < arr.length && out.length < MAX_ITEMS; i++) {
      const item: RawRecentError = arr[i];
      if (item === null || typeof item !== 'object') {
        continue;
      }
      if (item.source === undefined || item.message === undefined) {
        continue;
      }
      out.push({
        at: typeof item.at === 'number' && isFinite(item.at) ? item.at : 0,
        source: String(item.source).slice(0, 24),
        message: String(item.message).slice(0, 300)
      });
    }
    return out;
  } catch (_e) {
    return [];
  }
}

export async function recordRecentError(ctx: common.Context, source: string, message: string): Promise<void> {
  try {
    const list: RecentError[] = await loadRecentErrors(ctx);
    const next: RecentError[] = [{ at: Date.now(), source: source, message: message }];
    for (let i: number = 0; i < list.length && next.length < MAX_ITEMS; i++) {
      next.push(list[i]);
    }
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    await pref.put(PREF_KEY, JSON.stringify(next));
    await pref.flush();
  } catch (e) {
    hilog.warn(0x0C0F, TAG, 'recordRecentError failed: %{public}s', JSON.stringify(e));
  }
}

export async function clearRecentErrors(ctx: common.Context): Promise<void> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    await pref.put(PREF_KEY, '[]');
    await pref.flush();
  } catch (_e) {
    // ignore
  }
}

export function formatRecentErrors(list: RecentError[]): string {
  if (list.length === 0) {
    return '';
  }
  const lines: string[] = [];
  for (let i: number = 0; i < list.length; i++) {
    const e: RecentError = list[i];
    const d: Date = new Date(e.at);
    const pad2 = (n: number): string => `${n}`.padStart(2, '0');
    const stamp: string = e.at > 0
      ? `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`
      : '--';
    lines.push(`${stamp} [${e.source}] ${e.message}`);
  }
  return lines.join('\n');
}

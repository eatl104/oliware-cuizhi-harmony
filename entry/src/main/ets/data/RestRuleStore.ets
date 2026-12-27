/**
 * 自定义养豆周期规则（按烘焙度 / 烘焙商）持久化与最佳赏味期系统推送提醒管理。
 * - 规则存储于 HarmonyOS Preferences（rest_rules_store），零耦合且即时生效
 * - 系统本地推送使用 @kit.BackgroundTasksKit reminderAgentManager.ReminderRequestCalendar
 */
import { preferences } from '@kit.ArkData';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Bean, RestRuleItem } from '../model/Model';
import { addDaysIso, effectiveRestWindow } from '../model/Logic';

const TAG: string = 'RestRuleStore';
const DOMAIN: number = 0x0C0F;
const PREF_NAME: string = 'cuizhi_rest_rules';
const KEY_RULES: string = 'rules_json';
const KEY_REMINDERS: string = 'reminders_json';

export interface ReminderOutcome {
  ok: boolean;
  reminderId: number;
  message: string;
}

export async function loadRestRules(ctx: common.UIAbilityContext): Promise<Record<string, RestRuleItem>> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    const raw: string = String(await pref.get(KEY_RULES, '{}'));
    const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {};
    }
    const clean: Record<string, RestRuleItem> = {};
    const keys: string[] = Object.keys(parsed);
    for (let i: number = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: Object = parsed[k];
      if (!v || typeof v !== 'object') {
        continue;
      }
      const item: RestRuleItem = v as RestRuleItem;
      if (typeof item.min !== 'number' || typeof item.max !== 'number' || !isFinite(item.min) || !isFinite(item.max)) {
        continue;
      }
      const minD: number = Math.max(0, Math.min(60, Math.round(item.min)));
      const maxD: number = Math.max(minD, Math.min(365, Math.round(item.max)));
      clean[k] = { min: minD, max: maxD };
    }
    return clean;
  } catch (_e) {
    return {};
  }
}

export async function saveRestRules(ctx: common.UIAbilityContext, rules: Record<string, RestRuleItem>): Promise<void> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    await pref.put(KEY_RULES, JSON.stringify(rules));
    await pref.flush();
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'saveRestRules failed: %{public}s', JSON.stringify(e));
  }
}

export async function loadReminderMap(ctx: common.UIAbilityContext): Promise<Record<string, number>> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    const raw: string = String(await pref.get(KEY_REMINDERS, '{}'));
    const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {};
    }
    const clean: Record<string, number> = {};
    const keys: string[] = Object.keys(parsed);
    for (let i: number = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: Object = parsed[k];
      if (typeof v === 'number' && isFinite(v) && v > 0) {
        clean[k] = Math.round(v);
      }
    }
    // 尝试与系统当前有效提醒同步，清理已触发/已失效的残留 ID
    try {
      const validList: reminderAgentManager.ReminderInfo[] = await reminderAgentManager.getAllValidReminders();
      const validIds: Set<number> = new Set<number>();
      for (let i: number = 0; i < validList.length; i++) {
        const rid: number = validList[i].reminderId;
        if (rid > 0) {
          validIds.add(rid);
        }
      }
      if (validIds.size > 0 || validList.length === 0) {
        const pruned: Record<string, number> = {};
        let changed: boolean = false;
        const cKeys: string[] = Object.keys(clean);
        for (let i: number = 0; i < cKeys.length; i++) {
          const bk: string = cKeys[i];
          if (validIds.has(clean[bk])) {
            pruned[bk] = clean[bk];
          } else {
            changed = true;
          }
        }
        if (changed) {
          await saveReminderMap(ctx, pruned);
        }
        return pruned;
      }
    } catch (_e) {
      // 无权限或模拟器不支持 getValidReminders 时退回本地记录
    }
    return clean;
  } catch (_e) {
    return {};
  }
}

async function saveReminderMap(ctx: common.UIAbilityContext, map: Record<string, number>): Promise<void> {
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
    await pref.put(KEY_REMINDERS, JSON.stringify(map));
    await pref.flush();
  } catch (_e) {
    // ignore
  }
}

/**
 * 为指定豆卡预约最佳赏味期到点推送提醒：
 * - 若尚未进入最佳赏味期：预约「进入适饮期当天 09:00」提醒开喝；
 * - 若已处于最佳赏味期且距截止 > 2 天：预约「赏味期截止前 2 天 09:00」提醒尽快饮用或分装冷冻。
 */
export async function scheduleBeanPeakReminder(
  ctx: common.UIAbilityContext,
  bean: Bean,
  rules: Record<string, RestRuleItem>
): Promise<ReminderOutcome> {
  if (!bean.roastDate || bean.roastDate.length < 10) {
    return { ok: false, reminderId: -1, message: '该豆卡未填写烘焙日期，无法计算赏味期' };
  }
  const w = effectiveRestWindow(bean, rules);
  const peakStart: string = addDaysIso(bean.roastDate, w.min);
  const peakEnd: string = addDaysIso(bean.roastDate, w.max);
  if (peakStart === '' || peakEnd === '') {
    return { ok: false, reminderId: -1, message: '烘焙日期格式无效' };
  }

  const now: Date = new Date();
  let targetIso: string = peakStart;
  let title: string = `☕ 最佳赏味期到了：${bean.name}`;
  let content: string = `「${bean.name}」今日进入最佳赏味期（第 ${w.min}–${w.max} 天，${w.tip}），适合开喝！`;

  const startDt: Date = new Date(`${peakStart}T09:00:00`);
  if (startDt.getTime() <= now.getTime()) {
    const warnIso: string = addDaysIso(peakEnd, -2);
    const warnDt: Date = new Date(`${warnIso}T09:00:00`);
    if (warnDt.getTime() > now.getTime()) {
      targetIso = warnIso;
      title = `⏳ 赏味期临近结束：${bean.name}`;
      content = `「${bean.name}」将在 ${peakEnd} 结束最佳赏味期，建议尽快饮用或分装冷冻。`;
    } else {
      return { ok: false, reminderId: -1, message: '该豆子已临近或超过最佳赏味截止日，无需再设提醒' };
    }
  }

  const parts: string[] = targetIso.split('-');
  const year: number = parseInt(parts[0], 10);
  const month: number = parseInt(parts[1], 10);
  const day: number = parseInt(parts[2], 10);

  // 先取消该豆旧提醒（如有），并立即从持久化映射中移除，避免后续 publish 失败导致残留假状态
  const map: Record<string, number> = await loadReminderMap(ctx);
  const oldId: number | undefined = map[bean.id];
  if (oldId !== undefined && oldId > 0) {
    try {
      await reminderAgentManager.cancelReminder(oldId);
    } catch (_e) {
      // ignore stale id
    }
    const stripped: Record<string, number> = {};
    const mKeys: string[] = Object.keys(map);
    for (let i: number = 0; i < mKeys.length; i++) {
      if (mKeys[i] !== bean.id) {
        stripped[mKeys[i]] = map[mKeys[i]];
      }
    }
    await saveReminderMap(ctx, stripped);
  }

  const req: reminderAgentManager.ReminderRequestCalendar = {
    reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
    dateTime: {
      year: year,
      month: month,
      day: day,
      hour: 9,
      minute: 0,
      second: 0
    },
    title: title,
    content: content,
    expiredContent: `「${bean.name}」赏味期提醒已到期`,
    snoozeTimes: 1,
    timeInterval: 3600
  };

  try {
    const rid: number = await reminderAgentManager.publishReminder(req);
    const freshMap: Record<string, number> = await loadReminderMap(ctx);
    freshMap[bean.id] = rid;
    await saveReminderMap(ctx, freshMap);
    return { ok: true, reminderId: rid, message: `已设提醒：${targetIso} 09:00 推送通知` };
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'publishReminder failed: %{public}s', JSON.stringify(e));
    return { ok: false, reminderId: -1, message: '预约系统提醒失败，请检查系统通知权限' };
  }
}

/** 豆卡编辑或养豆规则变更后，若该豆已设提醒则按最新赏味期自动重排（已过赏味期则自动取消）。 */
export async function syncScheduledReminders(
  ctx: common.UIAbilityContext,
  beans: Bean[],
  rules: Record<string, RestRuleItem>,
  onlyBeanId?: string
): Promise<void> {
  const map: Record<string, number> = await loadReminderMap(ctx);
  const keys: string[] = Object.keys(map);
  if (keys.length === 0) {
    return;
  }
  const beanMap: Map<string, Bean> = new Map<string, Bean>();
  for (let i: number = 0; i < beans.length; i++) {
    beanMap.set(beans[i].id, beans[i]);
  }
  for (let i: number = 0; i < keys.length; i++) {
    const bid: string = keys[i];
    if (onlyBeanId !== undefined && bid !== onlyBeanId) {
      continue;
    }
    const b: Bean | undefined = beanMap.get(bid);
    if (b === undefined || b.lifeStatus === '已喝完') {
      await cancelBeanPeakReminder(ctx, bid);
      continue;
    }
    const res: ReminderOutcome = await scheduleBeanPeakReminder(ctx, b, rules);
    if (!res.ok) {
      await cancelBeanPeakReminder(ctx, bid);
    }
  }
}

export async function cancelBeanPeakReminder(ctx: common.UIAbilityContext, beanId: string): Promise<boolean> {
  const map: Record<string, number> = await loadReminderMap(ctx);
  const rid: number | undefined = map[beanId];
  if (rid !== undefined && rid > 0) {
    try {
      await reminderAgentManager.cancelReminder(rid);
    } catch (_e) {
      // ignore
    }
  }
  const next: Record<string, number> = {};
  const keys: string[] = Object.keys(map);
  for (let i: number = 0; i < keys.length; i++) {
    const k: string = keys[i];
    if (k !== beanId) {
      next[k] = map[k];
    }
  }
  await saveReminderMap(ctx, next);
  return true;
}

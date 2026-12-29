/**
 * 自定义养豆周期规则（按烘焙度 / 烘焙商）持久化与最佳赏味期系统推送提醒管理。
 * - 规则存储于 HarmonyOS Preferences（rest_rules_store），零耦合且即时生效
 * - 系统本地推送使用 @kit.BackgroundTasksKit reminderAgentManager.ReminderRequestCalendar
 */
import { preferences } from '@kit.ArkData';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, bundleManager, common, Permissions, Want } from '@kit.AbilityKit';
import { BusinessError, settings } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Bean, RestRuleItem } from '../model/Model';
import { addDaysIso, effectiveRestWindow } from '../model/Logic';

const TAG: string = 'RestRuleStore';
const DOMAIN: number = 0x0C0F;
const PREF_NAME: string = 'cuizhi_rest_rules';
const KEY_RULES: string = 'rules_json';
const KEY_REMINDERS: string = 'reminders_json';
const CAL_ACCOUNT_NAME: string = 'cuizhi_reminders';
const CAL_DISPLAY_NAME: string = '豆迹赏味提醒';

export interface ReminderOutcome {
  ok: boolean;
  reminderId: number;
  message: string;
}

interface CalendarReminderOutcome {
  ok: boolean;
  eventId: number;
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
      if (typeof v === 'number' && isFinite(v) && Math.round(v) !== 0) {
        clean[k] = Math.round(v);
      }
    }
    let result: Record<string, number> = clean;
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
        const srcKeys: string[] = Object.keys(result);
        for (let i: number = 0; i < srcKeys.length; i++) {
          const bk: string = srcKeys[i];
          if (result[bk] < 0 || validIds.has(result[bk])) {
            pruned[bk] = result[bk];
          } else {
            changed = true;
          }
        }
        result = pruned;
        if (changed) {
          await saveReminderMap(ctx, result);
        }
      }
    } catch (_e) {
      // 无权限或模拟器不支持 getValidReminders 时退回本地记录
    }
    // 校验日历日程提醒（负数 id）是否仍存在，用户可能在系统日历中手动删除
    let hasCalendarRefs: boolean = false;
    const rk: string[] = Object.keys(result);
    for (let i: number = 0; i < rk.length; i++) {
      if (result[rk[i]] < 0) {
        hasCalendarRefs = true;
        break;
      }
    }
    if (hasCalendarRefs && hasCalendarPermission()) {
      try {
        const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
        const cal: calendarManager.Calendar = await mgr.getCalendar(cuizhiCalendarAccount());
        const events: calendarManager.Event[] = await cal.getEvents();
        const calIds: Set<number> = new Set<number>();
        for (let i: number = 0; i < events.length; i++) {
          const eid: number | undefined = events[i].id;
          if (eid !== undefined && eid > 0) {
            calIds.add(eid);
          }
        }
        const verified: Record<string, number> = {};
        let calChanged: boolean = false;
        for (let i: number = 0; i < rk.length; i++) {
          const bk: string = rk[i];
          const val: number = result[bk];
          if (val < 0 && !calIds.has(-val)) {
            calChanged = true;
          } else {
            verified[bk] = val;
          }
        }
        result = verified;
        if (calChanged) {
          await saveReminderMap(ctx, result);
        }
      } catch (_e) {
        // 读取系统日历时保留本地记录
      }
    }
    return result;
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

/** 计算该豆下一次提醒的日期（YYYY-MM-DD）：入适饮期当天或截止前 2 天；无可用时间返回空串。 */
export function nextReminderTargetIso(bean: Bean, rules: Record<string, RestRuleItem>): string {
  if (!bean.roastDate || bean.roastDate.length < 10) {
    return '';
  }
  const w = effectiveRestWindow(bean, rules);
  const peakStart: string = addDaysIso(bean.roastDate, w.min);
  const peakEnd: string = addDaysIso(bean.roastDate, w.max);
  if (peakStart === '' || peakEnd === '') {
    return '';
  }
  const nowMs: number = Date.now();
  if (new Date(`${peakStart}T09:00:00`).getTime() > nowMs) {
    return peakStart;
  }
  const warnIso: string = addDaysIso(peakEnd, -2);
  if (new Date(`${warnIso}T09:00:00`).getTime() > nowMs) {
    return warnIso;
  }
  return '';
}

/** 该豆是否还有可预约的提醒时间点（未进入适饮期，或仍在截止前 2 天之外）。 */
export function canScheduleBeanReminder(bean: Bean, rules: Record<string, RestRuleItem>): boolean {
  if (!bean.roastDate || bean.roastDate.length < 10) {
    return false;
  }
  const w = effectiveRestWindow(bean, rules);
  const peakStart: string = addDaysIso(bean.roastDate, w.min);
  const peakEnd: string = addDaysIso(bean.roastDate, w.max);
  if (peakStart === '' || peakEnd === '') {
    return false;
  }
  const nowMs: number = Date.now();
  if (new Date(`${peakStart}T09:00:00`).getTime() > nowMs) {
    return true;
  }
  return new Date(`${addDaysIso(peakEnd, -2)}T09:00:00`).getTime() > nowMs;
}

async function ensureNotificationEnabled(ctx: common.UIAbilityContext, interactive: boolean): Promise<boolean> {
  try {
    if (await notificationManager.isNotificationEnabled()) {
      return true;
    }
    if (!interactive) {
      return false;
    }
    await notificationManager.requestEnableNotification(ctx);
    return await notificationManager.isNotificationEnabled();
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(DOMAIN, TAG, 'ensureNotificationEnabled failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

function reminderErrorText(e: BusinessError): string {
  if (e.code === 201) {
    return '系统未授予「代理提醒」权限：需在 AppGallery Connect 申请代理提醒开放能力并重新生成签名 Profile';
  }
  if (e.code === 1700001) {
    return '系统通知未开启，请到系统设置中允许「豆迹」发送通知后重试';
  }
  if (e.code === 1700002) {
    return '系统提醒数量已达上限，请取消不用的提醒后重试';
  }
  if (e.code === 401) {
    return '提醒参数无效（请确认提醒时间未过期）';
  }
  return `预约系统提醒失败（错误码 ${e.code}）`;
}

function cuizhiCalendarAccount(): calendarManager.CalendarAccount {
  return {
    name: CAL_ACCOUNT_NAME,
    type: calendarManager.CalendarType.LOCAL,
    displayName: CAL_DISPLAY_NAME
  };
}

function hasCalendarPermission(): boolean {
  try {
    const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
    );
    const tokenId: number = info.appInfo.accessTokenId;
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    const granted: abilityAccessCtrl.GrantStatus = abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    return atManager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_CALENDAR') === granted &&
      atManager.checkAccessTokenSync(tokenId, 'ohos.permission.WRITE_CALENDAR') === granted;
  } catch (_e) {
    return false;
  }
}

async function ensureCalendarPermissions(ctx: common.UIAbilityContext, interactive: boolean): Promise<boolean> {
  if (hasCalendarPermission()) {
    return true;
  }
  if (!interactive) {
    return false;
  }
  try {
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
    const res = await atManager.requestPermissionsFromUser(ctx, perms);
    return res.authResults.length >= 2 && res.authResults[0] === 0 && res.authResults[1] === 0;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(DOMAIN, TAG, 'request calendar permission failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

/**
 * 代理提醒在手机/平板需 AGC 开放能力申请，普通应用调用会返回 1700002（配额为 0）。
 * 因此失败时回退到系统日历日程提醒（Calendar Kit），在「豆迹赏味提醒」本地日历账户下建 09:00 日程。
 */
async function createCalendarReminder(
  ctx: common.UIAbilityContext,
  targetIso: string,
  title: string,
  content: string,
  interactive: boolean
): Promise<CalendarReminderOutcome> {
  const permOk: boolean = await ensureCalendarPermissions(ctx, interactive);
  if (!permOk) {
    return {
      ok: false,
      eventId: -1,
      message: interactive
        ? '未授予日历读写权限：请到 系统设置 > 应用 > 豆迹 > 权限 开启日历权限后重试'
        : '日历权限未开启，提醒未重排'
    };
  }
  try {
    const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
    let cal: calendarManager.Calendar | null = null;
    try {
      cal = await mgr.getCalendar(cuizhiCalendarAccount());
    } catch (_e) {
      cal = null;
    }
    if (cal === null) {
      cal = await mgr.createCalendar(cuizhiCalendarAccount());
    }
    try {
      await cal.setConfig({ enableReminder: true, color: '#B37D2B' });
    } catch (_e) {
      // 已有账户配置时忽略
    }
    const parts: string[] = targetIso.split('-');
    const year: number = parseInt(parts[0], 10);
    const month: number = parseInt(parts[1], 10);
    const day: number = parseInt(parts[2], 10);
    const startMs: number = new Date(year, month - 1, day, 9, 0, 0).getTime();
    const event: calendarManager.Event = {
      type: calendarManager.EventType.NORMAL,
      title: title,
      description: content,
      startTime: startMs,
      endTime: startMs + 30 * 60 * 1000,
      reminderTime: [0]
    };
    const eventId: number = await cal.addEvent(event);
    return { ok: true, eventId: eventId, message: `已在系统日历「豆迹赏味提醒」创建提醒：${targetIso} 09:00` };
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(DOMAIN, TAG, 'createCalendarReminder failed code=%{public}d msg=%{public}s', be.code, be.message);
    return { ok: false, eventId: -1, message: `创建日历提醒失败（错误码 ${be.code}）` };
  }
}

async function deleteCalendarReminder(ctx: common.UIAbilityContext, eventId: number): Promise<void> {
  try {
    if (!hasCalendarPermission()) {
      return;
    }
    const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
    const cal: calendarManager.Calendar = await mgr.getCalendar(cuizhiCalendarAccount());
    await cal.deleteEvent(eventId);
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(DOMAIN, TAG, 'deleteCalendarReminder failed code=%{public}d msg=%{public}s', be.code, be.message);
  }
}

/** 一键跳转到本应用的系统设置页（权限/通知开关）；低版本设备回退到跳转设置应用详情。 */
export async function openReminderPermissionSettings(ctx: common.UIAbilityContext): Promise<boolean> {
  let bundleName: string = 'com.disx.coffeelog';
  try {
    const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT
    );
    if (info.name) {
      bundleName = info.name;
    }
  } catch (_e) {
    // keep default bundle name
  }
  try {
    settings.openAppDetailSettingsPage(ctx, bundleName);
    return true;
  } catch (_e) {
    // API 26 以下回退到 Want 跳转
  }
  try {
    const params: Record<string, Object> = { 'pushParams': bundleName };
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'application_info_entry',
      parameters: params
    };
    await ctx.startAbility(want);
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(DOMAIN, TAG, 'openReminderPermissionSettings failed code=%{public}d msg=%{public}s', be.code, be.message);
    return false;
  }
}

async function cancelStoredReminder(ctx: common.UIAbilityContext, rid: number): Promise<void> {
  if (rid > 0) {
    try {
      await reminderAgentManager.cancelReminder(rid);
    } catch (_e) {
      // ignore stale id
    }
  } else if (rid < 0) {
    await deleteCalendarReminder(ctx, -rid);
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
  rules: Record<string, RestRuleItem>,
  interactive: boolean = true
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

  // 先取消该豆旧提醒（如有），并立即从持久化映射中移除，避免后续发布失败导致残留假状态
  const map: Record<string, number> = await loadReminderMap(ctx);
  const oldId: number | undefined = map[bean.id];
  if (oldId !== undefined && oldId !== 0) {
    await cancelStoredReminder(ctx, oldId);
    const stripped: Record<string, number> = {};
    const mKeys: string[] = Object.keys(map);
    for (let i: number = 0; i < mKeys.length; i++) {
      if (mKeys[i] !== bean.id) {
        stripped[mKeys[i]] = map[mKeys[i]];
      }
    }
    await saveReminderMap(ctx, stripped);
  }

  // 1) 优先尝试系统代理提醒（需应用已开通代理提醒开放能力且开启通知）
  let agentRid: number = -1;
  let agentErr: string = '';
  const notifOk: boolean = await ensureNotificationEnabled(ctx, interactive);
  if (notifOk) {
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
      agentRid = await reminderAgentManager.publishReminder(req);
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'publishReminder failed code=%{public}d msg=%{public}s', be.code, be.message);
      agentErr = reminderErrorText(be);
      if (be.code !== 1700002 && be.code !== 201) {
        return { ok: false, reminderId: -1, message: agentErr };
      }
    }
  }

  if (agentRid > 0) {
    const freshMap: Record<string, number> = await loadReminderMap(ctx);
    freshMap[bean.id] = agentRid;
    await saveReminderMap(ctx, freshMap);
    return { ok: true, reminderId: agentRid, message: `已设提醒：${targetIso} 09:00 推送通知` };
  }

  // 2) 代理提醒不可用时回退到系统日历日程提醒（Calendar Kit）
  const calRes: CalendarReminderOutcome = await createCalendarReminder(ctx, targetIso, title, content, interactive);
  if (calRes.ok && calRes.eventId > 0) {
    const freshMap: Record<string, number> = await loadReminderMap(ctx);
    freshMap[bean.id] = -calRes.eventId;
    await saveReminderMap(ctx, freshMap);
    return { ok: true, reminderId: -calRes.eventId, message: calRes.message };
  }
  return { ok: false, reminderId: -1, message: calRes.message || agentErr || '预约提醒失败' };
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
    const res: ReminderOutcome = await scheduleBeanPeakReminder(ctx, b, rules, false);
    if (!res.ok) {
      await cancelBeanPeakReminder(ctx, bid);
    }
  }
}

export async function cancelBeanPeakReminder(ctx: common.UIAbilityContext, beanId: string): Promise<boolean> {
  const map: Record<string, number> = await loadReminderMap(ctx);
  const rid: number | undefined = map[beanId];
  if (rid !== undefined && rid !== 0) {
    await cancelStoredReminder(ctx, rid);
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

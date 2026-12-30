/**
 * 「豆迹」主页面协调器：
 * - 管理 AppDoc、Repo（图档分离存储、防抖落盘、ETag 同步、本地备份导入导出）与 O(N) DocAnalytics 预计算；
 * - 响应窄屏底部导航 / 宽屏侧栏导航切换；
 * - 使用原生 bindSheet 半模态承载选豆器、咖啡豆表单、设置面板与余量校准，动态联动系统状态栏主题色。
 */
import { bundleManager, common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { syncSystemBarTheme } from '../entryability/EntryAbility';
import { DEFAULT_SYNC_URL, Repo, ServerVersionOutcome, SyncOutcome } from '../data/Repo';
import { loadAiApiKey, loadSyncToken, saveAiApiKey, saveSyncToken, SaveSecretResult } from '../data/SecretStore';
import { cancelBeanPeakReminder, loadRestRules, syncScheduledReminders } from '../data/RestRuleStore';
import { clearRecentErrors, formatRecentErrors, loadRecentErrors, recordRecentError, RecentError } from '../data/ErrorCenter';
import {
  discoverOliwareMachine, DiscoveredMachine, exportOliwareMachineBackup,
  fetchOliwareShotList, fetchOliwareShotProfile, OliwareShotFile, restoreOliwareProfiles,
  switchOliwareProfile
} from '../data/OliwareClient';
import {
  AppDoc, Bean, BeanBatch, BEAN_COLORS, COMMON_TASTE, DEFAULT_BASE, FLAVORS, newDoc,
  OliwareProfileItem, RestRuleItem, ScreenProfile, Seg, Shot, Theme, themeOf, zeroSensory
} from '../model/Model';
import {
  activeBatchOf, addBeanBatch, ageOn, batchCountOf, beanUsage, bestShotOf, buildDocAnalytics,
  buildSingleShotExport, copySnapshot, daysSince, dispProfileName, DocAnalytics, effectiveRestWindow, emptyAnalytics,
  inferModeFromProfile, iso, normMode, normTrig, normalizeDoc, pad2, ParsedOliwareShot, presetOf,
  sanitizeProfileAliases, shotProfileRaw, SingleShotExportDoc, snapshotFromShot,
  syncActiveBatchFromBean, todayIso, Usage, uuid
} from '../model/Logic';
import { BeanDraft, buildBeanFromDraft, editBeanDraft, newBeanDraft } from '../model/BeanDraft';
import { BrewTab } from '../components/BrewTab';
import { BeansTab } from '../components/BeansTab';
import { LogTab } from '../components/LogTab';
import { BoardTab } from '../components/BoardTab';
import { BeanFormSheet } from '../components/BeanFormSheet';
import { ProfileEditorSheet } from '../components/ProfileEditorSheet';
import { BeanPickerSheet } from '../components/BeanPickerSheet';
import { SettingsSheet } from '../components/SettingsSheet';
import { ShareCardOverlay } from '../components/ShareCardOverlay';

const TAG: string = 'CuizhiIndex';
const AUTO_BACKFILL_LIMIT: number = 30;

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(12)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(18)
  .border({ width: 1, color: line })
}

@Entry
@Component
struct Index {
  @State doc: AppDoc = newDoc();
  @State uiRev: number = 1;
  @State tab: number = 0;
  @State themeName: string = 'obsidian';
  @State layoutWidth: number = 0;
  @State appVersionName: string = '2.0';
  @State appVersionCode: number = 0;

  @State beanIdx: number = 0;
  @State brewLoadRev: number = 1;

  // 原生半模态与全屏详情开关
  @State beanPickerOpen: boolean = false;
  @State beanFormOpen: boolean = false;
  @State beanFormInitRev: number = 1;
  @State beanFormInitial: BeanDraft = newBeanDraft(false);
  @State recentBeanColors: string[] = [];
  @State restRules: Record<string, RestRuleItem> = {};
  @State mediaStatsText: string = '';
  @State recentErrorsText: string = '';
  @State serverVersionText: string = '';
  @State aiProfileOpen: boolean = false;
  @State aiProfilePrefillJson: string = '';
  @State settingsOpen: boolean = false;
  @State calibOpen: boolean = false;
  @State calibBeanId: string = '';
  @State calibVal: string = '';
  @State repurchaseOpen: boolean = false;
  @State repurchaseBeanId: string = '';
  @State repurchaseBeanName: string = '';
  @State repurchaseDate: string = '';
  @State repurchasePackG: string = '';
  @State repurchasePackPrice: string = '';
  @State repurchaseNote: string = '';
  @State detailId: string = '';
  @State previewPhotoUri: string = '';

  // 同步与提示
  @State toastMsg: string = '';
  @State nickInput: string = '';
  @State syncUrl: string = DEFAULT_SYNC_URL;
  @State syncToken: string = '';
  @State autoSync: boolean = true;
  @State machineHost: string = '';
  @StorageProp('oliwareMachineState') @Watch('onLiveMachineStateChange') liveMachineState: number = 0;
  @State machineProfileNames: string[] = [];
  @State aiBaseUrl: string = '';
  @State aiApiKey: string = '';
  @State aiModel: string = '';
  @State syncing: boolean = false;
  @State syncMsg: string = '';
  @State lastSyncAt: number = 0;

  private repo: Repo = new Repo();
  private analytics: DocAnalytics = emptyAnalytics();
  private editTargetShot: Shot | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private toastTimer: number = -1;
  private syncTimer: number = -1;
  private startupSyncTimer: number = -1;
  private autoBackfillTimer: number = -1;
  private autoBackfillBusy: boolean = false;
  private autoBackfillRetries: number = 0;
  private lastAutoBackfillAt: number = 0;
  private pageAlive: boolean = true;
  private docRev: number = 1;
  private lastSyncedRev: number = 0;
  private syncPending: boolean = false;
  private syncTokenDirty: boolean = false;
  private aiKeyDirty: boolean = false;
  private foldCb: ((status: display.FoldStatus) => void) | null = null;

  aboutToAppear(): void {
    this.pageAlive = true;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.ctx = ctx;
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.appVersionName = info.versionName || '2.0';
      this.appVersionCode = info.versionCode;
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      hilog.error(0x0C0F, TAG, 'read app version failed %{public}s', `${be.code}: ${be.message}`);
    }

    const loaded: AppDoc = this.repo.init(ctx);
    this.doc = normalizeDoc(loaded);
    this.normalizeModesAndTriggers(this.doc);
    // 首帧不承担全量序列化与 fsync：延迟写入，若期间有编辑会被 commitDoc 的立即保存合并掉。
    this.repo.saveDebounced(this.doc, 800, false);

    this.themeName = this.doc.theme || 'obsidian';
    syncSystemBarTheme(ctx, this.themeName);
    loadRestRules(ctx).then((rules: Record<string, RestRuleItem>) => {
      this.restRules = rules;
    });

    this.nickInput = this.doc.nickname || '';
    this.syncUrl = this.repo.getSetting('url', DEFAULT_SYNC_URL);
    this.syncToken = this.repo.getSetting('token', '');
    this.autoSync = this.repo.getBool('auto', true);
    this.machineHost = this.repo.getSetting('oliwareHost', '');
    this.aiBaseUrl = this.repo.getSetting('aiBaseUrl', '');
    this.aiModel = this.repo.getSetting('aiModel', 'deepseek-chat');
    this.hydrateAiKey(ctx);
    this.hydrateSyncToken(ctx);
    this.loadRecentBeanColors();

    this.rebuildAnalytics();
    this.defaultBeanFromLastShot();
    this.brewLoadRev = this.brewLoadRev + 1;

    if (this.autoSync && this.syncUrl.trim() !== '') {
      // 延后首轮同步：让上面的延迟落盘先完成，避免 sync 内部的 flushPendingSave 把全量写盘拉回首帧；
      // 期间若已手动同步过（lastSyncedRev 追上），这里直接跳过。
      this.startupSyncTimer = setTimeout(() => {
        this.startupSyncTimer = -1;
        if (this.docRev !== this.lastSyncedRev) {
          this.doSync(false);
        }
      }, 1200);
    }

    if (this.machineHost.trim() !== '') {
      this.scheduleAutoBackfillMachineShots(2200, false);
    }

    try {
      if (display.isFoldable()) {
        this.foldCb = (_status: display.FoldStatus) => {
          AppStorage.setOrCreate('foldRev', (AppStorage.get<number>('foldRev') || 0) + 1);
        };
        display.on('foldStatusChange', this.foldCb);
      }
    } catch (_e) {
      this.foldCb = null;
    }
  }

  onPageShow(): void {
    if (this.machineHost.trim() !== '') {
      this.scheduleAutoBackfillMachineShots(1200, false);
    }
  }

  aboutToDisappear(): void {
    this.pageAlive = false;
    this.repo.flushPendingSave();
    if (this.toastTimer !== -1) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
    if (this.syncTimer !== -1) {
      clearTimeout(this.syncTimer);
      this.syncTimer = -1;
    }
    if (this.startupSyncTimer !== -1) {
      clearTimeout(this.startupSyncTimer);
      this.startupSyncTimer = -1;
    }
    if (this.autoBackfillTimer !== -1) {
      clearTimeout(this.autoBackfillTimer);
      this.autoBackfillTimer = -1;
    }
    if (this.foldCb !== null) {
      try {
        display.off('foldStatusChange', this.foldCb);
      } catch (_e) {
        // ignore
      }
      this.foldCb = null;
    }
  }

  onBackPress(): boolean {
    if (this.previewPhotoUri !== '') {
      this.previewPhotoUri = '';
      return true;
    }
    if (this.detailId !== '') {
      this.detailId = '';
      return true;
    }
    if (this.beanPickerOpen) {
      this.beanPickerOpen = false;
      return true;
    }
    if (this.beanFormOpen) {
      this.beanFormOpen = false;
      return true;
    }
    if (this.repurchaseOpen) {
      this.repurchaseOpen = false;
      this.repurchaseBeanId = '';
      return true;
    }
    if (this.calibOpen) {
      this.calibOpen = false;
      this.calibBeanId = '';
      return true;
    }
    if (this.settingsOpen) {
      this.settingsOpen = false;
      return true;
    }
    if (this.tab !== 0) {
      this.tab = 0;
      return true;
    }
    return false;
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isWide(): boolean {
    return this.layoutWidth >= 600;
  }

  private chartWidth(): number {
    const available: number = this.layoutWidth > 0 ? this.layoutWidth - (this.isWide() ? 80 : 64) : 300;
    return Math.max(220, Math.min(this.isWide() ? 420 : 300, available));
  }

  /** AI Key 由系统 Asset Store 加密保存；首次升级时从旧 Preferences 值迁移。 */
  private async hydrateAiKey(ctx: common.Context): Promise<void> {
    try {
      const key: string = await loadAiApiKey(ctx);
      if (!this.aiKeyDirty && key !== '' && key !== this.aiApiKey) {
        this.aiApiKey = key;
      }
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(0x0C0F, TAG, 'load ai key failed %{public}s', `${be.code}: ${be.message}`);
    }
  }

  /** 同步口令由 Asset Store 加密保存；首次升级时从旧 Preferences 值迁移。 */
  private async hydrateSyncToken(ctx: common.Context): Promise<void> {
    try {
      const token: string = await loadSyncToken(ctx);
      if (!this.syncTokenDirty && token !== '' && token !== this.syncToken) {
        this.syncToken = token;
      } else if (!this.syncTokenDirty && token === '' && this.syncToken === '') {
        this.syncToken = '';
      }
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(0x0C0F, TAG, 'load sync token failed %{public}s', `${be.code}: ${be.message}`);
    }
  }

  private async persistSyncSettings(): Promise<void> {
    this.repo.setSetting('url', this.syncUrl.trim());
    this.syncTokenDirty = true;
    if (this.ctx === null) {
      return;
    }
    let res: SaveSecretResult = { ok: false, encrypted: false };
    try {
      res = await saveSyncToken(this.ctx, this.syncToken);
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(0x0C0F, TAG, 'save sync token failed %{public}s', `${be.code}: ${be.message}`);
    }
    if (!res.ok) {
      this.toast('保存同步口令失败，请重试');
    }
  }

  private async persistAiConfig(): Promise<void> {
    this.aiKeyDirty = true;
    this.aiBaseUrl = this.aiBaseUrl.trim();
    this.aiApiKey = this.aiApiKey.trim();
    this.aiModel = this.aiModel.trim() || 'deepseek-chat';
    this.repo.setSetting('aiBaseUrl', this.aiBaseUrl);
    this.repo.setSetting('aiModel', this.aiModel);
    if (this.ctx === null) {
      return;
    }
    let res: SaveSecretResult = { ok: false, encrypted: false };
    try {
      res = await saveAiApiKey(this.ctx, this.aiApiKey);
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(0x0C0F, TAG, 'save ai key failed %{public}s', `${be.code}: ${be.message}`);
    }
    if (!res.ok) {
      this.toast(this.aiApiKey === '' ? '清空 API Key 失败，请重试' : '保存 API Key 失败，请重试');
      return;
    }
    if (this.aiBaseUrl === '') {
      this.toast('已清空 AI 接口地址，将使用剪贴板模式');
    } else if (this.aiApiKey === '') {
      this.toast('AI 调参接口已保存（无 API Key，适用于本地/免鉴权接口）');
    } else if (res.encrypted) {
      this.toast('AI 调参接口已保存（Key 已加密存储，仅本机）');
    } else {
      this.toast('AI 调参接口已保存（本机明文存储，未随 NAS 同步）');
    }
  }

  private normalizeModesAndTriggers(d: AppDoc): void {
    const seen: string[] = [];
    d.modes = d.modes.map((m: string): string => normMode(m) || m).filter((m: string): boolean => {
      if (seen.indexOf(m) >= 0) {
        return false;
      }
      seen.push(m);
      return true;
    });
    d.shots.forEach((s: Shot) => {
      s.mode = normMode(s.mode);
      if (!Array.isArray(s.segs)) {
        s.segs = [];
      }
      s.segs.forEach((x: Seg) => {
        x.trig = normTrig(x.trig);
      });
    });
    d.beans.forEach((b: Bean) => {
      if (!b.baseline) {
        b.baseline = copySnapshot(DEFAULT_BASE);
      }
      b.baseline.mode = normMode(b.baseline.mode);
    });
  }

  private rebuildAnalytics(): void {
    this.analytics = buildDocAnalytics(this.doc);
    this.beanIdx = Math.min(Math.max(0, this.beanIdx), Math.max(0, this.doc.beans.length - 1));
    this.uiRev = this.uiRev + 1;
  }

  private defaultBeanFromLastShot(): void {
    if (this.doc.shots.length === 0 || this.doc.beans.length === 0) {
      return;
    }
    const latest: Shot = this.doc.shots[0];
    const bi: number = this.doc.beans.findIndex((b: Bean): boolean => b.id === latest.beanId);
    if (bi >= 0) {
      this.beanIdx = bi;
    }
  }

  private currentBean(): Bean | null {
    if (this.doc.beans.length === 0) {
      return null;
    }
    const i: number = Math.min(Math.max(0, this.beanIdx), this.doc.beans.length - 1);
    return this.doc.beans[i];
  }

  private async applySavedMachineProfile(host: string, selectIdx: number): Promise<void> {
    await new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), 450);
    });
    if (this.liveMachineState !== 0) {
      this.toast('方案已保存，咖啡机非待机状态，未自动切换');
    } else {
      const ok: boolean = await switchOliwareProfile(host, selectIdx);
      if (!ok) {
        this.toast('方案已保存，但自动切换未生效，请手动切换');
      }
    }
    AppStorage.setOrCreate<number>('oliwareProfileReloadRev', Date.now());
  }

  private onLiveMachineStateChange(): void {
    // 机器状态由 MachineLiveCard 写入 AppStorage，这里仅保持共享状态同步
  }

  private toast(msg: string): void {
    if (msg === '') {
      return;
    }
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2200 });
    } catch (_e) {
      this.toastMsg = msg;
      if (this.toastTimer !== -1) {
        clearTimeout(this.toastTimer);
      }
      this.toastTimer = setTimeout(() => {
        this.toastMsg = '';
        this.toastTimer = -1;
      }, 2200);
    }
  }

  /**
   * 提交数据修改：
   * - debounced=false 立即原子写盘（保存记录、保存豆子、删除等关键动作）
   * - debounced=true 合并连续输入防抖写盘（如敲击机器名称），不再在主线程反复全量 JSON 深拷贝。
   */
  private commitDoc(normalize: boolean, debounced: boolean = false, refreshAnalytics: boolean = true): void {
    this.docRev = this.docRev + 1;
    this.doc.updatedAt = Date.now();
    this.doc.exportedAt = new Date().toISOString();
    if (normalize) {
      this.normalizeModesAndTriggers(this.doc);
    }
    if (refreshAnalytics) {
      this.rebuildAnalytics();
    } else {
      // 只改机器名/昵称/主题等展示字段时，跳过 O(N) 聚合，仅驱动子组件刷新
      this.uiRev = this.uiRev + 1;
    }
    if (debounced) {
      this.repo.saveDebounced(this.doc);
    } else {
      const ok: boolean = this.repo.save(this.doc);
      if (!ok) {
        this.toast('保存失败：请检查存储空间');
      }
    }
    this.scheduleSync();
  }

  private scheduleSync(): void {
    if (!this.autoSync || this.syncUrl.trim() === '') {
      return;
    }
    if (this.docRev === this.lastSyncedRev) {
      return;
    }
    if (this.syncing) {
      this.syncPending = true;
      return;
    }
    if (this.syncTimer !== -1) {
      clearTimeout(this.syncTimer);
    }
    this.syncTimer = setTimeout(() => {
      this.syncTimer = -1;
      this.doSync(false);
    }, 2500);
  }

  private refreshMediaStats(): void {
    const st = this.repo.mediaStorageStats(this.doc);
    const mb = (bytes: number): string => bytes >= 1048576
      ? `${(bytes / 1048576).toFixed(1)} MB` : `${Math.max(0, Math.round(bytes / 1024))} KB`;
    let text: string = `${st.files} 个文件 · 共 ${mb(st.totalBytes)}`;
    if (st.orphanFiles > 0) {
      text += ` · 可清理 ${st.orphanFiles} 个（${mb(st.orphanBytes)}）`;
    }
    this.mediaStatsText = text;
  }

  private handleCleanupMedia(): void {
    if (this.syncing) {
      this.toast('同步进行中，请稍后再清理');
      return;
    }
    const st = this.repo.mediaStorageStats(this.doc);
    if (st.orphanFiles <= 0) {
      this.toast('没有可清理的未引用图片');
      this.refreshMediaStats();
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '清理未引用图片',
      message: `将删除 ${st.orphanFiles} 个未被任何豆子/记录引用的媒体文件，释放约 ${Math.max(1, Math.round(st.orphanBytes / 1024))} KB，不可恢复。`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '清理',
        fontColor: this.t().danger,
        action: () => {
          const res = this.repo.cleanupOrphanMedia(this.doc);
          this.refreshMediaStats();
          this.toast(res.removedFiles > 0
            ? `已清理 ${res.removedFiles} 个文件，释放 ${Math.max(1, Math.round(res.freedBytes / 1024))} KB`
            : '没有可清理的文件');
        }
      }
    });
  }

  private openSettingsSheet(): void {
    this.refreshMediaStats();
    if (this.ctx !== null) {
      const ctx: common.UIAbilityContext = this.ctx;
      loadRecentErrors(ctx).then((list: RecentError[]) => {
        this.recentErrorsText = formatRecentErrors(list);
      });
    }
    this.settingsOpen = true;
  }

  private async testSyncConnection(): Promise<void> {
    if (this.syncing) {
      return;
    }
    if (this.syncUrl.trim() === '') {
      this.toast('请先填写 NAS 同步地址');
      return;
    }
    this.syncing = true;
    this.syncMsg = '测试连接中…';
    const ver: ServerVersionOutcome = await this.repo.fetchServerVersion(this.syncUrl, this.syncToken);
    this.serverVersionText = ver.ok ? `服务端 v${ver.version}` : `服务端版本未知（${ver.message}）`;
    const peek: SyncOutcome = await this.repo.fetchRemoteSnapshot(this.syncUrl, this.syncToken);
    this.syncing = false;
    if (peek.ok) {
      if (peek.doc === null) {
        this.syncMsg = '';
        this.toast(`连接成功（${this.serverVersionText}）：服务器暂无同步数据`);
      } else {
        const d: Date = new Date(peek.doc.updatedAt || 0);
        const t: string = peek.doc.updatedAt > 0
          ? `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}` : '未知';
        this.syncMsg = '';
        this.toast(`连接成功（${this.serverVersionText}）：服务器有 ${peek.doc.beans.length} 豆 · ${peek.doc.shots.length} 杯 · 更新 ${t}`);
      }
    } else {
      this.syncMsg = '连接失败';
      this.toast(`连接失败：${peek.message}`);
      if (this.ctx !== null) {
        recordRecentError(this.ctx, '同步测试', peek.message);
      }
    }
  }

  private handleClearRecentErrors(): void {
    if (this.ctx !== null) {
      clearRecentErrors(this.ctx);
    }
    this.recentErrorsText = '';
    this.toast('已清空最近错误记录');
  }

  private fmtSyncTime(ms: number): string {
    if (!ms || ms <= 0) {
      return '未知';
    }
    const d: Date = new Date(ms);
    return `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  }

  private showSyncConflictDialog(remote: AppDoc): void {
    const localDoc = this.doc;
    const msg: string = `本机：${localDoc.beans.length} 豆 · ${localDoc.shots.length} 杯 · 更新 ${this.fmtSyncTime(localDoc.updatedAt)}\n` +
      `服务器：${remote.beans.length} 豆 · ${remote.shots.length} 杯 · 更新 ${this.fmtSyncTime(remote.updatedAt)}\n` +
      '两者都有新修改，请选择处理方式：';
    this.getUIContext().showActionSheet({
      title: '发现同步冲突',
      message: msg,
      autoCancel: true,
      sheets: [
        {
          title: '合并两者（推荐）',
          action: () => {
            this.performSync(false, 'merge', null);
          }
        },
        {
          title: '保留本机并覆盖服务器',
          action: () => {
            this.performSync(false, 'local', null);
          }
        },
        {
          title: '采用服务器数据（放弃本机改动）',
          action: () => {
            this.performSync(false, 'remote', remote);
          }
        }
      ]
    });
  }

  private async doSync(manual: boolean): Promise<void> {
    if (this.syncing) {
      this.syncPending = true;
      return;
    }
    const localDirty: boolean = this.docRev !== this.lastSyncedRev;
    // 手动同步且本机/服务器在上次同步后都可能有改动时，先预检远端，弹出冲突选择
    if (manual && localDirty && this.lastSyncAt > 0 &&
      (this.doc.beans.length > 0 || this.doc.shots.length > 0)) {
      this.syncing = true;
      this.syncMsg = '检查同步冲突…';
      const peek: SyncOutcome = await this.repo.fetchRemoteSnapshot(this.syncUrl, this.syncToken);
      this.syncing = false;
      if (peek.ok && peek.doc !== null && (peek.doc.beans.length > 0 || peek.doc.shots.length > 0) &&
        (peek.doc.updatedAt || 0) > this.lastSyncAt) {
        this.syncMsg = '';
        this.showSyncConflictDialog(peek.doc);
        return;
      }
      this.syncMsg = '';
    }
    await this.performSync(manual, 'merge', null);
  }

  private async performSync(manual: boolean, strategy: string, remoteDoc: AppDoc | null): Promise<void> {
    if (this.syncing) {
      this.syncPending = true;
      return;
    }
    this.syncing = true;
    this.syncPending = false;
    this.syncMsg = '同步中…';
    const startedRev: number = this.docRev;
    const localDirty: boolean = this.docRev !== this.lastSyncedRev;
    let out: SyncOutcome;
    if (strategy === 'remote' && remoteDoc !== null) {
      out = { ok: true, message: '已采用服务器数据', doc: remoteDoc };
    } else if (strategy === 'local') {
      out = await this.repo.pushOverwrite(this.doc, this.syncUrl, this.syncToken);
    } else {
      out = await this.repo.sync(this.doc, this.syncUrl, this.syncToken, localDirty);
    }
    const changedDuringSync: boolean = this.docRev !== startedRev;
    this.syncing = false;

    if (out.ok) {
      if (changedDuringSync) {
        // 本机在网络同步期间产生了更新编辑：不把旧快照写回磁盘，直接排队下一轮补同步
        hilog.info(0x0C0F, TAG, 'sync skipped overwrite rev=%{public}d start=%{public}d', this.docRev, startedRev);
        this.syncMsg = '有新修改，待同步';
      } else {
        if (out.doc !== null) {
          this.doc = out.doc;
          this.repo.save(this.doc);
          if (this.doc.theme && this.doc.theme !== this.themeName) {
            this.themeName = this.doc.theme;
            if (this.ctx !== null) {
              syncSystemBarTheme(this.ctx, this.themeName);
            }
          }
          this.nickInput = this.doc.nickname || '';
          this.rebuildAnalytics();
          if (this.ctx !== null) {
            syncScheduledReminders(this.ctx, this.doc.beans, this.restRules);
          }
        }
        this.lastSyncAt = Date.now();
        this.lastSyncedRev = this.docRev;
        this.syncMsg = '已同步';
        if (manual || strategy !== 'merge') {
          this.toast(out.message);
        }
      }
    } else {
      this.syncMsg = out.message;
      if (this.ctx !== null) {
        recordRecentError(this.ctx, '同步', out.message);
      }
      if (manual || strategy !== 'merge') {
        this.toast(out.message);
      }
    }

    if (this.syncPending || changedDuringSync) {
      this.syncPending = false;
      this.scheduleSync();
    }
  }

  private syncLabel(): string {
    if (this.syncing) {
      return '同步中';
    }
    if (this.syncMsg === '已同步') {
      const d: Date = new Date(this.lastSyncAt);
      return `已同步 ${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
    }
    if (this.syncMsg) {
      return this.syncMsg.length <= 12 ? this.syncMsg : '同步失败';
    }
    return this.autoSync ? '待同步' : '仅本机';
  }

  private loadRecentBeanColors(): void {
    try {
      const parsed: string[] = JSON.parse(this.repo.getSetting('recentBeanColors', '[]')) as string[];
      if (Array.isArray(parsed)) {
        const list: string[] = [];
        parsed.forEach((c: string) => {
          if (BEAN_COLORS.indexOf(c) >= 0 && list.indexOf(c) < 0) {
            list.push(c);
          }
        });
        this.recentBeanColors = list.slice(0, 5);
      }
    } catch (e) {
      this.recentBeanColors = [];
    }
  }

  private rememberBeanColor(c: string): void {
    if (c === '' || BEAN_COLORS.indexOf(c) < 0) {
      return;
    }
    const list: string[] = [c, ...this.recentBeanColors.filter((x: string): boolean => x !== c)].slice(0, 5);
    this.recentBeanColors = list;
    this.repo.setSetting('recentBeanColors', JSON.stringify(list));
  }

  // ---- 业务操作回调 ----

  private openNewBeanSheet(): void {
    this.beanPickerOpen = false;
    this.beanFormInitial = newBeanDraft(this.doc.beans.length > 0);
    this.beanFormInitRev = this.beanFormInitRev + 1;
    this.beanFormOpen = true;
  }

  private openEditBeanSheet(b: Bean): void {
    this.beanFormInitial = editBeanDraft(b);
    this.beanFormInitRev = this.beanFormInitRev + 1;
    this.beanFormOpen = true;
  }

  private handleSaveBeanDraft(draft: BeanDraft): void {
    const name: string = draft.name.trim();
    if (name === '') {
      this.toast('咖啡豆名称不能为空');
      return;
    }
    const isEdit: boolean = draft.editId !== '';
    const existing: Bean | undefined = isEdit
      ? this.doc.beans.find((x: Bean): boolean => x.id === draft.editId)
      : undefined;
    const saved: Bean = buildBeanFromDraft(draft, existing, this.currentBean());
    saved.img = this.repo.storeMediaRef(saved.img);

    if (isEdit && existing !== undefined) {
      const cur: Bean | null = this.currentBean();
      const profileChanged: boolean = (existing.defaultProfile || '') !== (saved.defaultProfile || '');
      this.doc.beans = this.doc.beans.map((x: Bean): Bean => x.id === saved.id ? saved : x);
      this.rememberBeanColor(draft.color);
      this.beanFormOpen = false;
      this.commitDoc(true, false);
      if (cur !== null && cur.id === saved.id && profileChanged) {
        this.editTargetShot = null;
        this.brewLoadRev = this.brewLoadRev + 1;
      }
      if (this.ctx !== null) {
        syncScheduledReminders(this.ctx, this.doc.beans, this.restRules, saved.id);
      }
      this.toast('咖啡豆档案已保存');
    } else {
      this.doc.beans = [...this.doc.beans, saved];
      this.beanIdx = this.doc.beans.length - 1;
      this.rememberBeanColor(draft.color);
      this.beanFormOpen = false;
      this.commitDoc(false, false);
      this.editTargetShot = null;
      this.brewLoadRev = this.brewLoadRev + 1;
      this.tab = 0;
      this.toast(`已建「${name}」· 养豆第 ${daysSince(saved.roastDate)} 天`);
    }
  }

  private handleRefreshBaseline(beanId: string, onUpdated: (b: Bean) => void): void {
    const b: Bean | undefined = this.doc.beans.find((x: Bean): boolean => x.id === beanId);
    if (b === undefined) {
      return;
    }
    const shots: Shot[] = this.analytics.shotsByBean.get(b.id) || [];
    const top: Shot | null = bestShotOf(shots);
    if (top === null) {
      this.toast('这支豆还没有记录，无法刷新基线');
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '刷新基线',
      message: `用「${b.name}」最满意的这杯（${iso(new Date(top.createdAt))} · ${top.star} 星）整杯参数替换现有基线？`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '替换',
        fontColor: this.t().brand,
        action: () => {
          b.baseline = snapshotFromShot(top);
          b.updatedAt = Date.now();
          this.commitDoc(false, false);
          onUpdated(b);
          this.toast(`已把「${b.name}」基线换成这杯`);
        }
      }
    });
  }

  private handleDeleteBean(b: Bean): void {
    const n: number = (this.analytics.shotsByBean.get(b.id) || []).length;
    const msg: string = n > 0
      ? `这支豆有 ${n} 杯记录。删除豆子后，这些记录会保留但归为「已删除豆子」。确定删除？`
      : `确定删除「${b.name}」？`;
    this.getUIContext().showAlertDialog({
      title: '删除豆子',
      message: msg,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除',
        fontColor: this.t().danger,
        action: () => {
          const prevCurrent: Bean | null = this.currentBean();
          const deletedCurrent: boolean = prevCurrent !== null && prevCurrent.id === b.id;
          this.doc.beans = this.doc.beans.filter((x: Bean): boolean => x.id !== b.id);
          this.doc.deleted = [...this.doc.deleted, { id: b.id, kind: 'bean', at: Date.now() }];
          if (!deletedCurrent && prevCurrent !== null) {
            const keepIdx: number = this.doc.beans.findIndex((x: Bean): boolean => x.id === prevCurrent.id);
            this.beanIdx = keepIdx >= 0 ? keepIdx : Math.max(0, Math.min(this.beanIdx, this.doc.beans.length - 1));
          } else {
            this.beanIdx = Math.max(0, Math.min(this.beanIdx, this.doc.beans.length - 1));
          }
          this.commitDoc(false, false);
          if (deletedCurrent) {
            this.editTargetShot = null;
            this.brewLoadRev = this.brewLoadRev + 1;
          }
          if (this.ctx !== null) {
            cancelBeanPeakReminder(this.ctx, b.id);
          }
          this.toast('已删除豆子');
        }
      }
    });
  }

  private handleSaveCalibration(): void {
    const b: Bean | undefined = this.doc.beans.find((x: Bean): boolean => x.id === this.calibBeanId);
    if (b === undefined) {
      this.calibOpen = false;
      this.calibBeanId = '';
      return;
    }
    const v: string = this.calibVal.trim();
    if (v !== '' && (isNaN(parseFloat(v)) || parseFloat(v) < 0)) {
      this.toast('请填一个有效克重');
      return;
    }
    b.packLeft = v;
    b.packLeftAt = v !== '' ? new Date().toISOString() : '';
    b.updatedAt = Date.now();
    syncActiveBatchFromBean(b);
    this.calibOpen = false;
    this.calibBeanId = '';
    this.commitDoc(false, false);
    this.toast(v ? '已按实际剩余校准用量' : '已取消校准');
  }

  private openRepurchaseSheet(b: Bean): void {
    this.repurchaseBeanId = b.id;
    this.repurchaseBeanName = b.name;
    this.repurchaseDate = todayIso();
    this.repurchasePackG = b.packG || '250';
    this.repurchasePackPrice = b.packPrice || '';
    this.repurchaseNote = '';
    this.repurchaseOpen = true;
  }

  private handleSaveRepurchase(): void {
    const b: Bean | undefined = this.doc.beans.find((x: Bean): boolean => x.id === this.repurchaseBeanId);
    if (b === undefined) {
      this.repurchaseOpen = false;
      this.repurchaseBeanId = '';
      return;
    }
    const dt: string = this.repurchaseDate.trim();
    if (dt === '') {
      this.toast('请填写新批次烘焙日期');
      return;
    }
    const pg: string = this.repurchasePackG.trim();
    if (pg !== '' && (isNaN(parseFloat(pg)) || parseFloat(pg) <= 0)) {
      this.toast('请填有效包装克重');
      return;
    }
    const updated: Bean = addBeanBatch(b, dt, pg, this.repurchasePackPrice.trim(), this.repurchaseNote.trim());
    this.doc.beans = this.doc.beans.map((x: Bean): Bean => x.id === updated.id ? updated : x);
    this.repurchaseOpen = false;
    this.repurchaseBeanId = '';
    this.commitDoc(false, false);
    this.toast(`已登记「${updated.name}」第 ${batchCountOf(updated)} 批`);
  }

  private handleSaveShot(shot: Shot, isNew: boolean): void {
    shot.photo = this.repo.storeMediaRef(shot.photo || '');
    if (isNew) {
      this.doc.shots = [shot, ...this.doc.shots];
    } else {
      this.doc.shots = this.doc.shots.map((s: Shot): Shot => s.id === shot.id ? shot : s);
    }
    this.editTargetShot = null;
    this.commitDoc(false, false);
    this.toast(isNew ? '已保存，随时可再记一杯' : '这杯的修改已保存');
  }

  private handleDeleteShot(r: Shot): void {
    this.getUIContext().showAlertDialog({
      title: '删除记录',
      message: '确定删除这杯记录？删除后会同步到 NAS，无法在本机直接恢复。',
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除',
        fontColor: this.t().danger,
        action: () => {
          if (r.machineShotFile && r.machineShotFile.trim() !== '') {
            this.rememberIgnoredMachineShot(r.machineShotFile.trim());
          }
          this.doc.shots = this.doc.shots.filter((s: Shot): boolean => s.id !== r.id);
          this.doc.deleted = [...this.doc.deleted, { id: r.id, kind: 'shot', at: Date.now() }];
          this.commitDoc(false, false);
          this.toast('已删除这杯');
        }
      }
    });
  }

  private handleClearShots(): void {
    this.getUIContext().showAlertDialog({
      title: '清空全部记录',
      message: `将清空 ${this.doc.shots.length} 杯记录，并同步到 NAS。此操作不可撤销。`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '确定清空',
        fontColor: this.t().danger,
        action: () => {
          const now: number = Date.now();
          this.doc.shots.forEach((s: Shot) => {
            this.doc.deleted.push({ id: s.id, kind: 'shot', at: now });
          });
          this.doc.shots = [];
          this.commitDoc(false, false);
          this.toast('已清空记录');
        }
      }
    });
  }

  private handleEditShot(r: Shot): void {
    const bi: number = this.doc.beans.findIndex((b: Bean): boolean => b.id === r.beanId);
    if (bi >= 0) {
      this.beanIdx = bi;
    }
    this.editTargetShot = r;
    this.brewLoadRev = this.brewLoadRev + 1;
    this.tab = 0;
    this.toast('已载入这杯，改完点「保存这杯的修改」');
  }

  private handleSetShotAsBaseline(r: Shot): void {
    const b: Bean | undefined = this.analytics.beanMap.get(r.beanId);
    if (b === undefined) {
      this.toast('这杯的豆子已删除，无法设为基线');
      return;
    }
    b.baseline = snapshotFromShot(r);
    b.updatedAt = Date.now();
    this.commitDoc(false, false);
    this.toast(`已把这杯设为「${b.name}」的基线`);
  }


  private async handleExportBackup(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const msg: string = await this.repo.exportBackup(this.ctx, this.doc);
    this.toast(msg);
  }

  private async handleBackupMachine(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    this.toast('正在从咖啡机读取方案与历史记录…');
    const msg: string = await exportOliwareMachineBackup(this.ctx, this.machineHost);
    this.toast(msg);
  }

  private async handleRestoreMachineProfiles(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const msg: string = await restoreOliwareProfiles(this.ctx, this.machineHost);
    this.toast(msg);
  }

  private async handleDiscoverMachine(): Promise<void> {
    this.toast('正在搜索局域网咖啡机…');
    const found: DiscoveredMachine | null = await discoverOliwareMachine();
    if (found === null) {
      this.toast('未发现 oliware.local，请确认咖啡机已连上同一 Wi-Fi');
      return;
    }
    this.machineHost = found.host;
    this.repo.setSetting('oliwareHost', found.host);
    this.toast(`已发现咖啡机：${found.host}`);
    this.scheduleAutoBackfillMachineShots(800, true);
  }

  private knownProfileNames(): string[] {
    const seen: Set<string> = new Set<string>();
    const list: string[] = [];
    this.machineProfileNames.forEach((name: string) => {
      const raw: string = name.trim();
      if (raw !== '' && !seen.has(raw)) {
        seen.add(raw);
        list.push(raw);
      }
    });
    this.doc.shots.forEach((s: Shot) => {
      const raw: string = shotProfileRaw(s);
      if (raw !== '' && !seen.has(raw)) {
        seen.add(raw);
        list.push(raw);
      }
    });
    return list;
  }

  private handleImportJsonText(text: string): boolean {
    const prevCurrent: Bean | null = this.currentBean();
    const out: SyncOutcome = this.repo.importSharedJsonText(text, this.doc);
    if (out.ok && out.doc !== null) {
      this.doc = out.doc;
      this.docRev = this.docRev + 1;
      if (this.doc.theme && this.doc.theme !== this.themeName) {
        this.themeName = this.doc.theme;
        if (this.ctx !== null) {
          syncSystemBarTheme(this.ctx, this.themeName);
        }
      }
      this.nickInput = this.doc.nickname || '';
      const keptIdx: number = prevCurrent !== null
        ? this.doc.beans.findIndex((b: Bean): boolean => b.id === prevCurrent.id)
        : -1;
      if (keptIdx >= 0) {
        this.beanIdx = keptIdx;
      }
      this.rebuildAnalytics();
      this.scheduleSync();
      if (out.message !== '') {
        this.toast(out.message);
      }
      return true;
    }
    if (out.message !== '') {
      this.toast(out.message);
    }
    return false;
  }

  private async handleExportSingleShot(shot: Shot): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const bean: Bean | null = this.analytics.beanMap.get(shot.beanId) || null;
    const payload: SingleShotExportDoc = buildSingleShotExport(shot, bean, shot.machine, this.doc.profileAliases);
    const datePart: string = iso(new Date(shot.createdAt));
    const msg: string = await this.repo.exportSingleShot(this.ctx, payload, `cuizhi-shot-${datePart}.json`);
    this.toast(msg);
  }

  private loadIgnoredMachineShots(): Set<string> {
    const raw: string = this.repo.getSetting('ignoredMachineShots', '');
    const set: Set<string> = new Set<string>();
    if (raw.trim() === '') {
      return set;
    }
    raw.split(',').forEach((part: string) => {
      const f: string = part.trim();
      if (f !== '') {
        set.add(f);
      }
    });
    return set;
  }

  private rememberIgnoredMachineShot(fname: string): void {
    const set: Set<string> = this.loadIgnoredMachineShots();
    set.add(fname);
    const list: string[] = [];
    set.forEach((v: string) => { list.push(v); });
    const trimmed: string[] = list.length > 200 ? list.slice(list.length - 200) : list;
    this.repo.setSetting('ignoredMachineShots', trimmed.join(','));
  }

  private scheduleAutoBackfillMachineShots(delayMs: number, force: boolean): void {
    if (!this.pageAlive || this.machineHost.trim() === '') {
      return;
    }
    if (this.autoBackfillTimer !== -1) {
      clearTimeout(this.autoBackfillTimer);
      this.autoBackfillTimer = -1;
    }
    this.autoBackfillTimer = setTimeout(() => {
      this.autoBackfillTimer = -1;
      this.autoBackfillMachineShots(force);
    }, delayMs);
  }

  private async autoBackfillMachineShots(force: boolean): Promise<void> {
    if (!this.pageAlive || this.autoBackfillBusy) {
      return;
    }
    const host: string = this.machineHost.trim();
    if (host === '') {
      return;
    }
    if (!force && Date.now() - this.lastAutoBackfillAt < 30000) {
      return;
    }
    if (this.syncing) {
      this.scheduleAutoBackfillMachineShots(2000, force);
      return;
    }
    // 机器正在萃取/收尾/放水/冲洗时不打扰固件 HTTP 接口，稍后重试
    const liveMachineState: number | undefined = AppStorage.get<number>('oliwareMachineState');
    if (liveMachineState !== undefined && liveMachineState !== 0) {
      if (this.autoBackfillRetries < 4) {
        this.autoBackfillRetries++;
        this.scheduleAutoBackfillMachineShots(5000, force);
      }
      return;
    }
    this.autoBackfillRetries = 0;
    this.autoBackfillBusy = true;
    try {
      const files: OliwareShotFile[] = await fetchOliwareShotList(host);
      if (!this.pageAlive) {
        return;
      }
      this.lastAutoBackfillAt = Date.now();
      if (files.length === 0) {
        return;
      }
      // 水位线：只自动补录上次检查之后的新记录；首次仅取最新 3 条，旧记录留给「记录」页手动补录
      const watermark: string = this.repo.getSetting('autoBackfillWatermark', '').trim();
      const firstRun: boolean = watermark === '';
      const candidates: OliwareShotFile[] = [];
      if (firstRun) {
        for (let i: number = 0; i < Math.min(3, files.length); i++) {
          candidates.push(files[i]);
        }
      } else {
        let foundWatermark: boolean = false;
        for (let i: number = 0; i < files.length; i++) {
          if (files[i].f === watermark) {
            foundWatermark = true;
            break;
          }
          candidates.push(files[i]);
          if (candidates.length >= AUTO_BACKFILL_LIMIT) {
            break;
          }
        }
        if (!foundWatermark) {
          candidates.length = 0;
          for (let i: number = 0; i < Math.min(3, files.length); i++) {
            candidates.push(files[i]);
          }
        }
      }
      if (candidates.length === 0) {
        return;
      }
      this.repo.setSetting('autoBackfillWatermark', files[0].f);
      const importedFiles: Set<string> = new Set<string>();
      for (let i: number = 0; i < this.doc.shots.length; i++) {
        const mf: string | undefined = this.doc.shots[i].machineShotFile;
        if (mf !== undefined && mf !== '') {
          importedFiles.add(mf);
        }
      }
      const ignoredFiles: Set<string> = this.loadIgnoredMachineShots();

      const tsMap: Map<string, number> = new Map<string, number>();
      let minValidTs: number = 0;
      let maxUndatedNo: number = 0;
      for (let i: number = 0; i < files.length; i++) {
        const item: OliwareShotFile = files[i];
        if (item.ts !== undefined && item.ts >= 1700000000) {
          tsMap.set(item.f, item.ts);
          if (minValidTs === 0 || item.ts < minValidTs) {
            minValidTs = item.ts;
          }
        } else {
          const no: number = item.no || parseInt(item.f, 10) || 0;
          if (no > maxUndatedNo) {
            maxUndatedNo = no;
          }
        }
      }
      const undatedAnchorSec: number = minValidTs > 0 ? (minValidTs - 86400) : Math.floor(Date.now() / 1000);

      const missing: OliwareShotFile[] = [];
      let taggedLiveCount: number = 0;
      for (let i: number = 0; i < candidates.length; i++) {
        const item: OliwareShotFile = candidates[i];
        if (importedFiles.has(item.f) || ignoredFiles.has(item.f)) {
          continue;
        }
        // 若该杯已通过实时 WebSocket 自动记录，按时间戳（±90s）与时长（±4s）关联文件名避免重复导入
        let matchedLive: boolean = false;
        if (item.ts !== undefined && item.ts >= 1700000000) {
          const itemMs: number = item.ts * 1000;
          for (let j: number = 0; j < this.doc.shots.length; j++) {
            const s: Shot = this.doc.shots[j];
            if (s.machineShotFile && s.machineShotFile !== '') {
              continue;
            }
            const sMs: number = new Date(s.createdAt).getTime();
            if (isNaN(sMs) || Math.abs(sMs - itemMs) > 90000) {
              continue;
            }
            const itemDur: number = item.dur || 0;
            const sDur: number = Number(s.time) || (s.screenProfile ? s.screenProfile.duration : 0) || 0;
            if (itemDur <= 0 || sDur <= 0 || Math.abs(sDur - itemDur) <= 4) {
              s.machineShotFile = item.f;
              importedFiles.add(item.f);
              taggedLiveCount++;
              matchedLive = true;
              break;
            }
          }
        }
        if (!matchedLive) {
          missing.push(item);
        }
      }

      if (missing.length === 0) {
        if (taggedLiveCount > 0 && this.pageAlive) {
          this.commitDoc(false, false, true);
        }
        return;
      }

      const imported: ParsedOliwareShot[] = [];
      const importLimit: number = Math.min(missing.length, AUTO_BACKFILL_LIMIT);
      for (let i: number = 0; i < importLimit; i++) {
        if (!this.pageAlive) {
          return;
        }
        const item: OliwareShotFile = missing[i];
        const parsed: ParsedOliwareShot | null = await fetchOliwareShotProfile(host, item.f);
        if (parsed !== null) {
          const ts: number | undefined = tsMap.get(item.f);
          if (ts !== undefined) {
            parsed.shotTs = ts;
          } else {
            const no: number = parsed.number || item.no || parseInt(item.f, 10) || 0;
            parsed.shotTs = undatedAnchorSec - Math.max(0, maxUndatedNo - no) * 60;
          }
          imported.push(parsed);
        }
      }

      // 首次自动补录只处理最近少量记录，明确提示更早记录可手动补录
      if (firstRun && files.length > 3 && this.pageAlive) {
        this.toast('已自动补录最近机内记录；更早记录可在「记录」页手动补录');
      }

      if (!this.pageAlive) {
        return;
      }
      if (imported.length > 0) {
        this.handleBatchImportMachineShots(imported, true);
      } else if (taggedLiveCount > 0) {
        this.commitDoc(false, false, true);
      }
    } catch (e) {
      hilog.warn(0x0C0F, TAG, 'autoBackfillMachineShots failed: %{public}s', `${e}`);
      if (this.ctx !== null) {
        recordRecentError(this.ctx, '自动补录', `${e}`);
      }
    } finally {
      this.autoBackfillBusy = false;
    }
  }

  private matchesLiveShot(p: ParsedOliwareShot): boolean {
    if (p.shotTs === undefined || p.shotTs < 1700000000) {
      return false;
    }
    const targetMs: number = p.shotTs * 1000;
    for (let i: number = 0; i < this.doc.shots.length; i++) {
      const s: Shot = this.doc.shots[i];
      if (s.machineShotFile && s.machineShotFile !== '') {
        continue;
      }
      const sMs: number = new Date(s.createdAt).getTime();
      if (isNaN(sMs) || Math.abs(sMs - targetMs) > 90000) {
        continue;
      }
      const sDur: number = Number(s.time) || (s.screenProfile ? s.screenProfile.duration : 0) || 0;
      if (p.durationSec <= 0 || sDur <= 0 || Math.abs(sDur - p.durationSec) <= 4) {
        return true;
      }
    }
    return false;
  }

  private handleBatchImportMachineShots(imported: ParsedOliwareShot[], isAuto: boolean = false): void {
    const curBean: Bean | null = this.currentBean();
    const beanId: string = curBean !== null ? curBean.id : '';
    const activeBatch: BeanBatch | null = curBean !== null ? activeBatchOf(curBean) : null;
    const nowMs: number = Date.now();
    const existingFiles: Set<string> = new Set<string>();
    for (let i: number = 0; i < this.doc.shots.length; i++) {
      const mf: string | undefined = this.doc.shots[i].machineShotFile;
      if (mf !== undefined && mf !== '') {
        existingFiles.add(mf);
      }
    }
    const ignoredFiles: Set<string> = this.loadIgnoredMachineShots();
    const created: Shot[] = [];
    let skipped: number = 0;
    imported.forEach((p: ParsedOliwareShot, i: number) => {
      const srcFile: string = (p.sourceFile || '').trim();
      if (srcFile !== '' && (existingFiles.has(srcFile) || ignoredFiles.has(srcFile))) {
        skipped++;
        return;
      }
      if (this.matchesLiveShot(p)) {
        if (srcFile !== '') {
          existingFiles.add(srcFile);
        }
        skipped++;
        return;
      }
      if (srcFile !== '') {
        existingFiles.add(srcFile);
      }
      const zhName: string = dispProfileName(p.profileName, this.doc.profileAliases);
      const createdIso: string = (p.shotTs !== undefined && p.shotTs >= 1700000000)
        ? new Date(p.shotTs * 1000).toISOString()
        : new Date(nowMs - i * 1000).toISOString();
      const s: Shot = {
        id: uuid(),
        createdAt: createdIso,
        schema: this.doc.schema,
        beanId: beanId,
        batchId: activeBatch !== null ? activeBatch.id : undefined,
        presetId: this.doc.presetId,
        dose: curBean !== null && curBean.baseline.dose ? curBean.baseline.dose : '18',
        grind: curBean !== null ? curBean.baseline.grind : '',
        temp: p.tempC > 0 ? `${p.tempC}` : (curBean !== null ? curBean.baseline.temp : '93'),
        yield: p.weightG > 0 ? p.weightG.toFixed(1) : '',
        time: `${p.durationSec}`,
        mode: inferModeFromProfile(p.profileName),
        pressure: p.peakBar > 0 ? `${p.peakBar}` : '9',
        curve: p.profileName || '',
        pre: p.preinfSec > 0 ? `时间:${p.preinfSec}s` : '无',
        ramp: '中',
        rpm: '',
        grindNote: '',
        misc: '',
        segs: [],
        segKind: 'pressure',
        opMode: '预设分段',
        taste: [],
        star: 0,
        sensory: zeroSensory(),
        defects: [],
        note: `机内补录 #${p.number}（${zhName}）`,
        tasters: [],
        machine: { espresso: this.doc.machine.espresso, grinder: this.doc.machine.grinder },
        beanAge: curBean !== null && curBean.roastDate ? ageOn(curBean.roastDate, createdIso) : 0,
        screenProfile: p.profile,
        machineShotFile: p.sourceFile,
        updatedAt: nowMs
      };
      created.push(s);
    });
    if (created.length === 0) {
      if (!isAuto) {
        this.toast(skipped > 0 ? '所选机内记录已导入或已忽略，无需重复补录' : '没有可补录的机内记录');
      }
      return;
    }
    this.doc.shots = [...created, ...this.doc.shots].sort(
      (a: Shot, b: Shot) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime()
    );
    this.commitDoc(false, false, true);
    const skipPart: string = skipped > 0 ? `（跳过 ${skipped} 条重复）` : '';
    this.toast(isAuto ? `已自动补录 ${created.length} 条机内萃取记录${skipPart}` : `已批量补录 ${created.length} 条机内萃取记录${skipPart}`);
  }

  private findCompareProfileFor(target: Shot): ScreenProfile | null {
    const list: Shot[] = this.analytics.shotsByBean.get(target.beanId || '_none') || [];
    const idx: number = list.findIndex((s: Shot): boolean => s.id === target.id);
    if (idx >= 0) {
      for (let i: number = idx + 1; i < list.length; i++) {
        if (list[i].screenProfile !== undefined && (list[i].screenProfile as ScreenProfile).samples.length >= 2) {
          return list[i].screenProfile as ScreenProfile;
        }
      }
    }
    const best: Shot | undefined = this.analytics.bestByBean.get(target.beanId || '_none');
    if (best !== undefined && best.id !== target.id && best.screenProfile !== undefined &&
      best.screenProfile.samples.length >= 2) {
      return best.screenProfile;
    }
    return null;
  }

  private findCompareLabelFor(target: Shot): string {
    const list: Shot[] = this.analytics.shotsByBean.get(target.beanId || '_none') || [];
    const idx: number = list.findIndex((s: Shot): boolean => s.id === target.id);
    if (idx >= 0) {
      for (let i: number = idx + 1; i < list.length; i++) {
        if (list[i].screenProfile !== undefined && (list[i].screenProfile as ScreenProfile).samples.length >= 2) {
          return '上一杯';
        }
      }
    }
    return '最佳杯';
  }

  private async handleImportBackup(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const prevCurrent: Bean | null = this.currentBean();
    const out: SyncOutcome = await this.repo.importBackup(this.ctx, this.doc);
    if (out.ok && out.doc !== null) {
      this.doc = out.doc;
      this.docRev = this.docRev + 1;
      if (this.doc.theme) {
        this.themeName = this.doc.theme;
        syncSystemBarTheme(this.ctx, this.themeName);
      }
      this.nickInput = this.doc.nickname || '';
      const keptIdx: number = prevCurrent !== null
        ? this.doc.beans.findIndex((b: Bean): boolean => b.id === prevCurrent.id)
        : -1;
      if (keptIdx >= 0) {
        this.beanIdx = keptIdx;
      }
      this.rebuildAnalytics();
      if (prevCurrent === null && this.doc.beans.length > 0 || (prevCurrent !== null && keptIdx < 0)) {
        this.editTargetShot = null;
        this.brewLoadRev = this.brewLoadRev + 1;
      }
      this.scheduleSync();
    }
    if (out.message !== '') {
      this.toast(out.message);
    }
  }

  private lastPreString(): string {
    for (let i = 0; i < this.doc.shots.length; i++) {
      if (this.doc.shots[i].pre) {
        return this.doc.shots[i].pre;
      }
    }
    return '';
  }

  private detailShot(): Shot | null {
    if (this.detailId === '') {
      return null;
    }
    const found: Shot | undefined = this.doc.shots.find((s: Shot): boolean => s.id === this.detailId);
    return found !== undefined ? found : null;
  }

  // ---- 半模态 Builders ----

  @Builder
  beanPickerSheetBuilder() {
    BeanPickerSheet({
      beans: this.doc.beans,
      recentIds: this.analytics.recentBeanIds,
      currentBeanId: this.currentBean() !== null ? (this.currentBean() as Bean).id : '',
      themeName: this.themeName,
      isWide: this.isWide(),
      getUsage: (b: Bean): Usage => {
        const u: Usage | undefined = this.analytics.usageByBean.get(b.id);
        return u !== undefined ? u : beanUsage(b, []);
      },
      getLatestShot: (beanId: string): Shot | undefined => {
        const list: Shot[] | undefined = this.analytics.shotsByBean.get(beanId);
        return list !== undefined && list.length > 0 ? list[0] : undefined;
      },
      onSelectBean: (b: Bean) => {
        const idx: number = this.doc.beans.findIndex((x: Bean): boolean => x.id === b.id);
        if (idx >= 0) {
          this.beanIdx = idx;
          this.beanPickerOpen = false;
          this.editTargetShot = null;
          this.brewLoadRev = this.brewLoadRev + 1;
          this.toast(`已切到「${b.name}」，已填入本豆基线`);
        }
      },
      onNewBean: () => this.openNewBeanSheet(),
      onClose: () => { this.beanPickerOpen = false; }
    })
  }

  @Builder
  aiProfileSheetBuilder() {
    ProfileEditorSheet({
      themeName: this.themeName,
      machineHost: this.machineHost,
      machineState: this.liveMachineState,
      profile: null,
      fallbackTemp: 93,
      prefillJson: this.aiProfilePrefillJson,
      onClose: () => {
        this.aiProfileOpen = false;
        this.aiProfilePrefillJson = '';
      },
      onSaved: (selectIdx: number, toastMsg: string) => {
        this.aiProfileOpen = false;
        this.aiProfilePrefillJson = '';
        this.tab = 0;
        this.toast(toastMsg);
        const host: string = this.machineHost.trim();
        if (selectIdx >= 0 && host !== '') {
          this.applySavedMachineProfile(host, selectIdx);
        } else {
          AppStorage.setOrCreate<number>('oliwareProfileReloadRev', Date.now());
        }
      },
      onToast: (msg: string) => this.toast(msg)
    })
  }

  @Builder
  beanFormSheetBuilder() {
    BeanFormSheet({
      initRev: this.beanFormInitRev,
      initialDraft: this.beanFormInitial,
      themeName: this.themeName,
      isWide: this.isWide(),
      allBeans: this.doc.beans,
      restRules: this.restRules,
      modes: this.doc.modes,
      recentBeanColors: this.recentBeanColors,
      knownProfiles: this.knownProfileNames(),
      profileAliases: this.doc.profileAliases || {},
      getCurrentBean: (): Bean | null => this.currentBean(),
      storeMedia: (u: string): string => this.repo.storeMediaRef(u),
      onSaveDraft: (draft: BeanDraft) => this.handleSaveBeanDraft(draft),
      onRefreshBaseline: (beanId: string, onUpdated: (b: Bean) => void) => this.handleRefreshBaseline(beanId, onUpdated),
      onRepurchaseBean: (b: Bean) => {
        this.beanFormOpen = false;
        this.openRepurchaseSheet(b);
      },
      onClose: () => { this.beanFormOpen = false; },
      onToast: (m: string) => this.toast(m)
    })
  }

  @Builder
  settingsSheetBuilder() {
    SettingsSheet({
      themeName: this.themeName,
      syncing: this.syncing,
      syncStatusText: this.syncMsg !== '' ? this.syncLabel() : '',
      syncOk: this.syncMsg === '已同步',
      appVersionName: this.appVersionName,
      appVersionCode: this.appVersionCode,
      profileAliases: this.doc.profileAliases || {},
      knownProfiles: this.knownProfileNames(),
      mediaStatsText: this.mediaStatsText,
      onCleanupMedia: () => this.handleCleanupMedia(),
      serverVersionText: this.serverVersionText,
      recentErrorsText: this.recentErrorsText,
      onClearErrors: () => this.handleClearRecentErrors(),
      syncUrl: $syncUrl,
      syncToken: $syncToken,
      autoSync: $autoSync,
      nickInput: $nickInput,
      machineHost: $machineHost,
      aiBaseUrl: $aiBaseUrl,
      aiApiKey: $aiApiKey,
      aiModel: $aiModel,
      onSaveProfileAliases: (aliases: Record<string, string>) => {
        this.doc.profileAliases = sanitizeProfileAliases(aliases);
        this.commitDoc(false, false, false);
        this.toast('方案中文名称映射表已保存');
      },
      onSaveMachineHost: () => {
        const cleaned: string = this.machineHost.trim();
        this.machineHost = cleaned;
        this.repo.setSetting('oliwareHost', cleaned);
        if (cleaned !== '') {
          this.scheduleAutoBackfillMachineShots(800, true);
        }
        this.toast(cleaned !== '' ? '已保存咖啡机地址' : '已关闭咖啡机直连');
      },
      onDiscoverMachine: () => this.handleDiscoverMachine(),
      onSaveAiConfig: () => { this.persistAiConfig(); },
      onToggleAutoSync: (on: boolean) => {
        this.autoSync = on;
        this.repo.setSetting('auto', on);
        this.persistSyncSettings();
      },
      onSyncNow: () => {
        this.persistSyncSettings();
        this.doSync(true);
      },
      onTestSync: () => { this.testSyncConnection(); },
      onExportBackup: () => this.handleExportBackup(),
      onImportBackup: () => this.handleImportBackup(),
      onBackupMachine: () => this.handleBackupMachine(),
      onRestoreMachineProfiles: () => this.handleRestoreMachineProfiles(),
      onToast: (m: string) => this.toast(m),
      onSaveNickname: () => {
        this.doc.nickname = this.nickInput.trim().slice(0, 16);
        this.commitDoc(false, false, false);
        this.toast('昵称已保存');
      },
      onClose: () => { this.settingsOpen = false; }
    })
  }

  @Builder
  calibSheetBuilder() {
    Column() {
      Text('记录实际剩余').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
      Text('这包豆实际还剩多少克？填了就以此为校准点反推已用量，留空保存可取消校准。')
        .tinyText(this.t().muted).margin({ top: 6 })
      TextInput({ text: this.calibVal, placeholder: '如 86' })
        .placeholderFont({ size: 13 })
        .type(InputType.NUMBER_DECIMAL)
        .height(42).fontSize(15)
        .fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(9)
        .margin({ top: 12 })
        .onChange((v: string) => { this.calibVal = v; })
      Row({ space: 10 }) {
        Button('保存校准')
          .layoutWeight(1).height(42).fontSize(14)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
          .onClick(() => this.handleSaveCalibration())
        Button('取消')
          .softBtn(this.t().soft, this.t().muted, this.t().line)
          .height(42).width(88)
          .onClick(() => {
            this.calibOpen = false;
            this.calibBeanId = '';
          })
      }
      .width('100%').margin({ top: 14 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 24 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.t().card)
  }

  @Builder
  repurchaseSheetBuilder() {
    Column() {
      Text(`登记复购新批次 · ${this.repurchaseBeanName}`)
        .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
      Text('在同一豆卡下新建购买批次：自动归档上一批、重置本包余量并切回「正在喝」，原有冲煮记录与基线均完整保留。')
        .tinyText(this.t().muted).margin({ top: 6 })
      Text('烘焙日期（YYYY-MM-DD）').tinyText(this.t().muted).margin({ top: 12 })
      TextInput({ text: this.repurchaseDate, placeholder: '如 2026-12-24' })
        .placeholderFont({ size: 13 })
        .height(40).fontSize(14)
        .fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(9)
        .margin({ top: 4 })
        .onChange((v: string) => { this.repurchaseDate = v; })
      Row({ space: 10 }) {
        Column() {
          Text('包装克重 (g)').tinyText(this.t().muted)
          TextInput({ text: this.repurchasePackG, placeholder: '250' })
            .placeholderFont({ size: 13 })
            .type(InputType.NUMBER_DECIMAL)
            .height(40).fontSize(14)
            .fontColor(this.t().ink).placeholderColor(this.t().faint)
            .backgroundColor(this.t().field).borderRadius(9)
            .margin({ top: 4 })
            .onChange((v: string) => { this.repurchasePackG = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Column() {
          Text('价格 (元)').tinyText(this.t().muted)
          TextInput({ text: this.repurchasePackPrice, placeholder: '选填' })
            .placeholderFont({ size: 13 })
            .type(InputType.NUMBER_DECIMAL)
            .height(40).fontSize(14)
            .fontColor(this.t().ink).placeholderColor(this.t().faint)
            .backgroundColor(this.t().field).borderRadius(9)
            .margin({ top: 4 })
            .onChange((v: string) => { this.repurchasePackPrice = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').margin({ top: 10 })
      Text('批次备注（选填）').tinyText(this.t().muted).margin({ top: 10 })
      TextInput({ text: this.repurchaseNote, placeholder: '如 双十二活动 / 换了新产季' })
        .placeholderFont({ size: 13 })
        .height(40).fontSize(14)
        .fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(9)
        .margin({ top: 4 })
        .onChange((v: string) => { this.repurchaseNote = v; })
      Row({ space: 10 }) {
        Button('保存新批次')
          .layoutWeight(1).height(44).fontSize(14)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(22)
          .onClick(() => this.handleSaveRepurchase())
        Button('取消')
          .softBtn(this.t().soft, this.t().muted, this.t().line)
          .height(44).width(88).borderRadius(22).fontSize(14)
          .onClick(() => {
            this.repurchaseOpen = false;
            this.repurchaseBeanId = '';
          })
      }
      .width('100%').margin({ top: 14 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 24 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.t().card)
  }

  // ---- 顶栏与导航（参考 Oliware 原型：细线分隔 + 香槟金选中条） ----

  @Builder
  header() {
    Row() {
      Row({ space: this.isWide() ? 10 : 6 }) {
        Text('豆迹').fontSize(this.isWide() ? 20 : 18).fontWeight(FontWeight.Bold).fontColor(this.t().ink).letterSpacing(0.8)
        if (this.isWide()) {
          Row().width(1).height(14).backgroundColor(this.t().line)
          Row({ space: 5 }) {
            Text('ESPRESSO LOG').fontSize(10).fontColor(this.t().muted).letterSpacing(1.2)
            Text(`v${this.appVersionName}`).fontSize(10).fontColor(this.t().faint)
          }
          .alignItems(VerticalAlign.Center)
        } else {
          Text(`v${this.appVersionName}`).fontSize(10).fontColor(this.t().faint)
        }
      }
      .alignItems(VerticalAlign.Center)
      Blank()
      Row({ space: 8 }) {
        Text(this.syncLabel())
          .fontSize(12)
          .fontColor(this.syncing ? this.t().warn : (this.syncMsg === '已同步' ? this.t().ok : this.t().muted))
          .height(32).padding({ left: 12, right: 12 })
          .textAlign(TextAlign.Center)
          .backgroundColor(this.syncMsg === '已同步' ? this.t().okbg : this.t().field)
          .border({ width: 1, color: this.syncMsg === '已同步' ? this.t().okline : this.t().line })
          .borderRadius(16)
          .onClick(() => this.doSync(true))
        Row() {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(22)
            .fontColor([this.t().ink])
        }
        .width(40).height(40)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.t().field)
        .border({ width: 1, color: this.t().line })
        .borderRadius(20)
        .onClick(() => this.openSettingsSheet())
      }
    }
    .width('100%')
    .padding({ left: this.isWide() ? 22 : 16, right: this.isWide() ? 18 : 14, top: 10, bottom: 10 })
    .backgroundColor(this.t().screen)
    .border({ width: { bottom: 1 }, color: this.t().line })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }

  @Builder
  navRail() {
    Column() {
      Column() {
        Image($r('app.media.coffee_drop'))
          .width(16).height(20)
          .objectFit(ImageFit.Contain)
      }
      .width(34).height(34)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(17).backgroundColor(this.t().soft)
      .border({ width: 1, color: this.t().line })
      .margin({ top: 10, bottom: 14 })
      this.railItem(0, $r('sys.symbol.cup'), $r('sys.symbol.cup_fill'), '萃取')
      this.railItem(1, $r('sys.symbol.leaf'), $r('sys.symbol.leaf_fill'), '豆仓')
      this.railItem(2, $r('sys.symbol.doc_text'), $r('sys.symbol.doc_text_fill'), '记录')
      this.railItem(3, $r('sys.symbol.histogram'), $r('sys.symbol.histogram_fill'), '看板')
    }
    .width(56).height('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 6 })
    .backgroundColor(this.t().screen)
    .border({ width: { right: 1 }, color: this.t().line })
  }

  @Builder
  railItem(idx: number, iconRes: Resource, activeIconRes: Resource, label: string) {
    Column({ space: 3 }) {
      SymbolGlyph(this.tab === idx ? activeIconRes : iconRes)
        .fontSize(21)
        .fontColor([this.tab === idx ? this.t().onBrand : this.t().muted])
      Text(label).fontSize(10).fontWeight(this.tab === idx ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.tab === idx ? this.t().onBrand : this.t().muted)
    }
    .width(44).height(48).justifyContent(FlexAlign.Center).borderRadius(12)
    .backgroundColor(this.tab === idx ? this.t().brand : Color.Transparent)
    .margin({ bottom: 6 })
    .onClick(() => { this.tab = idx; })
  }

  @Builder
  tabBar() {
    Row() {
      this.tabItem(0, $r('sys.symbol.cup'), $r('sys.symbol.cup_fill'), '萃取')
      this.tabItem(1, $r('sys.symbol.leaf'), $r('sys.symbol.leaf_fill'), '豆仓')
      this.tabItem(2, $r('sys.symbol.doc_text'), $r('sys.symbol.doc_text_fill'), '记录')
      this.tabItem(3, $r('sys.symbol.histogram'), $r('sys.symbol.histogram_fill'), '看板')
    }
    .width('100%').height(60)
    .backgroundColor(this.t().screen)
    .border({ width: { top: 1 }, color: this.t().line })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  tabItem(idx: number, iconRes: Resource, activeIconRes: Resource, label: string) {
    Column() {
      Row()
        .width(24).height(2.5).borderRadius(2)
        .backgroundColor(this.tab === idx ? this.t().brand : Color.Transparent)
        .margin({ bottom: 4 })
      SymbolGlyph(this.tab === idx ? activeIconRes : iconRes)
        .fontSize(22)
        .fontColor([this.tab === idx ? this.t().brand : this.t().faint])
      Text(label).fontSize(11).fontWeight(this.tab === idx ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.tab === idx ? this.t().ink : this.t().faint).margin({ top: 2 })
    }
    .layoutWeight(1).height('100%').justifyContent(FlexAlign.Start)
    .padding({ top: 0, bottom: 6 })
    .onClick(() => { this.tab = idx; })
  }

  @Builder
  pageContent() {
    Stack({ alignContent: Alignment.TopStart }) {
      // BrewTab 常驻并通过 visibility 显隐，切换 Tab 时不断开蓝牙秤也不丢半填表单
      Column() {
        BrewTab({
          loadRev: this.brewLoadRev,
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          active: this.tab === 0,
          layoutWidth: this.layoutWidth,
          chartWidth: this.chartWidth(),
          beansCount: this.doc.beans.length,
          hasCurrentBean: this.currentBean() !== null,
          currentBeanName: this.currentBean() !== null ? (this.currentBean() as Bean).name : '',
          currentBeanRoast: this.currentBean() !== null ? (this.currentBean() as Bean).roast : '中烘',
          currentBeanRoastDate: this.currentBean() !== null ? (this.currentBean() as Bean).roastDate : '',
          currentBeanRestMin: this.currentBean() !== null ? effectiveRestWindow(this.currentBean() as Bean, this.restRules).min : -1,
          currentBeanRestMax: this.currentBean() !== null ? effectiveRestWindow(this.currentBean() as Bean, this.restRules).max : -1,
          currentBeanRestTip: this.currentBean() !== null ? effectiveRestWindow(this.currentBean() as Bean, this.restRules).tip : '',
          currentBeanImg: this.currentBean() !== null ? (this.currentBean() as Bean).img : '',
          currentBeanShotCount: this.currentBean() !== null
            ? (this.analytics.shotsByBean.get((this.currentBean() as Bean).id) || []).length : 0,
          currentBeanDefaultProfile: this.currentBean() !== null
            ? ((this.currentBean() as Bean).defaultProfile || '') : '',
          presetId: this.doc.presetId,
          espressoName: this.doc.machine.espresso,
          grinderName: this.doc.machine.grinder,
          schema: this.doc.schema,
          modes: this.doc.modes,
          customTags: this.doc.customTags,
          machineHost: this.machineHost,
          profileAliases: this.doc.profileAliases || {},
          onOpenSettings: () => this.openSettingsSheet(),
          getCurrentBean: (): Bean | null => this.currentBean(),
          getBeanShots: (beanId: string): Shot[] => this.analytics.shotsByBean.get(beanId) || [],
          getEditTarget: (): Shot | null => this.editTargetShot,
          getLastPreString: (): string => this.lastPreString(),
          storeMedia: (u: string): string => this.repo.storeMediaRef(u),
          onOpenBeanPicker: () => { this.beanPickerOpen = true; },
          onOpenNewBean: () => this.openNewBeanSheet(),
          onAddCustomTag: (w: string): boolean => {
            let exists: boolean = COMMON_TASTE.indexOf(w) >= 0;
            FLAVORS.forEach((g) => {
              if (g.w.indexOf(w) >= 0) {
                exists = true;
              }
            });
            if (exists || this.doc.customTags.indexOf(w) >= 0) {
              this.toast('这个词已存在');
              return false;
            }
            this.doc.customTags = [...this.doc.customTags, w];
            this.commitDoc(false, false, false);
            this.toast(`已添加「${w}」，下次会自动出现`);
            return true;
          },
          onRememberTaster: (who: string) => {
            if (who !== '家人' && who !== '自己' && this.doc.tasterNames.indexOf(who) < 0) {
              this.doc.tasterNames = [...this.doc.tasterNames, who];
              this.commitDoc(false, true, false);
            }
          },
          onSaveShot: (shot: Shot, isNew: boolean) => this.handleSaveShot(shot, isNew),
          onMachineProfilesLoaded: (profiles: OliwareProfileItem[]) => {
            this.machineProfileNames = profiles
              .map((p: OliwareProfileItem): string => p.name.trim())
              .filter((n: string): boolean => n !== '');
          },
          onPreviewPhoto: (uri: string) => { this.previewPhotoUri = uri; },
          onToast: (m: string) => this.toast(m)
        })
      }
      .width('100%')
      .height('100%')
      .visibility(this.tab === 0 ? Visibility.Visible : Visibility.None)

      if (this.tab === 1) {
        BeansTab({
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          allBeans: this.doc.beans,
          stock: this.analytics.stockSummary,
          originText: this.analytics.originSummary,
          weekShotsCount: this.analytics.weekShotsCount,
          weekUsageG: this.analytics.weekUsageG,
          weekSeries: this.analytics.weekSeries,
          weekRows: this.analytics.weekUsageRows,
          allUsageRows: this.analytics.allBeanUsageRows,
          totalStatsText: this.analytics.totalStatsText,
          shotsCount: this.doc.shots.length,
          presetId: this.doc.presetId,
          espressoName: this.doc.machine.espresso,
          grinderName: this.doc.machine.grinder,
          modes: this.doc.modes,
          restRules: this.restRules,
          profileAliases: this.doc.profileAliases || {},
          onRestRulesChanged: (rules: Record<string, RestRuleItem>) => {
            this.restRules = rules;
            this.uiRev = this.uiRev + 1;
            if (this.ctx !== null) {
              syncScheduledReminders(this.ctx, this.doc.beans, rules);
            }
          },
          getUsage: (b: Bean): Usage => {
            const u: Usage | undefined = this.analytics.usageByBean.get(b.id);
            return u !== undefined ? u : beanUsage(b, []);
          },
          onNewBean: () => this.openNewBeanSheet(),
          onEditBean: (b: Bean) => this.openEditBeanSheet(b),
          onCalibrateBean: (b: Bean) => {
            this.calibBeanId = b.id;
            this.calibVal = b.packLeft || '';
            this.calibOpen = true;
          },
          onRepurchaseBean: (b: Bean) => this.openRepurchaseSheet(b),
          onDeleteBean: (b: Bean) => this.handleDeleteBean(b),
          onSelectPreset: (id: string) => {
            this.doc.presetId = id;
            this.doc.modes = presetOf(id).modes.slice();
            this.doc.machine = { espresso: presetOf(id).machine, grinder: presetOf(id).grinder };
            this.commitDoc(false, false);
          },
          onChangeMachine: (esp: string, grd: string) => {
            this.doc.machine = { espresso: esp, grinder: grd };
            this.commitDoc(false, true, false);
          },
          onAddMode: (m: string) => {
            if (this.doc.modes.indexOf(m) >= 0) {
              this.toast('这个模式已存在');
              return;
            }
            this.doc.modes = [...this.doc.modes, m];
            this.commitDoc(false, false, false);
          },
          onDeleteMode: (m: string) => {
            if (this.doc.modes.length <= 1) {
              this.toast('至少保留一个模式');
              return;
            }
            this.doc.modes = this.doc.modes.filter((x: string): boolean => x !== m);
            this.commitDoc(false, false, false);
          }
        })
      } else if (this.tab === 2) {
        LogTab({
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          chartWidth: this.chartWidth(),
          beans: this.doc.beans,
          modes: this.doc.modes,
          cmpBase: this.doc.cmpBase,
          totalShotsCount: this.doc.shots.length,
          machineHost: this.machineHost,
          profileAliases: this.doc.profileAliases || {},
          getAllShots: (): Shot[] => this.doc.shots,
          getBeanName: (beanId: string): string => {
            const b: Bean | undefined = this.analytics.beanMap.get(beanId);
            return b !== undefined ? b.name : '已删除豆子';
          },
          getShotDiff: (r: Shot): string => {
            const map: Map<string, string> = this.doc.cmpBase === 'base'
              ? this.analytics.diffBaseByShot
              : this.analytics.diffPrevByShot;
            return map.get(r.id) || (this.doc.cmpBase === 'base' ? '与基线相同' : '同豆首杯 / 复刻');
          },
          onChangeCmpBase: (base: string) => {
            this.doc.cmpBase = base;
            this.commitDoc(false, true, true);
          },
          onOpenDetail: (id: string) => { this.detailId = id; },
          onEditShot: (r: Shot) => this.handleEditShot(r),
          onSetBaseline: (r: Shot) => this.handleSetShotAsBaseline(r),
          onDeleteShot: (r: Shot) => this.handleDeleteShot(r),
          onClearShots: () => this.handleClearShots(),
          onBatchImportShots: (list: ParsedOliwareShot[]) => this.handleBatchImportMachineShots(list),
          onImportJsonText: (text: string): boolean => this.handleImportJsonText(text),
          onImportJsonFile: () => this.handleImportBackup(),
          onToast: (m: string) => this.toast(m)
        })
      } else if (this.tab === 3) {
        BoardTab({
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          beans: this.doc.beans,
          shots: this.doc.shots,
          profileAliases: this.doc.profileAliases || {},
          shotsCount: this.doc.shots.length,
          avgStarText: this.analytics.avgStarText,
          totalStatsText: this.analytics.totalStatsText,
          sensoryAvg: this.analytics.sensoryAvg,
          sensoryCount: this.analytics.sensoryCount,
          topTastes: this.analytics.topTastes,
          curveCount: this.analytics.curveCount,
          stablePct: this.analytics.stablePct,
          channelingCount: this.analytics.channelingCount,
          avgFirstDripSec: this.analytics.avgFirstDripSec,
          avgLiquidFlow: this.analytics.avgLiquidFlow,
          getBestShot: (beanId: string): Shot | undefined => this.analytics.bestByBean.get(beanId),
          getBeanShots: (beanId: string): Shot[] => this.analytics.shotsByBean.get(beanId) || [],
          onOpenDetail: (shotId: string) => { this.detailId = shotId; }
        })
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.isWide()) {
        Row() {
          this.navRail()
          Column() {
            this.header()
            Column() {
              this.pageContent()
            }
            .width('100%')
            .constraintSize({ maxWidth: 1080 })
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%').height('100%').layoutWeight(1)
        }
        .width('100%').height('100%').backgroundColor(this.t().bg)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      } else {
        Column() {
          this.header()
          this.pageContent()
          this.tabBar()
        }
        .width('100%').height('100%').backgroundColor(this.t().bg)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }

      // 4 个独立挂载点分别绑定原生 bindSheet，支持下拉关闭、键盘避让与宽屏居中模态
      Column().width(0).height(0)
        .bindSheet($$this.beanPickerOpen, this.beanPickerSheetBuilder(), {
          width: this.isWide() ? 636 : '100%',
          height: this.isWide() ? '89%' : SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.beanPickerOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.aiProfileOpen, this.aiProfileSheetBuilder(), {
          width: this.isWide() ? 636 : '100%',
          height: this.isWide() ? '89%' : SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().bg,
          onDisappear: () => {
            this.aiProfileOpen = false;
            this.aiProfilePrefillJson = '';
          }
        })

      Column().width(0).height(0)
        .bindSheet($$this.beanFormOpen, this.beanFormSheetBuilder(), {
          width: this.isWide() ? 636 : '100%',
          height: this.isWide() ? '89%' : SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.beanFormOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.settingsOpen, this.settingsSheetBuilder(), {
          width: this.isWide() ? 636 : '100%',
          height: this.isWide() ? '89%' : SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.settingsOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.calibOpen, this.calibSheetBuilder(), {
          width: this.isWide() ? 640 : '100%',
          height: SheetSize.FIT_CONTENT,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => {
            this.calibOpen = false;
            this.calibBeanId = '';
          }
        })

      Column().width(0).height(0)
        .bindSheet($$this.repurchaseOpen, this.repurchaseSheetBuilder(), {
          width: this.isWide() ? 640 : '100%',
          height: SheetSize.FIT_CONTENT,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => {
            this.repurchaseOpen = false;
            this.repurchaseBeanId = '';
          }
        })

      if (this.detailShot() !== null) {
        ShareCardOverlay({
          shot: this.detailShot() as Shot,
          beanName: this.analytics.beanMap.get((this.detailShot() as Shot).beanId)?.name || '已删除豆子',
          beanRoast: this.analytics.beanMap.get((this.detailShot() as Shot).beanId)?.roast || '—',
          beanRoastDate: this.analytics.beanMap.get((this.detailShot() as Shot).beanId)?.roastDate || '',
          nickname: this.doc.nickname,
          themeName: this.themeName,
          isWide: this.isWide(),
          chartWidth: this.chartWidth(),
          compareProfile: this.findCompareProfileFor(this.detailShot() as Shot),
          compareLabel: this.findCompareLabelFor(this.detailShot() as Shot),
          aiBaseUrl: this.aiBaseUrl,
          aiApiKey: this.aiApiKey,
          aiModel: this.aiModel,
          profileAliases: this.doc.profileAliases || {},
          onExportSingleShot: (s: Shot) => this.handleExportSingleShot(s),
          onApplyAiProfile: (jsonText: string) => {
            this.aiProfilePrefillJson = jsonText;
            this.detailId = '';
            this.aiProfileOpen = true;
          },
          getBeanObj: (): Bean | null => {
            const ds: Shot | null = this.detailShot();
            if (ds === null) return null;
            return this.analytics.beanMap.get(ds.beanId) || null;
          },
          getSameBeanShots: (): Shot[] => {
            const ds: Shot | null = this.detailShot();
            if (ds === null) return [];
            return this.analytics.shotsByBean.get(ds.beanId || '_none') || [];
          },
          onClose: () => { this.detailId = ''; },
          onPreviewPhoto: (uri: string) => { this.previewPhotoUri = uri; },
          onAppendNote: (shotId: string, extraText: string) => {
            this.doc.shots = this.doc.shots.map((s: Shot): Shot => {
              if (s.id !== shotId) return s;
              s.note = s.note ? `${s.note}\n${extraText}` : extraText;
              s.updatedAt = Date.now();
              return s;
            });
            this.commitDoc(false, false, false);
          },
          onProfileUpdated: (shotId: string, profile: ScreenProfile) => {
            this.doc.shots = this.doc.shots.map((s: Shot): Shot => {
              if (s.id !== shotId) {
                return s;
              }
              s.time = `${profile.duration}`;
              s.screenProfile = profile;
              s.updatedAt = Date.now();
              return s;
            });
            this.commitDoc(false, false);
          },
          onToast: (m: string) => this.toast(m)
        })
      }

      if (this.previewPhotoUri !== '') {
        Column() {
          Row() {
            Text('关闭').fontSize(14).fontColor('#FFFFFF')
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .onClick(() => { this.previewPhotoUri = ''; })
            Blank()
            Text('咖啡机屏幕').fontSize(13).fontColor('#FFFFFF')
          }
          .width('100%')
          Image(this.previewPhotoUri)
            .width('100%').layoutWeight(1).objectFit(ImageFit.Contain)
            .onClick(() => { this.previewPhotoUri = ''; })
        }
        .width('100%').height('100%')
        .padding({ left: 8, right: 8, top: 12, bottom: 12 })
        .backgroundColor('#000000')
      }

      if (this.toastMsg !== '') {
        Column() {
          Text(this.toastMsg)
            .fontSize(13).fontColor('#FFFFFF')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .backgroundColor('#CC1B2733')
            .borderRadius(20).maxLines(2)
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .padding({ bottom: this.isWide() ? 28 : 92 })
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldArea: Area, newArea: Area) => {
      const w: Length = newArea.width;
      if (typeof w === 'number' && Math.abs(this.layoutWidth - w) > 1) {
        this.layoutWidth = w;
      }
    })
  }
}

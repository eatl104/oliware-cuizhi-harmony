/**
 * 「萃志」主页面协调器：
 * - 管理 AppDoc、Repo（图档分离存储、防抖落盘、ETag 同步、本地备份导入导出）与 O(N) DocAnalytics 预计算；
 * - 响应窄屏底部导航 / 宽屏侧栏导航切换；
 * - 使用原生 bindSheet 半模态承载选豆器、咖啡豆表单、设置面板与余量校准，动态联动系统状态栏主题色。
 */
import { bundleManager, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { syncSystemBarTheme } from '../entryability/EntryAbility';
import { DEFAULT_SYNC_URL, Repo, SyncOutcome } from '../data/Repo';
import {
  AppDoc, Bean, BEAN_COLORS, COMMON_TASTE, DEFAULT_BASE, FLAVORS, newDoc,
  ScreenProfile, Seg, Shot, Theme, themeOf
} from '../model/Model';
import {
  beanUsage, bestShotOf, buildDocAnalytics, copySnapshot, daysSince, DocAnalytics,
  emptyAnalytics, iso, normMode, normTrig, normalizeDoc, pad2, presetOf, snapshotFromShot, Usage
} from '../model/Logic';
import { BeanDraft, buildBeanFromDraft, editBeanDraft, newBeanDraft } from '../model/BeanDraft';
import { BrewTab } from '../components/BrewTab';
import { BeansTab } from '../components/BeansTab';
import { LogTab } from '../components/LogTab';
import { BoardTab } from '../components/BoardTab';
import { BeanFormSheet } from '../components/BeanFormSheet';
import { BeanPickerSheet } from '../components/BeanPickerSheet';
import { SettingsSheet } from '../components/SettingsSheet';
import { ShareCardOverlay } from '../components/ShareCardOverlay';

const TAG: string = 'CuizhiIndex';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(8)
  .border({ width: 1, color: line })
}

@Entry
@Component
struct Index {
  @State doc: AppDoc = newDoc();
  @State uiRev: number = 1;
  @State tab: number = 0;
  @State themeName: string = 'classic';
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
  @State settingsOpen: boolean = false;
  @State calibOpen: boolean = false;
  @State calibBeanId: string = '';
  @State calibVal: string = '';
  @State detailId: string = '';
  @State previewPhotoUri: string = '';

  // 同步与提示
  @State toastMsg: string = '';
  @State nickInput: string = '';
  @State syncUrl: string = DEFAULT_SYNC_URL;
  @State syncToken: string = '';
  @State autoSync: boolean = true;
  @State syncing: boolean = false;
  @State syncMsg: string = '';
  @State lastSyncAt: number = 0;

  private repo: Repo = new Repo();
  private analytics: DocAnalytics = emptyAnalytics();
  private editTargetShot: Shot | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private toastTimer: number = -1;
  private syncTimer: number = -1;
  private docRev: number = 0;
  private syncPending: boolean = false;

  aboutToAppear(): void {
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
    this.repo.save(this.doc);

    this.themeName = this.doc.theme || 'classic';
    syncSystemBarTheme(ctx, this.themeName);

    this.nickInput = this.doc.nickname || '';
    this.syncUrl = this.repo.getSetting('url', DEFAULT_SYNC_URL);
    this.syncToken = this.repo.getSetting('token', '');
    this.autoSync = this.repo.getBool('auto', true);
    this.loadRecentBeanColors();

    this.rebuildAnalytics();
    this.defaultBeanFromLastShot();
    this.brewLoadRev = this.brewLoadRev + 1;

    if (this.autoSync) {
      this.doSync(false);
    }
  }

  aboutToDisappear(): void {
    this.repo.flushPendingSave();
    if (this.toastTimer !== -1) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
    if (this.syncTimer !== -1) {
      clearTimeout(this.syncTimer);
      this.syncTimer = -1;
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

  private toast(msg: string): void {
    if (msg === '') {
      return;
    }
    this.toastMsg = msg;
    if (this.toastTimer !== -1) {
      clearTimeout(this.toastTimer);
    }
    this.toastTimer = setTimeout(() => {
      this.toastMsg = '';
      this.toastTimer = -1;
    }, 2200);
  }

  /**
   * 提交数据修改：
   * - debounced=false 立即原子写盘（保存记录、保存豆子、删除等关键动作）
   * - debounced=true 合并连续输入防抖写盘（如敲击机器名称），不再在主线程反复全量 JSON 深拷贝。
   */
  private commitDoc(normalize: boolean, debounced: boolean = false): void {
    this.docRev = this.docRev + 1;
    this.doc.updatedAt = Date.now();
    this.doc.exportedAt = new Date().toISOString();
    if (normalize) {
      this.normalizeModesAndTriggers(this.doc);
    }
    this.rebuildAnalytics();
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
    if (!this.autoSync) {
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

  private async doSync(manual: boolean): Promise<void> {
    if (this.syncing) {
      this.syncPending = true;
      return;
    }
    this.syncing = true;
    this.syncPending = false;
    this.syncMsg = '同步中…';
    const startedRev: number = this.docRev;
    const out: SyncOutcome = await this.repo.sync(this.doc, this.syncUrl, this.syncToken);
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
        }
        this.lastSyncAt = Date.now();
        this.syncMsg = '已同步';
        if (manual) {
          this.toast(out.message);
        }
      }
    } else {
      this.syncMsg = out.message;
      if (manual) {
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
      this.doc.beans = this.doc.beans.map((x: Bean): Bean => x.id === saved.id ? saved : x);
      this.rememberBeanColor(draft.color);
      this.beanFormOpen = false;
      this.commitDoc(true, false);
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
    this.calibOpen = false;
    this.calibBeanId = '';
    this.commitDoc(false, false);
    this.toast(v ? '已按实际剩余校准用量' : '已取消校准');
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

  private handleSetTheme(name: string): void {
    this.themeName = name;
    this.doc.theme = name;
    if (this.ctx !== null) {
      syncSystemBarTheme(this.ctx, name);
    }
    this.commitDoc(false, false);
  }

  private async handleExportBackup(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const msg: string = await this.repo.exportBackup(this.ctx, this.doc);
    this.toast(msg);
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
  beanFormSheetBuilder() {
    BeanFormSheet({
      initRev: this.beanFormInitRev,
      initialDraft: this.beanFormInitial,
      themeName: this.themeName,
      isWide: this.isWide(),
      allBeans: this.doc.beans,
      modes: this.doc.modes,
      recentBeanColors: this.recentBeanColors,
      getCurrentBean: (): Bean | null => this.currentBean(),
      storeMedia: (u: string): string => this.repo.storeMediaRef(u),
      onSaveDraft: (draft: BeanDraft) => this.handleSaveBeanDraft(draft),
      onRefreshBaseline: (beanId: string, onUpdated: (b: Bean) => void) => this.handleRefreshBaseline(beanId, onUpdated),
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
      syncUrl: $syncUrl,
      syncToken: $syncToken,
      autoSync: $autoSync,
      nickInput: $nickInput,
      onSelectTheme: (n: string) => this.handleSetTheme(n),
      onToggleAutoSync: (on: boolean) => {
        this.autoSync = on;
        this.repo.setSetting('auto', on);
        this.repo.setSetting('url', this.syncUrl.trim());
        this.repo.setSetting('token', this.syncToken.trim());
      },
      onSyncNow: () => {
        this.repo.setSetting('url', this.syncUrl.trim());
        this.repo.setSetting('token', this.syncToken.trim());
        this.doSync(true);
      },
      onExportBackup: () => this.handleExportBackup(),
      onImportBackup: () => this.handleImportBackup(),
      onSaveNickname: () => {
        this.doc.nickname = this.nickInput.trim().slice(0, 16);
        this.commitDoc(false, false);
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
        .type(InputType.NUMBER_DECIMAL)
        .height(42).fontSize(15)
        .backgroundColor(this.t().field).borderRadius(9)
        .margin({ top: 12 })
        .onChange((v: string) => { this.calibVal = v; })
      Row({ space: 10 }) {
        Button('保存校准')
          .layoutWeight(1).height(42).fontSize(14)
          .fontColor('#FFFFFF').backgroundColor(this.t().brand).borderRadius(10)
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

  // ---- 顶栏与导航 ----

  @Builder
  header() {
    Row() {
      Column() {
        Text('萃志').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
        Row({ space: 5 }) {
          Text('ESPRESSO LOG').fontSize(9).fontColor(this.t().faint).letterSpacing(1.2)
          Text(`v${this.appVersionName}`).fontSize(9).fontColor(this.t().faint).opacity(0.8)
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      Row({ space: 6 }) {
        Text(this.syncLabel())
          .fontSize(11)
          .fontColor(this.syncing ? this.t().warn : (this.syncMsg === '已同步' ? this.t().ok : this.t().muted))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.t().soft)
          .borderRadius(10)
          .onClick(() => this.doSync(true))
        Text('◐')
          .fontSize(20).fontColor(this.t().muted).padding(6)
          .onClick(() => { this.settingsOpen = true; })
      }
    }
    .width('100%')
    .padding({ left: this.isWide() ? 22 : 14, right: this.isWide() ? 18 : 10, top: 8, bottom: 8 })
    .backgroundColor(this.t().screen)
    .border({ width: { bottom: 1 }, color: this.t().line })
  }

  @Builder
  navRail() {
    Column() {
      Text('萃').fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
        .width(52).height(52).textAlign(TextAlign.Center)
        .borderRadius(17).backgroundColor(this.t().soft)
        .margin({ top: 10, bottom: 18 })
      this.railItem(0, '✎', '记一杯')
      this.railItem(1, '◉', '豆仓')
      this.railItem(2, '☰', '记录')
      this.railItem(3, '▤', '看板')
      Blank()
      Text('◐').fontSize(20).fontColor(this.t().muted)
        .width(56).height(56).textAlign(TextAlign.Center).borderRadius(16)
        .onClick(() => { this.settingsOpen = true; })
        .margin({ bottom: 12 })
    }
    .width(92).height('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 8 })
    .backgroundColor(this.t().screen)
    .border({ width: { right: 1 }, color: this.t().line })
  }

  @Builder
  railItem(idx: number, icon: string, label: string) {
    Column({ space: 3 }) {
      Text(icon).fontSize(18).fontColor(this.tab === idx ? '#FFFFFF' : this.t().muted)
      Text(label).fontSize(10.5).fontColor(this.tab === idx ? '#FFFFFF' : this.t().muted)
    }
    .width(68).height(64).justifyContent(FlexAlign.Center).borderRadius(18)
    .backgroundColor(this.tab === idx ? this.t().brand : Color.Transparent)
    .margin({ bottom: 6 })
    .onClick(() => { this.tab = idx; })
  }

  @Builder
  tabBar() {
    Row() {
      this.tabItem(0, '✎', '记一杯')
      this.tabItem(1, '◉', '豆仓')
      this.tabItem(2, '☰', '记录')
      this.tabItem(3, '▤', '看板')
    }
    .width('100%').height(56)
    .backgroundColor(this.t().screen)
    .border({ width: { top: 1 }, color: this.t().line })
  }

  @Builder
  tabItem(idx: number, icon: string, label: string) {
    Column() {
      Text(icon).fontSize(17).fontColor(this.tab === idx ? this.t().brand : this.t().faint)
      Text(label).fontSize(10.5).fontColor(this.tab === idx ? this.t().brand : this.t().faint).margin({ top: 2 })
    }
    .layoutWeight(1).height('100%').justifyContent(FlexAlign.Center)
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
          chartWidth: this.chartWidth(),
          beansCount: this.doc.beans.length,
          hasCurrentBean: this.currentBean() !== null,
          currentBeanName: this.currentBean() !== null ? (this.currentBean() as Bean).name : '',
          currentBeanRoast: this.currentBean() !== null ? (this.currentBean() as Bean).roast : '中烘',
          currentBeanRoastDate: this.currentBean() !== null ? (this.currentBean() as Bean).roastDate : '',
          currentBeanImg: this.currentBean() !== null ? (this.currentBean() as Bean).img : '',
          currentBeanShotCount: this.currentBean() !== null
            ? (this.analytics.shotsByBean.get((this.currentBean() as Bean).id) || []).length : 0,
          presetId: this.doc.presetId,
          cmpBase: this.doc.cmpBase,
          espressoName: this.doc.machine.espresso,
          grinderName: this.doc.machine.grinder,
          schema: this.doc.schema,
          modes: this.doc.modes,
          customTags: this.doc.customTags,
          getCurrentBean: (): Bean | null => this.currentBean(),
          getBeanShots: (beanId: string): Shot[] => this.analytics.shotsByBean.get(beanId) || [],
          getEditTarget: (): Shot | null => this.editTargetShot,
          getLastPreString: (): string => this.lastPreString(),
          storeMedia: (u: string): string => this.repo.storeMediaRef(u),
          onOpenBeanPicker: () => { this.beanPickerOpen = true; },
          onOpenNewBean: () => this.openNewBeanSheet(),
          onChangeCmpBase: (base: string) => {
            this.doc.cmpBase = base;
            this.commitDoc(false, true);
          },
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
            this.commitDoc(false, false);
            this.toast(`已添加「${w}」，下次会自动出现`);
            return true;
          },
          onRememberTaster: (who: string) => {
            if (who !== '家人' && who !== '自己' && this.doc.tasterNames.indexOf(who) < 0) {
              this.doc.tasterNames = [...this.doc.tasterNames, who];
              this.commitDoc(false, true);
            }
          },
          onSaveShot: (shot: Shot, isNew: boolean) => this.handleSaveShot(shot, isNew),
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
          onDeleteBean: (b: Bean) => this.handleDeleteBean(b),
          onSelectPreset: (id: string) => {
            this.doc.presetId = id;
            this.doc.modes = presetOf(id).modes.slice();
            this.doc.machine = { espresso: presetOf(id).machine, grinder: presetOf(id).grinder };
            this.commitDoc(false, false);
          },
          onChangeMachine: (esp: string, grd: string) => {
            this.doc.machine = { espresso: esp, grinder: grd };
            this.commitDoc(false, true);
          },
          onAddMode: (m: string) => {
            if (this.doc.modes.indexOf(m) >= 0) {
              this.toast('这个模式已存在');
              return;
            }
            this.doc.modes = [...this.doc.modes, m];
            this.commitDoc(false, false);
          },
          onDeleteMode: (m: string) => {
            if (this.doc.modes.length <= 1) {
              this.toast('至少保留一个模式');
              return;
            }
            this.doc.modes = this.doc.modes.filter((x: string): boolean => x !== m);
            this.commitDoc(false, false);
          }
        })
      } else if (this.tab === 2) {
        LogTab({
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          beans: this.doc.beans,
          modes: this.doc.modes,
          cmpBase: this.doc.cmpBase,
          totalShotsCount: this.doc.shots.length,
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
            this.commitDoc(false, true);
          },
          onOpenDetail: (id: string) => { this.detailId = id; },
          onEditShot: (r: Shot) => this.handleEditShot(r),
          onSetBaseline: (r: Shot) => this.handleSetShotAsBaseline(r),
          onDeleteShot: (r: Shot) => this.handleDeleteShot(r),
          onClearShots: () => this.handleClearShots()
        })
      } else if (this.tab === 3) {
        BoardTab({
          rev: this.uiRev,
          themeName: this.themeName,
          isWide: this.isWide(),
          beans: this.doc.beans,
          shotsCount: this.doc.shots.length,
          avgStarText: this.analytics.avgStarText,
          totalStatsText: this.analytics.totalStatsText,
          sensoryAvg: this.analytics.sensoryAvg,
          sensoryCount: this.analytics.sensoryCount,
          topTastes: this.analytics.topTastes,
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
            .constraintSize({ maxWidth: 1180 })
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%').height('100%').layoutWeight(1)
        }
        .width('100%').height('100%').backgroundColor(this.t().bg)
      } else {
        Column() {
          this.header()
          this.pageContent()
          this.tabBar()
        }
        .width('100%').height('100%').backgroundColor(this.t().bg)
      }

      // 4 个独立挂载点分别绑定原生 bindSheet，支持下拉关闭、键盘避让与宽屏居中模态
      Column().width(0).height(0)
        .bindSheet($$this.beanPickerOpen, this.beanPickerSheetBuilder(), {
          height: SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.beanPickerOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.beanFormOpen, this.beanFormSheetBuilder(), {
          height: SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.beanFormOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.settingsOpen, this.settingsSheetBuilder(), {
          height: SheetSize.LARGE,
          dragBar: true,
          showClose: false,
          preferType: SheetType.CENTER,
          backgroundColor: this.t().card,
          onDisappear: () => { this.settingsOpen = false; }
        })

      Column().width(0).height(0)
        .bindSheet($$this.calibOpen, this.calibSheetBuilder(), {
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
          onClose: () => { this.detailId = ''; },
          onPreviewPhoto: (uri: string) => { this.previewPhotoUri = uri; },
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

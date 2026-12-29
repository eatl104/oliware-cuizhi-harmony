/**
 * 「记录」Tab 组件（对齐网页版曜石金风格）：
 * - 顶部圆角胶囊工具条（同步 / 导入 / 筛选 / 清空）；
 * - 机内 .bin 批量同步面板与单条/整包 JSON 粘贴/文件导入面板；
 * - 紧凑卡片布局：左侧状态色条 + 豆名/文件名、右侧冰蓝液重与金色星级、方案中文名与通道徽标、4 列指标条、单行胶囊操作栏。
 */
import { Bean, LogFilter, Sensory, Shot, Taster, Theme, themeOf } from '../model/Model';
import {
  analyzeScreenProfile, CurveAnalytics, derive, filteredShots, pad2,
  ParsedOliwareShot, sensoryStr, shotProfileLabel, starStr
} from '../model/Logic';
import { ShotDataSource } from '../model/ShotDataSource';
import { ScreenProfileSection } from './CurveCharts';
import { fetchOliwareShotList, fetchOliwareShotProfile, OliwareShotFile } from '../data/OliwareClient';

@Extend(Column)
function cardBox(bg: string, line: string) {
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(14)
  .backgroundColor(bg)
  .borderRadius(16)
  .border({ width: 1, color: line })
  .margin({ bottom: 10 })
}

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(12)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function pillBtn(bg: string, ink: string, line: string) {
  .type(ButtonType.Normal)
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .border({ width: 1, color: line, radius: 10 })
  .borderRadius(10)
  .padding({ left: 11, right: 11 })
}

@Component
export struct LogTab {
  @Prop @Watch('reloadShots') rev: number = 0;
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 300;
  @Prop beans: Bean[] = [];
  @Prop modes: string[] = [];
  @Prop cmpBase: string = 'prev';
  @Prop totalShotsCount: number = 0;
  @Prop machineHost: string = '';
  @Prop profileAliases: Record<string, string> = {};

  getAllShots: () => Shot[] = (): Shot[] => [];
  getBeanName: (beanId: string) => string = (): string => '未关联豆卡';
  getShotDiff: (r: Shot) => string = (): string => '';
  onChangeCmpBase: (base: string) => void = () => {};
  onOpenDetail: (id: string) => void = () => {};
  onEditShot: (r: Shot) => void = () => {};
  onSetBaseline: (r: Shot) => void = () => {};
  onDeleteShot: (r: Shot) => void = () => {};
  onClearShots: () => void = () => {};
  onBatchImportShots: (list: ParsedOliwareShot[]) => void = () => {};
  onImportJsonText: (text: string) => boolean = (): boolean => false;
  onImportJsonFile: () => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State fBean: string = 'all';
  @State fStar: number = 0;
  @State fModeF: string = 'all';
  @State lfTime: string = 'all';
  @State fFrom: string = '';
  @State fTo: string = '';
  @State fKw: string = '';
  @State visibleCount: number = 0;
  @State clearArmed: boolean = false;
  @State filterOpen: boolean = false;
  @State syncPanelOpen: boolean = false;
  @State importPanelOpen: boolean = false;
  @State importJsonInput: string = '';
  @State syncLoading: boolean = false;
  @State machineShotFiles: OliwareShotFile[] = [];
  @State selectedFiles: string[] = [];
  @State selectedShotId: string = '';
  @State visibleShots: Shot[] = [];
  @State detailPaneW: number = 320;

  private shotSource: ShotDataSource = new ShotDataSource();
  private clearTimerId: number = -1;
  private searchTimer: number = -1;

  aboutToAppear(): void {
    this.reloadShots();
  }

  aboutToDisappear(): void {
    if (this.clearTimerId !== -1) {
      clearTimeout(this.clearTimerId);
      this.clearTimerId = -1;
    }
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isDarkTheme(): boolean {
    return this.themeName === 'obsidian' || this.themeName === 'dark';
  }

  private currentFilter(): LogFilter {
    return {
      bean: this.fBean,
      star: this.fStar,
      mode: this.fModeF,
      kw: this.fKw,
      time: this.lfTime,
      from: this.fFrom,
      to: this.fTo
    };
  }

  private reloadShots(): void {
    // 直接刷新（筛选控件/rev 变化）时取消待执行的搜索防抖，避免同一轮过滤跑两次
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const list: Shot[] = filteredShots(this.getAllShots(), this.currentFilter(), this.profileAliases);
    this.visibleShots = list;
    this.visibleCount = list.length;
    if (list.length === 0) {
      this.selectedShotId = '';
    } else if (!list.some((s: Shot): boolean => s.id === this.selectedShotId)) {
      this.selectedShotId = list[0].id;
    }
    this.shotSource.reload(list);
  }

  private selectedShot(): Shot | null {
    if (this.visibleShots.length === 0) {
      return null;
    }
    const found: Shot | undefined = this.visibleShots.find((s: Shot): boolean => s.id === this.selectedShotId);
    return found !== undefined ? found : this.visibleShots[0];
  }

  private scheduleSearch(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.reloadShots();
    }, 200);
  }

  private resetFilter(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.fBean = 'all';
    this.fStar = 0;
    this.fModeF = 'all';
    this.lfTime = 'all';
    this.fFrom = '';
    this.fTo = '';
    this.fKw = '';
    this.reloadShots();
  }

  private activeFilterCount(): number {
    let n: number = 0;
    if (this.fBean !== 'all') { n++; }
    if (this.fStar > 0) { n++; }
    if (this.fModeF !== 'all') { n++; }
    if (this.lfTime !== 'all') { n++; }
    return n;
  }

  private handleClearTap(): void {
    if (!this.clearArmed) {
      this.clearArmed = true;
      if (this.clearTimerId !== -1) {
        clearTimeout(this.clearTimerId);
      }
      this.clearTimerId = setTimeout(() => {
        this.clearArmed = false;
        this.clearTimerId = -1;
      }, 4000);
      return;
    }
    this.clearArmed = false;
    this.onClearShots();
  }

  private beanFilterOptions(): SelectOption[] {
    const list: SelectOption[] = [{ value: '全部豆子' }];
    this.beans.forEach((b: Bean) => {
      list.push({ value: b.name });
    });
    list.push({ value: '未关联/已删除' });
    return list;
  }

  private beanIdByIndex(i: number): string {
    if (i === 0) {
      return 'all';
    }
    if (i === this.beans.length + 1) {
      return '_none';
    }
    return this.beans[i - 1].id;
  }

  private fBeanIndex(): number {
    if (this.fBean === 'all') {
      return 0;
    }
    if (this.fBean === '_none') {
      return this.beans.length + 1;
    }
    const i: number = this.beans.findIndex((b: Bean): boolean => b.id === this.fBean);
    return i >= 0 ? i + 1 : 0;
  }

  private modeFilterOptions(): SelectOption[] {
    const list: SelectOption[] = [{ value: '全部模式' }];
    this.modes.forEach((m: string) => {
      list.push({ value: m });
    });
    return list;
  }

  private timeFilterIndex(): number {
    const arr: string[] = ['all', '7', '30', '90', 'year', 'custom'];
    const i: number = arr.indexOf(this.lfTime);
    return i < 0 ? 0 : i;
  }

  private timeFilterLabel(): string {
    return ['全部时间', '近 7 天', '近 30 天', '近 90 天', '今年', '自定义区间'][this.timeFilterIndex()];
  }

  private hasSensory(s: Sensory | null): boolean {
    if (s === null) {
      return false;
    }
    return s.acidity + s.sweetness + s.body + s.aftertaste + s.bitterness > 0;
  }

  private fmtShotTime(createdAt: string): string {
    const d: Date = new Date(createdAt);
    if (isNaN(d.getTime())) {
      return '';
    }
    return `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  }

  private shotTitle(r: Shot): string {
    const bName: string = this.getBeanName(r.beanId);
    if (r.beanId !== '' && bName !== '已删除豆子' && bName !== '未关联豆卡') {
      return bName;
    }
    if (r.machineShotFile && r.machineShotFile.trim() !== '') {
      return r.machineShotFile.trim();
    }
    return bName;
  }

  private shotSubLine(r: Shot): string {
    const parts: string[] = [];
    const dt: string = this.fmtShotTime(r.createdAt);
    if (dt !== '') {
      parts.push(dt);
    }
    const prof: string = shotProfileLabel(r, this.profileAliases);
    if (prof !== '') {
      parts.push(prof);
    }
    if (r.mode) {
      parts.push(r.mode);
    }
    if (r.grind) {
      parts.push(`磨 ${r.grind}`);
    }
    if (r.temp) {
      parts.push(`${r.temp}℃`);
    }
    return parts.join(' · ');
  }

  private shotHasChanneling(r: Shot): boolean {
    if (r.screenProfile === undefined || r.screenProfile.samples.length < 2) {
      return false;
    }
    const cs: CurveAnalytics = analyzeScreenProfile(r.screenProfile);
    return cs.channelingMs >= 0;
  }

  private async toggleMachineSyncPanel(): Promise<void> {
    if (this.syncPanelOpen) {
      this.syncPanelOpen = false;
      this.selectedFiles = [];
      return;
    }
    this.importPanelOpen = false;
    this.syncLoading = true;
    const files: OliwareShotFile[] = await fetchOliwareShotList(this.machineHost);
    this.syncLoading = false;
    if (files.length === 0) {
      this.onToast('未获取到机内历史记录（请确认咖啡机在线且待机）');
      return;
    }
    this.machineShotFiles = files.slice(0, 20);
    this.selectedFiles = [];
    this.syncPanelOpen = true;
  }

  private isFileImported(fname: string): boolean {
    const all: Shot[] = this.getAllShots();
    for (let i: number = 0; i < all.length; i++) {
      if (all[i].machineShotFile === fname) {
        return true;
      }
    }
    return false;
  }

  private unimportedCount(): number {
    let n: number = 0;
    this.machineShotFiles.forEach((item: OliwareShotFile) => {
      if (!this.isFileImported(item.f)) {
        n++;
      }
    });
    return n;
  }

  private toggleFileSelect(fname: string): void {
    if (this.isFileImported(fname)) {
      this.onToast(`${fname} 已补录过，自动跳过重复`);
      return;
    }
    const idx: number = this.selectedFiles.indexOf(fname);
    if (idx >= 0) {
      this.selectedFiles = this.selectedFiles.filter((x: string): boolean => x !== fname);
    } else {
      this.selectedFiles = [...this.selectedFiles, fname];
    }
  }

  private selectAllUnimported(): void {
    const next: string[] = [];
    this.machineShotFiles.forEach((item: OliwareShotFile) => {
      if (!this.isFileImported(item.f)) {
        next.push(item.f);
      }
    });
    this.selectedFiles = next;
    if (next.length === 0) {
      this.onToast('当前列出的机内记录已全部补录过');
    }
  }

  private async handleConfirmBatchImport(): Promise<void> {
    if (this.selectedFiles.length === 0 || this.syncLoading) {
      return;
    }
    this.syncLoading = true;
    const tsMap: Map<string, number> = new Map<string, number>();
    let minValidTs: number = 0;
    let maxUndatedNo: number = 0;
    this.machineShotFiles.forEach((item: OliwareShotFile) => {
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
    });
    const undatedAnchorSec: number = minValidTs > 0 ? (minValidTs - 86400) : Math.floor(Date.now() / 1000);
    const imported: ParsedOliwareShot[] = [];
    for (let i: number = 0; i < this.selectedFiles.length; i++) {
      const fname: string = this.selectedFiles[i];
      const parsed: ParsedOliwareShot | null = await fetchOliwareShotProfile(this.machineHost, fname);
      if (parsed !== null) {
        const ts: number | undefined = tsMap.get(fname);
        if (ts !== undefined) {
          parsed.shotTs = ts;
        } else {
          const no: number = parsed.number || parseInt(fname, 10) || 0;
          parsed.shotTs = undatedAnchorSec - Math.max(0, maxUndatedNo - no) * 60;
        }
        imported.push(parsed);
      }
    }
    this.syncLoading = false;
    if (imported.length === 0) {
      this.onToast('未能解析所选记录（请确认咖啡机处于待机态）');
      return;
    }
    this.syncPanelOpen = false;
    this.selectedFiles = [];
    this.onBatchImportShots(imported);
  }

  @Builder
  chipBtn(label: string, on: boolean, cb: () => void) {
    Text(label)
      .fontSize(12)
      .fontColor(on ? this.t().onBrand : this.t().ink)
      .backgroundColor(on ? this.t().brand : this.t().chip)
      .border({ width: 1, color: on ? this.t().brand : this.t().line })
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .borderRadius(14)
      .margin({ right: 6, bottom: 6 })
      .onClick(() => cb())
  }

  @Builder
  metricCell(label: string, val: string, color: string) {
    Column({ space: 2 }) {
      Text(label).fontSize(10).fontColor(this.t().faint).maxLines(1)
      Text(val)
        .fontSize(13).minFontSize(10).maxFontSize(13)
        .fontWeight(FontWeight.Bold).fontColor(color).maxLines(1)
    }
    .layoutWeight(1)
    .padding({ top: 7, bottom: 7, left: 4, right: 4 })
    .backgroundColor(this.t().field)
    .border({ width: 1, color: this.t().line })
    .borderRadius(9)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  filterHeader() {
    Column() {
      // 顶部标题与胶囊操作栏（宽屏同行，竖屏分两行避免标题折行）
      if (this.isWide) {
        Row({ space: 6 }) {
          Column() {
            Text('萃取记录').fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text(`共 ${this.totalShotsCount} 条${this.visibleCount !== this.totalShotsCount ? ` · 筛出 ${this.visibleCount} 条` : ''}`)
              .tinyText(this.t().faint).margin({ top: 1 })
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)

          if (this.machineHost.trim() !== '') {
            Button(this.syncLoading ? '同步中' : (this.syncPanelOpen ? '收起' : '同步'))
              .pillBtn(this.syncPanelOpen ? this.t().brand : this.t().soft,
                this.syncPanelOpen ? this.t().onBrand : this.t().ink, this.t().line)
              .enabled(!this.syncLoading)
              .onClick(() => this.toggleMachineSyncPanel())
          }

          Button('导入')
            .pillBtn(this.importPanelOpen ? this.t().brand : this.t().soft,
              this.importPanelOpen ? this.t().onBrand : this.t().ink, this.t().line)
            .onClick(() => {
              this.importPanelOpen = !this.importPanelOpen;
              if (this.importPanelOpen) {
                this.syncPanelOpen = false;
              }
            })

          Button(this.activeFilterCount() > 0 ? `筛选(${this.activeFilterCount()})` : '筛选')
            .pillBtn(this.activeFilterCount() > 0 || this.filterOpen ? this.t().okbg : this.t().soft,
              this.activeFilterCount() > 0 ? this.t().ok : this.t().muted, this.t().line)
            .onClick(() => {
              this.filterOpen = !this.filterOpen;
            })
        }
        .width('100%')
        .margin({ bottom: 10 })
      } else {
        // 外屏紧凑单行头部（去掉与底栏重复的标题，仅留条数 + 操作胶囊）
        Row({ space: 6 }) {
          Text(`共 ${this.totalShotsCount} 条${this.visibleCount !== this.totalShotsCount ? ` · 筛出 ${this.visibleCount}` : ''}`)
            .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(this.t().muted).maxLines(1)
            .layoutWeight(1)

          if (this.machineHost.trim() !== '') {
            Button(this.syncLoading ? '…' : (this.syncPanelOpen ? '收起' : '同步'))
              .pillBtn(this.syncPanelOpen ? this.t().brand : this.t().soft,
                this.syncPanelOpen ? this.t().onBrand : this.t().ink, this.t().line)
              .height(29).fontSize(11).padding({ left: 7, right: 7 })
              .enabled(!this.syncLoading)
              .onClick(() => this.toggleMachineSyncPanel())
          }

          Button('导入')
            .pillBtn(this.importPanelOpen ? this.t().brand : this.t().soft,
              this.importPanelOpen ? this.t().onBrand : this.t().ink, this.t().line)
            .height(29).fontSize(11).padding({ left: 7, right: 7 })
            .onClick(() => {
              this.importPanelOpen = !this.importPanelOpen;
              if (this.importPanelOpen) {
                this.syncPanelOpen = false;
              }
            })

          Button(this.activeFilterCount() > 0 ? `筛选(${this.activeFilterCount()})` : '筛选')
            .pillBtn(this.activeFilterCount() > 0 || this.filterOpen ? this.t().okbg : this.t().soft,
              this.activeFilterCount() > 0 ? this.t().ok : this.t().muted, this.t().line)
            .height(29).fontSize(11).padding({ left: 7, right: 7 })
            .onClick(() => {
              this.filterOpen = !this.filterOpen;
            })
        }
        .width('100%')
        .margin({ bottom: 8 })
      }

      // 机内 .bin 同步面板（对齐网页版胶囊风格）
      if (this.syncPanelOpen && this.machineShotFiles.length > 0) {
        Column({ space: 8 }) {
          Row() {
            Text(`机内 ${this.machineShotFiles.length} 条，未导入 ${this.unimportedCount()} 条`)
              .fontSize(12).fontColor(this.t().muted).layoutWeight(1)
            Text('全选未录')
              .fontSize(12).fontColor(this.t().brand).fontWeight(FontWeight.Medium)
              .onClick(() => this.selectAllUnimported())
          }.width('100%')

          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.machineShotFiles, (item: OliwareShotFile) => {
              Text(this.isFileImported(item.f)
                ? `${item.f} ✓`
                : `${this.selectedFiles.indexOf(item.f) >= 0 ? '✓ ' : ''}${item.f}`)
                .fontSize(12)
                .fontColor(this.isFileImported(item.f)
                  ? this.t().brand
                  : (this.selectedFiles.indexOf(item.f) >= 0 ? this.t().onBrand : this.t().ink))
                .backgroundColor(this.isFileImported(item.f)
                  ? this.t().soft
                  : (this.selectedFiles.indexOf(item.f) >= 0 ? this.t().brand : this.t().field))
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(14)
                .border({
                  width: 1,
                  color: (this.isFileImported(item.f) || this.selectedFiles.indexOf(item.f) >= 0)
                    ? this.t().brand : this.t().line
                })
                .margin({ right: 6, bottom: 6 })
                .onClick(() => this.toggleFileSelect(item.f))
            }, (item: OliwareShotFile) => `${item.f}:${this.selectedFiles.indexOf(item.f) >= 0}:${this.isFileImported(item.f)}`)
          }
          .width('100%')

          Button(this.syncLoading ? '拉取中…' : `一键拉取已选 (${this.selectedFiles.length})`)
            .type(ButtonType.Normal)
            .width('100%').height(36).fontSize(13).fontWeight(FontWeight.Bold)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
            .enabled(this.selectedFiles.length > 0 && !this.syncLoading)
            .onClick(() => this.handleConfirmBatchImport())
        }
        .cardBox(this.t().card, this.t().line)
      }

      // 导入分享 JSON / 备份文件面板
      if (this.importPanelOpen) {
        Column({ space: 8 }) {
          Row() {
            Text('导入单条分享或备份 JSON').fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Blank()
            Text('收起').fontSize(12).fontColor(this.t().faint)
              .onClick(() => { this.importPanelOpen = false; })
          }.width('100%')

          TextArea({ text: this.importJsonInput, placeholder: '粘贴他人分享的单条记录 JSON 或完整备份 JSON…' })
            .height(82).fontSize(12).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(10)
            .border({ width: 1, color: this.t().line })
            .onChange((v: string) => { this.importJsonInput = v; })

          Row({ space: 8 }) {
            Button('导入粘贴的 JSON')
              .type(ButtonType.Normal)
              .layoutWeight(1).height(36).fontSize(13).fontWeight(FontWeight.Bold)
              .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
              .onClick(() => {
                if (this.onImportJsonText(this.importJsonInput)) {
                  this.importJsonInput = '';
                  this.importPanelOpen = false;
                }
              })
            Button('选择本地 .json')
              .pillBtn(this.t().soft, this.t().ink, this.t().line)
              .height(36)
              .onClick(() => {
                this.importPanelOpen = false;
                this.onImportJsonFile();
              })
          }.width('100%')
        }
        .cardBox(this.t().card, this.t().line)
      }

      // 搜索栏与筛选面板（外屏将对比基准并入同一行，从 4 行压缩为 2 行）
      Column() {
        Row({ space: 6 }) {
          TextInput({ text: this.fKw, placeholder: this.isWide ? '搜方案名 / 风味 / 备注 / 文件名，空格隔开' : '搜方案 / 风味 / 备注…' })
            .placeholderFont({ size: 12.5 })
            .layoutWeight(1).height(34).fontSize(12.5).fontColor(this.t().ink)
            .backgroundColor(this.t().card).borderRadius(10)
            .border({ width: 1, color: this.t().line, radius: 10 })
            .padding({ left: 10, right: 10 })
            .onChange((v: string) => {
              this.fKw = v;
              this.scheduleSearch();
            })
          if (!this.isWide) {
            Text('上一杯')
              .fontSize(11).fontColor(this.cmpBase !== 'base' ? this.t().onBrand : this.t().muted)
              .backgroundColor(this.cmpBase !== 'base' ? this.t().brand : this.t().chip)
              .border({ width: 1, color: this.cmpBase !== 'base' ? this.t().brand : this.t().line, radius: 10 })
              .borderRadius(10).padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .onClick(() => this.onChangeCmpBase('prev'))
            Text('基线')
              .fontSize(11).fontColor(this.cmpBase === 'base' ? this.t().onBrand : this.t().muted)
              .backgroundColor(this.cmpBase === 'base' ? this.t().brand : this.t().chip)
              .border({ width: 1, color: this.cmpBase === 'base' ? this.t().brand : this.t().line, radius: 10 })
              .borderRadius(10).padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .onClick(() => this.onChangeCmpBase('base'))
          }
          if (this.fKw !== '' || this.activeFilterCount() > 0) {
            Button('重置')
              .pillBtn(this.t().soft, this.t().muted, this.t().line)
              .height(34).fontSize(11.5).padding({ left: 8, right: 8 })
              .onClick(() => this.resetFilter())
          }
        }
        .width('100%')

        if (this.filterOpen) {
          Row({ space: 8 }) {
            Column() {
              Text('豆子').tinyText(this.t().muted).margin({ bottom: 3 })
              Select(this.beanFilterOptions())
                .selected(this.fBeanIndex())
                .value(this.fBean === 'all' ? '全部豆子' : (this.fBean === '_none' ? '未关联/已删除' : this.getBeanName(this.fBean)))
                .height(34).font({ size: 12 }).fontColor(this.t().ink)
                .onSelect((i: number) => {
                  this.fBean = i === 0 ? 'all' : this.beanIdByIndex(i);
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)

            Column() {
              Text('星级').tinyText(this.t().muted).margin({ bottom: 3 })
              Select([{ value: '全部' }, { value: '≥5星' }, { value: '≥4星' }, { value: '≥3星' }, { value: '≥2星' }, { value: '≥1星' }])
                .selected(this.fStar === 0 ? 0 : 6 - this.fStar)
                .value(this.fStar === 0 ? '全部' : `≥${this.fStar}星`)
                .height(34).font({ size: 12 }).fontColor(this.t().ink)
                .onSelect((i: number) => {
                  this.fStar = i === 0 ? 0 : 6 - i;
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ top: 10 })

          Row({ space: 8 }) {
            Column() {
              Text('模式').tinyText(this.t().muted).margin({ bottom: 3 })
              Select(this.modeFilterOptions())
                .selected(this.fModeF === 'all' ? 0 : this.modes.indexOf(this.fModeF) + 1)
                .value(this.fModeF === 'all' ? '全部模式' : this.fModeF)
                .height(34).font({ size: 12 }).fontColor(this.t().ink)
                .onSelect((i: number) => {
                  this.fModeF = i === 0 ? 'all' : this.modes[i - 1];
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)

            Column() {
              Text('时间').tinyText(this.t().muted).margin({ bottom: 3 })
              Select([{ value: '全部时间' }, { value: '近 7 天' }, { value: '近 30 天' }, { value: '近 90 天' }, { value: '今年' }, { value: '自定义区间' }])
                .selected(this.timeFilterIndex())
                .value(this.timeFilterLabel())
                .height(34).font({ size: 12 }).fontColor(this.t().ink)
                .onSelect((i: number) => {
                  this.lfTime = ['all', '7', '30', '90', 'year', 'custom'][i];
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ top: 8 })

          if (this.lfTime === 'custom') {
            Row({ space: 8 }) {
              Column() {
                Text('起').tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fFrom, placeholder: 'YYYY-MM-DD' })
                  .placeholderFont({ size: 13 })
                  .height(36).fontSize(13).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onChange((v: string) => {
                    this.fFrom = v;
                    this.reloadShots();
                  })
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
              Column() {
                Text('止').tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fTo, placeholder: 'YYYY-MM-DD' })
                  .placeholderFont({ size: 13 })
                  .height(36).fontSize(13).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onChange((v: string) => {
                    this.fTo = v;
                    this.reloadShots();
                  })
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
            }
            .width('100%').margin({ top: 8 })
          }
        }
      }
      .width('100%')
      .margin({ bottom: 8 })

      if (this.isWide) {
        Row() {
          Text('对比基准').tinyText(this.t().muted)
          Blank()
          this.chipBtn('同豆上一杯', this.cmpBase !== 'base', () => this.onChangeCmpBase('prev'))
          this.chipBtn('本豆基线', this.cmpBase === 'base', () => this.onChangeCmpBase('base'))
        }
        .width('100%').padding({ left: 2, right: 2 }).margin({ bottom: 4 })
      }
    }
    .width('100%')
  }

  @Builder
  logCard(r: Shot) {
    Column() {
      // 1. 顶部主行：左侧金色标识条 + 豆名/文件名，右侧冰蓝液重 + 金色星级
      Row({ space: 8 }) {
        Row()
          .width(3).height(18).borderRadius(2)
          .backgroundColor(this.t().brand)
        Text(this.shotTitle(r))
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (r.yield && r.yield.trim() !== '') {
          Text(`${r.yield} g`)
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
        }
        if (r.star > 0) {
          Text(starStr(r.star)).fontSize(12).fontColor(this.t().brand)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 2. 副行：时间 · 翻译后方案名 · 模式 · 研磨/水温 + 曲线/通道徽标
      Row({ space: 6 }) {
        Text(this.shotSubLine(r))
          .fontSize(12).fontColor(this.t().muted)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.shotHasChanneling(r)) {
          Text('⚠ 通道')
            .fontSize(10).fontWeight(FontWeight.Medium).fontColor(this.t().warn)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(this.t().warnbg)
            .border({ width: 1, color: this.t().warnline })
            .borderRadius(8)
        } else if (r.screenProfile !== undefined) {
          Text('✓ 曲线')
            .fontSize(10).fontWeight(FontWeight.Medium).fontColor(this.t().ok)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(this.t().okbg)
            .border({ width: 1, color: this.t().okline })
            .borderRadius(8)
        }
      }
      .width('100%')
      .margin({ top: 5 })

      // 3. 4 列紧凑指标条（对齐网页版 .metrics）
      Row({ space: 6 }) {
        this.metricCell('时间', r.time ? `${r.time} s` : '—', this.t().ink)
        this.metricCell('粉量', r.dose ? `${r.dose} g` : '—', this.t().ink)
        this.metricCell('液重', r.yield ? `${r.yield} g` : '—', this.t().coffee)
        this.metricCell('粉液比', derive(r.dose, r.yield, r.time).ratio, this.t().brand)
      }
      .width('100%')
      .margin({ top: 9 })

      // 4. 风味胶囊 / 备注 / 变化对比
      if ((r.taste || []).length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(r.taste, (w: string) => {
            Text(w)
              .fontSize(11).fontColor(this.t().ink)
              .backgroundColor(this.t().chip)
              .border({ width: 1, color: this.t().line })
              .borderRadius(10)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .margin({ right: 5, bottom: 4 })
          }, (w: string) => `lt-${r.id}-${w}`)
        }
        .width('100%').margin({ top: 8 })
      }

      if (r.note !== '' && r.note.split('[智能调参]')[0].trim() !== '') {
        Text(r.note.split('[智能调参]')[0].trim())
          .fontSize(12).fontColor(this.t().muted).lineHeight(17)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 5 })
      }
      if (this.hasSensory(r.sensory) || (r.defects || []).length > 0) {
        Text(`五维 ${sensoryStr(r.sensory)}${(r.defects || []).length > 0 ? ` · 缺陷 ${r.defects.join('/')}` : ''}`)
          .tinyText(this.t().faint).margin({ top: 3 })
      }
      if (r.tasters.length > 0) {
        Text(`品鉴：${r.tasters.map((t: Taster): string => `${t.who}：${t.text}`).join('；')}`)
          .tinyText(this.t().faint).margin({ top: 3 })
      }
      Text(this.getShotDiff(r))
        .fontSize(11).fontColor(this.t().warn)
        .margin({ top: 5 })

      // 5. 单行紧凑胶囊操作栏（四按钮均两字，竖屏不截断）
      Row({ space: 6 }) {
        Button('详情')
          .pillBtn(this.t().soft, this.t().brand, this.t().line)
          .fontSize(12).padding({ left: 6, right: 6 })
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
          .onClick(() => this.onOpenDetail(r.id))
        Button('编辑')
          .pillBtn(this.t().soft, this.t().ink, this.t().line)
          .fontSize(12).padding({ left: 6, right: 6 })
          .layoutWeight(1)
          .onClick(() => this.onEditShot(r))
        Button('基线')
          .pillBtn(this.t().soft, this.t().muted, this.t().line)
          .fontSize(12).padding({ left: 6, right: 6 })
          .layoutWeight(1)
          .onClick(() => this.onSetBaseline(r))
        Button('删除')
          .pillBtn(this.isDarkTheme() ? '#281515' : this.t().soft, this.t().danger, this.t().line)
          .fontSize(12).padding({ left: 6, right: 6 })
          .layoutWeight(1)
          .onClick(() => this.onDeleteShot(r))
      }
      .width('100%').margin({ top: 10 })
    }
    .cardBox(this.t().card, this.t().line)
    .onClick(() => this.onOpenDetail(r.id))
  }

  /** 方案 A（内屏竖持）左侧紧凑记录卡 */
  @Builder
  compactLogCard(r: Shot) {
    Column() {
      Row({ space: 6 }) {
        Row()
          .width(3).height(15).borderRadius(2)
          .backgroundColor(this.t().brand)
        Text(this.shotTitle(r))
          .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (r.yield && r.yield.trim() !== '') {
          Text(`${r.yield} g`)
            .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 5 }) {
        Text(this.shotSubLine(r))
          .fontSize(11).fontColor(this.t().muted)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.shotHasChanneling(r)) {
          Text('⚠ 通道')
            .fontSize(9.5).fontColor(this.t().warn)
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .backgroundColor(this.t().warnbg)
            .border({ width: 1, color: this.t().warnline, radius: 7 })
            .borderRadius(7)
        } else if (r.screenProfile !== undefined) {
          Text('✓ 曲线')
            .fontSize(9.5).fontColor(this.t().ok)
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .backgroundColor(this.t().okbg)
            .border({ width: 1, color: this.t().okline, radius: 7 })
            .borderRadius(7)
        }
      }
      .width('100%').margin({ top: 4 })

      Row({ space: 4 }) {
        this.metricCell('时间', r.time ? `${r.time}s` : '—', this.t().ink)
        this.metricCell('粉量', r.dose ? `${r.dose}g` : '—', this.t().ink)
        this.metricCell('液重', r.yield ? `${r.yield}g` : '—', this.t().coffee)
        this.metricCell('比例', derive(r.dose, r.yield, r.time).ratio, this.t().brand)
      }
      .width('100%').margin({ top: 7 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(10)
    .backgroundColor(r.id === this.selectedShotId ? '#FFFBF3' : this.t().card)
    .border({
      width: r.id === this.selectedShotId ? 1.5 : 1,
      color: r.id === this.selectedShotId ? this.t().brand : this.t().line,
      radius: 13
    })
    .borderRadius(13)
    .margin({ bottom: 8 })
    .onClick(() => { this.selectedShotId = r.id; })
  }

  /** 方案 A（内屏竖持）右侧实时详情预览窗：上方可滚动曲线与备注 + 底部常驻操作栏 */
  @Builder
  selectedShotDetailPane(r: Shot) {
    Column() {
      Scroll() {
        Column({ space: 10 }) {
          // 深海蓝头部卡
          Column({ space: 3 }) {
            Text('豆迹 · ESPRESSO LOG')
              .fontSize(10).fontColor('#D2DCE8').letterSpacing(1.2)
            Text(this.shotTitle(r))
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.shotSubLine(r))
              .fontSize(11.5).fontColor('#DCE6F1')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(13)
          .backgroundColor('#1E324C')
          .borderRadius(12)

          Row({ space: 6 }) {
            this.metricCell('粉→液', `${r.dose || '—'}→${r.yield || '—'}g`, this.t().coffee)
            this.metricCell('时长 / 均流', `${r.time || '—'}s · ${derive(r.dose, r.yield, r.time).flow.replace(' g/s', '')}`, this.t().ink)
            this.metricCell('研磨 / 水温', `${r.grind || '—'} · ${r.temp || '—'}℃`, this.t().brand)
          }
          .width('100%')

          if (r.screenProfile !== undefined) {
            ScreenProfileSection({
              profile: r.screenProfile,
              shot: r,
              themeName: this.themeName,
              chartWidth: Math.max(200, Math.min(340, this.detailPaneW - 44)),
              compareProfile: null,
              compareLabel: ''
            })
          }

          if (r.star > 0 || r.note !== '') {
            Column({ space: 4 }) {
              if (r.star > 0) {
                Text(starStr(r.star)).fontSize(14).fontColor(this.t().brand)
              }
              if (r.note !== '') {
                Text(r.note).fontSize(12).fontColor(this.t().ink).lineHeight(18)
              }
            }
            .width('100%').alignItems(HorizontalAlign.Start)
            .padding(10).backgroundColor(this.t().field).borderRadius(10)
          }

          Text(`变化对比：${this.getShotDiff(r)}`)
            .fontSize(11.5).fontColor(this.t().warn).width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 13, right: 13, top: 13, bottom: 10 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      // 底部常驻操作栏：对称 2×2 等宽等高圆角按钮
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Button('详情 / 智能调参')
            .type(ButtonType.Normal)
            .layoutWeight(1).height(36).fontSize(12.5).fontWeight(FontWeight.Medium)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand)
            .borderRadius(10)
            .onClick(() => this.onOpenDetail(r.id))
          Button('编辑此杯')
            .type(ButtonType.Normal)
            .layoutWeight(1).height(36).fontSize(12.5).fontWeight(FontWeight.Medium)
            .fontColor(this.t().ink).backgroundColor(this.t().field)
            .border({ width: 1, color: this.t().line, radius: 10 })
            .borderRadius(10)
            .onClick(() => this.onEditShot(r))
        }.width('100%')

        Row({ space: 8 }) {
          Button('设为本豆基线')
            .type(ButtonType.Normal)
            .layoutWeight(1).height(36).fontSize(12.5).fontWeight(FontWeight.Medium)
            .fontColor(this.t().brand).backgroundColor(this.t().soft)
            .border({ width: 1, color: this.t().line, radius: 10 })
            .borderRadius(10)
            .onClick(() => this.onSetBaseline(r))
          Button('删除记录')
            .type(ButtonType.Normal)
            .layoutWeight(1).height(36).fontSize(12.5).fontWeight(FontWeight.Medium)
            .fontColor(this.t().danger).backgroundColor(this.isDarkTheme() ? '#281515' : this.t().soft)
            .border({ width: 1, color: this.t().line, radius: 10 })
            .borderRadius(10)
            .onClick(() => this.onDeleteShot(r))
        }.width('100%')
      }
      .width('100%')
      .padding({ left: 13, right: 13, top: 9, bottom: 12 })
      .backgroundColor(this.t().card)
      .border({ width: { top: 1 }, color: this.t().line })
    }
    .width('100%').height('100%')
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line, radius: 16 })
    .borderRadius(16)
    .clip(true)
    .onAreaChange((_old: Area, next: Area) => {
      const w: number = typeof next.width === 'number' ? next.width : 0;
      if (w > 180 && Math.abs(w - this.detailPaneW) > 2) {
        this.detailPaneW = w;
      }
    })
  }

  build() {
    Column() {
      Column() {
        this.filterHeader()

        if (this.totalShotsCount === 0) {
          Column({ space: 6 }) {
            Text('还没有萃取记录').fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
            Text('保存一杯、同步咖啡机或点右上角「导入」即可开始。')
              .tinyText(this.t().muted).textAlign(TextAlign.Center)
          }
          .width('100%').padding({ top: 28, bottom: 28, left: 16, right: 16 })
          .alignItems(HorizontalAlign.Center)
          .backgroundColor(this.t().card).borderRadius(16)
          .border({ width: 1, color: this.t().line })
        } else if (this.visibleCount === 0) {
          Column({ space: 6 }) {
            Text('没有符合筛选条件的记录').fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
            Text('点上方「重置」可查看全部记录。')
              .tinyText(this.t().muted).textAlign(TextAlign.Center)
          }
          .width('100%').padding({ top: 24, bottom: 24, left: 16, right: 16 })
          .alignItems(HorizontalAlign.Center)
          .backgroundColor(this.t().card).borderRadius(16)
          .border({ width: 1, color: this.t().line })
        } else if (this.isWide) {
          Row({ space: 12 }) {
            List() {
              LazyForEach(this.shotSource, (r: Shot) => {
                ListItem() {
                  this.compactLogCard(r)
                }
              }, (r: Shot) => `${r.id}-${r.updatedAt}-${this.cmpBase}-${this.themeName}-${this.rev}-${this.selectedShotId === r.id ? 1 : 0}`)
            }
            .width('46%')
            .height('100%')
            .cachedCount(6)
            .scrollBar(BarState.Off)
            .padding({ bottom: 14 })

            Column() {
              ForEach(this.selectedShot() !== null ? [this.selectedShot() as Shot] : [], (sel: Shot) => {
                this.selectedShotDetailPane(sel)
              }, (sel: Shot) => `sel-${sel.id}-${sel.updatedAt}-${this.rev}-${this.themeName}-${this.cmpBase}`)
            }
            .layoutWeight(1)
            .height('100%')
            .padding({ bottom: 14 })
          }
          .width('100%')
          .layoutWeight(1)
          .alignItems(VerticalAlign.Top)
        } else {
          List() {
            LazyForEach(this.shotSource, (r: Shot) => {
              ListItem() {
                this.logCard(r)
              }
            }, (r: Shot) => `${r.id}-${r.updatedAt}-${this.cmpBase}-${this.themeName}-${this.rev}`)
          }
          .width('100%')
          .layoutWeight(1)
          .cachedCount(6)
          .scrollBar(BarState.Off)
          .padding({ bottom: 14 })
        }
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: 1080 })
      .padding({
        left: this.isWide ? 16 : 12,
        right: this.isWide ? 16 : 12,
        top: this.isWide ? 14 : 12
      })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

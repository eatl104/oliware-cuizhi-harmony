/**
 * 「记一杯」Tab 组件：包含当前咖啡豆选择、咖啡机局域网实时曲线卡片、
 * 基础参数、单变量对比提示、分段变压/变流与 SCA 风味五维品鉴表单。
 */
import { common } from '@kit.AbilityKit';
import {
  Bean, BeanBatch, CmpRow, COMMON_TASTE, CURVES, DEFECTS, DEFAULT_BASE, FLAVORS, FlavorGroup,
  FlowSample, RAMPS, ScreenProfile, Seg, SENS, SensorDef, sensorOf, Sensory, Shot,
  Snapshot, Taster, Theme, themeOf, TRIGS, zeroSensory
} from '../model/Model';
import {
  activeBatchOf, ageOn, compareRows, copyFlowSamples, copyScreenProfile, copySeg, copySnapshot,
  decodePre, derive, diffLabelOf, dispProfileName, encodePre, inferModeFromProfile,
  modeKind, num, ParsedOliwareShot, preBarHint, segDefaults, shotRow, snapRow, uuid
} from '../model/Logic';
import {
  BackupShotOption, fetchOliwareShotList, fetchOliwareShotProfile,
  OliwareShotFile, pickBackupShotProfiles
} from '../data/OliwareClient';
import { AgeProgressBar, ScreenProfileSection } from './CurveCharts';
import { MachineLiveCard } from './MachineLiveCard';

@Extend(Column)
function cardBox(bg: string, line: string) {
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(13)
  .backgroundColor(bg)
  .borderRadius(12)
  .border({ width: 1, color: line })
  .margin({ bottom: 10 })
}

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

@Component
export struct BrewTab {
  @Prop @Watch('onLoadRequested') loadRev: number = 0;
  @Prop rev: number = 0;
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 280;
  @Prop beansCount: number = 0;
  @Prop hasCurrentBean: boolean = false;
  @Prop currentBeanName: string = '';
  @Prop currentBeanRoast: string = '中烘';
  @Prop currentBeanRoastDate: string = '';
  @Prop currentBeanImg: string = '';
  @Prop currentBeanShotCount: number = 0;
  @Prop presetId: string = 'kd360x';
  @Prop cmpBase: string = 'prev';
  @Prop espressoName: string = '';
  @Prop grinderName: string = '';
  @Prop schema: string = 'coffee-log/1.3';
  @Prop modes: string[] = [];
  @Prop customTags: string[] = [];
  @Prop machineHost: string = '';
  @Prop profileAliases: Record<string, string> = {};

  getCurrentBean: () => Bean | null = (): Bean | null => null;
  getBeanShots: (beanId: string) => Shot[] = (): Shot[] => [];
  getEditTarget: () => Shot | null = (): Shot | null => null;
  getLastPreString: () => string = (): string => '';
  storeMedia: (dataUri: string) => string = (u: string): string => u;

  onOpenBeanPicker: () => void = () => {};
  onOpenNewBean: () => void = () => {};
  onOpenSettings: () => void = () => {};
  onChangeCmpBase: (base: string) => void = () => {};
  onAddCustomTag: (tag: string) => boolean = (): boolean => false;
  onRememberTaster: (who: string) => void = () => {};
  onSaveShot: (shot: Shot, isNew: boolean) => void = () => {};
  onPreviewPhoto: (photoUri: string) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State fDose: string = '18.0';
  @State fYield: string = '36';
  @State fTemp: string = '92';
  @State fGrind: string = '22';
  @State fTime: string = '28';
  @State fMode: string = '恒压';
  @State fPressure: string = '9';
  @State fCurve: string = '';
  @State fPreMode: string = '时间';
  @State fPreVal: string = '4';
  @State fPreBar: string = '';
  @State fPreFlow: string = '';
  @State fRamp: string = '高';
  @State fRpm: string = '';
  @State fGrindNote: string = '';
  @State fMisc: string = '';
  @State fNote: string = '';
  @State fShotPhoto: string = '';
  @State fScreenProfile: ScreenProfile | null = null;
  @State shotPhotoMessage: string = '';
  @State shotPhotoBusy: boolean = false;
  @State fOpMode: string = '预设分段';
  @State fSegKind: string = 'pressure';
  @State segs: Seg[] = [];
  @State segRev: number = 0;
  @State tags: string[] = [];
  @State star: number = 0;
  @State sensory: Sensory = zeroSensory();
  @State defects: string[] = [];
  @State tasters: Taster[] = [];
  @State editingId: string = '';
  @State editingCreatedAt: string = '';
  @State editingBatchId: string = '';
  @State editingOldFlow: FlowSample[] = [];
  @State pendingFlow: FlowSample[] = [];
  @State flowPending: boolean = false;
  @State justSaved: boolean = false;
  @State advOpen: boolean = false;
  @State sensoryOpen: boolean = false;
  @State flavorFull: boolean = false;
  @State newTag: string = '';
  @State tasterOpen: boolean = false;
  @State tWho: string = '';
  @State tText: string = '';
  @State importBusy: boolean = false;
  @State onlineShotFiles: OliwareShotFile[] = [];
  @State backupShotOptions: BackupShotOption[] = [];

  aboutToAppear(): void {
    this.onLoadRequested();
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private onLoadRequested(): void {
    const editShot: Shot | null = this.getEditTarget();
    if (editShot !== null) {
      this.applyShot(editShot);
      return;
    }
    this.loadCurrentBeanBaseline();
  }

  private loadCurrentBeanBaseline(): void {
    const b: Bean | null = this.getCurrentBean();
    this.editingId = '';
    this.editingCreatedAt = '';
    this.editingBatchId = '';
    this.editingOldFlow = [];
    this.justSaved = false;
    this.fShotPhoto = '';
    this.fScreenProfile = null;
    this.shotPhotoMessage = '';
    this.pendingFlow = [];
    this.flowPending = false;
    if (b !== null) {
      this.applySnapshot(b.baseline);
    } else {
      this.applySnapshot(DEFAULT_BASE);
    }
    this.tags = [];
    this.star = 0;
    this.sensory = zeroSensory();
    this.defects = [];
    this.tasters = [];
    this.fNote = '';
    const lastPre: string = this.getLastPreString();
    if (lastPre !== '') {
      const pre = decodePre(lastPre);
      this.fPreMode = pre.mode;
      this.fPreVal = pre.mode === '无' ? '0' : `${pre.val}`;
      this.fPreBar = pre.bar;
      this.fPreFlow = pre.flow;
    }
  }

  private applySnapshot(s0: Snapshot): void {
    const s: Snapshot = copySnapshot(s0);
    this.fDose = s.dose;
    this.fYield = s.yield;
    this.fTemp = s.temp;
    this.fGrind = s.grind;
    this.fTime = s.time;
    this.fMode = s.mode || '恒压';
    this.fPressure = s.pressure;
    this.fCurve = s.curve;
    const pre = decodePre(s.pre);
    this.fPreMode = pre.mode;
    this.fPreVal = pre.mode === '无' ? '0' : `${pre.val}`;
    this.fPreBar = pre.bar;
    this.fPreFlow = pre.flow;
    this.fRamp = s.ramp || '高';
    this.fRpm = s.rpm;
    this.fGrindNote = s.grindNote;
    this.fMisc = '';
    this.fOpMode = s.opMode || '预设分段';
    this.fSegKind = s.segKind || 'pressure';
    this.segs = (s.segs && s.segs.length > 0 ? s.segs : segDefaults(this.presetId, s.mode))
      .map((x: Seg): Seg => copySeg(x));
    this.segRev = this.segRev + 1;
  }

  private applyShot(r: Shot): void {
    this.fDose = r.dose;
    this.fYield = r.yield;
    this.fTemp = r.temp;
    this.fGrind = r.grind;
    this.fTime = r.time;
    this.fMode = r.mode;
    this.fPressure = r.pressure;
    this.fCurve = r.curve;
    const pre = decodePre(r.pre);
    this.fPreMode = pre.mode;
    this.fPreVal = pre.mode === '无' ? '0' : `${pre.val}`;
    this.fPreBar = pre.bar;
    this.fPreFlow = pre.flow;
    this.fRamp = r.ramp || '高';
    this.fRpm = r.rpm || '';
    this.fGrindNote = r.grindNote || '';
    this.fMisc = r.misc || '';
    this.fSegKind = r.segKind || 'pressure';
    this.fOpMode = r.opMode || '预设分段';
    this.segs = (r.segs && r.segs.length > 0 ? r.segs : segDefaults(this.presetId, r.mode))
      .map((x: Seg): Seg => copySeg(x));
    this.segRev = this.segRev + 1;
    this.tags = (r.taste || []).slice();
    this.star = r.star || 0;
    this.sensory = r.sensory ? r.sensory : zeroSensory();
    this.defects = (r.defects || []).slice();
    this.tasters = (r.tasters || []).map((x: Taster): Taster => {
      return { who: x.who, text: x.text };
    });
    this.fNote = r.note || '';
    this.fShotPhoto = r.photo || '';
    this.fScreenProfile = copyScreenProfile(r.screenProfile) || null;
    this.shotPhotoMessage = this.fScreenProfile === null ? '' :
      (this.fScreenProfile.status === 'ok' ? '已识别屏幕时间与压力/流速曲线' : '屏幕曲线只识别出一部分');
    this.pendingFlow = [];
    this.flowPending = false;
    this.editingId = r.id;
    this.editingCreatedAt = r.createdAt;
    this.editingBatchId = r.batchId || '';
    this.editingOldFlow = copyFlowSamples(r.flowSamples);
    this.justSaved = false;
  }

  private fillFromLast(): void {
    const b: Bean | null = this.getCurrentBean();
    if (b === null) {
      this.onToast('请先新建一支咖啡豆');
      return;
    }
    const arr: Shot[] = this.getBeanShots(b.id);
    if (arr.length === 0) {
      this.onToast('这支豆还没有记录，已改用本豆基线');
      this.loadCurrentBeanBaseline();
      return;
    }
    this.applyShot(arr[0]);
    this.editingId = '';
    this.editingCreatedAt = '';
    this.editingBatchId = '';
    this.editingOldFlow = [];
    this.justSaved = false;
    this.fShotPhoto = '';
    this.fScreenProfile = null;
    this.shotPhotoMessage = '';
    this.onToast(`已带入「${b.name}」上一杯`);
  }

  private setPreVal(v: string): void {
    if (v.trim() === '') {
      this.fPreVal = '';
      return;
    }
    const n: number = parseFloat(v);
    if (isNaN(n)) {
      return;
    }
    this.fPreVal = n > 30 ? '30' : (n < 0 ? '0' : v);
  }

  private currentCmpRow(): CmpRow {
    return {
      mode: this.fMode, dose: this.fDose, grind: this.fGrind, temp: this.fTemp, yield: this.fYield,
      time: this.fTime, pressure: this.fPressure, curve: this.fCurve, opMode: this.fOpMode,
      segKind: this.fSegKind, segs: this.segs
    };
  }

  private diffLine(): string {
    // 显式依赖 rev，确保保存新记录或刷新基线后对比文案立刻重算
    if (this.rev < 0) {
      return '';
    }
    const b: Bean | null = this.getCurrentBean();
    if (b === null) {
      return '先到「豆仓」页新建一支咖啡豆，就能开始记录';
    }
    let prev: CmpRow | null = null;
    if (this.cmpBase === 'base') {
      prev = snapRow(b.baseline);
    } else {
      const arr: Shot[] = this.getBeanShots(b.id);
      prev = arr.length > 0 ? shotRow(arr[0]) : null;
    }
    if (prev === null) {
      return this.cmpBase === 'base' ? '这支豆还没有基线' : '这支豆还没有上一杯';
    }
    const ch = compareRows(this.presetId, prev, this.currentCmpRow());
    const lab: string = this.cmpBase === 'base' ? '本豆基线' : '同豆上一杯';
    if (ch.length === 0) {
      return `与${lab}相同（复刻时正常）`;
    }
    if (ch.length === 1) {
      const fname: string = diffLabelOf(ch[0].k, this.presetId, this.fMode || prev.mode);
      return `相对${lab}：${fname} ${ch[0].a || '空'} → ${ch[0].b || '空'}（仅 1 项，好判断）`;
    }
    return `⚠ 相对${lab}同时改了 ${ch.length} 项，建议只动一个`;
  }

  private setSeg(i: number, key: string, v: string): void {
    const list: Seg[] = this.segs.map((s: Seg): Seg => copySeg(s));
    if (i < 0 || i >= list.length) {
      return;
    }
    let cur: string = list[i].sug;
    if (key === 'p') { cur = list[i].p; }
    else if (key === 'flow') { cur = list[i].flow; }
    else if (key === 'until') { cur = list[i].until; }
    else if (key === 'trig') { cur = list[i].trig; }
    if (cur === v) {
      return;
    }
    if (key === 'p') { list[i].p = v; }
    else if (key === 'flow') { list[i].flow = v; }
    else if (key === 'until') { list[i].until = v; }
    else if (key === 'trig') {
      list[i].trig = v;
      list[i].until = '';
      list[i].sug = '';
    } else if (key === 'sug') {
      list[i].sug = v;
    }
    this.segs = list;
  }

  private addSeg(): void {
    const s: Seg = {
      p: this.fSegKind === 'pressure' ? '9' : '',
      flow: this.fSegKind === 'flow' ? '2' : '',
      until: '',
      trig: '手动切换',
      sug: '',
      sugUnit: 's'
    };
    this.segs = [...this.segs, s];
  }

  private delSeg(i: number): void {
    if (this.segs.length <= 1) {
      this.segs = segDefaults(this.presetId, this.fMode);
      this.segRev = this.segRev + 1;
      return;
    }
    this.segs = this.segs.filter((s: Seg, idx: number): boolean => idx !== i);
  }

  private clearCapturedProfile(): void {
    this.fScreenProfile = null;
    this.shotPhotoMessage = '';
    this.onToast('已清除本次曲线');
  }

  private setSensory(key: string, n: number): void {
    const s: Sensory = {
      acidity: this.sensory.acidity,
      sweetness: this.sensory.sweetness,
      body: this.sensory.body,
      aftertaste: this.sensory.aftertaste,
      bitterness: this.sensory.bitterness
    };
    const v: number = sensorOf(s, key) === n ? 0 : n;
    if (key === 'acidity') { s.acidity = v; }
    else if (key === 'sweetness') { s.sweetness = v; }
    else if (key === 'body') { s.body = v; }
    else if (key === 'aftertaste') { s.aftertaste = v; }
    else { s.bitterness = v; }
    this.sensory = s;
  }

  private handleAddTag(): void {
    const w: string = this.newTag.trim();
    if (!w) {
      this.onToast('先输入风味词');
      return;
    }
    const added: boolean = this.onAddCustomTag(w);
    if (added) {
      if (this.tags.indexOf(w) < 0) {
        this.tags = [...this.tags, w];
      }
      this.newTag = '';
    }
  }

  private handleAddTaster(): void {
    const t: string = this.tText.trim();
    if (!t) {
      this.onToast('写一句 TA 的感受');
      return;
    }
    const who: string = this.tWho.trim() || '家人';
    this.tasters = [...this.tasters, { who: who, text: t }];
    this.onRememberTaster(who);
    this.tWho = '';
    this.tText = '';
    this.onToast('已记录这条品鉴');
  }

  private handleSave(force: boolean): void {
    const b: Bean | null = this.getCurrentBean();
    if (b === null) {
      this.onToast('请先到「豆仓」页新建一支咖啡豆');
      this.onOpenNewBean();
      return;
    }
    const checks: string[][] = [
      ['粉量', this.fDose, '0', '60'],
      ['液重', this.fYield, '0', '200'],
      ['水温', this.fTemp, '40', '110'],
      ['时间', this.fTime, '0', '600'],
      ['研磨度', this.fGrind, '-100', '1000']
    ];
    for (let i = 0; i < checks.length; i++) {
      const c: string[] = checks[i];
      const v: number = num(c[1]);
      if (c[1].trim() === '' || isNaN(parseFloat(c[1])) || v < num(c[2]) || v > num(c[3])) {
        this.onToast(`请填写有效的${c[0]}`);
        return;
      }
    }
    if (!force) {
      const warn: string[] = [];
      const t: number = num(this.fTemp);
      const tm: number = num(this.fTime);
      if (t < 80 || t > 100) {
        warn.push(`水温${this.fTemp}`);
      }
      if (tm < 5 || tm > 180) {
        warn.push(`时间${this.fTime}`);
      }
      if (warn.length > 0) {
        this.getUIContext().showAlertDialog({
          title: '数值超出常见范围',
          message: `这些值超出常见范围：${warn.join('、')}。确认无误再保存。`,
          autoCancel: true,
          primaryButton: { value: '回去改', action: () => {} },
          secondaryButton: { value: '仍然保存', fontColor: this.t().warn, action: () => this.handleSave(true) }
        });
        return;
      }
    }

    const wasNew: boolean = this.editingId === '';
    const createdAt: string = wasNew ? new Date().toISOString() : this.editingCreatedAt;
    const k: string = modeKind(this.presetId, this.fMode);
    const segList: Seg[] = (k === 'pressure' || k === 'flow') ? this.segs.map((s: Seg): Seg => copySeg(s)) : [];
    const samples: FlowSample[] = this.flowPending
      ? copyFlowSamples(this.pendingFlow)
      : (wasNew ? [] : this.editingOldFlow);

    const activeBatch: BeanBatch | null = activeBatchOf(b);
    const batchId: string | undefined = wasNew
      ? (activeBatch !== null ? activeBatch.id : undefined)
      : (this.editingBatchId !== '' ? this.editingBatchId : undefined);
    const shot: Shot = {
      id: wasNew ? uuid() : this.editingId,
      createdAt: createdAt,
      schema: this.schema,
      beanId: b.id,
      batchId: batchId,
      presetId: this.presetId,
      dose: this.fDose.trim(),
      grind: this.fGrind.trim(),
      temp: this.fTemp.trim(),
      yield: this.fYield.trim(),
      time: this.fTime.trim(),
      mode: this.fMode,
      pressure: this.fPressure.trim(),
      curve: this.fCurve.trim(),
      pre: encodePre(this.fPreMode, this.fPreVal, this.fPreBar, this.fPreFlow),
      ramp: this.fRamp,
      rpm: this.fRpm.trim(),
      grindNote: this.fGrindNote,
      misc: this.fMisc,
      segs: segList,
      segKind: this.fSegKind,
      opMode: this.fOpMode,
      taste: this.tags.slice(),
      star: this.star,
      sensory: this.sensory,
      defects: this.defects.slice(),
      note: this.fNote,
      tasters: this.tasters.slice(),
      machine: { espresso: this.espressoName, grinder: this.grinderName },
      beanAge: ageOn(b.roastDate, createdAt),
      updatedAt: Date.now(),
      flowSamples: samples,
      photo: this.fShotPhoto,
      screenProfile: this.fScreenProfile === null ? undefined : copyScreenProfile(this.fScreenProfile)
    };

    this.editingId = '';
    this.editingCreatedAt = '';
    this.editingBatchId = '';
    this.editingOldFlow = [];
    this.pendingFlow = [];
    this.flowPending = false;
    if (wasNew) {
      this.justSaved = true;
    }
    this.onSaveShot(shot, wasNew);
  }

  @Builder
  cardTitle(title: string, mini: string) {
    Row() {
      Text(title).fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
      Blank()
      if (mini !== '') {
        Text(mini).tinyText(this.t().faint)
      }
    }
    .width('100%')
    .margin({ bottom: 9 })
  }

  @Builder
  chipBtn(label: string, on: boolean, cb: () => void) {
    Text(label)
      .fontSize(12.5)
      .fontColor(on ? this.t().onBrand : this.t().ink)
      .backgroundColor(on ? this.t().brand : this.t().chip)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(14)
      .margin({ right: 6, bottom: 6 })
      .onClick(() => cb())
  }

  private applyImportedShot(parsed: ParsedOliwareShot, sourceLabel: string): void {
    this.fScreenProfile = parsed.profile;
    // 编辑已有记录时，仅当字段为空或非编辑态才回填参数，避免覆盖已手动校准的数值
    if (this.editingId === '' || this.fTime.trim() === '') {
      this.fTime = `${parsed.durationSec}`;
    }
    if (parsed.weightG > 0 && (this.editingId === '' || this.fYield.trim() === '')) {
      this.fYield = parsed.weightG.toFixed(1);
    }
    if (parsed.tempC > 0 && (this.editingId === '' || this.fTemp.trim() === '')) {
      this.fTemp = `${parsed.tempC}`;
    }
    if (parsed.peakBar > 0 && (this.editingId === '' || this.fPressure.trim() === '')) {
      this.fPressure = `${parsed.peakBar}`;
    }
    if (parsed.profileName && parsed.profileName !== '实时直采') {
      if (this.editingId === '' || this.fCurve.trim() === '') {
        this.fCurve = parsed.profileName;
      }
      if (this.editingId === '') {
        this.fMode = inferModeFromProfile(parsed.profileName);
      }
    }
    this.onlineShotFiles = [];
    this.backupShotOptions = [];
    const profDisp: string = parsed.profileName ? ` · ${dispProfileName(parsed.profileName, this.profileAliases)}` : '';
    this.onToast(`已从${sourceLabel}补录曲线：${parsed.durationSec}s · ${parsed.peakBar.toFixed(1)} bar${profDisp}`);
  }

  private async handleLoadOnlineShots(): Promise<void> {
    if (this.machineHost.trim() === '') {
      this.onToast('请先在设置里填写咖啡机局域网地址');
      this.onOpenSettings();
      return;
    }
    this.importBusy = true;
    this.backupShotOptions = [];
    const list: OliwareShotFile[] = await fetchOliwareShotList(this.machineHost);
    this.importBusy = false;
    if (list.length === 0) {
      this.onToast('未获取到机内历史曲线（请确认机器待机且在线）');
      return;
    }
    this.onlineShotFiles = list.slice(0, 12);
    this.onToast(`已拉取最近 ${this.onlineShotFiles.length} 条机内记录，点选导入`);
  }

  private async handleSelectOnlineShot(fileName: string): Promise<void> {
    this.importBusy = true;
    const parsed: ParsedOliwareShot | null = await fetchOliwareShotProfile(this.machineHost, fileName);
    this.importBusy = false;
    if (parsed === null) {
      this.onToast(`读取 ${fileName} 失败（请确认机器处于待机态）`);
      return;
    }
    this.applyImportedShot(parsed, `咖啡机(${fileName})`);
  }

  private async handleImportFromBackup(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.importBusy = true;
    this.onlineShotFiles = [];
    const opts: BackupShotOption[] = await pickBackupShotProfiles(ctx);
    this.importBusy = false;
    if (opts.length === 0) {
      this.onToast('未在所选文件中找到可导入的萃取曲线');
      return;
    }
    if (opts.length === 1) {
      this.applyImportedShot(opts[0].parsed, '备份文件');
      return;
    }
    this.backupShotOptions = opts.slice(0, 15);
    this.onToast(`备份含 ${opts.length} 条曲线，请点选要补录的一条`);
  }

  @Builder
  capturedCurveCard() {
    Column() {
      Row() {
        Text(this.fScreenProfile !== null ? '已记录萃取曲线' : '补充萃取曲线')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text(this.fScreenProfile !== null ? '随本杯保存' : '支持在线 API / 备份')
          .tinyText(this.t().faint).margin({ left: 8 })
        Blank()
        if (this.fScreenProfile !== null) {
          Text('清除')
            .fontSize(12).fontColor(this.t().danger).padding({ left: 8, top: 2, bottom: 2 })
            .onClick(() => this.clearCapturedProfile())
        }
      }
      .width('100%')

      Row({ space: 8 }) {
        Button(this.importBusy ? '读取中…' : '从咖啡机补录')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .layoutWeight(1).height(34).fontSize(12.5)
          .enabled(!this.importBusy)
          .onClick(() => this.handleLoadOnlineShots())
        Button('从备份文件导入')
          .softBtn(this.t().soft, this.t().ink, this.t().line)
          .layoutWeight(1).height(34).fontSize(12.5)
          .enabled(!this.importBusy)
          .onClick(() => this.handleImportFromBackup())
      }
      .width('100%').margin({ top: 8 })

      if (this.onlineShotFiles.length > 0) {
        Column({ space: 4 }) {
          Row() {
            Text('选择机内历史 .bin（最新在前）').tinyText(this.t().muted)
            Blank()
            Text('收起').fontSize(11.5).fontColor(this.t().faint)
              .onClick(() => { this.onlineShotFiles = []; })
          }.width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.onlineShotFiles, (item: OliwareShotFile) => {
              Text(`${item.f} (${(item.sz / 1024).toFixed(1)}K)`)
                .fontSize(11.5).fontColor(this.t().brand)
                .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                .margin({ right: 6, bottom: 6 })
                .backgroundColor(this.t().field)
                .border({ width: 1, color: this.t().line }).borderRadius(12)
                .onClick(() => this.handleSelectOnlineShot(item.f))
            }, (item: OliwareShotFile) => item.f)
          }.width('100%').margin({ top: 4 })
        }
        .width('100%').padding(8).backgroundColor(this.t().soft).borderRadius(8).margin({ top: 8 })
      }

      if (this.backupShotOptions.length > 0) {
        Column({ space: 6 }) {
          Row() {
            Text('选择备份中的一条萃取曲线').tinyText(this.t().muted)
            Blank()
            Text('收起').fontSize(11.5).fontColor(this.t().faint)
              .onClick(() => { this.backupShotOptions = []; })
          }.width('100%')
          ForEach(this.backupShotOptions, (opt: BackupShotOption, idx: number) => {
            Row() {
              Column() {
                Text(opt.title).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(this.t().ink).maxLines(1)
                Text(opt.subtitle).tinyText(this.t().muted)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Text('选用').fontSize(12).fontColor(this.t().brand).padding({ left: 8 })
            }
            .width('100%').padding(8).backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.applyImportedShot(opt.parsed, '备份文件'))
          }, (opt: BackupShotOption, idx: number) => `${idx}:${opt.title}`)
        }
        .width('100%').padding(8).backgroundColor(this.t().soft).borderRadius(8).margin({ top: 8 })
      }

      if (this.fScreenProfile !== null) {
        ScreenProfileSection({
          profile: this.fScreenProfile,
          themeName: this.themeName,
          chartWidth: this.chartWidth
        })
      }
    }
    .cardBox(this.t().card, this.t().line)
  }

  @Builder
  advancedCard() {
    Column() {
      this.cardTitle('萃取细节', '按需填')
      if (this.fPreMode !== '无') {
        Row({ space: 8 }) {
          Column() {
            Text('预浸压力 bar（选填）').tinyText(this.t().muted).margin({ bottom: 3 })
            TextInput({ text: this.fPreBar })
              .type(InputType.NUMBER_DECIMAL)
              .height(36).fontSize(14).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(7)
              .padding({ left: 8, right: 8 })
              .onChange((v: string) => { this.fPreBar = v; })
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
          Column() {
            Text('预浸流速 ml/s（选填）').tinyText(this.t().muted).margin({ bottom: 3 })
            TextInput({ text: this.fPreFlow })
              .type(InputType.NUMBER_DECIMAL)
              .height(36).fontSize(14).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(7)
              .padding({ left: 8, right: 8 })
              .onChange((v: string) => { this.fPreFlow = v; })
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        Text(preBarHint(this.hasCurrentBean ? this.currentBeanRoast : '中烘', this.fPreMode))
          .tinyText(this.t().ok).margin({ top: 6 })
        Text('预浸档位和数值在上方「基础参数」里，默认沿用上次填的。')
          .tinyText(this.t().faint).margin({ top: 2 })
      }
      Row({ space: 8 }) {
        Column() {
          Text('建压速度').tinyText(this.t().muted).margin({ bottom: 3 })
          Select(RAMPS.map((x: string): SelectOption => { return { value: x }; }))
            .selected(RAMPS.indexOf(this.fRamp))
            .value(this.fRamp)
            .height(36).font({ size: 13 }).fontColor(this.t().ink)
            .onSelect((i: number) => { this.fRamp = RAMPS[i]; })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
        Column() {
          Text('磨豆机转速 RPM（选填）').tinyText(this.t().muted).margin({ bottom: 3 })
          TextInput({ text: this.fRpm })
            .type(InputType.NUMBER_DECIMAL)
            .height(36).fontSize(14).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(7)
            .padding({ left: 8, right: 8 })
            .onChange((v: string) => { this.fRpm = v; })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%').margin({ top: 10 })

      Column() {
        Text('研磨度备注（本机有效）').tinyText(this.t().muted).margin({ bottom: 3 })
        TextInput({ text: this.fGrindNote })
          .height(36).fontSize(14).fontColor(this.t().ink)
          .backgroundColor(this.t().field).borderRadius(7)
          .padding({ left: 8, right: 8 })
          .onChange((v: string) => { this.fGrindNote = v; })
      }
      .width('100%').alignItems(HorizontalAlign.Start).margin({ top: 8 })

      Text('其它（手动过程 / 水质 / 粉饼等，写一句即可）')
        .tinyText(this.t().muted).margin({ top: 10 })
      TextArea({ text: this.fMisc, placeholder: '例：纯净水；WDT+布粉；布粉均匀无结块' })
        .height(64).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(7)
        .onChange((v: string) => { this.fMisc = v; })
    }
    .cardBox(this.t().card, this.t().line)

    if (modeKind(this.presetId, this.fMode) === 'presetCurve') {
      Column() {
        this.cardTitle('机器内置曲线', '本机自带，无需分段')
        Text('曲线形状由机器决定，这里只记录名称。').tinyText(this.t().faint)
        TextInput({ text: this.fCurve, placeholder: '如：经典浓缩 / E61曲线' })
          .height(38).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
          .backgroundColor(this.t().field).borderRadius(7)
          .margin({ top: 8 })
          .onChange((v: string) => { this.fCurve = v; })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(CURVES, (c: string) => {
            this.chipBtn(c, this.fCurve === c, () => { this.fCurve = c; })
          }, (c: string) => c)
        }
        .width('100%').margin({ top: 8 })
      }
      .cardBox(this.t().card, this.t().line)
    }

    if (modeKind(this.presetId, this.fMode) === 'pressure' || modeKind(this.presetId, this.fMode) === 'flow') {
      Column() {
        Row() {
          Text('分段设定').fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Blank()
          Text(`${this.fMode} · ${this.segs.length} 段 · ${this.fSegKind === 'flow' ? '变流' : '变压'}`)
            .tinyText(this.t().faint)
        }
        .width('100%').margin({ bottom: 9 })

        Row() {
          Text('操作方式').tinyText(this.t().muted)
          Blank()
          Select([{ value: '预设分段' }, { value: '手动实时' }])
            .selected(this.fOpMode === '手动实时' ? 1 : 0)
            .value(this.fOpMode)
            .height(32).font({ size: 12 }).fontColor(this.t().ink)
            .onSelect((i: number) => {
              this.fOpMode = i === 1 ? '手动实时' : '预设分段';
            })
        }
        .width('100%')

        Text(this.fOpMode === '手动实时'
          ? '手动实时：曲线不可存，仅供参考。过程写在上方「其它」栏。'
          : '预设分段：逐段填设定值与截止。')
          .tinyText(this.t().faint).margin({ top: 4, bottom: 8 })

        if (this.fOpMode !== '手动实时') {
          ForEach(this.segs, (s: Seg, i: number) => {
            Column() {
              Row() {
                Text(`第 ${i + 1} 段`).fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                Blank()
                Text('删除这段').fontSize(11.5).fontColor(this.t().danger)
                  .onClick(() => this.delSeg(i))
              }
              .width('100%')

              Row({ space: 8 }) {
                Column() {
                  Text(this.fSegKind === 'flow' ? '目标流速 ml/s（设定）' : '压力 bar（设定）')
                    .tinyText(this.t().muted).margin({ bottom: 3 })
                  TextInput({ text: this.fSegKind === 'flow' ? s.flow : s.p })
                    .type(InputType.NUMBER_DECIMAL)
                    .height(36).fontSize(14).fontColor(this.t().ink)
                    .backgroundColor(this.t().field).borderRadius(7)
                    .padding({ left: 8, right: 8 })
                    .onChange((v: string) => this.setSeg(i, this.fSegKind === 'flow' ? 'flow' : 'p', v))
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)

                Column() {
                  Text('截止方式').tinyText(this.t().muted).margin({ bottom: 3 })
                  Select(TRIGS.map((x: string): SelectOption => { return { value: x }; }))
                    .selected(TRIGS.indexOf(s.trig))
                    .value(s.trig)
                    .height(36).font({ size: 12 }).fontColor(this.t().ink)
                    .onSelect((j: number) => this.setSeg(i, 'trig', TRIGS[j]))
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)
              }
              .width('100%').margin({ top: 6 })

              if (s.trig === '到液量' || s.trig === '到时间') {
                Column() {
                  Text(s.trig === '到液量' ? '截止液量 ml' : '截止时间 s').tinyText(this.t().muted).margin({ bottom: 3 })
                  TextInput({ text: s.until })
                    .type(InputType.NUMBER_DECIMAL)
                    .height(36).fontSize(14).fontColor(this.t().ink)
                    .backgroundColor(this.t().field).borderRadius(7)
                    .padding({ left: 8, right: 8 })
                    .onChange((v: string) => this.setSeg(i, 'until', v))
                }
                .width('100%').alignItems(HorizontalAlign.Start).margin({ top: 6 })
              } else {
                Column() {
                  Text('截止建议（选填，s 或 ml）').tinyText(this.t().muted).margin({ bottom: 3 })
                  TextInput({ text: s.sug, placeholder: '可不填' })
                    .height(36).fontSize(14).fontColor(this.t().ink)
                    .backgroundColor(this.t().field).borderRadius(7)
                    .padding({ left: 8, right: 8 })
                    .onChange((v: string) => this.setSeg(i, 'sug', v))
                }
                .width('100%').alignItems(HorizontalAlign.Start).margin({ top: 6 })
              }
            }
            .padding(9)
            .border({ width: 1, color: this.t().line })
            .borderRadius(8)
            .margin({ bottom: 8 })
          }, (s: Seg, i: number) => `${this.segRev}-${i}-${s.trig}`)

          Button('＋ 添加一段')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .width('100%')
            .onClick(() => this.addSeg())
        }
      }
      .cardBox(this.t().card, this.t().line)
    }
  }

  @Builder
  tasteCard() {
    Column() {
      this.cardTitle('这一杯怎么样', '风味词 + 星级')
      Text('风味描述词（可多选）').tinyText(this.t().muted)
      if (this.tags.length > 0) {
        Text('本次已选').tinyText(this.t().faint).margin({ top: 6 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.tags, (w: string) => {
            this.chipBtn(w, true, () => {
              this.tags = this.tags.filter((x: string): boolean => x !== w);
            })
          }, (w: string) => `sel-${w}`)
        }
        .width('100%')
      }

      Text('常用风味').tinyText(this.t().faint).margin({ top: 6 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(COMMON_TASTE, (w: string) => {
          if (this.tags.indexOf(w) < 0) {
            this.chipBtn(w, false, () => {
              this.tags = [...this.tags, w];
            })
          }
        }, (w: string) => `c-${w}`)
      }
      .width('100%')

      if (this.customTags.length > 0) {
        Text('我的词（自定义）').tinyText(this.t().faint).margin({ top: 4 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.customTags, (w: string) => {
            this.chipBtn(w, this.tags.indexOf(w) >= 0, () => {
              if (this.tags.indexOf(w) >= 0) {
                this.tags = this.tags.filter((x: string): boolean => x !== w);
              } else {
                this.tags = [...this.tags, w];
              }
            })
          }, (w: string) => `m-${w}`)
        }
        .width('100%')
      }

      Button(this.flavorFull ? '▴ 收起完整风味轮' : '▾ 展开完整 SCA 风味轮（10 类）')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .width('100%').margin({ top: 4 })
        .onClick(() => { this.flavorFull = !this.flavorFull; })

      if (this.flavorFull) {
        ForEach(FLAVORS, (g: FlavorGroup) => {
          Text(g.g).tinyText(this.t().faint).margin({ top: 6 })
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(g.w, (w: string) => {
              this.chipBtn(w, this.tags.indexOf(w) >= 0, () => {
                if (this.tags.indexOf(w) >= 0) {
                  this.tags = this.tags.filter((x: string): boolean => x !== w);
                } else {
                  this.tags = [...this.tags, w];
                }
              })
            }, (w: string) => `f-${w}`)
          }
          .width('100%')
        }, (g: FlavorGroup) => g.g)
      }

      Row({ space: 6 }) {
        TextInput({ text: this.newTag, placeholder: '自定义风味词，如：白桃、话梅' })
          .layoutWeight(1).height(36).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
          .backgroundColor(this.t().field).borderRadius(7)
          .onChange((v: string) => { this.newTag = v; })
        Button('＋ 加一个')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .height(36)
          .onClick(() => this.handleAddTag())
      }
      .width('100%').margin({ top: 8 })

      Row() {
        Text('总体满意度').tinyText(this.t().muted)
        Blank()
        ForEach([1, 2, 3, 4, 5], (n: number) => {
          Text(n <= this.star ? '★' : '☆')
            .fontSize(24)
            .fontColor(n <= this.star ? this.t().coffee : this.t().faint)
            .margin({ left: 3 })
            .onClick(() => { this.star = this.star === n ? 0 : n; })
        }, (n: number) => `s-${n}`)
      }
      .width('100%').margin({ top: 10 })

      Button(this.sensoryOpen ? '▾ 收起细化品鉴' : '▸ 细化品鉴（五维打分 + 缺陷，可选）')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .width('100%').margin({ top: 8 })
        .onClick(() => { this.sensoryOpen = !this.sensoryOpen; })

      if (this.sensoryOpen) {
        ForEach(SENS, (s: SensorDef) => {
          Row() {
            Text(s.label).fontSize(12.5).fontColor(this.t().ink).width(56)
            ForEach([1, 2, 3, 4, 5], (n: number) => {
              Text(`${n}`)
                .fontSize(12)
                .width(30).height(26).textAlign(TextAlign.Center)
                .fontColor(n <= sensorOf(this.sensory, s.key) ? this.t().onBrand : this.t().muted)
                .backgroundColor(n <= sensorOf(this.sensory, s.key) ? this.t().brand2 : this.t().chip)
                .borderRadius(6).margin({ right: 5 })
                .onClick(() => this.setSensory(s.key, n))
            }, (n: number) => `v-${s.key}-${n}`)
          }
          .width('100%').margin({ top: 5 })
        }, (s: SensorDef) => s.key)

        Text('缺陷（有才点，没有就空着）').tinyText(this.t().muted).margin({ top: 8 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(DEFECTS, (w: string) => {
            this.chipBtn(w, this.defects.indexOf(w) >= 0, () => {
              if (this.defects.indexOf(w) >= 0) {
                this.defects = this.defects.filter((x: string): boolean => x !== w);
              } else {
                this.defects = [...this.defects, w];
              }
            })
          }, (w: string) => `d-${w}`)
        }
        .width('100%')
      }

      Text('一句话备注').tinyText(this.t().muted).margin({ top: 8 })
      TextArea({ text: this.fNote, placeholder: '例：甜感回来，尾段稍苦，下次降 1 度' })
        .height(60).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(7)
        .onChange((v: string) => { this.fNote = v; })

      Button(this.tasters.length > 0 ? `家人品鉴（${this.tasters.length} 条）` : '＋ 添加家人品鉴（可选）')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .width('100%').margin({ top: 8 })
        .onClick(() => { this.tasterOpen = !this.tasterOpen; })

      if (this.tasterOpen) {
        ForEach(this.tasters, (t: Taster, i: number) => {
          Row() {
            Text(`${t.who}：`).fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text(t.text).fontSize(12.5).fontColor(this.t().muted).layoutWeight(1).maxLines(3)
            Text('×').fontSize(16).fontColor(this.t().danger).padding(6)
              .onClick(() => {
                this.tasters = this.tasters.filter((x: Taster, j: number): boolean => j !== i);
              })
          }
          .width('100%').padding({ top: 6, bottom: 6 })
        }, (t: Taster, i: number) => `${i}-${t.who}`)
        Row({ space: 6 }) {
          TextInput({ text: this.tWho, placeholder: '谁品鉴（如：家人）' })
            .layoutWeight(1).height(36).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
            .backgroundColor(this.t().field).borderRadius(7)
            .onChange((v: string) => { this.tWho = v; })
        }
        .width('100%').margin({ top: 4 })
        TextArea({ text: this.tText, placeholder: 'TA 的感受，可以多写几句' })
          .height(60).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
          .backgroundColor(this.t().field).borderRadius(7)
          .margin({ top: 6 })
          .onChange((v: string) => { this.tText = v; })
        Button('添加这条')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').margin({ top: 6 })
          .onClick(() => this.handleAddTaster())
      }
    }
    .cardBox(this.t().card, this.t().line)
  }

  build() {
    Scroll() {
      Column() {
        Column() {
          this.cardTitle('这一杯用哪支豆', (this.grinderName || '磨豆机').split(' · ')[0])
          if (this.beansCount === 0 || !this.hasCurrentBean) {
            Text('还没有咖啡豆档案').fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text('请到「豆仓」页新建一支，再回来记录')
              .tinyText(this.t().muted).margin({ top: 3 })
            Button('＋ 新建咖啡豆并建档')
              .softBtn(this.t().soft, this.t().brand, this.t().line)
              .width('100%').margin({ top: 10 })
              .onClick(() => this.onOpenNewBean())
          } else {
            Row() {
              if (this.currentBeanImg !== '') {
                Image(this.currentBeanImg)
                  .width(46).height(46).borderRadius(7).objectFit(ImageFit.Cover)
                  .margin({ right: 10 })
              }
              Column() {
                Text(this.currentBeanName)
                  .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${this.currentBeanRoast} · 烘焙 ${this.currentBeanRoastDate} · 本机 ${this.currentBeanShotCount} 杯`)
                  .tinyText(this.t().faint).margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start).layoutWeight(1)
              Text('更换 ▾')
                .fontSize(12.5).fontColor(this.t().brand)
                .backgroundColor(this.t().soft)
                .borderRadius(8)
                .border({ width: 1, color: this.t().line })
                .height(34).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
                .onClick(() => this.onOpenBeanPicker())
            }
            .width('100%')

            AgeProgressBar({
              roast: this.currentBeanRoast,
              roastDate: this.currentBeanRoastDate,
              themeName: this.themeName
            })

            Row() {
              Text('点「更换」搜索或筛选；买了新豆？').tinyText(this.t().muted)
              Text('＋ 新建咖啡豆')
                .fontSize(11.5).fontColor(this.t().brand)
                .onClick(() => this.onOpenNewBean())
            }
            .width('100%').margin({ top: 8 })
          }
        }
        .cardBox(this.t().card, this.t().line)

        Row({ space: 8 }) {
          Button('↺ 回到本豆基线')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .onClick(() => {
              const b: Bean | null = this.getCurrentBean();
              this.applySnapshot(b !== null ? b.baseline : DEFAULT_BASE);
              this.onToast('已回到本豆基线');
            })
          Button('↶ 带入同豆上一杯')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .onClick(() => this.fillFromLast())
        }
        .width('100%').margin({ bottom: 10 })

        MachineLiveCard({
          themeName: this.themeName,
          chartWidth: this.chartWidth,
          machineHost: this.machineHost,
          profileAliases: this.profileAliases,
          onDoseMeasured: (doseText: string) => {
            this.fDose = doseText;
          },
          onProfileCaptured: (profile: ScreenProfile, avgTemp: number, peakBar: number, yieldG: number, profileName: string, _brewTarget: number) => {
            this.fScreenProfile = profile;
            this.fTime = `${profile.duration}`;
            if (yieldG > 0) {
              this.fYield = yieldG.toFixed(1);
            }
            if (avgTemp > 0) {
              this.fTemp = `${avgTemp}`;
            }
            if (peakBar > 0) {
              this.fPressure = `${peakBar}`;
            }
            if (profileName !== '' && profileName !== '实时直采') {
              this.fCurve = profileName;
              this.fMode = inferModeFromProfile(profileName);
            }
          },
          onOpenSettings: () => this.onOpenSettings(),
          onToast: this.onToast
        })

        this.capturedCurveCard()

        Column() {
          this.cardTitle('基础参数', '只显示这一层')
          Row({ space: 8 }) {
            Column() {
              Text('粉量 g').tinyText(this.t().muted).margin({ bottom: 3 })
              TextInput({ text: this.fDose })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(14).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .padding({ left: 8, right: 8 })
                .onChange((v: string) => { this.fDose = v; })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            Column() {
              Text('研磨度').tinyText(this.t().muted).margin({ bottom: 3 })
              TextInput({ text: this.fGrind })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(14).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .padding({ left: 8, right: 8 })
                .onChange((v: string) => { this.fGrind = v; })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ bottom: 8 })

          Row({ space: 8 }) {
            Column() {
              Text('水温 ℃').tinyText(this.t().muted).margin({ bottom: 3 })
              TextInput({ text: this.fTemp })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(14).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .padding({ left: 8, right: 8 })
                .onChange((v: string) => { this.fTemp = v; })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            Column() {
              Text('液重 g≈ml').tinyText(this.t().muted).margin({ bottom: 3 })
              TextInput({ text: this.fYield })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(14).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .padding({ left: 8, right: 8 })
                .onChange((v: string) => { this.fYield = v; })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ bottom: 8 })

          Row({ space: 8 }) {
            Column() {
              Text('时间 s（首滴→末滴）').tinyText(this.t().muted).margin({ bottom: 3 })
              TextInput({ text: this.fTime })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(14).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .padding({ left: 8, right: 8 })
                .onChange((v: string) => { this.fTime = v; })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            Column() {
              Text('模式').tinyText(this.t().muted).margin({ bottom: 3 })
              Select(this.modes.map((m: string): SelectOption => { return { value: m }; }))
                .selected(Math.max(0, this.modes.indexOf(this.fMode)))
                .value(this.fMode)
                .height(36).font({ size: 13 }).fontColor(this.t().ink)
                .onSelect((i: number) => {
                  const m: string = this.modes[i];
                  this.fMode = m;
                  const k: string = modeKind(this.presetId, m);
                  if (k === 'flow' || k === 'pressure') {
                    this.fSegKind = k === 'flow' ? 'flow' : 'pressure';
                    this.fOpMode = '预设分段';
                  }
                  this.segs = segDefaults(this.presetId, m).map((s: Seg): Seg => copySeg(s));
                  this.segRev = this.segRev + 1;
                  this.onToast(`已切到「${m}」`);
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          Row() {
            Column() {
              Text('预浸泡').tinyText(this.t().muted)
              Row({ space: 6 }) {
                this.chipBtn('无', this.fPreMode === '无', () => { this.fPreMode = '无'; })
                this.chipBtn('时间', this.fPreMode === '时间', () => {
                  if (this.fPreMode !== '时间') {
                    this.fPreMode = '时间';
                    if (this.fPreVal === '' || num(this.fPreVal) <= 0) {
                      this.fPreVal = '4';
                    }
                  }
                })
                this.chipBtn('流量', this.fPreMode === '流量', () => {
                  if (this.fPreMode !== '流量') {
                    this.fPreMode = '流量';
                    if (this.fPreVal === '' || num(this.fPreVal) <= 0) {
                      this.fPreVal = '8';
                    }
                  }
                })
              }
              .margin({ top: 4 })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)

            if (this.fPreMode !== '无') {
              Column() {
                Text(this.fPreMode === '流量' ? '水量 ml（0–30）' : '时间 s（0–30）')
                  .tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fPreVal, placeholder: '0–30' })
                  .type(InputType.NUMBER_DECIMAL)
                  .height(36).width(96).fontSize(14).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .padding({ left: 8, right: 8 })
                  .onChange((v: string) => this.setPreVal(v))
              }
              .alignItems(HorizontalAlign.Start)
            } else {
              Text('不预浸').fontSize(12.5).fontColor(this.t().faint).margin({ top: 16 })
            }
          }
          .width('100%').margin({ top: 8 })

          Text(this.fPreMode === '无' ? '这杯不做预浸'
            : (this.fPreMode === '流量' ? '按进水计，非出杯液量；上限 30 ml' : '低压润粉秒数；上限 30 s'))
            .tinyText(this.t().faint).margin({ top: 4 })

          if (modeKind(this.presetId, this.fMode) === 'const' || modeKind(this.presetId, this.fMode) === 'constFlow') {
            Row({ space: 8 }) {
              Column() {
                Text(modeKind(this.presetId, this.fMode) === 'constFlow' ? '恒定流速 ml/s' : '恒定压力 bar')
                  .tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fPressure })
                  .type(InputType.NUMBER_DECIMAL)
                  .height(36).fontSize(14).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .padding({ left: 8, right: 8 })
                  .onChange((v: string) => { this.fPressure = v; })
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text('恒压/恒流填这里；变压/变流在下方「分段设定」里逐段填')
                .tinyText(this.t().faint).layoutWeight(1.2)
            }
            .width('100%').margin({ top: 8 })
          }

          Row() {
            Column() {
              Text('粉液比').tinyText(this.t().muted)
              Text(derive(this.fDose, this.fYield, this.fTime).ratio)
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            Column() {
              Text('平均流速 g/s≈ml/s').tinyText(this.t().muted)
              Text(derive(this.fDose, this.fYield, this.fTime).flow)
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ top: 10 })

          Text('秤自动填的时间＝首滴→末滴，约等于 28 s 萃取段；机器 3 s 预浸不算在内。')
            .tinyText(this.t().faint).margin({ top: 6 })
          Text('改完一个字段就停手，下一杯只动这一个。')
            .tinyText(this.t().faint).margin({ top: 8 })
        }
        .cardBox(this.t().card, this.t().line)

        Row() {
          Text('参数变化对比').tinyText(this.t().muted)
          Blank()
          this.chipBtn('同豆上一杯', this.cmpBase !== 'base', () => this.onChangeCmpBase('prev'))
          this.chipBtn('本豆基线', this.cmpBase === 'base', () => this.onChangeCmpBase('base'))
        }
        .width('100%').padding({ left: 4, right: 4 })

        Text(this.diffLine())
          .fontSize(12.5)
          .fontColor(this.diffLine().indexOf('⚠') >= 0 ? this.t().warn : this.t().muted)
          .padding(10)
          .width('100%')
          .backgroundColor(this.diffLine().indexOf('⚠') >= 0 ? this.t().warnbg : this.t().soft)
          .borderRadius(8)
          .margin({ bottom: 10 })

        Button(this.advOpen ? '▾ 收起进阶' : '▸ 展开进阶（预浸压力 / 分段变压变流）')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').margin({ bottom: 10 })
          .onClick(() => { this.advOpen = !this.advOpen; })

        if (this.advOpen) {
          this.advancedCard()
        }

        this.tasteCard()

        Button(this.editingId !== '' ? '保存这杯的修改' : '保存这一杯')
          .width('100%').height(46).fontSize(15).fontWeight(FontWeight.Bold)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
          .onClick(() => this.handleSave(false))

        if (this.justSaved) {
          Button('↻ 再记一杯')
            .width('100%').height(42).fontSize(14)
            .fontColor(this.t().ok).backgroundColor(this.t().okbg).borderRadius(10)
            .margin({ top: 8 })
            .onClick(() => {
              this.loadCurrentBeanBaseline();
              this.onToast('已回到本豆基线，想复刻上一杯请点「带入同豆上一杯」');
            })
        }
        Blank().height(16)
      }
      .width('100%')
      .constraintSize({ minHeight: '100%', maxWidth: this.isWide ? 940 : 1200 })
      .justifyContent(FlexAlign.Start)
      .padding({ left: this.isWide ? 22 : 12, right: this.isWide ? 22 : 12, top: this.isWide ? 18 : 12 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
  }
}

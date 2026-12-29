/**
 * 兄弟 Brother PT-P300BT 分装冷冻豆标签打印弹窗：
 * - 所见即所得的 12mm / 9mm / 6mm TZe 标签带预览
 * - 支持整包（总重）与一大包分装 N 小包（每张自动带 1/N、N/N 与各包克重）
 * - 自动带入豆名、烘焙度、烘焙/冷冻日期、赏味截止、批次、杯数估算与推荐方案
 * - 支持自动列出已配对蓝牙设备（优先置顶 PT-P300BT）并支持 1–10 份/最多 20 包连续打印
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import {
  BeanLabelPage, ensureBluetoothPermission, hasBluetoothPermission, isBluetoothOn, listPairedPrinters,
  PairedBtDevice, printToBrotherP300BT
} from '../data/BrotherPrinter';
import { recordRecentError } from '../data/ErrorCenter';
import { Bean, RestRuleItem, Theme, themeOf } from '../model/Model';
import { addDaysIso, daysSince, dispProfileName, effectiveRestWindow, iso, todayIso } from '../model/Logic';

const MAX_SPLIT_PACKS: number = 20;
const LABEL_PREF_NAME: string = 'cuizhi_label_prefs';
const LABEL_TEMPLATE_KEY: string = 'template_json';
const LABEL_PRESETS_KEY: string = 'presets_json';

interface LabelTemplateRaw {
  tapeWidthMm?: number;
  autoCut?: boolean;
  doseG?: string;
  includeAge?: boolean;
  includeBestBefore?: boolean;
  includeFreezeDate?: boolean;
  includeBatch?: boolean;
  includeProfile?: boolean;
  includeThawWarn?: boolean;
  includeThawTip?: boolean;
  copies?: number;
  packMode?: string;
  packCount?: number;
  evenSplit?: boolean;
}

interface LabelTemplateSave {
  name?: string;
  tapeWidthMm: number;
  autoCut: boolean;
  doseG: string;
  includeAge: boolean;
  includeBestBefore: boolean;
  includeFreezeDate: boolean;
  includeBatch: boolean;
  includeProfile: boolean;
  includeThawWarn: boolean;
  includeThawTip: boolean;
  copies: number;
  packMode: string;
  packCount: number;
  evenSplit: boolean;
}

@Component
export struct LabelPrintSheet {
  @Prop themeName: string = 'obsidian';
  @Prop bean: Bean | null = null;
  @Prop profileAliases: Record<string, string> = {};
  @Prop restRules: Record<string, RestRuleItem> = {};

  onClose: () => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State line1: string = '';
  @State presets: LabelTemplateSave[] = [];
  @State presetName: string = '';
  @State previewIdx: number = 0;
  @State packMode: string = 'whole'; // whole | split
  @State totalG: string = '';
  @State packCount: number = 2;
  @State evenSplit: boolean = true;
  @State splitWeights: string[] = ['', ''];
  @State freezeDateIso: string = todayIso();
  @State doseG: string = '18g';
  @State includeAge: boolean = true;
  @State includeBestBefore: boolean = true;
  @State includeFreezeDate: boolean = true;
  @State includeBatch: boolean = true;
  @State includeProfile: boolean = true;
  @State includeThawWarn: boolean = true;
  @State includeThawTip: boolean = false;
  @State tapeWidthMm: number = 12;
  @State copies: number = 1;
  @State autoCut: boolean = true;
  @State showAllBt: boolean = false;
  @State devices: PairedBtDevice[] = [];
  @State selMac: string = '';
  @State printing: boolean = false;
  @State statusHint: string = '';

  private closed: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  aboutToAppear(): void {
    this.closed = false;
    this.initLabelFromBean();
    this.loadTemplatePrefs();
    this.refreshDevices(false);
  }

  aboutToDisappear(): void {
    this.closed = true;
  }

  private shortDate(iso: string): string {
    const s: string = (iso || '').trim();
    if (s.length >= 10 && s.charAt(4) === '-') {
      return s.slice(5, 10);
    }
    return s;
  }

  private async loadTemplatePrefs(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, LABEL_PREF_NAME);
      const raw: string = String(await pref.get(LABEL_TEMPLATE_KEY, '{}'));
      const j: LabelTemplateRaw = JSON.parse(raw) as LabelTemplateRaw;
      if (j === null || typeof j !== 'object') {
        return;
      }
      if (j.tapeWidthMm === 6 || j.tapeWidthMm === 9 || j.tapeWidthMm === 12) {
        this.tapeWidthMm = j.tapeWidthMm;
      }
      if (typeof j.autoCut === 'boolean') { this.autoCut = j.autoCut; }
      if (typeof j.doseG === 'string') { this.doseG = j.doseG; }
      if (typeof j.includeAge === 'boolean') { this.includeAge = j.includeAge; }
      if (typeof j.includeBestBefore === 'boolean') { this.includeBestBefore = j.includeBestBefore; }
      if (typeof j.includeFreezeDate === 'boolean') { this.includeFreezeDate = j.includeFreezeDate; }
      if (typeof j.includeBatch === 'boolean') { this.includeBatch = j.includeBatch; }
      if (typeof j.includeProfile === 'boolean') { this.includeProfile = j.includeProfile; }
      if (typeof j.includeThawWarn === 'boolean') { this.includeThawWarn = j.includeThawWarn; }
      if (typeof j.includeThawTip === 'boolean') { this.includeThawTip = j.includeThawTip; }
      if (typeof j.copies === 'number' && isFinite(j.copies)) {
        this.copies = Math.max(1, Math.min(10, Math.round(j.copies)));
      }
      if (typeof j.packCount === 'number' && isFinite(j.packCount)) {
        this.packCount = Math.max(2, Math.min(MAX_SPLIT_PACKS, Math.round(j.packCount)));
      }
      if (typeof j.evenSplit === 'boolean') { this.evenSplit = j.evenSplit; }
      if (j.packMode === 'whole' || j.packMode === 'split') { this.packMode = j.packMode; }
      this.syncSplitWeights();
      const rawPresets: string = String(await pref.get(LABEL_PRESETS_KEY, '[]'));
      const arr: LabelTemplateSave[] = JSON.parse(rawPresets) as LabelTemplateSave[];
      if (Array.isArray(arr)) {
        const clean: LabelTemplateSave[] = [];
        for (let i: number = 0; i < arr.length && i < 10; i++) {
          const it: LabelTemplateSave = arr[i];
          if (it !== null && typeof it === 'object' && typeof it.name === 'string' && it.name.trim() !== '') {
            clean.push(it);
          }
        }
        this.presets = clean;
      }
    } catch (_e) {
      // 首次使用无模板时忽略
    }
  }

  private async saveTemplatePrefs(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, LABEL_PREF_NAME);
      const saved: LabelTemplateSave = {
        tapeWidthMm: this.tapeWidthMm,
        autoCut: this.autoCut,
        doseG: this.doseG,
        includeAge: this.includeAge,
        includeBestBefore: this.includeBestBefore,
        includeFreezeDate: this.includeFreezeDate,
        includeBatch: this.includeBatch,
        includeProfile: this.includeProfile,
        includeThawWarn: this.includeThawWarn,
        includeThawTip: this.includeThawTip,
        copies: this.copies,
        packMode: this.packMode,
        packCount: this.packCount,
        evenSplit: this.evenSplit
      };
      await pref.put(LABEL_TEMPLATE_KEY, JSON.stringify(saved));
      await pref.flush();
    } catch (_e) {
      // ignore
    }
  }

  private applyTemplate(t: LabelTemplateSave): void {
    if (t.tapeWidthMm === 6 || t.tapeWidthMm === 9 || t.tapeWidthMm === 12) {
      this.tapeWidthMm = t.tapeWidthMm;
    }
    if (typeof t.autoCut === 'boolean') { this.autoCut = t.autoCut; }
    if (typeof t.doseG === 'string') { this.doseG = t.doseG; }
    if (typeof t.includeAge === 'boolean') { this.includeAge = t.includeAge; }
    if (typeof t.includeBestBefore === 'boolean') { this.includeBestBefore = t.includeBestBefore; }
    if (typeof t.includeFreezeDate === 'boolean') { this.includeFreezeDate = t.includeFreezeDate; }
    if (typeof t.includeBatch === 'boolean') { this.includeBatch = t.includeBatch; }
    if (typeof t.includeProfile === 'boolean') { this.includeProfile = t.includeProfile; }
    if (typeof t.includeThawWarn === 'boolean') { this.includeThawWarn = t.includeThawWarn; }
    if (typeof t.includeThawTip === 'boolean') { this.includeThawTip = t.includeThawTip; }
    if (typeof t.copies === 'number' && isFinite(t.copies)) {
      this.copies = Math.max(1, Math.min(10, Math.round(t.copies)));
    }
    if (typeof t.packCount === 'number' && isFinite(t.packCount)) {
      this.packCount = Math.max(2, Math.min(MAX_SPLIT_PACKS, Math.round(t.packCount)));
    }
    if (typeof t.evenSplit === 'boolean') { this.evenSplit = t.evenSplit; }
    if (t.packMode === 'whole' || t.packMode === 'split') { this.packMode = t.packMode; }
    this.previewIdx = 0;
    this.syncSplitWeights();
  }

  private buildCurrentTemplate(name: string): LabelTemplateSave {
    return {
      name: name,
      tapeWidthMm: this.tapeWidthMm,
      autoCut: this.autoCut,
      doseG: this.doseG,
      includeAge: this.includeAge,
      includeBestBefore: this.includeBestBefore,
      includeFreezeDate: this.includeFreezeDate,
      includeBatch: this.includeBatch,
      includeProfile: this.includeProfile,
      includeThawWarn: this.includeThawWarn,
      includeThawTip: this.includeThawTip,
      copies: this.copies,
      packMode: this.packMode,
      packCount: this.packCount,
      evenSplit: this.evenSplit
    };
  }

  private async saveTemplatePreset(): Promise<void> {
    const name: string = this.presetName.trim();
    if (name === '') {
      this.onToast('请先填写模板名称');
      return;
    }
    const entry: LabelTemplateSave = this.buildCurrentTemplate(name.slice(0, 16));
    const next: LabelTemplateSave[] = [entry];
    for (let i: number = 0; i < this.presets.length && next.length < 10; i++) {
      if (this.presets[i].name !== entry.name) {
        next.push(this.presets[i]);
      }
    }
    this.presets = next;
    this.presetName = '';
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, LABEL_PREF_NAME);
      await pref.put(LABEL_PRESETS_KEY, JSON.stringify(next));
      await pref.flush();
    } catch (_e) {
      // ignore
    }
    this.onToast(`已保存标签模板「${entry.name}」`);
  }

  private async deleteTemplatePreset(name: string): Promise<void> {
    const next: LabelTemplateSave[] = [];
    for (let i: number = 0; i < this.presets.length; i++) {
      if (this.presets[i].name !== name) {
        next.push(this.presets[i]);
      }
    }
    this.presets = next;
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, LABEL_PREF_NAME);
      await pref.put(LABEL_PRESETS_KEY, JSON.stringify(next));
      await pref.flush();
    } catch (_e) {
      // ignore
    }
  }

  private doseValue(): number {
    return this.parsePositive(this.doseG.replace('g', ''));
  }

  private suggestedPackCount(): number {
    const total: number = this.parsePositive(this.totalG);
    const dose: number = this.doseValue();
    if (total <= 0 || dose <= 0) {
      return 2;
    }
    return Math.max(2, Math.min(MAX_SPLIT_PACKS, Math.round(total / dose)));
  }

  private parsePositive(raw: string): number {
    const t: string = (raw || '').trim();
    if (t === '') {
      return 0;
    }
    const n: number = Number(t);
    return isFinite(n) && n > 0 ? n : 0;
  }

  private fmtWeight(n: number): string {
    const r: number = Math.round(n * 10) / 10;
    return Math.round(r) === r ? `${Math.round(r)}` : `${r}`;
  }

  private syncSplitWeights(): void {
    const n: number = Math.max(2, Math.min(MAX_SPLIT_PACKS, Math.round(this.packCount)));
    if (this.evenSplit) {
      const total: number = this.parsePositive(this.totalG);
      const next: string[] = [];
      if (total <= 0) {
        for (let i: number = 0; i < n; i++) {
          next.push('');
        }
      } else {
        const per: number = Math.round((total / n) * 10) / 10;
        let used: number = 0;
        for (let i: number = 0; i < n; i++) {
          if (i === n - 1) {
            next.push(this.fmtWeight(Math.max(0.1, Math.round((total - used) * 10) / 10)));
          } else {
            next.push(this.fmtWeight(per));
            used += per;
          }
        }
      }
      this.splitWeights = next;
      return;
    }
    const next2: string[] = [];
    for (let i: number = 0; i < n; i++) {
      next2.push(i < this.splitWeights.length ? this.splitWeights[i] : '');
    }
    this.splitWeights = next2;
  }

  private initLabelFromBean(): void {
    const b: Bean | null = this.bean;
    if (b === null) {
      this.line1 = '精品咖啡豆';
      this.totalG = '';
    } else {
      const roastPart: string = b.roast && b.roast.trim() !== '' ? ` · ${b.roast.trim()}` : '';
      this.line1 = `${b.name}${roastPart}`;
      this.totalG = (b.packG || '').trim();
      // 冷冻豆默认以「赏至截止日」代替会过期的「养 N 天」
      this.includeAge = b.storageMode !== '冷冻';
    }
    this.packMode = 'whole';
    this.packCount = 2;
    this.evenSplit = true;
    this.syncSplitWeights();
  }

  private bestBeforeIso(): string {
    const b: Bean | null = this.bean;
    if (b === null || !b.roastDate || b.roastDate.trim() === '') {
      return '';
    }
    const w = effectiveRestWindow(b, this.restRules);
    return addDaysIso(b.roastDate, w.max);
  }

  private buildLine2For(index: number, count: number, weightG: number): string {
    const b: Bean | null = this.bean;
    const parts: string[] = [];
    if (this.packMode === 'split') {
      parts.push(`分装${index + 1}/${count}`);
    } else {
      parts.push('整包');
    }
    if (weightG > 0) {
      parts.push(`${this.fmtWeight(weightG)}g`);
    }
    if (b !== null && b.roastDate && b.roastDate.trim() !== '') {
      parts.push(`烘${this.shortDate(b.roastDate)}`);
      if (this.includeAge) {
        const age: number = daysSince(b.roastDate);
        if (age >= 0) {
          parts.push(`养${age}天`);
        }
      }
    }
    if (this.includeBestBefore) {
      const endIso: string = this.bestBeforeIso();
      if (endIso !== '') {
        parts.push(`赏至${this.shortDate(endIso)}`);
      }
    }
    if (this.includeFreezeDate) {
      parts.push(`冻${this.shortDate(this.freezeDateIso !== '' ? this.freezeDateIso : todayIso())}`);
    }
    if (this.includeBatch && b !== null && b.batches !== undefined && b.batches.length > 1) {
      parts.push(`第${b.batches.length}批`);
    }
    const dose: number = this.doseValue();
    if (dose > 0 && weightG > 0) {
      const cups: number = Math.max(1, Math.round(weightG / dose));
      parts.push(`约${cups}杯(${dose}g)`);
    }
    if (this.includeProfile && b !== null && b.defaultProfile && b.defaultProfile.trim() !== '') {
      parts.push(dispProfileName(b.defaultProfile, this.profileAliases));
    }
    if (this.includeThawWarn) {
      parts.push('勿复冻');
    }
    if (this.includeThawTip) {
      parts.push('解冻7天内饮');
    }
    return parts.join(' · ');
  }

  private totalLabelCount(): number {
    if (this.packMode === 'split') {
      return Math.max(2, Math.min(MAX_SPLIT_PACKS, Math.round(this.packCount)));
    }
    return Math.max(1, Math.min(10, Math.round(this.copies)));
  }

  private previewLine2(): string {
    if (this.packMode === 'split') {
      const n: number = this.totalLabelCount();
      const idx: number = Math.max(0, Math.min(this.previewIdx, n - 1));
      const w: string = idx < this.splitWeights.length ? this.splitWeights[idx] : '';
      return this.buildLine2For(idx, n, this.parsePositive(w));
    }
    return this.buildLine2For(0, 1, this.parsePositive(this.totalG));
  }

  private stepPreview(delta: number): void {
    const n: number = this.totalLabelCount();
    if (n <= 1) {
      return;
    }
    this.previewIdx = ((this.previewIdx + delta) % n + n) % n;
  }

  private updateSplitWeight(idx: number, v: string): void {
    const next: string[] = [];
    for (let i: number = 0; i < this.splitWeights.length; i++) {
      next.push(i === idx ? v : this.splitWeights[i]);
    }
    this.splitWeights = next;
  }

  private splitSummaryText(): string {
    if (!this.evenSplit) {
      return '逐包填写实际克重（称重后填）';
    }
    if (this.splitWeights.length === 0 || this.splitWeights[0] === '') {
      return '请填写分装总重';
    }
    const first: string = this.splitWeights[0];
    const last: string = this.splitWeights[this.splitWeights.length - 1];
    if (first === last) {
      return `均分：每包约 ${first} g`;
    }
    return `均分：每包 ${first} g，末包 ${last} g`;
  }

  private visibleDevices(): PairedBtDevice[] {
    const brothers: PairedBtDevice[] = this.devices.filter((d: PairedBtDevice): boolean => d.isBrother);
    if (brothers.length > 0 && !this.showAllBt) {
      return brothers;
    }
    return this.devices;
  }

  private hiddenBtCount(): number {
    const brothers: PairedBtDevice[] = this.devices.filter((d: PairedBtDevice): boolean => d.isBrother);
    return brothers.length > 0 ? Math.max(0, this.devices.length - brothers.length) : 0;
  }

  private async refreshDevices(requestPerm: boolean = true): Promise<void> {
    if (!hasBluetoothPermission()) {
      if (!requestPerm) {
        this.statusHint = '请点击「刷新」授权蓝牙并读取已配对的 PT-P300BT';
        return;
      }
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const permOk: boolean = await ensureBluetoothPermission(ctx);
      if (this.closed) {
        return;
      }
      if (!permOk) {
        this.statusHint = '未获取蓝牙权限，请在系统设置中授权蓝牙';
        return;
      }
    }
    if (!isBluetoothOn()) {
      this.statusHint = '蓝牙未开启，请先打开手机蓝牙';
      this.devices = [];
      return;
    }
    const list: PairedBtDevice[] = listPairedPrinters();
    if (this.closed) {
      return;
    }
    this.devices = list;
    if (list.length === 0) {
      this.statusHint = '未找到已配对蓝牙设备，请先在系统蓝牙中配对 PT-P300BT';
      this.selMac = '';
      return;
    }
    const brother: PairedBtDevice | undefined = list.find((d: PairedBtDevice): boolean => d.isBrother);
    if (brother !== undefined) {
      this.selMac = brother.mac;
      this.statusHint = `已自动选中 ${brother.name}`;
    } else {
      if (this.selMac === '' || !list.some((d: PairedBtDevice): boolean => d.mac === this.selMac)) {
        this.selMac = list[0].mac;
      }
      this.statusHint = '未匹配到名称含 PT-P300BT 的设备，请确认已在系统蓝牙配对或手动选择';
    }
  }

  private async handlePrint(): Promise<void> {
    if (this.printing) {
      return;
    }
    if (!hasBluetoothPermission()) {
      await this.refreshDevices(true);
      if (this.closed || this.selMac === '') {
        return;
      }
    }
    if (this.selMac === '') {
      this.onToast('请先在系统蓝牙中配对 PT-P300BT 后点刷新');
      return;
    }
    const isSplit: boolean = this.packMode === 'split';
    if (isSplit) {
      const n: number = this.totalLabelCount();
      for (let i: number = 0; i < n; i++) {
        const w: string = i < this.splitWeights.length ? this.splitWeights[i] : '';
        if (this.parsePositive(w) <= 0) {
          this.onToast(`请填写第 ${i + 1} 包的有效分装克重`);
          return;
        }
      }
    }
    const count: number = this.totalLabelCount();
    const kind: string = isSplit ? `分装标签 ${count} 张` : `整包标签 ${count} 张`;
    this.getUIContext().showAlertDialog({
      title: '确认打印标签',
      message: `将向 ${this.selMac} 发送 ${kind}（${this.tapeWidthMm}mm TZe · ${this.autoCut ? '自动裁切' : '连打不裁切'}），确认发送？`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '开始打印',
        action: () => {
          this.startPrintJob(count, isSplit);
        }
      }
    });
  }

  private async startPrintJob(count: number, isSplit: boolean): Promise<void> {
    if (this.printing) {
      return;
    }
    this.saveTemplatePrefs();
    this.printing = true;
    this.statusHint = `正在发送 ${count} 张标签至 PT-P300BT，请勿关闭弹窗…`;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let err: string = '';
    if (isSplit) {
      const pageLine1: string = this.line1.trim() || '咖啡豆';
      const pages: BeanLabelPage[] = [];
      for (let i: number = 0; i < count; i++) {
        const w: number = this.parsePositive(this.splitWeights[i]);
        pages.push({ line1: pageLine1, line2: this.buildLine2For(i, count, w) });
      }
      err = await printToBrotherP300BT(ctx, this.selMac, {
        line1: pageLine1,
        line2: '',
        tapeWidthMm: this.tapeWidthMm,
        copies: 1,
        autoCut: this.autoCut,
        pages: pages
      });
    } else {
      err = await printToBrotherP300BT(ctx, this.selMac, {
        line1: this.line1,
        line2: this.buildLine2For(0, 1, this.parsePositive(this.totalG)),
        tapeWidthMm: this.tapeWidthMm,
        copies: count,
        autoCut: this.autoCut
      });
    }
    if (this.closed) {
      return;
    }
    this.printing = false;
    if (err === '') {
      this.statusHint = `已发送 ${count} 张标签，打印机出纸裁切中`;
      this.onToast(`已发送 ${count} 张豆卡标签到 PT-P300BT`);
    } else {
      this.statusHint = err;
      this.onToast(`打印失败：${err}`);
      recordRecentError(ctx, '蓝牙打印', err);
    }
  }

  @Builder
  optionChip(label: string, on: boolean, onTap: () => void) {
    Text(label)
      .fontSize(12)
      .fontWeight(on ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(on ? this.t().onBrand : this.t().ink)
      .height(36).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
      .backgroundColor(on ? this.t().brand : this.t().field)
      .borderRadius(18)
      .margin({ right: 6, bottom: 6 })
      .onClick(onTap)
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          Text('打印分装豆标签 · PT-P300BT')
            .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('Brother P-touch Cube 蓝牙热转印（12/9/6mm TZe）')
            .fontSize(11).fontColor(this.t().faint)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        Text('✕')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().muted)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(14)
          .opacity(this.printing ? 0.4 : 1)
          .onClick(() => {
            if (this.printing) {
              this.onToast('正在发送打印数据，请稍候…');
              return;
            }
            this.saveTemplatePrefs();
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12 })

      Scroll() {
        Column({ space: 10 }) {
          // 1. TZe 标签带实时预览
          Column({ space: 6 }) {
            Row() {
              Text(`标签带预览（${this.tapeWidthMm}mm TZe${this.packMode === 'split' ? ` · 第${Math.min(this.previewIdx, this.totalLabelCount() - 1) + 1}/${this.totalLabelCount()}张` : ''}）`)
                .fontSize(11.5).fontColor(this.t().muted)
              if (this.packMode === 'split' && this.totalLabelCount() > 1) {
                Text('‹').fontSize(15).fontColor(this.t().ink)
                  .width(24).height(24).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(12)
                  .onClick(() => this.stepPreview(-1))
                Text('›').fontSize(15).fontColor(this.t().ink)
                  .width(24).height(24).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(12)
                  .onClick(() => this.stepPreview(1))
              }
              Blank()
              Text(this.autoCut ? '黑字白底 · 自动裁切' : '黑字白底 · 手动裁切（省带）')
                .fontSize(10.5).fontColor(this.t().faint)
            }.width('100%')

            Column({ space: 2 }) {
              Text(this.line1 || '咖啡豆')
                .fontSize(this.tapeWidthMm === 6 ? 13 : (this.tapeWidthMm === 9 ? 15 : 17))
                .fontWeight(FontWeight.Bold)
                .fontColor('#111111')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.previewLine2() !== '') {
                Text(this.previewLine2())
                  .fontSize(this.tapeWidthMm === 6 ? 10 : 12)
                  .fontColor('#222222')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor('#FFFFFF')
            .border({ width: 1.5, color: '#D6D0C6', style: BorderStyle.Dashed })
            .borderRadius(8)

            if (this.packMode === 'split') {
              Text(`共 ${this.totalLabelCount()} 张：每张自动带「分装 i/${this.totalLabelCount()} · 克重」，豆名与日期一致`)
                .fontSize(10.5).fontColor(this.t().faint).width('100%')
            }
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 2. 标签内容定制
          Column({ space: 8 }) {
            Text('第一行主标题（豆名 / 烘焙度）').fontSize(11.5).fontColor(this.t().muted)
            TextInput({ text: this.line1, placeholder: '如 耶加雪菲 · 浅烘' })
              .height(36).fontSize(13.5).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(10)
              .padding({ left: 10, right: 10 })
              .onChange((v: string) => { this.line1 = v; })

            if (this.presets.length > 0) {
              Text('已保存标签模板').fontSize(11.5).fontColor(this.t().muted)
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.presets, (tpl: LabelTemplateSave) => {
                  Row({ space: 4 }) {
                    Text(tpl.name || '模板')
                      .fontSize(12).fontColor(this.t().ink)
                      .onClick(() => {
                        this.applyTemplate(tpl);
                        this.onToast(`已套用模板「${tpl.name || ''}」`);
                      })
                    Text('×')
                      .fontSize(12).fontColor(this.t().muted)
                      .padding({ left: 2, right: 2 })
                      .onClick(() => this.deleteTemplatePreset(tpl.name || ''))
                  }
                  .height(36).padding({ left: 12, right: 8 })
                  .backgroundColor(this.t().field).borderRadius(18)
                  .margin({ right: 6, bottom: 6 })
                }, (tpl: LabelTemplateSave) => `preset-${tpl.name || ''}`)
              }.width('100%')
            }
            Row({ space: 6 }) {
              TextInput({ text: this.presetName, placeholder: '模板名，如 整包500g / 18g单份 / 分两包' })
                .height(36).fontSize(12.5).fontColor(this.t().ink)
                .placeholderColor(this.t().faint)
                .backgroundColor(this.t().field).borderRadius(10)
                .padding({ left: 10, right: 10 })
                .layoutWeight(1)
                .onChange((v: string) => { this.presetName = v; })
              Text('存为模板')
                .fontSize(12).fontColor(this.t().brand)
                .height(36).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
                .backgroundColor(this.t().soft).borderRadius(18)
                .onClick(() => { this.saveTemplatePreset(); })
            }.width('100%')

            Text('包装方式').fontSize(11.5).fontColor(this.t().muted)
            Row({ space: 6 }) {
              this.optionChip('整包', this.packMode === 'whole', () => { this.packMode = 'whole'; })
              this.optionChip('分装 N 包', this.packMode === 'split', () => {
                this.packMode = 'split';
                this.syncSplitWeights();
              })
              Blank()
            }.width('100%')

            Row({ space: 6 }) {
              Text('冷冻/分装日期').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text(this.freezeDateIso)
                .fontSize(13).fontColor(this.includeFreezeDate ? this.t().ink : this.t().faint)
                .padding({ left: 12, right: 10, top: 8, bottom: 8 })
                .backgroundColor(this.t().field).borderRadius(10)
                .border({ width: 1, color: this.t().line })
                .onClick(() => {
                  this.getUIContext().showDatePickerDialog({
                    start: new Date(2024, 0, 1),
                    end: new Date(2035, 11, 31),
                    selected: new Date(`${this.freezeDateIso}T00:00:00`),
                    onDateAccept: (v: Date) => { this.freezeDateIso = iso(v); }
                  });
                })
              Text('›').fontSize(16).fontColor(this.t().faint)
            }.width('100%')

            Row({ space: 6 }) {
              Text(this.packMode === 'split' ? '分装总重' : '整包克重').fontSize(12).fontColor(this.t().muted)
              Blank()
              TextInput({
                text: this.totalG,
                placeholder: this.packMode === 'split' ? '如 227' : '如 500，可留空'
              })
                .type(InputType.NUMBER_DECIMAL)
                .height(36).fontSize(13).fontColor(this.t().ink)
                .placeholderColor(this.t().faint)
                .textAlign(TextAlign.End)
                .backgroundColor(this.t().field).borderRadius(10)
                .padding({ left: 10, right: 10 })
                .width(120)
                .onChange((v: string) => {
                  this.totalG = v;
                  this.syncSplitWeights();
                })
              Text('g').fontSize(12).fontColor(this.t().muted)
            }.width('100%')

            if (this.packMode === 'split') {
              Row({ space: 6 }) {
                Text('分装包数').fontSize(12).fontColor(this.t().muted)
                Blank()
                Text('−')
                  .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .width(28).height(26).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onClick(() => {
                    this.packCount = Math.max(2, this.packCount - 1);
                    this.syncSplitWeights();
                  })
                Text(`${this.totalLabelCount()} 包`)
                  .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
                  .width(56).textAlign(TextAlign.Center)
                Text('+')
                  .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .width(28).height(26).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onClick(() => {
                    this.packCount = Math.min(MAX_SPLIT_PACKS, this.packCount + 1);
                    this.syncSplitWeights();
                  })
              }.width('100%')

              if (this.doseValue() > 0 && this.parsePositive(this.totalG) > 0) {
                Row({ space: 6 }) {
                  Text(`按每杯 ${this.doseValue()}g 约可分 ${this.suggestedPackCount()} 包`)
                    .fontSize(11.5).fontColor(this.t().muted).layoutWeight(1)
                  Text('套用')
                    .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().brand)
                    .height(36).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
                    .backgroundColor(this.t().soft).borderRadius(16)
                    .onClick(() => {
                      this.packCount = this.suggestedPackCount();
                      this.evenSplit = true;
                      this.syncSplitWeights();
                    })
                }.width('100%')
              }

              Row({ space: 6 }) {
                Column({ space: 1 }) {
                  Text('按总重均分').fontSize(12).fontColor(this.t().muted)
                  Text(this.splitSummaryText()).fontSize(10.5).fontColor(this.t().faint)
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.evenSplit })
                  .selectedColor(this.t().brand)
                  .onChange((v: boolean) => {
                    this.evenSplit = v;
                    this.syncSplitWeights();
                  })
              }.width('100%')

              if (!this.evenSplit) {
                ForEach(this.splitWeights, (w: string, idx: number) => {
                  Row({ space: 6 }) {
                    Text(`第 ${idx + 1} 包`).fontSize(12).fontColor(this.t().muted).width(58)
                    TextInput({ text: w, placeholder: '克重' })
                      .type(InputType.NUMBER_DECIMAL)
                      .height(34).fontSize(12.5).fontColor(this.t().ink)
                      .placeholderColor(this.t().faint)
                      .textAlign(TextAlign.End)
                      .backgroundColor(this.t().field).borderRadius(9)
                      .padding({ left: 10, right: 10 })
                      .layoutWeight(1)
                      .onChange((v: string) => { this.updateSplitWeight(idx, v); })
                    Text('g').fontSize(12).fontColor(this.t().muted)
                  }.width('100%')
                }, (_w: string, idx: number) => `pack-${idx}`)
              }
            }

            Row({ space: 6 }) {
              Text('每杯粉量（估杯数）').fontSize(12).fontColor(this.t().muted)
              Blank()
              ForEach(['15g', '18g', '20g', '22g', ''], (g: string) => {
                Text(g === '' ? '不估' : g)
                  .fontSize(11.5)
                  .fontColor(this.doseG === g ? this.t().onBrand : this.t().ink)
                  .height(36).padding({ left: 10, right: 10 }).textAlign(TextAlign.Center)
                  .backgroundColor(this.doseG === g ? this.t().brand : this.t().field)
                  .borderRadius(16)
                  .onClick(() => { this.doseG = g; })
              })
            }.width('100%')

            Flex({ wrap: FlexWrap.Wrap }) {
              this.optionChip('养豆天数', this.includeAge, () => { this.includeAge = !this.includeAge; })
              this.optionChip('赏至截止', this.includeBestBefore, () => { this.includeBestBefore = !this.includeBestBefore; })
              this.optionChip('冷冻日期', this.includeFreezeDate, () => { this.includeFreezeDate = !this.includeFreezeDate; })
              this.optionChip('批次', this.includeBatch, () => { this.includeBatch = !this.includeBatch; })
              this.optionChip('推荐方案', this.includeProfile, () => { this.includeProfile = !this.includeProfile; })
              this.optionChip('勿复冻', this.includeThawWarn, () => { this.includeThawWarn = !this.includeThawWarn; })
              this.optionChip('解冻7天内饮', this.includeThawTip, () => { this.includeThawTip = !this.includeThawTip; })
            }.width('100%')

            Row({ space: 6 }) {
              Text('色带宽度').fontSize(12).fontColor(this.t().muted)
              Blank()
              ForEach([12, 9, 6], (w: number) => {
                Text(`${w}mm`)
                  .fontSize(11.5)
                  .fontColor(this.tapeWidthMm === w ? this.t().onBrand : this.t().ink)
                  .height(36).padding({ left: 10, right: 10 }).textAlign(TextAlign.Center)
                  .backgroundColor(this.tapeWidthMm === w ? this.t().brand : this.t().field)
                  .borderRadius(16)
                  .onClick(() => { this.tapeWidthMm = w; })
              })
            }.width('100%')

            if (this.packMode === 'whole') {
              Row({ space: 6 }) {
                Text('打印份数').fontSize(12).fontColor(this.t().muted)
                Blank()
                Text('−')
                  .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .width(28).height(26).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onClick(() => { this.copies = Math.max(1, this.copies - 1); })
                Text(`${this.copies} 张`)
                  .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
                  .width(56).textAlign(TextAlign.Center)
                Text('+')
                  .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .width(28).height(26).textAlign(TextAlign.Center)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onClick(() => { this.copies = Math.min(10, this.copies + 1); })
              }.width('100%')
            }

            Row({ space: 6 }) {
              Column({ space: 1 }) {
                Text('自动裁切').fontSize(12).fontColor(this.t().muted)
                Text(this.autoCut ? '打印完成自动送纸/裁切' : '省带连打，手动按裁纸键')
                  .fontSize(10.5).fontColor(this.t().faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.autoCut })
                .selectedColor(this.t().brand)
                .onChange((v: boolean) => { this.autoCut = v; })
            }.width('100%')
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 3. 已配对蓝牙打印机选择
          Column({ space: 8 }) {
            Row() {
              Text('蓝牙打印机（需先在系统蓝牙配对）').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text('刷新设备')
                .fontSize(11.5).fontColor(this.t().brand)
                .onClick(() => this.refreshDevices())
            }.width('100%')

            if (this.devices.length > 0) {
              Column({ space: 6 }) {
                ForEach(this.visibleDevices(), (dev: PairedBtDevice) => {
                  Row({ space: 8 }) {
                    Text(dev.isBrother ? '🖨' : '•').fontSize(13)
                    Column({ space: 1 }) {
                      Text(dev.name).fontSize(13).fontWeight(this.selMac === dev.mac ? FontWeight.Bold : FontWeight.Normal)
                        .fontColor(this.selMac === dev.mac ? this.t().brand : this.t().ink)
                      Text(dev.mac).fontSize(10.5).fontColor(this.t().faint)
                    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                    if (this.selMac === dev.mac) {
                      Text('已选').fontSize(11).fontColor(this.t().brand)
                    }
                  }
                  .width('100%').padding(8)
                  .backgroundColor(this.selMac === dev.mac ? this.t().soft : this.t().field)
                  .border({ width: 1, color: this.selMac === dev.mac ? this.t().brand : this.t().line })
                  .borderRadius(10)
                  .onClick(() => { this.selMac = dev.mac; })
                }, (dev: PairedBtDevice) => `${dev.mac}_${this.selMac === dev.mac}`)

                if (this.hiddenBtCount() > 0) {
                  Text(this.showAllBt ? '收起其他蓝牙设备' : `显示其他已配对设备 (${this.hiddenBtCount()})`)
                    .fontSize(11).fontColor(this.t().muted)
                    .padding({ top: 2, bottom: 2 })
                    .onClick(() => { this.showAllBt = !this.showAllBt; })
                }
              }.width('100%')
            }

            if (this.statusHint !== '') {
              Text(this.statusHint).fontSize(11.5).fontColor(this.t().muted).lineHeight(16)
            }
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      Row({ space: 8 }) {
        Button(this.printing ? '打印中…' : `蓝牙打印 (${this.totalLabelCount()} 张)`)
          .type(ButtonType.Normal)
          .height(44).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(12)
          .layoutWeight(1)
          .enabled(!this.printing && this.selMac !== '')
          .onClick(() => this.handlePrint())
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 14 })
      .backgroundColor(this.t().bg)
      .border({ width: { top: 1 }, color: this.t().line })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().bg)
  }
}

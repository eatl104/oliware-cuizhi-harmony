/**
 * 全功能在线调参弹窗（与 Web 端 cuizhi-web.html 方案编辑器 100% 对齐）：
 * - 实时多段目标曲线预览（压力 0–12 bar / 流量 0–9.4 ml/s）
 * - 中文方案名编辑（UTF-8 <= 23 B 实时计数）
 * - 模式切换（压力曲线 / 流量曲线）、水温（50–98°C）、目标液重（0–250 g 可关）、预浸时长（0–20 s）
 * - 原厂高级参数：压力模式预浸强度（低/中/高）、流量模式预浸流速（1.0–4.0 ml/s）与最高限压（1–12 bar）
 * - 1–5 段步骤编辑（目标值、时长、缓升、退出条件：按时间/按重量/按压力/按流量及阈值）
 * - 写入当前方案 / 另存为新方案（最多 25 个）/ 删除方案 / 导出与粘贴导入 oliware-profile/1 JSON
 */
import { pasteboard } from '@kit.BasicServicesKit';
import {
  buildProfilesBin, editOliwareProfile, encodeUtf8Max, exportOliwareProfileJson,
  extractProfileDraft, fetchOliwareProfilesBin, OliwareProfileDraft, OliwareProfileDraftStep,
  parseOliwareProfileJson, parseProfilesBin, patchProfilePair, ProfileBinaryPair,
  ProfilesBinArchive, uploadOliwareProfilesBinRaw
} from '../data/OliwareClient';
import { OliwareProfileItem, OliwareProfileStep, Theme, themeOf } from '../model/Model';

@Component
export struct ProfileEditorSheet {
  @Prop themeName: string = 'obsidian';
  @Prop machineHost: string = '';
  @Prop machineState: number = 0;
  @Prop profile: OliwareProfileItem | null = null;
  @Prop fallbackTemp: number = 93;

  onClose: () => void = () => {};
  onSaved: (selectIdx: number, toastMsg: string) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State nameText: string = '';
  @State mode: number = 0;
  @State tc: number = 93;
  @State tw: number = 36;
  @State pre: number = 0;
  @State soakLvl: number = 1;
  @State preFlow: number = 2.0;
  @State maxP: number = 9;
  @State steps: OliwareProfileDraftStep[] = [];
  @State selStepIdx: number = 0;
  @State busy: boolean = false;
  @State hydrating: boolean = false;
  @State binReady: boolean = false;
  @State importOpen: boolean = false;
  @State importText: string = '';
  @State confirmDelete: boolean = false;
  @State chartW: number = 300;

  private archive: ProfilesBinArchive | null = null;
  private hydratePromise: Promise<void> | null = null;
  private closed: boolean = false;
  private confirmDelTimer: number = -1;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  aboutToAppear(): void {
    this.closed = false;
    this.initFromProp();
    this.hydratePromise = this.hydrateFromMachineBin();
  }

  aboutToDisappear(): void {
    this.closed = true;
    if (this.confirmDelTimer !== -1) {
      clearTimeout(this.confirmDelTimer);
      this.confirmDelTimer = -1;
    }
  }

  private initFromProp(): void {
    const p: OliwareProfileItem | null = this.profile;
    if (p === null) {
      this.nameText = '新方案';
      this.mode = 0;
      this.tc = Math.max(50, Math.min(98, Math.round(this.fallbackTemp || 93)));
      this.tw = 36;
      this.pre = 5;
      this.soakLvl = 1;
      this.preFlow = 2.0;
      this.maxP = 9;
      this.steps = [{ target: 9.0, durSec: 25, rampSec: 3, cond: 0, exitVal: 0 }];
      this.selStepIdx = 0;
      return;
    }
    this.nameText = p.name || `方案 #${p.idx + 1}`;
    this.mode = p.mode === 1 ? 1 : 0;
    this.tc = Math.max(50, Math.min(98, Math.round(p.targetTemp > 0 ? p.targetTemp : (this.fallbackTemp || 93))));
    this.tw = Math.max(0, Math.min(250, Math.round(p.targetWeight >= 0 ? p.targetWeight : 0)));
    this.pre = Math.max(0, Math.min(20, Math.round(p.preinfSec >= 0 ? p.preinfSec : 0)));
    this.soakLvl = 1;
    this.preFlow = 2.0;
    this.maxP = 9;
    const mapped: OliwareProfileDraftStep[] = [];
    const src: OliwareProfileStep[] = Array.isArray(p.steps) ? p.steps : [];
    for (let i: number = 0; i < Math.min(5, src.length); i++) {
      const s: OliwareProfileStep = src[i];
      const cond: number = s.cond !== undefined && s.cond >= 0 && s.cond <= 3 ? s.cond : 0;
      const cval: number = s.cval !== undefined ? s.cval : 0;
      let ev: number = 0;
      if (cond === 1) {
        ev = cval >= 3 ? cval : 36;
      } else if (cond === 2) {
        ev = cval >= 10 ? Math.round(cval) / 10 : 4.0;
      } else if (cond === 3) {
        ev = cval >= 10 ? Math.round(cval) / 10 : 2.0;
      }
      mapped.push({
        target: Math.max(0, Math.round(s.target * 10) / 10),
        durSec: Math.max(1, Math.min(240, Math.round(s.durSec > 0 ? s.durSec : 15))),
        rampSec: Math.max(0, Math.min(60, Math.round(s.rampSec >= 0 ? s.rampSec : 0))),
        cond: cond,
        exitVal: ev
      });
    }
    if (mapped.length === 0) {
      mapped.push({ target: this.mode === 1 ? 2.0 : 9.0, durSec: 25, rampSec: 3, cond: 0, exitVal: 0 });
    }
    this.steps = mapped;
    this.selStepIdx = 0;
  }

  private async hydrateFromMachineBin(): Promise<void> {
    if (this.machineHost.trim() === '') {
      return;
    }
    this.hydrating = true;
    const raw: Uint8Array | null = await fetchOliwareProfilesBin(this.machineHost);
    if (this.closed) {
      return;
    }
    this.hydrating = false;
    if (raw === null) {
      return;
    }
    const arc: ProfilesBinArchive | null = parseProfilesBin(raw);
    if (arc === null) {
      return;
    }
    this.archive = arc;
    this.binReady = true;
    if (this.profile !== null && this.profile.idx >= 0 && this.profile.idx < arc.metas.length) {
      const full: OliwareProfileDraft | null = extractProfileDraft(arc, this.profile.idx);
      if (full !== null) {
        this.applyDraft(full);
      }
    }
  }

  private applyDraft(d: OliwareProfileDraft): void {
    this.nameText = d.name;
    this.mode = d.mode === 1 ? 1 : 0;
    this.tc = d.tc;
    this.tw = d.tw;
    this.pre = d.pre;
    this.soakLvl = d.soakLvl;
    this.preFlow = d.preFlow;
    this.maxP = d.maxP;
    const nextSteps: OliwareProfileDraftStep[] = [];
    for (let i: number = 0; i < Math.min(5, d.steps.length); i++) {
      const s: OliwareProfileDraftStep = d.steps[i];
      nextSteps.push({
        target: s.target,
        durSec: s.durSec,
        rampSec: s.rampSec,
        cond: s.cond,
        exitVal: s.exitVal
      });
    }
    if (nextSteps.length === 0) {
      nextSteps.push({ target: this.mode === 1 ? 2.0 : 9.0, durSec: 25, rampSec: 3, cond: 0, exitVal: 0 });
    }
    this.steps = nextSteps;
    if (this.selStepIdx >= this.steps.length) {
      this.selStepIdx = this.steps.length - 1;
    }
  }

  private collectDraft(): OliwareProfileDraft {
    const cleanSteps: OliwareProfileDraftStep[] = this.steps.slice(0, 5).map((s: OliwareProfileDraftStep): OliwareProfileDraftStep => {
      return {
        target: Math.round(s.target * 10) / 10,
        durSec: Math.max(1, Math.min(240, Math.round(s.durSec))),
        rampSec: Math.max(0, Math.min(s.durSec, Math.min(60, Math.round(s.rampSec)))),
        cond: s.cond,
        exitVal: s.exitVal
      };
    });
    return {
      name: this.nameText.trim() || 'Oliware 方案',
      mode: this.mode === 1 ? 1 : 0,
      tc: Math.max(50, Math.min(98, Math.round(this.tc))),
      tw: Math.max(0, Math.min(250, Math.round(this.tw))),
      pre: Math.max(0, Math.min(20, Math.round(this.pre))),
      soakLvl: Math.max(0, Math.min(2, Math.round(this.soakLvl))),
      preFlow: Math.max(1.0, Math.min(4.0, Math.round(this.preFlow * 10) / 10)),
      maxP: Math.max(1, Math.min(12, Math.round(this.maxP))),
      steps: cleanSteps
    };
  }

  private switchMode(nextMode: number): void {
    if (this.mode === nextMode) {
      return;
    }
    this.mode = nextMode;
    const updated: OliwareProfileDraftStep[] = this.steps.map((s: OliwareProfileDraftStep): OliwareProfileDraftStep => {
      let nextT: number = s.target;
      if (nextMode === 1 && nextT > 9.4) {
        nextT = 2.5;
      } else if (nextMode === 0 && nextT <= 0) {
        nextT = 9.0;
      }
      let nextCond: number = s.cond;
      let nextEv: number = s.exitVal;
      if (nextMode === 0 && nextCond === 2) {
        nextCond = 0;
        nextEv = 0;
      } else if (nextMode === 1 && nextCond === 3) {
        nextCond = 0;
        nextEv = 0;
      }
      return {
        target: nextT,
        durSec: s.durSec,
        rampSec: s.rampSec,
        cond: nextCond,
        exitVal: nextEv
      };
    });
    this.steps = updated;
  }

  private updateCurStep(
    target: number,
    durSec: number,
    rampSec: number,
    cond: number,
    exitVal: number
  ): void {
    if (this.selStepIdx < 0 || this.selStepIdx >= this.steps.length) {
      return;
    }
    const maxT: number = this.mode === 1 ? 9.4 : 12.0;
    const clampedDur: number = Math.max(1, Math.min(240, Math.round(durSec)));
    const clampedRamp: number = Math.max(0, Math.min(clampedDur, Math.min(60, Math.round(rampSec))));
    const next: OliwareProfileDraftStep[] = [];
    for (let i: number = 0; i < this.steps.length; i++) {
      if (i === this.selStepIdx) {
        next.push({
          target: Math.max(0, Math.min(maxT, Math.round(target * 10) / 10)),
          durSec: clampedDur,
          rampSec: clampedRamp,
          cond: cond,
          exitVal: exitVal
        });
      } else {
        next.push(this.steps[i]);
      }
    }
    this.steps = next;
  }

  private addStep(): void {
    if (this.steps.length >= 5) {
      this.onToast('最多支持 5 个阶段');
      return;
    }
    const last: OliwareProfileDraftStep = this.steps[this.steps.length - 1];
    const next: OliwareProfileDraftStep[] = [];
    for (let i: number = 0; i < this.steps.length; i++) {
      next.push(this.steps[i]);
    }
    next.push({
      target: last ? last.target : (this.mode === 1 ? 2.0 : 6.0),
      durSec: 12,
      rampSec: 2,
      cond: 0,
      exitVal: 0
    });
    this.steps = next;
    this.selStepIdx = next.length - 1;
  }

  private removeCurStep(): void {
    if (this.steps.length <= 1) {
      this.onToast('至少保留 1 个阶段');
      return;
    }
    const next: OliwareProfileDraftStep[] = [];
    for (let i: number = 0; i < this.steps.length; i++) {
      if (i !== this.selStepIdx) {
        next.push(this.steps[i]);
      }
    }
    this.steps = next;
    if (this.selStepIdx >= next.length) {
      this.selStepIdx = next.length - 1;
    }
  }

  private totalPreviewSec(): number {
    let sum: number = this.pre > 0 ? this.pre : 0;
    for (let i: number = 0; i < this.steps.length; i++) {
      sum += Math.max(1, this.steps[i].durSec);
    }
    return Math.max(5, sum);
  }

  private previewPolylinePoints(w: number, h: number): Array<Array<number>> {
    const padX: number = 10;
    const padTop: number = 14;
    const padBot: number = 14;
    const plotW: number = Math.max(40, w - padX * 2);
    const plotH: number = Math.max(30, h - padTop - padBot);
    const maxY: number = this.mode === 1 ? 9.5 : 12.0;
    const totalS: number = this.totalPreviewSec();
    const pts: Array<Array<number>> = [];

    const toX = (sec: number): number => padX + Math.max(0, Math.min(1, sec / totalS)) * plotW;
    const toY = (val: number): number => h - padBot - Math.max(0, Math.min(1, val / maxY)) * plotH;

    let t: number = 0;
    let prevV: number = 0;
    if (this.pre > 0) {
      const preV: number = this.mode === 1 ? this.preFlow : (this.soakLvl === 0 ? 1.5 : (this.soakLvl === 2 ? 3.5 : 2.5));
      pts.push([toX(0), toY(preV)]);
      t = this.pre;
      pts.push([toX(t), toY(preV)]);
      prevV = preV;
    }
    for (let i: number = 0; i < this.steps.length; i++) {
      const s: OliwareProfileDraftStep = this.steps[i];
      const d: number = Math.max(1, s.durSec);
      const r: number = Math.max(0, Math.min(d, s.rampSec));
      if (pts.length === 0) {
        pts.push([toX(0), toY(r > 0 ? 0 : s.target)]);
      } else if (r === 0 && prevV !== s.target) {
        pts.push([toX(t), toY(s.target)]);
      }
      if (r > 0) {
        pts.push([toX(t + r), toY(s.target)]);
      }
      t += d;
      pts.push([toX(t), toY(s.target)]);
      prevV = s.target;
    }
    return pts;
  }

  private async handleSaveCurrent(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再写入方案');
      return;
    }
    this.busy = true;
    try {
      if (this.hydratePromise !== null) {
        await this.hydratePromise;
      }
      if (this.closed) {
        return;
      }
      const draft: OliwareProfileDraft = this.collectDraft();
      const curIdx: number = this.profile !== null ? this.profile.idx : -1;

      // 优先通过 profiles.bin 完整写回（支持改名、预浸强度/流速、最高限压与完整 5 元组）
      if (this.archive !== null && curIdx >= 0 && curIdx < this.archive.metas.length) {
        const pair: ProfileBinaryPair = patchProfilePair(
          this.archive.metas[curIdx],
          this.archive.curves[curIdx],
          draft
        );
        const nextMetas: Uint8Array[] = this.archive.metas.slice();
        const nextCurves: Uint8Array[] = this.archive.curves.slice();
        nextMetas[curIdx] = pair.meta;
        nextCurves[curIdx] = pair.curve;
        const bin: Uint8Array = buildProfilesBin({ metas: nextMetas, curves: nextCurves });
        const err: string = await uploadOliwareProfilesBinRaw(this.machineHost, bin);
        if (err === '') {
          this.archive = { metas: nextMetas, curves: nextCurves };
          const twPart: string = draft.tw > 0 ? ` · ${draft.tw}g` : '';
          this.onSaved(curIdx, `已写入机内方案「${draft.name}」：${draft.tc}°C${twPart} · ${draft.steps.length}段`);
          return;
        }
        // 超时等不确定状态时失效本地 archive 缓存，防止后续基于旧快照重复操作
        if (err.indexOf('超时') >= 0) {
          this.archive = null;
          this.binReady = false;
        }
        this.onToast(`写入方案库失败：${err}`);
        return;
      }

      // 回退：使用 /api/profile/edit 写入温度/液重/预浸/模式/5元组步骤
      if (curIdx < 0) {
        this.onToast('未获取到当前机内方案索引');
        return;
      }
      const stepStrs: string[] = draft.steps.map((s: OliwareProfileDraftStep): string => {
        const t10: number = Math.max(0, Math.min(150, Math.round(s.target * 10)));
        const dur: number = Math.max(1, Math.min(240, Math.round(s.durSec)));
        const ramp: number = Math.max(0, Math.min(dur, Math.min(60, Math.round(s.rampSec))));
        let cval: number = 0;
        if (s.cond === 1) cval = Math.max(3, Math.min(250, Math.round(s.exitVal || 36)));
        else if (s.cond === 2) cval = Math.max(10, Math.min(120, Math.round((s.exitVal || 4.0) * 10)));
        else if (s.cond === 3) cval = Math.max(10, Math.min(94, Math.round((s.exitVal || 2.0) * 10)));
        return `${t10},${dur},${ramp},${s.cond},${cval}`;
      });
      const ok: boolean = await editOliwareProfile(this.machineHost, {
        idx: curIdx,
        tc: draft.tc,
        tw: draft.tw,
        pre: draft.pre,
        mode: draft.mode,
        steps: stepStrs.join(';')
      });
      if (ok) {
        this.onSaved(curIdx, `已写入机内方案：${draft.tc}°C · ${draft.steps.length}段`);
      } else {
        this.onToast('写入失败，请确认咖啡机待机且连机正常');
      }
    } finally {
      this.busy = false;
    }
  }

  private async handleSaveAsNew(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再另存方案');
      return;
    }
    this.busy = true;
    try {
      if (this.hydratePromise !== null) {
        await this.hydratePromise;
      }
      if (this.closed) {
        return;
      }
      if (this.archive === null) {
        this.onToast('未读取到机内 profiles.bin，暂无法新增方案');
        return;
      }
      if (this.archive.metas.length >= 25) {
        this.onToast('机内方案数量已达上限（25 个），请先删除旧方案');
        return;
      }
      const draft: OliwareProfileDraft = this.collectDraft();
      const baseIdx: number = this.profile !== null && this.profile.idx >= 0 && this.profile.idx < this.archive.metas.length
        ? this.profile.idx
        : 0;
      const pair: ProfileBinaryPair = patchProfilePair(
        this.archive.metas[baseIdx],
        this.archive.curves[baseIdx],
        draft
      );
      const nextMetas: Uint8Array[] = this.archive.metas.slice();
      const nextCurves: Uint8Array[] = this.archive.curves.slice();
      nextMetas.push(pair.meta);
      nextCurves.push(pair.curve);
      const newIdx: number = nextMetas.length - 1;
      const bin: Uint8Array = buildProfilesBin({ metas: nextMetas, curves: nextCurves });
      const err: string = await uploadOliwareProfilesBinRaw(this.machineHost, bin);
      if (err === '') {
        this.archive = { metas: nextMetas, curves: nextCurves };
        this.onSaved(newIdx, `已另存为新方案「${draft.name}」(#${newIdx + 1})`);
      } else {
        if (err.indexOf('超时') >= 0) {
          this.archive = null;
          this.binReady = false;
        }
        this.onToast(`另存失败：${err}`);
      }
    } finally {
      this.busy = false;
    }
  }

  private async handleDeleteCurrent(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (!this.confirmDelete) {
      this.confirmDelete = true;
      if (this.confirmDelTimer !== -1) {
        clearTimeout(this.confirmDelTimer);
      }
      this.confirmDelTimer = setTimeout(() => {
        this.confirmDelTimer = -1;
        this.confirmDelete = false;
      }, 3000);
      this.onToast('3 秒内再次点击「确认删除」以移除该方案');
      return;
    }
    this.confirmDelete = false;
    if (this.confirmDelTimer !== -1) {
      clearTimeout(this.confirmDelTimer);
      this.confirmDelTimer = -1;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再删除方案');
      return;
    }
    this.busy = true;
    try {
      if (this.hydratePromise !== null) {
        await this.hydratePromise;
      }
      if (this.closed) {
        return;
      }
      const curIdx: number = this.profile !== null ? this.profile.idx : -1;
      if (this.archive === null || curIdx < 0 || curIdx >= this.archive.metas.length) {
        this.onToast('未读取到机内方案库，无法删除');
        return;
      }
      if (this.archive.metas.length <= 1) {
        this.onToast('机内至少需要保留 1 个方案');
        return;
      }
      const nextMetas: Uint8Array[] = [];
      const nextCurves: Uint8Array[] = [];
      for (let i: number = 0; i < this.archive.metas.length; i++) {
        if (i !== curIdx) {
          nextMetas.push(this.archive.metas[i]);
          nextCurves.push(this.archive.curves[i]);
        }
      }
      const bin: Uint8Array = buildProfilesBin({ metas: nextMetas, curves: nextCurves });
      const err: string = await uploadOliwareProfilesBinRaw(this.machineHost, bin);
      if (err === '') {
        this.archive = { metas: nextMetas, curves: nextCurves };
        this.onSaved(Math.max(0, curIdx - 1), '已从咖啡机删除该方案');
      } else {
        if (err.indexOf('超时') >= 0) {
          this.archive = null;
          this.binReady = false;
        }
        this.onToast(`删除失败：${err}`);
      }
    } finally {
      this.busy = false;
    }
  }

  private handleExportJson(): void {
    const text: string = exportOliwareProfileJson(this.collectDraft());
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.onToast('已复制 oliware-profile/1 方案 JSON 到剪贴板');
    } catch (_e) {
      this.onToast('复制失败，请稍后重试');
    }
  }

  private handleImportJson(): void {
    const parsed: OliwareProfileDraft | null = parseOliwareProfileJson(this.importText);
    if (parsed === null) {
      this.onToast('JSON 解析失败，请确认是有效的 oliware-profile/1 方案');
      return;
    }
    this.applyDraft(parsed);
    this.importOpen = false;
    this.importText = '';
    this.onToast(`已载入方案「${parsed.name}」（${parsed.steps.length}段），点写入即可生效`);
  }

  private stepExitLabel(s: OliwareProfileDraftStep): string {
    if (s.cond === 1) return `到 ${Math.round(s.exitVal)}g`;
    if (s.cond === 2) return `到 ${s.exitVal.toFixed(1)}bar`;
    if (s.cond === 3) return `到 ${s.exitVal.toFixed(1)}ml/s`;
    return `${s.durSec}s`;
  }

  @Builder
  stepperRow(label: string, valText: string, onDec: () => void, onInc: () => void) {
    Row({ space: 6 }) {
      Text(label).fontSize(12).fontColor(this.t().muted)
      Blank()
      Text('−')
        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        .width(28).height(26).textAlign(TextAlign.Center)
        .backgroundColor(this.t().field).borderRadius(7)
        .onClick(onDec)
      Text(valText)
        .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
        .width(66).textAlign(TextAlign.Center)
      Text('+')
        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        .width(28).height(26).textAlign(TextAlign.Center)
        .backgroundColor(this.t().field).borderRadius(7)
        .onClick(onInc)
    }.width('100%')
  }

  @Builder
  curvePreviewCard() {
    Column({ space: 6 }) {
      Row() {
        Text(this.mode === 1 ? '目标流速预览 (ml/s)' : '目标压力预览 (bar)')
          .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().muted)
        Blank()
        Text(`${this.steps.length} 段 · 约 ${this.totalPreviewSec()}s`)
          .fontSize(11).fontColor(this.t().faint)
      }.width('100%')

      Stack({ alignContent: Alignment.TopStart }) {
        Column() {
          Divider().color(this.t().line).opacity(0.45)
          Blank()
          Divider().color(this.t().line).opacity(0.45)
          Blank()
          Divider().color(this.t().line).opacity(0.45)
        }
        .width('100%').height(110).padding({ top: 14, bottom: 14 })

        Polyline({ width: this.chartW, height: 110 })
          .points(this.previewPolylinePoints(this.chartW, 110))
          .fillOpacity(0)
          .stroke(this.mode === 1 ? '#38BDF8' : this.t().brand)
          .strokeWidth(2.4)
          .strokeLineJoin(LineJoinStyle.Round)
          .strokeLineCap(LineCapStyle.Round)

        Text(this.mode === 1 ? '9.5 ml/s' : '12 bar')
          .fontSize(9.5).fontColor(this.t().faint)
          .position({ x: 6, y: 2 })
        Text('0')
          .fontSize(9.5).fontColor(this.t().faint)
          .position({ x: 6, y: 94 })
      }
      .width('100%')
      .height(110)
      .backgroundColor(this.t().field)
      .borderRadius(10)
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w: number = Number(newVal.width);
        if (w > 120) {
          this.chartW = w;
        }
      })
    }
    .width('100%')
    .padding(10)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(12)
  }

  @Builder
  stepEditorCard() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text('分段曲线 (1–5段)').fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        if (this.steps.length < 5) {
          Text('+ 新增段')
            .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().brand)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(this.t().field).borderRadius(10)
            .onClick(() => this.addStep())
        }
      }.width('100%')

      // 步骤选择芯片
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.steps, (st: OliwareProfileDraftStep, idx: number) => {
          Row({ space: 4 }) {
            Text(`#${idx + 1} ${st.target.toFixed(1)}${this.mode === 1 ? 'ml' : 'b'}·${this.stepExitLabel(st)}`)
              .fontSize(11)
              .fontWeight(this.selStepIdx === idx ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.selStepIdx === idx ? this.t().onBrand : this.t().ink)
          }
          .padding({ left: 9, right: 9, top: 5, bottom: 5 })
          .margin({ right: 6, bottom: 6 })
          .backgroundColor(this.selStepIdx === idx ? this.t().brand : this.t().field)
          .borderRadius(12)
          .onClick(() => { this.selStepIdx = idx; })
        }, (st: OliwareProfileDraftStep, idx: number) => `${idx}_${st.target}_${st.durSec}_${st.cond}_${st.exitVal}`)
      }.width('100%')

      if (this.selStepIdx >= 0 && this.selStepIdx < this.steps.length) {
        Column({ space: 8 }) {
          Row() {
            Text(`正在编辑：第 ${this.selStepIdx + 1} 段`)
              .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().muted)
            Blank()
            if (this.steps.length > 1) {
              Text('删除此段')
                .fontSize(11).fontColor(this.t().warn)
                .onClick(() => this.removeCurStep())
            }
          }.width('100%')

          // 目标值
          this.stepperRow(
            this.mode === 1 ? '目标流速 (ml/s)' : '目标压力 (bar)',
            this.mode === 1
              ? `${this.steps[this.selStepIdx].target.toFixed(1)} ml/s`
              : `${this.steps[this.selStepIdx].target.toFixed(1)} bar`,
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              const delta: number = this.mode === 1 ? 0.2 : 0.5;
              this.updateCurStep(s.target - delta, s.durSec, s.rampSec, s.cond, s.exitVal);
            },
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              const delta: number = this.mode === 1 ? 0.2 : 0.5;
              this.updateCurStep(s.target + delta, s.durSec, s.rampSec, s.cond, s.exitVal);
            }
          )

          // 时长
          this.stepperRow(
            '持续时长 (s)',
            `${this.steps[this.selStepIdx].durSec} s`,
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec - 1, s.rampSec, s.cond, s.exitVal);
            },
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec + 1, s.rampSec, s.cond, s.exitVal);
            }
          )

          // 缓升
          this.stepperRow(
            '缓升时间 (s)',
            `${this.steps[this.selStepIdx].rampSec} s`,
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec - 1, s.cond, s.exitVal);
            },
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec + 1, s.cond, s.exitVal);
            }
          )

          // 退出条件
          Row({ space: 6 }) {
            Text('下步条件').fontSize(12).fontColor(this.t().muted)
            Blank()
            Text('按时间')
              .fontSize(11).fontColor(this.steps[this.selStepIdx].cond === 0 ? this.t().onBrand : this.t().ink)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor(this.steps[this.selStepIdx].cond === 0 ? this.t().brand : this.t().field)
              .borderRadius(10)
              .onClick(() => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 0, 0);
              })
            Text('按重量')
              .fontSize(11).fontColor(this.steps[this.selStepIdx].cond === 1 ? this.t().onBrand : this.t().ink)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor(this.steps[this.selStepIdx].cond === 1 ? this.t().brand : this.t().field)
              .borderRadius(10)
              .onClick(() => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 1, s.cond === 1 && s.exitVal >= 3 ? s.exitVal : 36);
              })
            if (this.mode === 0) {
              Text('按流量')
                .fontSize(11).fontColor(this.steps[this.selStepIdx].cond === 3 ? this.t().onBrand : this.t().ink)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .backgroundColor(this.steps[this.selStepIdx].cond === 3 ? this.t().brand : this.t().field)
                .borderRadius(10)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec, s.rampSec, 3, s.cond === 3 && s.exitVal >= 1 ? s.exitVal : 2.0);
                })
            } else {
              Text('按压力')
                .fontSize(11).fontColor(this.steps[this.selStepIdx].cond === 2 ? this.t().onBrand : this.t().ink)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .backgroundColor(this.steps[this.selStepIdx].cond === 2 ? this.t().brand : this.t().field)
                .borderRadius(10)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec, s.rampSec, 2, s.cond === 2 && s.exitVal >= 1 ? s.exitVal : 6.0);
                })
            }
          }.width('100%')

          if (this.steps[this.selStepIdx].cond === 1) {
            this.stepperRow(
              '退出液重 (g)',
              `${Math.round(this.steps[this.selStepIdx].exitVal)} g`,
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 1, Math.max(3, Math.round(s.exitVal) - 1));
              },
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 1, Math.min(250, Math.round(s.exitVal) + 1));
              }
            )
          } else if (this.steps[this.selStepIdx].cond === 2) {
            this.stepperRow(
              '退出压力 (bar)',
              `${this.steps[this.selStepIdx].exitVal.toFixed(1)} bar`,
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 2, Math.max(1.0, Math.round((s.exitVal - 0.5) * 10) / 10));
              },
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 2, Math.min(12.0, Math.round((s.exitVal + 0.5) * 10) / 10));
              }
            )
          } else if (this.steps[this.selStepIdx].cond === 3) {
            this.stepperRow(
              '退出流量 (ml/s)',
              `${this.steps[this.selStepIdx].exitVal.toFixed(1)} ml/s`,
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 3, Math.max(1.0, Math.round((s.exitVal - 0.2) * 10) / 10));
              },
              () => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 3, Math.min(9.4, Math.round((s.exitVal + 0.2) * 10) / 10));
              }
            )
          }
        }
        .width('100%')
        .padding(10)
        .backgroundColor(this.t().soft)
        .borderRadius(10)
      }
    }
    .width('100%')
    .padding(10)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(12)
  }

  build() {
    Column({ space: 10 }) {
      // 顶部标题栏
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          Text('在线调参 · 方案编辑器')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text(this.hydrating ? '正在同步机内方案库…' : (this.binReady ? '已同步完整 profiles.bin' : '快速参数编辑模式'))
            .fontSize(11).fontColor(this.t().faint)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        Text('导入')
          .fontSize(12).fontColor(this.t().ink)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor(this.t().field).borderRadius(12)
          .onClick(() => { this.importOpen = !this.importOpen; })
        Text('导出')
          .fontSize(12).fontColor(this.t().ink)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor(this.t().field).borderRadius(12)
          .onClick(() => this.handleExportJson())
        Text('✕')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().muted)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(14)
          .onClick(() => this.onClose())
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12 })

      Scroll() {
        Column({ space: 10 }) {
          // 可折叠 JSON 导入区
          if (this.importOpen) {
            Column({ space: 8 }) {
              Text('粘贴 oliware-profile/1 方案 JSON（与网页控制台 / AI 诊断互通）')
                .fontSize(11.5).fontColor(this.t().muted)
              TextArea({ text: this.importText, placeholder: '{"format":"oliware-profile/1","name":"...","steps":[...]}' })
                .height(88).fontSize(12).fontColor(this.t().ink)
                .placeholderColor(this.t().faint)
                .backgroundColor(this.t().field).borderRadius(8)
                .onChange((v: string) => { this.importText = v; })
              Row({ space: 8 }) {
                Button('解析并载入编辑器')
                  .height(32).fontSize(12).fontColor(this.t().onBrand)
                  .backgroundColor(this.t().brand).borderRadius(16)
                  .layoutWeight(1)
                  .onClick(() => this.handleImportJson())
                Button('取消')
                  .height(32).fontSize(12).fontColor(this.t().muted)
                  .backgroundColor(this.t().field).borderRadius(16)
                  .onClick(() => { this.importOpen = false; })
              }.width('100%')
            }
            .width('100%').padding(10)
            .backgroundColor(this.t().card)
            .border({ width: 1, color: this.t().line })
            .borderRadius(12)
          }

          // 1. 实时曲线预览
          this.curvePreviewCard()

          // 2. 名称与模式
          Column({ space: 8 }) {
            Row() {
              Text('方案名称').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text(`${encodeUtf8Max(this.nameText, 256).length}/23 B`)
                .fontSize(11)
                .fontColor(encodeUtf8Max(this.nameText, 256).length > 23 ? this.t().warn : this.t().faint)
            }.width('100%')

            TextInput({ text: this.nameText, placeholder: '输入中文或英文方案名' })
              .height(36).fontSize(13.5).fontColor(this.t().ink)
              .placeholderColor(this.t().faint)
              .backgroundColor(this.t().field).borderRadius(8)
              .padding({ left: 10, right: 10 })
              .onChange((v: string) => { this.nameText = v; })

            Row({ space: 8 }) {
              Text('曲线模式').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text('压力曲线 (bar)')
                .fontSize(12).fontWeight(this.mode === 0 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.mode === 0 ? this.t().onBrand : this.t().ink)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(this.mode === 0 ? this.t().brand : this.t().field)
                .borderRadius(14)
                .onClick(() => this.switchMode(0))
              Text('流量曲线 (ml/s)')
                .fontSize(12).fontWeight(this.mode === 1 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.mode === 1 ? this.t().onBrand : this.t().ink)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(this.mode === 1 ? this.t().brand : this.t().field)
                .borderRadius(14)
                .onClick(() => this.switchMode(1))
            }.width('100%')
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 3. 基础与原厂高级参数
          Column({ space: 8 }) {
            this.stepperRow('萃取水温', `${this.tc} °C`,
              () => { this.tc = Math.max(50, this.tc - 1); },
              () => { this.tc = Math.min(98, this.tc + 1); })
            Slider({ value: this.tc, min: 50, max: 98, step: 1, style: SliderStyle.OutSet })
              .trackColor(this.t().line).selectedColor(this.t().brand).blockColor(this.t().brand).height(20)
              .onChange((v: number) => { this.tc = Math.round(v); })

            Row({ space: 6 }) {
              Text('目标液重').fontSize(12).fontColor(this.t().muted)
              Text(this.tw === 0 ? '已关闭' : '设为0关闭')
                .fontSize(10.5).fontColor(this.tw === 0 ? this.t().faint : this.t().brand)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor(this.t().field).borderRadius(8)
                .onClick(() => { this.tw = this.tw === 0 ? 36 : 0; })
              Blank()
              Text('−')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(28).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(7)
                .onClick(() => { this.tw = Math.max(0, this.tw - 1); })
              Text(this.tw === 0 ? '关闭' : `${this.tw} g`)
                .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
                .width(66).textAlign(TextAlign.Center)
              Text('+')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(28).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(7)
                .onClick(() => { this.tw = Math.min(250, this.tw + 1); })
            }.width('100%')
            Slider({ value: this.tw, min: 0, max: 250, step: 1, style: SliderStyle.OutSet })
              .trackColor(this.t().line).selectedColor(this.t().brand).blockColor(this.t().brand).height(20)
              .onChange((v: number) => { this.tw = Math.round(v); })

            this.stepperRow('预浸时长', this.pre === 0 ? '关闭' : `${this.pre} s`,
              () => { this.pre = Math.max(0, this.pre - 1); },
              () => { this.pre = Math.min(20, this.pre + 1); })

            if (this.binReady && this.mode === 0) {
              Row({ space: 6 }) {
                Text('预浸强度').fontSize(12).fontColor(this.t().muted)
                Blank()
                ForEach([0, 1, 2], (lvl: number) => {
                  Text(lvl === 0 ? '低' : (lvl === 1 ? '中' : '高'))
                    .fontSize(12)
                    .fontWeight(this.soakLvl === lvl ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.soakLvl === lvl ? this.t().onBrand : this.t().ink)
                    .width(44).height(26).textAlign(TextAlign.Center)
                    .backgroundColor(this.soakLvl === lvl ? this.t().brand : this.t().field)
                    .borderRadius(10)
                    .onClick(() => { this.soakLvl = lvl; })
                })
              }.width('100%')
            } else if (this.binReady) {
              this.stepperRow('预浸流速', `${this.preFlow.toFixed(1)} ml/s`,
                () => { this.preFlow = Math.max(1.0, Math.round((this.preFlow - 0.2) * 10) / 10); },
                () => { this.preFlow = Math.min(4.0, Math.round((this.preFlow + 0.2) * 10) / 10); })
              this.stepperRow('最高限压', `${this.maxP} bar`,
                () => { this.maxP = Math.max(1, this.maxP - 1); },
                () => { this.maxP = Math.min(12, this.maxP + 1); })
            }
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 4. 分段曲线编辑
          this.stepEditorCard()
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      // 底部操作栏
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Button(this.busy ? '写入中…' : '写入当前方案')
            .height(38).fontSize(13.5).fontWeight(FontWeight.Medium)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(19)
            .layoutWeight(1.4)
            .enabled(!this.busy && this.machineState === 0)
            .onClick(() => this.handleSaveCurrent())
          Button('另存为新方案')
            .height(38).fontSize(12.5).fontColor(this.t().ink)
            .backgroundColor(this.t().field).border({ width: 1, color: this.t().line }).borderRadius(19)
            .layoutWeight(1)
            .enabled(!this.busy && this.machineState === 0 && this.binReady)
            .onClick(() => this.handleSaveAsNew())
        }.width('100%')

        if (this.binReady) {
          Row() {
            Text(this.confirmDelete ? '确认删除当前方案' : '删除当前机内方案')
              .fontSize(12).fontColor(this.t().warn)
              .padding({ top: 4, bottom: 4 })
              .onClick(() => this.handleDeleteCurrent())
          }.width('100%').justifyContent(FlexAlign.Center)
        }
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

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
import { vibrator } from '@kit.SensorServiceKit';
import {
  buildProfilesBin, editOliwareProfile, encodeUtf8Max, exportOliwareProfileJson,
  extractProfileDraft, fetchOliwareProfilesBin, OliwareProfileDraft, OliwareProfileDraftStep,
  parseOliwareProfileJson, parseProfilesBin, patchProfilePair, ProfileBinaryPair,
  ProfilesBinArchive, uploadOliwareProfilesBinRaw
} from '../data/OliwareClient';
import { OliwareProfileItem, OliwareProfileStep, Theme, themeOf } from '../model/Model';

interface CurveSegRange {
  s0: number;
  s1: number;
  sy: number;
}

const PRESSURE_PRESETS: number[] = [2, 4, 6, 8, 9];
const FLOW_PRESETS: number[] = [1.5, 2.0, 2.5, 3.0, 4.0];

interface EditorSnapshot {
  nameText: string;
  mode: number;
  tc: number;
  tw: number;
  pre: number;
  soakLvl: number;
  preFlow: number;
  maxP: number;
  steps: OliwareProfileDraftStep[];
  selStepIdx: number;
}

@Component
export struct ProfileEditorSheet {
  @Prop @Watch('redrawCurve') themeName: string = 'obsidian';
  @Prop machineHost: string = '';
  @Prop machineState: number = 0;
  @Prop profile: OliwareProfileItem | null = null;
  @Prop fallbackTemp: number = 93;
  @Prop @Watch('onPrefillJsonChange') prefillJson: string = '';

  onClose: () => void = () => {};
  onSaved: (selectIdx: number, toastMsg: string) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State nameText: string = '';
  @State @Watch('redrawCurve') mode: number = 0;
  @State tc: number = 93;
  @State tw: number = 36;
  @State @Watch('redrawCurve') pre: number = 0;
  @State @Watch('redrawCurve') soakLvl: number = 1;
  @State @Watch('redrawCurve') preFlow: number = 2.0;
  @State maxP: number = 9;
  @State @Watch('redrawCurve') steps: OliwareProfileDraftStep[] = [];
  @State @Watch('redrawCurve') selStepIdx: number = 0;
  @State busy: boolean = false;
  @State hydrating: boolean = false;
  @State binReady: boolean = false;
  @State importOpen: boolean = false;
  @State importText: string = '';
  @State confirmDelete: boolean = false;
  @State @Watch('redrawCurve') chartW: number = 320;
  @State sheetW: number = 360;
  @State curveDragging: boolean = false;
  @State undoDepth: number = 0;
  @State redoDepth: number = 0;

  private archive: ProfilesBinArchive | null = null;
  private hydratePromise: Promise<void> | null = null;
  private closed: boolean = false;
  private confirmDelTimer: number = -1;
  private curveSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private curveCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.curveSettings);
  private curveReady: boolean = false;
  private curveSegRanges: CurveSegRange[] = [];
  private curveTotT: number = 30;
  private curveMaxY: number = 12;
  private dragMode: string = '';
  private dragTotT: number = 30;
  private dragS0: number = 0;
  private undoStack: EditorSnapshot[] = [];
  private redoStack: EditorSnapshot[] = [];
  private originalSnap: EditorSnapshot | null = null;
  private lastDragHapticAt: number = 0;
  private appliedPrefill: string = '';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  aboutToAppear(): void {
    this.closed = false;
    this.appliedPrefill = '';
    this.initFromProp();
    this.consumePrefillJson();
    this.hydratePromise = this.hydrateFromMachineBin();
  }

  aboutToDisappear(): void {
    this.closed = true;
    this.appliedPrefill = '';
    if (this.confirmDelTimer !== -1) {
      clearTimeout(this.confirmDelTimer);
      this.confirmDelTimer = -1;
    }
  }

  private onPrefillJsonChange(): void {
    if (this.closed) {
      return;
    }
    if (this.prefillJson.trim() === '') {
      this.appliedPrefill = '';
      return;
    }
    this.consumePrefillJson();
  }

  private consumePrefillJson(): void {
    const raw: string = this.prefillJson.trim();
    if (raw === '' || raw === this.appliedPrefill) {
      return;
    }
    this.appliedPrefill = raw;
    const parsed: OliwareProfileDraft | null = parseOliwareProfileJson(raw);
    if (parsed === null) {
      this.onToast('AI 方案 JSON 解析失败，请重新生成或手动粘贴导入');
      return;
    }
    this.applyDraft(parsed);
    this.importText = '';
    this.importOpen = false;
    this.undoStack = [];
    this.redoStack = [];
    this.undoDepth = 0;
    this.redoDepth = 0;
    this.originalSnap = this.captureSnapshot();
    this.onToast(`已载入 AI 建议方案「${parsed.name}」（${parsed.steps.length}段），可微调后另存为新方案`);
  }

  private hapticLight(): void {
    try {
      vibrator.startVibration({ type: 'time', duration: 8 }, { id: 0, usage: 'touch' });
    } catch (_e) {
      // ignore devices without vibrator
    }
  }

  private cloneSteps(src: OliwareProfileDraftStep[]): OliwareProfileDraftStep[] {
    const out: OliwareProfileDraftStep[] = [];
    for (let i: number = 0; i < src.length; i++) {
      const st: OliwareProfileDraftStep = src[i];
      out.push({ target: st.target, durSec: st.durSec, rampSec: st.rampSec, cond: st.cond, exitVal: st.exitVal });
    }
    return out;
  }

  private captureSnapshot(): EditorSnapshot {
    return {
      nameText: this.nameText,
      mode: this.mode,
      tc: this.tc,
      tw: this.tw,
      pre: this.pre,
      soakLvl: this.soakLvl,
      preFlow: this.preFlow,
      maxP: this.maxP,
      steps: this.cloneSteps(this.steps),
      selStepIdx: this.selStepIdx
    };
  }

  private applySnapshot(s: EditorSnapshot): void {
    this.nameText = s.nameText;
    this.mode = s.mode;
    this.tc = s.tc;
    this.tw = s.tw;
    this.pre = s.pre;
    this.soakLvl = s.soakLvl;
    this.preFlow = s.preFlow;
    this.maxP = s.maxP;
    this.steps = this.cloneSteps(s.steps);
    this.selStepIdx = Math.max(0, Math.min(s.selStepIdx, this.steps.length - 1));
  }

  private pushUndo(): void {
    this.undoStack.push(this.captureSnapshot());
    if (this.undoStack.length > 30) {
      this.undoStack.shift();
    }
    this.redoStack = [];
    this.undoDepth = this.undoStack.length;
    this.redoDepth = 0;
  }

  private handleUndo(): void {
    if (this.undoStack.length === 0) {
      return;
    }
    const cur: EditorSnapshot = this.captureSnapshot();
    const prev: EditorSnapshot | undefined = this.undoStack.pop();
    if (prev === undefined) {
      return;
    }
    this.redoStack.push(cur);
    this.redoDepth = this.redoStack.length;
    this.undoDepth = this.undoStack.length;
    this.applySnapshot(prev);
  }

  private handleRedo(): void {
    if (this.redoStack.length === 0) {
      return;
    }
    const cur: EditorSnapshot = this.captureSnapshot();
    const next: EditorSnapshot | undefined = this.redoStack.pop();
    if (next === undefined) {
      return;
    }
    this.undoStack.push(cur);
    this.undoDepth = this.undoStack.length;
    this.redoDepth = this.redoStack.length;
    this.applySnapshot(next);
  }

  private draftDiffText(): string {
    const orig: EditorSnapshot | null = this.originalSnap;
    if (orig === null) {
      return '';
    }
    const cur: EditorSnapshot = this.captureSnapshot();
    const diffs: string[] = [];
    if (orig.nameText !== cur.nameText) { diffs.push(`名称：${orig.nameText} → ${cur.nameText}`); }
    if (orig.mode !== cur.mode) { diffs.push(`模式：${orig.mode === 1 ? '流量' : '压力'} → ${cur.mode === 1 ? '流量' : '压力'}`); }
    if (orig.tc !== cur.tc) { diffs.push(`水温：${orig.tc}°C → ${cur.tc}°C`); }
    if (orig.tw !== cur.tw) { diffs.push(`液重：${orig.tw}g → ${cur.tw}g`); }
    if (orig.pre !== cur.pre) { diffs.push(`预浸：${orig.pre}s → ${cur.pre}s`); }
    if (orig.soakLvl !== cur.soakLvl) { diffs.push(`预浸强度：${orig.soakLvl} → ${cur.soakLvl}`); }
    if (orig.preFlow !== cur.preFlow) { diffs.push(`预浸流速：${orig.preFlow} → ${cur.preFlow}`); }
    if (orig.maxP !== cur.maxP) { diffs.push(`限压：${orig.maxP}bar → ${cur.maxP}bar`); }
    if (orig.steps.length !== cur.steps.length) {
      diffs.push(`阶段数：${orig.steps.length} → ${cur.steps.length}`);
    } else {
      for (let i: number = 0; i < cur.steps.length; i++) {
        const a: OliwareProfileDraftStep = orig.steps[i];
        const b: OliwareProfileDraftStep = cur.steps[i];
        if (a.target !== b.target || a.durSec !== b.durSec || a.rampSec !== b.rampSec || a.cond !== b.cond || a.exitVal !== b.exitVal) {
          diffs.push(`第${i + 1}段：${a.target}/${a.durSec}s/${a.rampSec}s/${a.cond} → ${b.target}/${b.durSec}s/${b.rampSec}s/${b.cond}`);
        }
      }
    }
    return diffs.join('；');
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
      this.undoStack = [];
      this.redoStack = [];
      this.undoDepth = 0;
      this.redoDepth = 0;
      this.originalSnap = this.captureSnapshot();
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
    this.undoStack = [];
    this.redoStack = [];
    this.undoDepth = 0;
    this.redoDepth = 0;
    this.originalSnap = this.captureSnapshot();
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
        this.originalSnap = this.captureSnapshot();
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
    this.pushUndo();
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
    if (this.dragMode === '') {
      this.pushUndo();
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
    this.pushUndo();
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
    this.pushUndo();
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

  private async handleSaveCurrent(confirmed: boolean = false): Promise<void> {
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
      if (!confirmed) {
        const diff: string = this.draftDiffText();
        if (diff !== '') {
          this.getUIContext().showAlertDialog({
            title: '写入前确认',
            message: `相对原方案修改：\n${diff}`,
            autoCancel: true,
            primaryButton: { value: '取消', action: () => {} },
            secondaryButton: {
              value: '继续写入',
              action: () => { this.handleSaveCurrent(true); }
            }
          });
          return;
        }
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
          this.originalSnap = this.captureSnapshot();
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
        this.originalSnap = this.captureSnapshot();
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
    this.pushUndo();
    this.applyDraft(parsed);
    this.importOpen = false;
    this.importText = '';
    this.onToast(`已载入方案「${parsed.name}」（${parsed.steps.length}段），点写入即可生效`);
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
  paramTile(
    label: string,
    valText: string,
    valColor: string,
    onDec: () => void,
    onInc: () => void,
    dimmed: boolean,
    compactBtn: boolean,
    onValTap: (() => void) | null
  ) {
    Column({ space: 3 }) {
      Text(label)
        .fontSize(10.5).fontColor(this.t().muted).maxLines(1)
      Row({ space: compactBtn ? 2 : 4 }) {
        Text('−')
          .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          .width(compactBtn ? 22 : 24).height(compactBtn ? 22 : 24).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(6)
          .onClick(onDec)
        Text(valText)
          .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(valColor)
          .layoutWeight(1).textAlign(TextAlign.Center).maxLines(1)
          .onClick(() => {
            if (onValTap !== null) {
              onValTap();
            }
          })
        Text('+')
          .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          .width(compactBtn ? 22 : 24).height(compactBtn ? 22 : 24).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(6)
          .onClick(onInc)
      }.width('100%')
    }
    .layoutWeight(1)
    .padding({ left: 6, right: 6, top: 5, bottom: 5 })
    .backgroundColor(this.t().soft)
    .borderRadius(8)
    .opacity(dimmed ? 0.45 : 1)
  }

  @Builder
  soakLevelTile(dimmed: boolean) {
    Column({ space: 3 }) {
      Text('预浸档位')
        .fontSize(10.5).fontColor(this.t().muted).maxLines(1)
      Row({ space: 3 }) {
        ForEach([0, 1, 2], (lvl: number) => {
          Text(lvl === 0 ? '低' : (lvl === 1 ? '中' : '高'))
            .fontSize(11)
            .fontWeight(this.soakLvl === lvl ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.soakLvl === lvl ? this.t().onBrand : this.t().ink)
            .height(24).layoutWeight(1).textAlign(TextAlign.Center)
            .backgroundColor(this.soakLvl === lvl ? this.t().brand : this.t().field)
            .borderRadius(6)
            .onClick(() => { this.soakLvl = lvl; })
        })
      }.width('100%')
    }
    .layoutWeight(1)
    .padding({ left: 6, right: 6, top: 5, bottom: 5 })
    .backgroundColor(this.t().soft)
    .borderRadius(8)
    .opacity(dimmed ? 0.45 : 1)
  }

  private redrawCurve(): void {
    if (this.curveReady && !this.closed) {
      this.drawCurveCanvas(this.dragMode !== '' ? this.dragTotT : 0);
    }
  }

  private drawCurveCanvas(fixedTotT: number = 0): void {
    if (!this.curveReady) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.curveCtx;
    const W: number = Math.max(240, this.chartW);
    const H: number = 136;
    const px0: number = 28;
    const px1: number = W - 46;
    const py0: number = 28;
    const py1: number = 116;
    const pw: number = Math.max(80, px1 - px0);
    const ph: number = py1 - py0;
    const isFlow: boolean = this.mode === 1;
    let peakFlow: number = Math.max(0, this.preFlow);
    for (let i: number = 0; i < this.steps.length; i++) {
      if (this.steps[i].target > peakFlow) {
        peakFlow = this.steps[i].target;
      }
    }
    const maxY: number = isFlow ? (peakFlow <= 5.5 ? 6.0 : 10.0) : 12.0;
    const col: string = isFlow ? '#38BDF8' : this.t().brand;
    const colDark: string = '#15120E';
    const cPre: string = '#52C48A';
    const cGrid: string = this.t().line;
    const cTxt: string = this.t().faint;

    ctx.clearRect(0, 0, W, H);

    // 1. 计算各段起止时间与坐标点
    const preDur: number = Math.max(0, this.pre);
    const preY: number = isFlow ? Math.max(0.5, this.preFlow) : (this.soakLvl === 0 ? 1.5 : (this.soakLvl === 2 ? 3.5 : 2.5));
    let curT: number = preDur;
    let prevY: number = preDur > 0 ? preY : 0;
    const segRanges: CurveSegRange[] = [];
    const stepPaths: Array<Array<Array<number>>> = [];
    for (let i: number = 0; i < this.steps.length; i++) {
      const s: OliwareProfileDraftStep = this.steps[i];
      const d: number = Math.max(1, s.durSec);
      const r: number = Math.max(0, Math.min(d, s.rampSec));
      const sy: number = Math.max(0, Math.min(maxY, s.target));
      const s0: number = curT;
      const s1: number = curT + d;
      const pts: Array<Array<number>> = [[s0, prevY]];
      if (r > 0) {
        pts.push([s0 + r, sy]);
      } else {
        pts.push([s0, sy]);
      }
      pts.push([s1, sy]);
      stepPaths.push(pts);
      segRanges.push({ s0: s0, s1: s1, sy: sy });
      curT = s1;
      prevY = sy;
    }
    const rawTot: number = Math.max(12, curT);
    const totT: number = fixedTotT > 0 ? fixedTotT : Math.max(20, Math.ceil((rawTot + 4) / 5) * 5);
    this.curveSegRanges = segRanges;
    this.curveTotT = totT;
    this.curveMaxY = maxY;

    const px = (t: number): number => px0 + (Math.max(0, Math.min(totT, t)) / totT) * pw;
    const py = (v: number): number => py1 - (Math.max(0, Math.min(maxY, v)) / maxY) * ph;

    // 2. 网格与坐标轴刻度
    ctx.font = '10vp sans-serif';
    ctx.lineWidth = 1;
    const yTicks: number[] = isFlow
      ? (maxY <= 6.0 ? [0, 1.5, 3, 4.5, 6] : [0, 2.5, 5, 7.5, 10])
      : [0, 3, 6, 9, 12];
    ctx.textAlign = 'right';
    ctx.textBaseline = 'middle';
    for (let i: number = 0; i < yTicks.length; i++) {
      const yv: number = yTicks[i];
      const yy: number = py(yv);
      ctx.strokeStyle = cGrid;
      ctx.globalAlpha = 0.45;
      ctx.beginPath();
      ctx.moveTo(px0, yy);
      ctx.lineTo(px1, yy);
      ctx.stroke();
      ctx.globalAlpha = 1;
      ctx.fillStyle = cTxt;
      ctx.fillText(isFlow && yv % 1 !== 0 ? yv.toFixed(1) : `${yv}`, px0 - 5, yy);
    }

    const xStep: number = totT <= 30 ? 5 : (totT <= 60 ? 10 : (totT <= 120 ? 20 : 30));
    ctx.textAlign = 'center';
    ctx.textBaseline = 'top';
    for (let xv: number = 0; xv <= totT; xv += xStep) {
      const xx: number = px(xv);
      ctx.strokeStyle = cGrid;
      ctx.globalAlpha = 0.28;
      ctx.beginPath();
      ctx.moveTo(xx, py0);
      ctx.lineTo(xx, py1);
      ctx.stroke();
      ctx.globalAlpha = 1;
      ctx.fillStyle = cTxt;
      ctx.fillText(`${xv}s`, xx, py1 + 4);
    }

    // 绘图区外框
    ctx.strokeStyle = cGrid;
    ctx.globalAlpha = 0.7;
    ctx.strokeRect(px0, py0, pw, ph);
    ctx.globalAlpha = 1;

    // 3. 预浸虚线阴影区
    if (preDur > 0) {
      const preX: number = px(preDur);
      const prePy: number = py(preY);
      ctx.fillStyle = cPre;
      ctx.globalAlpha = 0.16;
      ctx.beginPath();
      ctx.moveTo(px0, py1);
      ctx.lineTo(px0, prePy);
      ctx.lineTo(preX, prePy);
      ctx.lineTo(preX, py1);
      ctx.closePath();
      ctx.fill();
      ctx.globalAlpha = 1;
      ctx.strokeStyle = cPre;
      ctx.lineWidth = 1.6;
      ctx.setLineDash([4, 3]);
      ctx.beginPath();
      ctx.moveTo(px0, prePy);
      ctx.lineTo(preX, prePy);
      ctx.stroke();
      ctx.setLineDash([]);
    }

    // 4. 分段面积与折线（选中段高亮渐变）
    for (let i: number = 0; i < stepPaths.length; i++) {
      const pts: Array<Array<number>> = stepPaths[i];
      const seg: CurveSegRange = segRanges[i];
      const active: boolean = i === this.selStepIdx;

      ctx.beginPath();
      ctx.moveTo(px(pts[0][0]), py(pts[0][1]));
      for (let k: number = 1; k < pts.length; k++) {
        ctx.lineTo(px(pts[k][0]), py(pts[k][1]));
      }
      ctx.lineTo(px(seg.s1), py1);
      ctx.lineTo(px(seg.s0), py1);
      ctx.closePath();
      if (active) {
        const grad: CanvasGradient = ctx.createLinearGradient(0, py0, 0, py1);
        grad.addColorStop(0, isFlow ? 'rgba(56,189,248,0.34)' : 'rgba(214,162,92,0.34)');
        grad.addColorStop(1, isFlow ? 'rgba(56,189,248,0.04)' : 'rgba(214,162,92,0.04)');
        ctx.fillStyle = grad;
      } else {
        ctx.fillStyle = 'rgba(255,255,255,0.05)';
      }
      ctx.fill();

      ctx.strokeStyle = col;
      ctx.globalAlpha = active ? 1 : 0.42;
      ctx.lineWidth = active ? 2.6 : 1.4;
      ctx.lineJoin = 'round';
      ctx.beginPath();
      ctx.moveTo(px(pts[0][0]), py(pts[0][1]));
      for (let k: number = 1; k < pts.length; k++) {
        ctx.lineTo(px(pts[k][0]), py(pts[k][1]));
      }
      ctx.stroke();
      ctx.globalAlpha = 1;

      if (active) {
        ctx.strokeStyle = col;
        ctx.globalAlpha = 0.45;
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.moveTo(px(seg.s0), py0);
        ctx.lineTo(px(seg.s0), py1);
        ctx.stroke();

        ctx.globalAlpha = 0.85;
        ctx.lineWidth = 1.4;
        ctx.beginPath();
        ctx.moveTo(px(seg.s1), py0);
        ctx.lineTo(px(seg.s1), py1);
        ctx.stroke();
        ctx.globalAlpha = 1;
      }
    }

    // 5. 顶部水平时长滑标 + 右侧垂直目标值滑标（与 Web/原厂一致）
    if (this.steps.length > 0 && this.selStepIdx >= 0 && this.selStepIdx < segRanges.length) {
      const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
      const seg: CurveSegRange = segRanges[this.selStepIdx];
      const hx: number = Math.max(px0 + 26, Math.min(px1 - 26, px(seg.s1)));
      const hy: number = Math.max(py0 + 11, Math.min(py1 - 11, py(seg.sy)));
      const midX: number = px((seg.s0 + seg.s1) / 2);
      const dotY: number = py(seg.sy);

      // 顶部轨道
      ctx.strokeStyle = cGrid;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(px0, 14);
      ctx.lineTo(px1, 14);
      ctx.stroke();

      ctx.strokeStyle = col;
      ctx.lineWidth = 2.8;
      ctx.beginPath();
      ctx.moveTo(px(seg.s0), 14);
      ctx.lineTo(px(seg.s1), 14);
      ctx.stroke();

      // 顶部时长胶囊 ‹ 25s ›
      this.fillRoundRect(ctx, hx - 26, 3, 52, 22, 11, col);
      ctx.fillStyle = colDark;
      ctx.font = 'bold 10.5vp sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(`‹ ${s.durSec}s ›`, hx, 14.5);

      // 右侧虚线引导 + 垂直轨道
      ctx.strokeStyle = col;
      ctx.globalAlpha = 0.55;
      ctx.lineWidth = 1.2;
      ctx.setLineDash([3, 3]);
      ctx.beginPath();
      ctx.moveTo(px(seg.s1), dotY);
      ctx.lineTo(W - 40, dotY);
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.globalAlpha = 1;

      const trackX: number = W - 22;
      ctx.strokeStyle = cGrid;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(trackX, py0);
      ctx.lineTo(trackX, py1);
      ctx.stroke();

      // 右侧压力/流速胶囊
      this.fillRoundRect(ctx, W - 41, hy - 11, 38, 22, 11, col);
      ctx.fillStyle = colDark;
      ctx.font = 'bold 10.5vp sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(s.target.toFixed(1), W - 22, hy + 0.5);

      // 曲线高亮拖拽节点
      ctx.beginPath();
      ctx.arc(midX, dotY, 5.5, 0, Math.PI * 2);
      ctx.fillStyle = '#0B0B0A';
      ctx.fill();
      ctx.strokeStyle = col;
      ctx.lineWidth = 2.4;
      ctx.stroke();
    }
  }

  private fillRoundRect(
    ctx: CanvasRenderingContext2D,
    x: number, y: number, w: number, h: number, r: number, color: string
  ): void {
    ctx.fillStyle = color;
    ctx.beginPath();
    ctx.moveTo(x + r, y);
    ctx.lineTo(x + w - r, y);
    ctx.arcTo(x + w, y, x + w, y + r, r);
    ctx.lineTo(x + w, y + h - r);
    ctx.arcTo(x + w, y + h, x + w - r, y + h, r);
    ctx.lineTo(x + r, y + h);
    ctx.arcTo(x, y + h, x, y + h - r, r);
    ctx.lineTo(x, y + r);
    ctx.arcTo(x, y, x + r, y, r);
    ctx.closePath();
    ctx.fill();
  }

  private handleCurveTouch(e: TouchEvent): void {
    // 抬手或手势被系统取消时（此时 e.touches 通常为空），必须无条件收尾复位拖拽态
    if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
      if (this.dragMode !== '' || this.curveDragging) {
        this.dragMode = '';
        this.curveDragging = false;
        this.drawCurveCanvas(0);
      }
      return;
    }
    if (this.steps.length === 0) {
      return;
    }
    const pt: TouchObject | null = (e.changedTouches && e.changedTouches.length > 0)
      ? e.changedTouches[0]
      : (e.touches && e.touches.length > 0 ? e.touches[0] : null);
    if (pt === null) {
      return;
    }
    const W: number = Math.max(240, this.chartW);
    const px0: number = 28;
    const px1: number = W - 46;
    const py0: number = 28;
    const py1: number = 116;
    const x: number = pt.x;
    const y: number = pt.y;

    if (e.type === TouchType.Down) {
      // 1. 右侧垂直压力/流速滑标区（与顶部条严格互斥：x >= W - 44）
      if (x >= W - 44 && y >= py0 - 10 && y <= py1 + 10) {
        this.pushUndo();
        this.dragMode = 'val';
        this.dragTotT = this.curveTotT;
        this.curveDragging = true;
        e.stopPropagation();
        return;
      }
      // 2. 顶部水平时长滑标区（右界严格止于 px1，避免与右上角压力胶囊重叠）
      if (y <= 32 && x >= px0 - 10 && x <= px1) {
        this.pushUndo();
        this.dragMode = 'time';
        this.dragTotT = this.curveTotT;
        this.dragS0 = this.selStepIdx >= 0 && this.selStepIdx < this.curveSegRanges.length
          ? this.curveSegRanges[this.selStepIdx].s0 : 0;
        this.curveDragging = true;
        e.stopPropagation();
        return;
      }
      // 3. 当前段高亮拖拽节点
      if (this.selStepIdx >= 0 && this.selStepIdx < this.curveSegRanges.length) {
        const seg: CurveSegRange = this.curveSegRanges[this.selStepIdx];
        const midX: number = px0 + (((seg.s0 + seg.s1) / 2) / this.curveTotT) * (px1 - px0);
        const dotY: number = py1 - (seg.sy / this.curveMaxY) * (py1 - py0);
        if (Math.abs(x - midX) <= 20 && Math.abs(y - dotY) <= 20) {
          this.pushUndo();
          this.dragMode = 'val';
          this.dragTotT = this.curveTotT;
          this.curveDragging = true;
          e.stopPropagation();
          return;
        }
      }
      // 4. 点选画布各段切换阶段
      if (x >= px0 && x <= px1 && y >= py0 && y <= py1) {
        const tClick: number = ((x - px0) / (px1 - px0)) * this.curveTotT;
        for (let i: number = 0; i < this.curveSegRanges.length; i++) {
          if (tClick >= this.curveSegRanges[i].s0 && tClick <= this.curveSegRanges[i].s1) {
            if (this.selStepIdx !== i) {
              this.selStepIdx = i;
            }
            break;
          }
        }
      }
    } else if (e.type === TouchType.Move && this.dragMode !== '') {
      e.stopPropagation();
      if (this.selStepIdx < 0 || this.selStepIdx >= this.steps.length) {
        return;
      }
      const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
      if (this.dragMode === 'time') {
        const frac: number = Math.max(0, Math.min(1, (x - px0) / (px1 - px0)));
        const newD: number = Math.max(1, Math.min(240, Math.round(frac * this.dragTotT - this.dragS0)));
        if (newD !== s.durSec) {
          if (Date.now() - this.lastDragHapticAt > 70) {
            this.lastDragHapticAt = Date.now();
            this.hapticLight();
          }
          this.updateCurStep(s.target, newD, s.rampSec, s.cond, s.exitVal);
        }
      } else if (this.dragMode === 'val') {
        const frac: number = Math.max(0, Math.min(1, (py1 - y) / (py1 - py0)));
        const stepT: number = this.mode === 1 ? 0.2 : 0.5;
        const maxT: number = this.mode === 1 ? 9.4 : 12.0;
        const rawT: number = Math.round((frac * this.curveMaxY) / stepT) * stepT;
        const newT: number = Math.max(0, Math.min(maxT, Math.round(rawT * 10) / 10));
        if (newT !== s.target) {
          if (Date.now() - this.lastDragHapticAt > 70) {
            this.lastDragHapticAt = Date.now();
            this.hapticLight();
          }
          this.updateCurStep(newT, s.durSec, s.rampSec, s.cond, s.exitVal);
        }
      }
    }
  }

  private exitConditionDesc(cond: number): string {
    if (cond === 1) return '达到目标重量或时长即进入下步（先到为准）';
    if (cond === 2) return '压力达到阈值或时长结束即进入下步';
    if (cond === 3) return '流量达到阈值或时长结束即进入下步';
    return '按上方设定时长结束后进入下步';
  }

  @Builder
  curveAndStepCard() {
    Column({ space: 8 }) {
      Row() {
        Text('萃取曲线').fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text(' · 可拖动滑标或点选阶段').fontSize(11).fontColor(this.t().faint)
        Blank()
        Text(`${this.steps.length}段 · ${this.totalPreviewSec()}s`)
          .fontSize(11).fontColor(this.t().faint)
      }.width('100%')

      // 交互式触控画布（支持顶部拖时长、右侧拖压力/流速、点选切换段）
      Canvas(this.curveCtx)
        .width('100%')
        .height(136)
        .backgroundColor(this.t().field)
        .borderRadius(10)
        .onReady(() => {
          this.curveReady = true;
          this.drawCurveCanvas(0);
        })
        .onAreaChange((_oldVal: Area, newVal: Area) => {
          const w: number = Number(newVal.width);
          if (w > 120 && Math.abs(w - this.chartW) > 1) {
            this.chartW = w;
          }
        })
        .onTouch((e: TouchEvent) => this.handleCurveTouch(e))

      if (this.selStepIdx >= 0 && this.selStepIdx < this.steps.length) {
        // 步骤翻页 + 单行实时读数 + 增删（紧凑不占高度）
        Row({ space: 6 }) {
          Text('‹')
            .fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor(this.selStepIdx > 0 ? this.t().ink : this.t().faint)
            .width(28).height(28).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => {
              if (this.selStepIdx > 0) {
                this.selStepIdx = this.selStepIdx - 1;
              }
            })
          Row({ space: 6 }) {
            Text(`步骤 ${this.selStepIdx + 1}/${this.steps.length}`)
              .fontSize(12).fontColor(this.t().muted)
            Text(
              `${this.steps[this.selStepIdx].target.toFixed(1)} ${this.mode === 1 ? 'ml/s' : 'bar'} · ${this.steps[this.selStepIdx].durSec}s` +
              (this.steps[this.selStepIdx].rampSec > 0 ? ` · 缓升${this.steps[this.selStepIdx].rampSec}s` : '')
            )
              .fontSize(13).fontWeight(FontWeight.Bold)
              .fontColor(this.mode === 1 ? '#38BDF8' : this.t().brand)
              .maxLines(1)
          }
          .layoutWeight(1).justifyContent(FlexAlign.Center)
          Text('›')
            .fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor(this.selStepIdx < this.steps.length - 1 ? this.t().ink : this.t().faint)
            .width(28).height(28).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => {
              if (this.selStepIdx < this.steps.length - 1) {
                this.selStepIdx = this.selStepIdx + 1;
              }
            })
          Text('✕')
            .fontSize(12).fontWeight(FontWeight.Bold)
            .fontColor(this.steps.length > 1 ? this.t().warn : this.t().faint)
            .width(28).height(28).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.removeCurStep())
          Text('＋')
            .fontSize(14).fontWeight(FontWeight.Bold)
            .fontColor(this.steps.length < 5 ? this.t().brand : this.t().faint)
            .width(28).height(28).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.addStep())
        }.width('100%')

        // 快捷压力 / 流速预设芯片（一键调压）
        Row({ space: 5 }) {
          ForEach(this.mode === 1 ? FLOW_PRESETS : PRESSURE_PRESETS, (pv: number) => {
            Text(this.mode === 1 ? `${pv.toFixed(1)} ml/s` : `${pv} bar`)
              .fontSize(11)
              .fontWeight(Math.abs(this.steps[this.selStepIdx].target - pv) < 0.05 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(Math.abs(this.steps[this.selStepIdx].target - pv) < 0.05 ? this.t().onBrand : this.t().ink)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor(
                Math.abs(this.steps[this.selStepIdx].target - pv) < 0.05
                  ? (this.mode === 1 ? '#38BDF8' : this.t().brand)
                  : this.t().field
              )
              .borderRadius(7)
              .onClick(() => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(pv, s.durSec, s.rampSec, s.cond, s.exitVal);
              })
          }, (pv: number) => `${this.mode}_${pv}_${this.steps[this.selStepIdx].target}`)
        }
        .width('100%').justifyContent(FlexAlign.Center)

        // 紧凑 3 列微调卡（目标压力/流速 | 阶段时长 | 缓升时间）
        Row({ space: 6 }) {
          Column({ space: 4 }) {
            Text(this.mode === 1 ? '目标流速' : '目标压力').fontSize(10.5).fontColor(this.t().muted)
            Row({ space: 4 }) {
              Text('−')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target - (this.mode === 1 ? 0.2 : 0.5), s.durSec, s.rampSec, s.cond, s.exitVal);
                })
              Text(this.steps[this.selStepIdx].target.toFixed(1))
                .fontSize(13).fontWeight(FontWeight.Bold)
                .fontColor(this.mode === 1 ? '#38BDF8' : this.t().brand)
                .layoutWeight(1).textAlign(TextAlign.Center)
              Text('+')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target + (this.mode === 1 ? 0.2 : 0.5), s.durSec, s.rampSec, s.cond, s.exitVal);
                })
            }.width('100%')
          }
          .layoutWeight(1).padding(7).backgroundColor(this.t().soft).borderRadius(9)

          Column({ space: 4 }) {
            Text('阶段时长').fontSize(10.5).fontColor(this.t().muted)
            Row({ space: 4 }) {
              Text('−')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec - 1, s.rampSec, s.cond, s.exitVal);
                })
              Text(`${this.steps[this.selStepIdx].durSec}s`)
                .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .layoutWeight(1).textAlign(TextAlign.Center)
              Text('+')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec + 1, s.rampSec, s.cond, s.exitVal);
                })
            }.width('100%')
          }
          .layoutWeight(1).padding(7).backgroundColor(this.t().soft).borderRadius(9)

          Column({ space: 4 }) {
            Text('缓升时间').fontSize(10.5).fontColor(this.t().muted)
            Row({ space: 4 }) {
              Text('−')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec, s.rampSec - 1, s.cond, s.exitVal);
                })
              Text(`${this.steps[this.selStepIdx].rampSec}s`)
                .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .layoutWeight(1).textAlign(TextAlign.Center)
              Text('+')
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(6)
                .onClick(() => {
                  const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                  this.updateCurStep(s.target, s.durSec, s.rampSec + 1, s.cond, s.exitVal);
                })
            }.width('100%')
          }
          .layoutWeight(1).padding(7).backgroundColor(this.t().soft).borderRadius(9)
        }.width('100%')

        // 退出条件 3-Tab 分段条 + 说明
        Row({ space: 4 }) {
          Text('按时间')
            .fontSize(11.5).fontWeight(this.steps[this.selStepIdx].cond === 0 ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.steps[this.selStepIdx].cond === 0 ? this.t().onBrand : this.t().ink)
            .height(28).layoutWeight(1).textAlign(TextAlign.Center)
            .backgroundColor(this.steps[this.selStepIdx].cond === 0 ? (this.mode === 1 ? '#38BDF8' : this.t().brand) : this.t().field)
            .borderRadius(8)
            .onClick(() => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec, 0, 0);
            })
          Text('按重量 g')
            .fontSize(11.5).fontWeight(this.steps[this.selStepIdx].cond === 1 ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.steps[this.selStepIdx].cond === 1 ? this.t().onBrand : this.t().ink)
            .height(28).layoutWeight(1).textAlign(TextAlign.Center)
            .backgroundColor(this.steps[this.selStepIdx].cond === 1 ? (this.mode === 1 ? '#38BDF8' : this.t().brand) : this.t().field)
            .borderRadius(8)
            .onClick(() => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec, 1, s.cond === 1 && s.exitVal >= 3 ? s.exitVal : 18);
            })
          if (this.mode === 0) {
            Text('按流量 ml/s')
              .fontSize(11.5).fontWeight(this.steps[this.selStepIdx].cond === 3 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.steps[this.selStepIdx].cond === 3 ? this.t().onBrand : this.t().ink)
              .height(28).layoutWeight(1).textAlign(TextAlign.Center)
              .backgroundColor(this.steps[this.selStepIdx].cond === 3 ? this.t().brand : this.t().field)
              .borderRadius(8)
              .onClick(() => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 3, s.cond === 3 && s.exitVal >= 1 ? s.exitVal : 2.0);
              })
          } else {
            Text('按压力 bar')
              .fontSize(11.5).fontWeight(this.steps[this.selStepIdx].cond === 2 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.steps[this.selStepIdx].cond === 2 ? this.t().onBrand : this.t().ink)
              .height(28).layoutWeight(1).textAlign(TextAlign.Center)
              .backgroundColor(this.steps[this.selStepIdx].cond === 2 ? '#38BDF8' : this.t().field)
              .borderRadius(8)
              .onClick(() => {
                const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
                this.updateCurStep(s.target, s.durSec, s.rampSec, 2, s.cond === 2 && s.exitVal >= 1 ? s.exitVal : 4.0);
              })
          }
        }.width('100%')

        if (this.steps[this.selStepIdx].cond === 1) {
          this.stepperRow(
            '退出液重（先到为准）',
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
            '退出压力（先到为准）',
            `${this.steps[this.selStepIdx].exitVal.toFixed(1)} bar`,
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec, 2, Math.max(1.0, Math.round((s.exitVal - 0.2) * 10) / 10));
            },
            () => {
              const s: OliwareProfileDraftStep = this.steps[this.selStepIdx];
              this.updateCurStep(s.target, s.durSec, s.rampSec, 2, Math.min(12.0, Math.round((s.exitVal + 0.2) * 10) / 10));
            }
          )
        } else if (this.steps[this.selStepIdx].cond === 3) {
          this.stepperRow(
            '退出流量（先到为准）',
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
        Text(this.exitConditionDesc(this.steps[this.selStepIdx].cond))
          .fontSize(11).fontColor(this.t().faint).width('100%').textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding(10)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(12)
  }

  build() {
    Column({ space: 6 }) {
      // 顶部标题栏
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          Text('在线调参 · 方案编辑器')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text(this.hydrating ? '正在同步机内方案库…' : (this.binReady ? '已同步完整 profiles.bin' : '快速参数编辑模式'))
            .fontSize(11).fontColor(this.t().faint)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        Text('↶')
          .fontSize(15).fontColor(this.undoDepth > 0 ? this.t().ink : this.t().faint)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(8)
          .onClick(() => this.handleUndo())
        Text('↷')
          .fontSize(15).fontColor(this.redoDepth > 0 ? this.t().ink : this.t().faint)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(8)
          .onClick(() => this.handleRedo())
        Text('导入')
          .fontSize(12).fontColor(this.t().ink)
          .padding({ left: 9, right: 9, top: 5, bottom: 5 })
          .backgroundColor(this.t().field).borderRadius(8)
          .onClick(() => { this.importOpen = !this.importOpen; })
        Text('导出')
          .fontSize(12).fontColor(this.t().ink)
          .padding({ left: 9, right: 9, top: 5, bottom: 5 })
          .backgroundColor(this.t().field).borderRadius(8)
          .onClick(() => this.handleExportJson())
        Text('✕')
          .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().muted)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(8)
          .onClick(() => this.onClose())
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10 })

      Scroll() {
        Column({ space: 7 }) {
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
                  .type(ButtonType.Normal)
                  .height(36).fontSize(12).fontColor(this.t().onBrand)
                  .backgroundColor(this.t().brand).borderRadius(10)
                  .layoutWeight(1)
                  .onClick(() => this.handleImportJson())
                Button('取消')
                  .type(ButtonType.Normal)
                  .height(36).fontSize(12).fontColor(this.t().muted)
                  .backgroundColor(this.t().field).borderRadius(10)
                  .onClick(() => { this.importOpen = false; })
              }.width('100%')
            }
            .width('100%').padding(10)
            .backgroundColor(this.t().card)
            .border({ width: 1, color: this.t().line })
            .borderRadius(12)
          }

          // 1. 名称与模式（单行紧凑，内联字节计数）
          Row({ space: 6 }) {
            TextInput({ text: this.nameText, placeholder: '方案名（支持中文）' })
              .height(32).fontSize(13.5).fontColor(this.t().ink)
              .placeholderColor(this.t().faint)
              .backgroundColor(this.t().field).borderRadius(8)
              .padding({ left: 10, right: 8 })
              .layoutWeight(1)
              .onChange((v: string) => { this.nameText = v; })

            Text(`${encodeUtf8Max(this.nameText, 256).length}/23B`)
              .fontSize(10)
              .fontColor(encodeUtf8Max(this.nameText, 256).length > 23 ? this.t().warn : this.t().faint)

            Row({ space: 3 }) {
              Text('压力')
                .fontSize(11.5).fontWeight(this.mode === 0 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.mode === 0 ? this.t().onBrand : this.t().ink)
                .height(30).padding({ left: 9, right: 9 }).textAlign(TextAlign.Center)
                .backgroundColor(this.mode === 0 ? this.t().brand : this.t().field)
                .borderRadius(8)
                .onClick(() => this.switchMode(0))
              Text('流速')
                .fontSize(11.5).fontWeight(this.mode === 1 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.mode === 1 ? this.t().onBrand : this.t().ink)
                .height(30).padding({ left: 9, right: 9 }).textAlign(TextAlign.Center)
                .backgroundColor(this.mode === 1 ? '#38BDF8' : this.t().field)
                .borderRadius(8)
                .onClick(() => this.switchMode(1))
            }
          }
          .width('100%')
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(11)

          // 2. 统一响应式紧凑参数条（宽屏单行全览，窄屏 3+2 / 2+2 紧凑排列）
          Column({ space: 5 }) {
            if (this.sheetW >= 480) {
              Row({ space: 5 }) {
                this.paramTile(
                  '水温',
                  `${this.tc}°C`,
                  this.t().brand,
                  () => { this.tc = Math.max(50, this.tc - 1); },
                  () => { this.tc = Math.min(98, this.tc + 1); },
                  false,
                  true,
                  null
                )
                this.paramTile(
                  '液重',
                  this.tw === 0 ? '关闭' : `${this.tw}g`,
                  this.tw === 0 ? this.t().faint : this.t().brand,
                  () => { this.tw = Math.max(0, this.tw - 1); },
                  () => { this.tw = Math.min(250, this.tw + 1); },
                  false,
                  true,
                  () => { this.tw = this.tw === 0 ? 36 : 0; }
                )
                this.paramTile(
                  '预浸',
                  this.pre === 0 ? '关闭' : `${this.pre}s`,
                  this.pre === 0 ? this.t().faint : this.t().brand,
                  () => { this.pre = Math.max(0, this.pre - 1); },
                  () => { this.pre = Math.min(20, this.pre + 1); },
                  false,
                  true,
                  null
                )
                if (this.mode === 0) {
                  this.soakLevelTile(this.pre <= 0)
                } else {
                  this.paramTile(
                    '预流',
                    this.preFlow.toFixed(1),
                    '#38BDF8',
                    () => { this.preFlow = Math.max(1.0, Math.round((this.preFlow - 0.2) * 10) / 10); },
                    () => { this.preFlow = Math.min(4.0, Math.round((this.preFlow + 0.2) * 10) / 10); },
                    this.pre <= 0,
                    true,
                    null
                  )
                  this.paramTile(
                    '控流限压',
                    `${this.maxP}bar`,
                    this.t().brand,
                    () => { this.maxP = Math.max(1, this.maxP - 1); },
                    () => { this.maxP = Math.min(12, this.maxP + 1); },
                    false,
                    true,
                    null
                  )
                }
              }.width('100%')
            } else if (this.mode === 1) {
              Row({ space: 5 }) {
                this.paramTile(
                  '水温',
                  `${this.tc}°C`,
                  this.t().brand,
                  () => { this.tc = Math.max(50, this.tc - 1); },
                  () => { this.tc = Math.min(98, this.tc + 1); },
                  false,
                  true,
                  null
                )
                this.paramTile(
                  '液重',
                  this.tw === 0 ? '关闭' : `${this.tw}g`,
                  this.tw === 0 ? this.t().faint : this.t().brand,
                  () => { this.tw = Math.max(0, this.tw - 1); },
                  () => { this.tw = Math.min(250, this.tw + 1); },
                  false,
                  true,
                  () => { this.tw = this.tw === 0 ? 36 : 0; }
                )
                this.paramTile(
                  '预浸',
                  this.pre === 0 ? '关闭' : `${this.pre}s`,
                  this.pre === 0 ? this.t().faint : this.t().brand,
                  () => { this.pre = Math.max(0, this.pre - 1); },
                  () => { this.pre = Math.min(20, this.pre + 1); },
                  false,
                  true,
                  null
                )
              }.width('100%')
              Row({ space: 5 }) {
                this.paramTile(
                  '预浸流速',
                  this.preFlow.toFixed(1),
                  '#38BDF8',
                  () => { this.preFlow = Math.max(1.0, Math.round((this.preFlow - 0.2) * 10) / 10); },
                  () => { this.preFlow = Math.min(4.0, Math.round((this.preFlow + 0.2) * 10) / 10); },
                  this.pre <= 0,
                  false,
                  null
                )
                this.paramTile(
                  '最大限压',
                  `${this.maxP}bar`,
                  this.t().brand,
                  () => { this.maxP = Math.max(1, this.maxP - 1); },
                  () => { this.maxP = Math.min(12, this.maxP + 1); },
                  false,
                  false,
                  null
                )
              }.width('100%')
            } else {
              Row({ space: 5 }) {
                this.paramTile(
                  '水温',
                  `${this.tc}°C`,
                  this.t().brand,
                  () => { this.tc = Math.max(50, this.tc - 1); },
                  () => { this.tc = Math.min(98, this.tc + 1); },
                  false,
                  false,
                  null
                )
                this.paramTile(
                  '液重',
                  this.tw === 0 ? '关闭' : `${this.tw}g`,
                  this.tw === 0 ? this.t().faint : this.t().brand,
                  () => { this.tw = Math.max(0, this.tw - 1); },
                  () => { this.tw = Math.min(250, this.tw + 1); },
                  false,
                  false,
                  () => { this.tw = this.tw === 0 ? 36 : 0; }
                )
              }.width('100%')
              Row({ space: 5 }) {
                this.paramTile(
                  '预浸',
                  this.pre === 0 ? '关闭' : `${this.pre}s`,
                  this.pre === 0 ? this.t().faint : this.t().brand,
                  () => { this.pre = Math.max(0, this.pre - 1); },
                  () => { this.pre = Math.min(20, this.pre + 1); },
                  false,
                  false,
                  null
                )
                this.soakLevelTile(this.pre <= 0)
              }.width('100%')
            }
          }
          .width('100%')
          .padding(6)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(11)

          // 3. 交互式曲线与分段编辑（紧贴一起，拖动滑标/点预设芯片即时可见）
          this.curveAndStepCard()
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 10 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .enableScrollInteraction(!this.curveDragging)

      // 底部操作栏（单行紧凑；若无当前绑定方案如 AI 建议导入，仅展示「另存为新方案」）
      Row({ space: 8 }) {
        if (this.binReady && this.profile !== null) {
          Text(this.confirmDelete ? '确认删除' : '删除')
            .height(36)
            .padding({ left: 12, right: 12 })
            .fontSize(13)
            .fontColor(this.t().warn)
            .backgroundColor(this.t().field)
            .border({ width: 1, color: this.t().line, radius: 10 })
            .borderRadius(10)
            .textAlign(TextAlign.Center)
            .onClick(() => this.handleDeleteCurrent())
        }
        Button(this.busy && this.profile === null ? '写入中…' : '另存为新方案')
          .type(ButtonType.Normal)
          .height(36).fontSize(this.profile === null ? 13 : 12.5)
          .fontWeight(this.profile === null ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.profile === null ? this.t().onBrand : this.t().ink)
          .backgroundColor(this.profile === null ? this.t().brand : this.t().field)
          .border({ width: this.profile === null ? 0 : 1, color: this.t().line }).borderRadius(10)
          .layoutWeight(1)
          .enabled(!this.busy && this.machineState === 0 && this.binReady)
          .onClick(() => this.handleSaveAsNew())
        if (this.profile !== null) {
          Button(this.busy ? '写入中…' : '写入当前方案')
            .type(ButtonType.Normal)
            .height(36).fontSize(13).fontWeight(FontWeight.Medium)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
            .layoutWeight(1.3)
            .enabled(!this.busy && this.machineState === 0)
            .onClick(() => this.handleSaveCurrent())
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 12 })
      .backgroundColor(this.t().bg)
      .border({ width: { top: 1 }, color: this.t().line })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().bg)
    .onAreaChange((_o: Area, n: Area) => {
      const w: number = Number(n.width);
      if (w > 120 && Math.abs(w - this.sheetW) > 1) {
        this.sheetW = w;
      }
    })
  }
}

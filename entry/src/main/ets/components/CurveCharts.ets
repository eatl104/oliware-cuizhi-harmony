/**
 * 共享图表与进度条组件：流速柱状图、咖啡机屏幕压力/流量双曲线、养豆适饮期进度条。
 */
import { FlowSample, ScreenProfile, ScreenSample, Shot, Theme, themeOf } from '../model/Model';
import {
  analyzeScreenProfile, buildTargetPlan, CurveAnalytics, CurveDerivedPoint,
  daysSince, PhaseMarker, RestWindow, restWindow, TargetCurvePt, TargetPlan
} from '../model/Logic';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

export function flowPeakOf(samples: FlowSample[]): number {
  let m: number = 0;
  samples.forEach((p: FlowSample) => {
    if (p.flow > m) {
      m = p.flow;
    }
  });
  return m;
}

export function flowSpanOf(samples: FlowSample[]): number {
  return samples.length > 0 ? samples[samples.length - 1].ms : 0;
}

@Component
export struct ShotFlowBars {
  @Prop samples: FlowSample[] = [];
  @Prop barHeight: number = 22;
  @Prop ink: string = '#1f3a5f';

  build() {
    Row({ space: 1 }) {
      ForEach(this.samples, (p: FlowSample, i: number) => {
        Column()
          .layoutWeight(1)
          .height(flowPeakOf(this.samples) > 0
            ? Math.max(2, Math.min(this.barHeight, 2 + p.flow / flowPeakOf(this.samples) * (this.barHeight - 2)))
            : 2)
          .backgroundColor(this.ink)
          .opacity(0.35 + 0.65 * (i + 1) / Math.max(1, this.samples.length))
          .borderRadius(1)
      }, (p: FlowSample, i: number) => `${i}:${p.ms}:${p.flow.toFixed(2)}`)
    }
    .width('100%')
    .height(this.barHeight)
    .alignItems(VerticalAlign.Bottom)
  }
}

@Component
export struct ShotFlowSection {
  @Prop samples: FlowSample[] = [];
  @Prop themeName: string = 'obsidian';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  build() {
    Column() {
      Row() {
        Text('流速曲线').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Text(this.samples.length >= 2 ? '0.5 秒/格' : '未采集').tinyText(this.t().faint)
      }
      .width('100%')
      if (this.samples.length >= 2) {
        Column() {
          ShotFlowBars({ samples: this.samples, barHeight: 44, ink: this.t().brand })
        }
        .width('100%')
        .padding({ left: 6, right: 6, top: 8, bottom: 6 })
        .backgroundColor(this.t().field)
        .borderRadius(8)
        .margin({ top: 7 })

        Row() {
          Text('0s').tinyText(this.t().faint)
          Blank()
          Text(`峰值 ${flowPeakOf(this.samples).toFixed(2)} g/s`).tinyText(this.t().faint)
          Blank()
          Text(`${(flowSpanOf(this.samples) / 1000).toFixed(1)}s`).tinyText(this.t().faint)
        }
        .width('100%')
        .margin({ top: 4 })
      } else {
        Text('这杯没有保存流速曲线').tinyText(this.t().faint).margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.t().soft)
    .borderRadius(10)
    .margin({ top: 8 })
  }
}

interface CursorInspector {
  timeText: string;
  stageTitle: string;
  stageSub: string;
  pressureText: string;
  targetPressureText: string;
  flowText: string;
  targetFlowText: string;
  puckFlowText: string;
  liquidFlowText: string;
  stageWaterText: string;
  totalWaterText: string;
  weightText: string;
  resistanceText: string;
  tempText: string;
  targetTempText: string;
}

@Component
export struct ScreenProfileSection {
  @Prop @Watch('onProfileChanged') profile: ScreenProfile = {
    version: 1,
    duration: 0,
    mode: '',
    hasPressure: false,
    hasFlow: false,
    pressureMax: 0,
    flowMax: 0,
    status: 'partial',
    samples: [],
    extractedAt: ''
  };
  @Prop themeName: string = 'obsidian';
  @Prop chartWidth: number = 280;
  @Prop shot: Shot | null = null;
  @Prop compareProfile: ScreenProfile | null = null;
  @Prop compareLabel: string = '';

  @State playing: boolean = false;
  @State scrubMs: number = -1;
  @State playSpeed: number = 1;
  @State showPressure: boolean = true;
  @State showFlow: boolean = true;
  @State showWeight: boolean = true;
  @State showTemp: boolean = true;
  @State showTargets: boolean = true;
  @State showLiquidFlow: boolean = true;
  @State showResistance: boolean = false;
  @State showCompare: boolean = false;
  @State fullScreen: boolean = false;
  @State fullChartWidth: number = 330;
  @State curPressureText: string = '0.0';
  @State curFlowText: string = '0.0';
  @State curWeightText: string = '—';
  @State curTempText: string = '—';
  @State curStageText: string = '';
  @State curAdvText: string = '';
  @State private cursorInfo: CursorInspector | null = null;

  private playTimer: number = -1;
  private lastProfileKey: string = '';
  private rScaleCacheFor: CurveAnalytics | null = null;
  private rScaleCacheVal: number = 3.5;
  private waterPrefixFor: ScreenProfile | null = null;
  private waterPrefixVals: number[] = [];
  private curveStats: CurveAnalytics = {
    points: [],
    hasLiquidFlow: false,
    hasResistance: false,
    firstDripSec: -1,
    peakLiquidFlow: 0,
    avgLiquidFlow: 0,
    channelingMs: -1,
    channelingR: 0
  };
  private targetPlan: TargetPlan = {
    targetTemp: 0,
    pressurePoints: [],
    markers: [],
    source: ''
  };

  private profileKey(): string {
    const shotKey: string = this.shot !== null ? `${this.shot.id}|${this.shot.updatedAt}` : '';
    return `${this.profile.extractedAt}|${this.profile.duration}|${this.profile.samples.length}|${shotKey}`;
  }

  aboutToAppear(): void {
    this.lastProfileKey = this.profileKey();
    this.curveStats = analyzeScreenProfile(this.profile);
    this.targetPlan = buildTargetPlan(this.profile, this.shot, this.curveStats);
    this.syncReadout(-1);
  }

  onProfileChanged(): void {
    const k: string = this.profileKey();
    if (k === this.lastProfileKey) {
      return;
    }
    this.lastProfileKey = k;
    this.stopReplay();
    this.curveStats = analyzeScreenProfile(this.profile);
    this.targetPlan = buildTargetPlan(this.profile, this.shot, this.curveStats);
    this.syncReadout(-1);
  }

  aboutToDisappear(): void {
    this.stopReplay();
  }

  private derivedAt(ms: number): CurveDerivedPoint | null {
    const list: CurveDerivedPoint[] = this.curveStats.points;
    if (list.length === 0) {
      return null;
    }
    let best: CurveDerivedPoint = list[0];
    let bestDiff: number = Math.abs(best.ms - ms);
    for (let i: number = 1; i < list.length; i++) {
      const d: number = Math.abs(list[i].ms - ms);
      if (d < bestDiff) {
        best = list[i];
        bestDiff = d;
      }
    }
    return best;
  }

  private syncReadout(ms: number): void {
    this.scrubMs = ms;
    const cs: CurveAnalytics = this.curveStats;
    if (ms < 0) {
      this.cursorInfo = null;
      this.curPressureText = this.profile.pressureMax.toFixed(1);
      this.curFlowText = this.profile.flowMax.toFixed(1);
      this.curWeightText = this.hasWeight() ? this.weightPeak().toFixed(1) : '—';
      this.curTempText = this.hasTemp() ? `${this.avgTemp()}` : '—';
      this.curStageText = '';
      const parts: string[] = [];
      if (cs.firstDripSec >= 0) {
        parts.push(`首滴 ${cs.firstDripSec.toFixed(1)}s`);
      }
      if (cs.hasLiquidFlow) {
        parts.push(`液流峰 ${cs.peakLiquidFlow.toFixed(1)} / 均 ${cs.avgLiquidFlow.toFixed(1)} g/s`);
      }
      if (cs.channelingMs >= 0) {
        parts.push(`疑似通道 @${(cs.channelingMs / 1000).toFixed(1)}s`);
      }
      this.curAdvText = parts.join(' · ');
      return;
    }
    const s: ScreenSample | null = this.sampleAt(ms);
    this.curPressureText = (s !== null ? s.pressure : 0).toFixed(1);
    this.curFlowText = (s !== null ? s.flow : 0).toFixed(1);
    this.curWeightText = this.hasWeight()
      ? (s !== null && s.weight !== undefined ? s.weight : 0).toFixed(1)
      : '—';
    this.curTempText = this.hasTemp()
      ? `${Math.round(s !== null && s.groupTemp !== undefined ? s.groupTemp : this.avgTemp())}`
      : '—';
    const pre: number = this.preinfSecVal() * 1000;
    const st: string = (s !== null && s.state === 1) || (pre > 0 && ms <= pre) ? '预浸' : '萃取';
    this.curStageText = `${st} · ${(ms / 1000).toFixed(1)}s`;
    const dp: CurveDerivedPoint | null = this.derivedAt(ms);
    const adv: string[] = [];
    if (dp !== null && dp.liquidFlow >= 0) {
      adv.push(`液流 ${dp.liquidFlow.toFixed(2)} g/s`);
    }
    if (dp !== null && dp.resistance >= 0) {
      adv.push(`阻力 ${dp.resistance.toFixed(1)}`);
    } else if (cs.hasResistance) {
      adv.push('阻力 —');
    }
    this.curAdvText = adv.join(' · ');
    this.cursorInfo = this.buildCursorInspector(ms);
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }


  private durationMs(): number {
    let base: number = Math.max(1000, Math.round(this.profile.duration * 1000));
    if (this.profile.samples.length > 0) {
      const last: number = this.profile.samples[this.profile.samples.length - 1].ms;
      if (last > base) {
        base = last;
      }
    }
    if (this.showCompare && this.compareProfile !== null) {
      const cmpDur: number = Math.round(this.compareProfile.duration * 1000);
      if (cmpDur > base) {
        base = cmpDur;
      }
      if (this.compareProfile.samples.length > 0) {
        const cmpLast: number = this.compareProfile.samples[this.compareProfile.samples.length - 1].ms;
        if (cmpLast > base) {
          base = cmpLast;
        }
      }
    }
    return base;
  }

  private preinfSecVal(): number {
    if (this.profile.preinfSec !== undefined && this.profile.preinfSec > 0) {
      return this.profile.preinfSec;
    }
    let preMs: number = 0;
    this.profile.samples.forEach((s: ScreenSample) => {
      if (s.state === 1 && s.ms > preMs) {
        preMs = s.ms;
      }
    });
    return preMs >= 500 ? Math.round(preMs / 100) / 10 : 0;
  }

  private hasWeight(): boolean {
    return this.profile.samples.some((s: ScreenSample) => s.weight !== undefined && s.weight > 0);
  }

  private weightPeak(): number {
    let m: number = this.profile.weightMax || 0;
    this.profile.samples.forEach((s: ScreenSample) => {
      if (s.weight !== undefined && s.weight > m) {
        m = s.weight;
      }
    });
    return m;
  }

  private hasTemp(): boolean {
    return this.profile.samples.some((s: ScreenSample) => s.groupTemp !== undefined && s.groupTemp > 0);
  }

  private avgTemp(): number {
    let sum: number = 0;
    let cnt: number = 0;
    this.profile.samples.forEach((s: ScreenSample) => {
      if (s.groupTemp !== undefined && s.groupTemp > 0) {
        sum += s.groupTemp;
        cnt += 1;
      }
    });
    return cnt > 0 ? Math.round(sum / cnt) : 0;
  }

  private interpTargetPt(pts: TargetCurvePt[], ms: number): number | null {
    if (pts.length === 0) {
      return null;
    }
    if (ms <= pts[0].ms) {
      return pts[0].val;
    }
    for (let i: number = 1; i < pts.length; i++) {
      if (ms <= pts[i].ms) {
        const dt: number = pts[i].ms - pts[i - 1].ms;
        const frac: number = dt > 0 ? (ms - pts[i - 1].ms) / dt : 0;
        return pts[i - 1].val + frac * (pts[i].val - pts[i - 1].val);
      }
    }
    return pts[pts.length - 1].val;
  }

  private waterPrefix(samples: ScreenSample[]): number[] {
    if (this.waterPrefixFor === this.profile && this.waterPrefixVals.length === samples.length) {
      return this.waterPrefixVals;
    }
    const vals: number[] = [];
    let sum: number = 0;
    vals.push(0);
    for (let k: number = 1; k < samples.length; k++) {
      const dtS: number = Math.max(0, (samples[k].ms - samples[k - 1].ms) / 1000);
      sum += 0.5 * ((samples[k - 1].flow || 0) + (samples[k].flow || 0)) * dtS;
      vals.push(sum);
    }
    this.waterPrefixFor = this.profile;
    this.waterPrefixVals = vals;
    return vals;
  }

  private buildCursorInspector(ms: number): CursorInspector | null {
    const samples: ScreenSample[] = this.profile.samples;
    if (samples.length === 0 || ms < 0) {
      return null;
    }
    let ci: number = 0;
    let bestDiff: number = Math.abs(samples[0].ms - ms);
    for (let i: number = 1; i < samples.length; i++) {
      const d: number = Math.abs(samples[i].ms - ms);
      if (d < bestDiff) {
        bestDiff = d;
        ci = i;
      }
    }
    const s: ScreenSample = samples[ci];
    const dp: CurveDerivedPoint | null = this.derivedAt(s.ms);

    const mks: PhaseMarker[] = this.targetPlan.markers;
    let mkIdx: number = -1;
    for (let k: number = 0; k < mks.length; k++) {
      if (mks[k].ms <= s.ms) {
        mkIdx = k;
      }
    }
    const curMk: PhaseMarker | null = mkIdx >= 0 ? mks[mkIdx] : null;
    const nextMk: PhaseMarker | null = (mkIdx + 1 < mks.length) ? mks[mkIdx + 1] : null;
    const stageStartMs: number = curMk !== null ? curMk.ms : 0;
    const stageEndMs: number = nextMk !== null ? nextMk.ms : this.durationMs();
    const stageName: string = curMk !== null ? curMk.label : (s.state === 1 ? '预浸' : '主萃');
    const stageTitle: string = `阶段 ${mkIdx >= 0 ? mkIdx + 1 : 1}：${stageName}`;
    const elapsedStageS: number = Math.max(0, (s.ms - stageStartMs) / 1000);
    const totalStageS: number = Math.max(0.1, (stageEndMs - stageStartMs) / 1000);

    const prefix: number[] = this.waterPrefix(samples);
    let startIdx: number = 0;
    while (startIdx < samples.length && samples[startIdx].ms < stageStartMs) {
      startIdx++;
    }
    let endIdx: number = samples.length - 1;
    while (endIdx > startIdx && samples[endIdx].ms > stageEndMs) {
      endIdx--;
    }
    const beforeStage: number = startIdx > 0 ? prefix[startIdx - 1] : 0;
    const totalMl: number = prefix[ci];
    const stageTotalMl: number = endIdx >= startIdx ? Math.max(0, prefix[endIdx] - beforeStage) : 0;
    const stageMl: number = ci >= startIdx ? Math.max(0, prefix[ci] - beforeStage) : 0;

    const tgtPVal: number | null = (s.targetPressure !== undefined && s.targetPressure > 0)
      ? s.targetPressure
      : this.interpTargetPt(this.targetPlan.pressurePoints, s.ms);

    return {
      timeText: `${(s.ms / 1000).toFixed(2)} s`,
      stageTitle: stageTitle,
      stageSub: `本段 ${elapsedStageS.toFixed(1)}s / ${totalStageS.toFixed(1)}s`,
      pressureText: `${s.pressure.toFixed(1)} bar`,
      targetPressureText: tgtPVal !== null && tgtPVal > 0 ? `${tgtPVal.toFixed(1)} bar` : '',
      flowText: `${s.flow.toFixed(1)} ml/s`,
      targetFlowText: s.targetFlow !== undefined && s.targetFlow > 0 ? `${s.targetFlow.toFixed(1)} ml/s` : '',
      puckFlowText: dp !== null && dp.puckFlow > 0.05 ? `${dp.puckFlow.toFixed(1)} ml/s` : '',
      liquidFlowText: dp !== null && dp.liquidFlow >= 0 ? `${dp.liquidFlow.toFixed(2)} g/s` : '',
      stageWaterText: `${stageMl.toFixed(1)} → ${stageTotalMl.toFixed(1)} ml`,
      totalWaterText: `${totalMl.toFixed(1)} ml`,
      weightText: s.weight !== undefined ? `${s.weight.toFixed(1)} g` : '',
      resistanceText: dp !== null && dp.resistance >= 0 ? dp.resistance.toFixed(2) : '',
      tempText: s.groupTemp !== undefined && s.groupTemp >= 50 ? `${s.groupTemp.toFixed(1)} °C` : '',
      targetTempText: this.targetPlan.targetTemp >= 50 ? `${this.targetPlan.targetTemp.toFixed(1)} °C` : ''
    };
  }

  @Builder
  tipRow(dotCol: string, label: string, val: string, compact: boolean) {
    Row({ space: 4 }) {
      Row().width(5).height(5).borderRadius(2.5).backgroundColor(dotCol)
      Text(label).fontSize(compact ? 9 : 10).fontColor(this.t().muted).maxLines(1)
      Blank()
      Text(val).fontSize(compact ? 9 : 10).fontWeight(FontWeight.Bold).fontColor(this.t().ink).maxLines(1)
    }
    .width('100%')
  }

  @Builder
  cursorTooltipCard(w: number, h: number) {
    if (this.cursorInfo !== null) {
      Column({ space: h >= 220 ? 3 : 2 }) {
        Text(this.cursorInfo.timeText)
          .fontSize(h >= 220 ? 12 : 10.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text(this.cursorInfo.stageTitle)
          .fontSize(h >= 220 ? 10.5 : 9.5).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.cursorInfo.stageSub)
          .fontSize(h >= 220 ? 9.5 : 8.5).fontWeight(FontWeight.Medium).fontColor('#B91C1C')
          .width('100%').padding({ left: 5, right: 5, top: 2, bottom: 2 })
          .backgroundColor(this.t().soft).borderRadius(4)

        this.tipRow('#B6873C', '压力', this.cursorInfo.pressureText, h < 220)
        if (h >= 220 && this.cursorInfo.targetPressureText !== '') {
          this.tipRow('#B6873C', '目标压力', this.cursorInfo.targetPressureText, false)
        }
        this.tipRow('#2684AB', '泵流量', this.cursorInfo.flowText, h < 220)
        if (h >= 220 && this.cursorInfo.targetFlowText !== '') {
          this.tipRow('#2684AB', '目标泵流', this.cursorInfo.targetFlowText, false)
        }
        if (this.cursorInfo.puckFlowText !== '') {
          this.tipRow('#0E9AA7', '粉饼流量', this.cursorInfo.puckFlowText, h < 220)
        }
        if (h >= 220 && this.cursorInfo.liquidFlowText !== '') {
          this.tipRow('#0E9AA7', '液流', this.cursorInfo.liquidFlowText, false)
        }
        this.tipRow('#2684AB', '阶段水量', this.cursorInfo.stageWaterText, h < 220)
        this.tipRow('#2684AB', '总泵水量', this.cursorInfo.totalWaterText, h < 220)
        if (h >= 220 && this.cursorInfo.weightText !== '') {
          this.tipRow('#2D7F62', '液重', this.cursorInfo.weightText, false)
        }
        if (h >= 220 && this.cursorInfo.resistanceText !== '') {
          this.tipRow('#9B59B6', '阻力 R', this.cursorInfo.resistanceText, false)
        }
        if (this.cursorInfo.tempText !== '') {
          this.tipRow('#D4882A', '温度', this.cursorInfo.tempText, h < 220)
        }
        if (h >= 220 && this.cursorInfo.targetTempText !== '') {
          this.tipRow('#D4882A', '目标温度', this.cursorInfo.targetTempText, false)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width(h >= 220 ? 176 : 156)
      .padding(h >= 220 ? 8 : 6)
      .backgroundColor(this.t().card)
      .opacity(0.96)
      .border({ width: 1, color: this.t().line })
      .borderRadius(10)
      .shadow({ radius: 12, color: '#26000000', offsetY: 4 })
      .hitTestBehavior(HitTestMode.None)
      .position({
        x: this.cursorX(w) > w * 0.52
          ? Math.max(6, this.cursorX(w) - (h >= 220 ? 176 : 156) - 8)
          : Math.min(w - (h >= 220 ? 176 : 156) - 6, this.cursorX(w) + 8),
        y: 6
      })
    }
  }

  private sampleAt(ms: number): ScreenSample | null {
    const list: ScreenSample[] = this.profile.samples;
    if (list.length === 0) {
      return null;
    }
    let best: ScreenSample = list[0];
    let bestDiff: number = Math.abs(best.ms - ms);
    for (let i: number = 1; i < list.length; i++) {
      const d: number = Math.abs(list[i].ms - ms);
      if (d < bestDiff) {
        best = list[i];
        bestDiff = d;
      }
    }
    return best;
  }

  private stageAtCursor(): string {
    if (this.scrubMs < 0) {
      return '';
    }
    const s: ScreenSample | null = this.sampleAt(this.scrubMs);
    if (s !== null && s.state === 1) {
      return '预浸';
    }
    if (s !== null && s.state === 2) {
      return '萃取';
    }
    const pre: number = this.preinfSecVal() * 1000;
    if (pre > 0 && this.scrubMs <= pre) {
      return '预浸';
    }
    return '萃取';
  }

  private stopReplay(): void {
    this.playing = false;
    if (this.playTimer !== -1) {
      clearInterval(this.playTimer);
      this.playTimer = -1;
    }
  }

  private toggleReplay(): void {
    if (this.playing) {
      this.stopReplay();
      return;
    }
    const total: number = this.durationMs();
    if (this.scrubMs < 0 || this.scrubMs >= total) {
      this.syncReadout(0);
    }
    this.playing = true;
    this.playTimer = setInterval(() => {
      const step: number = 100 * this.playSpeed;
      const next: number = this.scrubMs + step;
      if (next >= total) {
        this.syncReadout(total);
        this.stopReplay();
      } else {
        this.syncReadout(next);
      }
    }, 100);
  }

  private resetReplay(): void {
    this.stopReplay();
    this.syncReadout(-1);
  }

  private toggleSpeed(): void {
    this.playSpeed = this.playSpeed === 1 ? 2 : 1;
  }

  private pScaleMax(): number {
    let peak: number = this.profile.pressureMax;
    this.targetPlan.pressurePoints.forEach((pt: TargetCurvePt) => {
      if (pt.val > peak) {
        peak = pt.val;
      }
    });
    return Math.max(12, Math.ceil(peak / 3) * 3);
  }

  private fScaleMax(): number {
    return Math.max(8, Math.ceil(this.profile.flowMax / 2) * 2);
  }

  private wScaleMax(): number {
    const pk: number = this.weightPeak();
    return Math.max(40, Math.ceil((pk * 1.08) / 10) * 10);
  }

  /** 自动紧凑缩放温度轴（仿 Gaggimate：例如 87–95°C），让 1°C 波动清晰可见。 */
  private tempBounds(): Array<number> {
    let minT: number = 999;
    let maxT: number = 0;
    this.profile.samples.forEach((s: ScreenSample) => {
      if (s.groupTemp !== undefined && s.groupTemp >= 60 && s.groupTemp <= 115) {
        if (s.groupTemp < minT) { minT = s.groupTemp; }
        if (s.groupTemp > maxT) { maxT = s.groupTemp; }
      }
    });
    if (this.targetPlan.targetTemp >= 60 && this.targetPlan.targetTemp <= 115) {
      if (this.targetPlan.targetTemp < minT) { minT = this.targetPlan.targetTemp; }
      if (this.targetPlan.targetTemp > maxT) { maxT = this.targetPlan.targetTemp; }
    }
    if (minT > maxT) {
      return [86, 96];
    }
    let lo: number = Math.floor(minT - 2);
    let hi: number = Math.ceil(maxT + 2);
    while (hi - lo < 6) {
      lo -= 1;
      hi += 1;
    }
    return [lo, hi];
  }

  private hasTargets(): boolean {
    return this.targetPlan.pressurePoints.length >= 2 || this.targetPlan.targetTemp > 0;
  }

  private chartPoints(width: number, height: number, kind: string): Array<Array<number>> {
    const points: Array<Array<number>> = [];
    const totalMs: number = this.durationMs();
    const pScale: number = this.pScaleMax();
    const fScale: number = this.fScaleMax();
    const wScale: number = this.wScaleMax();
    const tb: Array<number> = this.tempBounds();
    const tMin: number = tb[0];
    const tSpan: number = Math.max(1, tb[1] - tb[0]);
    const padX: number = 6;
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    this.profile.samples.forEach((s: ScreenSample) => {
      const x: number = padX + Math.max(0, Math.min(1, s.ms / totalMs)) * (width - padX * 2);
      let norm: number = 0;
      if (kind === 'pressure') {
        norm = s.pressure / pScale;
      } else if (kind === 'flow') {
        norm = s.flow / fScale;
      } else if (kind === 'weight') {
        if (s.weight === undefined) {
          return;
        }
        norm = s.weight / wScale;
      } else {
        const g: number = s.groupTemp || 0;
        if (g <= 0) {
          return;
        }
        norm = (g - tMin) / tSpan;
      }
      const y: number = height - padBot - Math.max(0, Math.min(1, norm)) * plotH;
      points.push([x, y]);
    });
    return points;
  }

  private pressureAreaPoints(width: number, height: number): Array<Array<number>> {
    const line: Array<Array<number>> = this.chartPoints(width, height, 'pressure');
    if (line.length < 2) {
      return [];
    }
    const baseY: number = height - 10;
    const poly: Array<Array<number>> = [[line[0][0], baseY]];
    line.forEach((pt: Array<number>) => poly.push(pt));
    poly.push([line[line.length - 1][0], baseY]);
    return poly;
  }

  private targetPressurePoints(width: number, height: number): Array<Array<number>> {
    const pts: Array<Array<number>> = [];
    if (this.targetPlan.pressurePoints.length < 2) {
      return pts;
    }
    const totalMs: number = this.durationMs();
    const pScale: number = this.pScaleMax();
    const padX: number = 6;
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    this.targetPlan.pressurePoints.forEach((p: TargetCurvePt) => {
      const x: number = padX + Math.max(0, Math.min(1, p.ms / totalMs)) * (width - padX * 2);
      const y: number = height - padBot - Math.max(0, Math.min(1, p.val / pScale)) * plotH;
      pts.push([x, y]);
    });
    return pts;
  }

  private targetTempY(height: number): number {
    if (this.targetPlan.targetTemp <= 0) {
      return -20;
    }
    const tb: Array<number> = this.tempBounds();
    const tSpan: number = Math.max(1, tb[1] - tb[0]);
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    const norm: number = (this.targetPlan.targetTemp - tb[0]) / tSpan;
    return height - padBot - Math.max(0, Math.min(1, norm)) * plotH;
  }

  private rScaleMax(): number {
    if (this.rScaleCacheFor === this.curveStats) {
      return this.rScaleCacheVal;
    }
    let maxR: number = 0;
    this.curveStats.points.forEach((p: CurveDerivedPoint) => {
      if (p.resistance > maxR) {
        maxR = p.resistance;
      }
    });
    let next: number = 3.5;
    if (maxR > 0) {
      const padded: number = Math.ceil(maxR * 1.15 * 2) / 2;
      next = Math.max(3.5, Math.min(25.0, padded));
    }
    this.rScaleCacheFor = this.curveStats;
    this.rScaleCacheVal = next;
    return next;
  }

  private derivedChartPoints(width: number, height: number, kind: string): Array<Array<number>> {
    const points: Array<Array<number>> = [];
    const totalMs: number = this.durationMs();
    const fScale: number = this.fScaleMax();
    const padX: number = 6;
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    const rScale: number = this.rScaleMax();
    this.curveStats.points.forEach((p: CurveDerivedPoint) => {
      const val: number = kind === 'liquidFlow' ? p.liquidFlow : p.resistance;
      if (val < 0) {
        return;
      }
      const x: number = padX + Math.max(0, Math.min(1, p.ms / totalMs)) * (width - padX * 2);
      const norm: number = kind === 'liquidFlow' ? (val / fScale) : (val / rScale);
      const y: number = height - padBot - Math.max(0, Math.min(1, norm)) * plotH;
      points.push([x, y]);
    });
    return points;
  }

  private compareChartPoints(width: number, height: number, kind: string): Array<Array<number>> {
    const points: Array<Array<number>> = [];
    if (this.compareProfile === null || this.compareProfile.samples.length < 2) {
      return points;
    }
    const totalMs: number = this.durationMs();
    const pScale: number = this.pScaleMax();
    const fScale: number = this.fScaleMax();
    const padX: number = 6;
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    this.compareProfile.samples.forEach((s: ScreenSample) => {
      const x: number = padX + Math.max(0, Math.min(1, s.ms / totalMs)) * (width - padX * 2);
      const norm: number = kind === 'pressure' ? (s.pressure / pScale) : (s.flow / fScale);
      const y: number = height - padBot - Math.max(0, Math.min(1, norm)) * plotH;
      points.push([x, y]);
    });
    return points;
  }

  private compareDeltaSummary(): string {
    if (!this.showCompare || this.compareProfile === null) {
      return '';
    }
    const dSec: number = Math.round((this.profile.duration - this.compareProfile.duration) * 10) / 10;
    const dBar: number = Math.round((this.profile.pressureMax - this.compareProfile.pressureMax) * 10) / 10;
    const sSec: string = dSec >= 0 ? `+${dSec}s` : `${dSec}s`;
    const sBar: string = dBar >= 0 ? `+${dBar.toFixed(1)} bar` : `${dBar.toFixed(1)} bar`;
    const cmpStats: CurveAnalytics = analyzeScreenProfile(this.compareProfile);
    let dripPart: string = '';
    if (this.curveStats.firstDripSec >= 0 && cmpStats.firstDripSec >= 0) {
      const dDrip: number = Math.round((this.curveStats.firstDripSec - cmpStats.firstDripSec) * 10) / 10;
      dripPart = ` · 首滴 ${dDrip >= 0 ? '+' : ''}${dDrip.toFixed(1)}s`;
    }
    return `叠图对比(${this.compareLabel || '参照杯'})：时长 ${sSec} · 峰值 ${sBar}${dripPart}`;
  }

  private xOfMs(ms: number, width: number): number {
    const padX: number = 6;
    return padX + Math.max(0, Math.min(1, ms / this.durationMs())) * (width - padX * 2);
  }

  private cursorX(width: number): number {
    if (this.scrubMs < 0) {
      return -20;
    }
    return this.xOfMs(this.scrubMs, width);
  }

  private cursorY(height: number, kind: string): number {
    const s: ScreenSample | null = this.sampleAt(this.scrubMs);
    if (s === null) {
      return -20;
    }
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    let norm: number = 0;
    if (kind === 'pressure') {
      norm = s.pressure / this.pScaleMax();
    } else if (kind === 'flow') {
      norm = s.flow / this.fScaleMax();
    } else if (kind === 'weight') {
      norm = (s.weight || 0) / this.wScaleMax();
    } else {
      const tb: Array<number> = this.tempBounds();
      norm = ((s.groupTemp || 0) - tb[0]) / Math.max(1, tb[1] - tb[0]);
    }
    return height - padBot - Math.max(0, Math.min(1, norm)) * plotH;
  }

  private pillX(ms: number, width: number): number {
    const raw: number = this.xOfMs(ms, width) - 18;
    return Math.max(4, Math.min(width - 44, raw));
  }

  @Builder
  chartStage(w: number, h: number, isFull: boolean) {
    Stack({ alignContent: Alignment.TopStart }) {
      // 水平参考网格线（25% / 50% / 75%）
      Row().width(w).height(0.8).backgroundColor('#E6E0D5').position({ x: 0, y: Math.round(22 + (h - 32) * 0.25) })
      Row().width(w).height(0.8).backgroundColor('#E6E0D5').position({ x: 0, y: Math.round(22 + (h - 32) * 0.5) })
      Row().width(w).height(0.8).backgroundColor('#E6E0D5').position({ x: 0, y: Math.round(22 + (h - 32) * 0.75) })

      // 预浸淡绿背景带
      if (this.preinfSecVal() > 0) {
        Row()
          .width(Math.max(8, Math.min(w, (this.preinfSecVal() * 1000 / this.durationMs()) * w)))
          .height(h)
          .backgroundColor('#1A2D7F62')
          .border({ width: { right: 1 }, color: '#452D7F62' })
          .borderRadius({ topLeft: 12, bottomLeft: 12 })
      }

      // 阶段竖线 + 顶部胶囊标签（预浸 / 主萃 / 首滴 / 峰值 / 通道 / 分段）
      ForEach(this.targetPlan.markers, (m: PhaseMarker) => {
        Row()
          .width(1).height(h - 18)
          .backgroundColor(m.color)
          .opacity(0.42)
          .position({ x: this.xOfMs(m.ms, w), y: 18 })
        Text(m.label)
          .fontSize(isFull ? 9.5 : 8.5)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1F1C18')
          .backgroundColor('#FFFFFF')
          .border({ width: 0.8, color: m.color })
          .borderRadius(6)
          .padding({ left: 5, right: 5, top: 1, bottom: 1 })
          .position({ x: this.pillX(m.ms, w), y: 3 })
      }, (m: PhaseMarker) => `mk-${m.ms}-${m.label}-${w}`)

      // 左轴：紧凑温度刻度（若无温度则显示压力 bar）
      if (this.hasTemp() || this.targetPlan.targetTemp > 0) {
        Text(`${this.tempBounds()[1]}°`).fontSize(9).fontColor('#B8741E')
          .position({ x: 5, y: 20 })
        Text(`${Math.round((this.tempBounds()[0] + this.tempBounds()[1]) / 2)}°`).fontSize(9).fontColor('#B8741E')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.5) - 6 })
        Text(`${this.tempBounds()[0]}°`).fontSize(9).fontColor('#B8741E')
          .position({ x: 5, y: h - 18 })
      } else {
        Text(`${Math.round(this.pScaleMax() * 0.75)}b`).fontSize(9).fontColor('#9E7432')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.25) - 6 })
        Text(`${Math.round(this.pScaleMax() * 0.5)}b`).fontSize(9).fontColor('#9E7432')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.5) - 6 })
        Text(`${Math.round(this.pScaleMax() * 0.25)}b`).fontSize(9).fontColor('#9E7432')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.75) - 6 })
      }

      // 右轴：压力 bar（+ 全屏或有液重时同时标液重 g）
      Text(`${this.pScaleMax()}b`).fontSize(9).fontColor('#9E7432')
        .position({ x: w - (isFull && this.hasWeight() ? 54 : 26), y: 20 })
      Text(`${Math.round(this.pScaleMax() * 0.5)}b`).fontSize(9).fontColor('#9E7432')
        .position({ x: w - (isFull && this.hasWeight() ? 54 : 26), y: Math.round(22 + (h - 32) * 0.5) - 6 })
      if (isFull && this.hasWeight()) {
        Text(`${this.wScaleMax()}g`).fontSize(9).fontColor('#2D7F62').position({ x: w - 26, y: 20 })
        Text(`${Math.round(this.wScaleMax() * 0.5)}g`).fontSize(9).fontColor('#2D7F62')
          .position({ x: w - 26, y: Math.round(22 + (h - 32) * 0.5) - 6 })
      }

      // 目标温度水平虚线
      if (this.showTargets && this.showTemp && this.targetPlan.targetTemp > 0) {
        Polyline({ width: w, height: h })
          .points([[6, this.targetTempY(h)], [w - 6, this.targetTempY(h)]])
          .stroke('#99D4882A').strokeWidth(1.2).strokeDashArray([4, 3]).fillOpacity(0)
      }

      // 实际压力下方柔和香槟金面积填充
      if (this.profile.hasPressure && this.showPressure && this.profile.samples.length >= 2) {
        Polygon({ width: w, height: h })
          .points(this.pressureAreaPoints(w, h))
          .fill('#1EB6873C')
      }

      // 目标压力虚线（来自 .bin pdl_cdbar 或 App 分段/恒压设定）
      if (this.showTargets && this.showPressure && this.targetPlan.pressurePoints.length >= 2) {
        Polyline({ width: w, height: h })
          .points(this.targetPressurePoints(w, h))
          .stroke('#B8B6873C').strokeWidth(1.5).strokeDashArray([5, 3]).fillOpacity(0)
      }

      // 对比杯半透明虚线层（压力 + 泵流速）
      if (this.showCompare && this.compareProfile !== null && this.compareProfile.samples.length >= 2) {
        if (this.showPressure) {
          Polyline({ width: w, height: h })
            .points(this.compareChartPoints(w, h, 'pressure'))
            .stroke('#77B6873C').strokeWidth(1.5).strokeDashArray([5, 4]).fillOpacity(0)
        }
        if (this.showFlow) {
          Polyline({ width: w, height: h })
            .points(this.compareChartPoints(w, h, 'flow'))
            .stroke('#772684AB').strokeWidth(1.3).strokeDashArray([5, 4]).fillOpacity(0)
        }
      }

      // 主曲线层（香槟金压力 + 冰蓝泵流 + 翠绿液重 + 琥珀温度）
      if (this.profile.hasPressure && this.showPressure) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'pressure'))
          .stroke('#2EB6873C').strokeWidth(4.2).fillOpacity(0)
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'pressure'))
          .stroke('#B6873C').strokeWidth(2.2).fillOpacity(0)
      }
      if (this.profile.hasFlow && this.showFlow) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'flow'))
          .stroke('#2684AB').strokeWidth(1.9).fillOpacity(0)
      }
      if (this.hasWeight() && this.showWeight) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'weight'))
          .stroke('#2D7F62').strokeWidth(1.8).fillOpacity(0)
      }
      if (this.hasTemp() && this.showTemp) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'temp'))
          .stroke('#D4882A').strokeWidth(1.5).fillOpacity(0)
      }
      if (this.curveStats.hasLiquidFlow && this.showLiquidFlow) {
        Polyline({ width: w, height: h })
          .points(this.derivedChartPoints(w, h, 'liquidFlow'))
          .stroke('#0E9AA7').strokeWidth(1.7).strokeDashArray([4, 3]).fillOpacity(0)
      }
      if (this.curveStats.hasResistance && this.showResistance) {
        Polyline({ width: w, height: h })
          .points(this.derivedChartPoints(w, h, 'resistance'))
          .stroke('#9B59B6').strokeWidth(1.6).fillOpacity(0)
        if (this.curveStats.channelingMs >= 0) {
          Row()
            .width(8).height(8).borderRadius(4)
            .backgroundColor('#C26B35')
            .border({ width: 1.5, color: '#FFFFFF' })
            .position({
              x: this.xOfMs(this.curveStats.channelingMs, w) - 4,
              y: h - 10 - Math.max(0, Math.min(1, this.curveStats.channelingR / this.rScaleMax())) * (h - 32) - 4
            })
        }
      }

      // 回放游标竖线 + 曲线交点高光圆点
      if (this.scrubMs >= 0) {
        Row()
          .width(1.2).height(h)
          .backgroundColor('#6E685F')
          .opacity(0.6)
          .position({ x: this.cursorX(w), y: 0 })

        if (this.profile.hasPressure && this.showPressure) {
          Row()
            .width(7).height(7).borderRadius(4)
            .backgroundColor('#B6873C')
            .border({ width: 1.5, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3.5, y: this.cursorY(h, 'pressure') - 3.5 })
        }
        if (this.profile.hasFlow && this.showFlow) {
          Row()
            .width(6).height(6).borderRadius(3)
            .backgroundColor('#2684AB')
            .border({ width: 1.2, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3, y: this.cursorY(h, 'flow') - 3 })
        }
        if (this.hasWeight() && this.showWeight) {
          Row()
            .width(6).height(6).borderRadius(3)
            .backgroundColor('#2D7F62')
            .border({ width: 1.2, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3, y: this.cursorY(h, 'weight') - 3 })
        }

        this.cursorTooltipCard(w, h)
      }
    }
    .width(w)
    .height(h)
    .backgroundColor(this.t().field)
    .border({ width: 1, color: this.t().line })
    .borderRadius(12)
  }

  @Builder
  legendPills() {
    Flex({ wrap: FlexWrap.Wrap }) {
      Row({ space: 4 }) {
        Row().width(7).height(7).borderRadius(4).backgroundColor(this.showPressure ? '#B6873C' : '#C7C0B5')
        Text('压力').fontSize(10.5).fontColor(this.showPressure ? this.t().ink : this.t().faint)
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .margin({ right: 6, bottom: 6 })
      .backgroundColor(this.showPressure ? this.t().soft : this.t().field)
      .border({ width: 1, color: this.showPressure ? '#D9C398' : this.t().line, radius: 8 })
      .borderRadius(8)
      .onClick(() => { this.showPressure = !this.showPressure; })

      if (this.hasTargets()) {
        Row({ space: 4 }) {
          Row().width(9).height(2).backgroundColor(this.showTargets ? '#B6873C' : '#C7C0B5')
          Text('目标线').fontSize(10.5).fontColor(this.showTargets ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showTargets ? this.t().soft : this.t().field)
        .border({ width: 1, color: this.showTargets ? '#D9C398' : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showTargets = !this.showTargets; })
      }

      Row({ space: 4 }) {
        Row().width(7).height(7).borderRadius(4).backgroundColor(this.showFlow ? '#2684AB' : '#C7C0B5')
        Text('泵流').fontSize(10.5).fontColor(this.showFlow ? this.t().ink : this.t().faint)
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .margin({ right: 6, bottom: 6 })
      .backgroundColor(this.showFlow ? '#EBF5FA' : this.t().field)
      .border({ width: 1, color: this.showFlow ? '#B7D9E8' : this.t().line, radius: 8 })
      .borderRadius(8)
      .onClick(() => { this.showFlow = !this.showFlow; })

      if (this.hasWeight()) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showWeight ? '#2D7F62' : '#C7C0B5')
          Text('液重').fontSize(10.5).fontColor(this.showWeight ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showWeight ? this.t().okbg : this.t().field)
        .border({ width: 1, color: this.showWeight ? this.t().okline : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showWeight = !this.showWeight; })
      }

      if (this.curveStats.hasLiquidFlow) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showLiquidFlow ? '#0E9AA7' : '#C7C0B5')
          Text('液流 g/s').fontSize(10.5).fontColor(this.showLiquidFlow ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showLiquidFlow ? '#EAF7F8' : this.t().field)
        .border({ width: 1, color: this.showLiquidFlow ? '#B5DFE3' : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showLiquidFlow = !this.showLiquidFlow; })
      }

      if (this.curveStats.hasResistance) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showResistance ? '#9B59B6' : '#C7C0B5')
          Text('粉饼阻力').fontSize(10.5).fontColor(this.showResistance ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showResistance ? '#F5EFF8' : this.t().field)
        .border({ width: 1, color: this.showResistance ? '#D8C2E3' : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showResistance = !this.showResistance; })
      }

      if (this.hasTemp()) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showTemp ? '#D4882A' : '#C7C0B5')
          Text('温度').fontSize(10.5).fontColor(this.showTemp ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showTemp ? this.t().warnbg : this.t().field)
        .border({ width: 1, color: this.showTemp ? this.t().warnline : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showTemp = !this.showTemp; })
      }

      if (this.compareProfile !== null && this.compareProfile.samples.length >= 2) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showCompare ? '#7C5CBF' : '#C7C0B5')
          Text(`叠图·${this.compareLabel || '上一杯'}`).fontSize(10.5).fontColor(this.showCompare ? this.t().ink : this.t().faint)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showCompare ? '#F2EEFA' : this.t().field)
        .border({ width: 1, color: this.showCompare ? '#D0C2EA' : this.t().line, radius: 8 })
        .borderRadius(8)
        .onClick(() => { this.showCompare = !this.showCompare; })
      }
    }
    .width('100%')
  }

  @Builder
  fullScreenAnalysis() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text(this.profile.mode || '萃取曲线深度分析')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text(`${this.profile.duration}s · 峰压 ${this.profile.pressureMax.toFixed(1)} bar${this.hasWeight() ? ` · 液重 ${this.weightPeak().toFixed(1)} g` : ''}${this.targetPlan.targetTemp > 0 ? ` · 目标 ${this.targetPlan.targetTemp}°C` : ''}`)
            .fontSize(11.5).fontColor(this.t().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button('关闭')
          .type(ButtonType.Normal)
          .height(32).fontSize(12).fontColor(this.t().ink)
          .backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 10 }).borderRadius(10)
          .padding({ left: 14, right: 14 })
          .onClick(() => { this.fullScreen = false; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 44, bottom: 10 })
      .backgroundColor(this.t().screen)
      .border({ width: { bottom: 1 }, color: this.t().line })

      Scroll() {
        Column() {
          ForEach([this.fullChartWidth], (fw: number) => {
            this.chartStage(fw, 280, true)
          }, (fw: number) => `fs-stage-${fw}-${this.profile.duration}`)

          Row() {
            Text('0s').fontSize(10.5).fontColor(this.t().faint)
            Blank()
            Text(`${(this.durationMs() / 4000).toFixed(1)}s`).fontSize(10.5).fontColor(this.t().faint)
            Blank()
            Text(`${(this.durationMs() / 2000).toFixed(1)}s`).fontSize(10.5).fontColor(this.t().faint)
            Blank()
            Text(`${(this.durationMs() * 3 / 4000).toFixed(1)}s`).fontSize(10.5).fontColor(this.t().faint)
            Blank()
            Text(`${(this.durationMs() / 1000).toFixed(1)}s`).fontSize(10.5).fontColor(this.t().faint)
          }
          .width(this.fullChartWidth)
          .margin({ top: 5 })

          Row({ space: 6 }) {
            Column() {
              Text(this.curPressureText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#B6873C')
              Text('压力 bar').fontSize(10).fontColor(this.t().muted)
            }.layoutWeight(1).padding(8).backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 12 }).borderRadius(12)
            Column() {
              Text(this.curFlowText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#2684AB')
              Text('泵流 ml/s').fontSize(10).fontColor(this.t().muted)
            }.layoutWeight(1).padding(8).backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 12 }).borderRadius(12)
            Column() {
              Text(this.curWeightText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#2D7F62')
              Text('液重 g').fontSize(10).fontColor(this.t().muted)
            }.layoutWeight(1).padding(8).backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 12 }).borderRadius(12)
            Column() {
              Text(this.curTempText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#D4882A')
              Text('温度 °C').fontSize(10).fontColor(this.t().muted)
            }.layoutWeight(1).padding(8).backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 12 }).borderRadius(12)
          }
          .width('100%')
          .margin({ top: 10 })

          if (this.curAdvText !== '' || this.curStageText !== '') {
            Text(`${this.curStageText !== '' ? `${this.curStageText} · ` : ''}${this.curAdvText}`)
              .fontSize(11.5).fontColor(this.t().ink)
              .width('100%').padding(9).backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 10 }).borderRadius(10).margin({ top: 8 })
          }

          if (this.profile.samples.length >= 2) {
            Row({ space: 8 }) {
              Row() {
                SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
                  .fontSize(15)
                  .fontColor([this.t().onBrand])
              }
              .width(34).height(30)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)
              .backgroundColor(this.t().brand)
              .borderRadius(8)
              .onClick(() => this.toggleReplay())
              Slider({
                value: this.scrubMs < 0 ? 0 : this.scrubMs,
                min: 0,
                max: this.durationMs(),
                step: 100
              })
                .layoutWeight(1).trackColor(this.t().line).selectedColor(this.t().brand).blockColor(this.t().brand)
                .onChange((val: number, mode: SliderChangeMode) => {
                  if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving || mode === SliderChangeMode.Click) {
                    this.stopReplay();
                    this.syncReadout(Math.round(val));
                  } else if (mode === SliderChangeMode.End && !this.playing) {
                    this.syncReadout(Math.round(val));
                  }
                })
              Button(`${this.playSpeed}x`)
                .type(ButtonType.Normal)
                .height(28).fontSize(11).fontColor(this.t().ink)
                .backgroundColor(this.t().card).border({ width: 1, color: this.t().line, radius: 8 }).borderRadius(8).padding({ left: 10, right: 10 })
                .onClick(() => this.toggleSpeed())
            }
            .width('100%').margin({ top: 10 })
          }

          Column() {
            this.legendPills()
          }
          .width('100%')
          .margin({ top: 10 })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 24 })
        .onAreaChange((_old: Area, cur: Area) => {
          const nw: number = Math.max(300, Math.floor(Number(cur.width) - 28));
          if (Math.abs(nw - this.fullChartWidth) >= 4) {
            this.fullChartWidth = nw;
          }
        })
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().bg)
  }

  build() {
    Column() {
      // 1. 顶部阶段摘要条（预浸 Xs | 萃取 Ys）
      Row() {
        Row({ space: 6 }) {
          if (this.preinfSecVal() > 0) {
            Text(`预浸 ${this.preinfSecVal().toFixed(0)}s`)
              .fontSize(11.5).fontWeight(FontWeight.Bold).fontColor(this.t().ok)
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .backgroundColor(this.t().okbg).border({ width: 1, color: this.t().okline }).borderRadius(12)
            Text(`萃取 ${Math.max(0, this.profile.duration - this.preinfSecVal()).toFixed(0)}s`)
              .fontSize(11.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .backgroundColor(this.t().field).border({ width: 1, color: this.t().line }).borderRadius(12)
          } else {
            Text(`总萃取 ${this.profile.duration}s`)
              .fontSize(11.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .backgroundColor(this.t().field).border({ width: 1, color: this.t().line }).borderRadius(12)
          }
        }
        Blank()
        if (this.curStageText !== '') {
          Text(this.curStageText)
            .fontSize(11).fontWeight(FontWeight.Medium).fontColor(this.t().coffee)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor('#EBF5FA').borderRadius(12)
        }
        Button('⤢ 全屏')
          .height(26)
          .fontSize(10.5).fontColor(this.t().brand)
          .backgroundColor(this.t().soft)
          .border({ width: 1, color: this.t().line })
          .borderRadius(13)
          .padding({ left: 9, right: 9 })
          .margin({ left: 6 })
          .onClick(() => { this.fullScreen = true; })
      }
      .width('100%')

      // 2. 浅色精密曲线舞台（紧凑温度轴、目标虚线、香槟金面积、阶段胶囊、交互游标）
      Column() {
        this.chartStage(this.chartWidth, 174, false)
      }
      .margin({ top: 9 })

      // 时间底轴刻度
      Row() {
        Text('0s').fontSize(10).fontColor(this.t().faint)
        Blank()
        Text(`${(this.durationMs() / 2000).toFixed(0)}s`).fontSize(10).fontColor(this.t().faint)
        Blank()
        Text(`${(this.durationMs() / 1000).toFixed(0)}s`).fontSize(10).fontColor(this.t().faint)
      }
      .width(this.chartWidth)
      .margin({ top: 4 })

      // 3. 4 格细线分隔读数条（参考 Oliware 原型）
      Row() {
        Column() {
          Row().width(16).height(2.5).borderRadius(2).backgroundColor('#B6873C').margin({ bottom: 4 })
          Text(this.curPressureText).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink).maxLines(1)
          Text('压力 bar').fontSize(10).fontColor(this.t().muted).margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 8, bottom: 8 })
        Row().width(1).height(30).backgroundColor(this.t().line)

        Column() {
          Row().width(16).height(2.5).borderRadius(2).backgroundColor('#2684AB').margin({ bottom: 4 })
          Text(this.curFlowText).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#2684AB').maxLines(1)
          Text('流速 ml/s').fontSize(10).fontColor(this.t().muted).margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 8, bottom: 8 })
        Row().width(1).height(30).backgroundColor(this.t().line)

        Column() {
          Row().width(16).height(2.5).borderRadius(2).backgroundColor('#2D7F62').margin({ bottom: 4 })
          Text(this.curWeightText).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink).maxLines(1)
          Text('液重 g').fontSize(10).fontColor(this.t().muted).margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 8, bottom: 8 })
        Row().width(1).height(30).backgroundColor(this.t().line)

        Column() {
          Row().width(16).height(2.5).borderRadius(2).backgroundColor('#D4882A').margin({ bottom: 4 })
          Text(this.curTempText).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink).maxLines(1)
          Text('冲煮头 °C').fontSize(10).fontColor(this.t().muted).margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 8, bottom: 8 })
      }
      .width('100%')
      .backgroundColor(this.t().field)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)
      .margin({ top: 8 })

      // 3.5 咖啡师进阶指标条（首滴时间 / 平滑液流 g/s / 粉饼阻力 / 疑似通道提示 / 双杯叠图差值）
      if (this.curAdvText !== '' || (this.showCompare && this.compareProfile !== null)) {
        Column({ space: 3 }) {
          if (this.curAdvText !== '') {
            Text(this.curAdvText)
              .fontSize(11)
              .fontColor(this.curAdvText.indexOf('通道') >= 0 ? this.t().warn : this.t().coffee)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.showCompare && this.compareProfile !== null) {
            Text(this.compareDeltaSummary())
              .fontSize(10.5)
              .fontColor('#7C5CBF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .backgroundColor(this.t().soft)
        .border({ width: 1, color: this.t().line })
        .borderRadius(10)
        .margin({ top: 6 })
      }

      // 4. 交互式回放控制条（播放/暂停 + 进度滑块 + 倍速 + 复位）
      if (this.profile.samples.length >= 2) {
        Row({ space: 8 }) {
          Row() {
            SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(14)
              .fontColor([this.t().onBrand])
          }
          .width(32).height(28)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .backgroundColor(this.t().brand)
          .borderRadius(8)
          .onClick(() => this.toggleReplay())

          Slider({
            value: this.scrubMs < 0 ? 0 : this.scrubMs,
            min: 0,
            max: this.durationMs(),
            step: 100
          })
            .layoutWeight(1)
            .trackColor(this.t().line)
            .selectedColor(this.t().brand)
            .blockColor(this.t().brand)
            .onChange((val: number, mode: SliderChangeMode) => {
              if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving || mode === SliderChangeMode.Click) {
                this.stopReplay();
                this.syncReadout(Math.round(val));
              } else if (mode === SliderChangeMode.End && !this.playing) {
                this.syncReadout(Math.round(val));
              }
            })

          Button(`${this.playSpeed}x`)
            .height(26)
            .fontSize(11).fontColor(this.t().ink)
            .backgroundColor(this.t().field)
            .border({ width: 1, color: this.t().line, radius: 8 })
            .borderRadius(8)
            .padding({ left: 9, right: 9 })
            .onClick(() => this.toggleSpeed())

          if (this.scrubMs >= 0) {
            Button('↺')
              .width(26).height(26)
              .fontSize(12).fontColor(this.t().muted)
              .backgroundColor(this.t().field)
              .border({ width: 1, color: this.t().line })
              .borderRadius(13)
              .padding(0)
              .onClick(() => this.resetReplay())
          }
        }
        .width('100%')
        .margin({ top: 9 })
      }

      // 5. 可点击切换显隐的曲线图例胶囊
      Column() {
        this.legendPills()
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(16)
    .margin({ top: 8 })
    .bindContentCover($$this.fullScreen, this.fullScreenAnalysis(), {
      modalTransition: ModalTransition.DEFAULT
    })
  }
}

@Component
export struct AgeProgressBar {
  @Prop roast: string = '中烘';
  @Prop roastDate: string = '';
  @Prop customMin: number = -1;
  @Prop customMax: number = -1;
  @Prop customTip: string = '';
  @Prop themeName: string = 'obsidian';
  @Prop actionLabel: string = '';
  onActionClick: () => void = () => {};

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private win(): RestWindow {
    if (this.customMin >= 0 && this.customMax >= this.customMin) {
      return { min: this.customMin, max: this.customMax, tip: this.customTip };
    }
    return restWindow(this.roast);
  }

  private ageAxis(): number {
    const w: RestWindow = this.win();
    return Math.max(w.max + 7, daysSince(this.roastDate) + 3, 28);
  }

  private ageCur(): number {
    const d: number = daysSince(this.roastDate);
    const axis: number = this.ageAxis();
    return Math.max(4, Math.min(100, Math.min(d, axis) / axis * 100));
  }

  private ageColor(): string {
    const d: number = daysSince(this.roastDate);
    const w: RestWindow = this.win();
    if (d < w.min) {
      return this.t().coffee;
    }
    if (d > w.max) {
      return this.t().warn;
    }
    return this.t().ok;
  }

  private ageTipShort(): string {
    const d: number = daysSince(this.roastDate);
    const w: RestWindow = this.win();
    const label: string = d < w.min ? '养豆中' : (d > w.max ? '偏老' : '适饮期');
    return `第 ${d} 天 · ${label}（${w.min}–${w.max}天）`;
  }

  build() {
    Column() {
      // 实心彩色进度条（严格对齐原型）
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%').height(6)
          .backgroundColor(this.t().chip)
          .borderRadius(3)
        Row()
          .width(`${this.ageCur()}%`).height(6)
          .backgroundColor(this.ageColor())
          .borderRadius(3)
      }
      .width('100%')
      .height(6)

      Row({ space: 4 }) {
        Text(this.ageTipShort())
          .fontSize(11).fontWeight(FontWeight.Medium).fontColor(this.ageColor())
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.actionLabel !== '') {
          Text(this.actionLabel)
            .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().brand)
            .maxLines(1)
            .onClick(() => this.onActionClick())
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 7 })
    }
    .width('100%')
    .margin({ top: 10 })
  }
}

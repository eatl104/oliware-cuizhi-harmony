/**
 * 共享图表与进度条组件：流速柱状图、咖啡机屏幕压力/流量双曲线、养豆适饮期进度条。
 */
import { FlowSample, ScreenProfile, ScreenSample, Shot, Theme, themeOf } from '../model/Model';
import {
  analyzeScreenProfile, buildTargetPlan, CurveAnalytics, CurveDerivedPoint,
  daysSince, PhaseMarker, restWindow, TargetCurvePt, TargetPlan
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

  private playTimer: number = -1;
  private lastProfileKey: string = '';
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
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isObsidian(): boolean {
    return this.themeName === 'obsidian';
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

  private derivedChartPoints(width: number, height: number, kind: string): Array<Array<number>> {
    const points: Array<Array<number>> = [];
    const totalMs: number = this.durationMs();
    const fScale: number = this.fScaleMax();
    const padX: number = 6;
    const padTop: number = 22;
    const padBot: number = 10;
    const plotH: number = height - padTop - padBot;
    this.curveStats.points.forEach((p: CurveDerivedPoint) => {
      const val: number = kind === 'liquidFlow' ? p.liquidFlow : p.resistance;
      if (val < 0) {
        return;
      }
      const x: number = padX + Math.max(0, Math.min(1, p.ms / totalMs)) * (width - padX * 2);
      const norm: number = kind === 'liquidFlow' ? (val / fScale) : (val / 15.0);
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
      Row().width(w).height(0.8).backgroundColor('#203047').position({ x: 0, y: Math.round(22 + (h - 32) * 0.25) })
      Row().width(w).height(0.8).backgroundColor('#203047').position({ x: 0, y: Math.round(22 + (h - 32) * 0.5) })
      Row().width(w).height(0.8).backgroundColor('#203047').position({ x: 0, y: Math.round(22 + (h - 32) * 0.75) })

      // 预浸淡绿背景带
      if (this.preinfSecVal() > 0) {
        Row()
          .width(Math.max(8, Math.min(w, (this.preinfSecVal() * 1000 / this.durationMs()) * w)))
          .height(h)
          .backgroundColor('#183FD07A')
          .border({ width: { right: 1 }, color: '#453FD07A' })
          .borderRadius({ topLeft: 10, bottomLeft: 10 })
      }

      // Gaggimate 风格阶段竖线 + 顶部胶囊标签（预浸 / 主萃 / 首滴 / 峰值 / 通道 / 分段）
      ForEach(this.targetPlan.markers, (m: PhaseMarker) => {
        Row()
          .width(1).height(h - 18)
          .backgroundColor(m.color)
          .opacity(0.45)
          .position({ x: this.xOfMs(m.ms, w), y: 18 })
        Text(m.label)
          .fontSize(isFull ? 9.5 : 8.5)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F8FAFC')
          .backgroundColor('#1E293B')
          .border({ width: 0.8, color: m.color })
          .borderRadius(4)
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
          .position({ x: this.pillX(m.ms, w), y: 3 })
      }, (m: PhaseMarker) => `mk-${m.ms}-${m.label}-${w}`)

      // 左轴：紧凑温度刻度（若无温度则显示压力 bar）
      if (this.hasTemp() || this.targetPlan.targetTemp > 0) {
        Text(`${this.tempBounds()[1]}°`).fontSize(9).fontColor('#D99E34')
          .position({ x: 5, y: 20 })
        Text(`${Math.round((this.tempBounds()[0] + this.tempBounds()[1]) / 2)}°`).fontSize(9).fontColor('#D99E34')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.5) - 6 })
        Text(`${this.tempBounds()[0]}°`).fontSize(9).fontColor('#D99E34')
          .position({ x: 5, y: h - 18 })
      } else {
        Text(`${Math.round(this.pScaleMax() * 0.75)}b`).fontSize(9).fontColor('#A86B66')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.25) - 6 })
        Text(`${Math.round(this.pScaleMax() * 0.5)}b`).fontSize(9).fontColor('#A86B66')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.5) - 6 })
        Text(`${Math.round(this.pScaleMax() * 0.25)}b`).fontSize(9).fontColor('#A86B66')
          .position({ x: 5, y: Math.round(22 + (h - 32) * 0.75) - 6 })
      }

      // 右轴：压力 bar（+ 全屏或有液重时同时标液重 g）
      Text(`${this.pScaleMax()}b`).fontSize(9).fontColor('#9C6560')
        .position({ x: w - (isFull && this.hasWeight() ? 54 : 26), y: 20 })
      Text(`${Math.round(this.pScaleMax() * 0.5)}b`).fontSize(9).fontColor('#9C6560')
        .position({ x: w - (isFull && this.hasWeight() ? 54 : 26), y: Math.round(22 + (h - 32) * 0.5) - 6 })
      if (isFull && this.hasWeight()) {
        Text(`${this.wScaleMax()}g`).fontSize(9).fontColor('#4ADE80').position({ x: w - 26, y: 20 })
        Text(`${Math.round(this.wScaleMax() * 0.5)}g`).fontSize(9).fontColor('#4ADE80')
          .position({ x: w - 26, y: Math.round(22 + (h - 32) * 0.5) - 6 })
      }

      // 目标温度水平虚线（仿 Gaggimate）
      if (this.showTargets && this.showTemp && this.targetPlan.targetTemp > 0) {
        Polyline({ width: w, height: h })
          .points([[6, this.targetTempY(h)], [w - 6, this.targetTempY(h)]])
          .stroke('#99F5B942').strokeWidth(1.2).strokeDashArray([4, 3]).fillOpacity(0)
      }

      // 实际压力下方柔和填充阴影（仿 Gaggimate 面积层次）
      if (this.profile.hasPressure && this.showPressure && this.profile.samples.length >= 2) {
        Polygon({ width: w, height: h })
          .points(this.pressureAreaPoints(w, h))
          .fill('#1CFF6B5B')
      }

      // 目标压力虚线（来自 .bin pdl_cdbar 或 App 分段/恒压设定）
      if (this.showTargets && this.showPressure && this.targetPlan.pressurePoints.length >= 2) {
        Polyline({ width: w, height: h })
          .points(this.targetPressurePoints(w, h))
          .stroke('#B8FFA49A').strokeWidth(1.5).strokeDashArray([5, 3]).fillOpacity(0)
      }

      // 对比杯半透明虚线层（压力 + 泵流速）
      if (this.showCompare && this.compareProfile !== null && this.compareProfile.samples.length >= 2) {
        if (this.showPressure) {
          Polyline({ width: w, height: h })
            .points(this.compareChartPoints(w, h, 'pressure'))
            .stroke('#77FF6B5B').strokeWidth(1.5).strokeDashArray([5, 4]).fillOpacity(0)
        }
        if (this.showFlow) {
          Polyline({ width: w, height: h })
            .points(this.compareChartPoints(w, h, 'flow'))
            .stroke('#774DA6FF').strokeWidth(1.3).strokeDashArray([5, 4]).fillOpacity(0)
        }
      }

      // 主曲线层（压力带柔和发光外描边）
      if (this.profile.hasPressure && this.showPressure) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'pressure'))
          .stroke('#38FF6B5B').strokeWidth(4.5).fillOpacity(0)
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'pressure'))
          .stroke('#FF6B5B').strokeWidth(2.1).fillOpacity(0)
      }
      if (this.profile.hasFlow && this.showFlow) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'flow'))
          .stroke('#4DA6FF').strokeWidth(1.9).fillOpacity(0)
      }
      if (this.hasWeight() && this.showWeight) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'weight'))
          .stroke('#3FD07A').strokeWidth(1.8).fillOpacity(0)
      }
      if (this.hasTemp() && this.showTemp) {
        Polyline({ width: w, height: h })
          .points(this.chartPoints(w, h, 'temp'))
          .stroke('#F5B942').strokeWidth(1.5).fillOpacity(0)
      }
      if (this.curveStats.hasLiquidFlow && this.showLiquidFlow) {
        Polyline({ width: w, height: h })
          .points(this.derivedChartPoints(w, h, 'liquidFlow'))
          .stroke('#22D3EE').strokeWidth(1.7).strokeDashArray([4, 3]).fillOpacity(0)
      }
      if (this.curveStats.hasResistance && this.showResistance) {
        Polyline({ width: w, height: h })
          .points(this.derivedChartPoints(w, h, 'resistance'))
          .stroke('#E879F9').strokeWidth(1.6).fillOpacity(0)
        if (this.curveStats.channelingMs >= 0) {
          Row()
            .width(8).height(8).borderRadius(4)
            .backgroundColor('#FB923C')
            .border({ width: 1.5, color: '#FFFFFF' })
            .position({
              x: this.xOfMs(this.curveStats.channelingMs, w) - 4,
              y: h - 10 - Math.max(0, Math.min(1, this.curveStats.channelingR / 15.0)) * (h - 32) - 4
            })
        }
      }

      // 回放游标竖线 + 曲线交点高光圆点
      if (this.scrubMs >= 0) {
        Row()
          .width(1.2).height(h)
          .backgroundColor('#94A3B8')
          .opacity(0.75)
          .position({ x: this.cursorX(w), y: 0 })

        if (this.profile.hasPressure && this.showPressure) {
          Row()
            .width(7).height(7).borderRadius(4)
            .backgroundColor('#FF6B5B')
            .border({ width: 1.5, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3.5, y: this.cursorY(h, 'pressure') - 3.5 })
        }
        if (this.profile.hasFlow && this.showFlow) {
          Row()
            .width(6).height(6).borderRadius(3)
            .backgroundColor('#4DA6FF')
            .border({ width: 1.2, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3, y: this.cursorY(h, 'flow') - 3 })
        }
        if (this.hasWeight() && this.showWeight) {
          Row()
            .width(6).height(6).borderRadius(3)
            .backgroundColor('#3FD07A')
            .border({ width: 1.2, color: '#FFFFFF' })
            .position({ x: this.cursorX(w) - 3, y: this.cursorY(h, 'weight') - 3 })
        }
      }
    }
    .width(w)
    .height(h)
    .backgroundColor(this.isObsidian() ? '#0C0C0B' : '#0F1722')
    .border({ width: 1, color: this.isObsidian() ? '#272726' : '#223248' })
    .borderRadius(10)
  }

  @Builder
  legendPills() {
    Flex({ wrap: FlexWrap.Wrap }) {
      Row({ space: 4 }) {
        Row().width(7).height(7).borderRadius(4).backgroundColor(this.showPressure ? '#FF6B5B' : '#506074')
        Text('压力').fontSize(10.5).fontColor(this.showPressure ? '#DCE6F2' : '#64768C')
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .margin({ right: 6, bottom: 6 })
      .backgroundColor(this.showPressure ? '#1E2C40' : '#131C29')
      .border({ width: 1, color: this.showPressure ? '#314766' : '#1E2B3D' })
      .borderRadius(12)
      .onClick(() => { this.showPressure = !this.showPressure; })

      if (this.hasTargets()) {
        Row({ space: 4 }) {
          Row().width(9).height(2).backgroundColor(this.showTargets ? '#FFA49A' : '#506074')
          Text('目标线').fontSize(10.5).fontColor(this.showTargets ? '#FFE4E0' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showTargets ? '#2A212B' : '#131C29')
        .border({ width: 1, color: this.showTargets ? '#6B4249' : '#1E2B3D' })
        .borderRadius(12)
        .onClick(() => { this.showTargets = !this.showTargets; })
      }

      Row({ space: 4 }) {
        Row().width(7).height(7).borderRadius(4).backgroundColor(this.showFlow ? '#4DA6FF' : '#506074')
        Text('泵流').fontSize(10.5).fontColor(this.showFlow ? '#DCE6F2' : '#64768C')
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .margin({ right: 6, bottom: 6 })
      .backgroundColor(this.showFlow ? '#1E2C40' : '#131C29')
      .border({ width: 1, color: this.showFlow ? '#314766' : '#1E2B3D' })
      .borderRadius(12)
      .onClick(() => { this.showFlow = !this.showFlow; })

      if (this.hasWeight()) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showWeight ? '#3FD07A' : '#506074')
          Text('液重').fontSize(10.5).fontColor(this.showWeight ? '#DCE6F2' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showWeight ? '#1E2C40' : '#131C29')
        .border({ width: 1, color: this.showWeight ? '#314766' : '#1E2B3D' })
        .borderRadius(12)
        .onClick(() => { this.showWeight = !this.showWeight; })
      }

      if (this.curveStats.hasLiquidFlow) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showLiquidFlow ? '#22D3EE' : '#506074')
          Text('液流 g/s').fontSize(10.5).fontColor(this.showLiquidFlow ? '#DCE6F2' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showLiquidFlow ? '#1E2C40' : '#131C29')
        .border({ width: 1, color: this.showLiquidFlow ? '#314766' : '#1E2B3D' })
        .borderRadius(12)
        .onClick(() => { this.showLiquidFlow = !this.showLiquidFlow; })
      }

      if (this.curveStats.hasResistance) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showResistance ? '#E879F9' : '#506074')
          Text('阻力 P/F²').fontSize(10.5).fontColor(this.showResistance ? '#DCE6F2' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showResistance ? '#1E2C40' : '#131C29')
        .border({ width: 1, color: this.showResistance ? '#314766' : '#1E2B3D' })
        .borderRadius(12)
        .onClick(() => { this.showResistance = !this.showResistance; })
      }

      if (this.hasTemp()) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showTemp ? '#F5B942' : '#506074')
          Text('温度').fontSize(10.5).fontColor(this.showTemp ? '#DCE6F2' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showTemp ? '#1E2C40' : '#131C29')
        .border({ width: 1, color: this.showTemp ? '#314766' : '#1E2B3D' })
        .borderRadius(12)
        .onClick(() => { this.showTemp = !this.showTemp; })
      }

      if (this.compareProfile !== null && this.compareProfile.samples.length >= 2) {
        Row({ space: 4 }) {
          Row().width(7).height(7).borderRadius(4).backgroundColor(this.showCompare ? '#A78BFA' : '#506074')
          Text(`叠图·${this.compareLabel || '上一杯'}`).fontSize(10.5).fontColor(this.showCompare ? '#EDE9FE' : '#64768C')
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .margin({ right: 6, bottom: 6 })
        .backgroundColor(this.showCompare ? '#2B2246' : '#131C29')
        .border({ width: 1, color: this.showCompare ? '#6D52B3' : '#1E2B3D' })
        .borderRadius(12)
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
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#F8FAFC')
          Text(`${this.profile.duration}s · 峰压 ${this.profile.pressureMax.toFixed(1)} bar${this.hasWeight() ? ` · 液重 ${this.weightPeak().toFixed(1)} g` : ''}${this.targetPlan.targetTemp > 0 ? ` · 目标 ${this.targetPlan.targetTemp}°C` : ''}`)
            .fontSize(11.5).fontColor('#94A3B8')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button('关闭')
          .height(32).fontSize(12).fontColor('#E2E8F0')
          .backgroundColor('#1E293B').border({ width: 1, color: '#334155' }).borderRadius(16)
          .padding({ left: 14, right: 14 })
          .onClick(() => { this.fullScreen = false; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      Scroll() {
        Column() {
          this.chartStage(this.fullChartWidth, 260, true)

          Row() {
            Text('0s').fontSize(10.5).fontColor('#6F8299')
            Blank()
            Text(`${(this.durationMs() / 4000).toFixed(1)}s`).fontSize(10.5).fontColor('#6F8299')
            Blank()
            Text(`${(this.durationMs() / 2000).toFixed(1)}s`).fontSize(10.5).fontColor('#6F8299')
            Blank()
            Text(`${(this.durationMs() * 3 / 4000).toFixed(1)}s`).fontSize(10.5).fontColor('#6F8299')
            Blank()
            Text(`${(this.durationMs() / 1000).toFixed(1)}s`).fontSize(10.5).fontColor('#6F8299')
          }
          .width(this.fullChartWidth)
          .margin({ top: 5 })

          Row({ space: 6 }) {
            Column() {
              Text(this.curPressureText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#FF6B5B')
              Text('压力 bar').fontSize(10).fontColor('#8A9BB0')
            }.layoutWeight(1).padding(8).backgroundColor('#182334').borderRadius(9)
            Column() {
              Text(this.curFlowText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#4DA6FF')
              Text('泵流 ml/s').fontSize(10).fontColor('#8A9BB0')
            }.layoutWeight(1).padding(8).backgroundColor('#182334').borderRadius(9)
            Column() {
              Text(this.curWeightText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#3FD07A')
              Text('液重 g').fontSize(10).fontColor('#8A9BB0')
            }.layoutWeight(1).padding(8).backgroundColor('#182334').borderRadius(9)
            Column() {
              Text(this.curTempText).fontSize(18).fontWeight(FontWeight.Bold).fontColor('#F5B942')
              Text('温度 °C').fontSize(10).fontColor('#8A9BB0')
            }.layoutWeight(1).padding(8).backgroundColor('#182334').borderRadius(9)
          }
          .width('100%')
          .margin({ top: 10 })

          if (this.curAdvText !== '' || this.curStageText !== '') {
            Text(`${this.curStageText !== '' ? `${this.curStageText} · ` : ''}${this.curAdvText}`)
              .fontSize(11.5).fontColor('#93C5FD')
              .width('100%').padding(9).backgroundColor('#152233').borderRadius(8).margin({ top: 8 })
          }

          if (this.profile.samples.length >= 2) {
            Row({ space: 8 }) {
              Button(this.playing ? '⏸' : '▶')
                .width(36).height(32).fontSize(14).fontColor('#FFFFFF')
                .backgroundColor('#2B7DE9').borderRadius(16).padding(0)
                .onClick(() => this.toggleReplay())
              Slider({
                value: this.scrubMs < 0 ? 0 : this.scrubMs,
                min: 0,
                max: this.durationMs(),
                step: 100
              })
                .layoutWeight(1).trackColor('#23344C').selectedColor('#4DA6FF').blockColor('#F3F7FC')
                .onChange((val: number, mode: SliderChangeMode) => {
                  if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving || mode === SliderChangeMode.Click) {
                    this.stopReplay();
                    this.syncReadout(Math.round(val));
                  } else if (mode === SliderChangeMode.End && !this.playing) {
                    this.syncReadout(Math.round(val));
                  }
                })
              Button(`${this.playSpeed}x`)
                .height(28).fontSize(11).fontColor('#CBD5E1')
                .backgroundColor('#1E2C40').borderRadius(14).padding({ left: 10, right: 10 })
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
        .padding({ left: 14, right: 14, bottom: 24 })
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
    .backgroundColor('#0B121C')
  }

  build() {
    Column() {
      // 1. 顶部阶段摘要条（仿咖啡机完成页：预浸 Xs | 萃取 Ys）
      Row() {
        Row({ space: 6 }) {
          if (this.preinfSecVal() > 0) {
            Text(`预浸 ${this.preinfSecVal().toFixed(0)}s`)
              .fontSize(12).fontWeight(FontWeight.Bold).fontColor('#4ADE80')
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .backgroundColor('#1A3528').borderRadius(10)
            Text(`萃取 ${Math.max(0, this.profile.duration - this.preinfSecVal()).toFixed(0)}s`)
              .fontSize(12).fontWeight(FontWeight.Bold).fontColor('#E6EEF8')
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .backgroundColor('#1E2C40').borderRadius(10)
          } else {
            Text(`总萃取 ${this.profile.duration}s`)
              .fontSize(12).fontWeight(FontWeight.Bold).fontColor('#E6EEF8')
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .backgroundColor('#1E2C40').borderRadius(10)
          }
        }
        Blank()
        if (this.curStageText !== '') {
          Text(this.curStageText)
            .fontSize(11).fontWeight(FontWeight.Medium).fontColor('#7DD3FC')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor('#162B3D').borderRadius(10)
        }
        Button('⤢ 全屏')
          .height(24)
          .fontSize(10.5).fontColor('#CBD5E1')
          .backgroundColor('#1E2C40')
          .border({ width: 1, color: '#334B69' })
          .borderRadius(12)
          .padding({ left: 8, right: 8 })
          .margin({ left: 6 })
          .onClick(() => { this.fullScreen = true; })
      }
      .width('100%')

      // 2. 深色精密仪表曲线舞台（紧凑温度轴、目标虚线、压力填充、阶段胶囊、交互游标）
      Column() {
        this.chartStage(this.chartWidth, 174, false)
      }
      .margin({ top: 9 })

      // 时间底轴刻度
      Row() {
        Text('0s').fontSize(10).fontColor('#6F8299')
        Blank()
        Text(`${(this.durationMs() / 2000).toFixed(0)}s`).fontSize(10).fontColor('#6F8299')
        Blank()
        Text(`${(this.durationMs() / 1000).toFixed(0)}s`).fontSize(10).fontColor('#6F8299')
      }
      .width(this.chartWidth)
      .margin({ top: 4 })

      // 3. 4 格精密数据读数卡（直接绑定 @State，回放/拖动滑块时逐帧实时刷新）
      Row({ space: 6 }) {
        Column() {
          Row().width(18).height(2.5).borderRadius(2).backgroundColor('#FF6B5B').margin({ bottom: 4 })
          Text(this.curPressureText).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#F3F7FC').maxLines(1)
          Text('压力 bar').fontSize(10).fontColor('#8A9BB0').margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 7, bottom: 7, left: 4, right: 4 })
        .backgroundColor('#182334').border({ width: 1, color: '#24344B' }).borderRadius(9)

        Column() {
          Row().width(18).height(2.5).borderRadius(2).backgroundColor('#4DA6FF').margin({ bottom: 4 })
          Text(this.curFlowText).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#F3F7FC').maxLines(1)
          Text('流速 ml/s').fontSize(10).fontColor('#8A9BB0').margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 7, bottom: 7, left: 4, right: 4 })
        .backgroundColor('#182334').border({ width: 1, color: '#24344B' }).borderRadius(9)

        Column() {
          Row().width(18).height(2.5).borderRadius(2).backgroundColor('#3FD07A').margin({ bottom: 4 })
          Text(this.curWeightText).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#F3F7FC').maxLines(1)
          Text('液重 g').fontSize(10).fontColor('#8A9BB0').margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 7, bottom: 7, left: 4, right: 4 })
        .backgroundColor('#182334').border({ width: 1, color: '#24344B' }).borderRadius(9)

        Column() {
          Row().width(18).height(2.5).borderRadius(2).backgroundColor('#F5B942').margin({ bottom: 4 })
          Text(this.curTempText).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#F3F7FC').maxLines(1)
          Text('冲煮头 °C').fontSize(10).fontColor('#8A9BB0').margin({ top: 1 })
        }
        .layoutWeight(1).padding({ top: 7, bottom: 7, left: 4, right: 4 })
        .backgroundColor('#182334').border({ width: 1, color: '#24344B' }).borderRadius(9)
      }
      .width('100%')
      .margin({ top: 8 })

      // 3.5 咖啡师进阶指标条（首滴时间 / 平滑液流 g/s / 粉饼阻力 / 疑似通道提示 / 双杯叠图差值）
      if (this.curAdvText !== '' || (this.showCompare && this.compareProfile !== null)) {
        Column({ space: 3 }) {
          if (this.curAdvText !== '') {
            Text(this.curAdvText)
              .fontSize(11)
              .fontColor(this.curAdvText.indexOf('通道') >= 0 ? '#FDBA74' : '#93C5FD')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.showCompare && this.compareProfile !== null) {
            Text(this.compareDeltaSummary())
              .fontSize(10.5)
              .fontColor('#C4B5FD')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .backgroundColor('#152233')
        .border({ width: 1, color: '#22354D' })
        .borderRadius(8)
        .margin({ top: 6 })
      }

      // 4. 交互式回放控制条（播放/暂停 + 进度滑块 + 倍速 + 复位）
      if (this.profile.samples.length >= 2) {
        Row({ space: 8 }) {
          Button(this.playing ? '⏸' : '▶')
            .width(34).height(30)
            .fontSize(13).fontWeight(FontWeight.Bold)
            .fontColor(this.isObsidian() ? '#171309' : '#FFFFFF')
            .backgroundColor(this.isObsidian() ? '#DBBB7D' : '#2B7DE9')
            .borderRadius(15)
            .padding(0)
            .onClick(() => this.toggleReplay())

          Slider({
            value: this.scrubMs < 0 ? 0 : this.scrubMs,
            min: 0,
            max: this.durationMs(),
            step: 100
          })
            .layoutWeight(1)
            .trackColor('#23344C')
            .selectedColor('#4DA6FF')
            .blockColor('#F3F7FC')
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
            .fontSize(11).fontColor('#CBD5E1')
            .backgroundColor('#1E2C40')
            .border({ width: 1, color: '#2F435E' })
            .borderRadius(13)
            .padding({ left: 8, right: 8 })
            .onClick(() => this.toggleSpeed())

          if (this.scrubMs >= 0) {
            Button('↺')
              .width(26).height(26)
              .fontSize(12).fontColor('#94A3B8')
              .backgroundColor('#1E2C40')
              .border({ width: 1, color: '#2F435E' })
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
    .padding(13)
    .backgroundColor(this.isObsidian() ? '#141413' : '#131D2B')
    .border({ width: 1, color: this.isObsidian() ? '#272726' : '#24344B' })
    .borderRadius(13)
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
  @Prop themeName: string = 'obsidian';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private ageAxis(): number {
    const w = restWindow(this.roast);
    return Math.max(w.max + 7, daysSince(this.roastDate) + 3, 28);
  }

  private ageWinLeft(): number {
    const w = restWindow(this.roast);
    return w.min / this.ageAxis() * 100;
  }

  private ageWinWidth(): number {
    const w = restWindow(this.roast);
    return (w.max - w.min) / this.ageAxis() * 100;
  }

  /** 修复原版误读 currentBean 烘焙度的 Bug，统一使用当前传入的 this.roast 计算比例。 */
  private ageCur(): number {
    const d: number = daysSince(this.roastDate);
    const axis: number = this.ageAxis();
    return Math.min(d, axis) / axis * 100;
  }

  private ageColor(): string {
    const d: number = daysSince(this.roastDate);
    const w = restWindow(this.roast);
    if (d < w.min) {
      return this.t().warn;
    }
    if (d > w.max) {
      return this.t().danger;
    }
    return this.t().ok;
  }

  private ageTipShort(): string {
    const d: number = daysSince(this.roastDate);
    const w = restWindow(this.roast);
    const label: string = d < w.min ? '养豆中' : (d > w.max ? '偏老' : '适饮期');
    return `第 ${d} 天 · ${label}（适饮 ${w.min}–${w.max} 天）`;
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        Row().width('100%').height(9).backgroundColor(this.t().chip).borderRadius(5).margin({ top: 3 })
        Row() {
          Blank().width(`${this.ageWinLeft()}%`)
          Row()
            .width(`${this.ageWinWidth()}%`)
            .height(9)
            .backgroundColor(this.t().okbg)
            .borderRadius(5)
            .margin({ top: 3 })
          Blank()
        }
        .width('100%')
        Row() {
          Blank().width(`${this.ageCur()}%`)
          Row().width(4).height(15).backgroundColor(this.ageColor()).borderRadius(2)
          Blank()
        }
        .width('100%')
      }
      .width('100%')
      .height(15)

      Row() {
        Text('烘焙日').tinyText(this.t().faint)
        Blank()
        Text(this.ageTipShort())
          .fontSize(11.5)
          .fontColor(this.ageColor())
        Blank()
        Text(`${this.ageAxis()} 天`).tinyText(this.t().faint)
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .margin({ top: 8 })
  }
}

/**
 * 蓝牙咖啡秤的称豆与萃取状态机（纯逻辑，零 UI / BLE 依赖，便于独立测试与组件隔离）。
 */
import { AutoEvent, ScaleReading } from './Bookoo';
import { FlowSample } from './Model';

export interface BrewFinishResult {
  auto: boolean;
  reason: string;
  weightG: number;
  elapsedMs: number;
  yieldText: string;
  timeText: string;
  tip: string;
  samples: FlowSample[];
}

export interface BrewSessionEvent {
  /** 'none' | 'dose' | 'brew-finished' */
  kind: string;
  doseText: string;
  finish: BrewFinishResult | null;
}

function noneEvent(): BrewSessionEvent {
  return { kind: 'none', doseText: '', finish: null };
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function formatScaleClock(ms: number): string {
  if (ms <= 0) {
    return '00:00.0';
  }
  const t: number = Math.floor(ms / 100);
  return `${pad2(Math.floor(t / 600))}:${pad2(Math.floor((t % 600) / 10))}.${t % 10}`;
}

export class BrewSession {
  scaleWeight: number = 0;
  scaleFlow: number = 0;
  scaleBatt: number = -1;
  scaleMs: number = 0;
  doseArmed: boolean = false;
  brewArmed: boolean = false;
  flowHist: number[] = [];
  pendingFlow: FlowSample[] = [];
  flowPending: boolean = false;

  private doseStableAt: number = 0;
  private endFlowAt: number = 0;
  private brewWallStart: number = 0;
  private brewTargetMs: number = 0;
  private firstFlowAt: number = 0;
  private lastFlowAt: number = 0;
  private lastGoodWeight: number = 0;
  private lastGoodTimerMs: number = 0;
  private lastReadingAt: number = 0;
  private chartAt: number = 0;
  private timerSeenMs: number = 0;
  private timerChangedAt: number = 0;

  armDose(): void {
    this.doseArmed = true;
    this.doseStableAt = 0;
  }

  cancelDose(): void {
    this.doseArmed = false;
    this.doseStableAt = 0;
  }

  clearPendingSamples(): void {
    this.pendingFlow = [];
    this.flowPending = false;
  }

  beginBrew(targetSecText: string, now: number = Date.now()): void {
    this.doseArmed = false;
    this.doseStableAt = 0;
    this.endFlowAt = 0;
    this.flowHist = [];
    this.pendingFlow = [];
    this.flowPending = true;
    this.scaleWeight = 0;
    this.scaleFlow = 0;
    this.scaleMs = 0;
    this.lastGoodWeight = 0;
    this.lastGoodTimerMs = 0;
    this.timerSeenMs = 0;
    this.timerChangedAt = 0;
    this.brewWallStart = now;
    this.firstFlowAt = 0;
    this.lastFlowAt = 0;
    this.lastReadingAt = now;
    this.chartAt = 0;
    const targetSec: number = Number(targetSecText);
    this.brewTargetMs = isFinite(targetSec) && targetSec >= 5 && targetSec <= 300
      ? Math.round(targetSec * 1000) : 0;
    this.brewArmed = true;
  }

  resetRealtimeOnDisconnect(): void {
    this.scaleWeight = 0;
    this.scaleFlow = 0;
    this.scaleBatt = -1;
    this.scaleMs = 0;
    this.brewArmed = false;
    this.doseArmed = false;
    this.doseStableAt = 0;
    this.endFlowAt = 0;
    this.brewWallStart = 0;
    this.brewTargetMs = 0;
    this.firstFlowAt = 0;
    this.lastFlowAt = 0;
    this.lastReadingAt = 0;
    this.chartAt = 0;
    this.timerSeenMs = 0;
    this.timerChangedAt = 0;
  }

  onReading(r: ScaleReading, now: number = Date.now()): BrewSessionEvent {
    const prevTimerMs: number = this.timerSeenMs;
    this.lastReadingAt = now;
    this.scaleWeight = r.weight;
    this.scaleFlow = Math.abs(r.flow) < 0.05 ? 0 : r.flow;
    this.scaleBatt = r.battery;
    this.scaleMs = r.elapsedMs;

    if (this.brewArmed && r.elapsedMs > 0) {
      this.lastGoodTimerMs = Math.max(this.lastGoodTimerMs, r.elapsedMs);
    }
    if (this.brewArmed && r.weight > 0.3) {
      this.lastGoodWeight = Math.max(this.lastGoodWeight, r.weight);
    }
    if (r.elapsedMs !== this.timerSeenMs) {
      this.timerSeenMs = r.elapsedMs;
      this.timerChangedAt = now;
    }

    // 秤结束自动计时后会把计时和液重清回 0；用锁存值立即收尾。
    if (this.brewArmed && this.lastGoodWeight > 2 && prevTimerMs >= 2000 && r.elapsedMs === 0) {
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, this.lastGoodTimerMs, 'scale-reset', now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }

    if (this.brewArmed) {
      if (Math.abs(r.flow) >= 0.15) {
        if (this.firstFlowAt === 0) {
          this.firstFlowAt = now;
          this.chartAt = now;
          this.appendFlowSample(now);
        }
        this.lastFlowAt = now;
      }
      if (this.firstFlowAt > 0 && now - this.chartAt >= 500) {
        this.appendFlowSample(now);
      }
      if (r.weight > 3 && Math.abs(r.flow) < 0.15) {
        if (this.endFlowAt === 0) {
          this.endFlowAt = now;
        } else if (now - this.endFlowAt > 2500) {
          const fin: BrewFinishResult | null = this.stopBrew(true, r, 0, 'flow-zero', now);
          return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
        }
      } else {
        this.endFlowAt = 0;
      }
    } else if (this.doseArmed) {
      if (r.weight > 2 && Math.abs(r.flow) < 0.2) {
        if (this.doseStableAt === 0) {
          this.doseStableAt = now;
        } else if (now - this.doseStableAt > 5000) {
          const doseText: string = r.weight.toFixed(1);
          this.doseArmed = false;
          this.doseStableAt = 0;
          return { kind: 'dose', doseText: doseText, finish: null };
        }
      } else {
        this.doseStableAt = 0;
      }
    }
    return noneEvent();
  }

  onAutoEvent(e: AutoEvent, now: number = Date.now()): BrewSessionEvent {
    if (!this.brewArmed) {
      return noneEvent();
    }
    if (e.state === 'started') {
      this.brewWallStart = now;
      this.lastFlowAt = now;
      if (this.firstFlowAt === 0) {
        this.firstFlowAt = now;
      }
      return noneEvent();
    }
    if (e.state === 'stopped' || e.state === 'exit-ready' || e.state === 'exit-done') {
      if (e.weight > 0.3) {
        this.scaleWeight = e.weight;
        this.lastGoodWeight = Math.max(this.lastGoodWeight, e.weight);
      }
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, e.elapsedMs, `auto-${e.state}`, now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }
    return noneEvent();
  }

  onTick(now: number = Date.now()): BrewSessionEvent {
    if (!this.brewArmed) {
      return noneEvent();
    }
    if (this.brewTargetMs > 0 && this.firstFlowAt > 0 &&
      this.timerSeenMs < 2000 && now - this.firstFlowAt > this.brewTargetMs + 3000) {
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, this.lastGoodTimerMs, 'target-timeout', now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }
    if (this.timerSeenMs >= 2000 && this.scaleWeight > 2 &&
      this.timerChangedAt > 0 && now - this.timerChangedAt > 800) {
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, this.lastGoodTimerMs, 'timer-stall', now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }
    if (this.lastGoodWeight > 2 && this.lastGoodTimerMs >= 2000 && this.timerSeenMs === 0) {
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, this.lastGoodTimerMs, 'reset-missed', now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }
    if (this.lastReadingAt > 0 && this.scaleWeight > 3 && now - this.lastReadingAt > 4000) {
      const fin: BrewFinishResult | null = this.stopBrew(true, undefined, this.lastGoodTimerMs, 'stale-reading', now);
      return fin !== null ? { kind: 'brew-finished', doseText: '', finish: fin } : noneEvent();
    }
    return noneEvent();
  }

  stopBrew(
    auto: boolean,
    r: ScaleReading | undefined,
    autoMs: number,
    reason: string = 'manual',
    now: number = Date.now()
  ): BrewFinishResult | null {
    if (!this.brewArmed) {
      return null;
    }
    this.brewArmed = false;
    this.lastReadingAt = 0;
    this.endFlowAt = 0;
    this.timerSeenMs = 0;
    this.timerChangedAt = 0;

    let w: number = r !== undefined ? r.weight : this.scaleWeight;
    if (w <= 0.3 && this.lastGoodWeight > 0.3) {
      w = this.lastGoodWeight;
    }

    let ms: number = 0;
    let src: string = reason;
    if (autoMs > 500) {
      ms = autoMs;
      src = 'scale-auto';
    }
    if (ms <= 500 && this.firstFlowAt > 0 && this.lastFlowAt >= this.firstFlowAt) {
      ms = this.lastFlowAt - this.firstFlowAt;
      src = 'flow';
    }
    if (ms <= 500 && this.scaleMs > 500) {
      ms = this.scaleMs;
      src = 'scale-timer';
    }
    if (ms <= 500 && this.brewWallStart > 0) {
      ms = now - this.brewWallStart;
      src = 'wall';
    }

    const yieldText: string = w > 0.3 ? w.toFixed(1) : '';
    const timeText: string = ms > 500 ? (ms / 1000).toFixed(1) : '';

    this.brewWallStart = 0;
    this.brewTargetMs = 0;
    this.firstFlowAt = 0;
    this.lastFlowAt = 0;
    this.chartAt = 0;

    const tipBody: string = w > 0.3
      ? `${yieldText} g / ${timeText || '—'} s，已填入液重和时间`
      : '这一杯没接到液重';
    return {
      auto: auto,
      reason: src,
      weightG: w,
      elapsedMs: ms,
      yieldText: yieldText,
      timeText: timeText,
      tip: (auto ? '萃取结束：' : '已结束：') + tipBody,
      samples: this.pendingFlow.slice()
    };
  }

  private appendFlowSample(now: number): void {
    this.chartAt = now;
    const flow: number = Math.max(0, this.scaleFlow);
    const h: number[] = this.flowHist.slice();
    h.push(flow);
    while (h.length > 60) {
      h.shift();
    }
    this.flowHist = h;

    const samples: FlowSample[] = this.pendingFlow.slice();
    samples.push({ ms: Math.max(0, now - this.firstFlowAt), flow: flow });
    while (samples.length > 60) {
      samples.shift();
    }
    this.pendingFlow = samples;
  }

  brewTimeText(now: number = Date.now()): string {
    if (!this.brewArmed) {
      return '—';
    }
    if (this.firstFlowAt <= 0) {
      return '等待出液';
    }
    return formatScaleClock(Math.max(0, now - this.firstFlowAt));
  }

  fmtWeight(): string {
    if (Math.abs(this.scaleWeight) < 0.05) {
      return '0.0';
    }
    return this.scaleWeight.toFixed(1);
  }

  fmtFlow(): string {
    return this.scaleFlow.toFixed(2);
  }

  peakFlow(): number {
    let m: number = 0;
    for (let i = 0; i < this.flowHist.length; i++) {
      if (this.flowHist[i] > m) {
        m = this.flowHist[i];
      }
    }
    return m;
  }
}

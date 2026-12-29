/**
 * 独立的 BOOKOO 蓝牙秤卡片组件。
 * 将 20Hz 实时重量/流速通知与 100ms 计时刷新完全隔离在此子组件内部，
 * 萃取过程中不再触发外层几千行表单与其它 Tab 的脏检查重绘。
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BookooScale, SCALE_CONNECTING, SCALE_ERROR, SCALE_IDLE, SCALE_READY, SCALE_REQUESTING, SCALE_SCANNING, ScaleHooks
} from '../data/Scale';
import { AutoEvent, cmdTare, ScaleReading } from '../model/Bookoo';
import { BrewFinishResult, BrewSession, BrewSessionEvent } from '../model/BrewSession';
import { FlowSample, Theme, themeOf } from '../model/Model';

const TAG: string = 'CuizhiScaleUI';

@Extend(Column)
function scaleCardBox(bg: string, line: string) {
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
  .type(ButtonType.Normal)
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .border({ width: 1, color: line, radius: 10 })
  .borderRadius(10)
}

@Component
export struct ScaleCard {
  @Prop themeName: string = 'obsidian';
  @Prop targetTime: string = '28';
  onDoseMeasured: (doseText: string) => void = () => {};
  onBrewFinished: (yieldText: string, timeText: string, samples: FlowSample[], tip: string) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State scalePhase: string = SCALE_IDLE;
  @State scaleMsg: string = '';
  @State scaleName: string = '';
  @State scaleWeight: number = 0;
  @State scaleFlow: number = 0;
  @State scaleBatt: number = -1;
  @State doseArmed: boolean = false;
  @State brewArmed: boolean = false;
  @State flowHist: number[] = [];
  @State brewTick: number = 0;

  private session: BrewSession = new BrewSession();
  private bleScale: BookooScale | null = null;
  private autoConnectDone: boolean = false;
  private brewTimerId: number = -1;
  private connectTimerId: number = -1;
  private dbgAt: number = 0;

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const hooks: ScaleHooks = {
      onReading: (r: ScaleReading) => {
        this.handleReading(r);
      },
      onAuto: (e: AutoEvent) => {
        this.handleAuto(e);
      },
      onPowder: (g: number) => {
        hilog.info(0x0C0F, TAG, 'scale powder %{public}s g', `${g}`);
      },
      onPhase: (p: string, m: string) => {
        this.handlePhase(p, m);
      }
    };
    this.bleScale = new BookooScale(ctx, hooks);
    this.connectTimerId = setTimeout(() => {
      this.connectTimerId = -1;
      this.autoConnectScale();
    }, 300);
  }

  aboutToDisappear(): void {
    if (this.connectTimerId !== -1) {
      clearTimeout(this.connectTimerId);
      this.connectTimerId = -1;
    }
    this.finishActiveBrew('component-exit');
    this.stopBrewTick();
    const s: BookooScale | null = this.bleScale;
    this.bleScale = null;
    if (s !== null) {
      s.disconnect('component-exit');
    }
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private autoConnectScale(): void {
    if (this.autoConnectDone) {
      return;
    }
    this.autoConnectDone = true;
    const s: BookooScale | null = this.bleScale;
    if (s === null || s.isReady() || this.scalePhase !== SCALE_IDLE) {
      return;
    }
    s.connect();
  }

  private syncStateFromSession(): void {
    this.scaleWeight = this.session.scaleWeight;
    this.scaleFlow = this.session.scaleFlow;
    this.scaleBatt = this.session.scaleBatt;
    this.doseArmed = this.session.doseArmed;
    this.brewArmed = this.session.brewArmed;
    this.flowHist = this.session.flowHist;
  }

  private emitBrewFinish(fin: BrewFinishResult, notifyToast: boolean = true): void {
    this.stopBrewTick();
    this.syncStateFromSession();
    const s: BookooScale | null = this.bleScale;
    if (s !== null && s.isReady()) {
      s.endBrew();
    }
    this.onBrewFinished(fin.yieldText, fin.timeText, fin.samples, fin.tip);
    if (notifyToast) {
      this.onToast(fin.tip);
    }
  }

  private handleSessionEvent(ev: BrewSessionEvent): void {
    this.syncStateFromSession();
    if (ev.kind === 'dose') {
      this.onDoseMeasured(ev.doseText);
      this.onToast(`粉量已记 ${ev.doseText} g`);
    } else if (ev.kind === 'brew-finished' && ev.finish !== null) {
      this.emitBrewFinish(ev.finish, true);
    }
  }

  private handlePhase(phase: string, msg: string): void {
    this.scalePhase = phase;
    if (phase === SCALE_READY) {
      const s: BookooScale | null = this.bleScale;
      this.scaleName = s !== null ? s.name() : 'BOOKOO';
    }
    if (phase === SCALE_ERROR) {
      if (this.session.brewArmed) {
        const fin: BrewFinishResult | null =
          this.session.stopBrew(true, undefined, this.session.scaleMs, 'scale-error');
        if (fin !== null) {
          this.emitBrewFinish(fin, false);
        }
        msg = '秤断开了，已按最后读数结束这一杯';
      }
      this.stopBrewTick();
      this.session.resetRealtimeOnDisconnect();
      this.syncStateFromSession();
      if (msg !== '') {
        this.onToast(msg);
      }
    }
    this.scaleMsg = msg;
  }

  private handleReading(r: ScaleReading): void {
    const now: number = Date.now();
    if (this.session.brewArmed && now - this.dbgAt >= 1000) {
      this.dbgAt = now;
      hilog.info(0x0C0F, TAG, 'rd w=%{public}s f=%{public}s ms=%{public}d',
        r.weight.toFixed(1), r.flow.toFixed(2), r.elapsedMs);
    }
    const ev: BrewSessionEvent = this.session.onReading(r, now);
    this.handleSessionEvent(ev);
  }

  private handleAuto(e: AutoEvent): void {
    const ev: BrewSessionEvent = this.session.onAutoEvent(e, Date.now());
    this.handleSessionEvent(ev);
  }

  private startBrewTick(): void {
    this.stopBrewTick();
    this.brewTimerId = setInterval(() => {
      this.brewTick = this.brewTick + 1;
      const ev: BrewSessionEvent = this.session.onTick(Date.now());
      if (ev.kind !== 'none') {
        this.handleSessionEvent(ev);
      }
    }, 100);
  }

  private stopBrewTick(): void {
    if (this.brewTimerId !== -1) {
      clearInterval(this.brewTimerId);
      this.brewTimerId = -1;
    }
  }

  private finishActiveBrew(reason: string): void {
    if (!this.session.brewArmed) {
      return;
    }
    const fin: BrewFinishResult | null =
      this.session.stopBrew(true, undefined, this.session.scaleMs, reason, Date.now());
    if (fin !== null) {
      this.emitBrewFinish(fin, true);
    }
  }

  private scaleReady(): boolean {
    const s: BookooScale | null = this.bleScale;
    return s !== null && s.isReady();
  }

  private async toggleScale(): Promise<void> {
    const s: BookooScale | null = this.bleScale;
    if (s === null) {
      return;
    }
    const busy: boolean = this.scalePhase === SCALE_SCANNING || this.scalePhase === SCALE_CONNECTING ||
      this.scalePhase === SCALE_REQUESTING;
    if (s.isReady() || busy) {
      this.finishActiveBrew('user-disconnect');
      await s.disconnect('user');
      this.stopBrewTick();
      this.session.resetRealtimeOnDisconnect();
      this.syncStateFromSession();
      return;
    }
    await s.connect();
  }

  private async tareScale(): Promise<void> {
    const s: BookooScale | null = this.bleScale;
    if (s === null || !s.isReady()) {
      return;
    }
    this.session.cancelDose();
    this.syncStateFromSession();
    const ok: boolean = await s.write(cmdTare());
    this.onToast(ok ? '已归零' : '秤没有回应，重新连一下');
  }

  private async armDose(): Promise<void> {
    const s: BookooScale | null = this.bleScale;
    if (s === null || !s.isReady()) {
      return;
    }
    if (this.session.brewArmed) {
      this.onToast('正在萃取，先结束这一杯');
      return;
    }
    const ok: boolean = await s.write(cmdTare());
    if (!ok) {
      this.onToast('秤没有回应，重新连一下');
      return;
    }
    this.session.armDose();
    this.syncStateFromSession();
    this.onToast('已归零，倒好豆子后静置 5 秒，自动记粉量');
  }

  private async startBrew(): Promise<void> {
    const s: BookooScale | null = this.bleScale;
    if (s === null || !s.isReady()) {
      return;
    }
    const ok: boolean = await s.startBrew();
    if (!ok) {
      this.onToast('秤没有回应，重新连一下');
      return;
    }
    this.session.beginBrew(this.targetTime, Date.now());
    this.dbgAt = 0;
    this.syncStateFromSession();
    this.startBrewTick();
    this.onToast(s.isUltra() ? '开始萃取，秤会自动判断结束' : '开始萃取，流量落下去会自动结束');
  }

  private manualStopBrew(): void {
    const fin: BrewFinishResult | null = this.session.stopBrew(false, undefined, 0, 'manual', Date.now());
    if (fin !== null) {
      this.emitBrewFinish(fin, true);
    }
  }

  private brewTimeText(): string {
    if (this.brewTick < 0) {
      return '—';
    }
    return this.session.brewTimeText(Date.now());
  }

  private scaleTitle(): string {
    const n: string = this.scaleName.toUpperCase();
    if (n.includes('_SC_U') || n.includes('_SC U')) {
      return 'THEMIS Ultra 秤';
    }
    return 'BOOKOO 秤';
  }

  private scaleStatus(): string {
    if (this.scalePhase === SCALE_READY) {
      const b: string = this.scaleBatt >= 0 ? ` · ${this.scaleBatt}%` : '';
      return `已连接${b}`;
    }
    if (this.scalePhase === SCALE_REQUESTING) {
      return '申请蓝牙权限…';
    }
    if (this.scalePhase === SCALE_SCANNING) {
      return '找秤中…';
    }
    if (this.scalePhase === SCALE_CONNECTING) {
      return '连接中…';
    }
    return '未连接';
  }

  private scaleDotColor(): string {
    if (this.scalePhase === SCALE_READY) {
      return this.t().ok;
    }
    return this.scalePhase === SCALE_ERROR ? this.t().danger : this.t().warn;
  }

  private scaleBtnLabel(): string {
    if (this.scalePhase === SCALE_SCANNING || this.scalePhase === SCALE_CONNECTING ||
      this.scalePhase === SCALE_REQUESTING) {
      return '取消';
    }
    return this.scaleReady() ? '断开' : '连接';
  }

  private scaleTip(): string {
    if (!this.scaleReady()) {
      if (this.scalePhase === SCALE_ERROR && this.scaleMsg !== '') {
        return this.scaleMsg;
      }
      return '连上秤后：称豆自动填粉量，开始萃取自动填液重和时间。';
    }
    if (this.brewArmed) {
      return '萃取中 · 流量落下去 2.5 秒会自动结束并填入液重';
    }
    if (this.doseArmed) {
      return '已归零，倒好豆子后静置 5 秒，重量稳定自动填粉量';
    }
    return '称豆：先放空杯 → 点「称豆」自动归零 → 再倒豆子；萃取同理放杯后点「开始萃取」';
  }

  build() {
    Column() {
      Row() {
        Text(this.scaleTitle()).fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Row({ space: 4 }) {
          Row().width(6).height(6).borderRadius(3).backgroundColor(this.scaleDotColor())
          Text(this.scaleStatus()).fontSize(11.5).fontColor(this.t().muted)
        }
        .margin({ left: 8 })
        Blank()
        Button(this.scaleBtnLabel())
          .height(28)
          .fontSize(12)
          .fontColor(this.t().brand)
          .backgroundColor(this.t().soft)
          .borderRadius(7)
          .border({ width: 1, color: this.t().line })
          .padding({ left: 12, right: 12 })
          .onClick(() => this.toggleScale())
      }
      .width('100%')

      if (this.flowHist.length === 0) {
        Row() {
          Text(this.brewArmed ? '等第一滴…' : '萃取时这里显示流量曲线')
            .tinyText(this.t().faint)
        }
        .width('100%')
        .height(34)
        .padding({ left: 6 })
        .backgroundColor(this.t().field)
        .borderRadius(6)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })
      } else {
        Column() {
          Row() {
            Text(this.brewArmed ? '流速曲线 · 0.5 秒/格' : '上一杯流速曲线 · 0.5 秒/格')
              .tinyText(this.t().faint)
            Blank()
            Text(`峰值 ${this.session.peakFlow().toFixed(2)} g/s`).tinyText(this.t().faint)
          }
          .width('100%')
          .margin({ bottom: 3 })

          Row({ space: 1 }) {
            ForEach(this.flowHist, (v: number, i: number) => {
              Column()
                .layoutWeight(1)
                .height(Math.max(2, Math.min(26, 2 + v * 8)))
                .backgroundColor(this.t().brand)
                .opacity(0.35 + 0.65 * (i + 1) / this.flowHist.length)
                .borderRadius(1)
            }, (v: number, i: number) => `${i}:${v.toFixed(2)}`)
          }
          .width('100%')
          .height(30)
          .alignItems(VerticalAlign.Bottom)
        }
        .width('100%')
        .padding({ left: 6, right: 6, top: 4, bottom: 4 })
        .backgroundColor(this.t().field)
        .borderRadius(6)
        .margin({ top: 8 })
      }

      if (this.scalePhase === SCALE_READY && this.scaleReady()) {
        Row() {
          Column() {
            Text('实时重量').tinyText(this.t().muted)
            Row() {
              Text(this.MathWeightText(this.scaleWeight))
                .fontSize(32).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
              Text(' g').fontSize(12).fontColor(this.t().muted).margin({ bottom: 5, left: 2 })
            }
            .alignItems(VerticalAlign.Bottom)
          }
          .layoutWeight(1.15)
          .alignItems(HorizontalAlign.Start)

          Column() {
            Text('流量').tinyText(this.t().muted)
            Row() {
              Text(this.scaleFlow.toFixed(2))
                .fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              Text(' g/s').fontSize(11).fontColor(this.t().muted).margin({ bottom: 3, left: 2 })
            }
            .alignItems(VerticalAlign.Bottom)
            Text(`计时 ${this.brewTimeText()}`)
              .tinyText(this.t().faint)
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')
        .margin({ top: 8, bottom: 8 })

        Row({ space: 8 }) {
          Button('归零')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .enabled(!this.brewArmed)
            .opacity(this.brewArmed ? 0.45 : 1)
            .onClick(() => this.tareScale())
          Button(this.doseArmed ? '称豆中…' : '称豆')
            .softBtn(this.doseArmed ? this.t().okbg : this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .enabled(!this.brewArmed)
            .opacity(this.brewArmed ? 0.45 : 1)
            .onClick(() => this.armDose())
        }
        .width('100%')
        .margin({ top: 8 })

        Button(this.brewArmed ? '结束萃取' : '开始萃取')
          .type(ButtonType.Normal)
          .width('100%')
          .height(38)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.brewArmed ? '#FFFFFF' : this.t().onBrand)
          .backgroundColor(this.brewArmed ? this.t().danger : this.t().brand)
          .borderRadius(9)
          .margin({ top: 8 })
          .onClick(() => {
            if (this.brewArmed) {
              this.manualStopBrew();
            } else {
              this.startBrew();
            }
          })

        Text(this.scaleTip()).tinyText(this.scalePhase === SCALE_ERROR ? this.t().danger : this.t().faint)
          .margin({ top: 7 })
      } else {
        Text(this.scaleTip()).tinyText(this.scalePhase === SCALE_ERROR ? this.t().danger : this.t().muted)
          .margin({ top: 7 })
      }
    }
    .scaleCardBox(this.t().card, this.t().line)
  }

  private MathWeightText(w: number): string {
    return Math.abs(w) < 0.05 ? '0.0' : w.toFixed(1);
  }
}

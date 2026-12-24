/**
 * 咖啡机局域网实时遥测卡片（WebSocket 只读直连）：
 * 展示实时三路温度（冲煮头/锅炉/蒸汽）、压力 bar、流速 ml/s、当前方案名、故障/补水状态，
 * 支持萃取结束后保留液重（直至下次萃取开始或手动去皮），并在萃取结束时自动回填「记一杯」表单。
 */
import { vibrator } from '@kit.SensorServiceKit';
import { OliwareClient, OliwareFrame, triggerOliwareTare } from '../data/OliwareClient';
import { ScreenProfile, ScreenSample, Theme, themeOf } from '../model/Model';
import { dispProfileName, faultText } from '../model/Logic';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(34)
  .fontSize(12.5)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(8)
  .border({ width: 1, color: line })
}

@Component
export struct MachineLiveCard {
  @Prop themeName: string = 'obsidian';
  @Prop chartWidth: number = 280;
  @Prop @Watch('onHostChanged') machineHost: string = '';
  @Prop profileAliases: Record<string, string> = {};

  onDoseMeasured: (doseText: string) => void = () => {};
  onProfileCaptured: (profile: ScreenProfile, avgTemp: number, peakBar: number, yieldG: number, profileName: string, brewTarget: number) => void = () => {};
  onOpenSettings: () => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State connected: boolean = false;
  @State statusText: string = '未连接';
  @State active: boolean = false;
  @State machineState: number = 0;
  @State pressure: number = 0;
  @State flow: number = 0;
  @State scaleConnected: boolean = false;
  @State weight: number = 0;
  @State heldYield: number = -1;
  @State groupTemp: number = 0;
  @State boilerTemp: number = 0;
  @State steamTemp: number = 0;
  @State brewTarget: number = 0;
  @State profileName: string = '';
  @State faultCode: number = 0;
  @State refilling: boolean = false;
  @State curStep: number = 0;
  @State totalSteps: number = 0;
  @State elapsedMs: number = 0;
  @State recording: boolean = false;
  @State doseArmed: boolean = false;
  @State doseTareG: number = 0;
  @State hasCurveData: boolean = false;

  private client: OliwareClient | null = null;
  private recSamples: ScreenSample[] = [];
  private previewSamples: ScreenSample[] = [];
  private previewStartMs: number = 0;
  private recStartWallMs: number = 0;
  private recPeakWeight: number = 0;
  private recProfileName: string = '';
  private recBrewTarget: number = 0;
  private manualRec: boolean = false;
  private prevState: number = 0;
  private wasReady: boolean = false;
  private seenColdFrame: boolean = false;
  private doseAnchorG: number = 0;
  private doseStableAt: number = 0;
  /** 展示层刷新节流：采样与录制逐帧执行，UI 状态最多每 180ms 刷新一次。 */
  private lastUiFlushMs: number = 0;
  private canvasSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private canvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.canvasSettings);
  private canvasReady: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private hapticTap(ms: number = 35): void {
    try {
      vibrator.startVibration({ type: 'time', duration: ms }, { id: 0, usage: 'touch' });
    } catch (e) {
      // 忽略无震动马达或模拟器环境异常
    }
  }

  aboutToAppear(): void {
    const c: OliwareClient = new OliwareClient();
    c.onStatus = (ok: boolean, text: string) => {
      this.connected = ok;
      this.statusText = text;
    };
    c.onFrame = (frame: OliwareFrame) => {
      this.handleFrame(frame);
    };
    this.client = c;
    if (this.machineHost.trim() !== '') {
      c.connect(this.machineHost);
    } else {
      this.statusText = '未配置 IP';
    }
  }

  aboutToDisappear(): void {
    if (this.client !== null) {
      this.client.disconnect();
      this.client = null;
    }
  }

  onHostChanged(): void {
    if (this.client === null) {
      return;
    }
    if (this.machineHost.trim() !== '') {
      this.client.connect(this.machineHost);
    } else {
      this.client.disconnect();
      this.statusText = '未配置 IP';
    }
  }

  private toggleConnect(): void {
    if (this.machineHost.trim() === '') {
      this.onOpenSettings();
      return;
    }
    if (this.client === null) {
      return;
    }
    if (this.connected || this.statusText.indexOf('连') >= 0) {
      this.client.disconnect();
    } else {
      this.client.connect(this.machineHost);
    }
  }

  private async handleTare(): Promise<void> {
    this.heldYield = -1;
    if (!this.connected) {
      return;
    }
    const ok: boolean = await triggerOliwareTare(this.machineHost);
    this.onToast(ok ? '已发送去皮归零' : '去皮失败，请确认蓝牙秤已连接');
  }

  private toggleDose(): void {
    if (!this.connected || !this.scaleConnected) {
      this.onToast('请先确认咖啡机已连接蓝牙秤');
      return;
    }
    if (this.doseArmed) {
      this.doseArmed = false;
      this.doseTareG = 0;
      this.doseStableAt = 0;
      this.onToast('已取消称豆');
    } else {
      this.heldYield = -1;
      this.doseArmed = true;
      this.doseTareG = this.weight;
      this.doseAnchorG = 0;
      this.doseStableAt = 0;
      this.onToast('正在触发电子秤归零，请倒豆（稳定 3 秒自动落数）');
      triggerOliwareTare(this.machineHost);
    }
  }

  private startRecording(manual: boolean): void {
    this.doseArmed = false;
    this.doseStableAt = 0;
    this.heldYield = -1;
    this.manualRec = manual;
    this.recording = true;
    this.recSamples = [];
    this.hasCurveData = false;
    this.recStartWallMs = Date.now();
    this.recPeakWeight = 0;
    this.recProfileName = this.profileName;
    this.recBrewTarget = this.brewTarget;
    this.lastUiFlushMs = 0;
    this.redrawLiveCanvas();
  }

  private finishRecording(): void {
    if (!this.recording) {
      return;
    }
    this.recording = false;
    this.manualRec = false;
    this.lastUiFlushMs = 0;
    const list: ScreenSample[] = this.recSamples;
    if (list.length < 3) {
      return;
    }
    const lastMs: number = list[list.length - 1].ms;
    const durationSec: number = Math.max(1, Math.round(lastMs / 1000));
    if (durationSec < 2) {
      return;
    }
    let pMax: number = 0;
    let fMax: number = 0;
    let wMax: number = 0;
    let preinfMs: number = 0;
    let tempSum: number = 0;
    let tempCnt: number = 0;
    list.forEach((s: ScreenSample) => {
      if (s.pressure > pMax) {
        pMax = s.pressure;
      }
      if (s.flow > fMax) {
        fMax = s.flow;
      }
      if (s.weight !== undefined && s.weight > wMax) {
        wMax = s.weight;
      }
      if (s.state === 1 && s.ms > preinfMs) {
        preinfMs = s.ms;
      }
      if (s.groupTemp !== undefined && s.groupTemp > 0) {
        tempSum += s.groupTemp;
        tempCnt += 1;
      }
    });
    const avgTemp: number = tempCnt > 0 ? Math.round(tempSum / tempCnt) : 0;
    const yieldG: number = Math.max(this.recPeakWeight, wMax) >= 0.5
      ? Math.round(Math.max(this.recPeakWeight, wMax) * 10) / 10 : 0;
    // 萃取结束后保留最终液重显示，直至下次萃取开始或手动去皮
    if (yieldG > 0) {
      this.heldYield = yieldG;
    }
    const rawProfileName: string = this.recProfileName || this.profileName || '实时直采';
    const profile: ScreenProfile = {
      version: 2,
      duration: durationSec,
      preinfSec: preinfMs >= 500 ? Math.round(preinfMs / 100) / 10 : undefined,
      targetTemp: this.recBrewTarget >= 60 && this.recBrewTarget <= 110 ? this.recBrewTarget : undefined,
      mode: rawProfileName,
      hasPressure: true,
      hasFlow: true,
      pressureMax: Math.round(pMax * 10) / 10,
      flowMax: Math.round(fMax * 10) / 10,
      weightMax: yieldG > 0 ? yieldG : undefined,
      status: 'ok',
      samples: list.slice(),
      extractedAt: new Date().toISOString()
    };
    this.onProfileCaptured(profile, avgTemp, Math.round(pMax * 10) / 10, yieldG, rawProfileName, this.recBrewTarget);
    this.hapticTap(60);
    this.onToast(yieldG > 0
      ? `已自动记录：${durationSec}s · ${yieldG.toFixed(1)}g · ${pMax.toFixed(1)} bar`
      : `已自动记录曲线：${durationSec}s · 峰值 ${pMax.toFixed(1)} bar`);
  }

  private stateLabel(): string {
    if (!this.connected) {
      return this.statusText;
    }
    const stepSuffix: string = (this.isBrewState(this.machineState) && this.totalSteps > 0 && this.curStep > 0)
      ? ` ${this.curStep}/${this.totalSteps}`
      : '';
    if (this.machineState === 0) return this.refilling ? '待机 · 补水中' : '待机 · 已连接';
    if (this.machineState === 1) return `预浸中${stepSuffix}`;
    if (this.machineState === 2) return `萃取中${stepSuffix}`;
    if (this.machineState === 3) return '萃取结束';
    if (this.machineState === 4) return '热水中';
    if (this.machineState === 5) return '冲洗中';
    return `运行 #${this.machineState}`;
  }

  private isBrewState(s: number): boolean {
    return s === 1 || s === 2;
  }

  private handleFrame(f: OliwareFrame): void {
    // 自动称豆：若物理蓝牙秤已完成 tare 归零，自动同步清空软皮重偏移
    if (this.doseArmed && !this.recording && f.scaleConnected) {
      if (this.doseTareG > 0.5 && Math.abs(f.weight) < 0.4) {
        this.doseTareG = 0;
      }
      const now: number = Date.now();
      const netG: number = f.weight - this.doseTareG;
      if (netG >= 5.0 && netG <= 60.0) {
        if (this.doseStableAt === 0 || Math.abs(netG - this.doseAnchorG) > 0.25) {
          this.doseAnchorG = netG;
          this.doseStableAt = now;
        } else if (now - this.doseStableAt >= 3000) {
          const doseText: string = (Math.round(netG * 10) / 10).toFixed(1);
          this.doseArmed = false;
          this.doseTareG = 0;
          this.doseStableAt = 0;
          this.hapticTap(45);
          this.onDoseMeasured(doseText);
          this.onToast(`已自动称豆：${doseText} g`);
        }
      } else {
        this.doseStableAt = 0;
      }
    }

    // 预热就绪提醒
    const nowReady: boolean = f.boilerTemp >= 85 && f.groupTemp >= 85;
    if (!nowReady && (f.boilerTemp > 0 || f.groupTemp > 0)) {
      this.seenColdFrame = true;
    } else if (nowReady && !this.wasReady && this.seenColdFrame) {
      this.hapticTap(50);
      this.onToast('咖啡机已预热就绪，可以开始萃取');
    }
    this.wasReady = nowReady;

    if (!this.manualRec) {
      const nowBrew: boolean = this.isBrewState(f.state);
      const wasBrew: boolean = this.isBrewState(this.prevState);
      if (nowBrew && !wasBrew) {
        this.hapticTap(30);
        this.startRecording(false);
      } else if (!nowBrew && wasBrew && this.recording) {
        this.finishRecording();
      }
    }
    this.prevState = f.state;

    if (this.recording) {
      if (f.profileName !== '' && this.recProfileName === '') {
        this.recProfileName = f.profileName;
      }
      if (f.brewTarget > 0 && this.recBrewTarget === 0) {
        this.recBrewTarget = f.brewTarget;
      }
    }

    const sample: ScreenSample = {
      ms: this.recording
        ? (f.elapsedMs > 0 ? f.elapsedMs : Math.max(0, Date.now() - this.recStartWallMs))
        : (this.previewStartMs > 0 ? Math.max(0, Date.now() - this.previewStartMs) : 0),
      pressure: Math.round(f.pressure * 100) / 100,
      flow: Math.round(f.flow * 100) / 100,
      weight: f.scaleConnected ? Math.round(Math.max(0, f.weight) * 10) / 10 : undefined,
      groupTemp: f.groupTemp > 0 ? f.groupTemp : undefined,
      boilerTemp: f.boilerTemp > 0 ? f.boilerTemp : undefined,
      steamTemp: f.steamTemp > 0 ? f.steamTemp : undefined,
      state: f.state,
      targetPressure: f.targetMode === 1 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined,
      targetFlow: f.targetMode === 2 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined
    };

    if (this.recording) {
      if (f.scaleConnected && f.weight > this.recPeakWeight) {
        this.recPeakWeight = f.weight;
      }
      this.recSamples.push(sample);
      if (this.recSamples.length > 600) {
        this.recSamples.shift();
      }
    } else {
      if (this.previewStartMs === 0) {
        this.previewStartMs = Date.now();
        sample.ms = 0;
      }
      this.previewSamples.push(sample);
      if (this.previewSamples.length > 120) {
        this.previewSamples.shift();
      }
    }

    this.flushUi(f);
  }

  private flushUi(f: OliwareFrame): void {
    const now: number = Date.now();
    if (now - this.lastUiFlushMs < 180) {
      return;
    }
    this.lastUiFlushMs = now;
    if (this.machineState !== f.state) {
      this.machineState = f.state;
    }
    const nextActive: boolean = this.isBrewState(f.state);
    if (this.active !== nextActive) {
      this.active = nextActive;
    }
    const p1: number = Math.round(f.pressure * 10) / 10;
    if (this.pressure !== p1) {
      this.pressure = p1;
    }
    const fl1: number = Math.round(f.flow * 10) / 10;
    if (this.flow !== fl1) {
      this.flow = fl1;
    }
    if (this.scaleConnected !== f.scaleConnected) {
      this.scaleConnected = f.scaleConnected;
    }
    const w1: number = Math.round(f.weight * 10) / 10;
    if (this.weight !== w1) {
      this.weight = w1;
    }
    if (this.groupTemp !== f.groupTemp) {
      this.groupTemp = f.groupTemp;
    }
    if (this.boilerTemp !== f.boilerTemp) {
      this.boilerTemp = f.boilerTemp;
    }
    if (this.steamTemp !== f.steamTemp) {
      this.steamTemp = f.steamTemp;
    }
    if (this.brewTarget !== f.brewTarget) {
      this.brewTarget = f.brewTarget;
    }
    if (f.profileName !== '' && this.profileName !== f.profileName) {
      this.profileName = f.profileName;
    }
    if (this.faultCode !== f.fault) {
      this.faultCode = f.fault;
    }
    if (this.refilling !== f.refilling) {
      this.refilling = f.refilling;
    }
    if (this.curStep !== f.curStep) {
      this.curStep = f.curStep;
    }
    if (this.totalSteps !== f.totalSteps) {
      this.totalSteps = f.totalSteps;
    }
    const el100: number = Math.round(f.elapsedMs / 100) * 100;
    if (this.elapsedMs !== el100) {
      this.elapsedMs = el100;
    }
    const list: ScreenSample[] = this.recording ? this.recSamples : this.previewSamples;
    const ready: boolean = list.length >= 2;
    if (this.hasCurveData !== ready) {
      this.hasCurveData = ready;
    }
    this.redrawLiveCanvas();
  }

  private redrawLiveCanvas(): void {
    if (!this.canvasReady) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.canvasCtx;
    const w: number = this.chartWidth;
    const h: number = 124;
    ctx.clearRect(0, 0, w, h);
    const list: ScreenSample[] = this.recording ? this.recSamples : this.previewSamples;
    if (list.length < 2) {
      return;
    }
    const t0: number = this.recording ? 0 : list[0].ms;
    const maxMs: number = Math.max(1000, list[list.length - 1].ms - t0);
    const xSpan: number = w - 4;
    const ySpan: number = h - 8;

    const drawSeries = (color: string, lineW: number, pick: (s: ScreenSample) => number): void => {
      ctx.beginPath();
      ctx.strokeStyle = color;
      ctx.lineWidth = lineW;
      for (let i = 0; i < list.length; i++) {
        const s: ScreenSample = list[i];
        const x: number = 2 + Math.max(0, Math.min(1, (s.ms - t0) / maxMs)) * xSpan;
        const norm: number = Math.max(0, Math.min(1, pick(s)));
        const y: number = h - 4 - norm * ySpan;
        if (i === 0) {
          ctx.moveTo(x, y);
        } else {
          ctx.lineTo(x, y);
        }
      }
      ctx.stroke();
    };

    drawSeries('#D99B26', 1.5, (s: ScreenSample): number => ((s.groupTemp || 0) - 60) / 50);
    drawSeries('#86D7F5', 2, (s: ScreenSample): number => s.flow / 8);
    drawSeries('#DBBB7D', 2.2, (s: ScreenSample): number => s.pressure / 12);
  }

  private displayYieldLabel(): string {
    if (this.doseArmed) {
      return '称豆净重 g';
    }
    if (this.heldYield >= 0 && !this.recording) {
      return '上次液重 g';
    }
    return '液重 g';
  }

  private displayYieldValue(): string {
    if (this.doseArmed) {
      return this.connected && this.scaleConnected ? (this.weight - this.doseTareG).toFixed(1) : '--';
    }
    if (this.heldYield >= 0 && !this.recording) {
      return this.heldYield.toFixed(1);
    }
    return this.connected && this.scaleConnected ? this.weight.toFixed(1) : '--';
  }

  build() {
    Column() {
      Row() {
        Row({ space: 6 }) {
          Row()
            .width(8).height(8).borderRadius(4)
            .backgroundColor(this.connected ? (this.active ? this.t().brand : this.t().ok) : this.t().faint)
          Text('咖啡机实时曲线')
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          if (this.profileName !== '') {
            Text(dispProfileName(this.profileName, this.profileAliases))
              .fontSize(11).fontColor(this.t().brand)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor(this.t().soft)
              .border({ width: 1, color: this.t().line })
              .borderRadius(10)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        Text(this.stateLabel())
          .fontSize(11.5)
          .fontColor(this.active ? this.t().brand : (this.connected ? this.t().ok : this.t().muted))
      }
      .width('100%')

      if (this.faultCode > 0) {
        Text(`⚠ 机器告警：${faultText(this.faultCode)}`)
          .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.t().danger)
          .width('100%').padding(8)
          .backgroundColor(this.t().warnbg)
          .border({ width: 1, color: this.t().danger })
          .borderRadius(8).margin({ top: 8 })
      }

      if (this.machineHost.trim() === '') {
        Text('在「设置 → 咖啡机实时直连」填写咖啡机局域网 IP 后，可自动实时绘制并记录温度、压力与流量曲线。')
          .tinyText(this.t().muted).margin({ top: 6 })
        Button('去设置咖啡机 IP')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').margin({ top: 8 })
          .onClick(() => this.onOpenSettings())
      } else {
        Row({ space: 6 }) {
          Column() {
            Text('压力 bar').fontSize(10.5).fontColor(this.t().brand)
            Text(this.connected ? this.pressure.toFixed(1) : '--')
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }.layoutWeight(1).padding(6).backgroundColor(this.t().field).borderRadius(8)

          Column() {
            Text('流速 ml/s').fontSize(10.5).fontColor(this.t().coffee)
            Text(this.connected ? this.flow.toFixed(1) : '--')
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }.layoutWeight(1).padding(6).backgroundColor(this.t().field).borderRadius(8)

          Column() {
            Text(this.displayYieldLabel())
              .fontSize(10.5)
              .fontColor(this.heldYield >= 0 && !this.recording ? this.t().coffee : this.t().ok)
            Text(this.displayYieldValue())
              .fontSize(17).fontWeight(FontWeight.Bold)
              .fontColor(this.heldYield >= 0 && !this.recording ? this.t().coffee : this.t().ink)
          }.layoutWeight(1).padding(6).backgroundColor(this.t().field).borderRadius(8)

          Column() {
            Text('冲煮头 °C').fontSize(10.5).fontColor('#D99B26')
            Text(this.connected && this.groupTemp > 0 ? `${this.groupTemp}` : '--')
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }.layoutWeight(1).padding(6).backgroundColor(this.t().field).borderRadius(8)
        }
        .width('100%').margin({ top: 8 })

        Row() {
          Text(`锅炉 ${this.connected && this.boilerTemp > 0 ? `${this.boilerTemp}°C` : '--'}`).tinyText(this.t().muted)
          if (this.brewTarget > 0) {
            Text(` / 设 ${this.brewTarget}°C`).tinyText(this.t().faint)
          }
          Text(` · 蒸汽 ${this.connected && this.steamTemp > 0 ? `${this.steamTemp}°C` : '--'}`).tinyText(this.t().muted)
          Blank()
          Text(`计时 ${(this.elapsedMs / 1000).toFixed(1)}s`).tinyText(this.t().muted)
        }
        .width('100%').margin({ top: 6 })

        Column() {
          Stack({ alignContent: Alignment.Center }) {
            Canvas(this.canvasCtx)
              .width(this.chartWidth)
              .height(124)
              .onReady(() => {
                this.canvasReady = true;
                this.redrawLiveCanvas();
              })
            if (!this.hasCurveData) {
              Text(this.connected ? '等待实时曲线数据…' : '连接咖啡机后自动绘制实时曲线')
                .tinyText(this.t().faint)
            }
          }
          .width(this.chartWidth).height(124)
          .backgroundColor(this.t().field).borderRadius(8)

          Row({ space: 10 }) {
            Text('━ 压力(0-12bar)').fontSize(10.5).fontColor('#DBBB7D')
            Text('━ 流量(0-8ml/s)').fontSize(10.5).fontColor('#86D7F5')
            Text('━ 温度(60-110°C)').fontSize(10.5).fontColor('#D99B26')
            Blank()
            if (this.recording) {
              Text('● 录制中').fontSize(10.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
            }
          }
          .width('100%').margin({ top: 5 })
        }
        .width('100%').margin({ top: 8 })

        Row({ space: 6 }) {
          Button(this.connected ? '断开' : '连接')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .onClick(() => this.toggleConnect())
          Button('去皮')
            .softBtn(this.t().field, this.t().ink, this.t().line)
            .width(62)
            .enabled(this.connected || this.heldYield >= 0)
            .onClick(() => this.handleTare())
          Button(this.doseArmed ? '称豆中' : '称豆')
            .softBtn(this.doseArmed ? this.t().okbg : this.t().field,
              this.doseArmed ? this.t().ok : this.t().ink, this.t().line)
            .layoutWeight(1)
            .enabled(this.connected && this.scaleConnected && !this.recording)
            .onClick(() => this.toggleDose())
          Button(this.recording ? '结束' : '录制')
            .softBtn(this.recording ? this.t().okbg : this.t().field,
              this.recording ? this.t().ok : this.t().ink, this.t().line)
            .layoutWeight(1)
            .enabled(this.connected)
            .onClick(() => {
              if (this.recording) {
                this.finishRecording();
              } else {
                this.startRecording(true);
              }
            })
        }
        .width('100%').margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(13)
    .backgroundColor(this.t().card)
    .borderRadius(12)
    .border({ width: 1, color: this.t().line })
    .margin({ bottom: 10 })
  }
}

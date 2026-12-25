/**
 * 咖啡机局域网实时遥测卡片（WebSocket 只读直连）：
 * 展示实时三路温度（冲煮头/锅炉/蒸汽）、压力 bar、流速 ml/s、当前方案名、故障/补水状态，
 * 支持萃取结束后保留液重（直至下次萃取开始或手动去皮），并在萃取结束时自动回填「记一杯」表单。
 */
import { vibrator } from '@kit.SensorServiceKit';
import {
  editOliwareProfile, fetchOliwareProfiles, OliwareClient, OliwareFrame,
  setOliwareSteam, switchOliwareProfile, triggerOliwareTare
} from '../data/OliwareClient';
import { OliwareProfileItem, ScreenProfile, ScreenSample, Theme, themeOf } from '../model/Model';
import {
  buildMachineProfilePlan, dispProfileName, faultText, MachineProfilePlan, TargetCurvePt
} from '../model/Logic';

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
  .borderRadius(20)
  .border({ width: 1, color: line })
}

@Component
export struct MachineLiveCard {
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 280;
  @Prop @Watch('onHostChanged') machineHost: string = '';
  @Prop profileAliases: Record<string, string> = {};
  @Prop @Watch('onDesiredProfileChanged') desiredProfileName: string = '';
  @Prop @Watch('onDesiredProfileChanged') desiredProfileRev: number = 0;

  onDoseMeasured: (doseText: string) => void = () => {};
  onProfileCaptured: (profile: ScreenProfile, avgTemp: number, peakBar: number, yieldG: number, profileName: string, brewTarget: number) => void = () => {};
  onActiveProfileSynced: (profile: OliwareProfileItem | null, liveName: string, liveBrewTarget: number, explicit: boolean) => void = () => {};
  onProfilesLoaded: (profiles: OliwareProfileItem[]) => void = () => {};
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
  @State paddle: number = 0;
  @State profileIdx: number = -1;
  @State profileName: string = '';
  @State profiles: OliwareProfileItem[] = [];
  @State switchingProfile: boolean = false;
  @State faultCode: number = 0;
  @State refilling: boolean = false;
  @State curStep: number = 0;
  @State totalSteps: number = 0;
  @State elapsedMs: number = 0;
  @State steamEnabled: boolean = false;
  @State steamLevel: number = 0;
  @State steamBusy: boolean = false;
  @State profileEditOpen: boolean = false;
  @State editTemp: string = '';
  @State editWeight: string = '';
  @State editPre: string = '';
  @State editBusy: boolean = false;
  @State recording: boolean = false;
  @State doseArmed: boolean = false;
  @State doseTareG: number = 0;
  @State hasCurveData: boolean = false;
  @State showPressure: boolean = true;
  @State showFlow: boolean = true;
  @State showTemp: boolean = true;
  @State showTarget: boolean = true;
  @State liveFsOpen: boolean = false;
  @State liveCanvasW: number = 280;
  @State fsW: number = 340;
  @State fsH: number = 260;

  private client: OliwareClient | null = null;
  private profilesFetching: boolean = false;
  private lastSyncedKey: string = '';
  private pendingDesiredProfile: string = '';
  private profileReloadTimer: number = -1;
  private forceNextSyncExplicit: boolean = false;
  private pendingSwitchIdx: number = -1;
  private pendingSwitchUntil: number = 0;
  private pendingSteamTarget: number = -1;
  private pendingSteamUntil: number = 0;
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
  private dialCanvasSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private dialCanvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.dialCanvasSettings);
  private dialCanvasReady: boolean = false;
  private fsCanvasSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private fsCanvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.fsCanvasSettings);
  private fsCanvasReady: boolean = false;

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
      if (ok) {
        this.loadMachineProfiles();
      }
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
    if (this.profileReloadTimer !== -1) {
      clearTimeout(this.profileReloadTimer);
      this.profileReloadTimer = -1;
    }
    if (this.client !== null) {
      this.client.disconnect();
      this.client = null;
    }
  }

  onHostChanged(): void {
    this.profiles = [];
    this.lastSyncedKey = '';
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

  private onDesiredProfileChanged(): void {
    const want: string = this.desiredProfileName.trim();
    if (want === '') {
      this.pendingDesiredProfile = '';
      return;
    }
    this.tryApplyDesiredProfile(want);
  }

  private findProfileByName(targetName: string): OliwareProfileItem | null {
    const exact: OliwareProfileItem | undefined = this.profiles.find((p: OliwareProfileItem): boolean => p.name === targetName);
    if (exact !== undefined) {
      return exact;
    }
    const low: string = targetName.toLowerCase();
    const ci: OliwareProfileItem | undefined = this.profiles.find((p: OliwareProfileItem): boolean => p.name.toLowerCase() === low);
    return ci !== undefined ? ci : null;
  }

  private async tryApplyDesiredProfile(targetName: string): Promise<void> {
    if (!this.connected || this.profiles.length === 0) {
      this.pendingDesiredProfile = targetName;
      return;
    }
    const match: OliwareProfileItem | null = this.findProfileByName(targetName);
    this.pendingDesiredProfile = '';
    if (match === null) {
      return;
    }
    const alreadyActive: boolean = (this.profileIdx >= 0 && match.idx === this.profileIdx) ||
      (this.profileIdx < 0 && this.profileName === match.name);
    if (alreadyActive) {
      this.lastSyncedKey = '';
      this.emitActiveProfileSync();
      this.redrawLiveCanvas();
      return;
    }
    if (this.machineState !== 0 || this.switchingProfile) {
      this.onToast(`当前非待机态，未自动切换方案（${dispProfileName(match.name, this.profileAliases)}）`);
      return;
    }
    this.switchingProfile = true;
    const ok: boolean = await switchOliwareProfile(this.machineHost, match.idx);
    this.switchingProfile = false;
    if (ok) {
      this.pendingSwitchIdx = match.idx;
      this.pendingSwitchUntil = Date.now() + 2500;
      this.profileIdx = match.idx;
      this.profileName = match.name;
      this.lastSyncedKey = '';
      this.emitActiveProfileSync(false);
      this.redrawLiveCanvas();
      this.onToast(`已按本豆默认方案切机：${dispProfileName(match.name, this.profileAliases)}`);
    }
  }

  private async loadMachineProfiles(): Promise<void> {
    if (this.profilesFetching || this.machineHost.trim() === '') {
      return;
    }
    this.profilesFetching = true;
    try {
      const list: OliwareProfileItem[] = await fetchOliwareProfiles(this.machineHost);
      if (list.length > 0) {
        const exp: boolean = this.forceNextSyncExplicit;
        this.forceNextSyncExplicit = false;
        this.profiles = list;
        this.onProfilesLoaded(list);
        const want: string = this.pendingDesiredProfile !== '' ? this.pendingDesiredProfile : this.desiredProfileName.trim();
        if (!exp && want !== '') {
          await this.tryApplyDesiredProfile(want);
        } else {
          this.emitActiveProfileSync(exp);
          this.redrawLiveCanvas();
        }
      }
    } finally {
      this.profilesFetching = false;
    }
  }

  private resolveActiveProfile(): OliwareProfileItem | null {
    if (this.profiles.length === 0) {
      return null;
    }
    if (this.profileIdx >= 0) {
      const byIdx: OliwareProfileItem | undefined = this.profiles.find((p: OliwareProfileItem): boolean => p.idx === this.profileIdx);
      if (byIdx !== undefined) {
        return byIdx;
      }
    }
    if (this.profileName !== '') {
      const byName: OliwareProfileItem | undefined = this.profiles.find((p: OliwareProfileItem): boolean => p.name === this.profileName);
      if (byName !== undefined) {
        return byName;
      }
    }
    const byActive: OliwareProfileItem | undefined = this.profiles.find((p: OliwareProfileItem): boolean => p.active);
    return byActive !== undefined ? byActive : null;
  }

  private emitActiveProfileSync(explicit: boolean = false): void {
    const matched: OliwareProfileItem | null = this.resolveActiveProfile();
    const effName: string = this.profileName !== '' ? this.profileName : (matched !== null ? matched.name : '');
    if (matched === null && effName === '' && this.brewTarget <= 0) {
      return;
    }
    const key: string = `${matched !== null ? matched.idx : -1}|${matched !== null ? matched.name : ''}|${effName}|${this.brewTarget}`;
    if (!explicit && key === this.lastSyncedKey) {
      return;
    }
    this.lastSyncedKey = key;
    this.onActiveProfileSynced(matched, effName, this.brewTarget, explicit);
  }

  private async handleSwitchProfile(selIdx: number): Promise<void> {
    if (selIdx < 0 || selIdx >= this.profiles.length || this.switchingProfile) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再切换方案');
      return;
    }
    const target: OliwareProfileItem = this.profiles[selIdx];
    this.switchingProfile = true;
    const ok: boolean = await switchOliwareProfile(this.machineHost, target.idx);
    this.switchingProfile = false;
    if (ok) {
      this.pendingSwitchIdx = target.idx;
      this.pendingSwitchUntil = Date.now() + 2500;
      this.profileIdx = target.idx;
      this.profileName = target.name;
      this.lastSyncedKey = '';
      this.emitActiveProfileSync(true);
      this.redrawLiveCanvas();
      this.onToast(`已切换方案：${dispProfileName(target.name, this.profileAliases)}`);
    } else {
      this.onToast('切换方案失败（请确认机器处于待机态）');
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

  private async handleToggleSteam(): Promise<void> {
    if (!this.connected || this.steamBusy) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再开关蒸汽');
      return;
    }
    const next: boolean = !this.steamEnabled;
    this.steamBusy = true;
    const ok: boolean = await setOliwareSteam(this.machineHost, { enabled: next });
    this.steamBusy = false;
    if (ok) {
      this.pendingSteamTarget = next ? 1 : 0;
      this.pendingSteamUntil = Date.now() + 2500;
      this.steamEnabled = next;
      this.hapticTap(30);
      this.onToast(next ? '已开启蒸汽锅炉' : '已关闭蒸汽锅炉');
    } else {
      this.onToast('蒸汽开关失败（请确认机器待机且固件支持）');
    }
  }

  private toggleProfileEdit(): void {
    if (this.profileEditOpen) {
      this.profileEditOpen = false;
      return;
    }
    const cur: OliwareProfileItem | null = this.resolveActiveProfile();
    if (cur === null) {
      this.onToast('暂未获取到当前机内方案');
      return;
    }
    this.editTemp = cur.targetTemp > 0 ? `${cur.targetTemp}` : (this.brewTarget > 0 ? `${Math.round(this.brewTarget)}` : '93');
    this.editWeight = cur.targetWeight > 0 ? `${cur.targetWeight}` : '';
    this.editPre = `${cur.preinfSec >= 0 ? cur.preinfSec : 0}`;
    this.profileEditOpen = true;
  }

  private async saveProfileEdit(): Promise<void> {
    if (!this.connected || this.editBusy) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast('请等待咖啡机待机后再写入方案参数');
      return;
    }
    const cur: OliwareProfileItem | null = this.resolveActiveProfile();
    if (cur === null) {
      return;
    }
    const tc: number = parseFloat(this.editTemp);
    const weightStr: string = this.editWeight.trim();
    const hasTw: boolean = weightStr !== '';
    const tw: number = hasTw ? parseFloat(weightStr) : -1;
    const pre: number = parseFloat(this.editPre);
    if (isNaN(tc) || tc < 50 || tc > 98) {
      this.onToast('水温需在 50~98 °C 之间');
      return;
    }
    if (hasTw && (isNaN(tw) || tw < 1 || tw > 250)) {
      this.onToast('目标液重需在 1~250 g 之间，留空则不修改');
      return;
    }
    if (isNaN(pre) || pre < 0 || pre > 30) {
      this.onToast('预浸时间需在 0~30 s 之间');
      return;
    }
    this.editBusy = true;
    const ok: boolean = await editOliwareProfile(this.machineHost, hasTw ? {
      idx: cur.idx,
      tc: Math.round(tc),
      tw: Math.round(tw),
      pre: Math.round(pre)
    } : {
      idx: cur.idx,
      tc: Math.round(tc),
      pre: Math.round(pre)
    });
    this.editBusy = false;
    if (ok) {
      this.profileEditOpen = false;
      const twMsg: string = hasTw ? ` · ${Math.round(tw)}g` : '';
      this.onToast(`已写入机内方案：${Math.round(tc)}°C${twMsg} · 预浸 ${Math.round(pre)}s`);
      if (this.profileReloadTimer !== -1) {
        clearTimeout(this.profileReloadTimer);
      }
      this.forceNextSyncExplicit = true;
      this.profileReloadTimer = setTimeout(() => {
        this.profileReloadTimer = -1;
        this.lastSyncedKey = '';
        this.loadMachineProfiles();
      }, 450);
    } else {
      this.onToast('写入方案参数失败（请确认机器处于待机态）');
    }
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
      targetPressure: f.targetMode === 0 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined,
      targetFlow: f.targetMode === 1 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined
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
    const padRound: number = Math.round(f.paddle);
    if (this.paddle !== padRound) {
      this.paddle = padRound;
    }
    let profileChanged: boolean = false;
    if (this.brewTarget !== f.brewTarget) {
      this.brewTarget = f.brewTarget;
      profileChanged = true;
    }
    const nowWall: number = Date.now();
    let skipStaleProfile: boolean = false;
    if (this.pendingSwitchIdx >= 0) {
      if (f.profileIdx === this.pendingSwitchIdx) {
        this.pendingSwitchIdx = -1;
        this.pendingSwitchUntil = 0;
      } else if (nowWall < this.pendingSwitchUntil) {
        skipStaleProfile = true;
      } else {
        this.pendingSwitchIdx = -1;
        this.pendingSwitchUntil = 0;
      }
    }
    if (!skipStaleProfile) {
      if (f.profileIdx >= 0 && this.profileIdx !== f.profileIdx) {
        this.profileIdx = f.profileIdx;
        profileChanged = true;
      }
      if (f.profileName !== '' && this.profileName !== f.profileName) {
        this.profileName = f.profileName;
        profileChanged = true;
      }
    }
    if (this.profiles.length === 0 && !this.profilesFetching && (f.profileIdx >= 0 || f.profileName !== '')) {
      this.loadMachineProfiles();
    }
    if (profileChanged) {
      this.emitActiveProfileSync(false);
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
    let skipStaleSteam: boolean = false;
    if (this.pendingSteamTarget >= 0) {
      const fSteamNum: number = f.steamEnabled ? 1 : 0;
      if (fSteamNum === this.pendingSteamTarget) {
        this.pendingSteamTarget = -1;
        this.pendingSteamUntil = 0;
      } else if (nowWall < this.pendingSteamUntil) {
        skipStaleSteam = true;
      } else {
        this.pendingSteamTarget = -1;
        this.pendingSteamUntil = 0;
      }
    }
    if (!skipStaleSteam && this.steamEnabled !== f.steamEnabled) {
      this.steamEnabled = f.steamEnabled;
    }
    if (this.steamLevel !== f.steamLevel) {
      this.steamLevel = f.steamLevel;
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

  private standbyPlan(): MachineProfilePlan | null {
    if (this.recording || this.active) {
      return null;
    }
    return buildMachineProfilePlan(this.resolveActiveProfile());
  }

  private drawLiveOn(ctx: CanvasRenderingContext2D, w: number, h: number, detailed: boolean): void {
    if (w <= 8 || h <= 8) {
      return;
    }
    ctx.clearRect(0, 0, w, h);
    const padX: number = detailed ? 8 : 2;
    const padY: number = detailed ? 10 : 4;
    const xSpan: number = w - padX * 2;
    const ySpan: number = h - padY * 2;

    ctx.strokeStyle = 'rgba(31, 28, 24, 0.08)';
    ctx.lineWidth = 1;
    for (let g: number = 1; g <= 3; g++) {
      const gy: number = padY + (ySpan * g) / 4;
      ctx.beginPath();
      ctx.moveTo(padX, gy);
      ctx.lineTo(w - padX, gy);
      ctx.stroke();
    }

    const plan: MachineProfilePlan | null = this.standbyPlan();
    if (plan !== null && this.showTarget) {
      const pMaxMs: number = Math.max(1000, plan.totalSec * 1000);
      if (plan.preinfSec > 0) {
        const preW: number = Math.min(xSpan, (plan.preinfSec * 1000 / pMaxMs) * xSpan);
        ctx.fillStyle = 'rgba(45, 127, 98, 0.10)';
        ctx.fillRect(padX, padY, preW, ySpan);
      }
      const denom: number = plan.mode === 'flow' ? 8 : 12;
      ctx.save();
      ctx.beginPath();
      ctx.setLineDash([5, 4]);
      ctx.strokeStyle = plan.mode === 'flow' ? '#2684AB' : '#B6873C';
      ctx.globalAlpha = 0.78;
      ctx.lineWidth = detailed ? 2.2 : 1.8;
      for (let i: number = 0; i < plan.points.length; i++) {
        const pt: TargetCurvePt = plan.points[i];
        const x: number = padX + Math.max(0, Math.min(1, pt.ms / pMaxMs)) * xSpan;
        const norm: number = Math.max(0, Math.min(1, pt.val / denom));
        const y: number = h - padY - norm * ySpan;
        if (i === 0) {
          ctx.moveTo(x, y);
        } else {
          ctx.lineTo(x, y);
        }
      }
      ctx.stroke();
      ctx.restore();
    }

    const list: ScreenSample[] = this.recording ? this.recSamples : this.previewSamples;
    if (list.length < 2) {
      return;
    }
    const t0: number = this.recording ? 0 : list[0].ms;
    const maxMs: number = Math.max(1000, list[list.length - 1].ms - t0);

    if (this.recording && this.showTarget) {
      const drawTarget = (color: string, pick: (s: ScreenSample) => number): void => {
        ctx.save();
        ctx.beginPath();
        ctx.setLineDash([4, 3]);
        ctx.strokeStyle = color;
        ctx.globalAlpha = 0.7;
        ctx.lineWidth = detailed ? 1.8 : 1.4;
        let started: boolean = false;
        for (let i: number = 0; i < list.length; i++) {
          const s: ScreenSample = list[i];
          const v: number = pick(s);
          if (v < 0) {
            started = false;
            continue;
          }
          const x: number = padX + Math.max(0, Math.min(1, (s.ms - t0) / maxMs)) * xSpan;
          const norm: number = Math.max(0, Math.min(1, v));
          const y: number = h - padY - norm * ySpan;
          if (!started) {
            ctx.moveTo(x, y);
            started = true;
          } else {
            ctx.lineTo(x, y);
          }
        }
        ctx.stroke();
        ctx.restore();
      };
      drawTarget('#B6873C', (s: ScreenSample): number => s.targetPressure !== undefined ? s.targetPressure / 12 : -1);
      drawTarget('#2684AB', (s: ScreenSample): number => s.targetFlow !== undefined ? s.targetFlow / 8 : -1);
    }

    const drawSeries = (color: string, lineW: number, pick: (s: ScreenSample) => number): void => {
      ctx.beginPath();
      ctx.strokeStyle = color;
      ctx.lineWidth = lineW;
      for (let i = 0; i < list.length; i++) {
        const s: ScreenSample = list[i];
        const x: number = padX + Math.max(0, Math.min(1, (s.ms - t0) / maxMs)) * xSpan;
        const norm: number = Math.max(0, Math.min(1, pick(s)));
        const y: number = h - padY - norm * ySpan;
        if (i === 0) {
          ctx.moveTo(x, y);
        } else {
          ctx.lineTo(x, y);
        }
      }
      ctx.stroke();
    };

    if (this.showPressure) {
      ctx.save();
      ctx.beginPath();
      for (let i = 0; i < list.length; i++) {
        const s: ScreenSample = list[i];
        const x: number = padX + Math.max(0, Math.min(1, (s.ms - t0) / maxMs)) * xSpan;
        const norm: number = Math.max(0, Math.min(1, s.pressure / 12));
        const y: number = h - padY - norm * ySpan;
        if (i === 0) {
          ctx.moveTo(x, h - padY);
          ctx.lineTo(x, y);
        } else {
          ctx.lineTo(x, y);
        }
        if (i === list.length - 1) {
          ctx.lineTo(x, h - padY);
        }
      }
      ctx.closePath();
      ctx.fillStyle = 'rgba(182, 135, 60, 0.11)';
      ctx.fill();
      ctx.restore();
    }

    if (this.showTemp) {
      drawSeries('#D4882A', detailed ? 2 : 1.5, (s: ScreenSample): number => ((s.groupTemp || 0) - 60) / 50);
    }
    if (this.showFlow) {
      drawSeries('#2684AB', detailed ? 2.4 : 2, (s: ScreenSample): number => s.flow / 8);
    }
    if (this.showPressure) {
      drawSeries('#B6873C', detailed ? 2.6 : 2.2, (s: ScreenSample): number => s.pressure / 12);
    }
  }

  private drawDial(): void {
    if (!this.dialCanvasReady) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.dialCanvasCtx;
    const size: number = 224;
    const cx: number = size / 2;
    const cy: number = size / 2;
    ctx.clearRect(0, 0, size, size);

    // 双层外框细线（对应原型 r=224 / r=217）
    ctx.strokeStyle = 'rgba(31, 28, 24, 0.14)';
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.arc(cx, cy, 110, 0, Math.PI * 2);
    ctx.stroke();

    ctx.strokeStyle = 'rgba(31, 28, 24, 0.08)';
    ctx.beginPath();
    ctx.arc(cx, cy, 105, 0, Math.PI * 2);
    ctx.stroke();

    // 4 象限实时进度（左上压力 / 右上液重 / 左下流量 / 右下温度）
    const pFrac: number = this.connected ? Math.max(0, Math.min(1, this.pressure / 12)) : 0;
    const curW: number = this.doseArmed
      ? Math.max(0, this.weight - this.doseTareG)
      : (this.heldYield >= 0 && !this.recording ? this.heldYield : (this.scaleConnected ? this.weight : 0));
    const wFrac: number = this.connected ? Math.max(0, Math.min(1, curW / 50)) : 0;
    const fFrac: number = this.connected ? Math.max(0, Math.min(1, this.flow / 6)) : 0;
    const tFrac: number = this.connected && this.groupTemp > 0
      ? Math.max(0, Math.min(1, (this.groupTemp - 55) / 50)) : 0;

    const rOut: number = 100;
    const rIn: number = 91;
    for (let i: number = 0; i < 120; i++) {
      const mod: number = i % 30;
      if (mod === 0 || mod === 29) {
        continue;
      }
      const deg: number = i * 3;
      const rad: number = (deg - 90) * Math.PI / 180;
      let lit: boolean = false;
      let col: string = 'rgba(31, 28, 24, 0.12)';
      if (i < 30) {
        const k: number = i / 28;
        if (k <= wFrac) { lit = true; col = '#1F1C18'; }
      } else if (i < 60) {
        const k: number = (60 - i) / 28;
        if (k <= tFrac) { lit = true; col = '#D4882A'; }
      } else if (i < 90) {
        const k: number = (i - 60) / 28;
        if (k <= fFrac) { lit = true; col = '#2684AB'; }
      } else {
        const k: number = (120 - i) / 28;
        if (k <= pFrac) { lit = true; col = '#B6873C'; }
      }
      ctx.strokeStyle = col;
      ctx.lineWidth = lit ? 1.8 : 1;
      ctx.beginPath();
      ctx.moveTo(cx + rIn * Math.cos(rad), cy + rIn * Math.sin(rad));
      ctx.lineTo(cx + rOut * Math.cos(rad), cy + rOut * Math.sin(rad));
      ctx.stroke();
    }
  }

  private redrawLiveCanvas(): void {
    if (this.canvasReady) {
      const cw: number = this.liveCanvasW > 40 ? this.liveCanvasW : this.chartWidth;
      const ch: number = this.isWide ? 168 : 124;
      this.drawLiveOn(this.canvasCtx, cw, ch, this.isWide);
    }
    if (this.isWide && this.dialCanvasReady) {
      this.drawDial();
    }
    if (this.liveFsOpen && this.fsCanvasReady) {
      this.drawLiveOn(this.fsCanvasCtx, this.fsW, this.fsH, true);
    }
  }

  @Builder
  legendToggleRow(showFullscreenBtn: boolean) {
    Row({ space: 8 }) {
      Text('━ 压力')
        .fontSize(10.5).fontColor('#B6873C')
        .opacity(this.showPressure ? 1 : 0.32)
        .onClick(() => { this.showPressure = !this.showPressure; this.redrawLiveCanvas(); })
      Text('━ 流量')
        .fontSize(10.5).fontColor('#2684AB')
        .opacity(this.showFlow ? 1 : 0.32)
        .onClick(() => { this.showFlow = !this.showFlow; this.redrawLiveCanvas(); })
      Text('━ 温度')
        .fontSize(10.5).fontColor('#D4882A')
        .opacity(this.showTemp ? 1 : 0.32)
        .onClick(() => { this.showTemp = !this.showTemp; this.redrawLiveCanvas(); })
      Text('┅ 目标')
        .fontSize(10.5).fontColor(this.t().muted)
        .opacity(this.showTarget ? 1 : 0.32)
        .onClick(() => { this.showTarget = !this.showTarget; this.redrawLiveCanvas(); })
      Blank()
      if (this.recording) {
        Text('● 录制中').fontSize(10.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
      }
      if (showFullscreenBtn) {
        Text('⛶ 全屏')
          .fontSize(10.5).fontColor(this.t().brand)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.t().soft)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)
          .onClick(() => { this.liveFsOpen = true; })
      }
    }
    .width('100%').margin({ top: 6 })
  }

  @Builder
  liveFsBuilder() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 6 }) {
          Row()
            .width(8).height(8).borderRadius(4)
            .backgroundColor(this.connected ? (this.active ? this.t().brand : this.t().ok) : this.t().faint)
          Text('实时萃取曲线').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          if (this.profileName !== '') {
            Text(dispProfileName(this.profileName, this.profileAliases))
              .fontSize(11.5).fontColor(this.t().brand)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .backgroundColor(this.t().soft)
              .borderRadius(10)
              .maxLines(1)
          }
        }
        .layoutWeight(1)
        Text(this.stateLabel())
          .fontSize(12).fontColor(this.active ? this.t().brand : this.t().muted)
          .margin({ right: 10 })
        Button('关闭')
          .softBtn(this.t().soft, this.t().ink, this.t().line)
          .height(32)
          .onClick(() => {
            this.liveFsOpen = false;
            this.fsCanvasReady = false;
          })
      }
      .width('100%')

      Row({ space: 6 }) {
        Column() {
          Text('压力 bar').fontSize(10.5).fontColor(this.t().brand)
          Text(this.connected ? this.pressure.toFixed(1) : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text('流速 ml/s').fontSize(10.5).fontColor(this.t().coffee)
          Text(this.connected ? this.flow.toFixed(1) : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text(this.displayYieldLabel()).fontSize(10.5).fontColor(this.t().ok)
          Text(this.displayYieldValue())
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text('冲煮头 °C').fontSize(10.5).fontColor('#D99B26')
          Text(this.connected && this.groupTemp > 0 ? `${this.groupTemp}` : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text(this.paddle > 0 ? '拨杆 %' : '计时 s').fontSize(10.5).fontColor(this.t().muted)
          Text(this.paddle > 0 ? `${this.paddle}%` : `${(this.elapsedMs / 1000).toFixed(1)}`)
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
      }
      .width('100%')

      Stack({ alignContent: Alignment.TopStart }) {
        Canvas(this.fsCanvasCtx)
          .width('100%')
          .height('100%')
          .onReady(() => {
            this.fsCanvasReady = true;
            this.redrawLiveCanvas();
          })
          .onAreaChange((_old: Area, next: Area) => {
            const nw: number = typeof next.width === 'number' ? next.width : 0;
            const nh: number = typeof next.height === 'number' ? next.height : 0;
            if (nw > 20 && nh > 20 && (Math.abs(nw - this.fsW) > 2 || Math.abs(nh - this.fsH) > 2)) {
              this.fsW = nw;
              this.fsH = nh;
              this.redrawLiveCanvas();
            }
          })
        if (this.standbyPlan() !== null && this.showTarget) {
          Text(`待机预设预览 · ${(this.standbyPlan() as MachineProfilePlan).totalSec}s`)
            .fontSize(11).fontColor(this.t().muted)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.t().soft).borderRadius(6)
            .margin({ left: 8, top: 8 })
        }
      }
      .width('100%').layoutWeight(1)
      .backgroundColor(this.t().field).borderRadius(10)

      this.legendToggleRow(false)

      Row({ space: 8 }) {
        Button('去皮')
          .softBtn(this.t().card, this.t().ink, this.t().line)
          .layoutWeight(1)
          .enabled(this.connected || this.heldYield >= 0)
          .onClick(() => this.handleTare())
        Button(this.recording ? '结束录制' : '开始录制')
          .softBtn(this.recording ? this.t().okbg : this.t().card,
            this.recording ? this.t().ok : this.t().brand, this.t().line)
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
      .width('100%')
    }
    .width('100%').height('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 18 })
    .backgroundColor(this.t().bg)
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

  @Builder
  profileQuickEditPanel() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Column({ space: 2 }) {
          Text('水温 °C').fontSize(10.5).fontColor(this.t().muted)
          TextInput({ text: this.editTemp })
            .type(InputType.NUMBER_DECIMAL)
            .height(32).fontSize(13).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(7)
            .padding({ left: 8, right: 8 })
            .onChange((v: string) => { this.editTemp = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        Column({ space: 2 }) {
          Text('液重 g').fontSize(10.5).fontColor(this.t().muted)
          TextInput({ text: this.editWeight, placeholder: '留空不改' })
            .placeholderColor(this.t().faint)
            .type(InputType.NUMBER_DECIMAL)
            .height(32).fontSize(13).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(7)
            .padding({ left: 8, right: 8 })
            .onChange((v: string) => { this.editWeight = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        Column({ space: 2 }) {
          Text('预浸 s').fontSize(10.5).fontColor(this.t().muted)
          TextInput({ text: this.editPre })
            .type(InputType.NUMBER_DECIMAL)
            .height(32).fontSize(13).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(7)
            .padding({ left: 8, right: 8 })
            .onChange((v: string) => { this.editPre = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Row({ space: 6 }) {
        Button(this.editBusy ? '写入中…' : '写入机内方案')
          .height(30).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(15)
          .layoutWeight(1)
          .enabled(!this.editBusy && this.machineState === 0)
          .onClick(() => this.saveProfileEdit())
        Button('取消')
          .softBtn(this.t().field, this.t().muted, this.t().line)
          .height(30).fontSize(12)
          .onClick(() => { this.profileEditOpen = false; })
      }
      .width('100%')
    }
    .width('100%').padding(9)
    .backgroundColor(this.t().soft)
    .border({ width: 1, color: this.t().line })
    .borderRadius(10)
  }

  @Builder
  actionButtonsRow(compact: boolean) {
    Row({ space: compact ? 5 : 6 }) {
      Button(this.connected ? '断开' : '连接')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .height(compact ? 30 : 34)
        .fontSize(compact ? 11.5 : 12.5)
        .layoutWeight(1)
        .onClick(() => this.toggleConnect())
      Button('去皮')
        .softBtn(this.t().field, this.t().ink, this.t().line)
        .height(compact ? 30 : 34)
        .fontSize(compact ? 11.5 : 12.5)
        .width(compact ? 50 : 62)
        .enabled(this.connected || this.heldYield >= 0)
        .onClick(() => this.handleTare())
      Button(this.doseArmed ? '称豆中' : '称豆')
        .softBtn(this.doseArmed ? this.t().okbg : this.t().field,
          this.doseArmed ? this.t().ok : this.t().ink, this.t().line)
        .height(compact ? 30 : 34)
        .fontSize(compact ? 11.5 : 12.5)
        .layoutWeight(1)
        .enabled(this.connected && this.scaleConnected && !this.recording)
        .onClick(() => this.toggleDose())
      Button(this.recording ? '结束' : '录制')
        .softBtn(this.recording ? this.t().okbg : this.t().field,
          this.recording ? this.t().ok : this.t().ink, this.t().line)
        .height(compact ? 30 : 34)
        .fontSize(compact ? 11.5 : 12.5)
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
    .width('100%')
  }

  @Builder
  liveCurveBlock(canvasH: number) {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Canvas(this.canvasCtx)
          .width('100%')
          .height(canvasH)
          .onReady(() => {
            this.canvasReady = true;
            this.redrawLiveCanvas();
          })
        if (this.standbyPlan() !== null && this.showTarget) {
          Text(`预设预览 · ${(this.standbyPlan() as MachineProfilePlan).totalSec}s`)
            .fontSize(10).fontColor(this.t().muted)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(this.t().soft)
            .borderRadius(6)
            .position({ x: 6, y: 6 })
        }
        if (!this.hasCurveData && this.standbyPlan() === null) {
          Text(this.connected ? '等待实时曲线数据…' : '连接咖啡机后自动绘制实时曲线')
            .tinyText(this.t().faint)
        }
      }
      .width('100%').height(canvasH)
      .backgroundColor(this.t().field).borderRadius(10)
      .border({ width: 1, color: this.t().line })
      .onAreaChange((_old: Area, next: Area) => {
        const nw: number = typeof next.width === 'number' ? next.width : 0;
        if (nw > 40 && Math.abs(nw - this.liveCanvasW) > 2) {
          this.liveCanvasW = nw;
          this.redrawLiveCanvas();
        }
      })
      .onClick(() => {
        if (this.connected) {
          this.liveFsOpen = true;
        }
      })

      this.legendToggleRow(true)
    }
    .width('100%')
    .bindContentCover($$this.liveFsOpen, this.liveFsBuilder(), {
      modalTransition: ModalTransition.NONE,
      onDisappear: () => {
        this.liveFsOpen = false;
        this.fsCanvasReady = false;
      }
    })
  }

  @Builder
  precisionDialWidget() {
    Stack({ alignContent: Alignment.Center }) {
      Canvas(this.dialCanvasCtx)
        .width(224).height(224)
        .onReady(() => {
          this.dialCanvasReady = true;
          this.drawDial();
        })

      // 中心计时器（对应原型 .center）
      Column({ space: 1 }) {
        Text(this.stateLabel())
          .fontSize(10.5).fontWeight(FontWeight.Medium)
          .fontColor(this.active ? this.t().brand : (this.connected ? this.t().ok : this.t().muted))
          .maxLines(1)
        Row({ space: 2 }) {
          Text((this.elapsedMs / 1000).toFixed(1))
            .fontSize(26).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('s').fontSize(11).fontColor(this.t().muted).margin({ top: 8 })
        }
      }
      .alignItems(HorizontalAlign.Center)

      // 左上：压力
      Column({ space: 1 }) {
        Text('压力').fontSize(9.5).fontColor(this.t().muted)
        Row({ space: 2 }) {
          Text(this.connected ? this.pressure.toFixed(1) : '--')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('bar').fontSize(9).fontColor(this.t().faint).margin({ top: 4 })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .position({ x: 38, y: 36 })

      // 右上：液重 / 称豆
      Column({ space: 1 }) {
        Text(this.doseArmed ? '称豆' : '液重').fontSize(9.5).fontColor(this.t().muted)
        Row({ space: 2 }) {
          Text(this.displayYieldValue())
            .fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor(this.heldYield >= 0 && !this.recording ? this.t().coffee : this.t().ink)
          Text('g').fontSize(9).fontColor(this.t().faint).margin({ top: 4 })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .position({ x: 132, y: 36 })

      // 左下：流量（冰蓝色）
      Column({ space: 1 }) {
        Text('流量').fontSize(9.5).fontColor(this.t().muted)
        Row({ space: 2 }) {
          Text(this.connected ? this.flow.toFixed(1) : '--')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
          Text('ml/s').fontSize(9).fontColor(this.t().faint).margin({ top: 4 })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .position({ x: 34, y: 146 })

      // 右下：萃取温度
      Column({ space: 1 }) {
        Text('萃取温度').fontSize(9.5).fontColor(this.t().muted)
        Row({ space: 2 }) {
          Text(this.connected && this.groupTemp > 0 ? `${this.groupTemp}` : '--')
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('°C').fontSize(9).fontColor(this.t().faint).margin({ top: 4 })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .position({ x: 130, y: 146 })
    }
    .width(224).height(224)
  }

  build() {
    Column() {
      if (this.faultCode > 0) {
        Text(`⚠ 机器告警：${faultText(this.faultCode)}`)
          .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.t().danger)
          .width('100%').padding(8)
          .backgroundColor(this.t().warnbg)
          .border({ width: 1, color: this.t().danger })
          .borderRadius(8).margin({ bottom: 8 })
      }

      if (this.machineHost.trim() === '') {
        Row() {
          Row({ space: 6 }) {
            Row().width(8).height(8).borderRadius(4).backgroundColor(this.t().faint)
            Text('咖啡机实时仪表盘').fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }
          Blank()
          Text('未配置 IP').fontSize(11.5).fontColor(this.t().muted)
        }.width('100%')
        Text('在「设置 → 咖啡机实时直连」填写咖啡机局域网 IP 后，可自动实时绘制并记录温度、压力与流量曲线。')
          .tinyText(this.t().muted).margin({ top: 6 })
        Button('去设置咖啡机 IP')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').margin({ top: 8 })
          .onClick(() => this.onOpenSettings())
      } else if (this.isWide) {
        // 展开态双栏仪表盘（参考 Oliware 原型：左环形精密表盘 + 右当前方案与实时曲线）
        Row({ space: 18 }) {
          Column({ space: 8 }) {
            this.precisionDialWidget()
            Row({ space: 6 }) {
              Text(`锅炉 ${this.connected && this.boilerTemp > 0 ? `${this.boilerTemp}°C` : '--'}${this.brewTarget > 0 ? `/${this.brewTarget}°` : ''}`)
                .fontSize(10.5).fontColor(this.t().muted)
              Text(`蒸汽 ${this.connected && this.steamTemp > 0 ? `${this.steamTemp}°C` : '--'}`)
                .fontSize(10.5).fontColor(this.t().muted)
              if (this.connected && (this.paddle > 0 || this.active)) {
                Text(`拨杆 ${this.paddle}%`).fontSize(10.5).fontColor(this.t().brand)
              }
            }
            .justifyContent(FlexAlign.Center)
            this.actionButtonsRow(true)
          }
          .width(248)
          .alignItems(HorizontalAlign.Center)

          Column({ space: 8 }) {
            Row() {
              Column({ space: 2 }) {
                Text('当前方案').fontSize(11).fontColor(this.t().muted)
                Text(this.profileName !== ''
                  ? dispProfileName(this.profileName, this.profileAliases)
                  : (this.connected ? '待机就绪' : '咖啡机未连接'))
                  .fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start).layoutWeight(1)

              if (this.connected) {
                Row({ space: 6 }) {
                  Button(this.steamEnabled ? `蒸汽开${this.steamLevel > 0 ? `·${this.steamLevel}档` : ''}` : '蒸汽关')
                    .softBtn(this.steamEnabled ? this.t().okbg : this.t().field,
                      this.steamEnabled ? this.t().ok : this.t().muted, this.t().line)
                    .height(30).fontSize(11.5)
                    .enabled(this.machineState === 0 && !this.steamBusy)
                    .onClick(() => this.handleToggleSteam())
                  if (this.profiles.length > 0) {
                    Button(this.profileEditOpen ? '收起调参' : '调参')
                      .softBtn(this.t().soft, this.t().brand, this.t().line)
                      .height(30).fontSize(11.5)
                      .enabled(this.machineState === 0)
                      .onClick(() => this.toggleProfileEdit())
                  }
                  if (this.profiles.length > 1) {
                    Select(this.profiles.map((p: OliwareProfileItem): SelectOption => {
                      return { value: dispProfileName(p.name, this.profileAliases) };
                    }))
                      .selected(Math.max(0, this.profiles.findIndex((p: OliwareProfileItem): boolean =>
                        (this.profileIdx >= 0 ? p.idx === this.profileIdx : p.name === this.profileName))))
                      .value('切换方案')
                      .enabled(this.machineState === 0 && !this.switchingProfile)
                      .height(30).font({ size: 11.5 }).fontColor(this.t().brand)
                      .onSelect((selIdx: number) => { this.handleSwitchProfile(selIdx); })
                  }
                }
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Bottom)

            if (this.connected && this.profileEditOpen) {
              this.profileQuickEditPanel()
            }

            Row() {
              Text('萃取曲线').fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(this.t().muted)
              Blank()
              Row({ space: 5 }) {
                Row()
                  .width(7).height(7).borderRadius(3.5)
                  .backgroundColor(this.connected ? (this.active ? this.t().brand : this.t().ok) : this.t().faint)
                Text(this.stateLabel())
                  .fontSize(11)
                  .fontColor(this.active ? this.t().brand : (this.connected ? this.t().ok : this.t().muted))
              }
            }
            .width('100%')

            this.liveCurveBlock(168)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else {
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

        Row() {
          Column({ space: 2 }) {
            Text('压力 bar').fontSize(10).fontColor(this.t().brand)
            Text(this.connected ? this.pressure.toFixed(1) : '--')
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }.layoutWeight(1).padding({ top: 9, bottom: 9 })
          Row().width(1).height(30).backgroundColor(this.t().line)
          Column({ space: 2 }) {
            Text('流速 ml/s').fontSize(10).fontColor(this.t().coffee)
            Text(this.connected ? this.flow.toFixed(1) : '--')
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
          }.layoutWeight(1).padding({ top: 9, bottom: 9 })
          Row().width(1).height(30).backgroundColor(this.t().line)
          Column({ space: 2 }) {
            Text(this.displayYieldLabel())
              .fontSize(10)
              .fontColor(this.heldYield >= 0 && !this.recording ? this.t().coffee : this.t().ok)
            Text(this.displayYieldValue())
              .fontSize(19).fontWeight(FontWeight.Bold)
              .fontColor(this.heldYield >= 0 && !this.recording ? this.t().coffee : this.t().ink)
          }.layoutWeight(1).padding({ top: 9, bottom: 9 })
          Row().width(1).height(30).backgroundColor(this.t().line)
          Column({ space: 2 }) {
            Text('冲煮头 °C').fontSize(10).fontColor('#D4882A')
            Text(this.connected && this.groupTemp > 0 ? `${this.groupTemp}` : '--')
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }.layoutWeight(1).padding({ top: 9, bottom: 9 })
        }
        .width('100%')
        .backgroundColor(this.t().field)
        .border({ width: 1, color: this.t().line })
        .borderRadius(14)
        .margin({ top: 10 })

        Row() {
          Text(`锅炉 ${this.connected && this.boilerTemp > 0 ? `${this.boilerTemp}°C` : '--'}`).tinyText(this.t().muted)
          if (this.brewTarget > 0) {
            Text(` / 设 ${this.brewTarget}°C`).tinyText(this.t().faint)
          }
          Text(` · 蒸汽 ${this.connected && this.steamTemp > 0 ? `${this.steamTemp}°C` : '--'}`).tinyText(this.t().muted)
          if (this.connected && (this.paddle > 0 || this.active)) {
            Text(` · 拨杆 ${this.paddle}%`).tinyText(this.t().brand)
          }
          Blank()
          Text(`计时 ${(this.elapsedMs / 1000).toFixed(1)}s`).tinyText(this.t().muted)
        }
        .width('100%').margin({ top: 6 })

        if (this.connected) {
          Row({ space: 6 }) {
            Button(this.steamEnabled ? `蒸汽开${this.steamLevel > 0 ? `·${this.steamLevel}档` : ''}` : '蒸汽关')
              .softBtn(this.steamEnabled ? this.t().okbg : this.t().field,
                this.steamEnabled ? this.t().ok : this.t().muted, this.t().line)
              .height(30).fontSize(11.5)
              .enabled(this.machineState === 0 && !this.steamBusy)
              .onClick(() => this.handleToggleSteam())
            if (this.profiles.length > 0) {
              Button(this.profileEditOpen ? '收起' : '调参')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .height(30).fontSize(11.5)
                .enabled(this.machineState === 0)
                .onClick(() => this.toggleProfileEdit())
            }
            if (this.profiles.length > 1) {
              Select(this.profiles.map((p: OliwareProfileItem): SelectOption => {
                return { value: dispProfileName(p.name, this.profileAliases) };
              }))
                .selected(Math.max(0, this.profiles.findIndex((p: OliwareProfileItem): boolean =>
                  (this.profileIdx >= 0 ? p.idx === this.profileIdx : p.name === this.profileName))))
                .value(this.profileName !== ''
                  ? dispProfileName(this.profileName, this.profileAliases)
                  : dispProfileName(this.profiles[0].name, this.profileAliases))
                .enabled(this.machineState === 0 && !this.switchingProfile)
                .height(30).font({ size: 12 }).fontColor(this.t().brand)
                .layoutWeight(1)
                .onSelect((selIdx: number) => { this.handleSwitchProfile(selIdx); })
            }
          }
          .width('100%').margin({ top: 6 })
        }

        if (this.connected && this.profileEditOpen) {
          Column() {
            this.profileQuickEditPanel()
          }
          .width('100%').margin({ top: 6 })
        }

        Column() {
          this.liveCurveBlock(124)
        }
        .width('100%').margin({ top: 8 })

        Column() {
          this.actionButtonsRow(false)
        }
        .width('100%').margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(this.isWide ? 16 : 14)
    .backgroundColor(this.t().card)
    .borderRadius(16)
    .border({ width: 1, color: this.t().line })
    .margin({ bottom: 10 })
  }
}

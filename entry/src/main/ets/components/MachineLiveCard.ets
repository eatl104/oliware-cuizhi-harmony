/**
 * 咖啡机局域网实时遥测卡片（WebSocket 只读直连）：
 * 展示实时三路温度（冲煮头/锅炉/蒸汽）、压力 bar、流速 ml/s、当前方案名、故障/补水状态，
 * 支持萃取结束后保留液重（直至下次萃取开始或手动去皮），并在萃取结束时自动回填「记一杯」表单。
 */
import { vibrator } from '@kit.SensorServiceKit';
import {
  fetchOliwareProfiles, OliwareClient, OliwareFrame,
  setOliwareSteam, switchOliwareProfile, triggerOliwareTare
} from '../data/OliwareClient';
import { ProfileEditorSheet } from './ProfileEditorSheet';
import { OliwareProfileItem, ScreenProfile, ScreenSample, Theme, themeOf } from '../model/Model';
import {
  buildMachineProfilePlan, dispProfileName, faultText, MachineProfilePlan, TargetCurvePt
} from '../model/Logic';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(12)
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
export struct MachineLiveCard {
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 280;
  @Prop @Watch('onHostChanged') machineHost: string = '';
  @Prop profileAliases: Record<string, string> = {};
  @Prop @Watch('onDesiredProfileChanged') desiredProfileName: string = '';
  @Prop @Watch('onDesiredProfileChanged') desiredProfileRev: number = 0;
  @StorageProp('oliwareProfileReloadRev') @Watch('onExternalProfileReload') externalReloadRev: number = 0;
  @StorageProp('foldRev') @Watch('onFoldRevChanged') foldRev: number = 0;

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
  @State tarePending: boolean = false;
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
  private tareTimer: number = -1;
  private tareZeroHits: number = 0;
  private tareAwaitingConfirm: boolean = false;
  private recSamples: ScreenSample[] = [];
  private previewSamples: ScreenSample[] = [];
  private previewStartMs: number = 0;
  private recStartWallMs: number = 0;
  private recPeakWeight: number = 0;
  private recStartW: number = 0;
  private recLastRawW: number = 0;
  private recPress05Ms: number = -1;
  private recScaleSeen: boolean = false;
  private recProfileName: string = '';
  private recBrewTarget: number = 0;
  private recBrewEndMs: number = 0;
  private recPumpStopWeight: number = 0;
  private dripSettling: boolean = false;
  private dripSettleEndMs: number = 0;
  private dripLastGainMs: number = 0;
  private dripFallbackTimer: number = -1;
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
      } else {
        this.resetTarePending();
        AppStorage.setOrCreate<number>('oliwareMachineState', 0);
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
    if (this.dripFallbackTimer !== -1) {
      clearTimeout(this.dripFallbackTimer);
      this.dripFallbackTimer = -1;
    }
    if (this.profileReloadTimer !== -1) {
      clearTimeout(this.profileReloadTimer);
      this.profileReloadTimer = -1;
    }
    this.resetTarePending();
    AppStorage.setOrCreate<number>('oliwareMachineState', 0);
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

  private onExternalProfileReload(): void {
    if (this.externalReloadRev > 0 && this.connected) {
      this.forceNextSyncExplicit = true;
      this.loadMachineProfiles();
    }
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

  private busyStateHint(action: string): string {
    if (this.machineState === 1 || this.machineState === 2) {
      return `萃取进行中，请等待待机后再${action}`;
    }
    if (this.machineState === 3) {
      return `萃取收尾中，请等待待机后再${action}`;
    }
    if (this.machineState === 4) {
      return `热水放水中，请等待待机后再${action}`;
    }
    if (this.machineState === 5) {
      return `冲洗水路中，请等待待机后再${action}`;
    }
    return `请等待咖啡机待机后再${action}`;
  }

  private async handleSwitchProfile(selIdx: number): Promise<void> {
    if (selIdx < 0 || selIdx >= this.profiles.length || this.switchingProfile) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast(this.busyStateHint('切换方案'));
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

  private resetTarePending(): void {
    if (this.tareTimer !== -1) {
      clearTimeout(this.tareTimer);
      this.tareTimer = -1;
    }
    this.tarePending = false;
    this.tareAwaitingConfirm = false;
    this.tareZeroHits = 0;
  }

  private async handleTare(): Promise<void> {
    if (!this.connected) {
      if (this.heldYield >= 0) {
        this.heldYield = -1;
        this.onToast('已清空保留液重');
      } else {
        this.onToast('请先连接咖啡机');
      }
      return;
    }
    if (this.tarePending) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast(this.busyStateHint('去皮'));
      return;
    }
    if (!this.scaleConnected) {
      this.onToast('请先确认蓝牙秤已连接');
      return;
    }
    this.heldYield = -1;
    this.tarePending = true;
    this.tareAwaitingConfirm = false;
    this.tareZeroHits = 0;
    const ok: boolean = await triggerOliwareTare(this.machineHost);
    if (!this.tarePending || !this.connected) {
      this.resetTarePending();
      return;
    }
    if (ok) {
      this.tareAwaitingConfirm = true;
      this.tareZeroHits = 0;
      this.tareTimer = setTimeout(() => {
        this.tareTimer = -1;
        if (this.tareAwaitingConfirm) {
          this.resetTarePending();
          this.onToast('已发送去皮但未检测到归零，请重试');
        }
      }, 3000);
      this.onToast('去皮中，等待归零确认…');
    } else {
      this.resetTarePending();
      this.onToast('去皮失败，请确认蓝牙秤已连接且机器待机');
    }
  }

  private async handleToggleSteam(): Promise<void> {
    if (!this.connected || this.steamBusy) {
      return;
    }
    if (this.machineState !== 0) {
      this.onToast(this.busyStateHint('开关蒸汽'));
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
    if (this.machineState !== 0) {
      this.onToast(this.busyStateHint('在线调参'));
      return;
    }
    const cur: OliwareProfileItem | null = this.resolveActiveProfile();
    if (cur === null) {
      this.onToast('暂未获取到当前机内方案');
      return;
    }
    this.profileEditOpen = true;
  }

  private handleProfileEditorSaved(selectIdx: number, toastMsg: string): void {
    this.profileEditOpen = false;
    this.hapticTap(30);
    this.onToast(toastMsg);
    if (this.profileReloadTimer !== -1) {
      clearTimeout(this.profileReloadTimer);
    }
    this.forceNextSyncExplicit = true;
    this.profileReloadTimer = setTimeout(async () => {
      this.profileReloadTimer = -1;
      this.lastSyncedKey = '';
      if (selectIdx >= 0 && selectIdx !== this.profileIdx) {
        if (this.connected && this.machineState === 0) {
          const swOk: boolean = await switchOliwareProfile(this.machineHost, selectIdx);
          if (!swOk) {
            this.onToast('方案已保存，但自动切换未生效，请手动切换');
          }
        }
      }
      this.loadMachineProfiles();
    }, 450);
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
    if (this.dripFallbackTimer !== -1) {
      clearTimeout(this.dripFallbackTimer);
      this.dripFallbackTimer = -1;
    }
    this.dripSettling = false;
    this.dripSettleEndMs = 0;
    this.dripLastGainMs = 0;
    this.recBrewEndMs = 0;
    this.recPumpStopWeight = 0;
    this.doseArmed = false;
    this.doseStableAt = 0;
    this.heldYield = -1;
    this.manualRec = manual;
    this.recording = true;
    this.recSamples = [];
    this.hasCurveData = false;
    this.recStartWallMs = Date.now();
    this.recPeakWeight = 0;
    this.recStartW = 0;
    this.recLastRawW = 0;
    this.recPress05Ms = -1;
    this.recScaleSeen = false;
    this.recProfileName = this.profileName;
    this.recBrewTarget = this.brewTarget;
    this.lastUiFlushMs = 0;
    this.redrawLiveCanvas();
  }

  private finishRecording(): void {
    if (!this.recording) {
      return;
    }
    if (this.dripFallbackTimer !== -1) {
      clearTimeout(this.dripFallbackTimer);
      this.dripFallbackTimer = -1;
    }
    this.dripSettling = false;
    this.recording = false;
    this.manualRec = false;
    this.lastUiFlushMs = 0;
    const list: ScreenSample[] = this.recSamples;
    if (list.length < 3) {
      return;
    }
    // 萃取时长冻结在停泵瞬间，避免把停泵后 2-3s 滴漏结算窗口计入萃取时长
    const lastMs: number = this.recBrewEndMs > 0 ? this.recBrewEndMs : list[list.length - 1].ms;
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
    // 将停泵余液结算后的最终克重同步到曲线末点，确保曲线终值与表单/蓝牙秤一致
    if (yieldG > 0 && list.length > 0) {
      const tail: ScreenSample = list[list.length - 1];
      if (tail.weight === undefined || yieldG > tail.weight) {
        tail.weight = yieldG;
      }
    }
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

  private showPaddle(): boolean {
    return this.connected && (this.isBrewState(this.machineState) || this.paddle >= 5);
  }

  private handleFrame(f: OliwareFrame): void {
    // 去皮连续 2 帧归零回读校验（|w| <= 0.2 g），仅在 HTTP 请求确认发出后开始计数
    if (this.tareAwaitingConfirm) {
      if (f.scaleConnected && Math.abs(f.weight) <= 0.2) {
        this.tareZeroHits += 1;
        if (this.tareZeroHits >= 2) {
          this.resetTarePending();
          this.hapticTap(30);
          this.onToast('蓝牙秤已归零');
        }
      } else {
        this.tareZeroHits = 0;
      }
    }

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
        // 若上一杯仍在余液结算窗口内，先立刻结算上一杯再开新杯
        if (this.recording && this.dripSettling) {
          this.finishRecording();
        }
        this.hapticTap(30);
        this.startRecording(false);
      } else if (!nowBrew && wasBrew && this.recording && !this.dripSettling) {
        // 冻结萃取时长为停泵瞬间；若连了蓝牙秤，开启 1.5s 稳定 / 最长 3.5s 的停泵余液结算窗口
        this.recBrewEndMs = this.recSamples.length > 0
          ? this.recSamples[this.recSamples.length - 1].ms
          : Math.max(0, Date.now() - this.recStartWallMs);
        this.recPumpStopWeight = this.recPeakWeight;
        if (f.scaleConnected) {
          const nowMs: number = Date.now();
          this.dripSettling = true;
          this.dripSettleEndMs = nowMs + 3500;
          this.dripLastGainMs = nowMs;
          if (this.recPeakWeight > 0) {
            this.heldYield = this.recPeakWeight;
          }
          if (this.dripFallbackTimer !== -1) {
            clearTimeout(this.dripFallbackTimer);
          }
          this.dripFallbackTimer = setTimeout(() => {
            this.dripFallbackTimer = -1;
            if (this.recording && this.dripSettling) {
              this.finishRecording();
            }
          }, 3800);
        } else {
          this.finishRecording();
        }
      }
    }

    // 停泵余液结算窗口：持续吸收滴入杯中的余液（不增加萃取时长），稳定 1.5s / 满 3.5s / 拿杯即结算
    // 增加异常毛重/跳变保护：单帧涨幅 ≤ 8g、相对停泵瞬间总增幅 ≤ 12g、绝对值 ≤ 150g，防止如 30g→220.6g 垂直尖峰
    if (this.recording && this.dripSettling) {
      const nowMs: number = Date.now();
      const maxAllowedDrip: number = this.recPumpStopWeight >= 5
        ? Math.min(150, this.recPumpStopWeight + 12)
        : 150;
      let cupLifted: boolean = false;
      if (f.scaleConnected) {
        const netW: number = Math.round(Math.max(0, f.weight - this.recStartW) * 10) / 10;
        if (this.recPeakWeight >= 3.0 && netW < this.recPeakWeight - 2.0) {
          cupLifted = true;
        } else if (netW >= this.recPeakWeight + 0.1 && netW <= maxAllowedDrip && (netW - this.recPeakWeight) <= 8.0) {
          this.recPeakWeight = netW;
          this.dripLastGainMs = nowMs;
          this.heldYield = netW;
        }
      }
      if (f.lastShotWeight !== undefined) {
        const lsw: number = Math.round(f.lastShotWeight * 10) / 10;
        if (lsw > this.recPeakWeight && lsw <= maxAllowedDrip && (lsw - this.recPeakWeight) <= 8.0) {
          this.recPeakWeight = lsw;
          this.dripLastGainMs = nowMs;
          this.heldYield = lsw;
        }
      }
      if (cupLifted || (nowMs - this.dripLastGainMs >= 1500) || nowMs >= this.dripSettleEndMs) {
        this.finishRecording();
      }
    }

    if (f.state === 3 && !this.recording) {
      if (f.lastShotWeight !== undefined) {
        const lsw: number = Math.round(f.lastShotWeight * 10) / 10;
        const withinGuard: boolean = lsw > 0 && lsw <= 150 && (this.heldYield <= 0 || (lsw - this.heldYield) <= 12.0);
        if (withinGuard && lsw > this.heldYield) {
          this.heldYield = lsw;
        }
      } else if (this.prevState !== 3 && this.heldYield < 0 && f.scaleConnected) {
        const w: number = Math.max(0, Math.round(f.weight * 10) / 10);
        if (w <= 150) {
          this.heldYield = w;
        }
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

    const sampleMs: number = this.recording
      ? (f.elapsedMs > 0 ? f.elapsedMs : Math.max(0, Date.now() - this.recStartWallMs))
      : (this.previewStartMs > 0 ? Math.max(0, Date.now() - this.previewStartMs) : 0);

    let netWeight: number | undefined = f.scaleConnected ? Math.round(Math.max(0, f.weight) * 10) / 10 : undefined;
    if (this.recording) {
      if (this.recPress05Ms < 0 && f.pressure >= 0.5) {
        this.recPress05Ms = sampleMs;
      }
      const inCupGrace: boolean = (sampleMs <= 8000) && (this.recPress05Ms < 0 || sampleMs <= this.recPress05Ms + 1000);
      if (f.scaleConnected) {
        const rawW: number = f.weight;
        if (!this.recScaleSeen) {
          this.recScaleSeen = true;
          this.recStartW = rawW;
          this.recLastRawW = rawW;
        } else if (inCupGrace) {
          const cupMoved: boolean = (this.recPress05Ms < 0) ||
            (Math.abs(rawW - this.recLastRawW) >= 2.0) ||
            (rawW < this.recStartW - 0.3) ||
            ((this.recStartW - rawW) >= 2.0 && Math.abs(rawW) <= 1.5);
          if (cupMoved) {
            this.recStartW = rawW;
            this.recPeakWeight = 0;
            this.recSamples.forEach((s: ScreenSample) => {
              if (s.weight !== undefined) {
                s.weight = 0;
              }
            });
          }
        }
        this.recLastRawW = rawW;
        netWeight = Math.round(Math.max(0, rawW - this.recStartW) * 10) / 10;
      }
    }

    const sample: ScreenSample = {
      ms: sampleMs,
      pressure: Math.round(f.pressure * 100) / 100,
      flow: Math.round(f.flow * 100) / 100,
      weight: netWeight,
      groupTemp: f.groupTemp > 0 ? f.groupTemp : undefined,
      boilerTemp: f.boilerTemp > 0 ? f.boilerTemp : undefined,
      steamTemp: f.steamTemp > 0 ? f.steamTemp : undefined,
      state: f.state,
      targetPressure: f.targetMode === 0 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined,
      targetFlow: f.targetMode === 1 && f.targetVal > 0 ? Math.round(f.targetVal * 100) / 100 : undefined
    };

    if (this.recording && !this.dripSettling) {
      if (netWeight !== undefined && netWeight > this.recPeakWeight) {
        this.recPeakWeight = netWeight;
      }
      this.recSamples.push(sample);
      if (this.recSamples.length > 600) {
        this.recSamples.shift();
      }
    } else if (!this.recording) {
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
    AppStorage.setOrCreate<number>('oliwareMachineState', f.state);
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
    const rawDispW: number = (this.recording && f.scaleConnected && this.recScaleSeen)
      ? Math.max(0, f.weight - this.recStartW)
      : f.weight;
    const w1: number = Math.round(rawDispW * 10) / 10;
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
    const padRound: number = Math.max(0, Math.min(100, Math.round(f.paddle)));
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
    const w: number = 210;
    const h: number = 184;
    const cx: number = 105;
    const cy: number = 109;
    ctx.clearRect(0, 0, w, h);

    // 严格 1:1 复刻原型 precisionDialSVG：240° 扫角（150° → 390°）
    const startAng: number = Math.PI * (150 / 180);
    const sweepAng: number = Math.PI * (240 / 180);
    const endAng: number = startAng + sweepAng;

    // 1. 外环：压力弧轨（r=78, lineWidth=11, 0–12 bar，渐变 #C89B4F → #9A6D25）
    const rOuter: number = 78;
    ctx.lineCap = 'round';
    ctx.lineWidth = 11;
    ctx.strokeStyle = '#EAE4D8';
    ctx.beginPath();
    ctx.arc(cx, cy, rOuter, startAng, endAng, false);
    ctx.stroke();

    const pRatio: number = Math.max(0, Math.min(1, (this.connected ? this.pressure : 0) / 12));
    if (pRatio > 0.005) {
      const pGrad: CanvasGradient = ctx.createLinearGradient(cx - rOuter, cy + rOuter, cx + rOuter, cy - rOuter);
      pGrad.addColorStop(0, '#C89B4F');
      pGrad.addColorStop(1, '#9A6D25');
      ctx.strokeStyle = pGrad;
      ctx.beginPath();
      ctx.arc(cx, cy, rOuter, startAng, startAng + sweepAng * pRatio, false);
      ctx.stroke();
    }

    // 2. 内环：流速弧轨（r=61, lineWidth=7, 0–6 ml/s，饱和蓝 #2684AB）
    const rInner: number = 61;
    ctx.lineWidth = 7;
    ctx.strokeStyle = '#EAF2F6';
    ctx.beginPath();
    ctx.arc(cx, cy, rInner, startAng, endAng, false);
    ctx.stroke();

    const fRatio: number = Math.max(0, Math.min(1, (this.connected ? this.flow : 0) / 6));
    if (fRatio > 0.005) {
      ctx.strokeStyle = '#2684AB';
      ctx.beginPath();
      ctx.arc(cx, cy, rInner, startAng, startAng + sweepAng * fRatio, false);
      ctx.stroke();
    }

    // 3. 刻度标注：0 / 6 bar / 12（严格对齐原型坐标）
    ctx.fillStyle = '#9C958B';
    ctx.font = '9vp sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText('6 bar', cx, 18);
    ctx.fillText('0', 27, 160);
    ctx.fillText('12', 183, 160);
  }

  private onFoldRevChanged(): void {
    this.redrawLiveCanvas();
  }

  private redrawLiveCanvas(): void {
    if (this.canvasReady) {
      const cw: number = this.liveCanvasW > 40 ? this.liveCanvasW : this.chartWidth;
      const ch: number = this.isWide ? 152 : 124;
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
        .fontSize(11).fontColor('#B6873C')
        .opacity(this.showPressure ? 1 : 0.32)
        .onClick(() => { this.showPressure = !this.showPressure; this.redrawLiveCanvas(); })
      Text('━ 流量')
        .fontSize(11).fontColor('#2684AB')
        .opacity(this.showFlow ? 1 : 0.32)
        .onClick(() => { this.showFlow = !this.showFlow; this.redrawLiveCanvas(); })
      Text('━ 温度')
        .fontSize(11).fontColor('#D4882A')
        .opacity(this.showTemp ? 1 : 0.32)
        .onClick(() => { this.showTemp = !this.showTemp; this.redrawLiveCanvas(); })
      Text('┅ 目标')
        .fontSize(11).fontColor(this.t().muted)
        .opacity(this.showTarget ? 1 : 0.32)
        .onClick(() => { this.showTarget = !this.showTarget; this.redrawLiveCanvas(); })
      Blank()
      if (this.recording) {
        Text('● 录制中').fontSize(11).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
      }
      if (showFullscreenBtn && this.isWide) {
        Text('⛶ 全屏')
          .fontSize(11).fontColor(this.t().brand)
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
              .fontSize(12).fontColor(this.t().brand)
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
          Text('压力 bar').fontSize(11).fontColor(this.t().brand)
          Text(this.connected ? this.pressure.toFixed(1) : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text('流速 ml/s').fontSize(11).fontColor(this.t().coffee)
          Text(this.connected ? this.flow.toFixed(1) : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text(this.displayYieldLabel()).fontSize(11).fontColor(this.t().ok)
          Text(this.displayYieldValue())
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text('冲煮头 °C').fontSize(11).fontColor('#D99B26')
          Text(this.connected && this.groupTemp > 0 ? `${this.groupTemp}` : '--')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        }.layoutWeight(1).padding(8).backgroundColor(this.t().card).borderRadius(8)
        Column() {
          Text(this.paddle >= 5 ? '拨杆 %' : '计时 s').fontSize(11).fontColor(this.t().muted)
          Text(this.paddle >= 5 ? `${this.paddle}%` : `${(this.elapsedMs / 1000).toFixed(1)}`)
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
        Button(this.tarePending ? '去皮中…' : '去皮')
          .softBtn(this.t().card, this.t().ink, this.t().line)
          .layoutWeight(1)
          .enabled((this.connected || this.heldYield >= 0) && !this.tarePending)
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

  private estimatedBrewTemp(): number {
    return this.groupTemp >= 60 ? (this.groupTemp - 4) : this.groupTemp;
  }

  @Builder
  profileEditorSheetBuilder() {
    ProfileEditorSheet({
      themeName: this.themeName,
      machineHost: this.machineHost,
      machineState: this.machineState,
      profile: this.resolveActiveProfile(),
      fallbackTemp: this.brewTarget > 0 ? this.brewTarget : 93,
      onClose: () => { this.profileEditOpen = false; },
      onSaved: (selectIdx: number, toastMsg: string) => {
        this.handleProfileEditorSaved(selectIdx, toastMsg);
      },
      onToast: (msg: string) => { this.onToast(msg); }
    })
  }

  @Builder
  actionButtonsRow(compact: boolean) {
    Row({ space: compact ? 5 : 6 }) {
      Button(this.connected ? '断开' : '连接')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .height(compact ? 32 : 36)
        .fontSize(compact ? 11.5 : 12.5)
        .padding({ left: 4, right: 4 })
        .layoutWeight(1)
        .onClick(() => this.toggleConnect())
      Button(this.tarePending ? '去皮中' : '去皮')
        .softBtn(this.t().field, this.t().ink, this.t().line)
        .height(compact ? 32 : 36)
        .fontSize(compact ? 11.5 : 12.5)
        .padding({ left: 4, right: 4 })
        .layoutWeight(1)
        .enabled((this.connected || this.heldYield >= 0) && !this.tarePending)
        .onClick(() => this.handleTare())
      Button(this.doseArmed ? '称豆中' : '称豆')
        .softBtn(this.doseArmed ? this.t().okbg : this.t().field,
          this.doseArmed ? this.t().ok : this.t().ink, this.t().line)
        .height(compact ? 32 : 36)
        .fontSize(compact ? 11.5 : 12.5)
        .padding({ left: 4, right: 4 })
        .layoutWeight(1)
        .enabled(this.connected && this.scaleConnected && !this.recording)
        .onClick(() => this.toggleDose())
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
    Stack({ alignContent: Alignment.Top }) {
      Canvas(this.dialCanvasCtx)
        .width(210).height(184)
        .onReady(() => {
          this.dialCanvasReady = true;
          this.drawDial();
        })

      // 中心主读数 + 底部胶囊（严格 1:1 复刻原型字号与配色）
      Column({ space: 1 }) {
        Text('压力 PRESSURE')
          .fontSize(9.5).fontWeight(FontWeight.Medium).fontColor('#9C7029').letterSpacing(0.4)
          .maxLines(1)
        Text(this.connected ? this.pressure.toFixed(1) : '--')
          .fontSize(34).fontWeight(FontWeight.Bold).fontColor('#1F1C18')
          .lineHeight(37)
        Text(this.active
          ? `bar · ${(this.elapsedMs / 1000).toFixed(1)}s`
          : (this.connected
            ? (this.brewTarget > 0 ? `bar · 设 ${this.brewTarget}°C` : 'bar · 待机')
            : 'bar · 未连接'))
          .fontSize(10.5).fontColor('#6E685F').maxLines(1)

        Text(`${this.connected ? this.flow.toFixed(1) : '--'} ml/s · ${this.displayYieldValue()} g`)
          .fontSize(10).fontWeight(FontWeight.Bold).fontColor('#2684AB')
          .height(24).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
          .backgroundColor('#F3EFE7')
          .border({ width: 1, color: '#E6E0D5' })
          .borderRadius(12)
          .margin({ top: 10 })
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Center)
      .margin({ top: 76 })
    }
    .width(210).height(184)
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
            Text('咖啡机实时仪表盘').fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          }
          Blank()
          Text('未配置 IP').fontSize(12).fontColor(this.t().muted)
        }.width('100%')
        Text('在「设置 → 咖啡机实时直连」填写咖啡机局域网 IP 后，可自动实时绘制并记录温度、压力与流量曲线。')
          .tinyText(this.t().muted).margin({ top: 6 })
        Button('去设置咖啡机 IP')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').margin({ top: 8 })
          .onClick(() => this.onOpenSettings())
      } else if (this.isWide) {
        // 展开态双栏仪表盘：左 46% 环形仪表盘 + 右 54% 方案与实时曲线，竖向中缝严格对齐下方双栏卡片
        Row({ space: 22 }) {
          Column({ space: 8 }) {
            this.precisionDialWidget()
            Text(`冲煮头 ${this.connected && this.groupTemp > 0 ? `${this.groupTemp}°C` : '--'} · 锅炉 ${this.connected && this.boilerTemp > 0 ? `${this.boilerTemp}°C` : '--'} · 蒸汽 ${this.connected && this.steamTemp > 0 ? `${this.steamTemp}°C` : '--'}${this.showPaddle() ? ` · 拨杆 ${this.paddle}%` : ''}`)
              .fontSize(10.5).fontColor(this.t().muted).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            this.actionButtonsRow(true)
          }
          .width('46%')
          .alignItems(HorizontalAlign.Center)

          Column({ space: 6 }) {
            Row({ space: 8 }) {
              Column({ space: 1 }) {
                Text('当前方案').fontSize(10.5).fontColor(this.t().muted)
                Text(this.profileName !== ''
                  ? dispProfileName(this.profileName, this.profileAliases)
                  : (this.connected ? '待机就绪' : '咖啡机未连接'))
                  .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start).layoutWeight(1)

              Row({ space: 5 }) {
                Row()
                  .width(7).height(7).borderRadius(3.5)
                  .backgroundColor(this.connected ? (this.active ? this.t().brand : this.t().ok) : this.t().faint)
                Text(`${this.active ? '萃取中' : (this.connected ? '已连接' : '未连接')} · ${(this.elapsedMs / 1000).toFixed(1)}s`)
                  .fontSize(11)
                  .fontColor(this.active ? this.t().brand : (this.connected ? this.t().ok : this.t().muted))
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Bottom)

            if (this.connected) {
              Row({ space: 6 }) {
                Button(this.steamEnabled ? `蒸汽开${this.steamLevel > 0 ? `·${this.steamLevel}档` : ''}` : '蒸汽关')
                  .softBtn(this.steamEnabled ? this.t().okbg : this.t().field,
                    this.steamEnabled ? this.t().ok : this.t().muted,
                    this.steamEnabled ? this.t().okline : this.t().line)
                  .width(78).height(30).fontSize(11.5).padding({ left: 4, right: 4 })
                  .border({ width: 1, color: this.steamEnabled ? this.t().okline : this.t().line, radius: 9 })
                  .borderRadius(9)
                  .enabled(this.machineState === 0 && !this.steamBusy)
                  .onClick(() => this.handleToggleSteam())
                if (this.profiles.length > 0) {
                  Button('在线调参')
                    .softBtn(this.t().soft, this.t().brand, this.t().line)
                    .height(30).fontSize(11.5).padding({ left: 11, right: 11 })
                    .border({ width: 1, color: this.t().line, radius: 9 })
                    .borderRadius(9)
                    .enabled(this.machineState === 0)
                    .onClick(() => this.toggleProfileEdit())
                }
                if (this.profiles.length > 1) {
                  Button('切换方案 ▾')
                    .softBtn(this.t().field, this.t().ink, this.t().line)
                    .height(30).fontSize(11.5).padding({ left: 11, right: 11 })
                    .border({ width: 1, color: this.t().line, radius: 9 })
                    .borderRadius(9)
                    .enabled(this.machineState === 0 && !this.switchingProfile)
                    .bindMenu(this.profiles.map((p: OliwareProfileItem, idx: number): MenuElement => {
                      return {
                        value: dispProfileName(p.name, this.profileAliases),
                        action: () => { this.handleSwitchProfile(idx); }
                      };
                    }))
                }
              }
              .width('100%')
            }

            this.liveCurveBlock(152)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else {
        Row({ space: 6 }) {
          Row({ space: 6 }) {
            Row()
              .width(8).height(8).borderRadius(4)
              .backgroundColor(this.connected ? (this.active ? this.t().brand : this.t().ok) : this.t().faint)
            Text('咖啡机实时曲线')
              .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .maxLines(1)
          }
          .layoutWeight(1)
          Text(`${(this.elapsedMs / 1000).toFixed(1)}s · ${this.stateLabel()}`)
            .fontSize(11.5)
            .fontColor(this.active ? this.t().brand : (this.connected ? this.t().ok : this.t().muted))
            .maxLines(1)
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

        if (this.connected) {
          Row() {
            Text(`锅炉 ${this.boilerTemp > 0 ? `${this.boilerTemp}°C` : '--'}`).tinyText(this.t().muted)
            if (this.brewTarget > 0) {
              Text(` / 设 ${this.brewTarget}°C`).tinyText(this.t().faint)
            }
            Text(` · 蒸汽 ${this.steamTemp > 0 ? `${this.steamTemp}°C` : '--'}`).tinyText(this.t().muted)
            if (this.showPaddle()) {
              Text(` · 拨杆 ${this.paddle}%`).tinyText(this.t().brand)
            }
          }
          .width('100%').margin({ top: 6 })
        }

        if (this.connected) {
          Row({ space: 6 }) {
            Button(this.steamEnabled ? `蒸汽开${this.steamLevel > 0 ? `·${this.steamLevel}档` : ''}` : '蒸汽关')
              .softBtn(this.steamEnabled ? this.t().okbg : this.t().field,
                this.steamEnabled ? this.t().ok : this.t().muted,
                this.steamEnabled ? this.t().okline : this.t().line)
              .width(78).height(32).fontSize(11.5).padding({ left: 4, right: 4 })
              .border({ width: 1, color: this.steamEnabled ? this.t().okline : this.t().line, radius: 9 })
              .borderRadius(9)
              .enabled(this.machineState === 0 && !this.steamBusy)
              .onClick(() => this.handleToggleSteam())
            if (this.profiles.length > 0) {
              Button('在线调参')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .height(32).fontSize(11.5).padding({ left: 10, right: 10 })
                .border({ width: 1, color: this.t().line, radius: 9 })
                .borderRadius(9)
                .enabled(this.machineState === 0)
                .onClick(() => this.toggleProfileEdit())
            }
            if (this.profiles.length > 1) {
              Button(`${this.profileName !== ''
                ? dispProfileName(this.profileName, this.profileAliases)
                : dispProfileName(this.profiles[0].name, this.profileAliases)} ▾`)
                .softBtn(this.t().field, this.t().ink, this.t().line)
                .height(32).fontSize(11.5).padding({ left: 8, right: 8 })
                .border({ width: 1, color: this.t().line, radius: 9 })
                .borderRadius(9)
                .layoutWeight(1)
                .enabled(this.machineState === 0 && !this.switchingProfile)
                .bindMenu(this.profiles.map((p: OliwareProfileItem, idx: number): MenuElement => {
                  return {
                    value: dispProfileName(p.name, this.profileAliases),
                    action: () => { this.handleSwitchProfile(idx); }
                  };
                }))
            }
          }
          .width('100%').margin({ top: 6 })
        }

        Column() {
          this.actionButtonsRow(true)
        }
        .width('100%').margin({ top: 6 })

        Column() {
          this.liveCurveBlock(124)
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
    .bindSheet($$this.profileEditOpen, this.profileEditorSheetBuilder(), {
      width: this.isWide ? 636 : '100%',
      height: this.isWide ? '89%' : SheetSize.LARGE,
      detents: [SheetSize.LARGE, SheetSize.MEDIUM],
      dragBar: true,
      showClose: false,
      backgroundColor: this.t().bg
    })
  }
}

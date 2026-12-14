/**
 * BOOKOO 咖啡秤（Themis Ultra / MINI）的蓝牙连接管理。
 * 界面只通过 ScaleHooks 收数据，不直接碰 BLE 细节。
 * 失败信息一律用一句中文交给界面，细节写 hilog。
 */
import { ble, access, constant } from '@kit.ConnectivityKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AutoEvent, BOOKOO_CMD_CHAR, BOOKOO_SERVICE, BOOKOO_WEIGHT_CHAR, MINI, cmdEnterReady,
  cmdExitReady, cmdFlowAuto, cmdResetTimer, cmdStopTimer, cmdTare, cmdTareAndStart, modelOf,
  parseAutoEvent, parseMeasurement, parsePowder, ScaleReading, ULTRA
} from '../model/Bookoo';

const TAG: string = 'BookooScale';
const DOMAIN: number = 0x0C0F;
const SEARCH_MS: number = 15000;

export const SCALE_IDLE: string = 'idle';
export const SCALE_REQUESTING: string = 'requesting';
export const SCALE_SCANNING: string = 'scanning';
export const SCALE_CONNECTING: string = 'connecting';
export const SCALE_READY: string = 'ready';
export const SCALE_ERROR: string = 'error';

export interface ScaleHooks {
  onReading: (r: ScaleReading) => void;
  onAuto: (e: AutoEvent) => void;
  onPowder: (grams: number) => void;
  onPhase: (phase: string, message: string) => void;
}

function errText(e: Object): string {
  const be = e as BusinessError;
  return `${be.code}: ${be.message}`;
}

function hexOf(u: Uint8Array): string {
  let s: string = '';
  for (let i = 0; i < u.length; i++) {
    const h: string = u[i].toString(16);
    s = s + (h.length < 2 ? '0' + h : h) + ' ';
  }
  return s.trim();
}

/** 扫描失败时给用户的一句话，按错误码区分；详细原因只进 hilog。 */
function scanFailText(e: Object): string {
  const be = e as BusinessError;
  if (be.code === 201) {
    return '蓝牙权限被拒，去系统设置里允许「附近设备」';
  }
  if (be.code === 2900003) {
    return '蓝牙没开，请先打开蓝牙';
  }
  if (be.code === 801) {
    return '这台设备不支持蓝牙扫描';
  }
  return '扫描蓝牙失败，再试一次';
}

export class BookooScale {
  private hooks: ScaleHooks;
  private ctx: common.UIAbilityContext;
  private client: ble.GattClientDevice | null = null;
  private weightChar: ble.BLECharacteristic | null = null;
  private cmdChar: ble.BLECharacteristic | null = null;
  private scanning: boolean = false;
  private connecting: boolean = false;
  private searchTimer: number = -1;
  private devName: string = '';
  private model: string = '';
  /** 主动关闭 GATT 时忽略随后到达的断连回调，避免把用户操作报成异常。 */
  private closing: boolean = false;
  private onFound = (devices: Array<ble.ScanResult>): void => {
    for (const d of devices) {
      const nm: string = (d.deviceName || '').toUpperCase();
      if (nm.includes('OOKOO_SC')) {
        this.openDevice(d);
        return;
      }
    }
    // 名字没广播出来时，退回按服务 UUID 认。
    for (const d of devices) {
      const uuids: Array<string> | undefined = d.serviceUuids;
      if (uuids === undefined) {
        continue;
      }
      for (const u of uuids) {
        if (u.toLowerCase() === BOOKOO_SERVICE) {
          this.openDevice(d);
          return;
        }
      }
    }
  };

  constructor(ctx: common.UIAbilityContext, hooks: ScaleHooks) {
    this.ctx = ctx;
    this.hooks = hooks;
  }

  name(): string {
    return this.devName;
  }

  modelKind(): string {
    return this.model;
  }

  isUltra(): boolean {
    return this.model === ULTRA;
  }

  isReady(): boolean {
    return this.client !== null && this.weightChar !== null && this.cmdChar !== null;
  }

  async connect(): Promise<void> {
    if (this.isReady() || this.connecting || this.scanning) {
      return;
    }
    this.hooks.onPhase(SCALE_REQUESTING, '正在申请蓝牙权限…');
    const ok: boolean = await this.ensurePermission();
    if (!ok) {
      this.hooks.onPhase(SCALE_ERROR, '没拿到蓝牙权限，请在系统设置里允许蓝牙');
      return;
    }
    try {
      if (access.getState() !== access.BluetoothState.STATE_ON) {
        this.hooks.onPhase(SCALE_ERROR, '蓝牙没开，请先打开蓝牙');
        return;
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'getState failed %{public}s', errText(e));
      this.hooks.onPhase(SCALE_ERROR, '读不到蓝牙状态，请确认系统蓝牙可用');
      return;
    }
    this.startScan();
  }

  /** 主动断开（用户点“断开”或离开页面时调用）。 */
  async disconnect(reason: string = 'manual'): Promise<void> {
    hilog.info(DOMAIN, TAG, 'disconnect requested reason=%{public}s ready=%{public}s', reason, `${this.isReady()}`);
    this.stopScan();
    const c: ble.GattClientDevice | null = this.client;
    this.closing = true;
    this.reset();
    if (c !== null) {
      try {
        c.disconnect();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'disconnect failed %{public}s', errText(e));
      }
      try {
        c.close();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'close failed %{public}s', errText(e));
      }
    }
    this.closing = false;
    this.hooks.onPhase(SCALE_IDLE, '');
  }

  /** 下发一帧命令；未连接时返回 false。 */
  async write(frame: ArrayBuffer): Promise<boolean> {
    const c: ble.GattClientDevice | null = this.client;
    const ch: ble.BLECharacteristic | null = this.cmdChar;
    if (c === null || ch === null) {
      return false;
    }
    // 平台是按 characteristicValue 写的，克隆一份再填值。
    const target: ble.BLECharacteristic = {
      serviceUuid: ch.serviceUuid,
      characteristicUuid: ch.characteristicUuid,
      characteristicValue: frame,
      descriptors: ch.descriptors
    };
    try {
      await c.writeCharacteristicValue(target, ble.GattWriteType.WRITE);
      return true;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'write failed %{public}s', errText(e));
      return false;
    }
  }

  /** 开始萃取：Ultra 去皮后进 Flow/Auto + Ready；MINI 直接“去皮并开始计时”。 */
  async startBrew(): Promise<boolean> {
    if (!this.isReady()) {
      return false;
    }
    if (!this.isUltra()) {
      return this.write(cmdTareAndStart());
    }
    // 4.0.x 的自动模式只认「选模式 + 进 Ready」。不能在 Ready 之后再发 07：
    // 07 会立刻启用手动计时并覆盖预浸段，秤就不再发 0x0D 的 started/stopped。
    await this.write(cmdResetTimer());
    await this.pause(60);
    const tare: boolean = await this.write(cmdTare());
    await this.pause(60);
    const a: boolean = await this.write(cmdFlowAuto());
    await this.pause(90);
    const b: boolean = await this.write(cmdEnterReady());
    hilog.info(DOMAIN, TAG,
      'ultra auto reset=true tare=%{public}s mode=%{public}s ready=%{public}s',
      `${tare}`, `${a}`, `${b}`);
    return b;
  }

  /** 结束萃取：先停表，再让 Ultra 退出 Ready。 */
  async endBrew(): Promise<void> {
    await this.write(cmdStopTimer());
    if (this.isUltra()) {
      await this.pause(60);
      await this.write(cmdExitReady());
    }
  }

  private pause(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private async ensurePermission(): Promise<boolean> {
    try {
      const at = abilityAccessCtrl.createAtManager();
      const perms: Array<Permissions> = ['ohos.permission.ACCESS_BLUETOOTH'];
      const res = await at.requestPermissionsFromUser(this.ctx, perms);
      return res.authResults.length > 0 && res.authResults[0] === 0;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'requestPermissions failed %{public}s', errText(e));
      return false;
    }
  }

  private startScan(): void {
    this.scanning = true;
    this.hooks.onPhase(SCALE_SCANNING, '正在找秤…请确认秤已开机、屏幕亮着');
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      if (!this.connecting && !this.isReady()) {
        this.stopScan();
        this.hooks.onPhase(SCALE_ERROR, '没找到 BOOKOO 秤，靠近一点再试');
      }
    }, SEARCH_MS);
    // 平台要求过滤数组至少一条，传 [] 会直接报参数错误；
    // 空对象 ＝ 不设条件全放行，型号名在不同固件上广播长度不一，自己按名字/服务号认更稳。
    const anyDevice: ble.ScanFilter = {};
    try {
      ble.on('BLEDeviceFind', this.onFound);
      ble.startBLEScan([anyDevice], {
        dutyMode: ble.ScanDuty.SCAN_MODE_LOW_LATENCY,
        matchMode: ble.MatchMode.MATCH_MODE_AGGRESSIVE
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'startBLEScan failed %{public}s', errText(e));
      this.stopScan();
      this.hooks.onPhase(SCALE_ERROR, scanFailText(e));
    }
  }

  private stopScan(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (!this.scanning) {
      return;
    }
    this.scanning = false;
    try {
      ble.off('BLEDeviceFind', this.onFound);
      ble.stopBLEScan();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'stopBLEScan failed %{public}s', errText(e));
    }
  }

  private openDevice(d: ble.ScanResult): void {
    this.stopScan();
    this.connecting = true;
    this.devName = d.deviceName || 'BOOKOO';
    this.model = modelOf(this.devName);
    this.hooks.onPhase(SCALE_CONNECTING, `正在连 ${this.devName}…`);
    try {
      const c: ble.GattClientDevice = ble.createGattClientDevice(d.deviceId);
      this.client = c;
      c.on('BLEConnectionStateChange', (s: ble.BLEConnectionChangeState) => {
        // reset/close 后的迟到回调不能再影响新连接。
        if (this.closing || this.client !== c) {
          return;
        }
        this.onConnState(s);
      });
      c.connect();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'connect failed %{public}s', errText(e));
      this.reset();
      this.hooks.onPhase(SCALE_ERROR, '连不上秤，点一下重试');
      return;
    }
    // 连接本身没有超时回调，自己兜一个。
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      if (!this.isReady() && this.client !== null) {
        this.dropClient();
        this.hooks.onPhase(SCALE_ERROR, '连上秤超时了，确认秤在附近后重试');
      }
    }, SEARCH_MS);
  }

  private onConnState(s: ble.BLEConnectionChangeState): void {
    if (s.state === constant.ProfileConnectionState.STATE_CONNECTED) {
      if (this.searchTimer !== -1) {
        clearTimeout(this.searchTimer);
        this.searchTimer = -1;
      }
      hilog.info(DOMAIN, TAG, 'gatt connected');
      this.setupGatt();
    } else if (s.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
      const had: boolean = this.isReady();
      hilog.warn(DOMAIN, TAG, 'unexpected disconnect had=%{public}s', `${had}`);
      this.reset();
      this.hooks.onPhase(SCALE_ERROR, had ? '秤断开了，点一下重新连接' : '连接失败，点一下重试');
    }
  }

  private async setupGatt(): Promise<void> {
    const c: ble.GattClientDevice | null = this.client;
    if (c === null) {
      return;
    }
    try {
      const svcs: Array<ble.GattService> = await c.getServices();
      let w: ble.BLECharacteristic | null = null;
      let cmd: ble.BLECharacteristic | null = null;
      for (const s of svcs) {
        if (s.serviceUuid.toLowerCase() !== BOOKOO_SERVICE) {
          continue;
        }
        for (const ch of s.characteristics) {
          const cu: string = ch.characteristicUuid.toLowerCase();
          if (cu === BOOKOO_WEIGHT_CHAR) {
            w = ch;
          } else if (cu === BOOKOO_CMD_CHAR) {
            cmd = ch;
          }
        }
      }
      if (w === null || cmd === null) {
        hilog.error(DOMAIN, TAG, 'service 0x0FFE chars missing');
        this.dropClient();
        this.hooks.onPhase(SCALE_ERROR, '这个设备不是 BOOKOO 秤');
        return;
      }
      c.on('BLECharacteristicChange', (ch: ble.BLECharacteristic) => {
        if (ch.characteristicUuid.toLowerCase() !== BOOKOO_WEIGHT_CHAR) {
          return;
        }
        const r: ScaleReading | null = parseMeasurement(ch.characteristicValue);
        if (r !== null) {
          this.hooks.onReading(r);
          return;
        }
        const a: AutoEvent | null = parseAutoEvent(ch.characteristicValue);
        if (a !== null) {
          hilog.info(DOMAIN, TAG, 'auto event %{public}s ms=%{public}d w=%{public}s raw=%{public}s',
            a.state, a.elapsedMs, a.weight.toFixed(1),
            hexOf(new Uint8Array(ch.characteristicValue)));
          this.hooks.onAuto(a);
          return;
        }
        // 非称重包把原始字节打出来，方便对固件行为取证
        const raw: Uint8Array = new Uint8Array(ch.characteristicValue);
        if (raw.length > 1 && raw[1] !== 0x0B) {
          hilog.info(DOMAIN, TAG, 'pkt type=%{public}d len=%{public}d raw=%{public}s',
            raw[1], raw.length, hexOf(raw));
        }
        const g: number = parsePowder(ch.characteristicValue);
        if (g >= 0) {
          this.hooks.onPowder(g);
          return;
        }
        hilog.warn(DOMAIN, TAG, 'unrecognized packet len=%{public}d', ch.characteristicValue.byteLength);
      });
      await c.setCharacteristicChangeNotification(w, true);
      this.weightChar = w;
      this.cmdChar = cmd;
      this.connecting = false;
      if (this.model === '') {
        this.model = MINI;
      }
      this.hooks.onPhase(SCALE_READY, '秤已连接');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setupGatt failed %{public}s', errText(e));
      this.dropClient();
      this.hooks.onPhase(SCALE_ERROR, '初始化秤失败，点一下重试');
    }
  }

  private dropClient(): void {
    const c: ble.GattClientDevice | null = this.client;
    this.closing = true;
    this.reset();
    if (c !== null) {
      try {
        c.disconnect();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'drop disconnect failed %{public}s', errText(e));
      }
      try {
        c.close();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'drop close failed %{public}s', errText(e));
      }
    }
    this.closing = false;
  }

  private reset(): void {
    this.client = null;
    this.weightChar = null;
    this.cmdChar = null;
    this.connecting = false;
  }
}

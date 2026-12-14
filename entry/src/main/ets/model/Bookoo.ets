/**
 * BOOKOO Themis Ultra（以及 MINI）蓝牙秤协议。
 *
 * 依据：
 *  - 官方 https://github.com/BooKooCode/OpenSource（bookoo 秤协议）
 *  - BOOKOO Themis Ultra 逆向补充 https://russo.nyc/bookoo-themis-ultra-bluetooth-protocol/
 *  - 第三方解析实现 michidk/brewscale（ultra.ts / wire.ts）
 *
 * 服务 0x0FFE，重量通知 0xFF11，命令写入 0xFF12。
 * 所有包 20 字节：[0x03, TYPE, data…, XOR]，XOR 覆盖前 19 字节。
 *   TYPE 0x0B 实时称重：计时 ms(3) 单位 重量符号 重量*100(3) 流量符号 流量*100(2)
 *                        电量 待机min*10(2) 蜂鸣档 平滑 保留
 *   TYPE 0x0D 自动事件：状态 计时 ms(3) … 重量符号 重量*100(3) 结果符号 结果*100(2)
 *   TYPE 0x0F 粉量（Ratio 模式设定值）：符号 重量*100(3)
 * 符号字节 0x2D（ASCII '-'）表示负数。
 */

export const BOOKOO_SERVICE: string = '00000ffe-0000-1000-8000-00805f9b34fb';
export const BOOKOO_WEIGHT_CHAR: string = '0000ff11-0000-1000-8000-00805f9b34fb';
export const BOOKOO_CMD_CHAR: string = '0000ff12-0000-1000-8000-00805f9b34fb';

export const ULTRA: string = 'ultra';
export const MINI: string = 'mini';

const PACKET_LEN: number = 20;
const PRODUCT: number = 0x03;
const TYPE_COMMAND: number = 0x0A;
const TYPE_MEASUREMENT: number = 0x0B;
const TYPE_AUTO: number = 0x0D;
const TYPE_POWDER: number = 0x0F;
const MINUS: number = 0x2D;

const AUTO_STATES: string[] = ['stopped', 'started', 'ready', 'exit-ready', 'exit-done'];

export interface ScaleReading {
  elapsedMs: number;
  weight: number;
  flow: number;
  battery: number;
  standbyMin: number;
  beep: number;
  smoothing: boolean;
}

export interface AutoEvent {
  /** started / stopped / ready / exit-ready / exit-done */
  state: string;
  elapsedMs: number;
  /** 本次萃取液重（g） */
  weight: number;
  /** 秤给出的结果值（比例模式下是比值） */
  result: number;
}

function u24(p: Uint8Array, i: number): number {
  return (p[i] << 16) | (p[i + 1] << 8) | p[i + 2];
}

function u16(p: Uint8Array, i: number): number {
  return (p[i] << 8) | p[i + 1];
}

function signed(sign: number, magnitude: number): number {
  return sign === MINUS ? -magnitude : magnitude;
}

/** 校验长度、包头与 XOR；type 传 0 表示只要求是 0x03 包头。 */
function valid(buf: ArrayBuffer, type: number): Uint8Array | null {
  const p: Uint8Array = new Uint8Array(buf);
  if (p.length !== PACKET_LEN || p[0] !== PRODUCT) {
    return null;
  }
  if (type !== 0 && p[1] !== type) {
    return null;
  }
  let sum: number = 0;
  for (let i = 0; i < PACKET_LEN - 1; i++) {
    sum = sum ^ p[i];
  }
  return sum === p[PACKET_LEN - 1] ? p : null;
}

/** 实时称重（0x0B）。 */
export function parseMeasurement(buf: ArrayBuffer): ScaleReading | null {
  const p: Uint8Array | null = valid(buf, TYPE_MEASUREMENT);
  if (p === null) {
    return null;
  }
  const unit: number = p[5];
  const grams: number = signed(p[6], u24(p, 7)) / 100;
  return {
    elapsedMs: u24(p, 2),
    // 秤默认克；万一报盎司也换算回克，界面统一用克。
    weight: unit === 2 ? grams * 28.349523125 : grams,
    flow: signed(p[10], u16(p, 11)) / 100,
    battery: p[13],
    standbyMin: u16(p, 14) / 10,
    beep: p[16],
    smoothing: p[17] !== 0
  };
}

/** 自动模式事件（0x0D，Ultra 才有）。 */
export function parseAutoEvent(buf: ArrayBuffer): AutoEvent | null {
  const p: Uint8Array | null = valid(buf, TYPE_AUTO);
  if (p === null || p[2] >= AUTO_STATES.length) {
    return null;
  }
  return {
    state: AUTO_STATES[p[2]],
    elapsedMs: u24(p, 3),
    weight: signed(p[6], u24(p, 7)) / 100,
    result: signed(p[10], u16(p, 11)) / 100
  };
}

/** 粉量设定回报（0x0F，Ultra 才有）：返回克数，不是该帧时返回 -1。 */
export function parsePowder(buf: ArrayBuffer): number {
  const p: Uint8Array | null = valid(buf, TYPE_POWDER);
  return p === null ? -1 : signed(p[2], u24(p, 3)) / 100;
}

function command(d1: number, d2: number, d3: number): ArrayBuffer {
  const f: Uint8Array = new Uint8Array(6);
  f[0] = PRODUCT;
  f[1] = TYPE_COMMAND;
  f[2] = d1;
  f[3] = d2;
  f[4] = d3;
  let sum: number = 0;
  for (let i = 0; i < 5; i++) {
    sum = sum ^ f[i];
  }
  f[5] = sum;
  return f.buffer as ArrayBuffer;
}

/** 仅去皮，不动计时。 */
export function cmdTare(): ArrayBuffer {
  return command(0x01, 0, 0);
}

/** 停止计时。 */
export function cmdStopTimer(): ArrayBuffer {
  return command(0x05, 0, 0);
}

/** 复位计时。 */
export function cmdResetTimer(): ArrayBuffer {
  return command(0x06, 0, 0);
}

/** 去皮并开始计时（Mini 的一键开萃取）。 */
export function cmdTareAndStart(): ArrayBuffer {
  return command(0x07, 0, 0);
}

// ---- Ultra（固件 4.0.x）自动模式 ----

/** 选 Flow 模组 + Auto 子模式：03 0A 0C 01 02。 */
export function cmdFlowAuto(): ArrayBuffer {
  return command(0x0C, 0x01, 0x02);
}

/** 进入 Ready，等液体流出自动开始。 */
export function cmdEnterReady(): ArrayBuffer {
  return command(0x18, 0x00, 0x00);
}

/** 退出 Ready。 */
export function cmdExitReady(): ArrayBuffer {
  return command(0x18, 0x01, 0x00);
}

/** 按设备名判断型号：BOOKOO_SC_U 是 Ultra，BOOKOO_SC 是 MINI，认不出返回空串。 */
export function modelOf(name: string): string {
  const n: string = name.toUpperCase();
  if (n.includes('OOKOO_SC_U') || n.includes('BOOKOO_SC U')) {
    return ULTRA;
  }
  if (n.includes('OOKOO_SC')) {
    return MINI;
  }
  return '';
}

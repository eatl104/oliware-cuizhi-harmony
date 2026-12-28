/**
 * 兄弟 Brother PT-P300BT (P-touch Cube) 蓝牙标签打印机驱动（经典蓝牙 SPP + P-touch Raster 协议）：
 * - 通过 HarmonyOS @kit.ConnectivityKit connection + socket (RFCOMM SPP) 连接已配对的 PT-P300BT
 * - 使用 OffscreenCanvas 原生渲染清晰中文字体，二值化为 128-dot (16 B/行) 光栅位图
 * - 采用 PT-P300BT 要求的 TIFF PackBits (0x4D 0x02) 压缩编码与自动裁切
 * - 支持 12mm / 9mm / 6mm TZe 标签带，默认 12mm（180 DPI，中间 64 dots 有效打印区）
 */
import { access, connection, socket } from '@kit.ConnectivityKit';
import { LengthMetricsUnit } from '@kit.ArkUI';
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'BrotherP300BT';
const DOMAIN: number = 0x0C0F;
const SPP_UUID: string = '00001101-0000-1000-8000-00805F9B34FB';
const RASTER_BYTES_PER_LINE: number = 16; // 128 dots total; PT-P300BT printhead uses center 64 dots (32..95)
const PRINTHEAD_DOTS: number = 64;

export interface PairedBtDevice {
  mac: string;
  name: string;
  isBrother: boolean;
}

export interface BeanLabelPage {
  line1: string;
  line2: string;
}

export interface BeanLabelOptions {
  line1: string;
  line2: string;
  tapeWidthMm: number; // 12 | 9 | 6
  copies: number;      // 1..10（无 pages 时生效）
  autoCut?: boolean;   // true=自动裁切并送纸，false=关闭自动裁切（省带连打/手动裁切）
  pages?: BeanLabelPage[]; // 分装多页不同文字时使用（优先于 copies）
}

interface RenderedLabel {
  widthPx: number;
  chunks: Uint8Array[];
}

export function hasBluetoothPermission(): boolean {
  try {
    const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
    );
    const tokenId: number = info.appInfo.accessTokenId;
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    return atManager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_BLUETOOTH') ===
      abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (_e) {
    return false;
  }
}

export async function ensureBluetoothPermission(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = ['ohos.permission.ACCESS_BLUETOOTH'];
    const res = await atManager.requestPermissionsFromUser(ctx, perms);
    return res.authResults.length > 0 && res.authResults[0] === 0;
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'request bt perm failed: %{public}s', JSON.stringify(e));
    return false;
  }
}

export function isBluetoothOn(): boolean {
  try {
    return access.getState() === access.BluetoothState.STATE_ON;
  } catch (_e) {
    return false;
  }
}

export function listPairedPrinters(): PairedBtDevice[] {
  const out: PairedBtDevice[] = [];
  try {
    const macs: string[] = connection.getPairedDevices();
    for (let i: number = 0; i < macs.length; i++) {
      const mac: string = macs[i];
      let name: string = mac;
      try {
        const rn: string = connection.getRemoteDeviceName(mac);
        if (rn && rn.trim() !== '') {
          name = rn.trim();
        }
      } catch (_e) {
        // fallback to MAC
      }
      const upper: string = name.toUpperCase();
      const isBrother: boolean = upper.indexOf('PT-P300') >= 0 || upper.indexOf('PT-P') >= 0 || upper.indexOf('BROTHER') >= 0;
      out.push({ mac: mac, name: name, isBrother: isBrother });
    }
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'getPairedDevices failed: %{public}s', JSON.stringify(e));
  }
  out.sort((a: PairedBtDevice, b: PairedBtDevice): number => {
    if (a.isBrother !== b.isBrother) {
      return a.isBrother ? -1 : 1;
    }
    return a.name.localeCompare(b.name);
  });
  return out;
}

/** TIFF PackBits 压缩（PT-P300BT 光栅行必须启用压缩模式 4D 02）。 */
function packBitsRow(row: Uint8Array): Uint8Array {
  const out: number[] = [];
  let i: number = 0;
  const n: number = row.length;
  while (i < n) {
    // 1) 寻找连续相同字节（>= 3 个）
    let run: number = 1;
    while (i + run < n && row[i + run] === row[i] && run < 128) {
      run++;
    }
    if (run >= 3) {
      out.push((257 - run) & 0xff);
      out.push(row[i]);
      i += run;
    } else {
      // 2) 非重复字面段
      const litStart: number = i;
      let litLen: number = 0;
      while (i < n && litLen < 128) {
        let rep: number = 1;
        while (i + rep < n && row[i + rep] === row[i] && rep < 3) {
          rep++;
        }
        if (rep >= 3 && litLen > 0) {
          break;
        }
        i++;
        litLen++;
      }
      out.push((litLen - 1) & 0xff);
      for (let k: number = 0; k < litLen; k++) {
        out.push(row[litStart + k]);
      }
    }
  }
  const res: Uint8Array = new Uint8Array(out.length);
  for (let k: number = 0; k < out.length; k++) {
    res[k] = out[k];
  }
  return res;
}

function isZeroRow(row: Uint8Array): boolean {
  for (let i: number = 0; i < row.length; i++) {
    if (row[i] !== 0) {
      return false;
    }
  }
  return true;
}

function renderLabelRaster(line1Raw: string, line2Raw: string, tapeMm: number): RenderedLabel {
  const line1: string = line1Raw.trim() || '咖啡豆';
  const line2: string = line2Raw.trim();
  const activeH: number = tapeMm === 6 ? 32 : (tapeMm === 9 ? 48 : PRINTHEAD_DOTS);

  // 估算标签宽度（180 DPI ≈ 7.09 px/mm），预留最小边距以省带
  const font1Px: number = tapeMm === 6 ? 18 : (tapeMm === 9 ? 22 : (line2 !== '' ? 28 : 38));
  const font2Px: number = tapeMm === 6 ? 12 : (tapeMm === 9 ? 15 : 19);

  const measureCanvas: OffscreenCanvas = new OffscreenCanvas(16, PRINTHEAD_DOTS, LengthMetricsUnit.PX);
  const mCtx: OffscreenCanvasRenderingContext2D = measureCanvas.getContext('2d');
  mCtx.font = `bold ${font1Px}px sans-serif`;
  const w1: number = mCtx.measureText(line1).width;
  mCtx.font = `500 ${font2Px}px sans-serif`;
  const w2: number = line2 !== '' ? mCtx.measureText(line2).width : 0;

  const contentW: number = Math.ceil(Math.max(w1, w2));
  const widthPx: number = Math.max(120, Math.min(900, contentW + 24));

  const canvas: OffscreenCanvas = new OffscreenCanvas(widthPx, PRINTHEAD_DOTS, LengthMetricsUnit.PX);
  const ctx: OffscreenCanvasRenderingContext2D = canvas.getContext('2d');
  ctx.fillStyle = '#FFFFFF';
  ctx.fillRect(0, 0, widthPx, PRINTHEAD_DOTS);
  ctx.fillStyle = '#000000';
  ctx.textBaseline = 'middle';
  ctx.textAlign = 'left';

  const topOffset: number = Math.floor((PRINTHEAD_DOTS - activeH) / 2);
  if (line2 !== '') {
    ctx.font = `bold ${font1Px}px sans-serif`;
    ctx.fillText(line1, 12, topOffset + Math.round(activeH * 0.31));
    ctx.font = `500 ${font2Px}px sans-serif`;
    ctx.fillText(line2, 12, topOffset + Math.round(activeH * 0.76));
  } else {
    ctx.font = `bold ${font1Px}px sans-serif`;
    ctx.fillText(line1, 12, topOffset + Math.round(activeH * 0.52));
  }

  const imgData: ImageData = ctx.getImageData(0, 0, widthPx, PRINTHEAD_DOTS);
  const pixels: Uint8ClampedArray = imgData.data;
  const iw: number = imgData.width > 0 ? imgData.width : widthPx;
  const ih: number = imgData.height > 0 ? imgData.height : PRINTHEAD_DOTS;

  // 逐列（x = 0 .. widthPx - 1）生成 16 字节光栅行（PT-P300BT 中间 64 dots 对应 bit 32..95）
  const rasterChunks: Uint8Array[] = [];
  let totalRasterBytes: number = 0;
  let blackDots: number = 0;
  for (let x: number = 0; x < widthPx; x++) {
    const sx: number = Math.min(iw - 1, Math.floor((x * iw) / widthPx));
    const row: Uint8Array = new Uint8Array(RASTER_BYTES_PER_LINE);
    for (let y: number = 0; y < PRINTHEAD_DOTS; y++) {
      const sy: number = Math.min(ih - 1, Math.floor((y * ih) / PRINTHEAD_DOTS));
      const pIdx: number = (sy * iw + sx) * 4;
      // 灰度亮度 < 165 判定为黑点（抗锯齿字体笔画更饱满）
      const lum: number = (pixels[pIdx] * 77 + pixels[pIdx + 1] * 150 + pixels[pIdx + 2] * 29) >> 8;
      if (lum < 165) {
        blackDots++;
        // PT-P300BT 光栅顺序等价于 "-rotate 90 -flop"，因此 y 直接顺序映射到 32..95（不再倒序）
        const dotIdx: number = 32 + y;
        const byteIdx: number = dotIdx >> 3;
        const bitMask: number = 1 << (7 - (dotIdx & 7));
        row[byteIdx] |= bitMask;
      }
    }
    if (isZeroRow(row)) {
      const z: Uint8Array = new Uint8Array(1);
      z[0] = 0x5a;
      rasterChunks.push(z);
      totalRasterBytes += 1;
    } else {
      const packed: Uint8Array = packBitsRow(row);
      const cmd: Uint8Array = new Uint8Array(3 + packed.length);
      cmd[0] = 0x47; // 'G' raster graphics transfer
      cmd[1] = packed.length & 0xff;
      cmd[2] = (packed.length >> 8) & 0xff;
      cmd.set(packed, 3);
      rasterChunks.push(cmd);
      totalRasterBytes += cmd.length;
    }
  }
  hilog.info(DOMAIN, TAG, 'rendered label %{public}dx%{public}d (img %{public}dx%{public}d), blackDots=%{public}d, raster=%{public}dB',
    widthPx, PRINTHEAD_DOTS, iw, ih, blackDots, totalRasterBytes);
  if (blackDots === 0) {
    throw new Error('标签画布渲染为空白，已取消发送以避免浪费标签带');
  }
  return { widthPx: widthPx, chunks: rasterChunks };
}

/**
 * 使用 HarmonyOS OffscreenCanvas 原生绘制两行中文豆卡标签并转为 PT-P300BT 光栅流。
 * 支持单标签多份（copies）与分装多标签不同内容（pages，如 1/2 250g、2/2 250g）。
 */
export function buildBrotherP300Job(opts: BeanLabelOptions): Uint8Array {
  const tapeMm: number = (opts.tapeWidthMm === 6 || opts.tapeWidthMm === 9) ? opts.tapeWidthMm : 12;
  const autoCut: boolean = opts.autoCut !== false;
  const pages: BeanLabelPage[] = [];
  if (opts.pages !== undefined && opts.pages.length > 0) {
    const maxPages: number = Math.min(30, opts.pages.length);
    for (let i: number = 0; i < maxPages; i++) {
      pages.push(opts.pages[i]);
    }
  } else {
    const copies: number = Math.max(1, Math.min(10, Math.round(opts.copies)));
    for (let i: number = 0; i < copies; i++) {
      pages.push({ line1: opts.line1, line2: opts.line2 });
    }
  }

  const cache: Map<string, RenderedLabel> = new Map<string, RenderedLabel>();
  const renderedPages: RenderedLabel[] = [];
  for (let i: number = 0; i < pages.length; i++) {
    const pg: BeanLabelPage = pages[i];
    const key: string = `${pg.line1}\n${pg.line2}`;
    let r: RenderedLabel | undefined = cache.get(key);
    if (r === undefined) {
      r = renderLabelRaster(pg.line1, pg.line2, tapeMm);
      cache.set(key, r);
    }
    renderedPages.push(r);
  }

  // 组装单张或多张打印任务
  const parts: Uint8Array[] = [];
  let totalLen: number = 0;
  const push = (arr: Uint8Array): void => {
    parts.push(arr);
    totalLen += arr.length;
  };

  // 1) 100 字节 0x00 清除缓存 + ESC @ 初始化 + Raster 模式
  push(new Uint8Array(100));
  push(new Uint8Array([0x1b, 0x40]));
  push(new Uint8Array([0x1b, 0x69, 0x61, 0x01]));

  for (let pageIdx: number = 0; pageIdx < renderedPages.length; pageIdx++) {
    const r: RenderedLabel = renderedPages[pageIdx];
    const isLast: boolean = pageIdx === renderedPages.length - 1;
    const widthPx: number = r.widthPx;
    // 2) Print Info Command (ESC i z)
    const info: Uint8Array = new Uint8Array([
      0x1b, 0x69, 0x7a,
      0x86,       // PI_KIND | PI_WIDTH | PI_QUALITY
      0x01,       // Laminated TZe tape
      tapeMm,     // Tape width in mm (12 / 9 / 6)
      0x00,       // Continuous length
      widthPx & 0xff,
      (widthPx >> 8) & 0xff,
      (widthPx >> 16) & 0xff,
      (widthPx >> 24) & 0xff,
      pageIdx === 0 ? 0x00 : 0x01,
      0x00
    ]);
    push(info);
    // 3) Auto Cut (0x40=开, 0x00=关) + Chain Mode (0x08=不连打送纸, 0x00=省带连打) + Margin 14 dots (~2mm) + PackBits
    push(new Uint8Array([0x1b, 0x69, 0x4d, autoCut ? 0x40 : 0x00]));
    push(new Uint8Array([0x1b, 0x69, 0x4b, autoCut ? 0x08 : 0x00]));
    push(new Uint8Array([0x1b, 0x69, 0x64, 0x0e, 0x00]));
    push(new Uint8Array([0x4d, 0x02]));

    // 4) 光栅数据
    for (let i: number = 0; i < r.chunks.length; i++) {
      push(r.chunks[i]);
    }
    // 5) 开启自动裁切时最后一张用 0x1A (Print & feed/cut)，关闭时用 0x0C (省带不额外送纸)
    push(new Uint8Array([autoCut && isLast ? 0x1a : 0x0c]));
  }

  const full: Uint8Array = new Uint8Array(totalLen);
  let off: number = 0;
  for (let i: number = 0; i < parts.length; i++) {
    full.set(parts[i], off);
    off += parts[i].length;
  }
  return full;
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => resolve(), ms);
  });
}

function connectSpp(mac: string): Promise<number> {
  return new Promise<number>((resolve: (fd: number) => void, reject: (err: Error) => void) => {
    const opt: socket.SppOptions = {
      uuid: SPP_UUID,
      secure: false,
      type: socket.SppType.SPP_RFCOMM
    };
    try {
      socket.sppConnect(mac, opt, (err: BusinessError, clientSocket: number) => {
        if (err) {
          reject(new Error(`蓝牙连接失败 (${err.code}: ${err.message})`));
          return;
        }
        resolve(clientSocket);
      });
    } catch (e) {
      const be = e as BusinessError;
      reject(new Error(`SPP 连接异常 (${be.code}: ${be.message})`));
    }
  });
}

/**
 * 通过经典蓝牙 SPP 将光栅作业发送至兄弟 PT-P300BT。
 * 返回空字符串表示成功，非空为中文错误原因。
 */
export async function printToBrotherP300BT(
  ctx: common.UIAbilityContext,
  mac: string,
  opts: BeanLabelOptions
): Promise<string> {
  const permOk: boolean = await ensureBluetoothPermission(ctx);
  if (!permOk) {
    return '未授予蓝牙权限，请在系统设置中开启';
  }
  if (!isBluetoothOn()) {
    return '请先开启手机蓝牙并配对 PT-P300BT';
  }
  if (mac.trim() === '') {
    return '请先选择已配对的 PT-P300BT 打印机';
  }

  let job: Uint8Array;
  try {
    job = buildBrotherP300Job(opts);
  } catch (e) {
    hilog.error(DOMAIN, TAG, 'render label failed: %{public}s', JSON.stringify(e));
    return '生成标签光栅数据失败';
  }

  let fd: number = -1;
  try {
    fd = await connectSpp(mac);
    // 分块发送（每块 512 B，间隔 12 ms 防打印机蓝牙缓冲区溢出）
    const chunkSize: number = 512;
    for (let off: number = 0; off < job.length; off += chunkSize) {
      const end: number = Math.min(job.length, off + chunkSize);
      const sliceBuf: ArrayBuffer = job.buffer.slice(job.byteOffset + off, job.byteOffset + end);
      socket.sppWrite(fd, sliceBuf);
      if (end < job.length) {
        await sleep(12);
      }
    }
    const copies: number = Math.max(1, Math.min(10, Math.round(opts.copies || 1)));
    const drainMs: number = Math.max(600, Math.min(4000, copies * 350 + Math.ceil(job.length / 8)));
    await sleep(drainMs);
    return '';
  } catch (e) {
    const msg: string = e instanceof Error ? e.message : JSON.stringify(e);
    hilog.warn(DOMAIN, TAG, 'print failed: %{public}s', msg);
    return msg;
  } finally {
    if (fd >= 0) {
      try {
        socket.sppCloseClientSocket(fd);
      } catch (_e) {
        // ignore
      }
    }
  }
}

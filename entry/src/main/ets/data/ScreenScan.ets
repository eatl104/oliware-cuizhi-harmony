import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { textRecognition } from '@kit.CoreVisionKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ScreenProfile, ScreenSample } from '../model/Model';

const TAG: string = 'CuizhiScreen';

interface OcrLine {
  text: string;
  x0: number;
  y0: number;
  x1: number;
  y1: number;
}

interface NumericLabel {
  line: OcrLine;
  value: number;
  red: number;
  blue: number;
}

interface AxisPoint {
  value: number;
  y: number;
}

interface AxisCal {
  slope: number;
  intercept: number;
  zeroY: number;
  step: number;
}

export interface ScreenScanOutcome {
  profile: ScreenProfile | null;
  message: string;
  rawText: string;
}

let screenOcrReady: boolean = false;

export async function ensureOcrEngine(): Promise<void> {
  if (screenOcrReady) {
    return;
  }
  try {
    const ok: boolean = await textRecognition.init();
    screenOcrReady = ok;
    hilog.info(0xC0F1, TAG, 'OCR engine init=%{public}s', `${ok}`);
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0xC0F1, TAG, 'OCR engine init 失败 code=%{public}d msg=%{public}s', err.code, err.message);
  }
}

export async function releaseOcrEngine(): Promise<void> {
  if (!screenOcrReady) {
    return;
  }
  screenOcrReady = false;
  try {
    await textRecognition.release();
    hilog.info(0xC0F1, TAG, 'OCR engine released');
  } catch (e) {
    const err = e as BusinessError;
    hilog.warn(0xC0F1, TAG, 'OCR engine release 失败 code=%{public}d msg=%{public}s', err.code, err.message);
  }
}

async function recognizeDetailed(pm: image.PixelMap): Promise<textRecognition.TextRecognitionResult | null> {
  try {
    const res: textRecognition.TextRecognitionResult =
      await textRecognition.recognizeText({ pixelMap: pm }, { isDirectionDetectionSupported: false });
    return res;
  } catch (e1) {
    const err1 = e1 as BusinessError;
    hilog.warn(0xC0F1, TAG, '屏幕 OCR 正向识别失败 code=%{public}d msg=%{public}s', err1.code, err1.message);
  }
  try {
    return await textRecognition.recognizeText({ pixelMap: pm }, { isDirectionDetectionSupported: true });
  } catch (e2) {
    const err2 = e2 as BusinessError;
    hilog.warn(0xC0F1, TAG, '屏幕 OCR 方向检测失败 code=%{public}d msg=%{public}s', err2.code, err2.message);
  }
  try {
    return await textRecognition.recognizeText({ pixelMap: pm });
  } catch (e3) {
    const err3 = e3 as BusinessError;
    hilog.error(0xC0F1, TAG, '屏幕 OCR 最终失败 code=%{public}d msg=%{public}s', err3.code, err3.message);
    return null;
  }
}

function flattenOcr(res: textRecognition.TextRecognitionResult, width: number, height: number): OcrLine[] {
  const out: OcrLine[] = [];
  if (!Array.isArray(res.blocks)) {
    return out;
  }
  res.blocks.forEach((block: textRecognition.TextBlock) => {
    if (!Array.isArray(block.lines)) {
      return;
    }
    block.lines.forEach((line: textRecognition.TextLine) => {
      if (!Array.isArray(line.cornerPoints) || line.cornerPoints.length < 4) {
        return;
      }
      let x0: number = width;
      let y0: number = height;
      let x1: number = 0;
      let y1: number = 0;
      line.cornerPoints.forEach((p: textRecognition.PixelPoint) => {
        x0 = Math.min(x0, p.x);
        y0 = Math.min(y0, p.y);
        x1 = Math.max(x1, p.x);
        y1 = Math.max(y1, p.y);
      });
      out.push({
        text: line.value || '',
        x0: Math.max(0, Math.floor(x0)),
        y0: Math.max(0, Math.floor(y0)),
        x1: Math.min(width - 1, Math.ceil(x1)),
        y1: Math.min(height - 1, Math.ceil(y1))
      });
    });
  });
  return out;
}

function median(values: number[]): number {
  if (values.length === 0) {
    return 0;
  }
  const arr: number[] = values.slice().sort((a: number, b: number): number => a - b);
  const mid: number = Math.floor(arr.length / 2);
  return arr.length % 2 === 1 ? arr[mid] : (arr[mid - 1] + arr[mid]) / 2;
}

function colorCounts(line: OcrLine, px: Uint8Array, width: number): number[] {
  let red: number = 0;
  let blue: number = 0;
  for (let y: number = line.y0; y <= line.y1; y++) {
    for (let x: number = line.x0; x <= line.x1; x++) {
      const i: number = (y * width + x) * 4;
      const r: number = px[i];
      const g: number = px[i + 1];
      const b: number = px[i + 2];
      if (r > 70 && r - g > 18 && r - b > 15 && r > g * 1.12) {
        red++;
      }
      if (b > 90 && b - r > 28 && b - g > 18 && b > r * 1.18) {
        blue++;
      }
    }
  }
  return [red, blue];
}

/** 手机 OCR 会把「0.0 28秒」合并成一行，按字符位置拆出独立数字框。 */
function numericLabels(lines: OcrLine[], px: Uint8Array, width: number): NumericLabel[] {
  const out: NumericLabel[] = [];
  lines.forEach((line: OcrLine) => {
    const text: string = line.text.trim();
    if (text.length === 0) {
      return;
    }
    const re: RegExp = /\d+(?:\.\d+)?/g;
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      const value: number = parseFloat(m[0]);
      if (isFinite(value) && value >= 0 && value <= 20) {
        const span: number = line.x1 - line.x0;
        const x0: number = Math.max(line.x0, Math.floor(line.x0 + span * m.index / text.length));
        const x1: number = Math.min(line.x1, Math.max(x0 + 1,
          Math.ceil(line.x0 + span * (m.index + m[0].length) / text.length)));
        const part: OcrLine = { text: m[0], x0: x0, y0: line.y0, x1: x1, y1: line.y1 };
        const counts: number[] = colorCounts(part, px, width);
        out.push({ line: part, value: value, red: counts[0], blue: counts[1] });
      }
      m = re.exec(text);
    }
  });
  return out;
}

/** 左右刻度按屏幕上的水平聚类分开，避免曲线像素污染文字颜色判断。 */
function axisSplit(labels: NumericLabel[], width: number): number {
  const sorted: NumericLabel[] = labels.slice().sort((a: NumericLabel, b: NumericLabel): number =>
    (a.line.x0 + a.line.x1) - (b.line.x0 + b.line.x1));
  const n: number = sorted.length;
  if (n < 4) {
    return Math.floor(n / 2);
  }
  let best: number = Math.floor(n / 2);
  let bestGap: number = width * 0.08;
  for (let i: number = 2; i <= n - 2; i++) {
    const gap: number = sorted[i].line.x0 - sorted[i - 1].line.x1;
    if (gap > bestGap) {
      bestGap = gap;
      best = i;
    }
  }
  return best;
}

function inkCenterY(line: OcrLine, px: Uint8Array, width: number, pressure: boolean): number {
  const ys: number[] = [];
  for (let y: number = line.y0; y <= line.y1; y++) {
    for (let x: number = line.x0; x <= line.x1; x++) {
      const i: number = (y * width + x) * 4;
      const r: number = px[i];
      const g: number = px[i + 1];
      const b: number = px[i + 2];
      const hit: boolean = pressure
        ? (r > 70 && r - g > 18 && r - b > 15 && r > g * 1.12)
        : (b > 90 && b - r > 28 && b - g > 18 && b > r * 1.18);
      if (hit) {
        ys.push(y);
      }
    }
  }
  return ys.length > 0 ? median(ys) : (line.y0 + line.y1) / 2;
}

/** 一列里只取最长的连续像素段，避免反光噪点和零轴把曲线中心拉偏。 */
function curveCenterY(ys: number[]): number {
  if (ys.length < 6) {
    return -1;
  }
  let bestStart: number = 0;
  let bestEnd: number = 0;
  let start: number = 0;
  for (let i: number = 1; i <= ys.length; i++) {
    if (i === ys.length || ys[i] - ys[i - 1] > 2) {
      if (i - start > bestEnd - bestStart + 1) {
        bestStart = start;
        bestEnd = i - 1;
      }
      start = i;
    }
  }
  if (bestEnd - bestStart + 1 < 6) {
    return -1;
  }
  return median(ys.slice(bestStart, bestEnd + 1));
}

/** 蓝色曲线取最上方足够厚的一段：玻璃反光会在曲线下方留一条蓝色重影。 */
function topRunCenterY(ys: number[]): number {
  if (ys.length < 8) {
    return -1;
  }
  let start: number = 0;
  for (let i: number = 1; i <= ys.length; i++) {
    if (i === ys.length || ys[i] - ys[i - 1] > 2) {
      if (i - start >= 8) {
        return median(ys.slice(start, i));
      }
      start = i;
    }
  }
  return -1;
}

function fitAxis(points: AxisPoint[]): AxisCal | null {
  if (points.length < 2) {
    return null;
  }
  const sorted: AxisPoint[] = points.slice().sort((a: AxisPoint, b: AxisPoint): number => a.value - b.value);
  let sumX: number = 0;
  let sumY: number = 0;
  let sumXY: number = 0;
  let sumXX: number = 0;
  sorted.forEach((p: AxisPoint) => {
    sumX += p.value;
    sumY += p.y;
    sumXY += p.value * p.y;
    sumXX += p.value * p.value;
  });
  const n: number = sorted.length;
  const den: number = n * sumXX - sumX * sumX;
  if (Math.abs(den) < 0.0001) {
    return null;
  }
  const pixelSlope: number = (n * sumXY - sumX * sumY) / den;
  const pixelIntercept: number = (sumY - pixelSlope * sumX) / n;
  if (!isFinite(pixelSlope) || !isFinite(pixelIntercept) || pixelSlope >= -0.0001) {
    return null;
  }
  // 回归得到的是「像素 y / 刻度值」，取倒数后才能从曲线 y 反算数值。
  const valueSlope: number = 1 / pixelSlope;
  const valueIntercept: number = -pixelIntercept / pixelSlope;
  return {
    slope: valueSlope,
    intercept: valueIntercept,
    zeroY: pixelIntercept,
    step: -pixelSlope
  };
}

function parseDuration(lines: OcrLine[], width: number): number {
  let best: number = 0;
  let bestX: number = -1;
  lines.forEach((line: OcrLine) => {
    const m: RegExpMatchArray | null = line.text.match(/(\d+(?:\.\d+)?)\s*(?:秒|s)\s*$/i);
    if (m === null) {
      return;
    }
    const v: number = parseFloat(m[1]);
    const cx: number = (line.x0 + line.x1) / 2;
    if (v >= 1 && v <= 180 && cx >= width * 0.45 && cx > bestX) {
      best = v;
      bestX = cx;
    }
  });
  return best;
}

function parseMode(lines: OcrLine[]): string {
  for (let i: number = 0; i < lines.length; i++) {
    const text: string = lines[i].text.trim();
    if (text.length > 0 && text.length <= 12 && /杯|模式/.test(text)) {
      return text;
    }
  }
  return '';
}

function bestAxisColumn(
  px: Uint8Array,
  width: number,
  height: number,
  fromX: number,
  toX: number,
  fromY: number,
  toY: number
): number {
  let bestX: number = -1;
  let bestScore: number = 0;
  const maxX: number = Math.min(width - 1, toX);
  const maxY: number = Math.min(height - 1, toY);
  for (let x: number = Math.max(0, fromX); x <= maxX; x++) {
    let score: number = 0;
    for (let y: number = Math.max(0, fromY); y <= maxY; y++) {
      const i: number = (y * width + x) * 4;
      const r: number = px[i];
      const g: number = px[i + 1];
      const b: number = px[i + 2];
      const max: number = Math.max(r, g, b);
      const min: number = Math.min(r, g, b);
      if (r > 135 && g > 135 && b > 135 && max - min < 75) {
        score++;
      }
    }
    if (score > bestScore) {
      bestScore = score;
      bestX = x;
    }
  }
  return bestScore >= Math.max(20, (toY - fromY) * 0.12) ? bestX : -1;
}

function valueAt(
  series: number[],
  cal: AxisCal,
  targetX: number,
  graphWidth: number,
  zeroBefore: boolean
): number | null {
  const radius: number = Math.max(1, Math.round(graphWidth * 0.006));
  const near: number[] = [];
  for (let x: number = Math.max(0, targetX - radius); x <= Math.min(series.length - 1, targetX + radius); x++) {
    if (series[x] >= 0) {
      near.push(series[x]);
    }
  }
  let y: number = -1;
  if (near.length > 0) {
    y = median(near);
  } else {
    let left: number = -1;
    let right: number = -1;
    for (let x: number = targetX - 1; x >= 0; x--) {
      if (series[x] >= 0) {
        left = x;
        break;
      }
    }
    for (let x: number = targetX + 1; x < series.length; x++) {
      if (series[x] >= 0) {
        right = x;
        break;
      }
    }
    if (left >= 0 && right >= 0) {
      const t: number = (targetX - left) / (right - left);
      y = series[left] + (series[right] - series[left]) * t;
    } else if (left >= 0) {
      y = series[left];
    } else if (right >= 0) {
      y = zeroBefore ? cal.zeroY : series[right];
    }
  }
  if (y < 0) {
    return null;
  }
  return cal.slope * y + cal.intercept;
}

function emptyOutcome(message: string, rawText: string): ScreenScanOutcome {
  return { profile: null, message: message, rawText: rawText };
}

/** 读取一张屏幕照片，OCR 时间与刻度，再按红蓝像素还原两条过程曲线。 */
export async function analyzeScreenUri(uri: string): Promise<ScreenScanOutcome> {
  if (!canIUse('SystemCapability.AI.OCR.TextRecognition')) {
    return emptyOutcome('设备暂不支持屏幕识别，照片仍会保留', '');
  }
  let file: fs.File | null = null;
  let src: image.ImageSource | null = null;
  let pm: image.PixelMap | null = null;
  try {
    file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    src = image.createImageSource(file.fd);
    const info: image.ImageInfo = await src.getImageInfo();
    let width: number = info.size.width;
    let height: number = info.size.height;
    const edge: number = Math.max(width, height);
    if (edge > 1600) {
      const scale: number = 1600 / edge;
      width = Math.max(1, Math.round(width * scale));
      height = Math.max(1, Math.round(height * scale));
    }
    pm = await src.createPixelMap({
      desiredSize: { width: width, height: height },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    });
    const buffer: ArrayBuffer = new ArrayBuffer(width * height * 4);
    await pm.readPixelsToBuffer(buffer);
    const px: Uint8Array = new Uint8Array(buffer);

    await ensureOcrEngine();
    const ocr: textRecognition.TextRecognitionResult | null = await recognizeDetailed(pm);
    if (ocr === null) {
      return emptyOutcome('屏幕识别失败，照片仍会保留', '');
    }
    const lines: OcrLine[] = flattenOcr(ocr, width, height);
    const rawText: string = lines.map((line: OcrLine): string => line.text).join('\n');
    const rawLines: string = lines.map((line: OcrLine): string =>
      `${line.text}@${line.x0},${line.y0},${line.x1},${line.y1}`).join(' | ');
    hilog.info(0xC0F1, TAG, '屏幕 OCR 原文 size=%{public}dx%{public}d text=%{public}s', width, height, rawText);
    hilog.info(0xC0F1, TAG, '屏幕 OCR 行坐标 %{public}s', rawLines);

    const duration: number = parseDuration(lines, width);
    if (duration <= 0) {
      return emptyOutcome('没认出萃取秒数，照片仍会保留', rawText);
    }
    const mode: string = parseMode(lines);
    const labels: NumericLabel[] = numericLabels(lines, px, width);
    const orderedLabels: NumericLabel[] = labels.slice().sort((a: NumericLabel, b: NumericLabel): number =>
      (a.line.x0 + a.line.x1) - (b.line.x0 + b.line.x1));
    const split: number = axisSplit(orderedLabels, width);
    const pressurePoints: AxisPoint[] = [];
    const flowPoints: AxisPoint[] = [];
    let pressureLabelMaxX: number = 0;
    let flowLabelMinX: number = width;

    orderedLabels.forEach((label: NumericLabel, index: number) => {
      const pressure: boolean = index < split;
      const line: OcrLine = label.line;
      const y: number = inkCenterY(line, px, width, pressure);
      if (pressure) {
        pressurePoints.push({ value: label.value, y: y });
        pressureLabelMaxX = Math.max(pressureLabelMaxX, line.x1);
      } else {
        flowPoints.push({ value: label.value, y: y });
        flowLabelMinX = Math.min(flowLabelMinX, line.x0);
      }
    });
    hilog.info(0xC0F1, TAG, '屏幕刻度分组 压力=%{public}s 流量=%{public}s',
      JSON.stringify(pressurePoints), JSON.stringify(flowPoints));

    const pressureCal: AxisCal | null = fitAxis(pressurePoints);
    const flowCal: AxisCal | null = fitAxis(flowPoints);
    if (pressureCal === null || flowCal === null || pressureLabelMaxX <= 0 || flowLabelMinX >= width) {
      return emptyOutcome('没找到完整的压力/流量刻度，照片仍会保留', rawText);
    }

    let minInkY: number = height;
    let maxInkY: number = 0;
    let minStep: number = height;
    pressurePoints.forEach((p: AxisPoint) => {
      minInkY = Math.min(minInkY, p.y);
      maxInkY = Math.max(maxInkY, p.y);
      minStep = Math.min(minStep, pressureCal.step);
    });
    flowPoints.forEach((p: AxisPoint) => {
      minInkY = Math.min(minInkY, p.y);
      maxInkY = Math.max(maxInkY, p.y);
      minStep = Math.min(minStep, flowCal.step);
    });
    const scanTop: number = Math.max(0, Math.floor(minInkY - minStep * 0.25));
    const scanBottom: number = Math.min(height - 1, Math.ceil(maxInkY + minStep * 0.15));
    const leftFrom: number = pressureLabelMaxX + Math.max(4, Math.round(width * 0.01));
    const rightTo: number = flowLabelMinX - Math.max(2, Math.round(width * 0.005));
    let axisLeft: number = bestAxisColumn(px, width, height, leftFrom, Math.floor(width * 0.55), scanTop, scanBottom);
    let axisRight: number = bestAxisColumn(px, width, height, Math.ceil(width * 0.45), rightTo, scanTop, scanBottom);
    if (axisLeft < 0) {
      axisLeft = pressureLabelMaxX + Math.round(width * 0.055);
    }
    if (axisRight < 0) {
      axisRight = flowLabelMinX - Math.round(width * 0.012);
    }
    axisLeft = Math.max(leftFrom, Math.min(axisLeft, Math.floor(width * 0.55)));
    axisRight = Math.min(rightTo, Math.max(axisRight, Math.ceil(width * 0.45)));
    const graphWidth: number = axisRight - axisLeft;
    hilog.info(0xC0F1, TAG,
      '屏幕曲线边界 width=%{public}d split=%{public}d pressureMaxX=%{public}d flowMinX=%{public}d left=%{public}d right=%{public}d graph=%{public}d',
      width, split, pressureLabelMaxX, flowLabelMinX, axisLeft, axisRight, graphWidth);
    if (graphWidth < width * 0.15 || axisRight <= axisLeft + 4) {
      return emptyOutcome('屏幕曲线区域不清楚，照片仍会保留', rawText);
    }

    const curveTop: number = Math.max(0, Math.floor(minInkY - minStep * 0.55));
    const curveBottom: number = Math.min(height - 1, Math.ceil(maxInkY + minStep * 0.2));
    const redY: number[] = new Array<number>(graphWidth).fill(-1);
    const blueY: number[] = new Array<number>(graphWidth).fill(-1);
    let redColumns: number = 0;
    let blueColumns: number = 0;
    const redGuard: number = Math.max(4, Math.round(pressureCal.step * 0.25));
    for (let gx: number = 2; gx < graphWidth - 2; gx++) {
      const x: number = axisLeft + gx;
      const reds: number[] = [];
      const blues: number[] = [];
      for (let y: number = curveTop; y <= curveBottom; y++) {
        const i: number = (y * width + x) * 4;
        const r: number = px[i];
        const g: number = px[i + 1];
        const b: number = px[i + 2];
        if (r > 70 && r - g > 18 && r - b > 15 && r > g * 1.12 && y < pressureCal.zeroY - redGuard) {
          reds.push(y);
        }
        if (b > 90 && b - r > 28 && b - g > 18 && b > r * 1.18) {
          blues.push(y);
        }
      }
      if (reds.length > 0) {
        const cy: number = curveCenterY(reds);
        if (cy >= 0) {
          redY[gx] = cy;
          redColumns++;
        }
      }
      if (blues.length > 0) {
        const cy: number = topRunCenterY(blues);
        if (cy >= 0) {
          blueY[gx] = cy;
          blueColumns++;
        }
      }
    }

    const hasPressure: boolean = redColumns >= graphWidth * 0.12;
    const hasFlow: boolean = blueColumns >= graphWidth * 0.2;
    if (!hasPressure && !hasFlow) {
      return emptyOutcome('没提取到完整曲线，照片仍会保留', rawText);
    }

    const count: number = Math.max(25, Math.min(61, Math.round(duration * 2) + 1));
    const samples: ScreenSample[] = [];
    let pressureMax: number = 0;
    let flowMax: number = 0;
    for (let i: number = 0; i < count; i++) {
      const ratio: number = i / (count - 1);
      const gx: number = Math.round(ratio * (graphWidth - 1));
      let pressure: number = 0;
      let flow: number = 0;
      if (hasPressure) {
        const v: number | null = valueAt(redY, pressureCal, gx, graphWidth, true);
        pressure = v === null ? 0 : Math.round(Math.max(0, Math.min(20, v)) * 100) / 100;
        pressureMax = Math.max(pressureMax, pressure);
      }
      if (hasFlow) {
        const v: number | null = valueAt(blueY, flowCal, gx, graphWidth, true);
        flow = v === null ? 0 : Math.round(Math.max(0, Math.min(12, v)) * 100) / 100;
        flowMax = Math.max(flowMax, flow);
      }
      samples.push({ ms: Math.round(ratio * duration * 1000), pressure: pressure, flow: flow });
    }

    const profile: ScreenProfile = {
      version: 1,
      duration: duration,
      mode: mode,
      hasPressure: hasPressure,
      hasFlow: hasFlow,
      pressureMax: Math.round(pressureMax * 100) / 100,
      flowMax: Math.round(flowMax * 100) / 100,
      status: hasPressure && hasFlow ? 'ok' : 'partial',
      samples: samples,
      extractedAt: new Date().toISOString()
    };
    const message: string = hasPressure && hasFlow
      ? `已识别 ${duration} 秒和压力/流速曲线`
      : `已识别 ${duration} 秒，${hasPressure ? '流速' : '压力'}曲线不完整`;
    hilog.info(0xC0F1, TAG,
      '屏幕提取 axis=%{public}d..%{public}d 刻度=%{public}d/%{public}d 有效列=%{public}d/%{public}d 时长=%{public}s 压力拟合=%{public}s 流量拟合=%{public}s 压力峰值=%{public}s 流量峰值=%{public}s',
      axisLeft, axisRight, pressurePoints.length, flowPoints.length, redColumns, blueColumns,
      duration.toFixed(2),
      `${pressureCal.slope.toFixed(6)}*y+${pressureCal.intercept.toFixed(6)}`,
      `${flowCal.slope.toFixed(6)}*y+${flowCal.intercept.toFixed(6)}`,
      pressureMax.toFixed(2), flowMax.toFixed(2));
    hilog.info(0xC0F1, TAG, '屏幕提取样本 %{public}s', JSON.stringify(samples));
    return { profile: profile, message: message, rawText: rawText };
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0xC0F1, TAG, '屏幕识别失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return emptyOutcome('屏幕识别失败，照片仍会保留', '');
  } finally {
    if (pm !== null) {
      pm.release();
    }
    if (src !== null) {
      src.release();
    }
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (e) {
        // ignore close error
      }
    }
  }
}

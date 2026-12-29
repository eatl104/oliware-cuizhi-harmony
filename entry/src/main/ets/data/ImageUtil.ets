import { common } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { util } from '@kit.ArkTS';
import { textRecognition } from '@kit.CoreVisionKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { analyzeScreenUri, ensureOcrEngine, releaseOcrEngine, ScreenScanOutcome } from './ScreenScan';
import { ScreenProfile } from '../model/Model';

export { releaseOcrEngine };

const TAG: string = 'CuizhiImage';

function safeClose(f: fs.File | null): void {
  if (f === null) {
    return;
  }
  try {
    fs.closeSync(f);
  } catch (e) {
    // ignore close error
  }
}

/** 从相册选图，最多 maxN 张；取消选择返回空数组。 */
export async function pickPhotoUris(maxN: number): Promise<string[]> {
  try {
    const picker = new photoAccessHelper.PhotoViewPicker();
    const opt = new photoAccessHelper.PhotoSelectOptions();
    opt.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opt.maxSelectNumber = maxN < 1 ? 1 : maxN;
    const res = await picker.select(opt);
    hilog.info(0xC0F1, TAG, 'PhotoViewPicker 返回 %{public}d 张', res.photoUris ? res.photoUris.length : 0);
    if (!res.photoUris || res.photoUris.length === 0) {
      return [];
    }
    return res.photoUris;
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, '选图失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return [];
  }
}

/** 从相册选一张图的 uri。取消选择返回 ''。 */
export async function pickPhotoUri(): Promise<string> {
  const uris: string[] = await pickPhotoUris(1);
  const uri: string = uris.length > 0 ? uris[0] : '';
  return uri;
}

/** 从相册选一张包装图，压到长边 800 的 JPEG，返回 data URI。取消选择返回 ''。 */
export async function pickBeanImage(): Promise<string> {
  const uri: string = await pickPhotoUri();
  if (uri === '') {
    return '';
  }
  try {
    return await compressToDataUri(uri);
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, '压缩图片失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return '';
  }
}

export interface ShotPhotoOutcome {
  /** 压缩后的 JPEG data URI；取消或失败时为空。 */
  img: string;
  /** 屏幕识别结果；照片成功但曲线没识别出来时也有文案。 */
  message: string;
  /** 本机从屏幕还原的时间与曲线；未识别时为 null。 */
  profile: ScreenProfile | null;
}

/** 拍一张咖啡机屏幕，直接写进应用沙箱，不额外存入系统相册。 */
export async function captureShotPhoto(ctx: common.Context): Promise<ShotPhotoOutcome> {
  if (!canIUse('SystemCapability.Multimedia.Camera.Core')) {
    return { img: '', message: '设备暂不支持拍照', profile: null };
  }
  const path: string = `${ctx.cacheDir}/cuizhi-shot-${Date.now()}.jpg`;
  try {
    const f = fs.createRandomAccessFileSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
    f.close();
    const profile: cameraPicker.PickerProfile = {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
      saveUri: fileUri.getUriFromPath(path)
    };
    const res: cameraPicker.PickerResult | undefined =
      await cameraPicker.pick(ctx, [cameraPicker.PickerMediaType.PHOTO], profile);
    if (res === undefined || res.resultCode !== 0) {
      return { img: '', message: '', profile: null };
    }
    const uri: string = res.resultUri || fileUri.getUriFromPath(path);
    const img: string = await compressToDataUri(uri, 1600, 85);
    if (img === '') {
      return { img: '', message: '照片处理失败，请重试', profile: null };
    }
    const scan: ScreenScanOutcome = await analyzeScreenUri(uri);
    return { img: img, message: scan.message, profile: scan.profile };
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, '拍照失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return { img: '', message: '拍照失败，请稍后再试', profile: null };
  } finally {
    try {
      fs.unlinkSync(path);
    } catch (e) {
      // 临时文件删不掉不影响记录，也不要把取消当失败。
    }
  }
}

/** 从相册选一张咖啡机屏幕照片，压缩后随记录保存。 */
export async function pickShotPhoto(): Promise<ShotPhotoOutcome> {
  const uri: string = await pickPhotoUri();
  if (uri === '') {
    return { img: '', message: '', profile: null };
  }
  try {
    const img: string = await compressToDataUri(uri, 1600, 85);
    if (img === '') {
      return { img: '', message: '照片处理失败，请重试', profile: null };
    }
    const scan: ScreenScanOutcome = await analyzeScreenUri(uri);
    return { img: img, message: scan.message, profile: scan.profile };
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, '相册照片处理失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return { img: '', message: '照片处理失败，请重试', profile: null };
  }
}

/** 对已经随记录保存的照片（支持本地沙箱 URI/路径或 JPEG data URI）重新做本机屏幕识别。 */
export async function scanShotDataUri(ctx: common.Context, photoRef: string): Promise<ScreenScanOutcome> {
  const empty: ScreenScanOutcome = { profile: null, message: '照片无法重新识别', rawText: '' };
  if (!photoRef) {
    return empty;
  }
  const prefix: string = 'data:image/jpeg;base64,';
  if (!photoRef.startsWith(prefix)) {
    try {
      return await analyzeScreenUri(photoRef);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0xC0F1, TAG, '本地照片重新识别失败 code=%{public}d msg=%{public}s', err.code, err.message);
      return empty;
    }
  }
  const path: string = `${ctx.cacheDir}/cuizhi-rescan-${Date.now()}.jpg`;
  let file: fs.File | null = null;
  try {
    const bytes: Uint8Array = new util.Base64Helper().decodeSync(photoRef.substring(prefix.length));
    const buffer: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, buffer);
    fs.fsyncSync(file.fd);
    fs.closeSync(file);
    file = null;
    return await analyzeScreenUri(path);
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0xC0F1, TAG, '重新识别失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return empty;
  } finally {
    safeClose(file);
    try {
      fs.unlinkSync(path);
    } catch (e) {
      // 临时文件清不掉不影响识别结果。
    }
  }
}

export interface ScanOutcome {
  /** 压缩后的包装图 data URI，识别失败也保留 */
  img: string;
  /** 识别出的原始文字，失败为空 */
  text: string;
  /** 失败原因：'' 成功；'no-ocr' 系统无此能力；'ocr:<code>' 识别报错；'open:<code>' 打不开图 */
  err: string;
}

export interface OcrOutcome {
  text: string;
  err: string;
}

/**
 * 选最多 maxN 张包装图，边压缩存档边本机 OCR。OCR 只取文字，不上传。
 * 取消选择返回空数组。
 */
export async function pickAndScanBeanPhotos(maxN: number): Promise<ScanOutcome[]> {
  const uris: string[] = await pickPhotoUris(maxN);
  const outs: ScanOutcome[] = [];
  for (let i = 0; i < uris.length; i++) {
    const uri: string = uris[i];
    let img = '';
    try {
      img = i === 0 ? await compressToDataUri(uri) : '';
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '压缩图片失败 code=%{public}d msg=%{public}s', err.code, err.message);
    }
    const ocr: OcrOutcome = await recognizeTextFromUri(uri);
    hilog.info(0x0000, TAG, '第 %{public}d 张：%{public}d 字 err=%{public}s', i + 1, ocr.text.length,
      ocr.err);
    outs.push({ img: img, text: ocr.text, err: ocr.err });
  }
  return outs;
}

export async function recognizeTextFromUri(uri: string): Promise<OcrOutcome> {
  if (!canIUse('SystemCapability.AI.OCR.TextRecognition')) {
    hilog.warn(0x0000, TAG, '本机没有 OCR 能力');
    return { text: '', err: 'no-ocr' };
  }
  await ensureOcrEngine();
  let file: fs.File | null = null;
  let src: image.ImageSource | null = null;
  let pm: image.PixelMap | null = null;
  try {
    file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    src = image.createImageSource(file.fd);
    const info: image.ImageInfo = await src.getImageInfo();
    let w: number = info.size.width;
    let h: number = info.size.height;
    const maxEdge: number = Math.max(w, h);
    // 长边 1600 足够认包装上的小字，再大只会拖慢甚至超时
    if (maxEdge > 1600) {
      const sc: number = 1600 / maxEdge;
      w = Math.max(1, Math.round(w * sc));
      h = Math.max(1, Math.round(h * sc));
    }
    pm = await src.createPixelMap({
      desiredSize: { width: w, height: h },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    });
    hilog.info(0x0000, TAG, 'OCR 输入 %{public}dx%{public}d', w, h);
    try {
      const res: textRecognition.TextRecognitionResult =
        await textRecognition.recognizeText({ pixelMap: pm }, { isDirectionDetectionSupported: true });
      hilog.info(0x0000, TAG, 'OCR 完成，%{public}d 字', res.value.length);
      return { text: res.value, err: '' };
    } catch (e1) {
      const err1 = e1 as BusinessError;
      hilog.error(0x0000, TAG, 'OCR 失败 code=%{public}d msg=%{public}s，关掉方向检测重试', err1.code, err1.message);
      try {
        const res2: textRecognition.TextRecognitionResult =
          await textRecognition.recognizeText({ pixelMap: pm }, { isDirectionDetectionSupported: false });
        hilog.info(0x0000, TAG, 'OCR 重试完成，%{public}d 字', res2.value.length);
        return { text: res2.value, err: '' };
      } catch (e2) {
        const err2 = e2 as BusinessError;
        hilog.error(0x0000, TAG, 'OCR 再失败 code=%{public}d msg=%{public}s，用默认配置重试', err2.code, err2.message);
        const res3: textRecognition.TextRecognitionResult = await textRecognition.recognizeText({ pixelMap: pm });
        hilog.info(0x0000, TAG, 'OCR 第三次完成，%{public}d 字', res3.value.length);
        return { text: res3.value, err: '' };
      }
    }
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, 'OCR/解码失败 code=%{public}d msg=%{public}s', err.code, err.message);
    const code: string = err.code === undefined ? '' : String(err.code);
    return { text: '', err: code === '' ? 'ocr' : `ocr:${code}` };
  } finally {
    if (pm !== null) {
      pm.release();
    }
    if (src !== null) {
      src.release();
    }
    safeClose(file);
  }
}

export async function compressToDataUri(uri: string, maxEdge: number = 800, quality: number = 82): Promise<string> {
  hilog.info(0xC0F1, TAG, '照片压缩开始 edge=%{public}d quality=%{public}d', maxEdge, quality);
  let file: fs.File | null = null;
  let src: image.ImageSource | null = null;
  let pm: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    src = image.createImageSource(file.fd);
    const info: image.ImageInfo = await src.getImageInfo();
    hilog.info(0xC0F1, TAG, '原图尺寸=%{public}dx%{public}d', info.size.width, info.size.height);
    let w: number = info.size.width;
    let h: number = info.size.height;
    const edge: number = Math.max(w, h);
    const limit: number = maxEdge > 0 ? maxEdge : 800;
    if (edge > limit) {
      const sc: number = limit / edge;
      w = Math.max(1, Math.round(w * sc));
      h = Math.max(1, Math.round(h * sc));
    }
    pm = await src.createPixelMap({ desiredSize: { width: w, height: h } });
    hilog.info(0xC0F1, TAG, 'PixelMap 已解码=%{public}dx%{public}d', w, h);
    packer = image.createImagePacker();
    const opt: image.PackingOption = { format: 'image/jpeg', quality: quality };
    const buf: ArrayBuffer = await packer.packing(pm, opt);
    const b64: string = new util.Base64Helper().encodeToStringSync(new Uint8Array(buf), util.Type.BASIC);
    hilog.info(0xC0F1, TAG, '照片压缩完成 bytes=%{public}d', buf.byteLength);
    return `data:image/jpeg;base64,${b64}`;
  } finally {
    if (packer !== null) {
      packer.release();
    }
    if (pm !== null) {
      pm.release();
    }
    if (src !== null) {
      src.release();
    }
    safeClose(file);
  }
}

/** 把卡片快照存进相册。返回给用户看的一句话。 */
export async function savePixelMapToAlbum(ctx: common.Context, pm: image.PixelMap, dateText: string): Promise<string> {
  const path: string = `${ctx.cacheDir}/cuizhi-card-${Date.now()}.png`;
  let packer: image.ImagePacker | null = null;
  try {
    packer = image.createImagePacker();
    const opt: image.PackingOption = { format: 'image/png', quality: 100 };
    const buf: ArrayBuffer = await packer.packing(pm, opt);
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, buf);
      fs.fsyncSync(f.fd);
    } finally {
      safeClose(f);
    }

    const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
    const cfg: photoAccessHelper.PhotoCreationConfig = {
      title: `豆迹卡片_${dateText}`,
      fileNameExtension: 'png',
      photoType: photoAccessHelper.PhotoType.IMAGE
    };
    const uris: string[] = await helper.showAssetsCreationDialog([path], [cfg]);
    if (!uris || uris.length === 0) {
      return '已取消保存';
    }
    const dst = fs.openSync(uris[0], fs.OpenMode.WRITE_ONLY);
    try {
      fs.writeSync(dst.fd, buf);
      fs.fsyncSync(dst.fd);
    } finally {
      safeClose(dst);
    }
    return '已保存到相册';
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(0x0000, TAG, '存相册失败 code=%{public}d msg=%{public}s', err.code, err.message);
    return '保存失败，请稍后再试';
  } finally {
    if (packer !== null) {
      packer.release();
    }
    try {
      fs.unlinkSync(path);
    } catch (e) {
      // 临时文件删不掉不影响结果
    }
  }
}

/**
 * 萃取详情分享长图卡片组件：
 * - 支持一键截图存系统相册、单条分享 JSON/文字摘要复制与导出、屏幕曲线重识别与 AI 调参诊断；
 * - 完整适配曜石金深色主题与浅色主题，显示翻译后的方案中文名。
 */
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { savePixelMapToAlbum, scanShotDataUri } from '../data/ImageUtil';
import { AiAnalysisResult, requestAiBrewAnalysis } from '../data/AiClient';
import { Bean, ScreenProfile, Sensory, Shot, Taster, Theme, themeOf } from '../model/Model';
import {
  analyzeScreenProfile, buildAiBrewPrompt, buildShotShareText, buildSingleShotExport,
  copyScreenProfile, CurveAnalytics, derive, iso, preShort, segBrief, sensoryStr,
  shotBeanAge, shotProfileLabel, shotRow, SingleShotExportDoc, starStr
} from '../model/Logic';
import { ScreenProfileSection } from './CurveCharts';

const TAG: string = 'CuizhiShareCard';

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(36)
  .fontSize(12.5)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(10)
  .border({ width: 1, color: line })
}

@Component
export struct ShareCardOverlay {
  @Prop shot: Shot = {
    id: '', createdAt: '', schema: '', beanId: '', presetId: 'kd360x',
    dose: '', grind: '', temp: '', yield: '', time: '', mode: '恒压',
    pressure: '', curve: '', pre: '', ramp: '', rpm: '', grindNote: '',
    misc: '', segs: [], segKind: 'pressure', opMode: '预设分段',
    taste: [], star: 0, sensory: { acidity: 0, sweetness: 0, body: 0, aftertaste: 0, bitterness: 0 },
    defects: [], note: '', tasters: [], machine: { espresso: '', grinder: '' },
    beanAge: 0, updatedAt: 0
  };
  @Prop beanName: string = '已删除豆子';
  @Prop beanRoast: string = '—';
  @Prop beanRoastDate: string = '';
  @Prop nickname: string = '';
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 300;
  @Prop compareProfile: ScreenProfile | null = null;
  @Prop compareLabel: string = '';
  @Prop aiBaseUrl: string = '';
  @Prop aiApiKey: string = '';
  @Prop aiModel: string = '';
  @Prop profileAliases: Record<string, string> = {};

  getBeanObj: () => Bean | null = (): Bean | null => null;
  getSameBeanShots: () => Shot[] = (): Shot[] => [];
  onClose: () => void = () => {};
  onPreviewPhoto: (photoUri: string) => void = () => {};
  onProfileUpdated: (shotId: string, profile: ScreenProfile) => void = () => {};
  onAppendNote: (shotId: string, extraText: string) => void = () => {};
  onExportSingleShot: (shot: Shot) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State scanBusy: boolean = false;
  @State aiBusy: boolean = false;
  @State aiResultText: string = '';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isDarkTheme(): boolean {
    return this.themeName === 'obsidian' || this.themeName === 'dark';
  }

  private beanAge(): number {
    return shotBeanAge(this.getBeanObj(), this.shot);
  }

  private hasSensory(s: Sensory | null): boolean {
    if (s === null) {
      return false;
    }
    return s.acidity + s.sweetness + s.body + s.aftertaste + s.bitterness > 0;
  }

  private profileTitle(): string {
    return shotProfileLabel(this.shot, this.profileAliases);
  }

  private curveHighlightText(): string {
    if (this.shot.screenProfile === undefined) {
      return '—';
    }
    const cs: CurveAnalytics = analyzeScreenProfile(this.shot.screenProfile);
    const drip: string = cs.firstDripSec >= 0 ? `${cs.firstDripSec.toFixed(1)}s` : '—';
    return `${drip} · ${this.shot.screenProfile.pressureMax.toFixed(1)} bar`;
  }

  private curveFlowQualityText(): string {
    if (this.shot.screenProfile === undefined) {
      return '—';
    }
    const cs: CurveAnalytics = analyzeScreenProfile(this.shot.screenProfile);
    const flowStr: string = cs.hasLiquidFlow ? `${cs.avgLiquidFlow.toFixed(1)} g/s` : `${this.shot.screenProfile.flowMax.toFixed(1)} ml/s`;
    return cs.channelingMs >= 0 ? `${flowStr} · 疑似通道` : `${flowStr} · 稳定`;
  }

  private copyPlainText(text: string): boolean {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setDataSync(data);
      return true;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'copy text failed: %{public}s', JSON.stringify(e));
      return false;
    }
  }

  private handleCopyShareJson(): void {
    const payload: SingleShotExportDoc = buildSingleShotExport(
      this.shot, this.getBeanObj(), this.shot.machine, this.profileAliases
    );
    if (this.copyPlainText(JSON.stringify(payload))) {
      this.onToast('已复制单条分享 JSON（可在网页版或另一台手机直接导入）');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private handleCopyShareText(): void {
    const text: string = buildShotShareText(this.shot, this.getBeanObj(), this.profileAliases);
    if (this.copyPlainText(text)) {
      this.onToast('已复制文字摘要，可直接发微信/社群');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private async handleSaveAlbum(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let pm: image.PixelMap | null = null;
    try {
      pm = await this.getUIContext().getComponentSnapshot().get('shareCard');
      const msg: string = await savePixelMapToAlbum(ctx, pm, iso(new Date(this.shot.createdAt)));
      this.onToast(msg);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '卡片截图失败 code=%{public}d msg=%{public}s', err.code, err.message);
      this.onToast('生成卡片失败，请稍后再试');
    } finally {
      if (pm !== null) {
        pm.release();
      }
    }
  }

  private async handleRescan(): Promise<void> {
    if (this.scanBusy || !this.shot.photo) {
      return;
    }
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.scanBusy = true;
    try {
      const out = await scanShotDataUri(ctx, this.shot.photo || '');
      if (out.profile === null) {
        this.onToast(out.message);
        return;
      }
      const clean: ScreenProfile | undefined = copyScreenProfile(out.profile);
      if (clean !== undefined) {
        this.onProfileUpdated(this.shot.id, clean);
      }
      this.onToast(out.message);
    } finally {
      this.scanBusy = false;
    }
  }

  private handleCopyForAi(): void {
    const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
    if (this.copyPlainText(prompt)) {
      this.onToast('已复制完整诊断提示词，去粘贴给 DeepSeek / 豆包 / Gemini 即可');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private async handleRunAiAnalysis(): Promise<void> {
    if (this.aiBusy) {
      return;
    }
    if (this.aiBaseUrl.trim() === '' || this.aiApiKey.trim() === '') {
      const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
      if (this.copyPlainText(prompt)) {
        this.onToast('未配 AI Key，已自动复制提示词到剪贴板（也可在设置填写 API 直出）');
      } else {
        this.onToast('请先在设置页填写 AI 接口地址与 API Key');
      }
      return;
    }
    this.aiBusy = true;
    this.aiResultText = '';
    const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
    const res: AiAnalysisResult = await requestAiBrewAnalysis(this.aiBaseUrl, this.aiApiKey, this.aiModel, prompt);
    this.aiBusy = false;
    if (!res.ok) {
      this.onToast(res.error);
      return;
    }
    this.aiResultText = res.text;
  }

  @Builder
  cardKV(k: string, v: string) {
    Column() {
      Text(k).fontSize(9.5).fontColor(this.t().muted)
      Text(v).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 2 })
    }
    .width('48.5%')
    .padding(9)
    .backgroundColor(this.t().soft)
    .border({ width: 1, color: this.t().line })
    .borderRadius(8)
    .margin({ bottom: 7 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  cardBody() {
    Column() {
      Column() {
        Text('萃志 · ESPRESSO LOG').fontSize(10.5).fontColor('#DBBB7D').letterSpacing(1.2)
        Text(this.beanName !== '已删除豆子' ? this.beanName : (this.shot.machineShotFile || '未关联豆卡'))
          .fontSize(24).fontWeight(FontWeight.Bold).fontColor('#F0EDE6').margin({ top: 6 })
        Text(`${iso(new Date(this.shot.createdAt))}  ·  ${this.beanRoast}  ·  养豆第 ${this.beanAge()} 天`)
          .fontSize(11.5).fontColor(this.isDarkTheme() ? '#999995' : '#B9C9DB').margin({ top: 5 })
        Text(`机型 ${(this.shot.machine.espresso || '').split(' · ')[0]} + ${(this.shot.machine.grinder || '').split(' · ')[0]}`)
          .fontSize(9.5).fontColor(this.isDarkTheme() ? '#6D6C68' : '#8FA6BF').margin({ top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .backgroundColor(this.isDarkTheme() ? '#0C0C0B' : '#1F3A5F')
      .border({ width: this.isDarkTheme() ? 1 : 0, color: '#272726' })
      .borderRadius(10)

      Column() {
        Row() {
          Text(`萃取设定 · ${this.shot.mode}${this.profileTitle() !== '' ? ` · ${this.profileTitle()}` : ''}`)
            .fontSize(11).fontColor(this.t().muted)
        }
        .width('100%')
        Text(this.profileTitle() !== '' ? this.profileTitle() : segBrief(shotRow(this.shot)))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 3 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .backgroundColor(this.t().soft)
      .border({ width: 1, color: this.t().line })
      .margin({ top: 10 })
      .borderRadius(10)

      Row() {
        Text(starStr(this.shot.star)).fontSize(20).fontColor(this.isDarkTheme() ? '#DBBB7D' : '#B8862F')
        Blank()
        Text('总体满意度').fontSize(10.5).fontColor(this.t().muted)
      }
      .width('100%')
      .padding(10)
      .backgroundColor(this.isDarkTheme() ? '#1C1A15' : '#FAF5EA')
      .border({ width: 1, color: this.isDarkTheme() ? '#3A3222' : '#EFE3C8' })
      .borderRadius(10)
      .margin({ top: 8 })

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
        this.cardKV('粉量 → 液重', `${this.shot.dose || '—'} → ${this.shot.yield || '—'} g`)
        this.cardKV('萃取时间', `${this.shot.time || '—'} s`)
        this.cardKV('研磨度', this.shot.grind || '—')
        this.cardKV('水温', `${this.shot.temp || '—'} ℃`)
        this.cardKV('预浸', preShort(this.shot.pre))
        this.cardKV('粉液比 / 流速', `${derive(this.shot.dose, this.shot.yield, this.shot.time).ratio} · ${derive(this.shot.dose, this.shot.yield, this.shot.time).flow}`)
        if (this.shot.screenProfile !== undefined) {
          this.cardKV('首滴 / 峰值压', this.curveHighlightText())
          this.cardKV('液流 / 通道', this.curveFlowQualityText())
        }
      }
      .width('100%')
      .margin({ top: 8 })

      if (this.shot.screenProfile !== undefined) {
        ScreenProfileSection({
          profile: this.shot.screenProfile,
          shot: this.shot,
          themeName: this.themeName,
          chartWidth: this.chartWidth,
          compareProfile: this.compareProfile,
          compareLabel: this.compareLabel
        })
      }

      if ((this.shot.taste || []).length > 0) {
        Text('风味').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 12 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.shot.taste, (w: string) => {
            Text(w).fontSize(11.5).fontColor(this.isDarkTheme() ? '#8AD6BB' : '#2E6B62')
              .backgroundColor(this.isDarkTheme() ? '#102218' : '#EEF4F1')
              .border({ width: 1, color: this.isDarkTheme() ? '#235737' : '#BCD6CD' })
              .borderRadius(12)
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .margin({ right: 6, bottom: 6 })
          }, (w: string) => `sc-${w}`)
        }
        .width('100%').margin({ top: 5 })
      }

      if (this.hasSensory(this.shot.sensory) || (this.shot.defects || []).length > 0) {
        Text('五维 / 缺陷').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 10 })
        Text(sensoryStr(this.shot.sensory)).fontSize(11.5).fontColor(this.t().muted).margin({ top: 3 })
        if ((this.shot.defects || []).length > 0) {
          Text(`⚠ 缺陷：${this.shot.defects.join(' / ')}`).fontSize(11.5).fontColor(this.t().danger).margin({ top: 3 })
        }
      }

      if (this.shot.note !== '') {
        Text('备注').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 10 })
        Text(this.shot.note).fontSize(12).fontColor(this.t().ink).lineHeight(19).margin({ top: 3 })
      }

      if (this.shot.tasters.length > 0) {
        Text('品鉴').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 10 })
        ForEach(this.shot.tasters, (t: Taster) => {
          Text(`${t.who}：${t.text}`).fontSize(11.5).fontColor(this.t().muted).margin({ top: 2 })
        }, (t: Taster, i: number) => `dt-${i}`)
      }

      Divider().color(this.t().line).margin({ top: 14, bottom: 8 })
      Row() {
        Text(`记录：${this.nickname || 'disx'}`).fontSize(10.5).fontColor(this.t().ink)
        Blank()
        Text('萃志 出品').fontSize(9.5).fontColor(this.t().brand)
          .backgroundColor(this.t().soft)
          .borderRadius(9)
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
      }
      .width('100%')
      Text('参数与品鉴为家用简化参考 · 非专业检测').fontSize(8.5).fontColor(this.t().faint).margin({ top: 5 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(14)
    .id('shareCard')
  }

  build() {
    Column() {
      Row() {
        Text('‹ 返回').fontSize(14).fontColor(this.t().brand)
          .padding({ top: 6, bottom: 6, right: 10 })
          .onClick(() => this.onClose())
        Blank()
        Text('保存到相册').fontSize(13).fontColor(this.t().brand)
          .padding({ top: 6, bottom: 6, left: 10 })
          .onClick(() => this.handleSaveAlbum())
      }
      .width('100%')
      .padding({ bottom: 8 })

      Scroll() {
        Column() {
          // 单条记录分享栏（与网页版互通）
          Row({ space: 6 }) {
            Button('复制分享 JSON')
              .softBtn(this.t().soft, this.t().brand, this.t().line)
              .layoutWeight(1)
              .onClick(() => this.handleCopyShareJson())
            Button('复制文字')
              .softBtn(this.t().soft, this.t().ink, this.t().line)
              .layoutWeight(0.85)
              .onClick(() => this.handleCopyShareText())
            Button('导出 JSON')
              .softBtn(this.t().soft, this.t().ink, this.t().line)
              .layoutWeight(0.9)
              .onClick(() => this.onExportSingleShot(this.shot))
          }
          .width('100%').margin({ bottom: 8 })

          Row({ space: 8 }) {
            Button('复制给 AI 诊断')
              .softBtn(this.t().soft, this.t().ink, this.t().line)
              .layoutWeight(1).height(36)
              .onClick(() => this.handleCopyForAi())
            Button(this.aiBusy ? 'AI 分析中…' : 'AI 调参分析')
              .layoutWeight(1).height(36).fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
              .enabled(!this.aiBusy)
              .onClick(() => this.handleRunAiAnalysis())
          }
          .width('100%').margin({ bottom: 8 })

          if (this.aiResultText !== '') {
            Column({ space: 6 }) {
              Row() {
                Text('AI 调参诊断建议').fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
                Blank()
                Text('追加到备注')
                  .fontSize(12).fontColor(this.t().ok).padding({ left: 8, right: 4 })
                  .onClick(() => {
                    this.onAppendNote(this.shot.id, `[AI建议] ${this.aiResultText}`);
                    this.onToast('已追加到本杯备注');
                  })
                Text('收起')
                  .fontSize(12).fontColor(this.t().faint).padding({ left: 6 })
                  .onClick(() => { this.aiResultText = ''; })
              }.width('100%')
              Text(this.aiResultText)
                .fontSize(12.5).fontColor(this.t().ink).lineHeight(19).width('100%')
            }
            .width('100%').padding(12).backgroundColor(this.t().card)
            .border({ width: 1, color: this.t().brand }).borderRadius(12)
            .margin({ bottom: 10 })
          }

          if (this.shot.photo) {
            Button(this.scanBusy ? '正在识别屏幕曲线…' :
              (this.shot.screenProfile ? '重新识别屏幕曲线' : '从照片提取曲线'))
              .softBtn(this.t().okbg, this.t().ok, this.t().line)
              .width('100%').height(38).margin({ bottom: 8 })
              .enabled(!this.scanBusy)
              .onClick(() => this.handleRescan())
          }
          this.cardBody()
          Blank().height(16)
        }
        .width(this.isWide ? 620 : '100%')
        .constraintSize({ maxWidth: 620 })
      }
      .layoutWeight(1).scrollBar(BarState.Off)
      .align(Alignment.Center)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 10 })
    .backgroundColor(this.t().bg)
  }
}

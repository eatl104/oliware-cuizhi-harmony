/**
 * 萃取详情分享长图卡片组件：支持一键截图存系统相册、屏幕曲线重识别与原图全屏预览。
 */
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { savePixelMapToAlbum, scanShotDataUri } from '../data/ImageUtil';
import { Bean, ScreenProfile, Sensory, Shot, Taster, Theme, themeOf } from '../model/Model';
import {
  ageOn, copyScreenProfile, derive, iso, preShort, segBrief, sensoryStr, shotRow, starStr
} from '../model/Logic';
import { ScreenProfileSection, ShotFlowSection } from './CurveCharts';

const TAG: string = 'CuizhiShareCard';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(8)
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
  @Prop themeName: string = 'classic';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 300;

  onClose: () => void = () => {};
  onPreviewPhoto: (photoUri: string) => void = () => {};
  onProfileUpdated: (shotId: string, profile: ScreenProfile) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State scanBusy: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private beanAge(): number {
    if (this.beanRoastDate === '') {
      return this.shot.beanAge || 0;
    }
    return ageOn(this.beanRoastDate, this.shot.createdAt);
  }

  private hasSensory(s: Sensory | null): boolean {
    if (s === null) {
      return false;
    }
    return s.acidity + s.sweetness + s.body + s.aftertaste + s.bitterness > 0;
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

  @Builder
  cardKV(k: string, v: string) {
    Column() {
      Text(k).fontSize(9.5).fontColor(this.t().muted)
      Text(v).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 2 })
    }
    .width('48.5%')
    .padding(9)
    .backgroundColor(this.t().soft)
    .borderRadius(8)
    .margin({ bottom: 7 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  cardBody() {
    Column() {
      Column() {
        Text('萃志').fontSize(11).fontColor('#E9C877').letterSpacing(1)
        Text(this.beanName).fontSize(25).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').margin({ top: 6 })
        Text(`${iso(new Date(this.shot.createdAt))}  ·  ${this.beanRoast}  ·  养豆第 ${this.beanAge()} 天`)
          .fontSize(11.5).fontColor('#B9C9DB').margin({ top: 5 })
        Text(`机型 ${(this.shot.machine.espresso || '').split(' · ')[0]} + ${(this.shot.machine.grinder || '').split(' · ')[0]}`)
          .fontSize(9.5).fontColor('#8FA6BF').margin({ top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .backgroundColor('#1F3A5F')

      Column() {
        Row() {
          Text('萃取设定 · ' + this.shot.mode).fontSize(11).fontColor(this.t().muted)
        }
        .width('100%')
        Text(segBrief(shotRow(this.shot)))
          .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 3 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .backgroundColor(this.t().soft)
      .margin({ top: 10 })
      .borderRadius(10)

      Row() {
        Text(starStr(this.shot.star)).fontSize(20).fontColor('#B8862F')
        Blank()
        Text('总体满意度').fontSize(10.5).fontColor(this.t().muted)
      }
      .width('100%')
      .padding(10)
      .backgroundColor('#FAF5EA')
      .borderRadius(10)
      .margin({ top: 8 })

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
        this.cardKV('粉量 → 液重', `${this.shot.dose || '—'} → ${this.shot.yield || '—'} g`)
        this.cardKV('萃取时间', `${this.shot.time || '—'} s`)
        this.cardKV('研磨度', this.shot.grind || '—')
        this.cardKV('水温', `${this.shot.temp || '—'} ℃`)
        this.cardKV('预浸', preShort(this.shot.pre))
        this.cardKV('粉液比 / 流速', `${derive(this.shot.dose, this.shot.yield, this.shot.time).ratio} · ${derive(this.shot.dose, this.shot.yield, this.shot.time).flow}`)
      }
      .width('100%')
      .margin({ top: 8 })

      if (this.shot.screenProfile !== undefined) {
        ScreenProfileSection({
          profile: this.shot.screenProfile,
          themeName: this.themeName,
          chartWidth: this.chartWidth
        })
      }

      ShotFlowSection({
        samples: this.shot.flowSamples || [],
        themeName: this.themeName
      })

      if (this.shot.photo) {
        Column() {
          Row() {
            Text('咖啡机屏幕').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Blank()
            Text('原始记录 · 可放大').tinyText(this.t().faint)
          }
          .width('100%')
          Image(this.shot.photo)
            .width('100%').height(300)
            .objectFit(ImageFit.Contain)
            .backgroundColor(this.t().field)
            .borderRadius(8)
            .margin({ top: 7 })
            .onClick(() => this.onPreviewPhoto(this.shot.photo || ''))
          if (!this.shot.screenProfile) {
            Text('尚未提取屏幕曲线，可点上方「从照片提取曲线」。').tinyText(this.t().faint).margin({ top: 5 })
          }
        }
        .width('100%').padding(12).backgroundColor(this.t().soft)
        .borderRadius(10).margin({ top: 8 })
      }

      if ((this.shot.taste || []).length > 0) {
        Text('风味').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 12 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.shot.taste, (w: string) => {
            Text(w).fontSize(11.5).fontColor('#2E6B62')
              .backgroundColor('#EEF4F1')
              .border({ width: 1, color: '#BCD6CD' })
              .borderRadius(12)
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .margin({ right: 6, bottom: 6 })
          }, (w: string) => `sc-${w}`)
        }
        .width('100%')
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

/**
 * 共享图表与进度条组件：流速柱状图、咖啡机屏幕压力/流量双曲线、养豆适饮期进度条。
 */
import { FlowSample, ScreenProfile, ScreenSample, Theme, themeOf } from '../model/Model';
import { daysSince, restWindow } from '../model/Logic';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

export function flowPeakOf(samples: FlowSample[]): number {
  let m: number = 0;
  samples.forEach((p: FlowSample) => {
    if (p.flow > m) {
      m = p.flow;
    }
  });
  return m;
}

export function flowSpanOf(samples: FlowSample[]): number {
  return samples.length > 0 ? samples[samples.length - 1].ms : 0;
}

@Component
export struct ShotFlowBars {
  @Prop samples: FlowSample[] = [];
  @Prop barHeight: number = 22;
  @Prop ink: string = '#1f3a5f';

  build() {
    Row({ space: 1 }) {
      ForEach(this.samples, (p: FlowSample, i: number) => {
        Column()
          .layoutWeight(1)
          .height(flowPeakOf(this.samples) > 0
            ? Math.max(2, Math.min(this.barHeight, 2 + p.flow / flowPeakOf(this.samples) * (this.barHeight - 2)))
            : 2)
          .backgroundColor(this.ink)
          .opacity(0.35 + 0.65 * (i + 1) / Math.max(1, this.samples.length))
          .borderRadius(1)
      }, (p: FlowSample, i: number) => `${i}:${p.ms}:${p.flow.toFixed(2)}`)
    }
    .width('100%')
    .height(this.barHeight)
    .alignItems(VerticalAlign.Bottom)
  }
}

@Component
export struct ShotFlowSection {
  @Prop samples: FlowSample[] = [];
  @Prop themeName: string = 'classic';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  build() {
    Column() {
      Row() {
        Text('流速曲线').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Text(this.samples.length >= 2 ? '0.5 秒/格' : '未采集').tinyText(this.t().faint)
      }
      .width('100%')
      if (this.samples.length >= 2) {
        Column() {
          ShotFlowBars({ samples: this.samples, barHeight: 44, ink: this.t().brand })
        }
        .width('100%')
        .padding({ left: 6, right: 6, top: 8, bottom: 6 })
        .backgroundColor(this.t().field)
        .borderRadius(8)
        .margin({ top: 7 })

        Row() {
          Text('0s').tinyText(this.t().faint)
          Blank()
          Text(`峰值 ${flowPeakOf(this.samples).toFixed(2)} g/s`).tinyText(this.t().faint)
          Blank()
          Text(`${(flowSpanOf(this.samples) / 1000).toFixed(1)}s`).tinyText(this.t().faint)
        }
        .width('100%')
        .margin({ top: 4 })
      } else {
        Text('这杯没有保存流速曲线').tinyText(this.t().faint).margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.t().soft)
    .borderRadius(10)
    .margin({ top: 8 })
  }
}

@Component
export struct ScreenProfileSection {
  @Prop profile: ScreenProfile = {
    version: 1,
    duration: 0,
    mode: '',
    hasPressure: false,
    hasFlow: false,
    pressureMax: 0,
    flowMax: 0,
    status: 'partial',
    samples: [],
    extractedAt: ''
  };
  @Prop themeName: string = 'classic';
  @Prop chartWidth: number = 280;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private chartPoints(width: number, height: number, pressure: boolean): Array<Array<number>> {
    const points: Array<Array<number>> = [];
    const peak: number = pressure ? this.profile.pressureMax : this.profile.flowMax;
    const scale: number = peak > 0 ? peak : 1;
    const duration: number = this.profile.duration > 0 ? this.profile.duration : 1;
    this.profile.samples.forEach((s: ScreenSample) => {
      const x: number = 2 + Math.max(0, Math.min(1, s.ms / 1000 / duration)) * (width - 4);
      const v: number = pressure ? s.pressure : s.flow;
      const y: number = height - 3 - Math.max(0, Math.min(1, v / scale)) * (height - 6);
      points.push([x, y]);
    });
    return points;
  }

  build() {
    Column() {
      Row() {
        Text('屏幕压力 / 流量').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Text('图片识别 · 约值').tinyText(this.t().faint)
      }
      .width('100%')

      Row({ space: 8 }) {
        Text(`萃取 ${this.profile.duration}s`)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.t().ink)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.t().card)
          .borderRadius(7)
        if (this.profile.mode !== '') {
          Text(this.profile.mode)
            .fontSize(11.5)
            .fontColor(this.t().muted)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.t().card)
            .borderRadius(7)
        }
      }
      .width('100%')
      .margin({ top: 7 })

      Column() {
        Row() {
          Text(`压力 ${this.profile.hasPressure ? this.profile.pressureMax.toFixed(1) : '—'} bar`)
            .fontSize(10.5)
            .fontColor('#C9533E')
          Blank()
          Text(`流量 ${this.profile.hasFlow ? this.profile.flowMax.toFixed(1) : '—'} ml/s`)
            .fontSize(10.5)
            .fontColor('#3D79B8')
        }
        .width('100%')

        Stack() {
          if (this.profile.hasPressure) {
            Polyline({ width: this.chartWidth, height: 132 })
              .points(this.chartPoints(this.chartWidth, 132, true))
              .stroke('#D15B47')
              .strokeWidth(2)
              .fillOpacity(0)
          }
          if (this.profile.hasFlow) {
            Polyline({ width: this.chartWidth, height: 132 })
              .points(this.chartPoints(this.chartWidth, 132, false))
              .stroke('#3978B8')
              .strokeWidth(2)
              .fillOpacity(0)
          }
        }
        .width(this.chartWidth)
        .height(132)
        .backgroundColor(this.t().field)
        .borderRadius(8)
        .margin({ top: 6 })

        Row() {
          Text('0s').tinyText(this.t().faint)
          Blank()
          Text(`${this.profile.duration}s`).tinyText(this.t().faint)
        }
        .width('100%')
        .margin({ top: 3 })

        Row({ space: 14 }) {
          Text('━ 压力').fontSize(10.5).fontColor('#D15B47')
          Text('━ 流量').fontSize(10.5).fontColor('#3978B8')
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .width(this.chartWidth)
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 6 })

      if (this.profile.status !== 'ok') {
        Text('有一条曲线没识别完整，原始照片仍保留。').tinyText(this.t().warn).margin({ top: 5 })
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.t().soft)
    .borderRadius(10)
    .margin({ top: 8 })
  }
}

@Component
export struct AgeProgressBar {
  @Prop roast: string = '中烘';
  @Prop roastDate: string = '';
  @Prop themeName: string = 'classic';

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private ageAxis(): number {
    const w = restWindow(this.roast);
    return Math.max(w.max + 7, daysSince(this.roastDate) + 3, 28);
  }

  private ageWinLeft(): number {
    const w = restWindow(this.roast);
    return w.min / this.ageAxis() * 100;
  }

  private ageWinWidth(): number {
    const w = restWindow(this.roast);
    return (w.max - w.min) / this.ageAxis() * 100;
  }

  /** 修复原版误读 currentBean 烘焙度的 Bug，统一使用当前传入的 this.roast 计算比例。 */
  private ageCur(): number {
    const d: number = daysSince(this.roastDate);
    const axis: number = this.ageAxis();
    return Math.min(d, axis) / axis * 100;
  }

  private ageColor(): string {
    const d: number = daysSince(this.roastDate);
    const w = restWindow(this.roast);
    if (d < w.min) {
      return this.t().warn;
    }
    if (d > w.max) {
      return this.t().danger;
    }
    return this.t().ok;
  }

  private ageTipShort(): string {
    const d: number = daysSince(this.roastDate);
    const w = restWindow(this.roast);
    const label: string = d < w.min ? '养豆中' : (d > w.max ? '偏老' : '适饮期');
    return `第 ${d} 天 · ${label}（适饮 ${w.min}–${w.max} 天）`;
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        Row().width('100%').height(9).backgroundColor(this.t().chip).borderRadius(5).margin({ top: 3 })
        Row() {
          Blank().width(`${this.ageWinLeft()}%`)
          Row()
            .width(`${this.ageWinWidth()}%`)
            .height(9)
            .backgroundColor(this.t().okbg)
            .borderRadius(5)
            .margin({ top: 3 })
          Blank()
        }
        .width('100%')
        Row() {
          Blank().width(`${this.ageCur()}%`)
          Row().width(4).height(15).backgroundColor(this.ageColor()).borderRadius(2)
          Blank()
        }
        .width('100%')
      }
      .width('100%')
      .height(15)

      Row() {
        Text('烘焙日').tinyText(this.t().faint)
        Blank()
        Text(this.ageTipShort())
          .fontSize(11.5)
          .fontColor(this.ageColor())
        Blank()
        Text(`${this.ageAxis()} 天`).tinyText(this.t().faint)
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .margin({ top: 8 })
  }
}

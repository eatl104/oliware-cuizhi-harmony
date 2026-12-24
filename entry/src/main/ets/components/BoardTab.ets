/**
 * 「看板」Tab 组件：直接读取预计算好的 DocAnalytics（最佳杯、五维平均、高频风味、同豆对比），
 * 渲染期全部 O(1) 访问，彻底消除原先在 @Builder 内数十次重复扫描 shots 数组的开销。
 */
import {
  Bean, SENS, SensorDef, sensorOf, Sensory, Shot, TasteCount, Theme, themeOf, zeroSensory
} from '../model/Model';
import { derive, iso, preShort, segBrief, shotRow, starStr } from '../model/Logic';

@Extend(Column)
function cardBox(bg: string, line: string) {
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(14)
  .backgroundColor(bg)
  .borderRadius(16)
  .border({ width: 1, color: line })
  .margin({ bottom: 10 })
}

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Component
export struct BoardTab {
  @Prop rev: number = 0;
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop beans: Bean[] = [];
  @Prop shotsCount: number = 0;
  @Prop avgStarText: string = '—';
  @Prop totalStatsText: string = '';
  @Prop sensoryAvg: Sensory = zeroSensory();
  @Prop sensoryCount: number = 0;
  @Prop topTastes: TasteCount[] = [];
  @Prop curveCount: number = 0;
  @Prop stablePct: number = 0;
  @Prop channelingCount: number = 0;
  @Prop avgFirstDripSec: number = 0;
  @Prop avgLiquidFlow: number = 0;

  getBestShot: (beanId: string) => Shot | undefined = (): Shot | undefined => undefined;
  getBeanShots: (beanId: string) => Shot[] = (): Shot[] => [];
  onOpenDetail: (shotId: string) => void = () => {};

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private beansWithShots(): Bean[] {
    return this.beans.filter((b: Bean): boolean => this.getBestShot(b.id) !== undefined);
  }

  private beansWithMultiShots(): Bean[] {
    return this.beans.filter((b: Bean): boolean => this.getBeanShots(b.id).length >= 2);
  }

  @Builder
  cardTitle(title: string, mini: string) {
    Row() {
      Text(title).fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
      Blank()
      if (mini !== '') {
        Text(mini).tinyText(this.t().faint)
      }
    }
    .width('100%')
    .margin({ bottom: 9 })
  }

  @Builder
  statBox(k: string, v: string) {
    Column() {
      Text(v).fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
      Text(k).tinyText(this.t().faint).margin({ top: 2 })
    }
    .layoutWeight(1)
  }

  @Builder
  bestBlock(b: Bean, best: Shot) {
    Column() {
      Row() {
        Text(b.name).fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Text(starStr(best.star)).fontSize(11).fontColor(this.t().coffee)
      }
      .width('100%')
      Row() {
        Text(`研磨度 ${best.grind} · ${best.temp}℃ · ${best.time}s`)
          .fontSize(11.5).fontColor(this.t().muted)
      }
      .width('100%').margin({ top: 3 })
      Text(`${best.mode} · ${segBrief(shotRow(best))}`)
        .fontSize(11.5).fontColor(this.t().ink).margin({ top: 2 })
      Text(`粉液比 ${derive(best.dose, best.yield, best.time).ratio} · 预浸 ${preShort(best.pre)}`)
        .tinyText(this.t().faint).margin({ top: 2 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 8, bottom: 8 })
    .border({ width: { bottom: 1 }, color: this.t().line })
    .onClick(() => this.onOpenDetail(best.id))
  }

  build() {
    Scroll() {
      Column() {
        if (this.shotsCount === 0) {
          Text('还没有记录。先到「记一杯」存几杯，这里会自动画出对比看板。')
            .tinyText(this.t().muted).width('100%').padding(16)
        } else {
          Column() {
            this.cardTitle('总览', `${this.shotsCount} 杯`)
            Row() {
              this.statBox('总杯数', `${this.shotsCount}`)
              this.statBox('平均星级', this.avgStarText)
              this.statBox('豆子', `${this.beans.length}`)
            }
            .width('100%')
            Text(this.totalStatsText).tinyText(this.t().muted).margin({ top: 8 })
          }
          .cardBox(this.t().card, this.t().line)

          if (this.curveCount > 0) {
            Column() {
              this.cardTitle('萃取稳定性（曲线分析）', `基于 ${this.curveCount} 杯曲线`)
              Row() {
                this.statBox('稳定萃取率', `${this.stablePct}%`)
                this.statBox('平均首滴', this.avgFirstDripSec > 0 ? `${this.avgFirstDripSec.toFixed(1)}s` : '—')
                this.statBox('平均液流', this.avgLiquidFlow > 0 ? `${this.avgLiquidFlow.toFixed(1)} g/s` : '—')
              }
              .width('100%')
              Row() {
                Row()
                  .width(`${Math.max(4, Math.min(100, this.stablePct))}%`)
                  .height(8).backgroundColor(this.stablePct >= 80 ? this.t().ok : this.t().warn).borderRadius(4)
              }
              .width('100%').height(8).backgroundColor(this.t().chip).borderRadius(4).margin({ top: 10 })
              Text(this.channelingCount > 0
                ? `共检测到 ${this.channelingCount} 杯疑似通道效应，可回看阻力曲线复盘布粉/压粉。`
                : '全部已录制曲线均未检出明显通道效应，出液表现稳定。')
                .tinyText(this.channelingCount > 0 ? this.t().warn : this.t().ok)
                .margin({ top: 6 })
            }
            .cardBox(this.t().card, this.t().line)
          }

          Column() {
            this.cardTitle('各豆最佳参数', '取满意度最高的一杯')
            ForEach(this.beansWithShots(), (b: Bean) => {
              if (this.getBestShot(b.id) !== undefined) {
                this.bestBlock(b, this.getBestShot(b.id) as Shot)
              }
            }, (b: Bean) => `${b.id}-${this.rev}`)
          }
          .cardBox(this.t().card, this.t().line)

          Column() {
            this.cardTitle('五维风味画像', '最优杯平均')
            if (this.sensoryCount === 0) {
              Text('还没有打过 4 星以上并做五维打分的杯。细化品鉴后这里会出现画像。')
                .tinyText(this.t().muted)
            } else {
              Text(`基于你最满意的 ${this.sensoryCount} 杯（≥4 星）· 越大表示该味道越强`)
                .tinyText(this.t().faint).margin({ bottom: 6 })
              ForEach(SENS, (s: SensorDef) => {
                Row() {
                  Text(s.label).fontSize(11.5).fontColor(this.t().muted).width(52)
                  Row() {
                    Row().width(`${sensorOf(this.sensoryAvg, s.key) / 5 * 100}%`)
                      .height(8).backgroundColor(this.t().brand2).borderRadius(4)
                  }
                  .layoutWeight(1).height(8).backgroundColor(this.t().chip).borderRadius(4)
                  Text(`${sensorOf(this.sensoryAvg, s.key).toFixed(1)}`)
                    .fontSize(11).fontColor(this.t().ink).width(30)
                    .textAlign(TextAlign.End)
                }
                .width('100%').margin({ top: 6 })
              }, (s: SensorDef) => `a-${s.key}`)
            }
          }
          .cardBox(this.t().card, this.t().line)

          Column() {
            this.cardTitle('最常出现风味', '全部记录')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.topTastes, (tc: TasteCount) => {
                Text(`${tc.word} ${tc.count}`)
                  .fontSize(12).fontColor(this.t().ink)
                  .backgroundColor(this.t().chip).borderRadius(13)
                  .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                  .margin({ right: 6, bottom: 6 })
              }, (tc: TasteCount) => `t-${tc.word}-${tc.count}`)
            }
            .width('100%')
            if (this.topTastes.length === 0) {
              Text('还没有填风味词。').tinyText(this.t().muted)
            }
          }
          .cardBox(this.t().card, this.t().line)

          Column() {
            this.cardTitle('同豆对比', '每支豆至少 2 杯')
            ForEach(this.beansWithMultiShots(), (b: Bean) => {
              Text(`${b.name} 共 ${this.getBeanShots(b.id).length} 杯`)
                .fontSize(12.5).fontWeight(FontWeight.Bold)
                .fontColor(this.t().ink).margin({ top: 6 })
              ForEach(this.getBeanShots(b.id).slice(0, 5), (r: Shot, i: number) => {
                Row() {
                  Text(i === 0 ? '这一杯' : (i === 1 ? '上一杯' : `第 ${i + 1} 杯前`))
                    .fontSize(11.5).fontColor(this.t().brand).width(58)
                  Text(`研磨 ${r.grind} · ${r.temp}℃ · ${r.time}s · ${starStr(r.star)}`)
                    .fontSize(11.5).fontColor(this.t().muted).layoutWeight(1)
                  Text(iso(new Date(r.createdAt))).tinyText(this.t().faint)
                }
                .width('100%').margin({ top: 4 })
                .onClick(() => this.onOpenDetail(r.id))
              }, (r: Shot) => `cmp-${r.id}-${r.updatedAt}`)
            }, (b: Bean) => `cmpb-${b.id}-${this.rev}`)
          }
          .cardBox(this.t().card, this.t().line)
        }
        Blank().height(14)
      }
      .width('100%')
      .constraintSize({ minHeight: '100%', maxWidth: this.isWide ? 1040 : 1200 })
      .justifyContent(FlexAlign.Start)
      .padding({ left: this.isWide ? 22 : 12, right: this.isWide ? 22 : 12, top: this.isWide ? 18 : 12 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off)
  }
}

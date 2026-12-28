/**
 * 「豆仓」Tab 组件：库存概览、近 7 天消耗曲线、卡片/列表豆仓、用豆统计与机型设置。
 */
import {
  Bean, BEAN_LIFE_FILTERS, BeanUsageRow, RestRuleItem, StockSummary, Theme, themeOf
} from '../model/Model';
import { daysSince, effectiveRestWindow, fmtN, presetOf, Usage } from '../model/Logic';
import { BeanDeck } from './BeanDeck';
import { RestCalendarSheet } from './RestCalendarSheet';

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

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(18)
  .border({ width: 1, color: line })
}

@Component
export struct BeansTab {
  @Prop rev: number = 0;
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop allBeans: Bean[] = [];
  @Prop stock: StockSummary = { packs: 0, grams: 0, cap: 0, pct: 0 };
  @Prop originText: string = '';
  @Prop weekShotsCount: number = 0;
  @Prop weekUsageG: number = 0;
  @Prop weekSeries: number[] = [0, 0, 0, 0, 0, 0, 0];
  @Prop weekRows: BeanUsageRow[] = [];
  @Prop allUsageRows: BeanUsageRow[] = [];
  @Prop totalStatsText: string = '';
  @Prop shotsCount: number = 0;
  @Prop presetId: string = 'kd360x';
  @Prop espressoName: string = '';
  @Prop grinderName: string = '';
  @Prop modes: string[] = [];
  @Prop restRules: Record<string, RestRuleItem> = {};
  @Prop profileAliases: Record<string, string> = {};

  getUsage: (b: Bean) => Usage = (): Usage => {
    return { pg: 0, pp: 0, used: 0, left: 0, calib: false, calibAt: '', after: 0 };
  };
  onNewBean: () => void = () => {};
  onEditBean: (b: Bean) => void = () => {};
  onRepurchaseBean: (b: Bean) => void = () => {};
  onCalibrateBean: (b: Bean) => void = () => {};
  onDeleteBean: (b: Bean) => void = () => {};
  onSelectPreset: (id: string) => void = () => {};
  onChangeMachine: (espresso: string, grinder: string) => void = () => {};
  onAddMode: (mode: string) => void = () => {};
  onDeleteMode: (mode: string) => void = () => {};
  onRestRulesChanged: (rules: Record<string, RestRuleItem>) => void = () => {};

  @State beanSearch: string = '';
  @State beanLifeFilter: string = '全部';
  @State beanView: string = 'card';
  @State deckScrollLock: boolean = false;
  @State sparkW: number = 200;
  @State deviceOpen: boolean = false;
  @State newMode: string = '';
  @State calOpen: boolean = false;

  private scroller: Scroller = new Scroller();

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private beanSortRank(b: Bean): number {
    if (b.lifeStatus === '已喝完') {
      return 3;
    }
    if (b.lifeStatus === '想买') {
      return 2;
    }
    return b.lifeStatus === '正在喝' ? 0 : 1;
  }

  /** 距离最佳赏味截止还剩几天；无烘焙日期返回 9999，偏老为负数。 */
  private beanDaysLeft(b: Bean): number {
    if (!b.roastDate || b.roastDate.length < 10) {
      return 9999;
    }
    const win = effectiveRestWindow(b, this.restRules);
    const age: number = daysSince(b.roastDate);
    if (age < 0) {
      return 9999;
    }
    return win.max - age;
  }

  private visibleBeans(): Bean[] {
    const kw: string = this.beanSearch.trim().toLowerCase();
    const filtered: Bean[] = this.allBeans.filter((b: Bean): boolean => {
      const hay: string = `${b.name} ${b.brand || ''} ${b.country || ''} ${b.process || ''} ${b.region || ''}`.toLowerCase();
      if (kw !== '' && !hay.includes(kw)) {
        return false;
      }
      if (this.beanLifeFilter === '收藏') {
        return b.favorite === true;
      }
      return this.beanLifeFilter === '全部' || b.lifeStatus === this.beanLifeFilter;
    });
    // 自动置顶：正在喝优先；同组内按临期/偏老程度（剩余适饮天数升序）排，已喝完沉底
    return filtered.slice().sort((a: Bean, b: Bean): number => {
      const ra: number = this.beanSortRank(a);
      const rb: number = this.beanSortRank(b);
      if (ra !== rb) {
        return ra - rb;
      }
      return this.beanDaysLeft(a) - this.beanDaysLeft(b);
    });
  }

  private weekSparkPoints(w: number, h: number): number[][] {
    const vals: number[] = this.weekSeries;
    let max: number = 1;
    vals.forEach((v: number) => {
      if (v > max) {
        max = v;
      }
    });
    const pts: number[][] = [];
    vals.forEach((v: number, i: number) => {
      const x: number = 2 + (vals.length > 1 ? i * (w - 4) / (vals.length - 1) : 0);
      const y: number = h - 4 - (v / max) * (h - 10);
      pts.push([x, y]);
    });
    return pts;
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
  restCalSheetBuilder() {
    RestCalendarSheet({
      themeName: this.themeName,
      beans: this.allBeans,
      onClose: () => { this.calOpen = false; },
      onRulesChanged: (rules: Record<string, RestRuleItem>) => this.onRestRulesChanged(rules),
      onToast: (msg: string) => {
        try {
          this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2200 });
        } catch (_e) {
          // ignore
        }
      }
    })
  }

  @Builder
  beanHeader() {
    Row({ space: 8 }) {
      Column() {
        Text('豆仓').fontSize(30).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text(`${this.allBeans.length} 支豆 · ${this.stock.packs} 包在库`)
          .tinyText(this.t().muted).margin({ top: 3 })
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start)

      Text('赏味日历')
        .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().brand)
        .height(44).padding({ left: 16, right: 16 })
        .textAlign(TextAlign.Center)
        .backgroundColor(this.t().card)
        .borderRadius(22)
        .border({ width: 1, color: this.t().line })
        .shadow({ radius: 6, color: '#10000000', offsetY: 2 })
        .onClick(() => { this.calOpen = true; })

      Text('＋')
        .fontSize(22).fontColor(this.t().ink)
        .width(44).height(44).textAlign(TextAlign.Center)
        .backgroundColor(this.t().card)
        .borderRadius(22)
        .border({ width: 1, color: this.t().line })
        .shadow({ radius: 8, color: '#14000000', offsetY: 3 })
        .onClick(() => this.onNewBean())
    }
    .width('100%').margin({ top: 4, bottom: 14 })
  }

  @Builder
  stockOverview() {
    Column() {
      Row() {
        Text('剩余库存').fontSize(11.5).fontColor(this.t().muted)
        Blank()
        if (this.originText !== '') {
          Text(this.originText)
            .fontSize(10.5).fontColor(this.t().faint)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 12 })
        }
      }
      .width('100%')

      Row() {
        Text(fmtN(this.stock.grams))
          .fontSize(42).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text('g')
          .fontSize(15).fontColor(this.t().muted).margin({ left: 4, bottom: 7 })
      }
      .width('100%').alignItems(VerticalAlign.Bottom)
      .margin({ top: 2 })

      Text(`${this.stock.packs} 包在库 · ${this.stock.cap > 0 ? `剩余 ${this.stock.pct}%` : '未记整包克重'} · 共 ${this.allBeans.length} 支档案`)
        .fontSize(11.5).fontColor(this.t().muted).margin({ top: 1 })

      Text('近 7 天用豆').fontSize(10).fontColor(this.t().faint).margin({ top: 12 })
      if (this.weekUsageG <= 0) {
        Row() {
          Text('近 7 天还没有用豆记录').fontSize(11).fontColor(this.t().faint)
        }
        .width('100%').height(48).margin({ top: 2 })
        .alignItems(VerticalAlign.Center)
      } else {
        Row() {
          Polyline({ width: Math.max(120, this.sparkW), height: 48 })
            .points(this.weekSparkPoints(Math.max(120, this.sparkW), 48))
            .stroke(this.t().brand)
            .strokeWidth(2.5)
            .strokeLineCap(LineCapStyle.Round)
            .strokeLineJoin(LineJoinStyle.Round)
            .fillOpacity(0)
        }
        .width('100%').height(48).margin({ top: 2 })
        .onAreaChange((oldArea: Area, newArea: Area) => {
          const w: Length = newArea.width;
          if (typeof w === 'number' && Math.abs(this.sparkW - w) > 1) {
            this.sparkW = w;
          }
        })
      }

      Row() {
        Text(`本周 ${this.weekShotsCount} 杯 · 用豆 ${fmtN(this.weekUsageG)} g`)
          .fontSize(11).fontColor(this.t().faint)
        Blank()
        Text(this.stock.cap > 0 ? `剩 ${this.stock.pct}%` : '—')
          .fontSize(11).fontColor(this.t().faint)
      }
      .width('100%').margin({ top: 6 })
    }
    .width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(this.t().chip)
    .borderRadius(22)
    .border({ width: 1, color: this.t().line })
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  @Builder
  weekCard() {
    Column() {
      Row() {
        Text('最近一周').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
        Blank()
        Text(`用豆 ${fmtN(this.weekUsageG)} g`).fontSize(11).fontColor(this.t().muted)
      }
      .width('100%')

      if (this.weekRows.length === 0) {
        Text('这周还没有记录。').tinyText(this.t().faint).margin({ top: 6 })
      } else {
        ForEach(this.weekRows, (it: BeanUsageRow) => {
          Row() {
            Text(it.name).fontSize(12.5).fontColor(this.t().ink).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(`${it.n} 次 · ${fmtN(it.g)} g`).fontSize(11.5).fontColor(this.t().muted)
              .margin({ left: 10 })
          }
          .width('100%').padding({ top: 8, bottom: 8 })
          .border({ width: { bottom: 1 }, color: this.t().line })
        }, (it: BeanUsageRow) => `w-${it.id}-${it.n}`)
      }
    }
    .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 6 })
    .backgroundColor(this.t().card).borderRadius(18)
    .border({ width: 1, color: this.t().line })
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  @Builder
  beanToolbar() {
    Row({ space: 8 }) {
      TextInput({ text: this.beanSearch, placeholder: '搜豆名 / 烘焙商 / 产地' })
        .height(36).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().card)
        .borderRadius(18)
        .border({ width: 1, color: this.t().line })
        .padding({ left: 14, right: 14 })
        .layoutWeight(1)
        .onChange((v: string) => {
          this.beanSearch = v;
        })
      Row({ space: 2 }) {
        Text('☰')
          .fontSize(16)
          .fontColor(this.beanView === 'list' ? this.t().screen : this.t().muted)
          .backgroundColor(this.beanView === 'list' ? this.t().ink : '#00000000')
          .borderRadius(16).width(32).height(32).textAlign(TextAlign.Center)
          .onClick(() => {
            this.beanView = 'list';
          })
        Text('▤')
          .fontSize(16)
          .fontColor(this.beanView === 'card' ? this.t().screen : this.t().muted)
          .backgroundColor(this.beanView === 'card' ? this.t().ink : '#00000000')
          .borderRadius(16).width(32).height(32).textAlign(TextAlign.Center)
          .onClick(() => {
            this.beanView = 'card';
          })
      }
      .padding(2).height(36)
      .backgroundColor(this.t().card)
      .borderRadius(18)
      .border({ width: 1, color: this.t().line })
    }
    .width('100%').margin({ bottom: 8 })

    Scroll() {
      Row({ space: 6 }) {
        ForEach(BEAN_LIFE_FILTERS, (f: string) => {
          Text(f)
            .fontSize(12)
            .fontColor(this.beanLifeFilter === f ? this.t().screen : this.t().muted)
            .backgroundColor(this.beanLifeFilter === f ? this.t().ink : this.t().card)
            .border({ width: 1, color: this.beanLifeFilter === f ? this.t().ink : this.t().line })
            .borderRadius(18).height(36).padding({ left: 14, right: 14 }).textAlign(TextAlign.Center)
            .onClick(() => {
              this.beanLifeFilter = f;
            })
        }, (f: string) => f)
      }
      .height(36)
    }
    .width('100%').margin({ bottom: 10 }).scrollBar(BarState.Off)
  }

  @Builder
  deviceCard() {
    Column() {
      this.cardTitle('机型预设包', '一份数据，两种用途')
      Row({ space: 8 }) {
        Button('专享\nKD-360X + DF64V3')
          .layoutWeight(1).height(44).fontSize(11.5)
          .fontColor(this.presetId === 'kd360x' ? this.t().onBrand : this.t().ink)
          .backgroundColor(this.presetId === 'kd360x' ? this.t().brand : this.t().soft)
          .borderRadius(12)
          .onClick(() => this.onSelectPreset('kd360x'))
        Button('通用\n任意意式机')
          .layoutWeight(1).height(44).fontSize(11.5)
          .fontColor(this.presetId === 'generic' ? this.t().onBrand : this.t().ink)
          .backgroundColor(this.presetId === 'generic' ? this.t().brand : this.t().soft)
          .borderRadius(12)
          .onClick(() => this.onSelectPreset('generic'))
      }
      .width('100%')

      TextInput({ text: this.espressoName, placeholder: '咖啡机' })
        .height(40).fontSize(12.5).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(10)
        .margin({ top: 8 })
        .onChange((v: string) => {
          this.onChangeMachine(v, this.grinderName);
        })
      TextInput({ text: this.grinderName, placeholder: '磨豆机 / 刀盘' })
        .height(40).fontSize(12.5).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().field).borderRadius(10)
        .margin({ top: 6 })
        .onChange((v: string) => {
          this.onChangeMachine(this.espressoName, v);
        })
      Text(presetOf(this.presetId).grindHint).tinyText(this.t().faint).margin({ top: 5 })

      Text('模式列表（可删、可加自定义）').tinyText(this.t().muted).margin({ top: 10 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.modes, (m: string) => {
          Row() {
            Text(m).fontSize(12).fontColor(this.t().ink)
            Text(' ×').fontSize(12).fontColor(this.t().danger)
              .onClick(() => this.onDeleteMode(m))
          }
          .height(32).padding({ left: 12, right: 12 })
          .backgroundColor(this.t().chip)
          .borderRadius(16)
          .margin({ right: 6, bottom: 6 })
        }, (m: string) => m)
      }
      .width('100%')

      Row({ space: 6 }) {
        TextInput({ text: this.newMode, placeholder: '新模式名，如：低温长萃' })
          .layoutWeight(1).height(40).fontSize(12.5).fontColor(this.t().ink).placeholderColor(this.t().faint)
          .backgroundColor(this.t().field).borderRadius(10)
          .onChange((v: string) => {
            this.newMode = v;
          })
        Button('添加')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .height(36).borderRadius(18).width(72)
          .onClick(() => {
            const m: string = this.newMode.trim();
            if (m !== '') {
              this.onAddMode(m);
              this.newMode = '';
            }
          })
      }
      .width('100%').margin({ top: 4 })
    }
    .cardBox(this.t().card, this.t().line)
  }

  @Builder
  beanInsights() {
    Column() {
      this.cardTitle('用豆统计', '按记录累计')
      Text(this.totalStatsText).fontSize(13).fontColor(this.t().ink)
      if (this.shotsCount === 0) {
        Text('还没有记录。保存几杯后这里会自动统计每支豆用了多少克。')
          .tinyText(this.t().muted).margin({ top: 4 })
      } else {
        ForEach(this.allUsageRows, (it: BeanUsageRow) => {
          Column() {
            Row() {
              Text(`${it.name} · ${it.n} 杯`).fontSize(12.5).fontColor(this.t().ink)
              Blank()
              Text(`${fmtN(it.g)} g`).fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().coffee)
            }
            .width('100%')
            Row() {
              Row().width(`${it.pct}%`).height(6).backgroundColor(this.t().brand2).borderRadius(3)
            }
            .width('100%').height(6).backgroundColor(this.t().chip).borderRadius(3).margin({ top: 4 })
            if (it.sub !== '') {
              Text(it.sub).tinyText(this.t().faint).margin({ top: 3 })
            }
          }
          .width('100%').margin({ top: 8 })
        }, (it: BeanUsageRow) => `${it.id}-${it.n}`)
      }
    }
    .cardBox(this.t().card, this.t().line)

        Button(this.deviceOpen ? '▾ 收起设备与机型设置' : '▸ 设备与机型设置（通常设一次就不用动）')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').height(44).borderRadius(22).fontSize(13.5).margin({ bottom: 10 })
      .onClick(() => {
        this.deviceOpen = !this.deviceOpen;
      })
    if (this.deviceOpen) {
      this.deviceCard()
    }
    Text('赏味期提示为经验参考，因豆而异；本工具不把它当硬指标。')
      .tinyText(this.t().faint)
      .width('100%')
      .padding({ left: 4, bottom: 16 })
  }

  build() {
    Scroll(this.scroller) {
      Column() {
        this.beanHeader()

        if (this.allBeans.length === 0) {
          Column() {
            Stack() {
              Row().width(64).height(64).backgroundColor(this.t().chip).borderRadius(32)
              Text('＋').fontSize(28).fontColor(this.t().muted)
            }
            .width(64).height(64).margin({ top: 20 })
            Text('豆仓还是空的').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .margin({ top: 14 })
            Text('先添加一支咖啡豆，这里会按豆卡收进你的私人豆仓。')
              .fontSize(13).fontColor(this.t().muted).textAlign(TextAlign.Center)
              .margin({ top: 6 })
            Button('新建第一支咖啡豆')
              .width(220).height(44).fontSize(14).fontColor(this.t().onBrand)
              .backgroundColor(this.t().brand).borderRadius(22)
              .margin({ top: 18, bottom: 24 })
              .onClick(() => this.onNewBean())
          }
          .width('100%').padding({ left: 24, right: 24 })
          .backgroundColor(this.t().card).borderRadius(18)
          .border({ width: 1, color: this.t().line })
          .margin({ bottom: 12 })
        } else if (this.isWide) {
          Row({ space: 16 }) {
            Column() {
              this.stockOverview()
              this.weekCard()
              this.beanInsights()
            }
            .width('100%').layoutWeight(1).alignItems(HorizontalAlign.Start)

            Column() {
              this.beanToolbar()
              BeanDeck({
                beans: this.visibleBeans(),
                beanView: this.beanView,
                themeName: this.themeName,
                restRules: this.restRules,
                profileAliases: this.profileAliases,
                deckScrollLock: $deckScrollLock,
                getUsage: this.getUsage,
                onEditBean: this.onEditBean,
                onRepurchaseBean: this.onRepurchaseBean,
                onCalibrateBean: this.onCalibrateBean,
                onDeleteBean: this.onDeleteBean
              })
            }
            .width('100%').layoutWeight(1.35).alignItems(HorizontalAlign.Start)
          }
          .width('100%').alignItems(VerticalAlign.Top)
        } else {
          this.stockOverview()
          this.beanToolbar()
          BeanDeck({
            beans: this.visibleBeans(),
            beanView: this.beanView,
            themeName: this.themeName,
            restRules: this.restRules,
            profileAliases: this.profileAliases,
            deckScrollLock: $deckScrollLock,
            getUsage: this.getUsage,
            onEditBean: this.onEditBean,
            onRepurchaseBean: this.onRepurchaseBean,
            onCalibrateBean: this.onCalibrateBean,
            onDeleteBean: this.onDeleteBean
          })
          this.weekCard()
          this.beanInsights()
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%', maxWidth: this.isWide ? 1180 : 1200 })
      .justifyContent(FlexAlign.Start)
      .padding({
        left: this.isWide ? 22 : 12,
        right: this.isWide ? 22 : 12,
        top: this.isWide ? 18 : 12,
        bottom: 88
      })
    }
    .width('100%').height('100%').scrollBar(BarState.Off)
    .enableScrollInteraction(!this.deckScrollLock)
    .bindSheet($$this.calOpen, this.restCalSheetBuilder(), {
      height: SheetSize.LARGE,
      detents: [SheetSize.LARGE, SheetSize.MEDIUM],
      dragBar: true,
      showClose: false,
      backgroundColor: this.t().bg
    })
  }
}

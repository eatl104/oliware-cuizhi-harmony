/**
 * 「记录」Tab 组件：采用 List + ListItemGroup + LazyForEach 懒加载渲染时间线，
 * 配合预计算的 O(1) 差异文本与豆名索引，彻底解决长记录列表一次性挂载上万节点与 O(N^2) 对比卡顿。
 */
import { Bean, LogFilter, Sensory, Shot, Taster, Theme, themeOf } from '../model/Model';
import { derive, filteredShots, iso, sensoryStr, starStr } from '../model/Logic';
import { ShotDataSource } from '../model/ShotDataSource';
import { flowSpanOf, ShotFlowBars } from './CurveCharts';

@Extend(Column)
function cardBox(bg: string, line: string) {
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(13)
  .backgroundColor(bg)
  .borderRadius(12)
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
  .borderRadius(8)
  .border({ width: 1, color: line })
}

@Component
export struct LogTab {
  @Prop @Watch('reloadShots') rev: number = 0;
  @Prop themeName: string = 'classic';
  @Prop isWide: boolean = false;
  @Prop beans: Bean[] = [];
  @Prop modes: string[] = [];
  @Prop cmpBase: string = 'prev';
  @Prop totalShotsCount: number = 0;

  getAllShots: () => Shot[] = (): Shot[] => [];
  getBeanName: (beanId: string) => string = (): string => '已删除豆子';
  getShotDiff: (r: Shot) => string = (): string => '';
  onChangeCmpBase: (base: string) => void = () => {};
  onOpenDetail: (id: string) => void = () => {};
  onEditShot: (r: Shot) => void = () => {};
  onSetBaseline: (r: Shot) => void = () => {};
  onDeleteShot: (r: Shot) => void = () => {};
  onClearShots: () => void = () => {};

  @State fBean: string = 'all';
  @State fStar: number = 0;
  @State fModeF: string = 'all';
  @State lfTime: string = 'all';
  @State fFrom: string = '';
  @State fTo: string = '';
  @State fKw: string = '';
  @State visibleCount: number = 0;
  @State clearArmed: boolean = false;
  @State filterOpen: boolean = false;

  private shotSource: ShotDataSource = new ShotDataSource();
  private clearTimerId: number = -1;

  aboutToAppear(): void {
    this.reloadShots();
  }

  aboutToDisappear(): void {
    if (this.clearTimerId !== -1) {
      clearTimeout(this.clearTimerId);
      this.clearTimerId = -1;
    }
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private currentFilter(): LogFilter {
    return {
      bean: this.fBean,
      star: this.fStar,
      mode: this.fModeF,
      kw: this.fKw,
      time: this.lfTime,
      from: this.fFrom,
      to: this.fTo
    };
  }

  private reloadShots(): void {
    const list: Shot[] = filteredShots(this.getAllShots(), this.currentFilter());
    this.visibleCount = list.length;
    this.shotSource.reload(list);
  }

  private resetFilter(): void {
    this.fBean = 'all';
    this.fStar = 0;
    this.fModeF = 'all';
    this.lfTime = 'all';
    this.fFrom = '';
    this.fTo = '';
    this.fKw = '';
    this.reloadShots();
  }

  private activeFilterCount(): number {
    let n: number = 0;
    if (this.fBean !== 'all') { n++; }
    if (this.fStar > 0) { n++; }
    if (this.fModeF !== 'all') { n++; }
    if (this.lfTime !== 'all') { n++; }
    return n;
  }

  private handleClearTap(): void {
    if (!this.clearArmed) {
      this.clearArmed = true;
      if (this.clearTimerId !== -1) {
        clearTimeout(this.clearTimerId);
      }
      this.clearTimerId = setTimeout(() => {
        this.clearArmed = false;
        this.clearTimerId = -1;
      }, 4000);
      return;
    }
    this.clearArmed = false;
    this.onClearShots();
  }

  private beanFilterOptions(): SelectOption[] {
    const list: SelectOption[] = [{ value: '全部豆子' }];
    this.beans.forEach((b: Bean) => {
      list.push({ value: b.name });
    });
    list.push({ value: '已删除豆子' });
    return list;
  }

  private beanIdByIndex(i: number): string {
    if (i === 0) {
      return 'all';
    }
    if (i === this.beans.length + 1) {
      return '_none';
    }
    return this.beans[i - 1].id;
  }

  private fBeanIndex(): number {
    if (this.fBean === 'all') {
      return 0;
    }
    if (this.fBean === '_none') {
      return this.beans.length + 1;
    }
    const i: number = this.beans.findIndex((b: Bean): boolean => b.id === this.fBean);
    return i >= 0 ? i + 1 : 0;
  }

  private modeFilterOptions(): SelectOption[] {
    const list: SelectOption[] = [{ value: '全部模式' }];
    this.modes.forEach((m: string) => {
      list.push({ value: m });
    });
    return list;
  }

  private timeFilterIndex(): number {
    const arr: string[] = ['all', '7', '30', '90', 'year', 'custom'];
    const i: number = arr.indexOf(this.lfTime);
    return i < 0 ? 0 : i;
  }

  private timeFilterLabel(): string {
    return ['全部时间', '近 7 天', '近 30 天', '近 90 天', '今年', '自定义区间'][this.timeFilterIndex()];
  }

  private hasSensory(s: Sensory | null): boolean {
    if (s === null) {
      return false;
    }
    return s.acidity + s.sweetness + s.body + s.aftertaste + s.bitterness > 0;
  }

  @Builder
  chipBtn(label: string, on: boolean, cb: () => void) {
    Text(label)
      .fontSize(12.5)
      .fontColor(on ? '#FFFFFF' : this.t().ink)
      .backgroundColor(on ? this.t().brand : this.t().chip)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(14)
      .margin({ right: 6, bottom: 6 })
      .onClick(() => cb())
  }

  @Builder
  filterHeader() {
    Column() {
      Column() {
        Row({ space: 6 }) {
          Column() {
            Text('调参时间线').fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text(`共 ${this.totalShotsCount} 杯${this.visibleCount !== this.totalShotsCount ? ` · 筛出 ${this.visibleCount} 杯` : ''}`)
              .tinyText(this.t().faint).margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)

          Button(this.activeFilterCount() > 0
            ? `筛选(${this.activeFilterCount()}) ${this.filterOpen ? '▴' : '▾'}`
            : `筛选 ${this.filterOpen ? '▴' : '▾'}`)
            .softBtn(this.activeFilterCount() > 0 || this.filterOpen ? this.t().okbg : this.t().soft,
              this.activeFilterCount() > 0 ? this.t().ok : this.t().brand, this.t().line)
            .height(32).fontSize(12)
            .onClick(() => {
              this.filterOpen = !this.filterOpen;
            })

          Button(this.clearArmed ? '确认清空' : '清空')
            .softBtn(this.clearArmed ? this.t().warnbg : this.t().soft, this.t().danger, this.t().line)
            .height(32).fontSize(12)
            .onClick(() => this.handleClearTap())
        }
        .width('100%')

        Row({ space: 6 }) {
          TextInput({ text: this.fKw, placeholder: '搜风味 / 缺陷 / 备注，多个词用空格隔开' })
            .layoutWeight(1).height(36).fontSize(12.5).backgroundColor(this.t().field).borderRadius(7)
            .onChange((v: string) => {
              this.fKw = v;
              this.reloadShots();
            })
          if (this.fKw !== '' || this.activeFilterCount() > 0) {
            Button('重置')
              .softBtn(this.t().soft, this.t().muted, this.t().line)
              .height(36).fontSize(12)
              .onClick(() => this.resetFilter())
          }
        }
        .width('100%').margin({ top: 8 })

        if (this.filterOpen) {
          Row({ space: 8 }) {
            Column() {
              Text('豆子').tinyText(this.t().muted).margin({ bottom: 3 })
              Select(this.beanFilterOptions())
                .selected(this.fBeanIndex())
                .value(this.fBean === 'all' ? '全部豆子' : (this.fBean === '_none' ? '已删除豆子' : this.getBeanName(this.fBean)))
                .height(34).font({ size: 12 })
                .onSelect((i: number) => {
                  this.fBean = i === 0 ? 'all' : this.beanIdByIndex(i);
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)

            Column() {
              Text('星级').tinyText(this.t().muted).margin({ bottom: 3 })
              Select([{ value: '全部' }, { value: '≥5星' }, { value: '≥4星' }, { value: '≥3星' }, { value: '≥2星' }, { value: '≥1星' }])
                .selected(this.fStar === 0 ? 0 : 6 - this.fStar)
                .value(this.fStar === 0 ? '全部' : `≥${this.fStar}星`)
                .height(34).font({ size: 12 })
                .onSelect((i: number) => {
                  this.fStar = i === 0 ? 0 : 6 - i;
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ top: 10 })

          Row({ space: 8 }) {
            Column() {
              Text('模式').tinyText(this.t().muted).margin({ bottom: 3 })
              Select(this.modeFilterOptions())
                .selected(this.fModeF === 'all' ? 0 : this.modes.indexOf(this.fModeF) + 1)
                .value(this.fModeF === 'all' ? '全部模式' : this.fModeF)
                .height(34).font({ size: 12 })
                .onSelect((i: number) => {
                  this.fModeF = i === 0 ? 'all' : this.modes[i - 1];
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)

            Column() {
              Text('时间').tinyText(this.t().muted).margin({ bottom: 3 })
              Select([{ value: '全部时间' }, { value: '近 7 天' }, { value: '近 30 天' }, { value: '近 90 天' }, { value: '今年' }, { value: '自定义区间' }])
                .selected(this.timeFilterIndex())
                .value(this.timeFilterLabel())
                .height(34).font({ size: 12 })
                .onSelect((i: number) => {
                  this.lfTime = ['all', '7', '30', '90', 'year', 'custom'][i];
                  this.reloadShots();
                })
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').margin({ top: 8 })

          if (this.lfTime === 'custom') {
            Row({ space: 8 }) {
              Column() {
                Text('起').tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fFrom, placeholder: 'YYYY-MM-DD' })
                  .height(36).fontSize(13).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onChange((v: string) => {
                    this.fFrom = v;
                    this.reloadShots();
                  })
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
              Column() {
                Text('止').tinyText(this.t().muted).margin({ bottom: 3 })
                TextInput({ text: this.fTo, placeholder: 'YYYY-MM-DD' })
                  .height(36).fontSize(13).fontColor(this.t().ink)
                  .backgroundColor(this.t().field).borderRadius(7)
                  .onChange((v: string) => {
                    this.fTo = v;
                    this.reloadShots();
                  })
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
            }
            .width('100%').margin({ top: 8 })
          }
        }
      }
      .cardBox(this.t().card, this.t().line)

      Row() {
        Text('变化对比').tinyText(this.t().muted)
        Blank()
        this.chipBtn('同豆上一杯', this.cmpBase !== 'base', () => this.onChangeCmpBase('prev'))
        this.chipBtn('本豆基线', this.cmpBase === 'base', () => this.onChangeCmpBase('base'))
      }
      .width('100%').padding({ left: 4, right: 4 }).margin({ bottom: 4 })
    }
    .width('100%')
  }

  @Builder
  logCard(r: Shot) {
    Column() {
      Row() {
        Text(`${iso(new Date(r.createdAt))} · ${this.getBeanName(r.beanId)}`)
          .fontSize(12.5).fontColor(this.t().ink).layoutWeight(1)
        Text(starStr(r.star)).fontSize(11.5).fontColor(this.t().coffee)
      }
      .width('100%')

      Text(`${r.dose} → ${r.yield} g / ${r.time} s · 研磨度 ${r.grind} · ${r.temp} ℃ · ${r.mode}`)
        .fontSize(12).fontColor(this.t().muted).margin({ top: 4 })
      Text(`${derive(r.dose, r.yield, r.time).ratio} · ${derive(r.dose, r.yield, r.time).flow}`)
        .fontSize(11.5).fontColor(this.t().coffee).margin({ top: 2 })

      if ((r.flowSamples || []).length >= 2) {
        Row({ space: 8 }) {
          Text('流速').tinyText(this.t().faint)
          Column() {
            ShotFlowBars({ samples: r.flowSamples || [], barHeight: 22, ink: this.t().brand })
          }
          .layoutWeight(1)
          Text(`${(flowSpanOf(r.flowSamples || []) / 1000).toFixed(1)}s`).tinyText(this.t().faint)
        }
        .width('100%').margin({ top: 6 })
      }

      Text((r.taste || []).join(' / ') || '未填风味')
        .fontSize(12).fontColor(this.t().ink).margin({ top: 5 })
      if (r.note !== '') {
        Text(`备注：${r.note}`).tinyText(this.t().muted).margin({ top: 2 })
      }
      if (this.hasSensory(r.sensory) || (r.defects || []).length > 0) {
        Text(`五维 ${sensoryStr(r.sensory)}${(r.defects || []).length > 0 ? ` · 缺陷 ${r.defects.join('/')}` : ''}`)
          .tinyText(this.t().faint).margin({ top: 3 })
      }
      if (r.tasters.length > 0) {
        Text(`品鉴：${r.tasters.map((t: Taster): string => `${t.who}：${t.text}`).join('；')}`)
          .tinyText(this.t().faint).margin({ top: 3 })
      }
      Text(this.getShotDiff(r))
        .fontSize(11.5).fontColor(this.t().warn)
        .margin({ top: 5 })

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Button('▤ 卡片')
            .softBtn(this.t().okbg, this.t().ok, this.t().line)
            .layoutWeight(1).fontSize(12)
            .onClick(() => this.onOpenDetail(r.id))
          Button('✎ 编辑')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1).fontSize(12)
            .onClick(() => this.onEditShot(r))
        }
        .width('100%')
        Row({ space: 6 }) {
          Button('设为基线')
            .softBtn(this.t().soft, this.t().muted, this.t().line)
            .layoutWeight(1).fontSize(12)
            .onClick(() => this.onSetBaseline(r))
          Button('删除')
            .softBtn(this.t().soft, this.t().danger, this.t().line)
            .layoutWeight(1).fontSize(12)
            .onClick(() => this.onDeleteShot(r))
        }
        .width('100%')
      }
      .width('100%').margin({ top: 8 })
    }
    .cardBox(this.t().card, this.t().line)
  }

  build() {
    Column() {
      Column() {
        this.filterHeader()

        if (this.totalShotsCount === 0) {
          Text('还没有记录。保存一杯后这里会出现调参时间线。')
            .tinyText(this.t().muted).width('100%').padding(16)
        } else if (this.visibleCount === 0) {
          Text('没有符合筛选条件的记录。点「重置」看全部。')
            .tinyText(this.t().muted).width('100%').padding(16)
        } else {
          List() {
            LazyForEach(this.shotSource, (r: Shot) => {
              ListItem() {
                this.logCard(r)
              }
            }, (r: Shot) => `${r.id}-${r.updatedAt}-${this.cmpBase}`)
          }
          .width('100%')
          .layoutWeight(1)
          .lanes(this.isWide ? 2 : 1, 10)
          .cachedCount(6)
          .scrollBar(BarState.Off)
          .padding({ bottom: 14 })
        }
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: this.isWide ? 1160 : 1200 })
      .padding({
        left: this.isWide ? 22 : 12,
        right: this.isWide ? 22 : 12,
        top: this.isWide ? 18 : 12
      })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

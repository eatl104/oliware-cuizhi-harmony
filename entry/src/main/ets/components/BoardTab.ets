/**
 * 「看板」Tab 组件：
 * - 顶部对齐 Web 端「萃取统计看板」：豆子筛选、4 项核心 KPI、近 12 周萃取热力图、近 20 杯萃取趋势图、各方案表现统计表
 * - 下方保留预计算好的 DocAnalytics 分析卡（萃取稳定性、各豆最佳参数、五维风味画像、最常出现风味、同豆对比）
 */
import {
  Bean, SENS, SensorDef, sensorOf, Sensory, Shot, TasteCount, Theme, themeOf, zeroSensory
} from '../model/Model';
import {
  analyzeScreenProfile, CurveAnalytics, derive, dispProfileName, iso, preShort, segBrief, shotRow, starStr
} from '../model/Logic';

interface HeatmapCell {
  dateIso: string;
  count: number;
  level: number;
}

interface TrendPoint {
  dateLabel: string;
  timeSec: number;
  firstDripSec: number;
  star: number;
}

interface ProfileStatRow {
  name: string;
  count: number;
  avgTime: string;
  avgWeight: string;
  avgStar: string;
  chanPct: string;
  chanRateNum: number;
}

interface ProfileAgg {
  n: number;
  tSum: number;
  tCnt: number;
  wSum: number;
  wCnt: number;
  sSum: number;
  sCnt: number;
  cTot: number;
  cBad: number;
}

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
  @Prop @Watch('onStatsInputChanged') rev: number = 0;
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop beans: Bean[] = [];
  @Prop shots: Shot[] = [];
  @Prop profileAliases: Record<string, string> = {};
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

  @State @Watch('onStatsInputChanged') statsBeanId: string = '';
  @State totalCups: number = 0;
  @State last7Cups: number = 0;
  @State filteredAvgStar: string = '--';
  @State cleanPctText: string = '--';
  @State hmCols: HeatmapCell[][] = [];
  @State hmActiveDays: number = 0;
  @State hmMaxDay: number = 0;
  @State selectedHmInfo: string = '';
  @State trendPoints: TrendPoint[] = [];
  @State profileRows: ProfileStatRow[] = [];
  @State @Watch('redrawTrend') trendW: number = 300;

  private trendSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private trendCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.trendSettings);
  private trendReady: boolean = false;
  private statsRecomputing: boolean = false;
  private analyticsCache: Map<string, CurveAnalytics> = new Map<string, CurveAnalytics>();

  aboutToAppear(): void {
    this.recomputeStats();
  }

  private onStatsInputChanged(): void {
    if (this.statsRecomputing) {
      return;
    }
    this.recomputeStats();
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private hmColor(level: number): string {
    if (level <= 0) return '#EFEAE0';
    if (level === 1) return '#E6D3B3';
    if (level === 2) return '#D4AE74';
    if (level === 3) return '#B37D2B';
    return '#7A4E10';
  }

  private recomputeStats(): void {
    this.statsRecomputing = true;
    let beanFilter: string = this.statsBeanId;
    if (beanFilter !== '') {
      let exists: boolean = false;
      for (let i: number = 0; i < this.beans.length; i++) {
        if (this.beans[i].id === beanFilter) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        beanFilter = '';
        this.statsBeanId = '';
      }
    }

    const list: Shot[] = beanFilter !== ''
      ? this.shots.filter((s: Shot): boolean => s.beanId === beanFilter)
      : this.shots;

    // 1. 每杯最多分析一次曲线，供 KPI / 趋势图 / 方案表复用
    const analyticsMap: Map<string, CurveAnalytics> = new Map<string, CurveAnalytics>();
    const nowMs: number = Date.now();
    const dayMs: number = 86400000;
    let last7: number = 0;
    let starSum: number = 0;
    let starCnt: number = 0;
    let withCurve: number = 0;
    let cleanCurve: number = 0;
    const dayCounts: Map<string, number> = new Map<string, number>();

    for (let i: number = 0; i < list.length; i++) {
      const s: Shot = list[i];
      const dt: Date = new Date(s.createdAt);
      const ms: number = dt.getTime();
      if (!isNaN(ms)) {
        if (nowMs - ms <= 7 * dayMs && ms <= nowMs + dayMs) {
          last7++;
        }
        const key: string = iso(dt);
        dayCounts.set(key, (dayCounts.get(key) || 0) + 1);
      }
      if (s.star > 0) {
        starSum += s.star;
        starCnt++;
      }
      if (s.screenProfile !== undefined && s.screenProfile.samples && s.screenProfile.samples.length >= 2) {
        const sp = s.screenProfile;
        const cacheKey: string = `${s.id}:${s.updatedAt || 0}:${sp.samples.length}:${sp.duration}:${sp.pressureMax}:${sp.flowMax}`;
        let ca: CurveAnalytics | undefined = this.analyticsCache.get(cacheKey);
        if (ca === undefined) {
          if (this.analyticsCache.size > 1000) {
            this.analyticsCache.clear();
          }
          ca = analyzeScreenProfile(sp);
          this.analyticsCache.set(cacheKey, ca);
        }
        analyticsMap.set(s.id, ca);
        withCurve++;
        if (ca.channelingMs < 0) {
          cleanCurve++;
        }
      }
    }

    this.totalCups = list.length;
    this.last7Cups = last7;
    this.filteredAvgStar = starCnt > 0 ? `${(starSum / starCnt).toFixed(1)} ★` : '--';
    this.cleanPctText = withCurve > 0 ? `${Math.round(cleanCurve / withCurve * 100)}%` : '--';

    // 2. 近 12 周（84 天）活动热力图（夏令时安全：用本地 Date.setDate 递推）
    const now: Date = new Date();
    const cols: HeatmapCell[][] = [];
    let activeDays: number = 0;
    let maxDay: number = 0;
    for (let col: number = 0; col < 12; col++) {
      const weekCells: HeatmapCell[] = [];
      for (let row: number = 0; row < 7; row++) {
        const idx: number = col * 7 + row;
        const dt: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate());
        dt.setDate(dt.getDate() - (83 - idx));
        const key: string = iso(dt);
        const c: number = dayCounts.get(key) || 0;
        if (c > 0) {
          activeDays++;
        }
        if (c > maxDay) {
          maxDay = c;
        }
        const lv: number = c === 0 ? 0 : (c === 1 ? 1 : (c === 2 ? 2 : (c <= 4 ? 3 : 4)));
        weekCells.push({ dateIso: key, count: c, level: lv });
      }
      cols.push(weekCells);
    }
    this.hmCols = cols;
    this.hmActiveDays = activeDays;
    this.hmMaxDay = maxDay;

    // 3. 近 20 杯萃取趋势（时间正序：旧 -> 新）
    const sortedByTime: Shot[] = list.slice().sort(
      (a: Shot, b: Shot): number => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime()
    );
    const recent: Shot[] = sortedByTime.slice(0, 20).reverse();
    const pts: TrendPoint[] = [];
    for (let i: number = 0; i < recent.length; i++) {
      const s: Shot = recent[i];
      const dt: Date = new Date(s.createdAt);
      const label: string = isNaN(dt.getTime()) ? '' : `${dt.getMonth() + 1}/${dt.getDate()}`;
      const timeRaw: number = Number(s.time) || (s.screenProfile ? s.screenProfile.duration : 0) || 0;
      const ca: CurveAnalytics | undefined = analyticsMap.get(s.id);
      pts.push({
        dateLabel: label,
        timeSec: timeRaw > 0 ? timeRaw : 0,
        firstDripSec: ca !== undefined ? ca.firstDripSec : -1,
        star: Number(s.star) || 0
      });
    }
    this.trendPoints = pts;

    // 4. 各方案表现统计表
    const grp: Map<string, ProfileAgg> = new Map<string, ProfileAgg>();
    for (let i: number = 0; i < list.length; i++) {
      const s: Shot = list[i];
      const rawName: string = (s.curve && s.curve.trim() !== '')
        ? s.curve.trim()
        : ((s.screenProfile && s.screenProfile.mode && s.screenProfile.mode.trim() !== '')
          ? s.screenProfile.mode.trim()
          : (s.mode || '未注明'));
      const dispName: string = dispProfileName(rawName, this.profileAliases) || rawName || '未注明';
      let g: ProfileAgg | undefined = grp.get(dispName);
      if (g === undefined) {
        g = { n: 0, tSum: 0, tCnt: 0, wSum: 0, wCnt: 0, sSum: 0, sCnt: 0, cTot: 0, cBad: 0 };
        grp.set(dispName, g);
      }
      g.n++;
      const tv: number = Number(s.time) || (s.screenProfile ? s.screenProfile.duration : 0) || 0;
      if (tv > 0) {
        g.tSum += tv;
        g.tCnt++;
      }
      const wv: number = Number(s.yield) || (s.screenProfile && s.screenProfile.weightMax ? s.screenProfile.weightMax : 0) || 0;
      if (wv > 0) {
        g.wSum += wv;
        g.wCnt++;
      }
      if (s.star > 0) {
        g.sSum += s.star;
        g.sCnt++;
      }
      const ca: CurveAnalytics | undefined = analyticsMap.get(s.id);
      if (ca !== undefined) {
        g.cTot++;
        if (ca.channelingMs >= 0) {
          g.cBad++;
        }
      }
    }

    const rows: ProfileStatRow[] = [];
    grp.forEach((g: ProfileAgg, name: string) => {
      const chanRateNum: number = g.cTot > 0 ? Math.round(g.cBad / g.cTot * 100) : -1;
      rows.push({
        name: name,
        count: g.n,
        avgTime: g.tCnt > 0 ? `${(g.tSum / g.tCnt).toFixed(1)}s` : '—',
        avgWeight: g.wCnt > 0 ? `${(g.wSum / g.wCnt).toFixed(1)}g` : '—',
        avgStar: g.sCnt > 0 ? `${(g.sSum / g.sCnt).toFixed(1)}★` : '—',
        chanPct: chanRateNum >= 0 ? `${chanRateNum}%` : '—',
        chanRateNum: chanRateNum
      });
    });
    rows.sort((a: ProfileStatRow, b: ProfileStatRow): number => b.count - a.count);
    this.profileRows = rows;

    this.redrawTrend();
    this.statsRecomputing = false;
  }

  private redrawTrend(): void {
    if (this.trendReady) {
      this.drawTrendCanvas();
    }
  }

  private strokeTrendLine(
    ctx: CanvasRenderingContext2D,
    vals: number[],
    xOf: (idx: number) => number,
    yOf: (val: number) => number,
    color: string,
    lineWidth: number,
    dashed: boolean
  ): void {
    ctx.save();
    ctx.strokeStyle = color;
    ctx.lineWidth = lineWidth;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    if (dashed) {
      ctx.setLineDash([4, 3]);
    }
    ctx.beginPath();
    let started: boolean = false;
    for (let i: number = 0; i < vals.length; i++) {
      const v: number = vals[i];
      if (v <= 0) {
        started = false;
        continue;
      }
      const x: number = xOf(i);
      const y: number = yOf(v);
      if (!started) {
        ctx.moveTo(x, y);
        started = true;
      } else {
        ctx.lineTo(x, y);
      }
    }
    ctx.stroke();
    ctx.restore();
  }

  private drawTrendCanvas(): void {
    if (!this.trendReady) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.trendCtx;
    const W: number = Math.max(220, this.trendW);
    const H: number = 168;
    ctx.clearRect(0, 0, W, H);

    const pts: TrendPoint[] = this.trendPoints;
    if (pts.length < 2) {
      ctx.fillStyle = this.t().faint;
      ctx.font = '12vp sans-serif';
      ctx.textAlign = 'center';
      ctx.fillText('至少需要 2 杯记录才能绘制趋势图', W / 2, H / 2);
      return;
    }

    const padL: number = 32;
    const padR: number = 28;
    const padT: number = 16;
    const padB: number = 22;
    const pw: number = Math.max(80, W - padL - padR);
    const ph: number = H - padT - padB;

    const tVals: number[] = [];
    const dVals: number[] = [];
    const sVals: number[] = [];
    let maxTime: number = 0;
    for (let i: number = 0; i < pts.length; i++) {
      tVals.push(pts[i].timeSec);
      dVals.push(pts[i].firstDripSec);
      sVals.push(pts[i].star);
      if (pts[i].timeSec > maxTime) {
        maxTime = pts[i].timeSec;
      }
    }
    const tMax: number = Math.max(40, Math.ceil(maxTime / 10) * 10);

    const xOf = (idx: number): number => padL + (idx / (pts.length - 1)) * pw;
    const yT = (v: number): number => padT + ph - Math.max(0, Math.min(1, v / tMax)) * ph;
    const yS = (v: number): number => padT + ph - Math.max(0, Math.min(1, v / 5)) * ph;

    // 水平网格与左右坐标轴
    ctx.strokeStyle = this.t().line;
    ctx.lineWidth = 1;
    ctx.font = '10vp sans-serif';
    for (let i: number = 0; i <= 4; i++) {
      const y: number = padT + ph * (i / 4);
      ctx.beginPath();
      ctx.moveTo(padL, y);
      ctx.lineTo(padL + pw, y);
      ctx.stroke();

      ctx.fillStyle = this.t().faint;
      ctx.textAlign = 'right';
      ctx.fillText(`${Math.round(tMax * (1 - i / 4))}s`, padL - 4, y + 3);

      ctx.fillStyle = '#B37D2B';
      ctx.textAlign = 'left';
      ctx.fillText(`${(5 * (1 - i / 4)).toFixed(0)}★`, padL + pw + 4, y + 3);
    }

    // 三条趋势折线
    this.strokeTrendLine(ctx, tVals, xOf, yT, '#0284C7', 2, false);
    this.strokeTrendLine(ctx, dVals, xOf, yT, '#059669', 1.8, true);
    this.strokeTrendLine(ctx, sVals, xOf, yS, '#B37D2B', 1.8, false);

    // 底部日期刻度（最多均匀展示约 5 个）
    const step: number = Math.max(1, Math.floor(pts.length / 5));
    ctx.fillStyle = this.t().faint;
    ctx.textAlign = 'center';
    for (let i: number = 0; i < pts.length; i++) {
      if (i === 0 || i === pts.length - 1 || i % step === 0) {
        if (pts[i].dateLabel !== '') {
          ctx.fillText(pts[i].dateLabel, xOf(i), H - 6);
        }
      }
    }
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
  kpiTile(label: string, val: string, valColor: string) {
    Column({ space: 2 }) {
      Text(label).fontSize(11).fontColor(this.t().muted).maxLines(1)
      Text(val).fontSize(17.5).fontWeight(FontWeight.Bold).fontColor(valColor).maxLines(1)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 10, right: 8, top: 9, bottom: 9 })
    .backgroundColor(this.t().soft)
    .border({ width: 1, color: this.t().line })
    .borderRadius(11)
  }

  @Builder
  beanFilterChip(label: string, beanId: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.statsBeanId === beanId ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.statsBeanId === beanId ? this.t().onBrand : this.t().muted)
      .height(36).padding({ left: 12, right: 12 })
      .textAlign(TextAlign.Center)
      .backgroundColor(this.statsBeanId === beanId ? this.t().brand : this.t().field)
      .border({ width: 1, color: this.statsBeanId === beanId ? this.t().brand : this.t().line })
      .borderRadius(18)
      .maxLines(1)
      .onClick(() => {
        if (this.statsBeanId !== beanId) {
          this.statsBeanId = beanId;
        }
      })
  }

  @Builder
  statsOverviewCard() {
    Column() {
      this.cardTitle('萃取统计看板', `${this.totalCups} 杯`)

      // 豆子筛选胶囊条
      Scroll() {
        Row({ space: 6 }) {
          this.beanFilterChip('全部豆子', '')
          ForEach(this.beans, (b: Bean) => {
            this.beanFilterChip(b.name, b.id)
          }, (b: Bean) => `bf-${b.id}-${this.statsBeanId === b.id ? 1 : 0}`)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .margin({ bottom: 10 })

      // 4 格核心 KPI
      Row({ space: 6 }) {
        this.kpiTile('累计记录', `${this.totalCups} 杯`, this.t().ink)
        this.kpiTile('近 7 天', `${this.last7Cups} 杯`, this.t().brand)
        this.kpiTile('平均评分', this.filteredAvgStar, '#B37D2B')
        this.kpiTile('无通道率', this.cleanPctText, this.t().ok)
      }
      .width('100%')

      if (this.statsBeanId === '' && this.totalStatsText !== '') {
        Text(this.totalStatsText).tinyText(this.t().muted).margin({ top: 8 })
      }
    }
    .cardBox(this.t().card, this.t().line)
  }

  @Builder
  heatmapCard() {
    Column() {
      this.cardTitle('近 12 周萃取热力图', `活跃 ${this.hmActiveDays} 天 · 最高 ${this.hmMaxDay} 杯`)

      Row({ space: 4 }) {
        ForEach(this.hmCols, (week: HeatmapCell[], colIdx: number) => {
          Column({ space: 4 }) {
            ForEach(week, (cell: HeatmapCell) => {
              Column()
                .width('100%')
                .aspectRatio(1)
                .backgroundColor(this.hmColor(cell.level))
                .borderRadius(3.5)
                .border({
                  width: this.selectedHmInfo.indexOf(cell.dateIso) === 0 ? 1.5 : 0,
                  color: this.t().brand
                })
                .onClick(() => {
                  this.selectedHmInfo = `${cell.dateIso}：${cell.count} 杯`;
                })
            }, (cell: HeatmapCell) => `${cell.dateIso}-${cell.count}-${this.selectedHmInfo.indexOf(cell.dateIso) === 0 ? 1 : 0}`)
          }
          .layoutWeight(1)
        }, (week: HeatmapCell[], colIdx: number) => `w-${colIdx}-${week.length > 0 ? week[0].dateIso : ''}-${this.hmActiveDays}-${this.totalCups}`)
      }
      .width('100%')
      .margin({ top: 2, bottom: 8 })

      Row() {
        Text(this.selectedHmInfo !== '' ? this.selectedHmInfo : '点击方块查看当日杯数')
          .tinyText(this.t().muted)
          .layoutWeight(1)
          .maxLines(1)
        Row({ space: 3 }) {
          Text('少').fontSize(10).fontColor(this.t().faint)
          ForEach([0, 1, 2, 3, 4], (lv: number) => {
            Column()
              .width(10).height(10)
              .backgroundColor(this.hmColor(lv))
              .borderRadius(2.5)
          })
          Text('多').fontSize(10).fontColor(this.t().faint)
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.t().card)
    .borderRadius(16)
    .border({ width: 1, color: this.t().line })
  }

  @Builder
  trendCard() {
    Column() {
      Row({ space: 8 }) {
        Text('近 20 杯萃取趋势').fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Row({ space: 8 }) {
          Text('— 时长').fontSize(10.5).fontColor('#0284C7')
          Text('-- 首滴').fontSize(10.5).fontColor('#059669')
          Text('— 评分').fontSize(10.5).fontColor('#B37D2B')
        }
      }
      .width('100%')
      .margin({ bottom: 6 })

      Canvas(this.trendCtx)
        .width('100%')
        .height(168)
        .backgroundColor(this.t().soft)
        .borderRadius(10)
        .onReady(() => {
          this.trendReady = true;
          this.drawTrendCanvas();
        })
        .onAreaChange((_oldVal: Area, newVal: Area) => {
          const w: number = Number(newVal.width);
          if (w > 120 && Math.abs(w - this.trendW) > 1) {
            this.trendW = w;
          }
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.t().card)
    .borderRadius(16)
    .border({ width: 1, color: this.t().line })
  }

  @Builder
  profileTableCard() {
    Column() {
      this.cardTitle('各方案表现统计', `${this.profileRows.length} 个方案`)
      if (this.profileRows.length === 0) {
        Text('暂无统计数据').tinyText(this.t().muted).width('100%').textAlign(TextAlign.Center).padding(8)
      } else {
        // 表头
        Row() {
          Text('方案').fontSize(11.5).fontColor(this.t().faint).layoutWeight(2.1)
          Text('杯数').fontSize(11.5).fontColor(this.t().faint).layoutWeight(0.8).textAlign(TextAlign.Center)
          Text('均时').fontSize(11.5).fontColor(this.t().faint).layoutWeight(1).textAlign(TextAlign.Center)
          Text('均重').fontSize(11.5).fontColor(this.t().faint).layoutWeight(1).textAlign(TextAlign.Center)
          Text('均分').fontSize(11.5).fontColor(this.t().faint).layoutWeight(1).textAlign(TextAlign.Center)
          Text('通道率').fontSize(11.5).fontColor(this.t().faint).layoutWeight(1).textAlign(TextAlign.End)
        }
        .width('100%')
        .padding({ bottom: 6 })
        .border({ width: { bottom: 1 }, color: this.t().line })

        ForEach(this.profileRows, (row: ProfileStatRow) => {
          Row() {
            Text(row.name)
              .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
              .layoutWeight(2.1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(`${row.count}`)
              .fontSize(12).fontColor(this.t().muted).layoutWeight(0.8).textAlign(TextAlign.Center)
            Text(row.avgTime)
              .fontSize(12).fontColor(this.t().ink).layoutWeight(1).textAlign(TextAlign.Center)
            Text(row.avgWeight)
              .fontSize(12).fontColor(this.t().ink).layoutWeight(1).textAlign(TextAlign.Center)
            Text(row.avgStar)
              .fontSize(12).fontColor('#B37D2B').layoutWeight(1).textAlign(TextAlign.Center)
            Text(row.chanPct)
              .fontSize(12)
              .fontWeight(row.chanRateNum >= 30 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(row.chanRateNum >= 30 ? this.t().warn : (row.chanRateNum === 0 ? this.t().ok : this.t().muted))
              .layoutWeight(1).textAlign(TextAlign.End)
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          .border({ width: { bottom: 1 }, color: this.t().line })
        }, (row: ProfileStatRow) => `pf-${row.name}-${row.count}-${row.chanPct}`)
      }
    }
    .cardBox(this.t().card, this.t().line)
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
          // 1. 萃取统计看板总览 + 豆子筛选 + 4 格 KPI
          this.statsOverviewCard()

          // 2. 近 12 周热力图 + 近 20 杯萃取趋势（宽屏双列并排，窄屏上下堆叠）
          if (this.isWide) {
            Row({ space: 10 }) {
              Column() {
                this.heatmapCard()
              }.layoutWeight(1)
              Column() {
                this.trendCard()
              }.layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .margin({ bottom: 10 })
          } else {
            Column({ space: 10 }) {
              this.heatmapCard()
              this.trendCard()
            }
            .width('100%')
            .margin({ bottom: 10 })
          }

          // 3. 各方案表现统计表
          this.profileTableCard()

          // 4. 既有深度分析卡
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

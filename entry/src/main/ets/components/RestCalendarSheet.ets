/**
 * 咖啡豆最佳赏味期日历、自定义养豆周期规则（烘焙度/烘焙商）与系统到点推送提醒弹窗。
 */
import { common } from '@kit.AbilityKit';
import { recordRecentError } from '../data/ErrorCenter';
import { Bean, BEAN_COLORS, RestRuleItem, ROASTS, Theme, themeOf } from '../model/Model';
import { addDaysIso, daysSince, effectiveRestWindow, restWindow, RestWindow, todayIso } from '../model/Logic';
import {
  canScheduleBeanReminder, cancelBeanPeakReminder, loadReminderMap, loadRestRules,
  nextReminderTargetIso, openReminderPermissionSettings, ReminderOutcome, saveRestRules, scheduleBeanPeakReminder
} from '../data/RestRuleStore';

interface BeanPeakSpan {
  bean: Bean;
  win: RestWindow;
  startIso: string;
  endIso: string;
  ageNow: number;
  color: string;
}

interface CalCell {
  iso: string;
  day: number;
  inMonth: boolean;
  dotColors: string[];
  hasPeakStart: boolean;
}

interface BrandRuleRow {
  brand: string;
  rule: RestRuleItem;
}

@Component
export struct RestCalendarSheet {
  @Prop themeName: string = 'obsidian';
  @Prop beans: Bean[] = [];

  onClose: () => void = () => {};
  onRulesChanged: (rules: Record<string, RestRuleItem>) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State tab: string = 'cal'; // 'cal' | 'rules'
  @State viewYear: number = new Date().getFullYear();
  @State viewMonth: number = new Date().getMonth() + 1; // 1..12
  @State selectedIso: string = todayIso();
  @State rules: Record<string, RestRuleItem> = {};
  @State reminderMap: Record<string, number> = {};
  @State newBrandName: string = '';
  @State newBrandMin: number = 7;
  @State newBrandMax: number = 21;
  @State rulesVer: number = 0;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  aboutToAppear(): void {
    this.loadAll();
  }

  private async loadAll(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (!ctx) {
      return;
    }
    this.rules = await loadRestRules(ctx);
    this.reminderMap = await loadReminderMap(ctx);
    this.rulesVer += 1;
  }

  private activeSpans(): BeanPeakSpan[] {
    const _v: number = this.rulesVer;
    const out: BeanPeakSpan[] = [];
    for (let i: number = 0; i < this.beans.length; i++) {
      const b: Bean = this.beans[i];
      if (b.lifeStatus === '已喝完' || !b.roastDate || b.roastDate.length < 10) {
        continue;
      }
      const w: RestWindow = effectiveRestWindow(b, this.rules);
      const startIso: string = addDaysIso(b.roastDate, w.min);
      const endIso: string = addDaysIso(b.roastDate, w.max);
      if (startIso === '' || endIso === '') {
        continue;
      }
      const color: string = b.cardColor && b.cardColor !== ''
        ? b.cardColor
        : BEAN_COLORS[i % BEAN_COLORS.length];
      out.push({
        bean: b,
        win: w,
        startIso: startIso,
        endIso: endIso,
        ageNow: daysSince(b.roastDate),
        color: color
      });
    }
    return out;
  }

  private monthCells(spans: BeanPeakSpan[]): CalCell[] {
    const first: Date = new Date(this.viewYear, this.viewMonth - 1, 1);
    const firstDow: number = first.getDay(); // 0=Sun..6=Sat
    const daysInMonth: number = new Date(this.viewYear, this.viewMonth, 0).getDate();
    const cells: CalCell[] = [];

    for (let i: number = 0; i < firstDow; i++) {
      cells.push({ iso: `pad-pre-${i}`, day: 0, inMonth: false, dotColors: [], hasPeakStart: false });
    }
    const yStr: string = `${this.viewYear}`;
    const mStr: string = `${this.viewMonth}`.padStart(2, '0');
    for (let d: number = 1; d <= daysInMonth; d++) {
      const dStr: string = `${d}`.padStart(2, '0');
      const isoStr: string = `${yStr}-${mStr}-${dStr}`;
      const dots: string[] = [];
      let peakStart: boolean = false;
      for (let k: number = 0; k < spans.length; k++) {
        const sp: BeanPeakSpan = spans[k];
        if (isoStr === sp.startIso) {
          peakStart = true;
        }
        if (isoStr >= sp.startIso && isoStr <= sp.endIso && dots.length < 4) {
          dots.push(sp.color);
        }
      }
      cells.push({ iso: isoStr, day: d, inMonth: true, dotColors: dots, hasPeakStart: peakStart });
    }
    while (cells.length % 7 !== 0) {
      cells.push({ iso: `pad-post-${cells.length}`, day: 0, inMonth: false, dotColors: [], hasPeakStart: false });
    }
    return cells;
  }

  private shiftMonth(delta: number): void {
    let m: number = this.viewMonth + delta;
    let y: number = this.viewYear;
    if (m < 1) {
      m = 12;
      y -= 1;
    } else if (m > 12) {
      m = 1;
      y += 1;
    }
    this.viewYear = y;
    this.viewMonth = m;
    const now: Date = new Date();
    if (y === now.getFullYear() && m === now.getMonth() + 1) {
      this.selectedIso = todayIso();
    } else {
      const mm: string = `${m}`.padStart(2, '0');
      this.selectedIso = `${y}-${mm}-01`;
    }
  }

  private jumpToday(): void {
    const now: Date = new Date();
    this.viewYear = now.getFullYear();
    this.viewMonth = now.getMonth() + 1;
    this.selectedIso = todayIso();
  }

  private spansOnDay(spans: BeanPeakSpan[], isoStr: string): BeanPeakSpan[] {
    return spans.filter((sp: BeanPeakSpan): boolean => isoStr >= sp.startIso && isoStr <= sp.endIso);
  }

  private statusBadge(sp: BeanPeakSpan): string {
    if (sp.ageNow < sp.win.min) {
      return `养豆中 · 还有 ${sp.win.min - sp.ageNow} 天`;
    }
    if (sp.ageNow > sp.win.max) {
      return `偏老 · 超期 ${sp.ageNow - sp.win.max} 天`;
    }
    return `适饮期 · 剩 ${sp.win.max - sp.ageNow} 天`;
  }

  private hasReminder(beanId: string): boolean {
    const rid: number | undefined = this.reminderMap[beanId];
    return rid !== undefined && rid !== 0;
  }

  private canRemind(bean: Bean): boolean {
    return canScheduleBeanReminder(bean, this.rules);
  }

  private reminderDateText(bean: Bean): string {
    const iso: string = nextReminderTargetIso(bean, this.rules);
    return iso !== '' ? `${iso} 09:00` : '';
  }

  private reminderKindText(beanId: string): string {
    const rid: number | undefined = this.reminderMap[beanId];
    return rid !== undefined && rid < 0 ? '系统日历' : '系统提醒';
  }

  private async toggleReminder(bean: Bean): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (!ctx) {
      return;
    }
    const existing: number | undefined = this.reminderMap[bean.id];
    if (existing !== undefined && existing !== 0) {
      await cancelBeanPeakReminder(ctx, bean.id);
      this.reminderMap = await loadReminderMap(ctx);
      this.onToast(`已取消「${bean.name}」的赏味期提醒`);
      return;
    }
    const res: ReminderOutcome = await scheduleBeanPeakReminder(ctx, bean, this.rules);
    if (res.ok) {
      this.reminderMap = await loadReminderMap(ctx);
      this.onToast(res.message);
      return;
    }
    recordRecentError(ctx, '提醒', res.message);
    const needSettings: boolean = res.message.indexOf('权限') >= 0 || res.message.indexOf('通知') >= 0 ||
      res.message.indexOf('代理提醒') >= 0;
    if (needSettings) {
      this.getUIContext().showAlertDialog({
        title: '需要系统权限',
        message: res.message,
        autoCancel: true,
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: {
          value: '去设置',
          action: () => {
            openReminderPermissionSettings(ctx).then((ok: boolean) => {
              if (!ok) {
                this.onToast('无法打开系统设置，请手动到 系统设置 > 应用 > 豆迹 开启权限');
              }
            });
          }
        }
      });
    } else {
      this.onToast(res.message);
    }
  }

  private getRoastRule(roast: string): RestRuleItem {
    const key: string = `roast:${roast}`;
    const custom: RestRuleItem | undefined = this.rules[key];
    if (custom !== undefined) {
      return custom;
    }
    const def: RestWindow = restWindow(roast);
    return { min: def.min, max: def.max };
  }

  private async updateRule(key: string, minD: number, maxD: number): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const clampedMin: number = Math.max(0, Math.min(60, Math.round(minD)));
    const clampedMax: number = Math.max(clampedMin + 1, Math.min(365, Math.round(maxD)));
    const next: Record<string, RestRuleItem> = {};
    const keys: string[] = Object.keys(this.rules);
    for (let i: number = 0; i < keys.length; i++) {
      next[keys[i]] = this.rules[keys[i]];
    }
    next[key] = { min: clampedMin, max: clampedMax };
    this.rules = next;
    this.rulesVer += 1;
    if (ctx) {
      await saveRestRules(ctx, next);
    }
    this.onRulesChanged(next);
  }

  private async deleteRule(key: string): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const next: Record<string, RestRuleItem> = {};
    const keys: string[] = Object.keys(this.rules);
    for (let i: number = 0; i < keys.length; i++) {
      if (keys[i] !== key) {
        next[keys[i]] = this.rules[keys[i]];
      }
    }
    this.rules = next;
    this.rulesVer += 1;
    if (ctx) {
      await saveRestRules(ctx, next);
    }
    this.onRulesChanged(next);
    this.onToast('已删除自定义规则');
  }

  private brandRuleRows(): BrandRuleRow[] {
    const out: BrandRuleRow[] = [];
    const keys: string[] = Object.keys(this.rules);
    for (let i: number = 0; i < keys.length; i++) {
      const k: string = keys[i];
      if (k.indexOf('brand:') === 0) {
        out.push({ brand: k.slice(6), rule: this.rules[k] });
      }
    }
    return out;
  }

  private knownBrands(): string[] {
    const seen: Record<string, boolean> = {};
    const out: string[] = [];
    for (let i: number = 0; i < this.beans.length; i++) {
      const br: string = (this.beans[i].brand || '').trim();
      if (br !== '' && !seen[br]) {
        seen[br] = true;
        out.push(br);
      }
    }
    return out;
  }

  @Builder
  calendarTabView() {
    Column({ space: 10 }) {
      // 月份导航 + 网格
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text('‹')
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            .width(32).height(30).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.shiftMonth(-1))
          Text(`${this.viewYear} 年 ${this.viewMonth} 月`)
            .fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            .layoutWeight(1).textAlign(TextAlign.Center)
          Text('今天')
            .fontSize(11.5).fontColor(this.t().brand)
            .padding({ left: 8, right: 8, top: 5, bottom: 5 })
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.jumpToday())
          Text('›')
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            .width(32).height(30).textAlign(TextAlign.Center)
            .backgroundColor(this.t().field).borderRadius(8)
            .onClick(() => this.shiftMonth(1))
        }.width('100%')

        // 星期头
        Grid() {
          ForEach(['日', '一', '二', '三', '四', '五', '六'], (wd: string) => {
            GridItem() {
              Text(wd).fontSize(11).fontColor(this.t().faint).textAlign(TextAlign.Center)
            }
          })
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr')
        .width('100%').height(20)

        // 日期格子
        Grid() {
          ForEach(this.monthCells(this.activeSpans()), (cell: CalCell) => {
            GridItem() {
              if (cell.inMonth) {
                Column({ space: 2 }) {
                  Text(`${cell.day}`)
                    .fontSize(12.5)
                    .fontWeight(cell.iso === todayIso() || cell.iso === this.selectedIso ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(cell.iso === todayIso() ? this.t().brand : this.t().ink)
                  Row({ space: 2 }) {
                    ForEach(cell.dotColors, (c: string, idx: number) => {
                      Row().width(5).height(5).borderRadius(2.5).backgroundColor(c)
                    }, (c: string, idx: number) => `${cell.iso}_${idx}_${c}`)
                  }.height(6).justifyContent(FlexAlign.Center)
                  if (cell.hasPeakStart) {
                    Row().width(14).height(2).borderRadius(1).backgroundColor(this.t().brand)
                  } else {
                    Row().width(14).height(2)
                  }
                }
                .width('100%').height(42)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(cell.iso === this.selectedIso ? this.t().soft : Color.Transparent)
                .border({
                  width: cell.iso === this.selectedIso ? 1.2 : 0,
                  color: this.t().brand
                })
                .borderRadius(8)
                .onClick(() => { this.selectedIso = cell.iso; })
              } else {
                Row().width('100%').height(42)
              }
            }
          }, (cell: CalCell) => `${cell.iso}_${this.rulesVer}_${cell.dotColors.join(',')}_${cell.hasPeakStart}_${this.selectedIso === cell.iso}`)
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr')
        .rowsGap(3)
        .columnsGap(2)
        .width('100%')

        Text('圆点=当天处于最佳赏味期的豆子 · 底线=该日刚进入最佳赏味期')
          .fontSize(10.5).fontColor(this.t().faint)
      }
      .width('100%').padding(10)
      .backgroundColor(this.t().card)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)

      // 选中日期适饮豆列表
      Column({ space: 6 }) {
        Text(`${this.selectedIso} 处于最佳赏味期的豆子`)
          .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        if (this.spansOnDay(this.activeSpans(), this.selectedIso).length === 0) {
          Text('这一天暂无处于最佳赏味期的在喝豆子')
            .fontSize(12).fontColor(this.t().faint).padding({ top: 4, bottom: 4 })
        } else {
          ForEach(this.spansOnDay(this.activeSpans(), this.selectedIso), (sp: BeanPeakSpan) => {
            Row({ space: 8 }) {
              Row().width(8).height(28).borderRadius(4).backgroundColor(sp.color)
              Column({ space: 2 }) {
                Text(`${sp.bean.name}${sp.startIso === this.selectedIso ? ' · 今日入巅峰' : ''}`)
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
                Text(`${sp.startIso.slice(5)} ~ ${sp.endIso.slice(5)} · ${sp.win.tip}`)
                  .fontSize(11).fontColor(this.t().muted)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            }
            .width('100%').padding(8).backgroundColor(this.t().soft).borderRadius(9)
          }, (sp: BeanPeakSpan) => `day_${sp.bean.id}_${this.selectedIso}_${this.rulesVer}_${sp.startIso}_${sp.endIso}`)
        }
      }
      .width('100%').padding(10).alignItems(HorizontalAlign.Start)
      .backgroundColor(this.t().card)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)

      // 在喝/待喝豆赏味总览 + 推送提醒开关
      Column({ space: 8 }) {
        Text('在喝豆子赏味总览 & 到点推送提醒')
          .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        if (this.activeSpans().length === 0) {
          Text('请先在豆仓为咖啡豆填写烘焙日期').fontSize(12).fontColor(this.t().faint)
        } else {
          ForEach(this.activeSpans(), (sp: BeanPeakSpan) => {
            Row({ space: 8 }) {
              Row().width(6).height(38).borderRadius(3).backgroundColor(sp.color)
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(sp.bean.name).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (sp.bean.storageMode && sp.bean.storageMode !== '常温') {
                    Text(sp.bean.storageMode)
                      .fontSize(10).fontColor(this.t().brand)
                      .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                      .backgroundColor(this.t().field).borderRadius(6)
                  }
                }
                Text(`${this.statusBadge(sp)} · ${sp.startIso.slice(5)}~${sp.endIso.slice(5)}`)
                  .fontSize(11).fontColor(this.t().muted)
                Text(sp.win.tip).fontSize(10.5).fontColor(this.t().faint)
                if (this.hasReminder(sp.bean.id) && this.reminderDateText(sp.bean) !== '') {
                  Text(`已设提醒：${this.reminderDateText(sp.bean)}（${this.reminderKindText(sp.bean.id)}）`)
                    .fontSize(10.5).fontColor(this.t().ok)
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              if (this.hasReminder(sp.bean.id)) {
                Button('已设提醒')
                  .type(ButtonType.Normal)
                  .height(36).fontSize(13)
                  .fontColor(this.t().ok)
                  .backgroundColor(this.t().okbg)
                  .borderRadius(10)
                  .onClick(() => this.toggleReminder(sp.bean))
              } else if (this.canRemind(sp.bean)) {
                Button('设提醒')
                  .type(ButtonType.Normal)
                  .height(36).fontSize(13)
                  .fontColor(this.t().onBrand)
                  .backgroundColor(this.t().brand)
                  .borderRadius(10)
                  .onClick(() => this.toggleReminder(sp.bean))
              } else {
                Text('已过赏味期').fontSize(11).fontColor(this.t().faint)
              }
            }
            .width('100%').padding(8).backgroundColor(this.t().soft).borderRadius(10)
          }, (sp: BeanPeakSpan) => `all_${sp.bean.id}_${this.reminderMap[sp.bean.id] || 0}_${this.rulesVer}`)
        }
      }
      .width('100%').padding(10).alignItems(HorizontalAlign.Start)
      .backgroundColor(this.t().card)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)
    }.width('100%')
  }

  @Builder
  rulesTabView() {
    Column({ space: 10 }) {
      // 1. 按烘焙度自定义
      Column({ space: 8 }) {
        Text('按烘焙度自定义默认养豆周期（天）')
          .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Text('冷藏自动额外 +14 天、冷冻 +90 天（可在单支豆卡单独微调）')
          .fontSize(11).fontColor(this.t().faint)

        ForEach(ROASTS, (roast: string) => {
          Row({ space: 6 }) {
            Text(roast).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink).width(48)
            Text('起').fontSize(11).fontColor(this.t().muted)
            Text('−')
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .width(24).height(24).textAlign(TextAlign.Center)
              .backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => {
                const cur: RestRuleItem = this.getRoastRule(roast);
                this.updateRule(`roast:${roast}`, cur.min - 1, cur.max);
              })
            Text(`${this.getRoastRule(roast).min}`)
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().brand).width(24).textAlign(TextAlign.Center)
            Text('+')
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .width(24).height(24).textAlign(TextAlign.Center)
              .backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => {
                const cur: RestRuleItem = this.getRoastRule(roast);
                this.updateRule(`roast:${roast}`, cur.min + 1, cur.max);
              })
            Text('止').fontSize(11).fontColor(this.t().muted).margin({ left: 4 })
            Text('−')
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .width(24).height(24).textAlign(TextAlign.Center)
              .backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => {
                const cur: RestRuleItem = this.getRoastRule(roast);
                this.updateRule(`roast:${roast}`, cur.min, cur.max - 1);
              })
            Text(`${this.getRoastRule(roast).max}`)
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().brand).width(28).textAlign(TextAlign.Center)
            Text('+')
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
              .width(24).height(24).textAlign(TextAlign.Center)
              .backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => {
                const cur: RestRuleItem = this.getRoastRule(roast);
                this.updateRule(`roast:${roast}`, cur.min, cur.max + 1);
              })
            if (this.rules[`roast:${roast}`] !== undefined) {
              Text('默认')
                .fontSize(10.5).fontColor(this.t().muted)
                .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                .backgroundColor(this.t().soft).borderRadius(6)
                .onClick(() => this.deleteRule(`roast:${roast}`))
            }
          }
          .width('100%').padding({ top: 4, bottom: 4 })
        }, (roast: string) => `${roast}_${this.rulesVer}`)
      }
      .width('100%').padding(10).alignItems(HorizontalAlign.Start)
      .backgroundColor(this.t().card)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)

      // 2. 按烘焙商自定义
      Column({ space: 8 }) {
        Text('按烘焙商专属养豆周期（优先于烘焙度）')
          .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)

        if (this.knownBrands().length > 0) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.knownBrands(), (br: string) => {
              Text(br)
                .fontSize(11.5).fontColor(this.newBrandName === br ? this.t().onBrand : this.t().ink)
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .margin({ right: 6, bottom: 6 })
                .backgroundColor(this.newBrandName === br ? this.t().brand : this.t().field)
                .borderRadius(10)
                .onClick(() => { this.newBrandName = br; })
            })
          }.width('100%')
        }

        Row({ space: 6 }) {
          TextInput({ text: this.newBrandName, placeholder: '输入或点选烘焙商名' })
            .height(34).fontSize(12.5).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(8)
            .padding({ left: 8, right: 8 }).layoutWeight(1)
            .onChange((v: string) => { this.newBrandName = v; })
          Text(`${this.newBrandMin}~${this.newBrandMax}天`)
            .fontSize(12).fontColor(this.t().brand)
          Button('保存')
            .type(ButtonType.Normal)
            .height(36).fontSize(12).fontColor(this.t().onBrand)
            .backgroundColor(this.t().brand).borderRadius(10)
            .onClick(() => {
              const br: string = this.newBrandName.trim();
              if (br === '') {
                this.onToast('请先输入烘焙商名称');
                return;
              }
              this.updateRule(`brand:${br}`, this.newBrandMin, this.newBrandMax);
              this.newBrandName = '';
              this.onToast(`已保存烘焙商「${br}」养豆周期`);
            })
        }.width('100%')

        Row({ space: 10 }) {
          Row({ space: 4 }) {
            Text('起').fontSize(11.5).fontColor(this.t().muted)
            Text('−').width(24).height(24).textAlign(TextAlign.Center).backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => { this.newBrandMin = Math.max(0, this.newBrandMin - 1); })
            Text(`${this.newBrandMin}天`).fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text('+').width(24).height(24).textAlign(TextAlign.Center).backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => { this.newBrandMin = Math.min(this.newBrandMax - 1, this.newBrandMin + 1); })
          }
          Row({ space: 4 }) {
            Text('止').fontSize(11.5).fontColor(this.t().muted)
            Text('−').width(24).height(24).textAlign(TextAlign.Center).backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => { this.newBrandMax = Math.max(this.newBrandMin + 1, this.newBrandMax - 1); })
            Text(`${this.newBrandMax}天`).fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            Text('+').width(24).height(24).textAlign(TextAlign.Center).backgroundColor(this.t().field).borderRadius(6)
              .onClick(() => { this.newBrandMax = Math.min(365, this.newBrandMax + 1); })
          }
        }.width('100%')

        if (this.brandRuleRows().length > 0) {
          Column({ space: 6 }) {
            ForEach(this.brandRuleRows(), (row: BrandRuleRow) => {
              Row() {
                Text(`${row.brand}：第 ${row.rule.min} ~ ${row.rule.max} 天`)
                  .fontSize(12.5).fontColor(this.t().ink).layoutWeight(1)
                Text('删除')
                  .fontSize(11.5).fontColor(this.t().danger)
                  .onClick(() => this.deleteRule(`brand:${row.brand}`))
              }
              .width('100%').padding(8).backgroundColor(this.t().soft).borderRadius(8)
            }, (row: BrandRuleRow) => `${row.brand}_${row.rule.min}_${row.rule.max}`)
          }.width('100%')
        }
      }
      .width('100%').padding(10).alignItems(HorizontalAlign.Start)
      .backgroundColor(this.t().card)
      .border({ width: 1, color: this.t().line })
      .borderRadius(12)
    }.width('100%')
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('赏味期日历与养豆周期')
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        Text('✕')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().muted)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(14)
          .onClick(() => this.onClose())
      }
      .width('100%').padding({ left: 14, right: 14, top: 12 })

      // 顶部 Tab 切换
      Row({ space: 8 }) {
        Text('赏味日历')
          .fontSize(13).fontWeight(this.tab === 'cal' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.tab === 'cal' ? this.t().onBrand : this.t().ink)
          .height(36).layoutWeight(1).textAlign(TextAlign.Center)
          .backgroundColor(this.tab === 'cal' ? this.t().brand : this.t().field)
          .borderRadius(18)
          .onClick(() => { this.tab = 'cal'; })
        Text('养豆规则')
          .fontSize(13).fontWeight(this.tab === 'rules' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.tab === 'rules' ? this.t().onBrand : this.t().ink)
          .height(36).layoutWeight(1).textAlign(TextAlign.Center)
          .backgroundColor(this.tab === 'rules' ? this.t().brand : this.t().field)
          .borderRadius(18)
          .onClick(() => { this.tab = 'rules'; })
      }
      .width('100%').padding({ left: 14, right: 14 })

      Scroll() {
        Column() {
          if (this.tab === 'cal') {
            this.calendarTabView()
          } else {
            this.rulesTabView()
          }
        }
        .width('100%').padding({ left: 14, right: 14, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%').height('100%')
    .backgroundColor(this.t().bg)
  }
}

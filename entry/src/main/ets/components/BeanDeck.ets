/**
 * 豆仓集合视图组件：支持「扇形 / 卡堆」跟手翻牌与「列表」两种模式。
 * 手势位移（deckDX / deckDY / deckFade）状态完全隔离在本组件内，拖动时 60/120fps 局部刷新。
 */
import { curves } from '@kit.ArkUI';
import { Bean, RestRuleItem, Theme, themeOf } from '../model/Model';
import { batchCountOf, daysSince, num, starStr, Usage } from '../model/Logic';
import {
  beanBadgeTextOf, beanCardMetaOf, beanDeckStockOf, beanInkOf, beanLeftPctOf,
  beanOriginLineOf, beanStatusTextOfBean, beanStockShortOf, beanSubInkOf, beanToneOf
} from '../model/BeanDraft';
import { LabelPrintSheet } from './LabelPrintSheet';

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Component
export struct BeanDeck {
  @Prop @Watch('onBeansChanged') beans: Bean[] = [];
  @Prop beanView: string = 'card';
  @Prop themeName: string = 'obsidian';
  @Prop restRules: Record<string, RestRuleItem> = {};
  @Prop profileAliases: Record<string, string> = {};
  @Link deckScrollLock: boolean;
  getUsage: (b: Bean) => Usage = (): Usage => {
    return { pg: 0, pp: 0, used: 0, left: 0, calib: false, calibAt: '', after: 0 };
  };
  onEditBean: (b: Bean) => void = () => {};
  onRepurchaseBean: (b: Bean) => void = () => {};
  onCalibrateBean: (b: Bean) => void = () => {};
  onDeleteBean: (b: Bean) => void = () => {};

  @State cardDeck: string = 'fan';
  @State cardIdx: number = 0;
  @State deckDX: number = 0;
  @State deckDY: number = 0;
  @State deckFade: number = 1;
  @State beanActionsId: string = '';
  @State printBean: Bean | null = null;
  @State printOpen: boolean = false;

  private deckSX: number = 0;
  private deckSY: number = 0;
  private deckHeld: boolean = false;

  private onBeansChanged(): void {
    if (this.cardIdx >= this.beans.length) {
      this.cardIdx = Math.max(0, this.beans.length - 1);
    }
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private toggleBeanActions(id: string): void {
    this.beanActionsId = this.beanActionsId === id ? '' : id;
  }

  private deckI(): number {
    const n: number = this.beans.length;
    if (n <= 0) {
      return 0;
    }
    return this.cardIdx < 0 ? 0 : (this.cardIdx > n - 1 ? n - 1 : this.cardIdx);
  }

  private deckFront(): Bean | undefined {
    return this.beans[this.deckI()];
  }

  private deckActionsOpen(): boolean {
    const b: Bean | undefined = this.deckFront();
    return b !== undefined && this.beanActionsId === b.id;
  }

  private deckCards(): Bean[] {
    const l: Bean[] = this.beans;
    const n: number = l.length;
    if (n === 0) {
      return [];
    }
    const out: Bean[] = [];
    const add = (b: Bean): void => {
      if (!out.some((x: Bean): boolean => x.id === b.id)) {
        out.push(b);
      }
    };
    const i: number = this.deckI();
    add(l[i]);
    if (n > 1) {
      add(l[(i + 1) % n]);
    }
    if (n > 2) {
      add(l[(i + 2) % n]);
    }
    if (n > 1) {
      add(l[(i - 1 + n) % n]);
    }
    return out;
  }

  private deckRole(b: Bean): string {
    const l: Bean[] = this.beans;
    const n: number = l.length;
    if (n === 0) {
      return 'hidden';
    }
    const idx: number = l.findIndex((x: Bean): boolean => x.id === b.id);
    if (idx < 0) {
      return 'hidden';
    }
    const i: number = this.deckI();
    if (idx === i) {
      return 'front';
    }
    const prev: number = (i - 1 + n) % n;
    if (this.deckBackP() > 0 && idx === prev) {
      return 'prev';
    }
    if (idx === (i + 1) % n) {
      return 'next1';
    }
    if (idx === (i + 2) % n) {
      return 'next2';
    }
    return 'hidden';
  }

  private deckFwdP(): number {
    const d: number = this.cardDeck === 'fan' ? this.deckDX : this.deckDY;
    if (d >= 0) {
      return 0;
    }
    const p: number = -d / 230;
    return p > 1 ? 1 : p;
  }

  private deckBackP(): number {
    const d: number = this.cardDeck === 'fan' ? this.deckDX : this.deckDY;
    if (d <= 0) {
      return 0;
    }
    const p: number = d / 230;
    return p > 1 ? 1 : p;
  }

  private deckP(): number {
    const d: number = Math.abs(this.cardDeck === 'fan' ? this.deckDX : this.deckDY);
    const p: number = d / 230;
    return p > 1 ? 1 : p;
  }

  private deckRot(): number {
    if (this.cardDeck === 'fan') {
      const r: number = this.deckDX / 26;
      return r > 14 ? 14 : (r < -14 ? -14 : r);
    }
    const r2: number = this.deckDY / 60;
    return r2 > 8 ? 8 : (r2 < -8 ? -8 : r2);
  }

  private deckRoleX(role: string): number {
    const fan: boolean = this.cardDeck === 'fan';
    if (role === 'front') { return this.deckDX; }
    if (role === 'next1') { return fan ? 22 * (1 - this.deckFwdP()) : 0; }
    if (role === 'next2') { return fan ? 22 * (2 - this.deckFwdP()) : 0; }
    if (role === 'prev') { return fan ? -22 * (1 - this.deckBackP()) : 0; }
    return 0;
  }

  private deckRoleY(role: string): number {
    const fan: boolean = this.cardDeck === 'fan';
    if (role === 'front') { return this.deckDY; }
    if (role === 'next1') { return fan ? 12 * (1 - this.deckFwdP()) : -22 * (1 - this.deckFwdP()); }
    if (role === 'next2') { return fan ? 20 - 12 * this.deckFwdP() : -22 * (2 - this.deckFwdP()); }
    if (role === 'prev') { return fan ? 12 * (1 - this.deckBackP()) : -22 * (1 - this.deckBackP()); }
    return 0;
  }

  private deckRoleAngle(role: string): number {
    const fan: boolean = this.cardDeck === 'fan';
    if (role === 'front') { return this.deckRot(); }
    if (role === 'next1') { return fan ? 2.6 * (1 - this.deckFwdP()) : 0; }
    if (role === 'next2') { return fan ? 2.6 * (2 - this.deckFwdP()) : 0; }
    if (role === 'prev') { return fan ? -2.6 * (1 - this.deckBackP()) : 0; }
    return 0;
  }

  private deckRoleScale(role: string): number {
    if (role === 'front') { return 1 + 0.02 * this.deckP(); }
    if (role === 'next1') { return 1 - 0.04 * (1 - this.deckFwdP()); }
    if (role === 'next2') { return 1 - 0.04 * (2 - this.deckFwdP()); }
    if (role === 'prev') { return 0.96 + 0.04 * this.deckBackP(); }
    return 1;
  }

  private deckRoleOpacity(role: string): number {
    if (role === 'front') { return this.deckFade; }
    if (role === 'next1') { return 0.84 + 0.16 * this.deckFwdP(); }
    if (role === 'next2') { return 0.68 + 0.16 * this.deckFwdP(); }
    if (role === 'prev') { return 0.8 + 0.2 * this.deckBackP(); }
    return 0;
  }

  private deckRoleZ(role: string): number {
    if (role === 'front') { return 5; }
    if (role === 'prev') { return 4; }
    if (role === 'next1') { return 2; }
    if (role === 'next2') { return 1; }
    return 0;
  }

  private deckSpringBack(): void {
    this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.72) }, () => {
      this.deckDX = 0;
      this.deckDY = 0;
    });
  }

  private deckTouchHandler(e: TouchEvent): void {
    let tx: number = 0;
    let ty: number = 0;
    if (e.touches.length > 0) {
      tx = e.touches[0].x;
      ty = e.touches[0].y;
    } else if (e.changedTouches.length > 0) {
      tx = e.changedTouches[0].x;
      ty = e.changedTouches[0].y;
    }
    if (e.type === TouchType.Down) {
      this.deckHeld = false;
      this.deckSX = tx;
      this.deckSY = ty;
      if (this.cardDeck === 'stack') {
        this.deckScrollLock = true;
      }
      return;
    }
    if (e.type === TouchType.Move) {
      if (e.touches.length === 0) {
        return;
      }
      const dx: number = tx - this.deckSX;
      const dy: number = ty - this.deckSY;
      if (!this.deckHeld) {
        const key: number = this.cardDeck === 'fan' ? Math.abs(dx) : Math.abs(dy);
        if (key < 8) {
          return;
        }
        this.deckHeld = true;
      }
      if (this.cardDeck === 'fan') {
        this.deckDX = dx;
      } else {
        this.deckDY = dy;
      }
      return;
    }
    if (this.deckHeld) {
      this.deckHeld = false;
      this.deckScrollLock = false;
      this.deckDragEnd();
    } else {
      this.deckScrollLock = false;
      const front: Bean | undefined = this.deckFront();
      if (front !== undefined) {
        this.toggleBeanActions(front.id);
      }
    }
  }

  private deckDragEnd(): void {
    const fan: boolean = this.cardDeck === 'fan';
    const d: number = fan ? this.deckDX : this.deckDY;
    const n: number = this.beans.length;
    if (n <= 1 || Math.abs(d) < 64) {
      this.deckSpringBack();
      return;
    }
    const dir: number = d < 0 ? 1 : -1;
    const next: number = (this.deckI() + dir + n) % n;
    const out: number = d < 0 ? -640 : 640;
    this.getUIContext().animateTo({
      duration: 200,
      curve: Curve.FastOutLinearIn,
      onFinish: () => {
        this.cardIdx = next;
        this.beanActionsId = '';
        this.deckDX = 0;
        this.deckDY = 0;
        this.deckFade = 1;
      }
    }, () => {
      if (fan) {
        this.deckDX = out;
      } else {
        this.deckDY = out;
      }
      this.deckFade = 0;
    });
  }

  @Builder
  labelPrintSheetBuilder() {
    LabelPrintSheet({
      themeName: this.themeName,
      bean: this.printBean,
      profileAliases: this.profileAliases,
      restRules: this.restRules,
      onClose: () => { this.printOpen = false; },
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
  beanActionsRow(b: Bean) {
    Row({ space: 5 }) {
      Text('打印标签')
        .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.t().brand)
        .backgroundColor(this.t().soft).borderRadius(22)
        .height(44).layoutWeight(1).textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => {
          this.beanActionsId = '';
          this.printBean = b;
          this.printOpen = true;
        })
      Text('复购新批')
        .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
        .backgroundColor(this.t().soft).borderRadius(22)
        .height(44).layoutWeight(1).textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => {
          this.beanActionsId = '';
          this.onRepurchaseBean(b);
        })
      Text('编辑档案')
        .fontSize(12).fontColor(this.t().ink)
        .backgroundColor(this.t().soft).borderRadius(22)
        .height(44).layoutWeight(1).textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => {
          this.beanActionsId = '';
          this.onEditBean(b);
        })
      Text('实际剩余')
        .fontSize(12).fontColor(this.t().ink)
        .backgroundColor(this.t().soft).borderRadius(22)
        .height(44).layoutWeight(1).textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => {
          this.beanActionsId = '';
          this.onCalibrateBean(b);
        })
      Text('删除')
        .fontSize(12).fontColor(this.t().danger)
        .backgroundColor(this.t().soft).borderRadius(22)
        .height(44).layoutWeight(0.75).textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => {
          this.beanActionsId = '';
          this.onDeleteBean(b);
        })
    }
    .width('100%')
  }

  @Builder
  deckBar() {
    Column() {
      Row() {
        Row({ space: 2 }) {
          Text('扇形')
            .fontSize(12)
            .fontColor(this.cardDeck === 'fan' ? this.t().onBrand : this.t().muted)
            .backgroundColor(this.cardDeck === 'fan' ? this.t().brand : '#00000000')
            .borderRadius(16).height(32).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
            .onClick(() => {
              if (this.cardDeck !== 'fan') {
                this.cardDeck = 'fan';
                this.deckDX = 0;
                this.deckDY = 0;
              }
            })
          Text('卡堆')
            .fontSize(12)
            .fontColor(this.cardDeck === 'stack' ? this.t().onBrand : this.t().muted)
            .backgroundColor(this.cardDeck === 'stack' ? this.t().brand : '#00000000')
            .borderRadius(16).height(32).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
            .onClick(() => {
              if (this.cardDeck !== 'stack') {
                this.cardDeck = 'stack';
                this.deckDX = 0;
                this.deckDY = 0;
              }
            })
        }
        .padding(2)
        .height(36)
        .backgroundColor(this.t().card)
        .borderRadius(18)
        .border({ width: 1, color: this.t().line })

        Blank()

        Row({ space: 6 }) {
          Text(`${this.beans.length > 0 ? this.deckI() + 1 : 0}/${this.beans.length}`)
            .fontSize(11.5).fontColor(this.t().muted)
          Text(this.deckActionsOpen() ? '收起' : '管理')
            .fontSize(12).fontColor(this.deckActionsOpen() ? this.t().onBrand : this.t().brand)
            .backgroundColor(this.deckActionsOpen() ? this.t().brand : this.t().soft)
            .borderRadius(18).height(36).padding({ left: 14, right: 14 }).textAlign(TextAlign.Center)
            .onClick(() => {
              const front: Bean | undefined = this.deckFront();
              if (front !== undefined) {
                this.toggleBeanActions(front.id);
              }
            })
        }
      }
      .width('100%')

      if (this.deckActionsOpen() && this.deckFront() !== undefined) {
        Column() {
          this.beanActionsRow(this.deckFront() as Bean)
        }
        .width('100%').margin({ top: 8 })
      }
    }
    .width('100%').margin({ bottom: 10 })
  }

  @Builder
  deckEdge(b: Bean) {
    Column()
      .width('100%')
      .height('100%')
      .borderRadius(22)
      .backgroundColor(beanToneOf(b))
      .border({ width: b.cardStyle === '描边' ? 2 : 0, color: '#662E2519' })
  }

  @Builder
  deckFace(b: Bean) {
    Stack({ alignContent: Alignment.TopStart }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Row().width(224).height(224).borderRadius(112).backgroundColor('#16FFFFFF')
          .margin({ right: -78, bottom: -88 })
        Row().width(156).height(156).borderRadius(78)
          .border({ width: 16, color: '#20FFFFFF' })
          .margin({ right: 18, bottom: 22 })
      }
      .width('100%').height('100%')
      .hitTestBehavior(HitTestMode.None)

      Column() {
        Row() {
          Column() {
            Text(b.name).fontSize(20.5).fontWeight(FontWeight.Bold).fontColor(beanInkOf(b))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (b.brand !== undefined && b.brand !== '') {
              Text(b.brand).fontSize(12).fontColor(beanSubInkOf(b)).margin({ top: 2 })
            }
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)

          Text(beanBadgeTextOf(b, this.restRules))
            .fontSize(11).fontColor(beanInkOf(b))
            .backgroundColor('#3DFFFFFF')
            .borderRadius(11)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .margin({ left: 8 })
        }
        .width('100%')

        if (b.flavor !== undefined && b.flavor.length > 0) {
          Text(b.flavor.join(' · '))
            .fontSize(13).fontColor(beanInkOf(b))
            .margin({ top: 8 })
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        if (beanCardMetaOf(b) !== '') {
          Text(beanCardMetaOf(b))
            .fontSize(12).fontColor(beanSubInkOf(b))
            .margin({ top: 6 })
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Row({ space: 6 }) {
          if ((b.rating || 0) > 0) {
            Text(starStr(b.rating || 0)).fontSize(13).fontColor(beanSubInkOf(b))
          }
          if (b.favorite === true) {
            Text('★ 收藏').fontSize(10.5).fontColor(beanSubInkOf(b))
          }
          Text(b.roast)
            .fontSize(11).fontColor(beanInkOf(b))
            .backgroundColor('#3DFFFFFF')
            .borderRadius(10).padding({ left: 8, right: 8, top: 3, bottom: 3 })
          if (b.soe === true) {
            Text('SOE')
              .fontSize(11).fontColor(beanInkOf(b))
              .border({ width: 1, color: '#593B2E1E', radius: 10 })
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          }
          if (batchCountOf(b) > 1) {
            Text(`第 ${batchCountOf(b)} 批`)
              .fontSize(10.5).fontWeight(FontWeight.Medium).fontColor(beanInkOf(b))
              .backgroundColor('#3DFFFFFF')
              .borderRadius(10).padding({ left: 7, right: 7, top: 3, bottom: 3 })
          }
          Blank()
          Text(`第 ${daysSince(b.roastDate)} 天 · ${beanStatusTextOfBean(b, this.restRules)}`)
            .fontSize(11).fontColor(beanSubInkOf(b))
        }
        .width('100%').margin({ top: 8 })

        if (b.recipe !== undefined && b.recipe !== '') {
          Column({ space: 4 }) {
            Text('包装建议').fontSize(10).fontColor(beanSubInkOf(b))
            Text(b.recipe).fontSize(11.5).fontColor(beanInkOf(b)).lineHeight(16)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          .margin({ top: 7 })
          .backgroundColor('#25FFFFFF')
          .borderRadius(10)
          .alignItems(HorizontalAlign.Start)
        }

        if (beanDeckStockOf(b, this.getUsage(b)) !== '') {
          Text(beanDeckStockOf(b, this.getUsage(b))).fontSize(11).fontColor(beanSubInkOf(b))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 7 })
        }
      }
      .width('100%').height('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 150 })
      .alignItems(HorizontalAlign.Start)

      Stack({ alignContent: Alignment.BottomEnd }) {
        if (b.img !== '') {
          Row() {
            Image(b.img)
              .width('100%').height('100%')
              .objectFit(ImageFit.Contain)
              .syncLoad(true)
              .draggable(false)
          }
          .width(112).height(132)
          .backgroundColor('#18FFFFFF')
          .borderRadius(14)
          .clip(true)
          .shadow({ radius: 8, color: '#22000000', offsetY: 4 })
          .draggable(false)
          .hitTestBehavior(HitTestMode.None)
        } else {
          Column({ space: 8 }) {
            Stack() {
              Row().width(46).height(46).borderRadius(23).backgroundColor('#24FFFFFF')
                .border({ width: 1, color: '#403B2E1E' })
              Text('豆').fontSize(18).fontWeight(FontWeight.Bold).fontColor(beanSubInkOf(b))
            }
            .width(46).height(46)
            Text('未添加包装图').fontSize(10.5).fontColor(beanSubInkOf(b))
          }
          .width(112).height(132)
          .backgroundColor('#12FFFFFF')
          .borderRadius(14)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%').height('100%')
      .padding({ right: 16, bottom: 16 })
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%').height('100%')
    .borderRadius(22)
    .backgroundColor(beanToneOf(b))
    .border({ width: b.cardStyle === '描边' ? 2 : 0, color: '#662E2519' })
    .clip(true)
    .draggable(false)
  }

  @Builder
  deckCard(b: Bean) {
    Column() {
      if (this.cardDeck === 'stack' && this.deckRole(b) === 'next2') {
        this.deckEdge(b)
      } else {
        this.deckFace(b)
      }
    }
    .width('100%')
    .height('100%')
    .translate({ x: this.deckRoleX(this.deckRole(b)), y: this.deckRoleY(this.deckRole(b)) })
    .rotate({ angle: this.deckRoleAngle(this.deckRole(b)) })
    .scale({
      x: this.deckRoleScale(this.deckRole(b)),
      y: this.deckRoleScale(this.deckRole(b))
    })
    .shadow({
      radius: this.deckRole(b) === 'front' ? 6 + 16 * this.deckP() : 0,
      color: this.deckRole(b) === 'front' ? '#26000000' : '#00000000',
      offsetX: 0,
      offsetY: this.deckRole(b) === 'front' ? 4 + 8 * this.deckP() : 0
    })
    .opacity(this.deckRoleOpacity(this.deckRole(b)))
    .zIndex(this.deckRoleZ(this.deckRole(b)))
    .hitTestBehavior(this.deckRole(b) === 'front' ? HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  beanRow(b: Bean) {
    Column() {
      Row({ space: 12 }) {
        Stack() {
          if (b.img !== '') {
            Image(b.img).width(66).height(88).objectFit(ImageFit.Cover).syncLoad(true)
          } else {
            Column() {
              Text(b.name.substring(0, 1)).fontSize(20).fontWeight(FontWeight.Bold).fontColor(beanInkOf(b))
            }
            .width(66).height(88).justifyContent(FlexAlign.Center)
            .backgroundColor(beanToneOf(b))
          }
        }
        .width(66).height(88).borderRadius(12).clip(true)
        .shadow({ radius: 8, color: '#1A000000', offsetY: 3 })

        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(b.brand !== undefined && b.brand !== '' ? b.brand : '未填烘焙商')
              .fontSize(10.5).fontColor(this.t().faint)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (b.favorite === true) {
              Text('★').fontSize(12).fontColor(this.t().coffee)
            }
          }
          .width('100%')

          Text(b.name).fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })

          Row({ space: 5 }) {
            Text(beanBadgeTextOf(b, this.restRules))
              .fontSize(10).fontColor(this.t().muted)
              .border({ width: 1, color: this.t().line, radius: 6 })
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .maxLines(1)
            Text(b.roast)
              .fontSize(10).fontColor(this.t().coffee)
              .border({ width: 1, color: this.t().line, radius: 6 })
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            if (b.soe === true) {
              Text('SOE')
                .fontSize(10).fontColor(this.t().muted)
                .border({ width: 1, color: this.t().line, radius: 6 })
                .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            }
            if (batchCountOf(b) > 1) {
              Text(`第 ${batchCountOf(b)} 批`)
                .fontSize(10).fontColor(this.t().brand)
                .border({ width: 1, color: this.t().brand, radius: 6 })
                .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            }
            Blank()
            Text(`第 ${daysSince(b.roastDate)} 天`).fontSize(10).fontColor(this.t().faint).maxLines(1)
          }
          .width('100%')

          if (b.flavor !== undefined && b.flavor.length > 0) {
            Text(b.flavor.join(' · '))
              .fontSize(11.5).fontColor(this.t().muted)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }

          if (beanOriginLineOf(b) !== '') {
            Text(beanOriginLineOf(b))
              .fontSize(10.5).fontColor(this.t().faint)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }

          Row({ space: 8 }) {
            if (num(b.packG) > 0) {
              Row() {
                Row().width(`${beanLeftPctOf(this.getUsage(b))}%`).height(4)
                  .backgroundColor(this.t().brand).borderRadius(2)
              }
              .height(4).layoutWeight(1)
              .backgroundColor(this.t().chip).borderRadius(2)
            } else {
              Blank()
            }
            Text(beanStockShortOf(this.getUsage(b))).fontSize(10).fontColor(this.t().muted).maxLines(1)
          }
          .width('100%').margin({ top: 3 })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%').padding({ left: 12, right: 12, top: 12, bottom: 12 })
      .onClick(() => this.toggleBeanActions(b.id))

      if (this.beanActionsId === b.id) {
        Row().width('100%').height(1).backgroundColor(this.t().line)
        Column() {
          this.beanActionsRow(b)
        }
        .width('100%').padding({ left: 12, right: 12, top: 9, bottom: 9 })
      }
    }
    .width('100%')
    .backgroundColor(this.t().card)
    .borderRadius(18)
    .border({ width: 1, color: this.t().line })
    .margin({ bottom: 10 })
    .clip(true)
  }

  build() {
    Column() {
      if (this.beanView === 'card') {
        this.deckBar()
        if (this.beans.length === 0) {
          Text('没有匹配的豆仓条目').tinyText(this.t().muted)
            .width('100%').textAlign(TextAlign.Center).margin({ top: 24, bottom: 12 })
        } else {
          Stack() {
            ForEach(this.deckCards(), (b: Bean) => {
              this.deckCard(b)
            }, (b: Bean) => `card-${b.id}-${b.updatedAt}`)
          }
          .width('100%')
          .height(370)
          .margin({ top: this.cardDeck === 'stack' ? 24 : 6 })
          .draggable(false)
          .onTouch((e: TouchEvent) => {
            this.deckTouchHandler(e);
          })
        }
      } else {
        ForEach(this.beans, (b: Bean) => {
          this.beanRow(b)
        }, (b: Bean) => `${b.id}-${b.updatedAt}`)
        if (this.beans.length === 0) {
          Text('没有匹配的豆仓条目').tinyText(this.t().muted)
            .width('100%').textAlign(TextAlign.Center).margin({ bottom: 12 })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .bindSheet($$this.printOpen, this.labelPrintSheetBuilder(), {
      height: SheetSize.LARGE,
      detents: [SheetSize.LARGE, SheetSize.MEDIUM],
      dragBar: true,
      showClose: false,
      backgroundColor: this.t().bg
    })
  }
}

/**
 * 选豆器半模态组件：支持常用/正在喝/收藏/全部筛选、关键词搜索与最近使用快捷选择。
 */
import { Bean, Shot, Theme, themeOf } from '../model/Model';
import { fmtN, iso, Usage } from '../model/Logic';

const PICKER_FILTERS: string[] = ['常用', '正在喝', '收藏', '全部'];

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .type(ButtonType.Normal)
  .height(36)
  .fontSize(13)
  .fontColor(ink)
  .backgroundColor(bg)
  .border({ width: 1, color: line, radius: 10 })
  .borderRadius(10)
}

@Component
export struct BeanPickerSheet {
  @Prop beans: Bean[] = [];
  @Prop recentIds: string[] = [];
  @Prop currentBeanId: string = '';
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;

  getUsage: (b: Bean) => Usage = (): Usage => {
    return { pg: 0, pp: 0, used: 0, left: 0, calib: false, calibAt: '', after: 0 };
  };
  getLatestShot: (beanId: string) => Shot | undefined = (): Shot | undefined => undefined;
  onSelectBean: (b: Bean) => void = () => {};
  onNewBean: () => void = () => {};
  onClose: () => void = () => {};

  @State pickerSearch: string = '';
  @State pickerFilter: string = '常用';
  private scroller: Scroller = new Scroller();

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private recentBeans(): Bean[] {
    const out: Bean[] = [];
    for (let i = 0; i < this.recentIds.length && out.length < 3; i++) {
      const b: Bean | undefined = this.beans.find((x: Bean): boolean => x.id === this.recentIds[i]);
      if (b !== undefined) {
        out.push(b);
      }
    }
    return out;
  }

  private filteredBeans(): Bean[] {
    const kw: string = this.pickerSearch.trim().toLowerCase();
    const list: Bean[] = this.beans.filter((b: Bean): boolean => {
      if (kw !== '') {
        const hay: string = `${b.name} ${b.brand || ''} ${b.country || ''} ${b.process || ''} ${b.region || ''} ${b.variety || ''} ${(b.flavor || []).join(' ')} ${b.recipe || ''}`.toLowerCase();
        return hay.includes(kw);
      }
      if (this.pickerFilter === '常用') {
        return b.lifeStatus === '正在喝' || this.recentIds.indexOf(b.id) >= 0 || b.id === this.currentBeanId;
      }
      if (this.pickerFilter === '正在喝') {
        return b.lifeStatus === '正在喝';
      }
      if (this.pickerFilter === '收藏') {
        return b.favorite === true;
      }
      return true;
    });
    return list.sort((a: Bean, b: Bean): number => {
      if ((a.favorite === true) !== (b.favorite === true)) {
        return a.favorite === true ? -1 : 1;
      }
      const ar: number = this.recentIds.indexOf(a.id);
      const br: number = this.recentIds.indexOf(b.id);
      if (ar >= 0 || br >= 0) {
        if (ar < 0) { return 1; }
        if (br < 0) { return -1; }
        return ar - br;
      }
      if ((a.lifeStatus === '正在喝') !== (b.lifeStatus === '正在喝')) {
        return a.lifeStatus === '正在喝' ? -1 : 1;
      }
      if (a.updatedAt !== b.updatedAt) {
        return b.updatedAt - a.updatedAt;
      }
      return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
    });
  }

  private beanMeta(b: Bean): string {
    const parts: string[] = [];
    if (b.brand) {
      parts.push(b.brand);
    }
    if (b.roastDate) {
      parts.push(`烘焙 ${b.roastDate}`);
    }
    if (parts.length === 0 && b.roast) {
      parts.push(b.roast);
    }
    return parts.join(' · ');
  }

  private beanUsageLine(b: Bean): string {
    const parts: string[] = [];
    const u: Usage = this.getUsage(b);
    if (u.pg > 0 || u.calib) {
      parts.push(`剩 ${fmtN(u.left)}g`);
    }
    const latest: Shot | undefined = this.getLatestShot(b.id);
    if (latest !== undefined) {
      parts.push(`上次 ${iso(new Date(latest.createdAt))}`);
    } else {
      parts.push('还没记录');
    }
    return parts.join(' · ');
  }

  @Builder
  sidebar() {
    Column() {
      TextInput({ text: this.pickerSearch, placeholder: '搜豆名 / 品牌 / 产区 / 风味' })
        .height(44).fontSize(13).fontColor(this.t().ink).placeholderColor(this.t().faint)
        .backgroundColor(this.t().card)
        .borderRadius(10)
        .border({ width: 1, color: this.t().line, radius: 10 })
        .padding({ left: 12, right: 12 })
        .onChange((v: string) => {
          this.pickerSearch = v;
          this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
        })

      Scroll() {
        Row({ space: 6 }) {
          ForEach(PICKER_FILTERS, (f: string) => {
            Text(f)
              .fontSize(12)
              .fontColor(this.pickerFilter === f ? this.t().onBrand : this.t().muted)
              .backgroundColor(this.pickerFilter === f ? this.t().brand : this.t().card)
              .border({ width: 1, color: this.pickerFilter === f ? this.t().brand : this.t().line })
              .borderRadius(18).height(36).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
              .onClick(() => {
                this.pickerFilter = f;
                this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
              })
          }, (f: string) => f)
        }
        .height(38)
      }
      .width('100%').margin({ top: 8 }).scrollBar(BarState.Off)

      if (this.pickerSearch.trim() === '' && this.recentBeans().length > 0) {
        Text('最近使用').tinyText(this.t().muted).margin({ top: 10, bottom: 5 })
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.recentBeans(), (b: Bean) => {
              Text(b.name)
                .fontSize(12).fontColor(this.t().brand)
                .backgroundColor(this.t().soft).borderRadius(16)
                .border({ width: 1, color: this.t().line })
                .height(34).padding({ left: 10, right: 10 }).textAlign(TextAlign.Center)
                .constraintSize({ maxWidth: 148 })
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick(() => this.onSelectBean(b))
            }, (b: Bean) => b.id)
          }
          .height(36)
        }
        .width('100%').scrollBar(BarState.Off)
      }

      Button('＋ 新建咖啡豆')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .width('100%').height(44).fontSize(13.5).borderRadius(12)
        .margin({ top: 12 })
        .onClick(() => this.onNewBean())
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  beanRow(b: Bean) {
    Row({ space: 12 }) {
      if (b.img !== '') {
        Image(b.img).width(48).height(48).borderRadius(8).objectFit(ImageFit.Cover)
      } else {
        Stack() {
          Row().width(48).height(48).backgroundColor(this.t().soft).borderRadius(8)
          Text('豆').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
        }
        .width(48).height(48)
      }
      Column() {
        Row({ space: 6 }) {
          Text(b.name).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (b.favorite === true) {
            Text('★').fontSize(12).fontColor(this.t().coffee)
          }
          if (b.id === this.currentBeanId) {
            Text('当前').fontSize(10.5).fontColor(this.t().brand)
              .backgroundColor(this.t().soft).borderRadius(8).padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        }
        .width('100%')
        if (this.beanMeta(b) !== '') {
          Text(this.beanMeta(b)).tinyText(this.t().muted)
            .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 3 })
        }
        Text(this.beanUsageLine(b)).tinyText(this.t().faint)
          .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 2 })
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start)
    }
    .width('100%').padding(12).margin({ bottom: 8 })
    .backgroundColor(b.id === this.currentBeanId ? this.t().soft : this.t().card)
    .borderRadius(12)
    .border({ width: 1, color: b.id === this.currentBeanId ? this.t().brand : this.t().line })
    .onClick(() => this.onSelectBean(b))
  }

  @Builder
  beanList() {
    Scroll(this.scroller) {
      Column() {
        Row() {
          Text(this.pickerSearch.trim() !== '' ? '搜索结果' : (this.pickerFilter === '常用' ? '常用豆子' : this.pickerFilter))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().muted)
          Blank()
          Text(`${this.filteredBeans().length} 支`).tinyText(this.t().faint)
        }
        .width('100%').margin({ bottom: 8 })

        ForEach(this.filteredBeans(), (b: Bean) => {
          this.beanRow(b)
        }, (b: Bean) => `${b.id}-${b.updatedAt}`)

        if (this.filteredBeans().length === 0) {
          Column() {
            Text(this.pickerSearch.trim() !== '' ? '没有找到匹配的豆子' : '这个分类里还没有豆子')
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
              .margin({ top: 20 })
            Text(this.pickerSearch.trim() !== '' ? '换个关键词，或切到「全部」再找' : '可以在豆仓里调整状态或收藏')
              .tinyText(this.t().muted).margin({ top: 5 })
          }
          .width('100%').alignItems(HorizontalAlign.Center)
        }
        Blank().height(12)
      }
      .width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%').layoutWeight(1).scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('关闭').fontSize(14).fontColor(this.t().muted)
          .width(56).height(44).textAlign(TextAlign.Center)
          .onClick(() => this.onClose())
        Column() {
          Text('选择咖啡豆').fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('常用豆优先，也可以搜索全部档案').tinyText(this.t().faint).margin({ top: 2 })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
        Blank().width(56)
      }
      .width('100%').padding({ left: this.isWide ? 20 : 8, right: this.isWide ? 20 : 8, top: 8, bottom: 8 })
      Divider().color(this.t().line)

      if (this.isWide) {
        Row() {
          Column() {
            this.sidebar()
          }
          .width(292).height('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .backgroundColor(this.t().screen)
          .border({ width: { right: 1 }, color: this.t().line })
          this.beanList()
        }
        .width('100%').layoutWeight(1).alignItems(VerticalAlign.Top)
      } else {
        Column() {
          this.sidebar()
        }
        .width('100%').padding({ left: 16, right: 16, top: 12 })
        this.beanList()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().card)
  }
}

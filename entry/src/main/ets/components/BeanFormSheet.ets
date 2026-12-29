/**
 * 新建 / 编辑咖啡豆半模态表单组件。
 * 基于单一 BeanDraft 模型同时支持新建与编辑，内置本机包装 OCR 扫描与实时豆卡预览。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { parseBeanText } from '../data/BeanScan';
import { pickAndScanBeanPhotos, pickBeanImage, ScanOutcome } from '../data/ImageUtil';
import {
  applyScanToDraft, beanBadgeTextOf, BeanDraft, beanInkOf, beanStatusTextOfBean, beanSubInkOf,
  beanToneOf, cloneBeanDraft, draftGetField, draftOptions, draftSetField, newBeanDraft,
  previewBeanFromDraft, ScanApplyOutcome
} from '../model/BeanDraft';
import {
  Bean, BeanBatch, BEAN_COLOR_NAMES, BEAN_COLORS, CARD_STYLES, COMMON_TASTE, DEFAULT_BASE, RestRuleItem,
  STORAGE_MODES, Theme, themeOf
} from '../model/Model';
import {
  copySnapshot, daysSince, dispProfileName, effectiveRestWindow, iso, normalizeBatches, PROFILE_ZH_MAP,
  starStr, todayIso
} from '../model/Logic';

const TAG: string = 'CuizhiBeanForm';
const FIVE: number[] = [1, 2, 3, 4, 5];

@Extend(Column)
function formBlock(bg: string, line: string) {
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .backgroundColor(bg)
  .borderRadius(14)
  .border({ width: 1, color: line })
  .margin({ bottom: 12 })
  .clip(true)
}

@Extend(Text)
function tinyText(muted: string) {
  .fontSize(11.5)
  .fontColor(muted)
  .lineHeight(16)
}

@Extend(Button)
function softBtn(bg: string, ink: string, line: string) {
  .type(ButtonType.Normal)
  .height(44)
  .fontSize(13.5)
  .fontColor(ink)
  .backgroundColor(bg)
  .borderRadius(22)
  .border({ width: 1, color: line })
}

@Component
export struct BeanFormSheet {
  @Prop @Watch('onInitChanged') initRev: number = 0;
  @Prop initialDraft: BeanDraft = newBeanDraft(false);
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop allBeans: Bean[] = [];
  @Prop restRules: Record<string, RestRuleItem> = {};
  @Prop modes: string[] = [];
  @Prop recentBeanColors: string[] = [];
  @Prop knownProfiles: string[] = [];
  @Prop profileAliases: Record<string, string> = {};

  getCurrentBean: () => Bean | null = (): Bean | null => null;
  storeMedia: (dataUri: string) => string = (u: string): string => u;
  onSaveDraft: (draft: BeanDraft) => void = () => {};
  onRepurchaseBean: (b: Bean) => void = () => {};
  onRefreshBaseline: (beanId: string, onUpdated: (b: Bean) => void) => void = () => {};
  onClose: () => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State draft: BeanDraft = newBeanDraft(false);
  @State formPreview: Bean = {
    id: 'preview-new', name: '咖啡豆名称', roast: '中烘', roastDate: '',
    baseline: copySnapshot(DEFAULT_BASE), note: '', packG: '', packPrice: '',
    packLeft: '', packLeftAt: '', img: '', updatedAt: 0
  };
  @State sectionKey: string = '';
  @State scanBusy: boolean = false;
  @State scanSummary: string = '';
  @State scanRaw: string = '';
  @State scanOpen: boolean = false;

  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.resetFromInitial();
  }

  private onInitChanged(): void {
    this.resetFromInitial();
  }

  private resetFromInitial(): void {
    this.draft = cloneBeanDraft(this.initialDraft);
    this.sectionKey = '';
    this.scanBusy = false;
    this.scanSummary = '';
    this.scanRaw = '';
    this.scanOpen = false;
    this.refreshPreview();
  }

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isEdit(): boolean {
    return this.draft.editId !== '';
  }

  private existingBean(): Bean | undefined {
    return this.isEdit() ? this.allBeans.find((b: Bean): boolean => b.id === this.draft.editId) : undefined;
  }

  private existingBatches(): BeanBatch[] {
    const b: Bean | undefined = this.existingBean();
    if (b === undefined) {
      return [];
    }
    const list: BeanBatch[] | undefined = normalizeBatches(b.batches);
    if (list !== undefined && list.length > 0) {
      return list.slice().reverse();
    }
    return [{
      id: 'cur',
      roastDate: b.roastDate || '',
      packG: b.packG || '',
      packPrice: b.packPrice || '',
      packLeft: b.packLeft || '',
      packLeftAt: b.packLeftAt || '',
      openedAt: b.roastDate || ''
    }];
  }

  private refreshPreview(): void {
    const existing: Bean | undefined = this.isEdit()
      ? this.allBeans.find((b: Bean): boolean => b.id === this.draft.editId)
      : undefined;
    this.formPreview = previewBeanFromDraft(this.draft, existing, this.getCurrentBean());
  }

  private updateField(key: string, v: string): void {
    this.draft = draftSetField(this.draft, key, v);
    this.refreshPreview();
  }

  private canSave(): boolean {
    return this.draft.name.trim().length > 0;
  }

  private toggleSection(key: string): void {
    this.sectionKey = this.sectionKey === key ? '' : key;
  }

  private profileOptions(): string[] {
    const seen: Set<string> = new Set<string>();
    const list: string[] = [];
    const push = (raw: string): void => {
      const s: string = raw.trim();
      if (s !== '' && !seen.has(s)) {
        seen.add(s);
        list.push(s);
      }
    };
    this.knownProfiles.forEach((p: string) => push(p));
    if (this.draft.defaultProfile !== '') {
      push(this.draft.defaultProfile);
    }
    Object.keys(PROFILE_ZH_MAP).forEach((k: string) => push(k));
    return list;
  }

  private brandSuggestions(): string[] {
    const names: string[] = [];
    const counts: number[] = [];
    for (let i = this.allBeans.length - 1; i >= 0; i--) {
      const b: string = (this.allBeans[i].brand || '').trim();
      if (b === '') {
        continue;
      }
      const hit: number = names.indexOf(b);
      if (hit >= 0) {
        counts[hit] = counts[hit] + 1;
      } else {
        names.push(b);
        counts.push(1);
      }
    }
    for (let i = 1; i < names.length; i++) {
      let j: number = i;
      while (j > 0 && counts[j] > counts[j - 1]) {
        const tn: string = names[j];
        names[j] = names[j - 1];
        names[j - 1] = tn;
        const tc: number = counts[j];
        counts[j] = counts[j - 1];
        counts[j - 1] = tc;
        j = j - 1;
      }
    }
    const cur: string = this.draft.brand.trim().toLowerCase();
    const out: string[] = [];
    for (let i = 0; i < names.length && out.length < 10; i++) {
      const low: string = names[i].toLowerCase();
      if (cur !== '' && (low === cur || low.indexOf(cur) < 0)) {
        continue;
      }
      out.push(names[i]);
    }
    return out;
  }

  private async handlePickImage(): Promise<void> {
    const uri: string = await pickBeanImage();
    if (uri !== '') {
      const next: BeanDraft = cloneBeanDraft(this.draft);
      next.img = this.storeMedia(uri);
      this.draft = next;
      this.refreshPreview();
      this.onToast('已选包装图片，随档案一起保存');
    }
  }

  private async handleScanPhoto(): Promise<void> {
    if (this.scanBusy) {
      return;
    }
    this.scanBusy = true;
    this.scanSummary = '识别中…';
    this.scanOpen = false;
    const outs: ScanOutcome[] = await pickAndScanBeanPhotos(3);
    this.scanBusy = false;
    if (outs.length === 0) {
      this.scanSummary = '';
      return;
    }
    let nextDraft: BeanDraft = cloneBeanDraft(this.draft);
    if (outs[0].img !== '') {
      nextDraft.img = this.storeMedia(outs[0].img);
    }
    const texts: string[] = [];
    let fail: string = '';
    outs.forEach((o: ScanOutcome) => {
      if (o.text !== '') {
        texts.push(o.text);
      } else if (fail === '') {
        fail = o.err;
      }
    });
    if (texts.length === 0) {
      hilog.warn(0x0C0F, TAG, '扫描：未取到文字 err=%{public}s', fail);
      this.draft = nextDraft;
      this.refreshPreview();
      this.scanSummary = `照片已存好，但${fail === 'no-ocr' ? '设备暂不支持识别' : '识别失败'}，这次没能自动填，可手动填。`;
      return;
    }
    this.scanRaw = texts.join('\n');
    let head: string = `识别成功 ${texts.length}/${outs.length} 张`;
    if (fail !== '') {
      head += `（另 1 张${fail === 'no-ocr' ? '设备暂不支持识别' : '识别失败'}）`;
    }
    const applied: ScanApplyOutcome = applyScanToDraft(nextDraft, parseBeanText(this.scanRaw));
    this.draft = applied.draft;
    this.refreshPreview();
    this.scanSummary = `${head}。${applied.summary}`;
  }

  @Builder
  sectionHead(title: string) {
    Row({ space: 10 }) {
      Text(title).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(this.t().muted)
      Blank()
      Row().height(1).backgroundColor(this.t().line).layoutWeight(1)
    }
    .width('100%').padding({ left: 2, right: 2, bottom: 7, top: 2 })
  }

  @Builder
  rowDivider() {
    Divider().color(this.t().line).margin({ left: 14, right: 14 })
  }

  @Builder
  fieldRow(key: string, label: string, ph: string, numeric: boolean) {
    Row({ space: this.isWide ? 8 : 10 }) {
      Text(label).fontSize(14).fontColor(this.t().ink).width(this.isWide ? 80 : 92)
      TextInput({ text: draftGetField(this.draft, key), placeholder: ph })
        .type(numeric ? InputType.NUMBER_DECIMAL : InputType.Normal)
        .textAlign(TextAlign.End)
        .fontSize(14).fontColor(this.t().ink)
        .backgroundColor(this.t().field)
        .borderRadius(9)
        .border({ width: 1, color: this.t().line })
        .height(44).layoutWeight(1)
        .padding({ left: 10, right: 10 })
        .onChange((v: string) => this.updateField(key, v))
    }
    .width('100%').height(58).padding({ left: 14, right: 14 })
  }

  @Builder
  pickRow(key: string, label: string) {
    Row({ space: this.isWide ? 8 : 10 }) {
      Text(label).fontSize(14).fontColor(this.t().ink).width(this.isWide ? 80 : 92)
      Select(draftOptions(key, this.modes).map((x: string): SelectOption => {
        return { value: x };
      }))
        .selected(Math.max(0, draftOptions(key, this.modes).indexOf(draftGetField(this.draft, key))))
        .value(draftGetField(this.draft, key) !== '' ? draftGetField(this.draft, key) : '未选择')
        .font({ size: 14 }).fontColor(this.t().ink)
        .height(44).layoutWeight(1)
        .backgroundColor(this.t().field)
        .borderRadius(9)
        .border({ width: 1, color: this.t().line })
        .padding({ left: 10, right: 10 })
        .onSelect((i: number) => {
          const opts: string[] = draftOptions(key, this.modes);
          if (i >= 0 && i < opts.length) {
            this.updateField(key, opts[i]);
          }
        })
    }
    .width('100%').height(58).padding({ left: 14, right: 14 })
  }

  @Builder
  formDisclosure(title: string, hint: string, key: string) {
    Row({ space: 10 }) {
      Column() {
        Text(title).fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
        Text(hint).tinyText(this.t().faint).margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.sectionKey === key ? '收起 ▲' : '展开 ▼')
        .fontSize(12).fontColor(this.t().brand)
        .height(44).padding({ left: 8, right: 8 }).textAlign(TextAlign.Center)
    }
    .width('100%').height(58).padding({ left: 14, right: 14 })
    .onClick(() => this.toggleSection(key))
  }

  @Builder
  previewCard() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row().width(150).height(150).backgroundColor('#FFFFFF').opacity(0.16).borderRadius(75)
        .position({ x: 190, y: -58 })
      if (this.formPreview.cardStyle === '条纹') {
        Row().width(300).height(20).backgroundColor('#FFFFFF').opacity(0.13).rotate({ angle: -18 })
          .position({ x: 80, y: 76 })
        Row().width(300).height(20).backgroundColor('#FFFFFF').opacity(0.09).rotate({ angle: -18 })
          .position({ x: 50, y: 126 })
      }
      Column() {
        Row() {
          Column() {
            Text(this.formPreview.name)
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(beanInkOf(this.formPreview))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.formPreview.brand !== '') {
              Text(this.formPreview.brand)
                .fontSize(11.5).fontColor(beanSubInkOf(this.formPreview)).margin({ top: 2 })
            }
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(beanBadgeTextOf(this.formPreview)).fontSize(10.5).fontColor(beanInkOf(this.formPreview))
            .backgroundColor('#33FFFFFF').borderRadius(10)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        }
        .width('100%')

        if (this.formPreview.flavor !== undefined && this.formPreview.flavor.length > 0) {
          Text(this.formPreview.flavor.join(' · ')).fontSize(12).fontColor(beanSubInkOf(this.formPreview))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 7 })
        }

        Row({ space: 6 }) {
          if ((this.formPreview.rating || 0) > 0) {
            Text(starStr(this.formPreview.rating || 0)).fontSize(12).fontColor(beanSubInkOf(this.formPreview))
          }
          if (this.formPreview.favorite === true) {
            Text('★ 收藏').fontSize(10.5).fontColor(beanSubInkOf(this.formPreview))
          }
          Text(this.formPreview.roast).fontSize(10.5).fontColor(beanSubInkOf(this.formPreview))
            .backgroundColor('#33FFFFFF').borderRadius(9).padding({ left: 7, right: 7, top: 3, bottom: 3 })
          if (this.formPreview.soe === true) {
            Text('SOE').fontSize(10.5).fontColor(beanSubInkOf(this.formPreview))
              .border({ width: 1, color: '#593B2E1E', radius: 9 })
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          }
          Text(`第 ${daysSince(this.formPreview.roastDate)} 天 · ${beanStatusTextOfBean(this.formPreview, this.restRules)}`)
            .fontSize(10.5).fontColor(beanSubInkOf(this.formPreview))
            .layoutWeight(1).textAlign(TextAlign.End).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%').margin({ top: 7 })

        if (this.formPreview.recipe !== undefined && this.formPreview.recipe !== '') {
          Text(this.formPreview.recipe).fontSize(11).fontColor(beanSubInkOf(this.formPreview)).lineHeight(15)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%').padding({ left: 8, right: 8, top: 6, bottom: 6 })
            .margin({ top: 6 }).backgroundColor('#25FFFFFF').borderRadius(8)
        }

        if (this.formPreview.img !== '') {
          Image(this.formPreview.img).width('100%').height(74).objectFit(ImageFit.Contain)
            .borderRadius(9).syncLoad(true).draggable(false).margin({ top: 7 })
        } else {
          Row() {
            Text('豆').fontSize(15).fontWeight(FontWeight.Bold).fontColor(beanSubInkOf(this.formPreview))
            Text('包装图可选').fontSize(10.5).fontColor(beanSubInkOf(this.formPreview)).margin({ left: 6 })
          }
          .width('100%').height(42).justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
          .backgroundColor('#20FFFFFF').borderRadius(9).margin({ top: 7 })
        }
      }
      .width('100%').padding(14).alignItems(HorizontalAlign.Start)
    }
    .width('100%').height(236)
    .backgroundColor(beanToneOf(this.formPreview))
    .border({ width: this.formPreview.cardStyle === '描边' ? 2 : 0, color: '#662E2519' })
    .borderRadius(10).clip(true)
  }

  @Builder
  primaryColumn() {
    this.sectionHead('扫描包装')
    Column() {
      Row() {
        Stack() {
          Row().width(34).height(34).backgroundColor(this.t().soft).borderRadius(10)
          Text('识').fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
        }
        .width(34).height(34)
        Column() {
          Text('扫描包装，自动填表').fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('正反面各拍一张，最多 3 张').tinyText(this.t().faint).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 10 })
      }
      .width('100%').padding({ left: 14, right: 14, top: 14 })

      Text('本机识别名称、产地、处理法、烘焙度、风味和建议意式参数；已有内容不会被覆盖。')
        .fontSize(12).fontColor(this.t().muted).lineHeight(18)
        .width('100%').padding({ left: 14, right: 14, top: 8 })

      Row() {
        Button(this.scanBusy ? '识别中…' : '扫描包装')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').height(44).fontSize(13.5)
          .enabled(!this.scanBusy)
          .onClick(() => this.handleScanPhoto())
      }
      .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 14 })

      if (this.scanSummary !== '') {
        Row() {
          Text(this.scanSummary)
            .fontSize(12).fontColor(this.t().ink).lineHeight(18)
            .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor(this.t().soft).borderRadius(10)
        }
        .width('100%').padding({ left: 14, right: 14, bottom: 12 })
      }
      if (this.scanRaw !== '') {
        Text(this.scanOpen ? '收起识别原文 ▲' : '查看识别原文 ▼')
          .fontSize(12).fontColor(this.t().brand)
          .width('100%').height(44)
          .padding({ left: 14, right: 14 })
          .onClick(() => {
            this.scanOpen = !this.scanOpen;
          })
        if (this.scanOpen) {
          Row() {
            Text(this.scanRaw)
              .fontSize(11).fontColor(this.t().muted).lineHeight(16)
              .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor(this.t().field).borderRadius(10)
          }
          .width('100%').padding({ left: 14, right: 14, bottom: 14 })
        }
      }
    }
    .formBlock(this.t().card, this.t().line)

    this.sectionHead('基础信息')
    Column() {
      this.fieldRow('name', '名称 *', this.isEdit() ? '咖啡豆名称' : '如：EVO.黄油派', false)
      this.rowDivider()
      this.fieldRow('brand', '烘焙商', '品牌或烘焙商', false)
      if (this.brandSuggestions().length > 0) {
        Column({ space: 6 }) {
          Text(this.draft.brand.trim() === '' ? '之前填过，点一下填入' : '匹配到的烘焙商')
            .fontSize(11).fontColor(this.t().faint)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.brandSuggestions(), (b: string) => {
              Text(b)
                .fontSize(13).fontColor(this.t().ink)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 220 })
                .padding({ left: 11, right: 11, top: 7, bottom: 7 })
                .backgroundColor(this.t().chip).borderRadius(16)
                .border({ width: 1, color: this.t().line })
                .margin({ right: 8, bottom: 8 })
                .onClick(() => this.updateField('brand', b))
            }, (b: string) => b)
          }
          .width('100%')
        }
        .width('100%').padding({ left: 14, right: 14, bottom: 6 }).alignItems(HorizontalAlign.Start)
      }
      this.rowDivider()
      Row({ space: 6 }) {
        ForEach(FIVE, (i: number) => {
          Text(i <= this.draft.rating ? '★' : '☆')
            .fontSize(24)
            .fontColor(i <= this.draft.rating ? this.t().coffee : this.t().faint)
            .width(40).height(44).textAlign(TextAlign.Center)
            .onClick(() => {
              const next: BeanDraft = cloneBeanDraft(this.draft);
              next.rating = i === this.draft.rating ? 0 : i;
              this.draft = next;
              this.refreshPreview();
            })
        }, (i: number) => i.toString())
        Text(this.draft.rating > 0 ? `${this.draft.rating}.0/5` : '未评分')
          .fontSize(12.5).fontColor(this.t().muted)
          .layoutWeight(1).textAlign(TextAlign.End)
      }
      .width('100%').height(58).padding({ left: 14, right: 14 })
    }
    .formBlock(this.t().card, this.t().line)

    this.sectionHead('库存与状态')
    Column() {
      this.fieldRow('packG', '入库重量 g', '如 200', true)
      this.rowDivider()
      this.fieldRow('packPrice', '整包价格 ¥', '选填', true)
      if (this.isEdit()) {
        this.rowDivider()
        this.fieldRow('packLeft', '实际还剩 g', '填了反推已用量', true)
      }
      this.rowDivider()
      this.pickRow('roast', '烘焙度')
      this.rowDivider()
      Row({ space: 10 }) {
        Column() {
          Text('烘焙日期').fontSize(14).fontColor(this.t().ink)
          Text('养豆天数按它算').tinyText(this.t().faint).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1)
        Row({ space: 4 }) {
          Text(this.draft.date !== '' ? this.draft.date : todayIso())
            .fontSize(14).fontColor(this.t().ink)
            .padding({ left: 12, right: 8, top: 9, bottom: 9 })
            .backgroundColor(this.t().field).borderRadius(9)
            .border({ width: 1, color: this.t().line })
          Text('›').fontSize(18).fontColor(this.t().faint)
        }
      }
      .width('100%').padding({ left: 14, right: 14 }).height(58)
      .onClick(() => {
        this.getUIContext().showDatePickerDialog({
          start: new Date(2020, 0, 1),
          end: new Date(2035, 11, 31),
          selected: new Date(`${this.draft.date !== '' ? this.draft.date : todayIso()}T00:00:00`),
          onDateAccept: (v: Date) => this.updateField('date', iso(v))
        });
      })
      this.rowDivider()
      this.pickRow('life', '豆仓状态')
      this.rowDivider()
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('保存方式').fontSize(14).fontColor(this.t().ink)
          Text('冷藏/冷冻延长赏味期').tinyText(this.t().faint).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1)
        Row({ space: 4 }) {
          ForEach(STORAGE_MODES, (sm: string) => {
            Text(sm)
              .fontSize(12)
              .fontWeight((this.draft.storageMode || '常温') === sm ? FontWeight.Bold : FontWeight.Normal)
              .fontColor((this.draft.storageMode || '常温') === sm ? this.t().onBrand : this.t().ink)
              .height(36).padding({ left: 12, right: 12 })
              .textAlign(TextAlign.Center)
              .backgroundColor((this.draft.storageMode || '常温') === sm ? this.t().brand : this.t().field)
              .borderRadius(18)
              .maxLines(1)
              .onClick(() => this.updateField('storageMode', sm))
          })
        }
        .flexShrink(0)
      }
      .width('100%').constraintSize({ minHeight: 58 }).padding({ left: 14, right: 14, top: 8, bottom: 8 })
      if ((this.draft.storageMode || '常温') !== '常温') {
        this.rowDivider()
        this.fieldRow('storageExtra', '延长赏味天数', (this.draft.storageMode === '冷冻' ? '默认 +90 天' : '默认 +14 天'), true)
      }
      this.rowDivider()
      this.fieldRow('restMin', '自定义养豆起始天', '留空按烘焙度/烘焙商规则', true)
      this.rowDivider()
      this.fieldRow('restMax', '自定义赏味截止天', '留空按烘焙度/烘焙商规则', true)
      this.rowDivider()
      Row({ space: 10 }) {
        Column() {
          Text('赏味状态').fontSize(14).fontColor(this.t().ink)
          Text(`适饮期：第 ${effectiveRestWindow(this.formPreview, this.restRules).min}–${effectiveRestWindow(this.formPreview, this.restRules).max} 天`)
            .tinyText(this.t().faint).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(`自动 · ${beanStatusTextOfBean(this.formPreview, this.restRules)}`)
          .fontSize(13).fontColor(this.t().brand)
          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          .backgroundColor(this.t().soft).borderRadius(10)
          .maxLines(1)
      }
      .width('100%').constraintSize({ minHeight: 58 }).padding({ left: 14, right: 14, top: 8, bottom: 8 })
      this.rowDivider()
      Row() {
        Column() {
          Text('收藏').fontSize(14).fontColor(this.t().ink)
          Text('在豆仓里单独筛出').tinyText(this.t().faint).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.draft.favorite })
          .selectedColor(this.t().brand)
          .onChange((v: boolean) => {
            const next: BeanDraft = cloneBeanDraft(this.draft);
            next.favorite = v;
            this.draft = next;
            this.refreshPreview();
          })
      }
      .width('100%').height(58).padding({ left: 14, right: 14 })
    }
    .formBlock(this.t().card, this.t().line)

    if (this.isEdit()) {
      this.sectionHead(`复购批次（共 ${this.existingBatches().length} 批）`)
      Column({ space: 8 }) {
        ForEach(this.existingBatches(), (bt: BeanBatch, idx: number) => {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Row({ space: 6 }) {
                Text(`第 ${this.existingBatches().length - idx} 批`)
                  .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                Text(idx === 0 && (!bt.finishedAt || bt.finishedAt === '') ? '当前在用' : (bt.finishedAt ? `已喝完 ${bt.finishedAt}` : '历史批次'))
                  .fontSize(10.5)
                  .fontColor(idx === 0 && (!bt.finishedAt || bt.finishedAt === '') ? this.t().brand : this.t().faint)
                  .backgroundColor(idx === 0 && (!bt.finishedAt || bt.finishedAt === '') ? this.t().soft : this.t().field)
                  .borderRadius(8).padding({ left: 6, right: 6, top: 2, bottom: 2 })
              }
              Text(`烘焙 ${bt.roastDate || '未填'}${bt.packG ? ` · ${bt.packG}g` : ''}${bt.packPrice ? ` · ¥${bt.packPrice}` : ''}`)
                .tinyText(this.t().muted)
              if (bt.note && bt.note !== '') {
                Text(bt.note).tinyText(this.t().faint)
              }
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
          }
          .width('100%').padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .backgroundColor(this.t().field).borderRadius(10)
          .border({ width: 1, color: this.t().line })
        }, (bt: BeanBatch, idx: number) => `${bt.id}-${idx}`)

        Button('＋ 登记复购新批次')
          .softBtn(this.t().soft, this.t().brand, this.t().line)
          .width('100%').height(44).fontSize(13.5)
          .onClick(() => {
            const cur: Bean | undefined = this.existingBean();
            if (cur !== undefined) {
              this.onRepurchaseBean(cur);
            }
          })
      }
      .width('100%').padding(12)
      .backgroundColor(this.t().card).borderRadius(14)
      .border({ width: 1, color: this.t().line })
      .margin({ bottom: 12 })
    }
  }

  @Builder
  secondaryColumn() {
    this.sectionHead('卡片外观')
    Column() {
      this.previewCard()
      Button(this.sectionKey === 'look' ? '收起外观设置 ▲' : '调整颜色、样式与包装图 ▼')
        .softBtn(this.t().soft, this.t().brand, this.t().line)
        .width('100%').height(44).fontSize(12.5)
        .margin({ top: 10, bottom: 4 })
        .onClick(() => this.toggleSection('look'))
      if (this.sectionKey === 'look') {
        Column() {
          Row() {
            Text('卡片底色').fontSize(14).fontColor(this.t().ink)
            Blank()
            Text(this.draft.color === '' ? '✓ 自动配色' : '自动配色')
              .fontSize(12)
              .fontColor(this.draft.color === '' ? this.t().brand : this.t().muted)
              .height(40).padding({ left: 10, right: 10 })
              .backgroundColor(this.draft.color === '' ? this.t().soft : Color.Transparent)
              .borderRadius(10)
              .onClick(() => {
                const next: BeanDraft = cloneBeanDraft(this.draft);
                next.color = '';
                this.draft = next;
                this.refreshPreview();
              })
          }
          .width('100%')

          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(BEAN_COLORS, (c: string, i: number) => {
              Column({ space: 4 }) {
                Stack() {
                  Row().width(44).height(44).backgroundColor(c).borderRadius(22)
                  if (this.draft.color === c) {
                    Text('✓').fontSize(16).fontWeight(FontWeight.Bold).fontColor('#2A2018')
                  }
                }
                .width(44).height(44)
                Text(BEAN_COLOR_NAMES[i]).fontSize(10.5).fontColor(this.t().muted)
              }
              .width('23%').height(72).margin({ right: '2%', bottom: 8 }).alignItems(HorizontalAlign.Center)
              .onClick(() => {
                const next: BeanDraft = cloneBeanDraft(this.draft);
                next.color = c;
                this.draft = next;
                this.refreshPreview();
              })
            }, (c: string) => c)
          }
          .width('100%').margin({ top: 4 })

          if (this.recentBeanColors.length > 0) {
            Text('最近使用').fontSize(12).fontColor(this.t().muted).margin({ top: 4, bottom: 6 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.recentBeanColors, (c: string) => {
                Stack() {
                  Row().width(40).height(40).backgroundColor(c).borderRadius(12)
                  if (this.draft.color === c) {
                    Text('✓').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#2A2018')
                  }
                }
                .width(40).height(40).margin({ right: 8, bottom: 8 })
                .onClick(() => {
                  const next: BeanDraft = cloneBeanDraft(this.draft);
                  next.color = c;
                  this.draft = next;
                  this.refreshPreview();
                })
              }, (c: string) => `recent-${c}`)
            }
            .width('100%')
          }

          Text('卡片样式').fontSize(14).fontColor(this.t().ink).margin({ top: 6, bottom: 6 })
          Row({ space: 8 }) {
            ForEach(CARD_STYLES, (s: string) => {
              Text(s)
                .fontSize(12.5).fontColor(this.t().ink)
                .height(44).layoutWeight(1).textAlign(TextAlign.Center)
                .backgroundColor(this.draft.style === s ? this.t().soft : this.t().field)
                .border({ width: 1, color: this.draft.style === s ? this.t().brand : this.t().line })
                .borderRadius(10)
                .onClick(() => {
                  const next: BeanDraft = cloneBeanDraft(this.draft);
                  next.style = s;
                  this.draft = next;
                  this.refreshPreview();
                })
            }, (s: string) => s)
          }
          .width('100%')

          Row({ space: 10 }) {
            if (this.draft.img !== '') {
              Image(this.draft.img).width(56).height(56).borderRadius(10).objectFit(ImageFit.Cover).syncLoad(true)
            }
            Button(this.draft.img !== '' ? '更换图片' : '选包装图片')
              .softBtn(this.t().soft, this.t().brand, this.t().line)
              .layoutWeight(1).height(44)
              .onClick(() => this.handlePickImage())
            if (this.draft.img !== '') {
              Button('移除')
                .softBtn(this.t().soft, this.t().danger, this.t().line)
                .width(64).height(44)
                .onClick(() => {
                  const next: BeanDraft = cloneBeanDraft(this.draft);
                  next.img = '';
                  this.draft = next;
                  this.refreshPreview();
                })
            }
          }
          .width('100%').margin({ top: 12 })
        }
        .width('100%').padding({ top: 8 }).alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%').padding(12)
    .backgroundColor(this.t().card).borderRadius(14)
    .border({ width: 1, color: this.t().line })
    .margin({ bottom: 12 }).clip(true)

    this.sectionHead('产地与品种')
    Column() {
      this.formDisclosure('补充产地信息', '国家、处理法、庄园、海拔与品种', 'origin')
      if (this.sectionKey === 'origin') {
        this.pickRow('country', '国家')
        this.rowDivider()
        this.pickRow('process', '处理法')
        this.rowDivider()
        this.fieldRow('region', '产区 / 庄园', '如 慧兰', false)
        this.rowDivider()
        this.fieldRow('altitude', '海拔 m', '如 1800', true)
        this.rowDivider()
        this.fieldRow('variety', '品种', '如 瑰夏 / 卡杜拉', false)
        this.rowDivider()
        Row() {
          Column() {
            Text('单产地 SOE').fontSize(14).fontColor(this.t().ink)
            Text('豆卡上显示 SOE 标记').tinyText(this.t().faint).margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.draft.soe })
            .selectedColor(this.t().brand)
            .onChange((v: boolean) => {
              const next: BeanDraft = cloneBeanDraft(this.draft);
              next.soe = v;
              this.draft = next;
              this.refreshPreview();
            })
        }
        .width('100%').height(58).padding({ left: 14, right: 14 })
      }
    }
    .formBlock(this.t().card, this.t().line)

    this.sectionHead('风味与冲煮')
    Column() {
      this.formDisclosure('风味与包装建议', '可多选风味，保存建议意式参数', 'flavor')
      if (this.sectionKey === 'flavor') {
        Column() {
          Row() {
            Text('风味').fontSize(14).fontColor(this.t().ink)
            Blank()
            Text(this.draft.flavor.length > 0 ? `已选 ${this.draft.flavor.length}` : '可多选')
              .tinyText(this.t().muted)
          }
          .width('100%').margin({ bottom: 8 })
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(COMMON_TASTE, (w: string) => {
              Text(w)
                .fontSize(12.5)
                .fontColor(this.draft.flavor.indexOf(w) >= 0 ? this.t().onBrand : this.t().ink)
                .backgroundColor(this.draft.flavor.indexOf(w) >= 0 ? this.t().brand : this.t().chip)
                .borderRadius(12).height(40).padding({ left: 12, right: 12 }).textAlign(TextAlign.Center)
                .margin({ right: 8, bottom: 8 })
                .onClick(() => {
                  const next: BeanDraft = cloneBeanDraft(this.draft);
                  const hit: boolean = next.flavor.indexOf(w) >= 0;
                  next.flavor = hit ? next.flavor.filter((x: string): boolean => x !== w) : [...next.flavor, w];
                  this.draft = next;
                  this.refreshPreview();
                })
            }, (w: string) => `bt-${w}`)
          }
          .width('100%')
        }
        .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 8 }).alignItems(HorizontalAlign.Start)
        this.rowDivider()
        Column({ space: 6 }) {
          Row() {
            Text('建议意式参数').fontSize(14).fontColor(this.t().ink)
            Blank()
            Text('包装建议 · 可修改').tinyText(this.t().faint)
          }
          .width('100%')
          TextArea({ text: this.draft.recipe, placeholder: '如 粉 18 g · 液 36 g · 28 s' })
            .fontSize(13).fontColor(this.t().ink)
            .backgroundColor(this.t().field).borderRadius(10)
            .border({ width: 1, color: this.t().line })
            .height(68).maxLength(180)
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .onChange((v: string) => this.updateField('recipe', v))
        }
        .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 10 }).alignItems(HorizontalAlign.Start)
      }
    }
    .formBlock(this.t().card, this.t().line)

    this.sectionHead('萃取基线')
    Column() {
      Row({ space: 10 }) {
        Column() {
          Text('默认萃取方案').fontSize(14).fontColor(this.t().ink)
          Text('选豆时自动带入并切机').tinyText(this.t().faint).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).width(116)
        Select([{ value: '不设' }, ...this.profileOptions().map((p: string): SelectOption => {
          return { value: dispProfileName(p, this.profileAliases) };
        })])
          .selected(this.draft.defaultProfile === '' ? 0 : Math.max(0, this.profileOptions().indexOf(this.draft.defaultProfile) + 1))
          .value(this.draft.defaultProfile !== '' ? dispProfileName(this.draft.defaultProfile, this.profileAliases) : '不设')
          .font({ size: 14 }).fontColor(this.t().ink)
          .height(44).layoutWeight(1)
          .backgroundColor(this.t().field)
          .borderRadius(9)
          .border({ width: 1, color: this.t().line })
          .padding({ left: 10, right: 10 })
          .onSelect((i: number) => {
            const opts: string[] = this.profileOptions();
            if (i <= 0) {
              this.updateField('defaultProfile', '');
            } else if (i - 1 < opts.length) {
              this.updateField('defaultProfile', opts[i - 1]);
            }
          })
      }
      .width('100%').height(62).padding({ left: 14, right: 14 })
      this.rowDivider()
      this.formDisclosure(this.isEdit() ? '编辑萃取基线' : '选择起始基线',
        this.isEdit() ? '粉量、液重、水温、研磨与时间' : '决定第一杯默认带入的参数', 'baseline')
      if (this.sectionKey === 'baseline') {
        if (this.isEdit()) {
          this.fieldRow('dose', '粉量 g', '', true)
          this.rowDivider()
          this.fieldRow('yield', '液重 g', '', true)
          this.rowDivider()
          this.fieldRow('temp', '水温 ℃', '', true)
          this.rowDivider()
          this.fieldRow('grind', '研磨度', '', true)
          this.rowDivider()
          this.fieldRow('time', '时间 s', '', true)
          this.rowDivider()
          this.pickRow('mode', '模式')
          Row() {
            Button('用最满意一杯刷新基线')
              .softBtn(this.t().soft, this.t().brand, this.t().line)
              .width('100%').height(44).fontSize(12.5)
              .onClick(() => {
                this.onRefreshBaseline(this.draft.editId, (updated: Bean) => {
                  const next: BeanDraft = cloneBeanDraft(this.draft);
                  next.dose = updated.baseline.dose;
                  next.yield = updated.baseline.yield;
                  next.temp = updated.baseline.temp;
                  next.grind = updated.baseline.grind;
                  next.time = updated.baseline.time;
                  next.mode = updated.baseline.mode;
                  this.draft = next;
                  this.refreshPreview();
                });
              })
          }
          .width('100%').padding({ left: 14, right: 14, top: 10, bottom: 12 })
        } else {
          this.pickRow('from', '基线来源')
          Text('保存后会按这个来源带入第一杯的萃取参数。').tinyText(this.t().faint)
            .width('100%').padding({ left: 14, right: 14, top: 2, bottom: 12 })
        }
      }
    }
    .formBlock(this.t().card, this.t().line)
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('取消').fontSize(14).fontColor(this.t().muted)
          .width(64).height(44).textAlign(TextAlign.Center)
          .onClick(() => this.onClose())
        Column() {
          Text(this.isEdit() ? '编辑咖啡豆' : '新建咖啡豆')
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('名称必填，其余可稍后补充').tinyText(this.t().faint).margin({ top: 2 })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
        Blank().width(64)
      }
      .width('100%').padding({ left: this.isWide ? 20 : 8, right: this.isWide ? 20 : 8, top: 8, bottom: 8 })
      Divider().color(this.t().line)

      Scroll(this.scroller) {
        Column() {
          if (this.isWide) {
            Row({ space: 14 }) {
              Column() {
                this.primaryColumn()
              }
              .width('100%').layoutWeight(1).alignItems(HorizontalAlign.Start)
              Column() {
                this.secondaryColumn()
                Blank().height(12)
              }
              .width('100%').layoutWeight(1).alignItems(HorizontalAlign.Start)
            }
            .width('100%').alignItems(VerticalAlign.Top)
          } else {
            this.primaryColumn()
            this.secondaryColumn()
            Blank().height(12)
          }
        }
        .width('100%')
        .padding({ left: this.isWide ? 18 : 12, right: this.isWide ? 18 : 12, top: 14 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%').layoutWeight(1).scrollBar(BarState.Off)

      Divider().color(this.t().line)
      Column() {
        Button('保存咖啡豆')
          .type(ButtonType.Normal)
          .width('100%').height(44).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(12)
          .enabled(this.canSave())
          .opacity(this.canSave() ? 1 : 0.42)
          .onClick(() => this.onSaveDraft(this.draft))
        Text(this.canSave() ? '保存后可随时修改' : '填写咖啡豆名称后即可保存')
          .tinyText(this.t().faint).width('100%')
          .textAlign(TextAlign.Center).margin({ top: 5 })
      }
      .width('100%').padding({ left: 16, right: 16, top: 10, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().card)
  }
}

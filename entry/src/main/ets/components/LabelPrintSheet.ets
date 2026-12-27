/**
 * 兄弟 Brother PT-P300BT 分装冷冻豆标签打印弹窗：
 * - 所见即所得的 12mm / 9mm / 6mm TZe 标签带预览
 * - 自动带入豆名、烘焙度、烘焙日期、养豆天数、推荐方案，并支持快捷选择分装克重与冻豆日期
 * - 支持自动列出已配对蓝牙设备（优先置顶 PT-P300BT）并支持 1–10 份连续打印
 */
import { common } from '@kit.AbilityKit';
import {
  ensureBluetoothPermission, hasBluetoothPermission, isBluetoothOn, listPairedPrinters,
  PairedBtDevice, printToBrotherP300BT
} from '../data/BrotherPrinter';
import { Bean, Theme, themeOf } from '../model/Model';
import { daysSince, dispProfileName } from '../model/Logic';

@Component
export struct LabelPrintSheet {
  @Prop themeName: string = 'obsidian';
  @Prop bean: Bean | null = null;
  @Prop profileAliases: Record<string, string> = {};

  onClose: () => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State line1: string = '';
  @State doseG: string = '18g';
  @State includeAge: boolean = true;
  @State includeFreezeDate: boolean = true;
  @State includeProfile: boolean = true;
  @State tapeWidthMm: number = 12;
  @State copies: number = 1;
  @State autoCut: boolean = true;
  @State showAllBt: boolean = false;
  @State devices: PairedBtDevice[] = [];
  @State selMac: string = '';
  @State printing: boolean = false;
  @State statusHint: string = '';

  private closed: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  aboutToAppear(): void {
    this.closed = false;
    this.initLabelFromBean();
    this.refreshDevices(false);
  }

  aboutToDisappear(): void {
    this.closed = true;
  }

  private shortDate(iso: string): string {
    const s: string = (iso || '').trim();
    if (s.length >= 10 && s.charAt(4) === '-') {
      return s.slice(5, 10);
    }
    return s;
  }

  private todayShort(): string {
    const d: Date = new Date();
    const mm: string = `${d.getMonth() + 1}`.padStart(2, '0');
    const dd: string = `${d.getDate()}`.padStart(2, '0');
    return `${mm}-${dd}`;
  }

  private initLabelFromBean(): void {
    const b: Bean | null = this.bean;
    if (b === null) {
      this.line1 = '精品咖啡豆';
      return;
    }
    const roastPart: string = b.roast && b.roast.trim() !== '' ? ` · ${b.roast.trim()}` : '';
    this.line1 = `${b.name}${roastPart}`;
  }

  private buildLine2(): string {
    const b: Bean | null = this.bean;
    const parts: string[] = [];
    if (b !== null && b.roastDate && b.roastDate.trim() !== '') {
      parts.push(`烘${this.shortDate(b.roastDate)}`);
      if (this.includeAge) {
        const age: number = daysSince(b.roastDate);
        if (age >= 0) {
          parts.push(`养${age}天`);
        }
      }
    }
    if (this.includeFreezeDate) {
      parts.push(`冻${this.todayShort()}`);
    }
    if (this.doseG.trim() !== '') {
      parts.push(this.doseG.trim());
    }
    if (this.includeProfile && b !== null && b.defaultProfile && b.defaultProfile.trim() !== '') {
      parts.push(dispProfileName(b.defaultProfile, this.profileAliases));
    }
    return parts.join(' · ');
  }

  private visibleDevices(): PairedBtDevice[] {
    const brothers: PairedBtDevice[] = this.devices.filter((d: PairedBtDevice): boolean => d.isBrother);
    if (brothers.length > 0 && !this.showAllBt) {
      return brothers;
    }
    return this.devices;
  }

  private hiddenBtCount(): number {
    const brothers: PairedBtDevice[] = this.devices.filter((d: PairedBtDevice): boolean => d.isBrother);
    return brothers.length > 0 ? Math.max(0, this.devices.length - brothers.length) : 0;
  }

  private async refreshDevices(requestPerm: boolean = true): Promise<void> {
    if (!hasBluetoothPermission()) {
      if (!requestPerm) {
        this.statusHint = '请点击「刷新」授权蓝牙并读取已配对的 PT-P300BT';
        return;
      }
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const permOk: boolean = await ensureBluetoothPermission(ctx);
      if (this.closed) {
        return;
      }
      if (!permOk) {
        this.statusHint = '未获取蓝牙权限，请在系统设置中授权蓝牙';
        return;
      }
    }
    if (!isBluetoothOn()) {
      this.statusHint = '蓝牙未开启，请先打开手机蓝牙';
      this.devices = [];
      return;
    }
    const list: PairedBtDevice[] = listPairedPrinters();
    if (this.closed) {
      return;
    }
    this.devices = list;
    if (list.length === 0) {
      this.statusHint = '未找到已配对蓝牙设备，请先在系统蓝牙中配对 PT-P300BT';
      this.selMac = '';
      return;
    }
    const brother: PairedBtDevice | undefined = list.find((d: PairedBtDevice): boolean => d.isBrother);
    if (brother !== undefined) {
      this.selMac = brother.mac;
      this.statusHint = `已自动选中 ${brother.name}`;
    } else {
      if (this.selMac === '' || !list.some((d: PairedBtDevice): boolean => d.mac === this.selMac)) {
        this.selMac = list[0].mac;
      }
      this.statusHint = '未匹配到名称含 PT-P300BT 的设备，请确认已在系统蓝牙配对或手动选择';
    }
  }

  private async handlePrint(): Promise<void> {
    if (this.printing) {
      return;
    }
    if (!hasBluetoothPermission()) {
      await this.refreshDevices(true);
      if (this.closed || this.selMac === '') {
        return;
      }
    }
    if (this.selMac === '') {
      this.onToast('请先在系统蓝牙中配对 PT-P300BT 后点刷新');
      return;
    }
    this.printing = true;
    this.statusHint = `正在发送 ${this.copies} 张标签至 PT-P300BT，请勿关闭弹窗…`;
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const err: string = await printToBrotherP300BT(ctx, this.selMac, {
      line1: this.line1,
      line2: this.buildLine2(),
      tapeWidthMm: this.tapeWidthMm,
      copies: this.copies,
      autoCut: this.autoCut
    });
    if (this.closed) {
      return;
    }
    this.printing = false;
    if (err === '') {
      this.statusHint = `已发送 ${this.copies} 张标签，打印机出纸裁切中`;
      this.onToast(`已发送 ${this.copies} 张豆卡标签到 PT-P300BT`);
    } else {
      this.statusHint = err;
      this.onToast(`打印失败：${err}`);
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          Text('打印分装豆标签 · PT-P300BT')
            .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
          Text('Brother P-touch Cube 蓝牙热转印（12/9/6mm TZe）')
            .fontSize(11).fontColor(this.t().faint)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        Text('✕')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.t().muted)
          .width(28).height(28).textAlign(TextAlign.Center)
          .backgroundColor(this.t().field).borderRadius(14)
          .opacity(this.printing ? 0.4 : 1)
          .onClick(() => {
            if (this.printing) {
              this.onToast('正在发送打印数据，请稍候…');
              return;
            }
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12 })

      Scroll() {
        Column({ space: 10 }) {
          // 1. TZe 标签带实时预览
          Column({ space: 6 }) {
            Row() {
              Text(`标签带预览（${this.tapeWidthMm}mm TZe）`).fontSize(11.5).fontColor(this.t().muted)
              Blank()
              Text(this.autoCut ? '黑字白底 · 自动裁切' : '黑字白底 · 手动裁切（省带）')
                .fontSize(10.5).fontColor(this.t().faint)
            }.width('100%')

            Column({ space: 2 }) {
              Text(this.line1 || '咖啡豆')
                .fontSize(this.tapeWidthMm === 6 ? 13 : (this.tapeWidthMm === 9 ? 15 : 17))
                .fontWeight(FontWeight.Bold)
                .fontColor('#111111')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.buildLine2() !== '') {
                Text(this.buildLine2())
                  .fontSize(this.tapeWidthMm === 6 ? 10 : 12)
                  .fontColor('#222222')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor('#FFFFFF')
            .border({ width: 1.5, color: '#D6D0C6', style: BorderStyle.Dashed })
            .borderRadius(8)
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 2. 标签内容定制
          Column({ space: 8 }) {
            Text('第一行主标题（豆名 / 烘焙度）').fontSize(11.5).fontColor(this.t().muted)
            TextInput({ text: this.line1, placeholder: '如 耶加雪菲 · 浅烘' })
              .height(36).fontSize(13.5).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(8)
              .padding({ left: 10, right: 10 })
              .onChange((v: string) => { this.line1 = v; })

            Row({ space: 6 }) {
              Text('分装克重').fontSize(12).fontColor(this.t().muted)
              Blank()
              ForEach(['15g', '18g', '20g', '22g', ''], (g: string) => {
                Text(g === '' ? '不印' : g)
                  .fontSize(11.5)
                  .fontColor(this.doseG === g ? this.t().onBrand : this.t().ink)
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .backgroundColor(this.doseG === g ? this.t().brand : this.t().field)
                  .borderRadius(10)
                  .onClick(() => { this.doseG = g; })
              })
            }.width('100%')

            Flex({ wrap: FlexWrap.Wrap }) {
              Text(this.includeAge ? '✓ 养豆天数' : '养豆天数')
                .fontSize(11.5)
                .fontColor(this.includeAge ? this.t().onBrand : this.t().ink)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .margin({ right: 6, bottom: 6 })
                .backgroundColor(this.includeAge ? this.t().brand : this.t().field)
                .borderRadius(12)
                .onClick(() => { this.includeAge = !this.includeAge; })

              Text(this.includeFreezeDate ? '✓ 冷冻日期' : '冷冻日期')
                .fontSize(11.5)
                .fontColor(this.includeFreezeDate ? this.t().onBrand : this.t().ink)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .margin({ right: 6, bottom: 6 })
                .backgroundColor(this.includeFreezeDate ? this.t().brand : this.t().field)
                .borderRadius(12)
                .onClick(() => { this.includeFreezeDate = !this.includeFreezeDate; })

              Text(this.includeProfile ? '✓ 推荐方案' : '推荐方案')
                .fontSize(11.5)
                .fontColor(this.includeProfile ? this.t().onBrand : this.t().ink)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .margin({ right: 6, bottom: 6 })
                .backgroundColor(this.includeProfile ? this.t().brand : this.t().field)
                .borderRadius(12)
                .onClick(() => { this.includeProfile = !this.includeProfile; })
            }.width('100%')

            Row({ space: 6 }) {
              Text('色带宽度').fontSize(12).fontColor(this.t().muted)
              Blank()
              ForEach([12, 9, 6], (w: number) => {
                Text(`${w}mm`)
                  .fontSize(11.5)
                  .fontColor(this.tapeWidthMm === w ? this.t().onBrand : this.t().ink)
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor(this.tapeWidthMm === w ? this.t().brand : this.t().field)
                  .borderRadius(10)
                  .onClick(() => { this.tapeWidthMm = w; })
              })
            }.width('100%')

            Row({ space: 6 }) {
              Text('打印份数').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text('−')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(28).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(7)
                .onClick(() => { this.copies = Math.max(1, this.copies - 1); })
              Text(`${this.copies} 张`)
                .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
                .width(56).textAlign(TextAlign.Center)
              Text('+')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                .width(28).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.t().field).borderRadius(7)
                .onClick(() => { this.copies = Math.min(10, this.copies + 1); })
            }.width('100%')

            Row({ space: 6 }) {
              Column({ space: 1 }) {
                Text('自动裁切').fontSize(12).fontColor(this.t().muted)
                Text(this.autoCut ? '打印完成自动送纸/裁切' : '省带连打，手动按裁纸键')
                  .fontSize(10.5).fontColor(this.t().faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.autoCut })
                .selectedColor(this.t().brand)
                .onChange((v: boolean) => { this.autoCut = v; })
            }.width('100%')
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)

          // 3. 已配对蓝牙打印机选择
          Column({ space: 8 }) {
            Row() {
              Text('蓝牙打印机（需先在系统蓝牙配对）').fontSize(12).fontColor(this.t().muted)
              Blank()
              Text('刷新设备')
                .fontSize(11.5).fontColor(this.t().brand)
                .onClick(() => this.refreshDevices())
            }.width('100%')

            if (this.devices.length > 0) {
              Column({ space: 6 }) {
                ForEach(this.visibleDevices(), (dev: PairedBtDevice) => {
                  Row({ space: 8 }) {
                    Text(dev.isBrother ? '🖨' : '•').fontSize(13)
                    Column({ space: 1 }) {
                      Text(dev.name).fontSize(13).fontWeight(this.selMac === dev.mac ? FontWeight.Bold : FontWeight.Normal)
                        .fontColor(this.selMac === dev.mac ? this.t().brand : this.t().ink)
                      Text(dev.mac).fontSize(10.5).fontColor(this.t().faint)
                    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                    if (this.selMac === dev.mac) {
                      Text('已选').fontSize(11).fontColor(this.t().brand)
                    }
                  }
                  .width('100%').padding(8)
                  .backgroundColor(this.selMac === dev.mac ? this.t().soft : this.t().field)
                  .border({ width: 1, color: this.selMac === dev.mac ? this.t().brand : this.t().line })
                  .borderRadius(10)
                  .onClick(() => { this.selMac = dev.mac; })
                }, (dev: PairedBtDevice) => `${dev.mac}_${this.selMac === dev.mac}`)

                if (this.hiddenBtCount() > 0) {
                  Text(this.showAllBt ? '收起其他蓝牙设备' : `显示其他已配对设备 (${this.hiddenBtCount()})`)
                    .fontSize(11).fontColor(this.t().muted)
                    .padding({ top: 2, bottom: 2 })
                    .onClick(() => { this.showAllBt = !this.showAllBt; })
                }
              }.width('100%')
            }

            if (this.statusHint !== '') {
              Text(this.statusHint).fontSize(11.5).fontColor(this.t().muted).lineHeight(16)
            }
          }
          .width('100%').padding(10)
          .backgroundColor(this.t().card)
          .border({ width: 1, color: this.t().line })
          .borderRadius(12)
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      Row({ space: 8 }) {
        Button(this.printing ? '打印中…' : `蓝牙打印 (${this.copies} 张)`)
          .height(40).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(20)
          .layoutWeight(1)
          .enabled(!this.printing && this.selMac !== '')
          .onClick(() => this.handlePrint())
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 14 })
      .backgroundColor(this.t().bg)
      .border({ width: { top: 1 }, color: this.t().line })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.t().bg)
  }
}

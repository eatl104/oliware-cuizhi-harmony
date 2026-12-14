/**
 * 设置半模态面板：包含主题切换、NAS 同步地址与可选口令（Authorization）、
 * 本地离线 JSON 备份导出/导入恢复、署名昵称以及关于说明。
 */
import { DEFAULT_SYNC_URL } from '../data/Repo';
import { THEME_LABELS, THEME_NAMES, Theme, themeOf } from '../model/Model';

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
export struct SettingsSheet {
  @Prop themeName: string = 'classic';
  @Prop syncing: boolean = false;
  @Prop syncStatusText: string = '';
  @Prop syncOk: boolean = false;
  @Prop appVersionName: string = '2.0';
  @Prop appVersionCode: number = 0;
  @Link syncUrl: string;
  @Link syncToken: string;
  @Link autoSync: boolean;
  @Link nickInput: string;

  onSelectTheme: (name: string) => void = () => {};
  onToggleAutoSync: (on: boolean) => void = () => {};
  onSyncNow: () => void = () => {};
  onExportBackup: () => void = () => {};
  onImportBackup: () => void = () => {};
  onSaveNickname: () => void = () => {};
  onClose: () => void = () => {};

  @State showAbout: boolean = false;
  @State backupBusy: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  build() {
    Column() {
      Row() {
        Text(this.showAbout ? '关于萃志' : '设置')
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        if (this.showAbout) {
          Text('‹ 返回设置').fontSize(13).fontColor(this.t().brand)
            .padding(6)
            .onClick(() => {
              this.showAbout = false;
            })
        } else {
          Text('关闭').fontSize(13).fontColor(this.t().brand)
            .padding(6)
            .onClick(() => this.onClose())
        }
      }
      .width('100%')
      .padding({ bottom: 8 })
      Divider().color(this.t().line)

      if (this.showAbout) {
        Scroll() {
          Column() {
            Text(`萃志 ${this.appVersionName} · 鸿蒙原生`).fontSize(13).fontColor(this.t().muted).margin({ top: 12 })
            if (this.appVersionCode > 0) {
              Text(`Build ${this.appVersionCode}`).fontSize(11).fontColor(this.t().faint).margin({ top: 3 })
            }
            Text('家用意式萃取记录。豆子档案、每杯参数、风味与五维品鉴都保存在手机上，并支持自动同步到家里的 NAS。')
              .fontSize(13).fontColor(this.t().ink).margin({ top: 12 }).lineHeight(20)
            Text('既支持通过 NAS 地址和 ETag 并发保护做多端同步，也支持在「设置 → 本地备份」导出/合并标准 JSON 文件，外出离线或换机都能随时备份恢复。')
              .fontSize(13).fontColor(this.t().ink).margin({ top: 8 }).lineHeight(20)
            Text('参数与品鉴为家用简化参考 · 非专业检测')
              .tinyText(this.t().faint).margin({ top: 16 })
          }
          .width('100%').alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1).scrollBar(BarState.Off)
      } else {
        Scroll() {
          Column() {
            Text('皮肤（同步切换系统状态栏）').tinyText(this.t().muted).margin({ top: 12, bottom: 6 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(THEME_NAMES, (n: string, i: number) => {
                Row() {
                  Row().width(10).height(10).borderRadius(5).backgroundColor(themeOf(n).brand)
                  Text(THEME_LABELS[i]).fontSize(12).fontColor(this.t().ink).margin({ left: 5 })
                }
                .padding({ left: 9, right: 9, top: 6, bottom: 6 })
                .backgroundColor(this.themeName === n ? this.t().soft : this.t().chip)
                .border({ width: 1, color: this.themeName === n ? this.t().brand : this.t().line })
                .borderRadius(14)
                .margin({ right: 6, bottom: 6 })
                .onClick(() => this.onSelectTheme(n))
              }, (n: string) => n)
            }
            .width('100%')

            Divider().color(this.t().line).margin({ top: 10, bottom: 10 })

            Text('NAS 同步').tinyText(this.t().muted)
            TextInput({ text: this.syncUrl, placeholder: DEFAULT_SYNC_URL })
              .height(38).fontSize(12.5)
              .backgroundColor(this.t().field).borderRadius(7)
              .margin({ top: 4 })
              .onChange((v: string) => {
                this.syncUrl = v;
              })
            TextInput({ text: this.syncToken, placeholder: '同步鉴权口令（局域网无密码可留空；支持 Bearer / Basic）' })
              .type(InputType.Password)
              .height(38).fontSize(12)
              .backgroundColor(this.t().field).borderRadius(7)
              .margin({ top: 6 })
              .onChange((v: string) => {
                this.syncToken = v;
              })
            Text('局域网默认直连 ksk 服务；若通过公网 HTTPS 反代访问，可填写鉴权口令。')
              .tinyText(this.t().faint).margin({ top: 4 })

            Row() {
              Text('自动同步').fontSize(13).fontColor(this.t().ink)
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.autoSync })
                .selectedColor(this.t().brand)
                .onChange((on: boolean) => this.onToggleAutoSync(on))
            }
            .width('100%').margin({ top: 8 })

            Row({ space: 8 }) {
              Button(this.syncing ? '同步中…' : '立即同步')
                .layoutWeight(1).height(38).fontSize(13)
                .fontColor('#FFFFFF').backgroundColor(this.t().brand).borderRadius(8)
                .enabled(!this.syncing)
                .onClick(() => this.onSyncNow())
              Button('测试连接')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .height(38)
                .enabled(!this.syncing)
                .onClick(() => this.onSyncNow())
            }
            .width('100%').margin({ top: 8 })

            Text(this.syncStatusText !== '' ? this.syncStatusText : '数据同时保存在本机，NAS 暂时连不上也不会丢。')
              .tinyText(this.syncOk ? this.t().ok : this.t().muted)
              .margin({ top: 6 })

            Divider().color(this.t().line).margin({ top: 12, bottom: 10 })

            Text('本地文件备份（离线导入 / 导出）').tinyText(this.t().muted)
            Row({ space: 8 }) {
              Button('导出 JSON 备份')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .layoutWeight(1).height(38)
                .onClick(() => this.onExportBackup())
              Button('从备份合并恢复')
                .softBtn(this.t().soft, this.t().ink, this.t().line)
                .layoutWeight(1).height(38)
                .onClick(() => this.onImportBackup())
            }
            .width('100%').margin({ top: 6 })
            Text('导出的 JSON 含豆卡与照片，与网页版和 NAS 数据格式一致；导入时按 ID 智能合并，不会冲掉更新的记录。')
              .tinyText(this.t().faint).margin({ top: 4 })

            Divider().color(this.t().line).margin({ top: 12, bottom: 10 })

            Text('昵称（卡片署名）').tinyText(this.t().muted)
            Row({ space: 6 }) {
              TextInput({ text: this.nickInput, placeholder: '如：白客' })
                .layoutWeight(1).height(36).fontSize(13)
                .backgroundColor(this.t().field).borderRadius(7)
                .onChange((v: string) => {
                  this.nickInput = v;
                })
              Button('保存')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .onClick(() => this.onSaveNickname())
            }
            .width('100%').margin({ top: 4 })

            Text('关于').tinyText(this.t().muted).margin({ top: 14 })
            Button('关于「萃志」')
              .softBtn(this.t().soft, this.t().muted, this.t().line)
              .width('100%').margin({ top: 4 })
              .onClick(() => {
                this.showAbout = true;
              })
            Blank().height(28)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 12, bottom: 12 })
    .backgroundColor(this.t().card)
  }
}

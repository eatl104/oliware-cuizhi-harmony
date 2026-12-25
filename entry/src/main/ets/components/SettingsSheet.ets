/**
 * 设置半模态面板：包含咖啡机直连与方案中文名称映射表管理、
 * AI 调参接口、NAS 同步、本地离线 JSON 备份导出/导入恢复、署名昵称以及关于说明。
 */
import { DEFAULT_SYNC_URL } from '../data/Repo';
import {
  fetchOliwareDiag, fetchOliwareMaintenance, fetchOliwareSteam,
  OliwareMaintenance, OliwareSteamState, resetOliwareMaintenance, setOliwareSteam
} from '../data/OliwareClient';
import { Theme, themeOf } from '../model/Model';
import { dispProfileName, PROFILE_ZH_MAP, sanitizeProfileAliases } from '../model/Logic';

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
  .borderRadius(20)
  .border({ width: 1, color: line })
}

interface AliasRow {
  raw: string;
  zh: string;
}

@Component
export struct SettingsSheet {
  @Prop themeName: string = 'obsidian';
  @Prop syncing: boolean = false;
  @Prop syncStatusText: string = '';
  @Prop syncOk: boolean = false;
  @Prop appVersionName: string = '2.0';
  @Prop appVersionCode: number = 0;
  @Prop profileAliases: Record<string, string> = {};
  @Prop knownProfiles: string[] = [];
  @Link syncUrl: string;
  @Link syncToken: string;
  @Link autoSync: boolean;
  @Link nickInput: string;
  @Link machineHost: string;
  @Link aiBaseUrl: string;
  @Link aiApiKey: string;
  @Link aiModel: string;

  onToggleAutoSync: (on: boolean) => void = () => {};
  onSyncNow: () => void = () => {};
  onSaveMachineHost: () => void = () => {};
  onDiscoverMachine: () => void = () => {};
  onSaveAiConfig: () => void = () => {};
  onSaveProfileAliases: (aliases: Record<string, string>) => void = () => {};
  onExportBackup: () => void = () => {};
  onImportBackup: () => void = () => {};
  onBackupMachine: () => void = () => {};
  onRestoreMachineProfiles: () => void = () => {};
  onSaveNickname: () => void = () => {};
  onToast: (msg: string) => void = () => {};
  onClose: () => void = () => {};

  @State subPage: string = 'main'; // 'main' | 'about' | 'aliases'
  @State aliasRows: AliasRow[] = [];
  @State newRawName: string = '';
  @State newZhName: string = '';
  @State diagBusy: boolean = false;
  @State diagText: string = '';
  @State steamWeekendAuto: boolean = false;
  @State steamBusy: boolean = false;
  @State maint: OliwareMaintenance | null = null;
  @State maintBusy: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private openAliasEditor(): void {
    const clean: Record<string, string> = sanitizeProfileAliases(this.profileAliases);
    const seen: Set<string> = new Set<string>();
    const rows: AliasRow[] = [];
    const addKey = (k: string): void => {
      const trimmed: string = (k || '').trim();
      if (trimmed === '' || seen.has(trimmed)) {
        return;
      }
      seen.add(trimmed);
      rows.push({ raw: trimmed, zh: clean[trimmed] || '' });
    };
    Object.keys(clean).forEach((k: string) => addKey(k));
    this.knownProfiles.forEach((k: string) => addKey(k));
    Object.keys(PROFILE_ZH_MAP).forEach((k: string) => addKey(k));
    this.aliasRows = rows;
    this.newRawName = '';
    this.newZhName = '';
    this.subPage = 'aliases';
  }

  private updateAliasRow(idx: number, zh: string): void {
    if (idx < 0 || idx >= this.aliasRows.length) {
      return;
    }
    const next: AliasRow[] = this.aliasRows.map((r: AliasRow, i: number): AliasRow => {
      return i === idx ? { raw: r.raw, zh: zh } : { raw: r.raw, zh: r.zh };
    });
    this.aliasRows = next;
  }

  private addAliasRow(): void {
    const raw: string = this.newRawName.trim();
    const zh: string = this.newZhName.trim();
    if (raw === '' || zh === '') {
      return;
    }
    const existsIdx: number = this.aliasRows.findIndex((r: AliasRow): boolean => r.raw === raw);
    if (existsIdx >= 0) {
      this.updateAliasRow(existsIdx, zh);
    } else {
      this.aliasRows = [{ raw: raw, zh: zh }, ...this.aliasRows];
    }
    this.newRawName = '';
    this.newZhName = '';
  }

  private saveAliases(): void {
    const out: Record<string, string> = {};
    this.aliasRows.forEach((r: AliasRow) => {
      const k: string = r.raw.trim();
      const v: string = r.zh.trim();
      if (k !== '' && v !== '') {
        out[k] = v;
      }
    });
    this.onSaveProfileAliases(sanitizeProfileAliases(out));
    this.subPage = 'main';
  }

  aboutToAppear(): void {
    if (this.machineHost.trim() !== '') {
      this.loadMachineControlState();
    }
  }

  private async loadMachineControlState(): Promise<void> {
    if (this.machineHost.trim() === '') {
      return;
    }
    this.maintBusy = true;
    const steamRes: OliwareSteamState | null = await fetchOliwareSteam(this.machineHost);
    if (steamRes !== null) {
      this.steamWeekendAuto = steamRes.weekendAuto;
    }
    const maintRes: OliwareMaintenance | null = await fetchOliwareMaintenance(this.machineHost);
    if (maintRes !== null) {
      this.maint = maintRes;
    }
    this.maintBusy = false;
  }

  private async handleToggleWeekendSteam(on: boolean): Promise<void> {
    if (this.steamBusy || this.machineHost.trim() === '') {
      return;
    }
    const prev: boolean = this.steamWeekendAuto;
    this.steamWeekendAuto = on;
    this.steamBusy = true;
    const ok: boolean = await setOliwareSteam(this.machineHost, { weekendAuto: on });
    this.steamBusy = false;
    if (ok) {
      this.onToast(on ? '已开启周末自动启蒸汽' : '已关闭周末自动启蒸汽');
    } else {
      this.steamWeekendAuto = prev;
      this.onToast('设置蒸汽策略失败，请确认咖啡机在线');
    }
  }

  private confirmResetMaint(target: string, label: string): void {
    if (this.maintBusy || this.machineHost.trim() === '') {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: `确认重置「${label}」计数？`,
      message: `将把咖啡机内 NVS 保存的${label}基线更新为当前累计杯数，重置后距上次${label}将归零。`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '确认重置',
        fontColor: this.t().danger,
        action: () => {
          this.handleResetMaint(target, label);
        }
      }
    });
  }

  private async handleResetMaint(target: string, label: string): Promise<void> {
    if (this.maintBusy || this.machineHost.trim() === '') {
      return;
    }
    this.maintBusy = true;
    const res: OliwareMaintenance | null = await resetOliwareMaintenance(this.machineHost, target);
    this.maintBusy = false;
    if (res !== null) {
      this.maint = res;
      this.onToast(`已重置「${label}」计数`);
    } else {
      this.onToast(`重置${label}计数失败，请确认咖啡机在线`);
    }
  }

  private async handleLoadDiag(): Promise<void> {
    if (this.diagBusy || this.machineHost.trim() === '') {
      return;
    }
    this.diagBusy = true;
    const res: string = await fetchOliwareDiag(this.machineHost);
    this.diagBusy = false;
    this.diagText = res !== '' ? res : '读取诊断失败：请确认咖啡机在线且与手机在同一局域网';
  }

  private headerTitle(): string {
    if (this.subPage === 'about') return '关于萃志';
    if (this.subPage === 'aliases') return '方案中文名称映射表';
    return '设置';
  }

  build() {
    Column() {
      Row() {
        Text(this.headerTitle())
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
        Blank()
        if (this.subPage !== 'main') {
          Text('‹ 返回设置').fontSize(13).fontColor(this.t().brand)
            .padding(6)
            .onClick(() => {
              this.subPage = 'main';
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

      if (this.subPage === 'about') {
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
      } else if (this.subPage === 'aliases') {
        Column() {
          Text('自定义咖啡机英文方案名对应的中文显示名（留空则使用内置默认翻译；与网页版自动互通）。')
            .tinyText(this.t().muted).margin({ top: 10, bottom: 8 })

          Row({ space: 6 }) {
            TextInput({ text: this.newRawName, placeholder: '原始英文方案名' })
              .layoutWeight(1).height(36).fontSize(12.5).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(8)
              .onChange((v: string) => { this.newRawName = v; })
            TextInput({ text: this.newZhName, placeholder: '中文显示名' })
              .layoutWeight(1).height(36).fontSize(12.5).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(8)
              .onChange((v: string) => { this.newZhName = v; })
            Button('添加')
              .softBtn(this.t().soft, this.t().brand, this.t().line)
              .height(36)
              .onClick(() => this.addAliasRow())
          }
          .width('100%').margin({ bottom: 10 })

          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.aliasRows, (row: AliasRow, idx: number) => {
                Row({ space: 8 }) {
                  Column() {
                    Text(row.raw).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`默认：${dispProfileName(row.raw)}`).tinyText(this.t().faint)
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start)

                  TextInput({ text: row.zh, placeholder: dispProfileName(row.raw) })
                    .layoutWeight(1.1).height(34).fontSize(12.5).fontColor(this.t().ink)
                    .backgroundColor(this.t().field).borderRadius(7)
                    .onChange((v: string) => this.updateAliasRow(idx, v))
                }
                .width('100%')
                .padding(8)
                .backgroundColor(this.t().soft)
                .border({ width: 1, color: this.t().line })
                .borderRadius(9)
              }, (row: AliasRow) => `al-${row.raw}`)
              Blank().height(12)
            }
            .width('100%')
          }
          .layoutWeight(1).scrollBar(BarState.Off)

          Button('保存映射表')
            .width('100%').height(40).fontSize(13.5).fontWeight(FontWeight.Bold)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
            .margin({ top: 10, bottom: 6 })
            .onClick(() => this.saveAliases())
        }
        .width('100%').layoutWeight(1)
      } else {
        Scroll() {
          Column() {
            Text('咖啡机实时直连（WebSocket）').tinyText(this.t().muted).margin({ top: 12 })
            Row({ space: 6 }) {
              TextInput({ text: this.machineHost, placeholder: '如 oliware.local:8080（留空关闭）' })
                .layoutWeight(1).height(38).fontSize(12.5).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .onChange((v: string) => {
                  this.machineHost = v;
                })
              Button('搜索')
                .softBtn(this.t().okbg, this.t().ok, this.t().line)
                .height(38)
                .onClick(() => this.onDiscoverMachine())
              Button('保存')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .height(38)
                .onClick(() => this.onSaveMachineHost())
            }
            .width('100%').margin({ top: 4 })
            Text('连接刷入 WS 遥测固件的咖啡机，自动实时显示并记录温度、压力与流量曲线。')
              .tinyText(this.t().faint).margin({ top: 4 })

            Row({ space: 8 }) {
              Button(`方案名称映射（${Object.keys(sanitizeProfileAliases(this.profileAliases)).length}）`)
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .layoutWeight(1).height(38)
                .onClick(() => this.openAliasEditor())
              if (this.machineHost.trim() !== '') {
                Button(this.diagBusy ? '读取中…' : '设备诊断')
                  .softBtn(this.t().soft, this.t().ink, this.t().line)
                  .height(38)
                  .enabled(!this.diagBusy)
                  .onClick(() => this.handleLoadDiag())
              }
            }
            .width('100%').margin({ top: 8 })

            if (this.machineHost.trim() !== '') {
              Column({ space: 6 }) {
                Row() {
                  Column({ space: 2 }) {
                    Text('周末自动启蒸汽').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
                    Text('开启后周六/周日开机自动启蒸汽，工作日默认关闭省电降热')
                      .tinyText(this.t().faint)
                  }
                  .alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.steamWeekendAuto })
                    .selectedColor(this.t().brand)
                    .enabled(!this.steamBusy)
                    .onChange((on: boolean) => {
                      if (on !== this.steamWeekendAuto) {
                        this.handleToggleWeekendSteam(on);
                      }
                    })
                }
                .width('100%')
              }
              .width('100%').padding(10)
              .backgroundColor(this.t().soft)
              .border({ width: 1, color: this.t().line })
              .borderRadius(9).margin({ top: 8 })

              Column({ space: 8 }) {
                Row() {
                  Text('耗材与保养计数').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.t().ink)
                  if (this.maint !== null) {
                    Text(` · 原厂累计 ${this.maint.totalShots} 杯`)
                      .fontSize(11.5).fontColor(this.t().brand)
                  }
                  Blank()
                  Text(this.maintBusy ? '读取中…' : '刷新')
                    .fontSize(11.5).fontColor(this.t().brand)
                    .onClick(() => this.loadMachineControlState())
                }
                .width('100%')

                if (this.maint !== null) {
                  Row({ space: 6 }) {
                    Column({ space: 4 }) {
                      Text('距上次反冲洗').tinyText(this.t().muted)
                      Text(`${this.maint.sinceBackflush} 杯`)
                        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                      Text('重置').fontSize(11).fontColor(this.t().brand)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .backgroundColor(this.t().soft).borderRadius(10)
                        .onClick(() => this.confirmResetMaint('backflush', '反冲洗'))
                    }
                    .layoutWeight(1).padding(8).backgroundColor(this.t().field).borderRadius(8)

                    Column({ space: 4 }) {
                      Text('距上次除垢').tinyText(this.t().muted)
                      Text(`${this.maint.sinceDescale} 杯`)
                        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                      Text('重置').fontSize(11).fontColor(this.t().brand)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .backgroundColor(this.t().soft).borderRadius(10)
                        .onClick(() => this.confirmResetMaint('descale', '除垢'))
                    }
                    .layoutWeight(1).padding(8).backgroundColor(this.t().field).borderRadius(8)

                    Column({ space: 4 }) {
                      Text('距上次换滤芯').tinyText(this.t().muted)
                      Text(`${this.maint.sinceFilter} 杯`)
                        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.t().ink)
                      Text('重置').fontSize(11).fontColor(this.t().brand)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .backgroundColor(this.t().soft).borderRadius(10)
                        .onClick(() => this.confirmResetMaint('filter', '滤芯'))
                    }
                    .layoutWeight(1).padding(8).backgroundColor(this.t().field).borderRadius(8)
                  }
                  .width('100%')
                } else {
                  Text('点击右上角「刷新」读取咖啡机累计杯数与保养计数。').tinyText(this.t().faint)
                }
                Text('累计杯数读取机内原厂计数（/o1y/shot_next.bin），保养基线存机内 NVS。')
                  .tinyText(this.t().faint)
              }
              .width('100%').padding(10)
              .backgroundColor(this.t().soft)
              .border({ width: 1, color: this.t().line })
              .borderRadius(9).margin({ top: 8 })
            }

            if (this.diagText !== '') {
              Column({ space: 6 }) {
                Row() {
                  Text('设备诊断 (/api/diag)').tinyText(this.t().muted)
                  Blank()
                  Text('收起').fontSize(11.5).fontColor(this.t().brand)
                    .onClick(() => { this.diagText = ''; })
                }.width('100%')
                Text(this.diagText)
                  .fontSize(11).fontColor(this.t().ink).lineHeight(15)
                  .copyOption(CopyOptions.InApp)
                  .width('100%')
              }
              .width('100%').padding(9)
              .backgroundColor(this.t().field)
              .border({ width: 1, color: this.t().line })
              .borderRadius(8).margin({ top: 8 })
            }

            Divider().color(this.t().line).margin({ top: 12, bottom: 10 })

            Text('AI 调参分析（OpenAI 兼容接口 · 选填）').tinyText(this.t().muted)
            TextInput({ text: this.aiBaseUrl, placeholder: '接口地址，如 https://api.deepseek.com/v1' })
              .height(36).fontSize(12).fontColor(this.t().ink).backgroundColor(this.t().field).borderRadius(7).margin({ top: 4 })
              .onChange((v: string) => { this.aiBaseUrl = v; })
            if (this.aiBaseUrl.trim().startsWith('http://')) {
              Text('当前为明文 HTTP：API Key 与记录内容会以明文发往该地址，仅建议本地 / 局域网使用。')
                .tinyText(this.t().warn).margin({ top: 4 })
            }
            Row({ space: 6 }) {
              TextInput({ text: this.aiApiKey, placeholder: 'API Key（选填，本地/免鉴权接口可留空）' })
                .type(InputType.Password)
                .layoutWeight(1).height(36).fontSize(12).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .onChange((v: string) => { this.aiApiKey = v; })
              TextInput({ text: this.aiModel, placeholder: '模型名 如 deepseek-chat' })
                .width(126).height(36).fontSize(12).fontColor(this.t().ink)
                .backgroundColor(this.t().field).borderRadius(7)
                .onChange((v: string) => { this.aiModel = v; })
            }
            .width('100%').margin({ top: 6 })
            Row({ space: 8 }) {
              Button('保存 AI 配置')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .layoutWeight(1).height(36)
                .onClick(() => this.onSaveAiConfig())
            }
            .width('100%').margin({ top: 6 })
            Text('不填也可在记录详情页点「复制给 AI」粘贴到任意聊天助手；填好后可直接在 App 内出调参建议。')
              .tinyText(this.t().faint).margin({ top: 4 })

            Divider().color(this.t().line).margin({ top: 12, bottom: 10 })

            Text('NAS 同步').tinyText(this.t().muted)
            TextInput({ text: this.syncUrl, placeholder: DEFAULT_SYNC_URL })
              .height(38).fontSize(12.5).fontColor(this.t().ink)
              .backgroundColor(this.t().field).borderRadius(7)
              .margin({ top: 4 })
              .onChange((v: string) => {
                this.syncUrl = v;
              })
            TextInput({ text: this.syncToken, placeholder: '同步鉴权口令（局域网无密码可留空；支持 Bearer / Basic）' })
              .type(InputType.Password)
              .height(38).fontSize(12).fontColor(this.t().ink)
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
                .layoutWeight(1).height(38).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(8)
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
            Text('导出的 JSON 含豆卡、照片与方案映射表，与网页版和 NAS 数据格式一致；导入时按 ID 智能合并。')
              .tinyText(this.t().faint).margin({ top: 4 })

            if (this.machineHost.trim() !== '') {
              Row({ space: 8 }) {
                Button('备份方案与历史 (.bin)')
                  .softBtn(this.t().soft, this.t().brand, this.t().line)
                  .layoutWeight(1).height(38)
                  .onClick(() => this.onBackupMachine())
                Button('恢复方案库 (.bin)')
                  .softBtn(this.t().soft, this.t().ink, this.t().line)
                  .layoutWeight(1).height(38)
                  .onClick(() => {
                    this.getUIContext().showAlertDialog({
                      title: '确认覆盖机内方案库？',
                      message: '恢复操作会用备份文件中的方案覆盖当前咖啡机里的全部方案（需机器处于待机态），建议先做好备份。',
                      autoCancel: true,
                      primaryButton: { value: '取消', action: () => {} },
                      secondaryButton: {
                        value: '继续选择文件',
                        fontColor: this.t().danger,
                        action: () => this.onRestoreMachineProfiles()
                      }
                    });
                  })
              }
              .width('100%').margin({ top: 8 })
              Text('支持只读导出机内 profiles.bin 与历史萃取，或将备份的 .bin / JSON 方案库一键写回待机中的咖啡机。')
                .tinyText(this.t().faint).margin({ top: 4 })
            }

            Divider().color(this.t().line).margin({ top: 12, bottom: 10 })

            Text('昵称（卡片署名）').tinyText(this.t().muted)
            Row({ space: 6 }) {
              TextInput({ text: this.nickInput, placeholder: '如：白客' })
                .layoutWeight(1).height(36).fontSize(13).fontColor(this.t().ink)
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
                this.subPage = 'about';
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

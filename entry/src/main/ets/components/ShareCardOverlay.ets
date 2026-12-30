/**
 * 萃取详情分享长图卡片组件：
 * - 支持一键截图存系统相册、单条分享 JSON/文字摘要复制与导出、屏幕曲线重识别与 AI 调参诊断；
 * - 完整适配曜石金深色主题与浅色主题，显示翻译后的方案中文名。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences, uniformTypeDescriptor as utd } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { savePixelMapToAlbum, scanShotDataUri } from '../data/ImageUtil';
import { AiAnalysisResult, AiMessage, requestAiChatStream } from '../data/AiClient';
import { parseOliwareProfileJson } from '../data/OliwareClient';
import { Bean, ScreenProfile, Sensory, Shot, Taster, Theme, themeOf } from '../model/Model';
import {
  analyzeScreenProfile, buildAiBrewPrompt, buildShotShareText, buildSingleShotExport,
  copyScreenProfile, CurveAnalytics, derive, iso, preShort, segBrief, sensoryStr,
  shotBeanAge, shotProfileLabel, shotRow, SingleShotExportDoc, starStr
} from '../model/Logic';
import { ScreenProfileSection } from './CurveCharts';

const TAG: string = 'CuizhiShareCard';
const AI_QUICK_FOLLOWUPS: string[] = ['怎么提甜？', '酸感偏重怎么调？', '太苦/涩怎么调？', '重新给一版方案JSON'];

interface AiChatTurn {
  role: string;
  text: string;
  display?: string;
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
export struct ShareCardOverlay {
  @Prop shot: Shot = {
    id: '', createdAt: '', schema: '', beanId: '', presetId: 'kd360x',
    dose: '', grind: '', temp: '', yield: '', time: '', mode: '恒压',
    pressure: '', curve: '', pre: '', ramp: '', rpm: '', grindNote: '',
    misc: '', segs: [], segKind: 'pressure', opMode: '预设分段',
    taste: [], star: 0, sensory: { acidity: 0, sweetness: 0, body: 0, aftertaste: 0, bitterness: 0 },
    defects: [], note: '', tasters: [], machine: { espresso: '', grinder: '' },
    beanAge: 0, updatedAt: 0
  };
  @Prop beanName: string = '已删除豆子';
  @Prop beanRoast: string = '—';
  @Prop beanRoastDate: string = '';
  @Prop nickname: string = '';
  @Prop themeName: string = 'obsidian';
  @Prop isWide: boolean = false;
  @Prop chartWidth: number = 300;
  @Prop compareProfile: ScreenProfile | null = null;
  @Prop compareLabel: string = '';
  @Prop aiBaseUrl: string = '';
  @Prop aiApiKey: string = '';
  @Prop aiModel: string = '';
  @Prop profileAliases: Record<string, string> = {};

  getBeanObj: () => Bean | null = (): Bean | null => null;
  getSameBeanShots: () => Shot[] = (): Shot[] => [];
  onClose: () => void = () => {};
  onPreviewPhoto: (photoUri: string) => void = () => {};
  onProfileUpdated: (shotId: string, profile: ScreenProfile) => void = () => {};
  onAppendNote: (shotId: string, extraText: string) => void = () => {};
  onExportSingleShot: (shot: Shot) => void = () => {};
  onApplyAiProfile: (jsonText: string) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State scanBusy: boolean = false;
  @State shareBusy: boolean = false;
  @State aiBusy: boolean = false;
  @State aiResultText: string = '';
  @State aiTurns: AiChatTurn[] = [];
  @State aiFollowupInput: string = '';
  @State aiPanelOpen: boolean = false;

  private t(): Theme {
    return themeOf(this.themeName);
  }

  private isDarkTheme(): boolean {
    return this.themeName === 'obsidian' || this.themeName === 'dark';
  }

  private beanAge(): number {
    return shotBeanAge(this.getBeanObj(), this.shot);
  }

  private hasSensory(s: Sensory | null): boolean {
    if (s === null) {
      return false;
    }
    return s.acidity + s.sweetness + s.body + s.aftertaste + s.bitterness > 0;
  }

  private profileTitle(): string {
    return shotProfileLabel(this.shot, this.profileAliases);
  }

  private curveHighlightText(): string {
    if (this.shot.screenProfile === undefined) {
      return '—';
    }
    const cs: CurveAnalytics = analyzeScreenProfile(this.shot.screenProfile);
    const drip: string = cs.firstDripSec >= 0 ? `${cs.firstDripSec.toFixed(1)}s` : '—';
    return `${drip} · ${this.shot.screenProfile.pressureMax.toFixed(1)} bar`;
  }

  private curveFlowQualityText(): string {
    if (this.shot.screenProfile === undefined) {
      return '—';
    }
    const cs: CurveAnalytics = analyzeScreenProfile(this.shot.screenProfile);
    const flowStr: string = cs.hasLiquidFlow ? `${cs.avgLiquidFlow.toFixed(1)} g/s` : `${this.shot.screenProfile.flowMax.toFixed(1)} ml/s`;
    return cs.channelingMs >= 0 ? `${flowStr} · 疑似通道` : `${flowStr} · 稳定`;
  }

  private copyPlainText(text: string): boolean {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setDataSync(data);
      return true;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'copy text failed: %{public}s', JSON.stringify(e));
      return false;
    }
  }

  private handleCopyShareJson(): void {
    const payload: SingleShotExportDoc = buildSingleShotExport(
      this.shot, this.getBeanObj(), this.shot.machine, this.profileAliases
    );
    if (this.copyPlainText(JSON.stringify(payload))) {
      this.onToast('已复制单条分享 JSON（可在网页版或另一台手机直接导入）');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private handleCopyShareText(): void {
    const text: string = buildShotShareText(this.shot, this.getBeanObj(), this.profileAliases);
    if (this.copyPlainText(text)) {
      this.onToast('已复制文字摘要，可直接发微信/社群');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private async handleSaveAlbum(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let pm: image.PixelMap | null = null;
    try {
      pm = await this.getUIContext().getComponentSnapshot().get('shareCard');
      const msg: string = await savePixelMapToAlbum(ctx, pm, iso(new Date(this.shot.createdAt)));
      this.onToast(msg);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '卡片截图失败 code=%{public}d msg=%{public}s', err.code, err.message);
      this.onToast('生成卡片失败，请稍后再试');
    } finally {
      if (pm !== null) {
        pm.release();
      }
    }
  }

  private async handleRescan(): Promise<void> {
    if (this.scanBusy || !this.shot.photo) {
      return;
    }
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.scanBusy = true;
    try {
      const out = await scanShotDataUri(ctx, this.shot.photo || '');
      if (out.profile === null) {
        this.onToast(out.message);
        return;
      }
      const clean: ScreenProfile | undefined = copyScreenProfile(out.profile);
      if (clean !== undefined) {
        this.onProfileUpdated(this.shot.id, clean);
      }
      this.onToast(out.message);
    } finally {
      this.scanBusy = false;
    }
  }

  private async handleShareTextToGemini(includeEval: boolean = false): Promise<void> {
    if (this.shareBusy) {
      return;
    }
    this.shareBusy = true;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const shareText: string = includeEval && this.aiTurns.length > 0
      ? this.buildAiEvaluationExport()
      : buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
    this.copyPlainText(shareText);
    try {
      const data: systemShare.SharedData = new systemShare.SharedData({
        utd: utd.UniformDataType.PLAIN_TEXT,
        content: shareText,
        title: `豆迹调参 · ${this.beanName}`,
        description: `${this.shot.dose || '—'}g → ${this.shot.yield || '—'}g · ${this.shot.time || '—'}s`
      });
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      await controller.show(ctx, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      });
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, '系统分享文本失败 code=%{public}d msg=%{public}s', err.code, err.message);
      this.onToast('拉起系统分享失败，已复制完整提示词到剪贴板');
    } finally {
      this.shareBusy = false;
    }
  }

  private handleCopyForAi(): void {
    const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
    if (this.copyPlainText(prompt)) {
      this.onToast('已复制完整诊断提示词，去粘贴给 DeepSeek / 豆包 / Gemini 即可');
    } else {
      this.onToast('复制到剪贴板失败');
    }
  }

  private closed: boolean = false;

  aboutToAppear(): void {
    this.closed = false;
    this.loadAiHistory();
  }

  aboutToDisappear(): void {
    this.closed = true;
  }

  private async loadAiHistory(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, 'cuizhi_ai_history');
      const raw: string = String(await pref.get('history', '{}'));
      const map: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      const v: Object | undefined = map[this.shot.id];
      if (this.closed || this.aiTurns.length > 0) {
        return;
      }
      if (Array.isArray(v)) {
        const loaded: AiChatTurn[] = [];
        for (let i: number = 0; i < v.length && loaded.length < 16; i++) {
          const item: Object = v[i] as Object;
          if (item !== null && typeof item === 'object') {
            const turn: AiChatTurn = item as AiChatTurn;
            if ((turn.role === 'user' || turn.role === 'assistant') && typeof turn.text === 'string' && turn.text !== '') {
              loaded.push({ role: turn.role, text: turn.text, display: typeof turn.display === 'string' ? turn.display : undefined });
            }
          }
        }
        if (loaded.length > 0) {
          this.aiTurns = loaded;
          this.aiResultText = this.latestAssistantText();
        }
      } else if (typeof v === 'string' && v !== '') {
        this.aiTurns = [{ role: 'assistant', text: v }];
        this.aiResultText = v;
      }
    } catch (_e) {
      // ignore
    }
  }

  private async saveAiHistory(turns: AiChatTurn[]): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const pref: preferences.Preferences = await preferences.getPreferences(ctx, 'cuizhi_ai_history');
      const raw: string = String(await pref.get('history', '{}'));
      let map: Record<string, Object> = {};
      try {
        map = JSON.parse(raw) as Record<string, Object>;
      } catch (_e) {
        map = {};
      }
      const keys: string[] = Object.keys(map);
      const next: Record<string, Object> = {};
      const skipFirst: boolean = keys.length >= 20 && !keys.includes(this.shot.id);
      for (let i: number = 0; i < keys.length; i++) {
        if (skipFirst && i === 0) {
          continue;
        }
        if (keys[i] !== this.shot.id) {
          next[keys[i]] = map[keys[i]];
        }
      }
      if (turns.length > 0) {
        const trimmed: AiChatTurn[] = [];
        const startIdx: number = Math.max(0, turns.length - 12);
        for (let i: number = startIdx; i < turns.length; i++) {
          const t: AiChatTurn = turns[i];
          if (t.text.trim() !== '') {
            trimmed.push({
              role: t.role,
              text: t.text.slice(0, 8000),
              display: t.display
            });
          }
        }
        if (trimmed.length > 0) {
          next[this.shot.id] = trimmed;
        }
      }
      await pref.put('history', JSON.stringify(next));
      await pref.flush();
    } catch (_e) {
      // ignore
    }
  }

  private latestAssistantText(): string {
    for (let i: number = this.aiTurns.length - 1; i >= 0; i--) {
      if (this.aiTurns[i].role === 'assistant' && this.aiTurns[i].text.trim() !== '') {
        return this.aiTurns[i].text.trim();
      }
    }
    return this.aiResultText.trim();
  }

  private buildApiMessages(turns: AiChatTurn[]): AiMessage[] {
    const msgs: AiMessage[] = [];
    // 若历史仅保留了旧版单轮 assistant 文本，自动补入本杯数据作为首轮 user 上下文
    if (turns.length > 0 && turns[0].role === 'assistant') {
      msgs.push({ role: 'user', content: buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots()) });
    }
    for (let i: number = 0; i < turns.length; i++) {
      const t: AiChatTurn = turns[i];
      if (t.text.trim() !== '') {
        msgs.push({ role: t.role, content: t.text });
      }
    }
    return msgs;
  }

  private async streamTurns(baseTurns: AiChatTurn[]): Promise<void> {
    this.aiBusy = true;
    this.aiPanelOpen = true;
    const reqMessages: AiMessage[] = this.buildApiMessages(baseTurns);
    const working: AiChatTurn[] = baseTurns.slice();
    const replyIdx: number = working.length;
    working.push({ role: 'assistant', text: '思考中…' });
    this.aiTurns = working;

    const res: AiAnalysisResult = await requestAiChatStream(
      this.aiBaseUrl, this.aiApiKey, this.aiModel, reqMessages, (full: string) => {
        if (!this.closed) {
          const next: AiChatTurn[] = this.aiTurns.slice();
          if (replyIdx < next.length) {
            next[replyIdx] = { role: 'assistant', text: full };
            this.aiTurns = next;
          }
          this.aiResultText = full;
        }
      });

    if (this.closed) {
      if (res.ok && res.text.trim() !== '') {
        const doneTurns: AiChatTurn[] = baseTurns.slice();
        doneTurns.push({ role: 'assistant', text: res.text.trim() });
        this.saveAiHistory(doneTurns);
      }
      return;
    }
    this.aiBusy = false;
    if (!res.ok) {
      this.aiTurns = baseTurns.slice();
      this.aiResultText = this.latestAssistantText();
      this.onToast(res.error);
      return;
    }
    const finalText: string = res.text.trim();
    const committed: AiChatTurn[] = baseTurns.slice();
    committed.push({ role: 'assistant', text: finalText });
    this.aiTurns = committed;
    this.aiResultText = finalText;
    this.saveAiHistory(committed);
  }

  private handleSmartTuneClick(): void {
    if (this.aiBusy) {
      return;
    }
    if (this.aiTurns.length > 0) {
      this.aiPanelOpen = !this.aiPanelOpen;
      return;
    }
    this.handleRunAiAnalysis();
  }

  private formatAiReplyText(raw: string): string {
    // 隐藏冗长的 ```json 方案代码块（已在「应用到调参」与「导出评估」中完整保留）
    let cleaned: string = raw;
    let codeStart: number = cleaned.indexOf('```');
    while (codeStart >= 0) {
      const codeEnd: number = cleaned.indexOf('```', codeStart + 3);
      if (codeEnd < 0) {
        break;
      }
      const block: string = cleaned.substring(codeStart + 3, codeEnd).trim();
      const lower: string = block.toLowerCase();
      if (lower.startsWith('json') || block.startsWith('{')) {
        cleaned = cleaned.substring(0, codeStart).trimEnd() + '\n\n[已附建议方案 JSON · 点上方「应用到调参」可直接载入]\n' + cleaned.substring(codeEnd + 3).trimStart();
      } else {
        break;
      }
      codeStart = cleaned.indexOf('```');
    }
    return cleaned.split('**').join('').trim();
  }

  private async handleRunAiAnalysis(): Promise<void> {
    if (this.aiBusy) {
      return;
    }
    if (this.aiBaseUrl.trim() === '') {
      const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
      if (this.copyPlainText(prompt)) {
        this.onToast('未配置 AI 接口地址，已自动复制提示词到剪贴板（也可在设置填写接口直出）');
      } else {
        this.onToast('请先在设置页填写 AI 接口地址');
      }
      return;
    }
    const prompt: string = buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots());
    const initTurns: AiChatTurn[] = [{ role: 'user', text: prompt, display: '已发送本杯萃取参数、曲线指标与同豆历史' }];
    await this.streamTurns(initTurns);
  }

  private async handleSendFollowup(presetText: string = ''): Promise<void> {
    if (this.aiBusy) {
      return;
    }
    const q: string = (presetText !== '' ? presetText : this.aiFollowupInput).trim();
    if (q === '') {
      return;
    }
    if (this.aiBaseUrl.trim() === '') {
      this.onToast('请先在设置页填写 AI 接口地址');
      return;
    }
    this.aiFollowupInput = '';
    const base: AiChatTurn[] = this.aiTurns.slice();
    if (base.length === 0) {
      base.push({
        role: 'user',
        text: buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots()),
        display: '已发送本杯萃取参数、曲线指标与同豆历史'
      });
    }
    base.push({ role: 'user', text: q });
    await this.streamTurns(base);
  }

  private handleClearAiChat(): void {
    if (this.aiBusy) {
      return;
    }
    this.aiTurns = [];
    this.aiResultText = '';
    this.aiFollowupInput = '';
    this.saveAiHistory([]);
    this.onToast('已清空本杯 AI 对话');
  }

  private extractJsonFromText(text: string): string {
    let start: number = text.indexOf('```');
    while (start >= 0) {
      const end: number = text.indexOf('```', start + 3);
      if (end < 0) {
        break;
      }
      let block: string = text.substring(start + 3, end).trim();
      if (block.toLowerCase().startsWith('json')) {
        block = block.substring(4).trim();
      }
      if (block.startsWith('{') && parseOliwareProfileJson(block) !== null) {
        return block;
      }
      start = text.indexOf('```', end + 3);
    }
    const trimmed: string = text.trim();
    if (trimmed.startsWith('{') && parseOliwareProfileJson(trimmed) !== null) {
      return trimmed;
    }
    return '';
  }

  private extractProfileJson(): string {
    for (let i: number = this.aiTurns.length - 1; i >= 0; i--) {
      if (this.aiTurns[i].role === 'assistant') {
        const hit: string = this.extractJsonFromText(this.aiTurns[i].text);
        if (hit !== '') {
          return hit;
        }
      }
    }
    return this.extractJsonFromText(this.aiResultText);
  }

  private buildAiEvaluationExport(): string {
    const lines: string[] = [];
    const dateStr: string = iso(new Date(this.shot.createdAt || Date.now()));
    lines.push(`# 豆迹智能调参复核报告（${this.beanName} · ${dateStr}）`);
    if (this.aiModel.trim() !== '') {
      lines.push(`- 原评估模型：${this.aiModel.trim()}`);
    }
    lines.push('');
    lines.push('## 一、本杯萃取数据与历史参考');
    lines.push(buildAiBrewPrompt(this.getBeanObj(), this.shot, this.getSameBeanShots()));
    lines.push('');
    lines.push('## 二、智能调参对话记录');
    let roundIdx: number = 0;
    for (let i: number = 0; i < this.aiTurns.length; i++) {
      const t: AiChatTurn = this.aiTurns[i];
      if (t.role === 'user') {
        roundIdx++;
        if (i === 0 && t.display !== undefined && t.display !== '') {
          lines.push(`### 第 ${roundIdx} 轮 · 初始诊断请求`);
          lines.push('（已附本杯完整萃取数据，见上方第一节）');
        } else {
          lines.push(`### 第 ${roundIdx} 轮 · 咖啡师追问`);
          lines.push(t.text);
        }
      } else {
        if (roundIdx === 0) {
          roundIdx = 1;
        }
        lines.push(`### 第 ${roundIdx} 轮 · 模型回复`);
        lines.push(t.text);
      }
      lines.push('');
    }
    lines.push('## 三、请作为第二位资深萃取专家复核评估');
    lines.push('1. 评估上述模型的诊断归因（过萃/欠萃/通道/养豆/粉液比/EY%）是否准确；');
    lines.push('2. 指出其中可能存在的盲点、参数冲突或风险；');
    lines.push('3. 给出你的最终调参建议，并按 `oliware-profile/1` JSON 格式附一版优化后的方案代码块。');
    return lines.join('\n');
  }

  private async exportAiEvaluationFile(mdText: string): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSaveOptions();
      const safeBean: string = (this.beanName || 'shot').replace(/[^\w\u4e00-\u9fa5-]+/g, '_').slice(0, 18);
      const dateStr: string = iso(new Date(this.shot.createdAt || Date.now()));
      opts.newFileNames = [`cuizhi-ai-eval-${safeBean}-${dateStr}.md`];
      const uris: string[] = await docPicker.save(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, mdText);
      } finally {
        fs.closeSync(file);
      }
      this.onToast('已导出复核报告 (.md)，可发给其他大模型评估');
    } catch (e) {
      hilog.warn(0x0C0F, TAG, 'exportAiEvaluationFile failed: %{public}s', JSON.stringify(e));
      this.onToast('导出文件失败，已建议直接复制文本');
    }
  }

  private handleExportForOtherAi(): void {
    const mdText: string = this.buildAiEvaluationExport();
    this.getUIContext().showActionSheet({
      title: '导出给其他大模型评估',
      message: '包含本杯完整萃取参数、曲线指标与全部多轮调参对话记录，方便交给其他大模型做交叉复核。',
      autoCancel: true,
      sheets: [
        {
          title: '分享给 Gemini 复核（自动复制 + 拉起分享）',
          action: () => {
            this.handleShareTextToGemini(true);
          }
        },
        {
          title: '复制完整评估文本（直接粘贴）',
          action: () => {
            if (this.copyPlainText(mdText)) {
              this.onToast('已复制完整评估报告，可直接粘贴给其他大模型');
            } else {
              this.onToast('复制失败');
            }
          }
        },
        {
          title: '导出为 Markdown 文件 (.md)',
          action: () => {
            this.exportAiEvaluationFile(mdText);
          }
        }
      ]
    });
  }

  private handleApplyAiProfile(): void {
    if (this.aiBusy) {
      this.onToast('AI 仍在输出，请等待完成后再应用方案');
      return;
    }
    const json: string = this.extractProfileJson();
    if (json === '') {
      this.onToast('AI 结果里没有可用的方案 JSON（需包含 ```json 代码块），可重新分析或复制提示词调整后重试');
      return;
    }
    this.onApplyAiProfile(json);
  }

  @Builder
  cardKV(k: string, v: string) {
    Column() {
      Text(k).fontSize(10).fontColor(this.t().muted)
      Text(v).fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 2 })
    }
    .width('48.5%')
    .padding(9)
    .backgroundColor(this.t().soft)
    .border({ width: 1, color: this.t().line })
    .borderRadius(8)
    .margin({ bottom: 7 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  cardBody() {
    Column() {
      Column() {
        Text('豆迹 · ESPRESSO LOG').fontSize(11).fontColor('#DBBB7D').letterSpacing(1.2)
        Text(this.beanName !== '已删除豆子' ? this.beanName : (this.shot.machineShotFile || '未关联豆卡'))
          .fontSize(24).fontWeight(FontWeight.Bold).fontColor('#F0EDE6').margin({ top: 6 })
        Text(`${iso(new Date(this.shot.createdAt))}  ·  ${this.beanRoast}  ·  养豆第 ${this.beanAge()} 天`)
          .fontSize(12).fontColor(this.isDarkTheme() ? '#999995' : '#B9C9DB').margin({ top: 5 })
        Text(`机型 ${(this.shot.machine.espresso || '').split(' · ')[0]} + ${(this.shot.machine.grinder || '').split(' · ')[0]}`)
          .fontSize(10).fontColor(this.isDarkTheme() ? '#6D6C68' : '#8FA6BF').margin({ top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .backgroundColor(this.isDarkTheme() ? '#0C0C0B' : '#1F3A5F')
      .border({ width: this.isDarkTheme() ? 1 : 0, color: '#272726' })
      .borderRadius(10)

      if (this.shot.screenProfile !== undefined) {
        ScreenProfileSection({
          profile: this.shot.screenProfile,
          shot: this.shot,
          themeName: this.themeName,
          chartWidth: this.isWide && this.aiTurns.length > 0 && this.aiPanelOpen
            ? Math.min(this.chartWidth, 272)
            : this.chartWidth,
          compareProfile: this.compareProfile,
          compareLabel: this.compareLabel
        })
      }

      Column() {
        Row() {
          Text(`萃取设定 · ${this.shot.mode}${this.profileTitle() !== '' ? ` · ${this.profileTitle()}` : ''}`)
            .fontSize(11).fontColor(this.t().muted)
        }
        .width('100%')
        Text(this.profileTitle() !== '' ? this.profileTitle() : segBrief(shotRow(this.shot)))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 3 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .backgroundColor(this.t().soft)
      .border({ width: 1, color: this.t().line })
      .margin({ top: 10 })
      .borderRadius(10)

      Row() {
        Text(starStr(this.shot.star)).fontSize(20).fontColor(this.isDarkTheme() ? '#DBBB7D' : '#B8862F')
        Blank()
        Text('总体满意度').fontSize(11).fontColor(this.t().muted)
      }
      .width('100%')
      .padding(10)
      .backgroundColor(this.isDarkTheme() ? '#1C1A15' : '#FAF5EA')
      .border({ width: 1, color: this.isDarkTheme() ? '#3A3222' : '#EFE3C8' })
      .borderRadius(10)
      .margin({ top: 8 })

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
        this.cardKV('粉量 → 液重', `${this.shot.dose || '—'} → ${this.shot.yield || '—'} g`)
        this.cardKV('萃取时间', `${this.shot.time || '—'} s`)
        this.cardKV('研磨度', this.shot.grind || '—')
        this.cardKV('水温', `${this.shot.temp || '—'} ℃`)
        this.cardKV('预浸', preShort(this.shot.pre))
        this.cardKV('粉液比 / 流速', `${derive(this.shot.dose, this.shot.yield, this.shot.time).ratio} · ${derive(this.shot.dose, this.shot.yield, this.shot.time).flow.replace(' g/s', 'g/s')}`)
        if (this.shot.screenProfile !== undefined) {
          this.cardKV('首滴 / 峰值压', this.curveHighlightText())
          this.cardKV('液流 / 通道', this.curveFlowQualityText())
        }
      }
      .width('100%')
      .margin({ top: 8 })

      if ((this.shot.taste || []).length > 0) {
        Text('风味').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 12 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.shot.taste, (w: string) => {
            Text(w).fontSize(12).fontColor(this.isDarkTheme() ? '#8AD6BB' : '#2E6B62')
              .backgroundColor(this.isDarkTheme() ? '#102218' : '#EEF4F1')
              .border({ width: 1, color: this.isDarkTheme() ? '#235737' : '#BCD6CD' })
              .borderRadius(12)
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .margin({ right: 6, bottom: 6 })
          }, (w: string) => `sc-${w}`)
        }
        .width('100%').margin({ top: 5 })
      }

      if (this.hasSensory(this.shot.sensory) || (this.shot.defects || []).length > 0) {
        Text('五维 / 缺陷').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 10 })
        Text(sensoryStr(this.shot.sensory)).fontSize(12).fontColor(this.t().muted).margin({ top: 3 })
        if ((this.shot.defects || []).length > 0) {
          Text(`⚠ 缺陷：${this.shot.defects.join(' / ')}`).fontSize(12).fontColor(this.t().danger).margin({ top: 3 })
        }
      }

      if (this.shot.tasters.length > 0) {
        Text('品鉴').fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.t().ink).margin({ top: 10 })
        ForEach(this.shot.tasters, (t: Taster) => {
          Text(`${t.who}：${t.text}`).fontSize(12).fontColor(this.t().muted).margin({ top: 2 })
        }, (t: Taster, i: number) => `dt-${i}`)
      }

      Divider().color(this.t().line).margin({ top: 14, bottom: 8 })
      Row() {
        Text(`记录：${this.nickname || 'disx'}`).fontSize(11).fontColor(this.t().ink)
        Blank()
        Text('豆迹 出品').fontSize(10).fontColor(this.t().brand)
          .backgroundColor(this.t().soft)
          .borderRadius(9)
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().line })
    .borderRadius(14)
    .id('shareCard')
  }

  @Builder
  aiTuningPanel(fillHeight: boolean) {
    Column({ space: 8 }) {
      // 卡片内置顶操作栏：对话内容在下方独立滚动，顶部操作按钮始终固定在本区域顶部
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
        Text(`智能调参（${Math.max(1, Math.ceil(this.aiTurns.length / 2))}轮）`)
          .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.t().brand)
          .margin({ right: 8, top: 2, bottom: 2 })
        Row({ space: 6 }) {
          Text('应用到调参')
            .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.t().onBrand)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .backgroundColor(this.t().brand).borderRadius(7)
            .opacity(this.aiBusy ? 0.5 : 1)
            .onClick(() => this.handleApplyAiProfile())
          Text('导出评估')
            .fontSize(12).fontColor(this.t().brand)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.t().soft)
            .border({ width: 1, color: this.t().line, radius: 7 })
            .borderRadius(7)
            .onClick(() => this.handleExportForOtherAi())
          Text('追加备注')
            .fontSize(12).fontColor(this.t().ok)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.t().okbg)
            .border({ width: 1, color: this.t().line, radius: 7 })
            .borderRadius(7)
            .onClick(() => {
              const lastTxt: string = this.latestAssistantText();
              if (lastTxt !== '') {
                this.onAppendNote(this.shot.id, `[智能调参] ${lastTxt}`);
                this.onToast('已追加最新建议到本杯备注');
              }
            })
          Text('清空')
            .fontSize(12).fontColor(this.t().faint)
            .padding({ left: 4, right: 2, top: 4, bottom: 4 })
            .onClick(() => this.handleClearAiChat())
          Text('收起')
            .fontSize(12).fontColor(this.t().faint)
            .padding({ left: 4, top: 4, bottom: 4 })
            .onClick(() => { this.aiPanelOpen = false; })
        }
        .margin({ top: 2, bottom: 2 })
      }
      .width('100%')
      .padding({ bottom: 6 })
      .border({ width: { bottom: 1 }, color: this.t().line })

      if (fillHeight) {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.aiTurns, (turn: AiChatTurn, idx: number) => {
              if (turn.role === 'user') {
                Row() {
                  Blank()
                  Text(turn.display !== undefined && turn.display !== '' ? turn.display : turn.text)
                    .fontSize(12)
                    .fontColor(turn.display !== undefined ? this.t().muted : this.t().ink)
                    .lineHeight(17)
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .backgroundColor(this.t().soft)
                    .borderRadius(10)
                    .constraintSize({ maxWidth: '88%' })
                }.width('100%')
              } else {
                Text(this.formatAiReplyText(turn.text))
                  .fontSize(13).fontColor(this.t().ink).lineHeight(20)
                  .width('100%').padding(10)
                  .backgroundColor(this.t().field).borderRadius(10)
                  .copyOption(CopyOptions.LocalDevice)
              }
            }, (turn: AiChatTurn, idx: number) => `ai-w-${idx}-${turn.role}-${turn.text.length}`)
          }
          .width('100%')
          .padding({ right: 8, bottom: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.aiTurns, (turn: AiChatTurn, idx: number) => {
              if (turn.role === 'user') {
                Row() {
                  Blank()
                  Text(turn.display !== undefined && turn.display !== '' ? turn.display : turn.text)
                    .fontSize(12)
                    .fontColor(turn.display !== undefined ? this.t().muted : this.t().ink)
                    .lineHeight(17)
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .backgroundColor(this.t().soft)
                    .borderRadius(10)
                    .constraintSize({ maxWidth: '88%' })
                }.width('100%')
              } else {
                Text(this.formatAiReplyText(turn.text))
                  .fontSize(13).fontColor(this.t().ink).lineHeight(20)
                  .width('100%').padding(10)
                  .backgroundColor(this.t().field).borderRadius(10)
                  .copyOption(CopyOptions.LocalDevice)
              }
            }, (turn: AiChatTurn, idx: number) => `ai-${idx}-${turn.role}-${turn.text.length}`)
          }
          .width('100%')
          .padding({ bottom: 10 })
        }
        .width('100%')
        .constraintSize({ maxHeight: 340 })
        .nestedScroll({ scrollForward: NestedScrollMode.SELF_ONLY, scrollBackward: NestedScrollMode.SELF_ONLY })
        .scrollBar(BarState.Auto)
      }

      // 快捷追问芯片
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(AI_QUICK_FOLLOWUPS, (q: string) => {
          Text(q)
            .fontSize(12).fontColor(this.t().brand)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .backgroundColor(this.t().soft)
            .border({ width: 1, color: this.t().line, radius: 7 })
            .borderRadius(7)
            .margin({ right: 6, bottom: 6 })
            .opacity(this.aiBusy ? 0.45 : 1)
            .onClick(() => this.handleSendFollowup(q))
        }, (q: string) => `q-${q}`)
      }.width('100%')

      // 追问输入框
      Row({ space: 6 }) {
        TextInput({ text: this.aiFollowupInput, placeholder: '继续追问，如：水温降到 91°C 重新给方案？' })
          .placeholderFont({ size: 13 })
          .layoutWeight(1).height(36).fontSize(13).fontColor(this.t().ink)
          .placeholderColor(this.t().faint)
          .backgroundColor(this.t().field).borderRadius(10)
          .padding({ left: 12, right: 12 })
          .enabled(!this.aiBusy)
          .onChange((v: string) => { this.aiFollowupInput = v; })
          .onSubmit(() => this.handleSendFollowup())
        Button(this.aiBusy ? '…' : '发送')
          .type(ButtonType.Normal)
          .height(36).fontSize(13).fontWeight(FontWeight.Medium)
          .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
          .padding({ left: 14, right: 14 })
          .enabled(!this.aiBusy && this.aiFollowupInput.trim() !== '')
          .onClick(() => this.handleSendFollowup())
      }.width('100%')
    }
    .width('100%')
    .height(fillHeight ? '100%' : undefined)
    .padding(12)
    .backgroundColor(this.t().card)
    .border({ width: 1, color: this.t().brand })
    .borderRadius(12)
    .margin({ bottom: fillHeight ? 0 : 10 })
  }

  build() {
    Column() {
      Row() {
        Text('‹ 返回').fontSize(14).fontColor(this.t().brand)
          .padding({ top: 6, bottom: 6, right: 10 })
          .onClick(() => this.onClose())
        Blank()
        Text('保存到相册').fontSize(13).fontColor(this.t().brand)
          .padding({ top: 6, bottom: 6, left: 10 })
          .onClick(() => this.handleSaveAlbum())
      }
      .width('100%')
      .padding({ bottom: 8 })

      if (this.isWide) {
        // 内屏：4 个操作按钮单行居中限宽 640vp
        Row({ space: 8 }) {
          Button('复制分享 JSON')
            .softBtn(this.t().soft, this.t().brand, this.t().line)
            .layoutWeight(1)
            .onClick(() => this.handleCopyShareJson())
          Button('导出 JSON')
            .softBtn(this.t().soft, this.t().ink, this.t().line)
            .layoutWeight(1)
            .onClick(() => this.onExportSingleShot(this.shot))
          Button(this.shareBusy ? '分享中…' : '分享给 Gemini')
            .softBtn(this.t().soft, this.t().ink, this.t().line)
            .layoutWeight(1).height(36)
            .enabled(!this.shareBusy)
            .onClick(() => this.handleShareTextToGemini())
          Button(this.aiBusy
            ? '智能调参中…'
            : (this.aiTurns.length > 0
              ? (this.aiPanelOpen ? '收起智能调参' : `智能调参（${Math.max(1, Math.ceil(this.aiTurns.length / 2))}轮）`)
              : '智能调参'))
            .type(ButtonType.Normal)
            .layoutWeight(1).height(36).fontSize(13).fontWeight(FontWeight.Medium)
            .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
            .enabled(!this.aiBusy)
            .onClick(() => this.handleSmartTuneClick())
        }
        .width('100%')
        .constraintSize({ maxWidth: 640 })
        .margin({ bottom: 10 })

        if (this.aiTurns.length > 0 && this.aiPanelOpen) {
          Row({ space: 12 }) {
            Scroll() {
              Column() {
                if (this.shot.photo) {
                  Button(this.scanBusy ? '正在识别屏幕曲线…' :
                    (this.shot.screenProfile ? '重新识别屏幕曲线' : '从照片提取曲线'))
                    .softBtn(this.t().okbg, this.t().ok, this.t().line)
                    .width('100%').height(36).margin({ bottom: 8 })
                    .enabled(!this.scanBusy)
                    .onClick(() => this.handleRescan())
                }
                this.cardBody()
                Blank().height(12)
              }
              .width('100%')
            }
            .layoutWeight(1)
            .height('100%')
            .scrollBar(BarState.Off)

            Column() {
              this.aiTuningPanel(true)
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .constraintSize({ maxWidth: 1040 })
          .layoutWeight(1)
          .alignItems(VerticalAlign.Top)
          .padding({ bottom: 12 })
        } else {
          Scroll() {
            Column() {
              if (this.shot.photo) {
                Button(this.scanBusy ? '正在识别屏幕曲线…' :
                  (this.shot.screenProfile ? '重新识别屏幕曲线' : '从照片提取曲线'))
                  .softBtn(this.t().okbg, this.t().ok, this.t().line)
                  .width('100%').height(36).margin({ bottom: 8 })
                  .enabled(!this.scanBusy)
                  .onClick(() => this.handleRescan())
              }
              this.cardBody()
              Blank().height(16)
            }
            .width('100%')
            .constraintSize({ maxWidth: 560 })
          }
          .layoutWeight(1).scrollBar(BarState.Off)
          .align(Alignment.Center)
        }
      } else {
        Scroll() {
          Column() {
            Row({ space: 8 }) {
              Button('复制分享 JSON')
                .softBtn(this.t().soft, this.t().brand, this.t().line)
                .layoutWeight(1)
                .onClick(() => this.handleCopyShareJson())
              Button('导出 JSON')
                .softBtn(this.t().soft, this.t().ink, this.t().line)
                .layoutWeight(1)
                .onClick(() => this.onExportSingleShot(this.shot))
            }
            .width('100%').margin({ bottom: 8 })

            Row({ space: 8 }) {
              Button(this.shareBusy ? '分享中…' : '分享给 Gemini')
                .softBtn(this.t().soft, this.t().ink, this.t().line)
                .layoutWeight(1).height(36)
                .enabled(!this.shareBusy)
                .onClick(() => this.handleShareTextToGemini())
              Button(this.aiBusy
                ? '智能调参中…'
                : (this.aiTurns.length > 0
                  ? (this.aiPanelOpen ? '收起智能调参' : `智能调参（${Math.max(1, Math.ceil(this.aiTurns.length / 2))}轮）`)
                  : '智能调参'))
                .type(ButtonType.Normal)
                .layoutWeight(1).height(36).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(this.t().onBrand).backgroundColor(this.t().brand).borderRadius(10)
                .enabled(!this.aiBusy)
                .onClick(() => this.handleSmartTuneClick())
            }
            .width('100%').margin({ bottom: 8 })

            if (this.aiTurns.length > 0 && this.aiPanelOpen) {
              this.aiTuningPanel(false)
            }

            if (this.shot.photo) {
              Button(this.scanBusy ? '正在识别屏幕曲线…' :
                (this.shot.screenProfile ? '重新识别屏幕曲线' : '从照片提取曲线'))
                .softBtn(this.t().okbg, this.t().ok, this.t().line)
                .width('100%').height(36).margin({ bottom: 8 })
                .enabled(!this.scanBusy)
                .onClick(() => this.handleRescan())
            }
            this.cardBody()
            Blank().height(16)
          }
          .width('100%')
        }
        .layoutWeight(1).scrollBar(BarState.Off)
        .align(Alignment.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: this.isWide ? 16 : 12, right: this.isWide ? 16 : 12, top: 10 })
    .backgroundColor(this.t().bg)
    .alignItems(HorizontalAlign.Center)
  }
}

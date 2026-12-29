/**
 * OpenAI 兼容 AI 调参分析客户端：
 * 兼容 DeepSeek、通义千问、Kimi、硅基流动、OpenAI、本地 Ollama 等标准 /chat/completions 接口。
 * API Key 仅保存在本机 Preferences，绝不随文档同步到 NAS。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CuizhiAiClient';

export interface AiAnalysisResult {
  ok: boolean;
  text: string;
  error: string;
}

export interface AiModelsResult {
  ok: boolean;
  models: string[];
  total: number;
  error: string;
}

interface AiModelItem {
  id?: string;
  name?: string;
  created?: number;
}

interface AiModelsPayload {
  data?: AiModelItem[];
  models?: AiModelItem[];
  error?: AiErrorDetail;
}

export interface AiMessage {
  role: string;
  content: string;
}

interface AiChoice {
  message?: AiMessage;
  delta?: AiMessage;
}

interface AiStreamChunk {
  choices?: AiChoice[];
}

interface AiErrorDetail {
  message?: string;
}

interface AiResponsePayload {
  choices?: AiChoice[];
  error?: AiErrorDetail;
}

interface AiChatRequest {
  model: string;
  temperature: number;
  messages: AiMessage[];
  stream?: boolean;
}

export function normalizeAiEndpoint(baseUrlInput: string): string {
  let u: string = baseUrlInput.trim().replace(/\/+$/, '');
  if (u === '') {
    return '';
  }
  if (!u.startsWith('http://') && !u.startsWith('https://')) {
    u = `https://${u}`;
  }
  if (u.endsWith('/chat/completions')) {
    return u;
  }
  if (u.endsWith('/v1') || u.endsWith('/openai')) {
    return `${u}/chat/completions`;
  }
  return `${u}/v1/chat/completions`;
}

export function normalizeAiModelsEndpoint(baseUrlInput: string): string {
  let u: string = baseUrlInput.trim().replace(/\/+$/, '');
  if (u === '') {
    return '';
  }
  if (!u.startsWith('http://') && !u.startsWith('https://')) {
    u = `https://${u}`;
  }
  if (u.endsWith('/chat/completions')) {
    return u.slice(0, u.length - '/chat/completions'.length) + '/models';
  }
  if (u.endsWith('/models')) {
    return u;
  }
  if (u.endsWith('/v1') || u.endsWith('/openai')) {
    return `${u}/models`;
  }
  return `${u}/v1/models`;
}

const NON_CHAT_MODEL_RE: RegExp = /(tts|asr|audio|image|t2i|t2v|i2v|r2v|video|embed|rerank|whisper|dall-e|moderation|filetrans)/i;

export async function fetchAiModels(baseUrlInput: string, apiKeyInput: string): Promise<AiModelsResult> {
  const endpoint: string = normalizeAiModelsEndpoint(baseUrlInput);
  const key: string = apiKeyInput.trim();
  if (endpoint === '') {
    return { ok: false, models: [], total: 0, error: '请先填写 AI 接口地址' };
  }
  const req: http.HttpRequest = http.createHttp();
  try {
    const headers: Record<string, string> = {};
    if (key !== '') {
      headers['Authorization'] = `Bearer ${key}`;
    }
    const res: http.HttpResponse = await req.request(endpoint, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 8000,
      readTimeout: 15000,
      header: headers
    });
    if (res.responseCode === 401 || res.responseCode === 403) {
      return {
        ok: false,
        models: [],
        total: 0,
        error: key === '' ? '该接口需要鉴权，请先填写 API Key' : '鉴权失败，请检查 API Key'
      };
    }
    if (res.responseCode < 200 || res.responseCode >= 300) {
      return { ok: false, models: [], total: 0, error: `拉取失败：HTTP ${res.responseCode}` };
    }
    const parsed: AiModelsPayload = JSON.parse(String(res.result)) as AiModelsPayload;
    const rawList: AiModelItem[] = parsed.data && parsed.data.length > 0
      ? parsed.data
      : (parsed.models || []);
    const sorted: AiModelItem[] = rawList.slice().sort((a: AiModelItem, b: AiModelItem): number => {
      return (b.created || 0) - (a.created || 0);
    });
    const allIds: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < sorted.length; i++) {
      let id: string = (sorted[i].id || sorted[i].name || '').trim();
      if (id.startsWith('models/')) {
        id = id.slice(7);
      }
      if (id !== '' && !seen.has(id)) {
        seen.add(id);
        allIds.push(id);
      }
    }
    if (allIds.length === 0) {
      const errMsg: string = parsed.error && parsed.error.message ? parsed.error.message : '接口未返回可用模型';
      return { ok: false, models: [], total: 0, error: errMsg };
    }
    const chatIds: string[] = allIds.filter((id: string): boolean => !NON_CHAT_MODEL_RE.test(id));
    const finalList: string[] = chatIds.length > 0 ? chatIds : allIds;
    return { ok: true, models: finalList, total: allIds.length, error: '' };
  } catch (e) {
    const msg: string = e instanceof Error ? e.message : String(e);
    hilog.error(0x0001, TAG, 'fetchAiModels failed: %{public}s', msg);
    return { ok: false, models: [], total: 0, error: `拉取失败：${msg}` };
  } finally {
    req.destroy();
  }
}

export async function requestAiChat(
  baseUrlInput: string,
  apiKeyInput: string,
  modelInput: string,
  messages: AiMessage[]
): Promise<AiAnalysisResult> {
  const endpoint: string = normalizeAiEndpoint(baseUrlInput);
  const key: string = apiKeyInput.trim();
  const model: string = modelInput.trim() || 'deepseek-chat';
  if (endpoint === '') {
    return { ok: false, text: '', error: '请先在设置中填写 AI 接口地址' };
  }

  const req: http.HttpRequest = http.createHttp();
  try {
    const reqBody: AiChatRequest = {
      model: model,
      temperature: 0.4,
      messages: messages
    };
    const body: string = JSON.stringify(reqBody);
    const headers: Record<string, string> = {
      'Content-Type': 'application/json'
    };
    if (key !== '') {
      headers['Authorization'] = `Bearer ${key}`;
    }
    const res: http.HttpResponse = await req.request(endpoint, {
      method: http.RequestMethod.POST,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 8000,
      readTimeout: 45000,
      header: headers,
      extraData: body
    });
    if (res.responseCode === 401 || res.responseCode === 403) {
      return {
        ok: false,
        text: '',
        error: key === '' ? '该 AI 接口需要鉴权，请在设置中填写 API Key' : 'AI 鉴权失败，请检查 API Key 是否正确'
      };
    }
    if (res.responseCode === 429) {
      return { ok: false, text: '', error: 'AI 接口触发限流或余额不足，请稍后再试' };
    }
    if (res.responseCode < 200 || res.responseCode >= 300) {
      return { ok: false, text: '', error: `AI 接口返回 HTTP ${res.responseCode}` };
    }
    const parsed: AiResponsePayload = JSON.parse(String(res.result)) as AiResponsePayload;
    const content: string = parsed.choices && parsed.choices.length > 0 && parsed.choices[0].message
      ? (parsed.choices[0].message.content || '').trim()
      : '';
    if (content === '') {
      const errMsg: string = parsed.error && parsed.error.message ? parsed.error.message : 'AI 返回内容为空';
      return { ok: false, text: '', error: errMsg };
    }
    return { ok: true, text: content, error: '' };
  } catch (e) {
    hilog.warn(0x0000, TAG, 'AI request failed: %{public}s', JSON.stringify(e));
    return { ok: false, text: '', error: '请求 AI 接口失败或超时，请检查网络与接口地址' };
  } finally {
    req.destroy();
  }
}

export async function requestAiBrewAnalysis(
  baseUrlInput: string,
  apiKeyInput: string,
  modelInput: string,
  prompt: string
): Promise<AiAnalysisResult> {
  return await requestAiChat(baseUrlInput, apiKeyInput, modelInput, [{ role: 'user', content: prompt }]);
}

interface StreamAccumulator {
  raw: string;
  sseBuf: string;
  full: string;
  sawDelta: boolean;
}

function parseSseLine(line: string, acc: StreamAccumulator, onDelta: (full: string) => void): void {
  const trimmed: string = line.trim();
  if (!trimmed.startsWith('data:')) {
    return;
  }
  const payload: string = trimmed.substring(5).trim();
  if (payload === '' || payload === '[DONE]') {
    return;
  }
  try {
    const chunk: AiStreamChunk = JSON.parse(payload) as AiStreamChunk;
    const choice: AiChoice | undefined = chunk.choices && chunk.choices.length > 0 ? chunk.choices[0] : undefined;
    if (choice === undefined) {
      return;
    }
    const deltaText: string = choice.delta && choice.delta.content ? choice.delta.content : '';
    if (deltaText !== '') {
      acc.full += deltaText;
      acc.sawDelta = true;
      onDelta(acc.full);
    } else if (choice.message && choice.message.content && acc.full === '') {
      acc.full = choice.message.content;
      acc.sawDelta = true;
      onDelta(acc.full);
    }
  } catch (_e) {
    // ignore malformed SSE chunk
  }
}

function consumeSseChunk(text: string, acc: StreamAccumulator, onDelta: (full: string) => void): void {
  acc.sseBuf += text;
  let nl: number = acc.sseBuf.indexOf('\n');
  while (nl >= 0) {
    const line: string = acc.sseBuf.substring(0, nl);
    acc.sseBuf = acc.sseBuf.substring(nl + 1);
    parseSseLine(line, acc, onDelta);
    nl = acc.sseBuf.indexOf('\n');
  }
}

/**
 * 多轮流式 AI 对话：请求 /chat/completions（stream=true），逐块回调累计文本。
 * 若接口/网络不支持流式或失败，自动回退到一次性 requestAiChat。
 */
export async function requestAiChatStream(
  baseUrlInput: string,
  apiKeyInput: string,
  modelInput: string,
  messages: AiMessage[],
  onDelta: (fullText: string) => void
): Promise<AiAnalysisResult> {
  const endpoint: string = normalizeAiEndpoint(baseUrlInput);
  const key: string = apiKeyInput.trim();
  const model: string = modelInput.trim() || 'deepseek-chat';
  if (endpoint === '') {
    return { ok: false, text: '', error: '请先在设置中填写 AI 接口地址' };
  }
  const req: http.HttpRequest = http.createHttp();
  const acc: StreamAccumulator = { raw: '', sseBuf: '', full: '', sawDelta: false };
  let statusCode: number = 0;
  try {
    const reqBody: AiChatRequest = {
      model: model,
      temperature: 0.4,
      messages: messages,
      stream: true
    };
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream'
    };
    if (key !== '') {
      headers['Authorization'] = `Bearer ${key}`;
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    req.on('dataReceive', (data: ArrayBuffer) => {
      try {
        const text: string = decoder.decodeToString(new Uint8Array(data), { stream: true });
        acc.raw += text;
        consumeSseChunk(text, acc, onDelta);
      } catch (_e) {
        // ignore chunk decode error
      }
    });
    statusCode = await new Promise<number>((resolve: (code: number) => void, reject: (err: Object) => void) => {
      req.requestInStream(endpoint, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(reqBody),
        connectTimeout: 8000,
        readTimeout: 60000
      }, (err: Object, code: number) => {
        if (err) {
          reject(err);
          return;
        }
        resolve(code);
      });
    });
    try {
      const tail: string = decoder.decodeToString(new Uint8Array(0), { stream: false });
      if (tail !== '') {
        acc.raw += tail;
        consumeSseChunk(tail, acc, onDelta);
      }
    } catch (_e) {
      // ignore decoder flush error
    }
    if (acc.sseBuf.trim() !== '') {
      parseSseLine(acc.sseBuf, acc, onDelta);
      acc.sseBuf = '';
    }
    if (statusCode === 401 || statusCode === 403) {
      return {
        ok: false, text: '',
        error: key === '' ? '该 AI 接口需要鉴权，请在设置中填写 API Key' : 'AI 鉴权失败，请检查 API Key 是否正确'
      };
    }
    if (statusCode === 429) {
      return { ok: false, text: '', error: 'AI 接口触发限流或余额不足，请稍后再试' };
    }
    if (statusCode < 200 || statusCode >= 300) {
      return { ok: false, text: '', error: `AI 接口返回 HTTP ${statusCode}` };
    }
    if (acc.full.trim() !== '') {
      return { ok: true, text: acc.full.trim(), error: '' };
    }
    // 非 SSE 一次性 JSON 响应兼容
    try {
      const parsed: AiResponsePayload = JSON.parse(acc.raw) as AiResponsePayload;
      const content: string = parsed.choices && parsed.choices.length > 0 && parsed.choices[0].message
        ? (parsed.choices[0].message.content || '').trim() : '';
      if (content !== '') {
        return { ok: true, text: content, error: '' };
      }
    } catch (_e) {
      // fall through to non-stream retry
    }
    return await requestAiChat(baseUrlInput, apiKeyInput, modelInput, messages);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'stream AI request failed, fallback to non-stream: %{public}s', JSON.stringify(e));
    return await requestAiChat(baseUrlInput, apiKeyInput, modelInput, messages);
  } finally {
    try {
      req.off('dataReceive');
    } catch (_e) {
      // ignore
    }
    req.destroy();
  }
}

export async function requestAiBrewAnalysisStream(
  baseUrlInput: string,
  apiKeyInput: string,
  modelInput: string,
  prompt: string,
  onDelta: (fullText: string) => void
): Promise<AiAnalysisResult> {
  return await requestAiChatStream(baseUrlInput, apiKeyInput, modelInput, [{ role: 'user', content: prompt }], onDelta);
}

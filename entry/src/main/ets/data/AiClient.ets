/**
 * OpenAI 兼容 AI 调参分析客户端：
 * 兼容 DeepSeek、通义千问、Kimi、硅基流动、OpenAI、本地 Ollama 等标准 /chat/completions 接口。
 * API Key 仅保存在本机 Preferences，绝不随文档同步到 NAS。
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CuizhiAiClient';

export interface AiAnalysisResult {
  ok: boolean;
  text: string;
  error: string;
}

interface AiMessage {
  role: string;
  content: string;
}

interface AiChoice {
  message?: AiMessage;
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
  if (u.endsWith('/v1')) {
    return `${u}/chat/completions`;
  }
  return `${u}/v1/chat/completions`;
}

export async function requestAiBrewAnalysis(
  baseUrlInput: string,
  apiKeyInput: string,
  modelInput: string,
  prompt: string
): Promise<AiAnalysisResult> {
  const endpoint: string = normalizeAiEndpoint(baseUrlInput);
  const key: string = apiKeyInput.trim();
  const model: string = modelInput.trim() || 'deepseek-chat';
  if (endpoint === '') {
    return { ok: false, text: '', error: '请先在设置中填写 AI 接口地址' };
  }

  const req: http.HttpRequest = http.createHttp();
  try {
    const reqMessages: AiMessage[] = [{ role: 'user', content: prompt }];
    const reqBody: AiChatRequest = {
      model: model,
      temperature: 0.4,
      messages: reqMessages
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

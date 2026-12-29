import { appTasks, OhosAppContext, OhosPluginId } from '@ohos/hvigor-ohos-plugin';
import { hvigor } from '@ohos/hvigor';
import * as fs from 'fs';
import * as path from 'path';

hvigor.nodesEvaluated(() => {
  // 跳过 Sync / clean 等非打包命令，避免误增版本号
  const isNonBuild = process.argv.some((arg) =>
    /^(-s|--sync|clean|tasks|prune)$/i.test(arg)
  );
  if (isNonBuild) {
    return;
  }

  const rootNode = hvigor.getRootNode();
  const appJsonPath = path.join(rootNode.getNodePath(), 'AppScope', 'app.json5');
  if (!fs.existsSync(appJsonPath)) {
    return;
  }

  const raw = fs.readFileSync(appJsonPath, 'utf-8');
  const codeMatch = raw.match(/"versionCode"\s*:\s*(\d+)/);
  const nameMatch = raw.match(/"versionName"\s*:\s*"([^"]+)"/);
  if (!codeMatch || !nameMatch) {
    return;
  }

  const nextCode = Number(codeMatch[1]) + 1;
  const parts = nameMatch[1].split('.');
  const lastIdx = parts.length - 1;
  const lastNum = Number(parts[lastIdx]);
  const nextName = Number.isInteger(lastNum)
    ? [...parts.slice(0, lastIdx), String(lastNum + 1)].join('.')
    : `${nameMatch[1]}.1`;

  const updated = raw
    .replace(/"versionCode"\s*:\s*\d+/, `"versionCode": ${nextCode}`)
    .replace(/"versionName"\s*:\s*"[^"]+"/, `"versionName": "${nextName}"`);

  fs.writeFileSync(appJsonPath, updated, 'utf-8');

  // 同步写入当前 Hvigor 构建上下文，确保本次编译出的 HAP 立即使用新版本号
  const appContext = rootNode.getContext(OhosPluginId.OHOS_APP_PLUGIN) as OhosAppContext | undefined;
  if (appContext) {
    const appJsonOpt = appContext.getAppJsonOpt();
    if (appJsonOpt?.app) {
      appJsonOpt.app.versionCode = nextCode;
      appJsonOpt.app.versionName = nextName;
      appContext.setAppJsonOpt(appJsonOpt);
    }
  }

  console.info(`[autoBumpVersion] ${nameMatch[1]} (${codeMatch[1]}) -> ${nextName} (${nextCode})`);
});

export default {
  system: appTasks,
  plugins: []
};

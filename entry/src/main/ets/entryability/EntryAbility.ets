import { AbilityConstant, common, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { releaseOcrEngine } from '../data/ImageUtil';
import { Theme, themeOf } from '../model/Model';

const TAG: string = 'CuizhiAbility';

export function applyWindowTheme(win: window.Window, themeName: string): void {
  const t: Theme = themeOf(themeName);
  const isDark: boolean = themeName === 'dark' || themeName === 'obsidian' || themeName === '';
  try {
    win.setWindowSystemBarProperties({
      statusBarColor: t.screen.toUpperCase(),
      isStatusBarLightIcon: isDark,
      navigationBarColor: t.screen.toUpperCase(),
      isNavigationBarLightIcon: isDark
    });
  } catch (e) {
    hilog.warn(0x0000, TAG, 'setWindowSystemBarProperties failed: %{public}s', JSON.stringify(e));
  }
}

export async function syncSystemBarTheme(ctx: common.Context, themeName: string): Promise<void> {
  try {
    const win: window.Window = await window.getLastWindow(ctx);
    applyWindowTheme(win, themeName);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'getLastWindow failed: %{public}s', JSON.stringify(e));
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, TAG, 'onCreate');
  }

  onDestroy(): void {
    hilog.info(0x0000, TAG, 'onDestroy');
    releaseOcrEngine();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      const win: window.Window = windowStage.getMainWindowSync();
      applyWindowTheme(win, 'obsidian');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(0x0000, TAG, 'onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(0x0000, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(0x0000, TAG, 'onBackground');
  }
}
import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { installOhosPlatformRuntime } from '../platform/ohos/OhosRuntime';
import { ClashicControlClient } from '../ClashicControlClient';
import { OhosStorageBackend } from '../control/OhosStorageBackend';
import { OhosHttpTransport } from '../control/OhosHttpTransport';
import {
  CLASHIC_BOTTOM_INSET_KEY,
  CLASHIC_BP_KEY,
  CLASHIC_TOP_INSET_KEY,
  resolveBreakpoint
} from '../pages/ClashicTheme';

const DOMAIN = 0x0000;
const TAG = 'ClashicAbility';

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined;
  private uiContextReady: boolean = false;

  private updateBreakpoint(widthPx: number): void {
    const widthVp = this.toVp(widthPx);
    if (widthVp > 0) {
      AppStorage.setOrCreate(CLASHIC_BP_KEY, resolveBreakpoint(widthVp));
    }
  }

  private toVp(px: number): number {
    try {
      if (this.mainWindow && this.uiContextReady) {
        return this.mainWindow.getUIContext().px2vp(px);
      }
    } catch (_) {
    }
    return px / 3;
  }

  private updateAvoidAreas(): void {
    if (!this.mainWindow) return;
    try {
      const sysArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate(CLASHIC_TOP_INSET_KEY, Math.max(0, this.toVp(sysArea.topRect.height)));
      AppStorage.setOrCreate(CLASHIC_BOTTOM_INSET_KEY, Math.max(0, this.toVp(navArea.bottomRect.height)));
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Failed to read avoid area: %{public}s', JSON.stringify(err));
    }
  }

  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    installOhosPlatformRuntime(this.context);
    const filesDir = this.context.filesDir;
    ClashicControlClient.configureAdapters(new OhosStorageBackend(filesDir), new OhosHttpTransport());
    ClashicControlClient.init(filesDir);
    hilog.info(DOMAIN, TAG, 'mortis control plane initialized at %{public}s', filesDir);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (_) {
    }
    AppStorage.setOrCreate(CLASHIC_BP_KEY, 'sm');
    AppStorage.setOrCreate(CLASHIC_TOP_INSET_KEY, 0);
    AppStorage.setOrCreate(CLASHIC_BOTTOM_INSET_KEY, 0);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow((err, win) => {
      if (!err.code && win) {
        this.mainWindow = win;
        try { win.setWindowLayoutFullScreen(true); } catch (_) { }
        try { this.updateBreakpoint(win.getWindowProperties().windowRect.width); } catch (_) { }
        try {
          win.on('windowSizeChange', (size: window.Size) => {
            this.updateBreakpoint(size.width);
            this.updateAvoidAreas();
          });
          win.on('avoidAreaChange', () => { this.updateAvoidAreas(); });
        } catch (_) { }
      }
    });

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load Index: %{public}s', JSON.stringify(err));
        return;
      }
      this.uiContextReady = true;
      if (this.mainWindow) {
        try { this.updateBreakpoint(this.mainWindow.getWindowProperties().windowRect.width); } catch (_) { }
        this.updateAvoidAreas();
      }
    });
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow) {
      try {
        this.mainWindow.off('windowSizeChange');
        this.mainWindow.off('avoidAreaChange');
      } catch (_) { }
      this.mainWindow = undefined;
    }
    this.uiContextReady = false;
  }

  onForeground(): void {
    const snap = ClashicControlClient.getSnapshot();
    ClashicControlClient.reconcileVpnState(snap.state === 'Running', snap.activeProfileId ?? '');
  }
}

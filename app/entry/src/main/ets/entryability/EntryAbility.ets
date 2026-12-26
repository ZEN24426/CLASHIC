/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { reconcileVpnControlForeground } from '../vpn/VpnControlClientNative';
import { rebuildVpnUiPolling } from '../vpn/VpnUiPolling';
import { stopVpnKeepAliveNow } from '../vpn/VpnKeepAlive';
import { installOhosPlatformRuntime } from '../platform/ohos/OhosRuntime';
import clashicControlNative from 'libclashic_control.so';
import {
  ClashicControlClient,
  HttpStepRequest,
  HttpStepResponse,
  NativeClashicControlModule,
  formatControlError,
  registerHttpExecutor,
  registerNativeControlModule
} from '../ClashicControlClient';
import {
  CLASHIC_BOTTOM_INSET_KEY,
  CLASHIC_BP_KEY,
  CLASHIC_TOP_INSET_KEY,
  resolveBreakpoint
} from '../pages/ClashicTheme';

const DOMAIN = 0x0000;

async function executeSingleHttpStep(req: HttpStepRequest): Promise<HttpStepResponse> {
  const session = http.createHttp();
  try {
    const methodMap: Record<string, http.RequestMethod> = {
      'GET': http.RequestMethod.GET,
      'POST': http.RequestMethod.POST,
      'PUT': http.RequestMethod.PUT,
      'DELETE': http.RequestMethod.DELETE,
      'HEAD': http.RequestMethod.HEAD
    };
    const options: http.HttpRequestOptions = {
      method: methodMap[req.method.toUpperCase()] ?? http.RequestMethod.GET,
      header: req.headers,
      extraData: req.body.length > 0 ? req.body : undefined,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: req.timeoutMs > 0 ? req.timeoutMs : 15000,
      readTimeout: req.timeoutMs > 0 ? req.timeoutMs : 15000,
      maxLimit: req.maxBytes > 0 ? req.maxBytes : 16 * 1024 * 1024,
      usingCache: false,
      maxRedirects: 0 // Single hop only; Cangjie state machine drives <=5 redirects & loop check
    };
    const res = await session.request(req.url, options);
    const headersOut: Record<string, string> = {};
    const rawHeaders = res.header as Record<string, Object> | undefined;
    if (rawHeaders) {
      for (const k of Object.keys(rawHeaders)) {
        const v = rawHeaders[k];
        headersOut[k.toLowerCase()] = Array.isArray(v) ? v.join('\n') : String(v);
      }
    }
    let bodyText = '';
    if (res.result instanceof ArrayBuffer) {
      bodyText = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(new Uint8Array(res.result));
    } else if (typeof res.result === 'string') {
      bodyText = res.result;
    }
    return { statusCode: res.responseCode, headers: headersOut, body: bodyText };
  } catch (err) {
    const e = err as BusinessError;
    return { statusCode: -1, headers: {}, body: `[HTTP_${e.code ?? 'ERR'}] ${e.message ?? String(err)}` };
  } finally {
    session.destroy();
  }
}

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
    if (!this.mainWindow) {
      return;
    }
    try {
      const sysArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const topVp = Math.max(0, this.toVp(sysArea.topRect.height));
      const bottomVp = Math.max(0, this.toVp(navArea.bottomRect.height));
      AppStorage.setOrCreate(CLASHIC_TOP_INSET_KEY, topVp);
      AppStorage.setOrCreate(CLASHIC_BOTTOM_INSET_KEY, bottomVp);
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'Failed to read avoid area. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    installOhosPlatformRuntime(this.context);
    registerNativeControlModule(clashicControlNative as Object as NativeClashicControlModule);
    registerHttpExecutor(executeSingleHttpStep);
    const controlInit = ClashicControlClient.init(this.context.filesDir);
    if (!controlInit.ok) {
      hilog.error(DOMAIN, 'ClashicControl', 'Failed to init clashicControl: %{public}s', formatControlError(controlInit.error));
    } else {
      hilog.info(DOMAIN, 'ClashicControl', 'clashicControl initialized for %{public}s', this.context.filesDir);
    }
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    AppStorage.setOrCreate(CLASHIC_BP_KEY, 'sm');
    AppStorage.setOrCreate(CLASHIC_TOP_INSET_KEY, 0);
    AppStorage.setOrCreate(CLASHIC_BOTTOM_INSET_KEY, 0);
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    stopVpnKeepAliveNow();
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');
    windowStage.getMainWindow((err, win) => {
      if (!err.code && win) {
        this.mainWindow = win;
        try {
          win.setWindowLayoutFullScreen(true);
        } catch (fsErr) {
          hilog.warn(DOMAIN, 'testTag', 'setWindowLayoutFullScreen skipped. Cause: %{public}s', JSON.stringify(fsErr));
        }
        try {
          const rect = win.getWindowProperties().windowRect;
          this.updateBreakpoint(rect.width);
        } catch (_) {
        }
        try {
          win.on('windowSizeChange', (size: window.Size) => {
            this.updateBreakpoint(size.width);
            this.updateAvoidAreas();
          });
          win.on('avoidAreaChange', () => {
            this.updateAvoidAreas();
          });
        } catch (_) {
        }
      }
    });

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      this.uiContextReady = true;
      if (this.mainWindow) {
        try {
          this.updateBreakpoint(this.mainWindow.getWindowProperties().windowRect.width);
        } catch (_) {
        }
        this.updateAvoidAreas();
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow) {
      try {
        this.mainWindow.off('windowSizeChange');
        this.mainWindow.off('avoidAreaChange');
      } catch (_) {
      }
      this.mainWindow = undefined;
    }
    this.uiContextReady = false;
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    reconcileVpnControlForeground();
    rebuildVpnUiPolling();
    if (ClashicControlClient.isAvailable()) {
      const snap = ClashicControlClient.getSnapshot();
      ClashicControlClient.reconcileVpnState(snap.state === 'Running', snap.activeProfileId ?? '');
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}
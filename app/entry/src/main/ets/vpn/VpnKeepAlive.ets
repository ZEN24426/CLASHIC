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
import { common, Want, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'ClashicKeepAlive';
const KEEP_ALIVE_RETRY_COOLDOWN_MS: number = 60000;
const KEEP_ALIVE_PROGRESS_INTERVAL_MS: number = 5 * 60 * 1000;
const KEEP_ALIVE_MAX_PROGRESS: number = 100;

/** Fixed integer codes only. Keep-alive diagnosis must never include request
 * ids, journal contents, profile data, node names, or addresses. */
function traceKeepAlive(step: number): void {
  try { hilog.info(DOMAIN, TAG, 'step %{public}d', step); } catch (_) { /* diagnosis only */ }
}

type KeepAliveState = 'idle' | 'starting' | 'active' | 'stopping';

class VpnKeepAliveController {
  private context: common.UIAbilityContext | undefined;
  private state: KeepAliveState = 'idle';
  private desired: boolean = false;
  private notificationId: number = 0;
  private progressTimer: number = -1;
  private progressValue: number = 0;
  private lastAttemptMs: number = 0;

  setDesired(context: common.UIAbilityContext, active: boolean): void {
    this.context = context;
    this.desired = active;
    if (active) {
      if (this.state === 'idle' && Date.now() - this.lastAttemptMs >= KEEP_ALIVE_RETRY_COOLDOWN_MS) {
        void this.start();
      }
      return;
    }
    if (this.state === 'starting' || this.state === 'active') {
      void this.stop();
    }
  }

  stopNow(): void {
    this.desired = false;
    if (this.state === 'starting' || this.state === 'active') {
      void this.stop();
    }
  }

  private async start(): Promise<void> {
    const context = this.context;
    if (context === undefined || this.state !== 'idle') return;
    this.state = 'starting';
    this.lastAttemptMs = Date.now();
    traceKeepAlive(10);
    try {
      const want: Want = { bundleName: context.abilityInfo.bundleName, abilityName: 'EntryAbility' };
      const info: wantAgent.WantAgentInfo = {
        wants: [want],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      const notification = await backgroundTaskManager.startBackgroundRunning(context, ['dataTransfer'], agent);
      if (this.state !== 'starting') {
        this.notificationId = notification.notificationId;
        this.state = 'active';
        void this.stop();
        return;
      }
      this.notificationId = notification.notificationId;
      this.state = 'active';
      traceKeepAlive(11);
      this.startProgressTimer(context);
    } catch (_) {
      this.state = 'idle';
      this.notificationId = 0;
      traceKeepAlive(12);
    }
  }

  private async stop(): Promise<void> {
    const context = this.context;
    this.stopProgressTimer();
    this.state = 'stopping';
    traceKeepAlive(20);
    this.notificationId = 0;
    try {
      if (context !== undefined) await backgroundTaskManager.stopBackgroundRunning(context);
      traceKeepAlive(21);
    } catch (_) {
      traceKeepAlive(22);
    }
    if (this.state === 'stopping') this.state = 'idle';
  }

  private startProgressTimer(context: common.UIAbilityContext): void {
    this.stopProgressTimer();
    this.progressTimer = setInterval((): void => {
      this.publishProgress(context);
    }, KEEP_ALIVE_PROGRESS_INTERVAL_MS);
  }

  private stopProgressTimer(): void {
    if (this.progressTimer >= 0) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  private publishProgress(context: common.UIAbilityContext): void {
    if (this.state !== 'active' || this.notificationId === 0) {
      traceKeepAlive(40);
      return;
    }
    this.progressValue = (this.progressValue + 1) % KEEP_ALIVE_MAX_PROGRESS;
    const template: notificationManager.NotificationTemplate = {
      name: 'downloadTemplate',
      data: {
        'title': 'VPN 数据传输',
        'fileName': 'CLASHIC',
        'progressValue': this.progressValue
      }
    };
    const request: notificationManager.NotificationRequest = {
      id: this.notificationId,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      template: template,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: {
          typeCode: 8,
          title: 'CLASHIC',
          text: 'VPN 正在后台转发流量'
        }
      }
    };
    try {
      notificationManager.publish(request).then((): void => {
        traceKeepAlive(30);
      }).catch((error: BusinessError): void => {
        traceKeepAlive(31);
      });
    } catch (_) {
      traceKeepAlive(31);
    }
  }
}

const controller: VpnKeepAliveController = new VpnKeepAliveController();

export function requestVpnKeepAlive(context: common.UIAbilityContext, active: boolean): void {
  controller.setDesired(context, active);
}

export function stopVpnKeepAliveNow(): void {
  controller.stopNow();
}

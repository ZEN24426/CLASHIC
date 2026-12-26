import { common } from '@kit.AbilityKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { BusinessError } from '@kit.BasicServicesKit';

const SCAN_USER_CANCELLED_CODE: number = 1000500002;

export interface QrScanOutcome {
  status: 'scanned' | 'cancelled' | 'unavailable';
  text?: string;
  errorCode?: number;
  errorMessage?: string;
}

/**
 * Pure HarmonyOS @kit.ScanKit wrapper.
 * Never swallows errors: only user cancellation maps to 'cancelled';
 * all other BusinessError codes and messages propagate verbatim.
 */
export async function scanConfigQr(context: common.Context): Promise<QrScanOutcome> {
  const options: scanBarcode.ScanOptions = {
    scanTypes: [scanCore.ScanType.ALL],
    enableMultiMode: false,
    enableAlbum: true
  };
  try {
    const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(context, options);
    const value: string = result.originalValue ?? '';
    if (value.trim().length === 0) {
      return { status: 'cancelled' };
    }
    return { status: 'scanned', text: value };
  } catch (error) {
    const err = error as BusinessError;
    if (err.code === SCAN_USER_CANCELLED_CODE) {
      return { status: 'cancelled' };
    }
    return {
      status: 'unavailable',
      errorCode: err.code,
      errorMessage: err.message || '二维码扫描异常'
    };
  }
}

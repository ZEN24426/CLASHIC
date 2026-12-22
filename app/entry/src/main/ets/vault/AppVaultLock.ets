import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import configInspection from 'libclashic_config_inspection.so';
import { SaveLock } from './ConfigSaveWorkflow';

/** The root is derived only from ApplicationContext, never a picker URI. */
export class AppVaultLock implements SaveLock {
  private root: string;
  constructor(appFilesDir: string) { this.root = appFilesDir + '/clashic-vault'; }

  async acquire(): Promise<boolean> {
    try {
      try { await fs.mkdir(this.root, true); }
      catch (error) { if ((error as BusinessError).code !== 13900015) return false; }
      const stat = await fs.lstat(this.root);
      if (!stat.isDirectory()) return false;
      return configInspection.tryVaultLock(this.root) === 0;
    } catch (_) { return false; }
  }

  async release(): Promise<boolean> {
    try { return configInspection.releaseVaultLock() === 0; }
    catch (_) { return false; }
  }
}

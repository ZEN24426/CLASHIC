import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import type { PlatformFilePickerHost, PlatformFileReaderHandle } from '../PlatformRuntime';

export class OhosFilePickerAdapter implements PlatformFilePickerHost {
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  async pickAndReadBytes(maxBytes: number): Promise<Uint8Array | undefined> {
    const selector = new picker.DocumentViewPicker(this.context);
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const selected = await selector.select(options);
    if (selected.length !== 1) {
      return undefined;
    }
    const file = await fs.open(selected[0], fs.OpenMode.READ_ONLY);
    try {
      const stat = await fs.stat(file.fd);
      if (!Number.isSafeInteger(stat.size) || stat.size === 0 || stat.size > maxBytes) {
        return undefined;
      }
      const bytes = new Uint8Array(stat.size);
      let total = 0;
      while (total < stat.size) {
        const n = await fs.read(file.fd, bytes.buffer, { offset: total, length: stat.size - total });
        if (!Number.isSafeInteger(n) || n <= 0) {
          return undefined;
        }
        total += n;
      }
      return bytes;
    } finally {
      await fs.close(file);
    }
  }

  async pickAndOpenReader(): Promise<PlatformFileReaderHandle | null> {
    const selector = new picker.DocumentViewPicker(this.context);
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const selected = await selector.select(options);
    if (selected.length !== 1) {
      return null;
    }
    const file = await fs.open(selected[0], fs.OpenMode.READ_ONLY);
    const reader: PlatformFileReaderHandle = {
      read: async (buffer: Uint8Array): Promise<number> => fs.read(file.fd, buffer.buffer),
      close: async (): Promise<void> => {
        await fs.close(file);
      }
    };
    return reader;
  }
}

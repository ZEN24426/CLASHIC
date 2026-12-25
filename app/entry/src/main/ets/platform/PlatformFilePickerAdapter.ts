export interface PlatformFileReader {
  read(buffer: Uint8Array): Promise<number>;
  close(): Promise<void>;
}

export interface PlatformFilePickerAdapter {
  pickAndReadBytes(maxBytes: number): Promise<Uint8Array | undefined>;
  pickAndOpenReader(): Promise<PlatformFileReader | null>;
}

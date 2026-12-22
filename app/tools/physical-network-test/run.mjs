import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const windows = process.platform === 'win32';
const compilerOverride = process.env.CC?.trim();
const studio = process.env.DEVECO_STUDIO_HOME || process.env.DEVECO_HOME;
const sdk = process.env.DEVECO_SDK_HOME || (studio && join(studio, 'sdk'));
const sdkBin = windows && sdk && join(sdk, 'default/openharmony/native/llvm/bin');
const sdkClang = sdkBin && join(sdkBin, 'clang.exe');
const windowsTarget = process.arch === 'x64' ? 'x86_64-pc-windows-msvc' :
  process.arch === 'arm64' ? 'aarch64-pc-windows-msvc' : undefined;
const useSdk = windowsTarget && sdkClang && existsSync(sdkClang) && existsSync(join(sdkBin, 'lld-link.exe')) &&
  (!compilerOverride || resolve(compilerOverride).toLowerCase() === resolve(sdkClang).toLowerCase());

function compile(source, executable) {
  const compilers = compilerOverride ? [compilerOverride] : useSdk ? [sdkClang] : ['cc', 'clang', 'gcc'];
  const flags = ['-std=c11', '-Wall', '-Wextra', '-Werror'];
  if (useSdk) {
    flags.push(`--target=${windowsTarget}`, '-DCLASHIC_FREESTANDING', '-ffreestanding', '-fno-stack-protector',
      '-fuse-ld=lld', '-nostdlib', '-Wl,/entry:main,/subsystem:console,/nodefaultlib');
  }
  for (const cc of compilers) {
    try {
      execFileSync(cc, [...flags, source, '-o', executable], { stdio: 'inherit' });
      return;
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
      if (compilerOverride) throw new Error(`CC executable not found: ${compilerOverride}`, { cause: error });
    }
  }
  throw new Error('C compiler not found. Set CC to a host Clang/GCC executable, or set DEVECO_SDK_HOME on Windows.');
}

const go = readFileSync(resolve(root, 'research/ohclash/native/core/socket_ohos.go'), 'utf8');
const match = go.match(/static int clashic_find_physical_net\([^]*?\n}\r?\n\r?\nstatic int32_t clashic_bind_physical_socket/);
if (!match) throw new Error('production network selector not found');
const selector = match[0].replace(/\r?\n\r?\nstatic int32_t clashic_bind_physical_socket$/, '');
const test = readFileSync(resolve(here, 'selector.test.c'), 'utf8');
if (!test.includes('/* SELECTOR_INSERTION */')) throw new Error('test marker not found');
const outputDir = mkdtempSync(join(tmpdir(), 'clashic-selector-'));
const generated = join(outputDir, 'selector.generated.c');
const exe = join(outputDir, windows ? 'selector.test.exe' : 'selector.test');
try {
  writeFileSync(generated, test.replace('/* SELECTOR_INSERTION */', selector));
  compile(generated, exe);
  try {
    execFileSync(exe, [], { stdio: 'inherit' });
  } catch (error) {
    if (Number.isInteger(error.status)) throw new Error(`Physical network fixture ${error.status} failed`, { cause: error });
    throw error;
  }
  console.log('physical network selector host tests passed');
} finally {
  if (existsSync(generated)) unlinkSync(generated);
  if (existsSync(exe)) unlinkSync(exe);
  rmdirSync(outputDir);
}

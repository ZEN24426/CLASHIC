// @ts-nocheck – Template file, only used when copied into a project directory
import { appTasks } from '@ohos/hvigor-ohos-plugin';

// DevEco 26.0 cangjie-build-support compatibility:
// 1. Patch HAP build-profile schema for `:false` validator key so cangjieOptions validates.
// 2. Ensure ohPackageLoader.getOhPackageJsonObj falls back to reading valid oh-package.json5
//    when CangjiePreBuild.ohPackageCheck runs before cache warm-up.
try {
  const fs = require('fs');
  const os = require('os');
  const path = require('path');
  const nestedRoot = path.dirname(require.resolve('@ohos/hvigor-ohos-plugin/package.json'));
  const { BuildProfileSchemaFileConst } = require('@ohos/hvigor-ohos-plugin/src/const/common-const');
  const { ValidatorStore } = require('@ohos/hvigor-ohos-plugin/src/utils/validate/validator-store');
  const patched = path.join(os.homedir(), '.cangjie', 'build', '26.0', 'cj-plugin-cache', 'ohos-module-build-profile-schema.json');
  if (fs.existsSync(patched)) {
    const base = BuildProfileSchemaFileConst.HAP_MODULE_BUILD_PROFILE_SCHEMA_PATH;
    ValidatorStore.getValidatorMap().set(`${base}:false`, ValidatorStore.addValidator(patched, false));
  }
  const loaderPath = 'D:\\DevEco Studio\\tools\\hvigor\\hvigor-ohos-plugin\\node_modules\\@ohos\\hvigor-ohos-plugin\\src\\utils\\loader\\file\\oh-package-loader.js';
  const loaderCandidates = [
    loaderPath,
    path.join(nestedRoot, 'src', 'utils', 'loader', 'file', 'oh-package-loader.js')
  ];
  for (const lp of loaderCandidates) {
    if (fs.existsSync(lp)) {
      const { ohPackageLoader } = require(lp);
      const orig = ohPackageLoader.getOhPackageJsonObj.bind(ohPackageLoader);
      ohPackageLoader.getOhPackageJsonObj = (filePath) => {
        const cached = orig(filePath);
        if (cached && cached.version) {
          return cached;
        }
        try {
          return JSON.parse(fs.readFileSync(filePath, 'utf8'));
        } catch (_e) {
          return cached;
        }
      };
    }
  }
} catch (_e) {
  console.log('[clashic hvigor patch] caught:', _e);
}

export default {
  system: appTasks /* Built-in plugin of Hvigor. It cannot be modified. */,
  plugins: [] /* Custom plugin to extend the functionality of Hvigor. */,
};

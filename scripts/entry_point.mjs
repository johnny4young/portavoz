// Shared by every script that runs main only when started directly.

import {realpathSync} from 'node:fs';
import {resolve} from 'node:path';

/** True when `argv1` names `file`, through any symlink in either path. */
export function isEntryPoint(argv1, file) {
  if (!argv1) return false;
  try {
    return realpathSync(resolve(argv1)) === realpathSync(file);
  } catch {
    return false;
  }
}

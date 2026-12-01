'use strict';
const { execFile } = require('child_process');
/** Run a command, never through a shell. Resolves {code, out}. */
module.exports = (cmd, args, opts = {}) => new Promise((resolve) => {
  execFile(cmd, args, { windowsHide: true, timeout: opts.timeout || 60000, maxBuffer: 4 << 20, encoding: 'utf8' }, (err, stdout, stderr) => resolve({ code: err ? (typeof err.code === 'number' ? err.code : 1) : 0, out: String(stdout || '') + String(stderr || '') }));
});

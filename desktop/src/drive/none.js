'use strict';
exports.supported = false;
exports.mount = async () => { throw new Error('Mounting a drive is available on Windows and macOS.'); };
exports.unmount = async () => {};
exports.where = () => '';
exports.mode = () => '';

'use strict';
// One interface, two operating systems. Everything else in the app is shared.
module.exports = process.platform === 'win32' ? require('./win') : process.platform === 'darwin' ? require('./mac') : require('./none');

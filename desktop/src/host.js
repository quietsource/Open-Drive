'use strict';
const https = require('https');
const { pinnedAgent, splitAddr } = require('./trust');

/** Sign in to the host's WebDAV endpoint with the account email + password. Resolves true, or rejects with a message a person can act on. */
function checkLogin({ addr, ca, email, secret }) {
  const { host, port } = splitAddr(addr);
  return new Promise((resolve, reject) => {
    const agent = pinnedAgent(ca);
    const req = https.request({ host, port, path: '/dav/', method: 'PROPFIND', agent, timeout: 8000, headers: { Depth: '0', Authorization: 'Basic ' + Buffer.from(`${email}:${secret}`).toString('base64') } }, (res) => {
      res.resume(); agent.destroy();
      if (res.statusCode === 207) resolve(true);
      else if (res.statusCode === 401) reject(new Error('Wrong email or password. Use the same email and password you sign in with in Open Drive on the web.'));
      else reject(new Error(`The host answered ${res.statusCode}.`));
    });
    req.on('timeout', () => req.destroy(new Error('Timed out talking to the host.')));
    req.on('error', (e) => { agent.destroy(); reject(new Error('Could not connect: ' + e.message)); });
    req.end();
  });
}
module.exports = { checkLogin };

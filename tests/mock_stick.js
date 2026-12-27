#!/usr/bin/env node
// Mock ZTE "goform" stick server for tests.
//
// Emulates the behavior verified against real hardware
// (firmware BD_XCBZHKMF79UV1.0.0B03), including the two quirks:
//   1. LD nonce only for XHR-style requests (else empty)
//   2. uppercase-hex SHA256 hash chain for LOGIN
//
// Env:
//   MOCK_PORT        (default 18080)
//   MOCK_SCENARIO    ok (default) | badpw | empty-nonce | failure-nohdr
//   MOCK_PASSWORD    expected cleartext password (default "testpass")
//   MOCK_LOG         file to append one JSON line per request
//
// The LOGIN handler recomputes SHA256_UPPER(SHA256_UPPER(pw)+LD) and
// only accepts a matching hash — so the test validates the exact
// client-side hash chain, not just the response plumbing.

const http = require('http');
const crypto = require('crypto');
const fs = require('fs');

const PORT = parseInt(process.env.MOCK_PORT || '18080', 10);
const SCENARIO = process.env.MOCK_SCENARIO || 'ok';
const PASSWORD = process.env.MOCK_PASSWORD || 'testpass';
const LOG = process.env.MOCK_LOG || '';

const shaUpper = (s) =>
  crypto.createHash('sha256').update(s, 'utf8').digest('hex').toUpperCase();

// fixed nonce per server start (like a real device per boot)
const NONCE = shaUpper('mock-nonce-seed') + shaUpper('more-seed').slice(0, 32);

function isXhr(req) {
  return (req.headers['x-requested-with'] || '') === 'XMLHttpRequest' &&
         !!req.headers['referer'];
}

function log(entry) {
  if (LOG) fs.appendFileSync(LOG, JSON.stringify(entry) + '\n');
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  const send = (obj) => {
    const body = JSON.stringify(obj);
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(body);
  };

  if (url.pathname === '/goform/goform_get_cmd_process') {
    const cmd = url.searchParams.get('cmd') || '';
    log({ method: 'GET', cmd, xhr: isXhr(req) });

    if (cmd === 'LD') {
      if (!isXhr(req) || SCENARIO === 'empty-nonce') return send({ LD: '' });
      return send({ LD: NONCE });
    }
    if (cmd === 'imei') return send({ imei: '860000000000001' });
    if (cmd.includes('lte_rsrp')) {
      return send({
        network_type: 'LTE', lte_rsrp: '-101', ppp_status: 'ppp_connected',
      });
    }
    if (cmd === 'RD') return send({ RD: '0123456789abcdef0123456789abcdef' });
    if (cmd === 'wa_inner_version') {
      return send({ wa_inner_version: 'BD_TESTFIXTURE1.0.0B00' });
    }
    return send({});
  }

  if (url.pathname === '/goform/goform_set_cmd_process') {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      const params = new URLSearchParams(body);
      const goformId = params.get('goformId');
      log({ method: 'POST', goformId, xhr: isXhr(req) });

      if (goformId === 'LOGIN') {
        if (!isXhr(req)) return send({ result: 'failure' });
        if (SCENARIO === 'failure-nohdr') return send({ result: 'failure' });
        const expected = shaUpper(shaUpper(PASSWORD) + NONCE);
        if ((params.get('password') || '') === expected) {
          return send(SCENARIO === 'badpw' ? { result: '3' } : { result: '0' });
        }
        // wrong hash chain -> device says badPassword (as observed)
        return send({ result: '3' });
      }
      return send({ result: 'Success' });
    });
    return;
  }

  res.writeHead(404);
  res.end();
});

server.listen(PORT, '127.0.0.1', () => {
  console.log(`mock stick listening on 127.0.0.1:${PORT} scenario=${SCENARIO}`);
});

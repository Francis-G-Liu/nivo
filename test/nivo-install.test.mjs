import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile } from 'node:fs/promises';
import { fixture, value } from './fixture.mjs';
import { installNivoBuild, nivoStuckInstallError } from '../src/platform.mjs';

const nivoBundle = 'com.francisliu.nivo.TEST000000';
const nivoApp = { bundle_id: nivoBundle, name: 'Nivo', system: false, version: '1', path: '/private/var/containers/Bundle/Application/NIVO/Nivo.app' };

async function nivoPackage(f) {
  const app = `${f.dir}/InstallFixture.app`;
  await mkdir(app);
  await writeFile(`${app}/Info.plist`, `<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${nivoBundle}</string></dict></plist>`);
  return app;
}

// On a phone iOS holds the update while the app runs; the fixture's installer then never answers.
test('install_app ends a running Nivo first, so the update is not held until the helper times out', async t => {
  const f = await fixture(t, { approvalMode: 'allow' });
  await f.set({ apps: [nivoApp], nivoRunning: true, nivoPath: nivoApp.path });
  const installed = await f.call('install_app', { path: await nivoPackage(f) });
  assert.ok(!installed.isError, JSON.stringify(installed));
  assert.equal(value(installed).installed, true);
  assert.equal(value(installed).bundle_id, nivoBundle);
  const order = (await f.events()).flatMap(e => e.args?.includes('terminate') ? ['terminate'] : e.op === 'install_app' ? ['install'] : []);
  assert.deepEqual(order, ['terminate', 'install']);
});

test('an install that makes no progress is retried once after ending Nivo, then reported as stuck', async () => {
  const steps = [];
  const stuck = { isError: true, outcome: 'unknown', stop_reason: 'timeout', recovery_record: '/state/first.json' };
  const retried = await installNivoBuild({
    stop: async () => { steps.push('stop'); return {}; },
    attempt: async () => { steps.push('install'); return steps.filter(s => s === 'install').length === 1 ? stuck : { outcome: 'completed', installed: true }; },
  });
  assert.deepEqual(steps, ['stop', 'install', 'stop', 'install']);
  assert.equal(retried.installed, true);
  assert.equal(retried.install_retried, true);

  steps.length = 0;
  const failed = await installNivoBuild({
    stop: async () => { steps.push('stop'); return {}; },
    attempt: async () => { steps.push('install'); return { ...stuck, recovery_record: `/state/${steps.length}.json` }; },
  });
  assert.deepEqual(steps, ['stop', 'install', 'stop', 'install']);
  assert.equal(failed.isError, true);
  assert.equal(failed.error, nivoStuckInstallError);
  assert.equal(failed.earlier_recovery_record, '/state/2.json');
});

test('an install the phone already confirmed is not repeated when reading the app list back timed out', async () => {
  let attempts = 0;
  const result = await installNivoBuild({
    stop: async () => ({}),
    attempt: async () => { attempts++; return { isError: true, outcome: 'completed', stop_reason: 'timeout', verification_outcome: 'unknown' }; },
  });
  assert.equal(attempts, 1);
  assert.equal(result.outcome, 'completed');
});

test('a rejected install is not retried', async () => {
  let attempts = 0;
  const result = await installNivoBuild({
    stop: async () => ({}),
    attempt: async () => { attempts++; return { isError: true, outcome: 'rejected', error: 'Signature invalid' }; },
  });
  assert.equal(attempts, 1);
  assert.equal(result.outcome, 'rejected');
});

// Round trip between the WebAssembly build (pkg-web/) and the native build.
//
//   node scripts/web-roundtrip.mjs      (after ./scripts/build-web.sh)
//
// A browser-side device (wasm) founds a group and claims it with a
// self-update, adds a native device and a second wasm device in one commit;
// all three exchange messages; the first wasm device removes the native
// device, which can no longer read the group. Also checks device-list
// verification and authorization, linking approved from the browser, and a
// last-resort KeyPackage used for two groups. The native device is
// examples/native_peer.rs, driven over stdin/stdout.

import { spawn, execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import assert from 'node:assert/strict';

const crate = join(dirname(fileURLToPath(import.meta.url)), '..');
const wasm = await import(join(crate, 'pkg-web', 'breuer_crypto.js'));
wasm.initSync({ module: readFileSync(join(crate, 'pkg-web', 'breuer_crypto_bg.wasm')) });

const enc = new TextEncoder();
const dec = new TextDecoder();
const hex = (b) => Buffer.from(b).toString('hex');
const unhex = (s) => new Uint8Array(Buffer.from(s, 'hex'));

// --- Native peer ------------------------------------------------------------

execFileSync('cargo', ['build', '--quiet', '--example', 'native_peer'], {
  cwd: crate,
  stdio: 'inherit',
});
const child = spawn(join(crate, 'target', 'debug', 'examples', 'native_peer'), [], {
  stdio: ['pipe', 'pipe', 'inherit'],
});
const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
async function native(...args) {
  child.stdin.write(args.join(' ') + '\n');
  const { value } = await lines.next();
  const [status, ...rest] = value.split(' ');
  if (status !== 'ok') throw new Error(`native: ${value}`);
  return rest;
}

// --- Devices ----------------------------------------------------------------

const gid = enc.encode('family-0001');
const web = new wasm.WebDevice('alice', 'browser');
const web2 = new wasm.WebDevice('carol', 'laptop');
await native('new', 'bob', 'phone');

// Device lists: Alice signs hers; anyone can verify and authorize members.
const alicePk = web.generateIdentity();
const signedList = web.signDeviceList(
  1n,
  ['browser'],
  web.signaturePublicKey(),
  new BigUint64Array([1700000000n]),
);
const list = wasm.verifyDeviceList(signedList, alicePk);
assert.equal(list.userId, 'alice');
assert.equal(list.version, 1);
assert.equal(list.devices[0].deviceId, 'browser');
assert.ok(wasm.deviceListAuthorizes(list, 'browser', web.signaturePublicKey()));
assert.ok(!wasm.deviceListAuthorizes(list, 'browser', web2.signaturePublicKey()));
assert.throws(() => wasm.verifyDeviceList(signedList, alicePk, list), /not newer/);
assert.throws(() => wasm.verifyDeviceList(signedList, web2.signaturePublicKey()));

// 1. The browser founds the group and claims it at epoch 0.
web.createGroup(gid);
assert.equal(web.groupEpoch(gid), 0n);
const claim = web.selfUpdate(gid);
assert.equal(claim.epoch, 0n);
assert.equal(claim.new_epoch, 1n);
assert.equal(claim.welcome, undefined);
assert.ok(web.hasPendingCommit(gid));
assert.equal(web.mergePendingCommit(gid), 1n);
assert.ok(!web.hasPendingCommit(gid));

// 2. One commit adds the native phone and a second browser device.
const nativeKp = unhex((await native('key_package'))[0]);
const add = web.addDevices(gid, [nativeKp, web2.generateKeyPackage()]);
assert.equal(add.epoch, 1n);
assert.throws(() => web.encryptMessage(gid, enc.encode('too early')), /pending/i);
assert.equal(web.mergePendingCommit(gid), 2n);
const [joinedGid, joinedEpoch] = await native('join', hex(add.welcome));
assert.equal(joinedGid, hex(gid));
assert.equal(joinedEpoch, '2');
const joined = web2.joinGroup(add.welcome);
assert.equal(joined.epoch, 2n);
assert.equal(joined.added_by_device_id, 'browser');
assert.deepEqual(
  joined.members.map((m) => `${m.userId}/${m.deviceId}`).sort(),
  ['alice/browser', 'bob/phone', 'carol/laptop'],
);
const members = web.groupMembers(gid);
assert.equal(members.length, 3);
assert.ok(members.every((m) => m.signaturePublicKey.length === 32));
assert.ok(web.isGroupActive(gid));
assert.deepEqual(web.groupIds().map(hex), [hex(gid)]);

// 3. All three exchange messages.
async function nativeReads(message, text, from) {
  const [kind, plain, user, device] = await native('process', hex(gid), hex(message));
  assert.equal(kind, 'application');
  assert.equal(dec.decode(unhex(plain)), text);
  assert.equal(`${user}/${device}`, from);
}
function webReads(dev, message, text, from, group = gid) {
  const p = dev.processMessage(group, message);
  assert.equal(p.kind, 'application');
  assert.equal(dec.decode(p.plaintext), text);
  assert.equal(`${p.sender_user_id}/${p.sender_device_id}`, from);
}

let m = web.encryptMessage(gid, enc.encode('hello from the browser'));
await nativeReads(m, 'hello from the browser', 'alice/browser');
webReads(web2, m, 'hello from the browser', 'alice/browser');

m = unhex((await native('encrypt', hex(gid), hex(enc.encode('hello from the phone'))))[0]);
webReads(web, m, 'hello from the phone', 'bob/phone');
webReads(web2, m, 'hello from the phone', 'bob/phone');

m = web2.encryptMessage(gid, enc.encode('hello from the laptop'));
webReads(web, m, 'hello from the laptop', 'carol/laptop');
await nativeReads(m, 'hello from the laptop', 'carol/laptop');

// 4. The browser removes the native phone.
const removal = web.removeDevices(gid, [{ userId: 'bob', deviceId: 'phone' }]);
assert.equal(removal.welcome, undefined);
assert.equal(web.mergePendingCommit(gid), 3n);
const seen = web2.processMessage(gid, removal.commit);
assert.equal(seen.kind, 'commit');
assert.equal(seen.epoch, 3n);
assert.deepEqual(
  seen.removed.map((x) => `${x.userId}/${x.deviceId}`),
  ['bob/phone'],
);
assert.equal(seen.added.length, 0);
const [kind, epoch, selfRemoved] = await native('process', hex(gid), hex(removal.commit));
assert.deepEqual([kind, epoch, selfRemoved], ['commit', '3', '1']);
assert.deepEqual(await native('active', hex(gid)), ['0']);
assert.equal(web.groupMembers(gid).length, 2);

m = web.encryptMessage(gid, enc.encode('after removal'));
webReads(web2, m, 'after removal', 'alice/browser');
await assert.rejects(native('process', hex(gid), hex(m)));

// 5. A lost commit race: clear and retry.
const raceA = web.selfUpdate(gid);
const raceB = web2.selfUpdate(gid);
assert.equal(web.mergePendingCommit(gid), 4n); // the server accepted A
web2.clearPendingCommit(gid);
assert.equal(web2.processMessage(gid, raceA.commit).epoch, 4n);
assert.equal(web.processMessage(gid, raceA.commit).kind, 'stale');
void raceB;

// 6. Linking approved from the browser.
const requester = new wasm.WebLinkRequester('phone2');
const backupKey = wasm.backupKeyFromRecoveryCode(wasm.generateRecoveryCode());
const approval = web.approveLink(requester.request(), backupKey);
const linked = requester.complete(approval.response);
assert.equal(linked.code, approval.code);
assert.equal(linked.user_id, 'alice');
assert.deepEqual(linked.backup_key, backupKey);
const phone2 = new wasm.WebDevice('alice', 'phone2');
assert.deepEqual(phone2.setIdentitySecret(linked.identity_secret_key), alicePk);
const backup = wasm.openBackup(backupKey, web.sealBackup(backupKey, enc.encode('history')));
assert.equal(dec.decode(backup.history), 'history');

// 7. A last-resort KeyPackage serves two Welcomes.
const lastResort = phone2.generateLastResortKeyPackage();
for (const [owner, id] of [[web, 'group-a'], [web2, 'group-b']]) {
  const g = enc.encode(id);
  owner.createGroup(g);
  owner.selfUpdate(g);
  owner.mergePendingCommit(g);
  const c = owner.addDevices(g, [lastResort]);
  owner.mergePendingCommit(g);
  assert.equal(phone2.joinGroup(c.welcome).epoch, 2n);
  const from = `${owner.userId()}/${owner.deviceId()}`;
  webReads(phone2, owner.encryptMessage(g, enc.encode(id)), id, from, g);
}
assert.equal(phone2.groupIds().length, 2);

// State survives sealing.
const stateKey = wasm.generateStateKey();
const restored = wasm.WebDevice.fromSealedState(web.exportSealedState(stateKey), stateKey);
assert.equal(restored.groupEpoch(gid), 4n);
restored.deleteGroup(gid);
assert.throws(() => restored.groupEpoch(gid));

child.stdin.end();
console.log('web round trip: ok');

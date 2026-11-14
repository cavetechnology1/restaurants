'use strict';
const { createPublicKey, createHash, verify } = require('node:crypto');
const { performance } = require('node:perf_hooks');
const KIND = 'restaurants-plan';
const DOMAIN = 'cave-restaurants-plan-v1';
const NAMESPACE = 'restaurants-v1';
const FREE = Object.freeze({planId: 'free_offline', onlinePlan: false,
  offlineCore: true, features: Object.freeze([])});
const id = x => typeof x === 'string' && /^[A-Za-z0-9:_-]{1,128}$/.test(x);
const time = x => Number.isSafeInteger(x) && x >= 0;
const digest = x => typeof x === 'string' && /^[a-f0-9]{64}$/.test(x);
const noAddons = x => !Object.hasOwn(x, 'addons') && !Object.hasOwn(x, 'addOns');
const FIELDS = ['projectId', 'audience', 'kind', 'keyId', 'entitlementId', 'revision',
  'planId', 'organizationId', 'branchId', 'registerId', 'validFrom', 'expiresAt'];

/** Source-only, read-only optional plan contract. No server, issuance or auth SDK.
 * All factory dependencies are trusted configuration, never request data.
 * sessionLease must freshly validate central Accounts admission/revocation.
 * readSnapshot must be coherent; rows are backend-owned, not local staff data.
 * Offline business functions are unconditional and this module cannot disable them.
 */
function createRestaurantsPlanContract({enabled = false, config, sessionLease,
  store, catalog, now = () => Date.now()} = {}) {
  let trust, key, plans, readSnapshot, timeoutMs, ready = false;
  try {
    // Copy primitive configuration/catalog before any asynchronous dependency.
    trust = Object.freeze({...config});
    timeoutMs = trust.timeoutMs === undefined ? 15000 : trust.timeoutMs;
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 15000 ||
        enabled !== true || trust.product !== 'restaurants' ||
        trust.namespace !== NAMESPACE || !id(trust.projectId) ||
        ['cave-pos', 'cave-shops'].includes(trust.projectId) ||
        typeof trust.audience !== 'string' || !trust.audience || trust.audience.length > 256 ||
        !id(trust.keyId) || !trust.keyId.startsWith('restaurants:') ||
        !digest(trust.publicKeyFingerprint) ||
        !Array.isArray(trust.otherProductKeyFingerprints) ||
        trust.otherProductKeyFingerprints.length === 0 ||
        !trust.otherProductKeyFingerprints.every(digest) ||
        trust.otherProductKeyFingerprints.includes(trust.publicKeyFingerprint) ||
        typeof sessionLease !== 'function' || typeof now !== 'function' ||
        store?.projectId !== trust.projectId || store?.namespace !== NAMESPACE ||
        typeof store.readSnapshot !== 'function' || !(catalog instanceof Map)) return async () => FREE;
    key = createPublicKey(trust.publicKey);
    if (key.asymmetricKeyType !== 'rsa' || key.asymmetricKeyDetails.modulusLength < 2048 ||
        createHash('sha256').update(key.export({type: 'spki', format: 'der'})).digest('hex') !== trust.publicKeyFingerprint) return async () => FREE;
    readSnapshot = store.readSnapshot.bind(store);
    plans = new Map();
    for (const [planId, plan] of catalog) {
      if (!id(planId) || planId === FREE.planId || !plan || !noAddons(plan) ||
          Object.keys(plan).some(k => !['enabled', 'features'].includes(k)) ||
          plan.enabled !== true || !Array.isArray(plan.features) ||
          !plan.features.every(f => typeof f === 'string' && /^[A-Z0-9_]{1,64}$/.test(f))) continue;
      plans.set(planId, Object.freeze([...new Set(plan.features)]));
    }
    ready = true;
  } catch (_) { /* All invalid/unavailable composition is offline-only. */ }
  return async (request = {}) => {
    if (!request || typeof request !== 'object' || Array.isArray(request)) return FREE;
    const {bearer, installationId, signedEntitlement} = request;
    if (!ready || typeof bearer !== 'string' || !bearer || bearer.length > 16384 ||
        !id(installationId) || typeof signedEntitlement !== 'string' || signedEntitlement.length > 32768) return FREE;
    // Total deadline, not a fresh timeout for each port. Read-only work already
    // in flight cannot be canceled; guards prevent late callbacks/reads/grants.
    const started = performance.now();
    let expired = false, timer;
    const assertCurrent = () => {
      if (expired || performance.now() - started >= timeoutMs) {
        expired = true;
        throw new Error('Restaurants plan deadline exceeded');
      }
    };
    const port = async fn => {
      assertCurrent();
      const value = await fn();
      assertCurrent();
      return value;
    };
    const deadline = new Promise(resolve => {
      timer = setTimeout(() => { expired = true; resolve(FREE); }, timeoutMs);
    });
    const resolvePlan = async () => {
    try {
      assertCurrent();
      const parts = signedEntitlement.split('.');
      if (parts.length !== 2 || !parts.every(p => /^[A-Za-z0-9_-]+$/.test(p)) ||
          !verify('RSA-SHA256', Buffer.from(`${DOMAIN}.${parts[0]}`), key,
            Buffer.from(parts[1], 'base64url'))) return FREE;
      const claim = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
      if (!claim || Array.isArray(claim) || !noAddons(claim) ||
          claim.projectId !== trust.projectId || claim.audience !== trust.audience ||
          claim.kind !== KIND || claim.keyId !== trust.keyId ||
          !['entitlementId', 'planId', 'organizationId', 'branchId', 'registerId'].every(k => id(claim[k])) ||
          !Number.isSafeInteger(claim.revision) || claim.revision < 1 ||
          !time(claim.validFrom) || !time(claim.expiresAt) || claim.expiresAt <= claim.validFrom ||
          !plans.has(claim.planId)) return FREE;
      const expected = Object.freeze(Object.fromEntries(FIELDS.map(k => [k, claim[k]])));
      const lease = await port(() => sessionLease(bearer));
      // Identity/profile comes only from canonical Accounts admission, not local
      // owner roles, request-supplied UIDs or membership in another product.
      if (!lease || lease.projectId !== trust.projectId || lease.audience !== trust.audience ||
          lease.kind !== 'restaurants-session' || lease.admissionState !== 'central-managed' ||
          !id(lease.productUid) || !id(lease.centralUid) || !id(lease.sessionId) ||
          !Number.isSafeInteger(lease.admissionRevision) || lease.admissionRevision < 1 || !time(lease.expiresAt)) return FREE;
      const admitted = Object.freeze({productUid: lease.productUid, centralUid: lease.centralUid,
        sessionId: lease.sessionId, admissionRevision: lease.admissionRevision, expiresAt: lease.expiresAt});
      const active = row => !!row && row.projectId === trust.projectId &&
        row.namespace === NAMESPACE && row.state === 'active' && row.revokedAt === null;
      const allowed = await port(() => readSnapshot(async reader => {
        assertCurrent();
        if (typeof reader?.get !== 'function') return false;
        const get = path => port(() => reader.get(path));
        const installation = await get(`restaurantsInstallations/${installationId}`);
        if (!active(installation) || installation.installationId !== installationId ||
            !['organizationId', 'branchId', 'registerId'].every(k => installation[k] === expected[k])) return false;
        const organization = await get(`restaurantsOrganizations/${expected.organizationId}`);
        const branch = await get(`restaurantsBranches/${expected.branchId}`);
        const register = await get(`restaurantsRegisters/${expected.registerId}`);
        const membership = await get(`restaurantsMemberships/${expected.organizationId}/users/${admitted.productUid}`);
        const entitlement = await get(`restaurantsEntitlements/${expected.entitlementId}`);
        if (![organization, branch, register, membership, entitlement].every(active) ||
            organization.organizationId !== expected.organizationId ||
            branch.branchId !== expected.branchId || branch.organizationId !== expected.organizationId ||
            register.registerId !== expected.registerId || register.organizationId !== expected.organizationId ||
            register.branchId !== expected.branchId || register.installationId !== installationId ||
            membership.productUid !== admitted.productUid || membership.organizationId !== expected.organizationId ||
            !Array.isArray(membership.allowedRegisterIds) || !membership.allowedRegisterIds.every(id) ||
            !membership.allowedRegisterIds.includes(expected.registerId) || !noAddons(entitlement) ||
            !FIELDS.every(k => entitlement[k] === expected[k])) return false;
        assertCurrent();
        return true;
      }));
      if (allowed !== true) return FREE;
      // Membership I/O can outlive revocation or account retirement. Ask the
      // authoritative admission adapter again; do not trust the earlier lease.
      const current = await port(() => sessionLease(bearer));
      if (!current || current.projectId !== trust.projectId || current.audience !== trust.audience ||
          current.kind !== 'restaurants-session' || current.admissionState !== 'central-managed' ||
          !['productUid', 'centralUid', 'sessionId', 'admissionRevision'].every(k => current[k] === admitted[k]) ||
          !time(current.expiresAt)) return FREE;
      // Recheck time after every awaited source has completed. No cached grant.
      const at = now();
      if (allowed !== true || !time(at) || at < expected.validFrom ||
          at >= expected.expiresAt || at >= admitted.expiresAt || at >= current.expiresAt) return FREE;
      assertCurrent();
      return Object.freeze({planId: expected.planId, onlinePlan: true,
        offlineCore: true, features: plans.get(expected.planId)});
    } catch (_) { return FREE; }
    };
    try {
      return await Promise.race([resolvePlan(), deadline]);
    } finally {
      expired = true;
      clearTimeout(timer);
    }
  };
}
module.exports = {createRestaurantsPlanContract, FREE};

'use strict';
// Injected adapter only. This module never imports/initializes an SDK, resolves
// credentials, selects an environment project, or opens a network connection.
const NAMESPACE = 'restaurants-v1';
const ID = /^[A-Za-z0-9:_-]{1,128}$/;
const READ_COLLECTIONS = new Set(['restaurantsInstallations', 'restaurantsOrganizations',
  'restaurantsBranches', 'restaurantsRegisters', 'restaurantsEntitlements',
  'restaurantsEntitlementOperations', 'restaurantsLifecycleApprovals',
  'restaurantsLifecycleOperators', 'restaurantsLifecycleProposals', 'restaurantsLifecycleApprovalAudits']);
const WRITE_COLLECTIONS = new Set(['restaurantsEntitlements', 'restaurantsEntitlementOperations']);
function reject(message) { throw new Error(`Restaurants store: ${message}`); }
function pathAllowed(path, write = false) {
  if (typeof path !== 'string') reject('invalid document path');
  const p = path.split('/');
  if (p.length === 2 && ID.test(p[1]) &&
      (write ? WRITE_COLLECTIONS : READ_COLLECTIONS).has(p[0])) return;
  if (!write && p.length === 4 && p[0] === 'restaurantsMemberships' &&
      ID.test(p[1]) && p[2] === 'users' && ID.test(p[3])) return;
  reject('document path not allowed');
}
function copyData(value) {
  let nodes = 0;
  const ancestors = new Set();
  function copy(v, depth) {
    if (++nodes > 10000 || depth > 24) reject('document too complex');
    if (v === null || typeof v === 'boolean') return v;
    if (typeof v === 'string') {
      if (v.length > 65536) reject('string too large');
      return v;
    }
    if (typeof v === 'number' && Number.isSafeInteger(v)) return v;
    if (!v || typeof v !== 'object' || ancestors.has(v)) reject('non-JSON document');
    const array = Array.isArray(v);
    if (!array && ![Object.prototype, null].includes(Object.getPrototypeOf(v))) reject('SDK objects forbidden');
    ancestors.add(v);
    const out = array ? [] : {};
    for (const key of Object.keys(v)) {
      if (['__proto__', 'prototype', 'constructor'].includes(key)) reject('unsafe field');
      const descriptor = Object.getOwnPropertyDescriptor(v, key);
      if (!descriptor || !Object.hasOwn(descriptor, 'value')) reject('accessors forbidden');
      out[key] = copy(descriptor.value, depth + 1);
    }
    ancestors.delete(v);
    return Object.freeze(out);
  }
  const result = copy(value, 0);
  if (Buffer.byteLength(JSON.stringify(result)) > 131072) reject('document too large');
  return result;
}
function createRestaurantsFirestoreStore({enabled = false, config, firestore} = {}) {
  const projectId = config?.projectId;
  if (enabled !== true || config?.product !== 'restaurants' || config?.namespace !== NAMESPACE ||
      typeof projectId !== 'string' || !ID.test(projectId) ||
      ['cave-pos', 'cave-shops'].includes(projectId) ||
      !firestore || firestore.projectId !== projectId ||
      typeof firestore.doc !== 'function' || typeof firestore.runTransaction !== 'function') reject('untrusted composition');
  const doc = firestore.doc.bind(firestore), run = firestore.runTransaction.bind(firestore);
  function bound() { if (firestore.projectId !== projectId) reject('project changed'); }
  async function execute(callback, writable) {
    if (typeof callback !== 'function') reject('callback required');
    bound();
    return run(async sdkTransaction => {
      let alive = true, writing = false, pending = 0;
      function live() { if (!alive) reject('retired transaction'); bound(); }
      const facade = {
        async get(path) {
          live(); pathAllowed(path);
          if (writing) reject('reads must precede writes');
          pending++;
          try {
            const snapshot = await sdkTransaction.get(doc(path));
            live();
            if (snapshot?.exists === false) return undefined;
            if (snapshot?.exists !== true || typeof snapshot.data !== 'function') reject('invalid snapshot');
            return copyData(snapshot.data());
          } finally { pending--; }
        },
      };
      if (writable) facade.set = (path, data) => {
        live(); pathAllowed(path, true);
        if (pending) reject('await all reads before writing');
        const frozen = copyData(data);
        if (!frozen || Array.isArray(frozen) || frozen.projectId !== projectId ||
            frozen.namespace !== NAMESPACE) reject('foreign write');
        writing = true;
        // Replace only. No deletes, merges, transforms or SDK handles exposed.
        sdkTransaction.set(doc(path), frozen);
      };
      Object.freeze(facade);
      try {
        const result = await callback(facade);
        live();
        if (pending) reject('unawaited reads');
        return result;
      } finally { alive = false; }
    });
  }
  return Object.freeze({projectId, namespace: NAMESPACE,
    readSnapshot: callback => execute(callback, false),
    atomic: callback => execute(callback, true)});
}
module.exports = {createRestaurantsFirestoreStore};

import Foundation
import Security
import CryptoKit
import Darwin
import LocalAuthentication

// The Keychain is outside the product database/ZIP. This is logical app custody,
// not hardware attestation or protection against a privileged full-system rollback.
enum CloudPaidCustodyError: Error { case unavailable, malformed, missingState, conflict
  case keychain(Int) }

struct CloudPaidNativeScope {
  let target: String, organization: String, product: String, instance: String
  init(_ value: Any, product expected: String) throws {
    guard let p = value as? [String: Any], Set(p.keys) == ["targetBinding", "organization", "product", "instance"],
      let target = p["targetBinding"] as? String, target.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
      let org = p["organization"] as? String, let product = p["product"] as? String, product == expected,
      let instance = p["instance"] as? String, Self.id(org), Self.id(instance) else { throw CloudPaidCustodyError.malformed }
    self.target = target; self.organization = org; self.product = product; self.instance = instance
  }
  static func id(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil &&
      !["__proto__", "prototype", "constructor", "toString", "valueOf", "hasOwnProperty"].contains(value)
  }
  var json: [String: Any] { ["targetBinding": target, "organization": organization, "product": product, "instance": instance] }
  var key: String { get throws { try CloudPaidNativeStore.digest(CloudPaidNativeStore.encode(json)) } }
}

final class CloudPaidNativeStore {
  let product: String
  private let bundle: String
  private let storageNamespace: String
  private var approvedAccessGroup: String?
  private let queue = DispatchQueue(label: "technology.cave.paid-custody.serial")
  init(product: String, bundle: String) { self.product = product; self.bundle = bundle; self.storageNamespace = bundle }
  #if CAVE_PAID_CUSTODY_QUALIFICATION
  // Standalone qualification can touch only its freshly generated namespace.
  // This initializer is absent from application builds and from the channel.
  init(qualificationProduct product: String, namespace: String) throws {
    let prefix = "technology.cave." + product + ".paid-custody-fixture."
    guard ["pos", "restaurants"].contains(product), namespace.hasPrefix(prefix), UUID(uuidString: String(namespace.dropFirst(prefix.count))) != nil else { throw CloudPaidCustodyError.malformed }
    self.product = product; self.bundle = "technology.cave." + product; self.storageNamespace = namespace
  }
  #endif
  static func encode(_ value: Any) throws -> Data {
    guard JSONSerialization.isValidJSONObject(value) else { throw CloudPaidCustodyError.malformed }
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    guard data.count <= 262144 else { throw CloudPaidCustodyError.malformed }
    return data
  }
  static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
  static func b64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
  static func unb64(_ value: String, max: Int) throws -> Data {
    guard value.count <= max, !value.isEmpty, value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
      let data = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - value.count % 4) % 4)), b64(data) == value else { throw CloudPaidCustodyError.malformed }
    return data
  }
  static func integer(_ value: Any?) throws -> Int64 {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
      number.doubleValue >= 0, number.doubleValue <= 9007199254740991, number.doubleValue.rounded(.down) == number.doubleValue else { throw CloudPaidCustodyError.malformed }
    return number.int64Value
  }
  static func increment(_ value: Any?) throws -> Int64 {
    let current = try integer(value)
    guard current < 9007199254740991 else { throw CloudPaidCustodyError.conflict }
    return current + 1
  }
  static func clock() throws -> [String: Any] {
    var count = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &count, nil, 0) == 0, count > 1, count <= 128 else { throw CloudPaidCustodyError.unavailable }
    var bytes = [CChar](repeating: 0, count: count)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0 else { throw CloudPaidCustodyError.unavailable }
    let boot = String(cString: bytes)
    guard UUID(uuidString: boot) != nil else { throw CloudPaidCustodyError.unavailable }
    var base = mach_timebase_info_data_t()
    guard mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { throw CloudPaidCustodyError.unavailable }
    // mach_continuous_time includes sleep. Wall-clock edits never extend a lease.
    let ms = (Double(mach_continuous_time()) * Double(base.numer) / Double(base.denom) / 1000000).rounded(.down)
    guard ms.isFinite, ms >= 0, ms <= 9007199254740991 else { throw CloudPaidCustodyError.unavailable }
    return ["boot": boot, "continuousMs": Int64(ms)]
  }
  private func requireSigningProfile() throws {
    #if CAVE_PAID_CUSTODY_QUALIFICATION
    if storageNamespace != bundle { return } // ONLY the fresh fixture initializer.
    #endif
    // The prefix is reviewed public configuration, not assumed to be Team ID.
    // Empty default metadata denies before Keychain, lock path or clock access.
    let info = Bundle.main.infoDictionary ?? [:]
    guard Bundle.main.bundleIdentifier == bundle,
      let expectedApplication = info["CavePaidApplicationIdentifier"] as? String,
      let expectedGroup = info["CavePaidKeychainAccessGroup"] as? String,
      expectedApplication.hasSuffix("." + bundle), expectedApplication.count > bundle.count + 1,
      expectedApplication.count <= 256, expectedGroup.count <= 256, !expectedGroup.isEmpty,
      expectedApplication.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil,
      expectedGroup.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else { throw CloudPaidCustodyError.unavailable }
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code = code,
      SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess else { throw CloudPaidCustodyError.unavailable }
    var signing: CFDictionary?
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode = staticCode,
      SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
      let signed = signing as? [String: Any], signed[kSecCodeInfoIdentifier as String] as? String == bundle,
      let entitlements = signed[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
      entitlements["com.apple.application-identifier"] as? String == expectedApplication else { throw CloudPaidCustodyError.unavailable }
    let groups = entitlements["keychain-access-groups"] as? [String] ?? []
    guard groups.contains(expectedGroup) || expectedGroup == expectedApplication else { throw CloudPaidCustodyError.unavailable }
    approvedAccessGroup = expectedGroup
  }
  private static func noninteractive() -> LAContext {
    let context = LAContext(); context.interactionNotAllowed = true; return context
  }
  private func accessGroup(_ query: [String: Any]) -> [String: Any] {
    var query = query
    if let group = approvedAccessGroup { query[kSecAttrAccessGroup as String] = group }
    return query
  }
  private func baseQuery(_ root: String) -> [String: Any] {
    accessGroup([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: storageNamespace + ".cloud-paid-state.v3",
     kSecAttrAccount as String: root, kSecUseDataProtectionKeychain as String: true, kSecAttrSynchronizable as String: false, kSecUseAuthenticationContext as String: Self.noninteractive()])
  }
  private func keyTag(_ root: String, _ suffix: String) -> Data { Data((storageNamespace + ".cloud-paid-key.v3." + root + "." + suffix).utf8) }
  private func key(_ tag: Data) throws -> SecKey? {
    var result: CFTypeRef?
    let status = SecItemCopyMatching(accessGroup([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag,
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
      kSecReturnRef as String: true, kSecUseDataProtectionKeychain as String: true, kSecAttrSynchronizable as String: false, kSecUseAuthenticationContext as String: Self.noninteractive()]) as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw CloudPaidCustodyError.keychain(Int(status)) }
    guard let result = result, CFGetTypeID(result) == SecKeyGetTypeID() else { throw CloudPaidCustodyError.unavailable }
    return (result as! SecKey)
  }
  private func createKey(_ tag: Data) throws -> SecKey {
    // No fallback/export/reset. Software P256 Keychain custody works on supported
    // Intel and Apple Silicon Macs; no Secure Enclave attestation is claimed.
    var error: Unmanaged<CFError>?
    let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256,
      kSecUseDataProtectionKeychain as String: true, kSecUseAuthenticationContext as String: Self.noninteractive(), kSecPrivateKeyAttrs as String: accessGroup([
        kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag, kSecAttrIsExtractable as String: false,
        kSecAttrCanSign as String: true, kSecAttrSynchronizable as String: false,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly])]
    guard let result = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else { throw CloudPaidCustodyError.keychain(error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? -1) }
    return result
  }
  static func publicJwk(_ key: SecKey) throws -> [String: String] {
    var error: Unmanaged<CFError>?
    guard let publicKey = SecKeyCopyPublicKey(key), let data = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?, data.count == 65, data.first == 4 else { throw CloudPaidCustodyError.unavailable }
    return ["crv": "P-256", "kty": "EC", "x": b64(data.subdata(in: 1..<33)), "y": b64(data.subdata(in: 33..<65))]
  }
  static func device(_ jwk: [String: String]) throws -> String { b64(Data(SHA256.hash(data: try encode(jwk)))) }
  private func readRoot(_ root: String) throws -> [String: Any]? {
    var query = baseQuery(root); query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    let marker = try key(keyTag(root, "marker"))
    if status == errSecItemNotFound {
      if marker != nil { throw CloudPaidCustodyError.missingState }
      return nil
    }
    guard status == errSecSuccess else { throw CloudPaidCustodyError.keychain(Int(status)) }
    guard let data = result as? Data, data.count <= 262144,
      let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(value.keys) == ["schema", "marker", "version", "active", "records"], try Self.integer(value["schema"]) == 1,
      let marker = marker, let markerId = value["marker"] as? String, markerId == (try Self.device(Self.publicJwk(marker))),
      let records = value["records"] as? [String: Any], records.count <= 8 else { throw CloudPaidCustodyError.missingState }
    _ = try Self.integer(value["version"])
    if !(value["active"] is NSNull) {
      guard let selected = value["active"] as? String, records[selected] != nil else { throw CloudPaidCustodyError.missingState }
    }
    return value
  }
  private func saveRoot(_ root: String, _ value: [String: Any], create: Bool = false) throws {
    let data = try Self.encode(value)
    if create {
      var query = baseQuery(root); query[kSecValueData as String] = data
      query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let status = SecItemAdd(query as CFDictionary, nil)
      guard status == errSecSuccess else { throw CloudPaidCustodyError.keychain(Int(status)) }
    } else {
      let status = SecItemUpdate(baseQuery(root) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      guard status == errSecSuccess else { throw CloudPaidCustodyError.keychain(Int(status)) }
    }
  }
  private func rootId(_ target: String) throws -> String {
    guard target.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw CloudPaidCustodyError.malformed }
    return Self.digest(Data((target + "\u{0}" + product).utf8))
  }
  private func locked<T>(_ root: String, _ work: () throws -> T) throws -> T {
    // flock spans the Keychain read/update, providing CAS across app processes.
    // The lock has no entitlement contents and is never a reset mechanism.
    let files = FileManager.default
    guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw CloudPaidCustodyError.unavailable }
    let directory = support.appendingPathComponent(storageNamespace + ".cloud-paid-locks", isDirectory: true)
    if !files.fileExists(atPath: directory.path) { try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
    let attrs = try files.attributesOfItem(atPath: directory.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory, (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(), ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o077 == 0 else { throw CloudPaidCustodyError.unavailable }
    let fd = open(directory.appendingPathComponent(root + ".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw CloudPaidCustodyError.unavailable }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw CloudPaidCustodyError.unavailable }
    var acquired = false
    for _ in 0..<50 {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 { acquired = true; break }
      if errno != EWOULDBLOCK { throw CloudPaidCustodyError.unavailable }
      usleep(10000)
    }
    guard acquired else { throw CloudPaidCustodyError.conflict }
    defer { _ = flock(fd, LOCK_UN) }
    return try work()
  }
  private func record(_ value: Any?, scope: CloudPaidNativeScope, root: String) throws -> [String: Any]? {
    guard let value = value else { return nil }
    guard let record = value as? [String: Any], Set(record.keys) == ["scope", "version", "publicKey", "device", "state", "attempt", "receipt"],
      let key = try key(keyTag(root, scope.key)),
      let actual = record["scope"] as? [String: Any], try Self.encode(actual) == Self.encode(scope.json),
      let publicKey = record["publicKey"] as? [String: String], publicKey == (try Self.publicJwk(key)),
      record["device"] as? String == (try Self.device(publicKey)) else { throw CloudPaidCustodyError.missingState }
    _ = try Self.integer(record["version"])
    if !(record["state"] is NSNull) { try validateState(record["state"], previous: nil) }
    return record
  }
  private func external(_ record: [String: Any], _ root: [String: Any]) throws -> [String: Any] {
    var output = record; output["epoch"] = try Self.integer(root["version"]); return output
  }
  private func validateState(_ value: Any?, previous: Any?) throws {
    let keys: Set<String> = ["anchorContinuousMs", "boot", "envelope", "lastContinuousMs", "lastEffectiveAt", "paused", "payloadDigest", "revision", "revoked", "serverAt", "timeAnchor"]
    guard let state = value as? [String: Any], Set(state.keys) == keys,
      let boot = state["boot"] as? String, UUID(uuidString: boot) != nil,
      let paused = state["paused"] as? NSNumber, CFGetTypeID(paused) == CFBooleanGetTypeID(),
      let revoked = state["revoked"] as? NSNumber, CFGetTypeID(revoked) == CFBooleanGetTypeID(),
      let digest = state["payloadDigest"] as? String, digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
      state["timeAnchor"] is [String: Any] else { throw CloudPaidCustodyError.malformed }
    for name in ["anchorContinuousMs", "lastContinuousMs", "lastEffectiveAt", "revision", "serverAt"] { _ = try Self.integer(state[name]) }
    guard try Self.integer(state["revision"]) > 0, try Self.integer(state["lastContinuousMs"]) >= Self.integer(state["anchorContinuousMs"]), try Self.integer(state["lastEffectiveAt"]) >= Self.integer(state["serverAt"]), revoked.boolValue || state["envelope"] is [String: Any] else { throw CloudPaidCustodyError.malformed }
    if let old = previous as? [String: Any] {
      guard try Self.integer(state["revision"]) >= Self.integer(old["revision"]), try Self.integer(state["lastEffectiveAt"]) >= Self.integer(old["lastEffectiveAt"]), !(old["revoked"] as? Bool == true) || revoked.boolValue else { throw CloudPaidCustodyError.conflict }
      if try Self.integer(state["revision"]) == Self.integer(old["revision"]), digest != old["payloadDigest"] as? String { throw CloudPaidCustodyError.conflict }
    }
    _ = try Self.encode(state)
  }
  func execute(_ method: String, arguments: Any?) throws -> Any? {
    // Registration is inert. No secondary engine/beta/other bundle can use custody.
    guard bundle == "technology.cave." + product, ["pos", "restaurants"].contains(product) else { throw CloudPaidCustodyError.unavailable }
    return try queue.sync {
      try requireSigningProfile()
      if method == "clock" { guard arguments == nil else { throw CloudPaidCustodyError.malformed }; return try Self.clock() }
      guard let args = arguments as? [String: Any] else { throw CloudPaidCustodyError.malformed }
      if method == "readActive" || method == "pause" {
        guard Set(args.keys) == ["targetBinding", "product"], args["product"] as? String == product, let target = args["targetBinding"] as? String else { throw CloudPaidCustodyError.malformed }
        let root = try rootId(target)
        return try locked(root) {
          guard var value = try readRoot(root), var records = value["records"] as? [String: Any] else { return nil }
          if let selected = value["active"] as? String, let raw = records[selected] as? [String: Any] {
            let scope = try CloudPaidNativeScope(raw["scope"] as Any, product: product)
            guard scope.target == target, try scope.key == selected, let record = try record(raw, scope: scope, root: root) else { throw CloudPaidCustodyError.missingState }
            if method == "readActive" { return try external(record, value) }
            var next = record
            if var state = next["state"] as? [String: Any] { state["paused"] = true; next["state"] = state }
            next["version"] = try Self.increment(next["version"])
            records[selected] = next; value["records"] = records
          } else if method == "readActive" { return nil }
          // Even with no active scope, disconnect advances the root epoch so a
          // previously started delivery cannot later select a stale authority.
          value["active"] = NSNull(); value["version"] = try Self.increment(value["version"])
          try saveRoot(root, value); return nil
        }
      }
      let rawScope = ["prepare", "read"].contains(method) ? args : (args["scope"] as? [String: Any] ?? [:])
      let scope = try CloudPaidNativeScope(rawScope, product: product), root = try rootId(scope.target), scopeKey = try scope.key
      return try locked(root) {
        var value = try readRoot(root)
        if method == "prepare", value == nil {
          let marker = try createKey(keyTag(root, "marker"))
          let initial: [String: Any] = ["schema": 1, "marker": try Self.device(Self.publicJwk(marker)), "version": 0, "active": NSNull(), "records": [String: Any]()]
          try saveRoot(root, initial, create: true); value = initial
        }
        guard var current = value, var records = current["records"] as? [String: Any] else { if method == "read" { return nil }; throw CloudPaidCustodyError.missingState }
        var existing = try record(records[scopeKey], scope: scope, root: root)
        if method == "prepare", existing == nil {
          guard records.count < 8, try key(keyTag(root, scopeKey)) == nil else { throw CloudPaidCustodyError.missingState }
          let privateKey = try createKey(keyTag(root, scopeKey)), publicKey = try Self.publicJwk(privateKey)
          let initial: [String: Any] = ["scope": scope.json, "version": 0, "publicKey": publicKey, "device": try Self.device(publicKey), "state": NSNull(), "attempt": NSNull(), "receipt": NSNull()]
          records[scopeKey] = initial; current["records"] = records; current["version"] = try Self.increment(current["version"])
          try saveRoot(root, current); existing = initial
        }
        if method == "prepare" || method == "read" { return try existing.map { try external($0, current) } }
        guard var record = existing else { throw CloudPaidCustodyError.missingState }
        if method == "sign" {
          guard Set(args.keys) == ["scope", "message"], let encoded = args["message"] as? String else { throw CloudPaidCustodyError.malformed }
          let message = try Self.unb64(encoded, max: 5462), prefix = Data("CaveCloudDeviceProof/v1\u{0}".utf8)
          guard message.count <= 4096, message.starts(with: prefix), let key = try key(keyTag(root, scopeKey)), SecKeyIsAlgorithmSupported(key, .sign, .ecdsaSignatureMessageX962SHA256) else { throw CloudPaidCustodyError.malformed }
          var error: Unmanaged<CFError>?
          guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data?, signature.count >= 8, signature.count <= 72 else { throw CloudPaidCustodyError.unavailable }
          return Self.b64(signature)
        }
        if method == "prepareOperation" || method == "finishOperation" || method == "finishResolution" {
          let expectedKeys: Set<String> = method == "prepareOperation" ? ["scope", "expectedVersion", "expectedEpoch", "intent"] : method == "finishResolution" ? ["scope", "expectedVersion", "expectedEpoch", "intent", "resolution"] : ["scope", "expectedVersion", "expectedEpoch", "intent", "response"]
          guard Set(args.keys) == expectedKeys, try Self.integer(args["expectedVersion"]) == Self.integer(record["version"]), try Self.integer(args["expectedEpoch"]) == Self.integer(current["version"]),
            let intent = args["intent"] as? [String: Any], let operation = intent["operation"] as? String,
            ["license.enroll", "license.issue", "license.refresh"].contains(operation), intent["device"] as? String == record["device"] as? String,
            let request = intent["request"] as? String, CloudPaidNativeScope.id(request), let actor = intent["actor"] as? String,
            actor.range(of: "^[A-Za-z0-9:_-]{1,128}$", options: .regularExpression) != nil,
            !["__proto__", "prototype", "constructor", "toString", "valueOf", "hasOwnProperty"].contains(actor), (try Self.encode(intent)).count <= 4096 else { throw CloudPaidCustodyError.conflict }
          let shape: Set<String> = operation == "license.enroll" ? ["actor", "operation", "request", "device", "publicKey", "expectedRevision"] : ["actor", "operation", "request", "device", "order", "expectedRevision"]
          guard Set(intent.keys) == shape else { throw CloudPaidCustodyError.malformed }
          _ = try Self.integer(intent["expectedRevision"])
          if operation == "license.enroll" {
            guard try Self.integer(intent["expectedRevision"]) == 0, let jwk = intent["publicKey"] as? [String: String], jwk == record["publicKey"] as? [String: String] else { throw CloudPaidCustodyError.malformed }
          } else { guard let order = intent["order"] as? String, CloudPaidNativeScope.id(order) else { throw CloudPaidCustodyError.malformed } }
          if let previous = record["attempt"] as? [String: Any], try Self.encode(previous) != Self.encode(intent) { throw CloudPaidCustodyError.conflict }
          if let receipt = record["receipt"] as? [String: Any], let previous = receipt["intent"] as? [String: Any], previous["request"] as? String == request, try Self.encode(previous) != Self.encode(intent) { throw CloudPaidCustodyError.conflict }
          if method == "prepareOperation" {
            if let previous = record["attempt"] as? [String: Any], try Self.encode(previous) == Self.encode(intent) { return try external(record, current) }
            if let receipt = record["receipt"] as? [String: Any], let previous = receipt["intent"] as? [String: Any], try Self.encode(previous) == Self.encode(intent) { return try external(record, current) }
            record["attempt"] = intent
          } else {
            guard let previous = record["attempt"] as? [String: Any], try Self.encode(previous) == Self.encode(intent) else { throw CloudPaidCustodyError.conflict }
            if method == "finishResolution" {
              guard let resolution = args["resolution"] as? [String: Any],
                Set(resolution.keys) == ["schema", "targetBinding", "request", "device", "intentDigest", "status", "response", "closedAt"],
                try Self.integer(resolution["schema"]) == 1, resolution["targetBinding"] as? String == scope.target,
                resolution["request"] as? String == request, resolution["device"] as? String == record["device"] as? String,
                (try Self.encode(resolution)).count <= 4096 else { throw CloudPaidCustodyError.malformed }
              var stable = intent; stable.removeValue(forKey: "actor")
              var binding = scope.json; binding["actor"] = actor; binding["intent"] = stable
              guard resolution["intentDigest"] as? String == Self.digest(try Self.encode(binding)) else { throw CloudPaidCustodyError.malformed }
              let response: Any
              if resolution["status"] as? String == "closed_without_commit" {
                guard resolution["response"] is NSNull else { throw CloudPaidCustodyError.malformed }
                _ = try Self.integer(resolution["closedAt"]); response = NSNull()
              } else {
                guard resolution["status"] as? String == "committed", resolution["closedAt"] is NSNull,
                  let committed = resolution["response"] as? [String: Any],
                  committed["device"] as? String == record["device"] as? String,
                  committed["targetBinding"] as? String == scope.target, try Self.integer(committed["schema"]) == 1,
                  let replayed = committed["replayed"] as? NSNumber, CFGetTypeID(replayed) == CFBooleanGetTypeID(), !replayed.boolValue else { throw CloudPaidCustodyError.malformed }
                if operation == "license.enroll" {
                  guard Set(committed.keys) == ["schema", "targetBinding", "device", "deviceRevision", "registration", "replayed"],
                    committed["registration"] as? String == "registered", try Self.integer(committed["deviceRevision"]) == 1 else { throw CloudPaidCustodyError.malformed }
                } else {
                  guard Set(committed.keys) == ["schema", "targetBinding", "device", "issuance", "revision", "replayed"],
                    committed["issuance"] as? String == request, try Self.integer(committed["revision"]) == Self.increment(intent["expectedRevision"]) else { throw CloudPaidCustodyError.malformed }
                }
                response = committed
              }
              record["attempt"] = NSNull(); record["receipt"] = ["intent": intent, "response": response, "resolution": resolution]
            } else {
              guard let response = args["response"] as? [String: Any], (try Self.encode(response)).count <= 4096 else { throw CloudPaidCustodyError.conflict }
              record["attempt"] = NSNull(); record["receipt"] = ["intent": intent, "response": response]
            }
          }
          record["version"] = try Self.increment(record["version"]); records[scopeKey] = record; current["records"] = records; current["version"] = try Self.increment(current["version"])
          try saveRoot(root, current)
          return method == "prepareOperation" ? try external(record, current) : true
        }
        guard method == "compareAndSwap", Set(args.keys) == ["scope", "expectedVersion", "expectedEpoch", "state", "select"],
          let select = args["select"] as? NSNumber, CFGetTypeID(select) == CFBooleanGetTypeID() else { throw CloudPaidCustodyError.malformed }
        guard try Self.integer(args["expectedVersion"]) == Self.integer(record["version"]), try Self.integer(args["expectedEpoch"]) == Self.integer(current["version"]) else { return false }
        try validateState(args["state"], previous: record["state"])
        // Revoked state is terminal for this key incarnation, never reset/delete.
        if select.boolValue, (args["state"] as? [String: Any])?["revoked"] as? Bool == true { throw CloudPaidCustodyError.malformed }
        if !select.boolValue, let active = current["active"] as? String, active != scopeKey { return false }
        record["version"] = try Self.increment(record["version"]); record["state"] = args["state"]
        records[scopeKey] = record; current["records"] = records; current["version"] = try Self.increment(current["version"])
        if select.boolValue { current["active"] = scopeKey }
        else if (args["state"] as? [String: Any])?["revoked"] as? Bool == true { current["active"] = NSNull() }
        try saveRoot(root, current); return true
      }
    }
  }
}

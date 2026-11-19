import Foundation
import Security
import CryptoKit

@main struct PaidCustodyQualification {
  static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "PaidCustodyFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
  }
  static func main() {
    do { exit(Int32(try run())) }
    catch { print("Owned custody fixture setup failed"); exit(1) }
  }
  static func run() throws -> Int {
    guard CommandLine.arguments == [CommandLine.arguments[0], "--owned-fixture"] else { fatalError("Explicit --owned-fixture required; no existing namespace is accepted") }
    let namespace = "technology.cave.restaurants.paid-custody-fixture." + UUID().uuidString
    let target = CloudPaidNativeStore.digest(Data(UUID().uuidString.utf8)), scope: [String: Any] = ["targetBinding": target, "organization": "fictional_org", "product": "restaurants", "instance": "fictional_installation"]
    let root = CloudPaidNativeStore.digest(Data((target + "\u{0}restaurants").utf8))
    let scopeKey = try CloudPaidNativeScope(scope, product: "restaurants").key
    var cleanupTags = ["marker", scopeKey]
    var passed: [String] = []
    defer {
      // Delete ONLY this executable's new random namespace and exact created tags.
      // Production channel deliberately has no delete/reset command.
      _ = SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:namespace + ".cloud-paid-state.v3",kSecAttrAccount as String:root,kSecUseDataProtectionKeychain as String:true,kSecAttrSynchronizable as String:false] as CFDictionary)
      for suffix in cleanupTags {
        let tag = Data((namespace + ".cloud-paid-key.v3." + root + "." + suffix).utf8)
        _ = SecItemDelete([kSecClass as String:kSecClassKey,kSecAttrApplicationTag as String:tag,kSecUseDataProtectionKeychain as String:true,kSecAttrSynchronizable as String:false] as CFDictionary)
      }
      if let support = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first { try? FileManager.default.removeItem(at:support.appendingPathComponent(namespace + ".cloud-paid-locks")) }
    }
    do {
      let store = try CloudPaidNativeStore(qualificationProduct:"restaurants",namespace:namespace)
      try require(try store.execute("read",arguments:scope) == nil, "initial read created authority")
      let prepared = try store.execute("prepare",arguments:scope) as! [String:Any]
      let jwk = prepared["publicKey"] as! [String:String]
      let key = try P256.Signing.PublicKey(x963Representation:Data([4]) + CloudPaidNativeStore.unb64(jwk["x"]!,max:43) + CloudPaidNativeStore.unb64(jwk["y"]!,max:43))
      let message = Data("CaveCloudDeviceProof/v1\u{0}{\"fixtureOnly\":true}".utf8)
      let signature = try store.execute("sign",arguments:["scope":scope,"message":CloudPaidNativeStore.b64(message)]) as! String
      let der = try P256.Signing.ECDSASignature(derRepresentation:CloudPaidNativeStore.unb64(signature,max:96))
      try require(key.isValidSignature(der,for:message), "SecKey P256 SHA256 DER signature mismatch")
      passed.append("real_keychain_seckey_p256_der")
      let clock = try CloudPaidNativeStore.clock(), ms = try CloudPaidNativeStore.integer(clock["continuousMs"])
      let state: [String:Any] = ["envelope":["fixtureOnly":true],"timeAnchor":["fixtureOnly":true],"boot":clock["boot"]!,"anchorContinuousMs":ms,"lastContinuousMs":ms,"serverAt":10000,"lastEffectiveAt":10000,"paused":false,"revoked":false,"revision":1,"payloadDigest":String(repeating:"a",count:64)]
      let cas: [String:Any] = ["scope":scope,"expectedVersion":prepared["version"]!,"expectedEpoch":prepared["epoch"]!,"state":state,"select":true]
      try require(try store.execute("compareAndSwap",arguments:cas) as? Bool == true, "initial CAS failed")
      try require(try store.execute("compareAndSwap",arguments:cas) as? Bool == false, "stale CAS accepted")
      passed.append("persistent_version_cas")
      let reopened = try CloudPaidNativeStore(qualificationProduct:"restaurants",namespace:namespace)
      let active = try reopened.execute("readActive",arguments:["targetBinding":target,"product":"restaurants"]) as! [String:Any]
      try require(active["device"] as? String == prepared["device"] as? String, "reopen changed device")
      passed.append("reopen_preserves_device_and_state")
      let otherScope: [String:Any] = ["targetBinding":target,"organization":"fictional_org","product":"restaurants","instance":"fictional_other"]
      cleanupTags.append(try CloudPaidNativeScope(otherScope,product:"restaurants").key)
      _ = try reopened.execute("prepare",arguments:otherScope)
      var staleEpoch = cas; staleEpoch["expectedVersion"] = active["version"]; staleEpoch["expectedEpoch"] = active["epoch"]
      try require(try store.execute("compareAndSwap",arguments:staleEpoch) as? Bool == false, "foreign root epoch did not fence stale selection")
      passed.append("root_epoch_fences_other_scope")
      _ = try reopened.execute("pause",arguments:["targetBinding":target,"product":"restaurants"])
      try require(try reopened.execute("readActive",arguments:["targetBinding":target,"product":"restaurants"]) == nil, "pause kept authority selected")
      passed.append("explicit_pause_preserves_key")
      let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:namespace + ".cloud-paid-state.v3",kSecAttrAccount as String:root,kSecUseDataProtectionKeychain as String:true,kSecAttrSynchronizable as String:false]
      try require(SecItemDelete(query as CFDictionary) == errSecSuccess, "owned missing-state canary setup failed")
      var held = false
      do { _ = try reopened.execute("prepare",arguments:scope) } catch CloudPaidCustodyError.missingState { held = true }
      try require(held, "used key missing-state was reset")
      passed.append("used_key_missing_state_never_resets")
      let report: [String:Any] = ["schema":1,"fixtureOnly":true,"status":"pass","namespace":namespace,"cases":passed,"clock":clock]
      print(String(data:try CloudPaidNativeStore.encode(report),encoding:.utf8)!)
      return 0
    } catch {
      let report: [String:Any] = ["schema":1,"fixtureOnly":true,"status":"fail","namespace":namespace,"passed":passed,"error":String(describing:error)]
      print(String(data:try CloudPaidNativeStore.encode(report),encoding:.utf8)!); return 1
    }
  }
}

"""Owned synthetic files and fake subprocesses only. Never invokes an SDK/app."""
import base64
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("candidate_tool", Path(__file__).with_name("isolated_beta_macos.py"))
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)
REV = "1" * 40


class FakeRunner:
    def __init__(self, root, **faults):
        self.root, self.faults, self.records = root, faults, []
        self.pub_generated = False
        self.prepared = self.built = False
        self.environments = []

    def config_bool(self, git, key, cwd, env):
        assert git == "/trusted/git"
        assert key in {"core.sparseCheckout", "index.sparse"}
        self.records.append({"command": [git, "config", "--includes", "--type=bool", "--get", key], "state": "synthetic-effective-probe"})
        if self.faults.get("config_error"):
            raise tool.Refused("synthetic config error")
        return bool(self.faults.get("sparse") or self.faults.get("worktree_sparse") or (self.faults.get("index_sparse") and key == "index.sparse"))

    def run(self, args, cwd, env):
        self.environments.append(dict(env))
        self.records.append({"command": args, "exit": 0, "stdout": "", "stderr": ""})
        assert Path(args[0]).is_absolute()
        assert env["PATH"] == tool.TRUSTED_PATH
        assert "CUSTOM_COMPILER_SECRET" not in env
        args = [Path(args[0]).name, *args[1:]]
        f = self.faults
        if args[0] == "git":
            if args[1:3] == ["rev-parse", "--show-toplevel"]:
                return str(self.root.parent if f.get("git_root") else self.root), ""
            if args[1:3] == ["ls-files", "-v"]:
                return ("h pubspec.yaml\0" if f.get("hidden_index") else "H pubspec.yaml\0"), ""
            if args[1:4] == ["rev-parse", "--abbrev-ref", "HEAD"]:
                return ("main" if f.get("attached") else "HEAD"), ""
            if args[1:3] == ["ls-files", "--others"]:
                if self.pub_generated:
                    names = []
                    for base, dirs, files in os.walk(self.root, followlinks=False):
                        for name in files + [d for d in dirs if (Path(base) / d).is_symlink()]:
                            path = Path(base) / name
                            relative = path.relative_to(self.root).as_posix()
                            if relative not in {".git", "pubspec.yaml", "pubspec.lock", "macos/Podfile.lock", "macos/Runner/Configs/Beta.xcconfig", "macos/Runner/Release.entitlements", "sentinel"}:
                                names.append(relative)
                    return "\0".join(names), ""
                return ("assets/ignored-secret.png\0" if f.get("ignored_input") else ""), ""
            if args[1:3] == ["rev-parse", "HEAD"]:
                return REV, ""
            if args[1:3] == ["rev-parse", "HEAD^{tree}"]:
                return "2" * 40, ""
            if args[1] == "status":
                return (" M macos/Podfile.lock" if f.get("dirty") or (self.prepared and f.get("prepare_drift")) or (self.built and f.get("build_drift")) else ""), ""
            return "tracked", ""
        if args[0] == "xcodebuild" and "-showBuildSettings" in args:
            assert args == ["xcodebuild", "-workspace", str(self.root / "macos/Runner.xcworkspace"),
                            "-scheme", "Runner", "-configuration", "Release",
                            "-destination", "generic/platform=macOS",
                            "-derivedDataPath", str(self.root / "build/macos"), "-showBuildSettings"]
            assert env["XCODE_XCCONFIG_FILE"] == str(self.root / "macos/Runner/Configs/Beta.xcconfig")
            settings = {"CONFIGURATION": "Release", "PRODUCT_BUNDLE_IDENTIFIER": tool.APP_ID,
                        "PRODUCT_NAME": tool.NAME, "EXECUTABLE_NAME": tool.NAME,
                        "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO", "CODE_SIGN_IDENTITY": "-",
                        "CODE_SIGN_ENTITLEMENTS": "Runner/Release.entitlements", "MACOSX_DEPLOYMENT_TARGET": "12.0",
                        "SRCROOT": str(self.root / "macos"), "ENABLE_HARDENED_RUNTIME": "NO"}
            if f.get("paid_empty_metadata"):
                settings.update({key: "" for key in tool.PAID_METADATA_KEYS})
            settings.update(f.get("paid_effective_metadata", {}))
            if f.get("base_injection"): settings["CODE_SIGN_INJECT_BASE_ENTITLEMENTS"] = "YES"
            if f.get("missing_injection"): settings.pop("CODE_SIGN_INJECT_BASE_ENTITLEMENTS")
            if f.get("effective_identity"): settings["PRODUCT_BUNDLE_IDENTIFIER"] = "canonical"
            if f.get("effective_entitlements"): settings["CODE_SIGN_ENTITLEMENTS"] = "Runner/DebugProfile.entitlements"
            if f.get("effective_source"): settings["SRCROOT"] = str(self.root.parent)
            if f.get("hardened_runtime"): settings["ENABLE_HARDENED_RUNTIME"] = "YES"
            if f.get("changed_settings") and self.built: settings["SYNTHETIC_UNEXPECTED"] = "changed"
            output = "Build settings for action build and target Runner:\n" + "\n".join("    " + k + " = " + v for k, v in settings.items())
            if f.get("duplicate_runner"): output += "\n" + output
            return output, ""
        if args[:3] == ["flutter", "config", "--machine"]:
            return json.dumps({"build-dir": "elsewhere" if f.get("custom_dir") else "build"}), ""
        if args[:2] == ["flutter", "--version"]:
            values = dict(tool.SDK_VERSION)
            if f.get("sdk_version"):
                values["frameworkRevision"] = "f" * 40
            return json.dumps(values), ""
        if args[:3] == ["flutter", "pub", "get"] and f.get("platform_outputs"):
            for name in tool.GENERATED_PLATFORM_FILES:
                path = self.root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("synthetic generated bytes")
            cache = self.root / ".dart_tool/cache/synthetic_plugin"
            cache.mkdir(parents=True)
            plugins = {platform: [{"name": "synthetic_plugin", "path": str(cache) + "/", "native_build": True, "dependencies": [], "dev_dependency": False}] for platform in ("linux", "windows")}
            for platform in plugins:
                link = self.root / platform / "flutter/ephemeral/.plugin_symlinks/synthetic_plugin"
                link.parent.mkdir(parents=True)
                link.symlink_to(str(cache) + "/")
            package_config = {"configVersion": 2, "packages": [{"name": "synthetic_plugin", "rootUri": cache.as_uri() + "/"}]}
            fault = f.get("platform_fault")
            if fault == "duplicate_name": plugins["linux"].append(dict(plugins["linux"][0]))
            if fault == "duplicate_target": plugins["linux"].append({**plugins["linux"][0], "name": "other_plugin"})
            if fault == "malformed_name": plugins["linux"][0]["name"] = "../synthetic_plugin"
            if fault == "malformed_path": plugins["linux"][0]["path"] = "relative/path"
            if fault == "wrong_platform": plugins["linux"] = []
            if fault == "package_root": package_config["packages"][0]["rootUri"] = self.root.as_uri() + "/"
            if fault == "duplicate_package": package_config["packages"].append(dict(package_config["packages"][0]))
            if fault == "unlocked":
                for platform in plugins:
                    plugins[platform][0]["name"] = "unlocked"
                    link = self.root / platform / "flutter/ephemeral/.plugin_symlinks/synthetic_plugin"
                    link.rename(link.with_name("unlocked"))
                package_config["packages"][0]["name"] = "unlocked"
            descriptor = json.dumps({"plugins": plugins})
            if fault == "duplicate_json": descriptor = '{"plugins": {}, "plugins": ' + json.dumps(plugins) + '}'
            (self.root / ".flutter-plugins-dependencies").write_text(descriptor)
            (self.root / ".dart_tool/package_config.json").write_text(json.dumps(package_config))
            if fault in {"java_neighbor", "ios_neighbor", "ephemeral_neighbor", "nested_plugin"}:
                neighbor = {"java_neighbor": "android/app/src/main/java/io/flutter/plugins/Other.java", "ios_neighbor": "ios/Flutter/ephemeral/extra.py", "ephemeral_neighbor": "linux/flutter/ephemeral/extra.txt", "nested_plugin": "windows/flutter/ephemeral/.plugin_symlinks/extra/nested"}[fault]
                path = self.root / neighbor; path.parent.mkdir(parents=True, exist_ok=True); path.write_text("preserve neighbor")
            if fault in {"regular_link", "wrong_link", "missing_link"}:
                link = self.root / "linux/flutter/ephemeral/.plugin_symlinks/synthetic_plugin"
                link.unlink()
                if fault == "regular_link": link.write_text("preserve regular")
                else: link.symlink_to(self.root if fault == "wrong_link" else self.root / "missing")
            if fault == "exact_symlink":
                path = self.root / "android/local.properties"; path.unlink(); path.symlink_to(self.root / "sentinel")
            if fault == "parent_symlink":
                directory = self.root / "ios/Runner"; target = self.root / ".dart_tool/runner"
                directory.rename(target); directory.symlink_to(target)
            self.pub_generated = True
            return "", ""
        if args[:3] == ["flutter", "build", "macos"]:
            if f.get("platform_fault") == "later_change":
                (self.root / "android/local.properties").write_text("changed after pub")
            assert env["XCODE_XCCONFIG_FILE"] == str(self.root / "macos/Runner/Configs/Beta.xcconfig")
            assert "--target=lib/main.dart" in args
            assert "--dart-define=" + tool.PURPOSE + "=isolated-beta" in args
            generated = self.root / "macos/Flutter/ephemeral/Flutter-Generated.xcconfig"
            generated.parent.mkdir(parents=True, exist_ok=True)
            defines = list(tool.DEFINES) + ["FLUTTER_BUILD_NAME=1.2.3", "FLUTTER_BUILD_NUMBER=9"] + [k + "=" + v for k, v in tool.FRAMEWORK_DEFINES.items()] + (["CAVE_POS_QA=true"] if f.get("flags") else [])
            for key, expected in [("FLUTTER_BUILD_NAME", "1.2.3"), ("FLUTTER_BUILD_NUMBER", "9")]:
                if f.get("missing_" + key):
                    defines.remove(key + "=" + expected)
                if f.get("wrong_" + key):
                    defines[defines.index(key + "=" + expected)] = key + "=wrong"
            if f.get("runtime_features"):
                defines.append("FLUTTER_ENABLED_FEATURE_FLAGS=windowing")
            if f.get("default_flavor"):
                defines.append("FLUTTER_APP_FLAVOR=other")
            if f.get("metadata_duplicate"):
                defines.append("FLUTTER_VERSION=3.47.6")
            if f.get("metadata_wrong"):
                defines[defines.index("FLUTTER_VERSION=3.47.6")] = "FLUTTER_VERSION=wrong"
            if f.get("metadata_missing"):
                defines.remove("FLUTTER_VERSION=3.47.6")
            if f.get("metadata_unknown"):
                defines.append("FLUTTER_UNREVIEWED=value")
            if f.get("paid_flag"):
                defines[defines.index("CAVE_NATIVE_PAID_DELIVERY_ENABLED=false")] = "CAVE_NATIVE_PAID_DELIVERY_ENABLED=true"
            defines += [key + "=" + value for key, value in f.get("paid_generated_metadata", {}).items()]
            values = {"FLUTTER_APPLICATION_PATH": str(self.root), "FLUTTER_TARGET": "lib/qa_main.dart" if f.get("target") else "lib/main.dart", "FLUTTER_BUILD_NAME": "1.2.3", "FLUTTER_BUILD_NUMBER": "9", "FLUTTER_BUILD_DIR": "build", "DART_DEFINES": ",".join(base64.b64encode(x.encode()).decode() for x in defines)}
            generated.write_text("\n".join(k + "=" + v for k, v in values.items()))
            if "--config-only" in args:
                self.prepared = True
                p = self.root / "macos/Pods/Manifest.lock"
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(b"wrong" if f.get("pod_mismatch") else b"locked\n")
                (self.root / "build/macos").mkdir()
                if f.get("prepared_app"):
                    (self.root / "build/macos/Build/Products/Release" / (tool.NAME + ".app")).mkdir(parents=True)
                return "prepared", ""
            self.built = True
            if f.get("noop"):
                return "", ""
            app = self.root / "build/macos/Build/Products/Release" / (tool.NAME + ".app")
            native = app / "Contents/MacOS" / tool.NAME
            native.parent.mkdir(parents=True)
            native.write_bytes(bytes.fromhex("cafebabe") + b"SYNTHETIC NOT EXECUTABLE")
            aot = app / "Contents/Frameworks/App.framework/Versions/A/App"
            aot.parent.mkdir(parents=True)
            aot.write_bytes(native.read_bytes())
            (aot.parent.parent / "Current").symlink_to("A")
            (aot.parents[2] / "App").symlink_to("Versions/Current/App")
            info = {"CFBundleIdentifier": "technology.cave.foreign" if f.get("identity") else tool.APP_ID, "CFBundleName": tool.NAME, "CFBundleExecutable": tool.NAME, "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "99" if f.get("version") else "9", "LSMinimumSystemVersion": "12.0"}
            if f.get("paid_empty_metadata"):
                info.update({key: "" for key in tool.PAID_METADATA_KEYS})
            info.update(f.get("paid_bundle_metadata", {}))
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            if f.get("absolute_internal"):
                (app / "absolute").symlink_to(native)
            if f.get("localized"):
                (app / "Contents/Resources/ar.lproj").mkdir(parents=True)
                (app / "Contents/Resources/ar.lproj/InfoPlist.strings").write_text('"CFBundleDisplayName" = "canonical";')
            if f.get("commands_race"):
                (self.root / "build/isolated-beta-candidate/commands.json").write_bytes(b"foreign commands")
            if f.get("escape"):
                (app / "escape").symlink_to(self.root / "sentinel")
            if f.get("dangling"):
                (app / "broken").symlink_to("nonexistent")
            if f.get("final_race"):
                (self.root / "build/isolated-beta-candidate/candidate.json").write_bytes(b"preserve concurrent record")
            return "fake build", ""
        if args[0] == "codesign":
            if "--verify" in args:
                if f.get("signature"):
                    raise tool.Refused("synthetic invalid signature")
                return "", ""
            if "--entitlements" in args:
                ent = {"com.apple.security.app-sandbox": True}
                if f.get("entitlements") or (f.get("intel_entitlements") and "x86_64" in args):
                    ent["com.apple.security.get-task-allow"] = True
                return plistlib.dumps(ent).decode(), ""
            return "", "Identifier=" + tool.APP_ID + "\nSignature=adhoc\nTeamIdentifier=not set\n"
        if args[0] == "lipo":
            return ("arm64" if f.get("architecture") else "x86_64 arm64"), ""
        if args[0] == "otool":
            minimum = "15.0" if f.get("minimum_os") else "12.0"
            require_arch = args[2]
            assert args[1] == "-arch" and require_arch in {"arm64", "x86_64"}
            count = 2 if f.get("duplicate_slice") and require_arch == "arm64" else 1
            if f.get("missing_slice") and require_arch == "x86_64": count = 0
            platform = "2" if f.get("intel_platform") and require_arch == "x86_64" else "1"
            if f.get("intel_minimum") and require_arch == "x86_64": minimum = "15.0"
            return ("cmd LC_BUILD_VERSION\ncmdsize 32\nplatform " + platform + "\nminos " + minimum + "\n") * count, ""
        if args[0] in {"flutter", "dart", "xcodebuild", "pod"}:
            return "synthetic toolchain version", ""
        raise AssertionError("Unexpected command " + repr(args))


class CandidateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="synthetic_beta_candidate_")
        self.root = Path(self.tmp.name).resolve()
        for name, data in {".git": b"gitdir: owned-synthetic-metadata\n", "pubspec.yaml": b"version: 1.2.3+9\n", "pubspec.lock": b"packages:\n  synthetic_plugin:\n    version: 1.0.0\n", "macos/Podfile.lock": b"locked\n", "macos/Runner/Configs/Beta.xcconfig": (tool.PREFIX + "_PRODUCT_NAME = " + tool.NAME + "\n" + tool.PREFIX + "_APP_ID = " + tool.APP_ID + "\nCODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO\n").encode(), "macos/Runner/Release.entitlements": plistlib.dumps({"com.apple.security.app-sandbox": True}), "sentinel": b"outside must remain"}.items():
            p = self.root / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        self.platform = patch.object(tool.sys, "platform", "darwin")
        self.disk = patch.object(tool.shutil, "disk_usage", return_value=type("Disk", (), {"free": 8 * 1024**3})())
        self.subprocess = patch.object(tool.subprocess, "run", side_effect=AssertionError("REAL SUBPROCESS FORBIDDEN"))
        self.tools = patch.object(tool, "trusted_tools", return_value={name: {"path": "/trusted/" + name, "sha256": "f" * 64} for name in ["git", "flutter", "dart", "xcodebuild", "pod", "codesign", "lipo", "otool"]})
        self.platform.start(); self.disk.start(); self.subprocess.start(); self.tools.start()

    def tearDown(self):
        self.tools.stop(); self.subprocess.stop(); self.disk.stop(); self.platform.stop()
        self.assertEqual((self.root / "sentinel").read_bytes(), b"outside must remain")
        self.tmp.cleanup()

    def attempt(self, env=None, environment_profile="strict", **faults):
        self.runner = FakeRunner(self.root, **faults)
        return tool.candidate(self.root, REV, self.runner, {} if env is None else env, environment_profile=environment_profile)

    def refused(self, **faults):
        with self.assertRaises((tool.Refused, OSError, ValueError)):
            self.attempt(**faults)
        self.assertFalse((self.root / "build/isolated-beta-candidate/candidate.json").exists())

    def test_managed_all_keys_no_values_in_provenance_or_children(self):
        secret = "NEVER_READ_OR_LOG_THIS_VALUE"
        ambient = {k: secret for k in tool.MANAGED_DISCARDED_KEYS}
        r = self.attempt(env=ambient, environment_profile="managed-build")
        self.assertEqual(r["environmentPolicy"], {"profile": "managed-build", "discardedKeyNames": sorted(ambient)})
        self.assertNotIn(secret, json.dumps([r, self.runner.records, self.runner.environments]))
        expected = tool.guarded_environment({})
        for child in self.runner.environments:
            plain = dict(child)
            plain.pop("XCODE_XCCONFIG_FILE", None)
            self.assertEqual(plain, expected)
        self.assertEqual(r["defines"], list(tool.DEFINES))

    def test_managed_reads_actual_ambient_when_not_injected(self):
        self.runner = FakeRunner(self.root)
        class NamesOnly(dict):
            def items(self): raise AssertionError("ambient values read")
            def values(self): raise AssertionError("ambient values read")
            def __getitem__(self, key): raise AssertionError("ambient value read")
        with patch.object(tool.os, "environ", NamesOnly({"CPATH": object()})):
            r = tool.candidate(self.root, REV, runner=self.runner, environment_profile="managed-build")
        self.assertEqual(r["environmentPolicy"]["discardedKeyNames"], ["CPATH"])

    def test_unknown_profile_refuses_before_command(self):
        with self.assertRaises(tool.Refused):
            self.attempt(environment_profile="permissive")
        self.assertEqual(self.runner.records, [])

    def test_managed_forbidden_mixed_keys_even_empty_refuse(self):
        for key in ("GIT_SSH_COMMAND", "GIT_DIR", "GIT_CONFIG_COUNT", "CI", "DART_DEFINES", "CC", "FLUTTER_XCODE_ARCHS", "CODE_SIGN_IDENTITY", "CAVE_ISOLATED_BETA"):
            for value in ("", "private-value"):
                with self.subTest(key=key, value=value), self.assertRaises(tool.Refused) as caught:
                    self.attempt(env={"CPATH": "private-allowed", key: value}, environment_profile="managed-build")
                self.assertEqual(self.runner.records, [])
                self.assertNotIn("private-", str(caught.exception))

    def test_ten_explicit_off_flags_include_paid_delivery(self):
        result = self.attempt(paid_empty_metadata=True)
        self.assertEqual(len(tool.FLAGS), 10)
        self.assertIn("CAVE_NATIVE_PAID_DELIVERY_ENABLED=false", result["defines"])
        commands = [record["command"] for record in self.runner.records
                    if [Path(record["command"][0]).name, *record["command"][1:3]] == ["flutter", "build", "macos"]]
        self.assertEqual(len(commands), 2)
        for command in commands:
            self.assertIn("--dart-define=CAVE_NATIVE_PAID_DELIVERY_ENABLED=false", command)

    def test_enabled_paid_flag_refuses_before_compile(self):
        self.refused(paid_flag=True)
        self.assertTrue(self.runner.prepared)
        self.assertFalse(self.runner.built)

    def _paid_metadata_matrix(self, fault, keys, values):
        import shutil
        original = self.root
        for key in keys:
            for value in values:
                with self.subTest(key=key, value=value), tempfile.TemporaryDirectory(prefix="paid_beta_guard_") as temporary:
                    self.root = Path(temporary).resolve() / "candidate"
                    shutil.copytree(original, self.root)
                    try:
                        self.refused(**{fault: {key: value}})
                        self.assertTrue(self.runner.prepared)
                        self.assertEqual(self.runner.built, fault == "paid_bundle_metadata")
                        # Refusal never rewrites a foreign artifact or publishes acceptance.
                        if self.runner.built:
                            info = plistlib.loads((self.root / "build/macos/Build/Products/Release" / (tool.NAME + ".app/Contents/Info.plist")).read_bytes())
                            self.assertEqual(info[key], value)
                        self.assertEqual((self.root / "sentinel").read_bytes(), b"outside must remain")
                    finally:
                        self.root = original

    def test_dormant_paid_trust_or_digest_defines_even_empty_refuse(self):
        self._paid_metadata_matrix("paid_generated_metadata", (
            "CAVE_NATIVE_PAID_TRUST_MANIFEST", "CAVE_POS_PAID_DELIVERY_ACCEPTANCE_SHA256",
            "CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256"), ("", "public-unapproved-value"))

    def test_effective_paid_metadata_refuses_before_native_compile(self):
        self._paid_metadata_matrix("paid_effective_metadata", tool.PAID_METADATA_KEYS, ("public-unapproved-value",))

    def test_actual_bundle_paid_metadata_refuses_without_overwriting_it(self):
        self._paid_metadata_matrix("paid_bundle_metadata", tool.PAID_METADATA_KEYS, ("public-unapproved-value",))

    def test_default_profile_provenance(self):
        self.assertEqual(self.attempt()["environmentPolicy"], {"profile": "strict", "discardedKeyNames": []})

    def test_profiles_never_read_ambient_values(self):
        class NamesOnly(dict):
            def items(self): raise AssertionError("values read")
            def values(self): raise AssertionError("values read")
            def __getitem__(self, key): raise AssertionError("value read")
        expected = tool.guarded_environment({})
        for key in tool.MANAGED_DISCARDED_KEYS:
            self.assertEqual(tool.guarded_environment(NamesOnly({key: object()}), "managed-build"), expected)
            with self.assertRaises(tool.Refused):
                tool.guarded_environment(NamesOnly({key: object()}))
        self.assertEqual(tool.guarded_environment(NamesOnly({}), "managed-build"), expected)

    def test_observed_cross_platform_pub_outputs(self):
        result = self.attempt(platform_outputs=True)
        self.assertEqual(result["state"], "inspected-candidate-not-accepted")
        self.assertTrue(tool.GENERATED_PLATFORM_FILES.issubset(result["generatedPaths"]))
        self.assertTrue(self.runner.built)

    def test_platform_neighbors_links_descriptors_rejected_before_config(self):
        faults = ("duplicate_target", "duplicate_name", "malformed_name", "malformed_path", "wrong_platform", "package_root", "duplicate_package", "unlocked", "duplicate_json", "java_neighbor", "ios_neighbor", "ephemeral_neighbor", "nested_plugin", "regular_link", "wrong_link", "missing_link", "exact_symlink", "parent_symlink")
        # Each owned fixture is independent; refusal preserves generated files.
        for fault in faults:
            with self.subTest(fault=fault):
                with tempfile.TemporaryDirectory(prefix="platform_case_") as temporary:
                    old = self.root
                    import shutil
                    self.root = Path(temporary).resolve() / "candidate"
                    shutil.copytree(old, self.root)
                    try:
                        self.refused(platform_outputs=True, platform_fault=fault)
                        self.assertTrue((self.root / ".flutter-plugins-dependencies").exists())
                        self.assertFalse(self.runner.prepared)
                        self.assertFalse(any("--config-only" in x["command"] for x in self.runner.records))
                    finally:
                        self.root = old

    def test_cross_platform_churn_after_pub_refuses(self):
        self.refused(platform_outputs=True, platform_fault="later_change")
        self.assertFalse(self.runner.built)
        self.assertEqual((self.root / "android/local.properties").read_text(), "changed after pub")

    def test_candidate_records_no_acceptance_and_internal_links(self):
        r = self.attempt()
        self.assertEqual(r["state"], "inspected-candidate-not-accepted")
        self.assertEqual(r["sourceRevision"], REV)
        self.assertEqual(len(r["nativeComponents"]), 2)
        self.assertTrue(any(x["type"] == "link" for x in r["bundle"]["entries"]))
        self.assertFalse((self.root / "build/.isolated-beta-candidate.lock").exists())
        self.assertFalse(any(Path(x["command"][0]).name in {"open", "ditto", "spctl", "security", "gh"} for x in self.runner.records))
        self.assertEqual(sum([Path(x["command"][0]).name, *x["command"][1:3]] == ["flutter", "build", "macos"] for x in self.runner.records), 2)

    def test_each_inherited_override_refuses_before_command(self):
        for key in ["XCODE_XCCONFIG_FILE", "DART_DEFINES", "FLUTTER_XCODE_ARCHS", "LUCI_CI", "CI", "SDKROOT", "CODE_SIGN_ENTITLEMENTS", "CAVE_ISOLATED_BETA", "DEVELOPER_DIR", "OTHER_LDFLAGS"]:
            with self.subTest(key=key), self.assertRaises(tool.Refused):
                self.attempt(env={key: "true"})
            self.assertEqual(self.runner.records, [])
        self.assertFalse((self.root / "build").exists())

    def test_empty_override_is_still_refused(self):
        with self.assertRaises(tool.Refused):
            self.attempt(env={"FLUTTER_XCODE_ARCHS": ""})
        self.assertEqual(self.runner.records, [])

    def test_existing_candidate_directory_preserved(self):
        p = self.root / "build/isolated-beta-candidate"
        p.mkdir(parents=True)
        (p / "prior").write_bytes(b"prior candidate")
        self.refused()
        self.assertEqual(list(p.iterdir()), [p / "prior"])
        self.assertEqual((p / "prior").read_bytes(), b"prior candidate")

    def test_inherited_git_and_compiler_overrides_refuse(self):
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CONFIG_COUNT", "CC", "CXX", "CPATH", "RUBYOPT", "PUB_CACHE", "BASH_ENV", "DYLD_INSERT_LIBRARIES"]:
            with self.subTest(key=key), self.assertRaises(tool.Refused):
                self.attempt(env={key: "untrusted"})
            self.assertEqual(self.runner.records, [])

    def test_path_and_other_environment_are_not_forwarded(self):
        self.attempt(env={"PATH": "/malicious", "HOME": "/malicious", "CUSTOM_COMPILER_SECRET": "secret"})
        self.assertTrue(all(x["command"][0].startswith("/trusted/") for x in self.runner.records))

    def test_redirected_git_root_refuses(self): self.refused(git_root=True)
    def test_sparse_index_refuses(self): self.refused(sparse=True)
    def test_effective_worktree_sparse_refuses(self): self.refused(worktree_sparse=True)
    def test_effective_sparse_index_refuses(self): self.refused(index_sparse=True)
    def test_effective_config_error_refuses(self): self.refused(config_error=True)
    def test_hidden_index_flags_refuse(self): self.refused(hidden_index=True)
    def test_unreviewed_sdk_refuses(self): self.refused(sdk_version=True)
    def test_base_injection_refuses_before_compile(self):
        self.refused(base_injection=True)
        self.assertFalse(self.runner.built)
    def test_missing_injection_setting_refuses(self): self.refused(missing_injection=True)
    def test_effective_identity_refuses(self): self.refused(effective_identity=True)
    def test_effective_entitlement_input_refuses(self): self.refused(effective_entitlements=True)
    def test_effective_source_root_refuses(self): self.refused(effective_source=True)
    def test_unreviewed_hardened_runtime_refuses(self): self.refused(hardened_runtime=True)
    def test_effective_settings_change_refuses(self): self.refused(changed_settings=True)
    def test_duplicate_effective_runner_refuses(self): self.refused(duplicate_runner=True)
    def test_missing_source_build_name_refuses(self): self.refused(missing_FLUTTER_BUILD_NAME=True)
    def test_missing_source_build_number_refuses(self): self.refused(missing_FLUTTER_BUILD_NUMBER=True)
    def test_wrong_source_build_name_refuses(self): self.refused(wrong_FLUTTER_BUILD_NAME=True)
    def test_wrong_source_build_number_refuses(self): self.refused(wrong_FLUTTER_BUILD_NUMBER=True)
    def test_unqualified_runtime_feature_metadata_refuses(self): self.refused(runtime_features=True)
    def test_unqualified_default_flavor_refuses(self): self.refused(default_flavor=True)
    def test_duplicate_metadata_refuses(self): self.refused(metadata_duplicate=True)
    def test_missing_metadata_refuses(self): self.refused(metadata_missing=True)
    def test_wrong_metadata_refuses(self): self.refused(metadata_wrong=True)
    def test_unknown_metadata_refuses(self): self.refused(metadata_unknown=True)
    def test_invalid_prepared_config_never_compiles(self):
        self.refused(metadata_wrong=True)
        self.assertFalse(self.runner.built)
    def test_prepared_app_refuses(self): self.refused(prepared_app=True)
    def test_absolute_internal_symlink_refuses(self): self.refused(absolute_internal=True)
    def test_localized_identity_refuses(self): self.refused(localized=True)
    def test_duplicate_arm_slice_command_refuses(self): self.refused(duplicate_slice=True)
    def test_missing_intel_slice_command_refuses(self): self.refused(missing_slice=True)
    def test_intel_platform_refuses(self): self.refused(intel_platform=True)
    def test_intel_minimum_refuses(self): self.refused(intel_minimum=True)
    def test_intel_entitlements_refuse(self): self.refused(intel_entitlements=True)
    def test_commands_publication_failure_has_no_candidate(self):
        self.refused(commands_race=True)
        self.assertEqual((self.root / "build/isolated-beta-candidate/commands.json").read_bytes(), b"foreign commands")
        self.assertFalse((self.root / "build/.isolated-beta-candidate.lock").exists())

    def test_partial_diagnostic_write_cannot_publish_candidate(self):
        original = tool.json.dump
        def failed_write(value, stream, *args, **kwargs):
            if str(stream.name).endswith("commands.json"):
                stream.write("partial diagnostics")
                raise OSError("synthetic disk full")
            return original(value, stream, *args, **kwargs)
        with patch.object(tool.json, "dump", side_effect=failed_write):
            self.refused()
        self.assertFalse((self.root / "build/.isolated-beta-candidate.lock").exists())

    def test_disk_refusal_never_builds(self):
        with patch.object(tool.shutil, "disk_usage", return_value=type("Disk", (), {"free": 4 * 1024**3})()):
            self.refused()
        self.assertFalse((self.root / "build").exists())

    def test_non_detached_tree_refuses(self): self.refused(attached=True)
    def test_preexisting_ignored_input_refuses(self): self.refused(ignored_input=True)
    def test_dirty_source_refuses(self): self.refused(dirty=True)
    def test_custom_output_refuses(self): self.refused(custom_dir=True)
    def test_preparation_drift_stops_before_compile(self):
        self.refused(prepare_drift=True)
        self.assertFalse(self.runner.built)
    def test_pod_mismatch_stops_before_compile(self):
        self.refused(pod_mismatch=True)
        self.assertFalse(self.runner.built)
    def test_build_drift_refuses(self): self.refused(build_drift=True)
    def test_noop_build_refuses(self): self.refused(noop=True)
    def test_identity_refuses(self): self.refused(identity=True)
    def test_build_number_refuses(self): self.refused(version=True)
    def test_extra_define_refuses(self): self.refused(flags=True)
    def test_qa_target_refuses(self): self.refused(target=True)
    def test_signature_refuses(self): self.refused(signature=True)
    def test_changed_entitlements_refuses(self): self.refused(entitlements=True)
    def test_architecture_refuses(self): self.refused(architecture=True)
    def test_newer_minimum_os_refuses(self): self.refused(minimum_os=True)
    def test_escape_symlink_refuses(self): self.refused(escape=True)
    def test_dangling_symlink_refuses(self): self.refused(dangling=True)

    def test_existing_native_tree_preserved(self):
        p = self.root / "build/macos/previous.app"
        p.parent.mkdir(parents=True); p.write_bytes(b"prior")
        self.refused()
        self.assertEqual(p.read_bytes(), b"prior")

    def test_dangling_build_path_preserved(self):
        p = self.root / "build"
        p.symlink_to("does-not-exist")
        self.refused()
        self.assertTrue(p.is_symlink())

    def test_existing_lock_preserved(self):
        p = self.root / "build/.isolated-beta-candidate.lock"
        p.mkdir(parents=True)
        self.refused()
        self.assertTrue(p.is_dir())

    def test_final_record_race_preserved(self):
        with self.assertRaises(FileExistsError):
            self.attempt(final_race=True)
        p = self.root / "build/isolated-beta-candidate/candidate.json"
        self.assertEqual(p.read_bytes(), b"preserve concurrent record")

    def test_unknown_cli_switch_rejected_without_commands(self):
        with patch.object(tool.sys, "argv", ["tool", "--source-revision", REV, "--ci"]), self.assertRaises(SystemExit) as result:
            tool.main()
        self.assertEqual(result.exception.code, 2)


class ConfigProbeTests(unittest.TestCase):
    def result(self, code, out, err=b"", key="core.sparseCheckout"):
        runner = tool.Runner()
        completed = type("Result", (), {"returncode": code, "stdout": out, "stderr": err})()
        with patch.object(tool.subprocess, "run", return_value=completed) as run:
            value = runner.config_bool("/trusted/git", key, Path("/owned"), {"GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"})
        self.assertEqual(run.call_args.args[0], ["/trusted/git", "config", "--includes", "--type=bool", "--get", key])
        self.assertNotIn("--local", run.call_args.args[0])
        self.assertNotIn("--list", run.call_args.args[0])
        return value, runner.records

    def test_clean_absence_is_false(self):
        value, records = self.result(1, b"")
        self.assertFalse(value)
        self.assertEqual(records[0]["state"], "absent")

    def test_effective_true_is_true(self):
        self.assertTrue(self.result(0, b"true\n")[0])

    def test_effective_false_is_false(self):
        self.assertFalse(self.result(0, b"false\n", key="index.sparse")[0])

    def test_scope_is_effective_not_local_only(self):
        # Fake Git resolves the last applicable scope; the probe must neither
        # specify --local nor concatenate/interpret raw local+worktree values.
        for local, worktree in [(True, False), (False, True)]:
            self.assertEqual(self.result(0, (str(worktree).lower() + "\n").encode())[0], worktree)

    def test_invalid_and_error_values_never_enter_records_or_exception(self):
        secret = "synthetic-secret-that-must-not-be-retained"
        for code, out, err in [(128, b"", secret.encode()), (1, b"", secret.encode()), (1, secret.encode(), b""), (0, secret.encode(), b""), (2, secret.encode(), secret.encode())]:
            runner = tool.Runner()
            completed = type("Result", (), {"returncode": code, "stdout": out, "stderr": err})()
            with self.subTest(code=code), patch.object(tool.subprocess, "run", return_value=completed), self.assertRaises(tool.Refused) as caught:
                runner.config_bool("/trusted/git", "index.sparse", Path("/owned"), {})
            self.assertNotIn(secret, json.dumps(runner.records))
            self.assertNotIn(secret, str(caught.exception))
            self.assertNotIn(secret, repr(caught.exception.__cause__))

    def test_binary_invalid_utf8_and_trailing_bytes_are_sanitized(self):
        marker = b"synthetic-private-bytes-\xff"
        for code, out, err in [(0, marker, b""), (128, b"", marker),
                               (0, b"true\nextra", b""), (0, b"true\n", b" "),
                               (1, b"\n", b""), (1, b"", b"\n"),
                               (0, b"true", b""), (0, b"false\n\n", b"")]:
            runner = tool.Runner()
            completed = type("Result", (), {"returncode": code, "stdout": out, "stderr": err})()
            with self.subTest(out=repr(out)), patch.object(tool.subprocess, "run", return_value=completed) as call, self.assertRaises(tool.Refused) as caught:
                runner.config_bool("/trusted/git", "index.sparse", Path("/owned"), {})
            self.assertNotIn("text", call.call_args.kwargs)
            self.assertNotIn("encoding", call.call_args.kwargs)
            self.assertNotIn("synthetic-private", json.dumps(runner.records))
            self.assertNotIn("synthetic-private", repr(caught.exception))
            self.assertFalse(hasattr(caught.exception, "object"))
            self.assertIsNone(caught.exception.__context__)

    def test_launch_error_suppresses_raw_exception(self):
        runner = tool.Runner()
        with patch.object(tool.subprocess, "run", side_effect=OSError("synthetic-secret")), self.assertRaises(tool.Refused) as caught:
            runner.config_bool("/trusted/git", "index.sparse", Path("/owned"), {})
        self.assertNotIn("synthetic-secret", json.dumps(runner.records))
        self.assertNotIn("synthetic-secret", str(caught.exception))
        self.assertIsNone(caught.exception.__cause__)
        self.assertTrue(caught.exception.__suppress_context__)

    def test_unapproved_key_never_dispatches(self):
        runner = tool.Runner()
        with patch.object(tool.subprocess, "run", side_effect=AssertionError("must not dispatch")), self.assertRaises(tool.Refused):
            runner.config_bool("/trusted/git", "remote.origin.url", Path("/owned"), {})
        self.assertEqual(runner.records, [])


if __name__ == "__main__":
    unittest.main()

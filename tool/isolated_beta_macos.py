#!/usr/bin/env python3
"""Build/inspect only. Never launch, install, sign, archive or approve a beta."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import stat
import subprocess
import sys
from urllib.parse import urljoin, urlparse, unquote

PRODUCT = "restaurants"
NAME = "Cave Restaurants Beta"
APP_ID = "technology.cave.restaurants.beta"
PURPOSE = "CAVE_RESTAURANTS_BUILD_PURPOSE"
PREFIX = "CAVE_RESTAURANTS"
FLAGS = (
    "CAVE_ACCOUNTS_ENABLED", "CAVE_POS_CANONICAL_PROFILE_ENABLED",
    "CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED", "CAVE_POS_LEGACY_SHOPS_ENABLED",
    "CAVE_NATIVE_CLOUD_SETUP_ENABLED", "CAVE_NATIVE_PAID_DELIVERY_ENABLED", "CAVE_POS_RESTAURANT_ENABLED",
    "CAVE_POS_QA", "CAVE_NATIVE_INGREDIENT_RESTART_QA", "CAVE_QA_INGREDIENT_ACTIVATION",
)
DEFINES = ("CAVE_ISOLATED_BETA=true", PURPOSE + "=isolated-beta") + tuple(f + "=false" for f in FLAGS)
SDK = Path("/opt/homebrew/Caskroom/flutter/3.29.3/flutter")
SDK_VERSION = {"frameworkVersion": "3.47.6", "channel": "stable", "repositoryUrl": "https://github.com/flutter/flutter.git", "frameworkRevision": "5fc346839b5d0eef006ed8404392afb4dfae428d", "engineRevision": "692136cb6582dbfc5af3fb33c2515a069f2f66d0", "dartSdkVersion": "3.13.5"}
FRAMEWORK_DEFINES = {"FLUTTER_VERSION": SDK_VERSION["frameworkVersion"], "FLUTTER_CHANNEL": SDK_VERSION["channel"], "FLUTTER_GIT_URL": SDK_VERSION["repositoryUrl"], "FLUTTER_FRAMEWORK_REVISION": SDK_VERSION["frameworkRevision"][:10], "FLUTTER_ENGINE_REVISION": SDK_VERSION["engineRevision"][:10], "FLUTTER_DART_VERSION": SDK_VERSION["dartSdkVersion"]}
TRUSTED_PATH = str(SDK / "bin") + ":/opt/homebrew/Cellar/cocoapods/1.16.2_1/bin:/opt/homebrew/opt/ruby/bin:/usr/bin:/bin:/usr/sbin:/sbin"
MACHO = {bytes.fromhex(x) for x in ("feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}


class Refused(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise Refused(message)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def no_links(path):
    path = Path(os.path.abspath(path))
    for p in reversed((path, *path.parents)):
        if os.path.lexists(p):
            require(not stat.S_ISLNK(p.lstat().st_mode), "Linked path refused: " + str(p))
    return path


def ordinary(path):
    no_links(path)
    require(path.is_file() and stat.S_ISREG(path.lstat().st_mode), "Missing regular file: " + str(path))


# The offline beta must carry no dormant paid trust or signing namespace.
# Both product digests are rejected to prevent cross-product profile leakage.
PAID_METADATA_KEYS = (
    "CAVE_NATIVE_PAID_TRUST_MANIFEST",
    "CAVE_POS_PAID_DELIVERY_ACCEPTANCE_SHA256",
    "CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256",
    "CAVE_PAID_APPLICATION_IDENTIFIER", "CAVE_PAID_KEYCHAIN_ACCESS_GROUP",
    "CavePaidApplicationIdentifier", "CavePaidKeychainAccessGroup",
)


def no_paid_metadata(metadata):
    require(all(metadata.get(key, "") == "" for key in PAID_METADATA_KEYS),
            "Paid-delivery metadata is forbidden in an isolated beta")


ENVIRONMENT_PROFILES = ("strict", "managed-build")
MANAGED_DISCARDED_KEYS = frozenset({"CPATH", "LIBRARY_PATH", "SDKROOT", "GIT_PAGER"})


def guarded_environment(env, profile="strict"):
    require(profile in ENVIRONMENT_PROFILES, "Unknown environment profile")
    discarded = MANAGED_DISCARDED_KEYS if profile == "managed-build" else frozenset()
    exact = {"XCODE_XCCONFIG_FILE", "DART_DEFINES", "LUCI_CI", "CI", "SDKROOT", "DEVELOPER_DIR", "TOOLCHAINS", "ARCHS", "ONLY_ACTIVE_ARCH", "CONFIGURATION", "BUILD_DIR", "OBJROOT", "SYMROOT", "DSTROOT", "OTHER_CFLAGS", "OTHER_LDFLAGS", "OTHER_SWIFT_FLAGS", "MACOSX_DEPLOYMENT_TARGET", "FLUTTER_TARGET", "FLUTTER_BUILD_MODE", "FLUTTER_BUILD_DIR", "FLUTTER_ROOT", "DART_VM_OPTIONS"}
    exact.update({"BASH_ENV", "ENV", "CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS", "CPATH", "LIBRARY_PATH", "RUBYOPT", "GEM_HOME", "GEM_PATH", "PUB_CACHE"})
    prefixes = ("GIT_", "DYLD_", "LD_", "FLUTTER_XCODE_", "CODE_SIGN", "PRODUCT_", "CAVE_", "PROVISIONING_")
    bad = sorted(k for k in env if k not in discarded and (k in exact or k.startswith(prefixes)))
    require(not bad, "Inherited build overrides refused: " + ", ".join(bad))
    # Nothing else inherited, including PATH, shell, proxy, compiler or cache
    # selectors. HOME is obtained from the OS account, never caller overrides.
    return {"HOME": pwd.getpwuid(os.getuid()).pw_dir, "PATH": TRUSTED_PATH,
            "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TMPDIR": "/private/tmp",
            "DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}


GENERATED_PLATFORM_FILES = frozenset({
    "android/local.properties",
    "android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java",
    "ios/Flutter/Generated.xcconfig", "ios/Flutter/flutter_export_environment.sh",
    "ios/Runner/GeneratedPluginRegistrant.h", "ios/Runner/GeneratedPluginRegistrant.m",
    "ios/Flutter/ephemeral/flutter_lldbinit", "ios/Flutter/ephemeral/flutter_lldb_helper.py",
    "ios/Flutter/ephemeral/flutter_native_integration.env",
})


def generated_platform_path(root, name):
    if name in GENERATED_PLATFORM_FILES:
        ordinary(root / name)
        return True
    match = re.fullmatch(r"(linux|windows)/flutter/ephemeral/\.plugin_symlinks/([a-z][a-z0-9_]*)", name)
    if match is None:
        return False
    platform, plugin = match.groups()
    descriptor = root / ".flutter-plugins-dependencies"
    ordinary(descriptor)
    def unique_pairs(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, "Duplicate plugin descriptor key")
            result[key] = value
        return result
    try:
        data = json.loads(descriptor.read_text(), object_pairs_hook=unique_pairs)
    except (ValueError, UnicodeError):
        raise Refused("Malformed generated plugin descriptor") from None
    require(isinstance(data, dict) and isinstance(data.get("plugins"), dict), "Missing plugin descriptor platforms")
    entries = data["plugins"].get(platform)
    require(isinstance(entries, list), "Missing plugin descriptor platform")
    targets = {}
    for item in entries:
        require(isinstance(item, dict), "Malformed plugin entry")
        key, target = item.get("name"), item.get("path")
        require(isinstance(key, str) and re.fullmatch(r"[a-z][a-z0-9_]*", key) is not None and key not in targets, "Ambiguous plugin name")
        require(isinstance(target, str) and target.startswith("/") and "\0" not in target and ".." not in Path(target).parts, "Malformed plugin path")
        require(os.path.normpath(target) == target.rstrip("/") and target.rstrip("/") != "", "Noncanonical plugin path")
        require(os.path.normpath(target) not in {os.path.normpath(v) for v in targets.values()}, "Ambiguous plugin target")
        targets[key] = target
    require(plugin in targets, "Plugin link missing from descriptor")
    config = root / ".dart_tool/package_config.json"
    ordinary(config)
    try:
        packages = json.loads(config.read_text(), object_pairs_hook=unique_pairs)
    except (ValueError, UnicodeError):
        raise Refused("Malformed package configuration") from None
    require(isinstance(packages, dict) and packages.get("configVersion") == 2 and isinstance(packages.get("packages"), list), "Unsupported package configuration")
    package_roots = {}
    for entry in packages["packages"]:
        require(isinstance(entry, dict), "Malformed package entry")
        key, uri = entry.get("name"), entry.get("rootUri")
        require(isinstance(key, str) and key not in package_roots and isinstance(uri, str), "Ambiguous package entry")
        resolved = urlparse(urljoin(config.as_uri(), uri))
        require(resolved.scheme == "file" and not resolved.netloc and not resolved.query and not resolved.fragment, "Unsupported package root")
        package_roots[key] = os.path.normpath(unquote(resolved.path))
    ordinary(root / "pubspec.lock")
    locked_names = re.findall(r"^  ([a-z][a-z0-9_]*):$", (root / "pubspec.lock").read_text(), re.M)
    require(len(locked_names) == len(set(locked_names)), "Ambiguous lock package names")
    require(plugin in locked_names and package_roots.get(plugin) == os.path.normpath(targets[plugin]), "Plugin target not bound to locked package configuration")
    link = root / name
    no_links(link.parent)
    require(link.is_symlink(), "Expected generated plugin symlink")
    require(os.readlink(link) == targets[plugin], "Plugin link differs from descriptor")
    require(link.is_dir(), "Missing plugin directory target")
    return True


def trusted_tools():
    candidates = {"git": Path("/usr/bin/git"), "codesign": Path("/usr/bin/codesign"),
                  "lipo": Path("/usr/bin/lipo"), "otool": Path("/usr/bin/otool"),
                  "xcodebuild": Path("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"),
                  "flutter": SDK / "bin/flutter", "dart": SDK / "bin/cache/dart-sdk/bin/dart",
                  "pod": Path("/opt/homebrew/Cellar/cocoapods/1.16.2_1/bin/pod"),
                  "ruby": Path("/opt/homebrew/opt/ruby/bin/ruby").resolve(strict=True)}
    records = {}
    for name, path in candidates.items():
        ordinary(path)
        require(os.access(path, os.X_OK), "Trusted tool is not executable: " + str(path))
        records[name] = {"path": str(path), "sha256": digest(path)}
    return records


class Runner:
    def __init__(self):
        self.records = []

    def run(self, args, cwd, env):
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True)
        self.records.append({"command": args, "exit": result.returncode, "stdout": result.stdout, "stderr": result.stderr})
        require(result.returncode == 0, "Command failed: " + " ".join(args))
        return result.stdout, result.stderr


    def config_bool(self, git, key, cwd, env):
        # Only these effective boolean values are needed. Do not enumerate local
        # config (which may contain secrets), or expose raw invalid-value errors.
        require(key in {"core.sparseCheckout", "index.sparse"}, "Unapproved config probe")
        args = [git, "config", "--includes", "--type=bool", "--get", key]
        try:
            result = subprocess.run(args, cwd=cwd, env=env, capture_output=True)
        except OSError:
            self.records.append({"command": args, "state": "probe-launch-error"})
            raise Refused("Cannot read effective boolean config: " + key) from None
        value = result.stdout
        if result.returncode == 0 and value in {b"true\n", b"false\n"} and result.stderr == b"":
            self.records.append({"command": args, "state": "true" if value == b"true\n" else "false"})
            return value == b"true\n"
        if result.returncode == 1 and value == b"" and result.stderr == b"":
            self.records.append({"command": args, "state": "absent"})
            return False
        self.records.append({"command": args, "state": "probe-invalid-or-error", "exit": result.returncode})
        raise Refused("Invalid or unreadable effective boolean config: " + key)


def bundle_manifest(app):
    no_links(app)
    require(app.is_dir(), "Missing regular application directory")
    root = app.resolve()
    entries = []
    for p in sorted(app.rglob("*")):
        mode = p.lstat().st_mode
        item = {"path": p.relative_to(app).as_posix(), "mode": stat.S_IMODE(mode)}
        if stat.S_ISLNK(mode):
            require(not os.path.isabs(os.readlink(p)), "Absolute bundle symlink refused")
            require(Path(os.path.abspath(p.parent / os.readlink(p))).is_relative_to(root), "Bundle link chain leaves application")
            target = p.resolve(strict=True)
            require(target.is_relative_to(root), "Bundle symlink escapes application")
            item.update(type="link", target=os.readlink(p))
        elif stat.S_ISREG(mode):
            item.update(type="file", size=p.stat().st_size, sha256=digest(p))
        elif stat.S_ISDIR(mode):
            item.update(type="directory")
        else:
            raise Refused("Special bundle entry refused")
        entries.append(item)
    payload = {"rootMode": stat.S_IMODE(app.stat().st_mode), "entries": entries}
    encoded = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode()
    return {"sha256": hashlib.sha256(encoded).hexdigest(), **payload}


def version_tuple(value):
    require(isinstance(value, str) and re.fullmatch(r"\d+(?:\.\d+){1,2}", value), "Invalid minimum OS")
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (3 - len(parts))


def inspect_bundle(app, version, number, run, root, env, expected_entitlements):
    before = bundle_manifest(app)
    plist = app / "Contents/Info.plist"
    ordinary(plist)
    info = plistlib.loads(plist.read_bytes())
    no_paid_metadata(info)
    for key, value in {"CFBundleIdentifier": APP_ID, "CFBundleName": NAME, "CFBundleExecutable": NAME, "CFBundleShortVersionString": version, "CFBundleVersion": number}.items():
        require(info.get(key) == value, "Unexpected bundle " + key)
    require(not list(app.rglob("InfoPlist.strings")), "Localized InfoPlist overrides require separate review")
    if "CFBundleDisplayName" in info:
        require(info["CFBundleDisplayName"] == NAME, "Unexpected display name")
    minimum = info.get("LSMinimumSystemVersion")
    require(version_tuple(minimum) == (12, 0, 0), "Unreviewed app minimum OS")
    run(["codesign", "--verify", "--deep", "--strict", str(app)], root, env)
    signing = {}
    require(expected_entitlements.get("com.apple.security.app-sandbox") is True, "Sandbox must remain enabled")
    for arch in ("arm64", "x86_64"):
        out, err = run(["codesign", "-d", "--architecture", arch, "--verbose=4", str(app)], root, env)
        details = out + err
        require("Signature=adhoc" in details and "TeamIdentifier=not set" in details and "Authority=" not in details, "Only inspected ad-hoc/no-team candidates supported")
        require("Identifier=" + APP_ID + "\n" in details, "Signature identifier mismatch")
        out, _ = run(["codesign", "-d", "--architecture", arch, "--entitlements", ":-", str(app)], root, env)
        require(plistlib.loads(out.encode()) == expected_entitlements, "Actual slice entitlements differ from reviewed release input")
        signing[arch] = details
    macho = []
    for p in sorted(app.rglob("*")):
        if not p.is_symlink() and p.is_file():
            with p.open("rb") as f:
                magic = f.read(4)
            if magic not in MACHO:
                continue
            arches, _ = run(["lipo", "-archs", str(p)], root, env)
            require(set(arches.split()) == {"arm64", "x86_64"}, "Non-universal native component: " + str(p))
            versions = {}
            for arch in ("arm64", "x86_64"):
                load, _ = run(["otool", "-arch", arch, "-l", str(p)], root, env)
                blocks = re.findall(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (\S+)\s+minos (\S+)", load)
                legacy = re.findall(r"cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\S+)", load)
                commands = re.findall(r"cmd (LC_BUILD_VERSION|LC_VERSION_MIN_\w+)", load)
                require(len(commands) == len(blocks) + len(legacy) == 1, "Missing/duplicate/unrecognized deployment command for " + arch)
                require(all(platform in {"1", "macos"} for platform, _ in blocks), "Non-macOS slice " + arch)
                value = (blocks[0][1] if blocks else legacy[0])
                require(version_tuple(value) <= version_tuple(minimum), "Slice requires newer macOS: " + arch)
                versions[arch] = value
            macho.append({"path": p.relative_to(app).as_posix(), "architectures": sorted(arches.split()), "minimumOS": versions})
    require(any(x["path"] == "Contents/MacOS/" + NAME for x in macho), "No inspected executable")
    require(any(x["path"].endswith("/App.framework/Versions/A/App") or x["path"].endswith("/App.framework/App") for x in macho), "No inspected AOT image")
    require(bundle_manifest(app) == before, "Bundle changed during inspection")
    return {"bundle": before, "identity": info, "nativeComponents": macho, "signature": signing, "entitlements": expected_entitlements}


def candidate(root, revision, runner=None, environment=None, environment_profile="strict"):
    root = no_links(Path(root).absolute())
    ambient = os.environ if environment is None else environment
    env = guarded_environment(ambient, environment_profile)
    environment_provenance = {"profile": environment_profile, "discardedKeyNames": sorted(k for k in ambient if environment_profile == "managed-build" and k in MANAGED_DISCARDED_KEYS)}
    require(sys.platform == "darwin", "macOS host required")
    require(re.fullmatch(r"[0-9a-f]{40}", revision) is not None, "Exact 40-hex source revision required")
    runner = runner or Runner()
    tools = trusted_tools()
    def run(args, cwd, child_env):
        require(args[0] in tools, "Unapproved executable")
        return runner.run([tools[args[0]]["path"], *args[1:]], cwd, child_env)
    git = lambda *args: run(["git", *args], root, env)[0].strip()
    def source_check():
        require(git("rev-parse", "--show-toplevel") == str(root), "Git worktree root differs from candidate")
        require(git("rev-parse", "HEAD") == revision, "Source revision changed")
        require(not git("status", "--porcelain", "--untracked-files=all"), "Clean committed source required")
    require(git("rev-parse", "--show-toplevel") == str(root), "Git worktree root differs from candidate")
    ordinary(root / ".git")  # linked worktree, not an arbitrary detached clone
    # No scope limiter: Git resolves local/includes/worktree precedence. Global
    # and system sources remain disabled by the unchanged minimal environment.
    for key in ("core.sparseCheckout", "index.sparse"):
        require(not runner.config_bool(tools["git"]["path"], key, root, env), "Sparse worktree/index refused")
    entries = git("ls-files", "-v", "-z").split("\0")
    require(all(entry.startswith("H ") for entry in entries if entry), "Hidden tracked-index flags refused")
    source_check()
    require(git("rev-parse", "--abbrev-ref", "HEAD") == "HEAD", "Fresh detached worktree required")
    # Refuse preexisting ignored inputs, not just tracked dirt. Only outputs of
    # this invocation may populate the documented generated namespaces.
    require(not git("ls-files", "--others", "--ignored", "--exclude-standard", "-z"), "Preexisting ignored files refused; use a fresh detached worktree")
    platform_snapshot = None
    def generated_inventory():
        nonlocal platform_snapshot
        names = git("ls-files", "--others", "--ignored", "--exclude-standard", "-z").split("\0")
        allowed = (".dart_tool/", "macos/Flutter/ephemeral/", "macos/Pods/", "build/")
        platform_outputs = {}
        for name in filter(None, names):
            if name == ".flutter-plugins-dependencies" or name.startswith(allowed):
                continue
            require(generated_platform_path(root, name), "Unexpected generated/ignored path: " + name)
            path = root / name
            platform_outputs[name] = {"mode": stat.S_IMODE(path.lstat().st_mode),
                                      "link": os.readlink(path)} if path.is_symlink() else {"mode": stat.S_IMODE(path.stat().st_mode), "sha256": digest(path)}
        if platform_snapshot is None:
            platform_snapshot = platform_outputs
        else:
            require(platform_outputs == platform_snapshot, "Cross-platform outputs changed after pub preparation")
        return sorted(filter(None, names))
    required = ["pubspec.yaml", "pubspec.lock", "macos/Podfile.lock", "macos/Runner/Configs/Beta.xcconfig", "macos/Runner/Release.entitlements"]
    for name in required:
        ordinary(root / name)
        git("ls-files", "--error-unmatch", name)
    input_hashes = {name: digest(root / name) for name in required}
    beta = root / "macos/Runner/Configs/Beta.xcconfig"
    settings = [line.strip() for line in beta.read_text().splitlines() if line.strip() and not line.strip().startswith("//")]
    require(settings == [PREFIX + "_PRODUCT_NAME = " + NAME, PREFIX + "_APP_ID = " + APP_ID, "CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO"], "Unreviewed beta xcconfig")
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", (root / "pubspec.yaml").read_text(), re.M)
    require(match is not None, "Explicit source version/build required")
    version, number = match.groups()
    build = no_links(root / "build")
    require(not build.exists() or build.is_dir(), "Build parent is not a directory")
    require(not os.path.lexists(build / "macos"), "Existing native build preserved")
    output = no_links(build / "isolated-beta-candidate")
    require(not os.path.lexists(output), "Existing candidate preserved")
    require(shutil.disk_usage(root).free >= 5 * 1024**3, "Need 5 GiB free before candidate build; no cleanup performed")
    build.mkdir(exist_ok=True)
    lock = build / ".isolated-beta-candidate.lock"
    lock.mkdir()  # exclusive, including dangling links; never remove another lock
    output_created = False
    lock_owned = True
    try:
        source_check()
        no_links(build)
        require(not os.path.lexists(build / "macos") and not os.path.lexists(output), "Concurrent artifact appeared")
        output.mkdir()
        output_created = True
        config, _ = run(["flutter", "config", "--machine"], root, env)
        require(json.loads(config).get("build-dir") in {None, "build"}, "Custom Flutter build directory refused")
        toolchain = {}
        for name, args in {"flutter": ["flutter", "--version", "--machine"], "dart": ["dart", "--version"], "xcode": ["xcodebuild", "-version"], "cocoapods": ["pod", "--version"]}.items():
            out, err = run(args, root, env)
            toolchain[name] = out + err
        version_info = json.loads(toolchain["flutter"])
        require(all(version_info.get(k) == v for k, v in SDK_VERSION.items()), "Unreviewed Flutter toolchain version")
        # Resolve from the locked local cache only; never borrow another
        # worktree's package_config or accept preexisting ignored source.
        run(["flutter", "pub", "get", "--offline"], root, env)
        source_check()
        generated_inventory()
        require(input_hashes == {name: digest(root / name) for name in required}, "Dependency preparation changed reviewed inputs")
        child_env = {**env, "XCODE_XCCONFIG_FILE": str(beta)}
        command = ["flutter", "build", "macos", "--release", "--no-pub", "--target=lib/main.dart", "--build-name=" + version, "--build-number=" + number] + ["--dart-define=" + d for d in DEFINES]
        generated = root / "macos/Flutter/ephemeral/Flutter-Generated.xcconfig"
        def generated_check():
            ordinary(generated)
            pairs = [line.split("=", 1) for line in generated.read_text().splitlines() if line and not line.startswith("//") and "=" in line]
            require(len({k for k, _ in pairs}) == len(pairs), "Duplicate generated setting")
            actual = dict(pairs)
            require(actual.get("FLUTTER_APPLICATION_PATH") == str(root), "Wrong application source")
            require(actual.get("FLUTTER_TARGET") in {"lib/main.dart", str(root / "lib/main.dart")}, "Wrong Dart entrypoint")
            require(actual.get("FLUTTER_BUILD_NAME") == version and actual.get("FLUTTER_BUILD_NUMBER") == number and actual.get("FLUTTER_BUILD_DIR") == "build", "Wrong generated version/build/output")
            decoded = [base64.b64decode(s, validate=True).decode() for s in actual.get("DART_DEFINES", "").split(",") if s]
            require(all("=" in d for d in decoded), "Malformed generated define")
            define_pairs = [d.split("=", 1) for d in decoded]
            require(len({k for k, _ in define_pairs}) == len(define_pairs), "Duplicate generated define key")
            expected = dict(d.split("=", 1) for d in DEFINES)
            expected.update(FRAMEWORK_DEFINES)
            expected.update({"FLUTTER_BUILD_NAME": version, "FLUTTER_BUILD_NUMBER": number})
            require(dict(define_pairs) == expected, "Generated app/framework define set differs")
            return actual
        def effective_release_settings():
            # Installed Xcode man page documents showBuildSettings as non-build.
            # Use its text format, also used by this pinned Flutter interpreter.
            args = ["xcodebuild", "-workspace", str(root / "macos/Runner.xcworkspace"),
                    "-scheme", "Runner", "-configuration", "Release",
                    "-destination", "generic/platform=macOS",
                    "-derivedDataPath", str(build / "macos"), "-showBuildSettings"]
            text, _ = run(args, root, child_env)
            blocks = []
            current = None
            for line in text.splitlines():
                header = re.fullmatch(r"Build settings for action (\S+) and target (.+):", line.strip())
                if header:
                    current = {"action": header[1], "target": header[2], "settings": {}}
                    blocks.append(current)
                    continue
                value = re.fullmatch(r"\s+([A-Za-z_][A-Za-z0-9_]*) = (.*)", line)
                if current is not None and value:
                    require(value[1] not in current["settings"], "Duplicate effective build setting")
                    current["settings"][value[1]] = value[2].strip()
            runners = [b for b in blocks if b["target"] == "Runner"]
            require(len(runners) == 1 and runners[0]["action"] == "build", "Missing/ambiguous Runner build settings")
            settings = runners[0]["settings"]
            no_paid_metadata(settings)
            required_values = {"CONFIGURATION": "Release", "PRODUCT_BUNDLE_IDENTIFIER": APP_ID,
                               "PRODUCT_NAME": NAME, "EXECUTABLE_NAME": NAME,
                               "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO",
                               "CODE_SIGN_IDENTITY": "-", "CODE_SIGN_ENTITLEMENTS": "Runner/Release.entitlements"}
            require(all(settings.get(k) == v for k, v in required_values.items()), "Effective Release identity/signing/injection settings differ")
            require(settings.get("ENABLE_HARDENED_RUNTIME", "NO") == "NO", "Unreviewed hardened-runtime change")
            require(version_tuple(settings.get("MACOSX_DEPLOYMENT_TARGET")) == (12, 0, 0), "Effective minimum OS differs")
            require(Path(settings.get("SRCROOT", "")).resolve() == root / "macos", "Effective source root differs")
            return settings
        # Installed Flutter supports config-only and performs migrations/pods
        # before returning. Refuse drift before the expensive native compile.
        run(command + ["--config-only"], root, child_env)
        generated_check()
        generated_inventory()
        effective_settings = effective_release_settings()
        source_check()
        require(input_hashes == {name: digest(root / name) for name in required}, "Preparation changed reviewed inputs")
        prepared_lock = root / "macos/Pods/Manifest.lock"
        ordinary(prepared_lock)
        require(prepared_lock.read_bytes() == (root / "macos/Podfile.lock").read_bytes(), "Prepared CocoaPods lock mismatch")
        require(shutil.disk_usage(root).free >= 5 * 1024**3, "Need 5 GiB free after preparation; outputs preserved")
        require(not os.path.lexists(build / "macos/Build/Products/Release" / (NAME + ".app")), "Preparation unexpectedly produced application")
        run(command, root, child_env)
        generated_inventory()
        source_check()  # includes migrations and Podfile.lock changes: no exception
        require(input_hashes == {name: digest(root / name) for name in required}, "Build inputs changed")
        pod_manifest = root / "macos/Pods/Manifest.lock"
        ordinary(pod_manifest)
        require(pod_manifest.read_bytes() == (root / "macos/Podfile.lock").read_bytes(), "CocoaPods lock mismatch")
        actual = generated_check()
        require(effective_release_settings() == effective_settings, "Effective Release settings changed during build")
        require(trusted_tools() == tools, "Trusted executable changed during build")
        app = build / "macos/Build/Products/Release" / (NAME + ".app")
        expected = plistlib.loads((root / "macos/Runner/Release.entitlements").read_bytes())
        inspected = inspect_bundle(app, version, number, run, root, child_env, expected)
        source_check()
        record = {"schema": 1, "environmentPolicy": environment_provenance, "state": "inspected-candidate-not-accepted", "product": PRODUCT, "sourceRevision": revision, "sourceTree": git("rev-parse", "HEAD^{tree}"), "inputHashes": input_hashes, "configuration": "Release", "effectiveReleaseSettings": effective_settings, "command": command, "defines": list(DEFINES), "toolchain": toolchain, "trustedExecutables": tools, "frameworkDefines": FRAMEWORK_DEFINES, "sourceBuildDefines": {"FLUTTER_BUILD_NAME": version, "FLUTTER_BUILD_NUMBER": number}, "generatedConfigSha256": digest(generated), "generatedConfig": actual, "podsManifestSha256": digest(pod_manifest), "generatedPaths": generated_inventory(), "appPath": str(app), **inspected, "limitations": ["Not native acceptance", "No app launched", "Ad-hoc, no Developer ID or notarization claim", "No archive or release", "Later acceptance/package must bind these exact bytes without rebuilding"]}
        no_links(output)
        staged = output / ".candidate-complete.json"
        with staged.open("x") as f:
            json.dump(record, f, indent=2, sort_keys=True)
            f.write("\n")
        # All required diagnostics and owned lock cleanup precede success.
        with (output / "commands.json").open("x") as f:
            json.dump(runner.records, f, indent=2)
        lock.rmdir()
        lock_owned = False
        os.link(staged, output / "candidate.json", follow_symlinks=False)
        return record
    finally:
        # Preserve partial outputs for diagnosis; cleanup never publishes success
        # and must not be skipped because logging or publication failed.
        if lock_owned:
            lock.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--environment-profile", choices=ENVIRONMENT_PROFILES, default="strict")
    args = parser.parse_args()
    record = candidate(Path(__file__).resolve().parents[1], args.source_revision, environment_profile=args.environment_profile)
    print("Inspected candidate only: " + record["bundle"]["sha256"])
    print("No native acceptance, launch, archive or release performed.")


if __name__ == "__main__":
    try:
        main()
    except (Refused, OSError, ValueError) as exc:
        sys.exit("Candidate refused; existing outputs preserved: " + str(exc))

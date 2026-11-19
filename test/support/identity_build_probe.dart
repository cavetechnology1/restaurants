// Pure Dart compile-mode probe only. Does not initialize Flutter or the app.
import 'dart:io';
// Keep this compiler probe independent of Flutter/package resolution.
// ignore: avoid_relative_lib_imports
import '../../lib/core/accounts/identity_build_policy.dart';

void main() {
  IdentityBuildPolicy.verifyEntrypoint();
  stdout.writeln(
    'Synthetic build-intent probe passed; no application was built or run.',
  );
}

import 'dart:io';
import 'package:cave_restaurants/core/services/cloud_paid_configuration.dart';

// Public configuration only. Plain Dart cannot initialize Flutter/device custody.
void main() {
  final value = CloudPaidConfiguration.validatePublic();
  stdout.writeln(
    value == null ? 'DISABLED_WITHOUT_IO' : 'PUBLIC_CONFIGURATION_ONLY',
  );
}

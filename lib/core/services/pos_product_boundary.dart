/// Release boundary while independent POS services are qualified.
/// Legacy code and local records are retained, but the retail release must not
/// dispatch to Cave Shops. The opt-in exists only for archived protocol tests.
abstract final class PosProductBoundary {
  static const legacyShopsEnabled = false;
  static const backendProjectId = 'cave-restaurants';
  // Provisioning and central product registration have not been qualified.
  static const independentBackendReady = false;
}

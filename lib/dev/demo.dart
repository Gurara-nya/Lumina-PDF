/// Compile-time switch for visual QA (`--dart-define=LUMINA_DEMO=panel`).
/// Empty in normal builds, so none of the demo paths run.
const String kDemo = String.fromEnvironment('LUMINA_DEMO');

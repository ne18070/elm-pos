import 'package:elm_boutique/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('architecture lue dans Platform.version → APK à télécharger', () {
    expect(deviceAbi('3.9.0 (stable) on "android_arm64"'), 'arm64-v8a');
    expect(deviceAbi('3.9.0 (stable) on "android_arm"'), 'armeabi-v7a');
    expect(deviceAbi('3.9.0 (stable) on "android_x64"'), 'x86_64');
    expect(deviceAbi('3.9.0 (stable) on "linux_x64"'), 'arm64-v8a');
  });
}

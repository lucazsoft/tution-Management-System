import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tms_mobile/core/network/secure_cookie_storage.dart';

void main() {
  test('session cookie is kept in secure storage and deleted on clear',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    final jar = PersistCookieJar(storage: SecureCookieStorage());
    final uri = Uri.parse('https://api.example.com/');
    await jar.saveFromResponse(uri, [Cookie('session', 'abc123')]);

    final stored = await const FlutterSecureStorage().readAll();
    expect(stored.keys.any((k) => k.startsWith('cookiejar_')), isTrue);
    expect((await jar.loadForRequest(uri)).map((c) => c.name), ['session']);

    // A new jar on the same storage (app restart) still has the session.
    final restarted = PersistCookieJar(storage: SecureCookieStorage());
    expect((await restarted.loadForRequest(uri)).map((c) => c.value),
        ['abc123']);

    await restarted.deleteAll();
    final after = await const FlutterSecureStorage().readAll();
    expect(after.keys.any((k) => k.startsWith('cookiejar_')), isFalse);
  });
}

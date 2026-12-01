import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class RememberedCredentials {
  const RememberedCredentials(this.email);

  final String email;
}

class RememberedCredentialsStore {
  RememberedCredentialsStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const _emailKey = 'remembered_login_email';
  static const _passwordKey = 'remembered_login_password';
  static const _staySignedInKey = 'stay_signed_in';
  final FlutterSecureStorage _storage;

  Future<RememberedCredentials?> read() async {
    final values = await _storage.readAll();
    final email = values[_emailKey];
    if (email == null || email.isEmpty) return null;
    // Remove credentials written by older builds. Remember-me intentionally
    // remembers identity only; a password must always be entered again.
    if (values.containsKey(_passwordKey)) {
      await _storage.delete(key: _passwordKey);
    }
    return RememberedCredentials(email);
  }

  Future<void> save(String email) async {
    await _storage.write(key: _emailKey, value: email);
    await _storage.delete(key: _passwordKey);
  }

  /// Whether the signed-in session should survive an app restart. A missing
  /// value means yes, so people who signed in before this option existed stay
  /// signed in. Fails open to true when secure storage is unavailable.
  Future<bool> staySignedIn() async {
    try {
      return await _storage.read(key: _staySignedInKey) != 'false';
    } catch (_) {
      return true;
    }
  }

  Future<void> setStaySignedIn(bool value) =>
      _storage.write(key: _staySignedInKey, value: value ? 'true' : 'false');

  Future<void> clear() async {
    await _storage.delete(key: _emailKey);
    await _storage.delete(key: _passwordKey);
  }
}

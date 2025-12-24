import 'package:local_auth/local_auth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io' show Platform;
import 'dart:convert';

class BiometricService {
  final LocalAuthentication _localAuth = LocalAuthentication();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  // Используем SharedPreferences для macOS (избегаем проблем с Keychain)
  Future<SharedPreferences> get _prefs async => SharedPreferences.getInstance();

  // Проверка доступности биометрии на устройстве
  Future<bool> isBiometricAvailable() async {
    try {
      final isAvailable = await _localAuth.canCheckBiometrics;
      final isDeviceSupported = await _localAuth.isDeviceSupported();
      return isAvailable || isDeviceSupported;
    } catch (e) {
      return false;
    }
  }

  // Получить список доступных типов биометрии
  Future<List<BiometricType>> getAvailableBiometrics() async {
    try {
      return await _localAuth.getAvailableBiometrics();
    } catch (e) {
      return [];
    }
  }

  // Проверить, настроена ли биометрия для пользователя
  Future<bool> isBiometricEnabled() async {
    try {
      if (Platform.isMacOS) {
        final prefs = await _prefs;
        final username = prefs.getString('biometric_username');
        return username != null && username.isNotEmpty;
      } else {
        final username = await _secureStorage.read(key: 'biometric_username');
        return username != null && username.isNotEmpty;
      }
    } catch (e) {
      return false;
    }
  }

  // Сохранить учетные данные для биометрического входа
  Future<void> enableBiometric(String username, String token) async {
    try {
      // Сначала проверяем доступность биометрии
      final isAvailable = await isBiometricAvailable();
      if (!isAvailable) {
        throw Exception('Биометрия недоступна на этом устройстве');
      }

      // На macOS используем SharedPreferences, на iOS/Android - FlutterSecureStorage
      if (Platform.isMacOS) {
        final prefs = await _prefs;
        await prefs.setString('biometric_username', username);
        await prefs.setString('biometric_token', token);
        await prefs.setBool('biometric_enabled', true);
      } else {
        await _secureStorage.write(key: 'biometric_username', value: username);
        await _secureStorage.write(key: 'biometric_token', value: token);
        await _secureStorage.write(key: 'biometric_enabled', value: 'true');
      }
    } catch (e) {
      throw Exception('Ошибка сохранения биометрии: $e');
    }
  }

  // Отключить биометрический вход
  Future<void> disableBiometric() async {
    try {
      if (Platform.isMacOS) {
        final prefs = await _prefs;
        await prefs.remove('biometric_username');
        await prefs.remove('biometric_token');
        await prefs.remove('biometric_enabled');
      } else {
        await _secureStorage.delete(key: 'biometric_username');
        await _secureStorage.delete(key: 'biometric_token');
        await _secureStorage.delete(key: 'biometric_enabled');
      }
    } catch (e) {
      throw Exception('Ошибка отключения биометрии: $e');
    }
  }

  // Аутентификация через биометрию
  Future<Map<String, String>?> authenticateWithBiometric() async {
    try {
      // Проверяем, что биометрия настроена
      final isEnabled = await isBiometricEnabled();
      if (!isEnabled) {
        return null;
      }

      // Проверяем доступность биометрии
      final isAvailable = await isBiometricAvailable();
      if (!isAvailable) {
        throw Exception('Биометрия недоступна на этом устройстве');
      }

      // Получаем доступные типы биометрии для отображения
      final availableBiometrics = await getAvailableBiometrics();
      String biometricType = 'биометрию';
      
      if (availableBiometrics.contains(BiometricType.face)) {
        biometricType = 'Face ID';
      } else if (availableBiometrics.contains(BiometricType.fingerprint)) {
        biometricType = 'Touch ID';
      } else if (availableBiometrics.contains(BiometricType.strong)) {
        biometricType = 'биометрию';
      }

      // Запрашиваем аутентификацию
      final didAuthenticate = await _localAuth.authenticate(
        localizedReason: 'Используйте $biometricType для входа в аккаунт',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );

      if (didAuthenticate) {
        // Получаем сохраненные учетные данные
        String? username;
        String? token;
        
        if (Platform.isMacOS) {
          final prefs = await _prefs;
          username = prefs.getString('biometric_username');
          token = prefs.getString('biometric_token');
        } else {
          username = await _secureStorage.read(key: 'biometric_username');
          token = await _secureStorage.read(key: 'biometric_token');
        }

        if (username != null && token != null) {
          return {
            'username': username,
            'token': token,
          };
        }
      }

      return null;
    } catch (e) {
      throw Exception('Ошибка биометрической аутентификации: $e');
    }
  }

  // Получить сохраненный токен (без биометрической проверки)
  // Используется для автоматического входа, если биометрия уже была проверена
  Future<String?> getStoredToken() async {
    try {
      if (Platform.isMacOS) {
        final prefs = await _prefs;
        return prefs.getString('biometric_token');
      } else {
        return await _secureStorage.read(key: 'biometric_token');
      }
    } catch (e) {
      return null;
    }
  }

  // Получить сохраненное имя пользователя
  Future<String?> getStoredUsername() async {
    try {
      if (Platform.isMacOS) {
        final prefs = await _prefs;
        return prefs.getString('biometric_username');
      } else {
        return await _secureStorage.read(key: 'biometric_username');
      }
    } catch (e) {
      return null;
    }
  }

  // Вход по логину + биометрии (логин вводится, биометрия вместо пароля)
  Future<Map<String, String>?> authenticateWithBiometricForUsername(String username) async {
    try {
      // Проверяем доступность биометрии
      final isAvailable = await isBiometricAvailable();
      if (!isAvailable) {
        throw Exception('Биометрия недоступна на этом устройстве');
      }

      // Получаем доступные типы биометрии для отображения
      final availableBiometrics = await getAvailableBiometrics();
      String biometricType = 'биометрию';
      
      if (availableBiometrics.contains(BiometricType.face)) {
        biometricType = 'Face ID';
      } else if (availableBiometrics.contains(BiometricType.fingerprint)) {
        biometricType = 'Touch ID';
      } else if (availableBiometrics.contains(BiometricType.strong)) {
        biometricType = 'биометрию';
      }

      // Запрашиваем аутентификацию
      final didAuthenticate = await _localAuth.authenticate(
        localizedReason: 'Используйте $biometricType для входа в аккаунт $username',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );

      if (didAuthenticate) {
        // Проверяем, сохранен ли этот логин
        final storedUsername = await getStoredUsername();
        if (storedUsername == username) {
          // Если логин совпадает, возвращаем сохраненный токен
          final token = await getStoredToken();
          if (token != null) {
            return {
              'username': username,
              'token': token,
            };
          }
        }
        // Если логин не сохранен или токен не найден, возвращаем null
        // Пользователю нужно будет войти по паролю
        return null;
      }

      return null;
    } catch (e) {
      throw Exception('Ошибка биометрической аутентификации: $e');
    }
  }
}


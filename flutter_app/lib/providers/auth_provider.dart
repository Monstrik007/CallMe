import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import '../services/auth_service.dart';
import '../services/biometric_service.dart';

class AuthProvider with ChangeNotifier {
  final AuthService _authService = AuthService();
  final BiometricService _biometricService = BiometricService();
  bool _isAuthenticated = false;
  bool _isLoading = true;
  Map<String, dynamic>? _user;
  
  bool get isAuthenticated => _isAuthenticated;
  bool get isLoading => _isLoading;
  Map<String, dynamic>? get user => _user;
  
  AuthProvider() {
    _checkAuth();
  }
  
  Future<void> _checkAuth() async {
    _isLoading = true;
    notifyListeners();
    
    // Сначала проверяем обычный токен
    final token = await _authService.getToken();
    final user = await _authService.getUser();
    
    if (token != null && user != null) {
      _isAuthenticated = true;
      _user = user;
    }
    
    _isLoading = false;
    notifyListeners();
  }
  
  Future<void> login(String username, String password) async {
    try {
      final response = await _authService.login(username, password);
      _isAuthenticated = true;
      _user = response['user'];
      notifyListeners();
    } catch (e) {
      rethrow;
    }
  }

  // Вход через биометрию (быстрый вход для сохраненного аккаунта)
  Future<bool> loginWithBiometric() async {
    try {
      final credentials = await _biometricService.authenticateWithBiometric();
      if (credentials != null) {
        final response = await _authService.loginWithToken(credentials['token']!);
        _isAuthenticated = true;
        _user = response['user'];
        notifyListeners();
        return true;
      }
      return false;
    } catch (e) {
      rethrow;
    }
  }

  // Вход по логину + биометрии (логин вводится, биометрия вместо пароля)
  // Работает с синхронизацией между устройствами
  Future<bool> loginWithUsernameAndBiometric(String username) async {
    try {
      // Проверяем биометрию локально
      final isAvailable = await _biometricService.isBiometricAvailable();
      if (!isAvailable) {
        throw Exception('Биометрия недоступна на этом устройстве');
      }

      // Получаем доступные типы биометрии для отображения
      final availableBiometrics = await _biometricService.getAvailableBiometrics();
      String biometricType = 'биометрию';
      
      if (availableBiometrics.contains(BiometricType.face)) {
        biometricType = 'Face ID';
      } else if (availableBiometrics.contains(BiometricType.fingerprint)) {
        biometricType = 'Touch ID';
      }

      // Запрашиваем биометрическую аутентификацию
      final localAuth = LocalAuthentication();
      final didAuthenticate = await localAuth.authenticate(
        localizedReason: 'Используйте $biometricType для входа в аккаунт $username',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );

      if (didAuthenticate) {
        // Если биометрия прошла, входим через сервер
        final response = await _authService.loginWithBiometric(username);
        _isAuthenticated = true;
        _user = response['user'];
        
        // Сохраняем локально для быстрого доступа в будущем
        await _biometricService.enableBiometric(username, response['access_token']);
        
        notifyListeners();
        return true;
      }
      return false;
    } catch (e) {
      rethrow;
    }
  }

  // Включить биометрический вход
  Future<void> enableBiometric() async {
    try {
      final token = await _authService.getToken();
      final user = await _authService.getUser();
      
      if (token == null) {
        throw Exception('Токен не найден. Пожалуйста, войдите в аккаунт заново.');
      }
      
      if (user == null || user['username'] == null) {
        throw Exception('Информация о пользователе не найдена. Пожалуйста, войдите в аккаунт заново.');
      }
      
      // Включаем биометрию на сервере (для синхронизации между устройствами)
      await _authService.enableBiometricOnServer(token);
      
      // Сохраняем локально для быстрого доступа
      await _biometricService.enableBiometric(user['username'], token);
    } catch (e) {
      rethrow;
    }
  }

  // Отключить биометрический вход
  Future<void> disableBiometric() async {
    try {
      final token = await _authService.getToken();
      
      // Отключаем биометрию на сервере
      if (token != null) {
        try {
          await _authService.disableBiometricOnServer(token);
        } catch (e) {
          // Если не удалось отключить на сервере, продолжаем локальное отключение
          print('Warning: Failed to disable biometric on server: $e');
        }
      }
      
      // Отключаем локально
      await _biometricService.disableBiometric();
    } catch (e) {
      rethrow;
    }
  }

  // Проверить, доступна ли биометрия
  Future<bool> isBiometricAvailable() async {
    return await _biometricService.isBiometricAvailable();
  }

  // Проверить, включена ли биометрия
  Future<bool> isBiometricEnabled() async {
    return await _biometricService.isBiometricEnabled();
  }
  
  Future<void> register(String username, String email, String password) async {
    try {
      final response = await _authService.register(username, email, password);
      _isAuthenticated = true;
      _user = response['user'];
      notifyListeners();
    } catch (e) {
      rethrow;
    }
  }
  
  Future<void> logout() async {
    await _authService.logout();
    _isAuthenticated = false;
    _user = null;
    notifyListeners();
  }

  // Обновить профиль
  Future<void> updateProfile({
    String? username,
    String? email,
    String? avatarUrl,
  }) async {
    try {
      final updatedUser = await _authService.updateProfile(
        username: username,
        email: email,
        avatarUrl: avatarUrl,
      );
      _user = updatedUser;
      notifyListeners();
    } catch (e) {
      rethrow;
    }
  }

  // Изменить пароль
  Future<void> changePassword({required String oldPassword, required String newPassword}) async {
    try {
      await _authService.changePassword(oldPassword, newPassword, newPassword);
    } catch (e) {
      rethrow;
    }
  }

  // Загрузить аватар
  Future<void> uploadAvatar(String avatarUrl) async {
    try {
      await _authService.uploadAvatar(avatarUrl);
      final user = await _authService.getUser();
      if (user != null) {
        _user = user;
        notifyListeners();
      }
    } catch (e) {
      rethrow;
    }
  }

  // Удалить аватар
  Future<void> deleteAvatar() async {
    try {
      await _authService.deleteAvatar();
      final user = await _authService.getUser();
      if (user != null) {
        _user = user;
        notifyListeners();
      }
    } catch (e) {
      rethrow;
    }
  }

  // Удалить аккаунт
  Future<void> deleteAccount(String password) async {
    try {
      await _authService.deleteAccount(password);
      _isAuthenticated = false;
      _user = null;
      notifyListeners();
    } catch (e) {
      rethrow;
    }
  }
}


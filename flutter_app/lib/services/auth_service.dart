import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class AuthService {
  static const String baseUrl = 'http://127.0.0.1:8000';
  
  // Use instance ID to isolate SharedPreferences between app instances
  // This allows testing with multiple app instances on the same machine
  // Use a random UUID that's generated once per app instance (in memory only)
  static String? _instanceId;
  static Future<String> get instanceId async {
    if (_instanceId != null) return _instanceId!;
    
    // Generate a unique ID for this app instance (not saved to SharedPreferences)
    // This ensures each app instance has its own isolated storage
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final random = (timestamp % 1000000).toString().padLeft(6, '0');
    _instanceId = 'instance_${timestamp}_$random';
    
    print('AuthService: Generated new instance ID: $_instanceId');
    
    return _instanceId!;
  }
  
  Future<String> _getPrefKey(String key) async {
    final id = await instanceId;
    return '${id}_$key';
  }
  
  Future<Map<String, dynamic>> register(String username, String email, String password) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/register'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'email': email,
        'password': password,
      }),
    );
    
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveToken(data['access_token']);
      await _saveUser(data['user']);
      return data;
    } else {
      throw Exception('Registration failed: ${response.body}');
    }
  }
  
  Future<Map<String, dynamic>> login(String username, String password) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'password': password,
      }),
    );
    
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveToken(data['access_token']);
      await _saveUser(data['user']);
      return data;
    } else {
      throw Exception('Login failed: ${response.body}');
    }
  }

  // Вход по токену (для биометрической авторизации)
  Future<Map<String, dynamic>> loginWithToken(String token) async {
    final response = await http.get(
      Uri.parse('$baseUrl/api/me'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
    );
    
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveToken(token);
      await _saveUser(data);
      return {'user': data, 'access_token': token};
    } else {
      throw Exception('Token validation failed: ${response.body}');
    }
  }

  // Вход по логину + биометрии (синхронизация между устройствами)
  Future<Map<String, dynamic>> loginWithBiometric(String username) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/login/biometric'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
      }),
    );
    
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveToken(data['access_token']);
      await _saveUser(data['user']);
      return data;
    } else {
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Biometric login failed: ${response.body}');
    }
  }

  // Включить биометрию на сервере
  Future<void> enableBiometricOnServer(String token) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/biometric/enable'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
    );
    
    if (response.statusCode != 200) {
      throw Exception('Failed to enable biometric on server: ${response.body}');
    }
  }

  // Отключить биометрию на сервере
  Future<void> disableBiometricOnServer(String token) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/biometric/disable'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
    );
    
    if (response.statusCode != 200) {
      throw Exception('Failed to disable biometric on server: ${response.body}');
    }
  }
  
  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(await _getPrefKey('token'));
    await prefs.remove(await _getPrefKey('user'));
  }
  
  Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(await _getPrefKey('token'));
  }
  
  Future<Map<String, dynamic>?> getUser() async {
    final prefs = await SharedPreferences.getInstance();
    final userJson = prefs.getString(await _getPrefKey('user'));
    if (userJson != null) {
      return jsonDecode(userJson);
    }
    return null;
  }
  
  Future<void> _saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _getPrefKey('token'), token);
  }
  
  Future<void> _saveUser(Map<String, dynamic> user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _getPrefKey('user'), jsonEncode(user));
  }

  // Обновить профиль
  Future<Map<String, dynamic>> updateProfile({
    String? username,
    String? email,
    String? avatarUrl,
  }) async {
    final token = await getToken();
    if (token == null) throw Exception('Токен не найден');

    final body = <String, dynamic>{};
    if (username != null) body['username'] = username;
    if (email != null) body['email'] = email;

    final response = await http.put(
      Uri.parse('$baseUrl/api/profile/update'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode(body),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveUser(data);
      return data;
    } else {
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to update profile: ${response.body}');
    }
  }

  // Изменить пароль
  Future<void> changePassword(String oldPassword, String newPassword, String confirmPassword) async {
    final token = await getToken();
    if (token == null) throw Exception('Токен не найден');

    final response = await http.post(
      Uri.parse('$baseUrl/api/profile/change-password'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({
        'old_password': oldPassword,
        'new_password': newPassword,
        'confirm_password': confirmPassword,
      }),
    );

    if (response.statusCode != 200) {
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to change password: ${response.body}');
    }
  }

  // Загрузить аватар
  Future<void> uploadAvatar(String avatarUrl) async {
    final token = await getToken();
    if (token == null) throw Exception('Токен не найден');

    final response = await http.post(
      Uri.parse('$baseUrl/api/profile/avatar'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'avatar_url': avatarUrl}),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      await _saveUser(data);
    } else {
      throw Exception('Failed to upload avatar: ${response.body}');
    }
  }

  // Удалить аватар
  Future<void> deleteAvatar() async {
    final token = await getToken();
    if (token == null) throw Exception('Токен не найден');

    final response = await http.delete(
      Uri.parse('$baseUrl/api/profile/avatar'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
    );

    if (response.statusCode == 200) {
      final user = await getUser();
      if (user != null) {
        user['avatar_url'] = null;
        await _saveUser(user);
      }
    } else {
      throw Exception('Failed to delete avatar: ${response.body}');
    }
  }

  // Удалить аккаунт
  Future<void> deleteAccount(String password) async {
    final token = await getToken();
    if (token == null) throw Exception('Токен не найден');

    final response = await http.delete(
      Uri.parse('$baseUrl/api/profile/delete'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'password': password}),
    );

    if (response.statusCode != 200) {
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to delete account: ${response.body}');
    }

    await logout();
  }
}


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
}


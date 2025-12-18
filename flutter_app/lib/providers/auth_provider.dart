import 'package:flutter/foundation.dart';
import '../services/auth_service.dart';

class AuthProvider with ChangeNotifier {
  final AuthService _authService = AuthService();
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
}


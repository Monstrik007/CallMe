import 'dart:convert';
import 'package:http/http.dart' as http;
import 'auth_service.dart';

class ContactsService {
  static const String baseUrl = 'http://127.0.0.1:8000';
  final AuthService _authService = AuthService();
  
  Future<List<Map<String, dynamic>>> getContacts() async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.get(
      Uri.parse('$baseUrl/api/contacts'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode == 200) {
      final List<dynamic> data = jsonDecode(response.body);
      return data.cast<Map<String, dynamic>>();
    } else {
      throw Exception('Failed to load contacts: ${response.body}');
    }
  }
  
  Future<void> addContact(String username) async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.post(
      Uri.parse('$baseUrl/api/contacts/add'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'username': username}),
    );
    
    if (response.statusCode != 200) {
      final error = jsonDecode(response.body);
      throw Exception(error['detail'] ?? 'Failed to add contact');
    }
  }
  
  Future<List<Map<String, dynamic>>> getIncomingRequests() async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.get(
      Uri.parse('$baseUrl/api/contacts/requests/incoming'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode == 200) {
      final List<dynamic> data = jsonDecode(response.body);
      return data.cast<Map<String, dynamic>>();
    } else {
      throw Exception('Failed to load incoming requests: ${response.body}');
    }
  }
  
  Future<List<Map<String, dynamic>>> getOutgoingRequests() async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.get(
      Uri.parse('$baseUrl/api/contacts/requests/outgoing'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode == 200) {
      final List<dynamic> data = jsonDecode(response.body);
      return data.cast<Map<String, dynamic>>();
    } else {
      throw Exception('Failed to load outgoing requests: ${response.body}');
    }
  }
  
  Future<void> cancelFriendRequest(int requestId) async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.delete(
      Uri.parse('$baseUrl/api/contacts/requests/$requestId'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode != 200) {
      final error = jsonDecode(response.body);
      throw Exception(error['detail'] ?? 'Failed to cancel request');
    }
  }
  
  Future<void> acceptFriendRequest(int requestId) async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.post(
      Uri.parse('$baseUrl/api/contacts/accept/$requestId'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode != 200) {
      final error = jsonDecode(response.body);
      throw Exception(error['detail'] ?? 'Failed to accept request');
    }
  }
  
  Future<void> rejectFriendRequest(int requestId) async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.post(
      Uri.parse('$baseUrl/api/contacts/reject/$requestId'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode != 200) {
      final error = jsonDecode(response.body);
      throw Exception(error['detail'] ?? 'Failed to reject request');
    }
  }
  
  Future<void> deleteContact(int contactId) async {
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    final response = await http.delete(
      Uri.parse('$baseUrl/api/contacts/$contactId'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
    );
    
    if (response.statusCode != 200) {
      final error = jsonDecode(response.body);
      throw Exception(error['detail'] ?? 'Failed to delete contact');
    }
  }
}


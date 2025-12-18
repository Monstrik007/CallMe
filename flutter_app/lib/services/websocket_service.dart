import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:uuid/uuid.dart';
import 'auth_service.dart';

class WebSocketService {
  static const String baseUrl = 'ws://127.0.0.1:8000';
  WebSocketChannel? _channel;
  String? _connectionId;
  final AuthService _authService = AuthService();
  bool _isAuthenticated = false;
  final Completer<void>? _authCompleter = null;
  StreamSubscription? _channelSubscription;
  
  final StreamController<Map<String, dynamic>> _messageController =
      StreamController<Map<String, dynamic>>.broadcast();
  
  Stream<Map<String, dynamic>> get messageStream => _messageController.stream;
  
  bool get isConnected => _channel != null && _isAuthenticated;
  
  Future<void> connect() async {
    if (_channel != null && _isAuthenticated) {
      print('WebSocket already connected and authenticated');
      return;
    }
    
    // If channel exists but not authenticated, close it and reconnect
    if (_channel != null && !_isAuthenticated) {
      print('WebSocket channel exists but not authenticated, closing and reconnecting...');
      try {
        await _channelSubscription?.cancel();
        _channelSubscription = null;
        _channel?.sink.close();
      } catch (e) {
        print('Error closing old channel: $e');
      }
      _channel = null;
      _connectionId = null;
    }
    
    final token = await _authService.getToken();
    if (token == null) throw Exception('Not authenticated');
    
    // Get current user info for logging
    final user = await _authService.getUser();
    final userId = user?['id'] ?? 'unknown';
    
    _connectionId = const Uuid().v4();
    final wsUrl = '$baseUrl/ws/$_connectionId';
    
    print('Connecting to WebSocket: $wsUrl (user_id: $userId)');
    try {
      _channel = WebSocketChannel.connect(Uri.parse(wsUrl));
    } catch (e) {
      print('Error connecting to WebSocket: $e');
      rethrow;
    }
    
    // Wait for connection and send authentication
    final completer = Completer<void>();
    
    // Cancel existing subscription if any
    await _channelSubscription?.cancel();
    
    // Subscribe to stream FIRST, before sending any messages
    _channelSubscription = _channel!.stream.listen(
      (message) {
        try {
          final data = jsonDecode(message);
          print('WebSocket received: ${data['type']}');
          
          // Handle auth success
          if (data['type'] == 'auth_success') {
            print('WebSocket authentication successful');
            _isAuthenticated = true;
            if (!completer.isCompleted) {
              completer.complete();
            }
          }
          
          _messageController.add(data);
        } catch (e) {
          print('Error parsing WebSocket message: $e');
        }
      },
      onError: (error) {
        print('WebSocket error: $error');
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
      onDone: () {
        print('WebSocket connection closed');
        _channel = null;
        _connectionId = null;
        _isAuthenticated = false;
        _channelSubscription = null;
      },
    );
    
    // Wait a bit for connection to be established
    await Future.delayed(const Duration(milliseconds: 100));
    
    // Send authentication
    print('Sending authentication... (user_id: $userId, connection_id: $_connectionId)');
    _channel!.sink.add(jsonEncode({
      'type': 'auth',
      'token': token,
    }));
    
    // Wait for auth confirmation with timeout
    try {
      await completer.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          throw Exception('WebSocket authentication timeout');
        },
      );
      print('WebSocket connected and authenticated');
    } catch (e) {
      print('WebSocket authentication failed: $e');
      _channel?.sink.close();
      _channel = null;
      _connectionId = null;
      rethrow;
    }
  }
  
  void disconnect() async {
    await _channelSubscription?.cancel();
    _channelSubscription = null;
    _channel?.sink.close();
    _channel = null;
    _connectionId = null;
    _isAuthenticated = false;
  }
  
  void sendMessage(Map<String, dynamic> message) {
    if (_channel != null) {
      _channel!.sink.add(jsonEncode(message));
    }
  }
  
  void dispose() {
    disconnect();
    _messageController.close();
  }
}


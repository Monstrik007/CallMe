import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/websocket_service.dart';
import 'call_screen.dart';

class IncomingCallScreen extends StatefulWidget {
  final int contactId;
  final String contactUsername;
  final String? contactAvatarUrl;
  final String callId;
  final Map<String, dynamic> offer;

  const IncomingCallScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
    this.contactAvatarUrl,
    required this.callId,
    required this.offer,
  });

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen> with SingleTickerProviderStateMixin {
  WebSocketService? _wsService;
  StreamSubscription? _messageSubscription;
  bool _isHandled = false;
  late AnimationController _backgroundAnimationController;

  @override
  void initState() {
    super.initState();
    _backgroundAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(); // Бесконечная цикличная анимация
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_wsService == null) {
      _wsService = Provider.of<WebSocketService>(context, listen: false);
      _listenForCallEnd();
    }
  }

  void _listenForCallEnd() {
    _messageSubscription = _wsService!.messageStream.listen((message) {
      if (message['type'] == 'call_end' && 
          message['call_id'] == widget.callId &&
          mounted &&
          !_isHandled) {
        _isHandled = true;
        Navigator.of(context).pop();
      }
    });
  }

  void _acceptCall() {
    if (_isHandled) return;
    _isHandled = true;
    
    // Navigate to CallScreen with the offer
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => CallScreen(
          contactId: widget.contactId,
          contactUsername: widget.contactUsername,
          contactAvatarUrl: widget.contactAvatarUrl,
          isInitiator: false,
          incomingCallId: widget.callId,
          incomingOffer: widget.offer,
        ),
      ),
    );
  }

  void _rejectCall() {
    if (_isHandled) return;
    _isHandled = true;
    
    // Send call_rejected to notify the caller
    _wsService?.sendMessage({
      'type': 'call_rejected',
      'target_user_id': widget.contactId,
      'call_id': widget.callId,
    });
    
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _messageSubscription?.cancel();
    _backgroundAnimationController.dispose();
    super.dispose();
  }

  ImageProvider _getAvatarImage(String? avatarUrl) {
    if (avatarUrl == null || avatarUrl.isEmpty) return const NetworkImage('');
    if (avatarUrl.startsWith('data:image')) {
      // Base64 изображение
      final base64String = avatarUrl.split(',')[1];
      final bytes = base64Decode(base64String);
      return MemoryImage(Uint8List.fromList(bytes));
    } else {
      // Обычный URL
      return NetworkImage(avatarUrl);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _backgroundAnimationController,
          builder: (context, child) {
            // Плавная цикличная анимация переливающегося фона (используем синус для плавного перехода)
            final value = _backgroundAnimationController.value;
            // Используем синус для плавного циклического перехода от 0 до 1 и обратно
            final sinValue = (1 + math.sin(value * 2 * math.pi)) / 2; // От 0 до 1
            final shimmer = 0.3 + (sinValue * 0.2);
            
            return Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.lerp(
                      const Color(0xFF1F2937),
                      const Color(0xFF374151),
                      shimmer,
                    )!,
                    Color.lerp(
                      const Color(0xFF111827),
                      const Color(0xFF1F2937),
                      shimmer,
                    )!,
                    Color.lerp(
                      const Color(0xFF0B1120),
                      const Color(0xFF111827),
                      shimmer,
                    )!,
                  ],
                  stops: [
                    0.0,
                    0.5 + (sinValue - 0.5) * 0.2,
                    1.0,
                  ],
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Contact avatar/name
                  Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.3),
                          blurRadius: 20,
                          spreadRadius: 5,
                        ),
                      ],
                      gradient: widget.contactAvatarUrl == null || widget.contactAvatarUrl!.isEmpty
                          ? const LinearGradient(
                              colors: [Color(0xFF4F46E5), Color(0xFF06B6D4)],
                            )
                          : null,
                      image: widget.contactAvatarUrl != null && widget.contactAvatarUrl!.isNotEmpty
                          ? DecorationImage(
                              image: _getAvatarImage(widget.contactAvatarUrl),
                              fit: BoxFit.cover,
                              onError: (exception, stackTrace) {
                                // Ignore error, will show initial
                              },
                            )
                          : null,
                    ),
                    child: widget.contactAvatarUrl == null || widget.contactAvatarUrl!.isEmpty
                        ? Center(
                            child: Text(
                              widget.contactUsername[0].toUpperCase(),
                              style: const TextStyle(
                                fontSize: 72,
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(height: 30),
                  Text(
                    widget.contactUsername,
                    style: const TextStyle(
                      fontSize: 28,
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Входящий звонок',
                    style: TextStyle(
                      fontSize: 18,
                      color: Colors.white70,
                    ),
                  ),
                  const Spacer(),
                  // Action buttons
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Reject button
                      FloatingActionButton(
                        heroTag: 'incoming_reject',
                        onPressed: _rejectCall,
                        backgroundColor: Colors.red,
                        child: const Icon(Icons.call_end, color: Colors.white),
                      ),
                      // Accept button
                      FloatingActionButton(
                        heroTag: 'incoming_accept',
                        onPressed: _acceptCall,
                        backgroundColor: Colors.green,
                        child: const Icon(Icons.call, color: Colors.white),
                      ),
                    ],
                  ),
                  const SizedBox(height: 50),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}


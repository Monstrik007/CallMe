import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/websocket_service.dart';
import 'call_screen.dart';
import 'call_rejected_screen.dart';

class OutgoingCallScreen extends StatefulWidget {
  final int contactId;
  final String contactUsername;
  final String? contactAvatarUrl;
  final String callId;

  const OutgoingCallScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
    this.contactAvatarUrl,
    required this.callId,
  });

  @override
  State<OutgoingCallScreen> createState() => _OutgoingCallScreenState();
}

class _OutgoingCallScreenState extends State<OutgoingCallScreen> with SingleTickerProviderStateMixin {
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
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_wsService == null) {
      _wsService = Provider.of<WebSocketService>(context, listen: false);
      // Navigate to CallScreen after a short delay to show the waiting screen
      // CallScreen will create offer and handle everything
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (mounted && !_isHandled) {
          // Small delay to show the outgoing call screen
          await Future.delayed(const Duration(milliseconds: 300));
          if (mounted && !_isHandled) {
            _isHandled = true;
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => CallScreen(
                  contactId: widget.contactId,
                  contactUsername: widget.contactUsername,
                  contactAvatarUrl: widget.contactAvatarUrl,
                  isInitiator: true,
                  incomingCallId: widget.callId, // Pass call_id so CallScreen uses it
                ),
              ),
            );
          }
        }
      });
      _listenForCallEvents();
    }
  }

  void _listenForCallEvents() {
    _messageSubscription = _wsService!.messageStream.listen((message) {
      if (!mounted || _isHandled) return;

      // Handle call_rejected - user rejected the call
      if (message['type'] == 'call_rejected' && message['call_id'] == widget.callId) {
        _isHandled = true;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => CallRejectedScreen(
              contactId: widget.contactId,
              contactUsername: widget.contactUsername,
            ),
          ),
        );
      }
      // Handle call_end - call ended before answer
      else if (message['type'] == 'call_end' && message['call_id'] == widget.callId) {
        _isHandled = true;
        Navigator.of(context).pop();
      }
    });
  }

  void _cancelCall() {
    if (_isHandled) return;
    _isHandled = true;

    _wsService?.sendMessage({
      'type': 'call_end',
      'target_user_id': widget.contactId,
      'call_id': widget.callId,
    });

    Navigator.of(context).pop();
  }

  ImageProvider _getAvatarImage(String? avatarUrl) {
    if (avatarUrl == null || avatarUrl.isEmpty) return const NetworkImage('');
    if (avatarUrl.startsWith('data:image')) {
      try {
        final base64String = avatarUrl.split(',')[1];
        final bytes = base64Decode(base64String);
        return MemoryImage(Uint8List.fromList(bytes));
      } catch (e) {
        return const NetworkImage('');
      }
    } else {
      return NetworkImage(avatarUrl);
    }
  }

  @override
  void dispose() {
    _messageSubscription?.cancel();
    _backgroundAnimationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _backgroundAnimationController,
          builder: (context, child) {
            final value = _backgroundAnimationController.value;
            final sinValue = (1 + math.sin(value * 2 * math.pi)) / 2;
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
                    'Исходящий звонок',
                    style: TextStyle(
                      fontSize: 18,
                      color: Colors.white70,
                    ),
                  ),
                  const Spacer(),
                  // Cancel button
                  FloatingActionButton(
                    heroTag: 'outgoing_cancel',
                    onPressed: _cancelCall,
                    backgroundColor: Colors.red,
                    child: const Icon(Icons.call_end, color: Colors.white),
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


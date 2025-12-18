import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/websocket_service.dart';
import 'call_screen.dart';

class IncomingCallScreen extends StatefulWidget {
  final int contactId;
  final String contactUsername;
  final String callId;
  final Map<String, dynamic> offer;

  const IncomingCallScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
    required this.callId,
    required this.offer,
  });

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen> {
  WebSocketService? _wsService;
  StreamSubscription? _messageSubscription;
  bool _isHandled = false;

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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black87,
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Contact avatar/name
            CircleAvatar(
              radius: 60,
              backgroundColor: Colors.blue,
              child: Text(
                widget.contactUsername[0].toUpperCase(),
                style: const TextStyle(fontSize: 48, color: Colors.white),
              ),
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
      ),
    );
  }
}


import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../../services/websocket_service.dart';
import 'call_rejected_screen.dart';
import 'call_ended_screen.dart';

class CallScreen extends StatefulWidget {
  final int contactId;
  final String contactUsername;
  final bool isInitiator;
  final String? incomingCallId; // For incoming calls, pass the call_id from the offer
  final Map<String, dynamic>? incomingOffer; // For incoming calls, pass the offer

  const CallScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
    this.isInitiator = false,
    this.incomingCallId,
    this.incomingOffer,
  });

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  WebSocketService? _wsService;
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _isConnected = false;
  bool _isCallActive = false;
  String? _callId;
  StreamSubscription? _messageSubscription;
  final List<RTCIceCandidate> _iceCandidates = [];
  bool _wsInitialized = false;
  bool _isEnding = false; // Flag to prevent multiple end calls
  bool _isMicMuted = false;
  bool _isCameraOff = true; // Start with camera off by default
  DateTime? _callStartTime;
  Duration _callDuration = Duration.zero;
  Timer? _callTimer;
  Alignment _localVideoAlignment = Alignment.topRight;

  @override
  void initState() {
    super.initState();
    _initRenderers();
  }
  
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_wsInitialized) {
      _wsService = Provider.of<WebSocketService>(context, listen: false);
      _initializeCall();
      _wsInitialized = true;
    }
  }

  Future<void> _initRenderers() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
  }

  Future<void> _initializeCall() async {
    if (_wsService == null) {
      print('CallScreen: WebSocketService not initialized');
      return;
    }
    
    try {
      // Initialize renderers first
      await _initRenderers();
      
      // Ensure WebSocket is connected (may already be connected from ContactsScreen)
      try {
        await _wsService!.connect();
      } catch (e) {
        print('WebSocket connection attempt: $e (may already be connected)');
      }
      
      // Use incoming call_id if provided (for incoming calls), otherwise generate new one
      _callId = widget.incomingCallId ?? const Uuid().v4();
      print('Call initialized with ID: $_callId, Initiator: ${widget.isInitiator}');
      
      // Create peer connection with proper configuration
      _peerConnection = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
          {'urls': 'stun:stun1.l.google.com:19302'},
        ],
        'sdpSemantics': 'unified-plan',
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
      });

      // Get user media - request separately to trigger permission dialogs
      MediaStream? videoStream;
      MediaStream? audioStream;
      
      // First, try to get video (this will trigger camera permission dialog)
      try {
        print('CallScreen: Requesting camera access...');
        videoStream = await navigator.mediaDevices.getUserMedia({
          'video': {
            'mandatory': {
              'minWidth': '640',
              'minHeight': '480',
              'minFrameRate': '15',
            },
            'facingMode': 'user',
            'optional': [],
          },
          'audio': false,
        });
        print('CallScreen: Camera access granted, video tracks: ${videoStream.getVideoTracks().length}');
      } catch (e) {
        print('CallScreen: Camera access failed: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Камера недоступна. Проверьте разрешения в Системных настройках > Конфиденциальность и безопасность > Камера'),
              duration: Duration(seconds: 3),
            ),
          );
        }
      }
      
      // Then, try to get audio (this will trigger microphone permission dialog)
      try {
        print('CallScreen: Requesting microphone access...');
        audioStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        print('CallScreen: Microphone access granted, audio tracks: ${audioStream.getAudioTracks().length}');
      } catch (e) {
        print('CallScreen: Microphone access failed: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Микрофон недоступен. Проверьте разрешения в Системных настройках > Конфиденциальность и безопасность > Микрофон'),
              duration: Duration(seconds: 3),
            ),
          );
        }
      }
      
      // Combine streams if we have at least audio
      if (audioStream != null) {
        if (videoStream != null) {
          // Add video tracks to audio stream
          videoStream.getVideoTracks().forEach((track) {
            audioStream!.addTrack(track);
          });
          _localStream = audioStream;
          print('CallScreen: Combined audio and video streams');
        } else {
          _localStream = audioStream;
          print('CallScreen: Using audio-only stream');
        }
      } else if (videoStream != null) {
        _localStream = videoStream;
        print('CallScreen: Using video-only stream (no audio)');
      } else {
        print('CallScreen: ERROR - No media access granted!');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Не удалось получить доступ к камере или микрофону. Проверьте разрешения в Системных настройках.'),
              duration: Duration(seconds: 5),
            ),
          );
          Navigator.of(context).pop();
        }
        return;
      }

      if (_localStream != null) {
        print('CallScreen: Setting local stream to renderer');
        print('CallScreen: Local stream tracks: ${_localStream!.getTracks().length}');
        print('CallScreen: Audio tracks: ${_localStream!.getAudioTracks().length}');
        print('CallScreen: Video tracks: ${_localStream!.getVideoTracks().length}');
        
        // Ensure all tracks are enabled (respect initial camera state)
        _localStream!.getTracks().forEach((track) {
          if (track.kind == 'video') {
            track.enabled = !_isCameraOff;
          } else {
            track.enabled = true; // microphone включен по умолчанию
          }
          print('CallScreen: Track ${track.kind} (id: ${track.id}) - enabled: ${track.enabled}, muted: ${track.muted}');
        });
        
        // Add tracks to peer connection BEFORE setting srcObject
        _localStream!.getTracks().forEach((track) {
          print('CallScreen: Adding track to peer connection: ${track.kind}, enabled: ${track.enabled}, id: ${track.id}');
          try {
            _peerConnection!.addTrack(track, _localStream!);
            print('CallScreen: Track ${track.kind} added successfully');
          } catch (e) {
            print('CallScreen: ERROR adding track ${track.kind}: $e');
          }
        });
        
        // Set srcObject after tracks are added
        _localRenderer.srcObject = _localStream;
        
        // Wait a bit for renderer to initialize
        await Future.delayed(const Duration(milliseconds: 200));
        
        // Verify tracks are still enabled
        _localStream!.getTracks().forEach((track) {
          print('CallScreen: After setup - Track ${track.kind} enabled: ${track.enabled}, muted: ${track.muted}');
        });
        
        // Update UI to show local video
        if (mounted) {
          setState(() {
            // Force UI update to show local video
          });
        }
        
        print('CallScreen: Local renderer srcObject set, video should be visible now');
      } else {
        print('CallScreen: ERROR - _localStream is null!');
      }

      // Listen for ICE candidates
      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) {
        _iceCandidates.add(candidate);
        _wsService?.sendMessage({
          'type': 'ice_candidate',
          'target_user_id': widget.contactId,
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
          'call_id': _callId,
        });
      };

      // Listen for remote stream
      _peerConnection!.onTrack = (RTCTrackEvent event) {
        print('CallScreen: Received remote track: ${event.track.kind}, id: ${event.track.id}');
        
        // Always enable the track first
        event.track.enabled = true;
        print('CallScreen: Remote ${event.track.kind} track enabled: ${event.track.enabled}, muted: ${event.track.muted}');
        
        // For audio tracks, ensure they're set up for playback
        if (event.track.kind == 'audio') {
          print('CallScreen: Setting up audio track for playback');
          // Audio tracks should automatically play when added to a stream and enabled
        }
        
        if (event.streams.isNotEmpty) {
          final remoteStream = event.streams[0];
          print('CallScreen: Setting remote stream to renderer, tracks: ${remoteStream.getTracks().length}');
          
          // Enable all remote tracks and verify they're active
          remoteStream.getTracks().forEach((track) {
            track.enabled = true;
            print('CallScreen: Remote stream track ${track.kind} enabled: ${track.enabled}, muted: ${track.muted}');
            
            // Listen for track state changes
            track.onEnded = () {
              print('CallScreen: Remote ${track.kind} track ended');
            };
          });
          
          // Set remote stream to renderer (for video)
          _remoteRenderer.srcObject = remoteStream;
          
          setState(() {
            _isConnected = true;
            _isCallActive = true;
          });
          print('CallScreen: Remote stream set, connected: $_isConnected');
        } else {
          print('CallScreen: WARNING - Remote track received but no streams! Track will still be enabled.');
        }
      };
      
      // Listen for connection state changes
      _peerConnection!.onConnectionState = (RTCPeerConnectionState state) {
        print('CallScreen: Connection state changed to $state');
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          setState(() {
            _isConnected = true;
            _isCallActive = true;
            if (_callStartTime == null) {
              _callStartTime = DateTime.now();
              _callTimer?.cancel();
              _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
                if (!mounted || _callStartTime == null) return;
                setState(() {
                  _callDuration = DateTime.now().difference(_callStartTime!);
                });
              });
            }
          });
        }
      };

      // If this is an incoming call with an offer, handle it immediately
      if (!widget.isInitiator && widget.incomingOffer != null) {
        print('CallScreen: Handling incoming offer immediately');
        await _handleOffer({
          'from_user_id': widget.contactId,
          'call_id': _callId,
          'offer': widget.incomingOffer,
        });
      }

      // Listen for WebSocket messages
      _messageSubscription = _wsService!.messageStream.listen((message) {
        print('CallScreen: Received WebSocket message: ${message['type']}, call_id: ${message['call_id']}, expected: $_callId');
        
        // Ignore call_offer messages - they're handled by ContactsScreen for incoming calls
        // CallScreen only handles offers for the current call (when isInitiator=false)
        if (message['type'] == 'call_offer') {
          // Only handle if this is for the current call and we're the recipient
          if (message['call_id'] == _callId && !widget.isInitiator && widget.incomingOffer == null) {
            print('CallScreen: Handling call_offer for current call');
            _handleOffer(message);
          } else {
            print('CallScreen: Ignoring call_offer (handled by ContactsScreen or different call_id)');
          }
          return;
        }
        
        // Handle call_error - check if it's for this call or general error
        if (message['type'] == 'call_error') {
          // If call_id matches or no call_id specified, it's for this call
          if (message['call_id'] == null || message['call_id'] == _callId) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(message['message'] ?? 'Ошибка звонка'),
                  duration: const Duration(seconds: 3),
                ),
              );
              Navigator.of(context).pop();
            }
            return;
          }
          // Otherwise ignore - it's for a different call
          return;
        }
        
        // Handle call_rejected - show "Abonent busy" screen
        if (message['type'] == 'call_rejected') {
          if (message['call_id'] == _callId && widget.isInitiator) {
            if (mounted) {
              Navigator.of(context).pushReplacement(
                MaterialPageRoute(
                  builder: (_) => CallRejectedScreen(
                    contactId: widget.contactId,
                    contactUsername: widget.contactUsername,
                  ),
                ),
              );
            }
            return;
          }
          return;
        }
        
        // Check call_id for other messages
        if (message['call_id'] != _callId) {
          print('CallScreen: Ignoring message for different call_id');
          return;
        }

        switch (message['type']) {
          case 'call_answer':
            if (widget.isInitiator) {
              _handleAnswer(message);
            }
            break;
          case 'ice_candidate':
            _handleIceCandidate(message);
            break;
          case 'call_end':
            if (!_isEnding) {
              _endCall(sendSignal: false);
            }
            break;
        }
      });

      if (widget.isInitiator) {
        // Wait a bit for WebSocket to be ready
        await Future.delayed(const Duration(milliseconds: 500));
        await _createOffer();
      }

      setState(() => _isCallActive = true);
    } catch (e) {
      print('Call initialization error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка инициализации звонка: $e')),
        );
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _createOffer() async {
    try {
      print('CallScreen: Creating offer...');
      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);
      print('CallScreen: Offer created, sending to user ${widget.contactId}, call_id: $_callId');
      
      final message = {
        'type': 'call_offer',
        'target_user_id': widget.contactId,
        'offer': {
          'type': offer.type,
          'sdp': offer.sdp,
        },
        'call_id': _callId,
      };
      
      print('CallScreen: Sending call_offer message: $message');
      _wsService?.sendMessage(message);
      print('CallScreen: Call offer sent');
    } catch (e) {
      print('CallScreen: Error creating offer: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка создания предложения: $e')),
        );
      }
    }
  }

  Future<void> _handleOffer(Map<String, dynamic> message) async {
    try {
      print('CallScreen: Handling offer from ${message['from_user_id']}, call_id: ${message['call_id']}');
      
      // Update call_id if this is an incoming call
      if (message['call_id'] != null && message['call_id'] != _callId) {
        print('CallScreen: Updating call_id from $_callId to ${message['call_id']}');
        _callId = message['call_id'];
      }
      
      final offer = message['offer'];
      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(offer['sdp'], offer['type']),
      );
      
      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      print('CallScreen: Answer created, sending back to ${message['from_user_id']}');
      
      setState(() {
        _isCallActive = true;
      });
      
      _wsService!.sendMessage({
        'type': 'call_answer',
        'target_user_id': message['from_user_id'],
        'answer': {
          'type': answer.type,
          'sdp': answer.sdp,
        },
        'call_id': _callId,
      });
    } catch (e) {
      print('CallScreen: Error handling offer: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка обработки предложения: $e')),
        );
      }
    }
  }

  Future<void> _handleAnswer(Map<String, dynamic> message) async {
    try {
      print('Handling answer from ${message['from_user_id']}');
      final answer = message['answer'];
      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(answer['sdp'], answer['type']),
      );
      print('Remote description set');
      setState(() {
        _isCallActive = true;
      });
    } catch (e) {
      print('Error handling answer: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка обработки ответа: $e')),
        );
      }
    }
  }

  Future<void> _handleIceCandidate(Map<String, dynamic> message) async {
    try {
      print('Handling ICE candidate');
      final candidate = message['candidate'];
      await _peerConnection!.addCandidate(
        RTCIceCandidate(
          candidate['candidate'],
          candidate['sdpMid'],
          candidate['sdpMLineIndex'],
        ),
      );
    } catch (e) {
      print('Error handling ICE candidate: $e');
    }
  }

  void _endCall({bool sendSignal = true}) {
    if (_isEnding) return; // Prevent multiple calls
    _isEnding = true;

    _callTimer?.cancel();

    if (sendSignal && _callId != null && _wsService != null) {
      _wsService!.sendMessage({
        'type': 'call_end',
        'target_user_id': widget.contactId,
        'call_id': _callId,
      });
    }

    _isCallActive = false;
    _localStream?.dispose();
    _peerConnection?.close();
    _localRenderer.dispose();
    _remoteRenderer.dispose();

    final duration = _callDuration;

    // Use SchedulerBinding to safely navigate to "call ended" screen
    if (mounted) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => CallEndedScreen(
              contactUsername: widget.contactUsername,
              callDuration: duration,
            ),
          ),
        );
      });
    }
  }
  
  void _toggleMicrophone() {
    if (_localStream == null) return;
    
    setState(() {
      _isMicMuted = !_isMicMuted;
    });
    
    _localStream!.getAudioTracks().forEach((track) {
      track.enabled = !_isMicMuted;
    });
  }
  
  void _toggleCamera() {
    if (_localStream == null) return;
    
    setState(() {
      _isCameraOff = !_isCameraOff;
    });
    
    _localStream!.getVideoTracks().forEach((track) {
      track.enabled = !_isCameraOff;
    });
  }

  @override
  void dispose() {
    _callTimer?.cancel();
    _messageSubscription?.cancel();
    _localStream?.dispose();
    _peerConnection?.close();
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    // Don't disconnect WebSocket here - it's shared across screens
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            // Remote video
            Expanded(
              child: Stack(
                children: [
                  _isConnected
                      ? RTCVideoView(
                          _remoteRenderer,
                          mirror: false,
                          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                        )
                      : Container(
                          color: Colors.grey[900],
                          child: Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                CircleAvatar(
                                  radius: 50,
                                  child: Text(
                                    widget.contactUsername[0].toUpperCase(),
                                    style: const TextStyle(fontSize: 40),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  widget.contactUsername,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 24,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _isCallActive ? 'Соединение...' : 'Звонок',
                                  style: const TextStyle(
                                    color: Colors.grey,
                                    fontSize: 16,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                  // Local video (small overlay) - show only when camera is on, draggable with snapping
                  if (_localStream != null && !_isCameraOff)
                    LayoutBuilder(
                      builder: (context, constraints) {
                        return AnimatedAlign(
                          alignment: _localVideoAlignment,
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOut,
                          child: GestureDetector(
                            onPanUpdate: (details) {
                              final width = constraints.maxWidth;
                              final height = constraints.maxHeight;
                              if (width == 0 || height == 0) return;

                              setState(() {
                                final dx = details.delta.dx / (width / 2);
                                final dy = details.delta.dy / (height / 2);
                                _localVideoAlignment = Alignment(
                                  (_localVideoAlignment.x + dx).clamp(-1.0, 1.0),
                                  (_localVideoAlignment.y + dy).clamp(-1.0, 1.0),
                                );
                              });
                            },
                            onPanEnd: (_) {
                              setState(() {
                                final targets = [
                                  Alignment.topLeft,
                                  Alignment.topRight,
                                  Alignment.bottomLeft,
                                  Alignment.bottomRight,
                                ];
                                Alignment nearest = targets.first;
                                double minDist = double.infinity;
                                for (final t in targets) {
                                  final dx = t.x - _localVideoAlignment.x;
                                  final dy = t.y - _localVideoAlignment.y;
                                  final dist = dx * dx + dy * dy;
                                  if (dist < minDist) {
                                    minDist = dist;
                                    nearest = t;
                                  }
                                }
                                _localVideoAlignment = nearest;
                              });
                            },
                            child: Container(
                              width: 120,
                              height: 160,
                              decoration: BoxDecoration(
                                color: Colors.black,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: Colors.white, width: 2),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: RTCVideoView(
                                  _localRenderer,
                                  mirror: true,
                                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
            // Controls + call duration
            Container(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_callStartTime != null)
                    Text(
                      () {
                        final d = _callDuration;
                        final hours = d.inHours;
                        final minutes = d.inMinutes.remainder(60);
                        final seconds = d.inSeconds.remainder(60);
                        if (hours > 0) {
                          return '${hours.toString().padLeft(2, '0')}:'
                              '${minutes.toString().padLeft(2, '0')}:'
                              '${seconds.toString().padLeft(2, '0')}';
                        }
                        return '${minutes.toString().padLeft(2, '0')}:'
                            '${seconds.toString().padLeft(2, '0')}';
                      }(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  if (_callStartTime != null) const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Microphone toggle
                      FloatingActionButton(
                        heroTag: 'mic_toggle',
                        onPressed: _toggleMicrophone,
                        backgroundColor: _isMicMuted ? Colors.red : Colors.grey[800],
                        child: Icon(_isMicMuted ? Icons.mic_off : Icons.mic),
                      ),
                      // Camera toggle
                      FloatingActionButton(
                        heroTag: 'camera_toggle',
                        onPressed: _toggleCamera,
                        backgroundColor: _isCameraOff ? Colors.red : Colors.grey[800],
                        child: Icon(_isCameraOff ? Icons.videocam_off : Icons.videocam),
                      ),
                      // End call
                      FloatingActionButton(
                        heroTag: 'end_call',
                        onPressed: _endCall,
                        backgroundColor: Colors.red,
                        child: const Icon(Icons.call_end),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}


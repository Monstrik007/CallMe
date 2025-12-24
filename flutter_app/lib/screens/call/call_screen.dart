import 'dart:async';
import 'dart:ui';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../../services/websocket_service.dart';
import 'call_rejected_screen.dart';
import 'call_ended_screen.dart';
import 'applications/music.dart';
import 'applications/display.dart';

class CallScreen extends StatefulWidget {
  final int contactId;
  final String contactUsername;
  final String? contactAvatarUrl;
  final bool isInitiator;
  final String? incomingCallId; // For incoming calls, pass the call_id from the offer
  final Map<String, dynamic>? incomingOffer; // For incoming calls, pass the offer

  const CallScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
    this.contactAvatarUrl,
    this.isInitiator = false,
    this.incomingCallId,
    this.incomingOffer,
  });

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with SingleTickerProviderStateMixin {
  WebSocketService? _wsService;
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _isConnected = false;
  bool _isCallActive = false;
  bool _hasRemoteVideo = false; // Флаг наличия видео от собеседника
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
  bool _showAppsPanel = false; // Показывать ли панель приложений (музыка и демонстрация экрана)
  late AnimationController _backgroundAnimationController; // Анимация для фона
  
  // Менеджеры для приложений
  MusicManager? _musicManager;
  DisplayManager? _displayManager;
  
  // Геттеры для доступа к переменным через менеджеры (для обратной совместимости с UI)
  bool get _isMusicPlaying => _musicManager?.isMusicPlaying ?? false;
  bool get _showMusicSearch => _musicManager?.showMusicSearch ?? false;
  List<Map<String, dynamic>> get _musicSearchResults => _musicManager?.musicSearchResults ?? [];
  bool get _isSearchingMusic => _musicManager?.isSearchingMusic ?? false;
  String? get _currentMusicTitle => _musicManager?.currentMusicTitle;
  String? get _currentMusicThumbnail => _musicManager?.currentMusicThumbnail;
  bool get _isScreenSharing => _displayManager?.isScreenSharing ?? false;
  bool get _isRemoteScreenSharing => _displayManager?.isRemoteScreenSharing ?? false;
  bool get _isRemoteMusic => _musicManager?.isRemoteMusic ?? false;
  int? get _realAudioDuration => _musicManager?.realAudioDuration;
  int? get _musicDuration => _musicManager?.musicDuration;

  @override
  void initState() {
    super.initState();
    print('CallScreen: Initializing with contactUsername = ${widget.contactUsername}, hasAvatar = ${widget.contactAvatarUrl != null && widget.contactAvatarUrl!.isNotEmpty}');
    _backgroundAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(); // Бесконечная цикличная анимация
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
  
  // Инициализация менеджеров приложений
  void _initializeManagers() {
    if (_wsService != null && _callId != null && _musicManager == null) {
      _musicManager = MusicManager(
        wsService: _wsService,
        callId: _callId,
        contactId: widget.contactId,
        context: context,
        onStateChanged: () => setState(() {}),
      );
      
      _displayManager = DisplayManager(
        peerConnection: _peerConnection,
        localStream: _localStream,
        localRenderer: _localRenderer,
        wsService: _wsService,
        callId: _callId,
        contactId: widget.contactId,
        isCameraOff: _isCameraOff,
        context: context,
        onStateChanged: () => setState(() {}),
        createCameraTrackIfNeeded: _createCameraTrackIfNeeded,
      );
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
        } else if (event.track.kind == 'video') {
          // Отслеживаем наличие видео трека
          setState(() {
            _hasRemoteVideo = true;
          });
        }
        
        if (event.streams.isNotEmpty) {
          final remoteStream = event.streams[0];
          print('CallScreen: Setting remote stream to renderer, tracks: ${remoteStream.getTracks().length}');
          
          // Проверяем наличие видео треков
          final hasVideoTrack = remoteStream.getVideoTracks().isNotEmpty;
          
          // Enable all remote tracks and verify they're active
          remoteStream.getTracks().forEach((track) {
            track.enabled = true;
            print('CallScreen: Remote stream track ${track.kind} enabled: ${track.enabled}, muted: ${track.muted}');
            
            // Для видео треков проверяем состояние muted
            if (track.kind == 'video') {
              final videoTrack = track as MediaStreamTrack;
              // Проверяем начальное состояние
              if (videoTrack.muted == true) {
                setState(() {
                  _hasRemoteVideo = false;
                });
              }
              
              // Слушаем изменения состояния muted (когда камера включается/выключается)
              videoTrack.onMute = () {
                print('CallScreen: Remote video track muted');
                setState(() {
                  _hasRemoteVideo = false;
                });
              };
              
              videoTrack.onUnMute = () {
                print('CallScreen: Remote video track unmuted');
                setState(() {
                  _hasRemoteVideo = true;
                });
              };
            }
            
            // Listen for track state changes
            track.onEnded = () {
              print('CallScreen: Remote ${track.kind} track ended');
              if (track.kind == 'video') {
                setState(() {
                  _hasRemoteVideo = false;
                });
              }
            };
          });
          
          // Set remote stream to renderer (for video)
          _remoteRenderer.srcObject = remoteStream;
          
          // Проверяем, что видео трек действительно активен (не muted)
          final videoTracks = remoteStream.getVideoTracks();
          final hasActiveVideo = videoTracks.isNotEmpty && 
                                 videoTracks.any((track) => track.enabled && track.muted != true);
          
          setState(() {
            _isConnected = true;
            _isCallActive = true;
            _hasRemoteVideo = hasActiveVideo;
          });
          print('CallScreen: Remote stream set, connected: $_isConnected, hasVideo: $_hasRemoteVideo, hasActiveVideo: $hasActiveVideo, tracks: ${videoTracks.length}');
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
          case 'music_start':
            _musicManager?.handleMusicStart(message);
            break;
          case 'music_stop':
            _musicManager?.handleMusicStop();
            break;
          case 'music_pause':
            _musicManager?.handleMusicPause(message);
            break;
          case 'music_sync':
            _musicManager?.handleMusicSync(message);
            break;
          case 'music_seek':
            _musicManager?.handleMusicSeekMessage(message);
            break;
          case 'screen_share_start':
            _displayManager?.handleScreenShareStart();
            break;
          case 'screen_share_stop':
            _displayManager?.handleScreenShareStop(_remoteRenderer);
            break;
        }
      });

      if (widget.isInitiator) {
        // Wait a bit for WebSocket to be ready
        await Future.delayed(const Duration(milliseconds: 500));
        await _createOffer();
      }

      // Инициализируем менеджеры приложений после установки _callId
      _initializeManagers();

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
      
      print('CallScreen: Sending call_offer message to user ${widget.contactId}');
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
    // Stop screen sharing if active
    _displayManager?.dispose();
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
    
    // Получаем все видео треки из локального stream
    final videoTracks = _localStream!.getVideoTracks();
    
    // Проверяем, что это трек камеры, а не экрана
    // Трек экрана должен быть остановлен и удален после демонстрации
    for (var track in videoTracks) {
      // Если это трек камеры (не экрана), включаем/выключаем его
      // Проверяем что трек не является треком экрана (он должен быть в displayManager)
      final isScreenTrack = _displayManager?.screenStream != null && 
          _displayManager!.screenStream!.getVideoTracks().contains(track);
      if (!isScreenTrack) {
        track.enabled = !_isCameraOff;
        print('CallScreen: Camera track ${track.id} enabled: ${track.enabled}');
      }
    }
    
    // Если камера включается, но трека нет (например, после демонстрации экрана)
    if (!_isCameraOff && videoTracks.isEmpty && _displayManager?.originalVideoTrack == null) {
      // Создаем новый трек камеры
      _createCameraTrackIfNeeded();
    }
  }
  
  Future<void> _createCameraTrackIfNeeded() async {
    if (_localStream == null || _peerConnection == null) return;
    
    try {
      print('CallScreen: Creating camera track as it was missing');
      final cameraStream = await navigator.mediaDevices.getUserMedia({
        'video': {
          'mandatory': {
            'minWidth': '640',
            'minHeight': '480',
            'minFrameRate': '15',
          },
          'facingMode': 'user',
        },
        'audio': false,
      });
      final cameraTrack = cameraStream.getVideoTracks().first;
      
      final senders = await _peerConnection!.getSenders();
      RTCRtpSender? videoSender;
      for (var sender in senders) {
        if (sender.track != null && sender.track!.kind == 'video') {
          videoSender = sender;
          break;
        }
      }
      
      if (videoSender != null) {
        await videoSender.replaceTrack(cameraTrack);
      } else {
        await _peerConnection!.addTrack(cameraTrack, _localStream!);
      }
      
      _localStream!.addTrack(cameraTrack);
      cameraTrack.enabled = true;
      _localRenderer.srcObject = _localStream;
      // Обновляем originalVideoTrack в displayManager если он существует
      if (_displayManager != null) {
        _displayManager!.originalVideoTrack = cameraTrack;
      }
      
      print('CallScreen: Camera track created successfully');
    } catch (e) {
      print('CallScreen: Error creating camera track: $e');
    }
  }
  
  Future<void> _toggleScreenShare() async {
    await _displayManager?.toggleScreenShare();
  }
  
  // Вспомогательная функция для дефолтной иконки музыки
  Widget _buildDefaultMusicIcon({double? size}) {
    final iconSize = size ?? 52;
    return Container(
      width: iconSize,
      height: iconSize,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.purple.withOpacity(0.7),
            Colors.blue.withOpacity(0.7),
          ],
        ),
      ),
      child: Icon(
        Icons.music_note_rounded,
        color: Colors.white,
        size: iconSize * 0.54,
      ),
    );
  }
  
  void _toggleMusic() {
    _musicManager?.toggleMusic();
  }
  
  void _toggleAppsPanel() {
    setState(() {
      _showAppsPanel = !_showAppsPanel;
    });
  }
  
  // Поиск музыки через mp3go или другой сервис
  Future<void> _searchMusicOnline(String query) async {
    await _musicManager?.searchMusicOnline(query);
  }
  
  // Воспроизведение музыки из онлайн источника
  Future<void> _playOnlineMusic(Map<String, dynamic> track) async {
    await _musicManager?.playOnlineMusic(track);
  }
  
  Future<void> _renegotiate() async {
    try {
      if (_peerConnection == null) return;
      
      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);
      
      _wsService?.sendMessage({
        'type': 'call_offer',
        'target_user_id': widget.contactId,
        'offer': {
          'type': offer.type,
          'sdp': offer.sdp,
        },
        'call_id': _callId,
      });
    } catch (e) {
      print('Error renegotiating: $e');
    }
  }
  
  // Обработка изменения позиции (перемотки) - вызывается когда пользователь перематывает
  Future<void> _handleMusicSeek(int positionMs) async {
    await _musicManager?.handleMusicSeek(positionMs);
  }

  ImageProvider _getAvatarImage(String? avatarUrl) {
    if (avatarUrl == null || avatarUrl.isEmpty) {
      return const NetworkImage('');
    }
    if (avatarUrl.startsWith('data:image')) {
      // Base64 изображение
      try {
        final base64String = avatarUrl.split(',')[1];
        final bytes = base64Decode(base64String);
        return MemoryImage(Uint8List.fromList(bytes));
      } catch (e) {
        return const NetworkImage('');
      }
    } else {
      // Обычный URL
      return NetworkImage(avatarUrl);
    }
  }

  @override
  void dispose() {
    _callTimer?.cancel();
    _messageSubscription?.cancel();
    _backgroundAnimationController.dispose();
    _musicManager?.dispose();
    _displayManager?.dispose();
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
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            // Music search bar with Liquid Glass effect
            AnimatedSlide(
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeOutCubic,
              offset: _showMusicSearch ? Offset.zero : const Offset(0, -1),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 300),
                opacity: _showMusicSearch ? 1.0 : 0.0,
                child: _showMusicSearch
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                        margin: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.purple.withOpacity(0.3),
                              blurRadius: 30,
                              spreadRadius: -5,
                              offset: const Offset(0, 10),
                            ),
                            BoxShadow(
                              color: Colors.black.withOpacity(0.5),
                              blurRadius: 20,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(24),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Colors.white.withOpacity(0.25),
                                    Colors.white.withOpacity(0.1),
                                  ],
                                ),
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.2),
                                  width: 1.5,
                                ),
                              ),
                              child: Column(
                                children: [
                                  // Search field with glass effect
                                  Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(16),
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          Colors.white.withOpacity(0.15),
                                          Colors.white.withOpacity(0.05),
                                        ],
                                      ),
                                      border: Border.all(
                                        color: Colors.white.withOpacity(0.1),
                                        width: 1,
                                      ),
                                    ),
                                    child: TextField(
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w500,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'Поиск музыки...',
                                        hintStyle: TextStyle(
                                          color: Colors.white.withOpacity(0.5),
                                          fontWeight: FontWeight.w400,
                                        ),
                                        prefixIcon: Icon(
                                          Icons.search_rounded,
                                          color: Colors.white.withOpacity(0.7),
                                          size: 24,
                                        ),
                                        suffixIcon: _isSearchingMusic
                                            ? Padding(
                                                padding: const EdgeInsets.all(14.0),
                                                child: SizedBox(
                                                  width: 20,
                                                  height: 20,
                                                  child: CircularProgressIndicator(
                                                    strokeWidth: 2.5,
                                                    valueColor: AlwaysStoppedAnimation<Color>(
                                                      Colors.white.withOpacity(0.8),
                                                    ),
                                                  ),
                                                ),
                                              )
                                            : IconButton(
                                                icon: Icon(
                                                  Icons.close_rounded,
                                                  color: Colors.white.withOpacity(0.6),
                                                  size: 22,
                                                ),
                                                onPressed: () {
                                                  _musicManager?.musicSearchResults.clear();
                                                  setState(() {});
                                                },
                                              ),
                                        filled: false,
                                        border: InputBorder.none,
                                        contentPadding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 16,
                                        ),
                                      ),
                                      onSubmitted: _searchMusicOnline,
                                      onChanged: (value) {
                                        if (value.isNotEmpty && value.length > 2) {
                                          _searchMusicOnline(value);
                                        } else if (value.isEmpty) {
                                          _musicManager?.musicSearchResults.clear();
                                          setState(() {});
                                        }
                                      },
                                    ),
                                  ),
                                  if (_musicSearchResults.isNotEmpty)
                                    Container(
                                      margin: const EdgeInsets.only(top: 12),
                                      constraints: const BoxConstraints(maxHeight: 280),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(20),
                                        gradient: LinearGradient(
                                          begin: Alignment.topLeft,
                                          end: Alignment.bottomRight,
                                          colors: [
                                            Colors.white.withOpacity(0.15),
                                            Colors.white.withOpacity(0.05),
                                          ],
                                        ),
                                        border: Border.all(
                                          color: Colors.white.withOpacity(0.1),
                                          width: 1,
                                        ),
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(20),
                                        child: BackdropFilter(
                                          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                          child: ListView.builder(
                                            shrinkWrap: true,
                                            padding: const EdgeInsets.symmetric(vertical: 8),
                                            itemCount: _musicSearchResults.length,
                                            itemBuilder: (context, index) {
                                              final track = _musicSearchResults[index];
                                              final duration = (track['duration'] as int? ?? 0) ~/ 60;
                                              final seconds = (track['duration'] as int? ?? 0) % 60;
                                              return TweenAnimationBuilder<double>(
                                                tween: Tween(begin: 0.0, end: 1.0),
                                                duration: Duration(milliseconds: 300 + (index * 50)),
                                                curve: Curves.easeOut,
                                                builder: (context, value, child) {
                                                  return Opacity(
                                                    opacity: value,
                                                    child: Transform.translate(
                                                      offset: Offset(0, (1 - value) * 10),
                                                      child: child,
                                                    ),
                                                  );
                                                },
                                                child: Material(
                                                  color: Colors.transparent,
                                                  child: InkWell(
                                                    onTap: () => _playOnlineMusic(track),
                                                    borderRadius: BorderRadius.circular(16),
                                                    child: Container(
                                                      padding: const EdgeInsets.symmetric(
                                                        horizontal: 16,
                                                        vertical: 12,
                                                      ),
                                                      margin: const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 4,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        borderRadius: BorderRadius.circular(16),
                                                        gradient: LinearGradient(
                                                          begin: Alignment.centerLeft,
                                                          end: Alignment.centerRight,
                                                          colors: [
                                                            Colors.white.withOpacity(0.1),
                                                            Colors.white.withOpacity(0.05),
                                                          ],
                                                        ),
                                                      ),
                                                      child: Row(
                                                        children: [
                                                          ClipRRect(
                                                            borderRadius: BorderRadius.circular(12),
                                                            child: Container(
                                                              width: 56,
                                                              height: 56,
                                                              decoration: BoxDecoration(
                                                                boxShadow: [
                                                                  BoxShadow(
                                                                    color: Colors.black.withOpacity(0.3),
                                                                    blurRadius: 8,
                                                                    offset: const Offset(0, 4),
                                                                  ),
                                                                ],
                                                              ),
                                                              child: Image.network(
                                                                track['cover'] ?? '',
                                                                width: 56,
                                                                height: 56,
                                                                fit: BoxFit.cover,
                                                                errorBuilder: (context, error, stackTrace) {
                                                                  return Container(
                                                                    width: 56,
                                                                    height: 56,
                                                                    decoration: BoxDecoration(
                                                                      gradient: LinearGradient(
                                                                        begin: Alignment.topLeft,
                                                                        end: Alignment.bottomRight,
                                                                        colors: [
                                                                          Colors.purple.withOpacity(0.6),
                                                                          Colors.blue.withOpacity(0.6),
                                                                        ],
                                                                      ),
                                                                    ),
                                                                    child: const Icon(
                                                                      Icons.music_note_rounded,
                                                                      color: Colors.white,
                                                                      size: 28,
                                                                    ),
                                                                  );
                                                                },
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(width: 16),
                                                          Expanded(
                                                            child: Column(
                                                              crossAxisAlignment: CrossAxisAlignment.start,
                                                              mainAxisSize: MainAxisSize.min,
                                                              children: [
                                                                Text(
                                                                  track['title'] ?? 'Без названия',
                                                                  style: const TextStyle(
                                                                    color: Colors.white,
                                                                    fontSize: 15,
                                                                    fontWeight: FontWeight.w600,
                                                                  ),
                                                                  maxLines: 1,
                                                                  overflow: TextOverflow.ellipsis,
                                                                ),
                                                                const SizedBox(height: 4),
                                                                Text(
                                                                  '${track['artist'] ?? 'Неизвестный исполнитель'} • ${duration}:${seconds.toString().padLeft(2, '0')}',
                                                                  style: TextStyle(
                                                                    color: Colors.white.withOpacity(0.7),
                                                                    fontSize: 13,
                                                                    fontWeight: FontWeight.w400,
                                                                  ),
                                                                  maxLines: 1,
                                                                  overflow: TextOverflow.ellipsis,
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                          const SizedBox(width: 12),
                                                          Container(
                                                            width: 40,
                                                            height: 40,
                                                            decoration: BoxDecoration(
                                                              shape: BoxShape.circle,
                                                              gradient: LinearGradient(
                                                                begin: Alignment.topLeft,
                                                                end: Alignment.bottomRight,
                                                                colors: [
                                                                  Colors.purple.withOpacity(0.8),
                                                                  Colors.blue.withOpacity(0.8),
                                                                ],
                                                              ),
                                                              boxShadow: [
                                                                BoxShadow(
                                                                  color: Colors.purple.withOpacity(0.4),
                                                                  blurRadius: 12,
                                                                  spreadRadius: -2,
                                                                ),
                                                              ],
                                                            ),
                                                            child: const Icon(
                                                              Icons.play_arrow_rounded,
                                                              color: Colors.white,
                                                              size: 24,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            // Music player (compact) with Liquid Glass effect
            AnimatedSlide(
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeOutCubic,
              offset: (_isMusicPlaying && !_showMusicSearch) ? Offset.zero : const Offset(0, 1),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 300),
                opacity: (_isMusicPlaying && !_showMusicSearch) ? 1.0 : 0.0,
                child: (_isMusicPlaying && !_showMusicSearch)
                    ? Container(
                        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.purple.withOpacity(0.4),
                              blurRadius: 30,
                              spreadRadius: -5,
                              offset: const Offset(0, 10),
                            ),
                            BoxShadow(
                              color: Colors.blue.withOpacity(0.3),
                              blurRadius: 20,
                              spreadRadius: -5,
                              offset: const Offset(0, 5),
                            ),
                            BoxShadow(
                              color: Colors.black.withOpacity(0.5),
                              blurRadius: 20,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(24),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Colors.purple.withOpacity(0.4),
                                    Colors.blue.withOpacity(0.3),
                                    Colors.purple.withOpacity(0.2),
                                  ],
                                ),
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.3),
                                  width: 1.5,
                                ),
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                              child: Row(
                                children: [
                                  // Album cover with liquid glass effect
                                  TweenAnimationBuilder<double>(
                                    tween: Tween(begin: 0.0, end: 1.0),
                                    duration: const Duration(milliseconds: 600),
                                    curve: Curves.elasticOut,
                                    builder: (context, value, child) {
                                      return Transform.scale(
                                        scale: value,
                                        child: child,
                                      );
                                    },
                                    child: Container(
                                      width: 52,
                                      height: 52,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(14),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withOpacity(0.4),
                                            blurRadius: 12,
                                            offset: const Offset(0, 4),
                                          ),
                                          BoxShadow(
                                            color: Colors.purple.withOpacity(0.3),
                                            blurRadius: 8,
                                            spreadRadius: -2,
                                          ),
                                        ],
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(14),
                                        child: _currentMusicThumbnail != null
                                            ? Image.network(
                                                _currentMusicThumbnail!,
                                                width: 52,
                                                height: 52,
                                                fit: BoxFit.cover,
                                                errorBuilder: (context, error, stackTrace) {
                                                  return _buildDefaultMusicIcon(size: 52);
                                                },
                                              )
                                            : _buildDefaultMusicIcon(size: 52),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                _currentMusicTitle ?? 'Музыка',
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w700,
                                                  letterSpacing: -0.3,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (_isRemoteMusic)
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 4,
                                                ),
                                                decoration: BoxDecoration(
                                                  borderRadius: BorderRadius.circular(8),
                                                  gradient: LinearGradient(
                                                    colors: [
                                                      Colors.white.withOpacity(0.2),
                                                      Colors.white.withOpacity(0.1),
                                                    ],
                                                  ),
                                                ),
                                                child: const Text(
                                                  '🔊',
                                                  style: TextStyle(fontSize: 12),
                                                ),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        StreamBuilder<Duration>(
                                          stream: _musicManager?.audioPlayer?.positionStream,
                                          builder: (context, snapshot) {
                                            final position = snapshot.data ?? Duration.zero;
                                            final positionMs = position.inMilliseconds;
                                            
                                            // Используем реальную длительность аудио файла для прогресс-бара
                                            // (для превью это ~30 секунд), но показываем полную длительность из API в UI
                                            final realDurationMs = _realAudioDuration ?? (_musicManager?.audioPlayer?.duration?.inMilliseconds ?? 0);
                                            final fullDurationMs = _musicDuration ?? realDurationMs;
                                            
                                            // Для прогресс-бара используем реальную длительность файла
                                            final progressDuration = realDurationMs > 0 
                                                ? Duration(milliseconds: realDurationMs)
                                                : Duration.zero;
                                            
                                            // Для отображения используем полную длительность
                                            final displayDuration = fullDurationMs > 0
                                                ? Duration(milliseconds: fullDurationMs)
                                                : progressDuration;
                                            
                                            if (progressDuration == Duration.zero) {
                                              return const SizedBox.shrink();
                                            }
                                            
                                            // Вычисляем прогресс на основе реальной длительности файла
                                            final progress = progressDuration.inSeconds > 0
                                                ? (positionMs / realDurationMs).clamp(0.0, 1.0)
                                                : 0.0;
                                            
                                            // Если трек достиг реального конца, останавливаем автоматически
                                            if (realDurationMs > 0 && positionMs >= realDurationMs - 100 && _musicManager?.audioPlayer?.playing == true) {
                                              // Трек достиг реального конца превью, останавливаем
                                              Future.microtask(() async {
                                                await _musicManager?.audioPlayer?.pause();
                                                await _musicManager?.stopMusic(sendSignal: true);
                                              });
                                            }
                                            
                                            return Column(
                                              children: [
                                                Row(
                                                  children: [
                                                    Text(
                                                      '${position.inMinutes}:${(position.inSeconds % 60).toString().padLeft(2, '0')}',
                                                      style: TextStyle(
                                                        color: Colors.white.withOpacity(0.9),
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                      child: SliderTheme(
                                                        data: SliderTheme.of(context).copyWith(
                                                          trackHeight: 4,
                                                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                                                          activeTrackColor: Colors.white,
                                                          inactiveTrackColor: Colors.white.withOpacity(0.2),
                                                          thumbColor: Colors.white,
                                                          overlayColor: Colors.white.withOpacity(0.2),
                                                        ),
                                                        child: Slider(
                                                          value: progress.clamp(0.0, 1.0),
                                                          onChanged: (value) async {
                                                            if (_musicManager?.audioPlayer == null || progressDuration == Duration.zero) return;
                                                            // Используем реальную длительность файла для перемотки (нельзя перемотать дальше реального конца)
                                                            final realDurationMs = _realAudioDuration ?? progressDuration.inMilliseconds;
                                                            final seekPosition = (value * realDurationMs).round().clamp(0, realDurationMs);
                                                            await _handleMusicSeek(seekPosition);
                                                          },
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    Text(
                                                      '${displayDuration.inMinutes}:${(displayDuration.inSeconds % 60).toString().padLeft(2, '0')}',
                                                      style: TextStyle(
                                                        color: Colors.white.withOpacity(0.9),
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  // Control buttons with liquid glass effect
                                  StreamBuilder<bool>(
                                    stream: _musicManager?.audioPlayer?.playingStream,
                                    builder: (context, snapshot) {
                                      final isPlaying = snapshot.data ?? false;
                                      return Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          // Play/Pause button
                                          Material(
                                            color: Colors.transparent,
                                            child: InkWell(
                                              onTap: () async {
                                                await _musicManager?.togglePlayPause();
                                              },
                                              borderRadius: BorderRadius.circular(16),
                                              child: Container(
                                                width: 44,
                                                height: 44,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  gradient: LinearGradient(
                                                    begin: Alignment.topLeft,
                                                    end: Alignment.bottomRight,
                                                    colors: isPlaying
                                                        ? [
                                                            Colors.white.withOpacity(0.3),
                                                            Colors.white.withOpacity(0.2),
                                                          ]
                                                        : [
                                                            Colors.white.withOpacity(0.25),
                                                            Colors.white.withOpacity(0.15),
                                                          ],
                                                  ),
                                                  border: Border.all(
                                                    color: Colors.white.withOpacity(0.3),
                                                    width: 1.5,
                                                  ),
                                                  boxShadow: [
                                                    BoxShadow(
                                                      color: Colors.white.withOpacity(0.2),
                                                      blurRadius: 12,
                                                      spreadRadius: -2,
                                                    ),
                                                  ],
                                                ),
                                                child: Icon(
                                                  isPlaying
                                                      ? Icons.pause_rounded
                                                      : Icons.play_arrow_rounded,
                                                  color: Colors.white,
                                                  size: 24,
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          // Stop button
                                          Material(
                                            color: Colors.transparent,
                                            child: InkWell(
                                              onTap: () => _musicManager?.stopMusic(sendSignal: true),
                                              borderRadius: BorderRadius.circular(16),
                                              child: Container(
                                                width: 44,
                                                height: 44,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  gradient: LinearGradient(
                                                    begin: Alignment.topLeft,
                                                    end: Alignment.bottomRight,
                                                    colors: [
                                                      Colors.white.withOpacity(0.2),
                                                      Colors.white.withOpacity(0.1),
                                                    ],
                                                  ),
                                                  border: Border.all(
                                                    color: Colors.white.withOpacity(0.2),
                                                    width: 1.5,
                                                  ),
                                                ),
                                                child: const Icon(
                                                  Icons.stop_rounded,
                                                  color: Colors.white,
                                                  size: 24,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            // Remote video
            Expanded(
              child: Stack(
                children: [
                  // Фон с фото профиля - показывается всегда
                  Positioned.fill(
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
                              child: Center(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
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
                                        gradient: (widget.contactAvatarUrl == null || widget.contactAvatarUrl!.isEmpty)
                                            ? const LinearGradient(
                                                colors: [Color(0xFF4F46E5), Color(0xFF06B6D4)],
                                              )
                                            : null,
                                        image: (widget.contactAvatarUrl != null && widget.contactAvatarUrl!.isNotEmpty)
                                            ? DecorationImage(
                                                image: _getAvatarImage(widget.contactAvatarUrl),
                                                fit: BoxFit.cover,
                                                onError: (exception, stackTrace) {
                                                  // Ignore error, will show initial
                                                },
                                              )
                                            : null,
                                      ),
                                      child: (widget.contactAvatarUrl == null || widget.contactAvatarUrl!.isEmpty)
                                          ? Center(
                                              child: Text(
                                                widget.contactUsername.isNotEmpty 
                                                    ? widget.contactUsername[0].toUpperCase()
                                                    : '?',
                                                style: const TextStyle(
                                                  fontSize: 72,
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            )
                                          : null,
                                    ),
                                    const SizedBox(height: 24),
                                    Text(
                                      widget.contactUsername,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 28,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      _isCallActive ? 'Соединение...' : 'Звонок',
                                      style: TextStyle(
                                        color: Colors.white.withOpacity(0.7),
                                        fontSize: 16,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                  ),
                  // Видео поверх фона - показывается только если есть активное видео
                  Builder(
                    builder: (context) {
                      // Проверяем, есть ли активное видео - проверяем не только наличие трека, но и его состояние
                      final remoteStream = _remoteRenderer.srcObject;
                      bool hasActiveVideo = false;
                      if (remoteStream != null && _isConnected) {
                        final videoTracks = remoteStream.getVideoTracks();
                        hasActiveVideo = videoTracks.isNotEmpty && 
                                        videoTracks.any((track) => track.enabled && track.muted != true);
                      }
                      
                      // Показываем видео только если есть активное видео и не идет демонстрация экрана
                      final showVideo = _isConnected && hasActiveVideo && !_isRemoteScreenSharing;
                      
                      if (showVideo) {
                        return Positioned.fill(
                          child: RTCVideoView(
                            _remoteRenderer,
                            mirror: false,
                            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                          ),
                        );
                      } else {
                        return const SizedBox.shrink();
                      }
                    },
                  ),
                  // Local video (small overlay) - show only when camera is on and remote screen sharing is not active, draggable with snapping
                  // When remote screen sharing is active, hide local video to prioritize the screen
                  if (_localStream != null && !_isCameraOff && !_isRemoteScreenSharing)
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
                  Builder(
                    builder: (context) {
                      final screenWidth = MediaQuery.of(context).size.width;
                      final buttonSize = 56.0;
                      final spacing = 16.0; // Расстояние между кнопками
                      final totalButtonsWhenClosed = 4.0;
                      final totalButtonsWhenOpen = 6.0; // 4 основные + 2 новые
                      
                      // Вычисляем позиции для закрытого состояния (spaceEvenly)
                      final gapClosed = (screenWidth - totalButtonsWhenClosed * buttonSize) / (totalButtonsWhenClosed + 1);
                      
                      // Вычисляем позиции для открытого состояния (spaceEvenly)
                      final gapOpen = (screenWidth - totalButtonsWhenOpen * buttonSize) / (totalButtonsWhenOpen + 1);
                      
                      // Анимация прогресса
                      final progress = _showAppsPanel ? 1.0 : 0.0;
                      
                      // Функция для создания кнопки
                      Widget buildAppButton({
                        required IconData icon,
                        required VoidCallback onTap,
                        required int index, // Индекс кнопки (0-3 для основных, 4-5 для новых)
                        Color? backgroundColor,
                      }) {
                        final isNewButton = index >= 4;
                        final baseIndex = isNewButton ? index - 4 : index;
                        
                        // Позиция в закрытом состоянии
                        final leftClosed = gapClosed * (baseIndex + 1) + buttonSize * baseIndex;
                        // Позиция в открытом состоянии
                        final leftOpen = gapOpen * (index + 1) + buttonSize * index;
                        
                        // Для новых кнопок: начинаем справа за экраном
                        final startLeft = isNewButton ? screenWidth : leftClosed;
                        final endLeft = isNewButton ? leftOpen : leftOpen;
                        
                        return TweenAnimationBuilder<double>(
                          key: ValueKey('button_$index'),
                          tween: Tween(begin: 0.0, end: progress),
                          duration: const Duration(milliseconds: 500),
                          curve: Curves.easeOutCubic,
                          builder: (context, animProgress, child) {
                            final currentLeft = startLeft + (endLeft - startLeft) * animProgress;
                            final opacity = isNewButton ? animProgress : 1.0;
                            final scale = isNewButton ? 0.0 + animProgress * 1.0 : 1.0;
                            
                            if (isNewButton && animProgress < 0.01) {
                              return const SizedBox.shrink();
                            }
                            
                            return Positioned(
                              bottom: 0,
                              left: currentLeft,
                              child: IgnorePointer(
                                ignoring: isNewButton && animProgress < 0.5,
                                child: Opacity(
                                  opacity: opacity,
                                  child: Transform.scale(
                                    scale: scale,
                                    child: isNewButton
                                        ? ClipRRect(
                                            borderRadius: BorderRadius.circular(28),
                                            child: BackdropFilter(
                                              filter: ImageFilter.blur(sigmaX: 25, sigmaY: 25),
                                              child: Material(
                                                color: Colors.transparent,
                                                child: InkWell(
                                                  onTap: onTap,
                                                  borderRadius: BorderRadius.circular(28),
                                                  child: Container(
                                                    width: buttonSize,
                                                    height: buttonSize,
                                                    decoration: BoxDecoration(
                                                      borderRadius: BorderRadius.circular(28),
                                                      border: Border.all(
                                                        color: Colors.white.withOpacity(0.3),
                                                        width: 1.5,
                                                      ),
                                                      gradient: LinearGradient(
                                                        begin: Alignment.topLeft,
                                                        end: Alignment.bottomRight,
                                                        colors: [
                                                          Colors.white.withOpacity(0.3),
                                                          Colors.white.withOpacity(0.15),
                                                        ],
                                                      ),
                                                      boxShadow: [
                                                        BoxShadow(
                                                          color: Colors.black.withOpacity(0.3),
                                                          blurRadius: 40,
                                                          spreadRadius: -8,
                                                          offset: const Offset(0, 15),
                                                        ),
                                                      ],
                                                    ),
                                                    child: Icon(
                                                      icon,
                                                      color: Colors.white,
                                                      size: 28,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          )
                                        : FloatingActionButton(
                                            heroTag: 'button_$index',
                                            onPressed: onTap,
                                            backgroundColor: backgroundColor ?? Colors.grey[800],
                                            child: Icon(icon),
                                          ),
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      }
                      
                      return SizedBox(
                        width: screenWidth,
                        height: buttonSize,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // Microphone toggle
                            buildAppButton(
                              icon: _isMicMuted ? Icons.mic_off : Icons.mic,
                              onTap: _toggleMicrophone,
                              index: 0,
                              backgroundColor: _isMicMuted ? Colors.red : Colors.grey[800],
                            ),
                            // Camera toggle
                            buildAppButton(
                              icon: _isCameraOff ? Icons.videocam_off : Icons.videocam,
                              onTap: _toggleCamera,
                              index: 1,
                              backgroundColor: _isCameraOff ? Colors.red : Colors.grey[800],
                            ),
                            // End call
                            buildAppButton(
                              icon: Icons.call_end,
                              onTap: _endCall,
                              index: 2,
                              backgroundColor: Colors.red,
                            ),
                            // Apps button
                            buildAppButton(
                              icon: _showAppsPanel ? Icons.apps : Icons.grid_view_rounded,
                              onTap: _toggleAppsPanel,
                              index: 3,
                              backgroundColor: _showAppsPanel ? Colors.indigo : Colors.grey[800],
                            ),
                            // Кнопка Музыка (новая)
                            buildAppButton(
                              icon: (_musicManager?.isMusicPlaying ?? false)
                                  ? Icons.music_note_rounded
                                  : Icons.music_off_rounded,
                              onTap: _toggleMusic,
                              index: 4,
                            ),
                            // Кнопка Демонстрация экрана (новая)
                            buildAppButton(
                              icon: (_displayManager?.isScreenSharing ?? false)
                                  ? Icons.stop_screen_share
                                  : Icons.screen_share,
                              onTap: _toggleScreenShare,
                              index: 5,
                            ),
                          ],
                        ),
                      );
                    },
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


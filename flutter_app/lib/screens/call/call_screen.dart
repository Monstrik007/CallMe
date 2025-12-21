import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import 'package:just_audio/just_audio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:io';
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
  bool _isMusicPlaying = false;
  bool _showMusicSearch = false;
  AudioPlayer? _audioPlayer;
  MediaStreamTrack? _musicAudioTrack;
  String? _musicFileName;
  String? _currentMusicTitle;
  String? _currentMusicThumbnail;
  String? _currentMusicUrl;
  bool _isRemoteMusic = false; // Флаг, что музыка запущена другим участником
  DateTime? _musicStartTime; // Время когда музыка была запущена у владельца
  int? _musicDuration; // Полная длительность трека в миллисекундах (из API)
  int? _realAudioDuration; // Реальная длительность аудио файла в миллисекундах (для превью это ~30 секунд)
  Timer? _musicSyncTimer; // Таймер для периодической синхронизации
  List<Map<String, dynamic>> _musicSearchResults = [];
  bool _isSearchingMusic = false;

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
          case 'music_start':
            _handleMusicStart(message);
            break;
          case 'music_stop':
            _handleMusicStop();
            break;
          case 'music_pause':
            _handleMusicPause(message);
            break;
          case 'music_sync':
            _handleMusicSync(message);
            break;
          case 'music_seek':
            _handleMusicSeekMessage(message);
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
    setState(() {
      _showMusicSearch = !_showMusicSearch;
      if (!_showMusicSearch) {
        _musicSearchResults.clear();
      }
    });
  }
  
  // Поиск музыки через mp3go или другой сервис
  Future<void> _searchMusicOnline(String query) async {
    if (query.isEmpty) {
      setState(() {
        _musicSearchResults.clear();
      });
      return;
    }
    
    setState(() {
      _isSearchingMusic = true;
    });
    
    try {
      // Используем бесплатный API для поиска музыки
      // Пример: mp3go или другой сервис
      // ВАЖНО: Это пример, нужно использовать реальный API
      final response = await http.get(
        Uri.parse('https://api.deezer.com/search?q=$query&limit=10'),
        headers: {'Content-Type': 'application/json'},
      );
      
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final results = <Map<String, dynamic>>[];
        
        if (data['data'] != null) {
          for (var track in data['data']) {
            results.add({
              'id': track['id'].toString(),
              'title': track['title'] ?? 'Без названия',
              'artist': track['artist']['name'] ?? 'Неизвестный исполнитель',
              'duration': track['duration'] ?? 0,
              'preview': track['preview'], // 30-секундный превью
              'cover': track['album']['cover_medium'] ?? track['album']['cover'],
            });
          }
        }
        
        setState(() {
          _musicSearchResults = results;
          _isSearchingMusic = false;
        });
      } else {
        throw Exception('Ошибка поиска: ${response.statusCode}');
      }
    } catch (e) {
      print('Error searching music: $e');
      setState(() {
        _isSearchingMusic = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка поиска музыки: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }
  
  // Воспроизведение музыки из онлайн источника
  Future<void> _playOnlineMusic(Map<String, dynamic> track) async {
    try {
      final musicUrl = track['preview'] as String?;
      final title = track['title'] as String? ?? 'Музыка';
      final artist = track['artist'] as String? ?? '';
      final thumbnail = track['cover'] as String?;
      final duration = track['duration'] as int? ?? 0; // В секундах
      
      if (musicUrl == null || musicUrl.isEmpty) {
        throw Exception('URL музыки недоступен');
      }
      
      // Останавливаем предыдущую музыку если есть
      if (_isMusicPlaying) {
        await _stopMusic(sendSignal: true);
      }
      
      // Создаем аудио плеер
      _audioPlayer = AudioPlayer();
      
      // ВАЖНО: Deezer API предоставляет только 30-секундные превью файлов
      // Но в метаданных API указывается полная длительность трека
      // Используем длительность из API (duration в секундах), а НЕ реальную длительность файла превью
      // Это позволит показывать полную длительность трека в UI, хотя файл остановится на 30 секундах
      if (duration > 0) {
        _musicDuration = duration * 1000; // Используем полную длительность из API (в миллисекундах)
      } else {
        // Fallback: если длительность не указана, используем реальную длительность файла
        _musicDuration = 30000; // 30 секунд по умолчанию для превью
      }
      
      // Сохраняем время старта ПЕРЕД началом воспроизведения
      _musicStartTime = DateTime.now();
      
      // ОТПРАВЛЯЕМ СООБЩЕНИЕ СРАЗУ, ДО загрузки и воспроизведения
      // Это важно, чтобы второй участник получил информацию о музыке как можно раньше
      if (_wsService != null && _callId != null) {
        _wsService!.sendMessage({
          'type': 'music_start',
          'target_user_id': widget.contactId,
          'call_id': _callId,
          'music_url': musicUrl,
          'music_title': '$artist - $title',
          'music_thumbnail': thumbnail,
          'start_time': _musicStartTime!.millisecondsSinceEpoch,
          'duration': _musicDuration,
        });
        print('Music start message sent to ${widget.contactId} at ${_musicStartTime!.millisecondsSinceEpoch}, duration: $_musicDuration ms');
      }
      
      // Загружаем музыку
      await _audioPlayer!.setUrl(musicUrl);
      await _audioPlayer!.setLoopMode(LoopMode.off);
      
      // Получаем реальную длительность аудио файла (для превью это будет ~30 секунд)
      // Ждем немного, чтобы аудио загрузилось и длительность была доступна
      await Future.delayed(const Duration(milliseconds: 500));
      final realAudioDuration = _audioPlayer!.duration;
      _realAudioDuration = realAudioDuration?.inMilliseconds ?? 30000; // По умолчанию 30 секунд для превью
      print('Real audio file duration: $_realAudioDuration ms, Full track duration: $_musicDuration ms');
      
      setState(() {
        _showMusicSearch = false;
        _isRemoteMusic = false; // Мы сами запустили музыку
        _currentMusicTitle = '$artist - $title';
        _currentMusicThumbnail = thumbnail;
        _currentMusicUrl = musicUrl;
        _isMusicPlaying = true;
      });
      
      // Начинаем воспроизведение
      await _audioPlayer!.play();
      
      // Запускаем таймер синхронизации (каждые 500мс)
      _startMusicSyncTimer();
      
      print('Online music started at ${_musicStartTime!.millisecondsSinceEpoch}, duration: $_musicDuration ms');
      
      print('Online music started at ${_musicStartTime!.millisecondsSinceEpoch}, duration: $_musicDuration ms');
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Воспроизведение: $artist - $title'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      print('Error playing online music: $e');
      setState(() {
        _isMusicPlaying = false;
        _currentMusicTitle = null;
        _currentMusicThumbnail = null;
        _currentMusicUrl = null;
      });
      _stopMusicSyncTimer();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка воспроизведения: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }
  
  // Запуск таймера синхронизации позиции музыки
  StreamSubscription<Duration>? _positionSubscription;
  
  void _startMusicSyncTimer() {
    _stopMusicSyncTimer(); // Останавливаем предыдущий таймер если есть
    
    _musicSyncTimer = Timer.periodic(const Duration(milliseconds: 500), (timer) async {
      if (!_isMusicPlaying || _isRemoteMusic || _audioPlayer == null || _musicStartTime == null) {
        return;
      }
      
      // Отправляем текущую позицию
      try {
        final position = await _audioPlayer!.position;
        final positionMs = position.inMilliseconds;
        
        // Проверяем, не достиг ли трек реального конца (для превью это ~30 секунд)
        if (_realAudioDuration != null && positionMs >= _realAudioDuration! - 500) {
          // Трек достиг реального конца, останавливаем воспроизведение
          print('Track reached real end at ${positionMs}ms (real duration: $_realAudioDuration ms)');
          await _audioPlayer!.pause();
          if (mounted) {
            setState(() {
              _isMusicPlaying = false;
            });
          }
          // Отправляем сигнал об остановке
          if (_wsService != null && _callId != null) {
            _wsService!.sendMessage({
              'type': 'music_stop',
              'target_user_id': widget.contactId,
              'call_id': _callId,
            });
          }
          _stopMusicSyncTimer();
          return;
        }
        
        if (_wsService != null && _callId != null && _audioPlayer != null) {
          final isPlaying = _audioPlayer!.playing;
          _wsService!.sendMessage({
            'type': 'music_sync',
            'target_user_id': widget.contactId,
            'call_id': _callId,
            'position': positionMs,
            'duration': _musicDuration ?? 0,
            'timestamp': DateTime.now().millisecondsSinceEpoch,
            'is_playing': isPlaying,
          });
        }
      } catch (e) {
        print('Error getting position: $e');
      }
    });
  }
  
  // Остановка таймера синхронизации
  void _stopMusicSyncTimer() {
    _musicSyncTimer?.cancel();
    _musicSyncTimer = null;
  }
  
  // УДАЛЕНО: Локальные файлы не могут передаваться по сети
  @Deprecated('Локальные файлы не синхронизируются между участниками')
  Future<void> _selectAndPlayMusicFile() async {
    try {
      FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac', 'mp4'],
        withData: false,
        allowMultiple: false,
      );

      if (result != null && result.files.single.path != null) {
        final filePath = result.files.single.path!;
        final fileName = result.files.single.name;
        
        // Останавливаем предыдущую музыку если есть
        if (_isMusicPlaying) {
          await _stopMusic();
        }
        
        setState(() {
          _showMusicSearch = false;
          _currentMusicTitle = fileName;
          _currentMusicThumbnail = null;
          _musicFileName = fileName;
          _isMusicPlaying = true;
        });

        // Создаем аудио плеер
        _audioPlayer = AudioPlayer();
        
        // Воспроизводим файл
        await _playLocalMusicFile(filePath, fileName);
        
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Воспроизведение: $fileName'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e) {
      print('Error selecting music file: $e');
      setState(() {
        _isMusicPlaying = false;
        _currentMusicTitle = null;
        _musicFileName = null;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка выбора файла: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }
  
  Future<void> _playLocalMusicFile(String filePath, String fileName) async {
    try {
      print('Playing local file: $filePath');
      
      // Используем File для локальных файлов
      final file = File(filePath);
      if (!await file.exists()) {
        throw Exception('Файл не найден: $filePath');
      }
      
      // Воспроизводим локальный файл
      await _audioPlayer!.setFilePath(filePath);
      await _audioPlayer!.setLoopMode(LoopMode.off);
      await _audioPlayer!.play();
      
      print('Local music file started playing successfully');
      
    } catch (e, stackTrace) {
      print('Error playing local music file: $e');
      print('Stack trace: $stackTrace');
      rethrow;
    }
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
  
  Future<void> _stopMusic({bool sendSignal = true}) async {
    try {
      // Останавливаем таймер синхронизации
      _stopMusicSyncTimer();
      
      await _audioPlayer?.stop();
      await _audioPlayer?.dispose();
      _audioPlayer = null;
      
      if (_musicAudioTrack != null && _localStream != null) {
        _localStream!.removeTrack(_musicAudioTrack!);
        _musicAudioTrack!.stop();
        _musicAudioTrack = null;
      }
      
      setState(() {
        _isMusicPlaying = false;
        _currentMusicTitle = null;
        _currentMusicThumbnail = null;
        _musicFileName = null;
        _currentMusicUrl = null;
        _isRemoteMusic = false;
        _musicStartTime = null;
        _musicDuration = null;
        _realAudioDuration = null;
      });
      
      // Отправляем сигнал другому участнику, если мы сами остановили музыку
      if (sendSignal && !_isRemoteMusic && _wsService != null && _callId != null) {
        _wsService!.sendMessage({
          'type': 'music_stop',
          'target_user_id': widget.contactId,
          'call_id': _callId,
        });
      }
    } catch (e) {
      print('Error stopping music: $e');
    }
  }
  
  // Обработка получения сигнала о начале музыки от другого участника
  Future<void> _handleMusicStart(Map<String, dynamic> message) async {
    try {
      final musicUrl = message['music_url'] as String?;
      final musicTitle = message['music_title'] as String? ?? 'Музыка';
      final musicThumbnail = message['music_thumbnail'] as String?;
      final startTime = message['start_time'] as int?; // Timestamp в миллисекундах когда музыка началась у владельца
      final duration = message['duration'] as int?; // Длительность трека в миллисекундах
      
      if (musicUrl == null) {
        print('Music start message missing URL');
        return;
      }
      
      print('Received music_start: $musicTitle, start_time: $startTime, duration: $duration');
      
      // Останавливаем текущую музыку если есть
      if (_isMusicPlaying) {
        await _stopMusic(sendSignal: false);
      }
      
      // Сохраняем время старта и длительность СРАЗУ
      if (startTime != null) {
        _musicStartTime = DateTime.fromMillisecondsSinceEpoch(startTime);
      }
      if (duration != null) {
        _musicDuration = duration;
      }
      
      // ОБНОВЛЯЕМ UI СРАЗУ, ДО загрузки аудио, чтобы плеер появился у второго участника немедленно
      if (mounted) {
        setState(() {
          _isRemoteMusic = true;
          _currentMusicTitle = musicTitle;
          _currentMusicThumbnail = musicThumbnail;
          _currentMusicUrl = musicUrl;
          _isMusicPlaying = true;
        });
      }
      
      // Создаем новый плеер
      _audioPlayer = AudioPlayer();
      
      // Загружаем музыку
      await _audioPlayer!.setUrl(musicUrl);
      await _audioPlayer!.setLoopMode(LoopMode.off);
      
      // Получаем реальную длительность аудио файла (для превью это будет ~30 секунд)
      // Ждем немного, чтобы аудио загрузилось и длительность была доступна
      await Future.delayed(const Duration(milliseconds: 500));
      final realAudioDuration = _audioPlayer!.duration;
      _realAudioDuration = realAudioDuration?.inMilliseconds ?? 30000; // По умолчанию 30 секунд для превью
      print('Remote: Real audio file duration: $_realAudioDuration ms, Full track duration: $_musicDuration ms');
      
      // Синхронизация: вычисляем на сколько отстаем от владельца
      if (startTime != null && _musicStartTime != null) {
        final now = DateTime.now();
        final elapsedSinceStart = now.difference(_musicStartTime!).inMilliseconds;
        
        // Учитываем задержку сети (примерно 50-200мс)
        final networkDelay = 100; // Примерная задержка
        final targetPosition = elapsedSinceStart - networkDelay;
        
        if (targetPosition > 0 && targetPosition < (_musicDuration ?? 300000)) {
          // Пропускаем к нужной позиции
          print('Syncing to position: $targetPosition ms (elapsed: $elapsedSinceStart ms, delay: $networkDelay ms)');
          await _audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
      }
      
      // Начинаем воспроизведение
      await _audioPlayer!.play();
      
      print('Remote music started successfully, synced to owner');
      
      print('Remote music started successfully, synced');
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${message['from_user_id'] == widget.contactId ? widget.contactUsername : 'Собеседник'} включил(а): $musicTitle'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      print('Error handling music start: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка воспроизведения музыки: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }
  
  // Обработка остановки музыки от другого участника
  void _handleMusicStop() {
    _stopMusic(sendSignal: false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Музыка остановлена'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }
  
  // Обработка паузы/возобновления музыки
  Future<void> _handleMusicPause(Map<String, dynamic> message) async {
    try {
      final isPaused = message['is_paused'] as bool? ?? false;
      final position = message['position'] as int?; // Позиция в миллисекундах
      final timestamp = message['timestamp'] as int?; // Время когда была отправлена пауза
      
      if (_audioPlayer == null) return; // Убрали проверку _isRemoteMusic, чтобы любой участник мог управлять
      
      // Используем реальную длительность для ограничения позиции
      final realDurationMs = _realAudioDuration ?? _musicDuration ?? 300000;
      
      if (isPaused) {
        // Синхронизируем позицию перед паузой
        if (position != null && timestamp != null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final delay = now - timestamp;
          final targetPosition = (position + delay).clamp(0, realDurationMs);
          await _audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
        await _audioPlayer!.pause();
        print('Music paused at position: $position');
      } else {
        // Возобновление: синхронизируем позицию
        if (position != null && timestamp != null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final delay = now - timestamp;
          final targetPosition = (position + delay).clamp(0, realDurationMs);
          await _audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
        // Проверяем, не достигли ли мы реального конца
        final currentPosition = await _audioPlayer!.position;
        if (currentPosition.inMilliseconds < realDurationMs - 100) {
          await _audioPlayer!.play();
          print('Music resumed at position: $position');
        } else {
          // Трек уже достиг конца, не возобновляем
          print('Cannot resume: track reached end at ${currentPosition.inMilliseconds}ms');
        }
      }
    } catch (e) {
      print('Error handling music pause: $e');
    }
  }
  
  // Обработка синхронизации позиции
  Future<void> _handleMusicSync(Map<String, dynamic> message) async {
    try {
      if (!_isRemoteMusic || _audioPlayer == null || _musicStartTime == null) return;
      
      final ownerPosition = message['position'] as int?; // Позиция владельца
      final ownerTimestamp = message['timestamp'] as int?; // Когда была захвачена позиция
      final isOwnerPlaying = message['is_playing'] as bool? ?? true;
      
      if (ownerPosition == null || ownerTimestamp == null) return;
      
      // Получаем нашу текущую позицию
      final ourPosition = await _audioPlayer!.position;
      final ourPositionMs = ourPosition.inMilliseconds;
      final ourIsPlaying = _audioPlayer!.playing;
      
      // Проверяем, не достиг ли трек реального конца (для превью это ~30 секунд)
      final realDurationMs = _realAudioDuration ?? 30000;
      if (ourPositionMs >= realDurationMs - 100) {
        // Трек достиг реального конца, останавливаем
        await _audioPlayer!.pause();
        if (mounted) {
          setState(() {
            _isMusicPlaying = false;
          });
        }
        return;
      }
      
      // Вычисляем реальную позицию владельца с учетом задержки сети
      final now = DateTime.now().millisecondsSinceEpoch;
      final networkDelay = (now - ownerTimestamp) ~/ 2; // Примерная задержка туда-обратно
      final realOwnerPosition = (ownerPosition + networkDelay).clamp(0, realDurationMs);
      
      // Если разница больше 200мс, синхронизируем (но не дальше реального конца)
      final diff = (ourPositionMs - realOwnerPosition).abs();
      if (diff > 200 && realOwnerPosition < realDurationMs) {
        print('Sync needed: our=$ourPositionMs ms, owner=$realOwnerPosition ms, diff=$diff ms');
        await _audioPlayer!.seek(Duration(milliseconds: realOwnerPosition));
        
        // Синхронизируем состояние воспроизведения (только если еще не достигли конца)
        if (realOwnerPosition < realDurationMs - 500) {
          if (isOwnerPlaying && !ourIsPlaying) {
            await _audioPlayer!.play();
          } else if (!isOwnerPlaying && ourIsPlaying) {
            await _audioPlayer!.pause();
          }
        }
      }
    } catch (e) {
      print('Error handling music sync: $e');
    }
  }
  
  // Обработка изменения позиции (перемотки) - вызывается когда пользователь перематывает
  Future<void> _handleMusicSeek(int positionMs) async {
    try {
      if (_audioPlayer == null) return;
      
      // Ограничиваем позицию реальной длительностью файла
      final realDurationMs = _realAudioDuration ?? _musicDuration ?? 300000;
      final clampedPosition = positionMs.clamp(0, realDurationMs);
      
      await _audioPlayer!.seek(Duration(milliseconds: clampedPosition));
      
      // Отправляем команду другому участнику
      if (_wsService != null && _callId != null) {
        _wsService!.sendMessage({
          'type': 'music_seek',
          'target_user_id': widget.contactId,
          'call_id': _callId,
          'position': clampedPosition,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        });
      }
    } catch (e) {
      print('Error seeking music: $e');
    }
  }
  
  // Обработка получения команды перемотки от другого участника
  Future<void> _handleMusicSeekMessage(Map<String, dynamic> message) async {
    try {
      final position = message['position'] as int?;
      if (position == null || _audioPlayer == null) return;
      
      // Ограничиваем позицию реальной длительностью файла
      final realDurationMs = _realAudioDuration ?? _musicDuration ?? 300000;
      await _audioPlayer!.seek(Duration(milliseconds: position.clamp(0, realDurationMs)));
    } catch (e) {
      print('Error handling music seek message: $e');
    }
  }

  @override
  void dispose() {
    _callTimer?.cancel();
    _musicSyncTimer?.cancel(); // Останавливаем таймер синхронизации
    _positionSubscription?.cancel(); // Останавливаем подписку на позицию
    _messageSubscription?.cancel();
    _audioPlayer?.stop();
    _audioPlayer?.dispose();
    _musicAudioTrack?.stop();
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
                                                  setState(() {
                                                    _musicSearchResults.clear();
                                                  });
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
                                          setState(() {
                                            _musicSearchResults.clear();
                                          });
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
                                          stream: _audioPlayer?.positionStream,
                                          builder: (context, snapshot) {
                                            final position = snapshot.data ?? Duration.zero;
                                            final positionMs = position.inMilliseconds;
                                            
                                            // Используем реальную длительность аудио файла для прогресс-бара
                                            // (для превью это ~30 секунд), но показываем полную длительность из API в UI
                                            final realDurationMs = _realAudioDuration ?? (_audioPlayer?.duration?.inMilliseconds ?? 0);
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
                                            if (realDurationMs > 0 && positionMs >= realDurationMs - 100 && _audioPlayer?.playing == true) {
                                              // Трек достиг реального конца превью, останавливаем
                                              Future.microtask(() async {
                                                await _audioPlayer?.pause();
                                                if (mounted) {
                                                  setState(() {
                                                    _isMusicPlaying = false;
                                                  });
                                                }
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
                                                            if (_audioPlayer == null || progressDuration == Duration.zero) return;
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
                                    stream: _audioPlayer?.playingStream,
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
                                                if (_audioPlayer == null) return;
                                                
                                                final timestamp = DateTime.now().millisecondsSinceEpoch;
                                                
                                                if (isPlaying) {
                                                  final position = await _audioPlayer!.position;
                                                  await _audioPlayer!.pause();
                                                  // Отправляем сигнал о паузе (и владелец, и слушатель могут управлять)
                                                  if (_wsService != null && _callId != null) {
                                                    _wsService!.sendMessage({
                                                      'type': 'music_pause',
                                                      'target_user_id': widget.contactId,
                                                      'call_id': _callId,
                                                      'is_paused': true,
                                                      'position': position.inMilliseconds,
                                                      'timestamp': timestamp,
                                                    });
                                                  }
                                                } else {
                                                  final position = await _audioPlayer!.position;
                                                  await _audioPlayer!.play();
                                                  // Отправляем сигнал о возобновлении (и владелец, и слушатель могут управлять)
                                                  if (_wsService != null && _callId != null) {
                                                    _wsService!.sendMessage({
                                                      'type': 'music_pause',
                                                      'target_user_id': widget.contactId,
                                                      'call_id': _callId,
                                                      'is_paused': false,
                                                      'position': position.inMilliseconds,
                                                      'timestamp': timestamp,
                                                    });
                                                  }
                                                }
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
                                              onTap: () => _stopMusic(sendSignal: true),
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
                      // Music toggle with Liquid Glass effect
                      TweenAnimationBuilder<double>(
                        tween: Tween(
                          begin: 0.0,
                          end: (_isMusicPlaying || _showMusicSearch) ? 1.0 : 0.0,
                        ),
                        duration: const Duration(milliseconds: 400),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, child) {
                          return Transform.scale(
                            scale: 0.9 + (value * 0.1),
                            child: Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: (_isMusicPlaying || _showMusicSearch)
                                      ? [
                                          Colors.purple.withOpacity(0.8),
                                          Colors.blue.withOpacity(0.8),
                                          Colors.purple.withOpacity(0.6),
                                        ]
                                      : [
                                          Colors.white.withOpacity(0.2),
                                          Colors.white.withOpacity(0.1),
                                        ],
                                ),
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.3 + (value * 0.2)),
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: (_isMusicPlaying || _showMusicSearch)
                                        ? Colors.purple.withOpacity(0.5 + (value * 0.3))
                                        : Colors.black.withOpacity(0.3),
                                    blurRadius: 20 + (value * 15),
                                    spreadRadius: -5,
                                    offset: const Offset(0, 8),
                                  ),
                                  BoxShadow(
                                    color: (_isMusicPlaying || _showMusicSearch)
                                        ? Colors.blue.withOpacity(0.4)
                                        : Colors.transparent,
                                    blurRadius: 15,
                                    spreadRadius: -3,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(32),
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: _toggleMusic,
                                      borderRadius: BorderRadius.circular(32),
                                      child: Container(
                                        alignment: Alignment.center,
                                        child: Icon(
                                          _isMusicPlaying
                                              ? Icons.music_note_rounded
                                              : Icons.music_off_rounded,
                                          color: Colors.white,
                                          size: 28,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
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


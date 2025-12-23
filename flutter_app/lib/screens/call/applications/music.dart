import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../../../services/websocket_service.dart';

class MusicManager {
  // Состояние музыки
  bool isMusicPlaying = false;
  bool showMusicSearch = false;
  AudioPlayer? audioPlayer;
  String? musicFileName;
  String? currentMusicTitle;
  String? currentMusicThumbnail;
  String? currentMusicUrl;
  bool isRemoteMusic = false;
  DateTime? musicStartTime;
  int? musicDuration; // Полная длительность трека в миллисекундах
  int? realAudioDuration; // Реальная длительность аудио файла
  Timer? musicSyncTimer;
  List<Map<String, dynamic>> musicSearchResults = [];
  bool isSearchingMusic = false;

  // Зависимости
  final WebSocketService? wsService;
  final String? callId;
  final int contactId;
  final BuildContext? context;
  final VoidCallback? onStateChanged;

  MusicManager({
    required this.wsService,
    required this.callId,
    required this.contactId,
    this.context,
    this.onStateChanged,
  });

  void toggleMusic() {
    showMusicSearch = !showMusicSearch;
    if (!showMusicSearch) {
      musicSearchResults.clear();
    }
    onStateChanged?.call();
  }

  // Поиск музыки через API
  Future<void> searchMusicOnline(String query) async {
    if (query.isEmpty) {
      musicSearchResults.clear();
      onStateChanged?.call();
      return;
    }

    isSearchingMusic = true;
    onStateChanged?.call();

    try {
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
              'preview': track['preview'],
              'cover': track['album']['cover_medium'] ?? track['album']['cover'],
            });
          }
        }

        musicSearchResults = results;
        isSearchingMusic = false;
        onStateChanged?.call();
      } else {
        throw Exception('Ошибка поиска: ${response.statusCode}');
      }
    } catch (e) {
      print('Error searching music: $e');
      isSearchingMusic = false;
      onStateChanged?.call();
      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('Ошибка поиска музыки: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  // Воспроизведение музыки из онлайн источника
  Future<void> playOnlineMusic(Map<String, dynamic> track) async {
    try {
      final musicUrl = track['preview'] as String?;
      final title = track['title'] as String? ?? 'Музыка';
      final artist = track['artist'] as String? ?? '';
      final thumbnail = track['cover'] as String?;
      final duration = track['duration'] as int? ?? 0;

      if (musicUrl == null || musicUrl.isEmpty) {
        throw Exception('URL музыки недоступен');
      }

      // Останавливаем предыдущую музыку если есть
      if (isMusicPlaying) {
        await stopMusic(sendSignal: true);
      }

      audioPlayer = AudioPlayer();

      if (duration > 0) {
        musicDuration = duration * 1000;
      } else {
        musicDuration = 30000;
      }

      musicStartTime = DateTime.now();

      // Отправляем сообщение сразу
      if (wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'music_start',
          'target_user_id': contactId,
          'call_id': callId,
          'music_url': musicUrl,
          'music_title': '$artist - $title',
          'music_thumbnail': thumbnail,
          'start_time': musicStartTime!.millisecondsSinceEpoch,
          'duration': musicDuration,
        });
        print('Music start message sent to $contactId at ${musicStartTime!.millisecondsSinceEpoch}, duration: $musicDuration ms');
      }

      await audioPlayer!.setUrl(musicUrl);
      await audioPlayer!.setLoopMode(LoopMode.off);

      await Future.delayed(const Duration(milliseconds: 500));
      final realAudioDurationValue = audioPlayer!.duration;
      realAudioDuration = realAudioDurationValue?.inMilliseconds ?? 30000;
      print('Real audio file duration: $realAudioDuration ms, Full track duration: $musicDuration ms');

      showMusicSearch = false;
      isRemoteMusic = false;
      currentMusicTitle = '$artist - $title';
      currentMusicThumbnail = thumbnail;
      currentMusicUrl = musicUrl;
      isMusicPlaying = true;
      onStateChanged?.call();

      await audioPlayer!.play();
      startMusicSyncTimer();

      print('Online music started at ${musicStartTime!.millisecondsSinceEpoch}, duration: $musicDuration ms');

      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('Воспроизведение: $artist - $title'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      print('Error playing online music: $e');
      isMusicPlaying = false;
      currentMusicTitle = null;
      currentMusicThumbnail = null;
      currentMusicUrl = null;
      onStateChanged?.call();
      stopMusicSyncTimer();
      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('Ошибка воспроизведения: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  // Запуск таймера синхронизации
  void startMusicSyncTimer() {
    stopMusicSyncTimer();

    musicSyncTimer = Timer.periodic(const Duration(milliseconds: 500), (timer) async {
      if (!isMusicPlaying || isRemoteMusic || audioPlayer == null || musicStartTime == null) {
        return;
      }

      try {
        final position = await audioPlayer!.position;
        final positionMs = position.inMilliseconds;

        if (realAudioDuration != null && positionMs >= realAudioDuration! - 500) {
          print('Track reached real end at ${positionMs}ms (real duration: $realAudioDuration ms)');
          await audioPlayer!.pause();
          isMusicPlaying = false;
          onStateChanged?.call();
          if (wsService != null && callId != null) {
            wsService!.sendMessage({
              'type': 'music_stop',
              'target_user_id': contactId,
              'call_id': callId,
            });
          }
          stopMusicSyncTimer();
          return;
        }

        if (wsService != null && callId != null && audioPlayer != null) {
          final isPlaying = audioPlayer!.playing;
          wsService!.sendMessage({
            'type': 'music_sync',
            'target_user_id': contactId,
            'call_id': callId,
            'position': positionMs,
            'duration': musicDuration ?? 0,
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
  void stopMusicSyncTimer() {
    musicSyncTimer?.cancel();
    musicSyncTimer = null;
  }

  // Остановка музыки
  Future<void> stopMusic({bool sendSignal = true}) async {
    try {
      stopMusicSyncTimer();

      await audioPlayer?.stop();
      await audioPlayer?.dispose();
      audioPlayer = null;

      isMusicPlaying = false;
      currentMusicTitle = null;
      currentMusicThumbnail = null;
      musicFileName = null;
      currentMusicUrl = null;
      isRemoteMusic = false;
      musicStartTime = null;
      musicDuration = null;
      realAudioDuration = null;
      onStateChanged?.call();

      if (sendSignal && !isRemoteMusic && wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'music_stop',
          'target_user_id': contactId,
          'call_id': callId,
        });
      }
    } catch (e) {
      print('Error stopping music: $e');
    }
  }

  // Обработка получения сигнала о начале музыки от другого участника
  Future<void> handleMusicStart(Map<String, dynamic> message) async {
    try {
      final musicUrl = message['music_url'] as String?;
      final musicTitle = message['music_title'] as String? ?? 'Музыка';
      final musicThumbnail = message['music_thumbnail'] as String?;
      final startTime = message['start_time'] as int?;
      final duration = message['duration'] as int?;

      if (musicUrl == null) {
        print('Music start message missing URL');
        return;
      }

      print('Received music_start: $musicTitle, start_time: $startTime, duration: $duration');

      if (isMusicPlaying) {
        await stopMusic(sendSignal: false);
      }

      if (startTime != null) {
        musicStartTime = DateTime.fromMillisecondsSinceEpoch(startTime);
      }
      if (duration != null) {
        musicDuration = duration;
      }

      isRemoteMusic = true;
      currentMusicTitle = musicTitle;
      currentMusicThumbnail = musicThumbnail;
      currentMusicUrl = musicUrl;
      isMusicPlaying = true;
      onStateChanged?.call();

      audioPlayer = AudioPlayer();

      await audioPlayer!.setUrl(musicUrl);
      await audioPlayer!.setLoopMode(LoopMode.off);

      await Future.delayed(const Duration(milliseconds: 500));
      final realAudioDurationValue = audioPlayer!.duration;
      realAudioDuration = realAudioDurationValue?.inMilliseconds ?? 30000;
      print('Remote: Real audio file duration: $realAudioDuration ms, Full track duration: $musicDuration ms');

      if (startTime != null && musicStartTime != null) {
        final now = DateTime.now();
        final elapsedSinceStart = now.difference(musicStartTime!).inMilliseconds;
        final networkDelay = 100;
        final targetPosition = elapsedSinceStart - networkDelay;

        if (targetPosition > 0 && targetPosition < (musicDuration ?? 300000)) {
          print('Syncing to position: $targetPosition ms (elapsed: $elapsedSinceStart ms, delay: $networkDelay ms)');
          await audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
      }

      await audioPlayer!.play();

      print('Remote music started successfully, synced to owner');

      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('${message['from_user_id'] == contactId ? 'Собеседник' : 'Собеседник'} включил(а): $musicTitle'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      print('Error handling music start: $e');
      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('Ошибка воспроизведения музыки: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  // Обработка остановки музыки от другого участника
  void handleMusicStop() {
    stopMusic(sendSignal: false);
    if (context != null && context!.mounted) {
      ScaffoldMessenger.of(context!).showSnackBar(
        const SnackBar(
          content: Text('Музыка остановлена'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  // Обработка паузы/возобновления музыки
  Future<void> handleMusicPause(Map<String, dynamic> message) async {
    try {
      final isPaused = message['is_paused'] as bool? ?? false;
      final position = message['position'] as int?;
      final timestamp = message['timestamp'] as int?;

      if (audioPlayer == null) return;

      final realDurationMs = realAudioDuration ?? musicDuration ?? 300000;

      if (isPaused) {
        if (position != null && timestamp != null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final delay = now - timestamp;
          final targetPosition = (position + delay).clamp(0, realDurationMs);
          await audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
        await audioPlayer!.pause();
        print('Music paused at position: $position');
      } else {
        if (position != null && timestamp != null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final delay = now - timestamp;
          final targetPosition = (position + delay).clamp(0, realDurationMs);
          await audioPlayer!.seek(Duration(milliseconds: targetPosition));
        }
        final currentPosition = await audioPlayer!.position;
        if (currentPosition.inMilliseconds < realDurationMs - 100) {
          await audioPlayer!.play();
          print('Music resumed at position: $position');
        } else {
          print('Cannot resume: track reached end at ${currentPosition.inMilliseconds}ms');
        }
      }
    } catch (e) {
      print('Error handling music pause: $e');
    }
  }

  // Обработка синхронизации позиции
  Future<void> handleMusicSync(Map<String, dynamic> message) async {
    try {
      if (!isRemoteMusic || audioPlayer == null || musicStartTime == null) return;

      final ownerPosition = message['position'] as int?;
      final ownerTimestamp = message['timestamp'] as int?;
      final isOwnerPlaying = message['is_playing'] as bool? ?? true;

      if (ownerPosition == null || ownerTimestamp == null) return;

      final ourPosition = await audioPlayer!.position;
      final ourPositionMs = ourPosition.inMilliseconds;
      final ourIsPlaying = audioPlayer!.playing;

      final realDurationMs = realAudioDuration ?? 30000;
      if (ourPositionMs >= realDurationMs - 100) {
        await audioPlayer!.pause();
        isMusicPlaying = false;
        onStateChanged?.call();
        return;
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final networkDelay = (now - ownerTimestamp) ~/ 2;
      final realOwnerPosition = (ownerPosition + networkDelay).clamp(0, realDurationMs);

      final diff = (ourPositionMs - realOwnerPosition).abs();
      if (diff > 200 && realOwnerPosition < realDurationMs) {
        print('Sync needed: our=$ourPositionMs ms, owner=$realOwnerPosition ms, diff=$diff ms');
        await audioPlayer!.seek(Duration(milliseconds: realOwnerPosition));

        if (realOwnerPosition < realDurationMs - 500) {
          if (isOwnerPlaying && !ourIsPlaying) {
            await audioPlayer!.play();
          } else if (!isOwnerPlaying && ourIsPlaying) {
            await audioPlayer!.pause();
          }
        }
      }
    } catch (e) {
      print('Error handling music sync: $e');
    }
  }

  // Обработка изменения позиции (перемотки)
  Future<void> handleMusicSeek(int positionMs) async {
    try {
      if (audioPlayer == null) return;

      final realDurationMs = realAudioDuration ?? musicDuration ?? 300000;
      final clampedPosition = positionMs.clamp(0, realDurationMs);

      await audioPlayer!.seek(Duration(milliseconds: clampedPosition));

      if (wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'music_seek',
          'target_user_id': contactId,
          'call_id': callId,
          'position': clampedPosition,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        });
      }
    } catch (e) {
      print('Error seeking music: $e');
    }
  }

  // Обработка получения команды перемотки от другого участника
  Future<void> handleMusicSeekMessage(Map<String, dynamic> message) async {
    try {
      final position = message['position'] as int?;
      if (position == null || audioPlayer == null) return;

      final realDurationMs = realAudioDuration ?? musicDuration ?? 300000;
      await audioPlayer!.seek(Duration(milliseconds: position.clamp(0, realDurationMs)));
    } catch (e) {
      print('Error handling music seek message: $e');
    }
  }

  // Пауза/возобновление музыки
  Future<void> togglePlayPause() async {
    if (audioPlayer == null) return;
    
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    
    if (audioPlayer!.playing) {
      final position = await audioPlayer!.position;
      await audioPlayer!.pause();
      // Отправляем сигнал о паузе
      if (wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'music_pause',
          'target_user_id': contactId,
          'call_id': callId,
          'is_paused': true,
          'position': position.inMilliseconds,
          'timestamp': timestamp,
        });
      }
    } else {
      final position = await audioPlayer!.position;
      await audioPlayer!.play();
      // Отправляем сигнал о возобновлении
      if (wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'music_pause',
          'target_user_id': contactId,
          'call_id': callId,
          'is_paused': false,
          'position': position.inMilliseconds,
          'timestamp': timestamp,
        });
      }
    }
  }

  // Очистка ресурсов
  void dispose() {
    stopMusicSyncTimer();
    audioPlayer?.stop();
    audioPlayer?.dispose();
    audioPlayer = null;
  }
}


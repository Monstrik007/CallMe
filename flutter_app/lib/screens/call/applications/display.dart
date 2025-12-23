import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../../../services/websocket_service.dart';

class DisplayManager {
  // Состояние демонстрации экрана
  bool isScreenSharing = false;
  MediaStream? screenStream;
  MediaStreamTrack? originalVideoTrack; // Сохраняем оригинальный трек камеры
  bool isRemoteScreenSharing = false;

  // Зависимости
  final RTCPeerConnection? peerConnection;
  final MediaStream? localStream;
  final RTCVideoRenderer localRenderer;
  final WebSocketService? wsService;
  final String? callId;
  final int contactId;
  final bool isCameraOff;
  final BuildContext? context;
  final VoidCallback? onStateChanged;
  final Future<void> Function()? createCameraTrackIfNeeded;

  DisplayManager({
    required this.peerConnection,
    required this.localStream,
    required this.localRenderer,
    required this.wsService,
    required this.callId,
    required this.contactId,
    required this.isCameraOff,
    this.context,
    this.onStateChanged,
    this.createCameraTrackIfNeeded,
  });

  // Переключение демонстрации экрана
  Future<void> toggleScreenShare() async {
    if (peerConnection == null) return;

    try {
      if (!isScreenSharing) {
        // Начинаем демонстрацию экрана
        print('DisplayManager: Starting screen share...');

        final screenStream = await navigator.mediaDevices.getDisplayMedia({
          'video': true,
          'audio': false,
        });

        final screenVideoTrack = screenStream.getVideoTracks().first;

        // Сохраняем оригинальный трек камеры ДО его удаления
        if (localStream != null && localStream!.getVideoTracks().isNotEmpty) {
          originalVideoTrack = localStream!.getVideoTracks().first;
          print('DisplayManager: Saved original camera track: ${originalVideoTrack!.id}');
        } else {
          originalVideoTrack = null;
          print('DisplayManager: No original camera track to save');
        }

        // Находим sender для видео трека в peer connection
        final senders = await peerConnection!.getSenders();
        RTCRtpSender? videoSender;
        for (var sender in senders) {
          if (sender.track != null && sender.track!.kind == 'video') {
            videoSender = sender;
            break;
          }
        }

        if (videoSender != null) {
          await videoSender.replaceTrack(screenVideoTrack);
          print('DisplayManager: Screen track replaced in peer connection');
        } else {
          await peerConnection!.addTrack(screenVideoTrack, localStream ?? screenStream);
          print('DisplayManager: Screen track added to peer connection');
        }

        // Обновляем локальный stream для отображения
        if (localStream != null) {
          final oldVideoTracks = localStream!.getVideoTracks().toList();
          for (var track in oldVideoTracks) {
            localStream!.removeTrack(track);
          }
          localStream!.addTrack(screenVideoTrack);
          print('DisplayManager: Screen track added to local stream');
        }

        localRenderer.srcObject = localStream;
        this.screenStream = screenStream;

        // Обработка остановки демонстрации экрана пользователем через системный интерфейс
        screenVideoTrack.onEnded = () {
          print('DisplayManager: Screen share ended by user');
          stopScreenShare();
        };

        isScreenSharing = true;
        onStateChanged?.call();

        // Отправляем сигнал другому пользователю
        if (wsService != null && callId != null) {
          wsService!.sendMessage({
            'type': 'screen_share_start',
            'target_user_id': contactId,
            'call_id': callId,
          });
        }

        print('DisplayManager: Screen share started successfully');
      } else {
        // Останавливаем демонстрацию экрана
        await stopScreenShare();
      }
    } catch (e) {
      print('DisplayManager: Error toggling screen share: $e');
      if (context != null && context!.mounted) {
        ScaffoldMessenger.of(context!).showSnackBar(
          SnackBar(
            content: Text('Ошибка демонстрации экрана: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  // Остановка демонстрации экрана
  Future<void> stopScreenShare() async {
    if (!isScreenSharing || peerConnection == null) return;

    isScreenSharing = false;
    onStateChanged?.call();

    try {
      print('DisplayManager: Stopping screen share...');

      // Останавливаем поток экрана
      screenStream?.getVideoTracks().forEach((track) {
        track.onEnded = null;
        track.stop();
      });
      screenStream = null;

      // Удаляем трек экрана из локального stream
      if (localStream != null) {
        final videoTracks = localStream!.getVideoTracks().toList();
        for (var track in videoTracks) {
          localStream!.removeTrack(track);
          if (screenStream != null && screenStream!.getVideoTracks().contains(track)) {
            track.stop();
            print('DisplayManager: Screen track removed and stopped from local stream');
          }
        }
      }

      // Восстанавливаем оригинальный трек камеры, если он был сохранен
      if (originalVideoTrack != null) {
        try {
          print('DisplayManager: Attempting to restore original camera track, enabled: ${originalVideoTrack!.enabled}, muted: ${originalVideoTrack!.muted}');

          final senders = await peerConnection!.getSenders();
          RTCRtpSender? videoSender;
          for (var sender in senders) {
            if (sender.track != null && sender.track!.kind == 'video') {
              videoSender = sender;
              break;
            }
          }

          if (videoSender != null) {
            await videoSender.replaceTrack(originalVideoTrack);
            print('DisplayManager: Camera track restored in peer connection');

            if (localStream != null) {
              localStream!.addTrack(originalVideoTrack!);
              originalVideoTrack!.enabled = !isCameraOff;
              localRenderer.srcObject = localStream;
              print('DisplayManager: Camera track restored in local stream, enabled: ${originalVideoTrack!.enabled}');
            }

            originalVideoTrack = null;
          } else {
            print('DisplayManager: No video sender found, will create new camera track if needed');
            throw Exception('No video sender');
          }
        } catch (e) {
          print('DisplayManager: Error restoring camera track: $e');
          // Если не удалось восстановить, пытаемся создать новый трек камеры
          if (!isCameraOff && createCameraTrackIfNeeded != null) {
            await createCameraTrackIfNeeded!();
          } else {
            originalVideoTrack = null;
          }
        }
      } else {
        // Если нет оригинального трека, просто обновляем renderer
        if (localStream != null) {
          localRenderer.srcObject = localStream;
        }
      }

      onStateChanged?.call();

      // Отправляем сигнал другому пользователю
      if (wsService != null && callId != null) {
        wsService!.sendMessage({
          'type': 'screen_share_stop',
          'target_user_id': contactId,
          'call_id': callId,
        });
      }

      print('DisplayManager: Screen share stopped successfully');
    } catch (e) {
      print('DisplayManager: Error stopping screen share: $e');
    }
  }

  // Обработка начала демонстрации экрана от другого участника
  void handleScreenShareStart() {
    print('DisplayManager: Remote user started screen sharing');
    isRemoteScreenSharing = true;
    onStateChanged?.call();
  }

  // Обработка остановки демонстрации экрана от другого участника
  void handleScreenShareStop(RTCVideoRenderer remoteRenderer) {
    print('DisplayManager: Remote user stopped screen sharing');
    isRemoteScreenSharing = false;
    onStateChanged?.call();
    // Принудительно обновляем renderer, чтобы отобразить камеру вместо экрана
    if (remoteRenderer.srcObject != null) {
      remoteRenderer.srcObject = remoteRenderer.srcObject;
    }
  }

  // Очистка ресурсов
  void dispose() {
    if (isScreenSharing) {
      screenStream?.getTracks().forEach((track) {
        track.stop();
      });
      screenStream = null;
    }
  }
}

